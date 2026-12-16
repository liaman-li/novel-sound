param([Parameter(Mandatory)][ValidateSet('kit','live')][string]$Kind)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
if (!$IsWindows -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or
    $env:GITHUB_REPOSITORY -ne 'liaman-li/novel-sound' -or
    $env:GITHUB_REF_NAME -ne 'verify/windows-portable-abc') { throw 'Hosted verification branch required' }

$work = $env:RUNNER_TEMP
$tools = Join-Path $work 'sign-tools'
$payload = Join-Path $work 'base'
$runtime = Join-Path $work 'portable-runtime\runtime.zip'
$root = Join-Path $work "$Kind-signed"
$archive = 'fqapp-windows-portable-v1.0.207.zip'
function Invoke-Signature([string[]]$Arguments) {
    $key.ToXmlString($true) | & "$tools\Signer.exe" @Arguments
    if ($LASTEXITCODE) { throw "Test signing failed for $Kind $i" }
}
function Get-Digest([string]$File) { (Get-FileHash -LiteralPath $File).Hash.ToLowerInvariant() }

[IO.Compression.ZipFile]::ExtractToDirectory($runtime,$payload)
if ((Test-Path -LiteralPath "$payload\data\app.so") -or (Test-Path -LiteralPath $root)) { throw 'Expected clean inputs' }
$hashes = @()
$key = [Security.Cryptography.RSA]::Create(3072)
try {
    & "$PSScriptRoot\..\build.ps1" -PublicKey $key.ToXmlString($false) -OutDir $tools -Bundle -Probe:($Kind -eq 'live')
    foreach ($i in 1,2,3) {
        $aot = "$work\portable-$Kind\$Kind-$i.so"
        $hash = Get-Digest $aot
        if ($hash -in $hashes) { throw 'Repeated application build' }
        $hashes += $hash
        Write-Output "AOT $Kind $i $hash"
        Copy-Item -LiteralPath $aot -Destination "$payload\data\app.so" -Force
        $release = Join-Path $work "release$i"
        Invoke-Signature @('pack','preview',("$i" * 40),'1.0.207',$runtime,$payload,$release)
        $zip = Join-Path $release $archive
        $unpacked = if ($i -eq 1) { $root } else { "$release\unpacked" }
        [IO.Compression.ZipFile]::ExtractToDirectory($zip,$unpacked)
        $slot = "$unpacked\versions\A"
        $target = Get-Digest "$slot\slot.signed"
        if ((Get-Digest "$slot\data\app.so") -ne $hash) { throw 'Repacked code mismatch' }
        if ($i -gt 1) {
            Invoke-Signature @('approve',$zip,(Get-Digest $zip),$target,$prior,$source)
            $updates = New-Item -ItemType Directory -Path "$root\updates\$i"
            Copy-Item -LiteralPath $zip,"$zip.signed" -Destination $updates.FullName
        }
        $prior = $slot
        $source = $target
    }
} finally {
    $key.Dispose()
}
if ($Kind -eq 'kit') {
    Copy-Item -LiteralPath "$PSScriptRoot\readme.txt" -Destination "$root\使用说明.txt"
    $kit = Join-Path $work 'Fqapp-Portable-Windows-x64-ABC.zip'
    [IO.Compression.ZipFile]::CreateFromDirectory($root,$kit)
    $digest = Get-Digest $kit
    "$digest  $([IO.Path]::GetFileName($kit))" | Set-Content -LiteralPath "$kit.sha256" -Encoding ascii
    Write-Output "KIT SHA256 $digest"
}
