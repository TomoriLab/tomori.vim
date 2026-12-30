-- Tests of the system checks and of the setup screens on macOS, in both languages.
-- The reported system and machine are replaced, so they run the same way on Linux
-- and macOS. The screens only return an exit code, so no tool is ever set up:
--   nvim --clean --headless -n -l tests/installer_macos.lua
-- Everything is written below a temporary directory with its own HOME.
local tests = vim.fs.dirname(vim.uv.fs_realpath(debug.getinfo(1, 'S').source:sub(2)))
local source = vim.fs.dirname(tests)
local desktop = dofile(tests .. '/installer_desktop.lua')
local box = vim.fn.tempname()
local tools = box .. '/bin'

local function write(path, text, mode)
  local file = assert(io.open(path, 'wb'))
  file:write(text)
  file:close()
  assert(vim.uv.fs_chmod(path, mode or 420))
end

-- System checks ---------------------------------------------------------------

-- An Intel build of Neovim reports x86_64 on Intel Macs and under Rosetta.
local MACHINES = {
  { 'Linux', 'x86_64', true }, { 'Linux', 'aarch64', true }, { 'Linux', 'riscv64', true },
  { 'Darwin', 'arm64', true }, { 'Darwin', 'x86_64', false },
}
local REPLACE_UNAME = "lua local real = vim.uv.os_uname() vim.uv.os_uname = function() return vim.tbl_extend('force', real, { sysname = '%s', machine = '%s' }) end"

local function check_manager()
  local stub = box .. '/manager.lua'
  write(stub, [[
    local directory, system, machine, supported = arg[1], arg[2], arg[3], arg[4]
    vim.uv.os_uname = function() return { sysname = system, machine = machine } end
    local has = vim.fn.has
    vim.fn.has = function(feature)
      return feature == 'nvim-0.12' and tonumber(supported) or has(feature)
    end
    arg = { 'validate', 'profile=minimal' }
    dofile(directory .. '/installer/manager.lua')
  ]])
  local unsupported = 'Neovim 0.12 or later on Linux or an Apple silicon Mac is required.'
  local intel = 'Intel and Rosetta are not supported.'
  local cases = {
    { 'FreeBSD', 'arm64', '1', unsupported }, { 'Darwin', 'arm64', '0', unsupported }, { 'Linux', 'x86_64', '0', unsupported },
  }
  for _, machine in ipairs(MACHINES) do
    table.insert(cases, { machine[1], machine[2], '1', not machine[3] and intel or nil })
  end
  for _, case in ipairs(cases) do
    local result = vim.system(
      { vim.v.progpath, '--clean', '--headless', '-n', '-l', stub, source, case[1], case[2], case[3] },
      { text = true, timeout = 20000 }
    ):wait()
    local label = ('%s %s, has %s: exit %d, %s'):format(case[1], case[2], case[3], result.code, result.stderr)
    assert(result.code == (case[4] and 1 or 0), label)
    for _, message in ipairs({ unsupported, intel }) do
      assert((result.stderr:find(message, 1, true) ~= nil) == (case[4] == message), label)
    end
  end
end

-- The editor itself, started directly from the checkout.
local function check_editor()
  for _, case in ipairs(MACHINES) do
    local result = vim.system({
      vim.v.progpath, '--headless', '-n', '-i', 'NONE', '--cmd', REPLACE_UNAME:format(case[1], case[2]),
      '-u', source .. '/init.lua', '-c', "lua io.stdout:write('loaded=', tostring(vim.g.tomori_loaded))", '-c', 'qall!',
    }, { text = true, timeout = 20000 }):wait()
    local label = ('%s %s: %s %s'):format(case[1], case[2], result.stdout, result.stderr)
    assert((result.stdout:find('loaded=1', 1, true) ~= nil) == case[3], label)
    assert((result.stderr:find('Intel and Rosetta are not supported', 1, true) == nil) == case[3], label)
  end
end

