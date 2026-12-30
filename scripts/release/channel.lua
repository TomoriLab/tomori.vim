-- Prints the channel of the release tag in arg[1]. Standard input lists every tag
-- of the repository. The channels are those of installer/update.lua.

local root = vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(vim.fs.abspath(arg[0]))))
local semver = dofile(root .. '/installer/semver.lua')
local CHANNELS = { rc = 'preview', beta = 'preview', alpha = 'preview', preview = 'preview', snapshot = 'snapshot' }

local function fail(...)
  io.stderr:write('error: ', string.format(...), '\n')
  os.exit(1)
end

local function parse(tag)
  return tag:sub(1, 1) == 'v' and semver.parse(tag:sub(2)) or nil
end

local tag = arg[1]
local version = parse(tag) or fail('not a release tag: %q', tag)
local channel = 'stable'
if version.prerelease then
  channel = CHANNELS[version.prerelease[1]] or fail('%s belongs to no release channel', tag)
end

-- A missing tag means that the list is incomplete and proves nothing.
local listed = false
for other in io.lines() do
  listed = listed or other == tag
  local candidate = parse(other)
  if channel == 'stable' and candidate and not candidate.prerelease
    and semver.compare(other:sub(2), tag:sub(2)) > 0 then
    fail('%s is older than the stable release %s', tag, other)
  end
end
if not listed then
  fail('tag not found in this checkout: %s', tag)
end
io.stdout:write(channel, '\n')
