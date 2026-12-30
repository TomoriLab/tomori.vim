-- Turns on the "Language servers" setting after setup has installed the tools and
-- the user has agreed. Only this preference changes; no language server is run.
--
-- Usage: NVIM_APPNAME=tomori-vim nvim --clean -i NONE -n -l installer/enable.lua
local uv = vim.uv
local APPNAME = 'tomori-vim'

local function fail(message)
  io.stderr:write('enable.lua: ', message, '\n')
  os.exit(1)
end

-- Modules are loaded by absolute path because the default search path includes the
-- working directory, which may belong to an untrusted project.
local function trust_module(root, name)
  local path = vim.fs.joinpath(root, 'lua', (name:gsub('%.', '/')) .. '.lua')
  local stat = uv.fs_lstat(path)
  if not stat or stat.type ~= 'file' or uv.fs_realpath(path) ~= path then
    fail('not a regular file inside the tomori.vim sources: ' .. path)
  end
  package.preload[name] = function()
    return assert(loadfile(path))(name)
  end
end

local function enable()
  if #arg > 0 then
    fail('no arguments are accepted')
  end
  -- Any other name would select the settings of a different Neovim configuration.
  if vim.env.NVIM_APPNAME ~= APPNAME then
    fail('NVIM_APPNAME must be ' .. APPNAME)
  end
  local config_home = vim.env.XDG_CONFIG_HOME
  local variable = 'XDG_CONFIG_HOME'
  if not config_home or config_home == '' then
    config_home, variable = vim.env.HOME or '', 'HOME'
  end
  if config_home:sub(1, 1) ~= '/' then
    fail(variable .. ' must be an absolute path')
  end

  local script = uv.fs_realpath((debug.getinfo(1, 'S').source:gsub('^@', '')))
  if not script then
    fail('cannot resolve the script path')
  end
  local root = vim.fs.dirname(vim.fs.dirname(script))
  trust_module(root, 'tomori.settings.schema')
  trust_module(root, 'tomori.settings.store')
  local store = require('tomori.settings.store')

  local snapshot = store.load()
  if snapshot.problem then
    fail(snapshot.problem .. '; fix the file first: ' .. snapshot.path)
  end
  if snapshot.values.lsp == true then
    print('Language servers are already enabled in ' .. snapshot.path)
    return
  end
  local values = vim.deepcopy(snapshot.values)
  values.lsp = true
  local saved, err = store.save(snapshot, values)
  if not saved then
    fail(tostring(err) .. ': ' .. snapshot.path)
  end
  print('Language servers are enabled in ' .. snapshot.path)
end

local ok, err = pcall(enable)
if not ok then
  fail(tostring(err))
end
