-- Mouse input for floating menus. Mappings belong to one buffer, and events outside
-- its window keep their usual meaning.
local M = {}

local CLICKS = { '<LeftMouse>', '<2-LeftMouse>', '<3-LeftMouse>', '<4-LeftMouse>' }
local RELEASES = { '<LeftRelease>', '<2-LeftRelease>', '<3-LeftRelease>', '<4-LeftRelease>' }
local DRAGS = { '<LeftDrag>', '<2-LeftDrag>', '<3-LeftDrag>', '<4-LeftDrag>' }
local WHEEL = {
  [1] = { '<ScrollWheelDown>', '<S-ScrollWheelDown>', '<C-ScrollWheelDown>' },
  [-1] = { '<ScrollWheelUp>', '<S-ScrollWheelUp>', '<C-ScrollWheelUp>' },
  [0] = { '<ScrollWheelLeft>', '<ScrollWheelRight>' },
}

---Return the screen columns of a target, or the whole row when it has no range.
local function extent(window, line, target)
  if not target.from then
    return 0, math.huge
  end
  local first = vim.fn.screenpos(window, line, target.from)
  local last = vim.fn.screenpos(window, line, target.to)
  -- A narrow window can cut the end off.
  return first.col, last.row == first.row and last.endcol or math.huge
end

---Handle mouse input in a menu buffer that fills one floating window.
---handlers.hit(line, column) returns nil or a target: { id, from?, to? }, with an
---inclusive byte range. handlers.press(target, column) runs at once and only selects.
---It may return an action, which runs on release if the pointer never left the target.
---handlers.wheel(step) moves the selection by one row.
function M.attach(buffer, handlers)
  -- The press that is still held, if it started in this window.
  local gesture
  -- The last pressed target. False refuses a repeated click; nil allows any target.
  local previous = false

  local function over_target(position, inside)
    return inside
      and position.screenrow == gesture.row
      and position.screencol >= gesture.left
      and position.screencol <= gesture.right
      and vim.o.columns == gesture.columns
      and vim.o.lines == gesture.lines
  end

  local function map(keys, action)
    for _, key in ipairs(keys) do
      vim.keymap.set('n', key, function()
        local position = vim.fn.getmousepos()
        local inside = position.winid == vim.api.nvim_get_current_win()
        if not action(position, inside, key) then
          vim.api.nvim_feedkeys(vim.keycode(key), 'ni', false)
        end
      end, { buffer = buffer, silent = true, desc = 'Mouse' })
    end
  end

  map(CLICKS, function(position, inside, key)
    gesture = nil
    if not inside then
      previous = false
      return false
    end
    gesture = { columns = vim.o.columns, lines = vim.o.lines }
    local window, target = position.winid, nil
    -- Below the text, getmousepos() reports the last line, so its row is compared.
    if position.column > 0 and vim.fn.screenpos(window, position.line, 1).row == position.screenrow then
      target = handlers.hit(position.line, position.column)
    end
    local id = target and target.id or false
    -- The first click of a pair can move another target under the pointer.
    if key ~= '<LeftMouse>' and previous ~= nil and previous ~= id then
      return true
    end
    previous = id
    if target then
      -- Pressing may redraw the menu, so the area is measured first.
      gesture.row = position.screenrow
      gesture.left, gesture.right = extent(window, position.line, target)
      gesture.action = handlers.press(target, position.column)
    end
    return true
  end)

  map(DRAGS, function(position, inside)
    if not gesture then
      return false
    end
    -- Leaving the target cancels the click, even if the pointer comes back.
    if gesture.action and not over_target(position, inside) then
      gesture.action = nil
    end
    return true
  end)

  map(RELEASES, function(position, inside)
    if not gesture then
      return false
    end
    local action = gesture.action and over_target(position, inside) and gesture.action
    gesture = nil
    if action then
      action()
    end
    return true
  end)

  for step, keys in pairs(WHEEL) do
    map(keys, function(_, inside)
      if not inside then
        return false
      end
      if step ~= 0 then
        previous = nil
        if gesture then
          gesture.action = nil
        end
        handlers.wheel(step)
      end
      return true
    end)
  end

  -- A release that happens in another window is never seen here.
  vim.api.nvim_create_autocmd('BufLeave', {
    buffer = buffer,
    callback = function()
      gesture = nil
    end,
  })
end

---Put the cursor on a row and scroll only as far as needed to show it.
function M.show_row(window, row, column, top)
  local height = vim.api.nvim_win_get_height(window)
  local count = vim.api.nvim_buf_line_count(vim.api.nvim_win_get_buf(window))
  top = math.min(top, row, math.max(1, count - height + 1))
  top = math.max(top, row - height + 1)
  vim.api.nvim_win_set_cursor(window, { row, column })
  vim.api.nvim_win_call(window, function()
    vim.fn.winrestview({ topline = top })
  end)
end

return M
