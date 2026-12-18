# check_running.ps1
# Read-only check: lists anything from the labs that could still be costing money.
# Run it after every teardown, and any time you are unsure. It never changes or deletes anything.
#
# Usage (from the repo root):  .\scripts\check_running.ps1

param([string]$Region = "us-east-1")

# Each check returns the names/IDs it finds. Empty means nothing is running.
$checks = [ordered]@{
    "EC2 instances"         = { aws ec2 describe-instances --region $Region --filters "Name=instance-state-name,Values=pending,running,stopping,stopped" --query "Reservations[].Instances[].InstanceId" --output text }
    "RDS databases"         = { aws rds describe-db-instances --region $Region --query "DBInstances[].DBInstanceIdentifier" --output text }
    "Kinesis streams"       = { aws kinesis list-streams --region $Region --query "StreamNames" --output text }
    "NAT gateways"          = { aws ec2 describe-nat-gateways --region $Region --filter "Name=state,Values=pending,available" --query "NatGateways[].NatGatewayId" --output text }
    "Elastic IPs"           = { aws ec2 describe-addresses --region $Region --query "Addresses[].PublicIp" --output text }
    "Lambda functions"      = { aws lambda list-functions --region $Region --query "Functions[].FunctionName" --output text }
    "Glue jobs"             = { aws glue list-jobs --region $Region --query "JobNames" --output text }
    "CloudWatch dashboards" = { aws cloudwatch list-dashboards --region $Region --query "DashboardEntries[].DashboardName" --output text }
    "KMS lab keys"          = { aws kms list-aliases --region $Region --query "Aliases[?starts_with(AliasName,'alias/kms-sales')].AliasName" --output text }
    "S3 lab buckets"        = { aws s3api list-buckets --query "Buckets[?contains(Name,'sales-') || contains(Name,'photo-lab')].Name" --output text }
}

Write-Host "`nChecking $Region for lab resources that cost money...`n" -ForegroundColor Cyan
$found = 0
foreach ($name in $checks.Keys) {
    $result = ((& $checks[$name]) -join " ").Trim()
    if ($result -and $result -ne "None") {
        Write-Host ("  [STILL RUNNING]  {0,-22} {1}" -f $name, $result) -ForegroundColor Red
        $found++
    } else {
        Write-Host ("  [clear]          {0}" -f $name) -ForegroundColor Green
    }
}

if ($found -eq 0) {
    Write-Host "`nAll clear. Nothing from the labs is running in $Region.`n" -ForegroundColor Green
} else {
    Write-Host "`n$found type(s) of resource still exist. Run .\scripts\teardown.ps1, or delete them in the console.`n" -ForegroundColor Red
}
