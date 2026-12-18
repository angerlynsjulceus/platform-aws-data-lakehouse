output "kinesis_stream_name" {
  value = aws_kinesis_stream.sales.name
}

output "kinesis_stream_arn" {
  value = aws_kinesis_stream.sales.arn
}

output "ec2_public_ip" {
  value = aws_instance.simulator.public_ip
}

output "ec2_iam_role_arn" {
  value = aws_iam_role.simulator.arn
}

output "instance_id" {
  value = aws_instance.simulator.id
}
