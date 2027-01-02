# Windows PowerShell 5.1. Only fixtures and in-memory HTTP responses, no login or network.
$ErrorActionPreference = 'Stop'
$root = Join-Path ([IO.Path]::GetTempPath()) "cockpit-access-$([guid]::NewGuid())"
$previous = $env:D365_ROOT
$scripts = "$PSScriptRoot\..\scripts"
New-Item -ItemType Directory -Path "$root\scripts" | Out-Null
try {
    $env:D365_ROOT = $root
    foreach ($name in 'check-setup', 'dotnet-sdk', 'check-devops', 'devops-login', 'build-state') {
        $path = "$scripts\$name.ps1"
        if (Test-Path -LiteralPath $path) { Copy-Item -LiteralPath $path -Destination "$root\scripts" }
    }
    Copy-Item -LiteralPath "$scripts\SourceDigest.cs" -Destination "$root\scripts"
    . "$root\scripts\build-state.ps1"
    # The real script also reuses its HTTP client for the lifetime of a single operation.
    @'
Add-Type -AssemblyName System.Net.Http
. "$PSScriptRoot\devops-login.ps1"
$cfg = Get-Content -LiteralPath "$env:D365_ROOT\clients\$Client\client.json" -Raw | ConvertFrom-Json
function Connect-Api([int]$TimeoutSeconds) {
    if ($http) { throw 'Unexpected shared client' }
    $script:http = [pscustomobject]@{ Timeout = [TimeSpan]::FromSeconds($TimeoutSeconds); Owner = $Client }
    $http | Add-Member ScriptMethod Dispose { Add-Content -LiteralPath "$env:D365_ROOT\closed" -Value $this.Owner }
    $http | Add-Member ScriptMethod GetAsync {
        param($url)
        Add-Content -LiteralPath "$env:D365_ROOT\requests" -Value "$($this.Owner) $url"
        if ($this.Timeout.TotalSeconds -notin (1..15)) { throw 'Missing timeout' }
        $reply = [Net.Http.HttpResponseMessage]::new()
        $body = '{"count":1,"value":[{"path":"$/Project One/DEV","isFolder":true}]}'
        $type = 'application/json'
        switch ($this.Owner) {
            'SignIn' { $reply.StatusCode = 401 }
            'Denied' { $reply.StatusCode = 403 }
            'Missing' { $reply.StatusCode = 404 }
            'Outage' { $reply.StatusCode = 503 }
            'Portal' { $type = 'text/html'; $body = '<html>Sign in</html>' }
            'Offline' { throw [Net.Http.HttpRequestException]::new('private failure details') }
            'Refused' { throw [UnauthorizedAccessException]::new('VS30063: private failure details') }
            'Empty' { $body = '{"count":0,"value":[]}' }
            'Root' { $body = '{"count":1,"value":[{"path":"$/","isFolder":true}]}' }
        }
        $reply.Content = [Net.Http.StringContent]::new($body, [Text.Encoding]::UTF8, $type)
        [Threading.Tasks.Task]::FromResult($reply)
    }
}
'@ | Set-Content -LiteralPath "$root\scripts\azure-devops.ps1"
    foreach ($client in 'Good', 'SignIn', 'Denied', 'Missing', 'Outage', 'Portal', 'Offline', 'Empty', 'Root', 'Demo', 'Invalid', 'Refused') {
        $dir = "$root\clients\$client"
        New-Item -ItemType Directory -Path $dir | Out-Null
        $c = @{ name = $client; version = '10.0.99' }
        if ($client -ne 'Demo') {
            $c.tfvc = @{ collection = "https://dev.azure.com/$client"; branch = '$/Project One/DEV' }
            if ($client -eq 'Root') { $c.tfvc.Remove('branch') }
            if ($client -eq 'Invalid') { $c.tfvc.collection = 'https://dev.azure.com.example.invalid/Invalid' }
        }
        if ($client -in 'Demo','Good') {
            $c.packages = @('Shop')
            New-Item -ItemType Directory -Path "$dir\src\Metadata\Shop\Descriptor", "$dir\build\projects\Shop", "$dir\out\Shop\bin", "$dir\run" | Out-Null
            [IO.File]::WriteAllText("$dir\src\Metadata\Shop\Rule.xml", 'one')
            [IO.File]::WriteAllText("$dir\out\Shop\bin\Dynamics.AX.Shop.dll", 'fixture')
            [IO.File]::WriteAllText("$dir\build\projects\Shop\good-build.txt", 'stamp')
            $receipt = @{id='built';version=$c.version;packages=@('Shop');inputs=Get-SourceInputs "$dir\src\Metadata";fingerprints=@{Shop='stamp'}}
            Save-BuildRecord "$dir\build\validation.json" $receipt
            foreach ($flag in 'runtime-build','database-ready','synchronized') { [IO.File]::WriteAllText("$dir\run\$flag", 'built') }
            if ($client -eq 'Demo') { [IO.File]::WriteAllText("$dir\run\synchronized", 'older') }
        }
        $c | ConvertTo-Json | Set-Content -LiteralPath "$dir\client.json"
    }
    $report = & powershell.exe -NoProfile -NonInteractive -File "$root\scripts\check-setup.ps1"
    function Assert-Access([string]$Name, [string]$Expected) {
        $section = (($report -join [Environment]::NewLine) -split '(?m)^Client ' | Where-Object { $_ -like "$Name, version*" }) -join ''
        if ($section -notmatch $Expected) { throw "$Name expected $Expected in $section" }
    }
    Assert-Access Good 'ok\s+Azure DevOps'
    Assert-Access Good 'ok\s+build'
    Assert-Access Good 'ok\s+database sync stamp'
    Assert-Access Demo 'ok\s+build'
    Assert-Access Demo 'MISSING\s+database sync stamp'
    Assert-Access Root 'ok\s+Azure DevOps'
    Assert-Access SignIn 'sign_in_azure_devops.*SignIn'
    Assert-Access Denied '403.*permission'
    Assert-Access Missing '404.*branch'
    Assert-Access Outage '503'
    Assert-Access Offline 'network'
    Assert-Access Empty 'not found'
    Assert-Access Portal 'sign.in'
    Assert-Access Invalid 'CHECK\s+Azure DevOps TFVC read.*invalid client'
    Assert-Access Refused 'VS30063.*sign_in_azure_devops.*Refused'
    if ("$report" -match 'private failure details|Everything is ready' -or "$report" -notmatch '9 Azure DevOps') {
        throw 'Unexpected access summary or raw error.'
    }
    $requests = @(Get-Content -LiteralPath "$root\requests")
    if ($requests.Count -ne 10 -or @(Get-Content -LiteralPath "$root\closed").Count -ne 10) { throw 'Wrong request or disposal count.' }
    foreach ($request in $requests) {
        $owner, $url = $request.Split(' ', 2)
        if (-not $url.StartsWith("https://dev.azure.com/$owner/_apis/tfvc/items?")) { throw 'Request for a different organization.' }
    }
    if ($requests -notcontains 'Good https://dev.azure.com/Good/_apis/tfvc/items?scopePath=%24%2FProject%20One%2FDEV&recursionLevel=None&api-version=7.1') { throw 'Wrong branch lookup.' }
    if (-not ($requests -match '^Root .*scopePath=%24%2F&')) { throw 'Wrong organization lookup.' }
    if ($requests -match '^(Demo|Invalid) ') { throw 'Unexpected request.' }
    $rule = "$root\clients\Good\src\Metadata\Shop\Rule.xml"
    $time = [IO.File]::GetLastWriteTimeUtc($rule)
    [IO.File]::WriteAllText($rule, 'two')
    [IO.File]::SetLastWriteTimeUtc($rule, $time)
    $offline = & powershell.exe -NoProfile -NonInteractive -File "$root\scripts\check-setup.ps1" -LocalOnly
    $report = $offline
    Assert-Access Good 'MISSING\s+build'
    Assert-Access Good 'MISSING\s+database sync stamp'
    if ("$offline" -match 'Azure DevOps TFVC read' -or @(Get-Content -LiteralPath "$root\requests").Count -ne 10) {
        throw 'Local-only mode must skip Azure DevOps.'
    }
    Write-Host 'Azure DevOps access checks passed.'
} finally {
    $env:D365_ROOT = $previous
    if ((Resolve-Path -LiteralPath $root).Path -eq $root) { Remove-Item -LiteralPath $root -Recurse -Force }
}
