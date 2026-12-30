#!/bin/sh
# Tests of the choco-pi setup, installer/agent.sh. Git, the upstream installer,
# checksums and the user id are fakes, PATH holds nothing else but harmless tools,
# and HOME is temporary. Prompts are answered in a pseudoterminal from Neovim.
set -eu

# These back up the fakes: there is no route to a network and no way to gain
# privileges, even if a real program were reached by mistake.
if [ -z "${TOMORI_TEST_CONFINED-}" ]; then
  TOMORI_TEST_CONFINED=1
  export TOMORI_TEST_CONFINED
  if unshare --user --net --map-current-user setpriv --no-new-privs true 2>/dev/null; then
    exec unshare --user --net --map-current-user setpriv --no-new-privs sh "$0" "$@"
  elif setpriv --no-new-privs true 2>/dev/null; then
    exec setpriv --no-new-privs sh "$0" "$@"
  fi
fi

root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
nvim=$(command -v "${NVIM_BIN:-nvim}")
work=$(CDPATH='' cd -- "$(mktemp -d)" && pwd -P)
trap 'rm -rf -- "$work"' EXIT
trap 'exit 1' HUP INT TERM
case $work in
*[!A-Za-z0-9/._-]*)
  echo 'agent_setup.sh: TMPDIR must be a plain path; it is written into a script.' >&2
  exit 1
  ;;
esac
unset NVIM NVIM_BIN VIMINIT EXINIT VIMRUNTIME VIM

url=https://github.com/TomoriLab/choco-pi.git
commit=b3a3af4e41de2377c712fca915602c94f9953cec
sha256=c5c84a74867eb44c4d045262ae6e93ab9d3927fca78442431ee8e2af619ccef9
box=$work/box
output=$work/output.txt
passed=0
: >"$output"

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  sed 's/^/  | /' "$output" >&2
  [ ! -s "$box/calls.log" ] || sed 's/^/  call: /' "$box/calls.log" >&2
  exit 1
}

pass() {
  passed=$((passed + 1))
  printf 'ok %d - %s\n' "$passed" "$1"
}

# Arguments: the expected answer or "-" when no prompt may appear, and the
# command. Exits with its status, or 124 to 126 if the conversation went wrong.
cat >"$work/terminal.lua" <<'EOF'
local answer = table.remove(arg, 1)
local text, problem, answered = '', nil, false
local job
job = vim.fn.jobstart(vim.list_slice(arg, 1), {
  pty = true,
  on_stdout = function(_, data)
    text = text .. table.concat(data, '\n')
    if answered or not text:find('Type install to continue: ', 1, true) then
      return
    end
    answered = true
    if answer == '-' then
      problem = 126
      vim.fn.jobstop(job)
    else
      vim.fn.chansend(job, answer == 'EOF' and '\4' or answer .. '\r')
    end
  end,
})
local status = vim.fn.jobwait({ job }, 20000)[1]
if status == -1 then
  vim.fn.jobstop(job)
  problem = 124
elseif answer ~= '-' and not answered then
  problem = 125
end
io.stdout:write((text:gsub('\r', '')))
os.exit(problem or status)
EOF

# Creates an empty HOME and the fakes. The script under test clears its
# environment, so the fakes contain the path of the sandbox.
sandbox() {
  rm -rf -- "$box"
  mkdir -p "$box/bin" "$box/home" "$box/tmp"
  : >"$box/calls.log"
  echo 1000 >"$box/uid"
  echo 2.55.0 >"$box/git.version"
  echo x86_64 >"$box/machine"
  echo Linux >"$box/kernel"
  : >"$box/glibc"
  echo "$commit" >"$box/fetched"
  echo "$commit" >"$box/head"
  : >"$box/failing"
  for name in cat dirname env mkdir mktemp rm sed sh tar; do
    ln -s "$(command -v "$name")" "$box/bin/$name"
  done
  cat >"$box/upstream" <<EOF
box=$box
EOF
  cat >>"$box/upstream" <<'EOF'
{
  printf 'upstream'
  printf ' %s' "$@"
  echo
} >>"$box/calls.log"
env >"$box/upstream.env"
[ ! -t 0 ] || echo terminal >>"$box/upstream.env"
mkdir -p "$HOME/.choco-pi/app"
case $(cat "$box/failing") in
upstream) exit 7 ;;
launcher) exit 0 ;;
esac
mkdir -p "$HOME/.local/bin"
echo '#!/bin/sh' >"$HOME/.choco-pi/app/launcher"
chmod +x "$HOME/.choco-pi/app/launcher"
ln -s "$HOME/.choco-pi/app/launcher" "$HOME/.local/bin/choco-pi"
EOF
  ln -s "$(command -v chmod)" "$box/bin/chmod"
  ln -s "$(command -v ln)" "$box/bin/ln"
  cp "$box/upstream" "$box/served"
  cat >"$box/fake" <<EOF
