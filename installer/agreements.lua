-- Reads the terms of use and the license of this checkout for the setup screens.
-- The files are only shown as text. They are never run, changed or recorded.

local uv = vim.uv
local M = {}

M.MAX_BYTES = 256 * 1024

local function unsafe(reason)
  return { status = 'unsafe', reason = reason }
end

-- Characters that could hide or reorder text in a terminal: control characters
-- except tab and newline, and the Unicode controls for text direction.
local function has_controls(text)
  return text:find('[%z\1-\8\11-\31\127]') ~= nil
    or text:find('\194[\128-\159]') ~= nil
    or text:find('\216\156') ~= nil
    or text:find('\226\128[\142\143\170-\174]') ~= nil
    or text:find('\226\129[\166-\169]') ~= nil
end

-- Replaces every valid character beyond ASCII, longest first, so that any byte
-- left above 127 is invalid. vim.iconv() cannot check this: it returns nil if
-- both encodings are the same.
local function is_utf8(text)
  local tail = '[\128-\191]'
  for _, sequence in ipairs({
    '\240[\144-\191]' .. tail .. tail, '[\241-\243]' .. tail .. tail .. tail, '\244[\128-\143]' .. tail .. tail,
    '\224[\160-\191]' .. tail, '[\225-\236\238\239]' .. tail .. tail, '\237[\128-\159]' .. tail,
    '[\194-\223]' .. tail,
  }) do
    text = text:gsub(sequence, ' ')
  end
  return not text:find('[\128-\255]')
end

local function read_all(descriptor)
  local parts, size = {}, 0
  -- One extra byte shows that a file has grown past the limit.
  while size <= M.MAX_BYTES do
    local data = uv.fs_read(descriptor, M.MAX_BYTES + 1 - size, size)
    if not data then
      return nil
    elseif data == '' then
      break
    end
    table.insert(parts, data)
    size = size + #data
  end
  return table.concat(parts)
end

-- Returns a table whose status is one of:
--   absent   There is no such file.
--   present  text holds the whole file with normalized line ends.
--   unsafe   reason is type, size, empty, encoding or read.
function M.read(path)
  local before, _, code = uv.fs_lstat(path)
  if not before then
    return code == 'ENOENT' and { status = 'absent' } or unsafe('read')
  elseif before.type ~= 'file' then
    return unsafe('type')
  end
  -- Without blocking, a pipe put in place of the file cannot stop the setup.
  local constants = uv.constants
  local descriptor = uv.fs_open(path, bit.bor(constants.O_RDONLY, constants.O_NONBLOCK or 0), 0)
  if not descriptor then
    return unsafe('read')
  end
  -- A link put in place after the check above leads to a different file.
  local opened = uv.fs_fstat(descriptor)
  local same = opened and opened.type == 'file' and opened.dev == before.dev and opened.ino == before.ino
  local text = same and read_all(descriptor)
  uv.fs_close(descriptor)
  if not same then
    return unsafe('type')
  elseif not text then
    return unsafe('read')
  elseif #text > M.MAX_BYTES then
    return unsafe('size')
  end
  -- Form feeds separate the pages of some license texts.
  text = text:gsub('^\239\187\191', ''):gsub('\r\n', '\n'):gsub('\f', '\n')
  if has_controls(text) or not is_utf8(text) then
    return unsafe('encoding')
  elseif not text:find('%S') then
    return unsafe('empty')
  end
  return { status = 'present', text = text }
end

return M
