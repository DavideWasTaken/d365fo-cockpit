# Removes a Dynamics version from one client, from every client, or from the PC once no client uses it. The clients' source is never touched.
#   .\remove-version.ps1 -Version 10.0.45 -Client Contoso   its links, build, index and local database. Microsoft's files stay for the other clients
#   .\remove-version.ps1 -Version 10.0.45 -AllClients       the same for every client on it, then Microsoft's files
#   .\remove-version.ps1 -Version 10.0.45                   Microsoft's files only. Refused while a client uses them
param(
    [Parameter(Mandatory)][ValidatePattern('^[0-9]+(\.[0-9]+)+$')][string]$Version,
    [ValidatePattern('^[A-Za-z0-9_-]+$')][string]$Client,
    [switch]$AllClients
)
$ErrorActionPreference = 'Stop'
$root = if ($env:D365_ROOT) { $env:D365_ROOT } else { 'C:\D365' }
. "$PSScriptRoot\client-environment.ps1"
. "$PSScriptRoot\local-database.ps1"

$clients = @{}   # name -> version. Trial copies are clients too
foreach ($d in Get-ChildItem "$root\clients" -Directory) {
    $clients[$d.Name] = if (Test-Path "$($d.FullName)\client.json") { (Get-Content "$($d.FullName)\client.json" -Raw | ConvertFrom-Json).version }
    if (-not $clients[$d.Name]) { throw "The version of $($d.Name) cannot be read. Nothing was deleted." }
}
if ($Client -and $clients[$Client] -ne $Version) { throw "$Client is not on Dynamics $Version. Nothing was deleted." }
$onIt = @($clients.Keys | Where-Object { $clients[$_] -eq $Version } | Sort-Object)

foreach ($name in $(if ($AllClients) { $onIt } elseif ($Client) { $Client })) {
    Reset-Environment $name
    Remove-ClientDatabase $name
    Write-Host "$name : Dynamics $Version removed, source kept"
}
if ($Client) { return }

$users = @($onIt | Where-Object { (Test-Path "$root\clients\$_\PackagesLocalDirectory") -or (Test-Path "$root\clients\$_\run") })
if ($users) { throw "Dynamics $Version is still used by $($users -join ', '). Nothing was deleted." }
$folders = @("$root\versions\$Version", "$root\tools\bridge-$Version" | Where-Object { Test-Path $_ })
if (-not $folders) { throw "Dynamics $Version is not on this PC." }
$free = (Get-Item $root).PSDrive.Free
foreach ($folder in $folders) {
    cmd /c rd /s /q "$folder"      # rd removes a link without entering it
    if (Test-Path $folder) { throw "$folder could not be deleted completely. Close what uses it and run again." }
}
Write-Host ("Dynamics {0} : removed from this PC, {1:n0} GB freed" -f $Version, (((Get-Item $root).PSDrive.Free - $free) / 1GB))
