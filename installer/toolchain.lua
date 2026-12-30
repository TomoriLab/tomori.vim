-- Prints the languages and agent choice of the installed release for provision.sh:
--   nvim --clean --noplugin -n -i NONE -l toolchain.lua selection
-- The output is one line, such as "python,go on" or "none off".
local LANGUAGES = { 'python', 'c', 'cpp', 'swift', 'rust', 'go', 'typescript' }

local function fail(message, ...)
  io.stderr:write('toolchain: ', message:format(...), '\n')
  os.exit(1)
end

local function absolute_env(name, default)
  local value = vim.env[name]
  if not value or value == '' then
    value = default
  end
  if not value or value:sub(1, 1) ~= '/' then
    fail('%s must be an absolute path', name)
  end
  return value
end

if #arg ~= 1 or arg[1] ~= 'selection' then
  fail('usage: toolchain.lua selection')
end

local home = absolute_env('HOME')
local current = vim.fs.joinpath(absolute_env('XDG_DATA_HOME', home .. '/.local/share'), 'tomori-vim/current')
-- A dangling link is a damaged installation, not a missing one.
if vim.uv.fs_lstat(current) and not vim.uv.fs_stat(current) then
  fail('the active release is missing: %s', current)
end

local script = vim.fs.abspath(debug.getinfo(1, 'S').source:sub(2))
local source = vim.fs.dirname(vim.fs.dirname(script))
-- The editor's own reader validates the file, so both always accept the same profiles.
local profile = dofile(source .. '/lua/tomori/profile.lua').load(current .. '/lua/tomori/profile.json')
if profile.problem then
  fail('the installed profile is not valid: %s', profile.problem)
end

local languages = vim.tbl_filter(function(name)
  return vim.list_contains(profile.languages, name)
end, LANGUAGES)
-- AI completion needs the same programs as the agent panel. With -l, print() writes to stderr.
io.stdout:write(
  #languages > 0 and table.concat(languages, ',') or 'none',
  (profile.agent or profile.completion) and ' on\n' or ' off\n'
)
