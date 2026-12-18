# 🚀 Real-Time Sales Intelligence Platform — Terraform Build Guide

**Author:** Angerlyns Julceus  
**Stack:** AWS · Terraform · Windows (PowerShell)  
**Estimated Total Time:** 3–4 weeks across all phases

---

## 🏗️ Architecture

![Real-Time Sales Intelligence Platform architecture: an EC2 simulator streams sales events into Kinesis and S3 Bronze; a Glue job transforms them into Parquet in S3 Silver and a crawler catalogs the schema; Athena queries Silver and writes results to S3 Gold; a Lambda sends the results to Amazon Bedrock and saves an AI-written executive summary to S3. Phase 1 provides KMS, the S3 data lake, RDS and the VPC; Phase 6 adds CloudWatch alarms, a dashboard, log groups and SNS email alerts.](docs/architecture.png)

**The data flow, end to end:**

```
EC2 simulator ──► Kinesis ──► S3 Bronze ──► Glue (PySpark) ──► S3 Silver ──► Glue Crawler
   (Phase 2)                  raw JSON        (Phase 3)        Parquet       Data Catalog
                                                                                  │
         S3 Gold ◄── Bedrock (Claude) ◄── Lambda ◄── S3 Gold ◄── Athena ◄─────────┘
       summaries/        (Phase 5)                 athena-results/  (Phase 4)

Phase 1 — KMS key · S3 data lake · RDS MySQL · VPC        (the foundation under everything)
Phase 6 — CloudWatch alarms · EventBridge · SNS alerts · dashboard   (watches everything)
```

---

## 🎯 What You Are Building

A production-style AWS data platform that:
- 📡 Ingests live sales events via Kinesis Data Streams
- 🔄 Lands and transforms data through AWS Glue into S3 (bronze/silver/gold)
- 🔍 Makes data queryable via Athena, with a 1 GB per-query cost guardrail
- 🤖 Generates AI-powered executive summaries via Amazon Bedrock (Claude Haiku 4.5)
- 🔒 Is secured end-to-end with a KMS Customer Managed Key, least-privilege IAM roles, and SSM Parameter Store
- 📊 Is observable via CloudWatch alarms, EventBridge, SNS email alerts, and a dashboard — with alerts tested by triggering real failures

Every resource in this project is deployed and managed through Terraform. No console clicking for infrastructure — the AWS Console is used only for validation.

---

## 🔐 Security Architecture

This platform is built on an **identity-centric, zero-trust security model**. Every service authenticates via IAM — no API keys or passwords are stored on instances, in scripts, or in source control.

**🗝️ Centralized Encryption Hub (KMS)**  
A single Customer Managed Key (CMK) is created in Phase 1 and referenced by alias across all subsequent phases. The encryption key lifecycle is managed independently from the services that use it. All data at rest across S3, RDS, Kinesis, SSM, EBS, and SNS is encrypted with this CMK, with automatic key rotation enabled. The key policy trusts CloudWatch and EventBridge — scoped to this account — so encrypted alerts can be delivered.

**👤 Least-Privilege IAM**  
Every service gets its own IAM role scoped to only the actions and resources it needs. For example, the EC2 simulator role can only `PutRecord` to one Kinesis stream and `GetParameter` from one SSM path, and the Lambda can only write to the `summaries/` prefix of the gold bucket. No IAM policy in the project uses a wildcard action.

**🔗 Encryption in Transit & No Open Doors**  
All AWS service communication uses TLS. S3 public access is blocked on every bucket. The EC2 instance is reached through SSM Session Manager — no SSH keys and no inbound ports open.

**🙈 Secrets Stay Out of Git**  
`terraform.tfvars`, Terraform state, private keys, and the RDS password (passed via `TF_VAR_db_password`) are all gitignored.

---

## 📐 Phase Architecture — Modular Domain Blocks

