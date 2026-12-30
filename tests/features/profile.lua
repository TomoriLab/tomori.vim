-- Covers profile loading, capability gating, language filtering and the settings shortcuts.
local scratch = vim.fn.tempname()
vim.fn.mkdir(scratch, 'p')

local function press(keys)
  vim.api.nvim_feedkeys(vim.keycode(keys), 'mx', false)
end

local function write(text)
  local path = vim.fs.joinpath(scratch, 'profile.json')
  local file = assert(io.open(path, 'w'))
  file:write(text)
  file:close()
  return path
end

local notices = {}
vim.notify = function(message)
  notices[#notices + 1] = message
end
local function last_notice()
  return notices[#notices] or ''
end

-- Loading.
local profile = require('tomori.profile')
local all = { 'python', 'c', 'cpp', 'swift', 'rust', 'go', 'typescript' }
local checkout = profile.load(vim.fs.joinpath(scratch, 'missing.json'))
assert(vim.deep_equal(checkout.languages, all) and checkout.agent and checkout.completion, vim.inspect(checkout))
assert(checkout.problem == nil, checkout.problem)

local developer = profile.load(write('{"profile":"developer","languages":["go","c","go"],"agent":false,"completion":false}'))
assert(developer.profile == 'developer' and vim.deep_equal(developer.languages, { 'go', 'c' }), vim.inspect(developer))
for _, empty in ipairs({ '[]', '{}' }) do
  local minimal = profile.load(write('{"profile":"minimal","languages":' .. empty .. ',"agent":false,"completion":false}'))
  assert(minimal.problem == nil and #minimal.languages == 0, vim.inspect(minimal))
end
for _, invalid in ipairs({
  '',
  '{ broken',
  'null',
  '{}',
  '{"profile":"agentic","languages":["cobol"],"agent":true,"completion":true}',
  '{"profile":"agentic","languages":[1],"agent":true,"completion":true}',
  '{"profile":"agentic","languages":{"go":true},"agent":true,"completion":true}',
  '{"profile":"agentic","languages":[],"agent":1,"completion":true}',
  (' '):rep(20000),
}) do
  local result = profile.load(write(invalid))
  assert(result.problem, 'accepted: ' .. invalid:sub(1, 80))
  assert(#result.languages == 0 and not result.agent and not result.completion, vim.inspect(result))
end
local copy = profile.get()
assert(vim.uv.fs_symlink(scratch .. '/missing.json', scratch .. '/dangling.json'))
assert(profile.load(scratch .. '/dangling.json').problem, 'a dangling link was treated as a checkout')
assert(profile.load(scratch).problem, 'a directory was treated as a checkout')
copy.languages[1] = 'changed'
assert(not vim.list_contains(profile.get().languages, 'changed'), 'callers can change the cached profile')

-- Replaces the active profile as a differently installed release would.
local function activate(values)
  package.loaded['tomori.profile'] = nil
  package.loaded['tomori.settings.ui'] = nil
  profile = require('tomori.profile')
  profile.load = function()
    return vim.deepcopy(values)
  end
end

-- Startup order and disabled commands. Feature modules are replaced by recorders.
local calls, originals = {}, {}
for _, name in ipairs({ 'explorer', 'packages', 'security', 'agent', 'completion' }) do
  originals[name] = package.loaded['tomori.' .. name]
  package.loaded['tomori.' .. name] = {
    setup = function()
      calls[#calls + 1] = name
    end,
  }
end
local tomori = require('tomori')

activate({ profile = 'minimal', languages = {}, agent = false, completion = false })
tomori.setup()
assert(vim.deep_equal(calls, { 'explorer', 'packages', 'security' }), vim.inspect(calls))
assert(vim.g.tomori_loaded == 1, 'startup did not finish')
for command, words in pairs({
  TomoriAgent = 'choco-pi agent',
  TomoriCompletion = 'AI completion',
  TomoriSuggest = 'AI completion',
  TomoriFormat = 'Python formatting',
}) do
  notices = {}
  vim.cmd(command)
  assert(#notices == 1 and last_notice():find(words, 1, true) and last_notice():find('minimal', 1, true),
    command .. ': ' .. vim.inspect(notices))
end
for _, lhs in ipairs({ '<leader>aa', '<leader>ai' }) do
  notices = {}
  press(lhs == '<leader>aa' and '<Space>aa' or '<Space>ai')
  assert(#notices == 1, lhs .. ' does not explain the missing feature')
end

-- Language servers.
local bin = vim.fs.joinpath(scratch, 'bin')
vim.fn.mkdir(bin)
for _, name in ipairs({ 'ty', 'clangd', 'gopls', 'rust-analyzer', 'typescript-language-server', 'sourcekit-lsp' }) do
  local path = vim.fs.joinpath(bin, name)
  vim.fn.writefile({ '#!/bin/sh', 'exit 1' }, path)
  vim.uv.fs_chmod(path, 448)
end
local saved_path, enable = vim.env.PATH, vim.lsp.enable
vim.env.PATH = bin
local enabled
vim.lsp.enable = function(name)
  enabled[#enabled + 1] = name
end
local group = vim.api.nvim_create_augroup('tomori_profile_test', { clear = true })
local function servers(languages)
  enabled = {}
  require('tomori.languages.lsp').setup(group, languages)
  table.sort(enabled)
  return enabled
end
assert(#servers({}) == 0, 'a server was enabled without a language')
assert(vim.deep_equal(servers({ 'cpp', 'go' }), { 'clangd', 'gopls' }), vim.inspect(enabled))
assert(vim.g.c_syntax_for_h == nil, 'C++ headers were changed to C')
assert(vim.deep_equal(vim.lsp.config.clangd.filetypes, { 'cpp', 'objcpp' }), vim.inspect(vim.lsp.config.clangd.filetypes))
assert(vim.deep_equal(servers({ 'c' }), { 'clangd' }), vim.inspect(enabled))
assert(vim.deep_equal(vim.lsp.config.clangd.filetypes, { 'c', 'objc' }), vim.inspect(vim.lsp.config.clangd.filetypes))
assert(vim.filetype.match({ filename = 'a.h', contents = { 'int x;' } }) == 'c', 'C headers have no server')
vim.g.c_syntax_for_h = nil
assert(#servers(all) == 6, vim.inspect(enabled))
vim.api.nvim_del_augroup_by_id(group)
vim.lsp.enable, vim.env.PATH = enable, saved_path

-- Settings shortcuts. Every command is replaced, so no feature or process starts.
local opened = {}
local function screens()
  for _, name in ipairs({ 'TomoriExplorer', 'TomoriPlugins', 'TomoriSecrets', 'TomoriCompletion', 'TomoriAgent' }) do
    vim.api.nvim_create_user_command(name, function()
      opened[#opened + 1] = name
    end, { force = true })
  end
end
screens()
local editor = vim.api.nvim_get_current_win()
local function settings_text()
  return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, true), '\n')
end

vim.cmd('Settings')
local window = vim.api.nvim_get_current_win()
assert(settings_text():find('Not installed', 1, true), settings_text())
notices = {}
press('i')
assert(vim.api.nvim_get_current_win() == window and #opened == 0, 'a disabled screen opened')
assert(last_notice():find('AI completion', 1, true), last_notice())
press('G<Space>')
assert(vim.api.nvim_get_current_win() == window and #opened == 0, 'a disabled row opened')
press('q')
assert(vim.api.nvim_get_current_win() == editor, 'q did not close settings')

activate({ profile = 'agentic', languages = all, agent = true, completion = true })
calls = {}
tomori.setup()
assert(vim.deep_equal(calls, { 'explorer', 'packages', 'security', 'agent', 'completion' }), vim.inspect(calls))
screens()
for key, command in pairs({ e = 'TomoriExplorer', p = 'TomoriPlugins', c = 'TomoriSecrets', i = 'TomoriCompletion', a = 'TomoriAgent' }) do
  opened = {}
  vim.cmd('Settings')
  assert(settings_text():find('Open [' .. key .. ']', 1, true), settings_text())
  press(key)
  assert(vim.deep_equal(opened, { command }), key .. ': ' .. vim.inspect(opened))
  assert(vim.api.nvim_get_current_win() == editor, 'settings stayed open behind ' .. command)
end
opened = {}
vim.cmd('Settings')
press('G<CR>')
assert(vim.deep_equal(opened, { 'TomoriAgent' }), 'Enter did not open the selected screen')

-- An unsaved draft is never lost, and tools never change a preference.
opened = {}
vim.cmd('Settings')
window = vim.api.nvim_get_current_win()
press('Gl')
press('h')
assert(not settings_text():find('* ', 1, true), 'a tool row changed a preference')
press('gg<Space>')
press('p')
assert(vim.api.nvim_get_current_win() == window and #opened == 0, 'a shortcut discarded the draft')
assert(last_notice():find('unsaved', 1, true), last_notice())
press('q')

-- Statusline.
local statusline = require('tomori.ui.statusline')
local previous = vim.g.tomori_ai_status
vim.g.tomori_ai_status = 'AI 50%\n' .. ('x'):rep(100)
local rendered = statusline.render()
assert(rendered:find('AI 50%%^@', 1, true) and not rendered:find('\n', 1, true), rendered)
assert(not rendered:find(('x'):rep(40), 1, true), 'the AI status was not shortened')
vim.g.tomori_ai_status = 1
statusline.render()
vim.g.tomori_ai_status = previous

for name, module in pairs(originals) do
  package.loaded['tomori.' .. name] = module
end
vim.fn.delete(scratch, 'rf')
