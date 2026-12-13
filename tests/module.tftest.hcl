# Plan-only tests: no AWS account needed. The real AWS provider renders the
# policy documents (that's local); only the caller identity is overridden.

provider "aws" {
  region                      = "us-east-2"
  access_key                  = "test"
  secret_key                  = "test"
  skip_credentials_validation = true
  skip_requesting_account_id  = true
  skip_metadata_api_check     = true
}

override_data {
  target = data.aws_caller_identity.current
  values = {
    account_id = "111122223333"
  }
}

override_data {
  target = data.aws_iam_openid_connect_provider.existing
  values = {
    arn = "arn:aws:iam::111122223333:oidc-provider/gitlab.example.com"
  }
}

variables {
  bucket_name = "example-terraform-state"
}

run "defaults" {
  command = plan

  assert {
    condition     = aws_s3_bucket.state.bucket == "example-terraform-state"
    error_message = "Bucket name not used."
  }

  assert {
    condition     = aws_s3_bucket_versioning.state.versioning_configuration[0].status == "Enabled"
    error_message = "Versioning must be on."
  }

  assert {
    condition = alltrue([
      aws_s3_bucket_public_access_block.state.block_public_acls,
      aws_s3_bucket_public_access_block.state.block_public_policy,
      aws_s3_bucket_public_access_block.state.ignore_public_acls,
      aws_s3_bucket_public_access_block.state.restrict_public_buckets,
    ])
    error_message = "Public access must be fully blocked."
  }

  assert {
    condition     = one(one(aws_s3_bucket_server_side_encryption_configuration.state.rule).apply_server_side_encryption_by_default).sse_algorithm == "AES256"
    error_message = "Default encryption should be SSE-S3 without a KMS key."
  }

  assert {
    condition     = aws_s3_bucket_ownership_controls.state.rule[0].object_ownership == "BucketOwnerEnforced"
    error_message = "ACLs must be disabled."
  }

  assert {
    condition     = contains([for s in jsondecode(aws_s3_bucket_policy.state.policy).Statement : s.Sid], "DenyInsecureTransport")
    error_message = "Bucket policy must deny plain HTTP."
  }

  assert {
    condition     = aws_iam_openid_connect_provider.this[0].url == "https://token.actions.githubusercontent.com"
    error_message = "GitHub Actions should be the default OIDC provider."
  }

  assert {
    condition     = length(aws_iam_role.this) == 0 && length(aws_kms_key.state) == 0
    error_message = "No roles or KMS key by default."
  }
}

run "github_plan_and_apply_roles" {
  command = plan

  variables {
    roles = {
      plan = {
        subjects   = ["repo:acme/infra:environment:plan"]
        state_keys = ["network/terraform.tfstate"]
      }
      apply = {
        subjects     = ["repo:acme/infra:environment:apply"]
        state_access = "write"
        state_keys   = ["network/terraform.tfstate"]
        setup_access = "admin"
      }
      branches = {
        subjects     = ["repo:acme/infra:ref:refs/heads/*"]
        state_access = "none"
        conditions   = [{ test = "StringEquals", claim = "repository_owner_id", values = ["42"] }]
      }
    }
  }

  assert {
    condition     = aws_iam_role.this["plan"].path == "/terraform/"
    error_message = "Roles should use the default IAM path."
  }

  assert {
    condition = jsondecode(aws_iam_role.this["plan"].assume_role_policy).Statement[0].Condition == {
      StringEquals = {
        "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com"
        "token.actions.githubusercontent.com:sub" = "repo:acme/infra:environment:plan"
      }
    }
    error_message = "Exact subjects should use StringEquals together with the audience."
  }

  assert {
    condition     = jsondecode(aws_iam_role.this["plan"].assume_role_policy).Statement[0].Principal.Federated == "arn:aws:iam::111122223333:oidc-provider/token.actions.githubusercontent.com"
    error_message = "Trust policy must name the OIDC provider."
  }

  assert {
    condition     = jsondecode(aws_iam_role.this["branches"].assume_role_policy).Statement[0].Condition.StringLike["token.actions.githubusercontent.com:sub"] == "repo:acme/infra:ref:refs/heads/*"
    error_message = "Wildcard subjects should use StringLike."
  }

  assert {
    condition     = jsondecode(aws_iam_role.this["branches"].assume_role_policy).Statement[0].Condition.StringEquals["token.actions.githubusercontent.com:repository_owner_id"] == "42"
    error_message = "Extra conditions should be added to the trust policy."
  }

  assert {
    condition     = !contains([for s in jsondecode(aws_iam_role_policy.state["plan"].policy).Statement : s.Sid], "WriteState")
    error_message = "A read role must not write state."
  }

  assert {
    condition = one([
      for s in jsondecode(aws_iam_role_policy.state["apply"].policy).Statement : s if s.Sid == "WriteState"
    ]).Resource == "arn:aws:s3:::example-terraform-state/network/terraform.tfstate"
    error_message = "A write role writes only its own state key."
  }

  assert {
    condition = one([
      for s in jsondecode(aws_iam_role_policy.state["plan"].policy).Statement : s if s.Sid == "StateLock"
    ]).Resource == "arn:aws:s3:::example-terraform-state/network/terraform.tfstate.tflock"
    error_message = "A read role must be able to take the lock."
  }

  assert {
    condition     = !contains(keys(aws_iam_role_policy.state), "branches")
    error_message = "state_access = none should create no state policy."
  }

  assert {
    condition     = keys(aws_iam_role_policy.setup) == ["apply"] && aws_iam_role_policy.setup["apply"].name == "terraform-state-setup-admin"
    error_message = "Only the apply role should get the setup admin policy."
  }

  assert {
    condition = !contains(flatten([
      for s in jsondecode(aws_iam_role_policy.setup["apply"].policy).Statement : s.Action
    ]), "s3:DeleteBucket")
    error_message = "The setup admin policy must not be able to delete the bucket."
  }
}

