#!/bin/sh
# Tests of the tool setup, ./install.sh --install-deps and the offers
# made by a plain ./install.sh, and of the options that accept the terms and the
# license. No real package manager or sudo can be reached:
# the installer is a copy whose system paths lead to fakes, PATH holds only fakes
# and two harmless tools, and the whole run cannot gain privileges. Prompts are
# answered in a real pseudoterminal provided by Neovim. The setup of language
# tools is replaced by a script that only records how it was called.
set -eu

# These back up the rewritten paths: sudo refuses to work without new privileges,
# and a private network namespace has no route to a package repository.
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
# The installer resolves its own path, so expected paths must be resolved too.
work=$(CDPATH='' cd -- "$(mktemp -d)" && pwd -P)
trap 'rm -rf -- "$work"' EXIT
trap 'exit 1' HUP INT TERM
case $work in
*[!A-Za-z0-9/._-]*)
  echo 'dependencies.sh: TMPDIR must be a plain path; it is written into a script.' >&2
  exit 1
  ;;
esac

LC_ALL=C.UTF-8
export LC_ALL
unset NVIM NVIM_BIN VIMINIT EXINIT VIMRUNTIME VIM
passed=0
output=$work/output.txt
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

# Runs a command in a terminal. Arguments: the expected answer to the prompt, or
# "-" when no prompt may appear, and the command. Exits with the command's status,
# or with 124 to 126 when the conversation went differently.
cat >"$work/terminal.lua" <<'EOF'
local answer = table.remove(arg, 1)
local text, problem, answered = '', nil, false
local job
job = vim.fn.jobstart(vim.list_slice(arg, 1), {
  pty = true,
  env = { TERM = vim.env.TOMORI_TEST_TERM, NVIM = '' },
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

# Creates a simulated system without Neovim, Git and ripgrep, and with every
# package manager. Argument: the contents of os-release.
sandbox() {
  box=$work/box
  rm -rf -- "$box"
  system=$box/system
  installer="$box/source tree/install.sh"
  mkdir -p "$box/source tree/installer" "$box/bin" "$box/home" "$system/etc" "$system/usr/bin"
  cat - "$root/tests/fakes/dependencies" >"$box/fake" <<'EOF'
#!/bin/sh
case "${0##*/} $*" in
'nvim --clean --noplugin -n -i NONE -l '*'/source tree/installer/toolchain.lua selection')
  cat "$TOMORI_TEST_BOX/selection"
  exit "$(cat "$TOMORI_TEST_BOX/selection.status")"
  ;;
esac
EOF
  chmod +x "$box/fake"
  cat >"$box/source tree/installer/provision.sh" <<'EOF'
printf '%s|' "$@" >>"$TOMORI_TEST_BOX/provision.log"
echo >>"$TOMORI_TEST_BOX/provision.log"
[ "$1" = dry-run ] || [ -t 0 ] || echo 'no terminal' >>"$TOMORI_TEST_BOX/provision.log"
exit "$(cat "$TOMORI_TEST_BOX/provision.status")"
EOF
  for name in id sudo apt-get dnf pacman; do ln -s "$box/fake" "$system/usr/bin/$name"; done
  for name in cat dirname; do ln -s "$(command -v "$name")" "$box/bin/$name"; done
  ln -s "$box/fake" "$box/bin/uname"
  printf '%s\n' "$1" >"$system/etc/os-release"
  echo 1000 >"$box/uid"
  echo 0 >"$box/manager.status"
  echo 0 >"$box/screens.status"
  echo 0 >"$box/selection.status"
  echo 0 >"$box/provision.status"
  echo 'python,go off' >"$box/selection"
  echo 'NVIM v0.12.0' >"$box/packaged.version"
  : >"$box/calls.log"
  : >"$box/nvim.log"
  : >"$box/provision.log"

  cp "$root/install.sh" "$installer"
  sed -e "s|^safe_path=/usr/.*|safe_path=$system/path|" -e "s|/opt/homebrew|$system&|g" \
    -e "s|/usr/bin/|$system&|g" -e "s|/etc/os-release|$system&|g" \
    "$root/installer/dependencies.sh" >"$box/source tree/installer/dependencies.sh"
  # A system path that was not rewritten could reach the real system.
  if sed -e 's|^#!/bin/sh$||' -e 's|^  /bin/sh "||' -e 's|^ */opt/homebrew/bin on PATH;||' \
    "$installer" "$box/source tree/installer/dependencies.sh" |
    grep -E '(^|[^A-Za-z0-9._-])/(usr|etc|bin|sbin|opt)([^A-Za-z0-9]|$)' >"$output"; then
    fail 'a system path is not redirected to the fakes'
  fi
}

# Adds tools to the simulated system. "nvim" is current unless changed later.
has() {
  for name; do ln -s "$box/fake" "$box/bin/$name"; done
  echo 'NVIM v0.12.0' >"$box/nvim.version"
}

# Arguments: the wanted status and the command. There is no terminal.
expect() {
  wanted=$1
  shift
  actual=0
  timeout 30 env PATH="$box/bin" HOME="$box/home" TOMORI_TEST_BOX="$box" \
    "$@" >"$output" 2>&1 </dev/null || actual=$?
  [ "$actual" -eq "$wanted" ] || fail "exit $actual instead of $wanted: $*"
}

# Arguments: the wanted status, the answer or "-", and the command.
terminal() {
  wanted=$1
  shift
  expect "$wanted" TOMORI_TEST_TERM="${terminal_type:-xterm-256color}" NVIM_LOG_FILE=/dev/null \
    "$nvim" --clean --headless -n -l "$work/terminal.lua" "$@"
}

shows() {
  grep -qF -- "$1" "$output" || fail "missing output: $1"
}

# Compares the package manager and sudo calls with the arguments, one per line.
calls() {
  wanted=$(for call; do printf '%s\n' "$call"; done)
  [ "$(cat "$box/calls.log")" = "$wanted" ] || fail "unexpected calls instead of: $wanted"
}

# Compares the Neovim starts, other than version checks, in the same way.
starts() {
  wanted=$(for call; do printf '%s\n' "$call"; done)
  [ "$(cat "$box/nvim.log")" = "$wanted" ] || fail "unexpected starts: $(cat "$box/nvim.log")"
}

# Compares the calls of the language tool setup in the same way.
provisions() {
  wanted=$(for call; do printf '%s\n' "$call"; done)
  [ "$(cat "$box/provision.log")" = "$wanted" ] ||
    fail "unexpected language setup: $(cat "$box/provision.log")"
}

# The planned command is the only line that starts with a path to a fake.
plans() {
  actual=$(sed -n "s|^  $system/usr/bin/|  |p" "$output" | sed "s|$system/usr/bin/||g; s|^  ||")
  [ "$actual" = "$1" ] || fail "planned \"$actual\" instead of \"$1\""
}

sandbox ID=debian
for option in --tui --check --non-interactive '--profile minimal' '--languages=ruby' \
  '--languages go,,c' '--languages go,none' '--languages *' --languages=; do
  # shellcheck disable=SC2086 # An option and its value are separate arguments.
  terminal 2 - "$installer" --install-deps $option
done
expect 2 "$installer" --install-deps=git
expect 2 "$installer" --install-deps git
expect 0 "$installer" --help
shows '--install-deps'
expect 2 "$installer" --install-deps
# shellcheck disable=SC2016 # The inner shell expands these.
for redirection in '"$0" --install-deps </dev/null' '"$0" --install-deps | cat; exit 2' \
  'echo install | "$0" --install-deps'; do
  terminal 2 - /bin/sh -c "$redirection" "$installer"
done
calls
starts
provisions
pass '--install-deps is exclusive and needs a terminal'

for case in 'debian:apt-get install' 'ubuntu:apt-get install' 'fedora:dnf install' \
  'arch:pacman -S --needed'; do
  command=${case#*:}
  sandbox "ID=\"${case%%:*}\""
  expect 0 "$installer" --install-deps --dry-run
  plans "sudo -- $command neovim git ripgrep"
  expect 0 "$installer" --dry-run --install-deps
  calls
  terminal 0 install "$installer" --install-deps
  plans "sudo -- $command neovim git ripgrep"
  calls "sudo -- $system/usr/bin/$command neovim git ripgrep" "$command neovim git ripgrep"
  # Nothing is left to do, so there is no prompt and no further call.
  terminal 0 - "$installer" --install-deps
  calls "sudo -- $system/usr/bin/$command neovim git ripgrep" "$command neovim git ripgrep"
done
pass 'each distribution uses its package manager after confirmation'

sandbox ID=debian
echo 0 >"$box/uid"
has nvim git
terminal 0 install "$installer" --install-deps
calls 'apt-get install ripgrep'
pass 'only missing packages are installed, and root needs no sudo'

for answer in '' y yes Install 'install ' 'install git' EOF; do
  sandbox ID=debian
  terminal 0 "$answer" "$installer" --install-deps
  calls
  provisions
done
pass 'any answer other than "install" installs nothing'

for release in 'ID=linuxmint
ID_LIKE=debian' 'ID=' 'NAME=debian' "ID=\$(echo debian; >'$work/evaluated')" \
  "ID=\"debian\"; >'$work/evaluated'"; do
  sandbox "$release"
  expect 1 "$installer" --install-deps --dry-run
  terminal 1 - "$installer" --install-deps
  calls
done
[ ! -e "$work/evaluated" ] || fail 'os-release was evaluated'
sandbox ID=debian
rm "$system/etc/os-release"
terminal 1 - "$installer" --install-deps
for tool in sudo apt-get; do
  sandbox ID=debian
  rm "$system/usr/bin/$tool"
  # A program of that name on PATH is not a substitute.
  ln -s "$box/fake" "$box/bin/$tool"
  terminal 1 - "$installer" --install-deps
  calls
done
pass 'unsupported systems are refused without a prompt'

sandbox ID=debian
has nvim git rg
for version in 0.12.0 0.12.0-dev-1+gabc 0.100.0 1.0.0; do
  echo "NVIM v$version" >"$box/nvim.version"
  expect 0 "$installer" --install-deps --dry-run
  plans ''
done
for version in 'NVIM v0.11.9' 'NVIM v0.9.5' 'NVIM v0.1' 'NVIM vX.Y' 'something else' ''; do
  echo "$version" >"$box/nvim.version"
  expect 0 "$installer" --install-deps --dry-run
  plans 'sudo -- apt-get install neovim'
done
expect 1 NVIM_BIN=/opt/nvim "$installer" --install-deps --dry-run
pass 'an old or unreadable Neovim is replaced unless NVIM_BIN is set'

for problem in manager.status packaged.version 'no install'; do
  sandbox ID=debian
  case $problem in
  manager.status) echo 100 >"$box/$problem" ;;
  packaged.version) echo 'NVIM v0.10.4' >"$box/$problem" ;;
  *) : >"$box/$problem" ;;
  esac
  terminal 1 install "$installer" --install-deps
  calls "sudo -- $system/usr/bin/apt-get install neovim git ripgrep" \
    'apt-get install neovim git ripgrep'
  provisions
