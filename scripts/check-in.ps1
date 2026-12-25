# Checks in the changes of a client, and links them to a work item. Always in two steps:
#   .\check-in.ps1 -Client Contoso -WorkItem 1234 -Comment "Block orders above the credit limit"               shows what would be sent, and a code
#   .\check-in.ps1 -Client Contoso -WorkItem 1234 -Comment "Block orders above the credit limit" -Code 1A2B3C4D  sends it
# The code belongs to exactly these files, this work item and this comment. A person says yes between the two steps.
param(
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9_-]+$')][string]$Client,
    [Parameter(Mandatory)][ValidateRange(1, [int]::MaxValue)][int]$WorkItem,
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$Comment,
    [string]$Code
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\azure-devops.ps1"
Connect-Tfvc
if (Test-Path "$clientDir\build\needs-build") { throw "$Client has changes without a green build. Run build.ps1 -Client $Client -Changed first." }
$tests = if (-not (Test-Path "$clientDir\run\database-ready")) { 'NOT RUN: this client has no local database' }
    elseif (Test-Path "$clientDir\build\needs-test") { 'NOT PASSED since the last change' } else { 'passed' }
$item = Invoke-Api "wit/workitems/$($WorkItem)?api-version=7.1"
& "$PSScriptRoot\clean-source.ps1" -Client $Client

Push-Location "$clientDir\src"
$commentFile = "$clientDir\build\check-in-comment.txt"
try {
    Assert-Workspace
    $folders = @($maps.Values)
    # New and deleted files are only candidates until they are promoted. This stays on the PC.
    Invoke-Tf (@('reconcile', '/promote', '/adds', '/deletes', '/recursive') + $folders) -Allowed 0, 1
    Invoke-Tf (@('status') + $folders + @('/recursive', '/format:xml'))
    $text = $tfOutput -join "`n"
    $start = $text.IndexOf('<')
    $changes = @(if ($start -ge 0) { ([xml]$text.Substring($start)).SelectNodes("//*[local-name()='PendingChange']") })
    if (-not $changes) {
        if ($start -ge 0) { throw 'TF.exe listed the pending changes in an unknown format. Nothing was sent.' }
        Write-Host "$Client : nothing to check in"; return
    }
    $blocked = @($changes | Where-Object { $path = $_.item; $cfg.readOnly | Where-Object { $_ -and $path -like "$($cfg.tfvc.branch)/Metadata/$_/*" } })
    if ($blocked) { throw "Read-only packages were changed: $(@($blocked | ForEach-Object { $_.item }) -join ', ')" }

    $lines = @($changes | Sort-Object { $_.item } | ForEach-Object { "$($_.chg)  $($_.item)" })
    $contents = $changes | Sort-Object { $_.item } | ForEach-Object { if ($_.local -and (Test-Path -LiteralPath $_.local -PathType Leaf)) { (Get-FileHash -LiteralPath $_.local).Hash } }
    $bytes = [Text.Encoding]::UTF8.GetBytes((@($Client, $WorkItem, $Comment) + $lines + $contents) -join "`n")
    $expected = [BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash($bytes)).Replace('-', '').Substring(0, 8)

    Write-Host "$Client : $($cfg.tfvc.collection) $($cfg.tfvc.branch)"
    $lines | ForEach-Object { Write-Host "  $_" }
    Write-Host "  Work item  $WorkItem  $($item.fields.'System.WorkItemType'): $($item.fields.'System.Title')"
    Write-Host "  Comment    $Comment"
    Write-Host "  Tests      $tests"
    if (-not $Code) { Write-Host "Nothing was sent. After the user's yes, run the same command with -Code $expected"; return }
    if ($Code -ne $expected) { throw 'The code does not match: files, work item or comment changed since the preview. Nothing was sent.' }

    [IO.File]::WriteAllText($commentFile, $Comment, (New-Object Text.UTF8Encoding $true))
    Invoke-Tf (@('checkin') + $folders + @('/recursive', "/comment:@$commentFile"))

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
} finally { Pop-Location; Remove-Item $commentFile -ErrorAction SilentlyContinue }
