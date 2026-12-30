local M = {}

local function usable(win)
  return vim.api.nvim_win_get_config(win).relative == ''
    and vim.bo[vim.api.nvim_win_get_buf(win)].buftype == ''
    and not vim.wo[win].winfixbuf
end

---Focus a window that may show a file, creating one when only panels remain.
function M.focus_editor()
  local candidates = { vim.api.nvim_get_current_win(), vim.fn.win_getid(vim.fn.winnr('#')) }
  vim.list_extend(candidates, vim.api.nvim_tabpage_list_wins(0))
  for _, win in ipairs(candidates) do
    if win ~= 0 and usable(win) then
      vim.api.nvim_set_current_win(win)
      return
    end
  end
  vim.cmd('topleft vnew')
end

---Report a problem without interrupting the editor.
function M.warn(message)
  vim.notify('tomori.vim: ' .. message, vim.log.levels.WARN)
end

return M
