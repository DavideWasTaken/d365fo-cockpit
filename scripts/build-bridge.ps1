# Builds the C# bridge the MCP server uses to write metadata. Once per Dynamics version.
#   .\build-bridge.ps1 -Version 10.0.45 [-Dotnet <path to dotnet.exe>]
param([Parameter(Mandatory)][string]$Version, [string]$Dotnet)
$ErrorActionPreference = 'Stop'
$root = if ($env:D365_ROOT) { $env:D365_ROOT } else { 'C:\D365' }
$bin = "$root\versions\$Version\Microsoft.Dynamics.AX.Platform.CompilerPackage"
if (-not (Test-Path "$bin\Microsoft.Dynamics.AX.Metadata.dll")) { throw "Microsoft DLLs not found in $bin." }
if (-not $Dotnet) {
    . "$PSScriptRoot\dotnet-sdk.ps1"
    $Dotnet = Find-DotnetSdk -Required
}
# Built from a copy: the npm package folder must stay clean.
$tmp = Join-Path $env:TEMP "d365fo-bridge-$Version"
robocopy "$root\tools\mcp\node_modules\d365fo-mcp\bridge\D365MetadataBridge" $tmp /MIR /NFL /NDL /NJH /NJS /NP | Out-Null
if ($LASTEXITCODE -ge 8) { throw "Copy failed (robocopy $LASTEXITCODE)." }
Push-Location $tmp
try {
    & $Dotnet build -c Release -o "$root\tools\bridge-$Version" "-p:D365BinPath=$bin" --nologo -v q
    if ($LASTEXITCODE -ne 0) { throw 'Bridge build failed.' }
} finally { Pop-Location }
