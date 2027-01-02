# Called with an exclusive SQL application lock. Outside run/, the identity survives a version reset.
. "$PSScriptRoot\working-copy.ps1"
# Bind the UUID to this working copy so copying its database.json does not grant another copy ownership.
function Get-DatabaseOwner([string]$Directory, [string]$Id) {
    $location = [IO.Path]::GetFullPath($Directory).ToUpperInvariant()
    $hash = [Security.Cryptography.SHA256]::Create()
    try { [BitConverter]::ToString($hash.ComputeHash([Text.Encoding]::UTF8.GetBytes("$location|$Id"))).Replace('-', '') }
    finally { $hash.Dispose() }
}

function Get-LoginSid([scriptblock]$Run, [string]$Login, [string]$Database) {
    $sid = & $Run "SELECT CASE WHEN type='S' AND default_database_name=N'$Database' THEN CONVERT(varchar(170),sid,2) ELSE 'invalid' END FROM sys.server_principals WHERE name = N'$Login'"
    if ($null -eq $sid -or $sid -is [DBNull]) { return }
    if ($sid -notmatch '\A[0-9a-f]{32}\z') { throw "Unverified SQL login $Login. No changes were made." }
    $sid
}

function Read-DatabaseSettings([string]$Directory) {
    $config = "$Directory\run\packages\bin\SyncEngine.exe.config"
    Assert-LocalPaths "$Directory\run", "$Directory\run\database-ready", "$Directory\run\packages", "$Directory\run\packages\bin", $config
    if (![IO.File]::Exists($config)) { return }
    $xml = [Xml.XmlDocument]::new()
    $xml.XmlResolver = $null
    $xml.Load($config)
    $xml.SelectNodes('/configuration/appSettings/add')
}

# An interrupted or damaged upgrade must not silently switch a configured client to a new database.
function Test-PreviousDatabase([string]$Directory) {
    if ([IO.File]::Exists("$Directory\run\database-ready")) { return $true }
    foreach ($node in Read-DatabaseSettings $Directory) {
        if ($node.GetAttribute('key') -in 'DataAccess.Database','DataAccess.SqlUser' -and
            $node.GetAttribute('value') -like 'D365_*') { return $true }
    }
    $false
}

# Pre-identity clients can keep their existing database. A matching name alone is never evidence.
function Assert-LegacyDatabase([string]$Directory, $Identity, [scriptblock]$Run, [switch]$Resume) {
    $name = $Identity.name
    $conflicts = foreach ($d in Get-ChildItem -LiteralPath "$root\clients" -Directory -Force) {
        if ($d.Name -eq $Identity.client) { continue }
        $other = 'D365_' + ($d.Name -replace '\W', '_')
        if ($other -in $name, "$($name)_site" -or "$($other)_site" -eq $name) { $d.Name }
    }
    if ($conflicts) { throw "Ambiguous legacy database or login for $name. Back up the database and verify the owner manually." }
    $settings = @(Read-DatabaseSettings $Directory)
    if (-not [IO.File]::Exists("$Directory\run\database-ready") -or !$settings) {
        throw "Cannot verify legacy database $name without the synchronized client's runtime."
    }
    # These are the non-secret fields written by Cockpit 1.6.0's Set-AosSettings.
    $expected = @{
        'DataAccess.DbServer' = '127.0.0.1'; 'DataAccess.Database' = $name
        'DataAccess.SqlUser' = $name; 'DataAccess.AxAdminSqlUser' = $name
        'Aos.MetadataDirectory' = "$Directory\run\packages"; 'Aos.PackageDirectory' = "$Directory\run\packages"
    }
    foreach ($key in $expected.Keys) {
        $nodes = @($settings | Where-Object { $_.GetAttribute('key') -eq $key })
        if ($nodes.Count -ne 1 -or $nodes[0].GetAttribute('value') -ne $expected[$key]) {
            throw 'Legacy configuration does not identify this working copy and database.'
        }
    }
    foreach ($login in $name, "$($name)_site") {
        $sid = Get-LoginSid $Run $login $name
        if (!$sid -and $login -ne $name -and
            (& $Run "SELECT COUNT(*) FROM [$name].sys.database_principals WHERE name=N'$login'") -eq 0) { continue }
        if (!$sid -or (& $Run "SELECT COUNT(*) FROM [$name].sys.database_principals WHERE name=N'$login' AND sid=0x$sid AND type='S'") -ne 1) {
            throw "Cannot verify legacy SQL login $login against its database user."
        }
        $field = if ($login -eq $name) { 'sid' } else { 'siteSid' }
        if ($Resume -and $Identity.$field -ne $sid) { throw "Legacy SQL login $login changed during migration." }
        $Identity.$field = $sid
    }
}