done
pass 'a failed or insufficient installation is reported'

sandbox ID=debian
terminal 0 install "$installer" --install-deps
provisions 'install|python,go|off|'
sandbox ID=debian
has nvim git rg
terminal 0 - "$installer" --install-deps
terminal 0 - "$installer" --install-deps --languages typescript,c,python,c
terminal 0 - "$installer" --languages=none --install-deps
expect 0 "$installer" --install-deps --dry-run --languages=rust
echo 'none on' >"$box/selection"
expect 0 "$installer" --install-deps --dry-run
calls
starts
provisions 'install|python,go|off|' 'install|python,c,typescript|off|' 'install|none|off|' \
  'dry-run|rust|off|' 'dry-run|none|on|'
pass 'language tools follow the installed profile or --languages'

sandbox ID=debian
expect 0 "$installer" --install-deps --dry-run
provisions
has nvim
expect 0 "$installer" --install-deps --dry-run
provisions 'dry-run|python,go|off|'
calls
pass 'a preview lists language tools once Neovim works'

sandbox ID=debian
has nvim git rg
echo 1 >"$box/provision.status"
terminal 1 - "$installer" --install-deps
shows 'The system packages are in place, but the language tools are incomplete.'
provisions 'install|python,go|off|'
echo 1 >"$box/selection.status"
terminal 1 - "$installer" --install-deps
terminal 1 - "$installer" --install-deps --languages go
echo 0 >"$box/selection.status"
echo 'unexpected' >"$box/selection"
terminal 1 - "$installer" --install-deps
provisions 'install|python,go|off|'
pass 'incomplete language tools and unreadable profiles are reported'

