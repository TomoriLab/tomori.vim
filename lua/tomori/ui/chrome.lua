-- The application shell around the editor: colors, commands, click actions and the
-- file tabs of each window. Other surfaces load only when an action asks for them.
local M = {}

local api = vim.api

M.WINBAR = "%!v:lua.require'tomori.ui.tabline'.tabs()"

-- Each color pairs a true color with the closest useful entry of the 256-color palette.
local ink = {
  editor = { '#10151f', 234 },
  strip = { '#0c111a', 233 },
  surface = { '#141c29', 235 },
  raised = { '#1b2637', 236 },
  selected = { '#253c55', 24 },
  rule = { '#34445c', 240 },
  strong = { '#e3ebf6', 255 },
  text = { '#c7d2e2', 252 },
  muted = { '#91a4bd', 247 },
  faint = { '#62748d', 243 },
  accent = { '#74c9ff', 117 },
  primary = { '#397bd8', 26 },
  white = { '#ffffff', 231 },
  green = { '#82d5bb', 115 },
  amber = { '#ffb183', 216 },
  red = { '#fc8697', 210 },
  lavender = { '#c6a6fc', 183 },
}

-- Entries are { foreground, background, bold }. Text roles have no background, so
-- they stay readable on every surface and on selected rows.
local groups = {
  TomoriSurface = { 'text', 'surface' },
  TomoriRaised = { 'text', 'raised' },
  TomoriSelection = { 'strong', 'selected' },
  TomoriPrimary = { 'white', 'primary', true },
  TomoriStrong = { 'strong', nil, true },
  TomoriMuted = { 'muted' },
  TomoriAccent = { 'accent' },
  TomoriRule = { 'rule' },
  TomoriSuccess = { 'green' },
  TomoriAmber = { 'amber' },

  Normal = { 'text', 'editor' },
  NormalFloat = { 'text', 'surface' },
  FloatBorder = { 'rule', 'surface' },
  FloatTitle = { 'strong', 'surface', true },
  FloatFooter = { 'muted', 'surface' },
  Pmenu = { 'text', 'raised' },
  PmenuSel = { 'strong', 'selected' },
  PmenuSbar = { nil, 'raised' },
  PmenuThumb = { nil, 'rule' },
  CursorLine = { nil, 'surface' },
  Visual = { nil, 'selected' },
  LineNr = { 'faint' },
  SignColumn = { 'faint', 'editor' },
  FoldColumn = { 'faint', 'editor' },
  ColorColumn = { nil, 'surface' },
  CursorColumn = { nil, 'surface' },
  PmenuKind = { 'accent', 'raised' },
  PmenuExtra = { 'muted', 'raised' },
  CursorLineNr = { 'accent' },
  WinSeparator = { 'rule' },
  TabLine = { 'muted', 'strip' },
  TabLineFill = { 'muted', 'strip' },
  TabLineSel = { 'strong', 'editor', true },
  WinBar = { 'muted', 'strip' },
  WinBarNC = { 'muted', 'strip' },
  StatusLine = { 'text', 'strip' },
  StatusLineNC = { 'muted', 'strip' },

  TomoriPanel = { 'text', 'strip' },
  TomoriPanelTitle = { 'text', 'surface' },
  TomoriPicker = { 'text', 'surface' },
  TomoriPickerBorder = { 'rule', 'surface' },
  TomoriPickerInput = { 'strong', 'raised' },
  TomoriPickerMatch = { 'accent', nil, true },
  TomoriPickerPath = { 'muted' },
  TomoriPickerSelection = { 'strong', 'selected' },
  TomoriPickerTitle = { 'muted', 'surface' },

  TomoriMenu = { 'text', 'strip' },
  TomoriMenuOpen = { 'strong', 'selected' },
  TomoriTool = { 'muted', 'strip' },
  TomoriToolKey = { 'accent', 'strip' },
  TomoriSearch = { 'muted', 'raised' },
  TomoriSearchKey = { 'accent', 'raised' },
  TomoriTabAccent = { 'accent', 'editor' },
  TomoriTabPath = { 'muted', 'strip' },
  TomoriTabInactiveWindow = { 'text', 'editor' },
  TomoriTabRule = { 'rule', 'editor' },
  TomoriTabDirty = { 'amber', 'editor' },
  TomoriTabDirtyNC = { 'amber', 'strip' },

  TomoriMode = { 'white', 'primary', true },
  TomoriModeInsert = { 'strip', 'green', true },
  TomoriModeVisual = { 'strip', 'lavender', true },
  TomoriModeOther = { 'strip', 'amber', true },
  TomoriStatusMuted = { 'muted', 'strip' },
  TomoriStatusError = { 'red', 'strip' },
  TomoriStatusWarn = { 'amber', 'strip' },

  TomoriSecretsNormal = { 'text', 'surface' },
  TomoriSecretsBorder = { 'rule', 'surface' },
  TomoriSecretsTitle = { 'strong', 'surface', true },
  TomoriSecretsMuted = { 'muted' },
  TomoriSecretsSelected = { 'strong', 'selected' },
  TomoriSecretsWarning = { 'amber' },
  TomoriSecretsGood = { 'green' },
  TomoriSecretsError = { 'red' },
  TomoriPackagesDetail = { 'muted' },
  TomoriPackagesSelected = { 'strong', 'selected' },
  TomoriPackagesOn = { 'green' },
  TomoriPackagesOff = { 'muted' },
  TomoriPackagesWarn = { 'amber' },
  TomoriPackagesError = { 'red' },
  TomoriReleaseLabel = { 'muted' },
  TomoriReleaseSection = { 'strong', nil, true },
  TomoriReleaseAction = { 'accent' },
  TomoriReleaseOk = { 'green' },
  TomoriReleaseWarn = { 'amber' },
  TomoriReleaseError = { 'red' },
}

