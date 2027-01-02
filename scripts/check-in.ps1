# Checks in one change and links it to a work item. Unrelated files allow diff review only. Always in two steps:
#   .\check-in.ps1 -Client Contoso -WorkItem 1234 -Comment "Block orders above the credit limit" -Files ContosoExt/ContosoExt/AxClass/CreditCheck.xml                 shows what would be sent, and a code
#   .\check-in.ps1 -Client Contoso -WorkItem 1234 -Comment "Block orders above the credit limit" -Files ContosoExt/ContosoExt/AxClass/CreditCheck.xml -Code 1A2B3C4D  sends it
# The code belongs to exactly these files, this work item, this action and this comment. A person says yes between the two steps.
# Both actions link the work item and add the final changeset comment to Discussion. Only Resolve changes state.
param(
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9_-]+$')][string]$Client,
    [Parameter(Mandatory)][ValidateRange(1, [int]::MaxValue)][int]$WorkItem,
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$Comment,
    [string[]]$Files,   # full paths, or paths under Metadata. The files of a merge are always all included
    [ValidateSet('Associate', 'Resolve')][string]$Action = 'Associate',
    [ValidateSet('Quick', 'Standard', 'Full')][string]$MergeMode,   # only for this complete TFVC merge
    [switch]$TestsNotPassed,   # only when the user, told that the tests did not pass, wants to send the change anyway
    [string]$Code
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\azure-devops.ps1"
. "$PSScriptRoot\check-in-work-item.ps1"
. "$PSScriptRoot\gated-check-in.ps1"
. "$PSScriptRoot\build-state.ps1"
# The primary working copy owns ordinary check-ins. add-branch records its name and branch.
$mergeOnly = $cfg.branchOf -or $cfg.tfvc.mergeFrom
$quick = $MergeMode -eq 'Quick'
if ($MergeMode -and $Files) { throw 'A merge mode requires the whole merge. Omit -Files. Nothing was sent.' }
if ($quick -and $TestsNotPassed) { throw 'Quick skips local checks. Do not combine it with -TestsNotPassed.' }
if ($mergeOnly -and $Files) {
    throw "$Client ($($cfg.tfvc.branch)) is merge-only. Use $($cfg.branchOf) ($($cfg.tfvc.mergeFrom)) for ordinary check-ins. Submit a complete merge without -Files. Nothing was sent."
}
Connect-Tfvc
$journal = "$clientDir\check-in-pending.json"
if (Test-Path -LiteralPath $journal) { throw 'A previous check-in is unverified. Run resume_check_in. Do not resubmit.' }
$receipt = $null
if ($quick) {
    # Keep both dirty markers. A successful server build does not update the local binaries or database.
    $tests = 'SKIPPED for this Quick merge: local build, database sync, SysTest and UI. Azure DevOps policies still apply.'
} else {
    if (Test-Path "$clientDir\build\needs-build") { throw "$Client has changes without a green build. Run build.ps1 -Client $Client -Changed first." }
    $receipt = Assert-CurrentBuild $clientDir
    if (Test-Path -LiteralPath "$clientDir\run\sync-incomplete") { throw 'Database synchronization was interrupted. Run build_and_test before check-in.' }
    $tests = if (-not (Test-Path "$clientDir\run\database-ready")) { 'NOT RUN: this client has no local database' }
        else {
            Assert-CurrentDatabase $clientDir $receipt | Out-Null
            $ordinary = Get-TestSummary $clientDir $receipt
            $suite = Get-RegressionSummary $clientDir $receipt
            if ($suite -like 'NOT PASSED*') { "$suite. Change tests $ordinary" }
            elseif ($suite) { "$ordinary. $suite" }
            else { $ordinary }
        }
    if ($tests -like 'NOT PASSED*' -and -not $TestsNotPassed) { throw "The tests of $Client did not pass since the last change. Run run-tests.ps1 -Client $Client first. Nothing was sent." }
}
$item = Invoke-Api "wit/workitems/$($WorkItem)?api-version=7.1"
$state = $item.fields.'System.State'
$newState = if ($Action -eq 'Resolve') { (Invoke-Api "wit/workitemtransitions?ids=$WorkItem&action=checkin&api-version=7.1" -Organization).value[0].stateOnTransition }
if ($Action -eq 'Resolve' -and (-not $newState -or $newState -eq $state)) { throw "Work item $WorkItem is $state, and a check-in cannot resolve it from there. Use Associate. Nothing was sent." }
& "$PSScriptRoot\clean-source.ps1" -Client $Client

