-- Runs one suggestion request at a time and drops it when anything it depends on changes.
local M = {}

local api = vim.api
local context = require('tomori.completion.context')
local inline = require('tomori.completion.inline')
local session = require('tomori.completion.session')

M.DEBOUNCE_MS = 400
M.TIMEOUT_MS = 60000

---@class tomori.completion.Job
---@field explicit boolean
---@field buf integer
---@field win integer
---@field name string
---@field filetype string
---@field tick integer
---@field row integer
---@field col integer
---@field root? string
---@field consent? tomori.completion.Consent
---@field sent? boolean

---@type tomori.completion.Job?
local current
-- Automatic requests stop after a failure until the user retries or reconfigures.
local paused = setmetatable({}, { __mode = 'k' })

local function set_status(text)
  if vim.g.tomori_ai_status ~= text then
    vim.g.tomori_ai_status = text
    vim.cmd.redrawstatus()
  end
end

---Show the idle state of the current project.
local function idle_status()
  local consent = session.get((session.root(api.nvim_get_current_buf())))
  local mode = consent and consent.mode or 'off'
  set_status(consent and paused[consent] and 'AI paused' or 'AI ' .. mode)
end

local function notify(message, level)
  vim.notify('tomori.vim: ' .. message, level or vim.log.levels.WARN)
end

---@param explicit boolean
---@return tomori.completion.Job
local function snapshot(explicit)
  local buf, win = api.nvim_get_current_buf(), api.nvim_get_current_win()
  local cursor = api.nvim_win_get_cursor(win)
  return {
    explicit = explicit,
    buf = buf,
    win = win,
    name = api.nvim_buf_get_name(buf),
    filetype = vim.bo[buf].filetype,
    tick = api.nvim_buf_get_changedtick(buf),
    row = cursor[1],
    col = cursor[2],
  }
end

local function is_current(job)
  if job ~= current or api.nvim_get_mode().mode ~= 'i' or vim.fn.pumvisible() == 1 then
    return false
  end
  local now = snapshot(job.explicit)
  for _, field in ipairs({ 'buf', 'win', 'name', 'filetype', 'tick', 'row', 'col' }) do
    if now[field] ~= job[field] then
      return false
    end
  end
  return true
end

-- Consent is compared by identity, so revoking and granting it again also invalidates a job.
local function is_authorized(job)
  return session.root(job.buf) == job.root and session.get(job.root) == job.consent and job.consent.mode ~= 'off'
end

---Drop the pending request and the visible suggestion.
function M.cancel()
  local job = current
  current = nil
  inline.clear()
  if job and job.sent then
    pcall(function()
      require('tomori.completion.worker').cancel()
    end)
  end
  if job then
    idle_status()
  end
end

-- Runs a callback at most once on the main loop, and only while its job is still valid.
local function guard(job, callback)
  local called = false
  return function(...)
    if called then
      return
    end
    called = true
    local arguments = vim.F.pack_len(...)
    vim.schedule(function()
      if job ~= current then
        return
      end
      if not is_current(job) or not is_authorized(job) then
        M.cancel()
        return
      end
      callback(vim.F.unpack_len(arguments))
    end)
  end
end

local function account_warning(reason, automatic)
  if reason:find('/login', 1, true) then
    reason = '/login in choco-pi'
  end
  local message = (automatic and 'AI paused: ' or 'AI: ') .. reason
  -- Leave room for the ruler and avoid a hit-enter prompt while typing.
  local width = math.max(0, vim.v.echospace - 1)
  local retry = '; retry Alt-Enter'
  if vim.fn.strdisplaywidth(message .. retry) <= width then
    message = message .. retry
  else
    while vim.fn.strdisplaywidth(message) > width do
      message = vim.fn.strcharpart(message, 0, vim.fn.strchars(message) - 1)
    end
  end
  if message ~= '' then
    vim.notify(message, vim.log.levels.WARN)
  end
end

local function fail(job, reason)
  reason = type(reason) == 'string' and reason or 'the request failed'
  -- The reason crosses a process boundary, so it is shortened and screened before display.
  reason = vim.trim(vim.fn.strcharpart(reason:gsub('[%c%z]+', ' '), 0, 200))
  if reason == '' or context.has_secret(reason, '') then
    reason = 'the request failed'
  end
  local automatic = job.consent.mode == 'auto'
  if automatic then
    paused[job.consent] = true
  end
  -- An automatic failure is reported once because pausing prevents the next one.
  if job.consent.auth == 'choco-pi' then
    account_warning(reason, automatic)
  else
    notify('AI completion: ' .. reason .. (automatic and '. Automatic suggestions are paused; <M-CR> retries.' or ''))
  end
  M.cancel()
end

---Accept a suggestion if its key is not needed by a menu, a snippet or a changed buffer.
local function accept_or_pass(key)
  local job = current
  if job and is_current(job) and is_authorized(job) and not vim.snippet.active({ direction = 1 }) then
    current = nil
    inline.accept()
    idle_status()
    return
  end
  -- Clearing removes the temporary mapping, so the key now reaches its usual one.
  M.cancel()
  api.nvim_feedkeys(vim.keycode(key), 'im', false)
end

