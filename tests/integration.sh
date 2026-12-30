#!/bin/sh
# End-to-end tests of the public commands. Everything runs from a copy of the
# checkout with a temporary HOME, so neither the checkout nor the user's files
# are touched. Paths contain spaces on purpose.
set -eu

root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
# Resolved before HOME changes, because version managers look it up there.
nvim=$(command -v "${NVIM_BIN:-nvim}")
scratch=$(mktemp -d)
work="$scratch/work dir"
trap 'rm -rf -- "$scratch"' EXIT
trap 'exit 1' HUP INT TERM

mkdir -p "$work/bin" "$work/tests" "$work/tmp"
cp -R "$root/tests/editor" "$root/tests/fakes" "$work/tests/"
ln -s "$nvim" "$work/bin/nvim"
# git and the download tools are replaced so that any use of them is recorded.
for tool in choco-pi ruff curl wget git npm pip uv; do
  ln -s "$work/tests/fakes/tool" "$work/bin/$tool"
done

PATH="$work/bin:/usr/bin:/bin"
TMPDIR="$work/tmp"
TOMORI_TEST_LOG="$work/tools.log"
TOMORI_TEST_MARKER=
export PATH TMPDIR TOMORI_TEST_LOG TOMORI_TEST_MARKER
unset NVIM NVIM_APPNAME VIMINIT EXINIT VIMRUNTIME VIM XDG_CONFIG_DIRS XDG_DATA_DIRS
cd -- "$work"

passed=0
output="$work/output.txt"

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  [ ! -s "$output" ] || sed 's/^/  | /' "$output" >&2
  exit 1
}

pass() {
  passed=$((passed + 1))
  printf 'ok %d - %s\n' "$passed" "$1"
}

# expect STATUS COMMAND... runs a command and checks its exit status.
expect() {
  wanted=$1
  shift
  actual=0
  timeout 60 "$@" >"$output" 2>&1 </dev/null || actual=$?
  [ "$actual" -eq "$wanted" ] || fail "exit $actual instead of $wanted: $*"
}

answer() {
  wanted=$1
  reply=$2
  actual=0
  printf '%s' "$reply" | timeout 60 "$source_tree/install.sh" >"$output" 2>&1 || actual=$?
  [ "$actual" -eq "$wanted" ] || fail "exit $actual instead of $wanted for answer '$reply'"
}

# Gives each group of tests its own source copy, HOME and XDG directories.
sandbox() {
  box="$work/$1"
  source_tree="$box/source tree"
  mkdir -p "$source_tree" "$box/home dir/.config/nvim"
  cp -R "$root/install.sh" "$root/installer" "$root/bin" "$root/init.lua" "$root/lua" "$source_tree/"
  # Without terms and a license, installations here need no acceptance options.
  # tests/dependencies.sh covers those.
  rm -r "$source_tree/installer/legal"
  HOME="$box/home dir"
  XDG_CONFIG_HOME="$HOME/.config"
  XDG_DATA_HOME="$box/data dir"
  XDG_STATE_HOME="$box/state dir"
  XDG_CACHE_HOME="$box/cache dir"
  export HOME XDG_CONFIG_HOME XDG_DATA_HOME XDG_STATE_HOME XDG_CACHE_HOME
  echo 'vim.g.native_sentinel = 1' >"$XDG_CONFIG_HOME/nvim/init.lua"
  # The .git marker stops project detection from reaching a repository above.
  project="$box/project dir"
  mkdir -p "$project/.git" "$project/nested/one/two/three"
  printf 'x=1\n' >"$project/two words.py"
  echo deep >"$project/nested/one/two/three/deep file.txt"
  echo target >"$project/nested/target file.txt"
  launcher="$HOME/.local/bin/tomorivictl"
  app="$XDG_DATA_HOME/tomori-vim"
  rm -f "$TOMORI_TEST_LOG"
}

# Lists every path below the sandbox with its type, mode, link target and content.
fingerprint() {
  (
    cd -- "$box"
    find . -printf '%p %y %m %l\n' | LC_ALL=C sort
    find . -type f -exec sha256sum {} + | LC_ALL=C sort
  )
}

editor() {
  TOMORI_TEST_FILE="$work/tests/editor/$1.lua"
  export TOMORI_TEST_FILE
  expect 0 "$launcher" --headless "$project/two words.py" \
    -c "lua dofile([[$work/tests/editor/harness.lua]])"
}

install_now() {
  expect 0 "$source_tree/install.sh" --non-interactive
}

