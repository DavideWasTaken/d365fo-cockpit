# Runs one script for the MCP server: reads the call from the COCKPIT_CALL variable, so no value is ever parsed as code,
# writes UTF-8, and turns an error into one readable line.
[Console]::OutputEncoding = New-Object Text.UTF8Encoding $false
$call = $env:COCKPIT_CALL | ConvertFrom-Json
$env:COCKPIT_CALL = $null
$values = @{}
foreach ($p in $call.values.PSObject.Properties) { $values[$p.Name] = $p.Value }
try { & "$PSScriptRoot\..\scripts\$($call.script).ps1" @values; $ok = $? } catch { Write-Host "ERROR: $($_.Exception.Message)"; exit 1 }
# A script can end well after a program that returned another code, as robocopy does. Only its own "exit" counts.
if ($ok) { exit 0 }
exit $(if ($LASTEXITCODE) { $LASTEXITCODE } else { 1 })
