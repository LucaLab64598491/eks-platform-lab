variable "aws_region" {
  description = "AWS region for the Terraform remote state bucket"
  type        = string
  default     = "eu-central-1"
}

variable "bucket_prefix" {
  description = "Prefix for the globally unique S3 state bucket name"
  type        = string
  default     = "luca-eks-lab-tfstate"
}