for state in missing old; do
  for answer in no install; do
    sandbox ID=debian
    if [ "$state" = old ]; then
      has nvim
      echo 'NVIM v0.11.9' >"$box/nvim.version"
    fi
    if [ "$answer" = no ]; then
      terminal 1 no "$installer"
      calls
      starts
    else
      terminal 0 install "$installer"
      # Git and ripgrep are missing as well, but are not required for setup.
      calls "sudo -- $system/usr/bin/apt-get install neovim" 'apt-get install neovim'
      starts 'manager validate' screens
    fi
    provisions
  done
done
pass 'a plain start offers only Neovim and continues with setup'

sandbox ID=debian
for option in --tui --check --dry-run --non-interactive; do
  terminal 1 - "$installer" "$option"
done
terminal_type=dumb
terminal 1 - "$installer"
terminal_type=
expect 1 "$installer"
calls
has nvim
for option in --check --dry-run --non-interactive; do
  terminal 0 - "$installer" "$option"
done
expect 0 "$installer"
calls
provisions
pass 'other modes never offer packages'

for status in 0 1 10 41 43; do
  sandbox ID=debian
  has nvim
  echo "$status" >"$box/screens.status"
  case $status in 0 | 10) wanted=0 ;; *) wanted=1 ;; esac
  terminal "$wanted" - "$installer"
  calls
  provisions
