# Tries a new Dynamics version on a client's code, before the client is updated. Works on a copy, on this PC only: it connects to nothing.
#   .\try-version.ps1 -Client Contoso -Version 10.0.49             creates the copy Contoso-10-0-49. Then prepare-client.ps1 on it shows what breaks
#   .\try-version.ps1 -Client Contoso -Version 10.0.49 -Apply      the client was updated: moves Contoso to the new version, with the fixes made in the copy
#   .\try-version.ps1 -Client Contoso -Version 10.0.49 -Remove     deletes the copy and its local database
param(
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9_-]+$')][string]$Client,
    [Parameter(Mandatory)][ValidatePattern('\A[0-9]+(\.[0-9]+)+\z')][string]$Version,
    [switch]$Apply, [switch]$Remove
)
$ErrorActionPreference = 'Stop'
$root = if ($env:D365_ROOT) { $env:D365_ROOT } else { 'C:\D365' }
$clientDir = "$root\clients\$Client"
$copy = "$Client-$($Version.Replace('.', '-'))"
$copyDir = "$root\clients\$copy"
. "$PSScriptRoot\working-copy.ps1"
if ($Apply -and $Remove) { throw 'Specify either Apply or Remove.' }
Assert-LocalPaths "$root\clients", $clientDir, "$clientDir\client.json", $copyDir, "$copyDir\client.json"
$cfg = Get-Content "$clientDir\client.json" -Raw | ConvertFrom-Json
if ($cfg.trialOf) { throw "$Client is itself a trial copy. Use $($cfg.trialOf)." }
if ($cfg.taskOf) { throw 'Start a trial from the parent client, not a task workspace.' }

. "$PSScriptRoot\client-environment.ps1"

if (-not $Apply -and -not $Remove) {
    if ($Version -eq $cfg.version) { throw "$Client is already on $Version." }
    if (-not $cfg.packages) { throw "$Client has no packages yet." }
    if (![IO.Directory]::Exists("$root\versions\$Version")) { throw "Version $Version not found." }
    if (Test-Path -LiteralPath $copyDir) { throw "Client $copy already exists." }
    $readOnly = @($cfg.readOnly | Where-Object { $_ })
    if ($readOnly | Where-Object { $_ -notin $cfg.packages }) { throw 'Read-only package missing from package list.' }
    if ($cfg.packages | Where-Object { $_ -in '.', '..' -or $_.IndexOfAny([IO.Path]::GetInvalidFileNameChars()) -ge 0 }) {
        throw 'Invalid package name.'
    }
    $stage = "$clientDir\.creating-trial-$Version"
    $source = Copy-CockpitSource $clientDir $stage
    # The best practice warnings of today are known already, so the first build shows only those the new version adds.
    foreach ($p in $cfg.packages) {
        $known = "$clientDir\build\projects\$p\best-practices.txt"
        if ([IO.File]::Exists($known)) {
            [IO.Directory]::CreateDirectory("$stage\build\projects\$p") | Out-Null
            [IO.File]::Copy($known, "$stage\build\projects\$p\best-practices.txt")
        }
    }
    Write-CockpitJson "$stage\trial.json" $source
    $new = [ordered]@{
        name = $copy; version = $Version; packages = @($cfg.packages); readOnly = $readOnly
        branchOf = if ($cfg.branchOf) { $cfg.branchOf } else { $Client }
        trialOf = $Client; trialBaseline = (Get-FileHash -LiteralPath "$stage\trial.json").Hash
    }
    if ($cfg.mcpPort) { $new.mcpPort = $cfg.mcpPort }   # retain the browser sign-in redirect
    Write-CockpitJson "$stage\client.json" $new
    [IO.Directory]::Move($stage, $copyDir)
    Write-Host "$copy : copy of $Client for $Version, not linked to Azure DevOps"
    return
}

