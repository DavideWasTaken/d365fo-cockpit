# Gets the latest X++ source of one client from its own Azure DevOps organization (TFVC).
# The first preview registers a private TFVC workspace. No check-in. Local edits are kept, and conflicts are reported.
#
#   .\get-latest.ps1 -Client Contoso -Collection https://dev.azure.com/contoso -Branch '$/ERP/Trunk/Main'   first time
#   .\get-latest.ps1 -Client Contoso -Preview    shows what would change
#   .\get-latest.ps1 -Client Contoso
#
# Sign in first with sign-in.ps1.
param(
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9_-]+$')][string]$Client,
    [ValidatePattern('^(https://(dev\.azure\.com/[^/\s]+|[^/\s]+\.visualstudio\.com)|http://localhost(:\d+)?(/[^/\s]+){1,2})/?$')][string]$Collection,
    [ValidatePattern('^\$/[^;*?"]+[^;*?"/]$')][string]$Branch,   # folder that contains Metadata
    [switch]$Preview
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\azure-devops.ps1"

if ($Branch -and $Branch -ne $cfg.tfvc.branch) {
    if ($cfg.tfvc.branch) { throw "$Client is already linked to $($cfg.tfvc.collection) $($cfg.tfvc.branch)." }
    $organization = if ($Collection) { $Collection.TrimEnd('/') } else { $cfg.tfvc.collection }
    if (-not $organization) { throw "$Client has no Azure DevOps organization. Give it with -Collection." }
    if ($cfg.tfvc.collection -and $cfg.tfvc.collection.TrimEnd('/') -ne $organization) { throw 'The organization differs from the client configuration.' }
    $cfg | Add-Member tfvc ([ordered]@{ collection = $organization; branch = $Branch }) -Force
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
    if ($Preview) { $get += '/preview' } else { Set-TfvcSourceDirty }
    Invoke-Tf $get -Allowed 0, 1
    $tfOutput | Select-Object -Last 15 | ForEach-Object { Write-Host "  $_" }
    if ($tfExit -eq 1) { Write-Host "$Client : completed with conflicts or warnings, see above."; exit 1 }
    Write-Host "$Client : $(if ($Preview) { 'preview done, no source files changed' } else { 'up to date' }) ($($cfg.tfvc.branch))"
} finally { Pop-Location }
