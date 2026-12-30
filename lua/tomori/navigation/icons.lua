-- File type marks for the explorer and quick open. The shape tells the kind of
-- file and the color its language. Only the name is examined, never the file, and
-- every glyph is one cell wide in ordinary terminal fonts.
local M = {}

-- Foreground only, so that a mark keeps the background of a selected row.
local COLORS = {
  TomoriIconCyan = { fg = '#74c9ff', ctermfg = 117 },
  TomoriIconBlue = { fg = '#6fa3f0', ctermfg = 75 },
  TomoriIconGreen = { fg = '#82d5bb', ctermfg = 115 },
  TomoriIconAmber = { fg = '#ffb183', ctermfg = 216 },
  TomoriIconRed = { fg = '#fc8697', ctermfg = 210 },
  TomoriIconLavender = { fg = '#c6a6fc', ctermfg = 183 },
  TomoriIconPlain = { fg = '#91a4bd', ctermfg = 109 },
  TomoriIconFaint = { fg = '#7488a3', ctermfg = 103 },
}

-- Each entry is a glyph, a color and the extensions or lower-case names it covers.
local EXTENSIONS = {
  { '◆', 'Blue', 'lua c h ts tsx mts cts' },
  { '◆', 'Cyan', 'go cpp cc cxx hpp hh dart sql zig' },
  { '◆', 'Amber', 'rs java js jsx mjs cjs swift scala' },
  { '◆', 'Green', 'py pyi vim vue ex exs' },
  { '◆', 'Red', 'rb erl' },
  { '◆', 'Lavender', 'kt kts cs php hs ml r jl' },
  { '$', 'Green', 'sh bash zsh fish ps1 bat' },
  { '◇', 'Amber', 'html htm xml svg' },
  { '◇', 'Lavender', 'css scss sass less' },
  { '≡', 'Amber', 'json jsonc json5' },
  { '≡', 'Lavender', 'yaml yml toml ini conf cfg env properties' },
  { '≡', 'Green', 'csv tsv' },
  { '≡', 'Plain', 'lock log' },
  { '¶', 'Cyan', 'md markdown mdx rst adoc tex' },
  { '¶', 'Plain', 'txt text pdf' },
  { '▣', 'Green', 'png jpg jpeg gif webp bmp ico avif' },
  { '▤', 'Plain', 'zip tar gz xz zst bz2 7z' },
}
local NAMES = {
  { '¶', 'Amber', 'license licence copying notice' },
  { '¶', 'Cyan', 'readme changelog' },
  { '$', 'Amber', 'makefile gnumakefile justfile cmakelists.txt' },
  { '≡', 'Cyan', 'dockerfile containerfile' },
  { '≡', 'Plain', '.gitignore .gitattributes .gitmodules .editorconfig .dockerignore' },
}

local function index(groups)
  local result = {}
  for _, group in ipairs(groups) do
    local mark = { group[1], 'TomoriIcon' .. group[2] }
    for key in group[3]:gmatch('%S+') do
      result[key] = mark
    end
  end
  return result
end

local by_extension, by_name = index(EXTENSIONS), index(NAMES)
local UNKNOWN = { '•', 'TomoriIconFaint' }

---Return the glyph and highlight group of a file name without its directory.
function M.file(name)
  name = name:lower()
  local extension = name:match('%.([^.]+)$')
  local mark = by_name[name] or extension and by_extension[extension] or UNKNOWN
  return mark[1], mark[2]
end

---Define the colors. A colorscheme that sets these groups takes precedence.
function M.define_highlights()
  for name, color in pairs(COLORS) do
    vim.api.nvim_set_hl(0, name, vim.tbl_extend('force', { default = true }, color))
  end
end

return M
