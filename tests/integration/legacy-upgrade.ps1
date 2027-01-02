# Windows PowerShell 5.1. Opt in on a local development instance with permission
# to create a disposable database and two disabled SQL logins. No Dynamics files needed.
param([switch]$LocalSql)
$ErrorActionPreference = 'Stop'
if (!$LocalSql) { throw 'Opt in with -LocalSql on a disposable development instance.' }
if ((Get-Service MSSQLSERVER).Status -ne 'Running') { throw 'Start the local development instance first.' }
. "$PSScriptRoot\..\..\scripts\local-database.ps1"
$nonce = [guid]::NewGuid().ToString('N')
$temp = (Resolve-Path -LiteralPath ([IO.Path]::GetTempPath())).Path
$root = Join-Path $temp "cockpit-upgrade-$nonce"
$copy = "DemoUpgrade$nonce-UAT"
$database = 'D365_' + $copy.Replace('-','_')
$dir = "$root\clients\$copy"
$packages = "$dir\run\packages"
$peer = "$root\clients\$($copy.Replace('-','_'))"
$sids = @{}
$created = $false
if (Test-Path -LiteralPath $root) { throw 'Unexpected fixture path.' }
$sql = New-DatabaseSession
try {
    if ((Invoke-DatabaseSql "SELECT COUNT(*) FROM sys.databases WHERE name=N'$database'") -or
        (Invoke-DatabaseSql "SELECT COUNT(*) FROM sys.server_principals WHERE name IN (N'$database',N'$($database)_site')")) {
        throw 'Fixture name already in use.'
    }
    [void][IO.Directory]::CreateDirectory("$packages\bin")
    Write-CockpitJson "$dir\client.json" @{name=$copy;version='10.0.45';packages=@('DemoBase')}
    Write-CockpitJson "$dir\naming.json" @{models=@{DemoBase=@{prefix='Demo'}}}
    Write-CockpitJson "$dir\run\database-ready" @{}
    $settings = @{
        'DataAccess.DbServer'='127.0.0.1'; 'DataAccess.Database'=$database
        'DataAccess.SqlUser'=$database; 'DataAccess.AxAdminSqlUser'=$database
        'Aos.MetadataDirectory'=$packages; 'Aos.PackageDirectory'=$packages
    }
    $xml = [xml]'<configuration><appSettings/></configuration>'
    foreach ($pair in $settings.GetEnumerator()) {
        $element = $xml.CreateElement('add')
        $element.SetAttribute('key',$pair.Key)
        $element.SetAttribute('value',$pair.Value)
        [void]$xml.SelectSingleNode('/configuration/appSettings').AppendChild($element)
    }
    $xml.Save("$packages\bin\SyncEngine.exe.config")
    $before = Get-ChildItem -LiteralPath $dir -File -Recurse | Get-FileHash
    [void](Invoke-DatabaseSql "CREATE DATABASE [$database]")
    $created = $true
    [void](Invoke-DatabaseSql "EXEC [$database].sys.sp_addextendedproperty @name=N'Cockpit.IntegrationTest', @value=N'$nonce'")
    [void](Invoke-DatabaseSql "CREATE TABLE [$database].dbo.DemoState (Value int NOT NULL); INSERT [$database].dbo.DemoState VALUES (1234)")
    $original = Invoke-DatabaseSql "SELECT DB_ID(N'$database')"
    foreach ($login in $database,"$($database)_site") {
        $sids[$login] = [guid]::NewGuid().ToString('N')
        # Generate the login secret inside SQL Server. Never return or persist it in a fixture.
        [void](Invoke-DatabaseSql "DECLARE @cmd nvarchar(max)=N'CREATE LOGIN [$login] WITH PASSWORD = ''Aa1!'+CONVERT(varchar(64),CRYPT_GEN_RANDOM(32),2)+N''', SID=0x$($sids[$login]), DEFAULT_DATABASE=[$database]'; EXEC(@cmd)")
        [void](Invoke-DatabaseSql "ALTER LOGIN [$login] DISABLE; USE [$database]; CREATE USER [$login] FOR LOGIN [$login]; USE master")
    }
    $run = { param($text) Invoke-DatabaseSql $text }
    [void][IO.Directory]::CreateDirectory($peer)
    try { [void](Get-DatabaseIdentity $copy $run); throw 'Accepted an ambiguous legacy name.' }
    catch { if ($_.Exception.Message -notmatch 'Ambiguous legacy') { throw } }
    [IO.Directory]::Delete($peer)
    if (Test-Path -LiteralPath "$dir\database.json") { throw 'Ambiguity must not create an identity.' }

    # Stop an actual adoption immediately before writing the SQL marker. Retry once
    # after the marker was committed, but before finalizing the local identity.
    foreach ($stage in 'before','after') {
        try {
            [void](Get-DatabaseIdentity $copy {
                param($text)
                if ($text -match 'sp_addextendedproperty') {
                    if ($stage -eq 'after') { [void](Invoke-DatabaseSql $text) }
                    throw 'Simulated interruption'
                }
                Invoke-DatabaseSql $text
            })
            throw "Missed interruption $stage."
        } catch { if ($_.Exception.Message -ne 'Simulated interruption') { throw } }
        $pending = [IO.File]::ReadAllText("$dir\database.json") | ConvertFrom-Json
        if (!$pending.migrating) { throw 'Incomplete migration incorrectly marked complete.' }
        try { [void](Get-DatabaseIdentity $copy $run -Remove); throw 'Unexpected removal authorization.' }
        catch { if ($_.Exception.Message -notmatch 'ownership|migrat|synchroniz') { throw } }
    }
    $adopted = Get-DatabaseIdentity $copy $run
    $again = Get-DatabaseIdentity $copy $run -ReadOnly
    if ($adopted.migrating -or $again.name -cne $database -or $again.id -cne $pending.id -or
        $again.sid -ne $sids[$database] -or $again.siteSid -ne $sids["$($database)_site"] -or
        (Invoke-DatabaseSql "SELECT DB_ID(N'$database')") -ne $original -or
        (Invoke-DatabaseSql "SELECT Value FROM [$database].dbo.DemoState") -ne 1234) { throw 'Identity or test data changed.' }
    foreach ($file in $before) {
        if ((Get-FileHash -LiteralPath $file.Path).Hash -ne $file.Hash) { throw 'Existing local configuration changed.' }
    }
    Write-Host 'PASS legacy SQL adoption, collision refusal, both interruption points, database ID, data, SIDs and configuration.'
} finally {
    try {
        # Cleanup uses a second, independent proof of fixture ownership.
        if ($created) {
            if ((Invoke-DatabaseSql "SELECT CONVERT(nvarchar(32),value) FROM [$database].sys.extended_properties WHERE class=0 AND name=N'Cockpit.IntegrationTest'") -cne $nonce) {
                throw "Inspect $database manually. Fixture marker missing."
            }
            foreach ($login in $sids.Keys) {
                [void](Invoke-DatabaseSql "IF SUSER_SID(N'$login')=0x$($sids[$login]) DROP LOGIN [$login]")
            }
            [void](Invoke-DatabaseSql "DROP DATABASE [$database]")
            if ((Invoke-DatabaseSql "SELECT COUNT(*) FROM sys.databases WHERE name=N'$database'") -or
                (Invoke-DatabaseSql "SELECT COUNT(*) FROM sys.server_principals WHERE name IN (N'$database',N'$($database)_site')")) {
                throw "Incomplete fixture cleanup for $database."
            }
            Write-Host 'PASS disposable SQL database and both logins removed.'
        }
        if ([IO.Directory]::Exists($root) -and (Resolve-Path -LiteralPath $root).Path -eq (Join-Path $temp "cockpit-upgrade-$nonce") -and
            !(Get-Item -LiteralPath $root).LinkType -and !(Get-ChildItem -LiteralPath $root -Force -Recurse -Attributes ReparsePoint)) {
            Remove-Item -LiteralPath $root -Recurse -Force
        }
    } finally { $sql.Dispose() }
}
