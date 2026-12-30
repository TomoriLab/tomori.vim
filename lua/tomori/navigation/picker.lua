local M = {}

local window = require('tomori.core.window')
local icons = require('tomori.navigation.icons')
local api = vim.api

-- Small batches keep typing responsive in very large projects.
local BATCH = 4000
local MAX_RESULTS = 100
local namespace = api.nvim_create_namespace('tomori.picker')
-- The mark of the selected row moves without touching the other rows.
local selection_namespace = api.nvim_create_namespace('tomori.picker.selection')
local prompt_namespace = api.nvim_create_namespace('tomori.picker.prompt')

-- Shortcuts in the footer, in the order in which they are dropped last.
local HINTS = { { 'Enter', 'open' }, { 'Esc', 'close' }, { 'Ctrl+V', 'split' }, { '↑↓', 'select' } }
local state

local function define_highlights()
  icons.define_highlights()
  for name, link in pairs({
    TomoriPickerHint = 'TomoriIconFaint',
    TomoriPickerKey = 'TomoriIconPlain',
    TomoriPickerCaret = 'TomoriIconCyan',
    TomoriPickerProject = 'TomoriIconPlain',
    TomoriPickerFailure = 'TomoriIconRed',
  }) do
    api.nvim_set_hl(0, name, { link = link, default = true })
  end
  -- No background here, because the selection lies behind the name.
  api.nvim_set_hl(0, 'TomoriPickerSelectedName', { fg = '#ffffff', ctermfg = 231, bold = true, default = true })
end

local function layout()
  local width = math.max(10, math.min(90, vim.o.columns - 4))
  local height = math.max(1, math.min(14, vim.o.lines - 8))
  local base = {
    relative = 'editor',
    width = width,
    col = math.max(0, math.floor((vim.o.columns - width - 2) / 2)),
    style = 'minimal',
    zindex = 60,
  }
  local title = {
    { ' Go to file ', 'TomoriPickerTitle' },
    { vim.fn.strtrans(vim.fs.basename(state.root)) .. ' ', 'TomoriPickerProject' },
  }
  local prompt = vim.tbl_extend('force', base, {
    row = 1,
    height = 1,
    -- The thick edge marks the input. A sign before the text would move the
    -- text away from the cells where the mouse places the cursor.
    border = { '╭', '─', '╮', '│', '', '', '', { '▌', 'TomoriPickerCaret' } },
    title = title,
  })
  local list = vim.tbl_extend('force', base, {
    row = 3,
    height = height,
    border = { '├', '─', '┤', '│', '╯', '─', '╰', '│' },
    focusable = false,
    -- Without this, mouse events reach the editor window below the list.
    mouse = true,
  })
  return prompt, list
end

