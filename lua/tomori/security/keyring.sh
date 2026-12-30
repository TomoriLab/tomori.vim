#!/bin/sh
# Linux Secret Service bridge. Key values stay inside this process and its pipes:
# they never reach Neovim, a process argument, a log, or a file.
#
# Usage: keyring.sh status|lookup|store|clear|unlock PROVIDER [zenity|kdialog]
# Exit codes: 10 dialog closed, 11 empty, 12 malformed, 13 refused by the
# current state, 14 keyring failure, 64 usage.
set -u
# A core dump could contain a key. Both dash and bash support this option.
# shellcheck disable=SC3045
ulimit -c 0 2>/dev/null || exit 14
PATH=/usr/bin:/bin
export PATH

action=${1-}
provider=${2-}
prompter=${3-}

# Only these fixed values are ever used to build an item or a query.
case $provider in
openai) name=OpenAI ;;
anthropic) name=Anthropic ;;
*) exit 64 ;;
esac
[ -n "${DBUS_SESSION_BUS_ADDRESS-}" ] || exit 14

call() {
  /usr/bin/gdbus call --session --timeout 2 "$@" 2>/dev/null
}

# Prints one state word. Neither call unlocks an item, shows a prompt, or reads
# a secret, and the ownership check keeps a stopped service from being started.
state() {
  owned=$(call --dest org.freedesktop.DBus --object-path /org/freedesktop/DBus \
    --method org.freedesktop.DBus.NameHasOwner org.freedesktop.secrets) || owned=
  case $owned in
  '(true,)') ;;
  '(false,)')
    echo stopped; return
    ;;
  *)
    echo unavailable; return
    ;;
  esac
  found=$(call --dest org.freedesktop.secrets --object-path /org/freedesktop/secrets \
    --method org.freedesktop.Secret.Service.SearchItems \
    "{'application': 'tomori.vim', 'provider': '$provider'}") || found=
  # The reply holds the unlocked items first and the locked items second.
  case $found in
  '(@ao [], @ao [])') echo missing ;;
  '(@ao [], [objectpath '*'])') echo locked ;;
  "([objectpath '"*"', '"*"'], @ao [])") echo duplicate ;;
  "([objectpath '"*"'], @ao [])") echo stored ;;
  "([objectpath '"*"'], [objectpath '"*"'])") echo locked ;;
  *) echo unavailable ;;
  esac
}

ask() {
  case $prompter in
  zenity)
    /usr/bin/timeout 300 /usr/bin/zenity --password --title="Tomori: $name API key" 2>/dev/null
    ;;
  kdialog)
    /usr/bin/timeout 300 /usr/bin/kdialog --title 'Tomori' --password "$name API key" 2>/dev/null
    ;;
  *) exit 64 ;;
  esac
}

case $action in
status)
  state
  ;;
lookup)
  # Checked again here so that a keyring locked in the meantime is not prompted for.
  [ "$(state)" = stored ] || exit 13
  exec /usr/bin/timeout 5 /usr/bin/secret-tool lookup application tomori.vim provider "$provider" 2>/dev/null
  ;;
store)
  case $(state) in
  missing | stored) ;;
  *) exit 13 ;;
  esac
  key=$(ask) || exit 10
  [ -n "$key" ] || exit 11
  # Byte order makes the range below mean printable ASCII without spaces.
  LC_ALL=C
  case $key in
  *[!!-~]*) exit 12 ;;
  esac
  # printf is a shell builtin, so the key does not appear in a process list.
  printf '%s' "$key" | /usr/bin/timeout 120 /usr/bin/secret-tool store \
    --label="Tomori $name API key" application tomori.vim provider "$provider" >/dev/null 2>&1 || exit 14
  ;;
clear)
  case $(state) in
  stored | duplicate) ;;
  *) exit 13 ;;
  esac
  /usr/bin/timeout 30 /usr/bin/secret-tool clear application tomori.vim provider "$provider" >/dev/null 2>&1 || exit 14
  ;;
unlock)
  # The search prints secrets, so its output is discarded. The exit code is
  # ignored because the caller reads the resulting state instead.
  /usr/bin/timeout 120 /usr/bin/secret-tool search --all --unlock \
    application tomori.vim provider "$provider" >/dev/null 2>&1
  exit 0
  ;;
*) exit 64 ;;
esac
