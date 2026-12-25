# Starts the MCP server of a client, reachable from this PC only. Stop it with Ctrl+C.
#   .\start-mcp.ps1 -Client Contoso
param([Parameter(Mandatory)][string]$Client)
$ErrorActionPreference = 'Stop'
$root = if ($env:D365_ROOT) { $env:D365_ROOT } else { 'C:\D365' }
$config = "$root\clients\$Client\mcp\d365fo-mcp.json"
if (-not (Test-Path $config)) { throw "No index yet: run prepare-mcp.ps1 -Client $Client first." }
$env:D365FO_CONFIG = $config
$env:MCP_FORCE_HTTP = 'true'
& "$root\tools\node24\node.exe" "$root\tools\mcp\node_modules\d365fo-mcp\dist\index.js"
