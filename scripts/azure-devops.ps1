# Shared by get-latest.ps1, tasks.ps1 and check-in.ps1, which set $Client first. Not meant to be run on its own.
$root = if ($env:D365_ROOT) { $env:D365_ROOT } else { 'C:\D365' }
$clientDir = "$root\clients\$Client"
$cfg = Get-Content "$clientDir\client.json" -Raw | ConvertFrom-Json
$tokenFile = "$clientDir\token.dat"
$workspace = "cockpit-$Client"

function Get-Token {
    if (-not (Test-Path $tokenFile)) { return $null }
    [Net.NetworkCredential]::new('', (Get-Content $tokenFile | ConvertTo-SecureString)).Password
}

# Sets the variables that need the client's Azure DevOps link.
function Connect-Tfvc {
    if (-not $cfg.PSObject.Properties['tfvc']) { throw "$Client has no Azure DevOps branch. Run get-latest.ps1 with -Collection and -Branch first." }
    $script:tf = $env:TF_EXE
    if (-not $tf) {
        $script:tf = & "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe" -products * -latest `
            -requires Microsoft.VisualStudio.TeamExplorer `
            -find 'Common7\IDE\CommonExtensions\Microsoft\TeamFoundation\Team Explorer\TF.exe' | Select-Object -First 1
    }
    if (-not $tf) { throw 'TF.exe not found: install Visual Studio Team Explorer 2022.' }
    $token = Get-Token
    $script:login = @(if ($token) { "/login:token,$token" })
    $script:server = "/collection:$($cfg.tfvc.collection)"
    $script:maps = [ordered]@{
        "$($cfg.tfvc.branch)/Metadata" = "$clientDir\src\Metadata"
        "$($cfg.tfvc.branch)/Projects" = "$clientDir\src\Projects"
    }
}

# Runs TF.exe and returns its output. Never prints the arguments, which may hold the token.
function Invoke-Tf([string[]]$Arguments, [int[]]$Allowed = @(0)) {
    $ErrorActionPreference = 'Continue'
    $script:tfOutput = & $tf vc @Arguments /noprompt @login 2>&1 | ForEach-Object { "$_" }
    $script:tfExit = $LASTEXITCODE
    if ($tfOutput -match 'TF30063|TF400813') { throw "$Client is not authorized on $($cfg.tfvc.collection). Use get-latest.ps1 -SignIn, or sign in to it in Visual Studio." }
    if ($Allowed -notcontains $tfExit) { throw "TF.exe $($Arguments[0]) failed ($tfExit): $($tfOutput -join ' ')" }
}

# Stops unless the workspace maps exactly this client's two folders.
function Assert-Workspace {
    Invoke-Tf @('workfold', "/workspace:$workspace")
    $found = @($tfOutput | Where-Object { $_ -match '^\s*\$/' } | ForEach-Object { $_.Trim() })
    $expected = @($maps.Keys | ForEach-Object { "${_}: $($maps[$_])" })
    if (Compare-Object $found $expected) { throw "Unexpected mappings in ${workspace}: $($found -join ' | ')" }
}

# Calls the REST API of the client's project. $Path starts after "_apis/".
function Invoke-Api([string]$Path, [string]$Method = 'Get', $Body, [string]$ContentType = 'application/json') {
    $token = Get-Token
    if (-not $token) { throw "$Client has no token. In your own terminal, run get-latest.ps1 -Client $Client -SignIn" }
    $project = [Uri]::EscapeDataString($cfg.tfvc.branch.Split('/')[1])
    $call = @{
        Uri = "$($cfg.tfvc.collection)/$project/_apis/$Path"; Method = $Method; ContentType = "$ContentType; charset=utf-8"; UseBasicParsing = $true
        Headers = @{ Authorization = 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes(":$token")) }
    }
    if ($Body) { $call.Body = [Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $Body -Depth 6)) }
    try { $r = Invoke-RestMethod @call } catch {
        $status = [int]$_.Exception.Response.StatusCode
        if ($status -in 401, 403) { throw "$Client : the token is expired or lacks a permission. It needs Code (read and write) and Work Items (read and write)." }
        throw "Azure DevOps answered $status to $Method $Path"
    }
    if ($r -is [string]) { throw "$Client : Azure DevOps asked for a sign-in, so the token is not valid." }   # it answers with a web page
    $r
}
