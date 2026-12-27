# A Node process can pass a newer PowerShell host's module path to Windows PowerShell.
$ErrorActionPreference = 'Stop'
$fixture = Join-Path ([IO.Path]::GetTempPath()) "cockpit-$([guid]::NewGuid())"
$savedModules = $env:PSModulePath
$savedCall = $env:COCKPIT_CALL
try {
    $module = "$fixture\Modules\Microsoft.PowerShell.Utility"
    New-Item -ItemType Directory -Path $module, "$fixture\mcp", "$fixture\scripts" | Out-Null
    Copy-Item -LiteralPath "$PSScriptRoot\..\mcp\run.ps1" -Destination "$fixture\mcp"
    # Newer hosts export Get-FileHash as a cmdlet. Windows PowerShell needs its own script module too.
    Set-Content -LiteralPath "$module\Microsoft.PowerShell.Utility.psd1" -Value "@{ ModuleVersion = '7.0.0'; NestedModules = 'Microsoft.PowerShell.Commands.Utility.dll'; CmdletsToExport = 'New-Object','ConvertFrom-Json','Get-FileHash','Write-Host' }"
    Set-Content -LiteralPath "$fixture\scripts\check.ps1" -Value @'
$ErrorActionPreference = 'Stop'
if ("$(Split-Path $PSScriptRoot)\Modules" -notin ($env:PSModulePath -split ';')) { throw 'Lost inherited module paths.' }
if ((Get-Command ConvertFrom-Json).Module.Path -ne "$PSHOME\Modules\Microsoft.PowerShell.Utility\Microsoft.PowerShell.Utility.psd1") { throw 'Resolved a different host module.' }
$hash = Get-FileHash -LiteralPath $PSCommandPath
if (-not $hash.Hash) { throw 'File hashing failed.' }
& powershell.exe -NoProfile -NonInteractive -Command "Get-Command Get-FileHash -ErrorAction Stop | Out-Null"
if ($LASTEXITCODE) { throw 'Nested build host cannot hash files.' }
'@
    $env:PSModulePath = "$fixture\Modules;$savedModules"
    $env:COCKPIT_CALL = '{"script":"check","values":{}}'
    & powershell.exe -NoProfile -NonInteractive -File "$fixture\mcp\run.ps1"
    if ($LASTEXITCODE) { throw 'The launcher failed to resolve the Windows PowerShell utilities.' }
    Write-Host 'Launcher module resolution passed.'
} finally {
    $env:PSModulePath = $savedModules
    $env:COCKPIT_CALL = $savedCall
    if ((Resolve-Path -LiteralPath $fixture).Path -eq $fixture) { Remove-Item -LiteralPath $fixture -Recurse -Force }
}
