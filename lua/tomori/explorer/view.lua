local M = {}

local buffers = require('tomori.explorer.buffers')
local files = require('tomori.explorer.files')
local paths = require('tomori.explorer.paths')
local tree = require('tomori.explorer.tree')
local icons = require('tomori.navigation.icons')
local window = require('tomori.core.window')
local api = vim.api

-- Marks that follow buffer state are kept apart from those that belong to the
-- text, so that opening a file never touches the other rows.
local namespace = api.nvim_create_namespace('tomori.explorer')
local row_namespace = api.nvim_create_namespace('tomori.explorer.rows')
-- Icons and colors are added when a row first comes into view, so that a large
-- folder needs marks only for the rows that are looked at.
local paint_namespace = api.nvim_create_namespace('tomori.explorer.paint')

---Trees keyed by canonical project root, so each project keeps its expansion.
---@type table<string, TomoriExplorerTree>
local trees = {}
---@type TomoriExplorerTree
local current
---@type TomoriExplorerNode[]
local rows = {}
---Row number of each visible path.
---@type table<string, integer>
local line_of = {}
-- Appearance of each row in the buffer, used to replace only changed rows.
local shown_rows = {}
-- Whether each row in the buffer has its icon and colors.
---@type boolean[]
local painted = {}
-- Marks for the active file and for unsaved files, keyed by path.
local active_mark
local modified_marks = {}
local buffer
local show_hidden = true
local preferred_width
-- Entries trashed in this session, newest last.
local trashed = {}
-- Selection to restore at the next render.
local selected = ''
-- The last mouse press in the sidebar, until the button is released.
---@type { node: TomoriExplorerNode?, line: integer?, row: integer, view: table?, dragged: boolean? }?
local pressed
-- The title bar button that is held down, by name.
---@type string?
local held_tool

local HELP = {
  'Enter, l, click   Open file or toggle folder',
  'h                 Collapse or go to parent',
  's                 Open in a vertical split',
  'a / A             New file / new folder',
  'r, F2             Rename',
  'm                 Move within the project',
  'd, Delete         Move to trash',
  'u                 Restore the last trashed item',
  '.                 Show or hide dotfiles',
  'R                 Refresh',
  'W                 Collapse all folders',
  'q                 Close the explorer',
  '',
  '+  ⊞              Buttons: new file, new folder',
  '↻  ⊟              Buttons: refresh, collapse all',
  '?  ×              Buttons: these keys, close',
}
-- Width of the key column above, in cells.
local HELP_KEYS = 18

local function define_highlights()
  for name, link in pairs({
    TomoriExplorerRoot = 'TomoriPanelTitle',
    TomoriExplorerGuide = 'WinSeparator',
    TomoriExplorerFaint = 'TomoriPickerPath',
    TomoriExplorerModified = 'WarningMsg',
    TomoriExplorerError = 'ErrorMsg',
    TomoriExplorerTitle = 'TomoriPanelTitle',
    TomoriExplorerTool = 'TomoriIconPlain',
    TomoriExplorerToolHeld = 'TomoriPickerSelection',
    TomoriExplorerArrow = 'TomoriIconPlain',
    TomoriExplorerHidden = 'TomoriIconPlain',
    TomoriExplorerKey = 'TomoriIconCyan',
  }) do
    api.nvim_set_hl(0, name, { link = link, default = true })
  end
  icons.define_highlights()
  -- These have no background, which would hide the selection behind the text.
  api.nvim_set_hl(0, 'TomoriExplorerFolder', { fg = '#e3ebf6', ctermfg = 255, default = true })
  api.nvim_set_hl(0, 'TomoriExplorerActive', { fg = '#74c9ff', ctermfg = 117, bold = true, default = true })
  api.nvim_set_hl(0, 'TomoriExplorerActiveRow', { bg = '#141c29', ctermbg = 234, default = true })
end

---Return the sidebar window of a tab page.
local function sidebar(tab)
  if not buffer or not api.nvim_buf_is_valid(buffer) then
    return nil
  end
  for _, win in ipairs(api.nvim_tabpage_list_wins(tab or 0)) do
    if api.nvim_win_get_buf(win) == buffer then
      return win
    end
  end
end

local function sidebars()
  return buffer and api.nvim_buf_is_valid(buffer) and vim.fn.win_findbuf(buffer) or {}
end

local function node_under_cursor()
  local win = sidebar()
  return win and rows[api.nvim_win_get_cursor(win)[1]]
end

