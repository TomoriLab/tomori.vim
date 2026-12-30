-- Drives the settings dialog with real keys and mouse events in a child editor.
-- Controls are found by the text on the screen, because bars and the inspector
-- are not part of the buffer.
assert(vim.uv.os_homedir() ~= vim.uv.os_get_passwd().homedir, 'refusing to run in the real home directory')

local scratch = vim.fn.tempname()
vim.fn.mkdir(scratch .. '/project/.git', 'p')
local module = assert(vim.api.nvim_get_runtime_file('lua/tomori/ui/init.lua', false)[1])
local source = vim.fn.fnamemodify(module, ':h:h:h:h')
local child = vim.fn.jobstart({ vim.v.progpath, '--embed', '--headless', '--clean', '-n' }, {
  rpc = true,
  cwd = scratch .. '/project',
  env = { XDG_CONFIG_HOME = scratch .. '/config' },
})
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
local function mouse(action, place, button)
  vim.rpcrequest(child, 'nvim_input_mouse', button or 'left', action, '', 0, place[1], place[2])
  settle()
end
local function click(place)
  lua('vim.o.mousetime = 0')
  mouse('press', place)
  mouse('release', place)
  lua('vim.o.mousetime = 500')
end
local function resize(columns, lines)
  vim.rpcrequest(child, 'nvim_ui_try_resize', columns, lines)
  settle()
end
---Return the zero-based screen cell of a visible text, searching from the bottom.
local function find(text)
  local place = lua('return find(...)', text)
  return place ~= vim.NIL and place or nil
end
local function on_screen(text)
  local place = find(text)
  assert(place, text .. ' is not visible:\n' .. lua('return screen()'))
  return place
end
local function open()
  lua([[require('tomori.settings.ui').open()]])
  check('tomori-settings', 'vim.bo.filetype')
