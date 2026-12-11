-- color.lua -- light_v2 intent (brightness %, CIE 1931 xy, color mode) -> emitter drive levels.
--
-- Pure Lua so every step is unit-testable off the controller. C4:ColorXYtoRGB exists (OS 3.3.0+)
-- but doing the math here means the harness exercises exactly the code the controller runs.
--
-- All outputs are 0..1 fractions keyed by role; fixture.lua scales them to DMX.

local U = require "util"

local C = {}

-- Emitters that count as "white" for the White LED Only priority (mirrors layouts.WHITE_EMITTERS).
local L_WHITE = { white = true, warm_white = true, cool_white = true }

C.MODE_FULL = 0
C.MODE_CCT = 1

-- xy -> LINEAR sRGB (D65), normalised so the largest component is 1. LED emitters are driven
-- linearly, so no sRGB transfer curve is applied: the ratio between channels is what sets hue.
function C.xy_to_rgb(x, y)
  if not x or not y or y <= 0 then return 1, 1, 1 end
  local Y = 1
  local X = x * Y / y
  local Z = (1 - x - y) * Y / y
  local r =  3.2406 * X - 1.5372 * Y - 0.4986 * Z
  local g = -0.9689 * X + 1.8758 * Y + 0.0415 * Z
  local b =  0.0557 * X - 0.2040 * Y + 1.0570 * Z
  r, g, b = math.max(r, 0), math.max(g, 0), math.max(b, 0)
  local m = math.max(r, g, b)
  if m <= 0 then return 0, 0, 0 end
  return r / m, g / m, b / m
end

-- Kelvin -> xy on the Planckian locus (Kim et al. cubic approximation, 1667-25000 K).
function C.kelvin_to_xy(k)
  k = U.clamp(k, 1667, 25000)
  local x
  if k <= 4000 then
    x = -0.2661239e9 / (k ^ 3) - 0.2343589e6 / (k ^ 2) + 0.8776956e3 / k + 0.179910
  else
    x = -3.0258469e9 / (k ^ 3) + 2.1070379e6 / (k ^ 2) + 0.2226347e3 / k + 0.240390
  end
  local y
  if k <= 2222 then
    y = -1.1063814 * x ^ 3 - 1.34811020 * x ^ 2 + 2.18555832 * x - 0.20219683
  elseif k <= 4000 then
    y = -0.9549476 * x ^ 3 - 1.37418593 * x ^ 2 + 2.09137015 * x - 0.16748867
  else
    y = 3.0817580 * x ^ 3 - 5.87338670 * x ^ 2 + 3.75112997 * x - 0.37001483
  end
  return x, y
end

-- xy -> Kelvin (McCamy). Good to a few tens of K near the locus, which is all CCT mode sends.
function C.xy_to_kelvin(x, y)
  local n = (x - 0.3320) / (0.1858 - y)
  return 449 * n ^ 3 + 3525 * n ^ 2 + 6823.3 * n + 5520.33
end

