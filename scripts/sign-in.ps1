# Saves the Azure DevOps token of one client. You paste it in a window: it is checked, then encrypted by Windows.
#   .\sign-in.ps1 -Client Contoso           in this terminal
#   .\sign-in.ps1 -Client Contoso -Window   in a new window, and waits for it. The MCP server uses this
param([Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9_-]+$')][string]$Client, [switch]$Window)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\azure-devops.ps1"
if (-not $cfg.tfvc.collection) { throw "$Client has no Azure DevOps organization in client.json." }
if ($Window) {
    Write-Host "$Client : a window is open on the screen, waiting for the token"
    $p = Start-Process powershell -PassThru -Wait -WindowStyle Normal -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"", '-Client', $Client
    if ($p.ExitCode -ne 0) { throw "$Client : the window was closed before a valid token was saved." }
    Write-Host "$Client : signed in to $($cfg.tfvc.collection). Only this Windows user can read the token."
    return
}
$Host.UI.RawUI.WindowTitle = "Azure DevOps sign-in: $Client"
Write-Host "`nClient $Client, $($cfg.tfvc.collection)`n"
Write-Host 'Create a token with the account this client gave you, only for this organization:'
Write-Host "  $($cfg.tfvc.collection)/_usersSettings/tokens" -ForegroundColor Cyan
Write-Host '  Code: Read and write.  Work Items: Read and write.'
Write-Host '  With Read only, everything works except the check-in.'
Write-Host "Paste it here with the right mouse button and press Enter. It stays hidden. Empty to cancel.`n"
while ($true) {
    $secret = Read-Host 'Token' -AsSecureString
    if (-not $secret.Length) { exit 1 }
    $script:typedToken = [Net.NetworkCredential]::new('', $secret).Password.Trim()
    try { Invoke-Api 'tfvc/items?scopePath=$/&recursionLevel=None&api-version=7.1' -Organization | Out-Null; break } catch { Write-Host "Not accepted. $($_.Exception.Message)" -ForegroundColor Red }
}
$typedToken | ConvertTo-SecureString -AsPlainText -Force | ConvertFrom-SecureString | Set-Content $tokenFile
Write-Host 'Saved. This window closes by itself.' -ForegroundColor Green
Start-Sleep 2
