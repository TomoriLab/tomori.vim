-- Drives the bottom panel of a child editor with real keys and mouse events. The
-- shell is /bin/sh with the empty home directory of the test box.
assert(vim.uv.os_homedir() ~= vim.uv.os_get_passwd().homedir, 'refusing to run in the real home directory')

local scratch = assert(vim.uv.fs_realpath(vim.fn.fnamemodify(vim.fn.tempname(), ':h'))) .. '/panel'
local project, other = scratch .. '/first 100% project', scratch .. '/second'
vim.fn.mkdir(project .. '/.git', 'p')
vim.fn.mkdir(project .. '/src', 'p')
vim.fn.mkdir(other .. '/.git', 'p')
local numbered = {}
for index = 1, 60 do
  numbered[index] = 'line ' .. index
end
vim.fn.writefile(numbered, project .. '/src/main.txt')
vim.fn.writefile(numbered, project .. '/extra.txt')
vim.fn.writefile(numbered, other .. '/other.txt')
local module = assert(vim.api.nvim_get_runtime_file('lua/tomori/ui/init.lua', false)[1])
local source = vim.fn.fnamemodify(module, ':h:h:h:h')
local child = vim.fn.jobstart(
  { vim.v.progpath, '--embed', '--headless', '--clean', '-n', 'src/main.txt' },
  { rpc = true, cwd = project }
)
assert(child > 0, 'the child editor did not start')

local function lua(code, ...)
  return vim.rpcrequest(child, 'nvim_exec_lua', code, { ... })
end
local function check(expected, code, label)
  local actual
  local ok = vim.wait(3000, function()
    actual = lua('return ' .. code)
    return vim.deep_equal(actual, expected)
  end, 5)
  assert(ok, ('%s: expected %s, got %s'):format(label or code, vim.inspect(expected), vim.inspect(actual)))
end
local function settle()
  vim.wait(30, function()
    return false
  end, 5)
end
local function input(keys)
  vim.rpcrequest(child, 'nvim_input', keys)
  settle()
end
local function mouse(action, place, button)
  vim.rpcrequest(child, 'nvim_input_mouse', button or 'left', action, '', 0, place[1], place[2])
  settle()
end
local function click(place, repeated)
  if not repeated then
    lua('vim.o.mousetime = 0')
  end
  mouse('press', place)
  mouse('release', place)
  lua('vim.o.mousetime = 500')
end
---Return the screen cell of a text at or below the title row of the panel.
local function at(text)
  local place
  vim.wait(3000, function()
    place = lua([[vim.cmd.redraw()
      local win = panel_window()
      if not win then return false end
      local first = vim.fn.win_screenpos(win)[1]
      for row = first, vim.o.lines do
        local cells = {}
        for column = 1, vim.o.columns do cells[column] = vim.fn.screenstring(row, column) end
        local start = table.concat(cells):find(..., 1, true)
        local bytes = 1
        for column, cell in ipairs(cells) do
          if start and bytes >= start then return { row - 1, column - 1 } end
          bytes = bytes + #cell
        end
      end
      return false]], text)
    return place
  end, 5)
  assert(place, text .. ' is not visible in the panel')
  return place
end
local function resize(columns, lines)
  vim.rpcrequest(child, 'nvim_ui_try_resize', columns, lines)
  settle()
end

