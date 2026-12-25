# Checks in one change of a client, and links it to a work item. Only the files in -Files are sent: the rest stays pending. Always in two steps:
#   .\check-in.ps1 -Client Contoso -WorkItem 1234 -Comment "Block orders above the credit limit" -Files ContosoExt/ContosoExt/AxClass/CreditCheck.xml                 shows what would be sent, and a code
#   .\check-in.ps1 -Client Contoso -WorkItem 1234 -Comment "Block orders above the credit limit" -Files ContosoExt/ContosoExt/AxClass/CreditCheck.xml -Code 1A2B3C4D  sends it
# The code belongs to exactly these files, this work item, this action and this comment. A person says yes between the two steps.
# -Action Associate only links the work item. -Action Resolve also moves it to the state its process sets for a check-in, such as Closed for a task.
param(
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9_-]+$')][string]$Client,
    [Parameter(Mandatory)][ValidateRange(1, [int]::MaxValue)][int]$WorkItem,
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$Comment,
    [Parameter(Mandatory)][string[]]$Files,   # full paths, or paths under Metadata
    [ValidateSet('Associate', 'Resolve')][string]$Action = 'Associate',
    [string]$Code
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\azure-devops.ps1"
Connect-Tfvc
if (Test-Path "$clientDir\build\needs-build") { throw "$Client has changes without a green build. Run build.ps1 -Client $Client -Changed first." }
$tests = if (-not (Test-Path "$clientDir\run\database-ready")) { 'NOT RUN: this client has no local database' }
    elseif (Test-Path "$clientDir\build\needs-test") { 'NOT PASSED since the last change' } else { 'passed' }
$item = Invoke-Api "wit/workitems/$($WorkItem)?api-version=7.1"
$state = $item.fields.'System.State'
$newState = if ($Action -eq 'Resolve') { (Invoke-Api "wit/workitemtransitions?ids=$WorkItem&action=checkin&api-version=7.1" -Organization).value[0].stateOnTransition }
if ($Action -eq 'Resolve' -and (-not $newState -or $newState -eq $state)) { throw "Work item $WorkItem is $state, and a check-in cannot resolve it from there. Use Associate. Nothing was sent." }
& "$PSScriptRoot\clean-source.ps1" -Client $Client

function Get-Changes {
    Invoke-Tf (@('status') + $folders + @('/recursive', '/format:xml'))
    $text = $tfOutput -join "`n"
    $start = $text.IndexOf('<')
    if ($start -lt 0) { return }
    $status = [xml]$text.Substring($start)
    $found = $status.SelectNodes("//*[local-name()='PendingChange']")
    if (-not $found.Count -and $status.DocumentElement.HasChildNodes) { throw 'TF.exe listed the pending changes in an unknown format. Nothing was sent.' }
    $found
}

