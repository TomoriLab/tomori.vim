-- The single registry behind the top menus and the command palette. Every entry runs
-- fixed code against a context captured before the menu took focus. Nothing typed into
-- the palette is ever executed.
--
-- Context: { origin, win?, buf?, insert, append, visual }. "win" is the window with
-- the file being edited, even when a sidebar had focus. It is nil without one.
local M = {}

local api = vim.api

local function warn(message)
  require('tomori.core.window').warn(message)
end

local function focus(ctx)
  api.nvim_set_current_win(ctx.win)
end

---Focus a window that can receive another file. The start page gives up its own window.
local function focus_replaceable(ctx)
  if ctx.win then
    focus(ctx)
  elseif vim.bo[api.nvim_win_get_buf(ctx.origin)].filetype ~= 'tomori-home' then
    require('tomori.core.window').focus_editor()
  end
end

local function has_file(ctx)
  return ctx.win ~= nil
end

local function editable(ctx)
  return ctx.win ~= nil and vim.bo[ctx.buf].modifiable
end

local function has_clipboard()
  return vim.fn.has('clipboard') == 1
end

local function supports(method)
  return function(ctx)
    return ctx.win ~= nil and #vim.lsp.get_clients({ bufnr = ctx.buf, method = method }) > 0
  end
end

local function listed_buffers()
  return vim.tbl_filter(function(buf)
    return vim.bo[buf].buflisted
  end, api.nvim_list_bufs())
end

---Write under a name chosen by the user. Returns true only after a successful write.
local function save_as()
  local input
  vim.ui.input({
    prompt = 'Save as: ',
    default = vim.fn.fnamemodify(api.nvim_buf_get_name(0), ':~:.'),
    completion = 'file',
  }, function(value)
    input = value
  end)
  if not input or vim.trim(input) == '' then
    return false
  end
  local path = vim.fn.fnamemodify(vim.fs.normalize(input, { expand_env = false }), ':p')
  if path == api.nvim_buf_get_name(0) then
    vim.cmd.write()
    return true
  end
  -- :saveas renames the buffer before writing, so a doomed write is refused first.
  if vim.fn.isdirectory(path) == 1 or vim.fn.isdirectory(vim.fs.dirname(path)) == 0 then
    warn('choose a file in an existing folder')
    return false
  end
  local exists = vim.uv.fs_lstat(path) ~= nil
  if exists then
    local question = vim.fn.strtrans(vim.fs.basename(path)) .. ' already exists. Replace it?'
    if vim.fn.confirm(question, '&Replace\n&Cancel', 2, 'Warning') ~= 1 then
      return false
    end
  end
  vim.cmd.saveas({ args = { path }, bang = exists, magic = { file = false, bar = false } })
  return true
end

local function save(ctx)
  if api.nvim_buf_get_name(ctx.buf) == '' then
    focus(ctx)
    return save_as()
  end
  api.nvim_win_call(ctx.win, function()
    vim.cmd.write()
  end)
  return true
end

---Close one file but keep every window that showed it.
local function close_file(ctx)
  local buf, discard = ctx.buf, false
  if vim.bo[buf].modified then
    local name = vim.fs.basename(api.nvim_buf_get_name(buf))
    local question = ('Save changes to %s?'):format(name == '' and 'Untitled' or vim.fn.strtrans(name))
    local choice = vim.fn.confirm(question, '&Save\n&Discard\n&Cancel', 3, 'Question')
    if choice == 1 then
      if not save(ctx) or vim.bo[buf].modified then
        return
      end
    elseif choice == 2 then
      discard = true
    else
      return
    end
  end

  local next_buf
  local alternate = api.nvim_win_call(ctx.win, function()
    return vim.fn.bufnr('#')
  end)
  for _, other in ipairs(listed_buffers()) do
    if other ~= buf and vim.bo[other].buftype == '' and (not next_buf or other == alternate) then
      next_buf = other
    end
  end
  next_buf = next_buf or api.nvim_create_buf(true, false)
  for _, window in ipairs(vim.fn.win_findbuf(buf)) do
    api.nvim_win_set_buf(window, next_buf)
  end
  if api.nvim_buf_is_valid(buf) then
    vim.cmd.bdelete({ count = buf, bang = discard })
  end
end

local function go_to_line(ctx)
  focus(ctx)
  local last = api.nvim_buf_line_count(ctx.buf)
  vim.ui.input({ prompt = ('Go to line (1-%d): '):format(last) }, function(value)
    local line = value and value:match('^%s*(%d+)%s*$')
    if line then
      vim.cmd.normal({ args = { "m'" }, bang = true })
      api.nvim_win_set_cursor(ctx.win, { math.max(1, math.min(last, tonumber(line))), 0 })
      vim.cmd.normal({ args = { '^zv' }, bang = true })
    elseif value and value ~= '' then
      warn('enter a line number')
    end
  end)
