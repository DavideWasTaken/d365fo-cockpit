# Detached task copies inherit the parent's local source (including pending edits), never its TFVC mapping.
#   .\task-workspace.ps1 -Client DemoA -Task 1234 -Action Create
#   .\task-workspace.ps1 -Client DemoA -Task 1234 -Action Compare [-OtherTask 1235]
# Complete preserves the copy for review. Only Remove deletes it, after explicit approval.
param(
    [Parameter(Mandatory)][ValidatePattern('\A[A-Za-z0-9_-]+\z')][string]$Client,
    [Parameter(Mandatory)][ValidateSet('Create','List','Suspend','Reopen','Compare','Complete','Remove')][string]$Action,
    [ValidateRange(1,2147483647)][int]$Task,
    [ValidateRange(1,2147483647)][int]$OtherTask,
    [switch]$DiscardChanges
)
$ErrorActionPreference = 'Stop'
if ($Action -ne 'List' -and !$Task) { throw 'Specify a positive task number.' }
if ($OtherTask -and ($Action -ne 'Compare' -or $OtherTask -eq $Task)) { throw 'Specify a different task to compare.' }
if ($DiscardChanges -and $Action -ne 'Remove') { throw 'DiscardChanges is for removal only.' }
. "$PSScriptRoot\working-copy.ps1"
$root = if ($env:D365_ROOT) { [IO.Path]::GetFullPath($env:D365_ROOT) } else { 'C:\D365' }
$parent = "$root\clients\$Client"
Assert-LocalPaths "$root\clients", $parent, "$parent\client.json", "$parent\src", "$parent\src\Metadata"
$cfg = [IO.File]::ReadAllText("$parent\client.json") | ConvertFrom-Json
if ($cfg.name -ne $Client -or $cfg.taskOf -or $cfg.trialOf) { throw 'Use an original client or branch, not a task or trial copy.' }
$Client = $cfg.name
$name = "$Client-task-$Task"
$dir = "$root\clients\$name"

function Get-TaskState([int]$Number) {
    $target = "$Client-task-$Number"
    $folder = "$root\clients\$target"
    Assert-LocalPaths $folder, "$folder\client.json", "$folder\task-state.json", "$folder\task-baseline.json"
    $copy = [IO.File]::ReadAllText("$folder\client.json") | ConvertFrom-Json
    $state = [IO.File]::ReadAllText("$folder\task-state.json") | ConvertFrom-Json
    if ($copy.name -ne $target -or $copy.taskOf -ne $Client -or $copy.task -ne $Number -or $copy.tfvc -or
        $state.task -ne $Number -or $state.client -ne $Client -or $state.status -notin 'active','suspended','completed') {
        throw "$target is not a verified task workspace of $Client."
    }
    $state
}

function Get-TaskChanges([string]$Folder, $State) {
    $file = "$Folder\task-baseline.json"
    if ((Get-FileHash -LiteralPath $file).Hash -ne $State.baseline) { throw "Task baseline changed in $Folder. Verify it manually." }
    $before = @{}
    ([IO.File]::ReadAllText($file) | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $before[$_.Name] = $_.Value }
    $after = Get-CockpitSource $Folder
    [pscustomobject]@{ before = $before; after = $after; changed = @(Get-CockpitDifferences $before $after) }
}

function New-TaskWorkspace {
    if (Test-Path -LiteralPath $dir) { throw "$name already exists." }
    if (!$cfg.packages -or $cfg.version -notmatch '\A[0-9]+(\.[0-9]+)+\z') { throw 'Select the parent version and packages first.' }
    $copy = [ordered]@{
        name = $name; task = $Task; taskOf = $Client
        branchOf = if ($cfg.branchOf) { $cfg.branchOf } else { $Client }
        version = $cfg.version; packages = @($cfg.packages); readOnly = @($cfg.readOnly | Where-Object { $_ })
    }
    # Publish only a complete, verified snapshot. Keep any interrupted staging folder outside the client list.
    $stage = "$parent\.creating-$Task"
    $source = Copy-CockpitSource $parent $stage
    Write-CockpitJson "$stage\client.json" $copy
    Write-CockpitJson "$stage\task-baseline.json" $source
    Write-CockpitJson "$stage\task-state.json" @{
        client = $Client; task = $Task; status = 'active'; updatedAt = [DateTime]::UtcNow.ToString('o')
        version = $cfg.version; branch = $cfg.tfvc.branch; baseline = (Get-FileHash -LiteralPath "$stage\task-baseline.json").Hash
    }
    foreach ($flag in 'needs-build','needs-test') { [IO.File]::WriteAllText("$stage\build\$flag",'') }
    if ((Resolve-Path -LiteralPath $stage).Path -ne $stage -or [IO.Path]::GetDirectoryName($dir) -ne "$root\clients") {
        throw 'Unexpected staging or destination path.'
    }
    [IO.Directory]::Move($stage, $dir)
    Write-Host "$name : detached source snapshot including any pending edits. Run prepare_client on $name."
}

