# Installs what local databases need: SQL Server 2022 Developer (free, not for production) and Microsoft's ODBC driver 17.
#   .\install-sql.ps1 -AcceptLicenses
# Windows asks for administrator rights. SQL Server listens on this PC only (127.0.0.1), uses at most 4 GB of memory
# and starts on demand. If SQL Server is already installed as the default instance, only its network settings are changed.
# It also sets one machine value that makes the Dynamics test runner use each client's own database settings.
param([switch]$AcceptLicenses, [string]$Administrator)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$root = if ($env:D365_ROOT) { $env:D365_ROOT } else { 'C:\D365' }
$work = "$root\tools\sql-setup"
$result = "$work\result.txt"
if (-not $AcceptLicenses) { throw 'Read the Microsoft licenses of SQL Server 2022 Developer and ODBC Driver 17, then pass -AcceptLicenses.' }

if (-not $Administrator) {
    New-Item -ItemType Directory -Force $work | Out-Null
    Remove-Item $result -ErrorAction SilentlyContinue
    $me = [Security.Principal.WindowsIdentity]::GetCurrent().Name
    Start-Process powershell -Verb RunAs -Wait -WindowStyle Hidden -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" -AcceptLicenses -Administrator `"$me`""
    $text = if (Test-Path $result) { (Get-Content $result -Raw).Trim() } else { 'no result' }
    if ($text -ne 'OK') { throw "SQL Server setup failed: $text. Details in $work\install.log" }
    Remove-Item "$work\media", "$work\setup", "$work\*.msi" -Recurse -ErrorAction SilentlyContinue
    Write-Host 'SQL Server ready, reachable from this PC only.'
    return
}

function Test-Signed([string]$File) {
    $s = Get-AuthenticodeSignature $File
    if ($s.Status -ne 'Valid' -or $s.SignerCertificate.Subject -notmatch 'O=Microsoft Corporation') { throw "Not signed by Microsoft: $File" }
}
function Get-File([string]$Url, [string]$File) {
    New-Item -ItemType Directory -Force (Split-Path $File) | Out-Null
    if (-not (Test-Path $File)) { (New-Object Net.WebClient).DownloadFile($Url, $File) }
}
function Invoke-Setup([string]$Exe, [string]$Arguments, [string]$What) {
    $p = Start-Process $Exe -ArgumentList $Arguments -PassThru -Wait
    Write-Host "$What : exit code $($p.ExitCode)"
    if ($p.ExitCode -notin 0, 3010, 1641) { throw "$What failed ($($p.ExitCode))" }
}
Start-Transcript "$work\install.log" -Force | Out-Null
try {
    if (-not (Get-Service MSSQLSERVER -ErrorAction SilentlyContinue)) {
        $base = 'https://download.microsoft.com/download/3/8/d/38de7036-2433-4207-8eae-06e247e17b25/SQLServer2022-DEV-x64-ENU'
        Get-File "$base.exe" "$work\media\SQLServer2022-DEV-x64-ENU.exe"
        Get-File "$base.box" "$work\media\SQLServer2022-DEV-x64-ENU.box"
        Test-Signed "$work\media\SQLServer2022-DEV-x64-ENU.exe"
        Invoke-Setup "$work\media\SQLServer2022-DEV-x64-ENU.exe" "/q /x:`"$work\setup`"" 'SQL Server extraction'
        Test-Signed "$work\setup\setup.exe"
        # Random "sa" password, never saved: Windows accounts administer the server, and sa is disabled below.
        $bytes = New-Object byte[] 24
        [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
        $sa = 'Aa1!' + ([Convert]::ToBase64String($bytes) -replace '[+/=]', 'x')
        Invoke-Setup "$work\setup\setup.exe" ("/Q /ACTION=Install /FEATURES=SQLEngine /INSTANCENAME=MSSQLSERVER /SQLSYSADMINACCOUNTS=`"$Administrator`" " +
            "/SECURITYMODE=SQL /SAPWD=`"$sa`" /TCPENABLED=0 /NPENABLED=0 /UPDATEENABLED=0 /SQLSVCACCOUNT=`"NT Service\MSSQLSERVER`" " +
            '/SQLSVCSTARTUPTYPE=Manual /AGTSVCSTARTUPTYPE=Disabled /SQLMAXMEMORY=4096 /IACCEPTSQLSERVERLICENSETERMS') 'SQL Server installation'
        $sa = $null
    }
    if (-not (Get-OdbcDriver -Name 'ODBC Driver 17 for SQL Server' -Platform '64-bit' -ErrorAction SilentlyContinue)) {
        Get-File 'https://go.microsoft.com/fwlink/?linkid=2388792' "$work\msodbcsql17.msi"
        Test-Signed "$work\msodbcsql17.msi"
        Invoke-Setup msiexec.exe "/i `"$work\msodbcsql17.msi`" /qn /norestart IACCEPTMSODBCSQLLICENSETERMS=YES" 'ODBC driver 17'
    }

    # Without this value SysTestConsole ignores its .config file and looks for the "AXDBRain" database.
    $ax = 'HKLM:\SOFTWARE\Microsoft\Dynamics\AX\Development'
    if (-not (Test-Path $ax)) { New-Item $ax -Force | Out-Null }
    Set-ItemProperty $ax CompatibilityMode '1'

    # Dynamics connects only over TCP: open it on the loopback addresses and nowhere else.
    $id = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Microsoft SQL Server\Instance Names\SQL').MSSQLSERVER
    $tcp = "HKLM:\SOFTWARE\Microsoft\Microsoft SQL Server\$id\MSSQLServer\SuperSocketNetLib\Tcp"
    $script:changed = $false
    function Set-Value([string]$Path, [string]$Name, [int]$Value) {
        if ((Get-ItemProperty $Path).$Name -ne $Value) { Set-ItemProperty $Path $Name $Value; $script:changed = $true }
    }
    Set-Value $tcp ListenOnAllIPs 0
    foreach ($k in Get-ChildItem $tcp | Where-Object PSChildName -ne 'IPAll') {
        Set-Value $k.PSPath Enabled ([int]((Get-ItemProperty $k.PSPath).IpAddress -in '127.0.0.1', '::1'))
    }
    Set-Value $tcp Enabled 1
    if ($changed) { Restart-Service MSSQLSERVER -Force } else { Start-Service MSSQLSERVER }
    'OK' | Set-Content $result
} catch { "$_" | Set-Content $result } finally { Stop-Transcript | Out-Null }

if ((Get-Content $result) -eq 'OK') {
    try {
        $sql = New-Object Data.SqlClient.SqlConnection 'Data Source=lpc:localhost;Integrated Security=True;Connect Timeout=60'
        $sql.Open()
        $c = $sql.CreateCommand(); $c.CommandText = 'ALTER LOGIN sa DISABLE'; $c.ExecuteNonQuery() | Out-Null
    } catch { "Installed, but the sa login could not be disabled: $_" | Set-Content $result } finally { $sql.Dispose() }
}
