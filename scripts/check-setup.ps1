# Says what is ready and what is missing on this PC, with the command that fixes it. Changes nothing.
#   .\check-setup.ps1 [-LocalOnly]   skip Azure DevOps reads with -LocalOnly
param([switch]$LocalOnly)
$ErrorActionPreference = 'Stop'
$root = if ($env:D365_ROOT) { $env:D365_ROOT } else { 'C:\D365' }
$script:missing = 0
function Show-Check([string]$Name, [bool]$Ok, [string]$Fix, [switch]$Optional) {
    if (-not $Ok -and -not $Optional) { $script:missing++ }
    Write-Host ("  {0,-8}{1}{2}" -f $(if ($Ok) { 'ok' } elseif ($Optional) { '-' } else { 'MISSING' }), $Name, $(if ($Ok) { '' } else { "  ->  $Fix" }))
}
function Test-Command([string]$Name) { [bool](Get-Command $Name -ErrorAction SilentlyContinue) }
$vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
$found = { param($component, $file) (Test-Path $vswhere) -and [bool](& $vswhere -products * -requires $component -find $file) }

$versions = @(Get-ChildItem "$root\versions" -Directory -ErrorAction SilentlyContinue)
$bridges = $versions -and -not ($versions | Where-Object { -not (Test-Path "$root\tools\bridge-$($_.Name)\D365MetadataBridge.exe") })

