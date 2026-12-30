local M = {}

function M.setup()
  -- The sidebar modules load and read the project only on explicit request.
  vim.api.nvim_create_user_command('TomoriExplorer', function()
    require('tomori.explorer.view').toggle()
  end, { desc = 'Toggle the project file explorer' })
  vim.keymap.set('n', '<leader>e', '<Cmd>TomoriExplorer<CR>', { desc = 'Toggle file explorer' })
end

return M
