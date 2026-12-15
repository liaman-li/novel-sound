$ErrorActionPreference = 'Stop'
if ($env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:GITHUB_REPOSITORY -ne 'liaman-li/novel-sound') {throw 'Requires the hosted test environment'}
$payload = Join-Path $env:RUNNER_TEMP payload
New-Item -ItemType Directory -Path $payload | Out-Null
$main = Join-Path $pwd 'lib/main.dart'
$original = [IO.File]::ReadAllText($main)
foreach ($kind in 'kit','probe') {
    if ($kind -eq 'probe') {
        if (!$original.Contains('// PORTABLE_TEST_HOOK') -or !$original.Contains('WindowsPortableProfile.current.confirm();')) { throw 'Missing test hook' }
        Copy-Item "$PSScriptRoot/probe.dart" lib/portable_probe.dart
        Copy-Item "$PSScriptRoot/drive.dart" lib/portable_drive.dart
        $text = "import 'portable_probe.dart'; import 'portable_drive.dart';" + [Environment]::NewLine + $original
        $text = $text.Replace('// PORTABLE_TEST_HOOK','await runPortableProbe();')
        $text = $text.Replace('WindowsPortableProfile.current.confirm();','WindowsPortableProfile.current.confirm(); unawaited(drivePortableCheck());')
        [IO.File]::WriteAllText($main, $text)
    }
    foreach ($id in 1,2) {
        $defines = @('FQAPP_BUILD_CHANNEL=experimental',"FQAPP_BUILD_SHA=$env:GITHUB_SHA",
            "FQAPP_BUILD_REPOSITORY=$env:GITHUB_REPOSITORY","FQ_PORTABLE_BUILD=$id")
        $encoded = ($defines | ForEach-Object {[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($_))}) -join ','
        flutter assemble --no-version-check --output=build -dTargetPlatform=windows-x64 -dTrackWidgetCreation=false -dBuildMode=release '-dTargetFile=lib/main.dart' -dTreeShakeIcons=false -dDartObfuscation=false "--DartDefines=$encoded" release_bundle_windows-x64_assets
        if ($LASTEXITCODE) { throw "Flutter assembly failed for $kind $id" }
        Copy-Item -LiteralPath 'build/windows/app.so' -Destination "$payload/$kind-$id.so"
        Get-FileHash -LiteralPath "$payload/$kind-$id.so" | Format-List
    }
}
$hashes = @(Get-ChildItem $payload -File | Get-FileHash | Select-Object -ExpandProperty Hash -Unique)
if ($hashes.Count -ne 4) { throw 'Expected four distinct AOT payloads' }
