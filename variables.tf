# ---------------------------------------------------------------------------
# State bucket
# ---------------------------------------------------------------------------

variable "bucket_name" {
  description = "Name of the S3 bucket that will hold Terraform state. Bucket names are global, so include something unique (an account ID or a company prefix)."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$", var.bucket_name)) && !strcontains(var.bucket_name, "..")
    error_message = "bucket_name must be 3-63 characters of lowercase letters, digits, dots and hyphens, and start and end with a letter or digit."
  }
}

variable "kms_key_arn" {
  description = "ARN of an existing KMS key to encrypt state with (SSE-KMS). Leave null, with create_kms_key = false, for S3-managed keys (SSE-S3)."
  type        = string
  default     = null
}

variable "create_kms_key" {
  description = "Create a customer-managed KMS key (with yearly rotation) for the state bucket. Ignored when kms_key_arn is set."
  type        = bool
  default     = false
}

variable "kms_key_deletion_window_in_days" {
  description = "Waiting period before a key created by this module is deleted."
  type        = number
  default     = 30

  validation {
    condition     = var.kms_key_deletion_window_in_days >= 7 && var.kms_key_deletion_window_in_days <= 30
    error_message = "kms_key_deletion_window_in_days must be between 7 and 30."
  }
}

variable "noncurrent_version_retention_days" {
  description = "Days to keep earlier versions of a state file before they expire. Set to null to keep every version forever."
  type        = number
  default     = 90

  validation {
    condition     = var.noncurrent_version_retention_days == null || try(var.noncurrent_version_retention_days >= 1, false)
    error_message = "noncurrent_version_retention_days must be at least 1, or null."
  }
}

variable "noncurrent_versions_to_keep" {
  description = "Number of most recent earlier versions of each state file kept regardless of age. Only used when noncurrent_version_retention_days is set."
  type        = number
  default     = 10

  validation {
    condition     = var.noncurrent_versions_to_keep >= 0 && var.noncurrent_versions_to_keep <= 100
    error_message = "noncurrent_versions_to_keep must be between 0 and 100."
  }
}

variable "access_log_bucket" {
  description = "Optional name of an existing bucket to receive S3 server access logs for the state bucket. It must already allow the S3 logging service to write to it."
  type        = string
  default     = null
}

variable "access_log_prefix" {
  description = "Key prefix for access logs. Defaults to \"s3-access/<bucket_name>/\"."
  type        = string
  default     = null
}

# ---------------------------------------------------------------------------
# OIDC identity provider
# ---------------------------------------------------------------------------

