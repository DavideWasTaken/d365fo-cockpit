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
$root = if ($env:D365_ROOT) { $env:D365_ROOT } else { 'C:\D365' }
$clientDir = "$root\clients\$Client"
$cfg = Get-Content "$clientDir\client.json" -Raw | ConvertFrom-Json
$tokenFile = "$clientDir\token.dat"

if ($SignIn) {
    Read-Host "Azure DevOps token of $Client (Code: read)" -AsSecureString | ConvertFrom-SecureString | Set-Content $tokenFile
    Write-Host "Token saved for $Client. Only this Windows user can decrypt it."
    return
}
if ($Collection -and $Branch) {
    if ($cfg.PSObject.Properties['tfvc']) { throw "$Client is already linked to $($cfg.tfvc.collection) $($cfg.tfvc.branch)." }
    $cfg | Add-Member tfvc ([ordered]@{ collection = $Collection.TrimEnd('/'); branch = $Branch })
    [IO.File]::WriteAllText("$clientDir\client.json", ($cfg | ConvertTo-Json))
}
if (-not $cfg.PSObject.Properties['tfvc']) { throw "First run: pass -Collection and -Branch for $Client." }

$tf = $env:TF_EXE
if (-not $tf) {
    $tf = & "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe" -products * -latest `
        -requires Microsoft.VisualStudio.TeamExplorer `
        -find 'Common7\IDE\CommonExtensions\Microsoft\TeamFoundation\Team Explorer\TF.exe' | Select-Object -First 1
}
if (-not $tf) { throw 'TF.exe not found: install Visual Studio Team Explorer 2022.' }

$login = @()
if (Test-Path $tokenFile) {
    $secure = Get-Content $tokenFile | ConvertTo-SecureString
    $login = @("/login:token,$([Net.NetworkCredential]::new('', $secure).Password)")
}
$workspace = "cockpit-$Client"
$server = "/collection:$($cfg.tfvc.collection)"
$maps = [ordered]@{
    "$($cfg.tfvc.branch)/Metadata" = "$clientDir\src\Metadata"
    "$($cfg.tfvc.branch)/Projects" = "$clientDir\src\Projects"
}

# Runs TF.exe and returns its output. Never prints the arguments, which may hold the token.
function Invoke-Tf([string[]]$Arguments, [int[]]$Allowed = @(0)) {
    $ErrorActionPreference = 'Continue'
    $script:tfOutput = & $tf vc @Arguments /noprompt @login 2>&1 | ForEach-Object { "$_" }
    $script:tfExit = $LASTEXITCODE
    if ($tfOutput -match 'TF30063|TF400813') { throw "$Client is not authorized on $($cfg.tfvc.collection). Use -SignIn, or sign in to it in Visual Studio." }
    if ($Allowed -notcontains $tfExit) { throw "TF.exe $($Arguments[0]) failed ($tfExit): $($tfOutput -join ' ')" }
}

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

    # Stop unless the workspace maps exactly this client's two folders.
    Invoke-Tf @('workfold', "/workspace:$workspace")
    $found = @($tfOutput | Where-Object { $_ -match '^\s*\$/' } | ForEach-Object { $_.Trim() })
    $expected = @($maps.Keys | ForEach-Object { "${_}: $($maps[$_])" })
    if (Compare-Object $found $expected) { throw "Unexpected mappings in ${workspace}: $($found -join ' | ')" }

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
