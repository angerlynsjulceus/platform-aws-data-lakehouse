# Phase 5: AI Layer — Amazon Bedrock & AWS Lambda

**Estimated Time:** 2–3 hours
**What you will deploy:** A Lambda function with a least-privilege IAM role that reads Athena query results from the gold S3 bucket, calls Amazon Bedrock to generate an executive summary, and writes the summary back to S3.

---

## 🎥 Video Walkthrough

**[▶ Watch the Phase 5 walkthrough on Loom](https://www.loom.com/share/054d4a3ed4e8484ab9ad33238b3c81b4)**

AI executive summaries with Amazon Bedrock: a Lambda reads the latest Athena results from Gold, calls Bedrock through IAM with no API keys, and writes the summary back to S3.

---

## What This Phase Is Actually Doing

Phase 5 wires up the AI layer and proves the full pipeline works end-to-end.

The Lambda function does three things:

1. Reads the latest Athena query result CSV from the gold S3 bucket
2. Sends the sales data to Amazon Bedrock as a prompt
3. Writes the generated executive summary back to `gold/summaries/`

The function reads real Athena output that your pipeline already produced in Phase 4 — no dummy data. By Phase 5 you have actual data flowing through the system.

---

## What Gets Built in This Phase

```
AWS Lambda
└── lambda-summariser-[yourname]
    ├── IAM Role: role-lambda-[yourname]
    ├── Runtime: Python 3.12
    ├── Source: summarise_sales.py (zipped by Terraform)
    ├── Reads from:  s3://gold-.../athena-results/
    └── Writes to:   s3://gold-.../summaries/

SSM Parameter Store
└── /sales/[yourname]/bedrock-model-id
    └── Value: us.anthropic.claude-haiku-4-5-20251001-v1:0 (encrypted with KMS)
```

---

## Why Claude Haiku 4.5 Through an Inference Profile?

Claude Haiku 4.5 is fast and inexpensive — a good fit for summarising a small CSV. Newer Bedrock models like this one **cannot be called by their bare model ID**; they must be called through a **cross-region inference profile**. The `us.` profile (`us.anthropic.claude-haiku-4-5-20251001-v1:0`) routes each request to `us-east-1`, `us-east-2`, or `us-west-2`, whichever has capacity.

That has an IAM consequence: the Lambda role must allow `bedrock:InvokeModel` on the inference profile **and** on the foundation model in every region the profile can route to. Miss one region and some requests fail at random with `AccessDeniedException`.

---

## ⚠️ Prerequisites — Complete These First

Phase 5 looks up the KMS key and gold S3 bucket from Phase 1, and reads Athena results written by Phase 4. All previous phases must be deployed and tested before deploying Phase 5.

1. Phase 1 deployed — KMS key and gold S3 bucket must exist
2. Phase 2 deployed — EC2 simulator running and sending records to Kinesis
3. Phase 3 deployed — Glue job ran successfully, Parquet exists in silver
4. Phase 4 deployed — at least one Athena query ran successfully and results exist in `gold/athena-results/`

Confirm Athena results exist before deploying:

```powershell
aws s3 ls s3://gold-sales-[yourname]-[account_id]/athena-results/ --recursive
```

You should see at least one `.csv` file. If not, go back to Phase 4 Step 7 and run a query first.

---

## ⚠️ Enable Bedrock Model Access Before Deploying

Amazon Bedrock requires you to explicitly enable each model before it can be invoked. This is done once in the AWS Console — Terraform cannot do it for you.

1. Go to AWS Console → Amazon Bedrock → Model access (left menu)
2. Click Manage model access
3. Find **Anthropic Claude Haiku 4.5** — if it already shows access granted, you are ready to deploy. First-time Anthropic users may be asked to submit a short use-case form once per account.

---

## Folder Setup

From your project root:

```powershell
cd phase5-ai
```

Files in this folder:

```
phase5-ai/
├── main.tf
├── variables.tf
├── outputs.tf
├── summarise_sales.py
└── terraform.tfvars.example   ← copy to terraform.tfvars (same values as Phase 1)
```

`summarise_sales.zip` is created by Terraform at apply time and is not committed.

---

## Step 1 — variables.tf

The same three variables used in every phase — `yourname`, `region`, and `tags`.

`region` matters more here than in other phases — not every Bedrock model is available in every region. `us-east-1` has the widest selection and is the home region of the `us.` inference profile used here.

There are no credentials to configure — Bedrock authenticates via IAM, and the Lambda has no API keys or SQL passwords.

---

## Step 2 — terraform.tfvars

Supplies `yourname` and `region` — the same values as Phase 1. Copy `terraform.tfvars.example` to create it.

---

## Step 3 — main.tf

### Providers

Two providers are used — `aws` and `archive`. `archive` is needed to zip `summarise_sales.py` into a Lambda deployment package at apply time. Without it, Terraform cannot package the function code.

### Data source lookups

`data "aws_caller_identity"` retrieves your AWS account ID to construct the S3 bucket name.

`data "aws_kms_alias"` and `data "aws_kms_key"` look up the Phase 1 KMS key. Both are needed — the alias gives the alias ARN for SSM encryption, the key data source gives the actual key ARN for IAM policies.

`data "aws_s3_bucket" "gold"` looks up the gold bucket from Phase 1. Lambda reads Athena results from here and writes summaries back here.

### SSM Parameter

Bedrock has no API key — it authenticates via IAM. SSM stores the inference profile ID (`us.anthropic.claude-haiku-4-5-20251001-v1:0`) so Lambda can retrieve it at runtime without hardcoding it in the function code. If you ever want to switch models, you update the SSM parameter and Lambda picks it up on the next invocation without redeployment.

### IAM Role for Lambda

The trust policy allows `lambda.amazonaws.com` to assume this role — same pattern as the Glue role in Phase 3 but for the Lambda service.

`AWSLambdaBasicExecutionRole` is the AWS managed policy that grants Lambda permission to write logs to CloudWatch. This is the baseline every Lambda function needs.

The custom policy has five least-privilege statements:

- `BedrockInvoke` — `bedrock:InvokeModel` scoped to the `us.` Claude Haiku 4.5 inference profile, plus the foundation model ARN in each of the three regions the profile routes to. No other model can be called.
- `GoldRead` — `s3:GetObject` and `s3:ListBucket` on the gold bucket. Lambda needs to list and read the Athena result CSV files.
- `SummaryWrite` — `s3:PutObject` scoped to `gold/summaries/` only. Lambda can only write to the summaries prefix — not overwrite Athena results or any other gold data.
- `SSMRead` — `ssm:GetParameter` scoped to the `/sales/[yourname]/` path. Lambda retrieves the model ID at runtime.
- `KMSAccess` — `kms:Decrypt`, `kms:GenerateDataKey`, `kms:DescribeKey` on the Phase 1 key. Needed to decrypt the SSM parameter and gold bucket objects.

### Lambda deployment package

`data "archive_file"` zips `summarise_sales.py` into `summarise_sales.zip` at apply time. `source_code_hash` is set to the base64 SHA256 of the zip — Terraform re-uploads the function whenever the Python file changes. This is how Terraform detects code changes for Lambda — the Phase 3 script upload can't use `etag` for the same purpose because of KMS encryption.

### Lambda function

`runtime = "python3.12"` is the latest stable Python runtime on Lambda.

`handler = "summarise_sales.lambda_handler"` tells Lambda the entry point is the `lambda_handler` function inside `summarise_sales.py`.

`timeout = 300` gives the function 5 minutes. Bedrock inference on longer prompts can take several seconds — 30 seconds (the default) is too short if the Athena result CSV is large.

`memory_size = 256` is sufficient for reading a CSV and making an API call. Lambda pricing is based on memory × duration, so keeping this low reduces cost.

Environment variables pass the SSM path, gold bucket name, and region to the function at runtime — nothing is hardcoded in the Python code.

---

## Step 4 — outputs.tf

Five values exported after deployment:

- `lambda_function_name` — used to invoke the function via CLI
- `lambda_function_arn` — referenced in IAM policies in Phase 6
- `bedrock_model_id` — the model ID stored in SSM, useful for verification
- `lambda_role_arn` — the IAM role ARN, exported for Phase 6 observability
- `summary_output_location` — the S3 path where summaries land

---

## Step 5 — Deploy

```powershell
terraform init
terraform validate
terraform plan
terraform apply
```

Expect 5 resources to add. Deployment takes under 1 minute.

Confirm outputs:

```powershell
terraform output
```

---

## Step 6 — Invoke Lambda and Test

Trigger the Lambda function:

```powershell
aws lambda invoke `
  --function-name lambda-summariser-[yourname] `
  --payload '{}' `
  --cli-binary-format raw-in-base64-out `
  response.json
```

`--cli-binary-format raw-in-base64-out` is required by AWS CLI v2 to send a plain JSON payload — without it the CLI expects base64.

Check the response:

```powershell
Get-Content response.json
```

You should see a `statusCode: 200` and the executive summary text in the `body` field.

If you get `statusCode: 404` with `No Athena result files found` — go back to Phase 4 and run at least one Athena query so a CSV result exists in the gold bucket.

Check that the summary was written to S3:

```powershell
aws s3 ls s3://gold-sales-[yourname]-[account_id]/summaries/
```

You should see a `.txt` file. Read it:

```powershell
aws s3 cp s3://gold-sales-[yourname]-[account_id]/summaries/<filename>.txt -
```

You should see a natural language executive summary of your sales data.

---

## Troubleshooting

**`AccessDeniedException` from Bedrock**
Either model access is not enabled in your account (AWS Console → Bedrock → Model access), or the IAM policy is missing the inference profile or one of the three regional model ARNs. Check both.

**`ValidationException: ... on-demand throughput isn't supported`**
The model was called by its bare model ID. Claude Haiku 4.5 must be called through the inference profile ID (`us.anthropic...`). The SSM parameter in this phase already stores the profile ID.

**`ThrottlingException: Too many tokens per day`**
New AWS accounts start with low Bedrock quotas. This error means your IAM permissions worked — throttling happens after authentication. Wait for the daily quota to reset, or request an increase in the Service Quotas console (Amazon Bedrock → tokens per day for the model).

**`statusCode: 404` — No Athena result files found**
No CSV files exist in `gold/athena-results/`. Run a query in Phase 4 first.

**Lambda timeout**
The function timed out before Bedrock responded. This is rare with Claude Haiku 4.5 but can happen on cold starts. Retry the invocation — subsequent calls are faster.

**Summary is about an old query**
Athena names result files with random IDs, so sorting by file name picks an arbitrary file. `summarise_sales.py` picks the newest file by its S3 `LastModified` timestamp instead — keep it that way if you modify the code.

**Check Lambda logs for any other error:**

```powershell
aws logs tail /aws/lambda/lambda-summariser-[yourname] --follow
```

---

## Verification Checklist

- Lambda function exists:
```powershell
aws lambda get-function --function-name lambda-summariser-[yourname] `
  --query "Configuration.FunctionName"
```

- SSM parameter exists:
```powershell
aws ssm get-parameter --name /sales/[yourname]/bedrock-model-id `
  --with-decryption --query "Parameter.Value"
```

- Lambda invocation returns `200`:
```powershell
Get-Content response.json
```

- Summary file exists in gold bucket:
```powershell
aws s3 ls s3://gold-sales-[yourname]-[account_id]/summaries/
```

---

Once all checklist items pass, proceed to **Phase 6 — Observability**. 🏁
