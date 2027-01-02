# Shared by sync-database.ps1 and run-tests.ps1. Not meant to be run on its own.
# Each client has its own database and its own SQL login, which cannot open another client's database.
# The programs run the Dynamics kernel in their own process ("local AOS mode"): no web site, no sign-in.
# The Dynamics programs need a password in clear text, so a new random one replaces it at every run.
# -New restores Microsoft's empty database only when none exists. It holds what an empty Dynamics needs to
# run (license, configuration, "dat" company, roles), which a synchronization alone does not write.
# -Site uses a second login, so that running the tests does not disconnect the client's web site.
. "$PSScriptRoot\database-identity.ps1"
function Start-SqlServer {
    $service = Get-Service MSSQLSERVER -ErrorAction SilentlyContinue
    if (-not $service) { throw 'SQL Server is not installed. Run install-sql.ps1.' }
    if ($service.Status -eq 'Running') { return }
    if ($service.Status -ne 'StartPending') {
        # An administrator can delegate SERVICE_START on this instance to a developer.
        try { $service.Start() }
        catch {
            $cause = $_.Exception.GetBaseException()
            if ($cause -isnot [ComponentModel.Win32Exception] -or $cause.NativeErrorCode -ne 5) { throw }
            Write-Host 'Windows requires administrator approval to start SQL Server for this account.'
            Start-Process powershell -Verb RunAs -Wait -WindowStyle Hidden -ArgumentList '-NoProfile -Command Start-Service MSSQLSERVER'
        }
    }
    $service.WaitForStatus('Running', '00:01:00')
}

# Serializes local identity checks and updates across all Cockpit processes, including legacy names.
# A non-pooled session releases the SQL application lock even when the caller fails.
function New-DatabaseSession {
    $sql = [Data.SqlClient.SqlConnection]::new('Data Source=localhost;Initial Catalog=master;Integrated Security=True;Pooling=False;Connect Timeout=5')
    try {
        $sql.Open()
        $lock = Invoke-DatabaseSql "DECLARE @r int; EXEC @r=sys.sp_getapplock @Resource=N'D365FO.Cockpit.Database', @LockMode='Exclusive', @LockOwner='Session', @LockTimeout=10000; SELECT @r"
        if ($null -eq $lock -or $lock -lt 0) { throw 'Another Cockpit session is preparing a database. Try again.' }
        $sql
    } catch { $sql.Dispose(); throw }
}

function Invoke-DatabaseSql([string]$Text) {
    $command = $sql.CreateCommand()
    try {
        $command.CommandText = $Text
        $command.CommandTimeout = 600
        $command.ExecuteScalar()
    } finally { $command.Dispose() }
}

# The MCP resolver never starts SQL, rotates a login or adopts a legacy database.
function Resolve-ClientDatabase([string]$Client, [switch]$Migrate) {
    if ($Migrate) { Start-SqlServer }
    $sql = New-DatabaseSession
    try { (Get-DatabaseIdentity $Client { param($text) Invoke-DatabaseSql $text } -ReadOnly:(!$Migrate)).name }
    finally { $sql.Dispose() }
}

function Assert-ClientDatabase([string]$Client) {
    Resolve-ClientDatabase $Client -Migrate | Out-Null
}

function Get-EmptyDatabaseBackup([string]$Version) {
    if ($Version -notmatch '\A[0-9]+(\.[0-9]+)+\z') { throw 'Invalid Dynamics version.' }
    $folder = "$root\versions\$Version\empty-database"
    Assert-LocalPaths "$root\versions", "$root\versions\$Version", $folder
    $files = @(Get-ChildItem -LiteralPath $folder -Filter '*.bak' -File -Attributes !ReparsePoint -ErrorAction SilentlyContinue)
    if ($files.Count -ne 1 -or !$files[0].Length) { throw "Expected one empty database backup for $Version. Run add-version.ps1 -Version $Version again." }
    $files[0].FullName
}

