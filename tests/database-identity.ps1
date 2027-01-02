# Windows PowerShell. No service, live database, Windows login or D365 installation.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\scripts\local-database.ps1"
$root = Join-Path ([IO.Path]::GetTempPath()) "cockpit-$([guid]::NewGuid())"
$clients = "$root\clients"

function Assert-Refused([scriptblock]$Action, [string]$Expected) {
    try { & $Action | Out-Null } catch {
        if ($_.Exception.Message -match $Expected) { return }
        throw
    }
    throw "Expected a refusal matching $Expected"
}

function Add-Fixture([string]$Name) {
    $dir = "$clients\$Name"
    New-Item -ItemType Directory -Path "$dir\run\packages\bin" | Out-Null
    [IO.File]::WriteAllText("$dir\client.json", (@{name=$Name;version='10.0.99'; packages=@('Example'); readOnly=@()} | ConvertTo-Json))
}

# Cockpit 1.6.0 generated the SyncEngine configuration with Set-AosSettings,
# using Microsoft defaults from the junction's parent. Stand in only for that package.
function Add-LegacyRuntime([string]$Name) {
    $dir = "$clients\$Name"
    $packages = "$dir\run\packages"
    $config = "$packages\bin\SyncEngine.exe.config"
    $db = 'D365_' + ($Name -replace '\W','_')
    [IO.File]::WriteAllText("$dir\run\database-ready", '{"AxView/Example":"old-schema"}')
    [IO.File]::WriteAllText($config, '<configuration/>')
    New-Item -ItemType Junction -Path "$packages\ApplicationPlatform" -Value "$root\standard\ApplicationPlatform" | Out-Null
    try { Set-AosSettings $config $packages ([pscustomobject]@{Name=$db;Login=$db;Password='fixture-only'}) }
    finally { [IO.Directory]::Delete("$packages\ApplicationPlatform") }
}

