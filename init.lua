-- Resolve symlinks first so an installed "current" link pins one real release.
local source = debug.getinfo(1, 'S').source:sub(2)
local root = vim.fs.dirname(assert(vim.uv.fs_realpath(source), 'tomori.vim: cannot resolve init.lua'))

vim.g.tomori_loaded = nil
if vim.fn.has('nvim-0.12') == 0 then
  error('tomori.vim requires Neovim 0.12 or newer', 0)
end
-- An Intel build of Neovim reports x86_64 on every Mac, also under Rosetta.
local system = vim.uv.os_uname()
if system.sysname == 'Darwin' and system.machine ~= 'arm64' then
  error('tomori.vim on macOS requires an Apple silicon Mac and an arm64 build of Neovim; Intel and Rosetta are not supported', 0)
end

-- Commas separate runtimepath entries and must be escaped inside a path.
vim.o.runtimepath = vim.fn.escape(root, '\\,') .. ',' .. vim.o.runtimepath
vim.loader.enable()

require('tomori').setup()
