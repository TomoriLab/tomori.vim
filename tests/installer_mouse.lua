-- Mouse tests of the setup screens. Loaded by tests/installer_tui.lua, which
-- provides the pseudoterminal. Counts are taken in an embedded Neovim instead,
-- where the same input events reach the same mappings.
local M = {}

-- Finds text and returns its first cell as 0-based screen row and column.
local function locate(lines, text)
  for row, line in ipairs(lines) do
    local from = line:find(text, 1, true)
    if from then
      return row - 1, vim.fn.strdisplaywidth(line:sub(1, from - 1))
    end
  end
  error(('"%s" is not on the screen:\n%s'):format(text, table.concat(lines, '\n')), 2)
end

-- Pseudoterminal --------------------------------------------------------------

function M.terminal(driver)
  local mouse = {}

  -- An SGR mouse report, as a terminal sends it. A lower-case m is a release.
  function mouse.report(button, row, column, released)
    driver.press(('\27[<%d;%d;%d%s'):format(button, column + 1, row + 1, released and 'm' or 'M'))
  end

  function mouse.locate(text)
    return locate(driver.visible(), text)
  end

  function mouse.click(text, result)
    local row, column = mouse.locate(text)
    -- Neovim keeps only the last pointer position. Without a pause no hand could
    -- skip, a press still in the queue would be handled at the next position.
    vim.wait(30)
    mouse.report(0, row, column)
    mouse.report(0, row, column, true)
    if result then
      driver.wait_for(result)
    end
  end

  return mouse
end

function M.forward_and_back(driver)
  local mouse = M.terminal(driver)
  driver.open({ '--tui' }, { locale = 'ko_KR.UTF-8' })
  local at = driver.at
  driver.wait_for(at('welcome') .. '  시작')
  mouse.click('English', at('welcome') .. '  Welcome')
  mouse.click('한국어', at('welcome') .. '  시작')
  mouse.click('Enter 다음', at('terms') .. '  이용 약관')
  -- The first click brings the box into view, but does not check it.
  mouse.click('Enter 다음', '> [ ] 이 내용을 읽었습니다')
  vim.wait(200)
  mouse.click('이 내용을 읽었습니다', '> [x] ')
  mouse.click('Enter 다음', at('license') .. '  라이선스')
  mouse.click('l English', at('license') .. '  License')
  mouse.click('Enter next', '> [ ] I have read this page')
  vim.wait(200)
  mouse.click('I have read this page', '> [x] ')
  mouse.click('Continue', at('requirements') .. '  Requirements')
  mouse.click('Continue', at('profile'))
  mouse.click('developer', '(*) developer')
  mouse.click('Enter next', '> [x] Python')
  mouse.click('Rust', '> [ ] Rust')
  mouse.click('Go', '> [ ] Go')
  mouse.click('Enter next', at('features'))
  mouse.click('choco-pi agent panel', '> [x] choco-pi')
  mouse.click('Esc back', at('languages'))
  assert(table.concat(driver.visible(), '\n'):find('[ ] Rust', 1, true), 'the choice was lost')
  mouse.click('Enter next', '> [x] choco-pi')
  mouse.click('Enter next', at('review'))
  mouse.click('Back to change', at('features'))
  mouse.click('Enter next', at('review'))
  mouse.click('Cancel')
  driver.finish(0, 'Cancelled; nothing was written.')
end

-- Embedded --------------------------------------------------------------------

