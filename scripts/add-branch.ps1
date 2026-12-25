# Adds another branch of a client, such as UAT, as a working copy of its own: same version, packages and sign-in,
# with its own source, workspace and local database. Only for who merges: a client works with one branch too. Connects to nothing.
#   .\add-branch.ps1 -Client Contoso -Name UAT -Branch '$/ERP/Trunk/UAT'   creates Contoso-UAT, which receives merges from the branch of Contoso
param(
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9_-]+$')][string]$Client,
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9_]+$')][string]$Name,
    [Parameter(Mandatory)][ValidatePattern('^\$/[^;*?"]+[^;*?"/]$')][string]$Branch
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\azure-devops.ps1"
if (-not $cfg.tfvc.branch) { throw "$Client has no Azure DevOps branch yet. Use get-latest.ps1 first." }
if ($cfg.branchOf) { throw "$Client is itself a branch of $($cfg.branchOf). Add the new one to $($cfg.branchOf)." }
if ($Branch -eq $cfg.tfvc.branch) { throw "$Branch is already the branch of $Client." }
$copy = "$Client-$Name"
& "$PSScriptRoot\new-client.ps1" -Name $copy -Version $cfg.version -Packages $cfg.packages -ReadOnly $cfg.readOnly -Collection $cfg.tfvc.collection -Branch $Branch
$file = "$root\clients\$copy\client.json"
$new = Get-Content $file -Raw | ConvertFrom-Json
$new.tfvc | Add-Member mergeFrom $cfg.tfvc.branch
$new | Add-Member branchOf $Client   # one conversation may move between the branches of the same client
[IO.File]::WriteAllText($file, ($new | ConvertTo-Json))
if (Test-Path $tokenFile) { Copy-Item $tokenFile "$root\clients\$copy\token.dat" }
Write-Host "$copy : merges come from $($cfg.tfvc.branch)"
