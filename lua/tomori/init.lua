local M = {}

-- Optional capabilities keep their commands, so a missing one explains itself.
local OPTIONAL = {
  { feature = 'agent', commands = { 'TomoriAgent' }, lhs = '<leader>aa' },
  { feature = 'completion', commands = { 'TomoriCompletion', 'TomoriSuggest' }, lhs = '<leader>ai' },
}

local function setup_disabled(optional, message)
  for _, name in ipairs(optional.commands) do
    vim.api.nvim_create_user_command(name, function()
      require('tomori.core.window').warn(message)
    end, { nargs = '*', bang = true, range = true, desc = 'Not included in the installed profile', force = true })
  end
  vim.keymap.set('n', optional.lhs, ('<Cmd>%s<CR>'):format(optional.commands[1]), {
    desc = 'Not included in the installed profile',
  })
end

function M.setup()
  vim.g.tomori_loaded = nil

  -- Mappings capture the leader when defined, so core must run first.
  require('tomori.core').setup()
  require('tomori.ui').setup()
  require('tomori.navigation').setup()

  -- User preferences override the defaults applied above.
  require('tomori.settings').setup()
  require('tomori.languages').setup()
  require('tomori.input').setup()

  require('tomori.explorer').setup()
  require('tomori.packages').setup()
  require('tomori.security').setup()
  require('tomori.release').setup()

  local profile = require('tomori.profile')
  for _, optional in ipairs(OPTIONAL) do
    local message = profile.unavailable(optional.feature)
    if message then
      setup_disabled(optional, message)
    else
      require('tomori.' .. optional.feature).setup()
    end
  end

  local problem = profile.get().problem
  if problem then
    vim.schedule(function()
      require('tomori.core.window').warn(
        ('profile.json is invalid (%s). Languages, the agent and AI completion are disabled.'):format(problem)
      )
    end)
  end

  vim.g.tomori_loaded = 1
end

return M
