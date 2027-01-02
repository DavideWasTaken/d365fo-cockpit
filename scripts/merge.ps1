# Moves changes from one branch of a client to another. It works on this PC only: check-in.ps1 sends the result.
# The client is the one that receives, such as Contoso-UAT made by add-branch.ps1.
#   .\merge.ps1 -Client Contoso-UAT                              what the other branch has and this one does not
#   .\merge.ps1 -Client Contoso-UAT -WorkItem 1234               only the changesets of this work item
#   .\merge.ps1 -Client Contoso-UAT -Action Apply -Changesets 501,507
#   .\merge.ps1 -Client Contoso-UAT -Action Resolved -Files ContosoExt/ContosoExt/AxClass/CreditCheck.xml   after editing a file in conflict
#   .\merge.ps1 -Client Contoso-UAT -Action Undo
#   -From '$/ERP/Trunk/UAT' merges from another branch, for example to bring a hotfix back.
param(
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9_-]+$')][string]$Client,
    [ValidateSet('List', 'Apply', 'Resolved', 'Undo')][string]$Action = 'List',
    [string[]]$Changesets,
    [int]$WorkItem,
    [string[]]$Files,        # full paths, or paths under Metadata
    [switch]$TakeSource,     # with Resolved: take the file of the other branch as it is
    [ValidatePattern('^\$/[^;*?"]+[^;*?"/]$')][string]$From
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\azure-devops.ps1"
Connect-Tfvc
$to = $cfg.tfvc.branch
if (-not $From) { $From = $cfg.tfvc.mergeFrom }
if (-not $From) { throw "$Client does not say which branch it receives changes from. Give it with -From." }
if ($From -eq $to) { throw "$From is the branch of $Client itself." }
$details = "$clientDir\build\merge"

# Changesets of one folder or file that were never merged, oldest first. TF.exe marks the partly merged ones with a star.
function Get-Candidates([string]$Path) {
    Invoke-Tf @('merge', '/candidate', '/recursive', "$From/$Path", "$to/$Path") -Allowed 0, 1, 100
    $tfOutput | Where-Object { $_ -match '^(\d+)(\*?)\s' } | ForEach-Object { [pscustomobject]@{ id = [int]$Matches[1]; partly = [bool]$Matches[2] } } | Sort-Object id
}

