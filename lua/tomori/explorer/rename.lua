-- Renames that never replace an existing entry. A check followed by a plain
-- rename leaves a gap in which another program can create the destination.
local M = {}

local AT_FDCWD = -100
local RENAME_NOREPLACE = 1
local RENAME_EXCL = 4
local EEXIST = 17
-- EINVAL, ENOSYS, ENOTSUP and EOPNOTSUPP mean the file system or kernel lacks
-- the flag. Except for EINVAL, their numbers differ between the systems.
local UNSUPPORTED = {
  linux = { [22] = true, [38] = true, [95] = true },
  macos = { [22] = true, [45] = true, [78] = true, [102] = true },
}
local UNAVAILABLE = 'renaming without a risk of overwriting is not supported here'

---Rename atomically, or change nothing and return nil plus a message.
---@return true? ok
---@return string? error
function M.exclusive(from, to)
  local unsupported = UNSUPPORTED.linux
  local loaded, result, code, reason = pcall(function()
    local ffi = require('ffi')
    ffi.cdef([[
      int renameat2(int, const char *, int, const char *, unsigned int);
      int renamex_np(const char *, const char *, unsigned int);
      char *strerror(int);
    ]])
    local status
    if ffi.os == 'OSX' then
      unsupported = UNSUPPORTED.macos
      status = ffi.C.renamex_np(from, to, RENAME_EXCL)
    else
      status = ffi.C.renameat2(AT_FDCWD, from, AT_FDCWD, to, RENAME_NOREPLACE)
    end
    local errno = ffi.errno()
    return status, errno, status ~= 0 and ffi.string(ffi.C.strerror(errno)) or nil
  end)
  -- There is no fallback, because a plain rename could destroy data.
  if not loaded then
    return nil, UNAVAILABLE
  elseif result == 0 then
    return true
  elseif code == EEXIST then
    return nil, 'already exists: ' .. vim.fn.strtrans(to)
  end
  return nil, unsupported[code] and UNAVAILABLE or reason
end

return M
