-- The bottom panel: a project terminal and the list of problems share one split.
-- Nothing here runs before the first explicit request.
local M = {}

local problems = require('tomori.ui.problems')
local window = require('tomori.core.window')
local api = vim.api

local VIEWS = { 'problems', 'terminal' }
local CLOSE, RESTART = 3, 4

-- Shells keyed by canonical project root. Hiding the panel keeps them running.
---@type table<string, { buf: integer, job: integer, code: integer? }>
local sessions = {}
-- Panel windows. The height is the last one set here, for a screen of that size.
---@type table<integer, { root: string, view: string, height: integer, lines: integer, before: string?, after: table }>
local panels = {}
-- The height chosen by dragging the separator.
local preferred_height
local refresh_pending = false

local WINDOW_OPTIONS = {
  number = false,
  relativenumber = false,
  signcolumn = 'no',
  foldcolumn = '0',
  foldenable = false,
  statuscolumn = '',
  colorcolumn = '',
  list = false,
  spell = false,
  wrap = false,
  scrolloff = 0,
  winfixbuf = true,
  winfixheight = true,
  winhighlight = 'Normal:TomoriBottom,NormalNC:TomoriBottom,CursorLine:TomoriBottomSelection,'
    .. 'WinBar:TomoriBottomHint,WinBarNC:TomoriBottomHint',
}

---Derive the panel colors from the theme, with fallbacks for a foreign colorscheme.
local function define_highlights()
  local function pick(names, key)
    for _, name in ipairs(names) do
      local group = api.nvim_get_hl(0, { name = name, link = false })
      if group[key] or group['cterm' .. key] then
        return group[key], group['cterm' .. key]
      end
    end
  end
  local surface = { 'TomoriSurface', 'TomoriPanel', 'Normal' }
  local function define(name, foreground, background, extra)
    local value = extra or {}
    value.fg, value.ctermfg = pick(foreground, 'fg')
    value.bg, value.ctermbg = pick(background, 'bg')
    api.nvim_set_hl(0, name, value)
  end
  local strong = { 'TomoriStrong', 'TomoriPanelTitle', 'Normal' }
  local muted = { 'TomoriMuted', 'TomoriPickerPath', 'Comment' }
  local accent = { 'TomoriAccent', 'TomoriPickerMatch', 'Title' }
  local raised = { 'TomoriRaised', 'TomoriPickerInput', 'CursorLine' }
  define('TomoriBottom', surface, surface)
  define('TomoriBottomHint', muted, surface)
  define('TomoriBottomStrong', strong, surface, { bold = true })
  define('TomoriBottomLocation', accent, {})
  define('TomoriBottomSelection', {}, { 'TomoriSelection', 'TomoriPickerSelection', 'Visual' })
  define('TomoriBottomActive', strong, raised, { bold = true, underline = true, sp = (pick(accent, 'fg')) })
  define('TomoriBottomCount', accent, raised, { bold = true })
  define('TomoriBottomButton', accent, raised)
end

---Return the view a buffer belongs to.
local function view_of(buf)
  if problems.owns(buf) then
    return 'problems'
  end
  return vim.b[buf].tomori_bottom_terminal and 'terminal' or nil
end

local function is_panel(win)
  return panels[win] ~= nil and api.nvim_win_is_valid(win) and view_of(api.nvim_win_get_buf(win)) ~= nil
end

local function visible_panel()
  for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
    if is_panel(win) then
      return win
    end
  end
end

local function running(session)
  return session ~= nil
    and session.code == nil
    and api.nvim_buf_is_valid(session.buf)
    and vim.fn.jobwait({ session.job }, 0)[1] == -1
end

---Return the window to use after the panel: the previous one, or any other split.
local function neighbor(accept)
  local candidates = { vim.fn.win_getid(vim.fn.winnr('#')) }
  vim.list_extend(candidates, api.nvim_tabpage_list_wins(0))
  for _, win in ipairs(candidates) do
    if win ~= 0
      and api.nvim_win_get_config(win).relative == ''
      and not view_of(api.nvim_win_get_buf(win))
      and (not accept or accept(win))
    then
      return win
    end
  end
end

---Return the default and the largest panel height for the current screen.
local function heights()
  -- The tab line, the status line and the separator take one row each.
  local free = vim.o.lines - vim.o.cmdheight - 3
  local standard = math.max(8, math.min(16, math.floor(vim.o.lines * 0.3)))
  return math.max(3, math.min(standard, math.floor(free / 2))), math.max(3, free - 3)
