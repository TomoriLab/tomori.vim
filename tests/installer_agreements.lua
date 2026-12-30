-- Tests of the terms and license screens and of the offer to set up missing
-- tools. Loaded by tests/installer_tui.lua, with synthetic documents only.
local M = {}

local function write(path, text)
  local file = assert(io.open(path, 'wb'))
  file:write(text)
  file:close()
end

local function remove(path)
  if vim.uv.fs_lstat(path) then
    assert(vim.uv.fs_unlink(path))
  end
end

local function shows(child, text)
  return table.concat(child.rows(), '\n'):find(text, 1, true) ~= nil
end

local function long_text(name)
  local lines = { 'SYNTHETIC ' .. name .. ' FIRST', '' }
  for index = 1, 80 do
    table.insert(lines, ('%d. synthetic  text\tfor tests'):format(index))
  end
  table.insert(lines, '    SYNTHETIC ' .. name .. ' LAST')
  return table.concat(lines, '\n') .. '\n'
end

-- Reading rules for the files, without any screen.
local function reader(source, box)
  local agreements = dofile(source .. '/installer/agreements.lua')
  local path = box .. '/document'
  assert(agreements.read(path).status == 'absent')
  local function expect(text, reason)
    write(path, text)
    local result = agreements.read(path)
    assert(result.status == (reason and 'unsafe' or 'present') and result.reason == reason, vim.inspect(result):sub(1, 300))
    return result.text
  end
  assert(expect('\239\187\191a\r\n\tb\f한국어\n') == 'a\n\tb\n한국어\n')
  assert(#expect(('a'):rep(agreements.MAX_BYTES)) == agreements.MAX_BYTES)
  assert(expect('é 한국어 \240\159\141\133') == 'é 한국어 \240\159\141\133')
  for _, invalid in ipairs({ '\192\128', '\237\160\128', '\224\128\128', '\244\144\128\128', '한\149', '\228\189' }) do
    expect('a' .. invalid .. 'b', 'encoding')
  end
  expect(('a'):rep(agreements.MAX_BYTES + 1), 'size')
  expect('', 'empty')
  expect(' \n\t\n', 'empty')
  for _, text in ipairs({ 'a\0b', 'a\27[2Jb', 'a\rb', 'a\255b', 'a\194\155b', 'a\226\128\174b', 'a\226\129\166b', 'a\127b' }) do
    expect(text, 'encoding')
  end
  if vim.uv.getuid() ~= 0 then
    assert(vim.uv.fs_chmod(path, 0))
    assert(agreements.read(path).reason == 'read')
  end
  remove(path)
  assert(vim.uv.fs_symlink('missing', path))
  assert(agreements.read(path).reason == 'type', 'a dangling link was reported as a missing file')
  remove(path)
  assert(vim.uv.fs_mkdir(path, 448))
  assert(agreements.read(path).reason == 'type')
  assert(vim.uv.fs_rmdir(path))
  vim.fn.system({ '/usr/bin/mkfifo', path })
  assert(vim.v.shell_error == 0 and agreements.read(path).reason == 'type')
  remove(path)
end

local TEXT = {
  en = {
    locale = 'C.UTF-8', next = 'Enter next', terms = 'I accept these terms', license = 'I accept this license',
    read = 'I have read this page', decline = 'Decline and cancel', back = 'Esc back', check = '> Check again',
    no_terms = 'no TERMS.md', no_license = 'no LICENSE file', changed = 'The file changed after',
    review = '> Back to change', done = 'Installation complete.', unchanged = 'There is nothing to do.', close = '> Close',
    setup = 'Set up tools', install_tools = 'Install and set up tools',
  },
  ko = {
    locale = 'ko_KR.UTF-8', next = 'Enter 다음', terms = '이 약관에 동의합니다', license = '이 라이선스에 동의합니다',
    read = '이 내용을 읽었습니다', decline = '거부하고 취소', back = 'Esc 이전', check = '> 다시 확인',
    no_terms = 'TERMS.md가 없어', no_license = 'LICENSE 파일이 없어', changed = '확인한 뒤에 파일이',
    review = '> 이전 화면으로', done = '설치를 마쳤습니다.', unchanged = '변경할 내용이 없습니다.', close = '> 닫기',
    setup = '도구 구성', install_tools = '설치 후 도구 구성',
  },
}

local function to_requirements(child, at)
  child.keys('<CR>', at('terms'))
  child.consent()
  child.keys('<CR>', at('license'))
  child.consent()
  child.keys('<CR>', at('requirements'))
end

local function to_review(child, at)
  to_requirements(child, at)
  for _, name in ipairs({ 'profile', 'languages', 'features', 'review' }) do
    child.keys('<CR>', at(name))
  end
end

-- Without the files, the screens say so and never speak of acceptance.
local function absent(driver, text)
  local at = driver.at
  local child = driver.attach(driver.source, 120, 50, text.locale)
  child.expect(at('welcome'))
  for _, message in ipairs({ text.no_terms, text.no_license }) do
    child.keys('<CR>', message)
    child.expect('[ ] ' .. text.read)
    for _, other in ipairs({ text.terms, text.license, text.decline }) do
      assert(not shows(child, other), 'acceptance was offered without a text')
    end
    child.consent()
  end
  child.quit()
end

local function present(driver, text, terms, license)
  local at = driver.at
  write(terms, long_text('TERMS'))
  write(license, long_text('LICENSE'))
  for _, size in ipairs({ { 140, 42 }, { 80, 24 }, { 34, 10 } }) do
    local child = driver.attach(driver.source, size[1], size[2], text.locale)
    local function top()
      return child.lua("return vim.fn.line('w0')")
    end
    child.expect(at('welcome'))
    child.keys('<CR>', at('terms'))
    assert(top() == 1 and not shows(child, text.terms), 'the document does not start at its top')
    local shown = child.lua("return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '\\n')")
    for _, wanted in ipairs({ 'SYNTHETIC TERMS FIRST', '80. synthetic', '    SYNTHETIC TERMS LAST' }) do
      assert(shown:find(wanted, 1, true), wanted .. ' is missing')
    end
    if size[1] > 34 then
      assert(shown:find('9. synthetic  text      for tests', 1, true), 'the spacing changed')
    end

    -- Keys and the wheel scroll. The position survives a resize.
    child.input('j')
    assert(top() == 2, 'down did not scroll one line')
    child.input('k')
    child.input('k')
    assert(top() == 1)
    child.input('<PageDown>')
    local page = top()
    assert(page > 2, 'page down did not scroll')
    vim.rpcrequest(child.channel, 'nvim_input_mouse', 'wheel', 'down', '', 0, 4, 4)
    vim.wait(50)
    assert(top() == page + 3, 'the wheel did not scroll')
    child.resize(size[1] - 4, size[2] + 1)
    assert(top() > 1 and not shows(child, text.terms), 'resizing lost the position')
    child.resize(size[1], size[2])

    -- A box outside the screen cannot be checked.
    child.input('<Home>')
    child.input('<Space>')
    child.expect('> [ ] ' .. text.terms)
    assert(shows(child, at('terms')))
    child.input('<CR>')
    child.click(text.next, '> [ ] ' .. text.terms)
    assert(shows(child, at('terms')), 'the terms were skipped')
    child.click(text.terms, '> [x] ' .. text.terms)
    child.click(text.next, at('license'))
    -- Both documents need their own consent, and going back keeps the first.
    child.input('<CR>')
    child.expect('> [ ] ' .. text.license)
    child.click(text.back, at('terms'))
    child.input('<End>')
    child.expect('[x] ' .. text.terms)
    child.input('<Home>')
    child.input('<CR>')
    child.expect('> [x] ' .. text.terms)
    child.keys('<CR>', at('license'))
    child.input('<CR>')
    child.expect('> [ ] ' .. text.license)
    child.keys('<Tab>', text.decline)
    child.input('<Tab>')
    child.expect('> ' .. text.decline)
    child.quit('<CR>')
  end
end

-- A text that changes after it was accepted has to be accepted again.
local function changed(driver, text, terms, license)
  local at = driver.at
  local child = driver.attach(driver.source, 80, 24, text.locale)
  child.expect(at('welcome'))
  to_review(child, at)
  write(license, 'SYNTHETIC LICENSE CHANGED\n')
  child.keys('y', at('license'))
  child.expect(text.changed)
  child.expect('SYNTHETIC LICENSE CHANGED')
  child.consent()
  for _, name in ipairs({ 'requirements', 'profile', 'languages', 'features', 'review' }) do
    child.keys('<CR>', at(name))
  end
  remove(terms)
  child.input('<Tab>')
  child.keys('<CR>', at('terms'))
  child.expect(text.changed)
  child.input('<End>')
  child.expect('[ ] ' .. text.read)
  child.quit()

  -- An unsafe file stops the setup until it is replaced.
  assert(vim.uv.fs_symlink(license, terms))
  child = driver.attach(driver.source, 80, 24, text.locale)
  child.expect(at('welcome'))
  child.keys('<CR>', text.check)
  assert(not shows(child, 'SYNTHETIC') and not shows(child, '[ ]'))
  child.keys('<CR>', text.check)
  remove(terms)
  child.click(text.check:sub(3), text.next)
  child.consent()
  child.expect('> [x] ' .. text.read)
  child.quit()
  remove(license)
  assert(not vim.uv.fs_stat(vim.env.XDG_DATA_HOME), 'files were installed without consent')
end

-- The terms are shown in the setup language only, and consent does not carry over.
local function translated(driver, english, korean)
  local at = driver.at
  write(english, 'SYNTHETIC ENGLISH\n')
  write(korean, 'SYNTHETIC 한국어\n')
  local child = driver.attach(driver.source, 120, 50, TEXT.ko.locale)
  child.expect(at('welcome'))
  child.keys('<CR>', 'SYNTHETIC 한국어')
  assert(not shows(child, 'SYNTHETIC ENGLISH') and shows(child, 'TERMS.ko.md'))
  child.consent()
  child.keys('l', 'SYNTHETIC ENGLISH')
  assert(not shows(child, 'SYNTHETIC 한국어') and not shows(child, 'TERMS.ko.md'))
  child.expect('[ ] ' .. TEXT.en.terms)
  child.expect('The setup language changed')
  child.input('<Esc>')
  to_review(child, at)
  child.keys('l', TEXT.ko.review)
  child.keys('y', '설치 언어가 바뀌었습니다')
  child.expect('SYNTHETIC 한국어')
  child.expect('[ ] ' .. TEXT.ko.terms)
  child.quit()

  -- An unsafe translation is not replaced by the other text.
  remove(korean)
  assert(vim.uv.fs_symlink(english, korean))
  child = driver.attach(driver.source, 120, 50, TEXT.ko.locale)
  child.expect(at('welcome'))
  child.keys('<CR>', TEXT.ko.check)
  child.expect('TERMS.ko.md')
  assert(not shows(child, 'SYNTHETIC'))
  child.keys('l', 'SYNTHETIC ENGLISH')
  child.quit()
  remove(korean)
  remove(english)
end

-- The offer follows the button that closes the screens and only sets the status.
local function dependencies(driver, text, box, first)
  local at = driver.at
  local function open(path, columns, lines, profile_keys)
    local child = driver.attach(driver.source, columns or 80, lines or 24, text.locale, path)
    child.expect(at('welcome'))
    to_requirements(child, at)
    child.keys('<CR>', at('profile'))
    if profile_keys then
      child.input(profile_keys)
    end
    for _, name in ipairs({ 'languages', 'features', 'review' }) do
      child.keys('<CR>', at(name))
    end
    return child
  end
  local none, some = box .. '/no tools', box .. '/some tools'
  if first then
    -- The usual installation stays offline and offers the tools at its end.
    local child = open(none, 100, 50)
    for _, name in ipairs({
      'Git', 'ripgrep', 'ruff', 'ty', 'clangd', 'sourcekit-lsp', 'rust-analyzer', 'gopls',
      'typescript-language-server', 'typescript', 'choco-pi', 'secret-tool',
    }) do
      child.expect(name)
    end
    child.expect(text.install_tools)
    child.quit('q', 0)
    child = open(none)
    child.keys('y', text.done)
    child.expect(text.close)
    child.expect('secret-tool')
    child.input('<Tab>')
    child.expect('> ' .. text.setup)
    child.quit('<CR>', 42)

    -- A failed installation never leads to the setup of tools.
    local init = driver.source .. '/init.lua'
    local original = table.concat(vim.fn.readfile(init, 'b'), '\n')
    write(init, original .. 'this is not Lua\n')
    child = open(none)
    child.input('<Tab><Tab>')
    child.expect('> ' .. text.install_tools)
    child.keys('<CR>', 'release failed its startup test')
    assert(not shows(child, text.setup), 'tools were offered after a failure')
    child.quit('q', 1)
    write(init, original)
  end

  -- Choosing both at once closes the screens after the installation. The other
  -- profile makes this a new release in either language.
  local child = open(none, 34, 10, first and 'k' or 'j')
  child.input('<Tab><Tab>')
  child.expect('> ' .. text.install_tools)
  child.quit('<CR>', 42)

  -- Nothing to install: closing stays the default and the offer follows it.
  child = open(none)
  child.expect(text.unchanged)
  child.expect(text.close)
  child.expect(text.setup)
  child.quit('<CR>', 10)
  child = open(none, 34, 10)
  child.input('<Tab><Tab>')
  child.expect('> ' .. text.setup)
  child.quit('<CR>', 42)
  child = open()
  child.expect(text.unchanged)
  assert(not shows(child, text.setup), 'installed tools were offered')
  child.quit('q', 10)

  -- Only tools of the selection count.
  child = open(some, 80, 40, first and 'k' or 'kk')
  child.expect('minimal')
  assert(not shows(child, text.install_tools), 'tools outside the selection were offered')
  child.quit('q', 0)
end

-- Terms can reflow between words, but the entire document must stay in order.
local function prose(lines)
  return vim.trim((table.concat(lines, ' '):gsub('%s+', ' ')))
end

local function check_terms(child, path, other, columns, sections)
  local source = vim.fn.readfile(path)
  source[1] = source[1]:gsub('^# ', '')
  local shown = child.lua('return vim.api.nvim_buf_get_lines(0, 0, -1, false)')
  local page = prose(shown)
  local visible = child.rows()
  local opening = vim.split(table.concat(source, '\n'), '\n\n', { plain = true })
  local first = prose(vim.list_slice(opening, 1, sections + 1))
  assert(prose(visible):find(first, 1, true), 'the opening terms are not visible:\n' .. table.concat(visible, '\n'))
  assert(page:find(prose(source), 1, true), path .. ' is not shown in full and in order')
  assert(page:find(vim.fs.basename(path), 1, true), 'the terms filename is missing')
  for _, line in ipairs(vim.fn.readfile(other)) do
    local translated = line:gsub('^# ', '')
    assert(#translated < 20 or not page:find(translated, 1, true), 'the terms of both languages are mixed')
  end

  for _, line in ipairs(shown) do
    assert(vim.fn.strdisplaywidth((line:gsub('%s+$', ''))) <= columns, 'overflow: ' .. line)
  end
  -- A short fragment inside a paragraph indicates a second wrap at a source newline.
  local lines = vim.tbl_map(vim.trim, shown)
  assert(vim.list_contains(lines, source[1]), 'the terms title is not on its own line')
  for _, section in ipairs(vim.list_slice(opening, 2)) do
    local heading = section:match('^[^\n]+')
    local index = vim.fn.index(lines, heading)
    assert(index >= 0, 'missing heading: ' .. heading)
    local row = index + 2
    local paragraph = prose({ section })
    while lines[row] and lines[row] ~= '' and not vim.endswith(paragraph, lines[row]) do
      assert(vim.fn.strdisplaywidth(lines[row]) >= columns / 2, 'short interior line: ' .. lines[row])
      row = row + 1
    end
  end
end

function M.shipped(driver)
  local terms = { en = 'installer/legal/TERMS.md', ko = 'installer/legal/TERMS.ko.md' }
  for language, text in pairs(TEXT) do
    local path = driver.source .. '/' .. terms[language]
    local other = driver.source .. '/' .. terms[language == 'en' and 'ko' or 'en']
    local child = driver.attach(driver.source, 80, 24, text.locale)
    child.expect(driver.at('welcome'))
    child.keys('<CR>', driver.at('terms'))
    check_terms(child, path, other, 80, 2)
    child.resize(48, 16)
    check_terms(child, path, other, 48, 1)
    child.resize(80, 24)
    child.consent()
    child.keys('<CR>', driver.at('license'))
    -- The license retains its original line breaks at the usual width.
    local shown = child.lua('return vim.api.nvim_buf_get_lines(0, 0, -1, false)')
    local row = 0
    for _, line in ipairs(vim.fn.readfile(driver.source .. '/LICENSE')) do
      if vim.trim(line) ~= '' then
        repeat
          row = row + 1
        until not shown[row] or vim.trim(shown[row]) == vim.trim(line)
        assert(shown[row], 'LICENSE is not shown in full: ' .. line)
      end
    end
    child.consent()
    child.quit()
  end
end

function M.run(driver)
  local box = assert(vim.env.TOMORI_TEST_BOX)
  local legal = driver.source .. '/installer/legal'
  local terms, license = legal .. '/TERMS.md', driver.source .. '/LICENSE'
  reader(driver.source, box)
  for _, language in ipairs({ 'en', 'ko' }) do
    absent(driver, TEXT[language])
    assert(vim.uv.fs_mkdir(legal, 493))
    present(driver, TEXT[language], terms, license)
    changed(driver, TEXT[language], terms, license)
    assert(vim.uv.fs_rmdir(legal))
  end
  assert(vim.uv.fs_mkdir(legal, 493))
  translated(driver, terms, legal .. '/TERMS.ko.md')
  assert(vim.uv.fs_rmdir(legal))
  dependencies(driver, TEXT.en, box, true)
  dependencies(driver, TEXT.ko, box, false)
end

return M
