# Read-only inspection of local AOT metadata. Reported outcomes come from separate local test sessions.
#   .\role-diagnostics.ps1 -Client DemoA -MenuItem OpenOrders -Role Clerk -OtherRole Worker -Form Orders -Control ShowDetails
param(
    [Parameter(Mandatory)][ValidatePattern('\A[A-Za-z0-9_-]+\z')][string]$Client,
    [Parameter(Mandatory)][string]$MenuItem,
    [Parameter(Mandatory)][string]$Role,
    [string]$OtherRole, [string]$Form, [string]$Control,
    [ValidateSet('Visible','Hidden','Disabled')][string]$Observed,
    [ValidateSet('Visible','Hidden','Disabled')][string]$OtherObserved
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\working-copy.ps1"
$identifier = '\A[a-z_][a-z0-9_]*\z'
foreach ($name in $MenuItem, $Role, $OtherRole, $Form, $Control) {
    if ($name -and $name -notmatch $identifier) { throw 'Use an AOT identifier, without paths or labels.' }
}
if ($OtherObserved -and !$OtherRole) { throw 'Specify the second role for its reported observation.' }
if ($OtherRole -eq $Role) { throw 'Specify two different roles.' }
$root = if ($env:D365_ROOT) { $env:D365_ROOT } else { 'C:\D365' }
$dir = "$root\clients\$Client"
Assert-LocalPaths "$root\clients", $dir, "$dir\client.json", "$dir\src", "$dir\src\Metadata", "$dir\task-state.json"
$config = [IO.File]::ReadAllText("$dir\client.json") | ConvertFrom-Json
if ($config.name -ne $Client -or $config.version -notmatch '\A[0-9]+(\.[0-9]+)+\z') { throw 'Unexpected client configuration.' }
if ($Observed -or $OtherObserved) {
    if (!$config.taskOf -or $config.tfvc) { throw 'Report observations only for an active task workspace.' }
    $state = [IO.File]::ReadAllText("$dir\task-state.json") | ConvertFrom-Json
    if ($state.client -ne $config.taskOf -or $state.task -ne $config.task -or $state.status -ne 'active') {
        throw 'Report observations only for an active task workspace.'
    }
}

# Enumerate fixed AOT folders in the selected packages and the installed version only.
# Do not follow the combined package directory, which contains junctions.
$version = "$root\versions\$($config.version)"
$standard = "$version\PackagesLocalDirectory"
Assert-LocalPaths "$root\versions", $version, $standard
$kinds = 'AxSecurityRole','AxSecurityDuty','AxSecurityPrivilege','AxSecurityRoleExtension','AxSecurityDutyExtension',
    'AxMenuItemDisplay','AxMenuItemOutput','AxMenuItemAction','AxForm','AxFormExtension'
$index = @{}
$classes = [Collections.Generic.List[string]]::new()
function Add-PackageMetadata([IO.DirectoryInfo]$Package, [switch]$Local) {
    if ($Package.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Unexpected package link.' }
    foreach ($model in $Package.EnumerateDirectories()) {
        if ($model.Name -in 'bin','Descriptor','XppMetadata','$tf') { continue }
        if ($model.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Unexpected model link.' }
        foreach ($folder in $model.EnumerateDirectories()) {
            $type = $folder.Name
            if ($type -notin $kinds -and !($Local -and $Control -and $type -eq 'AxClass')) { continue }
            if ($folder.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Unexpected metadata link.' }
            foreach ($file in $folder.EnumerateFiles('*.xml')) {
                if ($file.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Unexpected metadata file link.' }
                if ($type -eq 'AxClass') { $classes.Add($file.FullName); continue }
                $aot = [IO.Path]::GetFileNameWithoutExtension($file.Name)
                if ($aot -notmatch '\A[a-z_]\w*(\.[a-z_]\w*)?\z') { continue }
                $key = "$type/$($aot.Split('.')[0])"
                if (!$index.ContainsKey($key)) { $index[$key] = [Collections.Generic.List[string]]::new() }
                $index[$key].Add($file.FullName)
            }
        }
    }
}

function Read-Aot([string]$File, [string]$Kind) {
    $settings = [Xml.XmlReaderSettings]::new()
    $settings.DtdProcessing = 'Prohibit'
    $settings.XmlResolver = $null
    $reader = [Xml.XmlReader]::Create($File, $settings)
    try {
        $xml = [Xml.XmlDocument]::new()
        $xml.XmlResolver = $null
        $xml.Load($reader)
        $obj = $xml.DocumentElement
        if ($obj.LocalName -ne $Kind -or $obj.Name -ne [IO.Path]::GetFileNameWithoutExtension($File)) { throw 'Unexpected metadata identity.' }
        $obj
    } finally { $reader.Dispose() }
}

# Only return metadata identifiers and enumerations. Do not copy expressions, comments or form data.
function Show-Properties($Object, [string]$Where) {
    $found = foreach ($key in 'Object','ObjectType','MenuItemName','MenuItemType','Visible','Enabled','NeededPermission','ConfigurationKey','CountryRegionCodes','FeatureClass','Feature') {
        $value = $Object.$key
        if ($value -and $value -match '\A[\w., -]{1,128}\z') { "$key=$value" }
        foreach ($change in $Object.SelectNodes("./*[local-name()='PropertyModifications']/*")) {
            if ($change.Name -eq $key -and $change.Value -match '\A[\w., -]{1,128}\z') { "$key=$($change.Value)" }
        }
    }
    Write-Host "STATIC $Where $($found -join ' ')"
}

function Show-ControlLogic($Object) {
    foreach ($method in $Object.SelectNodes(".//*[local-name()='Method']")) {
        $code = $method.SelectSingleNode("*[local-name()='Source']").InnerText
        if ($method.Name -notmatch $identifier -or $code -notmatch "\b$Control\b") { continue }
        $checks = foreach ($term in 'visible','enabled','allowEdit','FeatureStateProvider','isConfigurationKeyEnabled','hasMenuItemAccess') {
            if ($code -match "\b$term\b") { $term }
        }
        if ($checks) { Write-Host "STATIC possible X++ condition $($Object.Name).$($method.Name) $($checks -join ', ')" }
    }
}

function Show-RolePath([string]$Name) {
    if ($Name -eq 'SysAdmin') { Write-Host 'STATIC SysAdmin is a special administrator role. Check the actual control in the same context.' }
    $queue = [Collections.Generic.Queue[object]]::new()
    $queue.Enqueue(@{kind='Role'; name=$Name; path=$Name})
    $visited = @{}
    $matchesFound = 0
    $incomplete = 0
    while ($queue.Count) {
        $item = $queue.Dequeue()
        $type = "AxSecurity$($item.kind)"
        $key = "$type/$($item.name)"
        if ($visited[$key]) { continue }
        $visited[$key] = $true
        if ($index[$key].Count -ne 1) { $incomplete++; continue }
        foreach ($kind in $type, "$($type)Extension") {
            foreach ($file in $index["$kind/$($item.name)"]) {
                $obj = Read-Aot $file $kind
                $path = $item.path
                if ($kind -like '*Extension') { $path += " ($($obj.Name))" }
                foreach ($collection in 'SubRoles','Duties','SubDuties','Privileges') {
                    $next = switch ($collection) { 'SubRoles' {'Role'} 'Privileges' {'Privilege'} default {'Duty'} }
                    foreach ($ref in $obj.SelectNodes("./*[local-name()='$collection']/*")) {
                        if ($ref.LocalName -ne "AxSecurity$($next)Reference" -or $ref.Name -notmatch $identifier) { $incomplete++; continue }
                        $queue.Enqueue(@{kind=$next; name=$ref.Name; path="$path -> $($ref.Name)"})
                    }
                }
                if ($kind -ne 'AxSecurityPrivilege') { continue }
                foreach ($entry in $obj.SelectNodes("./*[local-name()='EntryPoints']/*[local-name()='AxSecurityEntryPointReference']")) {
                    if ($entry.ObjectName -ne $MenuItem -or $entry.ObjectType -ne $menuType) { continue }
                    $permissions = foreach ($op in 'Read','Update','Create','Correct','Delete','Invoke') {
                        $level = $entry.Grant.$op
                        if ($level -in 'Allow','Deny') { "$op=$level" }
                    }
                    if (!$permissions) { $incomplete++; continue }
                    Write-Host "STATIC $path -> $menuType $MenuItem $($permissions -join ', ')"
                    if ($entry.Forms.HasChildNodes -or $obj.FormControlOverrides.HasChildNodes) {
                        Write-Host "STATIC inspect additional form permissions on $($item.name)."
                    }
                    $matchesFound++
                }
            }
        }
    }
    if (!$matchesFound) { Write-Host "STATIC $Name UNKNOWN. No verified entry point path in the selected metadata." }
    if ($incomplete) { Write-Host "STATIC $Name UNKNOWN for $incomplete missing, duplicate or unrecognized references." }
}

if ([IO.Directory]::Exists($standard)) {
    foreach ($package in [IO.DirectoryInfo]::new($standard).EnumerateDirectories()) { Add-PackageMetadata $package }
} else { Write-Host 'UNKNOWN standard metadata is unavailable.' }
foreach ($package in $config.packages) {
    if ($package -isnot [string] -or $package -notmatch '\A[A-Za-z0-9_-]+([. ][A-Za-z0-9_-]+)*\z') { throw 'Invalid package name.' }
    Add-PackageMetadata ([IO.DirectoryInfo]::new("$dir\src\Metadata\$package")) -Local
}
$types = @('MenuItemDisplay','MenuItemAction','MenuItemOutput' | Where-Object { $index["Ax$_/$MenuItem"] })
if ($types.Count -eq 1 -and $index["Ax$($types[0])/$MenuItem"].Count -eq 1) {
    $menuType = $types[0]
    $menu = Read-Aot $index["Ax$menuType/$MenuItem"][0] "Ax$menuType"
    Show-Properties $menu "$menuType $MenuItem"
    if (!$Form -and $menuType -eq 'MenuItemDisplay' -and $menu.Object -match $identifier) { $Form = $menu.Object }
    Show-RolePath $Role
    if ($OtherRole) { Show-RolePath $OtherRole }
} else { Write-Host "UNKNOWN missing or ambiguous menu item $MenuItem." }
$foundControl = $false
if ($Form) {
    foreach ($kind in 'AxForm','AxFormExtension') {
        foreach ($file in $index["$kind/$Form"]) {
            $obj = Read-Aot $file $kind
            Show-Properties $obj "$kind $($obj.Name)"
            if (!$Control) { continue }
            foreach ($node in $obj.SelectNodes(".//*[local-name()='Name']/..")) {
                if ($node.Name -ne $Control -or $node.LocalName -notlike '*Control*') { continue }
                $foundControl = $true
                Show-Properties $node "$($obj.Name).$Control"
                if ($node.MenuItemName -and $node.MenuItemName -ne $MenuItem) { Write-Host 'UNKNOWN control points to another menu item.' }
            }
            Show-ControlLogic $obj
        }
    }
    if ($Control) {
        foreach ($file in $classes) {
            $text = [IO.File]::ReadAllText($file)
            if ($text -match "\b$Form\b" -and $text -match "\b$Control\b") { Show-ControlLogic (Read-Aot $file 'AxClass') }
        }
    }
}
if ($Control -and !$foundControl) { Write-Host "UNKNOWN control $Control. Check the form name and its extensions." }
if ($Observed) { Write-Host "REPORTED $Role $Observed" }
if ($OtherObserved) { Write-Host "REPORTED $OtherRole $OtherObserved" }
if ($Observed -and $OtherObserved) {
    if ($Observed -eq $OtherObserved) { Write-Host 'SAME reported UI outcome.' }
    else { Write-Host 'DIFFERENT reported UI outcomes. Compare the effective permissions and control logic on the same record.' }
}
Write-Host 'UNKNOWN effective runtime authorization. Verify all assigned roles, organization, personalization, configuration keys, features and X++ conditions in the local site.'
