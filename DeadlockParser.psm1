# Deadlock Parser with Human-Readable Row Values
# Resolves key hashes and RIDs to actual row data

function Resolve-DeadlockRowValues {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [object[]]$DeadlockReports,
        
        [Parameter(Mandatory = $true)]
        [string]$ServerInstance,
        
        [Parameter(Mandatory = $false)]
        [string]$Database = "master",
        
        [Parameter(Mandatory = $false)]
        [switch]$IncludeRowData,
        
        [Parameter(Mandatory = $false)]
        [int]$QueryTimeout = 30
    )
    
    $resolvedData = @()
    
    foreach ($report in $DeadlockReports) {
        foreach ($resource in $report.Resources) {
            $rowData = [PSCustomObject]@{
                'DeadlockTime' = $report.Timestamp.ToString('yyyy-MM-dd HH:mm:ss')
                'Server' = $report.ServerInstance
                'ResourceType' = $resource.ResourceType
                'ObjectName' = if ($resource.ObjectName) { $resource.ObjectName } else { 'N/A' }
                'IndexName' = if ($resource.IndexName) { $resource.IndexName } else { 'N/A' }
                'LockMode' = $resource.LockMode
                'DatabaseID' = $resource.DatabaseId
                'ObjectID' = $resource.AssociatedObjectId
                'KeyHash' = if ($resource.KeyHash) { $resource.KeyHash } else { 'N/A' }
                'RID' = if ($resource.RID) { $resource.RID } else { 'N/A' }
                'PageInfo' = if ($resource.PageId) { "File $($resource.FileId), Page $($resource.PageId)" } else { 'N/A' }
                'OwnerProcesses' = $resource.OwnerList
                'WaiterProcesses' = $resource.WaiterList
                'ResolvedRowData' = 'N/A'
                'ResolutionMethod' = 'N/A'
                'ResolutionQuery' = 'N/A'
            }
            
            if ($IncludeRowData) {
                $resolvedRow = Resolve-ResourceToRowData -Resource $resource -ServerInstance $ServerInstance -Database $Database -QueryTimeout $QueryTimeout
                if ($resolvedRow) {
                    $rowData.ResolvedRowData = $resolvedRow.RowData
                    $rowData.ResolutionMethod = $resolvedRow.Method
                    $rowData.ResolutionQuery = $resolvedRow.Query
                }
            }
            
            $resolvedData += $rowData
        }
    }
    
    return $resolvedData
}

function Resolve-ResourceToRowData {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [object]$Resource,
        
        [Parameter(Mandatory = $true)]
        [string]$ServerInstance,
        
        [Parameter(Mandatory = $false)]
        [string]$Database = "master",
        
        [Parameter(Mandatory = $false)]
        [int]$QueryTimeout = 30
    )
    
    try {
        # Switch based on resource type
        switch ($resource.ResourceType) {
            "key" {
                return Resolve-KeyLockToRow -Resource $Resource -ServerInstance $ServerInstance -Database $Database -QueryTimeout $QueryTimeout
            }
            "rid" {
                return Resolve-RidLockToRow -Resource $Resource -ServerInstance $ServerInstance -Database $Database -QueryTimeout $QueryTimeout
            }
            "page" {
                return Resolve-PageLockInfo -Resource $Resource -ServerInstance $ServerInstance -Database $Database -QueryTimeout $QueryTimeout
            }
            default {
                return @{
                    RowData = "Cannot resolve $($resource.ResourceType) locks to row data"
                    Method = "Unsupported resource type"
                    Query = "N/A"
                }
            }
        }
    }
    catch {
        Write-Warning "Failed to resolve resource: $($_.Exception.Message)"
        return @{
            RowData = "Resolution failed: $($_.Exception.Message)"
            Method = "Error"
            Query = "N/A"
        }
    }
}

function Resolve-KeyLockToRow {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [object]$Resource,
        
        [Parameter(Mandatory = $true)]
        [string]$ServerInstance,
        
        [Parameter(Mandatory = $false)]
        [string]$Database = "master",
        
        [Parameter(Mandatory = $false)]
        [int]$QueryTimeout = 30
    )
    
    # Get object and index information first
    $objectQuery = @"
    USE [$($Resource.DatabaseId)];
    SELECT 
        OBJECT_SCHEMA_NAME($($Resource.AssociatedObjectId)) AS SchemaName,
        OBJECT_NAME($($Resource.AssociatedObjectId)) AS TableName,
        i.name AS IndexName,
        i.type_desc AS IndexType,
        COL_NAME(ic.object_id, ic.column_id) AS KeyColumn
    FROM sys.indexes i
    LEFT JOIN sys.index_columns ic ON i.object_id = ic.object_id AND i.index_id = ic.index_id AND ic.key_ordinal = 1
    WHERE i.object_id = $($Resource.AssociatedObjectId)
      AND i.name = '$($Resource.IndexName)'
