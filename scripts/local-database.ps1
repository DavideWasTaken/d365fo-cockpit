# Shared by sync-database.ps1 and run-tests.ps1. Not meant to be run on its own.
# Each client has its own database and its own SQL login, which cannot open another client's database.
# The programs run the Dynamics kernel in their own process ("local AOS mode"): no web site, no sign-in.
# The Dynamics programs need a password in clear text, so a new random one replaces it at every run.
# -New starts again from Microsoft's empty database of the client's version. It holds what an empty Dynamics needs to
# run (license, configuration, "dat" company, roles), which a synchronization alone does not write.
# -Site uses a second login, so that running the tests does not disconnect the client's web site.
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

function Remove-ClientDatabase([string]$Client) {
    Start-SqlServer
    $name = "D365_$($Client -replace '\W', '_')"
    $sql = New-Object Data.SqlClient.SqlConnection 'Data Source=localhost;Initial Catalog=master;Integrated Security=True'
    $sql.Open()
    try {
        $c = $sql.CreateCommand()
        $c.CommandText = "IF DB_ID('$name') IS NOT NULL BEGIN ALTER DATABASE [$name] SET SINGLE_USER WITH ROLLBACK IMMEDIATE; DROP DATABASE [$name] END;
            IF SUSER_ID('$name') IS NOT NULL DROP LOGIN [$name]; IF SUSER_ID('${name}_site') IS NOT NULL DROP LOGIN [${name}_site]"
        [void]$c.ExecuteNonQuery()
    } finally { $sql.Dispose() }
}

function Open-ClientDatabase([string]$Client, [string]$Version, [switch]$New, [switch]$Site) {
    Start-SqlServer
    $name = "D365_$($Client -replace '\W', '_')"
    $login = if ($Site) { "${name}_site" } else { $name }
    $bytes = New-Object byte[] 24
    [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
    $password = 'Aa1' + ([Convert]::ToBase64String($bytes) -replace '[+/=]', 'x')
    $sql = New-Object Data.SqlClient.SqlConnection 'Data Source=localhost;Initial Catalog=master;Integrated Security=True'
    $sql.Open()
    try {
        $run = { param($text) $c = $sql.CreateCommand(); $c.CommandText = $text; $c.CommandTimeout = 600; $c.ExecuteScalar() }
        $exists = (& $run "SELECT DB_ID('$name')") -isnot [DBNull]
        if (-not $exists -and -not $New) { throw "Database $name does not exist. Run sync-database.ps1 -Client $Client." }
        if ($New) {
            $backup = Get-Item "$root\versions\$Version\empty-database\*.bak" -ErrorAction SilentlyContinue
            if (-not $backup) { throw "Version $Version has no empty database. Run add-version.ps1 -Version $Version again." }
            if ($exists) { & $run "IF DATABASEPROPERTYEX('$name', 'Status') = 'ONLINE' ALTER DATABASE [$name] SET SINGLE_USER WITH ROLLBACK IMMEDIATE; DROP DATABASE [$name]" | Out-Null }
            $folder = & $run "SELECT CAST(SERVERPROPERTY('InstanceDefaultDataPath') AS nvarchar(400))"
            & $run "RESTORE DATABASE [$name] FROM DISK = N'$backup' WITH MOVE 'AXDBBuild' TO N'$folder$name.mdf', MOVE 'AXDBBuild_log' TO N'$folder${name}_log.ldf'" | Out-Null
            foreach ($o in 'RECOVERY SIMPLE', 'READ_COMMITTED_SNAPSHOT ON', 'ALLOW_SNAPSHOT_ISOLATION ON') { & $run "ALTER DATABASE [$name] SET $o" | Out-Null }
        }
        # us_english: Dynamics writes dates in the American format.
        if ((& $run "SELECT SUSER_ID('$login')") -is [DBNull]) {
            & $run "CREATE LOGIN [$login] WITH PASSWORD = '$password', CHECK_POLICY = OFF, DEFAULT_LANGUAGE = us_english, DEFAULT_DATABASE = [$name]" | Out-Null
            & $run "GRANT VIEW SERVER STATE, ALTER ANY EVENT SESSION TO [$login]" | Out-Null
        } else { & $run "ALTER LOGIN [$login] WITH PASSWORD = '$password'" | Out-Null }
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
