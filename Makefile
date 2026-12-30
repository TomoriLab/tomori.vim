# NVIM is avoided because Neovim sets it to a socket path in its own terminals.
NVIM_BIN ?= nvim
SHELLCHECK ?= shellcheck
# A built dist/install.sh that "make macos" tests in addition to the checkout.
INSTALLER ?=
export NVIM_BIN SHELLCHECK INSTALLER

.PHONY: test lint semver integration installer dependencies update features \
  web-installer test-web-installer delivery integrity toolchain activation agent-setup \
  macos macos-dependencies macos-toolchain keychain

test: lint semver integration installer dependencies toolchain activation agent-setup \
  integrity update features test-web-installer delivery macos-dependencies \
  macos-toolchain keychain

lint:
	sh tests/lint.sh

semver:
	NVIM_LOG_FILE=/dev/null "$(NVIM_BIN)" --clean --headless -n -l tests/semver.lua

integration:
	sh tests/integration.sh

installer:
	sh tests/installer_tui.sh

dependencies:
	sh tests/dependencies.sh

toolchain:
	sh tests/toolchain.sh

activation:
	sh tests/activation.sh

agent-setup:
	sh tests/agent_setup.sh

integrity:
	sh tests/integrity.sh

update:
	sh tests/update.sh

features:
	sh tests/features.sh

web-installer:
	sh scripts/installer/build.sh

test-web-installer:
	sh tests/web_installer.sh

delivery:
	sh tests/delivery.sh

# The next three run on Linux too: they imitate macOS and its tools.
macos-dependencies:
	sh tests/macos_dependencies.sh

macos-toolchain:
	sh tests/macos_toolchain.sh

keychain:
	sh tests/keychain.sh

# Needs an Apple silicon Mac and a shell that does not use Rosetta.
macos: macos-dependencies macos-toolchain keychain
	sh tests/macos.sh "$$INSTALLER"
