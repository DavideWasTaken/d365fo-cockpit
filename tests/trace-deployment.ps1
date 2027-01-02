# Windows PowerShell 5.1. Real request construction against synthetic, in-memory HTTP responses.
$ErrorActionPreference = 'Stop'
$previous = $env:D365_ROOT
$temp = (Resolve-Path -LiteralPath ([IO.Path]::GetTempPath())).Path
$base = Join-Path $temp "cockpit-deployment-$([guid]::NewGuid())"
try {
    $env:D365_ROOT = $base
    $dir = "$base\clients\Demo"
    [void][IO.Directory]::CreateDirectory($dir)
    foreach ($name in 'azure-devops','devops-login','trace-deployment','build-branch') {
        Copy-Item -LiteralPath "$PSScriptRoot\..\scripts\$name.ps1" -Destination $base
    }
    '{"name":"Demo","tfvc":{"branch":"$/ERP/DEV","collection":"https://dev.azure.com/Example"}}' |
        Set-Content -LiteralPath "$dir\client.json"
    @'
Add-Type -AssemblyName System.Net.Http
function Connect-Api {
    $script:http = [pscustomobject]@{}
    $http | Add-Member ScriptMethod Dispose {}
    $http | Add-Member ScriptMethod SendAsync {
        param($request)
        $uri = $request.RequestUri
        $url = [Uri]::UnescapeDataString($uri.AbsoluteUri)
        $calls.Add("$($request.Method) $url")
        $reply = [Net.Http.HttpResponseMessage]::new()
        $body = Get-FixtureData $url
        $reply.Content = [Net.Http.StringContent]::new(($body | ConvertTo-Json -Depth 12), [Text.Encoding]::UTF8, 'application/json')
        [Threading.Tasks.Task]::FromResult($reply)
    }
}
'@ | Add-Content -LiteralPath "$base\azure-devops.ps1"
    function Get-FixtureData([string]$Url) {
        if ($Url -match '/wit/workitems/123\?') {
            $links = if ($scenario -ne 'NoLinks') { @{url='vstfs:///VersionControl/Changeset/11'} }
            return @{ id=123; fields=@{'System.TeamProject'='ERP'}; relations=@($links) }
        }
        if ($Url -match '/release/deployments\?') {
            if ($scenario -eq 'Denied') { throw 'private error text' }
            $deployment = @{ id=4; release=@{id=5}; releaseEnvironment=@{name='Test Area'}; releaseDefinition=@{id=6}
                definitionEnvironmentId=7; completedOn='2025-01-02T10:00:00Z'; deploymentStatus='succeeded' }
            if ($scenario -eq 'WrongEnvironment') { $deployment.releaseEnvironment.name = 'Test Area Next' }
            if ($scenario -eq 'FailedDeployment') { $deployment.deploymentStatus = 'failed' }
            if ($scenario -eq 'Ambiguous') {
                $second = $deployment.Clone()
                $second.definitionEnvironmentId = 8
                return @{value=@($deployment, $second)}
            }
            return @{value=@($deployment)}
        }
        if ($Url -match '/release/releases/5\?') {
            $ref = @{version=@{id='88'}; definition=@{id='12'}; project=@{id='abc'; name='ERP'}}
            if ($scenario -eq 'OtherProject') { $ref.project.id = 'def' }
            return @{id=5; artifacts=@(@{type='Build'; definitionReference=$ref})}
        }
        if ($Url -match '/build/builds/88/artifacts\?') {
            if ($scenario -eq 'NoArtifacts') { return @{value=@()} }
            return @{value=@(@{name='Package'; resource=@{downloadUrl='https://invalid.example/private'}})}
        }
        if ($Url -match '/build/builds(/88)?\?') {
            $build = @{id=88; sourceVersion='C55'; repository=@{type='TfsVersionControl'}; status='completed'; result='succeeded'
                definition=@{id=12;revision=3}; project=@{id='abc'; name='ERP'}; buildNumber='1.2.3.4'}
            if ($scenario -eq 'WrongBuild') { $build.definition.id = 13 }
            if ($scenario -eq 'FailedBuild') { $build.result = 'failed' }
            if ($scenario -eq 'NoBuild') { throw 'private error text' }
            if ($Url -match '/88\?') { return $build }
            return @{value=@($build)}
        }
        if ($Url -match '/build/definitions/12\?revision=3&') {
            $map = @{mappingType='map';serverPath='$/ERP/UAT/Metadata';localPath='\Metadata'}
            $maps = @($map)
            if ($scenario -eq 'WrongBranch') { $map.serverPath = '$/ERP/UAT-old' }
            if ($scenario -eq 'Cloak') { $maps += @{mappingType='cloak';serverPath='$/ERP/UAT/Metadata/Shop'} }
            return @{repository=@{properties=@{tfvcMapping=(@{mappings=$maps} | ConvertTo-Json -Depth 5)}}}
        }
        if ($Url -match '/tfvc/changesets/(11|27|33|63)/changes\?') {
            $id = [int]$Matches[1]
            return @{count=2;value=@(foreach ($name in 'A','B') {
                $source = "$/ERP/DEV/Metadata/Shop/Shop/AxClass/$name.xml"
                $entry = @{changeType='edit'; item=@{path=$source; version=$id; hashValue="hash-$name"}}
                if ($id -ne 11) {
                    $entry.item.path = $source.Replace('/DEV/','/UAT/')
                    $entry.changeType = 'merge, edit'
                    $entry.mergeSources = @(@{serverItem=$source; versionFrom=11; versionTo=12; isRename=$false})
                    if ($scenario -eq 'UnrelatedMerge') { $entry.mergeSources[0].versionFrom = 12 }
                    if ($id -in 33,63) { $entry.changeType = 'rollback'; $entry.mergeSources = @() }
                }
                $entry
            })}
        }
        if ($Url -match '/tfvc/items\?path=(.+?)/([AB]).xml&') {
            $path = $Matches[1]; $name = $Matches[2]
            $value = @{path="$path/$name.xml";version=27;hashValue="hash-$name"}
            if ($name -eq 'B' -and $scenario -eq 'Partial') { $value.hashValue = 'different' }
            if ($scenario -eq 'Rollback') { $value.version = 33; $value.hashValue = 'reverted' }
            if ($scenario -eq 'AfterBuild' -and $Url -notmatch 'versionDescriptor') {
                $value.version = 63; $value.hashValue = 'reverted'
            }
            return $value
        }
        throw "Unexpected request $Url"
    }
    function Test-Trace($Scenario, $Pattern) {
        $calls = [Collections.Generic.List[string]]::new()
        $observation = @{ client='Demo'; branch='$/ERP/UAT'; collection='https://dev.azure.com/Example'; environment='Test Area'
            deploymentId=4; releaseId=5; buildId=88; artifactName='Package'; installedVersion='1.2.3.4'; observedUtc='2025-01-02T11:00:00Z' }
        if ($scenario -eq 'Stale') { $observation.observedUtc = '2024-12-01T10:00:00Z' }
        if ($scenario -eq 'OtherClient') { $observation.client = 'Other' }
        if ($scenario -eq 'OldBuild') { $observation.buildId = 87 }
        if ($scenario -eq 'OtherVersion') { $observation.installedVersion = '1.2.3.5' }
        $file = "$dir\deployment-evidence.json"
        if ($scenario -eq 'NoEvidence') { [IO.File]::Delete($file) }
        else { $observation | ConvertTo-Json | Set-Content -LiteralPath $file }
        $result = (& "$base\trace-deployment.ps1" -Client Demo -WorkItem 123 -TargetBranch '$/ERP/UAT' -Environment 'Test Area' -Definition 12 -ReleaseDefinition 6 6>&1) -join "`n"
        if ($result -match 'private|invalid.example' -or $result -notmatch $Pattern -or
            ($scenario -notin 'Complete','AfterBuild' -and ($result -notmatch 'Status UNKNOWN' -or $result -match 'DEPLOYED_AS_REPORTED'))) {
            throw "$scenario failed. $result  $calls"
        }
        foreach ($call in $calls) {
            if ($call -notmatch '^GET https://(dev\.azure\.com/Example/(ERP/)?_apis/(build|wit|tfvc)|vsrm\.dev\.azure\.com/Example/ERP/_apis/release)/') {
                throw "Out-of-scope request $call"
            }
        }
        if ($scenario -eq 'Complete' -and (!($calls -match '/tfvc/items\?.*versionDescriptor.version=55') -or
             !($calls -match 'release/deployments\?.*definitionId=6') -or $result -notmatch 'C11.*C27')) { throw 'Missing exact trace' }
    }
    Test-Trace Complete 'Status DEPLOYED_AS_REPORTED'
    Test-Trace Partial 'partial'
    Test-Trace Rollback 'rollback'
    Test-Trace Denied 'build 88'
    Test-Trace NoBuild 'C11.*C27'
    Test-Trace AfterBuild 'after build.*rollback'
    foreach ($case in 'FailedBuild','WrongBuild','WrongBranch','Cloak','NoEvidence','NoArtifacts','Stale','OldBuild',
             'OtherVersion','OtherClient','OtherProject','FailedDeployment','WrongEnvironment','Ambiguous','UnrelatedMerge','NoLinks') {
        Test-Trace $case 'UNKNOWN'
    }
    Write-Host 'Offline deployment trace checks passed.'
} finally {
    $env:D365_ROOT = $previous
    if ((Resolve-Path -LiteralPath $base).Path -eq $base -and (Split-Path -Parent $base) -eq $temp.TrimEnd('\')) {
        Remove-Item -LiteralPath $base -Recurse -Force
    }
}
