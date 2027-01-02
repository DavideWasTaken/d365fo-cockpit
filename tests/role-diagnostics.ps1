# Windows PowerShell. All security metadata is fictitious, no accounts or permissions are touched.
$ErrorActionPreference = 'Stop'
$previous = $env:D365_ROOT
$fixture = Join-Path ([IO.Path]::GetTempPath()) "cockpit-roles-$([guid]::NewGuid())"
$scriptPath = "$PSScriptRoot\..\scripts\role-diagnostics.ps1"
$copy = "$fixture\clients\DemoA-task-1234"
$local = "$copy\src\Metadata\Demo\Demo"
$standard = "$fixture\versions\10.0.99\PackagesLocalDirectory\Base\Base"
function Add-Aot([string]$Base, [string]$Type, [string]$Name, [string]$Content) {
    $dir = [IO.Directory]::CreateDirectory("$Base\$Type").FullName
    [IO.File]::WriteAllText("$dir\$Name.xml", "<$Type xmlns='urn:fixture'><Name>$Name</Name>$Content</$Type>")
}
function Get-Report($Values) { (& $scriptPath @Values 6>&1) -join [Environment]::NewLine }
function Assert-Refused([hashtable]$Values, [string]$Expected) {
    try { Get-Report $Values | Out-Null } catch { if ($_.Exception.Message -match $Expected) { return }; throw }
    throw "Accepted an operation that should fail with $Expected."
}
try {
    $env:D365_ROOT = $fixture
    if (!(Test-Path -LiteralPath $scriptPath)) { throw 'No read-only role analysis.' }
    $entry = '<EntryPoints><AxSecurityEntryPointReference><Name>Display:OpenOrders</Name><Grant><Read>Allow</Read></Grant><ObjectName>OpenOrders</ObjectName><ObjectType>MenuItemDisplay</ObjectType></AxSecurityEntryPointReference></EntryPoints>'
    $ref = '<Privileges><AxSecurityPrivilegeReference><Name>OrderView</Name></AxSecurityPrivilegeReference></Privileges>'
    Add-Aot $standard AxMenuItemDisplay OpenOrders '<Object>Orders</Object><ConfigurationKey>SalesModule</ConfigurationKey>'
    Add-Aot $standard AxSecurityRole Clerk ''
    Add-Aot $standard AxSecurityRole Viewer $ref
    Add-Aot $standard AxSecurityRole Worker '<SubRoles><AxSecurityRoleReference><Name>Parent</Name></AxSecurityRoleReference></SubRoles>'
    Add-Aot $standard AxSecurityRole Parent '<SubRoles><AxSecurityRoleReference><Name>Worker</Name></AxSecurityRoleReference></SubRoles>'
    Add-Aot $standard AxSecurityPrivilege OrderView $entry
    Add-Aot $standard AxSecurityDuty OrderInquiry ''
    Add-Aot $local AxSecurityRoleExtension Clerk.Demo '<Duties><AxSecurityDutyReference><Name>OrderInquiry</Name></AxSecurityDutyReference></Duties>'
    Add-Aot $local AxSecurityDutyExtension OrderInquiry.Demo $ref
    Add-Aot $local AxSecurityRole WrongType '<Privileges><AxSecurityPrivilegeReference><Name>OtherAction</Name></AxSecurityPrivilegeReference></Privileges>'
    Add-Aot $local AxSecurityPrivilege OtherAction ($entry.Replace('MenuItemDisplay','MenuItemAction'))
    Add-Aot $local AxSecurityPrivilege DenyView ($entry.Replace('Allow','Deny'))
    Add-Aot $local AxSecurityRole Restricted ($ref.Replace('OrderView','DenyView'))
    Add-Aot $local AxForm Orders '<Design><Controls><AxFormControl><Name>ShowDetails</Name><MenuItemName>OpenOrders</MenuItemName><Visible>No</Visible><FeatureClass>DemoFeature</FeatureClass></AxFormControl></Controls></Design>'
    Add-Aot $local AxClass Orders_Demo_Extension '<SourceCode><Declaration>[ExtensionOf(formStr(Orders))]</Declaration><Methods><Method><Name>init</Name><Source><![CDATA[ShowDetails.visible(FeatureStateProvider::isFeatureEnabled(feature)); // PRIVATE]]></Source></Method></Methods></SourceCode>'
    Add-Aot "$fixture\clients\DemoB\src\Metadata\Demo\Demo" AxSecurityRole Worker $ref
    Add-Aot "$copy\src\Metadata\Unselected\Addon" AxSecurityRole Worker $ref
    [IO.File]::WriteAllText("$copy\client.json", '{"name":"DemoA-task-1234","taskOf":"DemoA","task":1234,"version":"10.0.99","packages":["Demo"]}')
    [IO.File]::WriteAllText("$copy\task-state.json", '{"client":"DemoA","task":1234,"status":"active"}')
    $before = @(Get-ChildItem -LiteralPath $fixture -Recurse -File | Get-FileHash | ForEach-Object Hash) -join ','
    $values = @{Client='DemoA-task-1234'; MenuItem='OpenOrders'; Role='Clerk'; OtherRole='Worker'; Control='ShowDetails'; Observed='Visible'; OtherObserved='Hidden'}
    $output = Get-Report $values
    foreach ($pattern in 'STATIC','MenuItemDisplay.*OpenOrders','Clerk.*OrderInquiry.*OrderView.*Read=Allow',
        'Worker.*UNKNOWN','SalesModule','ShowDetails.*Visible=No','DemoFeature','Orders_Demo_Extension.*init.*visible',
        'REPORTED.*Clerk.*Visible','REPORTED.*Worker.*Hidden','DIFFERENT','UNKNOWN.*runtime') {
        if ($output -notmatch $pattern) { throw "Missing $pattern in $output" }
    }
    if ($output -match 'PRIVATE|Worker.*Read=Allow') { throw 'Read another client or emitted source text.' }
    $simple = @{Client=$values.Client; MenuItem='OpenOrders'; Role='Viewer'; OtherRole='WrongType'}
    $report = Get-Report $simple
    if ($report -notmatch 'Viewer.*OrderView.*Read=Allow' -or $report -match 'WrongType.*Read=Allow' -or $report -notmatch 'WrongType.*UNKNOWN') { throw $report }
    $simple.Role = 'Restricted'
    $simple.OtherRole = 'Missing'
    $report = Get-Report $simple
    if ($report -notmatch 'Restricted.*Read=Deny' -or $report -notmatch 'Missing.*UNKNOWN' -or $report -match 'REPORTED') { throw $report }
    $simple.MenuItem = 'Missing'
    if ((Get-Report $simple) -notmatch 'UNKNOWN.*menu item') { throw 'Missing menu item reported as known.' }
    $after = @(Get-ChildItem -LiteralPath $fixture -Recurse -File | Get-FileHash | ForEach-Object Hash) -join ','
    if ($before -ne $after) { throw 'Read-only analysis changed files.' }
    [IO.File]::WriteAllText("$copy\task-state.json", '{"client":"DemoA","task":1234,"status":"suspended"}')
    Assert-Refused $values 'active task'
    $values.Observed = 'Unknown'
    Assert-Refused $values 'Visible'
    $values.Observed = 'Visible'
    [IO.File]::WriteAllText("$copy\task-state.json", '{"client":"DemoA","task":1234,"status":"active"}')
    New-Item -ItemType Junction -Path "$local\AxSecurityDuty" -Value "$fixture\clients\DemoB" -ErrorAction Stop | Out-Null
    Assert-Refused $values 'link'
    Write-Host 'Role, duty and privilege paths, control evidence, reported outcomes and isolation passed.'
} finally {
    $env:D365_ROOT = $previous
    if ((Test-Path -LiteralPath $fixture) -and (Resolve-Path -LiteralPath $fixture).Path -eq $fixture) {
        if ((Get-Item -LiteralPath "$local\AxSecurityDuty" -ErrorAction SilentlyContinue).LinkType) { [IO.Directory]::Delete("$local\AxSecurityDuty") }
        Remove-Item -LiteralPath $fixture -Recurse -Force
    }
}
