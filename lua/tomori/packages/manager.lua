-- Runs vim.pack operations. Callers must obtain the user's confirmation first.
local inventory = require('tomori.packages.inventory')
local state = require('tomori.packages.state')

local M = {}

-- Plugins whose files changed after their code was loaded.
local outdated = {}
local busy = false

-- Git exports these to hooks and commit editors. Inherited, they would point the
-- plugin's Git commands at the repository being committed.
local INHERITED = {
  'GIT_DIR',
  'GIT_WORK_TREE',
  'GIT_INDEX_FILE',
  'GIT_COMMON_DIR',
  'GIT_OBJECT_DIRECTORY',
  'GIT_ALTERNATE_OBJECT_DIRECTORIES',
  'GIT_NAMESPACE',
  'GIT_PREFIX',
}

-- "user" allows a protocol for the chosen source but not for its submodules.
local PROTOCOLS = {
  { 'protocol.allow', 'never' },
  { 'protocol.https.allow', 'always' },
  { 'protocol.file.allow', 'user' },
  { 'protocol.ssh.allow', 'user' },
}

local function git_environment()
  -- A hidden terminal prompt would block the editor forever.
  local changes = { GIT_TERMINAL_PROMPT = '0' }
  for _, name in ipairs(INHERITED) do
    changes[name] = false
  end
  local count = tonumber(vim.env.GIT_CONFIG_COUNT) or 0
  for index, entry in ipairs(PROTOCOLS) do
    changes['GIT_CONFIG_KEY_' .. (count + index - 1)] = entry[1]
    changes['GIT_CONFIG_VALUE_' .. (count + index - 1)] = entry[2]
  end
  changes.GIT_CONFIG_COUNT = tostring(count + #PROTOCOLS)
  return changes
end

-- vim.pack copies the editor's environment, so it is changed only during a call.
local function guarded(action)
  if busy then
    return false, 'Another plugin operation is running.'
  end
  busy = true
  local original = {}
  for name, value in pairs(git_environment()) do
    original[name] = vim.env[name] or false
    vim.env[name] = value or nil
  end
  local ok, err = pcall(action)
  for name, value in pairs(original) do
    vim.env[name] = value or nil
  end
  busy = false
  return ok, err
end

local function short_error(err)
  -- Source positions inside Neovim do not help the user.
  local message = tostring(err):gsub('[^%s:]*%.lua:%d+:%s*', ''):gsub('^vim%.pack:%s*', '')
  return vim.trim(message)
end

-- vim.pack keeps the lockfile in memory and rewrites all of it. Writing would
-- drop changes that another running editor made in the meantime.
local function check_memory()
  local on_disk, count = {}, 0
  for _, item in ipairs(inventory.scan().items) do
    if item.locked then
      on_disk[item.name] = item.locked
      count = count + 1
    end
  end
  for _, plugin in ipairs(vim.pack.get(nil, { info = false })) do
    if on_disk[plugin.spec.name] ~= plugin.rev then
      count = -1
      break
    end
    count = count - 1
  end
  if count ~= 0 then
    error('nvim-pack-lock.json changed outside this session. Restart Tomori and try again.', 0)
  end
end

-- Runs an action once nothing on disk could make vim.pack act on other plugins.
local function run(action)
  local blocker = inventory.blocker(inventory.scan())
  if blocker then
    return nil, blocker
  end
  local ok, err = guarded(function()
    check_memory()
    action()
  end)
  if not ok then
    return nil, short_error(err)
  end
  return true
end

local function find(name)
  for _, item in ipairs(inventory.scan().items) do
    if item.name == name then
      return item
    end
  end
end

vim.api.nvim_create_autocmd('PackChanged', {
  group = vim.api.nvim_create_augroup('TomoriPackages', { clear = true }),
  callback = function(event)
    local name = event.data.spec.name
    local item = find(name)
    outdated[name] = item ~= nil and item.loaded or nil
  end,
})

---Whether a loaded plugin needs a restart to run its updated files.
function M.is_outdated(name)
  return outdated[name] or false
end

---Download a plugin without running any of its code. It stays disabled.
function M.install(spec)
  local existing = find(spec.name)
  if existing then
    return nil, ('A plugin named "%s" already exists.'):format(spec.name)
  end
  -- A leftover choice for a removed plugin must not enable a different one.
  local saved, save_error = state.set_enabled(spec.name, false)
  if not saved then
    return nil, save_error
  end
  local ok, err = run(function()
    vim.pack.add({ spec }, { confirm = false, load = function() end })
  end)
  if not ok then
    return nil, 'Not installed: ' .. err
  end
  return true
end

---Install every locked but missing plugin at its locked commit.
function M.restore()
  local blocker = inventory.blocker(inventory.scan(), true)
  if blocker then
    return nil, blocker
  end
  local ok, err = guarded(function()
    -- The first vim.pack call of a session installs whatever the lockfile lists.
    vim.pack.add({}, { confirm = false })
  end)
  if not ok then
    return nil, short_error(err)
  end
  for _, item in ipairs(inventory.scan().items) do
    if item.status == 'missing' then
      return nil, ('"%s" could not be restored. Check its source, restart Tomori and try again.'):format(item.name)
    end
  end
  return true
end

-- The review applies changes from a later :write, outside the original call, so
-- its handler gets the same environment and lockfile checks.
local function guard_review(buffer)
  local handlers = vim.api.nvim_get_autocmds({ event = 'BufWriteCmd', buffer = buffer })
  if #handlers ~= 1 or type(handlers[1].callback) ~= 'function' then
    vim.api.nvim_buf_delete(buffer, { force = true })
    error('This Neovim version has an unsupported update review.', 0)
  end
  local apply = handlers[1].callback
  vim.api.nvim_del_autocmd(handlers[1].id)
  vim.api.nvim_create_autocmd('BufWriteCmd', {
    buffer = buffer,
    nested = true,
    callback = function(event)
      local ok, err = run(function()
        apply(event)
      end)
      if not ok then
        require('tomori.core.window').warn('Updates were not applied: ' .. err)
      end
    end,
  })
end

---Fetch changes and open the vim.pack review. :write applies them, :quit does not.
function M.update(names)
  return run(function()
    vim.pack.update(names)
    local buffer = vim.api.nvim_get_current_buf()
    if vim.bo[buffer].filetype == 'nvim-pack' then
      guard_review(buffer)
    end
  end)
end

---Describe local work that removal would destroy, or return nil.
function M.local_changes(item)
  local result
  local ok = guarded(function()
    result = vim
      .system(
        { 'git', '--no-optional-locks', '-c', 'core.fsmonitor=false', 'status', '--porcelain', '--', '.', ':!doc/tags' },
        { cwd = item.path, text = true, timeout = 10000 }
      )
      :wait()
  end)
  if not ok or result.code ~= 0 then
    return 'Local changes could not be checked.'
  end
  if result.stdout ~= '' then
    return 'It contains local changes, which will be lost.'
  end
  if item.head ~= item.locked or vim.uv.fs_stat(vim.fs.joinpath(item.path, '.git', 'refs', 'stash')) then
    return 'It contains local commits or stashed changes, which will be lost.'
  end
end

---Delete a plugin's directory and lock entry.
function M.remove(name)
  -- Disabling first keeps startup consistent if deletion fails halfway.
  local saved, save_error = state.set_enabled(name, false)
  if not saved then
    return nil, save_error
  end
  return run(function()
    -- Installing marks a plugin active in vim.pack even though it is not loaded.
    vim.pack.del({ name }, { force = true })
  end)
end

---Run a plugin's code in this session, whether or not it is enabled.
function M.load(name)
  local item = find(name)
  if not item or item.status ~= 'installed' then
    return nil, 'This plugin is not installed.'
  end
  if item.loaded then
    return nil, 'This plugin is already loaded.'
  end
  local ok, err = pcall(function()
    vim.cmd.packadd({ name, magic = { file = false } })
    -- :packadd does not source after/plugin once startup is over.
    for _, file in ipairs(vim.fn.globpath(vim.fn.escape(item.path, '\\, '), 'after/plugin/**/*.{vim,lua}', true, true)) do
      vim.cmd.source({ file, magic = { file = false } })
    end
  end)
  if not ok then
    return nil, 'The plugin reported an error while loading: ' .. short_error(err)
  end
  return true
end

return M
