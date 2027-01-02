# Windows PowerShell 5.1. All sources, mutable state and links live under this temporary root.
$ErrorActionPreference = 'Stop'
$scriptPath = "$PSScriptRoot\..\scripts\task-workspace.ps1"
$previous = $env:D365_ROOT
$fixture = Join-Path ([IO.Path]::GetTempPath()) "cockpit-task-$([guid]::NewGuid())"
$clients = "$fixture\clients"
$parent = "$clients\DemoA"
$first = "$parent-task-1234"
$second = "$parent-task-1235"
$relative = 'DemoBase\DemoBase\AxClass\Rule.xml'
$baseline = 'start'
function Assert-Refused([scriptblock]$Action, [string]$Expected) {
    try { & $Action 6>$null } catch { if ($_.Exception.Message -match $Expected) { return }; throw }
    throw "Accepted an operation that should fail with $Expected."
}
function Get-Status([string]$Dir) { (Get-Content -LiteralPath "$Dir\task-state.json" -Raw | ConvertFrom-Json).status }
function Write-Rule([string]$Dir, [string]$Text) {
    $file = "$Dir\src\Metadata\$relative"
    [IO.Directory]::CreateDirectory((Split-Path -Parent $file)) | Out-Null
    [IO.File]::WriteAllText($file, $Text)
}

