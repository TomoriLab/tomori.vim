-- Controlled updates for "tomorivictl update". The manager loads this file by
-- absolute path and owns activation. This module selects a release tag, fetches
-- it into a private directory and hands plain files to ctx.apply(). No fetched
-- code runs before the tag has been verified.

local uv = vim.uv
local REMOTE = 'https://github.com/TomoriLab/tomori.vim.git'
local METADATA_TIMEOUT = 30000
local FETCH_TIMEOUT = 120000
local RELEASE_PATHS = { 'init.lua', 'lua', 'installer', 'bin', 'LICENSE' }

local function fail(...)
  error({ message = string.format(...) }, 0)
end

local function usage_fail(...)
  error({ message = string.format(...) .. '\nTry "tomorivictl help"', status = 2 }, 0)
end

-- Paths and Git messages may contain terminal control sequences.
local function printable(text)
  return (text:gsub('\194[\128-\159]', '?'):gsub('%c', '?'))
end

local function say(...)
  io.stdout:write(string.format(...), '\n')
  io.stdout:flush()
end

-- Options ---------------------------------------------------------------------

-- Each channel includes the ones before it, and each stage of the preview
-- channel includes the more mature ones. The first prerelease identifier
-- decides how much a version needs; unknown identifiers are in no channel, so
-- that only --version can select them.
local CHANNELS = { stable = 1, preview = 4, snapshot = 5 }
local STAGES = { rc = 2, beta = 3, alpha = 4 }
local PRERELEASES = { rc = 2, beta = 3, alpha = 4, preview = 4, snapshot = 5 }

-- Returns the canonical channel and, for preview only, its stage; nil if they
-- are invalid. Without a stage, preview means alpha and "beta" is the former
-- name of preview.
local function resolve_channel(name, stage)
  if name == 'beta' and not stage then
    name = 'preview'
  end
  if name == 'preview' then
    stage = (stage or 'alpha'):lower()
    if STAGES[stage] then
      return name, stage
    end
  elseif CHANNELS[name] and not stage then
    return name
  end
end

-- The alpha stage is saved without its name, as before stages existed.
local function channel_text(name, stage)
  return stage and stage ~= 'alpha' and name .. ' ' .. stage or name
end

-- Reads what channel_text() wrote, and nothing else.
local function parse_channel(text)
  local name, stage = text:match('^(%l+) (%l+)$')
  name, stage = resolve_channel(name or text, stage)
  if name and channel_text(name, stage) == text then
    return name, stage
  end
end

local function channel_label(name, stage)
  return stage and ('%s (%s)'):format(name, stage) or name
end

local function in_channel(version, channel, stage)
  local required = version.prerelease and PRERELEASES[version.prerelease[1]]
  if version.prerelease and not required then
    return false
  end
  return (required or CHANNELS.stable) <= (stage and STAGES[stage] or CHANNELS[channel])
end

local FLAGS = { ['--check'] = 'check', ['--json'] = 'json', ['--yes'] = 'yes' }
local VALUES = {
  ['--source'] = 'source',
  ['--version'] = 'version',
  ['--channel'] = 'channel',
  ['--stage'] = 'stage',
  ['--commit'] = 'commit',
}

