-- Declares every supported preference. The store and the UI both derive from this list.
local M = {}

M.version = 1

M.items = {
  {
    key = 'number',
    section = 'Editor',
    label = 'Line numbers',
    description = 'Show the line number beside each line.',
    default = true,
  },
  {
    key = 'relativenumber',
    section = 'Editor',
    label = 'Relative line numbers',
    description = 'Count lines from the cursor, so motions such as 5j are easy to read off.',
    default = true,
  },
  {
    key = 'cursorline',
    section = 'Editor',
    label = 'Highlight current line',
    description = 'Highlight the line that contains the cursor.',
    default = true,
  },
  {
    key = 'wrap',
    section = 'Editor',
    label = 'Word wrap',
    description = 'Wrap long lines at the window edge instead of scrolling sideways.',
    default = false,
  },
  {
    key = 'tabstop',
    section = 'Editor',
    label = 'Tab size',
    description = 'Columns per indent level. Language and .editorconfig rules take precedence.',
    default = 4,
    choices = { 2, 3, 4, 8 },
    min = 1,
    max = 16,
  },
  {
    key = 'lsp',
    section = 'Features',
    label = 'Language servers',
    description = 'Start installed language servers for diagnostics and navigation. Applies after restart.',
    default = false,
    restart = true,
  },
  {
    key = 'formatOnSave',
    section = 'Features',
    label = 'Format Python on save',
    description = 'Format Python files with Ruff when they are saved.',
    default = false,
  },
}

M.by_key = {}
for _, item in ipairs(M.items) do
  M.by_key[item.key] = item
end

function M.defaults()
  local values = {}
  for _, item in ipairs(M.items) do
    values[item.key] = item.default
  end
  return values
end

function M.is_valid(item, value)
  if type(value) ~= type(item.default) then
    return false
  end
  if type(value) == 'number' then
    return value % 1 == 0 and value >= item.min and value <= item.max
  end
  return true
end

-- Returns the value that follows (or precedes) the current one. A hand-written
-- number outside the choice list moves to the nearest choice in that direction.
function M.cycle(item, value, step)
  if not item.choices then
    return not value
  end
  local choices = item.choices
  if step > 0 then
    for _, choice in ipairs(choices) do
      if choice > value then
        return choice
      end
    end
    return choices[1]
  end
  for index = #choices, 1, -1 do
    if choices[index] < value then
      return choices[index]
    end
  end
  return choices[#choices]
end

return M
