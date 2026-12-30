#!/bin/sh
# End-to-end tests of version reporting, self update and rollback. Releases come
# from disposable Git repositories below a temporary directory. Git is wrapped so
# that the public source leads to such a repository as well: no test can reach
# the network, a Git configuration or a signing key. Paths contain spaces on
# purpose.
set -eu

# A private network namespace, where available, backs up the wrapper.
if [ -z "${TOMORI_TEST_OFFLINE-}" ] &&
  unshare --user --net --map-current-user true 2>/dev/null; then
  TOMORI_TEST_OFFLINE=1 exec unshare --user --net --map-current-user sh "$0" "$@"
fi

root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
nvim=$(command -v "${NVIM_BIN:-nvim}")
git=$(command -v git)
scratch=$(mktemp -d)
work="$scratch/work dir"
trap 'rm -rf -- "$scratch"' EXIT
trap 'exit 1' HUP INT TERM

mkdir -p "$work/bin" "$work/tmp" "$work/build home"
ln -s "$nvim" "$work/bin/nvim"
for tool in choco-pi curl wget ssh gpg npm pip uv; do
  ln -s "$root/tests/fakes/tool" "$work/bin/$tool"
done
ln -s "$git" "$work/real git"

# The wrapper finds its data through its own location because the updater may
# clear the environment. GIT_ALLOW_PROTOCOL overrides protocol.* settings.
cat >"$work/bin/git" <<'EOF'
#!/bin/sh
work=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
printf '%s\n' "$*" >>"$work/git.log"
count=$#
while [ "$count" -gt 0 ]; do
  argument=$1
  shift
  case $argument in
  https://github.com/TomoriLab/tomori.vim.git)
    [ -d "$work/public.git" ] || { echo 'git: network is disabled' >&2; exit 128; }
    argument=$work/public.git
    ;;
  *=*) ;;
  *://*)
    printf '%s\n' "$argument" >>"$work/network.log"
    echo 'git: unexpected URL' >&2
    exit 128
    ;;
  esac
  set -- "$@" "$argument"
  count=$((count - 1))
done
GIT_ALLOW_PROTOCOL=file exec "$work/real git" "$@"
EOF
chmod +x "$work/bin/git"

# Checks a one-line JSON object: KEY=VALUE pairs, where an empty VALUE means
# that the key is absent.
cat >"$work/json.lua" <<'EOF'
local file = assert(io.open(arg[1]))
local text = file:read('*a')
file:close()
local ok, value = pcall(vim.json.decode, text)
local problem = (not ok or type(value) ~= 'table' or not text:match('^[^\n]+\n$')) and 'not a one-line JSON object'
for index = 2, #arg do
  local key, expected = arg[index]:match('^(%w+)=(.*)$')
  local actual = not problem and value[key]
  if not problem and tostring(actual == nil and '' or actual) ~= expected then
    problem = ('%s is %s instead of %s'):format(key, tostring(actual), expected)
  end
end
if problem then
  io.stderr:write(problem, '\n')
  vim.cmd.cquit(1)
end
EOF

PATH="$work/bin:/usr/bin:/bin"
TMPDIR="$work/tmp"
TOMORI_TEST_LOG="$work/tools.log"
LC_ALL=C.UTF-8
GIT_CONFIG_NOSYSTEM=1
GIT_CONFIG_GLOBAL=/dev/null
GIT_TERMINAL_PROMPT=0
GIT_AUTHOR_NAME=fixture GIT_AUTHOR_EMAIL=fixture@example.invalid
GIT_COMMITTER_NAME=fixture GIT_COMMITTER_EMAIL=fixture@example.invalid
https_proxy=http://127.0.0.1:9
NVIM_LOG_FILE=/dev/null
export PATH TMPDIR TOMORI_TEST_LOG LC_ALL NVIM_LOG_FILE https_proxy
export GIT_CONFIG_NOSYSTEM GIT_CONFIG_GLOBAL GIT_TERMINAL_PROMPT
export GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL
unset NVIM NVIM_APPNAME VIMINIT EXINIT VIMRUNTIME VIM XDG_CONFIG_DIRS XDG_DATA_DIRS
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE SSH_AUTH_SOCK
cd -- "$work"

