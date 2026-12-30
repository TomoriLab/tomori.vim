-- Drives the title bar, file tabs and status bar in an attached child editor, so
-- that real mouse input and screen cells are tested. Other surfaces are replaced
-- with recorders and no terminal, agent or credential dialog is opened.
local module = vim.api.nvim_get_runtime_file('lua/tomori/ui/chrome.lua', false)[1]
local source = vim.fs.joinpath(module:gsub('/lua/tomori/ui/chrome%.lua$', ''), 'init.lua')

local child

local function request(method, ...)
  return vim.rpcrequest(child, method, ...)
end

local function lua(code, ...)
  return request('nvim_exec_lua', code, { ... })
end

local function settle()
  lua('vim.wait(20)')
  request('nvim_command', 'redraw')
end

local RECORDERS = [[
  _G.calls = {}
  local function record(module, methods)
    package.preload[module] = function()
      local result = {}
      for _, method in ipairs(methods) do
        result[method] = function(...)
          table.insert(_G.calls, { module, method, ... })
        end
      end
      return result
    end
  end
  record('tomori.ui.home', { 'open', 'startup' })
  record('tomori.ui.actions', { 'open' })
  record('tomori.ui.panel', { 'toggle' })
]]

local function start(width, height, files)
  local setup = vim.fn.tempname() .. '.lua'
  vim.fn.writefile(vim.split(RECORDERS, '\n'), setup)
  local command = { vim.v.progpath, '--embed', '-n', '-i', 'NONE', '-u', source, '--cmd', 'luafile ' .. setup }
  child = vim.fn.jobstart(vim.list_extend(command, files or {}), { rpc = true })
  assert(child > 0, 'the child editor did not start')
  request('nvim_ui_attach', width, height, { rgb = true })
  settle()
  -- With no pause limit, separate clicks never count as a double click.
  request('nvim_set_option_value', 'mousetime', 0, {})
end

local function stop()
  local message = request('nvim_get_vvar', 'errmsg')
  assert(message == '', 'the child editor reported: ' .. message)
  pcall(request, 'nvim_command', 'qall!')
  vim.fn.jobstop(child)
end

