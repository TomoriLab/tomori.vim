-- Public entry point for API keys. Keys live in the Linux Secret Service or the
-- macOS Keychain, and Neovim only handles their state and a command that refers
-- to them.
local M = {}

M.providers = {
  { id = 'openai', name = 'OpenAI' },
  { id = 'anthropic', name = 'Anthropic' },
}

local REASONS = {
  stored = 'the %s API key is stored in the system keyring',
  missing = 'no %s API key is stored; add one with :TomoriSecrets',
  locked = 'the keyring holding the %s API key is locked; unlock it with :TomoriSecrets',
  duplicate = 'several %s API keys are stored; delete them with :TomoriSecrets and add one again',
  stopped = 'the system keyring is not running, so the %s API key cannot be read; see :TomoriSecrets',
  unavailable = 'the system keyring did not answer about the %s API key',
}

local function find(provider)
  for _, item in ipairs(M.providers) do
    if item.id == provider then
      return item
    end
  end
end

local function unsupported()
  return 'only OpenAI and Anthropic API keys are supported'
end

---Report whether a key can be read now, without prompting, unlocking, or reading it.
---The callback runs once, later, with ok, a readable reason, and the state word.
function M.check(provider, callback)
  local item = find(provider)
  if not item then
    vim.schedule(function()
      callback(false, unsupported(), 'unavailable')
    end)
    return
  end
  local keyring = require('tomori.security.keyring')
  local _, problem = keyring.available()
  keyring.run('status', item.id, function(_, state)
    callback(state == 'stored', problem or REASONS[state]:format(item.name), state)
  end)
end

---Return a credential table that refers to the key, or nil plus a message.
---The referenced command fails instead of prompting when the key is not readable.
function M.auth(provider)
  local item = find(provider)
  if not item then
    return nil, unsupported()
  end
  local command, message = require('tomori.security.keyring').lookup_command(item.id)
  if not command then
    return nil, message
  end
  return { [item.id] = { type = 'api_key', key = '!' .. command } }
end

---Tell other features to drop anything derived from a previous key.
function M.changed(provider, action)
  vim.api.nvim_exec_autocmds('User', {
    pattern = 'TomoriSecretsChanged',
    modeline = false,
    data = { provider = provider, action = action },
  })
end

function M.open()
  require('tomori.security.ui').open()
end

function M.setup()
  vim.api.nvim_create_user_command('TomoriSecrets', M.open, { desc = 'Manage API keys', force = true })
  vim.keymap.set('n', '<leader>us', M.open, { desc = 'Manage API keys' })
end

return M
