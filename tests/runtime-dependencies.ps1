# Run with Windows PowerShell 5.1. All files and links belong to a temporary fixture.
$ErrorActionPreference = 'Stop'
$prepare = "$PSScriptRoot\..\scripts\prepare-runtime.ps1"
. "$PSScriptRoot\..\scripts\client-environment.ps1"
$savedRoot = $env:D365_ROOT
$fixture = Join-Path ([IO.Path]::GetTempPath()) "cockpit-$([guid]::NewGuid())"
$runtime = "$fixture\versions\10.0.1\runtime"
$client = "$fixture\clients\Example"
$source = "$client\build\source"
$packages = "$client\run\packages"

function Invoke-Preparation {
    & powershell.exe -NoProfile -NonInteractive -File $prepare -Client Example
    if ($LASTEXITCODE) { throw 'Runtime preparation failed.' }
}

function Assert-Junction([string]$Name, [string]$Target) {
    $item = Get-Item -LiteralPath "$packages\$Name" -ErrorAction SilentlyContinue
    if ($item.LinkType -ne 'Junction' -or @($item.Target)[0] -ne $Target) { throw "Expected $Name to link to $Target." }
}

try {
    $env:D365_ROOT = $fixture
    New-Item -ItemType Directory -Path "$runtime\bin", "$runtime\Standard", "$client\out\Addon", "$source\Addon\Descriptor" | Out-Null
    [IO.File]::WriteAllText("$runtime\bin\SyncEngine.exe", 'fixture')
    $config = '{"version":"10.0.1","packages":["Addon"],"readOnly":[]}'
    [IO.File]::WriteAllText("$client\client.json", $config)
    foreach ($name in 'Standard', 'Vendor', 'Vendor Suite', 'Unrelated', 'SourceOnly', 'bin') {
        New-Item -ItemType Directory -Path "$source\$name\bin" | Out-Null
        [IO.File]::WriteAllText("$source\$name\bin\Dynamics.AX.$name.dll", 'fixture')
    }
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

    $report = Invoke-Preparation
    if ("$report" -notmatch 'Missing runtime packages.*TestEssentials') { throw 'Missing dependencies were not reported.' }
    Invoke-Preparation
    Assert-Junction Vendor "$source\Vendor"
    Assert-Junction 'Vendor Suite' "$source\Vendor Suite"
    Assert-Junction Standard "$runtime\Standard"
    Assert-Junction Addon "$client\out\Addon"
    foreach ($name in 'Unrelated', 'SourceOnly', 'TestEssentials', 'Redirected') {
        if (Test-Path -LiteralPath "$packages\$name") { throw "Unexpected runtime package $name." }
    }
    if ((Get-Item -LiteralPath "$packages\bin").LinkType) { throw 'The private bin folder must stay private.' }
    if ([IO.File]::ReadAllText("$client\client.json") -ne $config) { throw 'Package selection changed.' }

    New-Item -ItemType Junction -Path "$packages\Other" -Value "$source\Unrelated" | Out-Null
    [IO.File]::WriteAllText($descriptor, '<AxModelInfo/>')
    Invoke-Preparation
    Assert-Junction 'Vendor Suite' "$source\Vendor Suite"
    if (Test-Path -LiteralPath "$packages\Vendor") { throw 'Obsolete dependency still linked.' }
    if (-not (Test-Path -LiteralPath "$source\Vendor\bin\Dynamics.AX.Vendor.dll")) { throw 'Dependency was deleted.' }
    Assert-Junction Other "$source\Unrelated"

    if ((Resolve-Path -LiteralPath "$source\Addon\Descriptor").Path -ne "$source\Addon\Descriptor") { throw 'Unexpected fixture path.' }
    [IO.Directory]::Move("$source\Addon\Descriptor", "$fixture\Outside")
    New-Item -ItemType Junction -Path "$source\Addon\Descriptor" -Value "$fixture\Outside" | Out-Null
    try { & $prepare -Client Example; throw 'Accepted a redirected descriptor directory.' }
    catch { if ($_.Exception.Message -notmatch 'Unexpected link') { throw } }
    Write-Host 'Runtime dependency tests passed.'
} finally {
    $env:D365_ROOT = $savedRoot
    if ((Resolve-Path -LiteralPath $fixture).Path -eq $fixture) {
        Remove-Generated $packages
        Remove-Generated $source
        Remove-Generated $fixture
    }
}
