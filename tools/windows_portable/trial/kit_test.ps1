# Exercise the exact, uninstrumented ZIP that will be uploaded. Run with pwsh.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
if (!$IsWindows -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or
    $env:GITHUB_REPOSITORY -ne 'liaman-li/novel-sound' -or
    $env:GITHUB_REF -ne 'refs/heads/verify/windows-portable-abc') {
    throw 'Requires the disposable hosted Windows VM on the fork verification branch'
}
$kit = Join-Path $env:RUNNER_TEMP 'Fqapp-Portable-Windows-x64-ABC.zip'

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
        Start-Sleep -Milliseconds 40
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
# The same supervisor starts A twice. Only count events after the last request.
function Find-Child($supervisor,$slot,$offset) {
    $pattern = [regex]"(?m)^$($supervisor.Id) child $slot (\d+)\r?$"
    $found = @{}
    Wait-Until $supervisor {
        $log = Read-Text $events
        if ($log.Length -le $offset) {return $false}
        $found.match = $pattern.Match($log, $offset)
        return $found.match.Success
    } "new child $slot"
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
# WScript.Shell.TargetPath rejects Chinese names on an English runner.
# Use the Unicode Windows shortcut interface, keeping the non-ASCII test.
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.ComTypes;
public static class KitLink {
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

function Digest($path) {
    return (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant()
}
function Check-Entry {
    Require-True ((Digest "$lab\fqapp.exe") -eq $launcherHash -and (Digest $link) -eq $linkHash) 'Launcher or shortcut changed'
}
function Check-Slot($version) {
    $dir = "$lab\versions\$($version.slot)"
    $index = "$dir\slot.signed"
    Require-True ((Digest $index) -eq $version.id) "Wrong signed build in $dir"
    $inventory = [IO.File]::ReadAllLines($index)
    Require-True ($inventory[1] -eq 'fqapp-slot-v1 windows-x64 liaman-li/novel-sound trial') 'Not a trial slot'
    $aot = Digest "$dir\data\app.so"
    $entry = @($inventory -match ' data/app\.so$')
    Require-True ($entry.Count -eq 1 -and $entry[0].StartsWith("$aot ")) "Wrong Flutter AOT in $dir"
    Require-True ($version.aot -eq $aot) "Flutter AOT does not match the expected CI build in $dir"
}
function Confirm-Running($number,$offset) {
    $version = $builds[$number]
    $slot = $version.slot
    $child = Find-Child $parent $slot $offset
    Wait-Healthy $parent $child $slot $offset
    Wait-Until $child {
        (Read-Text $active) -eq $slot -and (Read-Text $committed) -eq "$slot $($version.id)"
    } "committed build $number"
    Check-Slot $version
    Check-Entry
    Require-True (!$parent.HasExited -and !$child.HasExited -and ![IO.File]::Exists($request)) 'Session ended or stale request'
    Write-Host "$scenario build=$number slot=$slot pid=$($child.Id) AOT=$($version.aot)"
    return $child
}

# Drive the existing helper protocol directly. No changes to Flutter or the launcher.
function Invoke-Helper($option,$from,$offer) {
    $start = [Diagnostics.ProcessStartInfo]::new("$lab\fqapp.exe")
    $start.UseShellExecute = $false
    $start.WorkingDirectory = $lab
    $start.RedirectStandardInput = $true
    $start.RedirectStandardOutput = $true
    $start.Environment['FQ_PORTABLE_ROOT'] = $lab
    $start.Environment['FQ_PORTABLE_SLOT'] = $from.slot
    $start.Environment['FQ_PORTABLE_ID'] = (Read-Text $committed).Split(' ')[1]
    $start.ArgumentList.Add($option)
    foreach ($item in $offer) { $start.ArgumentList.Add($item) }
    $helper = [Diagnostics.Process]::Start($start)
    $read = $helper.StandardOutput.ReadToEndAsync()
    Require-True ($helper.WaitForExit(90000)) "Helper timeout $option"
    $result = $read.GetAwaiter().GetResult()
    $lines = $result -split '\r?\n'
    Require-True ($helper.ExitCode -eq 0 -and $lines -contains "AVAILABLE $($offer[6])") "Helper failure $option $result"
    if ($option -eq '--stage') {
        Require-True ($lines -contains "PROGRESS $($offer[6]) $($offer[6])" -and
            $lines -contains 'VERIFY' -and $lines -contains 'STAGED') "Incomplete transfer $result"
    }
}
function Request-Upgrade($child,$number) {
    $from = $builds[($number - 1)]
    $to = $builds[$number]
    $index = [IO.File]::ReadAllLines("$lab\versions\$($from.slot)\slot.signed")
    $revision = $index[2].Split(' ')[1]
    $release = $to.feed[2].Split(' ')
    $offer = @('preview', $revision, $release[1], $release[2], $release[3], $to.feed[5], $to.feed[6], $to.proof)
    Invoke-Helper '--check' $from $offer
    Invoke-Helper '--stage' $from $offer
    Require-True ((Digest "$lab\state\$($to.slot).signed") -eq $to.proof) 'Wrong staged proof'
    Check-Slot $from
    Check-Slot $to
    Check-Entry
    Require-True (!$child.HasExited -and (Read-Text $active) -eq $from.slot -and
        (Read-Text $committed) -eq "$($from.slot) $($from.id)") 'Stage changed the running build'
    Put-Text $request "$($child.Id) $($to.proof)"
    $offset = (Read-Text $events).Length
    Close-Child $child
    return $offset
}

function Test-Archive($scenario) {
    $lab = Join-Path $env:RUNNER_TEMP "体验包 # $scenario"
    $link = "$lab\Original.lnk"
    $active = "$lab\state\active"
    $committed = "$lab\state\committed"
    $events = "$lab\state\events.log"
    $request = "$lab\state\request"
    $warning = "$lab\state\rollback.txt"
    Require-True (!(Test-Path -LiteralPath $lab)) 'Test directory already exists'
    [IO.Compression.ZipFile]::ExtractToDirectory($kit, $lab)
    [KitLink]::Create("$lab\fqapp.exe",$env:RUNNER_TEMP,$link)
    $launcherHash = Digest "$lab\fqapp.exe"
    $linkHash = Digest $link
    $builds = @{ 1 = @{ slot = 'A'; id = (Digest "$lab\versions\A\slot.signed"); aot = $originalAot[1] } }
    foreach ($number in 2,3) {
        $archive = "$lab\updates\$number\fqapp-windows-portable-v1.0.207.zip"
        $feed = [IO.File]::ReadAllLines("$archive.signed")
        Require-True ($feed[1] -eq 'fqapp-feed-v1 windows-x64 liaman-li/novel-sound trial') 'Not a trial update'
        Require-True ($feed[2] -match '^preview [a-f0-9]{40} 1\.0\.207 ' -and
            $feed[5] -eq (Digest $archive) -and $feed[6] -eq [string]([IO.FileInfo]$archive).Length) 'Bad bundled release'
        $builds[$number] = @{
            slot = if ($number -eq 2) {'B'} else {'A'}
            id = $feed[3]; aot = $originalAot[$number]; feed = $feed; proof = (Digest "$archive.signed")
        }
    }
    try {
        $parent = Start-Shortcut
        $one = Confirm-Running 1 0
        $two = Confirm-Running 2 (Request-Upgrade $one 2)
        if ($scenario -eq 'interrupted') {
            # Deny replacement of the journal only. It remains readable by both
            # helper and launcher, and cannot be committed during the fault.
            $pin = [IO.File]::Open($committed,'Open','Read','ReadWrite')
            try {
                $offset = Request-Upgrade $two 3
                $trial = Find-Child $parent 'A' $offset
                Require-True ((Read-Text $active) -eq 'trial-B') 'Missed trial of build 3'
                Stop-Exact $parent "$lab\fqapp.exe"
                Stop-Exact $trial "$lab\versions\A\fqapp.exe"
            } finally { $pin.Dispose() }
            Require-True ((Read-Text $active) -eq 'trial-B' -and
                (Read-Text $committed) -eq "B $($builds[2].id)") 'Missing interrupted state'
            Check-Slot $builds[3]
            Check-Entry
            $offset = (Read-Text $events).Length
            $parent = Start-Shortcut
            $two = Confirm-Running 2 $offset
            Require-True ((Read-Text $warning) -eq 'interrupted') 'No interruption recovery recorded'
            Write-Host 'Original shortcut restored build 2 after interrupted trial of build 3'
        }
        $three = Confirm-Running 3 (Request-Upgrade $two 3)
        Close-Child $three
        Wait-End $parent
        $offset = (Read-Text $events).Length
        $parent = Start-Shortcut
        $reopened = Confirm-Running 3 $offset
        Check-Slot $builds[2]
        Require-True (![IO.File]::Exists($warning)) 'Unexpected rollback'
        Close-Child $reopened
        Wait-End $parent
        Check-Entry
        Write-Host "$scenario PASS - same shortcut cold-started 3, previous build 2 intact"
    } catch {
        Write-Host (Read-Text $events)
        throw
    }
}
$originalHash = Digest $kit
# Pin the original pre-packaging payloads, independent of the ZIP and its inventories.
$originalAot = @{}
foreach ($stage in 1,2,3) {
    $hash = Digest "$env:RUNNER_TEMP\portable-kit\kit-$stage.so"
    Require-True ($originalAot.Values -notcontains $hash) 'Expected three distinct Flutter builds'
    $originalAot[$stage] = $hash
}
Test-Archive 'continuous'
Test-Archive 'interrupted'
Require-True ((Digest $kit) -eq $originalHash) 'Outer archive changed'
Write-Host "Validated final ZIP SHA256=$originalHash"
