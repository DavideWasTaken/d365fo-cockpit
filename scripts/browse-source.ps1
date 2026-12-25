# Lists the folders under a TFVC path of a client's organization, to find the branch: the folder that contains Metadata.
#   .\browse-source.ps1 -Client Contoso -Path '$/ERP'
param([Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9_-]+$')][string]$Client, [ValidatePattern('^\$/')][string]$Path = '$/')
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\azure-devops.ps1"
if (-not $cfg.tfvc.collection) { throw "$Client has no Azure DevOps organization in client.json." }
$found = (Invoke-Api "tfvc/items?scopePath=$([Uri]::EscapeDataString($Path))&recursionLevel=OneLevel&api-version=7.1" -Organization).value
$folders = @($found | Where-Object { $_.isFolder -and $_.path.TrimEnd('/') -ne $Path.TrimEnd('/') } | ForEach-Object { $_.path })
Write-Host "$Client : $Path"
$folders | ForEach-Object { Write-Host "  $_" }
if (-not $folders) { Write-Host '  no folders here' }
if ($folders -match '/Metadata$') { Write-Host "$Path contains Metadata, so it is a branch" }
