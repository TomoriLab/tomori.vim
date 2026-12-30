-- The home page: a start screen that lives in an ordinary editor window and gives that
-- window back as soon as a file is wanted. Nothing here starts a job or writes to disk.
local M = {}

local api = vim.api
local art_space = api.nvim_create_namespace('tomori.home')
local selection_space = api.nvim_create_namespace('tomori.home.selection')

local FILETYPE = 'tomori-home'
local MAX_WIDTH = 88
local MAX_RECENT = 7
-- Checking a file can be slow on a network drive, so the search gives up early.
local MAX_CHECKS = 40
local TWO_COLUMNS = 64
local COLUMN_GAP = 4

-- 'leave' marks tools that act on the editor window and must not find the home page there.
local ACTIONS = {
  { key = 'n', label = 'New file', run = 'blank' },
  { key = 'f', label = 'Find files', hint = 'Ctrl P', command = 'TomoriFiles', leave = true },
  { key = 'o', label = 'Open path…', hint = ':edit', run = 'prompt' },
  { key = 'e', label = 'Explorer', hint = 'Space e', command = 'TomoriExplorer', leave = true },
  { key = 'p', label = 'Commands', hint = 'F1', command = 'TomoriPalette' },
  { key = 't', label = 'Terminal', hint = 'Space t t', command = 'TomoriTerminal' },
  { key = 's', label = 'Settings', hint = 'Space ,', command = 'Settings' },
}

local WORDMARK = {
  { '.##..', '#####', '.##..', '.##..', '.##..', '..###' },
  { '......', '.####.', '##..##', '##..##', '##..##', '.####.' },
  { '........', '#######.', '##.##.##', '##.##.##', '##.##.##', '##.##.##' },
  { '......', '.####.', '##..##', '##..##', '##..##', '.####.' },
  { '.....', '##.##', '###..', '##...', '##...', '##...' },
  { '##', '..', '##', '##', '##', '##' },
}

---@class TomoriHome
---@field buf integer
---@field group integer
---@field origin integer? Buffer shown before, if there was one worth returning to.
---@field view table?
---@field known table<integer, boolean> File windows that existed beside the home page.
---@field recent string[]
---@field items table[]
---@field index integer
---@field size string?

---@type table<integer, TomoriHome>
local pages = {}

local function width_of(text)
  return api.nvim_strwidth(text)
end

---Shorten text to a display width. Paths keep their end, names their beginning.
local function fit(text, limit, keep_end)
  if width_of(text) <= limit then
    return text
  elseif limit < 1 then
    return ''
  end
  local count = vim.fn.strchars(text)
  local size = math.min(count, limit)
  while size > 0 do
    local part = vim.fn.strcharpart(text, keep_end and count - size or 0, size)
    if width_of(part) < limit then
      return keep_end and '…' .. part or part .. '…'
    end
    size = size - 1
  end
  return '…'
end

-- Colors ---------------------------------------------------------------------------

local pairs_defined, palette_index = {}, {}
local LEVELS = { 0, 95, 135, 175, 215, 255 }

---Return the closest color of the 256-color palette, for terminals without true color.
local function indexed(color)
  local known = palette_index[color]
  if known then
    return known
  end
  local parts, cube, distance = {}, 0, 0
  for position, shift in ipairs({ 16, 8, 0 }) do
    local value = bit.band(bit.rshift(color, shift), 255)
    local best = 1
    for level = 2, #LEVELS do
      if math.abs(LEVELS[level] - value) < math.abs(LEVELS[best] - value) then
        best = level
      end
    end
    parts[position] = value
    cube = cube * 6 + best - 1
    distance = distance + (LEVELS[best] - value) ^ 2
  end
  local gray = math.max(0, math.min(23, math.floor(((parts[1] + parts[2] + parts[3]) / 3 - 3) / 10)))
  local level, gray_distance = 8 + gray * 10, 0
  for _, value in ipairs(parts) do
    gray_distance = gray_distance + (level - value) ^ 2
  end
  palette_index[color] = gray_distance < distance and 232 + gray or 16 + cube
  return palette_index[color]
