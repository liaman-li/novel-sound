# Exercise the supervisor with tiny disposable programs. Package signing, the
# actual Flutter bundles and the data stores are tested separately.
param([string]$Base = $env:TEMP)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$top = Join-Path $Base ('launcher test # % ' + [guid]::NewGuid().ToString('N').Substring(0,8))
[IO.Directory]::CreateDirectory($top) | Out-Null
$csc = "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
Write-Output "Launcher test $top"
@'
using System;
using System.Diagnostics;
using System.IO;
using System.Threading;

static class Transport {
    public static int Run(string root, string[] args) { return 61; }
}
static class Package {
    public static void CheckPath(string path) {
        if ((File.Exists(path) || Directory.Exists(path)) &&
            (File.GetAttributes(path) & FileAttributes.ReparsePoint) != 0)
            throw new InvalidDataException("link");
    }
    public static string VerifySlot(string path) {
        return File.ReadAllText(Path.Combine(path, "fixture.dll"));
    }
}
static class Fixture {
    static string Env(string key) { return Environment.GetEnvironmentVariable(key); }
    static int Main() {
        string root = Env("FQ_PORTABLE_ROOT"), slot = Env("FQ_PORTABLE_SLOT");
        string probe = Path.Combine(root, "probe");
        string profile = Path.Combine(root, "profile");
        string id = Process.GetCurrentProcess().Id.ToString();
        string mode = File.ReadAllText(Path.Combine(probe, "mode"));
        string request = Path.Combine(root, "state", "request");
        string trigger = Path.Combine(probe, "update");
        string release = Path.Combine(probe, "release");
        string data = Path.Combine(profile, "fixture.txt");
        if (Directory.GetCurrentDirectory() != Path.Combine(root, "versions", slot) ||
            Env("TEMP") != Path.Combine(profile, "temp") || Env("TMP") != Env("TEMP") ||
            Env("APPDATA") != Path.Combine(profile, "roaming") ||
            Env("LOCALAPPDATA") != Path.Combine(profile, "local") ||
            Env("USERPROFILE") != Path.Combine(profile, "user")) return 71;
        if (slot == "B") {
            if (mode == "crash") return 41;
            if (mode == "write") { File.WriteAllText(data, "75"); return 42; }
            if (mode == "hang") {
                for (int i = 0; i < 500 && !File.Exists(release); ++i) Thread.Sleep(40);
                return 43;
            }
            if (mode == "bad-pid") id = "0";
        }
        File.WriteAllText(Env("FQ_PORTABLE_READY"), id);
        File.WriteAllText(Path.Combine(probe, "last"), slot + File.ReadAllText(data));
        Thread.Sleep(slot == "B" ? 650 : 220);
        if (slot == "A" && File.Exists(trigger)) {
            File.Delete(trigger);
            File.WriteAllText(request, mode == "wrong" ? "0" : id);
            if (mode == "exit-A") return 45;
        }
        return 0;
    }
}
'@ | Set-Content -LiteralPath "$top\Fixture.cs" -Encoding ASCII
& $csc /nologo /target:winexe /platform:x64 /main:Fixture "/out:$top\child.exe" "$top\Fixture.cs"
if ($LASTEXITCODE) { throw 'Failed to compile test child' }
& $csc /nologo /target:winexe /platform:x64 /main:Launcher '/define:PORTABLE_FIXTURE;PORTABLE_TEST' "/out:$top\launcher.exe" "$PSScriptRoot\Launcher.cs" "$top\Fixture.cs"
if ($LASTEXITCODE) { throw 'Failed to compile test launcher' }

