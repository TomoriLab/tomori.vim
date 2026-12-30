-- Strict Semantic Versioning 2.0.0 without build metadata. Releases already carry
-- a content hash, so a "+build" suffix would be a second, conflicting identity.

local M = {}

-- Numbers stay decimal strings so that their size is not limited by precision.
local function is_number(text)
  return text == '0' or text:match('^[1-9][0-9]*$') ~= nil
end

-- Bytes are compared directly because string comparison can follow the locale.
local function compare_text(a, b)
  for index = 1, math.min(#a, #b) do
    local left, right = a:byte(index), b:byte(index)
    if left ~= right then
      return left < right and -1 or 1
    end
  end
  return #a == #b and 0 or #a < #b and -1 or 1
end

local function compare_numbers(a, b)
  if #a ~= #b then
    return #a < #b and -1 or 1
  end
  return compare_text(a, b)
end

local function compare_identifiers(a, b)
  local a_number, b_number = is_number(a), is_number(b)
  if a_number and b_number then
    return compare_numbers(a, b)
  elseif a_number ~= b_number then
    return a_number and -1 or 1
  end
  return compare_text(a, b)
end

-- Returns nil for anything that is not a complete version. The prerelease field
-- is a list of identifiers, and is absent from normal releases.
function M.parse(text)
  if type(text) ~= 'string' then
    return nil
  end
  local core, suffix = text:match('^([0-9.]+)(.*)$')
  if not core then
    return nil
  end
  local major, minor, patch = core:match('^([0-9]+)%.([0-9]+)%.([0-9]+)$')
  if not major or not (is_number(major) and is_number(minor) and is_number(patch)) then
    return nil
  end
  local version = { major = major, minor = minor, patch = patch }
  if suffix == '' then
    return version
  end
  if not suffix:match('^%-[0-9A-Za-z.-]+$') then
    return nil
  end
  version.prerelease = {}
  for identifier in (suffix:sub(2) .. '.'):gmatch('([^.]*)%.') do
    if identifier == '' or (identifier:match('^[0-9]+$') and not is_number(identifier)) then
      return nil
    end
    table.insert(version.prerelease, identifier)
  end
  return version
end

-- Returns -1, 0 or 1 in order of precedence. Both arguments are version strings.
function M.compare(a, b)
  local left = assert(M.parse(a), 'invalid version')
  local right = assert(M.parse(b), 'invalid version')
  for _, field in ipairs({ 'major', 'minor', 'patch' }) do
    local order = compare_numbers(left[field], right[field])
    if order ~= 0 then
      return order
    end
  end
  if not left.prerelease or not right.prerelease then
    return left.prerelease and -1 or right.prerelease and 1 or 0
  end
  for index = 1, math.max(#left.prerelease, #right.prerelease) do
    local x, y = left.prerelease[index], right.prerelease[index]
    if not x or not y then
      return x and 1 or -1
    end
    local order = compare_identifiers(x, y)
    if order ~= 0 then
      return order
    end
  end
  return 0
end

return M
