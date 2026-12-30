-- Covers the version screen, the update check and confirmed installations. A child
-- editor runs a copied release whose launcher is a script that only prints prepared
-- responses, so neither the network nor a real installation can be reached.
assert(vim.uv.os_homedir() ~= vim.uv.os_get_passwd().homedir, 'refusing to run in the real home directory')

local BUILD, NEXT_BUILD = '0123456789ab', 'ba9876543210'
local COMMIT = ('c'):rep(40)
local SOURCE = 'https://example.invalid/tomori.vim.git'
local LAUNCHER = [[#!/bin/sh
printf '%s\n' "$*" >>"$HOME/calls"
name=$1
case " $* " in
  *' --check '*) name=check ;;
esac
trap 'printf "stopped\n" >>"$HOME/calls"; exit 143' TERM
while [ -e "$HOME/hold-$name" ]; do sleep 0.02; done
if [ -e "$HOME/$name.error" ]; then
  cat "$HOME/$name.error" >&2
  exit 1
fi
cat "$HOME/$name.json"
]]

local scratch = vim.fn.tempname()
local home = scratch .. '/home dir'
local data = scratch .. '/data dir'
local root = data .. '/tomori-vim'
local release = root .. '/releases/0.1.0-' .. BUILD
local launcher = home .. '/.local/bin/tomorivictl'

local function write(path, text, mode)
  vim.fn.mkdir(vim.fs.dirname(path), 'p')
  local file = assert(io.open(path, 'wb'))
  file:write(text)
  file:close()
  assert(vim.uv.fs_chmod(path, mode or 420))
end
local function read(path)
  local file = assert(io.open(path, 'rb'))
  local text = file:read('*a')
  file:close()
  return text
end
local function respond(name, value)
  vim.uv.fs_unlink(home .. '/' .. name .. '.error')
  write(home .. '/' .. name .. '.json', type(value) == 'string' and value or vim.json.encode(value))
end
local function calls()
  local path = home .. '/calls'
  return vim.uv.fs_stat(path) and vim.split(read(path), '\n', { trimempty = true }) or {}
end
local function forget_calls()
  vim.uv.fs_unlink(home .. '/calls')
end
local function eventually(condition, label)
  if not vim.wait(5000, condition, 10) then
    error(type(label) == 'function' and label() or label)
  end
end
local function equal(expected, actual, label)
  assert(vim.deep_equal(expected, actual),
    ('%s: expected %s, got %s'):format(label, vim.inspect(expected), vim.inspect(actual)))
end

-- The copy holds the same files as an installed release, below another data directory.
local module = assert(vim.api.nvim_get_runtime_file('lua/tomori/init.lua', false)[1])
local source = vim.fn.fnamemodify(module, ':h:h:h')
local function copy_release(target)
  for path, kind in vim.fs.dir(source .. '/lua', { depth = math.huge }) do
    if kind == 'file' then
      write(target .. '/lua/' .. path, read(source .. '/lua/' .. path))
    end
  end
  write(target .. '/init.lua', read(source .. '/init.lua'))
  write(target .. '/lua/tomori/VERSION', '0.1.0\n')
end

local child
local function lua(code, ...)
  return vim.rpcrequest(child, 'nvim_exec_lua', code, { ... })
end
local function start(directory)
  local environment = {
    HOME = home,
    PATH = vim.env.PATH,
    LANG = 'C.UTF-8',
    TERM = 'xterm-256color',
    TMPDIR = scratch,
    NVIM_APPNAME = 'tomori-vim',
    NVIM_LOG_FILE = '/dev/null',
    XDG_CONFIG_HOME = home .. '/.config',
    XDG_DATA_HOME = data,
    XDG_STATE_HOME = scratch .. '/state',
    XDG_CACHE_HOME = scratch .. '/cache',
  }
  child = vim.fn.jobstart(
    { vim.v.progpath, '--embed', '--headless', '-n', '-i', 'NONE', '-u', directory .. '/init.lua' },
    { rpc = true, cwd = home, env = environment, clear_env = true }
  )
  assert(child > 0, 'the child editor did not start')
  vim.rpcrequest(child, 'nvim_ui_attach', 100, 40, { rgb = true })
  lua([[
    notices, prompts, answer = {}, {}, 2
    vim.notify = function(message) table.insert(notices, message) end
    ask = vim.fn.confirm
    vim.fn.confirm = function(message, _, default)
      table.insert(prompts, { message, default })
      return answer
    end
  ]])
