# Prepares everything a client needs, in order: build, runtime folder, database, MCP index, exact references, tests. Safe to run again.
#   .\prepare-client.ps1 -Client Contoso
param([Parameter(Mandatory)][string]$Client)
$ErrorActionPreference = 'Stop'
$root = if ($env:D365_ROOT) { $env:D365_ROOT } else { 'C:\D365' }
$cfg = Get-Content "$root\clients\$Client\client.json" -Raw | ConvertFrom-Json
if (-not $cfg.packages) { throw "$Client has no packages yet. Choose them with set-packages.ps1 -Client $Client" }
$runtime = Test-Path "$root\versions\$($cfg.version)\runtime\bin\SyncEngine.exe"
if (-not $runtime) { Write-Host "$Client : version $($cfg.version) has no runtime, so no local database and no tests" }
$steps = @(
    @{ Name = 'Build packages'; Script = 'build.ps1'; Args = @('-Changed') }
    if ($runtime) {
        @{ Name = 'Prepare runtime'; Script = 'prepare-runtime.ps1' }
        @{ Name = 'Synchronize database'; Script = 'sync-database.ps1'; Args = @('-Changed') }
    }
    @{ Name = 'Index X++'; Script = 'prepare-mcp.ps1' }
    @{ Name = 'Prepare exact references'; Script = 'prepare-references.ps1' }
    # Run tests last, so a failing test does not leave the client without its index.
    if ($runtime) { @{ Name = 'Run tests'; Script = 'run-tests.ps1' } }
)
$number = 0
foreach ($step in $steps) {
    $number++
    Write-Host "[Phase $number/$($steps.Count)] $($step.Name) ($($steps.Count - $number) remaining)"
    $more = $step.Args
    powershell -NoProfile -ExecutionPolicy Bypass -File "$PSScriptRoot\$($step.Script)" -Client $Client @more
    if ($LASTEXITCODE -ne 0) { throw "$Client : $($step.Script) failed, see above." }
}
Write-Host "$Client : ready"