run "kms_key" {
  command = plan

  variables {
    create_kms_key = true
    roles = {
      ci = { subjects = ["project_path:acme/infra:ref_type:branch:ref:main"] }
    }
    oidc_provider = {
      url       = "https://gitlab.com"
      audiences = ["https://gitlab.com"]
    }
  }

  assert {
    condition     = length(aws_kms_key.state) == 1 && aws_kms_key.state[0].enable_key_rotation
    error_message = "A rotating KMS key should be created."
  }

  assert {
    condition     = one(one(aws_s3_bucket_server_side_encryption_configuration.state.rule).apply_server_side_encryption_by_default).sse_algorithm == "aws:kms"
    error_message = "Default encryption should use KMS."
  }

  assert {
    condition     = contains([for s in jsondecode(aws_s3_bucket_policy.state.policy).Statement : s.Sid], "DenyNonKmsEncryption")
    error_message = "Bucket policy should refuse non-KMS uploads."
  }

  assert {
    condition     = jsondecode(aws_iam_role.this["ci"].assume_role_policy).Statement[0].Condition.StringEquals["gitlab.com:aud"] == "https://gitlab.com"
    error_message = "Pluggable provider: the issuer host should prefix the claims."
  }
}

run "existing_oidc_provider" {
  command = plan

  variables {
    oidc_provider = {
      url    = "https://gitlab.example.com"
      create = false
    }
    roles = {
      ci = { subjects = ["project_path:acme/infra:*"] }
    }
  }

  assert {
    condition     = length(aws_iam_openid_connect_provider.this) == 0
    error_message = "An existing provider must not be created again."
  }

  assert {
    condition     = output.oidc_provider_arn == "arn:aws:iam::111122223333:oidc-provider/gitlab.example.com"
    error_message = "Should point at the existing provider."
  }
}

run "bucket_only" {
  command = plan

  variables {
    oidc_provider = null
  }

  assert {
    condition     = length(aws_iam_openid_connect_provider.this) == 0 && output.oidc_provider_arn == null
    error_message = "oidc_provider = null should create only the bucket."
  }
}

run "rejects_wildcard_only_subject" {
  command = plan

  variables {
    roles = {
      bad = { subjects = ["*"] }
    }
  }

  expect_failures = [var.roles]
}

run "rejects_roles_without_oidc" {
  command = plan

  variables {
    oidc_provider = null
    roles = {
      ci = { subjects = ["repo:acme/infra:environment:plan"] }
    }
  }

  expect_failures = [var.roles]
}

run "rejects_unknown_state_access" {
  command = plan

  variables {
    roles = {
      ci = { subjects = ["repo:acme/infra:environment:plan"], state_access = "admin" }
    }
  }

  expect_failures = [var.roles]
}

run "rejects_bad_bucket_name" {
  command = plan

  variables {
    bucket_name = "Not_A_Bucket"
  }

  expect_failures = [var.bucket_name]
}