-- With a colorscheme chosen by the user, the shell borrows that scheme's own groups.
local borrowed = {
  TomoriSurface = 'NormalFloat',
  TomoriRaised = 'Pmenu',
  TomoriSelection = 'PmenuSel',
  TomoriMuted = 'Comment',
  TomoriAccent = 'Function',
  TomoriRule = 'WinSeparator',
  TomoriSuccess = 'DiagnosticOk',
  TomoriAmber = 'DiagnosticWarn',

  TomoriPanel = 'Normal',
  TomoriPanelTitle = 'TabLine',
  TomoriPicker = 'NormalFloat',
  TomoriPickerBorder = 'FloatBorder',
  TomoriPickerInput = 'Pmenu',
  TomoriPickerPath = 'Comment',
  TomoriPickerSelection = 'PmenuSel',
  TomoriPickerTitle = 'FloatTitle',

  TomoriMenu = 'TabLine',
  TomoriMenuOpen = 'PmenuSel',
  TomoriTool = 'TabLine',
  TomoriToolKey = 'TabLine',
  TomoriSearch = 'Pmenu',
  TomoriSearchKey = 'Pmenu',
  TomoriTabAccent = 'TabLineSel',
  TomoriTabPath = 'TabLineFill',
  TomoriTabInactiveWindow = 'TabLineSel',
  TomoriTabRule = 'TabLineSel',
  TomoriTabDirty = 'TabLineSel',
  TomoriTabDirtyNC = 'TabLine',

  TomoriMode = 'TomoriPrimary',
  TomoriModeInsert = 'TomoriPrimary',
  TomoriModeVisual = 'TomoriPrimary',
  TomoriModeOther = 'TomoriPrimary',
  TomoriStatusMuted = 'StatusLine',
  TomoriStatusError = 'StatusLine',
  TomoriStatusWarn = 'StatusLine',

  TomoriSecretsNormal = 'NormalFloat',
  TomoriSecretsBorder = 'FloatBorder',
  TomoriSecretsTitle = 'FloatTitle',
  TomoriSecretsMuted = 'Comment',
  TomoriSecretsSelected = 'PmenuSel',
  TomoriSecretsWarning = 'DiagnosticWarn',
  TomoriSecretsGood = 'DiagnosticOk',
  TomoriSecretsError = 'DiagnosticError',
  TomoriPackagesDetail = 'Comment',
  TomoriPackagesSelected = 'PmenuSel',
  TomoriPackagesOn = 'DiagnosticOk',
  TomoriPackagesOff = 'Comment',
  TomoriPackagesWarn = 'DiagnosticWarn',
  TomoriPackagesError = 'DiagnosticError',
  TomoriReleaseLabel = 'Comment',
  TomoriReleaseSection = 'Title',
  TomoriReleaseAction = 'Function',
  TomoriReleaseOk = 'DiagnosticOk',
  TomoriReleaseWarn = 'DiagnosticWarn',
  TomoriReleaseError = 'DiagnosticError',
}