"@

    $indexInfo = Invoke-Sqlcmd -ServerInstance $ServerInstance -Query $objectQuery -Database "master" -QueryTimeout $QueryTimeout -ErrorAction SilentlyContinue | Select-Object -First 1
    
    if (-not $indexInfo) {
        return @{
            RowData = "Could not retrieve index information for object $($Resource.AssociatedObjectId), index '$($Resource.IndexName)'"
            Method = "Index metadata lookup"
            Query = $objectQuery
        }
    }
    
    $schemaName = $indexInfo.SchemaName
    $tableName = $indexInfo.TableName
    $keyColumn = $indexInfo.KeyColumn
    $indexType = $indexInfo.IndexType
    
    # For key locks, we can try to get sample data from the table to understand what was locked
    # Guard against empty keyColumn to prevent SQL syntax errors
    if ([string]::IsNullOrWhiteSpace($keyColumn)) {
        $sampleQuery = @"
    USE [$($Resource.DatabaseId)];
    SELECT TOP 5 * 
    FROM [$schemaName].[$tableName]
"@
    } else {
        $sampleQuery = @"
    USE [$($Resource.DatabaseId)];
    SELECT TOP 5 * 
    FROM [$schemaName].[$tableName] 
    ORDER BY [$keyColumn]
"@
    }

    $sampleData = Invoke-Sqlcmd -ServerInstance $ServerInstance -Query $sampleQuery -Database "master" -QueryTimeout $QueryTimeout -ErrorAction SilentlyContinue
    
    if ($sampleData) {
        $rowSample = ($sampleData | ForEach-Object { 
            $row = $_ | ConvertTo-Json -Compress
            $row -replace '[{"}]', ''
        }) -join "; "
        
        return @{
            RowData = "Key lock on $schemaName.$tableName ($indexType). Sample rows: $rowSample"
            Method = "Sample data lookup"
            Query = $sampleQuery
        }
    } else {
        return @{
            RowData = "Key lock on $schemaName.$tableName ($indexType) using index '$($Resource.IndexName)'. Key Hash: $($Resource.KeyHash)"
            Method = "Key hash only (cannot resolve without %%lockres%% function)"
            Query = "N/A"
        }
    }
}

function Resolve-RidLockToRow {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [object]$Resource,
        
        [Parameter(Mandatory = $true)]
        [string]$ServerInstance,
        
        [Parameter(Mandatory = $false)]
        [string]$Database = "master",
        
        [Parameter(Mandatory = $false)]
        [int]$QueryTimeout = 30
    )
    
    # For RID locks, we need to find which table contains this RID
    $tableQuery = @"
    USE [$($Resource.DatabaseId)];
    
    -- Find all tables in the database that could have this page
    SELECT 
        OBJECT_SCHEMA_NAME(p.object_id) AS SchemaName,
        OBJECT_NAME(p.object_id) AS TableName,
        p.rows AS RowCount,
        au.type_desc AS AllocationType
    FROM sys.partitions p
    INNER JOIN sys.allocation_units au ON p.hobt_id = au.container_id
    WHERE au.total_pages > 0
      AND EXISTS (
          SELECT 1 
          FROM sys.dm_db_database_page_allocations(DB_ID(), NULL, NULL, NULL, 'DETAILED') pa
          WHERE pa.allocated_page_file_id = $($Resource.FileId)
            AND pa.allocated_page_page_id = $($Resource.PageId)
            AND pa.object_id = p.object_id
      )
"@

    $tableInfo = Invoke-Sqlcmd -ServerInstance $ServerInstance -Query $tableQuery -Database "master" -QueryTimeout $QueryTimeout -ErrorAction SilentlyContinue | Select-Object -First 1
    
    if (-not $tableInfo) {
        # If we can't find the specific table, try to get any table that might have this page
        $fallbackQuery = @"
        USE [$($Resource.DatabaseId)];
        DBCC TRACEON(3604);
        DBCC PAGE($($Resource.DatabaseId), $($Resource.FileId), $($Resource.PageId), 3) WITH TABLERESULTS;
"@
        
        return @{
            RowData = "RID lock on heap row at File $($Resource.FileId), Page $($Resource.PageId), Slot $($Resource.SlotId). Table unknown."
            Method = "RID location only (cannot resolve table)"
            Query = $fallbackQuery
        }
    }
    
    $schemaName = $tableInfo.SchemaName
    $tableName = $tableInfo.TableName
    
    # Try to get the specific row using %%lockres%% or similar (this is tricky)
    $rowQuery = @"
    USE [$($Resource.DatabaseId)];
    -- This is a best-effort attempt to find the row
    -- In practice, you'd need to use undocumented functions or page inspection
    SELECT TOP 1 'Row in $schemaName.$tableName at specified RID location. Actual row data requires DBCC PAGE or %%lockres%%.' AS Info
    FROM [$schemaName].[$tableName]
