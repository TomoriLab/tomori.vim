-- Reads the state of one local repository and changes the index entry of one path.
local M = {}

local client = require('tomori.git.client')

M.MAX_ENTRIES = 2000
local STATUS_LIMIT = 4 * 1024 * 1024
local DIFF_LIMIT = 512 * 1024

---Start a sequence of Git commands. Cancelling it only drops the answers, so a
---command that writes the index always finishes.
---@param body fun(run: fun(cwd: string, arguments: string[], options?: table): table): any, string?
---@param done fun(result: any, problem: string?)
local function start(body, done)
  local task = { cancelled = false }
  local thread
  local function step(...)
    if task.cancelled then
      return
    end
    local ok, result, problem = coroutine.resume(thread, ...)
    if not ok then
      done(nil, tostring(result))
    elseif coroutine.status(thread) == 'dead' then
      done(result, problem)
    end
  end
  thread = coroutine.create(function()
    return body(function(cwd, arguments, options)
      client.run(cwd, arguments, options or {}, step)
      return coroutine.yield()
    end)
  end)
  function task.cancel()
    task.cancelled = true
  end
  step()
  return task
end

local function problem_of(result)
  if result.failure then
    return result.failure
  end
  if result.stderr:find('not a git repository', 1, true) then
    return 'This folder is not in a Git repository'
  elseif result.stderr:find('must be run in a work tree', 1, true) then
    return 'This repository has no working tree'
  end
  local text = vim.trim(result.stderr:gsub('^fatal: ', ''):gsub('^error: ', ''))
  return text ~= '' and text:sub(1, 500) or ('Git failed with exit code %d'):format(result.code)
end