end

---Run fixed Normal mode keys in the edited file, optionally over the last selection.
local function normal(keys, visual_keys)
  return function(ctx)
    focus(ctx)
    local selected = visual_keys and ctx.visual
    vim.cmd.normal({ args = { selected and 'gv' .. visual_keys or keys }, bang = true })
  end
end

---Leave fixed keys waiting for the user in the edited file.
local function start_typing(keys)
  return function(ctx)
    focus(ctx)
    api.nvim_feedkeys(vim.keycode(keys), 'n', false)
  end
end

local function paste(ctx)
  focus(ctx)
  local keys = ctx.visual and 'gv"+P' or ctx.append and '"+gp' or '"+gP'
  local charwise = vim.fn.getregtype('+') == 'v'
  vim.cmd.normal({ args = { keys }, bang = true })
  return ctx.append and charwise
end

---Describe an existing user command. Commands that are not defined are left out.
local function command(name, extra)
  return vim.tbl_extend('force', {
    available = function()
      return vim.fn.exists(':' .. name) == 2
    end,
    run = function()
      api.nvim_cmd({ cmd = name }, {})
    end,
  }, extra)
end

local function included(feature)
  return function()
    return require('tomori.profile').unavailable(feature) == nil
  end
end

local function selection(ctx)
  return ctx.visual and ctx.win == ctx.origin
end

local function neighbor(step)
  return function(ctx)
    focus(ctx)
    vim.cmd[step]()
  end
end

local function several_files(ctx)
  return ctx.win ~= nil and #listed_buffers() > 1
end

local function can_jump(step)
  return function(ctx)
    if not ctx.win then
      return false
    end
    local jumps, position = unpack(vim.fn.getjumplist(ctx.win))
    if step < 0 then
      return position > 0
    end
    return position + 1 < #jumps
  end
end

local function to_problem(step)
  return function(ctx)
    focus(ctx)
    vim.diagnostic.jump({ count = step })
  end
end

local function has_problems(ctx)
  return ctx.win ~= nil and next(vim.diagnostic.count(ctx.buf)) ~= nil
end