end

local function paint(fg, bg)
  local name = ('TomoriHome%06x%s'):format(fg, bg and ('%06x'):format(bg) or '')
  if not pairs_defined[name] then
    pairs_defined[name] = true
    api.nvim_set_hl(0, name, {
      fg = fg,
      bg = bg,
      ctermfg = indexed(fg),
      ctermbg = bg and indexed(bg) or nil,
    })
  end
  return name
end

---Use a workbench group when the active interface defines it.
local function style(name, fallback)
  return next(api.nvim_get_hl(0, { name = name })) and name or fallback
end

-- Data -----------------------------------------------------------------------------

local version
local function release()
  if not version then
    local source = debug.getinfo(1, 'S').source:sub(2)
    local ok, lines = pcall(vim.fn.readfile, vim.fs.joinpath(vim.fs.dirname(source), '..', 'VERSION'), '', 1)
    version = ok and vim.fn.strtrans(vim.trim(lines[1] or '')) or ''
  end
  return version
end

---Collect files used in this session and those remembered by Neovim itself.
local function recent_files()
  local names = {}
  local buffers = vim.fn.getbufinfo({ buflisted = 1 })
  table.sort(buffers, function(a, b)
    return a.lastused > b.lastused
  end)
  for _, info in ipairs(buffers) do
    if vim.bo[info.bufnr].buftype == '' and info.name ~= '' then
      names[#names + 1] = info.name
    end
  end
  vim.list_extend(names, vim.v.oldfiles)

  local found, seen, checks = {}, {}, 0
  for _, name in ipairs(names) do
    if #found == MAX_RECENT or checks == MAX_CHECKS then
      break
    end
    local path = vim.fs.normalize(vim.fn.fnamemodify(name, ':p'), { expand_env = false })
    -- Commit messages and other files inside .git are not documents.
    if not seen[path] and not name:match('^%a[%w+.-]+://') and not path:find('/.git/', 1, true) then
      seen[path] = true
      checks = checks + 1
      local stat = vim.uv.fs_stat(path)
      if stat and stat.type == 'file' then
        found[#found + 1] = path
      end
    end
  end
  return found
end

-- Drawing --------------------------------------------------------------------------

---A canvas line is built from left to right, so columns never depend on byte counts.
local function new_line()
  return { text = '', width = 0, marks = {} }
end

local function put(line, column, text, group)
  if column > line.width then
    line.text = line.text .. (' '):rep(column - line.width)
    line.width = column
  end
  local from = #line.text
  line.text = line.text .. text
  line.width = line.width + width_of(text)
  local last = line.marks[#line.marks]
  if group and last and last[3] == group and last[2] == from then
    last[2] = #line.text
  elseif group and text ~= '' then
    line.marks[#line.marks + 1] = { from, #line.text, group }
  end
  return from
end

---Draw rows of pixels, two for each line of text.
local function put_pixels(lines, column, pixels, width)
  for y = 1, #pixels, 2 do
    local line, upper, lower = new_line(), pixels[y], pixels[y + 1] or {}
    for x = 1, width do
      local top, bottom = upper[x], lower[x]
      if top and bottom then
        put(line, column + x - 1, '▀', paint(top, bottom))
      elseif top or bottom then
        put(line, column + x - 1, top and '▀' or '▄', paint(top or bottom))
      end
    end
    lines[#lines + 1] = line
  end
end

local function wordmark()
  local mix = require('tomori.ui.landscape').mix
  local pixels, total = {}, -2
  for _, letter in ipairs(WORDMARK) do
    total = total + #letter[1] + 2
  end
  for y = 1, 6 do
    pixels[y] = {}
    local x = 0
    for _, letter in ipairs(WORDMARK) do
      for column = 1, #letter[y] do
        if letter[y]:sub(column, column) == '#' then
          local share = (x + column - 1) / (total - 1)
          pixels[y][x + column] = share < 0.55 and mix(0x74c9ff, 0xc6a6fc, share / 0.55)
            or mix(0xc6a6fc, 0xffb183, (share - 0.55) / 0.45)
        end
      end
      x = x + #letter[y] + 2
    end
  end
  return pixels, total
end

---Tell whether an attached interface can show the shades of the picture.
local function has_colors()
  if vim.o.termguicolors then
    return true
  end
  for _, ui in ipairs(api.nvim_list_uis()) do
    if ui.rgb or (ui.term_colors or 0) >= 256 then
      return true
    end
  end
  return false
end

local function available_actions()
  return vim.tbl_filter(function(action)
    return not action.command or vim.fn.exists(':' .. action.command) == 2
  end, ACTIONS)
end

---Decide what fits. The list always stays; decoration takes only the space left over.
local function plan(page, width, height)
  local actions = available_actions()
  local layout = { width = math.min(MAX_WIDTH, math.max(1, width - (width > 44 and 4 or 2))) }
  layout.two = layout.width >= TWO_COLUMNS
  local recent = vim.list_slice(page.recent, 1, MAX_RECENT)
  if layout.two then
    if #recent == 0 then
      local half = math.ceil(#actions / 2)
      layout.left, layout.right = vim.list_slice(actions, 1, half), vim.list_slice(actions, half + 1)
    else
      layout.left, layout.right = actions, recent
      layout.recent = true
    end
    layout.rows = math.max(#layout.left, #layout.right)
  else
    layout.left, layout.right, layout.rows = actions, {}, #actions
    -- Narrow pages append recent files only when a useful number fits.
    local room = height - #actions - 5
    if room >= 3 and #recent > 0 then
      layout.below = vim.list_slice(recent, 1, room)
      layout.rows = layout.rows + 2 + #layout.below
    end
  end

  local free = height - layout.rows - 1
  local function take(rows)
    if free >= rows then
      free = free - rows
      return true
    end
    return false
  end
  layout.brand_gap = take(1)
  layout.heading = take(1)
  layout.large = layout.width >= 42 and take(2)
  if layout.width >= 34 and free >= 6 and has_colors() then
    -- Keep the coastal skyline wide on narrow pages.
    layout.art = math.min(free - 1, 18, math.max(6, math.floor(layout.width * 0.3)))
    free = free - layout.art - 1
  end
  layout.footer = layout.width >= 44 and take(2)
  layout.top = math.floor(math.max(0, free) / 2)
  layout.margin = math.floor((width - layout.width) / 2)
  return layout
end

local function entry_parts(entry, index)
  if type(entry) == 'table' then
    return entry.key, entry.label, entry.hint
  end
  local folder = vim.fn.fnamemodify(vim.fs.dirname(entry), ':~')
  return tostring(index), vim.fn.strtrans(vim.fs.basename(entry)), vim.fn.strtrans(folder), true
end

local function put_entry(page, lines, row, entry, index, column, width, side)
  local line = lines[row]
  local key, label, hint, is_file = entry_parts(entry, index)
  local from = put(line, column, ' ')
  put(line, line.width, ' ' .. key .. ' ', style('TomoriRaised', 'PmenuSbar'))
  put(line, line.width, '  ')
  local room = column + width - 1 - line.width
  label = fit(label, room)
  put(line, line.width, label, style('TomoriStrong', 'Normal'))
  room = room - width_of(label) - 2
  if hint and is_file and room >= 6 then
    put(line, line.width + 2, fit(hint, room, true), style('TomoriMuted', 'Comment'))
  elseif hint and not is_file and room >= width_of(hint) then
    put(line, column + width - 1 - width_of(hint), hint, style('TomoriMuted', 'Comment'))
  end
  put(line, column + width, '')
  page.items[#page.items + 1] = { entry = entry, line = row, from = from, to = #line.text, side = side }
end

local function put_brand(page, lines, layout)
  local strong, muted = style('TomoriStrong', 'Title'), style('TomoriMuted', 'Comment')
  local right = layout.margin + layout.width
  local root = require('tomori.core.project').root(page.buf)
  local facts = {
    { vim.fn.strtrans(vim.fs.basename(root)), strong },
    { vim.fn.strtrans(vim.fn.fnamemodify(root, ':~')), muted, true },
    { release() ~= '' and 'Version ' .. release() or '', muted },
  }
  if not layout.large then
    local line = new_line()
    put(line, layout.margin, fit('tomori', layout.width), style('TomoriAccent', 'Title'))
    if right - line.width - 2 >= width_of(release()) then
      put(line, line.width + 2, release(), muted)
    end
    local room = right - line.width - 3
    if room >= 8 then
      local name = fit(facts[1][1], room)
      put(line, right - width_of(name), name, strong)
    end
    lines[#lines + 1] = line
    return
  end
  local first = #lines
  local pixels, width = wordmark()
  put_pixels(lines, layout.margin, pixels, width)
  local room = layout.width - width - 4
  if room >= 12 then
    for index, fact in ipairs(facts) do
      local text = fit(fact[1], room, fact[3])
      put(lines[first + index], right - width_of(text), text, fact[2])
    end
  end
end

local function put_heading(line, column, width, text)
  put(line, column, text, style('TomoriAccent', 'Title'))
  local rule = width - width_of(text) - 1
  put(line, line.width + 1, ('─'):rep(math.max(0, rule)), style('TomoriRule', 'WinSeparator'))
end

---Highlight the selected entry and keep the cursor on its key.
local function select(page, index)
  page.index = math.max(1, math.min(#page.items, index))
  local item = page.items[page.index]
  api.nvim_buf_clear_namespace(page.buf, selection_space, 0, -1)
  if not item then
    return
  end
  api.nvim_buf_set_extmark(page.buf, selection_space, item.line - 1, item.from, {
    end_col = item.to,
    hl_group = style('TomoriSelection', 'PmenuSel'),
    -- Extmarks default to 4096, and the selection covers the colors of the entry.
    priority = 5000,
  })
  for _, win in ipairs(vim.fn.win_findbuf(page.buf)) do
    api.nvim_win_set_cursor(win, { item.line, item.from + 2 })
  end
end

local function render(page)
  local win = vim.fn.win_findbuf(page.buf)[1]
  if not win then
    return
  end
  local info = vim.fn.getwininfo(win)[1]
  local width, height = math.max(1, info.width - info.textoff), info.height
  page.size = width .. 'x' .. height
  local layout = plan(page, width, height)
  local lines = {}
  local function blank()
    lines[#lines + 1] = new_line()
  end

  page.items = {}
  for _ = 1, layout.top do
    blank()
  end
  if layout.art then
    local pixels = require('tomori.ui.landscape').pixels(layout.width, layout.art)
    put_pixels(lines, layout.margin, pixels, layout.width)
    blank()
  end
  put_brand(page, lines, layout)
  if layout.brand_gap then
    blank()
  end

  local left, right_width = layout.width, 0
  if layout.two then
    left = layout.recent and math.floor((layout.width - COLUMN_GAP) * 0.44)
      or math.floor((layout.width - COLUMN_GAP) / 2)
    right_width = layout.width - COLUMN_GAP - left
  end
  local right = layout.margin + left + COLUMN_GAP
  if layout.heading then
    local line = new_line()
    put_heading(line, layout.margin, layout.recent and left or layout.width, 'Start')
    if layout.recent then
      put_heading(line, right, right_width, 'Recent')
    end
    lines[#lines + 1] = line
  end
  local first = #lines
  for row = 1, math.max(#layout.left, #layout.right) do
    lines[first + row] = new_line()
    if layout.left[row] then
      put_entry(page, lines, first + row, layout.left[row], row, layout.margin, left, 1)
    end
    if layout.right[row] then
      put_entry(page, lines, first + row, layout.right[row], row, right, right_width, 2)
    end
  end
  if layout.below then
    blank()
    blank()
    put_heading(lines[#lines], layout.margin, layout.width, 'Recent')
    for index, path in ipairs(layout.below) do
      blank()
      put_entry(page, lines, #lines, path, index, layout.margin, layout.width, 1)
    end
  end
  -- Keyboard order goes down each column.
  table.sort(page.items, function(a, b)
    if a.side ~= b.side then
      return a.side < b.side
    end
    return a.line < b.line
  end)
  if layout.footer then
    local text = '↑↓ Select    Enter Open    i Start typing    q Close'
    local line = new_line()
    put(line, layout.margin + math.floor((layout.width - width_of(text)) / 2), text, style('TomoriMuted', 'Comment'))
    blank()
    lines[#lines + 1] = line
  end

  vim.bo[page.buf].modifiable = true
  api.nvim_buf_set_lines(page.buf, 0, -1, false, vim.tbl_map(function(line)
    return line.text
  end, lines))
  vim.bo[page.buf].modifiable = false
  api.nvim_buf_clear_namespace(page.buf, art_space, 0, -1)
  for row, line in ipairs(lines) do
    for _, mark in ipairs(line.marks) do
      api.nvim_buf_set_extmark(page.buf, art_space, row - 1, mark[1], { end_col = mark[2], hl_group = mark[3] })
    end
  end
  select(page, page.index)
  api.nvim_win_call(win, function()
    if #lines <= height then
      vim.fn.winrestview({ topline = 1, leftcol = 0 })
    end
  end)
end

-- Leaving --------------------------------------------------------------------------

---Show an empty file in the current window, reusing an untouched one.
local function show_blank()
  vim.cmd('keepjumps keepalt enew')
end

---Give the current window back to the file it showed before, or to an empty one.
local function leave(page)
  local origin, view = page.origin, page.view
  if origin and api.nvim_buf_is_valid(origin) and vim.bo[origin].buflisted then
    vim.cmd(('keepjumps keepalt buffer %d'):format(origin))
    if view then
      vim.fn.winrestview(view)
    end
  else
    show_blank()
  end
end

local function report(message)
  -- Vim errors carry a source position that means nothing to the user.
  require('tomori.core.window').warn((tostring(message):gsub('^.-(E%d+:)', '%1')))
end

local function attempt(action, ...)
  local ok, message = pcall(action, ...)
  if not ok then
    report(message)
  end
  return ok
end

local function activate(page, entry)
  if type(entry) == 'string' then
    local stat = vim.uv.fs_stat(entry)
    if not stat or stat.type ~= 'file' then
      report('the file no longer exists: ' .. vim.fn.strtrans(entry))
      return
    end
    attempt(vim.cmd.edit, vim.fn.fnameescape(entry))
  elseif entry.run == 'blank' then
    attempt(show_blank)
  elseif entry.run == 'prompt' then
    -- Inserted before pending keys, so that fast typing lands behind the command.
    api.nvim_feedkeys(':edit ', 'in', false)
  elseif not entry.leave or attempt(leave, page) then
    attempt(vim.cmd, entry.command)
  end
end

local function is_editor(win)
  return api.nvim_win_get_config(win).relative == '' and vim.bo[api.nvim_win_get_buf(win)].buftype == ''
end

local function editors(tab)
  return vim.tbl_filter(is_editor, api.nvim_tabpage_list_wins(tab))
end

---Move a file that was opened beside the home page into the home window. Tools look for a
---file window and split when they find none; the page is a placeholder, not a neighbor.
local function absorb(page)
  local home = api.nvim_buf_is_valid(page.buf) and vim.fn.win_findbuf(page.buf)[1]
  if not home or vim.fn.getcmdwintype() ~= '' then
    return
  end
  local found = editors(api.nvim_win_get_tabpage(home))
  local win = found[1]
  if #found ~= 1 or page.known[win] then
    for _, other in ipairs(found) do
      page.known[other] = true
    end
    return
  end
  local buf, focused = api.nvim_win_get_buf(win), api.nvim_get_current_win() == win
  local view = api.nvim_win_call(win, vim.fn.winsaveview)
  api.nvim_win_set_buf(home, buf)
  api.nvim_win_call(home, function()
    vim.fn.winrestview(view)
  end)
  if focused then
    api.nvim_set_current_win(home)
  end
  api.nvim_win_close(win, false)
end

-- Window ---------------------------------------------------------------------------

local function set_window_options(win)
  for name, value in pairs({
    number = false,
    relativenumber = false,
    signcolumn = 'no',
    foldcolumn = '0',
    statuscolumn = '',
    cursorline = false,
    cursorcolumn = false,
    colorcolumn = '',
    list = false,
    wrap = false,
    spell = false,
    foldenable = false,
    diff = false,
    scrollbind = false,
    cursorbind = false,
  }) do
    -- Both indexes limit the value to this buffer, so later files keep their options.
    if vim.wo[win][name] ~= value then
      vim.wo[win][0][name] = value
    end
  end
end

---Return the entry nearest to a cursor position, preferring its column.
local function nearest(page, row, column)
  local best, best_distance = page.index, math.huge
  for index, item in ipairs(page.items) do
    local aside = (column < item.from or column >= item.to) and 0.5 or 0
    local distance = math.abs(item.line - row) + aside
    if distance < best_distance then
      best, best_distance = index, distance
    end
  end
  return best
end

local function set_keys(page)
  local function map(keys, action, description)
    for _, lhs in ipairs(keys) do
      vim.keymap.set('n', lhs, action, { buffer = page.buf, nowait = true, silent = true, desc = description })
    end
  end
  local function move(step)
    return function()
      select(page, (page.index - 1 + step) % #page.items + 1)
    end
  end
  local function aside(side)
    return function()
      local current = page.items[page.index]
      local best
      for index, item in ipairs(page.items) do
        local closer = not best or math.abs(item.line - current.line) < math.abs(page.items[best].line - current.line)
        if item.side == side and closer then
          best = index
        end
      end
      if best and current.side ~= side then
        select(page, best)
      end
    end
  end
  map({ 'j', '<Down>', '<Tab>', '<C-n>' }, move(1), 'Next entry')
  map({ 'k', '<Up>', '<S-Tab>' }, move(-1), 'Previous entry')
  map({ 'h', '<Left>' }, aside(1), 'Left column')
  map({ 'l', '<Right>' }, aside(2), 'Right column')
  map({ '<CR>', '<2-CR>' }, function()
    activate(page, page.items[page.index].entry)
  end, 'Open the selected entry')

  for _, action in ipairs(ACTIONS) do
    local function run()
      if not action.command or vim.fn.exists(':' .. action.command) == 2 then
        activate(page, action)
      end
    end
    map({ action.key }, run, action.label)
    -- The usual shortcuts must also leave the page first.
    if action.command == 'TomoriFiles' then
      map({ '<C-p>', '<leader><space>' }, run, action.label)
    elseif action.command == 'TomoriExplorer' then
      map({ '<leader>e' }, run, action.label)
    end
  end
  for index = 1, MAX_RECENT do
    map({ tostring(index) }, function()
      if page.recent[index] then
        activate(page, page.recent[index])
      end
    end, 'Open recent file ' .. index)
  end
  map({ 'i', 'I', 'a', 'A' }, function()
    if attempt(show_blank) then
      vim.cmd.startinsert()
    end
  end, 'Start typing in a new file')
  map({ 'q' }, function()
    attempt(leave, page)
  end, 'Close the home page')
  map({ '<Esc>' }, function()
    -- Right after startup there is nothing to return to, and Esc is often pressed by habit.
    if page.origin then
      attempt(leave, page)
    end
  end, 'Return to the previous file')
end

---Tell whether the pointer is on the page itself. For the tab line, the status line and
---separators, getmousepos() reports an adjacent window, which may be this one.
local function on_page()
  local position = vim.fn.getmousepos()
  local info = position.winid ~= 0 and vim.fn.getwininfo(position.winid)[1]
  if not info or position.winid ~= api.nvim_get_current_win() then
    return false
  end
  local row = position.screenrow - info.winrow - info.winbar
  local column = position.screencol - info.wincol
  return row >= 0 and row < info.height and column >= 0 and column < info.width
end

---Leave clicks that start outside the page to Neovim, including their drag and release.
local function pass_outside_clicks(buf)
  local outside = false
  for _, map in ipairs(api.nvim_buf_get_keymap(buf, 'n')) do
    local event = map.lhs:match('Left(%a+)>$') or map.lhs:match('ScrollWheel')
    if event and map.callback then
      vim.keymap.set('n', map.lhs, function()
        local pass = outside
        if event == 'Mouse' then
          outside = not on_page()
          pass = outside
        elseif event == 'ScrollWheel' then
          pass = not on_page()
        end
        if pass then
          api.nvim_feedkeys(vim.keycode(map.lhs), 'ni', false)
        else
          map.callback()
        end
      end, { buffer = buf, silent = true, desc = 'Mouse' })
    end
  end
end

local function set_mouse(page)
  require('tomori.ui.mouse').attach(page.buf, {
    hit = function(line, column)
      for index, item in ipairs(page.items) do
        if item.line == line and column > item.from and column <= item.to then
          return { id = index, from = item.from + 1, to = item.to }
        end
      end
    end,
    press = function(target)
      select(page, target.id)
      local entry = page.items[target.id].entry
      return function()
        activate(page, entry)
      end
    end,
    wheel = function(step)
      select(page, page.index + step)
    end,
  })
  pass_outside_clicks(page.buf)
end

local function watch(page)
  local function on(events, callback, options)
    options = vim.tbl_extend('force', { group = page.group, callback = callback }, options or {})
    api.nvim_create_autocmd(events, options)
  end
  local function refresh(force)
    if not api.nvim_buf_is_valid(page.buf) then
      return
    end
    local win = vim.fn.win_findbuf(page.buf)[1]
    if win then
      local info = vim.fn.getwininfo(win)[1]
      if force or page.size ~= math.max(1, info.width - info.textoff) .. 'x' .. info.height then
        render(page)
      end
    end
  end

  on({ 'WinResized', 'VimResized' }, function()
    refresh(false)
  end)
  -- Another color scheme clears every group, including those of the picture.
  on('ColorScheme', vim.schedule_wrap(function()
    pairs_defined = {}
    refresh(true)
  end))
  on('DirChanged', vim.schedule_wrap(function()
    refresh(true)
  end))
  on('BufWinEnter', function()
    set_window_options(api.nvim_get_current_win())
  end, { buffer = page.buf })
  on('CursorMoved', function()
    local cursor = api.nvim_win_get_cursor(0)
    local item = page.items[page.index]
    if item and (cursor[1] ~= item.line or cursor[2] ~= item.from + 2) then
      select(page, nearest(page, cursor[1], cursor[2]))
    end
  end, { buffer = page.buf })

  local pending = false
  on({ 'WinNew', 'BufWinEnter' }, function()
    if not pending then
      pending = true
      vim.schedule(function()
        pending = false
        absorb(page)
      end)
    end
  end)
  on('BufWipeout', function()
    pages[page.buf] = nil
    -- An autocommand group cannot be removed while one of its commands runs.
    vim.schedule(function()
      pcall(api.nvim_del_augroup_by_id, page.group)
    end)
  end, { buffer = page.buf })
end

---Replace the buffer of the current window with a new home page.
local function show()
  local win, origin = api.nvim_get_current_win(), api.nvim_get_current_buf()
  local named = api.nvim_buf_get_name(origin) ~= ''
  local root = named and require('tomori.core.project').root(origin)
  local recent = recent_files()
  local buf = api.nvim_create_buf(false, true)
  local page = {
    buf = buf,
    group = api.nvim_create_augroup('tomori.home.' .. buf, { clear = true }),
    origin = origin,
    view = vim.fn.winsaveview(),
    known = {},
    recent = recent,
    items = {},
    index = 1,
  }
  for _, other in ipairs(editors(0)) do
    page.known[other] = other ~= win
  end
  vim.bo[buf].bufhidden = 'wipe'
  vim.bo[buf].undolevels = -1
  vim.bo[buf].modifiable = false
  if root then
    vim.b[buf].tomori_root = root
  end

  local ok, message = pcall(vim.cmd, ('keepjumps keepalt buffer %d'):format(buf))
  if not ok then
    api.nvim_del_augroup_by_id(page.group)
    if api.nvim_buf_is_valid(buf) then
      api.nvim_buf_delete(buf, { force = true })
    end
    report(message)
    return nil
  end
  pages[buf] = page
  set_window_options(win)
  vim.bo[buf].filetype = FILETYPE
  set_keys(page)
  set_mouse(page)
  watch(page)
  render(page)
  return page
end

---Tell whether a buffer is the unnamed, untouched one that Neovim starts with.
local function untouched(buf)
  local options = vim.bo[buf]
  return api.nvim_buf_get_name(buf) == ''
    and options.buftype == ''
    and options.filetype == ''
    and options.modifiable
    and not options.modified
    and not options.readonly
    and api.nvim_buf_line_count(buf) == 1
    and api.nvim_buf_get_lines(buf, 0, 1, false)[1] == ''
end

---Drop an untouched buffer, so that no "Untitled" file remains behind the page.
local function discard(page)
  local origin = page.origin
  if untouched(origin) and #vim.fn.win_findbuf(origin) == 0 then
    page.origin = nil
    api.nvim_buf_delete(origin, {})
  end
end

---Show the home page in an editor window, or focus it if this tab page has one.
function M.open()
  if vim.fn.getcmdwintype() ~= '' then
    report('close the command-line window before opening the home page')
    return
  end
  for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
    if pages[api.nvim_win_get_buf(win)] then
      api.nvim_set_current_win(win)
      return
    end
  end
  require('tomori.core.window').focus_editor()
  local page = show()
  if page then
    discard(page)
  end
end

-- Arguments that only select configuration or transport. The value is the number of
-- following words they consume. Everything else asks for specific startup behavior.
local NEUTRAL = {
  ['--embed'] = 0,
  ['--clean'] = 0,
  ['-n'] = 0,
  ['-u'] = 1,
  ['-i'] = 1,
  ['--cmd'] = 1,
  ['--listen'] = 1,
  ['--startuptime'] = 1,
}

local function plain_arguments()
  local index = 2
  while vim.v.argv[index] do
    local words = NEUTRAL[vim.v.argv[index]]
    if not words then
      return false
    end
    index = index + 1 + words
  end
  return true
end

---Show the home page at startup, but only when nothing else was requested or prepared.
function M.startup()
  if #api.nvim_list_uis() == 0 or vim.fn.argc(-1) > 0 or not plain_arguments() then
    return
  end
  local buffers = vim.fn.getbufinfo({ buflisted = 1 })
  if
    vim.v.this_session ~= ''
    or api.nvim_get_mode().mode ~= 'n'
    or #api.nvim_list_wins() ~= 1
    or #buffers > 1
    or not untouched(api.nvim_get_current_buf())
  then
    return
  end
  local page = show()
  if page then
    discard(page)
  end
end

return M
