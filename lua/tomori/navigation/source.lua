local M = {}

-- Bound memory and scan time when the root is something like a home directory.
M.MAX_FILES = 200000

-- Generated trees are skipped even when no ignore file lists them.
local ignored = { '.git', '.hg', '.venv', '__pycache__', 'node_modules', 'target' }

---@class TomoriFileSource
---@field items string[] Paths relative to the root, appended as they are found.
---@field done boolean
---@field truncated boolean
---@field error string?
---@field stop fun()

local function ripgrep(root, source, on_change)
  local tail, process = '', nil
  local function on_stdout(_, data)
    if not data or source.done then
      return
    end
    data = tail .. data
    local from = 1
    while true do
      local at = data:find('\0', from, true)
      if not at then
        break
      end
      source.items[#source.items + 1] = data:sub(from, at - 1)
      from = at + 1
      if #source.items >= M.MAX_FILES then
        source.truncated = true
        source.stop()
        break
      end
    end
    tail = data:sub(from)
    on_change()
  end

  -- NUL separators keep unusual file names intact. User configuration is
  -- ignored because it can change the output format.
  local command = { 'rg', '--no-config', '--files', '--hidden', '--null', '--glob', '!.git' }
  for _, name in ipairs(ignored) do
    vim.list_extend(command, { '--glob', '!**/' .. name .. '/' })
  end
  local ok, result = pcall(vim.system, command, { cwd = root, stdout = on_stdout }, function(exit)
    if source.done then
      return
    end
    source.done = true
    -- Exit code 1 means no files. Code 2 can accompany usable partial results.
    if exit.code ~= 0 and exit.code ~= 1 and #source.items == 0 then
      source.error = 'rg failed: ' .. (vim.split(exit.stderr or '', '\n')[1] or exit.code)
    end
    on_change()
  end)
  if not ok then
    source.done, source.error = true, 'cannot start rg: ' .. tostring(result)
    on_change()
    return
  end
  process = result
  source.stop = function()
    source.done = true
    process:kill('sigterm')
  end
end

---Walk directories asynchronously when ripgrep is not installed.
local function walk(root, source, on_change)
  local skip = {}
  for _, name in ipairs(ignored) do
    skip[name] = true
  end
  -- The tail is explicit because the length of a sparse table is undefined.
  local queue, head, tail = { '' }, 1, 1
  source.stop = function()
    source.done = true
  end

  local function visit()
    if source.done then
      return
    end
    local dir = queue[head]
    if not dir then
      source.done = true
      on_change()
      return
    end
    queue[head] = nil
    head = head + 1
    vim.uv.fs_scandir(root .. '/' .. dir, function(err, handle)
      if source.done then
        return
      end
      if err and dir == '' then
        source.error = 'cannot read project: ' .. err
      end
      while handle do
        local name, kind = vim.uv.fs_scandir_next(handle)
        if not name then
          break
        end
        local path = dir .. name
        if not kind or kind == 'unknown' then
          local stat = vim.uv.fs_lstat(root .. '/' .. path)
          kind = stat and stat.type
        end
        -- Symbolic links are skipped, as ripgrep does, which also avoids cycles.
        if kind == 'directory' and not skip[name] then
          tail = tail + 1
          queue[tail] = path .. '/'
        elseif kind == 'file' and name ~= '.git' then
          source.items[#source.items + 1] = path
        end
        if #source.items >= M.MAX_FILES then
          source.truncated, source.done = true, true
          break
        end
      end
      on_change()
      visit()
    end)
  end
  visit()
end

---List project files in the background. Callbacks may run in a fast context.
---@param root string
---@param on_change fun()
---@return TomoriFileSource
function M.start(root, on_change)
  local source = { items = {}, done = false, truncated = false, stop = function() end }
  local start = vim.fn.executable('rg') == 1 and ripgrep or walk
  start(root, source, on_change)
  return source
end

return M
