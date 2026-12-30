-- Unit tests for installer/semver.lua. Run with: nvim --clean -l tests/semver.lua

local root = vim.fs.dirname(vim.fs.dirname(vim.fs.abspath(debug.getinfo(1, 'S').source:sub(2))))
local semver = dofile(root .. '/installer/semver.lua')

local function check(condition, ...)
  if not condition then
    error(string.format(...), 0)
  end
end

-- Each version has a higher precedence than every version before it.
local ordered = {
  '0.0.0', '0.1.0-0', '0.1.0', '0.2.0', '0.9.0', '0.10.0',
  '1.0.0-1', '1.0.0-2', '1.0.0-10', '1.0.0-9007199254740992', '1.0.0-9007199254740993',
  '1.0.0--', '1.0.0-0a', '1.0.0-RC', '1.0.0-alpha', '1.0.0-alpha.1', '1.0.0-alpha.1.0',
  '1.0.0-alpha.beta', '1.0.0-beta', '1.0.0-beta.2', '1.0.0-beta.11', '1.0.0-rc.1', '1.0.0-rc-1',
  '1.0.0', '1.0.1', '1.2.0', '1.10.0', '2.0.0', '10.0.0',
  '9007199254740992.0.0', '9007199254740993.0.0',
}
for i, a in ipairs(ordered) do
  local parsed = semver.parse(a)
  check(parsed, 'valid version refused: %s', a)
  check((parsed.prerelease ~= nil) == (a:find('-', 1, true) ~= nil), 'wrong prerelease state: %s', a)
  for j, b in ipairs(ordered) do
    local expected = i == j and 0 or i < j and -1 or 1
    local actual = semver.compare(a, b)
    check(actual == expected, 'compare(%s, %s) is %d instead of %d', a, b, actual, expected)
  end
end

for _, text in ipairs({
  '', '1', '1.2', '1.2.3.4', 'v1.2.3', '01.2.3', '1.02.3', '1.2.03', '1..3', '.1.2.3', '1.2.3.',
  '1.2.3-', '1.2.3-01', '1.2.3-a..b', '1.2.3-.a', '1.2.3-a.', '1.2.3-a_b', '1.2.3-a/b', '1.2.3-é',
  '1.2.3+build', '1.2.3-rc.1+build', '-1.2.3', ' 1.2.3', '1.2.3 ', '1.2.3\n', '1.2.3-a\n', '1.2.3\0',
}) do
  check(semver.parse(text) == nil, 'invalid version accepted: %q', text)
  check(not pcall(semver.compare, text, '1.0.0'), 'invalid version compared: %q', text)
end
check(semver.parse(nil) == nil and semver.parse(1) == nil, 'a value that is not a string was accepted')

local file = assert(io.open(root .. '/lua/tomori/VERSION', 'rb'))
local version = file:read('*a')
file:close()
check(version:sub(-1) == '\n' and semver.parse(version:sub(1, -2)), 'lua/tomori/VERSION is not valid')

print('ok - semantic versions')
