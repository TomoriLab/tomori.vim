-- Keeps open buffers consistent with file operations.
local M = {}

local paths = require('tomori.explorer.paths')
local api = vim.api

local function is_file(buf)
  local name = api.nvim_buf_get_name(buf)
  return vim.bo[buf].buftype == '' and vim.startswith(name, '/')
end

---List file buffers at or below a path, including those opened through a link.
---@return { buf: integer, suffix: string }[]
local function affected(path)
  local result = {}
  for _, buf in ipairs(api.nvim_list_bufs()) do
    if is_file(buf) then
      local name = api.nvim_buf_get_name(buf)
      local suffix = paths.below(path, name)
        or paths.below(path, paths.canonical(name))
        or paths.below(path, vim.uv.fs_realpath(name) or name)
      if suffix then
        result[#result + 1] = { buf = buf, suffix = suffix }
      end
    end
  end
  return result
end

---Return an error message when unsaved text belongs to a path.
function M.unsaved(path)
  for _, item in ipairs(affected(path)) do
    if vim.bo[item.buf].modified then
      return 'save or discard unsaved changes first: ' .. paths.display(api.nvim_buf_get_name(item.buf))
    end
  end
end

---Return a loaded buffer that shows exactly this file.
---@param path string Resolved path of an existing file.
function M.find(path)
  local loaded = vim.tbl_filter(function(buf)
    return api.nvim_buf_is_loaded(buf) and is_file(buf)
  end, api.nvim_list_bufs())
  for _, buf in ipairs(loaded) do
    if api.nvim_buf_get_name(buf) == path then
      return buf
    end
  end
  -- Resolving every name would slow down each opened file. Another name can only
  -- lead to this file if it ends in the same component or in a link.
  local last = paths.name(path):lower()
  for _, buf in ipairs(loaded) do
    local name = api.nvim_buf_get_name(buf)
    if (paths.name(name):lower() == last or vim.uv.fs_readlink(name)) and vim.uv.fs_realpath(name) == path then
      return buf
    end
  end
end

---Return the paths of modified buffers inside the project, relative to it.
function M.modified(root)
  local result = {}
  for _, buf in ipairs(api.nvim_list_bufs()) do
    if vim.bo[buf].modified and is_file(buf) then
      local relative = paths.below(root, paths.canonical(api.nvim_buf_get_name(buf)))
      if relative then
        result[relative] = true
      end
    end
  end
  return result
end

---Close unmodified buffers of a path without closing their windows.
function M.discard(path)
  for _, item in ipairs(affected(path)) do
    -- Autocommands of an earlier buffer may have closed this one or its windows.
    if api.nvim_buf_is_valid(item.buf) and not vim.bo[item.buf].modified then
      for _, win in ipairs(vim.fn.win_findbuf(item.buf)) do
        pcall(api.nvim_win_call, win, function()
          local alternate = vim.fn.bufnr('#')
          if alternate > 0 and alternate ~= item.buf and vim.bo[alternate].buflisted then
            pcall(api.nvim_win_set_buf, win, alternate)
          else
            pcall(vim.cmd.enew)
          end
        end)
      end
      -- A buffer that is still visible, for example in a pinned window, stays.
      if #vim.fn.win_findbuf(item.buf) == 0 then
        pcall(api.nvim_buf_delete, item.buf, {})
      end
    end
  end
end

local function rename_loaded(buf, name)
  -- Language servers track documents by path, so they must see a close and a
  -- new open. Reloading fires the events that attach them again.
  for _, client in ipairs(vim.lsp.get_clients({ bufnr = buf })) do
    vim.lsp.buf_detach_client(buf, client.id)
  end
  local old = api.nvim_buf_get_name(buf)
  api.nvim_buf_set_name(buf, name)
  -- Neovim keeps the old name in a new unlisted buffer.
  for _, other in ipairs(api.nvim_list_bufs()) do
    if other ~= buf and api.nvim_buf_get_name(other) == old then
      pcall(api.nvim_buf_delete, other, {})
    end
  end
  -- Without a reload, the next write would refuse to replace "another" file.
  api.nvim_buf_call(buf, function()
    vim.cmd('silent edit')
  end)
end

---Capture the buffers of a path before a move. The returned function points
---them to the new path and returns an error message when one could not follow.
function M.prepare_move(from)
  local items = affected(from)
  return function(to)
    local failure
    for _, item in ipairs(items) do
      local name = item.suffix == '' and to or paths.join(to, item.suffix)
      local ok, err = pcall(function()
        if api.nvim_buf_is_loaded(item.buf) then
          rename_loaded(item.buf, name)
        else
          local listed = vim.bo[item.buf].buflisted
          vim.bo[vim.fn.bufadd(name)].buflisted = listed
          api.nvim_buf_delete(item.buf, {})
        end
      end)
      failure = failure or not ok and tostring(err) or nil
    end
    return failure
  end
end

return M
