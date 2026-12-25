# Creates the folder of a client. Does not connect to any server.
#   .\new-client.ps1 -Name Contoso -Version 10.0.45 -Packages ContosoBase,ContosoExt
#   .\new-client.ps1 -Name Contoso -Version 10.0.45 -Collection https://dev.azure.com/contoso    packages chosen later, with set-packages.ps1
#   Third-party (ISV) packages: list them in -Packages too, and name them in -ReadOnly.
param(
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9_-]+$')][string]$Name,
    [Parameter(Mandatory)][ValidatePattern('^[0-9.]+$')][string]$Version,
    [string[]]$Packages,   # custom packages, in dependency order
    [string[]]$ReadOnly,   # packages nobody may change here, such as third-party ones
    [ValidatePattern('^(https://(dev\.azure\.com/[^/\s]+|[^/\s]+\.visualstudio\.com)|http://localhost(:\d+)?(/[^/\s]+){1,2})/?$')][string]$Collection,   # Azure DevOps organization, or a test server on this PC
    [ValidatePattern('^\$/[^;*?"]+[^;*?"/]$')][string]$Branch   # TFVC folder that contains Metadata
)
$ErrorActionPreference = 'Stop'
$root = if ($env:D365_ROOT) { $env:D365_ROOT } else { 'C:\D365' }
if (-not (Test-Path "$root\versions\$Version")) { throw "Version $Version not found in $root\versions." }
$Packages = @($Packages -split ',' | Where-Object { $_ })   # powershell -File passes the list as one string
$ReadOnly = @($ReadOnly -split ',' | Where-Object { $_ })
$unknown = $ReadOnly | Where-Object { $Packages -notcontains $_ }
if ($unknown) { throw "-ReadOnly names packages missing from -Packages: $($unknown -join ', ')" }
$dir = "$root\clients\$Name"
if (Test-Path $dir) { throw "Client $Name already exists." }
New-Item -ItemType Directory "$dir\src\Metadata", "$dir\src\Projects", "$dir\build", "$dir\out" | Out-Null
$cfg = [ordered]@{ name = $Name; version = $Version; packages = $Packages; readOnly = $ReadOnly }
if ($Collection) { $cfg.tfvc = [ordered]@{ collection = $Collection.TrimEnd('/'); branch = $Branch } }
[IO.File]::WriteAllText("$dir\client.json", ($cfg | ConvertTo-Json))   # no BOM
Write-Host "Created $dir"
