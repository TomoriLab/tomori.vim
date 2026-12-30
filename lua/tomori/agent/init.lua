local M = {}

function M.setup()
  -- The panel module and the agent process load only on explicit request.
  vim.api.nvim_create_user_command('TomoriAgent', function()
    require('tomori.agent.panel').toggle()
  end, { desc = 'Toggle the choco-pi terminal for this project' })
  vim.keymap.set('n', '<leader>aa', '<Cmd>TomoriAgent<CR>', { desc = 'Toggle choco-pi' })
end

return M
