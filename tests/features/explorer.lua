-- Exercises the explorer through its keys on real files below a private
-- directory. XDG_DATA_HOME is replaced so that no real trash is ever used.
local uv = vim.uv
local base = assert(uv.fs_realpath(vim.fn.fnamemodify(vim.fn.tempname(), ':h'))) .. '/explorer test'
local root = base .. '/project dir'
local outside = base .. '/outside'
local real_input, real_confirm, real_notify = vim.ui.input, vim.fn.confirm, vim.notify
local real_data_home, real_directory = vim.env.XDG_DATA_HOME, uv.cwd()
vim.env.XDG_DATA_HOME = base .. '/data home'

local function write(path, text)
  vim.fn.mkdir(vim.fs.dirname(path), 'p')
  local file = assert(io.open(path, 'wb'))
  file:write(text or '')
  file:close()
end

local function content(path)
  local file = io.open(path, 'rb')
  if not file then
    return nil
  end
  local text = file:read('*a')
  file:close()
  return text
end

local function exists(path)
  return uv.fs_lstat(path) ~= nil
end

local messages = {}
vim.notify = function(message)
  messages[#messages + 1] = message
end

---Check that the last action was refused with a matching message.
local function refused(pattern)
  local message = table.remove(messages) or ''
  assert(message:find(pattern), ('expected a message matching "%s", got "%s"'):format(pattern, message))
end

local function settle()
  vim.wait(30)
end

local function press(keys)
  vim.api.nvim_feedkeys(vim.keycode(keys), 'mx', false)
  settle()
end

local function panels()
  return vim.tbl_filter(function(win)
    return vim.bo[vim.api.nvim_win_get_buf(win)].filetype == 'tomori-explorer'
  end, vim.api.nvim_tabpage_list_wins(0))
end

local function panel()
  local found = panels()
  assert(#found == 1, 'expected one explorer window, found ' .. #found)
  return found[1]
end

local function lines()
  return vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(panel()), 0, -1, false)
end

---Find the row that shows a name.
local function row(name)
  for index, line in ipairs(lines()) do
    if line:gsub('^[ ▸▾]*', '') == name then
      return index
    end
  end
end

local function select_row(name)
  vim.api.nvim_set_current_win(panel())
  settle()
  local index = assert(row(name), ('"%s" is not listed: %s'):format(name, vim.inspect(lines())))
  vim.api.nvim_win_set_cursor(0, { index, 0 })
end

local function selected()
  local line = lines()[vim.api.nvim_win_get_cursor(panel())[1]]
  return (line:gsub('^[ ▸▾]*', ''))
end

local offered
---Press a key on an entry and answer its prompt.
local function answer(name, key, reply)
  vim.ui.input = function(options, callback)
    offered = options.default
    callback(reply)
  end
  select_row(name)
  press(key)
end

local function confirm(choice)
  vim.fn.confirm = function(_, _, default)
    assert(default == 2, 'cancel is not the default answer')
    return choice
  end
end

local function edit(path)
  vim.cmd.edit({ args = { path }, magic = { file = false, bar = false } })
  settle()
end

local special = "we ird $(touch pwned) %#'\";*.txt"
local control = 'bad\nname\27[31m\18=.txt'

local function run()
  vim.fn.mkdir(root .. '/.git', 'p')
  write(root .. '/a.txt', 'a')
  write(root .. '/file10', '')
  write(root .. '/file2', '')
  write(root .. '/.env.example', '')
  write(root .. '/src/deep/inner.lua', 'return 1\n')
  write(root .. '/src/other.lua', 'other\n')
  write(root .. '/' .. special, 'special')
  write(root .. '/' .. control, 'control')
  write(outside .. '/secret.txt', 'secret')
  uv.fs_symlink(outside, root .. '/link dir')
  uv.fs_symlink(outside .. '/secret.txt', root .. '/link out')
  uv.fs_symlink('a.txt', root .. '/link in')
  assert(vim.system({ 'mkfifo', root .. '/pipe' }):wait().code == 0)

  if vim.fn.exists(':TomoriExplorer') ~= 2 then
    require('tomori.explorer').setup()
  end
  assert(vim.fn.maparg('<leader>e', 'n') ~= '', 'missing mapping')
  assert(not package.loaded['tomori.explorer.view'], 'the sidebar was loaded during startup')

  -- Opening, listing and revealing.
  edit(root .. '/src/deep/inner.lua')
  local editor = vim.api.nvim_get_current_win()
  vim.cmd('TomoriExplorer')
  settle()
  assert(vim.api.nvim_get_current_win() == panel(), 'the explorer has no focus')
  assert(vim.api.nvim_win_get_position(panel())[2] == 0, 'the explorer is not on the left')
  assert(selected() == 'inner.lua', 'the active file was not revealed: ' .. selected())
  assert(row('project dir') == 1 and row('src') < row('a.txt'), 'folders are not listed first')
  assert(row('file2') < row('file10'), 'numbers are not in natural order')
  assert(row('.env.example') and not row('.git'), 'unexpected default filter')
  assert(row(vim.fn.strtrans(control)), 'control characters were not escaped')
  assert(vim.b[vim.api.nvim_win_get_buf(panel())].tomori_root == nil, 'the agent would adopt this window')
  assert(require('tomori.core.project').root() == root, 'panels disagree about the project')

  press('.')
  assert(not row('.env.example') and selected() == 'inner.lua', 'dotfiles were not hidden')
  press('.')
  assert(row('.env.example'), 'dotfiles were not shown again')

  -- Folding and navigation.
  press('h')
  assert(selected() == 'deep', 'h did not select the parent')
  press('h')
  assert(not row('inner.lua'), 'h did not collapse the folder')
  press('<CR>')
  assert(row('inner.lua'), 'Enter did not expand the folder')

  -- Files open in the previous editing window, also with unusual names.
  vim.api.nvim_set_current_win(editor)
  vim.cmd.vsplit()
  local second = vim.api.nvim_get_current_win()
  vim.api.nvim_set_current_win(editor)
  for _, name in ipairs({ special, control }) do
    select_row(vim.fn.strtrans(name))
    press('<CR>')
    assert(vim.api.nvim_get_current_win() == editor, 'the file opened in the wrong window')
    assert(vim.api.nvim_buf_get_name(0) == root .. '/' .. name, 'wrong file: ' .. vim.api.nvim_buf_get_name(0))
  end
  assert(not exists(root .. '/pwned') and not exists(uv.cwd() .. '/pwned'), 'a file name was executed')
  vim.api.nvim_win_close(second, true)

  -- Selecting a file again must not reload it over unsaved text.
  select_row('a.txt')
  press('<CR>')
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'unsaved' })
  select_row('a.txt')
  press('<CR>')
  assert(vim.api.nvim_get_current_line() == 'unsaved', 'unsaved text was lost')

  -- Links and special files.
  select_row('link dir')
  local count = #lines()
  press('<CR>')
  refused('leaves the project')
  assert(#lines() == count, 'a symbolic link was expanded')
  select_row('link out')
  press('<CR>')
  refused('leaves the project')
  select_row('pipe')
  press('<CR>')
  refused('not a regular file')
  select_row('link in')
  press('<CR>')
  assert(vim.api.nvim_get_current_line() == 'unsaved', 'a link inside the project did not open its file')

  -- Unsaved text blocks a rename or removal of the file and its parents.
  local marked = {}
  local marks = vim.api.nvim_create_namespace('tomori.explorer')
  for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(vim.api.nvim_win_get_buf(panel()), marks, 0, -1, { details = true })) do
    local text = mark[4].virt_text
    if text and text[1][2] == 'TomoriExplorerModified' then
      marked[mark[2] + 1] = true
    end
  end
  assert(marked[row('a.txt')] and marked[1] and vim.tbl_count(marked) == 2, 'wrong unsaved marks: ' .. vim.inspect(marked))
  answer('a.txt', 'r', 'renamed.txt')
  refused('unsaved')
  confirm(1)
  select_row('a.txt')
  press('d')
  refused('unsaved')
  assert(content(root .. '/a.txt') == 'a', 'a protected file was changed')
  vim.api.nvim_set_current_win(editor)
  vim.cmd('silent undo')
  assert(not vim.bo.modified)

  -- Creation.
  answer('project dir', 'a', 'new dir/sub/created %.txt')
  assert(exists(root .. '/new dir/sub/created %.txt'), 'the file was not created')
  assert(vim.api.nvim_buf_get_name(0) == root .. '/new dir/sub/created %.txt', 'the new file was not opened')
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'text' })
  vim.cmd('silent write')
  answer('src', 'A', 'folder')
  assert(vim.fn.isdirectory(root .. '/src/folder') == 1 and selected() == 'folder', 'the folder was not created')
  answer('project dir', 'a', 'a.txt')
  refused('already exists')
  assert(content(root .. '/a.txt') == 'a', 'an existing file was overwritten')
  for _, name in ipairs({ '../escape', '/tmp/escape', 'src/../../escape', './x', 'x\ny', '~/x', 'a//b' }) do
    answer('project dir', 'a', name)
    refused('.')
  end
  assert(not exists(base .. '/escape'))
  answer('project dir', 'a', 'link dir/escape')
  refused('symbolic links')
  assert(not exists(outside .. '/escape'), 'creation followed a symbolic link')
  answer('project dir', 'a', nil)
  assert(#messages == 0, vim.inspect(messages))

  -- An unsaved buffer that already claims the name is not shadowed.
  vim.api.nvim_set_current_win(editor)
  edit(root .. '/draft.txt')
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'draft' })
  answer('project dir', 'a', 'draft.txt')
  refused('unsaved')
  assert(not exists(root .. '/draft.txt'))
  vim.api.nvim_set_current_win(editor)
  vim.cmd('silent undo')

  -- Renaming keeps buffers, undo history and expansion.
  edit(root .. '/src/deep/inner.lua')
  local buf = vim.api.nvim_get_current_buf()
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { 'return 2' })
  vim.cmd('silent write')
  answer('src', 'r', 'lib [x]')
  assert(offered == 'src', 'the current name was not offered')
  assert(vim.api.nvim_buf_get_name(buf) == root .. '/lib [x]/deep/inner.lua', 'the buffer did not follow')
  assert(row('inner.lua'), 'the renamed folder was collapsed')
  vim.api.nvim_set_current_win(editor)
  assert(vim.api.nvim_get_current_buf() == buf and vim.bo.filetype == 'lua', 'the window lost its file')
  assert(not vim.bo.modified, 'the renamed buffer is marked as changed')
  -- The reload after a rename is an undo step of its own.
  vim.cmd('silent undo | silent undo')
  assert(vim.api.nvim_get_current_line() == 'return 1', 'undo history was lost')
  vim.cmd('silent write')
  assert(content(root .. '/lib [x]/deep/inner.lua') == 'return 1\n' and not exists(root .. '/src'))
  for _, other in ipairs(vim.api.nvim_list_bufs()) do
    assert(not vim.startswith(vim.api.nvim_buf_get_name(other), root .. '/src/'), 'a stale buffer remains')
  end

  -- Moving.
  answer('inner.lua', 'm', 'moved/')
  assert(content(root .. '/moved/inner.lua') == 'return 1\n' and vim.api.nvim_buf_get_name(buf) == root .. '/moved/inner.lua')
  answer('lib [x]', 'm', 'lib [x]/deep/again')
  refused('into itself')
  answer('file2', 'm', 'file10')
  refused('already exists')
  answer('file2', 'm', 'link dir/file2')
  refused('symbolic links')
  answer('file2', 'm', '../file2')
  refused('not allowed')
  assert(exists(root .. '/file2') and not exists(outside .. '/file2') and not exists(base .. '/file2'))
  answer(vim.fn.strtrans(control), 'r', 'clean.txt')
  assert(offered == '', 'control characters were typed into the prompt')
  assert(content(root .. '/clean.txt') == 'control', 'the unusual name was not repaired')
  answer('project dir', 'r', 'x')
  refused('project folder itself')

  -- Replacing an entry while its prompt is open is detected.
  vim.ui.input = function(_, callback)
    assert(uv.fs_rename(root .. '/file2', root .. '/file2.old'))
    write(root .. '/file2', 'replacement')
    callback('file3')
  end
  select_row('file2')
  press('r')
  refused('changed on disk')
  assert(content(root .. '/file2') == 'replacement' and not exists(root .. '/file3'))

  -- Trash with confirmation, collisions and restoration.
  local bin = vim.env.XDG_DATA_HOME .. '/Trash'
  confirm(2)
  select_row(special)
  press('d')
  assert(exists(root .. '/' .. special) and not exists(bin), 'a declined removal changed files')
  confirm(1)
  press('d')
  assert(not exists(root .. '/' .. special) and content(bin .. '/files/' .. special) == 'special')
  local info = assert(content(bin .. '/info/' .. special .. '.trashinfo'))
  local stored = assert(info:match('^%[Trash Info%]\nPath=(%S+)\nDeletionDate=%d+%-%d+%-%d+T%d+:%d+:%d+\n$'), info)
  assert(vim.uri_decode(stored) == root .. '/' .. special, stored)
  write(root .. '/' .. special, 'second')
  select_row('project dir')
  press('R')
  select_row(special)
  press('d')
  assert(content(bin .. '/files/' .. special) == 'special', 'an older trashed file was overwritten')
  assert(content(bin .. '/files/' .. special .. '.2') == 'second')
  press('u')
  assert(content(root .. '/' .. special) == 'second' and selected() == special, 'the file was not restored')
  press('u')
  refused('already exists')
  assert(content(root .. '/' .. special) == 'second' and content(bin .. '/files/' .. special) == 'special')

  select_row('link dir')
  press('d')
  assert(not exists(root .. '/link dir') and content(outside .. '/secret.txt') == 'secret', 'the link target was removed')
  assert(uv.fs_readlink(bin .. '/files/link dir') == outside)

  local long = ('가'):rep(80) .. 'end'
  write(root .. '/' .. long, 'long')
  press('R')
  select_row(long)
  press('d')
  assert(not exists(root .. '/' .. long) and #messages == 0, vim.inspect(messages))

  select_row('moved')
  press('d')
  assert(content(bin .. '/files/moved/inner.lua') == 'return 1\n', 'the folder content is not recoverable')
  assert(not vim.api.nvim_buf_is_valid(buf) and vim.api.nvim_win_is_valid(editor), 'the trashed buffer is still open')
  select_row('project dir')
  press('d')
  refused('project folder itself')

  -- An unusable trash must leave the file alone.
  vim.fn.setfperm(bin .. '/info', 'r-x------')
  select_row('file10')
  press('d')
  if uv.getuid() ~= 0 then
    refused('.')
    assert(exists(root .. '/file10'), 'a file vanished without a usable trash')
  end
  vim.fn.setfperm(bin .. '/info', 'rwx------')

  -- Refresh shows outside changes and follows the file in the editor.
  write(root .. '/external.txt', '')
  select_row('project dir')
  press('R')
  assert(row('external.txt'), 'refresh missed a new file')
  vim.api.nvim_set_current_win(editor)
  edit(root .. '/lib [x]/other.lua')
  assert(selected() == 'other.lua' and vim.api.nvim_get_current_win() == editor, 'the explorer did not follow')

  -- A click opens the entry below the pointer, but not blank rows. The press is
  -- consumed by its mapping, because no main loop runs during this test.
  local function click(line)
    vim.api.nvim_set_current_win(panel())
    settle()
    vim.cmd.redraw()
    local info_window = vim.fn.getwininfo(panel())[1]
    local screen_row = info_window.winrow + info_window.winbar + line - info_window.topline - 1
    vim.api.nvim_input_mouse('left', 'press', '', 0, screen_row, 5)
    vim.fn.getchar()
    press('<LeftMouse>')
    press('<LeftRelease>')
  end
  select_row('project dir')
  click(row('clean.txt'))
  assert(vim.api.nvim_buf_get_name(0) == root .. '/clean.txt', 'a click did not open the file')
  select_row('external.txt')
  local before = #lines()
  click(before + 1)
  assert(vim.api.nvim_get_current_win() == panel() and #lines() == before, 'a click on a blank row did something')
  click(row('lib [x]'))
  assert(not row('other.lua'), 'a click did not collapse the folder')
  click(row('lib [x]'))
  assert(row('other.lua'), 'a click did not expand the folder')

  return { editor = editor }
end

local ok, result = xpcall(run, debug.traceback)

---Entries that appear while an operation is running are never replaced.
local function collisions()
  local files = require('tomori.explorer.files')
  local paths = require('tomori.explorer.paths')
  local dir = base .. '/collision'
  local bin = vim.env.XDG_DATA_HOME .. '/Trash'

  ---Run an action when Neovim wipes the buffer of a missing file.
  local function on_wipe(path, action)
    local buf = vim.fn.bufadd(path)
    vim.fn.bufload(buf)
    vim.api.nvim_create_autocmd('BufWipeout', { buffer = buf, once = true, callback = action })
  end
  ---Run an action after the first successful call of a file system function.
  local function after(name, action, operation)
    local real = uv[name]
    uv[name] = function(...)
      local results = { real(...) }
      if results[1] and action(...) then
        uv[name] = real
      end
      return unpack(results, 1, 3)
    end
    local finished, value, err = pcall(operation)
    uv[name] = real
    assert(finished, value)
    return value, err
  end
  local function move(from, to)
    return files.move(dir, from, to, paths.identity(dir .. '/' .. from))
  end
  local function blocked(pattern, value, err)
    assert(not value and tostring(err):find(pattern), ('expected "%s", got "%s"'):format(pattern, tostring(err)))
  end

  write(dir .. '/one', 'original')
  on_wipe(dir .. '/two', function() write(dir .. '/two', 'concurrent') end)
  blocked('already exists', move('one', 'two'))
  assert(content(dir .. '/one') == 'original' and content(dir .. '/two') == 'concurrent', 'a move replaced a file')

  -- The hook replaces the source, then the destination folder.
  on_wipe(dir .. '/three', function()
    assert(uv.fs_rename(dir .. '/one', dir .. '/one.old'))
    write(dir .. '/one', 'replacement')
  end)
  blocked('changed on disk', move('one', 'three'))
  assert(content(dir .. '/one') == 'replacement' and not exists(dir .. '/three'))
  vim.fn.mkdir(dir .. '/sub')
  on_wipe(dir .. '/sub/one', function()
    assert(uv.fs_rmdir(dir .. '/sub'))
    assert(uv.fs_symlink(outside, dir .. '/sub'))
  end)
  blocked('symbolic links', move('one', 'sub/one'))
  assert(content(dir .. '/one') == 'replacement' and not exists(outside .. '/one'))

  -- Here the destination appears after the last check.
  blocked('already exists', after('fs_mkdir', function(path)
    write(path .. '/one', 'late')
    return true
  end, function() return move('one', 'fresh/one') end))
  assert(content(dir .. '/one') == 'replacement' and content(dir .. '/fresh/one') == 'late')

  blocked('already exists', after('fs_open', function(path)
    if vim.endswith(path, '/one.trashinfo') then
      write(bin .. '/files/one', 'foreign')
      return true
    end
  end, function() return files.trash(dir, 'one', paths.identity(dir .. '/one')) end))
  assert(content(dir .. '/one') == 'replacement' and content(bin .. '/files/one') == 'foreign')
  assert(not exists(bin .. '/info/one.trashinfo'), 'a failed removal left a trash record')

  local entry = assert(files.trash(dir, 'one', paths.identity(dir .. '/one')))
  on_wipe(dir .. '/one', function() write(dir .. '/one', 'concurrent') end)
  blocked('already exists', files.restore(entry))
  assert(content(dir .. '/one') == 'concurrent' and content(entry.file) == 'replacement' and exists(entry.info))

  -- Without the atomic system call nothing moves.
  local ffi = package.loaded.ffi
  package.loaded.ffi = {}
  local results = { pcall(function()
    blocked('not supported', move('one', 'four'))
    blocked('not supported', files.trash(dir, 'one', paths.identity(dir .. '/one')))
    assert(uv.fs_rename(dir .. '/one', dir .. '/kept'))
    blocked('not supported', files.restore(entry))
  end) }
  package.loaded.ffi = ffi
  assert(results[1], results[2])
  assert(content(dir .. '/kept') == 'concurrent' and content(entry.file) == 'replacement' and not exists(dir .. '/four'))
  assert(files.restore(entry) == 'one' and content(dir .. '/one') == 'replacement', 'a safe retry failed')

  -- Each system reports a file system without exclusive renames differently.
  local rename = require('tomori.explorer.rename')
  for system, codes in pairs({ Linux = { 22, 38, 95 }, OSX = { 22, 45, 78, 102 } }) do
    for _, code in ipairs(codes) do
      local function fail() return -1 end
      package.loaded.ffi = {
        os = system,
        cdef = function() end,
        errno = function() return code end,
        string = tostring,
        C = {
          [system == 'OSX' and 'renamex_np' or 'renameat2'] = fail,
          strerror = function() return 'unmapped error ' .. code end,
        },
      }
      local called, value, err = pcall(rename.exclusive, dir .. '/one', dir .. '/five')
      package.loaded.ffi = ffi
      assert(called, value)
      blocked('not supported', value, err)
    end
  end
end

---Real mouse input needs the main loop of a second editor with a screen.
local function mouse()
  local dir = base .. '/mouse'
  vim.fn.mkdir(dir .. '/.git', 'p')
  vim.fn.mkdir(dir .. '/folder')
  write(dir .. '/folder/inside.txt')
  for index = 1, 1000 do
    write(('%s/item%04d.txt'):format(dir, index))
  end
  -- Directories that changed a moment ago are always read again.
  vim.wait(100)
  local view = assert(vim.api.nvim_get_runtime_file('lua/tomori/explorer/view.lua', false)[1])
  local channel = vim.fn.jobstart({ vim.v.progpath, '--clean', '-n', '--embed' }, { rpc = true, cwd = dir })
  assert(channel > 0, 'the second editor did not start')
  local function call(name, ...)
    return vim.rpcrequest(channel, 'nvim_' .. name, ...)
  end
  local function lua(code, ...)
    return call('exec_lua', code, { ... })
  end
  local function state()
    return lua([[
      local win = Panel
      local cursor = vim.api.nvim_win_get_cursor(win)[1]
      return {
        file = vim.fs.basename(vim.api.nvim_buf_get_name(0)),
        focus = vim.api.nvim_get_current_win() == win,
        mode = vim.fn.mode(),
        row = vim.api.nvim_buf_get_lines(PanelBuffer, cursor - 1, cursor, false)[1]:gsub('^[ ▸▾]*', ''),
        width = vim.api.nvim_win_get_width(win),
        lines = vim.api.nvim_buf_line_count(PanelBuffer),
        error = vim.v.errmsg,
      }
    ]])
  end
  local function event(action, line, column)
    call('input_mouse', 'left', action, '', 0, line, column or 7)
    settle()
    call('command', 'redraw')
  end
  local function click(line)
    event('press', line)
    event('release', line)
  end
  ---Return the screen row of an entry that is visible.
  local function at(name)
    local line = lua([[
      vim.cmd.redraw()
      for index, text in ipairs(vim.api.nvim_buf_get_lines(PanelBuffer, 0, -1, false)) do
        if text:gsub('^[ ▸▾]*', '') == ... then
          return vim.fn.screenpos(Panel, index, 1).row - 1
        end
      end
    ]], name)
    assert(line and line >= 0, name .. ' is not on the screen')
    return line
  end
  local function counts()
    settle()
    return lua('local result = Counts; Counts = { scans = 0, rows = 0, rewrites = 0, marks = 0 }; return result')
  end
  local function expect(name, message)
    local now = state()
    assert(now.file == name and not now.focus and now.mode == 'n', message .. ': ' .. vim.inspect(now))
  end
  ---Focus the editing window with a known file, and end the last multi-click.
  local function reset()
    call('input', '<Esc>')
    settle()
    lua("vim.api.nvim_set_current_win(Editor); vim.cmd.edit('item0001.txt')")
    click(39)
    settle()
  end

  local passed, err = xpcall(function()
    call('ui_attach', 120, 40, { rgb = true })
    lua([[
      vim.opt.runtimepath:prepend(...)
      vim.o.mouse, vim.o.hidden = 'a', true
      vim.cmd.edit('item0001.txt')
      Editor = vim.api.nvim_get_current_win()
      require('tomori.explorer.view').toggle()
      Panel, PanelBuffer = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
      vim.api.nvim_set_current_win(Editor)
      Counts = { scans = 0, rows = 0, rewrites = 0, marks = 0 }
      local function count(owner, name, key, filter)
        local real = owner[name]
        owner[name] = function(...)
          if not filter or filter(...) then
            Counts[key] = Counts[key] + 1
          end
          return real(...)
        end
      end
      count(vim.uv, 'fs_scandir', 'scans')
      count(require('tomori.explorer.tree'), 'rows', 'rows')
      count(vim.api, 'nvim_buf_set_extmark', 'marks', function(buf) return buf == PanelBuffer end)
      vim.api.nvim_buf_attach(PanelBuffer, false, { on_lines = function() Counts.rewrites = Counts.rewrites + 1 end })
    ]], vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(view)))))
    counts()

    -- Opening files must not read or draw an unchanged tree again.
    for index = 2, 11 do
      local name = ('item%04d.txt'):format(index)
      click(at(name))
      expect(name, 'a click did not open the file')
      assert(state().row == name, 'the selection did not follow')
    end
    local work = counts()
    assert(work.scans == 0 and work.rows == 0 and work.rewrites == 0, 'redundant work: ' .. vim.inspect(work))
    assert(work.marks <= 20, 'marks of unrelated rows were replaced: ' .. work.marks)

    -- A change by another program still shows up, and only its row is written.
    write(dir .. '/item0005b.txt')
    lua('vim.api.nvim_set_current_win(Panel)')
    work = counts()
    assert(work.scans == 1 and work.rewrites == 1 and work.marks < 10, vim.inspect(work))
    at('item0005b.txt')
    assert(uv.fs_unlink(dir .. '/item0005b.txt'))
    vim.wait(100)
    reset()
    lua('vim.api.nvim_set_current_win(Panel)')
    settle()
    assert(state().lines == 1002, 'a removed file is still listed')

    -- Unsaved marks follow the buffer without drawing the tree.
    reset()
    counts()
    local function unsaved()
      settle()
      return lua([[
        local found = 0
        local marks = vim.api.nvim_create_namespace('tomori.explorer')
        for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(PanelBuffer, marks, 0, -1, { details = true })) do
          found = found + (mark[4].virt_text and 1 or 0)
        end
        return found
      ]])
    end
    lua("vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'text' })")
    assert(unsaved() == 2, 'the file and the project are not marked')
    lua('vim.cmd.undo()')
    assert(unsaved() == 0 and counts().rewrites == 0, 'the marks were not removed')

    -- Repeated clicks.
    reset()
    local line = at('item0004.txt')
    click(line)
    click(line)
    click(line)
    expect('item0004.txt', 'a repeated click did not keep the file open')
    reset()
    local before = state().lines
    click(at('folder'))
    assert(state().lines == before + 1, 'a click did not expand the folder')
    click(at('folder'))
    assert(state().lines == before + 1 and state().mode == 'n', 'a double click toggled twice')
    reset()
    click(at('folder'))
    assert(state().lines == before, 'a click did not collapse the folder')

    -- A click from Insert mode.
    reset()
    call('input', 'i')
    settle()
    click(at('item0006.txt'))
    expect('item0006.txt', 'a click from Insert mode did not open the file')

    -- The pressed entry opens even if 'scrolloff' moves the list meanwhile.
    reset()
    local edge = lua([[
      local info = vim.fn.getwininfo(Panel)[1]
      local text = vim.api.nvim_buf_get_lines(PanelBuffer, info.botline - 1, info.botline, false)[1]
      return { vim.trim(text), vim.fn.screenpos(Panel, info.botline, 1).row - 1 }
    ]])
    click(edge[2])
    expect(edge[1], 'a click on the last visible row opened another entry')

    -- Drags never open anything, wherever they start or end.
    lua('vim.api.nvim_win_set_cursor(Panel, { 1, 0 })')
    reset()
    local from, to = at('item0003.txt'), at('item0007.txt')
    local function drag(start_line, start_column, end_line, end_column, focused)
      reset()
      if focused then
        lua('vim.api.nvim_set_current_win(Panel)')
        settle()
      end
      event('press', start_line, start_column)
      event('drag', end_line, end_column)
      event('release', end_line, end_column)
      assert(lua("return vim.fs.basename(vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(Editor)))") == 'item0001.txt',
        'a drag opened a file')
    end
    drag(from, 7, to, 7)
    drag(from, 7, to, 7, true)
    drag(at('mouse') - 1, 7, from, 7, true)
    drag(at('mouse') - 1, 7, from, 7)
    drag(from, 60, to, 7)

    -- Moving the list or its window while the button is down ends the click.
    local function interrupted(name, change)
      reset()
      local target = at('item0009.txt')
      event('press', target)
      change(target)
      settle()
      call('command', 'redraw')
      event('release', target)
      assert(state().focus, name .. ' during a click opened a file: ' .. vim.inspect(state()))
      lua('vim.api.nvim_win_call(Panel, function() vim.fn.winrestview({ topline = 1, lnum = 1 }) end)')
    end
    interrupted('the wheel', function(target)
      call('input_mouse', 'wheel', 'down', '', 0, target, 7)
    end)
    interrupted('a key', function()
      call('input', 'j')
    end)
    interrupted('scrolling by one line', function()
      call('input', '<C-e>')
    end)
    interrupted('a resize', function()
      lua('vim.api.nvim_win_set_width(Panel, vim.api.nvim_win_get_width(Panel) - 1)')
    end)
    interrupted('a new row', function()
      write(dir .. '/item0002b.txt')
      call('input', 'R')
    end)
    assert(uv.fs_unlink(dir .. '/item0002b.txt'))

    -- A list that was scrolled before the click works as usual.
    reset()
    call('input_mouse', 'wheel', 'down', '', 0, 10, 7)
    settle()
    local top = lua('vim.cmd.redraw(); return vim.fn.getwininfo(Panel)[1].topline')
    assert(top > 1 and state().file == 'item0001.txt' and not state().focus, 'the wheel did not only scroll')
    click(at('item0020.txt'))
    expect('item0020.txt', 'a click in a scrolled list did not open the file')
    lua('vim.api.nvim_win_set_cursor(Panel, { 500, 0 })')
    edge = lua([[
      vim.cmd.redraw()
      local info = vim.fn.getwininfo(Panel)[1]
      local text = vim.api.nvim_buf_get_lines(PanelBuffer, info.topline - 1, info.topline, false)[1]
      return { vim.trim(text), vim.fn.screenpos(Panel, info.topline, 1).row - 1 }
    ]])
    click(edge[2])
    expect(edge[1], 'a click on the first visible row opened another entry')

    local width = state().width
    reset()
    lua('vim.api.nvim_win_set_cursor(Panel, { 1, 0 })')
    lua('vim.api.nvim_set_current_win(Panel)')
    settle()
    event('press', from, width)
    event('drag', from, width - 5)
    event('release', from, width - 9)
    assert(state().focus and state().width == width - 5, 'resizing the sidebar opened a file')
    assert(state().error == '', state().error)
  end, debug.traceback)
  vim.fn.jobstop(channel)
  vim.fn.jobwait({ channel }, 2000)
  assert(passed, err)
