-- Top menus and the command palette. Both show rows of the registry in
-- tomori.ui.commands and share selection, mouse and focus handling.
local commands = require('tomori.ui.commands')

local M = {}

local api = vim.api
local namespace = api.nvim_create_namespace('tomori.actions')
local PALETTE_WIDTH = 72
local PALETTE_ROWS = 12
-- A click on the label of an open menu closes it first and then reaches the label.
local REOPEN_MS = 300

---The open menu or palette. "rows" are registry rows, or false for a divider.
local state
local dismissed

local width = api.nvim_strwidth

-- Colors ---------------------------------------------------------------------

---Combine shared interface colors into groups that keep the selected row even.
local function set_highlights()
  local function color(name, fallback)
    local value = api.nvim_get_hl(0, { name = name, link = false })
    if vim.tbl_isempty(value) then
      value = api.nvim_get_hl(0, { name = fallback, link = false })
    end
    return value
  end
  local function set(name, foreground, background, extra)
    api.nvim_set_hl(0, name, vim.tbl_extend('force', {
      fg = foreground and foreground.fg,
      ctermfg = foreground and foreground.ctermfg,
      bg = background and background.bg,
      ctermbg = background and background.ctermbg,
    }, extra or {}))
  end
  local surface = color('TomoriRaised', 'NormalFloat')
  local selection = color('TomoriSelection', 'PmenuSel')
  local muted, disabled = color('TomoriMuted', 'Comment'), color('TomoriRule', 'NonText')
  if muted.fg and surface.bg then
    -- Halfway to the background still reads, but clearly below an enabled command.
    local mixed = 0
    for _, unit in ipairs({ 0x10000, 0x100, 1 }) do
      local from, to = math.floor(muted.fg / unit) % 256, math.floor(surface.bg / unit) % 256
      mixed = mixed + math.floor((from + to) / 2) * unit
    end
    disabled = { fg = mixed, ctermfg = disabled.ctermfg }
  end
  set('TomoriMenu', surface.fg and surface or color('NormalFloat', 'Normal'), surface)
  set('TomoriMenuLabel', color('TomoriStrong', 'Title'))
  set('TomoriMenuMuted', muted)
  set('TomoriMenuDisabled', disabled)
  set('TomoriMenuAccent', color('TomoriAccent', 'Special'), nil, { bold = true })
  set('TomoriMenuRule', color('TomoriRule', 'FloatBorder'), surface)
  set('TomoriMenuTitle', color('TomoriAccent', 'Title'), surface, { bold = true })
  set('TomoriMenuFooter', muted, surface)
  set('TomoriMenuSelection', nil, selection, { reverse = not (selection.bg or selection.ctermbg) })
end

local WINHIGHLIGHT = 'NormalFloat:TomoriMenu,CursorLine:TomoriMenuSelection,FloatBorder:TomoriMenuRule,'
  .. 'FloatTitle:TomoriMenuTitle,FloatFooter:TomoriMenuFooter'

-- Geometry -------------------------------------------------------------------

local function tabline_rows()
  local shown = vim.o.showtabline == 2 or (vim.o.showtabline == 1 and vim.fn.tabpagenr('$') > 1)
  return shown and 1 or 0
end

