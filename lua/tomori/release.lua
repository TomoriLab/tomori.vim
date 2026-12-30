-- Version details and user-initiated updates. Opening the screen only reads local
-- state. The network is used by the check and install actions, through the installed
-- launcher, and an installation needs a confirmation for one exact release.
local mouse = require('tomori.ui.mouse')

local M = {}

local NAMESPACE = vim.api.nvim_create_namespace('tomori_release')
local MARKER = 'tomori.vim managed directory v1\n'
local MAX_WIDTH = 80
local MAX_RESPONSE = 65536
-- Milliseconds. The local query must not hang, while a download can be slow.
local TIMEOUT = { version = 15000, channel = 15000, check = 120000, apply = 600000 }
local CHANNELS = { 'stable', 'preview', 'snapshot' }
-- The lowest prerelease stage that the preview channel accepts.
local STAGES = { 'alpha', 'beta', 'rc' }
local CHANNEL_LABELS = {
  stable = 'stable: finished releases only',
  preview = 'preview: also prereleases, from a stage chosen next',
  snapshot = 'snapshot: also snapshot releases',
  cancel = 'Cancel',
}
local STAGE_LABELS = {
  alpha = 'Alpha: stable, rc, beta, alpha and preview releases',
  beta = 'Beta: stable, rc and beta releases',
  rc = 'RC: stable and rc releases',
  cancel = 'Cancel',
}
local HINTS = {
  ' Enter select   c check   u update   h channel   q close ',
  ' c check  u update  h channel  q close ',
  ' q close ',
}

-- The release that this process runs, recorded once at startup.
local running
-- The check or installation in progress. An installation outlives the window.
local operation
-- Holds the open window's state, or nil while the window is closed.
local view

-- Release data --------------------------------------------------------------------

-- Versions are only displayed and passed on here. The launcher validates them fully.
local function is_version(text)
  return type(text) == 'string'
    and #text <= 128
    and (text:find('^%d+%.%d+%.%d+$') or text:find('^%d+%.%d+%.%d+%-[%w.-]+$')) ~= nil
end

local function is_commit(text)
  return type(text) == 'string' and (#text == 40 or #text == 64) and not text:find('[^0-9a-f]')
end

---Return the build of a release directory name, such as 0.1.0-0123456789ab.
local function build_of(id)
  local build = type(id) == 'string' and id:match('^%d[%w.-]*%-(%x+)$')
  return build and #build == 12 and build or nil
end

local function read_start(path, size)
  local stat = vim.uv.fs_lstat(path)
  local file = stat and stat.type == 'file' and io.open(path, 'rb')
  if not file then
    return nil
  end
  local data = file:read(size)
  file:close()
  return data
end

local function describe_running()
  -- Links are resolved, because "current" can point to another release later.
  local source = debug.getinfo(1, 'S').source:sub(2)
  local module = vim.uv.fs_realpath(source) or vim.fs.abspath(source)
  local path = vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(module)))
  local version = vim.trim(read_start(path .. '/lua/tomori/VERSION', 256) or '')
  local id = vim.fs.basename(path)
  local managed = vim.fs.basename(vim.fs.dirname(path)) == 'releases' and build_of(id) ~= nil
  return {
    version = is_version(version) and version or nil,
    path = path,
    id = managed and id or nil,
    build = managed and build_of(id) or nil,
  }
end

---Return the details of the release this editor runs. It does not change after an
---update: { version?, path, id?, build? }. A source checkout has no id or build.
function M.running()
  running = running or describe_running()
  return vim.deepcopy(running)
end

