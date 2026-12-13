# A self-managing state setup for one AWS account, driven by GitHub Actions.
#
#   state-setup     plan on pull requests, apply on main after review
#   network         an example of another configuration using the bucket
#
# Each configuration gets a read-only plan role and a write apply role, each
# trusted only from its own GitHub environment.

terraform {
  required_version = ">= 1.11"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 6.0"
    }
  }

  # Bootstrap with local state first (see the module README), then uncomment
  # and run `terraform init -migrate-state`.
  # backend "s3" {
  #   bucket       = "acme-terraform-state-111122223333"
  #   key          = "state-setup/terraform.tfstate"
  #   region       = "us-east-2"
  #   encrypt      = true
  #   use_lockfile = true
  # }
}

provider "aws" {
  region = "us-east-2"
}

locals {
  repo = "acme/infrastructure"
}

module "state" {
  # Pin to a tag or commit when using a remote source, e.g.
  # source = "git::https://github.com/toilops/terraform-state-setup.git?ref=v0.1.0"
  source = "../.."

  bucket_name = "acme-terraform-state-111122223333"

  # GitHub Actions is the default oidc_provider.

  roles = {
    state-setup-plan = {
      subjects     = ["repo:${local.repo}:environment:state-setup-plan"]
      state_keys   = ["state-setup/terraform.tfstate"]
      setup_access = "read"
    }
    state-setup-apply = {
      subjects     = ["repo:${local.repo}:environment:state-setup-apply"]
      state_access = "write"
      state_keys   = ["state-setup/terraform.tfstate"]
      setup_access = "admin"
    }

    network-plan = {
      subjects            = ["repo:${local.repo}:environment:network-plan"]
      state_keys          = ["network/terraform.tfstate"]
      managed_policy_arns = ["arn:aws:iam::aws:policy/ReadOnlyAccess"]
    }
    network-apply = {
      subjects            = ["repo:${local.repo}:environment:network-apply"]
      state_access        = "write"
      state_keys          = ["network/terraform.tfstate"]
      managed_policy_arns = ["arn:aws:iam::aws:policy/job-function/NetworkAdministrator"]
    }
  }

  tags = {
    managed_by = "terraform"
  }
}

output "role_arns" {
  value = module.state.role_arns
}

output "backend_config" {
  value = module.state.backend_config
}