passed=0
output="$work/output.txt"
errors="$work/errors.txt"

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  cat -- "$output" "$errors" 2>/dev/null | sed 's/^/  | /' >&2
  exit 1
}

pass() {
  passed=$((passed + 1))
  printf 'ok %d - %s\n' "$passed" "$1"
}

run() {
  actual=0
  timeout 120 "$@" >"$output" 2>"$errors" </dev/null || actual=$?
}

expect() {
  wanted=$1
  shift
  run "$@"
  [ "$actual" -eq "$wanted" ] || fail "exit $actual instead of $wanted: $*"
}

update() {
  wanted=$1
  shift
  expect "$wanted" "$launcher" self update "$@"
}

json() {
  "$nvim" --clean --headless -n -l "$work/json.lua" "$output" "$@" 2>"$errors" ||
    fail "unexpected JSON: $*"
}

fingerprint() {
  (
    cd -- "$box"
    find . -printf '%p %y %m %l\n' | LC_ALL=C sort
    find . -type f -exec sha256sum {} + | LC_ALL=C sort
  )
}

remember() {
  before=$(fingerprint)
}

unchanged() {
  [ "$before" = "$(fingerprint)" ] || fail "$1"
}

# refuse MESSAGE OPTION... runs an update that has to fail for the given reason
# and without any effect.
refuse() {
  reason=$1
  shift
  remember
  run "$launcher" self update "$@"
  if [ "$actual" -eq 0 ] || [ "$actual" -eq 124 ]; then
    fail "exit $actual instead of a failure: $*"
  fi
  grep -qF -- "$reason" "$errors" || fail "missing error \"$reason\": $*"
  # A known reason may quote the traceback of a broken release.
  [ -n "$reason" ] || ! grep -qF 'stack traceback' "$errors" || fail "a traceback was printed: $*"
  unchanged "a refused update changed files: $*"
}

copy_source() {
  mkdir -p "$1"
  cp -R "$root/install.sh" "$root/installer" "$root/bin" "$root/init.lua" "$root/lua" "$1/"
  printf '%s\n' "$2" >"$1/lua/tomori/VERSION"
}

# Installs version 0.1.0 with a small profile, whatever the checkout's version is.
sandbox() {
  box="$work/$1"
  mkdir -p "$box/home dir"
  copy_source "$box/source tree" 0.1.0
  HOME="$box/home dir"
  XDG_CONFIG_HOME="$HOME/.config"
  XDG_DATA_HOME="$box/data dir"
  XDG_STATE_HOME="$box/state dir"
  XDG_CACHE_HOME="$box/cache dir"
  export HOME XDG_CONFIG_HOME XDG_DATA_HOME XDG_STATE_HOME XDG_CACHE_HOME
  launcher="$HOME/.local/bin/tomorivictl"
  app="$XDG_DATA_HOME/tomori-vim"
  expect 0 "$box/source tree/install.sh" --non-interactive --accept-terms --accept-license \
    --profile minimal --languages go
  first=$(readlink "$app/current")
}

fixture_git() {
  HOME="$work/build home" "$git" -C "$repository" "$@"
}

new_repository() {
  repository="$work/$1"
  "$git" init -q --template= -b main "$repository"
}

commit() {
  fixture_git add -A
  fixture_git commit -q --allow-empty -m "$1"
}

tag() {
  fixture_git tag -a -m "$1" "$1"
}

# Fills the repository with the checkout as VERSION, without committing it.
release() {
  find "$repository" -mindepth 1 -maxdepth 1 ! -name .git -exec rm -rf {} +
  copy_source "$repository" "$1"
  printf 'vim.g.tomori_test_marker = "%s"\n' "$1" >>"$repository/init.lua"
  # No update runs install.sh. The manager may run, but only once it is trusted.
  printf '#!/bin/sh\ntouch "%s"\n' "$work/installer ran" >"$repository/install.sh"
  {
    printf 'io.open([[%s]], "w"):close()\n' "$work/executed"
    cat "$root/installer/manager.lua"
  } \
    >"$repository/installer/manager.lua"
}

