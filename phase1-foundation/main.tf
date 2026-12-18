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

# Pull current AWS caller identity
data "aws_caller_identity" "current" {}

# -----------------------------------------------
# KMS - Encryption key for all services
# -----------------------------------------------
resource "aws_kms_key" "main" {
  description             = "kms-sales-${var.yourname}"
  deletion_window_in_days = 7
  enable_key_rotation     = true
  policy                  = data.aws_iam_policy_document.kms.json
  tags                    = var.tags
}

# Key policy — who is allowed to USE this key.
# Statement 1 is the AWS default: it lets IAM policies in this account control
# access (this is how S3, Kinesis, RDS, SSM, Glue and Lambda already use the key).
# NEVER remove it — without it the key becomes unmanageable (lockout).
#
# Statement 2 is new for Phase 6: the SNS alert topic is encrypted with this key.
# When a CloudWatch alarm (or EventBridge rule) publishes to that topic, the
# CloudWatch/EventBridge *service* must encrypt the message — and AWS services
# have no IAM role here, so the key policy must trust them directly.
# Without this, alarms fire but every email is silently dropped.
# The SourceAccount condition stops other AWS accounts' alarms from using our key.
data "aws_iam_policy_document" "kms" {
  statement {
    sid       = "Enable IAM User Permissions"
    effect    = "Allow"
    actions   = ["kms:*"]
    resources = ["*"]
    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"]
    }
  }

  statement {
    sid       = "AllowAlertServicesToUseKeyForSNS"
    effect    = "Allow"
    actions   = ["kms:Decrypt", "kms:GenerateDataKey*"]
    resources = ["*"]
    principals {
      type        = "Service"
      identifiers = ["cloudwatch.amazonaws.com", "events.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }
  }
}

resource "aws_kms_alias" "main" {
  name          = "alias/kms-sales-${var.yourname}"
  target_key_id = aws_kms_key.main.key_id
}

# -----------------------------------------------
# S3 Data Lake
# -----------------------------------------------
# Each bucket maps to a medallion layer: bronze (raw), silver (cleaned), gold (aggregated).

locals {
  buckets = ["bronze", "silver", "gold"]
}

# Bronze bucket — raw data lands here exactly as received
# Silver bucket — cleaned and structured data
# Gold bucket   — aggregated, analytics-ready data
resource "aws_s3_bucket" "datalake" {
  for_each      = toset(local.buckets)
  bucket        = "${each.key}-sales-${var.yourname}-${data.aws_caller_identity.current.account_id}"
  force_destroy = true
  tags          = var.tags
}

resource "aws_s3_bucket_versioning" "datalake" {
  for_each = toset(local.buckets)
  bucket   = aws_s3_bucket.datalake[each.key].id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "datalake" {
  for_each = toset(local.buckets)
  bucket   = aws_s3_bucket.datalake[each.key].id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = aws_kms_key.main.arn
    }
  }
}

resource "aws_s3_bucket_public_access_block" "datalake" {
  for_each                = toset(local.buckets)
  bucket                  = aws_s3_bucket.datalake[each.key].id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# -----------------------------------------------
# IAM - User, policy, and attachment
# -----------------------------------------------
# Creates a dedicated IAM user for the data platform. Its policy lists the exact
# actions needed to use the KMS key and read/write the three data lake buckets —
# no wildcard actions. Key administration (rotation, deletion, policy changes)
# stays with whoever runs Terraform, not with this user.

resource "aws_iam_user" "main" {
  name = "user-sales-${var.yourname}"
  tags = var.tags
}

locals {
  datalake_bucket_arns = [
    for bucket in local.buckets :
    "arn:aws:s3:::${bucket}-sales-${var.yourname}-${data.aws_caller_identity.current.account_id}"
  ]
}

data "aws_iam_policy_document" "admin_self" {
  # Use the key to encrypt and decrypt data — not to manage or delete it
  statement {
    sid    = "KMSDataAccess"
    effect = "Allow"
    actions = [
      "kms:Encrypt",
      "kms:Decrypt",
      "kms:ReEncryptFrom",
      "kms:ReEncryptTo",
      "kms:GenerateDataKey",
      "kms:GenerateDataKeyWithoutPlaintext",
      "kms:DescribeKey",
    ]
    resources = [aws_kms_key.main.arn]
  }

  # Bucket-level actions apply to the bucket ARN
  statement {
    sid       = "S3BucketAccess"
    effect    = "Allow"
    actions   = ["s3:ListBucket", "s3:GetBucketLocation"]
    resources = local.datalake_bucket_arns
  }

  # Object-level actions apply to bucket/* — S3 needs both ARNs
  statement {
    sid       = "S3ObjectAccess"
    effect    = "Allow"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = [for arn in local.datalake_bucket_arns : "${arn}/*"]
  }
}

resource "aws_iam_policy" "admin_self" {
  name        = "policy-sales-admin-${var.yourname}"
  description = "Grants the data platform IAM user read/write access to the data lake and use of its KMS key"
  policy      = data.aws_iam_policy_document.admin_self.json
  tags        = var.tags
}

resource "aws_iam_user_policy_attachment" "admin_self" {
  user       = aws_iam_user.main.name
  policy_arn = aws_iam_policy.admin_self.arn
}

# -----------------------------------------------
# RDS - MySQL database
# -----------------------------------------------
resource "aws_vpc" "main" {
  cidr_block           = "10.0.0.0/16"
  enable_dns_support   = true
  enable_dns_hostnames = true
  tags                 = merge(var.tags, { Name = "vpc-sales-${var.yourname}" })
}

resource "aws_subnet" "rds_a" {
  vpc_id            = aws_vpc.main.id
  cidr_block        = "10.0.1.0/24"
  availability_zone = "${var.region}a"
  tags              = merge(var.tags, { Name = "subnet-rds-a-${var.yourname}" })
}

resource "aws_subnet" "rds_b" {
  vpc_id            = aws_vpc.main.id
  cidr_block        = "10.0.2.0/24"
  availability_zone = "${var.region}b"
  tags              = merge(var.tags, { Name = "subnet-rds-b-${var.yourname}" })
}

resource "aws_db_subnet_group" "main" {
  name       = "rds-subnet-group-${var.yourname}"
  subnet_ids = [aws_subnet.rds_a.id, aws_subnet.rds_b.id]
  tags       = var.tags
}

resource "aws_security_group" "rds" {
  name        = "rds-sg-${var.yourname}"
  description = "Allow MySQL access"
  vpc_id      = aws_vpc.main.id

  ingress {
    from_port   = 3306
    to_port     = 3306
    protocol    = "tcp"
    cidr_blocks = [var.allowed_cidr]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = var.tags
}

resource "aws_db_instance" "main" {
  identifier        = "rds-sales-${var.yourname}"
  engine            = "mysql"
  engine_version    = "8.0"
  instance_class    = "db.t3.micro"
  allocated_storage = 20

  db_name  = "salesdb"
  username = "admin"
  password = var.db_password

  db_subnet_group_name   = aws_db_subnet_group.main.name
  vpc_security_group_ids = [aws_security_group.rds.id]

  kms_key_id          = aws_kms_key.main.arn
  storage_encrypted   = true
  skip_final_snapshot = true
  tags                = var.tags
}