local ok, message = xpcall(function()
  vim.rpcrequest(child, 'nvim_ui_attach', 140, 42, { rgb = true })
  lua([[
    vim.o.runtimepath = vim.fn.escape(..., '\\,') .. ',' .. vim.o.runtimepath
    vim.o.shell = '/bin/sh'
    require('tomori.core').setup()
    require('tomori.ui').setup()
    notices, started = {}, 0
    vim.notify = function(text) table.insert(notices, text) end
    vim.api.nvim_create_autocmd('TermOpen', { callback = function() started = started + 1 end })
    editor = vim.api.nvim_get_current_win()
    file = vim.api.nvim_get_current_buf()
    function toggle(view) require('tomori.ui.panel').toggle(view) end
    function panel_window()
      for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
        local buf = vim.api.nvim_win_get_buf(win)
        if vim.b[buf].tomori_bottom_terminal or vim.bo[buf].filetype == 'tomori-problems' then return win end
      end
    end
    function kind()
      local win = panel_window()
      if not win then return 'hidden' end
      return vim.bo[vim.api.nvim_win_get_buf(win)].buftype == 'terminal' and 'terminal' or 'problems'
    end
    function focused() return panel_window() == vim.api.nvim_get_current_win() end
    function output()
      return table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(panel_window()), 0, -1, false), '\n')
    end
    function shows(text) return output():find(text, 1, true) ~= nil end
    function text() return vim.api.nvim_get_current_line() end
    function clean()
      local wo = vim.wo[vim.api.nvim_get_current_win()]
      return { wo.winfixbuf, wo.winfixheight, wo.winhighlight, wo.winbar:find('Bottom') == nil }
    end
    function report(buf, items)
      vim.diagnostic.set(vim.api.nvim_create_namespace('test'), buf, items)
    end
    vim.keymap.set('n', '<leader>tt', function() toggle('terminal') end)
  ]], source)
  check('src/main.txt', 'vim.fn.bufname()')
  local options = '{ vim.o.eadirection, vim.o.equalalways, vim.o.mouse, vim.o.splitbelow, vim.o.shell }'
  local initial = lua('return ' .. options)
  check({ 1, false }, [[{ #vim.api.nvim_list_wins(), package.loaded['tomori.ui.panel'] ~= nil }]], 'nothing at startup')

  -- The empty list starts no process.
  lua([[toggle('problems')]])
  check({ 'problems', true, 0 }, '{ kind(), focused(), started }')
  check(true, [[shows('No problems')]])
  input('<CR>')
  check({ true, 0 }, '{ focused(), #notices }', 'an empty list has nothing to open')
  input('q')
  check({ 'hidden', true, 'n' }, '{ kind(), vim.api.nvim_get_current_win() == editor, vim.fn.mode() }')

  -- The terminal starts in the project and survives hiding.
  input(' tt')
  check({ 'terminal', true, 't', 1 }, '{ kind(), focused(), vim.fn.mode(), started }')
  input('MARK=kept; pwd; echo "in-$((40 + 2))"<CR>')
  check(true, [[shows('in-42')]])
  check(true, ('output():gsub("\\n", ""):find(%q, 1, true) ~= nil'):format(project), 'the working directory')
  lua('job = vim.bo.channel')
  input([[<C-\><C-n>]])
  check('nt', 'vim.api.nvim_get_mode().mode')
  input(' tt')
  check({ 'hidden', 'n', 'line 1' }, '{ kind(), vim.fn.mode(), text() }')
  check(-1, 'vim.fn.jobwait({ job }, 0)[1]', 'hiding keeps the shell')
  input(' tt')
  input('echo "still-$MARK"<CR>')
  check(true, [[shows('still-kept')]])
  check(1, 'started')

  -- Title clicks work while the terminal takes input.
  click(at('Problems'))
  check({ 'problems', true, 'n' }, '{ kind(), focused(), vim.fn.mode() }', 'the problems tab')
  click(at('Terminal'))
  check({ 'terminal', true, 't', 1 }, '{ kind(), focused(), vim.fn.mode(), started }', 'the terminal tab')
  click(at('×'))
  check({ 'hidden', 'n', true }, '{ kind(), vim.fn.mode(), vim.api.nvim_get_current_win() == editor }', 'the close button')
  check(-1, 'vim.fn.jobwait({ job }, 0)[1]')

  -- A click on the screen types, and a toggle from the editor focuses first.
  input(' tt')
  lua('vim.cmd.stopinsert(); vim.api.nvim_set_current_win(editor)')
  check('n', 'vim.fn.mode()')
  local screen = at('still-kept')
  click(screen)
  check({ true, 't' }, '{ focused(), vim.fn.mode() }', 'a click on the terminal')
  lua('vim.cmd.stopinsert(); vim.api.nvim_set_current_win(editor)')
  input(' tt')
  check({ 'terminal', true, 't' }, '{ kind(), focused(), vim.fn.mode() }')
  lua([[toggle('terminal')]])
  check({ 'hidden', 'n' }, '{ kind(), vim.fn.mode() }')
  input('x')
  check('ine 1', 'text()', 'keys reach the editor as commands')
  input('u')

  -- Another project has its own shell.
  lua('vim.cmd.edit(...)', other .. '/other.txt')
  input(' tt')
  check({ 'terminal', 2 }, '{ kind(), started }')
  input('pwd; echo "mark-$MARK-"<CR>')
  check(true, [[shows('mark--')]])
  check(true, ('output():gsub("\\n", ""):find(%q, 1, true) ~= nil'):format(other), 'the second project')
  lua([[toggle('terminal'); vim.api.nvim_win_set_buf(0, file); toggle('terminal')]])
  check(true, [[shows('still-kept')]])
  check(2, 'started')

  -- A finished shell closes the panel, and the editor keeps its layout.
  lua([[toggle('terminal'); vim.cmd('split'); vim.cmd('resize 7')
    small = vim.api.nvim_get_current_win(); toggle('terminal')]])
  input('exit<CR>')
  check({ 'hidden', 'n', true }, '{ kind(), vim.fn.mode(), vim.api.nvim_get_current_win() == small }', 'a clean exit')
  lua([[vim.cmd('resize 7')]])
  for _ = 1, 2 do
    lua([[toggle('problems')]])
    check('problems', 'kind()')
    lua([[toggle('problems')]])
    check('hidden', 'kind()')
  end
  check(true, 'vim.api.nvim_win_get_height(small) < vim.api.nvim_win_get_height(editor) - 5', 'uneven splits')
  lua([[vim.api.nvim_win_close(small, true); vim.api.nvim_set_current_win(editor)]])

  -- A failed exit keeps the output until a restart.
  lua([[toggle('terminal')]])
  check({ 'terminal', 't', 3 }, '{ kind(), vim.fn.mode(), started }')
  input('echo last-words; exit 7<CR>')
  local restart = at(' Restart ')
  check({ 'terminal', true, 'n', true }, [[{ kind(), focused(), vim.fn.mode(), shows('last-words') }]])
  click(restart)
  check({ 'terminal', 't', 4 }, '{ kind(), vim.fn.mode(), started }', 'a restart')
  check(false, [[shows('last-words')]])
  input('exit<CR>')
  check('hidden', 'kind()')

  -- A shell with quoted arguments runs without another shell in between.
  lua([[vim.o.shell = '"/bin/sh" -c "echo \\"two  words\\"; exit 3"'; toggle('terminal')]])
  check(true, [[shows('two  words')]], 'quoted shell arguments')
  lua([[toggle('terminal'); vim.o.shell = '/missing/shell'; toggle('terminal')]])
  check({ 'hidden', 1, 'n', 'line 1' }, '{ kind(), #notices, vim.fn.mode(), text() }', 'a missing shell')
  lua([[vim.o.shell = '/bin/sh'; notices = {}]])

  -- Problems are live, sorted and shown with their position.
  lua([[toggle('problems'); vim.api.nvim_set_current_win(editor)
    extra = vim.fn.bufadd('extra.txt')
    vim.fn.bufload(extra)
    report(file, {
      { lnum = 29, col = 2, severity = 2, message = 'second\nrow', source = 'tool' },
      { lnum = 19, col = 3, severity = 1, message = 'broken' },
    })
    report(extra, { { lnum = 9, col = 0, severity = 1, message = 'elsewhere' } })]])
  check(true, [[output():find('Error%s+extra.txt:10:1%s+elsewhere\n%s*Error%s+src/main.txt:20:4%s+broken\n'
    .. '%s*Warning%s+src/main.txt:30:3%s+second row  tool$') ~= nil]], 'the list')
  at('Problems 3')

  -- The first click comes from the editor and must open the problem at once.
  local broken = at('broken')
  mouse('press', broken)
  check({ true, 2 }, [[{ focused(), vim.fn.line('.') }]], 'a press only selects')
  mouse('release', broken)
  check({ true, { 20, 3 } }, '{ vim.api.nvim_get_current_win() == editor, vim.api.nvim_win_get_cursor(0) }')
  -- The second half of a double click lands in the list again.
  click(broken)
  click(broken, true)
  check({ 'n', true, { 20, 3 } },
    '{ vim.fn.mode(), vim.api.nvim_get_current_win() == editor, vim.api.nvim_win_get_cursor(0) }', 'a double click')
  lua([[toggle('problems')]])
  click(at('elsewhere'))
  check({ 'extra.txt', { 10, 0 }, 1 },
    [[{ vim.fn.expand('%:t'), vim.api.nvim_win_get_cursor(0), #vim.fn.win_findbuf(extra) }]], 'a click with focus')
  mouse('press', at('broken'))
  mouse('drag', at('second'))
  mouse('release', at('second'))
  check({ true, 'v' }, '{ focused(), vim.fn.mode() }', 'a drag selects text')
  input('<Esc>')

  -- The selection follows its problem, and edits move the target.
  lua([[vim.api.nvim_win_set_cursor(panel_window(), { 3, 0 })
    report(extra, {})
    vim.api.nvim_buf_set_lines(file, 0, 0, false, { 'new', 'new' })]])
  check(2, [[vim.api.nvim_win_get_cursor(panel_window())[1] ]], 'the kept selection')
  input('<CR>')
  check({ 'src/main.txt', { 32, 2 }, 0 }, '{ vim.fn.bufname(), vim.api.nvim_win_get_cursor(0), #notices }')
  lua([[vim.api.nvim_buf_set_lines(file, 5, -1, false, {}); toggle('problems')]])
  input('<CR>')
  check({ true, 0 }, '{ vim.api.nvim_get_current_win() == editor, #notices }', 'a line that is gone')
  check(true, 'vim.bo[file].modified', 'unsaved work')

  -- Sizes: the list and the controls stay usable, and the panel height recovers.
  local height = lua('return vim.api.nvim_win_get_height(panel_window())')
  for _, size in ipairs({ { 80, 24 }, { 40, 12 } }) do
    resize(size[1], size[2])
    check(true, 'vim.api.nvim_win_get_height(editor) >= 3 and vim.api.nvim_win_get_height(panel_window()) >= 3')
    at('Terminal')
    at('×')
    at('broken')
  end
  check(true, [[output():find('^ E main.txt:20:4%s+broken\n W ') ~= nil]], 'the narrow list')
  resize(140, 42)
  check(height, 'vim.api.nvim_win_get_height(panel_window())', 'the restored height')
  local border = lua('return vim.fn.win_screenpos(panel_window())[1] - 2')
  mouse('press', { border, 5 })
  mouse('drag', { border - 4, 5 })
  mouse('release', { border - 4, 5 })
  check(height + 4, 'vim.api.nvim_win_get_height(panel_window())', 'a dragged border')
  lua([[toggle('problems'); if kind() ~= 'hidden' then toggle('problems') end; toggle('problems')]])
  check(height + 4, 'vim.api.nvim_win_get_height(panel_window())', 'the remembered height')

  -- Without another window, the panel leaves an ordinary one behind.
  lua([[vim.api.nvim_win_close(editor, true); toggle('problems')]])
  check({ 'hidden', 1, { false, false, '', true }, '' },
    '{ kind(), #vim.api.nvim_list_wins(), clean(), vim.bo.buftype }', 'hiding the last window')
  lua([[toggle('terminal'); vim.cmd.only()]])
  check({ 'terminal', 't' }, '{ kind(), vim.fn.mode() }')
  input('exit<CR>')
  check({ 'hidden', 1, { false, false, '', true }, '', 'n' },
    '{ kind(), #vim.api.nvim_list_wins(), clean(), vim.bo.buftype, vim.fn.mode() }', 'an exit in the last window')

  -- Deleting the buffer or leaving a tab page does not leave stale state.
  lua([[toggle('terminal'); vim.cmd('stopinsert | bwipeout!')]])
  check({ 'hidden', false }, [[{ kind(), vim.wo.winfixbuf }]])
  lua([[toggle('terminal'); vim.cmd.tabnew(); toggle('terminal')]])
  check({ 'terminal', true }, '{ kind(), focused() }', 'a second tab page')
  lua([[vim.cmd('stopinsert | tabclose')]])
  check('terminal', 'kind()')
  lua([[vim.cmd.colorscheme('default')]])
  check(true, [[next(vim.api.nvim_get_hl(0, { name = 'TomoriBottomActive' })) ~= nil]], 'colors after a colorscheme')
  check(initial, options, 'global options')
  check({ '', 0 }, '{ vim.v.errmsg, #notices }')
end, debug.traceback)

pcall(vim.rpcrequest, child, 'nvim_command', 'qa!')
vim.fn.jobstop(child)
assert(ok, message)
