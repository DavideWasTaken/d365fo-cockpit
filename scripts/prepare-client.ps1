# Prepares everything a client needs, in order: build, runtime folder, database, MCP index, exact references, tests. Safe to run again.
#   .\prepare-client.ps1 -Client Contoso
param([Parameter(Mandatory)][string]$Client)
$ErrorActionPreference = 'Stop'
$root = if ($env:D365_ROOT) { $env:D365_ROOT } else { 'C:\D365' }
$cfg = Get-Content "$root\clients\$Client\client.json" -Raw | ConvertFrom-Json
if (-not $cfg.packages) { throw "$Client has no packages yet. Choose them with set-packages.ps1 -Client $Client" }
function Invoke-Step([string]$Script, [string[]]$More) {
    powershell -NoProfile -ExecutionPolicy Bypass -File "$PSScriptRoot\$Script" -Client $Client @More
    if ($LASTEXITCODE -ne 0) { throw "$Client : $Script failed, see above." }
}
Invoke-Step 'build.ps1' '-Changed'
$runtime = Test-Path "$root\versions\$($cfg.version)\runtime\bin\SyncEngine.exe"
if ($runtime) {
    Invoke-Step 'prepare-runtime.ps1'
    Invoke-Step 'sync-database.ps1' '-Changed'
} else { Write-Host "$Client : version $($cfg.version) has no runtime, so no local database and no tests" }
Invoke-Step 'prepare-mcp.ps1'
Invoke-Step 'prepare-references.ps1'
if ($runtime) { Invoke-Step 'run-tests.ps1' }   # last, so a failing test does not leave the client without its index
Write-Host "$Client : ready"
