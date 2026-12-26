# Tries a new Dynamics version on a client's code, before the client is updated. Works on a copy, on this PC only: it connects to nothing.
#   .\try-version.ps1 -Client Contoso -Version 10.0.49             creates the copy Contoso-10-0-49. Then prepare-client.ps1 on it shows what breaks
#   .\try-version.ps1 -Client Contoso -Version 10.0.49 -Apply      the client was updated: moves Contoso to the new version, with the fixes made in the copy
#   .\try-version.ps1 -Client Contoso -Version 10.0.49 -Remove     deletes the copy and its local database
param(
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9_-]+$')][string]$Client,
    [Parameter(Mandatory)][ValidatePattern('^[0-9.]+$')][string]$Version,
    [switch]$Apply, [switch]$Remove
)
$ErrorActionPreference = 'Stop'
$root = if ($env:D365_ROOT) { $env:D365_ROOT } else { 'C:\D365' }
$clientDir = "$root\clients\$Client"
$copy = "$Client-$($Version.Replace('.', '-'))"
$copyDir = "$root\clients\$copy"
$cfg = Get-Content "$clientDir\client.json" -Raw | ConvertFrom-Json
if ($cfg.trialOf) { throw "$Client is itself a trial copy. Use $($cfg.trialOf)." }

# The source files of a client: path under Metadata -> fingerprint. Without the leftovers of the X++ tools.
function Get-Source([string]$Dir) {
    $files = @{}
    foreach ($f in [IO.Directory]::EnumerateFiles("$Dir\src\Metadata", '*', 'AllDirectories')) {
        if ($f -match '\\(XppMetadata|\$tf)\\|\.backup-') { continue }
        $files[$f.Substring("$Dir\src\Metadata\".Length)] = (Get-FileHash -LiteralPath $f).Hash
    }
    $files
}

# Deletes a folder that is only links or generated files. Junctions go first, one by one: a recursive delete could reach the shared files behind them.
function Remove-Generated([string]$Path) {
    if (-not [IO.Directory]::Exists($Path)) { return }
    $isLink = { param($d) ([IO.File]::GetAttributes($d) -band [IO.FileAttributes]::ReparsePoint) -ne 0 }
    foreach ($folder in @([IO.Directory]::GetDirectories($Path))) {
        if (& $isLink $folder) { [IO.Directory]::Delete($folder); continue }
        foreach ($d in [IO.Directory]::GetDirectories($folder)) { if (& $isLink $d) { [IO.Directory]::Delete($d) } }
    }
    $left = Get-ChildItem $Path -Recurse -Directory -Force -Attributes ReparsePoint | Select-Object -First 1
    if ($left) { throw "$($left.FullName) is a link. Nothing more was deleted." }
    Remove-Item -LiteralPath $Path -Recurse -Force
}

function Remove-Environment([string]$Name) {
    & "$PSScriptRoot\start-dynamics.ps1" -Client $Name -Stop
    foreach ($folder in 'run', 'PackagesLocalDirectory', 'mcp', 'out', 'build') { Remove-Generated "$root\clients\$Name\$folder" }
}

if (-not $Apply -and -not $Remove) {
    if ($Version -eq $cfg.version) { throw "$Client is already on $Version." }
    if (-not $cfg.packages) { throw "$Client has no packages yet." }
    & "$PSScriptRoot\new-client.ps1" -Name $copy -Version $Version -Packages ($cfg.packages -join ',') -ReadOnly ($cfg.readOnly -join ',')
    robocopy "$clientDir\src\Metadata" "$copyDir\src\Metadata" /E /XD XppMetadata '$tf' /XF '*.backup-*' /MT:8 /NFL /NDL /NJH /NJS /NP | Out-Null
    if ($LASTEXITCODE -ge 8) { throw "Source copy failed (robocopy $LASTEXITCODE)." }
    # The best practice warnings of today are known already, so the first build shows only those the new version adds.
    foreach ($p in $cfg.packages) {
        $known = "$clientDir\build\projects\$p\best-practices.txt"
        if (Test-Path $known) { New-Item -ItemType Directory -Force "$copyDir\build\projects\$p" | Out-Null; Copy-Item $known "$copyDir\build\projects\$p" }
    }
    [IO.File]::WriteAllText("$copyDir\trial.json", (Get-Source $copyDir | ConvertTo-Json))
    $new = Get-Content "$copyDir\client.json" -Raw | ConvertFrom-Json
    $new | Add-Member branchOf $(if ($cfg.branchOf) { $cfg.branchOf } else { $Client })   # one conversation may move between the two
    $new | Add-Member trialOf $Client
    [IO.File]::WriteAllText("$copyDir\client.json", ($new | ConvertTo-Json))
    Write-Host "$copy : copy of $Client for $Version, not linked to Azure DevOps"
    return
}

if ((Get-Content "$copyDir\client.json" -Raw | ConvertFrom-Json).trialOf -ne $Client) { throw "$copy is not a trial copy of $Client." }
$base = @{}
(Get-Content "$copyDir\trial.json" -Raw | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $base[$_.Name] = $_.Value }
$fixed = Get-Source $copyDir
$changed = @(@($base.Keys) + @($fixed.Keys) | Sort-Object -Unique | Where-Object { $base[$_] -ne $fixed[$_] })

if ($Apply) {
    if (Test-Path "$copyDir\build\needs-build") { throw "$copy has changes without a green build. Build it first." }
    if ($cfg.packages | Where-Object { -not (Test-Path "$copyDir\build\projects\$_\good-build.txt") }) { throw "$copy does not build on $Version yet. Nothing was changed." }
    $current = Get-Source $clientDir
    $conflicts = @($changed | Where-Object { $current[$_] -ne $base[$_] -and $current[$_] -ne $fixed[$_] })
    if ($conflicts) { throw "Changed in both $Client and ${copy}: $($conflicts -join ', '). Bring the changes of $Client into $copy by hand first. Nothing was changed." }
    foreach ($f in $changed) {
        $target = "$clientDir\src\Metadata\$f"
        if ($fixed[$f]) { New-Item -ItemType Directory -Force (Split-Path $target) | Out-Null; Copy-Item -LiteralPath "$copyDir\src\Metadata\$f" $target -Force }
        elseif (Test-Path -LiteralPath $target) { Remove-Item -LiteralPath $target -Force }
        Write-Host "  $(if (-not $fixed[$f]) { 'deleted' } elseif ($base[$f]) { 'changed' } else { 'new' })  $f"
    }
    Remove-Environment $Client
    New-Item -ItemType Directory "$clientDir\build", "$clientDir\out" | Out-Null
    foreach ($f in 'needs-build', 'needs-test') { [IO.File]::WriteAllText("$clientDir\build\$f", '') }
    $cfg.version = $Version
    [IO.File]::WriteAllText("$clientDir\client.json", ($cfg | ConvertTo-Json))
    Write-Host "$Client : now on $Version, with $($changed.Count) files from $copy. Next: prepare-client.ps1 -Client $Client, which starts from a new empty database"
    return
}

. "$PSScriptRoot\local-database.ps1"
Remove-ClientDatabase $copy
Remove-Environment $copy
Remove-Generated $copyDir
Write-Host "$copy : removed"