done
for answer in no install; do
  sandbox ID=debian
  has nvim
  echo 42 >"$box/screens.status"
  terminal 0 "$answer" "$installer"
  plans 'sudo -- apt-get install git ripgrep'
  starts 'manager validate' screens 'manager status'
  if [ "$answer" = no ]; then
    calls
    provisions
  else
    calls "sudo -- $system/usr/bin/apt-get install git ripgrep" 'apt-get install git ripgrep'
    provisions 'install|python,go|off|'
  fi
done
echo 42 >"$box/screens.status"
terminal 0 - "$installer"
provisions 'install|python,go|off|' 'install|python,go|off|'
pass 'only the request from the setup screens sets up all tools'

# Creates a sandbox with all documents. Only the check of a document runs in the
# real Neovim; the manager stays simulated and logs what would be installed.
documents() {
  sandbox ID=debian
  has nvim git rg
  rm "$box/bin/nvim"
  mkdir "$box/real"
  ln -s "$box/fake" "$box/real/nvim"
  cat >"$box/bin/nvim" <<EOF
#!/bin/sh
case \$* in
*installer/agreements.lua*) exec '$nvim' "\$@" ;;
esac
exec '$box/real/nvim' "\$@"
EOF
  chmod +x "$box/bin/nvim"
  cp "$root/installer/agreements.lua" "$box/source tree/installer/"
  mkdir "$box/source tree/installer/legal"
  echo 'Terms of use' >"$box/source tree/$terms"
  echo '이용 약관' >"$box/source tree/$korean_terms"
  echo 'License text' >"$box/source tree/LICENSE"
}

terms=installer/legal/TERMS.md
korean_terms=installer/legal/TERMS.ko.md
documents
expect 0 "$installer" --help
shows '--accept-terms'
shows '--accept-license'
for options in '' --accept-terms --accept-license; do
  # shellcheck disable=SC2086 # No option must not become an empty argument.
  expect 1 "$installer" --non-interactive $options
  case $options in
  --accept-terms) shows 'LICENSE has not been accepted' ;;
  *) shows "$terms has not been accepted" ;;
  esac
done
expect 1 "$installer"
terminal_type=dumb
terminal 1 - "$installer"
terminal_type=
starts
expect 0 "$installer" --non-interactive --accept-license --accept-terms
starts "manager install non-interactive $box/source tree"
pass 'an automated installation needs the option of each document'

for present in $terms:--accept-terms $korean_terms:--accept-terms LICENSE:--accept-license; do
  documents
  for document in "$terms" "$korean_terms" LICENSE; do
    [ "$document" = "${present%%:*}" ] || rm "$box/source tree/$document"
  done
  expect 1 "$installer" --non-interactive
  starts
  expect 0 "$installer" --non-interactive "${present#*:}"
done
documents
rm -r "$box/source tree/installer/legal" "$box/source tree/LICENSE"
expect 0 "$installer" --non-interactive
expect 0 "$installer" --non-interactive --accept-terms --accept-license
pass 'only documents that exist need acceptance'

documents
for option in --accept-terms --accept-license; do
  for mode in '' --check --dry-run --tui --install-deps '--install-deps --dry-run' \
    '--install-deps --non-interactive'; do
    # shellcheck disable=SC2086 # A mode can be several arguments or none.
    terminal 2 - "$installer" $mode "$option"
  done
  expect 2 "$installer" --non-interactive "$option=yes"
done
starts
calls
expect 0 "$installer" --check
expect 0 "$installer" --dry-run
expect 0 "$installer" --install-deps --dry-run
starts "manager install check $box/source tree" "manager install dry-run $box/source tree"
pass 'acceptance belongs only to --non-interactive'

for document in "$terms" "$korean_terms" LICENSE; do
  for problem in link dangling directory empty blank binary unreadable; do
    documents
    target="$box/source tree/$document"
    mv "$target" "$box/document"
    case $problem in
    link) ln -s "$box/document" "$target" ;;
    dangling) ln -s "$box/missing" "$target" ;;
    directory) mkdir "$target" ;;
    empty) : >"$target" ;;
    blank) printf ' \n\n' >"$target" ;;
    binary) printf 'text\377\n' >"$target" ;;
    unreadable)
      echo text >"$target"
      chmod 000 "$target"
      # Root can read every file, so the case does not exist there.
      [ ! -r "$target" ] || continue
      ;;
    esac
    expect 1 "$installer" --non-interactive --accept-terms --accept-license
    shows "$document is not a regular, readable text file"
    starts
    expect 1 "$installer" --non-interactive
    expect 0 "$installer" --check
  done
done
pass 'a document that cannot be shown cannot be accepted'

printf '%d tests passed\n' "$passed"
