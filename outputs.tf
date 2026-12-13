output "bucket_name" {
  description = "Name of the state bucket."
  value       = aws_s3_bucket.state.id
}

output "bucket_arn" {
  description = "ARN of the state bucket."
  value       = aws_s3_bucket.state.arn
}

output "bucket_region" {
  description = "Region of the state bucket."
  value       = local.region
}

output "kms_key_arn" {
  description = "KMS key that encrypts state, or null for SSE-S3."
  value       = local.kms_key_arn
}

output "oidc_provider_arn" {
  description = "ARN of the OIDC identity provider, or null when oidc_provider is null."
  value       = local.oidc_provider_arn
}

output "role_arns" {
  description = "Role ARNs by key of var.roles. Give each to the CI/CD job that assumes it."
  value       = { for k, r in aws_iam_role.this : k => r.arn }
}

output "role_names" {
  description = "Role names by key of var.roles."
  value       = { for k, r in aws_iam_role.this : k => r.name }
}

output "backend_config" {
  description = "Settings for an S3 backend block that stores state in this bucket. Add a key per configuration."
  value = {
    bucket       = aws_s3_bucket.state.id
    region       = local.region
    encrypt      = true
    use_lockfile = true
    kms_key_id   = local.kms_key_arn
  }
}

output "setup_read_policy_json" {
  description = "The policy setup_access = \"read\" grants, for use on roles this module doesn't create."
  value       = data.aws_iam_policy_document.setup_read.json
}

output "setup_admin_policy_json" {
  description = "The policy setup_access = \"admin\" grants, for use on roles this module doesn't create."
  value       = data.aws_iam_policy_document.setup_admin.json
}
