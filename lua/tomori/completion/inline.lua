-- Draws one suggestion as virtual text and inserts it on request.
local M = {}

local api = vim.api
local NAMESPACE = api.nvim_create_namespace('tomori_completion')
local GROUP = 'TomoriSuggestion'

---@type { buf: integer, row: integer, col: integer, lines: string[], keys: string[] }?
local shown

-- Virtual text does not follow 'tabstop', so tabs become the spaces they will occupy.
local function expand_tabs(text, column, tabstop)
  local parts = {}
  for part, tab in text:gmatch('([^\t]*)(\t?)') do
    parts[#parts + 1] = part
    column = column + vim.fn.strdisplaywidth(part)
    if tab ~= '' then
      local width = tabstop - column % tabstop
      parts[#parts + 1] = (' '):rep(width)
      column = column + width
    end
  end
  return table.concat(parts), column
end

local function has_inline_text(buf, row, col)
  for _, mark in ipairs(api.nvim_buf_get_extmarks(buf, -1, { row, col }, { row, -1 }, { details = true })) do
    if mark[4].virt_text_pos == 'inline' then
      return true
    end
  end
  return false
end

function M.visible()
  return shown ~= nil
end

function M.clear()
  if not shown then
    return
  end
  local old = shown
  shown = nil
  if api.nvim_buf_is_valid(old.buf) then
    api.nvim_buf_clear_namespace(old.buf, NAMESPACE, 0, -1)
    for _, key in ipairs(old.keys) do
      pcall(vim.keymap.del, 'i', key, { buffer = old.buf })
    end
  end
end

---Show text at the cursor of the current window. Returns the number of lines offered
---and whether each requested key is active.
---@param text string
---@param keymaps table<string, function>
---@return integer lines
---@return table<string, boolean> active
function M.show(text, keymaps)
  M.clear()
  local buf, win = api.nvim_get_current_buf(), api.nvim_get_current_win()
  local position = api.nvim_win_get_cursor(win)
  local row, col = position[1] - 1, position[2]
  local lines = vim.split(text, '\n', { plain = true })
  local tail = api.nvim_get_current_line():sub(col + 1)
  local tabstop = vim.bo[buf].tabstop
  local start = vim.fn.strdisplaywidth(api.nvim_get_current_line():sub(1, col))
  local first, first_end = expand_tabs(lines[1], start, tabstop)
  local mark = { hl_mode = 'combine', virt_text_pos = 'inline', virt_text = { { first, GROUP } } }

  local moves_tail = #lines > 1 and tail:find('%S') ~= nil
  if moves_tail then
    -- Accepting moves the tail below, so the preview covers it and repeats it there.
    -- This needs an unwrapped line; otherwise only the first line is offered.
    local width = api.nvim_win_get_width(win) - vim.fn.getwininfo(win)[1].textoff
    local tail_end = start + vim.fn.strdisplaywidth(tail, start)
    local fits = math.max(tail_end, first_end) <= width
      and vim.fn.winsaveview().leftcol == 0
      and not has_inline_text(buf, row, 0)
    if fits then
      mark.virt_text_pos = 'overlay'
      mark.virt_text = { { first .. (' '):rep(tail_end - first_end), GROUP } }
    else
      lines, moves_tail = { lines[1] }, false
    end
  end
  if #lines == 1 and not lines[1]:find('%S') then
    return 0, {}
  end

  if #lines > 1 then
    mark.virt_lines = {}
    for index = 2, #lines do
      local line, column = expand_tabs(lines[index], 0, tabstop)
      local chunks = { { line, GROUP } }
      if index == #lines and moves_tail then
        chunks[2] = { (expand_tabs(tail, column, tabstop)), 'Normal' }
      end
      mark.virt_lines[index - 1] = chunks
    end
  end

  -- Color schemes clear highlight groups, so the default is restored on each display.
  api.nvim_set_hl(0, GROUP, { fg = '#7f7f7f', ctermfg = 244, italic = true, default = true })
  api.nvim_buf_set_extmark(buf, NAMESPACE, row, col, mark)
  shown = { buf = buf, row = row, col = col, lines = lines, keys = {} }

  local active = {}
  for key, callback in pairs(keymaps) do
    -- A mapping that already belongs to this buffer keeps its key.
    if vim.fn.maparg(key, 'i', false, true).buffer ~= 1 then
      vim.keymap.set('i', key, callback, { buffer = buf, nowait = true, desc = 'AI suggestion' })
      table.insert(shown.keys, key)
      active[key] = true
    end
  end
  return #lines, active
end

---Insert the visible suggestion at the position where it was displayed.
function M.accept()
  local target = assert(shown)
  M.clear()
  -- Assigning this option starts a new undo step, so one undo removes the suggestion.
  vim.go.undolevels = vim.go.undolevels
  api.nvim_buf_set_text(target.buf, target.row, target.col, target.row, target.col, target.lines)
  local last = #target.lines
  local column = #target.lines[last] + (last == 1 and target.col or 0)
  api.nvim_win_set_cursor(0, { target.row + last, column })
end

return M
