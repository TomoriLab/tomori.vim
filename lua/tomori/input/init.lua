local M = {}

local function toggle()
  local bo = vim.bo
  if bo.buftype ~= '' or not bo.modifiable or bo.readonly then
    return
  end
  if bo.keymap == 'korean' then
    bo.iminsert = bo.iminsert == 1 and 0 or 1
  elseif bo.keymap ~= '' or #vim.api.nvim_buf_get_keymap(0, 'l') > 0 or #vim.api.nvim_get_keymap('l') > 0 then
    return require('tomori.core.window').warn('This buffer already has a language mapping.')
  else
    -- Loading a keymap also changes the user's search input preference.
    local search = bo.imsearch
    local ok = pcall(function()
      bo.keymap = 'korean'
    end)
    bo.imsearch = search
    if not ok then
      return require('tomori.core.window').warn('The Neovim Korean keymap is unavailable.')
    end
    if vim.fn.maparg('<C-^>', 'i') == '' then
      -- Native CTRL-^ also updates the default for future buffers.
      vim.keymap.set('i', '<C-^>', function()
        return ('<C-^><Cmd>setglobal iminsert=%d<CR>'):format(vim.go.iminsert)
      end, { buffer = true, expr = true, desc = 'Switch input for this buffer only' })
    end
  end
  vim.cmd.redrawstatus()
end

function M.setup()
  if vim.fn.exists(':TomoriHangul') == 2 then
    return
  end
  local desc = 'Toggle Korean two-set input for this buffer'
  vim.api.nvim_create_user_command('TomoriHangul', toggle, { desc = desc })
  if vim.fn.maparg('<leader>uk', 'n') == '' then
    vim.keymap.set('n', '<leader>uk', '<Cmd>TomoriHangul<CR>', { desc = desc })
  end
end

return M
