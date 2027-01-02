# Windows PowerShell 5.1. No service access, local TFVC workspace or real waits.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\scripts\gated-check-in.ps1"
$devOpsAccount = '11111111-1111-1111-1111-111111111111'
$shelf = 'Gated_2026-02-01_07.08.09.1234;user@example.invalid'

function Start-Sleep([int]$Seconds) {
    if ($Seconds -ne 20 -or ++$fixture.waits -gt 135) { throw 'Unexpected wait' }
}

function Invoke-Api([string]$Path, [string]$Method = 'Get') {
    if ($Method -ne 'Get') { throw 'Unexpected write' }
    if ($Path -match '^build/builds\?reasonFilter=checkInShelveset&queryOrder=queueTimeDescending&minTime=[^&]+&\$top=\d+&api-version=7\.1$') {
        $fixture.polls++
        if ($Path -notlike "*minTime=$($fixture.from)&*") { throw 'Query no longer covers the original submission' }
        if ($case -eq 'Missing' -or ($case -eq 'Delayed' -and $fixture.polls -eq 1)) { return @{value=@()} }
        $run = @{id=10; reason='checkInShelveset'; repository=@{type='TfsVersionControl'}
            requestedFor=@{id=$devOpsAccount}; status='completed'; result='succeeded'; sourceVersion='C81'}
        switch ($case) {
            'OtherAccount' { $run.requestedFor.id = '22222222-2222-2222-2222-222222222222' }
            'OtherReason' { $run.reason = 'manual' }
            'OtherRepo' { $run.repository.type = 'TfsGit' }
            'Failed' { $run.result = 'failed' }
            'Canceled' { $run.result = 'canceled' }
            'MissingVersion' { $run.sourceVersion = 'not-a-changeset' }
            'Stalled' { $run.status = 'inProgress' }
            'Delayed' {
                if ($fixture.polls -eq 2) { $run.status = 'inProgress'; $run.sourceVersion = 'C11' }
            }
            'DelayedAfterConcurrent' {
                # Another gate by the same developer finishes before this one is visible.
                # Keep the older build in the results even after the second appears.
                if ($fixture.polls -eq 1) { $run.status = 'inProgress' }
                if ($fixture.polls -ge 5) {
                    $ours = $run.Clone()
                    $ours.id = 12
                    $ours.sourceVersion = 'C88'
                    if ($fixture.polls -eq 5) { $ours.status = 'notStarted'; $ours.sourceVersion = 'C11' }
                    if ($fixture.polls -eq 6) { $ours.status = 'inProgress'; $ours.sourceVersion = 'C11' }
                    return @{value=@($ours,$run)}
                }
            }
            'LogLag' { if ($fixture.polls -eq 1) { $run.status = 'inProgress' } }
            { $_ -in 'Ambiguous', 'Concurrent' } {
                $second = $run.Clone()
                $second.id = 12
                $second.sourceVersion = 'C88'
                return @{value=@($run, $second)}
            }
        }
        return @{value=@($run)}
    }
    if ($Path -match '^build/builds/(10|12)/timeline\?api-version=7\.1$') {
        $fixture.timelines++
        if ($case -eq 'NoTask') { return @{records=@()} }
        return @{records=@(@{name='Check in gated changes'; result='succeeded'; log=@{id=7}},
                           @{name='Another step'; log=@{id=8}})}
    }
    if ($Path -match '^build/builds/(10|12)/logs/7\?\$format=json&api-version=7\.1$') {
        $id = $Matches[1]
        $line = "Deleted shelveset $shelf"
        switch ($case) {
            'WholeSeconds' { $line = "2026-02-01T10:13:07Z  $line" }
            'Delayed' { $line = "2026-02-01T10:13:07.1234567Z $line" }
            # A completed timeline can be visible before the final log lines arrive.
            'LogLag' { if ($fixture.polls -lt 8) { return @{value=@('private build log')} } }
            'Suffix' { $line += '.extra' }
            'Prefix' { $line = "Another message $line" }
            'OtherOwner' { $line = $line.Replace('user@', 'different@') }
            'WrongCase' { $line = $line.Replace('user@', 'USER@') }
            'Regex' { $line = $line.Replace('.', '_') }
            { $_ -in 'Concurrent','DelayedAfterConcurrent' } { if ($id -eq '10') { $line += '0' } }
            'Unavailable' { throw 'private diagnostic' }
        }
        return @{value=@('private build log', $line)}
    }
    throw "Unexpected API request $Path"
}