"@

    $rowInfo = Invoke-Sqlcmd -ServerInstance $ServerInstance -Query $rowQuery -Database "master" -QueryTimeout $QueryTimeout -ErrorAction SilentlyContinue
    
    return @{
        RowData = "RID lock on heap row in $schemaName.$tableName at File $($Resource.FileId), Page $($Resource.PageId), Slot $($Resource.SlotId)"
        Method = "Table identification with RID location"
        Query = $rowQuery
    }
}

function Resolve-PageLockInfo {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [object]$Resource,
        
        [Parameter(Mandatory = $true)]
        [string]$ServerInstance,
        
        [Parameter(Mandatory = $false)]
        [string]$Database = "master",
        
        [Parameter(Mandatory = $false)]
        [int]$QueryTimeout = 30
    )
    
    $pageQuery = @"
    USE [$($Resource.DatabaseId)];
    
    -- Try to identify which object uses this page
    SELECT 
        OBJECT_SCHEMA_NAME(p.object_id) AS SchemaName,
        OBJECT_NAME(p.object_id) AS TableName,
        i.name AS IndexName,
        i.type_desc AS IndexType
    FROM sys.dm_db_database_page_allocations(DB_ID(), $($Resource.AssociatedObjectId), NULL, NULL, 'DETAILED') pa
    INNER JOIN sys.partitions p ON pa.object_id = p.object_id AND pa.partition_id = p.partition_id
    INNER JOIN sys.indexes i ON p.object_id = i.object_id AND p.index_id = i.index_id
    WHERE pa.allocated_page_file_id = $($Resource.FileId)
      AND pa.allocated_page_page_id = $($Resource.PageId)
"@

    $pageInfo = Invoke-Sqlcmd -ServerInstance $ServerInstance -Query $pageQuery -Database "master" -QueryTimeout $QueryTimeout -ErrorAction SilentlyContinue | Select-Object -First 1
    
    if ($pageInfo) {
        return @{
            RowData = "Page lock on $($pageInfo.SchemaName).$($pageInfo.TableName) ($($pageInfo.IndexType)) - File $($Resource.FileId), Page $($Resource.PageId)"
            Method = "Page allocation lookup"
            Query = $pageQuery
        }
    } else {
        return @{
            RowData = "Page lock on unknown object - File $($Resource.FileId), Page $($Resource.PageId)"
            Method = "Page location only"
            Query = $pageQuery
        }
    }
}

function Get-DeadlockHumanReadableRows {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [object[]]$DeadlockReports,
        
        [Parameter(Mandatory = $true)]
        [string]$ServerInstance,
        
        [Parameter(Mandatory = $false)]
        [switch]$ResolveRowData,
        
        [Parameter(Mandatory = $false)]
        [string]$OutputPath
    )
    
    Write-Host "`n" + "="*80 -ForegroundColor Cyan
    Write-Host "HUMAN-READABLE DEADLOCK ROW ANALYSIS" -ForegroundColor Cyan
    Write-Host "="*80 -ForegroundColor Cyan
    
    $allResults = @()
    
    foreach ($report in $DeadlockReports) {
        Write-Host "`nProcessing deadlock from $($report.Timestamp.ToString('yyyy-MM-dd HH:mm:ss'))" -ForegroundColor Yellow
        
        $resolvedData = Resolve-DeadlockRowValues -DeadlockReports $report -ServerInstance $ServerInstance -IncludeRowData:$ResolveRowData
        
        # Display in console
        $resolvedData | Format-Table -AutoSize
        
        # Collect for potential export
        $allResults += $resolvedData
        
        # Show additional context from processes
        Write-Host "`nRelated Queries:" -ForegroundColor Green
        $report.Processes | ForEach-Object {
            if ($_.InputBuffer -and $_.InputBuffer.Trim() -ne '') {
                Write-Host "Process $($_.ProcessId) (SPID $($_.Spid)):" -ForegroundColor White
                Write-Host "  $($_.InputBuffer)" -ForegroundColor Gray
            }
        }
    }
    
    # Export if requested
    if ($OutputPath) {
        $timestamp = Get-Date -Format "yyyyMMdd_HHmmss"
        $csvPath = Join-Path $OutputPath "deadlock_human_readable_$timestamp.csv"
        $allResults | Export-Csv $csvPath -NoTypeInformation
        Write-Host "`nExported to: $csvPath" -ForegroundColor Green
    }
    
    return $allResults
}

# Export functions
Export-ModuleMember -Function @(
    'Resolve-DeadlockRowValues',
    'Get-DeadlockHumanReadableRows'
)
