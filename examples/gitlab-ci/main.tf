# The same module with GitLab CI/CD as the identity provider and a
# customer-managed KMS key. Any OIDC issuer works the same way: set its URL,
# the audience your jobs request, and subjects in that issuer's format.

terraform {
  required_version = ">= 1.11"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 6.0"
    }
  }
}

provider "aws" {
  region = "eu-west-1"
}

module "state" {
  source = "../.."

  bucket_name    = "acme-terraform-state-eu"
  create_kms_key = true

  oidc_provider = {
    url       = "https://gitlab.com"
    audiences = ["https://gitlab.com"] # must match id_tokens.<name>.aud in .gitlab-ci.yml
  }

  roles = {
    infra-plan = {
      # Any branch of the project may plan.
      subjects   = ["project_path:acme/infrastructure:ref_type:branch:ref:*"]
      state_keys = ["infrastructure/*"]
    }
    infra-apply = {
      # Only the protected main branch may apply.
      subjects     = ["project_path:acme/infrastructure:ref_type:branch:ref:main"]
      state_access = "write"
      state_keys   = ["infrastructure/*"]
      conditions = [
        { test = "StringEquals", claim = "ref_protected", values = ["true"] },
      ]
      managed_policy_arns = ["arn:aws:iam::aws:policy/PowerUserAccess"]
    }
  }
}

output "role_arns" {
  value = module.state.role_arns
}

output "backend_config" {
  value = module.state.backend_config
}