Push-Location "$clientDir\src"
$commentFile = "$clientDir\build\check-in-comment.txt"
try {
    Assert-Workspace
    $folders = @($maps.Values)
    # New and deleted files are only candidates until they are promoted. This stays on the PC.
    Invoke-Tf (@('reconcile', '/promote', '/adds', '/deletes', '/recursive') + $folders) -Allowed 0, 1
    $changes = @(Get-Changes)
    # The X++ tools can create their service folders again while this runs. TF.exe would send them, and keeps them in the list even when they are gone.
    $real = @($changes | Where-Object { $_.type -ne 'Folder' -and $_.item -notlike '*/XppMetadata/*' } | ForEach-Object { $_.item })
    $noise = @($changes | Where-Object { $folder = "$($_.item)/"; $_.chg -match '\bAdd\b' -and $real -notcontains $_.item -and
        -not ($real | Where-Object { $_.StartsWith($folder, [StringComparison]::OrdinalIgnoreCase) }) } | ForEach-Object { $_.item })
    if ($noise) {
        for ($i = 0; $i -lt $noise.Count; $i += 50) { Invoke-Tf (@('undo') + $noise[$i..[math]::Min($i + 49, $noise.Count - 1)]) -Allowed 0, 1, 100 }
        $changes = @(Get-Changes)
        if ($changes | Where-Object { $noise -contains $_.item }) { throw 'Service folders of the X++ tools are still in the pending changes. Nothing was sent.' }
    }
    if (-not $changes) { Write-Host "$Client : nothing to check in"; return }

    # Only the files of this change go. A new folder goes with its first file.
    $wanted = @($Files -split ',' | Where-Object { $_.Trim() } | ForEach-Object {
        $file = $_.Trim().Replace('\', '/') -replace ('^' + [regex]::Escape("$clientDir\src\".Replace('\', '/'))), ''
        "$($cfg.tfvc.branch)/$(if ($file -match '^(Metadata|Projects)/') { $file } else { "Metadata/$file" })"
    })
    $unknown = @($wanted | Where-Object { @($changes | ForEach-Object { $_.item }) -notcontains $_ })
    if ($unknown) { throw "These files have no pending change: $($unknown -join ', '). Pending now: $(@($changes | Where-Object { $_.type -ne 'Folder' } | ForEach-Object { $_.item }) -join ', '). Nothing was sent." }
    $others = @($changes | Where-Object { $_.type -ne 'Folder' -and $wanted -notcontains $_.item } | ForEach-Object { "$($_.chg)  $($_.item)" } | Sort-Object)
    $changes = @($changes | Where-Object { $folder = "$($_.item)/"; $wanted -contains $_.item -or
        ($_.type -eq 'Folder' -and ($wanted | Where-Object { $_.StartsWith($folder, [StringComparison]::OrdinalIgnoreCase) })) })
    $blocked = @($changes | Where-Object { $path = $_.item; $cfg.readOnly | Where-Object { $_ -and $path -like "$($cfg.tfvc.branch)/Metadata/$_/*" } })
    if ($blocked) { throw "Read-only packages were changed: $(@($blocked | ForEach-Object { $_.item }) -join ', ')" }

    $lines = @($changes | Sort-Object { $_.item } | ForEach-Object { "$($_.chg)  $($_.item)" })
    $contents = $changes | Sort-Object { $_.item } | ForEach-Object { if ($_.local -and (Test-Path -LiteralPath $_.local -PathType Leaf)) { (Get-FileHash -LiteralPath $_.local).Hash } }
    $bytes = [Text.Encoding]::UTF8.GetBytes((@($Client, $WorkItem, $Action, $newState, $Comment) + $lines + $contents) -join "`n")
    $expected = [BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash($bytes)).Replace('-', '').Substring(0, 8)

    Write-Host "$Client : $($cfg.tfvc.collection) $($cfg.tfvc.branch)"
    $lines | ForEach-Object { Write-Host "  $_" }
    if ($others) {
        Write-Host '  NOT included, they stay pending on this PC. The build and the tests ran with them too:'
        $others | ForEach-Object { Write-Host "    $_" }
    }
    Write-Host "  Work item  $WorkItem  $($item.fields.'System.WorkItemType'): $($item.fields.'System.Title')"
    Write-Host "  Action     $(if ($newState) { "Resolve: $state -> $newState" } else { "Associate: it stays $state" })"
    Write-Host "  Comment    $Comment"
    Write-Host "  Tests      $tests"
    if (-not $Code) {
        # What changes in each file, for the summary the user reads before saying yes.
        $diff = foreach ($c in $changes) {
            if ($c.type -eq 'Folder') { continue }
            "=== $($c.chg)  $($c.item)"
            if ($c.chg -match '\bAdd\b') { Get-Content -LiteralPath $c.local -Encoding UTF8 }
            elseif ($c.chg -match '\bEdit\b') { Invoke-Tf @('difference', $c.local, '/format:unified') -Allowed 0, 1, 100; $tfOutput }
        }
        [IO.File]::WriteAllLines("$clientDir\build\check-in.diff", [string[]]@($diff))
        Write-Host "  Changes    $clientDir\build\check-in.diff"
        Write-Host "Nothing was sent. After the user's yes, run the same command with -Code $expected"; return
    }
    if ($Code -ne $expected) { throw 'The code does not match: files, work item, action or comment changed since the preview. Nothing was sent.' }

    [IO.File]::WriteAllText($commentFile, $Comment, (New-Object Text.UTF8Encoding $true))
    Invoke-Tf (@('checkin') + @($changes | ForEach-Object { $_.item }) + "/comment:@$commentFile")

    # TF.exe answers in the language of Visual Studio, so the changeset is confirmed by the server.
    $numbers = [regex]::Matches(($tfOutput -join ' '), '\d+') | ForEach-Object Value
    $path = [Uri]::EscapeDataString($cfg.tfvc.branch)
    $recent = (Invoke-Api "tfvc/changesets?searchCriteria.itemPath=$path&maxCommentLength=2000&`$top=10&api-version=7.1").value
    $changeset = ($recent | Where-Object { $numbers -contains "$($_.changesetId)" } | Select-Object -First 1).changesetId
    if (-not $changeset) { throw "TF.exe reported a check-in, but its changeset was not found on the server. Check it in Azure DevOps before anything else: $($tfOutput -join ' ')" }
    Write-Host "$Client : changeset $changeset checked in"
    try {
        Invoke-Api "wit/workitems/$($WorkItem)?api-version=7.1" Patch @(@{ op = 'add'; path = '/relations/-'; value = @{
            rel = 'ArtifactLink'; url = "vstfs:///VersionControl/Changeset/$changeset"; attributes = @{ name = 'Fixed in Changeset' }
        } }) 'application/json-patch+json' | Out-Null
    } catch { throw "Changeset $changeset is checked in, but NOT linked to work item $WorkItem. Link it by hand. $_" }
    Write-Host "$Client : changeset $changeset linked to work item $WorkItem"
    if ($newState) {
        try {
            Invoke-Api "wit/workitems/$($WorkItem)?api-version=7.1" Patch @(@{ op = 'add'; path = '/fields/System.State'; value = $newState }) 'application/json-patch+json' | Out-Null
        } catch { throw "Changeset $changeset is checked in and linked, but work item $WorkItem is still $state. Set it to $newState by hand. $_" }
        Write-Host "$Client : work item $WorkItem is now $newState"
    }
} finally { Pop-Location; Remove-Item $commentFile -ErrorAction SilentlyContinue }
