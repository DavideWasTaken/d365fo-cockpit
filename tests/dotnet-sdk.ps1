# Run with Windows PowerShell 5.1. All Dynamics files and dotnet hosts are fixtures.
$ErrorActionPreference = 'Stop'
$scripts = Join-Path $PSScriptRoot '..\scripts'
$temp = Join-Path ([IO.Path]::GetTempPath()) "cockpit-sdk-$([guid]::NewGuid())"
$before = $env:D365_ROOT, $env:DOTNET_ROOT, $env:PATH, $env:TEMP
$failures = @()
function Test-SdkCheck([string]$Name, [bool]$Passed) {
    if (-not $Passed) { $script:failures += $Name }
}
function Get-SdkStatus {
    (& "$scripts\check-setup.ps1" 6>&1 | Where-Object { "$_" -match '\.NET SDK' }) -join ' '
}

New-Item -ItemType Directory -Path $temp | Out-Null
try {
    $env:D365_ROOT = $env:TEMP = $temp
    $env:DOTNET_ROOT = "$temp\portable sdk"
    $env:PATH = "$temp\bin;$env:SystemRoot\System32"
    $version = "$temp\versions\10.0.99"
    $bridge = "$temp\tools\bridge-10.0.99\D365MetadataBridge.exe"
    New-Item -ItemType Directory -Path "$temp\bin", $env:DOTNET_ROOT, "$temp\tools\mcp\node_modules\d365fo-mcp\bridge\D365MetadataBridge" | Out-Null
    foreach ($package in 'Platform.CompilerPackage', 'Platform.DevALM.BuildXpp', 'Application1.DevALM.BuildXpp', 'Application2.DevALM.BuildXpp', 'ApplicationSuite.DevALM.BuildXpp') {
        $id = "Microsoft.Dynamics.AX.$package"
        New-Item -ItemType File -Force -Path "$version\$id\$id.nuspec" | Out-Null
    }
    New-Item -ItemType File -Force -Path $bridge, "$version\standard-complete", "$version\Microsoft.Dynamics.AX.Platform.CompilerPackage\Microsoft.Dynamics.AX.Metadata.dll" | Out-Null
    Add-Type -OutputAssembly "$temp\bin\dotnet.exe" -OutputType ConsoleApplication -TypeDefinition @'
using System;
using System.IO;
class TestHost {
    static int Main(string[] args) {
        string host = AppDomain.CurrentDomain.BaseDirectory;
        if (args[0] == "--list-sdks") {
            Console.Write(File.ReadAllText(Path.Combine(host, "sdks.txt")));
            if (File.Exists(Path.Combine(host, "broken"))) return 1;
        }
        else if (args[0] == "build") File.WriteAllText(Path.Combine(host, "used.txt"), host);
        else return 1;
        return 0;
    }
}
'@
    Set-Content "$temp\bin\sdks.txt" '7.0.100 [old]'
    Test-SdkCheck 'Existing bridges do not imply an SDK is installed' ((Get-SdkStatus) -match '^\s*-\s+\.NET SDK')
    Remove-Item -LiteralPath $bridge
    Test-SdkCheck 'SDK 7 cannot build a missing bridge' ((Get-SdkStatus) -match 'MISSING\s+\.NET SDK')
    $message = ''
    try { & "$scripts\add-version.ps1" -Version 10.0.99 -From $temp -NoRuntime 6>$null }
    catch { $message = $_.Exception.Message }
    Test-SdkCheck 'Old SDK rejected before building' ($message -match '\.NET SDK 8' -and -not (Test-Path "$temp\bin\used.txt"))
    Set-Content "$temp\bin\sdks.txt" '9.0.100 [broken]'
    New-Item -ItemType File -Path "$temp\bin\broken" | Out-Null
    Test-SdkCheck 'Nonzero SDK probe is rejected' ((Get-SdkStatus) -match 'MISSING\s+\.NET SDK')
    Remove-Item -LiteralPath "$temp\bin\broken"
    Set-Content "$temp\bin\sdks.txt" '7.0.100 [old]'

    Copy-Item -LiteralPath "$temp\bin\dotnet.exe" -Destination $env:DOTNET_ROOT
    Set-Content "$env:DOTNET_ROOT\sdks.txt" '8.0.100 [portable]'
    Test-SdkCheck 'Portable SDK is detected' ((Get-SdkStatus) -match 'ok\s+\.NET SDK')
    & "$scripts\add-version.ps1" -Version 10.0.99 -From $temp -NoRuntime 6>$null
    Test-SdkCheck 'Build uses the portable SDK' (Test-Path "$env:DOTNET_ROOT\used.txt")
    Remove-Item -LiteralPath "$env:DOTNET_ROOT\used.txt" -ErrorAction SilentlyContinue
    Clear-Content -LiteralPath "$temp\bin\sdks.txt"
    & "$scripts\build-bridge.ps1" -Version 10.0.99
    Test-SdkCheck 'Direct bridge build skips runtime-only host' (Test-Path "$env:DOTNET_ROOT\used.txt")
    Remove-Item -LiteralPath "$temp\bin\used.txt" -ErrorAction SilentlyContinue
    Set-Content "$temp\bin\sdks.txt" '7.0.100 [old]', '10.0.100 [new]'
    & "$scripts\add-version.ps1" -Version 10.0.99 -From $temp -NoRuntime 6>$null
    Test-SdkCheck 'Usable PATH host takes priority' (Test-Path "$temp\bin\used.txt")
    $env:PATH = "$env:SystemRoot\System32"
    Test-SdkCheck 'DOTNET_ROOT works without dotnet in PATH' ((Get-SdkStatus) -match 'ok\s+\.NET SDK')
    if ($failures) { throw ($failures -join ', ') }
    Write-Host 'SDK checks passed'
} finally {
    $env:D365_ROOT, $env:DOTNET_ROOT, $env:PATH, $env:TEMP = $before
    if ((Resolve-Path -LiteralPath $temp).Path -eq $temp) { Remove-Item -LiteralPath $temp -Recurse -Force }
}
