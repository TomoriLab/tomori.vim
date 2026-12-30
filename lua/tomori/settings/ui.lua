-- Settings dialog. Edits stay in a draft until the user saves. The rows are ordinary
-- buffer text; the switches, bars and inspector are drawn over or beside that text.
local schema = require('tomori.settings.schema')
local settings = require('tomori.settings')
local store = require('tomori.settings.store')
local controls = require('tomori.settings.controls')
local profile = require('tomori.profile')
local mouse = require('tomori.ui.mouse')

local M = {}

local NAMESPACE = vim.api.nvim_create_namespace('tomori_settings')
local MAX_WIDTH = 72
-- With an inspector, the list takes about half of the dialog.
local WIDE_MIN, WIDE_MAX, WIDE_MARGIN = 84, 100, 10

-- Other Tomori screens, listed below the preferences. Keys must not reuse a settings key.
local TOOLS = {
  { key = 'e', label = 'File explorer', command = 'TomoriExplorer', shortcut = 'Space e' },
  { key = 'p', label = 'Plugins', command = 'TomoriPlugins', shortcut = 'Space u p' },
  { key = 'c', label = 'API credentials', command = 'TomoriSecrets', shortcut = 'Space u s' },
  { key = 'v', label = 'Version and updates', command = 'TomoriVersion', shortcut = 'Space u v' },
  { key = 'i', label = 'Inline AI completion', command = 'TomoriCompletion', shortcut = 'Space a i', feature = 'completion' },
  { key = 'a', label = 'choco-pi agent', command = 'TomoriAgent', shortcut = 'Space a a', feature = 'agent' },
}

-- Holds the open window's state, or nil while the window is closed.
local state
-- Edits from a window that closed without Save or Cancel, or nil.
local pending

local function define_highlights()
  local groups = {
    TomoriSettingsNormal = { fg = '#c7d2e2', bg = '#141c29', ctermfg = 252, ctermbg = 234 },
    TomoriSettingsBorder = { fg = '#34445c', bg = '#141c29', ctermfg = 239, ctermbg = 234 },
    TomoriSettingsBar = { fg = '#91a4bd', bg = '#1b2637', ctermfg = 247, ctermbg = 236 },
    TomoriSettingsBarBorder = { fg = '#34445c', bg = '#1b2637', ctermfg = 239, ctermbg = 236 },
    TomoriSettingsTitle = { fg = '#e3ebf6', bg = '#1b2637', bold = true, ctermfg = 255, ctermbg = 236 },
    TomoriSettingsBrand = { fg = '#74c9ff', bg = '#1b2637', ctermfg = 117, ctermbg = 236 },
    TomoriSettingsBarModified = { fg = '#ffb183', bg = '#1b2637', ctermfg = 216, ctermbg = 236 },
    TomoriSettingsBarError = { fg = '#fc8697', bg = '#1b2637', bold = true, ctermfg = 210, ctermbg = 236 },
    TomoriSettingsButton = { fg = '#e3ebf6', bg = '#34445c', ctermfg = 255, ctermbg = 239 },
    TomoriSettingsPrimary = { fg = '#ffffff', bg = '#397bd8', bold = true, ctermfg = 231, ctermbg = 26 },
    TomoriSettingsPressed = { fg = '#10151f', bg = '#74c9ff', bold = true, ctermfg = 233, ctermbg = 117 },
    TomoriSettingsDisabled = { fg = '#91a4bd', bg = '#1b2637', strikethrough = true, ctermfg = 247, ctermbg = 236 },
    TomoriSettingsSection = { fg = '#74c9ff', bold = true, ctermfg = 117 },
    TomoriSettingsSelected = { bg = '#253c55', ctermbg = 24 },
    TomoriSettingsLabel = { fg = '#e3ebf6', bold = true, ctermfg = 255 },
    TomoriSettingsAccent = { fg = '#74c9ff', ctermfg = 117 },
    TomoriSettingsOn = { fg = '#82d5bb', ctermfg = 115 },
    TomoriSettingsOff = { fg = '#91a4bd', ctermfg = 247 },
    TomoriSettingsTrackOn = { fg = '#397bd8', ctermfg = 33 },
    TomoriSettingsTrackOff = { fg = '#5a6d88', ctermfg = 243 },
    TomoriSettingsNumber = { fg = '#74c9ff', ctermfg = 117 },
    TomoriSettingsModified = { fg = '#ffb183', ctermfg = 216 },
    TomoriSettingsMuted = { fg = '#91a4bd', ctermfg = 247 },
    TomoriSettingsError = { fg = '#fc8697', ctermfg = 210 },
    TomoriSettingsPanel = { fg = '#c7d2e2', bg = '#0c111a', ctermfg = 252, ctermbg = 233 },
    TomoriSettingsPanelBorder = { fg = '#34445c', bg = '#0c111a', ctermfg = 239, ctermbg = 233 },
    TomoriSettingsPanelTitle = { fg = '#e3ebf6', bg = '#0c111a', bold = true, ctermfg = 255, ctermbg = 233 },
    TomoriSettingsPanelAccent = { fg = '#74c9ff', bg = '#0c111a', ctermfg = 117, ctermbg = 233 },
    TomoriSettingsPanelMuted = { fg = '#91a4bd', bg = '#0c111a', ctermfg = 247, ctermbg = 233 },
    TomoriSettingsPanelModified = { fg = '#ffb183', bg = '#0c111a', ctermfg = 216, ctermbg = 233 },
    TomoriSettingsPanelError = { fg = '#fc8697', bg = '#0c111a', ctermfg = 210, ctermbg = 233 },
  }
  for name, definition in pairs(groups) do
    definition.default = true
    vim.api.nvim_set_hl(0, name, definition)
  end
