-- Keep the provider and model together: IDs can appear under several accounts.
local M = {}
local api = vim.api
local mouse = require('tomori.ui.mouse')

function M.open(catalog, draft, choose)
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = 'wipe'
  vim.bo[buf].filetype = 'tomori-completion-models'
  local win, matches, filter

  local function layout()
    local width = math.max(1, math.min(84, vim.o.columns - 2))
    local height = 0
    for _, line in ipairs(api.nvim_buf_get_lines(buf, 0, 16, false)) do
      height = height + math.ceil(vim.fn.strdisplaywidth(line) / width)
    end
    height = math.max(1, math.min(height, 16, vim.o.lines - vim.o.cmdheight - 2))
    local config = {
      relative = 'editor', style = 'minimal', border = 'rounded', zindex = 65,
      width = width, height = height,
      row = math.max(0, math.floor((vim.o.lines - vim.o.cmdheight - height - 2) / 2)),
      col = math.max(0, math.floor((vim.o.columns - width - 2) / 2)),
      title = (' Completion models · %d/%d '):format(#matches, #catalog),
      footer = width >= 50 and ' / filter   Enter or click choose   q back ' or ' / filter  Enter choose  q back ',
    }
    if not win then
      win = api.nvim_open_win(buf, true, config)
      vim.wo[win][0].winhighlight = 'CursorLine:PmenuSel'
      vim.wo[win][0].cursorline = true
      vim.wo[win][0].wrap = true
    else
      api.nvim_win_set_config(win, config)
    end
  end

  local function show(query)
    local lines, selected = {}, 1
    matches, filter = {}, query
    local needle = query:lower()
    for _, item in ipairs(catalog) do
      local label = item.provider .. ' / ' .. item.model
      if label:lower():find(needle, 1, true) then
        matches[#matches + 1] = item
        lines[#lines + 1] = ' ' .. label .. (item.default and '  (default)' or '')
        if draft.provider == item.provider and draft.model == item.model then
          selected = #lines
        end
      end
    end
    if #lines == 0 then
      lines[1] = ' No matches. Press / to change or clear the filter.'
    end
    vim.bo[buf].modifiable = true
    api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.bo[buf].modifiable = false
    layout()
    api.nvim_win_set_cursor(win, { selected, 1 })
  end

  local function close()
    api.nvim_win_close(win, true)
  end

  local function select_model()
    local item = matches[api.nvim_win_get_cursor(win)[1]]
    if item then
      close()
      choose(item)
    end
  end

  local function map(key, callback)
    vim.keymap.set('n', key, callback, { buffer = buf, nowait = true, silent = true })
  end
  map('q', close)
  map('<Esc>', close)
  map('<CR>', select_model)
  map('/', function()
    vim.ui.input({ prompt = 'Filter models: ', default = filter }, function(query)
      if query and api.nvim_buf_is_valid(buf) then
        show(vim.trim(query))
      end
    end)
  end)
  mouse.attach(buf, {
    hit = function(line)
      if matches[line] then
        return { id = line }
      end
    end,
    press = function(target)
      api.nvim_win_set_cursor(win, { target.id, 1 })
      return select_model
    end,
    wheel = function(step)
      local row = api.nvim_win_get_cursor(win)[1]
      api.nvim_win_set_cursor(win, { math.max(1, math.min(#matches, row + step)), 1 })
    end,
  })
  show('')
  api.nvim_create_autocmd('VimResized', { buffer = buf, callback = layout })
  api.nvim_create_autocmd('WinLeave', {
    buffer = buf,
    callback = vim.schedule_wrap(function()
      if api.nvim_win_is_valid(win) and api.nvim_get_current_win() ~= win then
        close()
      end
    end),
  })
end

return M
