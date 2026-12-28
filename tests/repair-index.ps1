# Windows PowerShell 5.1. Uses the installed Node and d365fo-mcp with a temporary client and version.
$ErrorActionPreference = 'Stop'
$prepare = "$PSScriptRoot\..\scripts\prepare-mcp.ps1"
. "$PSScriptRoot\..\scripts\client-environment.ps1"
$savedRoot = $env:D365_ROOT
$savedOptions = $env:NODE_OPTIONS
$savedConfig = $env:D365FO_CONFIG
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
    if (-not (Test-Path -LiteralPath "$client\mcp\data\index-incomplete")) { throw 'Failed index still looks ready.' }
}

function Invoke-Repair {
    $env:D365FO_CONFIG = "$client\mcp\d365fo-mcp.json"
    ConvertTo-Json -InputObject $models -Compress | & "$tools\node24\node.exe" --disable-warning=ExperimentalWarning "$PSScriptRoot\..\mcp\repair-index.mjs"
    if ($LASTEXITCODE) { throw 'Standalone index repair failed.' }
}

function Assert-ExtraSymbols {
    @'
const db = new (require('node:sqlite').DatabaseSync)(process.argv[2], { readOnly: true });
const rows = db.prepare("SELECT model,type,name FROM symbols WHERE type IN ('tile','labelfile','reference') ORDER BY type").all();
const assert = require('node:assert/strict');
assert.deepEqual(rows.map(row => [row.model,row.type,row.name]), [
    ['Commerce','labelfile','Shop_it'], ['Library','reference','Payment.Connector'], ['Commerce','tile','Sales']
]);
// Only the missing XMLs should go through incremental indexing, never the classes or label translations.
assert.equal(db.prepare("SELECT COUNT(*) AS n FROM indexed_files WHERE model IN ('Commerce','Library')").get().n, 3);
db.close();
'@ | & "$tools\node24\node.exe" --disable-warning=ExperimentalWarning - "$client\mcp\data\xpp-metadata.db"
    if ($LASTEXITCODE) { throw 'Incomplete or duplicate XML symbols.' }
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
    $models = foreach ($pair in 'Shop/Commerce','Shop/Shipping','Shop/Empty','Vendor/Addon','Vendor/Library') {
        $package, $model = $pair.Split('/')
        Write-FixtureFile "$source\$package\Descriptor\$model.xml" "<AxModelInfo><Name>$model</Name></AxModelInfo>"
        [pscustomobject]@{ package = $package; model = $model }
    }
    Write-FixtureFile "$source\Shop\Commerce\AxClass\Example.xml" $class
    Write-FixtureFile "$source\Shop\Commerce\AxTile\Sales.xml" '<AxTile><Name>Sales</Name></AxTile>'
    Write-FixtureFile "$source\Shop\Commerce\AxLabelFile\Shop_it.xml" '<AxLabelFile><Name>Shop_it</Name></AxLabelFile>'
    Write-FixtureFile "$source\Shop\Commerce\AxLabelFile\LabelResources\it\Shop.it.label.txt" 'Sales=Vendite'
    Write-FixtureFile "$source\Vendor\Library\AxClass\Example.xml" $class
    Write-FixtureFile "$source\Vendor\Library\AxReference\Payment.Connector.xml" '<AxReference><Name>Payment.Connector</Name></AxReference>'
    Write-FixtureFile "$source\Shop\Shipping\AxDataEntityViewExtension\Order.Shop.xml" '<AxDataEntityViewExtension><Name>Order.Shop</Name></AxDataEntityViewExtension>'
    Write-FixtureFile "$source\Vendor\Addon\AxTableExtension\Order.Addon.xml" '<AxTableExtension><Name>Order.Addon</Name></AxTableExtension>'

    $report = & powershell.exe -NoProfile -NonInteractive -File $prepare -Client Example
    if ($LASTEXITCODE) { throw "Preparation failed. $report" }
    if ("$report" -notmatch 'Missing from index: Shipping, Addon') { throw "Expected the two extension-only models to be reported. $report" }
    if ("$report" -notmatch 'No indexable files: Empty') { throw "Descriptor-only model not reported. $report" }
    $config = Get-Content -Raw -LiteralPath "$client\mcp\d365fo-mcp.json" | ConvertFrom-Json
    if ($config.workspace.models -contains 'Addon' -or $config.workspace.models -contains 'Library') { throw 'Read-only model became writable.' }
    Assert-ExtraSymbols
    $second = Invoke-Repair
    if ("$second" -match 'Re-indexed') { throw "Repeated repair rewrote indexed files. $second" }
    Assert-ExtraSymbols

    # File timestamps alone do not prove that the expected symbols are present.
    @'
const db = new (require('node:sqlite').DatabaseSync)(process.argv[2]);
db.exec("DELETE FROM symbols WHERE type = 'tile' OR model = 'Shipping'");
db.close();
'@ | & "$tools\node24\node.exe" --disable-warning=ExperimentalWarning - "$client\mcp\data\xpp-metadata.db"
    if ($LASTEXITCODE) { throw 'Could not set up a partial index.' }
    $repaired = Invoke-Repair
    if ("$repaired" -notmatch 'Re-indexed Shipping' -or "$repaired" -notmatch 'Re-indexed Commerce') {
        throw "The repair overlooked missing symbols. $repaired"
    }
    Assert-ExtraSymbols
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
    $report = & powershell.exe -NoProfile -NonInteractive -File $prepare -Client Example
    if ($LASTEXITCODE -or (Test-Path -LiteralPath "$client\mcp\data\index-incomplete")) { throw "Index retry did not recover. $report" }

    # The indexer can record a file and a bare symbol even though the extension did not parse.
    Write-FixtureFile "$source\Vendor\Addon\AxTableExtension\Order.Invalid.xml" '<Unexpected/>'
    Assert-FailedIndex 'Order.Invalid.xml'
    Write-Host 'Index repair tests passed.'
} finally {
    $env:D365_ROOT = $savedRoot
    $env:NODE_OPTIONS = $savedOptions
    $env:D365FO_CONFIG = $savedConfig
    if ((Resolve-Path -LiteralPath $fixture).Path -eq $fixture) {
        Remove-Generated "$client\PackagesLocalDirectory"
        Remove-Generated $fixture
    }
}
