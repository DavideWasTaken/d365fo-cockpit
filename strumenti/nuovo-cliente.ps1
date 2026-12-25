# Crea la cartella di un cliente. Non si collega a nessun server.
#   .\nuovo-cliente.ps1 -Nome Rossi -Versione 10.0.45 -Moduli RossiBase,RossiExt
param(
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9_-]+$')][string]$Nome,
    [Parameter(Mandatory)][string]$Versione,
    [Parameter(Mandatory)][string[]]$Moduli   # package custom, in ordine di dipendenza
)
$ErrorActionPreference = 'Stop'
$base = if ($env:D365_ROOT) { $env:D365_ROOT } else { 'C:\D365' }
if (-not (Test-Path "$base\versioni\$Versione")) { throw "Versione $Versione assente in $base\versioni." }
$dir = "$base\clienti\$Nome"
if (Test-Path $dir) { throw "Il cliente $Nome esiste gia'." }
New-Item -ItemType Directory "$dir\src\Metadata", "$dir\src\Projects", "$dir\build", "$dir\out" | Out-Null
[ordered]@{ nome = $Nome; versione = $Versione; moduli = @($Moduli -split ',') } |
    ConvertTo-Json | Out-File "$dir\cliente.json" -Encoding utf8
Write-Host "Creato $dir"
