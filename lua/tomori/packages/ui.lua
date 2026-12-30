-- Keyboard-driven plugin list. Moving and refreshing only read local files; each
-- action that uses the network or deletes files asks first.
local inventory = require('tomori.packages.inventory')
local manager = require('tomori.packages.manager')
local source = require('tomori.packages.source')
local state_file = require('tomori.packages.state')
local mouse = require('tomori.ui.mouse')

local M = {}

local NAMESPACE = vim.api.nvim_create_namespace('tomori_packages')
local MAX_WIDTH = 88
local HINTS = {
  ' a add  Space on/off  l load  u update  U update all  x remove  R restore  r refresh  q close ',
  ' a add  Spc on/off  l load  u/U update  x remove  R restore  q close ',
  ' a add  Spc on/off  u update  x remove  q ',
  ' q close ',
}

-- Holds the open window's state, or nil while the window is closed.
local view

local function define_highlights()
  local links = {
    TomoriPackagesOn = 'DiagnosticOk',
    TomoriPackagesOff = 'Comment',
    TomoriPackagesWarn = 'DiagnosticWarn',
    TomoriPackagesError = 'DiagnosticError',
    TomoriPackagesDetail = 'Comment',
    TomoriPackagesSelected = 'TomoriPickerSelection',
  }
  for name, target in pairs(links) do
    vim.api.nvim_set_hl(0, name, { link = target, default = true })
  end
end

-- Repository data is untrusted, so control characters are made visible.
local function clean(text)
  return vim.fn.strtrans(text)
end

local function fit(text, width)
  text = clean(text)
  if vim.fn.strdisplaywidth(text) > width then
    text = vim.fn.strcharpart(text, 0, math.max(0, width - 2)) .. '..'
  end
  return text .. (' '):rep(width - vim.fn.strdisplaywidth(text))
end