local function active_path()
  local current_win = api.nvim_get_current_win()
  local win = current_win == sidebar() and vim.fn.win_getid(vim.fn.winnr('#')) or current_win
  local buf = win ~= 0 and api.nvim_win_get_buf(win)
  local name = buf and vim.bo[buf].buftype == '' and api.nvim_buf_get_name(buf) or ''
  return vim.startswith(name, '/') and paths.below(current.root, paths.canonical(name)) or nil
end

---Update the marks that follow buffer state. Only changed marks are touched.
local function decorate()
  if #sidebars() == 0 then
    return
  end
  local active = active_path()
  if active == '' or not line_of[active] then
    active = nil
  end
  if active ~= (active_mark and active_mark.path) then
    if active_mark then
      api.nvim_buf_del_extmark(buffer, namespace, active_mark.id)
      active_mark = nil
    end
    if active then
      local line = line_of[active]
      local id = api.nvim_buf_set_extmark(buffer, namespace, line - 1, math.max(0, rows[line].depth - 1) * 2, {
        end_col = #shown_rows[line]:match('^[^\n]*'),
        hl_group = 'TomoriExplorerActive',
        line_hl_group = 'TomoriExplorerActiveRow',
      })
      active_mark = { path = active, id = id }
    end
  end

  -- A folder is marked when it contains unsaved files.
  local modified = {}
  for path in pairs(buffers.modified(current.root)) do
    modified[path] = true
    while path ~= '' do
      path = paths.parent(path)
      modified[path] = true
    end
  end
  for path, id in pairs(modified_marks) do
    if not modified[path] then
      api.nvim_buf_del_extmark(buffer, namespace, id)
      modified_marks[path] = nil
    end
  end
  for path in pairs(modified) do
    if line_of[path] and not modified_marks[path] then
      modified_marks[path] = api.nvim_buf_set_extmark(buffer, namespace, line_of[path] - 1, 0, {
        virt_text = { { '● ', 'TomoriExplorerModified' } },
        virt_text_pos = 'right_align',
      })
    end
  end
end

---Forget the marks that follow buffer state. The next decoration adds them.
local function clear_marks()
  api.nvim_buf_clear_namespace(buffer, namespace, 0, -1)
  active_mark, modified_marks = nil, {}
end

---Return the text of a row and an optional note shown behind it.
local function describe(node)
  local icon = '  '
  if node.kind == 'directory' then
    icon = current.expanded[node.path] and '▾ ' or '▸ '
  end
  local text = (' '):rep(math.max(0, node.depth - 1) * 2) .. ' ' .. icon .. paths.display(node.name)
  if node.target then
    return text, { ' → ' .. paths.display(node.target), 'TomoriExplorerFaint' }
  elseif current.errors[node.path] then
    return text, { ' ' .. paths.display(current.errors[node.path]), 'TomoriExplorerError' }
  end
  return text
end

---Add the marks that belong to the text of a row.
local function mark_row(line, node, note)
  local function mark(options)
    api.nvim_buf_set_extmark(buffer, row_namespace, line - 1, 0, options)
  end
  if node.depth == 0 then
    mark({ line_hl_group = 'TomoriExplorerRoot' })
  end
  for column = 1, (node.depth - 1) * 2, 2 do
    mark({ virt_text = { { '│', 'TomoriExplorerGuide' } }, virt_text_win_col = column })
  end
  if note then
    mark({ virt_text = { note }, virt_text_pos = 'eol' })
  end
end

---Add the icon and the colors of one row.
local function paint_row(line)
  local node, row = rows[line], line - 1
  if node.depth == 0 then
    return
  end
  local function paint(column, options)
    options.priority = 100
    api.nvim_buf_set_extmark(buffer, paint_namespace, row, column, options)
  end
  -- This follows the layout of describe(): indentation, a blank, then the icon.
  local column = (node.depth - 1) * 2 + 1
  local hidden = node.name:sub(1, 1) == '.'
  if node.kind == 'directory' then
    local name = column + #'▸ '
    paint(column, { end_col = name, hl_group = 'TomoriExplorerArrow' })
    local group = hidden and 'TomoriExplorerHidden' or 'TomoriExplorerFolder'
    paint(name, { end_row = row + 1, end_col = 0, hl_group = group })
    return
  end
  local glyph, group = icons.file(node.name)
  if node.target then
    glyph, group = '↗', 'TomoriIconLavender'
  end
  paint(column, { virt_text = { { glyph, group } }, virt_text_pos = 'overlay', hl_mode = 'combine' })
  if hidden then
    paint(column + 2, { end_row = row + 1, end_col = 0, hl_group = 'TomoriExplorerHidden' })
  end
