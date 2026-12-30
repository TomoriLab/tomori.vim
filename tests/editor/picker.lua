local function listed(path)
  for _, window in ipairs(vim.api.nvim_list_wins()) do
    local lines = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(window), 0, -1, false)
    if table.concat(lines, '\n'):find(path, 1, true) then
      return true
    end
  end
  return false
end

vim.cmd('TomoriFiles')
local prompt = vim.api.nvim_get_current_buf()
assert(vim.bo[prompt].filetype == 'tomori-prompt', 'the file picker did not open')

vim.api.nvim_buf_set_lines(prompt, 0, -1, false, { 'target' })
vim.api.nvim_exec_autocmds('TextChangedI', { buffer = prompt })
assert(vim.wait(5000, function() return listed('target file.txt') end, 20), 'the file was not listed')

vim.api.nvim_feedkeys(vim.keycode('<CR>'), 'mx', false)
assert(vim.wait(5000, function()
  return vim.fs.basename(vim.api.nvim_buf_get_name(0)) == 'target file.txt'
end, 20), 'the selected file was not opened')
