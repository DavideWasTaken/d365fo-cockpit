# Resume a monitor, never a submission or work item update. Only GET requests reach Azure DevOps.
param([Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9_-]+$')][string]$Client)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\azure-devops.ps1"
. "$PSScriptRoot\gated-check-in.ps1"
. "$PSScriptRoot\check-in-work-item.ps1"
$journal = "$clientDir\check-in-pending.json"
$lock = [IO.File]::Open("$clientDir\check-in.lock", 'OpenOrCreate', 'ReadWrite', 'None')
try {
    if (!(Test-Path -LiteralPath $journal)) { Write-Host "$Client has no pending check-in monitor."; return }
    $record = [IO.File]::ReadAllText($journal) | ConvertFrom-Json
    if ($record.client -ne $Client -or $record.collection -ne $cfg.tfvc.collection -or $record.branch -ne $cfg.tfvc.branch) {
        throw 'The journal belongs to a different working copy. Do not resubmit.'
    }
    if ($record.workItem -notmatch '^[1-9]\d*$' -or !$record.paths -or $record.commentHash -cnotmatch '^[0-9A-F]{64}$' -or
        ($record.paths | Where-Object { !$_.StartsWith("$($cfg.tfvc.branch)/Metadata/", [StringComparison]::OrdinalIgnoreCase) })) {
        throw 'Incomplete check-in journal. Verify in Azure DevOps. Do not resubmit.'
    }
    Connect-Api
    if ($record.account -ne $devOpsAccount) { throw 'A different account submitted this check-in. Do not resubmit.' }
    $gated = [bool]$record.shelvesetHash
    $id = [int]$record.changeset
    if (!$id -and $gated) {
        $id = Wait-GatedChangeset -ShelvesetHash $record.shelvesetHash -SubmittedUtc ([datetimeoffset]$record.submittedUtc).UtcDateTime
        $record.changeset = $id
        Save-CheckInJournal $record
    }
    if (!$id) {
        throw 'UNKNOWN. TFVC did not return a confirmed identifier. Check the submission and pending validations manually in Azure DevOps. Do not resubmit.'
    }
    $cs = Get-VerifiedCheckIn -Id $id -Paths $record.paths -CommentHash $record.commentHash -Gated $gated
    Write-Host "$Client : changeset $id verified. Do not resubmit."
    $workItem = [int]$record.workItem
    $item = Invoke-Api "wit/workitems/$($workItem)?`$expand=relations&api-version=7.1"
    $links = @($item.relations | Where-Object { $_.url -eq "vstfs:///VersionControl/Changeset/$id" })
    $verb = if ($record.newState) { 'Resolved' } else { 'Associated' }
    $discussion = Test-CheckInDiscussion $workItem $id "$verb with changeset $($id): $($cs.comment)"
    $state = $item.fields.'System.State'
    Write-Host "Work item $workItem, matching links $($links.Count), Discussion found $discussion, state $state. No remote changes made."
    if ($links.Count -ne 1 -or !$discussion -or ($record.newState -and $state -ne $record.newState)) {
        Write-Warning 'Review the work item manually. Recovery never edits it.'
    }
    [IO.File]::Delete($journal)
} finally { $lock.Dispose() }
