# Registers the Windows performance counters Dynamics needs to open its pages. Once per PC: Windows asks for administrator rights.
#   .\install-counters.ps1 -Version 10.0.45 [-List]
# Names and definitions come from Microsoft's own libraries. -List shows what is missing and changes nothing.
param([Parameter(Mandatory)][string]$Version, [switch]$List)
$ErrorActionPreference = 'Stop'
$root = if ($env:D365_ROOT) { $env:D365_ROOT } else { 'C:\D365' }
$bin = "$root\versions\$Version\webroot\bin"
$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole('Administrators')
[Reflection.Assembly]::LoadFrom("$bin\Microsoft.Dynamics.ApplicationPlatform.PerformanceCounters.dll") | Out-Null

function Get-Missing {
    foreach ($name in 'XppServices', 'Services') {
        $assembly = [Reflection.Assembly]::LoadFrom("$bin\Microsoft.Dynamics.ApplicationPlatform.$name.Instrumentation.dll")
        $types = try { $assembly.GetTypes() } catch [Reflection.ReflectionTypeLoadException] { $_.Exception.Types | Where-Object { $_ } }
        foreach ($type in $types) {
            if ($type.IsAbstract -or -not $type.GetMethod('CreatePerformanceCounters')) { continue }
            $instance = $type.GetProperty('Instance', [Reflection.BindingFlags]'Public,Static')
            if (-not $instance) { continue }
            $counters = $instance.GetValue($null)
            $label = $type.BaseType.GetField('categoryName', [Reflection.BindingFlags]'NonPublic,Public,Instance').GetValue($counters)
            if (-not [Diagnostics.PerformanceCounterCategory]::Exists($label)) { [pscustomobject]@{ Type = $type.Name; Category = $label; Counters = $counters } }
        }
    }
}

$missing = @(Get-Missing)
if ($List) { $missing | Select-Object Type, Category | Format-Table -AutoSize; exit 0 }
if (-not $missing) { Write-Host 'Performance counters: already registered'; exit 0 }
if (-not $admin) {
    Write-Host "Registering $($missing.Count) groups of performance counters. Windows asks for administrator rights, once per PC."
    Start-Process powershell -Verb RunAs -Wait -WindowStyle Hidden -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" -Version $Version"
    $left = @(Get-Missing)
    if ($left) { throw "Not registered: $($left.Category -join ', ')" }
    Write-Host 'Performance counters: registered'
    exit 0
}
foreach ($m in $missing) { $m.Counters.CreatePerformanceCounters() }