variable "oidc_provider" {
  description = <<-EOT
    The CI/CD system whose OIDC tokens may assume the roles in `roles`.
    Defaults to GitHub Actions. Set to null to create only the bucket.

    - url: the issuer URL, e.g. https://token.actions.githubusercontent.com,
      https://gitlab.com, https://app.terraform.io.
    - audiences: accepted `aud` values (the provider's client ID list).
    - thumbprints: optional TLS thumbprints. AWS verifies well-known issuers
      without them, so leave empty unless your issuer needs one.
    - create: false to reuse a provider that already exists in the account
      for the same URL (there can only be one per URL).
  EOT
  type = object({
    url         = string
    audiences   = optional(list(string), ["sts.amazonaws.com"])
    thumbprints = optional(list(string), [])
    create      = optional(bool, true)
  })
  default = {
    url = "https://token.actions.githubusercontent.com"
  }

  validation {
    condition     = var.oidc_provider == null || startswith(try(var.oidc_provider.url, ""), "https://")
    error_message = "oidc_provider.url must start with https://."
  }

  validation {
    condition     = var.oidc_provider == null || length(try(var.oidc_provider.audiences, [])) > 0
    error_message = "oidc_provider.audiences must list at least one audience."
  }
}

# ---------------------------------------------------------------------------
# IAM roles
# ---------------------------------------------------------------------------

variable "iam_path" {
  description = "IAM path for every role this module creates. A dedicated path lets the setup_access policies be scoped to these roles only."
  type        = string
  default     = "/terraform/"

  validation {
    condition     = can(regex("^/([A-Za-z0-9+=,.@_-]+/)*$", var.iam_path))
    error_message = "iam_path must begin and end with '/' (e.g. \"/terraform/\")."
  }
}

variable "role_name_prefix" {
  description = "Prefix added to every role name (the keys of `roles`)."
  type        = string
  default     = ""
}

variable "roles" {
  description = <<-EOT
    IAM roles that CI/CD jobs assume with OIDC, keyed by role name.

    - subjects: values the token's `sub` claim must match. Wildcards (* and ?)
      are allowed, but a subject must not be only wildcards or start with
      one. For GitHub Actions, prefer environment subjects such as
      "repo:my-org/infra:environment:production"; a GitHub subject with a
      wildcard must name its owner literally ("repo:my-org/..." or, in
      GitHub's immutable format, "repo:my-org@<owner_id>/..."), unless the
      role pins repository_owner_id or repository_id in `conditions`.
    - audiences: override oidc_provider.audiences for this role.
    - conditions: extra trust-policy conditions on other claims, e.g.
      { test = "StringEquals", claim = "repository_owner_id", values = ["123"] }.
    - state_access: "none", "read" (plan: read state, take the lock) or
      "write" (apply: also write state).
    - state_keys: state object keys the role may use, e.g.
      ["network/terraform.tfstate"] or ["network/*"]. Required unless
      state_access is "none"; there is no default, because state files hold
      secrets. ["*"] grants every state in the bucket. Lock files
      ("<key>.tflock") are included automatically.
    - state_lock: whether a "read" role may write and delete lock files
      (default true, since `terraform plan` locks). A role that can delete
      lock files can also delete the lock an apply is holding. Set false
      for plan roles that run with `-lock=false`. "write" roles always lock.
    - setup_access: "none", "read" or "admin". Lets the role plan ("read") or
      apply ("admin") the configuration that calls this module, so the bucket,
      OIDC provider and roles can be managed from CI after bootstrap.
      "admin" can change the roles, including its own: treat it as
      privileged and gate it behind a reviewer.
    - managed_policy_arns / inline_policies: the permissions the role needs
      for the infrastructure it manages (inline_policies maps a name to a
      JSON policy document).
  EOT
  type = map(object({
    description = optional(string)
    subjects    = list(string)
    audiences   = optional(list(string))
    conditions = optional(list(object({
      test   = string
      claim  = string
      values = list(string)
    })), [])
    state_access         = optional(string, "read")
    state_keys           = optional(list(string))
    state_lock           = optional(bool, true)
    setup_access         = optional(string, "none")
    managed_policy_arns  = optional(list(string), [])
    inline_policies      = optional(map(string), {})
    max_session_duration = optional(number, 3600)
    permissions_boundary = optional(string)
  }))
  default = {}

  validation {
    condition     = length(var.roles) == 0 || var.oidc_provider != null
    error_message = "roles need an oidc_provider."
  }

  validation {
    condition     = alltrue([for r in values(var.roles) : length(r.subjects) > 0])
    error_message = "Every role needs at least one subject."
  }

  validation {
    condition = alltrue(flatten([
      for r in values(var.roles) : [for s in r.subjects : !can(regex("^[*?:/]*$", s)) && !can(regex("^[*?]", s))]
    ]))
    error_message = "A subject must not be only wildcards or start with one: that would let workflows of other projects on the CI/CD platform assume the role."
  }

  # GitHub subjects start with the owner: "repo:<owner>/<repo>:..." (classic)
  # or "repo:<owner>@<owner_id>/<repo>@<repo_id>:..." (immutable, the default
  # for repositories created or renamed after 2026-07-15). A wildcard before
  # the "/" (e.g. "repo:*", "repo:acme*/infra", "repo:acme@*/infra") matches
  # repositories of any owner. Such subjects are refused unless the role pins
  # the owner or repository by immutable ID in `conditions`.
  validation {
    condition = !startswith(trimprefix(try(var.oidc_provider.url, ""), "https://"), "token.actions.githubusercontent.com") || alltrue([
      for r in values(var.roles) : anytrue([
        for c in r.conditions : c.test == "StringEquals" && contains(["repository_owner_id", "repository_id"], c.claim)
        ]) || alltrue([
        for s in r.subjects : !can(regex("[*?]", s)) || can(regex("^repo:[A-Za-z0-9_.-]+(@[0-9]+)?/", s))
      ])
    ])
    error_message = "A GitHub subject with a wildcard must name its owner literally, as in \"repo:my-org/*\" or \"repo:my-org@123/*\", or the role must have a StringEquals condition on repository_owner_id or repository_id."
  }

  validation {
    condition     = alltrue([for r in values(var.roles) : contains(["none", "read", "write"], r.state_access)])
    error_message = "state_access must be \"none\", \"read\" or \"write\"."
  }

  validation {
    condition     = alltrue([for r in values(var.roles) : contains(["none", "read", "admin"], r.setup_access)])
    error_message = "setup_access must be \"none\", \"read\" or \"admin\"."
  }

  validation {
    condition = alltrue([
      for r in values(var.roles) : r.state_access == "none" || (
        r.state_keys != null && try(length(r.state_keys) > 0 && alltrue([for k in r.state_keys : !startswith(k, "/")]), false)
      )
    ])
    error_message = "Roles with state_access \"read\" or \"write\" need state_keys (e.g. [\"network/terraform.tfstate\"]); keys must not start with '/'."
  }

  validation {
    condition     = alltrue([for r in values(var.roles) : r.state_lock || r.state_access == "read"])
    error_message = "state_lock = false only applies to state_access = \"read\": \"write\" roles always take the lock."
  }

  validation {
    condition     = alltrue([for r in values(var.roles) : r.max_session_duration >= 900 && r.max_session_duration <= 43200])
    error_message = "max_session_duration must be between 900 and 43200 seconds."
  }

  validation {
    condition     = alltrue([for r in values(var.roles) : r.audiences == null || try(length(r.audiences) > 0, false)])
    error_message = "A role's audiences, when set, must not be empty."
  }
}

variable "tags" {
  description = "Tags for every resource the module creates."
  type        = map(string)
  default     = {}
}
