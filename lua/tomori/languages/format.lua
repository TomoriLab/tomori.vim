local M = {}

local DEFAULT_TIMEOUT_MS = 5000

local function fail(message)
  vim.notify('Ruff format: ' .. message, vim.log.levels.WARN)
  return false
end

local function split_lines(text)
  return vim.split((text:gsub('\n$', '')), '\n', { plain = true })
end

---Replace only changed hunks so that marks, folds and cursors elsewhere survive.
local function apply(buf, before, after)
  local hunks = vim.text.diff(before, after, { result_type = 'indices' })
  local lines = split_lines(after)
  for index = #hunks, 1, -1 do
    local old_start, old_count, new_start, new_count = unpack(hunks[index])
    -- A pure insertion is reported relative to the line that precedes it.
    local first = old_count == 0 and old_start or old_start - 1
    local replacement = vim.list_slice(lines, new_start, new_start + new_count - 1)
    vim.api.nvim_buf_set_lines(buf, first, first + old_count, true, replacement)
  end
end

---Format a Python buffer synchronously. The buffer is unchanged unless Ruff succeeds.
---@param buf integer
---@param timeout_ms? integer
---@return boolean
function M.format(buf, timeout_ms)
  if buf == 0 then
    buf = vim.api.nvim_get_current_buf()
  end
  if vim.bo[buf].filetype ~= 'python' then
    return fail('only Python buffers are supported')
  end
  if vim.bo[buf].buftype ~= '' or not vim.bo[buf].modifiable then
    return fail('this buffer cannot be modified')
  end
  local ruff = vim.fn.exepath('ruff')
  if ruff == '' then
    return fail('ruff was not found on PATH')
  end

  local command = { vim.fn.fnamemodify(ruff, ':p'), 'format' }
  local cwd = vim.fn.getcwd()
  local name = vim.api.nvim_buf_get_name(buf)
  if name ~= '' and not name:match('^%a[%w+.-]+://') then
    -- The file name selects the project configuration; Ruff never reads or writes the file.
    vim.list_extend(command, { '--stdin-filename', name })
    local parent = vim.fs.dirname(name)
    if vim.fn.isdirectory(parent) == 1 then
      cwd = parent
    end
  end
  command[#command + 1] = '-'

  local before = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, true), '\n') .. '\n'
  local started, process = pcall(vim.system, command, { cwd = cwd, stdin = before })
  if not started then
    return fail('could not start: ' .. tostring(process))
  end
  local result = process:wait(timeout_ms or DEFAULT_TIMEOUT_MS)
  -- The result is missing when a killed wrapper leaves a child holding the pipes open.
  -- Waiting handles only fast events, so nothing else can edit the buffer meanwhile.
  if not result or result.code == 124 then
    return fail('timed out or was interrupted')
  end
  if result.code ~= 0 or result.signal ~= 0 then
    local detail = vim.trim(result.stderr or '')
    return fail(detail ~= '' and detail or ('exited with code ' .. result.code))
  end

  local after = result.stdout or ''
  if after == '' and before:find('%S') then
    return fail('returned no output')
  end
  -- Neovim stores line endings in 'fileformat', so a CRLF preference must not add literal CRs.
  if not before:find('\r', 1, true) then
    after = after:gsub('\r\n', '\n')
  end
  if after:sub(-1) ~= '\n' then
    after = after .. '\n'
  end

  if after ~= before then
    apply(buf, before, after)
  end
  return true
end

return M
