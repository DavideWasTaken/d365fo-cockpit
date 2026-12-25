# Creates the folder of a client. Does not connect to any server.
#   .\new-client.ps1 -Name Contoso -Version 10.0.45 -Packages ContosoBase,ContosoExt
param(
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9_-]+$')][string]$Name,
    [Parameter(Mandatory)][ValidatePattern('^[0-9.]+$')][string]$Version,
    [Parameter(Mandatory)][string[]]$Packages   # custom packages, in dependency order
)
$ErrorActionPreference = 'Stop'
$root = if ($env:D365_ROOT) { $env:D365_ROOT } else { 'C:\D365' }
if (-not (Test-Path "$root\versions\$Version")) { throw "Version $Version not found in $root\versions." }
$dir = "$root\clients\$Name"
if (Test-Path $dir) { throw "Client $Name already exists." }
New-Item -ItemType Directory "$dir\src\Metadata", "$dir\src\Projects", "$dir\build", "$dir\out" | Out-Null
$json = [ordered]@{ name = $Name; version = $Version; packages = @($Packages -split ',') } | ConvertTo-Json
[IO.File]::WriteAllText("$dir\client.json", $json)   # no BOM
Write-Host "Created $dir"
