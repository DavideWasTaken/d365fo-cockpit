# Builds the X++ packages of a client locally. No Azure DevOps, no database.
#   .\build.ps1 -Client Contoso                       every package in client.json, in order
#   .\build.ps1 -Client Contoso -Changed              changed packages and their dependents
#   .\build.ps1 -Client Contoso -Packages ContosoExt  only the given ones
param([Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9_-]+$')][string]$Client, [string[]]$Packages, [switch]$Changed)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\build-state.ps1"
. "$PSScriptRoot\binary-references.ps1"
. "$PSScriptRoot\package-graph.ps1"
$buildStart = Get-Date
$root = if ($env:D365_ROOT) { $env:D365_ROOT } else { 'C:\D365' }
$clientDir = "$root\clients\$Client"
$cfg = Get-Content "$clientDir\client.json" -Raw | ConvertFrom-Json
$complete = -not $Packages
if ($complete) { $Packages = $cfg.packages } else { $Packages = @($Packages -split ',') }
if (!$cfg.packages -or ($Packages | Where-Object { $_ -notin $cfg.packages })) { throw 'Choose packages from client.json.' }
if ($cfg.version -notmatch '^[0-9]+(\.[0-9]+)+$') { throw 'Invalid Dynamics version.' }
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
foreach ($path in $clientDir, "$clientDir\src", "$clientDir\build", $meta, $out) {
    if ((Get-Item -LiteralPath $path -ErrorAction SilentlyContinue).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Unexpected link: $path" }
}
$inputs = Get-SourceInputs $source
$marker = "$clientDir\build\needs-build"
$dirty = Test-Path -LiteralPath $marker
$record = "$clientDir\build\validation.json"
$old = if ([IO.File]::Exists($record)) { [IO.File]::ReadAllText($record) | ConvertFrom-Json }
$same = !$dirty -and $old.id -and $old.version -eq $cfg.version -and
    ($old.packages -join '|') -ceq ($cfg.packages -join '|') -and (Test-SourceInputs $inputs $old.inputs)
$generation = [guid]::NewGuid().ToString()
[IO.File]::WriteAllText($marker, $generation)
foreach ($attempt in 1,2) {
    # Robocopy's default size/time comparison misses external edits with identical timestamps.
    $force = if ($attempt -eq 2) { '/IS','/IT','/IM' }
    robocopy $source $meta /MIR /XJ /XD XppMetadata '$tf' /XF '*.backup-*' /MT:8 /R:2 /W:1 /NFL /NDL /NJH /NJS /NP @force | Out-Null
    if ($LASTEXITCODE -ge 8) { throw "Source copy failed (robocopy $LASTEXITCODE)." }
    if (Test-SourceInputs (Get-SourceInputs $meta) $inputs) { break }
    if ($attempt -eq 2) { throw 'The build copy differs from the source. Retry the build.' }
}
$plan = Get-PackagePlan $meta $cfg $inputs $refs
$fingerprint = $plan.fingerprints
if ($plan.unknown) { Write-Warning "Incomplete dependencies ($($plan.unknown -join ', ')). All package inputs count." }
foreach ($cycle in $plan.cycles) { Write-Warning "Dependency cycle: $cycle. Each package will build once in dependency traversal order." }
$changedInputs = @(@($inputs.Keys) + @($old.inputs.PSObject.Properties.Name) | Where-Object { $_ } | Sort-Object -Unique | Where-Object { $inputs[$_] -ne $old.inputs.$_ })
$stale = @($plan.order | Where-Object {
    !(Test-PackageOutput $clientDir $_) -or
        (Get-Content -LiteralPath "$clientDir\build\projects\$_\good-build.txt" -Raw -ErrorAction SilentlyContinue) -cne $fingerprint[$_]
})
$Packages = @($plan.order | Where-Object { $_ -in $Packages -and (!$Changed -or $_ -in $stale) })
foreach ($p in $Packages) {
    $missing = @($plan.closure[$p] | Where-Object { $_ -in $stale -and $_ -notin $Packages })
    if ($missing) { throw "$p needs an updated build of $($missing -join ', '). Run a complete incremental build." }
}
$skipped = @($plan.order | Where-Object { $_ -notin $Packages })
Write-Host "Changed inputs: $($changedInputs -join ', ')"
Write-Host "Skipped: $($skipped -join ', ')"
if (!$Packages) { Write-Host "$Client : nothing changed since the last good build" }
if (!$same -or $Packages) { [IO.File]::WriteAllText("$clientDir\build\needs-test", '') }
$durations = @{}
$reasons = @{}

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
    $affected = @($plan.closure[$p] | Where-Object { $_ -in $changedInputs })
    $reasons[$p] = if (!$Changed) { 'explicit build' } elseif ($affected) { "changed inputs: $($affected -join ', ')" }
        elseif ($plan.unknown) { 'incomplete dependencies' } else { 'missing or outdated build stamp' }
    Write-Host "  $($reasons[$p])"
    $model = $plan.models[$p][0]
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
    $durations[$p] = $seconds
    if ($code -ne 0) {
        Write-Host "$Client / $p : FAILED after $seconds s. Details in $dir"
        Get-Content "$dir\Dynamics.AX.$p.xppc.log" -ErrorAction SilentlyContinue | Where-Object { $_ -match 'Error' } | Select-Object -First 30
        exit 1
    }
    if (!(Test-PackageOutput $clientDir $p)) { throw "Compiler did not produce Dynamics.AX.$p.dll. Check $dir." }
    [IO.File]::WriteAllText("$dir\good-build.txt", $fingerprint[$p])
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

if ($complete) {
    if (!(Test-SourceInputs (Get-SourceInputs $source) $inputs) -or [IO.File]::ReadAllText($marker) -cne $generation) {
        throw 'Source changed during compilation. Run build_and_test again.'
    }
    # A no-op preview must keep the original build identity and its test evidence.
    if (!$same -or $Packages) {
        Save-BuildRecord $record @{
            id=$generation; version=$cfg.version; packages=@($cfg.packages); inputs=$inputs
            fingerprints=$fingerprint; binary=$plan.binary; changed=$changedInputs; rebuilt=$Packages
            skipped=$skipped; seconds=$durations; reasons=$reasons
        }
    }
    Remove-Item -LiteralPath $marker
}
Write-Host "Rebuilt: $($Packages -join ', ') ($([math]::Round(((Get-Date) - $buildStart).TotalSeconds, 2)) s total)"
