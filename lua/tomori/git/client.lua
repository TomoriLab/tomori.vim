-- Runs local Git commands without a shell, without a network transport and without
-- the programs that a repository can configure.
local M = {}

local ERROR_LIMIT = 4096

-- Variables that select configuration files are kept. The others could point Git at
-- another repository, for example when a Git hook started the editor.
local KEEP = {
  GIT_CONFIG_GLOBAL = true,
  GIT_CONFIG_SYSTEM = true,
  GIT_CONFIG_NOSYSTEM = true,
  GIT_CEILING_DIRECTORIES = true,
  GIT_EXEC_PATH = true,
}

local function environment(config)
  local env = {}
  for name, value in pairs(vim.fn.environ()) do
    if KEEP[name] or not vim.startswith(name, 'GIT_') then
      env[name] = value
    end
  end
  env.LC_ALL = 'C'
  env.GIT_TERMINAL_PROMPT = '0'
  -- Reading the status must not rewrite the index.
  env.GIT_OPTIONAL_LOCKS = '0'
  -- A partial clone would otherwise download missing objects.
  env.GIT_NO_LAZY_FETCH = '1'
  env.GIT_ALLOW_PROTOCOL = 'none'
  local entries = {
    { 'core.fsmonitor', 'false' },
    { 'core.hooksPath', '/dev/null' },
  }
  vim.list_extend(entries, config or {})
  -- Unlike -c arguments, these accept driver names that contain an equals sign.
  env.GIT_CONFIG_COUNT = #entries
  for index, entry in ipairs(entries) do
    env['GIT_CONFIG_KEY_' .. index - 1] = entry[1]
    env['GIT_CONFIG_VALUE_' .. index - 1] = entry[2]
  end
  return env
end

---Run Git and report the result on the main loop, exactly once.
---@param cwd string
---@param arguments string[]
---@param options { config?: string[][], input?: string, limit?: integer, timeout?: integer }
---@param done fun(result: { code: integer, stdout: string, stderr: string, truncated: boolean, failure?: string })
---@return vim.SystemObj?
function M.run(cwd, arguments, options, done)
  local command = { 'git', '--no-pager', '--literal-pathspecs' }
  vim.list_extend(command, arguments)
  local limit = options.limit or 1024 * 1024
  local out, size, truncated = {}, 0, false
  local errors, error_size = {}, 0
  local process
  local started, message = pcall(function()
    process = vim.system(command, {
      cwd = cwd,
      env = environment(options.config),
      clear_env = true,
      stdin = options.input,
      timeout = options.timeout or 30000,
      stdout = function(_, data)
        if not data or truncated then
          return
        end
        if size + #data > limit then
          data = data:sub(1, limit - size)
          truncated = true
          process:kill('sigterm')
        end
        size = size + #data
        out[#out + 1] = data
      end,
      stderr = function(_, data)
        if data and error_size < ERROR_LIMIT then
          data = data:sub(1, ERROR_LIMIT - error_size)
          error_size = error_size + #data
          errors[#errors + 1] = data
        end
      end,
    }, function(result)
      vim.schedule(function()
        done({
          code = truncated and 0 or result.code,
          stdout = table.concat(out),
          stderr = table.concat(errors),
          truncated = truncated,
          failure = not truncated and result.code == 124 and 'Git did not answer in time' or nil,
        })
      end)
    end)
  end)
  if not started then
    local missing = vim.fn.executable('git') == 0
    vim.schedule(function()
      done({
        code = -1,
        stdout = '',
        stderr = '',
        truncated = false,
        failure = missing and 'Git is not installed' or 'cannot start Git: ' .. tostring(message),
      })
    end)
  end
  return process
end

return M
