-- Layout tests of the setup screens at desktop, standard and narrow sizes.
-- Loaded by tests/installer_tui.lua. The screens run in an embedded Neovim,
-- because the pseudoterminal of a headless Neovim always has 80 columns.
local M = {}

local STEPS = {
  en = { 'Welcome', 'Terms of use', 'License', 'Requirements', 'Profile', 'Languages', 'Agent and AI', 'Review', 'Result' },
  ko = { '시작', '이용 약관', '라이선스', '요구 사항', '프로필', '언어', '에이전트와 AI', '확인', '결과' },
}
-- The steps above the page use shorter names, because the full ones do not fit.
local STRIP = {
  en = { 'Welcome', 'Terms', 'License', 'Checks', 'Profile', 'Languages', 'Agent', 'Review', 'Result' },
  ko = { '시작', '약관', '라이선스', '점검', '프로필', '언어', '에이전트', '확인', '결과' },
}

-- With a system and a machine name, the setup screens run as if uname had reported them.
local function attach(source, columns, lines, locale, path, system, machine)
  local child = {}
  local command = { vim.v.progpath, '--embed', '--clean', '--noplugin', '-n', '-u', source .. '/installer/tui.lua' }
  if system then
    local replace = "lua local real = vim.uv.os_uname() vim.uv.os_uname = function() return vim.tbl_extend('force', real, { sysname = '%s', machine = '%s' }) end"
    vim.list_extend(command, { '--cmd', replace:format(system, assert(machine)) })
  end
  local channel = vim.fn.jobstart(command, {
    rpc = true,
    env = { LC_ALL = locale, NVIM_LOG_FILE = '/dev/null', PATH = path or vim.env.PATH },
  })
  assert(channel > 0)
  vim.rpcrequest(channel, 'nvim_ui_attach', columns, lines, { rgb = true })

  function child.lua(code, ...)
    return vim.rpcrequest(channel, 'nvim_exec_lua', code, { ... })
  end

  function child.rows()
    return child.lua([[
      vim.cmd.redraw()
      local rows = {}
      for row = 1, vim.o.lines do
        local cells = {}
        for column = 1, vim.o.columns do
          cells[column] = vim.fn.screenstring(row, column)
        end
        rows[row] = table.concat(cells)
      end
      return rows
    ]])
  end

  -- Returns the 0-based screen row and column of a text.
  function child.locate(text)
    local rows = child.rows()
    for row, line in ipairs(rows) do
      local from = line:find(text, 1, true)
      if from then
        return row - 1, vim.fn.strdisplaywidth(line:sub(1, from - 1))
      end
    end
    return nil, table.concat(rows, '\n')
  end

  function child.expect(text)
    if not vim.wait(10000, function()
      return child.locate(text) ~= nil
    end, 10) then
      error(('"%s" did not appear on:\n%s'):format(text, table.concat(child.rows(), '\n')), 2)
    end
    -- A new screen accepts clicks after it has started waiting for input.
    vim.wait(30)
  end

  function child.keys(keys, text)
    vim.rpcrequest(channel, 'nvim_input', keys)
    child.expect(text)
  end

  child.channel = channel

  -- Sends keys without waiting for a certain text.
  function child.input(keys)
    vim.rpcrequest(channel, 'nvim_input', keys)
    vim.wait(50)
  end

  -- Checks the box of the terms or license screen. Enter only shows it.
  function child.consent()
    child.input('<CR>')
    child.expect('> [ ] ')
    child.keys('<Space>', '> [x] ')
  end

  function child.click_at(row, column)
    vim.rpcrequest(channel, 'nvim_input_mouse', 'left', 'press', '', 0, row, column)
    vim.wait(30)
    vim.rpcrequest(channel, 'nvim_input_mouse', 'left', 'release', '', 0, row, column)
    vim.wait(30)
  end

  function child.click(text, result)
    local row, column = child.locate(text)
    assert(row, ('"%s" is not on the screen:\n%s'):format(text, column))
    child.click_at(row, column)
    child.expect(result)
  end

  function child.resize(width, height)
    vim.rpcrequest(channel, 'nvim_ui_try_resize', width, height)
    assert(vim.wait(5000, function()
      return child.lua('return vim.o.columns') == width and child.lua('return vim.o.lines') == height
    end, 10))
    vim.wait(30)
  end

  function child.quit(keys, status)
    vim.rpcrequest(channel, 'nvim_input', keys or 'q')
    local actual = vim.fn.jobwait({ channel }, 5000)[1]
    assert(actual == (status or 0), ('the setup exited with %d'):format(actual))
  end

  return child
