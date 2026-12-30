-- Turns completion requests into commands for one reusable choco-pi process.
local M = {}

local account = require('tomori.completion.account')
local session = require('tomori.completion.session')
local transport = require('tomori.completion.transport')

M.models = account.models

local STATUS_KEY = 'tomori-completion'
local PROTOCOL = 1
local MAX_CONTEXT = 64 * 1024
local MAX_ACCOUNT_REQUEST = 128 * 1024
local MAX_TEXT = 16 * 1024
local REQUEST_TIMEOUT = 30 * 1000
local CANCEL_TIMEOUT = 2 * 1000
local IDLE_TIMEOUT = 5 * 60 * 1000

---The running process, or nil.
local worker
---The only request that can still deliver a result, or nil.
local pending
local next_id = 0

local function stop_timer(timer)
  if timer and not timer:is_closing() then
    timer:stop()
    timer:close()
  end
end

---Detach the pending request so that its callback runs at most once.
local function take_pending()
  local request = pending
  pending = nil
  if request then
    stop_timer(request.timer)
  end
  return request
end

local function retire(wait)
  local old = worker
  worker = nil
  if old then
    stop_timer(old.idle)
    for _, timer in pairs(old.cancelled) do
      stop_timer(timer)
    end
    old.handle.stop(wait)
  end
end

local function start_idle_timer()
  if worker then
    stop_timer(worker.idle)
    local current = worker
    local timer
    timer = vim.defer_fn(function()
      if worker == current and current.idle == timer and not pending then
        retire()
      end
    end, IDLE_TIMEOUT)
    current.idle = timer
  end
end

local function fail(message)
  local request = take_pending()
  -- Credential lookups are cached per process, so a failed worker is replaced.
  retire()
  if request then
    request.cb(nil, message)
  end
end

local function send_pending()
  if not worker.ready or not pending or pending.sent then
    return
  end
  pending.sent = true
  if not worker.handle.send(pending.payload) then
    fail('the completion worker is not accepting requests')
  end
end

---Keep tabs and line breaks. Other control characters could corrupt the buffer
---or the display.
local function clean(text)
  return (text:gsub('\r\n?', '\n'):gsub('[%z\1-\8\11-\31\127]', ''))
end

local function rpc_status(record)
  if
    record.type ~= 'extension_ui_request'
    or record.method ~= 'setStatus'
    or record.statusKey ~= STATUS_KEY
    or type(record.statusText) ~= 'string'
  then
    return
  end
  local ok, status = pcall(vim.json.decode, record.statusText)
  if not ok or type(status) ~= 'table' then
    return
  end

  if status.ready ~= nil then
    if status.ready ~= PROTOCOL then
      fail('the completion worker uses another protocol version')
      return
    end
    worker.ready = true
    send_pending()
    return
  end
  return status
end

local function on_record(source, record)
  if source ~= worker then
    return
  end
  local status = source.account and record or rpc_status(record)
  if not status or status.id == nil then
    return
  end
  if worker.cancelled[status.id] then
    stop_timer(worker.cancelled[status.id])
    worker.cancelled[status.id] = nil
    return
  end
  if not pending or not pending.sent or pending.id ~= status.id then
    return
  end
  if source.account and (status.error ~= nil or type(status.text) ~= 'string') then
    fail(account.message(status.error))
  elseif type(status.text) ~= 'string' then
    fail(type(status.error) == 'string' and clean(status.error) or 'invalid worker reply')
  elseif #status.text > MAX_TEXT then
    fail('the completion is too long')
  else
    local request = take_pending()
    start_idle_timer()
    request.cb(clean(status.text), nil)
  end
end

local function validate(request)
  if type(request) ~= 'table' then
    return 'invalid completion request'
  end
  if request.auth == 'choco-pi' then
    if not session.valid_provider(request.provider) then
      return 'unsupported completion provider'
    end
  elseif request.auth ~= nil and request.auth ~= 'keyring' then
    return 'unsupported completion authentication'
  elseif not vim.list_contains(session.PROVIDERS, request.provider) then
    return 'unsupported completion provider'
  end
  if not session.valid_model(request.model) then
    return 'invalid completion model'
  end
  if type(request.prefix) ~= 'string' or type(request.suffix) ~= 'string' then
    return 'invalid completion context'
  end
  if #request.prefix + #request.suffix > MAX_CONTEXT then
    return 'the completion context is too large'
  end
