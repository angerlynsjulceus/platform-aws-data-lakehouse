# test_alerts.ps1
# Proves the Phase 6 alerts work by triggering failures on purpose and showing
# the alerts firing. It pauses between scenes so you can check your inbox and
# the CloudWatch dashboard as each alert arrives.
#
#   Scene 1  Health check   — every alarm, the EventBridge rule, and the SNS subscription
#   Scene 2  Pipe test      — force an alarm state (proves alarm -> SNS -> KMS -> email)
#   Scene 3  REAL Glue fail — run the job against a bronze path that does not exist
#   Scene 4  REAL Lambda err— plant a corrupt Athena result so the summariser crashes
#   Cleanup                 — removes the corrupt file so the platform is healthy again
#
# Usage (from the repo root, AFTER Phase 6 is applied and the SNS email is confirmed):
#   .\scripts\test_alerts.ps1 -YourName <yourname>
#
# Cost: one failed Glue run (bills the 1-minute minimum, a few cents) + one Lambda call.

param(
    [Parameter(Mandatory)][string]$YourName,
    [string]$Region   = "us-east-1"
)

$ErrorActionPreference = "Stop"
$account  = aws sts get-caller-identity --query Account --output text
$glueJob  = "glue-bronze-to-silver-$YourName"
$lambda   = "lambda-summariser-$YourName"
$gold     = "gold-sales-$YourName-$account"
$topicArn = "arn:aws:sns:${Region}:${account}:sns-sales-alerts-$YourName"
$alarms   = "alarm-glue-failure-$YourName", "alarm-kinesis-throttle-$YourName", "alarm-lambda-errors-$YourName"
$badKey   = "athena-results/zz_test_corrupt.csv"

function Show-Scene($title) { Write-Host "`n==== $title ====" -ForegroundColor Cyan }
function Wait-ForEnter($msg = "Press Enter to continue") { Read-Host "`n>> $msg" | Out-Null }
function Show-Alarms {
    aws cloudwatch describe-alarms --region $Region --alarm-names $alarms `
        --query "MetricAlarms[].{Alarm:AlarmName,State:StateValue}" --output table
}

# ---------------------------------------------------------------- Scene 1
Show-Scene "Scene 1 - Health check: everything is deployed and green"
Show-Alarms
aws events describe-rule --region $Region --name "rule-glue-failed-$YourName" `
    --query "{Rule:Name,State:State}" --output table
aws sns list-subscriptions-by-topic --region $Region --topic-arn $topicArn `
    --query "Subscriptions[].{Protocol:Protocol,Confirmed:SubscriptionArn}" --output table
Write-Host "If 'Confirmed' says PendingConfirmation, click the link in the SNS email first." -ForegroundColor Yellow
Wait-ForEnter

# ---------------------------------------------------------------- Scene 2
Show-Scene "Scene 2 - Pipe test: force the Kinesis alarm into ALARM"
Write-Host "Throttling a Kinesis shard for real needs >1,000 records/sec, so we simulate it."
Write-Host "This still proves the whole notification path: alarm -> SNS -> KMS -> email."
aws cloudwatch set-alarm-state --region $Region --alarm-name "alarm-kinesis-throttle-$YourName" `
    --state-value ALARM --state-reason "Alert test: simulated Kinesis throttling"
Show-Alarms
Write-Host "Check your inbox now: 'ALARM: alarm-kinesis-throttle-...' arrives in seconds."
Write-Host "Within ~1 minute CloudWatch re-evaluates real data, flips back to OK and emails 'OK'."
Wait-ForEnter

# ---------------------------------------------------------------- Scene 3
Show-Scene "Scene 3 - REAL failure: Glue job reads a bronze path that does not exist"
# Override ONLY this run's input path (the job definition is untouched).
# Passed as a JSON file because the key starts with "--", which the CLI would misread inline.
$argsFile = Join-Path $env:TEMP "test_glue_args.json"
@{ "--bronze_path" = "s3://$gold/does-not-exist/" } | ConvertTo-Json | Set-Content $argsFile -Encoding ascii
$runId = aws glue start-job-run --region $Region --job-name $glueJob `
    --arguments "file://$argsFile" --query JobRunId --output text
Remove-Item $argsFile -ErrorAction SilentlyContinue
Write-Host "Started run $runId - Spark will throw 'Path does not exist' and the job will FAIL."
Write-Host "Waiting for the run to finish (usually 1-2 minutes)..."
do {
    Start-Sleep -Seconds 15
    $state = aws glue get-job-run --region $Region --job-name $glueJob --run-id $runId `
        --query "JobRun.JobRunState" --output text
    Write-Host "  state: $state"
} while ($state -in "STARTING", "RUNNING", "WAITING", "STOPPING")
aws glue get-job-run --region $Region --job-name $glueJob --run-id $runId `
    --query "JobRun.ErrorMessage" --output text
Write-Host "`nEventBridge caught the FAILED event -> check inbox for the Glue job state-change email."
Write-Host "The error is also in the Phase 6 log group:"
aws logs tail "/aws/glue/$glueJob" --region $Region --since 10m --filter-pattern "?Exception ?ERROR" --format short |
    Select-Object -Last 10
Wait-ForEnter

# ---------------------------------------------------------------- Scene 4
Show-Scene "Scene 4 - REAL failure: Lambda summariser crashes on a corrupt Athena result"
Write-Host "The Lambda summarises the NEWEST .csv in gold/athena-results/."
Write-Host "We upload one with invalid UTF-8 bytes -> UnicodeDecodeError -> Lambda Errors metric."
$tmp = Join-Path $env:TEMP "zz_test_corrupt.csv"
[System.IO.File]::WriteAllBytes($tmp, [byte[]](0xFF, 0xFE, 0xFA, 0x80, 0x81))
aws s3 cp $tmp "s3://$gold/$badKey" --region $Region --only-show-errors
try {
    $out = Join-Path $env:TEMP "test_lambda_response.json"
    aws lambda invoke --region $Region --function-name $lambda --payload '{}' `
        --cli-binary-format raw-in-base64-out $out `
        --query "{Status:StatusCode,FunctionError:FunctionError}" --output table
    Get-Content $out
} finally {
    # Always remove the corrupt file, even if something above fails,
    # so the next real Lambda run summarises genuine data again.
    aws s3 rm "s3://$gold/$badKey" --region $Region --only-show-errors
    Remove-Item $tmp -ErrorAction SilentlyContinue
    Write-Host "`nCleanup: corrupt file removed from the gold bucket." -ForegroundColor Green
}
Write-Host "`nThe error in the Lambda log group:"
aws logs tail "/aws/lambda/$lambda" --region $Region --since 5m --filter-pattern "?Error ?Traceback" --format short |
    Select-Object -Last 10
Write-Host "`nThe Errors alarm evaluates every minute - expect 'ALARM: alarm-lambda-errors-...' in 1-3 minutes."
Wait-ForEnter "Press Enter once the Lambda alarm email has arrived"
Show-Alarms

Show-Scene "Alert test complete"
Write-Host "Show the dashboard: CloudWatch -> Dashboards -> dashboard-sales-$YourName"
Write-Host "Alarms return to OK on their own within ~5-10 minutes (you'll get 'OK' recovery emails)."
