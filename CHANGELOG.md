# Changelog

All notable changes to this module are recorded here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow
[Semantic Versioning](https://semver.org/).

## [Unreleased]

### Fixed

- GitHub subjects in the immutable format
  (`repo:<owner>@<owner_id>/<repo>@<repo_id>:...`, the default for
  repositories created or renamed after 2026-07-15) with a wildcard are no
  longer refused by the owner check. The README explains both formats and
  how to tell which one a repository uses.

### Added

- S3 state bucket: versioning, SSE-S3 or SSE-KMS (existing or module-created
  key), full public access block, ACLs disabled, TLS 1.2+ only, expiry of old
  state versions, optional access logging, `prevent_destroy`.
- Pluggable OIDC identity provider (GitHub Actions by default; GitLab, HCP
  Terraform or any other issuer), created or reused.
- IAM roles for CI/CD with audience and subject checks, per-key state access
  (`read` for plan, `write` for apply, lock files included), and
  `setup_access` policies so the configuration that calls the module can
  manage itself from CI.
- `backend_config` output for S3 backends using native locking
  (`use_lockfile`).
- Plan-only tests and examples for GitHub Actions and GitLab CI.
- Release process: tag-triggered GoReleaser builds a reproducible module
  tarball and SHA256SUMS, signed keyless with cosign, plus build provenance
  (see RELEASING.md). The signing job runs no third-party actions: GoReleaser
  and cosign are downloaded and checked against pinned SHA-256 values.
- `state_keys` is required for roles with state access (no `["*"]` default).
- Subject checks: no leading wildcards, and GitHub subjects with a wildcard
  must name the owner literally unless the role pins `repository_owner_id`
  or `repository_id`.
- `state_lock` per role, to keep plan roles away from lock files.
- With SSE-KMS: role key use limited to S3 and this bucket, and uploads
  naming another KMS key refused.
