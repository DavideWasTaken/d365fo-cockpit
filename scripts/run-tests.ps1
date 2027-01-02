# Runs SysTest classes against a client's local database, without a browser or a sign-in.
#   .\run-tests.ps1 -Client Contoso                        the test classes of the change in progress
#   .\run-tests.ps1 -Client Contoso -Tests MyRuleTest
#   .\run-tests.ps1 -Client Contoso -Tests MyRuleTest -Regression   explicitly reviewed registry entries only
# Trial and task copies exclude unchanged inherited classes. Existing TFVC tests never run by default.
param([Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9_-]+$')][string]$Client, [string[]]$Tests, [switch]$Regression)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\local-database.ps1"
. "$PSScriptRoot\build-state.ps1"
$root = if ($env:D365_ROOT) { $env:D365_ROOT } else { 'C:\D365' }
$clientDir = "$root\clients\$Client"
$run = "$clientDir\run"
$pending = "$clientDir\build\needs-test"
$summary = "$clientDir\build\tests.txt"
$record = "$clientDir\build\tests.json"
$prior = if ($Regression -and ![IO.File]::Exists($pending) -and [IO.File]::Exists($record)) {
    [IO.File]::ReadAllText($record) | ConvertFrom-Json
}
# Invalidate before discovery, SQL, config writes or process startup. An interruption is not a pass.
$attempt = [guid]::NewGuid().ToString()
[IO.File]::WriteAllText($pending, $attempt)
if ($Regression -and [IO.File]::Exists("$clientDir\build\regression-results.json")) {
    Remove-Item -LiteralPath "$clientDir\build\regression-results.json"
}
foreach ($file in $record,$summary) { if ([IO.File]::Exists($file)) { Remove-Item -LiteralPath $file } }
$receipt = Assert-CurrentBuild $clientDir
Assert-CurrentDatabase $clientDir $receipt
$cfg = Get-Content "$clientDir\client.json" -Raw | ConvertFrom-Json
if ($cfg.trialOf -and $cfg.trialBaseline -and $cfg.trialBaseline -ne (Get-FileHash -LiteralPath "$clientDir\trial.json").Hash) {
    throw 'Trial baseline changed. Verify the copy before running tests.'
}
if ($cfg.taskOf) {
    $workspace = [IO.File]::ReadAllText("$clientDir\task-state.json") | ConvertFrom-Json
    if ($workspace.client -ne $cfg.taskOf -or $workspace.task -ne $cfg.task -or $workspace.status -ne 'active' -or
        $workspace.baseline -ne (Get-FileHash -LiteralPath "$clientDir\task-baseline.json").Hash) {
        throw 'Task workspace inactive or baseline changed. Verify the task before running tests.'
    }
}

function Complete-TestRun([string]$Status, [string]$Message) {
    if ((Assert-CurrentBuild $clientDir).id -cne $receipt.id -or [IO.File]::ReadAllText($pending) -cne $attempt) {
        throw 'Source, build or validation changed during the test run. Repeat the checks.'
    }
    Assert-CurrentDatabase $clientDir $receipt
    $result = @{id=$receipt.id; status=$Status; summary=$Message; tests=@($Tests); attempt=$attempt}
    if ($Regression) {
        $result.registry = $approvedRegistry
        $result.dependenciesChecked = $true
        $result.methods = @($methods)
        Save-BuildRecord "$clientDir\build\regression-results.json" $result
        if ($prior.id -cne $receipt.id -or $prior.status -notin 'none','passed') { return }
        $result = $prior
    } elseif (!$complete) { return }
    Save-BuildRecord $record $result
    [IO.File]::WriteAllText($summary, $result.summary)
    Remove-Item -LiteralPath $pending
}
$bin = "$run\packages\bin"
if (-not (Test-Path "$bin\SysTestConsole.17.0.exe")) { throw "Run prepare-runtime.ps1 -Client $Client first." }
if ($Regression -and !$Tests) { throw 'Specify approved test classes for regression testing.' }
$complete = -not $Tests
$classes = @{}
foreach ($p in $cfg.packages | Where-Object { $cfg.readOnly -notcontains $_ }) {
    foreach ($file in Get-ChildItem "$clientDir\src\Metadata\$p\*\AxClass\*.xml") {
        if (!(Select-String -LiteralPath $file.FullName -Pattern 'extends\s+SysTestCase\b' -Quiet)) { continue }
        if ($classes.ContainsKey($file.BaseName)) { throw "Ambiguous SysTest class $($file.BaseName)." }
        $classes[$file.BaseName] = $file
    }
}
if ($Tests) { $Tests = @($Tests -split ',') }
if (!$Regression) {
    # Explicit selection narrows the allowed set. It cannot authorize inherited tests on its own.
    $eligible = @($classes.Keys | Sort-Object)
    if ($eligible -and $cfg.tfvc.branch) {
        . "$PSScriptRoot\azure-devops.ps1"
        Connect-Tfvc
        Push-Location "$clientDir\src"
        try {
            Assert-Workspace
            Invoke-Tf (@('status') + @($maps.Values) + @('/recursive', '/format:detailed'))
        } finally { Pop-Location }
        $changed = @($tfOutput | Where-Object { $_ -match '^\s*(\$/.+/AxClass/[^/;]+\.xml)\s*(?:;.*)?$' } | ForEach-Object { $Matches[1] })
        $prefix = "$($cfg.tfvc.branch.TrimEnd('/'))/Metadata/"
        $eligible = @($eligible | Where-Object {
            $relative = $classes[$_].FullName.Substring("$clientDir\src\Metadata\".Length).Replace('\','/')
            $changed -contains "$prefix$relative"
        })
    } elseif ($cfg.tfvc) {
        $eligible = @()
    } elseif (!$cfg.taskOf -and !$cfg.trialOf -and $complete -and $eligible) {
        # A standalone source import has no trustworthy changed-file boundary.
        Write-Host "$Client : no source baseline. Review and approve synthetic regressions before running inherited tests."
        $eligible = @()
    }
    if ($eligible -and ($cfg.trialOf -or $cfg.taskOf)) {
        $baseline = if ($cfg.taskOf) { 'task-baseline.json' } else { 'trial.json' }
        $base = [IO.File]::ReadAllText("$clientDir\$baseline") | ConvertFrom-Json
        if ($null -eq $base) { throw 'Cannot establish the original test selection.' }
        $eligible = @($eligible | Where-Object {
            $path = $classes[$_].FullName
            $base.($path.Substring("$clientDir\src\Metadata\".Length)) -ne (Get-FileHash -LiteralPath $path).Hash
        })
    }
    if ($complete) { $Tests = $eligible }
    if (-not $Tests) { Complete-TestRun none 'none in this change'; Write-Host "$Client : this change has no tests"; exit 0 }
}

$registry = "$clientDir\regressions.json"
$approvedRegistry = if ([IO.File]::Exists($registry)) { (Get-FileHash -LiteralPath $registry).Hash }
$entries = if ([IO.File]::Exists($registry)) { [IO.File]::ReadAllText($registry) | ConvertFrom-Json }
$reviewed = @()
foreach ($name in $Tests) {
    if ($name -notmatch '^[A-Za-z_][A-Za-z0-9_]*$') { throw 'Supply SysTest class names only.' }
    if (!$classes.ContainsKey($name)) { throw "Unknown or read-only test class $name." }
    $approval = @($entries | Where-Object { $_.test -eq $name })
    if ($Regression -or $approval.Count -or (($cfg.tfvc -or $cfg.taskOf -or $cfg.trialOf) -and $name -notin $eligible)) {
        $file = $classes[$name]
        if ($approval.Count -ne 1 -or !$file -or $file.FullName -ne "$clientDir\src\Metadata\$($approval[0].package)\$($approval[0].model)\AxClass\$name.xml" -or
            $approval[0].digest -ne (Get-FileHash -LiteralPath $file.FullName).Hash) { throw "Review and approve $name before testing." }
        $reviewed += $approval[0].test
    }
}
if ($reviewed.Count) {
    # Also guard the ordinary changed-test path when a registered test is eligible there.
    $gate = & "$root\tools\node24\node.exe" --no-warnings "$PSScriptRoot\..\mcp\regression.mjs" $clientDir ($reviewed -join ',')
    if ($LASTEXITCODE -ne 0 -or $gate -cne 'APPROVED' -or
        $approvedRegistry -cne (Get-FileHash -LiteralPath $registry).Hash -or (Assert-CurrentBuild $clientDir).id -cne $receipt.id) {
        throw 'Review and approve the selected test classes and helpers before testing.'
    }
}
$db = Open-ClientDatabase $Client
Set-AosSettings "$bin\SysTestConsole.17.0.exe.config" "$run\packages" $db -Bindings

$result = "$run\logs\tests.xml"
$log = "$run\logs\tests.log"
New-Item -ItemType Directory -Force "$run\logs" | Out-Null
if ([IO.File]::Exists($result)) { Remove-Item -LiteralPath $result }
$start = Get-Date
$p = Start-Process "$bin\SysTestConsole.17.0.exe" -PassThru -Wait -NoNewWindow -WorkingDirectory $bin -RedirectStandardOutput $log -RedirectStandardError "$log.err" -ArgumentList "/test:$($Tests -join ',')", "/xml:`"$result`"", "/database:$($db.Name)", '/unattended'
if (-not (Test-Path $result)) { throw "$Client : the tests did not run (exit code $($p.ExitCode)). Details in $log" }
$xml = [xml][IO.File]::ReadAllText($result)
$cases = @($xml.SelectNodes('//test-case'))
$failed = @($cases | Where-Object { $_.success -ne 'True' -or $_.executed -eq 'False' -or ($_.result -and $_.result -notin 'Success','Passed') })
foreach ($c in $failed) {
    # The message, then only the stack lines that point to a line of the client's X++. Everything is in tests.xml.
    $lines = @($c.InnerText.Trim() -replace '\s+Call stack:\s*', "`n   " -split '\r?\n')
    $message = @($lines | Where-Object { $_ -notmatch '^\s+\w+ [^ ]+(\.|::)' } | Select-Object -First 6) -join ' '
    Write-Host "  FAILED $($c.name): $message"
    $lines | Where-Object { $_ -match 'xppSource://Source/(.+)' } | Select-Object -First 5 | ForEach-Object { Write-Host "    $($_ -replace '^.*xppSource://Source/', '')" }
}
if (!$cases -or ($xml.DocumentElement.total -and [int]$xml.DocumentElement.total -ne $cases.Count) -or
    $xml.SelectNodes('//*[@errors>0 or @not-run>0 or @skipped>0 or translate(@executed,"FALSE","false")="false" or translate(@skipped,"TRUE","true")="true"]').Count) {
    throw "Failed or incomplete SysTest run (exit $($p.ExitCode)). See $result."
}
# Validate coverage before recording either a green suite or a red reproduction baseline.
$observed = @(foreach ($case in $cases) {
    [pscustomobject]@{
        names = ($case.SelectNodes('ancestor-or-self::*/@name | @classname | @fullname | @class') | ForEach-Object Value) -join '.'
        case = $case
    }
})
$methods = @()
foreach ($name in $Tests) {
    $matchesForClass = @($observed | Where-Object { $_.names -match ("\b" + [regex]::Escape($name) + "\b") })
    if (!$matchesForClass) { throw "No SysTest result for $name." }
    if (!$classes[$name]) { continue }
    $metadata = [xml][IO.File]::ReadAllText($classes[$name].FullName)
    foreach ($method in $metadata.SelectNodes("//*[local-name()='Method']")) {
        if ($method.SelectSingleNode("*[local-name()='Source']").InnerText -notmatch '\[\s*SysTestMethod\b') { continue }
        $pattern = '(?:^|[.:])' + [regex]::Escape($method.Name) + '(?:$|\()'
        $rows = @($matchesForClass | Where-Object { $_.case.name -match $pattern })
        if (!$rows) { throw "Missing SysTest result for $name.$($method.Name)." }
        foreach ($row in $rows) {
            $methods += @{test=$name;method=[string]$method.Name;status=if ($row.case.success -eq 'True') {'passed'} else {'failed'}}
        }
    }
}
if ($Regression -and $Tests.Count -eq 1 -and $failed -and $p.ExitCode -in 0,2) {
    $errors = @($failed | Where-Object {
        $_.success -ne 'False' -or !($_.SelectSingleNode('failure')) -or ($_.result -and $_.result -notin 'Failure','Failed')
    })
    if (!$errors -and ($methods.status -contains 'failed') -and (Assert-CurrentBuild $clientDir).id -ceq $receipt.id -and
        [IO.File]::ReadAllText($pending) -ceq $attempt) {
        Assert-CurrentDatabase $clientDir $receipt
        Save-BuildRecord "$clientDir\build\regression-results.json" @{
            id=$receipt.id; status='failed'; tests=@($Tests); attempt=$attempt; methods=$methods; registry=$approvedRegistry; dependenciesChecked=$true
        }
    }
}
if ($p.ExitCode -ne 0 -or $failed -or $xml.SelectNodes('//*[translate(@success,"FALSE","false")="false" or @failures>0]').Count) {
    throw "Failed or incomplete SysTest run (exit $($p.ExitCode)). See $result."
}
Complete-TestRun passed "passed, $($cases.Count) of $($cases.Count)"
Write-Host "$Client : $($cases.Count) of $($cases.Count) tests passed, $([int]((Get-Date) - $start).TotalSeconds) s"
