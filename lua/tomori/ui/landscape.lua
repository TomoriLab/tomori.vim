-- The coast at sunset. Two square pixels share a screen cell through half blocks.
local M = {}
local floor = math.floor

function M.mix(from, to, amount)
  local result = 0
  for shift = 16, 0, -8 do
    local a, b = bit.band(bit.rshift(from, shift), 255), bit.band(bit.rshift(to, shift), 255)
    result = result * 256 + floor(a + (b - a) * amount + 0.5)
  end
  return result
end

-- MyGO!!!!! in two sizes. The lowercase y drops below the baseline.
local LARGE = {
  { '##....##', '###..###', '########', '##.##.##', '##....##', '##....##', '##....##', '##....##' },
  { '......', '......', '##..##', '##..##', '##..##', '##..##', '.#####', '....##', '##..##', '.####.' },
  { '..#####', '.######', '##.....', '##.....', '##..###', '##...##', '.######', '..####.' },
  { '..####..', '.######.', '##....##', '##....##', '##....##', '##....##', '.######.', '..####..' },
  { '##', '##', '##', '##', '##', '..', '##', '##' },
}
local SMALL = {
  { '#...#', '##.##', '#.#.#', '#...#', '#...#' },
  { '...', '#.#', '#.#', '.##', '..#', '##.' },
  { '.###', '#...', '#.##', '#..#', '.##.' },
  { '.##.', '#..#', '#..#', '#..#', '.##.' },
  { '#', '#', '#', '.', '#' },
}

