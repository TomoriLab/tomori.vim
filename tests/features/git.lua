-- Drives Source Control in a child editor with a real screen, keys and mouse. The
-- repository is local and has no commit; recorded versions are simulated below.
local nvim = vim.v.progpath
local runtime = vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(
  assert(vim.api.nvim_get_runtime_file('lua/tomori/init.lua', false)[1])
)))
local base = vim.fn.tempname()
local repo = base .. '/작업 repo'
vim.fn.mkdir(repo .. '/src', 'p')

local function git(arguments, input)
  local result = vim.system(vim.list_extend({
    'git', '--literal-pathspecs', '-c', 'core.fsmonitor=false', '-c', 'core.hooksPath=/dev/null',
  }, arguments), {
    cwd = repo, stdin = input,
  }):wait()
  assert(result.code == 0, table.concat(arguments, ' ') .. ': ' .. result.stderr)
  return result.stdout
end
local function write(path, text)
  local file = assert(io.open(repo .. '/' .. path, 'wb'))
  file:write(text)
  file:close()
end
local function index()
  return git({ 'ls-files', '-z', '--stage' })
end

-- Nothing in the startup path may load the Git modules or define their view.
assert(vim.fn.exists(':TomoriGit') == 2, 'the command exists')
assert(vim.fn.maparg('<leader>gs', 'n') ~= '', 'the shortcut exists')
for _, name in ipairs({ 'client', 'repository', 'view' }) do
  assert(not package.loaded['tomori.git.' .. name], name .. ' is loaded at startup')
end

git({ 'init', '-q', '-b', '기능/main' })
local ODD = { '*.txt', '[a].txt', ':(top)x.txt', '-rf', '한글 파일.md', 'line\nbreak.txt' }
for _, path in ipairs(ODD) do
  write(path, 'odd\n')
end
write('a.txt', 'decoy\n')
write('src/app.lua', 'local one = 1\nreturn one\n')
write('gone.txt', 'gone\n')
write('empty', '')
write('binary.bin', 'a\0b')
write('unsaved.txt', 'disk\n')
git({ 'add', '--', 'src/app.lua', 'gone.txt' })
write('src/app.lua', 'local one = 2\nreturn one\n-- 100%#Error#\n')
assert(vim.uv.fs_unlink(repo .. '/gone.txt'))
assert(vim.uv.fs_symlink('/nonexistent target', repo .. '/link'))
vim.fn.system({ 'mkfifo', repo .. '/pipe' })

-- Three versions of one path are an unresolved merge.
local ours = vim.trim(git({ 'hash-object', '-w', '--stdin' }, 'ours\n'))
local theirs = vim.trim(git({ 'hash-object', '-w', '--stdin' }, 'theirs\n'))
git({ 'update-index', '--index-info' },
  ('100644 %s 2\tmerge.txt\n100644 %s 3\tmerge.txt\n'):format(ours, theirs))
write('merge.txt', '<<<<<<< ours\nours\n=======\ntheirs\n>>>>>>> theirs\n')

-- Every program that a repository can configure leaves a trace if it runs.
local trace = base .. '/trace'
local program = base .. '/program'
vim.fn.writefile({ '#!/bin/sh', ('echo "$0 $*" >>"%s"'):format(trace), 'cat' }, program)
vim.fn.setfperm(program, 'rwxr-xr-x')
vim.fn.mkdir(repo .. '/.git/hooks', 'p')
assert(vim.uv.fs_copyfile(program, repo .. '/.git/hooks/post-index-change'))
vim.fn.setfperm(repo .. '/.git/hooks/post-index-change', 'rwxr-xr-x')
for name, value in pairs({
  ['filter.evil=x.clean'] = program, ['filter.evil=x.process'] = program, ['filter.evil=x.required'] = 'true',
  ['core.fsmonitor'] = program, ['diff.external'] = program, ['diff.evil.textconv'] = program,
  ['diff.evil.command'] = program, ['core.pager'] = program,
}) do
  git({ 'config', name, value })
end
write('.git/info/attributes', 'filtered.txt filter=evil=x diff=evil\nsrc/app.lua diff=evil\n')
write('filtered.txt', 'filtered\n')