try {
    $env:D365_ROOT = $fixture
    Write-Rule $parent $baseline
    New-Item -ItemType Directory -Path "$parent\run", "$parent\build", "$parent\mcp", "$parent\out", "$fixture\versions\10.0.99", "$clients\DemoB" | Out-Null
    foreach ($path in 'run\database-ready','build\tests.txt','mcp\index','out\binary','database.json','src\Metadata\Example.backup-1','last-job.json') {
        [IO.File]::WriteAllText("$parent\$path", 'private')
    }
    [IO.File]::WriteAllText("$parent\client.json", '{"name":"DemoA","packages":["DemoBase","Addon"],"readOnly":["Addon"],"version":"10.0.99","mcpPort":3001,"tfvc":{"collection":"https://dev.azure.com/Example","branch":"$/Demo/Main"}}')
    [IO.File]::WriteAllText("$clients\DemoB\client.json", '{"name":"DemoB","version":"10.0.99"}')
    if (-not (Test-Path -LiteralPath $scriptPath)) { throw 'No isolated workspace for tasks on the same client.' }
    & $scriptPath -Client DemoA -Task 1234 -Action Create
    & $scriptPath -Client DemoA -Task 1235 -Action Create
    Assert-Refused { & $scriptPath -Client DemoA -Task 1234 -Action Create } 'already'
    Assert-Refused { & $scriptPath -Client DemoA-task-1235 -Task 1236 -Action Create } 'task'
    Assert-Refused { $Client = 'DemoA-task-1235'; . "$PSScriptRoot\..\scripts\azure-devops.ps1" } 'detached|task workspace'
    foreach ($dir in $first, $second) {
        $cfg = Get-Content -LiteralPath "$dir\client.json" -Raw | ConvertFrom-Json
        if ($cfg.tfvc -or $cfg.mcpPort -or $cfg.branchOf -ne 'DemoA' -or $cfg.taskOf -ne 'DemoA' -or
            $cfg.readOnly -notcontains 'Addon' -or $cfg.packages -notcontains 'DemoBase') { throw 'Unsafe task configuration.' }
        if ((Get-Status $dir) -ne 'active') { throw 'Inactive workspace.' }
        $old = Get-Content -LiteralPath "$dir\task-baseline.json" -Raw | ConvertFrom-Json
        if ($old.$relative -ne (Get-FileHash -LiteralPath "$parent\src\Metadata\$relative").Hash) { throw 'Baseline unusable for SysTest.' }
        foreach ($path in 'run\database-ready','build\tests.txt','mcp\index','out\binary','database.json','src\Metadata\Example.backup-1','last-job.json') {
            if (Test-Path -LiteralPath "$dir\$path") { throw "Copied $path from parent." }
        }
    }
    . "$PSScriptRoot\..\scripts\working-copy.ps1"
    $root = $fixture
    $lock = Lock-CockpitResource 'tasks-DemoA'
    try { Assert-Refused { & $scriptPath -Client DemoA -Task 1234 -Action Suspend } 'busy' }
    finally { $lock.Dispose() }
    if (-not (Get-Command Set-CockpitPort -ErrorAction SilentlyContinue)) { throw 'No protected port allocator.' }
    $port1 = (Set-CockpitPort $first).mcpPort
    $port2 = (Set-CockpitPort $second).mcpPort
    if ($port1 -ne 3002 -or $port2 -ne 3003 -or (Set-CockpitPort $first).mcpPort -ne $port1) { throw 'Unstable or duplicate port.' }
    Write-Rule $first 'edit one'
    if ([IO.File]::ReadAllText("$parent\src\Metadata\$relative") -ne $baseline -or
        [IO.File]::ReadAllText("$second\src\Metadata\$relative") -ne $baseline) { throw 'Workspaces share mutable source.' }
    $compare = (& $scriptPath -Client DemoA -Task 1234 -OtherTask 1235 -Action Compare 6>&1) -join ' '
    if ($compare -notmatch 'Rule.xml' -or $compare -match 'OVERLAP.*Rule.xml') { throw "Wrong comparison: $compare" }
    Write-Rule $second 'edit two'
    $compare = (& $scriptPath -Client DemoA -Task 1234 -OtherTask 1235 -Action Compare 6>&1) -join ' '
    if ($compare -notmatch 'OVERLAP.*Rule.xml') { throw "Missing overlap: $compare" }
    Write-Rule $parent 'later parent edit'
    $compare = (& $scriptPath -Client DemoA -Task 1234 -Action Compare 6>&1) -join ' '
    if ($compare -notmatch 'OVERLAP.*Rule.xml') { throw "Missing parent overlap: $compare" }
    Write-CockpitJson "$first\last-job.json" @{status='running';child=$PID;step='build'}
    Assert-Refused { & $scriptPath -Client DemoA -Task 1234 -Action Suspend } 'running'
    Write-CockpitJson "$first\last-job.json" @{status='running';child=$PID;step='task-workspace'}
    & $scriptPath -Client DemoA -Task 1234 -Action Suspend
    Write-CockpitJson "$first\last-job.json" @{status='finished'}
    if ((Get-Status $first) -ne 'suspended') { throw 'Suspend failed.' }
    & $scriptPath -Client DemoA -Task 1234 -Action Reopen
    if ((Get-Status $first) -ne 'active') { throw 'Reopen failed.' }
    & $scriptPath -Client DemoA -Task 1234 -Action Complete
    if ((Get-Status $first) -ne 'completed' -or [IO.File]::ReadAllText("$parent\src\Metadata\$relative") -ne 'later parent edit') { throw 'Completion mutated the parent.' }
    $report = (& $scriptPath -Client DemoA -Action List 6>&1) -join ' '
    if ($report -notmatch '1234.*completed' -or $report -notmatch '1235.*active' -or $report -match 'DemoB') { throw 'Invalid workspace listing.' }
    Assert-Refused { & $scriptPath -Client DemoA -Task 1234 -Action Remove } 'changes'
    $databases = [IO.Directory]::CreateDirectory("$first\mcp\data").FullName
    foreach ($db in 'xpp-metadata.db','xpp-metadata-labels.db','references.db','references.db-wal') {
        [IO.File]::WriteAllText("$databases\$db", 'fixture')
        $held = [IO.File]::Open("$databases\$db", 'Open','Read','ReadWrite')
        try { Assert-Refused { & $scriptPath -Client DemoA -Task 1234 -Action Remove -DiscardChanges } 'index.*in use' }
        finally { $held.Dispose() }
        if (!(Test-Path -LiteralPath "$first\client.json") -or !(Test-Path -LiteralPath "$first\src\Metadata\$relative")) {
            throw 'Cleanup started while an index was in use.'
        }
    }
    New-Item -ItemType Junction -Path "$first\PackagesLocalDirectory" -Value "$clients\DemoB" | Out-Null
    Assert-Refused { & $scriptPath -Client DemoA -Task 1234 -Action Remove -DiscardChanges } 'link'
    [IO.Directory]::Delete("$first\PackagesLocalDirectory")
    New-Item -ItemType Directory -Path "$first\run\packages" | Out-Null
    New-Item -ItemType Junction -Path "$first\run\packages\Standard" -Value "$clients\DemoB" | Out-Null
    & $scriptPath -Client DemoA -Task 1234 -Action Remove -DiscardChanges
    if ((Test-Path -LiteralPath $first) -or !(Test-Path -LiteralPath "$clients\DemoB\client.json")) { throw 'Unsafe removal.' }
    [IO.File]::WriteAllText("$second\task-baseline.json", '{}')
    Assert-Refused { & $scriptPath -Client DemoA -Task 1235 -Action Remove -DiscardChanges } 'baseline'
    New-Item -ItemType Junction -Path "$parent\src\Metadata\Redirected" -Value "$clients\DemoB" | Out-Null
    Assert-Refused { & $scriptPath -Client DemoA -Task 1236 -Action Create } 'link'
    if (Test-Path -LiteralPath "$parent-task-1236") { throw 'Partial workspace exposed.' }
    Write-Host 'Task workspace lifecycle, isolation, overlap and safe removal passed.'
} finally {
    $env:D365_ROOT = $previous
    if ((Resolve-Path -LiteralPath $fixture).Path -eq $fixture) {
        foreach ($link in "$parent\src\Metadata\Redirected", "$first\PackagesLocalDirectory", "$first\run\packages\Standard") {
            if ((Get-Item -LiteralPath $link -ErrorAction SilentlyContinue).LinkType) { [IO.Directory]::Delete($link) }
        }
        Remove-Item -LiteralPath $fixture -Recurse -Force
    }
}
