-- Minimal writer for the freedesktop.org Trash specification 1.0, so removed
-- files can also be restored from a desktop file manager.
local M = {}

local paths = require('tomori.explorer.paths')
local rename = require('tomori.explorer.rename')
local uv = vim.uv

-- Leaves room for a counter and ".trashinfo" within the 255 byte name limit.
local MAX_NAME = 200

local function data_home()
  local configured = vim.env.XDG_DATA_HOME
  if configured and vim.startswith(configured, '/') then
    return configured
  end
  return vim.env.HOME and vim.startswith(vim.env.HOME, '/') and paths.join(vim.env.HOME, '.local/share') or nil
end

---Create a private directory, or verify that an existing one is safe to use.
local function ensure(path, allow_link)
  uv.fs_mkdir(path, 448)
  local stat, err = (allow_link and uv.fs_stat or uv.fs_lstat)(path)
  if not stat then
    return nil, err
  end
  if stat.type ~= 'directory' or stat.uid ~= uv.getuid() then
    return nil, 'unsafe trash directory: ' .. paths.display(path)
  end
  return stat
end

---Find the root of the file system that holds a path.
local function mount_point(path, device)
  local current = vim.fs.dirname(path)
  while current ~= '/' do
    local parent = vim.fs.dirname(current)
    local stat = uv.fs_lstat(parent)
    if not stat or stat.dev ~= device then
      break
    end
    current = parent
  end
  return current
end

---Choose a trash directory on the same file system, because a rename across
---file systems would need a copy followed by a permanent delete.
---@return string? directory
---@return string? stored Path to record in the info file.
local function locate(path)
  local stat, err = uv.fs_lstat(vim.fs.dirname(path))
  if not stat then
    return nil, err
  end
  local home = data_home()
  if home and vim.fn.isdirectory(home) == 0 then
    pcall(vim.fn.mkdir, home, 'p', 448)
  end
  if home then
    local directory = paths.join(home, 'Trash')
    local own = ensure(directory, true)
    if own and own.dev == stat.dev then
      return directory, path
    end
  end
  local top = mount_point(path, stat.dev)
  local directory = paths.join(top, '.Trash-' .. uv.getuid())
  local ok
  ok, err = ensure(directory, false)
  if not ok then
    return nil, err
  end
  return directory, paths.below(top, path)
end

---Reserve a unique name by creating its info file exclusively.
local function reserve(directory, name, content)
  if #name > MAX_NAME then
    -- The offset is zero or negative and avoids splitting a UTF-8 character.
    name = name:sub(1, MAX_NAME + vim.str_utf_start(name, MAX_NAME + 1))
  end
  for counter = 1, 10000 do
    local candidate = counter == 1 and name or name .. '.' .. counter
    local file = directory .. '/files/' .. candidate
    local info = directory .. '/info/' .. candidate .. '.trashinfo'
    if not uv.fs_lstat(file) then
      local fd, err, code = uv.fs_open(info, 'wx', 384)
      if fd then
        local written, write_error = uv.fs_write(fd, content)
        uv.fs_close(fd)
        if written ~= #content then
          uv.fs_unlink(info)
          return nil, write_error or 'cannot write the trash record'
        end
        return { file = file, info = info }
      elseif code ~= 'EEXIST' then
        return nil, err
      end
    end
  end
  return nil, 'too many trashed entries share this name'
end

---Move a path to the trash without ever deleting it.
---@return { file: string, info: string }? entry
---@return string? error
function M.put(path)
  local directory, stored = locate(path)
  if not directory then
    return nil, 'no usable trash on this file system, nothing was removed: ' .. tostring(stored)
  end
  if paths.below(path, directory) or paths.below(directory, path) then
    return nil, 'the trash itself cannot be moved to the trash'
  end
  for _, name in ipairs({ 'files', 'info' }) do
    local ok, err = ensure(directory .. '/' .. name, false)
    if not ok then
      return nil, err
    end
  end
  local encoded = stored:gsub('[^%w%-%._~/]', function(byte)
    return ('%%%02X'):format(byte:byte())
  end)
  local content = ('[Trash Info]\nPath=%s\nDeletionDate=%s\n'):format(encoded, os.date('%Y-%m-%dT%H:%M:%S'))
  local entry, err = reserve(directory, paths.name(path), content)
  if not entry then
    return nil, err
  end
  local ok
  ok, err = rename.exclusive(path, entry.file)
  if not ok then
    uv.fs_unlink(entry.info)
    return nil, 'nothing was removed: ' .. tostring(err)
  end
  return entry
end

return M
