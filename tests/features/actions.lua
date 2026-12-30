-- Drives the top menus and the command palette of a child editor with real keys and
-- mouse events. Commands that would open other features are stubs.
assert(vim.uv.os_homedir() ~= vim.uv.os_get_passwd().homedir, 'refusing to run in the real home directory')

local scratch = vim.fn.tempname()
vim.fn.mkdir(scratch .. '/project/.git', 'p')
local module = assert(vim.api.nvim_get_runtime_file('lua/tomori/ui/actions.lua', false)[1])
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
local function mouse(button, action, place)
  vim.rpcrequest(child, 'nvim_input_mouse', button, action, '', 0, place[1], place[2])
  settle()
end
local function click(place)
  lua('vim.o.mousetime = 0')
  mouse('left', 'press', place)
  mouse('left', 'release', place)
  lua('vim.o.mousetime = 500')
end
local function at(label)
  local place = lua([[return place(...)]], label)
  assert(type(place) == 'table' and place[1] >= 0, label .. ' is not visible')
  return place
end
local function open(name, column)
  lua([[require('tomori.ui.actions').open(...)]], name, column)
  settle()
end
local function resize(columns, lines)
  vim.rpcrequest(child, 'nvim_ui_try_resize', columns, lines)
  settle()
end
local CLOSED = '{ floats(), vim.api.nvim_get_current_win() == editor, vim.fn.mode(), vim.o.mousemoveevent }'

