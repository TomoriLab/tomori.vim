-- Installation manager for tomori.vim. It runs from the checkout through
-- install.sh, and from the data directory through tomorivictl.

local uv = vim.uv
local MARKER = 'tomori.vim managed directory v1'

-- The release number has this single source. The editor reads the same file.
local VERSION_PATH = 'lua/tomori/VERSION'

-- These modules are installed beside this file, before it, so that an
-- interrupted installation never leaves a manager without its modules.
local HELPERS = { 'semver.lua', 'update.lua' }

-- This generated list makes the release hash cover the launcher and the installed
-- Lua files too. They cannot change between review and installation unnoticed.
local TOOLS_PATH = 'lua/tomori/installer.sha256'

-- This line in the list above states that the managed marker has to hold a record
-- of the release. The release hash covers it, so a deleted record is noticed,
-- while releases made before records existed remain valid.
local RECORDED = '# recorded in .tomori-managed'

-- A release keeps exact copies of these files, at the same paths, if its source
-- has them. No other file below installer/ becomes part of a release.
local LEGAL_PATHS = { 'LICENSE', 'installer/legal/TERMS.md', 'installer/legal/TERMS.ko.md' }

-- The editor reads this generated file from its own release. A checkout never
-- contains it, so any copy found in a source tree is replaced while staging.
local PROFILE_PATH = 'lua/tomori/profile.json'
local DEFAULT_PROFILE = 'agentic'
local PROFILE_NAMES = { 'minimal', 'developer', 'agentic' }
local LANGUAGES = { 'python', 'c', 'cpp', 'swift', 'rust', 'go', 'typescript' }
local PROFILES = {
  minimal = { languages = {}, agent = false, completion = false },
  developer = { languages = LANGUAGES, agent = false, completion = false },
  agentic = { languages = LANGUAGES, agent = true, completion = true },
}

local function say(...)
  io.stdout:write(string.format(...), '\n')
  io.stdout:flush()
end

-- Expected failures are tables, so that only programming errors get a traceback.
local function fail(...)
  error({ message = string.format(...) }, 0)
end

-- Status 2 marks invalid arguments, as in install.sh.
local function usage_fail(...)
  error({ message = string.format(...), status = 2 }, 0)
end

local function must(value, err)
  if not value then
    fail('%s', err or 'filesystem operation failed')
  end
  return value
end

local SYSTEMS = { Linux = true, Darwin = true }
local system = uv.os_uname()
if vim.fn.has('nvim-0.12') == 0 or not SYSTEMS[system.sysname] then
  io.stderr:write('tomori.vim: Neovim 0.12 or later on Linux or an Apple silicon Mac is required.\n')
  os.exit(1)
end
-- An Intel build of Neovim reports x86_64 on every Mac, also under Rosetta.
if system.sysname == 'Darwin' and system.machine ~= 'arm64' then
  io.stderr:write('tomori.vim: macOS requires an Apple silicon Mac and an arm64 build of Neovim; Intel and Rosetta are not supported.\n')
  os.exit(1)
end

-- Paths -----------------------------------------------------------------------

local function absolute_env(name, default)
  local value = vim.env[name]
  if not value or value == '' then
    value = default
  end
  if not value or value:sub(1, 1) ~= '/' then
    fail('%s must be an absolute path', name)
  end
  return #value > 1 and (value:gsub('/+$', '')) or value
end

local function resolve_paths()
  local home = absolute_env('HOME')
  local stat = uv.fs_stat(home)
  if not stat or stat.type ~= 'directory' then
    fail('HOME is not a directory: %s', home)
  end
  if stat.uid ~= uv.getuid() then
    fail('HOME belongs to another user; run the command as its owner, without sudo')
  end
  local config = absolute_env('XDG_CONFIG_HOME', home .. '/.config') .. '/tomori-vim'
  local root = absolute_env('XDG_DATA_HOME', home .. '/.local/share') .. '/tomori-vim'
  return {
    root = root,
    marker = root .. '/.tomori-managed',
    lock = root .. '/.lock',
    staging = root .. '/.staging',
    manager = root .. '/manager.lua',
    releases = root .. '/releases',
    current = root .. '/current',
    previous = root .. '/previous',
    bin = home .. '/.local/bin',
    launcher = home .. '/.local/bin/tomorivictl',
    config = config,
    channel = config .. '/update-channel',
  }
end

-- Filesystem primitives -------------------------------------------------------

local function kind(path)
  local stat, err, code = uv.fs_lstat(path)
  if not stat and code ~= 'ENOENT' then
    fail('%s', err)
  end
  return stat and stat.type
end

local function read_file(path)
  local file = must(io.open(path, 'rb'))
  local data, err = file:read('*a')
  file:close()
  return must(data, err)
end

local function load_helper(name)
  local directory = vim.fs.dirname(vim.fs.abspath(debug.getinfo(1, 'S').source:sub(2)))
  local path = directory .. '/' .. name
  if kind(path) ~= 'file' then
    fail('missing installer file: %s; run install.sh again', path)
  end
  local data = read_file(path)
  -- Every installation lists its modules in the marker. A checkout has no marker.
  local marker = directory .. '/.tomori-managed'
  if kind(marker) == 'file' and not read_file(marker):find(vim.fn.sha256(data), 1, true) then
    fail('refusing to run a modified installer file: %s; run "tomorivictl doctor"', path)
  end
  return assert(load(data, '@' .. path, 't'))()
end

