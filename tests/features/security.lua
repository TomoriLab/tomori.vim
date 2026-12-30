-- Exercises the API key manager against fake system tools. The real keyring is
-- never contacted: every tool path in a private copy of the Linux helper is
-- replaced, and a stand-in takes the place of the whole macOS helper.
local keyring = require('tomori.security.keyring')
local security = require('tomori.security')

local CANARY = 'sk-canary-0123456789'
local root = vim.fn.tempname()
vim.fn.mkdir(root .. '/items', 'p')
vim.fn.mkdir(root .. '/keychain', 'p')

local function write(name, text, mode)
  local path = root .. '/' .. name
  vim.fn.writefile(vim.split(text, '\n'), path, 'b')
  assert(vim.uv.fs_chmod(path, mode or 384))
  return path
end

local function read(name)
  local file = io.open(root .. '/' .. name, 'rb')
  if not file then
    return nil
  end
  local text = file:read('*a')
  file:close()
  return text
end

local function fake(name, body)
  write(name, ('#!/bin/sh\nroot=%s\nprintf "%%s\\n" "%s $*" >>"$root/arguments"\n%s'):format(root, name, body), 448)
end

fake('gdbus', [[
case "$*" in
  *NameHasOwner*) if [ -e "$root/stopped" ]; then echo '(false,)'; else echo '(true,)'; fi ;;
  *SearchItems*)
    if [ -e "$root/silent" ]; then exit 1; fi
    case "$*" in *"'openai'"*) id=openai ;; *) id=anthropic ;; esac
    if [ ! -e "$root/items/$id" ]; then echo '(@ao [], @ao [])'
    elif [ -e "$root/locked" ]; then echo "(@ao [], [objectpath '/item'])"
    elif [ -e "$root/duplicate" ]; then echo "([objectpath '/item', '/other'], @ao [])"
    else echo "([objectpath '/item'], @ao [])"; fi ;;
  *) exit 1 ;;
esac]])
fake('secret-tool', [[
for id do :; done
case $1 in
  store) if [ -e "$root/broken" ]; then exit 1; fi; cat >"$root/items/$id" ;;
  lookup) cat "$root/items/$id" ;;
  clear) rm -- "$root/items/$id"; rm -f -- "$root/duplicate" ;;
  search) rm -f -- "$root/locked" "$root/stopped"; cat "$root/items/$id" ;;
esac]])
fake('zenity', [[
env >"$root/environment"
[ -s "$root/typed" ] || exit 1
cat "$root/typed"]])
-- Not every macOS release has a timeout command, so the duration is dropped here.
fake('timeout', [[
shift
exec "$@"]])

-- Replace the tools in a private copy, so the shipped helper needs no test hook.
local source = assert(io.open(keyring.helper, 'rb'))
local script = source:read('*a')
source:close()
for _, name in ipairs({ 'gdbus', 'secret-tool', 'zenity', 'kdialog', 'timeout' }) do
  script = script:gsub('/usr/bin/' .. vim.pesc(name), root .. '/' .. name)
end
assert(not script:find('/usr/bin/[gskzt]'), 'a real tool is still reachable')
keyring.helper = write("keyring it's.sh", script)
-- The macOS helper ignores HOME and opens the real Keychain of the account, which
-- a temporary HOME cannot prevent. Not even a copy of it runs here.
keyring.keychain_helper = write("keychain it's.sh", ([[#!/bin/sh
root=%s
printf '%%s\n' "$*" >>"$root/keychain-calls"
env >"$root/keychain-environment"
item=$root/keychain/$2
state() {
  for word in locked duplicate unavailable; do
    if [ -e "$root/mac-$word" ]; then echo "$word"; return; fi
  done
  if [ -e "$item" ]; then echo stored; else echo missing; fi
}
case $1 in
  status) state ;;
  lookup) [ "$(state)" = stored ] || exit 13; cat "$item" ;;
  store) if [ -e "$root/mac-code" ]; then exit "$(cat "$root/mac-code")"; fi; cat "$root/mac-typed" >"$item" ;;
  clear) rm -f -- "$item" "$root/mac-duplicate" ;;
  unlock) rm -f -- "$root/mac-locked" ;;
  *) exit 64 ;;
