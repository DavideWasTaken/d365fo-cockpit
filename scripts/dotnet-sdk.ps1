# Return the first dotnet executable with an SDK that can build the bridge.
function Find-DotnetSdk([switch]$Required) {
    $paths = @(Get-Command dotnet.exe -CommandType Application -All -ErrorAction SilentlyContinue | ForEach-Object Path)
    if ($env:DOTNET_ROOT) { $paths += "$env:DOTNET_ROOT\dotnet.exe" }
    foreach ($path in $paths | Select-Object -Unique) {
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { continue }
        try { $sdks = & $path --list-sdks 2>$null } catch { continue }
        if ($LASTEXITCODE -ne 0) { continue }
        foreach ($sdk in $sdks) {
            if ($sdk -match '^(\d+)\.\d+\.\d+' -and [int]$Matches[1] -ge 8) { return $path }
        }
    }
    if ($Required) { throw 'Install .NET SDK 8 or later, or set DOTNET_ROOT to its folder.' }
}
