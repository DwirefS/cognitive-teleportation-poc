terraform {
  required_version = ">= 1.6.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.40"
    }
  }

  # Uncomment and configure for remote state management
  # backend "s3" {
  #   bucket         = "cognitive-teleportation-poc-tfstate"
  #   key            = "aws/terraform.tfstate"
  #   region         = "us-west-2"
  #   encrypt        = true
  #   dynamodb_table = "terraform-locks"
  # }
}

provider "aws" {
  region = var.aws_region

  default_tags {
    tags = local.common_tags
  }
}

# Local values for common configuration
locals {
  project_name = "cognitive-teleportation-poc"
  environment  = "dev"

  common_tags = {
    project     = local.project_name
    environment = local.environment
    managed_by  = "terraform"
    created_at  = timestamp()
  }

  # Derived values for networking
  vpc_cidr            = var.vpc_cidr
  public_subnet_cidrs = [
    cidrsubnet(var.vpc_cidr, 2, 0),  # 10.0.0.0/18
    cidrsubnet(var.vpc_cidr, 2, 1),  # 10.0.64.0/18
  ]
  private_subnet_cidrs = [
    cidrsubnet(var.vpc_cidr, 2, 2),  # 10.0.128.0/18
    cidrsubnet(var.vpc_cidr, 2, 3),  # 10.0.192.0/18
  ]
}

# Data source for availability zones
data "aws_availability_zones" "available" {
  state = "available"
}

# Data source for current AWS account ID
data "aws_caller_identity" "current" {}

# Data source for current AWS region
data "aws_region" "current" {}

# Data source for EKS optimized AMI
data "aws_ami" "eks_optimized" {
  most_recent = true
  owners      = ["amazon"]

  filter {
    name   = "name"
    values = ["amazon-eks-node-${var.kubernetes_version}-*"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }

  filter {
    name   = "root-device-type"
    values = ["ebs"]
  }
}
