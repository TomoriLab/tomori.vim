-- Validates the source and version typed by the user before Git sees them.
local state = require('tomori.packages.state')
local uv = vim.uv

local M = {}

local function is_repository(path)
  if uv.fs_stat(vim.fs.joinpath(path, '.git')) then
    return true
  end
  local objects = uv.fs_stat(vim.fs.joinpath(path, 'objects'))
  return objects ~= nil and objects.type == 'directory' and uv.fs_stat(vim.fs.joinpath(path, 'HEAD')) ~= nil
end

local function parse_https(text)
  local host, path = text:match('^https://([^/]+)/(.+)$')
  if not host then
    return nil, 'Use the form https://host/owner/repository.'
  end
  if host:find('@', 1, true) then
    return nil, 'Remove the user name or token from the URL. Use a Git credential helper instead.'
  end
  if not host:match('^%w[%w.-]*$') and not host:match('^%w[%w.-]*:%d+$') then
    return nil, 'The host name in the URL is not valid.'
  end
  path = path:gsub('/+$', '')
  if not path:match('^[%w._~/%%+-]+$') or ('/' .. path .. '/'):find('/%.%.?/') then
    return nil, 'The URL path contains unsupported characters.'
  end
  return ('https://%s/%s'):format(host, path), path
end

local function parse_local(text)
  local path = text
  if vim.startswith(text, 'file:///') then
    path = vim.uri_to_fname(text)
  elseif vim.startswith(text, '~/') then
    path = vim.fs.joinpath(uv.os_homedir(), text:sub(3))
  end
  local real = uv.fs_realpath(path)
  if not real or not is_repository(real) then
    return nil, 'No Git repository exists at that path.'
  end
  -- A file URL makes Git copy objects instead of linking them to the source.
  return vim.uri_from_fname(real), real
end

---Return { src, name }, or nil plus a message.
function M.parse(text)
  text = vim.trim(text)
  if text:find('%c') then
    return nil, 'The source contains control characters.'
  end
  local src, detail
  if vim.startswith(text, 'https://') then
    src, detail = parse_https(text)
  elseif text:match('^/') or text:match('^~/') or text:match('^file:///') then
    src, detail = parse_local(text)
  else
    return nil, 'Use an https:// URL or an absolute path to a local Git repository.'
  end
  if not src then
    return nil, detail
  end
  local name = vim.fs.basename(detail):gsub('%.git$', '')
  if not state.is_valid_name(name) then
    return nil, 'The repository name cannot be used as a plugin name.'
  end
  return { src = src, name = name }
end

---Return a vim.pack version, or nil plus a message for unusable text. An empty
---string returns nil alone, which selects the default branch.
function M.parse_version(text)
  text = vim.trim(text)
  if text == '' then
    return nil
  end
  if text:match('^[%^~<>=*]') or text:match('^%d+%.[%d.]*[x*]$') then
    local ok, range = pcall(vim.version.range, text)
    if ok and range then
      return range
    end
    return nil, 'The version range is not valid.'
  end
  if not text:match('^[%w_][%w._/+-]*$') or text:find('..', 1, true) then
    return nil, 'Use a branch, tag, commit, or range such as ^1.2.'
  end
  return text
end

return M
