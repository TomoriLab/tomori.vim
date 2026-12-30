-- Draws the title bar of the application and the file tabs of each window.
local M = {}

local api = vim.api

local MAX_LABEL = 40
local MENUS = { 'File', 'Edit', 'View', 'Go', 'Help' }
local SEARCH, SEARCH_KEY = 'Find files', 'Ctrl P'
local MIN_SEARCH, MAX_SEARCH = 22, 46

-- Tools in display order. A lower rank keeps its place longer in a narrow window.
local TOOLS = {
  { action = 'palette', label = 'Commands', key = 'F1', rank = 1 },
  { action = 'terminal', label = 'Terminal', rank = 3 },
  { action = 'completion', label = 'AI', rank = 4 },
  { action = 'settings', label = 'Settings', rank = 2 },
}

local function width(text)
  return api.nvim_strwidth(text)
end

local function escape(text)
  return (text:gsub('%%', '%%%%'))
end

---Fit a path into a number of columns. The end carries the file name, so the
---beginning is dropped.
function M.shorten(label, limit)
  label = vim.fn.strtrans(label)
  if width(label) <= limit then
    return label
  end
  local count = vim.fn.strchars(label)
  local start = math.max(0, count - limit + 1)
  while start < count and width(vim.fn.strcharpart(label, start)) >= limit do
    start = start + 1
  end
  return '…' .. vim.fn.strcharpart(label, start)
end

-- Title bar ------------------------------------------------------------------

local columns = {}

---Return the zero-based screen column where a title bar control starts.
function M.column(name)
  return columns[name]
end

local function region(name, text)
  return require('tomori.ui.chrome').region(name, text)
end

local function choose_tools(room)
  local shown, used = {}, 0
  local pages = vim.fn.tabpagenr('$')
  if pages > 1 then
    local text = (' Tab %d/%d '):format(vim.fn.tabpagenr(), pages)
    if width(text) <= room then
      shown[0] = { action = 'tabpage', text = '%#TomoriTool#' .. text, width = width(text) }
      used = shown[0].width
    end
  end
  for rank = 1, #TOOLS do
    for index, tool in ipairs(TOOLS) do
      -- The completion module publishes its state only when it is installed.
      if tool.rank == rank and (tool.action ~= 'completion' or vim.g.tomori_ai_status) then
        local size = width(tool.label) + 2 + (tool.key and width(tool.key) + 1 or 0)
        if used + size > room then
          return shown, used
        end
        local key = tool.key and '%#TomoriToolKey#' .. tool.key .. ' ' or ''
        shown[index] = { action = tool.action, text = '%#TomoriTool# ' .. tool.label .. ' ' .. key, width = size }
        used = used + size
      end
    end
  end
  return shown, used
end

