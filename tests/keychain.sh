#!/bin/sh
# Tests the macOS Keychain helper without a keychain, a dialog, or a real key.
# The helper runs as a copy whose system tools are replaced. On macOS its program
# also runs in a small host that loads the system JavaScript component and defines
# imitation keychain functions, so argument passing is tested for real.
set -eu

root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
source=$root/lua/tomori/security/keychain.sh
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
trap 'exit 1' HUP INT TERM
mkdir "$scratch/bin" "$scratch/home" "$scratch/state"
HOME=$scratch/home
XDG_CONFIG_HOME=$HOME XDG_DATA_HOME=$HOME XDG_STATE_HOME=$HOME XDG_CACHE_HOME=$HOME
TMPDIR=$scratch
export HOME XDG_CONFIG_HOME XDG_DATA_HOME XDG_STATE_HOME XDG_CACHE_HOME TMPDIR
state=$scratch/state
helper=$scratch/keychain.sh

fail() {
  echo "keychain test failed: $*" >&2
  exit 1
}

# Code lines only, because comments may name the things that are checked for.
code() {
  sed -E '/^[[:space:]]*(#|\/\/)/d' "$1"
}

# The shipped helper must not contain a way to replace a tool or leak a key.
code "$source" >"$scratch/code"
for word in /usr/bin/security eval mktemp doShellScript console.log dumpKeychain \
  SecKeychainSearch SecItem SecKeychainDelete SecKeychainSetDefault; do
  ! grep -F -- "$word" "$scratch/code" >/dev/null || fail "the helper uses $word"
done
[ "$(grep -c '^  /usr/bin/osascript -l JavaScript - ' "$scratch/code")" = 1 ] ||
  fail 'the helper must start osascript exactly once by its absolute path'
[ "$(grep -c "<<'JXA'" "$scratch/code")" = 1 ] || fail 'the program must be static'

# Renaming every keychain function makes a call to the real one impossible, even
# when the imitation is missing: binding an unknown name is an error.
sed -e "s|/usr/bin/uname|$scratch/bin/uname|g" \
  -e "s|/usr/bin/osascript|$scratch/bin/osascript|g" \
  -e 's|/System/Library/Frameworks/Security.framework/Security|/nonexistent|g' \
  -e 's/SecKeychain/FakeKeychain/g' \
  -e 's/Application\.currentApplication()/fakeApplication()/g' "$source" >"$helper"
if grep -E '/usr/bin/(osascript|uname|security)|Security\.framework|SecKeychain|SecItem|currentApplication' "$helper"; then
  fail 'the test copy can still reach a real service'
fi

cat >"$scratch/bin/uname" <<EOF
#!/bin/sh
case \$1 in
-s) sed -n 1p "$state/system" ;;
-m) sed -n 2p "$state/system" ;;
esac
EOF
printf 'Darwin\narm64\n' >"$state/system"

# Stands in for osascript and records everything it was given.
cat >"$scratch/bin/osascript" <<EOF
#!/bin/sh
echo called >>"$state/calls"
printf '%s\n' "\$@" >"$state/arguments"
/usr/bin/env >"$state/environment"
/bin/cat >"$state/program"
echo diagnostic >&2
if [ -e "$state/signal" ]; then
  kill -ALRM \$\$
fi
exit "\$(/bin/cat "$state/exit")"
EOF
chmod +x "$scratch/bin/uname" "$scratch/bin/osascript"

# Runs the copy and compares its exit code; the output is kept for later checks.
expect() {
  wanted=$1
  shift
  actual=0
  /bin/sh "$helper" "$@" >"$scratch/out" 2>"$scratch/err" </dev/null || actual=$?
  [ "$actual" = "$wanted" ] || fail "$* exited with $actual instead of $wanted"
}

echo 0 >"$state/exit"
expect 64
expect 64 status
expect 64 status google
expect 64 status 'openai anthropic'
expect 64 delete openai
expect 64 '' openai
for system in 'Linux arm64' 'Darwin x86_64' 'Darwin arm64e' ' '; do
  printf '%s\n%s\n' "${system% *}" "${system#* }" >"$state/system"
  expect 14 status openai
done
[ ! -e "$state/calls" ] || fail 'a refused request started osascript'
printf 'Darwin\narm64\n' >"$state/system"

