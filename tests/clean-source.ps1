# Windows PowerShell 5.1. Exercise source cleanup without a TFVC server.
$ErrorActionPreference = 'Stop'
$previousRoot = $env:D365_ROOT
$temp = (Resolve-Path -LiteralPath ([IO.Path]::GetTempPath())).Path
$root = Join-Path $temp "cockpit-clean-$([guid]::NewGuid())"
New-Item -ItemType Directory -Path $root | Out-Null
try {
    $env:D365_ROOT = $root
    foreach ($name in 'Offline', 'Linked') {
        $clientDir = "$root\clients\$name"
        $source = "$clientDir\src\Metadata"
        $config = @{ packages = @('Shop', 'Vendor'); readOnly = @('Vendor') }
        if ($name -eq 'Linked') { $config.tfvc = @{ branch = '$/Example/Trunk/Release' } }
        New-Item -ItemType Directory -Path "$source\Shop\XppMetadata", "$source\Shop\AxClass",
            "$source\Shop\Empty\Nested", "$source\Vendor\Empty\Nested" | Out-Null
        $config | ConvertTo-Json | Set-Content -LiteralPath "$clientDir\client.json"
        $backup = 'Rule.xml.backup-2025-01-01T10-30-00'
        'source' | Set-Content -LiteralPath "$source\Shop\AxClass\Rule.xml"
        'backup' | Set-Content -LiteralPath "$source\Shop\AxClass\$backup"
        'generated' | Set-Content -LiteralPath "$source\Shop\XppMetadata\Rule.xml"
        'vendor' | Set-Content -LiteralPath "$source\Vendor\$backup"

        & "$PSScriptRoot\..\scripts\clean-source.ps1" -Client $name
        foreach ($package in $config.packages) {
            $empty = "$source\$package\Empty"
            if ($config.tfvc) {
                if (-not (Test-Path -LiteralPath "$empty\Nested" -PathType Container)) { throw "Deleted TFVC folder in $package" }
            } elseif (Test-Path -LiteralPath $empty) { throw "Left empty folders in $package" }
        }
        if ((Get-Content -LiteralPath "$source\Shop\AxClass\Rule.xml") -ne 'source' -or
            (Get-Content -LiteralPath "$source\Vendor\$backup") -ne 'vendor') { throw "$name changed a protected file" }
        $archive = (Get-ChildItem -LiteralPath "$clientDir\build\cleaned" -Directory).FullName
        if ((Test-Path -LiteralPath "$source\Shop\AxClass\$backup") -or (Test-Path -LiteralPath "$source\Shop\XppMetadata") -or
            (Get-Content -LiteralPath "$archive\Shop\AxClass\$backup") -ne 'backup' -or
            (Get-Content -LiteralPath "$archive\Shop\XppMetadata\Rule.xml") -ne 'generated') { throw "$name failed to archive generated files" }
    }
    Write-Host 'Offline source cleanup tests passed.'
} finally {
    $env:D365_ROOT = $previousRoot
    if ((Resolve-Path -LiteralPath $root).Path -eq $root -and (Split-Path -Parent $root) -eq $temp.TrimEnd('\')) {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}
