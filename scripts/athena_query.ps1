# athena_query.ps1
# Runs one SQL query in the sales Athena workgroup and prints the answer as a table.
# It wraps the three CLI steps from the Phase 4 README (start -> wait -> fetch results).
#
# Usage (from the repo root):
#   .\scripts\athena_query.ps1 "SELECT region, COUNT(*) AS sales FROM sales GROUP BY region" -YourName <yourname>
# From a phase folder, use ..\scripts\athena_query.ps1 instead.

param(
    [Parameter(Mandatory, Position = 0)][string]$Sql,
    [Parameter(Mandatory)][string]$YourName,
    [string]$Region   = "us-east-1"
)

$ErrorActionPreference = "Stop"
$workgroup = "workgroup-sales-$YourName"
$database  = "db_silver_$($YourName -replace '-', '_')"

# Step 1: start the query. The workgroup sets the results location, KMS encryption and 1 GB scan limit.
$id = aws athena start-query-execution --work-group $workgroup `
    --query-execution-context "Database=$database" --query-string $Sql `
    --region $Region --query QueryExecutionId --output text
if ($LASTEXITCODE -ne 0) { throw "Could not start the query. Is Phase 4 deployed?" }
Write-Host "Query started: $id" -ForegroundColor DarkGray

# Step 2: wait until Athena finishes
do {
    Start-Sleep -Seconds 1
    $exec  = aws athena get-query-execution --query-execution-id $id --region $Region --output json | ConvertFrom-Json
    $state = $exec.QueryExecution.Status.State
} while ($state -in "QUEUED", "RUNNING")

if ($state -ne "SUCCEEDED") {
    throw "Query $state. Reason: $($exec.QueryExecution.Status.StateChangeReason)"
}

# Step 3: fetch the results. Row 0 holds the column names; the rest are the data rows.
$rows    = (aws athena get-query-results --query-execution-id $id --region $Region --output json | ConvertFrom-Json).ResultSet.Rows
$headers = $rows[0].Data | ForEach-Object { $_.VarCharValue }

$rows | Select-Object -Skip 1 | ForEach-Object {
    $row = [ordered]@{}
    for ($i = 0; $i -lt $headers.Count; $i++) { $row[$headers[$i]] = $_.Data[$i].VarCharValue }
    [pscustomobject]$row
} | Format-Table -AutoSize

$stats = $exec.QueryExecution.Statistics
Write-Host ("Data scanned: {0:N1} KB   |   Run time: {1} ms" -f ($stats.DataScannedInBytes / 1KB), $stats.TotalExecutionTimeInMillis) -ForegroundColor Green
Write-Host "Saved to: $($exec.QueryExecution.ResultConfiguration.OutputLocation)" -ForegroundColor DarkGray