---Return settings that turn off every configured clean, smudge and process filter.
local function without_filters(run, cwd)
  local result = run(cwd, { 'config', '--null', '--name-only', '--get-regexp', '^filter\\.' })
  -- Exit code 1 means that no filter is configured.
  if result.code > 1 or result.code < 0 or result.truncated then
    return nil, result.truncated and 'the Git configuration is too large' or problem_of(result)
  end
  local config, seen = {}, {}
  for key in result.stdout:gmatch('[^%z]+') do
    local driver = key:match('^filter%.(.*)%.[^.]+$')
    if driver and not seen[driver] then
      seen[driver] = true
      for name, value in pairs({ clean = '', smudge = '', process = '', required = 'false' }) do
        config[#config + 1] = { ('filter.%s.%s'):format(driver, name), value }
      end
    end
  end
  return config
end

---Split a record into its leading fields and the remaining path.
local function fields(record, count)
  local result, from = {}, 1
  for index = 1, count do
    local space = record:find(' ', from, true)
    if not space then
      return nil
    end
    result[index] = record:sub(from, space - 1)
    from = space + 1
  end
  result[count + 1] = record:sub(from)
  return result
end

---Parse the output of git status --porcelain=v2 --branch -z.
function M.parse(output, truncated)
  local snapshot = {
    branch = '',
    entries = { conflicts = {}, staged = {}, changes = {}, untracked = {} },
    total = 0,
    truncated = truncated or false,
  }
  local records = vim.split(output, '\0', { plain = true })
  -- The last piece is empty, or incomplete when the output was cut.
  records[#records] = nil
  local function add(section, entry)
    if snapshot.total >= M.MAX_ENTRIES then
      snapshot.truncated = true
      return
    end
    entry.section = section
    snapshot.total = snapshot.total + 1
    table.insert(snapshot.entries[section], entry)
  end

  local index = 1
  while index <= #records do
    local record = records[index]
    local kind = record:sub(1, 1)
    if kind == '#' then
      local name, value = record:match('^# branch%.(%S+) (.*)$')
      if name == 'head' then
        snapshot.branch = value
      elseif name == 'oid' then
        snapshot.oid = value
      elseif name == 'ab' then
        snapshot.ahead, snapshot.behind = value:match('^%+(%d+) %-(%d+)$')
      end
    elseif kind == '?' then
      add('untracked', { path = record:sub(3), status = 'U', raw = record })
    elseif kind == 'u' then
      local part = fields(record, 10)
      if part then
        add('conflicts', { path = part[11], status = part[2], raw = record })
      end
    elseif kind == '1' or kind == '2' then
      local renamed = kind == '2'
      local part = fields(record, renamed and 9 or 8)
      local original
      if renamed then
        index = index + 1
        original = records[index]
      end
      if part and (original or not renamed) then
        local x, y = part[2]:sub(1, 1), part[2]:sub(2, 2)
        local from_index = x == 'R' or x == 'C'
        local common = {
          path = part[#part],
          raw = record .. '\0' .. (original or ''),
          -- Unstaging restores exactly this version.
          head_mode = part[4],
          head_object = part[7],
          partial = x ~= '.' and y ~= '.',
        }
        if x ~= '.' then
          add('staged', vim.tbl_extend('force', common, { status = x, original = from_index and original or nil }))
        end
        if y ~= '.' then
          add('changes', vim.tbl_extend('force', common, {
            status = y,
            original = not from_index and original or nil,
          }))
        end
      end
    end
    index = index + 1
  end
  if snapshot.oid then
    snapshot.unborn = snapshot.oid == '(initial)'
    if snapshot.branch == '(detached)' then
      snapshot.branch = 'detached at ' .. snapshot.oid:sub(1, 7)
    end
  end
  return snapshot
end

local function read_status(run, directory)
  local top = run(directory, { 'rev-parse', '--show-toplevel' })
  if top.code ~= 0 then
    return nil, problem_of(top)
  end
  local root = top.stdout:gsub('\n$', '')
  if root == '' then
    return nil, 'This repository has no working tree'
  end
  local config, problem = without_filters(run, root)
  if not config then
    return nil, problem
  end
  -- Changes inside a submodule belong to that repository and its own settings.
  local result = run(root, {
    'status', '--porcelain=v2', '--branch', '-z', '--untracked-files=all', '--find-renames',
    '--ignore-submodules=dirty',
  }, { config = config, limit = STATUS_LIMIT })
  if result.code ~= 0 then
    return nil, problem_of(result)
  end
  local snapshot = M.parse(result.stdout, result.truncated)
  snapshot.root, snapshot.config = root, config
  return snapshot
end

---Read the branch and every changed path.
function M.status(directory, done)
  return start(function(run)
    return read_status(run, directory)
  end, done)
end

-- An untracked file has no recorded version, so its content is the whole change.
local function untracked(root, path)
  local full = root .. '/' .. path
  if path:sub(-1) == '/' then
    return { note = 'This folder is another Git repository.' }
  end
  local stat = vim.uv.fs_lstat(full)
  if not stat then
    return nil, 'the file no longer exists'
  end
  local content
  if stat.type == 'link' then
    content = vim.uv.fs_readlink(full)
  elseif stat.type == 'file' then
    local file, problem = vim.uv.fs_open(full, 'r', 0)
    if not file then
      return nil, 'cannot read the file: ' .. tostring(problem)
    end
    content, problem = vim.uv.fs_read(file, DIFF_LIMIT + 1, 0)
    vim.uv.fs_close(file)
    if not content then
      return nil, 'cannot read the file: ' .. tostring(problem)
    end
  else
    return { note = 'This is not a regular file.' }
  end
  if content:find('\0', 1, true) then
    return { note = 'Binary file, not shown.' }
  elseif content == '' then
    return { note = 'Empty file.' }
  end
  local truncated = #content > DIFF_LIMIT
  content = content:sub(1, DIFF_LIMIT)
  local complete = truncated or content:sub(-1) == '\n'
  local lines = vim.split((content:gsub('\n$', '')), '\n', { plain = true })
  for index, line in ipairs(lines) do
    lines[index] = '+' .. line
  end
  table.insert(lines, 1, ('@@ -0,0 +1,%d @@ %s'):format(#lines, stat.type == 'link' and 'new link' or 'new file'))
  if not complete then
    lines[#lines + 1] = '\\ No newline at end of file'
  end
  return { lines = lines, truncated = truncated }
end

---Read the change of one entry.
---@param done fun(change: { lines?: string[], note?: string, truncated?: boolean }?, problem: string?)
function M.diff(snapshot, entry, done)
  return start(function(run)
    if entry.section == 'untracked' then
      return untracked(snapshot.root, entry.path)
    end
    local config, problem = without_filters(run, snapshot.root)
    if not config then
      return nil, problem
    end
    local arguments = {
      'diff', '--no-ext-diff', '--no-textconv', '--no-color', '--no-relative', '--find-renames', '--unified=3',
      '--src-prefix=a/', '--dst-prefix=b/', '--submodule=short', '--ignore-submodules=dirty',
    }
    if entry.section == 'staged' then
      arguments[#arguments + 1] = '--cached'
    end
    vim.list_extend(arguments, { '--', entry.path, entry.original })
    local result = run(snapshot.root, arguments, { config = config, limit = DIFF_LIMIT })
    if result.code ~= 0 then
      return nil, problem_of(result)
    elseif result.stdout == '' then
      return { note = 'No text changes.' }
    end
    local text = result.stdout:gsub('\n$', '')
    return { lines = vim.split(text, '\n', { plain = true }), truncated = result.truncated }
  end, done)
end

---Return the current form of an entry, unless it changed since it was displayed.
local function confirm_current(run, snapshot, entry)
  local fresh, problem = read_status(run, snapshot.root)
  if not fresh then
    return nil, problem
  elseif fresh.truncated then
    return nil, 'there are too many changes to do this safely here'
  end
  for _, candidate in ipairs(fresh.entries[entry.section]) do
    if candidate.path == entry.path then
      if fresh.root == snapshot.root and candidate.raw == entry.raw then
        return fresh
      end
      break
    end
  end
  return nil, 'the file changed in the meantime. Check it again'
end

---Record the working tree version of one entry in the index.
function M.stage(snapshot, entry, done)
  return start(function(run)
    if entry.section == 'conflicts' then
      return nil, 'resolve this conflict and stage it with Git in the terminal'
    elseif entry.section == 'staged' then
      return nil, 'this change is already staged'
    elseif entry.path:sub(-1) == '/' then
      return nil, 'this folder is another Git repository'
    end
    local fresh, problem = confirm_current(run, snapshot, entry)
    if not fresh then
      return nil, problem
    end
    -- Without its filter, for example Git LFS, the wrong content would be recorded.
    local attribute = run(fresh.root, { 'check-attr', '-z', 'filter', '--', entry.path })
    local value = vim.split(attribute.stdout, '\0', { plain = true })[3]
    if attribute.code ~= 0 or not value then
      return nil, problem_of(attribute)
    elseif not vim.list_contains({ 'unspecified', 'unset', 'set', '' }, value) then
      return nil, ('this file uses the Git filter "%s". Stage it with Git in the terminal'):format(value)
    end
    problem = require('tomori.explorer.buffers').unsaved(fresh.root .. '/' .. entry.path)
    if problem then
      return nil, problem
    end
    -- Unlike git add, this never includes other files below a path that became a folder.
    local result = run(fresh.root, { 'update-index', '--add', '--remove', '--', entry.path, entry.original }, {
      config = fresh.config,
      timeout = 120000,
    })
    if result.code ~= 0 then
      return nil, problem_of(result)
    end
    return true
  end, done)
end

---Restore the index entry of one path to the last commit. Files stay untouched.
function M.unstage(snapshot, entry, done)
  return start(function(run)
    if entry.section ~= 'staged' then
      return nil, 'this change is not staged'
    end
    local fresh, problem = confirm_current(run, snapshot, entry)
    if not fresh then
      return nil, problem
    end
    local restored = entry.status == 'R' and entry.original or entry.path
    for _, other in ipairs(fresh.entries.staged) do
      if vim.startswith(other.path, restored .. '/')
        or (other.status ~= 'D' and vim.startswith(restored, other.path .. '/'))
      then
        -- Git would drop the other entry to make room for this one.
        return nil, 'unstage this path first: ' .. vim.fn.strtrans(other.path)
      end
    end
    local absent = ('0 %s\t%s\0'):format(('0'):rep(#entry.head_object), entry.path)
    local recorded = ('%s %s\t%s\0'):format(entry.head_mode, entry.head_object, restored)
    local input
    if entry.status == 'R' then
      input = absent .. recorded
    elseif entry.status == 'A' or entry.status == 'C' then
      input = absent
    else
      input = recorded
    end
    local result = run(fresh.root, { 'update-index', '-z', '--index-info' }, {
      config = fresh.config,
      input = input,
      timeout = 120000,
    })
    if result.code ~= 0 then
      return nil, problem_of(result)
    end
    return true
  end, done)
end

return M