publish() {
  release "$1"
  commit "$1"
  tag "v$1"
}

commit_of() {
  "$git" -C "$releases" rev-parse "$1^{commit}"
}

# The editor is started because the reported version alone proves little.
editor_is() {
  expect 0 "$launcher" --headless \
    -c "lua io.stdout:write('marker=' .. tostring(vim.g.tomori_test_marker))" -c 'qall!'
  grep -qF "marker=$1" "$output" || fail "the editor is not release $1"
}

# Fixtures. The publication order differs from the version order.
new_repository releases
releases=$repository
for version in 0.10.0 0.0.9 1.0.0-rc.10 0.2.0 1.0.0-rc.2 0.9.0; do publish "$version"; done
# None of these is a release tag.
for name in nightly 7.0.0 v7 v7.0 v07.0.0 V7.0.0 v7.0.0-01 v7.0.0+build release/v7.0.0; do tag "$name"; done
fixture_git branch v8.0.0
releases_before=$(
  fixture_git for-each-ref
  fixture_git status --porcelain
)

new_repository empty
commit empty
empty=$repository

new_repository same
publish 0.1.0
same=$repository

new_repository old
publish 0.0.9
old=$repository

sandbox version
expect 0 "$launcher" --version
grep -qF 0.1.0 "$output" || fail 'the version is missing'
expect 0 "$launcher" self version
grep -qF 0.1.0 "$output" || fail 'the version is missing'
expect 0 "$launcher" self version --json
json version=0.1.0 "release=${first#releases/}" "build=${first##*-}"
expect 0 "$launcher" self status
grep -qE '^Current: +0\.1\.0-[0-9a-f]{12} \(ok\)$' "$output" || fail 'unexpected status'
expect 2 "$launcher" self version --unknown
expect 2 "$launcher" self status --json
pass 'the installed version is reported'

remember
for options in --unknown extra --json --version --source --channel --commit \
  '--check --channel nightly' '--check --version main' '--check --version 1.2' \
  '--check --version 01.2.3' '--check --version 1.2.3+build' '--check --version ../1.2.3' \
  '--check --commit abcdef0' '--check --commit HEAD'; do
  # shellcheck disable=SC2086
  update 2 $options
  [ -s "$errors" ] || fail "no error message: $options"
done
unchanged 'a usage error changed files'
[ ! -e "$work/git.log" ] || fail 'a usage error ran git'
for source in https://example.invalid/tomori.git "file://$releases" ssh://example.invalid/x \
  example.invalid:x 'ext::sh -c true' "$work/missing" "$work/tmp" "$output" ''; do
  refuse '' --check --source "$source"
done
pass 'invalid options and sources are refused'

remember
update 0 --check --source "$releases"
grep -qF 0.10.0 "$output" || fail 'the available version is missing'
update 0 --check --json --source "$releases"
json status=available current=0.1.0 candidate=0.10.0 tag=v0.10.0 \
  "commit=$(commit_of v0.10.0)"
update 0 --check --json --source "$releases" --channel stable
json candidate=0.10.0
update 0 --check --json --source "$releases" --channel beta
json status=available candidate=1.0.0-rc.10 tag=v1.0.0-rc.10
update 0 --check --json --source "$releases" --version 0.9.0
json status=available candidate=0.9.0
update 0 --check --json --source "$releases" --version v1.0.0-rc.2
json status=available candidate=1.0.0-rc.2
update 0 --check --json --source "$same"
json status=current current=0.1.0
update 0 --check --json --source "$old"
json status=ahead current=0.1.0
update 0 --check --json --source "$empty"
json status=no-releases current=0.1.0 candidate= commit= tag=
unchanged 'a check changed files'
refuse 'release not found' --check --source "$releases" --version 0.3.0
refuse 'release not found' --check --source "$empty" --version 0.2.0
pass 'checks compare versions numerically and write nothing'

