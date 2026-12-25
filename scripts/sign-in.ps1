# Signs in to the Azure DevOps organization of one client: Microsoft's own window, once, with the account this client gave you.
# The source, the tasks and the check-in all use it. Windows keeps it for this user, and no password or token passes through here.
#   .\sign-in.ps1 -Client Contoso
param([Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9_-]+$')][string]$Client)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\azure-devops.ps1"
if (-not $cfg.tfvc.collection) { throw "$Client has no Azure DevOps organization in client.json." }
Find-Tf
# TF.exe also fails when the user has no workspace yet, so only the refusal counts.
function Test-Refused { $ErrorActionPreference = 'Continue'; "$(& $tf vc workspaces $server /noprompt 2>&1)" -match 'TF30063|TF400813' }
if (Test-Refused) {
    Write-Host "$Client : the Microsoft sign-in is open on the screen"
    # It shows only when TF.exe runs in a console of its own, with nothing reading its output.
    Start-Process $tf -ArgumentList 'vc', 'workspaces', $server -Wait
    if (Test-Refused) { throw "$Client : the sign-in was not completed, or this account cannot open $($cfg.tfvc.collection)." }
}
Invoke-Api 'tfvc/items?scopePath=$/&recursionLevel=None&api-version=7.1' -Organization | Out-Null
Write-Host "$Client : signed in to $($cfg.tfvc.collection)"