local repository = require('tomori.git.repository')
local client = require('tomori.git.client')
local function await(start)
  local finished, result, problem = false, nil, nil
  start(function(value, message)
    finished, result, problem = true, value, message
  end)
  assert(vim.wait(10000, function() return finished end, 5), 'Git did not finish')
  return result, problem
end
local function status(path)
  return await(function(done) repository.status(path or repo, done) end)
end
local function find(snapshot, section, path)
  for _, entry in ipairs(snapshot.entries[section]) do
    if entry.path == path then
      return entry
    end
  end
end
local function apply(operation, section, path, snapshot)
  snapshot = snapshot or assert(status())
  local entry = assert(find(snapshot, section, path), section .. ': ' .. path)
  return await(function(done) repository[operation](snapshot, entry, done) end)
end
local function diff(section, path)
  local snapshot = assert(status())
  local entry = assert(find(snapshot, section, path), section .. ': ' .. path)
  local change, problem = await(function(done) repository.diff(snapshot, entry, done) end)
  return change and (change.note or table.concat(change.lines, '\n')) or problem, change
end

-- Reading.
local before = index()
local snapshot = assert(status(repo .. '/src'))
assert(snapshot.root == vim.uv.fs_realpath(repo) and snapshot.branch == '기능/main' and snapshot.unborn)
assert(#snapshot.entries.conflicts == 1 and #snapshot.entries.staged == 2 and #snapshot.entries.changes == 2)
for _, path in ipairs(ODD) do
  assert(find(snapshot, 'untracked', path), 'odd name: ' .. path)
end
assert(diff('staged', 'src/app.lua'):find('+local one = 1', 1, true), 'staged diff')
local text = diff('changes', 'src/app.lua')
assert(text:find('-local one = 1\n+local one = 2', 1, true), 'working tree diff')
assert(diff('changes', 'gone.txt'):find('-gone', 1, true), 'deleted file')
assert(diff('conflicts', 'merge.txt'):find('<<<<<<<', 1, true), 'conflict')
assert(diff('untracked', '한글 파일.md'):find('+odd', 1, true), 'untracked file')
assert(diff('untracked', 'binary.bin') == 'Binary file, not shown.')
assert(diff('untracked', 'empty') == 'Empty file.')
assert(diff('untracked', 'link'):find('+/nonexistent target', 1, true))
write('big.txt', ('x'):rep(1023):gsub('$', '\n'):rep(700))
local _, big = diff('untracked', 'big.txt')
assert(big.truncated and #big.lines < 520, 'large files are cut')
git({ 'add', '--', 'big.txt' })
_, big = diff('staged', 'big.txt')
assert(big.truncated and #big.lines < 530, 'large diffs are cut')
git({ 'rm', '-q', '--cached', '--', 'big.txt' })
assert(vim.uv.fs_unlink(repo .. '/big.txt'))
assert(index() == before, 'reading leaves the index alone')

-- Line numbers follow the hunk even when content looks like a header.
local rows = require('tomori.git.diff').annotate({ '--- a/x', '@@ -4,2 +7,2 @@', '--- sql', '+++ c', ' z', '-- ' })
assert(rows[3].old == 4 and rows[4].new == 7 and rows[5].old == 5 and rows[5].new == 8, vim.inspect(rows))

-- Staging takes exactly one path, whatever it is called.
for _, path in ipairs(ODD) do
  local count = #vim.split(index(), '\0')
  assert(apply('stage', 'untracked', path) == true, path)
  assert(#vim.split(index(), '\0') == count + 1, 'one path: ' .. path)
  assert(apply('unstage', 'staged', path) == true, path)
  assert(#vim.split(index(), '\0') == count, 'unstaged: ' .. path)
  assert(vim.uv.fs_lstat(repo .. '/' .. path), 'the file stays: ' .. path)
end
assert(index() == before)
assert(apply('stage', 'changes', 'gone.txt') == true and not index():find('gone.txt', 1, true), 'staged deletion')

-- Refusals leave the index alone.
before = index()
local function refuse(expected, ...)
  local ok, problem = apply(...)
  assert(not ok and problem:find(expected, 1, true), ('%s: %s'):format(expected, tostring(problem)))
  assert(index() == before, 'the index changed: ' .. expected)
end
refuse('conflict', 'stage', 'conflicts', 'merge.txt')
refuse('Git filter "evil=x"', 'stage', 'untracked', 'filtered.txt')
snapshot = assert(status())
write('src/app.lua', 'local one = 3\n')
git({ 'update-index', '--add', '--', 'src/app.lua' })
before = index()
refuse('meantime', 'stage', 'changes', 'src/app.lua', snapshot)
local buf = vim.fn.bufadd(repo .. '/unsaved.txt')
vim.fn.bufload(buf)
vim.api.nvim_buf_set_lines(buf, 0, -1, false, { 'typed' })
refuse('unsaved', 'stage', 'untracked', 'unsaved.txt')
assert(vim.bo[buf].modified)
vim.api.nvim_buf_delete(buf, { force = true })
write('.git/index.lock', '')
refuse('index.lock', 'stage', 'untracked', 'a.txt')
assert(vim.uv.fs_unlink(repo .. '/.git/index.lock'))

-- A path that became a folder is staged as a deletion, without the files below it.
write('thing', 'file\n')
assert(apply('stage', 'untracked', 'thing') == true)
assert(vim.uv.fs_unlink(repo .. '/thing'))
vim.fn.mkdir(repo .. '/thing')
write('thing/inner', 'inner\n')
assert(apply('stage', 'changes', 'thing') == true)
assert(not index():find('thing', 1, true), 'only the deletion is staged')

-- Entries with a recorded version. Status output is supplied, the index is real.
local run = client.run
local supplied
client.run = function(cwd, arguments, options, done)
  if arguments[1] == 'status' then
    return vim.schedule(function()
      done({ code = 0, stdout = supplied, stderr = '', truncated = false })
    end)
  end
  return run(cwd, arguments, options, done)
end
local new = vim.trim(git({ 'hash-object', '-w', '--stdin' }, 'new\n'))
git({ 'update-index', '--index-info' }, ('100755 %s\tmod.txt\n100644 %s\tto name\n'):format(new, new))
supplied = table.concat({
  '# branch.oid ' .. ours, '# branch.head (detached)', '# branch.ab +2 -3',
  ('1 MM N... 100644 100755 100755 %s %s mod.txt'):format(ours, new),
  ('2 R. N... 100644 100644 100644 %s %s R090 to name'):format(ours, new), 'from name', '',
}, '\0')
snapshot = assert(status())
assert(snapshot.branch == 'detached at ' .. ours:sub(1, 7) and snapshot.ahead == '2' and snapshot.behind == '3')
assert(#snapshot.entries.staged == 2 and #snapshot.entries.changes == 1)
assert(find(snapshot, 'staged', 'to name').original == 'from name' and find(snapshot, 'staged', 'mod.txt').partial)
assert(apply('unstage', 'staged', 'mod.txt') == true)
assert(index():find('100644 ' .. ours .. ' 0\tmod.txt', 1, true), 'the recorded version returns')
assert(apply('unstage', 'staged', 'to name') == true)
assert(index():find(ours .. ' 0\tfrom name', 1, true) and not index():find('to name', 1, true), 'rename')
supplied = supplied:sub(1, -5)
assert(repository.parse(supplied, true).truncated and #repository.parse(supplied, true).entries.staged == 1)
client.run = run
git({ 'update-index', '--force-remove', '--', 'mod.txt', 'from name' })

-- Problems are explained.
local outside = base .. '/outside'
vim.fn.mkdir(outside)
vim.env.GIT_CEILING_DIRECTORIES = base
local _, problem = status(outside)
assert(problem == 'This folder is not in a Git repository', problem)
vim.env.GIT_DIR = outside
assert(status().branch == '기능/main', 'an inherited repository is ignored')
vim.env.GIT_DIR = nil
local path = vim.env.PATH
vim.env.PATH = outside
_, problem = status()
vim.env.PATH = path
assert(problem == 'Git is not installed', problem)
assert(not vim.uv.fs_stat(trace), 'a configured program ran')

-- The view ---------------------------------------------------------------------
local long_path = '긴파일%{1}\t' .. ('경로'):rep(12) .. '.txt'
write(long_path, 'selected path\n')
git({ 'update-index', '--add', '--', 'src/app.lua' })
write('src/app.lua', 'local one = 4\nreturn one\n')
local child = vim.fn.jobstart({ nvim, '--clean', '--embed', '-n', '-i', 'NONE' }, { rpc = true, cwd = repo })
assert(child > 0)
vim.rpcrequest(child, 'nvim_ui_attach', 110, 30, { rgb = true })
local function lua(code, ...)
  return vim.rpcrequest(child, 'nvim_exec_lua', code, { ... })
end
local function screen()
  return lua([[
    vim.cmd.redraw()
    local lines = {}
    for row = 1, vim.o.lines do
      local cells = {}
      for column = 1, vim.o.columns do cells[column] = vim.fn.screenstring(row, column) end
      lines[row] = table.concat(cells)
    end
    return lines
  ]])
end
local function until_true(label, condition)
  local ok = vim.wait(5000, condition, 20)
  assert(ok, label .. '\n' .. table.concat(screen(), '\n') .. '\n' .. lua('return vim.fn.execute("messages")'))
end
local function shows(text)
  until_true('not shown: ' .. text, function()
    return table.concat(screen(), '\n'):find(text, 1, true) ~= nil
  end)
end
local function input(keys)
  vim.rpcrequest(child, 'nvim_input', keys)
end
local function click(label, skip)
  local place = lua([[
    local label, skip = ...
    vim.cmd.redraw()
    for row = 2, vim.o.lines do
      local line, columns = '', {}
      for column = 1, vim.o.columns do
        local cell = vim.fn.screenstring(row, column)
        for _ = 1, #cell do columns[#columns + 1] = column end
        line = line .. cell
      end
      local from = line:find(label, 1, true)
      if from then
        if skip == 0 then return { row - 1, columns[from] } end
        skip = skip - 1
      end
    end
  ]], label, skip or 0)
  assert(type(place) == 'table', label .. ' is not visible\n' .. table.concat(screen(), '\n'))
  vim.rpcrequest(child, 'nvim_input_mouse', 'left', 'press', '', 0, place[1], place[2])
  vim.rpcrequest(child, 'nvim_input_mouse', 'left', 'release', '', 0, place[1], place[2])
end
local function floats()
  return lua([[return #vim.tbl_filter(function(win)
    return vim.api.nvim_win_get_config(win).relative ~= ''
  end, vim.api.nvim_list_wins())]])
end
local function select(name)
  lua([[
    local name = ...
    for line, text in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
      if text:find(name, 1, true) then return vim.api.nvim_win_set_cursor(0, { line, 0 }) end
    end
    error('no line with ' .. name)
  ]], name)
  -- A key makes the editor report the moved cursor.
  input('<Ignore>')
end
lua([[
  vim.opt.runtimepath:prepend((...))
  vim.o.mousetime = 0
  require('tomori.core').setup()
  require('tomori.ui').setup()
  assert(not package.loaded['tomori.git.view'])
]], runtime)

lua([[require('tomori.ui.actions').open('View', 22)]])
click('Source Control')
shows('Staged Changes')
shows('Merge Conflicts')
shows('Branch: 기능/main')
shows('+ours')
select('app.lua')
shows('+local one = 3')
shows('Staged Diff')
if vim.env.TOMORI_TEST_SHOW then
  io.stderr:write(table.concat(screen(), '\n') .. '\n')
end

-- A click shows the change, and the button in the bar acts on it.
local previous = index()
click('긴파일%{1}^I')
shows('+selected path')
shows('긴파일%{1}^I' .. ('경로'):rep(7) .. '…')
click('+ Stage')
until_true('stage only the displayed path', function()
  local staged = index()
  local from, to = staged:find('\t' .. long_path .. '\0', 1, true)
  return from and staged:sub(1, from - 1):gsub('[^%z]+$', '') .. staged:sub(to + 1) == previous
end)
shows('긴파일%{1}^I경로경로경로경로… A')
click('¶ a.txt')
shows('+decoy')
click('+ Stage')
until_true('stage button', function() return index():find('\ta.txt', 1, true) ~= nil end)
-- The index changes before the list is refreshed.
until_true('staged row', function() return table.concat(screen(), '\n'):find('  ¶ a%.txt%s+A') ~= nil end)
until_true('list follows', function()
  return lua([[return package.loaded['tomori.git.view'] and vim.bo.filetype]]) == 'tomori-git-list'
end)
select('  ¶ a.txt')
shows('− Unstage')
shows('+decoy')
input('u')
until_true('unstage key', function() return not index():find('\ta.txt', 1, true) end)
until_true('untracked row', function() return table.concat(screen(), '\n'):find('  ¶ a%.txt%s+U') ~= nil end)

-- Staged text that differs from the file needs a second key press.
select('app.lua')
shows('+local one = 3')
input('u')
shows('staged version')
assert(index():find('src/app.lua', 1, true))

-- The diff can be browsed, and opening a file continues on the same line.
input('<CR>')
until_true('diff focus', function() return lua('return vim.bo.filetype') == 'tomori-git-diff' end)
input('<Esc>')
until_true('back', function() return lua('return vim.bo.filetype') == 'tomori-git-list' end)
click('Staged Changes')
shows('▸ Staged Changes')
click('Staged Changes')
shows('▾ Staged Changes')
select('한글')
shows('+odd')
input('o')
until_true('open', function()
  return lua('return vim.api.nvim_buf_get_name(0)') == vim.uv.fs_realpath(repo) .. '/한글 파일.md'
end)
assert(floats() == 0)

-- Every size fits, and a narrow screen switches between the panes.
input(' gs')
shows('Untracked')
for _, size in ipairs({ { 76, 24 }, { 60, 20 }, { 40, 12 }, { 20, 7 }, { 12, 5 } }) do
  vim.rpcrequest(child, 'nvim_ui_try_resize', size[1], size[2])
  until_true('fits ' .. size[1], function()
    return lua([[
      if vim.o.columns ~= ... then return false end
      local count = 0
      for _, win in ipairs(vim.api.nvim_list_wins()) do
        local config = vim.api.nvim_win_get_config(win)
        if config.relative ~= '' then
          count = count + 1
          if config.col + config.width + 2 > vim.o.columns then return false end
        end
        if vim.bo[vim.api.nvim_win_get_buf(win)].filetype == 'tomori-git-list' then
          for _, text in ipairs(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, -1, false)) do
            if vim.o.columns >= 20 and vim.fn.strdisplaywidth(text) > config.width then return false end
          end
        end
      end
      return count == (vim.o.columns >= 76 and 2 or 1)
    ]], size[1])
  end)
end
vim.rpcrequest(child, 'nvim_ui_try_resize', 50, 16)
until_true('resized', function() return lua('return vim.o.columns') == 50 end)
click('app.lua')
shows('‹ Back')
shows('+local one = 3')
click('‹ Back')
shows('Merge Conflicts')
input('q')
until_true('closed', function() return floats() == 0 end)

-- Closing at once drops the pending answer, and other windows take over cleanly.
lua([[vim.cmd.TomoriGit(); vim.api.nvim_win_close(0, true)]])
until_true('window closed', function() return floats() == 0 end)
lua([[vim.cmd.TomoriGit(); vim.cmd.tabnew()]])
until_true('left', function() return floats() == 0 end)
assert(lua('return vim.fn.tabpagenr()') == 2)
lua('vim.cmd.tabclose()')

lua([[vim.env.GIT_CEILING_DIRECTORIES = ...; vim.cmd.enew(); vim.cmd.cd((...) .. '/outside')]], base)
lua('vim.cmd.TomoriGit()')
shows('This folder is not in a')
input('soq')
until_true('closed', function() return floats() == 0 end)
assert(lua([[return vim.fn.execute('messages')]]):find('Error', 1, true) == nil, lua([[return vim.fn.execute('messages')]]))
assert(not vim.uv.fs_stat(trace), 'a configured program ran')
vim.fn.jobstop(child)
vim.fn.delete(base, 'rf')
