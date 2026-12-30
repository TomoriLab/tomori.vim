-- Exercises the API key manager against fake system tools. The real keyring is
-- never contacted: every tool path in a private copy of the helper is replaced.
local keyring = require('tomori.security.keyring')
local security = require('tomori.security')

local CANARY = 'sk-canary-0123456789'
local root = vim.fn.tempname()
vim.fn.mkdir(root .. '/items', 'p')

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

-- Replace the tools in a private copy, so the shipped helper needs no test hook.
local source = assert(io.open(keyring.helper, 'rb'))
local script = source:read('*a')
source:close()
for _, name in ipairs({ 'gdbus', 'secret-tool', 'zenity', 'kdialog' }) do
  script = script:gsub('/usr/bin/' .. vim.pesc(name), root .. '/' .. name)
end
assert(not script:find('/usr/bin/[gskz]'), 'a real tool is still reachable')
keyring.helper = write("keyring it's.sh", script)
local real_trusted = keyring.trusted
keyring.trusted = function(path)
  return not path:find('kdialog', 1, true)
end
vim.env.DBUS_SESSION_BUS_ADDRESS = 'unix:path=' .. root .. '/no-bus'
vim.env.DISPLAY, vim.env.WAYLAND_DISPLAY = ':fake', nil
vim.env.TOMORI_UNSAFE = 'inherited'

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
vim.fn.delete(root, 'rf')