local function present(job, text)
  -- The worker is finished, so a later cancel only has to hide the suggestion.
  job.sent = nil
  local tail = api.nvim_get_current_line():sub(job.col + 1)
  local cleaned = context.clean(text, tail)
  local count, active = 0, {}
  if cleaned then
    count, active = inline.show(cleaned, {
      ['<Tab>'] = function()
        accept_or_pass('<Tab>')
      end,
      ['<C-]>'] = M.cancel,
    })
  end
  paused[job.consent] = nil
  if count == 0 then
    M.cancel()
    if job.explicit then
      notify('no AI suggestion here', vim.log.levels.INFO)
    end
    return
  end
  local key = active['<Tab>'] and not vim.snippet.active({ direction = 1 }) and 'Tab' or 'M-CR'
  set_status(('AI %s accepts %d %s'):format(key, count, count == 1 and 'line' or 'lines'))
end

local function send(job, request)
  job.sent = true
  local ok = pcall(function()
    require('tomori.completion.worker').request(request, guard(job, function(text, reason)
      if text == nil and reason ~= nil then
        job.sent = nil
        fail(job, reason)
        return
      end
      present(job, text)
    end))
  end)
  if not ok and job == current then
    fail(job, 'the completion worker is unavailable')
  end
end

local function run(job)
  local root, reason = session.root(job.buf)
  local consent = session.get(root)
  if not consent or consent.mode == 'off' then
    M.cancel()
    if job.explicit then
      notify(reason or 'AI completion is off for this project. :TomoriCompletion turns it on.')
    end
    return
  end
  if not job.explicit and (consent.mode ~= 'auto' or paused[consent]) then
    M.cancel()
    return
  end
  job.root, job.consent = root, consent

  local selected
  selected, reason = context.collect(job.buf, root, job.row, job.col)
  if not selected then
    M.cancel()
    if job.explicit then
      notify('AI completion: ' .. reason)
    else
      set_status('AI blocked')
    end
    return
  end

  set_status('AI working')
  vim.defer_fn(function()
    if job == current and not inline.visible() then
      fail(job, 'the request timed out')
    end
  end, M.TIMEOUT_MS)
  local request = {
    provider = consent.provider,
    model = consent.model,
    prefix = selected.prefix,
    suffix = selected.suffix,
    filetype = selected.filetype,
  }
  if consent.auth == 'choco-pi' then
    request.auth = consent.auth
    send(job, request)
    return
  end
  local ok = pcall(function()
    require('tomori.security').check(consent.provider, guard(job, function(available, why)
      if available ~= true then
        fail(job, why or 'the API key is unavailable')
        return
      end
      send(job, request)
    end))
  end)
  if not ok and job == current then
    fail(job, 'the credential service is unavailable')
  end
end

---Request a suggestion, or accept the one that is already visible.
function M.trigger()
  if api.nvim_get_mode().mode ~= 'i' then
    notify('AI suggestions need Insert mode. Press <M-CR> while typing.')
    return
  end
  if vim.fn.pumvisible() == 1 then
    notify('close the completion menu before requesting an AI suggestion')
    return
  end
  if inline.visible() and is_current(current) and is_authorized(current) then
    current = nil
    inline.accept()
    idle_status()
    return
  end
  M.cancel()
  current = snapshot(true)
  run(current)
end

local function on_text_changed()
  if current and is_current(current) then
    return
  end
  M.cancel()
  if vim.fn.reg_recording() ~= '' or vim.fn.reg_executing() ~= '' or vim.snippet.active() then
    return
  end
  local job = snapshot(false)
  current = job
  vim.defer_fn(function()
    if job ~= current then
      return
    end
    if is_current(job) then
      run(job)
    else
      M.cancel()
    end
  end, M.DEBOUNCE_MS)
end

local function stop_worker()
  local worker = package.loaded['tomori.completion.worker']
  if worker then
    pcall(worker.stop)
  end
end

local function invalidate()
  M.cancel()
  stop_worker()
  paused = setmetatable({}, { __mode = 'k' })
  idle_status()
end

-- Listeners exist only while a project has opted in.
local function update_listeners()
  local group = api.nvim_create_augroup('tomori.completion', { clear = true })
  if not session.any_enabled() then
    return
  end
  local function on(events, callback, pattern)
    api.nvim_create_autocmd(events, {
      group = group,
      pattern = pattern,
      callback = function()
        callback()
      end,
    })
  end
  on('TextChangedI', on_text_changed)
  on({ 'CursorMovedI', 'ModeChanged', 'TextChangedP', 'BufFilePost', 'FileType' }, function()
    if current and not is_current(current) then
      M.cancel()
    end
  end)
  -- These events fire before the state they announce is visible.
  on({ 'BufLeave', 'WinLeave', 'CompleteChanged', 'InsertLeavePre' }, M.cancel)
  on({ 'BufEnter', 'DirChanged' }, function()
    M.cancel()
    idle_status()
  end)
  on('User', invalidate, 'TomoriSecretsChanged')
  -- The worker ends its own process on exit and waits for it.
  on('VimLeavePre', M.cancel)
end

---Store the choice for a project and end all work started under the previous one.
---@param root string
---@param choice tomori.completion.Consent
---@return boolean? ok
---@return string? reason
function M.configure(root, choice)
  local ok, reason = session.set(root, choice)
  if not ok then
    return nil, reason
  end
  invalidate()
  update_listeners()
  return true
end

return M