function Remove-ClientDatabase([string]$Client, [string]$ForVersion, [string]$TargetVersion, [switch]$VerifyOnly) {
    Start-SqlServer
    $sql = New-DatabaseSession
    try {
        $identity = Get-DatabaseIdentity $Client { param($text) Invoke-DatabaseSql $text } -Remove
        if ($ForVersion -or $TargetVersion) {
            if (!$identity -or !$ForVersion -or $identity.version -ne $ForVersion -or $TargetVersion -eq $ForVersion) {
                throw 'Cannot verify the database version for this upgrade. Synchronize on the original version first.'
            }
            if ($identity.exists) { $null = Get-EmptyDatabaseBackup $TargetVersion }
        }
        if (!$identity -or $VerifyOnly) { return }
        $name = $identity.name
        if ($identity.exists) {
            Invoke-DatabaseSql "ALTER DATABASE [$name] SET SINGLE_USER WITH ROLLBACK IMMEDIATE; DROP DATABASE [$name]" | Out-Null
        }
        foreach ($login in $name, "$($name)_site") {
            $sid = if ($login -eq $name) { $identity.sid } else { $identity.siteSid }
            Invoke-DatabaseSql "IF SUSER_SID(N'$login')=0x$sid BEGIN
                IF EXISTS (SELECT 1 FROM tempdb.sys.database_principals WHERE name=N'$login' AND sid=0x$sid) BEGIN USE tempdb; DROP USER [$login]; USE master END;
                DROP LOGIN [$login] END" | Out-Null
        }
    } finally { $sql.Dispose() }
}

function Open-ClientDatabase([string]$Client, [string]$Version, [switch]$New, [switch]$Site) {
    Start-SqlServer
    $sql = New-DatabaseSession
    try {
        $run = { param($text) Invoke-DatabaseSql $text }
        $identity = Get-DatabaseIdentity $Client $run -New:$New
        $name = $identity.name
        $login = if ($Site) { "$($name)_site" } else { $name }
        $sid = if ($Site) { $identity.siteSid } else { $identity.sid }
        if ($New -and ($Version -notmatch '\A[0-9]+(\.[0-9]+)+\z' -or $Version -ne $identity.version)) {
            throw 'Invalid or mismatched Dynamics version.'
        }
        # A first sync may have stopped after provisioning but before database-ready.
        # A missing receipt never authorizes a reset. Reuse an existing verified database.
        if ($New -and !$identity.exists) {
            $backup = (Get-EmptyDatabaseBackup $Version).Replace("'", "''")
            $folder = (& $run "SELECT CAST(SERVERPROPERTY('InstanceDefaultDataPath') AS nvarchar(400))").Replace("'", "''")
            & $run "RESTORE DATABASE [$name] FROM DISK = N'$backup' WITH MOVE 'AXDBBuild' TO N'$folder$name.mdf', MOVE 'AXDBBuild_log' TO N'$folder$($name)_log.ldf'" | Out-Null
            & $run "EXEC [$name].sys.sp_addextendedproperty @name=N'D365FO.Cockpit.Owner', @value=N'$($identity.owner)'" | Out-Null
            $null = Get-DatabaseIdentity $Client $run -ReadOnly
        }
        if ($New) {
            foreach ($o in 'RECOVERY SIMPLE', 'READ_COMMITTED_SNAPSHOT ON', 'ALLOW_SNAPSHOT_ISOLATION ON') { & $run "ALTER DATABASE [$name] SET $o" | Out-Null }
        }
        $bytes = New-Object byte[] 24
        $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
        try { $rng.GetBytes($bytes) } finally { $rng.Dispose() }
        $password = 'Aa1' + ([Convert]::ToBase64String($bytes) -replace '[+/=]', 'x')
        # us_english: Dynamics writes dates in the American format.
        if ((& $run "SELECT SUSER_ID('$login')") -is [DBNull]) {
            & $run "CREATE LOGIN [$login] WITH PASSWORD = '$password', SID = 0x$sid, CHECK_POLICY = OFF, DEFAULT_LANGUAGE = us_english, DEFAULT_DATABASE = [$name]" | Out-Null
            & $run "GRANT VIEW SERVER STATE, ALTER ANY EVENT SESSION TO [$login]" | Out-Null
        } else { & $run "IF SUSER_SID(N'$login')=0x$sid ALTER LOGIN [$login] WITH PASSWORD = '$password' ELSE THROW 51000, 'SQL login owner changed.', 1" | Out-Null }
        & $run "USE [$name]; IF USER_ID('$login') IS NULL BEGIN CREATE USER [$login] FOR LOGIN [$login]; ALTER ROLE db_owner ADD MEMBER [$login] END" | Out-Null
        # Dynamics keeps temporary tables in tempdb, which SQL Server empties, users included, at every restart.
        & $run "USE tempdb; IF USER_ID('$login') IS NULL BEGIN CREATE USER [$login] FOR LOGIN [$login]; ALTER ROLE db_datareader ADD MEMBER [$login]; ALTER ROLE db_datawriter ADD MEMBER [$login]; ALTER ROLE db_ddladmin ADD MEMBER [$login] END" | Out-Null
    } finally { $sql.Dispose() }
    [pscustomobject]@{ Name = $name; Login = $login; Password = $password }
}