sandbox preview
before=$(fingerprint)
expect 0 "$source_tree/install.sh" --check
expect 0 "$source_tree/install.sh" --dry-run
expect 2 "$source_tree/install.sh" --unknown
answer 0 'n
'
answer 0 '
'
answer 1 ''
[ "$before" = "$(fingerprint)" ] || fail 'a preview or declined install wrote files'
pass 'previews and declined prompts write nothing'

answer 0 'y
'
[ -L "$app/current" ] || fail 'no current release'
mv "$source_tree" "$box/moved source"
editor startup
pass 'a confirmed install starts without its source directory'

sandbox update
install_now
first=$(readlink "$app/current")
expect 0 "$launcher" self version
expect 0 "$launcher" self status
expect 0 "$launcher" self doctor
expect 1 "$launcher" self rollback
[ "$first" = "$(readlink "$app/current")" ] || fail 'an impossible rollback changed the release'
before=$(fingerprint)
install_now
[ "$before" = "$(fingerprint)" ] || fail 'an identical reinstall changed files'
pass 'reinstalling the same source changes nothing'

cp "$source_tree/init.lua" "$box/good init.lua"
echo 'this is not Lua' >>"$source_tree/init.lua"
expect 1 "$source_tree/install.sh" --non-interactive
[ "$first" = "$(readlink "$app/current")" ] || fail 'a failed update changed the release'
editor startup
pass 'a failed update keeps the working release'

cp "$box/good init.lua" "$source_tree/init.lua"
echo 'vim.g.tomori_test_marker = "second"' >>"$source_tree/init.lua"
install_now
second=$(readlink "$app/current")
[ "$first" != "$second" ] || fail 'changed source did not create a new release'
TOMORI_TEST_MARKER=second
editor startup
expect 0 "$launcher" self rollback
[ "$first" = "$(readlink "$app/current")" ] || fail 'rollback did not restore the first release'
TOMORI_TEST_MARKER=
editor startup
pass 'an update activates and rolls back'

chmod -R u+w "$app/releases"
echo '-- changed' >>"$app/releases/${second##*/}/init.lua"
expect 1 "$launcher" self rollback
[ "$first" = "$(readlink "$app/current")" ] || fail 'rollback activated a modified release'
pass 'rollback refuses a modified release'

sandbox tampered
install_now
expect 0 "$launcher" self doctor
chmod -R u+w "$app/releases"
# The marker is written beside init.lua because the installer's own checks may
# run a release with a different HOME.
cat >>"$app/current/init.lua" <<'EOF'
io.open(vim.fs.dirname(debug.getinfo(1, 'S').source:sub(2)) .. '/executed', 'w'):close()
EOF
expect 1 "$launcher" self doctor
[ ! -e "$app/current/executed" ] || fail 'self doctor executed a modified release'
pass 'self doctor reports a modified release without running it'

sandbox collision
mkdir -p "$HOME/.local/bin"
echo 'not managed by tomori.vim' >"$launcher"
before=$(fingerprint)
expect 1 "$source_tree/install.sh" --non-interactive
[ "$before" = "$(fingerprint)" ] || fail 'a refused install wrote files'
pass 'an unrelated launcher is not replaced'

sandbox commands
install_now
expect 0 "$launcher" version
reported=$(cat "$output")
expect 0 "$launcher" --version
[ "$reported" = "$(cat "$output")" ] || fail '--version differs from version'
expect 0 "$launcher" self version --json
expect 0 "$launcher" version --json
grep -qF '"version":' "$output" || fail 'version --json reports no version'
for command in version status doctor help; do
  expect 0 "$launcher" self "$command"
  reported=$(cat "$output")
  expect 0 "$launcher" "$command"
  [ "$reported" = "$(cat "$output")" ] || fail "$command differs from self $command"
done
for option in -h --help; do
  expect 0 "$launcher" "$option"
  [ "$reported" = "$(cat "$output")" ] || fail "$option differs from help"
done
expect 1 "$launcher" rollback
before=$(fingerprint)
for prefix in '' self; do
  for arguments in 'version --unknown' 'status --json' 'doctor extra' 'rollback extra' \
    'config extra' 'update --unknown' 'channel nightly' 'channel get extra' 'channel set' \
    'channel set nightly' 'channel set stable extra' 'channel --unknown'; do
    # shellcheck disable=SC2086
    expect 2 "$launcher" $prefix $arguments
  done
done
expect 2 "$launcher" self unknown
[ "$before" = "$(fingerprint)" ] || fail 'a rejected command changed files'
pass 'commands work with and without the self prefix'