end

---Paint the rows that came into view, and one page around them for scrolling.
local function paint_visible()
  for _, win in ipairs(sidebars()) do
    local top, height = vim.fn.line('w0', win), api.nvim_win_get_height(win)
    for line = math.max(1, top - height), math.min(#shown_rows, top + 2 * height) do
      if not painted[line] then
        painted[line] = true
        paint_row(line)
      end
    end
  end
end

---Explain a project without visible entries below its name.
local function mark_empty()
  local root = rows[1]
  if #rows ~= 1 or not current.expanded[root.path] or current.errors[root.path] then
    return
  end
  local function hint(key, text)
    return { { '   ' .. key, 'TomoriExplorerKey' }, { '  ' .. text, 'TomoriExplorerFaint' } }
  end
  local lines = {
    { { '', 'TomoriExplorerFaint' } },
    { { '   No files to show', 'TomoriExplorerFaint' } },
    { { '', 'TomoriExplorerFaint' } },
    hint('a', 'New file'),
    hint('A', 'New folder'),
  }
  if not show_hidden then
    lines[#lines + 1] = hint('.', 'Show dotfiles')
  end
  api.nvim_buf_set_extmark(buffer, namespace, 0, 0, { virt_lines = lines })
end

---Move the cursor of every sidebar to the selected entry.
local function place_cursor()
  -- A vanished entry passes the selection to its closest visible parent.
  while not line_of[selected] do
    selected = paths.parent(selected)
  end
  local line = line_of[selected]
  for _, win in ipairs(sidebars()) do
    local cursor = api.nvim_win_get_cursor(win)
    if cursor[1] ~= line or cursor[2] ~= 0 then
      api.nvim_win_set_cursor(win, { line, 0 })
    end
  end
end

---Show the current tree. Only the block of rows that differs is replaced.
local function render()
  if #sidebars() == 0 then
    return
  end
  rows, line_of = tree.rows(current, show_hidden), {}
  local texts, notes, appearance = {}, {}, {}
  for index, node in ipairs(rows) do
    line_of[node.path] = index
    local text, note = describe(node)
    texts[index], notes[index] = text, note
    -- Displayed names contain no control characters, so the parts stay distinct.
    appearance[index] = table.concat({ text, node.depth, note and note[2] or '', note and note[1] or '' }, '\n')
  end

  local old = shown_rows
  if api.nvim_buf_line_count(buffer) ~= #old then
    old = {}
  end
  local first, old_last, last = 1, #old, #rows
  while first <= old_last and first <= last and old[first] == appearance[first] do
    first = first + 1
  end
  while old_last >= first and last >= first and old[old_last] == appearance[last] do
    old_last, last = old_last - 1, last - 1
  end
  if first <= old_last or first <= last then
    clear_marks()
    -- An empty list of old rows still has one blank line in the buffer.
    local stop = #old == 0 and -1 or old_last
    api.nvim_buf_clear_namespace(buffer, row_namespace, first - 1, stop)
    api.nvim_buf_clear_namespace(buffer, paint_namespace, first - 1, stop)
    vim.bo[buffer].modifiable = true
    api.nvim_buf_set_lines(buffer, first - 1, stop, false, vim.list_slice(texts, first, last))
    vim.bo[buffer].modifiable = false
    for line = first, last do
      mark_row(line, rows[line], notes[line])
    end
    local kept = {}
    for line = 1, #rows do
      if line < first then
        kept[line] = painted[line]
      elseif line > last then
        kept[line] = painted[line - last + old_last]
      else
        kept[line] = false
      end
    end
    painted = kept
  else
    -- Equal text may belong to other paths, for example in another project.
    clear_marks()
  end
  shown_rows = appearance
  place_cursor()
  mark_empty()
  decorate()
  paint_visible()
end

---Run a change of the tree while the selection stays on the same entry.
local function update(change)
  local node = node_under_cursor()
  selected = node and node.path or selected
  change()
  render()
end

local function refresh()
  update(function()
    tree.refresh(current)
  end)
end

---Pick up changes made by other programs. Unchanged folders are not read again.
local function refresh_changed()
  if tree.refresh_changed(current) or #rows == 0 then
    update(function() end)
    return
  end
  local node = node_under_cursor()
  selected = node and node.path or selected
  place_cursor()
  decorate()
end

local function reveal(path)
  selected = tree.reveal(current, path, show_hidden)
  render()
end

local function report(err)
  window.warn(paths.display(tostring(err)))
end

---Open a regular file in an editing window.
local function open_file(node, vertical)
  local path = paths.absolute(current.root, node.path)
  local ok, err = paths.check_directory(current.root, paths.parent(node.path))
  local target = ok and vim.uv.fs_realpath(path)
  if not target then
    report(err or 'cannot open, the entry is missing or a broken link: ' .. node.path)
    return
  end
  if not paths.below(current.root, target) then
    report('this link leaves the project, open its target explicitly: ' .. target)
    return
  end
  -- Opening a pipe or device could block the editor.
  local stat = vim.uv.fs_stat(target)
  if not stat or stat.type ~= 'file' then
    report('not a regular file: ' .. node.path)
    return
  end

  local panel, count = sidebar(), #api.nvim_tabpage_list_wins(0)
  window.focus_editor()
  if panel and #api.nvim_tabpage_list_wins(0) > count then
    -- The new editing window was placed first, so the sidebar moves back left.
    api.nvim_win_set_config(panel, { win = -1, split = 'left', width = M.width() })
  end
  if vertical then
    vim.cmd.vsplit()
  end
  -- Neovim treats a link and its target as one file, so match by target.
  local open = buffers.find(target)
  if open then
    -- Switching never reloads, so unsaved text in the file is kept.
    vim.bo[open].buflisted = true
    ok, err = pcall(api.nvim_set_current_buf, open)
  else
    ok, err = pcall(vim.cmd.edit, { args = { path }, magic = { file = false, bar = false } })
  end
  if not ok then
    report('cannot open file: ' .. tostring(err))
  end
end

local function toggle_directory(node)
  update(function()
    tree.set_expanded(current, node.path, not current.expanded[node.path])
  end)
end

local function activate(node, vertical)
  if not node then
    return
  end
  if node.kind == 'directory' then
    toggle_directory(node)
  else
    open_file(node, vertical)
  end
end

function M.activate(vertical)
  activate(node_under_cursor(), vertical)
end

local function collapse()
  local node = node_under_cursor()
  if not node then
    return
  end
  if node.kind == 'directory' and current.expanded[node.path] then
    toggle_directory(node)
  else
    selected = paths.parent(node.path)
    place_cursor()
  end
end

---Return the entry whose text row is below the mouse pointer.
local function node_under_pointer(position)
  local win = sidebar()
  if not win or position.winid ~= win or position.wincol > api.nvim_win_get_width(win) then
    return nil
  end
  -- Clicks on the title or below the last entry also report a line.
  local info = vim.fn.getwininfo(win)[1]
  local line = info.topline + position.winrow - info.winbar - 1
  if position.winrow > info.winbar and position.line == line then
    return rows[line]
  end
end

---Remember the pressed entry together with what the user saw at that moment.
local function press()
  local position = vim.fn.getmousepos()
  local node = node_under_pointer(position)
  pressed = {
    node = node,
    line = node and line_of[node.path],
    row = position.screenrow,
    view = node and vim.fn.getwininfo(sidebar())[1],
  }
end

---Check that the pressed entry is still the one the user points at. Scrolling,
---resizing and changed rows end the click.
local function still_pressed(start)
  local position, win = vim.fn.getmousepos(), sidebar()
  if not start.node or not win or position.winid ~= win or position.screenrow ~= start.row then
    return false
  end
  local line, node = start.line, start.line and rows[start.line]
  if not node or node.path ~= start.node.path or node.kind ~= start.node.kind then
    return false
  end
  local before, now = start.view, vim.fn.getwininfo(win)[1]
  for _, key in ipairs({ 'winid', 'winrow', 'wincol', 'width', 'height', 'winbar' }) do
    if before[key] ~= now[key] then
      return false
    end
  end
  if api.nvim_win_get_cursor(win)[1] ~= line then
    return false
  end
  if now.topline == before.topline then
    return true
  end
  -- Pressing a row near an edge scrolls by itself to respect 'scrolloff'.
  local height = now.height
  local margin = math.min(vim.wo[win].scrolloff, math.floor((height - 1) / 2))
  if line - before.topline < margin then
    return now.topline == math.max(1, line - margin)
  end
  return before.topline + height - 1 - line < margin
    and now.topline == math.min(line + margin, #rows) - height + 1
end

---Run a refresh that the user did not ask for. A valid press stays with its entry
---when changes by other programs move the row, so that the click is not lost.
local function keep_press(change)
  local start = pressed
  local valid = start and not start.dragged and still_pressed(start)
  change()
  if valid and pressed == start then
    start.line = line_of[start.node.path]
    start.view = vim.fn.getwininfo(sidebar())[1]
  elseif start then
    start.dragged = true
  end
end

---Activate the pressed entry when the button is released on the same row.
---@param repeated boolean? The click followed another one on the same spot.
function M.click(repeated)
  if held_tool then
    pressed = nil
    M.release_tool()
    return
  end
  local start = pressed
  pressed = nil
  if not start or start.dragged then
    return
  end
  local valid = still_pressed(start)
  if vim.fn.mode():find('^[vV\22]') then
    -- A repeated click that comes from another window selects text.
    vim.cmd.normal({ '\27', bang = true })
  end
  if not valid then
    return
  end
  local node = rows[start.line]
  selected = node.path
  place_cursor()
  -- The first click has already toggled the folder.
  if not (repeated and node.kind == 'directory') then
    activate(node)
  end
end

---Text that is safe as a prompt default. Control bytes would act as keys.
local function default_text(path)
  return paths.display(path) == path and path or ''
end

---Ask for a path and pass it on resolved, unless the prompt was cancelled.
local function prompt(label, default, base, action)
  local shown = current
  vim.ui.input({ prompt = label, default = default }, function(input)
    if not input or input == '' then
      return
    end
    local relative, err = paths.resolve(base, input)
    if relative then
      action(shown, relative, vim.endswith(input, '/'))
    else
      report(err)
    end
  end)
end

---Show the result of a file operation if its project is still displayed.
local function finish(shown, relative)
  tree.refresh(shown)
  if shown == current then
    reveal(relative)
  end
end

local function create(kind)
  local node = node_under_cursor()
  if not node then
    return
  end
  local base = node.kind == 'directory' and node.path or paths.parent(node.path)
  local where = base == '' and paths.name(current.root) or base
  local label = ('New %s in %s: '):format(kind == 'file' and 'file' or 'folder', paths.display(where))
  prompt(label, nil, base, function(shown, relative, is_folder)
    local wanted = is_folder and 'directory' or kind
    local created, err = files.create(shown.root, relative, wanted)
    if not created then
      report(err)
      return
    end
    finish(shown, created)
    local selection = node_under_cursor()
    if wanted == 'file' and shown == current and selection and selection.path == created then
      open_file(selection)
    end
  end)
end

---Return the selected entry and its identity, or nothing for the root.
local function selected_entry()
  local node = node_under_cursor()
  if not node then
    return
  end
  if node.path == '' then
    report('the project folder itself cannot be changed here')
    return
  end
  local identity, err = paths.identity(paths.absolute(current.root, node.path))
  if not identity then
    report(err)
    refresh()
    return
  end
  return node, identity
end

local function move(within_project)
  local node, identity = selected_entry()
  if not node then
    return
  end
  local base = within_project and '' or paths.parent(node.path)
  local label = within_project and 'Move to (path from project root): '
    or ('Rename %s to: '):format(paths.display(node.name))
  prompt(label, default_text(within_project and node.path or node.name), base, function(shown, relative, into)
    if into then
      relative = paths.join(relative, node.name)
    end
    local moved, err, warning = files.move(shown.root, node.path, relative, identity)
    if not moved then
      report(err)
      return
    end
    tree.rename(shown, node.path, moved)
    finish(shown, moved)
    if warning then
      report('moved, but an open buffer could not follow: ' .. warning)
    end
  end)
end

local function remove()
  local node, identity = selected_entry()
  if not node then
    return
  end
  local shown = current
  local what = node.kind == 'directory' and 'folder and its contents' or node.kind == 'link' and 'link' or 'file'
  local question = ('Move this %s to the trash?\n%s'):format(what, paths.display(node.path))
  if vim.fn.confirm(question, '&Move to trash\n&Cancel', 2) ~= 1 then
    return
  end
  local entry, err = files.trash(shown.root, node.path, identity)
  if not entry then
    report(err)
    return
  end
  trashed[#trashed + 1] = entry
  finish(shown, paths.parent(node.path))
end

local function restore()
  local entry = trashed[#trashed]
  if not entry then
    report('nothing was moved to the trash in this session')
    return
  end
  local relative, err = files.restore(entry)
  if not relative then
    report(err)
    return
  end
  trashed[#trashed] = nil
  local shown = trees[entry.root]
  finish(shown, relative)
  if shown ~= current then
    vim.notify('tomori.vim: restored in another project: ' .. paths.display(paths.join(entry.root, relative)))
  end
end

local function help()
  local buf = api.nvim_create_buf(false, true)
  api.nvim_buf_set_lines(buf, 0, -1, false, HELP)
  for index, line in ipairs(HELP) do
    api.nvim_buf_set_extmark(buf, row_namespace, index - 1, 0, {
      end_col = vim.str_byteindex(line, 'utf-32', HELP_KEYS, false),
      hl_group = 'TomoriIconCyan',
    })
  end
  vim.bo[buf].modifiable = false
  vim.bo[buf].bufhidden = 'wipe'
  local width = 0
  for _, line in ipairs(HELP) do
    width = math.max(width, api.nvim_strwidth(line) + 1)
  end
  width = math.max(1, math.min(width, vim.o.columns - 4))
  local height = math.max(1, math.min(#HELP, vim.o.lines - 4))
  local win = api.nvim_open_win(buf, true, {
    relative = 'editor',
    width = width,
    height = height,
    row = math.max(0, math.floor((vim.o.lines - height) / 2) - 1),
    col = math.max(0, math.floor((vim.o.columns - width) / 2) - 1),
    style = 'minimal',
    border = 'rounded',
    title = ' Explorer keys ',
  })
  for _, lhs in ipairs({ 'q', '?', '<Esc>', '<CR>' }) do
    vim.keymap.set('n', lhs, '<Cmd>close<CR>', { buffer = buf, nowait = true })
  end
  api.nvim_create_autocmd('WinLeave', {
    buffer = buf,
    once = true,
    callback = vim.schedule_wrap(function()
      if api.nvim_win_is_valid(win) then
        api.nvim_win_close(win, true)
      end
    end),
  })
end

local function collapse_all()
  update(function()
    tree.collapse_all(current)
  end)
end

-- Title bar buttons from left to right. Buttons with a higher rank give way first
-- in a narrow sidebar. A label replaces the glyph when there is room for it.
local TOOLS = {
  { name = 'file', glyph = '+', label = '+ File', rank = 1, run = function() create('file') end },
  { name = 'folder', glyph = '⊞', label = '+ Folder', rank = 3, run = function() create('directory') end },
  { name = 'refresh', glyph = '↻', rank = 4, run = refresh },
  { name = 'collapse', glyph = '⊟', rank = 5, run = collapse_all },
  { name = 'help', glyph = '?', rank = 6, run = help },
  { name = 'close', glyph = '×', rank = 2, run = function() M.close() end },
}
local TITLE = ' EXPLORER'

---Return the title and the buttons that fit, with their first and last columns.
local function title_bar(width)
  local function arrange(room, labelled, most)
    local shown, used = {}, 0
    for _, tool in ipairs(TOOLS) do
      if tool.rank <= most then
        local text = ' ' .. (labelled and tool.label or tool.glyph) .. ' '
        local cells = api.nvim_strwidth(text)
        shown[#shown + 1] = { tool = tool, text = text, from = used + 1, to = used + cells }
        used = used + cells
      end
    end
    if used > room then
      return nil
    end
    for _, item in ipairs(shown) do
      item.from, item.to = item.from + width - used, item.to + width - used
    end
    return shown
  end

  local room = width - #TITLE
  local shown = arrange(room - 2, true, #TOOLS)
  for most = #TOOLS, 3, -1 do
    shown = shown or arrange(room, false, most)
  end
  if shown then
    return TITLE, shown
  end
  -- The project name below still identifies the sidebar without its title.
  for most = #TOOLS, 1, -1 do
    shown = shown or arrange(width, false, most)
  end
  return '', shown or {}
end

---Return the title bar button below the mouse pointer.
local function tool_at(position)
  local win = position.winid
  if win == 0 or position.winrow ~= 1 or api.nvim_win_get_buf(win) ~= buffer then
    return nil
  end
  if vim.fn.getwininfo(win)[1].winbar ~= 1 then
    return nil
  end
  local _, shown = title_bar(api.nvim_win_get_width(win))
  for _, item in ipairs(shown) do
    if position.wincol >= item.from and position.wincol <= item.to then
      return item.tool
    end
  end
end

local function hold_tool(tool)
  local name = tool and tool.name
  if held_tool ~= name then
    held_tool = name
    vim.cmd.redrawstatus({ bang = true })
  end
end

---Draw the title bar. Neovim evaluates this for every sidebar window.
function M.winbar()
  local win = tonumber(vim.g.statusline_winid) or 0
  local title, shown = title_bar(api.nvim_win_get_width(win))
  local parts = { '%#TomoriExplorerTitle#', title, '%=' }
  for _, item in ipairs(shown) do
    local group = held_tool == item.tool.name and 'TomoriExplorerToolHeld' or 'TomoriExplorerTool'
    parts[#parts + 1] = ("%%#%s#%%@v:lua.require'tomori.explorer.view'.press_tool@%s%%X"):format(group, item.text)
  end
  return table.concat(parts)
end

---Hold a title bar button, also when another window has focus. The sidebar gets
---focus here so that its mappings receive the release.
function M.press_tool(_, _, button)
  local position = vim.fn.getmousepos()
  local tool = button == 'l' and tool_at(position)
  if not tool then
    return
  end
  if api.nvim_get_current_win() ~= position.winid and not pcall(api.nvim_set_current_win, position.winid) then
    return
  end
  pressed = nil
  hold_tool(tool)
end

---Run the held button if the pointer is still on it.
function M.release_tool()
  local name = held_tool
  hold_tool(nil)
  local position = vim.fn.getmousepos()
  local tool = tool_at(position)
  if tool and tool.name == name and position.winid == sidebar() then
    tool.run()
  end
end

local function set_keys()
  local function map(keys, action, description)
    for _, lhs in ipairs(keys) do
      vim.keymap.set('n', lhs, action, { buffer = buffer, nowait = true, silent = true, desc = description })
    end
  end
  map({ '<CR>', 'o', 'l', '<Right>' }, function() M.activate() end, 'Open file or toggle folder')
  map({ 'h', '<Left>' }, collapse, 'Collapse or go to parent')
  map({ 's', '<C-v>' }, function() M.activate(true) end, 'Open in a vertical split')
  map({ 'a' }, function() create('file') end, 'New file')
  map({ 'A' }, function() create('directory') end, 'New folder')
  map({ 'r', '<F2>' }, function() move(false) end, 'Rename')
  map({ 'm' }, function() move(true) end, 'Move within the project')
  map({ 'd', '<Del>' }, remove, 'Move to trash')
  map({ 'u' }, restore, 'Restore the last trashed item')
  map({ 'R' }, refresh, 'Refresh')
  map({ 'W' }, collapse_all, 'Collapse all folders')
  map({ '.' }, function()
    update(function()
      show_hidden = not show_hidden
    end)
  end, 'Show or hide dotfiles')
  map({ 'q' }, M.close, 'Close the explorer')
  map({ '?' }, help, 'Explorer keys')

  -- The press that enters the sidebar uses the mappings of the previous window,
  -- so BufEnter records it. These cover presses while the sidebar has focus.
  local function mouse(modes, lhs, action, expr)
    vim.keymap.set(modes, lhs, action, { buffer = buffer, nowait = true, silent = true, expr = expr })
  end
  mouse({ 'n', 'x' }, '<LeftMouse>', function()
    held_tool = nil
    press()
    return '<LeftMouse>'
  end, true)
  mouse({ 'n', 'x', 'i' }, '<LeftDrag>', function()
    if pressed then
      pressed.dragged = true
    end
    return '<LeftDrag>'
  end, true)
  mouse({ 'n', 'x' }, '<LeftRelease>', function() M.click() end)
  -- A click from Insert mode keeps that mode, which is of no use here.
  mouse('i', '<LeftRelease>', "<Esc><Cmd>lua require('tomori.explorer.view').click()<CR>")
  for count = 2, 4 do
    -- A second press would otherwise start a visual selection.
    mouse({ 'n', 'x' }, ('<%d-LeftMouse>'):format(count), function()
      press()
      hold_tool(tool_at(vim.fn.getmousepos()))
    end)
    mouse({ 'n', 'x' }, ('<%d-LeftRelease>'):format(count), function() M.click(true) end)
    mouse('i', ('<%d-LeftRelease>'):format(count), "<Esc><Cmd>lua require('tomori.explorer.view').click(true)<CR>")
  end
end

---Follow the file in the current window without taking focus.
local function follow()
  local win = sidebar()
  if not win then
    return
  end
  if api.nvim_get_current_win() == win then
    keep_press(refresh_changed)
    return
  end
  if api.nvim_win_get_config(0).relative ~= '' or vim.bo.buftype ~= '' then
    return
  end
  local path = active_path()
  if path and path ~= '' and vim.uv.fs_lstat(paths.absolute(current.root, path)) then
    if line_of[path] then
      selected = path
      place_cursor()
      decorate()
    else
      reveal(path)
    end
  else
    decorate()
  end
end

local function watch()
  local group = api.nvim_create_augroup('tomori.explorer', { clear = true })
  -- Scheduling lets commands that switch buffers temporarily finish first.
  -- Opening one file enters several buffers, so events share a pending callback.
  local function on(events, callback, pattern)
    local pending = false
    api.nvim_create_autocmd(events, {
      group = group,
      pattern = pattern,
      callback = function()
        if pending then
          return
        end
        pending = true
        vim.schedule(function()
          pending = false
          callback()
        end)
      end,
    })
  end
  api.nvim_create_autocmd('BufEnter', {
    group = group,
    buffer = buffer,
    callback = function()
      held_tool = nil
      -- Closing a window also enters the sidebar, but not from another window.
      local previous = vim.fn.win_getid(vim.fn.winnr('#'))
      if previous ~= 0 and previous ~= api.nvim_get_current_win() then
        press()
      else
        pressed = nil
      end
    end,
  })
  on({ 'WinScrolled' }, paint_visible)
  on({ 'BufEnter' }, follow)
  local modified_event, pattern = require('tomori.core').modified_event()
  on(modified_event, decorate, pattern)
  on({ 'FocusGained', 'ShellCmdPost', 'BufWritePost' }, function()
    if #sidebars() > 0 then
      keep_press(refresh)
    end
  end)
  api.nvim_create_autocmd('ColorScheme', { group = group, callback = define_highlights })
end

local function ensure_buffer()
  if buffer and api.nvim_buf_is_valid(buffer) then
    return
  end
  buffer = api.nvim_create_buf(false, true)
  shown_rows, painted, active_mark, modified_marks = {}, {}, nil, {}
  for name, value in pairs({
    bufhidden = 'hide',
    modifiable = false,
    undolevels = -1,
    filetype = 'tomori-explorer',
  }) do
    vim.bo[buffer][name] = value
  end
  define_highlights()
  set_keys()
  watch()
end

function M.width()
  local limit = math.max(12, math.floor(vim.o.columns * 0.5))
  return math.min(limit, preferred_width or math.max(24, math.min(36, math.floor(vim.o.columns * 0.25))))
end

local function show()
  local win = api.nvim_open_win(buffer, true, { win = -1, split = 'left', width = M.width() })
  for name, value in pairs({
    number = false,
    relativenumber = false,
    cursorline = true,
    signcolumn = 'no',
    foldcolumn = '0',
    foldenable = false,
    statuscolumn = '',
    colorcolumn = '',
    list = false,
    spell = false,
    wrap = false,
    scrolloff = 2,
    winfixbuf = true,
    winfixwidth = true,
    winhighlight = 'Normal:TomoriPanel,CursorLine:TomoriPickerSelection,'
      .. 'WinBar:TomoriPanelTitle,WinBarNC:TomoriPanelTitle',
    winbar = "%!v:lua.require'tomori.explorer.view'.winbar()",
  }) do
    api.nvim_set_option_value(name, value, { win = win, scope = 'local' })
  end
end

---Display a project in every sidebar window.
local function display(root)
  trees[root] = trees[root] or tree.new(root)
  current = trees[root]
  for _, win in ipairs(sidebars()) do
    -- Quick open and the agent then use the displayed project as well.
    api.nvim_win_call(win, function()
      pcall(vim.fn.chdir, root, 'window')
    end)
  end
end

function M.close()
  local win = sidebar()
  if not win then
    return
  end
  local width = api.nvim_win_get_width(win)
  if width < vim.o.columns then
    preferred_width = width
  end
  -- Neovim cannot close its last window, so a file window is created first.
  if api.nvim_get_current_win() == win then
    window.focus_editor()
  end
  api.nvim_win_close(win, true)
end

---Show and focus the explorer, or close it when it already has focus.
function M.toggle()
  if vim.fn.getcmdwintype() ~= '' then
    window.warn('close the command-line window before opening the explorer')
    return
  end
  local win = sidebar()
  if win and win == api.nvim_get_current_win() then
    M.close()
    return
  end

  local buf = api.nvim_get_current_buf()
  local root = require('tomori.core.project').root(buf)
  local name = vim.bo[buf].buftype == '' and api.nvim_buf_get_name(buf) or ''
  ensure_buffer()
  if win then
    api.nvim_set_current_win(win)
  else
    local ok, err = pcall(show)
    if not ok then
      report('cannot open the explorer: ' .. tostring(err))
      return
    end
  end
  display(root)
  tree.refresh(current)
  local path = vim.startswith(name, '/') and paths.below(root, paths.canonical(name)) or ''
  reveal(path)
end

return M
