# Windows PowerShell 5.1. The build tool and the preparation steps run against a temporary fixture.
$ErrorActionPreference = 'Stop'
$fixture = Join-Path ([IO.Path]::GetTempPath()) "cockpit-progress-$([guid]::NewGuid())"
$before = $env:D365_ROOT, ${env:ProgramFiles(x86)}
$client = "$fixture\clients\Example"
$version = "$fixture\versions\10.0.1"
$scripts = "$PSScriptRoot\..\scripts"
New-Item -ItemType Directory -Path $fixture | Out-Null
try {
    $env:D365_ROOT = ${env:ProgramFiles(x86)} = $fixture
    $installer = "$fixture\Microsoft Visual Studio\Installer"
    New-Item -ItemType Directory -Path $installer, "$client\build", "$fixture\scripts" | Out-Null
    New-Item -ItemType File -Force -Path "$version\Microsoft.Dynamics.AX.Platform.CompilerPackage\xppc.exe" | Out-Null
    Set-Content -LiteralPath "$client\client.json" '{"version":"10.0.1","packages":["Base","Shop","Shipping"]}'
    foreach ($name in 'Base', 'Shop', 'Shipping') {
        $folder = "$client\src\Metadata\$name\Descriptor"
        New-Item -ItemType Directory -Path $folder | Out-Null
        Set-Content -LiteralPath "$folder\Model.xml" "<AxModelInfo><Name>$name</Name></AxModelInfo>"
    }

    # vswhere points to itself. As MSBuild it checks the metadata before compiling.
    Add-Type -OutputAssembly "$installer\vswhere.exe" -OutputType ConsoleApplication -TypeDefinition @'
using System;
using System.IO;
class FakeBuild {
    static void Main(string[] args) {
        if (args[0] == "-products") Console.WriteLine(typeof(FakeBuild).Assembly.Location);
        const string prefix = "/p:CompilerMetadata=";
        foreach (var arg in args) {
            if (!arg.StartsWith(prefix)) continue;
            var source = Path.Combine(Environment.GetEnvironmentVariable("D365_ROOT"), @"versions\10.0.1\runtime\StaticMetadata");
            if (Directory.Exists(source) && !File.Exists(Path.Combine(arg.Substring(prefix.Length), @"StaticMetadata\AxView.md")))
                Environment.Exit(1);
            var package = Path.GetFileNameWithoutExtension(args[0]);
            var output = Path.Combine(arg.Substring(prefix.Length), package, "bin");
            Directory.CreateDirectory(output);
            File.WriteAllText(Path.Combine(output, "Dynamics.AX." + package + ".dll"), "fixture");
        }
    }
}
'@
    & powershell.exe -NoProfile -File "$scripts\build.ps1" -Client Example -Packages Base | Out-Null
    if ($LASTEXITCODE) { throw 'Fixture build failed.' }
    $runtimeMetadata = "$version\runtime\StaticMetadata"
    $compiledMetadata = "$client\out\StaticMetadata"
    if (Test-Path -LiteralPath $compiledMetadata) { throw 'Unexpected metadata without a runtime.' }
    New-Item -ItemType Directory -Path $runtimeMetadata | Out-Null
    $types = 'AxView', 'AxTable', 'AxEnum', 'AxEdt', 'AxClass'
    foreach ($type in $types + 'Unrelated') { Set-Content -LiteralPath "$runtimeMetadata\$type.md" "runtime $type" }
    $build = & powershell.exe -NoProfile -File "$scripts\build.ps1" -Client Example -Changed
    if ($LASTEXITCODE) { throw "AxView.md missing at compile time. $build" }
    foreach ($type in $types) {
        if ((Get-Content -LiteralPath "$compiledMetadata\$type.md") -ne "runtime $type") { throw "Missing $type metadata." }
    }
    if (Test-Path -LiteralPath "$compiledMetadata\Unrelated.md") { throw 'Copied unrelated metadata.' }
    if ($LASTEXITCODE -or "$build" -notmatch '\[Package 1/2\] Compiling Shop .*Shop : ok.*\[Package 2/2\] Compiling Shipping .*Shipping : ok') {
        throw "Expected progress before each changed package only. $build"
    }
    $unchanged = & powershell.exe -NoProfile -File "$scripts\build.ps1" -Client Example -Changed
    if ($LASTEXITCODE -or "$unchanged" -match '\[Package ' -or "$unchanged" -notmatch 'nothing changed') { throw "Unexpected rebuild. $unchanged" }

    $receipt = Get-Content -Raw -LiteralPath "$client\build\validation.json" | ConvertFrom-Json
    Remove-Item -LiteralPath "$client\out\Shop\bin\Dynamics.AX.Shop.dll"
    . "$scripts\build-state.ps1"
    try { Assert-CurrentBuild $client; throw 'Missing output treated as a successful build.' }
    catch { if ($_.Exception.Message -notmatch 'green build') { throw } }
    $repair = & powershell.exe -NoProfile -File "$scripts\build.ps1" -Client Example -Changed
    if ($LASTEXITCODE -or "$repair" -notmatch '\[Package 1/1\] Compiling Shop') { throw "Missing output was not restored. $repair" }
    if ((Assert-CurrentBuild $client).id -eq $receipt.id) { throw 'Output repair did not invalidate tests.' }
    $sameTime = "$client\src\Metadata\Shop\Descriptor\Model.xml"
    $time = [IO.File]::GetLastWriteTimeUtc($sameTime)
    [IO.File]::WriteAllText($sameTime, ([IO.File]::ReadAllText($sameTime) -replace 'Shop', 'Test'))
    [IO.File]::SetLastWriteTimeUtc($sameTime, $time)
    $changed = & powershell.exe -NoProfile -File "$scripts\build.ps1" -Client Example -Changed
    if ($LASTEXITCODE -or "$changed" -notmatch 'Compiling Shop' -or
        [IO.File]::ReadAllText("$client\build\source\Shop\Descriptor\Model.xml") -notmatch 'Test') { throw "Same-time edit missed. $changed" }

    Set-Content -LiteralPath "$compiledMetadata\AxEnum.md" 'existing'
    Remove-Item -LiteralPath "$compiledMetadata\AxView.md"
    & powershell.exe -NoProfile -File "$scripts\build.ps1" -Client Example -Packages Shop | Out-Null
    if ($LASTEXITCODE -or (Get-Content -LiteralPath "$compiledMetadata\AxEnum.md") -ne 'existing') { throw 'Existing metadata was replaced or missing files were not restored.' }
    if ((Get-Content -LiteralPath "$runtimeMetadata\AxEnum.md") -ne 'runtime AxEnum') { throw 'Shared runtime changed.' }

    $redirect = "$fixture\Redirected"
    New-Item -ItemType Directory -Path $redirect | Out-Null
    foreach ($path in "$compiledMetadata\AxView.md", $compiledMetadata, "$client\out") {
        Rename-Item -LiteralPath $path -NewName ((Split-Path -Leaf $path) + '.saved')
        New-Item -ItemType Junction -Path $path -Value $redirect | Out-Null
        try {
            try { & "$scripts\build.ps1" -Client Example -Packages Shop 6>$null; throw 'Accepted a redirected path.' }
            catch { if ($_.Exception.Message -notmatch 'Unexpected link') { throw } }
        } finally {
            [IO.Directory]::Delete($path)
        }
    }
    if (Get-ChildItem -LiteralPath $redirect -Force) { throw 'Wrote through a redirected path.' }

    Copy-Item -LiteralPath "$scripts\prepare-client.ps1" -Destination "$fixture\scripts"
    foreach ($name in 'build', 'prepare-runtime', 'sync-database', 'prepare-mcp', 'prepare-references', 'run-tests') {
        Set-Content -LiteralPath "$fixture\scripts\$name.ps1" 'Write-Host "$($MyInvocation.MyCommand.Name) $args"'
    }
    function Assert-Preparation([string[]]$Expected) {
        $report = & powershell.exe -NoProfile -File "$fixture\scripts\prepare-client.ps1" -Client Example
        $count = $Expected.Count
        if ($LASTEXITCODE -or $report[-1] -ne 'Example : ready') { throw "Preparation failed. $report" }
        if (("$report" -match 'no runtime') -ne ($count -eq 3)) { throw "Wrong runtime status. $report" }
        $rows = @($report -notmatch 'no runtime|Example : ready')
        if ($rows.Count -ne 2 * $count) { throw "Expected $count steps. $report" }
        for ($i = 0; $i -lt $count; $i++) {
            $step = $Expected[$i]
            $command = "$step.ps1 -Client Example"
            if ($step -in 'build', 'sync-database') { $command += ' -Changed' }
            if ($rows[2*$i] -notmatch "^\[Phase $($i+1)/$count\] .+ \($($count-$i-1) remaining\)$" -or $rows[2*$i+1] -ne $command) {
                throw "Unexpected progress or arguments for $step. $report"
            }
        }
    }
    Assert-Preparation 'build', 'prepare-mcp', 'prepare-references'
    New-Item -ItemType File -Force -Path "$version\runtime\bin\SyncEngine.exe" | Out-Null
    Assert-Preparation 'build', 'prepare-runtime', 'sync-database', 'prepare-mcp', 'prepare-references', 'run-tests'
    Write-Host 'Build and preparation progress checks passed.'
} finally {
    $env:D365_ROOT, ${env:ProgramFiles(x86)} = $before
    if ((Resolve-Path -LiteralPath $fixture).Path -eq $fixture) { Remove-Item -LiteralPath $fixture -Recurse -Force }
}
