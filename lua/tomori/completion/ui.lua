-- Controls window for one project. Choices stay in a draft until they are applied.
local M = {}

local api = vim.api
local context = require('tomori.completion.context')
local controller = require('tomori.completion.controller')
local session = require('tomori.completion.session')
local mouse = require('tomori.ui.mouse')

local NAMESPACE = api.nvim_create_namespace('tomori_completion_controls')
local MAX_WIDTH = 68
-- The byte offset of the values, after the marker and the padded label.
local VALUE_OFFSET = 16
local FIELDS = { 'auth', 'provider', 'model', 'mode' }
local LABELS = { auth = 'Account', provider = 'Provider', model = 'Model ID', mode = 'Suggestions' }
local NAMES = { openai = 'OpenAI', anthropic = 'Anthropic' }

-- Holds the open window's state, or nil while the window is closed.
local state

local function mode_text(draft)
  if draft.mode == 'off' then
    return 'Nothing is sent.'
  end
  local when = draft.mode == 'manual' and 'on <M-CR> in Insert mode'
    or 'on typing pauses and <M-CR>'
  return ('Up to %d bytes before and %d bytes after the cursor go to %s %s. Usage may be billed.'):format(
    context.PREFIX_BYTES,
    context.SUFFIX_BYTES,
    NAMES[draft.provider] or draft.provider,
    when
  )
end

