-- Sends real mouse events to the floating menus of a child editor. Plugin data and
-- the credential service are stubs, so no click can reach a real one.
assert(vim.uv.os_homedir() ~= vim.uv.os_get_passwd().homedir, 'refusing to run in the real home directory')

local scratch = vim.fn.tempname()
vim.fn.mkdir(scratch .. '/project/.git', 'p')
local module = assert(vim.api.nvim_get_runtime_file('lua/tomori/ui/init.lua', false)[1])
local source = vim.fn.fnamemodify(module, ':h:h:h:h')
local child = vim.fn.jobstart(
  { vim.v.progpath, '--embed', '--headless', '--clean', '-n' },
  { rpc = true, cwd = scratch .. '/project' }
)
assert(child > 0, 'the child editor did not start')

local function lua(code, ...)
  return vim.rpcrequest(child, 'nvim_exec_lua', code, { ... })
end
local function check(expected, code, label)
  local actual
  local ok = vim.wait(1000, function()
    actual = lua('return ' .. code)
    return vim.deep_equal(actual, expected)
  end, 5)
  assert(ok, ('%s: expected %s, got %s'):format(label or code, vim.inspect(expected), vim.inspect(actual)))
end
local function settle()
  vim.wait(25, function()
    return false
  end, 5)
end
local function input(keys)
  vim.rpcrequest(child, 'nvim_input', keys)
  settle()
end
local function send(button, action, place)
  vim.rpcrequest(child, 'nvim_input_mouse', button, action, '', 0, place[1], place[2])
end
local function mouse(button, action, place)
  send(button, action, place)
  settle()
end
-- Clicks at the same place in quick succession are double clicks. Most tests need single ones.
local function click(place, repeated)
  if not repeated then
    lua('vim.o.mousetime = 0')
  end
  mouse('left', 'press', place)
  mouse('left', 'release', place)
  lua('vim.o.mousetime = 500')
end
---Return the screen cell of a text in the row that contains a label.
local function at(label, text)
  local place = lua([[local label, text = ...
    for line, content in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
      if content:find(label, 1, true) then
        local column = assert(content:find(text or label, 1, true), content)
        local position = vim.fn.screenpos(0, line, column)
        return { position.row - 1, position.col - 1 }
      end
    end]], label, text)
  assert(type(place) == 'table' and place[1] >= 0, label .. ' is not visible')
  return place
end
local function count_writes()
  lua([[writes = 0
    vim.api.nvim_buf_attach(0, false, { on_lines = function() writes = writes + 1 end })]])
end

