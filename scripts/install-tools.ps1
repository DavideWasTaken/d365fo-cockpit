# Installs Node.js and the MCP server in the tools folder. Nothing is installed in Windows.
#   .\install-tools.ps1
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$root = if ($env:D365_ROOT) { $env:D365_ROOT } else { 'C:\D365' }
$nodeVersion = 'v24.24.0'
$mcpVersion = '1.28.0'
$node = "$root\tools\node24"
if (-not (Test-Path "$node\node.exe")) {
    $name = "node-$nodeVersion-win-x64"
    $tmp = "$root\tools\download"
    New-Item -ItemType Directory -Force $tmp | Out-Null
    Invoke-WebRequest -UseBasicParsing "https://nodejs.org/dist/$nodeVersion/$name.zip" -OutFile "$tmp\$name.zip"
    $sums = (Invoke-WebRequest -UseBasicParsing "https://nodejs.org/dist/$nodeVersion/SHASUMS256.txt").Content
    $expected = [regex]::Match($sums, "([0-9a-f]{64})\s+$([regex]::Escape("$name.zip"))").Groups[1].Value
    if (-not $expected -or (Get-FileHash "$tmp\$name.zip").Hash -ne $expected) { throw 'The Node.js download does not match its official checksum.' }
    Expand-Archive "$tmp\$name.zip" $tmp -Force
    Move-Item "$tmp\$name" $node
    Remove-Item "$tmp\$name.zip"
}
if (-not (Test-Path "$root\tools\mcp\node_modules\d365fo-mcp\dist\index.js")) {
    $env:Path = "$node;$env:Path"
    & "$node\npm.cmd" install --prefix "$root\tools\mcp" "d365fo-mcp@$mcpVersion" --no-fund --no-audit
    if ($LASTEXITCODE -ne 0) { throw 'npm could not install the MCP server.' }
}
Write-Host "Tools ready in $root\tools"