Write-Host 'This PC'
Show-Check 'Git' (Test-Command git) 'install Git for Windows'
Show-Check 'MSBuild' (& $found 'Microsoft.Component.MSBuild' 'MSBuild\Current\Bin\MSBuild.exe') 'install Visual Studio Build Tools 2022'
Show-Check 'TF.exe, for real clients' (& $found 'Microsoft.VisualStudio.TeamExplorer' 'Common7\IDE\CommonExtensions\Microsoft\TeamFoundation\Team Explorer\TF.exe') 'install Visual Studio Team Explorer 2022' -Optional
Show-Check 'Azure CLI, for cloud sign-in' ((Test-Path -LiteralPath "$root\tools\azure-cli\bin\az.cmd") -or (Test-Command az.cmd)) 'install Azure CLI for Windows, see docs/setup.md' -Optional
Show-Check 'Python' (Test-Command python) 'install Python 3.8 or later'
# Existing bridges work without the SDK. Adding a new version still needs it.
. "$PSScriptRoot\dotnet-sdk.ps1"
Show-Check '.NET SDK, to add a version' ([bool](Find-DotnetSdk)) 'install .NET SDK 8 or later, or set DOTNET_ROOT' -Optional:$bridges
Show-Check 'Claude Code or Codex' ((Test-Command claude) -or (Test-Command codex)) 'install Claude Code or Codex'
Show-Check 'Node.js and MCP server' ((Test-Path "$root\tools\node24\node.exe") -and (Test-Path "$root\tools\mcp\node_modules\d365fo-mcp\dist\index.js")) 'install-tools.ps1'
Show-Check 'SQL Server and ODBC driver, for tests' ((Get-Service MSSQLSERVER -ErrorAction SilentlyContinue) -and (Get-OdbcDriver -Name 'ODBC Driver 17 for SQL Server' -Platform '64-bit' -ErrorAction SilentlyContinue)) 'install-sql.ps1 -AcceptLicenses'
Show-Check 'Dynamics test runner setting' ((Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Dynamics\AX\Development' -ErrorAction SilentlyContinue).CompatibilityMode -eq '1') 'install-sql.ps1 -AcceptLicenses'

Write-Host 'To open Dynamics in the browser, optional'
Show-Check 'IIS Express' (Test-Path "$env:ProgramFiles\IIS Express\iisexpress.exe") 'install IIS Express 10' -Optional
Show-Check 'sign-in settings' (Test-Path "$root\sign-in.json") 'see "Dynamics in the browser" in docs/setup.md' -Optional
Show-Check 'performance counters' ([Diagnostics.PerformanceCounterCategory]::Exists('Microsoft Dynamics AX Forms Server')) 'start-dynamics.ps1 registers them' -Optional

if (-not $versions) { Show-Check 'a Dynamics version' $false 'add-version.ps1 -Version <version> -From <folder with the LCS files>' }
foreach ($v in $versions) {
    Write-Host "Version $($v.Name)"
    $fix = "add-version.ps1 -Version $($v.Name) -From <folder with the LCS files>"
    Show-Check 'compiler and references' ((Test-Path "$($v.FullName)\Microsoft.Dynamics.AX.Platform.CompilerPackage\xppc.exe") -and (Test-Path "$($v.FullName)\Microsoft.Dynamics.AX.ApplicationSuite.DevALM.BuildXpp\ref")) $fix
    Show-Check 'standard source' (Test-Path "$($v.FullName)\PackagesLocalDirectory\ApplicationSuite") $fix
    Show-Check 'programs that run Dynamics, for tests' (Test-Path "$($v.FullName)\runtime\bin\SyncEngine.exe") $fix
    Show-Check 'web site, for the browser' (Test-Path "$($v.FullName)\webroot-complete") $fix
    Show-Check 'empty database, for tests' (Test-Path "$($v.FullName)\empty-database\*.bak") $fix
    Show-Check 'MCP bridge' (Test-Path "$root\tools\bridge-$($v.Name)\D365MetadataBridge.exe") "build-bridge.ps1 -Version $($v.Name)"
    Show-Check 'exact references, for where-is-it-used' (Test-Path "$($v.FullName)\references.db") "prepare-references.ps1 -Version $($v.Name)" -Optional
}
$accessIssues = 0
. "$PSScriptRoot\build-state.ps1"
foreach ($file in Get-ChildItem "$root\clients\*\client.json" -ErrorAction SilentlyContinue) {
    $c = Get-Content $file -Raw | ConvertFrom-Json
    $d = $file.DirectoryName
    Write-Host "Client $($c.name), version $($c.version)"
    if ($c.tfvc.collection -and -not $LocalOnly) {
        try { $access = & "$PSScriptRoot\check-devops.ps1" -Client $file.Directory.Name }
        catch { $access = 'unverified, check the local client configuration' }
        if ($access -eq 'ok') { Write-Host '  ok      Azure DevOps TFVC read' }
        else {
            $accessIssues++
            Write-Host "  CHECK   Azure DevOps TFVC read  ->  $access"
        }
    }
    $fix = "prepare-client.ps1 -Client $($c.name)"
    Show-Check 'source' ($c.packages -and -not ($c.packages | Where-Object { -not (Test-Path "$d\src\Metadata\$_\Descriptor") })) "get-latest.ps1 and set-packages.ps1 -Client $($c.name)"
    $receipt = try { Assert-CurrentBuild $d } catch { $null }
    Show-Check 'build' ([bool]$receipt) "build.ps1 -Client $($c.name) -Changed"
    $synced = $false
    if ($receipt -and !(Test-Path -LiteralPath "$d\run\sync-incomplete")) {
        try { Assert-CurrentDatabase $d $receipt; $synced = $true } catch { $synced = $false }
    }
    Show-Check 'database sync stamp (local files only)' $synced $fix
    Show-Check 'X++ index' ((Test-Path "$d\mcp\data\xpp-metadata.db") -and -not (Test-Path "$d\mcp\data\index-incomplete")) $fix
    if ((Test-Path "$root\versions\$($c.version)\references.db") -and (Test-Path "$root\tools\node24\node.exe")) {
        $reference = & "$root\tools\node24\node.exe" "$PSScriptRoot\..\mcp\reference-state.mjs" $d | ConvertFrom-Json
        Show-Check 'exact references' ($reference.state -eq 'ready') $reference.message -Optional
    }
    if (-not $c.tfvc.branch) { Write-Host '  note    no Azure DevOps branch: get latest, tasks and check-in are off' }
}
if (-not (Test-Path "$root\clients\*\client.json")) { Write-Host 'No clients yet: new-client.ps1' }
if ($accessIssues) { Write-Host "$accessIssues Azure DevOps access checks need attention" }
Write-Host $(if ($missing) { "$missing missing" } elseif ($LocalOnly -or $accessIssues) { 'Local setup is ready' } else { 'Everything is ready' })
if ($missing) { exit 1 }
