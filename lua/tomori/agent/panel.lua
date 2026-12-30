local M = {}

local window = require('tomori.core.window')
local api = vim.api

---Terminals keyed by canonical project root.
---@type table<string, { buf: integer, job: integer }>
local sessions = {}

local function running(session)
  return session ~= nil
    and api.nvim_buf_is_valid(session.buf)
    and vim.fn.jobwait({ session.job }, 0)[1] == -1
end

local function visible_panel()
  for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
    local root = vim.b[api.nvim_win_get_buf(win)].tomori_root
    if root then
      return win, root
    end
  end
end

local function hide(win)
  -- Neovim cannot close its last window, so a file window is created first.
  if api.nvim_get_current_win() == win then
    window.focus_editor()
  end
  api.nvim_win_hide(win)
end

local function show(buf, root)
  local wide = vim.o.columns >= 140
  local win = api.nvim_open_win(buf, true, {
    win = -1,
    split = wide and 'right' or 'below',
    width = wide and math.floor(vim.o.columns * 0.4) or nil,
    height = not wide and math.max(5, math.floor(vim.o.lines * 0.4)) or nil,
  })
  local project = vim.fn.strtrans(vim.fs.basename(root)):gsub('%%', '%%%%')
  local options = {
    number = false,
    relativenumber = false,
    cursorline = false,
    signcolumn = 'no',
    winfixbuf = true,
    winfixwidth = wide,
    winfixheight = not wide,
    winhighlight = 'Normal:TomoriPanel,WinBar:TomoriPanelTitle,WinBarNC:TomoriPanelTitle',
    winbar = ' choco-pi: ' .. project .. '%<%=<C-\\><C-n> normal mode, <leader>aa hide ',
  }
  for name, value in pairs(options) do
    api.nvim_set_option_value(name, value, { win = win, scope = 'local' })
  end
  return win
end

local function on_exit(buf, code)
  if vim.v.exiting ~= vim.NIL or not api.nvim_buf_is_valid(buf) then
    return
  end
  local focused = api.nvim_get_current_buf() == buf
  if focused then
    -- Otherwise the next key closes the terminal and later keys edit the file.
    vim.cmd.stopinsert()
  end
  if code ~= 0 then
    window.warn(('choco-pi exited with code %d. :TomoriAgent restarts it.'):format(code))
    return
  end
  if focused then
    window.focus_editor()
  end
  api.nvim_buf_delete(buf, { force = true })
end

local function start(root)
  local executable = vim.fn.exepath('choco-pi')
  if executable == '' then
    window.warn('choco-pi is not on PATH. Install it separately and retry.')
    return
  end

  local buf = api.nvim_create_buf(false, true)
  vim.b[buf].tomori_root = root
  local win = show(buf, root)
  -- An argument list avoids shell parsing. No editor content is passed.
  local ok, job = pcall(vim.fn.jobstart, { executable }, {
    term = true,
    cwd = root,
    on_exit = function(_, code)
      on_exit(buf, code)
    end,
  })
  if not ok or job <= 0 then
    hide(win)
    api.nvim_buf_delete(buf, { force = true })
    window.warn('cannot start choco-pi: ' .. tostring(job))
    return
  end
  vim.bo[buf].bufhidden = 'hide'
  sessions[root] = { buf = buf, job = job }
  vim.cmd.startinsert()
end

function M.toggle()
  if vim.fn.getcmdwintype() ~= '' then
    window.warn('close the command-line window before opening choco-pi')
    return
  end

  local root = require('tomori.core.project').root()
  local session = sessions[root]
  local alive = running(session)
  local win, shown = visible_panel()
  if win and shown == root and alive then
    if win == api.nvim_get_current_win() then
      hide(win)
    else
      api.nvim_set_current_win(win)
      vim.cmd.startinsert()
    end
    return
  end

  -- Only one project panel is visible at a time.
  if win then
    hide(win)
  end
  if alive then
    show(session.buf, root)
    vim.cmd.startinsert()
    return
  end
  if session and api.nvim_buf_is_valid(session.buf) then
    api.nvim_buf_delete(session.buf, { force = true })
  end
  sessions[root] = nil
  start(root)
end

return M