$lock = Lock-CockpitResource "tasks-$Client"
try {
    if ($Action -eq 'Create') { New-TaskWorkspace; return }
    if ($Action -eq 'List') {
        foreach ($candidate in Get-ChildItem -LiteralPath "$root\clients" -Filter "$Client-task-*" -Directory) {
            if ($candidate.Name -notmatch "^$Client-task-([1-9][0-9]*)$" -or $candidate.LinkType -or
                ![IO.File]::Exists("$($candidate.FullName)\task-state.json")) { continue }
            $info = Get-TaskState ([int]$Matches[1])
            Write-Host "$($candidate.Name) : $($info.status) ($($info.version), $($info.updatedAt))"
        }
        return
    }

    $state = Get-TaskState $Task
    $changes = Get-TaskChanges $dir $state
    if ($Action -eq 'Compare') {
        if ($OtherTask) {
            $other = Get-TaskChanges "$root\clients\$Client-task-$OtherTask" (Get-TaskState $OtherTask)
            $against = "$Client-task-$OtherTask"
        } else {
            $against = $Client
            $current = Get-CockpitSource $parent
            $other = @{ after = $current; changed = @(Get-CockpitDifferences $changes.before $current) }
        }
        Write-Host "$name against $against. Paths changed since each snapshot."
        foreach ($path in (@($changes.changed) + @($other.changed) | Sort-Object -Unique)) {
            $label = if ($path -notin $changes.changed) { $against }
                elseif ($path -notin $other.changed) { $name }
                elseif ($changes.after[$path] -eq $other.after[$path]) { 'OVERLAP (same content)' } else { 'OVERLAP (different content)' }
            Write-Host "  $label  $path"
        }
        return
    }

    $job = "$dir\last-job.json"
    $last = if ([IO.File]::Exists($job)) { [IO.File]::ReadAllText($job) | ConvertFrom-Json }
    if ($last.status -eq 'running' -and ($last.child -ne $PID -or $last.step -ne 'task-workspace')) {
        throw 'A task operation is running or interrupted. Inspect the task session before continuing.'
    }
    if ($Action -eq 'Remove' -and $changes.changed -and !$DiscardChanges) {
        throw 'This workspace has changes. Review them and explicitly approve DiscardChanges to remove it.'
    }
    Assert-LocalPaths "$dir\run", "$dir\run\packages", "$dir\PackagesLocalDirectory", "$dir\build", "$dir\out", "$dir\mcp"
    if ($Action -eq 'Remove') { Assert-CockpitIndexClosed $dir }
    if ($Action -ne 'Reopen' -and [IO.File]::Exists("$dir\run\iisexpress.config")) {
        & "$PSScriptRoot\start-dynamics.ps1" -Client $name -Stop
    }
    if ($Action -eq 'Remove') {
        if ((Resolve-Path -LiteralPath $dir).Path -ne $dir -or [IO.Path]::GetDirectoryName($dir) -ne "$root\clients") {
            throw 'Unexpected task directory.'
        }
        if ([IO.File]::Exists("$dir\database.json") -or [IO.File]::Exists("$dir\run\database-ready")) {
            . "$PSScriptRoot\local-database.ps1"
            Remove-ClientDatabase $name
        }
        . "$PSScriptRoot\client-environment.ps1"
        Remove-Generated "$dir\run"
        Remove-Generated "$dir\PackagesLocalDirectory"
        Remove-Generated $dir
        Write-Host "$name removed."
        return
    }
    $state.status = switch ($Action) { 'Suspend' { 'suspended' } 'Reopen' { 'active' } 'Complete' { 'completed' } }
    $state.updatedAt = [DateTime]::UtcNow.ToString('o')
    Write-CockpitJson "$dir\task-state.json" $state
    Write-Host "$name : $($state.status), $($changes.changed.Count) changed paths. Nothing merged or submitted."
    if ($state.version -ne $cfg.version -or $state.branch -ne $cfg.tfvc.branch) { Write-Warning 'Parent version or branch has changed since creation.' }
} finally { $lock.Dispose() }
