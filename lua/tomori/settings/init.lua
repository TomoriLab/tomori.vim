-- Public entry point for user preferences. The UI module loads on first use.
local schema = require('tomori.settings.schema')
local store = require('tomori.settings.store')

local M = {}

local WINDOW_OPTIONS = { 'number', 'relativenumber', 'cursorline', 'wrap' }

local live = schema.defaults()
local startup = vim.deepcopy(live)
-- Neovim restores remembered window options when a hidden buffer is shown again,
-- so buffers hidden during a save are refreshed on their next display.
local stale_buffers = {}

local function is_ordinary(buffer)
  return vim.bo[buffer].buftype == ''
end

local function apply_to_window(window)
  for _, name in ipairs(WINDOW_OPTIONS) do
    vim.wo[window][name] = live[name]
  end
end

local function apply_window_options()
  for _, window in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_get_config(window).relative == '' then
      if is_ordinary(vim.api.nvim_win_get_buf(window)) then
        apply_to_window(window)
      else
        -- Terminals and tool windows keep their look, while files opened there
        -- later inherit the new defaults.
        vim.api.nvim_win_call(window, function()
          for _, name in ipairs(WINDOW_OPTIONS) do
            vim.go[name] = live[name]
          end
        end)
      end
    end
  end
end

local function apply_tab_options(previous_tabstop)
  local previous_shiftwidth = vim.go.shiftwidth
  vim.go.tabstop = live.tabstop
  vim.go.shiftwidth = 0
  vim.go.softtabstop = -1
  for _, buffer in ipairs(vim.api.nvim_list_bufs()) do
    local options = vim.bo[buffer]
    -- A different value means a filetype plugin, modeline, or .editorconfig chose it.
    local follows_default = options.tabstop == previous_tabstop
      and options.shiftwidth == previous_shiftwidth
      and vim.tbl_isempty(vim.b[buffer].editorconfig or {})
    -- Unloaded buffers count too: during startup the first buffer is not loaded yet.
    if is_ordinary(buffer) and follows_default then
      options.tabstop = live.tabstop
      options.shiftwidth = 0
      options.softtabstop = -1
    end
  end
end

local function apply(previous_tabstop)
  apply_window_options()
  apply_tab_options(previous_tabstop)
end

-- Returns a copy, so callers cannot change the live preferences by accident.
function M.get()
  return vim.deepcopy(live)
end

-- Reports whether a draft differs from what startup-only features are using.
function M.needs_restart(values)
  for _, item in ipairs(schema.items) do
    if item.restart and values[item.key] ~= startup[item.key] then
      return true
    end
  end
  return false
end

-- Persists and applies a complete set of values. Returns true, or nil plus a message.
function M.commit(snapshot, values)
  local ok, err = store.save(snapshot, values)
  if not ok then
    return nil, err
  end
  local previous_tabstop = live.tabstop
  live = vim.deepcopy(values)
  for _, buffer in ipairs(vim.api.nvim_list_bufs()) do
    if is_ordinary(buffer) and vim.fn.bufwinid(buffer) == -1 then
      stale_buffers[buffer] = true
    end
  end
  apply(previous_tabstop)
  return true
end

function M.open()
  require('tomori.settings.ui').open()
end

function M.setup()
  local snapshot = store.load()
  live = snapshot.values
  startup = vim.deepcopy(live)
  apply(vim.go.tabstop)

  local group = vim.api.nvim_create_augroup('TomoriSettings', { clear = true })
  vim.api.nvim_create_autocmd('BufWinEnter', {
    group = group,
    callback = function(event)
      if stale_buffers[event.buf] then
        stale_buffers[event.buf] = nil
        for _, window in ipairs(vim.fn.win_findbuf(event.buf)) do
          apply_to_window(window)
        end
      end
    end,
  })
  vim.api.nvim_create_autocmd('BufWipeout', {
    group = group,
    callback = function(event)
      stale_buffers[event.buf] = nil
    end,
  })

  vim.api.nvim_create_user_command('Settings', M.open, { desc = 'Open Tomori settings', force = true })
  vim.keymap.set('n', '<leader>,', M.open, { desc = 'Open settings' })

  if snapshot.problem then
    vim.schedule(function()
      vim.notify('Tomori: ' .. snapshot.problem, vim.log.levels.WARN)
    end)
  end
end

return M
