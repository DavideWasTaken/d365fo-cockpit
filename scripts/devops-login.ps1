# Windows user -> client -> active Azure CLI profile. Branches share their parent's
# profile only when they use the same collection. Trials never inherit a sign-in.
function Get-DevOpsContext {
    $org = ([string]$cfg.tfvc.collection).TrimEnd('/')
    if ($cfg.trialOf) { throw 'A trial has no Azure DevOps sign-in.' }
    if ($cfg.name -ne $Client -or $org -notmatch '\Ahttps://(dev\.azure\.com/[a-z0-9_-]+|[a-z0-9-]+\.visualstudio\.com)\z') {
        throw 'Invalid client or Azure DevOps organization in client.json.'
    }
    $owner = if ($cfg.branchOf) { [string]$cfg.branchOf } else { $Client }
    if ($owner -notmatch '\A[a-z0-9_-]+\z') { throw 'Invalid sign-in owner in client.json.' }
    if ($cfg.branchOf) {
        $parent = Get-Content -LiteralPath "$root\clients\$owner\client.json" -Raw | ConvertFrom-Json
        if ($parent.name -ne $owner -or $parent.branchOf -or $parent.trialOf -or ([string]$parent.tfvc.collection).TrimEnd('/') -ne $org) {
            throw 'The branch and its parent must use the same Azure DevOps organization.'
        }
    }
    $key = [Text.Encoding]::UTF8.GetBytes([IO.Path]::GetFullPath("$root\clients\$owner").ToLowerInvariant())
    $id = [BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash($key)).Replace('-', '')
    $dir = Join-Path $env:LOCALAPPDATA "D365FO-Cockpit\AzureDevOps\$id"
    [pscustomobject]@{ Organization = $org; Directory = $dir; File = "$dir\account.json" }
}

function Test-DevOpsId($Value) {
    $id = [guid]::Empty
    [guid]::TryParseExact([string]$Value, 'D', [ref]$id) -and $id -ne [guid]::Empty
}

function Read-DevOpsProfile($Context) {
    if (-not (Test-Path -LiteralPath $Context.File)) { return }
    try { $p = Get-Content -LiteralPath $Context.File -Raw | ConvertFrom-Json } catch { throw 'Cannot read the Azure DevOps profile.' }
    if ($p.organization -ne $Context.Organization) { throw 'The saved sign-in belongs to another organization.' }
    if (-not (Test-DevOpsId $p.profile) -or -not (Test-DevOpsId $p.account) -or -not (Test-DevOpsId $p.tenant)) {
        throw 'Invalid Azure DevOps profile. Check the local sign-in settings.'
    }
    $p
}

function Get-DevOpsTenant($Organization) {
    # Query the organization itself. A public project can return anonymous connection data.
    $handler = [Net.Http.HttpClientHandler]::new()
    $handler.AllowAutoRedirect = $false
    $probe = [Net.Http.HttpClient]::new($handler)
    $probe.Timeout = [TimeSpan]::FromSeconds(10)
    try {
        $reply = $probe.GetAsync("$Organization/").GetAwaiter().GetResult()
        if ($reply.Headers.Contains('X-VSS-ResourceTenant')) {
            $id = @($reply.Headers.GetValues('X-VSS-ResourceTenant'))[0]
            if (Test-DevOpsId $id) { return $id }
        }
        throw 'Cannot identify the Microsoft Entra tenant for this Azure DevOps organization.'
    } finally { $probe.Dispose() }
}