local function logo(pixels, width, height)
  local large = width >= 62 and height >= 22
  local glyphs = large and LARGE or SMALL
  local top = math.max(1, floor(height * 0.31 - #glyphs[1] / 2))
  local left = floor((width - (large and 53 or 29)) / 2)
  for index = 1, 9 do
    local glyph = glyphs[math.min(index, 5)]
    for y, row in ipairs(glyph) do
      local slant = large and floor((10 - y) / 4) or 0
      local ink = index <= 4 and 0xf5fdff or 0x83f5ff
      for x = 1, #row do
        if row:sub(x, x) == '#' then
          pixels[top + y][left + x + slant] = ink
        end
      end
    end
    left = left + #glyph[1] + (large and index <= 4 and 2 or 1)
  end
end

-- Horizontal runs form banks of clouds. Each entry is a left edge, a height and a length
-- relative to the sky. The lit edges turn pink closer to the horizon.
local CLOUDS = {
  { 0.00, 0.17, 0.06 }, { 0.00, 0.22, 0.10 }, { 0.04, 0.26, 0.12 },
  { 0.00, 0.30, 0.13 }, { 0.15, 0.30, 0.04 }, { 0.05, 0.34, 0.06 },
  { 0.93, 0.22, 0.07 }, { 0.88, 0.26, 0.12 }, { 0.84, 0.30, 0.14 }, { 0.81, 0.34, 0.19 },
  { 0.91, 0.38, 0.09 }, { 0.02, 0.65, 0.10 }, { 0.08, 0.69, 0.14 }, { 0.00, 0.73, 0.30 },
  { 0.33, 0.73, 0.06 }, { 0.50, 0.77, 0.13 }, { 0.59, 0.73, 0.09 },
  { 0.82, 0.65, 0.06 }, { 0.87, 0.69, 0.13 }, { 0.83, 0.73, 0.17 }, { 0.95, 0.77, 0.05 },
}

local function sky(t)
  if t < 0.5 then
    return M.mix(0x092369, 0x126ccd, t * 2)
  elseif t < 0.72 then
    return M.mix(0x126ccd, 0x53c5ed, (t - 0.5) / 0.22)
  elseif t < 0.90 then
    return M.mix(0x53c5ed, 0xff9f9b, (t - 0.72) / 0.18)
  end
  return M.mix(0xff9f9b, 0xffdf9b, (t - 0.90) / 0.10)
end

local function coast(width, height)
  local horizon = floor(height * 0.76)
  local sun, radius = floor(width * 0.75), math.max(1, floor(height * 0.10))
  local pixels = {}
  for y = 1, height do
    local sea = y > horizon
    local color = sea and M.mix(0x378ac1, 0x102259, (y - horizon) / (height - horizon)) or sky(y / horizon)
    local row = {}
    for x = 1, width do
      local distance = math.abs(x - sun)
      if sea then
        -- Broken ribbons of reflected sunlight between the waves.
        local wave = (floor(x / 3) * 7 + y * 11) % 17
        if distance <= radius + (y * 3) % 5 and (x + 2 * y) % 7 < 5 then
          row[x] = y % 2 == 0 and 0xffedb2 or 0xff9d87
        else
          row[x] = wave < 3 and 0x68cce2 or color
        end
      elseif y >= horizon - 2 * radius and distance < 4 * radius then
        local d = math.sqrt(distance ^ 2 + (y - horizon + radius - 1) ^ 2) / radius
        row[x] = d <= 1 and 0xfff7cf or M.mix(color, 0xffb173, math.max(0, (3 - d) / 3))
      else
        row[x] = color
      end
    end
    pixels[y] = row
  end
  for _, cloud in ipairs(CLOUDS) do
    local row = pixels[math.ceil(cloud[2] * horizon)]
    local color = cloud[2] < 0.5 and 0x4699ed or 0xffc1b7
    for x = floor(cloud[1] * width) + 1, floor((cloud[1] + cloud[3]) * width) do
      row[x] = M.mix(row[x], color, 0.65)
    end
  end
  -- A headland on the far side of the bay.
  for x = floor(width * 0.79), width do
    local hill = floor((x / width - 0.79) * height * 0.5 + math.sin(x * 0.55))
    for y = horizon - hill, horizon do
      pixels[y][x] = 0x464b85
    end
  end
  return pixels
end

local function railway(pixels, width, height)
  local ink = 0x081737
  local track = height - math.max(1, floor(height * 0.08))
  local windows = height >= 24 and 2 or 1
  local roof = track - windows - 2
  local nose = floor(width * 0.52)
  local pole = math.max(3, floor(width * 0.1))
  for x = 1, width do
    pixels[track][x] = ink
    if (x + 5) % 16 < 2 then
      for y = track + 1, height do
        pixels[y][x] = ink
      end
    end
    if x <= nose then
      -- A pair of cars, separated by a one-pixel coupler.
      local offset = (nose - x) % 23
      pixels[track - 1][x] = offset == 22 and ink or 0x395a89
      if offset < 22 then
        pixels[roof][x] = offset == 0 and 0x557699 or ink
        for y = roof + 1, track - 2 do
          local lit = offset >= 1 and offset <= 20 and offset % 4 ~= 0
          pixels[y][x] = lit and (y == roof + 1 and 0xffda92 or 0xfb975d) or ink
        end
      end
    end
  end
  if height >= 16 then
    -- The contact wire runs over the train. The return cable sags between poles.
    local wire = roof - 2
    for x = 1, width do
      local t = (x - pole) / (width - 2 * pole)
      local sag = floor(4 * t * (1 - t) * height * 0.12)
      if x <= nose + 2 then
        pixels[wire][x] = 0x28385e
      end
      if height >= 26 then
        pixels[floor(height * 0.47) + sag][x] = 0x25345a
      end
    end
    -- Pantograph above the cab.
    pixels[wire + 1][nose - 5] = ink
    pixels[wire + 1][nose - 3] = ink
    for _, x in ipairs({ pole, width - pole }) do
      local top = floor(height * 0.34)
      for y = top, track do
        pixels[y][x] = ink
      end
      for dx = -2, 2 do
        pixels[top + 1][x + dx] = ink
      end
    end
  end
end

---Colors of the picture as rows of square pixels; nil is transparent.
---@param width integer Pixels and cells in a row.
---@param rows integer Screen rows, each of them two pixels high.
---@return table<integer, integer?>[]
function M.pixels(width, rows)
  local height = rows * 2
  local pixels = coast(width, height)
  railway(pixels, width, height)
  logo(pixels, width, height)

  for _, y in ipairs({ 1, height }) do
    pixels[y][1], pixels[y][2], pixels[y][width - 1], pixels[y][width] = nil, nil, nil, nil
  end
  for _, y in ipairs({ 2, height - 1 }) do
    pixels[y][1], pixels[y][width] = nil, nil
  end
  return pixels
end

return M
