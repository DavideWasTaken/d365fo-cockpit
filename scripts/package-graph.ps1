# The compiler builds a model module (package), potentially containing several models.
# Hash the reachable set rather than recursing over hashes. Cycles then have finite, stable inputs.
function Get-PackagePlan([string]$Source, $Config, $Inputs, [string]$VersionDir) {
    $packageName = '^[A-Za-z0-9_-]+([. ][A-Za-z0-9_-]+)*$'
    $edges = @{}
    $models = @{}
    $binary = @{}
    $unknown = @{}
    $queue = [Collections.Generic.Queue[string]]::new()
    foreach ($pkg in $Config.packages) {
        if ($pkg -isnot [string] -or $pkg -notmatch $packageName -or $pkg -eq 'bin' -or $edges.ContainsKey($pkg)) { throw "Invalid package name: $pkg" }
        $descriptors = @(Get-ChildItem -LiteralPath "$Source\$pkg\Descriptor" -Filter '*.xml' -File | Sort-Object Name)
        if (!$descriptors) { throw "No model descriptor in $pkg." }
        $edges[$pkg] = @()
        $models[$pkg] = @()
        foreach ($file in $descriptors) {
            $model = ([xml][IO.File]::ReadAllText($file.FullName)).DocumentElement
            if ($model.LocalName -ne 'AxModelInfo' -or $model.Name -notmatch $packageName) { throw "Invalid model descriptor in $pkg." }
            $models[$pkg] += $model.Name
            $refs = $model.SelectSingleNode("*[local-name()='ModuleReferences']")
            if (!$refs) { $unknown[$pkg] = $true; continue }
            foreach ($ref in $refs.SelectNodes('*')) {
                $name = $ref.InnerText.Trim()
                if ($name -notmatch $packageName -or $name -eq 'bin') { $unknown[$pkg] = $true; continue }
                if ($name -notin $edges[$pkg]) { $edges[$pkg] += $name; $queue.Enqueue($name) }
            }
        }
    }

    $standard = @{}
    while ($queue.Count) {
        $name = $queue.Dequeue()
        if ($edges.ContainsKey($name) -or $standard[$name] -or $unknown[$name]) { continue }
        if ([IO.Directory]::Exists("$VersionDir\PackagesLocalDirectory\$name") -or [IO.Directory]::Exists("$VersionDir\runtime\$name")) {
            $standard[$name] = $true
            continue
        }
        $bin = "$Source\$name\bin"
        if ($Inputs[$name] -and ![IO.Directory]::Exists("$Source\$name\Descriptor") -and [IO.File]::Exists("$bin\Dynamics.AX.$name.dll")) {
            $binary[$name] = $Inputs[$name]
            $edges[$name] = @()
            if (!(Get-ChildItem -LiteralPath $bin -File -Filter '*_ModelInfo.md')) { $unknown[$name] = $true; continue }
            foreach ($ref in Get-BinaryReferences $bin) {
                if ($ref -isnot [string] -or $ref -notmatch $packageName -or $ref -eq 'bin') { $unknown[$name] = $true; continue }
                if ($ref -notin $edges[$name]) { $edges[$name] += $ref; $queue.Enqueue($ref) }
            }
        } else {
            # Build-only installations may have the compiler reference DLLs without source or runtime.
            $found = 'Platform','Application1','Application2','ApplicationSuite' | Where-Object {
                [IO.File]::Exists("$VersionDir\Microsoft.Dynamics.AX.$_.DevALM.BuildXpp\ref\net40\Dynamics.AX.$name.dll")
            }
            if ($found) { $standard[$name] = $true } else { $unknown[$name] = $true }
        }
    }

    $order = [Collections.Generic.List[string]]::new()
    $cycles = [Collections.Generic.List[string]]::new()
    $seen = @{}
    function Visit-Dependency([string]$Name, [string[]]$Stack) {
        if ($Stack -contains $Name) { $cycles.Add(($Stack + $Name) -join ' > '); return }
        if ($seen[$Name] -or !$edges.ContainsKey($Name)) { return }
        $seen[$Name] = $true
        foreach ($dep in $edges[$Name]) { Visit-Dependency $dep ($Stack + $Name) }
        if ($Name -in $Config.packages) { $order.Add($Name) }
    }
    foreach ($name in $Config.packages) { Visit-Dependency $name @() }

    $fingerprints = @{}
    $closure = @{}
    # Without a complete graph, an unreported dependency could be anywhere in Metadata.
    if ($unknown.Count) {
        foreach ($pkg in $Inputs.Keys) {
            if ($pkg -notin $Config.packages -and [IO.Directory]::Exists("$Source\$pkg\bin")) { $binary[$pkg] = $Inputs[$pkg] }
        }
    }
    foreach ($pkg in $order) {
        $members = @{}
        $queue.Enqueue($pkg)
        while ($queue.Count) {
            $name = $queue.Dequeue()
            if ($members[$name] -or !$edges.ContainsKey($name)) { continue }
            $members[$name] = $true
            foreach ($dep in $edges[$name]) { $queue.Enqueue($dep) }
        }
        $closure[$pkg] = @($members.Keys | Sort-Object)
        $names = if ($unknown.Count) { $Inputs.Keys } else { $members.Keys }
        $rows = @($Config.version, $pkg) + @($names | Sort-Object | ForEach-Object { "$_=$($Inputs[$_])" })
        $fingerprints[$pkg] = [Cockpit.SourceDigest]::Text(($rows -join "`n"))
    }
    $binaryRows = @($Config.version) + @($Config.packages | Sort-Object) + @($binary.Keys | Sort-Object | ForEach-Object { "$_=$($binary[$_])" })
    @{ order=$order.ToArray(); cycles=$cycles.ToArray(); models=$models; closure=$closure; unknown=@($unknown.Keys)
       fingerprints=$fingerprints; binary=[Cockpit.SourceDigest]::Text(($binaryRows -join "`n")) }
}