esac]]):format(root))
local real_trusted = keyring.trusted
keyring.trusted = function(path)
  return not path:find('kdialog', 1, true)
end
vim.env.DBUS_SESSION_BUS_ADDRESS = 'unix:path=' .. root .. '/no-bus'
vim.env.DISPLAY, vim.env.WAYLAND_DISPLAY = ':fake', nil
vim.env.TOMORI_UNSAFE = 'inherited'

-- The platform is simulated, so both sections below run on Linux and macOS.
local real_uname = vim.uv.os_uname
local function simulate(system, machine)
  vim.uv.os_uname = function()
    return vim.tbl_extend('force', real_uname(), { sysname = system, machine = machine or 'x86_64' })
  end
end

local events, notices = {}, {}
vim.api.nvim_create_autocmd('User', {
  pattern = 'TomoriSecretsChanged',
  callback = function(event)
    events[#events + 1] = event.data.provider .. ':' .. event.data.action
  end,
})
vim.notify = function(message)
  notices[#notices + 1] = message
end

local function check(provider)
  local calls, result = 0, nil
  security.check(provider, function(...)
    calls, result = calls + 1, { ... }
  end)
  assert(calls == 0, 'check called back synchronously')
  assert(vim.wait(10000, function()
    return calls > 0
  end), 'check did not finish')
  assert(calls == 1 and type(result[2]) == 'string', vim.inspect(result))
  return result[1], result[3], result[2]
end

local function screen()
  return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), ' '):gsub('%s+', ' ')
end

local function expect(text)
  assert(vim.wait(10000, function()
    return screen():find(text, 1, true) ~= nil
  end), ('expected %q in: %s'):format(text, screen()))
end

local function press(keys)
  vim.api.nvim_feedkeys(vim.keycode(keys), 'mx', false)
end

local function takes(expected)
  assert(vim.deep_equal(events, expected), vim.inspect(events))
  events = {}
end

-- Setup alone must not touch the keyring.
security.setup()
assert(vim.fn.exists(':TomoriSecrets') == 2 and vim.fn.maparg('<leader>us', 'n') ~= '')
assert(read('arguments') == nil, 'setup ran a system tool')

-- Intel Macs are refused before any helper starts, although every fake tool, a
-- bus address, and a display are available here.
simulate('Darwin', 'x86_64')
local real_system, linux_trusted = vim.system, keyring.trusted
vim.system = function(command)
  error('macOS started ' .. vim.inspect(command))
end
keyring.trusted = function(path)
  error('macOS looked for ' .. path)
end
for _, provider in ipairs(security.providers) do
  local found, word, reason = check(provider.id)
  assert(not found and word == 'unavailable' and reason:find('needs a native Apple silicon', 1, true), reason)
  local credential, refusal = security.auth(provider.id)
  assert(credential == nil and refusal == reason, 'macOS returned a credential')
end
for _, action in ipairs({ 'status', 'lookup', 'store', 'clear', 'unlock' }) do
  local code
  keyring.run(action, 'openai', function(value)
    code = value
  end)
  assert(vim.wait(10000, function()
    return code ~= nil
  end) and code == 14, action .. ' was not refused')
end
local unnamed = vim.fn.getreg('"')
vim.cmd('TomoriSecrets')
expect('OpenAI Unavailable')
expect('Anthropic Unavailable')
expect('needs a native Apple silicon')
local refused = screen()
for _, key in ipairs({ '<CR>', 'y', 'd', 'y', 'u', 't', 'r' }) do
  press(key)
  assert(screen() == refused, key .. ' changed the window on macOS: ' .. screen())
end
for _, text in ipairs({ 'secret-tool', 'Press', 'Enter', 'Keys are kept' }) do
  assert(not refused:find(text, 1, true), 'macOS was offered: ' .. text)
