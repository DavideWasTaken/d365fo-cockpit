# Prepares the MCP index of a client: copies the standard index and adds the client's custom packages.
# The standard index is built once per version, the first time it is needed.
#   .\prepare-mcp.ps1 -Client Contoso
param([Parameter(Mandatory)][ValidatePattern('\A[A-Za-z0-9_-]+\z')][string]$Client)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\working-copy.ps1"
$root = if ($env:D365_ROOT) { $env:D365_ROOT } else { 'C:\D365' }
$clientDir = "$root\clients\$Client"
$cfg = Get-Content "$clientDir\client.json" -Raw | ConvertFrom-Json
if ($cfg.version -notmatch '\A[0-9]+(\.[0-9]+)+\z') { throw 'Invalid Dynamics version.' }
$versionDir = "$root\versions\$($cfg.version)"
$standard = "$versionDir\PackagesLocalDirectory"
$node = "$root\tools\node24\node.exe"
$indexScripts = "$root\tools\mcp\node_modules\d365fo-mcp\dist\scripts"
if (-not (Test-Path $standard)) { throw "Standard source not found in $standard. Run extract_standard.py first." }

function Write-Config([string]$Dir, [string]$PackagesPath, [string]$Mode, [hashtable]$ClientSettings) {
    New-Item -ItemType Directory -Force "$Dir\data", "$Dir\metadata" | Out-Null
    $c = [ordered]@{
        version     = 1
        environment = [ordered]@{ type = 'traditional'; packagePath = $PackagesPath }
        index       = [ordered]@{
            extractMode = $Mode; includeLabels = $true; labelLanguages = @('en-US', 'it'); storeObjectSource = $false
            dbPath = './data/xpp-metadata.db'; labelsDbPath = './data/xpp-metadata-labels.db'; metadataPath = './metadata'
        }
    }
    if ($ClientSettings) {
        $c.environment.customModels = $ClientSettings.packages
        $c.server = $ClientSettings.server
        $c.workspace = $ClientSettings.workspace
        $c.index.labelLanguages = $ClientSettings.languages
        $c.index.xrefSqlitePath = './data/references.db'
        $c.behavior = @{ groundingEnforce = $true }   # an extension is written only after its real target was read
        $c.bridge = @{ exePath = "$root\tools\bridge-$($cfg.version)\D365MetadataBridge.exe" }
    }
    [IO.File]::WriteAllText("$Dir\d365fo-mcp.json", ($c | ConvertTo-Json -Depth 5))   # no BOM
}

# One folder with standard and custom packages, as on a development VM, made only of junctions.
# To remove it, delete each junction with "cmd /c rmdir". A recursive delete could reach the real files.
function Update-PackagesFolder([string]$Dir) {
    New-Item -ItemType Directory -Force $Dir | Out-Null
    $links = @{ bin = "$versionDir\Microsoft.Dynamics.AX.Platform.CompilerPackage" }
    foreach ($origin in $standard, "$clientDir\src\Metadata") {
        foreach ($p in [IO.Directory]::GetDirectories($origin)) { $links[(Split-Path $p -Leaf)] = $p }
    }
    foreach ($name in $links.Keys) {
        if (-not (Test-Path "$Dir\$name")) { New-Item -ItemType Junction -Path "$Dir\$name" -Value $links[$name] | Out-Null }
    }
}

function Invoke-Index([string]$Dir) {
    $env:D365FO_CONFIG = "$Dir\d365fo-mcp.json"
    foreach ($s in 'extract-metadata.js', 'build-database.js') {
        & $node '--max-old-space-size=6144' "$indexScripts\$s" > "$Dir\$s.log"
        if ($LASTEXITCODE -ne 0) { throw "$s failed. Details in $Dir\$s.log" }
    }
}

$standardIndex = "$versionDir\mcp"
if (-not (Test-Path "$standardIndex\complete")) {
    $lock = Lock-CockpitResource "index-$($cfg.version)"
    try {
        if (-not (Test-Path "$standardIndex\complete")) {
            Write-Host "Building the standard index for $($cfg.version). This can take a while."
            Write-Config $standardIndex $standard 'standard'
            Invoke-Index $standardIndex
            New-Item -ItemType File "$standardIndex\complete" | Out-Null
        }
    } finally { $lock.Dispose() }
}

# One fixed port per client, assigned once.
if (!$cfg.mcpPort) { $cfg = Set-CockpitPort $clientDir }

$writable = @($cfg.packages | Where-Object { $cfg.readOnly -notcontains $_ })
if (-not $writable) { throw "Every package of $Client is read-only." }

# A package can hold several models, with names of their own, and the index goes by model.
function Get-Models([string[]]$Packages) {
    foreach ($p in $Packages) {
        $descriptors = @(Get-ChildItem -LiteralPath "$clientDir\src\Metadata\$p\Descriptor" -Filter '*.xml' -File)
        if (-not $descriptors) { throw "$p has no model descriptor." }
        foreach ($file in $descriptors) {
            $model = ([xml][IO.File]::ReadAllText($file.FullName)).AxModelInfo.Name
            if (-not $model -or $model -in '.', '..' -or $model.IndexOfAny([IO.Path]::GetInvalidFileNameChars()) -ge 0) {
                throw "Invalid model name in $($file.FullName)."
            }
            [pscustomobject]@{ package = $p; model = $model }
        }
    }
}
$models = @(Get-Models $cfg.packages)
$writableModels = @($models | Where-Object { $_.package -in $writable } | ForEach-Object model)
if (-not $writableModels) { throw "$Client : no model descriptor in $($writable -join ', ')." }

# A new label goes into every language the client already has.
$languages = @('en-US', 'it') + @($writable | ForEach-Object { Get-ChildItem "$clientDir\src\Metadata\$_\*\AxLabelFile\LabelResources\*" -Directory -ErrorAction SilentlyContinue } | ForEach-Object Name) |
    Sort-Object -Unique

$start = Get-Date
$dir = "$clientDir\mcp"
Update-PackagesFolder "$clientDir\PackagesLocalDirectory"
Write-Config $dir "$clientDir\PackagesLocalDirectory" 'custom' @{
    packages  = @(@($cfg.packages) + @($models.model) | Select-Object -Unique)
    languages = @($languages)
    server    = @{ port = $cfg.mcpPort; host = '127.0.0.1' }
    workspace = @{ modelName = $writableModels[-1]; models = $writableModels }   # the only models the server may write to
}
# A server that was killed leaves -wal files. Next to a fresh copy they would corrupt it, so the old index goes first.
try { Remove-Item "$dir\data\*.db*" } catch { throw "The index of $Client is in use. Another conversation has this client open: close it first." }
# A partial copy already contains a database, even before any custom model is indexed.
$incomplete = "$dir\data\index-incomplete"
[IO.File]::WriteAllText($incomplete, '')
Copy-Item "$standardIndex\data\*.db" "$dir\data" -Force
Invoke-Index $dir
$OutputEncoding = [Text.UTF8Encoding]::new($false)
ConvertTo-Json -InputObject $models -Compress | & $node --disable-warning=ExperimentalWarning "$PSScriptRoot\..\mcp\repair-index.mjs"
if ($LASTEXITCODE -ne 0) { throw "$Client : X++ index verification failed." }
Remove-Item -LiteralPath $incomplete
Write-Host "$Client : index ready in $([int]((Get-Date) - $start).TotalSeconds) s"
