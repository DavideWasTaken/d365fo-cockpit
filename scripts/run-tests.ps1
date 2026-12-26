# Runs SysTest classes against a client's local database, without a browser or a sign-in.
#   .\run-tests.ps1 -Client Contoso                        the test classes of the change in progress
#   .\run-tests.ps1 -Client Contoso -Tests MyRuleTest
# The tests that were already in a client's Azure DevOps are never run: they expect its data, and may call its external systems.
# A client without Azure DevOps runs every class extending SysTestCase. A trial copy runs those that differ from its client.
param([Parameter(Mandatory)][string]$Client, [string[]]$Tests)
$testStart = Get-Date
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\local-database.ps1"
$root = if ($env:D365_ROOT) { $env:D365_ROOT } else { 'C:\D365' }
$clientDir = "$root\clients\$Client"
$run = "$clientDir\run"
$cfg = Get-Content "$clientDir\client.json" -Raw | ConvertFrom-Json
$bin = "$run\packages\bin"
if (-not (Test-Path "$bin\SysTestConsole.17.0.exe")) { throw "Run prepare-runtime.ps1 -Client $Client first." }
$pending = "$clientDir\build\needs-test"
if (Test-Path "$clientDir\build\needs-build") { throw "$Client has changes without a green build. Run build.ps1 -Client $Client -Changed first." }
$complete = -not $Tests
if ($Tests) { $Tests = @($Tests -split ',') } else {
    $Tests = @(foreach ($p in $cfg.packages | Where-Object { $cfg.readOnly -notcontains $_ }) {
        Get-ChildItem "$clientDir\src\Metadata\$p\*\AxClass\*.xml" | Where-Object { Select-String -LiteralPath $_.FullName -Pattern 'extends\s+SysTestCase' -Quiet } | ForEach-Object BaseName
    })
    if ($Tests -and $cfg.tfvc.branch) {
        . "$PSScriptRoot\azure-devops.ps1"
        Connect-Tfvc
        Push-Location "$clientDir\src"
        try { Invoke-Tf (@('status') + @($maps.Values) + @('/recursive', '/format:detailed')) -Allowed 0, 1 } finally { Pop-Location }
        $changed = @($tfOutput | Where-Object { $_ -match '^\$/.+/AxClass/([^/;]+)\.xml' } | ForEach-Object { $Matches[1] })   # new files too
        $Tests = @($Tests | Where-Object { $changed -contains $_ })
    }
    if ($Tests -and $cfg.trialOf) {
        $base = Get-Content "$clientDir\trial.json" -Raw | ConvertFrom-Json
        $changed = @(foreach ($p in $cfg.packages) { Get-ChildItem "$clientDir\src\Metadata\$p\*\AxClass\*.xml" | Where-Object { $Tests -contains $_.BaseName -and
            $base.($_.FullName.Substring("$clientDir\src\Metadata\".Length)) -ne (Get-FileHash -LiteralPath $_.FullName).Hash } | ForEach-Object BaseName })
        $Tests = @($Tests | Where-Object { $changed -contains $_ })
    }
    $summary = "$clientDir\build\tests.txt"   # for the check-in
    if (-not $Tests) { Write-Host "$Client : this change has no tests"; [IO.File]::WriteAllText($summary, 'none in this change'); Remove-Item $pending -ErrorAction SilentlyContinue; exit 0 }
}

if (-not (Test-Path "$run\database-ready")) { throw "Run sync-database.ps1 -Client $Client first." }
$db = Open-ClientDatabase $Client
Set-AosSettings "$bin\SysTestConsole.17.0.exe.config" "$run\packages" $db -Bindings

$result = "$run\logs\tests.xml"
$log = "$run\logs\tests.log"
New-Item -ItemType Directory -Force "$run\logs" | Out-Null
Remove-Item $result -ErrorAction SilentlyContinue
$start = Get-Date
$p = Start-Process "$bin\SysTestConsole.17.0.exe" -PassThru -Wait -NoNewWindow -WorkingDirectory $bin -RedirectStandardOutput $log -RedirectStandardError "$log.err" -ArgumentList "/test:$($Tests -join ',')", "/xml:`"$result`"", "/database:$($db.Name)", '/unattended'
if (-not (Test-Path $result)) { throw "$Client : the tests did not run (exit code $($p.ExitCode)). Details in $log" }
$cases = @(([xml](Get-Content $result -Raw)).SelectNodes('//test-case'))
$failed = @($cases | Where-Object { $_.success -ne 'True' })
foreach ($c in $failed) {
    # The message, then only the stack lines that point to a line of the client's X++. Everything is in tests.xml.
    $lines = @($c.InnerText.Trim() -replace '\s+Call stack:\s*', "`n   " -split '\r?\n')
    $message = @($lines | Where-Object { $_ -notmatch '^\s+\w+ [^ ]+(\.|::)' } | Select-Object -First 6) -join ' '
    Write-Host "  FAILED $($c.name): $message"
    $lines | Where-Object { $_ -match 'xppSource://Source/(.+)' } | Select-Object -First 5 | ForEach-Object { Write-Host "    $($_ -replace '^.*xppSource://Source/', '')" }
}
Write-Host "$Client : $($cases.Count - $failed.Count) of $($cases.Count) tests passed, $([int]((Get-Date) - $start).TotalSeconds) s"
if ($failed -or -not $cases) { exit 1 }
if ($complete) { [IO.File]::WriteAllText($summary, "passed, $($cases.Count) of $($cases.Count)") }
$flag = Get-Item $pending -ErrorAction SilentlyContinue
if ($complete -and $flag -and $flag.LastWriteTime -lt $testStart) { Remove-Item $flag }