# Input that is not an explicit yes never installs anything.
remember
run "$launcher" self update --source "$releases"
unchanged 'an update without an answer changed files'
printf 'n\n' | "$launcher" self update --source "$releases" >"$output" 2>"$errors" || :
unchanged 'a declined update changed files'
pass 'an update needs approval'

commit_id=$(commit_of v0.2.0)
wrong_id=$(commit_of v0.9.0)
tag_id=$("$git" -C "$releases" rev-parse v0.2.0)
for id in "$wrong_id" "$tag_id"; do
  refuse 'not the requested' --yes --source "$releases" --version 0.2.0 --commit "$id"
done
pass 'a different commit is refused'

settings="$XDG_CONFIG_HOME/tomori-vim/settings.json"
mkdir -p "${settings%/*}"
printf '{"version":1,"number":false,"lsp":true,"formatOnSave":false}' >"$settings"
echo 'user data' >"$XDG_DATA_HOME/unrelated"
settings_before=$(sha256sum "$settings" "$XDG_DATA_HOME/unrelated")
profile=$(cat "$app/current/lua/tomori/profile.json")
update 0 --yes --json --source "$releases" --version 0.2.0 --commit "$commit_id"
json status=updated candidate=0.2.0 tag=v0.2.0 "commit=$commit_id"
second=$(readlink "$app/current")
case $second in releases/0.2.0-*) ;; *) fail "unexpected release: $second" ;; esac
[ "$(readlink "$app/previous")" = "$first" ] || fail 'the replaced release is not kept'
[ "$profile" = "$(cat "$app/current/lua/tomori/profile.json")" ] || fail 'the profile changed'
[ "$settings_before" = "$(sha256sum "$settings" "$XDG_DATA_HOME/unrelated")" ] || fail 'user files changed'
expect 0 "$launcher" self version --json
json version=0.2.0 "release=${second#releases/}"
expect 0 "$launcher" self doctor
editor_is 0.2.0
pass 'an update installs the pinned release and keeps profile and settings'

remember
update 0 --yes --json --source "$releases" --version 0.2.0
json status=current current=0.2.0
unchanged 'a repeated update changed files'
run "$launcher" self update --yes --source "$releases" --version 0.0.9
unchanged 'an update installed an older release'
pass 'updates are not repeated and do not downgrade'

expect 0 "$launcher" self rollback
[ "$first" = "$(readlink "$app/current")" ] || fail 'rollback did not restore the first release'
expect 0 "$launcher" self version
grep -qF 0.1.0 "$output" || fail 'the version was not rolled back'
editor_is nil
[ "$settings_before" = "$(sha256sum "$settings" "$XDG_DATA_HOME/unrelated")" ] || fail 'rollback changed user files'
expect 0 "$launcher" self rollback
editor_is 0.2.0
printf 'y\n' | timeout 120 "$launcher" self update --source "$releases" >"$output" 2>"$errors" ||
  fail 'the confirmed update failed'
editor_is 0.10.0
[ "$(readlink "$app/previous")" = "$second" ] || fail 'the replaced release is not kept'
pass 'rollback and confirmed updates switch releases'

# Every release below is broken in one way and must leave the installation alone.
sandbox broken
new_repository broken-releases
# broken VERSION MESSAGE
broken() {
  commit "$1"
  tag "v$1"
  refuse "$2" --yes --source "$repository" --version "$1"
}
release 0.3.0
echo 0.3.1 >"$repository/lua/tomori/VERSION"
broken 0.3.0 'contains version 0.3.1 instead of 0.3.0'
release 0.3.1
rm "$repository/lua/tomori/VERSION"
broken 0.3.1 'no lua/tomori/VERSION'
release 0.3.2
echo 'this is not Lua' >>"$repository/init.lua"
broken 0.3.2 'startup test'
release 0.3.3
ln -s /etc/hostname "$repository/lua/tomori/linked.lua"
broken 0.3.3 'link or submodule'
release 0.3.4
rm "$repository/installer/manager.lua"
ln -s ../init.lua "$repository/installer/manager.lua"
broken 0.3.4 'link or submodule'
release 0.3.5
rm "$repository/installer/update.lua"
broken 0.3.5 update.lua
release 0.3.6
rm "$repository/bin/tomorivictl"
broken 0.3.6 tomorivictl
# Installing either of these would leave no working command to roll back with.
release 0.3.7
printf '#!/bin/sh\nexit 3\n' >"$repository/bin/tomorivictl"
broken 0.3.7 'launcher or manager failed its startup test'
release 0.3.8
echo 'error("broken manager")' >"$repository/installer/manager.lua"
broken 0.3.8 'launcher or manager failed its startup test'
expect 0 "$launcher" self doctor
editor_is nil
pass 'a broken release changes nothing'