local ok, message = xpcall(function()
  vim.rpcrequest(child, 'nvim_ui_attach', 100, 40, { rgb = true })
  lua([[
    vim.o.runtimepath = vim.fn.escape(..., '\\,') .. ',' .. vim.o.runtimepath
    require('tomori.core').setup()
    notices, commands = {}, {}
    vim.notify = function(message) table.insert(notices, message) end
    for _, name in ipairs({ 'TomoriPlugins', 'TomoriSecrets', 'TomoriCompletion', 'TomoriAgent', 'TomoriExplorer' }) do
      vim.api.nvim_create_user_command(name, function() table.insert(commands, name) end, {})
    end
    function row(label)
      for _, line in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
        if line:find(label, 1, true) then return line end
      end
    end
    function selected()
      return vim.api.nvim_get_current_line():match('^ ?> [* ]*(%S+)')
    end
    function shows(label, text)
      return row(label):find(text, 1, true) ~= nil
    end
    vim.api.nvim_buf_set_lines(0, 0, -1, false, vim.split(('text\n'):rep(200), '\n'))
    editor = vim.api.nvim_get_current_win()
  ]], source)
  local options = '{ vim.o.mouse, vim.o.mousemodel, vim.o.mousescroll, vim.o.mousemoveevent, vim.o.timeoutlen }'
  local initial = lua('return ' .. options)

  -- Settings: a press selects, and a release over the same value changes the draft.
  lua([[require('tomori.settings.ui').open()]])
  check('tomori-settings', 'vim.bo.filetype')
  local value = at('Word wrap', '[')
  mouse('left', 'press', value)
  check({ 'Word', true }, [[{ selected(), shows('Word wrap', '[ ] Off') }]], 'the press only selects')
  mouse('left', 'release', { value[1], value[2] + 3 })
  check(true, [[shows('Word wrap', '[x] On')]], 'a release elsewhere on the value')
  click(at('Line numbers'))
  check({ 'Line', true }, [[{ selected(), shows('Line numbers', '[x] On') }]], 'a label only selects')

  -- Leaving the value cancels the change, even after returning to it.
  value = at('Relative line', '[')
  local before = lua([[return row('Relative line'):sub(4)]])
  local away = at('Line numbers', '[')
  for _, path in ipairs({ { away }, { away, value }, { { value[1], value[2] - 5 }, value } }) do
    mouse('left', 'press', value)
    for _, place in ipairs(path) do
      mouse('left', 'drag', place)
    end
    mouse('left', 'release', path[#path])
    check({ before, 'n' }, [[{ row('Relative line'):sub(4), vim.fn.mode() }]], 'a cancelled drag')
  end
  mouse('left', 'release', value)
  check(before, [[row('Relative line'):sub(4)]], 'a release without a press')
  mouse('left', 'press', value)
  mouse('wheel', 'down', value)
  mouse('left', 'release', value)
  check(before, [[row('Relative line'):sub(4)]], 'scrolling during a click')
  mouse('left', 'press', value)
  vim.rpcrequest(child, 'nvim_ui_try_resize', 100, 41)
  settle()
  mouse('left', 'release', value)
  check(before, [[row('Relative line'):sub(4)]], 'resizing during a click')
  vim.rpcrequest(child, 'nvim_ui_try_resize', 100, 40)
  settle()

  -- Blank rows and the border do nothing.
  click(at('Word wrap'))
  count_writes()
  local tools = at(' Tools')
  click({ tools[1] - 1, tools[2] + 5 })
  click(tools)
  click({ at('Word wrap')[1], tools[2] - 1 })
  check({ 'Word', 0 }, '{ selected(), writes }', 'inert rows')

  -- A choice steps back on its left arrow and forward elsewhere.
  local choice = lua([[for _, line in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
    if line:find('< %d+ >') then return { line:match('^[ >*]*(.-)%s+<'), line:match('< %d+ >') } end
  end]])
  click(at(choice[1], '>'))
  check(false, ('shows(%q, %q)'):format(choice[1], choice[2]), 'the next choice')
  click(at(choice[1], '<'))
  check(true, ('shows(%q, %q)'):format(choice[1], choice[2]), 'the previous choice')

  -- The wheel stops at both ends without touching the buffer.
  local over = at('Word wrap')
  for _ = 1, 40 do
    send('wheel', 'up', over)
  end
  check('Line', 'selected()')
  settle()
  lua('writes = 0')
  for _ = 1, 10 do
    send('wheel', 'up', over)
  end
  settle()
  check({ 'Line', 0 }, '{ selected(), writes }', 'the first row')
  mouse('wheel', 'down', over)
  check('Relative', 'selected()', 'one row for each step')
  for _ = 1, 40 do
    send('wheel', 'down', over)
  end
  check('choco-pi', 'selected()')
  settle()
  lua('writes = 0')
  mouse('wheel', 'down', over)
  mouse('wheel', 'right', over)
  check({ 'choco-pi', 0 }, '{ selected(), writes }', 'the last row')

  -- Tools open on release and never drop unsaved changes.
  local tool = at('Plugins')
  click(tool)
  check({ 'tomori-settings', 0, 1 }, '{ vim.bo.filetype, #commands, #notices }', 'an unsaved draft')
  input('q')
  lua([[require('tomori.settings.ui').open()]])
  check(true, [[shows('Word wrap', '[ ] Off')]], 'a click saved the draft')
  -- The reopened menu can cover the last click, which must not count as a double click.
  lua('vim.o.mousetime = 0')
  mouse('left', 'press', at('Plugins'))
  check(0, '#commands')
  mouse('left', 'release', at('Plugins'))
  lua('vim.o.mousetime = 500')
  check({ { 'TomoriPlugins' }, '' }, '{ commands, vim.bo.filetype }', 'opening a tool')

  -- On a short screen, clicks do not scroll and the wheel scrolls by one row.
  vim.rpcrequest(child, 'nvim_ui_try_resize', 60, 12)
  lua([[require('tomori.settings.ui').open()]])
  over = { 5, 20 }
  for _ = 1, 12 do
    mouse('wheel', 'down', over)
  end
  local top = lua([[return vim.fn.line('w0')]])
  assert(top > 1, 'the menu did not scroll')
  value = lua([[local first = vim.fn.line('w0')
    for line = first, vim.fn.line('w$') do
      local text = vim.fn.getline(line)
      local column = text:find('[', 1, true)
      if column and text:find('%] O[nf]') then
        local position = vim.fn.screenpos(0, line, column)
        return { position.row - 1, position.col - 1, line, text:sub(4) }
      end
    end]])
  click(value)
  check(true, ([[vim.fn.line('.') == %d and vim.fn.line('w0') == %d and vim.fn.getline('.'):sub(4) ~= %q]]):format(
    value[3], top, value[4]), 'a click in a scrolled menu')
  mouse('wheel', 'up', over)
  check(true, ([[vim.fn.line('w0') >= %d and vim.fn.line('w0') <= vim.fn.line('.')]]):format(top - 3), 'scrolling back')
  input('q')
  vim.rpcrequest(child, 'nvim_ui_try_resize', 100, 40)
  settle()

  -- Outside the menu, the wheel and clicks belong to the editor.
  lua([[require('tomori.settings.ui').open(); menu = vim.api.nvim_get_current_win()]])
  mouse('wheel', 'down', { 20, 2 })
  check({ true, 'Line' }, [[{ vim.fn.line('w0', editor) > 1, selected() }]], 'the wheel outside')
  mouse('left', 'press', { 20, 2 })
  check(true, 'vim.api.nvim_get_current_win() == editor', 'a click outside')
  mouse('left', 'drag', { 22, 4 })
  mouse('left', 'release', { 22, 4 })
  check('v', 'vim.fn.mode()', 'selecting text outside')
  input('<Esc>')
  lua([[vim.api.nvim_set_current_win(menu)]])
  input('q')

  -- Plugins: only the switch acts, and moving updates a fixed number of lines.
  lua([[
    local items = {}
    for index = 1, 85 do
      items[index] = { name = ('p%03d'):format(index), status = 'installed', enabled = false, loaded = false,
        source = 'https://example.invalid/p', locked = ('a'):rep(40), head = ('a'):rep(40), path = '/none/p' .. index }
    end
    changes, scans = {}, 0
    local inventory = require('tomori.packages.inventory')
    inventory.scan = function() scans = scans + 1; return { items = items } end
    inventory.blocker = function() end
    require('tomori.packages.state').set_enabled = function(name, enabled)
      table.insert(changes, name)
      for _, item in ipairs(items) do
        if item.name == name then item.enabled = enabled end
      end
      return true
    end
    function content()
      local marks = {}
      for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(0, vim.api.nvim_get_namespaces().tomori_packages, 0, -1, { details = true })) do
        local detail = mark[4]
        table.insert(marks, table.concat({ mark[2], mark[3], detail.end_col or '', detail.hl_group or detail.line_hl_group }, ' '))
      end
      table.sort(marks)
      return { vim.api.nvim_buf_get_lines(0, 0, -1, false), marks }
    end
    require('tomori.packages.ui').open()
    scans = 0
  ]])
  click(at('p003'))
  check({ 'p003', 0 }, '{ selected(), #changes }', 'a name only selects')
  click(at('p005', 'not loaded'))
  check({ 'p005', 0, 0 }, '{ selected(), #changes, scans }', 'a status only selects')
  value = at('p007', '[ ]')
  mouse('left', 'press', value)
  mouse('left', 'drag', { value[1] + 1, value[2] })
  mouse('left', 'drag', value)
  mouse('left', 'release', value)
  check({ 'p007', 0 }, '{ selected(), #changes }', 'a cancelled switch')
  click(at('p007', '[ ]'))
  check({ { 'p007' }, true }, [[{ changes, shows('p007 ', '[x] on') }]], 'a switch')
  -- The list moved under the pointer, so the second click must not hit another plugin.
  lua('changes = {}')
  value = at('p009', '[ ]')
  click(value, true)
  click(value, true)
  check(true, [[#changes >= 1 and changes[1] == 'p009' and vim.tbl_count(vim.iter(changes):fold({}, function(all, name)
    all[name] = true; return all end)) == 1]], 'a double click')

  over = { 20, 40 }
  count_writes()
  lua([[marks = 0
    local set = vim.api.nvim_buf_set_extmark
    vim.api.nvim_buf_set_extmark = function(...) marks = marks + 1; return set(...) end]])
  for _ = 1, 30 do
    send('wheel', 'down', over)
  end
  check('p039', 'selected()', 'a burst of wheel steps')
  check(true, 'writes <= 120 and marks <= 150', 'work for each step')
  for _ = 1, 100 do
    send('wheel', 'down', over)
  end
  check('p085', 'selected()')
  settle()
  lua('writes, marks = 0, 0')
  mouse('wheel', 'down', over)
  check({ 'p085', 0, 0 }, '{ selected(), writes, marks }', 'the last plugin')
  for _ = 1, 20 do
    send('wheel', 'up', over)
  end
  check('p065', 'selected()')
  -- A click in a scrolled list keeps the clicked row under the pointer.
  local target = lua([[local line = vim.fn.line('w0') + 2
    local position = vim.fn.screenpos(0, line, 3)
    return { position.row - 1, position.col - 1, vim.fn.getline(line):match('p%d+') }]])
  click(target)
  check(target[3], 'selected()')
  check(target[1] + 1, 'vim.fn.screenrow()', 'the clicked row moved')
  -- Partial updates must leave the same text and highlights as a full redraw.
  for _, keys in ipairs({ '', 'gg', 'G', '5k', '3j' }) do
    if keys ~= '' then
      input(keys)
    end
    local partial = lua('return content()')
    lua([[require('tomori.packages.ui').open(); vim.api.nvim_exec_autocmds('VimResized', {})]])
    assert(vim.deep_equal(partial, lua('return content()')), 'a partial update differs after "' .. keys .. '"')
  end
  input('q')

  -- Completion: values edit the draft, and nothing is applied.
  lua([[
    checks, prompts, configured, runs = {}, 0, 0, 0
    package.loaded['tomori.completion.worker'] = {
      models = function(callback)
        callback({
          { provider = 'openai-codex', model = 'editor-default', default = true },
          { provider = 'second', model = 'editor-fast', default = false },
        })
      end,
    }
    package.loaded['tomori.security'] = {
      providers = { { id = 'openai', name = 'OpenAI' }, { id = 'anthropic', name = 'Anthropic' } },
      check = function(provider, callback)
        table.insert(checks, provider)
        vim.schedule(function() callback(true, 'stored', 'stored') end)
      end,
      changed = function() end,
    }
    package.loaded['tomori.security.keyring'] = {
      available = function() return true end,
      prompter = function() return 'zenity' end,
      run = function() runs = runs + 1 end,
    }
    require('tomori.completion.controller').configure = function() configured = configured + 1 end
    vim.ui.input = function() prompts = prompts + 1 end
    vim.cmd.file(vim.fn.getcwd() .. '/main.lua')
    vim.bo.modified = false
    require('tomori.completion.ui').open()
  ]])
  check('tomori-completion', 'vim.bo.filetype')
  check({ true, 0 }, [[{ shows('Model ID', 'editor-default'), #checks }]])
  click(at('Suggestions', 'off'))
  click(at('Model ID', 'editor-default'))
  check('tomori-completion-models', 'vim.bo.filetype')
  local fast = at('editor-fast')
  mouse('left', 'press', fast)
  check('tomori-completion-models', 'vim.bo.filetype', 'selection waits for release')
  mouse('left', 'release', fast)
  check({ true, true, true, 0, 0 }, [[{
    shows('Provider', 'second'), shows('Model ID', 'editor-fast'), shows('Suggestions', 'off'), #checks, configured
  }]], 'an account model changes the draft only')
  click(at('Account', 'choco-pi'))
  check(true, [[row('API key: stored') ~= nil]])
  click(at('Provider'))
  click(at('Suggestions'))
  check({ 'Suggestions', 1 }, '{ selected(), #checks }', 'labels only select')
  click(at('Suggestions', 'off'))
  check(true, [[shows('Suggestions', 'manual')]])
  over = at('Suggestions')
  for _ = 1, 5 do
    send('wheel', 'up', over)
  end
  check({ 'Account', 1, true }, [[{ selected(), #checks, shows('Suggestions', 'manual') }]], 'the wheel only selects')
  value = at('Provider', 'OpenAI')
  mouse('left', 'press', value)
  mouse('left', 'drag', at('Suggestions'))
  mouse('left', 'release', at('Suggestions'))
  check({ 'Provider', true }, [[{ selected(), shows('Provider', 'OpenAI') }]], 'a cancelled value')
  click(value)
  check({ true, true }, [[{ shows('Provider', 'Anthropic'), shows('Suggestions', 'off') }]], 'another provider')
  value = at('Model ID', '(press')
  mouse('left', 'press', value)
  check(0, 'prompts')
  mouse('left', 'release', value)
  check({ 1, 0 }, '{ prompts, configured }', 'the model prompt')
  input('q')
  check(0, 'configured')

  -- API keys: the mouse selects a provider and never starts or confirms an action.
  lua([[require('tomori.security.ui').open()]])
  check(true, [[shows('Anthropic', 'Stored')]])
  local checks = lua('return #checks')
  click(at('Anthropic', 'Stored'))
  click(at('Anthropic'), true)
  click(at('Anthropic'), true)
  check('Anthropic', 'selected()')
  click(at('Never type'))
  check('Anthropic', 'selected()')
  for _ = 1, 3 do
    send('wheel', 'up', at('Anthropic'))
  end
  check('OpenAI', 'selected()')
  input('d')
  click(at('Press y', 'y'))
  click(at('Anthropic'))
  mouse('wheel', 'down', at('Anthropic'))
  check({ 'OpenAI', true, 0 }, [[{ selected(), row('Press y') ~= nil, runs }]], 'a pending confirmation')
  check(checks, '#checks', 'a click read the key status')
  input('nq')

  check(initial, options, 'global mouse options')
  check(0, [[vim.fn.filereadable(vim.fn.stdpath('config') .. '/settings.json')]], 'a click saved the settings')
  check('', 'vim.v.errmsg')
end, debug.traceback)
vim.fn.jobstop(child)
vim.fn.jobwait({ child }, 2000)
vim.fn.delete(scratch, 'rf')
assert(ok, message)
