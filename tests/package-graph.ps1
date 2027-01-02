# Windows PowerShell 5.1. No compiler, Microsoft files or client directories required.
$ErrorActionPreference = 'Stop'
$root = Join-Path ([IO.Path]::GetTempPath()) "cockpit-graph-$([guid]::NewGuid())"
$source = "$root\src\Metadata"
. "$PSScriptRoot\..\scripts\build-state.ps1"
. "$PSScriptRoot\..\scripts\package-graph.ps1"
function Get-BinaryReferences([string]$Bin) {
    switch ([IO.Directory]::GetParent($Bin).Name) {
        Vendor { 'Deep' }
        Deep { 'Vendor' }
        Other { throw 'Read unrelated ISV metadata.' }
    }
}
function Add-Model([string]$Package, [string]$Name, [string[]]$Uses) {
    $folder = "$source\$Package\Descriptor"
    [void][IO.Directory]::CreateDirectory($folder)
    $refs = ($Uses | ForEach-Object { if ($_) { "<a:string>$_</a:string>" } }) -join ''
    [IO.File]::WriteAllText("$folder\$Name.xml", "<AxModelInfo><Name>$Name</Name><ModuleReferences xmlns:a='urn:array'>$refs</ModuleReferences></AxModelInfo>")
}
function Get-Plan {
    Get-PackagePlan $source $cfg (Get-SourceInputs $source) "$root\refs"
}
function Assert-Changed($Before, [string]$Expected) {
    $next = Get-Plan
    $changed = $cfg.packages | Where-Object { $Before.fingerprints[$_] -ne $next.fingerprints[$_] } | Sort-Object
    if (($changed -join ',') -ne $Expected) { throw "Expected $Expected but rebuilt $changed." }
    $next
}
try {
    $cfg = @{version='10.0.1'; packages=@('Leaf','Shop','Base','OtherSource')}
    Add-Model Base Base Vendor
    Add-Model Shop Main
    Add-Model Shop Second Base
    Add-Model Leaf Leaf Shop
    Add-Model OtherSource OtherSource
    foreach ($name in 'Vendor','Deep','Other') {
        [void][IO.Directory]::CreateDirectory("$source\$name\bin")
        [IO.File]::WriteAllText("$source\$name\bin\Dynamics.AX.$name.dll", 'A')
        [IO.File]::WriteAllText("$source\$name\bin\${name}_ModelInfo.md", 'fixture')
    }
    $first = Get-Plan
    if (($first.order -join ',') -ne 'Base,Shop,Leaf,OtherSource') { throw "Dependency order ignored a model: $($first.order)." }
    $file = "$source\Deep\bin\Dynamics.AX.Deep.dll"
    $time = [IO.File]::GetLastWriteTimeUtc($file)
    [IO.File]::WriteAllText($file, 'B')
    [IO.File]::SetLastWriteTimeUtc($file, $time)
    $second = Assert-Changed $first 'Base,Leaf,Shop'
    if ($first.binary -eq $second.binary) { throw 'The schema stamp missed a transitive ISV.' }
    Add-Model Shop Second
    $third = Assert-Changed $second 'Leaf,Shop'
    [IO.File]::WriteAllText($file, 'C')
    $fourth = Assert-Changed $third 'Base'
    Add-Model Shop Second Leaf
    $cycle = Assert-Changed $fourth 'Leaf,Shop'
    if ($cycle.order.Count -ne 4 -or -not $cycle.cycles) { throw 'Source cycle was not diagnosed.' }
    Add-Model Base Base Unknown
    $unknown = Get-Plan
    Add-Model OtherSource Another
    $null = Assert-Changed $unknown 'Base,Leaf,OtherSource,Shop'
    Write-Host 'Package graph, source cycles, missing metadata and binary dependency checks passed.'
} finally {
    if ((Resolve-Path -LiteralPath $root).Path -eq $root) { Remove-Item -LiteralPath $root -Recurse -Force }
}