#!/bin/sh
box=$box
pinned=$sha256
EOF
  cat >>"$box/fake" <<'EOF'
name=${0##*/}
case $name in
id) cat "$box/uid"; exit ;;
getconf) [ -e "$box/glibc" ]; exit ;;
uname)
  if [ "$1" = -s ]; then cat "$box/kernel"; else cat "$box/machine"; fi
  exit
  ;;
sha256sum | shasum)
  [ "$name $*" = 'sha256sum ' ] || [ "$name $*" = 'shasum -a 256' ] || exit 97
  # Only the approved fixture has the known checksum.
  if [ "$(cat)" = "$(cat "$box/upstream")" ]; then echo "$pinned  -"; else echo "0000  -"; fi
  exit
  ;;
esac
[ "$name $*" != 'git --version' ] || { echo "git version $(cat "$box/git.version")"; exit; }
printf '%s %s\n' "$name" "$*" >>"$box/calls.log"
[ "$name" = git ] || exit 99
env >"$box/git.env"
case " $* " in
*" $(cat "$box/failing") "*) exit 128 ;;
' init '*) for path; do :; done; mkdir "$path" ;;
*' remote add origin '* | *' fetch '*) ;;
*' rev-parse --verify FETCH_HEAD ') cat "$box/fetched" ;;
*' rev-parse --verify HEAD ') cat "$box/head" ;;
*' cat-file blob '*) cat "$box/served" ;;
*) exit 98 ;;
esac
EOF
  chmod +x "$box/fake"
  for name in id uname getconf sha256sum git curl wget sudo node npm npx pnpm; do
    ln -s "$box/fake" "$box/bin/$name"
  done
}

# Arguments: the wanted status and the command. There is no terminal.
expect() {
  wanted=$1
  shift
  actual=0
  timeout 30 env PATH="$box/bin" HOME="$box/home" TMPDIR="$box/tmp" LC_ALL=C.UTF-8 \
    GITHUB_TOKEN=synthetic-value GIT_SSL_NO_VERIFY=1 GIT_ASKPASS=/nonexistent \
    CHOCO_PI_HOME=/nonexistent CHOCO_PI_NPM_REGISTRY=http://mirror.invalid \
    NODE_OPTIONS=--invalid commit=other source_url=other "$@" >"$output" 2>&1 </dev/null || actual=$?
  [ "$actual" -eq "$wanted" ] || fail "exit $actual instead of $wanted: $*"
  # The temporary directory of the script must be gone in every case.
  [ -z "$(ls -A "$box/tmp")" ] || fail 'temporary files remain'
}

agent() {
  wanted=$1
  shift
  expect "$wanted" /bin/sh "$root/installer/agent.sh" "$@"
}

# Arguments: the wanted status, the answer or "-", and arguments for the script.
terminal() {
  wanted=$1 answer=$2
  shift 2
  # Neovim otherwise keeps nvim.<user> in the installer's temporary directory.
  [ -d "$box/runtime" ] || mkdir -m 700 "$box/runtime"
  expect "$wanted" NVIM_LOG_FILE=/dev/null XDG_STATE_HOME="$box/state" TERM=xterm \
    XDG_RUNTIME_DIR="$box/runtime" \
    "$nvim" --clean --headless -n -i NONE -l "$work/terminal.lua" "$answer" \
    /bin/sh "$root/installer/agent.sh" "$@"
}

