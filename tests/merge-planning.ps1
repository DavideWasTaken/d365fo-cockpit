# Windows PowerShell 5.1. Reject every TF operation except candidate listing.
$ErrorActionPreference = 'Stop'
$root = Join-Path ([IO.Path]::GetTempPath()) "cockpit-plan-$([guid]::NewGuid())"
$from = '$/ERP/DEV'
$to = '$/ERP/UAT'
try {
    [void][IO.Directory]::CreateDirectory("$root\src")
    foreach ($script in 'plan-merge','merge-symbols') { Copy-Item -LiteralPath "$PSScriptRoot\..\scripts\$script.ps1" -Destination $root }
    @'
$clientDir = $PSScriptRoot
$cfg = @{tfvc=@{branch='$/ERP/UAT';mergeFrom='$/ERP/DEV'}}
function Connect-Tfvc {}
function Assert-Workspace {}
function Get-Changes {}
function Invoke-Tf([string[]]$Arguments,[int[]]$Allowed) {
    if (($Arguments -join ' ') -ne 'merge /candidate /recursive $/ERP/DEV/Metadata $/ERP/UAT/Metadata') { throw 'Unexpected TF operation.' }
    $script:tfExit = 0
    $script:tfOutput = '5 old', '10 old', '11* partial', '12 edit', '15 chosen'
}
function Invoke-Api($Path,$Method='Get',$Body,[switch]$Organization) {
    if ($Method -ne 'Get' -or $Body) { throw 'Unexpected server write.' }
    if ($Path -match '^tfvc/changesets/(\d+)/changes\?' -and $Organization) {
        $id = [int]$Matches[1]
        return @{value=@(foreach ($key in $data[$id].Keys) {
            @{item=@{path="$/ERP/DEV/Metadata/$key"; version=$id};changeType=$(if ($key -eq $edited) {'edit'} else {'add'})}
        })}
    }
    if ($Path -match '^tfvc/changesets\?searchCriteria.itemPath=') { return @{value=@(@{changesetId=20})} }
    if ($Path -match '^tfvc/items\?scopePath=' -and $Path -match 'recursionLevel=full' -and $Path -match 'versionDescriptor.version=20&') {
        return @{value=@(foreach ($key in $target.Keys) { @{path="$/ERP/UAT/Metadata/$key";version=19} })}
    }
    if ($Path -match '^tfvc/items\?path=([^&]+).*versionDescriptor.version=(\d+)&' -and $Path.Contains('includeContent=true')) {
        $item = [Uri]::UnescapeDataString($Matches[1])
        $version = [int]$Matches[2]
        $key = $item.Substring(19)
        if ($item.StartsWith('$/ERP/UAT/Metadata/')) { return @{version=19;path=$item;content=$target[$key]} }
        $log.Add("$version $key")
        return @{version=$(if ($mismatch -and $version -eq 15) {25} else {$version}); path=$item; content=$data[$version][$key]}
    }
    throw "Unexpected API call $Path."
}
'@ | Set-Content -LiteralPath "$root\azure-devops.ps1"
    $log = [Collections.Generic.List[string]]::new()
    $mismatch = $false
    $edited = 'Demo/Demo/AxClass/Provider.xml'
    $consumer = 'Demo/Demo/AxClass/Consumer.xml'
    $target = @{$edited='<AxClass><Name>Provider</Name><SourceCode><Methods><Method><Name>alreadyHere</Name></Method></Methods></SourceCode></AxClass>'}
    $data = @{
        5 = @{'Demo/Demo/AxClass/Caller.xml'='<AxClass><Name>Caller</Name></AxClass>'}
        9 = @{$edited=$target[$edited]}
        10 = @{$edited='<AxClass><Name>Provider</Name><SourceCode><Methods><Method><Name>alreadyHere</Name></Method><Method><Name>fresh</Name></Method></Methods></SourceCode></AxClass>'
               'Demo/Demo/AxClass/SideEffect.xml'='<AxClass><Name>SideEffect</Name></AxClass>'}
        11 = @{'Demo/Demo/AxTableExtension/Orders.Demo.xml'='<AxTableExtension><Name>Orders.Demo</Name><Fields><AxTableField><Name>Risk</Name></AxTableField></Fields></AxTableExtension>'}
        12 = @{'Demo/Demo/AxEnum/Risk.xml'='<AxEnum><Name>Risk</Name><EnumValues><AxEnumValue><Name>High</Name></AxEnumValue></EnumValues></AxEnum>'
               'Demo/Demo/AxLabelFile/LabelResources/en-US/Demo.en-US.label.txt'='Warning=Careful'
               'Demo/Demo/AxEdt/Code.xml'='<AxEdt><Name>Code</Name></AxEdt>'
               'Demo/Demo/AxForm/Order.xml'='<AxForm><Name>Order</Name><Controls><AxFormControl><Name>ShowRisk</Name></AxFormControl></Controls></AxForm>'
               'Demo/Demo/AxSecurityPrivilege/Review.xml'='<AxSecurityPrivilege><Name>Review</Name></AxSecurityPrivilege>'
               'NewModule/Descriptor/Model.xml'='<AxModelInfo><Name>Model</Name><ModelModule>NewModule</ModelModule></AxModelInfo>'}
        15 = @{$consumer='<AxClass><Name>Consumer</Name><SourceCode><Declaration><![CDATA[Provider::fresh(); Provider::alreadyHere(); Risk::High; fieldStr(Orders,Risk); extendedTypeStr(Code); formControlStr(Order, ShowRisk); "@Demo:Warning"; classStr(Mystery); // Fake::wrong()
]]></Declaration></SourceCode></AxClass>'
               'Demo/Descriptor/Addon.xml'='<AxModelInfo><Name>Addon</Name><ModuleReferences><string>NewModule</string></ModuleReferences></AxModelInfo>'
               'Demo/Demo/AxSecurityDuty/Readers.xml'='<AxSecurityDuty><Name>Readers</Name><Privileges><AxSecurityPrivilegeReference><Name>Review</Name></AxSecurityPrivilegeReference></Privileges></AxSecurityDuty>'}
    }
    $plan = & "$root\plan-merge.ps1" -Client Example -Changesets 15 -Mode Quick 6>&1 | Out-String
    foreach ($expected in 'CONFIRMED.*Method:Provider.fresh.*C10','SideEffect.xml','POTENTIAL.*Field:Orders.Risk.*C11','EnumValue:Risk.High','Label:Demo:Warning','EDT:Code','Control:Order.ShowRisk','Privilege:Review','Package:NewModule','UNKNOWN.*Class:Mystery','Quick','C20') {
        if ($plan -notmatch $expected) { throw "Missing $expected in $plan" }
    }
    if ($plan -match 'Fake|alreadyHere' -or !$log.Contains("9 $edited")) { throw "Incorrect revision comparison $plan" }
    $both = & "$root\plan-merge.ps1" -Client Example -Changesets 15,10 -Excluded 11,12 -Mode Full 6>&1 | Out-String
    if ($both -match 'CONFIRMED.*Provider.fresh' -or $both -notmatch 'Full') { throw "Ignored selected changeset $both" }
    $mismatch = $true
    $bad = & "$root\plan-merge.ps1" -Client Example -Changesets 15 -Mode Standard 6>&1 | Out-String
    if ($bad -notmatch 'UNKNOWN.*C15' -or $bad -match 'CONFIRMED') { throw "Accepted an unexpected revision $bad" }
    if (Get-ChildItem -LiteralPath "$root\src" -Force) { throw 'The target was modified.' }
    Write-Host 'Read-only TFVC revision, dependency, partial merge and combined selection checks passed.'
} finally {
    if ((Resolve-Path -LiteralPath $root).Path -eq $root) { Remove-Item -LiteralPath $root -Recurse -Force }
}
