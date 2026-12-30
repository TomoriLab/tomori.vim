-- Without ripgrep the picker walks directories itself. A chain of single-child
-- directories empties its queue at every level.
vim.env.PATH = '/nonexistent'
assert(vim.fn.executable('rg') == 0, 'ripgrep is still reachable')

local root = vim.fs.joinpath(vim.fs.dirname(vim.api.nvim_buf_get_name(0)), 'nested')
local source = require('tomori.navigation.source').start(root, function() end)
assert(vim.wait(5000, function() return source.done end, 20), 'the directory walk did not finish')
assert(not source.error, source.error)
assert(vim.tbl_contains(source.items, 'one/two/three/deep file.txt'), vim.inspect(source.items))
