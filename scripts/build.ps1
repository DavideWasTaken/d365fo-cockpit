# Builds the X++ packages of a client locally. No Azure DevOps, no database.
#   .\build.ps1 -Client Contoso                       every package in client.json, in order
#   .\build.ps1 -Client Contoso -Changed              only what changed since its last good build, plus what follows it
#   .\build.ps1 -Client Contoso -Packages ContosoExt  only the given ones
param([Parameter(Mandatory)][string]$Client, [string[]]$Packages, [switch]$Changed)
$ErrorActionPreference = 'Stop'
$buildStart = Get-Date
$root = if ($env:D365_ROOT) { $env:D365_ROOT } else { 'C:\D365' }
$clientDir = "$root\clients\$Client"
$cfg = Get-Content "$clientDir\client.json" -Raw | ConvertFrom-Json
$complete = -not $Packages
if ($complete) { $Packages = $cfg.packages } else { $Packages = @($Packages -split ',') }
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
robocopy $source $meta /MIR /XD XppMetadata '$tf' /XF '*.backup-*' /MT:8 /NFL /NDL /NJH /NJS /NP | Out-Null
if ($LASTEXITCODE -ge 8) { throw "Source copy failed (robocopy $LASTEXITCODE)." }

# Fingerprint of each package: its own files plus those of every package before it, because it may depend on them.
$fingerprint = @{}
$sha = [Security.Cryptography.SHA256]::Create()
$previous = $cfg.version
foreach ($p in $cfg.packages) {
    $files = Get-ChildItem "$meta\$p" -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $_.FullName -notmatch '\\XppMetadata\\' } |
        ForEach-Object { "$($_.FullName)|$($_.Length)|$($_.LastWriteTimeUtc.Ticks)" }
    $bytes = [Text.Encoding]::UTF8.GetBytes($previous + ($files -join "`n"))
    $previous = $fingerprint[$p] = [BitConverter]::ToString($sha.ComputeHash($bytes))
}
if ($Changed) {
    $Packages = @($Packages | Where-Object {
        $last = "$clientDir\build\projects\$_\good-build.txt"
        -not (Test-Path $last) -or (Get-Content $last -Raw) -ne $fingerprint[$_]
    })
    if (-not $Packages) { Write-Host "$Client : nothing changed since the last good build" }
}

# The best practice checker reads these files from CompilerMetadata, even on a fresh build.
$static = "$refs\runtime\StaticMetadata"
if ($Packages -and (Test-Path -LiteralPath $static -PathType Container)) {
    $target = "$out\StaticMetadata"
    $files = 'AxView.md', 'AxTable.md', 'AxEnum.md', 'AxEdt.md', 'AxClass.md'
    foreach ($path in @($clientDir, $out, $target, $static) + @($files | ForEach-Object { "$target\$_" })) {
        $item = Get-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Unexpected link: $path" }
    }
    foreach ($name in $files) {
        if ([IO.File]::Exists("$target\$name") -or -not [IO.File]::Exists("$static\$name")) { continue }
        [IO.Directory]::CreateDirectory($target) | Out-Null
        [IO.File]::Copy("$static\$name", "$target\$name", $false)
    }
}

$number = 0
foreach ($p in $Packages) {
    $number++
    Write-Host "[Package $number/$($Packages.Count)] Compiling $p"
    $descriptor = Get-ChildItem "$meta\$p\Descriptor\*.xml" -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $descriptor) { throw "Descriptor of $p not found in $source\$p\Descriptor." }
    $model = ([xml](Get-Content $descriptor.FullName -Raw)).AxModelInfo.Name
    $dir = "$clientDir\build\projects\$p"
    New-Item -ItemType Directory -Force $dir | Out-Null
    Remove-Item "$dir\good-build.txt" -ErrorAction SilentlyContinue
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
    [IO.File]::WriteAllText("$dir\good-build.txt", $fingerprint[$p])
    [IO.File]::WriteAllText("$clientDir\build\needs-test", '')   # new code: earlier test results no longer count
    Write-Host "$Client / $p : ok, $seconds s (version $($cfg.version))"

    # MSBuild runs the Microsoft best practice check but does not fail on it, so the result is shown here.
    $bpLog = "$dir\Dynamics.AX.$p.xppbp.log"
    $bp = @(Get-Content $bpLog -ErrorAction SilentlyContinue | Where-Object { $_ -match '^BestPractices (Error|Warning)' })
    # A real client starts with thousands of old warnings, so only the ones that were not there before are listed.
    $seenFile = "$dir\best-practices.txt"
    $seen = if (Test-Path $seenFile) { New-Object 'Collections.Generic.HashSet[string]' (, [string[]]@(Get-Content $seenFile -Encoding utf8)) }
    $keys = @($bp | ForEach-Object { $_ -replace '\[\(\d.*?\)\]:? ?' })   # without positions, which move when a line is added
    $new = if ($seen) { @(for ($i = 0; $i -lt $bp.Count; $i++) { if (-not $seen.Contains($keys[$i])) { $bp[$i] } }) }
    [IO.File]::WriteAllLines($seenFile, [string[]]$keys)
    if ($bp) {
        Write-Host "  best practices: $(@($bp -match '^BestPractices Error').Count) errors, $(@($bp -match '^BestPractices Warning').Count) warnings$(if ($seen) { ", $(@($new).Count) new" }). Full list: $bpLog"
        $new | Sort-Object | Select-Object -First 15 | ForEach-Object { Write-Host "  $_" }
    }
}

# Every change made before the build started has now been built.
$pending = Get-Item "$clientDir\build\needs-build" -ErrorAction SilentlyContinue
if ($complete -and $pending -and $pending.LastWriteTime -lt $buildStart) { Remove-Item $pending }