end

M.attach = attach

local function contains(rows, pattern)
  for _, line in ipairs(rows) do
    if line:find(pattern) then
      return true
    end
  end
  return false
end

-- Checks which form the steps take. Exactly one form may be on the screen.
local function expect_steps(child, language, form)
  local names, rows = STEPS[language], child.rows()
  local rail = contains(rows, '^   1   ' .. names[1]) and contains(rows, ('^   %d   %s'):format(#names, names[#names]))
  local strip = contains(rows, table.concat(STRIP[language], '%s+'))
  assert(
    rail == (form == 'rail') and strip == (form == 'strip'),
    ('the steps are not shown as %s:\n%s'):format(form, table.concat(rows, '\n'))
  )
  assert(child.lua('return #vim.api.nvim_list_wins()') == (form == 'rail' and 2 or 1), 'unexpected windows')
end

function M.run(driver)
  local at = driver.at
  local sizes = { { 140, 42, 'rail' }, { 110, 24, 'rail' }, { 109, 24, 'strip' }, { 80, 24, 'strip' }, { 40, 12, 'segments' } }
  for _, case in ipairs({
    { 'en', 'C.UTF-8', 'Continue', 'Back to change', 'Enter next' },
    { 'ko', 'ko_KR.UTF-8', '계속', '이전 화면으로', 'Enter 다음' },
  }) do
    local language, locale, continue, back, enter = unpack(case)
    for _, size in ipairs(sizes) do
      local columns, lines, form = unpack(size)
      local child = attach(driver.source, columns, lines, locale)
      child.expect(at('welcome') .. '  ' .. STEPS[language][1])
      expect_steps(child, language, form)
      child.click(enter, at('terms') .. '  ' .. STEPS[language][2])
      expect_steps(child, language, form)
      child.consent()
      child.click(enter, at('license') .. '  ' .. STEPS[language][3])
      child.consent()
      child.click(enter, at('requirements'))
      child.expect('> ' .. continue)
      if form == 'rail' then
        -- The steps only show progress, so a click on them changes nothing.
        local before = child.rows()
        child.click_at(child.locate('5   ' .. STEPS[language][5]))
        assert(vim.deep_equal(before, child.rows()), 'a click on the steps changed the screen')
      end
      child.click(continue, at('profile'))
      -- The first profile is above the visible part of a small screen.
      child.click('developer', '> (*) developer')
      child.keys('<CR>', at('languages'))
      if columns == 40 then
        local rows = child.lua('return vim.api.nvim_buf_get_lines(0, 0, -1, false)')
        assert(table.concat(rows, '\n'):find('typescript-language-server', 1, true), 'TypeScript tool is missing')
        for _, row in ipairs(rows) do
          assert(vim.fn.strdisplaywidth((row:gsub('%s+$', ''))) <= columns, 'language row overflows: ' .. row)
        end
      end
      child.click(enter, at('features'))
      child.keys('<CR>', '> ' .. back)
      expect_steps(child, language, form)
      child.click(back, at('features'))
      child.quit()
    end

    -- Resizing switches between the forms and keeps the page and its choice.
    local child = attach(driver.source, 80, 24, locale)
    child.expect(at('welcome'))
    child.keys('<CR>', at('terms'))
    child.consent()
    child.keys('<CR>', at('license'))
    child.consent()
    child.keys('<CR>', at('requirements'))
    child.keys('<CR>', at('profile'))
    child.keys('k', '> (*) developer')
    for _, size in ipairs(vim.list_extend(vim.list_slice(sizes), sizes)) do
      child.resize(size[1], size[2])
      child.expect('> (*) developer')
      expect_steps(child, language, size[3])
    end
    child.quit()
  end
end

return M
