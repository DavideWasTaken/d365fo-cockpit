# Compares local Dynamics packages with the latest successful TFVC builds in this project.
#   .\check-client-version.ps1 -Client Contoso
param([Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9_-]+$')][string]$Client)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\azure-devops.ps1"
$branch = ([string]$cfg.tfvc.branch).TrimEnd('/')
$collection = ([string]$cfg.tfvc.collection).TrimEnd('/')
if ($cfg.name -ne $Client -or $cfg.version -notmatch '^\d+\.\d+\.\d+$' -or
    $branch -notmatch '^\$/[^/\r\n]+/[^\r\n]+$' -or
    $collection -notmatch '^(https://(dev\.azure\.com/[a-z0-9_-]+|[a-z0-9-]+\.visualstudio\.com)|http://localhost(:\d+)?(/[\w.-]+){1,2})$') {
    throw "Check the version and TFVC connection in client.json for $Client."
}
$project = [Uri]::EscapeDataString($branch.Split('/')[1])
$packages = 'Application1.DevALM.BuildXpp', 'Application2.DevALM.BuildXpp', 'ApplicationSuite.DevALM.BuildXpp',
            'Platform.DevALM.BuildXpp', 'Platform.CompilerPackage'
$installed = @{}
foreach ($suffix in $packages) {
    $name = "Microsoft.Dynamics.AX.$suffix"
    try {
        $file = "$root\versions\$($cfg.version)\$name\$name.nuspec"
        $spec = ([xml](Get-Content -LiteralPath $file -Raw)).package.metadata
        if ($spec.id -eq $name -and $spec.version -match '^\d+\.\d+\.\d+\.\d+$') { $installed[$suffix] = $spec.version }
    } catch { continue }
}

# Read only successful NuGet steps. Keep conflicting evidence unknown even if another line matches.
function Get-BuildPackages([int]$BuildId) {
    $found = @{}
    $taskList = (Invoke-Api "build/builds/$BuildId/timeline?api-version=7.1").records
    $logs = @($taskList | Where-Object {
        $_.result -eq 'succeeded' -and $_.log.id -match '^\d+$' -and
        ($_.name -match 'nuget.*(install|restore)|(install|restore).*nuget' -or $_.task.name -eq 'NuGetCommand')
    } | ForEach-Object { [int]$_.log.id } | Sort-Object -Unique)
    if (!$logs.Count) { return @{ issue = 'No successful NuGet install or restore log.' } }
    if ($logs.Count -gt 3) { return @{ issue = 'More than three NuGet logs.' } }
    $pattern = '(?i)\bMicrosoft\.Dynamics\.AX\.([a-z0-9.]+?)[ ./]+(\d+\.\d+\.\d+\.\d+)\b'
    foreach ($logId in $logs) {
        # Ask for one extra line to detect a partial log before comparing versions.
        $lines = (Invoke-Api "build/builds/$BuildId/logs/${logId}?startLine=0&endLine=2001&%24format=json&api-version=7.1").value
        if (@($lines).Count -gt 2000) { return @{ issue = 'NuGet log exceeds the 2000-line limit.' } }
        foreach ($line in $lines) {
            foreach ($match in [regex]::Matches($line, $pattern)) {
                $key = $match.Groups[1].Value
                $value = $match.Groups[2].Value
                if ($key -notin $packages) { continue }
                if ($found.ContainsKey($key) -and $found[$key] -ne $value) { $value = '?' }
                $found[$key] = $value
            }
        }
    }
    return $found
}

# A pipeline can change its mappings. Read the revision recorded by the build.
function Get-BuildBranch($Build) {
    $id = [int]$Build.definition.id
    $revision = [int]$Build.definition.revision
    if ($id -le 0 -or $revision -le 0) { throw 'Missing definition or revision' }
    $definition = Invoke-Api "build/definitions/${id}?revision=$revision&api-version=7.1"
    $mapping = $definition.repository.properties.tfvcMapping | ConvertFrom-Json
    $paths = @($mapping.mappings | Where-Object {
        $_.mappingType -eq 'map' -and $_.serverPath -match '^\$/[^/\r\n]+/[^\r\n]+$' -and
        ($_.localPath -match '^[\\/](Metadata[\\/]?)?$' -or $_.serverPath.TrimEnd('/') -match '/Metadata$')
    } | ForEach-Object { $_.serverPath.TrimEnd('/') -replace '/Metadata$','' } | Sort-Object -Unique)
    if ($paths.Count -ne 1 -or $paths[0].Split('/')[1] -ne $branch.Split('/')[1]) { return }
    # A pipeline publishing NuGet packages can map the shared Build folder as its root.
    if ($paths[0] -eq $branch -or $paths[0] -notmatch '/Build$') { return $paths[0] }
}

function Format-Packages($Versions) {
    ($packages | ForEach-Object { if ($Versions[$_]) { $Versions[$_] } else { '?' } }) -join ' '
}

function Write-BuildVersion($Label, $Path, $Build) {
    if (!$Build) { Write-Host "$Label $Path  UNKNOWN  No matching successful build found."; return }
    try { $versions = Get-BuildPackages $Build.id } catch { $versions = @{ issue = 'Build timeline or log unavailable.' } }
    $result = 'MATCH'
    if ($versions.issue) { $result = "UNKNOWN  $($versions.issue)" }
    elseif ($installed.Count -ne $packages.Count) { $result = 'UNKNOWN  Local package metadata missing or invalid.' }
    elseif ($packages | Where-Object { !$versions[$_] -or $versions[$_] -eq '?' }) { $result = 'UNKNOWN  Missing or conflicting NuGet versions.' }
    elseif ($packages | Where-Object { $installed[$_] -ne $versions[$_] }) { $result = 'DIFFERENT' }
    $date = ([DateTimeOffset]$Build.finishTime).UtcDateTime.ToString('yyyy-MM-dd HH:mm')
    $warning = if ($newerUnreadable[$Path]) { '  A newer build could not be mapped.' }
    Write-Host "$Label $Path  Latest verifiable build $($Build.id) (definition $($Build.definition.id)), $date UTC$warning  $result"
    Write-Host "  $(Format-Packages $versions)"
    Write-Host "  $collection/$project/_build/results?buildId=$($Build.id)"
}

Write-Host "$Client, Dynamics $($cfg.version). Versions in order of Application1, Application2, ApplicationSuite, Platform and Compiler."
Write-Host "Local  $(Format-Packages $installed)"
$latest = @{}
$newerUnreadable = @{}
$unreadable = $false
try {
    $runs = (Invoke-Api 'build/builds?resultFilter=succeeded&statusFilter=completed&queryOrder=finishTimeDescending&maxBuildsPerDefinition=1&$top=41&api-version=7.1').value
    # Runs arrive newest first. An unreadable definition could belong to any later row.
    foreach ($run in $runs | Select-Object -First 40) {
        if ($run.repository.type -ne 'TfsVersionControl' -or $run.result -ne 'succeeded') { continue }
        try {
            if ($run.id -notmatch '^\d+$' -or !$run.finishTime) { throw 'Incomplete build' }
            $path = Get-BuildBranch $run
            if ($path -and !$latest.ContainsKey($path)) {
                $latest[$path] = $run
                $newerUnreadable[$path] = $unreadable
            }
        } catch { $unreadable = $true }
    }
    Write-BuildVersion 'Configured' $branch $latest[$branch]
    $latest.Keys | Where-Object { $_ -ne $branch } | Sort-Object { [DateTimeOffset]$latest[$_].finishTime } -Descending |
        Select-Object -First 3 | ForEach-Object { Write-BuildVersion 'Other' $_ $latest[$_] }
    if ($unreadable -or @($runs).Count -gt 40) { Write-Host 'Partial results. Some build definitions were unavailable or outside the 40-definition limit.' }
    Write-Host 'Only successful builds with verified mappings are shown, including up to three other branches. ? means missing or conflicting evidence. Build versions do not confirm deployed versions.'
} catch {
    throw "Cannot check builds for $Client. Check Azure DevOps access and build permissions."
} finally {
    if ($http) { $http.Dispose() }
}
