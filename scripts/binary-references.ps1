# Read the same model references as SyncEngine, using this version's Microsoft reader.
# The client supplies data files only. Never load a client's assembly.
function Get-BinaryReferences([string]$Bin) {
    foreach ($file in Get-ChildItem -LiteralPath $Bin -Filter '*_ModelInfo.md' -File -Attributes !ReparsePoint) {
        [void][Reflection.Assembly]::LoadFrom("$compiler\Microsoft.Dynamics.AX.Metadata.Storage.dll")
        $archive = [Microsoft.Dynamics.AX.Metadata.Storage.Runtime.NonCachedReadOnlyMetadataArchive]::new($file.FullName)
        foreach ($key in $archive.Keys) {
            $reader = [IO.BinaryReader]::new($archive.GetData($key))
            try { $model = [Microsoft.Dynamics.AX.Metadata.Storage.RuntimeDeserializer]::DeserializeObject($reader) }
            finally { $reader.Dispose() }
            if ($model -isnot [Microsoft.Dynamics.AX.Metadata.MetaModel.ModelInfo]) { throw "Invalid model metadata in $($file.Name)." }
            # InternalsVisibleTo also contains package names. Only ModuleReferences are dependencies.
            $model.ModuleReferences
        }
    }
}
