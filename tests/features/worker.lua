-- Exercises the completion worker against a fake choco-pi installation. No
-- agent, network or keyring is used.
local root = vim.fn.tempname()
local log = root .. '/log'
local original_path = vim.env.PATH

local function write(path, text, mode)
  vim.fn.mkdir(vim.fs.dirname(path), 'p')
  local file = assert(io.open(path, 'w'))
  file:write(text)
  file:close()
  if mode then
    assert(vim.uv.fs_chmod(path, tonumber(mode, 8)))
  end
end

local function read(path)
  local file = io.open(path, 'r')
  if not file then
    return ''
  end
  local text = file:read('*a')
  file:close()
  return text
end

local function events(kind)
  local found = {}
  for line in vim.gsplit(read(log), '\n', { trimempty = true }) do
    local event = vim.json.decode(line)
    if event.kind == kind then
      found[#found + 1] = event
    end
  end
  return found
end

local function eventually(check, message)
  assert(vim.wait(5000, check, 10), message)
end

local cli = root .. '/app/node_modules/@earendil-works/pi-coding-agent/dist/bundle/cli.js'
local node = root .. '/node'
write(root .. '/app/bin/choco-pi', '#!/bin/sh\n[ "$1 $2" = "self exec" ] || exit 9\nshift 2\nexec "$@"\n', '755')
write(cli, '')
write(root .. '/install.json', vim.json.encode({ node_path = node }))
write(node, ([[#!/bin/sh
export TEST_LOG=%s VIMRUNTIME=%s
exec %s --clean -l %s "$@"
]]):format(
  vim.fn.shellescape(log),
  vim.fn.shellescape(vim.env.VIMRUNTIME),
  vim.fn.shellescape(vim.v.progpath),
  vim.fn.shellescape(root .. '/fake.lua')
), '755')

-- The prefix of a request selects how the fake agent behaves.
write(root .. '/fake.lua', [==[
local function log(event)
  local file = assert(io.open(vim.env.TEST_LOG, 'a'))
  file:write(vim.json.encode(event) .. '\n')
  file:close()
end
local function record(value)
  io.stdout:write(vim.json.encode(value) .. '\n')
  io.stdout:flush()
end
local function status(value)
  record({
    type = 'extension_ui_request',
    method = 'setStatus',
    statusKey = 'tomori-completion',
    statusText = vim.json.encode(value),
  })
end
local home = vim.env.HOME
local file = assert(io.open(home .. '/agent/auth.json'))
log({
  kind = 'start',
  pid = vim.uv.os_getpid(),
  args = vim.list_slice(_G.arg),
  env = vim.fn.environ(),
  cwd = vim.uv.cwd(),
  auth = file:read('*a'),
  auth_mode = vim.uv.fs_stat(home .. '/agent/auth.json').mode % 512,
  home_mode = vim.uv.fs_stat(home).mode % 512,
})
file:close()
record({ type = 'extension_ui_request', method = 'setStatus', statusKey = 'other', statusText = '{}' })
io.stdout:write('not json\n')
if not vim.uv.fs_stat(vim.fs.dirname(vim.env.TEST_LOG) .. '/unready') then
  vim.uv.sleep(100)
  log({ kind = 'ready' })
  status({ ready = 1 })
end
local hanging
for line in io.stdin:lines() do
  local command = vim.json.decode(line)
  log({ kind = 'command', command = command })
  local name, args = command.message:match('^/(%S+) (.*)$')
  if name == 'tomori-cancel' then
    if hanging ~= 'stuck' then
      status({ id = tonumber(args), error = 'cancelled' })
    end
  else
    local request = vim.json.decode(args)
    if request.prefix == 'crash' then
      os.exit(3)
    elseif request.prefix == 'error' then
      status({ id = request.id, error = 'the provider request failed' })
    elseif request.prefix == 'hang' or request.prefix == 'stuck' then
      hanging = request.prefix
    else
      status({ id = request.id + 1000, text = 'unrelated' })
      status({ id = request.id, text = 'a\r\n\tb\27' .. request.prefix .. request.suffix })
    end
  end
end
]==])

local literal_key = false
local denied = false
package.loaded['tomori.security'] = {
  auth = function(provider)
    if denied then
      return nil, 'the keyring is locked'
    end
    local key = literal_key and 'literal' or '!/usr/bin/false ' .. provider
    return {
      [provider] = { type = 'api_key', key = key },
      unrelated = { type = 'api_key', key = 'must not be forwarded' },
    }
  end,
}

vim.env.PATH = root .. '/app/bin:' .. original_path
vim.env.OPENAI_API_KEY = 'inherited-test-value'
vim.env.NODE_OPTIONS = '--inherited-test-value'

local worker = require('tomori.completion.worker')

local function request(prefix, overrides)
  local result = { calls = 0 }
  worker.request(vim.tbl_extend('force', {
    provider = 'openai',
    model = 'test-model',
    prefix = prefix,
    suffix = '',
    filetype = 'lua',
  }, overrides or {}), function(text, err)
    result.calls = result.calls + 1
    result.text, result.err = text, err
  end)
  assert(result.calls == 0, 'the callback must be asynchronous')
  return result
end

local function settle(result)
  eventually(function()
    return result.calls > 0
  end, 'the request did not finish')
  return result
end

local function alive(pid)
  return vim.uv.kill(pid, 0) == 0
end

local function expect_stopped(event)
  eventually(function()
    return not alive(event.pid) and not vim.uv.fs_stat(event.env.HOME)
  end, 'the worker or its private directory remains')
end

-- Idle calls and rejected input start nothing.
worker.cancel()
worker.stop()
assert(settle(request('x', { provider = 'other' })).err == 'unsupported completion provider')
assert(settle(request('x', { model = '--model x' })).err == 'invalid completion model')
assert(settle(request(('x'):rep(70000))).err == 'the completion context is too large')
literal_key = true
assert(settle(request('x')).err == 'the credential reference is invalid')
literal_key = false
denied = true
assert(settle(request('x')).err == 'the keyring is locked')
denied = false
assert(#events('start') == 0, 'rejected input started a worker')

-- Text arrives intact and one process serves later requests.
local quoted = 'line "one"\n/quit $(id) \\ 한글'
local first = settle(request(quoted, { suffix = '\nend' }))
assert(first.text == 'a\n\tb' .. quoted .. '\nend', vim.inspect(first))
assert(settle(request('again')).text == 'a\n\tbagain')
assert(#events('start') == 1, 'the worker was not reused')

local started = events('start')[1]
assert(vim.deep_equal(started.args, {
  cli, '--mode', 'rpc', '--no-tools', '--no-approve', '--offline', '--no-session', '--no-mcp',
  '--no-extensions', '-e', started.args[11], '--no-skills', '--no-themes',
  '--no-prompt-templates', '--no-context-files',
}), vim.inspect(started.args))
assert(started.args[11]:match('^/.*/lua/tomori/completion/pi%.ts$'))
assert(vim.uv.fs_stat(started.args[11]), 'the extension is missing')

local home = started.env.HOME
assert(home ~= vim.env.HOME and started.cwd == vim.uv.fs_realpath(vim.fs.dirname(home)) .. '/' .. vim.fs.basename(home) .. '/work')
assert(started.env.CHOCO_PI_HOME == home and started.env.XDG_CONFIG_HOME == home .. '/config')
assert(started.env.PATH == '/usr/bin:/bin')
assert(not started.env.OPENAI_API_KEY and not started.env.NODE_OPTIONS, 'the environment leaked')
assert(started.home_mode == tonumber('700', 8) and started.auth_mode == tonumber('600', 8))
assert(vim.deep_equal(vim.json.decode(started.auth), {
  openai = { type = 'api_key', key = '!/usr/bin/false openai' },
}))
for _, event in ipairs(events('command')) do
  assert(event.command.type == 'prompt' and event.command.message:match('^/tomori%-complete '))
end

-- Cancellation settles once and keeps the process.
local cancelled = request('hang')
eventually(function()
  return #events('command') == 3
end, 'the request was not sent')
worker.cancel()
worker.cancel()
assert(settle(cancelled).err == 'cancelled')
local replaced = request('hang')
local latest = settle(request('latest'))
assert(replaced.calls == 1 and replaced.err == 'cancelled')
assert(latest.text == 'a\n\tblatest' and cancelled.calls == 1)
assert(#events('start') == 1 and alive(started.pid))

-- A process that ignores cancellation is ended.
request('stuck')
eventually(function()
  return read(log):find('stuck', 1, true) ~= nil
end, 'the request was not sent')
worker.cancel()
expect_stopped(started)
assert(vim.uv.fs_stat(node), 'cleanup followed the runtime link')

-- Failures end the process, and the next request starts a new one.
assert(settle(request('error')).err == 'the provider request failed')
expect_stopped(events('start')[2])
assert(settle(request('crash')).err == 'the completion worker exited')
expect_stopped(events('start')[3])

-- Another provider gets a separate process and credential reference.
assert(settle(request('x')).text)
assert(settle(request('x', { provider = 'anthropic' })).text)
expect_stopped(events('start')[4])
local other = events('start')[5]
assert(vim.deep_equal(vim.tbl_keys(vim.json.decode(other.auth)), { 'anthropic' }))

-- A credential change ends the process and its unfinished request.
local interrupted = request('hang', { provider = 'anthropic' })
vim.api.nvim_exec_autocmds('User', { pattern = 'TomoriSecretsChanged' })
assert(settle(interrupted).err == 'cancelled')
expect_stopped(other)

-- Source is withheld until the extension reports that it is loaded.
write(root .. '/unready', '')
local commands = #events('command')
local withheld = request('private source')
eventually(function()
  return #events('start') == 6
end, 'the worker did not start')
vim.wait(300)
assert(#events('command') == commands and withheld.calls == 0, 'source was sent too early')
worker.stop()
assert(settle(withheld).err == 'cancelled')
expect_stopped(events('start')[6])

-- A missing installation is reported.
vim.env.PATH = '/nonexistent'
assert(settle(request('x')).err == 'choco-pi is not on PATH')

vim.env.PATH = original_path
vim.env.OPENAI_API_KEY = nil
vim.env.NODE_OPTIONS = nil
package.loaded['tomori.security'] = nil
vim.fn.delete(root, 'rf')
