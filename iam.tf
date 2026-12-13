# One IAM role per entry in var.roles. Each trusts only the OIDC provider, and
# only for tokens whose audience and subject match, so a token from another
# repository, branch or environment can't assume it.

locals {
  roles = {
    for name, r in var.roles : name => merge(r, {
      full_name = "${var.role_name_prefix}${name}"
      audiences = coalesce(r.audiences, try(var.oidc_provider.audiences, []))
      # StringEquals when every subject is exact, so a stray "*" in a
      # subject can't be mistaken for a literal match.
      subject_test = anytrue([for s in r.subjects : can(regex("[*?]", s))]) ? "StringLike" : "StringEquals"
    })
  }

  managed_policy_attachments = merge([
    for name, r in var.roles : {
      for arn in r.managed_policy_arns : "${name}|${arn}" => { role = name, policy_arn = arn }
    }
  ]...)

  inline_policies = merge([
    for name, r in var.roles : {
      for policy_name, json in r.inline_policies : "${name}|${policy_name}" => { role = name, name = policy_name, policy = json }
    }
  ]...)
}

data "aws_iam_policy_document" "trust" {
  for_each = local.roles

  statement {
    sid     = "AllowOIDC"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [local.oidc_provider_arn]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.oidc_host}:aud"
      values   = each.value.audiences
    }

    condition {
      test     = each.value.subject_test
      variable = "${local.oidc_host}:sub"
      values   = each.value.subjects
    }

    dynamic "condition" {
      for_each = each.value.conditions
      content {
        test     = condition.value.test
        variable = "${local.oidc_host}:${condition.value.claim}"
        values   = condition.value.values
      }
    }
  }
}

resource "aws_iam_role" "this" {
  for_each = local.roles

  name                 = each.value.full_name
  path                 = var.iam_path
  description          = coalesce(each.value.description, "Assumed by CI/CD through ${local.oidc_host}")
  assume_role_policy   = data.aws_iam_policy_document.trust[each.key].json
  max_session_duration = each.value.max_session_duration
  permissions_boundary = each.value.permissions_boundary
  tags                 = var.tags

  # The trust policy names the provider by ARN; make sure it exists first.
  depends_on = [aws_iam_openid_connect_provider.this, data.aws_iam_openid_connect_provider.existing]
}

# ---------------------------------------------------------------------------
# State access
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "state" {
  for_each = { for k, r in local.roles : k => r if r.state_access != "none" }

  # HeadBucket and listing workspaces both need ListBucket. It reveals key
  # names only, never contents.
  statement {
    sid       = "ListStateBucket"
    actions   = ["s3:ListBucket"]
    resources = [local.bucket_arn]
  }

  statement {
    sid       = "ReadState"
    actions   = ["s3:GetObject"]
    resources = [for k in each.value.state_keys : "${local.bucket_arn}/${k}"]
  }

  # plan takes the state lock too, so read-only roles need the lock file,
  # unless they opt out with state_lock = false (and plan with -lock=false).
  dynamic "statement" {
    for_each = each.value.state_access == "write" || each.value.state_lock ? [1] : []
    content {
      sid       = "StateLock"
      actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
      resources = [for k in each.value.state_keys : "${local.bucket_arn}/${k}.tflock"]
    }
  }

  dynamic "statement" {
    for_each = each.value.state_access == "write" ? [1] : []
    content {
      sid       = "WriteState"
      actions   = ["s3:PutObject"]
      resources = [for k in each.value.state_keys : "${local.bucket_arn}/${k}"]
    }
  }

  # Writing the lock file encrypts it, so read-only roles need a data key too.
  # Only through S3 and only for this bucket, so a shared key can't be used
  # for anything else. With S3 Bucket Keys the encryption context is the
  # bucket ARN; objects written before Bucket Keys carry their object ARN.
  dynamic "statement" {
    for_each = local.use_kms ? [1] : []
    content {
      sid       = "StateKey"
      actions   = ["kms:Decrypt", "kms:GenerateDataKey"]
      resources = [local.kms_key_arn]

      condition {
        test     = "StringEquals"
        variable = "kms:ViaService"
        values   = ["s3.${local.region}.amazonaws.com"]
      }

      condition {
        test     = "StringLike"
        variable = "kms:EncryptionContext:aws:s3:arn"
        values   = [local.bucket_arn, "${local.bucket_arn}/*"]
      }
    }
  }
}

resource "aws_iam_role_policy" "state" {
  for_each = data.aws_iam_policy_document.state

  name   = "terraform-state"
  role   = aws_iam_role.this[each.key].id
  policy = each.value.json
}

# ---------------------------------------------------------------------------
# Self-management (setup_access)
# ---------------------------------------------------------------------------

resource "aws_iam_role_policy" "setup" {
  for_each = { for k, r in local.roles : k => r if r.setup_access != "none" }

  name   = "terraform-state-setup-${each.value.setup_access}"
  role   = aws_iam_role.this[each.key].id
  policy = each.value.setup_access == "admin" ? data.aws_iam_policy_document.setup_admin.json : data.aws_iam_policy_document.setup_read.json
}

# ---------------------------------------------------------------------------
# Caller-supplied permissions
# ---------------------------------------------------------------------------

resource "aws_iam_role_policy_attachment" "managed" {
  for_each = local.managed_policy_attachments

  role       = aws_iam_role.this[each.value.role].name
  policy_arn = each.value.policy_arn
}

resource "aws_iam_role_policy" "inline" {
  for_each = local.inline_policies

  name   = each.value.name
  role   = aws_iam_role.this[each.value.role].id
  policy = each.value.policy
}
