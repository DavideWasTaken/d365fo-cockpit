# Chooses the packages of a client from its source, in dependency order.
#   .\set-packages.ps1 -Client Contoso                                                  lists what the source contains
#   .\set-packages.ps1 -Client Contoso -Packages ContosoBase,ContosoExt,IsvTool -ReadOnly IsvTool    saves the choice
param([Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9_-]+$')][string]$Client, [string[]]$Packages, [string[]]$ReadOnly)
$ErrorActionPreference = 'Stop'
$root = if ($env:D365_ROOT) { $env:D365_ROOT } else { 'C:\D365' }
$clientDir = "$root\clients\$Client"
$cfg = Get-Content "$clientDir\client.json" -Raw | ConvertFrom-Json
$Packages = @($Packages -split ',' | Where-Object { $_ })
$ReadOnly = @($ReadOnly -split ',' | Where-Object { $_ })

$layers = 'SYS', 'SYP', 'GLS', 'GLP', 'FPK', 'FPP', 'SLN', 'SLP', 'ISV', 'ISP', 'VAR', 'VAP', 'CUS', 'CUP', 'USR', 'USP'
$found = @{}
foreach ($folder in Get-ChildItem "$clientDir\src\Metadata" -Directory) {
    $models = @(Get-ChildItem "$($folder.FullName)\Descriptor\*.xml" -ErrorAction SilentlyContinue | ForEach-Object { ([xml](Get-Content -LiteralPath $_.FullName -Raw)).AxModelInfo })
    if (-not $models) { continue }
    $found[$folder.Name] = @{
        needs = @($models | ForEach-Object { $_.SelectNodes("*[local-name()='ModuleReferences']/*") } | ForEach-Object InnerText | Sort-Object -Unique)
        about = @($models | ForEach-Object { "$($_.Name), publisher $(if ($_.Publisher) { $_.Publisher } else { 'not set' }), layer $($layers[[int]$_.Layer])" }) -join '; '
    }
}
if (-not $found.Count) { throw "$Client : no packages in $clientDir\src\Metadata. Get the latest source first." }

# A package comes after the ones it needs.
$order = New-Object Collections.Generic.List[string]
function Add-Package([string]$Name, [string[]]$Path) {
    if ($order.Contains($Name)) { return }
    if ($Path -contains $Name) { Write-Warning "Dependency cycle: $(($Path + $Name) -join ' > ')"; return }
    foreach ($n in $found[$Name].needs | Where-Object { $found.ContainsKey($_) }) { Add-Package $n ($Path + $Name) }
    $order.Add($Name)
}
foreach ($name in $found.Keys | Sort-Object) { Add-Package $name @() }

if (-not $Packages) {
    Write-Host "$Client : packages in the source, in dependency order"
    foreach ($name in $order) {
        $own = @($found[$name].needs | Where-Object { $found.ContainsKey($_) })
        Write-Host "  $name  ($($found[$name].about))$(if ($own) { ", needs $($own -join ', ')" })"
    }
    return
}
$unknown = @($Packages | Where-Object { -not $found.ContainsKey($_) }) + @($ReadOnly | Where-Object { $Packages -notcontains $_ })
if ($unknown) { throw "Not in the source, or read-only without being chosen: $($unknown -join ', ')" }
$missing = @($Packages | ForEach-Object { $p = $_; $found[$p].needs | Where-Object { $found.ContainsKey($_) -and $Packages -notcontains $_ } | ForEach-Object { "$p needs $_" } })
if ($missing) { throw "Add these too: $($missing -join ', ')" }
$chosen = @($order | Where-Object { $Packages -contains $_ })
if (-not ($chosen | Where-Object { $ReadOnly -notcontains $_ })) { throw 'At least one package must be writable.' }
$cfg | Add-Member packages $chosen -Force
$cfg | Add-Member readOnly $ReadOnly -Force
foreach ($flag in 'needs-build','needs-test') { [IO.File]::WriteAllText("$clientDir\build\$flag", '') }
[IO.File]::WriteAllText("$clientDir\client.json", ($cfg | ConvertTo-Json))
Write-Host "$Client : $($chosen -join ', ')$(if ($ReadOnly) { ". Read-only: $($ReadOnly -join ', ')" })"
