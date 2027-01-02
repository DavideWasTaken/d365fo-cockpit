# Keep the standard site linked. Publish private files by replacing the local directory entry,
# because overwriting an existing hard link also changes the standard and every other site.
if (!('Cockpit.Link' -as [type])) {
    Add-Type -Namespace Cockpit -Name Link -MemberDefinition '[DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] public static extern bool CreateHardLink(string link, string existing, IntPtr sa);'
}

function Set-PrivateSiteFile([string]$Path, [scriptblock]$Write) {
    $temporary = "$Path.$([guid]::NewGuid().ToString('N'))"
    try {
        & $Write $temporary
        if ([IO.File]::Exists($Path)) { [IO.File]::Replace($temporary, $Path, [NullString]::Value) }
        else { [IO.File]::Move($temporary, $Path) }
    } finally { [IO.File]::Delete($temporary) }
}

function Add-ToSite([string]$From, [string]$To, [switch]$Copy) {
    $sourceDir = [IO.DirectoryInfo]::new($From)
    if ($sourceDir.Attributes -band [IO.FileAttributes]::ReparsePoint -or
        ([IO.Directory]::Exists($To) -and ([IO.File]::GetAttributes($To) -band [IO.FileAttributes]::ReparsePoint))) {
        throw 'Unexpected link in the site directory.'
    }
    [void][IO.Directory]::CreateDirectory($To)
    foreach ($entry in $sourceDir.EnumerateFileSystemInfos()) {
        if ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Unexpected link in the site source.' }
        $target = "$To\$($entry.Name)"
        if ($entry -is [IO.DirectoryInfo]) {
            Add-ToSite $entry.FullName $target -Copy:$Copy
            continue
        }
        # The package's old Visual C++ libraries crash the database driver. Windows has newer ones.
        if ($entry.Name -match '^(msvcp|vcruntime|concrt|vccorlib|vcamp|vcomp|mfc)\w*140') { continue }
        if ($Copy -or $entry.Extension -eq '.config') {
            Set-PrivateSiteFile $target { param($tmp) [IO.File]::Copy($entry.FullName, $tmp) }
        } elseif (![IO.File]::Exists($target) -and ![Cockpit.Link]::CreateHardLink("\\?\$target", "\\?\$($entry.FullName)", [IntPtr]::Zero)) {
            throw "Could not link $target"
        }
    }
}
