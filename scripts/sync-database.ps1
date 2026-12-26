# Creates or updates a client's local database from the packages in its runtime folder. Build first.
#   .\sync-database.ps1 -Client Contoso            every table and view. The first time it creates the database
#   .\sync-database.ps1 -Client Contoso -Changed   only what the client's tables, views and entities changed since the last time
# A new database is a copy of Microsoft's empty one for the client's version. It never contains a client's data.
# To start again from an empty database, delete the client's run\database-ready file.
param([Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9_-]+$')][string]$Client, [switch]$Changed)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\local-database.ps1"
$root = if ($env:D365_ROOT) { $env:D365_ROOT } else { 'C:\D365' }
$clientDir = "$root\clients\$Client"
$run = "$clientDir\run"
$engine = "$run\packages\bin\SyncEngine.exe"
if (-not (Test-Path $engine)) { throw "Run prepare-runtime.ps1 -Client $Client first." }
$ready = "$run\database-ready"

# What the database depends on: a fingerprint of each table, view, entity, type and enum in the client's packages.
$schema = @{}
$cfg = Get-Content "$clientDir\client.json" -Raw | ConvertFrom-Json
foreach ($p in $cfg.packages) {
    Get-ChildItem "$clientDir\src\Metadata\$p\*\*" -Directory | Where-Object Name -match '^Ax(Table|View|DataEntity|Edt|Enum|Map|Query|ConfigurationKey|Security)' |
        Get-ChildItem -File -Filter *.xml | ForEach-Object { $schema["$($_.Directory.Name)/$($_.BaseName)"] = (Get-FileHash $_.FullName).Hash }
}
$options = @('-syncmode=fullall')
if ($Changed -and (Test-Path $ready)) {
    $before = @{}
    if ((Get-Item $ready).Length) { (Get-Content $ready -Raw | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $before[$_.Name] = $_.Value } }
    $different = @(@($schema.Keys) + @($before.Keys) | Sort-Object -Unique | Where-Object { $schema[$_] -ne $before[$_] })
    if (-not $different) { Write-Host "$Client : database already up to date"; exit 0 }
    # A new data type can only be used by tables that changed with it, and those are in the list too.
    $different = @($different | Where-Object { $before[$_] -or $_ -notlike 'AxEdt/*' })
    if (-not $different) { Write-Host "$Client : database already up to date"; [IO.File]::WriteAllText($ready, ($schema | ConvertTo-Json)); exit 0 }
    # Tables and views that exist can be synchronized alone. A deletion, a changed type or an enum can reach any table.
    if (-not ($different | Where-Object { -not $schema[$_] -or $_ -notmatch '^Ax(Table|TableExtension|View|ViewExtension|DataEntityView|DataEntityViewExtension)/' })) {
        $names = @($different | ForEach-Object { $_.Split('/')[1].Split('.')[0] } | Sort-Object -Unique)
        $options = @('-syncmode=partiallist', "-synclist=$($names -join ',')")
    }
}
# Use the .NET Framework compiler that ships with Windows. A fresh host per sync
# keeps the SQL number format local to the engine, including its worker threads.
$launcher = Join-Path $run ("sync-" + [guid]::NewGuid() + ".exe")
try {
    & "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo /target:exe /platform:x64 "/out:$launcher" "$PSScriptRoot\SyncEngineHost.cs"
    if ($LASTEXITCODE) { throw 'Failed to build the SyncEngine host.' }
    if (Test-Path $ready) { $db = Open-ClientDatabase $Client } else {
        Write-Host "$Client : new database, from Microsoft's empty $($cfg.version) one. The first synchronization is the long one."
        $db = Open-ClientDatabase $Client $cfg.version -New
    }

    New-Item -ItemType Directory -Force "$run\logs" | Out-Null
    Set-AosSettings "$engine.config" "$run\packages" $db
    $start = Get-Date
    $what = ($options -join ' ') -replace '-sync(mode|list)=', ''
    $log = "$run\logs\sync-$($options[0] -replace '.*=', '').log"
    $p = Start-Process $launcher -PassThru -Wait -NoNewWindow -WorkingDirectory (Split-Path $engine) -RedirectStandardOutput $log -RedirectStandardError "$log.err" -ArgumentList (
        $options + @("-metadatabinaries=`"$run\packages`"", '-verbosity=Normal'))
} finally {
    if (Test-Path -LiteralPath $launcher) { Remove-Item -LiteralPath $launcher }
}
if ($p.ExitCode -ne 0) {
    Select-String -LiteralPath $log -Pattern 'Log level - Error' | Select-Object -First 5 | ForEach-Object { Write-Host "  $($_.Line.Substring(0, [math]::Min(300, $_.Line.Length)))" }
    throw "$Client : database $what FAILED ($($p.ExitCode)). Details in $log"
}
Write-Host "$Client : database $what ok, $([int]((Get-Date) - $start).TotalSeconds) s"
[IO.File]::WriteAllText($ready, ($schema | ConvertTo-Json))