---Return { root, launcher }, or nil and the reason why updates are unavailable.
local function installation()
  local current = M.running()
  local root = vim.fs.dirname(vim.fs.dirname(current.path))
  local marker = current.id and read_start(root .. '/.tomori-managed', MAX_RESPONSE)
  if not marker or not vim.startswith(marker, MARKER) then
    return nil, 'This editor runs from a source checkout. Update the checkout itself, for example with Git.'
  end
  local home, data = vim.env.HOME, vim.env.XDG_DATA_HOME
  if not home or home:sub(1, 1) ~= '/' then
    return nil, 'Updates are unavailable: HOME is not an absolute path.'
  end
  data = data and data ~= '' and data or home .. '/.local/share'
  -- The launcher finds its installation through the environment.
  if vim.uv.fs_realpath(data .. '/tomori-vim') ~= root then
    return nil, 'Updates are unavailable: this release does not belong to the installation in ' .. data .. '.'
  end
  local launcher = home .. '/.local/bin/tomorivictl'
  local contents = read_start(launcher, MAX_RESPONSE)
  if not contents or not vim.uv.fs_access(launcher, 'X') then
    return nil, 'Updates are unavailable: the launcher is missing or not executable: ' .. launcher
  end
  -- The marker records the hash of every launcher written by the installer.
  if not marker:find(vim.fn.sha256(contents), 1, true) then
    return nil, 'Updates are unavailable: the launcher was modified: ' .. launcher
  end
  return { root = root, launcher = launcher }
end

-- Launcher processes --------------------------------------------------------------

-- Launcher output includes data from a remote repository, so it is never shown raw.
local function clean(text)
  return vim.fn.strtrans(text)
end

