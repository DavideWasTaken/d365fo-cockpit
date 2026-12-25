# Used by the Claude Code hooks that prepare-mcp.ps1 writes in each client's folder.
#   with -Changed    notes that source may have changed
#   without          stops Claude from finishing, once, while a change has not been built and tested
param([Parameter(Mandatory)][string]$Client, [switch]$Changed)
$root = if ($env:D365_ROOT) { $env:D365_ROOT } else { 'C:\D365' }
$dir = "$root\clients\$Client"
$build = "$dir\build\needs-build"
$test = "$dir\build\needs-test"
if ($Changed) { [IO.File]::WriteAllText($build, ''); [IO.File]::WriteAllText($test, ''); exit 0 }
$hookInput = [Console]::In.ReadToEnd() | ConvertFrom-Json
if ($hookInput.stop_hook_active) { exit 0 }
$todo = if (Test-Path $build) { "has no green build yet. Run build.ps1 -Client $Client -Changed, then the tests" }
    elseif ((Test-Path $test) -and (Test-Path "$dir\run\database-ready")) { "is built but its tests have not passed. Run sync-database.ps1 -Client $Client -Changed and run-tests.ps1 -Client $Client" }
if ($todo) {
    [Console]::Error.WriteLine("The source changed and $todo, following the xpp-change skill. If you are stopping on purpose, tell the user what is missing.")
    exit 2
}
exit 0
