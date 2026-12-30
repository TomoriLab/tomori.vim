# Delivery runbook

This runbook is for maintainers who publish tomori.vim releases and the installer at `https://neovim.tomori.dev/install.sh`. To prepare and sign a tag, follow [Publish a release](../README.md#publish-a-release) first.

Before the first deployment, verify the repository settings below. A passing branch build does not verify the release tag or configure Pages.

## What runs

| Workflow | Starts on | Result |
| --- | --- | --- |
| [CI](../.github/workflows/ci.yml) | Pull requests, branch pushes, by hand | On Linux, runs `make test`, builds the installer and stores it as a workflow artifact. A macOS job on Apple silicon then tests that same artifact |
| [Release](../.github/workflows/release.yml) | By hand, on a signed `v*` tag | Verifies the tag, runs CI, then publishes or deploys only what was selected |

Pushing a tag does not start a release. Without options, the release workflow only verifies and builds.

The scripts are grouped by purpose: `scripts/installer` builds the single file, `scripts/ci` holds workflow steps, `scripts/release` verifies and publishes, and `scripts/deploy` assembles the website.

## Set up GitHub once

1. **Workflow files.** Merge them into the default branch; GitHub needs `release.yml` there before it can be started by hand. The release tag must contain them too.
2. **Signers.** Verify the full fingerprint of each authorized release key independently. Export only those OpenPGP public keys in ASCII armor. Store the export outside the checkout and load it into the repository variable `TOMORI_GPG_PUBLIC_KEYS`:

   ```sh
   gh variable set TOMORI_GPG_PUBLIC_KEYS < /path/to/release-keys.asc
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

Before approving each environment, check the tag, commit and channel in the `verify` job and that the `checks` jobs, including macOS, passed. The workflow refuses:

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

On macOS, replace the `sha256sum` line with `shasum -a 256 -c install.sh.sha256 &&`.

This shows that the website and the release serve the same undamaged file. It does not prove who published it, because the checksums are not signed.

## Recover

- **Publishing succeeded but the deployment failed:** start the workflow again on the same tag with only `-f deploy_pages=true`. An existing release is never overwritten, so selecting `publish_release` again fails.
- **A published release is faulty:** publish a higher version. Do not move the tag or replace the release files. An older stable tag cannot be deployed again.
- **The signing key may be compromised:** remove it from `TOMORI_GPG_PUBLIC_KEYS`, stop approving runs and tell users to remove it from their own `release-keys.asc` file. Changing the variable does not affect users' files.

## Build locally

```sh
make web-installer
sh dist/install.sh --verify
```

Run this on GNU/Linux. It writes `dist/install.sh` and `dist/install.sh.sha256` without using the network. A local build is for testing; the release workflow builds its own copy.

On an Apple silicon Mac, `make macos` tests the checkout but does not build the installer. To test a built file too, keep its `.sha256` file beside it and run `make macos INSTALLER=/path/to/install.sh`. The Xcode Command Line Tools are needed for the compiled Keychain test, which is otherwise skipped.

The macOS tests use stand-ins for Homebrew, the Keychain and choco-pi, in CI too. A passing run does not show that the real ones work.
