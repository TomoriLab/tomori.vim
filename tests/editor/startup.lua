assert(vim.v.errmsg == '', 'startup error: ' .. vim.v.errmsg)
assert(vim.g.tomori_loaded == 1, 'tomori.vim did not finish loading')
assert(vim.g.native_sentinel == nil, 'the native Neovim configuration was loaded')
assert(vim.fs.basename(vim.fn.stdpath('config')) == 'tomori-vim', vim.fn.stdpath('config'))
assert(vim.g.tomori_test_marker == (vim.env.TOMORI_TEST_MARKER ~= '' and vim.env.TOMORI_TEST_MARKER or nil),
  'unexpected release: ' .. tostring(vim.g.tomori_test_marker))

for _, command in ipairs({ 'Settings', 'TomoriFiles', 'TomoriAgent', 'TomoriFormat' }) do
  assert(vim.fn.exists(':' .. command) == 2, 'missing command :' .. command)
end
for _, lhs in ipairs({ '<C-p>', '<leader><space>', '<leader>,', '<leader>aa', '<leader>cf' }) do
  assert(vim.fn.maparg(lhs, 'n') ~= '', 'missing mapping ' .. lhs)
end

local name = vim.api.nvim_buf_get_name(0)
assert(vim.fs.basename(name) == 'two words.py', 'file argument was not opened: ' .. name)