local function embedded(driver, columns, lines, locale)
  local child = {}
  local channel = vim.fn.jobstart({
    vim.v.progpath, '--clean', '--noplugin', '-n', '--embed', '-u', driver.source .. '/installer/tui.lua',
  }, { rpc = true, env = { LC_ALL = locale or 'C.UTF-8', NVIM_LOG_FILE = '' } })
  assert(channel > 0)

  function child.lua(code, ...)
    return vim.rpcrequest(channel, 'nvim_exec_lua', code, { ... })
  end

  function child.visible()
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

  function child.shows(text)
    return table.concat(child.visible(), '\n'):find(text, 1, true) ~= nil
  end

  function child.expect(text)
    if not vim.wait(10000, function()
      return child.shows(text)
    end, 10) then
      error(('"%s" did not appear on:\n%s'):format(text, table.concat(child.visible(), '\n')), 2)
    end
  end

  -- Waits until everything sent before has been handled.
  function child.settle()
    local marks = child.lua('return _G.marks')
    vim.rpcrequest(channel, 'nvim_input', '<F9>')
    assert(vim.wait(10000, function()
      return child.lua('return _G.marks') > marks
    end, 2), 'the setup does not handle input')
  end

  function child.keys(keys)
    vim.rpcrequest(channel, 'nvim_input', keys)
    child.settle()
  end

  -- Only the last pointer position is known to Neovim, so events are sent one by
  -- one unless a test is about queued input.
  function child.queue(button, action, row, column)
    vim.rpcrequest(channel, 'nvim_input_mouse', button, action, '', 0, row, column)
  end

  function child.mouse(...)
    child.queue(...)
    child.settle()
  end

  function child.click_at(row, column)
    child.mouse('left', 'press', row, column)
    child.mouse('left', 'release', row, column)
  end

  function child.locate(text)
    return locate(child.visible(), text)
  end

  function child.click(text)
    child.click_at(child.locate(text))
  end

  function child.wheel(direction, row, column)
    child.mouse('wheel', direction, row, column)
  end

  -- Returns what has happened since the last call.
  function child.counts()
    return child.lua('local counts = _G.counts; _G.counts = { lines = 0, probes = 0, checks = 0 }; return counts')
  end

  function child.resize(width, height)
    vim.rpcrequest(channel, 'nvim_ui_try_resize', width, height)
    child.settle()
  end

  function child.close()
    vim.fn.jobstop(channel)
    vim.fn.jobwait({ channel }, 5000)
  end

  vim.rpcrequest(channel, 'nvim_ui_attach', columns, lines, { rgb = true })
  child.at = driver.at
  child.expect(child.at('welcome'))
  child.lua([[
    _G.marks = 0
    _G.counts = { lines = 0, probes = 0, checks = 0 }
    vim.keymap.set({ 'n', 'x' }, '<F9>', function() _G.marks = _G.marks + 1 end)
    vim.api.nvim_buf_attach(0, false, { on_lines = function(_, _, _, first, _, last)
      _G.counts.lines = _G.counts.lines + last - first
    end })
    local executable, system = vim.fn.executable, vim.system
    vim.fn.executable = function(...)
      _G.counts.probes = _G.counts.probes + 1
      return executable(...)
    end
    vim.system = function(...)
      _G.counts.checks = _G.counts.checks + 1
      local process = system(...)
      if not _G.delay then
        return process
      end
      return { wait = function()
        vim.wait(_G.delay, function() return false end)
        return process:wait()
      end }
    end
  ]])
  child.settle()
  return child
end

local function expect_counts(child, lines, probes, checks, what)
  local counts = child.counts()
  assert(
    counts.lines <= lines and counts.probes <= probes and counts.checks <= checks,
    ('%s: %s'):format(what, vim.inspect(counts, { newline = ' ', indent = '' }))
  )
end

local function to_step(child, name)
  while not child.shows(child.at(name)) do
    child.keys('<CR>')
    -- Enter has brought an unchecked box into view on these screens.
    for _, document in ipairs({ 'terms', 'license' }) do
      if document ~= name and child.shows(child.at(document)) then
        child.keys('<CR>')
        child.keys('<Space>')
        child.expect('> [x] ')
      end
    end
  end
end

