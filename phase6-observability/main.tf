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

data "aws_caller_identity" "current" {}

# -----------------------------------------------
# Data source lookups — resources from earlier phases
# -----------------------------------------------
# Phase 6 monitors resources that already exist — it creates nothing
# in earlier phases, only observability wrappers around them.

data "aws_kms_alias" "main" {
  name = "alias/kms-sales-${var.yourname}"
}

data "aws_kms_key" "main" {
  key_id = data.aws_kms_alias.main.target_key_arn
}

locals {
  glue_job_name  = "glue-bronze-to-silver-${var.yourname}"
  kinesis_stream = "sales-events-${var.yourname}"
  lambda_name    = "lambda-summariser-${var.yourname}"
}

# -----------------------------------------------
# CloudWatch Log Groups
# -----------------------------------------------
# Each service gets its own log group. Glue, Lambda, and Kinesis all publish
# logs here automatically when logging is enabled.
# retention_in_days = 30 deletes old logs automatically and keeps costs low.

resource "aws_cloudwatch_log_group" "glue" {
  name              = "/aws/glue/${local.glue_job_name}"
  retention_in_days = 30
  tags              = var.tags
}

resource "aws_cloudwatch_log_group" "lambda" {
  # Log group for Lambda execution logs — not a Lambda function resource.
  # The /aws/lambda/ prefix is the standard CloudWatch path Lambda writes to automatically.
  name              = "/aws/lambda/${local.lambda_name}"
  retention_in_days = 30
  tags              = var.tags
}

# Lambda auto-created this log group the first time it was invoked in Phase 5
# (with retention = never expire). Creating it again fails with
# ResourceAlreadyExistsException, so we ADOPT the existing one into state instead.
# After the first apply this block is a no-op. If you ever rebuild Phase 6 before
# the Lambda has been invoked even once, comment this block out.
import {
  to = aws_cloudwatch_log_group.lambda
  id = "/aws/lambda/${local.lambda_name}"
}

# -----------------------------------------------
# SNS Topic — alert notifications
# -----------------------------------------------
# A topic is a notification channel — subscriptions define who receives it.
# The email subscription below sends an email to var.alert_email
# whenever any CloudWatch alarm attached to this topic transitions to ALARM state.

resource "aws_sns_topic" "alerts" {
  name              = "sns-sales-alerts-${var.yourname}"
  kms_master_key_id = data.aws_kms_alias.main.arn
  tags              = var.tags
}

resource "aws_sns_topic_subscription" "email" {
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = var.alert_email
}

# -----------------------------------------------
# IAM — Allow CloudWatch Alarms to publish to SNS
# -----------------------------------------------
# CloudWatch and EventBridge need explicit permission to publish to the SNS topic.
# Without this policy, alarms will fire but notifications will be silently dropped.
#
# Security: each statement is scoped with a condition so ONLY our own account's
# alarms / our own EventBridge rule can publish. Without the condition, any AWS
# account's CloudWatch could publish here ("confused deputy" problem).
# (The topic is also KMS-encrypted — the Phase 1 key policy trusts these same
# two services, otherwise publishing would fail at the encryption step.)

resource "aws_sns_topic_policy" "alerts" {
  arn = aws_sns_topic.alerts.arn

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "AllowCloudWatchAlarms"
        Effect    = "Allow"
        Principal = { Service = "cloudwatch.amazonaws.com" }
        Action    = "sns:Publish"
        Resource  = aws_sns_topic.alerts.arn
        Condition = {
          StringEquals = { "aws:SourceAccount" = data.aws_caller_identity.current.account_id }
        }
      },
      {
        Sid       = "AllowEventBridgeGlueFailureRule"
        Effect    = "Allow"
        Principal = { Service = "events.amazonaws.com" }
        Action    = "sns:Publish"
        Resource  = aws_sns_topic.alerts.arn
        Condition = {
          ArnEquals = { "aws:SourceArn" = aws_cloudwatch_event_rule.glue_job_failed.arn }
        }
      }
    ]
  })
}

# -----------------------------------------------
# EventBridge Rule — Glue Job FAILED / TIMEOUT / ERROR
# -----------------------------------------------
# The metric alarm below only sees failed Spark *tasks*. If the job dies before
# any task runs (bad script, missing S3 path, IAM error, timeout) that metric is
# never published and the alarm stays silent. Glue emits a "Glue Job State Change"
# event for every run, so this rule catches the job-level failure directly.

resource "aws_cloudwatch_event_rule" "glue_job_failed" {
  name        = "rule-glue-failed-${var.yourname}"
  description = "Notify when the bronze-to-silver Glue job fails, times out, or errors"

  event_pattern = jsonencode({
    source      = ["aws.glue"]
    detail-type = ["Glue Job State Change"]
    detail = {
      jobName = [local.glue_job_name]
      state   = ["FAILED", "TIMEOUT", "ERROR"]
    }
  })

  tags = var.tags
}

resource "aws_cloudwatch_event_target" "glue_job_failed_sns" {
  rule      = aws_cloudwatch_event_rule.glue_job_failed.name
  target_id = "sns-alerts"
  arn       = aws_sns_topic.alerts.arn
}