printf '%d' "$$" >"$app/.lock"
refuse 'operation is in progress' --yes --source "$releases"
rm "$app/.lock"
chmod -R u+w "$app/releases"
echo '-- changed' >>"$app/current/init.lua"
refuse modified --yes --source "$releases"
pass 'locked and modified installations are not updated'

# A release made before lua/tomori/VERSION existed: only its name has a version.
sandbox legacy
legacy="$app/releases/legacy"
mkdir -p "$legacy/lua/tomori"
echo 'vim.g.tomori_loaded = 1 vim.g.tomori_test_marker = "legacy"' >"$legacy/init.lua"
echo 'return {}' >"$legacy/lua/tomori/init.lua"
cat >"$work/legacy.lua" <<'EOF'
local parts = {}
for _, path in ipairs({ 'init.lua', 'lua/tomori/init.lua' }) do
  local file = assert(io.open(arg[1] .. '/' .. path, 'rb'))
  table.insert(parts, vim.fn.sha256(path) .. vim.fn.sha256(file:read('*a')))
  file:close()
end
io.stdout:write(vim.fn.sha256(table.concat(parts)):sub(1, 12))
EOF
legacy_id=0.1.0-$("$nvim" --clean --headless -n -l "$work/legacy.lua" "$legacy")
mv "$legacy" "$app/releases/$legacy_id"
ln -sfn "releases/$legacy_id" "$app/current"
expect 0 "$launcher" self version --json
json version=0.1.0 "release=$legacy_id"
update 0 --yes --source "$releases" --version 0.2.0
editor_is 0.2.0
expect 0 "$launcher" self rollback
editor_is legacy
pass 'a release without a version file can be updated and restored'

# Channels. Each step publishes releases and names the newest one for stable,
# for the alpha, beta and rc stages of preview, and for snapshot.
new_repository channel-releases
channels=$repository