local function is_oid(text)
  return (#text == 40 or #text == 64) and not text:find('[^%da-f]')
end

-- Build metadata has no precedence, so releases must not use it.
local function is_release(semver, version)
  return not version:find('+', 1, true) and semver.parse(version) ~= nil
end

local function parse_options(semver, args)
  local options = {}
  local index = 1
  while index <= #args do
    local argument = args[index]
    local name, value = argument:match('^(%-%-%l+)=(.*)$')
    name = name or argument
    if FLAGS[name] and not value then
      options[FLAGS[name]] = true
    elseif VALUES[name] then
      if not value then
        index = index + 1
        value = args[index]
      end
      if not value or value == '' then
        usage_fail('%s needs a value', name)
      end
      options[VALUES[name]] = value
    else
      usage_fail('unknown argument: %s', printable(argument))
    end
    index = index + 1
  end

  if options.check and options.yes then
    usage_fail('--check and --yes cannot be combined')
  elseif options.json and not (options.check or options.yes) then
    usage_fail('--json needs --check or --yes')
  elseif options.version and options.channel then
    usage_fail('--version and --channel cannot be combined')
  elseif options.version and options.stage then
    usage_fail('--version and --stage cannot be combined')
  elseif options.channel and not resolve_channel(options.channel) then
    usage_fail('--channel must be stable, preview or snapshot')
  elseif options.stage and not resolve_channel('preview', options.stage) then
    usage_fail('--stage must be alpha, beta or rc')
  elseif options.stage and options.channel and options.channel ~= 'preview' then
    usage_fail('--stage can only be combined with --channel preview')
  end
  if options.channel then
    options.channel, options.stage = resolve_channel(options.channel, options.stage)
  end
  if options.version then
    local version = options.version:gsub('^v', '')
    if not is_release(semver, version) then
      usage_fail('not a release version: %s', printable(options.version))
    end
    options.version = version
  end
  if options.commit then
    options.commit = options.commit:lower()
    if not is_oid(options.commit) then
      usage_fail('--commit needs a full commit ID')
    end
  end
  return options
end

-- A local repository is trusted because the user named it. Only a directory is
-- accepted, so --source can never select a URL or a transport helper.
local function resolve_source(path)
  if not path then
    return { location = REMOTE, protocol = 'https', remote = true }
  end
  local directory = uv.fs_realpath(path)
  local stat = directory and uv.fs_stat(directory)
  if not stat or stat.type ~= 'directory' then
    usage_fail('--source must be a local Git directory: %s', printable(path))
  end
  return { location = directory, protocol = 'file', remote = false }
end

-- Git -------------------------------------------------------------------------

-- Every Git process gets only this environment. User and system configuration,
-- credential helpers, proxies, hooks and URL rewrites therefore have no effect.
local function open_tools(directory, source)
  local home = directory .. '/home'
  vim.fn.mkdir(home, 'p', 448)
  local path = vim.tbl_filter(function(entry)
    return entry:sub(1, 1) == '/'
  end, vim.split(vim.env.PATH or '', ':', { plain = true }))
  local env = {
    PATH = table.concat(path, ':'),
    HOME = home,
    XDG_CONFIG_HOME = home,
    TMPDIR = home,
    LC_ALL = 'C',
    GIT_DIR = directory .. '/repository',
    GIT_CONFIG_NOSYSTEM = '1',
    GIT_CONFIG_GLOBAL = '/dev/null',
    GIT_ATTR_NOSYSTEM = '1',
    GIT_ALLOW_PROTOCOL = source.protocol,
    GIT_TERMINAL_PROMPT = '0',
    GIT_NO_LAZY_FETCH = '1',
  }
  local function run(command, options)
    -- A separate process group lets a timeout also stop transport helpers.
    local started, process = pcall(vim.system, command, {
      cwd = home,
      env = env,
      clear_env = true,
      detach = true,
      stdin = options.stdin,
      timeout = options.timeout or METADATA_TIMEOUT,
    })
    if not started then
      if command[1] == 'gpg' then
        fail('cannot run gpg; install GnuPG to verify remote updates')
      end
      fail('cannot run git; install Git 2.34 or later')
    end
    local waited, result = pcall(process.wait, process)
    if not waited or not result or result.code == 124 or result.signal ~= 0 then
      uv.kill(-process.pid, 'sigkill')
      fail('%s timed out or was interrupted', options.name)
    end
    if result.code ~= 0 then
      if command[1] == 'gpg' then
        fail('%s', options.failure)
      end
      local detail = printable(vim.trim(result.stderr):gsub('%s*\n%s*', '; ')):sub(1, 500)
      fail('%s', options.failure .. (detail ~= '' and ': ' .. detail or ''))
    end
    return result.stdout
  end
  local function git(arguments, options)
    options = options or {}
    options.name = 'git ' .. (options.name or arguments[1])
    options.failure = options.failure or 'git ' .. arguments[1] .. ' failed'
    local command = { 'git', '-c', 'http.followRedirects=false', '-c', 'fetch.fsckObjects=true' }
    return run(vim.list_extend(command, arguments), options)
  end
  local function gpg(arguments, input, failure)
    local command = {
      'gpg', '--no-options', '--homedir', home, '--batch', '--no-tty', '--no-autostart',
      '--no-auto-key-locate', '--no-auto-key-retrieve', '--no-auto-key-import', '--status-fd=1',
    }
    return run(vim.list_extend(command, arguments), { name = 'gpg', stdin = input, failure = failure })
  end
  return git, gpg
end

-- Release selection -----------------------------------------------------------

local function list_releases(semver, git, source)
  local releases = {}
  local output = git({ 'ls-remote', '--tags', '--', source.location }, { failure = 'cannot read release tags' })
  for line in vim.gsplit(output, '\n', { plain = true, trimempty = true }) do
    local oid, version, peeled = line:match('^(%x+)\trefs/tags/v([%w.-]+)(.*)$')
    if oid and is_oid(oid) and (peeled == '' or peeled == '^{}') and is_release(semver, version) then
      local release = releases[version] or { version = version, tag = 'v' .. version }
      releases[version] = release
      release[peeled == '' and 'object' or 'peeled'] = oid
    end
  end
  return releases
end

local function select_release(semver, releases, options)
  if options.version then
    return releases[options.version] or fail('release not found: v%s', options.version)
  end
  local latest
  for version, release in pairs(releases) do
    if in_channel(semver.parse(version), options.channel, options.stage) then
      if not latest or semver.compare(version, latest.version) > 0 then
        latest = release
      end
    end
  end
  return latest
end

local function find_candidate(semver, git, source, options)
  local release = select_release(semver, list_releases(semver, git, source), options)
  if not release then
    return nil
  end
  if source.remote and not release.peeled then
    fail('release tag %s is not a signed annotated tag', release.tag)
  end
  if not release.object then
    fail('incomplete release tag: %s', release.tag)
  end
  release.commit = release.peeled or release.object
  if options.commit and options.commit ~= release.commit then
    fail('release %s is commit %s, not the requested %s', release.tag, release.commit, options.commit)
  end
  return release
end

-- Acquisition -----------------------------------------------------------------

local function require_signers(path)
  local stat = uv.fs_lstat(path)
  if not stat or stat.type ~= 'file' or stat.size == 0 then
    fail('no trusted release signers; add the publisher\'s armored OpenPGP public key to %s', printable(path))
  end
  local keys = table.concat(vim.fn.readfile(path, 'b'), '\n')
  if not keys:match('^%s*%-%-%-%-%-BEGIN PGP PUBLIC KEY BLOCK%-%-%-%-%-\r?\n')
    or not keys:match('\n%-%-%-%-%-END PGP PUBLIC KEY BLOCK%-%-%-%-%-%s*$')
    or keys:find('-----BEGIN PGP PRIVATE KEY BLOCK-----', 1, true) then
    fail('expected armored OpenPGP public keys in %s', printable(path))
  end
  return keys
end

local function verify_tag(git, gpg, release, keys, directory)
  local content = git({ 'cat-file', 'tag', release.object })
  local header = content:match('^(.-)\n\n') or ''
  -- The signed name prevents an older signed tag from being served as a newer one.
  if header:match('\ntag ([^\n]*)') ~= release.tag then
    fail('release tag %s was signed under another name', release.tag)
  end
  local split = content:find('\n-----BEGIN PGP SIGNATURE-----\n', 1, true)
  if not split or not content:match('\n%-%-%-%-%-END PGP SIGNATURE%-%-%-%-%-\n?$')
    or content:find('\n-----BEGIN SSH SIGNATURE-----', 1, true)
    or content:find('\n-----BEGIN PGP SIGNATURE-----', split + 1, true) then
    fail('release tag %s must have one OpenPGP signature', release.tag)
  end
  -- The detached signature covers the exact tag bytes, including the final newline.
  gpg({ '--import' }, keys, 'cannot import trusted release keys')
  local signature = directory .. '/signature.asc'
  vim.fn.writefile(vim.split(content:sub(split + 1), '\n', { plain = true }), signature, 'b')
  local failure = ('signature of %s is not trusted'):format(release.tag)
  local status = gpg({ '--verify', signature, '-' }, content:sub(1, split), failure)
  -- GnuPG can report a valid signature with an expired or revoked signing key.
  local good, valid = 0, 0
  for line in vim.gsplit(status, '\n', { plain = true }) do
    local code = line:match('^%[GNUPG:%] ([%u_]+)')
    if code == 'GOODSIG' then
      good = good + 1
    elseif code == 'VALIDSIG' then
      valid = valid + 1
    elseif code == 'BADSIG' or code == 'ERRSIG' or code == 'EXPSIG' or code == 'EXPKEYSIG'
      or code == 'REVKEYSIG' or code == 'KEYEXPIRED' or code == 'SIGEXPIRED'
      or code == 'KEYREVOKED' or code == 'NO_PUBKEY' then
      fail('%s', failure)
    end
  end
  if good ~= 1 or valid ~= 1 then
    fail('%s', failure)
  end
end

local function fetch(git, source, release)
  local ref = 'refs/tags/' .. release.tag
  git({ 'init', '--quiet', '--bare', '--template=', '--object-format=' .. (#release.object == 64 and 'sha256' or 'sha1') })
  git({
    'fetch', '--quiet', '--depth=1', '--no-tags', '--no-write-fetch-head', '--no-auto-maintenance',
    '--no-recurse-submodules', '--', source.location, ref .. ':' .. ref,
  }, { timeout = FETCH_TIMEOUT, failure = 'cannot fetch ' .. release.tag })
  local object = vim.trim(git({ 'rev-parse', '--verify', ref }))
  local commit = vim.trim(git({ 'rev-parse', '--verify', ref .. '^{commit}' }))
  if object ~= release.object or commit ~= release.commit then
    fail('release tag %s changed during the update; retry', release.tag)
  end
end

-- Reading blobs directly avoids checkout filters, symlinks and submodules.
local function export(git, commit, directory)
  local files = {}
  local arguments = { 'ls-tree', '-r', '-z', '--full-tree', commit, '--' }
  local listing = git(vim.list_extend(arguments, RELEASE_PATHS))
  for entry in vim.gsplit(listing, '\0', { plain = true, trimempty = true }) do
    local mode, oid, path = entry:match('^(%d+) %l+ (%x+)\t(.*)$')
    if mode ~= '100644' and mode ~= '100755' then
      fail('release contains a link or submodule: %s', printable(path or entry))
    end
    for _, part in ipairs(vim.split(path, '/', { plain = true })) do
      if part == '' or part == '.' or part == '..' or part:find('%c') then
        fail('release contains an unsafe path: %s', printable(path))
      end
    end
    table.insert(files, { path = path, oid = oid })
  end

  local oids = vim.tbl_map(function(file)
    return file.oid .. '\n'
  end, files)
  local data = git({ 'cat-file', '--batch' }, { stdin = table.concat(oids) })
  local offset = 1
  for _, file in ipairs(files) do
    local _, last, oid, size = data:find('^(%x+) blob (%d+)\n', offset)
    if oid ~= file.oid then
      fail('cannot read release file: %s', printable(file.path))
    end
    offset = last + tonumber(size) + 2
    local target = directory .. '/' .. file.path
    vim.fn.mkdir(vim.fs.dirname(target), 'p')
    local fd = assert(uv.fs_open(target, 'wx', 420))
    local contents = data:sub(last + 1, offset - 2)
    local written, err = uv.fs_write(fd, contents)
    uv.fs_close(fd)
    if written ~= #contents then
      fail('cannot write release file: %s', err or 'short write')
    end
  end
end

-- Command ---------------------------------------------------------------------

-- Neovim cannot handle Ctrl-C while io.read() blocks. A shell child shares
-- standard input and ends on Ctrl-C, which then counts as no answer.
local function confirm()
  io.stdout:write('\nUpdate? [y/N] ')
  io.stdout:flush()
  local reader = assert(io.popen([[IFS= read -r answer && printf '%s\n' "$answer"]]))
  local answer = reader:read('*l')
  reader:close()
  if not answer then
    say('')
    fail('no answer received; nothing was changed')
  end
  answer = vim.trim(answer):lower()
  return answer == 'y' or answer == 'yes'
end

local MESSAGES = {
  ['no-releases'] = 'No matching release was found; tomori.vim %s is installed.',
  current = 'tomori.vim %s is up to date.',
  ahead = 'tomori.vim %s is newer than release %s.',
  available = 'tomori.vim %s can be updated to %s.',
  updated = 'Updated tomori.vim %s to %s. Restart running editors to use it.',
}

local function report(options, result)
  if options.json then
    say('%s', vim.json.encode(result))
  else
    say(MESSAGES[result.status], result.current, result.candidate)
    if result.channel and result.status ~= 'updated' then
      say('  Channel:  %s', channel_label(result.channel, result.stage))
    end
  end
end

local function print_candidate(result, source, signers)
  say('  Version:  %s', result.candidate)
  say('  Commit:   %s', result.commit)
  say('  Source:   %s', printable(result.source))
  if source.remote then
    say('  Trust:    OpenPGP signature, checked after download against %s', printable(signers))
  else
    say('  Trust:    local repository chosen with --source; signatures are not checked')
  end
end

local function update(ctx, options, source, directory)
  local git, gpg = open_tools(directory, source)
  local signers = ctx.config .. '/release-keys.asc'
  local result = {
    status = 'no-releases',
    current = ctx.current,
    source = source.location,
    channel = options.channel,
    stage = options.stage,
  }
  local release = find_candidate(ctx.semver, git, source, options)
  if release then
    local order = ctx.semver.compare(release.version, ctx.current)
    result.status = order > 0 and 'available' or order < 0 and 'ahead' or 'current'
    result.candidate, result.commit, result.tag = release.version, release.commit, release.tag
  end
  if options.version and result.status == 'ahead' and not options.check then
    fail('%s is older than %s; use "tomorivictl rollback" to go back', release.version, ctx.current)
  end
  if options.check or result.status ~= 'available' then
    report(options, result)
    if not options.json and result.status == 'available' then
      print_candidate(result, source, signers)
    end
    return
  end

  local keys = source.remote and require_signers(signers)
  if not options.json then
    report(options, result)
    print_candidate(result, source, signers)
  end
  if not options.yes and not confirm() then
    say('Cancelled; nothing was changed.')
    return
  end

  fetch(git, source, release)
  if source.remote then
    verify_tag(git, gpg, release, keys, directory)
  end
  local tree = directory .. '/tree'
  export(git, release.commit, tree)
  ctx.apply(tree, release.version, release.commit)
  result.status = 'updated'
  report(options, result)
end

local M = {
  resolve_channel = resolve_channel,
  parse_channel = parse_channel,
  channel_text = channel_text,
  channel_label = channel_label,
}

-- An earlier manager calls this if an update stops before replacing it.
function M.channel_name(name)
  return (resolve_channel(name))
end

-- ctx: current (version), semver (module), config (absolute settings directory),
-- saved_channel() returning a channel and its stage, and apply(directory,
-- version, commit). Failures are { message, status } tables.
function M.run(ctx, args)
  local options = parse_options(ctx.semver, args)
  if not options.version and not options.channel then
    local channel, stage = resolve_channel(ctx.saved_channel())
    if options.stage and channel ~= 'preview' then
      usage_fail('--stage needs --channel preview; the saved channel is %s', channel)
    end
    options.channel = channel
    options.stage = options.stage and options.stage:lower() or stage
  end
  local source = resolve_source(options.source)
  local directory = vim.fn.tempname()
  assert(uv.fs_mkdir(directory, 448))
  local ok, err = xpcall(update, function(err)
    return type(err) == 'table' and err or { message = debug.traceback(err) }
  end, ctx, options, source, directory)
  -- A cleanup failure must not hide the outcome. The directory is inside
  -- Neovim's private temporary directory, which is also removed on exit.
  pcall(vim.fs.rm, directory, { recursive = true, force = true })
  if not ok then
    error(err, 0)
  end
end

return M
