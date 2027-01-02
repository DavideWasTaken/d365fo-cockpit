# Windows PowerShell 5.1. Check invalidation before TF starts, including interrupted operations.
$ErrorActionPreference = 'Stop'
$previous = $env:D365_ROOT
$temp = (Resolve-Path -LiteralPath ([IO.Path]::GetTempPath())).Path
$base = Join-Path $temp "cockpit-mutations-$([guid]::NewGuid())"
try {
    $env:D365_ROOT = $base
    $dir = "$base\clients\Demo"
    [void][IO.Directory]::CreateDirectory("$dir\src\Metadata")
    [void][IO.Directory]::CreateDirectory("$dir\build")
    foreach ($name in 'get-latest','merge','azure-devops','devops-login','clean-source') {
        Copy-Item -LiteralPath "$PSScriptRoot\..\scripts\$name.ps1" -Destination $base
    }
    '{"name":"Demo","tfvc":{"branch":"$/ERP/UAT","mergeFrom":"$/ERP/DEV","collection":"https://example.invalid"}}' |
        Set-Content -LiteralPath "$dir\client.json"
    @'
function Connect-Tfvc { $script:maps = @{ Metadata = "$clientDir\src\Metadata" } }
function Assert-Workspace {}
function Get-Changes { $fixture.changes }
function Get-PendingChanges { $fixture.changes }
function Invoke-Tf([string[]]$Arguments,[int[]]$Allowed) {
    $script:tfExit = 0
    $script:tfOutput = ''
    if ($Arguments[0] -in 'status','workspaces') { return }
    if ($Arguments -contains '/preview') {
        if ($Arguments[0] -eq 'resolve') { $script:tfExit = 1; $script:tfOutput = 'Metadata\Rule.xml: conflict' }
        return
    }
    $fixture.invoked = $Arguments
    foreach ($marker in 'needs-build','needs-test') {
        if (!(Test-Path -LiteralPath "$clientDir\build\$marker")) { throw "Missing $marker before $($Arguments[0])" }
    }
    if ($fixture.fail) { throw 'Interrupted' }
    if ($Arguments[0] -eq 'undo') { $fixture.changes = @() }
}
'@ | Add-Content -LiteralPath "$base\azure-devops.ps1"
    $fixture = @{ invoked = @(); changes = @(); fail = $true }
    & "$base\get-latest.ps1" -Client Demo -Preview
    if (Get-ChildItem -LiteralPath "$dir\build") { throw 'Preview dirtied the working copy' }
    $added = @{ chg = 'Merge, Branch'; item = '$/ERP/UAT/Metadata/Rule.xml'; local = "$dir\src\Metadata\Rule.xml" }
    $edit = @{ chg = 'Edit'; item = '$/ERP/UAT/Metadata/Other.xml'; local = "$dir\src\Metadata\Other.xml" }
    'new file' | Set-Content -LiteralPath $added.local
    'must stay' | Set-Content -LiteralPath $edit.local
    foreach ($action in 'Get','Apply','Resolved','Undo') {
        foreach ($marker in 'needs-build','needs-test') { [IO.File]::Delete("$dir\build\$marker") }
        if ($action -eq 'Undo') { $fixture.changes = @($added) }
        try {
            if ($action -eq 'Get') { & "$base\get-latest.ps1" -Client Demo }
            else { & "$base\merge.ps1" -Client Demo -Action $action -Changesets 123 -Files Rule.xml }
            throw 'Unexpected success'
        } catch { if ($_.Exception.Message -ne 'Interrupted') { throw } }
    }
    $fixture.fail = $false
    $fixture.invoked = @()
    $fixture.changes = @($added, $edit)
    try { & "$base\merge.ps1" -Client Demo -Action Undo; throw 'Mixed undo allowed' }
    catch { if ($_.Exception.Message -notmatch 'outside the merge') { throw } }
    if ($fixture.invoked -or (Get-Content -LiteralPath $edit.local) -ne 'must stay') { throw 'Unexpected edit or TF operation' }
    $fixture.changes = @($added)
    & "$base\merge.ps1" -Client Demo -Action Undo
    if ($fixture.invoked -contains '/recursive' -or $fixture.invoked -notcontains $added.item -or
        (Test-Path -LiteralPath $added.local) -or (Get-Content -LiteralPath $edit.local) -ne 'must stay') {
        throw 'Undo extended outside the merge or retained the added file'
    }
    '{"name":"Demo","taskOf":"Other"}' | Set-Content -LiteralPath "$dir\client.json"
    try { & "$base\get-latest.ps1" -Client Demo -Collection 'https://dev.azure.com/Example' -Branch '$/ERP/DEV' -Preview; throw 'Detached copy accepted' }
    catch { if ($_.Exception.Message -notmatch 'detached') { throw } }
    if ((Get-Content -Raw -LiteralPath "$dir\client.json" | ConvertFrom-Json).tfvc) { throw 'Task linked to TFVC' }
    Write-Host 'Offline TFVC mutation checks passed.'
} finally {
    $env:D365_ROOT = $previous
    if ((Resolve-Path -LiteralPath $base).Path -eq $base -and (Split-Path -Parent $base) -eq $temp.TrimEnd('\')) {
        Remove-Item -LiteralPath $base -Recurse -Force
    }
}
