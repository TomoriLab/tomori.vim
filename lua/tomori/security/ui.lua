-- Keyboard-driven API key window. Keys are typed only in a system dialog or, on
-- Linux, in a separate terminal, never in this window.
local keyring = require('tomori.security.keyring')
local security = require('tomori.security')
local mouse = require('tomori.ui.mouse')

local M = {}

local NAMESPACE = vim.api.nvim_create_namespace('tomori_secrets')
local MAX_WIDTH = 72

local LABELS = {
  checking = { 'Checking...', 'Muted' },
  stored = { 'Stored', 'Good' },
  missing = { 'Not set', 'Muted' },
  locked = { 'Locked', 'Warning' },
  duplicate = { 'Duplicates', 'Warning' },
  stopped = { 'Not running', 'Warning' },
  unavailable = { 'Unavailable', 'Error' },
}
local HELP = {
  checking = 'Reading key status from the system keyring.',
  stored = 'Enter replaces the key. d deletes it.',
  missing = 'Enter adds a key through a system password dialog.',
  locked = 'u unlocks the keyring through its own system prompt.',
  duplicate = 'Several matching keys exist, so none is used. d deletes them all, then add one again.',
  stopped = 'u starts the system keyring and unlocks it if needed.',
  unavailable = 'The system keyring did not answer. Press r to try again.',
}
local FAILURES = {
  [10] = 'The password dialog was closed or could not open. Nothing was changed.',
  [11] = 'The key was empty. Nothing was changed.',
  [12] = 'The key contained spaces or unsupported characters. Nothing was changed.',
  [13] = 'The keyring state changed before the action started. Nothing was changed.',
}

-- The session outlives the window, because a system dialog can finish after it closes.
local session = { states = {}, checks = {} }
-- Holds the open window, or nil while it is closed.
local view

local function define_highlights()
  local groups = {
    Normal = { fg = '#cccccc', bg = '#1f1f1f', ctermfg = 252, ctermbg = 234 },
    Border = { fg = '#454545', bg = '#1f1f1f', ctermfg = 238, ctermbg = 234 },
    Title = { fg = '#ffffff', bg = '#1f1f1f', bold = true, ctermfg = 231, ctermbg = 234 },
    Selected = { bg = '#04395e', ctermbg = 24 },
    Good = { fg = '#89d185', ctermfg = 114 },
    Warning = { fg = '#e2c08d', ctermfg = 180 },
    Error = { fg = '#f88070', ctermfg = 210 },
    Muted = { fg = '#9d9d9d', ctermfg = 247 },
  }
  for name, definition in pairs(groups) do
    definition.default = true
    vim.api.nvim_set_hl(0, 'TomoriSecrets' .. name, definition)
  end
end

