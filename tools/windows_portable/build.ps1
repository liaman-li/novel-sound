# Compile the fixed launcher and a separate signing tool using ONLY a public
# RSA-3072 key. This does not sign anything or change the normal Windows ZIP.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$PublicKey,
    [Parameter(Mandatory)][string]$OutDir,
    [switch]$Bundle,
    [switch]$Probe,
    [switch]$OnlineLab
)
$ErrorActionPreference = 'Stop'
if ($PublicKey -cnotmatch '\A<RSAKeyValue><Modulus>[A-Za-z0-9+/]{512}</Modulus><Exponent>[A-Za-z0-9+/=]{1,12}</Exponent></RSAKeyValue>\z') {
    throw 'Supply a canonical RSA-3072 public key without private parameters.'
}
$compiler = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
$output = (New-Item -ItemType Directory -Path $OutDir -ErrorAction Stop).FullName
$flags = @('/nologo','/optimize+','/platform:x64','/codepage:65001',
    '/r:System.IO.Compression.dll','/r:System.IO.Compression.FileSystem.dll')
if ($OnlineLab -and ($Probe -or $Bundle)) { throw 'Cannot mix lab channels' }
if ($Probe -and !$Bundle) { throw 'Only trial bundles support the live probe' }
if ($Bundle) {
    $flags += if ($Probe) { '/define:PORTABLE_BUNDLE;PORTABLE_TEST' } else { '/define:PORTABLE_BUNDLE' }
}
$trust = Join-Path $output 'Trust.cs'
$package = Join-Path $PSScriptRoot 'Package.cs'
$icon = (Get-Item -LiteralPath "$PSScriptRoot\..\..\windows\runner\resources\app_icon.ico").FullName
[IO.File]::WriteAllText($trust, ('internal static class Trust { public const string PublicKey = "' + $PublicKey + '"; }'))
$extra = @()
if ($OnlineLab) {
    $flags += '/define:PORTABLE_ONLINE;PORTABLE_TEST'
    $extra += "$PSScriptRoot\online\OnlineChannel.cs"
}
& $compiler @flags /target:winexe "/win32icon:$icon" "/out:$output\fqapp.exe" $package $trust "$PSScriptRoot\Launcher.cs" "$PSScriptRoot\Transport.cs" @extra
if ($LASTEXITCODE) { throw 'Launcher compilation failed' }
& $compiler @flags "/out:$output\Signer.exe" $package $trust "$PSScriptRoot\Signer.cs"
if ($LASTEXITCODE) { throw 'Signer compilation failed' }
