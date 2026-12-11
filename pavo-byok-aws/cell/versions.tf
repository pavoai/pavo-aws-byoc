# Exact pins: Omnistrate ships only .tf files, so the runner has no lock file.
# tls, time, cloudinit and null come from the EKS module.
terraform {
  required_version = ">= 1.6.0, < 2.0.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "6.75.0"
    }
    tls = {
      source  = "hashicorp/tls"
      version = "4.4.2"
    }
    time = {
      source  = "hashicorp/time"
      version = "0.14.2"
    }
    cloudinit = {
      source  = "hashicorp/cloudinit"
      version = "2.4.1"
    }
    null = {
      source  = "hashicorp/null"
      version = "3.3.2"
    }
  }
}

# Credentials come from Omnistrate: the dataplane agent sets AWS_ROLE_ARN (the
# customer's role, from terraformExecutionIdentity) and
# AWS_WEB_IDENTITY_TOKEN_FILE. No assume_role or keys here.
provider "aws" {
  region = var.region

  default_tags {
    tags = local.cell_tags
  }
}