-- The exclusive flag refuses existing files and never follows a symlink.
local function create_file(path, data, mode)
  local fd = must(uv.fs_open(path, 'wx', mode or 420))
  local written, err = uv.fs_write(fd, data)
  local synced, sync_err = uv.fs_fsync(fd)
  uv.fs_close(fd)
  if written ~= #data or not synced then
    uv.fs_unlink(path)
    fail('cannot write %s: %s', path, err or sync_err or 'short write')
  end
end

local function temporary_name(path)
  return ('%s.tmp-%d'):format(path, uv.os_getpid())
end

local function rename_over(temporary, path)
  local ok, err = uv.fs_rename(temporary, path)
  if not ok then
    uv.fs_unlink(temporary)
    fail('%s', err)
  end
end

local function replace_file(path, data, mode)
  local temporary = temporary_name(path)
  create_file(temporary, data, mode)
  rename_over(temporary, path)
end

local function replace_link(path, target)
  local temporary = temporary_name(path)
  must(uv.fs_symlink(target, temporary))
  rename_over(temporary, path)
end

-- Transactions ----------------------------------------------------------------

local undo = {}

local function on_undo(action)
  table.insert(undo, action)
end

local function roll_back_changes()
  while #undo > 0 do
    local ok, err = pcall(table.remove(undo))
    if not ok then
      local message = type(err) == 'table' and err.message or err
      io.stderr:write('tomori.vim: cleanup failed: ', tostring(message), '\n')
    end
  end
end

local function make_directories(path)
  local stat = uv.fs_stat(path)
  if stat then
    if stat.type ~= 'directory' then
      fail('not a directory: %s', path)
    end
    return
  end
  make_directories(vim.fs.dirname(path))
  must(uv.fs_mkdir(path, 493))
  on_undo(function()
    uv.fs_rmdir(path)
  end)
end

local function write_tracked(path, data, mode)
  if kind(path) then
    local original = read_file(path)
    if original == data then
      return
    end
    replace_file(path, data, mode)
    on_undo(function()
      replace_file(path, original, mode)
    end)
  else
    create_file(path, data, mode)
    on_undo(function()
      must(uv.fs_unlink(path))
    end)
  end
end

local function link_tracked(path, target)
  local original = kind(path) and must(uv.fs_readlink(path))
  if original == target then
    return
  end
  replace_link(path, target)
  on_undo(function()
    if original then
      replace_link(path, original)
    else
      must(uv.fs_unlink(path))
    end
  end)
end

-- Neovim turns SIGINT, SIGTERM and SIGHUP into a normal exit, so this autocommand
-- also restores the previous state after an interruption.
vim.api.nvim_create_autocmd('VimLeavePre', { callback = roll_back_changes })

local function transaction(paths, action)
  local ok, err = xpcall(function()
    make_directories(paths.root)
    local fd, open_err, code = uv.fs_open(paths.lock, 'wx', 384)
    if code == 'EEXIST' then
      local pid = tonumber((read_file(paths.lock)))
      if pid and select(3, uv.kill(pid, 0)) == 'ESRCH' then
        fail('process %d left a stale lock; remove %s and retry', pid, paths.lock)
      end
      fail('another operation is in progress (lock: %s)', paths.lock)
    end
    must(fd, open_err)
    local function unlock()
      must(uv.fs_unlink(paths.lock))
    end
    on_undo(unlock)
    uv.fs_write(fd, tostring(uv.os_getpid()))
    uv.fs_close(fd)
    action()
    undo = { unlock }
  end, function(err)
    return type(err) == 'table' and err or debug.traceback(err)
  end)
  roll_back_changes()
  if not ok then
    error(err, 0)
  end
end

-- Releases --------------------------------------------------------------------

-- Returns the full digest and the shortened one used in release names.
local function digest(files)
  table.sort(files, function(a, b)
    return a.path < b.path
  end)
  local parts = {}
  for _, file in ipairs(files) do
    table.insert(parts, vim.fn.sha256(file.path) .. vim.fn.sha256(file.data))
  end
  local full = vim.fn.sha256(table.concat(parts))
  return full, full:sub(1, 12)
end

-- Hidden files and editor backups are not part of a release.
local function snapshot(directory)
  local files = {}
  local function visit(relative)
    local path = directory .. '/' .. relative
    local file_type = kind(path)
    if file_type == 'directory' then
      for name in must(vim.fs.dir(path)) do
        if name:sub(1, 1) ~= '.' and name:sub(-1) ~= '~' then
          visit(relative .. '/' .. name)
        end
      end
    elseif file_type == 'file' then
      table.insert(files, { path = relative, data = read_file(path) })
    else
      fail('expected a regular file or directory: %s (%s)', path, file_type or 'missing')
    end
  end
  visit('init.lua')
  visit('lua')
  for _, name in ipairs(LEGAL_PATHS) do
    local path = directory .. '/' .. name
    if kind(path) then
      if kind(path) ~= 'file' or kind(vim.fs.dirname(path)) ~= 'directory' then
        fail('expected a regular file: %s', path)
      end
      visit(name)
    end
  end
  local full, hash = digest(files)
  return { files = files, digest = full, hash = hash }
end

local function linked_release(link)
  local link_type = kind(link)
  if not link_type then
    return nil
  end
  local target = link_type == 'link' and uv.fs_readlink(link) or ''
  local id = target:match('^releases/(%w[%w.-]*)$')
  if not id then
    fail('refusing to use unexpected path: %s', link)
  end
  return id
end

