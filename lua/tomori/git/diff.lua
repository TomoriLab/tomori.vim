-- Turns the lines of a unified diff into line numbers and highlights.
local M = {}

local MARKERS = { ['<<<<<<<'] = true, ['|||||||'] = true, ['======='] = true, ['>>>>>>>'] = true }

---@return { old: integer?, new: integer?, highlight: string? }[]
function M.annotate(lines)
  local rows = {}
  local old, new, old_left, new_left = 0, 0, 0, 0
  -- A merge conflict has one marker column for each side.
  local columns
  for index, line in ipairs(lines) do
    local row = {}
    local first = line:sub(1, 1)
    if old_left > 0 or new_left > 0 then
      if first == '+' then
        row.new, row.highlight = new, 'TomoriGitAddLine'
        new, new_left = new + 1, new_left - 1
      elseif first == '-' then
        row.old, row.highlight = old, 'TomoriGitDeleteLine'
        old, old_left = old + 1, old_left - 1
      elseif first ~= '\\' then
        row.old, row.new = old, new
        old, old_left = old + 1, old_left - 1
        new, new_left = new + 1, new_left - 1
      else
        row.highlight = 'TomoriGitMeta'
      end
    elseif vim.startswith(line, '@@@') then
      columns = #line:match('^@+') - 1
      new = tonumber(line:match(' %+(%d+)')) or 0
      row.highlight = 'TomoriGitHunk'
    elseif vim.startswith(line, '@@ ') then
      local a, b, c, d = line:match('^@@ %-(%d+),?(%d*) %+(%d+),?(%d*) @@')
      old, new = tonumber(a) or 0, tonumber(c) or 0
      old_left = a and tonumber(b) or a and 1 or 0
      new_left = c and tonumber(d) or c and 1 or 0
      row.highlight = 'TomoriGitHunk'
    elseif columns and not vim.startswith(line, 'diff ') then
      local marks = line:sub(1, columns)
      if marks:find('-', 1, true) then
        row.highlight = 'TomoriGitDeleteLine'
      elseif first ~= '\\' then
        row.new, new = new, new + 1
        row.highlight = MARKERS[line:sub(columns + 1, columns + 7)] and 'TomoriGitConflictLine'
          or marks:find('+', 1, true) and 'TomoriGitAddLine'
          or nil
      end
    else
      columns = nil
      row.highlight = 'TomoriGitMeta'
    end
    rows[index] = row
  end
  return rows
end

return M
