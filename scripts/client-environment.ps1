# Shared by try-version.ps1 and remove-version.ps1. Not meant to be run on its own.
# What a client gets from its Dynamics version: links to Microsoft's files, build output, index. Its source is never touched.

# Deletes a folder that is only links or generated files. Junctions go first, one by one: a recursive delete could reach the shared files behind them.
function Remove-Generated([string]$Path) {
    if (-not [IO.Directory]::Exists($Path)) { return }
    $isLink = { param($d) ([IO.File]::GetAttributes($d) -band [IO.FileAttributes]::ReparsePoint) -ne 0 }
    if (& $isLink $Path) { throw "$Path is a link. Nothing was deleted." }
    foreach ($folder in @([IO.Directory]::GetDirectories($Path))) {
        if (& $isLink $folder) { [IO.Directory]::Delete($folder); continue }
        foreach ($d in [IO.Directory]::GetDirectories($folder)) { if (& $isLink $d) { [IO.Directory]::Delete($d) } }
    }
    $left = Get-ChildItem $Path -Recurse -Directory -Force -Attributes ReparsePoint | Select-Object -First 1
    if ($left) { throw "$($left.FullName) is a link. Nothing more was deleted." }
    Remove-Item -LiteralPath $Path -Recurse -Force
}

function Remove-Environment([string]$Name) {
    & "$PSScriptRoot\start-dynamics.ps1" -Client $Name -Stop
    foreach ($folder in 'run', 'PackagesLocalDirectory', 'mcp', 'out', 'build') { Remove-Generated "$root\clients\$Name\$folder" }
}

# Leaves the client as before its first build, so nothing can be checked in until it is built and tested again.
function Reset-Environment([string]$Name) {
    Remove-Environment $Name
    New-Item -ItemType Directory "$root\clients\$Name\build", "$root\clients\$Name\out" | Out-Null
    foreach ($f in 'needs-build', 'needs-test') { [IO.File]::WriteAllText("$root\clients\$Name\build\$f", '') }
}
