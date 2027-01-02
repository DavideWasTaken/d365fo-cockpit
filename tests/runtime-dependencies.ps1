# Run with Windows PowerShell 5.1. All files and links belong to a temporary fixture.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\scripts\client-environment.ps1"
$savedRoot = $env:D365_ROOT
$fixture = Join-Path ([IO.Path]::GetTempPath()) "cockpit-$([guid]::NewGuid())"
$prepare = "$fixture\scripts\prepare-runtime.ps1"
$runtime = "$fixture\versions\10.0.1\runtime"
$client = "$fixture\clients\Example"
$source = "$client\build\source"
$packages = "$client\run\packages"

function Invoke-Preparation([switch]$Incomplete) {
    $ErrorActionPreference = 'Continue'
    $report = & powershell.exe -NoProfile -NonInteractive -File $prepare -Client Example 2>&1
    if (($LASTEXITCODE -ne 0) -ne $Incomplete.IsPresent) { throw "Unexpected runtime status. $report" }
    $report
}

function Assert-Junction([string]$Name, [string]$Target) {
    $item = Get-Item -LiteralPath "$packages\$Name" -ErrorAction SilentlyContinue
    if ($item.LinkType -ne 'Junction' -or @($item.Target)[0] -ne $Target) { throw "Expected $Name to link to $Target." }
}

