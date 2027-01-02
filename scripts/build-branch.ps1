# A pipeline can change its mappings. Read the revision recorded by the build.
function Get-BuildBranch($Build, [switch]$Strict) {
    $id = [int]$Build.definition.id
    $revision = [int]$Build.definition.revision
    if ($id -le 0 -or $revision -le 0) { throw 'Missing definition or revision' }
    $definition = Invoke-Api "build/definitions/${id}?revision=$revision&api-version=7.1"
    $mapping = $definition.repository.properties.tfvcMapping | ConvertFrom-Json
    $paths = @($mapping.mappings | Where-Object {
        $_.mappingType -eq 'map' -and $_.serverPath -match '^\$/[^/\r\n]+/[^\r\n]+$' -and
        ($_.localPath -match '^[\\/](Metadata[\\/]?)?$' -or $_.serverPath.TrimEnd('/') -match '/Metadata$')
    } | ForEach-Object { $_.serverPath.TrimEnd('/') -replace '/Metadata$','' } | Sort-Object -Unique)
    if ($paths.Count -ne 1 -or $paths[0].Split('/')[1] -ne $branch.Split('/')[1]) { return }
    if ($Strict) {
        foreach ($map in $mapping.mappings) {
            # A cloak or an overlapping mapping could leave an affected file out of this build.
            if ($map.mappingType -ne 'map' -or $map.serverPath -match '/Metadata/.+') { return }
        }
    }
    # A pipeline publishing NuGet packages can map the shared Build folder as its root.
    if ($paths[0] -eq $branch -or $paths[0] -notmatch '/Build$') { return $paths[0] }
}
