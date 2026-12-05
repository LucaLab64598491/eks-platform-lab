output "state_bucket_name" {
  description = "S3 bucket name for Terraform remote state"
  value       = aws_s3_bucket.tfstate.bucket
}

output "init_layer1_command" {
  description = "Command to initialize 01-cluster with the S3 remote backend"
  value       = "terraform init -backend-config=\"bucket=${aws_s3_bucket.tfstate.bucket}\" -backend-config=\"region=${var.aws_region}\""
}

output "init_layer2_command" {
  description = "Command to initialize 02-platform-addons with the S3 remote backend"
  value       = "terraform init -backend-config=\"bucket=${aws_s3_bucket.tfstate.bucket}\" -backend-config=\"region=${var.aws_region}\""
}
