# Windows PowerShell 5.1. A local fixture writes NUnit-shaped XML without loading Dynamics or SQL.
$ErrorActionPreference = 'Stop'
$scripts = "$PSScriptRoot\..\scripts"
$saved = $env:D365_ROOT
$root = Join-Path ([IO.Path]::GetTempPath()) "cockpit-tests-$([guid]::NewGuid())"
$env:D365_ROOT = $root
$dir = "$root\clients\Example"
$bin = "$dir\run\packages\bin"
$source = "$dir\src\Metadata"
$testFolder = "$source\Demo\Demo\AxClass"
function Invoke-Tests([string]$Mode, [switch]$Fail, [switch]$Only, [switch]$Regression, [string]$ClassName='DemoTest') {
    [IO.File]::WriteAllText("$bin\mode", $Mode)
    $args = @()
    if ($Only -or $Regression) { $args += @('-Tests', $ClassName) }
    if ($Regression) { $args += '-Regression' }
    $ErrorActionPreference = 'Continue'
    $output = & powershell.exe -NoProfile -File "$root\scripts\run-tests.ps1" -Client Example @args 2>&1
    $ErrorActionPreference = 'Stop'
    if (($LASTEXITCODE -ne 0) -ne $Fail.IsPresent) { throw "Unexpected exit in $Mode. $output" }
    $summary = Get-TestSummary $dir $receipt
    if ($Fail -or $Only) {
        if ($summary -notlike 'NOT PASSED*' -or (Test-Path "$dir\build\tests.txt")) { throw "$Mode left a green result." }
    } elseif ($Mode -eq 'standalone') {
        if ($summary -notlike 'none*' -or (Test-Path "$bin\invoked")) { throw "Unreviewed standalone tests ran. $output" }
    } elseif (!$Regression -and $summary -notlike 'passed*') { throw "No valid result for $Mode. $output" }
}
try {
    New-Item -ItemType Directory -Path "$root\scripts", "$root\tools\node24", "$root\mcp", "$dir\build\projects\Demo", $bin, $testFolder | Out-Null
    Copy-Item -LiteralPath "$scripts\run-tests.ps1", "$scripts\build-state.ps1", "$scripts\SourceDigest.cs" -Destination "$root\scripts"
    Copy-Item -LiteralPath "$scripts\..\mcp\regression.mjs", "$scripts\..\mcp\lifecycle.mjs" -Destination "$root\mcp"
    $installation = if ($saved) { $saved } else { 'C:\D365' }
    $node = "$installation\tools\node24\node.exe"
    if (![IO.File]::Exists($node)) { $node = (Get-Command node.exe).Source }
    Copy-Item -LiteralPath $node -Destination "$root\tools\node24\node.exe"
    'function Open-ClientDatabase { @{Name="Demo"} }; function Set-AosSettings {}' | Set-Content "$root\scripts\local-database.ps1"
    . "$root\scripts\build-state.ps1"
    Set-Content -LiteralPath "$dir\client.json" '{"version":"10.0.1","packages":["Demo"],"taskOf":"ExampleBase","task":1234}'
    $class = '<AxClass><SourceCode><Declaration>class DemoTest extends SysTestCase {}</Declaration><Methods><Method><Name>verify</Name><Source>[SysTestMethod] public void verify() {}</Source></Method></Methods></SourceCode></AxClass>'
    Set-Content "$testFolder\DemoTest.xml" $class
    Set-Content "$testFolder\OldTest.xml" ($class -replace 'DemoTest','OldTest')
    @{ 'Demo\Demo\AxClass\OldTest.xml' = (Get-FileHash "$testFolder\OldTest.xml").Hash } | ConvertTo-Json | Set-Content "$dir\task-baseline.json"
    $workspace = @{client='ExampleBase';task=1234;status='suspended';baseline=(Get-FileHash "$dir\task-baseline.json").Hash}
    $workspace | ConvertTo-Json | Set-Content "$dir\task-state.json"
    $receipt = @{id='abc'; version='10.0.1'; packages=@('Demo'); inputs=Get-SourceInputs $source; fingerprints=@{Demo='stamp'}}
    $receipt | ConvertTo-Json -Depth 5 | Set-Content "$dir\build\validation.json"
    [IO.File]::WriteAllText("$dir\build\projects\Demo\good-build.txt", 'stamp')
    New-Item -ItemType File -Force -Path "$dir\out\Demo\bin\Dynamics.AX.Demo.dll" -Value 'fixture' | Out-Null
    foreach ($name in 'runtime-build','database-ready','synchronized') { [IO.File]::WriteAllText("$dir\run\$name",'abc') }
    Add-Type -OutputAssembly "$bin\SysTestConsole.17.0.exe" -OutputType ConsoleApplication -TypeDefinition @'
using System;
using System.IO;
class Test {
    static int Main(string[] args) {
        File.WriteAllText("invoked", "yes");
        if (args[0] != "/test:DemoTest") return 7;
        var mode = File.ReadAllText("mode");
        if (mode == "interrupt") return 2;
        var name = mode == "wrong-class" ? "Other" : "DemoTest";
        var method = mode == "wrong-method" ? "missing" : "verify";
        var test = "<test-case name='" + method + "' success='" + (mode == "failure" ? "False" : "True") + "'/>";
        if (mode == "assertion" || mode == "partial-red" || mode == "setup-error") {
            var result = mode == "setup-error" ? " result='Error'" : "";
            test = "<test-case name='DemoTest.verify' success='false' skipped='false'" + result + "><failure><message>wrong quantity</message></failure></test-case>";
        }
        var xml = "<test-results total='" + (mode == "missing" || mode == "partial-red" ? "2" : "1") + "'><test-suite name='" + name + "'>" + (mode == "empty" ? "" : test) + "</test-suite></test-results>";
        File.WriteAllText(args[1].Substring(5), mode == "malformed" ? "<broken>" : xml);
        return mode == "exit" ? 9 : mode == "assertion" ? 2 : 0;
    }
}
'@
    Invoke-Tests pass -Fail
    $workspace.status = 'active'
    $workspace | ConvertTo-Json | Set-Content "$dir\task-state.json"
    $original = [IO.File]::ReadAllBytes("$dir\task-baseline.json")
    [IO.File]::WriteAllText("$dir\task-baseline.json", '{}')
    Invoke-Tests pass -Fail
    if (Test-Path -LiteralPath "$bin\invoked") { throw 'Ran inherited tests with an invalid task baseline or state.' }
    [IO.File]::WriteAllBytes("$dir\task-baseline.json", $original)
    Invoke-Tests pass -Only -ClassName OldTest -Fail
    Invoke-Tests pass -Only -ClassName UnknownTest -Fail
    if (Test-Path -LiteralPath "$bin\invoked") { throw 'Explicit selection bypassed safe test discovery on a task.' }
    $taskConfig = [IO.File]::ReadAllText("$dir\client.json")
    Copy-Item -LiteralPath "$dir\task-baseline.json" -Destination "$dir\trial.json"
    Set-Content -LiteralPath "$dir\client.json" '{"version":"10.0.1","packages":["Demo"],"trialOf":"ExampleBase"}'
    Invoke-Tests pass -Only -ClassName OldTest -Fail
    if (Test-Path -LiteralPath "$bin\invoked") { throw 'Explicit selection bypassed trial test discovery.' }
    Set-Content -LiteralPath "$dir\client.json" '{"version":"10.0.1","packages":["Demo"],"trialOf":"ExampleBase","trialBaseline":"changed"}'
    Invoke-Tests pass -Fail
    if (Test-Path -LiteralPath "$bin\invoked") { throw 'Modified trial baseline authorized tests.' }
    Set-Content -LiteralPath "$dir\client.json" '{"version":"10.0.1","packages":["Demo"]}'
    Invoke-Tests standalone
    Invoke-Tests pass -Only -ClassName MissingTest -Fail
    if (Test-Path -LiteralPath "$bin\invoked") { throw 'An unknown local test was dispatched.' }
    Set-Content -LiteralPath "$dir\client.json" '{"version":"10.0.1","packages":["Demo"],"tfvc":{"branch":"$/Example/Main"}}'
    @'
function Connect-Tfvc { $script:maps = @{source="$clientDir\src\Metadata"} }
function Assert-Workspace {}
function Invoke-Tf { $script:tfOutput = @('$/Example/Main/Metadata/Other/Other/AxClass/OldTest.xml','$/Example/Main/Metadata/Demo/Demo/AxClass/DemoTest.xml') }
'@ | Set-Content -LiteralPath "$root\scripts\azure-devops.ps1"
    Invoke-Tests pass -Only -ClassName OldTest -Fail
    if (Test-Path -LiteralPath "$bin\invoked") { throw 'A matching class name in another package authorized a client test.' }
    Invoke-Tests pass -Only
    Invoke-Tests pass
    [IO.File]::WriteAllText("$dir\client.json", $taskConfig)
    foreach ($outcome in 'failure','interrupt','malformed','empty','wrong-class','wrong-method','missing','exit') {
        Invoke-Tests pass
        Invoke-Tests $outcome -Fail
    }
    Invoke-Tests pass
    Invoke-Tests pass -Only
    Invoke-Tests pass -Regression -Fail
    $approved = @{test='DemoTest'; model='Demo'; package='Demo'; digest=(Get-FileHash "$testFolder\DemoTest.xml").Hash.ToLowerInvariant()}
    ConvertTo-Json -InputObject @($approved) | Set-Content "$dir\regressions.json"
    Invoke-Tests pass -Regression
    if ((Get-TestSummary $dir $receipt) -notlike 'NOT PASSED*') { throw 'Regression alone certified the full run.' }
    Invoke-Tests pass
    Invoke-Tests pass -Regression
    if ((Get-TestSummary $dir $receipt) -notlike 'passed*') { throw 'Regression success lost a valid full result.' }
    if ((Get-RegressionSummary $dir $receipt) -notlike 'Approved regressions passed*') { throw 'Current approved tests were not reported.' }
    $pass = [IO.File]::ReadAllText("$dir\build\regression-results.json") | ConvertFrom-Json
    if ($pass.methods[0].method -ne 'verify' -or $pass.methods[0].status -ne 'passed') { throw 'Missing green method evidence.' }
    $pass.PSObject.Properties.Remove('dependenciesChecked')
    Save-BuildRecord "$dir\build\regression-results.json" $pass
    if ((Get-RegressionSummary $dir $receipt) -notlike 'NOT PASSED*') { throw 'Accepted an unchecked historical receipt.' }
    $pass | Add-Member -NotePropertyName dependenciesChecked -NotePropertyValue 'false'
    Save-BuildRecord "$dir\build\regression-results.json" $pass
    if ((Get-RegressionSummary $dir $receipt) -notlike 'NOT PASSED*') { throw 'Accepted a malformed dependency check.' }
    $wrong = @{ id='other';status='passed';tests=@('DemoTest');registry=(Get-FileHash "$dir\regressions.json").Hash;dependenciesChecked=$true }
    Save-BuildRecord "$dir\build\regression-results.json" $wrong
    if ((Get-RegressionSummary $dir $receipt) -notlike 'NOT PASSED*') { throw 'Accepted regression from a different build.' }
    $wrong.id = $receipt.id
    $wrong.tests = @('OldTest')
    Save-BuildRecord "$dir\build\regression-results.json" $wrong
    if ((Get-RegressionSummary $dir $receipt) -notlike 'NOT PASSED*') { throw 'Accepted a different test.' }
    Invoke-Tests failure -Regression -Fail
    if (Test-Path "$dir\build\regression-results.json") { throw 'A stale pass or unverified failure survived.' }
    Invoke-Tests assertion -Regression -Fail
    $failure = [IO.File]::ReadAllText("$dir\build\regression-results.json") | ConvertFrom-Json
    if ($failure.status -ne 'failed' -or $failure.id -ne $receipt.id -or $failure.tests[0] -ne 'DemoTest') { throw 'Missing red test evidence.' }
    if ($failure.methods[0].method -ne 'verify' -or $failure.methods[0].status -ne 'failed') { throw 'Missing red method evidence.' }
    foreach ($mode in 'partial-red','setup-error') {
        Invoke-Tests $mode -Regression -Fail
        if (Test-Path "$dir\build\regression-results.json") { throw "Accepted unsafe baseline $mode." }
    }
    Invoke-Tests interrupt -Regression -Fail
    if (Test-Path "$dir\build\regression-results.json") { throw 'Interruption reused the previous failure.' }
    Invoke-Tests pass
    $receipt.id = 'different'
    if ((Get-TestSummary $dir $receipt) -notlike 'NOT PASSED*') { throw 'Reused results across builds.' }
    $approved.digest='obsolete'
    ConvertTo-Json -InputObject @($approved) | Set-Content "$dir\regressions.json"
    Invoke-Tests pass -Fail
    # Simulate fresh builds. Reject a modified fixture before starting the test console.
    function Set-CurrentBuild {
        $receipt.id = [guid]::NewGuid().ToString()
        $receipt.inputs = Get-SourceInputs $source
        Save-BuildRecord "$dir\build\validation.json" $receipt
        foreach ($name in 'runtime-build','synchronized') { [IO.File]::WriteAllText("$dir\run\$name",$receipt.id) }
    }
    Set-Content "$testFolder\DemoTest.xml" ($class.Replace('verify() {}','verify() { DemoFixture::setup(); Production::run(); }'))
    Set-Content "$testFolder\DemoFixture.xml" '<AxClass><SourceCode><Declaration>class DemoFixture { LocalSeed data; }</Declaration></SourceCode></AxClass>'
    Set-Content "$testFolder\LocalSeed.xml" '<AxClass><SourceCode><Declaration>class LocalSeed {}</Declaration></SourceCode></AxClass>'
    Set-Content "$testFolder\Production.xml" '<AxClass><SourceCode><Declaration>class Production {}</Declaration></SourceCode></AxClass>'
    $approved.digest = (Get-FileHash "$testFolder\DemoTest.xml").Hash.ToLowerInvariant()
    $approved.objects = @('Production')
    ConvertTo-Json -Depth 5 -InputObject @($approved) | Set-Content "$dir\regressions.json"
    Set-CurrentBuild
    Remove-Item -LiteralPath "$bin\invoked"
    Invoke-Tests pass -Fail
    if (Test-Path "$bin\invoked") { throw 'A legacy entry trusted a new dependency.' }
    $approved.dependencies = @{}
    foreach ($helper in 'DemoFixture','LocalSeed') {
        $approved.dependencies["Demo/Demo/AxClass/$helper.xml"] = (Get-FileHash "$testFolder\$helper.xml").Hash.ToLowerInvariant()
    }
    ConvertTo-Json -Depth 5 -InputObject @($approved) | Set-Content "$dir\regressions.json"
    Add-Content "$testFolder\Production.xml" ' '
    Set-CurrentBuild
    Invoke-Tests pass
    Invoke-Tests pass -Regression
    Remove-Item -LiteralPath "$bin\invoked"
    Add-Content "$testFolder\LocalSeed.xml" ' '
    Set-CurrentBuild
    Invoke-Tests pass -Fail
    Invoke-Tests pass -Only -Fail
    Invoke-Tests pass -Regression -Fail
    if (Test-Path "$bin\invoked") { throw 'Ran a reviewed test with a modified transitive dependency.' }
    Remove-Item -LiteralPath "$testFolder\DemoFixture.xml"
    Set-CurrentBuild
    Invoke-Tests pass -Regression -Fail
    if (Test-Path "$bin\invoked") { throw 'Ran a reviewed test with a missing fixture.' }
    Write-Host 'SysTest failure, partial, recovery, task isolation, build identity and helper approval checks passed.'
} finally {
    $env:D365_ROOT = $saved
    if ((Resolve-Path -LiteralPath $root).Path -eq $root) { Remove-Item -LiteralPath $root -Recurse -Force }
}