local function wrap(text, width)
  local lines, line = {}, ''
  for word in text:gmatch('%S+') do
    local joined = line == '' and word or line .. ' ' .. word
    if line ~= '' and vim.fn.strdisplaywidth(joined) > width then
      lines[#lines + 1] = line
      joined = word
    end
    line = joined
  end
  lines[#lines + 1] = line
  return lines
end

local function render()
  local draft = state.draft
  local top = state.win and vim.fn.line('w0', state.win) or 1
  local width = math.max(1, math.min(MAX_WIDTH, vim.o.columns - 2))
  local compact = width < 54 or vim.o.lines < 22
  local lines, groups, rows = {}, {}, {}
  local function add(text, group)
    for _, line in ipairs(wrap(text, math.max(1, width - 2))) do
      lines[#lines + 1] = ' ' .. line
      groups[#lines] = group
    end
  end

  local path = vim.fn.strtrans(vim.fn.fnamemodify(state.root, ':~'))
  add('Project: ' .. path, 'FloatFooter')
  if not compact then
    lines[#lines + 1] = ''
  end
  local account = draft.auth == 'choco-pi'
  for index, field in ipairs(FIELDS) do
    local value = draft[field]
    if field == 'auth' then
      value = account and 'choco-pi' or 'API key'
    elseif field == 'provider' and not account then
      value = NAMES[draft.provider]
    end
    if value == '' then
      value = account and '—' or '(press Enter to type one)'
    end
    lines[#lines + 1] = (' %s %-12s %s'):format(index == state.selected and '>' or ' ', LABELS[field], value)
    rows[index] = #lines
  end
  if not compact then
    lines[#lines + 1] = ''
  end
  state.refresh_row = nil
  if account then
    state.refresh_row = #lines + 1
    add('[r] Refresh · ' .. state.status, 'FloatFooter')
  else
    add('API key: ' .. state.key, 'FloatFooter')
  end
  add(mode_text(draft), draft.mode == 'off' and 'FloatFooter' or 'DiagnosticWarn')
  add(compact and 'This project only, until exit.'
    or 'This project only, until exit. New account or model resets to off.', 'FloatFooter')
  if state.notice then
    add(state.notice, 'DiagnosticError')
  end

  vim.bo[state.buf].modifiable = true
  api.nvim_buf_set_lines(state.buf, 0, -1, false, lines)
  vim.bo[state.buf].modifiable = false
  api.nvim_buf_clear_namespace(state.buf, NAMESPACE, 0, -1)
  for index, group in pairs(groups) do
    api.nvim_buf_set_extmark(state.buf, NAMESPACE, index - 1, 0, { end_col = #lines[index], hl_group = group })
  end
  api.nvim_buf_set_extmark(state.buf, NAMESPACE, rows[state.selected] - 1, 0, { line_hl_group = 'PmenuSel' })

  -- Long model IDs can occupy more than one screen row.
  local height = 0
  for _, line in ipairs(lines) do
    height = height + math.max(1, math.ceil(vim.fn.strdisplaywidth(line) / width))
  end
  height = math.max(1, math.min(height, vim.o.lines - vim.o.cmdheight - 2))
  local config = {
    relative = 'editor',
    style = 'minimal',
    border = 'rounded',
    width = width,
    height = height,
    row = math.max(0, math.floor((vim.o.lines - vim.o.cmdheight - height - 2) / 2)),
    col = math.max(0, math.floor((vim.o.columns - width - 2) / 2)),
    title = ' AI completion ',
    footer = width >= 54 and ' j/k move   Enter or click to edit   s apply   q quit '
      or ' Enter edit  s apply  q quit ',
    zindex = 60,
  }
  if state.config then
    -- The first row stays in place when the length of the text below changes.
    config.row = math.max(0, math.min(state.config.row, vim.o.lines - vim.o.cmdheight - height - 2))
  end
  if not state.win then
    state.win = api.nvim_open_win(state.buf, true, config)
    vim.wo[state.win][0].scrolloff = 0
    vim.wo[state.win][0].wrap = true
  elseif not vim.deep_equal(config, state.config) then
    api.nvim_win_set_config(state.win, config)
  end
  state.config, state.rows = config, rows
  mouse.show_row(state.win, rows[state.selected], 1, state.selected == 1 and 1 or top)
end

-- Looks up metadata only. The answer is ignored when the provider changed meanwhile.
local function check_key()
  local request, provider = {}, state.draft.provider
  state.key_request = request
  local function finish(text)
    if state and state.key_request == request then
      state.key = text
      render()
    end
  end
  state.key = 'checking'
  local ok = pcall(function()
    require('tomori.security').check(provider, vim.schedule_wrap(function(available, reason)
      finish(available == true and 'stored' or vim.fn.strtrans(tostring(reason or 'unavailable')))
    end))
  end)
  if not ok then
    state.key = 'the credential service is unavailable'
  end
end

local function model_available()
  local count = #state.catalog
  state.available = true
  state.status = count == 1 and '1 model' or count .. ' models'
end

local function cancel_refresh()
  local request = state.request
  state.request = nil
  if request and request.cancel then
    request.cancel()
  end
end

local function refresh()
  local draft = state.draft
  if draft.auth ~= 'choco-pi' then
    return
  end
  cancel_refresh()
  state.key_request = nil
  local request = {}
  state.request, state.status = request, 'Loading models…'
  state.catalog, state.available, state.notice = {}, false, nil
  render()
  request.cancel = require('tomori.completion.worker').models(vim.schedule_wrap(function(models, reason)
    if not state or state.request ~= request then
      return
    end
    state.request, state.catalog, state.notice = nil, models or {}, nil
    if #state.catalog == 0 then
      state.status = reason or 'Run /login in choco-pi, then press r.'
    else
      -- A refresh must not silently replace a saved or explicitly chosen pair.
      if draft.provider == '' then
        draft.provider, draft.model = models[1].provider, models[1].model
      end
      for _, item in ipairs(models) do
        if item.provider == draft.provider and item.model == draft.model then
          model_available()
          break
        end
      end
      if not state.available then
        state.status = 'Model unavailable. Choose another.'
      end
    end
    if not state.available then
      draft.mode = 'off'
    end
    render()
  end))
end

local function switch_account()
  local draft = state.draft
  draft.mode = 'off'
  if draft.auth == 'choco-pi' then
    cancel_refresh()
    state.draft = state.keyring
    check_key()
    render()
  else
    state.draft = state.account
    refresh()
  end
end

local function choose_model()
  if #state.catalog == 0 then
    return
  end
  local draft, catalog = state.draft, state.catalog
  require('tomori.completion.model_picker').open(catalog, draft, function(item)
    if not state or draft ~= state.draft or catalog ~= state.catalog then
      return
    end
    if item.provider ~= draft.provider or item.model ~= draft.model then
      draft.provider, draft.model, draft.mode = item.provider, item.model, 'off'
    end
    model_available()
    render()
  end)
end

local function set_model(model)
  model = vim.trim(model)
  if model ~= '' and not session.valid_model(model) then
    state.notice = 'The model ID contains unsupported characters.'
    return
  end
  if model ~= state.draft.model then
    state.draft.model, state.draft.mode = model, 'off'
  end
  state.models[state.draft.provider] = model
end

local function change(step)
  local field, draft = FIELDS[state.selected], state.draft
  state.notice = nil
  if field == 'auth' then
    switch_account()
    return
  end
  if draft.auth == 'choco-pi' then
    if field ~= 'mode' then
      choose_model()
      return
    elseif not state.available then
      draft.mode = 'off'
      render()
      return
    end
  end
  if field == 'model' then
    local opened, provider = state, draft.provider
    vim.ui.input({ prompt = NAMES[draft.provider] .. ' model ID: ', default = draft.model }, function(model)
      if model and state == opened and state.draft == draft and draft.provider == provider then
        set_model(model)
        render()
      end
    end)
    return
  end
  local choices = field == 'provider' and session.PROVIDERS or session.MODES
  local index = vim.fn.index(choices, draft[field])
  draft[field] = choices[(index + step) % #choices + 1]
  if field == 'provider' then
    draft.model, draft.mode = state.models[draft.provider] or '', 'off'
    check_key()
  end
  render()
end

local function close()
  local win, origin = state.win, state.origin
  api.nvim_win_close(win, true)
  if api.nvim_win_is_valid(origin) then
    api.nvim_set_current_win(origin)
  end
end

local function apply()
  if state.draft.auth == 'choco-pi' and state.draft.mode ~= 'off' and not state.available then
    state.notice = 'Wait for an available model before enabling suggestions.'
    render()
    return
  end
  local ok, reason = controller.configure(state.root, state.draft)
  if not ok then
    state.notice = 'Not applied: ' .. reason .. '.'
    render()
    return
  end
  close()
end

local function select_field(index)
  index = math.max(1, math.min(#FIELDS, index))
  if index ~= state.selected then
    state.selected = index
    render()
  end
end

local function set_keymaps()
  local actions = {
    [{ 'j', '<Down>' }] = function()
      select_field(state.selected + 1)
    end,
    [{ 'k', '<Up>' }] = function()
      select_field(state.selected - 1)
    end,
    [{ '<CR>', '<Space>', 'l', '<Right>' }] = function()
      change(1)
    end,
    [{ 'h', '<Left>' }] = function()
      change(-1)
    end,
    [{ 'r' }] = refresh,
    [{ 's' }] = apply,
    [{ 'q', '<Esc>' }] = close,
  }
  for keys, action in pairs(actions) do
    for _, key in ipairs(keys) do
      vim.keymap.set('n', key, action, { buffer = state.buf, nowait = true, silent = true })
    end
  end
end

-- Clicking a value edits the draft; only the s key applies it.
local function set_mouse()
  mouse.attach(state.buf, {
    hit = function(line, column)
      if line == state.refresh_row and column >= 2 and column <= 12 then
        return { id = 'refresh', from = 2, to = 12 }
      end
      local index = vim.fn.index(state.rows, line) + 1
      if index == 0 then
        return nil
      end
      local length = #api.nvim_buf_get_lines(state.buf, line - 1, line, false)[1]
      if column > VALUE_OFFSET and column <= length then
        return { id = 'value ' .. index, index = index, from = VALUE_OFFSET + 1, to = length }
      end
      return { id = index, index = index }
    end,
    press = function(target)
      if target.id == 'refresh' then
        return refresh
      end
      select_field(target.index)
      if not target.from then
        return nil
      end
      return function()
        if state.selected == target.index then
          change(1)
        end
      end
    end,
    wheel = function(step)
      select_field(state.selected + step)
    end,
  })
end

local function set_autocmds()
  local group = api.nvim_create_augroup('tomori.completion.controls', { clear = true })
  api.nvim_create_autocmd('VimResized', {
    group = group,
    callback = function()
      state.config = nil
      render()
    end,
  })
  api.nvim_create_autocmd('CursorMoved', {
    group = group,
    buffer = state.buf,
    callback = function()
      local line = api.nvim_win_get_cursor(state.win)[1]
      local index = vim.fn.index(state.rows, line) + 1
      if index > 0 then
        select_field(index)
      else
        api.nvim_win_set_cursor(state.win, { state.rows[state.selected], 1 })
      end
    end,
  })
  -- Closing the window by any route, such as :q, discards the draft.
  api.nvim_create_autocmd('BufWipeout', {
    group = group,
    buffer = state.buf,
    callback = function()
      api.nvim_create_augroup('tomori.completion.controls', { clear = true })
      cancel_refresh()
      state = nil
    end,
  })
end

function M.open()
  if state then
    api.nvim_set_current_win(state.win)
    return
  end
  local root, reason = session.root(api.nvim_get_current_buf())
  if not root then
    require('tomori.core.window').warn(reason)
    return
  end
  local account = { auth = 'choco-pi', provider = '', model = '', mode = 'off' }
  local keyring = { auth = 'keyring', provider = session.PROVIDERS[1], model = '', mode = 'off' }
  local saved = session.get(root)
  if saved and saved.auth == 'choco-pi' then
    account = vim.deepcopy(saved)
  elseif saved then
    keyring = vim.deepcopy(saved)
    keyring.auth = 'keyring'
  end
  state = {
    root = root,
    draft = saved and saved.auth ~= 'choco-pi' and keyring or account,
    account = account,
    keyring = keyring,
    models = { [keyring.provider] = keyring.model },
    selected = 2,
    origin = api.nvim_get_current_win(),
    buf = api.nvim_create_buf(false, true),
  }
  vim.bo[state.buf].bufhidden = 'wipe'
  vim.bo[state.buf].filetype = 'tomori-completion'
  set_keymaps()
  set_mouse()
  if state.draft == account then
    refresh()
  else
    check_key()
    render()
  end
  set_autocmds()
end

return M