---------------------------------------------------------------------------------------------
-- Colour spaces for the Extended Range type: xy -> linear RGB in a chosen gamut, so hue and
-- saturation can be expressed relative to sRGB (what Control4's own HSIC mode does) or to a wider
-- gamut (Rec. 2020, or a fixture's own primaries). White point D65 throughout.
---------------------------------------------------------------------------------------------
C.D65 = { 0.3127, 0.3290 }
C.SPACES = {
  srgb    = { 0.640, 0.330, 0.300, 0.600, 0.150, 0.060 },
  rec2020 = { 0.708, 0.292, 0.170, 0.797, 0.131, 0.046 },
}

local function xyz(x, y) return x / y, 1, (1 - x - y) / y end

local function inverse3(m)
  local a, b, c = m[1][1], m[1][2], m[1][3]
  local d, e, f = m[2][1], m[2][2], m[2][3]
  local g, h, i = m[3][1], m[3][2], m[3][3]
  local A, B, Cc = e * i - f * h, -(d * i - f * g), d * h - e * g
  local det = a * A + b * B + c * Cc
  if math.abs(det) < 1e-12 then return nil end
  return {
    { A / det, -(b * i - c * h) / det, (b * f - c * e) / det },
    { B / det, (a * i - c * g) / det, -(a * f - c * d) / det },
    { Cc / det, -(a * h - b * g) / det, (a * e - b * d) / det },
  }
end

-- XYZ -> linear RGB matrix for primaries {rx, ry, gx, gy, bx, by}, D65 white. nil if degenerate.
function C.space_matrix(p)
  local R, G, B = { xyz(p[1], p[2]) }, { xyz(p[3], p[4]) }, { xyz(p[5], p[6]) }
  local m = { { R[1], G[1], B[1] }, { R[2], G[2], B[2] }, { R[3], G[3], B[3] } }
  local inv = inverse3(m)
  if not inv then return nil end
  local Wx, Wy, Wz = xyz(C.D65[1], C.D65[2])
  local S = {}
  for k = 1, 3 do S[k] = inv[k][1] * Wx + inv[k][2] * Wy + inv[k][3] * Wz end
  local M = {}
  for r = 1, 3 do M[r] = { m[r][1] * S[1], m[r][2] * S[2], m[r][3] * S[3] } end
  return inverse3(M)
end

-- Parse "rx,ry,gx,gy,bx,by"; nil, reason when unusable.
function C.parse_primaries(text)
  local v = {}
  for n in tostring(text or ""):gmatch("[^,%s]+") do v[#v + 1] = tonumber(n) end
  if #v ~= 6 then return nil, "Custom Primaries needs six numbers: red x,y, green x,y, blue x,y" end
  for _, n in ipairs(v) do
    if not n or n <= 0 or n >= 1 then return nil, "Custom Primaries values must be CIE x/y between 0 and 1" end
  end
  if not C.space_matrix(v) then return nil, "Custom Primaries do not form a triangle" end
  return v
end

local function srgb_encode(c)
  if c <= 0.0031308 then return 12.92 * c end
  return 1.055 * c ^ (1 / 2.4) - 0.055
end

-- xy -> hue (0..360) and saturation (0..1) in the given colour space, the usual HSV definition on
-- transfer-encoded RGB (what apps and Control4's conversions mean by hue/saturation). Colours
-- outside the space are clipped to its edge, i.e. full saturation at that hue.
function C.xy_to_hs(x, y, primaries)
  local M = C.space_matrix(primaries or C.SPACES.srgb)
  if not M or not x or not y or y <= 0 then return 0, 0 end
  local X, Y, Z = xyz(x, y)
  local rgb = {}
  for k = 1, 3 do rgb[k] = math.max(0, M[k][1] * X + M[k][2] * Y + M[k][3] * Z) end
  local m = math.max(rgb[1], rgb[2], rgb[3])
  if m <= 0 then return 0, 0 end
  local r, g, b = srgb_encode(rgb[1] / m), srgb_encode(rgb[2] / m), srgb_encode(rgb[3] / m)
  local mx, mn = math.max(r, g, b), math.min(r, g, b)
  local d = mx - mn
  local sat = mx > 0 and d / mx or 0
  if d <= 1e-9 then return 0, 0 end
  local h
  if mx == r then h = ((g - b) / d) % 6
  elseif mx == g then h = (b - r) / d + 2
  else h = (r - g) / d + 4 end
  return (h * 60) % 360, U.clamp(sat, 0, 1)
end

---------------------------------------------------------------------------------------------
-- Control4's own colour conversions (Dave, 2026-11-22: "emulate exactly how C4's DMX light
-- works"). Control4's DMX Light converts with Director's C4:ColorXYtoRGB / ColorXYtoHSV /
-- ColorHSVtoRGB / ColorXYtoCCT / ColorCCTtoXY (OS 3.3.0+). On the controller we call THOSE, so
-- the numbers are Control4's own; off the controller (tests) the equivalents below stand in:
-- sRGB with its transfer curve, 0-255, normalised to the brightest channel.
---------------------------------------------------------------------------------------------
local function c4fn(name)
  local ok, f = pcall(function() return C4 and C4[name] end)
  if ok and type(f) == "function" then return f end
end

local function srgb_encode_(c)
  if c <= 0.0031308 then return 12.92 * c end
  return 1.055 * c ^ (1 / 2.4) - 0.055
end

-- xy -> r, g, b on 0..255 (encoded sRGB, brightest channel 255), as C4:ColorXYtoRGB.
function C.c4_xy_to_rgb(x, y)
  local f = c4fn("ColorXYtoRGB")
  if f then
    local ok, r, g, b = pcall(f, C4, x, y)
    if ok and r and g and b then return tonumber(r), tonumber(g), tonumber(b) end
  end
  local lr, lg, lb = C.xy_to_rgb(x, y)
  local r, g, b = srgb_encode_(lr), srgb_encode_(lg), srgb_encode_(lb)
  local m = math.max(r, g, b)
  if m <= 0 then return 0, 0, 0 end
  return 255 * r / m, 255 * g / m, 255 * b / m
end

-- xy -> hue 0..360, saturation 0..100, as C4:ColorXYtoHSV.
function C.c4_xy_to_hsv(x, y)
  local f = c4fn("ColorXYtoHSV")
  if f then
    local ok, h, sat = pcall(f, C4, x, y)
    if ok and h and sat then return tonumber(h), tonumber(sat) end
  end
  local r, g, b = C.c4_xy_to_rgb(x, y)
  local mx, mn = math.max(r, g, b), math.min(r, g, b)
  local d = mx - mn
  if mx <= 0 or d <= 1e-9 then return 0, 0 end
  local h
  if mx == r then h = ((g - b) / d) % 6
  elseif mx == g then h = (b - r) / d + 2
  else h = (r - g) / d + 4 end
  return (h * 60) % 360, 100 * d / mx
end

-- Hue at full saturation and value -> 0..255 RGB, as C4:ColorHSVtoRGB(h, 100, 100).
function C.c4_hue_to_rgb(h)
  local f = c4fn("ColorHSVtoRGB")
  if f then
    local ok, r, g, b = pcall(f, C4, h, 100, 100)
    if ok and r and g and b then return tonumber(r), tonumber(g), tonumber(b) end
  end
  local hp = (h % 360) / 60
  local xv = 255 * (1 - math.abs(hp % 2 - 1))
  if hp < 1 then return 255, xv, 0 elseif hp < 2 then return xv, 255, 0
  elseif hp < 3 then return 0, 255, xv elseif hp < 4 then return 0, xv, 255
  elseif hp < 5 then return xv, 0, 255 end
  return 255, 0, xv
end

function C.c4_xy_to_cct(x, y)
  local f = c4fn("ColorXYtoCCT")
  if f then
    local ok, k = pcall(f, C4, x, y)
    if ok and tonumber(k) then return tonumber(k) end
  end
  return C.xy_to_kelvin(x, y)
end

function C.c4_cct_to_xy(k)
  local f = c4fn("ColorCCTtoXY")
  if f then
    local ok, x, y = pcall(f, C4, k)
    if ok and tonumber(x) and tonumber(y) then return tonumber(x), tonumber(y) end
  end
  return C.kelvin_to_xy(k)
end

-- Control4's ColorXYtoRGBW: W = 255 x (1 - saturation), R/G/B = the hue at full saturation x
-- saturation, everything scaled so the brightest is 255, then W x the White Mixing Ratio.
-- Returns 0..1 fractions.
function C.c4_xy_to_rgbw(x, y, wmr)
  local hue, sat = C.c4_xy_to_hsv(x, y)
  local r, g, b = C.c4_hue_to_rgb(hue)
  sat = sat / 100
  local w = 255 * (1 - sat)
  r, g, b = r * sat, g * sat, b * sat
  local m = math.max(r, g, b, w)
  if m <= 0 then return 0, 0, 0, 0 end
  return r / m, g / m, b / m, w / m * U.clamp(wmr or 1, 0, 1)
end

-- Control4's ColorCCTtoMaxChannels: linear in Kelvin either side of the range's middle; the
-- nearer white runs full. Returns cold, warm (0..1).
function C.c4_cct_to_cold_warm(k, kmin, kmax)
  local mid = (kmax + kmin) / 2
  if k <= mid then return U.clamp((k - kmin) / (mid - kmin), 0, 1), 1 end
  return 1, U.clamp((k - kmax) / (mid - kmax), 0, 1)
end

---------------------------------------------------------------------------------------------
-- Measured-emitter calibration (Dave, 2026-12-11). The dealer meters each emitter ALONE at full
-- (x, y and lux, any meter that reads CIE 1931 xy: Litt Duo, Sekonic C-800/C-7000...) and types
-- the readings in. The mix is then solved from those measurements in linear light, so the xy the
-- Color agent / picker asks for is the xy the fixture produces, whatever its W LED's temperature.
-- Assumes the fixture's DMX-to-light response is linear (most LED drivers are; if not, the
-- Dimming Curve is not the fix, a per-channel curve would be).
---------------------------------------------------------------------------------------------

-- "x, y, lux" -> { x, y, Y }; nil, reason when unusable.
function C.parse_emitter(text, lux_optional)
  local v = {}
  for n in tostring(text or ""):gmatch("[^,%s]+") do v[#v + 1] = tonumber(n) end
  if lux_optional and #v == 2 then v[3] = 1 end
  if #v ~= 3 or not v[1] or not v[2] or not v[3] then
    return nil, lux_optional and "needs x, y (lux optional)" or "needs three numbers: x, y, lux"
  end
  if v[1] <= 0 or v[1] >= 1 or v[2] <= 0 or v[2] >= 1 or v[1] + v[2] >= 1 then
    return nil, "x and y must be CIE 1931 chromaticity (between 0 and 1)"
  end
  if v[3] <= 0 then return nil, "lux must be above 0" end
  return { x = v[1], y = v[2], Y = v[3] }
end

local function emitter_xyz(e)
  return e.x / e.y * e.Y, e.Y, (1 - e.x - e.y) / e.y * e.Y
end

---------------------------------------------------------------------------------------------
-- A small linear-programming solver (two-phase simplex, Bland's rule). The emitter mixes below
-- are tiny LPs (at most ~12 emitters, a handful of rows), so a dense tableau is plenty.
-- minimise c.x  subject to  A x = b, x >= 0.  Returns x, value; or nil, "infeasible"/"unbounded".
---------------------------------------------------------------------------------------------
local EPS = 1e-10

local function simplex(T, m, rhs, basis, ncols)
  -- T: (m+1) rows; row m+1 is the objective (reduced costs); columns 1..ncols may enter; `rhs`
  -- is the right-hand-side column.
  for _ = 1, 500 do
    local enter
    for j = 1, ncols do
      if T[m + 1][j] < -EPS then enter = j break end            -- Bland: lowest index
    end
    if not enter then return true end
    local leave, best
    for i = 1, m do
      if T[i][enter] > EPS then
        local r = T[i][rhs] / T[i][enter]
        if not best or r < best - EPS or (math.abs(r - best) <= EPS and basis[i] < basis[leave]) then
          best, leave = r, i
        end
      end
    end
    if not leave then return false, "unbounded" end
    local piv = T[leave][enter]
    for j = 1, rhs do T[leave][j] = T[leave][j] / piv end
    for i = 1, m + 1 do
      if i ~= leave and math.abs(T[i][enter]) > 0 then
        local f = T[i][enter]
        for j = 1, rhs do T[i][j] = T[i][j] - f * T[leave][j] end
      end
    end
    basis[leave] = enter
  end
  return false, "iterations"
end

function C.lp_min(c, A, b)
  local m, n = #A, math.max(#c, #(A[1] or {}))
  local T, basis = {}, {}
  for i = 1, m do
    local sign = b[i] < 0 and -1 or 1
    T[i] = {}
    for j = 1, n do T[i][j] = sign * (A[i][j] or 0) end
    for k = 1, m do T[i][n + k] = (k == i) and 1 or 0 end
    T[i][n + m + 1] = sign * b[i]
    basis[i] = n + i
  end
  -- Phase 1: minimise the artificials.
  local obj = {}
  for j = 1, n + m + 1 do obj[j] = 0 end
  for i = 1, m do for j = 1, n + m + 1 do if j <= n or j == n + m + 1 then obj[j] = obj[j] - T[i][j] end end end
  T[m + 1] = obj
  local ok = simplex(T, m, n + m + 1, basis, n + m)
  if not ok or -T[m + 1][n + m + 1] > 1e-8 then return nil, "infeasible" end
  -- Drive artificials out of the basis where possible; a row that cannot is redundant.
  for i = 1, m do
    if basis[i] > n then
      for j = 1, n do
        if math.abs(T[i][j]) > EPS then
          local piv = T[i][j]
          for k = 1, n + m + 1 do T[i][k] = T[i][k] / piv end
          for r = 1, m + 1 do
            if r ~= i and math.abs(T[r][j]) > 0 then
              local f = T[r][j]
              for k = 1, n + m + 1 do T[r][k] = T[r][k] - f * T[i][k] end
            end
          end
          basis[i] = j
          break
        end
      end
    end
  end
  -- Phase 2: the real objective, artificial columns frozen out.
  local cost = {}
  for j = 1, n + m + 1 do cost[j] = (j <= n) and (c[j] or 0) or 0 end
  for i = 1, m do
    local bj = basis[i]
    if bj <= n and cost[bj] ~= 0 then
      local f = cost[bj]
      for j = 1, n + m + 1 do cost[j] = cost[j] - f * T[i][j] end
    end
  end
  for j = n + 1, n + m do cost[j] = 0 end
  T[m + 1] = cost
  for i = 1, m do if basis[i] > n then for j = n + 1, n + m do T[i][j] = 0 end end end
  local ok2, why = simplex(T, m, n + m + 1, basis, n)
  if not ok2 then return nil, why end
  local x = {}
  for j = 1, n do x[j] = 0 end
  for i = 1, m do if basis[i] <= n then x[basis[i]] = T[i][n + m + 1] end end
  local v = 0
  for j = 1, n do v = v + (c[j] or 0) * x[j] end
  return x, v
end

-- Mix measured emitters to chromaticity x, y. `list` = { {role=, e={x,y,Y}}, ... }. mode:
--   "white": as much of the light from the white emitters (white / warm / cool) as the colour
--            allows, then the brightest such mix (Control4's intent: a white that matches the
--            white LED IS the white LED alone);
--   "max":   the brightest mix of every emitter that still hits the colour exactly.
-- Weights 0..1, brightest = 1. A colour no mix can make is moved to the nearest one it can
-- (least |dX| + |dZ| at equal luminance). Returns { role = weight }, in_gamut.
function C.solve_mix(x, y, list, mode)
  local n = #list
  local out = {}
  for _, it in ipairs(list) do out[it.role] = 0 end
  if n == 0 or not x or not y or y <= 0 then return out, false end
  local ymax = 0
  for _, it in ipairs(list) do ymax = math.max(ymax, it.e.Y) end
  local cols = {}
  for j, it in ipairs(list) do
    local X, Y, Z = emitter_xyz(it.e)
    cols[j] = { X / ymax, Y / ymax, Z / ymax }
  end
  local T = { xyz(x, y) }
  local function colour_rows(target, extra_vars)
    local A, b = {}, {}
    for k = 1, 3 do
      A[k] = {}
      for j = 1, n do A[k][j] = cols[j][k] end
      for j = n + 1, n + (extra_vars or 0) do A[k][j] = 0 end
      b[k] = target[k]
    end
    return A, b
  end
  local in_gamut = true
  local probe = C.lp_min({}, colour_rows(T))
  if not probe then
    -- Nearest reachable colour: minimise |dX| + |dZ| with luminance held.
    in_gamut = false
    local A, b = colour_rows(T, 4)
    local c = {}
    for j = 1, n + 4 do c[j] = j > n and 1 or 0 end
    A[1][n + 1], A[1][n + 2] = 1, -1
    A[3][n + 3], A[3][n + 4] = 1, -1
    local w = C.lp_min(c, A, b)
    if not w then return out, false end
    local X, Z = 0, 0
    for j = 1, n do X, Z = X + cols[j][1] * w[j], Z + cols[j][3] * w[j] end
    T = { X, 1, Z }
  end
  local white_floor
  if mode == "white" then
    local A, b = colour_rows(T)
    local c = {}
    local any = false
    for j, it in ipairs(list) do
      c[j] = L_WHITE[it.role] and -cols[j][2] or 0
      if c[j] ~= 0 then any = true end
    end
    if any then
      local w, v = C.lp_min(c, A, b)
      if w then white_floor = -v * (1 - 1e-9) end
    end
  end
  -- Brightest: minimise s with every weight <= s (then scale so the largest is 1).
  -- Columns: w1..wn, s, slack1..slackn [, surplus].
  local A, b = colour_rows(T, 1 + n + (white_floor and 1 or 0))
  local nv = 2 * n + 1 + (white_floor and 1 or 0)
  for j = 1, n do
    local row = {}
    for k = 1, nv do row[k] = 0 end
    row[j], row[n + 1], row[n + 1 + j] = 1, -1, 1
    A[#A + 1], b[#b + 1] = row, 0
  end
  if white_floor then
    local row = {}
    for k = 1, nv do row[k] = 0 end
    for j, it in ipairs(list) do if L_WHITE[it.role] then row[j] = cols[j][2] end end
    row[nv] = -1
    A[#A + 1], b[#b + 1] = row, white_floor
  end
  local c = {}
  for k = 1, nv do c[k] = 0 end
  c[n + 1] = 1
  local w = C.lp_min(c, A, b)
  if not w then return out, false end
  local m = 0
  for j = 1, n do m = math.max(m, w[j]) end
  if m <= 0 then return out, in_gamut end
  for j, it in ipairs(list) do out[it.role] = U.clamp(w[j] / m, 0, 1) end
  return out, in_gamut
end

-- RGB / RGBW convenience (build 65's interface): r, g, b, w, in_gamut.
function C.solve_emitters(x, y, em, mode)
  local list = {}
  for _, role in ipairs({ "red", "green", "blue", "white" }) do
    if em[role] then list[#list + 1] = { role = role, e = em[role] } end
  end
  local w, ok = C.solve_mix(x, y, list, mode == "max" and "max" or "white")
  return w.red or 0, w.green or 0, w.blue or 0, w.white or 0, ok
end

-- Two white emitters (warm + cool) to an exact colour temperature: the mix's CCT is monotonic
-- along the line between them, so bisect for it; the stronger LED runs full. Kelvin outside the
-- pair's range is held at the nearer end. Returns warm, cool (0..1).
function C.solve_whites(k, warm, cool)
  local wx, wy, wz = emitter_xyz(warm)
  local cx, cy, cz = emitter_xyz(cool)
  local function cct(p)
    local X, Y, Z = wx * (1 - p) + cx * p, wy * (1 - p) + cy * p, wz * (1 - p) + cz * p
    local s = X + Y + Z
    return C.xy_to_kelvin(X / s, Y / s)
  end
  local lo, hi = 0, 1
  local klo, khi = cct(0), cct(1)
  local p
  if k <= math.min(klo, khi) then p = klo < khi and 0 or 1
  elseif k >= math.max(klo, khi) then p = klo < khi and 1 or 0
  else
    for _ = 1, 60 do
      local mid = (lo + hi) / 2
      if (cct(mid) < k) == (klo < khi) then lo = mid else hi = mid end
    end
    p = (lo + hi) / 2
  end
  local a, c = 1 - p, p
  local m = math.max(a, c)
  return a / m, c / m
end

-- Duv: distance above (+, greenish) or below (-, magenta) the Planckian locus in CIE 1960 uv
-- (Ohno 2014 polynomial approximation). What colour meters report beside CCT.
function C.duv(x, y)
  local d = -2 * x + 12 * y + 3
  if d == 0 then return 0 end
  local u, v = 4 * x / d, 6 * y / d
  local lfp = math.sqrt((u - 0.292) ^ 2 + (v - 0.24) ^ 2)
  if lfp == 0 then return 0 end
  local a = math.acos(U.clamp((u - 0.292) / lfp, -1, 1))
  local lbb = -0.00616793 * a ^ 6 + 0.0893944 * a ^ 5 - 0.5179722 * a ^ 4 + 1.5317403 * a ^ 3
    - 2.4243787 * a ^ 2 + 1.925865 * a - 0.471106
  return lfp - lbb
end

-- Measured CCT channel: readings of the fixture's colour at several CCT channel values. `tab` =
-- { {v = 0..1, k = kelvin}, ... } sorted by v. Kelvin -> channel fraction, interpolated in mired
-- (perceptually even); outside the measured range the nearer end.
function C.cct_lookup(k, tab)
  if not tab or #tab < 2 then return nil end
  local mk = 1e6 / k
  local best
  for i = 1, #tab - 1 do
    local m1, m2 = 1e6 / tab[i].k, 1e6 / tab[i + 1].k
    if (mk - m1) * (mk - m2) <= 0 and m1 ~= m2 then
      return tab[i].v + (mk - m1) / (m2 - m1) * (tab[i + 1].v - tab[i].v)
    end
  end
  -- Outside: the end whose Kelvin is nearest.
  for _, r in ipairs({ tab[1], tab[#tab] }) do
    if not best or math.abs(1e6 / r.k - mk) < math.abs(1e6 / best.k - mk) then best = r end
  end
  return best.v
end

-- Channel fraction -> Kelvin from the same table (for Show Output).
function C.cct_from_channel(v, tab)
  if not tab or #tab < 2 then return nil end
  for i = 1, #tab - 1 do
    if v >= tab[i].v and v <= tab[i + 1].v then
      local f = (v - tab[i].v) / (tab[i + 1].v - tab[i].v)
      return 1e6 / (1e6 / tab[i].k + f * (1e6 / tab[i + 1].k - 1e6 / tab[i].k))
    end
  end
  return v <= tab[1].v and tab[1].k or tab[#tab].k
end

-- Measured hue wheel (Extended Range): the fixture's colour at full saturation for hue channel
-- positions every 30 degrees, plus its white (saturation 0). Target xy -> hue channel (degrees)
-- and saturation 0..1: the hue is read off where the ray from the white through the target
-- crosses the measured outline, the saturation is the target's distance along that ray relative
-- to the outline (assumes the fixture's saturation is linear between its white and the edge).
-- wheel = { white = {x,y}, points = { {h = deg, x, y}, ... } in hue order }.
function C.wheel_lookup(x, y, wheel)
  local W, P = wheel.white, wheel.points
  local dx, dy = x - W.x, y - W.y
  local dist = math.sqrt(dx * dx + dy * dy)
  if dist < 1e-9 then return 0, 0 end
  for i = 1, #P do
    local a, b = P[i], P[i % #P + 1]
    -- Ray W + t*(dx,dy), segment a + u*(b-a).
    local ex, ey = b.x - a.x, b.y - a.y
    local den = dx * ey - dy * ex
    if math.abs(den) > 1e-12 then
      local t = ((a.x - W.x) * ey - (a.y - W.y) * ex) / den
      local u = ((a.x - W.x) * dy - (a.y - W.y) * dx) / den
      if t > 0 and u >= -1e-9 and u <= 1 + 1e-9 then
        local hb = b.h
        if hb <= a.h then hb = hb + 360 end
        return (a.h + U.clamp(u, 0, 1) * (hb - a.h)) % 360, U.clamp(1 / t, 0, 1)
      end
    end
  end
  return 0, 0
end

-- Hue channel degrees + saturation -> the xy the measured wheel says the fixture makes.
function C.wheel_forward(h, sat, wheel)
  local P, W = wheel.points, wheel.white
  for i = 1, #P do
    local a, b = P[i], P[i % #P + 1]
    local hb = b.h
    if hb <= a.h then hb = hb + 360 end
    local hh = h
    if hh < a.h then hh = hh + 360 end
    if hh >= a.h and hh <= hb then
      local u = (hh - a.h) / (hb - a.h)
      local ex, ey = a.x + u * (b.x - a.x), a.y + u * (b.y - a.y)
      return W.x + sat * (ex - W.x), W.y + sat * (ey - W.y)
    end
  end
  return W.x, W.y
end

-- What the measured emitters produce at the given drive fractions: x, y, lux. Either
-- (em, r, g, b, w) or (em, { role = fraction }).
function C.predict(em, r, g, b, w)
  local drive = type(r) == "table" and r or { red = r, green = g, blue = b, white = w }
  local X, Y, Z = 0, 0, 0
  for role, f in pairs(drive) do
    if em[role] and (f or 0) > 0 then
      local ex, ey, ez = emitter_xyz(em[role])
      X, Y, Z = X + ex * f, Y + ey * f, Z + ez * f
    end
  end
  local s = X + Y + Z
  if s <= 0 then return 0, 0, 0 end
  return X / s, Y / s, Y
end

-- Control4's RGBW with every emitter used for white: the white part Control4 puts on the W LED
-- is ALSO driven on R=G=B, then everything is scaled so the brightest is full. Saturated colours
-- (no white part) are unchanged; the picker's white becomes all four channels at full.
function C.c4_xy_to_rgbw_max(x, y, wmr)
  local r, g, b, w = C.c4_xy_to_rgbw(x, y, wmr)
  r, g, b = r + w, g + w, b + w
  local m = math.max(r, g, b, w)
  if m <= 0 then return 0, 0, 0, 0 end
  return r / m, g / m, b / m, w / m
end

-- Gamma used for the intensity path. "Auto" = 2.2 when dimming is virtual (emitters scaled), 1.0
-- when the fixture has its own dimmer channel (the fixture applies its own curve).
-- Auto = LINEAR, as Control4's DMX Light (ScaleByte: value x brightness / 100). Was 2.2 without
-- a dimmer channel until 2026-11-22, which made 50% send 22% (Dave: "significantly dimmer").
function C.resolve_gamma(setting, has_dimmer)
  local g = tonumber(setting)
  if g and g > 0 then return g end
  return 1.0
end

-- The core mix. layout: a compiled layout (layouts.lua). state: { level = 0..100, x, y, mode }.
-- opts: { white_mix = 0..1, gamma = number, rgb_white_mix = bool (default false),
--         white_max = bool (RGBW / Multi-Emitter: white from every emitter), tw_max = bool (RGBWW
--         All Emitters), calibration = { emit = {role = reading}, cct = CCT-channel table,
--         wheel = hue wheel } (each optional; see C.solve_mix / cct_lookup / wheel_lookup),
--         space = primaries (Extended), hue_offset = degrees (Extended), cct_in_color = 0..1 }.
--
-- 2026-11-18 (Dave): RGB / RGBW / RGBWW behave as Control4's own DMX Light. Tunable white pairs
-- are normalised to their peak (Control4's ColorCCTtoMaxChannels); RGBW makes white from the W
-- LED alone (no R=G=B top-up); RGBWW makes colour from RGB and white from the whites. The one
-- departure is opt-in: rgb_white_mix adds R/G/B at the same colour temperature to an RGBWW's
-- white. (Max Brightness, the property this replaced, made RGBW whites from W + R=G=B; retired.)
--
-- Returns { role = fraction } for every intensity/color role the layout has.
function C.mix(layout, state, opts)
  opts = opts or {}
  local white_mix = U.clamp(tonumber(opts.white_mix) or 1.0, 0, 1)
  local rgb_white = opts.rgb_white_mix == true
  local gamma = tonumber(opts.gamma) or C.resolve_gamma(nil, layout.has_dimmer)
  local level = U.clamp((state.level or 0) / 100, 0, 1)
  local out = {}

  -- 1. Chromaticity -> emitter ratios at full brightness.
  local e = { red = 0, green = 0, blue = 0, white = 0, warm_white = 0, cool_white = 0 }
  local cct_fraction
  local mode = state.mode or C.MODE_CCT
  local x, y = state.x, state.y
  if not x or not y then
    if layout.supports_cct then
      x, y = C.kelvin_to_xy((layout.cct_min + layout.cct_max) / 2)
      mode = C.MODE_CCT
    else
      x, y, mode = C.D65[1], C.D65[2], C.MODE_FULL     -- no temperature control: plain white
    end
  end

  local cal = opts.calibration
  local emit = cal and cal.emit
  local kelvin_raw = C.c4_xy_to_cct(x, y)
  local kelvin = U.clamp(kelvin_raw, layout.cct_min, layout.cct_max)
  local function cct_frac(k)
    if cal and cal.cct then return U.clamp(C.cct_lookup(kelvin_raw, cal.cct), 0, 1) end
    return (k - layout.cct_min) / (layout.cct_max - layout.cct_min)
  end

  if layout.type == "dimmer" then
    -- nothing to mix
  elseif layout.multi and emit then
    -- Multi-Emitter (Measured): every colour LED mixed from its meter reading, to the exact xy
    -- asked for (colour or white).
    local list = {}
    for _, role in ipairs(layout.mix_roles) do list[#list + 1] = { role = role, e = emit[role] } end
    local w = C.solve_mix(x, y, list, opts.white_max and "max" or "white")
    for role, v in pairs(w) do e[role] = v end
  elseif layout.extended then
    -- The fixture mixes. Colour: hue + saturation in the chosen space, CCT channel at its
    -- colour-mode value. CCT request: saturation 0 and the CCT channel carries the temperature.
    if mode == C.MODE_CCT and layout.has_cct then
      out.saturation = 0
      cct_fraction = cct_frac(kelvin)
    elseif cal and cal.wheel then
      -- Measured hue wheel: the fixture's own hue/saturation response, from meter readings.
      local h, sat = C.wheel_lookup(x, y, cal.wheel)
      out.hue = h / 360
      out.saturation = sat
      cct_fraction = U.clamp(tonumber(opts.cct_in_color) or 1, 0, 1)
    else
      local h, sat
      if opts.space == nil or opts.space == C.SPACES.srgb then
        -- Control4's own HSIC conversion (C4:ColorXYtoHSV), exactly.
        h, sat = C.c4_xy_to_hsv(x, y)
        sat = sat / 100
      else
        h, sat = C.xy_to_hs(x, y, opts.space)
      end
      out.hue = ((h + (tonumber(opts.hue_offset) or 0)) % 360) / 360
      out.saturation = sat
      cct_fraction = U.clamp(tonumber(opts.cct_in_color) or 1, 0, 1)
    end
  elseif (mode == C.MODE_CCT or not layout.has_rgb) and (layout.has_cct or layout.has_ww_cw) then
    -- CCT request, or a white-only fixture handed a full-color point: both resolve to a Kelvin
    -- value on this fixture's range.
    if layout.has_cct then
      cct_fraction = cct_frac(kelvin)
    end
    if layout.has_ww_cw and not layout.has_cct and emit and emit.warm_white and emit.cool_white then
      -- Measured whites (and, when chosen, RGB): the exact colour temperature asked for.
      if layout.has_rgb and rgb_white and emit.red and emit.green and emit.blue then
        local list = {}
        for _, role in ipairs({ "red", "green", "blue", "white", "warm_white", "cool_white" }) do
          if layout.roles[role] and emit[role] then list[#list + 1] = { role = role, e = emit[role] } end
        end
        local w = C.solve_mix(x, y, list, opts.tw_max and "max" or "white")
        for role, v in pairs(w) do e[role] = v end
      else
        e.warm_white, e.cool_white = C.solve_whites(kelvin_raw, emit.warm_white, emit.cool_white)
      end
    elseif layout.has_ww_cw then
      -- Mix by mired between the fixture's warm and cool ends. Constant-sum, so the light does
      -- not get brighter in the middle of the range; brightness stays with the dimmer path.
      -- Control4's ColorCCTtoMaxChannels (linear in Kelvin, nearer white at full).
      e.cool_white, e.warm_white = C.c4_cct_to_cold_warm(kelvin, layout.cct_min, layout.cct_max)
      local peak = math.max(e.warm_white, e.cool_white)
      if rgb_white and layout.has_rgb then
        -- RGB White Mixing: R/G/B add the same colour temperature on top of the white LEDs.
        local r, g, b = C.c4_xy_to_rgb(C.c4_cct_to_xy(kelvin))
        e.red, e.green, e.blue = r / 255, g / 255, b / 255
      end
      -- ...except when a CCT channel is also present, the WW/CW pair then runs full and the
      -- fixture's CCT channel sets the temperature.
      if layout.has_cct then e.warm_white, e.cool_white = 1, 1 end
      if peak <= 0 then e.warm_white, e.cool_white = 1, 1 end
    end
    if layout.has_cct and not layout.has_ww_cw then
      -- A CCT channel with RGB/W emitters: feed the emitters white and let CCT tint it.
      if layout.has_white then e.white = 1 end
      if not layout.has_white and layout.has_rgb then e.red, e.green, e.blue = 1, 1, 1 end
    end
  else
    -- Control4 re-derives a temperature request from the Kelvin value (clamped to CCT Min/Max).
    -- Measured calibration keeps the exact xy asked for instead: hitting it is the whole point.
    if mode == C.MODE_CCT and not (emit and layout.has_rgb) then x, y = C.c4_cct_to_xy(kelvin) end
    local r, g, b = C.c4_xy_to_rgb(x, y)
    r, g, b = r / 255, g / 255, b / 255
    if layout.has_rgb then
      if emit and emit.red and emit.green and emit.blue and (emit.white or not layout.has_white) then
        -- Measured emitters (opt-in): the colour is solved from the meter readings. RGBWW's All
        -- Emitters lets its whites join pale colours too.
        local list = {}
        for _, role in ipairs({ "red", "green", "blue", "white" }) do
          if layout.roles[role] then list[#list + 1] = { role = role, e = emit[role] } end
        end
        if opts.tw_max and layout.has_ww_cw and emit.warm_white and emit.cool_white then
          list[#list + 1] = { role = "warm_white", e = emit.warm_white }
          list[#list + 1] = { role = "cool_white", e = emit.cool_white }
        end
        local w = C.solve_mix(x, y, list, (opts.white_max or opts.tw_max) and "max" or "white")
        r, g, b = w.red, w.green, w.blue
        for role, v in pairs(w) do e[role] = v end
      elseif layout.has_white then
        -- Control4's RGBW (ColorXYtoRGBW): white from the W LED, by saturation. White Mode
        -- "All Emitters" (opt-in) drives that white on R/G/B as well.
        local w
        if opts.white_max then
          r, g, b, w = C.c4_xy_to_rgbw_max(x, y, white_mix)
        else
          r, g, b, w = C.c4_xy_to_rgbw(x, y, white_mix)
        end
        e.white = w
      end
      e.red, e.green, e.blue = r, g, b
    elseif layout.has_white then
      e.white = 1
    elseif layout.has_ww_cw then
      e.warm_white, e.cool_white = 1, 1
    else
      -- Incomplete RGB (e.g. red+green only): drive what exists from the RGB ratios.
      e.red, e.green, e.blue = r, g, b
    end
  end

  -- 3. Intensity.
  local drive = level > 0 and level ^ gamma or 0
  if layout.has_dimmer then
    out.dimmer = drive
    for role in pairs(e) do
      if layout.roles[role] then out[role] = e[role] end
    end
  else
    for role in pairs(e) do
      if layout.roles[role] then out[role] = e[role] * drive end
    end
  end
  if layout.has_cct then out.cct = cct_fraction or 0.5 end
  return out
end

-- Fraction -> DMX byte, or {coarse, fine} for a 16-bit pair.
function C.to_byte(f)
  return U.round(U.clamp(f, 0, 1) * 255)
end

function C.to_16(f)
  local v = U.round(U.clamp(f, 0, 1) * 65535)
  return math.floor(v / 256), v % 256
end

return C