-- "lhs" shows "keys" only while that mapping exists. Native keys need no check.
-- "resume" returns to Insert or Visual mode when the menu was opened from there.
local registry = {
  ['file.new'] = {
    label = 'New File', keys = ':enew', words = 'create untitled',
    run = function(ctx)
      focus_replaceable(ctx)
      vim.cmd.enew()
    end,
  },
  ['file.open'] = command('TomoriFiles', {
    label = 'Open File…', lhs = '<C-p>', keys = 'Ctrl+P', words = 'quick find search go',
  }),
  ['file.save'] = {
    label = 'Save', keys = ':w', words = 'write', resume = true,
    enabled = has_file, run = function(ctx) save(ctx) end,
  },
  ['file.save_as'] = {
    label = 'Save As…', keys = ':saveas', words = 'write rename copy', enabled = has_file,
    run = function(ctx)
      focus(ctx)
      save_as()
    end,
  },
  ['file.save_all'] = {
    label = 'Save All', keys = ':wa', words = 'write', resume = true,
    enabled = function()
      return #vim.fn.getbufinfo({ bufmodified = 1 }) > 0
    end,
    run = function() vim.cmd.wall() end,
  },
  ['file.close'] = {
    label = 'Close File', words = 'buffer tab delete',
    enabled = function(ctx)
      return ctx.win ~= nil
        and (several_files(ctx) or vim.bo[ctx.buf].modified or api.nvim_buf_get_name(ctx.buf) ~= '')
    end,
    run = close_file,
  },
  ['file.settings'] = command('Settings', {
    label = 'Settings', lhs = '<leader>,', keys = 'Space ,', words = 'preferences options',
  }),
  ['file.plugins'] = command('TomoriPlugins', {
    label = 'Plugins', lhs = '<leader>up', keys = 'Space u p', words = 'extensions packages',
  }),
  ['file.secrets'] = command('TomoriSecrets', {
    label = 'API Keys', lhs = '<leader>us', keys = 'Space u s', words = 'secrets credentials',
  }),
  ['file.quit'] = {
    label = 'Quit', keys = ':qa', words = 'exit close',
    run = function() vim.cmd.qall({ mods = { confirm = true } }) end,
  },

  ['edit.undo'] = {
    label = 'Undo', keys = 'u', resume = true,
    enabled = function(ctx)
      return editable(ctx) and vim.fn.undotree(ctx.buf).seq_cur > 0
    end,
    run = normal('u'),
  },
  ['edit.redo'] = {
    label = 'Redo', keys = 'Ctrl+R', resume = true,
    enabled = function(ctx)
      local tree = editable(ctx) and vim.fn.undotree(ctx.buf)
      return tree and tree.seq_cur < tree.seq_last
    end,
    run = normal('\18'),
  },
  ['edit.cut'] = {
    label = 'Cut', keys = '"+d', words = 'clipboard',
    enabled = function(ctx)
      return selection(ctx) and editable(ctx) and has_clipboard()
    end,
    run = normal('', '"+d'),
  },
  ['edit.copy'] = {
    label = 'Copy', keys = '"+y', words = 'clipboard yank',
    enabled = function(ctx)
      return selection(ctx) and has_clipboard()
    end,
    run = normal('', '"+y'),
  },
  ['edit.paste'] = {
    label = 'Paste', keys = '"+p', words = 'clipboard put', resume = true,
    enabled = function(ctx)
      return editable(ctx) and has_clipboard()
    end,
    run = paste,
  },
  ['edit.select_all'] = {
    label = 'Select All', keys = 'ggVG', enabled = has_file, run = normal('ggVG'),
  },
  ['edit.find'] = {
    label = 'Find in File…', keys = '/', words = 'search', enabled = has_file, run = start_typing('/'),
  },
  ['edit.replace'] = {
    label = 'Replace in File…', keys = ':%s', words = 'substitute', enabled = editable,
    run = start_typing(':%s///gc' .. ('<Left>'):rep(4)),
  },
  ['edit.comment'] = {
    label = 'Toggle Comment', lhs = 'gcc', keys = 'gcc',
    enabled = function(ctx)
      return editable(ctx) and vim.bo[ctx.buf].commentstring ~= '' and vim.fn.maparg('gcc', 'n') ~= ''
    end,
    run = function(ctx)
      focus(ctx)
      -- Commenting is itself a mapping, so remapping stays on.
      vim.cmd.normal(ctx.visual and 'gvgc' or 'gcc')
    end,
  },
  ['edit.rename'] = {
    label = 'Rename Symbol…', lhs = 'grn', keys = 'grn', words = 'refactor lsp',
    enabled = supports('textDocument/rename'),
    run = function(ctx)
      focus(ctx)
      vim.lsp.buf.rename()
    end,
  },
  ['edit.action'] = {
    label = 'Code Action…', lhs = 'gra', keys = 'gra', words = 'quick fix lsp',
    enabled = supports('textDocument/codeAction'),
    run = function(ctx)
      focus(ctx)
      vim.lsp.buf.code_action()
    end,
  },
  ['edit.format'] = command('TomoriFormat', {
    label = 'Format Python File', lhs = '<leader>cf', keys = 'Space c f', words = 'ruff document',
    enabled = function(ctx)
      return editable(ctx) and vim.bo[ctx.buf].filetype == 'python' and vim.fn.executable('ruff') == 1
    end,
    run = function(ctx)
      focus(ctx)
      vim.cmd.TomoriFormat()
    end,
  }),

  ['view.palette'] = {
    label = 'Command Palette…', lhs = '<F1>', keys = 'F1', menu_only = true,
    run = function() require('tomori.ui.actions').open() end,
  },
  ['view.home'] = command('TomoriHome', {
    label = 'Home', lhs = '<leader>uh', keys = 'Space u h', words = 'start welcome',
  }),
  ['view.explorer'] = command('TomoriExplorer', {
    label = 'Explorer', lhs = '<leader>e', keys = 'Space e', words = 'files sidebar tree',
  }),
  ['view.terminal'] = command('TomoriTerminal', {
    label = 'Terminal', lhs = '<leader>tt', keys = 'Space t t', words = 'shell panel console',
  }),
  ['view.git'] = command('TomoriGit', {
    label = 'Source Control', lhs = '<leader>gs', keys = 'Space g s', words = 'git changes diff stage branch',
  }),
  ['view.problems'] = command('TomoriProblems', {
    label = 'Problems', lhs = '<leader>xd', keys = 'Space x d', words = 'diagnostics errors warnings panel',
  }),
  ['view.agent'] = command('TomoriAgent', {
    label = 'choco-pi Agent', lhs = '<leader>aa', keys = 'Space a a', words = 'ai assistant chat',
    enabled = included('agent'),
  }),
  ['view.completion'] = command('TomoriCompletion', {
    label = 'AI Completion', lhs = '<leader>ai', keys = 'Space a i', words = 'suggestions',
    enabled = included('completion'),
  }),
  ['view.split_right'] = {
    label = 'Split Right', keys = 'Ctrl+W v', words = 'window vertical', enabled = has_file,
    run = function(ctx)
      focus(ctx)
      vim.cmd.vsplit()
    end,
  },
  ['view.split_down'] = {
    label = 'Split Down', keys = 'Ctrl+W s', words = 'window horizontal', enabled = has_file,
    run = function(ctx)
      focus(ctx)
      vim.cmd.split()
    end,
  },
  ['view.close_split'] = {
    label = 'Close Split', keys = 'Ctrl+W c', words = 'window',
    enabled = function(ctx)
      local files = 0
      for _, window in ipairs(api.nvim_tabpage_list_wins(0)) do
        if api.nvim_win_get_config(window).relative == '' and vim.bo[api.nvim_win_get_buf(window)].buftype == '' then
          files = files + 1
        end
      end
      return ctx.win ~= nil and files > 1
    end,
    run = function(ctx) api.nvim_win_close(ctx.win, false) end,
  },
  ['view.wrap'] = {
    label = 'Word Wrap', keys = ':set wrap!', words = 'toggle lines', resume = true, enabled = has_file,
    checked = function(ctx)
      return ctx.win ~= nil and vim.wo[ctx.win].wrap
    end,
    run = function(ctx)
      vim.wo[ctx.win][0].wrap = not vim.wo[ctx.win].wrap
    end,
  },

  ['go.back'] = {
    label = 'Back', keys = 'Ctrl+O', words = 'jump previous', enabled = can_jump(-1), run = normal('\15'),
  },
  ['go.forward'] = {
    label = 'Forward', keys = 'Ctrl+I', words = 'jump next', enabled = can_jump(1), run = normal('1\t'),
  },
  ['go.line'] = {
    label = 'Go to Line…', keys = ':123', words = 'number', enabled = has_file, run = go_to_line,
  },
  ['go.definition'] = {
    label = 'Go to Definition', keys = 'Ctrl+]', words = 'symbol lsp',
    enabled = supports('textDocument/definition'),
    run = function(ctx)
      focus(ctx)
      vim.lsp.buf.definition()
    end,
  },
  ['go.references'] = {
    label = 'Find References', lhs = 'grr', keys = 'grr', words = 'usages lsp',
    enabled = supports('textDocument/references'),
    run = function(ctx)
      focus(ctx)
      vim.lsp.buf.references()
    end,
  },
  ['go.symbol'] = {
    label = 'Go to Symbol…', lhs = 'gO', keys = 'gO', words = 'outline lsp',
    enabled = supports('textDocument/documentSymbol'),
    run = function(ctx)
      focus(ctx)
      vim.lsp.buf.document_symbol()
    end,
  },
  ['go.next_problem'] = {
    label = 'Next Problem', lhs = ']d', keys = ']d', words = 'diagnostic error',
    enabled = has_problems, run = to_problem(1),
  },
  ['go.previous_problem'] = {
    label = 'Previous Problem', lhs = '[d', keys = '[d', words = 'diagnostic error',
    enabled = has_problems, run = to_problem(-1),
  },
  ['go.next_file'] = {
    label = 'Next File', lhs = ']b', keys = ']b', words = 'buffer tab', enabled = several_files,
    run = neighbor('bnext'),
  },
  ['go.previous_file'] = {
    label = 'Previous File', lhs = '[b', keys = '[b', words = 'buffer tab', enabled = several_files,
    run = neighbor('bprevious'),
  },

  ['help.neovim'] = {
    label = 'Neovim Help', keys = ':help', words = 'manual documentation',
    run = function() vim.cmd.help() end,
  },
  ['help.tutor'] = {
    label = 'Interactive Tutorial', keys = ':Tutor', words = 'learn tutor',
    available = function()
      return vim.fn.exists(':Tutor') == 2
    end,
    run = function(ctx)
      focus_replaceable(ctx)
      vim.cmd.Tutor()
    end,
  },
  ['help.version'] = command('TomoriVersion', {
    label = 'Version Details', lhs = '<leader>uv', keys = 'Space u v', words = 'about update release',
  }),
}

