local M = {}

-- Colors follow the VS Code Dark Modern theme. Translucent colors are blended.
local c = {
  bg = '#1f1f1f',
  chrome = '#181818',
  widget = '#202020',
  input = '#313131',
  border = '#2b2b2b',
  widget_border = '#454545',
  line = '#282828',
  hover = '#2a2d2e',
  selection = '#264f78',
  list_active = '#04395e',
  match = '#9e6a03',
  match_other = '#623315',
  accent = '#0078d4',
  fg = '#cccccc',
  muted = '#9d9d9d',
  faint = '#6e7681',
  white = '#ffffff',
  link = '#4daafc',
  error = '#f85149',
  warn = '#cca700',
  info = '#3794ff',
  added = '#2ea043',
  comment = '#6a9955',
  string = '#ce9178',
  escape = '#d7ba7d',
  regexp = '#d16969',
  number = '#b5cea8',
  keyword = '#569cd6',
  control = '#c586c0',
  func = '#dcdcaa',
  type = '#4ec9b0',
  variable = '#9cdcfe',
  constant = '#4fc1ff',
  operator = '#d4d4d4',
  tag = '#808080',
}

local interface = {
  TomoriMode = { fg = c.white, bg = c.accent, bold = true },
  TomoriStatusError = { fg = c.error, bg = c.chrome },
  TomoriStatusWarn = { fg = c.warn, bg = c.chrome },
  TomoriTabAccent = { fg = c.accent, bg = c.bg },
  TomoriTabPath = { fg = c.faint, bg = c.chrome },
  TomoriPanelTitle = { fg = c.fg, bg = c.chrome },
  TomoriPanel = { fg = c.fg, bg = c.chrome },
  TomoriPicker = { fg = c.fg, bg = c.widget },
  TomoriPickerInput = { fg = c.fg, bg = c.input },
  TomoriPickerBorder = { fg = c.widget_border, bg = c.widget },
  TomoriPickerTitle = { fg = c.muted, bg = c.widget },
  TomoriPickerSelection = { fg = c.white, bg = c.list_active },
  TomoriPickerMatch = { fg = c.link, bold = true },
  TomoriPickerPath = { fg = c.faint },
}

