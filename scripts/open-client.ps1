# Opens Claude Code in a client's folder, in its own window, with that client's MCP server, rules and skill.
#   .\open-client.ps1 -Client Contoso
#   .\open-client.ps1 -Client Contoso -Request "Block sales orders above the credit limit"
param([Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9_-]+$')][string]$Client, [string]$Request)
$ErrorActionPreference = 'Stop'
$root = if ($env:D365_ROOT) { $env:D365_ROOT } else { 'C:\D365' }
$dir = "$root\clients\$Client"
if (-not (Test-Path "$dir\client.json")) { throw "No client named $Client. Clients: $((Get-ChildItem "$root\clients" -Directory).Name -join ', ')" }
if (-not (Test-Path "$dir\.mcp.json")) { throw "$Client is not ready. Run prepare-client.ps1 -Client $Client first." }
# Windows PowerShell breaks arguments that contain double quotes.
$text = $Request.Replace('"', "'").Replace("'", "''")
$command = "`$Host.UI.RawUI.WindowTitle = '$Client'; Set-Location '$dir'; claude" + $(if ($Request) { " '$text'" })
Start-Process powershell -WorkingDirectory $dir -ArgumentList '-NoExit', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-EncodedCommand', ([Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command)))
Write-Host "$Client : Claude Code opened in a new window"
