# SQL Server Deadlock Parser

A robust PowerShell module for parsing and analyzing SQL Server Extended Events deadlock reports. This parser extracts detailed information from `xml_deadlock_report` events captured by the `system_health` session and provides human-readable output with optional row-level data resolution.

## Features

- **Parse Deadlock XML**: Extract structured data from SQL Server Extended Events deadlock reports
- **Resource Identification**: Identify locked resources (key locks, RID locks, page locks)
- **Process Analysis**: Extract process information including SPIDs, queries, and lock ownership
- **Row Data Resolution**: Optional feature to resolve actual row data for locked resources (requires `SqlServer` module)
- **Human-Readable Output**: Generate formatted tables and reports for easy analysis
- **Export Capabilities**: Export deadlock analysis to CSV files

## Requirements

- PowerShell 5.1 or higher
- SQL Server instance with Extended Events enabled
- **Required Module**: `dbatools` (for SQL Server connectivity)
- **Optional Module**: `SqlServer` (for row data resolution with `-IncludeRowData` flag)

## Installation

### Install Required Modules

```powershell
# Install dbatools (required)
Install-Module -Name dbatools -Scope CurrentUser -Force

# Install SqlServer module (optional, for row data resolution)
Install-Module -Name SqlServer -Scope CurrentUser -Force
```

### Import the Parser Module

```powershell
Import-Module ./DeadlockParser.psm1
```

## Quick Start

### 1. Extract Deadlock XML from system_health

```powershell
# Connect to SQL Server
$cred = New-Object PSCredential('sa', (ConvertTo-SecureString 'YourPassword' -AsPlainText -Force))

# Query system_health for deadlock events
$query = @"
SELECT 
    event_data.value('(@timestamp)[1]', 'datetime2') AS timestamp,
    CAST(event_data.value('(data[@name="xml_report"]/value)[1]', 'varchar(max)') AS XML) AS deadlock_xml
FROM (
    SELECT CAST(target_data AS XML) AS target_data
    FROM sys.dm_xe_session_targets st
    JOIN sys.dm_xe_sessions s ON s.address = st.event_session_address
    WHERE s.name = 'system_health' AND st.target_name = 'ring_buffer'
) AS data
CROSS APPLY target_data.nodes('RingBufferTarget/event[@name="xml_deadlock_report"]') AS XEventData(event_data)
ORDER BY timestamp DESC
"@

$deadlocks = Invoke-Sqlcmd -ServerInstance 'localhost' -Query $query -Database 'master' -Credential $cred

# Save the most recent deadlock XML
$deadlocks[0].deadlock_xml | Out-File -FilePath ./deadlock.xml
```

### 2. Parse the Deadlock Report

```powershell
# Load the deadlock XML
[xml]$deadlockXml = Get-Content ./deadlock.xml

# Convert to report object (you'll need to create a converter function)
# See Examples/ParseDeadlock.ps1 for a complete example

# Parse with basic information (no row resolution)
$results = Resolve-DeadlockRowValues -DeadlockReports $report -ServerInstance 'localhost'

# Parse with row data resolution (requires SqlServer module)
$results = Resolve-DeadlockRowValues -DeadlockReports $report -ServerInstance 'localhost' -IncludeRowData

# Display results
$results | Format-Table -AutoSize
```

## Exported Functions

### Resolve-DeadlockRowValues

Resolves deadlock resources to human-readable information with optional row data lookup.

**Parameters:**
- `DeadlockReports` (required): Array of deadlock report objects
- `ServerInstance` (required): SQL Server instance name
- `IncludeRowData` (optional): Switch to enable row data resolution
- `QueryTimeout` (optional): Query timeout in seconds (default: 30)

**Returns:** Array of resolved resource objects with deadlock details

**Example:**
```powershell
$results = Resolve-DeadlockRowValues -DeadlockReports $reports -ServerInstance 'localhost,1433' -IncludeRowData
```

### Get-DeadlockHumanReadableRows

High-level function that processes deadlock reports and displays formatted output.

**Parameters:**
- `DeadlockReports` (required): Array of deadlock report objects
- `ServerInstance` (required): SQL Server instance name
- `ResolveRowData` (optional): Switch to enable row data resolution
- `OutputPath` (optional): Path to export CSV file

**Returns:** Array of resolved resource objects

