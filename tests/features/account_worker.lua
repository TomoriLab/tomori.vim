-- Exercise the installed account adapter with a standalone launcher but no SDK or network.
local worker = require('tomori.completion.worker')
local root = vim.fn.tempname() .. ' account'
local dist = root .. '/app/node_modules/@earendil-works/pi-coding-agent/dist'
local profile = root .. '/separate profile'
local log = root .. '/events'
local node = root .. '/runtime/node/bin/node'

local function write(path, text, executable)
  vim.fn.mkdir(vim.fs.dirname(path), 'p')
  assert(vim.fn.writefile(vim.split(text, '\n', { plain = true }), path) == 0)
  if executable then
    assert(vim.uv.fs_chmod(path, tonumber('755', 8)))
  end
end

write(root .. '/app/bin/choco-pi', [[#!/bin/sh
[ "$1 $2" = "self exec" ] || exit 9
shift 2
exec "$@"
]], true)
write(dist .. '/bundle/cli.js', '')
write(dist .. '/index.js', '')
write(node, ([[#!/bin/sh
export TEST_ROOT=%s VIMRUNTIME=%s
exec %s --clean -n -i NONE -l "$TEST_ROOT/fake.lua" "$@"
]]):format(vim.fn.shellescape(root), vim.fn.shellescape(vim.env.VIMRUNTIME),
  vim.fn.shellescape(vim.v.progpath)), true)

-- Check the actual child environment. Never record the values of inherited API variables.
write(root .. '/fake.lua', [==[
local root = vim.env.TEST_ROOT
local function log(event)
  assert(vim.fn.writefile({ vim.json.encode(event) }, root .. '/events', 'a') == 0)
end
local function reply(record)
  io.stdout:write(vim.json.encode(record) .. '\n')
  io.stdout:flush()
end
local home = vim.env.HOME
assert(not vim.env.OPENAI_API_KEY and not vim.env.ANTHROPIC_API_KEY and not vim.env.NODE_OPTIONS)
assert(vim.env.CHOCO_PI_HOME == home and vim.uv.cwd() == home .. '/work')
assert(not vim.uv.fs_stat(home .. '/agent/auth.json'))
assert(#arg == 3 and arg[1]:match('/account%.ts$') and vim.fn.filereadable(arg[1]) == 1)
log({ type = 'start', home = home, pid = vim.fn.getpid(), dist = arg[2], agent = arg[3] })
for line in io.lines() do
  local req = vim.json.decode(line)
  log(req)
  if req.type == 'models' then
    if not vim.uv.fs_stat(root .. '/hold') then
      reply({ id = req.id, models = {
        { provider = 'other', model = 'same', default = false },
        { provider = 'openai-codex', model = 'same', default = true },
      } })
    end
  elseif req.type == 'cancel' then
    reply({ id = req.id, error = 'cancelled' })
  elseif req.type == 'complete' and req.prefix == 'failure' then
    io.stderr:write('private diagnostic\n')
    reply({ id = req.id, error = 'private diagnostic' })
  elseif req.type == 'complete' and req.prefix ~= 'hold' then
    reply({ id = req.id, text = 'answer' })
  end
end
log({ type = 'eof' })
]==])

local function events(kind)
  local found = {}
  for _, line in ipairs(vim.fn.filereadable(log) == 1 and vim.fn.readfile(log) or {}) do
    local event = vim.json.decode(line)
    if event.type == kind then
      found[#found + 1] = event
    end
  end
  return found
end

local function eventually(check, message)
  assert(vim.wait(5000, check, 10), message)
end

local function stopped()
  eventually(function()
    for _, child in ipairs(events('start')) do
      if vim.uv.kill(child.pid, 0) == 0 or vim.uv.fs_stat(child.home) then
        return false
      end
    end
    return true
  end, 'account worker or private HOME remains')
end

vim.env.PATH = root .. '/app/bin:' .. vim.env.PATH
vim.env.CHOCO_PI_HOME = profile
vim.env.OPENAI_API_KEY, vim.env.ANTHROPIC_API_KEY, vim.env.NODE_OPTIONS = 'blocked', 'blocked', 'blocked'
vim.fn.mkdir(profile .. '/agent', 'p')
vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'source not authorized for discovery' })

local models, failure
worker.models(function(list, err)
  models, failure = list, err
end)
eventually(function() return models or failure end, 'discovery timed out')
assert(models, failure)
assert(vim.deep_equal(models[1], { provider = 'openai-codex', model = 'same', default = true }))
assert(#models == 2 and models[2].provider == 'other')
stopped()
local discovery = assert(events('models')[1])
assert(type(discovery.id) == 'number')
assert(vim.deep_equal(discovery, { type = 'models', id = discovery.id }))
assert(#vim.fn.readfile(log) == 3 and #events('eof') == 1, 'unexpected traffic during discovery')

write(root .. '/hold', '')
local notified = false
local cancel = worker.models(function() notified = true end)
eventually(function() return #events('models') == 2 end, 'second discovery did not start')
cancel()
stopped()
assert(not notified, 'cancelled discovery reached the caller')

local function request(prefix)
  local result = {}
  worker.request({
    auth = 'choco-pi', provider = 'openai-codex', model = 'same',
    prefix = prefix, suffix = 'end', filetype = 'lua',
  }, function(text, err)
    result.text, result.err = text, err
  end)
  return result
end

local held = request('hold')
eventually(function() return #events('complete') == 1 end, 'completion did not start')
worker.cancel()
eventually(function() return held.err and events('cancel')[1] end, 'missing cancellation')
assert(held.err == 'cancelled' and events('cancel')[1].id == events('complete')[1].id)

local result = request('return ')
eventually(function() return result.text or result.err end, 'completion timed out')
assert(result.text == 'answer', result.err)
local sent = assert(events('complete')[2])
assert(vim.deep_equal(sent, {
  type = 'complete', id = sent.id, provider = 'openai-codex', model = 'same',
  prefix = 'return ', suffix = 'end', filetype = 'lua',
}))

local failed = request('failure')
eventually(function() return failed.text or failed.err end, 'failure not reported')
assert(not failed.text and failed.err and not failed.err:find('private diagnostic', 1, true))
worker.stop()
stopped()
for _, child in ipairs(events('start')) do
  assert(child.dist == dist and child.agent == profile .. '/agent')
  assert(child.home ~= profile and child.home ~= vim.env.HOME and child.home ~= vim.uv.cwd())
end
assert(#vim.fn.readdir(profile .. '/agent') == 0)
