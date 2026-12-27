# Windows PowerShell 5.1. Uses the installed Node and d365fo-mcp with a temporary client and version.
$ErrorActionPreference = 'Stop'
$prepare = "$PSScriptRoot\..\scripts\prepare-mcp.ps1"
. "$PSScriptRoot\..\scripts\client-environment.ps1"
$savedRoot = $env:D365_ROOT
$savedOptions = $env:NODE_OPTIONS
$tools = if ($savedRoot) { "$savedRoot\tools" } else { 'C:\D365\tools' }
$fixture = Join-Path ([IO.Path]::GetTempPath()) "cockpit-$([guid]::NewGuid())"
$version = "$fixture\versions\10.0.1"
$client = "$fixture\clients\Example"
$source = "$client\src\Metadata"

function Write-FixtureFile([string]$Path, [string]$Text) {
    [IO.Directory]::CreateDirectory((Split-Path -Parent $Path)) | Out-Null
    [IO.File]::WriteAllText($Path, $Text)
}

function Assert-FailedIndex([string]$FileName) {
    $ErrorActionPreference = 'Continue'
    $report = & powershell.exe -NoProfile -NonInteractive -File $prepare -Client Example 2>&1
    if (-not $LASTEXITCODE -or "$report" -notlike "*$FileName*" -or "$report" -match 'index ready') {
        throw "Expected a failed check for $FileName. $report"
    }
}

try {
    $env:D365_ROOT = $fixture
    # The extractor checks that argv[1] matches its entry point, even when tools is a junction.
    $env:NODE_OPTIONS = '--preserve-symlinks-main'
    New-Item -ItemType Directory -Path "$version\Microsoft.Dynamics.AX.Platform.CompilerPackage" | Out-Null
    New-Item -ItemType Junction -Path "$fixture\tools" -Value $tools | Out-Null
    $class = '<AxClass><Name>Example</Name><SourceCode><Declaration>class Example {}</Declaration><Methods/></SourceCode></AxClass>'
    Write-FixtureFile "$version\PackagesLocalDirectory\ApplicationSuite\Foundation\AxClass\Example.xml" $class
    Write-FixtureFile "$client\client.json" '{"version":"10.0.1","packages":["Shop","Vendor"],"readOnly":["Vendor"]}'
    foreach ($pair in 'Shop/Commerce','Shop/Shipping','Shop/Empty','Vendor/Addon') {
        $package, $model = $pair.Split('/')
        Write-FixtureFile "$source\$package\Descriptor\$model.xml" "<AxModelInfo><Name>$model</Name></AxModelInfo>"
    }
    Write-FixtureFile "$source\Shop\Commerce\AxClass\Example.xml" $class
    Write-FixtureFile "$source\Shop\Shipping\AxDataEntityViewExtension\Order.Shop.xml" '<AxDataEntityViewExtension><Name>Order.Shop</Name></AxDataEntityViewExtension>'
    Write-FixtureFile "$source\Vendor\Addon\AxTableExtension\Order.Addon.xml" '<AxTableExtension><Name>Order.Addon</Name></AxTableExtension>'

    $report = & powershell.exe -NoProfile -NonInteractive -File $prepare -Client Example
    if ($LASTEXITCODE) { throw "Preparation failed. $report" }
    if ("$report" -notmatch 'Missing from index: Shipping, Addon') { throw "Expected the two extension-only models to be reported. $report" }
    if ("$report" -notmatch 'No indexable files: Empty') { throw "Descriptor-only model not reported. $report" }
    $config = Get-Content -Raw -LiteralPath "$client\mcp\d365fo-mcp.json" | ConvertFrom-Json
    if ($config.workspace.models -contains 'Addon') { throw 'Read-only model became writable.' }
    @'
const db = new (require('node:sqlite').DatabaseSync)(process.argv[2], { readOnly: true });
const rows = db.prepare('select model from extension_metadata order by model').all();
require('node:assert/strict').deepEqual(rows.map(row => row.model), ['Addon', 'Shipping']);
db.close();
'@ | & "$tools\node24\node.exe" --disable-warning=ExperimentalWarning - "$client\mcp\data\xpp-metadata.db"
    if ($LASTEXITCODE) { throw 'Missing extensions after preparation.' }

    # A model update can report success when only one file failed.
    Write-FixtureFile "$source\Shop\Shipping\AxLabelFile\Bad.label.txt" 'MissingLanguage=Example'
    Assert-FailedIndex 'Bad.label.txt'
    Remove-Item -LiteralPath "$source\Shop\Shipping\AxLabelFile\Bad.label.txt"

    # The indexer can record a file and a bare symbol even though the extension did not parse.
    Write-FixtureFile "$source\Vendor\Addon\AxTableExtension\Order.Invalid.xml" '<Unexpected/>'
    Assert-FailedIndex 'Order.Invalid.xml'
    Write-Host 'Index repair tests passed.'
} finally {
    $env:D365_ROOT = $savedRoot
    $env:NODE_OPTIONS = $savedOptions
    if ((Resolve-Path -LiteralPath $fixture).Path -eq $fixture) {
        Remove-Generated "$client\PackagesLocalDirectory"
        Remove-Generated $fixture
    }
}