export TOMORI_TEST_MARKER=marker CFFIXED_USER_HOME=/marker
for action in status lookup store clear unlock; do
  for provider in openai anthropic; do
    expect 0 "$action" "$provider"
    printf '%s\n' -l JavaScript - "$action" "$provider" >"$scratch/wanted"
    cmp -s "$scratch/wanted" "$state/arguments" || fail "unexpected arguments for $action"
    ! grep -E '^(HOME|TMPDIR|XDG_|TOMORI_|CFFIXED)|marker' "$state/environment" ||
      fail 'the caller can influence the program through its environment'
    if [ -s "$scratch/out" ] || [ -s "$scratch/err" ]; then
      fail "$action printed something"
    fi
  done
done
sed "1,/<<'JXA'/d; /^JXA\$/,\$d" "$helper" >"$scratch/wanted"
cmp -s "$scratch/wanted" "$state/program" || fail 'the shell changed the program'
for result in 10 11 12 13 14; do
  echo "$result" >"$state/exit"
  expect "$result" store openai
done
for result in 1 2 64 127 142; do
  echo "$result" >"$state/exit"
  expect 14 store openai
done
: >"$state/signal"
expect 14 store openai
[ ! -s "$scratch/err" ] || fail 'a time limit printed a message'
echo 'keychain shell: passed'

if [ "$(uname -s)" != Darwin ]; then
  echo 'keychain program: skipped, because it needs macOS'
  exit 0
fi
# Without this check, cc would offer to install the developer tools in a dialog.
if ! /usr/bin/xcode-select -p >/dev/null 2>&1; then
  echo 'keychain program: skipped, because the developer tools are not installed'
  exit 0
fi

# The imitation keychain keeps its items as files in the state directory. A file
# named after a failure makes the matching function return that error.
cat >"$scratch/host.m" <<'EOF'
#import <Foundation/Foundation.h>
#import <OSAKit/OSAKit.h>
#include <pwd.h>
#include <unistd.h>

static NSString *folder;
static int interaction = 1;
static int keychain;
static int items[2];

static NSString *path(NSString *name) { return [folder stringByAppendingPathComponent:name]; }
static BOOL has(NSString *name) { return [NSFileManager.defaultManager fileExistsAtPath:path(name)]; }
static void note(NSString *line) {
  FILE *log = fopen(path(@"log").fileSystemRepresentation, "a");
  fprintf(log, "%s\n", line.UTF8String);
  fclose(log);
}
static NSString *name(int index) { return index == 0 ? @"item-openai" : @"item-anthropic"; }
static int account(unsigned length, const char *text) {
  if (length == 6 && !memcmp(text, "openai", 6)) return 0;
  if (length == 9 && !memcmp(text, "anthropic", 9)) return 1;
  note(@"BAD account");
  return -1;
}
static int item(void *reference) {
  if (reference == &items[0]) return 0;
  if (reference == &items[1]) return 1;
  note(@"BAD item");
  return -1;
}
static void check(void *reference, unsigned length, const char *service) {
  if (reference != &keychain) note(@"BAD keychain");
  if (length != 10 || memcmp(service, "tomori.vim", 10)) note(@"BAD service");
  if (interaction) note(@"BAD interaction");
}

