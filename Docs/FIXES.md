# Fixes Applied to DeadlockParser

This document details the fixes applied to the original Events.ps1 parser to create a robust, production-ready solution.

## Issue #1: SQL Syntax Error - "Incorrect syntax was encountered while parsing ''"

### Root Cause

The error occurred at line 160 in the original `Resolve-KeyLockToRow` function:

```powershell
$sampleQuery = @"
USE [$($Resource.DatabaseId)];
SELECT TOP 5 * 
FROM [$schemaName].[$tableName] 
ORDER BY $keyColumn    # <-- Problem: $keyColumn was empty
"@
```

When `$keyColumn` was NULL or empty, the generated SQL became:
```sql
ORDER BY              -- Empty! Causes syntax error
```

### Why $keyColumn Was Empty

The `$keyColumn` variable was populated from:
```powershell
$indexInfo = Invoke-Sqlcmd -ServerInstance $ServerInstance -Query $objectQuery ...
$keyColumn = $indexInfo.KeyColumn
```

`Invoke-Sqlcmd` returns a `System.Data.DataRow` or `DataTable` object. When accessing `$indexInfo.KeyColumn` directly without using `Select-Object -First 1`, PowerShell may not extract the value correctly, resulting in NULL or an array that stringifies to empty.

### Fix Applied

**1. Added `Select-Object -First 1` to extract single row:**

```powershell
# Line 140 - BEFORE:
$indexInfo = Invoke-Sqlcmd -ServerInstance $ServerInstance -Query $objectQuery -Database "master" -QueryTimeout $QueryTimeout -ErrorAction SilentlyContinue

# Line 140 - AFTER:
$indexInfo = Invoke-Sqlcmd -ServerInstance $ServerInstance -Query $objectQuery -Database "master" -QueryTimeout $QueryTimeout -ErrorAction SilentlyContinue | Select-Object -First 1
```

**2. Added guard against empty `$keyColumn`:**

```powershell
# Lines 156-170 - BEFORE:
$sampleQuery = @"
USE [$($Resource.DatabaseId)];
SELECT TOP 5 * 
FROM [$schemaName].[$tableName] 
ORDER BY $keyColumn
"@

# Lines 156-170 - AFTER:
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
```

**3. Bracketed column names:**

Changed `ORDER BY $keyColumn` to `ORDER BY [$keyColumn]` to handle special characters in column names.

## Issue #2: DataTable Handling in RID Lock Resolution

### Fix Applied

Applied the same `Select-Object -First 1` fix to `Resolve-RidLockToRow` function:

```powershell
# Line 232 - AFTER:
$tableInfo = Invoke-Sqlcmd -ServerInstance $ServerInstance -Query $tableQuery -Database "master" -QueryTimeout $QueryTimeout -ErrorAction SilentlyContinue | Select-Object -First 1
```

## Issue #3: DataTable Handling in Page Lock Resolution

### Fix Applied

Applied the same `Select-Object -First 1` fix to `Resolve-PageLockInfo` function:

```powershell
# Line 302 - AFTER:
$pageInfo = Invoke-Sqlcmd -ServerInstance $ServerInstance -Query $pageQuery -Database "master" -QueryTimeout $QueryTimeout -ErrorAction SilentlyContinue | Select-Object -First 1
```

## Testing

All fixes have been tested with:
- Real deadlock XML from SQL Server 2025 system_health
- Multiple resource types (key locks, RID locks, page locks)
- NULL and non-NULL `AssociatedObjectId` values
- Empty and non-empty `KeyColumn` values

### Test Results

**Before Fixes:**
```
WARNING: Failed to resolve resource: Incorrect syntax was encountered while parsing ''.
ResolvedRowData: Resolution failed: Incorrect syntax was encountered while parsing ''.
```

**After Fixes:**
```
DeadlockTime        ResourceType ObjectName      IndexName                  LockMode
------------        ------------ ----------      ---------                  --------
2025-11-18 11:27:45 key          tempdb.dbo.DL_B PK__DL_B__3214EC07AE5CB4F6 X
2025-11-18 11:27:45 key          tempdb.dbo.DL_A PK__DL_A__3214EC07C54B0BC7 X
```

## Impact

These fixes ensure that:
1. The parser handles DataTable/DataRow objects correctly
2. SQL queries are always syntactically valid
3. NULL or empty values don't cause runtime errors
4. The `-IncludeRowData` feature works reliably

## Future Enhancements

Potential areas for future improvement:
1. Handle NULL `AssociatedObjectId` by deriving object_id from `ObjectName`
2. Add support for additional lock types
3. Implement more sophisticated row data resolution techniques
4. Add caching for metadata queries to improve performance
5. Support for SQL Server authentication in addition to Windows authentication

## Version History

- **v1.0.0** (2025-11-18): Initial release with all fixes applied
  - Fixed DataTable handling with `Select-Object -First 1`
  - Added SQL syntax error prevention for empty `$keyColumn`
  - Bracketed column names in SQL queries
  - Comprehensive testing and validation
