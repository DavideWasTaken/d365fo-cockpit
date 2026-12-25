# Prepares the folder a client's code runs from: shared Microsoft binaries plus the client's own build output.
#   .\prepare-runtime.ps1 -Client Contoso
# Uses links, so it takes almost no space. Only the configuration files are private to the client.
param([Parameter(Mandatory)][string]$Client)
$ErrorActionPreference = 'Stop'
$root = if ($env:D365_ROOT) { $env:D365_ROOT } else { 'C:\D365' }
$clientDir = "$root\clients\$Client"
$cfg = Get-Content "$clientDir\client.json" -Raw | ConvertFrom-Json
$runtime = "$root\versions\$($cfg.version)\runtime"
if (-not (Test-Path "$runtime\bin\SyncEngine.exe")) { throw "Runtime not found in $runtime. Run extract_runtime.py first." }
$packages = "$clientDir\run\packages"
New-Item -ItemType Directory -Force $packages | Out-Null

# Junctions: remove them with "cmd /c rmdir", never with a recursive delete.
$links = @{}
foreach ($d in [IO.Directory]::GetDirectories($runtime)) { if ((Split-Path $d -Leaf) -ne 'bin') { $links[(Split-Path $d -Leaf)] = $d } }
foreach ($p in $cfg.packages) { $links[$p] = "$clientDir\out\$p" }
foreach ($name in $links.Keys) {
    if (-not (Test-Path "$packages\$name")) { New-Item -ItemType Junction -Path "$packages\$name" -Value $links[$name] | Out-Null }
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
Write-Host "$Client : runtime ready, $($links.Count) packages, $count new files in bin"
