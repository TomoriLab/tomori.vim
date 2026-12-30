-- Third-party plugins on top of the built-in vim.pack. Startup only extends the
-- runtime path: vim.pack installs missing plugins on its first call, so it is
-- never called before the user confirms an operation.
local M = {}

function M.open()
  require('tomori.packages.ui').open()
end

function M.setup()
  vim.api.nvim_create_user_command('TomoriPlugins', M.open, { desc = 'Manage plugins' })
  vim.keymap.set('n', '<leader>up', '<Cmd>TomoriPlugins<CR>', { desc = 'Manage plugins' })

  -- --noplugin remains a way to start without any third-party code.
  if vim.o.loadplugins then
    local problems = require('tomori.packages.state').load_enabled()
    if #problems > 0 then
      vim.schedule(function()
        require('tomori.core.window').warn(table.concat(problems, '\n'))
      end)
    end
  end
end

return M