end

---Accept only a lookup command for the selected provider. A literal key would
---otherwise be written to the worker's profile.
local function credential(provider)
  local loaded, auth, reason = pcall(function()
    return require('tomori.security').auth(provider)
  end)
  if not loaded then
    return nil, 'credential lookup is unavailable'
  end
  if type(auth) ~= 'table' then
    return nil, type(reason) == 'string' and reason or 'no stored credential'
  end
  local entry = auth[provider]
  if
    type(entry) ~= 'table'
    or entry.type ~= 'api_key'
    or type(entry.key) ~= 'string'
    or not entry.key:match('^!%S')
  then
    return nil, 'the credential reference is invalid'
  end
  return entry.key
end

local function start(provider, key, use_account)
  local current = { provider = provider, key = key, account = use_account, ready = use_account, cancelled = {} }
  local function receive(record)
    on_record(current, record)
  end
  local function on_exit()
    if worker == current then
      fail('the completion worker exited')
    end
  end
  local handle, reason
  if use_account then
    handle, reason = transport.start_account(receive, on_exit)
  else
    handle, reason = transport.start({
      [provider] = { type = 'api_key', key = key },
    }, receive, on_exit)
  end
  if not handle then
    return reason
  end
  current.handle = handle
  worker = current

  local group = vim.api.nvim_create_augroup('tomori_completion_worker', { clear = true })
  vim.api.nvim_create_autocmd('User', {
    group = group,
    pattern = 'TomoriSecretsChanged',
    callback = function()
      M.stop()
    end,
  })
  vim.api.nvim_create_autocmd('VimLeavePre', {
    group = group,
    callback = function()
      take_pending()
      retire(true)
    end,
  })
end

---Request one completion. A new request replaces an unfinished one. The
---callback runs exactly once, never before this function returns. Text is empty
---when the model suggests nothing.
---@param request { auth: string?, provider: string, model: string, prefix: string, suffix: string, filetype: string? }
---@param cb fun(text: string?, error: string?)
function M.request(request, cb)
  M.cancel()

  local function reject(message)
    vim.schedule(function()
      cb(nil, message)
    end)
  end

  local invalid = validate(request)
  if invalid then
    reject(invalid)
    return
  end
  local use_account = request.auth == 'choco-pi'
  next_id = next_id + 1
  local payload = vim.json.encode({
    type = use_account and 'complete' or nil,
    id = next_id,
    provider = request.provider,
    model = request.model,
    prefix = request.prefix,
    suffix = request.suffix,
    filetype = type(request.filetype) == 'string' and request.filetype or '',
  })
  if use_account and #payload > MAX_ACCOUNT_REQUEST then
    reject('the completion context is too large')
    return
  end
  local key, reason
  if not use_account then
    key, reason = credential(request.provider)
    if not key then
      M.stop()
      reject(reason)
      return
    end
    payload = '/tomori-complete ' .. payload
  end
  if worker and (worker.account ~= use_account or worker.provider ~= request.provider or worker.key ~= key) then
    retire()
  end
  if not worker then
    local failure = start(request.provider, key, use_account)
    if failure then
      reject(failure)
      return
    end
  end

  stop_timer(worker.idle)
  local job = { id = next_id, cb = cb, payload = payload }
  pending = job
  pending.timer = vim.defer_fn(function()
    if pending == job then
      fail('the completion timed out')
    end
  end, REQUEST_TIMEOUT)
  -- A failed write must not reach the callback before this function returns.
  vim.schedule(function()
    if pending == job then
      send_pending()
    end
  end)
end

---Cancel the unfinished request, if any. The process stays available.
function M.cancel()
  local request = take_pending()
  if not request then
    return
  end
  vim.schedule(function()
    request.cb(nil, 'cancelled')
  end)
  start_idle_timer()
  if not worker or not request.sent then
    return
  end
  local current = worker
  worker.cancelled[request.id] = vim.defer_fn(function()
    if worker == current and current.cancelled[request.id] then
      fail('the completion worker stopped responding')
    end
  end, CANCEL_TIMEOUT)
  local cancel = worker.account and vim.json.encode({ type = 'cancel', id = request.id })
    or '/tomori-cancel ' .. request.id
  if not worker.handle.send(cancel) then
    retire()
  end
end

---Cancel the unfinished request and end the process.
function M.stop()
  M.cancel()
  retire()
end

return M
