-- Remembers which plugins load at startup, in plugins.json. A file this module
-- cannot fully represent loads nothing and is never overwritten.
local uv = vim.uv

local M = {}

local VERSION = 1
local MAX_BYTES = 64 * 1024

function M.path()
  return vim.fs.joinpath(vim.fn.stdpath('config'), 'plugins.json')
end

---The directory where vim.pack keeps plugins.
function M.plugin_directory()
  return vim.fs.joinpath(vim.fn.stdpath('data'), 'site', 'pack', 'core', 'opt')
end

---:packadd expands wildcards and vim.pack joins names to paths that it may delete,
---so only plain directory names are accepted.
function M.is_valid_name(name)
  return type(name) == 'string' and #name <= 100 and name:match('^[%w_][%w._+-]*$') ~= nil
end

---Read a small regular file. A missing file returns nil, nil.
function M.read_file(path, limit)
  local fd, message, code = uv.fs_open(path, 'r', 0)
  if not fd then
    if code == 'ENOENT' then
      return nil, nil
    end
    return nil, message
  end
  local stat = uv.fs_fstat(fd)
  local content, err
  if not stat or stat.type ~= 'file' then
    err = 'not a regular file'
  elseif stat.size > limit then
    err = 'file is too large'
  else
    content, err = uv.fs_read(fd, limit + 1, 0)
  end
  uv.fs_close(fd)
  return content, err
end

local function parse(raw)
  local ok, data = pcall(vim.json.decode, raw)
  if not ok or type(data) ~= 'table' or data.version ~= VERSION then
    return nil, ('it is not a version %d JSON object'):format(VERSION)
  end
  for key in pairs(data) do
    if key ~= 'version' and key ~= 'enabled' then
      return nil, 'it contains an unsupported key'
    end
  end
  if type(data.enabled) ~= 'table' or not vim.islist(data.enabled) then
    return nil, '"enabled" is not a list'
  end
  local enabled = {}
  for _, name in ipairs(data.enabled) do
    if not M.is_valid_name(name) then
      return nil, 'it contains an invalid plugin name'
    end
    enabled[name] = true
  end
  return enabled
end

---Return the set of enabled names, plus a problem that prevents saving, if any.
function M.load()
  local raw, err = M.read_file(M.path(), MAX_BYTES)
  if not raw then
    return {}, err and 'plugins.json cannot be read: ' .. err or nil
  end
  local enabled
  enabled, err = parse(raw)
  if not enabled then
    return {}, 'plugins.json is not usable: ' .. err
  end
  return enabled
end

local function write(path, content, mode)
  local fd, temporary = uv.fs_mkstemp(path .. '.XXXXXX')
  if not fd then
    return nil, temporary
  end
  local written, err = uv.fs_write(fd, content, 0)
  local ok = written == #content
  if ok then
    ok, err = uv.fs_fchmod(fd, mode)
  end
  if ok then
    ok, err = uv.fs_fsync(fd)
  end
  uv.fs_close(fd)
  if ok then
    ok, err = uv.fs_rename(temporary, path)
  end
  if not ok then
    uv.fs_unlink(temporary)
    return nil, err or 'short write'
  end
  return true
end

---Persist one choice. The file is reread so that choices made by another running
---editor are kept. Returns true, or nil plus a message.
function M.set_enabled(name, value)
  if not M.is_valid_name(name) then
    return nil, 'This plugin name is not supported: ' .. vim.fn.strtrans(tostring(name))
  end
  local enabled, problem = M.load()
  if problem then
    return nil, problem
  end
  if (enabled[name] or false) == value then
    return true
  end
  enabled[name] = value or nil

  local path = M.path()
  local stat = uv.fs_lstat(path)
  if stat and stat.type == 'link' then
    return nil, 'plugins.json is a symbolic link; edit its target instead'
  end
  if stat and not uv.fs_access(path, 'W') then
    return nil, 'plugins.json is read-only'
  end
  local made, result = pcall(vim.fn.mkdir, vim.fs.dirname(path), 'p', tonumber('700', 8))
  if not made or result == 0 then
    return nil, 'cannot create the config directory'
  end

  local names = vim.tbl_keys(enabled)
  table.sort(names)
  for index, item in ipairs(names) do
    names[index] = vim.json.encode(item)
  end
  local content = ('{\n  "version": %d,\n  "enabled": [%s]\n}\n'):format(VERSION, table.concat(names, ', '))
  local mode = stat and bit.band(stat.mode, tonumber('777', 8)) or tonumber('600', 8)
  local ok, err = write(path, content, mode)
  if not ok then
    return nil, 'cannot write plugins.json: ' .. tostring(err)
  end
  return true
end

---Add enabled plugins to the runtime path. Neovim sources them after init.lua.
---Returns a list of problems to report.
function M.load_enabled()
  local enabled, problem = M.load()
  local problems = { problem and problem .. '. No plugins were loaded.' or nil }
  local directory = M.plugin_directory()
  for name in vim.spairs(enabled) do
    local stat = uv.fs_lstat(vim.fs.joinpath(directory, name))
    if not stat or stat.type ~= 'directory' then
      problems[#problems + 1] = ('Plugin "%s" is enabled but not installed. See :TomoriPlugins.'):format(name)
    else
      local ok, err = pcall(vim.cmd.packadd, { name, bang = true, magic = { file = false } })
      if not ok then
        problems[#problems + 1] = ('Plugin "%s" did not load: %s'):format(name, err)
      end
    end
  end
  return problems
end

return M