function M.small_updates(driver)
  local child = embedded(driver, 100, 30)
  to_step(child, 'profile')
  child.counts()

  child.click('(*) agentic')
  expect_counts(child, 0, 0, 0, 'clicking the current choice')
  child.click('minimal')
  child.expect('> (*) minimal')
  expect_counts(child, 2, 0, 0, 'choosing a profile')
  assert(child.shows(child.at('profile')), 'choosing a profile left the screen')
  child.keys('j')
  child.expect('> (*) developer')
  expect_counts(child, 2, 0, 0, 'choosing a profile with a key')

  to_step(child, 'languages')
  child.counts()
  child.click('Rust')
  child.expect('> [ ] Rust')
  expect_counts(child, 3, 0, 0, 'clicking a check box')
  child.click('Go')
  child.expect('> [ ] Go')
  child.keys('k')
  child.keys('<Space>')
  child.expect('> [x] Rust')
  child.click('n none')
  child.expect('[ ] Python')
  child.click('a all')
  child.expect('[x] TypeScript')
  child.keys('l')
  child.expect(child.at('languages') .. '  언어')
  child.keys('l')
  expect_counts(child, 200, 0, 0, 'changing choices and the language')
  assert(child.lua('return vim.api.nvim_get_mode().mode') == 'n')

  -- A repeated press at the same place belongs to the same click.
  local row, column = child.locate('Swift')
  for _ = 1, 2 do
    child.queue('left', 'press', row, column)
    child.queue('left', 'release', row, column)
  end
  child.settle()
  child.expect('> [ ] Swift')

  -- The button for the next screen accepts quick clicks, up to the review.
  row, column = child.locate('Enter next')
  child.click_at(row, column)
  child.expect(child.at('features'))
  child.click_at(row, column)
  child.expect(child.at('review'))
  for _ = 1, 4 do
    child.click_at(row, column)
  end
  assert(child.shows(child.at('review')), 'repeated clicks left the review screen')
  -- Other targets do not, so a double-click on Back opens one screen only.
  child.click('Esc back')
  child.expect(child.at('features'))
  row, column = child.locate('Esc back')
  child.click_at(row, column)
  child.expect(child.at('languages'))
  child.click_at(row, column)
  assert(child.shows(child.at('languages')), 'a double-click went back twice')
  child.close()
end

