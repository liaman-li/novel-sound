param([ValidateSet('kit','live')][string]$Kind)
$ErrorActionPreference='Stop'
if ($env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:GITHUB_REPOSITORY -ne 'liaman-li/novel-sound' -or $env:GITHUB_REF_NAME -ne 'verify/windows-portable-abc') {throw 'Hosted validation branch required'}
if ($Kind -eq 'live') {
    & "$PSScriptRoot/../live/inject.ps1" -Lib (Resolve-Path lib).Path
}
dart analyze lib/main.dart lib/services/windows_update_check.dart lib/pages/about_page.dart lib/widgets/windows_portable_update_dialog.dart
if ($LASTEXITCODE) { throw "Application analysis failed" }
if ($Kind -eq 'live') {
    dart analyze lib/portable_online.dart lib/pages/reader_page.dart lib/pages/search_page.dart
    if ($LASTEXITCODE) { throw "Reader probe analysis failed" }
} elseif ((Test-Path lib/portable_online.dart) -or (Select-String -Path lib/main.dart -Pattern 'onlineReaderTrial')) { throw 'Unexpected trial instrumentation' }
$payload=Join-Path $env:RUNNER_TEMP payload
New-Item -ItemType Directory -Path $payload | Out-Null
foreach ($id in 1,2,3) {
    $defines = @('FQAPP_WINDOWS_PORTABLE=true','FQAPP_BUILD_CHANNEL=experimental',"FQAPP_BUILD_SHA=$env:GITHUB_SHA",
        "FQAPP_BUILD_REPOSITORY=$env:GITHUB_REPOSITORY","FQ_TRIAL_STAGE=$id")
    $encoded = ($defines | ForEach-Object {[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($_))}) -join ','
    flutter assemble --no-version-check --output=build -dTargetPlatform=windows-x64 -dTrackWidgetCreation=false -dBuildMode=release '-dTargetFile=lib/main.dart' -dTreeShakeIcons=false -dDartObfuscation=false "--DartDefines=$encoded" release_bundle_windows-x64_assets
    if ($LASTEXITCODE) { throw "Flutter assembly failed for $Kind $id" }
    Copy-Item -LiteralPath 'build/windows/app.so' -Destination "$payload/$Kind-$id.so"
    Write-Output "AOT $Kind $id $((Get-FileHash -LiteralPath "$payload/$Kind-$id.so").Hash)"
}
$hashes = @(Get-ChildItem $payload -File | Get-FileHash | Select-Object -ExpandProperty Hash -Unique)
if ($hashes.Count -ne 3) { throw 'Expected three distinct AOT payloads' }
