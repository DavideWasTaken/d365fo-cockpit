# An interrupted operation leaves its invalidation marker in place. Last-good files alone are never evidence.
if (-not ('Cockpit.SourceDigest' -as [type])) { Add-Type -Path "$PSScriptRoot\SourceDigest.cs" }

function Get-SourceInputs([string]$Path) {
    $values = @{}
    foreach ($pair in [Cockpit.SourceDigest]::Inputs($Path).GetEnumerator()) { $values[$pair.Key] = $pair.Value }
    $values
}

function Test-SourceInputs($Actual, $Expected) {
    if ($Expected -is [Collections.IDictionary]) {
        if ($Actual.Count -ne $Expected.Count) { return $false }
    } elseif ($Actual.Count -ne @($Expected.PSObject.Properties).Count) { return $false }
    foreach ($name in $Actual.Keys) { if ($Actual[$name] -cne $Expected.$name) { return $false } }
    $true
}

function Save-BuildRecord([string]$Path, $Value) {
    $temp = "$Path.$([guid]::NewGuid()).tmp"
    [IO.File]::WriteAllText($temp, ($Value | ConvertTo-Json -Depth 10 -Compress))
    if ([IO.File]::Exists($Path)) { [IO.File]::Replace($temp, $Path, [NullString]::Value) }
    else { [IO.File]::Move($temp, $Path) }
}

function Test-PackageOutput([string]$Dir, [string]$Package) {
    $file = Get-Item -LiteralPath "$Dir\out\$Package\bin\Dynamics.AX.$Package.dll" -ErrorAction SilentlyContinue
    $file -is [IO.FileInfo] -and $file.Length -gt 0 -and !($file.Attributes -band [IO.FileAttributes]::ReparsePoint)
}

function Assert-CurrentBuild([string]$Dir) {
    $path = "$Dir\build\validation.json"
    $message = 'No current green build. Run build_and_test first.'
    if ((Test-Path -LiteralPath "$Dir\build\needs-build") -or ![IO.File]::Exists($path)) { throw $message }
    $record = [IO.File]::ReadAllText($path) | ConvertFrom-Json
    $config = [IO.File]::ReadAllText("$Dir\client.json") | ConvertFrom-Json
    if (!$record.id -or !$config.packages -or $record.version -ne $config.version -or
        ($config.packages -join '|') -cne ($record.packages -join '|')) { throw $message }
    foreach ($name in $config.packages) {
        if ($name -notmatch '^[A-Za-z0-9_-]+([. ][A-Za-z0-9_-]+)*$' -or !$record.fingerprints.$name -or !$record.inputs.$name -or
            !(Test-PackageOutput $Dir $name) -or
            (Get-Content -Raw -LiteralPath "$Dir\build\projects\$name\good-build.txt" -ErrorAction SilentlyContinue) -cne $record.fingerprints.$name) { throw $message }
    }
    if (!(Test-SourceInputs (Get-SourceInputs "$Dir\src\Metadata") $record.inputs)) { throw "Source changed. $message" }
    $record
}

function Assert-CurrentDatabase([string]$Dir, $Receipt) {
    if (!$Receipt.id -or ![IO.File]::Exists("$Dir\run\database-ready") -or
        (Get-Content -Raw -LiteralPath "$Dir\run\runtime-build" -ErrorAction SilentlyContinue) -cne $Receipt.id -or
        (Get-Content -Raw -LiteralPath "$Dir\run\synchronized" -ErrorAction SilentlyContinue) -cne $Receipt.id) {
        throw 'Runtime or database is out of date. Run build_and_test first.'
    }
}

function Get-TestSummary([string]$Dir, $Receipt) {
    $path = "$Dir\build\tests.json"
    if ($Receipt.id -and [IO.File]::Exists($path) -and ![IO.File]::Exists("$Dir\build\needs-test")) {
        $result = [IO.File]::ReadAllText($path) | ConvertFrom-Json
        if ($result.id -ceq $Receipt.id -and $result.status -in 'passed','none' -and $result.summary) { return $result.summary }
    }
    'NOT PASSED since the last change or test attempt'
}

function Get-RegressionSummary([string]$Dir, $Receipt) {
    $registry = "$Dir\regressions.json"
    if (![IO.File]::Exists($registry)) { return }
    $entries = [IO.File]::ReadAllText($registry) | ConvertFrom-Json
    if (!$entries) { return }
    $message = 'NOT PASSED for the complete approved regression suite on this build'
    $record = "$Dir\build\regression-results.json"
    if (![IO.File]::Exists($record) -or [IO.File]::Exists("$Dir\build\needs-test")) { return $message }
    $result = [IO.File]::ReadAllText($record) | ConvertFrom-Json
    if (!$Receipt.id -or $result.id -cne $Receipt.id -or $result.status -ne 'passed' -or
        $result.dependenciesChecked -isnot [bool] -or !$result.dependenciesChecked -or
        $result.registry -ne (Get-FileHash -LiteralPath $registry).Hash -or !$result.tests -or
        (Compare-Object @($entries | ForEach-Object test) @($result.tests))) { return $message }
    "Approved regressions $($result.summary)"
}
