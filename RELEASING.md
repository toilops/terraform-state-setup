# Releasing

Releases are cut by pushing a version tag. `.github/workflows/release.yml`
then:

1. runs `terraform fmt`, `validate` and `test`;
2. waits for a reviewer to approve the `release` environment;
3. runs [GoReleaser](https://goreleaser.com) (`.goreleaser.yaml`), which
   - packs the module (`*.tf`, `examples/`, README, CHANGELOG, LICENSE) into
     `terraform-state-setup_<version>.tar.gz`, files at the archive root, with
     fixed owners, modes and timestamps so the same commit always gives the
     same bytes;
   - writes `terraform-state-setup_<version>_SHA256SUMS`;
   - signs that file with [cosign](https://docs.sigstore.dev/) keyless
     signing: Sigstore issues a short-lived certificate for this workflow's
     GitHub OIDC identity, and the signature is recorded in the public Rekor
     transparency log. The bundle is
     `terraform-state-setup_<version>_SHA256SUMS.sigstore.json`;
   - publishes the GitHub release with all three files and a changelog;
4. adds a SLSA build provenance attestation for the tarball (public
   repositories only; GitHub needs Enterprise Cloud for attestations on
   private ones).

No signing keys are stored anywhere: the signature proves the file came from
`release.yml` running on a tag of this repository.

## Cutting a release

1. Move the `[Unreleased]` entries in `CHANGELOG.md` under the new version
   and merge that to `main`.
2. Tag the merge commit and push the tag:

   ```sh
   git switch main && git pull
   git tag -s v0.1.0 -m "v0.1.0"    # -a if you don't sign tags
   git push origin v0.1.0
   ```

3. Approve the run: the release job waits on the `release` environment.
   Check that the tag and commit are the ones you meant, then *Review
   deployments → Approve*. Nothing is built, signed or published before that.
4. Watch the Release workflow. Tags with a pre-release suffix
   (`v0.2.0-rc.1`) become GitHub pre-releases.

Versions follow semver: a change to a variable, output or default that can
change a caller's plan is a minor bump while the module is `0.x`, and a major
bump after `1.0`.

### Repository settings

Set these up **before the first tag**. If the `release` environment doesn't
exist when a release runs, GitHub creates it with no protection rules and
the job runs without waiting for anyone.

The `release` environment (Settings → Environments → `release`):

- **Required reviewers:** the maintainers who may approve releases, with
  *Prevent self-review* off if you are the only one.
- **Deployment branches and tags:** *Selected branches and tags*, with one
  tag rule `v*` and no branch rules, so only release tags can enter it.
- **Allow administrators to bypass:** off.

Required alongside it:

- **A tag ruleset for `v*`** that only maintainers can create, and that
  blocks updates and deletions, so a release tag can't be moved after the
  fact. This is the control the signature really rests on: the
  `environment:` line lives in the `release.yml` of the tagged commit, so
  anyone who can push a `v*` tag could tag a commit without it, and the
  signature would still verify as `release.yml@refs/tags/<tag>`.

Also recommended:

- **Code owners:** `.github/CODEOWNERS` makes the maintainers owners of
  `.github/` (workflows, Dependabot) and `.goreleaser.yaml`. In the `main`
  branch ruleset, turn on *Require a pull request* with *Require review from
  Code Owners*, so changes to what runs and what gets signed need an owner's
  approval. GitHub doesn't let authors approve their own pull requests, so a
  sole maintainer needs to be on the ruleset's bypass list.
- **Immutable releases** (Settings → General → Releases), so published assets
  can't be replaced.

## Updating the tools

The release job holds a write token and the OIDC token that signs, so it
runs no third-party actions. GoReleaser and cosign are downloaded from their
GitHub releases and checked against SHA-256 values pinned in
`.github/workflows/release.yml` (GoReleaser also in `ci.yml`). Dependabot
doesn't update these. To bump one:

1. Take the new version's checksum from its release's checksums file
   (`checksums.txt` for GoReleaser, `cosign_checksums.txt` for cosign), and
   check it against the release asset's SHA-256 digest on GitHub.
2. Change the version and `*_SHA256` values in the workflows in one pull
   request. CI's `release config` job exercises the GoReleaser pin.

## Verifying a release

Download the tarball, the checksums file and its signature bundle from the
release page, then:

```sh
V=0.1.0
cosign verify-blob \
  --bundle "terraform-state-setup_${V}_SHA256SUMS.sigstore.json" \
  --certificate-identity "https://github.com/toilops/terraform-state-setup/.github/workflows/release.yml@refs/tags/v${V}" \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com \
  "terraform-state-setup_${V}_SHA256SUMS"

sha256sum --ignore-missing -c "terraform-state-setup_${V}_SHA256SUMS"
```

`Verified OK` and `terraform-state-setup_<version>.tar.gz: OK` mean the
tarball is exactly what the release workflow built from that tag. Once the
repository is public, `gh attestation verify terraform-state-setup_${V}.tar.gz
--repo toilops/terraform-state-setup` also checks its provenance.

## Consuming a release

Point `source` at the tarball and pin its checksum. Terraform downloads the
archive, refuses it if the SHA-256 doesn't match, and unpacks it as the
module:

```hcl
module "state" {
  source = "https://github.com/toilops/terraform-state-setup/releases/download/v0.1.0/terraform-state-setup_0.1.0.tar.gz?checksum=sha256:<sha256 from the verified SHA256SUMS>"
  # ...
}
```

Verify the signature once when you adopt or bump a version; the pinned
checksum then guarantees every later `terraform init` gets the same bytes.

While the repository is private, release downloads need GitHub
authentication that Terraform's HTTP getter doesn't send, so private
consumers should use the git source pinned to the tag (or its commit)
instead:

```hcl
source = "git::https://github.com/toilops/terraform-state-setup.git?ref=v0.1.0"
```
