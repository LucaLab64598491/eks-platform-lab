terraform {
  required_version = ">= 1.10.0"

  backend "s3" {
    key          = "01-cluster/terraform.tfstate"
    encrypt      = true
    use_lockfile = true
  }

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.80"
    }
  }
}

provider "aws" {
  region = var.aws_region

  default_tags {
    tags = {
      Project     = "eks-platform-lab"
      ManagedBy   = "terraform"
      Environment = "sandbox"
    }
  }
}