# Files that wait for a decision, as paths under the branch.
function Get-Conflicts {
    Invoke-Tf (@('resolve', '/preview', '/recursive') + @($maps.Values)) -Allowed 0, 1, 100
    if ($tfExit -ne 0) { $tfOutput | Where-Object { $_ -match '^(Metadata\\.+?): ' } | ForEach-Object { $Matches[1].Replace('\', '/') } }
}

function Undo-Merge {
    $pending = @(Get-Changes)
    if (!$pending) { return }
    $prefix = "$to/Metadata/"
    foreach ($c in $pending) {
        if ($c.chg -notmatch '\bMerge\b' -or !$c.item.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase) -or
            $c.item -match '(^|/)\.\.?(/|$)|[\\:*?;]') {
            throw "$Client has pending changes outside the merge. Review them before undo."
        }
    }
    $new = @($pending | Where-Object { $_.chg -match '\b(Branch|Add)\b' } | ForEach-Object {
        $relative = $_.item.Substring($prefix.Length).Replace('/', '\')
        $path = "$clientDir\src\Metadata\$relative"
        if ($_.local -ne $path) { throw 'Unexpected path for a merge addition. Undo stopped.' }
        for ($entry = $path; $entry -ne $clientDir; $entry = Split-Path -Parent $entry) {
            if ((Test-Path -LiteralPath $entry) -and ([IO.File]::GetAttributes($entry) -band [IO.FileAttributes]::ReparsePoint)) {
                throw 'Unexpected link in the merge path. Undo stopped.'
            }
        }
        $path
    } | Sort-Object Length -Descending)
    Set-TfvcSourceDirty
    Invoke-Tf (@('undo') + @($pending | ForEach-Object { $_.item })) -Allowed 0, 1
    if (Get-Changes) { throw "$Client : some changes could not be undone. See Pending Changes in Visual Studio." }
    # TFVC can leave additions on disk. Keep them outside the workspace so they cannot be promoted again.
    $kept = "$clientDir\build\undone\$([guid]::NewGuid())"
    foreach ($path in $new) {
        if (Test-Path -LiteralPath $path -PathType Leaf) {
            $target = $kept + $path.Substring("$clientDir\src\Metadata".Length)
            [void][IO.Directory]::CreateDirectory((Split-Path -Parent $target))
            [IO.File]::Move($path, $target)
            Write-Host "  Kept local addition at $target"
        } elseif ((Test-Path -LiteralPath $path) -and !(Get-ChildItem -LiteralPath $path -Force)) {
            [IO.Directory]::Delete($path)
        }
    }
}

Push-Location "$clientDir\src"
try {
    Assert-Workspace

    if ($Action -eq 'List') {
        $found = @(Get-Candidates 'Metadata' | Group-Object id | ForEach-Object { $_.Group[0] } | Sort-Object id)
        if ($WorkItem) {
            $item = Invoke-Api "wit/workitems/$($WorkItem)?`$expand=relations&api-version=7.1"
            $linked = @($item.relations | Where-Object { $_.url -match '^vstfs:///VersionControl/Changeset/(\d+)$' } | ForEach-Object { [int]($_.url -replace '^.*/') })
            Write-Host "$Client : work item $WorkItem  $($item.fields.'System.WorkItemType'): $($item.fields.'System.Title')"
            $found = @($found | Where-Object { $linked -contains $_.id })
        }
        if (-not $found) { Write-Host "$Client : nothing to merge from $From"; return }
        Write-Host "$Client : $($found.Count) changesets to merge, $From -> $to"
        $shown = @($found | Select-Object -Last 40)
        if ($shown.Count -lt $found.Count) { Write-Host "  The latest 40 are shown. Use -WorkItem to find older ones: $(@($found | Select-Object -First ($found.Count - 40) | ForEach-Object id) -join ', ')" }
        foreach ($c in $shown) {
            $set = Invoke-Api "tfvc/changesets/$($c.id)?includeWorkItems=true&maxCommentLength=200&api-version=7.1"
            $items = @($set.workItems | Where-Object { $_ } | ForEach-Object { "$($_.id) $($_.title)" }) -join '; '
            Write-Host "  $($c.id)$(if ($c.partly) { ' (partly merged)' })  $(([datetime]$set.createdDate).ToString('yyyy-MM-dd'))  $($set.author.displayName)  $($set.comment)  [$(if ($items) { "work item $items" } else { 'no work item' })]"
        }
        return
    }

    if ($Action -eq 'Undo') {
        if (-not (Get-Changes | Where-Object { $_.chg -match '\bMerge\b' })) { throw "$Client has no merge to undo." }
        Undo-Merge
        Write-Host "$Client : merge undone, the source is as on the server"
        return
    }

    if ($Action -eq 'Resolved') {
        $waiting = @(Get-Conflicts)
        foreach ($file in ConvertTo-BranchPath $Files) {
            $path = $file.Substring($to.Length + 1)
            if ($waiting -notcontains $path) { throw "$path has no conflict. In conflict: $($waiting -join ', ')" }
            Set-TfvcSourceDirty
            Invoke-Tf @('resolve', "$clientDir\src\$($path.Replace('/', '\'))", "/auto:$(if ($TakeSource) { 'TakeTheirs' } else { 'KeepYours' })")
            Write-Host "  resolved, $(if ($TakeSource) { "as in $From" } else { 'as it is on this PC' }): $path"
        }
        $waiting = @(Get-Conflicts)
        Write-Host "$Client : $(if ($waiting) { "still in conflict: $($waiting -join ', ')" } else { 'no conflicts left. Standard is recommended after conflict resolution.' })"
        return
    }

    # --- Apply
    $chosen = @($Changesets -split ',' | Where-Object { "$_".Trim() } | ForEach-Object { [int]$_ } | Sort-Object -Unique)
    if (-not $chosen) { throw 'Give the changesets to merge with -Changesets.' }
    & "$PSScriptRoot\clean-source.ps1" -Client $Client
    $pending = @(Get-PendingChanges)
    if ($pending) { throw "$Client has pending changes. Check them in or undo them first, so the merge stays apart: $(@($pending | ForEach-Object { $_.item }) -join ', ')" }
    Set-TfvcSourceDirty
    Invoke-Tf (@('get') + @($maps.Values) + '/recursive')   # a merge starts from the latest source

    $candidates = [ordered]@{}
    $candidates['Metadata'] = @(Get-Candidates 'Metadata' | ForEach-Object id)
    $missing = @($chosen | Where-Object { @($candidates.Values | ForEach-Object { $_ }) -notcontains $_ })
    if ($missing) { throw "Not waiting to be merged from $From : $($missing -join ', '). Nothing changed." }

    # What each file gets, and what it leaves behind.
    $changes = foreach ($id in $chosen) {
        $skip = 0
        do {
            $page = @((Invoke-Api "tfvc/changesets/$id/changes?`$top=1000&`$skip=$skip&api-version=7.1" -Organization).value)
            $page | Where-Object { -not $_.item.isFolder -and $_.item.path -match ('^' + [regex]::Escape($From) + '/(Metadata/.+)$') } |
                ForEach-Object { [pscustomobject]@{ id = $id; path = $_.item.path.Substring($From.Length + 1); type = $_.changeType } }
            $skip += 1000
        } while ($page.Count -eq 1000)
    }
    $perFile = foreach ($g in $changes | Group-Object path) {
        $all = @(Get-Candidates $g.Name | ForEach-Object id)
        $mine = @($all | Where-Object { $chosen -contains $_ })
        if (-not $mine) { continue }
        [pscustomobject]@{ path = $g.Name; first = $mine[0]; last = $mine[-1]
            between = @($all | Where-Object { $_ -gt $mine[0] -and $_ -lt $mine[-1] -and $mine -notcontains $_ }); older = @($all | Where-Object { $_ -lt $mine[0] }) }
    }
    $between = @($perFile | Where-Object { $_.between })
    if ($between) {
        throw "Other changesets sit between the chosen ones on the same file, so they cannot be merged in one check-in: $(@($between | ForEach-Object { "$($_.path) also has $($_.between -join ', ')" }) -join '; '). Add those changesets, or merge and check in the chosen ones one at a time. Nothing changed."
    }

    if (Test-Path $details) { Remove-Item "$details\*" -Recurse -Force }
    New-Item -ItemType Directory -Force $details | Out-Null
    try {
        foreach ($top in $candidates.Keys) {
            $mine = @($candidates[$top] | Where-Object { $chosen -contains $_ })
            if (-not $mine) { continue }
            $run = @($candidates[$top] | Where-Object { $_ -ge $mine[0] -and $_ -le $mine[-1] })
            if ($run.Count -eq $mine.Count) {
                Invoke-Tf @('merge', '/recursive', "/version:C$($mine[0])~C$($mine[-1])", "$From/$top", "$to/$top") -Allowed 0, 1
                continue
            }
            # Changesets that stay out sit between the chosen ones, so it goes file by file.
            $renamed = @($changes | Where-Object { $_.path -like "$top/*" -and $_.type -match 'rename' })
            if ($renamed) { throw "Changeset $(@($renamed.id | Select-Object -Unique) -join ', ') renames files: merge it on its own." }
            foreach ($f in $perFile | Where-Object { $_.path -like "$top/*" }) {
                Invoke-Tf @('merge', "/version:C$($f.first)~C$($f.last)", "$From/$($f.path)", "$to/$($f.path)") -Allowed 0, 1
            }
        }
    } catch { $why = $_; Undo-Merge; throw "$why The merge was undone." }

    $merged = @(Get-Changes)
    if (-not $merged) { Write-Host "$Client : these changesets bring nothing new to $to"; return }
    $conflicts = @(Get-Conflicts)
    Write-Host "$Client : merged on this PC, nothing was sent. $From -> $to, changesets $($chosen -join ', ')"
    $merged | Where-Object { $_.type -ne 'Folder' -and $conflicts -notcontains $_.item.Substring($to.Length + 1) } | ForEach-Object { Write-Host "  $($_.chg)  $($_.item)" }
    foreach ($f in $perFile | Where-Object { $_.older }) {
        Write-Host "  CHECK $($f.path): changesets $($f.older -join ', ') are older, touch the same file and stay behind"
    }
    $number = 0
    foreach ($path in $conflicts) {
        $number++
        $f = $perFile | Where-Object { $_.path -eq $path }
        Write-Host "  CONFLICT $path"
        Write-Host "    here          $clientDir\src\$($path.Replace('/', '\'))"
        if (-not $f) { continue }
        $name = "$details\$number-$(Split-Path $path -Leaf)"
        Invoke-Tf @('view', "$From/$path;C$($f.last)", "/output:$name", $server) -Allowed 0, 1, 100
        if (Test-Path $name) { Write-Host "    other branch  $name" }
        Invoke-Tf @('difference', "$From/$path;C$($f.first - 1)", "$From/$path;C$($f.last)", '/format:unified', '/ignoreeol') -Allowed 0, 1, 100
        [IO.File]::WriteAllLines("$name.diff", [string[]]@($tfOutput))
        Write-Host "    what changed  $name.diff"
    }
    if ($conflicts) { Write-Host "$Client : $($conflicts.Count) files in conflict. Edit each one here, then run the same command with -Action Resolved" }
} finally { Pop-Location }
