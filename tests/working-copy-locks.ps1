# Windows PowerShell. No site or SQL access, even if a safety check regresses.
$ErrorActionPreference = 'Stop'
$previous = $env:D365_ROOT
$root = Join-Path ([IO.Path]::GetTempPath()) "cockpit-locks-$([guid]::NewGuid())"
$source = "$PSScriptRoot\..\scripts"
foreach ($scriptName in 'add-version','prepare-references','new-client','try-version','remove-version') {
    $rules = (Get-Command "$source\$scriptName.ps1").Parameters['Version'].Attributes |
        Where-Object { $_ -is [Management.Automation.ValidatePatternAttribute] }
    if (!$rules -or '10.0.45' -notmatch $rules.RegexPattern -or '..' -match $rules.RegexPattern -or '10..45' -match $rules.RegexPattern) {
        throw "Unsafe Dynamics version path in $scriptName."
    }
}
$scripts = "$root\scripts"
$parent = "$root\clients\Example"
$child = "$parent-10-0-99"
$metadata = 'src\Metadata\Demo\Demo\AxClass'
function Assert-InUse([string]$Folder, [scriptblock]$Action) {
    $stream = [IO.File]::Open("$Folder\mcp\data\references.db",'Open','Read','ReadWrite')
    try {
        try { & $Action; throw 'Missing index preflight.' }
        catch { if ($_.Exception.Message -notmatch 'index.*in use') { throw } }
        if ([IO.File]::ReadAllText("$parent\$metadata\Rule.xml") -ne 'original') { throw 'Source was replaced before checking the index.' }
    } finally { $stream.Dispose() }
}
try {
    $env:D365_ROOT = $root
    New-Item -ItemType Directory -Path $scripts,"$root\versions\10.0.99" | Out-Null
    foreach ($s in 'working-copy','database-identity','client-environment','remove-version','try-version','new-client') {
        Copy-Item -LiteralPath "$source\$s.ps1" -Destination $scripts
    }
    Copy-Item -LiteralPath "$source\SourceDigest.cs" -Destination $scripts
    'param($Client, [switch]$Stop); throw "Unexpected site operation"' | Set-Content "$scripts\start-dynamics.ps1"
    'function Remove-ClientDatabase { throw "Unexpected SQL operation" }' | Set-Content "$scripts\local-database.ps1"
    'function Assert-CurrentBuild { return @{} }' | Set-Content "$scripts\build-state.ps1"
    foreach ($dir in $parent, $child) {
        New-Item -ItemType Directory -Path "$dir\mcp\data", "$dir\$metadata", "$dir\build\projects\Demo" | Out-Null
        [IO.File]::WriteAllText("$dir\mcp\data\references.db",'fixture')
        [IO.File]::WriteAllText("$dir\build\projects\Demo\good-build.txt",'fixture')
    }
    [IO.File]::WriteAllText("$parent\client.json",'{"name":"Example","version":"10.0.99","packages":["Demo"]}')
    [IO.File]::WriteAllText("$child\client.json",'{"name":"Example-10-0-99","version":"10.0.99","packages":["Demo"],"trialOf":"Example"}')
    [IO.File]::WriteAllText("$parent\$metadata\Rule.xml",'original')
    [IO.File]::WriteAllText("$child\$metadata\Rule.xml",'changed')
    @{ 'Demo\Demo\AxClass\Rule.xml'=(Get-FileHash "$parent\$metadata\Rule.xml").Hash } | ConvertTo-Json | Set-Content "$child\trial.json"
    Assert-InUse $child { & "$scripts\remove-version.ps1" -Version 10.0.99 -AllClients }
    Assert-InUse $parent { & "$scripts\remove-version.ps1" -Version 10.0.99 -Client Example }
    Assert-InUse $parent { & "$scripts\try-version.ps1" -Version 10.0.99 -Client Example -Apply }
    Assert-InUse $child { & "$scripts\try-version.ps1" -Version 10.0.99 -Client Example -Remove }
    # A missing baseline path must never be treated as an instruction to delete outside Metadata.
    [IO.File]::WriteAllText("$parent\sentinel.txt", 'untouched')
    @{ '..\..\sentinel.txt'='bad' } | ConvertTo-Json | Set-Content "$child\trial.json"
    try { & "$scripts\try-version.ps1" -Version 10.0.99 -Client Example -Apply; throw 'Invalid baseline accepted.' }
    catch { if ($_.Exception.Message -notmatch 'baseline') { throw } }
    if (![IO.File]::Exists("$parent\sentinel.txt")) { throw 'Deleted outside source.' }
    $trial = "$parent-10-0-100"
    New-Item -ItemType Directory -Path "$root\versions\10.0.100", "$parent\.creating-trial-10.0.100" | Out-Null
    try { & "$scripts\try-version.ps1" -Version 10.0.100 -Client Example; throw 'Incomplete staging accepted.' }
    catch { if ($_.Exception.Message -notmatch 'Interrupted copy') { throw } }
    if ([IO.Directory]::Exists($trial)) { throw 'Incomplete trial published.' }
    [IO.Directory]::Delete("$parent\.creating-trial-10.0.100")
    & "$scripts\try-version.ps1" -Version 10.0.100 -Client Example
    $new = [IO.File]::ReadAllText("$trial\client.json") | ConvertFrom-Json
    $base = [IO.File]::ReadAllText("$trial\trial.json") | ConvertFrom-Json
    if ($new.trialOf -ne 'Example' -or $new.tfvc -or $new.version -ne '10.0.100' -or
        $base.'Demo\Demo\AxClass\Rule.xml' -ne (Get-FileHash "$parent\$metadata\Rule.xml").Hash) { throw 'Incomplete trial.' }
    [IO.File]::WriteAllText("$trial\$metadata\Rule.xml",'independent')
    if ([IO.File]::ReadAllText("$parent\$metadata\Rule.xml") -ne 'original') { throw 'Shared source.' }
    New-Item -ItemType File -Force -Path "$trial\build\projects\Demo\good-build.txt", "$parent\run\database-ready" | Out-Null
    try { & "$scripts\try-version.ps1" -Version 10.0.100 -Client Example -Apply; throw 'Unverified upgrade accepted.' }
    catch { if ($_.Exception.Message -notmatch 'legacy database') { throw } }
    if ([IO.File]::ReadAllText("$parent\$metadata\Rule.xml") -ne 'original') { throw 'Legacy preflight changed source.' }
    # Verify the sequencing of an explicitly approved upgrade without accessing a database or IIS.
    [IO.File]::WriteAllText("$parent\database.json",'{}')
    @'
function Remove-ClientDatabase([string]$Client,[string]$ForVersion,[switch]$VerifyOnly,[string]$TargetVersion) {
    if ($Client -ne 'Example' -or $ForVersion -ne '10.0.99' -or $TargetVersion -ne '10.0.100') { throw 'Wrong version for upgrade.' }
    if ($VerifyOnly) {
        if ([IO.File]::ReadAllText("$clientDir\src\Metadata\Demo\Demo\AxClass\Rule.xml") -ne 'original') { throw 'Source changed before verification.' }
        if (![IO.File]::Exists("$root\verified")) { throw 'Test ownership refusal.' }
        [IO.File]::AppendAllText("$root\operations",'verify ')
    } else {
        if (![IO.File]::Exists("$clientDir\run\database-ready")) { throw 'Reset removed evidence before verification.' }
        [IO.File]::AppendAllText("$root\operations",'remove ')
    }
}
'@ | Set-Content "$scripts\local-database.ps1"
    'param($Client, [switch]$Stop); [IO.File]::AppendAllText("$env:D365_ROOT\operations","reset ")' | Set-Content "$scripts\start-dynamics.ps1"
    try { & "$scripts\try-version.ps1" -Version 10.0.100 -Client Example -Apply; throw 'Unverified upgrade accepted.' }
    catch { if ($_.Exception.Message -notmatch 'Test ownership refusal') { throw } }
    [IO.File]::WriteAllText("$root\verified",'')
    & "$scripts\try-version.ps1" -Version 10.0.100 -Client Example -Apply
    if ([IO.File]::ReadAllText("$root\operations") -ne 'verify remove reset ' -or
        [IO.File]::ReadAllText("$parent\$metadata\Rule.xml") -ne 'independent' -or
        ([IO.File]::ReadAllText("$parent\client.json") | ConvertFrom-Json).version -ne '10.0.100') { throw 'Upgrade sequence failed.' }
    try { & "$scripts\try-version.ps1" -Version 10.0.100 -Client Example -Apply; throw 'Repeated upgrade accepted.' }
    catch { if ($_.Exception.Message -notmatch 'already') { throw } }
    if ([IO.File]::ReadAllText("$root\operations") -ne 'verify remove reset ') { throw 'Repeated database reset.' }
    Write-Host 'An open index stops trial application and all version cleanup before changing source, site or database.'
} finally {
    $env:D365_ROOT = $previous
    if ((Resolve-Path -LiteralPath $root).Path -eq $root) { Remove-Item -LiteralPath $root -Recurse -Force }
}