end

-- Return the glyph, or its replacement where 'ambiwidth' would draw it two cells wide.
local function glyph(character, replacement)
  return vim.fn.strdisplaywidth(character) == 1 and character or replacement
end

local function wrap_text(text, width)
  local lines, line = {}, ''
  for word in text:gmatch('%S+') do
    if line ~= '' and vim.fn.strdisplaywidth(line .. ' ' .. word) > width then
      lines[#lines + 1] = line
      line = ''
    end
    line = line == '' and word or line .. ' ' .. word
    -- Long words, such as file paths, are split so that no part is cut off.
    while vim.fn.strdisplaywidth(line) > width do
      local length = vim.fn.strchars(line) - 1
      while length > 1 and vim.fn.strdisplaywidth(vim.fn.strcharpart(line, 0, length)) > width do
        length = length - 1
      end
      if length < 1 then
        break
      end
      lines[#lines + 1] = vim.fn.strcharpart(line, 0, length)
      line = vim.fn.strcharpart(line, length)
    end
  end
  lines[#lines + 1] = line
  return lines
end

local function row_count()
  return #schema.items + #TOOLS
end

local function selected_tool()
  return TOOLS[state.selected - #schema.items]
end

local function tool_problem(tool)
  return tool.feature and profile.unavailable(tool.feature)
end

local function changed_keys()
  local keys = {}
  for _, item in ipairs(schema.items) do
    if state.draft[item.key] ~= state.saved[item.key] then
      keys[#keys + 1] = item.key
    end
  end
  return keys
end

-- Describes the selection, including limits set by the installed profile.
local function describe()
  local tool = selected_tool()
  if tool then
    return tool_problem(tool) or ('Open with %s or Enter. Elsewhere, use :%s or %s.'):format(tool.key, tool.command, tool.shortcut)
  end
  local item = schema.items[state.selected]
  if item.key == 'lsp' and #profile.get().languages == 0 then
    return profile.explain('Language support')
  end
  if item.key == 'formatOnSave' and not profile.has_language('python') then
    return profile.explain('Python formatting')
  end
  return item.description
end

-- Messages below the description, as { text, is_error } pairs.
local function messages()
  local list = {}
  if settings.needs_restart(state.draft) then
    list[1] = { 'Restart Tomori to apply the language server change.', false }
  end
  if state.notice then
    list[#list + 1] = { state.notice, state.is_error }
  end
  return list
end

-- The value text in the buffer and the control drawn over it. Both have the same width.
local function value_display(item, value)
  if item.choices then
    return ('< %d >'):format(value), 'TomoriSettingsNumber'
  end
  -- The knob changes sides, so the state does not depend on color. A thin track
  -- keeps the switches of adjacent rows apart.
  local knob, track = glyph('●', 'o'), glyph('━', '-'):rep(2)
  if value then
    return '[x] On ', 'TomoriSettingsOn', {
      { track, 'TomoriSettingsTrackOn' },
      { knob, 'TomoriSettingsLabel' },
      { ' On ', 'TomoriSettingsOn' },
    }
  end
  return '[ ] Off', 'TomoriSettingsOff', {
    { knob, 'TomoriSettingsOff' },
    { track, 'TomoriSettingsTrackOff' },
    { ' Off', 'TomoriSettingsOff' },
  }
end

-- Builds the buffer content. Rows map each item index to its line number, and
-- values map it to the byte range of its value. The messages follow the rows
-- unless an inspector shows them.
local function build(width, wide)
  local lines, marks, rows, values = {}, {}, {}, {}
  local function add(text, group)
    lines[#lines + 1] = text
    if group then
      marks[#marks + 1] = { line = #lines, from = 0, to = #text, group = group }
    end
  end

  local function add_row(index, label, text, group, modified, overlay)
    local selected = index == state.selected
    local prefix = (selected and ' > ' or '   ') .. (modified and '* ' or '  ')
    -- The value stays visible on narrow screens; the label is shortened instead.
    local room = math.max(0, width - #prefix - #text - 2)
    if #label > room then
      label = room > 3 and label:sub(1, room - 2) .. '..' or label:sub(1, room)
    end
    local before = prefix .. label .. (' '):rep(room - #label + 1)
    add(before .. text .. ' ')
    rows[index], values[index] = #lines, { from = #before + 1, to = #before + #text }
    if selected then
      marks[#marks + 1] = { line = #lines, from = 0, to = #lines[#lines], group = 'TomoriSettingsSelected', priority = 90 }
      marks[#marks + 1] = { line = #lines, from = #prefix, to = #prefix + #label, group = 'TomoriSettingsLabel' }
      marks[#marks + 1] = { line = #lines, from = 0, overlay = { { glyph('▎', '>') .. '  ', 'TomoriSettingsAccent' } } }
    end
    marks[#marks + 1] = { line = #lines, from = #before, to = #before + #text, group = group }
    if overlay then
      marks[#marks + 1] = { line = #lines, from = #before, overlay = overlay }
    end
    if modified then
      marks[#marks + 1] = { line = #lines, from = 3, overlay = { { glyph('•', '*'), 'TomoriSettingsModified' } } }
    end
  end

  if wide then
    add('')
  end
  local section
  for index, item in ipairs(schema.items) do
    if item.section ~= section then
      if section then
        add('')
      end
      section = item.section
      add(' ' .. section, 'TomoriSettingsSection')
    end
    local value = state.draft[item.key]
    local text, group, overlay = value_display(item, value)
    add_row(index, item.label, text, group, value ~= state.saved[item.key], overlay)
  end

  add('')
  add(' Tools', 'TomoriSettingsSection')
  for index, tool in ipairs(TOOLS) do
    if tool_problem(tool) then
      add_row(#schema.items + index, tool.label, 'Not installed', 'TomoriSettingsOff', false)
    else
      add_row(#schema.items + index, tool.label, ('Open [%s]'):format(tool.key), 'TomoriSettingsNumber', false, {
        { 'Open ', 'TomoriSettingsNumber' },
        { (' %s '):format(tool.key), 'TomoriSettingsMuted' },
      })
    end
  end

  add('')
  if not wide then
    local text_width = math.max(1, width - 2)
    for _, line in ipairs(wrap_text(describe(), text_width)) do
      add(' ' .. line, 'TomoriSettingsMuted')
    end
    for _, message in ipairs(messages()) do
      for _, line in ipairs(wrap_text(message[1], text_width)) do
        add(' ' .. line, message[2] and 'TomoriSettingsError' or 'TomoriSettingsModified')
      end
    end
  end
  return lines, marks, rows, values
end

-- Assigned below. The controls refer to them.
local change, close, save, reset, open_tool, set_value, dismiss

local function button(id, text, action, group)
  return { text, state.pressed == id and 'TomoriSettingsPressed' or group or 'TomoriSettingsButton', id = id, action = action }
end

-- Builds the inspector as one list of items for each line, and reports whether
-- every message fits.
local function inspect_selection(width, height)
  local rows = {}
  local text_width = width - 4
  local function add(...)
    rows[#rows + 1] = { { '  ' }, ... }
  end
  local function fact(name, value, group)
    add({ ('%-10s'):format(name), 'TomoriSettingsPanelMuted' }, { value, group })
  end

  local tool, item = selected_tool(), schema.items[state.selected]
  rows[1] = {}
  add({ item and item.section or 'Tools', 'TomoriSettingsPanelAccent' })
  add({ (item or tool).label, 'TomoriSettingsPanelTitle' })
  rows[#rows + 1] = {}
  local problem = tool and tool_problem(tool)
  -- The control comes before the description, whose length varies, so that it is
  -- on the same line for every selection.
  if item then
    local options = {}
    for _, value in ipairs(item.choices or { false, true }) do
      local text = item.choices and (' %d '):format(value) or value and ' On ' or ' Off '
      local active = state.draft[item.key] == value
      options[#options + 1] = button('value ' .. tostring(value), text, function()
        set_value(value)
      end, active and 'TomoriSettingsPrimary' or nil)
      options[#options + 1] = { ' ' }
    end
    add(unpack(options))
  elseif problem then
    add({ 'Not installed', 'TomoriSettingsPanelMuted' })
  else
    add(button('open', ' Open ', function()
      open_tool(tool)
    end, 'TomoriSettingsPrimary'))
  end
  rows[#rows + 1] = {}
  for _, line in ipairs(wrap_text(tool and (problem or 'Opens in its own window.') or describe(), text_width)) do
    add({ line })
  end
  rows[#rows + 1] = {}

  if item then
    local function shown(value)
      return item.choices and tostring(value) or value and 'On' or 'Off'
    end
    fact('Saved', shown(state.saved[item.key]))
    fact('Default', shown(item.default))
  elseif not problem then
    fact('Command', ':' .. tool.command)
    fact('Shortcut', tool.shortcut)
  end

  local fits = true
  for index, message in ipairs(messages()) do
    if index == 1 then
      rows[#rows + 1] = {}
    end
    for _, line in ipairs(wrap_text(message[1], text_width)) do
      -- The last line stays empty, like the first.
      if #rows >= height - 1 then
        fits = false
        break
      end
      add({ line, message[2] and 'TomoriSettingsPanelError' or 'TomoriSettingsPanelModified' })
    end
  end
  return rows, fits
end

-- Returns the first alternative that fits, so narrow bars lose the least useful parts first.
local function first_fit(alternatives, width)
  for _, items in ipairs(alternatives) do
    local chunks, regions = controls.compose(items, width, 'TomoriSettingsBar')
    if chunks then
      return chunks, regions
    end
  end
  return { { (' '):rep(width), 'TomoriSettingsBar' } }, {}
end

local function title_bar(width)
  local status, group = '', 'TomoriSettingsBarModified'
  local count = #changed_keys()
  if state.is_error then
    status, group = state.snapshot.problem and 'Saving disabled' or 'Not saved', 'TomoriSettingsBarError'
  elseif count > 0 then
    status = ('%d unsaved %s'):format(count, count == 1 and 'change' or 'changes')
  end
  local brand = { ' ' .. glyph('◈', '*') .. ' ', 'TomoriSettingsBrand' }
  local title = { ' Settings ', 'TomoriSettingsTitle' }
  local dismiss_button = button('close', ' ' .. glyph('✕', 'x') .. ' ', dismiss, 'TomoriSettingsBar')
  return first_fit({
    { brand, title, { flex = true }, { status .. '  ', group }, dismiss_button },
    { title, { flex = true }, dismiss_button },
    { title },
  }, width)
end

local function action_bar(width)
  local save_group = 'TomoriSettingsButton'
  if state.snapshot.problem then
    save_group = 'TomoriSettingsDisabled'
  elseif #changed_keys() > 0 then
    save_group = 'TomoriSettingsPrimary'
  end
  local function buttons(reset_text, cancel_text, save_text)
    return {
      { ' ' },
      button('reset', reset_text, reset),
      { flex = true },
      { ' ' },
      button('cancel', cancel_text, close),
      { ' ' },
      button('save', save_text, save, save_group),
      { ' ' },
    }
  end
  return first_fit({
    buttons(' Reset to defaults  r ', ' Cancel  Esc ', ' Save changes  s '),
    buttons(' Reset  r ', ' Cancel  Esc ', ' Save  s '),
    buttons(' Reset ', ' Cancel ', ' Save '),
    { { flex = true }, button('cancel', ' Cancel ', close), { ' ' }, button('save', ' Save ', save, save_group) },
  }, width)
end

-- Lines of the list with its section headings, the gaps between them and the padding.
local function wide_height()
  local sections, previous = 1, nil
  for _, item in ipairs(schema.items) do
    if item.section ~= previous then
      sections, previous = sections + 1, item.section
    end
  end
  return row_count() + 2 * sections - 1 + 2
end

-- Chooses the arrangement for the current screen. The inspector has no scrolling, so
-- it needs a screen that shows the whole list.
local function measure()
  local columns, screen_lines = vim.o.columns, vim.o.lines - vim.o.cmdheight
  local bordered = columns >= 24 and screen_lines >= 6
  local frame = bordered and 2 or 0
  local wide = columns - WIDE_MARGIN >= WIDE_MIN and screen_lines - frame >= wide_height()
  local width = wide and math.min(WIDE_MAX, columns - WIDE_MARGIN) or math.min(MAX_WIDTH, columns - frame)
  width = math.max(1, width)
  return {
    wide = wide,
    bordered = bordered,
    frame = frame,
    width = width,
    list_width = wide and math.floor(width * 0.54) or width,
    screen_lines = screen_lines,
    columns = columns,
  }
end

local function window_config(size, line_count, title, footer)
  local height = math.max(1, math.min(line_count, size.screen_lines - size.frame))
  local config = {
    relative = 'editor',
    style = 'minimal',
    width = size.width,
    height = height,
    row = math.max(0, math.floor((size.screen_lines - height - size.frame) / 2)),
    col = math.max(0, math.floor((size.columns - size.width - size.frame) / 2)),
    border = 'none',
    zindex = 60,
  }
  if size.bordered then
    local left, right = glyph('▏', ' '), glyph('▕', ' ')
    local bar, body = 'TomoriSettingsBarBorder', 'TomoriSettingsBorder'
    config.border = {
      { left, bar }, { ' ', bar }, { right, bar }, { right, size.wide and 'TomoriSettingsPanelBorder' or body },
      { right, bar }, { ' ', bar }, { left, bar }, { left, body },
    }
    config.title, config.title_pos = title, 'left'
    config.footer, config.footer_pos = footer, 'left'
  end
  return config
end

local function place_mark(mark)
  local options = { end_col = mark.to, hl_group = mark.group, priority = mark.priority }
  if mark.overlay then
    -- The colors of the selection stay visible around the control.
    options = { virt_text = mark.overlay, virt_text_pos = 'overlay', hl_mode = 'combine' }
  end
  vim.api.nvim_buf_set_extmark(state.buffer, NAMESPACE, mark.line - 1, mark.from, options)
end

-- Collects the clickable cells of one bar or inspector line in window coordinates.
local function add_regions(regions, row, offset)
  for _, region in ipairs(regions) do
    region.row, region.from, region.to = row, region.from + offset, region.to + offset
    state.regions[#state.regions + 1] = region
  end
end

-- Draws the inspector beside the list. Its text is virtual, so searches and yanks
-- see only the settings.
local function draw_inspector(size, height)
  local width = size.width - size.list_width
  local rows, fits = inspect_selection(width, height)
  for line = 1, height do
    local items = rows[line] or {}
    local chunks, regions = controls.compose(items, width, 'TomoriSettingsPanel')
    if not chunks then
      chunks, regions = { { (' '):rep(width), 'TomoriSettingsPanel' } }, {}
    end
    vim.api.nvim_buf_set_extmark(state.buffer, NAMESPACE, line - 1, 0, {
      virt_text = chunks,
      virt_text_win_col = size.list_width,
    })
    -- Row 1 and column 1 of the window belong to its border.
    add_regions(regions, line + 1, size.list_width + 1)
  end
  return fits
end

-- Keyboard moves return to the top when possible. The mouse passes keep_view so
-- that rows stay under the pointer.
local function render(keep_view)
  local size = measure()
  local top = state.window and vim.fn.line('w0', state.window) or 1
  local lines, marks, rows, values = build(size.list_width, size.wide)
  state.rows, state.values, state.regions = rows, values, {}
  vim.bo[state.buffer].modifiable = true
  vim.api.nvim_buf_set_lines(state.buffer, 0, -1, false, lines)
  vim.bo[state.buffer].modifiable = false

  vim.api.nvim_buf_clear_namespace(state.buffer, NAMESPACE, 0, -1)
  for _, mark in ipairs(marks) do
    place_mark(mark)
  end

  local title, title_regions = title_bar(size.width)
  local footer, footer_regions = action_bar(size.width)
  local config = window_config(size, #lines, title, footer)
  if size.wide then
    state.fits = draw_inspector(size, #lines)
  else
    state.fits = config.height >= #lines
  end
  if size.bordered then
    add_regions(title_regions, 1, 1)
    add_regions(footer_regions, config.height + 2, 1)
  end
  state.size = size

  if state.config then
    -- The first row stays in place when the length of the description changes.
    config.row = math.max(0, math.min(state.config.row, size.screen_lines - config.height - size.frame))
  end
  if not state.window then
    state.window = vim.api.nvim_open_win(state.buffer, true, config)
  elseif not vim.deep_equal(config, state.config) then
    vim.api.nvim_win_set_config(state.window, config)
  end
  state.config = config
  -- Scroll back to the top whenever everything up to the selection fits.
  if state.selected == 1 or (not keep_view and rows[state.selected] <= config.height) then
    top = 1
  end
  mouse.show_row(state.window, rows[state.selected], 0, top)
end

local function select_item(index, keep_view)
  index = math.max(1, math.min(row_count(), index))
  if index ~= state.selected then
    state.selected = index
    render(keep_view)
  end
end

function set_value(value)
  state.draft[schema.items[state.selected].key] = value
  if not state.snapshot.problem then
    state.notice, state.is_error = nil, false
  end
  render(true)
end

function change(step, keep_view)
  if selected_tool() then
    return
  end
  local item = schema.items[state.selected]
  state.draft[item.key] = schema.cycle(item, state.draft[item.key], step)
  if not state.snapshot.problem then
    state.notice, state.is_error = nil, false
  end
  render(keep_view)
end

-- Closes on request, so the draft is not kept for the next window.
function close()
  local window, origin = state.window, state.origin
  state.finished = true
  vim.api.nvim_win_close(window, true)
  if vim.api.nvim_win_is_valid(origin) then
    vim.api.nvim_set_current_win(origin)
  end
end

-- The close button does not say what happens to edits, so it never drops them.
function dismiss()
  if #changed_keys() == 0 then
    close()
    return
  end
  if not state.snapshot.problem then
    state.notice, state.is_error = 'Save your changes, or choose Cancel to discard them.', false
  end
  render(true)
  if state.snapshot.problem or not state.fits then
    vim.notify('Tomori: Settings have unsaved changes. Choose Cancel to discard them.', vim.log.levels.WARN)
  end
end

function save()
  local ok, err = settings.commit(state.snapshot, state.draft)
  if ok then
    close()
    return
  end
  state.notice, state.is_error = 'Not saved: ' .. err .. '.', true
  render()
  -- A short screen can hide the notice, so the message is also recorded there.
  if not state.fits then
    vim.notify('Tomori: ' .. err, vim.log.levels.ERROR)
  end
end

function reset()
  state.draft = schema.defaults()
  if not state.snapshot.problem then
    state.notice, state.is_error = 'Defaults restored in this draft. Press s to save them.', false
  end
  render()
end

function open_tool(tool)
  local problem = tool_problem(tool)
  if not problem and not vim.deep_equal(state.draft, state.saved) then
    problem = 'Settings have unsaved changes. Save or discard them before opening another screen.'
  end
  if problem then
    vim.notify('Tomori: ' .. problem, vim.log.levels.WARN)
    return
  end
  -- The settings window floats above every other screen, so it closes first.
  close()
  vim.cmd(tool.command)
end

local function activate()
  local tool = selected_tool()
  if tool then
    open_tool(tool)
  else
    change(1)
  end
end

local function set_keymaps()
  local function map(keys, action, description)
    for _, key in ipairs(keys) do
      vim.keymap.set('n', key, action, { buffer = state.buffer, nowait = true, silent = true, desc = description })
    end
  end
  map({ 'j', '<Down>' }, function()
    select_item(state.selected + vim.v.count1)
  end, 'Next setting')
  map({ 'k', '<Up>' }, function()
    select_item(state.selected - vim.v.count1)
  end, 'Previous setting')
  map({ 'gg', '<Home>' }, function()
    select_item(1)
  end, 'First setting')
  map({ 'G', '<End>' }, function()
    select_item(row_count())
  end, 'Last row')
  map({ '<Space>', '<CR>' }, activate, 'Change setting or open tool')
  map({ 'l', '<Right>' }, function()
    change(1)
  end, 'Change setting')
  map({ 'h', '<Left>' }, function()
    change(-1)
  end, 'Change setting backwards')
  map({ 's' }, save, 'Save and close')
  map({ 'r' }, reset, 'Reset draft to defaults')
  map({ 'q', '<Esc>' }, close, 'Discard and close')
  for _, tool in ipairs(TOOLS) do
    map({ tool.key }, function()
      open_tool(tool)
    end, 'Open ' .. tool.label)
  end
end

-- Clicking a value changes the draft, and clicking a tool opens it. The label of a
-- setting only selects it.
local function set_mouse()
  mouse.attach(state.buffer, {
    hit = function(line, column)
      for index, row in ipairs(state.rows) do
        if row == line then
          local value = state.values[index]
          if index <= #schema.items and column >= value.from and column <= value.to then
            return { id = 'value ' .. index, index = index, from = value.from, to = value.to }
          end
          return { id = index, index = index }
        end
      end
    end,
    press = function(target, column)
      local index = target.index
      local item = schema.items[index]
      select_item(index, true)
      if item and not target.from then
        return nil
      end
      -- The first two cells of "< 4 >" step back.
      local step = item and item.choices and column < target.from + 2 and -1 or 1
      return function()
        if state.selected ~= index then
          return
        end
        if item then
          change(step, true)
        else
          open_tool(selected_tool())
        end
      end
    end,
    wheel = function(step)
      select_item(state.selected + step, true)
    end,
  })
  controls.attach(state.buffer, {
    owns = function(position)
      local size = state.size
      if not size.bordered then
        return false
      end
      return position.winrow == 1
        or position.winrow == state.config.height + 2
        or (size.wide and position.wincol > size.list_width + 1)
    end,
    regions = function()
      return state.regions
    end,
    press = function(id)
      -- Closing the window also ends a press, when there is nothing left to draw.
      if not state.finished and vim.api.nvim_win_is_valid(state.window) then
        state.pressed = id
        render(true)
      end
    end,
  })
end

-- Keeps edits when the window closes by another route, such as :q.
local function keep_draft()
  local edits = {}
  for _, key in ipairs(state.finished and {} or changed_keys()) do
    edits[key] = state.draft[key]
  end
  if next(edits) == nil then
    return
  end
  pending = edits
  vim.schedule(function()
    vim.notify('Tomori: Unsaved settings are kept. Open Settings again to save or cancel them.', vim.log.levels.WARN)
  end)
end

local function set_autocmds()
  local group = vim.api.nvim_create_augroup('TomoriSettingsWindow', { clear = true })
  vim.api.nvim_create_autocmd('VimResized', {
    group = group,
    callback = function()
      state.config = nil
      render()
    end,
  })
  vim.api.nvim_create_autocmd('CursorMoved', {
    group = group,
    buffer = state.buffer,
    callback = function()
      local line = vim.api.nvim_win_get_cursor(state.window)[1]
      if line == state.rows[state.selected] then
        return
      end
      -- Searches and clicks from another window select a row; other lines keep the selection.
      for index, row in ipairs(state.rows) do
        if row == line then
          select_item(index, true)
          return
        end
      end
      vim.api.nvim_win_set_cursor(state.window, { state.rows[state.selected], 0 })
    end,
  })
  vim.api.nvim_create_autocmd('BufWipeout', {
    group = group,
    buffer = state.buffer,
    callback = function()
      vim.api.nvim_create_augroup('TomoriSettingsWindow', { clear = true })
      keep_draft()
      state = nil
    end,
  })
end

function M.open()
  if state then
    vim.api.nvim_set_current_win(state.window)
    return
  end
  define_highlights()
  -- The file is reread because it may have been edited since startup.
  local snapshot = store.load()
  local values = snapshot.problem and settings.get() or snapshot.values
  state = {
    snapshot = snapshot,
    saved = values,
    draft = vim.tbl_extend('force', values, pending or {}),
    selected = 1,
    rows = {},
    regions = {},
    origin = vim.api.nvim_get_current_win(),
    buffer = vim.api.nvim_create_buf(false, true),
  }
  if pending then
    state.notice, state.is_error = 'Unsaved changes were restored.', false
    pending = nil
  end
  if snapshot.problem then
    state.notice, state.is_error = 'Saving is disabled: ' .. snapshot.problem .. '.', true
  end
  vim.bo[state.buffer].bufhidden = 'wipe'
  vim.bo[state.buffer].filetype = 'tomori-settings'
  set_keymaps()
  set_mouse()
  render()
  vim.wo[state.window][0].winhighlight = 'Normal:TomoriSettingsNormal,NormalFloat:TomoriSettingsNormal,'
    .. 'FloatBorder:TomoriSettingsBorder,FloatTitle:TomoriSettingsBar,FloatFooter:TomoriSettingsBar'
  vim.wo[state.window][0].wrap = false
  vim.wo[state.window][0].scrolloff = 0
  vim.wo[state.window][0].sidescrolloff = 0
  set_autocmds()
end

return M
