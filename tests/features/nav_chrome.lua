-- Drives the explorer title bar and the look of both file lists in a child editor
-- with an attached screen. Projects are temporary directories.
assert(vim.uv.os_homedir() ~= vim.uv.os_get_passwd().homedir, 'refusing to run in the real home directory')

local scratch = assert(vim.uv.fs_realpath(vim.fn.fnamemodify(vim.fn.tempname(), ':h'))) .. '/nav chrome'
local project = scratch .. '/project'
for _, path in ipairs({ '/project/.git', '/project/src', '/empty/.git' }) do
  vim.fn.mkdir(scratch .. path, 'p')
end
local function write(name)
  vim.fn.writefile({ 'text' }, project .. '/' .. name)
end
for _, name in ipairs({ 'main.lua', '한글 문서.md', '.hidden', 'unknown', 'src/lib.rs' }) do
  write(name)
end
local module = assert(vim.api.nvim_get_runtime_file('lua/tomori/explorer/view.lua', false)[1])
local source = vim.fn.fnamemodify(module, ':h:h:h:h')
local child = vim.fn.jobstart(
  { vim.v.progpath, '--embed', '--headless', '--clean', '-n' },
  { rpc = true, cwd = project }
)
assert(child > 0, 'the child editor did not start')

local function call(name, ...)
  return vim.rpcrequest(child, 'nvim_' .. name, ...)
end
local function lua(code, ...)
  return call('exec_lua', code, { ... })
end
local function check(expected, code, label)
  local actual
  local ok = vim.wait(2000, function()
    actual = lua('return ' .. code)
    return vim.deep_equal(actual, expected)
  end, 5)
  assert(ok, ('%s: expected %s, got %s'):format(label or code, vim.inspect(expected), vim.inspect(actual)))
end
local function settle()
  vim.wait(30, function() return false end, 5)
end
local function input(keys)
  call('input', keys)
  settle()
end
local function mouse(action, place, button)
  call('input_mouse', button or 'left', action, '', 0, place[1], place[2])
  settle()
end
---Return the cell of a glyph in the explorer title bar, which is the first or second row.
local function button(glyph)
  settle()
  local place = lua([[
    vim.cmd.redraw()
    local position = vim.fn.win_screenpos(Panel)
    for column = position[2], position[2] + vim.api.nvim_win_get_width(Panel) - 1 do
      if vim.fn.screenstring(position[1], column) == ... then return { position[1] - 1, column - 1 } end
    end]], glyph)
  assert(type(place) == 'table', 'no button ' .. glyph)
  return place
end
local function click(place)
  mouse('press', place)
  mouse('release', place)
end

