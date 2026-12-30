# tomori.vim

[한국어](README.ko.md)

tomori.vim is a Neovim setup for Linux and macOS with a dark interface, a file explorer, project file search, a plugin manager, a terminal panel for choco-pi and optional inline AI completion. It runs beside an existing Neovim configuration and does not read or change `~/.config/nvim`. The project is at an early stage.

## Preview

![Editor with the file explorer, file tabs and the Problems panel](docs/images/workbench.png)

See also the [Home screen](docs/images/home.png), [Source Control](docs/images/git.png) and [settings](docs/images/settings.png). The images are rendered from the real Neovim interface with a sample project and sample diagnostics.

## Install

tomori.vim runs on Linux and on Macs with Apple silicon. On a Mac, both the terminal and Neovim must run natively as arm64; Intel Macs and Rosetta are not supported. Neovim 0.12 or later must be available as `nvim` on `PATH`. Other tools are optional, and the installer can [set up most of them](#set-up-tools).

### From the website

The public `install.sh` is a single file that contains the whole editor. **The address below is not live yet.** Until the first release is published there, install [from a checkout](#from-a-checkout).

Download it to a temporary directory as shown. A checkout has its own, different `install.sh`, which a download there would overwrite.

```sh
dir=$(mktemp -d) && cd "$dir" &&
curl -fLO https://neovim.tomori.dev/install.sh &&
curl -fLO https://neovim.tomori.dev/install.sh.sha256 &&
sha256sum -c install.sh.sha256 &&
sh install.sh --verify
```

On macOS, replace the `sha256sum` line with `shasum -a 256 -c install.sh.sha256 &&`.

Compare the checksum with the `install.sh.sha256` attached to the same version on the [GitHub releases page](https://github.com/TomoriLab/tomori.vim/releases). If everything matches, start the installer from the same directory:

```sh
sh install.sh
```

The downloaded file accepts the same options as `./install.sh` in a checkout, plus `--verify`. See [Integrity checks](#integrity-checks) for what each check can detect.

### From a checkout

```sh
./install.sh --check
./install.sh
```

The first command checks requirements and conflicts without changing any files. The second opens setup in a terminal. Choose English or Korean, review the terms and license, then select a profile, languages and optional features. On the review screen, choose **Install** for the editor alone or **Install and set up tools** to configure missing tools too. Press `q` to cancel before installation.

The terms appear in the selected language ([English](installer/legal/TERMS.md) or [Korean](installer/legal/TERMS.ko.md)). The [license](LICENSE) is in its original English. Scroll with `PgUp`, `PgDn` or the mouse wheel. `End` takes you to the checkbox. To accept each document, press `Space` or click its checkbox, then press `Enter` to continue. `Enter` alone does not give consent.

| Profile | Languages | choco-pi panel | AI completion |
| --- | --- | --- | --- |
| `minimal` | none | no | no |
| `developer` | all | no | no |
| `agentic` (default) | all | yes | yes |

The [setup screens](docs/images/installer.png) also work with a mouse: click an option or a button at the bottom and use the wheel to scroll.

A profile only makes features available. It does not start choco-pi, turn on language servers or AI completion, or read API keys. To install without the screens:

```sh
./install.sh --dry-run --profile developer --languages python,go
./install.sh --non-interactive --accept-terms --accept-license \
  --profile developer --languages python,go
```

The language names are `python`, `c`, `cpp`, `swift`, `rust`, `go` and `typescript`; `none` selects no language. Without `--profile`, an update keeps the installed selection.

| Option | Restriction |
| --- | --- |
| `--tui`, `--check`, `--dry-run`, `--non-interactive` | Use only one. `--tui` needs a terminal. |
| `--profile NAME` | Cannot be combined with `--install-deps`. |
| `--languages LIST`, `--languages=LIST` | Works with every mode, including `--install-deps`. |
| `--accept-terms`, `--accept-license` | Only with `--non-interactive`, which needs both. Use them only after reading the documents. |
| `--install-deps` | Needs a terminal unless `--dry-run` is given. Otherwise only `--languages` can be added. |
| `--verify` | Only alone, and only for the downloaded single file. |

The installation itself uses no network or `sudo`, and `--non-interactive` never sets up tools. It copies the editor to `$XDG_DATA_HOME/tomori-vim` (by default `~/.local/share/tomori-vim`) and the launcher to `~/.local/bin/tomorivictl`. It stops if an unrelated file already has the launcher's name. If `~/.local/bin` is not on `PATH`, add it in your shell configuration.

### Set up tools

On macOS, first install [Homebrew](https://brew.sh) and put `/opt/homebrew/bin` on `PATH`, ahead of other directories that contain the same tools. The installer uses this Homebrew but never installs Homebrew itself. Do not run it with `sudo`; on a Mac it never uses `sudo` either.

```sh
./install.sh --install-deps --dry-run
./install.sh --install-deps --languages python,go
```

The first command is a preview and installs nothing. Until a suitable Neovim is installed, it cannot list the language tools.

The second command sets up what is missing in up to three stages: Neovim, Git and ripgrep; then language and keyring tools; then choco-pi. Each stage shows its plan and starts only after you type `install`. These stages use the network, and Linux system packages may need `sudo`. Without `--languages`, the installed profile decides which tools are needed; if nothing is installed, all of them are. `none` skips the language tools.

In the setup screens, choose **Install and set up tools** on the review screen, or **Set up tools** on the last one. They appear only when tools are missing, and the same prompts follow in the terminal. When started in a terminal without a mode option, `./install.sh` also offers to install Neovim if it is missing or too old. `--tui`, `--check`, `--dry-run` and `--non-interactive` never make this offer.

| Tool | Linux | macOS |
| --- | --- | --- |
| Neovim, Git, ripgrep | System package | Homebrew |
| `clangd` | System package | Not installed; comes with Xcode or its Command Line Tools |
| `gopls` | System package | Homebrew |
| `rust-analyzer` | `rustup` if it is on `PATH`, otherwise a system package | `rustup` if it is on `PATH`, otherwise Homebrew |
| `ty`, `ruff` | From the Python package index, for tomori.vim only | Homebrew |
| `typescript-language-server` | From npm with `typescript`, for tomori.vim only; needs a supported Node.js | Homebrew |
| `sourcekit-lsp` | Only through a [Swiftly](https://www.swift.org/install/linux/) installation that is already set up | Not installed; comes with Xcode or its Command Line Tools |
| choco-pi | Pinned version, if missing | Pinned version, if missing |
| Keyring tools for API keys | System packages, if the profile includes choco-pi features | Not needed; macOS includes the Keychain |

choco-pi has its own confirmation. Setup does not sign you in or change an existing `~/.choco-pi`.

On a Mac, run `xcode-select --install` yourself if `clangd` or `sourcekit-lsp` is reported missing. Homebrew may also update itself, install dependencies and upgrade packages you already have.

On Linux, system packages are supported on Debian, Ubuntu, Fedora and Arch Linux, not on their derivatives. Not every release of these distributions has every package.

Anything that cannot be set up is listed with a next step, and the command then exits with an error. Finished steps are kept.

On Linux, the tools for tomori.vim only are stored in `$XDG_DATA_HOME/tomori-vim/toolchain`, so install tomori.vim first. `tomorivictl` finds them without changes to your shell configuration, and tools already on your `PATH` come first.

At the end, if a server for a selected language is available, you can type `enable` to turn on **Language servers**. Any other answer leaves the setting unchanged. Restart open editors afterward. A language server can run code from the open project, so enable this only for projects you trust.

A packaged Neovim may be older than 0.12, and an older `nvim` earlier on `PATH` still takes precedence. The installer checks the version afterward and reports either case. You then need to correct `PATH` or install Neovim 0.12 or later yourself.

### Integrity checks

- `sha256sum -c install.sh.sha256`, or `shasum -a 256 -c install.sh.sha256` on macOS, checks the complete downloaded file.
- `sh install.sh --verify`, run on the downloaded file, checks the embedded archive and then each file in it against SHA-256 checksums. It installs nothing and needs no Neovim, network or terminal. Every normal run makes the same checks before setup starts.
- `tomorivictl doctor` compares the installed release, including its license and terms, the launcher and the update helpers with SHA-256 checksums recorded at installation. It reports changed or missing files and repairs nothing.

These checks find damaged, changed or missing files. They do not prove who made them: someone who can replace the download or the installed files can also replace their checksums. Comparing with the GitHub release helps only if that copy was not replaced too. Signed tags protect updates made with `tomorivictl update`; see [Trust a release](#trust-a-release).

## Use

```sh
tomorivictl path/to/file
```

The leader key is Space. Arguments are passed to Neovim unless the first one is a command such as `config` or `update`; `tomorivictl help` lists the commands. To open a file with one of those names, put `--` first:

```sh
tomorivictl -- config
```

The earlier form with `self`, such as `tomorivictl self update`, still works and does the same thing.

| Key | Command | Action |
| --- | --- | --- |
| `F1` or `Space p` | `:TomoriPalette` | Search and run commands |
| `Space u h` | `:TomoriHome` | Open Home |
| `Space e` | `:TomoriExplorer` | Show or hide the file explorer |
| `Ctrl-p` or `Space Space` | `:TomoriFiles` | Open a project file |
| `Space t t` | `:TomoriTerminal` | Show or hide the terminal |
| `Space x d` | `:TomoriProblems` | Show or hide problems |
| `Space g s` | `:TomoriGit` | Open Source Control |
| `Space u k` | `:TomoriHangul` | Toggle Korean Dubeolsik input in the current buffer |
| `Space ,` | `:Settings` | Change settings |
| `Space u p` | `:TomoriPlugins` | Manage plugins |
| `Space u s` | `:TomoriSecrets` | Manage API keys |
| `Space u v` | `:TomoriVersion` | Show versions and update |
| `Space a a` | `:TomoriAgent` | Show or hide choco-pi |
| `Space a i` | `:TomoriCompletion` | Control AI completion |
| `Space c f` | `:TomoriFormat` | Format a Python buffer with Ruff |

The settings screen also links to some of these tools. `tomorivictl config`, `tomorivictl plugins`, `tomorivictl secrets` and `tomorivictl ai` start the editor with the matching screen open.

Home opens when you start `tomorivictl` in a terminal without a file or other arguments. Choose an action with the arrow keys and Enter, or press `i` to start typing in an empty file. The menus and buttons along the top work with the mouse as well as the keyboard, and the layout adapts to the terminal size.

In the editor, click a file in the explorer or the `Ctrl-p` results to open it. The wheel moves the selection in those results and on the settings, plugin, API key and AI completion screens. Clicking a value in settings or AI completion changes only the draft until you press `s`; clicking a tool in settings opens it. A plugin's on/off switch saves at once and applies from the next start. On the API key screen, a click only selects a provider, and every action on a key needs the keyboard.

### Settings

On the settings screen, move with `j` and `k` and press Space to change a value. When there is room, a side pane describes the selected setting and shows its saved and default values. The buttons at the bottom do the same as these keys:

- `r` resets the draft to defaults.
- `s` saves and closes.
- `q` or Esc cancels and discards changes.

The `×` button does not close the screen while there are unsaved changes. `:q` closes it and keeps them in memory until you reopen settings; they are lost when Neovim exits.

Settings are stored in `$XDG_CONFIG_HOME/tomori-vim/settings.json` (by default under `~/.config`). If that file is invalid, the editor starts with defaults, leaves the file as it is and refuses to save over it.

### File explorer

In the explorer, Enter opens a file or folder, `a` creates a file, `A` creates a folder, `r` renames and `m` moves within the project. `d` asks before moving an item to the desktop trash, and `u` restores the last item trashed in this session. `.` shows or hides dotfiles, and `?` lists all keys.

On macOS, trashed items go to an XDG trash directory, normally `~/.local/share/Trash`, not to the Finder Trash. Use `u` to restore the last one before you close the editor.

### Terminal and problems

The terminal and the problem list share a panel at the bottom. Click a tab or press Tab in Normal mode to switch between them, and press `q` to hide the panel. While typing in the terminal, press `Ctrl-\ Ctrl-n` first to return to Normal mode. Hiding the panel keeps the shell running.

Problems lists the diagnostics that Neovim has loaded, such as those from language servers. It does not scan the whole project. Press Enter or click an entry to go to it.

### Korean input

Press `Space u k` or run `:TomoriHangul` to turn on Neovim’s built-in Korean Dubeolsik input for the current buffer only. The status line shows **한** while it is active. After the first toggle, you can also switch it on and off in Insert mode with `Ctrl-^` (`Ctrl+Shift+6`).

When a key sequence has more than one possible reading, Neovim may pause briefly for the next key. This feature never switches input globally or changes your system input method.

### Source Control

Source Control shows the changed files of the Git repository and needs `git`. Open it with `Space g s` or **View > Source Control**. In a terminal at least 76 columns wide, the file list and the diff are side by side. In a narrower one, Enter shows the diff and Esc returns to the list.

Press `s` to stage a file, `u` to unstage it, `o` to open it, `r` to reload and `q` to close.

### Plugins

The plugin manager uses Neovim's built-in `vim.pack` and needs `git`. Press `a` and enter an `https://` URL or the path of a local Git repository, then an optional branch, tag, commit or version range. A new plugin stays off until you press Space to enable it from the next start, or `l` to load it now. `u` fetches updates for review: `:write` applies them and `:quit` cancels. `x` permanently deletes the plugin after confirmation.

The network is used only after you confirm an install, update or restore, never at startup. Plugins run with your permissions, so add only sources you trust. Enabled plugins are listed in `plugins.json` and installed versions in `nvim-pack-lock.json`, both beside `settings.json`.

## API keys

`:TomoriSecrets` stores, replaces and deletes OpenAI and Anthropic API keys in the credential store of your system. Keys are typed into a system dialog, not into Neovim.

- **Linux** uses the system keyring, such as GNOME Keyring or a compatible KWallet. It needs a running Secret Service and `gdbus`, `secret-tool` and `timeout` in `/usr/bin`. The password window comes from `zenity` or `kdialog`. Without either program or a graphical session, the screen shows a `secret-tool` command to run in another terminal.
- **macOS** uses your default Keychain, where the items have the service name `tomori.vim`. It needs no extra tools, but a graphical session for the dialog, which hides what you type. There is no terminal alternative.

If the store is locked, press `u` on the API key screen to unlock it. On macOS, the system then asks for the Keychain password; AI completion never opens that prompt and cannot use a stored key until you unlock the Keychain.

Keys are not written to configuration files, and there is no plaintext fallback. While the keyring or Keychain is unlocked, other programs running as your user may be able to read them. Storing a key there does not isolate it from those programs.

## AI completion

AI completion uses your **choco-pi login** by default. If you're already signed in, there's no need to enter another API key in tomori.vim. Suggestions start off in each editor session.

1. Open a file in a project and press `Space a i` or run `:TomoriCompletion` to open [completion settings](docs/images/completion.png). If no models appear, use `/login` in choco-pi, then press `r` in the settings to refresh.
2. The saved choco-pi default is selected if available. To use another model, press `Enter` on **Provider** or **Model ID**. Filter with `/` and select with `Enter` or a click. This does not change choco-pi's own default.
3. Under **Suggestions**, choose `manual` or `auto`, then press `s` to apply. Press `q` to discard changes or run `:TomoriCompletion off` to stop suggestions for the current project.

To use a separate API key instead, switch **Account** to the API key option. Use the OpenAI or Anthropic key stored with `:TomoriSecrets` and enter a model ID for that provider. Login errors never switch you to another credential automatically.

In Insert mode, `Alt-Enter` (or `Ctrl-g Enter`) requests a suggestion. `auto` also requests one when you pause while typing. `Tab` accepts the suggestion unless a completion menu or snippet is using that key; `Alt-Enter` also accepts it, and `Ctrl-]` dismisses it. After a failure, `auto` pauses until you request a suggestion yourself.

**Privacy and cost.** Each request sends up to 6,000 bytes before the cursor, 2,000 bytes after it and the file type to the chosen provider, which may bill you. The choice applies to one project and ends when Neovim exits. Files outside the project, common credential files and text that looks like a secret are refused. That check can miss secrets, so leave completion off in sensitive projects. It does not work when the project is your home directory or `/`.

Listing models sends no editor content. A separate process uses choco-pi's model settings and saved login without giving Neovim the credentials. The SDK may refresh the login when requesting a suggestion. It does not load chat history, project instructions, agent tools or extensions. The separate API key option uses the system keyring or the macOS Keychain.

## Optional tools

The installer can [set up most of these tools](#set-up-tools) after you confirm. You can also install them yourself and make them available on `PATH`.

- `choco-pi` starts when you open the terminal panel, list completion models or request a suggestion.
- `git` provides Source Control, installs and updates plugins, and downloads tomori.vim updates.
- `ruff` formats Python on request. **Format Python on save** is off by default.
- `rg` (ripgrep) lists project files. Without it, the editor scans directories itself and does not apply `.gitignore`.
- Language servers are off unless you enable them during tool setup or in settings. After a restart, the editor uses any of these it finds for the installed languages: `ty`, `clangd`, `sourcekit-lsp`, `rust-analyzer`, `gopls` and `typescript-language-server`. A language server can run code from the open project, such as build scripts, so enable this only for projects you trust.

Tree-sitter highlighting is used when Neovim already has a parser and highlight queries for the language. Other files use Neovim's regular syntax highlighting.

## Versions

```sh
tomorivictl --version
tomorivictl version --json
```

Both commands show the installed release, which the next start uses. An editor that is already open keeps the release it started with, so the two can differ after an update. `:TomoriVersion` (`Space u v`, or `v` on the settings screen) shows both, without using the network.

- The **version**, such as `0.1.0`, comes from `lua/tomori/VERSION`.
- The **build** is a 12-digit hash of the installed files and profile. Two installations of one version can have different builds.
- The **commit** is the Git commit of the release. It is recorded only by `tomorivictl update`, not by `install.sh`.

An editor started directly from a checkout shows `source checkout` instead of a build and cannot update itself.

## Update and roll back

If `tomorivictl self help` does not list `channel`, the launcher predates the commands below and opens `update` as a file. Run `./install.sh` once from a newer checkout to replace it. This works offline, keeps your profile and asks you to accept the terms and license. You can also keep updating this way.

```sh
tomorivictl update --check
tomorivictl update
```

`--check` reads only the list of release tags and installs nothing. It does not verify signatures. Without it, the command shows the version, commit and source, then waits for `y` before downloading. In the editor, `:TomoriUpdate` checks at once; press `u` on its screen to review and confirm the installation. Restart open editors afterward.

Tomori never checks for updates on its own. These commands contact only `https://github.com/TomoriLab/tomori.vim.git`, and they ignore your Git configuration and proxy settings.

| Option | Effect |
| --- | --- |
| `--channel NAME` | Use this [release channel](#release-channels) for one run |
| `--stage NAME` | Use this [preview stage](#preview-stages) for one run |
| `--version 0.2.0` | Select one exact version from any channel; cannot be combined with `--channel` or `--stage` |
| `--commit ID` | Stop unless the release is this full commit ID |
| `--yes` | Skip the question, but not the signature check |
| `--json` | Print one JSON object; needs `--check` or `--yes` |
| `--source DIRECTORY` | Use a local Git repository instead of GitHub |

The JSON `status` is `available`, `current`, `ahead`, `no-releases` or, after an installation, `updated`. On the preview channel, the object also contains `stage`. A successful check exits with 0 even when an update is available.

### Release channels

A channel decides which releases an update considers. Each one includes everything in the channel above it:

| Channel | Adds | Example tag |
| --- | --- | --- |
| `stable` (default) | Final releases | `v0.3.0` |
| `preview` | Prereleases whose first label is `alpha`, `beta`, `preview` or `rc` | `v0.3.0-preview.10` |
| `snapshot` | Prereleases whose first label is `snapshot` | `v0.4.0-snapshot.20261230.1` |

```sh
tomorivictl channel
tomorivictl channel set preview
tomorivictl update --channel snapshot --check
```

The first command prints the saved channel, and `channel set` changes it for later updates. Both accept `--json`, and neither uses the network. `update --channel` applies to that run only and leaves the saved channel alone. In the editor, press `h` in `:TomoriVersion` to choose the saved channel. This does not look for releases, so check for updates again afterward.

#### Preview stages

On the preview channel, a stage sets the least mature prerelease that an update considers. Final releases are always included, and snapshots never are.

| Stage | Prereleases considered |
| --- | --- |
| `alpha` (default) | `alpha`, `beta`, `rc` and `preview` |
| `beta` | `beta` and `rc` |
| `rc` | `rc` |

```sh
tomorivictl channel set preview beta
tomorivictl update --channel preview --stage rc --check
```

The first command saves the stage with the channel; the second applies to one run only. Without a stage, `channel set preview` and `update --channel preview` use `alpha`, whatever stage was saved. `--stage` without `--channel` works only when the saved channel is `preview`. The other channels have no stage.

`tomorivictl channel` prints only `preview`; `tomorivictl status` and `tomorivictl channel --json` also show the stage. In `:TomoriVersion`, choosing `preview` opens a second list for the stage, and cancelling it keeps the saved setting.

The channel name `beta` is an older alias for `preview`, not the beta stage: `channel set beta` selects `preview` with the `alpha` stage. For beta releases and later, use `channel set preview beta`.

#### Version order

An update selects the highest version in the channel and stage by [Semantic Versioning](https://semver.org/) order, not by date: `0.4.0-rc.1`, then `0.4.0-snapshot.20261230.1`, then `0.4.0`. It never installs an older version. If you change to a channel or stage whose highest release is older than the installed version, the status is `ahead` and nothing changes until a higher matching release exists.

Snapshots are fixed release tags, not the latest state of a branch, and need a trusted signature like any other release. The channel and stage are saved in `$XDG_CONFIG_HOME/tomori-vim/update-channel`; reinstalling and rolling back keep them. If the file is invalid, correct or delete it; without it, the channel is `stable`.

### Trust a release

GitHub updates require Git 2.34 or later and GnuPG (`gpg`) on `PATH`. Tool setup does not install GnuPG. Get the publisher’s ASCII-armored OpenPGP public key and verify its full fingerprint through an independent channel. Save the verified public key in `$XDG_CONFIG_HOME/tomori-vim/release-keys.asc` (default: `~/.config/tomori-vim/release-keys.asc`).

Only keys in this file can authorize an update. The updater does not use your personal keyring or accept SSH signatures. **Without a trusted key and a matching GPG-signed tag, installation stops even with `--yes`.**

`--source` works offline and does not check signatures, because naming the directory means you trust it. The repository must contain a release tag:

```sh
tomorivictl update --source path/to/tomori.vim
```

### Roll back

```sh
tomorivictl status
tomorivictl doctor
tomorivictl rollback
```

A failed update leaves the previous release active. `tomorivictl rollback` switches to the previous release, including its profile and languages; running it again switches back. It does not change settings, the release channel, plugins, API keys, trusted signers or the `tomorivictl` command itself.

## Current limits

- Only Linux and macOS are supported. macOS requires Apple silicon without Rosetta.
- Automated tests use stand-ins for Homebrew, the Keychain, choco-pi and AI providers. They do not show that the real services work on your Mac.
- The login option lists models recognized locally by the standalone choco-pi SDK. Extension-only providers may be absent. Listing a model does not verify account access or remaining quota.
- There is no uninstall command, and updates are never automatic.

## Develop

```sh
make test
```

`make test` runs on GNU/Linux. The tests need ShellCheck, Git, GNU coreutils, findutils, sed, tar and gzip, and Neovim 0.12. They install into temporary directories and use stand-ins for choco-pi, Ruff, Homebrew and the system credential stores, so they need no network or API key. `sh tests/features.sh NAME` runs one file from `tests/features`. To test another Neovim binary, run `make test NVIM_BIN=/path/to/nvim`.

On an Apple silicon Mac, run `make macos` from a terminal that does not use Rosetta. It needs Neovim 0.12 and Git, but no GNU tools. It tests installation, updates and rollback in a sandbox without network access, and tool setup and Keychain access with stand-ins. One Keychain test compiles a small program and is skipped without the Xcode Command Line Tools. `make macos` does not replace `make test`.

On GNU/Linux, `make web-installer` builds the public single file as `dist/install.sh`, with `dist/install.sh.sha256`, from the checkout without using the network.

### Publish a release

1. Set `lua/tomori/VERSION` to the new version without a `v`, such as `0.2.0` or `0.2.0-rc.1`. Build metadata (`+...`) is not accepted. The first prerelease label, in lowercase, determines the [channel](#release-channels) and [preview stage](#preview-stages); a version with any other label can be selected only with `--version`.
2. Run `make test` on GNU/Linux and commit the change.
3. Create an annotated tag with the same version and sign it with GPG:

   ```sh
   git -c gpg.format=openpgp tag -s v0.2.0 -m 'tomori.vim 0.2.0'
   ```

4. Test it from an older installation with `tomorivictl update --version 0.2.0 --source path/to/tomori.vim`. This does not test the signature.
5. Push the commit and the tag. Never move a published tag; release a new version instead.
6. Start the release workflow by hand on that tag. Pushing a tag publishes nothing. The [delivery runbook](docs/delivery.md) covers the required GitHub settings, the workflow and the website.

Publish the signing key's public half where users can confirm it independently of this repository. Keep the private key out of the repository.

## License

tomori.vim is licensed under the [Apache License 2.0](LICENSE). The [terms of use](installer/legal/TERMS.md) add no restrictions to it. Neither grants rights to third-party names, trademarks, characters or artwork, or covers plugins, tools and services that you add; those have their own terms.