try {
    $env:D365_ROOT = $fixture
    New-Item -ItemType Directory -Path "$fixture\scripts", "$runtime\bin", "$runtime\Standard", "$client\out\Addon", "$source\Addon\Descriptor" | Out-Null
    Copy-Item -LiteralPath "$PSScriptRoot\..\scripts\prepare-runtime.ps1" -Destination $prepare
    'function Assert-CurrentBuild($Dir) { @{ id = "build-1" } }' | Set-Content -LiteralPath "$fixture\scripts\build-state.ps1"
    # Replace only the Microsoft metadata reader. Fail fast if a cycle revisits a package.
    @'
$readBins = @{}
function Get-BinaryReferences([string]$Bin) {
    $package = [IO.Directory]::GetParent($Bin).Name
    if ($readBins[$package]) { throw "Read $package twice." }
    $readBins[$package] = $true
    switch ($package) {
        'Vendor' { 'Support'; 'Vendor\..\Unrelated'; '..\Escape'; 'bin' }
        'Support' { 'Nested' }
        'Nested' { 'Support'; 'MissingNested' }
        'Unrelated' { throw 'Read an unrelated package.' }
    }
}
'@ | Set-Content -LiteralPath "$fixture\scripts\binary-references.ps1"
    [IO.File]::WriteAllText("$runtime\bin\SyncEngine.exe", 'fixture')
    $config = '{"version":"10.0.1","packages":["Addon"],"readOnly":[]}'
    [IO.File]::WriteAllText("$client\client.json", $config)
    foreach ($name in 'Standard', 'Vendor', 'Vendor Suite', 'Support', 'Nested', 'Unrelated', 'SourceOnly', 'bin') {
        New-Item -ItemType Directory -Path "$source\$name\bin" | Out-Null
        [IO.File]::WriteAllText("$source\$name\bin\Dynamics.AX.$name.dll", 'fixture')
    }
    New-Item -ItemType Directory -Path "$client\build\Escape\bin" | Out-Null
    [IO.File]::WriteAllText("$client\build\Escape\bin\Dynamics.AX.Escape.dll", 'fixture')
    New-Item -ItemType Directory -Path "$source\SourceOnly\Descriptor" | Out-Null
    New-Item -ItemType Directory -Path "$fixture\Redirected\bin" | Out-Null
    [IO.File]::WriteAllText("$fixture\Redirected\bin\Dynamics.AX.Redirected.dll", 'fixture')
    New-Item -ItemType Junction -Path "$source\Redirected" -Value "$fixture\Redirected" | Out-Null
    [IO.File]::WriteAllText("$source\SourceOnly\Descriptor\Model.xml", '<AxModelInfo/>')
    $first = "$source\Addon\Descriptor\First.xml"
    [IO.File]::WriteAllText($first, '<AxModelInfo><ModuleReferences><string>Vendor Suite</string></ModuleReferences></AxModelInfo>')
    $descriptor = "$source\Addon\Descriptor\Second.xml"
    [IO.File]::WriteAllText($descriptor, @'
<AxModelInfo><ModuleReferences xmlns:a="urn:array">
  <a:string>Vendor</a:string><a:string>Standard</a:string><a:string>TestEssentials</a:string>
  <a:string>SourceOnly</a:string><a:string>bin</a:string><a:string>Redirected</a:string>
  <a:string>..\Outside</a:string>
</ModuleReferences></AxModelInfo>
'@)

    $report = Invoke-Preparation -Incomplete
    if (Test-Path -LiteralPath "$client\run\runtime-build") { throw 'Incomplete runtime marked successful.' }
    if ("$report" -notmatch 'Missing runtime packages.*TestEssentials') { throw 'Missing dependencies were not reported.' }
    $null = Invoke-Preparation -Incomplete
    Assert-Junction Vendor "$source\Vendor"
    Assert-Junction Support "$source\Support"
    Assert-Junction Nested "$source\Nested"
    if ("$report" -notmatch 'Missing runtime packages.*MissingNested') { throw 'Missing transitive dependency not reported.' }
    if (Test-Path -LiteralPath "$client\run\Escape") { throw 'Dependency escaped the runtime packages folder.' }
    Assert-Junction 'Vendor Suite' "$source\Vendor Suite"
    Assert-Junction Standard "$runtime\Standard"
    Assert-Junction Addon "$client\out\Addon"
    foreach ($name in 'Unrelated', 'SourceOnly', 'TestEssentials', 'Redirected', 'Escape', 'MissingNested') {
        if (Test-Path -LiteralPath "$packages\$name") { throw "Unexpected runtime package $name." }
    }
    if ([IO.File]::ReadAllText("$client\client.json") -ne $config) { throw 'Package selection changed.' }

    New-Item -ItemType Junction -Path "$packages\Other" -Value "$source\Unrelated" | Out-Null
    [IO.File]::WriteAllText($descriptor, '<AxModelInfo/>')
    Invoke-Preparation
    if ([IO.File]::ReadAllText("$client\run\runtime-build") -ne 'build-1') { throw 'Missing runtime marker.' }
    if ((Get-Item -LiteralPath "$packages\bin").LinkType) { throw 'The private bin folder must stay private.' }
    Assert-Junction 'Vendor Suite' "$source\Vendor Suite"
    foreach ($name in 'Vendor', 'Support', 'Nested') {
        if (Test-Path -LiteralPath "$packages\$name") { throw "Obsolete dependency $name still linked." }
        if (-not (Test-Path -LiteralPath "$source\$name\bin\Dynamics.AX.$name.dll")) { throw "Dependency $name was deleted." }
    }
    Assert-Junction Other "$source\Unrelated"

    if ((Resolve-Path -LiteralPath "$source\Addon\Descriptor").Path -ne "$source\Addon\Descriptor") { throw 'Unexpected fixture path.' }
    [IO.Directory]::Move("$source\Addon\Descriptor", "$fixture\Outside")
    New-Item -ItemType Junction -Path "$source\Addon\Descriptor" -Value "$fixture\Outside" | Out-Null
    try { & $prepare -Client Example; throw 'Accepted a redirected descriptor directory.' }
    catch { if ($_.Exception.Message -notmatch 'Unexpected link') { throw } }
    if (Test-Path -LiteralPath "$client\run\runtime-build") { throw 'Interrupted runtime preparation still appears current.' }
    Write-Host 'Runtime dependency tests passed.'
} finally {
    $env:D365_ROOT = $savedRoot
    if ((Resolve-Path -LiteralPath $fixture).Path -eq $fixture) {
        Remove-Generated $packages
        Remove-Generated $source
        Remove-Generated $fixture
    }
}
