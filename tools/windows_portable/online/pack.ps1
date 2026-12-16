# No repository write permission or release credentials in this job.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
if (!$IsWindows -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or
    $env:GITHUB_REPOSITORY -ne 'liaman-li/novel-sound' -or
    $env:GITHUB_REF_NAME -ne 'verify/windows-online-lab') { throw 'Hosted verification branch required' }
$work = $env:RUNNER_TEMP
$tools = Join-Path $work 'lab-sign'
$dest = (New-Item -ItemType Directory -Path "$work/public").FullName
$archive = 'fqapp-windows-portable-v1.0.207.zip'
$revs = @('', 'df3bb0a3371739a02a5eae36d865372808c48109', '0712c0e5acf6ac1478aa2d91cd014a0d7d64a7ef', '99829af6371ad1875857d07703ebdefe3b0f39dc')
$metadata = [ordered]@{}
function Get-Digest([string]$File) { (Get-FileHash -LiteralPath $File).Hash.ToLowerInvariant() }
function Invoke-Signature([string[]]$Arguments) {
    $key.ToXmlString($true) | & "$tools/Signer.exe" @Arguments
    if ($LASTEXITCODE) { throw "Trial signature failed for stage $i" }
}
$key = [Security.Cryptography.RSA]::Create(3072)
try {
    & "$PSScriptRoot/../build.ps1" -PublicKey $key.ToXmlString($false) -OutDir $tools -OnlineLab
    foreach ($i in 1,2,3) {
        $native = "$work/lab-native-$i/runtime.zip"
        $so = "$work/lab-reader-$i/app.so"
        $payload = "$work/base$i"
        [IO.Compression.ZipFile]::ExtractToDirectory($native,$payload)
        if (Test-Path "$payload/data/app.so") { throw 'Unexpected AOT' }
        Copy-Item -LiteralPath $so -Destination "$payload/data/app.so"
        $release = "$work/pack$i"
        Invoke-Signature @('pack','preview',$revs[$i],'1.0.207',$native,$payload,$release)
        $zip = Join-Path $release $archive
        [IO.Compression.ZipFile]::ExtractToDirectory($zip,"$release/unpacked")
        $slot = "$release/unpacked/versions/A"
        $target = Get-Digest "$slot/slot.signed"
        if ((Get-Digest "$slot/data/app.so") -ne (Get-Digest $so)) { throw 'Mismatched AOT' }
        $metadata["$i"] = [ordered]@{
            revision = $revs[$i]; id = $target; code = Get-Digest $so
            core = Get-Digest "$slot/fqapi_core.dll"; runtime = Get-Digest $native
            archive = Get-Digest $zip; length = (Get-Item -LiteralPath $zip).Length
        }
        if ($i -eq 1) {
            Copy-Item -LiteralPath $zip -Destination "$dest/starter.zip"
        } else {
            Invoke-Signature @('approve',$zip,(Get-Digest $zip),$target,$prior,$source)
            Copy-Item -LiteralPath $zip -Destination "$dest/$i-$archive"
            Copy-Item -LiteralPath "$zip.signed" -Destination "$dest/$i-$archive.signed"
        }
        $prior = $slot
        $source = $target
    }
} finally { $key.Dispose() }
if ($metadata['2'].core -eq $metadata['3'].core -or
    @($metadata.Values.code | Select-Object -Unique).Count -ne 3) { throw 'Reused build' }
$metadata | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath "$dest/proof.json" -Encoding utf8NoBOM
Get-Content "$dest/proof.json"
Write-Output "PROOF $(Get-Digest "$dest/proof.json")"
"proof=$(Get-Digest "$dest/proof.json")" >> $env:GITHUB_OUTPUT
"starter=$(Get-Digest "$dest/starter.zip")" >> $env:GITHUB_OUTPUT