local function failure(result, timeout)
  if result.code == 124 then
    return ('The launcher did not finish within %d seconds.'):format(timeout / 1000)
  end
  local lines = {}
  for line in vim.gsplit(vim.trim(result.stderr or ''):sub(1, 600), '\n', { trimempty = true }) do
    lines[#lines + 1] = clean((line:gsub('^tomori%.vim: ', '')))
  end
  if #lines > 0 then
    return table.concat(lines, '\n')
  end
  return ('The launcher failed with status %d.'):format(result.code)
end

---Run a management command without a shell. The callback receives a decoded object, or
---nil and a message.
local function run(install, arguments, timeout, callback)
  local command = vim.list_extend({ install.launcher }, arguments)
  local options = { cwd = install.root, text = true, timeout = timeout }
  local ok, process = pcall(vim.system, command, options, vim.schedule_wrap(function(result)
    if result.code ~= 0 or result.signal ~= 0 then
      return callback(nil, failure(result, timeout))
    end
    local output = result.stdout or ''
    local decoded, value = pcall(vim.json.decode, output, { luanil = { object = true } })
    if #output > MAX_RESPONSE or not decoded or type(value) ~= 'table' then
      return callback(nil, 'The launcher returned an unexpected response.')
    end
    callback(value)
  end))
  if ok then
    return process
  end
  vim.schedule(function()
    callback(nil, 'The launcher could not be started: ' .. clean(tostring(process)))
  end)
end

---Return the channel of a response with its stage, such as "preview (beta)", or nil when
---either is not usable. Comparing this text detects a change of the stage alone.
local function channel_of(value)
  if value.channel == 'preview' then
    return vim.list_contains(STAGES, value.stage) and ('preview (%s)'):format(value.stage) or nil
  end
  return value.stage == nil and vim.list_contains(CHANNELS, value.channel) and value.channel or nil
end

---Return a checked copy of an update result, or nil when a field is not usable.
local function parse_check(value)
  local channel = channel_of(value)
  if not channel then
    return nil
  end
  if value.status == 'no-releases' then
    return { status = value.status, channel = channel }
  end
  if not vim.list_contains({ 'available', 'current', 'ahead' }, value.status) or not is_version(value.candidate) then
    return nil
  end
  if value.status == 'available' then
    local complete = is_commit(value.commit)
      and value.tag == 'v' .. value.candidate
      and type(value.source) == 'string'
      and value.source ~= ''
    if not complete then
      return nil
    end
  end
  return {
    status = value.status,
    channel = channel,
    version = value.candidate,
    commit = value.commit,
    tag = value.tag,
    source = value.source,
  }
end

-- Window --------------------------------------------------------------------------

local function define_highlights()
  local links = {
    TomoriReleaseSection = 'Title',
    TomoriReleaseLabel = 'Comment',
    TomoriReleaseAction = 'Function',
    TomoriReleaseOk = 'DiagnosticOk',
    TomoriReleaseWarn = 'DiagnosticWarn',
    TomoriReleaseError = 'DiagnosticError',
  }
  for name, target in pairs(links) do
    vim.api.nvim_set_hl(0, name, { link = target, default = true })
  end
end

-- Wraps at spaces and splits longer words, such as paths.
local function wrap(text, width)
  local lines = {}
  while vim.fn.strchars(text) > width do
    local line = vim.fn.strcharpart(text, 0, width)
    line = line:match('^(.*%S)%s+%S*$') or line
    lines[#lines + 1] = line
    text = text:sub(#line + 1):gsub('^%s+', '')
  end
  lines[#lines + 1] = text
  return lines
end

local function actions()
  if not view.install or operation then
    return {}
  end
  local list = { { id = 'check', key = 'c', label = 'Check for updates (uses the network)' } }
  if view.update and view.update.status == 'available' then
    list[2] = { id = 'update', key = 'u', label = ('Review and install %s'):format(view.update.version) }
  end
  list[#list + 1] = { id = 'channel', key = 'h', label = 'Change the release channel' }
  return list
end

local function update_status()
  local update = view.update
  if operation then
    if operation.kind == 'channel' then
      return ('Saving the %s channel...'):format(operation.version), 'TomoriReleaseWarn'
    end
    return operation.kind == 'check' and 'Checking for updates...' or ('Installing %s...'):format(operation.version),
      'TomoriReleaseWarn'
  elseif not view.install then
    return view.unavailable
  elseif not update then
    return 'Not checked. Tomori never checks on its own.'
  elseif update.status == 'available' then
    return update.version .. ' is available.', 'TomoriReleaseOk'
  elseif update.status == 'current' then
    return 'The latest release is installed.', 'TomoriReleaseOk'
  elseif update.status == 'ahead' then
    return ('The installed version is newer than the latest release, %s.'):format(update.version)
  end
  return ('The source has no releases yet on the %s channel.'):format(update.channel)
end

local function needs_restart()
  return view.installed ~= nil and view.installed.release ~= running.id
end

-- Builds the buffer content and maps the line of each action to its identifier.
local function build(width)
  local lines, marks, rows = {}, {}, {}
  local function add(text, group, first)
    lines[#lines + 1] = text
    if group then
      marks[#marks + 1] = { line = #lines, from = first or 0, to = #text, group = group }
    end
  end
  local function paragraph(text, group)
    for line in vim.gsplit(text, '\n', { trimempty = true }) do
      for _, part in ipairs(wrap(clean(line), math.max(1, width - 3))) do
        add('  ' .. part, group)
      end
    end
  end
  local function field(label, value)
    for index, part in ipairs(wrap(clean(value), math.max(1, width - 13))) do
      add(('  %-9s '):format(index == 1 and label or '') .. part)
      marks[#marks + 1] = { line = #lines, from = 0, to = 12, group = 'TomoriReleaseLabel' }
    end
  end

  add(' Running', 'TomoriReleaseSection')
  field('Version', running.version or 'unknown')
  field('Build', running.build or 'source checkout')
  field('Path', vim.fn.fnamemodify(running.path, ':~'))
  if view.install then
    add('')
    add(' Installed', 'TomoriReleaseSection')
    if view.installed then
      field('Version', view.installed.version)
      field('Build', view.installed.build)
      if view.installed.commit then
        field('Commit', view.installed.commit)
      end
    else
      paragraph(view.installed_problem or 'Reading...', view.installed_problem and 'TomoriReleaseError')
    end
    if needs_restart() then
      paragraph(
        ('Restart required: quit with :qa and run tomorivictl again to use %s.'):format(view.installed.release),
        'TomoriReleaseWarn'
      )
      paragraph('To return to the previous release, run: tomorivictl rollback', 'TomoriReleaseLabel')
    end
  end

  add('')
  add(' Updates', 'TomoriReleaseSection')
  if view.install then
    field('Channel', view.channel or 'unknown')
  end
  paragraph(update_status())
  if view.update then
    field('Checked', view.update.channel .. ' channel')
  end
  if view.update and view.update.status == 'available' then
    field('Source', view.update.source)
    field('Tag', view.update.tag)
    field('Commit', view.update.commit)
  end
  if view.notice then
    paragraph(view.notice, view.is_error and 'TomoriReleaseError' or 'TomoriReleaseOk')
  end
  local list = actions()
  if #list > 0 then
    add('')
  end
  for _, action in ipairs(list) do
    add(('  [%s] %s'):format(action.key, action.label), 'TomoriReleaseAction', 2)
    rows[#lines] = action.id
  end
  return lines, marks, rows
end

local function layout(line_count)
  local columns, screen_lines = vim.o.columns, vim.o.lines - vim.o.cmdheight
  local bordered = columns >= 24 and screen_lines >= 6
  local frame = bordered and 2 or 0
  local width = math.max(1, math.min(MAX_WIDTH, columns - frame))
  local height = math.max(1, math.min(line_count, screen_lines - frame))
  local config = {
    relative = 'editor',
    style = 'minimal',
    width = width,
    height = height,
    row = math.max(0, math.floor((screen_lines - height - frame) / 2)),
    col = math.max(0, math.floor((columns - width - frame) / 2)),
    border = bordered and 'rounded' or 'none',
    zindex = 60,
  }
  if bordered then
    config.title = ' Version '
    config.footer = HINTS[#HINTS]
    for _, hint in ipairs(view.install and HINTS or {}) do
      if #hint <= width then
        config.footer = hint
        break
      end
    end
  end
  return config
end

local function render()
  if not view then
    return
  end
  local line = view.window and vim.api.nvim_win_get_cursor(view.window)[1] or 1
  local top = view.window and vim.fn.line('w0', view.window) or 1
  -- Actions are hidden during an operation. Afterwards the cursor returns to the one
  -- it was on, unless it was moved in the meantime.
  local wanted = view.rows[line] or (line == view.parked and view.wanted) or nil
  local lines, marks, rows = build(layout(1).width)
  view.rows = rows

  vim.bo[view.buffer].modifiable = true
  vim.api.nvim_buf_set_lines(view.buffer, 0, -1, false, lines)
  vim.bo[view.buffer].modifiable = false
  vim.api.nvim_buf_clear_namespace(view.buffer, NAMESPACE, 0, -1)
  for _, mark in ipairs(marks) do
    vim.api.nvim_buf_set_extmark(view.buffer, NAMESPACE, mark.line - 1, mark.from, {
      end_col = mark.to,
      hl_group = mark.group,
    })
  end

  local config = layout(#lines)
  if not view.window then
    view.window = vim.api.nvim_open_win(view.buffer, true, config)
    vim.wo[view.window][0].wrap = false
    vim.wo[view.window][0].scrolloff = 0
    vim.wo[view.window][0].cursorline = true
    wanted = 'check'
  else
    vim.api.nvim_win_set_config(view.window, config)
  end
  line = math.min(line, #lines)
  for row, id in pairs(rows) do
    if id == wanted then
      line = row
    end
  end
  view.wanted, view.parked = wanted, line
  mouse.show_row(view.window, line, 0, top)
end

local function set_notice(message, is_error)
  if view then
    view.notice, view.is_error = message, is_error or false
    render()
  elseif message then
    vim.notify('Tomori: ' .. message, is_error and vim.log.levels.ERROR or vim.log.levels.INFO)
  end
end

local function close()
  local window, origin = view.window, view.origin
  vim.api.nvim_win_close(window, true)
  if vim.api.nvim_win_is_valid(origin) then
    vim.api.nvim_set_current_win(origin)
  end
end

-- Operations ----------------------------------------------------------------------

-- Reads the active release, which another process may have changed.
local function read_installed()
  local target = view
  if not target or not target.install then
    return
  end
  local query = {}
  target.query = query
  run(target.install, { 'version', '--json' }, TIMEOUT.version, function(value, problem)
    if view ~= target or target.query ~= query then
      return
    end
    local build = value and build_of(value.release)
    if value and not (build and value.build == build and is_version(value.version)) then
      value, problem = nil, 'The launcher returned an unexpected response.'
    end
    target.installed_problem = problem
    target.installed = value
      and {
        version = value.version,
        release = value.release,
        build = build,
        commit = is_commit(value.commit) and value.commit or nil,
      }
    target.channel = value and channel_of(value)
    -- Another process can change the channel or its stage, which needs a new check.
    if value and target.update and target.update.channel ~= target.channel then
      target.update = nil
      target.notice, target.is_error = 'The release channel changed. Check for updates again.', true
    end
    render()
  end)
end

local function start(install, kind, version, arguments, finish)
  local current = { kind = kind, version = version }
  operation = current
  set_notice(nil)
  current.process = run(install, arguments, TIMEOUT[kind], function(value, problem)
    -- A cancelled check may still deliver its result.
    if operation == current then
      operation = nil
      finish(value, problem)
    end
  end)
end

local function check()
  if operation then
    return
  end
  if not view.install then
    return set_notice(nil)
  end
  view.update = nil
  start(view.install, 'check', nil, { 'update', '--check', '--json' }, function(value, problem)
    local update = value and parse_check(value)
    if update then
      view.update = update
    end
    set_notice(not update and (problem or 'The launcher returned an unexpected response.') or nil, true)
    read_installed()
  end)
end

local function finish_update(update, value, problem)
  local applied = value
    and (value.status == 'updated' or value.status == 'current')
    and value.candidate == update.version
    and value.commit == update.commit
  if applied then
    if view then
      view.update = nil
    end
    set_notice(('Installed %s. Restart Tomori to use it.'):format(update.version))
  else
    problem = problem or 'The launcher returned an unexpected response. Check the installed version.'
    set_notice(('%s was not confirmed as installed.\n%s'):format(update.version, problem), true)
  end
  read_installed()
end

local function install_update()
  local target, update = view, view.update
  if operation or not update or update.status ~= 'available' then
    return
  end
  local message = table.concat({
    ('Install tomori.vim %s?'):format(update.version),
    '',
    'Installed: ' .. (view.installed and view.installed.version or 'unknown'),
    'Channel:   ' .. update.channel,
    'Source:    ' .. clean(update.source),
    'Tag:       ' .. update.tag,
    'Commit:    ' .. update.commit,
    '',
    'This downloads exactly this commit. Its tag must be signed by a key listed in',
    'allowed_signers in your settings directory, or nothing is installed. Settings and',
    'profile are kept, and this editor stays on its version until you restart it.',
  }, '\n')
  -- Cancel is the default, so a stray Enter never starts an installation.
  local answer = vim.fn.confirm(message, '&Install\n&Cancel', 2, 'Question')
  if view ~= target or view.update ~= update or operation then
    return
  end
  if answer ~= 1 then
    return set_notice('Nothing was installed.')
  end
  local arguments = { 'update', '--version', update.version, '--commit', update.commit, '--yes', '--json' }
  -- Another process can change the channel or its stage after the check, even while the
  -- question is open. Both are read again, so that an outdated result is never installed.
  start(target.install, 'version', update.version, { 'version', '--json' }, function(value, problem)
    if not value or channel_of(value) ~= update.channel then
      if view then
        view.update = nil
      end
      problem = problem or 'The release channel changed. Check for updates again.'
      set_notice('Nothing was installed.\n' .. problem, true)
      return read_installed()
    end
    start(target.install, 'apply', update.version, arguments, function(result, failed)
      finish_update(update, result, failed)
    end)
  end)
end

local function save_channel(name, stage)
  local channel = channel_of({ channel = name, stage = stage })
  local arguments = { 'channel', 'set', name, stage }
  table.insert(arguments, '--json')
  -- A result for the old channel must not be offered, even when saving fails.
  view.update = nil
  start(view.install, 'channel', channel, arguments, function(value, problem)
    if value and channel_of(value) == channel then
      if view then
        view.channel = channel
      end
      set_notice(('The release channel is now %s. Nothing was checked.'):format(channel))
    else
      problem = problem or 'The launcher returned an unexpected response.'
      set_notice(('The %s channel was not confirmed as saved.\n%s'):format(channel, problem), true)
    end
    read_installed()
  end)
end

-- Offers the items and Cancel. Only a valid answer for the same open window is passed on.
local function choose(prompt, items, labels, is_selected, callback)
  local target = view
  vim.ui.select(vim.list_extend({ unpack(items) }, { 'cancel' }), {
    prompt = prompt,
    format_item = function(item)
      return labels[item] .. (item ~= 'cancel' and is_selected(item) and ' (selected)' or '')
    end,
  }, function(item)
    if view ~= target then
      return
    end
    -- Another command can start an operation while the menu is open.
    if operation or not vim.list_contains(items, item) then
      return set_notice('The release channel was not changed.')
    end
    callback(item)
  end)
end

local function select_channel()
  if operation or not view.install then
    return
  end
  local saved = view.channel or ''
  choose('Release channel', CHANNELS, CHANNEL_LABELS, function(name)
    return vim.startswith(saved, name)
  end, function(name)
    if name ~= 'preview' then
      return save_channel(name)
    end
    -- Clears the first menu, which would otherwise stay above the second one.
    vim.cmd.redraw()
    choose('Lowest preview stage', STAGES, STAGE_LABELS, function(stage)
      return channel_of({ channel = name, stage = stage }) == saved
    end, function(stage)
      save_channel(name, stage)
    end)
  end)
end

local ACTIONS = { check = check, update = install_update, channel = select_channel }

local function set_keymaps()
  local function map(keys, action, description)
    for _, key in ipairs(keys) do
      vim.keymap.set('n', key, action, { buffer = view.buffer, nowait = true, silent = true, desc = description })
    end
  end
  map({ '<CR>', '<Space>' }, function()
    local id = view.rows[vim.api.nvim_win_get_cursor(view.window)[1]]
    if id then
      ACTIONS[id]()
    end
  end, 'Run the selected action')
  map({ 'c' }, check, 'Check for updates')
  map({ 'u' }, install_update, 'Review and install the update')
  map({ 'h' }, select_channel, 'Change the release channel')
  map({ 'q', '<Esc>' }, close, 'Close')
end

local function set_mouse()
  local function move(line)
    line = math.max(1, math.min(vim.api.nvim_buf_line_count(view.buffer), line))
    mouse.show_row(view.window, line, 0, vim.fn.line('w0', view.window))
  end
  mouse.attach(view.buffer, {
    hit = function(line)
      local id = view.rows[line]
      return id and { id = id, line = line }
    end,
    press = function(target)
      move(target.line)
      -- A finished operation can move the rows while the button is held.
      return function()
        if view.rows[target.line] == target.id then
          ACTIONS[target.id]()
        end
      end
    end,
    wheel = function(step)
      move(vim.api.nvim_win_get_cursor(view.window)[1] + step)
    end,
  })
end

local function set_autocmds()
  local group = vim.api.nvim_create_augroup('TomoriReleaseWindow', { clear = true })
  vim.api.nvim_create_autocmd('VimResized', { group = group, callback = render })
  -- Closing the window by any route cancels a check. An installation continues,
  -- because its result matters even without the window.
  vim.api.nvim_create_autocmd('BufWipeout', {
    group = group,
    buffer = view.buffer,
    callback = function()
      vim.api.nvim_create_augroup('TomoriReleaseWindow', { clear = true })
      view = nil
      if operation and operation.kind == 'check' then
        local process = operation.process
        operation = nil
        if process then
          process:kill('sigterm')
        end
      end
    end,
  })
end

---Show the running and installed versions. This never uses the network.
function M.open()
  if view then
    vim.api.nvim_set_current_win(view.window)
    return
  end
  M.running()
  define_highlights()
  local install, unavailable = installation()
  view = {
    install = install,
    unavailable = unavailable,
    rows = {},
    origin = vim.api.nvim_get_current_win(),
    buffer = vim.api.nvim_create_buf(false, true),
  }
  vim.bo[view.buffer].bufhidden = 'wipe'
  vim.bo[view.buffer].filetype = 'tomori-release'
  set_keymaps()
  set_mouse()
  render()
  set_autocmds()
  read_installed()
end

---Open the screen and check for a newer release. Nothing is installed.
function M.check()
  M.open()
  check()
end

function M.setup()
  -- A checkout can change on disk while the editor runs, so this is read now.
  M.running()
  vim.api.nvim_create_user_command('TomoriVersion', M.open, { desc = 'Show version details', force = true })
  vim.api.nvim_create_user_command('TomoriUpdate', function(command)
    if command.args ~= '' and command.args ~= 'check' then
      require('tomori.core.window').warn('the only argument of :TomoriUpdate is "check"')
      return
    end
    M.check()
  end, {
    nargs = '?',
    complete = function()
      return { 'check' }
    end,
    desc = 'Check for a newer release',
    force = true,
  })
  vim.keymap.set('n', '<leader>uv', '<Cmd>TomoriVersion<CR>', { desc = 'Version and updates' })
end

return M
