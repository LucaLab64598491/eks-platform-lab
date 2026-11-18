variable "aws_region" {
  description = "AWS region for the EKS lab"
  type        = string
  default     = "eu-central-1"
}

variable "cluster_name" {
  description = "Name of the EKS cluster"
  type        = string
  default     = "luca-eks-lab"
}