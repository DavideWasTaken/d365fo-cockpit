# Extract explicit references from TFVC text. Do not execute X++, import assemblies or resolve external XML.
function Get-MergeSymbols([string]$Path, [string]$Content) {
    $defines = @{}
    $uses = @{}
    $symbols = @{ defines=$defines; uses=$uses; dynamic=$false }
    if ($Path -match '/([^/\.]+)\.[^/]+\.label\.txt$') {
        $prefix = $Matches[1]
        foreach ($match in [regex]::Matches($Content, '(?m)^([a-zA-Z_]\w*)=')) { $defines["Label:$prefix`:$($match.Groups[1].Value)"] = $true }
        return $symbols
    }
    if ($Content -match '<!DOCTYPE') { throw 'Unexpected DTD.' }
    $document = [Xml.XmlDocument]::new()
    $document.XmlResolver = $null
    $document.LoadXml($Content)
    $node = $document.DocumentElement
    $full = $node.SelectSingleNode("*[local-name()='Name']").InnerText
    if (!$full -or $full -notmatch '^[\w. -]+$') { throw 'Unrecognized metadata name.' }
    $name = $full.Split('.')[0]
    $kind = $node.LocalName -replace '^Ax(Security)?',''
    $owner = $kind -replace 'Extension$',''
    if ($kind -eq 'ModelInfo') {
        $package = $Path.Split('/')[0]
        $defines["Package:$package"] = $true
        $defines["Model:$full"] = $true
        foreach ($n in $node.SelectNodes("*[local-name()='ModuleReferences']/*")) { $uses["Package:$($n.InnerText.Trim())"] = 'module reference' }
        foreach ($n in $node.SelectNodes("*[local-name()='ModelReferences']/*")) { $uses["Model:$($n.InnerText.Trim())"] = 'model reference' }
    } elseif ($kind -like '*Extension') {
        $uses["$owner`:$name"] = 'extension target'
    } else {
        $defines["$kind`:$name"] = $true
    }
    foreach ($n in $node.SelectNodes(".//*[local-name()='Name']")) {
        $item = $n.InnerText
        if ($item -notmatch '^\w+$') { continue }
        $parent = $n.ParentNode.LocalName
        switch -Regex ($parent) {
            '^Method$' { $defines["Method:$name.$item"] = $true }
            '^AxTableField' { $defines["Field:$name.$item"] = $true }
            '^AxEnumValue$' { $defines["EnumValue:$name.$item"] = $true }
            '^(?:AxForm\w*Control|FormControl)$' { $defines["Control:$name.$item"] = $true }
            '^AxSecurity(Privilege|Duty|Role)Reference$' { $uses["$($Matches[1]):$item"] = $parent }
        }
    }
    $tags = @{ExtendedDataType='EDT';EnumType='Enum';Table='Table';RelatedTable='Table';MenuItemName='MenuItem';Form='Form'}
    foreach ($n in $node.SelectNodes('.//*[not(*)]')) {
        $key = $n.LocalName
        if ($tags[$key] -and $n.InnerText -match '^\w+$') { $uses["$($tags[$key]):$($n.InnerText)"] = $key }
        if ($key -eq 'DataField') {
            $ds = $n.ParentNode.SelectSingleNode("*[local-name()='DataSource']").InnerText
            if ($ds -match '^\w+$' -and $n.InnerText -match '^\w+$') { $uses["Field:$ds.$($n.InnerText)"] = 'possible form data source alias' }
        }
    }
    $code = ($node.SelectNodes(".//*[local-name()='Source' or local-name()='Declaration']") | ForEach-Object InnerText) -join "`n"
    $text = ($node.InnerText -replace '(?s)/\*.*?\*/|//[^\r\n]*','')
    foreach ($match in [regex]::Matches($text, '@(\w+:\w+)')) { $uses["Label:$($match.Groups[1].Value)"] = 'label reference' }
    $code = $code -replace '(?s)/\*.*?\*/|//[^\r\n]*|"(?:\\.|[^"\\])*"|''(?:\\.|[^''\\])*''',' '
    $macros = @{classStr='Class';tableStr='Table';fieldStr='Field';methodStr='Method';staticMethodStr='Method';tableMethodStr='Method'
        extendedTypeStr='EDT';enumStr='Enum';enumLiteralStr='EnumValue';formStr='Form';formControlStr='Control'
        menuItemDisplayStr='MenuItemDisplay';menuItemActionStr='MenuItemAction';menuItemOutputStr='MenuItemOutput'}
    foreach ($match in [regex]::Matches($code,'(?i)\b(\w+Str)\s*\(\s*(\w+)\s*(?:,\s*(\w+)\s*)?\)')) {
        $macro = $match.Groups[1].Value
        if (!$macros[$macro]) { continue }
        $member = if ($match.Groups[3].Success) { '.' + $match.Groups[3].Value } else { '' }
        $uses["$($macros[$macro]):$($match.Groups[2].Value)$member"] = $macro
    }
    foreach ($match in [regex]::Matches($code,'(?i)\b(\w+)\s*::\s*(\w+)\s*(\()?')) {
        $type = if ($match.Groups[3].Success) { 'Method' } else { 'EnumValue' }
        $uses["$type`:$($match.Groups[1].Value).$($match.Groups[2].Value)"] = 'static X++ reference'
    }
    foreach ($match in [regex]::Matches($code,'(?i)\b(?:new|extends|implements)\s+(\w+)')) {
        $uses["Class:$($match.Groups[1].Value)"] = 'X++ class reference'
    }
    $symbols.dynamic = $code -match '(?i)\b(?:className2Id|fieldName2Id|tableName2Id|runClassMethod|DictClass|DictTable)\b'
    $symbols
}
