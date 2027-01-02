# Read-only TFVC plan. No get, reconcile, merge, workspace edits or check-in.
#   .\plan-merge.ps1 -Client Demo-UAT -Changesets 100,103 -Mode Standard
param(
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9_-]+$')][string]$Client,
    [Parameter(Mandatory)][string[]]$Changesets, [string[]]$Excluded,
    [string]$From, [ValidateSet('Quick','Standard','Full')][string]$Mode = 'Standard'
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\azure-devops.ps1"
. "$PSScriptRoot\merge-symbols.ps1"

function Get-Ids([string[]]$Values) {
    $Values -split ',' | Where-Object { $_ } | ForEach-Object {
        if ($_.Trim() -notmatch '^[1-9]\d*$') { throw 'Changeset IDs must be positive integers.' }
        [int]$_
    } | Sort-Object -Unique
}
$chosen = @(Get-Ids $Changesets)
$extra = @(Get-Ids $Excluded)
if (!$chosen -or ($extra | Where-Object { $_ -in $chosen })) { throw 'Select changesets separately from the excluded list.' }
$to = $cfg.tfvc.branch
if (!$From) { $From = $cfg.tfvc.mergeFrom }
foreach ($branch in $From,$to) {
    if (!$branch -or $branch -notmatch '^\$/[^;*?"\\:\x00-\x1f]+/[^;*?"\\:\x00-\x1f]+$' -or
        $branch -match '//|/(?:\.\.?)?(?:/|$)') { throw 'Specify valid TFVC source and receiving branches.' }
}
if ($From -eq $to -or $From.Split('/')[1] -ne $to.Split('/')[1]) { throw 'Choose distinct branches of the same TFVC project.' }

function Get-RevisionSymbols([string]$Branch, [string]$Relative, [int]$Version, [switch]$Exact) {
    $path = "$Branch/Metadata/$Relative"
    $encoded = [Uri]::EscapeDataString($path)
    $response = Invoke-Api "tfvc/items?path=$encoded&versionDescriptor.version=$Version&versionDescriptor.versionType=changeset&includeContent=true&api-version=7.1"
    if ($response.path -ne $path -or $response.version -lt 1 -or $response.version -gt $Version -or
        ($Exact -and $response.version -ne $Version) -or $response.content -isnot [string] -or $response.isSymLink) {
        throw 'Missing content or unexpected TFVC revision.'
    }
    Get-MergeSymbols $Relative $response.content
}

function Get-ChangeFiles([int]$Number) {
    $skip = 0
    $prefix = "$From/Metadata/"
    do {
        $page = @((Invoke-Api "tfvc/changesets/$Number/changes?`$top=1000&`$skip=$skip&api-version=7.1" -Organization).value)
        foreach ($row in $page) {
            if ($row.item.isFolder -or !$row.item.path.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) { continue }
            $relative = $row.item.path.Substring($prefix.Length)
            if ($relative -match '(^|/)\.\.?(/|$)|[\\:\x00-\x1f]' -or $row.item.isSymLink) { throw 'Unexpected metadata path.' }
            @{path=$relative; change=$row.changeType}
        }
        $skip += 1000
    } while ($page.Count -eq 1000)
}

Connect-Tfvc
$partial = @{}
$pending = @()
Push-Location "$clientDir\src"
try {
    Assert-Workspace
    if (Get-Changes) { Write-Host 'UNKNOWN local pending changes. Planning uses committed target files only.' }
    Invoke-Tf @('merge','/candidate','/recursive',"$From/Metadata","$to/Metadata") -Allowed 0,1,100
    foreach ($line in $tfOutput) {
        if ($line -match '^\s*(\d+)(\*?)\s') {
            $number = [int]$Matches[1]
            $partial[$number] = [bool]$Matches[2]
            $pending += $number
        }
    }
    if ($tfExit -or !$pending) { Write-Host 'UNKNOWN candidate coverage. Verify TFVC merge history.' }
} finally { Pop-Location }

# Pin one receiving changeset even if someone checks in while the plan is running.
$inventory = @{}
$targetComplete = $false
$head = 0
try {
    $encoded = [Uri]::EscapeDataString("$to/Metadata")
    $head = [int](Invoke-Api "tfvc/changesets?searchCriteria.itemPath=$encoded&`$top=1&api-version=7.1").value[0].changesetId
    if (!$head) { throw 'Missing target changeset.' }
    $items = (Invoke-Api "tfvc/items?scopePath=$encoded&recursionLevel=full&versionDescriptor.version=$head&versionDescriptor.versionType=changeset&api-version=7.1").value
    foreach ($item in $items) {
        if ($item.isFolder -or $item.deletionId) { continue }
        $prefix = "$to/Metadata/"
        if (!$item.path.StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase) -or $item.version -gt $head -or $item.isSymLink) { throw 'Unexpected receiving revision.' }
        $relative = $item.path.Substring($prefix.Length)
        $key = ($relative.Split('/')[-1] -split '\.')[0]
        if ($relative -match '/Descriptor/') { $key = '#descriptor' }
        $inventory[$key] += @($relative)
    }
    $targetComplete = $inventory.Count -gt 0
} catch { Write-Host 'UNKNOWN receiving inventory. No missing dependency can be confirmed.' }
Write-Host "Review $From -> $to at C$head. Selected $($chosen -join ', '). Mode $Mode."
$others = @($pending | Where-Object { $_ -notin $chosen -and $_ -le $chosen[-1] } | Sort-Object -Unique)
if (!$extra) {
    $extra = @($others | Select-Object -Last 40)
    if ($extra.Count -lt $others.Count) { Write-Host 'UNKNOWN earlier candidates outside the last 40. Supply explicit Excluded IDs to inspect them.' }
}
Write-Host "Excluded candidates inspected: $($extra -join ', ')"
$additions = @{}
$removed = @{}
$uses = @{}
$providers = @{}
$paths = @{}
$partialSelection = $false

