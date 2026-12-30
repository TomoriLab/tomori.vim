local M = {}

function M.setup()
  vim.o.showmode = false
  vim.o.laststatus = 3
  vim.o.showtabline = 2
  vim.opt.fillchars:append({ eob = ' ' })
  vim.o.statusline = "%!v:lua.require'tomori.ui.statusline'.render()"
  vim.o.tabline = "%!v:lua.require'tomori.ui.tabline'.render()"

  local theme = require('tomori.ui.theme')
  local chrome = require('tomori.ui.chrome')
  -- A repeated setup must not replace a colorscheme that the user selected.
  if vim.g.colors_name then
    theme.apply_interface()
  else
    theme.apply()
  end
  chrome.apply()

  local group = vim.api.nvim_create_augroup('tomori.ui', { clear = true })
  -- Another colorscheme clears the custom groups used by the interface.
  vim.api.nvim_create_autocmd('ColorScheme', {
    group = group,
    callback = function()
      theme.apply_interface()
      chrome.apply()
    end,
  })
  chrome.setup(group)
  require('tomori.git').setup()
end

return M
