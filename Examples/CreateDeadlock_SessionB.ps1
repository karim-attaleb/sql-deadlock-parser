Import-Module dbatools
$cred = New-Object PSCredential('sa',(ConvertTo-SecureString 'DevTest123!' -AsPlainText -Force))

# Wait a moment to ensure Session A starts first
Start-Sleep -Seconds 2

$query = @'
USE tempdb;
BEGIN TRAN;
UPDATE dbo.DL_B SET Val = Val + 1 WHERE Id = 1;
WAITFOR DELAY '00:00:08';
UPDATE dbo.DL_A SET Val = Val + 1 WHERE Id = 1;
COMMIT;
'@

Write-Host "Session B: Starting transaction..."
try {
    Invoke-DbaQuery -SqlInstance 'localhost,1433' -SqlCredential $cred -Query $query -QueryTimeout 30
    Write-Host "Session B: Transaction completed successfully"
} catch {
    Write-Host "Session B: Transaction was chosen as deadlock victim - $($_.Exception.Message)"
}
