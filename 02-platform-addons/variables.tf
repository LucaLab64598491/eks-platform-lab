variable "state_bucket" {
  description = "S3 bucket name storing Layer 1 (01-cluster) remote state"
  type        = string
}

variable "aws_region" {
  description = "AWS region of the S3 remote state bucket"
  type        = string
  default     = "eu-central-1"
}