local groups = {
  Normal = { fg = c.fg, bg = c.bg },
  NormalFloat = { fg = c.fg, bg = c.widget },
  FloatBorder = { fg = c.widget_border, bg = c.widget },
  FloatTitle = { fg = c.fg, bg = c.widget, bold = true },
  FloatFooter = { fg = c.muted, bg = c.widget },
  Cursor = { fg = c.bg, bg = '#aeafad' },
  CursorLine = { bg = c.line },
  CursorColumn = { bg = c.line },
  ColorColumn = { bg = c.line },
  LineNr = { fg = c.faint },
  CursorLineNr = { fg = c.fg },
  SignColumn = { bg = c.bg },
  FoldColumn = { fg = c.faint, bg = c.bg },
  Folded = { fg = c.muted, bg = '#212d3a' },
  WinSeparator = { fg = c.border },
  StatusLine = { fg = c.fg, bg = c.chrome },
  StatusLineNC = { fg = c.muted, bg = c.chrome },
  TabLine = { fg = c.muted, bg = c.chrome },
  TabLineSel = { fg = c.white, bg = c.bg },
  TabLineFill = { fg = c.faint, bg = c.chrome },
  WinBar = { fg = c.muted, bg = c.bg },
  WinBarNC = { fg = c.faint, bg = c.bg },
  Visual = { bg = c.selection },
  Search = { bg = c.match_other },
  CurSearch = { fg = c.white, bg = c.match },
  IncSearch = { link = 'CurSearch' },
  Substitute = { link = 'CurSearch' },
  MatchParen = { fg = c.white, bg = '#3a3d41', bold = true },
  Pmenu = { fg = c.fg, bg = c.widget },
  PmenuSel = { fg = c.white, bg = c.list_active },
  PmenuKind = { fg = c.constant, bg = c.widget },
  PmenuExtra = { fg = c.muted, bg = c.widget },
  PmenuMatch = { fg = c.link, bold = true },
  PmenuMatchSel = { fg = c.link, bold = true },
  PmenuSbar = { bg = c.widget },
  PmenuThumb = { bg = '#4f4f4f' },
  WildMenu = { link = 'PmenuSel' },
  QuickFixLine = { bg = c.list_active },
  NonText = { fg = '#505050' },
  Whitespace = { fg = '#3b3b3b' },
  SpecialKey = { fg = '#505050' },
  Conceal = { fg = c.muted },
  Directory = { fg = c.link },
  Title = { fg = c.keyword, bold = true },
  ErrorMsg = { fg = c.error },
  WarningMsg = { fg = c.warn },
  MoreMsg = { fg = c.info },
  Question = { fg = c.info },
  ModeMsg = { fg = c.fg },
  Added = { fg = c.added },
  Changed = { fg = c.accent },
  Removed = { fg = c.error },
  DiffAdd = { bg = '#23391f' },
  DiffChange = { bg = '#1b2f45' },
  DiffDelete = { fg = '#6b3a3a', bg = '#3f1f1f' },
  DiffText = { bg = '#26507a' },
  SpellBad = { sp = c.info, undercurl = true },
  SpellCap = { sp = c.warn, undercurl = true },
  SpellLocal = { sp = c.added, undercurl = true },
  SpellRare = { sp = c.control, undercurl = true },

  DiagnosticError = { fg = c.error },
  DiagnosticWarn = { fg = c.warn },
  DiagnosticInfo = { fg = c.info },
  DiagnosticHint = { fg = c.muted },
  DiagnosticOk = { fg = c.added },
  DiagnosticUnderlineError = { sp = c.error, undercurl = true },
  DiagnosticUnderlineWarn = { sp = c.warn, undercurl = true },
  DiagnosticUnderlineInfo = { sp = c.info, undercurl = true },
  DiagnosticUnderlineHint = { sp = c.muted, undercurl = true },
  DiagnosticUnnecessary = { fg = c.faint },
  LspReferenceText = { bg = '#343434' },
  LspReferenceRead = { bg = '#343434' },
  LspReferenceWrite = { bg = '#28435a' },
  LspInlayHint = { fg = '#969696', bg = '#252525' },
  LspCodeLens = { fg = '#999999' },
  LspSignatureActiveParameter = { fg = c.link, bold = true },

  Comment = { fg = c.comment },
  Constant = { fg = c.constant },
  String = { fg = c.string },
  Character = { fg = c.string },
  Number = { fg = c.number },
  Boolean = { fg = c.keyword },
  Float = { fg = c.number },
  Identifier = { fg = c.variable },
  Function = { fg = c.func },
  Statement = { fg = c.control },
  Keyword = { fg = c.keyword },
  Operator = { fg = c.operator },
  PreProc = { fg = c.control },
  Define = { fg = c.keyword },
  Macro = { fg = c.keyword },
  Type = { fg = c.type },
  StorageClass = { fg = c.keyword },
  Structure = { fg = c.keyword },
  Typedef = { fg = c.keyword },
  Special = { fg = c.escape },
  Tag = { fg = c.keyword },
  Delimiter = { fg = c.fg },
  Underlined = { fg = c.link, underline = true },
  Error = { fg = c.error },
  Todo = { fg = c.comment, bold = true },

  ['@variable'] = { fg = c.variable },
  ['@variable.builtin'] = { fg = c.keyword },
  ['@variable.parameter'] = { fg = c.variable },
  ['@variable.member'] = { fg = c.variable },
  ['@property'] = { fg = c.variable },
  ['@constant'] = { fg = c.constant },
  ['@constant.builtin'] = { fg = c.keyword },
  ['@module'] = { fg = c.type },
  ['@string.escape'] = { fg = c.escape },
  ['@string.regexp'] = { fg = c.regexp },
  ['@string.special.url'] = { fg = c.link, underline = true },
  ['@type.builtin'] = { fg = c.type },
  ['@attribute'] = { fg = c.func },
  ['@constructor'] = { fg = c.type },
  ['@function.builtin'] = { fg = c.func },
  ['@function.macro'] = { fg = c.keyword },
  ['@keyword'] = { fg = c.keyword },
  ['@keyword.conditional'] = { fg = c.control },
  ['@keyword.repeat'] = { fg = c.control },
  ['@keyword.return'] = { fg = c.control },
  ['@keyword.exception'] = { fg = c.control },
  ['@keyword.import'] = { fg = c.control },
  ['@keyword.coroutine'] = { fg = c.control },
  ['@punctuation'] = { fg = c.fg },
  ['@punctuation.special'] = { fg = c.keyword },
  ['@tag'] = { fg = c.keyword },
  ['@tag.builtin'] = { fg = c.keyword },
  ['@tag.attribute'] = { fg = c.variable },
  ['@tag.delimiter'] = { fg = c.tag },
  ['@markup.heading'] = { fg = c.keyword, bold = true },
  ['@markup.raw'] = { fg = c.string },
  ['@markup.link'] = { fg = c.string },
  ['@markup.link.url'] = { fg = c.link, underline = true },
  ['@markup.list'] = { fg = '#6796e6' },
  ['@markup.quote'] = { fg = c.comment },
  ['@lsp.typemod.variable.readonly'] = { fg = c.constant },
  ['@lsp.typemod.property.readonly'] = { fg = c.constant },
}

local terminal = {
  '#000000', '#cd3131', '#0dbc79', '#e5e510', '#2472c8', '#bc3fbc', '#11a8cd', '#e5e5e5',
  '#666666', '#f14c4c', '#23d18b', '#f5f543', '#3b8eea', '#d670d6', '#29b8db', '#e5e5e5',
}

---Approximate a color in the xterm palette for terminals without true color.
local function xterm(hex)
  if not hex then
    return nil
  end
  local rgb = {}
  for part in hex:gmatch('%x%x') do
    rgb[#rgb + 1] = tonumber(part, 16)
  end
  local function distance(r, g, b)
    return (rgb[1] - r) ^ 2 + (rgb[2] - g) ^ 2 + (rgb[3] - b) ^ 2
  end
  local function step(value)
    return value < 48 and 0 or value < 115 and 1 or math.floor((value - 35) / 40)
  end
  local function level(index)
    return index == 0 and 0 or 55 + index * 40
  end
  local r, g, b = step(rgb[1]), step(rgb[2]), step(rgb[3])
  local average = (rgb[1] + rgb[2] + rgb[3]) / 3
  local gray = math.max(0, math.min(23, math.floor((average - 8) / 10 + 0.5)))
  local shade = 8 + gray * 10
  if distance(shade, shade, shade) < distance(level(r), level(g), level(b)) then
    return 232 + gray
  end
  return 16 + 36 * r + 6 * g + b
end

local function set(specs)
  for name, spec in pairs(specs) do
    if not spec.link then
      spec.ctermfg = xterm(spec.fg)
      spec.ctermbg = xterm(spec.bg)
    end
    vim.api.nvim_set_hl(0, name, spec)
  end
end

function M.apply_interface()
  set(interface)
end

function M.apply()
  vim.g.colors_name = nil
  vim.o.background = 'dark'
  vim.cmd.highlight('clear')
  set(groups)
  set(interface)
  for index, color in ipairs(terminal) do
    vim.g['terminal_color_' .. (index - 1)] = color
  end
end

return M
