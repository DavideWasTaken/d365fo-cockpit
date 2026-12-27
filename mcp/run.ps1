# Runs one script for the MCP server: reads the call from the COCKPIT_CALL variable, so no value is ever parsed as code,
# writes UTF-8, and turns an error into one readable line.
# Node can pass on a PowerShell 7 module path. Resolve this host's built-ins first,
# including the Get-FileHash function that Windows PowerShell loads from its own Utility module.
$env:PSModulePath = "$PSHOME\Modules;$env:PSModulePath"
[Console]::OutputEncoding = New-Object Text.UTF8Encoding $false
$call = $env:COCKPIT_CALL | ConvertFrom-Json
$env:COCKPIT_CALL = $null
$values = @{}
foreach ($p in $call.values.PSObject.Properties) { $values[$p.Name] = $p.Value }
try { & "$PSScriptRoot\..\scripts\$($call.script).ps1" @values; $ok = $? } catch { Write-Host "ERROR: $($_.Exception.Message)"; exit 1 }
# A script can end well after a program that returned another code, as robocopy does. Only its own "exit" counts.
if ($ok) { exit 0 }
exit $(if ($LASTEXITCODE) { $LASTEXITCODE } else { 1 })
