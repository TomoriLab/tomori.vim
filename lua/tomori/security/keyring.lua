-- Runs the Secret Service helper on Linux and the Keychain helper on macOS.
-- Only state words and exit codes come back.
local M = {}

local STATES = { stored = true, missing = true, locked = true, duplicate = true, stopped = true, unavailable = true }
-- Everything else in the environment, such as LD_PRELOAD, is withheld.
local DIALOG_ENVIRONMENT = {
  'DISPLAY',
  'WAYLAND_DISPLAY',
  'XAUTHORITY',
  'XDG_RUNTIME_DIR',
  'XDG_CURRENT_DESKTOP',
  'HOME',
  'LANG',
  'LC_ALL',
}
local ADDRESS = '^unix:%l+=[%w/_.,=%%+-]+$'
local OSASCRIPT = '/usr/bin/osascript'
-- Milliseconds for each Keychain action. The helper has shorter limits of its own,
-- so these only end a helper that hangs. Lookup is absent on purpose: Neovim must
-- never run it.
local KEYCHAIN_LIMITS = { status = 8000, store = 480000, clear = 180000, unlock = 180000 }

local directory = vim.fs.dirname(vim.fs.abspath(debug.getinfo(1, 'S').source:sub(2)))

M.helper = directory .. '/keyring.sh'
M.keychain_helper = directory .. '/keychain.sh'

---Accept only system programs that ordinary users cannot replace.
function M.trusted(path)
  local stat = vim.uv.fs_stat(path)
  return stat ~= nil and stat.type == 'file' and stat.uid == 0 and bit.band(stat.mode, 18) == 0
end

-- Only local sockets are accepted: a TCP address would expose keys on a network.
local function bus_address()
  local address = vim.env.DBUS_SESSION_BUS_ADDRESS
  if not address or address == '' then
    local runtime = vim.env.XDG_RUNTIME_DIR
    local stat = runtime and vim.uv.fs_stat(runtime .. '/bus')
    if not stat or stat.type ~= 'socket' or stat.uid ~= vim.uv.getuid() then
      return nil
    end
    address = 'unix:path=' .. runtime .. '/bus'
  end
  return address:match(ADDRESS)
end

local function on_macos()
  return vim.uv.os_uname().sysname == 'Darwin'
end

-- The helper asks macOS for the default Keychain of the account that runs it and
-- ignores HOME, so there is no location to find, check, or pass on here.
local function keychain()
  -- An Intel build that runs under Rosetta also reports x86_64 here.
  if vim.uv.os_uname().machine ~= 'arm64' then
    return nil, 'API key storage on macOS needs a native Apple silicon (arm64) Neovim', true
  end
  if not M.trusted(OSASCRIPT) then
    return nil, OSASCRIPT .. ' is missing or is not a protected system file'
  end
  local helper = vim.uv.fs_stat(M.keychain_helper)
  if not helper or helper.type ~= 'file' then
    return nil, 'the Keychain helper is missing from this Tomori release'
  end
  return 'keychain'
end

---Return the bus address on Linux or 'keychain' on macOS, or nil plus the reason
---the keyring cannot be used. The third value is true when this system can never
---provide one.
function M.available()
  if on_macos() then
    return keychain()
  end
  local system = vim.uv.os_uname().sysname
  if system ~= 'Linux' then
    local reason = 'API key storage is not supported on %s; it needs Linux with a Secret Service keyring'
      .. ' or macOS on Apple silicon'
    return nil, reason:format(system), true
  end
  for _, tool in ipairs({ '/usr/bin/gdbus', '/usr/bin/secret-tool', '/usr/bin/timeout' }) do
    if not M.trusted(tool) then
      return nil, tool .. ' is missing or is not a protected system file'
    end
  end
  if not vim.uv.fs_stat(M.helper) then
    return nil, 'the keyring helper is missing from this Tomori release'
  end
  local address = bus_address()
  if not address then
    return nil, 'no local D-Bus session is available'
  end
  return address
end

---Return the password dialog to use, or nil when none can be shown. macOS always
---has one, and its helper reports a failure when there is no graphical session.
function M.prompter()
  if on_macos() then
    return 'osascript'
  end
  if (vim.env.DISPLAY or '') == '' and (vim.env.WAYLAND_DISPLAY or '') == '' then
    return nil
  end
  local names = { 'zenity', 'kdialog' }
  if (vim.env.XDG_CURRENT_DESKTOP or ''):find('KDE', 1, true) then
    names = { 'kdialog', 'zenity' }
  end
  for _, name in ipairs(names) do
    if M.trusted('/usr/bin/' .. name) then
      return name
    end
  end
end

---Run one helper action. The callback gets an exit code and, for status, a state.
function M.run(action, provider, callback)
  local finish = vim.schedule_wrap(callback)
  local address = M.available()
  if not address then
    finish(14, 'unavailable')
    return
  end
  local status = action == 'status'
  local command, environment, limit
  if on_macos() then
    limit = KEYCHAIN_LIMITS[action]
    if not limit then
      finish(14, 'unavailable')
      return
    end
    command = { '/bin/sh', M.keychain_helper, action, provider }
    environment = { PATH = '/usr/bin:/bin' }
  else
    -- Other actions can wait for a person, and the helper bounds them itself.
    limit = status and 8000 or nil
    command = { '/bin/sh', M.helper, action, provider }
    environment = { PATH = '/usr/bin:/bin', DBUS_SESSION_BUS_ADDRESS = address }
    if action == 'store' then
      command[#command + 1] = M.prompter()
    end
    if not status then
      for _, name in ipairs(DIALOG_ENVIRONMENT) do
        environment[name] = vim.env[name]
      end
    end
  end
  local started = pcall(vim.system, command, {
    clear_env = true,
    cwd = '/',
    env = environment,
    timeout = limit,
    text = true,
    stdout = status,
    stderr = false,
  }, function(result)
    local word = status and result.code == 0 and vim.trim(result.stdout or '') or nil
    finish(result.code, STATES[word] and word or 'unavailable')
  end)
  if not started then
    finish(14, 'unavailable')
  end
end

---Build a shell command that prints the key to its own caller, never to Neovim.
function M.lookup_command(provider)
  local address, message = M.available()
  if not address then
    return nil, message
  end
  local function quote(text)
    return "'" .. text:gsub("'", "'\\''") .. "'"
  end
  if on_macos() then
    return ('/usr/bin/env -i PATH=/usr/bin:/bin /bin/sh %s lookup %s'):format(quote(M.keychain_helper), provider)
  end
  return table.concat({
    '/usr/bin/env -i PATH=/usr/bin:/bin',
    'DBUS_SESSION_BUS_ADDRESS=' .. quote(address),
    '/bin/sh',
    quote(M.helper),
    'lookup',
    provider,
  }, ' ')
end

return M