shows() {
  grep -F -e "$1" "$output" >/dev/null || fail "missing from the output: $1"
}

called() {
  grep -F -e "$1" "$box/calls.log" >/dev/null || fail "not called: $1"
}

quiet() {
  [ ! -s "$box/calls.log" ] || fail 'a program was called'
}

untouched() {
  quiet
  [ -z "$(ls -A "$box/home")" ] || fail 'HOME was changed'
}

not_run() {
  ! grep '^upstream' "$box/calls.log" >/dev/null || fail 'the upstream installer ran'
}

sandbox
agent 0 --dry-run
shows "$url"
shows "$commit"
shows "$sha256"
shows "--home $box/home/.choco-pi --bin-dir $box/home/.local/bin"
shows 'Preview only; nothing was installed.'
untouched
expect 0 LC_ALL=ko_KR.UTF-8 /bin/sh "$root/installer/agent.sh" --dry-run
shows '미리보기이므로'
untouched
pass 'a preview names the source and changes nothing'

for arguments in --yes install '--dry-run extra'; do
  # shellcheck disable=SC2086
  agent 2 $arguments
done
agent 2 ''
untouched
pass 'other arguments are refused'

agent 1
shows 'needs a controlling terminal'
untouched
pass 'an installation without a terminal is refused'

for answer in no '' y Install 'install now' EOF; do
  terminal 0 "$answer"
  shows 'Cancelled; choco-pi was not installed.'
  untouched
done
pass 'only the typed word install continues'

terminal 0 install
shows 'choco-pi is installed:'
cat >"$work/expected" <<EOF
git init --quiet --template= --initial-branch=main SOURCE
git -C SOURCE remote add origin $url
git -C SOURCE fetch --quiet --no-tags --depth=1 --filter=blob:none origin $commit
git -C SOURCE rev-parse --verify FETCH_HEAD
git -C SOURCE cat-file blob $commit:install.sh
upstream --source $url --rev $commit --home $box/home/.choco-pi --bin-dir $box/home/.local/bin
git -C $box/home/.choco-pi/app rev-parse --verify HEAD
EOF
sed "s|$box/tmp/tomori-agent\.[A-Za-z0-9]*/source|SOURCE|g" "$box/calls.log" >"$work/actual"
cmp -s "$work/expected" "$work/actual" || fail 'the calls differ from the fixed sequence'
pass 'the pinned commit is fetched, checked and installed'

for file in "$box/git.env" "$box/upstream.env"; do
  for setting in GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_TERMINAL_PROMPT=0 \
    GIT_ALLOW_PROTOCOL=https GIT_CONFIG_COUNT=4 GIT_CONFIG_KEY_0=core.hooksPath \
    GIT_CONFIG_VALUE_0=/dev/null GIT_CONFIG_KEY_2=http.followRedirects GIT_CONFIG_VALUE_2=false; do
    grep -Fx "$setting" "$file" >/dev/null || fail "missing setting: $setting"
  done
  if grep -E '^(GITHUB_TOKEN|GIT_SSL_NO_VERIFY|GIT_ASKPASS|CHOCO_PI_|NODE_OPTIONS)' "$file" >"$output"; then
    fail 'an unwanted variable was passed on'
  fi
done
grep -Fx "HOME=$box/home" "$box/upstream.env" >/dev/null || fail 'upstream got another HOME'
! grep -Fx terminal "$box/upstream.env" >/dev/null || fail 'upstream could ask questions'
pass 'configuration, secrets and prompts are kept away from Git and upstream'

: >"$box/calls.log"
agent 0
shows "already installed: $box/home/.local/bin/choco-pi"
quiet
sandbox
ln -s "$box/fake" "$box/bin/choco-pi"
terminal 0 -
shows "already installed: $box/bin/choco-pi"
untouched
pass 'an installed choco-pi is found on PATH and in ~/.local/bin without running it'