-- The marker holds one line per release: "release ID DIGEST TOOLS_DIGEST". The
-- second digest covers only the list at TOOLS_PATH, so that the launcher and the
-- installer files can be checked even if another file of the release changed.
local function record_line(source)
  return ('release %s %s %s\n'):format(source.id, source.digest, source.tools_digest)
end

local function release_record(marker, id)
  for line in vim.gsplit(marker or '', '\n', { plain = true }) do
    local name, full, tools = line:match('^release (%S+) (%x+) (%x+)$')
    if name == id and #full == 64 and #tools == 64 then
      return { digest = full, tools = tools }
    end
  end
end

local function release_state(paths, id)
  local directory = paths.releases .. '/' .. id
  local directory_type = kind(directory)
  if not directory_type then
    return 'missing'
  elseif directory_type ~= 'directory' then
    return 'modified'
  end
  local ok, contents = pcall(snapshot, directory)
  if not ok or contents.hash ~= id:match('%x+$') then
    return 'modified'
  end
  local record = release_record(kind(paths.marker) == 'file' and read_file(paths.marker), id)
  local expected, required = { ['release.json'] = true }, false
  for _, file in ipairs(contents.files) do
    expected[file.path:match('^[^/]+')] = true
    required = required or file.path == TOOLS_PATH and file.data:find(RECORDED, 1, true) ~= nil
  end
  if not record then
    return required and 'modified' or 'ok'
  end
  -- Neovim would also load added directories such as plugin/.
  for name in vim.fs.dir(directory) do
    if not expected[name] and name:sub(1, 1) ~= '.' and name:sub(-1) ~= '~' then
      return 'modified'
    end
  end
  return contents.digest == record.digest and 'ok' or 'modified', true
end

-- A release directory is named after its version and the hash of its contents.
local function split_id(id)
  local number, build = id:match('^(.+)%-([0-9a-f]+)$')
  if not number or #build ~= 12 then
    fail('unexpected release name: %s', id)
  end
  return number, build
end

-- The commit is stored outside the hashed files. The same contents therefore
-- have the same release name whether they come from a checkout or an update.
local function provenance_path(paths, id)
  return paths.releases .. '/' .. id .. '/release.json'
end