# This stand-in for Neovim records the exact arguments of the launcher.
mkdir "$work/stub"
cat >"$work/stub/nvim" <<'EOF'
#!/bin/sh
printf '<%s>\n' "$@"
EOF
chmod +x "$work/stub/nvim"
release=$(cd -P -- "$app/current" && pwd -P)

launch() {
  expect 0 env PATH="$work/stub:$PATH" "$launcher" "$@"
}

forwards() {
  launch "$@"
  [ "$(printf '<%s>\n' -u "$release/init.lua" "$@")" = "$(cat "$output")" ] ||
    fail "the arguments were changed: $*"
}

for name in version status doctor config plugins secrets ai channel update rollback help self; do
  forwards -- "$name"
  forwards -R "$name"
done
# shellcheck disable=SC2016
for name in updates Update ./update 'two words.py' '$(touch executed)' '*' ''; do
  forwards "$name" 'second  file'
done
forwards --version --clean
for pair in config:Settings plugins:TomoriPlugins secrets:TomoriSecrets ai:TomoriCompletion; do
  for prefix in '' self; do
    # shellcheck disable=SC2086
    launch $prefix "${pair%%:*}"
    [ "$(printf '<%s>\n' -u "$release/init.lua" -c "${pair#*:}")" = "$(cat "$output")" ] ||
      fail "unexpected arguments of ${pair%%:*}"
  done
done
echo 'literal content' >"$project/update"
cd -- "$project"
expect 0 "$launcher" --headless \
  -c 'lua io.stdout:write(vim.fn.expand("%:t"), ":", vim.fn.getline(1), "\n")' -c 'qa!' -- update
cd -- "$work"
grep -qF 'update:literal content' "$output" || fail 'the file named update was not opened'
pass 'files named like commands and other arguments reach Neovim unchanged'

sandbox channel
install_now
channel_file="$XDG_CONFIG_HOME/tomori-vim/update-channel"

# channel_json NAME [STAGE] accepts exactly these keys, in either order.
channel_json() {
  key="\"channel\":\"$1\""
  if [ -n "${2-}" ]; then
    case $(cat "$output") in
    "{$key,\"stage\":\"$2\"}" | "{\"stage\":\"$2\",$key}") return ;;
    esac
  elif [ "$(cat "$output")" = "{$key}" ]; then
    return
  fi
  fail "the JSON channel is not $*"
}

# saved NAME [STAGE] checks every way of reading the channel.
saved() {
  for prefix in '' self; do
    for arguments in channel 'channel get'; do
      # shellcheck disable=SC2086
      expect 0 "$launcher" $prefix $arguments
      [ "$(cat "$output")" = "$1" ] || fail "the channel is not $1"
      # shellcheck disable=SC2086
      expect 0 "$launcher" $prefix $arguments --json
      channel_json "$@"
    done
  done
  expect 0 "$launcher" version --json
  grep -qF "\"channel\":\"$1\"" "$output" || fail "version --json does not report $1"
  if [ -n "${2-}" ]; then
    grep -qF "\"stage\":\"$2\"" "$output" || fail "version --json does not report $2"
  else
    ! grep -qF '"stage"' "$output" || fail "version --json reports a stage of $1"
  fi
  expect 0 "$launcher" status
  grep -qE "^Channel: +$1${2:+ \($2\)}$" "$output" || fail "status does not report $*"
}

# rejected ARGUMENT... has to fail without a traceback or any effect.
rejected() {
  before=$(fingerprint)
  actual=0
  timeout 60 "$launcher" "$@" >"$output" 2>&1 </dev/null || actual=$?
  case $actual in 0 | 124) fail "exit $actual instead of a failure: $*" ;; esac
  ! grep -qF 'stack traceback' "$output" || fail "a traceback was printed: $*"
  [ "$before" = "$(fingerprint)" ] || fail "a rejected command changed files: $*"
}

# holds LINE checks the exact content of the channel file.
holds() {
  [ "$(od -An -c "$channel_file")" = "$(echo "$1" | od -An -c)" ] || fail 'unexpected channel file'
}

before=$(fingerprint)
saved stable
[ "$before" = "$(fingerprint)" ] || fail 'reading the channel wrote files'
mkdir -p "${channel_file%/*}"
echo '{"version":1}' >"${channel_file%/*}/settings.json"
for name in snapshot stable; do
  expect 0 "$launcher" channel set "$name"
  saved "$name"
  holds "$name"