# The CLI runs with a private environment. Only an explicit login can open a browser.
function Invoke-ClientAz($Directory, [guid]$TenantId, [switch]$Login, [switch]$Clear) {
    $az = "$root\tools\azure-cli\bin\az.cmd"
    if (-not (Test-Path -LiteralPath $az)) { $az = (Get-Command az.cmd -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source }
    if (-not $az -or $az -match '["%!\r\n]') { throw 'Install Azure CLI for Windows. See docs/setup.md.' }
    $resource = '499b84ac-1321-427f-aa17-267ca6975798'
    $command = if ($Clear) { 'account clear' }
        elseif ($Login) { "login --tenant $TenantId --skip-subscription-discovery --scope $resource/.default --output none" }
        else { "account get-access-token --tenant $TenantId --resource $resource --output json" }
    $info = [Diagnostics.ProcessStartInfo]::new("$env:SystemRoot\System32\cmd.exe", ('/d /s /c ""{0}" {1} --only-show-errors"' -f $az, $command))
    $info.WorkingDirectory = Split-Path -Parent $az
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardInput = $info.RedirectStandardOutput = $info.RedirectStandardError = $true
    $info.EnvironmentVariables['AZURE_CONFIG_DIR'] = $Directory
    $info.EnvironmentVariables['AZURE_CORE_ENCRYPT_TOKEN_CACHE'] = 'true'
    $info.EnvironmentVariables['AZURE_CORE_ENABLE_BROKER_ON_WINDOWS'] = 'false'
    $info.EnvironmentVariables['AZURE_CORE_LOGIN_EXPERIENCE_V2'] = 'off'
    $info.EnvironmentVariables['AZURE_CORE_COLLECT_TELEMETRY'] = 'false'
    $proc = [Diagnostics.Process]::Start($info)
    try {
        $proc.StandardInput.Close()
        $output = $proc.StandardOutput.ReadToEndAsync()
        $errors = $proc.StandardError.ReadToEndAsync()
        $limit = if ($Login) { 300000 } else { 15000 }
        if (-not $proc.WaitForExit($limit)) {
            $proc.Kill()
            throw 'Azure CLI timed out. Check the network and retry.'
        }
        if ($proc.ExitCode -ne 0) {
            $detail = $errors.GetAwaiter().GetResult()
            if ($detail -match 'unrecognized arguments.*--skip-subscription-discovery') { throw 'Update Azure CLI for Windows. See docs/setup.md.' }
            if ($detail -match 'timed out|connection error|network|NameResolutionError|SSLError') { throw 'Azure CLI network failure. Retry when connected.' }
            $code = if ($detail -match '\b(AADSTS\d+)\b') { "$($Matches[1]) " }
            throw [UnauthorizedAccessException]::new("$($code)Microsoft sign-in required. Use sign_in_azure_devops for $Client.")
        }
        if (-not $Login -and -not $Clear) {
            try { $grant = $output.GetAwaiter().GetResult() | ConvertFrom-Json } catch { throw 'Unexpected Azure CLI response.' }
            if ($grant.accessToken -notmatch '\A[a-zA-Z0-9._~+/-]+=*\z' -or $grant.expires_on -notmatch '^\d{10}$') {
                throw 'Expected a Microsoft Entra session. Check the Azure CLI version.'
            }
            return $grant
        }
    } finally { $proc.Dispose() }
}

function New-DevOpsHttp($Bearer) {
    $handler = [Net.Http.HttpClientHandler]::new()
    $handler.AllowAutoRedirect = $false
    $api = [Net.Http.HttpClient]::new($handler)
    $api.DefaultRequestHeaders.Authorization = [Net.Http.Headers.AuthenticationHeaderValue]::new('Bearer', $Bearer)
    $api
}

function Get-DevOpsIdentity($Api, $Organization) {
    $reply = $Api.GetAsync("$Organization/_apis/connectionData?connectOptions=0&lastChangeId=-1&lastChangeId64=-1").GetAwaiter().GetResult()
    try {
        if ([int]$reply.StatusCode -in 302, 401, 203) { throw [UnauthorizedAccessException]::new("Use sign_in_azure_devops for $Client.") }
        if ([int]$reply.StatusCode -ne 200) { throw "Cannot verify the Azure DevOps identity, HTTP $([int]$reply.StatusCode)." }
        try { $data = $reply.Content.ReadAsStringAsync().GetAwaiter().GetResult() | ConvertFrom-Json } catch { throw 'Invalid Azure DevOps identity response.' }
        $id = $data.authenticatedUser.id
        # Public projects can return a successful response with Azure DevOps' anonymous identity.
        if (-not (Test-DevOpsId $id) -or $id -eq 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa' -or
            $data.authenticatedUser.isAnonymous -or $data.authorizedUser.isAnonymous -or $data.authorizedUser.id -ne $id) {
            throw 'Cannot verify the Azure DevOps identity.'
        }
        $id
    } finally { $reply.Dispose() }
}

function Assert-DevOpsRead($Api, $Organization) {
    $branch = if ($cfg.tfvc.branch) { $cfg.tfvc.branch } else { '$/' }
    $scope = [Uri]::EscapeDataString($branch)
    $login = "retry sign_in_azure_devops for $Client with the intended account"
    $reply = $Api.GetAsync("$Organization/_apis/tfvc/items?scopePath=$scope&recursionLevel=None&api-version=7.1").GetAwaiter().GetResult()
    try {
        $status = [int]$reply.StatusCode
        if ($status -in 302, 401, 203) { throw [UnauthorizedAccessException]::new("$status sign-in required, $login") }
        if ($status -eq 403) { throw '403 access denied, check account permissions' }
        if ($status -eq 404) { throw '404 not found, check the organization and branch' }
        if ($status -ne 200) { throw "unverified, HTTP $status" }
        $type = $reply.Content.Headers.ContentType.MediaType
        if ($type -eq 'text/html') { throw [UnauthorizedAccessException]::new("sign-in page returned, $login") }
        if ($type -ne 'application/json') { throw 'unverified, unexpected response' }
        try { $items = $reply.Content.ReadAsStringAsync().GetAwaiter().GetResult() | ConvertFrom-Json } catch { throw 'Invalid TFVC response.' }
        if ($items.value.path -notcontains $branch) { throw 'TFVC folder not found, check branch and permissions' }
    } finally { $reply.Dispose() }
}

function Open-DevOpsProfile($Context, $Profile, $TimeoutSeconds) {
    $directory = Join-Path $Context.Directory $Profile.profile
    $grant = Invoke-ClientAz $directory $Profile.tenant
    if ($Profile.tenant -ne $grant.tenant) { throw 'Microsoft returned a different tenant.' }
    $expires = [DateTimeOffset]::FromUnixTimeSeconds($grant.expires_on)
    if ($expires -le [DateTimeOffset]::UtcNow) { throw [UnauthorizedAccessException]::new("Expired Microsoft session for $Client.") }
    $api = New-DevOpsHttp $grant.accessToken
    try {
        $api | Add-Member -NotePropertyName RenewAt -NotePropertyValue $expires.AddMinutes(-2)
        $api.Timeout = [TimeSpan]::FromSeconds($TimeoutSeconds)
        $id = Get-DevOpsIdentity $api $Context.Organization
        if ($Profile.account -and $Profile.account -ne $id) {
            throw "Wrong Microsoft account for $Client. Check with the user before replacing the saved sign-in."
        }
        $Profile.account = $id
        $api
    } catch { $api.Dispose(); throw }
}

function Connect-DevOpsProfile([int]$TimeoutSeconds) {
    $context = Get-DevOpsContext
    $profile = Read-DevOpsProfile $context
    if (-not $profile) { throw [UnauthorizedAccessException]::new("No saved login. Use sign_in_azure_devops for $Client once.") }
    if ($devOpsAccount -and $profile.account -ne $devOpsAccount) { throw 'The account changed during this operation. Check status and start again.' }
    $script:http = Open-DevOpsProfile $context $profile $TimeoutSeconds
    $script:devOpsAccount = $profile.account
}

function Set-DevOpsLogin([switch]$SwitchAccount) {
    Add-Type -AssemblyName System.Net.Http
    $context = Get-DevOpsContext
    $previousProfile = Read-DevOpsProfile $context
    if ($previousProfile -and -not $SwitchAccount) {
        try {
            $api = Open-DevOpsProfile $context $previousProfile 15
            try { Assert-DevOpsRead $api $context.Organization } finally { $api.Dispose() }
            return
        } catch [UnauthorizedAccessException] { } # interactive renewal is allowed here
    }
    $tenantId = Get-DevOpsTenant $context.Organization
    if ($previousProfile -and $previousProfile.tenant -ne $tenantId -and -not $SwitchAccount) {
        throw 'The organization tenant changed. Confirm before using switchAccount.'
    }
    $expected = if (-not $SwitchAccount) { $previousProfile.account }
    $candidate = [ordered]@{ organization = $context.Organization; tenant = $tenantId; account = $expected; profile = [guid]::NewGuid().ToString() }
    $newDir = Join-Path $context.Directory $candidate.profile
    [void][IO.Directory]::CreateDirectory($newDir)
    $discard = $candidate
    try {
        Write-Host "$Client - complete the Microsoft sign-in in your browser."
        Invoke-ClientAz $newDir $tenantId -Login
        $api = Open-DevOpsProfile $context $candidate 15
        try { Assert-DevOpsRead $api $context.Organization } finally { $api.Dispose() }
        $tmp = "$newDir\verified.json"
        [IO.File]::WriteAllText($tmp, ($candidate | ConvertTo-Json))
        if ($previousProfile) { [IO.File]::Replace($tmp, $context.File, [NullString]::Value) }
        else { [IO.File]::Move($tmp, $context.File) }
        $discard = $previousProfile
    } finally {
        if ($discard) {
            try { Invoke-ClientAz (Join-Path $context.Directory $discard.profile) $discard.tenant -Clear }
            catch { Write-Warning 'Could not clear the inactive Azure CLI profile.' }
        }
    }
}