---Color the shell. The editor's syntax groups are never changed.
function M.apply()
  if vim.g.colors_name then
    for name, target in pairs(borrowed) do
      api.nvim_set_hl(0, name, { link = target })
    end
    local accent = api.nvim_get_hl(0, { name = 'Function', link = false })
    api.nvim_set_hl(0, 'TomoriPrimary', {
      fg = accent.fg,
      ctermfg = accent.ctermfg,
      reverse = true,
      bold = true,
      cterm = { reverse = true, bold = true },
    })
    api.nvim_set_hl(0, 'TomoriStrong', { bold = true, cterm = { bold = true } })
    return
  end
  for name, spec in pairs(groups) do
    local fg, bg = ink[spec[1]] or {}, ink[spec[2]] or {}
    local bold = spec[3] or nil
    api.nvim_set_hl(0, name, {
      fg = fg[1],
      ctermfg = fg[2],
      bg = bg[1],
      ctermbg = bg[2],
      bold = bold,
      cterm = bold and { bold = true },
    })
  end
end

---Call a function of a surface that loads on demand.
local function surface(module, method, ...)
  local loaded, result = pcall(require, module)
  if loaded then
    result[method](...)
  elseif tostring(result):find("module '" .. module .. "' not found", 1, true) then
    require('tomori.core.window').warn(module .. ' is not included in this release')
  else
    error(result, 0)
  end
end

local pending

---Run an action from Normal mode. Input modes end first, so that text typed
---afterwards cannot reach the wrong buffer.
function M.run(action)
  if vim.fn.getcmdwintype() ~= '' then
    require('tomori.core.window').warn('close the command-line window first')
    return
  end
  if api.nvim_get_mode().mode:find('^[iRtsS\19]') then
    pending = action
    local keys = vim.keycode("<C-\\><C-n><Cmd>lua require('tomori.ui.chrome').resume()<CR>")
    api.nvim_feedkeys(keys, 'ni', false)
    return
  end
  action()
end

---Finish an action that waited for an input mode to end.
function M.resume()
  local action = pending
  pending = nil
  if action then
    action()
  end
end

local function command(name)
  return function()
    vim.cmd(name)
  end
end

local function menu(name)
  return function()
    surface('tomori.ui.actions', 'open', name, require('tomori.ui.tabline').column(name))
  end
end

local function palette()
  surface('tomori.ui.actions', 'open')
end

local actions = {
  home = command('TomoriHome'),
  File = menu('File'),
  Edit = menu('Edit'),
  View = menu('View'),
  Go = menu('Go'),
  Help = menu('Help'),
  palette = palette,
  files = command('TomoriFiles'),
  terminal = command('TomoriTerminal'),
  problems = command('TomoriProblems'),
  completion = command('TomoriCompletion'),
  settings = command('Settings'),
  explorer = command('TomoriExplorer'),
  tabpage = command('tabnext'),
}

-- A click region carries one number, so every action has a fixed position.
local names = vim.tbl_keys(actions)
table.sort(names)
local ids = {}
for id, name in ipairs(names) do
  ids[name] = id
end

---Wrap already escaped statusline text in the click region of an action.
function M.region(name, text)
  return ('%%%d@v:lua.TomoriChromeClick@%s%%X'):format(ids[name], text)
end

---Report whether a dialog has focus. It may hold unsaved or sensitive input, so
---controls behind it wait until it is closed.
function M.blocked()
  if api.nvim_win_get_config(0).relative == '' then
    return false
  end
  require('tomori.core.window').warn('close the open dialog first')
  return true
end

-- Click regions resolve only global functions.
function _G.TomoriChromeClick(id, clicks, button)
  -- The first click of a pair already acted.
  if button == 'l' and clicks == 1 and names[id] then
    local name = names[id]
    -- Menus restore the mode they were opened from, so they must see it.
    if name == 'palette' or name:match('^%u') then
      actions[name]()
    elseif not M.blocked() then
      M.run(actions[name])
    end
  end
end

local function owns_tabs(win)
  local buf = api.nvim_win_get_buf(win)
  local bo = vim.bo[buf]
  return api.nvim_win_get_config(win).relative == ''
    and (bo.buftype == '' or bo.buftype == 'terminal' and bo.buflisted)
    and bo.filetype ~= 'tomori-home'
    and not vim.wo[win].winfixbuf
    and not vim.wo[win].previewwindow
end

---Show or remove the file tabs of one window. A winbar set by anyone else stays.
local function sync_window(win)
  if not api.nvim_win_is_valid(win) then
    return
  end
  local current = api.nvim_get_option_value('winbar', { win = win })
  if current ~= '' and current ~= M.WINBAR then
    return
  end
  local wanted = owns_tabs(win) and M.WINBAR or ''
  -- A one-line window has no room for tabs.
  if wanted == current or (wanted ~= '' and api.nvim_win_get_height(win) < 3) then
    return
  end
  pcall(api.nvim_set_option_value, 'winbar', wanted, { win = win, scope = 'local' })
end

local scheduled = false

