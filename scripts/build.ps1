# Builds the X++ packages of a client locally. No Azure DevOps, no database.
#   .\build.ps1 -Client Contoso                       every package in client.json, in order
#   .\build.ps1 -Client Contoso -Packages ContosoExt  only the given ones
param([Parameter(Mandatory)][string]$Client, [string[]]$Packages)
$ErrorActionPreference = 'Stop'
$root = if ($env:D365_ROOT) { $env:D365_ROOT } else { 'C:\D365' }
$clientDir = "$root\clients\$Client"
$cfg = Get-Content "$clientDir\client.json" -Raw | ConvertFrom-Json
if (-not $Packages) { $Packages = $cfg.packages }
$refs = "$root\versions\$($cfg.version)"
$source = "$clientDir\src\Metadata"
$meta = "$clientDir\build\source"
$out = "$clientDir\out"
$compiler = "$refs\Microsoft.Dynamics.AX.Platform.CompilerPackage"
if (-not (Test-Path "$compiler\xppc.exe")) { throw "Compiler not found in $refs." }
$vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
$msbuild = & $vswhere -products * -requires Microsoft.Component.MSBuild -find 'MSBuild\Current\Bin\MSBuild.exe' | Select-Object -First 1
if (-not $msbuild) { throw 'MSBuild not found.' }

# ReferenceFolder goes through the environment: on /p: MSBuild would misread the semicolons.
$env:ReferenceFolder = (@('Platform', 'Application1', 'Application2', 'ApplicationSuite' |
    ForEach-Object { "$refs\Microsoft.Dynamics.AX.$_.DevALM.BuildXpp\ref\net40" }) + $meta + $out) -join ';'

# The compiler writes XppMetadata next to the source, so it works on a copy and the TFVC folder stays clean.
robocopy $source $meta /MIR /XD XppMetadata '$tf' /MT:8 /NFL /NDL /NJH /NJS /NP | Out-Null
if ($LASTEXITCODE -ge 8) { throw "Source copy failed (robocopy $LASTEXITCODE)." }

foreach ($p in $Packages) {
    $descriptor = Get-ChildItem "$meta\$p\Descriptor\*.xml" -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $descriptor) { throw "Descriptor of $p not found in $source\$p\Descriptor." }
    $model = ([xml](Get-Content $descriptor.FullName -Raw)).AxModelInfo.Name
    $dir = "$clientDir\build\projects\$p"
    New-Item -ItemType Directory -Force $dir | Out-Null
    @"
<?xml version="1.0" encoding="utf-8"?>
<Project ToolsVersion="14.0" DefaultTargets="Build" xmlns="http://schemas.microsoft.com/developer/msbuild/2003">
  <PropertyGroup>
    <Configuration>Debug</Configuration>
    <Platform>AnyCPU</Platform>
    <SchemaVersion>2.0</SchemaVersion>
    <Model>$model</Model>
    <TargetFrameworkVersion>v4.5.2</TargetFrameworkVersion>
    <OutputPath>bin</OutputPath>
    <DBSyncInBuild>False</DBSyncInBuild>
    <DeployOnlineReports>False</DeployOnlineReports>
    <Name>$p</Name>
    <RootNamespace>$p</RootNamespace>
  </PropertyGroup>
  <Import Project="`$(MSBuildBinPath)\Microsoft.Common.targets" />
  <Import Project="`$(BuildTasksDirectory)\Microsoft.Dynamics.Framework.Tools.BuildTasks.17.0.targets" />
</Project>
"@ | Out-File "$dir\$p.rnrproj" -Encoding utf8

    $start = Get-Date
    & $msbuild "$dir\$p.rnrproj" /nologo /v:m `
        "/p:BuildTasksDirectory=$compiler\DevAlm" "/p:MetadataDirectory=$meta" "/p:FrameworkDirectory=$compiler" `
        "/p:ReferencePath=$compiler" "/p:OutputDirectory=$out" "/p:CompilerMetadata=$out" > "$dir\build.txt"
    $code = $LASTEXITCODE
    $seconds = [int]((Get-Date) - $start).TotalSeconds
    if ($code -ne 0) {
        Write-Host "$Client / $p : FAILED after $seconds s. Details in $dir"
        Get-Content "$dir\Dynamics.AX.$p.xppc.log" -ErrorAction SilentlyContinue | Where-Object { $_ -match 'Error' } | Select-Object -First 30
        exit 1
    }
    Write-Host "$Client / $p : ok, $seconds s (version $($cfg.version))"
}
