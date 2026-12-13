# The CI/CD system's OIDC issuer. Only one provider per URL can exist in an
# account, so set oidc_provider.create = false when it already exists (for
# example, created by another stack) and this module looks it up instead.

locals {
  oidc_enabled = var.oidc_provider != null
  oidc_create  = local.oidc_enabled && try(var.oidc_provider.create, true)

  # The issuer without its scheme, as IAM uses it in condition keys
  # (e.g. "token.actions.githubusercontent.com:sub").
  oidc_host = local.oidc_enabled ? trimsuffix(trimprefix(var.oidc_provider.url, "https://"), "/") : null

  # Built from the URL so trust policies are known at plan time. The data
  # source still checks that an existing provider really exists, and roles
  # depend on the created one.
  oidc_provider_arn = local.oidc_enabled ? "arn:${local.partition}:iam::${local.account_id}:oidc-provider/${local.oidc_host}" : null
}

resource "aws_iam_openid_connect_provider" "this" {
  count = local.oidc_create ? 1 : 0

  url             = "https://${local.oidc_host}"
  client_id_list  = var.oidc_provider.audiences
  thumbprint_list = length(var.oidc_provider.thumbprints) > 0 ? var.oidc_provider.thumbprints : null
  tags            = var.tags
}

data "aws_iam_openid_connect_provider" "existing" {
  count = local.oidc_enabled && !local.oidc_create ? 1 : 0

  url = "https://${local.oidc_host}"
}
