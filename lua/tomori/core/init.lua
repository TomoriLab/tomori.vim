local M = {}

function M.setup()
  vim.g.mapleader = ' '
  vim.keymap.set({ 'n', 'x' }, '<Space>', '<Nop>')

  -- Options exposed in :Settings are owned by tomori.settings, not set here.
  local options = {
    mouse = 'a',
    expandtab = true,
    shiftwidth = 0,
    softtabstop = -1,
    ignorecase = true,
    smartcase = true,
    splitright = true,
    splitbelow = true,
    scrolloff = 4,
    signcolumn = 'yes',
    updatetime = 300,
    pumheight = 12,
    completeopt = 'menuone,noselect,popup',
  }
  for name, value in pairs(options) do
    vim.o[name] = value
  end
end

return M