for state in home home-link launcher launcher-link local-link bin-link bin-file; do
  sandbox
  mkdir "$box/elsewhere"
  case $state in
  home)
    mkdir "$box/home/.choco-pi"
    echo kept >"$box/home/.choco-pi/file"
    ;;
  home-link) ln -s "$box/elsewhere" "$box/home/.choco-pi" ;;
  launcher)
    mkdir -p "$box/home/.local/bin"
    echo kept >"$box/home/.local/bin/choco-pi"
    ;;
  launcher-link)
    mkdir -p "$box/home/.local/bin"
    ln -s /nonexistent "$box/home/.local/bin/choco-pi"
    ;;
  local-link) ln -s "$box/elsewhere" "$box/home/.local" ;;
  bin-link)
    mkdir "$box/home/.local"
    ln -s "$box/elsewhere" "$box/home/.local/bin"
    ;;
  bin-file)
    mkdir "$box/home/.local"
    echo kept >"$box/home/.local/bin"
    ;;
  esac
  before=$(ls -lR "$box/home" "$box/elsewhere")
  agent 1 --dry-run
  terminal 1 -
  quiet
  [ "$(ls -lR "$box/home" "$box/elsewhere")" = "$before" ] || fail "changed: $state"
done
pass 'existing files and symbolic links are refused and kept'

sandbox
echo 0 >"$box/uid"
terminal 1 -
shows 'without root or sudo'
untouched
sandbox
echo 2.31.9 >"$box/git.version"
terminal 1 -
shows 'Git 2.32 or later'
untouched
sandbox
echo riscv64 >"$box/machine"
terminal 1 -
untouched
sandbox
rm "$box/glibc"
terminal 1 -
shows 'based on glibc'
untouched
sandbox
rm "$box/bin/git" "$box/bin/curl" "$box/bin/wget"
terminal 1 -
shows 'missing: git curl.'
untouched
sandbox
expect 1 HOME=relative /bin/sh "$root/installer/agent.sh" --dry-run
shows 'HOME must be'
untouched
pass 'root, an unsuitable system and missing programs are refused before the prompt'

# macOS has no glibc, and older releases have no sha256sum.
apple_silicon() {
  sandbox
  echo Darwin >"$box/kernel"
  echo arm64 >"$box/machine"
  rm "$box/glibc" "$box/bin/sha256sum"
  ln -s "$box/fake" "$box/bin/shasum"
}
apple_silicon
agent 0 --dry-run
shows "$sha256"
untouched
terminal 0 no
untouched
terminal 0 install
shows 'choco-pi is installed:'
called "upstream --source $url --rev $commit"
apple_silicon
echo '# changed' >>"$box/served"
terminal 1 install
shows 'does not match its known SHA-256'
not_run
apple_silicon
rm "$box/bin/shasum"
terminal 1 -
shows 'missing: shasum.'
untouched
apple_silicon
echo x86_64 >"$box/machine"
terminal 1 -
shows Rosetta
untouched
pass 'Apple Silicon is supported with shasum, and Intel or Rosetta is refused'

for step in init remote fetch cat-file; do
  sandbox
  echo "$step" >"$box/failing"
  terminal 1 install
  shows 'could not be downloaded'
  not_run
done
sandbox
echo 0000000000000000000000000000000000000000 >"$box/fetched"
terminal 1 install
shows 'could not be downloaded'
not_run
sandbox
echo '# changed' >>"$box/served"
terminal 1 install
shows 'does not match its known SHA-256'
not_run
[ -z "$(ls -A "$box/home")" ] || fail 'HOME was changed'
pass 'a failed download, another commit or a changed installer never runs'

sandbox
echo upstream >"$box/failing"
terminal 1 install
shows 'failed with status 7'
shows 'Nothing was removed.'
[ -d "$box/home/.choco-pi/app" ] || fail 'the partial installation was removed'
sandbox
echo launcher >"$box/failing"
terminal 1 install
shows 'expected commit or command is missing'
sandbox
echo 1111111111111111111111111111111111111111 >"$box/head"
terminal 1 install
shows 'expected commit or command is missing'
pass 'a failed or incomplete installation is reported and left in place'

! grep -E '^(sudo|curl|wget|node|npm|npx|pnpm) ' "$box/calls.log" >/dev/null ||
  fail 'a program outside the plan was called'
printf '%d agent setup tests passed\n' "$passed"