int FakeKeychainSetUserInteractionAllowed(unsigned char allowed) {
  interaction = allowed;
  note([NSString stringWithFormat:@"interaction %d", allowed]);
  const char *home = getenv("HOME");
  if (!home || strcmp(home, getpwuid(getuid())->pw_dir)) note(@"BAD home");
  return has(@"no-interaction-setting") ? -1 : 0;
}
int FakeKeychainCopyDefault(void **result) {
  if (has(@"no-default")) return -25307;
  *result = &keychain;
  return 0;
}
int FakeKeychainGetStatus(void *reference, unsigned *status) {
  if (reference != &keychain) note(@"BAD keychain");
  if (has(@"hang")) sleep(60);
  if (has(@"no-status")) return -25294;
  *status = has(@"locked") ? 6 : 7;
  return 0;
}
int FakeKeychainUnlock(void *reference, unsigned length, void *password, unsigned char use) {
  if (reference != &keychain || length || password || use || !interaction) note(@"BAD unlock");
  note(@"unlock");
  if (has(@"cancel-unlock")) return -128;
  if (has(@"fail-unlock")) return -25293;
  if (!has(@"stay-locked")) unlink(path(@"locked").fileSystemRepresentation);
  return 0;
}
int FakeKeychainFindGenericPassword(void *reference, unsigned serviceLength, const char *service,
    unsigned accountLength, const char *accountName, unsigned *length, void **data, void **result) {
  check(reference, serviceLength, service);
  int index = account(accountLength, accountName);
  note([NSString stringWithFormat:@"find %@ %s", name(index), data ? "key" : "attributes"]);
  if (has(@"fail-find")) return -25291;
  NSData *value = [NSData dataWithContentsOfFile:path(name(index))];
  if (!value) return -25300;
  if (data) {
    if (has(@"deny-read")) return -25308;
    if (has(@"fail-read")) return -25293;
    *length = (unsigned)value.length;
    *data = malloc(value.length + 1);
    memcpy(*data, value.bytes, value.length);
    if (has(@"corrupt-read")) ((char *)*data)[0] ^= 1;
  }
  if (result) *result = &items[index];
  return 0;
}
int FakeKeychainAddGenericPassword(void *reference, unsigned serviceLength, const char *service,
    unsigned accountLength, const char *accountName, unsigned length, const void *data, void **result) {
  check(reference, serviceLength, service);
  int index = account(accountLength, accountName);
  note([NSString stringWithFormat:@"add %@", name(index)]);
  if (result) note(@"BAD result");
  if (has(@"fail-write")) return -61;
  [[NSData dataWithBytes:data length:length] writeToFile:path(name(index)) atomically:YES];
  return 0;
}
int FakeKeychainItemModifyAttributesAndData(void *reference, void *list, unsigned length, const void *data) {
  int index = item(reference);
  note([NSString stringWithFormat:@"modify %@", name(index)]);
  if (list || interaction) note(@"BAD modify");
  if (has(@"fail-write")) return -61;
  [[NSData dataWithBytes:data length:length] writeToFile:path(name(index)) atomically:YES];
  return 0;
}
int FakeKeychainItemDelete(void *reference) {
  int index = item(reference);
  note([NSString stringWithFormat:@"delete %@", name(index)]);
  if (interaction) note(@"BAD interaction");
  if (has(@"fail-delete")) return -61;
  if (!has(@"keep-item")) unlink(path(name(index)).fileSystemRepresentation);
  return 0;
}
int FakeKeychainItemFreeContent(void *list, void *data) {
  if (list) note(@"BAD free");
  // The wiped buffer is all zeros, so its first byte must be zero as well.
  if (data && *(char *)data) note(@"BAD wipe");
  note(@"free");
  free(data);
  return 0;
}
const char *FakeDialog(const char *options) {
  note([NSString stringWithFormat:@"dialog %s", options]);
  if (has(@"lock-during-dialog")) [NSData.data writeToFile:path(@"locked") atomically:YES];
  return strdup([NSString stringWithContentsOfFile:path(@"answer")
    encoding:NSUTF8StringEncoding error:nil].UTF8String);
}

int main(int count, char **arguments) {
  @autoreleasepool {
    folder = @(arguments[1]);
    // The remaining arguments must be exactly those that osascript understands.
    if (count != 7 || strcmp(arguments[2], "-l") || strcmp(arguments[3], "JavaScript") || strcmp(arguments[4], "-")) return 99;
    NSString *program = [NSString.alloc initWithData:[NSFileHandle.fileHandleWithStandardInput readDataToEndOfFile]
      encoding:NSUTF8StringEncoding];
    NSString *dialog = @"function fakeApplication() { return { activate() {}, displayDialog(text, options) {"
      "ObjC.bindFunction('FakeDialog', ['char *', ['char *']]);"
      "const answer = JSON.parse($.FakeDialog(JSON.stringify([text, options])));"
      "if (answer.errorNumber) { const error = new Error('dialog'); error.errorNumber = answer.errorNumber; throw error; }"
      "return answer; } }; }\n";
    OSAScript *script = [OSAScript.alloc initWithSource:[dialog stringByAppendingString:program]
      language:[OSALanguage languageForName:@"JavaScript"]];
    NSDictionary *error = nil;
    [script executeHandlerWithName:@"run" arguments:@[ @[ @(arguments[5]), @(arguments[6]) ] ] error:&error];
    // The program ends the process itself, so this line means that it broke.
    note([NSString stringWithFormat:@"BAD return %@", error]);
    return 98;
  }
}
EOF
/usr/bin/xcrun cc -arch arm64 -fobjc-arc -Wall -Werror -framework Foundation -framework OSAKit \
  -Wl,-export_dynamic -o "$scratch/host" "$scratch/host.m" || fail 'the test host does not compile'
cat >"$scratch/bin/osascript" <<EOF
#!/bin/sh
exec "$scratch/host" "$state" "\$@"
EOF
first=sk-test-first
second='sk-"test"\second~!'