# Writes the AOS settings a program needs into its own .config file: Microsoft's list, then the values of this client.
function Set-AosSettings([string]$ConfigFile, [string]$Packages, $Database, [switch]$Bindings) {
    $xml = New-Object Xml.XmlDocument
    $xml.Load($ConfigFile)
    $settings = $xml.SelectSingleNode('/configuration/appSettings')
    if (-not $settings) { $settings = $xml.DocumentElement.AppendChild($xml.CreateElement('appSettings')) }
    $official = New-Object Xml.XmlDocument
    $official.Load((Join-Path (Split-Path (Get-Item "$Packages\ApplicationPlatform").Target[0]) 'aos-settings.config'))
    $values = [ordered]@{}
    foreach ($node in $official.SelectNodes('/configuration/appSettings/add')) {
        # Certificates and services of Microsoft's own environments do not exist here.
        $skip = $node.key -match 'Thumbprint|^LCS\.|^Infrastructure\.(Alm|Clx)|ServiceControllerAddress|^OfficeApps|^Flow'
        $values[$node.key] = if ($skip) { '' } else { $node.value }
    }
    $own = @{
        'DataAccess.DbServer' = '127.0.0.1'   # the kernel needs TCP, and turns "localhost" into the PC's network address
        'DataAccess.Database' = $Database.Name
        'DataAccess.SqlUser' = $Database.Login; 'DataAccess.SqlPwd' = $Database.Password
        'DataAccess.AxAdminSqlUser' = $Database.Login; 'DataAccess.AxAdminSqlPwd' = $Database.Password
        'Aos.MetadataDirectory' = $Packages; 'Aos.PackageDirectory' = $Packages; 'Common.BinDir' = $Packages; 'bindir' = $Packages
        'Common.DevToolsBinDir' = "$Packages\bin"
        'Common.HostingEnvironment' = 'ComputeEmulator'   # a development machine
        'Infrastructure.WebRoot' = "$Packages\bin"; 'Aos.AppRoot' = "$Packages\bin"
    }
    foreach ($key in $own.Keys) { $values[$key] = $own[$key] }
    foreach ($key in $values.Keys) {
        $node = $settings.SelectSingleNode("add[@key='$key']")
        if (-not $node) { $node = $settings.AppendChild($xml.CreateElement('add')); $node.SetAttribute('key', $key) }
        $node.SetAttribute('value', $values[$key])
    }
    if ($Bindings) {
        # Which version of each library to load: the names come from Microsoft's list, the versions from the files in "bin".
        $ns = 'urn:schemas-microsoft-com:asm.v1'
        $runtime = $xml.SelectSingleNode('/configuration/runtime')
        if (-not $runtime) { $runtime = $xml.DocumentElement.AppendChild($xml.CreateElement('runtime')) }
        foreach ($old in @($runtime.SelectNodes("*[@id='cockpit']"))) { $runtime.RemoveChild($old) | Out-Null }
        $all = $runtime.AppendChild($xml.CreateElement('assemblyBinding', $ns))
        $all.SetAttribute('id', 'cockpit')
        $known = @($runtime.SelectNodes("*/*[local-name()='dependentAssembly']/*[local-name()='assemblyIdentity']/@name") | ForEach-Object Value)
        foreach ($entry in $official.SelectNodes("//*[local-name()='dependentAssembly'][*[local-name()='bindingRedirect']]")) {
            $id = $entry.SelectSingleNode("*[local-name()='assemblyIdentity']")
            $file = "$Packages\bin\$($id.name).dll"
            if ($known -contains $id.name -or -not (Test-Path $file)) { continue }
            $version = "$([Reflection.AssemblyName]::GetAssemblyName($file).Version)"
            $copy = $all.AppendChild($xml.ImportNode($entry, $true))
            $redirect = $copy.SelectSingleNode("*[local-name()='bindingRedirect']")
            $redirect.SetAttribute('oldVersion', "0.0.0.0-$version")
            $redirect.SetAttribute('newVersion', $version)
        }
    }
    $xml.Save($ConfigFile)
}
