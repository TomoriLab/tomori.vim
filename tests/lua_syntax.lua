local paths = { 'init.lua' }
for _, directory in ipairs({ 'lua', 'installer', 'scripts', 'tests' }) do
  vim.list_extend(paths, vim.fn.globpath(directory, '**/*.lua', true, true))
end

local failures = 0
for _, path in ipairs(paths) do
  local chunk, message = loadfile(path)
  if not chunk then
    failures = failures + 1
    io.stderr:write(message .. '\n')
  end
end
print(('Lua syntax: %d files, %d failures'):format(#paths, failures))
if failures > 0 then
  os.exit(1)
end
