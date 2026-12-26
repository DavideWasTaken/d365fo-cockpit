# Checks one client's TFVC read access. Run in its own script scope so each organization
# gets a separate HTTP client. Connect-Api only uses silent authentication.
param([Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9_-]+$')][string]$Client)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\azure-devops.ps1"
$collection = [string]$cfg.tfvc.collection
# Only contact supported organizations and local test collections from new-client.ps1.
if ($cfg.name -ne $Client -or $collection -notmatch '^(https://(dev\.azure\.com/[a-z0-9_-]+|[a-z0-9-]+\.visualstudio\.com)|http://localhost(:\d+)?(/[\w.-]+){1,2})/?$') {
    return 'invalid client or organization, check client.json'
}
$login = "retry sign_in_azure_devops for $Client with the intended account"
$http = $null
try {
    Connect-Api -TimeoutSeconds 8
    Assert-DevOpsRead $http $collection.TrimEnd('/')
    return 'ok'
} catch {
    # Only propagate our own messages. SDK exceptions can contain account details.
    if ($_.Exception.GetType() -eq [System.Management.Automation.RuntimeException] -or
        ($_.Exception.GetType() -eq [UnauthorizedAccessException] -and $_.Exception.Message -match 'sign_in_azure_devops')) {
        return $_.Exception.Message
    }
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
    if ($http) { $http.Dispose() }
}
