-- Describes installed plugins from files alone. It starts no process and never
-- calls vim.pack, whose first call may download, repair or delete plugins.
local state = require('tomori.packages.state')
local uv = vim.uv

local M = {}

local MAX_LOCK_BYTES = 4 * 1024 * 1024

function M.lock_path()
  return vim.fs.joinpath(vim.fn.stdpath('config'), 'nvim-pack-lock.json')
end

-- Returns the lockfile's plugin map, plus a problem if it cannot be trusted.
local function read_lock()
  local raw, err = state.read_file(M.lock_path(), MAX_LOCK_BYTES)
  if not raw then
    return {}, err and 'nvim-pack-lock.json cannot be read: ' .. err or nil
  end
  local ok, data = pcall(vim.json.decode, raw)
  if not ok or type(data) ~= 'table' or type(data.plugins) ~= 'table' then
    return {}, 'nvim-pack-lock.json is not a valid lockfile'
  end
  return data.plugins
end

-- vim.pack passes these fields to Git as arguments, so a leading dash is refused.
local function is_valid_lock(data)
  return type(data) == 'table'
    and type(data.src) == 'string'
    and data.src:match('^[^-]') ~= nil
    and type(data.rev) == 'string'
    and #data.rev >= 40
    and data.rev:match('^%x+$') ~= nil
    and (data.version == nil or (type(data.version) == 'string' and not data.version:match("^'?%-")))
end

-- vim.pack checks out a detached commit, so HEAD normally holds a plain hash.
local function read_head(path)
  local head = state.read_file(vim.fs.joinpath(path, '.git', 'HEAD'), 4096)
  return head and head:match('^(%x+)%s*$')
end

local function runtime_directories()
  local result = {}
  for _, path in ipairs(vim.api.nvim_list_runtime_paths()) do
    result[uv.fs_realpath(path) or path] = true
  end
  return result
end

---@class tomori.packages.Item
---@field name string
---@field path string
---@field status 'installed'|'missing'|'untracked'|'invalid'
---@field source? string
---@field version? string Requested version; nil follows the default branch.
---@field locked? string Commit recorded in the lockfile.
---@field head? string Commit checked out on disk.
---@field enabled boolean Loads at startup.
---@field loaded boolean Active in this session.

---List plugins known from the lockfile or found on disk.
---@return { items: tomori.packages.Item[], problem: string?, state_problem: string? }
function M.scan()
  local locks, problem = read_lock()
  local enabled, state_problem = state.load()
  local directory = state.plugin_directory()
  local on_disk, names = {}, {}
  for name, file_type in vim.fs.dir(directory) do
    on_disk[name] = file_type
    names[name] = true
  end
  for name in pairs(locks) do
    names[tostring(name)] = true
  end

  local active = runtime_directories()
  local items = {}
  for name in vim.spairs(names) do
    local lock = locks[name]
    local locked = is_valid_lock(lock)
    local path = vim.fs.joinpath(directory, name)
    local item = { name = name, path = path, enabled = enabled[name] or false, loaded = false }
    if not state.is_valid_name(name) or (on_disk[name] and on_disk[name] ~= 'directory') then
      item.status = 'invalid'
    elseif on_disk[name] then
      item.status = locked and 'installed' or 'untracked'
      item.head = read_head(path)
      item.loaded = active[uv.fs_realpath(path)] or false
    else
      item.status = locked and 'missing' or 'invalid'
    end
    if locked then
      item.source, item.locked = lock.src, lock.rev
      item.version = lock.version and (lock.version:match("^'(.+)'$") or lock.version)
    end
    items[#items + 1] = item
  end
  return { items = items, problem = problem, state_problem = state_problem }
end

---Explain why calling vim.pack now could change something the user did not ask for.
---Missing plugins block every operation except restoring them.
---@return string?
function M.blocker(scan, allow_missing)
  if scan.problem then
    return scan.problem .. '. Repair or move the file first.'
  end
  for _, item in ipairs(scan.items) do
    local name = vim.fn.strtrans(item.name)
    if item.status == 'invalid' then
      return ('"%s" is not a plugin directory with a valid lock entry. Neovim could delete it. '):format(name)
        .. 'Move it or correct nvim-pack-lock.json first.'
    elseif item.status == 'untracked' then
      return ('"%s" has no valid lock entry. Move its directory away first: %s'):format(
        name,
        vim.fn.strtrans(item.path)
      )
    elseif item.status == 'missing' and not allow_missing then
      return ('"%s" is locked but not installed. Press R to restore it, or remove its lock entry.'):format(name)
    end
  end
end

return M
