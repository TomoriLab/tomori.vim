-- Drives the plugin screen against the real vim.pack and local Git repositories.
-- Expects a disposable HOME; no operation can reach the network.
assert(vim.uv.os_homedir() ~= vim.uv.os_get_passwd().homedir, 'refusing to run in the real home directory')

local temporary = vim.fn.tempname()
vim.fn.mkdir(temporary, 'p')
-- The runner may shadow Git with a recording stub; these tests need the real one.
vim.env.PATH = '/usr/bin:/bin'
vim.env.GIT_CONFIG_NOSYSTEM = '1'
vim.env.GIT_CONFIG_GLOBAL = '/dev/null'
for _, name in ipairs({ 'http_proxy', 'https_proxy', 'HTTPS_PROXY', 'ALL_PROXY' }) do
  vim.env[name] = 'http://127.0.0.1:9'
end
vim.env.no_proxy, vim.env.NO_PROXY = nil, nil

local config, data = vim.fn.stdpath('config'), vim.fn.stdpath('data')
local lock_path = config .. '/nvim-pack-lock.json'
local state_path = config .. '/plugins.json'
local plugins = data .. '/site/pack/core/opt'

local function exists(path)
  return vim.uv.fs_lstat(path) ~= nil
end

local function read(path)
  return table.concat(vim.fn.readfile(path), '\n')
end

local function write(path, text)
  vim.fn.mkdir(vim.fs.dirname(path), 'p')
  vim.fn.writefile(vim.split(text, '\n'), path)
end

local function git(directory, ...)
  local command = { 'git', '-c', 'user.name=Test', '-c', 'user.email=test@example.invalid' }
  vim.list_extend(command, { '-c', 'commit.gpgsign=false', '-c', 'protocol.file.allow=always', ... })
  local result = vim.system(command, { cwd = directory, text = true }):wait()
  assert(result.code == 0, result.stderr)
  return vim.trim(result.stdout)
end

local function commit(directory, version)
  write(directory .. '/plugin/sample.lua', ('vim.g.sample_version = %d'):format(version))
  git(directory, 'add', '.')
  git(directory, 'commit', '--quiet', '-m', 'Version ' .. version)
  return git(directory, 'rev-parse', 'HEAD')
end

local function repository(name)
  local directory = temporary .. '/sources/' .. name
  vim.fn.mkdir(directory, 'p')
  git(directory, 'init', '--quiet', '--initial-branch=main')
  write(directory .. '/after/plugin/sample.lua', 'vim.g.sample_after = 1')
  return directory, commit(directory, 1)
end