end

local function fit(win)
  local standard, largest = heights()
  local panel = panels[win]
  panel.lines = vim.o.lines
  api.nvim_win_set_height(win, math.min(preferred_height or standard, largest))
  panel.height = api.nvim_win_get_height(win)
end

local function region(id, highlight, text)
  return ('%%%d@v:lua.TomoriBottomClick@%%#%s#%s%%X'):format(id, highlight, text)
end

local function update_title(win)
  local panel = panels[win]
  local columns = api.nvim_win_get_width(win)
  local counts = vim.diagnostic.count()
  local total = 0
  for _, count in pairs(counts) do
    total = total + count
  end

  local out = {}
  for id, view in ipairs(VIEWS) do
    local active = view == panel.view
    local text = view == 'problems' and ' Problems ' or ' Terminal '
    if view == 'problems' and total > 0 then
      text = text .. (active and '%#TomoriBottomCount#' or '') .. total .. ' '
    end
    out[#out + 1] = region(id, active and 'TomoriBottomActive' or 'TomoriBottomHint', text)
  end
  out[#out + 1] = '%#TomoriBottomHint#%<%='

  local session = sessions[panel.root]
  if panel.view == 'terminal' and session and session.code then
    if columns >= 48 then
      out[#out + 1] = ('exited %d '):format(session.code)
    end
    out[#out + 1] = region(RESTART, 'TomoriBottomButton', ' Restart ')
  elseif columns >= 88 then
    out[#out + 1] = panel.view == 'terminal' and 'Ctrl+\\ Ctrl+N normal mode'
      or (total > 0 and 'Enter open   ' or '') .. 'Tab terminal   q hide'
  end
  if columns >= 60 then
    local project = vim.fn.strcharpart(vim.fn.strtrans(vim.fs.basename(panel.root)), 0, 24)
    out[#out + 1] = '   %#TomoriBottomStrong#' .. project:gsub('%%', '%%%%') .. '%#TomoriBottomHint# '
  end
  out[#out + 1] = region(CLOSE, 'TomoriBottomHint', ' × ')
  local title = table.concat(out)
  if vim.wo[win].winbar ~= title then
    api.nvim_set_option_value('winbar', title, { win = win, scope = 'local' })
  end
end

---Redraw every visible panel once, however many events asked for it.
local function refresh()
  if refresh_pending then
    return
  end
  refresh_pending = true
  vim.schedule(function()
    refresh_pending = false
    for win, panel in pairs(panels) do
      if is_panel(win) then
        if panel.view == 'problems' then
          problems.render(panel.root, api.nvim_win_get_width(win))
        end
        update_title(win)
      end
    end
  end)
end

---Return a window to normal use when its panel buffer is gone.
local function release(win)
  panels[win] = nil
  for name in pairs(WINDOW_OPTIONS) do
    api.nvim_set_option_value(name, vim.go[name], { win = win, scope = 'local' })
  end
  api.nvim_set_option_value('winbar', '', { win = win, scope = 'local' })
  api.nvim_set_option_value('cursorline', vim.go.cursorline, { win = win, scope = 'local' })
end

---Return the size of every split in this tab page.
local function sizes()
  local result = {}
  for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
    if api.nvim_win_get_config(win).relative == '' then
      result[#result + 1] = { win, api.nvim_win_get_width(win), api.nvim_win_get_height(win) }
    end
  end
  return result
end

---Return the command that undoes the space taken from other splits, unless they
---were changed since the panel opened.
local function layout_before(win)
  local panel = panels[win]
  local command = panel.before
  panel.before = nil
  return command and vim.deep_equal(panel.after, sizes()) and command or ''
end

local function on_closed(win)
  if not panels[win] then
    return
  end
  local layout = api.nvim_win_get_tabpage(win) == api.nvim_get_current_tabpage() and layout_before(win) or ''
  panels[win] = nil
  -- Closing the panel would otherwise make all splits above it equally high.
  local direction = vim.o.eadirection
  if direction ~= 'hor' then
    vim.o.eadirection = 'hor'
    vim.schedule(function()
      vim.o.eadirection = direction
    end)
  end
  local tab = api.nvim_get_current_tabpage()
  local target = api.nvim_get_current_win() == win and neighbor()
  vim.schedule(function()
    if api.nvim_get_current_tabpage() ~= tab or visible_panel() then
      return
    end
    vim.cmd(layout)
    if target
      and api.nvim_win_is_valid(target)
      and api.nvim_win_get_config(0).relative == ''
    then
      api.nvim_set_current_win(target)
    end
  end)
end

local function watch()
  local group = api.nvim_create_augroup('tomori.bottom', { clear = true })
  api.nvim_create_autocmd({ 'DiagnosticChanged', 'BufFilePost' }, { group = group, callback = refresh })
  api.nvim_create_autocmd('ColorScheme', { group = group, callback = vim.schedule_wrap(define_highlights) })
  api.nvim_create_autocmd('WinClosed', {
    group = group,
    callback = function(event)
      on_closed(tonumber(event.match))
    end,
  })
  api.nvim_create_autocmd('VimResized', {
    group = group,
    callback = function()
      for win in pairs(panels) do
        if is_panel(win) then
          fit(win)
        end
      end
      refresh()
    end,
  })
  api.nvim_create_autocmd('WinResized', {
    group = group,
    callback = function()
      for _, win in ipairs(vim.v.event.windows) do
        local panel = panels[win]
        if panel and is_panel(win) then
          local height = api.nvim_win_get_height(win)
          if panel.lines == vim.o.lines and panel.height ~= height then
            preferred_height, panel.height = height, height
          end
          refresh()
        end
      end
    end,
  })
end

---Put a buffer into the panel window, which refuses every other command to do so.
local function place(win, buf, view, root)
  vim.wo[win].winfixbuf = false
  api.nvim_win_set_buf(win, buf)
  for name, value in pairs(WINDOW_OPTIONS) do
    api.nvim_set_option_value(name, value, { win = win, scope = 'local' })
  end
  api.nvim_set_option_value('cursorline', false, { win = win, scope = 'local' })
  panels[win].view, panels[win].root = view, root
  if vim.fn.getcwd(win) ~= root then
    -- Quick open and the agent then use the displayed project as well.
    api.nvim_win_call(win, function()
      pcall(vim.fn.chdir, root, 'window')
    end)
  end
end

local function hide(win)
  local layout = layout_before(win)
  if api.nvim_get_current_win() == win then
    -- Terminal input must not continue as text in a file.
    vim.cmd.stopinsert()
    local target = neighbor()
    if target then
      api.nvim_set_current_win(target)
    else
      -- Neovim cannot close its last window, and a new split copies its options.
      window.focus_editor()
      release(api.nvim_get_current_win())
    end
  end
  api.nvim_win_close(win, true)
  vim.cmd(layout)
end

local function focus(win)
  api.nvim_set_current_win(win)
  if panels[win].view == 'terminal' and running(sessions[panels[win].root]) then
    vim.cmd.startinsert()
  else
    vim.cmd.stopinsert()
  end
end

---Split the 'shell' option into arguments the way :terminal does.
local function shell_arguments()
  local words, word, quoted, index = {}, nil, false, 1
  local shell = vim.o.shell
  while index <= #shell do
    local char = shell:sub(index, index)
    if char == '"' then
      quoted, word = not quoted, word or ''
    elseif not quoted and char:match('%s') then
      words[#words + 1], word = word, nil
    else
      if quoted and char == '\\' and shell:sub(index + 1, index + 1):match('["\\]') then
        index = index + 1
        char = shell:sub(index, index)
      end
      word = (word or '') .. char
    end
    index = index + 1
  end
  words[#words + 1] = word
  return words
end

local function on_exit(root, session, code)
  if vim.v.exiting ~= vim.NIL then
    return
  end
  session.code = code
  local valid = api.nvim_buf_is_valid(session.buf)
  if valid and code ~= 0 then
    -- The output stays readable. The next key would otherwise close the buffer.
    if api.nvim_get_current_buf() == session.buf then
      vim.cmd.stopinsert()
    end
    refresh()
    return
  end
  if sessions[root] == session then
    sessions[root] = nil
  end
  if valid then
    for _, win in ipairs(vim.fn.win_findbuf(session.buf)) do
      if api.nvim_win_get_tabpage(win) == api.nvim_get_current_tabpage() then
        hide(win)
      end
    end
    if api.nvim_buf_is_valid(session.buf) then
      api.nvim_buf_delete(session.buf, { force = true })
    end
  end
  -- Neovim deletes the buffer of a finished shell, but it keeps the last window.
  for win in pairs(panels) do
    if not api.nvim_win_is_valid(win) then
      panels[win] = nil
    elseif not is_panel(win) then
      release(win)
    end
  end
end

local show

local function terminal_keys(buf)
  local function map(lhs, action, description)
    vim.keymap.set('n', lhs, action, { buffer = buf, nowait = true, silent = true, desc = description })
  end
  map('q', function() M.hide() end, 'Hide the panel')
  map('<Tab>', function() M.open('problems') end, 'Show problems')
  map('<CR>', function()
    local panel = panels[api.nvim_get_current_win()]
    if panel then
      M.open('terminal')
    end
  end, 'Type in the terminal, or restart it')
  -- A click on the live screen starts typing. Text further up can still be selected.
  map('<LeftRelease>', function()
    local position = vim.fn.getmousepos()
    local win = api.nvim_get_current_win()
    if position.winid == win
      and position.line > 0
      and position.winrow > 1
      and vim.fn.line('w$') == vim.fn.line('$')
      and panels[win]
      and running(sessions[panels[win].root])
    then
      vim.cmd.startinsert()
    end
  end, 'Type in the terminal')
end

---Show the shell of a project and start one when none is running.
local function show_terminal(win, root)
  local old = sessions[root]
  if running(old) then
    place(win, old.buf, 'terminal', root)
    return true
  end

  local buf = api.nvim_create_buf(false, true)
  vim.b[buf].tomori_bottom_terminal = true
  terminal_keys(buf)
  place(win, buf, 'terminal', root)
  api.nvim_set_current_win(win)
  local session = { buf = buf }
  -- An argument list avoids another shell. No editor content is passed.
  local ok, job = pcall(vim.fn.jobstart, shell_arguments(), {
    term = true,
    cwd = root,
    on_exit = function(_, code)
      on_exit(root, session, code)
    end,
  })
  if not ok or job <= 0 then
    hide(win)
    api.nvim_buf_delete(buf, { force = true })
    window.warn('cannot start the shell: ' .. vim.fn.strtrans(tostring(job)))
    return false
  end
  session.job = job
  sessions[root] = session
  vim.bo[buf].bufhidden = 'hide'
  if old and api.nvim_buf_is_valid(old.buf) then
    api.nvim_buf_delete(old.buf, { force = true })
  end
  return true
end

---Open the problem of a list line in an editor window.
local function jump(line)
  local item = problems.at(line)
  if not item then
    return
  end
  if not api.nvim_buf_is_valid(item.bufnr) then
    window.warn('the file of this problem is closed')
    refresh()
    return
  end
  local target = neighbor(function(win)
    return api.nvim_win_get_buf(win) == item.bufnr
  end) or neighbor(function(win)
    return vim.bo[api.nvim_win_get_buf(win)].buftype == '' and not vim.wo[win].winfixbuf
  end) or neighbor(function(win)
    return vim.bo[api.nvim_win_get_buf(win)].filetype == 'tomori-home' and not vim.wo[win].winfixbuf
  end)
  if target then
    api.nvim_set_current_win(target)
  else
    local before = api.nvim_get_current_win()
    window.focus_editor()
    if api.nvim_get_current_win() ~= before then
      release(api.nvim_get_current_win())
    end
  end
  local ok, err = pcall(function()
    if api.nvim_get_current_buf() ~= item.bufnr then
      vim.cmd("normal! m'")
      api.nvim_win_set_buf(0, item.bufnr)
      vim.bo[item.bufnr].buflisted = true
    end
    -- Neovim follows edits made since the report, but refuses a line that is gone.
    if not pcall(vim.diagnostic.jump, { diagnostic = item }) then
      local last = api.nvim_buf_line_count(item.bufnr)
      api.nvim_win_set_cursor(0, { math.min(item.lnum + 1, last), item.col })
    end
  end)
  if not ok then
    window.warn('cannot open the problem: ' .. vim.fn.strtrans(tostring(err)))
  end
end

local function problem_keys(buf)
  local function map(modes, lhs, action, description)
    vim.keymap.set(modes, lhs, action, { buffer = buf, nowait = true, silent = true, desc = description })
  end
  local function jump_here()
    jump(api.nvim_win_get_cursor(0)[1])
  end
  map('n', '<CR>', jump_here, 'Open the problem')
  map('n', 'o', jump_here, 'Open the problem')
  map('n', 'q', function() M.hide() end, 'Hide the panel')
  map('n', '<Tab>', function() M.open('terminal') end, 'Show the terminal')

  -- The line of a press that is still held. A press that gives the panel its focus
  -- happens in another buffer, so only the moved cursor shows it here.
  local pressed
  local entered = false
  api.nvim_create_autocmd('BufEnter', {
    buffer = buf,
    callback = function()
      pressed, entered = nil, true
    end,
  })
  local function line_under_mouse()
    local position = vim.fn.getmousepos()
    local win = api.nvim_get_current_win()
    if position.winid == win
      and position.line > 0
      and vim.fn.screenpos(win, position.line, 1).row == position.screenrow
    then
      return position.line
    end
  end
  for count = 1, 4 do
    local prefix = count == 1 and '' or count .. '-'
    map('n', ('<%sLeftMouse>'):format(prefix), function()
      entered, pressed = false, line_under_mouse()
      if count == 1 or not pressed then
        api.nvim_feedkeys(vim.keycode('<LeftMouse>'), 'ni', false)
      else
        api.nvim_win_set_cursor(0, { pressed, 0 })
      end
    end, 'Select the problem')
    -- A drag selects text and ends in Visual mode, where only repeated clicks count.
    map(count == 1 and 'n' or { 'n', 'x' }, ('<%sLeftRelease>'):format(prefix), function()
      local line = line_under_mouse()
      local held = pressed or (entered and api.nvim_win_get_cursor(0)[1])
      pressed, entered = nil, false
      if line and line == held then
        if vim.fn.mode() ~= 'n' then
          vim.cmd.normal({ vim.keycode('<Esc>'), bang = true })
        end
        jump(line)
      end
    end, 'Open the problem')
  end
end

local function create(root)
  define_highlights()
  watch()
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = 'wipe'
  local standard, largest = heights()
  local before = vim.fn.winrestcmd()
  local ok, win = pcall(api.nvim_open_win, buf, true, {
    win = -1,
    split = 'below',
    height = math.min(preferred_height or standard, largest),
  })
  if not ok then
    api.nvim_buf_delete(buf, { force = true })
    window.warn('there is no room for the panel')
    return nil
  end
  panels[win] = {
    root = root,
    view = '',
    height = api.nvim_win_get_height(win),
    lines = vim.o.lines,
    before = before,
    after = sizes(),
  }
  return win
end

function show(view, root)
  local win = visible_panel() or create(root)
  if not win then
    return
  end
  if view == 'terminal' then
    if not show_terminal(win, root) then
      return
    end
  else
    place(win, problems.buffer(problem_keys), 'problems', root)
    problems.render(root, api.nvim_win_get_width(win))
  end
  update_title(win)
  focus(win)
end

local function blocked()
  if vim.fn.getcmdwintype() ~= '' then
    window.warn('close the command-line window before using the panel')
    return true
  end
  return false
end

---Return the project of the focused panel, or of the focused file.
local function current_root()
  local win = api.nvim_get_current_win()
  return is_panel(win) and panels[win].root or require('tomori.core.project').root()
end

---Show and focus one view of the panel for the current project.
---@param view 'terminal'|'problems'
function M.open(view)
  assert(vim.list_contains(VIEWS, view), 'unknown panel view')
  if not blocked() then
    show(view, current_root())
  end
end

---Hide the panel of this tab page. Shells keep running.
function M.hide()
  local win = visible_panel()
  if win and not blocked() then
    hide(win)
  end
end

---Hide a focused view, and otherwise show and focus it.
---@param view 'terminal'|'problems'
function M.toggle(view)
  assert(vim.list_contains(VIEWS, view), 'unknown panel view')
  if blocked() then
    return
  end
  local win = visible_panel()
  if win and panels[win].view == view then
    if win == api.nvim_get_current_win() then
      hide(win)
      return
    elseif panels[win].root == current_root() then
      focus(win)
      return
    end
  end
  show(view, current_root())
end

-- Click regions resolve only global functions.
function _G.TomoriBottomClick(id, _, button)
  local win = vim.fn.getmousepos().winid
  if button ~= 'l' or not is_panel(win) then
    return
  end
  -- The click is still being processed, so its window must not change yet.
  vim.schedule(function()
    if not is_panel(win) or blocked() then
      return
    end
    api.nvim_set_current_win(win)
    local panel = panels[win]
    if id == CLOSE then
      hide(win)
    elseif id == RESTART then
      show('terminal', panel.root)
    elseif VIEWS[id] == panel.view then
      focus(win)
    else
      show(VIEWS[id], panel.root)
    end
  end)
end

return M
