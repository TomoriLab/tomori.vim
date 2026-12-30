-- Drives the quick-open popup of a second editor with real mouse input. The
-- child is a separate process because its main loop must consume the events.
local api = vim.api
local PROJECT = vim.uv.cwd()

local function write(path, lines)
  assert(vim.fn.writefile(lines, PROJECT .. '/' .. path) == 0)
end

local text = {}
for line = 1, 300 do
  text[line] = 'line ' .. line
end
write('origin.txt', text)
write('other.txt', text)
for index = 1, 40 do
  write(('entry %02d #%%한글.txt'):format(index), { 'entry ' .. index })
end

local launcher = vim.env.HOME .. '/.local/bin/tomorivictl'
local child = vim.fn.jobstart({ launcher, '--headless', '--embed', 'origin.txt' }, { rpc = true })
assert(child > 0, 'the child editor did not start')

local function call(method, ...)
  return vim.rpcrequest(child, method, ...)
end

local function lua(code, ...)
  return call('nvim_exec_lua', code, { ... })
end

local function wait(code, message)
  -- The child must return to its main loop between checks. Blocking it here would
  -- also block a pending change to Insert mode.
  local expression = 'return (' .. code .. ') and true or false'
  local function ready()
    return lua(expression)
  end
  if not vim.wait(5000, ready, 5) then
    error(message .. ': ' .. vim.inspect(lua([[
      return { mode = vim.fn.mode(), name = vim.api.nvim_buf_get_name(0), errmsg = vim.v.errmsg }
    ]])), 2)
  end
end

local function settle()
  lua('vim.wait(40); vim.cmd.redraw()')
end

local function send(button, action, position, modifier)
  call('nvim_input_mouse', button, action, modifier or '', 0, position[1], position[2])
end

local function event(...)
  send(...)
  -- A second request returns only after the queued input was handled.
  settle()
end

local function click(position)
  event('left', 'press', position)
  event('left', 'release', position)
end

lua([[
  vim.o.columns, vim.o.lines = 100, 30
  vim.cmd('normal! 100Gzz')
  _G.origin = vim.api.nvim_get_current_win()
  function _G.popup()
    local found = {}
    for _, win in ipairs(vim.api.nvim_list_wins()) do
      if vim.api.nvim_win_get_config(win).zindex == 60 then
        local prompt = vim.bo[vim.api.nvim_win_get_buf(win)].filetype == 'tomori-prompt'
        found[prompt and 'prompt' or 'list'] = win
      end
    end
    return found.list and found.prompt and found
  end
  function _G.rows()
    return vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(popup().list), 0, -1, false)
  end
]])

local function open(query, count)
  lua([[vim.cmd('stopinsert'); vim.cmd('TomoriFiles')]])
  wait("popup() and vim.fn.mode() == 'i'", 'the popup did not open')
  if query ~= '' then
    call('nvim_input', query)
  end
  wait('#rows() == ' .. count, 'unexpected result count')
  settle()
end

-- Zero-based position of a cell, where row and column 1 are the first text cell.
local function cell(kind, row, column)
  return lua([[
    local position = vim.api.nvim_win_get_position(popup()[...])
    return { position[1] + select(2, ...), position[2] + select(3, ...) }
  ]], kind, row, column or 5)
end

local function name()
  return vim.fs.basename(call('nvim_buf_get_name', 0))
end

local function selected()
  return lua('return vim.api.nvim_win_get_cursor(popup().list)[1]')
end

local function filename(row)
  return vim.trim(lua('return rows()[...]', row))
end

local function view()
  return lua([[return vim.api.nvim_win_call(origin, function()
    return { vim.fn.line('.'), vim.fn.line('w0'), vim.fn.col('.') }
  end)]])
end

local function check_open(query, message)
  assert(lua('return popup() ~= nil and popup() ~= false'), message .. ': the popup closed')
  local state = lua([[return {
    vim.api.nvim_get_current_win() == popup().prompt,
    vim.fn.mode(),
    vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(popup().prompt), 0, 1, false)[1],
  }]])
  assert(vim.deep_equal(state, { true, 'i', query }), message .. ': ' .. vim.inspect(state))
