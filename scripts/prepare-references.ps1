# Prepares the exact "where is it used" data that find_references reads, with Microsoft's own compiler.
#   .\prepare-references.ps1 -Version 10.0.45   the standard code, once per version. Long: it can be stopped and started again
#   .\prepare-references.ps1 -Client Contoso    the client's packages, on top of the standard ones. Only what was built since
param([Parameter(Mandatory, ParameterSetName = 'Version')][ValidatePattern('\A[0-9]+(\.[0-9]+)+\z')][string]$Version, [Parameter(Mandatory, ParameterSetName = 'Client')][ValidatePattern('\A[A-Za-z0-9_-]+\z')][string]$Client)
$ErrorActionPreference = 'Stop'
$root = if ($env:D365_ROOT) { $env:D365_ROOT } else { 'C:\D365' }
if ($Client) {
    $clientDir = "$root\clients\$Client"
    $cfg = Get-Content "$clientDir\client.json" -Raw | ConvertFrom-Json
    $Version = $cfg.version
}
$versionDir = "$root\versions\$Version"
$compiler = "$versionDir\Microsoft.Dynamics.AX.Platform.CompilerPackage"
$compiled = @('Platform', 'Application1', 'Application2', 'ApplicationSuite' | ForEach-Object { "$versionDir\Microsoft.Dynamics.AX.$_.DevALM.BuildXpp\ref\net40" })
$standard = "$versionDir\references.db"

# Starts the compiler for one package. It writes the references to a file and builds nothing.
function Start-References([string]$Package, [string]$Source, [string[]]$References, [string]$Dir) {
    $work = "$Dir\work\$Package"
    New-Item -ItemType Directory -Force "$work\bin" | Out-Null
    if ([IO.File]::Exists("$work\out.xref")) { Remove-Item -LiteralPath "$work\out.xref" }
    $options = @("-metadata=$Source", "-compilermetadata=$work", "-modelmodule=$Package", "-refpath=$compiler", "-output=$work\bin",
        "-log=$work\log.txt", '-xrefonly', "-xreffile=$work\out.xref") + @($References | ForEach-Object { "-referencefolder=$_" })
    $p = Start-Process "$compiler\xppc.exe" -ArgumentList ($options | ForEach-Object { "`"$_`"" }) -PassThru -WindowStyle Hidden -RedirectStandardOutput "$work\out.txt" -RedirectStandardError "$work\err.txt"
    $null = $p.Handle   # keeps the exit code readable
    $p.PriorityClass = 'BelowNormal'
    $p | Add-Member Package $Package -PassThru | Add-Member Dir $Dir -PassThru
}

function Save-References($Process) {
    $work = "$($Process.Dir)\work\$($Process.Package)"
    if ($Process.ExitCode -ne 0 -or -not (Test-Path "$work\out.xref") -or -not (Get-Item "$work\out.xref").Length) {
        throw "References of $($Process.Package) failed with exit code $($Process.ExitCode). Details in $work"
    }
    Move-Item "$work\out.xref" "$($Process.Dir)\$($Process.Package).xref" -Force
    Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue   # an antivirus may still hold a file: the next run removes it
}

function Build-Database([string]$Out, [string]$Dir, [string]$Base) {
    $build = @('-I', "$PSScriptRoot\build_references.py", $Out, $Dir) + @($Base | Where-Object { $_ })
    python @build
    if ($LASTEXITCODE -ne 0) { throw 'build_references.py failed.' }
}

if (-not $Client) {
    $source = "$versionDir\PackagesLocalDirectory"
    if (-not (Test-Path "$versionDir\standard-complete")) { throw "Version $Version is not complete. Run add-version.ps1 first." }
    $dir = "$versionDir\references"
    New-Item -ItemType Directory -Force $dir | Out-Null
    # Packages that only hold tests or form test adapters are left out: nobody extends them.
    $packages = @(Get-ChildItem $source -Directory | Where-Object { (Test-Path "$($_.FullName)\Descriptor") -and
        $_.Name -notmatch 'TestCommon|TestStaging|TestModel|TestEssentials|TestsExtension|FormAdaptor$|^Atl|^DevTools|^DemoData|^SysFake$' } | ForEach-Object Name)
    $todo = New-Object Collections.Generic.List[string]
    # The largest one first, and alone: it needs about 12 GB of memory.
    $packages | Sort-Object { $_ -ne 'ApplicationSuite' } | Where-Object { -not (Test-Path "$dir\$_.xref") } | ForEach-Object { $todo.Add($_) }
    $running = @()
    $done = $packages.Count - $todo.Count
    try {
        while ($todo.Count -or $running) {
            foreach ($p in @($running | Where-Object HasExited)) {
                Save-References $p
                $done++
                Write-Host "$Version / $($p.Package) : references ready, $([int]((Get-Date) - $p.StartTime).TotalSeconds) s ($done of $($packages.Count))"
            }
            $running = @($running | Where-Object { -not $_.HasExited })
            $free = (Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory / 1MB
            if ($todo.Count -and $running.Count -lt 3 -and $running.Package -notcontains 'ApplicationSuite' -and ($free -gt 6 -or -not $running)) {
                $next = $todo[0]
                if ($next -eq 'ApplicationSuite' -and $free -lt 10) { throw "ApplicationSuite needs about 12 GB of free memory, and $([int]$free) GB are free. Close some programs and run it again." }
                $env:COMPlus_gcServer = if ($next -eq 'ApplicationSuite') { '0' } else { '1' }   # 0 is the .NET mode that uses less memory
                $running += Start-References $next $source $compiled $dir
                $todo.RemoveAt(0)
            }
            Start-Sleep -Seconds 3
        }
    } finally { $running | Where-Object { -not $_.HasExited } | ForEach-Object { $_.Kill() } }
    Build-Database $standard $dir
    return
}

if (-not (Test-Path $standard)) {
    Write-Host "$Client : exact references are not there yet for $Version, so where-is-it-used searches by name. prepare-references.ps1 -Version $Version adds them"
    return
}
$start = Get-Date
. "$PSScriptRoot\build-state.ps1"
$receipt = Assert-CurrentBuild $clientDir
$dir = "$clientDir\build\references"
New-Item -ItemType Directory -Force $dir | Out-Null
foreach ($p in $cfg.packages) {
    $built = Get-Content "$clientDir\build\projects\$p\good-build.txt" -Raw -ErrorAction SilentlyContinue
    if (-not $built) { throw "$p has no green build. Run build.ps1 -Client $Client first." }
    if ((Get-Item -LiteralPath "$dir\$p.xref" -ErrorAction SilentlyContinue).Length -gt 0 -and (Get-Content "$dir\$p.txt" -Raw -ErrorAction SilentlyContinue) -eq $built) { continue }
    $process = Start-References $p "$clientDir\build\source" ($compiled + "$clientDir\out") $dir
    $process.WaitForExit()
    Save-References $process
    [IO.File]::WriteAllText("$dir\$p.txt", $built)
}
Get-ChildItem "$dir\*.xref" | Where-Object { $cfg.packages -notcontains $_.BaseName } | Remove-Item
if ((Assert-CurrentBuild $clientDir).id -ne $receipt.id) { throw 'Build changed while refreshing exact references.' }
Build-Database "$clientDir\mcp\data\references.db" $dir $standard
Write-Host "$Client : exact references ready in $([int]((Get-Date) - $start).TotalSeconds) s"
