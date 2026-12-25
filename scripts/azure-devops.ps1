# Shared by the scripts that talk to Azure DevOps, which set $Client first. Not meant to be run on its own.
$root = if ($env:D365_ROOT) { $env:D365_ROOT } else { 'C:\D365' }
$clientDir = "$root\clients\$Client"
$cfg = Get-Content "$clientDir\client.json" -Raw | ConvertFrom-Json
$workspace = "cockpit-$Client"

function Find-Tf {
    $script:tf = $env:TF_EXE
    if (-not $tf) {
        $script:tf = & "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe" -products * -latest `
            -requires Microsoft.VisualStudio.TeamExplorer `
            -find 'Common7\IDE\CommonExtensions\Microsoft\TeamFoundation\Team Explorer\TF.exe' | Select-Object -First 1
    }
    if (-not $tf) { throw 'TF.exe not found: install Visual Studio Team Explorer 2022.' }
    $script:server = "/collection:$($cfg.tfvc.collection)"
}

# Sets the variables that need the client's Azure DevOps link.
function Connect-Tfvc {
    if (-not $cfg.tfvc.branch) { throw "$Client has no Azure DevOps branch. Give it to get-latest.ps1 the first time." }
    Find-Tf
    $script:maps = [ordered]@{
        "$($cfg.tfvc.branch)/Metadata" = "$clientDir\src\Metadata"
    }
}

# Runs TF.exe and returns its output. It uses the Microsoft sign-in made with sign-in.ps1.
function Invoke-Tf([string[]]$Arguments, [int[]]$Allowed = @(0)) {
    $ErrorActionPreference = 'Continue'
    $script:tfOutput = & $tf vc @Arguments /noprompt 2>&1 | ForEach-Object { "$_" }
    $script:tfExit = $LASTEXITCODE
    if ($tfOutput -match 'TF30063|TF400813') { throw "$Client is not authorized on $($cfg.tfvc.collection). Sign in with sign-in.ps1, with the account this client gave you." }
    if ($Allowed -notcontains $tfExit) { throw "TF.exe $($Arguments[0]) failed ($tfExit): $($tfOutput -join ' ')" }
}

# Stops unless the workspace maps exactly this client's folder.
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
        "$($cfg.tfvc.branch)/$(if ($file -match '^Metadata/') { $file } else { "Metadata/$file" })"
    })
}

# An HTTP client of Microsoft's Team Explorer libraries, with the same sign-in as TF.exe. It never opens a window.
function Connect-Api {
    if ($http) { return }
    Find-Tf
    $folder = Split-Path $tf
    if (-not ('TeamExplorerLibraries' -as [type])) {
        Add-Type -TypeDefinition @'
using System; using System.IO; using System.Reflection;
public static class TeamExplorerLibraries {
    public static void Use(string folder) {
        var ide = Path.GetFullPath(Path.Combine(folder, @"..\..\..\.."));
        AppDomain.CurrentDomain.AssemblyResolve += (s, e) => {
            foreach (var d in new[] { folder, Path.Combine(ide, "PrivateAssemblies"), Path.Combine(ide, "PublicAssemblies") }) {
                var f = Path.Combine(d, new AssemblyName(e.Name).Name + ".dll");
                if (File.Exists(f)) return Assembly.LoadFrom(f);
            }
            return null;
        };
    }
}
'@
        [TeamExplorerLibraries]::Use($folder)
        Add-Type -AssemblyName System.Net.Http
        foreach ($n in 'Common', 'WebApi', 'Client.Interactive') { [void][Reflection.Assembly]::LoadFrom("$folder\Microsoft.VisualStudio.Services.$n.dll") }
    }
    $account = New-Object Microsoft.VisualStudio.Services.Client.VssClientCredentials
    $account.PromptType = 'DoNotPrompt'
    # Making the connection tells the account which organization it is for.
    [void](New-Object Microsoft.VisualStudio.Services.WebApi.VssConnection([Uri]$cfg.tfvc.collection, $account))
    $script:http = New-Object Net.Http.HttpClient((New-Object Microsoft.VisualStudio.Services.Common.VssHttpMessageHandler($account, (New-Object Microsoft.VisualStudio.Services.Common.VssHttpRequestSettings))))
    $http.Timeout = [TimeSpan]::FromSeconds(100)
}

# Calls the REST API of the client's project, or of its whole organization. $Path starts after "_apis/".
function Invoke-Api([string]$Path, [string]$Method = 'Get', $Body, [string]$ContentType = 'application/json', [switch]$Organization) {
    Connect-Api
    $project = if ($Organization) { '' } else { '/' + [Uri]::EscapeDataString($cfg.tfvc.branch.Split('/')[1]) }
    $call = New-Object Net.Http.HttpRequestMessage((New-Object Net.Http.HttpMethod($Method.ToUpper())), "$($cfg.tfvc.collection)$project/_apis/$Path")
    if ($Body) { $call.Content = New-Object Net.Http.StringContent((ConvertTo-Json -InputObject $Body -Depth 6), [Text.Encoding]::UTF8, $ContentType) }
    try { $answer = $http.SendAsync($call).GetAwaiter().GetResult() } catch {
        $why = $_.Exception.GetBaseException()
        if ($why.GetType().Name -match 'Unauthorized') { throw "$Client is not signed in to Azure DevOps. Use sign-in.ps1 -Client $Client" }
        throw "Azure DevOps did not answer to $Method ${Path}: $($why.Message)"
    }
    $status = [int]$answer.StatusCode
    if ($status -in 401, 403) { throw "$Client : this account is not signed in, or may not do this ($Method $Path). Use sign-in.ps1 -Client $Client, or ask the client for the permission." }
    if ($status -ge 300) { throw "Azure DevOps answered $status to $Method $Path" }
    $text = $answer.Content.ReadAsStringAsync().GetAwaiter().GetResult()
    if ($answer.Content.Headers.ContentType.MediaType -ne 'application/json') { throw "$Client : Azure DevOps asked for a sign-in. Use sign-in.ps1 -Client $Client" }   # it answers with a web page
    $text | ConvertFrom-Json
}
