# Windows closes these file handles on process exit. The empty lock files are safe to reuse.
function Lock-CockpitResource([string]$Resource) {
    if ($Resource -notmatch '\A[\w.-]+\z') { throw 'Invalid lock name.' }
    $folder = [IO.Directory]::CreateDirectory("$root\locks")
    if ($folder.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Invalid lock directory.' }
    try { [IO.File]::Open("$($folder.FullName)\$Resource.lock", 'OpenOrCreate', 'ReadWrite', 'None') }
    catch [IO.IOException] { throw "Resource $Resource is busy. Retry when the other operation finishes." }
}

function Assert-LocalPaths([string[]]$Paths) {
    foreach ($path in $Paths) {
        $item = Get-Item -LiteralPath $path -ErrorAction SilentlyContinue -Force
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Unexpected link at $path." }
    }
}

# An idle X++ server can keep SQLite open after its job lease has ended. Check all
# databases before stopping a site, touching SQL, replacing source or removing files.
function Assert-CockpitIndexClosed([string]$Directory) {
    $data = "$Directory\mcp\data"
    Assert-LocalPaths $Directory, "$Directory\mcp", $data
    if (![IO.Directory]::Exists($data)) { return }
    foreach ($file in [IO.DirectoryInfo]::new($data).EnumerateFiles()) {
        if ($file.Name -notmatch '\.(db|sqlite3?)(-wal|-shm|-journal)?$') { continue }
        if ($file.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Unexpected index link.' }
        try { [IO.File]::Open($file.FullName, 'Open', 'Read', 'None').Dispose() }
        catch { throw "The index of $([IO.Path]::GetFileName($Directory)) is in use or inaccessible. Close other sessions before continuing." }
    }
}

function Write-CockpitJson([string]$File, $Value) {
    $temporary = "$File.$([guid]::NewGuid().ToString('N'))"
    [IO.File]::WriteAllText($temporary, (ConvertTo-Json -InputObject $Value -Depth 10 -Compress))
    if ([IO.File]::Exists($File)) { [IO.File]::Replace($temporary, $File, [NullString]::Value) }
    else { [IO.File]::Move($temporary, $File) }
}

function Get-CockpitSource([string]$Folder) {
    Assert-LocalPaths $Folder, "$Folder\src", "$Folder\src\Metadata"
    if (-not ('Cockpit.SourceDigest' -as [type])) { Add-Type -Path "$PSScriptRoot\SourceDigest.cs" }
    $files = @{}
    foreach ($pair in [Cockpit.SourceDigest]::Files("$Folder\src\Metadata").GetEnumerator()) {
        $files[$pair.Key.Replace('/','\')] = $pair.Value
    }
    $files
}

function Get-CockpitDifferences($Before, $After) {
    @($Before.Keys) + @($After.Keys) | Sort-Object -Unique | Where-Object { $Before[$_] -ne $After[$_] }
}

# Keep interrupted work outside the client list. The caller adds copy-specific
# configuration, then publishes the completed directory by a single local move.
function Copy-CockpitSource([string]$Parent, [string]$Stage) {
    if (Test-Path -LiteralPath $Stage) { throw "Interrupted copy at $Stage. Inspect it before retrying." }
    $source = Get-CockpitSource $Parent
    if (!$source.Count) { throw 'Parent source is empty.' }
    foreach ($folder in 'src\Metadata','build','out') { [IO.Directory]::CreateDirectory("$Stage\$folder") | Out-Null }
    foreach ($path in $source.Keys) {
        $target = "$Stage\src\Metadata\$path"
        [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target)) | Out-Null
        [IO.File]::Copy("$Parent\src\Metadata\$path", $target)
    }
    if ((Get-CockpitDifferences $source (Get-CockpitSource $Stage)) -or (Get-CockpitDifferences $source (Get-CockpitSource $Parent))) {
        throw "Source changed while copying. Verify $Stage before retrying."
    }
    $source
}

# The IIS Express port is derived from this one, so two simultaneous first builds must not reuse it.
function Set-CockpitPort([string]$Directory) {
    $lock = Lock-CockpitResource 'ports'
    try {
        $file = "$Directory\client.json"
        $config = [IO.File]::ReadAllText($file) | ConvertFrom-Json
        if (!$config.mcpPort) {
            $used = foreach ($other in Get-ChildItem "$root\clients\*\client.json" -File) {
                ([IO.File]::ReadAllText($other.FullName) | ConvertFrom-Json).mcpPort
            }
            $port = 3001
            while ($used -contains $port) { $port++ }
            $config | Add-Member mcpPort $port -Force
            Write-CockpitJson $file $config
        }
        $config
    } finally { $lock.Dispose() }
}
