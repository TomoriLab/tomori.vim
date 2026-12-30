-- Both workers run outside the project with private homes and a clean environment.
-- Only the SDK worker receives the path to the user's choco-pi account.
local M = {}

local uv = vim.uv

local CLI = 'node_modules/@earendil-works/pi-coding-agent/dist/bundle/cli.js'
local SYSTEM_PATH = '/usr/bin:/bin'
local MAX_RECORD = 4 * 1024 * 1024

local source_dir = vim.fs.dirname(uv.fs_realpath(debug.getinfo(1, 'S').source:sub(2)))

local function executable_file(path)
  local real = type(path) == 'string' and path:sub(1, 1) == '/' and uv.fs_realpath(path)
  local stat = real and uv.fs_stat(real)
  if stat and stat.type == 'file' and uv.fs_access(real, 'X') then
    return real
  end
end

-- Relative PATH entries are skipped because they could select a project file.
local function find_on_path(name)
  for dir in vim.gsplit(vim.env.PATH or '', ':', { plain = true, trimempty = true }) do
    local found = dir:sub(1, 1) == '/' and executable_file(dir .. '/' .. name)
    if found then
      return found
    end
  end
end

local function recorded_node(home)
  local file = io.open(home .. '/install.json', 'r')
  if not file then
    return
  end
  local text = file:read('*a')
  file:close()
  local ok, manifest = pcall(vim.json.decode, text)
  return ok and type(manifest) == 'table' and executable_file(manifest.node_path) or nil
end

---Locate the standalone installation without running it.
local function resolve()
  local launcher = find_on_path('choco-pi')
  if not launcher then
    return nil, 'choco-pi is not on PATH'
  end
  local app = vim.fs.dirname(vim.fs.dirname(launcher))
  local cli = uv.fs_realpath(app .. '/' .. CLI)
  if not cli then
    return nil, 'the choco-pi installation has no bundled agent'
  end
  local home = vim.fs.dirname(app)
  local node = recorded_node(home)
    or executable_file(home .. '/runtime/node/bin/node')
    or find_on_path('node')
  if not node then
    return nil, 'choco-pi has no usable Node.js'
  end
  return { launcher = launcher, cli = cli, node = node }
end

