# Read-only launch check for the X++ MCP server. Output is the verified database name only.
param([Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9_-]+$')][string]$Client)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\local-database.ps1"
$root = if ($env:D365_ROOT) { $env:D365_ROOT } else { 'C:\D365' }
if (-not [IO.File]::Exists("$root\clients\$Client\run\database-ready")) { throw 'Database not synchronized.' }
Resolve-ClientDatabase $Client
