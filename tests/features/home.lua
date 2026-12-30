-- The home page needs an attached interface, so each case drives a second editor that
-- runs in a real terminal and is inspected over RPC.
local api = vim.api
local root = vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(api.nvim_get_runtime_file('lua/tomori/init.lua', false)[1])))
local project = vim.uv.cwd()
local count = 0

-- A socket address holds about 100 bytes, which an absolute path can exceed. Both editors
-- run in the project, so a relative path stays short wherever the test directory is.
local SOCKETS = '../tmp'
assert(vim.uv.fs_realpath(SOCKETS) == vim.uv.fs_realpath(vim.env.TMPDIR), 'unexpected test directories')
local START_LIMIT = 10000
local CASE_LIMIT = 30000

vim.fn.writefile({ 'alpha text' }, project .. '/alpha.txt')
vim.fn.writefile({ 'beta text' }, project .. '/beta.txt')
vim.o.columns, vim.o.lines = 150, 60

---@param arguments? string[]
---@param shell? string Shell prefix, for example to feed standard input.
local function start(arguments, shell)
  count = count + 1
  local socket = ('%s/home-%d.sock'):format(SOCKETS, count)
  local command = { vim.v.progpath, '-n', '-i', 'NONE', '-u', root .. '/init.lua', '--listen', socket }
  vim.list_extend(command, arguments or {})
  if shell then
    command = { 'sh', '-c', shell .. ' "$@"', 'sh', unpack(command) }
  end
  vim.cmd.enew()
  local job = vim.fn.jobstart(command, { term = true, width = 120, height = 36, env = { COLORTERM = 'truecolor' } })
  assert(job > 0, 'the editor did not start')

  -- Failed connections inside vim.wait() keep it from ever reaching its limit, so the
  -- retries run in a loop of their own and begin only when the socket exists.
  local channel
  local deadline = vim.uv.now() + START_LIMIT
  while not channel do
    local status = vim.fn.jobwait({ job }, 20)[1]
    if status ~= -1 or vim.uv.now() > deadline then
      vim.fn.jobstop(job)
      error(status == -1 and 'the editor does not answer' or 'the editor exited early with code ' .. status)
    end
    if vim.uv.fs_stat(socket) then
      local ok, id = pcall(vim.fn.sockconnect, 'pipe', socket, { rpc = true })
      channel = ok and id > 0 and id or nil
    end
    vim.uv.update_time()
  end

  -- A request to a stuck editor would block forever. Killing it turns that into an error.
  local process = vim.fn.jobpid(job)
  local server
  local watchdog = assert(vim.uv.new_timer())
  watchdog:start(CASE_LIMIT, 0, function()
    io.stderr:write(('the editor was killed after %d ms\n'):format(CASE_LIMIT))
    for _, pid in ipairs({ server or process, process }) do
      vim.uv.kill(pid, 'sigkill')
    end
  end)

  local editor = {}
  function editor.lua(code, ...)
    return vim.rpcrequest(channel, 'nvim_exec_lua', code, { ... })
  end
  function editor.expect(code, wanted, label)
    local actual
    local ok = vim.wait(4000, function()
      actual = editor.lua('return ' .. code)
      return vim.deep_equal(actual, wanted)
    end, 20)
    assert(ok, ('%s: expected %s, got %s'):format(label, vim.inspect(wanted), vim.inspect(actual)))
  end
  function editor.keys(keys)
    vim.rpcrequest(channel, 'nvim_input', keys)
  end
  function editor.mouse(action, row, column, button)
    vim.rpcrequest(channel, 'nvim_input_mouse', button or 'left', action, '', 0, row, column)
  end
  ---Return the zero-based screen position of a label inside the page.
  function editor.find(label)
    local position = editor.lua(
      [[
      for line, text in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
        local from = text:find(..., 1, true)
        if from then
          local place = vim.fn.screenpos(0, line, from)
          return { place.row - 1, place.col - 1 }
        end
      end]],
      label
    )
    assert(position ~= vim.NIL and position, 'not on the page: ' .. label)
    return position[1], position[2]
  end
  function editor.click(label)
    local row, column = editor.find(label)
    editor.mouse('press', row, column)
    editor.mouse('release', row, column)
  end
  function editor.settle()
    -- Scheduled work and pending input are finished after two round trips.
    editor.lua('vim.wait(80)')
    editor.lua('vim.cmd.redraw()')
  end
  function editor.stop()
    pcall(vim.rpcnotify, channel, 'nvim_command', 'qall!')
    if vim.fn.jobwait({ job }, 3000)[1] == -1 then
      vim.fn.jobstop(job)
    end
    watchdog:stop()
    watchdog:close()
    pcall(vim.fn.chanclose, channel)
    if server and vim.uv.kill(server, 0) == 0 then
      vim.uv.kill(server, 'sigkill')
    end
  end
  function editor.ready()
    server = editor.lua('return vim.fn.getpid()')
    editor.expect('vim.v.vim_did_enter', 1, 'startup')
    editor.settle()
  end
  return editor
