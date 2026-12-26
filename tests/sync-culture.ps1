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
    # Never connect to a real SQL instance in this test.
    @'
function Open-ClientDatabase($Client, $Version, [switch]$New) {
    [pscustomobject]@{ Name = 'Example'; Login = 'Example'; Password = '' }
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
        & powershell.exe -NoProfile -File $sync -Client Example -Changed
        if ($LASTEXITCODE) { throw "Sync failed for $mode" }
        $result = Get-Content -LiteralPath "$run\logs\sync-$mode.log"
        foreach ($line in "-syncmode=$mode", 'Main 0.01', 'Worker 0.01') {
            if ($result -notcontains $line) { throw "Expected $line in $mode. Got $result" }
        }
    }
    $lastGood = Get-Content -LiteralPath "$run\database-ready" -Raw
    '<View changed="2"/>' | Set-Content -LiteralPath "$view\Totals.xml"
    New-Item -ItemType File -Path "$bin\fail" | Out-Null
    $failure = & powershell.exe -NoProfile -Command {
        try { & "$env:D365_ROOT\scripts\sync-database.ps1" -Client Example -Changed }
        catch { Write-Output $_.Exception.Message; exit 1 }
    }
    if (!$LASTEXITCODE -or "$failure" -notmatch 'FAILED \(21\)') { throw 'Sync failure did not reach the caller.' }
    if ($lastGood -cne (Get-Content -LiteralPath "$run\database-ready" -Raw)) { throw 'A failed sync updated the schema.' }
    if (Get-ChildItem -LiteralPath $run -Filter 'sync-*.exe') { throw 'Temporary launcher still present.' }
    Write-Host 'Full and partial sync, worker culture and failure reporting passed.'
} finally {
    $env:D365_ROOT = $previous
    if ((Test-Path -LiteralPath $root) -and (Resolve-Path -LiteralPath $root).Path -eq $root) {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}
