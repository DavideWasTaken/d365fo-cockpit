# Windows PowerShell 5.1. Run the real check-in script against a private, offline TFVC fixture.
$ErrorActionPreference = 'Stop'
$temp = (Resolve-Path -LiteralPath ([IO.Path]::GetTempPath())).Path
$root = Join-Path $temp "cockpit-check-in-$([guid]::NewGuid())"
New-Item -ItemType Directory -Path "$root\src", "$root\build" | Out-Null
try {
    Copy-Item -LiteralPath "$PSScriptRoot\..\scripts\check-in.ps1" -Destination $root
    'param([string]$Client)' | Set-Content -LiteralPath "$root\clean-source.ps1"
    @'
$clientDir = $PSScriptRoot
$cfg = $fixture.config
$maps = @{ Metadata = "$clientDir\src\Metadata" }
function Connect-Tfvc {}
function Assert-Workspace {}
function Get-PendingChanges { $fixture.changes }
function ConvertTo-BranchPath([string[]]$Paths) {
    foreach ($p in $Paths) { "$($cfg.tfvc.branch)/Metadata/$p" }
}
function Invoke-Api($Path, $Method) {
    if ($Path -like 'tfvc/changesets?*') { return @{ value = @(@{ changesetId = 42 }) } }
    if ($Path -notlike 'wit/workitems/123?*') { throw "Unexpected API call $Path" }
    if ($Method -eq 'Patch') { $fixture.links++; return }
    @{ fields = @{ 'System.State' = 'Active'; 'System.WorkItemType' = 'Task'; 'System.Title' = 'Example' } }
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
            $script:tfOutput = 'Changeset 42'
        }
        default { throw "Unexpected TFVC command $Command" }
    }
}
'@ | Set-Content -LiteralPath "$root\azure-devops.ps1"

    function Test-CheckIn([string]$Branch, [string[]]$Kinds, [switch]$SelectFile, [switch]$Conflict, [string]$Reject) {
        $name = switch ($Branch) { 'DEV' { 'Contoso' } 'CORE' { 'Example' } default { "Contoso-$Branch" } }
        $cfg = @{ name = $name; tfvc = @{ branch = "$/ERP/Trunk/$Branch"; collection = 'https://example.invalid' } }
        if ($Branch -notin 'DEV', 'CORE') {
            $cfg.branchOf = 'Contoso'
            $cfg.tfvc.mergeFrom = '$/ERP/Trunk/DEV'
        }
        $fixture = @{ config = $cfg; conflict = $Conflict.IsPresent; changes = @(); sent = @(); links = 0 }
        $params = @{ Client = $name; WorkItem = 123; Comment = 'Example' }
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
                if (-not $failure -or $failure -notmatch $Reject -or $fixture.sent.Count -or $fixture.links) {
                    throw "$Branch $phase ($Kinds) expected refusal /$Reject/, got '$failure' with $($fixture.sent.Count) files sent."
                }
                # The policy must reject the send path before validating any supplied preview code.
                $params.Code = '00000000'
            } elseif ($failure) { throw "$Branch $phase failed ($Kinds): $failure" }
            elseif ($phase -eq 'preview') {
                if ($fixture.sent.Count -or $fixture.links -or $report -notmatch '-Code ([A-F0-9]{8})') {
                    throw "Unexpected preview for $Branch ($Kinds): $report"
                }
                $params.Code = $Matches[1]
            } elseif ($fixture.links -ne 1 -or ($fixture.sent -join '|') -ne (($fixture.changes | ForEach-Object { $_.item }) -join '|')) {
                throw "$Branch sent '$($fixture.sent)' with $($fixture.links) links, expected all files and one link."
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
    Write-Host 'Offline branch check-in tests passed.'
} finally {
    if ((Resolve-Path -LiteralPath $root).Path -eq $root -and (Split-Path -Parent $root) -eq $temp.TrimEnd('\')) {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}
