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

    # vswhere points to itself. As MSBuild it only needs to return success.
    Add-Type -OutputAssembly "$installer\vswhere.exe" -OutputType ConsoleApplication -TypeDefinition @'
class FakeBuild {
    static void Main(string[] args) {
        if (args[0] == "-products") System.Console.WriteLine(typeof(FakeBuild).Assembly.Location);
    }
}
'@
    & powershell.exe -NoProfile -File "$scripts\build.ps1" -Client Example -Packages Base | Out-Null
    if ($LASTEXITCODE) { throw 'Fixture build failed.' }
    $build = & powershell.exe -NoProfile -File "$scripts\build.ps1" -Client Example -Changed
    if ($LASTEXITCODE -or "$build" -notmatch '\[Package 1/2\] Compiling Shop .*Shop : ok.*\[Package 2/2\] Compiling Shipping .*Shipping : ok') {
        throw "Expected progress before each changed package only. $build"
    }
    $unchanged = & powershell.exe -NoProfile -File "$scripts\build.ps1" -Client Example -Changed
    if ($LASTEXITCODE -or "$unchanged" -match '\[Package ' -or "$unchanged" -notmatch 'nothing changed') { throw "Unexpected rebuild. $unchanged" }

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
