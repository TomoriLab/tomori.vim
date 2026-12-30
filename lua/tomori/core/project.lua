local M = {}

-- Repository markers outrank manifests so monorepo packages share one root.
local markers = { { '.git', '.hg' }, { 'pyproject.toml', 'package.json', 'Cargo.toml', 'go.mod' } }

---Return the canonical project root for a buffer.
---@param buf integer?
---@return string
function M.root(buf)
  buf = buf or vim.api.nvim_get_current_buf()
  if vim.b[buf].tomori_root then
    return vim.b[buf].tomori_root
  end

  local cwd = vim.uv.cwd() or vim.env.HOME
  local name = vim.api.nvim_buf_get_name(buf)
  local is_file = name ~= '' and vim.bo[buf].buftype == '' and not name:match('^%a[%w+.-]+://')
  local path = is_file and name or cwd
  local root = vim.fs.root(path, markers)
  if not root then
    local inside_cwd = not is_file or vim.fs.relpath(cwd, name) ~= nil
    root = inside_cwd and cwd or vim.fs.dirname(name)
  end
  return vim.uv.fs_realpath(root) or cwd
end

return M
