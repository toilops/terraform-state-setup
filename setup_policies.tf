# Policies that let CI manage the configuration that calls this module, after
# bootstrap. "read" is enough to plan (refresh every resource here); "admin"
# can apply changes to them. Neither can delete the bucket or touch IAM roles
# outside var.iam_path.
#
# Be aware: "admin" can rewrite any role under var.iam_path, its own
# included, and attach any policy to it. Anyone who can run a job with that
# role can grant themselves whatever they like, so protect it like an
# administrator (for GitHub, an environment with required reviewers that
# only the default branch can deploy to).

locals {
  created_kms_key_arn   = local.kms_created ? aws_kms_key.state[0].arn : null
  created_kms_alias_arn = local.kms_created ? "arn:${local.partition}:kms:${local.region}:${local.account_id}:alias/terraform-state-${var.bucket_name}" : null
}

data "aws_iam_policy_document" "setup_read" {
  # Bucket-level Get* only: object reads need an object ARN, so this can't
  # read state.
  statement {
    sid       = "ReadBucketConfiguration"
    actions   = ["s3:ListBucket", "s3:Get*"]
    resources = [local.bucket_arn]
  }

  statement {
    sid = "ReadRoles"
    actions = [
      "iam:GetRole",
      "iam:GetRolePolicy",
      "iam:ListRolePolicies",
      "iam:ListAttachedRolePolicies",
      "iam:ListRoleTags",
      "iam:ListInstanceProfilesForRole",
    ]
    resources = [local.role_arn_pattern]
  }

  dynamic "statement" {
    for_each = local.oidc_enabled ? [1] : []
    content {
      sid       = "ReadOIDCProvider"
      actions   = ["iam:GetOpenIDConnectProvider"]
      resources = [local.oidc_provider_arn]
    }
  }

  dynamic "statement" {
    for_each = local.oidc_enabled ? [1] : []
    content {
      sid       = "ListOIDCProviders"
      actions   = ["iam:ListOpenIDConnectProviders"]
      resources = ["*"]
    }
  }

  dynamic "statement" {
    for_each = local.kms_created ? [1] : []
    content {
      sid       = "ReadKey"
      actions   = ["kms:DescribeKey", "kms:GetKeyPolicy", "kms:GetKeyRotationStatus", "kms:ListResourceTags"]
      resources = [local.created_kms_key_arn]
    }
  }

  dynamic "statement" {
    for_each = local.kms_created ? [1] : []
    content {
      sid       = "ListAliases"
      actions   = ["kms:ListAliases"]
      resources = ["*"]
    }
  }
}

data "aws_iam_policy_document" "setup_admin" {
  source_policy_documents = [data.aws_iam_policy_document.setup_read.json]

  # Configuration only: no s3:DeleteBucket and no object access.
  statement {
    sid = "ManageBucketConfiguration"
    actions = [
      "s3:PutBucketPolicy",
      "s3:DeleteBucketPolicy",
      "s3:PutBucketPublicAccessBlock",
      "s3:PutBucketOwnershipControls",
      "s3:PutBucketVersioning",
      "s3:PutEncryptionConfiguration",
      "s3:PutLifecycleConfiguration",
      "s3:PutBucketLogging",
      "s3:PutBucketTagging",
    ]
    resources = [local.bucket_arn]
  }

  statement {
    sid = "ManageRoles"
    actions = [
      "iam:CreateRole",
      "iam:DeleteRole",
      "iam:UpdateRole",
      "iam:UpdateRoleDescription",
      "iam:UpdateAssumeRolePolicy",
      "iam:PutRolePolicy",
      "iam:DeleteRolePolicy",
      "iam:AttachRolePolicy",
      "iam:DetachRolePolicy",
      "iam:TagRole",
      "iam:UntagRole",
      "iam:PutRolePermissionsBoundary",
      "iam:DeleteRolePermissionsBoundary",
    ]
    resources = [local.role_arn_pattern]
  }

  dynamic "statement" {
    for_each = local.oidc_create ? [1] : []
    content {
      sid = "ManageOIDCProvider"
      actions = [
        "iam:CreateOpenIDConnectProvider",
        "iam:DeleteOpenIDConnectProvider",
        "iam:UpdateOpenIDConnectProviderThumbprint",
        "iam:AddClientIDToOpenIDConnectProvider",
        "iam:RemoveClientIDFromOpenIDConnectProvider",
        "iam:TagOpenIDConnectProvider",
        "iam:UntagOpenIDConnectProvider",
      ]
      resources = [local.oidc_provider_arn]
    }
  }

  dynamic "statement" {
    for_each = local.kms_created ? [1] : []
    content {
      sid = "ManageKey"
      actions = [
        "kms:PutKeyPolicy",
        "kms:EnableKeyRotation",
        "kms:UpdateKeyDescription",
        "kms:TagResource",
        "kms:UntagResource",
        "kms:CreateAlias",
        "kms:UpdateAlias",
      ]
      resources = [local.created_kms_key_arn, local.created_kms_alias_arn]
    }
  }
}
