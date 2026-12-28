# Dot-sourced by check-in.ps1 after TFVC queued a gated build. This path only reads Azure DevOps.
function Wait-GatedChangeset([string]$Shelveset, [datetime]$SubmittedUtc) {
    if ($Shelveset -cnotmatch '\AGated_[^;\r\n]+;[^;\r\n]+\z') { throw 'Incomplete gated shelveset identity. Do not resubmit.' }
    $from = [Uri]::EscapeDataString($SubmittedUtc.ToUniversalTime().AddMinutes(-2).ToString('o'))
    $query = "build/builds?reasonFilter=checkInShelveset&queryOrder=queueTimeDescending&minTime=$from&`$top=100&api-version=7.1"
    $deleted = "Deleted shelveset $Shelveset"
    $timestamp = '\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(?:\.[0-9]+)?Z +'
    $deadline = [DateTime]::UtcNow.AddMinutes(45)
    $last = ''
    $active = $false
    for ($poll = 0; $poll -le 135; $poll++) {
        if ([DateTime]::UtcNow -ge $deadline) { break }
        try { $runs = (Invoke-Api $query).value }
        catch { throw 'Gated build list unavailable. Check Azure DevOps before any further action. Do not resubmit.' }
        if (@($runs).Count -ge 100) { throw 'Ambiguous gated build list, too many results. Do not resubmit.' }
        $candidates = @($runs | Where-Object {
            $_.reason -eq 'checkInShelveset' -and $_.repository.type -eq 'TfsVersionControl' -and
            (!$devOpsAccount -or $_.requestedFor.id -eq $devOpsAccount) -and $_.id -match '^[1-9][0-9]*$'
        })
        $verified = @()
        $pending = $false
        $states = foreach ($run in $candidates) {
            $id = [int]$run.id
            if ($run.status -ne 'completed') {
                $pending = $true
                $active = $true
                if ($run.status -eq 'inProgress') { "$id running" } else { "$id waiting" }
                continue
            }
            if ($run.result -ne 'succeeded') {
                if ($run.result -eq 'canceled') { "$id canceled" } else { "$id failed" }
                continue
            }
            "$id succeeded"
            # A build's sourceVersion can point to an older changeset while it is running.
            # Only the final check-in task can identify the exact shelveset, including its owner.
            try {
                $steps = (Invoke-Api "build/builds/$id/timeline?api-version=7.1").records
                $logs = @($steps | Where-Object {
                    $_.name -ceq 'Check in gated changes' -and $_.log.id -match '^[1-9][0-9]*$' -and
                    (!$_.result -or $_.result -eq 'succeeded')
                })
                foreach ($step in $logs) {
                    $logId = [int]$step.log.id
                    $lines = (Invoke-Api "build/builds/$id/logs/${logId}?`$format=json&api-version=7.1").value
                    foreach ($line in $lines) {
                        if ([string]::Equals(($line -creplace $timestamp, ''), $deleted, [StringComparison]::Ordinal)) {
                            $verified += $run
                            break
                        }
                    }
                }
            } catch { throw "Gated build $id timeline or log unavailable. Check Azure DevOps. Do not resubmit." }
        }
        $summary = if ($states) { $states -join ', ' } else { 'waiting for a build' }
        if ($summary -ne $last) { Write-Host "Gated check-in: $summary"; $last = $summary }
        if ($verified.Count -gt 1) { throw 'Ambiguous gated check-in. More than one task confirmed the same shelveset. Do not resubmit.' }
        if ($verified.Count -eq 1) {
            if ($verified[0].sourceVersion -cnotmatch '\AC([1-9][0-9]*)\z') {
                throw 'Gated build succeeded without a final TFVC changeset version. Do not resubmit.'
            }
            return [int]$Matches[1]
        }
        # A previous build by the same user may be visible before the new one appears.
        if (!$pending -and ($active -or $poll -ge 6)) {
            throw "No gated build confirmed the exact shelveset ($summary). Check Azure DevOps. Do not resubmit."
        }
        if ($poll -eq 135 -or [DateTime]::UtcNow.AddSeconds(20) -gt $deadline) { break }
        Start-Sleep -Seconds 20
    }
    throw 'Gated check-in timed out. Check the build in Azure DevOps. Do not resubmit.'
}