done
# A preview channel without a stage includes alpha releases, as it always did.
echo preview >"$channel_file"
saved preview alpha
for stage in beta alpha rc Beta RC; do
  expect 0 "$launcher" channel set preview "$stage"
  [ "$(cat "$output")" = preview ] || fail 'channel set does not print the plain name'
  stage=$(echo "$stage" | tr '[:upper:]' '[:lower:]')
  saved preview "$stage"
  case $stage in alpha) holds preview ;; *) holds "preview $stage" ;; esac
done
for arguments in 'set preview gamma' 'set preview preview' 'set preview snapshot' 'set preview beta rc' \
  'set stable beta' 'set snapshot rc' 'set beta rc' 'set Preview' 'set rc' 'get beta' 'preview beta'; do
  # shellcheck disable=SC2086
  rejected channel $arguments
  [ "$actual" -eq 2 ] || fail "exit $actual instead of 2: $arguments"
done
for stage in '' ' ' 'beta rc' 'beta '; do
  rejected channel set preview "$stage"
  [ "$actual" -eq 2 ] || fail "exit $actual instead of 2 for the stage \"$stage\""
done
holds 'preview rc'
expect 0 "$launcher" channel set preview
saved preview alpha
holds preview
expect 0 "$launcher" channel set preview ALPHA --json
channel_json preview alpha
pass 'a preview stage is saved in one form and invalid stages are rejected'

expect 0 "$launcher" self channel set stable --json
channel_json stable
expect 0 "$launcher" channel set beta --json
channel_json preview alpha
saved preview alpha
expect 0 "$launcher" self channel set preview rc --json
channel_json preview rc
[ "$(cat "${channel_file%/*}/settings.json")" = '{"version":1}' ] || fail 'the settings changed'
echo '-- another build' >>"$source_tree/init.lua"
install_now
saved preview rc
expect 0 "$launcher" rollback
saved preview rc
[ ! -e "$TOMORI_TEST_LOG" ] || fail "a channel command ran an external tool: $(cat "$TOMORI_TEST_LOG")"
pass 'the channel is saved and kept by installs and rollbacks'

for content in '' nightly Stable 'stable preview' 'stable
preview'; do
  printf '%s\n' "$content" >"$channel_file"
  rejected channel
  rejected channel get --json
  rejected channel set stable
  rejected update --check
  expect 0 "$launcher" version --json
  expect 0 "$launcher" version
  expect 0 "$launcher" rollback
  install_now
done
# Only the forms that "channel set" writes are valid.
for content in 'preview alpha' 'preview gamma' 'preview Beta' 'preview  beta' 'preview beta ' ' preview beta' \
  'preview beta rc' 'stable beta' 'snapshot rc' 'beta' 'beta rc' 'preview beta
'; do
  printf '%s\n' "$content" >"$channel_file"
  rejected channel
  rejected channel set preview beta
done
echo preview >"$box/unrelated"
for target in "$box/unrelated" "$box/missing"; do
  ln -sfn "$target" "$channel_file"
  rejected channel
  rejected channel set stable
done
rm "$channel_file"
mkdir "$channel_file"
rejected channel
rejected channel set stable
[ ! -e "$TOMORI_TEST_LOG" ] || fail "an invalid channel ran an external tool: $(cat "$TOMORI_TEST_LOG")"
pass 'an invalid channel file is reported and never replaced'

sandbox editor
native=$(sha256sum "$XDG_CONFIG_HOME/nvim/init.lua")
install_now
[ ! -e "$TOMORI_TEST_LOG" ] || fail "the installer ran an external tool: $(cat "$TOMORI_TEST_LOG")"
editor agent
pass 'choco-pi starts only on request'
editor picker
pass 'the file picker opens a project file'
editor navigation
pass 'nested files are found without ripgrep'
editor format
pass 'Ruff formats on request and a failure leaves the buffer alone'
editor settings_save
editor settings_restart
pass 'settings are saved, discarded and restored'

settings="$XDG_CONFIG_HOME/tomori-vim/settings.json"
for content in '{ broken' '{"version":2,"number":false}' \
  '{"version":1,"number":false,"lsp":true,"formatOnSave":true,"api_key":"placeholder"}'; do
  printf '%s' "$content" >"$settings"
  editor settings_invalid
  [ "$content" = "$(cat "$settings")" ] || fail "settings were overwritten: $content"
done
pass 'invalid settings are preserved'
[ "$native" = "$(sha256sum "$XDG_CONFIG_HOME/nvim/init.lua")" ] || fail 'the native configuration changed'
[ "$(ls -A "$XDG_CONFIG_HOME/nvim")" = init.lua ] || fail 'files were added to the native configuration'
pass 'the native Neovim configuration is unchanged'

printf '%d tests passed\n' "$passed"