newest() {
  remember
  for selection in "stable::$1" "preview:alpha:$2" "preview:beta:$3" "preview:rc:$4" "snapshot::$5"; do
    candidate=${selection##*:}
    channel=${selection%%:*}
    stage=${selection#*:}
    stage=${stage%%:*}
    expect 0 "$launcher" update --check --json --source "$repository" --channel "$channel" \
      ${stage:+--stage "$stage"}
    json "channel=$channel" "stage=$stage" "candidate=$candidate" "tag=v$candidate"
  done
  unchanged 'a check changed files'
}

sandbox channels
publish 0.2.0
newest 0.2.0 0.2.0 0.2.0 0.2.0 0.2.0
publish 0.3.0-alpha.1
newest 0.2.0 0.3.0-alpha.1 0.2.0 0.2.0 0.3.0-alpha.1
publish 0.3.0-beta.1
newest 0.2.0 0.3.0-beta.1 0.3.0-beta.1 0.2.0 0.3.0-beta.1
for version in 0.3.0-preview.10 0.3.0-preview.2; do publish "$version"; done
newest 0.2.0 0.3.0-preview.10 0.3.0-beta.1 0.2.0 0.3.0-preview.10
publish 0.3.0-rc.1
newest 0.2.0 0.3.0-rc.1 0.3.0-rc.1 0.3.0-rc.1 0.3.0-rc.1
for version in 0.4.0-snapshot.20261230.2 0.4.0-snapshot.20261230.10 0.4.0-snapshot.20261229.11; do
  publish "$version"
done
# Only an exact first identifier makes a prerelease part of a channel.
for version in 9.0.0-nightly.1 9.0.0-dev 9.0.0-1 9.0.0-alpha1 9.0.0-RC.1 9.0.0-previews.1 \
  9.0.0-snapshots.1 9.0.0-nightly.rc.1 9.0.0-dev.snapshot.1; do publish "$version"; done
newest 0.2.0 0.3.0-rc.1 0.3.0-rc.1 0.3.0-rc.1 0.4.0-snapshot.20261230.10
expect 0 "$launcher" update --check --json --source "$channels" --channel beta
json channel=preview stage=alpha candidate=0.3.0-rc.1
expect 0 "$launcher" update --check --source "$channels" --channel snapshot
grep -qi 'channel.*snapshot' "$output" || fail 'the channel is missing'
pass 'channels select the newest eligible release'

channel_file="$XDG_CONFIG_HOME/tomori-vim/update-channel"
remember
expect 0 "$launcher" update --check --json --source "$channels"
json channel=stable candidate=0.2.0
expect 2 "$launcher" update --check --source "$channels" --channel stable --version 0.2.0
unchanged 'a check changed files'
requests=$(wc -l <"$work/git.log")
expect 0 "$launcher" channel set preview
expect 0 "$launcher" channel get
[ "$requests" = "$(wc -l <"$work/git.log")" ] || fail 'a channel command ran git'
remember
expect 0 "$launcher" update --check --json --source "$channels"
json channel=preview candidate=0.3.0-rc.1
expect 0 "$launcher" update --check --json --source "$channels" --version 9.0.0-nightly.1
json candidate=9.0.0-nightly.1 channel=
unchanged 'a check changed files'
expect 0 "$launcher" update --yes --json --source "$channels" --channel stable
json status=updated channel=stable candidate=0.2.0
[ "$(cat "$channel_file")" = preview ] || fail 'a temporary channel was saved'
expect 0 "$launcher" update --yes --json --source "$channels"
json status=updated channel=preview candidate=0.3.0-rc.1
editor_is 0.3.0-rc.1
expect 0 "$launcher" rollback
expect 0 "$launcher" version --json
json version=0.2.0 channel=preview
[ "$(cat "$channel_file")" = preview ] || fail 'an update or rollback changed the channel'
pass 'the saved channel is the default and a temporary one is not saved'

expect 0 "$launcher" update --yes --source "$channels" --channel snapshot
editor_is 0.4.0-snapshot.20261230.10
for name in stable preview; do
  expect 0 "$launcher" channel set "$name"
  remember
  expect 0 "$launcher" update --check --json --source "$channels"
  json status=ahead "channel=$name" current=0.4.0-snapshot.20261230.10
  run "$launcher" update --yes --source "$channels"
  unchanged "the $name channel installed an older release"
done
publish 0.4.0
newest 0.4.0 0.4.0 0.4.0 0.4.0 0.4.0
pass 'a channel change does not downgrade'

echo nightly >"$channel_file"
requests=$(wc -l <"$work/git.log")
refuse '' --check --source "$channels"
refuse '' --yes --source "$channels"
[ "$requests" = "$(wc -l <"$work/git.log")" ] || fail 'an invalid channel file ran git'
newest 0.4.0 0.4.0 0.4.0 0.4.0 0.4.0
expect 0 "$launcher" update --yes --json --source "$channels" --version 0.4.0
json status=updated candidate=0.4.0 channel=
expect 0 "$launcher" rollback
[ "$(cat "$channel_file")" = nightly ] || fail 'an invalid channel file was replaced'
pass 'an invalid channel file blocks only updates that depend on it'

# Preview stages. A less mature release has a higher version here, so that an
# excluded release would win if versions were compared before filtering.
new_repository stage-releases
stages=$repository
sandbox stages
channel_file="$XDG_CONFIG_HOME/tomori-vim/update-channel"
for version in 0.2.0 0.3.0-rc.1 0.4.0-beta.1 0.5.0-preview.1 0.6.0-alpha.1 0.7.0-snapshot.1 \
  9.0.0-RC.1 9.0.0-Beta.1 9.0.0-rc1 9.0.0-nightly.rc.1; do publish "$version"; done
newest 0.2.0 0.6.0-alpha.1 0.4.0-beta.1 0.3.0-rc.1 0.7.0-snapshot.1
expect 0 "$launcher" update --check --json --source "$stages" --channel preview --stage RC
json channel=preview stage=rc candidate=0.3.0-rc.1
expect 0 "$launcher" update --check --source "$stages" --channel preview --stage beta
grep -qE 'Channel: +preview \(beta\)$' "$output" || fail 'the stage is missing'

# misuse OPTION... has to be a usage error without any effect or Git command.
misuse() {
  requests=$(wc -l <"$work/git.log")
  for mode in --check --yes; do
    refuse '' "$mode" --source "$stages" "$@"
    [ "$actual" -eq 2 ] || fail "exit $actual instead of 2: $*"
  done
  [ "$requests" = "$(wc -l <"$work/git.log")" ] || fail "a usage error ran git: $*"
}

misuse --stage beta
expect 0 "$launcher" channel set preview rc
for stage in '' gamma preview snapshot 'beta rc'; do misuse --channel preview --stage "$stage"; done
misuse --channel preview --stage
for name in stable snapshot beta; do misuse --channel "$name" --stage rc; done
misuse --version 0.2.0 --stage rc
misuse --version 0.2.0 --channel preview --stage rc
pass 'preview stages set the lowest accepted maturity'

remember
expect 0 "$launcher" update --check --json --source "$stages"
json channel=preview stage=rc candidate=0.3.0-rc.1
expect 0 "$launcher" update --check --json --source "$stages" --stage beta
json channel=preview stage=beta candidate=0.4.0-beta.1
expect 0 "$launcher" update --check --json --source "$stages" --channel preview
json channel=preview stage=alpha candidate=0.6.0-alpha.1
expect 0 "$launcher" update --check --json --source "$stages" --channel stable
json channel=stable stage= candidate=0.2.0
expect 0 "$launcher" update --check --json --source "$stages" --version 0.6.0-alpha.1
json channel= stage= candidate=0.6.0-alpha.1
unchanged 'a check changed files'
expect 0 "$launcher" update --yes --json --source "$stages" --stage beta
json status=updated channel=preview stage=beta candidate=0.4.0-beta.1
editor_is 0.4.0-beta.1
[ "$(cat "$channel_file")" = 'preview rc' ] || fail 'a temporary stage was saved'
remember
expect 0 "$launcher" update --check --json --source "$stages"
json status=ahead stage=rc current=0.4.0-beta.1 candidate=0.3.0-rc.1
run "$launcher" update --yes --source "$stages"
unchanged 'a stricter stage installed an older release'
expect 0 "$launcher" rollback
expect 0 "$launcher" version --json
json version=0.1.0 channel=preview stage=rc
expect 0 "$launcher" update --yes --json --source "$stages"
json status=updated channel=preview stage=rc candidate=0.3.0-rc.1
editor_is 0.3.0-rc.1
[ "$(cat "$channel_file")" = 'preview rc' ] || fail 'an update or rollback changed the stage'
publish 0.4.0
newest 0.4.0 0.6.0-alpha.1 0.4.0 0.4.0 0.7.0-snapshot.1
pass 'the saved stage is the default, a temporary one is not saved and none downgrades'

# The public source, replaced by a local repository. Its tags have no signature,
# and no signature can be made here without creating a key.
sandbox public
refuse 'cannot read release tags' --check
"$git" clone -q --bare --template= "$releases" "$work/public.git"
repository=$work/public.git
remember
update 0 --check --json
json status=available candidate=0.10.0 source=https://github.com/TomoriLab/tomori.vim.git
unchanged 'a check of the public source changed files'
rm -f "$work/executed"
refuse 'no trusted release signers' --yes
refuse 'no trusted release signers' --yes --commit "$(commit_of v0.10.0)"
refuse 'no trusted release signers' --yes --channel snapshot
signers="$XDG_CONFIG_HOME/tomori-vim/release-keys.asc"
mkdir -p "${signers%/*}"
: >"$signers"
refuse 'no trusted release signers' --yes
echo '# no trusted key' >"$signers"
refuse 'expected armored OpenPGP public keys' --yes
printf '%s\n' '-----BEGIN PGP PUBLIC KEY BLOCK-----' '' fixture '-----END PGP PUBLIC KEY BLOCK-----' >"$signers"
refuse 'must have one OpenPGP signature' --yes
fixture_git tag v0.11.0 'v0.10.0^{commit}'
refuse 'not a signed annotated tag' --yes --version 0.11.0
fixture_git update-ref refs/tags/v0.12.0 refs/tags/v0.10.0
refuse 'signed under another name' --yes --version 0.12.0
# The signature block is well-formed text without a valid signature in it.
printf '%s\n' v0.13.0 '' '-----BEGIN SSH SIGNATURE-----' 'U1NIU0lH' '-----END SSH SIGNATURE-----' |
  fixture_git tag -a -F - v0.13.0 'v0.10.0^{commit}'
refuse 'must have one OpenPGP signature' --yes --version 0.13.0

# A fake verifier checks the exact bytes and simulates GnuPG status records.
rm "$work/bin/gpg"
cat >"$work/bin/gpg" <<'EOF'
#!/bin/sh
set -eu
work=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
case "$*" in
  "--no-options --homedir $HOME --batch --no-tty --no-autostart --no-auto-key-locate --no-auto-key-retrieve --no-auto-key-import --status-fd=1 "*) ;;
  *) exit 1 ;;
