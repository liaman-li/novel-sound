# Build a self-contained test pair. No private key, probe, or source file is
# copied to OutDir. TestHooks enables fault injection in a separate CI build.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$A,
    [Parameter(Mandatory)][string]$B,
    [Parameter(Mandatory)][string]$OutDir,
    [switch]$TestHooks
)

$ErrorActionPreference = 'Stop'
$compiler = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
$aPath = (Get-Item -LiteralPath $A).FullName
$bPath = (Get-Item -LiteralPath $B).FullName
$output = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutDir)
if (Test-Path -LiteralPath $output) { throw "Output must be a new directory: $output" }
$temp = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
$scratch = Join-Path $temp ('fq-test-sign-' + [Guid]::NewGuid().ToString('N'))
foreach ($src in @($aPath, $bPath)) {
    foreach ($dst in @($output, $scratch)) {
        if ($dst.StartsWith($src.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)) {
            throw "Packaging must not write inside its inputs"
        }
    }
}
$flags = @('/nologo', '/optimize+', '/platform:x64', '/codepage:65001',
    '/r:System.IO.Compression.dll', '/r:System.IO.Compression.FileSystem.dll',
    '/r:System.Web.Extensions.dll', '/r:System.Windows.Forms.dll')
$package = Join-Path $PSScriptRoot 'Package.cs'
$signer = Join-Path $scratch 'Signer.exe'
$icon = (Get-Item -LiteralPath "$PSScriptRoot\..\..\windows\runner\resources\app_icon.ico").FullName
New-Item -ItemType Directory -Path $scratch | Out-Null
try {
    & $compiler @flags "/out:$signer" $package "$PSScriptRoot\Signer.cs"
    if ($LASTEXITCODE) { throw "Cannot compile the test signer" }
    & $signer $aPath $bPath $output $scratch
    if ($LASTEXITCODE) { throw "Signature or ZIP round-trip failed" }
    if ($TestHooks) { $flags += '/define:PORTABLE_TEST' }
    & $compiler @flags /target:winexe "/win32icon:$icon" "/out:$output\fqapp.exe" $package "$scratch\Trust.cs" "$PSScriptRoot\Launcher.cs" "$PSScriptRoot\Transport.cs"
    if ($LASTEXITCODE) { throw "Launcher compilation failed" }
} finally {
    $item = Get-Item -LiteralPath $scratch
    if ($item.FullName -eq $scratch -and $item.Parent.FullName -eq $temp.TrimEnd('\') -and
        $item.Name -match '^fq-test-sign-[a-f0-9]{32}$' -and !$item.LinkType) {
        Remove-Item -LiteralPath $scratch -Recurse -Force
    }
}
