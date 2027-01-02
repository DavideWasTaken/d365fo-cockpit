# Only use the server's final changeset, never the source version of a running build.
function Get-VerifiedCheckIn([int]$Id, [string[]]$Paths, [string]$Comment, [bool]$Gated, [string]$CommentHash) {
    $cs = Invoke-Api "tfvc/changesets/$($Id)?api-version=7.1"
    if ($cs.changesetId -ne $Id -or ($devOpsAccount -and $cs.author.id -ne $devOpsAccount)) {
        throw 'Unexpected changeset or author.'
    }
    if (!$CommentHash) { $CommentHash = Get-CheckInHash (($Comment -replace '\r\n?', "`n").TrimEnd()) }
    $actual = ($cs.comment -replace '\r\n?', "`n").TrimEnd()
    if ((Get-CheckInHash $actual) -cne $CommentHash -and
        !($Gated -and (Get-CheckInHash ($actual -creplace '\n\*\*\*NO_CI\*\*\*\z', '')) -ceq $CommentHash)) {
        throw "Changeset $Id has a different comment."
    }
    $skip = 0
    $items = @(do {
        $page = @((Invoke-Api "tfvc/changesets/$Id/changes?`$top=1000&`$skip=$skip&api-version=7.1" -Organization).value)
        foreach ($entry in $page) { $entry.item.path }
        $skip += $page.Count
    } while ($page.Count -eq 1000 -and $skip -le $Paths.Count))
    if ($items.Count -ne $Paths.Count -or (Compare-Object $Paths $items)) {
        throw "Changeset $Id does not match the approved branch and paths."
    }
    $cs
}

# History may already have been written by the TFVC integration. Read all pages before adding a note.
function Test-CheckInDiscussion([int]$WorkItem, [int]$Changeset, [string]$Expected) {
    $expectedText = ($Expected -replace '\s+', ' ').Trim()
    $found = $false
    $path = "wit/workitems/$WorkItem/comments?api-version=7.1-preview.4"
    $next = ''
    do {
        $page = Invoke-Api "$path$next"
        if ($null -eq $page.count -or $page.count -ne @($page.comments).Count) { throw 'Incomplete comment page.' }
        foreach ($entry in $page.comments) {
            $plain = [Net.WebUtility]::HtmlDecode(($entry.text -replace '<[^>]*>', ' '))
            $plain = ($plain -replace '\s+', ' ').Trim()
            if ($plain -notmatch "^(Associated|Resolved) with changeset $($Changeset):") { continue }
            if ($plain -cne $expectedText) { throw "A different Discussion entry already references changeset $Changeset." }
            if ($found) { throw "Multiple Discussion entries already reference changeset $Changeset." }
            $found = $true
        }
        if (!$page.continuationToken) { break }
        $token = '&continuationToken=' + [Uri]::EscapeDataString($page.continuationToken)
        if ($token -eq $next) { throw 'Repeated work item comment page.' }
        $next = $token
    } while ($true)
    $found
}

# One revision-checked update keeps the link, its description, Discussion and optional state transition together.
function Complete-WorkItemCheckIn([int]$WorkItem, $Changeset, [string]$State, [string]$NewState) {
    $id = $Changeset.changesetId
    $url = "vstfs:///VersionControl/Changeset/$id"
    $read = "wit/workitems/$($WorkItem)?`$expand=relations&api-version=7.1"
    $current = Invoke-Api $read
    if ($current.id -ne $WorkItem -or !$current.rev) { throw 'Could not verify the work item revision.' }
    $indices = @(for ($i = 0; $i -lt $current.relations.Count; $i++) {
        if ($current.relations[$i].url -eq $url) { $i }
    })
    if ($indices.Count -gt 1) { throw "Duplicate links to changeset $id." }
    $label = ($Changeset.comment -replace '\s+', ' ').Trim()
    if ($label.Length -gt 120) { $label = $label.Substring(0, 120) }
    $ops = @(@{ op = 'test'; path = '/rev'; value = $current.rev })
    if (!$indices.Count) {
        $ops += @{ op = 'add'; path = '/relations/-'; value = @{
            rel = 'ArtifactLink'; url = $url; attributes = @{ name = 'Fixed in Changeset'; comment = $label }
        } }
    } elseif (!$current.relations[$indices[0]].attributes.comment) {
        $ops += @{ op = 'add'; path = "/relations/$($indices[0])/attributes/comment"; value = $label }
    } elseif ($current.relations[$indices[0]].attributes.comment -cne $label) {
        throw "A different link comment already exists for changeset $id."
    }
    $verb = if ($NewState) { 'Resolved' } else { 'Associated' }
    $history = "$verb with changeset $($id): $($Changeset.comment)"
    if (!(Test-CheckInDiscussion $WorkItem $id $history)) {
        $ops += @{ op = 'add'; path = '/fields/System.History'; value = [Net.WebUtility]::HtmlEncode($history) }
    }
    if ($NewState -and $current.fields.'System.State' -ne $NewState) {
        if ($current.fields.'System.State' -ne $State) { throw 'The state changed during validation. Review the work item.' }
        $ops += @{ op = 'add'; path = '/fields/System.State'; value = $NewState }
    }
    if ($ops.Count -gt 1) {
        Invoke-Api "wit/workitems/$($WorkItem)?api-version=7.1" Patch $ops 'application/json-patch+json' | Out-Null
        $current = Invoke-Api $read
    }
    $links = @($current.relations | Where-Object { $_.url -eq $url })
    if ($links.Count -ne 1 -or $links[0].attributes.comment -cne $label -or !(Test-CheckInDiscussion $WorkItem $id $history)) {
        throw 'Could not verify the changeset link and Discussion comment.'
    }
    $final = $current.fields.'System.State'
    if ($NewState -and $final -ne $NewState) { throw "Expected $NewState, found $final." }
    Write-Host "Changeset $id linked to work item $WorkItem. Discussion verified. State: $final."
}
