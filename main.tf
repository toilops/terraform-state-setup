data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}
data "aws_region" "current" {}

locals {
  account_id = data.aws_caller_identity.current.account_id
  partition  = data.aws_partition.current.partition
  region     = data.aws_region.current.region

  use_kms     = var.kms_key_arn != null || var.create_kms_key
  kms_created = var.create_kms_key && var.kms_key_arn == null
  kms_key_arn = var.kms_key_arn != null ? var.kms_key_arn : (local.kms_created ? aws_kms_key.state[0].arn : null)

  # Built rather than read from the bucket so policies are known at plan time.
  bucket_arn = "arn:${local.partition}:s3:::${var.bucket_name}"

  # IAM ARN pattern covering every role this module creates (and only those,
  # as long as nothing else uses the same path).
  role_arn_pattern = "arn:${local.partition}:iam::${local.account_id}:role${var.iam_path}${var.role_name_prefix}*"
}
