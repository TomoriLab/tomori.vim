local before = vim.api.nvim_buf_get_lines(0, 0, -1, true)
assert(vim.bo.filetype == 'python', vim.bo.filetype)

vim.env.TOMORI_TEST_RUFF_FAIL = '1'
pcall(vim.cmd, 'TomoriFormat')
assert(vim.deep_equal(before, vim.api.nvim_buf_get_lines(0, 0, -1, true)),
  'a failed Ruff run changed the buffer')

vim.env.TOMORI_TEST_RUFF_FAIL = nil
vim.cmd('TomoriFormat')
local expected = vim.list_extend({ '# formatted' }, before)
assert(vim.deep_equal(expected, vim.api.nvim_buf_get_lines(0, 0, -1, true)),
  'Ruff output was not applied')
