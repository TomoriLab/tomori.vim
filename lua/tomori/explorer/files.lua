-- File operations inside one project. Every function returns a result, or nil
-- plus a message. Nothing here deletes user data or overwrites an entry.
local M = {}

local buffers = require('tomori.explorer.buffers')
local paths = require('tomori.explorer.paths')
local rename = require('tomori.explorer.rename')
local trash = require('tomori.explorer.trash')
local uv = vim.uv

local function occupied(path)
  if uv.fs_lstat(path) then
    return 'already exists: ' .. paths.display(path)
  end
  return buffers.unsaved(path)
end

---Create missing parent directories one by one, never through a link.
---@return string[]? created
---@return string? error
local function make_parents(root, relative)
  local created, current = {}, ''
  for part in relative:gmatch('[^/]+') do
    current = paths.join(current, part)
    local path = paths.absolute(root, current)
    if not uv.fs_lstat(path) then
      local ok, err = uv.fs_mkdir(path, 511)
      if not ok then
        M.remove_empty(created)
        return nil, err
      end
      created[#created + 1] = path
    end
    local ok, err = paths.check_directory(root, current)
    if not ok then
      M.remove_empty(created)
      return nil, err
    end
  end
  return created
end

---Undo make_parents. rmdir fails on a directory that has gained content.
function M.remove_empty(created)
  for index = #created, 1, -1 do
    uv.fs_rmdir(created[index])
  end
end

---Create a file or folder and its missing parents.
---@param kind 'file'|'directory'
function M.create(root, relative, kind)
  local ok, err = paths.check_directory(root, '')
  if not ok then
    return nil, err
  end
  local path = paths.absolute(root, relative)
  err = occupied(path)
  if err then
    return nil, err
  end
  local created
  created, err = make_parents(root, paths.parent(relative))
  if not created then
    return nil, err
  end
  if kind == 'directory' then
    ok, err = uv.fs_mkdir(path, 511)
  else
    -- Exclusive creation also refuses a file that appeared in the meantime.
    ok, err = uv.fs_open(path, 'wx', 438)
    if ok then
      uv.fs_close(ok)
    end
  end
  if not ok then
    M.remove_empty(created)
    return nil, err
  end
  -- A buffer opened before the file existed would refuse to save over it.
  buffers.discard(path)
  return relative
end

---Check that an entry is still the one the user selected.
local function check_source(root, relative, identity)
  if relative == '' then
    return nil, 'the project folder itself cannot be changed here'
  end
  local ok, err = paths.check_directory(root, paths.parent(relative))
  if not ok then
    return nil, err
  end
  local path = paths.absolute(root, relative)
  local current
  current, err = paths.identity(path)
  if not current then
    return nil, err
  end
  if current ~= identity then
    return nil, 'changed on disk, refresh and retry: ' .. paths.display(path)
  end
  err = buffers.unsaved(path)
  if err then
    return nil, err
  end
  return path
end

---Rename or move an entry within the project.
---@param identity string Result of paths.identity when the entry was selected.
---@return string? relative
---@return string? error
---@return string? warning
function M.move(root, relative, destination, identity)
  if destination == relative then
    return relative
  end
  if paths.below(relative, destination) then
    return nil, 'a folder cannot be moved into itself'
  end
  local to = paths.absolute(root, destination)
  local from, err
  -- Closing buffers runs autocommands that can change anything on disk or in
  -- other buffers, so every check is repeated afterwards.
  for pass = 1, 2 do
    from, err = check_source(root, relative, identity)
    err = err or occupied(to)
    if err then
      return nil, err
    end
    if pass == 1 then
      buffers.discard(to)
    end
  end
  local created
  created, err = make_parents(root, paths.parent(destination))
  if not created then
    return nil, err
  end
  local follow = buffers.prepare_move(from)
  local ok
  ok, err = rename.exclusive(from, to)
  if not ok then
    M.remove_empty(created)
    return nil, err
  end
  return destination, nil, follow(to)
end

---Move an entry to the desktop trash.
---@return table? entry Pass to M.restore to undo.
---@return string? error
function M.trash(root, relative, identity)
  local path, err = check_source(root, relative, identity)
  if not path then
    return nil, err
  end
  local entry
  entry, err = trash.put(path)
  if not entry then
    return nil, err
  end
  buffers.discard(path)
  entry.root, entry.relative, entry.identity = root, relative, identity
  return entry
end

---Move a trashed entry back to its original place.
function M.restore(entry)
  local path = paths.absolute(entry.root, entry.relative)
  local ok, err
  -- The checks are repeated for the same reason as in M.move.
  for pass = 1, 2 do
    ok, err = paths.check_directory(entry.root, paths.parent(entry.relative))
    err = not ok and err or occupied(path)
    if err then
      return nil, err
    end
    if paths.identity(entry.file) ~= entry.identity then
      return nil, 'no longer in the trash: ' .. paths.display(entry.relative)
    end
    if pass == 1 then
      buffers.discard(path)
    end
  end
  ok, err = rename.exclusive(entry.file, path)
  if not ok then
    return nil, err
  end
  uv.fs_unlink(entry.info)
  return entry.relative
end

return M