local function sync_later()
  if scheduled then
    return
  end
  scheduled = true
  vim.schedule(function()
    scheduled = false
    for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
      sync_window(win)
    end
    -- Of several editor windows, only the one used last lists every file. A new
    -- panel briefly shows a file, so this is decided after its caller finished.
    local win = api.nvim_get_current_win()
    if vim.wo[win].winbar == M.WINBAR and require('tomori.ui.tabline').set_main(win) then
      vim.cmd('redrawstatus!')
    end
  end)
end

---Tabs and the title bar change only after these events, not on each redraw.
local refreshing = false

local function refresh_tabs(event)
  -- Prompts, menus and other scratch buffers never appear in the tabs.
  if event.event ~= 'DirChanged' and not require('tomori.ui.tabline').shows(event.buf) then
    return
  end
  require('tomori.ui.tabline').invalidate()
  if refreshing then
    return
  end
  refreshing = true
  vim.schedule(function()
    refreshing = false
    -- Delete events run before the buffer is gone.
    require('tomori.ui.tabline').invalidate()
    vim.cmd.redrawtabline()
    vim.cmd('redrawstatus!')
  end)
end

local function setup_commands()
  local commands = {
    {
      'TomoriHome',
      'Open the start page',
      { '<leader>uh' },
      function()
        surface('tomori.ui.home', 'open')
      end,
    },
    { 'TomoriPalette', 'Search all commands', { '<leader>p', '<F1>' }, palette },
    {
      'TomoriTerminal',
      'Toggle the terminal panel',
      { '<leader>tt' },
      function()
        surface('tomori.ui.panel', 'toggle', 'terminal')
      end,
    },
    {
      'TomoriProblems',
      'Toggle the problems panel',
      { '<leader>xd' },
      function()
        surface('tomori.ui.panel', 'toggle', 'problems')
      end,
    },
  }
  for _, entry in ipairs(commands) do
    local name, desc, keys, action = unpack(entry)
    api.nvim_create_user_command(name, function()
      if action == palette then
        action()
      else
        M.run(action)
      end
    end, { desc = desc })
    for _, lhs in ipairs(keys) do
      vim.keymap.set('n', lhs, ('<Cmd>%s<CR>'):format(name), { desc = desc })
    end
  end
  vim.keymap.set({ 'i', 'x' }, '<F1>', '<Cmd>TomoriPalette<CR>', { desc = 'Search all commands' })
end

local function open_home()
  if vim.fn.argc() > 0 or #api.nvim_list_uis() == 0 then
    return
  end
  -- A broken start page must not prevent editing.
  local ok, message = pcall(surface, 'tomori.ui.home', 'startup')
  if not ok then
    require('tomori.core.window').warn('cannot open the start page: ' .. tostring(message))
  end
end

function M.setup(group)
  setup_commands()

  local function on(events, callback, options)
    api.nvim_create_autocmd(events, vim.tbl_extend('force', { group = group, callback = callback }, options or {}))
  end

  on({ 'ModeChanged', 'LspAttach', 'LspDetach' }, function()
    vim.cmd.redrawstatus()
  end)
  on({ 'DiagnosticChanged', 'BufDelete', 'BufWipeout' }, function()
    require('tomori.ui.statusline').invalidate()
    vim.schedule(function()
      require('tomori.ui.statusline').invalidate()
      vim.cmd.redrawstatus()
    end)
  end)

  on({ 'BufAdd', 'BufDelete', 'BufWipeout', 'BufFilePost', 'DirChanged', 'TermOpen' }, refresh_tabs)
  local modified_event, pattern = require('tomori.core').modified_event()
  on(modified_event, refresh_tabs, { pattern = pattern })
  on('OptionSet', function(event)
    refresh_tabs(event)
    if vim.fn.bufwinid(event.buf) ~= -1 then
      sync_later()
    end
  end, { pattern = { 'buflisted', 'buftype' } })
  on({ 'TabNew', 'TabClosed', 'VimResized' }, function()
    vim.schedule(vim.cmd.redrawtabline)
  end)

  -- The current window gets its tabs before it is drawn. Windows whose options are
  -- set after these events are corrected once the caller has finished.
  on({ 'BufWinEnter', 'BufEnter', 'TermOpen', 'WinNew', 'WinEnter' }, function()
    local win = api.nvim_get_current_win()
    sync_window(win)
    -- A dialog does not change the windows below it.
    if api.nvim_win_get_config(win).relative == '' then
      sync_later()
    end
  end)
  on({ 'WinResized', 'WinClosed' }, sync_later)
  on('FileType', sync_later, { pattern = 'tomori-home' })

  if vim.v.vim_did_enter == 0 then
    -- Nested events let the start page behave like any other opened buffer.
    on('VimEnter', open_home, { once = true, nested = true })
  end
  sync_later()
end

return M