local function wrap_text(text, width)
  local lines, line = {}, ''
  for word in text:gmatch('%S+') do
    if line ~= '' and #line + 1 + #word > width then
      lines[#lines + 1] = line
      line = word
    else
      line = line == '' and word or line .. ' ' .. word
    end
  end
  lines[#lines + 1] = line
  return lines
end

local function selected()
  return security.providers[view.selected]
end

local function render()
  if not view then
    return
  end
  local top = view.window and vim.fn.line('w0', view.window) or 1
  local columns, rows = vim.o.columns, vim.o.lines - vim.o.cmdheight
  local bordered = columns >= 24 and rows >= 6
  local frame = bordered and 2 or 0
  local width = math.max(1, math.min(MAX_WIDTH, columns - frame))
  local lines, marks = {}, {}
  local function add(text, group)
    lines[#lines + 1] = text
    if group then
      marks[#marks + 1] = { #lines - 1, 0, #text, 'TomoriSecrets' .. group }
    end
  end
  local function paragraph(text, group)
    for _, line in ipairs(wrap_text(text, math.max(1, width - 2))) do
      add(' ' .. line, group)
    end
  end

  for index, provider in ipairs(security.providers) do
    local label = LABELS[session.states[provider.id] or 'checking']
    local before = ('%s%-12s'):format(index == view.selected and ' > ' or '   ', provider.name)
    add(before .. label[1])
    marks[#marks + 1] = { #lines - 1, #before, #before + #label[1], 'TomoriSecrets' .. label[2] }
  end
  add('')
  if view.confirm then
    paragraph(view.confirm.question, 'Warning')
    paragraph('Press y to confirm or n to cancel.', 'Warning')
  elseif session.busy then
    paragraph(session.busy, 'Warning')
  elseif view.unsupported then
    paragraph(view.problem .. '.', 'Warning')
  else
    local state = session.states[selected().id] or 'checking'
    paragraph(state == 'unavailable' and view.problem or HELP[state], 'Muted')
  end
  if session.notice then
    add('')
    paragraph(session.notice.text, session.notice.group)
  end
  if view.command then
    add('')
    paragraph(view.command, 'Normal')
  end
  add('')
  local storage = 'Keys are kept by the system keyring. '
  if view.unsupported then
    storage = ''
  elseif not view.terminal then
    storage = 'Keys are kept in the macOS Keychain. Other apps under your account may read them while it is unlocked. '
  end
  paragraph(storage .. 'Never type or paste a key into Neovim.', 'Muted')

  vim.bo[view.buffer].modifiable = true
  vim.api.nvim_buf_set_lines(view.buffer, 0, -1, false, lines)
  vim.bo[view.buffer].modifiable = false
  vim.api.nvim_buf_clear_namespace(view.buffer, NAMESPACE, 0, -1)
  for _, mark in ipairs(marks) do
    vim.api.nvim_buf_set_extmark(view.buffer, NAMESPACE, mark[1], mark[2], { end_col = mark[3], hl_group = mark[4] })
  end
  vim.api.nvim_buf_set_extmark(view.buffer, NAMESPACE, view.selected - 1, 0, {
    line_hl_group = 'TomoriSecretsSelected',
    priority = 10,
  })

  local height = math.max(1, math.min(#lines, rows - frame))
  local config = {
    relative = 'editor',
    style = 'minimal',
    width = width,
    height = height,
    row = math.max(0, math.floor((rows - height - frame) / 2)),
    col = math.max(0, math.floor((columns - width - frame) / 2)),
    border = bordered and 'rounded' or 'none',
    zindex = 60,
  }
  if bordered then
    config.title = { { ' API keys ', 'TomoriSecretsTitle' } }
    config.title_pos = 'left'
    local footer = ' q close '
    for _, hint in ipairs(view.unsupported and {} or {
      ' Enter set   d delete   u unlock   r refresh   ' .. (view.terminal and 't terminal   ' or '') .. 'q close ',
      ' Enter set  d delete  u unlock  q close ',
    }) do
      if #hint <= width then
        footer = hint
        break
      end
    end
    config.footer = { { footer, 'TomoriSecretsMuted' } }
    config.footer_pos = 'left'
  end
  if view.config then
    -- The first row stays in place when the length of the text below changes.
    config.row = math.max(0, math.min(view.config.row, rows - height - frame))
  end
  if not view.window then
    view.window = vim.api.nvim_open_win(view.buffer, true, config)
    vim.wo[view.window][0].scrolloff = 0
  elseif not vim.deep_equal(config, view.config) then
    vim.api.nvim_win_set_config(view.window, config)
  end
  view.config = config
  mouse.show_row(view.window, view.selected, 0, top)
end

local function report(text, group)
  session.notice = { text = text, group = group }
  if not view then
    vim.notify('Tomori: ' .. text, group == 'Good' and vim.log.levels.INFO or vim.log.levels.WARN)
  end
  render()
end

local function refresh(provider, callback)
  local id = provider.id
  -- A newer check replaces an older one that is still running.
  local ticket = (session.checks[id] or 0) + 1
  session.checks[id] = ticket
  local previous = session.states[id]
  security.check(id, function(_, _, state)
    if session.checks[id] ~= ticket then
      return
    end
    session.states[id] = state
    if callback then
      callback(state, previous)
    end
    render()
  end)
end

-- Changes made in another terminal are only visible as a state change here.
local function refresh_all()
  if view then
    local _, problem, unsupported = keyring.available()
    view.problem, view.unsupported = problem, unsupported
  end
  for _, provider in ipairs(security.providers) do
    refresh(provider, function(state, previous)
      if session.external == provider.id or (previous and previous ~= state) then
        if session.external == provider.id then
          session.external = nil
        end
        security.changed(provider.id, 'refresh')
      end
    end)
  end
  render()
end

local function perform(action, provider, waiting, success)
  -- A second window can reach this point while a system dialog is still open.
  if session.busy then
    return
  end
  session.busy, session.notice = waiting, nil
  render()
  keyring.run(action, provider.id, function(code)
    refresh(provider, function(state, previous)
      session.busy = nil
      local expected = state == (action == 'clear' and 'missing' or 'stored')
      if action == 'unlock' then
        if previous ~= state then
          security.changed(provider.id, 'unlock')
        end
        if state == 'locked' or state == 'stopped' or state == 'unavailable' then
          report('The system keyring is still not readable.', 'Error')
        end
      elseif code == 0 then
        security.changed(provider.id, action == 'clear' and 'delete' or 'store')
        if expected then
          report(success, 'Good')
        else
          report('The keyring accepted the change, but the key status is not as expected.', 'Error')
        end
      elseif FAILURES[code] then
        report(FAILURES[code], 'Error')
      else
        -- A failed or timed-out write may still have reached the keyring.
        security.changed(provider.id, 'uncertain')
        report('The keyring reported a failure. Check the status above before trying again.', 'Error')
      end
    end)
  end)
end

local function confirm(question, action)
  session.notice, view.command = nil, nil
  view.confirm = { question = question, action = action }
  render()
end

-- No key action can succeed on an unsupported system, and the window says why.
local function idle()
  return not session.busy and not view.confirm and not view.unsupported
end

local function terminal_command()
  if not idle() or not view.terminal then
    return
  end
  local provider = selected()
  local _, problem = keyring.available()
  if problem then
    report('The keyring cannot be used: ' .. problem .. '.', 'Error')
    return
  end
  local command = ("/usr/bin/secret-tool store --label='Tomori %s API key' application tomori.vim provider %s"):format(
    provider.name,
    provider.id
  )
  session.external = provider.id
  view.command = command
  vim.fn.setreg('"', command)
  report('Run this command in a separate terminal, enter the key at its hidden prompt, then press r here.', 'Warning')
end

local function store()
  if not idle() then
    return
  end
  local provider = selected()
  local state = session.states[provider.id]
  if state ~= 'missing' and state ~= 'stored' then
    report(HELP[state or 'checking'], 'Warning')
    return
  end
  if not keyring.prompter() then
    terminal_command()
    return
  end
  local question = state == 'stored'
      and ('Replace the stored %s API key? The old key cannot be restored.'):format(provider.name)
    or ('Add an %s API key? A system password dialog will ask for it.'):format(provider.name)
  confirm(question, function()
    perform(
      'store',
      provider,
      'Enter the key in the system password dialog. Keyring prompts may follow.',
      ('The %s API key is stored.'):format(provider.name)
    )
  end)
end

local function delete()
  if not idle() then
    return
  end
  local provider = selected()
  local state = session.states[provider.id]
  if state ~= 'stored' and state ~= 'duplicate' then
    report(HELP[state or 'checking'], 'Warning')
    return
  end
  confirm(('Delete the stored %s API key? It cannot be restored.'):format(provider.name), function()
    perform('clear', provider, 'Deleting the key.', ('The %s API key was deleted.'):format(provider.name))
  end)
end

local function unlock()
  if not idle() then
    return
  end
  local provider = selected()
  local state = session.states[provider.id]
  if state ~= 'locked' and state ~= 'stopped' then
    report('The keyring does not need to be unlocked.', 'Muted')
    return
  end
  perform('unlock', provider, 'Answer the system keyring prompt to unlock it.')
end

local function answer(accepted)
  local pending = view.confirm
  if not pending then
    return
  end
  view.confirm = nil
  render()
  if accepted then
    pending.action()
  end
end

local function move(step)
  if view.confirm then
    return
  end
  local index = math.min(#security.providers, math.max(1, view.selected + step))
  if index ~= view.selected then
    view.selected, view.command = index, nil
    render()
  end
end

-- The mouse only selects a provider. Every action on a key needs the keyboard.
local function set_mouse()
  mouse.attach(view.buffer, {
    hit = function(line)
      return line <= #security.providers and { id = line } or nil
    end,
    press = function(target)
      move(target.id - view.selected)
    end,
    wheel = move,
  })
end

local function set_keymaps()
  local function map(keys, action, description)
    for _, key in ipairs(keys) do
      vim.keymap.set('n', key, action, { buffer = view.buffer, nowait = true, silent = true, desc = description })
    end
  end
  map({ 'j', '<Down>' }, function()
    move(1)
  end, 'Next provider')
  map({ 'k', '<Up>' }, function()
    move(-1)
  end, 'Previous provider')
  map({ '<CR>' }, store, 'Add or replace the key')
  map({ 'd' }, delete, 'Delete the key')
  map({ 'u' }, unlock, 'Unlock the keyring')
  map({ 't' }, terminal_command, 'Show the terminal command')
  map({ 'r' }, function()
    if idle() then
      session.notice, view.command = nil, nil
      refresh_all()
    end
  end, 'Refresh status')
  map({ 'y' }, function()
    answer(true)
  end, 'Confirm')
  map({ 'n' }, function()
    answer(false)
  end, 'Cancel')
  map({ 'q', '<Esc>' }, function()
    if view.confirm then
      answer(false)
    else
      local origin = view.origin
      vim.api.nvim_win_close(view.window, true)
      if vim.api.nvim_win_is_valid(origin) then
        vim.api.nvim_set_current_win(origin)
      end
    end
  end, 'Cancel or close')
end

function M.open()
  if view then
    vim.api.nvim_set_current_win(view.window)
    return
  end
  define_highlights()
  local origin = vim.api.nvim_get_current_win()
  view = {
    selected = 1,
    origin = origin,
    buffer = vim.api.nvim_create_buf(false, true),
    -- The macOS helper only takes keys from its own dialog, so there is no command to show.
    terminal = keyring.prompter() ~= 'osascript',
  }
  vim.bo[view.buffer].bufhidden = 'wipe'
  vim.bo[view.buffer].filetype = 'tomori-secrets'
  vim.bo[view.buffer].modifiable = false
  if not session.busy then
    session.notice = nil
  end
  render()
  vim.wo[view.window][0].winhighlight =
    'NormalFloat:TomoriSecretsNormal,FloatBorder:TomoriSecretsBorder,EndOfBuffer:TomoriSecretsNormal'
  vim.wo[view.window][0].wrap = true
  set_keymaps()
  set_mouse()

  local group = vim.api.nvim_create_augroup('TomoriSecretsWindow', { clear = true })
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
      if line ~= view.selected and line <= #security.providers and not view.confirm then
        move(line - view.selected)
      end
    end,
  })
  vim.api.nvim_create_autocmd('BufWipeout', {
    group = group,
    buffer = view.buffer,
    callback = function()
      vim.api.nvim_clear_autocmds({ group = group })
      view = nil
    end,
  })
  if not session.busy then
    refresh_all()
  end
end

return M