# -----------------------------------------------
# CloudWatch Alarm — Glue Job Failure
# -----------------------------------------------
# Glue automatically publishes job metrics to CloudWatch when
# --enable-metrics is set in the job arguments — which was done in Phase 3.
# This alarm triggers when any Glue job run fails.
# CloudWatch alarms have no severity levels — they are OK or ALARM.

resource "aws_cloudwatch_metric_alarm" "glue_job_failure" {
  alarm_name        = "alarm-glue-failure-${var.yourname}"
  alarm_description = "Alert when the bronze-to-silver Glue job fails"
  namespace         = "Glue"
  metric_name       = "glue.driver.aggregate.numFailedTasks"
  # Glue publishes this metric with THREE dimensions. A CloudWatch alarm only
  # matches a metric when every dimension matches exactly, so with JobName alone
  # the alarm would sit in INSUFFICIENT_DATA forever and never fire.
  # JobRunId = "ALL" aggregates across all runs; Type = "count" is the metric type.
  dimensions = {
    JobName  = local.glue_job_name
    JobRunId = "ALL"
    Type     = "count"
  }

  statistic           = "Sum"
  period              = 300 # 5 minutes
  evaluation_periods  = 1
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"

  alarm_actions = [aws_sns_topic.alerts.arn]
  ok_actions    = [aws_sns_topic.alerts.arn]

  tags = var.tags
}

# -----------------------------------------------
# CloudWatch Alarm — Kinesis Throttling
# -----------------------------------------------
# WriteProvisionedThroughputExceeded fires when the Kinesis shard
# cannot accept incoming records fast enough — it means the stream needs more shards.

resource "aws_cloudwatch_metric_alarm" "kinesis_throttle" {
  alarm_name        = "alarm-kinesis-throttle-${var.yourname}"
  alarm_description = "Alert when Kinesis stream is throttling incoming records"
  namespace         = "AWS/Kinesis"
  metric_name       = "WriteProvisionedThroughputExceeded"
  dimensions = {
    StreamName = local.kinesis_stream
  }

  statistic           = "Sum"
  period              = 300
  evaluation_periods  = 1
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"

  alarm_actions = [aws_sns_topic.alerts.arn]
  ok_actions    = [aws_sns_topic.alerts.arn]

  tags = var.tags
}

# -----------------------------------------------
# CloudWatch Alarm — Lambda Errors
# -----------------------------------------------
# Lambda errors are silent without an alarm. Triggers when the summariser Lambda function throws
# an unhandled exception, which would mean no AI summary was generated.

resource "aws_cloudwatch_metric_alarm" "lambda_errors" {
  alarm_name        = "alarm-lambda-errors-${var.yourname}"
  alarm_description = "Alert when the summariser Lambda function throws an error"
  namespace         = "AWS/Lambda"
  metric_name       = "Errors"
  dimensions = {
    FunctionName = local.lambda_name
  }

  statistic           = "Sum"
  period              = 300
  evaluation_periods  = 1
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"

  alarm_actions = [aws_sns_topic.alerts.arn]
  ok_actions    = [aws_sns_topic.alerts.arn]

  tags = var.tags
}

# -----------------------------------------------
# CloudWatch Dashboard — Platform Overview
# -----------------------------------------------
# A dashboard gives a single-pane view of all platform metrics.
# Shows Kinesis throughput, Glue job status, and Lambda invocations
# in one place, defined entirely in Terraform.

resource "aws_cloudwatch_dashboard" "main" {
  dashboard_name = "dashboard-sales-${var.yourname}"

  dashboard_body = jsonencode({
    widgets = [
      {
        type   = "metric"
        width  = 12
        height = 6
        properties = {
          title   = "Kinesis Incoming Records"
          region  = var.region
          metrics = [["AWS/Kinesis", "IncomingRecords", "StreamName", local.kinesis_stream]]
          period  = 300
          stat    = "Sum"
        }
      },
      {
        type   = "metric"
        width  = 12
        height = 6
        properties = {
          title   = "Kinesis Throttled Writes"
          region  = var.region
          metrics = [["AWS/Kinesis", "WriteProvisionedThroughputExceeded", "StreamName", local.kinesis_stream]]
          period  = 300
          stat    = "Sum"
        }
      },
      {
        type   = "metric"
        width  = 12
        height = 6
        properties = {
          title  = "Lambda Invocations & Errors"
          region = var.region
          metrics = [
            ["AWS/Lambda", "Invocations", "FunctionName", local.lambda_name],
            ["AWS/Lambda", "Errors", "FunctionName", local.lambda_name]
          ]
          period = 300
          stat   = "Sum"
        }
      },
      {
        type   = "alarm"
        width  = 24
        height = 4
        properties = {
          title = "Platform Alarms"
          alarms = [
            aws_cloudwatch_metric_alarm.glue_job_failure.arn,
            aws_cloudwatch_metric_alarm.kinesis_throttle.arn,
            aws_cloudwatch_metric_alarm.lambda_errors.arn
          ]
        }
      }
    ]
  })
}