-- Answers to prompts are queued; an unexpected prompt fails the test.
local answers, choices, messages = {}, {}, {}
vim.ui.input = function(_, callback)
  assert(#answers > 0, 'unexpected input prompt')
  callback(table.remove(answers, 1))
end
vim.fn.confirm = function(message, _, default)
  assert(default == 2, 'cancel must be the default choice')
  assert(#choices > 0, 'unexpected confirmation: ' .. message)
  messages[#messages + 1] = message
  return table.remove(choices, 1)
end
local notices = {}
vim.notify = function(message)
  notices[#notices + 1] = message
end

local function press(keys)
  vim.api.nvim_feedkeys(vim.keycode(keys), 'mx', false)
  assert(#answers == 0 and #choices == 0, 'a prompt did not appear; notices: ' .. vim.inspect(notices))
end

local function screen()
  return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '\n')
end

local function expect(text)
  -- Wrapping depends on the screen width, so whitespace is ignored.
  local found = screen():gsub('%s+', ''):find((text:gsub('%s+', '')), 1, true)
  assert(found, ('missing %q in:\n%s\n%s'):format(text, screen(), vim.inspect(notices)))
end

local function add(source, version, choice)
  answers = { source, version }
  choices = { choice }
  press('a')
end

local function lock()
  return vim.json.decode(read(lock_path)).plugins
end

if vim.fn.exists(':TomoriPlugins') == 0 then
  require('tomori.packages').setup()
end

-- Opening the list is read-only and starts no process.
local system = vim.system
vim.system = function()
  error('listing plugins started a process')
end
vim.cmd('TomoriPlugins')
expect('No plugins installed')
press('r')
assert(not exists(lock_path) and not exists(state_path) and not exists(plugins), 'listing wrote files')

-- Unsafe or unusable sources are refused before any confirmation.
for _, source in ipairs({
  'http://example.invalid/a/b',
  'ext::sh -c true',
  '--upload-pack=true',
  'git@example.invalid:a/b',
  'https://token@example.invalid/a/b',
  'https://example.invalid/a/..',
  'https://example.invalid/a/b?c',
  'owner/repository',
  temporary,
}) do
  answers = { source }
  press('a')
  assert(not exists(plugins), 'a refused source was used: ' .. source)
end
assert(#messages == 0)
vim.system = system

local source_parser = require('tomori.packages.source')
assert(source_parser.parse('https://example.invalid:8443/a/plugin.nvim.git/').name == 'plugin.nvim')
assert(select(2, source_parser.parse_version('--force')), 'an option was accepted as a version')
assert(source_parser.parse_version('^1.2'):has('1.3.0'))

-- Cancelling keeps the disk untouched; installing never runs the plugin.
local sample, first = repository('sample plugin/sample.nvim')
add(sample, '', 2)
assert(not exists(plugins .. '/sample.nvim') and not exists(lock_path), 'a cancelled install wrote files')

-- A commit editor inherits the index of the repository being committed.
local foreign_index = temporary .. '/foreign-index'
vim.env.GIT_INDEX_FILE = foreign_index
add(sample, '', 1)
expect('Installed "sample.nvim"')
assert(vim.env.GIT_INDEX_FILE == foreign_index, 'the environment was not restored')
assert(vim.env.GIT_TERMINAL_PROMPT == nil and vim.env.GIT_CONFIG_COUNT == nil)
assert(not exists(foreign_index), 'the inherited Git index was written')
vim.env.GIT_INDEX_FILE = nil
assert(lock()['sample.nvim'].rev == first)
assert(vim.g.sample_version == nil, 'installing ran the plugin')
expect('not loaded')
expect(first:sub(1, 8))

-- A failed download leaves neither a directory nor a lock entry.
add('https://example.invalid/a/unreachable', '', 1)
expect('Not installed')
assert(not exists(plugins .. '/unreachable') and lock().unreachable == nil)

-- A repository cannot make Git read other local repositories as submodules.
local parent = repository('parent')
git(parent, 'submodule', 'add', '--quiet', 'file://' .. vim.uri_from_fname(sample):sub(8), 'child')
git(parent, 'commit', '--quiet', '-m', 'Add submodule')
add(parent, '', 1)
expect('Not installed')
expect("transport 'file' not allowed")
assert(not exists(plugins .. '/parent') and lock().parent == nil)

-- Enabling persists the choice; loading runs plugin and after/plugin files.
press('<Space>')
assert(vim.deep_equal(vim.json.decode(read(state_path)), { version = 1, enabled = { 'sample.nvim' } }))
assert(vim.g.sample_version == nil, 'enabling ran the plugin')
press('l')
assert(vim.g.sample_version == 1 and vim.g.sample_after == 1, 'the plugin did not load')
expect('[x] on   loaded')

-- Starts a second editor whose Git records every use.
local root = vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(
  debug.getinfo(require('tomori.packages').setup, 'S').source:sub(2)
))))
local bin, git_log = temporary .. '/bin', temporary .. '/git.log'
write(bin .. '/git', ('#!/bin/sh\necho "$@" >>"%s"\nexit 1'):format(git_log))
assert(vim.uv.fs_chmod(bin .. '/git', 493))
write(temporary .. '/init.lua', ([[
vim.opt.runtimepath:prepend(%q)
require('tomori.packages').setup()
vim.api.nvim_create_autocmd('VimEnter', { callback = function()
  local lines = vim.api.nvim_exec2('silent TomoriPlugins', { output = true }).output
  local list = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '\n')
  io.stdout:write(vim.json.encode({ version = vim.g.sample_version, after = vim.g.sample_after, list = lines .. list }))
  vim.cmd('qa!')
end })]]):format(root))
local function restart(...)
  local command = { vim.v.progpath, '--headless', '-n', '-i', 'NONE', '-u', temporary .. '/init.lua', ... }
  local result = vim.system(command, { env = { PATH = bin }, text = true, timeout = 20000 }):wait()
  assert(result.code == 0, result.stderr)
  assert(not exists(git_log), 'startup ran git')
  return vim.json.decode(result.stdout)
end
local restarted = restart()
assert(restarted.version == 1 and restarted.after == 1, vim.inspect(restarted))
assert(restart('--noplugin').version == nil, '--noplugin loaded a plugin')

-- Updates need consent to fetch and a written review to apply.
local second = commit(sample, 2)
choices = { 2 }
press('u')
assert(not exists(plugins .. '/sample.nvim/.git/FETCH_HEAD'), 'a cancelled check fetched')
local function head()
  return vim.trim(read(plugins .. '/sample.nvim/.git/HEAD'))
end
local function open_review()
  choices = { 1 }
  press('u')
  assert(vim.bo.filetype == 'nvim-pack', 'the review did not open: ' .. vim.inspect(notices))
  assert(head() == first and lock()['sample.nvim'].rev == first, 'the update skipped the review')
end
open_review()
vim.cmd('quit')
vim.wait(1000, function()
  return vim.bo.filetype ~= 'nvim-pack'
end)
assert(head() == first, 'closing the review applied it')
vim.cmd('TomoriPlugins')
open_review()
vim.env.GIT_INDEX_FILE = foreign_index
vim.cmd('write')
vim.env.GIT_INDEX_FILE = nil
assert(not exists(foreign_index), 'applying an update wrote the inherited Git index')
assert(head() == second and lock()['sample.nvim'].rev == second, 'the update was not applied: ' .. vim.inspect(notices))
assert(vim.wait(1000, function()
  return vim.bo.filetype ~= 'nvim-pack'
end))
vim.cmd('TomoriPlugins')
expect('restart')
assert(restart().version == 2)

-- Tags pin a version.
local tagged, tagged_commit = repository('tagged')
git(tagged, 'tag', 'v1.0.0')
commit(tagged, 3)
add(tagged, 'v1.0.0', 1)
assert(lock().tagged.rev == tagged_commit and lock().tagged.version == "'v1.0.0'")
press('G')
expect('Version  v1.0.0')

-- vim.pack's cached lockfile must not overwrite another session's changes.
local original_lock = read(lock_path)
write(lock_path, (original_lock:gsub(second, first)))
local changed_lock = read(lock_path)
choices = { 1 }
press('x')
expect('changed outside this session')
assert(exists(plugins .. '/tagged') and read(lock_path) == changed_lock)
write(lock_path, original_lock)

-- vim.pack would delete a linked plugin directory, so operations stop first.
assert(vim.uv.fs_symlink(tagged, plugins .. '/linked'))
press('r')
expect('Neovim could delete it')
press('x')
press('U')
assert(exists(plugins .. '/linked') and exists(plugins .. '/tagged'))
assert(vim.uv.fs_unlink(plugins .. '/linked'))

-- A locked but missing plugin is reported, never downloaded at startup.
assert(vim.uv.fs_rename(plugins .. '/sample.nvim', temporary .. '/moved'))
restarted = restart()
assert(restarted.version == nil and restarted.list:find('missing', 1, true), vim.inspect(restarted))
assert(not exists(plugins .. '/sample.nvim'))
press('r')
expect('Press R to restore it')
press('u')
local restore_script = temporary .. '/restore.lua'
write(restore_script, [[
local ok, err = require('tomori.packages.manager').restore()
io.stdout:write(ok and 'restored' or err)
vim.cmd('qa!')]])
-- Restoring needs a fresh session because vim.pack reads the lockfile once.
local result = vim
  .system({
    vim.v.progpath, '--headless', '-n', '-i', 'NONE',
    '-u', temporary .. '/init.lua', '-c', 'luafile ' .. vim.fn.fnameescape(restore_script),
  }, { text = true, timeout = 20000 })
  :wait()
assert(result.stdout == 'restored', vim.inspect(result))
assert(head() == second, 'the locked commit was not restored')

-- Removal asks first and warns about local work.
press('r')
press('gg')
write(plugins .. '/sample.nvim/notes.txt', 'mine')
choices = { 2 }
press('x')
assert(messages[#messages]:find('local changes', 1, true), messages[#messages])
assert(exists(plugins .. '/sample.nvim/notes.txt'), 'a cancelled removal deleted files')
choices = { 1 }
press('x')
expect('Removed "sample.nvim"')
assert(not exists(plugins .. '/sample.nvim') and lock()['sample.nvim'] == nil)
assert(not read(state_path):find('sample', 1, true), 'a removed plugin stayed enabled')
assert(exists(sample .. '/plugin/sample.lua'), 'removal touched the source repository')

-- A file with unknown content is neither used nor overwritten.
local custom = '{"version":1,"enabled":["tagged"],"custom":true}'
write(state_path, custom)
press('<Space>')
expect('plugins.json is not usable')
assert(read(state_path) == custom)
assert(restart().version == nil)

press('q')
vim.fn.delete(temporary, 'rf')
