-- Reads the capabilities chosen at install time. The installer writes
-- profile.json beside this file; a plain checkout has none and offers everything.
local M = {}

local LANGUAGES = { 'python', 'c', 'cpp', 'swift', 'rust', 'go', 'typescript' }
local MAX_BYTES = 16 * 1024
local FEATURES = { agent = 'The choco-pi agent', completion = 'AI completion' }

local cached

local function default_path()
  local source = debug.getinfo(1, 'S').source:sub(2)
  source = vim.uv.fs_realpath(source) or source
  return vim.fs.joinpath(vim.fs.dirname(source), 'profile.json')
end

local function read(path)
  -- Only a missing file means a checkout. Other failures must not enable features.
  local _, stat_error, code = vim.uv.fs_lstat(path)
  if code == 'ENOENT' then
    return nil
  end
  if stat_error then
    return nil, stat_error
  end
  local file, message = io.open(path, 'r')
  if not file then
    return nil, message
  end
  local content = file:read(MAX_BYTES + 1)
  file:close()
  if not content then
    return nil, 'the file is empty or unreadable'
  end
  if #content > MAX_BYTES then
    return nil, 'the file is too large'
  end
  return content
end

local function parse(content)
  local decoded, data = pcall(vim.json.decode, content)
  if not decoded or type(data) ~= 'table' then
    return nil, 'the file is not a JSON object'
  end
  if type(data.profile) ~= 'string' or data.profile == '' then
    return nil, 'profile must be a name'
  end
  if type(data.agent) ~= 'boolean' or type(data.completion) ~= 'boolean' then
    return nil, 'agent and completion must be true or false'
  end
  -- An empty Lua list may be encoded as {}, so any empty table means no languages.
  if type(data.languages) ~= 'table' or (next(data.languages) ~= nil and not vim.islist(data.languages)) then
    return nil, 'languages must be a list'
  end
  local languages = {}
  for _, language in ipairs(data.languages) do
    if not vim.list_contains(LANGUAGES, language) then
      return nil, 'unknown language ' .. vim.fn.strtrans(tostring(language))
    end
    if not vim.list_contains(languages, language) then
      languages[#languages + 1] = language
    end
  end
  return {
    profile = vim.fn.strtrans(data.profile),
    languages = languages,
    agent = data.agent,
    completion = data.completion,
  }
end

---Load a profile without caching it. An invalid file disables every optional capability.
---@param path? string
---@return { profile: string, languages: string[], agent: boolean, completion: boolean, problem: string? }
function M.load(path)
  local content, problem = read(path or default_path())
  if not content and not problem then
    return { profile = 'agentic', languages = vim.deepcopy(LANGUAGES), agent = true, completion = true }
  end
  local result
  if content then
    result, problem = parse(content)
  end
  return result or { profile = 'invalid', languages = {}, agent = false, completion = false, problem = problem }
end

---Return a copy of the active profile, which is read once per session.
function M.get()
  cached = cached or M.load()
  return vim.deepcopy(cached)
end

---@param language string
function M.has_language(language)
  return vim.list_contains(M.get().languages, language)
end

---Explain why a capability is missing and how to add it.
---@param subject string
function M.explain(subject)
  local profile = M.get()
  if profile.problem then
    return ('%s is disabled because profile.json is invalid. Reinstall tomori.vim to repair it.'):format(subject)
  end
  return ('%s is not included in the installed "%s" profile. Run install.sh again to add it.'):format(
    subject,
    profile.profile
  )
end

---Return an explanation when a feature is disabled, or nil when it is available.
---@param feature 'agent'|'completion'
---@return string?
function M.unavailable(feature)
  if M.get()[feature] then
    return nil
  end
  return M.explain(FEATURES[feature])
end

return M
