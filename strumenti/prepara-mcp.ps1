# Prepara l'indice MCP di un cliente: copia l'indice dello standard e aggiunge le sue custom.
# L'indice dello standard si crea una volta per versione, la prima volta che serve.
#   .\prepara-mcp.ps1 -Cliente Rossi
param([Parameter(Mandatory)][string]$Cliente)
$ErrorActionPreference = 'Stop'
$base = if ($env:D365_ROOT) { $env:D365_ROOT } else { 'C:\D365' }
$dirCliente = "$base\clienti\$Cliente"
$cfg = Get-Content "$dirCliente\cliente.json" -Raw | ConvertFrom-Json
$dirVersione = "$base\versioni\$($cfg.versione)"
$standard = "$dirVersione\PackagesLocalDirectory"
$script:node = "$base\strumenti\node24\node.exe"
$script:pacchetto = "$base\strumenti\mcp\node_modules\d365fo-mcp\dist\scripts"
if (-not (Test-Path $standard)) { throw "Sorgente standard assente in $standard. Usa estrai_standard.py." }

function Write-Config([string]$Dir, [string]$Pacchetti, [string]$Modo, [hashtable]$Altro) {
    New-Item -ItemType Directory -Force "$Dir\data", "$Dir\metadata" | Out-Null
    $c = [ordered]@{
        version     = 1
        environment = [ordered]@{ type = 'traditional'; packagePath = $Pacchetti }
        index       = [ordered]@{
            extractMode = $Modo; includeLabels = $true; labelLanguages = @('en-US', 'it'); storeObjectSource = $false
            dbPath = './data/xpp-metadata.db'; labelsDbPath = './data/xpp-metadata-labels.db'; metadataPath = './metadata'
        }
    }
    if ($Altro) { $c.bridge = @{ exePath = "$base\strumenti\bridge-$($cfg.versione)\D365MetadataBridge.exe" }; $c.environment.customModels = $Altro.modelli; $c.server = $Altro.server; $c.workspace = $Altro.workspace }
    # Senza BOM: Out-File di PowerShell 5.1 lo aggiungerebbe.
    [IO.File]::WriteAllText("$Dir\d365fo-mcp.json", ($c | ConvertTo-Json -Depth 5))
}

# Cartella unica standard + custom, come su una VM, fatta di soli collegamenti.
# Attenzione: per eliminarla usare "cmd /c rmdir" sui singoli collegamenti, mai una cancellazione ricorsiva.
function Update-Collegamenti([string]$Dir) {
    New-Item -ItemType Directory -Force $Dir | Out-Null
    foreach ($origine in $standard, "$dirCliente\src\Metadata") {
        foreach ($p in [IO.Directory]::GetDirectories($origine)) {
            $link = "$Dir\$(Split-Path $p -Leaf)"
            if (-not (Test-Path $link)) { New-Item -ItemType Junction -Path $link -Value $p | Out-Null }
        }
    }
    # Le DLL Microsoft usate dal componente di scrittura (bridge).
    if (-not (Test-Path "$Dir\bin")) {
        New-Item -ItemType Junction -Path "$Dir\bin" -Value "$dirVersione\Microsoft.Dynamics.AX.Platform.CompilerPackage" | Out-Null
    }
}

function Invoke-Indice([string]$Dir) {
    $env:D365FO_CONFIG = "$Dir\d365fo-mcp.json"
    foreach ($s in 'extract-metadata.js', 'build-database.js') {
        & $node '--max-old-space-size=6144' "$pacchetto\$s" > "$Dir\$s.log"
        if ($LASTEXITCODE -ne 0) { throw "$s non riuscito. Dettagli in $Dir\$s.log" }
    }
}

$mcpStandard = "$dirVersione\mcp"
if (-not (Test-Path "$mcpStandard\completo")) {
    Write-Host "Creo l'indice dello standard $($cfg.versione): puo' richiedere molti minuti."
    Write-Config $mcpStandard $standard 'standard'
    Invoke-Indice $mcpStandard
    New-Item -ItemType File "$mcpStandard\completo" | Out-Null
}

# Porta fissa per cliente, assegnata una volta sola.
if (-not $cfg.PSObject.Properties['portaMcp']) {
    $usate = Get-ChildItem "$base\clienti\*\cliente.json" | ForEach-Object { (Get-Content $_ -Raw | ConvertFrom-Json).portaMcp }
    $porta = 3001; while ($usate -contains $porta) { $porta++ }
    $cfg | Add-Member portaMcp $porta
    [IO.File]::WriteAllText("$dirCliente\cliente.json", ($cfg | ConvertTo-Json))
}

$inizio = Get-Date
$dir = "$dirCliente\mcp"
Update-Collegamenti "$dirCliente\PackagesLocalDirectory"
Write-Config $dir "$dirCliente\PackagesLocalDirectory" 'custom' @{
    modelli = @($cfg.moduli); server = @{ port = $cfg.portaMcp; host = '127.0.0.1' }; workspace = @{ modelName = $cfg.moduli[-1] }
}
Copy-Item "$mcpStandard\data\*.db" "$dir\data" -Force
Invoke-Indice $dir
Write-Host "$Cliente : indice pronto in $([int]((Get-Date) - $inizio).TotalSeconds) s, porta $($cfg.portaMcp)"
