# Real Windows tests run only on disposable, hosted VMs in this fork.
param([ValidateSet('kit','probe','live')][string]$Mode)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
if ($env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:GITHUB_REPOSITORY -ne 'liaman-li/novel-sound' -or
    $env:GITHUB_REF_NAME -ne 'feat/windows-portable-updater-lab') { throw 'Hosted test branch required' }
$lab = Join-Path $env:RUNNER_TEMP "FQ $Mode 中文 #"
$link = "$lab\Original.lnk"
$events = "$lab\state\events.log"
$active = "$lab\state\active"
$probe = "$lab\probe"
$test = $Mode -eq 'probe'
$live = $Mode -eq 'live'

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
    while ($elapsed.Elapsed.TotalSeconds -lt 180) {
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
function Find-Child($supervisor,$slot) {
    $pattern = "(?m)^$($supervisor.Id) child $slot (\d+)"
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
    Write-Output "$Mode $slot responsive, engine and core in expected directory"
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
function Invoke-Helper($option) {
    $start = [Diagnostics.ProcessStartInfo]::new("$lab\fqapp.exe", $option)
    $start.UseShellExecute = $false
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardInput = $true
    $helper = [Diagnostics.Process]::Start($start)
    $read = $helper.StandardOutput.ReadToEndAsync()
    Require-True ($helper.WaitForExit(90000)) "Helper timeout $option"
    $result = $read.GetAwaiter().GetResult()
    Require-True ($helper.ExitCode -eq 0 -and $result.Contains('AVAILABLE ')) "Helper failure $result"
    if ($option -eq '--stage') {
        Require-True ($result.Contains('PROGRESS ') -and $result.Contains('VERIFY') -and $result.Contains('STAGED')) 'Missing progress'
    }
}
function Check-Unchanged {
    foreach ($path in $pinned.Keys) {
        Require-True ((Get-FileHash -LiteralPath $path).Hash -eq $pinned[$path]) "Changed: $path"
    }
}
$fixture = Join-Path $env:RUNNER_TEMP "$Mode-signed"
if ($test -or $live) {
    Copy-Item -LiteralPath $fixture -Destination $lab -Recurse
    New-Item -ItemType Directory -Path $probe | Out-Null
} else {
    [IO.Compression.ZipFile]::ExtractToDirectory("$env:RUNNER_TEMP\Fqapp-Portable-Windows-x64-Test.zip", $lab)
}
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
foreach ($path in $link,"$lab\fqapp.exe","$lab\versions\A\slot.signed","$lab\versions\A\data\app.so") {
    $pinned[$path] = (Get-FileHash -LiteralPath $path).Hash
}
$server = $null
try {
    if ($live) {
        Put-Text "$probe\step" 'read'
        Put-Text "$probe\fault" 'rollback'
    }
    if ($test) {
        $out = "$env:RUNNER_TEMP\http.out"
        $err = "$env:RUNNER_TEMP\http.err"
        $server = Start-Process -FilePath (Get-Command python).Source -ArgumentList @('-u',"""$PSScriptRoot\http_test.py""","""$lab""") -WindowStyle Hidden -PassThru -RedirectStandardOutput $out -RedirectStandardError $err
        Wait-Until $server { (Read-Text "$probe\port") -match '^\d+$' } 'transport negative tests'
        $env:FQ_TEST_PORT = Read-Text "$probe\port"
        Put-Text "$probe\step" 'seed'
        Put-Text "$probe\fault" 'rollback'
    }
    $parent = Start-Shortcut
    $a = Find-Child $parent 'A'
    Wait-Healthy $parent $a 'A'
    if ($live) {
        Put-Text "$probe\step" 'interrupt'
        Wait-Until $parent { $a.HasExited } 'real search, reading and update'
        Require-True ($a.ExitCode -eq 0) 'Reader did not exit cleanly'
        $trial = Find-Child $parent 'B'
        Wait-Until $trial { (Read-Text "$probe\interrupt.done") -eq [string]$trial.Id } 'resume and next chapter in B'
        Require-True ((Read-Text $active) -eq 'trial') 'B already committed'
        Stop-Exact $trial "$lab\versions\B\fqapp.exe"
        Wait-Until $parent { (Read-Text "$probe\paused") -eq "$($parent.Id) rollback" } 'rollback pause'
        Stop-Exact $parent "$lab\fqapp.exe"
        Put-Text "$probe\fault" ''
        Put-Text "$probe\step" 'rollback'
        $second = Start-Shortcut
        $old = Find-Child $second 'A'
        Wait-Healthy $second $old 'A'
        Require-True ((Read-Text $active) -eq 'A') 'Recovering A failed'
        Put-Text "$probe\step" 'resume'
        Wait-Until $second { $old.HasExited } 'post-rollback resume and retry'
        Require-True ($old.ExitCode -eq 0) 'Recovered A exit failed'
        $new = Find-Child $second 'B'
        Wait-Healthy $second $new 'B'
        Wait-Until $new { (Read-Text "$probe\resume.done") -eq [string]$new.Id } 'continued reading in B'
        Wait-Until $second { (Read-Text $active) -eq 'B' } 'B commit'
        Close-Child $new
        Wait-End $second
        Put-Text "$probe\step" 'reopen'
        $again = Start-Shortcut
        $latest = Find-Child $again 'B'
        Wait-Healthy $again $latest 'B'
        Wait-Until $latest { (Read-Text "$probe\reopen.done") -eq [string]$latest.Id } 'reopen and read saved position'
        Close-Child $latest
        Wait-End $again
        Write-Output 'PASS live reading, interrupted rollback, recovery, verified upgrade and cold resume'
    } elseif ($test) {
        Put-Text "$probe\step" 'write'
        Put-Text "$probe\go" 'yes'
        Wait-Until $parent { [IO.File]::Exists("$probe\staged") } 'download and verify from the Dart client'
        Require-True ($a.WaitForExit(25000) -and $a.ExitCode -eq 0) 'App requested restart but did not exit normally'
        $b = Find-Child $parent 'B'
        Wait-Until $b { (Read-Text "$probe\written") -eq [string]$b.Id } 'B data flush'
        Require-True ((Read-Text $active) -eq 'trial') 'Unexpected early commit'
        Stop-Exact $b "$lab\versions\B\fqapp.exe"
        Wait-Until $parent { (Read-Text "$probe\paused") -eq "$($parent.Id) rollback" } 'rollback'
        Require-True ((Read-Text $active) -eq 'trial') 'Missed the rollback interruption'
        Stop-Exact $parent "$lab\fqapp.exe"
        Put-Text "$probe\fault" ''
        Put-Text "$probe\step" 'verify'
        $again = Start-Shortcut
        $restored = Find-Child $again 'A'
        Wait-Healthy $again $restored 'A'
        Require-True ((Read-Text "$probe\verified") -eq [string]$restored.Id) 'Old app failed to read new data'
        Require-True ((Read-Text $active) -eq 'A') 'Failed to restore A'
        Close-Child $restored
        Wait-End $again
        Require-True ((Read-Text "$probe\http-success") -eq [string](Get-Item -LiteralPath "$lab\feed\B.zip").Length) 'Expected an entire HTTP transfer on retry'
        Write-Output 'PASS B wrote 75%, B terminated, interrupted rollback, original shortcut restored A and read B data'
    } else {
        # Original deliverable with no injected data probes or fault hooks.
        Invoke-Helper '--check'
        Invoke-Helper '--stage'
        Require-True (!$a.HasExited) 'A interrupted before verified update'
        Put-Text "$lab\state\request" $a.Id
        Close-Child $a
        $b = Find-Child $parent 'B'
        Wait-Healthy $parent $b 'B'
        Wait-Until $parent { (Read-Text $active) -eq 'B' } 'commit'
        Close-Child $b
        Wait-End $parent
        $again = Start-Shortcut
        $b = Find-Child $again 'B'
        Wait-Healthy $again $b 'B'
        Close-Child $b
        Wait-End $again
        Require-True ((Read-Text $active) -eq 'B') 'Reopen lost B'
        Write-Output 'PASS original kit verified, A exited, B started, same shortcut reopened B'
        # Keep the damaged copy entirely inside this disposable extraction.
        [IO.File]::Move("$lab\versions\B\flutter_windows.dll","$lab\withheld.dll")
        $fallback = Start-Shortcut
        $a = Find-Child $fallback 'A'
        Wait-Healthy $fallback $a 'A'
        Require-True ((Read-Text $active) -eq 'A') 'Did not recover from missing DLL'
        Invoke-Helper '--stage'
        Close-Child $a
        Wait-End $fallback
        Write-Output 'PASS missing B DLL recovered A and permitted retry'
    }
    Check-Unchanged
    Write-Output 'PASS original link, fixed entry, A manifest and AOT unchanged'
} finally {
    if ($null -ne $server) {
        Put-Text "$probe\stop" 'stop'
        $null = $server.WaitForExit(5000)
        Get-Content $out,$err -ErrorAction SilentlyContinue
    }
    foreach ($file in $events,"$probe\observed.txt","$probe\error.txt") {
        if ([IO.File]::Exists($file)) {Get-Content -LiteralPath $file}
    }
}