Each phase is an independent Terraform root module with its own state file. This is not just an organizational choice — it reflects how production data platforms are maintained. The Foundation layer (Phase 1) has a different change frequency and risk profile than the AI layer (Phase 5). Decoupling them means a change to the observability config cannot accidentally affect core infrastructure.

| Phase | Domain | What Gets Built | Key AWS Resources | 🎥 Video |
|---|---|---|---|---|
| [1 — Foundation](phase1-foundation/) | 🏛️ Platform Core | S3 data lake, KMS, RDS, VPC, base IAM | `aws_kms_key`, `aws_s3_bucket`, `aws_db_instance` | [▶ Watch](https://www.loom.com/share/9cf2d9a857904696845436a0fb875c30) |
| [2 — Ingestion](phase2-ingestion/) | 📡 Data Capture | Kinesis stream, simulator EC2 | `aws_kinesis_stream`, `aws_instance`, `aws_iam_role` | [▶ Watch](https://www.loom.com/share/199943c2b7c340bc8d426bb225b30bd5) |
| [3 — Orchestration](phase3-orchestration/) | ⚙️ Data Processing | Glue ETL job, crawler, catalog | `aws_glue_job`, `aws_glue_crawler`, `aws_glue_catalog_database` | [▶ Watch](https://www.loom.com/share/300d99dd4fa1466c87999d3a2ff611f1) |
| [4 — Querying](phase4-querying/) | 🔍 Data Access | Athena workgroup, query IAM | `aws_athena_workgroup`, `aws_iam_policy` | [▶ Watch](https://www.loom.com/share/956b36048a584b3d8063ec2370a10f67) |
| [5 — AI](phase5-ai/) | 🤖 Intelligence | Lambda summariser calling Bedrock | `aws_lambda_function`, `aws_ssm_parameter`, `aws_iam_role` | [▶ Watch](https://www.loom.com/share/054d4a3ed4e8484ab9ad33238b3c81b4) |
| [6 — Observability](phase6-observability/) | 📊 Operations | Alarms, EventBridge rule, SNS alerts, dashboard | `aws_cloudwatch_metric_alarm`, `aws_cloudwatch_event_rule`, `aws_sns_topic`, `aws_cloudwatch_dashboard` | [▶ Watch](https://www.loom.com/share/8e2b7951abab490ca6d3f08bd815813a) |

Click a phase name for its README — a step-by-step explanation of the code, a verification checklist, and troubleshooting for the errors you are most likely to hit. Click **▶ Watch** for a short video walkthrough of that phase running live.

---

## 🧠 Architectural Decisions

These decisions answer the questions a senior engineer or hiring manager would ask about the design.

**⚡ Why Amazon Kinesis over Managed Kafka (MSK)?**  
Kinesis Data Streams was chosen to prioritize serverless operational efficiency and native AWS integration. Unlike MSK, Kinesis requires zero cluster management and scales throughput via shard adjustments without manual repartitioning. For a platform at this stage, the reduced operational overhead outweighs the additional flexibility MSK provides.

**📦 Why independent state management per phase?**  
Each phase is an independent Terraform root module with its own state file. This minimizes the blast radius during deployments — a failed apply in Phase 5 cannot corrupt the state of Phase 1. It also simulates a real environment where platform infrastructure and AI layers are owned and deployed by different teams on different schedules.

**🔗 Why data source lookups instead of remote state?**  
To reduce module coupling, AWS data sources (lookups by name or alias) are used rather than `terraform_remote_state`. This late-binding approach makes each module more portable and prevents state-locking dependencies between phases. A Phase 2 deployment does not need to read Phase 1's state file — it simply looks up the KMS alias by name.

**🔔 Why EventBridge and CloudWatch alarms?**  
The Glue metric alarm only sees failed Spark *tasks*. A job that dies at startup — a bad path, an IAM error, a timeout — never runs a task, so the metric never appears. An EventBridge rule on Glue job state changes catches those job-level failures. Each tool covers what the other misses.

---

## 📁 Project Folder Structure

```
platform-aws-data-lakehouse/
├── README.md
├── docs/
│   ├── architecture.png              ← full platform diagram
│   └── phase1-architecture.png       ← Phase 1 foundation diagram
├── phase1-foundation/
│   ├── main.tf · variables.tf · outputs.tf
│   └── terraform.tfvars.example
├── phase2-ingestion/
│   ├── main.tf · variables.tf · outputs.tf
│   ├── user_data.sh                  ← installs and writes the simulator on first boot
│   └── terraform.tfvars.example
├── phase3-orchestration/
│   ├── main.tf · variables.tf · outputs.tf
│   ├── bronze_to_silver.py           ← PySpark ETL script
│   └── terraform.tfvars.example
├── phase4-querying/
│   ├── main.tf · variables.tf · outputs.tf
│   └── terraform.tfvars.example
├── phase5-ai/
│   ├── main.tf · variables.tf · outputs.tf
│   ├── summarise_sales.py            ← Lambda handler (zipped by Terraform at apply)
│   └── terraform.tfvars.example
├── phase6-observability/
│   ├── main.tf · variables.tf · outputs.tf
│   └── terraform.tfvars.example
└── scripts/
    ├── simulate_sales.py             ← point-of-sale event simulator
    ├── kinesis_to_bronze.ps1         ← drains the Kinesis stream into the bronze bucket
    ├── athena_query.ps1              ← runs a SQL query and prints the result table
    ├── test_alerts.ps1               ← triggers real failures to prove Phase 6 alerts work
    ├── teardown.ps1                  ← destroys Phase 6 → 1, then checks nothing is left
    └── check_running.ps1             ← read-only check for anything still billing
```

Every phase has a `terraform.tfvars.example`. Copy it to `terraform.tfvars` (gitignored) and fill in your values.

---

## 🖥️ Windows Prerequisites

Before starting Phase 1, complete all of the following. All commands run in PowerShell.

**1. Install Terraform**

Download the Terraform binary from https://developer.hashicorp.com/terraform/install and select Windows AMD64. Extract the zip, move `terraform.exe` to `C:\terraform\`, then add it to your PATH:

```powershell
[Environment]::SetEnvironmentVariable("PATH", $env:PATH + ";C:\terraform", "User")
```

Close and reopen PowerShell, then verify:
```powershell
terraform --version
```
You should see `Terraform v1.x.x`. Version **1.5 or higher** is required — Phase 6 uses an `import {}` block.

---

**2. Install AWS CLI**

Download and run the MSI installer from https://aws.amazon.com/cli/

After installation close and reopen PowerShell, then verify:
```powershell
aws --version
```

---

**3. Configure AWS Credentials**

```powershell
aws configure
```

You will be prompted for:
- AWS Access Key ID
- AWS Secret Access Key
- Default region — enter `us-east-1`
- Default output format — enter `json`

To get your access keys: AWS Console → IAM → Users → your user → Security credentials → Create access key.

Confirm your identity:
```powershell
aws sts get-caller-identity
```

---

**4. Install Python 3 (for the simulation script in Phase 2)**

Download the installer from https://www.python.org/downloads/ — select the latest 3.x release. During installation, check **Add Python to PATH** before clicking Install.

Verify in a new PowerShell window:
```powershell
python --version
```

---

**5. Install AWS Session Manager Plugin (required for connecting to EC2 in Phase 2)**

This project uses SSM Session Manager instead of SSH to connect to the EC2 simulator — no key pair required. The Session Manager plugin must be installed on your local machine for the `aws ssm start-session` command to work.

Download and install the plugin:
```powershell
Invoke-WebRequest "https://s3.amazonaws.com/session-manager-downloads/plugin/latest/windows/SessionManagerPluginSetup.exe" -OutFile "$env:TEMP\SessionManagerPluginSetup.exe"
Start-Process "$env:TEMP\SessionManagerPluginSetup.exe" -Wait
```

Add the plugin to your PATH:
```powershell
[Environment]::SetEnvironmentVariable("PATH", $env:PATH + ";C:\Program Files\Amazon\SessionManagerPlugin\bin", "User")
```

Close and reopen PowerShell, then verify:
```powershell
session-manager-plugin --version
```

You should see a version number like `1.2.x.x`. If the command is not found after reopening PowerShell, verify the plugin was installed at `C:\Program Files\Amazon\SessionManagerPlugin\bin\session-manager-plugin.exe`.

---

**6. Clone the repository**

```powershell
git clone https://github.com/angerlynsjulceus/platform-aws-data-lakehouse.git
cd platform-aws-data-lakehouse
```

All commands in this guide run relative to this folder.

---

## ⚙️ AWS Terraform Patterns Used Throughout

**Provider Block**  
Every phase starts with the AWS provider pinned to version 5.0 or higher and the region pulled from a variable — never hardcoded.

```hcl
terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.0"
    }
  }
}

provider "aws" {
  region = var.region
}
```

**Referencing Resources Across Phases**  
Because each phase has its own state file, later phases reference earlier phase resources using data source lookups by name — for example looking up the Phase 1 KMS key by its alias. This is simpler than remote state for a single-person project and avoids backend configuration complexity.

**IAM Role Pattern**  
Every service that needs AWS access gets an IAM role with least-privilege policies — no credentials are ever stored on instances or in scripts. KMS permissions always reference the key ARN (from `data "aws_kms_key"`), never the alias ARN.

---

## 🏷️ Naming Conventions Used Throughout

`[yourname]` is the value you set in every phase's `terraform.tfvars`. The examples use `jdoe` and the AWS documentation account ID `123456789012`.

| Resource | Pattern | Example |
|---|---|---|
| KMS Key Alias | `alias/kms-sales-[yourname]` | `alias/kms-sales-jdoe` |
| S3 Buckets | `[layer]-sales-[yourname]-[account_id]` | `bronze-sales-jdoe-123456789012` |
| IAM User | `user-sales-[yourname]` | `user-sales-jdoe` |
| IAM Role | `role-[service]-[yourname]` | `role-glue-jdoe` |
| RDS Instance | `rds-sales-[yourname]` | `rds-sales-jdoe` |
| Kinesis Stream | `sales-events-[yourname]` | `sales-events-jdoe` |
| EC2 Instance | `ec2-simulator-[yourname]` | `ec2-simulator-jdoe` |
| Glue Job | `glue-bronze-to-silver-[yourname]` | `glue-bronze-to-silver-jdoe` |
| Lambda | `lambda-summariser-[yourname]` | `lambda-summariser-jdoe` |
| Alarms | `alarm-[signal]-[yourname]` | `alarm-lambda-errors-jdoe` |

All names should be lowercase with hyphens. S3 bucket names are globally unique across all AWS accounts — the account ID suffix ensures uniqueness.

---

## 🚢 Deploy Order

Phases must be deployed in order — each phase depends on resources created by the previous one:

```powershell
cd phase1-foundation    → terraform init → terraform apply
cd phase2-ingestion     → terraform init → terraform apply
cd phase3-orchestration → terraform init → terraform apply
# and so on through phase6-observability
```

Destroy in reverse order (or run `.\scripts\teardown.ps1`):
```powershell
cd phase6-observability → terraform destroy
cd phase5-ai            → terraform destroy
# and so on back to phase1
```

---

## 💰 What Does It Cost?

Approximate `us-east-1` on-demand prices. Your bill depends on how long resources stay up — the hourly items are what matter.

| Resource | How it bills | Approx. cost |
|---|---|---|
| RDS MySQL `db.t3.micro` + 20 GB storage | Per hour while it exists | ~$0.02 / hour |
| Kinesis stream (1 provisioned shard) | Per hour while it exists | ~$0.015 / hour |
| EC2 simulator `t3.micro` + public IPv4 | Per hour while running | ~$0.015 / hour |
| KMS customer managed key | Per month, prorated | ~$1 / month ($0 while pending deletion) |
| Glue job (2 × G.1X workers) | Per run, 1-minute minimum | A few cents per run |
| Athena | $5 per TB scanned, 1 GB cap per query | Fractions of a cent per query |
| Lambda + Bedrock (Claude Haiku 4.5) | Per invocation / per token | Under 1 cent per summary |
| S3, SSM, CloudWatch alarms, SNS | Usage-based | Pennies at lab scale |
| **Total while deployed** | | **~$1–2 per day** |
| **After `teardown.ps1`** | | **$0** |

How the lab keeps it low:
- **Serverless where possible** — Glue, Athena, Lambda, and Bedrock cost nothing when idle
- **Smallest sizes** — one Kinesis shard, `t3.micro` / `db.t3.micro`, the minimum two Glue workers with a 10-minute timeout
- **Guardrails in code** — Athena kills any query that would scan more than 1 GB; logs expire after 30 days
- **Tear down daily** — the whole platform rebuilds from Terraform in about 30 minutes

New AWS accounts may be covered by the free tier for EC2, RDS, and Lambda.

---

## 🧹 Done for the Day? Tear It Down

> **The cloud bills by the hour, whether you are using it or not.** An idle RDS database, EC2 instance, and Kinesis shard
> keep charging overnight. Before you close your laptop, run:

```powershell
.\scripts\teardown.ps1        # destroys Phase 6 -> 1 in reverse order, then checks nothing is left
.\scripts\check_running.ps1   # read-only: confirms nothing billable is still running
```

Teardown checklist:
- [ ] `.\scripts\teardown.ps1` completed without errors
- [ ] `.\scripts\check_running.ps1` says **All clear**
- [ ] An AWS Budget alert is set (this lab uses a **$10** budget as a safety net)

Tips:
- **Keep the machine awake during teardown.** RDS takes 5–10 minutes to delete. If the destroy is interrupted, run it again — Terraform only deletes what's left.
- **Pausing for a few hours instead?** Stop the EC2 instance and RDS database (`aws ec2 stop-instances`, `aws rds stop-db-instance`). A stopped RDS database restarts automatically after 7 days.
- **The KMS key shows `PendingDeletion` for 7 days** after teardown. That is expected and not billed.

Rebuilding takes about 30 minutes with Terraform. Forgetting to tear down can cost far more than that.

---

## 📋 How to Work Through This Guide

- Work through each phase README in order
- Always run `terraform init` → `terraform validate` → `terraform plan` → `terraform apply`
- Read every `plan` before typing `yes` — look for unexpected `destroy` or `replace` actions
- Validate using the AWS Console or AWS CLI before moving to the next phase
- Each phase README includes a verification checklist — do not skip these
- `terraform.tfvars` is gitignored — copy `terraform.tfvars.example` in each phase

---

## 🔭 Future Roadmap

- 🔄 **CI/CD Integration** — GitHub Actions with `terraform plan` automation and OIDC-based AWS authentication to remove manual deployments from PowerShell
- 🗄️ **Remote State** — S3 backend with state locking so a team can work on the same phases safely
- 🧊 **Modern Table Formats** — Apache Iceberg or Delta Lake to support ACID transactions and schema evolution within the Glue and Athena layer
- 🌐 **Multi-AZ Resilience** — a full Multi-Availability Zone VPC architecture for high availability of the RDS instance and simulation nodes
- ❄️ **Snowflake Integration** — a Phase 7 using S3 as an external stage to demonstrate hybrid-cloud data movement between AWS and Snowflake

---

Start with **[Phase 1 — Foundation](phase1-foundation/README.md)**. 🏁
