# Windows PowerShell 5.1. No sign-in, files from a client or network access.
$ErrorActionPreference = 'Stop'
$previous = $env:D365_ROOT
$temp = (Resolve-Path -LiteralPath ([IO.Path]::GetTempPath())).Path
$base = Join-Path $temp "cockpit-evidence-$([guid]::NewGuid())"
try {
    $env:D365_ROOT = $base
    $dir = "$base\clients\Demo"
    [void][IO.Directory]::CreateDirectory($dir)
    foreach ($name in 'azure-devops','devops-login','bug-evidence') {
        Copy-Item -LiteralPath "$PSScriptRoot\..\scripts\$name.ps1" -Destination $base
    }
    '{"name":"Demo","tfvc":{"branch":"$/ERP Project/DEV","collection":"https://dev.azure.com/Example"}}' |
        Set-Content -LiteralPath "$dir\client.json"
    @'
Add-Type -AssemblyName System.Net.Http
function Connect-Api {
    if ($http) { return }
    $script:http = [pscustomobject]@{}
    $http | Add-Member ScriptMethod Dispose {}
    $http | Add-Member ScriptMethod SendAsync {
        param($request, $completion)
        $url = $request.RequestUri.AbsoluteUri
        $calls.Add("$($request.Method) $url")
        $reply = [Net.Http.HttpResponseMessage]::new()
        if ($url -match '/wit/attachments/') {
            if ($completion -ne 'ResponseHeadersRead') { throw 'Unbounded attachment request' }
            $content = [byte[]]$bytes.Clone()
            if ($scenario -eq 'Binary') { $content[0] = 0 }
            if ($scenario -eq 'Malformed') { $content[0] = 255 }
            if ($scenario -eq 'OversizeResponse') { $content = [byte[]]::new(70000) }
            $reply.Content = [Net.Http.ByteArrayContent]::new($content)
            $type = if ($scenario -eq 'Zip') { 'application/zip' } else { 'application/octet-stream' }
            $reply.Content.Headers.ContentType = [Net.Http.Headers.MediaTypeHeaderValue]::new($type)
        } else {
            $body = Get-FixtureData $url
            $reply.Content = [Net.Http.StringContent]::new(($body | ConvertTo-Json -Depth 10), [Text.Encoding]::UTF8, 'application/json')
        }
        [Threading.Tasks.Task]::FromResult($reply)
    }
}
'@ | Add-Content -LiteralPath "$base\azure-devops.ps1"
    $linked = '11111111-1111-1111-1111-111111111111'
    $other = '22222222-2222-2222-2222-222222222222'
    $bytes = [Text.Encoding]::UTF8.GetBytes(@'
Attachment detail
Authorization: Bearer private-message
client_secret=private
clientSecret=private
{"DatabasePassword":"private"}
DataAccess.SqlPwd=private
sessionToken=private
account_key=private
'@)
    function Get-FixtureData([string]$Url) {
        if ($Url -match '/comments\?') {
            if ($scenario -eq 'Unavailable') { throw 'private error text' }
            if ($Url -match 'continuationToken=') {
                return @{count=1;comments=@(@{workItemId=123;commentId=4;text='Earlier observation'})}
            }
            return @{count=2;continuationToken='one+two&three';nextPage='https://invalid.example/private';comments=@(
                @{workItemId=123;commentId=5;text='Last observation <a href="x">private name</a> user@example.invalid'; createdBy=@{displayName='private user'}},
                @{workItemId=123;commentId=6;text='private deleted';isDeleted=$true})}
        }
        $fields = @{'System.TeamProject'='ERP Project';'System.Title'='Unexpected quantity'
            'System.Description'='<div>Expected &amp; actual</div><script>private script</script><div>password = private</div><DatabasePassword>private</DatabasePassword>'
            'Microsoft.VSTS.Common.AcceptanceCriteria'='Receipt updates quantity'
            'Microsoft.VSTS.TCM.ReproSteps'='<p>Confirm order</p><p>https://invalid.example/private</p>'}
        if ($scenario -eq 'Project') { $fields.'System.TeamProject' = 'Different' }
        if ($scenario -eq 'Long') { $fields.'System.Description' = 'a ' * 60000 }
        $relation = @{rel='AttachedFile';url="https://dev.azure.com/Example/_apis/wit/attachments/$linked";attributes=@{name='Output.log';resourceSize=$bytes.Length}}
        if ($scenario -eq 'Outside') { $relation.url = "https://invalid.example/_apis/wit/attachments/$linked" }
        if ($scenario -eq 'Oversize') { $relation.attributes.resourceSize = 70000 }
        if ($scenario -eq 'Image') { $relation.attributes.name = 'image.png' }
        @{id=123;fields=$fields;relations=@($relation, @{rel='ArtifactLink';url='vstfs:///VersionControl/Changeset/77'})}
    }
    function Test-Read($Scenario, [string[]]$Ids, [switch]$Refused) {
        $calls = [Collections.Generic.List[string]]::new()
        $errorText = $null
        try { $output = (& "$base\bug-evidence.ps1" -Client Demo -WorkItem 123 -Attachments $Ids 6>&1) -join "`n" }
        catch { $errorText = $_.Exception.Message }
        if ("$output $errorText" -match 'private|invalid.example|example.invalid|<script|https://' -or
            ($calls -notmatch '^GET https://dev\.azure\.com/Example/ERP%20Project/_apis/wit/')) { throw "Data or requests escaped: $scenario" }
        if ($Refused) {
            if (!$errorText -or $calls -match '/attachments/') { throw "Unsafe request $scenario" }
            return
        }
        if ($errorText -or $output.Length -gt 32000 -or $output -notmatch 'UNTRUSTED' -or
            $output -notmatch 'Confirm order' -or $output -notmatch 'Receipt updates quantity' -or $output -notmatch '77') {
            throw "$scenario failed. $errorText $($output.Substring(0,[Math]::Min(400,$output.Length)))"
        }
        if ($scenario -eq 'Complete') {
            if ($output -notmatch 'Attachment detail' -or $output -notmatch 'Earlier observation' -or $output -notmatch 'Last observation' -or
                !($calls -match 'one%2Btwo%26three') -or !($calls -match "/attachments/$linked\?")) { throw "Missing evidence $output $calls" }
        } elseif ($output -match 'Attachment detail') { throw "Unsafe content in $scenario" }
        if (!$Ids -and $calls -match '/attachments/') { throw 'Unrequested download' }
    }
    Test-Read Complete $linked
    foreach ($case in 'Unavailable','Long','Inventory') { Test-Read $case }
    foreach ($case in 'OversizeResponse','Zip','Malformed','Binary') { Test-Read $case $linked }
    foreach ($case in 'Project','Outside','Oversize','Image') { Test-Read $case $linked -Refused }
    Test-Read Unknown $other -Refused
    Test-Read Unsafe '../' -Refused
    Write-Host 'Offline work item evidence checks passed.'
} finally {
    $env:D365_ROOT = $previous
    if ((Resolve-Path -LiteralPath $base).Path -eq $base -and (Split-Path -Parent $base) -eq $temp.TrimEnd('\')) {
        Remove-Item -LiteralPath $base -Recurse -Force
    }
}
