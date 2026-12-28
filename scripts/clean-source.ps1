# Moves backup files and XppMetadata folders out of writable packages before check-in.
# Removes empty folders only in working copies without a TFVC branch.
#   .\clean-source.ps1 -Client Contoso
param([Parameter(Mandatory)][string]$Client)
$ErrorActionPreference = 'Stop'
$root = if ($env:D365_ROOT) { $env:D365_ROOT } else { 'C:\D365' }
$clientDir = "$root\clients\$Client"
$source = "$clientDir\src\Metadata"
$cfg = Get-Content "$clientDir\client.json" -Raw | ConvertFrom-Json
$kept = "$clientDir\build\cleaned\$(Get-Date -Format yyyyMMdd-HHmmss)"
$moved = 0
foreach ($p in $cfg.packages) {
    # Leave files in read-only packages in place.
    $found = if ($cfg.readOnly -contains $p) { @() } else { @(Get-ChildItem "$source\$p" -Recurse -File | Where-Object { $_.Name -match '\.backup-\d{4}-\d\d-\d\dT[\d-]+$' }) +
        @(Get-ChildItem "$source\$p" -Directory -Filter XppMetadata) }
    foreach ($item in $found) {
        $target = $kept + $item.FullName.Substring($source.Length)
        New-Item -ItemType Directory -Force (Split-Path $target) | Out-Null
        Move-Item -LiteralPath $item.FullName $target
        $moved++
    }
    # TFVC tracks empty folders. Reconcile would promote their removal to pending deletes.
    if ($cfg.tfvc.branch) { continue }
    # Deepest first, so a folder left with only empty folders goes too.
    Get-ChildItem "$source\$p" -Recurse -Directory | Sort-Object { $_.FullName.Length } -Descending |
        Where-Object { -not [IO.Directory]::EnumerateFileSystemEntries($_.FullName).GetEnumerator().MoveNext() } |
        ForEach-Object { [IO.Directory]::Delete($_.FullName) }
}
Write-Host "$Client : source clean, $moved items moved$(if ($moved) { " to $kept" })"