end
local function stop()
  vim.fn.jobstop(child)
  vim.fn.jobwait({ child }, 2000)
end
local function screen()
  return lua([[return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '\n')]])
end
local function shows(text)
  eventually(function()
    return screen():find(text, 1, true) ~= nil
  end, function()
    return ('missing "%s" in:\n%s'):format(text, screen())
  end)
end
local function hides(text)
  assert(not screen():find(text, 1, true), ('unexpected "%s" in:\n%s'):format(text, screen()))
end
local function settle()
  vim.wait(40, function()
    return false
  end, 5)
end
local function input(keys)
  vim.rpcrequest(child, 'nvim_input', keys)
  settle()
end
local function mouse(button, action, place)
  vim.rpcrequest(child, 'nvim_input_mouse', button, action, '', 0, place[1], place[2])
  settle()
end
local function click(place)
  mouse('left', 'press', place)
  mouse('left', 'release', place)
end
local function at(text)
  local place = lua([[local text = ...
    for line, content in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
      local column = content:find(text, 1, true)
      if column then
        local position = vim.fn.screenpos(0, line, column)
        return { position.row - 1, position.col - 1 }
      end
    end]], text)
  assert(type(place) == 'table' and place[1] >= 0, text .. ' is not visible')
  return place
end

local VERSION_CALL, CHECK_CALL = 'version --json', 'update --check --json'
local APPLY_CALL = 'update --version 0.2.0 --commit ' .. COMMIT .. ' --yes --json'
local installed = { version = '0.1.0', release = '0.1.0-' .. BUILD, build = BUILD, channel = 'stable' }
local available = {
  status = 'available',
  current = '0.1.0',
  candidate = '0.2.0',
  commit = COMMIT,
  tag = 'v0.2.0',
  source = SOURCE,
  channel = 'stable',
}
local function with(changes)
  return vim.tbl_extend('force', available, changes)
end

