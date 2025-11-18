#!/usr/bin/env pwsh
<#
.SYNOPSIS
    Pester tests for DeadlockParser module
    
.DESCRIPTION
    Unit tests for the SQL Server deadlock parser module
#>

BeforeAll {
    # Import the module
    $modulePath = Join-Path $PSScriptRoot ".." "DeadlockParser.psm1"
    Import-Module $modulePath -Force
}

Describe "DeadlockParser Module" {
    Context "Module Import" {
        It "Should export Resolve-DeadlockRowValues function" {
            Get-Command Resolve-DeadlockRowValues -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
        }
        
        It "Should export Get-DeadlockHumanReadableRows function" {
            Get-Command Get-DeadlockHumanReadableRows -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
        }
    }
    
    Context "Resolve-DeadlockRowValues" {
        BeforeEach {
            # Create a mock report object
            $script:mockReport = [PSCustomObject]@{
                Timestamp = Get-Date
                ServerInstance = "localhost"
                Resources = @(
                    [PSCustomObject]@{
                        ResourceType = "key"
                        ObjectName = "testdb.dbo.TestTable"
                        IndexName = "PK_TestTable"
                        LockMode = "X"
                        DatabaseId = "testdb"
                        AssociatedObjectId = 123456
                        KeyHash = "lock123"
                        RID = $null
                        PageId = $null
                        FileId = $null
                        SlotId = $null
                        OwnerList = "process1"
                        WaiterList = "process2"
                    }
                )
                Processes = @()
            }
        }
        
        It "Should accept DeadlockReports parameter" {
            { Resolve-DeadlockRowValues -DeadlockReports @($script:mockReport) -ServerInstance "localhost" } | Should -Not -Throw
        }
        
        It "Should require ServerInstance parameter" {
            { Resolve-DeadlockRowValues -DeadlockReports @($script:mockReport) } | Should -Throw
        }
        
        It "Should return objects with expected properties" {
            Mock Invoke-Sqlcmd { return $null }
            
            $result = Resolve-DeadlockRowValues -DeadlockReports @($script:mockReport) -ServerInstance "localhost"
            
            $result | Should -Not -BeNullOrEmpty
            $result[0].PSObject.Properties.Name | Should -Contain "DeadlockTime"
            $result[0].PSObject.Properties.Name | Should -Contain "ResourceType"
            $result[0].PSObject.Properties.Name | Should -Contain "ObjectName"
        }
    }
    
    Context "Get-DeadlockHumanReadableRows" {
        BeforeEach {
            $script:mockReport = [PSCustomObject]@{
                Timestamp = Get-Date
                ServerInstance = "localhost"
                Resources = @(
                    [PSCustomObject]@{
                        ResourceType = "key"
                        ObjectName = "testdb.dbo.TestTable"
                        IndexName = "PK_TestTable"
                        LockMode = "X"
                        DatabaseId = "testdb"
                        AssociatedObjectId = 123456
                        KeyHash = "lock123"
                        RID = $null
                        PageId = $null
                        FileId = $null
                        SlotId = $null
                        OwnerList = "process1"
                        WaiterList = "process2"
                    }
                )
                Processes = @(
                    [PSCustomObject]@{
                        ProcessId = "process1"
                        Spid = 51
                        InputBuffer = "SELECT * FROM TestTable"
                        Status = "suspended"
                    }
                )
            }
        }
        
        It "Should accept DeadlockReports parameter" {
            Mock Invoke-Sqlcmd { return $null }
            
            { Get-DeadlockHumanReadableRows -DeadlockReports @($script:mockReport) -ServerInstance "localhost" } | Should -Not -Throw
        }
        
        It "Should support ResolveRowData switch" {
            Mock Invoke-Sqlcmd { return $null }
            
            { Get-DeadlockHumanReadableRows -DeadlockReports @($script:mockReport) -ServerInstance "localhost" -ResolveRowData } | Should -Not -Throw
        }
        
        It "Should return array of results" {
            Mock Invoke-Sqlcmd { return $null }
            
            $result = Get-DeadlockHumanReadableRows -DeadlockReports @($script:mockReport) -ServerInstance "localhost"
            
            $result | Should -BeOfType [System.Object[]]
        }
    }
    
    Context "Error Handling" {
        It "Should handle empty DeadlockReports array" {
            Mock Invoke-Sqlcmd { return $null }
            
            $result = Resolve-DeadlockRowValues -DeadlockReports @() -ServerInstance "localhost"
            
            $result | Should -BeNullOrEmpty
        }
        
        It "Should handle NULL AssociatedObjectId gracefully" {
            Mock Invoke-Sqlcmd { return $null }
            
            $reportWithNull = [PSCustomObject]@{
                Timestamp = Get-Date
                ServerInstance = "localhost"
                Resources = @(
                    [PSCustomObject]@{
                        ResourceType = "key"
                        ObjectName = "testdb.dbo.TestTable"
                        IndexName = "PK_TestTable"
                        LockMode = "X"
                        DatabaseId = "testdb"
                        AssociatedObjectId = $null
                        KeyHash = "lock123"
                        RID = $null
                        PageId = $null
                        FileId = $null
                        SlotId = $null
                        OwnerList = "process1"
                        WaiterList = "process2"
                    }
                )
                Processes = @()
            }
            
            { Resolve-DeadlockRowValues -DeadlockReports @($reportWithNull) -ServerInstance "localhost" } | Should -Not -Throw
        }
    }
}

Describe "SQL Query Generation" {
    Context "Key Lock Resolution" {
        It "Should handle empty keyColumn without SQL syntax error" {
            # This test verifies the fix for the "ORDER BY " syntax error
            # The parser should omit ORDER BY when keyColumn is empty
            
            Mock Invoke-Sqlcmd { 
                param($Query)
                
                # Verify the query doesn't contain "ORDER BY " with nothing after it
                $Query | Should -Not -Match "ORDER BY\s*$"
                $Query | Should -Not -Match "ORDER BY\s*\n"
                
                return $null
            }
            
            $report = [PSCustomObject]@{
                Timestamp = Get-Date
                ServerInstance = "localhost"
                Resources = @(
                    [PSCustomObject]@{
                        ResourceType = "key"
                        ObjectName = "testdb.dbo.TestTable"
                        IndexName = "PK_TestTable"
                        LockMode = "X"
                        DatabaseId = "testdb"
                        AssociatedObjectId = 123456
                        KeyHash = "lock123"
                        RID = $null
                        PageId = $null
                        FileId = $null
                        SlotId = $null
                        OwnerList = "process1"
                        WaiterList = "process2"
                    }
                )
                Processes = @()
            }
            
            { Resolve-DeadlockRowValues -DeadlockReports @($report) -ServerInstance "localhost" -IncludeRowData } | Should -Not -Throw
        }
    }
}
