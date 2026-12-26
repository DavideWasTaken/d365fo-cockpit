# Windows PowerShell 5.1. No Microsoft account, credential store or network access.
$ErrorActionPreference = 'Stop'
$base = Join-Path ([IO.Path]::GetTempPath()) "cockpit-login-$([guid]::NewGuid())"
$previous = $env:D365_ROOT
$previousLocal = $env:LOCALAPPDATA
function Assert-Login($Condition, $Message) { if (-not $Condition) { throw $Message } }
function Expect-Blocked([scriptblock]$Action, $Reason) {
    try { & $Action } catch {
        if ($_.Exception.Message -match $Reason) { return }
        throw
    }
    throw "Expected a refusal for $Reason"
}
function Add-Fixture($Name, $Org, $Parent) {
    $dir = "$base\clients\$Name"
    [void][IO.Directory]::CreateDirectory($dir)
    $config = @{ name = $Name; branchOf = $Parent; tfvc = @{ collection = "https://dev.azure.com/$Org"; branch = '$/Project/DEV' } }
    $config | ConvertTo-Json | Set-Content -LiteralPath "$dir\client.json"
}
function Select-Fixture($Name) {
    $script:Client = $Name
    $script:clientDir = "$base\clients\$Client"
    $script:cfg = Get-Content -LiteralPath "$clientDir\client.json" -Raw | ConvertFrom-Json
    $script:http = $null
    $script:devOpsAccount = $null
}
try {
    $env:D365_ROOT = $base
    $env:LOCALAPPDATA = "$base\user"
    Add-Fixture North Shared
    Add-Fixture South Shared
    Add-Fixture North-UAT Shared North
    Add-Fixture Wrong Other North
    $Client = 'North'
    . "$PSScriptRoot\..\scripts\azure-devops.ps1"
    Add-Type -AssemblyName System.Net.Http
    $tenant = [guid]::NewGuid().ToString()
    $north = [guid]::NewGuid().ToString()
    $south = [guid]::NewGuid().ToString()
    $returned = $north
    $authorized = $null
    $branchAllowed = $true
    $prompts = $renewals = 0
    $unavailable = $false
    # Exercise the actual CLI wrapper with a fake executable. No user or global profile.
    $bin = "$root\tools\azure-cli\bin"
    [void][IO.Directory]::CreateDirectory($bin)
    @'
@echo off
if not "%AZURE_CONFIG_DIR%"=="%D365_ROOT%\isolated" exit /b 1
if not "%AZURE_CORE_ENABLE_BROKER_ON_WINDOWS%"=="false" exit /b 2
if not "%AZURE_CORE_ENCRYPT_TOKEN_CACHE%"=="true" exit /b 6
if "%1 %2"=="login --tenant" (
    if not "%4"=="--skip-subscription-discovery" exit /b 7
    exit /b 0
)
if not "%1 %2"=="account get-access-token" exit /b 3
if not "%3"=="--tenant" exit /b 4
if not "%5 %6"=="--resource 499b84ac-1321-427f-aa17-267ca6975798" exit /b 5
echo {"accessToken":"fixture-only","tenant":"%4","expires_on":4102444800}
'@ | Set-Content -LiteralPath "$bin\az.cmd" -Encoding ASCII
    Invoke-ClientAz "$root\isolated" $tenant -Login
    $response = Invoke-ClientAz "$root\isolated" $tenant
    Assert-Login ($response.accessToken -eq 'fixture-only' -and $response.tenant -eq $tenant) 'Invalid CLI request or response'
    Expect-Blocked { Invoke-ClientAz "$root\other" $tenant } 'sign.in'
    function Get-DevOpsTenant { $tenant }
    function Invoke-ClientAz($Directory, $TenantId, [switch]$Login, [switch]$Clear) {
        if ($Clear) { return }
        if ($Login) { $script:prompts++; return }
        $script:renewals++
        $script:lastDirectory = $Directory
        if ($unavailable) { throw [UnauthorizedAccessException]::new('Sign-in required') }
        [pscustomobject]@{ accessToken = 'fixture-only'; tenant = $tenant; expires_on = 4102444800 }
    }
    function New-DevOpsHttp {
        $fake = [pscustomobject]@{ Timeout = $null }
        $fake | Add-Member ScriptMethod Dispose {}
        $fake | Add-Member ScriptMethod GetAsync {
            param($url)
            $reply = [Net.Http.HttpResponseMessage]::new()
            if ($url -match '/_apis/connectionData\?') {
                $body = @{ authenticatedUser = @{ id = $returned }; authorizedUser = @{ id = $(if ($authorized) { $authorized } else { $returned }) } }
            } elseif ($url -match 'scopePath=%24%2FProject%2FDEV&') {
                $body = @{ value = @(@{ path = '$/Project/DEV' }) }
                if (-not $branchAllowed) { $reply.StatusCode = 403 }
            } else { throw 'Unexpected request' }
            $reply.Content = [Net.Http.StringContent]::new(($body | ConvertTo-Json -Depth 5), [Text.Encoding]::UTF8, 'application/json')
            [Threading.Tasks.Task]::FromResult($reply)
        }
        $fake
    }
    Expect-Blocked { Connect-Api } 'sign_in_azure_devops'
    Assert-Login ($prompts -eq 0 -and $renewals -eq 0) 'Unbound client tried another sign-in'
    Set-DevOpsLogin
    $northDir = $lastDirectory
    Push-Location "$PSScriptRoot\.."
    try {
        $null = & powershell.exe -NoProfile -NonInteractive -Command {
            $ErrorActionPreference = 'Stop'
            $Client = 'North'
            . .\scripts\azure-devops.ps1
            $saved = Read-DevOpsProfile (Get-DevOpsContext)
            if (-not (Test-DevOpsId $saved.account)) { exit 1 }
        }
    } finally { Pop-Location }
    Assert-Login ($LASTEXITCODE -eq 0) 'A separate PowerShell process could not read the profile'
    $returned = $south
    Select-Fixture South
    Set-DevOpsLogin
    Assert-Login ($northDir -and $lastDirectory -ne $northDir) 'Shared a cache across clients'
    $returned = $north
    Select-Fixture North-UAT
    Connect-Api
    Assert-Login ($devOpsAccount -eq $north -and $lastDirectory -eq $northDir) 'Branch missed parent profile'
    Select-Fixture North
    Connect-Api
    Assert-Login ($renewals -eq 4 -and $prompts -eq 2) 'Expected silent acquisition for each new operation'
    Connect-Api
    Assert-Login ($renewals -eq 4) 'Repeated acquisition inside one operation'
    $http.RenewAt = [DateTimeOffset]::UtcNow.AddMinutes(-1)
    Connect-Api
    Assert-Login ($renewals -eq 5 -and $prompts -eq 2) 'Long operation did not renew silently'
    Select-Fixture Wrong
    Expect-Blocked { Connect-Api } 'organization'
    Select-Fixture North
    $cfg | Add-Member trialOf 'North'
    Expect-Blocked { Connect-Api } 'trial'
    Select-Fixture North
    $unavailable = $true
    Expect-Blocked { Connect-Api } 'sign.in'
    $unavailable = $false
    $authorized = $south
    Expect-Blocked { Connect-Api } 'identity'
    $authorized = $null
    $returned = [guid]::Empty.ToString()
    Expect-Blocked { Connect-Api } 'identity'
    $returned = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'
    Expect-Blocked { Connect-Api } 'identity'
    $original = $tenant
    $tenant = [guid]::NewGuid().ToString()
    Expect-Blocked { Connect-Api } 'tenant'
    $tenant = $original
    $returned = $south
    Expect-Blocked { Connect-Api } 'account'
    Assert-Login (-not $http -and $prompts -eq 2) 'A rejected session escaped or opened UI'
    Expect-Blocked { Set-DevOpsLogin } 'account'
    Assert-Login ($prompts -eq 2) 'Implicit account switch'
    $returned = $north
    Set-DevOpsLogin
    Assert-Login ($prompts -eq 2) 'A valid login opened UI'
    $returned = $south
    $branchAllowed = $false
    Expect-Blocked { Set-DevOpsLogin -SwitchAccount } '403|permission'
    $branchAllowed = $true
    Select-Fixture North
    $returned = $north
    Connect-Api
    Assert-Login ($lastDirectory -eq $northDir) 'Failed replacement lost the old profile'
    Select-Fixture North
    $returned = $south
    Set-DevOpsLogin -SwitchAccount
    Select-Fixture North-UAT
    Connect-Api
    Assert-Login ($devOpsAccount -eq $south -and $lastDirectory -ne $northDir) 'Switch did not reach the branch'
    $saved = @(Get-ChildItem -LiteralPath $base -File -Recurse -Filter '*.json' | ForEach-Object { Get-Content -LiteralPath $_.FullName -Raw })
    Assert-Login ("$saved" -notmatch 'fixture-only') 'A credential was written to disk'
    Write-Host 'Azure DevOps login isolation and renewal checks passed.'
} finally {
    $env:D365_ROOT = $previous
    $env:LOCALAPPDATA = $previousLocal
    if ((Resolve-Path -LiteralPath $base).Path -eq $base) { Remove-Item -LiteralPath $base -Recurse -Force }
}
