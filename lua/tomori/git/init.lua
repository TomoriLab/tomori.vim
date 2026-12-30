-- Source Control. Nothing here runs Git until the view is opened.
local M = {}

function M.open()
  require('tomori.git.view').open()
end

function M.setup()
  vim.api.nvim_create_user_command('TomoriGit', function()
    require('tomori.ui.chrome').run(M.open)
  end, { desc = 'Open Source Control' })
  vim.keymap.set('n', '<leader>gs', '<Cmd>TomoriGit<CR>', { desc = 'Open Source Control' })
end

return M
