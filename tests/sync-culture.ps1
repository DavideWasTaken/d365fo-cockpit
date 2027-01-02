# Run with Windows PowerShell. A small .NET Framework executable stands in for SyncEngine.
$ErrorActionPreference = 'Stop'
$scripts = Join-Path (Split-Path $PSScriptRoot) 'scripts'
$previous = $env:D365_ROOT
$root = Join-Path ([IO.Path]::GetTempPath()) ("Cockpit sync " + [guid]::NewGuid())
$client = "$root\clients\Example"
$run = "$client\run"
$bin = "$run\packages\bin"
$view = "$client\src\Metadata\Example\Example\AxView"
try {
    New-Item -ItemType Directory -Path $bin, $view, "$root\scripts" | Out-Null
    $env:D365_ROOT = $root
    Copy-Item -LiteralPath "$scripts\sync-database.ps1", "$scripts\SyncEngineHost.cs" -Destination "$root\scripts"
    Copy-Item -LiteralPath "$scripts\build-state.ps1", "$scripts\SourceDigest.cs" -Destination "$root\scripts"
    . "$scripts\build-state.ps1"
    New-Item -ItemType Directory -Path "$client\build\projects\Example" | Out-Null
    New-Item -ItemType File -Force -Path "$client\out\Example\bin\Dynamics.AX.Example.dll" -Value fixture | Out-Null
    [IO.File]::WriteAllText("$client\build\projects\Example\good-build.txt", 'stamp')
    function Set-Build([string]$Binary='first') {
        $id = [guid]::NewGuid().ToString()
        Save-BuildRecord "$client\build\validation.json" @{ id=$id; binary=$Binary; version='10.0.49'; packages=@('Example')
            inputs=Get-SourceInputs "$client\src\Metadata"; fingerprints=@{Example='stamp'} }
        [IO.File]::WriteAllText("$run\runtime-build", $id)
    }
    # Never connect to a real SQL instance in this test.
    @'
function Open-ClientDatabase($Client, $Version, [switch]$New) {
    [IO.File]::AppendAllText("$env:D365_ROOT\opens", $(if ($New) { 'create ' } else { 'reuse ' }))
    [pscustomobject]@{ Name = 'Example'; Login = 'Example'; Password = '' }
}
function Assert-ClientDatabase($Client) {
    if ([IO.File]::Exists("$env:D365_ROOT\unverified")) { throw 'Test ownership refusal.' }
    [IO.File]::WriteAllText("$env:D365_ROOT\checked", $Client)
}
function Set-AosSettings($ConfigFile, $Packages, $Database) {
    '<configuration><appSettings><add key="DataAccess.Database" value="Example"/><add key="DataAccess.DbServer" value="127.0.0.1"/><add key="DataAccess.SqlUser" value="Example"/><add key="DataAccess.SqlPwd" value=""/></appSettings></configuration>' | Set-Content -LiteralPath $ConfigFile
}
'@ | Set-Content -LiteralPath "$root\scripts\local-database.ps1"
    '{"version":"10.0.49","packages":["Example"]}' | Set-Content -LiteralPath "$client\client.json"
    '<View/>' | Set-Content -LiteralPath "$view\Totals.xml"
    @'
using System;
using System.Configuration;
using System.Globalization;
using System.IO;
using System.Threading;
class Engine {
    static int Main(string[] args) {
        if (ConfigurationManager.AppSettings["DataAccess.Database"] != "Example") return 11;
        if (Array.IndexOf(args, "-metadatabinaries=" + Directory.GetParent(Environment.CurrentDirectory).FullName) < 0) return 12;
        if (!Array.Exists(args, v => v.StartsWith("-connect=") && v.Contains("Initial Catalog=Example"))) return 13;
        if (args[0] == "-syncmode=partiallist" && args[1] != "-synclist=Totals") return 14;
        if (CultureInfo.DefaultThreadCurrentCulture == null || CultureInfo.DefaultThreadCurrentCulture.UseUserOverride) return 15;
        if (Environment.CommandLine.Contains("-connect=")) return 16;
        Console.WriteLine(args[0]);
        var thread = new Thread(() => Console.WriteLine("Worker " + 0.01m.ToString()));
        thread.Start();
        thread.Join();
        Console.WriteLine("Main " + 0.01m.ToString());
        if (File.Exists("fail")) return 21;
        return 0;
    }
}
'@ | Set-Content -LiteralPath "$root\Engine.cs"
    & "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo /target:exe "/out:$bin\SyncEngine.exe" "$root\Engine.cs"
    if ($LASTEXITCODE) { throw 'Test engine build failed.' }
    $sync = "$root\scripts\sync-database.ps1"
    foreach ($mode in 'fullall', 'partiallist') {
        if ($mode -eq 'partiallist') { '<View changed="1"/>' | Set-Content -LiteralPath "$view\Totals.xml" }
        Set-Build
        & powershell.exe -NoProfile -File $sync -Client Example -Changed
        if ($LASTEXITCODE) { throw "Sync failed for $mode" }
        $result = Get-Content -LiteralPath "$run\logs\sync-$mode.log"
        foreach ($line in "-syncmode=$mode", 'Main 0.01', 'Worker 0.01') {
            if ($result -notcontains $line) { throw "Expected $line in $mode. Got $result" }
        }
    }
    & powershell.exe -NoProfile -File $sync -Client Example -Changed
    if ($LASTEXITCODE -or !(Test-Path "$root\checked")) { throw 'Skipped ownership validation.' }
    Remove-Item -LiteralPath "$run\logs\sync-fullall.log"
    Set-Build 'updated-vendor'
    & powershell.exe -NoProfile -File $sync -Client Example -Changed
    if ($LASTEXITCODE -or !(Test-Path "$run\logs\sync-fullall.log")) { throw 'A changed ISV must force a full sync.' }
    Assert-CurrentDatabase $client (Assert-CurrentBuild $client)
    $lastGood = Get-Content -LiteralPath "$run\database-ready" -Raw
    '<View changed="2"/>' | Set-Content -LiteralPath "$view\Totals.xml"
    Set-Build 'updated-vendor'
    New-Item -ItemType File -Path "$bin\fail" | Out-Null
    $failure = & powershell.exe -NoProfile -Command {
        try { & "$env:D365_ROOT\scripts\sync-database.ps1" -Client Example -Changed }
        catch { Write-Output $_.Exception.Message; exit 1 }
    }
    if (!$LASTEXITCODE -or "$failure" -notmatch 'FAILED \(21\)') { throw 'Sync failure did not reach the caller.' }
    if ($lastGood -cne (Get-Content -LiteralPath "$run\database-ready" -Raw)) { throw 'A failed sync updated the schema.' }
    if (Test-Path "$run\synchronized") { throw 'Failed sync still appears current.' }
    if (Get-ChildItem -LiteralPath $run -Filter 'sync-*.exe') { throw 'Temporary launcher still present.' }
    Remove-Item -LiteralPath "$bin\fail", "$run\logs\sync-fullall.log"
    & powershell.exe -NoProfile -File $sync -Client Example -Changed
    if ($LASTEXITCODE -or !(Test-Path "$run\logs\sync-fullall.log") -or
        [IO.File]::ReadAllText("$root\opens") -ne 'create reuse reuse reuse reuse ') {
        throw 'Retry did not synchronize the existing database in full.'
    }
    Assert-CurrentDatabase $client (Assert-CurrentBuild $client)
    [IO.File]::WriteAllText("$root\unverified",'')
    Remove-Item -LiteralPath "$client\build\needs-test"
    $failure = & powershell.exe -NoProfile -Command {
        try { & "$env:D365_ROOT\scripts\sync-database.ps1" -Client Example -Changed }
        catch { Write-Output $_.Exception.Message; exit 1 }
    }
    if (!$LASTEXITCODE -or "$failure" -notmatch 'ownership refusal' -or
        [IO.File]::Exists("$run\synchronized") -or ![IO.File]::Exists("$client\build\needs-test")) {
        throw 'Unverified ownership left stale database or test evidence.'
    }
    Write-Host 'Full and partial sync, worker culture and failure reporting passed.'
} finally {
    $env:D365_ROOT = $previous
    if ((Test-Path -LiteralPath $root) -and (Resolve-Path -LiteralPath $root).Path -eq $root) {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}
