# Runs a client's Dynamics web site on this PC, in IIS Express. Only this PC can reach it. Close it with -Stop.
# After a build, run it again: the site loads the code when it starts.
#   .\start-dynamics.ps1 -Client Contoso
# Several clients can be open together: every site is "localhost" for the browser, so each has a sign-in cookie of its own name.
param([Parameter(Mandatory)][string]$Client, [switch]$Stop, [string]$CertificateFor)
$ErrorActionPreference = 'Stop'
$certName = 'CN=D365FO Cockpit local'
if ($CertificateFor) {
    # Runs as administrator, once per PC: the site only looks in the certificate store of the computer.
    $c = New-SelfSignedCertificate -Subject $certName -CertStoreLocation Cert:\LocalMachine\My -KeySpec KeyExchange -KeyLength 2048 `
        -Provider 'Microsoft Enhanced RSA and AES Cryptographic Provider' -KeyExportPolicy NonExportable -NotAfter (Get-Date).AddYears(5)
    $key = $c.PrivateKey.CspKeyContainerInfo.UniqueKeyContainerName
    icacls "$env:ProgramData\Microsoft\Crypto\RSA\MachineKeys\$key" /grant "${CertificateFor}:R" | Out-Null
    exit $LASTEXITCODE
}
. "$PSScriptRoot\local-database.ps1"
$root = if ($env:D365_ROOT) { $env:D365_ROOT } else { 'C:\D365' }
$clientDir = "$root\clients\$Client"
$run = "$clientDir\run"
$cfg = Get-Content "$clientDir\client.json" -Raw | ConvertFrom-Json
$source = "$root\versions\$($cfg.version)\webroot"
$web = "$run\web"
$hostConfig = "$run\iisexpress.config"
$port = 44300 + ($cfg.mcpPort - 3000)
$url = "https://localhost:$port/"
$iis = "$env:ProgramFiles\IIS Express"

$sites = @(Get-CimInstance Win32_Process -Filter "Name = 'iisexpress.exe'" | Where-Object { $_.CommandLine -like "*$root\clients\*\run\iisexpress.config*" })
# A trial copy has the address of its client, so starting one closes the other.
$old = @($sites | Where-Object { $_.CommandLine -like "*$hostConfig*" -or (-not $Stop -and $_.CommandLine -match '\\clients\\([^\\]+)\\run\\' -and
    (Get-Content "$root\clients\$($Matches[1])\client.json" -Raw | ConvertFrom-Json).mcpPort -eq $cfg.mcpPort) })
if ($old) { Stop-Process -Id $old.ProcessId -Force; Wait-Process -Id $old.ProcessId -ErrorAction SilentlyContinue }
if ($Stop) { Write-Host "$Client : stopped"; exit 0 }
if (-not (Test-Path "$run\database-ready")) { throw "Run prepare-client.ps1 -Client $Client first." }
if (-not (Test-Path "$root\versions\$($cfg.version)\webroot-complete")) { throw "Version $($cfg.version) has no web site. Run add-version.ps1 again." }
if (-not (Test-Path "$iis\iisexpress.exe")) { throw 'IIS Express is not installed.' }
# One Entra application for every client, in your own company. It holds no secret: only identifiers and your user name.
if (-not (Test-Path "$root\sign-in.json")) { throw "$root\sign-in.json is missing: { ""tenant"": ""<id>"", ""application"": ""<id>"", ""user"": ""you@company.com"" }" }
& "$PSScriptRoot\install-counters.ps1" -Version $cfg.version
$signIn = Get-Content "$root\sign-in.json" -Raw | ConvertFrom-Json

# Hard links to the shared site, with private configuration files. The package's old Visual C++ libraries stay out:
# they crash the database driver, and Windows has newer ones.
Add-Type -Namespace Cockpit -Name Link -MemberDefinition '[DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] public static extern bool CreateHardLink(string link, string existing, IntPtr sa);'
function Add-ToSite([string]$From, [string]$To, [switch]$Copy) {
    foreach ($file in [IO.Directory]::EnumerateFiles($From, '*', 'AllDirectories')) {
        if ([IO.Path]::GetFileName($file) -match '^(msvcp|vcruntime|concrt|vccorlib|vcamp|vcomp|mfc)\w*140') { continue }
        $target = $To + $file.Substring($From.Length)
        $private = $Copy -or $file -like '*.config'
        if (-not $private -and [IO.File]::Exists($target)) { continue }
        [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target)) | Out-Null
        if ($private) { [IO.File]::Copy($file, $target, $true) }
        elseif (-not [Cockpit.Link]::CreateHardLink("\\?\$target", "\\?\$file", [IntPtr]::Zero)) { throw "Could not link $target" }
    }
}
Add-ToSite $source $web
# Images and page parts live next to the X++ source of each model. The client's own are copied, because they change.
foreach ($folder in Get-Item "$root\versions\$($cfg.version)\PackagesLocalDirectory\*\*\AxResource\ResourceContent") { Add-ToSite $folder.FullName "$web\Resources" }
foreach ($p in $cfg.packages) {
    foreach ($folder in Get-Item "$clientDir\src\Metadata\$p\*\AxResource\ResourceContent" -ErrorAction SilentlyContinue) { Add-ToSite $folder.FullName "$web\Resources" -Copy }
}

# A certificate of this PC only: it signs the session cookie and encrypts settings. Nothing else trusts it.
$find = { Get-ChildItem Cert:\LocalMachine\My | Where-Object { $_.Subject -eq $certName -and $_.NotAfter -gt (Get-Date).AddDays(30) } | Select-Object -First 1 }
$cert = & $find
if (-not $cert) {
    Write-Host 'Creating a local certificate. Windows asks for administrator rights, once per PC.'
    $me = [Security.Principal.WindowsIdentity]::GetCurrent().Name
    Start-Process powershell -Verb RunAs -Wait -WindowStyle Hidden -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" -Client $Client -CertificateFor `"$me`""
    $cert = & $find
    if (-not $cert) { throw 'The local certificate was not created.' }
}