local ok, message = xpcall(function()
  call('ui_attach', 120, 34, { rgb = true })
  lua([[
    vim.o.runtimepath = vim.fn.escape(..., '\\,') .. ',' .. vim.o.runtimepath
    vim.o.mouse, vim.o.hidden, vim.o.mousetime = 'a', true, 0
    vim.o.swapfile = false
    require('tomori.core').setup()
    require('tomori.navigation').setup()
    vim.cmd.edit('main.lua')
    Editor = vim.api.nvim_get_current_win()
    view = require('tomori.explorer.view')
    function open()
      view.toggle()
      Panel, PanelBuffer = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
    end
    function text(name)
      for line, content in ipairs(vim.api.nvim_buf_get_lines(PanelBuffer, 0, -1, false)) do
        if content:find(name, 1, true) then return content, line end
      end
    end
    function cell(name, offset)
      local position = vim.fn.screenpos(Panel, select(2, text(name)), 1)
      return vim.fn.screenstring(position.row, position.col + offset)
    end
    open()
  ]], source)

  -- Icons are drawn over blank cells, so the text of the rows stays as it was.
  check({ '   main.lua', '◆', '¶', '•' },
    [[{ text('main.lua'), cell('main.lua', 1), cell('한글', 1), cell('unknown', 1) }]], 'file icons')

  -- A press only highlights a button. The release runs it, unless the pointer left.
  lua('vim.api.nvim_set_current_win(Editor)')
  write('later.txt')
  local refresh = button('↻')
  mouse('press', refresh)
  check({ true, true }, [[{ vim.api.nvim_get_current_win() == Panel,
    vim.api.nvim_eval_statusline(vim.wo[Panel].winbar, { winid = Panel, use_winbar = true }).str:find('EXPLORER', 1, true) ~= nil }]])
  mouse('drag', { refresh[1] + 5, refresh[2] })
  mouse('release', { refresh[1] + 5, refresh[2] })
  check({ 'n', 1 }, [[{ vim.fn.mode(), vim.api.nvim_win_get_cursor(Panel)[1] > 0 and 1 }]])
  lua([[real_refresh = require('tomori.explorer.tree').refresh
    refreshes = 0
    require('tomori.explorer.tree').refresh = function(...) refreshes = refreshes + 1 return real_refresh(...) end]])
  mouse('press', refresh)
  check(0, 'refreshes', 'a press must not run the button')
  mouse('release', { refresh[1], refresh[2] + 4 })
  check(0, 'refreshes', 'a release on another button')
  mouse('release', refresh)
  check(0, 'refreshes', 'a release without a press')
  mouse('press', refresh, 'right')
  mouse('release', refresh, 'right')
  check(0, 'refreshes', 'the right button')
  input('<Esc>')
  click(refresh)
  check(1, 'refreshes', 'refresh')
  -- Quick repeated clicks arrive as multi-clicks and count as well.
  lua('vim.o.mousetime = 500')
  click(refresh)
  click(refresh)
  click(refresh)
  lua('vim.o.mousetime = 0')
  check(4, 'refreshes', 'repeated clicks')

  -- The other buttons use the actions of the keys, also from Insert mode elsewhere.
  lua([[vim.api.nvim_set_current_win(Editor) vim.cmd.startinsert()]])
  settle()
  click(button('⊞'))
  input('made<CR>')
  check({ 1, 'n' }, [[{ vim.fn.isdirectory('made'), vim.fn.mode() }]], 'new folder')
  click(button('+'))
  input('inside.py<CR>')
  check('inside.py', [[vim.fs.basename(vim.api.nvim_buf_get_name(0))]], 'new file opens')
  check(true, [[text('inside.py') ~= nil]])
  click(button('⊟'))
  check(false, [[text('inside.py') ~= nil]], 'collapse all')
  click(button('?'))
  check('editor', 'vim.api.nvim_win_get_config(0).relative', 'the key list')
  input('q')
  click(button('×'))
  check(false, 'vim.api.nvim_win_is_valid(Panel)', 'close')

  -- Every width keeps the button that creates files and stays inside the sidebar.
  lua('open()')
  for _, width in ipairs({ 1, 3, 6, 12, 20, 24, 30, 45, 60 }) do
    lua('vim.api.nvim_win_set_width(Panel, ...)', width)
    local bar = lua([[return vim.api.nvim_eval_statusline(vim.wo[Panel].winbar,
      { winid = Panel, use_winbar = true, maxwidth = 200 }).str]])
    local full = lua([[vim.g.statusline_winid = Panel return view.winbar()]])
    local plain = full:gsub('%%#.-#', ''):gsub('%%@.-@', ''):gsub('%%[X=]', '')
    assert(vim.api.nvim_strwidth(plain) <= width, ('%d columns: %q'):format(width, plain))
    assert(width < 3 or plain:find('+', 1, true), bar)
    assert(width < 45 or plain:find('+ File', 1, true), bar)
  end
  lua('vim.api.nvim_win_set_width(Panel, 30)')

  -- Only rows near the visible ones are decorated, and scrolling adds the rest.
  vim.fn.mkdir(project .. '/large')
  for index = 1, 1500 do
    write(('large/f%04d.lua'):format(index))
  end
  -- The sidebar refuses other buffers, so the file opens from the editing window.
  lua([[vim.api.nvim_set_current_win(Editor) vim.cmd.edit('large/f0001.lua')]])
  check(true, [[text('f0001.lua') ~= nil]])
  local marks = [[#vim.api.nvim_buf_get_extmarks(PanelBuffer,
    vim.api.nvim_create_namespace('tomori.explorer.paint'), 0, -1, {})]]
  local count = lua('return ' .. marks)
  assert(count > 20 and count < 250, 'decorated rows: ' .. count)
  lua([[vim.api.nvim_set_current_win(Panel) vim.cmd('normal! G')]])
  settle()
  lua([[vim.cmd('normal! 200k')]])
  check('◆', [[(function()
    vim.cmd.redraw()
    local position = vim.fn.screenpos(0, vim.fn.line('.'), 1)
    return vim.fn.screenstring(position.row, position.col + 3)
  end)()]], 'icons after scrolling')
  lua([[vim.cmd('normal! gg')]])
  assert(lua('return ' .. marks) < 500, 'too many decorated rows')
  local duplicated = lua([=[local seen = {}
    for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(PanelBuffer,
      vim.api.nvim_create_namespace('tomori.explorer.paint'), 0, -1, { details = true })) do
      if mark[4].virt_text then
        if seen[mark[2]] then return true end
        seen[mark[2]] = true
      end
    end
    return false]=])
  assert(not duplicated, 'a row was decorated twice')
  lua('view.close()')

  -- Quick open: rows keep their text, and the selected row has one moving mark.
  lua([[
    vim.cmd('TomoriFiles')
    function popup()
      local result = {}
      for _, win in ipairs(vim.api.nvim_list_wins()) do
        local config = vim.api.nvim_win_get_config(win)
        if config.relative ~= '' then
          result[vim.bo[vim.api.nvim_win_get_buf(win)].filetype == 'tomori-prompt' and 'prompt' or 'list'] = win
          result.footer = config.footer or result.footer
        end
      end
      return result
    end
    function footer()
      local parts = {}
      for _, chunk in ipairs(popup().footer) do parts[#parts + 1] = chunk[1] end
      return table.concat(parts)
    end
    function edge(row)
      local position = vim.fn.screenpos(popup().list, row, 1)
      -- The reported window position is the corner of the border.
      return vim.fn.screenstring(position.row, vim.fn.win_screenpos(popup().list)[2] + 1)
    end
  ]])
  input('f000')
  -- The letters also match in order with others between them, as in f0100.
  check(28, [[vim.api.nvim_buf_line_count(vim.api.nvim_win_get_buf(popup().list))]])
  check(' f0001.lua  large', [[vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(popup().list), 0, 1, false)[1] ]])
  check({ '▌', ' ' }, '{ edge(1), edge(2) }')
  input('<Down>')
  check({ ' ', '▌' }, '{ edge(1), edge(2) }')
  check(true, [[footer():find('Enter open', 1, true) ~= nil and footer():find('28 of ', 1, true) ~= nil]])
  -- Footer and list keep their width in every size, and the query survives.
  for _, size in ipairs({ { 40, 12 }, { 80, 24 }, { 24, 10 }, { 120, 34 } }) do
    call('ui_try_resize', size[1], size[2])
    settle()
    check('f000', 'vim.api.nvim_get_current_line()')
    check(true, 'vim.api.nvim_strwidth(footer()) <= vim.api.nvim_win_get_width(popup().list)', 'footer width')
  end
  input('zzz')
  check({ 1, '' }, [[(function()
    local lines = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(popup().list), 0, -1, false)
    return { #lines, lines[1] }
  end)()]], 'the empty list')
  input('<Esc>')

  -- An empty project offers what works there, and clicks on the hint do nothing.
  lua([[vim.cmd.enew() vim.cmd.cd(...) open()]], scratch .. '/empty')
  check(1, 'vim.api.nvim_buf_line_count(PanelBuffer)')
  check(true, [[(function()
    vim.cmd.redraw()
    local position, line = vim.fn.win_screenpos(Panel), {}
    for column = position[2], position[2] + 25 do
      line[#line + 1] = vim.fn.screenstring(position[1] + 3, column)
    end
    return table.concat(line):find('No files to show', 1, true) ~= nil
  end)()]], 'the empty view')
  local top = button('+')
  click({ top[1] + 5, top[2] })
  check({ 1, 'n' }, '{ vim.api.nvim_buf_line_count(PanelBuffer), vim.fn.mode() }')
  check('', 'vim.v.errmsg')
end, debug.traceback)
vim.fn.jobstop(child)
vim.fn.delete(scratch, 'rf')
assert(ok, message)
