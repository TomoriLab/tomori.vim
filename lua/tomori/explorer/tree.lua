-- Project tree model. Directories are read only while they are expanded.
local M = {}

local paths = require('tomori.explorer.paths')
local uv = vim.uv

-- VS Code hides these entries in its default files.exclude setting.
local excluded = { ['.git'] = true, ['.hg'] = true, ['.svn'] = true, ['.DS_Store'] = true }

---@class TomoriExplorerNode
---@field path string Path relative to the root.
---@field name string
---@field kind string File type reported by the file system, without following links.
---@field depth integer
---@field target string?

---@class TomoriExplorerTree
---@field root string
---@field expanded table<string, boolean>
---@field entries table<string, TomoriExplorerNode[]>
---@field errors table<string, string>
---@field stamps table<string, string> State of each listed directory when it was read.

function M.new(root)
  return { root = root, expanded = { [''] = true }, entries = {}, errors = {}, stamps = {} }
end

local function identity(stat)
  return table.concat({
    stat.type, stat.dev, stat.ino, stat.mtime.sec, stat.mtime.nsec, stat.ctime.sec, stat.ctime.nsec,
  }, ':')
end

---Describe a directory that is about to be read, or return nothing when a later
---change could leave its timestamps as they are.
local function stamp(path)
  local seconds, microseconds = uv.gettimeofday()
  local stat = uv.fs_lstat(path)
  if not stat or not seconds then
    return nil
  end
  for _, time in ipairs({ stat.mtime, stat.ctime }) do
    -- Timestamps advance in clock ticks, and some file systems only store every
    -- second one of whole seconds. A missing timestamp is reported as zero.
    local resolution = time.nsec == 0 and 3 or 0.05
    local age = seconds - time.sec + microseconds / 1e6 - time.nsec / 1e9
    if time.sec == 0 or age < resolution then
      return nil
    end
  end
  return identity(stat)
end

---Order "file2" before "file10" and ignore letter case.
local function sort_key(name)
  return (name:lower():gsub('%d+', function(digits)
    return ('0'):rep(20 - #digits) .. digits
  end))
end

local function read(tree, directory)
  local entries = {}
  tree.entries[directory], tree.errors[directory] = entries, nil
  -- Taken before reading, so that a change during the listing is noticed later.
  tree.stamps[directory] = stamp(paths.absolute(tree.root, directory))
  local ok, err = paths.check_directory(tree.root, directory)
  local handle
  if ok then
    handle, err = uv.fs_scandir(paths.absolute(tree.root, directory))
  end
  if not handle then
    tree.errors[directory] = err or 'cannot read folder'
    tree.stamps[directory] = nil
    return
  end
  while true do
    local name, kind = uv.fs_scandir_next(handle)
    if not name then
      break
    end
    if not excluded[name] then
      local path = paths.join(directory, name)
      local absolute = paths.absolute(tree.root, path)
      if not kind or kind == 'unknown' then
        local stat = uv.fs_lstat(absolute)
        kind = stat and stat.type or 'unknown'
      end
      entries[#entries + 1] = {
        path = path,
        name = name,
        kind = kind,
        depth = select(2, path:gsub('/', '')) + 1,
        target = kind == 'link' and uv.fs_readlink(absolute) or nil,
        key = sort_key(name),
      }
    end
  end
  table.sort(entries, function(a, b)
    if (a.kind == 'directory') ~= (b.kind == 'directory') then
      return a.kind == 'directory'
    end
    if a.key ~= b.key then
      return a.key < b.key
    end
    return a.name < b.name
  end)
end

local function children(tree, directory)
  if not tree.entries[directory] then
    read(tree, directory)
  end
  return tree.entries[directory]
end

---Forget directory contents but remember which directories are expanded.
function M.refresh(tree)
  tree.entries, tree.errors, tree.stamps = {}, {}, {}
end

---Forget only the directories that changed since they were read.
---@return boolean changed
function M.refresh_changed(tree)
  if uv.fs_realpath(tree.root) ~= tree.root then
    M.refresh(tree)
    return true
  end
  local changed = false
  for directory in pairs(tree.entries) do
    local stat = tree.stamps[directory] and uv.fs_lstat(paths.absolute(tree.root, directory))
    if not stat or identity(stat) ~= tree.stamps[directory] then
      tree.entries[directory], tree.errors[directory] = nil, nil
      changed = true
    end
  end
  return changed
end

function M.set_expanded(tree, directory, expanded)
  tree.expanded[directory] = expanded or nil
  -- Reading again on every expansion shows changes made by other programs.
  tree.entries[directory] = nil
end

function M.collapse_all(tree)
  tree.expanded = { [''] = true }
end

---Keep the expansion state of a directory that was renamed or moved.
function M.rename(tree, from, to)
  local expanded = {}
  for path in pairs(tree.expanded) do
    local suffix = paths.below(from, path)
    expanded[not suffix and path or suffix == '' and to or paths.join(to, suffix)] = true
  end
  tree.expanded = expanded
end

local function visible(node, show_hidden)
  return show_hidden or node.name:sub(1, 1) ~= '.'
end

---Return the visible nodes from top to bottom, starting with the root.
---@return TomoriExplorerNode[]
function M.rows(tree, show_hidden)
  local rows = { { path = '', name = paths.name(tree.root), kind = 'directory', depth = 0 } }
  local function append(directory)
    for _, node in ipairs(children(tree, directory)) do
      if visible(node, show_hidden) then
        rows[#rows + 1] = node
        if node.kind == 'directory' and tree.expanded[node.path] then
          append(node.path)
        end
      end
    end
  end
  if tree.expanded[''] then
    append('')
  end
  return rows
end

---Expand the parents of a path.
---@return string nearest The path, or its closest parent that can be shown.
function M.reveal(tree, path, show_hidden)
  local current, retried = '', false
  while current ~= path do
    local rest = current == '' and path or path:sub(#current + 2)
    local wanted = paths.join(current, rest:match('^[^/]+'))
    local found
    for _, node in ipairs(children(tree, current)) do
      if node.path == wanted then
        found = node
        break
      end
    end
    if not found and not retried then
      -- The entry may be newer than the cached listing.
      retried = true
      tree.entries[current] = nil
    elseif not found or not visible(found, show_hidden) then
      return current
    else
      tree.expanded[current] = true
      if wanted ~= path and found.kind ~= 'directory' then
        return wanted
      end
      current, retried = wanted, false
    end
  end
  return current
end

return M