end

if ok then
  local passed, message = xpcall(function()
    collisions()
    mouse()
  end, debug.traceback)
  if not passed then
    ok, result = false, message
  end
end
if ok then
  ok, result = xpcall(function()
    -- Each project remembers its own expansion.
    vim.api.nvim_set_current_win(result.editor)
    write(base .. '/second/.git/config', '')
    write(base .. '/second/only here.txt', '')
    edit(base .. '/second/only here.txt')
    vim.cmd('TomoriExplorer')
    settle()
    assert(row('second') == 1 and row('only here.txt'), 'the project was not switched')
    vim.api.nvim_set_current_win(result.editor)
    edit(root .. '/clean.txt')
    vim.cmd('TomoriExplorer')
    settle()
    assert(row('project dir') == 1 and row('other.lua'), 'the expansion was forgotten')

    -- Closing and reopening, also when no editing window remains.
    press('q')
    assert(#panels() == 0, 'q did not close the explorer')
    vim.cmd('TomoriExplorer')
    settle()
    local width = vim.api.nvim_win_get_width(panel())
    vim.cmd.only()
    select_row('clean.txt')
    press('<CR>')
    assert(vim.api.nvim_buf_get_name(0) == root .. '/clean.txt', 'no editing window was created')
    assert(vim.api.nvim_win_get_position(panel())[2] == 0, 'the explorer moved away from the left')
    assert(vim.api.nvim_win_get_width(panel()) == width, 'the explorer width changed')
    assert(#messages == 0, vim.inspect(messages))
  end, debug.traceback)
end

vim.ui.input, vim.fn.confirm, vim.notify = real_input, real_confirm, real_notify
vim.env.XDG_DATA_HOME = real_data_home
vim.api.nvim_set_current_dir(real_directory)
vim.fn.delete(base, 'rf')
assert(ok, result)
