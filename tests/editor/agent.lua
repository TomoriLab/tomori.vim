local function calls()
  local log = vim.env.TOMORI_TEST_LOG
  return vim.fn.filereadable(log) == 1 and vim.fn.readfile(log) or {}
end

assert(#calls() == 0, 'an external tool ran during startup: ' .. vim.inspect(calls()))
vim.cmd('TomoriAgent')
assert(vim.wait(5000, function() return #calls() > 0 end, 20), 'choco-pi was not started')
assert(#calls() == 1 and vim.startswith(calls()[1], 'choco-pi'), vim.inspect(calls()))

local terminals = vim.tbl_filter(function(buffer)
  return vim.bo[buffer].buftype == 'terminal'
end, vim.api.nvim_list_bufs())
assert(#terminals == 1, 'expected one agent terminal, found ' .. #terminals)
