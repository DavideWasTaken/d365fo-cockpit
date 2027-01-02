# Shared by the scripts that talk to Azure DevOps, which set $Client first. Not meant to be run on its own.
$root = if ($env:D365_ROOT) { $env:D365_ROOT } else { 'C:\D365' }
$clientDir = "$root\clients\$Client"
$cfg = Get-Content "$clientDir\client.json" -Raw | ConvertFrom-Json
if ($cfg.taskOf) { throw 'A task workspace is a detached local copy. Use the original client for Azure DevOps.' }
$workspace = "cockpit-$Client"
$localCollection = $cfg.tfvc.collection -match '\Ahttp://localhost(:\d+)?(/[\w.-]+){1,2}/?\z'
$http = $devOpsAccount = $null
. "$PSScriptRoot\devops-login.ps1"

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

# Set these before TF starts. A failed operation can still change part of the working copy.
function Set-TfvcSourceDirty {
    foreach ($marker in 'needs-build', 'needs-test') { [IO.File]::WriteAllText("$clientDir\build\$marker", '') }
}

# When no /collection is supplied TF selects the server from the local workspace.
function Assert-TfCollection([string[]]$Arguments) {
    $explicit = @($Arguments -match '^[-/]+collection')
    if ($explicit) {
        if ($explicit.Count -ne 1 -or $explicit[0] -ne $server) { throw 'Unexpected TFVC collection.' }
        return
    }
    Import-TeamExplorer
    [void][Reflection.Assembly]::LoadFrom("$(Split-Path $tf)\Microsoft.TeamFoundation.VersionControl.Client.dll")
    $info = [Microsoft.TeamFoundation.VersionControl.Client.Workstation]::Current.GetLocalWorkspaceInfo("$clientDir\src\Metadata")
    if ($info.Name -ne $workspace -or ([string]$info.ServerUri).TrimEnd('/') -ne $cfg.tfvc.collection.TrimEnd('/')) {
        throw "Cannot verify the local TFVC workspace for $Client. Check the mapping and organization."
    }
}

# Keep OAuth out of the OS argument list. Never retry a TF command after submission.
function Invoke-Tf([string[]]$Arguments, [int[]]$Allowed = @(0)) {
    if ($localCollection) {
        $ErrorActionPreference = 'Continue'
        $script:tfOutput = & $tf vc @Arguments /noprompt 2>&1 | ForEach-Object { "$_" }
        $script:tfExit = $LASTEXITCODE
    } else {
        Connect-Api
        Assert-TfCollection $Arguments
        if (-not ('TfOAuth' -as [type])) { Add-Type -Path "$PSScriptRoot\TfOAuth.cs" }
        $result = [TfOAuth]::Run($tf, $Arguments, $http.DefaultRequestHeaders.Authorization.Parameter, (Get-Location).ProviderPath)
        $script:tfOutput = $result.Lines
        $script:tfExit = $result.ExitCode
    }
    if ($tfOutput -match 'TF30063|TF400813|VS30063|TF401019|TF400324') { throw "Cannot reach TFVC for $Client. Check status and permissions before retrying." }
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

function Import-TeamExplorer {
    if (-not $tf) { Find-Tf }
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
}

# One silently acquired and verified identity for REST and TFVC in this operation.
function Connect-Api([int]$TimeoutSeconds = 100) {
    if ($http) {
        if ($localCollection -or $http.RenewAt -gt [DateTimeOffset]::UtcNow) { return }
        $http.Dispose()
        $script:http = $null
    }
    Add-Type -AssemblyName System.Net.Http
    if (-not $localCollection) {
        Connect-DevOpsProfile $TimeoutSeconds
        return
    }
    Import-TeamExplorer
    $account = New-Object Microsoft.VisualStudio.Services.Client.VssClientCredentials
    $account.PromptType = 'DoNotPrompt'
    # Making the connection tells the account which organization it is for.
    [void](New-Object Microsoft.VisualStudio.Services.WebApi.VssConnection([Uri]$cfg.tfvc.collection, $account))
    $script:http = New-Object Net.Http.HttpClient((New-Object Microsoft.VisualStudio.Services.Common.VssHttpMessageHandler($account, (New-Object Microsoft.VisualStudio.Services.Common.VssHttpRequestSettings))))
    $http.Timeout = [TimeSpan]::FromSeconds($TimeoutSeconds)
}

# Limit optional evidence reads even when a server omits Content-Length.
function Read-LimitedContent($Response, [int]$Limit) {
    if ($Response.Content.Headers.ContentLength -gt $Limit -or !$Response.Content.LoadIntoBufferAsync($Limit).Wait(15000)) {
        throw 'Evidence response too large or timed out.'
    }
}

# Calls the REST API of the client's project, or of its whole organization. $Path starts after "_apis/".
function Invoke-Api([string]$Path, [string]$Method = 'Get', $Body, [string]$ContentType = 'application/json', [switch]$Organization,
    [switch]$ReleaseApi, [int]$MaxResponseBytes) {
    Connect-Api
    $project = if ($Organization) { '' } else { '/' + [Uri]::EscapeDataString($cfg.tfvc.branch.Split('/')[1]) }
    $collection = ([string]$cfg.tfvc.collection).TrimEnd('/')
    if ($ReleaseApi) {
        # Never follow a release URL from an artifact or a local observation with the authenticated HTTP client.
        if ($Method -ne 'Get' -or $Body -or $Organization -or $Path -notmatch '\Arelease/(deployments|releases/[1-9]\d*)\?[\w.$=&-]+\z' -or
            $collection -notmatch '\Ahttps://(?:dev\.azure\.com/([a-z0-9_-]+)|([a-z0-9-]+)\.visualstudio\.com)\z') {
            throw 'Invalid release query or unsupported organization.'
        }
        $collection = "https://vsrm.dev.azure.com/$($Matches[1])$($Matches[2])"
    }
    $call = New-Object Net.Http.HttpRequestMessage((New-Object Net.Http.HttpMethod($Method.ToUpper())), "$collection$project/_apis/$Path")
    if ($Body) { $call.Content = New-Object Net.Http.StringContent((ConvertTo-Json -InputObject $Body -Depth 6), [Text.Encoding]::UTF8, $ContentType) }
    try {
        $answer = if ($MaxResponseBytes) { $http.SendAsync($call, [Net.Http.HttpCompletionOption]::ResponseHeadersRead).GetAwaiter().GetResult() }
            else { $http.SendAsync($call).GetAwaiter().GetResult() }
    } catch {
        $why = $_.Exception.GetBaseException()
        if ($why.GetType().Name -match 'Unauthorized') { throw "$Client is not signed in to Azure DevOps. Use sign-in.ps1 -Client $Client" }
        throw "Azure DevOps did not answer to $Method ${Path}: $($why.Message)"
    }
    try {
        $status = [int]$answer.StatusCode
        if ($status -in 401, 403) { throw "$Client : this account is not signed in, or may not do this ($Method $Path). Use sign-in.ps1 -Client $Client, or ask the client for the permission." }
        if ($status -ge 300) { throw "Azure DevOps answered $status to $Method $Path" }
        if ($answer.Content.Headers.ContentType.MediaType -ne 'application/json') { throw "$Client : Azure DevOps asked for a sign-in. Use sign-in.ps1 -Client $Client" }
        if ($MaxResponseBytes) { Read-LimitedContent $answer $MaxResponseBytes }
        $answer.Content.ReadAsStringAsync().GetAwaiter().GetResult() | ConvertFrom-Json
    } finally { $answer.Dispose(); $call.Dispose() }
}