end
local CLOSED = [[{ vim.bo.filetype, #vim.api.nvim_list_wins(), leaked() }]]

local ok, message = xpcall(function()
  vim.rpcrequest(child, 'nvim_ui_attach', 140, 42, { rgb = true })
  lua([[
    vim.o.runtimepath = vim.fn.escape(..., '\\,') .. ',' .. vim.o.runtimepath
    require('tomori.core').setup()
    notices, commands = {}, {}
    vim.notify = function(text) table.insert(notices, text) end
    vim.api.nvim_create_user_command('TomoriPlugins', function() table.insert(commands, 'TomoriPlugins') end, {})
    function cells(row)
      local list = {}
      for column = 1, vim.o.columns do list[column] = vim.fn.screenstring(row, column) end
      return list
    end
    function screen()
      vim.cmd.redraw()
      local rows = {}
      for row = 1, vim.o.lines do rows[row] = table.concat(cells(row)) end
      return table.concat(rows, '\n')
    end
    function find(text)
      vim.cmd.redraw()
      for row = vim.o.lines, 1, -1 do
        local list = cells(row)
        local first = table.concat(list):find(text, 1, true)
        if first then
          local bytes = 0
          for column, cell in ipairs(list) do
            bytes = bytes + #cell
            if bytes >= first then return { row - 1, column - 1 } end
          end
        end
      end
    end
    function row(label)
      for _, line in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
        if line:find(label, 1, true) then return line end
      end
    end
    function shows(label, text) return row(label):find(text, 1, true) ~= nil end
    -- Settings buffers that outlive their window.
    function leaked()
      return #vim.tbl_filter(function(buffer)
        return vim.bo[buffer].filetype == 'tomori-settings'
      end, vim.api.nvim_list_bufs())
    end
    settings_path = vim.fs.joinpath(vim.fn.stdpath('config'), 'settings.json')
  ]], source)

  -- The wide dialog is one window with switches, an inspector and three actions.
  open()
  check(2, '#vim.api.nvim_list_wins()', 'one extra window')
  for _, text in ipairs({ 'Reset to defaults', 'Cancel  Esc', 'Save changes', 'Show the line number', 'Default', '● On' }) do
    on_screen(text)
  end
  check(true, [[shows('Line numbers', '[x] On')]], 'the row text')
  local config = lua('return vim.api.nvim_win_get_config(0)')

  -- An action runs on release. Leaving the button cancels it, even after coming back.
  click(on_screen('Word wrap'))
  local off, on = on_screen(' Off   On '), nil
  on = { off[1], off[2] + 7 }
  mouse('press', on)
  check(true, [[shows('Word wrap', '[ ] Off')]], 'a held switch')
  mouse('drag', { on[1] + 2, on[2] })
  mouse('drag', on)
  mouse('release', on)
  check(true, [[shows('Word wrap', '[ ] Off')]], 'a cancelled press')
  click(on)
  check(true, [[shows('Word wrap', '[x] On')]], 'the inspector switch')
  on_screen('1 unsaved change ')
  click(on)
  check(true, [[shows('Word wrap', '[x] On')]], 'an active choice stays')

  -- The gap and empty inspector cells beside a row are inert.
  click({ on_screen('Line numbers')[1], on[2] + 20 })
  click({ on[1], on[2] - 2 })
  check({ true, true }, [[{ vim.api.nvim_get_current_line():find('Word wrap') ~= nil, shows('Line numbers', '[x] On') }]], 'inert cells')

  -- Choices are set directly.
  click(on_screen('Tab size'))
  local choice = on_screen(' 2   3   4   8 ')
  click({ choice[1], choice[2] + 13 })
  check(true, [[shows('Tab size', '< 8 >')]], 'a direct choice')
  on_screen('2 unsaved changes')

  -- The dialog keeps its place and size while values and messages change.
  click(on_screen('Language servers'))
  click(on)
  on_screen('Restart Tomori')
  check({ config.width, config.height, config.row, config.col }, [[(function()
    local c = vim.api.nvim_win_get_config(0)
    return { c.width, c.height, c.row, c.col }
  end)()]], 'a stable frame')

  -- The close button never drops edits. A resize keeps them and cancels a held press.
  click(on_screen('✕'))
  check({ 'tomori-settings', true }, [[{ vim.bo.filetype, shows('Tab size', '< 8 >') }]], 'closing with edits')
  on_screen('choose Cancel')
  local cancel = on_screen('Cancel  Esc')
  mouse('press', cancel)
  resize(80, 24)
  mouse('release', cancel)
  check({ 'tomori-settings', true }, [[{ vim.bo.filetype, shows('Tab size', '< 8 >') }]], 'a resize during a press')
  for _, text in ipairs({ 'Cancel', 'Save', 'Reset', '3 unsaved changes' }) do
    on_screen(text)
  end
  assert(find('Show the line number') == nil and find('Default  ') == nil, 'the inspector stayed on a narrow screen')

  -- On the smallest supported screen, the actions stay visible at any scroll position.
  resize(40, 12)
  input('G')
  assert(lua([[return vim.fn.line('w0')]]) > 1, 'the list did not scroll')
  for _, text in ipairs({ ' Reset ', ' Cancel ', ' Save ' }) do
    on_screen(text)
  end
  click(on_screen(' Cancel '))
  check({ '', 1, 0 }, CLOSED, 'Cancel')
  check(vim.NIL, 'vim.uv.fs_stat(settings_path) or vim.NIL', 'Cancel wrote the settings')

  -- Very small and borderless screens still work from the keyboard.
  resize(20, 5)
  open()
  input('<Space>')
  check(true, [[vim.api.nvim_get_current_line():find('[ ]', 1, true) ~= nil]], 'the smallest screen')
  input('q')
  check({ '', 1, 0 }, CLOSED, 'q')
  resize(140, 42)

  -- Closing by another route keeps the edits for the next window. Cancel drops them.
  open()
  check(true, [[shows('Line numbers', '[x] On')]], 'q dropped the draft')
  input('<Space>')
  lua('vim.cmd.quit()')
  check({ '', 1, 0 }, CLOSED, ':q')
  check(1, '#notices')
  open()
  check(true, [[shows('Line numbers', '[ ] Off')]], 'the kept draft')
  on_screen('were restored')
  input('<Esc>')
  open()
  check(true, [[shows('Line numbers', '[x] On')]], 'Esc dropped the draft')

  -- A tool opens from the inspector only when nothing would be lost.
  click(on_screen('Plugins'))
  check({ 'TomoriPlugins' }, 'commands', 'a tool row')
  open()
  input('jjjjjjj')
  input('j')
  on_screen(':TomoriPlugins')
  click({ on[1], on[2] - 5 })
  check({ '', 1, 0 }, CLOSED, 'the inspector button')
  check(2, '#commands')

  -- Reset changes the draft, and Save writes it.
  open()
  click(on_screen('Word wrap'))
  click(on)
  click(on_screen('Reset to defaults'))
  check({ true, 'tomori-settings' }, [[{ shows('Word wrap', '[ ] Off'), vim.bo.filetype }]], 'Reset')
  click(on)
  click(on_screen('Save changes'))
  check({ '', 1, 0 }, CLOSED, 'Save')
  check(true, [[vim.json.decode(table.concat(vim.fn.readfile(settings_path), '\n')).wrap]], 'the saved value')

  open()
  click(on_screen('✕'))
  check({ '', 1, 0 }, CLOSED, 'the close button without edits')

  -- A refused save keeps the dialog open and shows the reason in it.
  lua([[vim.fn.writefile({ '{ broken' }, settings_path)]])
  open()
  on_screen('Saving disabled')
  input('<Space>')
  click(on_screen('Save changes'))
  on_screen('Not saved')
  check({ 'tomori-settings', { '{ broken' } }, '{ vim.bo.filetype, vim.fn.readfile(settings_path) }', 'a refused save')
  click(on_screen('Cancel  Esc'))
  check({ '', 1, 0 }, CLOSED, 'Cancel after a refused save')

  -- Where these symbols are two cells wide, plain characters replace them.
  lua([[vim.o.ambiwidth = 'double']])
  open()
  on_screen('o-- Off')
  click(on_screen('✕'))
  check({ '', 1, 0 }, CLOSED, 'wide symbols')
  check('', 'vim.v.errmsg')
end, debug.traceback)

vim.fn.jobstop(child)
assert(ok, message)
