# Shared by the scripts that talk to Azure DevOps, which set $Client first. Not meant to be run on its own.
$root = if ($env:D365_ROOT) { $env:D365_ROOT } else { 'C:\D365' }
$clientDir = "$root\clients\$Client"
$cfg = Get-Content "$clientDir\client.json" -Raw | ConvertFrom-Json
$tokenFile = "$clientDir\token.dat"
$workspace = "cockpit-$Client"

function Get-Token {
    if ($typedToken) { return $typedToken }   # sign-in.ps1, before it is saved
    if (-not (Test-Path $tokenFile)) { return $null }
    [Net.NetworkCredential]::new('', (Get-Content $tokenFile | ConvertTo-SecureString)).Password
}

# Sets the variables that need the client's Azure DevOps link.
function Connect-Tfvc {
    if (-not $cfg.tfvc.branch) { throw "$Client has no Azure DevOps branch. Give it to get-latest.ps1 the first time." }
    $script:tf = $env:TF_EXE
    if (-not $tf) {
        $script:tf = & "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe" -products * -latest `
            -requires Microsoft.VisualStudio.TeamExplorer `
            -find 'Common7\IDE\CommonExtensions\Microsoft\TeamFoundation\Team Explorer\TF.exe' | Select-Object -First 1
    }
    if (-not $tf) { throw 'TF.exe not found: install Visual Studio Team Explorer 2022.' }
    $token = Get-Token
    # With OAuth, TF.exe sends the token as it is. Without it, it can take the token for a Windows password. A test server on this PC uses the Windows user.
    $script:login = @(if ($token -and $cfg.tfvc.collection -like 'https://*') { '/loginType:OAuth', "/login:.,$token" })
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
    if ($tfOutput -match 'TF30063|TF400813') { throw "$Client is not authorized on $($cfg.tfvc.collection). Sign in with sign-in.ps1, or in Visual Studio." }
    if ($Allowed -notcontains $tfExit) { throw "TF.exe $($Arguments[0]) failed ($tfExit): $($tfOutput -join ' ')" }
}

# Stops unless the workspace maps exactly this client's two folders.
function Assert-Workspace {
    Invoke-Tf @('workfold', "/workspace:$workspace")
    $found = @($tfOutput | Where-Object { $_ -match '^\s*\$/' } | ForEach-Object { $_.Trim() })
    $expected = @($maps.Keys | ForEach-Object { "${_}: $($maps[$_])" })
    if (Compare-Object $found $expected) { throw "Unexpected mappings in ${workspace}: $($found -join ' | ')" }
}

# The pending changes of the workspace, as TF.exe lists them.
function Get-Changes {
    Invoke-Tf (@('status') + @($maps.Values) + @('/recursive', '/format:xml'))
    $text = $tfOutput -join "`n"
    $start = $text.IndexOf('<')
    if ($start -lt 0) { return }
    $status = [xml]$text.Substring($start)
    $found = $status.SelectNodes("//*[local-name()='PendingChange']")
    if (-not $found.Count -and $status.DocumentElement.HasChildNodes) { throw 'TF.exe listed the pending changes in an unknown format. Nothing was sent.' }
    $found
}

# The same, after adding new and deleted files and dropping what the X++ tools left. This stays on the PC.
function Get-PendingChanges {
    $folders = @($maps.Values)
    # New and deleted files are only candidates until they are promoted. This stays on the PC.
    Invoke-Tf (@('reconcile', '/promote', '/adds', '/deletes', '/recursive') + $folders) -Allowed 0, 1
    $changes = @(Get-Changes)
    # The X++ tools can create their service folders again while this runs. TF.exe would send them, and keeps them in the list even when they are gone.
    $real = @($changes | Where-Object { $_.type -ne 'Folder' -and $_.item -notlike '*/XppMetadata/*' } | ForEach-Object { $_.item })
    $noise = @($changes | Where-Object { $folder = "$($_.item)/"; $_.chg -match '\bAdd\b' -and $real -notcontains $_.item -and
        -not ($real | Where-Object { $_.StartsWith($folder, [StringComparison]::OrdinalIgnoreCase) }) } | ForEach-Object { $_.item })
    if ($noise) {
        for ($i = 0; $i -lt $noise.Count; $i += 50) { Invoke-Tf (@('undo') + $noise[$i..[math]::Min($i + 49, $noise.Count - 1)]) -Allowed 0, 1, 100 }
        $changes = @(Get-Changes)
        if ($changes | Where-Object { $noise -contains $_.item }) { throw 'Service folders of the X++ tools are still in the pending changes. Nothing was sent.' }
    }
    $changes
}

# Turns paths given by a person, full or under Metadata, into server paths of the client's branch.
function ConvertTo-BranchPath([string[]]$Paths) {
    @($Paths -split ',' | Where-Object { $_.Trim() } | ForEach-Object {
        $file = $_.Trim().Replace('\', '/') -replace ('^' + [regex]::Escape("$clientDir\src\".Replace('\', '/'))), ''
        "$($cfg.tfvc.branch)/$(if ($file -match '^(Metadata|Projects)/') { $file } else { "Metadata/$file" })"
    })
}

# Calls the REST API of the client's project, or of its whole organization. $Path starts after "_apis/".
function Invoke-Api([string]$Path, [string]$Method = 'Get', $Body, [string]$ContentType = 'application/json', [switch]$Organization) {
    $token = Get-Token
    if (-not $token) { throw "$Client is not signed in to Azure DevOps. Use sign-in.ps1 -Client $Client" }
    $project = if ($Organization) { '' } else { '/' + [Uri]::EscapeDataString($cfg.tfvc.branch.Split('/')[1]) }
    $call = @{
        Uri = "$($cfg.tfvc.collection)$project/_apis/$Path"; Method = $Method; ContentType = "$ContentType; charset=utf-8"; UseBasicParsing = $true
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
