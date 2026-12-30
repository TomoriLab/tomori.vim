-- Selects the text a request may contain and refuses files that look sensitive.
local M = {}

M.PREFIX_BYTES = 6000
M.SUFFIX_BYTES = 2000
local MAX_LINES = 200
local MAX_LINE_BYTES = 2000
local MAX_FILE_BYTES = 512 * 1024
local MAX_RESULT_BYTES = 4000
local MAX_RESULT_LINES = 40

local private_directories = {
  '.ssh', '.gnupg', '.aws', '.azure', '.kube', '.docker', '.password-store', '.git', '.hg', 'gcloud', 'keyrings',
}
local private_names = {
  '^%.env', '%.env$', '^%.?netrc$', '^_netrc$', '^%.npmrc$', '^%.yarnrc', '^%.pypirc$', '^pip%.conf$',
  '^%.git%-credentials$', '^%.htpasswd$', '^%.pgpass$', '^%.my%.cnf$', '^%.?vault', '^auth%.json$',
  '^id_%w+', '_history$', '^kubeconfig', '%.tfvars', '%.tfstate', '^shadow$',
}
local private_extensions = {
  'pem', 'key', 'p8', 'p12', 'pfx', 'jks', 'keystore', 'kdb', 'kdbx', 'gpg', 'pgp', 'asc', 'age', 'ppk', 'ovpn',
}
local data_extensions = {
  '', 'json', 'jsonc', 'yaml', 'yml', 'toml', 'ini', 'conf', 'cfg', 'config', 'txt', 'properties', 'xml', 'csv', 'md',
}
local private_words = { 'secret', 'credential', 'passwd', 'password', 'token', 'apikey', 'api_key', 'api-key' }

-- A plain search for the first item is much faster on large files than the pattern.
local token_patterns = {
  { 'PRIVATE KEY', '%-%-%-%-%-BEGIN [%u%d ]*PRIVATE KEY' },
  { 'AGE-SECRET-KEY-', 'AGE%-SECRET%-KEY%-' },
  { 'sk-', '%f[%w]sk%-' .. ('[%w_-]'):rep(16) },
  { 'k_live_', '%f[%w][sr]k_live_%w' },
  { 'github_pat_', '%f[%w]github_pat_%w' },
  { 'glpat-', '%f[%w]glpat%-[%w_-]' },
  { 'xox', '%f[%w]xox[abeprs]%-%w' },
  { 'AKIA', '%f[%w]AKIA' .. ('[%u%d]'):rep(16) },
  { 'ASIA', '%f[%w]ASIA' .. ('[%u%d]'):rep(16) },
  { 'AIza', '%f[%w]AIza' .. ('[%w_-]'):rep(30) },
  { 'hf_', '%f[%w]hf_' .. ('%w'):rep(20) },
  { 'npm_', '%f[%w]npm_' .. ('%w'):rep(20) },
  { 'pypi-', '%f[%w]pypi%-' .. ('[%w_-]'):rep(20) },
  { 'eyJ', '%f[%w]eyJ[%w_-]+%.eyJ[%w_-]+%.' },
}
for kind in ('pousr'):gmatch('.') do
  local prefix = 'gh' .. kind .. '_'
  table.insert(token_patterns, { prefix, '%f[%w]' .. prefix .. ('%w'):rep(20) })
end

local secret_names = [[(password|passwd|passphrase|pwd|secret|token|credential|]]
  .. [[(api|access|private|secret|signing|encryption)[_-]?(access[_-]?)?key)s?]]