Push-Location "$clientDir\src"
$commentFile = "$clientDir\build\check-in-comment-$([guid]::NewGuid()).txt"
$lock = $null
try {
    if ($Code) {
        $lock = [IO.File]::Open("$clientDir\check-in.lock", 'OpenOrCreate', 'ReadWrite', 'None')
        if (Test-Path -LiteralPath $journal) { throw 'A previous check-in is unverified. Run resume_check_in. Do not resubmit.' }
    }
    Assert-Workspace
    $changes = @(Get-PendingChanges)
    if (-not $changes -and $MergeMode) { throw 'No pending TFVC merge. Nothing was sent.' }
    if (-not $changes) { Write-Host "$Client : nothing to check in"; return }
    # Check every pending item on both preview and send, before filtering the list.
    $merge = @($changes | Where-Object { $_.chg -match '\bMerge\b' } | ForEach-Object { $_.item })
    if ($merge -and $Files) { throw 'This workspace contains a pending merge. A file selection cannot include it. Nothing was sent.' }
    if ($mergeOnly -or $MergeMode -or $merge) {
        $ordinary = @($changes | Where-Object { $_.chg -notmatch '\bMerge\b' })
        if ($ordinary) {
            if ($MergeMode -or !$mergeOnly) { throw "Merge mode requires every pending item to carry the TFVC Merge flag. Outside the merge: $($ordinary.item -join ', '). Nothing was sent." }
            throw "$Client ($($cfg.tfvc.branch)) is merge-only. These changes are outside the merge: $($ordinary.item -join ', '). Use $($cfg.branchOf) ($($cfg.tfvc.mergeFrom)) for ordinary changes. Nothing was sent."
        }
    }

    # Only the files of this change go. A new folder goes with its first file.
    $wanted = @(ConvertTo-BranchPath $Files)
    # A merge goes as a whole: the server records it file by file, and half of it would look done.
    if ($merge) {
        Invoke-Tf (@('resolve', '/preview', '/recursive') + @($maps.Values)) -Allowed 0, 1, 100
        if ($tfExit -ne 0) { throw "The merge still has conflicts: $($tfOutput -join ' '). Nothing was sent." }
        $wanted = $merge
    }
    if (-not $wanted) { throw 'Give the files of this change with -Files. Nothing was sent.' }
    $unknown = @($wanted | Where-Object { @($changes | ForEach-Object { $_.item }) -notcontains $_ })
    if ($unknown) { throw "These files have no pending change: $($unknown -join ', '). Pending now: $(@($changes | Where-Object { $_.type -ne 'Folder' } | ForEach-Object { $_.item }) -join ', '). Nothing was sent." }
    if (!$merge -and ($changes | Where-Object { $_.type -eq 'Folder' -and $wanted -contains $_.item })) {
        throw 'Select individual files. New parent folders are added automatically.'
    }
    $all = $changes
    $changes = @($all | Where-Object { $folder = "$($_.item)/"; $wanted -contains $_.item -or
        ($_.type -eq 'Folder' -and $_.chg -match '\bAdd\b' -and ($wanted | Where-Object { $_.StartsWith($folder, [StringComparison]::OrdinalIgnoreCase) })) })
    $selected = @($changes | ForEach-Object { $_.item })
    $others = @($all | Where-Object { $selected -notcontains $_.item } | ForEach-Object { "$($_.chg)  $($_.item)" } | Sort-Object)
    if ($others -and $Code) { throw 'Isolate the selected files and rebuild before check-in. Nothing was sent.' }
    $blocked = @($changes | Where-Object { $path = $_.item; $_.chg -notmatch '\bMerge\b' -and ($cfg.readOnly | Where-Object { $_ -and $path -like "$($cfg.tfvc.branch)/Metadata/$_/*" }) })
    if ($blocked) { throw "Read-only packages were changed: $(@($blocked | ForEach-Object { $_.item }) -join ', ')" }

    $lines = @($changes | Sort-Object { $_.item } | ForEach-Object { "$($_.chg)  $($_.item)" })
    $contents = foreach ($c in $changes | Sort-Object { $_.item }) {
        if ($c.type -ne 'Folder' -and $c.chg -notmatch '\bDelete\b') {
            if (!$c.local -or !(Test-Path -LiteralPath $c.local -PathType Leaf)) { throw "Missing pending file $($c.item)." }
            (Get-FileHash -LiteralPath $c.local).Hash
        }
    }
    $verb = if ($newState) { 'Resolved' } else { 'Associated' }
    $discussion = "$verb with changeset <id>: $Comment"
    $approval = @($Client, $cfg.tfvc.collection, $cfg.tfvc.branch, $devOpsAccount, $WorkItem, $Action, $state, $newState,
        $Comment, $discussion, $MergeMode.ToLowerInvariant(), $receipt.id, $TestsNotPassed.IsPresent, $tests) + $lines + $contents
    $expected = (Get-CheckInHash (ConvertTo-Json -InputObject $approval -Compress)).Substring(0, 8)

    Write-Host "$Client : $($cfg.tfvc.collection) $($cfg.tfvc.branch)"
    $lines | ForEach-Object { Write-Host "  $_" }
    if ($others) {
        Write-Host '  REVIEW ONLY. Other pending files were present during validation:'
        $others | ForEach-Object { Write-Host "    $_" }
    }
    Write-Host "  Work item  $WorkItem  $($item.fields.'System.WorkItemType'): $($item.fields.'System.Title')"
    if ($MergeMode) { Write-Host "  Merge mode $MergeMode" }
    Write-Host "  Action     $(if ($newState) { "Resolve: $state -> $newState" } else { "Associate: it stays $state" })"
    Write-Host "  Comment    $Comment"
    Write-Host "  Discussion $discussion"
    Write-Host "             Uses the final server comment, including ***NO_CI*** if added by a gate."
    if (!$others) { Write-Host "  Tests      $tests" }
    if (-not $Code) {
        # What changes in each file, for the summary the user reads before saying yes.
        $diff = foreach ($c in $changes) {
            if ($c.type -eq 'Folder') { continue }
            "=== $($c.chg)  $($c.item)"
            if ($c.chg -match '\b(Add|Branch)\b') { Get-Content -LiteralPath $c.local -Encoding UTF8 }
            elseif ($c.chg -match '\bEdit\b') { Invoke-Tf @('difference', $c.local, '/format:unified') -Allowed 0, 1, 100; $tfOutput }
        }
        [IO.File]::WriteAllLines("$clientDir\build\check-in.diff", [string[]]@($diff))
        Write-Host "  Changes    $clientDir\build\check-in.diff"
        if ($others) { throw 'Isolate the selected files in a clean working copy and validate again. No approval code issued.' }
        Write-Host "Nothing was sent. After the user's yes, run the same command with -Code $expected"; return
    }
    if ($Code -ne $expected) { throw 'The code does not match the preview. Check the branch, files, merge mode, tests, work item, action and comment. Nothing was sent.' }
    if (!$quick -and (Assert-CurrentBuild $clientDir).id -ne $receipt.id) { throw 'Build changed during validation. Nothing was sent.' }

    [IO.File]::WriteAllText($commentFile, $Comment, (New-Object Text.UTF8Encoding $true))
    $submitted = [DateTime]::UtcNow
    $record = [ordered]@{
        client = $Client; collection = $cfg.tfvc.collection; branch = $cfg.tfvc.branch; account = $devOpsAccount
        workItem = $WorkItem; action = $Action; state = $state; newState = $newState; paths = $selected
        commentHash = Get-CheckInHash (($Comment -replace '\r\n?', "`n").TrimEnd())
        submittedUtc = $submitted.ToString('o'); shelvesetHash = $null; changeset = $null
    }
    Save-CheckInJournal $record -New
    Invoke-Tf (@('checkin','/noautoresolve') + $selected + "/comment:@$commentFile") -Allowed 0, 1
    $answer = $tfOutput -join ' '
    $gated = $answer -match '\b(Gated_\d{4}-\d\d-\d\d_\d\d\.\d\d\.\d\d\.\d+;[^\s;]+)'
    if ($gated) {
        $shelveset = $Matches[1]
        $record.shelvesetHash = Get-CheckInHash "Deleted shelveset $shelveset"
        Save-CheckInJournal $record
        Write-Host "$Client : submitted for gated validation. Wait for the final changeset. Do not resubmit."
        $changeset = Wait-GatedChangeset $shelveset $submitted
    } elseif ($tfExit -ne 0) {
        throw "TF.exe checkin failed ($tfExit): $answer. Verify in Azure DevOps. Do not resubmit."
    } else {
        # TF.exe answers in the language of Visual Studio. Never guess between candidate numbers.
        $numbers = [regex]::Matches($answer, '\d+') | ForEach-Object Value
        $path = [Uri]::EscapeDataString($cfg.tfvc.branch)
        $recent = (Invoke-Api "tfvc/changesets?searchCriteria.itemPath=$path&maxCommentLength=2000&`$top=10&api-version=7.1").value
        $candidates = @($recent | Where-Object { $numbers -contains "$($_.changesetId)" })
        if ($candidates.Count -ne 1) { throw 'TFVC reported a check-in but the changeset is ambiguous. Verify it in Azure DevOps. Do not resubmit.' }
        $changeset = $candidates[0].changesetId
    }
    $record.changeset = $changeset
    Save-CheckInJournal $record
    try {
        $cs = Get-VerifiedCheckIn $changeset @($changes | ForEach-Object { $_.item }) $Comment $gated
        Write-Host "$Client : changeset $changeset checked in"
        Complete-WorkItemCheckIn $WorkItem $cs $state $newState
        [IO.File]::Delete($journal)
    } catch {
        throw "TFVC reported changeset $changeset. Verify it, the link and Discussion on work item $WorkItem. Do not resubmit. $_"
    }
} finally {
    Pop-Location
    if ($lock) { $lock.Dispose() }
    Remove-Item -LiteralPath $commentFile -ErrorAction SilentlyContinue
}