end
local footer = vim.inspect(vim.api.nvim_win_get_config(0).footer)
assert(footer:find('q close', 1, true) and not footer:find('Enter', 1, true), footer)
press('q')
assert(vim.fn.getreg('"') == unnamed, 'macOS copied a setup command')
assert(read('arguments') == nil and #notices == 0, 'macOS reached a system tool')
takes({})
assert(read('keychain-calls') == nil, 'an Intel Mac started the Keychain helper')

-- Apple silicon uses only the Keychain helper, with a minimal environment.
simulate('Darwin', 'arm64')
-- The window module remembers key states, so each platform starts with a fresh one.
package.loaded['tomori.security.ui'] = nil
local osascript = true
local starts = 0
keyring.trusted = function(path)
  assert(path == '/usr/bin/osascript', 'macOS looked for ' .. path)
  return osascript
end
vim.system = function(command, options, done)
  starts = starts + 1
  assert(#command == 4 and command[1] == '/bin/sh' and command[2] == keyring.keychain_helper, vim.inspect(command))
  assert(options.clear_env and options.timeout and options.cwd == '/', vim.inspect(options))
  assert(vim.deep_equal(options.env, { PATH = '/usr/bin:/bin' }), vim.inspect(options.env))
  return real_system(command, options, done)
end
local function calls()
  local found = {}
  for line in (read('keychain-calls') or ''):gmatch('[^\n]+') do
    if not line:find('^status ') then
      found[#found + 1] = line
    end
  end
  vim.uv.fs_unlink(root .. '/keychain-calls')
  return found
end
local function ran(expected)
  local found = calls()
  assert(vim.deep_equal(found, expected), vim.inspect(found))
end

assert(keyring.available() == 'keychain')
vim.cmd('TomoriSecrets')
expect('OpenAI Not set')
expect('Anthropic Not set')
expect('macOS Keychain')
assert(not vim.inspect(vim.api.nvim_win_get_config(0).footer):find('terminal', 1, true), 'macOS offered a terminal')
local shown = screen()
for _, key in ipairs({ 'j', 'k', '<Down>', '<Up>', 't', 'y', 'n' }) do
  press(key)
end
assert(screen() == shown, 'navigation changed the window: ' .. screen())
press('r')
expect('OpenAI Not set')
press('<CR>')
expect('Add an OpenAI API key?')
press('n')
ran({})
takes({})

-- A failed entry reports its cause, and only an unclear one drops cached state.
for code, text in pairs({
  [10] = 'dialog was closed',
  [11] = 'key was empty',
  [12] = 'unsupported characters',
  [13] = 'state changed before',
}) do
  write('mac-code', tostring(code))
  press('<CR>y')
  expect(text)
  ran({ 'store openai' })
end
takes({})
write('mac-code', '14')
press('<CR>y')
expect('The keyring reported a failure')
takes({ 'openai:uncertain' })
vim.uv.fs_unlink(root .. '/mac-code')
calls()

write('mac-typed', CANARY)
press('<CR>y')
expect('The OpenAI API key is stored.')
takes({ 'openai:store' })
write('mac-typed', CANARY .. '-rotated')
press('<CR>')
expect('Replace the stored OpenAI API key?')
press('y')
assert(vim.wait(10000, function()
  return #events == 1
end), 'replacing the key did not finish')
expect('The OpenAI API key is stored.')
takes({ 'openai:store' })
assert(read('keychain/openai') == CANARY .. '-rotated')
ran({ 'store openai', 'store openai' })

-- The lookup passes on nothing from the worker, including its HOME. The command is
-- checked before it runs, so that the shipped helper can never start here.
local mac_key = assert(security.auth('openai')).openai.key
local quoted = "'" .. keyring.keychain_helper:gsub("'", "'\\''") .. "'"
assert(
  mac_key == '!/usr/bin/env -i PATH=/usr/bin:/bin /bin/sh ' .. quoted .. ' lookup openai',
  mac_key
)
local function mac_lookup()
  local environment = { HOME = '/nonexistent/worker', TOMORI_UNSAFE = 'inherited' }
  return real_system({ '/bin/sh', '-c', mac_key:sub(2) }, { clear_env = true, env = environment, text = true }):wait(10000)
end
assert(mac_lookup().stdout == CANARY .. '-rotated', 'the macOS lookup command did not work')
local inherited = read('keychain-environment')
for _, name in ipairs({ 'TOMORI_UNSAFE', 'DBUS_SESSION_BUS_ADDRESS', 'HOME=', 'worker' }) do
  assert(not inherited:find(name, 1, true), 'the lookup inherited ' .. name)
end
ran({ 'lookup openai' })
local lookup_code
local before_lookup = starts
keyring.run('lookup', 'openai', function(code)
  lookup_code = code
end)
assert(vim.wait(10000, function()
  return lookup_code ~= nil
end) and lookup_code == 14 and starts == before_lookup, 'Neovim could run a lookup')
ran({})

-- A locked Keychain is unlocked only on request.
write('mac-locked', '')
press('r')
expect('OpenAI Locked')
expect('Anthropic Locked')
-- The status requests are independent, so they can finish in either order.
table.sort(events)
takes({ 'anthropic:refresh', 'openai:refresh' })
press('d')
press('<CR>')
assert(not screen():find('Press y', 1, true), 'a locked key could be changed')
assert(mac_lookup().code == 13 and read('mac-locked'), 'a lookup unlocked the Keychain')
ran({ 'lookup openai' })
press('u')
expect('OpenAI Stored')
assert(vim.wait(10000, function()
  return #events == 1
end))
takes({ 'openai:unlock' })
ran({ 'unlock openai' })
for _, word in ipairs({ 'duplicate', 'unavailable' }) do
  write('mac-' .. word, '')
  local found, reported = check('openai')
  assert(not found and reported == word and mac_lookup().stdout == '', word .. ' still returned a key')
  vim.uv.fs_unlink(root .. '/mac-' .. word)
end
calls()

press('d')
expect('Delete the stored OpenAI API key?')
press('n')
ran({})
press('dy')
expect('The OpenAI API key was deleted.')
takes({ 'openai:delete' })
ran({ 'clear openai' })
assert(not read('keychain/openai'))
press('q')

-- A missing requirement stops every action, and Linux tools are no substitute.
local function refuses(text)
  local found, word, reason = check('openai')
  assert(not found and word == 'unavailable' and reason:find(text, 1, true), reason)
  assert(security.auth('openai') == nil, text .. ': a credential was returned')
  ran({})
  assert(read('keychain-environment') == nil, text .. ': the helper started')
end
vim.uv.fs_unlink(root .. '/keychain-environment')
osascript = false
refuses('/usr/bin/osascript is missing')
osascript = true
local mac_helper = keyring.keychain_helper
keyring.keychain_helper = root .. '/absent.sh'
refuses('Keychain helper is missing')
keyring.keychain_helper = mac_helper
assert(vim.fn.getreg('"') == unnamed, 'macOS copied a setup command')
assert(read('arguments') == nil and #notices == 0, 'macOS reached a Linux tool')
vim.system, keyring.trusted = real_system, linux_trusted
package.loaded['tomori.security.ui'] = nil
simulate('Linux')

-- Status is reported without prompting, and fails closed.
local ok, state = check('openai')
assert(not ok and state == 'missing')
assert(not check('other; touch /tmp/x'))
local none, message = security.auth('other')
assert(none == nil and type(message) == 'string')

-- Declining, cancelling, and malformed keys leave the keyring unchanged.
local editor = vim.api.nvim_get_current_win()
vim.cmd('TomoriSecrets')
expect('OpenAI Not set')
expect('Anthropic Not set')
press('<CR>')
expect('Add an OpenAI API key?')
press('n')
assert(read('environment') == nil, 'declining opened the password dialog')
press('<CR>y')
expect('Nothing was changed')
write('typed', 'two words')
press('<CR>y')
expect('unsupported characters')
takes({})

-- A stored key reaches only the keyring, without the dialog's newline.
write('typed', CANARY .. '\n')
press('<CR>y')
expect('The OpenAI API key is stored.')
assert(read('items/openai') == CANARY, 'the keyring got a different key')
takes({ 'openai:store' })
assert(not read('environment'):find('TOMORI_UNSAFE', 1, true), 'the dialog inherited the editor environment')
assert(check('openai') == true)

write('typed', CANARY .. '-rotated')
press('<CR>')
expect('Replace the stored OpenAI API key?')
press('y')
assert(vim.wait(10000, function()
  return #events == 1
end), 'rotation did not finish')
assert(read('items/openai') == CANARY .. '-rotated')
takes({ 'openai:store' })
expect('The OpenAI API key is stored.')

write('broken', '')
press('<CR>y')
expect('The keyring reported a failure')
takes({ 'openai:uncertain' })
vim.uv.fs_unlink(root .. '/broken')

-- The credential refers to exactly one provider and works outside Neovim.
local auth = assert(security.auth('openai'))
assert(vim.deep_equal(vim.tbl_keys(auth), { 'openai' }) and auth.openai.type == 'api_key')
assert(auth.openai.key:sub(1, 1) == '!' and not vim.inspect(auth):find(CANARY, 1, true))
local function lookup()
  local command = { '/bin/sh', '-c', auth.openai.key:sub(2) }
  return vim.system(command, { clear_env = true, env = {}, text = true }):wait(10000)
end
assert(lookup().stdout == CANARY .. '-rotated', 'the lookup command did not work')

-- A locked keyring is never unlocked by status checks or lookups.
write('locked', '')
ok, state = check('openai')
assert(not ok and state == 'locked')
local result = lookup()
assert(result.code == 13 and result.stdout == '', vim.inspect(result.code))
assert(read('locked'), 'an automatic request unlocked the keyring')
press('r')
expect('OpenAI Locked')
takes({ 'openai:refresh' })
press('d')
assert(not screen():find('Press y', 1, true), 'a locked key could be deleted')
press('u')
expect('OpenAI Stored')
assert(vim.wait(10000, function()
  return #events == 1
end))
takes({ 'openai:unlock' })

for _, case in ipairs({ { 'stopped', 'stopped' }, { 'silent', 'unavailable' }, { 'duplicate', 'duplicate' } }) do
  write(case[1], '')
  ok, state = check('openai')
  assert(not ok and state == case[2], case[2] .. ' was reported as ' .. state)
  assert(lookup().stdout == '', case[2] .. ' still returned a key')
  vim.uv.fs_unlink(root .. '/' .. case[1])
end

-- Without a graphical session the key is entered in another terminal.
vim.env.DISPLAY = nil
press('j<CR>')
expect('secret-tool store')
expect('provider anthropic')
write('items/anthropic', CANARY)
press('r')
expect('Anthropic Stored')
takes({ 'anthropic:refresh' })
vim.env.DISPLAY = ':fake'

-- Deletion needs confirmation and can finish after the window closes.
press('kd')
expect('Delete the stored OpenAI API key?')
press('<Esc>')
assert(read('items/openai'), 'cancelling deleted the key')
press('dy')
press('q')
assert(vim.api.nvim_get_current_win() == editor, 'q did not return to the editor')
assert(vim.wait(10000, function()
  return #notices > 0
end), 'the result was lost with the window')
assert(notices[1]:find('was deleted', 1, true) and not read('items/openai'), notices[1])
takes({ 'openai:delete' })

-- Unsafe buses and replaceable tools are refused.
vim.env.DBUS_SESSION_BUS_ADDRESS = 'tcp:host=127.0.0.1,port=1'
assert(security.auth('openai') == nil and not check('openai'))
vim.env.DBUS_SESSION_BUS_ADDRESS = "unix:path=/tmp/x';id;'"
assert(security.auth('openai') == nil)
vim.env.DBUS_SESSION_BUS_ADDRESS = 'unix:path=' .. root .. '/no-bus'
assert(real_trusted('/usr/bin/env') and not real_trusted(root .. '/zenity'))
keyring.trusted = real_trusted
vim.env.DISPLAY = nil
assert(keyring.prompter() == nil)

-- The key must not have reached process arguments or anything Neovim keeps.
assert(not read('arguments'):find(CANARY, 1, true), 'a process argument held the key')
local kept = { vim.fn.execute('messages'), vim.fn.execute('registers'), vim.inspect(notices) }
for _, buffer in ipairs(vim.api.nvim_list_bufs()) do
  vim.list_extend(kept, vim.api.nvim_buf_get_lines(buffer, 0, -1, false))
end
assert(not table.concat(kept, '\n'):find(CANARY, 1, true), 'Neovim held the key')
vim.uv.os_uname = real_uname
vim.fn.delete(root, 'rf')
