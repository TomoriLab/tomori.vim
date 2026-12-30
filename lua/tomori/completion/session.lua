-- Consent for one project, provider and model. It lives in memory only, so every
-- editor session starts with completion off.
local M = {}

M.PROVIDERS = { 'openai', 'anthropic' }
M.MODES = { 'off', 'manual', 'auto' }

---@class tomori.completion.Consent
---@field auth? 'choco-pi'|'keyring' Omitted for legacy keyring choices.
---@field provider string
---@field model string
---@field mode 'off'|'manual'|'auto'

---@type table<string, tomori.completion.Consent>
local consents = {}

---Return the project of a buffer, or nil and a reason.
---@param buf integer
---@return string? root
---@return string? reason
function M.root(buf)
  local root = require('tomori.core.project').root(buf)
  -- Consent for these directories would cover unrelated projects and private files.
  if root == '/' or root == vim.uv.fs_realpath(vim.uv.os_homedir() or '/') then
    return nil, 'the home and root directories are too broad for AI completion; open a project directory'
  end
  return root
end

---@param root string?
---@return tomori.completion.Consent?
function M.get(root)
  return root and consents[root]
end

function M.any_enabled()
  for _, consent in pairs(consents) do
    if consent.mode ~= 'off' then
      return true
    end
  end
  return false
end

---Replace the consent of a project. Every call stores a new table, so a pending
---request can detect a change by comparing identities.
---@param root string
---@param choice tomori.completion.Consent
---@return boolean? ok
---@return string? reason
function M.set(root, choice)
  if not vim.list_contains(M.MODES, choice.mode) then
    return nil, 'choose off, manual or auto'
  end
  local provider, model = choice.provider, choice.model
  if choice.auth == 'choco-pi' then
    -- Turning suggestions off must work even when there is no account catalog.
    if choice.mode == 'off' then
      provider, model = provider or '', model or ''
    end
    if not M.valid_provider(provider) and not (choice.mode == 'off' and provider == '') then
      return nil, 'choose a choco-pi provider first'
    end
  elseif choice.auth ~= nil and choice.auth ~= 'keyring' then
    return nil, 'choose choco-pi or the keyring'
  elseif not vim.list_contains(M.PROVIDERS, provider) then
    return nil, 'choose openai or anthropic'
  end
  if choice.mode ~= 'off' and model == '' then
    return nil, 'enter a model ID first'
  end
  if model ~= '' and not M.valid_model(model) then
    return nil, 'the model ID contains unsupported characters'
  end
  consents[root] = { auth = choice.auth, provider = provider, model = model, mode = choice.mode }
  return true
end

function M.valid_provider(provider)
  return type(provider) == 'string' and #provider <= 96 and provider:match('^%w[%w_.-]*$') ~= nil
end

function M.valid_model(model)
  return type(model) == 'string' and #model <= 200 and model:match('^%w[%w._:/+-]*$') ~= nil
end

return M