local function write_private(path, text)
  local fd = assert(uv.fs_open(path, 'wx', tonumber('600', 8)))
  local written, err = uv.fs_write(fd, text)
  uv.fs_close(fd)
  assert(written == #text, err or 'incomplete write')
end

---Create the private profile. The credential entry is a lookup command, so no
---key reaches the disk.
local function create_home(auth, node)
  local home = vim.fn.tempname()
  assert(uv.fs_mkdir(home, tonumber('700', 8)))
  local ok, err = pcall(function()
    for _, dir in ipairs({ 'agent', 'work', 'tmp', 'config', 'data', 'state', 'cache' }) do
      assert(uv.fs_mkdir(home .. '/' .. dir, tonumber('700', 8)))
    end
    if auth then
      write_private(home .. '/agent/auth.json', vim.json.encode(auth))
    end
    -- The launcher looks for its runtime here before it searches PATH.
    vim.fn.mkdir(home .. '/runtime/node/bin', 'p', '0700')
    assert(uv.fs_symlink(node, home .. '/runtime/node/bin/node'))
  end)
  if not ok then
    vim.fs.rm(home, { recursive = true, force = true })
    error(err, 0)
  end
  return home
end

local function environment(home)
  -- The credential command needs the session bus. No other inherited value is
  -- passed on, which excludes API keys, proxies and Node.js options.
  local bus = vim.env.DBUS_SESSION_BUS_ADDRESS
  if not bus and vim.env.XDG_RUNTIME_DIR then
    bus = 'unix:path=' .. vim.env.XDG_RUNTIME_DIR .. '/bus'
  end
  return {
    HOME = home,
    CHOCO_PI_HOME = home,
    XDG_CONFIG_HOME = home .. '/config',
    XDG_DATA_HOME = home .. '/data',
    XDG_STATE_HOME = home .. '/state',
    XDG_CACHE_HOME = home .. '/cache',
    TMPDIR = home .. '/tmp',
    PATH = SYSTEM_PATH,
    LANG = 'C.UTF-8',
    PI_OFFLINE = '1',
    PI_SKIP_VERSION_CHECK = '1',
    DBUS_SESSION_BUS_ADDRESS = bus,
  }
end

---Split stdout into JSON records. RPC mode separates records with LF only.
local function record_reader(on_record, on_overflow, limit)
  local buffer = ''
  local function overflow()
    buffer = nil
    vim.schedule(on_overflow)
  end
  return function(_, data)
    if not buffer or not data then
      return
    end
    buffer = buffer .. data
    local start = 1
    while true do
      local stop = buffer:find('\n', start, true)
      if not stop then
        break
      end
      if stop - start > limit then
        return overflow()
      end
      local ok, record = pcall(vim.json.decode, buffer:sub(start, stop - 1))
      if ok and type(record) == 'table' then
        vim.schedule(function()
          on_record(record)
        end)
      end
      start = stop + 1
    end
    buffer = buffer:sub(start)
    if #buffer > limit then
      overflow()
    end
  end
end

local function command(install, agent)
  if agent then
    local dist = vim.fs.dirname(vim.fs.dirname(install.cli))
    return {
      install.launcher, 'self', 'exec', install.node, source_dir .. '/account.ts', dist, agent,
    }
  end
  return {
    install.launcher, 'self', 'exec', install.node, install.cli,
    '--mode', 'rpc',
    '--no-tools', '--no-approve', '--offline', '--no-session', '--no-mcp',
    '--no-extensions', '-e', source_dir .. '/pi.ts',
    '--no-skills', '--no-themes', '--no-prompt-templates', '--no-context-files',
  }
end

---@param auth table<string, { type: string, key: string }>?
---@param agent string?
---@param on_record fun(record: table)
---@param on_exit fun()
---@return { send: fun(message: string): boolean, stop: fun(wait: boolean?) }?
---@return string? error
local function start(auth, agent, on_record, on_exit)
  local install, reason = resolve()
  if not install then
    return nil, reason
  end
  local created, home = pcall(create_home, auth, install.node)
  if not created then
    return nil, 'cannot create the private worker directory'
  end

  local handle = {}
  local process
  local exited, closing = false, false
  local leave

  local function remove_home()
    pcall(vim.fs.rm, home, { recursive = true, force = true })
  end

  local function kill()
    if not exited then
      -- The worker leads its own process group, including any credential lookup.
      uv.kill(-process.pid, 'sigkill')
    end
  end

  function handle.stop(wait)
    if not exited and not closing then
      closing = true
      -- The SDK disposes its model runtime on EOF. Keep the kill fallback
      -- active even if a replacement worker starts before disposal finishes.
      if agent and pcall(process.write, process, nil) then
        vim.defer_fn(kill, 1000)
      else
        kill()
      end
    end
    if wait then
      if agent and not exited then
        vim.wait(1000, function() return exited end, 10, true)
      end
      if not exited then
        kill()
        process:wait(1000)
      end
      remove_home()
    end
  end

  function handle.send(message)
    if exited or closing then
      return false
    end
    local line = agent and message or vim.json.encode({ type = 'prompt', message = message })
    return (pcall(process.write, process, line .. '\n'))
  end

  local started
  started, process = pcall(vim.system, command(install, agent), {
    cwd = home .. '/work',
    env = environment(home),
    clear_env = true,
    detach = true,
    stdin = true,
    stdout = record_reader(on_record, handle.stop, agent and 2 * 1024 * 1024 or MAX_RECORD),
    -- Diagnostics can quote source or credentials and are never shown.
    stderr = false,
  }, function()
    exited = true
    vim.schedule(function()
      if leave then
        vim.api.nvim_del_autocmd(leave)
      end
      remove_home()
      on_exit()
    end)
  end)
  if not started then
    remove_home()
    return nil, 'cannot start choco-pi'
  end
  if agent then
    -- A retired SDK worker may still be closing when the editor exits.
    leave = vim.api.nvim_create_autocmd('VimLeavePre', {
      callback = function()
        handle.stop(true)
      end,
    })
  end
  return handle
end

function M.start(auth, on_record, on_exit)
  return start(auth, nil, on_record, on_exit)
end

function M.start_account(on_record, on_exit)
  local home = vim.env.CHOCO_PI_HOME
  if not home or home == '' then
    local user_home = vim.env.HOME
    if not user_home or user_home:sub(1, 1) ~= '/' then
      return nil, 'set an absolute HOME or CHOCO_PI_HOME'
    end
    home = user_home .. '/.choco-pi'
  end
  if home:sub(1, 1) ~= '/' then
    return nil, 'set an absolute choco-pi home directory'
  end
  return start(nil, home .. '/agent', on_record, on_exit)
end

return M