-- Wraps at spaces and splits longer words, such as paths.
local function wrap(text, width)
  local lines = {}
  text = clean(text)
  while vim.fn.strchars(text) > width do
    local line = vim.fn.strcharpart(text, 0, width)
    line = line:match('^(.*%S)%s+%S*$') or line
    lines[#lines + 1] = line
    text = text:sub(#line + 1):gsub('^%s+', '')
  end
  lines[#lines + 1] = text
  return lines
end

local function selected()
  return view.items[view.selected]
end

local function load_state(item)
  if item.status ~= 'installed' then
    return item.status, 'TomoriPackagesError'
  elseif manager.is_outdated(item.name) then
    return 'restart', 'TomoriPackagesWarn'
  elseif item.loaded then
    return 'loaded', 'TomoriPackagesOn'
  end
  return 'not loaded', 'TomoriPackagesOff'
end

local function details(item)
  local lines = { 'Source   ' .. (item.source or 'unknown') }
  if item.locked then
    lines[#lines + 1] = 'Version  ' .. (item.version or 'default branch')
    lines[#lines + 1] = 'Locked   ' .. item.locked
  end
  if item.head and item.locked and item.head ~= item.locked then
    lines[#lines + 1] = 'On disk  ' .. item.head .. ' (differs from the lockfile)'
  end
  lines[#lines + 1] = 'Path     ' .. vim.fn.fnamemodify(item.path, ':~')
  return lines
end

local function detail_lines(item, width)
  local lines = {}
  for _, line in ipairs(details(item)) do
    for _, part in ipairs(wrap(line, math.max(1, width - 5))) do
      lines[#lines + 1] = clean('    ' .. part)
    end
  end
  return lines
end

local function build(width)
  local lines, marks, rows = {}, {}, {}
  local function add(text, group)
    lines[#lines + 1] = clean(text)
    if group then
      marks[#marks + 1] = { #lines, 0, #lines[#lines], group }
    end
  end
  if view.notice then
    for line in vim.gsplit(view.notice, '\n', { trimempty = true }) do
      for _, part in ipairs(wrap(line, width - 2)) do
        add(' ' .. part, view.is_error and 'TomoriPackagesError' or 'TomoriPackagesOn')
      end
    end
    add('')
  end
  if #view.items == 0 then
    add(' No plugins installed.')
    add(' Press a to add one from a Git repository.', 'TomoriPackagesDetail')
  end
  local name_width = math.max(8, math.min(32, width - 46))
  view.detail_count = 0
  for index, item in ipairs(view.items) do
    local before = (index == view.selected and '> ' or '  ') .. fit(item.name, name_width) .. ' '
    local switch = item.enabled and '[x] on ' or '[ ] off'
    local loaded, group = load_state(item)
    local drift = item.locked and item.head and item.head ~= item.locked
    add(('%s%s  %s %s%s %s'):format(
      before,
      switch,
      fit(loaded, 10),
      item.locked and item.locked:sub(1, 8) or '-       ',
      drift and '*' or ' ',
      fit(item.locked and (item.version or 'default') or '-', 14)
    ))
    rows[index] = #lines
    local column = #before
    view.switches[index] = { from = column + 1, to = column + #switch }
    marks[#marks + 1] =
      { #lines, column, column + #switch, item.enabled and 'TomoriPackagesOn' or 'TomoriPackagesOff' }
    marks[#marks + 1] = { #lines, column + #switch + 2, column + #switch + 12, group }
    if index == view.selected then
      local shown = detail_lines(item, width)
      view.detail_count = #shown
      for _, line in ipairs(shown) do
        add(line, 'TomoriPackagesDetail')
      end
    end
  end
  return lines, marks, rows
end

local function layout(line_count)
  local columns, screen_lines = vim.o.columns, vim.o.lines - vim.o.cmdheight
  local bordered = columns >= 24 and screen_lines >= 6
  local frame = bordered and 2 or 0
  local width = math.max(1, math.min(MAX_WIDTH, columns - frame))
  local height = math.max(1, math.min(math.max(line_count, 8), screen_lines - frame))
  local config = {
    relative = 'editor',
    style = 'minimal',
    width = width,
    height = height,
    row = math.max(0, math.floor((screen_lines - height - frame) / 2)),
    col = math.max(0, math.floor((columns - width - frame) / 2)),
    border = bordered and 'rounded' or 'none',
    zindex = 60,
  }
  if bordered then
    config.title = ' Plugins '
    config.footer = HINTS[#HINTS]
    for _, hint in ipairs(HINTS) do
      if #hint <= width then
        config.footer = hint
        break
      end
    end
  end
  return config
end

local function content_width()
  return math.max(3, layout(1).width)
end

-- Fits the window to the text and marks the selected row.
local function show(top)
  local config = layout(vim.api.nvim_buf_line_count(view.buffer))
  if not view.window then
    view.window = vim.api.nvim_open_win(view.buffer, true, config)
    vim.wo[view.window][0].scrolloff = 0
  elseif not vim.deep_equal(config, view.config) then
    vim.api.nvim_win_set_config(view.window, config)
  end
  view.config = config
  local row = view.rows[view.selected]
  if not row then
    return
  end
  view.selection_mark = vim.api.nvim_buf_set_extmark(view.buffer, NAMESPACE, row - 1, 0, {
    id = view.selection_mark,
    line_hl_group = 'TomoriPackagesSelected',
  })
  -- Keep the details below the selected plugin visible in long lists.
  top = math.max(top, row + view.detail_count - config.height + 1)
  mouse.show_row(view.window, row, 0, view.selected == 1 and 1 or top)
end

local function render()
  local top = view.window and vim.fn.line('w0', view.window) or 1
  local old_row = view.rows[view.selected]
  view.switches, view.selection_mark = {}, nil
  local lines, marks, rows = build(content_width())
  view.rows = rows
  vim.bo[view.buffer].modifiable = true
  vim.api.nvim_buf_set_lines(view.buffer, 0, -1, false, lines)
  vim.bo[view.buffer].modifiable = false
  vim.api.nvim_buf_clear_namespace(view.buffer, NAMESPACE, 0, -1)
  for _, mark in ipairs(marks) do
    vim.api.nvim_buf_set_extmark(view.buffer, NAMESPACE, mark[1] - 1, mark[2], {
      end_col = mark[3],
      hl_group = mark[4],
    })
  end
  -- In a scrolled list, a notice added above must not move the selected row.
  if top > 1 and old_row and rows[view.selected] then
    top = math.max(1, top + rows[view.selected] - old_row)
  end
  show(top)
end

-- Moves the marker and the details. Other rows keep their text and highlights, so
-- the number of buffer changes does not depend on the number of plugins.
local function select_item(index)
  index = math.max(1, math.min(#view.items, index))
  if index == view.selected or #view.items == 0 then
    return
  end
  local buffer, rows = view.buffer, view.rows
  local old, old_row, old_count = view.selected, rows[view.selected], view.detail_count
  local top = vim.fn.line('w0', view.window)
  local lines = detail_lines(view.items[index], content_width())

  vim.bo[buffer].modifiable = true
  vim.api.nvim_buf_clear_namespace(buffer, NAMESPACE, old_row, old_row + old_count)
  vim.api.nvim_buf_set_lines(buffer, old_row, old_row + old_count, false, {})
  vim.api.nvim_buf_set_text(buffer, old_row - 1, 0, old_row - 1, 1, { ' ' })
  for position = old + 1, #rows do
    rows[position] = rows[position] - old_count
  end
  local row = rows[index]
  vim.api.nvim_buf_set_text(buffer, row - 1, 0, row - 1, 1, { '>' })
  vim.api.nvim_buf_set_lines(buffer, row, row, false, lines)
  for position = index + 1, #rows do
    rows[position] = rows[position] + #lines
  end
  vim.bo[buffer].modifiable = false
  for offset, line in ipairs(lines) do
    vim.api.nvim_buf_set_extmark(buffer, NAMESPACE, row + offset - 1, 0, {
      end_col = #line,
      hl_group = 'TomoriPackagesDetail',
    })
  end
  view.selected, view.detail_count = index, #lines
  -- Details removed above the first visible line must not scroll the list.
  if top > old_row then
    top = math.max(old_row, top - old_count)
  end
  show(top)
end

local function refresh(notice, is_error)
  if not view then
    if notice then
      vim.notify('Tomori: ' .. notice, is_error and vim.log.levels.ERROR or vim.log.levels.INFO)
    end
    return
  end
  local name = selected() and selected().name
  local scan = inventory.scan()
  view.scan, view.items = scan, scan.items
  view.selected = math.max(1, math.min(view.selected, #scan.items))
  for index, item in ipairs(scan.items) do
    if item.name == name then
      view.selected = index
    end
  end
  view.notice, view.is_error = notice, is_error or false
  if not notice then
    view.notice = inventory.blocker(scan) or scan.state_problem
    view.is_error = view.notice ~= nil
  end
  render()
end

local function report(ok, err, success)
  refresh(ok and success or err, not ok)
end

local function close()
  local window, origin = view.window, view.origin
  vim.api.nvim_win_close(window, true)
  if vim.api.nvim_win_is_valid(origin) then
    vim.api.nvim_set_current_win(origin)
  end
end

-- Cancel is the default, so a stray Enter never starts an operation.
local function confirm(message, action)
  return vim.fn.confirm(message, ('&%s\n&Cancel'):format(action), 2, 'Question') == 1
end

local function add_plugin()
  local blocker = inventory.blocker(inventory.scan())
  if blocker then
    return refresh(blocker, true)
  end
  vim.ui.input({ prompt = 'Git source (https:// or local path): ' }, function(text)
    if not text or vim.trim(text) == '' then
      return
    end
    local spec, err = source.parse(text)
    if not spec then
      return refresh(err, true)
    end
    vim.ui.input({ prompt = 'Version (empty for the default branch): ' }, function(version_text)
      if not version_text then
        return
      end
      local version, version_error = source.parse_version(version_text)
      if version_error then
        return refresh(version_error, true)
      end
      spec.version = version
      local message = ('Install "%s"?\n\nSource:  %s\nVersion: %s\n\n'):format(
        spec.name,
        spec.src,
        version and vim.trim(version_text) or 'default branch'
      ) .. 'This downloads the repository and its submodules. Plugins run with your\n'
        .. 'permissions, so continue only if you trust the source. It stays off until\n'
        .. 'you enable or load it.'
      if not confirm(message, 'Install') then
        return refresh('Nothing was installed.')
      end
      local ok, install_error = manager.install(spec)
      report(ok, install_error, ('Installed "%s". Press Space to enable it, or l to load it now.'):format(spec.name))
    end)
  end)
end

local function toggle()
  local item = selected()
  if not item then
    return
  end
  if not item.enabled and item.status ~= 'installed' then
    return refresh('Only installed plugins can be enabled.', true)
  end
  local ok, err = state_file.set_enabled(item.name, not item.enabled)
  local message
  if item.enabled then
    message = item.loaded and '"%s" is off. It stays loaded until you restart Tomori.' or '"%s" is off.'
  else
    message = item.loaded and '"%s" is on.' or '"%s" is on from the next start. Press l to load it now.'
  end
  report(ok, err, message:format(item.name))
end

local function load_now()
  local item = selected()
  if item then
    local ok, err = manager.load(item.name)
    report(ok, err, ('Loaded "%s".'):format(item.name))
  end
end

local function update(items)
  local blocker = inventory.blocker(inventory.scan())
  if blocker or #items == 0 then
    return refresh(blocker or 'No plugins to update.', blocker ~= nil)
  end
  local names, lines = {}, {}
  for index, item in ipairs(items) do
    names[index] = item.name
    lines[index] = ('%s  %s'):format(item.name, clean(item.source))
  end
  local shown = vim.list_slice(lines, 1, 10)
  if #lines > #shown then
    shown[#shown + 1] = ('and %d more'):format(#lines - #shown)
  end
  local message = ('Check for updates from these sources?\n\n%s\n\n'):format(table.concat(shown, '\n'))
    .. 'You can review the changes before they are applied.'
  if not confirm(message, 'Check') then
    return refresh('No source was contacted.')
  end
  -- The review opens in its own tab page, which a floating window would cover.
  close()
  local ok, err = manager.update(names)
  if ok then
    vim.notify('Tomori: Review the updates. :write applies them, :quit cancels.')
  else
    vim.notify('Tomori: ' .. err, vim.log.levels.ERROR)
  end
end

local function remove()
  local item = selected()
  if not item then
    return
  end
  local blocker = inventory.blocker(inventory.scan())
  if blocker then
    return refresh(blocker, true)
  end
  local warning = manager.local_changes(item)
  local message = ('Permanently delete "%s"?\n\n%s\n'):format(item.name, clean(item.path))
    .. (warning and '\n' .. warning or '')
    .. (item.loaded and '\nIts code stays loaded until you restart Tomori.' or '')
  if not confirm(message, 'Delete') then
    return refresh('Nothing was removed.')
  end
  local ok, err = manager.remove(item.name)
  report(ok, err, ('Removed "%s".'):format(item.name))
end

local function restore()
  local scan = inventory.scan()
  local blocker = inventory.blocker(scan, true)
  if blocker then
    return refresh(blocker, true)
  end
  local lines = {}
  for _, item in ipairs(scan.items) do
    if item.status == 'missing' then
      lines[#lines + 1] = ('%s  %s'):format(item.name, clean(item.source))
    end
  end
  if #lines == 0 then
    return refresh('Every locked plugin is installed.')
  end
  local message = ('Install these plugins at their locked commits?\n\n%s\n\n'):format(table.concat(lines, '\n'))
    .. 'Plugins that are already on will run at the next start.'
  if not confirm(message, 'Install') then
    return refresh('Nothing was installed.')
  end
  local ok, err = manager.restore()
  report(ok, err, 'Restored the locked plugins.')
end

-- Only the switch acts on a click. The rest of a row selects the plugin.
local function set_mouse()
  mouse.attach(view.buffer, {
    hit = function(line, column)
      for index, row in ipairs(view.rows) do
        if row == line then
          local switch, name = view.switches[index], view.items[index].name
          if column >= switch.from and column <= switch.to then
            return { id = 'switch ' .. name, index = index, name = name, from = switch.from, to = switch.to }
          end
          return { id = 'row ' .. name, index = index }
        end
      end
    end,
    press = function(target)
      select_item(target.index)
      if target.name then
        -- Toggling saves at once, so it applies only if the plugin is still selected.
        return function()
          if selected() and selected().name == target.name then
            toggle()
          end
        end
      end
    end,
    wheel = function(step)
      select_item(view.selected + step)
    end,
  })
end

local function set_keymaps()
  local function map(keys, action, description)
    for _, key in ipairs(keys) do
      vim.keymap.set('n', key, action, { buffer = view.buffer, nowait = true, silent = true, desc = description })
    end
  end
  map({ 'j', '<Down>' }, function()
    select_item(view.selected + vim.v.count1)
  end, 'Next plugin')
  map({ 'k', '<Up>' }, function()
    select_item(view.selected - vim.v.count1)
  end, 'Previous plugin')
  map({ 'gg', '<Home>' }, function()
    select_item(1)
  end, 'First plugin')
  map({ 'G', '<End>' }, function()
    select_item(#view.items)
  end, 'Last plugin')
  map({ 'a' }, add_plugin, 'Add a plugin')
  map({ '<Space>', '<CR>' }, toggle, 'Turn on or off at startup')
  map({ 'l' }, load_now, 'Load now')
  map({ 'u' }, function()
    update({ selected() })
  end, 'Check the plugin for updates')
  map({ 'U' }, function()
    update(view.items)
  end, 'Check all plugins for updates')
  map({ 'x' }, remove, 'Remove the plugin')
  map({ 'R' }, restore, 'Install missing locked plugins')
  map({ 'r' }, function()
    refresh()
  end, 'Refresh')
  map({ 'q', '<Esc>' }, close, 'Close')
end

local function set_autocmds()
  local group = vim.api.nvim_create_augroup('TomoriPackagesWindow', { clear = true })
  vim.api.nvim_create_autocmd('VimResized', {
    group = group,
    callback = function()
      view.config = nil
      render()
    end,
  })
  vim.api.nvim_create_autocmd('CursorMoved', {
    group = group,
    buffer = view.buffer,
    callback = function()
      local line = vim.api.nvim_win_get_cursor(view.window)[1]
      if #view.items == 0 or line == view.rows[view.selected] then
        return
      end
      -- Searches and clicks from another window select a row; other lines keep the selection.
      for index, row in ipairs(view.rows) do
        if row == line then
          select_item(index)
          return
        end
      end
      vim.api.nvim_win_set_cursor(view.window, { view.rows[view.selected], 0 })
    end,
  })
  vim.api.nvim_create_autocmd('BufWipeout', {
    group = group,
    buffer = view.buffer,
    callback = function()
      vim.api.nvim_create_augroup('TomoriPackagesWindow', { clear = true })
      view = nil
    end,
  })
end

function M.open()
  if view then
    vim.api.nvim_set_current_win(view.window)
    return
  end
  define_highlights()
  view = {
    items = {},
    selected = 1,
    rows = {},
    switches = {},
    detail_count = 0,
    origin = vim.api.nvim_get_current_win(),
    buffer = vim.api.nvim_create_buf(false, true),
  }
  vim.bo[view.buffer].bufhidden = 'wipe'
  vim.bo[view.buffer].filetype = 'tomori-packages'
  set_keymaps()
  set_mouse()
  refresh()
  vim.wo[view.window][0].wrap = false
  set_autocmds()
end

return M
