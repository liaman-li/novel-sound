# Each scenario gets its own fresh hosted Windows runner and only release A.
param([Parameter(Mandatory)][ValidateSet('continuous','interrupted')][string]$Scenario)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
if (!$IsWindows -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:RUNNER_OS -ne 'Windows' -or
    $env:GITHUB_REPOSITORY -ne 'liaman-li/novel-sound' -or
    $env:GITHUB_REF -ne 'refs/heads/verify/windows-online-lab') { throw 'Hosted fork verification branch required' }
$lab = Join-Path $env:RUNNER_TEMP "在线 # $Scenario"
$starter = Join-Path $env:RUNNER_TEMP 'starter.zip'
$proof = Get-Content -LiteralPath "$env:RUNNER_TEMP\proof.json" -Raw | ConvertFrom-Json -AsHashtable
$slots = @('','A','B','A')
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
# Search only the part of the journal written after this start/restart.
# On the second upgrade the same supervisor uses slot A for a different build.
function Find-Child($supervisor, $slot, $offset) {
    $pattern = [regex]"(?m)^$($supervisor.Id) child $slot (\d+)\r?$"
    $found = @{}
    Wait-Until $supervisor {
        $log = Read-Text $events
        if ($log.Length -le $offset) { return $false }
        $found.match = $pattern.Match($log, $offset)
        return $found.match.Success
    } "child $slot"
    $id = [int]$found.match.Groups[1].Value
    $child = Get-Process -Id $id
    # Get-Process attaches by PID. Retain a handle while the child is alive
    # or .ExitCode is null on Windows even for a successful WaitForExit.
    $null = $child.SafeHandle
    Wait-Until $child { $child.Refresh(); $null -ne $child.MainModule } 'app module'
    Require-True ($child.Path -eq "$lab\versions\$slot\fqapp.exe") 'Unexpected child path'
    return $child
}
function Wait-Healthy($supervisor,$child,$slot,$offset) {
    Wait-Until $child {
        $log = Read-Text $events
        $log.Length -gt $offset -and $log.Substring($offset) -match "(?m)^$($supervisor.Id) ready $slot $($child.Id)\r?$"
    } "health $slot"
    Wait-Until $child { $child.Refresh(); $child.MainWindowHandle -ne 0 -and $child.Responding } "window $slot"
    $modules = @($child.Modules | ForEach-Object { $_.FileName })
    foreach ($dll in 'flutter_windows.dll','fqapi_core.dll') {
        Require-True ($modules -contains "$lab\versions\$slot\$dll") "wrong library $dll"
    }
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
function Digest($path) {
    return (Get-FileHash -Algorithm SHA256 -LiteralPath $path).Hash.ToLowerInvariant()
}
function Check-Build([int]$stage) {
    $entry = $proof["$stage"]
    $dir = "$lab\versions\$($slots[$stage])"
    Require-True ((Digest "$dir\slot.signed") -eq $entry.id) "Wrong inventory $stage"
    Require-True ((Digest "$dir\data\app.so") -eq $entry.code) "Wrong app.so $stage"
    Require-True ((Digest "$dir\fqapi_core.dll") -eq $entry.core) "Wrong core DLL $stage"
    $build = [IO.File]::ReadAllLines("$dir\slot.signed")[2].Split(' ')
    Require-True ($build[1] -ceq $entry.revision) "Wrong revision $stage"
}
function Check-State([int]$stage, $marker) {
    Require-True ((Read-Text $active) -ceq $marker) "Expected marker $marker"
    $committed = "$($slots[$stage]) $($proof["$stage"].id)"
    Require-True ((Read-Text "$lab\state\committed") -eq $committed) "Expected committed build $stage"
    Check-Build $stage
    Require-True (!(Test-Path -LiteralPath "$lab\updates")) 'No bundled updates allowed'
    foreach ($path in $pinned.Keys) {
        Require-True ((Digest $path) -eq $pinned[$path]) 'Shortcut or launcher changed'
    }
}
function Wait-Marker($child, $name) {
    Wait-Until $child { (Read-Text "$probe\$name") -eq [string]$child.Id } "reader $name"
}
function Confirm-Running($supervisor, [int]$stage, $offset, $name) {
    $slot = $slots[$stage]
    $child = Find-Child $supervisor $slot $offset
    Wait-Healthy $supervisor $child $slot $offset
    Wait-Marker $child $name
    Check-State $stage $slot
    Require-True (!$child.HasExited -and !$supervisor.HasExited) 'Unexpected process exit'
    Write-Host "PASS $name stage=$stage slot=$slot pid=$($child.Id) revision=$($proof["$stage"].revision)"
    return $child
}
function Allow-Restart($child, $step) {
    $offset = (Read-Text $events).Length
    Put-Text "$probe\$step.allow" 'yes'
    Require-True ($child.WaitForExit(25000) -and $child.ExitCode -eq 0) "Unclean restart $step"
    return $offset
}
function Check-Transfer([int]$stage) {
    Check-Build $stage
    $slot = $slots[$stage]
    $feed = [IO.File]::ReadAllLines("$lab\state\$slot.signed")
    Require-True ($feed[3] -eq $proof["$stage"].id -and $feed[7] -eq $proof["$($stage-1)"].id) 'Wrong update pair'
    Require-True ([long]$feed[6] -gt 0) 'Missing signed archive length'
    if ($stage -eq 2 -and $Scenario -eq 'interrupted') {
        $result = (Read-Text "$probe\resumed").Trim()
        Require-True ($result -match '^([1-9][0-9]*) ([1-9][0-9]*)$') 'Missing HTTP resume proof'
        $from = [long]$Matches[1]
        $total = [long]$Matches[2]
        Require-True ($from -lt $total -and $total -eq [long]$feed[6]) 'Invalid offset or total'
        Write-Host "PASS resumed at byte $from of $total, verified against signed size"
    }
    Write-Host "PASS verified transfer to stage=$stage bytes=$($feed[6]) sha256=$($feed[5])"
}

foreach ($field in 'revision','id','code') {
    $values = @(1,2,3 | ForEach-Object { $proof["$_"][$field] } | Select-Object -Unique)
    Require-True ($values.Count -eq 3) "Expected distinct $field values"
}
Require-True ($proof['2'].core -ne $proof['3'].core) 'Expected different Windows cores in B and C'
Require-True (!(Test-Path -LiteralPath $lab)) 'Expected a fresh hosted lab'
$archive = [IO.Compression.ZipFile]::OpenRead($starter)
try {
    foreach ($item in $archive.Entries) {
        Require-True ($item.FullName -cmatch '^(fqapp\.exe|versions/A/.+)$') 'Unexpected starter content'
    }
} finally { $archive.Dispose() }
[IO.Compression.ZipFile]::ExtractToDirectory($starter,$lab)
Check-Build 1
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
    $pinned[$path] = Digest $path
}
try {
    Put-Text "$probe\scenario" $Scenario
    Put-Text "$probe\step" 'seed'
    if ($Scenario -eq 'interrupted') { Put-Text "$probe\fault" 'rollback' }
    $parent = Start-Shortcut
    $one = Confirm-Running $parent 1 0 'seed.staged'
    Check-Transfer 2
    $offset = Allow-Restart $one 'seed'
    $two = Confirm-Running $parent 2 $offset 'advance.staged'
    Check-Transfer 3
    $offset = Allow-Restart $two 'advance'

    if ($Scenario -eq 'interrupted') {
        $trial = Find-Child $parent 'A' $offset
        Wait-Marker $trial 'interrupt.done'
        Check-State 2 'trial-B'
        Check-Build 3
        $trialEvents = (Read-Text $events).Substring($offset)
        Require-True (!$trialEvents.Contains("$($parent.Id) ready A $($trial.Id)")) 'Unexpected C receipt'
        Stop-Exact $trial "$lab\versions\A\fqapp.exe"
        Wait-Until $parent { (Read-Text "$probe\paused") -eq "$($parent.Id) rollback" } 'rollback checkpoint'
        Stop-Exact $parent "$lab\fqapp.exe"
        Check-State 2 'trial-B'
        Write-Host 'PASS C interrupted after profile writes and supervisor interrupted during rollback'

        Put-Text "$probe\fault" ''
        Put-Text "$probe\step" 'rollback'
        $offset = (Read-Text $events).Length
        $parent = Start-Shortcut
        $restored = Confirm-Running $parent 2 $offset 'rollback.staged'
        $recovery = (Read-Text $events).Substring($offset)
        Require-True ($recovery.Contains("$($parent.Id) reason interrupted")) 'Missing recovery event'
        Check-Transfer 3
        Write-Host 'PASS original shortcut recovered B, read C data and re-staged C online'
        $offset = Allow-Restart $restored 'rollback'
    }

    $updated = Confirm-Running $parent 3 $offset 'resume.done'
    Close-Child $updated
    Wait-End $parent
    Put-Text "$probe\step" 'reopen'
    $offset = (Read-Text $events).Length
    $parent = Start-Shortcut
    $latest = Confirm-Running $parent 3 $offset 'reopen.done'
    Close-Child $latest
    Wait-End $parent
    Check-State 3 'A'
    Check-Build 2
    Require-True (!(Test-Path -LiteralPath "$lab\state\request")) 'Stale upgrade request'
    Require-True (!(Test-Path -LiteralPath "$lab\state\rollback.txt")) 'Stale rollback notice'
    Write-Host "PASS $Scenario updated to C, original shortcut reopened C and verified persisted profile"
} finally {
    # Only test phase markers and safe launcher events may reach public CI logs.
    foreach ($file in 'observed.txt','error.txt') {
        foreach ($line in ((Read-Text "$probe\$file") -split '\r?\n')) {
            if ($line -match '^[ A-Za-z0-9_.,:=()+%-]{1,250}$' -and $line -notmatch '::|token|password|secret') {
                Write-Output $line
            }
        }
    }
    foreach ($line in ((Read-Text $events) -split '\r?\n')) {
        if ($line -match '^\d+ (child|ready|exit|accepted|committed|trial|reason|rollback|timeout|before-commit|after-spawn)\b[ A-Za-z0-9-]*$') {
            Write-Output $line
        }
    }
}
