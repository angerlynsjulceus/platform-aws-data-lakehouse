output "cloudwatch_log_group_glue" {
  value = aws_cloudwatch_log_group.glue.name
}

output "cloudwatch_log_group_lambda" {
  value = aws_cloudwatch_log_group.lambda.name
}

output "sns_topic_arn" {
  value = aws_sns_topic.alerts.arn
}

output "dashboard_name" {
  value = aws_cloudwatch_dashboard.main.dashboard_name
}
