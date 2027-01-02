# Prepares the runtime from shared Microsoft binaries, client builds and their binary dependencies.
#   .\prepare-runtime.ps1 -Client Contoso
# Uses links, so it takes almost no space. Only the configuration files are private to the client.
param([Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9_-]+$')][string]$Client)
$ErrorActionPreference = 'Stop'
$root = if ($env:D365_ROOT) { $env:D365_ROOT } else { 'C:\D365' }
$clientDir = "$root\clients\$Client"
$cfg = Get-Content -LiteralPath "$clientDir\client.json" -Raw | ConvertFrom-Json
if ($cfg.version -isnot [string] -or $cfg.version -notmatch '^[0-9]+(\.[0-9]+)+$') { throw 'Invalid Dynamics version.' }
$runtime = "$root\versions\$($cfg.version)\runtime"
$compiler = "$root\versions\$($cfg.version)\Microsoft.Dynamics.AX.Platform.CompilerPackage"
. "$PSScriptRoot\binary-references.ps1"
. "$PSScriptRoot\build-state.ps1"
if (-not (Test-Path -LiteralPath "$runtime\bin\SyncEngine.exe")) { throw "Runtime not found in $runtime. Run extract_runtime.py first." }
$source = "$clientDir\build\source"
$packages = "$clientDir\run\packages"
function Assert-NoLink([string[]]$Paths) {
    foreach ($path in $Paths) {
        $item = Get-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Unexpected link: $path" }
    }
}
Assert-NoLink "$clientDir\build", $source, "$clientDir\run", $packages, "$packages\bin"
$stamp = "$clientDir\run\runtime-build"
if ([IO.File]::Exists($stamp)) { Remove-Item -LiteralPath $stamp }
$receipt = Assert-CurrentBuild $clientDir
New-Item -ItemType Directory -Force $packages | Out-Null

# Remove junctions one by one, never with a recursive delete.
$links = @{}
foreach ($d in [IO.Directory]::GetDirectories($runtime)) { if ((Split-Path $d -Leaf) -ne 'bin') { $links[(Split-Path $d -Leaf)] = $d } }
$required = @{}
$packageName = '^[A-Za-z0-9_-]+([. ][A-Za-z0-9_-]+)*$'
foreach ($p in $cfg.packages) {
    if ($p -isnot [string] -or $p -notmatch $packageName -or $p -eq 'bin') { throw "Invalid package name: $p" }
    Assert-NoLink "$source\$p", "$source\$p\Descriptor"
    $links[$p] = "$clientDir\out\$p"
    foreach ($file in Get-ChildItem -LiteralPath "$source\$p\Descriptor" -Filter '*.xml' -File -Attributes !ReparsePoint) {
        $model = ([xml](Get-Content -LiteralPath $file.FullName -Raw)).DocumentElement
        foreach ($ref in $model.SelectNodes("*[local-name()='ModuleReferences']/*")) { $required[$ref.InnerText.Trim()] = $true }
    }
}

# Use actual folders from the build copy, never a path supplied by a model.
$candidates = @{}
foreach ($folder in Get-ChildItem -LiteralPath $source -Directory -Attributes !ReparsePoint) {
    $name = $folder.Name
    if ($links.ContainsKey($name) -or $name -eq 'bin' -or $name -notmatch $packageName) { continue }
    if (Test-Path -LiteralPath "$source\$name\Descriptor") { continue }
    $bin = Get-Item -LiteralPath "$source\$name\bin" -ErrorAction SilentlyContinue
    if (-not $bin -or ($bin.Attributes -band [IO.FileAttributes]::ReparsePoint)) { continue }
    $dll = Get-Item -LiteralPath "$($bin.FullName)\Dynamics.AX.$name.dll" -ErrorAction SilentlyContinue
    if ($dll -is [IO.FileInfo] -and -not ($dll.Attributes -band [IO.FileAttributes]::ReparsePoint)) { $candidates[$name] = $folder }
}

# Binary packages can themselves depend on other binary packages. Follow each edge
# from a selected package and visit each dependency once, even in a cycle.
$pending = [Collections.Generic.Queue[string]]::new([string[]]$required.Keys)
while ($pending.Count) {
    $folder = $candidates[$pending.Dequeue()]
    if (-not $folder) { continue }
    $links[$folder.Name] = $folder.FullName
    foreach ($name in Get-BinaryReferences "$($folder.FullName)\bin") {
        if ($name -isnot [string] -or $name -notmatch $packageName -or $name -eq 'bin' -or $required.ContainsKey($name)) { continue }
        $required[$name] = $true
        $pending.Enqueue($name)
    }
}

# Drop only our own obsolete dependency junctions, never their targets.
foreach ($link in Get-ChildItem -LiteralPath $packages -Directory -Attributes ReparsePoint) {
    $name = $link.Name
    if ($link.LinkType -ne 'Junction' -or $name -notmatch $packageName -or $name -eq 'bin') { continue }
    $target = @($link.Target)[0]
    if ($target -in "$source\$name","$clientDir\out\$name" -and $links[$name] -ne $target) { [IO.Directory]::Delete($link.FullName) }
}
foreach ($name in $links.Keys) {
    $link = Get-Item -LiteralPath "$packages\$name" -ErrorAction SilentlyContinue
    if (!$link) { New-Item -ItemType Junction -Path "$packages\$name" -Value $links[$name] | Out-Null }
    elseif ($link.LinkType -ne 'Junction' -or @($link.Target)[0] -ne $links[$name]) { throw "Unexpected runtime package target: $name." }
}
$missing = $required.Keys | Where-Object {
    $_ -match $packageName -and $_ -ne 'bin' -and (!$links.ContainsKey($_) -or ![IO.Directory]::Exists("$packages\$_"))
} | Sort-Object
if ($missing) {
    Write-Warning "Missing runtime packages for $Client ($($missing -join ', '))"
    throw 'Runtime incomplete. Check the package selection, ISV binaries and installed runtime before synchronizing.'
}

# The programs read their settings from a file next to them, so "bin" is a folder of hard links with private .config files.
Add-Type -Namespace Cockpit -Name Link -MemberDefinition '[DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] public static extern bool CreateHardLink(string link, string existing, IntPtr sa);'
$count = 0
foreach ($file in [IO.Directory]::EnumerateFiles("$runtime\bin", '*', 'AllDirectories')) {
    $target = "$packages\bin" + $file.Substring("$runtime\bin".Length)
    if ([IO.File]::Exists($target)) { continue }
    [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target)) | Out-Null
    if ($file -like '*.config') { [IO.File]::Copy($file, $target) }
    elseif (-not [Cockpit.Link]::CreateHardLink("\\?\$target", "\\?\$file", [IntPtr]::Zero)) { throw "Could not link $target" }
    $count++
}
if ((Assert-CurrentBuild $clientDir).id -ne $receipt.id) { throw 'Build changed during runtime preparation.' }
[IO.File]::WriteAllText($stamp, $receipt.id)
Write-Host "$Client : runtime ready, $($links.Count) packages, $count new files in bin"
