# Checks in one change of a client, and links it to a work item. Only the files in -Files are sent: the rest stays pending. Always in two steps:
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
# The primary working copy owns ordinary check-ins. add-branch records its name and branch.
$mergeOnly = $cfg.branchOf -or $cfg.tfvc.mergeFrom
$quick = $MergeMode -eq 'Quick'
if ($MergeMode -and $Files) { throw 'A merge mode requires the whole merge. Omit -Files. Nothing was sent.' }
if ($quick -and $TestsNotPassed) { throw 'Quick skips local checks. Do not combine it with -TestsNotPassed.' }
if ($mergeOnly -and $Files) {
    throw "$Client ($($cfg.tfvc.branch)) is merge-only. Use $($cfg.branchOf) ($($cfg.tfvc.mergeFrom)) for ordinary check-ins. Submit a complete merge without -Files. Nothing was sent."
}
Connect-Tfvc
if ($quick) {
    # Keep both dirty markers. A successful server build does not update the local binaries or database.
    $tests = 'SKIPPED for this Quick merge: local build, database sync, SysTest and UI. Azure DevOps policies still apply.'
} else {
    if (Test-Path "$clientDir\build\needs-build") { throw "$Client has changes without a green build. Run build.ps1 -Client $Client -Changed first." }
    $tests = if (-not (Test-Path "$clientDir\run\database-ready")) { 'NOT RUN: this client has no local database' }
        elseif (Test-Path "$clientDir\build\needs-test") { 'NOT PASSED since the last change' } else { Get-Content "$clientDir\build\tests.txt" -ErrorAction SilentlyContinue }
    if ($tests -like 'NOT PASSED*' -and -not $TestsNotPassed) { throw "The tests of $Client did not pass since the last change. Run run-tests.ps1 -Client $Client first. Nothing was sent." }
}
$item = Invoke-Api "wit/workitems/$($WorkItem)?api-version=7.1"
$state = $item.fields.'System.State'
$newState = if ($Action -eq 'Resolve') { (Invoke-Api "wit/workitemtransitions?ids=$WorkItem&action=checkin&api-version=7.1" -Organization).value[0].stateOnTransition }
if ($Action -eq 'Resolve' -and (-not $newState -or $newState -eq $state)) { throw "Work item $WorkItem is $state, and a check-in cannot resolve it from there. Use Associate. Nothing was sent." }
& "$PSScriptRoot\clean-source.ps1" -Client $Client

