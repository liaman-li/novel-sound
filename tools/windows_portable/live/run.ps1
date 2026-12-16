# Real reader, update helper and launcher. Run only inside this fork's disposable hosted job.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
if ($env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:RUNNER_OS -ne 'Windows' -or
    $env:GITHUB_REPOSITORY -ne 'liaman-li/novel-sound' -or
    $env:GITHUB_REF_NAME -ne 'verify/windows-portable-abc') { throw 'Hosted test branch required' }
$lab = Join-Path $env:RUNNER_TEMP 'FQ ABC 中文 #'
$link = "$lab\Original.lnk"
$events = "$lab\state\events.log"
$active = "$lab\state\active"
$probe = "$lab\probe"

function Require-True($condition, $what) {
    if (!$condition) {throw $what}
}
function Put-Text($file, $value) {
    [IO.File]::WriteAllText($file, [string]$value, [Text.UTF8Encoding]::new($false))
}
function Read-Text($file) {
    if ([IO.File]::Exists($file)) {
        # A polling reader must not deny append or journal replacement.
        try {
            $stream = [IO.File]::Open($file, 'Open', 'Read', [IO.FileShare]'ReadWrite, Delete')
            try {
                $reader = [IO.StreamReader]::new($stream)
                try { return $reader.ReadToEnd() } finally { $reader.Dispose() }
            } finally { $stream.Dispose() }
        } catch [IO.IOException] {}
    }
    return ''
}
function Wait-Until($proc,[scriptblock]$check,$label) {
    $elapsed = [Diagnostics.Stopwatch]::StartNew()
    while ($elapsed.Elapsed.TotalSeconds -lt 240) {
        if (& $check) { return }
        if ($proc.HasExited) { throw "$label exited=$($proc.ExitCode)" }
        if ([IO.File]::Exists("$probe\error.txt")) {throw "Probe failed while awaiting $label"}
        Start-Sleep -Milliseconds 120
    }
    throw "Timed out waiting for $label"
}
function Start-Shortcut {
    $info = [Diagnostics.ProcessStartInfo]::new()
    $info.UseShellExecute = $true
    $info.FileName = $link
    $info.WindowStyle = 'Hidden'
    $p = [Diagnostics.Process]::Start($info)
    Wait-Until $p { $p.Refresh(); $null -ne $p.MainModule } 'launcher module'
    Require-True ($p.MainModule.FileName -eq "$lab\fqapp.exe") 'Unexpected shortcut process'
    return $p
}
function Find-Child($supervisor,$slot,$skipId = 0) {
    $pattern = "(?m)^$($supervisor.Id) child $slot (?!$skipId\b)(\d+)\r?$"
    Wait-Until $supervisor { (Read-Text $events) -match $pattern } "child $slot"
    $id = [int][regex]::Match((Read-Text $events), $pattern).Groups[1].Value
    $child = Get-Process -Id $id
    # Get-Process attaches by PID. Retain a handle while the child is alive
    # or .ExitCode is null on Windows even for a successful WaitForExit.
    $null = $child.SafeHandle
    Wait-Until $child { $child.Refresh(); $null -ne $child.MainModule } 'app module'
    Require-True ($child.Path -eq "$lab\versions\$slot\fqapp.exe") 'Unexpected child path'
    return $child
}
function Wait-Healthy($supervisor,$child,$slot) {
    Wait-Until $child { (Read-Text $events).Contains("$($supervisor.Id) ready $slot $($child.Id)") } "health $slot"
    Wait-Until $child { $child.Refresh(); $child.MainWindowHandle -ne 0 -and $child.Responding } "window $slot"
    $modules = @($child.Modules | ForEach-Object { $_.FileName })
    foreach ($dll in 'flutter_windows.dll','fqapi_core.dll') {
        Require-True ($modules -contains "$lab\versions\$slot\$dll") "wrong library $dll"
    }
    Write-Output "live $slot responsive, engine and core in expected directory"
}
function Close-Child($p) {
    $p.Refresh()
    Require-True ($p.CloseMainWindow()) 'Could not request shutdown'
    Require-True ($p.WaitForExit(25000) -and $p.ExitCode -eq 0) 'App did not exit normally'
}
function Wait-End($p) {
    Require-True ($p.WaitForExit(15000) -and $p.ExitCode -eq 0) 'Supervisor exit'
}
function Stop-Exact($process, $expected) {
    $process.Refresh()
    Require-True ($process.Path -eq $expected -and !$process.HasExited) 'Not the disposable test process'
    $process.Kill()
    Require-True ($process.WaitForExit(15000)) 'Still running'
}
function Get-Build($slot) {
    $dir = "$lab\versions\$slot"
    [pscustomobject]@{
        Slot = $slot
        Id = (Get-FileHash -LiteralPath "$dir\slot.signed").Hash.ToLowerInvariant()
        Code = (Get-FileHash -LiteralPath "$dir\data\app.so").Hash
    }
}
function Check-Build($build) {
    $actual = Get-Build $build.Slot
    Require-True ($actual.Id -eq $build.Id -and $actual.Code -eq $build.Code) 'Changed slot contents'
}
function Check-State($build, $marker) {
    Require-True ((Read-Text $active) -eq $marker) "Expected active marker $marker"
    Require-True ((Read-Text "$lab\state\committed") -ceq "$($build.Slot) $($build.Id)") 'Wrong committed build'
    Check-Build $build
    foreach ($path in $pinned.Keys) {
        Require-True ((Get-FileHash -LiteralPath $path).Hash -eq $pinned[$path]) 'Shortcut or launcher changed'
    }
}
function Wait-Marker($child, $name) {
    Wait-Until $child { (Read-Text "$probe\$name") -eq [string]$child.Id } "reader $name"
}
function Allow-Restart($child, $step) {
    Put-Text "$probe\$step.allow" 'yes'
    Require-True ($child.WaitForExit(25000) -and $child.ExitCode -eq 0) "Unclean restart $step"
}

