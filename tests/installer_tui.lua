-- Drives install.sh through a pseudoterminal. Run by tests/installer_tui.sh.
local source = assert(vim.env.TOMORI_TEST_SOURCE)
local home = assert(vim.env.HOME)

-- The final status names the version of the checkout under test.
local installed = 'Current:   ' .. vim.fn.readfile(source .. '/lua/tomori/VERSION')[1] .. '-'

-- The setup steps in order. The title of a screen shows its number, as in 2/9.
local STEPS = { 'welcome', 'terms', 'license', 'requirements', 'profile', 'languages', 'features', 'review', 'result' }

local function at(name)
  for index, step in ipairs(STEPS) do
    if step == name then
      return ('%d/%d'):format(index, #STEPS)
    end
  end
  error('unknown step ' .. name, 2)
end

local job, terminal, exit_code

local function screen()
  return table.concat(vim.api.nvim_buf_get_lines(terminal, 0, -1, false), '\n')
end

local function wait_for(text)
  if not vim.wait(20000, function()
    return screen():find(text, 1, true) ~= nil
  end, 20) then
    error(('"%s" did not appear on:\n%s'):format(text, screen()), 2)
  end
end

local function open(arguments, options)
  options = options or {}
  vim.o.columns = options.columns or 80
  vim.o.lines = options.lines or 26
  vim.o.laststatus = 0
  vim.cmd.enew()
  terminal, exit_code = vim.api.nvim_get_current_buf(), nil
  job = vim.fn.jobstart(vim.list_extend({ source .. '/install.sh' }, arguments or {}), {
    term = true,
    env = {
      LC_ALL = options.locale or 'C.UTF-8',
      XDG_STATE_HOME = vim.env.TOMORI_TEST_STATE,
      NVIM_LOG_FILE = '',
    },
    on_exit = function(_, code)
      exit_code = code
    end,
  })
  assert(job > 0)
end

-- Sends keys, then waits for text that only the resulting screen contains.
local function press(keys, text)
  vim.fn.chansend(job, keys)
  if text then
    wait_for(text)
  end
end

local function finish(code, text)
  assert(vim.wait(20000, function()
    return exit_code ~= nil
  end, 20), 'the installer did not exit:\n' .. screen())
  assert(exit_code == code, ('exit %d instead of %d:\n%s'):format(exit_code, code, screen()))
  wait_for(text)
end

-- Checks the box of the terms or license screen. Enter only brings it into view.
local function consent()
  press('\r', '> [ ] ')
  press(' ', '> [x] ')
end

local function to_requirements(text)
  wait_for(at('welcome'))
  press('\r', at('terms'))
  consent()
  press('\r', at('license'))
  consent()
  press('\r', text or at('requirements'))
end

local function to_review()
  to_requirements()
  for _, name in ipairs({ 'profile', 'languages', 'features', 'review' }) do
    press('\r', at(name))
  end
end

local scenarios = {}

local driver = {
  source = source,
  at = at,
  open = open,
  press = press,
  wait_for = wait_for,
  finish = finish,
  -- The rows of the pseudoterminal, without its scrollback.
  visible = function()
    return vim.api.nvim_buf_get_lines(terminal, -1 - vim.api.nvim_win_get_height(0), -1, false)
  end,
}
local mouse_tests = dofile(vim.fs.dirname(debug.getinfo(1, 'S').source:sub(2)) .. '/installer_mouse.lua')
local mouse = mouse_tests.terminal(driver)
local desktop_tests = dofile(vim.fs.dirname(debug.getinfo(1, 'S').source:sub(2)) .. '/installer_desktop.lua')
local agreement_tests = dofile(vim.fs.dirname(debug.getinfo(1, 'S').source:sub(2)) .. '/installer_agreements.lua')
driver.attach = desktop_tests.attach

function scenarios.cancel()
  -- Without options, a terminal opens the setup screens.
  open({}, { locale = 'ko_KR.UTF-8' })
  wait_for(at('welcome') .. '  시작')
  wait_for('설치 화면 언어')
  press('l', at('welcome') .. '  Welcome')
  press('k', at('welcome') .. '  시작')
  press('\r', at('terms') .. '  이용 약관')
  press('l', at('terms') .. '  Terms of use')
  press('\27', at('welcome') .. '  Welcome')
  -- Editor commands must not be reachable.
  press(':edit!\r', at('terms'))
  assert(exit_code == nil)
  press('q')
  finish(0, 'Cancelled; nothing was written.')

  open({ '--tui' })
  to_review()
  press('\3')
  finish(0, 'Cancelled; nothing was written.')

  mouse_tests.forward_and_back(driver)
  mouse_tests.small_updates(driver)
  mouse_tests.missed_clicks(driver)
  mouse_tests.scrolling(driver)
  desktop_tests.run(driver)
end

function scenarios.hold_enter()
  open({ '--tui' })
  wait_for(at('welcome'))
  press(('\r'):rep(40), at('terms'))
  vim.wait(500)
  assert(screen():find(at('terms'), 1, true) and screen():find('[ ] I have read', 1, true), 'repeated Enter gave consent')
  press(' ', '> [x] ')
  press(('\r'):rep(40), at('license'))
  vim.wait(500)
  assert(screen():find(at('license'), 1, true) and screen():find('[ ] I have read', 1, true), 'repeated Enter gave consent')
  press(' ', '> [x] ')
  -- On the review screen, Enter goes back, so these keys alternate at the end.
  press(('\r'):rep(40), at('features'))
  vim.wait(1500)
  assert(not screen():find(at('result'), 1, true), 'repeated Enter started the installation')
  press('q')
  finish(0, 'Cancelled; nothing was written.')
end

function scenarios.small()
  open({ '--tui' }, { columns = 34, lines = 10, locale = 'ko_KR.UTF-8' })
  to_review()
  press('jj', '> 취소')
  press('\r')
  finish(0, 'Cancelled')
end

function scenarios.customize()
  open()
  to_requirements()
  press('\r', '(*) agentic')
  press('k', '(*) developer')
  press('\r', '> [x] Python')
  press('n', '[ ] Go')
  press('a', '[x] Go')
  press(' ', '> [ ] Python')
  press('\r', '> [ ] choco-pi')
  press(' ', '> [x] choco-pi')
  -- Going back and forth keeps the customized choices.
  press('\27', '> [ ] Python')
  press('\27', '(*) developer')
  press('\r', '> [ ] Python')
  press('\r', '> [x] choco-pi')
  press('\r', 'developer (customized)')
  wait_for('C, C++, Swift, Rust, Go, TypeScript')
  press('j', '> Install')
  press('\r', 'Installation complete.')
  press('\r')
  finish(0, installed)
end

function scenarios.up_to_date()
  open()
  to_review()
  wait_for('developer (customized)')
  wait_for('There is nothing to do.')
  press('y')
  press('\r')
  finish(0, installed)
end

function scenarios.agreements()
  agreement_tests.run(driver)
end

-- Installs from a checkout with the documents of this project.
function scenarios.documents()
  agreement_tests.shipped(driver)
  open()
  to_review()
  press('y', 'Installation complete.')
  press('\r')
  finish(0, installed)
end

function scenarios.preselected()
  open({ '--profile', 'minimal', '--languages=go' })
  to_requirements()
  press('\r', '(*) minimal')
  press('\r', '[x] Go')
  assert(screen():find('[ ] Python', 1, true))
  press('q')
  finish(0, 'Cancelled; nothing was written.')

  open({ '--profile', 'unknown' })
  finish(2, 'unknown profile')
end

function scenarios.blocked()
  open()
  to_requirements('refusing to replace a launcher')
  press('j', '> Cancel')
  press('k', '> Check again')
  assert(vim.uv.fs_unlink(home .. '/.local/bin/tomorivictl'))
  press('\r', '> Continue')
  for _, name in ipairs({ 'profile', 'languages', 'features', 'review' }) do
    press('\r', at(name))
  end
  press('y', 'Installation complete.')
  press('q')
  finish(0, installed)
end

local function append(text)
  local file = assert(io.open(source .. '/init.lua', 'a'))
  file:write(text)
  file:close()
end

function scenarios.source_changed()
  append('-- reviewed\n')
  open()
  to_review()
  append('-- not reviewed\n')
  press('y', 'the source changed after the plan was shown')
  press('q')
  finish(1, 'setup did not finish')
end

function scenarios.broken()
  open()
  to_review()
  press('y', 'release failed its startup test')
  press('j', '> Back to review')
  press('\r', at('review'))
  mouse.click('Install', 'release failed its startup test')
  mouse.click('Back to review', at('review'))
  mouse.click('Install', 'release failed its startup test')
  press('q')
  finish(1, 'setup did not finish')
end

function scenarios.closed()
  open()
  to_review()
  press('y', 'Installing. Please wait.')
  -- Quit keys are ignored while files are being installed.
  press('q\3')
  assert(vim.wait(5000, function()
    return #vim.fn.glob(vim.env.XDG_DATA_HOME .. '/tomori-vim/.staging-*', true, true) > 0
  end, 10), 'the installation did not start')
  vim.wait(500)
  assert(exit_code == nil, 'the setup was closed during the installation')
  vim.fn.jobstop(job)
  assert(vim.wait(10000, function()
    return exit_code ~= nil
  end, 20))
end

local name = assert(vim.env.TOMORI_TEST_SCENARIO)
local ok, err = xpcall(scenarios[name], debug.traceback)
if not ok then
  io.stderr:write(name, ': ', err, '\n')
  vim.cmd.cquit(1)
end
vim.cmd.cquit(0)
