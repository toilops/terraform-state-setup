# Optional customer-managed key. The key policy is AWS's default: the account
# administers the key through IAM, so the roles below get exactly the KMS
# permissions their IAM policies grant.

data "aws_iam_policy_document" "kms" {
  count = local.kms_created ? 1 : 0

  statement {
    sid       = "EnableIAMPolicies"
    actions   = ["kms:*"]
    resources = ["*"]

    principals {
      type        = "AWS"
      identifiers = ["arn:${local.partition}:iam::${local.account_id}:root"]
    }
  }
}

resource "aws_kms_key" "state" {
  count = local.kms_created ? 1 : 0

  description             = "Terraform state in s3://${var.bucket_name}"
  enable_key_rotation     = true
  deletion_window_in_days = var.kms_key_deletion_window_in_days
  policy                  = data.aws_iam_policy_document.kms[0].json
  tags                    = var.tags
}

resource "aws_kms_alias" "state" {
  count = local.kms_created ? 1 : 0

  name          = "alias/terraform-state-${var.bucket_name}"
  target_key_id = aws_kms_key.state[0].key_id
}
