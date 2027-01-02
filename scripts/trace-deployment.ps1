# Trace TFVC file versions through a Classic release. Read-only, including during incomplete lookups.
# .\trace-deployment.ps1 -Client Demo -WorkItem 123 -TargetBranch '$/ERP/UAT' -Environment 'Test Area'
param(
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9_-]+$')][string]$Client,
    [Parameter(Mandatory)][ValidateRange(1,[int]::MaxValue)][int]$WorkItem,
    [Parameter(Mandatory)][ValidatePattern('\A[^\p{C}]{1,128}\z')][string]$Environment,
    [string]$TargetBranch,
    [ValidateRange(1,[int]::MaxValue)][int]$Definition,
    [ValidateRange(1,[int]::MaxValue)][int]$ReleaseDefinition
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\azure-devops.ps1"
. "$PSScriptRoot\build-branch.ps1"
$branch = [string]$cfg.tfvc.branch
$project = $branch.Split('/')[1]
if (!$TargetBranch) { $TargetBranch = $branch }
if ($cfg.name -ne $Client -or !$project -or $TargetBranch -notmatch '\A\$/[^/]+/[^;*?"\\\p{C}]+\z' -or
    $TargetBranch.Split('/')[1] -ne $project -or $TargetBranch -match '/(\.\.?)?(/|$)') {
    throw 'Select a branch of the configured Azure DevOps project.'
}

# Bound the number of requests. A partial response must not establish a deployment.
$cache = @{}
function Get-TraceChanges([int]$Id) {
    if (!$cache.ContainsKey($Id)) {
        $page = Invoke-Api "tfvc/changesets/$Id/changes?`$top=1000&api-version=7.1" -Organization
        $rows = @($page.value)
        if (!$rows.Count -or $rows.Count -ge 1000 -or $rows.Count -ne $page.count) { throw 'Incomplete changeset.' }
        $cache[$Id] = $rows
    }
    $cache[$Id]
}

function Get-ReleaseEvidence {
    $filter = if ($ReleaseDefinition) { "&definitionId=$ReleaseDefinition" }
    $page = Invoke-Api "release/deployments?latestAttemptsOnly=true&queryOrder=descending&`$top=100$filter&api-version=7.1" -ReleaseApi
    $deployments = @($page.value | Where-Object { $_.releaseEnvironment.name -eq $Environment -and
        (!$ReleaseDefinition -or $_.releaseDefinition.id -eq $ReleaseDefinition) })
    $scopes = @($deployments | ForEach-Object { "$($_.releaseDefinition.id)/$($_.definitionEnvironmentId)" } | Sort-Object -Unique)
    if ($scopes.Count -ne 1 -or $scopes[0] -notmatch '^[1-9]\d*/[1-9]\d*$' -or @($page.value).Count -ge 100) {
        Write-Host 'No unique Classic release environment in the deployment window. Check the release definition.'
        return
    }
    $latest = $deployments[0]
    $releaseId = [int]$latest.release.id
    Write-Host "Release $releaseId, deployment $($latest.id), $Environment, $($latest.deploymentStatus), completed $($latest.completedOn)"
    if ($latest.deploymentStatus -ne 'succeeded' -or $releaseId -lt 1 -or !$latest.completedOn -or [int]$latest.id -lt 1) { return }
    $release = Invoke-Api "release/releases/$($releaseId)?api-version=7.1" -ReleaseApi
    $references = @($release.artifacts | Where-Object { $_.type -eq 'Build' -and
        (!$Definition -or [int]$_.definitionReference.definition.id -eq $Definition) } | ForEach-Object { $_.definitionReference })
    if ($release.id -ne $releaseId -or $references.Count -ne 1) { return }
    $ref = $references[0]
    $id = [int]$ref.version.id
    if ($id -lt 1 -or !$ref.project.id -or $ref.project.name -ne $project) { return }
    $run = Invoke-Api "build/builds/$($id)?api-version=7.1"
    if ($run.id -ne $id -or $run.definition.id -ne $ref.definition.id -or $run.project.id -ne $ref.project.id) { return }
    @{ deployment = $latest; build = $run }
}

