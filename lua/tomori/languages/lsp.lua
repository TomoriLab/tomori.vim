local M = {}

local function on_path(name)
  local path = vim.fn.exepath(name)
  return path ~= '' and vim.fn.fnamemodify(path, ':p') or nil
end

---Distributions may install only versioned binaries, such as clangd-20.
local function find_clangd()
  local plain = on_path('clangd')
  if plain then
    return plain
  end
  local best, best_version = nil, -1
  for _, dir in ipairs(vim.split(vim.env.PATH or '', ':', { trimempty = true })) do
    for name in vim.fs.dir(dir) do
      local version = tonumber(name:match('^clangd%-(%d+)$'))
      local path = vim.fs.joinpath(dir, name)
      if version and version > best_version and vim.fn.executable(path) == 1 then
        best, best_version = vim.fn.fnamemodify(path, ':p'), version
      end
    end
  end
  return best
end

---The swift command is never used for discovery because unrelated tools share that name.
local function find_sourcekit()
  local direct = on_path('sourcekit-lsp')
  if direct then
    return direct
  end
  local home = vim.env.SWIFTLY_HOME_DIR or vim.fs.normalize('~/.local/share/swiftly')
  local proxy = vim.fs.joinpath(vim.env.SWIFTLY_BIN_DIR or vim.fs.joinpath(home, 'bin'), 'sourcekit-lsp')
  if vim.fn.executable(proxy) == 1 then
    return proxy
  end
  local file = io.open(vim.fs.joinpath(home, 'config.json'), 'r')
  if not file then
    return nil
  end
  local content = file:read('*a')
  file:close()
  local ok, config = pcall(vim.json.decode, content or '')
  local version = ok and type(config) == 'table' and config.inUse
  if type(version) ~= 'string' or not version:match('^%w[%w._-]*$') then
    return nil
  end
  local path = vim.fs.joinpath(home, 'toolchains', version, 'usr/bin/sourcekit-lsp')
  return vim.fn.executable(path) == 1 and path or nil
end

---Return the nearest virtual environment, without leaving the enclosing repository.
local function find_venv(root)
  local dir = root
  while dir do
    local venv = vim.fs.joinpath(dir, '.venv')
    if vim.uv.fs_stat(vim.fs.joinpath(venv, 'pyvenv.cfg')) then
      return venv
    end
    local parent = vim.fs.dirname(dir)
    if vim.uv.fs_stat(vim.fs.joinpath(dir, '.git')) or parent == dir then
      return nil
    end
    dir = parent
  end
end

-- The environment keeps toolchains from downloading components or dependencies implicitly.
-- File types are grouped by the installer language that enables them.
local servers = {
  ty = {
    args = { 'server' },
    filetypes = { python = { 'python' } },
    -- A uv workspace keeps uv.lock and .venv at its root, above member pyproject.toml files.
    root_markers = { { 'ty.toml', 'uv.lock' }, 'pyproject.toml', { 'setup.py', 'setup.cfg', '.git' } },
    env = function(root)
      -- An environment activated for another project would otherwise override .venv.
      local venv = root and find_venv(root)
      return venv and { VIRTUAL_ENV = venv } or nil
    end,
  },
  clangd = {
    find = find_clangd,
    filetypes = { c = { 'c', 'objc' }, cpp = { 'cpp', 'objcpp' } },
    root_markers = { { '.clangd', 'compile_commands.json', 'compile_flags.txt' }, '.git' },
  },
  sourcekit = {
    find = find_sourcekit,
    filetypes = { swift = { 'swift' } },
    root_markers = { { 'Package.swift', 'buildServer.json', '.bsp' }, '.git' },
  },
  rust_analyzer = {
    command = 'rust-analyzer',
    filetypes = { rust = { 'rust' } },
    root_markers = { { 'rust-project.json', 'Cargo.lock' }, 'Cargo.toml', '.git' },
    env = { CARGO_NET_OFFLINE = 'true', RUSTUP_AUTO_INSTALL = '0' },
  },
  gopls = {
    filetypes = { go = { 'go', 'gomod', 'gowork', 'gotmpl' } },
    root_markers = { 'go.work', 'go.mod', '.git' },
    env = { GOPROXY = 'off', GOTOOLCHAIN = 'local' },
  },
  ts_ls = {
    command = 'typescript-language-server',
    args = { '--stdio' },
    filetypes = { typescript = { 'typescript', 'typescriptreact', 'javascript', 'javascriptreact' } },
    root_markers = { { 'tsconfig.json', 'jsconfig.json', 'package.json' }, '.git' },
    init_options = { disableAutomaticTypingAcquisition = true },
  },
}

---@param group integer
---@param languages string[] Languages included in the installed profile.
function M.setup(group, languages)
  -- Neovim treats .h files as C++ by default, which would leave a C-only profile without headers.
  local has_c, has_cpp = vim.list_contains(languages, 'c'), vim.list_contains(languages, 'cpp')
  if has_c and not has_cpp and vim.g.c_syntax_for_h == nil then
    vim.g.c_syntax_for_h = 1
  end

  vim.api.nvim_create_autocmd('LspAttach', {
    group = group,
    desc = 'Enable native completion for Tomori language servers',
    callback = function(args)
      local client = vim.lsp.get_client_by_id(args.data.client_id)
      if client and servers[client.name] and client:supports_method('textDocument/completion', args.buf) then
        -- Without noselect, automatic completion would insert the first candidate.
        vim.bo[args.buf].completeopt = 'menuone,noselect,popup'
        vim.lsp.completion.enable(true, client.id, args.buf, { autotrigger = true })
      end
    end,
  })

  for name, server in pairs(servers) do
    local filetypes = {}
    for _, language in ipairs(languages) do
      vim.list_extend(filetypes, server.filetypes[language] or {})
    end
    local executable
    if #filetypes == 0 then
      executable = nil
    elseif server.find then
      executable = server.find()
    else
      executable = on_path(server.command or name)
    end
    if executable then
      local command = vim.list_extend({ executable }, server.args or {})
      vim.lsp.config(name, {
        -- Swiftly and rustup proxies select a toolchain from the working directory.
        cmd = function(dispatchers, config)
          local env = server.env
          if type(env) == 'function' then
            env = env(config.root_dir)
          end
          return vim.lsp.rpc.start(command, dispatchers, { cwd = config.root_dir, env = env })
        end,
        filetypes = filetypes,
        root_markers = server.root_markers,
        init_options = server.init_options,
      })
      vim.lsp.enable(name)
    end
  end
end

return M