local function valid_commit(commit)
  return type(commit) == 'string' and (#commit == 40 or #commit == 64) and commit:match('^[0-9a-f]+$') ~= nil
end

-- Returns nil unless the record names this release and its files are intact.
local function release_commit(paths, id)
  local path = provenance_path(paths, id)
  if kind(path) ~= 'file' or release_state(paths, id) ~= 'ok' then
    return nil
  end
  local ok, record = pcall(vim.json.decode, read_file(path))
  if ok and type(record) == 'table' and record.release == id and valid_commit(record.commit) then
    return record.commit
  end
end

-- Runs a command with a temporary HOME. The prepare function receives that
-- directory and returns the command.
local function run_isolated(prepare)
  local home = vim.fn.tempname()
  local env = { HOME = home, NVIM_APPNAME = 'tomori-vim', NVIM_LOG_FILE = '/dev/null' }
  for _, name in ipairs({ 'CONFIG', 'DATA', 'STATE', 'CACHE' }) do
    env['XDG_' .. name .. '_HOME'] = home .. '/' .. name:lower()
    vim.fn.mkdir(home .. '/' .. name:lower(), 'p')
  end
  for _, name in ipairs({ 'PATH', 'LANG', 'LC_ALL', 'LD_LIBRARY_PATH', 'VIMRUNTIME', 'XDG_RUNTIME_DIR' }) do
    env[name] = vim.env[name]
  end
  local process
  on_undo(function()
    if process then
      process:kill('sigkill')
    end
    vim.fs.rm(home, { recursive = true, force = true })
  end)
  process = vim.system(prepare(home), { cwd = home, env = env, clear_env = true, timeout = 15000 })
  local result = process:wait()
  table.remove(undo)()
  return result
end

local function smoke_test(directory)
  local token = 'tomori-smoke-ok'
  local result = run_isolated(function()
    return {
      vim.v.progpath, '--headless', '-n', '-i', 'NONE',
      '-u', directory .. '/init.lua',
      '-c', ("lua if vim.g.tomori_loaded == 1 then io.stdout:write('%s') end"):format(token),
      '-c', 'qall!',
    }
  end)
  if result.code ~= 0 or not result.stdout:find(token, 1, true) then
    local detail = vim.trim(result.stderr)
    fail('release failed its startup test\n%s', detail ~= '' and detail or 'vim.g.tomori_loaded was not set to 1')
  end
end

-- Ownership -------------------------------------------------------------------

-- The language tool setup owns toolchain/ and marks it with this exact content.
-- The directory may remain after the rest of an installation was removed. This
-- manager never changes it.
local TOOLCHAIN_MARKER = 'tomori.vim toolchain 1\n'

local function valid_toolchain(directory)
  local path = directory .. '/.tomori-toolchain'
  local uid = uv.getuid()
  local stat = uv.fs_lstat(directory)
  if not stat or stat.type ~= 'directory' or stat.uid ~= uid then
    return false
  end
  local marker = uv.fs_lstat(path)
  return marker ~= nil
    and marker.type == 'file'
    and marker.uid == uid
    and marker.size == #TOOLCHAIN_MARKER
    and read_file(path) == TOOLCHAIN_MARKER
end

local function managed_marker(paths)
  local root_type = kind(paths.root)
  if not root_type then
    return nil
  end
  if root_type ~= 'directory' then
    fail('refusing to use existing %s: %s', root_type, paths.root)
  end
  local expected_types = { [paths.releases] = 'directory', [paths.manager] = 'file' }
  for _, name in ipairs(HELPERS) do
    expected_types[paths.root .. '/' .. name] = 'file'
  end
  for path, expected in pairs(expected_types) do
    local actual = kind(path)
    if actual and actual ~= expected then
      fail('refusing to use unexpected %s: %s', actual, path)
    end
  end
  if kind(paths.marker) == 'file' then
    local marker = read_file(paths.marker)
    if vim.startswith(marker, MARKER .. '\n') then
      return marker
    end
  end
  for name in vim.fs.dir(paths.root) do
    if name == 'toolchain' then
      local toolchain = paths.root .. '/' .. name
      if not valid_toolchain(toolchain) then
        fail('refusing to use a tool directory not created by tomori.vim; move it away and retry: %s', toolchain)
      end
    elseif name ~= '.lock' then
      fail('refusing to use a directory not created by tomori.vim: %s', paths.root)
    end
  end
end

local function require_installation(paths)
  local current = managed_marker(paths) and linked_release(paths.current)
  if not current then
    fail('no installation found in %s', paths.root)
  end
  return current
end

-- The marker records the hash of every installed launcher. A launcher with any
-- other contents belongs to the user and is never replaced.
local function check_launcher(paths, marker, new_launcher)
  local launcher_type = kind(paths.launcher)
  if not launcher_type then
    return 'create'
  end
  if launcher_type == 'file' then
    local existing = read_file(paths.launcher)
    if existing == new_launcher then
      return 'keep'
    end
    if marker and marker:find(vim.fn.sha256(existing), 1, true) then
      return 'update'
    end
  end
  fail('refusing to replace a launcher not created by this installation: %s', paths.launcher)
end

-- Installations made before these modules existed did not record them, so a file
-- with the same name there belongs to the user.
local function tool_paths(paths)
  local tools = { ['tomorivictl'] = paths.launcher, ['manager.lua'] = paths.manager }
  for _, name in ipairs(HELPERS) do
    tools[name] = paths.root .. '/' .. name
  end
  return tools
end

local function file_hash(path)
  return kind(path) == 'file' and vim.fn.sha256(read_file(path)) or nil
end

-- The launcher and installer files come from the latest installation, which is
-- the current release or, after a rollback, the previous one. Returns the hashes
-- listed by the better match, and the name of a release whose list is unusable.
local function expected_tools(paths, marker)
  local best, best_count, unusable = nil, -1, nil
  for _, link in ipairs({ paths.current, paths.previous }) do
    local id = linked_release(link)
    if id then
      local record = release_record(marker, id)
      local ok, data = pcall(function()
        local path = ('%s/%s/%s'):format(paths.releases, id, TOOLS_PATH)
        return kind(path) == 'file' and read_file(path) or nil
      end)
      data = ok and data or nil
      local trusted
      if record then
        trusted = data and vim.fn.sha256(data) == record.tools
      else
        trusted = release_state(paths, id) == 'ok'
      end
      if not trusted then
        unusable = unusable or id
      elseif data then
        local hashes, count, complete = {}, 0, true
        for hash, name in data:gmatch('(%x+)  ([^\n]+)\n') do
          hashes[name] = hash
        end
        for name, path in pairs(tool_paths(paths)) do
          local matches = hashes[name] ~= nil and file_hash(path) == hashes[name]
          count = count + (matches and 1 or 0)
          complete = complete and matches
        end
        if complete then
          return hashes
        elseif count > best_count then
          best, best_count = hashes, count
        end
      end
    end
  end
  return best, unusable
end

-- Managers installed before records existed are not listed in the marker. They
-- are refused only if a verified release shows what the file should be.
local function check_manager(paths, marker, manager)
  local existing = marker and file_hash(paths.manager)
  if not existing or existing == vim.fn.sha256(manager) or marker:find(existing, 1, true) then
    return
  end
  local tools, unusable = expected_tools(paths, marker)
  if tools and not unusable and tools['manager.lua'] ~= existing then
    fail('refusing to replace a modified file; move it away and retry: %s', paths.manager)
  end
end

local function check_helpers(paths, marker, helpers)
  for name, data in pairs(helpers) do
    local path = paths.root .. '/' .. name
    local existing = marker and kind(path) and read_file(path)
    if existing and existing ~= data and not marker:find(vim.fn.sha256(existing), 1, true) then
      fail('refusing to replace a file not created by this installation: %s', path)
    end
  end
end

-- Profile selection ------------------------------------------------------------

local function parse_languages(value)
  if value == 'none' then
    return {}
  end
  local wanted = {}
  for _, name in ipairs(vim.split(value, ',', { plain = true })) do
    if not vim.list_contains(LANGUAGES, name) then
      usage_fail('unknown language: "%s" (expected none, or any of %s)', name, table.concat(LANGUAGES, ','))
    end
    wanted[name] = true
  end
  -- A fixed order gives equal selections the same release hash.
  return vim.tbl_filter(function(name)
    return wanted[name]
  end, LANGUAGES)
end

local function parse_options(arguments)
  local options = {}
  for _, argument in ipairs(arguments) do
    local key, value = argument:match('^(%w+)=(.*)$')
    if key == 'profile' then
      if not PROFILES[value] then
        usage_fail('unknown profile: "%s" (expected %s)', value, table.concat(PROFILE_NAMES, ', '))
      end
      options.profile = value
    elseif key == 'languages' then
      options.languages = parse_languages(value)
    elseif (key == 'agent' or key == 'completion') and (value == 'on' or value == 'off') then
      options[key] = value == 'on'
    elseif key == 'release' then
      options.release = value
    else
      usage_fail('unknown installer option: %s', argument)
    end
  end
  return options
end

local function profile_selection(name)
  return vim.tbl_extend('force', { profile = name }, vim.deepcopy(PROFILES[name]))
end

local function decode_selection(data)
  local ok, value = pcall(vim.json.decode, data)
  if
    not ok
    or type(value) ~= 'table'
    or not PROFILES[value.profile]
    or type(value.agent) ~= 'boolean'
    or type(value.completion) ~= 'boolean'
    or not vim.islist(value.languages)
  then
    return nil
  end
  for _, name in ipairs(value.languages) do
    if not vim.list_contains(LANGUAGES, name) then
      return nil
    end
  end
  return {
    profile = value.profile,
    languages = vim.tbl_filter(function(name)
      return vim.list_contains(value.languages, name)
    end, LANGUAGES),
    agent = value.agent,
    completion = value.completion,
  }
end

-- Returns nil when no selection is recorded: on a first installation, and for
-- releases made before profiles existed, which offered every feature.
local function active_selection(paths)
  local current = managed_marker(paths) and linked_release(paths.current)
  local path = current and ('%s/%s/%s'):format(paths.releases, current, PROFILE_PATH)
  if not path or not uv.fs_lstat(path) then
    return nil
  end
  local selection = kind(path) == 'file' and decode_selection(read_file(path))
  if not selection then
    return nil, 'the installed profile is not valid: ' .. path
  end
  return selection
end

local function resolve_selection(paths, options)
  local selection, problem
  if options.profile then
    selection = profile_selection(options.profile)
  else
    selection, problem = active_selection(paths)
  end
  selection = selection or profile_selection(DEFAULT_PROFILE)
  for _, key in ipairs({ 'languages', 'agent', 'completion' }) do
    if options[key] ~= nil then
      selection[key] = options[key]
    end
  end
  return selection, problem
end

-- Keys are written in a fixed order because the text is part of the hash.
local function encode_selection(selection)
  local languages = vim.tbl_map(function(name)
    return ('"%s"'):format(name)
  end, selection.languages)
  return ('{"profile":"%s","languages":[%s],"agent":%s,"completion":%s}\n'):format(
    selection.profile,
    table.concat(languages, ','),
    selection.agent,
    selection.completion
  )
end

-- Installation ----------------------------------------------------------------

local function read_source_file(directory, name)
  local path = directory .. '/' .. name
  if kind(vim.fs.dirname(path)) ~= 'directory' or kind(path) ~= 'file' then
    fail('expected a regular file: %s', path)
  end
  return read_file(path)
end

-- Installed Lua files are parsed but not run. A syntax error in them would
-- otherwise disable every later "self" command, including rollback.
local function read_source_module(directory, name)
  local data = read_source_file(directory, 'installer/' .. name)
  local ok, err = load(data, '@installer/' .. name, 't')
  if not ok then
    fail('invalid installer file: %s', err)
  end
  return data
end

local function source_version(source)
  for _, file in ipairs(source.files) do
    if file.path == VERSION_PATH then
      local number = file.data:match('^([^\n]+)\n$')
      if not number or not load_helper('semver.lua').parse(number) then
        fail('%s does not contain a valid version', VERSION_PATH)
      end
      return number
    end
  end
  fail('the source has no %s', VERSION_PATH)
end

local function load_source(directory, selection)
  local source = snapshot(directory)
  source.launcher = read_source_file(directory, 'bin/tomorivictl')
  source.manager = read_source_module(directory, 'manager.lua')
  local tools = {
    vim.fn.sha256(source.launcher) .. '  tomorivictl\n',
    vim.fn.sha256(source.manager) .. '  manager.lua\n',
  }
  source.helpers = {}
  for _, name in ipairs(HELPERS) do
    source.helpers[name] = read_source_module(directory, name)
    table.insert(tools, vim.fn.sha256(source.helpers[name]) .. '  ' .. name .. '\n')
  end

  source.files = vim.tbl_filter(function(file)
    return file.path ~= PROFILE_PATH and file.path ~= TOOLS_PATH
  end, source.files)
  table.insert(source.files, { path = PROFILE_PATH, data = encode_selection(selection) })
  table.insert(tools, RECORDED .. '\n')
  local tools_data = table.concat(tools)
  table.insert(source.files, { path = TOOLS_PATH, data = tools_data })
  source.tools_digest = vim.fn.sha256(tools_data)
  source.digest, source.hash = digest(source.files)
  source.selection = selection
  source.version = source_version(source)
  source.id = source.version .. '-' .. source.hash
  return source
end

local function write_files(directory, files)
  for _, file in ipairs(files) do
    local path = directory .. '/' .. file.path
    vim.fn.mkdir(vim.fs.dirname(path), 'p')
    create_file(path, file.data)
  end
end

-- Starts the new launcher and manager in a disposable installation. The real
-- ones are replaced only if they can still identify a release.
local function management_test(source, marker)
  local result = run_isolated(function(home)
    local root = home .. '/data/tomori-vim'
    local launcher = home .. '/tomorivictl'
    write_files(root .. '/releases/' .. source.id, source.files)
    create_file(root .. '/.tomori-managed', marker)
    create_file(root .. '/manager.lua', source.manager)
    for name, data in pairs(source.helpers) do
      create_file(root .. '/' .. name, data)
    end
    must(uv.fs_symlink('releases/' .. source.id, root .. '/current'))
    create_file(launcher, source.launcher)
    return { '/bin/sh', launcher, 'self', 'version', '--json' }
  end)
  local ok, report = pcall(vim.json.decode, result.stdout)
  if
    result.code ~= 0
    or not ok
    or type(report) ~= 'table'
    or report.release ~= source.id
    or report.version ~= source.version
  then
    fail('the new launcher or manager failed its startup test\n%s', vim.trim(result.stderr))
  end
end

local function inspect(paths, source)
  local marker = managed_marker(paths)
  local state = {
    marker = marker,
    current = marker and linked_release(paths.current),
    previous = marker and linked_release(paths.previous),
    launcher = check_launcher(paths, marker, source.launcher),
    release = marker and release_state(paths, source.id) or 'missing',
  }
  if state.release == 'modified' then
    fail('installed release was modified; move it away and retry: %s/%s', paths.releases, source.id)
  end
  check_helpers(paths, marker, source.helpers)
  check_manager(paths, marker, source.manager)
  state.up_to_date = state.current == source.id
    and state.release == 'ok'
    and state.launcher == 'keep'
    and kind(paths.manager) == 'file'
    and read_file(paths.manager) == source.manager
  for name, data in pairs(source.helpers) do
    local path = paths.root .. '/' .. name
    state.up_to_date = state.up_to_date and kind(path) == 'file' and read_file(path) == data
  end
  return state
end

local function print_plan(paths, source, state)
  local selection = source.selection
  say('tomori.vim installation plan')
  say('  Release:   %s', source.id)
  say('  Replaces:  %s', state.current or 'nothing (first installation)')
  say('  Files:     %s/%s', paths.releases, source.id)
  say('  Launcher:  %s (%s)', paths.launcher, state.launcher)
  say('  Settings:  %s (not modified)', paths.config)
  say('  Profile:   %s', selection.profile)
  say('  Languages: %s', #selection.languages > 0 and table.concat(selection.languages, ', ') or 'none')
  say('  Agent:     %s', selection.agent and 'available on request' or 'not included')
  say('  AI inline: %s', selection.completion and 'available, off until enabled' or 'not included')
  say('')
  say('The existing Neovim configuration and shell files are not changed.')
  say('No network access, package manager or sudo is used.')
end

-- An update names the release it replaces and, when known, its own commit.
-- Adds the hashes that prove ownership of the installed files, and the record of
-- the release. Older managers ignore the record and keep it.
local function extend_marker(marker, source)
  for _, data in ipairs({ source.launcher, source.manager, unpack(vim.tbl_values(source.helpers)) }) do
    local hash = vim.fn.sha256(data)
    if not marker:find(hash, 1, true) then
      marker = marker .. hash .. '\n'
    end
  end
  local lines = vim.tbl_filter(function(line)
    return line ~= '' and not vim.startswith(line, 'release ' .. source.id .. ' ')
  end, vim.split(marker, '\n', { plain = true }))
  return table.concat(lines, '\n') .. '\n' .. record_line(source)
end

-- Reads everything back from disk, because the startup tests ran after staging.
local function verify_written(paths, source)
  if release_state(paths, source.id) ~= 'ok' then
    fail('the installed release does not match the source: %s', source.id)
  end
  local contents = vim.tbl_extend('error', {
    ['tomorivictl'] = source.launcher,
    ['manager.lua'] = source.manager,
  }, source.helpers)
  for name, path in pairs(tool_paths(paths)) do
    if kind(path) ~= 'file' or read_file(path) ~= contents[name] then
      fail('the installed file does not match the source: %s', path)
    end
  end
end

local function apply(paths, source, update)
  transaction(paths, function()
    -- State may have changed while the prompt was open.
    local state = inspect(paths, source)
    if update then
      if state.current ~= update.replaces then
        fail('the active release changed during the update; retry')
      end
      if release_state(paths, state.current) ~= 'ok' then
        fail('the active release was modified; run "tomorivictl doctor"')
      end
    end
    local release = paths.releases .. '/' .. source.id

    local marker = extend_marker(state.marker or (MARKER .. '\n'), source)
    write_tracked(paths.marker, marker)
    make_directories(paths.releases)

    if state.release == 'missing' then
      local staging = must(uv.fs_mkdtemp(paths.staging .. '-XXXXXX'))
      on_undo(function()
        vim.fs.rm(staging, { recursive = true, force = true })
      end)
      write_files(staging, source.files)
      if snapshot(staging).digest ~= source.digest then
        fail('staged files do not match the source')
      end
      smoke_test(staging)
      must(uv.fs_rename(staging, release))
      on_undo(function()
        vim.fs.rm(release, { recursive = true, force = true })
      end)
    else
      smoke_test(release)
    end
    management_test(source, marker)

    if update and update.commit then
      local path = provenance_path(paths, source.id)
      local path_type = kind(path)
      if path_type and path_type ~= 'file' then
        fail('refusing to use unexpected %s: %s', path_type, path)
      end
      write_tracked(path, vim.json.encode({ release = source.id, commit = update.commit }) .. '\n')
    end

    for _, name in ipairs(HELPERS) do
      write_tracked(paths.root .. '/' .. name, source.helpers[name])
    end
    write_tracked(paths.manager, source.manager)
    make_directories(paths.bin)
    write_tracked(paths.launcher, source.launcher, 493)
    verify_written(paths, source)
    if state.current and state.current ~= source.id and release_state(paths, state.current) == 'ok' then
      link_tracked(paths.previous, 'releases/' .. state.current)
    end
    link_tracked(paths.current, 'releases/' .. source.id)
  end)
end

local function on_path(directory)
  return vim.list_contains(vim.split(vim.env.PATH or '', ':', { plain = true }), directory)
end

-- Prints what the setup screens need to know. Nothing is written.
local function describe(paths, source, state, problem)
  say(
    '%s',
    vim.json.encode({
      id = source.id,
      neovim = tostring(vim.version()),
      current = state.current,
      up_to_date = state.up_to_date,
      files = paths.releases .. '/' .. source.id,
      launcher = paths.launcher,
      launcher_action = state.launcher,
      settings = paths.config,
      bin = paths.bin,
      bin_on_path = on_path(paths.bin),
      selection = source.selection,
      selection_problem = problem,
      languages = LANGUAGES,
      profiles = PROFILES,
    })
  )
end

local function install(mode, source_directory, ...)
  local options = parse_options({ ... })
  local paths = resolve_paths()
  local selection, problem = resolve_selection(paths, options)
  if problem and mode ~= 'describe' then
    fail('%s\nChoose a profile with --profile to replace it.', problem)
  end
  local source = load_source(source_directory, selection)
  if options.release and options.release ~= source.id then
    fail('the source changed after the plan was shown; review the new plan and retry')
  end
  local state = inspect(paths, source)
  if mode == 'describe' then
    describe(paths, source, state, problem)
    return
  end
  if state.up_to_date then
    say('tomori.vim %s is already installed; nothing to do.', source.id)
    return
  end
  if mode == 'check' then
    say('Ready to install tomori.vim %s; no conflicts found. Nothing was written.', source.id)
    return
  end

  print_plan(paths, source, state)
  if mode == 'dry-run' then
    say('\nDry run: nothing was written.')
    return
  end
  if mode == 'interactive' then
    io.stdout:write('\nInstall? [y/N] ')
    io.stdout:flush()
    -- Neovim cannot handle Ctrl-C while io.read() blocks. A shell child shares
    -- standard input and ends on Ctrl-C, which then counts as no answer.
    local reader = must(io.popen([[IFS= read -r answer && printf '%s\n' "$answer"]]))
    local answer = reader:read('*l')
    reader:close()
    if not answer then
      say('')
      fail('no answer received; nothing was written')
    end
    answer = vim.trim(answer):lower()
    if answer ~= 'y' and answer ~= 'yes' then
      say('Cancelled; nothing was written.')
      return
    end
  end

  apply(paths, source)
  say('\nInstalled tomori.vim %s.', source.id)
  if on_path(paths.bin) then
    say('Start it with: tomorivictl')
  else
    say('Start it with: %s\n(%s is not on PATH.)', paths.launcher, paths.bin)
  end
end

-- Self-management -------------------------------------------------------------

-- The update channel is a user setting. Installing, updating and rolling back
-- never write it.
local function saved_channel(paths)
  local path_type = kind(paths.channel)
  if not path_type then
    return 'stable'
  end
  local name, stage
  if path_type == 'file' then
    -- One byte more than the longest valid content is enough to reject the rest.
    local file = must(io.open(paths.channel, 'rb'))
    local text = file:read(#'preview beta\n' + 1) or ''
    file:close()
    name, stage = load_helper('update.lua').parse_channel((text:gsub('\n$', '')))
  end
  if not name then
    fail(
      'invalid update channel file: %s\nIt must contain stable, preview, preview beta, preview rc or snapshot; correct or remove it.',
      paths.channel
    )
  end
  return name, stage
end

local function channel(...)
  local args = { ... }
  local json = args[#args] == '--json'
  if json then
    table.remove(args)
  end
  local action = args[1] or 'get'
  if not (action == 'get' and #args <= 1) and not (action == 'set' and (#args == 2 or #args == 3)) then
    usage_fail('usage: tomorivictl channel [get | set stable|preview [alpha|beta|rc]|snapshot] [--json]')
  end
  local paths = resolve_paths()
  local name, stage
  if action == 'set' then
    local helper = load_helper('update.lua')
    name, stage = helper.resolve_channel(args[2], args[3])
    if not name then
      usage_fail('the channel must be stable, preview or snapshot; only preview has a stage: alpha, beta or rc')
    end
    -- A linked settings directory could lead the write to an unrelated place.
    local directory = kind(paths.config)
    if directory and directory ~= 'directory' then
      fail('refusing to save the update channel through unexpected %s: %s', directory, paths.config)
    end
    -- Reading first refuses to replace anything but a valid channel file.
    local text = helper.channel_text(name, stage)
    if helper.channel_text(saved_channel(paths)) ~= text or not kind(paths.channel) then
      local ok, err = pcall(vim.fn.mkdir, paths.config, 'p', 448)
      if not ok then
        fail('cannot create %s: %s', paths.config, err)
      end
      replace_file(paths.channel, text .. '\n')
    end
  else
    name, stage = saved_channel(paths)
  end
  say('%s', json and vim.json.encode({ channel = name, stage = stage }) or name)
end

local function version(option, ...)
  if (option and option ~= '--json') or select('#', ...) > 0 then
    usage_fail('version accepts only --json')
  end
  local paths = resolve_paths()
  local current = require_installation(paths)
  local number, build = split_id(current)
  local commit = release_commit(paths, current)
  if option then
    -- An invalid channel file must not hide the installed version.
    local ok, name, stage = pcall(saved_channel, paths)
    say(
      '%s',
      vim.json.encode({
        version = number,
        release = current,
        build = build,
        commit = commit,
        channel = ok and name or nil,
        stage = stage,
      })
    )
  else
    say('tomori.vim %s (build %s%s)', number, build, commit and ', commit ' .. commit:sub(1, 12) or '')
  end
end

-- installer/update.lua finds, verifies and confirms a candidate. It activates
-- one only through this function, which tests the candidate in isolation first.
local function update(...)
  local paths = resolve_paths()
  local current = require_installation(paths)
  local number = split_id(current)
  local semver = load_helper('semver.lua')
  load_helper('update.lua').run({
    current = number,
    semver = semver,
    config = paths.config,
    saved_channel = function()
      return saved_channel(paths)
    end,
    apply = function(directory, candidate, commit)
      if commit ~= nil and not valid_commit(commit) then
        fail('the update has an invalid commit')
      end
      local selection, problem = resolve_selection(paths, {})
      if problem then
        fail('%s\nRun install.sh with --profile to replace it.', problem)
      end
      local source = load_source(directory, selection)
      if source.version ~= candidate then
        fail('the update contains version %s instead of %s', source.version, tostring(candidate))
      end
      if semver.compare(source.version, number) <= 0 then
        fail('version %s is not newer than the active version %s', source.version, number)
      end
      apply(paths, source, { replaces = current, commit = commit })
    end,
  }, { ... })
end

local function status()
  local paths = resolve_paths()
  local current = require_installation(paths)
  local previous = linked_release(paths.previous)
  local valid, name, stage = pcall(saved_channel, paths)
  local label = valid and load_helper('update.lua').channel_label(name, stage)
  say('Current:   %s (%s)', current, release_state(paths, current))
  say('Previous:  %s', previous and ('%s (%s)'):format(previous, release_state(paths, previous)) or 'none')
  say('Channel:   %s', label or 'invalid; run "tomorivictl channel" for details')
  say('Data:      %s', paths.root)
  say('Settings:  %s', paths.config)
  say('Launcher:  %s', paths.launcher)
end

local function doctor()
  local paths = resolve_paths()
  local current = require_installation(paths)
  local healthy = true
  local function report(ok, label, hint)
    healthy = healthy and ok
    say('%s  %s%s', ok and 'ok  ' or 'FAIL', label, ok and '' or ': ' .. hint)
  end
  say('ok    Neovim %s', tostring(vim.version()))
  local state, recorded = release_state(paths, current)
  local unmodified = state == 'ok'
  report(unmodified, 'release files', 'missing or modified; roll back, or move the release away and reinstall')
  if unmodified then
    local started, err = pcall(smoke_test, paths.releases .. '/' .. current)
    report(started, 'startup test', type(err) == 'table' and err.message or tostring(err))
  else
    say('skip  startup test: only verified release files are run')
  end
  if unmodified and not recorded then
    say('note  this release predates full integrity records; only its build ID was checked')
  end
  local marker = managed_marker(paths)
  local expected, unusable = expected_tools(paths, marker)
  local installed = tool_paths(paths)
  for _, name in ipairs({ 'tomorivictl', 'manager.lua', unpack(HELPERS) }) do
    local path = installed[name]
    local label = name == 'tomorivictl' and 'launcher' or 'installer file ' .. name
    local actual = file_hash(path)
    if actual and expected and not unusable and expected[name] then
      report(actual == expected[name], label, 'modified: ' .. path)
    elseif actual and marker:find(actual, 1, true) then
      report(true, label)
    elseif actual and name == 'manager.lua' and unusable then
      report(false, label, 'cannot be verified because release ' .. unusable .. ' is missing or modified')
    elseif actual and name == 'manager.lua' then
      say('note  %s: this installation has no record of it', label)
    else
      report(false, label, 'missing or modified: ' .. path)
    end
  end
  if not on_path(paths.bin) then
    say('note  %s is not on PATH', paths.bin)
  end
  if not healthy then
    fail('problems were found')
  end
end

local function rollback()
  local paths = resolve_paths()
  require_installation(paths)
  local target
  transaction(paths, function()
    local current = require_installation(paths)
    target = linked_release(paths.previous)
    if not target or target == current then
      fail('there is no previous release to roll back to')
    end
    if release_state(paths, target) ~= 'ok' then
      fail('previous release is missing or modified: %s', target)
    end
    smoke_test(paths.releases .. '/' .. target)
    link_tracked(paths.current, 'releases/' .. target)
    link_tracked(paths.previous, 'releases/' .. current)
  end)
  say('Rolled back to tomori.vim %s.', target)
end

local commands = {
  install = install,
  -- Lets install.sh reject bad options before the setup screens open.
  validate = function(...)
    parse_options({ ... })
  end,
  version = version,
  channel = channel,
  update = update,
  status = status,
  doctor = doctor,
  rollback = rollback,
}

local command = commands[arg[1]]
if not command then
  io.stderr:write('tomori.vim: run install.sh or "tomorivictl help"\n')
  vim.cmd.cquit(2)
end
local ok, err = xpcall(command, function(err)
  return type(err) == 'table' and err or { message = debug.traceback(err) }
end, unpack(arg, 2))
if not ok then
  -- Messages can quote paths and program output, which may hold terminal codes.
  local message = tostring(type(err) == 'table' and err.message or err)
  message = message:gsub('[%z\1-\8\11-\31\127]', ''):gsub('\194[\128-\159]', '')
  io.stderr:write('tomori.vim: ', message, '\n')
  -- Unlike os.exit(), :cquit removes Neovim's socket and temporary directory.
  vim.cmd.cquit(type(err) == 'table' and err.status or 1)
end
