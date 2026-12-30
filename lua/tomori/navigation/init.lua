local M = {}

function M.setup()
  local function files()
    require('tomori.navigation.picker').open(require('tomori.core.project').root())
  end
  vim.api.nvim_create_user_command('TomoriFiles', files, { desc = 'Quick open a project file' })
  for _, lhs in ipairs({ '<C-p>', '<leader><space>' }) do
    vim.keymap.set('n', lhs, '<Cmd>TomoriFiles<CR>', { desc = 'Quick open' })
  end
end

return M