---Locate the menu labels in the drawn tabline, as zero-based inclusive columns.
local function labels()
  local found = {}
  if tabline_rows() == 0 then
    return found
  end
  local ok, line = pcall(api.nvim_eval_statusline, vim.o.tabline, { use_tabline = true })
  if not ok then
    return found
  end
  local from = 1
  for _, name in ipairs(commands.sections) do
    local first, last = line.str:find(' ' .. name .. ' ', from, true)
    if first then
      local column = width(line.str:sub(1, first - 1))
      found[name] = { column, column + #name + 1 }
      -- Neighboring labels can share one space.
      from = last
    end
  end
  return found
end

local function available_rows(top)
  -- Two border rows, the status line and the command line stay visible.
  local status = vim.o.laststatus > 0 and 1 or 0
  return math.max(1, vim.o.lines - top - 2 - status - vim.o.cmdheight)
end

---Return the size of the visible menu without its border.
local function menu_layout()
  local content = 0
  for _, row in ipairs(state.rows) do
    if row then
      content = math.max(content, 3 + width(row.label) + (row.keys == '' and 0 or 4 + width(row.keys)) + 2)
    end
  end
  local top = tabline_rows()
  local columns = math.max(1, math.min(math.max(content, 28), vim.o.columns - 2))
  return {
    relative = 'editor',
    row = top,
    col = math.max(0, math.min(state.column, vim.o.columns - columns - 2)),
    width = columns,
    height = math.min(math.max(1, #state.rows), available_rows(top)),
    style = 'minimal',
    border = 'rounded',
    zindex = 70,
  }
end

local function palette_layout()
  local columns = math.max(10, math.min(PALETTE_WIDTH, vim.o.columns - 4))
  local top = vim.o.lines >= 20 and 2 or tabline_rows()
  local base = {
    relative = 'editor',
    width = columns,
    col = math.max(0, math.floor((vim.o.columns - columns - 2) / 2)),
    style = 'minimal',
    zindex = 70,
  }
  local prompt = vim.tbl_extend('force', base, {
    row = top,
    height = 1,
    border = { '╭', '─', '╮', '│', '', '', '', '│' },
    title = ' Command Palette ',
  })
  local list = vim.tbl_extend('force', base, {
    row = top + 2,
    height = math.min(math.max(1, #state.rows), PALETTE_ROWS, available_rows(top + 2)),
    border = { '├', '─', '┤', '│', '╯', '─', '╰', '│' },
    focusable = false,
    -- Without this, mouse events reach the editor window below the list.
    mouse = true,
    footer = columns >= 40 and ' ↑↓ Select   Enter Run   Esc Close ' or ' Esc Close ',
    footer_pos = 'right',
  })
  return prompt, list
end

-- Rows -----------------------------------------------------------------------

local function shorten(text, limit)
  if width(text) <= limit then
    return text
  end
  local count = vim.fn.strchars(text)
  while count > 0 and width(vim.fn.strcharpart(text, 0, count)) > limit - 1 do
    count = count - 1
  end
  return limit > 0 and vim.fn.strcharpart(text, 0, count) .. '…' or ''
end

---Lay out one row and return its text with highlighted byte ranges.
local function format(row, columns)
  if not row then
    return ' ' .. ('─'):rep(columns - 2) .. ' ', { { 0, -1, 'TomoriMenuRule' } }
  end
  local marks = {}
  local palette = state.kind == 'palette'
  local text = palette and '  ' or row.checked and ' ✓ ' or '   '
  if row.checked and not palette then
    marks[#marks + 1] = { 1, 1 + #'✓', 'TomoriMenuAccent' }
  end
  local start = #text
  local space = columns - width(text) - 1
  local keys = row.keys
  if keys ~= '' and width(row.label) + 2 + width(keys) > space then
    keys = ''
  end
  local label = shorten(row.label, space)
  text = text .. label
  marks[#marks + 1] = { start, #text, row.enabled and 'TomoriMenuLabel' or 'TomoriMenuDisabled' }
  for _, position in ipairs(row.positions or {}) do
    -- Positions after the label belong to its section or its search words.
    if label == row.label and position < vim.fn.strchars(label) then
      local from = vim.str_byteindex(label, 'utf-32', position, false)
      local to = vim.str_byteindex(label, 'utf-32', position + 1, false)
      marks[#marks + 1] = { start + from, start + to, 'TomoriMenuAccent' }
    end
  end
  local free = columns - width(text) - width(keys) - 1
  if palette and free >= #row.section + 4 then
    marks[#marks + 1] = { #text + 2, #text + 2 + #row.section, 'TomoriMenuMuted' }
    text = text .. '  ' .. row.section
    free = free - 2 - #row.section
  end
  text = text .. (' '):rep(math.max(0, free))
  if keys ~= '' then
    marks[#marks + 1] = { #text, #text + #keys, row.enabled and 'TomoriMenuMuted' or 'TomoriMenuDisabled' }
    text = text .. keys
  end
  return text .. ' ', marks
end

local function draw(columns)
  local lines, marks = {}, {}
  for index, row in ipairs(state.rows) do
    lines[index], marks[index] = format(row, columns)
  end
  if #lines == 0 then
    lines[1], marks[1] = '  No matching commands', { { 0, -1, 'TomoriMenuMuted' } }
  end
  vim.bo[state.list_buf].modifiable = true
  api.nvim_buf_set_lines(state.list_buf, 0, -1, false, lines)
  vim.bo[state.list_buf].modifiable = false
  api.nvim_buf_clear_namespace(state.list_buf, namespace, 0, -1)
  for index, ranges in ipairs(marks) do
    for order, range in ipairs(ranges) do
      api.nvim_buf_set_extmark(state.list_buf, namespace, index - 1, range[1], {
        end_col = range[2] < 0 and #lines[index] or range[2],
        hl_group = range[3],
        priority = 100 + order,
      })
    end
  end
end

---Select an enabled row and mark it, or clear the selection.
local function select(index)
  local row = index and state.rows[index]
  state.index = row and row.enabled and index or nil
  if state.bar then
    api.nvim_buf_del_extmark(state.list_buf, namespace, state.bar)
    state.bar = nil
  end
  vim.wo[state.list_win].cursorline = state.index ~= nil
  if state.index then
    api.nvim_win_set_cursor(state.list_win, { state.index, 0 })
    state.bar = api.nvim_buf_set_extmark(state.list_buf, namespace, state.index - 1, 0, {
      virt_text = { { '▎', 'TomoriMenuAccent' } },
      virt_text_pos = 'overlay',
      hl_mode = 'combine',
    })
  end
end

---Move to the next enabled row. Keys wrap around; the wheel and pages stop at the ends.
local function move(step, stop)
  local count = #state.rows
  local index = state.index or (step > 0 and 0 or count + 1)
  for _ = 1, count do
    index = index + step
    if index < 1 or index > count then
      if stop then
        return
      end
      index = step > 0 and 1 or count
    end
    if state.rows[index] and state.rows[index].enabled then
      return select(index)
    end
  end
end

local function to_end(step)
  state.index = nil
  move(step)
end

local function page(step)
  for _ = 1, api.nvim_win_get_height(state.list_win) - 1 do
    move(step, true)
  end
end

-- Lifetime -------------------------------------------------------------------

---Remove the windows. Focus is left to the caller.
local function destroy()
  local old = state
  state = nil
  pcall(api.nvim_del_augroup_by_id, old.group)
  for _, window in ipairs({ old.focus_win, old.list_win }) do
    if api.nvim_win_is_valid(window) then
      api.nvim_win_close(window, true)
    end
  end
  -- Hover reports are requested only while a menu can use them.
  if not old.mousemoveevent then
    vim.o.mousemoveevent = false
  end
  vim.cmd.redrawtabline()
end

---Close, return to the original window and continue there in Normal mode.
local function finish(continue)
  if state.closing then
    return
  end
  state.closing = true
  local session = state
  local function complete()
    if state ~= session then
      return
    end
    local ctx = state.ctx
    if api.nvim_win_is_valid(ctx.origin) then
      api.nvim_set_current_win(ctx.origin)
    end
    destroy()
    if api.nvim_get_current_win() == ctx.origin and api.nvim_win_get_buf(ctx.origin) == ctx.origin_buf then
      if not ctx.terminal then
        api.nvim_win_call(ctx.origin, function()
          vim.fn.winrestview(ctx.view)
        end)
      end
      continue(ctx)
    end
  end
  if api.nvim_get_mode().mode:sub(1, 1) ~= 'i' then
    return complete()
  end
  -- Insert mode ends before focus moves, so the cursor in the file does not shift.
  -- The keys go ahead of anything typed since, which then reaches the file.
  local done = '<Plug>(tomori-actions-done)'
  vim.keymap.set('n', done, complete, { buffer = state.prompt_buf, silent = true })
  api.nvim_feedkeys(vim.keycode('<C-Bslash><C-n>' .. done), 'mi', false)
end

local function cancel(continue)
  finish(function(ctx)
    commands.resume(ctx, ctx.append)
    if continue then
      continue()
    end
  end)
end

local function run()
  local row = state.index and state.rows[state.index]
  if row then
    finish(function(ctx)
      commands.run(row.id, ctx)
    end)
  end
end

---Record where the user was. Returns nil where a menu must not take over.
local function capture()
  local mode = api.nvim_get_mode().mode
  local kind = mode:sub(1, 1)
  if kind == 'c' or kind == 'r' or kind == '!' or mode:sub(1, 2) == 'no' or vim.fn.getcmdwintype() ~= '' then
    return nil
  end
  local origin = api.nvim_get_current_win()
  -- Dialogs own their unsaved input until the user closes them.
  if api.nvim_win_get_config(origin).relative ~= '' then
    require('tomori.core.window').warn('close the current dialog first')
    return nil
  end
  local ctx = {
    origin = origin,
    origin_buf = api.nvim_win_get_buf(origin),
    view = vim.fn.winsaveview(),
    terminal = kind == 't',
    insert = kind == 'i' or kind == 'R' or mode:sub(1, 2) == 'ni',
    visual = vim.list_contains({ 'v', 'V', '\22', 's', 'S', '\19' }, kind),
    select = vim.list_contains({ 's', 'S', '\19' }, kind),
  }
  ctx.append = ctx.insert and ctx.view.col >= #api.nvim_get_current_line()
  ctx.win = commands.target(origin)
  ctx.buf = ctx.win and api.nvim_win_get_buf(ctx.win)
  if ctx.visual then
    -- Leaving Visual mode here stores the selection for gv.
    vim.cmd.normal({ args = { '\27' }, bang = true })
  end
  return ctx
end

-- Input ----------------------------------------------------------------------

---Return the row under the pointer, whether it has a command or not.
local function row_at(position)
  local list = state.list_win
  if position.winid ~= list then
    return nil
  end
  -- getmousepos() reports the nearest line on a border, so cells are compared.
  local first, last = vim.fn.line('w0', list), vim.fn.line('w$', list)
  local corner = vim.fn.screenpos(list, first, 1)
  local index = first + position.screenrow - corner.row
  local column = position.screencol - corner.col
  if index >= first and index <= last and column >= 0 and column < api.nvim_win_get_width(list) then
    return index
  end
end

local show_menu, refresh

---Return the menu whose label is under the pointer.
local function label_at(position)
  if position.screenrow == 1 then
    for name, range in pairs(labels()) do
      if position.screencol - 1 >= range[1] and position.screencol - 1 <= range[2] then
        return name, range[1]
      end
    end
  end
end

local function press(position, key)
  state.armed = nil
  local repeated = key ~= '<LeftMouse>'
  if position.winid == state.list_win or position.winid == state.focus_win then
    local index = row_at(position)
    local row = index and state.rows[index]
    -- The first click of a pair may have opened this menu under the pointer.
    if row and row.enabled and not (repeated and state.pressed ~= index) then
      select(index)
      state.armed = index
    end
    state.pressed = index
    return
  end
  if position.screenrow <= tabline_rows() then
    -- The top bar stays live. It sees the click after focus is back in the file.
    local name = state.name
    cancel(function()
      dismissed = name and { name = name, at = vim.uv.now() }
      api.nvim_feedkeys(vim.keycode(key), 'ni', false)
    end)
    return
  end
  -- Any other click only dismisses the menu.
  cancel()
end

local function hover(position)
  if state.armed then
    return
  end
  local index = row_at(position)
  if index then
    if index ~= state.index and state.rows[index] and state.rows[index].enabled then
      select(index)
    end
  elseif state.kind == 'menu' then
    local name, column = label_at(position)
    if name and name ~= state.name then
      show_menu(name, column)
    end
  end
end

local CLICKS = { '<LeftMouse>', '<2-LeftMouse>', '<3-LeftMouse>', '<4-LeftMouse>' }

local function set_mouse(buf)
  local function map(keys, action)
    for _, key in ipairs(keys) do
      vim.keymap.set({ 'n', 'i', 'x' }, key, function()
        if state and not state.closing then
          action(vim.fn.getmousepos(), key)
        end
      end, { buffer = buf, silent = true, desc = 'Mouse' })
    end
  end
  local function variants(name)
    return { ('<%s>'):format(name), ('<2-%s>'):format(name), ('<3-%s>'):format(name), ('<4-%s>'):format(name) }
  end
  map(CLICKS, press)
  map(variants('LeftDrag'), function(position)
    -- Leaving the row cancels the click, even if the pointer comes back.
    if row_at(position) ~= state.armed then
      state.armed = nil
    end
  end)
  map(variants('LeftRelease'), function(position)
    local armed = state.armed
    state.armed = nil
    if armed and row_at(position) == armed then
      run()
    end
  end)
  map({ '<MouseMove>' }, hover)
  for step, keys in pairs({
    [1] = { '<ScrollWheelDown>', '<S-ScrollWheelDown>', '<C-ScrollWheelDown>' },
    [-1] = { '<ScrollWheelUp>', '<S-ScrollWheelUp>', '<C-ScrollWheelUp>' },
  }) do
    map(keys, function(position)
      state.armed = nil
      if position.winid == state.list_win or position.winid == state.focus_win then
        move(step, true)
      end
    end)
  end
  -- The other buttons would open a native menu or paste into the prompt.
  local inert = { '<ScrollWheelLeft>', '<ScrollWheelRight>' }
  for _, button in ipairs({ 'Right', 'Middle' }) do
    vim.list_extend(inert, variants(button .. 'Mouse'))
    vim.list_extend(inert, variants(button .. 'Drag'))
    vim.list_extend(inert, variants(button .. 'Release'))
  end
  map(inert, function() end)
end

local function set_keys(buf, modes, keys)
  for lhs, action in pairs(keys) do
    vim.keymap.set(modes, lhs, function()
      if state and not state.closing then
        -- Neovim reports typed text late when keys arrive in a burst.
        if state.kind == 'palette' then
          refresh()
        end
        action()
      end
    end, { buffer = buf, silent = true, nowait = true })
  end
end

local function base_keys()
  local function by(action, step)
    return function()
      action(step)
    end
  end
  return {
    ['<Down>'] = by(move, 1),
    ['<Up>'] = by(move, -1),
    ['<C-n>'] = by(move, 1),
    ['<C-p>'] = by(move, -1),
    ['<PageDown>'] = by(page, 1),
    ['<PageUp>'] = by(page, -1),
    ['<CR>'] = run,
    ['<kEnter>'] = run,
    ['<Esc>'] = by(cancel),
    ['<C-c>'] = by(cancel),
    ['<F1>'] = function()
      local palette = state.kind == 'palette'
      cancel(not palette and function()
        M.open()
      end or nil)
    end,
  }
end

---Create the shared state, windows and events for one session.
local function start(kind, ctx, build)
  set_highlights()
  state = {
    kind = kind,
    ctx = ctx,
    rows = {},
    list_buf = api.nvim_create_buf(false, true),
    group = api.nvim_create_augroup('tomori.actions', { clear = true }),
    mousemoveevent = vim.o.mousemoveevent,
  }
  local session = state
  vim.bo[state.list_buf].bufhidden = 'wipe'
  build()
  vim.o.mousemoveevent = true
  for _, window in ipairs({ state.list_win, state.focus_win }) do
    vim.wo[window].winhighlight = WINHIGHLIGHT
    vim.wo[window].wrap = false
    vim.wo[window].scrolloff = 0
    vim.wo[window].winfixbuf = true
  end
  api.nvim_create_autocmd('WinLeave', {
    group = state.group,
    buffer = api.nvim_win_get_buf(state.focus_win),
    callback = function()
      -- Something else took focus, so the menu goes away without taking it back.
      vim.schedule(function()
        if state == session and not state.closing and api.nvim_get_current_win() ~= state.focus_win then
          if api.nvim_get_mode().mode:sub(1, 1) == 'i' then
            vim.cmd.stopinsert()
          end
          destroy()
        end
      end)
    end,
  })
  api.nvim_create_autocmd('VimResized', {
    group = state.group,
    callback = vim.schedule_wrap(function()
      if state == session then
        cancel()
      end
    end),
  })
end

-- Menus ----------------------------------------------------------------------

function show_menu(name, column)
  state.name = name
  state.column = column or (labels()[name] or { 0 })[1]
  -- Shortcuts can be local to the buffer that had focus.
  state.rows = api.nvim_win_call(state.ctx.origin, function()
    return commands.menu(name, state.ctx)
  end)
  local config = menu_layout()
  if state.list_win then
    vim.wo[state.list_win].cursorline = false
    api.nvim_win_set_config(state.list_win, config)
  else
    state.list_win = api.nvim_open_win(state.list_buf, true, config)
    state.focus_win = state.list_win
  end
  state.bar, state.armed, state.pressed = nil, nil, nil
  draw(config.width)
  api.nvim_win_set_cursor(state.list_win, { 1, 0 })
  to_end(1)
  vim.cmd.redrawtabline()
end

local function switch(step)
  for index, name in ipairs(commands.sections) do
    if name == state.name then
      return show_menu(commands.sections[(index - 1 + step) % #commands.sections + 1])
    end
  end
end

---Select the next command that starts with a letter, as desktop menus do.
local function jump_to(letter)
  local count = #state.rows
  for offset = 1, count do
    local index = ((state.index or 0) + offset - 1) % count + 1
    local row = state.rows[index]
    if row and row.enabled and row.label:sub(1, 1):lower() == letter then
      return select(index)
    end
  end
end

local function open_menu(name, column, ctx)
  start('menu', ctx, function()
    show_menu(name, column)
  end)
  -- Also cancels a pending return to Insert mode after CTRL-O.
  vim.cmd.stopinsert()
  local keys = base_keys()
  for byte = ('a'):byte(), ('z'):byte() do
    local letter = string.char(byte)
    keys[letter] = function()
      jump_to(letter)
    end
  end
  local function by(action, step)
    return function()
      action(step)
    end
  end
  keys = vim.tbl_extend('force', keys, {
    j = by(move, 1),
    k = by(move, -1),
    h = by(switch, -1),
    l = by(switch, 1),
    q = by(cancel),
    ['<Left>'] = by(switch, -1),
    ['<Right>'] = by(switch, 1),
    ['<S-Tab>'] = by(switch, -1),
    ['<Tab>'] = by(switch, 1),
    ['<Home>'] = by(to_end, 1),
    ['<End>'] = by(to_end, -1),
    ['<Space>'] = run,
  })
  set_keys(state.list_buf, 'n', keys)
  set_mouse(state.list_buf)
end

-- Palette --------------------------------------------------------------------

local function filter(query)
  if query == '' then
    return state.commands
  end
  local matches, positions = unpack(vim.fn.matchfuzzypos(state.commands, query, { key = 'text' }))
  local rows = {}
  for index, row in ipairs(matches) do
    rows[index] = vim.tbl_extend('force', row, { positions = positions[index] })
  end
  return rows
end

function refresh()
  local lines = api.nvim_buf_get_lines(state.prompt_buf, 0, -1, false)
  if #lines > 1 then
    -- A pasted line break must not hide part of the query.
    api.nvim_buf_set_lines(state.prompt_buf, 0, -1, false, { table.concat(lines, ' ') })
    vim.cmd.startinsert({ bang = true })
  end
  local query = vim.trim(table.concat(lines, ' '))
  api.nvim_buf_clear_namespace(state.prompt_buf, namespace, 0, -1)
  if table.concat(lines) == '' then
    api.nvim_buf_set_extmark(state.prompt_buf, namespace, 0, 0, {
      virt_text = { { 'Search commands', 'TomoriMenuMuted' } },
      virt_text_pos = 'overlay',
    })
  end
  if query == state.query then
    return
  end
  state.query = query
  state.rows = filter(query)
  state.bar, state.armed, state.pressed = nil, nil, nil
  local prompt, list = palette_layout()
  if state.list_win then
    api.nvim_win_set_config(state.list_win, list)
  else
    state.list_win = api.nvim_open_win(state.list_buf, false, list)
    state.focus_win = api.nvim_open_win(state.prompt_buf, true, prompt)
  end
  draw(list.width)
  api.nvim_win_set_cursor(state.list_win, { 1, 0 })
  to_end(1)
end

local function open_palette(ctx)
  start('palette', ctx, function()
    state.prompt_buf = api.nvim_create_buf(false, true)
    vim.bo[state.prompt_buf].bufhidden = 'wipe'
    vim.bo[state.prompt_buf].filetype = 'tomori-prompt'
    state.commands = commands.palette(ctx)
    refresh()
  end)
  vim.wo[state.focus_win].statuscolumn = '%#TomoriMenuAccent# › '
  local keys = base_keys()
  keys['<Tab>'], keys['<S-Tab>'] = keys['<Down>'], keys['<Up>']
  set_keys(state.prompt_buf, { 'n', 'i' }, keys)
  set_mouse(state.prompt_buf)
  api.nvim_create_autocmd({ 'TextChanged', 'TextChangedI', 'TextChangedP' }, {
    group = state.group,
    buffer = state.prompt_buf,
    callback = function()
      if state and not state.closing then
        refresh()
      end
    end,
  })
  vim.cmd.startinsert()
end

-- Entry points ---------------------------------------------------------------

---Return the name of the open menu, or nil. The top bar uses it to mark a label.
function M.current()
  return state and state.name
end

---Open a top menu at a zero-based screen column, or the palette without a name.
---Opening the visible menu or palette again closes it.
---@param name? 'File'|'Edit'|'View'|'Go'|'Help'
---@param column? integer
function M.open(name, column)
  if name ~= nil and not vim.list_contains(commands.sections, name) then
    error(('unknown menu %s'):format(vim.inspect(name)), 2)
  end
  local closed = dismissed
  dismissed = nil
  if closed and closed.name == name and vim.uv.now() - closed.at < REOPEN_MS then
    return
  end
  if state then
    if state.closing then
      return
    end
    if state.name == name then
      return cancel()
    end
    if name and state.kind == 'menu' then
      return show_menu(name, column)
    end
    return cancel(function()
      M.open(name, column)
    end)
  end
  local ctx = capture()
  if not ctx then
    return
  end
  if name then
    open_menu(name, column, ctx)
  else
    open_palette(ctx)
  end
end

return M
