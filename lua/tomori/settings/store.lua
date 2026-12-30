-- Reads and writes settings.json. Any file this module cannot fully represent is
-- treated as read-only, so saving never drops content the user wrote.
local schema = require('tomori.settings.schema')
local uv = vim.uv

local M = {}

local MAX_BYTES = 64 * 1024

function M.path()
  return vim.fs.joinpath(vim.fn.stdpath('config'), 'settings.json')
end

-- Returns the content, or nil plus an error. A missing file returns nil, nil.
local function read_raw(path)
  local link, link_error, link_code = uv.fs_lstat(path)
  if not link then
    if link_code == 'ENOENT' then
      return nil, nil
    end
    return nil, 'settings.json cannot be inspected: ' .. tostring(link_error)
  end
  local stat = uv.fs_stat(path)
  if not stat or stat.type ~= 'file' then
    return nil, 'settings.json is not a regular file'
  end
  if stat.size > MAX_BYTES then
    return nil, 'settings.json is larger than 64 KiB'
  end
  local fd, open_error = uv.fs_open(path, 'r', 0)
  if not fd then
    return nil, 'settings.json cannot be read: ' .. tostring(open_error)
  end
  local chunks, offset, read_error = {}, 0, nil
  while offset <= MAX_BYTES do
    local chunk, err = uv.fs_read(fd, MAX_BYTES + 1 - offset, offset)
    if not chunk then
      read_error = err
      break
    end
    if chunk == '' then
      break
    end
    chunks[#chunks + 1] = chunk
    offset = offset + #chunk
  end
  uv.fs_close(fd)
  if read_error then
    return nil, 'settings.json cannot be read: ' .. tostring(read_error)
  end
  if offset > MAX_BYTES then
    return nil, 'settings.json is larger than 64 KiB'
  end
  return table.concat(chunks), nil
end

-- Returns the values and the reason the file must not be overwritten, if any. One
-- invalid field discards every value, so a damaged file never enables a feature.
local function parse(raw)
  local values = schema.defaults()
  local ok, data = pcall(vim.json.decode, raw)
  if not ok then
    return values, 'settings.json is not valid JSON'
  end
  if type(data) ~= 'table' or raw:match('^%s*%[') then
    return values, 'settings.json must contain a JSON object'
  end
  if data.version ~= schema.version then
    return values, 'settings.json does not use supported version ' .. schema.version
  end

  local problem
  for key, value in pairs(data) do
    local item = schema.by_key[key]
    if item and schema.is_valid(item, value) then
      values[key] = value
    elseif item then
      problem = ('settings.json has an invalid value for "%s"'):format(key)
    elseif key ~= 'version' then
      -- Neither the key nor its value is echoed because it may be sensitive.
      problem = problem or 'settings.json contains an unsupported key'
    end
  end
  if problem then
    return schema.defaults(), problem
  end
  return values
end

-- The snapshot holds the values, the raw bytes used for conflict detection, and
-- the reason saving is blocked, if any.
function M.load()
  local path = M.path()
  local raw, read_error = read_raw(path)
  local snapshot = { path = path, raw = raw, values = schema.defaults(), problem = read_error }
  if raw then
    snapshot.values, snapshot.problem = parse(raw)
  end
  return snapshot
end

local function encode(values)
  local lines = { '{', ('  "version": %d,'):format(schema.version) }
  for index, item in ipairs(schema.items) do
    local comma = index < #schema.items and ',' or ''
    lines[#lines + 1] = ('  "%s": %s%s'):format(item.key, vim.json.encode(values[item.key]), comma)
  end
  lines[#lines + 1] = '}'
  return table.concat(lines, '\n') .. '\n'
end

local function check_target(snapshot)
  local link, link_error, link_code = uv.fs_lstat(snapshot.path)
  if not link and link_code ~= 'ENOENT' then
    return nil, 'settings.json cannot be inspected: ' .. tostring(link_error)
  end
  if link and link.type == 'link' then
    return nil, 'settings.json is a symbolic link; edit its target instead'
  end
  local raw, read_error = read_raw(snapshot.path)
  if read_error then
    return nil, read_error
  end
  if raw ~= snapshot.raw then
    return nil, 'settings.json changed on disk; reopen Settings to load it'
  end
  if link and not uv.fs_access(snapshot.path, 'W') then
    return nil, 'settings.json is read-only'
  end
  return true, nil, link
end

local function write_temporary(directory, content, mode)
  local fd, temporary = uv.fs_mkstemp(vim.fs.joinpath(directory, '.settings.json.XXXXXX'))
  if not fd then
    return nil, 'cannot create a file in the config directory: ' .. tostring(temporary)
  end
  local offset, err = 0, nil
  while offset < #content do
    local written, write_error = uv.fs_write(fd, content:sub(offset + 1), offset)
    if not written or written == 0 then
      err = write_error or 'short write'
      break
    end
    offset = offset + written
  end
  local ok
  if not err then
    ok, err = uv.fs_fchmod(fd, mode)
  end
  if not err then
    ok, err = uv.fs_fsync(fd)
  end
  local closed, close_error = uv.fs_close(fd)
  if not err and not closed then
    err = close_error
  end
  if err or not ok then
    uv.fs_unlink(temporary)
    return nil, 'cannot write settings: ' .. tostring(err)
  end
  return temporary
end

-- Returns true, or nil plus a message. The target is unchanged on failure.
function M.save(snapshot, values)
  if snapshot.problem then
    return nil, snapshot.problem .. '; fix the file first'
  end
  for _, item in ipairs(schema.items) do
    if not schema.is_valid(item, values[item.key]) then
      return nil, ('invalid value for "%s"'):format(item.key)
    end
  end

  local directory = vim.fs.dirname(snapshot.path)
  if vim.fn.isdirectory(directory) == 0 then
    local ok, result = pcall(vim.fn.mkdir, directory, 'p', tonumber('700', 8))
    if not ok or result == 0 then
      return nil, 'cannot create the config directory'
    end
  end

  local ok, err, existing = check_target(snapshot)
  if not ok then
    return nil, err
  end
  local mode = existing and bit.band(existing.mode, tonumber('777', 8)) or tonumber('600', 8)
  local temporary, write_error = write_temporary(directory, encode(values), mode)
  if not temporary then
    return nil, write_error
  end

  -- The second check narrows the window in which another writer could be lost.
  ok, err = check_target(snapshot)
  if ok and not snapshot.raw then
    -- A hard link fails when the target exists, so a new file never replaces one.
    local linked, link_error, link_code = uv.fs_link(temporary, snapshot.path)
    if linked then
      uv.fs_unlink(temporary)
      temporary = nil
    elseif link_code == 'EEXIST' then
      ok, err = nil, 'settings.json changed on disk; reopen Settings to load it'
    elseif link_code ~= 'EPERM' and link_code ~= 'ENOTSUP' and link_code ~= 'ENOSYS' then
      ok, err = nil, 'cannot write settings: ' .. tostring(link_error)
    end
  end
  if ok and temporary then
    local renamed, rename_error = uv.fs_rename(temporary, snapshot.path)
    if renamed then
      temporary = nil
    else
      ok, err = nil, 'cannot write settings: ' .. tostring(rename_error)
    end
  end
  if temporary then
    uv.fs_unlink(temporary)
  end
  if not ok then
    return nil, err
  end

  -- Syncing the directory makes the rename durable. Failure is not fatal because
  -- the content is already in place.
  local directory_fd = uv.fs_open(directory, 'r', 0)
  if directory_fd then
    uv.fs_fsync(directory_fd)
    uv.fs_close(directory_fd)
  end
  return true
end

return M
