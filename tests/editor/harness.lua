-- Runs one test file inside the launched editor and turns its result into an
-- exit code. Work starts after VimEnter so that tests see a finished startup.
local function run()
  local ok, message = xpcall(dofile, debug.traceback, vim.env.TOMORI_TEST_FILE)
  if not ok then
    io.stderr:write(message .. '\n')
  end
  vim.cmd(ok and 'cquit 0' or 'cquit 1')
end

vim.api.nvim_create_autocmd('VimEnter', { once = true, callback = vim.schedule_wrap(run) })
