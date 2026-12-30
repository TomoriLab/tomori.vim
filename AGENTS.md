# Working on tomori.vim

tomori.vim is a Linux Neovim distribution. Target Neovim 0.12 or later, LuaJIT and POSIX `sh`. Use Lua modules by feature and the native Neovim UI. Keep ordinary file arguments, stdin, headless mode, keyboard shortcuts and mouse input working.

## Where changes belong

- `init.lua` starts the editor. Put runtime code in `lua/tomori/<domain>/`; shared UI and action registration live in `lua/tomori/ui/`. Load optional tools on request. Do not start network clients or scan a repository on every redraw.
- `install.sh` is the checkout entry point. Put installation, language tools, consent pages and release management under `installer/`. Keep both languages in `installer/legal/` aligned with the installer. The Apache-2.0 text is in `LICENSE`.
- `bin/tomorivictl` launches and manages the isolated installation. Keep the user's standard Neovim configuration, projects and credentials outside the installer's ownership.
- Put automation in `scripts/ci/`, `scripts/installer/`, `scripts/release/` or `scripts/deploy/`. Keep `.github/workflows/` thin. Avoid new top-level files for helpers, notes and build products.
- Update both READMEs for user-visible changes. Keep release instructions in `docs/delivery.md` and previews in `docs/images/`.

## Checks

Run the affected checks first, then `make test` on the integrated changes. Run tests in temporary HOME and XDG directories. Use fake tools and local repositories; do not install system packages, contact providers or use real credentials to test changes.

- `make lint` checks shell and Lua syntax. `sh tests/features.sh NAME` runs a feature by its filename without `.lua`.
- `make installer dependencies toolchain activation agent-setup integrity` exercises installation and tool setup. Keep `--check`, `--dry-run` and unattended editor installs free of automatic downloads.
- `make web-installer` builds `dist/install.sh` and `dist/install.sh.sha256`. Do not replace the checkout's `install.sh` with this artifact. Test the generated file with `sh dist/install.sh --verify` and `make test-web-installer`.

## Changes that need special care

Require explicit confirmation before downloading tools, elevating privileges or activating language servers. Do not imply consent from navigation or an unattended flag. Never store credentials in settings, command arguments, fixtures or logs.

Keep install and rollback transactional. Preserve the last working release and user settings when setup fails. A checksum detects damage; it does not establish the publisher's identity. Keep trusted signers outside release payloads. Creating tags, publishing releases or deploying Pages requires separate authorization.
