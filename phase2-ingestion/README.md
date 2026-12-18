# Phase 2: Ingestion — Kinesis Data Stream & Simulation EC2

**Estimated Time:** 2–3 hours  
**What you will deploy:** A Kinesis Data Stream to receive live sales events and an EC2 instance running a Python script that simulates a point-of-sale system sending those events.

---

## 🎥 Video Walkthrough

**[▶ Watch the Phase 2 walkthrough on Loom](https://www.loom.com/share/199943c2b7c340bc8d426bb225b30bd5)**

A guided tour of the sales simulator streaming live events into Kinesis, and the IAM, SSM and KMS setup behind it.

---

## What Gets Built in This Phase

```
AWS Account
├── Kinesis Data Stream
│   └── sales-events-[yourname]
├── SSM Parameter Store
│   └── /sales/[yourname]/kinesis-stream-name
├── EC2 Instance — ec2-simulator-[yourname]
│   ├── IAM Role + Instance Profile
│   └── simulate_sales.py  ← sends JSON events to Kinesis
└── VPC + Subnet + IGW + Route Table + Security Group
```

---

## Folder Setup

From your project root:
```powershell
cd phase2-ingestion
```
Files in this folder:
```
phase2-ingestion/
├── main.tf
├── variables.tf
├── outputs.tf
├── terraform.tfvars.example   ← copy to terraform.tfvars
└── user_data.sh
```

---

## Why This Order?

The steps are in this order for a reason — each one builds on the previous:

1. `variables.tf` first — defines all inputs before anything references them
2. `terraform.tfvars` second — provides the actual values for those inputs
3. `main.tf` third — the infrastructure itself, which references the variables
4. `outputs.tf` fourth — exposes values from the resources created in `main.tf`
5. Deploy fifth — only after all files are in place
6. Run the script last — the EC2 must exist before you can connect to it

---

## Step 1 — variables.tf

This file defines the inputs for Phase 2. It keeps the same `yourname`, `region`, and `tags` pattern as Phase 1 for consistency across all phases. Unlike Phase 1, there is no `db_password` or `allowed_cidr` here because Phase 2 does not create a database. Keeping variables minimal to what each phase actually needs avoids confusion when deploying phases independently.

See `variables.tf` for the full variable definitions.

---

## Step 2 — terraform.tfvars

This file sets your `yourname` and `region` values. These must match what you used in Phase 1 — the KMS alias lookup in `main.tf` is built from `yourname`, so if they don't match, Phase 2 will fail to find the Phase 1 KMS key.

> ⚠️ `terraform.tfvars` is excluded from git via `.gitignore`. Never commit it — use `terraform.tfvars.example` as a reference instead.  
> No password needed — AWS uses SSM Session Manager for EC2 access instead of SSH or a key pair.

See `terraform.tfvars.example` for the expected format.

---

## Step 3 — main.tf

This is the largest file in Phase 2 and is broken into seven sections. The order matters — resources that depend on others are declared after them:

**Provider & Identity**  
Configures the AWS provider and pulls the current account ID. It also looks up the KMS key created in Phase 1 using the alias name. This is why Phase 1 must be deployed first — if the alias doesn't exist, Terraform will fail here before creating anything.

**Kinesis Data Stream**  
Creates the stream that receives live sales events from the simulator. One shard gives 1MB/sec inbound throughput — enough for this simulation. Records are retained for 24 hours and encrypted with the Phase 1 KMS key. There is no separate namespace or cluster to manage — the stream is the whole service.

**SSM Parameter Store**  
Stores the Kinesis stream name as a SecureString so the EC2 can retrieve it at boot without hardcoding it in the script. The EC2 IAM role is granted permission to read this parameter — no connection strings or credentials are ever stored on the instance.

**VPC and Networking**  
Creates a dedicated VPC, subnet, internet gateway, and route table for the EC2 instance. A new AWS VPC has no internet access by default — the internet gateway and route table must be explicitly created and associated. Without these, the EC2 cannot reach Kinesis, SSM, or the package repositories.

**Security Group**  
Controls network traffic for the EC2. There are **no inbound rules** — Session Manager works through an outbound connection from the SSM agent, so no port (not even SSH on 22) is open to the internet. Outbound traffic is open so the instance can reach Kinesis, SSM, and package repositories.

**IAM Role and Instance Profile**  
Creates an IAM role that the EC2 assumes at boot. The role has three permissions: read SSM parameters, send records to Kinesis, and use the KMS key for decryption. The instance profile is the wrapper that attaches the role to the EC2 — both are required in AWS.

**EC2 Instance**  
Creates a `t3.micro` running Amazon Linux 2023, AWS's own lightweight Linux distribution. The root EBS volume is encrypted with the Phase 1 KMS key. Detailed CloudWatch monitoring is enabled. On first boot, `user_data.sh` runs automatically to install Python, boto3, pull the stream name from SSM, and write `simulate_sales.py` to the home directory. No key pair is needed — access is via SSM Session Manager.

See `main.tf` for the full resource definitions.

---

## Step 4 — outputs.tf

Outputs expose the key values you need after deployment. The Kinesis stream name and ARN are exposed for use by later phases. The EC2 public IP, instance ID, and IAM role ARN are exported. The `instance_id` output is what you pass to `aws ssm start-session` to connect to the instance.

See `outputs.tf` for the full output definitions.

---

## Step 5 — Deploy

> ⚠️ Phase 1 must be deployed and confirmed working before running Phase 2. Phase 2 looks up the KMS key from Phase 1 at plan time — if Phase 1 is not deployed, `terraform plan` will fail immediately.

```powershell
terraform init
terraform validate
terraform plan
terraform apply
```

You should see approximately 13 resources to add. Deployment takes 3–5 minutes due to EC2 creation. The EC2 `user_data.sh` script runs in the background after the instance boots — wait 2–3 minutes after `terraform apply` completes before connecting.

---

## Step 6 — Run the Simulation Script

**1. Get the instance ID from Terraform output:**
```powershell
terraform output instance_id
```

**2. Confirm SSM can see the instance (wait 2–3 minutes after apply if this returns empty):**
```powershell
aws ssm describe-instance-information --query "InstanceInformationList[].{ID:InstanceId,Status:PingStatus}" --output table
```
The instance must show `PingStatus: Online` before you can connect.

**3. Connect via SSM Session Manager:**
```powershell
aws ssm start-session --target $(terraform output -raw instance_id)
```
No key pair or open ports required — SSM connects through the IAM role attached to the instance.

**4. Run the simulation (SSM sessions run as ssm-user, so sudo is required):**
```bash
sudo python3 /home/ec2-user/simulate_sales.py
```

Expected output every 2 seconds:
```
Sent: TXN-482910 | Laptop | 1249.99 | East
Sent: TXN-193847 | Mouse  | 34.50   | West
```

Leave this running while you validate. Press Ctrl+C to stop, then type `exit` to leave the SSM session.

---

## Verification Checklist

- [ ] Kinesis stream `sales-events-[yourname]` exists in AWS Console → Kinesis
```powershell
aws kinesis list-streams --output table
```

- [ ] EC2 instance `ec2-simulator-[yourname]` is running with IAM role attached
```powershell
aws ec2 describe-instances --filters "Name=tag:Name,Values=ec2-simulator-[yourname]" --query "Reservations[0].Instances[0].State.Name"
```

- [ ] SSM Parameter `/sales/[yourname]/kinesis-stream-name` exists in Parameter Store
```powershell
aws ssm get-parameter --name "/sales/[yourname]/kinesis-stream-name" --with-decryption --query "Parameter.Value" --output text
```

- [ ] SSM Session Manager can connect to the instance
```powershell
aws ssm describe-instance-information --query "InstanceInformationList[?InstanceId=='$(terraform output -raw instance_id)'].PingStatus" --output text
```

- [ ] Simulation script runs and prints transaction lines without error
- [ ] Kinesis stream → Monitoring tab shows incoming records
```powershell
aws kinesis describe-stream-summary --stream-name "sales-events-[yourname]" --query "StreamDescriptionSummary.OpenShardCount"
```

---

## Troubleshooting

| Error | Cause | Resolution |
|---|---|---|
| `empty result` on KMS alias | Phase 1 not deployed yet | Deploy phase1 first |
| `TargetNotConnected` | SSM agent not registered yet | Wait 2–3 mins after apply and retry — agent needs time to register |
| `SessionManagerPlugin is not found` | SSM plugin not installed on your machine | Run the plugin installer from the main README prerequisites section |
| `simulate_sales.py` not found | `user_data` not finished | Wait 2 mins and retry |
| `Permission denied` on script | SSM runs as `ssm-user` not `ec2-user` | Use `sudo python3 /home/ec2-user/simulate_sales.py` |
| `KMSAccessDeniedException` | IAM policy references the key's alias ARN instead of the key ARN | KMS permissions must use the key ARN — look the key up with `data.aws_kms_key` and reference its `arn` |
| `AccessDeniedException` on Kinesis | IAM role not propagated | Wait 60 seconds and retry |
| `StreamName` length 0 | SSM lookup failed during boot | Manually set stream name in script with `sed` |

---

## Destroy

Always destroy Phase 2 before Phase 1 — Phase 2 depends on the KMS key from Phase 1. Destroying in the wrong order will leave orphaned encrypted resources.

```powershell
# In phase2-ingestion
terraform destroy

# Then in phase1-foundation
cd ..\phase1-foundation
terraform destroy
```

---

Once the simulation script is running and you can see incoming records in the Kinesis Monitoring tab, proceed to **Phase 3 — Orchestration**.
