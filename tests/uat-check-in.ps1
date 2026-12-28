# Windows PowerShell 5.1. Run the real check-in script against a private, offline TFVC fixture.
$ErrorActionPreference = 'Stop'
$temp = (Resolve-Path -LiteralPath ([IO.Path]::GetTempPath())).Path
$root = Join-Path $temp "cockpit-check-in-$([guid]::NewGuid())"
New-Item -ItemType Directory -Path "$root\src", "$root\build" | Out-Null
try {
    Copy-Item -LiteralPath "$PSScriptRoot\..\scripts\check-in.ps1" -Destination $root
    Copy-Item -LiteralPath "$PSScriptRoot\..\scripts\check-in-work-item.ps1" -Destination $root
    'param([string]$Client)' | Set-Content -LiteralPath "$root\clean-source.ps1"
    @'
$devOpsAccount = 'developer'
$clientDir = $PSScriptRoot
$cfg = $fixture.config
$maps = @{ Metadata = "$clientDir\src\Metadata" }
function Connect-Tfvc {}
function Assert-Workspace {}
function Get-PendingChanges { $fixture.changes }
function ConvertTo-BranchPath([string[]]$Paths) {
    foreach ($p in $Paths) { "$($cfg.tfvc.branch)/Metadata/$p" }
}
function Start-Sleep([int]$Seconds) {}
function Invoke-Api($Path, $Method, $Body, $Type, [switch]$Organization) {
    if ($Path.StartsWith('build/builds?')) {
        $result = if ($fixture.mode -eq 'gate-failed') { 'failed' } else { 'succeeded' }
        return @{value=@(@{id=7; reason='checkInShelveset'; repository=@{type='TfsVersionControl'}
            requestedFor=@{id='developer'}; status='completed'; result=$result; sourceVersion='C42'})}
    }
    if ($Path.StartsWith('build/builds/7/timeline?')) {
        return @{records=@(@{name='Check in gated changes'; result='succeeded'; log=@{id=8}})}
    }
    if ($Path.StartsWith('build/builds/7/logs/8?')) {
        return @{value=@('Deleted shelveset Gated_2026-01-02_03.04.05.1234;user@example.invalid')}
    }
    if ($Path.StartsWith('tfvc/changesets?')) { return @{ value = @(@{ changesetId = 42 }) } }
    if ($Path.StartsWith('tfvc/changesets/42/changes?')) {
        if (-not $Organization) { throw 'Expected collection endpoint' }
        $items = @(foreach ($c in $fixture.changes) { @{ item = @{ path = $c.item } } })
        if ($fixture.mode -eq 'wrong-files') { $items[0].item.path = '$/ERP/Other/Unexpected.xml' }
        return @{ value = @($items) }
    }
    if ($Path.StartsWith('tfvc/changesets/42?')) {
        $message = if ($fixture.mode -eq 'wrong-comment') { 'Different' } else { $fixture.comment }
        $author = if ($fixture.mode -eq 'wrong-author') { 'other' } else { 'developer' }
        return @{ changesetId = 42; comment = $message; author = @{ id = $author } }
    }
    if ($Path.StartsWith('wit/workitemtransitions?')) { return @{value=@(@{stateOnTransition='Done'})} }
    if ($Path.StartsWith('wit/workitems/123/comments?')) {
        if ($fixture.mode -eq 'complete' -and !$Path.Contains('continuationToken=')) {
            return @{count=1; continuationToken='next'; comments=@(@{text='Associated with changeset 420: Other'})}
        }
        return @{ count = $fixture.notes.Count; comments = $fixture.notes }
    }
    if (-not $Path.StartsWith('wit/workitems/123?')) { throw "Unexpected API call $Path" }
    if ($Method -eq 'Patch') {
        if ($Body[0].op -ne 'test' -or $Body[0].path -ne '/rev' -or $Body[0].value -ne $fixture.rev) { throw 'Missing revision check' }
        $fixture.patches++
        foreach ($op in $Body | Select-Object -Skip 1) {
            switch ($op.path) {
                '/relations/-' {
                    if ($op.value.url -ne 'vstfs:///VersionControl/Changeset/42' -or $op.value.rel -ne 'ArtifactLink') { throw 'Bad CS link' }
                    $fixture.relations += $op.value
                }
                '/relations/0/attributes/comment' { $fixture.relations[0].attributes.comment = $op.value }
                '/fields/System.History' { $fixture.notes += @{ text = $op.value } }
                '/fields/System.State' { $fixture.state = $op.value }
                default { throw "Unexpected patch $($op.path)" }
            }
        }
        $fixture.rev++
    }
    @{id=123; rev=$fixture.rev; relations=$fixture.relations; fields=@{'System.State'=$fixture.state; 'System.WorkItemType'='Task'; 'System.Title'='Example'}}
}
function Invoke-Tf([string[]]$Command, [int[]]$Allowed) {
    $script:tfExit = 0
    switch ($Command[0]) {
        'difference' { $script:tfOutput = 'example diff' }
        'resolve' {
            if ($Command -notcontains '/preview') { throw 'Expected a conflict check only' }
            $script:tfExit = [int]$fixture.conflict
            $script:tfOutput = 'fixture conflict'
        }
        'checkin' {
            $fixture.sent += @($Command | Where-Object { $_ -like '$/*' })
            $fixture.calls++
            $script:tfOutput = 'Changeset 42'
            if ($fixture.mode -like 'gate*') {
                $script:tfExit = 1
                $script:tfOutput = 'Your check-in has been placed into shelveset Gated_2026-01-02_03.04.05.1234;user@example.invalid and submitted for validation by build pipeline \ERP\Release.'
            }
            if ($fixture.mode -eq 'rejected') { $script:tfExit = 1; $script:tfOutput = 'Rejected by policy' }
        }
        default { throw "Unexpected TFVC command $Command" }
    }
}
'@ | Set-Content -LiteralPath "$root\azure-devops.ps1"

    Copy-Item -LiteralPath "$PSScriptRoot\..\scripts\gated-check-in.ps1" -Destination $root

    function Test-CheckIn(
        [string]$Branch, [string[]]$Kinds, [switch]$SelectFile, [switch]$Conflict,
        [string]$Reject, [string]$Mode = 'direct', [switch]$Resolve,
        [string]$MergeMode, [switch]$TestsNotPassed, [string]$ChangeModeTo,
        [switch]$EditAfterPreview, [switch]$AddUnrelatedEdit
    ) {
        $name = switch ($Branch) { 'DEV' { 'Contoso' } 'CORE' { 'Example' } default { "Contoso-$Branch" } }
        $cfg = @{ name = $name; tfvc = @{ branch = "$/ERP/Trunk/$Branch"; collection = 'https://example.invalid' } }
        if ($Branch -notin 'DEV', 'CORE') {
            $cfg.branchOf = 'Contoso'
            $cfg.tfvc.mergeFrom = '$/ERP/Trunk/DEV'
        }
        $fixture = @{ config = $cfg; conflict = $Conflict.IsPresent; changes = @(); sent = @(); calls = 0; patches = 0
            mode = $Mode; state = 'Active'; rev = 1; relations = @(); notes = @(); comment = 'Example' }
        if ($Mode -like 'gate*') { $fixture.comment += "`r`n***NO_CI***" }
        $verb = if ($Resolve) { 'Resolved' } else { 'Associated' }
        $expectedNote = "$verb with changeset 42: $($fixture.comment)"
        if ($Mode -in 'linked','complete','different-link','different-note','different-action') {
            $fixture.relations += @{ rel='ArtifactLink'; url='vstfs:///VersionControl/Changeset/42'; attributes=@{name='Fixed in Changeset'} }
            if ($Mode -eq 'different-note') { $fixture.notes += @{text='Associated with changeset 42: Another note'} }
            if ($Mode -eq 'different-action') { $fixture.notes += @{text='Resolved with changeset 42: Example'} }
            if ($Mode -eq 'different-link') { $fixture.relations[0].attributes.comment = 'Another label' }
            if ($Mode -eq 'complete') {
                $fixture.relations[0].attributes.comment = 'Example'
                $fixture.notes += @{text=$expectedNote}
            }
        }
        $params = @{ Client = $name; WorkItem = 123; Comment = 'Example' }
        if ($Resolve) { $params.Action = 'Resolve' }
        if ($MergeMode) { $params.MergeMode = $MergeMode }
        if ($TestsNotPassed) { $params.TestsNotPassed = $true }
        foreach ($kind in $Kinds) {
            $relative = "Shop/Shop/AxClass/Rule$($fixture.changes.Count).xml"
            $local = "$root\src\$([IO.Path]::GetFileName($relative))"
            if ($kind -notmatch 'Delete') { '<AxClass />' | Set-Content -LiteralPath $local }
            $fixture.changes += [pscustomobject]@{ type = 'File'; chg = $kind; item = "$($cfg.tfvc.branch)/Metadata/$relative"; local = $local }
        }
        if ($SelectFile) { $params.Files = @($relative) }
        foreach ($phase in 'preview', 'send') {
            $failure = $null
            try { $report = (& "$root\check-in.ps1" @params 6>&1) -join "`n" }
            catch { $failure = $_.Exception.Message }
            if ($Reject) {
                if (-not $failure -or $failure -notmatch $Reject -or $fixture.calls -or $fixture.patches) {
                    throw "$Branch $phase ($Kinds) expected refusal /$Reject/, got '$failure' with $($fixture.sent.Count) files sent."
                }
                # The policy must reject the send path before validating any supplied preview code.
                $params.Code = '00000000'
            } elseif ($phase -eq 'send' -and ($ChangeModeTo -or $EditAfterPreview)) {
                if ($failure -notmatch 'code does not match' -or $fixture.calls -or $fixture.patches) {
                    throw "Stale approval accepted ($MergeMode -> $ChangeModeTo, edit=$EditAfterPreview): $failure"
                }
            } elseif ($phase -eq 'send' -and $Mode -in 'gate-failed','wrong-files','wrong-comment','wrong-author','rejected','different-link','different-note','different-action') {
                $pattern = @{
                    'different-link'='different link comment'; 'different-note'='different Discussion'; 'different-action'='different Discussion'
                    'gate-failed'='No gated build confirmed'; 'wrong-files'='approved branch and paths'
                    'wrong-comment'='different comment'; 'wrong-author'='changeset or author'; rejected='Rejected by policy'
                }[$Mode]
                if (!$failure -or $failure -notmatch $pattern -or $fixture.calls -ne 1 -or $fixture.patches) { throw "Unsafe send: $Mode $failure" }
            } elseif ($failure) { throw "$Branch $phase failed ($Kinds): $failure" }
            elseif ($phase -eq 'preview') {
                if ($fixture.calls -or $fixture.patches -or $report -notmatch "Discussion.*$verb with changeset" -or $report -notmatch '-Code ([A-F0-9]{8})') {
                    throw "Unexpected preview for $Branch ($Kinds): $report"
                }
                $params.Code = $Matches[1]
                if ($MergeMode -and $report -notmatch "Merge mode\s+$MergeMode\b") { throw "Preview missing mode $MergeMode" }
                if ($MergeMode -eq 'Quick') {
                    foreach ($word in 'SKIPPED', 'build', 'database sync', 'SysTest', 'UI') {
                        if ($report -notmatch $word) { throw "Quick preview missing $word" }
                    }
                    if ($report -match 'older test result') { throw 'Quick reused a previous test result' }
                } elseif ((Test-Path -LiteralPath "$root\build\tests.txt") -and $report -notmatch 'older test result') {
                    throw 'A regular preview lost the recorded test result'
                }
                if ($ChangeModeTo) { $params.MergeMode = $ChangeModeTo }
                if ($EditAfterPreview) { '<AxClass>Changed</AxClass>' | Set-Content -LiteralPath $fixture.changes[0].local }
                if ($AddUnrelatedEdit) {
                    $fixture.changes += [pscustomobject]@{
                        type = 'File'; chg = 'Edit'; item = "$($cfg.tfvc.branch)/Metadata/Shop/Shop/AxClass/Other.xml"
                    }
                    $Reject = 'outside the merge'
                }
            } else {
                if ($fixture.calls -ne 1 -or ($fixture.sent -join '|') -ne (($fixture.changes | ForEach-Object { $_.item }) -join '|')) { throw 'Expected exactly one submission with all files' }
                if ($fixture.patches -ne [int]($Mode -ne 'complete') -or $fixture.relations.Count -ne 1 -or $fixture.notes.Count -ne 1) { throw "Duplicate or missing work item update: $Mode" }
                if ($fixture.notes[0].text -cne $expectedNote -or $fixture.relations[0].attributes.comment -cne ($fixture.comment -replace '\r?\n',' ')) { throw "Incorrect comment: $Mode" }
                if ($fixture.state -ne $(if ($Resolve) {'Done'} else {'Active'})) { throw 'Wrong state' }
            }
        }
    }

    Test-CheckIn DEV 'Edit' -SelectFile
    Test-CheckIn CORE 'Edit' -SelectFile
    Test-CheckIn UAT @('Merge, Edit', 'Merge, Branch', 'Merge, Delete')
    Test-CheckIn UAT 'Merge, Edit' -Conflict -Reject 'conflict'
    Test-CheckIn UAT 'Edit' -SelectFile -Reject 'merge-only'
    Test-CheckIn TEST 'Edit' -Reject 'merge-only'
    Test-CheckIn UAT @('Merge, Edit', 'Edit') -Reject 'merge-only'
    Test-CheckIn uAt @('Merge, Edit', 'Edit') -SelectFile -Reject 'merge-only'
    Test-CheckIn TEST @('Merge, Edit', 'Merge, Branch') -SelectFile -Reject 'merge-only'
    Test-CheckIn DEV 'Edit' -SelectFile -Resolve
    foreach ($case in 'gated','gate-failed','rejected','wrong-files','wrong-comment','wrong-author','linked','complete','different-link','different-note','different-action') {
        Test-CheckIn UAT 'Merge, Edit' -Mode $case
    }

    # A Quick merge must leave the local copy unbuilt and untested for the next operation.
    New-Item -ItemType Directory -Path "$root\run" | Out-Null
    New-Item -ItemType File -Path "$root\run\database-ready", "$root\build\needs-build", "$root\build\needs-test" | Out-Null
    'older test result' | Set-Content -LiteralPath "$root\build\tests.txt"
    Test-CheckIn UAT @('Merge, Edit','Merge, Branch','Merge, Delete') -MergeMode Quick -Mode gated
    Test-CheckIn DEV 'Edit Merge' -MergeMode Quick
    Test-CheckIn UAT 'Merge, Edit' -MergeMode Quick -Mode gate-failed
    Test-CheckIn UAT 'Merge, Edit' -MergeMode Quick -EditAfterPreview
    Test-CheckIn UAT 'Merge, Edit' -MergeMode Quick -AddUnrelatedEdit
    Test-CheckIn UAT @() -MergeMode Quick -Reject 'No pending TFVC merge'
    Test-CheckIn UAT 'Merge, Edit' -MergeMode Quick -Conflict -Reject 'conflict'
    Test-CheckIn UAT 'Merge, Edit' -MergeMode Quick -TestsNotPassed -Reject 'TestsNotPassed|test.*(override|exception)'
    foreach ($branch in 'DEV','UAT') {
        Test-CheckIn $branch 'Edit' -MergeMode Quick -Reject 'merge'
        Test-CheckIn $branch @('Edit Merge','Edit') -MergeMode Quick -Reject 'merge'
        Test-CheckIn $branch 'Edit Merge' -SelectFile -MergeMode Quick -Reject 'merge|file'
    }
    Test-CheckIn DEV 'Edit' -SelectFile -Reject 'green build'
    Test-CheckIn DEV 'Edit' -SelectFile -TestsNotPassed -Reject 'green build'
    Test-CheckIn UAT 'Edit Merge' -Reject 'green build'
    foreach ($choice in 'Standard','Full') {
        Test-CheckIn UAT 'Edit Merge' -MergeMode $choice -Reject 'green build'
    }
    Remove-Item -LiteralPath "$root\build\needs-build"
    foreach ($choice in 'Standard','Full') {
        Test-CheckIn UAT 'Edit Merge' -MergeMode $choice -Reject 'tests.*did not pass'
    }
    Remove-Item -LiteralPath "$root\build\needs-test"
    # With all local checks satisfied, only the approved mode and content may be sent.
    foreach ($choice in 'Quick','Standard','Full') {
        Test-CheckIn UAT 'Edit Merge' -MergeMode $choice
        Test-CheckIn DEV 'Edit' -SelectFile -MergeMode $choice -Reject 'merge|file'
        Test-CheckIn DEV @('Edit Merge','Edit') -MergeMode $choice -Reject 'merge'
        foreach ($other in 'Quick','Standard','Full') {
            if ($other -ne $choice) { Test-CheckIn UAT 'Edit Merge' -MergeMode $choice -ChangeModeTo $other }
        }
    }
    Test-CheckIn CORE 'Edit' -SelectFile
    Write-Host 'Offline branch check-in tests passed.'
} finally {
    if ((Resolve-Path -LiteralPath $root).Path -eq $root -and (Split-Path -Parent $root) -eq $temp.TrimEnd('\')) {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}
