local M = {}

-- Everything else loads on first use, so startup never touches credentials or processes.
local function controls(command)
  if command.args == '' then
    require('tomori.completion.ui').open()
    return
  end
  local window = require('tomori.core.window')
  if command.args ~= 'off' then
    window.warn('use :TomoriCompletion or :TomoriCompletion off')
    return
  end
  local session = require('tomori.completion.session')
  local root = session.root(vim.api.nvim_get_current_buf())
  local consent = session.get(root)
  if consent then
    require('tomori.completion.controller').configure(
      root,
      { auth = consent.auth, provider = consent.provider, model = consent.model, mode = 'off' }
    )
  end
end

function M.setup()
  vim.g.tomori_ai_status = 'AI off'
  vim.api.nvim_create_user_command('TomoriCompletion', controls, {
    nargs = '?',
    complete = function()
      return { 'off' }
    end,
    desc = 'Control AI completion for this project',
  })
  vim.api.nvim_create_user_command('TomoriSuggest', function()
    require('tomori.completion.controller').trigger()
  end, { desc = 'Request an AI suggestion or accept the visible one' })
  vim.keymap.set('n', '<leader>ai', '<Cmd>TomoriCompletion<CR>', { desc = 'AI completion controls' })
  -- Some terminals do not send Alt, so a Ctrl sequence does the same.
  for _, lhs in ipairs({ '<M-CR>', '<C-g><CR>' }) do
    vim.keymap.set('i', lhs, '<Cmd>TomoriSuggest<CR>', { desc = 'Request or accept an AI suggestion' })
  end
end

return M