-- The launcher, with only a replaced uname on PATH. It finds no installation, so an
-- accepted system ends with a different error. Without uname, it must still go on.
local function check_launcher()
  local bin = box .. '/uname'
  vim.fn.mkdir(bin, 'p', 448)
  local cases = vim.list_extend({ { nil, nil, true } }, MACHINES)
  for _, case in ipairs(cases) do
    if case[1] then
      local stub = '#!/bin/sh\ncase $1 in -s) echo %s ;; -m) echo %s ;; *) exit 1 ;; esac\n'
      write(bin .. '/uname', stub:format(case[1], case[2]), 493)
    end
    for _, command in ipairs({ 'version', 'doctor', 'update', 'config', 'file.txt' }) do
      local result = vim.system({ '/bin/sh', source .. '/bin/tomorivictl', command }, {
        text = true, timeout = 20000, env = { PATH = bin, XDG_DATA_HOME = box .. '/absent' },
      }):wait()
      local label = ('%s %s, %s: exit %d, %s'):format(tostring(case[1]), tostring(case[2]), command, result.code, result.stderr)
      assert(result.code == 1, label)
      assert((result.stderr:find('Intel and Rosetta are not supported', 1, true) == nil) == case[3], label)
      assert((result.stderr:find('no installation found', 1, true) or result.stderr:find('no active release', 1, true)) ~= nil == case[3], label)
      assert(not result.stderr:find('uname', 1, true), label)
    end
  end
end

-- Setup screens ---------------------------------------------------------------

local STEPS = { 'welcome', 'terms', 'license', 'requirements', 'profile', 'languages', 'features', 'review', 'result' }

local TEXT = {
  en = {
    locale = 'C.UTF-8',
    pages = {
      welcome = 'Downloading tools requires separate confirmation.',
      terms = 'Keys saved in the editor go to the macOS Keychain.',
      requirements = 'with an existing Homebrew in /opt/homebrew.',
      languages = 'type enable when prompted',
      review = 'Tool downloads require separate confirmation.',
    },
    offer = {
      'the terminal asks before installing anything.',
      'Installing choco-pi and turning on language servers each require separate confirmation.',
      'setup does not install it.',
    },
    intel = 'Intel and Rosetta are not supported.',
    done = 'Installation complete.', unchanged = 'There is nothing to do.',
    install = 'Install', close = 'Close', back = 'Back to change', cancel = 'Cancel',
    setup = 'Set up tools', install_tools = 'Install and set up tools',
  },
  ko = {
    locale = 'ko_KR.UTF-8',
    pages = {
      welcome = '도구를 내려받기 전에는 별도로 확인을 받습니다.',
      terms = '편집기에서 저장한 키는 macOS 키체인에 보관합니다.',
      requirements = '/opt/homebrew에 이미 설치된 Homebrew로 추가할 수 있습니다.',
      languages = '도구 구성 중 enable을 입력하거나',
      review = '도구는 별도 확인 후 내려받습니다.',
    },
    offer = {
      '설치하기 전에 터미널에서 확인을 받습니다.',
      'choco-pi를 설치할 때와 언어 서버를 켤 때는 각각 별도로 확인을 받습니다.',
      '설치기는 Homebrew를 설치하지 않습니다.',
    },
    intel = 'Intel과 Rosetta는 지원하지 않습니다.',
    done = '설치를 마쳤습니다.', unchanged = '변경할 내용이 없습니다.',
    install = '설치', close = '닫기', back = '이전 화면으로', cancel = '취소',
    setup = '도구 구성', install_tools = '설치 후 도구 구성',
  },
}

local function page_lines(child)
  return child.lua('return vim.api.nvim_buf_get_lines(0, 0, -1, false)')
end

-- Lines wrap at different places in each language, so spaces are ignored.
local function squeeze(text)
  return (text:gsub('%s+', ''))
end

local function contains(child, text)
  return squeeze(table.concat(page_lines(child))):find(squeeze(text), 1, true) ~= nil
end

local function expect(child, text)
  assert(contains(child, text), ('"%s" is missing from:\n%s'):format(text, table.concat(page_lines(child), '\n')))
end

local function refuse(child, texts)
  for _, text in ipairs(texts) do
    assert(not contains(child, text), ('"%s" appeared on:\n%s'):format(text, table.concat(page_lines(child), '\n')))
  end
end

local function has_button(child, label)
  for _, line in ipairs(page_lines(child)) do
    if vim.trim((line:gsub('^%s*>', ''))) == label then
      return true
    end
  end
  return false
end

local function expect_buttons(child, present, absent)
  for index, labels in ipairs({ present, absent }) do
    for _, label in ipairs(labels) do
      assert(has_button(child, label) == (index == 1),
        ('unexpected state of the button "%s":\n%s'):format(label, table.concat(page_lines(child), '\n')))
    end
  end
end