**Example:**
```powershell
Get-DeadlockHumanReadableRows -DeadlockReports $reports -ServerInstance 'localhost' -ResolveRowData -OutputPath ./output
```

## Report Object Structure

The parser expects deadlock report objects with the following structure:

```powershell
$report = [PSCustomObject]@{
    Timestamp = [datetime]  # Deadlock occurrence time
    ServerInstance = [string]  # SQL Server instance
    Resources = @(
        [PSCustomObject]@{
            ResourceType = [string]  # "key", "rid", or "page"
            ObjectName = [string]  # "database.schema.table"
            IndexName = [string]  # Index name (for key locks)
            LockMode = [string]  # Lock mode (X, S, U, etc.)
            DatabaseId = [string]  # Database name
            AssociatedObjectId = [int]  # Object ID (can be NULL)
            KeyHash = [string]  # Key hash (for key locks)
            RID = [string]  # RID (for RID locks)
            PageId = [int]  # Page ID (for page locks)
            FileId = [int]  # File ID (for page/RID locks)
            SlotId = [int]  # Slot ID (for RID locks)
            OwnerList = [string]  # Process IDs owning the lock
            WaiterList = [string]  # Process IDs waiting for the lock
        }
    )
    Processes = @(
        [PSCustomObject]@{
            ProcessId = [string]  # Process identifier
            Spid = [int]  # SQL Server SPID
            InputBuffer = [string]  # SQL query text
            Status = [string]  # Process status
        }
    )
}
```

## Examples

See the `Examples/` directory for:
- `CreateDeadlock_SessionA.ps1` - Script to create a test deadlock (Session A)
- `CreateDeadlock_SessionB.ps1` - Script to create a test deadlock (Session B)
- `latest_deadlock.xml` - Sample deadlock XML from system_health

## Fixes and Improvements

This version includes the following fixes from the original Events.ps1:

1. **DataTable Handling**: Added `Select-Object -First 1` to properly extract single rows from `Invoke-Sqlcmd` results, preventing NULL/empty value issues
2. **SQL Syntax Error Prevention**: Added guards to check for empty `$keyColumn` before generating `ORDER BY` clauses
3. **Bracketed Column Names**: Column names in SQL queries are now properly bracketed to handle special characters
4. **Robust Error Handling**: Improved error handling for NULL `AssociatedObjectId` values

## Known Limitations

- **Row Data Resolution**: The `-IncludeRowData` feature requires the `SqlServer` module and appropriate permissions on the SQL Server instance
- **Key Lock Resolution**: Exact row data for key locks requires undocumented SQL Server functions (`%%lockres%%`) which are not always available
- **RID Lock Resolution**: Resolving specific rows for RID locks requires DBCC PAGE or similar low-level access
- **Page Lock Resolution**: Page-level locks can only be resolved to the table/index level, not specific rows

## Troubleshooting

### "Incorrect syntax was encountered while parsing ''"

This error occurred in the original version when `$keyColumn` was NULL or empty. This has been fixed in the current version by:
- Adding `Select-Object -First 1` to extract single rows from query results
- Adding guards to check for empty values before generating SQL queries
- Omitting `ORDER BY` clause when no key column is available

### "Could not retrieve index information"

This indicates that the `AssociatedObjectId` in the deadlock XML doesn't match any object in the database. This can happen if:
- The object was dropped after the deadlock occurred
- The `AssociatedObjectId` is NULL (which is acceptable)
- The database context is incorrect

### Row Resolution Returns "N/A"

This is expected behavior when:
- The `-IncludeRowData` flag is not specified
- The `SqlServer` module is not installed
- The query to retrieve row data fails (insufficient permissions, object not found, etc.)

## Contributing

Contributions are welcome! This parser is designed to be extended with additional features such as:
- Support for additional lock types
- Enhanced row data resolution techniques
- Integration with monitoring systems
- Automated deadlock analysis and recommendations

## License

This project is provided as-is for use in SQL Server deadlock analysis and troubleshooting.

## Author

Created and tested with SQL Server 2025 Developer Edition.

## Version History

- **v1.0.0** (2025-11-18): Initial release with corrected row resolution logic
  - Fixed DataTable handling issues
  - Added SQL syntax error prevention
  - Improved NULL value handling
  - Added comprehensive documentation