local ok, message = xpcall(function()
  copy_release(release)
  write(launcher, LAUNCHER, 493)
  write(root .. '/.tomori-managed', 'tomori.vim managed directory v1\n' .. vim.fn.sha256(LAUNCHER) .. '\n')
  assert(vim.uv.fs_symlink('releases/0.1.0-' .. BUILD, root .. '/current'))
  respond('version', installed)
  respond('check', available)
  respond('update', with({ status = 'updated' }))
  start(root .. '/current')

  -- Startup runs nothing. The screen reads the installed release and never checks.
  settle()
  equal({}, calls(), 'startup')
  equal({ version = '0.1.0', path = release, id = '0.1.0-' .. BUILD, build = BUILD },
    lua([[return require('tomori.release').running()]]), 'the running release')
  input('<Space>uv')
  equal('tomori-release', lua('return vim.bo.filetype'), 'the shortcut')
  shows('Not checked.')
  eventually(function()
    return not screen():find('Reading', 1, true)
  end, 'the installed release was not read')
  shows(BUILD)
  hides('Restart required')
  hides('[u]')
  input('u')
  equal({ VERSION_CALL }, calls(), 'opening the screen')
  input('q')
  equal('', lua('return vim.bo.filetype'), 'closing the screen')
  lua([[vim.cmd('Settings')]])
  input('v')
  equal('tomori-release', lua('return vim.bo.filetype'), 'the settings tool')
  input('<Esc>')

  -- A check only reports. The mouse and the keyboard start it on purpose.
  lua([[vim.cmd('TomoriVersion')]])
  local button = at('Check for updates')
  mouse('left', 'press', button)
  mouse('left', 'drag', { button[1] - 1, button[2] })
  mouse('left', 'release', button)
  mouse('wheel', 'up', button)
  mouse('wheel', 'down', button)
  click(at('Not checked.'))
  shows('Not checked.')
  assert(not vim.list_contains(calls(), CHECK_CALL), 'a cancelled click started a check')
  click(at('Check for updates'))
  shows('0.2.0 is available.')
  shows(SOURCE)
  shows(COMMIT)
  equal(0, lua('return #prompts'), 'a check asked to install')
  assert(not vim.list_contains(calls(), APPLY_CALL), 'a check installed the release')

  -- Installing needs an explicit answer, and Cancel is the default.
  click(at('Review and install'))
  shows('Nothing was installed.')
  local prompt = lua('return prompts[1]')
  assert(prompt[2] == 2, 'Cancel is not the default')
  for _, text in ipairs({ '0.2.0', SOURCE, 'v0.2.0', COMMIT }) do
    assert(prompt[1]:find(text, 1, true), prompt[1])
  end
  lua('stub, vim.fn.confirm = vim.fn.confirm, ask')
  input('u')
  equal('r?', vim.rpcrequest(child, 'nvim_get_mode').mode, 'the confirmation')
  input('<CR>')
  shows('Nothing was installed.')
  lua('vim.fn.confirm = stub')
  assert(not vim.list_contains(calls(), APPLY_CALL), 'a cancelled installation ran')

  -- An approved installation passes the exact release, and a second one cannot start.
  forget_calls()
  write(home .. '/hold-update', '')
  lua('answer = 1')
  input('u')
  shows('Installing 0.2.0...')
  input('uc')
  lua([[vim.cmd('TomoriUpdate')]])
  input('q')
  lua([[vim.cmd('TomoriVersion')]])
  shows('Installing 0.2.0...')
  hides('[c]')
  eventually(function()
    return vim.list_contains(calls(), APPLY_CALL)
  end, 'the installation did not start')
  respond('version', { version = '0.2.0', release = '0.2.0-' .. NEXT_BUILD, build = NEXT_BUILD, commit = COMMIT })
  vim.uv.fs_unlink(home .. '/hold-update')
  shows('Installed 0.2.0. Restart Tomori')
  shows('Restart required')
  shows('tomorivictl rollback')
  shows(NEXT_BUILD)
  shows(BUILD)
  hides('[u]')
  equal({ APPLY_CALL }, vim.tbl_filter(function(call)
    return call:find('update', 1, true) ~= nil
  end, calls()), 'the installation')
  equal('0.1.0', lua([[return require('tomori.release').running().version]]), 'the version still running')
  input('q')

  -- The result of an installation is reported even after the window was closed.
  respond('version', installed)
  lua([[vim.cmd('TomoriUpdate check')]])
  shows('0.2.0 is available.')
  write(home .. '/hold-update', '')
  input('u')
  input('q')
  lua('notices = {}')
  write(home .. '/update.error', 'tomori.vim: untrusted \27[31msignature\n')
  vim.uv.fs_unlink(home .. '/hold-update')
  eventually(function()
    return lua('return #notices') == 1
  end, 'the failure was not reported')
  local notice = lua('return notices[1]')
  assert(notice:find('untrusted ^[[31msignature', 1, true), notice)

  -- A mismatched response is never reported as success.
  respond('update', with({ status = 'updated', commit = ('d'):rep(40) }))
  lua([[vim.cmd('TomoriUpdate')]])
  shows('0.2.0 is available.')
  input('u')
  shows('was not confirmed as installed')
  input('q')

  -- Closing the window stops a check, and its late result is dropped.
  write(home .. '/hold-check', '')
  forget_calls()
  lua('notices = {}')
  lua([[vim.cmd('TomoriUpdate')]])
  shows('Checking for updates...')
  eventually(function()
    return vim.list_contains(calls(), CHECK_CALL)
  end, 'the check did not start')
  input('q')
  eventually(function()
    return vim.list_contains(calls(), 'stopped')
  end, 'closing did not stop the check')
  vim.uv.fs_unlink(home .. '/hold-check')
  lua([[vim.cmd('TomoriVersion')]])
  settle()
  shows('Not checked.')
  equal({}, lua('return notices'), 'a cancelled check')

  -- Other results, and responses that must not offer an installation.
  for _, case in ipairs({
    { { status = 'current', candidate = '0.1.0', channel = 'stable' }, 'The latest release is installed.' },
    { { status = 'ahead', candidate = '0.0.9', channel = 'stable' }, 'newer than the latest release, 0.0.9' },
    { { status = 'no-releases', channel = 'stable' }, 'no releases yet on the stable channel' },
    { with({ channel = vim.NIL }) },
    { with({ channel = 'nightly' }) },
    { with({ channel = 'preview' }) },
    { with({ channel = 'preview', stage = 'gamma' }) },
    { with({ stage = 'beta' }) },
    { with({ candidate = '1.0.0-rc.1', tag = 'v1.0.0-rc.1' }), '1.0.0-rc.1 is available.', true },
    { with({ candidate = '--yes', tag = 'v--yes' }) },
    { with({ candidate = '0.2.0\n', tag = 'v0.2.0\n' }) },
    { with({ candidate = '0.2.0+build', tag = 'v0.2.0+build' }) },
    { with({ tag = 'v0.3.0' }) },
    { with({ commit = COMMIT:sub(1, 12) }) },
    { with({ commit = COMMIT:upper() }) },
    { with({ source = 1 }) },
    { with({ status = 'updated' }) },
    { '[]' },
    { 'null' },
    { '{} trailing' },
    { '' },
    { with({ extra = ('x'):rep(70000) }) },
  }) do
    respond('check', case[1])
    input('c')
    shows(case[2] or 'unexpected response')
    if not case[3] then
      hides('[u]')
    end
  end
  write(home .. '/check.error', 'tomori.vim: cannot reach the source\n')
  input('c')
  shows('  cannot reach the source')
  respond('version', { version = '0.1.0', release = '../elsewhere', build = BUILD })
  input('q')
  lua([[vim.cmd('TomoriVersion')]])
  shows('unexpected response')
  hides('Restart required')

  -- The keyboard and the mouse change the channel. Only the local save runs, the old
  -- result is dropped, and leaving the menu keeps everything.
  local CHANNEL_CALL = 'channel set preview beta --json'
  local function on_channel(channel, stage)
    respond('version', vim.tbl_extend('force', installed, { channel = channel, stage = stage }))
    respond('channel', { channel = channel, stage = stage })
    respond('check', with({ channel = channel, stage = stage }))
  end
  local function menu(text)
    local row
    eventually(function()
      row = lua([[
        for row = 1, vim.o.lines do
          local line = {}
          for column = 1, vim.o.columns do
            line[column] = vim.fn.screenstring(row, column)
          end
          if table.concat(line):find(..., 1, true) then
            return row
          end
        end
      ]], text)
      return type(row) == 'number'
    end, text .. ' is not in the menu')
    return { row - 1, 4 }
  end
  on_channel('stable')
  input('q')
  lua([[vim.cmd('TomoriUpdate')]])
  shows('Checked   stable channel')
  settle()
  forget_calls()
  for _, keys in ipairs({ '<Esc>', '<CR>', '4<CR>' }) do
    input('h')
    menu('stable: finished releases only (selected)')
    input(keys)
    shows('The release channel was not changed.')
    shows('[u]')
  end
  equal({}, calls(), 'a cancelled channel change')
  for _, keys in ipairs({ '<Esc>', '<CR>', '4<CR>' }) do
    input('h2<CR>')
    menu('1: Alpha')
    input(keys)
    shows('The release channel was not changed.')
    shows('Channel   stable')
    shows('[u]')
  end
  equal({}, calls(), 'a cancelled stage')
  on_channel('preview', 'beta')
  input('h')
  menu('2: preview')
  input('2<CR>')
  menu('2: Beta: stable, rc and beta releases')
  input('2<CR>')
  shows('The release channel is now preview (beta). Nothing was checked.')
  shows('Channel   preview (beta)')
  hides('[u]')
  hides('0.2.0')
  settle()
  equal({ CHANNEL_CALL, VERSION_CALL }, calls(), 'a channel change')
  input('c')
  shows('Checked   preview (beta) channel')
  lua('prompts, answer = {}, 2')
  input('u')
  assert(lua('return prompts[1][1]'):find('Channel:   preview (beta)', 1, true), 'the prompt has no stage')

  -- The mouse works in both menus, which mark the saved channel and stage.
  settle()
  forget_calls()
  on_channel('preview', 'rc')
  click(at('Change the release channel'))
  click(menu('2: preview: also prereleases, from a stage chosen next (selected)'))
  menu('2: Beta: stable, rc and beta releases (selected)')
  click(menu('4: Cancel'))
  shows('The release channel was not changed.')
  shows('[u]')
  equal({}, calls(), 'a stage cancelled with the mouse')
  click(at('Change the release channel'))
  click(menu('2: preview'))
  click(menu('3: RC'))
  shows('The release channel is now preview (rc).')
  hides('[u]')
  settle()
  equal({ 'channel set preview rc --json', VERSION_CALL }, calls(), 'a stage change')
  forget_calls()
  on_channel('preview', 'alpha')
  input('h2<CR>1<CR>')
  shows('Channel   preview (alpha)')
  settle()
  equal({ 'channel set preview alpha --json', VERSION_CALL }, calls(), 'the alpha stage')
  on_channel('snapshot')
  click(at('Change the release channel'))
  click(menu('3: snapshot'))
  shows('The release channel is now snapshot.')
  hides('[u]')

  -- A failed or mismatched save is reported, and the old result is not offered.
  input('c')
  shows('[u]')
  write(home .. '/channel.error', 'tomori.vim: the channel file is not writable\n')
  input('h2<CR>2<CR>')
  shows('the channel file is not writable')
  shows('Channel   snapshot')
  hides('[u]')
  for _, saved in ipairs({ { channel = 'stable' }, { channel = 'preview' }, { channel = 'preview', stage = 'rc' } }) do
    input('q')
    lua([[vim.cmd('TomoriVersion')]])
    respond('channel', saved)
    input('h2<CR>2<CR>')
    shows('The preview (beta) channel was not confirmed as saved.')
  end

  -- Nothing else starts during a save, which finishes without the window.
  write(home .. '/hold-channel', '')
  on_channel('preview', 'beta')
  settle()
  forget_calls()
  lua('notices = {}')
  input('h2<CR>2<CR>')
  shows('Saving the preview (beta) channel...')
  input('cuh')
  eventually(function()
    return vim.list_contains(calls(), CHANNEL_CALL)
  end, 'the save did not start')
  equal({ CHANNEL_CALL }, calls(), 'a running save')
  input('q')
  vim.uv.fs_unlink(home .. '/hold-channel')
  eventually(function()
    return lua('return #notices') == 1
  end, 'the saved channel was not reported')

  -- Another process can change the channel after a check.
  lua([[vim.cmd('TomoriVersion')]])
  shows('Channel   preview (beta)')
  respond('version', vim.tbl_extend('force', installed, { channel = 'preview', stage = 'rc' }))
  input('c')
  shows('The release channel changed. Check for updates again.')
  shows('Channel   preview (rc)')
  hides('[u]')
  respond('version', installed)
  input('c')
  shows('Channel   stable')
  shows('The release channel changed. Check for updates again.')
  hides('[u]')

  -- A menu can answer late: during a check, or after its window was closed.
  lua([[
    menu_ui = vim.ui.select
    vim.ui.select = function(_, _, callback) choose = callback end
  ]])
  on_channel('stable')
  write(home .. '/hold-check', '')
  forget_calls()
  input('hc')
  shows('Checking for updates...')
  lua([[choose('preview')]])
  shows('The release channel was not changed.')
  vim.uv.fs_unlink(home .. '/hold-check')
  shows('[u]')
  write(home .. '/hold-check', '')
  input('h')
  lua([[choose('preview')]])
  input('c')
  shows('Checking for updates...')
  lua([[choose('beta')]])
  shows('The release channel was not changed.')
  vim.uv.fs_unlink(home .. '/hold-check')
  shows('[u]')
  input('hq')
  lua([[choose('preview'); vim.cmd('TomoriVersion'); choose('preview')]])
  input('h')
  lua([[choose('preview')]])
  input('q')
  lua([[choose('beta'); vim.cmd('TomoriVersion'); choose('beta'); vim.ui.select = menu_ui]])
  settle()
  assert(not vim.list_contains(calls(), CHANNEL_CALL), 'a late answer changed the channel')

  -- An approved result is not installed when the channel or only its stage changed while
  -- the question was open, or when they cannot be read.
  lua('vim.fn.confirm = ask')
  for _, case in ipairs({
    { { 'stable' }, { 'preview', 'beta' }, 'The release channel changed.' },
    { { 'preview', 'beta' }, { 'preview', 'rc' }, 'The release channel changed.' },
    { { 'preview', 'rc' }, { 'preview' }, 'The release channel changed.' },
    { { 'preview', 'beta' }, nil, 'cannot read the release' },
  }) do
    on_channel(unpack(case[1]))
    input('q')
    lua([[vim.cmd('TomoriVersion')]])
    input('c')
    shows('[u]')
    settle()
    forget_calls()
    input('u')
    equal('r?', vim.rpcrequest(child, 'nvim_get_mode').mode, 'the open question')
    if case[2] then
      on_channel(unpack(case[2]))
    else
      write(home .. '/version.error', 'tomori.vim: cannot read the release\n')
    end
    input('i')
    shows('Nothing was installed.')
    shows(case[3])
    hides('[u]')
    settle()
    equal({ VERSION_CALL, VERSION_CALL }, calls(), 'an outdated approval')
  end
  lua('vim.fn.confirm, answer = stub, 1')

  -- Closing the window during that query does not lose the approved installation.
  on_channel('preview', 'rc')
  respond('update', with({ status = 'updated' }))
  input('c')
  shows('[u]')
  settle()
  forget_calls()
  lua('notices = {}')
  write(home .. '/hold-version', '')
  input('u')
  shows('Installing 0.2.0...')
  input('cuhq')
  equal({}, vim.list_slice(calls(), 2), 'an operation during the query')
  vim.uv.fs_unlink(home .. '/hold-version')
  eventually(function()
    return lua('return #notices') == 1
  end, 'the installation was not reported')
  equal({ VERSION_CALL, APPLY_CALL }, calls(), 'an approval with a closed window')
  lua([[vim.cmd('TomoriVersion')]])

  -- Small screens, resizing and repeated setup.
  on_channel('stable')
  for _, size in ipairs({ { 40, 10 }, { 12, 4 }, { 100, 40 } }) do
    vim.rpcrequest(child, 'nvim_ui_try_resize', size[1], size[2])
    settle()
    input('c')
    shows('[u]')
    input('ggG')
  end
  input('q')
  lua([[require('tomori').setup(); vim.cmd('TomoriVersion')]])
  shows('Running')
  input('q')
  forget_calls()
  lua([[notices = {}; vim.cmd('TomoriUpdate now')]])
  equal(1, lua('return #notices'), 'an unknown argument')

  -- A changed launcher or another data directory is never run.
  write(launcher, LAUNCHER .. '# changed\n', 493)
  lua([[vim.cmd('TomoriUpdate')]])
  shows('the launcher was modified')
  input('cuh<CR>q')
  write(launcher, LAUNCHER, 493)
  lua([[vim.env.XDG_DATA_HOME = vim.env.HOME; vim.cmd('TomoriUpdate')]])
  shows('does not belong to the installation')
  input('q')
  equal({}, calls(), 'an unusable launcher')
  equal('', lua('return vim.v.errmsg'), 'errors')
  stop()

  -- A checkout shows its own version and never runs the installed launcher.
  local checkout = scratch .. '/checkout'
  copy_release(checkout)
  start(checkout)
  lua([[vim.cmd('TomoriUpdate')]])
  shows('source checkout')
  shows('0.1.0')
  hides('Installed')
  hides('Channel')
  input('cuh<CR>q')
  write(checkout .. '/lua/tomori/VERSION', '9.9.9\n')
  equal('0.1.0', lua([[return require('tomori.release').running().version]]), 'a checkout changed while running')
  stop()
  write(checkout .. '/lua/tomori/VERSION', 'not a version\n')
  start(checkout)
  lua([[vim.cmd('TomoriVersion')]])
  shows('unknown')
  equal('', lua('return vim.v.errmsg'), 'errors in a checkout')
  equal({}, calls(), 'a checkout ran the launcher')
end, debug.traceback)
if child then
  stop()
end
vim.fn.delete(scratch, 'rf')
assert(ok, message)
