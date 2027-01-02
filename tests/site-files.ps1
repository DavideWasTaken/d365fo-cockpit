# Windows PowerShell 5.1. Use real hard links and a junction in a synthetic site.
$ErrorActionPreference = 'Stop'
$temp = (Resolve-Path -LiteralPath ([IO.Path]::GetTempPath())).Path
$base = Join-Path $temp "cockpit-site-$([guid]::NewGuid())"
try {
    foreach ($folder in 'standard','client','web-a','web-b','outside') {
        [void][IO.Directory]::CreateDirectory("$base\$folder")
    }
    . "$PSScriptRoot\..\scripts\site-files.ps1"
    $standard = "$base\standard"
    $client = "$base\client"
    $site = "$base\web-a"
    $other = "$base\web-b"
    [IO.File]::WriteAllText("$standard\icon.svg", 'shared')
    [IO.File]::WriteAllText("$standard\web.config", 'template')
    [IO.File]::WriteAllText("$client\icon.svg", 'private')
    Add-ToSite $standard $site
    Add-ToSite $standard $other
    if ((Get-Item -LiteralPath "$site\icon.svg").LinkType -ne 'HardLink') { throw 'Fixture did not exercise a hard link.' }
    Add-ToSite $client $site -Copy
    if ([IO.File]::ReadAllText("$standard\icon.svg") -ne 'shared' -or
        [IO.File]::ReadAllText("$other\icon.svg") -ne 'shared' -or
        [IO.File]::ReadAllText("$site\icon.svg") -ne 'private') { throw 'A custom resource overwrote a shared file.' }
    [IO.File]::Delete("$site\web.config")
    New-Item -ItemType HardLink -Path "$site\web.config" -Value "$standard\web.config" | Out-Null
    Add-ToSite $standard $site
    [IO.File]::WriteAllText("$site\web.config", 'configured')
    if ([IO.File]::ReadAllText("$standard\web.config") -ne 'template') { throw 'Site configuration escaped its working copy.' }
    [void][IO.Directory]::CreateDirectory("$client\sub")
    [IO.File]::WriteAllText("$client\sub\icon.svg", 'private')
    New-Item -ItemType Junction -Path "$site\sub" -Value "$base\outside" | Out-Null
    try { Add-ToSite $client $site -Copy; throw 'Unexpected successful write.' }
    catch { if ($_.Exception.Message -notmatch 'link') { throw } }
    if (Test-Path -LiteralPath "$base\outside\icon.svg") { throw 'Site write followed a junction.' }
    Write-Host 'Shared site file and configuration isolation checks passed.'
} finally {
    if ((Resolve-Path -LiteralPath $base).Path -eq $base -and (Split-Path -Parent $base) -eq $temp.TrimEnd('\')) {
        if ((Get-Item -LiteralPath "$base\web-a\sub" -ErrorAction SilentlyContinue).LinkType) { [IO.Directory]::Delete("$base\web-a\sub") }
        Remove-Item -LiteralPath $base -Recurse -Force
    }
}