---Return the text of one screen row.
local function row(index)
  return lua(
    [[
    local index = ...
    local cells, column = {}, 1
    while column <= vim.o.columns do
      local cell = vim.fn.screenstring(index, column)
      cells[#cells + 1] = cell
      column = column + math.max(1, vim.fn.strdisplaywidth(cell))
    end
    return table.concat(cells)
  ]],
    index
  )
end

---Return the zero-based screen column of a text.
local function column_of(index, text)
  local line = row(index)
  local at = assert(line:find(text, 1, true), ('%q is not in %q'):format(text, line))
  return vim.fn.strdisplaywidth(line:sub(1, at - 1))
end

local function press(index, column, button)
  request('nvim_input_mouse', button or 'left', 'press', '', 0, index - 1, column)
  request('nvim_input_mouse', button or 'left', 'release', '', 0, index - 1, column)
  settle()
end

local function click(index, text, offset, button)
  press(index, column_of(index, text) + (offset or 0), button)
end

local function called(...)
  local expected, actual = { { ... } }, lua('local result = _G.calls; _G.calls = {}; return result')
  assert(vim.deep_equal(actual, expected), vim.inspect({ expected = expected, actual = actual }))
end

local function name()
  return vim.fs.basename(request('nvim_buf_get_name', 0))
end

local function has(index, text, absent)
  local line = row(index)
  assert((line:find(text, 1, true) ~= nil) ~= (absent or false), ('%q in %q'):format(text, line))
end

vim.fn.mkdir('one', 'p')
vim.fn.mkdir('two', 'p')
local FILES = { 'one/same.lua', 'two/same.lua', '100% 한글.txt', 'last.txt' }
for _, path in ipairs(FILES) do
  vim.fn.writefile({ 'first', 'second', 'third', 'fourth' }, path)
end

-- Title bar geometry and actions.
start(140, 42, FILES)
assert(lua('return #_G.calls') == 0, 'file arguments must not open the start page')
has(1, ' ◈ tomori  File  Edit  View  Go  Help ')
has(1, ' Commands F1  Terminal  AI  Settings ')
local before = column_of(1, 'Find files') - 1
local after = 140 - (column_of(1, 'Ctrl P') + 7)
assert(math.abs(before - after) <= 1, ('the search box is not centered: %d, %d'):format(before, after))

click(1, 'tomori')
called('tomori.ui.home', 'open')
for _, menu in ipairs({ 'File', 'Edit', 'View', 'Go', 'Help' }) do
  local column = column_of(1, ' ' .. menu .. ' ')
  press(1, column)
  called('tomori.ui.actions', 'open', menu, column)
end
click(1, 'Commands')
called('tomori.ui.actions', 'open')
click(1, 'Terminal')
called('tomori.ui.panel', 'toggle', 'terminal')
click(1, 'File', 0, 'right')
assert(lua('return #_G.calls') == 0, 'only the left button opens a menu')

for _, input in ipairs({ 'i', 'R', 'gh' }) do
  request('nvim_input', input)
  settle()
  click(1, 'File')
  called('tomori.ui.actions', 'open', 'File', 10)
  assert(request('nvim_get_mode').mode ~= 'n', 'the menu must see the mode it was opened from')
  request('nvim_input', '<Esc>')
  settle()
end
request('nvim_input', 'i<F1><Esc>')
settle()
called('tomori.ui.actions', 'open')
request('nvim_input', 'i')
settle()
click(1, 'tomori')
called('tomori.ui.home', 'open')
assert(request('nvim_get_mode').mode == 'n', 'the start page must open from Normal mode')

-- File tabs: labels, selection, unsaved state and closing.
lua([[vim.cmd('silent argdo edit'); vim.cmd('buffer 1')]])
settle()
has(2, 'one/same.lua')
has(2, 'two/same.lua')
click(2, '한글')
assert(name() == '100% 한글.txt', name())
click(2, 'last.txt', 0, 'middle')
has(2, 'last.txt', true)
assert(name() == '100% 한글.txt', name())

lua([[
  _G.answers, _G.prompts = { 3, 1, 2, 1 }, 0
  vim.fn.confirm = function()
    _G.prompts = _G.prompts + 1
    return table.remove(_G.answers, 1)
  end
  vim.fn.input = function() return 'new %#.txt' end
]])
request('nvim_buf_set_lines', 0, 0, 1, true, { 'changed' })
settle()
has(2, '한글.txt ● ×')
-- Undo and redo must update the marker without switching tabs or saving.
request('nvim_command', 'silent undo')
settle()
has(2, '한글.txt ●', true)
request('nvim_command', 'silent redo')
settle()
has(2, '한글.txt ● ×')
click(2, '●', 2)
assert(name() == '100% 한글.txt' and request('nvim_get_option_value', 'modified', {}), 'cancel must keep the text')
click(2, '●', 2)
assert(vim.fn.readfile('100% 한글.txt')[1] == 'changed', 'save must write the file')
has(2, '한글', true)

request('nvim_buf_set_lines', 0, 0, 1, true, { 'discarded' })
settle()
local discarded = request('nvim_buf_get_name', 0)
click(2, '●', 2)
assert(vim.fn.readfile(discarded)[1] == 'first', 'discard must not write')

-- An untitled file is saved under exactly the name that was typed.
request('nvim_command', 'enew')
request('nvim_buf_set_lines', 0, 0, -1, true, { 'new text' })
settle()
click(2, '●', 2)
assert(vim.fn.readfile('new %#.txt')[1] == 'new text', 'the untitled file was not saved')
assert(lua('return _G.prompts') == 4, 'each unsaved file needs one answer')

-- Splits: every window shows its file, and only the last used one lists them all.
request('nvim_command', 'edit last.txt')
request('nvim_command', 'edit 100\\%\\ 한글.txt')
request('nvim_command', 'vsplit')
request('nvim_command', 'buffer last.txt')
settle()
local line = row(2)
local left, right = line:match('^(.-)│(.*)$')
assert(left:find('한글', 1, true) and not left:find('last.txt', 1, true), left)
assert(right:find('한글', 1, true) and right:find('last.txt', 1, true), right)
local target = lua('return vim.fn.win_getid(1)')
press(2, 4)
assert(request('nvim_get_current_win') == target, 'a tab must act in its own window')
assert(name() == '100% 한글.txt', name())

-- Winbars of others, panels, floats and the start page are left alone.
local kept = lua([[
  local chrome = require('tomori.ui.chrome')
  vim.wo.winbar = 'mine'
  vim.cmd.edit('last.txt')
  vim.wo.winbar = 'mine'
  vim.api.nvim_exec_autocmds('BufEnter', {})
  vim.wait(20)
  local result = { vim.wo.winbar }
  vim.cmd('new | setlocal buftype=nofile filetype=tomori-home')
  vim.wait(20)
  result[2] = vim.wo.winbar
  vim.cmd('only | setlocal buftype= filetype=')
  vim.wait(20)
  result[3] = vim.wo.winbar == chrome.WINBAR
  local win = vim.api.nvim_open_win(0, true, { relative = 'editor', row = 5, col = 5, width = 20, height = 5 })
  vim.wait(20)
  result[4] = vim.wo.winbar
  vim.api.nvim_win_close(win, true)
  return result
]])
assert(vim.deep_equal(kept, { 'mine', '', true, '' }), vim.inspect(kept))

-- The status bar counts problems and opens their panel.
request('nvim_command', 'edit one/same.lua')
lua([[
  vim.diagnostic.set(vim.api.nvim_create_namespace('test'), 0, {
    { lnum = 0, col = 0, message = 'error', severity = 1 },
    { lnum = 1, col = 0, message = 'warning', severity = 2 },
    { lnum = 2, col = 0, message = 'warning', severity = 2 },
  })
]])
settle()
has(41, 'E1 W2')
has(41, 'one/same.lua')
click(41, 'E1 W2')
called('tomori.ui.panel', 'toggle', 'problems')

-- A colorscheme chosen by the user survives a repeated setup.
lua([[
  vim.cmd.colorscheme('habamax')
  local before = vim.api.nvim_get_hl(0, { name = 'Normal' })
  require('tomori.ui').setup()
  local count = #vim.api.nvim_get_autocmds({ group = 'tomori.ui' })
  require('tomori.ui').setup()
  assert(vim.g.colors_name == 'habamax', 'the colorscheme was replaced')
  assert(vim.deep_equal(before, vim.api.nvim_get_hl(0, { name = 'Normal' })), 'the editor colors were replaced')
  assert(#vim.api.nvim_get_autocmds({ group = 'tomori.ui' }) == count, 'setup duplicated its autocommands')
]])
settle()
stop()

-- Every size fills the rows exactly, and the active file is always visible.
for _, size in ipairs({ { 140, 42 }, { 100, 30 }, { 80, 24 }, { 60, 20 }, { 40, 12 }, { 30, 10 }, { 20, 8 } }) do
  local width, height = unpack(size)
  start(width, height, FILES)
  lua([[vim.cmd('silent argdo edit')]])
  settle()
  for _, field in ipairs({ 'tabline', 'statusline', 'winbar' }) do
    local evaluated = lua(
      [[
      local field = ...
      return vim.api.nvim_eval_statusline(vim.o[field], { use_tabline = field == 'tabline',
        use_winbar = field == 'winbar', maxwidth = 1000 })
    ]],
      field
    )
    assert(evaluated.width <= math.max(width, field == 'tabline' and 0 or 1000), field .. ' is too wide at ' .. width)
  end
  has(2, '.txt')
  has(height - 1, 'NORMAL')
  has(height - 1, 'Ln 1, Col 1', width < 24)
  for index = 1, 4 do
    request('nvim_command', 'buffer ' .. index)
    settle()
    has(2, '▎')
    has(2, '×')
  end
  stop()
end

-- Without arguments, only the start page decides what an attached editor shows.
start(100, 30)
called('tomori.ui.home', 'startup')
stop()
