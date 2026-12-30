-- Inline completion with a scripted worker and credential service. A child editor
-- receives real keys, because scripts cannot hold Insert mode open in their own editor.
local context = require('tomori.completion.context')
local scratch = vim.fn.tempname()
vim.fn.mkdir(scratch, 'p')
scratch = assert(vim.uv.fs_realpath(scratch))
local project, other = scratch .. '/project dir', scratch .. '/other'
vim.fn.mkdir(project .. '/.git', 'p')
vim.fn.mkdir(other .. '/.git', 'p')

-- Paths and content that must stay local.
for _, name in ipairs({
  '.env', '.env.local', 'prod.env', 'server.pem', 'id_ed25519', '.npmrc', 'config/credentials.json',
  'secrets/app.yaml', '.ssh/config', '.git/config', 'my-token.txt', 'terraform.tfvars', 'auth.json',
}) do
  assert(context.is_private_path(project .. '/' .. name, project), name .. ' was allowed')
end
for _, name in ipairs({ 'main.lua', 'security/secrets.lua', 'tokenizer.py', 'README.md', 'package.json' }) do
  assert(not context.is_private_path(project .. '/' .. name, project), name .. ' was refused')
end
-- Values are assembled so that secret scanners do not report this file.
local filler = ('a1B2'):rep(10)
for _, case in ipairs({
  { '-----BEGIN OPENSSH ' .. 'PRIVATE KEY-----', '' },
  { 'x = "sk-' .. filler .. '"', 'lua' },
  { 'ghp_' .. filler, 'text' },
  { 'DB_PASSWORD' .. ' = "correct horse"', 'python' },
  { 'password' .. ': str = "hunter2222"', 'python' },
  { 'SECRET_KEY' .. " = 'abcdefgh'", 'python' },
  { 'os.environ["API_KEY"]' .. " = 'abcdefgh'", 'python' },
  { '"api_key"' .. ': "abcdefgh"', 'json' },
  { 'token' .. ' := "abcdefgh"', 'go' },
  { 'password' .. ': hunter2222', 'yaml' },
  { 'export API_TOKEN' .. '=abcdefgh', 'sh' },
  { 'Authorization: Bearer ' .. filler, 'http' },
  { 'postgres://user:' .. 'pass@host/db', 'python' },
}) do
  assert(context.has_secret(case[1], case[2]), 'missed: ' .. case[1])
end
for _, case in ipairs({
  { 'local token = lexer.next_token()', 'lua' },
  { 'if token == "identifier" then', 'lua' },
  { 'password: string', 'typescript' },
  { 'TOKEN=$(get_token)', 'sh' },
  { 'see https://example.com/a:b@c', 'markdown' },
}) do
  assert(not context.has_secret(case[1], case[2]), 'false alarm: ' .. case[1])
end

-- Responses are untrusted.
for _, valid in ipairs({ '', 'hello', '한글', 'é', '\240\159\152\128', '\244\143\191\191', '\239\191\191' }) do
  assert(context.is_utf8(valid), 'refused ' .. vim.inspect(valid))
end
for _, invalid in ipairs({
  '\128', '\255', '한\234\184', '\192\175', '\224\128\128', '\237\160\128', '\244\144\128\128', '\194\194\128\128',
}) do
  assert(not context.is_utf8(invalid), 'accepted ' .. vim.inspect(invalid))
end
assert(context.clean('a\r\nb\n', '') == 'a\nb')
assert(context.clean('x)', ')') == 'x')
assert(context.clean('x, ', 'y)') == 'x, ')
assert(context.clean('한글', '') == '한글')
for _, bad in ipairs({
  '', ' \n ', '\27[31mx', 'a\0b', 'a\226\128\174b', '\255', ('x'):rep(5000), ('x\n'):rep(50) .. 'x',
}) do
  assert(context.clean(bad, '') == nil, 'accepted ' .. vim.inspect(bad))
end
assert(context.clean(nil, '') == nil)

local module = assert(vim.api.nvim_get_runtime_file('lua/tomori/completion/init.lua', false)[1])
local source = vim.fn.fnamemodify(module, ':h:h:h:h')
local child = vim.fn.jobstart({ vim.v.progpath, '--embed', '--headless', '--clean', '-n' }, { rpc = true, cwd = project })
assert(child > 0, 'the child editor did not start')

local function lua(code, ...)
  return vim.rpcrequest(child, 'nvim_exec_lua', code, { ... })
end
local function settle(milliseconds)
  vim.wait(milliseconds or 80, function()
    return false
  end, 5)
end
local function input(keys)
  vim.rpcrequest(child, 'nvim_input', keys)
  settle(40)
