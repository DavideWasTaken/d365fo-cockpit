# Prepares the MCP index of a client: copies the standard index and adds the client's custom packages.
# The standard index is built once per version, the first time it is needed.
#   .\prepare-mcp.ps1 -Client Contoso
param([Parameter(Mandatory)][string]$Client)
$ErrorActionPreference = 'Stop'
$root = if ($env:D365_ROOT) { $env:D365_ROOT } else { 'C:\D365' }
$clientDir = "$root\clients\$Client"
$cfg = Get-Content "$clientDir\client.json" -Raw | ConvertFrom-Json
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
    Write-Host "Building the standard index for $($cfg.version). This can take a while."
    Write-Config $standardIndex $standard 'standard'
    Invoke-Index $standardIndex
    New-Item -ItemType File "$standardIndex\complete" | Out-Null
}

# One fixed port per client, assigned once.
if (-not $cfg.PSObject.Properties['mcpPort']) {
    $used = Get-ChildItem "$root\clients\*\client.json" | ForEach-Object { (Get-Content $_ -Raw | ConvertFrom-Json).mcpPort }
    $port = 3001; while ($used -contains $port) { $port++ }
    $cfg | Add-Member mcpPort $port
    [IO.File]::WriteAllText("$clientDir\client.json", ($cfg | ConvertTo-Json))
}

$writable = @($cfg.packages | Where-Object { $cfg.readOnly -notcontains $_ })
if (-not $writable) { throw "Every package of $Client is read-only." }

$start = Get-Date
$dir = "$clientDir\mcp"
Update-PackagesFolder "$clientDir\PackagesLocalDirectory"
Write-Config $dir "$clientDir\PackagesLocalDirectory" 'custom' @{
    packages  = @($cfg.packages)
    server    = @{ port = $cfg.mcpPort; host = '127.0.0.1' }
    workspace = @{ modelName = $writable[-1]; models = $writable }   # the only packages the server may write to
}
# A server that was killed leaves -wal files. Next to a fresh copy they would corrupt it, so the old index goes first.
try { Remove-Item "$dir\data\*.db*" } catch { throw "The index of $Client is in use. Close its MCP server or Claude Code session first." }
Copy-Item "$standardIndex\data\*.db" "$dir\data" -Force
Invoke-Index $dir
# Claude Code opened in the client's folder gets this client's MCP server, rules and skill, and no other client's.
$template = "$PSScriptRoot\..\client-template"
$slash = { param($p) $p -replace '\\', '/' }
[IO.File]::WriteAllText("$clientDir\.mcp.json", ([ordered]@{ mcpServers = @{ d365fo = [ordered]@{
    command = & $slash $node
    args    = @((& $slash "$root\tools\mcp\node_modules\d365fo-mcp\dist\index.js"))
    env     = @{ D365FO_CONFIG = & $slash "$dir\d365fo-mcp.json" }
} } } | ConvertTo-Json -Depth 5))
$hook = "powershell -NoProfile -ExecutionPolicy Bypass -File `"$(& $slash "$PSScriptRoot\build-hook.ps1")`" -Client $Client"
$deny = @('Edit(/PackagesLocalDirectory/**)', 'Edit(/client.json)', 'Edit(/.claude/**)', 'Edit(/.mcp.json)') +
    @($cfg.readOnly | Where-Object { $_ } | ForEach-Object { "Edit(/src/Metadata/$_/**)" }) +
    @('build_d365fo_project', 'run_bp_check', 'run_systest_class' | ForEach-Object { "mcp__d365fo__$_" })   # they expect a development VM
$settings = [ordered]@{
    permissions = [ordered]@{ deny = $deny; ask = @('Bash(*check-in.ps1*-Code*)', 'PowerShell(*check-in.ps1*-Code*)') }   # a person confirms every check-in
    hooks       = [ordered]@{
        PostToolUse = @(@{ matcher = 'Edit|Write|mcp__d365fo__(d365fo_file|generate_object|labels)'; hooks = @(@{ type = 'command'; command = "$hook -Changed" }) })
        Stop        = @(@{ hooks = @(@{ type = 'command'; command = $hook }) })
    }
}
New-Item -ItemType Directory -Force "$clientDir\.claude\skills" | Out-Null
[IO.File]::WriteAllText("$clientDir\.claude\settings.json", ($settings | ConvertTo-Json -Depth 8))
$readOnlyText = if ($cfg.readOnly) { $cfg.readOnly -join ', ' } else { 'none' }
$rules = [IO.File]::ReadAllText("$template\CLAUDE.md").Replace('{{client}}', $Client).Replace('{{version}}', $cfg.version)
$rules = $rules.Replace('{{writable}}', $writable -join ', ').Replace('{{readOnly}}', $readOnlyText).Replace('{{scripts}}', (& $slash "$PSScriptRoot"))
[IO.File]::WriteAllText("$clientDir\CLAUDE.md", $rules)
$skill = "$clientDir\.claude\skills\xpp-change"
if (-not (Test-Path $skill)) { New-Item -ItemType Junction -Path $skill -Value (Resolve-Path "$template\skills\xpp-change") | Out-Null }

Write-Host "$Client : index ready in $([int]((Get-Date) - $start).TotalSeconds) s, port $($cfg.mcpPort)"
