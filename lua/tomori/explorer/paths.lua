-- Path rules shared by the explorer. A "relative" path has no leading or
-- trailing slash, and the empty string denotes the project root itself.
local M = {}

local uv = vim.uv

function M.join(base, name)
  if base == '' then
    return name
  end
  return (base:gsub('/+$', '')) .. '/' .. name
end

function M.absolute(root, relative)
  return relative == '' and root or M.join(root, relative)
end

function M.parent(relative)
  return relative:match('^(.*)/[^/]*$') or ''
end

function M.name(path)
  return path:match('[^/]*$')
end

---Return the part of path below base, '' for base itself, or nil when outside.
function M.below(base, path)
  if path == base then
    return ''
  end
  local prefix = base:gsub('/+$', '') .. '/'
  if vim.startswith(path, prefix) then
    return path:sub(#prefix + 1)
  end
end

---Make a file name safe to print. Names may contain newlines or escape codes.
function M.display(path)
  return vim.fn.strtrans(path)
end

---Resolve the directory of a path but keep its last component, so that a
---symbolic link stays distinguishable from its target.
function M.canonical(path)
  local parent = uv.fs_realpath(vim.fs.dirname(path))
  return parent and M.join(parent, M.name(path)) or path
end

---Resolve text typed by the user against a directory inside the project.
---@return string? relative
---@return string? error
function M.resolve(base, input)
  if input:find('%c') then
    return nil, 'names cannot contain control characters'
  end
  if vim.startswith(input, '/') then
    return nil, 'use a path relative to the project, without a leading slash'
  end
  input = input:gsub('/$', '')
  if input == '' then
    return nil, 'the name is empty'
  end
  for _, part in ipairs(vim.split(input, '/', { plain = true })) do
    if part == '' or part == '.' or part == '..' or part == '~' then
      return nil, ('"%s" is not allowed as a path component'):format(part)
    end
  end
  return M.join(base, input)
end

---Check that a relative path is reached through real directories only.
---@return boolean ok
---@return string? error
function M.check_directory(root, relative)
  if uv.fs_realpath(root) ~= root then
    return false, 'the project directory moved or was removed'
  end
  local path = root
  for part in relative:gmatch('[^/]+') do
    path = M.join(path, part)
    local stat, err = uv.fs_lstat(path)
    if not stat then
      return false, err
    end
    if stat.type == 'link' then
      return false, 'symbolic links are not followed: ' .. M.display(path)
    elseif stat.type ~= 'directory' then
      return false, 'not a directory: ' .. M.display(path)
    end
  end
  return true
end

---Describe a file so that a replacement under the same name can be detected.
function M.identity(path)
  local stat, err = uv.fs_lstat(path)
  if not stat then
    return nil, err
  end
  return ('%s:%s:%s'):format(stat.type, stat.dev, stat.ino)
end

return M
