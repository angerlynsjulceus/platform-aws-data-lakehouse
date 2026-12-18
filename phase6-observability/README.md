# Phase 6: Observability & Security — Amazon CloudWatch

**Estimated Time:** 1–2 hours
**What you will deploy:** CloudWatch log groups for Glue and Lambda, a KMS-encrypted SNS topic with email alerts, CloudWatch alarms on Glue failures, Kinesis throttling, and Lambda errors, an EventBridge rule that catches failed Glue jobs, and a CloudWatch dashboard giving a single-pane view of the entire platform.

---

## 🎥 Video Walkthrough

**[▶ Watch the Phase 6 walkthrough on Loom](https://www.loom.com/share/8e2b7951abab490ca6d3f08bd815813a)**

Breaking the platform on purpose to prove the alerts work: real Glue and Lambda failures caught by CloudWatch and EventBridge, and delivered by email through a KMS-encrypted SNS topic.

---

## What Gets Built in This Phase

```
Amazon CloudWatch
├── Log Group: /aws/glue/glue-bronze-to-silver-[yourname]
├── Log Group: /aws/lambda/lambda-summariser-[yourname]
├── Alarm: alarm-glue-failure-[yourname]
├── Alarm: alarm-kinesis-throttle-[yourname]
├── Alarm: alarm-lambda-errors-[yourname]
└── Dashboard: dashboard-sales-[yourname]

Amazon EventBridge
└── Rule: rule-glue-failed-[yourname]  (Glue job FAILED / TIMEOUT / ERROR → SNS)

Amazon SNS
└── Topic: sns-sales-alerts-[yourname]  (encrypted with the Phase 1 KMS key)
    └── Email subscription → your alert_email
```

---

## ⚠️ Prerequisites — Deploy These First

Phase 6 monitors resources from Phases 2, 3, and 5, and relies on two settings from earlier phases:

- **Phase 1 KMS key policy** must trust `cloudwatch.amazonaws.com` and `events.amazonaws.com`. The SNS topic is encrypted with that key — without this, alarms fire but every email is silently dropped.
- **Phase 3 Glue job** must have continuous logging pointed at `/aws/glue/glue-bronze-to-silver-[yourname]`, so Glue logs land in the log group this phase creates.

Both are already in the Phase 1 and Phase 3 code. Confirm the three monitored resources exist:

```powershell
aws glue get-job --job-name glue-bronze-to-silver-[yourname] --query "Job.Name"
aws kinesis describe-stream-summary --stream-name sales-events-[yourname] --query "StreamDescriptionSummary.StreamName"
aws lambda get-function --function-name lambda-summariser-[yourname] --query "Configuration.FunctionName"
```

All three must return their names before proceeding.

---

## Folder Setup

From your project root:

```powershell
cd phase6-observability
```

Files in this folder:

```
phase6-observability/
├── main.tf
├── variables.tf
├── outputs.tf
└── terraform.tfvars.example   ← copy to terraform.tfvars and set your alert_email
```

---

## Step 1 — variables.tf

Four variables — `yourname`, `region`, `alert_email`, and `tags`.

`alert_email` is the only new variable compared to earlier phases. It is passed directly to the SNS email subscription and receives every alert.

---

## Step 2 — terraform.tfvars

Supplies `yourname`, `region`, and `alert_email`. Copy `terraform.tfvars.example` to create it. The file is gitignored, so your email address never reaches source control.

---

## Step 3 — main.tf

### Why CloudWatch over a third-party tool?

CloudWatch is the native AWS observability service. Every AWS service in this platform — Kinesis, Glue, Lambda — publishes metrics and logs to CloudWatch automatically. No agents, no exporters, no configuration needed to start collecting data. A third-party tool like Datadog or Grafana adds cost and complexity without adding value at this scale.

### Data source lookups

`data "aws_kms_alias"` and `data "aws_kms_key"` look up the Phase 1 KMS key. The SNS topic is encrypted with this key — consistent with the platform-wide encryption strategy.

The `locals` block defines the three resource names Phase 6 monitors — the Glue job, Kinesis stream, and Lambda function. Using locals instead of hardcoded strings means if a name ever changes, it changes in one place.

### CloudWatch Log Groups

Each service gets its own log group: Glue writes to `/aws/glue/[job-name]` (configured in Phase 3) and Lambda writes to `/aws/lambda/[function-name]`.

`retention_in_days = 30` deletes logs after 30 days. Log groups that services create on their own never expire, so managing them in Terraform keeps CloudWatch costs low.

**The `import` block.** Lambda creates its own log group the first time it runs, so by the time you reach Phase 6 `/aws/lambda/lambda-summariser-[yourname]` usually already exists. A plain `resource` would fail with `ResourceAlreadyExistsException`. The `import {}` block adopts the existing log group into Terraform state instead. After the first apply it does nothing. If you deploy Phase 6 before the Lambda has ever been invoked, comment the block out.

### SNS Topic

`aws_sns_topic` is the notification channel. The topic itself just receives messages — the subscription defines what happens with them.

`kms_master_key_id` encrypts all messages published to the topic using the Phase 1 KMS key. Alert payloads contain resource names, account details, and metric values, so they are encrypted at rest inside AWS.

`aws_sns_topic_subscription` with `protocol = "email"` sends an email to `var.alert_email` whenever an alarm publishes to the topic.

`aws_sns_topic_policy` grants CloudWatch and EventBridge permission to publish to the topic. Without it, alarms fire internally but notifications are silently dropped. Each statement has a condition — `aws:SourceAccount` for CloudWatch and `aws:SourceArn` for the EventBridge rule — so only your own account's alarms and your own rule can publish. Without conditions, any AWS account's CloudWatch could publish to your topic (the "confused deputy" problem).

### EventBridge Rule — Glue job failures

The Glue alarm below watches failed Spark *tasks*. If a job dies before any task runs — a bad script, a missing S3 path, an IAM error, a timeout — that metric is never published and the alarm stays silent.

Glue emits a `Glue Job State Change` event for every run. `aws_cloudwatch_event_rule` matches events for this job with state `FAILED`, `TIMEOUT`, or `ERROR`, and `aws_cloudwatch_event_target` sends them to the SNS topic. This catches the job-level failure directly.

### CloudWatch Alarms

All three alarms follow the same pattern — `period = 300` (5 minutes), `evaluation_periods = 1` means one bad period triggers the alarm, and `treat_missing_data = "notBreaching"` means no data is treated as healthy rather than unknown.

`alarm-glue-failure` monitors `glue.driver.aggregate.numFailedTasks` — published because `--enable-metrics` is set in the Phase 3 job arguments. Glue publishes this metric with **three dimensions**: `JobName`, `JobRunId = "ALL"`, and `Type = "count"`. A CloudWatch alarm only matches a metric when every dimension matches, so all three are set — with `JobName` alone the alarm would sit in `INSUFFICIENT_DATA` forever.

`alarm-kinesis-throttle` monitors `WriteProvisionedThroughputExceeded` — fires when the Kinesis shard is receiving more data than it can handle. If this fires, the fix is to increase `shard_count` in Phase 2.

`alarm-lambda-errors` monitors Lambda `Errors`. Lambda failures are completely silent without this alarm — if the summariser throws an unhandled exception, no AI summary is generated and nothing else in the platform would show a problem.

`ok_actions` is set on all alarms in addition to `alarm_actions` — this sends a recovery notification when the alarm returns to OK, so you know the issue resolved itself.

### CloudWatch Dashboard

`aws_cloudwatch_dashboard` creates a single-pane view of platform metrics in the CloudWatch console, defined entirely in Terraform. It has four widgets — Kinesis incoming records, Kinesis throttled writes, Lambda invocations and errors, and an alarm status panel showing all three alarms at a glance.

---

## Step 4 — outputs.tf

Four values exported after deployment:

- `cloudwatch_log_group_glue` — the Glue log group name for querying logs via CLI
- `cloudwatch_log_group_lambda` — the Lambda log group name
- `sns_topic_arn` — the SNS topic ARN, useful if you add more subscriptions later
- `dashboard_name` — the dashboard name for constructing the console URL

---

## Step 5 — Deploy

```powershell
terraform init
terraform validate
terraform plan
terraform apply
```

Expect `1 to import, 10 to add, 1 to change`. The import adopts the Lambda log group described above; the "change" sets its retention to 30 days. Deployment takes under 1 minute.

> **Order matters:** apply Phase 6 **before** the next Glue job run. If Glue runs first, it creates `/aws/glue/glue-bronze-to-silver-[yourname]` itself and this apply fails with `ResourceAlreadyExistsException`. If that happens, import it the same way as the Lambda log group.

Confirm outputs:

```powershell
terraform output
```

---

## ⚠️ Step 6 — Confirm the SNS Email Subscription

After `terraform apply` completes, AWS sends a confirmation email to your `alert_email` with the subject **AWS Notification - Subscription Confirmation**.

You must click the confirmation link before any alert is delivered. It arrives within 1–2 minutes — check spam, and mark it "Not spam" so future alerts reach your inbox. The link expires after 3 days.

Confirm the subscription is active:

```powershell
aws sns list-subscriptions-by-topic `
  --topic-arn (terraform output -raw sns_topic_arn) `
  --query "Subscriptions[0].SubscriptionArn"
```

If it returns a full ARN (not `PendingConfirmation`), alerts will deliver. If the link expired, recreate only the subscription to get a fresh email:

```powershell
terraform apply -replace="aws_sns_topic_subscription.email"
```

> Why can't Terraform confirm it for you? SNS email subscriptions use double opt-in — the link carries a one-time token. This stops anyone from using SNS to spam an address they don't own.

---

## Step 7 — Validate Logs Are Flowing

Trigger activity first, then query.

**Run the Glue job and check its logs after it completes:**

```powershell
aws glue start-job-run --job-name glue-bronze-to-silver-[yourname]
aws logs tail /aws/glue/glue-bronze-to-silver-[yourname] --since 15m
```

**Invoke the Lambda and check its logs:**

```powershell
aws lambda invoke --function-name lambda-summariser-[yourname] --payload '{}' --cli-binary-format raw-in-base64-out response.json
aws logs tail /aws/lambda/lambda-summariser-[yourname] --since 15m
```

**Check Kinesis metrics are visible:**

```powershell
aws cloudwatch get-metric-statistics `
  --namespace AWS/Kinesis `
  --metric-name IncomingRecords `
  --dimensions Name=StreamName,Value=sales-events-[yourname] `
  --start-time (Get-Date).ToUniversalTime().AddHours(-1).ToString("yyyy-MM-ddTHH:mm:ssZ") `
  --end-time (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ") `
  --period 300 `
  --statistics Sum
```

**View the dashboard:** AWS Console → CloudWatch → Dashboards → `dashboard-sales-[yourname]`

---

## Step 8 — Prove the Alerts Work

An alarm you have never triggered is an alarm you can't trust. `terraform apply` succeeding only proves the alarms exist — not that an email will ever arrive.

**Quick check (10 seconds).** Force an alarm state to test the whole path — alarm → SNS → KMS → inbox:

```powershell
aws cloudwatch set-alarm-state --alarm-name alarm-kinesis-throttle-[yourname] --state-value ALARM --state-reason "Alert path test"
```

You should get an ALARM email within seconds, then an OK email about a minute later when CloudWatch re-evaluates the real data.

**Full test with real failures.** `scripts/test_alerts.ps1` walks through four scenes, pausing between each:

```powershell
.\scripts\test_alerts.ps1 -YourName [yourname]
```

1. Health check — every alarm, the EventBridge rule, and the subscription status
2. Forced Kinesis alarm — tests the notification path
3. Real Glue failure — runs the job against an S3 path that doesn't exist (only that run is changed, not the job)
4. Real Lambda failure — uploads a corrupt Athena result so the summariser crashes, then deletes the file

Scene 3 is a good illustration of why the EventBridge rule exists: the job fails before any Spark task runs, so `alarm-glue-failure` usually stays OK — the EventBridge email is what tells you.

---

## Troubleshooting

| Symptom | Cause | Resolution |
|---|---|---|
| `ResourceAlreadyExistsException` on a log group | The service created the log group before Terraform did | Import it: `terraform import aws_cloudwatch_log_group.<name> <log-group-name>` |
| Alarm shows ALARM but no email arrives | Subscription not confirmed, or the KMS key policy doesn't trust CloudWatch | Check Step 6; confirm the Phase 1 key policy has the CloudWatch/EventBridge statement |
| Alert emails land in spam | New sender | Mark the first one "Not spam" |
| Glue alarm stuck in `INSUFFICIENT_DATA` | Metric dimensions don't match | The alarm needs `JobName`, `JobRunId = "ALL"`, and `Type = "count"` |
| `aws logs tail` on the Glue log group shows nothing | Glue is still logging to the default `/aws-glue/jobs/*` groups | Apply Phase 3 so continuous logging points at the dedicated log group |
| Lambda alarm takes several minutes | `period = 300` | Normal — the alarm evaluates 5-minute windows |

---

## Security Compliance Checklist

Run through this as if presenting to an IT Security auditor. Every item is verifiable via AWS CLI or the console.

**Identity & Access**
- All service-to-service authentication uses IAM roles — no connection strings or credentials in application code
- No API keys stored anywhere — Bedrock, Kinesis, and S3 all authenticate through IAM
- Every IAM policy (EC2, Glue, Lambda, Athena, and the Phase 1 user) lists specific actions only — no wildcard actions — each scoped to the exact resources it needs
- The Phase 1 user can use the KMS key but cannot manage, rotate, or delete it

**Encryption**
- All S3 buckets encrypted with KMS CMK — enforced via `aws_s3_bucket_server_side_encryption_configuration`
- All Kinesis stream data encrypted with KMS CMK — `encryption_type = "KMS"` in Phase 2
- All SSM parameters stored as `SecureString` encrypted with KMS CMK
- SNS topic encrypted with KMS CMK; the key policy trusts CloudWatch and EventBridge for this account only
- EC2 root volume encrypted with KMS CMK
- RDS storage encrypted with KMS CMK — `storage_encrypted = true` in Phase 1
- KMS key rotation enabled — `enable_key_rotation = true` in Phase 1

**Networking**
- All S3 buckets have public access blocked — `aws_s3_bucket_public_access_block` on all three buckets in Phase 1
- EC2 access is through SSM Session Manager — the Phase 2 security group has no inbound rules at all, so no port is open to the internet
- The RDS security group allows the `allowed_cidr` you set in Phase 1 — set it to your own IP (`x.x.x.x/32`), never `0.0.0.0/0`, and in production restrict it to the application subnet

**Observability**
- CloudWatch log groups exist for Glue and Lambda with 30-day retention
- Alarms active on Glue failures, Kinesis throttling, and Lambda errors, plus an EventBridge rule for Glue job failures
- SNS topic policy scoped with `aws:SourceAccount` / `aws:SourceArn` conditions
- All alerts route to an SNS topic with a confirmed email subscription — and have been tested (Step 8)
- CloudWatch dashboard provides real-time platform visibility

---

## Full Platform End-to-End Verification

With all six phases complete, verify the full pipeline works:

**1. Send records into Kinesis from the EC2 simulator:**
```powershell
cd ..\phase2-ingestion
aws ssm start-session --target (terraform output -raw instance_id)
# inside the session:
sudo python3 /home/ec2-user/simulate_sales.py
```

**2. Confirm records are in Kinesis:**
```powershell
aws cloudwatch get-metric-statistics `
  --namespace AWS/Kinesis `
  --metric-name IncomingRecords `
  --dimensions Name=StreamName,Value=sales-events-[yourname] `
  --start-time (Get-Date).ToUniversalTime().AddHours(-1).ToString("yyyy-MM-ddTHH:mm:ssZ") `
  --end-time (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ") `
  --period 300 --statistics Sum
```

**3. Land the stream in bronze and run the Glue job:**
```powershell
.\scripts\kinesis_to_bronze.ps1 -YourName [yourname]
aws glue start-job-run --job-name glue-bronze-to-silver-[yourname]
```

**4. Confirm Parquet landed in silver:**
```powershell
aws s3 ls s3://silver-sales-[yourname]-[account_id]/sales/ --recursive
```

**5. Run an Athena query and confirm rows return:**
```powershell
.\scripts\athena_query.ps1 "SELECT * FROM sales LIMIT 10" -YourName [yourname]
```

**6. Invoke Lambda and confirm an AI summary is generated:**
```powershell
aws lambda invoke --function-name lambda-summariser-[yourname] --payload '{}' --cli-binary-format raw-in-base64-out response.json
Get-Content response.json
aws s3 ls s3://gold-sales-[yourname]-[account_id]/summaries/
```

**7. Confirm logs are in CloudWatch:**
```powershell
aws logs tail /aws/glue/glue-bronze-to-silver-[yourname] --since 1h
aws logs tail /aws/lambda/lambda-summariser-[yourname] --since 1h
```

If all seven steps succeed, the platform is fully operational end-to-end. 🎉

---

## Verification Checklist

- CloudWatch log groups exist:
```powershell
aws logs describe-log-groups --log-group-name-prefix /aws/glue/glue-bronze-to-silver-[yourname] --query "logGroups[].logGroupName"
aws logs describe-log-groups --log-group-name-prefix /aws/lambda/lambda-summariser-[yourname] --query "logGroups[].logGroupName"
```

- SNS topic exists:
```powershell
aws sns get-topic-attributes --topic-arn (terraform output -raw sns_topic_arn) --query "Attributes.TopicArn"
```

- All three alarms exist:
```powershell
aws cloudwatch describe-alarms --alarm-names alarm-glue-failure-[yourname] alarm-kinesis-throttle-[yourname] alarm-lambda-errors-[yourname] --query "MetricAlarms[].AlarmName"
```

- EventBridge rule is enabled:
```powershell
aws events describe-rule --name rule-glue-failed-[yourname] --query "State"
```

- Dashboard exists:
```powershell
aws cloudwatch get-dashboard --dashboard-name dashboard-sales-[yourname] --query "DashboardName"
```

- SNS subscription confirmed:
```powershell
aws sns list-subscriptions-by-topic --topic-arn (terraform output -raw sns_topic_arn) --query "Subscriptions[0].SubscriptionArn"
```

- A test alert email arrived (Step 8)

---

## Teardown

Destroy in reverse phase order. The script does this for you and finishes by checking nothing billable is left:

```powershell
.\scripts\teardown.ps1
```

Or manually, waiting for each destroy to complete before the next:

```powershell
cd phase6-observability    ; terraform destroy
cd ..\phase5-ai            ; terraform destroy
cd ..\phase4-querying      ; terraform destroy
cd ..\phase3-orchestration ; terraform destroy
cd ..\phase2-ingestion     ; terraform destroy
cd ..\phase1-foundation    ; terraform destroy
```

`force_destroy = true` is set on the S3 buckets and Athena workgroup — Terraform empties them automatically.

> **Keep the machine awake during teardown.** Deleting RDS takes 5–10 minutes. If the destroy is interrupted (laptop sleep, closed terminal), simply run it again — Terraform compares state to what still exists and only deletes what's left.

After teardown the KMS key shows `PendingDeletion` for 7 days. That is expected and not billed.

---

**Congratulations — the Real-Time Sales Intelligence Platform is complete.** 🏁

You have built a production-style AWS data platform entirely through Terraform:
- 📡 Live sales events ingested via Kinesis
- 🔄 Bronze → Silver transformation via AWS Glue
- 🔍 Queryable via Amazon Athena
- 🤖 AI-powered executive summaries via Amazon Bedrock + Lambda
- 🔒 End-to-end encryption with KMS and least-privilege service roles
- 📊 Tested observability via CloudWatch, EventBridge, and SNS