M.sections = { 'File', 'Edit', 'View', 'Go', 'Help' }

-- '-' is a divider. A command may appear in several menus but once in the palette.
local menus = {
  File = {
    'file.new', 'file.open', '-', 'file.save', 'file.save_as', 'file.save_all', '-',
    'file.settings', 'file.plugins', 'file.secrets', '-', 'file.close', 'file.quit',
  },
  Edit = {
    'edit.undo', 'edit.redo', '-', 'edit.cut', 'edit.copy', 'edit.paste', 'edit.select_all', '-',
    'edit.find', 'edit.replace', '-', 'edit.comment', 'edit.format', 'edit.rename', 'edit.action',
  },
  View = {
    'view.palette', 'view.home', '-', 'view.explorer', 'view.git', 'view.terminal', 'view.problems', '-',
    'view.agent', 'view.completion', '-', 'view.split_right', 'view.split_down', 'view.close_split',
    '-', 'view.wrap',
  },
  Go = {
    'go.back', 'go.forward', '-', 'file.open', 'go.line', 'go.symbol', '-', 'go.definition', 'go.references', '-',
    'go.next_problem', 'go.previous_problem', '-', 'go.next_file', 'go.previous_file',
  },
  Help = { 'view.palette', '-', 'help.neovim', 'help.tutor', '-', 'help.version' },
}