function Get-DatabaseIdentity([string]$Client, [scriptblock]$Run, [switch]$New, [switch]$ReadOnly, [switch]$Remove) {
    if ($Client -notmatch '\A[A-Za-z0-9_-]+\z') { throw 'Invalid client name.' }
    $dir = "$root\clients\$Client"
    $file = "$dir\database.json"
    Assert-LocalPaths "$root\clients", $dir, "$dir\client.json", $file
    $cfg = [IO.File]::ReadAllText("$dir\client.json") | ConvertFrom-Json
    if ($cfg.name -isnot [string] -or $cfg.name -ne $Client -or $cfg.name -notmatch '\A[A-Za-z0-9_-]+\z') { throw 'Client identity does not match the working copy.' }
    if ($cfg.version -isnot [string] -or $cfg.version -notmatch '\A[0-9]+(\.[0-9]+)+\z') { throw 'Invalid client version.' }
    $legacy = 'D365_' + ($cfg.name -replace '-', '_')
    $saved = [IO.File]::Exists($file)
    if ($saved) {
        $identity = [IO.File]::ReadAllText($file) | ConvertFrom-Json
        foreach ($field in 'client','id','name','sid','siteSid','owner') {
            if ($identity.$field -isnot [string]) { throw "Invalid database identity for $Client." }
        }
        if ($identity.migrating -isnot [bool] -or $identity.client -ne $Client -or $identity.id -notmatch '\A[0-9a-f]{32}\z' -or
            ($null -ne $identity.version -and ($identity.version -isnot [string] -or $identity.version -notmatch '\A[0-9]+(\.[0-9]+)+\z')) -or
            $identity.name -notin "D365_$($identity.id)", $legacy -or $identity.name -notmatch '\AD365_[a-z0-9_]{1,118}\z' -or
            $identity.sid -notmatch '\A[0-9a-f]{32}\z' -or $identity.siteSid -notmatch '\A[0-9a-f]{32}\z' -or
            $identity.owner -ne (Get-DatabaseOwner $dir $identity.id)) { throw "Invalid database identity for $Client." }
    } else {
        if ($ReadOnly) { throw "No verified database identity for $Client. Synchronize the database first." }
        if (($Remove -or $New) -and (Test-PreviousDatabase $dir)) {
            throw "Verify legacy database ownership for $Client before continuing. Preserve the existing runtime and synchronization receipt."
        }
        if ($Remove) { return }
        $id = [guid]::NewGuid().ToString('N')
        $identity = [pscustomobject]@{
            client = $cfg.name; version = $cfg.version; id = $id; owner = Get-DatabaseOwner $dir $id
            name = if ($New) { "D365_$id" } else { $legacy }
            sid = [guid]::NewGuid().ToString('N'); siteSid = [guid]::NewGuid().ToString('N')
            migrating = !$New
        }
        if ($identity.name.Length -gt 123) { throw 'Legacy database name too long.' }
    }
    $name = $identity.name
    $databaseId = & $Run "SELECT DB_ID('$name')"
    if ($null -eq $databaseId) { throw "Cannot establish database state for $Client." }
    $exists = $databaseId -isnot [DBNull]
    if ($identity.migrating -and (!$exists -or $New -or $ReadOnly -or $Remove -or $name -ne $legacy)) {
        throw "Unverified legacy database ownership for $Client. Finish synchronization before trying again."
    }
    if ($exists -and $identity.version -and $identity.version -ne $cfg.version) {
        throw 'Database version differs from the client. Verify the upgrade before continuing.'
    }
    if ($exists) {
        $marker = & $Run "SELECT CONVERT(nvarchar(4000),value) FROM [$name].sys.extended_properties WHERE class=0 AND name=N'D365FO.Cockpit.Owner'"
        if ($identity.migrating) {
            # Recheck the original evidence on both sides of an interrupted SQL write.
            Assert-LegacyDatabase $dir $identity $Run -Resume:$saved
            if ($null -eq $marker -or $marker -is [DBNull]) {
                # A crash on either side of the SQL write can safely resume on the next sync.
                Write-CockpitJson $file $identity
                & $Run "EXEC [$name].sys.sp_addextendedproperty @name=N'D365FO.Cockpit.Owner', @value=N'$($identity.owner)'" | Out-Null
                $marker = & $Run "SELECT CONVERT(nvarchar(4000),value) FROM [$name].sys.extended_properties WHERE class=0 AND name=N'D365FO.Cockpit.Owner'"
            }
        }
        if ($marker -ne $identity.owner) { throw "Database ownership verification failed for $Client. No reset or deletion allowed." }
    } elseif (!$New -and !$Remove) { throw "Database $name does not exist. Synchronize the database first." }

    foreach ($login in $name, "$($name)_site") {
        $actual = Get-LoginSid $Run $login $name
        $expected = if ($login -eq $name) { $identity.sid } else { $identity.siteSid }
        if ($actual -and $actual -ne $expected) { throw "SQL login ownership verification failed for $login." }
        if ($exists -and (& $Run "SELECT COUNT(*) FROM [$name].sys.database_principals WHERE name=N'$login' AND (type<>'S' OR sid IS NULL OR sid<>0x$expected)") -ne 0) {
            throw "Database user does not match the expected SQL login $login."
        }
    }
    if (!$ReadOnly -and !$Remove -and (!$saved -or $identity.migrating -or $identity.version -ne $cfg.version)) {
        $identity.migrating = $false
        $identity | Add-Member version $cfg.version -Force
        Write-CockpitJson $file $identity
    }
    $identity | Add-Member exists $exists -PassThru
}