function Get-TargetRevision($Change, [int]$Version, [string]$Target) {
    $path = [Uri]::EscapeDataString($Target)
    $filter = if ($Version) { "&versionDescriptor.versionType=changeset&versionDescriptor.version=$Version" }
    $item = Invoke-Api "tfvc/items?path=$path$filter&api-version=7.1"
    $id = [int]$item.version
    if ($item.path -ne $Target -or ($Version -and $id -gt $Version) -or $id -lt 1) { throw 'Invalid item response.' }
    $rows = @(Get-TraceChanges $id | Where-Object { $_.item.path -eq $Target })
    if ($rows.Count -ne 1) { throw 'Cannot identify target change.' }
    $row = $rows[0]
    $trace = "C$($Change.id) $($Change.path) -> C$id $Target"
    if ($Version) {
        try {
            $head = Invoke-Api "tfvc/items?path=$path&api-version=7.1"
            if ($head.path -ne $Target -or [int]$head.version -lt $id) { throw 'Invalid HEAD.' }
            if ([int]$head.version -gt $Version) {
                $later = Get-TraceChanges $head.version | Where-Object { $_.item.path -eq $Target }
                Write-Host "After build C$Version, $Target changed in C$($head.version) $($later.changeType)."
            }
        } catch { Write-Host "Current branch version of $Target unavailable." }
    }
    if ($row.changeType -match 'rollback|delete|rename') { Write-Host "$trace  $($row.changeType)"; return $false }
    if ($id -lt $Change.id -or !$item.hashValue -or $item.hashValue -cne $Change.hash) { Write-Host "$trace  DIFFERENT or subsequently modified"; return $false }
    if ($Change.path -eq $Target -and $id -eq $Change.id) { Write-Host "$trace  direct"; return $true }
    $matchesSource = @($row.mergeSources | Where-Object { !$_.isRename -and $_.serverItem -eq $Change.path -and
        [int]$_.versionFrom -gt 0 -and [int]$_.versionFrom -le $Change.id -and [int]$_.versionTo -ge $Change.id })
    if ($row.changeType -notmatch '\bmerge\b' -or !$matchesSource) { Write-Host "$trace  same content, lineage UNKNOWN"; return $false }
    Write-Host "$trace  merge and file content match"
    $true
}