# Starts a scenario with the given files present in the state directory.
given() {
  rm -rf -- "$state"
  mkdir "$state"
  printf 'Darwin\narm64\n' >"$state/system"
  : >"$state/log"
  for file in "$@"; do
    : >"$state/$file"
  done
}
holds() {
  if [ -z "$2" ]; then
    [ ! -e "$state/item-$1" ] || fail "$1 still has a key"
  else
    printf '%s' "$2" | cmp -s - "$state/item-$1" || fail "$1 does not hold the expected key"
  fi
}
logged() {
  grep -F -- "$1" "$state/log" >/dev/null || fail "missing call: $1"
}
unlogged() {
  ! grep -E -- "$1" "$state/log" || fail "unexpected call: $1"
}
# Checks the exit code and the output, and that no run broke a rule or leaked a key.
result() {
  output=$1
  shift
  expect "$@"
  printf '%s' "$output" | cmp -s - "$scratch/out" || fail "$2 printed something else"
  [ ! -s "$scratch/err" ] || fail "$2 wrote to stderr"
  unlogged '^BAD'
  unlogged 'sk-'
}
status() {
  result "$1
" 0 status openai
  unlogged ' key$|^add|^modify|^delete|^unlock|^dialog|interaction 1'
}
answer() {
  printf '%s' "$1" >"$state/answer"
}

given
status missing
printf %s "$second" >"$state/item-anthropic"
status missing
printf %s "$first" >"$state/item-openai"
status stored
given locked
status locked
given fail-find
status unavailable
for problem in no-default no-status no-interaction-setting; do
  given "$problem"
  result '' 14 status openai
  unlogged '^find'
done
given hang
result '' 14 status openai

given
result '' 13 lookup openai
printf %s "$second" >"$state/item-openai"
result "$second" 0 lookup openai
logged free
unlogged 'interaction 1'
result '' 13 lookup anthropic
: >"$state/locked"
result '' 13 lookup openai
for problem in deny-read:13 fail-read:14; do
  given "${problem%:*}"
  printf %s "$first" >"$state/item-openai"
  result '' "${problem#*:}" lookup openai
done
given item-openai
result '' 14 lookup openai

given
printf %s "$first" >"$state/item-anthropic"
answer '{"textReturned":"sk-\"test\"\\second~!"}'
result '' 0 store openai
holds openai "$second"
holds anthropic "$first"
logged 'add item-openai'
unlogged 'interaction 1'
logged '"hiddenAnswer":true'
answer '{"textReturned":"sk-test-first"}'
result '' 0 store openai
holds openai "$first"
logged 'modify item-openai'
unlogged '^delete'

# Whatever stops a replacement, the previous key survives.
for reply in '10 {"errorNumber":-128}' '14 {"errorNumber":-1713}' '10 {"textReturned":"sk-new","gaveUp":true}' \
  '11 {"textReturned":""}' '12 {"textReturned":"sk-a b"}' '12 {"textReturned":"sk-a\n"}' \
  '12 {"textReturned":"sk-\u00e9"}' '12 {"textReturned":"sk-\u0000"}'; do
  given
  printf %s "$first" >"$state/item-openai"
  answer "${reply#* }"
  result '' "${reply%% *}" store openai
  holds openai "$first"
done
given locked
result '' 13 store openai
unlogged '^dialog'
given lock-during-dialog
answer '{"textReturned":"sk-new"}'
result '' 13 store openai
unlogged '^add'
for problem in fail-write deny-read corrupt-read; do
  given "$problem"
  answer '{"textReturned":"sk-new"}'
  result '' 14 store openai
done

given
result '' 13 clear openai
printf %s "$first" >"$state/item-openai"
printf %s "$second" >"$state/item-anthropic"
result '' 0 clear openai
holds openai ''
holds anthropic "$second"
unlogged ' key$|interaction 1'
for problem in fail-delete:14 keep-item:14 locked:13; do
  given "${problem%:*}"
  printf %s "$first" >"$state/item-openai"
  result '' "${problem#*:}" clear openai
  holds openai "$first"
done

given
result '' 0 unlock openai
unlogged 'interaction 1|^unlock'
given locked
result '' 0 unlock openai
logged unlock
status_after=$(/bin/sh "$helper" status openai)
[ "$status_after" = missing ] || fail 'the keychain is still locked'
for problem in cancel-unlock:10 fail-unlock:14 stay-locked:14; do
  given locked "${problem%:*}"
  result '' "${problem#*:}" unlock openai
done
echo 'keychain program: passed'