-- Opens the review screen and calls visit() on each screen on the way.
local function to_review(system, machine, text, profile_keys, visit)
  local child = desktop.attach(source, 100, 70, text.locale, tools, system, machine)
  for index = 1, #STEPS - 1 do
    local name = STEPS[index]
    child.expect(('%d/%d'):format(index, #STEPS))
    visit(child, name)
    if name == 'terms' or name == 'license' then
      child.consent()
    elseif name == 'profile' and profile_keys then
      child.input(profile_keys)
    end
    if name ~= 'review' then
      child.input('<CR>')
    end
  end
  return child
end

local function expect_offer(child, text)
  for _, sentence in ipairs(text.offer) do
    expect(child, sentence)
  end
end

local function check_macos(text, profile_keys, tools_missing)
  local stale = { 'Linux', 'secret-tool' }
  local function visit(child, name)
    refuse(child, stale)
    if text.pages[name] then
      expect(child, text.pages[name])
    end
    if name == 'requirements' then
      expect(child, 'macOS')
    end
  end

  -- The first selection is the default profile of a new installation.
  local child = to_review('Darwin', 'arm64', text, profile_keys, visit)
  for _, name in ipairs(tools_missing) do
    expect(child, name)
  end
  expect(child, profile_keys and 'minimal' or 'agentic')
  expect_buttons(child, { text.back, text.install, text.install_tools, text.cancel }, { text.setup })
  child.keys('y', text.done)
  refuse(child, stale)
  expect_offer(child, text)
  expect_buttons(child, { text.close, text.setup }, {})
  -- The usual way out never starts the setup of tools.
  child.quit('<CR>', 10)

  child = to_review('Darwin', 'arm64', text, nil, function(page, name)
    if name ~= 'review' then
      visit(page, name)
    end
  end)
  expect(child, text.unchanged)
  refuse(child, stale)
  expect_offer(child, text)
  expect_buttons(child, { text.close, text.back, text.setup }, {})
  -- Status 42 only asks install.sh to show the plan and to confirm it.
  child.keys('<Tab><Tab>', '> ' .. text.setup)
  child.quit('<CR>', 42)
end

-- An Intel build of Neovim is refused before any screen asks for a choice or consent.
local function check_intel(text)
  local result = vim.system({
    vim.v.progpath, '--clean', '--headless', '--noplugin', '-n', '--cmd', REPLACE_UNAME:format('Darwin', 'x86_64'),
    '-u', source .. '/installer/tui.lua',
  }, { text = true, timeout = 20000, env = { LC_ALL = text.locale, PATH = tools } }):wait()
  assert(result.code == 1 and result.stderr:find(text.intel, 1, true), ('exit %d, %s'):format(result.code, result.stderr))
end

-- The same screens keep the offer and the keyring tool on Linux.
local function check_linux(text)
  local child = to_review('Linux', 'x86_64', text, 'jj', function(child, name)
    refuse(child, { 'macOS' })
    if name == 'requirements' then
      expect(child, 'Linux')
    end
  end)
  expect(child, 'agentic')
  expect(child, 'secret-tool')
  expect_buttons(child, { text.install, text.install_tools }, {})
  child.quit('q', 0)
end

local function run()
  for _, name in ipairs({ 'bin', 'home', 'config', 'data', 'state', 'cache' }) do
    vim.fn.mkdir(box .. '/' .. name, 'p', 448)
  end
  -- The new launcher is tested during an installation and finds nvim on PATH.
  write(tools .. '/nvim', ('#!/bin/sh\nexec %s "$@"\n'):format(vim.fn.shellescape(vim.v.progpath)), 493)
  vim.env.HOME = box .. '/home'
  for _, name in ipairs({ 'CONFIG', 'DATA', 'STATE', 'CACHE' }) do
    vim.env['XDG_' .. name .. '_HOME'] = box .. '/' .. name:lower()
  end
  vim.env.TOMORI_SETUP_PROFILE, vim.env.TOMORI_SETUP_LANGUAGES = nil, nil

  check_manager()
  check_editor()
  check_launcher()
  check_intel(TEXT.en)
  check_intel(TEXT.ko)
  check_macos(TEXT.en, nil, { 'Git', 'ripgrep', 'ruff', 'typescript-language-server', 'choco-pi' })
  check_macos(TEXT.ko, 'kk', { 'Git', 'ripgrep' })
  check_linux(TEXT.en)
  check_linux(TEXT.ko)
end

local ok, err = xpcall(run, debug.traceback)
vim.fn.delete(box, 'rf')
if not ok then
  io.stderr:write('installer_macos: ', err, '\n')
  vim.cmd.cquit(1)
end
vim.cmd.cquit(0)