Write-Host "$Client, work item $WorkItem, target $TargetBranch, environment $Environment"
$result = 'UNKNOWN'
$step = 'work item and linked changesets'
try {
    $item = Invoke-Api "wit/workitems/$($WorkItem)?`$expand=relations&api-version=7.1"
    if ($item.id -ne $WorkItem -or $item.fields.'System.TeamProject' -ne $project) { throw 'Wrong project.' }
    $ids = @($item.relations | ForEach-Object { if ($_.url -match '^vstfs:///VersionControl/Changeset/([1-9]\d*)$') { [int]$Matches[1] } } | Sort-Object -Unique)
    Write-Host "Linked changesets $($ids -join ', ')"
    if (!$ids -or $ids.Count -gt 30) { throw 'Unsupported changeset count.' }
    $files = @{}
    foreach ($id in $ids) {
        foreach ($row in Get-TraceChanges $id) {
            if ($row.item.isFolder) { continue }
            $path = [string]$row.item.path
            if ($path -notmatch '\A\$/([^/]+)/.+?/(Metadata/[^\p{C}]+)\z' -or $Matches[1] -ne $project -or
                $row.changeType -match 'rollback|delete|rename' -or $row.item.version -ne $id) {
                Write-Host "C$id includes $($row.changeType) or an unsupported path. Review the changeset."
                throw 'Unsupported source change.'
            }
            $files[$path] = @{ id = $id; path = $path; target = "$TargetBranch/$($Matches[2])"; hash = $row.item.hashValue }
        }
    }
    if (!$files.Count -or $files.Count -gt 100) { throw 'Unsupported file count.' }
    $version = 0
    $artifacts = @()
    $evidence = try { Get-ReleaseEvidence } catch { Write-Host 'Classic release history unavailable.' }
    $build = $evidence.build
    try {
        if (!$build) {
            Write-Host 'Showing build evidence only. No verified release-to-build link.'
            $filter = if ($Definition) { "&definitions=$Definition" }
            $runs = Invoke-Api "build/builds?statusFilter=completed&resultFilter=succeeded&queryOrder=finishTimeDescending&`$top=10$filter&api-version=7.1"
            foreach ($run in $runs.value) {
                if ($run.repository.type -eq 'TfsVersionControl' -and (Get-BuildBranch $run -Strict) -eq $TargetBranch) { $build = $run; break }
            }
        }
        if (!$build -or $build.repository.type -ne 'TfsVersionControl' -or $build.status -ne 'completed' -or $build.result -ne 'succeeded' -or
            ($Definition -and $build.definition.id -ne $Definition) -or (Get-BuildBranch $build -Strict) -ne $TargetBranch -or
            $build.sourceVersion -cnotmatch '^C([1-9]\d*)$') { throw 'Unverified build.' }
        $buildId = [int]$build.id
        $version = [int]$Matches[1]
        Write-Host "Build $buildId, definition $($build.definition.id) revision $($build.definition.revision), $TargetBranch at C$version"
        $artifacts = @( (Invoke-Api "build/builds/$buildId/artifacts?api-version=7.1").value | ForEach-Object { $_.name } )
        Write-Host "Artifacts $($artifacts -join ', ')"
    } catch { Write-Host 'Build or artifact evidence unavailable.' }
    if (!$version) { Write-Host 'Comparing against the latest branch revisions only. No verified build.' }
    $step = 'target revisions'
    $matched = 0
    foreach ($file in $files.Values | Sort-Object path) {
        try { if (Get-TargetRevision $file $version $file.target) { $matched++ } }
        catch { Write-Host "C$($file.id) $($file.path) -> $($file.target) missing or inaccessible" }
    }
    if ($matched -ne $files.Count) { Write-Host "Partial or unverified integration. $matched of $($files.Count) files verified."; return }
    $step = 'independent installed version observation'
    if (!$version -or !$evidence -or !$artifacts) { return }
    $file = Get-Item -LiteralPath "$clientDir\deployment-evidence.json"
    if ($file.Length -gt 16384 -or $file.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Invalid evidence file.' }
    $record = [IO.File]::ReadAllText($file.FullName) | ConvertFrom-Json
    if ($record -isnot [pscustomobject] -or $record.observedUtc -notmatch 'Z$' -or
        ($record.PSObject.Properties | Where-Object { $_.Value -is [array] })) { throw 'Invalid observation.' }
    $observed = [DateTimeOffset]$record.observedUtc
    if ($record.client -ne $Client -or $record.collection -ne $cfg.tfvc.collection -or $record.branch -ne $TargetBranch -or
        $record.environment -ne $Environment -or $record.deploymentId -ne $evidence.deployment.id -or $record.releaseId -ne $evidence.deployment.release.id -or
        $record.buildId -ne $buildId -or $artifacts -cnotcontains $record.artifactName -or $record.installedVersion -notmatch '^\d+(\.\d+){2,3}$' -or
        $record.installedVersion -cne $build.buildNumber -or
        $observed -lt [DateTimeOffset]$evidence.deployment.completedOn -or $observed -gt [DateTimeOffset]::UtcNow) { throw 'Mismatched observation.' }
    Write-Host "Installed version $($record.installedVersion) reported locally at $($observed.ToString('o')). No live environment probe."
    $result = 'DEPLOYED_AS_REPORTED'
} catch {
    Write-Host "Could not verify $step. Check permissions, scope and evidence."
} finally {
    if ($http) { $http.Dispose() }
    Write-Host "Status $result"
}
