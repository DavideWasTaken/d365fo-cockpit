# Lists the open work items of a client's project, to pick the one a change belongs to. Read-only.
#   .\tasks.ps1 -Client Contoso                    assigned to you
#   .\tasks.ps1 -Client Contoso -Search "credit"   anyone's, with this text in the title
param([Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9_-]+$')][string]$Client, [string]$Search)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\azure-devops.ps1"
Connect-Tfvc
$filter = if ($Search) { "[System.Title] CONTAINS '$($Search.Replace("'", "''"))'" } else { '[System.AssignedTo] = @Me' }
$query = "SELECT [System.Id] FROM WorkItems WHERE [System.TeamProject] = @project AND $filter AND [System.State] NOT IN ('Closed', 'Done', 'Removed') ORDER BY [System.ChangedDate] DESC"
$ids = @((Invoke-Api 'wit/wiql?$top=30&api-version=7.1' Post @{ query = $query }).workItems.id | Where-Object { $_ })
if (-not $ids) { Write-Host "$Client : no open work items found"; return }
$items = (Invoke-Api "wit/workitems?ids=$($ids -join ',')&fields=System.Id,System.Title,System.State,System.WorkItemType&api-version=7.1").value
foreach ($id in $ids) {
    $f = ($items | Where-Object id -eq $id).fields
    Write-Host ("  {0,-8}{1,-14}{2,-12}{3}" -f $id, $f.'System.WorkItemType', $f.'System.State', $f.'System.Title')
}
