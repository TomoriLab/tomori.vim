-- The Source Control workspace: changed files on the left and the selected change on
-- the right. A narrow terminal shows one of the two at a time.
local M = {}

local annotate = require('tomori.git.diff').annotate
local repository = require('tomori.git.repository')
local window = require('tomori.core.window')
local api = vim.api

local WIDE = 76
local PREVIEW_DELAY = 40
local MAX_HIGHLIGHTED = 20000
local SECTIONS = {
  { 'conflicts', 'Merge Conflicts' },
  { 'staged', 'Staged Changes' },
  { 'changes', 'Changes' },
  { 'untracked', 'Untracked' },
}
local STATUS_GROUPS = {
  A = 'TomoriGitAdded', U = 'TomoriGitAdded', C = 'TomoriGitAdded',
  D = 'TomoriGitDeleted',
  M = 'TomoriGitChanged', T = 'TomoriGitChanged',
  R = 'TomoriGitRenamed',
}
local WINHIGHLIGHT = table.concat({
  'NormalFloat:TomoriGit', 'FloatBorder:TomoriGitBorder', 'FloatTitle:TomoriGitTitle',
  'FloatFooter:TomoriGitFooter', 'CursorLine:TomoriSelection', 'WinBar:TomoriGitBar', 'WinBarNC:TomoriGitBar',
  'EndOfBuffer:TomoriGit',
}, ',')

local namespace = api.nvim_create_namespace('tomori.git')

---The open workspace, or nil.
local state

local function width(text)
  return vim.fn.strdisplaywidth(text)
end

local function shorten(text, limit)
  if width(text) <= limit then
    return text
  elseif limit < 1 then
    return ''
  end
  local available = limit - width('…')
  if available < 0 then
    return ''
  end
  local count = math.min(vim.fn.strchars(text, true), available)
  while count > 0 and width(vim.fn.strcharpart(text, 0, count, true)) > available do
    count = count - 1
  end
  return vim.fn.strcharpart(text, 0, count, true) .. '…'
end

local function define_highlights()
  local function color(name)
    return api.nvim_get_hl(0, { name = name, link = false })
  end
  local surface = color('NormalFloat')
  local function define(name, foreground, background, extra)
    local fg, bg = color(foreground), background or {}
    api.nvim_set_hl(0, name, vim.tbl_extend('force', {
      fg = fg.fg, ctermfg = fg.ctermfg, bg = bg.bg, ctermbg = bg.ctermbg,
    }, extra or {}))
  end
  local raised = color('TomoriRaised')
  define('TomoriGit', 'NormalFloat', surface)
  define('TomoriGitBorder', 'TomoriRule', surface)
  define('TomoriGitTitle', 'TomoriAccent', surface, { bold = true })
  define('TomoriGitFooter', 'TomoriMuted', surface)
  define('TomoriGitBar', 'TomoriMuted', surface)
  define('TomoriGitBranch', 'TomoriAccent', surface, { bold = true })
  define('TomoriGitButton', 'TomoriAccent', raised)
  define('TomoriGitNotice', 'TomoriAmber', surface)
  define('TomoriGitAdded', 'TomoriSuccess')
  define('TomoriGitChanged', 'TomoriAmber')
  define('TomoriGitDeleted', 'DiagnosticError')
  define('TomoriGitRenamed', 'TomoriAccent')
  define('TomoriGitMeta', 'TomoriMuted')
  define('TomoriGitNumber', 'LineNr')
  define('TomoriGitHunk', 'TomoriAccent', raised)
  if vim.g.colors_name then
    for name, target in pairs({ AddLine = 'DiffAdd', DeleteLine = 'DiffDelete', ConflictLine = 'DiffText' }) do
      api.nvim_set_hl(0, 'TomoriGit' .. name, { link = target })
    end
  else
    api.nvim_set_hl(0, 'TomoriGitAddLine', { bg = '#173a35', ctermbg = 22 })
    api.nvim_set_hl(0, 'TomoriGitDeleteLine', { bg = '#432631', ctermbg = 52 })
    api.nvim_set_hl(0, 'TomoriGitConflictLine', { bg = '#4a3626', ctermbg = 58, bold = true })
  end
