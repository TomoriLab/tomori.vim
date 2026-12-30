#!/bin/sh
# macOS Keychain bridge. Key values stay inside one osascript process: they never
# reach Neovim, a process argument, the environment, a log, or a file. Only
# "lookup" writes a key, and only to the standard output of its own caller.
#
# Usage: keychain.sh status|lookup|store|clear|unlock PROVIDER
# Exit codes: 10 dialog closed, 11 empty, 12 malformed, 13 refused by the
# current state, 14 keychain failure, 64 usage.
set -u
# A core dump could contain a key. The macOS shell supports this option.
# shellcheck disable=SC3045
ulimit -c 0 2>/dev/null || exit 14
PATH=/usr/bin:/bin
export PATH

action=${1-}
provider=${2-}

# Only these fixed values ever reach the program below.
case $provider in
openai | anthropic) ;;
*) exit 64 ;;
esac
case $action in
status | lookup | store | clear | unlock) ;;
*) exit 64 ;;
esac
# A shell translated by Rosetta reports x86_64 and is refused as well.
[ "$(/usr/bin/uname -s) $(/usr/bin/uname -m)" = 'Darwin arm64' ] || exit 14

# Diagnostics are dropped, including the shell's own note about a time limit.
exec 2>/dev/null

# The environment is dropped because variables such as HOME can redirect the
# default keychain. The quoted delimiter keeps the shell from changing the program.
/usr/bin/env -i PATH=/usr/bin:/bin \
  /usr/bin/osascript -l JavaScript - "$action" "$provider" <<'JXA'
'use strict';

const SERVICE = 'tomori.vim';
const NAMES = { openai: 'OpenAI', anthropic: 'Anthropic' };
const CANCELLED = -128;
const NOT_FOUND = -25300;
const INTERACTION_REFUSED = -25308;
const UNLOCKED = 1;
// Every action ends by itself, even when a system service stops answering.
const SECONDS = { status: 5, lookup: 5, store: 330, clear: 30, unlock: 120 };

function bind(name, result, parameters) {
  ObjC.bindFunction(name, [result, parameters]);
}

function encode(text) {
  return $(text).dataUsingEncoding($.NSUTF8StringEncoding);
}

// The process ends here, so osascript never prints a result of its own.
function finish(code) {
  $._exit(code);
}

function print(pointer, length) {
  return Number($.write(1, pointer, length)) === length;
}

function defaultKeychain() {
  const keychain = Ref();
  return $.SecKeychainCopyDefault(keychain) === 0 ? keychain[0] : null;
}

function unlocked(keychain) {
  const status = Ref();
  if ($.SecKeychainGetStatus(keychain, status) !== 0) {
    throw new Error('status');
  }
  return (status[0] & UNLOCKED) !== 0;
}

// Without the data pointers the search reads attributes only, never the key.
function find(keychain, account, length, data, item) {
  return $.SecKeychainFindGenericPassword(
    keychain, SERVICE.length, SERVICE, account.length, account, length, data, item);
}

function state(keychain, account) {
  if (!unlocked(keychain)) {
    return 'locked';
  }
  const code = find(keychain, account, null, null, Ref());
  return code === 0 ? 'stored' : code === NOT_FOUND ? 'missing' : 'unavailable';
}

// The callback gets the raw buffer, which is wiped before it is released.
function withKey(keychain, account, callback) {
  const length = Ref();
  const data = Ref();
  const code = find(keychain, account, length, data, null);
  if (code !== 0) {
    return code === INTERACTION_REFUSED || code === NOT_FOUND ? 13 : 14;
  }
  const size = length[0];
  const accepted = size > 0 && callback(data[0], size);
  if (size > 0) {
    $.memset_s(data[0], size, 0, size);
  }
  $.SecKeychainItemFreeContent(null, data[0]);
  return accepted ? 0 : 14;
}

function lookup(keychain, account) {
  return state(keychain, account) === 'stored' ? withKey(keychain, account, print) : 13;
}

