# Run with Windows PowerShell 5.1. No login, network, or installed Dynamics version.
$ErrorActionPreference = 'Stop'
$script = "$PSScriptRoot\..\scripts\check-client-version.ps1"
if (-not (Test-Path -LiteralPath $script)) { throw 'Missing check-client-version.ps1' }
$dir = Join-Path ([IO.Path]::GetTempPath()) "cockpit-version-$([guid]::NewGuid())"
New-Item -ItemType Directory -Path $dir | Out-Null
try {
    Copy-Item -LiteralPath $script -Destination $dir
    Copy-Item -LiteralPath "$PSScriptRoot\..\scripts\build-branch.ps1" -Destination $dir
    $ids = 'Application1.DevALM.BuildXpp', 'Application2.DevALM.BuildXpp', 'ApplicationSuite.DevALM.BuildXpp',
           'Platform.DevALM.BuildXpp', 'Platform.CompilerPackage'
    foreach ($id in $ids) {
        $name = "Microsoft.Dynamics.AX.$id"
        $version = if ($id -like 'Platform*') { '7.0.8000.30' } else { '10.0.2000.40' }
        $folder = "$dir\versions\10.0.99\$name"
        New-Item -ItemType Directory -Path $folder | Out-Null
        "<package xmlns='urn:test'><metadata><id>$name</id><version>$version</version></metadata></package>" |
            Set-Content -LiteralPath "$folder\$name.nuspec"
    }
    @'
$root = $PSScriptRoot
$cfg = @{ name=$Client; version='10.0.99'; tfvc=@{ collection=$org; branch='$/Project One/Trunk/Dev' } }
function Invoke-Api([string]$Path, [string]$Method = 'Get') {
    if ($Method -ne 'Get') { throw 'Read-only operations only' }
    $requests.Add($Path)
    if ($Path -like 'build/builds?*' -and $Path -match 'resultFilter=succeeded' -and $Path -match 'maxBuildsPerDefinition=1') {
        return @{value=@(foreach ($i in 5,4,3,2,1) {
            @{id=$i; definition=@{id=$i; revision=7}; result='succeeded'; repository=@{type='TfsVersionControl'}
              finishTime="2026-04-0${i}T09:00:00Z"; _links=@{web=@{href='https://invalid.example/private'}}}
        })}
    }
    if ($Path -match '^build/definitions/([1-5])\?revision=7&') {
        if ($scenario -eq 'UnreadableNewest' -and $Matches[1] -eq '5') { throw 'private definition error' }
        $branch = switch ($Matches[1]) {
            5 { 'Dev-Next' }
            4 { 'Dev/Metadata' }
            3 { 'Dev' }
            2 { 'BUILD' }
            1 { 'Archive' }
        }
        if ($scenario -eq 'OtherOnly') { $branch='Dev-Next' }
        $mapped = @(
            @{serverPath='$/Project One/Trunk/' + $branch; mappingType='map'; localPath='\'}
            @{serverPath='$/Project One/Build'; mappingType='map'; localPath='\Build'}
            @{serverPath='$/Project One/Trunk/Excluded'; mappingType='cloak'; localPath='\'}
        )
        return @{repository=@{properties=@{tfvcMapping=(@{mappings=$mapped} | ConvertTo-Json -Depth 4)}}}
    }
    if ($Path -match '^build/builds/\d+/timeline\?') {
        if ($scenario -eq 'NoStep') { return @{ records=@() } }
        return @{ records=@(
            @{name='NuGet install Packages'; result='succeeded'; log=@{id=7}}
            @{name='Publish'; result='succeeded'; log=@{id=8}}
        ) }
    }
    if ($Path -match '^build/builds/([1-5])/logs/7\?.*endLine=\d+') {
        $number = $Matches[1]
        if ($scenario -eq 'Unavailable') { throw 'private exception text' }
        return @{value=@(
            if ($scenario -eq 'Large') { for ($i=0; $i -lt 2000; $i++) { 'extra line' } }
            'private log text'
            foreach ($id in $ids) {
                if ($id -eq 'Platform.CompilerPackage' -and $scenario -eq 'Missing') { continue }
                $version = if ($id -like 'Platform*') { '7.0.8000.30' } else { '10.0.2000.40' }
                if ($number -ne 4 -or ($scenario -eq 'Patch' -and $id -eq 'Application2.DevALM.BuildXpp')) { $version='10.0.2000.42' }
                "Installed Microsoft.Dynamics.AX.$id $version"
                "https://invalid.example/Microsoft.Dynamics.AX.$id/$version"
                "Microsoft.Dynamics.AX.$id.$version.nupkg"
            }
            if ($scenario -eq 'Conflict') { 'Microsoft.Dynamics.AX.Platform.CompilerPackage 7.0.8000.31' }
        )}
    }
    throw "Unexpected request $Path"
}
'@ | Set-Content -LiteralPath "$dir\azure-devops.ps1"
    function Assert-Report($Scenario, $Org, $Expected) {
        $requests = New-Object Collections.Generic.List[string]
        $output = (& "$dir\check-client-version.ps1" -Client Example 6>&1) -join "`n"
        if ($output -notmatch $Expected -or $output -match 'private|invalid.example|/BUILD\s' -or
            $requests -match '/logs/8\?|/builds/[23]/logs/') { throw "$Scenario failed: $output" }
        $output
    }
    $url = 'https://dev.azure.com/Example'
    $report = Assert-Report Full $url 'Configured.*Dev.*MATCH'
    foreach ($evidence in '2026-04-04','https://dev.azure.com/Example/Project%20One/_build/results?buildId=4',
             '10.0.2000.40','7.0.8000.30','Dev-Next','2026-04-05','10.0.2000.42') {
        if (-not $report.Contains($evidence)) { throw "Missing $evidence in $report" }
    }
    $legacy = Assert-Report Patch 'https://example.visualstudio.com' 'Configured.*Dev.*DIFFERENT'
    if ($legacy -notmatch 'https://example.visualstudio.com/Project%20One/_build/results\?buildId=4') { throw 'Wrong build link' }
    Assert-Report UnreadableNewest $url 'Configured.*Dev.*latest verifiable build 4.*2026-04-04.*newer.*MATCH' | Out-Null
    foreach ($case in 'Conflict','Missing','OtherOnly') {
        Assert-Report $case $url 'Configured.*Dev.*UNKNOWN' | Out-Null
    }
    Assert-Report Large $url 'Configured.*Dev.*UNKNOWN.*line limit' | Out-Null
    Assert-Report Unavailable $url 'Configured.*Dev.*UNKNOWN.*unavailable' | Out-Null
    Assert-Report NoStep $url 'Configured.*Dev.*UNKNOWN.*No successful NuGet' | Out-Null
    Rename-Item -LiteralPath "$folder\$name.nuspec" -NewName 'missing.nuspec'
    Assert-Report MissingLocal $url 'Configured.*Dev.*UNKNOWN' | Out-Null
    try { Assert-Report Invalid 'https://dev.azure.com.invalid/Example' 'UNKNOWN'; throw 'Invalid organization accepted' }
    catch { if ($_.Exception.Message -notmatch 'client.json') { throw } }
    Write-Host 'Client version checks passed.'
} finally {
    if ((Resolve-Path -LiteralPath $dir).Path -eq $dir) { Remove-Item -LiteralPath $dir -Recurse -Force }
}