foreach ($number in ($chosen + $extra)) {
    $selected = $number -in $chosen
    if ($partial[$number] -or $number -notin $pending) {
        Write-Host "UNKNOWN C$number partially merged or absent from the candidate list."
        if ($selected) { $partialSelection = $true }
    }
    try { $files = @(Get-ChangeFiles $number) }
    catch { Write-Host "UNKNOWN C$number changes unavailable."; if ($selected) { $partialSelection = $true }; continue }
    if (!$files) { Write-Host "UNKNOWN C$number has no files in this source branch."; if ($selected) { $partialSelection = $true }; continue }
    $paths[$number] = @($files | ForEach-Object { "$($_.change) $($_.path)" })
    foreach ($change in $files) {
        $relative = $change.path
        $empty = @{ defines=@{}; uses=@{} }
        if ($change.change -match 'rename' -or $relative -notmatch '\.(xml|label\.txt)$') {
            Write-Host "UNKNOWN C$number $relative is a rename or unsupported format."
            if ($selected) { $partialSelection = $true }
            continue
        }
        try {
            $after = if ($change.change -match 'delete') { $empty } else { Get-RevisionSymbols $From $relative $number -Exact }
            $before = if ($change.change -match '\b(add|branch)\b') { $empty } else { Get-RevisionSymbols $From $relative ($number-1) }
        } catch {
            Write-Host "UNKNOWN C$number $relative. Cannot verify both revisions or parse metadata."
            if ($selected) { $partialSelection = $true }
            continue
        }
        # Only a definition introduced in the chosen delta is provided by this selection.
        foreach ($key in $after.defines.Keys) {
            if ($before.defines[$key]) { continue }
            if ($selected) { $additions[$key] = $number; $removed.Remove($key) }
            else { $providers[$key] += @(@{id=$number;path=$relative}) }
        }
        if (!$selected) { continue }
        foreach ($key in $before.defines.Keys) {
            if (!$after.defines[$key]) { $removed[$key] = $number; $additions.Remove($key) }
        }
        if ($after.dynamic) { Write-Host "UNKNOWN C$number $relative has dynamic references." }
        foreach ($key in $before.uses.Keys) {
            if (!$after.uses[$key]) { $uses.Remove("$relative|$key") }
        }
        foreach ($key in $after.uses.Keys) {
            if (!$before.uses[$key]) { $uses["$relative|$key"] = @{symbol=$key; reason=$after.uses[$key]; id=$number; path=$relative} }
        }
    }
}

$cache = @{}
foreach ($use in $uses.Values | Sort-Object symbol,path) {
    $symbol = $use.symbol
    if ($additions[$symbol] -and !$partialSelection) { continue }
    $owner = ($symbol -split '[:.]')[1]
    if ($symbol -match '^(Package|Model):') { $owner = '#descriptor' }
    $found = $false
    $known = $targetComplete -and !$partialSelection
    foreach ($relative in $inventory[$owner]) {
        if (!$cache.ContainsKey($relative)) {
            try { $cache[$relative] = Get-RevisionSymbols $to $relative $head }
            catch { $cache[$relative] = $null }
        }
        if (!$cache[$relative]) { $known = $false; continue }
        if ($cache[$relative].defines[$symbol]) { $found = $true; break }
    }
    if ($found -and !$removed[$symbol]) { continue }
    $required = "$symbol used by C$($use.id) $($use.path) ($($use.reason))"
    if ($removed[$symbol]) { Write-Host "POTENTIAL $required. Removed by selected C$($removed[$symbol])."; continue }
    if (!$providers[$symbol]) { Write-Host "UNKNOWN $required. Check standard, binary, extension or uninspected definitions."; continue }
    foreach ($provider in $providers[$symbol]) {
        $id = $provider.id
        $level = if ($known -and !$partial[$id] -and $id -in $pending -and $id -lt $use.id -and
            $use.reason -notlike 'possible*' -and !$additions[$symbol]) { 'CONFIRMED' } else { 'POTENTIAL' }
        Write-Host "$level $required. Excluded C$id introduced it in $($provider.path)."
        Write-Host "  C$id would also bring these metadata changes: $($paths[$id] -join ', ')"
    }
}
Write-Host 'Static review only. Check signatures, runtime behavior and unresolved references. No selection or working copy changed.'
switch ($Mode) {
    Quick { Write-Host 'Quick skips local validation only by explicit choice. Prefer Standard for uncertain dependencies.' }
    Standard { Write-Host 'Standard requires a successful local build and applicable automated checks after the merge.' }
    Full { Write-Host 'Full adds a local UI scenario to Standard after the merge.' }
}