end

local function case(label, callback, arguments, shell)
  local editor = start(arguments, shell)
  local ok, message = xpcall(function()
    editor.ready()
    callback(editor)
  end, debug.traceback)
  editor.stop()
  assert(ok, label .. ': ' .. tostring(message))
end

local FILETYPE = 'vim.bo.filetype'
local WINDOWS = '#vim.api.nvim_list_wins()'
local LISTED = 'vim.tbl_map(function(b) return vim.fs.basename(b.name) end, vim.fn.getbufinfo({ buflisted = 1 }))'
local PLAIN = '{ vim.bo.buftype, vim.wo.signcolumn, vim.wo.number, vim.wo.foldenable }'

local function has_page(editor, label)
  editor.expect(FILETYPE, 'tomori-home', label)
end

-- Startup --------------------------------------------------------------------------

case('plain start', function(editor)
  has_page(editor, 'start')
  editor.expect(LISTED, {}, 'no empty file stays behind the page')
  local page = table.concat(editor.lua('return vim.api.nvim_buf_get_lines(0, 0, -1, false)'), '\n')
  local version = vim.fn.readfile(root .. '/lua/tomori/VERSION')[1]
  assert(page:find('Version ' .. version, 1, true), 'the real version is missing')
  assert(page:find(vim.fs.basename(project), 1, true), 'the project is missing')
  assert(not page:find('Recent', 1, true), 'an empty history must not be advertised')
  assert(page:find('▀', 1, true), 'the picture is missing')
  editor.keys('<Esc>')
  editor.settle()
  has_page(editor, 'Esc by habit')
end)

for _, refused in ipairs({
  { 'a file argument', { 'alpha.txt' } },
  { 'a command', { '-c', 'let g:requested = 1' } },
  { 'a plus command', { '+let g:requested = 1' } },
  { 'read-only mode', { '-R' } },
  { 'text on standard input', {}, 'printf text |' },
}) do
  case(refused[1], function(editor)
    editor.settle()
    assert(editor.lua('return vim.bo.filetype') ~= 'tomori-home', 'the page must not appear')
    assert(editor.lua('return vim.bo.buftype') == '', 'an ordinary buffer was expected')
  end, refused[2], refused[3])
end

-- The test editor itself is headless.
require('tomori.ui.home').startup()
assert(vim.bo.filetype ~= 'tomori-home', 'a headless editor must not show the page')

-- Leaving --------------------------------------------------------------------------

for _, way in ipairs({
  { 'n', { '' }, 'n' },
  { ':enew<CR>', { '' }, 'n' },
  { 'q', { '' }, 'n' },
  { 'ityped', { '' }, 'i', 'typed' },
  { ':edit alpha.txt<CR>', { 'alpha.txt' }, 'n', 'alpha text' },
  { 'oalpha.txt<CR>', { 'alpha.txt' }, 'n', 'alpha text' },
  -- A split for a file replaces the page instead of standing beside it.
  { ':vsplit alpha.txt<CR>', { 'alpha.txt' }, 'n', 'alpha text' },
}) do
  case('leaving with ' .. way[1], function(editor)
    editor.keys(way[1])
    editor.expect(LISTED, way[2], 'files')
    editor.expect(WINDOWS, 1, 'windows')
    editor.expect('vim.api.nvim_get_mode().mode', way[3], 'mode')
    editor.expect('vim.fn.getline(1)', way[4] or '', 'text')
    editor.expect(PLAIN, { '', 'yes', true, true }, 'page options must not leak')
    editor.expect('vim.v.errmsg', '', 'errors')
  end)
end

case('file tools', function(editor)
  editor.keys('<C-p>')
  editor.expect(FILETYPE, 'tomori-prompt', 'quick open')
  editor.keys('alpha')
  editor.settle()
  editor.keys('<CR>')
  editor.expect(LISTED, { 'alpha.txt' }, 'opened file')
  editor.expect(WINDOWS, 1, 'no extra split')
end)

