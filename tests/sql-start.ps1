# Windows PowerShell 5.1. No service access, admin prompts or SQL connections.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\scripts\local-database.ps1"

function Get-Service([string]$Name) {
    if ($Name -ne 'MSSQLSERVER') { throw "Unexpected service $Name" }
    $script:fake
}
function Start-Service { throw 'Unexpected direct Start-Service call.' }
function Start-Process([string]$FilePath, $Verb, [switch]$Wait, $WindowStyle, $ArgumentList) {
    $script:fake.Calls.Add('elevate')
    if ($FilePath -ne 'powershell' -or $Verb -ne 'RunAs' -or !$Wait -or $WindowStyle -ne 'Hidden' -or
        $ArgumentList -ne '-NoProfile -Command Start-Service MSSQLSERVER') { throw 'Unexpected elevation command.' }
}

function Assert-Start([string]$Status, [int]$ErrorCode, [string]$Expected) {
    $script:fake = [pscustomobject]@{
        Status = $Status
        ErrorCode = $ErrorCode
        Calls = New-Object 'Collections.Generic.List[string]'
    }
    $script:fake | Add-Member ScriptMethod Start {
        $this.Calls.Add('start')
        if ($this.ErrorCode) {
            $cause = [ComponentModel.Win32Exception]::new($this.ErrorCode)
            throw [InvalidOperationException]::new('Cannot start the service.', $cause)
        }
    }
    $script:fake | Add-Member ScriptMethod WaitForStatus {
        param($Target, [TimeSpan]$Timeout)
        if ($Target -ne 'Running' -or $Timeout.TotalSeconds -ne 60) { throw 'Unexpected service wait.' }
        $this.Calls.Add('wait')
    }
    try { Start-SqlServer 6>$null }
    catch {
        $cause = $_.Exception.GetBaseException()
        if ($cause -isnot [ComponentModel.Win32Exception] -or $cause.NativeErrorCode -ne $ErrorCode) { throw }
        $script:fake.Calls.Add('failed')
    }
    $actual = $script:fake.Calls -join ','
    if ($actual -ne $Expected) { throw "$Status (Win32 $ErrorCode) expected '$Expected', got '$actual'." }
}

Assert-Start Running 0 ''
Assert-Start Stopped 0 'start,wait'
Assert-Start StartPending 0 'wait'
Assert-Start Stopped 5 'start,elevate,wait'
Assert-Start Stopped 1058 'start,failed'
Write-Host 'SQL startup checks passed.'