try {
    New-Item -ItemType Directory -Path "$root\standard\ApplicationPlatform" | Out-Null
    [IO.File]::WriteAllText("$root\standard\aos-settings.config",'<configuration><appSettings/></configuration>')
    foreach ($n in 'DemoA','DemoA-UAT','DemoA_UAT','DemoA_site','Legacy') { Add-Fixture $n }
    if (-not (Get-Command Get-DatabaseIdentity -ErrorAction SilentlyContinue)) {
        throw 'Database identity still comes from replacing punctuation, so DemoA-UAT and DemoA_UAT collide.'
    }
    $objects = @{}
    $changes = [Collections.Generic.List[string]]::new()
    $simulate = @{}
    # Only the SQL boundary is simulated. Verify ownership before any state-changing statement.
    $run = {
        param($Text)
        if ($Text -match "^SELECT DB_ID\('(\w+)'\)") { if ($objects[$Matches[1]]) { return 1 } else { return [DBNull]::Value } }
        if ($Text -match 'FROM \[(\w+)\]\.sys\.extended_properties') {
            $owner = $objects[$Matches[1]].owner
            if ($owner) { return $owner } else { return [DBNull]::Value }
        }
        if ($Text -match "FROM sys\.server_principals WHERE name = N'(\w+)'") {
            $sid = $objects[$Matches[1]].sid
            if ($sid) { return $sid } else { return [DBNull]::Value }
        }
        if ($Text -match "FROM \[(\w+)\]\.sys\.database_principals WHERE name=N'(\w+)'") {
            $user = $objects[$Matches[2]]
            if ($Text -match 'sid<>') { return [int]($user.mapped -eq $false) }
            return [int]$user.mapped
        }
        if ($Text -match "EXEC \[(\w+)\]\.sys\.sp_addextendedproperty .*@value=N'([^']+)'") {
            if ($simulate.before) { throw 'Stopped before SQL marker.' }
            $objects[$Matches[1]].owner = $Matches[2]
            $changes.Add('mark')
            if ($simulate.after) { throw 'Stopped after SQL marker.' }
            return
        }
        throw "Unexpected SQL command."
    }
    $names = @(foreach ($n in 'DemoA','DemoA-UAT','DemoA_UAT','DemoA_site') {
        $id = Get-DatabaseIdentity $n $run -New
        if ($id.name -notmatch '^D365_[0-9a-f]{32}$') { throw 'Unsafe database identifier.' }
        $objects[$id.name] = @{owner = $id.owner; sid = $id.sid}
        $again = Get-DatabaseIdentity $n $run -ReadOnly
        if ($again.name -ne $id.name) { throw 'Identity changed on reopening.' }
        $id.name
        "$($id.name)_site"
    })
    if (($names | Sort-Object -Unique).Count -ne 8) { throw 'Database/login collision.' }

    $id = Get-DatabaseIdentity DemoA $run -ReadOnly
    $objects[$id.name].owner = 'unexpected-owner'
    foreach ($mode in 'New','Remove','ReadOnly') {
        $options = @{$mode=$true}
        Assert-Refused { Get-DatabaseIdentity DemoA $run @options } 'ownership'
    }
    $objects[$id.name].owner = $null
    Assert-Refused { Get-DatabaseIdentity DemoA $run -New } 'ownership'
    $objects[$id.name].owner = $id.owner
    $objects[$id.name].sid = 'aa' * 16
    Assert-Refused { Get-DatabaseIdentity DemoA $run -Remove } 'login'
    $objects[$id.name].sid = $id.sid
    $objects["$($id.name)_site"] = @{sid = 'bb' * 16}
    Assert-Refused { Get-DatabaseIdentity DemoA $run -New } 'login'
    Copy-Item -LiteralPath "$clients\DemoA\database.json" -Destination "$clients\DemoA_site\database.json" -Force
    Assert-Refused { Get-DatabaseIdentity DemoA_site $run -New } 'identity'
    Assert-Refused { Get-DatabaseIdentity '..' $run -Remove } 'client'

    $legacy = "$clients\Legacy"
    $objects['D365_Legacy'] = @{sid='cc' * 16; mapped=$true}
    Assert-Refused { Get-DatabaseIdentity Legacy $run -ReadOnly } 'identity'
    Assert-Refused { Get-DatabaseIdentity Legacy $run } 'legacy'
    Add-LegacyRuntime Legacy
    $config = "$legacy\run\packages\bin\SyncEngine.exe.config"
    $original = [IO.File]::ReadAllText($config)
    Remove-Item -LiteralPath "$legacy\run\database-ready"
    foreach ($mode in 'New','Remove') {
        $options = @{$mode=$true}
        Assert-Refused { Get-DatabaseIdentity Legacy $run @options } 'legacy'
    }
    if ([IO.File]::Exists("$legacy\database.json")) { throw 'A missing receipt orphaned an old database.' }
    [IO.File]::WriteAllText("$legacy\run\database-ready", '{"AxView/Example":"old-schema"}')
    foreach ($key in 'DataAccess.DbServer','DataAccess.AxAdminSqlUser','Aos.PackageDirectory') {
        $xml = [xml]$original
        $xml.SelectSingleNode("/configuration/appSettings/add[@key='$key']").SetAttribute('value','other')
        $xml.Save($config)
        Assert-Refused { Get-DatabaseIdentity Legacy $run } 'configuration'
    }
    [IO.File]::WriteAllText($config,$original)
    $objects['D365_Legacy'].mapped = $false
    Assert-Refused { Get-DatabaseIdentity Legacy $run } 'login'
    $objects['D365_Legacy'].mapped = $true
    Add-Fixture 'Legacy-site'
    Assert-Refused { Get-DatabaseIdentity Legacy $run } 'ambiguous'
    if ($changes.Count) { throw 'Unverified legacy database was modified.' }
    Rename-Item -LiteralPath "$clients\Legacy-site" -NewName 'Unrelated'
    $objects['D365_Legacy_site'] = @{sid='dd' * 16; mapped=$true}
    $simulate.before = $true
    Assert-Refused { Get-DatabaseIdentity Legacy $run } 'Stopped before'
    $staged = [IO.File]::ReadAllText("$legacy\database.json") | ConvertFrom-Json
    if (!$staged.migrating -or $staged.sid -ne ('cc' * 16) -or $staged.siteSid -ne ('dd' * 16)) { throw 'Original login ownership was not retained.' }
    $simulate.before = $false
    $objects['D365_Legacy'].sid = 'ee' * 16
    Assert-Refused { Get-DatabaseIdentity Legacy $run } 'login'
    $objects['D365_Legacy'].sid = 'cc' * 16
    $simulate.after = $true
    Assert-Refused { Get-DatabaseIdentity Legacy $run } 'Stopped after'
    $simulate.after = $false
    $objects['D365_Legacy_site'].mapped = $false
    Assert-Refused { Get-DatabaseIdentity Legacy $run } 'login'
    if (!([IO.File]::ReadAllText("$legacy\database.json") | ConvertFrom-Json).migrating) { throw 'A failed revalidation completed adoption.' }
    $objects['D365_Legacy_site'].mapped = $true
    $adopted = Get-DatabaseIdentity Legacy $run
    if ($adopted.name -ne 'D365_Legacy' -or $changes.Count -ne 1 -or $changes[0] -ne 'mark') { throw 'Legacy database not preserved.' }
    $reopened = Get-DatabaseIdentity Legacy $run -ReadOnly
    if ($adopted.owner -ne $reopened.owner -or $changes.Count -ne 1) { throw 'Migration repeated.' }
    if ($adopted.id -ne $staged.id -or $adopted.version -ne '10.0.99' -or
        $original -cne [IO.File]::ReadAllText($config) -or
        [IO.File]::ReadAllText("$legacy\run\database-ready") -cne '{"AxView/Example":"old-schema"}' -or
        [IO.File]::ReadAllText("$legacy\database.json").Contains('fixture-only')) { throw 'Migration changed the original state or copied sensitive settings.' }
    $objects['D365_Legacy'].mapped = $false
    Assert-Refused { Get-DatabaseIdentity Legacy $run -Remove } 'login'
    $objects['D365_Legacy'].mapped = $true
    $objects['D365_Legacy'].owner = $null
    Assert-Refused { Get-DatabaseIdentity Legacy $run -New } 'ownership'
    Assert-Refused { Get-DatabaseIdentity Legacy $run -Remove } 'ownership'

    # Reach every public entry point and fail on any attempt to modify a foreign database.
    if (-not (Get-Command New-DatabaseSession -ErrorAction SilentlyContinue)) { throw 'No ownership check on the public SQL entry points.' }
    function Start-SqlServer {}
    function New-DatabaseSession {
        $fake = [pscustomobject]@{}
        $fake | Add-Member ScriptMethod Dispose {} -PassThru
    }
    $read = $run
    function Invoke-DatabaseSql($Text) {
        if ($Text -match '^SELECT ') { return & $read $Text }
        throw 'Attempted to change SQL state before verification.'
    }
    Assert-Refused { Open-ClientDatabase Legacy } 'ownership'
    Assert-Refused { Open-ClientDatabase Legacy -Site } 'ownership'
    Assert-Refused { Open-ClientDatabase Legacy '10.0.99' -New } 'ownership'
    Assert-Refused { Remove-ClientDatabase Legacy } 'ownership'
    Assert-Refused { Assert-ClientDatabase Legacy } 'ownership'
    Assert-Refused { Resolve-ClientDatabase Legacy } 'ownership'
    $objects['D365_Legacy'].owner = $adopted.owner
    if ((Resolve-ClientDatabase Legacy) -ne 'D365_Legacy') { throw 'Verified SQL name missing.' }
    # A missing sync marker is no authorization to reset an existing database.
    Remove-Item -LiteralPath "$legacy\run\database-ready"
    function Invoke-DatabaseSql($Text) {
        if ($Text -match '^SELECT SUSER_ID') { return 1 }
        if ($Text -match '^SELECT ') { return & $read $Text }
        if ($Text -match 'DROP DATABASE|RESTORE DATABASE|SINGLE_USER') { throw 'Recreated an existing database during retry.' }
        if ($Text -match '^IF SUSER_SID|^USE \[|^USE tempdb|^ALTER DATABASE') { return }
        throw 'Unexpected SQL when reopening an owned database.'
    }
    $retry = Open-ClientDatabase Legacy '10.0.99' -New
    if ($retry.Name -ne 'D365_Legacy' -or $retry.Login -ne $retry.Name) { throw 'Replaced existing database on retry.' }
    Assert-Refused { Open-ClientDatabase Legacy '10.0.100' -New } 'version'
    Assert-Refused { Remove-ClientDatabase Legacy -ForVersion '10.0.100' -VerifyOnly } 'version'
    Assert-Refused { Remove-ClientDatabase Legacy -ForVersion '10.0.99' -TargetVersion '10.0.99' -VerifyOnly } 'version'
    Assert-Refused { Remove-ClientDatabase Legacy -ForVersion '10.0.99' -TargetVersion '10.0.100' -VerifyOnly } 'backup'
    New-Item -ItemType File -Force -Path "$root\versions\10.0.100\empty-database\fixture.bak" -Value fixture | Out-Null
    Remove-ClientDatabase Legacy -ForVersion '10.0.99' -TargetVersion '10.0.100' -VerifyOnly
    # A worker that died after the SQL marker should not restore the backup a second time.
    Add-Fixture Fresh
    New-Item -ItemType File -Force -Path "$root\versions\10.0.99\empty-database\fixture.bak" -Value fixture | Out-Null
    function Invoke-DatabaseSql($Text) {
        if ($Text -match '^SELECT CAST\(SERVERPROPERTY') { return "$root\" }
        if ($Text -match '^SELECT SUSER_ID') { return [DBNull]::Value }
        if ($Text -match '^SELECT |^EXEC ') { return & $read $Text }
        if ($Text -match '^RESTORE DATABASE \[(\w+)\]') {
            if ($objects[$Matches[1]]) { throw 'Duplicate restore.' }
            $objects[$Matches[1]] = @{data='preserve'}
            $changes.Add('restore')
            return
        }
        if ($Text -match '^CREATE LOGIN \[(\w+)\].*SID = 0x([a-f0-9]+)') {
            $objects[$Matches[1]].sid = $Matches[2]
            return
        }
        if ($Text -match '^GRANT |^USE \[|^USE tempdb|^ALTER DATABASE.* SET (RECOVERY|READ_COMMITTED|ALLOW_SNAPSHOT)') { return }
        throw 'Unexpected SQL when provisioning a new database.'
    }
    $simulate.after = $true
    Assert-Refused { Open-ClientDatabase Fresh '10.0.99' -New } 'Stopped after'
    $simulate.after = $false
    $new = Open-ClientDatabase Fresh '10.0.99' -New
    $saved = [IO.File]::ReadAllText("$clients\Fresh\database.json") | ConvertFrom-Json
    if ($saved.name -ne $new.Name -or $saved.sid -ne $objects[$new.Name].sid -or $objects[$new.Name].data -ne 'preserve' -or
        @($changes | Where-Object { $_ -eq 'restore' }).Count -ne 1) { throw 'A retry did not reuse the original database.' }
    Write-Host 'Database identity, ownership, cross-client collisions, login isolation and legacy adoption passed.'
} finally {
    if ((Resolve-Path -LiteralPath $root).Path -eq $root) { Remove-Item -LiteralPath $root -Recurse -Force }
}
