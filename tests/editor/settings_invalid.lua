-- The caller compares the file bytes after this editor exits.
assert(vim.g.tomori_loaded == 1, 'invalid settings stopped startup')
local values = require('tomori.settings').get()
assert(values.number == true, 'defaults were not used')
assert(values.lsp == false and values.formatOnSave == false,
  'invalid settings enabled a feature: ' .. vim.inspect(values))

vim.cmd('Settings')
local window = vim.api.nvim_get_current_win()
vim.api.nvim_feedkeys(vim.keycode('<Space>s'), 'mx', false)
assert(vim.api.nvim_get_current_win() == window, 'a refused save closed the settings window')
