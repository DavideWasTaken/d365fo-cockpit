# Checks one client's TFVC read access. Run in its own script scope so each organization
# gets a separate Team Explorer HTTP client. Connect-Api uses DoNotPrompt.
param([Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9_-]+$')][string]$Client)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\azure-devops.ps1"
$collection = [string]$cfg.tfvc.collection
# Only contact supported organizations and local test collections from new-client.ps1.
if ($cfg.name -ne $Client -or $collection -notmatch '^(https://(dev\.azure\.com/[a-z0-9_-]+|[a-z0-9-]+\.visualstudio\.com)|http://localhost(:\d+)?(/[\w.-]+){1,2})/?$') {
    return 'invalid client or organization, check client.json'
}
$branch = if ($cfg.tfvc.branch) { $cfg.tfvc.branch } else { '$/' }
$scope = [Uri]::EscapeDataString($branch)
$url = "$($collection.TrimEnd('/'))/_apis/tfvc/items?scopePath=$scope&recursionLevel=None&api-version=7.1"
$login = "retry sign_in_azure_devops for $Client with the intended account"
$http = $null
$answer = $null
try {
    try { Connect-Api } catch { return 'cannot start Team Explorer, check TF.exe and the client settings' }
    $http.Timeout = [TimeSpan]::FromSeconds(8)
    $answer = $http.GetAsync($url).GetAwaiter().GetResult()
    $status = [int]$answer.StatusCode
    if ($status -eq 401) { return "401 sign-in required, $login" }
    if ($status -eq 403) { return '403 access denied, check account permissions' }
    if ($status -eq 404) { return '404 not found, check the organization and branch' }
    if ($status -ne 200) { return "unverified, HTTP $status" }
    if ($answer.Content.Headers.ContentType.MediaType -eq 'text/html') { return "sign-in page returned, $login" }
    if ($answer.Content.Headers.ContentType.MediaType -ne 'application/json') { return 'unverified, unexpected response' }
    $items = $answer.Content.ReadAsStringAsync().GetAwaiter().GetResult() | ConvertFrom-Json
    if ($items.value.path -contains $branch) { return 'ok' }
    return 'TFVC folder not found, check branch and permissions'
} catch {
    $why = $_.Exception.GetBaseException()
    if ($why.GetType().Name -match 'Unauthorized') {
        # Show the service code without copying account details from the exception.
        $code = if ($why.Message -match '\b(VS30063|TF30063|TF400813|AADSTS\d+)\b') { "$($Matches[1]) " }
        return "$($code)access not confirmed, $login or check permissions"
    }
    if ($why.GetType().Name -match 'Forbidden|AccessDenied') { return 'access denied, check account permissions' }
    if ($why.GetType().Name -match 'Canceled|Timeout|WebException|HttpRequestException|SocketException') {
        return 'unverified, network or timeout, retry when connected'
    }
    return 'unverified, Azure DevOps check failed'
} finally {
    if ($answer) { $answer.Dispose() }
    if ($http) { $http.Dispose() }
}