end
local function check(expected, code, label)
  local actual
  local ok = vim.wait(2000, function()
    actual = lua('return ' .. code)
    return vim.deep_equal(actual, expected)
  end, 10)
  assert(ok, ('%s: expected %s, got %s'):format(label or code, vim.inspect(expected), vim.inspect(actual)))
end
local function reset()
  input('<C-\\><C-n>')
  lua([[test.requests, test.checks, test.notices, test.cancels, test.stops = {}, {}, {}, 0, 0
    test.available, test.answer = true, true]])
end
local function edit(name, lines)
  lua([[local name, lines = ...
    vim.cmd('silent edit! ' .. vim.fn.fnameescape(name))
    vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
    vim.api.nvim_win_set_cursor(0, { 1, 0 })]], name, lines)
end
local function configure(mode, model)
  lua([[assert(controller.configure(...))]], project, { provider = 'openai', model = model or 'model-a', mode = mode })
end
local function respond(text, reason)
  lua([[local text, reason = ...
    test.requests[#test.requests].cb(text ~= vim.NIL and text or nil, reason ~= vim.NIL and reason or nil)]], text, reason)
  settle(30)
end

local ok, message = xpcall(function()
  vim.rpcrequest(child, 'nvim_ui_attach', 80, 24, { rgb = true })
  lua([[
    vim.o.runtimepath = vim.fn.escape(..., '\\,') .. ',' .. vim.o.runtimepath
    vim.g.mapleader = ' '
    test = { requests = {}, checks = {}, notices = {}, cancels = 0, stops = 0, available = true, answer = true }
    package.loaded['tomori.completion.worker'] = {
      request = function(request, cb) table.insert(test.requests, { request = request, cb = cb }) end,
      cancel = function() test.cancels = test.cancels + 1 end,
      stop = function() test.stops = test.stops + 1 end,
    }
    package.loaded['tomori.security'] = {
      check = function(provider, cb)
        table.insert(test.checks, { provider = provider, cb = cb })
        if test.answer then cb(test.available, test.available and 'stored' or 'the keyring is locked') end
      end,
    }
    vim.notify = function(message) table.insert(test.notices, message) end
    function ghost()
      local namespace = vim.api.nvim_get_namespaces().tomori_completion
      return namespace and #vim.api.nvim_buf_get_extmarks(0, namespace, 0, -1, {}) or 0
    end
    function text() return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '\n') end
    function screen(row)
      vim.cmd.redraw()
      local cells = {}
      for column = 1, vim.o.columns do cells[column] = vim.fn.screenstring(row, column) end
      return (table.concat(cells):gsub('%s+$', ''))
    end
    require('tomori.completion').setup()
  ]], source)
  check('AI off', 'vim.g.tomori_ai_status')
  check(true, [[package.loaded['tomori.completion.controller'] == nil]], 'lazy startup')
  lua([[controller = require('tomori.completion.controller'); controller.DEBOUNCE_MS = 30]])

  -- Nothing is checked or sent without consent, and invalid consent is refused.
  edit(project .. '/main.lua', { 'local value = ', 'return value' })
  input('A<M-CR>')
  check(1, '#test.notices')
  check(0, '#test.checks + #test.requests')
  for _, choice in ipairs({
    { provider = 'openai', model = '', mode = 'manual' },
    { provider = 'other', model = 'm', mode = 'manual' },
    { provider = 'openai', model = '-x y', mode = 'manual' },
  }) do
    assert(lua('return controller.configure(...) == nil', project, choice))
  end

  -- A manual request previews without editing. Tab accepts and one undo reverts.
  reset()
  configure('manual')
  check('AI manual', 'vim.g.tomori_ai_status')
  input('A')
  input('x<BS>')
  check(0, '#test.requests', 'manual mode while typing')
  input('<M-CR>')
  check(1, '#test.requests')
  check({
    provider = 'openai', model = 'model-a', prefix = 'local value = ', suffix = '\nreturn value', filetype = 'lua',
  }, 'test.requests[1].request')
  check('AI working', 'vim.g.tomori_ai_status')
  respond('{\n\tone = 1,\n}')
  check(1, 'ghost()')
  check('local value = \nreturn value', 'text()', 'a preview edited the buffer')
  check('AI Tab accepts 3 lines', 'vim.g.tomori_ai_status')
  check({ 'local value = {', '        one = 1,', '}', 'return value' }, '{ screen(1), screen(2), screen(3), screen(4) }')
  check(15, 'vim.fn.screencol()', 'the cursor is not before the preview')
  input('<Tab>')
  check('local value = {\n\tone = 1,\n}\nreturn value', 'text()')
  check({ 3, 1 }, 'vim.api.nvim_win_get_cursor(0)')
  check(0, 'ghost()')
  check(0, [[vim.fn.maparg('<Tab>', 'i', false, true).buffer]], 'the temporary mapping remained')
  input('<Esc>u')
  check('local value = \nreturn value', 'text()', 'undo')

  -- Tab keeps its usual meaning without a suggestion. The Ctrl sequence also requests.
  edit(project .. '/main.lua', { 'ab' })
  lua([[vim.bo.expandtab = false]])
  input('A<Tab>')
  check('ab\t', 'text()')
  input('<C-g><CR>')
  respond('cd')
  input('<C-]>')
  check(0, 'ghost()')
  check('ab\t', 'text()', 'dismissal')

  -- Multiline text before existing text shows where that text will move.
  reset()
  edit(project .. '/main.lua', { 'call(done)', 'last' })
  input('5li<M-CR>')
  respond('function()\n  work()\nend, ')
  check({ 'call(function()', '  work()', 'end, done)', 'last' }, '{ screen(1), screen(2), screen(3), screen(4) }')
  input('<M-CR>')
  check('call(function()\n  work()\nend, done)\nlast', 'text()')
  -- Otherwise only the first line is offered.
  reset()
  edit(project .. '/main.lua', { 'f(' .. ('x'):rep(100) .. ')' })
  input('2li<M-CR>')
  respond('a, \nb')
  check('AI Tab accepts 1 line', 'vim.g.tomori_ai_status')
  input('<Tab>')
  check('f(a, ' .. ('x'):rep(100) .. ')', 'text()')

  -- Typing, moving, leaving Insert mode, and outside edits all drop a late answer.
  for _, keys in ipairs({ 'z', '<Left>', '<Esc>', '<C-o>:<Esc>' }) do
    reset()
    edit(project .. '/main.lua', { 'abc' })
    input('A<M-CR>')
    check(1, '#test.requests')
    input(keys)
    check(1, 'test.cancels', keys)
    respond('late')
    check(0, 'ghost()', keys)
  end
  reset()
  edit(project .. '/main.lua', { 'abc', 'd' })
  input('A<M-CR>')
  lua([[vim.api.nvim_buf_set_lines(0, 1, 2, false, { 'changed' })]])
  respond('late')
  check(0, 'ghost()', 'outside edit')
  -- An edit under a visible suggestion makes Tab an ordinary key again.
  reset()
  edit(project .. '/main.lua', { 'abc', 'd' })
  input('A<M-CR>')
  respond('late')
  check(1, 'ghost()')
  lua([[vim.api.nvim_buf_set_lines(0, 1, 2, false, { 'changed' })]])
  input('<Tab>')
  check(true, [[text():find('late') == nil and ghost() == 0]])

  -- Revoking consent during the key check or the request ends it.
  reset()
  edit(project .. '/main.lua', { 'abc' })
  lua('test.answer = false')
  input('A<M-CR>')
  check(1, '#test.checks')
  configure('off')
  lua('test.checks[1].cb(true)')
  settle()
  check(0, '#test.requests', 'revoked during the key check')
  reset()
  configure('manual')
  input('A<M-CR>')
  check(1, '#test.requests')
  configure('manual')
  check(true, 'test.cancels == 1 and test.stops > 0', 'reconfiguring')
  respond('late')
  check(0, 'ghost()', 'consent was renewed')
  reset()
  input('A<M-CR>')
  respond('shown')
  lua([[vim.api.nvim_exec_autocmds('User', { pattern = 'TomoriSecretsChanged' })]])
  check(true, 'ghost() == 0 and test.stops == 1', 'a changed key')

  -- Consent covers one project, and links and unsaved scratch text are refused.
  vim.fn.writefile({ 'outside' }, other .. '/note.lua')
  vim.uv.fs_symlink(other .. '/note.lua', project .. '/link.lua')
  for _, name in ipairs({ other .. '/note.lua', project .. '/link.lua', project .. '/.env' }) do
    reset()
    edit(name, { 'abc' })
    input('A<M-CR>')
    check({ 0, 1 }, '{ #test.checks + #test.requests, #test.notices }', name)
  end
  reset()
  edit(project .. '/main.lua', { 'abc', ('-- filler text'):rep(100), 'k = "sk-' .. filler .. '"' })
  input('A<M-CR>')
  check({ 0, 1 }, '{ #test.checks + #test.requests, #test.notices }', 'a secret in the file')
  -- Context is bounded and contains whole lines.
  local many = {}
  for index = 1, 2000 do
    many[index] = ('line %d한'):format(index)
  end
  edit(project .. '/main.lua', many)
  reset()
  input('1000GA<M-CR>')
  check(1, '#test.requests')
  local sent = lua('return test.requests[1].request')
  assert(#sent.prefix <= context.PREFIX_BYTES and #sent.suffix <= context.SUFFIX_BYTES)
  assert(sent.prefix:match('^line %d+한\n') and sent.prefix:match('line 1000한$'), 'the prefix was cut')

  -- Automatic mode waits for a pause and reports a failure once.
  reset()
  edit(project .. '/main.lua', { '' })
  configure('auto')
  input('ifoo')
  check(1, '#test.requests', 'debounced request')
  check('foo', 'test.requests[1].request.prefix')
  respond(vim.NIL, 'worker failed')
  check(1, '#test.notices')
  check('AI paused', 'vim.g.tomori_ai_status')
  input('bar')
  settle()
  check({ 1, 1 }, '{ #test.requests, #test.notices }', 'a repeated failure')
  input('<M-CR>')
  check(2, '#test.requests')
  respond('!')
  input('<Tab>')
  check('foobar!', 'text()')
  check(3, '#test.requests', 'automatic requests resume')
  -- A locked keyring fails closed, and an error never echoes a secret.
  reset()
  lua('test.available = false')
  input('A<M-CR>')
  check({ 0, 1 }, '{ #test.requests, #test.notices }')
  reset()
  input('A<M-CR>')
  respond(vim.NIL, 'bad key sk-' .. filler)
  check(true, [[test.notices[1]:find('sk-', 1, true) == nil]])

  -- The completion menu and an active snippet take priority over a suggestion.
  reset()
  configure('manual')
  edit(project .. '/main.lua', { 'alpha alpine', '' })
  input('jial<M-CR>')
  respond('bum')
  check(1, 'ghost()')
  input('<C-n>')
  check(true, 'vim.fn.pumvisible() == 1 and ghost() == 0', 'menu')
  input('<C-e>')
  reset()
  edit(project .. '/main.lua', { '' })
  input('i')
  lua([[vim.snippet.expand('f($1, $2)')]])
  settle()
  input('a<M-CR>')
  respond('bc')
  check('AI M-CR accepts 1 line', 'vim.g.tomori_ai_status')
  input('<Tab>')
  check({ 'f(a, )', { 1, 5 }, 0 }, '{ text(), vim.api.nvim_win_get_cursor(0), ghost() }', 'snippet jump')
  lua('vim.snippet.stop()')

  -- A mapping owned by the buffer survives, and global mappings return.
  reset()
  edit(project .. '/main.lua', { 'x' })
  lua([[vim.keymap.set('i', '<Tab>', 'T', { buffer = true })]])
  input('A<M-CR>')
  respond('y')
  check('AI M-CR accepts 1 line', 'vim.g.tomori_ai_status')
  input('<Tab>')
  check('xT', 'text()')
  lua([[vim.keymap.del('i', '<Tab>', { buffer = true })]])

  -- The controls apply a draft only on request.
  reset()
  configure('off')
  lua([[test.prompt = nil; vim.ui.input = function(options, cb) test.prompt = options.prompt; cb('claude-test') end]])
  input('<Space>ai')
  check('tomori-completion', 'vim.bo.filetype')
  check(true, [[text():find('API key: stored', 1, true) ~= nil and text():find('Nothing is sent', 1, true) ~= nil]])
  input('l')
  input('j<CR>')
  check('Anthropic model ID: ', 'test.prompt')
  input('jl')
  check(true, [[text():find('> Suggestions  manual', 1, true) ~= nil and text():find('go%s+to%s+Anthropic') ~= nil]])
  input('q')
  check('AI off', 'vim.g.tomori_ai_status', 'a discarded draft')
  input('<Space>ailj<CR>jls')
  check('AI manual', 'vim.g.tomori_ai_status')
  input('A<M-CR>')
  check({ 'anthropic', 'claude-test' }, '{ test.requests[1].request.provider, test.requests[1].request.model }')
  input('<Esc>')
  -- Changing the model withdraws the choice of mode in the draft.
  lua([[vim.ui.input = function(_, cb) cb('another') end]])
  input('<Space>aij<CR>')
  check(true, [[text():find('Suggestions  off', 1, true) ~= nil]])
  input('q')
  vim.rpcrequest(child, 'nvim_command', 'TomoriCompletion off')
  check('AI off', 'vim.g.tomori_ai_status')
  check(false, [[pcall(vim.api.nvim_get_autocmds, { group = 'tomori.completion' }) and #vim.api.nvim_get_autocmds({ group = 'tomori.completion' }) > 0]], 'listeners after opting out')
  check('', 'vim.v.errmsg')
end, debug.traceback)
vim.fn.jobstop(child)
vim.fn.jobwait({ child }, 2000)
vim.fn.delete(scratch, 'rf')
assert(ok, message)
