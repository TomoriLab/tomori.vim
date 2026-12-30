local M = {}

local MAX_TREESITTER_BYTES = 1024 * 1024
local SAVE_FORMAT_TIMEOUT_MS = 300

local function start_treesitter(buf)
  if vim.bo[buf].buftype ~= '' then
    return
  end
  if vim.api.nvim_buf_get_offset(buf, vim.api.nvim_buf_line_count(buf)) > MAX_TREESITTER_BYTES then
    -- Some bundled ftplugins start Tree-sitter themselves; stopping restores regex syntax.
    vim.treesitter.stop(buf)
    return
  end
  if vim.treesitter.highlighter.active[buf] then
    return
  end
  local lang = vim.treesitter.language.get_lang(vim.bo[buf].filetype)
  if not lang then
    return
  end
  -- Incompatible parsers and queries raise errors, which must not interrupt opening a file.
  local loaded, available = pcall(vim.treesitter.language.add, lang)
  if not (loaded and available) then
    return
  end
  local parsed, query = pcall(vim.treesitter.query.get, lang, 'highlights')
  if parsed and query then
    pcall(vim.treesitter.start, buf, lang)
  end
end

function M.setup()
  local settings = require('tomori.settings')
  local profile = require('tomori.profile')
  local format = require('tomori.languages.format')
  local python = profile.has_language('python')
  local group = vim.api.nvim_create_augroup('tomori_languages', { clear = true })

  -- Neovim has no built-in parser mapping for the React filetypes.
  vim.treesitter.language.register('tsx', 'typescriptreact')
  vim.treesitter.language.register('javascript', 'javascriptreact')

  vim.api.nvim_create_autocmd('FileType', {
    group = group,
    desc = 'Start Tree-sitter when a parser and highlights are installed',
    callback = function(args)
      start_treesitter(args.buf)
    end,
  })
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buf) and vim.bo[buf].filetype ~= '' then
      start_treesitter(buf)
    end
  end

  vim.api.nvim_create_user_command('TomoriFormat', function()
    if not python then
      require('tomori.core.window').warn(profile.explain('Python formatting'))
      return
    end
    format.format(0)
  end, { desc = 'Format the Python buffer with Ruff', force = true })
  vim.keymap.set('n', '<leader>cf', '<Cmd>TomoriFormat<CR>', { desc = 'Format buffer' })

  vim.api.nvim_create_autocmd('BufWritePre', {
    group = group,
    desc = 'Format Python on save when enabled',
    callback = function(args)
      if not python or vim.bo[args.buf].filetype ~= 'python' or settings.get().formatOnSave ~= true then
        return
      end
      -- Reformatting would invalidate the line range of a partial write such as :1,5write.
      local first = vim.api.nvim_buf_get_mark(args.buf, '[')[1]
      local last = vim.api.nvim_buf_get_mark(args.buf, ']')[1]
      if first <= 1 and last >= vim.api.nvim_buf_line_count(args.buf) then
        format.format(args.buf, SAVE_FORMAT_TIMEOUT_MS)
      end
    end,
  })

  local languages = profile.get().languages
  if settings.get().lsp == true and #languages > 0 then
    require('tomori.languages.lsp').setup(group, languages)
  end
end

return M
