# NVIM is avoided because Neovim sets it to a socket path in its own terminals.
NVIM_BIN ?= nvim
SHELLCHECK ?= shellcheck
export NVIM_BIN SHELLCHECK

.PHONY: test lint semver integration installer dependencies update features \
  web-installer test-web-installer delivery integrity toolchain activation agent-setup

test: lint semver integration installer dependencies toolchain activation agent-setup \
  integrity update features test-web-installer delivery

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
