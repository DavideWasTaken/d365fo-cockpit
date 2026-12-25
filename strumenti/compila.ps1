# Compila i package X++ di un cliente in locale. Non contatta Azure DevOps e non usa database.
#   .\compila.ps1 -Cliente Rossi                     tutti i package di cliente.json, in ordine
#   .\compila.ps1 -Cliente Rossi -Moduli RossiExt    solo quelli indicati
param([Parameter(Mandatory)][string]$Cliente, [string[]]$Moduli)
$ErrorActionPreference = 'Stop'
$base = if ($env:D365_ROOT) { $env:D365_ROOT } else { 'C:\D365' }
$dirCliente = "$base\clienti\$Cliente"
$cfg = Get-Content "$dirCliente\cliente.json" -Raw | ConvertFrom-Json
if (-not $Moduli) { $Moduli = $cfg.moduli }
$rif = "$base\versioni\$($cfg.versione)"
$sorgenti = "$dirCliente\src\Metadata"
$meta = "$dirCliente\build\sorgenti"
$out = "$dirCliente\out"
$cmp = "$rif\Microsoft.Dynamics.AX.Platform.CompilerPackage"
if (-not (Test-Path "$cmp\xppc.exe")) { throw "Compilatore assente in $rif." }
$vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
$msbuild = & $vswhere -products * -requires Microsoft.Component.MSBuild -find 'MSBuild\Current\Bin\MSBuild.exe' | Select-Object -First 1
if (-not $msbuild) { throw 'MSBuild non trovato.' }

# ReferenceFolder passa come variabile d'ambiente: su /p: il punto e virgola verrebbe interpretato male.
$env:ReferenceFolder = (@('Platform', 'Application1', 'Application2', 'ApplicationSuite' |
    ForEach-Object { "$rif\Microsoft.Dynamics.AX.$_.DevALM.BuildXpp\ref\net40" }) + $meta + $out) -join ';'

# Il compilatore scrive XppMetadata accanto ai sorgenti: si lavora su una copia per non sporcare la cartella TFVC.
robocopy $sorgenti $meta /MIR /XD XppMetadata '$tf' /MT:8 /NFL /NDL /NJH /NJS /NP | Out-Null
if ($LASTEXITCODE -ge 8) { throw "Copia dei sorgenti non riuscita (robocopy $LASTEXITCODE)." }

foreach ($m in $Moduli) {
    $descriptor = Get-ChildItem "$meta\$m\Descriptor\*.xml" -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $descriptor) { throw "Descriptor di $m non trovato in $sorgenti\$m\Descriptor." }
    $modello = ([xml](Get-Content $descriptor.FullName -Raw)).AxModelInfo.Name
    $dir = "$dirCliente\build\progetti\$m"
    New-Item -ItemType Directory -Force $dir | Out-Null
    @"
<?xml version="1.0" encoding="utf-8"?>
<Project ToolsVersion="14.0" DefaultTargets="Build" xmlns="http://schemas.microsoft.com/developer/msbuild/2003">
  <PropertyGroup>
    <Configuration>Debug</Configuration>
    <Platform>AnyCPU</Platform>
    <SchemaVersion>2.0</SchemaVersion>
    <Model>$modello</Model>
    <TargetFrameworkVersion>v4.5.2</TargetFrameworkVersion>
    <OutputPath>bin</OutputPath>
    <DBSyncInBuild>False</DBSyncInBuild>
    <DeployOnlineReports>False</DeployOnlineReports>
    <Name>$m</Name>
    <RootNamespace>$m</RootNamespace>
  </PropertyGroup>
  <Import Project="`$(MSBuildBinPath)\Microsoft.Common.targets" />
  <Import Project="`$(BuildTasksDirectory)\Microsoft.Dynamics.Framework.Tools.BuildTasks.17.0.targets" />
</Project>
"@ | Out-File "$dir\$m.rnrproj" -Encoding utf8

    $inizio = Get-Date
    & $msbuild "$dir\$m.rnrproj" /nologo /v:m `
        "/p:BuildTasksDirectory=$cmp\DevAlm" "/p:MetadataDirectory=$meta" "/p:FrameworkDirectory=$cmp" `
        "/p:ReferencePath=$cmp" "/p:OutputDirectory=$out" "/p:CompilerMetadata=$out" > "$dir\build.txt"
    $esito = $LASTEXITCODE
    $durata = [int]((Get-Date) - $inizio).TotalSeconds
    if ($esito -ne 0) {
        Write-Host "$Cliente / $m : ERRORE dopo $durata s. Dettagli in $dir"
        Get-Content "$dir\Dynamics.AX.$m.xppc.log" -ErrorAction SilentlyContinue | Where-Object { $_ -match 'Error' } | Select-Object -First 30
        exit 1
    }
    Write-Host "$Cliente / $m : ok, $durata s (versione $($cfg.versione))"
}