function M.missed_clicks(driver)
  local child = embedded(driver, 100, 30)
  to_step(child, 'review')
  local before = child.visible()
  child.counts()
  local function unchanged(what)
    assert(vim.deep_equal(before, child.visible()), what .. ' changed the screen:\n' .. table.concat(child.visible(), '\n'))
    expect_counts(child, 0, 0, 0, what)
  end

  local row, column = child.locate('Install ')
  -- The heading and other text may contain the word, so the item is checked.
  assert(before[row + 1]:match('^%s*Install%s*$'), before[row + 1])
  for what, cell in pairs({
    ['the left margin'] = { row, 0 },
    ['the space before the label'] = { row, column - 1 },
    ['the space after the label'] = { row, column + #'Install' },
    ['the right margin'] = { row, 99 },
    ['a blank row'] = { row - 2, column },
    ['the empty area below'] = { 27, column },
    ['the title bar'] = { 0, column },
    ['the end of the footer'] = { 29, 98 },
  }) do
    child.click_at(cell[1], cell[2])
    unchanged(what)
  end
  -- Installing needs the item itself. These footer entries only name keys.
  child.click('Enter select')
  unchanged('the Enter entry on the review screen')
  child.click('y install')
  unchanged('the y entry on the review screen')

  local back_row, back_column = child.locate('Back to change')
  child.mouse('left', 'press', back_row, back_column)
  child.mouse('left', 'drag', row, column)
  child.mouse('left', 'release', row, column)
  unchanged('dragging onto Install')
  child.mouse('left', 'press', row, column)
  child.mouse('left', 'drag', 5, 5)
  child.mouse('left', 'drag', row, column)
  child.mouse('left', 'release', row, column)
  unchanged('dragging away from Install and back')
  child.mouse('left', 'press', row, column)
  child.mouse('left', 'release', 5, 5)
  child.mouse('left', 'release', row, column)
  unchanged('a release somewhere else')
  child.mouse('right', 'press', row, column)
  child.mouse('right', 'release', row, column)
  child.mouse('middle', 'press', row, column)
  child.mouse('middle', 'release', row, column)
  unchanged('the other buttons')

  -- A screen that is drawn again while the button is down cancels the click.
  child.mouse('left', 'press', row, column)
  child.resize(100, 31)
  child.mouse('left', 'release', row, column)
  assert(child.shows(child.at('review')), 'a click continued after resizing')
  child.resize(100, 30)

  -- Clicks made while the plan is being checked were aimed at the old screen.
  child.keys('<Esc>')
  child.expect(child.at('features'))
  child.lua('_G.delay = 700')
  local next_row, next_column = child.locate('Enter next')
  child.queue('left', 'press', next_row, next_column)
  child.queue('left', 'release', next_row, next_column)
  assert(vim.wait(5000, function()
    return child.lua('return _G.counts.checks') > 0
  end, 5))
  for _ = 1, 2 do
    child.queue('left', 'press', row, column)
    child.queue('left', 'release', row, column)
  end
  child.settle()
  child.expect(child.at('review'))
  assert(vim.deep_equal(before, child.visible()), 'a click on the previous screen reached the review')
  assert(child.counts().checks == 1)
  child.close()
end

function M.scrolling(driver)
  for _, case in ipairs({
    { 'C.UTF-8', 'Back to change', 'Cancel', 'Esc back' },
    { 'ko_KR.UTF-8', '이전 화면으로', '취소', 'Esc 이전' },
  }) do
    local locale, back, cancel, previous = unpack(case)
    local child = embedded(driver, 34, 10, locale)
    to_step(child, 'profile')
    local function top()
      return child.lua("return vim.fn.line('w0')")
    end

    -- The wheel moves the page, stops at both ends and keeps the choice.
    child.counts()
    for _ = 1, 20 do
      child.wheel('up', 4, 4)
    end
    assert(top() == 1, 'the page did not return to the top')
    child.wheel('down', 4, 4)
    assert(top() == 4, ('one step scrolled from 1 to %d'):format(top()))
    for _ = 1, 20 do
      child.wheel('down', 4, 4)
    end
    local last = child.lua("return vim.fn.line('$')")
    -- One row is the title and one the footer.
    assert(top() == last - 8 + 1, ('the last page starts at %d of %d'):format(top(), last))
    child.wheel('right', 4, 4)
    assert(child.lua('return vim.fn.winsaveview().leftcol') == 0)
    expect_counts(child, 0, 0, 0, 'scrolling')

    -- A click after scrolling hits what is shown and leaves the page in place.
    child.keys('<CR>')
    child.expect(child.at('languages'))
    child.wheel('down', 4, 4)
    child.wheel('down', 4, 4)
    local before = top()
    child.click('Go ')
    child.expect('> [ ] Go')
    assert(top() == before, 'a click moved the page')
    child.wheel('up', 4, 4)
    child.wheel('up', 4, 4)
    child.keys('<Space>')
    child.expect('> [x] Go')

    -- The focused item stays visible and clickable in every size.
    for _, size in ipairs({ { 80, 24 }, { 20, 8 }, { 34, 10 } }) do
      child.resize(size[1], size[2])
      child.expect('> [x] Go')
      child.click('Go ')
      child.expect('> [ ] Go')
      child.keys('<Space>')
      child.expect('> [x] Go')
    end

    to_step(child, 'review')
    for _ = 1, 20 do
      child.wheel('down', 4, 4)
    end
    assert(child.shows(cancel))
    child.click(back)
    child.expect(child.at('features'))
    child.click(previous)
    child.expect(child.at('languages'))
    child.close()
  end
end

return M