function Test-Gate($Case, $Expected, [int]$MaxPolls=8, [switch]$NoTimeline, [switch]$Resume) {
    $submitted = [DateTimeOffset]::Parse('2026-02-01T07:08:09.1234000Z').UtcDateTime
    $fixture = @{polls=0; waits=0; timelines=0; from=[Uri]::EscapeDataString('2026-02-01T07:06:09.1234000Z')}
    $errorText = $null
    $messages = @()
    $monitor = @{SubmittedUtc=$submitted}
    if ($Resume) { $monitor.ShelvesetHash = Get-CheckInHash "Deleted shelveset $shelf" }
    else { $monitor.Shelveset = $shelf }
    try { $messages = @(Wait-GatedChangeset @monitor 6>&1) }
    catch { $errorText = $_.Exception.Message }
    $result = @($messages | Where-Object { $_ -isnot [System.Management.Automation.InformationRecord] })
    if ("$messages $errorText" -match 'private|@example|Gated_2026') { throw "$Case leaked private details" }
    if ($fixture.polls -lt 1 -or $fixture.polls -gt $MaxPolls -or ($NoTimeline -and $fixture.timelines)) {
        throw "$Case issued unexpected requests"
    }
    if ($Expected -is [int]) {
        if ($errorText -or $result.Count -ne 1 -or $result[0] -isnot [int] -or $result[0] -ne $Expected) {
            throw "$Case expected only changeset $Expected. Got $result $errorText"
        }
    } elseif (!$errorText -or $errorText -notmatch $Expected) { throw "$Case expected /$Expected/. Got $errorText" }
    if ($Case -eq 'Delayed' -and ($fixture.waits -ne 2 -or $fixture.timelines -ne 1)) { throw 'Read log before completion' }
    if ($Case -eq 'DelayedAfterConcurrent' -and ($fixture.waits -ne 6 -or $fixture.polls -ne 7)) { throw 'Wrong gate in overlapping builds' }
    if ($Case -eq 'LogLag' -and ($fixture.waits -ne 7 -or $fixture.polls -ne 8)) { throw 'Missed the delayed check-in log' }
    if ($Case -eq 'Stalled' -and $fixture.waits -lt 130) { throw 'Stopped too early' }
}

Test-Gate Success 81
Test-Gate WholeSeconds 81
Test-Gate Delayed 81
Test-Gate DelayedAfterConcurrent 88
Test-Gate Concurrent 88
Test-Gate Ambiguous 'ambiguous'
Test-Gate Unavailable 'unavailable'
Test-Gate MissingVersion 'version'
Test-Gate Stalled 'timed out' 136 -NoTimeline
foreach ($scenario in 'Failed','Canceled') { Test-Gate $scenario $scenario -NoTimeline }
foreach ($scenario in 'Missing','OtherAccount','OtherReason','OtherRepo') { Test-Gate $scenario 'no .*build' -NoTimeline }
foreach ($scenario in 'NoTask','Suffix','Prefix','OtherOwner','WrongCase','Regex') { Test-Gate $scenario 'shelveset' }
Test-Gate LogLag 81
Test-Gate Success 81 -Resume
Test-Gate DelayedAfterConcurrent 88 -Resume
Test-Gate Ambiguous 'ambiguous' -Resume
Test-Gate OtherOwner 'shelveset' -Resume
$devOpsAccount = $null
Test-Gate Success 81
Write-Host 'Offline gated check-in tests passed.'