case('explorer', function(editor)
  editor.keys(' e')
  editor.expect(FILETYPE, 'tomori-explorer', 'explorer')
  editor.expect(WINDOWS, 2, 'sidebar and editor')
end)

case('typed explorer command', function(editor)
  editor.keys(':TomoriExplorer<CR>')
  editor.expect(FILETYPE, 'tomori-explorer', 'explorer')
  -- Without a file window, tools split. The page gives its place to that window.
  editor.lua([[require('tomori.core.window').focus_editor() vim.cmd.edit('alpha.txt')]])
  editor.expect(WINDOWS, 2, 'the file takes the place of the page')
  editor.expect('vim.fn.winnr()', 2, 'the sidebar stays on the left')
  editor.expect('vim.fn.getline(1)', 'alpha text', 'opened file')
end)

-- Existing work --------------------------------------------------------------------

case('modified file', function(editor)
  editor.keys(':edit alpha.txt<CR>')
  editor.expect(LISTED, { 'alpha.txt' }, 'file')
  editor.keys('ccunsaved<Esc>')
  editor.expect('vim.bo.modified', true, 'modified')
  editor.lua([[require('tomori.ui.home').open()]])
  has_page(editor, 'opened again')
  editor.find('Recent')
  editor.find('alpha.txt')
  editor.keys('<Esc>')
  editor.expect('{ vim.fn.getline(1), vim.bo.modified }', { 'unsaved', true }, 'work is kept')
  editor.expect(PLAIN, { '', 'yes', true, true }, 'options of the file')
  assert(vim.fn.readfile(project .. '/alpha.txt')[1] == 'alpha text', 'nothing may be written')

  editor.lua([[vim.o.hidden = false require('tomori.ui.home').open()]])
  editor.expect('{ vim.fn.getline(1), vim.bo.modified }', { 'unsaved', true }, 'refused without hidden')
end)

case('other windows', function(editor)
  editor.keys(':edit alpha.txt<CR>:vsplit beta.txt<CR>')
  editor.expect(WINDOWS, 2, 'split')
  editor.lua([[require('tomori.ui.home').open()]])
  editor.lua([[vim.cmd.wincmd('w') vim.cmd.split()]])
  editor.settle()
  editor.expect(WINDOWS, 3, 'splits of other files stay')
  editor.lua([[require('tomori.ui.home').open()]])
  has_page(editor, 'an open page is focused')
  editor.expect(WINDOWS, 3, 'no second page')
end)

case('recent files', function(editor)
  editor.lua(
    [[
    vim.v.oldfiles = { ... , vim.uv.cwd() .. '/beta.txt' }
    vim.cmd.enew()
    require('tomori.ui.home').open()]],
    project .. '/deleted.txt'
  )
  has_page(editor, 'page')
  local page = table.concat(editor.lua('return vim.api.nvim_buf_get_lines(0, 0, -1, false)'), '\n')
  assert(not page:find('deleted.txt', 1, true), 'missing files must not be offered')
  editor.click('beta.txt')
  editor.expect('vim.fn.getline(1)', 'beta text', 'recent file')
  editor.expect(LISTED, { 'beta.txt' }, 'files')
end)

-- Input and layout -----------------------------------------------------------------

