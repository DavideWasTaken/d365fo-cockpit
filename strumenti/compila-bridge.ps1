# Compila il componente C# con cui il server MCP scrive i metadati. Una volta per versione di Dynamics.
#   .\compila-bridge.ps1 -Versione 10.0.45 -Dotnet D:\D365\strumenti\dotnet\dotnet.exe
param([Parameter(Mandatory)][string]$Versione, [string]$Dotnet = 'dotnet')
$ErrorActionPreference = 'Stop'
$base = if ($env:D365_ROOT) { $env:D365_ROOT } else { 'C:\D365' }
$bin = "$base\versioni\$Versione\Microsoft.Dynamics.AX.Platform.CompilerPackage"
if (-not (Test-Path "$bin\Microsoft.Dynamics.AX.Metadata.dll")) { throw "DLL Microsoft assenti in $bin." }
# Copia temporanea: la cartella del pacchetto npm non va sporcata.
$tmp = Join-Path $env:TEMP "bridge-$Versione"
robocopy "$base\strumenti\mcp\node_modules\d365fo-mcp\bridge\D365MetadataBridge" $tmp /MIR /NFL /NDL /NJH /NJS /NP | Out-Null
if ($LASTEXITCODE -ge 8) { throw "Copia non riuscita (robocopy $LASTEXITCODE)." }
Push-Location $tmp
try {
    & $Dotnet build -c Release -o "$base\strumenti\bridge-$Versione" "-p:D365BinPath=$bin" --nologo -v q
    if ($LASTEXITCODE -ne 0) { throw 'Compilazione del bridge non riuscita.' }
} finally { Pop-Location }
