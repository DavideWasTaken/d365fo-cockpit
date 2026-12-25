# Used by the Claude Code hooks that prepare-mcp.ps1 writes in each client's folder.
#   with -Changed    notes that source may have changed
#   without          stops Claude from finishing, once, while a change has not been built
param([Parameter(Mandatory)][string]$Client, [switch]$Changed)
$root = if ($env:D365_ROOT) { $env:D365_ROOT } else { 'C:\D365' }
$flag = "$root\clients\$Client\build\needs-build"
if ($Changed) { [IO.File]::WriteAllText($flag, ''); exit 0 }
$hookInput = [Console]::In.ReadToEnd() | ConvertFrom-Json
if ((Test-Path $flag) -and -not $hookInput.stop_hook_active) {
    [Console]::Error.WriteLine("The source changed and has no green build yet. Run build.ps1 -Client $Client -Changed and follow the xpp-change skill. If you are stopping on purpose, tell the user that the change is not built.")
    exit 2
}
exit 0
