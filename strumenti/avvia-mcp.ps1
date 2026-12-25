# Avvia il server MCP di un cliente, solo su questo PC. Si ferma con Ctrl+C.
#   .\avvia-mcp.ps1 -Cliente Rossi
param([Parameter(Mandatory)][string]$Cliente)
$ErrorActionPreference = 'Stop'
$base = if ($env:D365_ROOT) { $env:D365_ROOT } else { 'C:\D365' }
$config = "$base\clienti\$Cliente\mcp\d365fo-mcp.json"
if (-not (Test-Path $config)) { throw "Indice assente: esegui prima prepara-mcp.ps1 -Cliente $Cliente" }
$env:D365FO_CONFIG = $config
$env:MCP_FORCE_HTTP = 'true'
& "$base\strumenti\node24\node.exe" "$base\strumenti\mcp\node_modules\d365fo-mcp\dist\index.js"