$trial = [IO.File]::ReadAllText("$copyDir\client.json") | ConvertFrom-Json
if ($trial.trialOf -ne $Client -or $trial.name -ne $copy -or $trial.version -ne $Version -or $trial.tfvc) { throw "$copy is not a trial copy of $Client." }
if ($Apply) { Assert-CockpitIndexClosed $clientDir }
else { Assert-CockpitIndexClosed $copyDir }
if ($Apply) {
    Assert-LocalPaths "$copyDir\trial.json"
    if ($trial.trialBaseline -and (Get-FileHash -LiteralPath "$copyDir\trial.json").Hash -ne $trial.trialBaseline) {
        throw 'Trial baseline changed. Inspect the copy before applying it.'
    }
    $base = @{}
    ([IO.File]::ReadAllText("$copyDir\trial.json") | ConvertFrom-Json).PSObject.Properties | ForEach-Object {
        if ($_.Name -match '(^|\\)\.{1,2}(\\|$)|^\\|[:/]' -or $_.Value -notmatch '\A[0-9A-F]{64}\z') {
            throw 'Invalid trial baseline.'
        }
        $base[$_.Name] = $_.Value
    }
    $fixed = Get-CockpitSource $copyDir
    $changed = @(Get-CockpitDifferences $base $fixed)
    . "$PSScriptRoot\build-state.ps1"
    $null = Assert-CurrentBuild $copyDir
    if (Test-Path "$copyDir\build\needs-build") { throw "$copy has changes without a green build. Build it first." }
    if ($cfg.packages | Where-Object { -not (Test-Path "$copyDir\build\projects\$_\good-build.txt") }) { throw "$copy does not build on $Version yet. Nothing was changed." }
    $current = Get-CockpitSource $clientDir
    $conflicts = @($changed | Where-Object { $current[$_] -ne $base[$_] -and $current[$_] -ne $fixed[$_] })
    if ($conflicts) { throw "Changed in both $Client and ${copy}: $($conflicts -join ', '). Bring the changes of $Client into $copy by hand first. Nothing was changed." }
    if ($cfg.version -eq $Version) { throw "$Client is already on $Version. No database or source changes made." }
    # Applying an approved version upgrade is the operation that resets a local
    # database. Preflight the old version and owner before touching source.
    $hasIdentity = [IO.File]::Exists("$clientDir\database.json")
    . "$PSScriptRoot\database-identity.ps1"
    if (!$hasIdentity -and (Test-PreviousDatabase $clientDir)) {
        throw "Run prepare_client on $Client first to verify the legacy database before applying this upgrade."
    }
    if ($hasIdentity) {
        . "$PSScriptRoot\local-database.ps1"
        Remove-ClientDatabase $Client -ForVersion $cfg.version -TargetVersion $Version -VerifyOnly
    }
    foreach ($f in 'needs-build','needs-test') { [IO.File]::WriteAllText("$clientDir\build\$f", '') }
    foreach ($f in $changed) {
        $target = "$clientDir\src\Metadata\$f"
        if ($fixed[$f]) { New-Item -ItemType Directory -Force (Split-Path $target) | Out-Null; Copy-Item -LiteralPath "$copyDir\src\Metadata\$f" $target -Force }
        elseif ($current[$f]) { Remove-Item -LiteralPath $target -Force }
        Write-Host "  $(if (-not $fixed[$f]) { 'deleted' } elseif ($base[$f]) { 'changed' } else { 'new' })  $f"
    }
    if ($hasIdentity) {
        if ([IO.File]::Exists("$clientDir\run\iisexpress.config")) { & "$PSScriptRoot\start-dynamics.ps1" -Client $Client -Stop }
        Remove-ClientDatabase $Client -ForVersion $cfg.version -TargetVersion $Version
    }
    Reset-Environment $Client
    $cfg.version = $Version
    Write-CockpitJson "$clientDir\client.json" $cfg
    Write-Host "$Client : now on $Version, with $($changed.Count) files from $copy. Next: prepare-client.ps1 -Client $Client, which starts from a new empty database"
    return
}

. "$PSScriptRoot\local-database.ps1"
Remove-ClientDatabase $copy
Remove-Environment $copy
Remove-Generated $copyDir
Write-Host "$copy : removed"
