param([switch]$Online)
$ErrorActionPreference = 'Stop'
if ($env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:GITHUB_REPOSITORY -ne 'liaman-li/novel-sound' -or
    $env:GITHUB_REF_NAME -ne 'feat/windows-portable-updater-lab') { throw 'Hosted test branch required' }
$work = $env:RUNNER_TEMP
$kinds = if ($Online) { 'live' } else { 'kit','probe' }
$payload = if ($Online) { 'portable-reader-live' } else { 'portable-payload' }
foreach ($kind in $kinds) {
    $base = "$work\$kind-app"
    foreach ($id in 1,2) {
        $dir = "$base-$id"
        [IO.Compression.ZipFile]::ExtractToDirectory("$work\portable-runtime\runtime.zip", $dir)
        Copy-Item -LiteralPath "$work\$payload\$kind-$id.so" -Destination "$dir\data\app.so"
    }
    $output = "$work\$kind-signed"
    & "$PSScriptRoot\pack.ps1" -A "$base-1" -B "$base-2" -OutDir $output -TestHooks:($kind -ne 'kit')
    if ($LASTEXITCODE) { throw "Failed to sign $kind" }
    if ($kind -eq 'kit') {
        $zip = "$work\Fqapp-Portable-Windows-x64-Test.zip"
        [IO.File]::WriteAllText("$output\使用说明.txt", [IO.File]::ReadAllText("$PSScriptRoot\使用说明.txt"),[Text.UTF8Encoding]::new($true))
        [IO.Compression.ZipFile]::CreateFromDirectory($output,$zip,'Optimal',$false,[Text.Encoding]::UTF8)
        $digest = (Get-FileHash -LiteralPath $zip).Hash
        Write-Output "KIT SHA256 $digest"
        [IO.File]::WriteAllText("$zip.sha256", "$digest  Fqapp-Portable-Windows-x64-Test.zip" + [Environment]::NewLine)
    }
}
