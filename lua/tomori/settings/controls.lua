-- Buttons outside the buffer text of a floating window: in its title bar, its action
-- bar and a side panel. Their cells are not part of the buffer, so tomori.ui.mouse
-- cannot see them. A click runs on release, like every other Tomori control.
local M = {}

---Lay out items on one screen row that is exactly width cells wide.
---An item is { text, group, id?, action? }, or { flex = true } for the free space.
---Return highlighted chunks and the clickable cells, or nil when the items do not fit.
---@param items table[]
---@param width integer
---@param fill string Highlight group of the free space.
---@return table[]? chunks
---@return table[]? regions
function M.compose(items, width, fill)
  local free, flexible = width, false
  for _, item in ipairs(items) do
    flexible = flexible or item.flex
    free = free - (item.flex and 0 or vim.fn.strdisplaywidth(item[1]))
  end
  if free < 0 then
    return nil
  end
  if not flexible then
    items = vim.list_extend({}, items)
    items[#items + 1] = { flex = true }
  end
  local chunks, regions, column = {}, {}, 1
  for _, item in ipairs(items) do
    local text = item.flex and (' '):rep(free) or item[1]
    if item.flex then
      free = 0
    end
    local cells = vim.fn.strdisplaywidth(text)
    if cells > 0 then
      chunks[#chunks + 1] = { text, item[2] or fill }
    end
    if item.id then
      regions[#regions + 1] = { id = item.id, action = item.action, from = column, to = column + cells - 1 }
    end
    column = column + cells
  end
  return chunks, regions
end

---Add buttons to a buffer that tomori.ui.mouse.attach() already handles.
---handlers.owns(position) tells whether a cell belongs to these controls. Such cells
---never reach the buffer. handlers.regions() returns the clickable cells, with the
---window row and columns that getmousepos() reports. handlers.press(id) shows a held
---button, and nil releases it.
---@param buffer integer
---@param handlers { owns: function, regions: function, press: function }
function M.attach(buffer, handlers)
  -- The press that is still held, if it started on a cell of these controls.
  local held
  -- The last pressed control. False refuses a repeated click; nil allows any target.
  local previous = false

  local function region_at(position)
    for _, region in ipairs(handlers.regions()) do
      if region.row == position.winrow and position.wincol >= region.from and position.wincol <= region.to then
        return region
      end
    end
  end

  local function release_button()
    if held and held.id then
      held.id = nil
      handlers.press(nil)
    end
  end

  -- Return whether the pointer is still over the pressed control.
  local function still_over(position, region)
    return region
      and region.id == held.id
      and position.winid == held.window
      and vim.o.columns == held.columns
      and vim.o.lines == held.lines
  end

  local function press(position, owned, repeated)
    held = nil
    local region = owned and region_at(position)
    local id = region and region.id or false
    -- The first click of a pair can move another control under the pointer.
    local refused = repeated and previous ~= nil and previous ~= id
    if not owned then
      -- A pair that began on a control must not reach the text. Pairs within the
      -- text are checked by tomori.ui.mouse.
      refused = repeated and previous
      if not refused then
        previous = false
      end
      return refused
    end
    held = { window = position.winid, columns = vim.o.columns, lines = vim.o.lines }
    if not refused then
      previous = id
      if region then
        held.id = id
        handlers.press(id)
      end
    end
    return true
  end

  local function drag(position)
    if not held then
      return false
    end
    -- Leaving the control cancels the click, even if the pointer comes back.
    if held.id and not still_over(position, region_at(position)) then
      release_button()
    end
    return true
  end

  local function release(position)
    if not held then
      return false
    end
    local region = held.id and region_at(position)
    local action = still_over(position, region) and region and region.action
    release_button()
    held = nil
    if action then
      action()
    end
    return true
  end

  for _, mapping in ipairs(vim.api.nvim_buf_get_keymap(buffer, 'n')) do
    local lhs, forward = mapping.lhs, mapping.callback
    local kind = lhs:match('LeftMouse') or lhs:match('LeftDrag') or lhs:match('LeftRelease') or lhs:match('ScrollWheel')
    if kind and forward then
      vim.keymap.set('n', lhs, function()
        local position = vim.fn.getmousepos()
        local handled = false
        if kind == 'LeftMouse' then
          local inside = position.winid == vim.api.nvim_get_current_win()
          handled = press(position, inside and handlers.owns(position), lhs ~= '<LeftMouse>')
        elseif kind == 'LeftDrag' then
          handled = drag(position)
        elseif kind == 'LeftRelease' then
          handled = release(position)
        else
          release_button()
          previous = nil
        end
        if not handled then
          forward()
        end
      end, { buffer = buffer, silent = true, desc = 'Mouse' })
    end
  end

  -- A release that happens in another window is never seen here.
  vim.api.nvim_create_autocmd('BufLeave', {
    buffer = buffer,
    callback = function()
      release_button()
      held = nil
    end,
  })
end

return M