$tenant = $signIn.tenant
$realm = "spn:$($signIn.application)"
$issuer = 'https://sts.windows.net/'
foreach ($file in 'web.config', 'wif.config', 'wif.services.config', 'data\web.config') {
    $text = [IO.File]::ReadAllText("$web\$file")
    $text = $text.Replace('TENANT_AUDIENCE_URN_PLACEHOLDER', $realm).Replace('HOSTNAME_URL_PLACEHOLDER', $url)
    $text = $text.Replace('https://login.microsoftonline.com/COMMON/wsfed', "https://login.microsoftonline.com/$tenant/wsfed")
    $text = $text -replace ' domain="COOKIE_HANDLER_DOMAIN_PLACEHOLDER"', " name=`"FedAuth_$Client`""
    $text = $text -creplace '[A-Z_]*THUMBPRINT(_PLACEHOLDER)?(?=[''"])', $cert.Thumbprint
    # Without this, the browser would force https on every other site of "localhost".
    $text = $text -replace '<add name="Strict-Transport-Security"[^>]*/>', ''
    [IO.File]::WriteAllText("$web\$file", $text)
}

$db = Open-ClientDatabase $Client -Site
Set-AosSettings "$web\web.config" "$run\packages" $db
$xml = New-Object Xml.XmlDocument
$xml.Load("$web\web.config")
$own = [ordered]@{
    'Infrastructure.WebRoot' = $web; 'Aos.AppRoot' = $web
    'Infrastructure.HostUrl' = $url; 'Infrastructure.SoapServicesUrl' = $url
    'Infrastructure.HostName' = 'localhost'; 'Infrastructure.FullyQualifiedDomainName' = 'localhost'
    'Infrastructure.StartStorageEmulator' = 'false'
    'Aos.PackageMountDrive' = 'DeploymentBinding'
    'Aad.Realm' = $realm; 'Aad.AADTenantId' = $tenant; 'Aad.TenantDomainGUID' = $tenant; 'Aad.AADIssuerNameFormat' = "$issuer{0}/"
    'Provisioning.AdminPrincipalName' = $signIn.user; 'Provisioning.AdminIdentityProvider' = $issuer
}
foreach ($node in $xml.SelectNodes('/configuration/appSettings/add')) {
    if ($node.key -match 'Thumbprint' -and $node.key -notmatch 'Flighting') { $node.SetAttribute('value', $cert.Thumbprint) }
}
foreach ($key in $own.Keys) {
    $node = $xml.SelectSingleNode("/configuration/appSettings/add[@key='$key']")
    if (-not $node) { $node = $xml.SelectSingleNode('/configuration/appSettings').AppendChild($xml.CreateElement('add')); $node.SetAttribute('key', $key) }
    $node.SetAttribute('value', $own[$key])
}
# Sites share files through hard links: preparing one would make ASP.NET restart the others, which then stop.
$xml.SelectSingleNode("/configuration/location[@path='.']/system.web/httpRuntime").SetAttribute('fcnMode', 'Disabled')
$xml.Save("$web\web.config")

# Your user becomes the administrator of this client's database, with the identifier Microsoft's own library computes.
$sidLibrary = [Reflection.Assembly]::LoadFrom("$run\packages\bin\Microsoft.Dynamics.Ax.Security.SidGenerator.dll")
$sid = $sidLibrary.GetType('Microsoft.Dynamics.Ax.Security.SidGenerator').GetMethod('GenerateSIDByDefaultAlgo').Invoke($null, @($signIn.user, $issuer))
$sql = New-Object Data.SqlClient.SqlConnection "Data Source=localhost;Initial Catalog=$($db.Name);Integrated Security=True"
$sql.Open()
$command = $sql.CreateCommand()
$command.CommandText = "UPDATE USERINFO SET NETWORKALIAS = @user, NETWORKDOMAIN = @issuer, IDENTITYPROVIDER = @issuer, SID = @sid, ENABLE = 1 WHERE ID = 'Admin'"
foreach ($value in @{ user = $signIn.user; issuer = $issuer; sid = $sid }.GetEnumerator()) { [void]$command.Parameters.AddWithValue($value.Key, $value.Value) }
$changed = $command.ExecuteNonQuery()
$sql.Dispose()
if ($changed -ne 1) { throw "The Admin user is missing from database $($db.Name)." }

$xml = New-Object Xml.XmlDocument
$xml.Load("$iis\config\templates\PersonalWebServer\applicationhost.config")
$sites = $xml.SelectSingleNode('//sites')
$sites.InnerXml = "<site name=`"$Client`" id=`"1`"><application path=`"/`" applicationPool=`"Clr4IntegratedAppPool`"><virtualDirectory path=`"/`" physicalPath=`"$web`" /></application>" +
    "<bindings><binding protocol=`"https`" bindingInformation=`"*:${port}:localhost`" /></bindings></site><siteDefaults><logFile logFormat=`"W3C`" directory=`"$run\logs\web`" /><traceFailedRequestsLogging directory=`"$run\logs\web-trace`" enabled=`"false`" /></siteDefaults><applicationDefaults applicationPool=`"Clr4IntegratedAppPool`" />"
# IIS Express listens on every network address, so requests from any other address are refused here.
$xml.SelectSingleNode('//system.webServer/security/ipSecurity').SetAttribute('allowUnlisted', 'false')
$xml.SelectSingleNode('//system.webServer/security/ipSecurity').InnerXml = '<add ipAddress="127.0.0.1" allowed="true" /><add ipAddress="::1" allowed="true" />'
$xml.Save($hostConfig)

$env:Path = "$run\packages\bin;$web\bin;$env:Path"
New-Item -ItemType Directory -Force "$run\logs" | Out-Null
$p = Start-Process "$iis\iisexpress.exe" -PassThru -WindowStyle Hidden -WorkingDirectory "$run\packages\bin" -ArgumentList "/config:`"$hostConfig`"", "/site:$Client", '/systray:false', '/trace:error' `
    -RedirectStandardOutput "$run\logs\web.log" -RedirectStandardError "$run\logs\web.err"
Write-Host "$Client : site starting at $url (process $($p.Id))"
