-- The list of diagnostics shown in the bottom panel. It reads what Neovim already
-- knows and never starts a language server or a linter.
local M = {}

local api = vim.api
local namespace = api.nvim_create_namespace('tomori.problems')

-- A broken build can report far more entries than anybody reads.
local MAX_ROWS = 1000
local MAX_MESSAGE = 500
-- Below this width the severity is one letter and the path is only a file name.
local WIDE = 72

local SEVERITIES = {
  [vim.diagnostic.severity.ERROR] = { label = 'Error', highlight = 'DiagnosticError' },
  [vim.diagnostic.severity.WARN] = { label = 'Warning', highlight = 'DiagnosticWarn' },
  [vim.diagnostic.severity.INFO] = { label = 'Info', highlight = 'DiagnosticInfo' },
  [vim.diagnostic.severity.HINT] = { label = 'Hint', highlight = 'DiagnosticHint' },
}

local buffer
-- Diagnostics by line of the list.
---@type table<integer, vim.Diagnostic>
local rows = {}

local function width(text)
  return api.nvim_strwidth(text)
end

local function pad(text, columns)
  return text .. (' '):rep(columns - width(text))
end

---Keep the end of a location, because it carries the file name and the line.
local function shorten(text, columns)
  if width(text) <= columns then
    return text
  end
  local count = vim.fn.strchars(text)
  local start = math.max(0, count - columns + 1)
  while start < count and width(vim.fn.strcharpart(text, start)) >= columns do
    start = start + 1
  end
  return '…' .. vim.fn.strcharpart(text, start)
end

local function display_path(buf, root)
  local name = api.nvim_buf_get_name(buf)
  if name == '' then
    return 'Untitled'
  end
  local path = vim.fs.relpath(root, name) or vim.fn.fnamemodify(name, ':~')
  return vim.fn.strtrans(path)
end

local function collect(root)
  local paths, items = {}, {}
  for _, item in ipairs(vim.diagnostic.get()) do
    if api.nvim_buf_is_valid(item.bufnr) then
      paths[item.bufnr] = paths[item.bufnr] or display_path(item.bufnr, root)
      items[#items + 1] = item
    end
  end
  table.sort(items, function(a, b)
    if a.severity ~= b.severity then
      return a.severity < b.severity
    elseif paths[a.bufnr] ~= paths[b.bufnr] then
      return paths[a.bufnr] < paths[b.bufnr]
    elseif a.bufnr ~= b.bufnr then
      return a.bufnr < b.bufnr
    elseif a.lnum ~= b.lnum then
      return a.lnum < b.lnum
    elseif a.col ~= b.col then
      return a.col < b.col
    end
    return a.message < b.message
  end)
  return items, paths
end

local function same(a, b)
  return a.bufnr == b.bufnr
    and a.namespace == b.namespace
    and a.lnum == b.lnum
    and a.col == b.col
    and a.message == b.message
end

---Build the text and the highlighted byte ranges of the list.
local function layout(items, paths, columns)
  local wide = columns >= WIDE
  local locations, longest = {}, 0
  local limit = math.max(8, math.floor(columns * 0.4))
  for index = 1, math.min(#items, MAX_ROWS) do
    local item = items[index]
    local path = paths[item.bufnr]
    path = wide and path or vim.fs.basename(path)
    locations[index] = shorten(('%s:%d:%d'):format(path, item.lnum + 1, item.col + 1), limit)
    longest = math.max(longest, width(locations[index]))
  end

  local lines, marks = {}, {}
  for index, location in ipairs(locations) do
    local item = items[index]
    local severity = SEVERITIES[item.severity]
    local label = wide and pad(severity.label, 9) or severity.label:sub(1, 1) .. ' '
    local message = vim.fn.strcharpart(vim.trim(item.message:gsub('%s+', ' ')), 0, MAX_MESSAGE)
    local text = ' ' .. label .. pad(location, longest + 2)
    local start = #text
    text = text .. vim.fn.strtrans(message)
    marks[#marks + 1] = { index - 1, 1, 1 + #label, severity.highlight }
    marks[#marks + 1] = { index - 1, 1 + #label, start, 'TomoriBottomLocation' }
    if wide and item.source then
      local origin = item.source .. (item.code and (' ' .. tostring(item.code)) or '')
      local stop = #text
      text = text .. '  ' .. vim.fn.strtrans((origin:gsub('%s+', ' ')))
      marks[#marks + 1] = { index - 1, stop, #text, 'TomoriBottomHint' }
    end
    lines[index] = text
  end
  if #items > MAX_ROWS then
    lines[#lines + 1] = (' %d more problems are not listed'):format(#items - MAX_ROWS)
    marks[#marks + 1] = { #lines - 1, 0, #lines[#lines], 'TomoriBottomHint' }
  elseif #items == 0 then
    lines = { '', '  No problems', '  Diagnostics for open files appear here.' }
    marks = { { 1, 0, #lines[2], 'TomoriBottomStrong' }, { 2, 0, #lines[3], 'TomoriBottomHint' } }
  end
  return lines, marks
end

---Return the list buffer. The caller owns its window and its mappings.
---@param on_create fun(buffer: integer)
---@return integer
function M.buffer(on_create)
  if buffer and api.nvim_buf_is_valid(buffer) then
    return buffer
  end
  buffer = api.nvim_create_buf(false, true)
  rows = {}
  for name, value in pairs({
    bufhidden = 'hide',
    modifiable = false,
    undolevels = -1,
    filetype = 'tomori-problems',
  }) do
    vim.bo[buffer][name] = value
  end
  on_create(buffer)
  return buffer
end

---Return whether a buffer is the problem list.
function M.owns(buf)
  return buf == buffer
end

---Return the diagnostic on a line of the list.
---@param line integer
---@return vim.Diagnostic?
function M.at(line)
  return rows[line]
end

---Redraw the list. Every window keeps its cursor on the same problem.
---@param root string
---@param columns integer
function M.render(root, columns)
  local items, paths = collect(root)
  local lines, marks = layout(items, paths, columns)

  local kept = {}
  for _, win in ipairs(vim.fn.win_findbuf(buffer)) do
    local cursor = api.nvim_win_get_cursor(win)
    kept[win] = { cursor = cursor, item = rows[cursor[1]] }
  end
  rows = vim.list_slice(items, 1, MAX_ROWS)

  if not vim.deep_equal(api.nvim_buf_get_lines(buffer, 0, -1, false), lines) then
    vim.bo[buffer].modifiable = true
    api.nvim_buf_set_lines(buffer, 0, -1, false, lines)
    vim.bo[buffer].modifiable = false
  end
  api.nvim_buf_clear_namespace(buffer, namespace, 0, -1)
  for _, mark in ipairs(marks) do
    api.nvim_buf_set_extmark(buffer, namespace, mark[1], mark[2], { end_col = mark[3], hl_group = mark[4] })
  end

  for win, view in pairs(kept) do
    local line = math.min(view.cursor[1], #lines)
    for index, item in ipairs(view.item and rows or {}) do
      if same(item, view.item) then
        line = index
        break
      end
    end
    api.nvim_win_set_cursor(win, { line, view.cursor[2] })
    vim.wo[win].cursorline = #rows > 0
  end
end

return M