local ok, message = xpcall(function()
  vim.rpcrequest(child, 'nvim_ui_attach', 120, 36, { rgb = true })
  lua([[
    vim.o.runtimepath = vim.fn.escape(..., '\\,') .. ',' .. vim.o.runtimepath
    require('tomori.core').setup()
    vim.o.showtabline, vim.o.laststatus = 2, 3
    bar_clicks = 0
    function _G.BarClick(index, _, button)
      bar_clicks = bar_clicks + 1
      local names, columns = { 'File', 'Edit', 'View', 'Go', 'Help' }, { 10, 16, 22, 28, 32 }
      if button == 'l' then require('tomori.ui.actions').open(names[index], columns[index]) end
    end
    vim.o.tabline = '  tomori  %1@v:lua.BarClick@ File %X%2@v:lua.BarClick@ Edit %X'
      .. '%3@v:lua.BarClick@ View %X%4@v:lua.BarClick@ Go %X%5@v:lua.BarClick@ Help %X%='
    notices, ran = {}, {}
    vim.notify = function(text) table.insert(notices, text) end
    for _, name in ipairs({ 'TomoriFiles', 'TomoriExplorer', 'Settings', 'TomoriAgent', 'TomoriVersion' }) do
      vim.api.nvim_create_user_command(name, function()
        table.insert(ran, { name, vim.fn.mode(), vim.api.nvim_get_current_win() == editor })
      end, {})
    end
    vim.keymap.set({ 'n', 'i', 'x', 't' }, '<F1>', function() require('tomori.ui.actions').open() end)
    vim.keymap.set('n', '<C-p>', '<Cmd>TomoriFiles<CR>')
    function floats()
      return #vim.tbl_filter(function(win)
        return vim.api.nvim_win_get_config(win).relative ~= ''
      end, vim.api.nvim_list_wins())
    end
    function list()
      for _, win in ipairs(vim.api.nvim_list_wins()) do
        local config = vim.api.nvim_win_get_config(win)
        if config.relative ~= '' and vim.bo[vim.api.nvim_win_get_buf(win)].filetype ~= 'tomori-prompt' then
          return win
        end
      end
    end
    function lines() return vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(list()), 0, -1, false) end
    function place(label)
      for line, content in ipairs(lines()) do
        local column = content:find(label, 1, true)
        if column then
          local position = vim.fn.screenpos(list(), line, column)
          return { position.row - 1, position.col - 1 }
        end
      end
    end
    function selected()
      local win = list()
      if not win or not vim.wo[win].cursorline then return nil end
      local text = lines()[vim.fn.line('.', win)]
      return vim.trim((text:gsub('✓', ' '))):match('^(.-)%s%s') or vim.trim(text)
    end
    function menu() return package.loaded['tomori.ui.actions'].current() end
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'alpha', 'beta', 'gamma' })
    vim.bo.modified = false
    editor = vim.api.nvim_get_current_win()
  ]], source)

  -- Clicking a label anchors its menu there. A second click closes it.
  click({ 0, 11 })
  check({ 'File', 'New File', 1, 10, 1 }, [[{ menu(), selected(), vim.api.nvim_win_get_config(list()).row,
    vim.api.nvim_win_get_config(list()).col, bar_clicks }]], 'the File menu')
  check(true, [[(function()
    local widths = {}
    for _, line in ipairs(lines()) do widths[vim.fn.strdisplaywidth(line)] = true end
    return vim.tbl_count(widths) == 1
  end)()]], 'aligned rows')
  check({ true, false }, [[{ table.concat(lines(), '\n'):find('Ctrl+P', 1, true) ~= nil,
    table.concat(lines(), '\n'):find('Plugins', 1, true) ~= nil }]], 'only real commands and shortcuts')
  click({ 0, 11 })
  check({ 0, true, 'n', false }, CLOSED, 'the label toggles its menu')
  click({ 0, 11 })
  click({ 0, 17 })
  check({ 'Edit', 1 }, '{ menu(), floats() }', 'another label switches')
  mouse('move', '', { 0, 23 })
  check({ 'View', 1, 22 }, '{ menu(), floats(), vim.api.nvim_win_get_config(list()).col }', 'hovering a label')
  mouse('move', '', at('Split Down'))
  check('Split Down', 'selected()', 'hovering a row')
  input('<Esc>')
  check({ 0, true, 'n', false }, CLOSED, 'Escape')

  -- Keys move between menus and rows, and skip dividers and disabled rows.
  open('File', 10)
  input('<Right>')
  check({ 'Edit', 16 }, '{ menu(), vim.api.nvim_win_get_config(list()).col }')
  input('<Left><S-Tab>')
  check('Help', 'menu()')
  input('<Tab>')
  check({ 'File', 'New File' }, '{ menu(), selected() }')
  input('<Down>')
  check('Open File…', 'selected()')
  input('<Down>')
  check('Save', 'selected()')
  input('<Up><Up><Up>')
  check('Quit', 'selected()', 'wrapping')
  input('s')
  check('Save', 'selected()', 'a first letter')
  input('q')
  check({ 0, true, 'n', false }, CLOSED, 'q')

  -- A press only selects. Leaving the row, scrolling or resizing cancels the click.
  open('File', 10)
  local target = at('Open File')
  mouse('left', 'press', target)
  check({ 'Open File…', 0 }, '{ selected(), #ran }', 'the press')
  mouse('left', 'drag', at('New File'))
  mouse('left', 'drag', target)
  mouse('left', 'release', target)
  check({ 1, 0 }, '{ floats(), #ran }', 'a cancelled drag')
  mouse('left', 'press', target)
  mouse('wheel', 'down', target)
  check('Save', 'selected()', 'the wheel')
  mouse('left', 'release', target)
  check({ 1, 0 }, '{ floats(), #ran }', 'scrolling during a click')
  click({ target[1], 10 })
  click(at('─'))
  check({ 1, 0 }, '{ floats(), #ran }', 'the border and dividers')
  click(target)
  check({ 0, { { 'TomoriFiles', 'n', true } } }, '{ floats(), ran }', 'a click')
  lua('ran = {}')

  open('File', 10)
  mouse('left', 'press', at('Open File'))
  resize(80, 24)
  check({ 0, true, 'n', false }, CLOSED, 'resizing')
  mouse('left', 'release', { 3, 14 })
  check(0, '#ran')
  resize(120, 36)

  -- A click outside only dismisses the menu.
  lua([[vim.api.nvim_win_set_cursor(editor, { 1, 0 })]])
  open('Go', 28)
  click({ 3, 100 })
  check({ 0, true, 'n', false }, CLOSED, 'a click outside')
  check({ 1, 0 }, 'vim.api.nvim_win_get_cursor(editor)', 'the click did not move the cursor')
  open('Go', 28)
  mouse('right', 'press', at('Go to Line'))
  mouse('middle', 'press', at('Go to Line'))
  check({ 1, 'n' }, '{ floats(), vim.fn.mode() }', 'other buttons')
  input('<Esc>')

  -- A disabled row is visible but inert.
  open('Edit', 16)
  click(at('Cut'))
  check({ 1, 'alpha' }, [[{ floats(), vim.api.nvim_buf_get_lines(0, 0, 1, false)[1] == '' and '' or
    vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(editor), 0, 1, false)[1] }]], 'a disabled row')
  input('<Esc>')

  -- Insert mode, the end of a line and a selection survive a dismissed menu.
  input('A!')
  click({ 0, 11 })
  check({ 'File', 'n' }, '{ menu(), vim.fn.mode() }')
  input('<Esc>?')
  check({ 'alpha!?', 'i' }, '{ vim.api.nvim_get_current_line(), vim.fn.mode() }', 'typing continues')
  input('<F1>')
  check({ 2, 'i' }, '{ floats(), vim.fn.mode() }')
  input('<Esc>.')
  check({ 'alpha!?.', 'i', 0 }, '{ vim.api.nvim_get_current_line(), vim.fn.mode(), floats() }', 'after the palette')
  open('Edit', 16)
  input('u<CR>')
  check({ 'alpha!?', 'i' }, '{ vim.api.nvim_get_current_line(), vim.fn.mode() }', 'undo keeps typing')
  input('<Esc>0vl')
  open('Edit', 16)
  input('<Esc>')
  check({ 'v', 1, 2 }, [[{ vim.fn.mode(), vim.fn.col('v'), vim.fn.col('.') }]], 'the selection')
  input('<Esc>')
  open('Edit', 16)
  input('s<CR>')
  check({ 'V', 1, 3 }, [[{ vim.fn.mode(), vim.fn.line('v'), vim.fn.line('.') }]], 'Select All')
  input('<Esc>')

  -- The palette filters names, never runs its text, and closes before a command runs.
  input('<F1>')
  check({ 2, 'i', true }, '{ floats(), vim.fn.mode(), vim.o.mousemoveevent }')
  input('explr')
  check('Explorer', 'selected()', 'a fuzzy match')
  input('<CR>')
  check({ 0, { { 'TomoriExplorer', 'n', true } } }, '{ floats(), ran }', 'Enter in the palette')
  lua('ran = {}')
  input('<F1>')
  input('lua injected = 1<CR>')
  check({ 2, true }, '{ floats(), injected == nil }', 'text is not executed')
  check('No matching commands', 'vim.trim(lines()[1])')
  input('<C-u>version')
  click(at('Version Details'))
  check({ 0, { { 'TomoriVersion', 'n', true } } }, '{ floats(), ran }', 'a click in the palette')
  lua('ran = {}')
  input('<F1>')
  input('<F1>')
  check({ 0, true, 'n', false }, CLOSED, 'F1 toggles')
  input('<F1>')
  click({ 0, 23 })
  check({ 'View', 1 }, '{ menu(), floats() }', 'from the palette to a menu')
  input('<F1>')
  check({ 2, 'i' }, '{ floats(), vim.fn.mode() }', 'from a menu to the palette')
  resize(119, 36)
  check({ 0, true, 'n', false }, CLOSED, 'resizing the palette')

  -- Focus taken by something else is not taken back.
  open('File', 10)
  lua([[vim.cmd('botright vnew'); other = vim.api.nvim_get_current_win()]])
  check({ 0, true }, '{ floats(), vim.api.nvim_get_current_win() == other }', 'lost focus')
  lua([[vim.api.nvim_win_close(other, true); vim.api.nvim_set_current_win(editor)]])

  -- Dialogs keep the focus.
  lua([[dialog = vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true), true,
    { relative = 'editor', row = 5, col = 5, width = 20, height = 3 })]])
  click({ 0, 11 })
  input('<F1>')
  check({ 1, true }, '{ floats(), vim.api.nvim_get_current_win() == dialog }', 'an open dialog')
  lua([[vim.api.nvim_win_close(dialog, true)]])

  -- Commands act on the file when a sidebar has the focus.
  lua([[vim.cmd('topleft 20vnew'); vim.bo.buftype = 'nofile'; side = vim.api.nvim_get_current_win()]])
  open('View', 22)
  mouse('left', 'press', at('Word Wrap'))
  mouse('left', 'release', at('Word Wrap'))
  check({ false, true, true }, '{ vim.wo[editor].wrap, vim.wo[side].wrap, vim.api.nvim_get_current_win() == side }',
    'word wrap')
  lua([[vim.api.nvim_win_close(side, true); vim.api.nvim_set_current_win(editor)]])

  -- Names are literal, existing files need a confirmation, and Cancel keeps the changes.
  vim.fn.writefile({ 'original' }, scratch .. '/project/taken.txt')
  open('File', 10)
  input('s<CR>')
  input('%name $HOME.txt<CR>')
  check({ '%name $HOME.txt', false }, [[{ vim.fs.basename(vim.api.nvim_buf_get_name(0)), vim.bo.modified }]], 'Save')
  assert(vim.fn.filereadable(scratch .. '/project/%name $HOME.txt') == 1, 'the file was not written')
  input('x')
  local function save_as(keys)
    open('File', 10)
    input('ss<CR>')
    input('<C-u>' .. keys)
  end
  save_as('taken.txt<CR>')
  input('<Esc>')
  save_as('missing/file.txt<CR>')
  save_as('<Esc>')
  check({ '%name $HOME.txt', true, 'n' },
    [[{ vim.fs.basename(vim.api.nvim_buf_get_name(0)), vim.bo.modified, vim.fn.mode() }]], 'a refused name')
  assert(vim.fn.readfile(scratch .. '/project/taken.txt')[1] == 'original', 'an existing file was overwritten')

  -- Closing never drops changes without an answer and keeps the window.
  open('File', 10)
  input('c<CR>')
  input('<Esc>')
  check({ '%name $HOME.txt', true }, [[{ vim.fs.basename(vim.api.nvim_buf_get_name(0)), vim.bo.modified }]],
    'a cancelled close')
  open('File', 10)
  input('c<CR>')
  input('d')
  check({ '', true, false }, [[{ vim.api.nvim_buf_get_name(0), vim.api.nvim_get_current_win() == editor,
    vim.bo.modified }]], 'a discarded file')
  assert(#vim.fn.readfile(scratch .. '/project/%name $HOME.txt')[1] == 7, 'discarding wrote the file')

  -- Go to Line and Find leave their input to the user.
  lua([[vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'one', 'two', 'three' })]])
  input('<F1>')
  input('go to line<CR>')
  input('3<CR>')
  check(3, [[vim.fn.line('.')]], 'Go to Line')
  input('<F1>')
  input('find in file<CR>')
  input('two<CR>')
  check(2, [[vim.fn.line('.')]], 'Find in File')

  -- Menus fit a small screen, where the wheel still reaches the last command.
  for _, size in ipairs({ { 80, 24 }, { 40, 12 }, { 20, 7 } }) do
    resize(size[1], size[2])
    for _, name in ipairs({ 'File', 'Edit', 'View', 'Go', 'Help' }) do
      open(name)
      check(true, [[(function()
        local config = vim.api.nvim_win_get_config(list())
        return config.col >= 0 and config.col + config.width + 2 <= vim.o.columns
          and config.row + config.height + 2 <= vim.o.lines - 1
      end)()]], ('%s at %dx%d'):format(name, size[1], size[2]))
      input('<Esc>')
    end
    open()
    check(2, 'floats()')
    input('<Esc>')
    check({ 0, true, 'n', false }, CLOSED)
  end
  resize(40, 12)
  open('File', 10)
  for _ = 1, 15 do
    mouse('wheel', 'down', { 4, 15 })
  end
  check('Quit', 'selected()', 'scrolling a short menu')
  input('<Esc>')
  check({ 0, true, 'n', false }, CLOSED)
end, debug.traceback)

vim.fn.jobstop(child)
vim.fn.delete(scratch, 'rf')
assert(ok, message)