Push-Location "$clientDir\src"
$commentFile = "$clientDir\build\check-in-comment.txt"
try {
    Assert-Workspace
    $changes = @(Get-PendingChanges)
    if (-not $changes -and $MergeMode) { throw 'No pending TFVC merge. Nothing was sent.' }
    if (-not $changes) { Write-Host "$Client : nothing to check in"; return }
    # Check every pending item on both preview and send, before filtering the list.
    if ($mergeOnly -or $MergeMode) {
        $ordinary = @($changes | Where-Object { $_.chg -notmatch '\bMerge\b' })
        if ($ordinary) {
            if ($MergeMode) { throw "Merge mode requires every pending item to carry the TFVC Merge flag. Outside the merge: $($ordinary.item -join ', '). Nothing was sent." }
            throw "$Client ($($cfg.tfvc.branch)) is merge-only. These changes are outside the merge: $($ordinary.item -join ', '). Use $($cfg.branchOf) ($($cfg.tfvc.mergeFrom)) for ordinary changes. Nothing was sent."
        }
    }

    # Only the files of this change go. A new folder goes with its first file.
    $wanted = @(ConvertTo-BranchPath $Files)
    # A merge goes as a whole: the server records it file by file, and half of it would look done.
    $merge = @($changes | Where-Object { $_.chg -match '\bMerge\b' } | ForEach-Object { $_.item })
    if ($merge) {
        Invoke-Tf (@('resolve', '/preview', '/recursive') + @($maps.Values)) -Allowed 0, 1, 100
        if ($tfExit -ne 0) { throw "The merge still has conflicts: $($tfOutput -join ' '). Nothing was sent." }
        $wanted = @($wanted + $merge | Select-Object -Unique)
    }
    if (-not $wanted) { throw 'Give the files of this change with -Files. Nothing was sent.' }
    $unknown = @($wanted | Where-Object { @($changes | ForEach-Object { $_.item }) -notcontains $_ })
    if ($unknown) { throw "These files have no pending change: $($unknown -join ', '). Pending now: $(@($changes | Where-Object { $_.type -ne 'Folder' } | ForEach-Object { $_.item }) -join ', '). Nothing was sent." }
    $others = @($changes | Where-Object { $_.type -ne 'Folder' -and $wanted -notcontains $_.item } | ForEach-Object { "$($_.chg)  $($_.item)" } | Sort-Object)
    $changes = @($changes | Where-Object { $folder = "$($_.item)/"; $wanted -contains $_.item -or
        ($_.type -eq 'Folder' -and ($wanted | Where-Object { $_.StartsWith($folder, [StringComparison]::OrdinalIgnoreCase) })) })
    $blocked = @($changes | Where-Object { $path = $_.item; $_.chg -notmatch '\bMerge\b' -and ($cfg.readOnly | Where-Object { $_ -and $path -like "$($cfg.tfvc.branch)/Metadata/$_/*" }) })
    if ($blocked) { throw "Read-only packages were changed: $(@($blocked | ForEach-Object { $_.item }) -join ', ')" }

    $lines = @($changes | Sort-Object { $_.item } | ForEach-Object { "$($_.chg)  $($_.item)" })
    $contents = $changes | Sort-Object { $_.item } | ForEach-Object { if ($_.local -and (Test-Path -LiteralPath $_.local -PathType Leaf)) { (Get-FileHash -LiteralPath $_.local).Hash } }
    $verb = if ($newState) { 'Resolved' } else { 'Associated' }
    $discussion = "$verb with changeset <id>: $Comment"
    $bytes = [Text.Encoding]::UTF8.GetBytes((@($Client, $cfg.tfvc.collection, $cfg.tfvc.branch, $devOpsAccount, $WorkItem, $Action, $state, $newState, $Comment, $discussion, $MergeMode.ToLowerInvariant(), $tests) + $lines + $contents) -join "`n")
    $expected = [BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash($bytes)).Replace('-', '').Substring(0, 8)

    Write-Host "$Client : $($cfg.tfvc.collection) $($cfg.tfvc.branch)"
    $lines | ForEach-Object { Write-Host "  $_" }
    if ($others) {
        Write-Host '  NOT included, they stay pending on this PC. The build and the tests ran with them too:'
        $others | ForEach-Object { Write-Host "    $_" }
    }
    Write-Host "  Work item  $WorkItem  $($item.fields.'System.WorkItemType'): $($item.fields.'System.Title')"
    if ($MergeMode) { Write-Host "  Merge mode $MergeMode" }
    Write-Host "  Action     $(if ($newState) { "Resolve: $state -> $newState" } else { "Associate: it stays $state" })"
    Write-Host "  Comment    $Comment"
    Write-Host "  Discussion $discussion"
    Write-Host "             Uses the final server comment, including ***NO_CI*** if added by a gate."
    Write-Host "  Tests      $tests"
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
        Write-Host "Nothing was sent. After the user's yes, run the same command with -Code $expected"; return
    }
    if ($Code -ne $expected) { throw 'The code does not match the preview. Check the branch, files, merge mode, tests, work item, action and comment. Nothing was sent.' }

    [IO.File]::WriteAllText($commentFile, $Comment, (New-Object Text.UTF8Encoding $true))
    $submitted = [DateTime]::UtcNow
    Invoke-Tf (@('checkin') + @($changes | ForEach-Object { $_.item }) + "/comment:@$commentFile") -Allowed 0, 1
    $answer = $tfOutput -join ' '
    $gated = $answer -match '\b(Gated_\d{4}-\d\d-\d\d_\d\d\.\d\d\.\d\d\.\d+;[^\s;]+)'
    if ($gated) {
        $shelveset = $Matches[1]
        Write-Host "$Client : submitted for gated validation. Wait for the final changeset. Do not resubmit."
        $changeset = Wait-GatedChangeset $shelveset $submitted
    } elseif ($tfExit -ne 0) {
        throw "TF.exe checkin failed ($tfExit): $answer"
    } else {
        # TF.exe answers in the language of Visual Studio. Never guess between candidate numbers.
        $numbers = [regex]::Matches($answer, '\d+') | ForEach-Object Value
        $path = [Uri]::EscapeDataString($cfg.tfvc.branch)
        $recent = (Invoke-Api "tfvc/changesets?searchCriteria.itemPath=$path&maxCommentLength=2000&`$top=10&api-version=7.1").value
        $candidates = @($recent | Where-Object { $numbers -contains "$($_.changesetId)" })
        if ($candidates.Count -ne 1) { throw 'TFVC reported a check-in but the changeset is ambiguous. Verify it in Azure DevOps. Do not resubmit.' }
        $changeset = $candidates[0].changesetId
    }
    try {
        $cs = Get-VerifiedCheckIn $changeset @($changes | ForEach-Object { $_.item }) $Comment $gated
        Write-Host "$Client : changeset $changeset checked in"
        Complete-WorkItemCheckIn $WorkItem $cs $state $newState
    } catch {
        throw "TFVC reported changeset $changeset. Verify it, the link and Discussion on work item $WorkItem. Do not resubmit. $_"
    }
} finally { Pop-Location; Remove-Item $commentFile -ErrorAction SilentlyContinue }
