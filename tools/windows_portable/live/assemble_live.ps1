$ErrorActionPreference='Stop'
if ($env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:GITHUB_REPOSITORY -ne 'liaman-li/novel-sound') {throw 'Requires the hosted test environment'}
& "$PSScriptRoot/inject.ps1" -Lib (Resolve-Path lib).Path
dart analyze lib/portable_online.dart lib/pages/reader_page.dart lib/pages/search_page.dart lib/main.dart
if ($LASTEXITCODE) { throw "Reader probe analysis failed" }
$target=Join-Path $env:RUNNER_TEMP online
New-Item -ItemType Directory -Path $target | Out-Null
foreach ($id in 1,2) {
    $defines = @('FQAPP_BUILD_CHANNEL=experimental',"FQAPP_BUILD_SHA=$env:GITHUB_SHA",
        "FQAPP_BUILD_REPOSITORY=$env:GITHUB_REPOSITORY","FQ_PORTABLE_BUILD=$id")
    $encoded = ($defines | ForEach-Object {[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($_))}) -join ','
    flutter assemble --no-version-check --output=build -dTargetPlatform=windows-x64 -dTrackWidgetCreation=false -dBuildMode=release '-dTargetFile=lib/main.dart' -dTreeShakeIcons=false -dDartObfuscation=false "--DartDefines=$encoded" release_bundle_windows-x64_assets
    if ($LASTEXITCODE) { throw "Online reader trial assembly failed for $id" }
    Copy-Item -LiteralPath 'build/windows/app.so' -Destination "$target/live-$id.so"
}
