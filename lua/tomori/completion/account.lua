-- Account discovery never shares a child or a request timer with source completion.
local M = {}

local session = require('tomori.completion.session')
local transport = require('tomori.completion.transport')
local DISCOVERY_TIMEOUT = 10000
local MAX_MODELS = 4096
local LOGIN = 'run choco-pi and use /login, then refresh the model list'
local errors = {
  login = LOGIN,
  auth = LOGIN,
  model = 'the model is unavailable; refresh the choco-pi model list',
  limit = 'the choco-pi provider rate limit was reached',
  cancelled = 'cancelled',
  unavailable = 'the choco-pi SDK is unavailable; check the choco-pi installation',
}

-- Never forward SDK diagnostics, which could contain source or credentials.
function M.message(code)
  return errors[code] or 'the choco-pi request failed'
end

local function models_from(record)
  if record.error == 'login' then
    return {}
  end
  if record.error ~= nil then
    return nil, M.message(record.error)
  end
  if not vim.islist(record.models) or #record.models > MAX_MODELS then
    return nil, 'invalid choco-pi model list'
  end
  local models = {}
  for _, row in ipairs(record.models) do
    if
      type(row) ~= 'table'
      or not session.valid_provider(row.provider)
      or not session.valid_model(row.model)
      or type(row.default) ~= 'boolean'
    then
      return nil, 'invalid choco-pi model list'
    end
    models[#models + 1] = { provider = row.provider, model = row.model, default = row.default }
  end
  table.sort(models, function(a, b)
    if a.default ~= b.default then
      return a.default
    end
    if a.provider ~= b.provider then
      return a.provider < b.provider
    end
    return a.model < b.model
  end)
  return models
end

---@param cb fun(models: table[]?, error: string?)
---@return fun() cancel
function M.models(cb)
  local handle, timer
  local function finish(deliver, models, err)
    local callback = cb
    if not callback then
      return
    end
    cb = nil
    if timer and not timer:is_closing() then
      timer:close()
    end
    if handle then
      handle.stop()
    end
    if deliver then
      callback(models, err)
    end
  end

  vim.schedule(function()
    if not cb then
      return
    end
    local reason
    handle, reason = transport.start_account(function(record)
      if cb and record.id == 1 then
        finish(true, models_from(record))
      end
    end, function()
      finish(true, nil, 'the choco-pi model worker exited')
    end)
    if not handle then
      finish(true, nil, reason)
    elseif not handle.send(vim.json.encode({ type = 'models', id = 1 })) then
      finish(true, nil, 'the choco-pi model worker is not accepting requests')
    else
      timer = vim.defer_fn(function()
        finish(true, nil, 'loading choco-pi models timed out')
      end, DISCOVERY_TIMEOUT)
    end
  end)

  return function()
    finish(false)
  end
end

return M
