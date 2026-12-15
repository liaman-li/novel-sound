param([ValidateSet('fetch','smoke','compile','data')] [string]$phase)
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or
    $env:GITHUB_REPOSITORY -ne 'liaman-li/novel-sound' -or $env:GITHUB_REF_NAME -ne 'verify/windows-ab-recovery-20261215') {
    throw 'Only for this experiment on a fresh hosted Windows runner'
}
$lab = Join-Path $env:RUNNER_TEMP 'ab test 中文 #'
$s = "$lab\lab-state"
$link = "$lab\AB test.lnk"
$events = "$s\events.txt"
function Put-Text($file,$value) {[IO.File]::WriteAllText($file,$value,[Text.UTF8Encoding]::new($false))}
function Read-Text($file) {if ([IO.File]::Exists($file)) {return [IO.File]::ReadAllText($file)}; return ''}
function Require-True($condition,$label) { if (!$condition) {throw $label} }
function Open-Entry {
    $start=[Diagnostics.ProcessStartInfo]::new()
    $start.UseShellExecute=$true
    $start.FileName=$link
    $p=[Diagnostics.Process]::Start($start)
    Require-True ($null -ne $p) 'No shortcut process'
    Wait-Check $p { $p.Refresh(); $null -ne $p.MainModule } 'launcher module not yet visible'
    Require-True ($p.MainModule.FileName -eq "$lab\fqapp.exe") 'Unexpected shortcut process'
    return $p
}
function Wait-Check($proc,[scriptblock]$predicate,$reason) {
    $t=[Diagnostics.Stopwatch]::StartNew()
    while ($t.Elapsed.TotalSeconds -lt 100) {
        if (& $predicate) {return}
        if ($proc.HasExited) {throw "$reason exited=$($proc.ExitCode)"}
        Start-Sleep -Milliseconds 120
    }
    throw "Wait timed out $reason"
}
function Record-Child($launcher,$which) {
    $pattern="(?m)^$($launcher.Id) child $which (\d+)"
    Wait-Check $launcher { (Read-Text $events) -match $pattern } 'missing child'
    $number=[regex]::Match((Read-Text $events),$pattern).Groups[1].Value
    $child=Get-Process -Id $number
    Wait-Check $child { $child.Refresh(); $null -ne $child.MainModule } 'child module not yet visible'
    Require-True ($child.Path -eq "$lab\versions\$which\fqapp.exe") 'unexpected app path'
    return $child
}
function Check-End($launcher,$slot) {
    Require-True ($launcher.WaitForExit(110000)) 'launcher timeout'
    Require-True ($launcher.ExitCode -eq 0) "launcher failed $($launcher.ExitCode)"
    $record=Read-Text $events
    Require-True ($record.Contains("$($launcher.Id) ready $slot") -and $record.Contains("$($launcher.Id) exit $slot 0")) 'missing health confirmation or clean exit'
}
if ($phase -eq 'fetch') {
    New-Item -ItemType Directory -Path $s | Out-Null
    foreach ($spec in @(
        @{slot='A';id='46907650852';hash='D9432D4BCF58E4D38EC02B74C84D77501D218A9AE41D31398F8F5E337FF9ACA9'},
        @{slot='B';id='47604337223';hash='0DA552C1149978FA09C886BC20695715C18290B0419BFE0958F8BDD00F594A59'})) {
        $out=Join-Path $env:RUNNER_TEMP "zip-$($spec.slot)"
        gh run download $spec.id -R liaman-li/novel-sound --name fqapp-windows-x64-preview --dir $out
        Require-True ($LASTEXITCODE -eq 0) 'artifact missing'
        $zip=Join-Path $out 'fqapp-windows-x64-preview.zip'
        Require-True ((Get-FileHash -LiteralPath $zip).Hash -eq $spec.hash) 'unverified package'
        [IO.Compression.ZipFile]::ExtractToDirectory($zip,"$lab\versions\$($spec.slot)")
        Write-Output "Pinned $($spec.slot) $($spec.hash)"
    }
    return
}
if ($phase -eq 'smoke') {
    g++ -std=c++17 -O1 -static -municode -mwindows "$PSScriptRoot\entry.cpp" -lole32 -luuid -o "$env:RUNNER_TEMP\entry.exe"
    Require-True ($LASTEXITCODE -eq 0) 'native entry build'
    Copy-Item -LiteralPath "$env:RUNNER_TEMP\entry.exe" -Destination "$lab\fqapp.exe"
    $make=Start-Process -FilePath "$lab\fqapp.exe" -ArgumentList '--make-test-shortcut' -WindowStyle Hidden -Wait -PassThru
    Require-True ($make.ExitCode -eq 0) 'IShellLinkW creation failed'
    Put-Text "$s\link.sha" (Get-FileHash -LiteralPath $link).Hash
    Put-Text "$s\A.confirmed" 'AB1:verified:A'
    Put-Text "$s\kind" 'flutter'
    Put-Text "$s\trial" 'idle'
    foreach ($which in 'A','B') {
        # Original binaries do not implement the test handshake. Select each
        # in isolation and verify the window and clean exit externally.
        if ($which -eq 'B') {Put-Text "$s\B.confirmed" 'AB1:verified:B'}
        $p=Open-Entry
        $child=Record-Child $p $which
        Wait-Check $child { $child.Refresh(); $child.MainWindowHandle -ne 0 -and $child.Responding } "window $which"
        Start-Sleep -Seconds 4
        $child.Refresh()
        Require-True (!$child.HasExited -and $child.Responding) 'not responsive'
        $loaded=@($child.Modules | ForEach-Object {$_.FileName})
        foreach ($dll in 'flutter_windows.dll','fqapi_core.dll') {
            Require-True ($loaded -contains "$lab\versions\$which\$dll") "not loaded $dll"
        }
        Require-True ($child.CloseMainWindow()) "could not request close $which"
        Require-True ($child.WaitForExit(25000)) "original did not exit $which"
        Require-True ($p.WaitForExit(10000)) 'original supervisor did not exit'
        # Only the native parent owns the original CreateProcess handle.
        $expectedCode=if ($which -eq 'A'){15}else{14}
        Require-True ($p.ExitCode -eq $expectedCode) "unexpected original acknowledgement $($p.ExitCode)"
        Require-True ((Read-Text $events) -match "(?m)^$($p.Id) exit $which 0\r?$") "non-zero original exit $which"
        Write-Output "ORIGINAL $which PASS window responsive, engine and core local, normal exit"
    }
    Put-Text "$s\B.confirmed" ''
    return
}
if ($phase -eq 'compile') {
    flutter precache --windows
    Require-True ($LASTEXITCODE -eq 0) 'precache'
    foreach ($which in 'A','B') {
        Push-Location "$env:GITHUB_WORKSPACE\src$which"
        try {
            $rev=git rev-parse HEAD
            Write-Output "Assembling $which $rev"
            flutter pub get --enforce-lockfile
            Require-True ($LASTEXITCODE -eq 0) 'pub get'
            $sourcetext=[IO.File]::ReadAllText("$pwd\lib\main.dart")
            $hook='if (mounted) _scheduleLegacyUiNotice();'
            Require-True ($sourcetext.Contains($hook)) 'missing root hook'
            $patched=$sourcetext.Replace($hook,"if (mounted) await ab.observe('$which');")
            Put-Text "$pwd\lib\main.dart" ("import 'ab_observe.dart' as ab;"+[Environment]::NewLine+$patched)
            Copy-Item -LiteralPath "$PSScriptRoot\observe.dart" -Destination lib/ab_observe.dart
            $defines=(@('FQAPP_BUILD_CHANNEL=ci',"FQAPP_BUILD_SHA=$rev") | ForEach-Object {[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($_))}) -join ','
            flutter assemble --no-version-check --output=build -dTargetPlatform=windows-x64 -dTrackWidgetCreation=false -dBuildMode=release '-dTargetFile=lib/main.dart' -dTreeShakeIcons=false -dDartObfuscation=false "--DartDefines=$defines" release_bundle_windows-x64_assets
            Require-True ($LASTEXITCODE -eq 0) 'flutter assemble'
            $payload="$lab\versions\$which\data\app.so"
            Copy-Item -LiteralPath $payload -Destination "$s\$which.original"
            Copy-Item -LiteralPath "$pwd\build\windows\app.so" -Destination $payload -Force
            Write-Output "$which observed AOT $((Get-FileHash -LiteralPath $payload).Hash)"
        } finally {Pop-Location}
    }
    return
}
if ($phase -eq 'data') {
    $old=(Get-FileHash -LiteralPath "$lab\versions\A\data\app.so").Hash
    Put-Text "$s\step" 'seed'
    Check-End (Open-Entry) A
    Put-Text "$s\step" 'write'
    Put-Text "$s\trial" 'requested'
    Put-Text "$s\fault" 'rollback-begin'
    $p=Open-Entry
    $b=Record-Child $p B
    Wait-Check $b { (Read-Text "$s\written") -eq "$($b.Id)" } 'waiting for B to persist test records'
    $b.Kill()
    Require-True ($b.WaitForExit(12000)) 'B still alive'
    Wait-Check $p {(Read-Text $events).Contains("$($p.Id) rollback-begin")} 'no rollback'
    $p.Kill()
    Require-True ($p.WaitForExit(12000)) 'supervisor still alive'
    Put-Text "$s\fault" ''
    Put-Text "$s\step" 'readback'
    Check-End (Open-Entry) A
    Put-Text "$s\step" 'commit'
    Put-Text "$s\trial" 'requested'
    Check-End (Open-Entry) B
    Put-Text "$s\step" 'reopen'
    Check-End (Open-Entry) B
    Require-True ($old -eq (Get-FileHash -LiteralPath "$lab\versions\A\data\app.so").Hash) 'A changed'
    Require-True ((Read-Text "$s\link.sha") -eq (Get-FileHash -LiteralPath $link).Hash) 'shortcut changed'
    Require-True ((Read-Text "$s\B.confirmed") -eq 'AB1:verified:B') 'commit missing'
    Write-Output 'PASS unchanged shortcut A -> interrupted B -> interrupted rollback -> A reads B -> B -> B'
}
