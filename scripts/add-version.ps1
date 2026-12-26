# Installs the Microsoft files of one Dynamics version, shared by every client on that version. Skips what is already there.
#   .\add-version.ps1 -Version 10.0.45 -From D:\Downloads\10.0.45
# -From is the folder with the files you downloaded from LCS: the five NuGet packages, the application package
# and the empty database. Microsoft publishes the empty database later than the rest: until then give the one of the version
# before, and the first synchronization brings it to the new version.
param(
    [Parameter(Mandatory)][ValidatePattern('^[0-9.]+$')][string]$Version,
    [Parameter(Mandatory)][string]$From,
    [switch]$NoRuntime   # skip the programs that run Dynamics: no local database, no tests, no web site, 12 GB less
)
$ErrorActionPreference = 'Stop'
$root = if ($env:D365_ROOT) { $env:D365_ROOT } else { 'C:\D365' }
$dir = "$root\versions\$Version"
$ids = @('Platform.CompilerPackage') + @('Platform', 'Application1', 'Application2', 'ApplicationSuite' | ForEach-Object { "$_.DevALM.BuildXpp" }) | ForEach-Object { "Microsoft.Dynamics.AX.$_" }
$todo = @($ids | Where-Object { -not (Test-Path "$dir\$_\$_.nuspec") })
$needsZip = -not (Test-Path "$dir\standard-complete") -or (-not $NoRuntime -and -not ((Test-Path "$dir\runtime-complete") -and (Test-Path "$dir\webroot-complete")))

# Everything is looked up before anything is written.
$files = @{}
foreach ($id in $todo) {
    $files[$id] = Get-ChildItem $From -Filter "$id*.nupkg" | Select-Object -First 1
    if (-not $files[$id]) { throw "$id*.nupkg not found in $From. Download it from LCS, Shared asset library." }
}
if ($needsZip) {
    $zip = @(Get-ChildItem $From -Filter 'FinanceAndOperations_*_Application.zip')
    if ($zip.Count -ne 1) { throw "Expected one FinanceAndOperations_*_Application.zip in $From, found $($zip.Count)." }
}
$needsDatabase = -not $NoRuntime -and -not (Test-Path "$dir\empty-database\*.bak")
if ($needsDatabase) {
    $emptyZip = @(Get-ChildItem $From -Filter '*Version * Empty Data.zip' | Where-Object { $_.Name -match 'Version ([0-9.]+) Empty Data' -and [version]$Matches[1] -le [version]$Version })
    if ($emptyZip.Count -ne 1) { throw "Expected one '*Version $Version Empty Data.zip' in $From, or that of an earlier version, found $($emptyZip.Count). Download it from LCS, Shared asset library, asset type Model." }
    if ($emptyZip[0].Name -notlike "*Version $Version Empty Data.zip") { Write-Host "Empty database: $($emptyZip[0].Name), because the one of $Version is not there" }
}
if (-not (Test-Path "$root\tools\bridge-$Version\D365MetadataBridge.exe") -and -not ((Get-Command dotnet -ErrorAction SilentlyContinue) -and (dotnet --list-sdks))) {
    throw 'Install the .NET SDK 8 or later first: winget install --exact --id Microsoft.DotNet.SDK.8'
}
function Invoke-Extract([string]$Script, [string]$Target) {
    New-Item -ItemType Directory -Force $Target | Out-Null
    python -I "$PSScriptRoot\$Script" $zip.FullName $Target
    if ($LASTEXITCODE -ne 0) { throw "$Script failed." }
}

New-Item -ItemType Directory -Force $dir | Out-Null
Add-Type -AssemblyName System.IO.Compression.FileSystem
foreach ($id in $todo) {
    Write-Host "Extracting $id"
    if (Test-Path "$dir\$id") { throw "$dir\$id is incomplete. Remove that folder and run again." }
    [IO.Compression.ZipFile]::ExtractToDirectory($files[$id].FullName, "$dir\$id")
}
if (-not (Test-Path "$dir\standard-complete")) {
    Write-Host 'Extracting the standard source'
    New-Item -ItemType Directory -Force "$dir\PackagesLocalDirectory" | Out-Null
    compact /c "$dir\PackagesLocalDirectory" | Out-Null      # new files in it are stored compressed
    Invoke-Extract 'extract_standard.py' "$dir\PackagesLocalDirectory"
    New-Item -ItemType File "$dir\standard-complete" | Out-Null
}
if (-not $NoRuntime -and -not (Test-Path "$dir\runtime-complete")) {
    Write-Host 'Extracting the programs that run Dynamics'
    Invoke-Extract 'extract_runtime.py' "$dir\runtime"
    New-Item -ItemType File "$dir\runtime-complete" | Out-Null
}
if (-not $NoRuntime -and -not (Test-Path "$dir\webroot-complete")) {
    Write-Host 'Extracting the web site'
    Invoke-Extract 'extract_website.py' "$dir\webroot"
    New-Item -ItemType File "$dir\webroot-complete" | Out-Null
}
if ($needsDatabase) {
    Write-Host 'Extracting the empty database'
    $partial = "$dir\empty-database.partial"
    Remove-Item $partial -Recurse -ErrorAction SilentlyContinue
    [IO.Compression.ZipFile]::ExtractToDirectory($emptyZip[0].FullName, $partial)
    Rename-Item $partial 'empty-database'
}
if (-not (Test-Path "$root\tools\bridge-$Version\D365MetadataBridge.exe")) { & "$PSScriptRoot\build-bridge.ps1" -Version $Version }
Write-Host "Version $Version ready in $dir"