---Resolve one entry for display. Returns nil when its command does not exist.
local function resolve(id, section, ctx)
  local entry = registry[id]
  if entry.available and not entry.available(ctx) then
    return nil
  end
  local shown = not entry.lhs or vim.fn.maparg(entry.lhs, 'n') ~= ''
  return {
    id = id,
    label = entry.label,
    section = section,
    keys = shown and entry.keys or '',
    text = entry.label .. ' ' .. section .. ' ' .. (entry.words or ''),
    enabled = not entry.enabled or entry.enabled(ctx) == true,
    checked = entry.checked ~= nil and entry.checked(ctx) == true,
  }
end

---Return the rows of a menu. Dividers are false and never lead, trail or repeat.
function M.menu(name, ctx)
  local rows, divider = {}, false
  for _, id in ipairs(menus[name]) do
    if id == '-' then
      divider = #rows > 0
    else
      local row = resolve(id, name, ctx)
      if row then
        if divider then
          rows[#rows + 1] = false
          divider = false
        end
        rows[#rows + 1] = row
      end
    end
  end
  return rows
end

---Return every command that can run now, in menu order.
function M.palette(ctx)
  local rows, seen = {}, {}
  for _, name in ipairs(M.sections) do
    for _, id in ipairs(menus[name]) do
      if id ~= '-' and not seen[id] and not registry[id].menu_only then
        seen[id] = true
        local row = resolve(id, name, ctx)
        if row and row.enabled then
          rows[#rows + 1] = row
        end
      end
    end
  end
  return rows
end

---Find the file window a command should act on when "origin" had focus.
function M.target(origin)
  local candidates = { origin, vim.fn.win_getid(vim.fn.winnr('#')) }
  vim.list_extend(candidates, api.nvim_tabpage_list_wins(0))
  for _, window in ipairs(candidates) do
    if window ~= 0
      and api.nvim_win_get_config(window).relative == ''
      and vim.bo[api.nvim_win_get_buf(window)].buftype == ''
    then
      return window
    end
  end
end

---Return to the mode in which the menu was opened, at the same place in the text.
function M.resume(ctx, append)
  if ctx.terminal then
    vim.cmd.startinsert()
  elseif ctx.insert then
    vim.cmd.startinsert({ bang = append })
  elseif ctx.visual then
    vim.cmd.normal({ args = { ctx.select and 'gv\7' or 'gv' }, bang = true })
  end
end

---Run a registered command. The file must still be where the user saw it.
function M.run(id, ctx)
  local entry = registry[id]
  if ctx.win and not (api.nvim_win_is_valid(ctx.win) and api.nvim_win_get_buf(ctx.win) == ctx.buf) then
    return warn('the file changed before the command could run')
  end
  if entry.enabled and not entry.enabled(ctx) then
    return warn(entry.label .. ' is not available here')
  end
  local tick = ctx.buf and api.nvim_buf_get_changedtick(ctx.buf)
  local ok, result = pcall(entry.run, ctx)
  if not ok then
    local text = tostring(result)
    if not text:find('Keyboard interrupt', 1, true) then
      warn(vim.fn.strtrans(vim.split(text:match('E%d+:.*') or text, '\n')[1]))
    end
  end
  if entry.resume and api.nvim_get_current_win() == ctx.origin and api.nvim_get_mode().mode == 'n' then
    local same = not ctx.buf or api.nvim_buf_is_valid(ctx.buf) and api.nvim_buf_get_changedtick(ctx.buf) == tick
    if same then
      M.resume(ctx, ctx.append)
    elseif ctx.insert and ctx.win == ctx.origin then
      M.resume(ctx, result == true)
    end
  end
end

return M
