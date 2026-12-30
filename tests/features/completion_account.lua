-- Exercise real Insert-mode keys in a child editor, replacing only the external services.
local runtime = vim.fs.dirname(vim.api.nvim_get_runtime_file('lua/tomori/completion/init.lua', false)[1])
local child = vim.fn.jobstart({ vim.v.progpath, '--headless', '--embed', '--clean', '-n', '-i', 'NONE' }, { rpc = true })
assert(child > 0)

local function lua(code, ...)
  return vim.rpcrequest(child, 'nvim_exec_lua', code, { ... })
end

local function input(keys)
  vim.rpcrequest(child, 'nvim_input', keys)
end

local function await(condition)
  local done = vim.wait(2000, function()
    return lua('return ' .. condition) == true
  end, 10)
  if not done then
    error(condition .. ': ' .. lua([[return notice or vim.g.tomori_ai_status]]))
  end
end

local ok, err = xpcall(function()
  lua([[
    vim.opt.runtimepath:prepend(...)
    require('tomori.completion').setup()
    assert(not package.loaded['tomori.completion.worker'])
    assert(not package.loaded['tomori.security'])
    assert(not package.loaded['tomori.completion.controller'])
    requests, checks, cancels = {}, 0, 0
    package.loaded['tomori.security'] = {
      check = function(provider, callback)
        checks = checks + 1
        assert(provider == 'openai')
        callback(true)
      end,
    }
    package.loaded['tomori.completion.worker'] = {
      request = function(payload, callback)
        table.insert(requests, payload)
        reply = callback
      end,
      cancel = function() cancels = cancels + 1 end,
      stop = function() end,
    }
    vim.notify = function(message) notice = message end
    vim.cmd.edit('main.lua')
    vim.bo.filetype = 'lua'
    session = require('tomori.completion.session')
    controller = require('tomori.completion.controller')
    controller.DEBOUNCE_MS = 25
    root = assert(session.root(0))
    assert(not session.get(root))
    choice = { auth = 'choco-pi', provider = 'openai-codex', model = 'family/v1+test', mode = 'manual' }
  ]], vim.fs.normalize(runtime .. '/../../..'))
  input('ilocal answer = <C-g><CR>')
  await([[notice and notice:find('off for this project', 1, true) ~= nil]])
  lua([[
    assert(#requests == 0 and checks == 0)
    assert(controller.configure(root, choice))
    local saved = session.get(root)
    assert(vim.deep_equal(saved, choice))
    for _, invalid in ipairs({
      { auth = 'unknown' }, { auth = 'keyring' }, { provider = '' }, { provider = '../bad' },
      { provider = ('x'):rep(97) }, { model = ('x'):rep(201) }, { model = '*' }, { model = '' },
    }) do
      assert(not controller.configure(root, vim.tbl_extend('force', choice, invalid)))
      assert(session.get(root) == saved)
    end
    assert(not controller.configure(root, { auth = 'choco-pi', mode = 'manual' }))
    assert(session.valid_provider(('a'):rep(96)) and session.valid_model(('b'):rep(200)))
  ]])
  input('<C-g><CR>')
  await('#requests == 1')
  lua([[
    assert(vim.deep_equal(requests[1], {
      auth = choice.auth, provider = choice.provider, model = choice.model,
      prefix = 'local answer = ', suffix = '', filetype = 'lua',
    }))
    reply('42')
  ]])
  await([[vim.g.tomori_ai_status:find('Tab accepts', 1, true) ~= nil]])
  input('<Tab><Esc>')
  await([[vim.api.nvim_get_current_line() == 'local answer = 42' and vim.fn.mode() == 'n']])
  lua([[
    choice.mode = 'auto'
    assert(controller.configure(root, choice))
    vim.fn.mkdir('other/.git', 'p')
    vim.cmd('edit! other/main.lua')
    assert(not session.get(session.root(0)))
    notice = nil
  ]])
  input('ilocal other = <C-g><CR>')
  await([[notice and notice:find('off for this project', 1, true) ~= nil]])
  input('<Esc>')
  await([[vim.fn.mode() == 'n']])
  lua([[assert(#requests == 1); vim.cmd('edit! second.lua')]])
  input('ilocal value = ')
  await('#requests == 2')
  lua([[
    vim.o.columns = 87
    reply(nil, 'run choco-pi and use /login, then refresh the model list')
  ]])
  await([[vim.g.tomori_ai_status == 'AI paused']])
  lua([[
    assert(vim.fn.strdisplaywidth(notice) < vim.v.echospace, notice)
    assert(notice:find('/login', 1, true) and notice:find('paused', 1, true), notice)
  ]])
  input('1')
  await([[vim.api.nvim_get_current_line() == 'local value = 1']])
  vim.wait(100, function() return false end)
  lua([[assert(#requests == 2 and checks == 0)]])
  input('<C-g><CR>')
  await('#requests == 3')
  lua([[reply('23')]])
  await([[vim.g.tomori_ai_status:find('Tab accepts', 1, true) ~= nil]])
  input('<C-]>4')
  await('#requests == 4')
  lua([[reply('56')]])
  await([[vim.g.tomori_ai_status:find('Tab accepts', 1, true) ~= nil]])
  input('<C-]>7')
  await('#requests == 5')
  lua([[
    vim.cmd('TomoriCompletion off')
    assert(session.get(root).auth == 'choco-pi' and not session.any_enabled())
    assert(cancels == 1 and checks == 0)
    reply('late')
  ]])
  lua([[
    assert(not require('tomori.completion.inline').visible())
    assert(controller.configure(root, { auth = 'choco-pi', mode = 'off' }))
    assert(controller.configure(root, { auth = 'keyring', provider = 'openai', model = 'example', mode = 'manual' }))
  ]])
  input('<C-g><CR>')
  await('#requests == 6')
  lua([[
    assert(checks == 1)
    assert(vim.deep_equal(requests[6], {
      provider = 'openai', model = 'example', prefix = 'local value = 147', suffix = '', filetype = 'lua',
    }))
  ]])
end, debug.traceback)
vim.fn.jobstop(child)
assert(ok, err)