local function footer()
  local source = state.source
  if source.error then
    return source.error
  end
  local text = ('%d of %d%s'):format(state.matched, #source.items, source.truncated and '+' or '')
  if not source.done or state.scanned < #source.items then
    return 'Scanning… ' .. text
  elseif #source.items == 0 then
    return 'No files'
  end
  return state.matched == 0 and 'No matching files' or text
end

---Return the footer with shortcuts on the left and the result count on the right.
local function footer_chunks(width)
  local status = ' ' .. footer() .. ' '
  if state.source.error then
    return { { status, 'TomoriPickerFailure' } }
  end
  local chunks, room = {}, width - api.nvim_strwidth(status) - 2
  for _, hint in ipairs(HINTS) do
    local key, action = ' ' .. hint[1], ' ' .. hint[2] .. ' '
    local cells = api.nvim_strwidth(key .. action)
    if cells > room then
      break
    end
    room = room - cells
    vim.list_extend(chunks, { { key, 'TomoriPickerKey' }, { action, 'TomoriPickerHint' } })
  end
  chunks[#chunks + 1] = { ('─'):rep(math.max(0, room + 2)), 'TomoriPickerBorder' }
  chunks[#chunks + 1] = { status, 'TomoriPickerTitle' }
  return chunks
end

---Say why the list has no rows. The buffer itself stays empty.
local function mark_empty()
  local source = state.source
  local message, detail
  if source.error then
    message, detail = 'Files could not be listed', source.error
  elseif not source.done or state.scanned < #source.items then
    message = 'Looking for files…'
  elseif state.query == '' then
    message, detail = 'No files in this project', 'Create one with :TomoriExplorer'
  else
    message, detail = 'No matching files', 'Try fewer letters or part of the folder name'
  end
  api.nvim_buf_set_extmark(state.list_buf, namespace, 0, 0, {
    virt_text = { { '   ' .. message, 'TomoriPickerKey' } },
    virt_text_pos = 'overlay',
    virt_lines = detail and { { { '   ' .. vim.fn.strtrans(detail), 'TomoriPickerHint' } } } or nil,
  })
end

---Show what to type while the prompt is empty.
local function mark_prompt()
  api.nvim_buf_clear_namespace(state.prompt_buf, prompt_namespace, 0, -1)
  if api.nvim_buf_get_lines(state.prompt_buf, 0, 1, false)[1] == '' then
    api.nvim_buf_set_extmark(state.prompt_buf, prompt_namespace, 0, 0, {
      virt_text = { { 'Search files by name', 'TomoriPickerHint' } },
      virt_text_pos = 'overlay',
    })
  end
end

local function select(index)
  local count = #state.shown
  if count == 0 then
    return
  end
  state.index = (index - 1) % count + 1
  api.nvim_win_set_cursor(state.list_win, { state.index, 0 })
  api.nvim_buf_set_extmark(state.list_buf, selection_namespace, state.index - 1, 0, {
    id = 1,
    end_col = state.name_ends[state.index],
    hl_group = 'TomoriPickerSelectedName',
    priority = 150,
    virt_text = { { '▌', 'TomoriPickerCaret' } },
    virt_text_win_col = 0,
    hl_mode = 'combine',
  })
end

---Select a displayed result for the user and keep it selected as results arrive.
local function choose(index)
  -- After a query change, the rows are outdated until the next render.
  if state.shown_query == state.query then
    select(index)
    state.selected_path = state.shown[state.index]
  end
end

local function render()
  local lines, marks, shown, name_ends = {}, {}, {}, {}
  local width = api.nvim_win_get_width(state.list_win)
  for row, item in ipairs(state.results) do
    shown[row] = item.path
    -- Replacing one byte with one byte keeps highlight offsets valid.
    local path = item.path:gsub('%c', '?')
    local split = path:match('^.*()/') or 0
    local name, dir = path:sub(split + 1), path:sub(1, math.max(0, split - 1))
    lines[row] = ' ' .. name .. '  ' .. dir
    name_ends[row] = #name + 1
    marks[#marks + 1] = { row - 1, #name + 3, #lines[row], 'TomoriPickerPath', 100 }
    for _, position in ipairs(item.positions or {}) do
      local from = vim.str_byteindex(path, 'utf-32', position, false)
      local to = vim.str_byteindex(path, 'utf-32', position + 1, false)
      local shift = from >= split and 1 - split or #name + 3
      if from ~= split - 1 then
        marks[#marks + 1] = { row - 1, from + shift, to + shift, 'TomoriPickerMatch', 200 }
      end
    end
  end

  vim.bo[state.list_buf].modifiable = true
  state.shown, state.shown_query = shown, state.query
  state.name_ends = name_ends
  api.nvim_buf_set_lines(state.list_buf, 0, -1, false, lines)
  vim.bo[state.list_buf].modifiable = false
  api.nvim_buf_clear_namespace(state.list_buf, namespace, 0, -1)
  api.nvim_buf_clear_namespace(state.list_buf, selection_namespace, 0, -1)
  for _, mark in ipairs(marks) do
    api.nvim_buf_set_extmark(state.list_buf, namespace, mark[1], mark[2], {
      end_col = mark[3],
      hl_group = mark[4],
      priority = mark[5],
    })
  end
  for row, line in ipairs(lines) do
    -- Inline text leaves the line itself and its byte offsets unchanged.
    local glyph, group = icons.file(vim.fs.basename(shown[row]))
    api.nvim_buf_set_extmark(state.list_buf, namespace, row - 1, 0, {
      virt_text = { { '  ' }, { glyph, group } },
      virt_text_pos = 'inline',
      hl_mode = 'combine',
    })
    if state.recent[shown[row]] and api.nvim_strwidth(line) + 10 <= width then
      api.nvim_buf_set_extmark(state.list_buf, namespace, row - 1, 0, {
        virt_text = { { 'open ', 'TomoriPickerHint' } },
        virt_text_pos = 'right_align',
        hl_mode = 'combine',
      })
    end
  end
  if #lines == 0 then
    mark_empty()
  end

  vim.wo[state.list_win].cursorline = #lines > 0
  local index = 1
  if state.selected_path then
    for row, item in ipairs(state.results) do
      if item.path == state.selected_path then
        index = row
      end
    end
  end
  state.index = 1
  select(index)
  local _, list = layout()
  list.footer = footer_chunks(list.width)
  list.footer_pos = state.source.error and 'right' or 'left'
  api.nvim_win_set_config(state.list_win, list)
end

---Order equal scores by length, then by name, so results stay stable.
local function better(a, b)
  if a.score ~= b.score then
    return a.score > b.score
  elseif #a.path ~= #b.path then
    return #a.path < #b.path
  end
  return a.path < b.path
end

---Match the next batch of files against the current query.
local function scan_batch()
  local items = state.source.items
  local last = math.min(#items, state.scanned + BATCH)
  if state.query == '' then
    for index = state.scanned + 1, last do
      if #state.results >= MAX_RESULTS then
        break
      elseif not state.recent[items[index]] then
        table.insert(state.results, { path = items[index] })
      end
    end
    state.matched = last
  else
    local batch = vim.list_slice(items, state.scanned + 1, last)
    local found = vim.fn.matchfuzzypos(batch, state.query)
    for index = 1, math.min(#found[1], MAX_RESULTS) do
      table.insert(state.results, {
        path = found[1][index],
        positions = found[2][index],
        score = found[3][index],
      })
    end
    table.sort(state.results, better)
    for index = #state.results, MAX_RESULTS + 1, -1 do
      state.results[index] = nil
    end
    state.matched = state.matched + #found[1]
  end
  state.scanned = last
end

local function pump()
  local session = state
  if not session or session.pumping then
    return
  end
  session.pumping = true
  vim.defer_fn(function()
    session.pumping = false
    if state ~= session then
      return
    end
    scan_batch()
    if state.scanned < #state.source.items then
      pump()
      -- Intermediate results appear a few times per second at most.
      local now = vim.uv.now()
      if now - state.rendered_at < 100 then
        return
      end
    end
    state.rendered_at = vim.uv.now()
    render()
  end, 5)
end

---Show open project files first while the query is empty.
local function seed_recent()
  local buffers = vim.fn.getbufinfo({ buflisted = 1 })
  table.sort(buffers, function(a, b)
    return a.lastused > b.lastused
  end)
  for _, info in ipairs(buffers) do
    local real = info.name ~= '' and vim.uv.fs_realpath(info.name)
    local path = real and vim.fs.relpath(state.root, real)
    if path and path ~= '.' and not state.recent[path] and #state.results < MAX_RESULTS then
      state.recent[path] = true
      table.insert(state.results, { path = path })
    end
  end
end

local function prompt_text()
  return vim.trim(api.nvim_buf_get_lines(state.prompt_buf, 0, 1, false)[1] or '')
end

---Restart matching when the prompt changed. Returns true after a change.
local function sync_query()
  local query = prompt_text()
  if query == state.query then
    return false
  end
  state.query = query
  state.scanned, state.matched = 0, 0
  state.results, state.recent = {}, {}
  state.selected_path = nil
  if query == '' then
    seed_recent()
  end
  return true
end

function M.close()
  local session = state
  if not session then
    return
  end
  state = nil
  session.source.stop()
  api.nvim_del_augroup_by_id(session.group)
  if api.nvim_get_current_win() == session.prompt_win and api.nvim_win_is_valid(session.origin) then
    api.nvim_set_current_win(session.origin)
  end
  for _, win in ipairs({ session.prompt_win, session.list_win }) do
    if api.nvim_win_is_valid(win) then
      api.nvim_win_close(win, true)
    end
  end
end

local function open_path(relative, vertical)
  local path = state.root:gsub('/$', '') .. '/' .. relative
  M.close()
  window.focus_editor()
  if vertical then
    vim.cmd.vsplit()
  end
  local ok, err = pcall(vim.cmd.edit, { args = { path }, magic = { file = false, bar = false } })
  if not ok then
    window.warn('cannot open file: ' .. tostring(err))
  end
end

---Open the selected file, optionally in a vertical split.
function M.accept(vertical)
  if not state then
    return
  end
  -- Enter can arrive before the text change event, so finish matching first.
  sync_query()
  while state.scanned < #state.source.items do
    scan_batch()
  end
  render()
  local item = state.results[state.index]
  if not item then
    vim.cmd('startinsert!')
    return
  end
  open_path(item.path, vertical)
end

---Open the file whose click was just completed.
function M.accept_click()
  if state and state.clicked then
    open_path(state.clicked)
  end
end

---Return the popup window under the pointer and the text row inside it, if any.
local function pointer()
  local position = vim.fn.getmousepos()
  local win = position.winid
  if win ~= state.list_win and win ~= state.prompt_win then
    return nil, nil, position
  end
  -- The border takes one cell above and one to the left of the text.
  local row, column = position.winrow - 1, position.wincol - 1
  local inside = row >= 1
    and row <= api.nvim_win_get_height(win)
    and column >= 1
    and column <= api.nvim_win_get_width(win)
  return win, inside and row or nil, position
end

---Mouse handlers return true to suppress the default action of the event.
local mouse = {}

---Suppress presses on the popup, except where they place the prompt cursor.
function mouse.press()
  local win, row = pointer()
  state.press = nil
  state.suppressed = win ~= nil and not (win == state.prompt_win and row)
  state.dragging = not state.suppressed
  return state.suppressed
end

function mouse.press_left()
  if not mouse.press() then
    return false
  end
  local win, row, position = pointer()
  if win == state.list_win and row and prompt_text() == state.shown_query then
    local index = vim.fn.line('w0', win) + row - 1
    if state.shown[index] then
      -- Context lines would scroll the pressed row away from the pointer.
      api.nvim_set_option_value('scrolloff', 0, { scope = 'local', win = win })
      choose(index)
      state.press = {
        path = state.shown[index],
        query = state.query,
        row = row,
        column = position.screencol,
      }
    end
  end
  return true
end

---Cancel the click when the pointer leaves the pressed row.
function mouse.drag()
  local press = state.press
  if press then
    local win, row, position = pointer()
    -- Queued events all report the latest pointer position. A first drag without
    -- movement therefore means that the press happened somewhere else.
    press.moved = press.moved or position.screencol ~= press.column
    if win ~= state.list_win or row ~= press.row or not press.moved then
      state.press = nil
    end
  end
  return not state.dragging
end

---Open the pressed file when nothing changed since the press.
function mouse.release()
  local press, suppressed = state.press, state.suppressed
  state.press, state.suppressed, state.dragging = nil, nil, nil
  if press then
    local win, row = pointer()
    if win == state.list_win and row == press.row and prompt_text() == press.query then
      state.clicked = press.path
      -- As with Enter, insert mode must end before the prompt closes.
      local escape = api.nvim_get_mode().mode == 'n' and '' or '<Esc>'
      local command = "<Cmd>lua require('tomori.navigation.picker').accept_click()<CR>"
      api.nvim_feedkeys(vim.keycode(escape .. command), 'in', false)
    end
  end
  return suppressed
end

---Move the selection by one result without wrapping around at the ends.
local function wheel(offset)
  return function()
    if not pointer() then
      return false
    end
    state.press = nil
    local index = state.index + offset
    if state.shown[index] then
      choose(index)
    end
    return true
  end
end

local function set_mouse(buf)
  local function map(lhs, handler)
    vim.keymap.set({ 'i', 'n', 'v' }, lhs, function()
      if state and not handler() then
        api.nvim_feedkeys(vim.keycode(lhs), 'in', false)
      end
    end, { buffer = buf })
  end

  -- Quick successive clicks arrive as separate multi-click events.
  for _, prefix in ipairs({ '', '2-', '3-', '4-', 'S-', 'C-', 'M-' }) do
    local plain = prefix == '' or prefix:find('%d') ~= nil
    for _, button in ipairs({ 'Left', 'Middle', 'Right' }) do
      local press = plain and button == 'Left' and mouse.press_left or mouse.press
      map('<' .. prefix .. button .. 'Mouse>', press)
      map('<' .. prefix .. button .. 'Drag>', mouse.drag)
      map('<' .. prefix .. button .. 'Release>', mouse.release)
    end
  end
  for _, prefix in ipairs({ '', 'S-', 'C-', 'M-' }) do
    map('<' .. prefix .. 'ScrollWheelDown>', wheel(1))
    map('<' .. prefix .. 'ScrollWheelUp>', wheel(-1))
    -- Sideways scrolling would hide the start of the file names.
    map('<' .. prefix .. 'ScrollWheelLeft>', pointer)
    map('<' .. prefix .. 'ScrollWheelRight>', pointer)
  end
end

local function set_keys(buf)
  local actions = {
    ['<CR>'] = 'accept()',
    ['<C-v>'] = 'accept(true)',
    ['<Esc>'] = 'close()',
    ['<C-c>'] = 'close()',
  }
  for lhs, call in pairs(actions) do
    local command = "<Cmd>lua require('tomori.navigation.picker')." .. call .. '<CR>'
    vim.keymap.set('n', lhs, command, { buffer = buf })
    -- Leaving insert mode inside the prompt preserves the file cursor column.
    vim.keymap.set('i', lhs, '<Esc>' .. command, { buffer = buf })
  end

  local function move(offset)
    return function()
      state.press = nil
      -- Restore the context lines that a mouse press turned off.
      api.nvim_set_option_value('scrolloff', -1, { scope = 'local', win = state.list_win })
      choose(state.index + offset)
    end
  end
  for lhs, offset in pairs({ ['<Down>'] = 1, ['<C-n>'] = 1, ['<Up>'] = -1, ['<C-p>'] = -1 }) do
    vim.keymap.set({ 'i', 'n' }, lhs, move(offset), { buffer = buf })
  end
end

---@param root string
function M.open(root)
  if state then
    return
  end
  if vim.fn.getcmdwintype() ~= '' then
    window.warn('close the command-line window before opening files')
    return
  end

  state = {
    root = root,
    origin = api.nvim_get_current_win(),
    prompt_buf = api.nvim_create_buf(false, true),
    list_buf = api.nvim_create_buf(false, true),
    group = api.nvim_create_augroup('tomori.picker', { clear = true }),
    results = {},
    recent = {},
    shown = {},
    index = 1,
    scanned = 0,
    matched = 0,
    rendered_at = 0,
  }
  local session = state
  define_highlights()
  local prompt, list = layout()
  for _, buf in ipairs({ state.prompt_buf, state.list_buf }) do
    vim.bo[buf].bufhidden = 'wipe'
  end
  vim.bo[state.prompt_buf].filetype = 'tomori-prompt'
  state.list_win = api.nvim_open_win(state.list_buf, false, list)
  state.prompt_win = api.nvim_open_win(state.prompt_buf, true, prompt)
  local colors = 'FloatBorder:TomoriPickerBorder,FloatTitle:TomoriPickerTitle,FloatFooter:TomoriPickerTitle'
  vim.wo[state.list_win].winhighlight = 'NormalFloat:TomoriPicker,CursorLine:TomoriPickerSelection,' .. colors
  vim.wo[state.prompt_win].winhighlight = 'NormalFloat:TomoriPickerInput,' .. colors
  vim.wo[state.list_win].wrap = false
  vim.wo[state.prompt_win].wrap = false
  set_keys(state.prompt_buf)
  set_mouse(state.prompt_buf)

  local function on(event, callback, opts)
    opts = vim.tbl_extend('force', { group = state.group, callback = callback }, opts or {})
    api.nvim_create_autocmd(event, opts)
  end
  on({ 'TextChanged', 'TextChangedI' }, function()
    if state then
      mark_prompt()
    end
    if state and sync_query() then
      pump()
    end
  end, { buffer = state.prompt_buf })
  on('WinLeave', function()
    vim.schedule(function()
      if state == session then
        if api.nvim_get_mode().mode:sub(1, 1) == 'i' then
          vim.cmd.stopinsert()
        end
        M.close()
      end
    end)
  end, { buffer = state.prompt_buf })
  on('VimResized', function()
    local new_prompt = layout()
    state.press = nil
    api.nvim_win_set_config(state.prompt_win, new_prompt)
    render()
  end)

  -- The source can report from a fast context, where most APIs are unavailable.
  local notified = false
  state.source = { items = {}, done = false, stop = function() end }
  sync_query()
  mark_prompt()
  state.source = require('tomori.navigation.source').start(root, function()
    if not notified then
      notified = true
      vim.schedule(function()
        notified = false
        if state == session then
          pump()
        end
      end)
    end
  end)
  render()
  vim.cmd.startinsert()
end

return M
