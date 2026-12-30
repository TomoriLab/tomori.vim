# Delivery runbook

This runbook is for maintainers who publish tomori.vim releases and the installer at `https://neovim.tomori.dev/install.sh`. To prepare and sign a tag, follow [Publish a release](../README.md#publish-a-release) first.

**Status:** the workflows have not run on GitHub, and the website is not live. Local tests cover the scripts with stand-ins; they do not cover hosted runners, environments or Pages. The GitHub settings below also still need to be checked in the repository.

## What runs

| Workflow | Starts on | Result |
| --- | --- | --- |
| [CI](../.github/workflows/ci.yml) | Pull requests, branch pushes, by hand | Runs `make test`, builds the installer and stores it as a workflow artifact |
| [Release](../.github/workflows/release.yml) | By hand, on a signed `v*` tag | Verifies the tag, runs CI, then publishes or deploys only what was selected |

Pushing a tag does not start a release. Without options, the release workflow only verifies and builds.

The scripts are grouped by purpose: `scripts/installer` builds the single file, `scripts/ci` holds workflow steps, `scripts/release` verifies and publishes, and `scripts/deploy` assembles the website.

## Set up GitHub once

1. **Workflow files.** Merge them into the default branch; GitHub needs `release.yml` there before it can be started by hand. The release tag must contain them too.
2. **Signers.** Create the repository **variable** `TOMORI_ALLOWED_SIGNERS`, not a secret. It holds public keys in the allowed signers format, one per line:

   ```text
   SIGNER_NAME namespaces="git" KEY_TYPE PUBLIC_KEY
   ```

   To load it from a file kept outside the checkout:

   ```sh
   gh variable set TOMORI_ALLOWED_SIGNERS < path/to/allowed_signers
   ```

   Never put a private key in the variable, a secret or the repository. Tags are signed on the maintainer's computer. Anyone who can change this variable can change which signatures the workflow trusts, so limit who can administer the repository.
3. **Tags.** Add a tag ruleset for `v*` that restricts creation to release maintainers and blocks updates and deletions.
4. **Environments.** Create `release` and `github-pages` before the first run. For each, add required reviewers and allow deployments only from `v*` tags. If an environment does not exist, GitHub creates it without protection. The workflow cannot detect missing reviewers.
5. **Website.** In the Pages settings, choose **GitHub Actions** as the source and set `neovim.tomori.dev` as the custom domain. Point the domain's DNS record to the organization's Pages host and enable HTTPS. The `CNAME` file in the site does not replace this setting.

## Release

Replace `vX.Y.Z` with the pushed tag. To verify and build without publishing:

```sh
gh workflow run release.yml --ref vX.Y.Z
```

To publish a stable release and deploy the website:

```sh
gh workflow run release.yml --ref vX.Y.Z -f publish_release=true -f deploy_pages=true
```

For a preview or snapshot, use only `-f publish_release=true`. It becomes a GitHub prerelease. The website serves stable releases only, so the workflow stops early if `deploy_pages` is also selected.

Before approving each environment, check the tag, commit and channel in the `verify` job and that the `checks` job passed. The workflow refuses:

- a branch, an unsigned or lightweight tag, or a signature from an unlisted key
- a tag that differs from `lua/tomori/VERSION` or belongs to no release channel
- a stable tag when the repository has a newer stable tag
- a tag that changed after verification
- a deployment whose `install.sh` differs from the published release

## Check the result

After a deployment, in an empty directory outside the checkout, so that its own `install.sh` is not overwritten:

```sh
curl -fLO https://neovim.tomori.dev/install.sh &&
curl -fLO https://neovim.tomori.dev/install.sh.sha256 &&
sha256sum -c install.sh.sha256 &&
sh install.sh --verify &&
gh release download vX.Y.Z --repo TomoriLab/tomori.vim --pattern install.sh --dir release &&
cmp install.sh release/install.sh
```

This shows that the website and the release serve the same undamaged file. It does not prove who published it, because the checksums are not signed.

## Recover

- **Publishing succeeded but the deployment failed:** start the workflow again on the same tag with only `-f deploy_pages=true`. An existing release is never overwritten, so selecting `publish_release` again fails.
- **A published release is faulty:** publish a higher version. Do not move the tag or replace the release files. An older stable tag cannot be deployed again.
- **The signing key may be compromised:** remove it from `TOMORI_ALLOWED_SIGNERS`, stop approving runs and tell users to remove it from their own `allowed_signers` file. Changing the variable does not affect users' files.

## Build locally

```sh
make web-installer
sh dist/install.sh --verify
```

This writes `dist/install.sh` and `dist/install.sh.sha256` without using the network. A local build is for testing; the release workflow builds its own copy.