esac
case "$*" in
  *' --import')
    cmp - "$work/keys" || exit 1
    touch "$HOME/imported"
    ;;
  *' --verify '*)
    [ -f "$HOME/imported" ]
    cmp - "$work/payload" || exit 1
    cmp "$HOME/../signature.asc" "$work/signature" || exit 1
    cat "$work/status"
    ;;
  *) exit 1 ;;
esac
EOF
chmod +x "$work/bin/gpg"
cp "$signers" "$work/keys"
fixture_git cat-file tag v0.10.0 >"$work/payload"
printf '%s\n' '-----BEGIN PGP SIGNATURE-----' '' fixture '-----END PGP SIGNATURE-----' >"$work/signature"
object=$(cat "$work/payload" "$work/signature" | fixture_git mktag)
fixture_git update-ref refs/tags/v0.10.0 "$object"
for status in EXPSIG EXPKEYSIG REVKEYSIG KEYREVOKED NO_PUBKEY BADSIG VALIDSIG; do
  printf '[GNUPG:] %s fixture\n' GOODSIG VALIDSIG "$status" >"$work/status"
  refuse 'is not trusted' --yes --version 0.10.0
done
printf '[GNUPG:] %s fixture\n' VALIDSIG >"$work/status"
refuse 'is not trusted' --yes --version 0.10.0
[ ! -e "$work/executed" ] || fail 'an unsigned release was run'
pass 'public releases without a trusted signature are refused'
printf '[GNUPG:] %s fixture\n' GOODSIG VALIDSIG >"$work/status"
update 0 --yes --version 0.10.0
editor_is 0.10.0
pass 'only a trusted OpenPGP signature over the exact release tag allows installation'

[ "$releases_before" = "$(
  repository=$releases
  fixture_git for-each-ref
  fixture_git status --porcelain
)" ] ||
  fail 'the source repository changed'
[ ! -e "$work/installer ran" ] || fail 'an update ran install.sh'
[ ! -e "$work/network.log" ] || fail "git was given a URL: $(cat "$work/network.log")"
[ ! -e "$TOMORI_TEST_LOG" ] || fail "an external tool was run: $(cat "$TOMORI_TEST_LOG")"
# Neovim keeps an empty directory per user; everything below it must be gone.
if [ -n "$(find "$TMPDIR" -mindepth 2)" ] || [ -n "$(find "$TMPDIR" -mindepth 1 ! -name 'nvim.*')" ]; then
  fail "temporary files were left: $(find "$TMPDIR" -mindepth 1)"
fi
pass 'nothing is left behind and nothing uses the network'

printf '%d tests passed\n' "$passed"
