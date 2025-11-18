#!/usr/bin/env pwsh
<#
.SYNOPSIS
    Example script demonstrating how to parse a deadlock XML file
    
.DESCRIPTION
    This script shows how to:
    1. Load a deadlock XML file from system_health
    2. Convert the XML to a report object structure
    3. Parse the deadlock using the DeadlockParser module
    4. Display human-readable results
    
.PARAMETER DeadlockXmlPath
    Path to the deadlock XML file
    
.PARAMETER ServerInstance
    SQL Server instance name (for row data resolution)
    
.PARAMETER IncludeRowData
    Switch to enable row data resolution (requires SqlServer module)
    
.EXAMPLE
    .\ParseDeadlock.ps1 -DeadlockXmlPath ./latest_deadlock.xml -ServerInstance 'localhost,1433'
    
.EXAMPLE
    .\ParseDeadlock.ps1 -DeadlockXmlPath ./latest_deadlock.xml -ServerInstance 'localhost,1433' -IncludeRowData
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$DeadlockXmlPath,
    
    [Parameter(Mandatory = $true)]
    [string]$ServerInstance,
    
    [Parameter(Mandatory = $false)]
    [switch]$IncludeRowData
)

# Import the parser module
$modulePath = Join-Path $PSScriptRoot ".." "DeadlockParser.psm1"
Import-Module $modulePath -Force

Write-Host "Loading deadlock XML from: $DeadlockXmlPath" -ForegroundColor Cyan

# Load the deadlock XML
[xml]$xml = Get-Content $DeadlockXmlPath

# Extract timestamp
$timestamp = [datetime]::Parse($xml.event.timestamp)

Write-Host "Deadlock occurred at: $($timestamp.ToString('yyyy-MM-dd HH:mm:ss'))" -ForegroundColor Yellow
Write-Host ""

# Parse the deadlock structure
$deadlock = $xml.event.data.value.deadlock

# Extract resources
$resources = @()

# Process key locks
foreach ($keylock in $deadlock.'resource-list'.keylock) {
    $resource = [PSCustomObject]@{
        ResourceType = "key"
        ObjectName = $keylock.objectname
        IndexName = $keylock.indexname
        LockMode = $keylock.mode
        DatabaseId = $keylock.objectname.Split('.')[0]  # Extract database name
        AssociatedObjectId = [int]$keylock.associatedObjectId
        KeyHash = $keylock.id
        RID = $null
        PageId = $null
        FileId = $null
        SlotId = $null
        OwnerList = ($keylock.'owner-list'.owner.id -join ', ')
        WaiterList = ($keylock.'waiter-list'.waiter.id -join ', ')
    }
    $resources += $resource
}

# Process RID locks
foreach ($ridlock in $deadlock.'resource-list'.ridlock) {
    $resource = [PSCustomObject]@{
        ResourceType = "rid"
        ObjectName = $ridlock.objectname
        IndexName = $null
        LockMode = $ridlock.mode
        DatabaseId = $ridlock.objectname.Split('.')[0]
        AssociatedObjectId = [int]$ridlock.associatedObjectId
        KeyHash = $null
        RID = $ridlock.id
        PageId = [int]$ridlock.pageid
        FileId = [int]$ridlock.fileid
        SlotId = [int]$ridlock.slotid
        OwnerList = ($ridlock.'owner-list'.owner.id -join ', ')
        WaiterList = ($ridlock.'waiter-list'.waiter.id -join ', ')
    }
    $resources += $resource
}

# Process page locks
foreach ($pagelock in $deadlock.'resource-list'.pagelock) {
    $resource = [PSCustomObject]@{
        ResourceType = "page"
        ObjectName = $pagelock.objectname
        IndexName = $pagelock.indexname
        LockMode = $pagelock.mode
        DatabaseId = $pagelock.objectname.Split('.')[0]
        AssociatedObjectId = [int]$pagelock.associatedObjectId
        KeyHash = $null
        RID = $null
        PageId = [int]$pagelock.pageid
        FileId = [int]$pagelock.fileid
        SlotId = $null
        OwnerList = ($pagelock.'owner-list'.owner.id -join ', ')
        WaiterList = ($pagelock.'waiter-list'.waiter.id -join ', ')
    }
    $resources += $resource
}

# Extract processes
$processes = @()
foreach ($process in $deadlock.'process-list'.process) {
    $proc = [PSCustomObject]@{
        ProcessId = $process.id
        Spid = [int]$process.spid
        InputBuffer = $process.inputbuf
        Status = $process.status
    }
    $processes += $proc
}

# Create report object
$report = [PSCustomObject]@{
    Timestamp = $timestamp
    ServerInstance = $ServerInstance
    Resources = $resources
    Processes = $processes
}

Write-Host "Parsed deadlock information:" -ForegroundColor Green
Write-Host "  Resources: $($resources.Count)" -ForegroundColor White
Write-Host "  Processes: $($processes.Count)" -ForegroundColor White
Write-Host ""

# Parse with the deadlock parser
Write-Host "Analyzing deadlock with DeadlockParser..." -ForegroundColor Cyan
Write-Host ""

if ($IncludeRowData) {
    Write-Host "Row data resolution enabled (requires SqlServer module)" -ForegroundColor Yellow
    $results = Resolve-DeadlockRowValues -DeadlockReports @($report) -ServerInstance $ServerInstance -IncludeRowData
} else {
    $results = Resolve-DeadlockRowValues -DeadlockReports @($report) -ServerInstance $ServerInstance
}

# Display results
Write-Host ""
Write-Host "="*80 -ForegroundColor Cyan
Write-Host "DEADLOCK ANALYSIS RESULTS" -ForegroundColor Cyan
Write-Host "="*80 -ForegroundColor Cyan
Write-Host ""

$results | Format-Table -AutoSize

Write-Host ""
Write-Host "Process Queries:" -ForegroundColor Green
foreach ($proc in $processes) {
    Write-Host "  SPID $($proc.Spid) ($($proc.ProcessId)):" -ForegroundColor White
    Write-Host "    $($proc.InputBuffer)" -ForegroundColor Gray
}

Write-Host ""
Write-Host "Analysis complete!" -ForegroundColor Green