end

local function visible(win)
  return win ~= nil and api.nvim_win_is_valid(win)
end

local function set_lines(buf, lines)
  vim.bo[buf].modifiable = true
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  api.nvim_buf_clear_namespace(buf, namespace, 0, -1)
end

local function mark(buf, line, from, to, group)
  if to > from then
    api.nvim_buf_set_extmark(buf, namespace, line - 1, from, { end_col = to, hl_group = group })
  end
end

local function key_of(entry)
  return entry and entry.section .. '\0' .. entry.path
end

---Return the selected entry. The diff pane acts on the entry it shows.
local function current()
  if state.pane == 'diff' and state.shown then
    return state.shown
  end
  local row = state.rows[state.line]
  return row and row.entry
end

-- Title bars ---------------------------------------------------------------------

local actions
local BUTTONS = { 'back', 'refresh', 'toggle', 'open', 'close' }
local IDS = {}
for id, name in ipairs(BUTTONS) do
  IDS[name] = id
end

local function button(name, text)
  return { text = text, markup = ('%%%d@v:lua.TomoriGitClick@%%#TomoriGitButton#%s%%X%%#TomoriGitBar#'):format(
    IDS[name], text
  ) }
end

---Lay out a left text and as many buttons as fit. The first buttons matter most.
local function bar(columns, group, text, buttons)
  local shown, used = {}, 0
  for _, item in ipairs(buttons) do
    if used + width(item.text) + 1 <= columns - 4 then
      used = used + width(item.text) + 1
      shown[#shown + 1] = item.markup
    end
  end
  text = shorten(vim.fn.strtrans(text), columns - used - 2):gsub('%%', '%%%%')
  return ('%%#%s# %s%%#TomoriGitBar#%%='):format(group, text) .. table.concat(shown, ' ')
end

local function set_bar(win, value)
  -- The bar takes one of the text rows, so a tiny window goes without it.
  value = api.nvim_win_get_height(win) >= 3 and value or ''
  if vim.wo[win].winbar ~= value then
    api.nvim_set_option_value('winbar', value, { win = win, scope = 'local' })
  end
end

local function update_bars()
  local wide = state.wide
  if visible(state.list_win) then
    local columns = api.nvim_win_get_width(state.list_win)
    local text, group = 'Reading changes…', 'TomoriGitBar'
    local snapshot = state.snapshot
    if snapshot then
      text, group = (columns >= 28 and 'Branch: ' or '') .. snapshot.branch, 'TomoriGitBranch'
      if snapshot.unborn then
        text = text .. ' (no commits)'
      end
      if tonumber(snapshot.ahead or 0) > 0 then
        text = text .. ' ↑' .. snapshot.ahead
      end
      if tonumber(snapshot.behind or 0) > 0 then
        text = text .. ' ↓' .. snapshot.behind
      end
    elseif state.problem then
      text = 'No repository'
    end
    local buttons = { button('refresh', wide and ' Refresh ' or ' ↻ ') }
    if not wide then
      table.insert(buttons, 1, button('close', ' × '))
      buttons = { buttons[2], buttons[1] }
    end
    set_bar(state.list_win, bar(columns, group, text, buttons))
  end
  if visible(state.diff_win) then
    local entry = state.shown
    local buttons = {}
    if not wide then
      buttons[1] = button('back', ' ‹ Back ')
    end
    if entry and entry.section ~= 'conflicts' then
      buttons[#buttons + 1] = button('toggle', entry.section == 'staged' and ' − Unstage ' or ' + Stage ')
    end
    if entry then
      buttons[#buttons + 1] = button('open', ' Open File ')
    end
    buttons[#buttons + 1] = button('close', ' × ')
    set_bar(state.diff_win, bar(api.nvim_win_get_width(state.diff_win), 'TomoriGitBar',
      entry and entry.path or 'No file selected', buttons))
    local kind = entry and ({
      conflicts = 'Conflict', staged = 'Staged Diff', changes = 'Working Tree Diff', untracked = 'Untracked File',
    })[entry.section] or 'Diff'
    api.nvim_win_set_config(state.diff_win, { title = ' ' .. kind .. ' ', title_pos = 'left' })
  end
end

local function notice(text)
  if not state then
    return
  end
  state.notice = text
  for _, name in ipairs({ 'list', 'diff' }) do
    local win = state[name .. '_win']
    if visible(win) then
      local space = api.nvim_win_get_width(win) - 2
      local hint = ''
      for _, candidate in ipairs(name == 'list' and {
        'Enter diff  o open  s stage  u unstage  q close', 'Enter diff  s/u stage  q close', 'Enter diff  q close', 'q close',
      } or {
        'o open  s stage  u unstage  r refresh  Tab files  q close', 'o open  Esc files  q close', 'q close',
      }) do
        if width(candidate) <= space then
          hint = candidate
          break
        end
      end
      -- Messages belong to the pane that has the focus.
      local message = text and name == state.pane
      local footer = message and shorten(vim.fn.strtrans(text), space) or hint
      api.nvim_win_set_config(win, {
        footer = footer == '' and '' or {
          { ' ' .. footer .. ' ', message and 'TomoriGitNotice' or 'TomoriGitFooter' },
        },
        footer_pos = 'left',
      })
    end
  end
end

-- Diff pane ----------------------------------------------------------------------

function M.number()
  local row = state and state.numbers[vim.v.lnum]
  if not row or vim.v.virtnum ~= 0 then
    return (' '):rep(state and state.digits * 2 + 2 or 0)
  end
  local pattern = '%' .. state.digits .. 's'
  return pattern:format(row.old or '') .. ' ' .. pattern:format(row.new or '') .. ' '
end

local function show_change(change, problem)
  local lines, highlighted = nil, false
  if change and change.lines then
    lines, highlighted = change.lines, true
  else
    lines = { '', '  ' .. vim.fn.strtrans(problem or change and change.note or '') }
  end
  state.numbers = highlighted and annotate(lines) or {}
  local largest = 0
  for _, row in ipairs(state.numbers) do
    largest = math.max(largest, row.old or 0, row.new or 0)
  end
  state.digits = math.max(3, #tostring(largest))
  if highlighted and change.truncated then
    lines = vim.list_extend(vim.list_slice(lines), { '… The rest of this change is too large to show.' })
    state.numbers[#lines] = { highlight = 'TomoriGitMeta' }
  end
  set_lines(state.diff_buf, lines)
  for index, row in ipairs(state.numbers) do
    if index > MAX_HIGHLIGHTED then
      break
    elseif row.highlight then
      local whole = row.highlight:match('Line$') or row.highlight == 'TomoriGitHunk'
      if whole then
        api.nvim_buf_set_extmark(state.diff_buf, namespace, index - 1, 0, { line_hl_group = row.highlight })
      else
        mark(state.diff_buf, index, 0, #lines[index], row.highlight)
      end
    end
  end
  if visible(state.diff_win) then
    local numbers = highlighted and api.nvim_win_get_width(state.diff_win) >= 40
    vim.wo[state.diff_win].statuscolumn = numbers
        and "%#TomoriGitNumber#%{v:lua.require'tomori.git.view'.number()}" or ''
  end
end

---Show the change of an entry. The view keeps its position when only the content is new.
local function preview(entry)
  if state.diff_task then
    state.diff_task.cancel()
    state.diff_task = nil
  end
  local session = state
  local same = key_of(entry) == key_of(state.shown)
  state.shown = entry
  update_bars()
  if not visible(state.diff_win) then
    return
  end
  if not entry then
    show_change({ note = state.snapshot and state.snapshot.total == 0 and 'There are no local changes.'
      or 'Select a file to see its changes.' })
    return
  end
  if not same then
    show_change({ note = 'Reading the change…' })
  end
  state.diff_task = repository.diff(state.snapshot, entry, function(change, problem)
    if state ~= session then
      return
    end
    state.diff_task = nil
    local win = state.diff_win
    local view = same and visible(win) and api.nvim_win_call(win, vim.fn.winsaveview)
    show_change(change, problem)
    if visible(win) then
      api.nvim_win_call(win, function()
        if view then
          vim.fn.winrestview(view)
        else
          vim.fn.winrestview({ lnum = 1, col = 0, topline = 1, leftcol = 0 })
        end
      end)
    end
  end)
end

local function preview_soon()
  local session = state
  state.ticket = (state.ticket or 0) + 1
  local ticket = state.ticket
  vim.defer_fn(function()
    if state == session and state.ticket == ticket and visible(state.diff_win) then
      local row = state.rows[state.line]
      if key_of(row and row.entry) ~= key_of(state.shown) then
        preview(row and row.entry)
      end
    end
  end, PREVIEW_DELAY)
end

-- Changes list -------------------------------------------------------------------

local function item_line(entry, columns)
  local icons = require('tomori.navigation.icons')
  local plain = entry.path:gsub('/$', '')
  local name = plain:match('[^/]+$') or plain
  local glyph, glyph_group = icons.file(name)
  local folder = entry.original and '← ' .. entry.original or plain:match('^(.*)/[^/]+$') or ''
  local status = entry.status
  local space = columns - 4 - width(glyph) - width(status) - 2
  local shown = shorten(vim.fn.strtrans(name) .. (plain ~= entry.path and '/' or ''), space)
  local marks = { { 3, 3 + #glyph, glyph_group } }
  local text = '   ' .. glyph .. ' ' .. shown
  local left = space - width(shown) - 2
  if folder ~= '' and left >= 4 then
    folder = shorten(vim.fn.strtrans(folder), left)
    marks[#marks + 1] = { #text + 2, #text + 2 + #folder, 'TomoriMuted' }
    text = text .. '  ' .. folder
  end
  text = text .. (' '):rep(math.max(1, columns - width(text) - width(status) - 1))
  local group = entry.section == 'conflicts' and 'TomoriGitDeleted' or STATUS_GROUPS[status] or 'TomoriMuted'
  marks[#marks + 1] = { #text, #text + #status, group }
  return text .. status, marks
end

---Select a line of the list without loading its change.
local function select_line(line)
  state.line = math.max(1, math.min(line, api.nvim_buf_line_count(state.list_buf)))
  if visible(state.list_win) then
    api.nvim_win_set_cursor(state.list_win, { state.line, 0 })
  end
end

local function render_list()
  local columns = visible(state.list_win) and api.nvim_win_get_width(state.list_win) or 40
  local lines, marks, rows = {}, {}, {}
  local function add(text, row, ranges)
    lines[#lines + 1] = text
    rows[#lines], marks[#lines] = row or {}, ranges or {}
  end
  local snapshot = state.snapshot
  if state.problem then
    add('')
    -- Terminal control characters in a message must not reach the screen.
    for _, part in ipairs(vim.split(state.problem, '\n', { plain = true })) do
      local text = vim.fn.strtrans(part)
      repeat
        local piece = vim.fn.strcharpart(text, 0, math.max(1, columns - 3))
        while width(piece) > math.max(2, columns - 3) do
          piece = vim.fn.strcharpart(piece, 0, vim.fn.strchars(piece) - 1)
        end
        add('  ' .. piece)
        text = text:sub(#piece + 1)
      until text == ''
    end
    add('')
    add('  Press r to try again.', nil, { { 0, 23, 'TomoriMuted' } })
  elseif not snapshot then
    add('')
    add('  Reading changes…', nil, { { 0, #'  Reading changes…', 'TomoriMuted' } })
  else
    local label = shorten(' ' .. vim.fn.strtrans(vim.fs.basename(snapshot.root)), columns - 1)
    add(label, nil, { { 0, #label, 'TomoriStrong' } })
    if snapshot.total == 0 then
      add('')
      add('  No local changes', nil, { { 0, 18, 'TomoriMuted' } })
    end
    for _, section in ipairs(SECTIONS) do
      local id, title = section[1], section[2]
      local entries = snapshot.entries[id]
      if #entries > 0 then
        local folded = state.folded[id]
        local count = tostring(#entries)
        local head = shorten((folded and ' ▸ ' or ' ▾ ') .. title, columns - #count - 2)
        local text = head .. (' '):rep(math.max(1, columns - width(head) - #count - 1)) .. count
        add(text, { section = id }, {
          { 0, #head, id == 'conflicts' and 'TomoriGitDeleted' or 'TomoriStrong' },
          { #text - #count, #text, 'TomoriAccent' },
        })
        for _, entry in ipairs(folded and {} or entries) do
          local line, ranges = item_line(entry, columns)
          add(line, { entry = entry }, ranges)
        end
      end
    end
    if snapshot.truncated then
      local text = shorten(('  Only the first %d changes are shown.'):format(snapshot.total), columns - 1)
      add(text, nil, { { 0, #text, 'TomoriGitNotice' } })
    end
  end
  state.rows = rows
  set_lines(state.list_buf, lines)
  for line, ranges in ipairs(marks) do
    for _, range in ipairs(ranges) do
      mark(state.list_buf, line, range[1], range[2], range[3])
    end
  end
  if visible(state.list_win) then
    api.nvim_win_set_config(state.list_win, {
      title = snapshot and (' Source Control  %d '):format(snapshot.total) or ' Source Control ',
      title_pos = 'left',
    })
  end
  select_line(state.line)
end

local function line_of(key)
  for line, row in ipairs(state.rows) do
    if key and key_of(row.entry) == key then
      return line
    end
  end
end

local function first_entry()
  for line, row in ipairs(state.rows) do
    if row.entry then
      return line
    end
  end
end

-- Windows ------------------------------------------------------------------------

local function close(keep_focus)
  if not state then
    return
  end
  local old = state
  state = nil
  pcall(api.nvim_del_augroup_by_id, old.group)
  for _, task in pairs({ old.status_task, old.diff_task }) do
    task.cancel()
  end
  if not keep_focus and api.nvim_win_is_valid(old.origin) then
    api.nvim_set_current_win(old.origin)
  end
  for _, win in pairs({ old.list_win, old.diff_win }) do
    if api.nvim_win_is_valid(win) then
      api.nvim_win_close(win, true)
    end
  end
  for _, buf in ipairs({ old.list_buf, old.diff_buf }) do
    if api.nvim_buf_is_valid(buf) then
      api.nvim_buf_delete(buf, { force = true })
    end
  end
end

local function geometry()
  local top = (vim.o.showtabline == 2 or vim.o.showtabline == 1 and vim.fn.tabpagenr('$') > 1) and 1 or 0
  local status = vim.o.laststatus > 0 and 1 or 0
  local base = {
    relative = 'editor',
    row = top,
    height = math.max(1, vim.o.lines - top - status - vim.o.cmdheight - 2),
    style = 'minimal',
    border = 'rounded',
    zindex = 40,
  }
  local wide = vim.o.columns >= WIDE
  local list_width = wide and math.max(28, math.min(48, math.floor(vim.o.columns * 0.34)))
    or math.max(1, vim.o.columns - 2)
  local list = vim.tbl_extend('force', base, { col = 0, width = list_width })
  local diff = vim.tbl_extend('force', base, {
    col = wide and list_width + 2 or 0,
    width = wide and vim.o.columns - list_width - 4 or list_width,
  })
  return wide, { list = list, diff = diff }
end

---Create, move or hide the panes for the current screen size and focus.
local function arrange()
  local wide, configs = geometry()
  state.wide, state.arranging = wide, true
  for _, name in ipairs({ 'list', 'diff' }) do
    local key = name .. '_win'
    if wide or state.pane == name then
      if visible(state[key]) then
        api.nvim_win_set_config(state[key], configs[name])
      else
        local win = api.nvim_open_win(state[name .. '_buf'], false, configs[name])
        state[key] = win
        for option, value in pairs({
          winhighlight = WINHIGHLIGHT, wrap = false, cursorline = name == 'list', scrolloff = 0,
          sidescrolloff = 0, winfixbuf = true, list = false, spell = false, foldenable = false,
        }) do
          api.nvim_set_option_value(option, value, { win = win, scope = 'local' })
        end
      end
    end
  end
  api.nvim_set_current_win(state[state.pane .. '_win'])
  for _, name in ipairs({ 'list', 'diff' }) do
    local key = name .. '_win'
    if not (wide or state.pane == name) and state[key] then
      if visible(state[key]) then
        api.nvim_win_close(state[key], true)
      end
      state[key] = nil
    end
  end
  state.arranging = false
  render_list()
  update_bars()
  notice(state.notice)
end

local function focus(pane)
  if state.pane == pane and visible(state[pane .. '_win']) then
    api.nvim_set_current_win(state[pane .. '_win'])
    return
  end
  state.pane = pane
  if state.wide then
    api.nvim_set_current_win(state[pane .. '_win'])
    notice(nil)
  else
    state.notice = nil
    arrange()
    if pane == 'diff' then
      local row = state.rows[state.line]
      preview(row and row.entry)
    end
  end
end

-- Actions ------------------------------------------------------------------------

---@param target { key: string?, line: integer? }? What to select once the list is current.
local function refresh(target)
  if state.busy then
    return
  end
  if state.status_task then
    state.status_task.cancel()
  end
  local session = state
  local selected = state.rows[state.line]
  local key = target and target.key or key_of(selected and selected.entry)
  local shown = state.pane == 'diff' and key_of(state.shown)
  state.status_task = repository.status(state.directory, function(snapshot, problem)
    if state ~= session then
      return
    end
    state.status_task = nil
    state.snapshot, state.problem = snapshot, problem
    -- The selection may have moved while Git was running.
    if not target then
      local row = state.rows[state.line]
      key = key_of(row and row.entry) or key
    end
    render_list()
    local line = line_of(shown) or line_of(key)
    if not line then
      local row = state.rows[state.line]
      line = row and row.entry and state.line or first_entry() or 1
    end
    select_line(line)
    update_bars()
    preview(state.rows[state.line].entry)
  end)
end

---Return the neighbor that is selected after an entry leaves its group.
local function successor(entry)
  local entries = state.snapshot.entries[entry.section]
  for index, candidate in ipairs(entries) do
    if candidate == entry then
      return key_of(entries[index + 1] or entries[index - 1])
    end
  end
end

local function change_index(operation, label)
  local entry = current()
  if state.busy then
    return
  elseif not entry then
    notice('Select a file first')
    return
  end
  local key = key_of(entry)
  if operation == 'unstage' and entry.section == 'staged' and entry.partial and state.confirming ~= key then
    -- The staged text differs from the file, so it exists nowhere else.
    state.confirming = key
    notice('The staged version differs from the file. Repeat to unstage it')
    return
  end
  state.confirming = nil
  state.busy = true
  notice(label .. '…')
  local session, next_key = state, successor(entry)
  repository[operation](state.snapshot, entry, function(ok, problem)
    if state ~= session then
      -- The view is closed, but a failure must not go unnoticed.
      if not ok then
        window.warn('Git: ' .. vim.fn.strtrans(problem))
      end
      return
    end
    state.busy = false
    notice(not ok and problem or nil)
    if not ok and #problem > 30 then
      window.warn('Git: ' .. vim.fn.strtrans(problem))
    end
    if ok and state.pane == 'diff' then
      -- Follow the file that is being read into its new group.
      state.shown = nil
      local section = operation == 'stage' and 'staged'
        or (entry.status == 'A' or entry.status == 'C' or entry.status == 'R') and 'untracked' or 'changes'
      next_key = section .. '\0' .. entry.path
    end
    refresh({ key = ok and next_key or key })
  end)
end

local function open_file()
  local entry = current()
  if not entry then
    notice('Select a file first')
    return
  end
  local path = state.snapshot.root .. '/' .. entry.path
  local stat = vim.uv.fs_stat(path)
  if not stat or stat.type ~= 'file' then
    notice(stat and 'This is not a regular file' or 'This file no longer exists')
    return
  end
  local target
  if state.pane == 'diff' and entry.section ~= 'staged' then
    -- Deleted lines have no place in the file, so the next remaining line is used.
    for line = api.nvim_win_get_cursor(state.diff_win)[1], #state.numbers do
      target = state.numbers[line].new
      if target then
        break
      end
    end
  end
  local origin = state.origin
  close()
  -- The start page gives way to a file. Other panels keep their window.
  local home = api.nvim_get_current_win() == origin and vim.bo.filetype == 'tomori-home' and not vim.wo.winfixbuf
  if not home then
    window.focus_editor()
  end
  local ok, message = pcall(function()
    local buf = vim.fn.bufadd(path)
    vim.bo[buf].buflisted = true
    if api.nvim_get_current_buf() ~= buf then
      vim.cmd("normal! m'")
      api.nvim_win_set_buf(0, buf)
    end
    if target then
      api.nvim_win_set_cursor(0, { math.min(target, api.nvim_buf_line_count(buf)), 0 })
      vim.cmd('normal! zz')
    end
  end)
  if not ok then
    window.warn('cannot open the file: ' .. vim.fn.strtrans(tostring(message)))
  end
end

---Show the diff of the selected file, or fold the selected group.
local function activate()
  if state.pane == 'diff' then
    return
  end
  local row = state.rows[state.line]
  if row and row.section then
    state.folded[row.section] = not state.folded[row.section] or nil
    render_list()
    preview_soon()
  elseif row and row.entry then
    focus('diff')
  end
end

actions = {
  back = function()
    if state.pane == 'diff' then
      focus('list')
    else
      close()
    end
  end,
  refresh = function()
    notice(nil)
    refresh()
  end,
  -- The button belongs to the displayed change, whichever pane has the focus.
  toggle = function()
    local entry = state.shown
    if entry and key_of(current()) ~= key_of(entry) then
      select_line(line_of(key_of(entry)) or state.line)
    end
    if entry and entry.section == 'staged' then
      change_index('unstage', 'Unstaging')
    else
      change_index('stage', 'Staging')
    end
  end,
  open = open_file,
  close = function()
    close()
  end,
}

function _G.TomoriGitClick(id, clicks, mouse_button)
  local name = BUTTONS[id]
  if mouse_button ~= 'l' or clicks > 1 or not name then
    return
  end
  -- The click is still being processed, so its window must not close yet.
  vim.schedule(function()
    if state then
      actions[name]()
    end
  end)
end

---Return the list line below the pointer, but not for the border, bar or empty rows.
local function list_line()
  local position = vim.fn.getmousepos()
  local win = state.list_win
  if visible(win) and position.winid == win and position.line > 0 then
    local first = vim.fn.screenpos(win, position.line, 1)
    local column = position.screencol - first.col
    if first.row == position.screenrow and column >= 0 and column < api.nvim_win_get_width(win) then
      return position.line
    end
  end
end

local function click(key, count)
  local line = list_line()
  if not line then
    api.nvim_feedkeys(vim.keycode(key), 'ni', false)
    return
  end
  if state.pane ~= 'list' then
    focus('list')
  end
  -- The second click of a pair must still be on the row that the first one chose.
  local same = state.line == line
  select_line(line)
  local row = state.rows[line]
  if count == 2 and same and row.entry then
    open_file()
  elseif count == 1 and (row.section or row.entry and not state.wide) then
    activate()
  else
    preview_soon()
  end
end

local function set_keys(buf)
  local function map(lhs, action, description)
    vim.keymap.set('n', lhs, function()
      if state then
        action()
      end
    end, { buffer = buf, nowait = true, silent = true, desc = description })
  end
  map('q', actions.close, 'Close Source Control')
  map('<Esc>', actions.back, 'Go back to the files, or close')
  map('<CR>', activate, 'Show the diff')
  map('<Tab>', function()
    focus(state.pane == 'list' and 'diff' or 'list')
  end, 'Switch between the files and the diff')
  map('o', open_file, 'Open the file')
  map('r', actions.refresh, 'Refresh')
  map('s', function()
    change_index('stage', 'Staging')
  end, 'Stage the file')
  map('u', function()
    change_index('unstage', 'Unstaging')
  end, 'Unstage the file')
  for count = 1, 4 do
    local key = count == 1 and '<LeftMouse>' or ('<%d-LeftMouse>'):format(count)
    map(key, function()
      click(key, count)
    end, 'Select the file')
  end
end

local function watch()
  local session = state
  local function on(events, callback, options)
    api.nvim_create_autocmd(events, vim.tbl_extend('force', {
      group = state.group,
      callback = function(event)
        if state == session then
          callback(event)
        end
      end,
    }, options or {}))
  end
  on('CursorMoved', function()
    local line = api.nvim_win_get_cursor(0)[1]
    if line ~= state.line then
      state.line, state.confirming = line, nil
      if state.notice and not state.busy then
        notice(nil)
      end
      preview_soon()
    end
  end, { buffer = state.list_buf })
  on('WinClosed', function(event)
    local win = tonumber(event.match)
    if not state.arranging and (win == state.list_win or win == state.diff_win) then
      vim.schedule(function()
        if state == session then
          close()
        end
      end)
    end
  end)
  on('WinEnter', function()
    if state.arranging then
      return
    end
    vim.schedule(function()
      if state ~= session then
        return
      end
      local win = api.nvim_get_current_win()
      if win == state.list_win or win == state.diff_win then
        local pane = win == state.list_win and 'list' or 'diff'
        if pane ~= state.pane then
          state.pane = pane
          notice(nil)
        end
      elseif api.nvim_win_get_config(win).relative == '' then
        -- The workspace covers the editor, so it leaves with the focus.
        close(true)
      end
    end)
  end)
  on('VimResized', vim.schedule_wrap(function()
    if state == session then
      arrange()
      if visible(state.diff_win) then
        local row = state.rows[state.line]
        preview(state.shown or row and row.entry)
      end
    end
  end))
  on('ColorScheme', vim.schedule_wrap(define_highlights))
  on('FocusGained', function()
    refresh()
  end)
end

---Open the workspace for the project of the current file.
function M.open()
  if state then
    focus('list')
    refresh()
    return
  end
  local origin = api.nvim_get_current_win()
  if api.nvim_win_get_config(origin).relative ~= '' then
    window.warn('close the open dialog first')
    return
  end
  define_highlights()
  require('tomori.navigation.icons').define_highlights()
  state = {
    origin = origin,
    directory = require('tomori.core.project').root(),
    pane = 'list',
    line = 1,
    rows = {},
    numbers = {},
    digits = 3,
    folded = {},
    list_buf = api.nvim_create_buf(false, true),
    diff_buf = api.nvim_create_buf(false, true),
    group = api.nvim_create_augroup('tomori.git', { clear = true }),
  }
  for name, buf in pairs({ list = state.list_buf, diff = state.diff_buf }) do
    vim.bo[buf].filetype = 'tomori-git-' .. name
    vim.bo[buf].undolevels = -1
    vim.bo[buf].modifiable = false
    set_keys(buf)
  end
  arrange()
  watch()
  refresh()
end

return M