function Write-Probe($path, $text) { [IO.File]::WriteAllText($path, $text) }
function Read-Probe($path) {
    if ([IO.File]::Exists($path)) {
        $stream = [IO.File]::Open($path, 'Open', 'Read', [IO.FileShare]'ReadWrite, Delete')
        try {
            $reader = [IO.StreamReader]::new($stream)
            try { return $reader.ReadToEnd() } finally { $reader.Dispose() }
        } finally { $stream.Dispose() }
    }
    return ''
}
function Assert-Probe($ok, $reason) {
    if (!$ok) { throw "$caseName $reason $(Read-Probe $events)" }
}
function Open-Shortcut {
    $info = [Diagnostics.ProcessStartInfo]::new()
    $info.UseShellExecute = $true
    $info.FileName = $link
    $info.WindowStyle = 'Hidden'
    $process = [Diagnostics.Process]::Start($info)
    Assert-Probe ($null -ne $process) 'No process returned'
    return $process
}
function Wait-Launcher($process, $code=0) {
    Assert-Probe ($process.WaitForExit(15000)) 'Stuck launcher'
    Assert-Probe ($process.ExitCode -eq $code) "Launcher exited with $($process.ExitCode), expected $code"
    $process.Dispose()
}
function Wait-Probe([scriptblock]$condition, $label) {
    $timer = [Diagnostics.Stopwatch]::StartNew()
    while ($timer.Elapsed.TotalSeconds -lt 12) {
        if (& $condition) { return }
        Start-Sleep -Milliseconds 40
    }
    throw "$caseName timed out waiting for $label $(Read-Probe $events)"
}
function Test-Launcher($caseName, $mode='good', $fault='', $expected='A') {
    $dir = Join-Path $top $caseName
    $state = "$dir\state"
    $probe = "$dir\probe"
    $events = "$state\events.log"
    foreach ($d in $state,$probe,"$dir\versions\A","$dir\versions\B","$dir\profile") {
        [IO.Directory]::CreateDirectory($d) | Out-Null
    }
    foreach ($slot in 'A','B') {
        Copy-Item -LiteralPath "$top\child.exe" -Destination "$dir\versions\$slot\fqapp.exe"
    }
    Write-Probe "$dir\versions\A\fixture.dll" '1'
    if ($mode -ne 'missing') { Write-Probe "$dir\versions\B\fixture.dll" '2' }
    Copy-Item -LiteralPath "$top\launcher.exe" -Destination "$dir\fqapp.exe"
    $link = "$dir\Original.lnk"
    $shortcut = (New-Object -ComObject WScript.Shell).CreateShortcut($link)
    $shortcut.TargetPath = "$dir\fqapp.exe"
    $shortcut.WorkingDirectory = $top
    $shortcut.Save()
    $fixed = @($link,"$dir\fqapp.exe","$dir\versions\A\fqapp.exe","$dir\versions\A\fixture.dll")
    $before = (Get-FileHash -LiteralPath $fixed).Hash -join ','
    Write-Probe "$dir\profile\fixture.txt" '25'
    Write-Probe "$probe\mode" $mode
    Write-Probe "$probe\fault" $fault
    if ($mode -eq 'stale') {
        Write-Probe "$state\request" '1234'
    } elseif ($mode -eq 'torn') {
        Write-Probe "$state\active" 'tri'
    } else {
        Write-Probe "$probe\update" 'go'
    }
    $block = $null
    if ($mode -eq 'locked') {
        $block = [IO.File]::Open("$state\staging.lock",'OpenOrCreate','ReadWrite','None')
    } elseif ($mode -eq 'denied') {
        Write-Probe "$state\active" 'A'
        [IO.File]::SetAttributes("$state\active",'ReadOnly')
    } elseif ($mode -eq 'busy-journal') {
        $block = [IO.File]::Open("$state\active",'OpenOrCreate','ReadWrite','None')
    }
    try {
        $process = Open-Shortcut
        if ($fault) {
            Wait-Probe { (Read-Probe "$probe\paused") -eq "$($process.Id) $fault" } $fault
            Assert-Probe ($process.MainModule.FileName -eq "$dir\fqapp.exe") 'Wrong launcher'
            $process.Kill()
            Assert-Probe ($process.WaitForExit(5000)) 'Cannot interrupt test supervisor'
            $process.Dispose()
            Write-Probe "$probe\fault" ''
        }
        if ($mode -eq 'hang') {
            if (!$fault) { Wait-Probe { (Read-Probe $events).Contains('timeout B') } 'timeout' }
            Wait-Launcher (Open-Shortcut) 13
            Assert-Probe (([regex]::Matches((Read-Probe $events),'child A ')).Count -eq 1) 'Concurrent writer'
        }
        if ($mode -in 'locked','denied') {
            Wait-Probe { (Read-Probe $events).Contains('trial-error') } 'staging lock failure'
        }
        if ($mode -eq 'busy-journal') {
            Wait-Probe { (Read-Probe $events).Contains('state-error') } 'journal lock failure'
        }
    } finally {
        if ($mode -eq 'hang') { Write-Probe "$probe\release" 'yes' }
        if ($mode -eq 'denied') { [IO.File]::SetAttributes("$state\active",'Normal') }
        if ($null -ne $block) { $block.Dispose() }
    }
    if (!$fault) { Wait-Launcher $process $(if ($mode -eq 'exit-A') {14} else {0}) }
    Wait-Probe {
        try {
            $lease = [IO.File]::Open("$state\exclusive",'Open','ReadWrite','None')
            $lease.Dispose()
            return $true
        } catch [IO.IOException] { return $false }
    } 'child exit'
    if ($mode -eq 'broken') {
        Assert-Probe ((Read-Probe "$state\active") -eq 'B') 'Initial commit failed'
        Write-Probe "$dir\versions\B\fixture.dll" 'corrupted'
    }
    Write-Probe "$probe\last" ''
    Wait-Launcher (Open-Shortcut)
    $progress = if ($mode -eq 'write') {'75'} else {'25'}
    Assert-Probe ((Read-Probe "$probe\last") -eq "$expected$progress") 'Wrong slot or lost data'
    $history = Read-Probe $events
    if ($mode -in 'stale','torn','locked','denied','busy-journal','exit-A','wrong','missing') {
        Assert-Probe (!$history.Contains('child B ')) 'Unsafe B launch'
    }
    if ($mode -eq 'hang' -and !$fault) {
        Assert-Probe ($history -match '(?s)exit B 43.*child A ') 'Premature rollback'
    }
    if ($expected -eq 'B') {
        Assert-Probe ($history.Contains('committed B')) 'Missing commit'
    } elseif ($mode -ne 'wrong') {
        Assert-Probe ([IO.File]::Exists("$state\rollback.txt")) 'Missing rollback notice'
    }
    Assert-Probe ($before -eq ((Get-FileHash -LiteralPath $fixed).Hash -join ',')) 'Original files changed'
    "$caseName PASS reopened=$expected" | Tee-Object -FilePath "$top\results.txt" -Append
}

Test-Launcher '01-pending' good 'trial B'
Test-Launcher '02-bad-slot' missing
Test-Launcher '03-early-exit' crash
Test-Launcher '04-after-spawn' good 'after-spawn'
Test-Launcher '05-before-commit' good 'before-commit'
Test-Launcher '06-after-commit' good 'committed B' B
Test-Launcher '07-rollback' crash rollback
Test-Launcher '08-timeout' hang
Test-Launcher '09-orphan-lock' hang 'after-spawn'
Test-Launcher '10-torn' torn
Test-Launcher '11-write' write
Test-Launcher '12-success' good '' B
Test-Launcher '13-stale-request' stale
Test-Launcher '14-wrong-request' wrong
Test-Launcher '15-wrong-receipt' bad-pid
Test-Launcher '16-exit-A' exit-A
Test-Launcher '17-locked' locked
Test-Launcher '18-broken-committed' broken
Test-Launcher '19-read-only' denied
Test-Launcher '20-busy-journal' busy-journal