do
  local landscape = require('tomori.ui.landscape')
  -- Both sizes of the MyGO!!!!! logo have five separate cyan marks above the train.
  for width = 34, 88 do
    for rows = 5, 18 do
      local pixels = landscape.pixels(width, rows)
      assert(#pixels == rows * 2, 'landscape height')
      local marks, windows = 0, 0
      for y = 1, rows * 2 do
        local runs = 0
        for x = 1, width do
          local color = pixels[y][x]
          if color == 0x83f5ff and pixels[y][x - 1] ~= color then
            runs = runs + 1
          elseif color == 0xffda92 then
            windows = windows + 1
          end
          if y > 2 and y <= rows * 2 - 2 then
            assert(color and color >= 0 and color <= 0xffffff, ('hole at %d, %d in %dx%d'):format(x, y, width, rows))
          end
        end
        marks = math.max(marks, runs)
        assert(not pixels[y][0] and not pixels[y][width + 1], 'pixels outside the frame')
      end
      assert(marks == 5, 'missing exclamation marks')
      assert(windows > 0, 'missing train windows')
    end
  end
end

case('few colors', function(editor)
  editor.settle()
  has_page(editor, 'page')
  editor.find('New file')
  local groups = [[#vim.fn.getcompletion('TomoriHome', 'highlight')]]
  assert(editor.lua('return ' .. groups) > 0, 'the picture is missing with full color')
  editor.lua([[
    vim.o.termguicolors = false
    local uis = vim.api.nvim_list_uis
    vim.api.nvim_list_uis = function()
      return vim.tbl_map(function(ui)
        ui.rgb, ui.term_colors = false, 16
        return ui
      end, uis())
    end
    vim.o.columns = 118]])
  editor.settle()
  editor.find('New file')
  local blocks = ('▀'):rep(30)
  local page = table.concat(editor.lua('return vim.api.nvim_buf_get_lines(0, 0, -1, false)'), '\n')
  assert(not page:find(blocks, 1, true), 'a picture without its colors must not be drawn')
  editor.lua('vim.o.termguicolors = true vim.o.columns = 120')
  editor.settle()
  page = table.concat(editor.lua('return vim.api.nvim_buf_get_lines(0, 0, -1, false)'), '\n')
  assert(page:find(blocks, 1, true), 'the picture returns with its colors')
end)

case('mouse', function(editor)
  local row, column = editor.find('New file')
  editor.mouse('press', row, column)
  editor.settle()
  has_page(editor, 'a press only selects')
  editor.mouse('drag', 0, column)
  -- Neovim may ignore queued intermediate positions, so the first drag must arrive before the next.
  editor.expect('vim.fn.getmousepos().screenrow', 1, 'received drag outside the entry')
  editor.mouse('drag', row, column)
  editor.mouse('release', row, column)
  editor.settle()
  has_page(editor, 'leaving the entry cancels the click')

  -- The tab line belongs to Neovim, although it reports the window below it.
  editor.lua([[
    _G.HomeTestClick = function() vim.g.tab_clicks = (vim.g.tab_clicks or 0) + 1 end
    vim.o.tabline = '%1@v:lua.HomeTestClick@ click here %X'
    vim.cmd.redrawtabline()]])
  editor.settle()
  editor.mouse('press', 0, 3)
  editor.mouse('release', 0, 3)
  editor.expect('vim.g.tab_clicks', 1, 'tab line click')
  has_page(editor, 'after the tab line click')

  editor.click('New file')
  editor.expect(LISTED, { '' }, 'clicked entry')
end)

case('keyboard and sizes', function(editor)
  local selected = [[vim.api.nvim_get_current_line():sub(vim.fn.col('.'), vim.fn.col('.'))]]
  editor.expect(selected, 'n', 'first entry')
  editor.keys('j')
  editor.expect(selected, 'f', 'down')
  editor.keys('kk')
  editor.expect(selected, 's', 'up wraps around')
  editor.keys('gg')
  editor.settle()
  assert(editor.lua('return ' .. selected):match('^%l$'), 'native motions end on an entry')

  for _, size in ipairs({ { 140, 42 }, { 80, 24 }, { 40, 12 }, { 20, 6 }, { 12, 5 }, { 120, 36 } }) do
    editor.lua('vim.o.columns, vim.o.lines = ...', size[1], size[2])
    editor.settle()
    local widest = editor.lua([[
      local widest = 0
      for _, line in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
        widest = math.max(widest, vim.fn.strdisplaywidth(line))
      end
      return widest]])
    assert(widest <= size[1], ('%d columns drawn in %d'):format(widest, size[1]))
    assert(editor.lua('return ' .. selected):match('^%l$'), 'selection at ' .. size[1])
    if size[2] >= 12 then
      editor.expect('vim.fn.line("$") <= vim.api.nvim_win_get_height(0)', true, 'fits at ' .. size[1])
      editor.find('New file')
      editor.find('Settings')
    end
  end
  editor.lua([[vim.cmd.colorscheme('habamax')]])
  editor.settle()
  editor.expect(
    [[vim.iter(vim.fn.getcompletion('TomoriHome', 'highlight')):any(function(name)
      return name:match('^TomoriHome%x+$') and next(vim.api.nvim_get_hl(0, { name = name })) ~= nil
    end)]],
    true,
    'the picture survives another color scheme'
  )
  editor.expect('vim.v.errmsg', '', 'errors')
end)
