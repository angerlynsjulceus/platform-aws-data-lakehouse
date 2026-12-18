# kinesis_to_bronze.ps1
# Reads every sale the simulator sent to Kinesis (the stream keeps records for 24 hours)
# and uploads them to the Bronze bucket as one JSON file, ready for the Phase 3 Glue job.
#
# Why this exists: nothing in the platform moves data from Kinesis to S3 yet.
# A Kinesis Data Firehose delivery stream is the long-term fix; this is the manual bridge.
#
# Usage (from the repo root):  .\scripts\kinesis_to_bronze.ps1 -YourName <yourname>
#                              .\scripts\kinesis_to_bronze.ps1 -YourName <yourname> -Region us-east-1

param(
    [Parameter(Mandatory)][string]$YourName,
    [string]$Region   = "us-east-1"
)

$ErrorActionPreference = "Stop"

$account = aws sts get-caller-identity --query Account --output text
if ($LASTEXITCODE -ne 0) { throw "AWS CLI is not authenticated. Run 'aws configure' first." }

$stream = "sales-events-$YourName"
$bucket = "bronze-sales-$YourName-$account"

# 1. Find the shard and start reading from the oldest record still in the stream
$shardId = aws kinesis list-shards --stream-name $stream --region $Region --query "Shards[0].ShardId" --output text
if ($LASTEXITCODE -ne 0) { throw "Stream '$stream' not found. Is Phase 2 deployed?" }

$iterator = aws kinesis get-shard-iterator --stream-name $stream --shard-id $shardId `
    --shard-iterator-type TRIM_HORIZON --region $Region --query ShardIterator --output text

# 2. Page through the stream until we reach the newest record
$records = [System.Collections.Generic.List[string]]::new()
while ($iterator -and $iterator -ne "None") {
    $resp = aws kinesis get-records --shard-iterator $iterator --limit 1000 --region $Region --output json | ConvertFrom-Json

    foreach ($r in $resp.Records) {
        # Kinesis returns each record's payload base64-encoded; decode it back to the original JSON text
        $records.Add([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($r.Data)))
    }
    Write-Host "Read $($resp.Records.Count) records (total so far: $($records.Count))"

    if ($resp.Records.Count -eq 0 -and $resp.MillisBehindLatest -eq 0) { break }  # caught up
    $iterator = $resp.NextShardIterator
}

if ($records.Count -eq 0) { throw "The stream is empty. Run the simulator on the EC2 instance first." }

# 3. Write a JSON array. The Glue job reads with multiline=true, which expects one JSON document
#    per file, so an array of sales (not one object per line) is the format it can parse.
$file = Join-Path $env:TEMP "sales_$(Get-Date -Format yyyyMMdd_HHmmss).json"
[IO.File]::WriteAllText($file, "[" + ($records -join ",") + "]", [Text.UTF8Encoding]::new($false))  # UTF-8 without BOM

# 4. Upload to Bronze. The bucket's default encryption applies the KMS key automatically.
aws s3 cp $file "s3://$bucket/sales/$(Split-Path $file -Leaf)" --region $Region
if ($LASTEXITCODE -ne 0) { throw "Upload to $bucket failed." }

Write-Host "`nUploaded $($records.Count) sales to s3://$bucket/sales/" -ForegroundColor Green