---Draw the title bar: brand, menus, a centered search box and tools.
function M.render()
  local total = vim.o.columns
  local out, used = {}, 0
  columns = {}

  local function put(action, text, size)
    columns[action] = used
    out[#out + 1] = region(action, text)
    used = used + size
  end
  local function pad(target)
    out[#out + 1] = '%#TabLineFill#' .. (' '):rep(target - used)
    used = math.max(used, target)
  end

  local menus = 0
  for _, name in ipairs(MENUS) do
    menus = menus + #name + 2
  end
  local brand = ' ◈ tomori '
  if width(brand) + menus > total then
    brand = ' ◈ '
  end
  put('home', '%#TomoriPrimary#' .. brand, width(brand))
  if used + menus <= total then
    -- Drawing must not load the menus, so only a loaded module can report one open.
    local menu = package.loaded['tomori.ui.actions']
    local open = type(menu) == 'table' and menu.current and menu.current()
    for _, name in ipairs(MENUS) do
      put(name, (name == open and '%#TomoriMenuOpen# ' or '%#TomoriMenu# ') .. name .. ' ', #name + 2)
    end
  elseif used + 6 <= total then
    -- The command palette contains every menu entry.
    put('palette', '%#TomoriMenu# Menu ', 6)
  end

  local room = total - used
  local full = room >= MIN_SEARCH + 3
  local tools, tools_width = choose_tools(full and room - MIN_SEARCH - 3 or 0)
  if full then
    local size = math.min(MAX_SEARCH, room - tools_width - 3)
    local start = math.floor((total - size) / 2)
    start = math.max(used + 1, math.min(start, total - tools_width - 2 - size))
    pad(start)
    local gap = size - #SEARCH - #SEARCH_KEY - 2
    put('files', '%#TomoriSearch# ' .. SEARCH .. (' '):rep(gap) .. '%#TomoriSearchKey#' .. SEARCH_KEY .. ' ', size)
  elseif room >= #SEARCH + 4 then
    pad(total - #SEARCH - 2)
    put('files', '%#TomoriSearch# ' .. SEARCH .. ' ', #SEARCH + 2)
  end
  pad(total - tools_width)
  for index = 0, #TOOLS do
    local tool = tools[index]
    if tool then
      put(tool.action, tool.text, tool.width)
    end
  end
  return table.concat(out)
end

-- File tabs ------------------------------------------------------------------

---Give files with equal names the shortest distinguishing parent path.
local function labels(buffers)
  local result, paths, pending = {}, {}, {}
  for _, buf in ipairs(buffers) do
    local name = api.nvim_buf_get_name(buf)
    if name == '' then
      result[buf] = 'Untitled'
    elseif vim.bo[buf].buftype == 'terminal' then
      result[buf] = 'Terminal ' .. buf
    else
      paths[buf] = vim.split(name, '/', { trimempty = true })
      pending[#pending + 1] = buf
    end
  end

  local depth = 1
  while #pending > 0 do
    local groups = {}
    for _, buf in ipairs(pending) do
      local parts = paths[buf]
      local label = table.concat(parts, '/', math.max(1, #parts - depth + 1))
      groups[label] = groups[label] or {}
      table.insert(groups[label], buf)
    end
    pending = {}
    for label, members in pairs(groups) do
      for _, buf in ipairs(members) do
        if #members == 1 or depth >= #paths[buf] then
          result[buf] = label
        else
          pending[#pending + 1] = buf
        end
      end
    end
    depth = depth + 1
  end
  return result
end

local function listed(buf)
  if not api.nvim_buf_is_valid(buf) then
    return false
  end
  local bo = vim.bo[buf]
  return bo.buflisted and bo.buftype ~= 'quickfix' and bo.filetype ~= 'tomori-home'
end

-- A winbar is evaluated on every cursor movement, so its inputs and its text are
-- kept until an event invalidates them.
local files
local views = {}

-- The editor window used last in each tab page.
local main = {}

---Remember the window that lists every file. Return whether it changed.
function M.set_main(win)
  local page = api.nvim_get_current_tabpage()
  local changed = main[page] ~= win
  main[page] = win
  return changed
end

local function is_main(win, focused)
  if focused then
    return true
  end
  local chosen = main[api.nvim_win_get_tabpage(win)]
  return not chosen or not api.nvim_win_is_valid(chosen) or chosen == win
end

function M.invalidate()
  files = nil
end

---Report whether a buffer is, or was when last drawn, one of the file tabs.
function M.shows(buf)
  return listed(buf) or files == nil or files.names[buf] ~= nil
end

local function open_files()
  if not files then
    local buffers = vim.tbl_filter(listed, api.nvim_list_bufs())
    files = { buffers = buffers, names = labels(buffers) }
    for win in pairs(views) do
      if not api.nvim_win_is_valid(win) then
        views[win] = nil
      end
    end
  end
  return files
end

local function draw_tab(tab, state, focused)
  local base, edge, dirty = '%#TabLine#', '%#TabLine# ', '%#TomoriTabDirtyNC#'
  if state == 'active' then
    base = focused and '%#TabLineSel#' or '%#TomoriTabInactiveWindow#'
    edge = focused and '%#TomoriTabAccent#▎' or '%#TomoriTabRule#▎'
    dirty = '%#TomoriTabDirty#'
  end
  return ('%%%d@v:lua.TomoriTabClick@%s%s%s %s%s%%X%%%d@v:lua.TomoriTabClose@ × %%X'):format(
    tab.buf,
    edge,
    base,
    escape(tab.label),
    tab.modified and dirty .. '●' or ' ',
    base,
    tab.buf
  )
end

local function draw(view, space, current, focused, complete)
  local entry = open_files()
  local buffers, names = entry.buffers, entry.names
  local active
  for index, buf in ipairs(buffers) do
    if buf == current then
      active = index
      break
    end
  end
  if not active then
    -- An unlisted file still needs a label in the window that shows it.
    buffers = vim.list_extend({}, buffers)
    buffers[#buffers + 1] = current
    names = setmetatable({ [current] = labels({ current })[current] }, { __index = names })
    active = #buffers
  end
  if not complete then
    buffers, active = { current }, 1
  end

  -- Only the visible tabs are measured. Each has a marker, a modified sign, the
  -- close button and their spacing around the label.
  local limit = math.max(1, math.min(MAX_LABEL, space - 10))
  local tabs = {}
  local function tab(index)
    local buf = buffers[index]
    if not buf then
      return nil
    end
    if not tabs[index] then
      local label = M.shorten(names[buf], limit)
      tabs[index] = { buf = buf, label = label, modified = vim.bo[buf].modified, width = width(label) + 6 }
    end
    return tabs[index]
  end

  -- Keep the scroll position so tabs move only when the active one is hidden.
  local room = space - 4
  local first = math.max(1, math.min(view.first or 1, active))
  local last, used = active, tab(active).width
  local start = active
  while start > first and used + tab(start - 1).width <= room do
    start = start - 1
    used = used + tab(start).width
  end
  first = start
  while tab(last + 1) and used + tab(last + 1).width <= room do
    last = last + 1
    used = used + tab(last).width
  end
  while tab(first - 1) and used + tab(first - 1).width <= room do
    first = first - 1
    used = used + tab(first).width
  end
  view.first = first

  -- The arrows open the nearest file that has no room.
  local function arrow(index, sign)
    return ('%%#TabLine#%%%d@v:lua.TomoriTabScroll@%s%%X'):format(buffers[index], sign)
  end
  local out = {}
  if first > 1 then
    out[1] = arrow(first - 1, '‹ ')
  end
  for index = first, last do
    out[#out + 1] = draw_tab(tab(index), index == active and 'active' or 'idle', focused)
  end
  if last < #buffers then
    out[#out + 1] = arrow(last + 1, ' ›')
  end
  out[#out + 1] = '%#TabLineFill#'
  return table.concat(out)
end

---Draw the file tabs of the window that Neovim is evaluating.
function M.tabs()
  local win = vim.g.statusline_winid
  if not win or not api.nvim_win_is_valid(win) then
    win = api.nvim_get_current_win()
  end
  local buf = api.nvim_win_get_buf(win)
  local space = api.nvim_win_get_width(win)
  local focused = win == api.nvim_get_current_win()
  local complete = is_main(win, focused)
  local view = views[win] or {}
  views[win] = view
  local entry = open_files()
  if
    view.files ~= entry
    or view.buf ~= buf
    or view.space ~= space
    or view.focused ~= focused
    or view.complete ~= complete
  then
    view.text = draw(view, space, buf, focused, complete)
    view.files, view.buf, view.space, view.focused = entry, buf, space, focused
    view.complete = complete
  end
  return view.text
end

---Focus the clicked window when it shows files, or another editor window.
local function focus_target(win)
  local chrome = require('tomori.ui.chrome')
  if win ~= 0 and api.nvim_win_is_valid(win) and vim.wo[win].winbar == chrome.WINBAR then
    api.nvim_set_current_win(win)
  else
    require('tomori.core.window').focus_editor()
  end
end

local function warn(message)
  require('tomori.core.window').warn(message)
end

---Write a buffer and report whether its text is now safe.
local function save(buf)
  local arguments = { cmd = 'write' }
  if api.nvim_buf_get_name(buf) == '' then
    local path = vim.fn.input({ prompt = 'Save as: ', completion = 'file', cancelreturn = '' })
    if path == '' then
      return false
    end
    arguments.args = { path }
    -- The path is used literally, without expanding special characters.
    arguments.magic = { file = false, bar = false }
  end
  local ok, message = pcall(api.nvim_buf_call, buf, function()
    vim.cmd(arguments)
  end)
  if not ok then
    warn('cannot save: ' .. tostring(message))
    return false
  end
  return not vim.bo[buf].modified
end

---Ask about work that closing would lose. Return false to keep the file open and
---a second value that permits discarding.
local function may_close(buf)
  local bo = vim.bo[buf]
  if bo.buftype == 'terminal' then
    local ok, state = pcall(vim.fn.jobwait, { bo.channel }, 0)
    if ok and state[1] == -1 then
      return vim.fn.confirm('The terminal is still running. End it?', '&End\n&Cancel', 2, 'Warning') == 1, true
    end
    return true, true
  end
  if not bo.modified then
    return true, false
  end
  local name = api.nvim_buf_get_name(buf)
  name = name == '' and 'Untitled' or vim.fn.strtrans(vim.fs.basename(name))
  local choice = vim.fn.confirm(('Save changes to %s?'):format(name), "&Save\n&Don't save\n&Cancel", 1, 'Question')
  if choice == 1 then
    return save(buf), false
  end
  return choice == 2, true
end

local function replacement(win, buf)
  local alternate = api.nvim_win_call(win, function()
    return vim.fn.bufnr('#')
  end)
  if alternate > 0 and alternate ~= buf and listed(alternate) then
    return alternate
  end
  local buffers = vim.tbl_filter(listed, api.nvim_list_bufs())
  for index, candidate in ipairs(buffers) do
    if candidate == buf then
      return buffers[index + 1] or buffers[index - 1]
    end
  end
  return buffers[1]
end

---Close a file without closing its windows. Unsaved work needs an explicit answer.
function M.close(buf)
  if not api.nvim_buf_is_valid(buf) then
    return false
  end
  local allowed, discard = may_close(buf)
  if not allowed or not api.nvim_buf_is_valid(buf) then
    return false
  end

  local empty
  for _, win in ipairs(vim.fn.win_findbuf(buf)) do
    -- Autocommands of an earlier window may have closed this one.
    if api.nvim_win_is_valid(win) then
      local target = replacement(win, buf)
      if not target then
        empty = api.nvim_create_buf(true, false)
        target = empty
      end
      pcall(api.nvim_win_set_buf, win, target)
    end
  end
  if #vim.fn.win_findbuf(buf) > 0 then
    warn('the file stays open because a window is pinned to it')
    return false
  end
  if api.nvim_buf_is_valid(buf) then
    local ok, message = pcall(vim.cmd, { cmd = 'bdelete', args = { tostring(buf) }, bang = discard })
    if not ok then
      warn('cannot close: ' .. tostring(message))
      return false
    end
  end

  if empty and api.nvim_buf_is_valid(empty) and #api.nvim_list_uis() > 0 then
    -- With no file left, the start page replaces the placeholder when it can.
    local ok, home = pcall(require, 'tomori.ui.home')
    if ok then
      pcall(home.open)
    end
    if api.nvim_buf_is_valid(empty) and #vim.fn.win_findbuf(empty) == 0 and not vim.bo[empty].modified then
      pcall(api.nvim_buf_delete, empty, {})
    end
  end
  return true
end

local function select(buf)
  local win = vim.fn.getmousepos().winid
  require('tomori.ui.chrome').run(function()
    if api.nvim_buf_is_valid(buf) then
      focus_target(win)
      if api.nvim_get_current_buf() ~= buf then
        api.nvim_win_set_buf(0, buf)
      end
    end
  end)
end

-- Click regions resolve only global functions. Selecting a tab can lengthen the
-- list under the pointer, so the second click of a pair is not a new choice.
function _G.TomoriTabClick(buf, clicks, button)
  if button == 'm' then
    _G.TomoriTabClose(buf, clicks, 'l')
  elseif button == 'l' and clicks == 1 then
    select(buf)
  end
end

function _G.TomoriTabScroll(buf, _, button)
  if button == 'l' then
    select(buf)
  end
end

function _G.TomoriTabClose(buf, clicks, button)
  -- After the first click of a pair another file is under the pointer.
  if button == 'l' and clicks == 1 and not require('tomori.ui.chrome').blocked() then
    require('tomori.ui.chrome').run(function()
      M.close(buf)
    end)
  end
end

return M
