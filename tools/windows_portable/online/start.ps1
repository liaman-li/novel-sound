param([Parameter(Mandatory)][string]$Scenario)
$ErrorActionPreference = 'Stop'
if ($env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:GITHUB_REPOSITORY -ne 'liaman-li/novel-sound' -or
    $env:GITHUB_REF_NAME -ne 'verify/windows-online-lab') { throw 'Hosted lab only' }
$base = 'https://github.com/liaman-li/novel-sound/releases/download/win-online-lab-49772787830'
foreach ($file in 'proof.json','starter.zip') {
    $hash = if ($file -eq 'starter.zip') { $env:STARTER_DIGEST } else { $env:PROOF_DIGEST }
    $path = Join-Path $env:RUNNER_TEMP $file
    if ($hash -cnotmatch '^[a-f0-9]{64}$' -or (Test-Path -LiteralPath $path)) { throw 'Missing digest or dirty runner' }
    curl.exe --silent --fail --location --proto '=https' --proto-redir '=https' --max-redirs 2 --retry 4 --max-time 150 --output $path "$base/$file"
    if ($LASTEXITCODE -or (Get-FileHash -LiteralPath $path).Hash -ne $hash) { throw "Initial asset verification failed for $file" }
    Write-Host "Verified $file $hash"
}
& "$PSScriptRoot/run.ps1" -Scenario $Scenario