-- A literal assigned to a secret name, with an optional type annotation.
local quoted_secret = vim.regex([[\v\c]] .. secret_names
  .. [=[["'`\]]*\_s*(:\s*[A-Za-z_][A-Za-z0-9_.| ]{0,40})?(:\=|\=\>|[:=])\_s*[bfru]{0,2}["'`][^"'`]{6,}]=])
local unquoted_secret = vim.regex([[\v\c]] .. secret_names
  .. [=[\s*[:=]\s*[^[:space:]"'`$<{(&*!|>][^[:space:]]{5,}]=])
local header_secret = vim.regex([=[\v\c<(bearer|basic)\s+[A-Za-z0-9+/_.=-]{16,}]=])
local url_secret = vim.regex([=[\v://[^/[:space:]:@"']*:[^/[:space:]@"'{$<]+\@]=])

-- Bare words are values in these languages and expressions elsewhere.
local unquoted_filetypes = {
  yaml = true, dosini = true, conf = true, cfg = true, jproperties = true, dockerfile = true,
  sh = true, bash = true, zsh = true, fish = true, text = true, config = true, [''] = true,
}

-- Lead bytes with the continuation bytes they allow. Overlong forms, surrogates
-- and values above U+10FFFF are left out.
local utf8_sequences = {
  '[\194-\223][\128-\191]',
  '\224[\160-\191][\128-\191]',
  '[\225-\236\238\239][\128-\191][\128-\191]',
  '\237[\128-\159][\128-\191]',
  '\240[\144-\191][\128-\191][\128-\191]',
  '[\241-\243][\128-\191][\128-\191][\128-\191]',
  '\244[\128-\143][\128-\191][\128-\191]',
}

---Report whether text is valid UTF-8.
---@param text string
function M.is_utf8(text)
  -- Each valid sequence becomes a space, so its neighbors cannot join into a new one.
  for _, sequence in ipairs(utf8_sequences) do
    text = text:gsub(sequence, ' ')
  end
  return not text:find('[\128-\255]')
end

local function contains_token(text)
  for _, token in ipairs(token_patterns) do
    if text:find(token[1], 1, true) and text:find(token[2]) then
      return true
    end
  end
  return false
end

---Report whether text contains something that looks like a credential.
---@param text string
---@param filetype string
function M.has_secret(text, filetype)
  return contains_token(text)
    or quoted_secret:match_str(text) ~= nil
    or header_secret:match_str(text) ~= nil
    or url_secret:match_str(text) ~= nil
    or (unquoted_filetypes[filetype] ~= nil and unquoted_secret:match_str(text) ~= nil)
end

local function has_word(text)
  for _, word in ipairs(private_words) do
    if text:find(word, 1, true) then
      return true
    end
  end
  return false
end

---Report whether a path usually holds credentials.
---@param path string
---@param root string
function M.is_private_path(path, root)
  local name = vim.fs.basename(path):lower()
  for part in vim.fs.dirname(path):lower():gmatch('[^/]+') do
    if vim.list_contains(private_directories, part) then
      return true
    end
  end
  for _, pattern in ipairs(private_names) do
    if name:find(pattern) then
      return true
    end
  end
  local extension = name:match('^.+%.([^.]+)$') or ''
  if vim.list_contains(private_extensions, extension) then
    return true
  end
  -- Source files that merely handle credentials stay usable; data files do not.
  local relative = (vim.fs.relpath(root, path) or path):lower()
  return vim.list_contains(data_extensions, extension) and has_word(relative)
end

-- Symbolic links are resolved so that a link cannot disguise a private file.
local function resolve(name)
  local real = vim.uv.fs_realpath(name)
  if real then
    local stat = vim.uv.fs_stat(real)
    return stat and stat.type == 'file' and real or nil
  end
  if vim.uv.fs_lstat(name) then
    return nil
  end
  local directory = vim.uv.fs_realpath(vim.fs.dirname(name))
  return directory and vim.fs.joinpath(directory, vim.fs.basename(name))
end

local function check_file(buf, root)
  local name = vim.api.nvim_buf_get_name(buf)
  local options = vim.bo[buf]
  if options.buftype ~= '' or name == '' or name:match('^%a[%w+.-]*://') then
    return 'AI completion works only in named project files'
  end
  if not options.modifiable or options.readonly or options.binary then
    return 'this buffer is read-only or binary'
  end
  local real = resolve(name)
  if not real or not vim.fs.relpath(root, real) then
    return 'this file is outside the project'
  end
  if M.is_private_path(name, root) or M.is_private_path(real, root) then
    return 'this file may hold credentials, so it is never sent'
  end
end

-- Whole lines are taken because a cut could hide the recognizable part of a secret.
local function take(lines, first, last, step, budget)
  local taken = {}
  for index = first, last, step do
    local line = lines[index]
    budget = budget - #line - 1
    if #line > MAX_LINE_BYTES or budget < 0 or #taken >= MAX_LINES then
      break
    end
    table.insert(taken, step > 0 and #taken + 1 or 1, line)
  end
  return taken
end

---Collect bounded text around a cursor, or nil and a reason.
---@param buf integer
---@param root string
---@param row integer one-based
---@param col integer zero-based byte offset
---@return { prefix: string, suffix: string, filetype: string }? context
---@return string? reason
function M.collect(buf, root, row, col)
  local problem = check_file(buf, root)
  if problem then
    return nil, problem
  end
  local count = vim.api.nvim_buf_line_count(buf)
  if vim.api.nvim_buf_get_offset(buf, count) > MAX_FILE_BYTES then
    return nil, 'this file is too large for AI completion'
  end
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local current = lines[row]
  if #current > MAX_LINE_BYTES then
    return nil, 'this line is too long for AI completion'
  end

  local before = take(lines, row - 1, 1, -1, M.PREFIX_BYTES - col)
  local after = take(lines, row + 1, count, 1, M.SUFFIX_BYTES - (#current - col))
  local filetype = vim.bo[buf].filetype
  local window = vim.list_extend(vim.list_extend(vim.list_slice(before), { current }), after)
  local text = table.concat(window, '\n')
  -- Known token formats are searched in the whole file, because a key block may
  -- start outside the selected lines.
  if contains_token(table.concat(lines, '\n')) or M.has_secret(text, filetype) then
    return nil, 'this file appears to contain a secret, so it is not sent'
  end
  if text:find('%z') or not M.is_utf8(text) then
    return nil, 'this text is not valid UTF-8'
  end

  before[#before + 1] = current:sub(1, col)
  table.insert(after, 1, current:sub(col + 1))
  return {
    prefix = table.concat(before, '\n'),
    suffix = table.concat(after, '\n'),
    filetype = filetype:match('^[%w._-]+$') and #filetype <= 64 and filetype or '',
  }
end

---Turn an untrusted response into insertable text, or nil when nothing usable remains.
---@param text any
---@param tail string text between the cursor and the end of its line
---@return string?
function M.clean(text, tail)
  if type(text) ~= 'string' or #text > MAX_RESULT_BYTES then
    return nil
  end
  text = text:gsub('\r\n', '\n')
  if text == '' or not M.is_utf8(text) then
    return nil
  end
  -- Control and bidirectional characters can make the preview differ from the result.
  if
    text:find('[%z\1-\8\11-\31\127]')
    or text:find('\194[\128-\159]')
    or text:find('\226\128[\139-\143\168-\174]')
    or text:find('\226\129[\160-\175]')
    or text:find('\239\187\191')
  then
    return nil
  end
  local trimmed, rest = text:gsub('%s+$', ''), vim.trim(tail)
  if rest == '' then
    text = trimmed
  elseif vim.endswith(trimmed, rest) then
    -- Models often repeat the closing text that already follows the cursor.
    text = trimmed:sub(1, -#rest - 1)
  else
    -- A final space separates the suggestion from the text after the cursor.
    text = text:gsub('\n%s*$', '')
  end
  if vim.trim(text) == '' or select(2, text:gsub('\n', '')) >= MAX_RESULT_LINES then
    return nil
  end
  return text
end

return M
