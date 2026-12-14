# terraform-state-setup

A Terraform module that gives an AWS account a secure home for Terraform
state and lets your CI/CD system use it without long-lived keys:

- an **S3 state bucket** with versioning, encryption, no public access, TLS
  only, and S3's native state locking (no DynamoDB table);
- an **OIDC identity provider** for your CI/CD system (GitHub Actions by
  default; GitLab, HCP Terraform or any other OIDC issuer);
- **IAM roles** that only tokens from the repositories, branches or
  environments you name can assume, each limited to the state files it
  needs.

It's built for two situations: starting a new AWS account on a secure
footing, and moving off HCP Terraform (Terraform Cloud) onto plain S3
state and your own CI.

Run it once per AWS account. After a one-time bootstrap from a laptop, the
configuration that calls the module keeps itself up to date from CI.

## Contents

- [What it creates](#what-it-creates)
- [Quick start](#quick-start)
- [Bootstrap: local state first, then S3](#bootstrap-local-state-first-then-s3)
- [Using the roles from CI](#using-the-roles-from-ci)
- [Other OIDC providers](#other-oidc-providers)
- [Moving off HCP Terraform](#moving-off-hcp-terraform)
- [Adopting resources you created by hand](#adopting-resources-you-created-by-hand)
- [Security notes](#security-notes)
- [Inputs](#inputs)
- [Outputs](#outputs)
- [Releases](#releases)

## What it creates

| Resource | Settings |
|---|---|
| S3 bucket | Versioning on; `BucketOwnerEnforced` (ACLs off); all four public access blocks; default encryption SSE-S3, or SSE-KMS with a key you pass or one the module creates (rotation on, bucket keys on); `prevent_destroy` |
| Bucket policy | Denies non-TLS requests and TLS below 1.2; with KMS, denies uploads that ask for another kind of encryption |
| Lifecycle | Aborts incomplete uploads after 7 days; expires earlier state versions after 90 days while keeping the 10 most recent (both configurable) |
| OIDC provider | One per issuer URL, or an existing one looked up by URL |
| IAM roles | One per entry in `roles`, under the `/terraform/` path, trusting only matching `aud` and `sub` claims |

Requirements: Terraform 1.9 or later for the module, 1.11 or later for the
configurations whose state uses `use_lockfile`; AWS provider 6.0 or later.

## Quick start

```hcl
module "state" {
  # A signed release tarball, pinned by checksum (see RELEASING.md for how to
  # verify it). Or use git: "git::https://github.com/toilops/terraform-state-setup.git?ref=v0.1.0"
  source = "https://github.com/toilops/terraform-state-setup/releases/download/v0.1.0/terraform-state-setup_0.1.0.tar.gz?checksum=sha256:<sha256>"

  bucket_name = "acme-terraform-state-111122223333"

  roles = {
    # Read-only: plan on pull requests.
    network-plan = {
      subjects            = ["repo:acme/infrastructure:environment:network-plan"]
      state_keys          = ["network/terraform.tfstate"]
      managed_policy_arns = ["arn:aws:iam::aws:policy/ReadOnlyAccess"]
    }
    # Read-write: apply on main.
    network-apply = {
      subjects            = ["repo:acme/infrastructure:environment:network-apply"]
      state_access        = "write"
      state_keys          = ["network/terraform.tfstate"]
      managed_policy_arns = ["arn:aws:iam::aws:policy/job-function/NetworkAdministrator"]
    }
  }
}
```

Then, in the `network` configuration:

```hcl
terraform {
  backend "s3" {
    bucket       = "acme-terraform-state-111122223333"
    key          = "network/terraform.tfstate"
    region       = "us-east-2"
    encrypt      = true
    use_lockfile = true
  }
}
```

`examples/github-actions` is a complete, self-managing setup;
`examples/gitlab-ci` shows another issuer and a KMS key.

## Bootstrap: local state first, then S3

The configuration that creates the bucket can't keep its state in that
bucket until the bucket exists. So the first apply uses local state, and the
state moves into S3 right after.

1. **Write the configuration** that calls this module, with the S3 backend
   block it will end up with (key e.g. `state-setup/terraform.tfstate`).
   Give it a pair of roles with `setup_access = "read"` and
   `setup_access = "admin"` so CI can manage it later (see
   `examples/github-actions`).

2. **Use local state for the first run.** Add a file the repository ignores
   (`*_override.tf` is in Terraform's standard `.gitignore`):

   ```sh
   cat > backend_override.tf <<'HCL'
   terraform {
     backend "local" {}
   }
   HCL
   ```

3. **Apply with administrator credentials** for the target account (for
   example an IAM Identity Center session):

   ```sh
   terraform init
   terraform apply
   ```

4. **Move the state into the new bucket:**

   ```sh
   rm backend_override.tf
   terraform init -migrate-state      # answer "yes" to copy the local state
   terraform plan                     # should show no changes
   rm terraform.tfstate terraform.tfstate.backup
   ```

   The local state file can hold sensitive values, so delete it once the
   plan is clean rather than keeping it around.

5. **Hand over to CI.** Store each role ARN (`terraform output role_arns`)
   where the matching CI job can read it, for example as an `AWS_ROLE_ARN`
   secret on each GitHub environment. From now on, changes go through pull
   requests.

## Using the roles from CI

### GitHub Actions

Use [environments](https://docs.github.com/actions/deployment/targeting-different-environments)
and environment subjects (`repo:<owner>/<repo>:environment:<name>`, or
`repo:<owner>@<owner_id>/<repo>@<repo_id>:environment:<name>` in the
immutable format, see below). A
subject can only be produced by a job that runs in that environment, so
environment protection rules (required reviewers, allowed branches) also
protect the role. A typical split:

| Environment | Role | Protection |
|---|---|---|
| `<name>-plan` | `state_access = "read"`, read-only permissions | any branch |
| `<name>-apply` | `state_access = "write"`, write permissions | `main` only, required reviewer |

```yaml
jobs:
  plan:
    runs-on: ubuntu-latest
    environment: network-plan
    permissions:
      contents: read
      id-token: write   # lets the job request an OIDC token
    steps:
      - uses: actions/checkout@v6
        with:
          persist-credentials: false
      # Install Terraform here, before any credentials exist.
      - uses: aws-actions/configure-aws-credentials@v6   # pin to a commit SHA
        with:
          role-to-assume: ${{ secrets.AWS_ROLE_ARN }}
          role-session-name: gha-${{ github.run_id }}
          role-duration-seconds: 900
          aws-region: us-east-2
      - run: terraform init -input=false && terraform plan -input=false
```

Pin every action to a full commit SHA, and put credentials last: anything
that runs in the same job before Terraform could otherwise tamper with it.

#### Which subject format your repository uses

GitHub has two formats for the `sub` claim, and a subject in the wrong one
never matches: `configure-aws-credentials` fails with `Not authorized to
perform sts:AssumeRoleWithWebIdentity`.

| Format | `sub` | Used by |
|---|---|---|
| Classic | `repo:acme/infra:environment:prod` | repositories created before 2026-07-15 that haven't opted in |
| Immutable | `repo:acme@1234567/infra@890123456:environment:prod` | repositories created, renamed or transferred after 2026-07-15, and any repository or organization that [opted in](https://github.blog/changelog/2026-04-23-immutable-subject-claims-for-github-actions-oidc-tokens) |

The immutable format appends the owner's and the repository's numeric IDs
(`gh api repos/<owner>/<repo> --jq '.owner.id, .id'`), so a renamed or
re-created owner or repository can't match. Check which one a repository
gets by printing the token's `sub` in a workflow, or with GitHub's preview
endpoint for the OIDC subject. If you opt a repository in later, update the
subjects first: the classic ones stop matching at once.

Other GitHub subject forms work too, such as
`repo:<owner>/<repo>:ref:refs/heads/main` or
`repo:<owner>/<repo>:pull_request`. Add `conditions` on other claims
(`repository_owner_id`, `job_workflow_ref`, ...) to tighten them further.
AWS STS only evaluates the claims it
[lists for GitHub](https://docs.aws.amazon.com/IAM/latest/UserGuide/reference_policies_iam-condition-keys.html)
(`repository_owner_id`, `repository_id`, `environment`, `ref`,
`job_workflow_ref`, `actor_id`, ...); a condition on any other claim never
matches, so the role can't be assumed at all.

A GitHub subject with a wildcard must name its owner literally
(`repo:acme/*` or `repo:acme@1234567/*`, not `repo:*`, `repo:acme*/infra` or
`repo:acme@*/infra`), because a wildcard in
the owner matches repositories anyone can create. The module refuses such
subjects unless the role also has a `StringEquals` condition on
`repository_owner_id` or `repository_id`.

## Other OIDC providers

Set `oidc_provider` to the issuer, and write `subjects` in that issuer's
format. The claim keys in the trust policy are derived from the URL.

| CI/CD system | `url` | `audiences` | Subject example |
|---|---|---|---|
| GitHub Actions (default) | `https://token.actions.githubusercontent.com` | `sts.amazonaws.com` | `repo:acme/infra:environment:prod` |
| GitHub Enterprise Cloud with a custom issuer | `https://token.actions.githubusercontent.com/<enterprise>` | `sts.amazonaws.com` | as above |
| GitLab.com | `https://gitlab.com` | the `aud` your `id_tokens` request | `project_path:acme/infra:ref_type:branch:ref:main` |
| HCP Terraform | `https://app.terraform.io` | `aws.workload.identity` | `organization:acme:project:Default:workspace:prod:run_phase:*` |
| Buildkite | `https://agent.buildkite.com` | `sts.amazonaws.com` | `organization:acme:pipeline:infra:ref:refs/heads/main:commit:*:step:*` |
| CircleCI | `https://oidc.circleci.com/org/<org-id>` | `<org-id>` | `org/<org-id>/project/<project-id>/user/*` |

Check your provider's documentation for the exact claims. Only one provider
can exist per URL in an account: if one already exists (made by hand or by
another stack), set `create = false` and the module looks it up.

```hcl
oidc_provider = {
  url       = "https://gitlab.com"
  audiences = ["https://gitlab.com"]
}
```

Set `oidc_provider = null` to create only the bucket.

## Moving off HCP Terraform

For each HCP Terraform workspace:

1. Add a pair of roles for it in this module (plan and apply), with a
   `state_keys` entry such as `app/terraform.tfstate` and the permissions the
   workspace's AWS credentials had.
2. Copy its state out while the `cloud` block is still in place:

   ```sh
   terraform init
   terraform state pull > hcp.tfstate
   ```

3. Replace the `cloud` block with the S3 `backend` block, then:

   ```sh
   terraform init -reconfigure
   terraform state push hcp.tfstate
   terraform plan                 # should show no changes
   rm hcp.tfstate
   ```

4. Move the workspace's variables and environment variables (provider
   tokens, sensitive Terraform variables) into your CI system's secrets, and
   rotate anything that was stored in HCP Terraform if you are leaving
   because of a security concern.
5. Lock or delete the HCP workspace so nobody applies there by mistake.

## Adopting resources you created by hand

If the bucket or OIDC provider already exists (say you made the state bucket
by hand to get started), import it before the first apply instead of
recreating it:

```sh
terraform import 'module.state.aws_s3_bucket.state' <bucket-name>
terraform import 'module.state.aws_iam_openid_connect_provider.this[0]' \
  arn:aws:iam::<account-id>:oidc-provider/token.actions.githubusercontent.com
```

The bucket's sub-resources (versioning, encryption, public access block,
policy, ...) are simply written over with the module's settings. Roles made
by hand can be imported the same way
(`'module.state.aws_iam_role.this["<key>"]'`), but only if their path matches
`iam_path`; otherwise delete them after the module's roles are in place.

## Security notes

- **Subjects are the security boundary.** A role trusts whatever its
  subjects match. The module refuses subjects that are only wildcards or
  start with one, and GitHub subjects with a wildcard in the owner, but
  `repo:acme/*` still lets every repository in `acme` in. Prefer
  environment subjects with protection rules, and pin
  `repository_owner_id` so a renamed or deleted organization's name can't
  be reused against you.
- **`setup_access = "admin"` is administrator-equivalent.** It can edit any
  role under `iam_path`, including its own, so whoever can run a job with it
  can grant themselves any permission. Only give it to a job that needs a
  reviewer's approval and can only run from your default branch. Its policy
  has no `s3:DeleteBucket` and no object access, but that is not a boundary:
  it can rewrite the bucket policy to grant itself object access, or set a
  lifecycle rule that expires every state version.
- **Read roles take the lock.** `terraform plan` locks state, so read roles
  can write and delete `<key>.tflock` objects, but never the state itself.
  Deleting is unconditional, so a plan job could also remove the lock an
  apply is holding and let two runs write state at once. If plan jobs are
  less protected than apply jobs (for example, any branch can run them), set
  `state_lock = false` on their roles and run `terraform plan -lock=false`.
- **State files contain secrets** (anything a provider returns). Keep
  `state_keys` as narrow as the job needs. There is no default, so every
  role with state access names its keys; `["*"]` grants every state in the
  bucket.
- **KMS use is scoped to the bucket.** With SSE-KMS, roles may use the key
  only through S3 and only for this bucket (`kms:ViaService` and the
  `aws:s3:arn` encryption context), so a shared `kms_key_arn` doesn't open
  anything else encrypted under it. The bucket policy also refuses uploads
  that name a different KMS key; give the backend the key by ARN, as
  `backend_config` does.
- **The bucket can't be destroyed by Terraform** (`prevent_destroy`). To
  remove it, take it out of the module's state or edit the module, then empty
  every object version.

## Inputs

| Name | Type | Default | Description |
|---|---|---|---|
| `bucket_name` | `string` | (required) | Globally unique bucket name. |
| `kms_key_arn` | `string` | `null` | Existing KMS key for SSE-KMS. |
| `create_kms_key` | `bool` | `false` | Create a KMS key (rotation on). Ignored if `kms_key_arn` is set. |
| `kms_key_deletion_window_in_days` | `number` | `30` | Waiting period for a key the module created. |
| `noncurrent_version_retention_days` | `number` | `90` | Days to keep earlier state versions; `null` keeps them forever. |
| `noncurrent_versions_to_keep` | `number` | `10` | Earlier versions per object kept regardless of age. |
| `access_log_bucket` | `string` | `null` | Existing bucket for S3 server access logs. |
| `access_log_prefix` | `string` | `"s3-access/<bucket>/"` | Prefix for access logs. |
| `oidc_provider` | `object` | GitHub Actions | `{ url, audiences, thumbprints, create }`; `null` for none. |
| `iam_path` | `string` | `"/terraform/"` | IAM path for the roles. |
| `role_name_prefix` | `string` | `""` | Prefix for role names. |
| `roles` | `map(object)` | `{}` | Roles keyed by name; see below. |
| `tags` | `map(string)` | `{}` | Tags for every resource. |

Each entry in `roles`:

| Field | Default | Description |
|---|---|---|
| `subjects` | (required) | `sub` claim values; `*` and `?` wildcards allowed, not leading. |
| `description` | generated | Role description. |
| `audiences` | provider's | Override accepted `aud` values. |
| `conditions` | `[]` | Extra `{ test, claim, values }` conditions on token claims. |
| `state_access` | `"read"` | `"none"`, `"read"` or `"write"`. |
| `state_keys` | (required unless `state_access = "none"`) | State object keys or patterns the role may use. |
| `state_lock` | `true` | `false` stops a `read` role from writing lock files (plan with `-lock=false`). |
| `setup_access` | `"none"` | `"none"`, `"read"` or `"admin"`: manage the setup itself. |
| `managed_policy_arns` | `[]` | Managed policies to attach. |
| `inline_policies` | `{}` | Map of name to JSON policy document. |
| `max_session_duration` | `3600` | Seconds, 900 to 43200. |
| `permissions_boundary` | `null` | Permissions boundary policy ARN. |

## Outputs

| Name | Description |
|---|---|
| `bucket_name`, `bucket_arn`, `bucket_region` | The state bucket. |
| `kms_key_arn` | KMS key, or `null` for SSE-S3. |
| `oidc_provider_arn` | OIDC provider, or `null`. |
| `role_arns`, `role_names` | Maps keyed like `roles`. |
| `backend_config` | `{ bucket, region, encrypt, use_lockfile, kms_key_id }` for S3 backend blocks. |
| `setup_read_policy_json`, `setup_admin_policy_json` | The `setup_access` policies, for roles created elsewhere. |

## Releases

Each release on the GitHub releases page has the module as a tarball, a
`SHA256SUMS` file, and a cosign (Sigstore) signature of that file made by
the release workflow. [RELEASING.md](RELEASING.md) covers cutting a release,
verifying one, and pinning it by checksum.

## Development

```sh
terraform fmt -recursive
terraform init -backend=false
terraform validate
terraform test          # plan-only; needs no AWS account
```

## License

Apache 2.0. See [LICENSE](LICENSE).
