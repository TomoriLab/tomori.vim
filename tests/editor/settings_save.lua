local path = vim.fs.joinpath(vim.fn.stdpath('config'), 'settings.json')

local function press(keys)
  vim.api.nvim_feedkeys(vim.keycode(keys), 'mx', false)
end

local editor = vim.api.nvim_get_current_win()
assert(vim.wo[editor].number, 'line numbers should be on by default')

vim.cmd('Settings')
assert(vim.api.nvim_get_current_win() ~= editor, 'the settings window did not open')
press('<Space>q')
assert(vim.api.nvim_get_current_win() == editor, 'q did not close the settings window')
assert(vim.uv.fs_stat(path) == nil, 'q wrote the settings file')
assert(vim.wo[editor].number, 'q applied the discarded draft')

vim.cmd('Settings')
press('<Space>s')
assert(vim.api.nvim_get_current_win() == editor, 's did not close the settings window')
local saved = vim.json.decode(table.concat(vim.fn.readfile(path), '\n'))
assert(saved.version == 1 and saved.number == false, vim.inspect(saved))
assert(not vim.wo[editor].number, 'the saved setting was not applied')