end

local function check_opened(expected, message)
  assert(not lua('return popup() or false'), message .. ': the popup stayed open')
  assert(name() == expected, ('%s: opened %s instead of %s'):format(message, name(), expected))
  assert(call('nvim_get_mode').mode == 'n', message .. ': the editor is not in normal mode')
end

local function close()
  lua("require('tomori.navigation.picker').close(); vim.cmd.stopinsert()")
  settle()
end

local origin_view = view()

-- A click opens exactly the item under the pointer.
open('entry', 40)
local target = filename(3)
assert(target ~= filename(1))
event('left', 'press', cell('list', 3))
check_open('entry', 'pressing a result')
assert(selected() == 3, 'pressing did not select the result')
event('left', 'release', cell('list', 3))
check_opened(target, 'clicking the third result')
assert(#call('nvim_list_wins') == 1)
lua([[vim.cmd.buffer('origin.txt'); vim.cmd('normal! 100Gzz')]])

-- The wheel moves the selection over both windows and stops at the ends.
open('entry', 40)
lua('_G.tick = vim.api.nvim_buf_get_changedtick(vim.api.nvim_win_get_buf(popup().list))')
event('wheel', 'up', cell('list', 2))
assert(selected() == 1, 'the wheel wrapped at the first result')
event('wheel', 'down', cell('list', 2))
event('wheel', 'down', cell('prompt', 1))
event('wheel', 'down', cell('list', 0))
assert(selected() == 4, 'the wheel moved to result ' .. selected())
event('wheel', 'down', cell('list', 2), 'S')
event('wheel', 'right', cell('list', 2))
assert(selected() == 5, 'a modified wheel event desynchronized the selection')
call('nvim_input', '<Down>')
settle()
assert(selected() == 6, 'the keyboard did not continue from the wheel selection')
for _ = 1, 60 do
  send('wheel', 'down', cell('list', 2))
end
settle()
assert(selected() == 40, 'the wheel did not stop at the last result')
check_open('entry', 'scrolling the popup')
assert(vim.deep_equal(view(), origin_view), 'scrolling the popup moved the editor')
assert(lua([[return tick == vim.api.nvim_buf_get_changedtick(vim.api.nvim_win_get_buf(popup().list))]]),
  'scrolling rebuilt the results')

-- A scrolled list keeps its position under the pointer, also next to an edge.
local top = lua("return vim.fn.line('w0', popup().list)")
assert(top > 1, 'the list did not scroll')
target = filename(top)
event('left', 'press', cell('list', 1))
assert(lua("return vim.fn.line('w0', popup().list)") == top, 'pressing scrolled the list')
event('left', 'release', cell('list', 1))
check_opened(target, 'clicking a scrolled list')
lua([[vim.cmd.buffer('origin.txt'); vim.cmd('normal! 100Gzz')]])

-- Borders, blank rows, and other buttons keep the popup and open nothing.
open('origin', 1)
for _, position in ipairs({
  cell('list', 0), cell('list', 1, 0), cell('list', 2), cell('list', 9), cell('list', 15),
  cell('list', 1, 91), cell('prompt', 0), cell('prompt', 1, 0),
}) do
  click(position)
  check_open('origin', 'clicking ' .. vim.inspect(position))
end
for _, button in ipairs({ 'right', 'middle' }) do
  event(button, 'press', cell('list', 1))
  event(button, 'release', cell('list', 1))
  check_open('origin', button .. ' button')
end
event('left', 'release', cell('list', 1))
check_open('origin', 'a release without a press')
click(cell('prompt', 1, 2))
check_open('origin', 'clicking the prompt text')
assert(call('nvim_win_get_cursor', 0)[2] == 1, 'the prompt click did not place the cursor')
close()

-- Dragging away cancels, even when the pointer returns before the release.
open('entry', 40)
event('left', 'press', cell('list', 3))
event('left', 'drag', cell('list', 5))
event('left', 'release', cell('list', 5))
check_open('entry', 'dragging to another result')
event('left', 'press', cell('list', 3))
event('left', 'drag', cell('list', 7))
event('left', 'drag', cell('list', 3))
event('left', 'release', cell('list', 3))
check_open('entry', 'dragging away and back')
event('left', 'press', cell('list', 3))
event('left', 'drag', { 0, 0 })
event('left', 'release', { 0, 0 })
check_open('entry', 'dragging outside')
event('left', 'press', cell('list', 3))
event('wheel', 'down', cell('list', 3))
event('left', 'release', cell('list', 3))
check_open('entry', 'scrolling during a click')

-- Queued events all report the last pointer position, so a fast drag must not
-- look like a click on its end point.
local from, to = cell('list', 3), cell('list', 6)
call('nvim_call_atomic', {
  { 'nvim_input_mouse', { 'left', 'press', '', 0, from[1], from[2] } },
  { 'nvim_input_mouse', { 'left', 'drag', '', 0, to[1], to[2] } },
  { 'nvim_input_mouse', { 'left', 'release', '', 0, to[1], to[2] } },
})
settle()
check_open('entry', 'a fast drag')

-- A filter change between press and release invalidates the click.
event('left', 'press', cell('list', 3))
call('nvim_input', ' 1')
settle()
event('left', 'release', cell('list', 3))
check_open('entry 1', 'typing during a click')
assert(name() ~= filename(3))

-- One small horizontal movement on the same result is still a click.
target = filename(2)
event('left', 'press', cell('list', 2, 5))
event('left', 'drag', cell('list', 2, 6))
event('left', 'release', cell('list', 2, 6))
check_opened(target, 'a click with pointer jitter')

-- A press must not survive into the next popup.
open('entry', 40)
event('left', 'press', cell('list', 3))
close()
open('entry', 40)
event('left', 'release', cell('list', 3))
check_open('entry', 'a release from an earlier popup')

-- Both events of a fast click can be queued before either is handled.
target = filename(4)
from = cell('list', 4)
call('nvim_call_atomic', {
  { 'nvim_input_mouse', { 'left', 'press', '', 0, from[1], from[2] } },
  { 'nvim_input_mouse', { 'left', 'release', '', 0, from[1], from[2] } },
})
settle()
check_opened(target, 'a fast click')

-- The prompt also handles the mouse in normal mode.
open('entry', 40)
lua('vim.cmd.stopinsert()')
settle()
assert(call('nvim_get_mode').mode == 'n')
event('wheel', 'down', cell('list', 5))
assert(selected() == 2, 'the wheel failed in normal mode')
target = filename(6)
click(cell('list', 6))
check_opened(target, 'clicking in normal mode')

-- The file replaces the split that opened the popup, not its neighbour.
lua([[
  vim.cmd('silent! only | buffer origin.txt | vsplit other.txt')
  _G.right = vim.fn.win_getid(vim.fn.winnr('l'))
  _G.left = vim.fn.win_getid(vim.fn.winnr('h'))
  vim.api.nvim_set_current_win(left)
  vim.cmd.wincmd('l')
  _G.used = vim.api.nvim_get_current_win()
  _G.neighbour = used == left and right or left
  _G.kept = vim.api.nvim_win_get_buf(neighbour)
]])
open('entry', 40)
target = filename(2)
click(cell('list', 2))
check_opened(target, 'clicking from a split')
assert(lua([[return vim.api.nvim_get_current_win() == used
  and vim.api.nvim_win_get_buf(neighbour) == kept and #vim.api.nvim_list_wins() == 2]]),
  'the click changed another split')

-- Clicking the editor dismisses the popup as before and opens nothing.
local before = name()
open('entry', 40)
click({ 25, 2 })
assert(not lua('return popup() or false'), 'an outside click kept the popup')
assert(name() == before or name() == 'origin.txt' or name() == 'other.txt')
assert(call('nvim_get_mode').mode == 'n')

assert(call('nvim_get_vvar', 'errmsg') == '', call('nvim_get_vvar', 'errmsg'))
vim.rpcnotify(child, 'nvim_command', 'qall!')
assert(vim.fn.jobwait({ child }, 5000)[1] == 0, 'the child editor did not exit cleanly')
