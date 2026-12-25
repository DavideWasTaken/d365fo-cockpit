# Gets the latest X++ source of one client from its own Azure DevOps organization (TFVC).
# Read-only on the server: it never checks in. Local edits are kept, and conflicts are reported.
#
#   .\get-latest.ps1 -Client Contoso -Collection https://dev.azure.com/contoso -Branch '$/ERP/Trunk/Main'   first time
#   .\get-latest.ps1 -Client Contoso -SignIn     saves this client's token, typed by you, encrypted by Windows
#   .\get-latest.ps1 -Client Contoso -Preview    shows what would change
#   .\get-latest.ps1 -Client Contoso
#
# Without a saved token, TF.exe uses the account signed in to Visual Studio for that organization.
param(
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9_-]+$')][string]$Client,
    [ValidatePattern('^https://(dev\.azure\.com/[^/\s]+|[^/\s]+\.visualstudio\.com)/?$')][string]$Collection,
    [ValidatePattern('^\$/[^;*?"]+[^;*?"/]$')][string]$Branch,   # folder that contains Metadata and Projects
    [switch]$SignIn,
    [switch]$Preview
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\azure-devops.ps1"

if ($SignIn) {
    Read-Host "Azure DevOps token of $Client (Code: read; for tasks and check-in also Code: write and Work Items: read and write)" -AsSecureString | ConvertFrom-SecureString | Set-Content $tokenFile
    Write-Host "Token saved for $Client. Only this Windows user can decrypt it."
    return
}
if ($Collection -and $Branch) {
    if ($cfg.PSObject.Properties['tfvc']) { throw "$Client is already linked to $($cfg.tfvc.collection) $($cfg.tfvc.branch)." }
    $cfg | Add-Member tfvc ([ordered]@{ collection = $Collection.TrimEnd('/'); branch = $Branch })
    [IO.File]::WriteAllText("$clientDir\client.json", ($cfg | ConvertTo-Json))
}
Connect-Tfvc

# TF.exe reads the workspace from the current folder, so it runs inside this client's own folder.
Push-Location "$clientDir\src"
try {
    Invoke-Tf @('workspaces', $workspace, $server) -Allowed 0, 1, 100
    if ($tfExit -ne 0) {
        Invoke-Tf @('workspace', '/new', $workspace, $server, '/location:local', '/permission:Private')
        # A new workspace maps the whole server to the current folder: remove that before anything is downloaded.
        Invoke-Tf @('workfold', '/unmap', '$/', "/workspace:$workspace", $server)
        foreach ($m in $maps.Keys) { Invoke-Tf @('workfold', '/map', $m, $maps[$m], "/workspace:$workspace", $server) }
    }

    Assert-Workspace
    $folders = @($maps.Values)
    Invoke-Tf (@('status') + $folders + '/recursive')
    if ($tfOutput -match '\S') { Write-Host "$Client : local state"; $tfOutput | ForEach-Object { Write-Host "  $_" } }

    $get = @('get') + $folders + '/recursive'
    if ($Preview) { $get += '/preview' }
    Invoke-Tf $get -Allowed 0, 1
    $tfOutput | Select-Object -Last 15 | ForEach-Object { Write-Host "  $_" }
    if ($tfExit -eq 1) { Write-Host "$Client : completed with conflicts or warnings, see above."; exit 1 }
    Write-Host "$Client : $(if ($Preview) { 'preview done, nothing changed' } else { 'up to date' }) ($($cfg.tfvc.branch))"
} finally { Pop-Location }