Require-True (!(Test-Path -LiteralPath $lab)) 'Expected a fresh live lab'
Copy-Item -LiteralPath "$env:RUNNER_TEMP\live-signed" -Destination $lab -Recurse
New-Item -ItemType Directory -Path $probe | Out-Null
# WScript.Shell.TargetPath rejects Chinese names on an English runner.
# Use the Unicode Windows shortcut interface, keeping the non-ASCII test.
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.ComTypes;
public static class TestLink {
    [ComImport, Guid("00021401-0000-0000-C000-000000000046")]
    class ShellLink { }
    [ComImport, InterfaceType(ComInterfaceType.InterfaceIsIUnknown),
        Guid("000214F9-0000-0000-C000-000000000046")]
    interface IShellLinkW {
        void GetPath(); void GetIDList(); void SetIDList();
        void GetDescription(); void SetDescription(); void GetWorkingDirectory();
        void SetWorkingDirectory([MarshalAs(UnmanagedType.LPWStr)] string path);
        void GetArguments(); void SetArguments(); void GetHotkey(); void SetHotkey();
        void GetShowCmd(); void SetShowCmd(); void GetIconLocation(); void SetIconLocation();
        void SetRelativePath(); void Resolve();
        void SetPath([MarshalAs(UnmanagedType.LPWStr)] string path);
    }
    public static void Create(string target, string cwd, string link) {
        var shortcut = (IShellLinkW)new ShellLink();
        shortcut.SetPath(target);
        shortcut.SetWorkingDirectory(cwd);
        ((IPersistFile)shortcut).Save(link, true);
    }
}
'@
[TestLink]::Create("$lab\fqapp.exe",$env:RUNNER_TEMP,$link)
$pinned = @{}
foreach ($path in $link,"$lab\fqapp.exe") {
    $pinned[$path] = (Get-FileHash -LiteralPath $path).Hash
}
try {
    Put-Text "$probe\step" 'read'
    Put-Text "$probe\fault" 'rollback'
    $one = Get-Build 'A'
    $first = Start-Shortcut
    $original = Find-Child $first 'A'
    Wait-Healthy $first $original 'A'
    Wait-Marker $original 'read.staged'
    Check-State $one 'A'
    $two = Get-Build 'B'
    Require-True ($one.Id -ne $two.Id -and $one.Code -ne $two.Code) 'B must be a different release'
    Allow-Restart $original 'read'

    $middle = Find-Child $first 'B'
    Wait-Healthy $first $middle 'B'
    Wait-Marker $middle 'advance.staged'
    Check-State $two 'B'
    $three = Get-Build 'A'
    Require-True ($three.Id -notin @($one.Id,$two.Id) -and $three.Code -notin @($one.Code,$two.Code)) 'Expected distinct C in slot A'
    Write-Output 'PASS A search, shelf and chapters 1-2; B confirmed, resumed chapter 2 and saved chapter 3'
    Allow-Restart $middle 'advance'

    # This supervisor has already launched A once. Retain the old handle and
    # exclude its PID when looking up the trial now occupying that same slot.
    $trial = Find-Child $first 'A' $original.Id
    Wait-Marker $trial 'interrupt.done'
    Check-State $two 'trial-B'
    Check-Build $three
    Require-True (!(Read-Text $events).Contains("$($first.Id) ready A $($trial.Id)")) 'Unexpected C health receipt'
    Stop-Exact $trial "$lab\versions\A\fqapp.exe"
    Wait-Until $first { (Read-Text "$probe\paused") -eq "$($first.Id) rollback" } 'rollback checkpoint'
    Stop-Exact $first "$lab\fqapp.exe"
    Check-State $two 'trial-B'
    Write-Output 'PASS first C trial resumed chapter 3 and flushed chapter 4; interrupted C and then its supervisor before rollback'

    Put-Text "$probe\fault" ''
    Put-Text "$probe\step" 'rollback'
    $second = Start-Shortcut
    $recovered = Find-Child $second 'B'
    Wait-Healthy $second $recovered 'B'
    Wait-Marker $recovered 'rollback.staged'
    Require-True ((Read-Text $events).Contains("$($second.Id) reason interrupted")) 'Missing interrupted recovery'
    Check-State $two 'B'
    Check-Build $three
    Write-Output 'PASS original shortcut recovered B and rendered chapter 4 saved in the interrupted C trial'
    Allow-Restart $recovered 'rollback'

    $updated = Find-Child $second 'A'
    Wait-Healthy $second $updated 'A'
    Wait-Marker $updated 'resume.done'
    Check-State $three 'A'
    Close-Child $updated
    Wait-End $second

    Put-Text "$probe\step" 'reopen'
    $third = Start-Shortcut
    $latest = Find-Child $third 'A'
    Wait-Healthy $third $latest 'A'
    Wait-Marker $latest 'reopen.done'
    Check-State $three 'A'
    Close-Child $latest
    Wait-End $third
    Check-State $three 'A'
    Write-Output 'PASS B upgraded to C, chapter 4 rendered both after upgrade and after cold reopen'
} finally {
    # The Dart observer emits only phases, stage, PID, timings and counts.
    Write-Output (Read-Text "$probe\observed.txt")
    if ([IO.File]::Exists("$probe\error.txt")) { Write-Output (Read-Text "$probe\error.txt") }
    foreach ($line in ((Read-Text $events) -split '\r?\n')) {
        if ($line -match '^\d+ (child|ready|exit|accepted|committed|trial|reason|rollback|timeout|before-commit|after-spawn)\b[ A-Za-z0-9-]*$') {
            Write-Output $line
        }
    }
}