function store(keychain, account) {
  if (!['missing', 'stored'].includes(state(keychain, account))) {
    return 13;
  }
  const app = Application.currentApplication();
  app.includeStandardAdditions = true;
  let answer;
  try {
    // The dialog needs the keyboard, or the key could be typed into the terminal.
    app.activate();
    answer = app.displayDialog(NAMES[account] + ' API key', {
      withTitle: 'Tomori',
      defaultAnswer: '',
      hiddenAnswer: true,
      buttons: ['Cancel', 'Save'],
      defaultButton: 'Save',
      cancelButton: 'Cancel',
      givingUpAfter: 300,
    });
  } catch (error) {
    return error.errorNumber === CANCELLED ? 10 : 14;
  }
  $.alarm(30);
  if (answer.gaveUp) {
    return 10;
  }
  const key = answer.textReturned;
  if (key === '') {
    return 11;
  }
  // Printable ASCII without spaces.
  if (!/^[!-~]+$/.test(key)) {
    return 12;
  }
  const value = encode(key);
  // The keychain may have been locked or changed while the dialog was open.
  if (!unlocked(keychain)) {
    return 13;
  }
  const item = Ref();
  let code = find(keychain, account, null, null, item);
  if (code === 0) {
    // Changing the item in place keeps the previous key when the write fails.
    code = $.SecKeychainItemModifyAttributesAndData(item[0], null, key.length, value.bytes);
  } else if (code === NOT_FOUND) {
    code = $.SecKeychainAddGenericPassword(
      keychain, SERVICE.length, SERVICE, account.length, account, key.length, value.bytes, null);
  }
  if (code !== 0) {
    return 14;
  }
  // Reading it back proves that later lookups work without a prompt.
  return withKey(keychain, account, (data, size) =>
    size === key.length && $.memcmp(data, value.bytes, size) === 0) === 0 ? 0 : 14;
}

function clear(keychain, account) {
  if (state(keychain, account) !== 'stored') {
    return 13;
  }
  const item = Ref();
  if (find(keychain, account, null, null, item) !== 0
    || $.SecKeychainItemDelete(item[0]) !== 0) {
    return 14;
  }
  return state(keychain, account) === 'missing' ? 0 : 14;
}

function unlock(keychain) {
  if (unlocked(keychain)) {
    return 0;
  }
  // This is the only action that lets the system show its own password prompt.
  if ($.SecKeychainSetUserInteractionAllowed(1) !== 0) {
    return 14;
  }
  const code = $.SecKeychainUnlock(keychain, 0, null, 0);
  if (code !== 0) {
    return code === CANCELLED ? 10 : 14;
  }
  return unlocked(keychain) ? 0 : 14;
}

function main(action, account) {
  bind('alarm', 'unsigned int', ['unsigned int']);
  $.alarm(SECONDS[action]);
  bind('dlopen', 'void *', ['char *', 'int']);
  bind('setenv', 'int', ['char *', 'char *', 'int']);
  bind('write', 'long', ['int', 'void *', 'unsigned long']);
  bind('memcmp', 'int', ['void *', 'void *', 'unsigned long']);
  bind('memset_s', 'int', ['void *', 'unsigned long', 'int', 'unsigned long']);
  // With HOME unset, Foundation takes the home directory from the user database.
  if ($.setenv('HOME', $.NSHomeDirectory().js, 1) !== 0) {
    return 14;
  }
  // The signatures follow SecKeychain.h and SecKeychainItem.h. These calls work on
  // one named keychain, so other keychains in the search list are never touched.
  $.dlopen('/System/Library/Frameworks/Security.framework/Security', 1);
  bind('SecKeychainSetUserInteractionAllowed', 'int', ['unsigned char']);
  bind('SecKeychainCopyDefault', 'int', ['void **']);
  bind('SecKeychainGetStatus', 'int', ['void *', 'unsigned int *']);
  bind('SecKeychainUnlock', 'int', ['void *', 'unsigned int', 'void *', 'unsigned char']);
  bind('SecKeychainFindGenericPassword', 'int', ['void *', 'unsigned int', 'char *',
    'unsigned int', 'char *', 'unsigned int *', 'void **', 'void **']);
  bind('SecKeychainAddGenericPassword', 'int', ['void *', 'unsigned int', 'char *',
    'unsigned int', 'char *', 'unsigned int', 'void *', 'void **']);
  bind('SecKeychainItemModifyAttributesAndData', 'int',
    ['void *', 'void *', 'unsigned int', 'void *']);
  bind('SecKeychainItemDelete', 'int', ['void *']);
  bind('SecKeychainItemFreeContent', 'int', ['void *', 'void *']);

  if ($.SecKeychainSetUserInteractionAllowed(0) !== 0) {
    return 14;
  }
  const keychain = defaultKeychain();
  if (keychain === null) {
    return 14;
  }
  if (action === 'status') {
    const word = encode(state(keychain, account) + '\n');
    return print(word.bytes, Number(word.length)) ? 0 : 14;
  }
  return { lookup, store, clear, unlock }[action](keychain, account);
}

function run(argv) {
  bind('_exit', 'void', ['int']);
  let code = 14;
  try {
    code = main(argv[0], argv[1]);
  } catch (error) {
    code = 14;
  }
  finish(code);
}
JXA
code=$?

case $code in
0) ;;
10 | 11 | 12 | 13) exit "$code" ;;
# This includes a program ended by its time limit.
*) exit 14 ;;
esac
# secret-tool also ends the line only when a person reads the output.
if [ "$action" = lookup ] && [ -t 1 ]; then
  echo
fi
