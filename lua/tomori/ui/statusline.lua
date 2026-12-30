local M = {}

local modes = {
  n = { 'NORMAL', 'TomoriMode' },
  i = { 'INSERT', 'TomoriModeInsert' },
  v = { 'VISUAL', 'TomoriModeVisual' },
  V = { 'V-LINE', 'TomoriModeVisual' },
  ['\22'] = { 'V-BLOCK', 'TomoriModeVisual' },
  s = { 'SELECT', 'TomoriModeVisual' },
  S = { 'S-LINE', 'TomoriModeVisual' },
  ['\19'] = { 'S-BLOCK', 'TomoriModeVisual' },
  R = { 'REPLACE', 'TomoriModeOther' },
  c = { 'COMMAND', 'TomoriModeOther' },
  t = { 'TERMINAL', 'TomoriModeInsert' },
}
local OTHER = { 'OTHER', 'TomoriModeOther' }

-- Names for windows that do not show a file.
local surfaces = { terminal = 'Terminal', help = 'Help', quickfix = 'Quickfix' }
local panels = { ['tomori-home'] = 'Home', ['tomori-explorer'] = 'Explorer' }

local line_endings = { unix = 'LF', dos = 'CRLF', mac = 'CR' }
local MIN_PATH = 16

local function escape(text)
  return (text:gsub('%%', '%%%%'))
end

local function region(name, text)
  return require('tomori.ui.chrome').region(name, text)
end

---Make a segment from plain text. Rank decides which segments give way first.
local function segment(text, rank, action, group)
  local drawn = '%#' .. (group or 'TomoriStatusMuted') .. '# ' .. escape(text) .. ' '
  return {
    text = action and region(action, drawn) or drawn,
    width = vim.api.nvim_strwidth(text) + 2,
    rank = rank,
  }
end

local totals

function M.invalidate()
  totals = nil
end

---Count the problems of all open files, which is what the problems panel lists.
local function diagnostics()
  if not totals then
    local counts = vim.diagnostic.count()
    local severity = vim.diagnostic.severity
    totals = { counts[severity.ERROR] or 0, counts[severity.WARN] or 0 }
  end
  local errors, warnings = 'E' .. totals[1], 'W' .. totals[2]
  local text = ('%%#%s# %s %%#%s#%s '):format(
    totals[1] > 0 and 'TomoriStatusError' or 'TomoriStatusMuted',
    errors,
    totals[2] > 0 and 'TomoriStatusWarn' or 'TomoriStatusMuted',
    warnings
  )
  return { text = region('problems', text), width = #errors + #warnings + 3, rank = 2 }
end

---The completion module publishes its state here, so drawing never loads it.
local function ai_status()
  local status = vim.g.tomori_ai_status
  if type(status) ~= 'string' or status == '' then
    return nil
  end
  -- A long status is cut to a useful prefix, so it is not dropped as a whole.
  local columns = vim.o.columns
  local limit = columns >= 96 and 32 or columns >= 80 and 16 or 12
  local text = vim.fn.strcharpart(vim.fn.strtrans(status), 0, limit)
  while vim.api.nvim_strwidth(text) > limit do
    text = vim.fn.strcharpart(text, 0, vim.fn.strchars(text) - 1)
  end
  return segment(text, 4, 'completion')
end

local function file_segments(buf)
  local bo = vim.bo[buf]
  local result = { ai_status() }
  for _, client in ipairs(vim.lsp.get_clients({ bufnr = buf })) do
    result[#result + 1] = segment(vim.fn.strtrans(client.name), 6)
  end
  local indent = bo.shiftwidth > 0 and bo.shiftwidth or bo.tabstop
  -- The native %l item reports line 0 in an empty buffer. The column is drawn by
  -- Neovim, so its width is an estimate.
  local line = ('Ln %d, Col '):format(vim.fn.line('.'))
  vim.list_extend(result, {
    { text = '%#StatusLine# ' .. line .. '%v ', width = #line + 5, rank = 1.5 },
    segment((bo.expandtab and 'Spaces: ' or 'Tab Size: ') .. indent, 5, 'settings'),
    segment((bo.fileencoding ~= '' and bo.fileencoding or vim.o.encoding):upper(), 7),
    segment(line_endings[bo.fileformat], 8),
    segment(bo.filetype ~= '' and vim.fn.strtrans(bo.filetype) or 'plain text', 3),
  })
  return result
end

---Remove the least important segments until the rest fits.
local function fit(segments, room)
  local used = 0
  for _, item in ipairs(segments) do
    used = used + item.width
  end
  while used > room do
    local victim
    for index, item in ipairs(segments) do
      if item.rank > 1 and (not victim or item.rank >= segments[victim].rank) then
        victim = index
      end
    end
    if not victim then
      break
    end
    used = used - table.remove(segments, victim).width
  end
  return used
end

local function join(segments)
  return table.concat(vim.tbl_map(function(item)
    return item.text
  end, segments))
end

function M.render()
  local buf = vim.api.nvim_get_current_buf()
  local bo = vim.bo[buf]
  local shorten = require('tomori.ui.tabline').shorten
  local mode = modes[vim.api.nvim_get_mode().mode:sub(1, 1)] or OTHER
  local project = shorten(vim.fs.basename(vim.uv.cwd() or ''), 24)
  local is_file = bo.buftype == ''
  local hangul = bo.iminsert == 1 and bo.keymap == 'korean'

  local total = vim.o.columns
  local left = {
    segment(mode[1] .. (hangul and ' 한' or ''), 1, nil, mode[2]),
    segment(project, 5, 'explorer', 'StatusLine'),
    diagnostics(),
  }
  local right = is_file and file_segments(buf) or { ai_status() }

  -- Both sides share one ranking, so the most useful facts survive on any width.
  local all = vim.list_extend(vim.list_extend({}, left), right)
  local used = fit(all, total - (total >= 80 and MIN_PATH or 0))
  local kept = {}
  for _, item in ipairs(all) do
    kept[item] = true
  end
  local function visible(item)
    return kept[item]
  end
  left, right = vim.tbl_filter(visible, left), vim.tbl_filter(visible, right)

  local detail = surfaces[bo.buftype] or panels[bo.filetype] or ''
  local marks = ''
  if is_file then
    local name = vim.api.nvim_buf_get_name(buf)
    detail = name == '' and 'Untitled' or vim.fn.fnamemodify(name, ':~:.')
    if bo.readonly or not bo.modifiable then
      marks = ' Read-only'
    end
    if bo.modified then
      marks = marks .. ' ●'
    end
  end
  local room = total - used - vim.api.nvim_strwidth(marks) - 2
  local path = room >= 6 and '%#TomoriStatusMuted# ' .. escape(shorten(detail, room)) or ''
  if marks ~= '' and room >= 0 then
    path = path .. '%#TomoriStatusWarn#' .. marks
  end
  return join(left) .. path .. '%#StatusLine#%<%=' .. join(right)
end

return M
