-- color.lua -- light_v2 intent (brightness %, CIE 1931 xy, color mode) -> emitter drive levels.
--
-- Pure Lua so every step is unit-testable off the controller. C4:ColorXYtoRGB exists (OS 3.3.0+)
-- but doing the math here means the harness exercises exactly the code the controller runs.
--
-- All outputs are 0..1 fractions keyed by role; fixture.lua scales them to DMX.

local U = require "util"

local C = {}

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
function C.parse_emitter(text)
  local v = {}
  for n in tostring(text or ""):gmatch("[^,%s]+") do v[#v + 1] = tonumber(n) end
  if #v ~= 3 or not v[1] or not v[2] or not v[3] then return nil, "needs three numbers: x, y, lux" end
  if v[1] <= 0 or v[1] >= 1 or v[2] <= 0 or v[2] >= 1 or v[1] + v[2] >= 1 then
    return nil, "x and y must be CIE 1931 chromaticity (between 0 and 1)"
  end
  if v[3] <= 0 then return nil, "lux must be above 0" end
  return { x = v[1], y = v[2], Y = v[3] }
end

local function emitter_xyz(e)
  return e.x / e.y * e.Y, e.Y, (1 - e.x - e.y) / e.y * e.Y
end

-- Weights (0..1, brightest = 1) for the measured emitters that reproduce chromaticity x, y.
-- em = { red, green, blue [, white] } (parse_emitter tables). mode:
--   "white_led": as much of the light from the W LED as the colour allows (Control4's intent:
--                a white that matches the W LED IS the W LED alone);
--   "max":       the brightest mix of all emitters that still hits the colour exactly.
-- Colours outside the emitters' gamut are clipped to its edge. Returns r, g, b, w, in_gamut.
function C.solve_emitters(x, y, em, mode)
  local R, G, B = { emitter_xyz(em.red) }, { emitter_xyz(em.green) }, { emitter_xyz(em.blue) }
  local inv = inverse3({ { R[1], G[1], B[1] }, { R[2], G[2], B[2] }, { R[3], G[3], B[3] } })
  if not inv or not x or not y or y <= 0 then return 0, 0, 0, 0, false end
  local T = { xyz(x, y) }
  local function apply(v) -- inv * v
    return { inv[1][1] * v[1] + inv[1][2] * v[2] + inv[1][3] * v[3],
             inv[2][1] * v[1] + inv[2][2] * v[2] + inv[2][3] * v[3],
             inv[3][1] * v[1] + inv[3][2] * v[2] + inv[3][3] * v[3] }
  end
  local a = apply(T)                       -- RGB weights with no white
  local b = em.white and apply({ emitter_xyz(em.white) }) or { 0, 0, 0 }
  -- RGB weights at white weight t are a - t*b. Feasible t: every weight >= 0.
  local lo, hi, feasible = 0, em.white and math.huge or 0, true
  for i = 1, 3 do
    if b[i] > 1e-12 then hi = math.min(hi, a[i] / b[i])
    elseif b[i] < -1e-12 then lo = math.max(lo, a[i] / b[i])
    elseif a[i] < 0 then feasible = false end
  end
  local t
  if not feasible or lo > hi + 1e-12 or hi == math.huge then
    -- Outside the gamut (or a degenerate white): RGB only, clipped to the gamut edge.
    t = 0
  elseif mode == "max" then
    -- Minimise the largest weight over [lo, hi] (max(...) of linear functions is convex, so the
    -- optimum is at an end or where two of them cross); the light is then scaled up to full.
    local f = { function(s) return s end }
    for i = 1, 3 do f[#f + 1] = function(s) return a[i] - s * b[i] end end
    local slopes = { { 0, 1 }, { a[1], -b[1] }, { a[2], -b[2] }, { a[3], -b[3] } } -- c + m*s
    local cand = { lo, hi }
    for i = 1, 4 do
      for j = i + 1, 4 do
        local dm = slopes[i][2] - slopes[j][2]
        if math.abs(dm) > 1e-12 then cand[#cand + 1] = (slopes[j][1] - slopes[i][1]) / dm end
      end
    end
    local best_v
    for _, s in ipairs(cand) do
      if s >= lo - 1e-12 and s <= hi + 1e-12 then
        s = U.clamp(s, lo, hi)
        local v = 0
        for _, fn in ipairs(f) do v = math.max(v, fn(s)) end
        if not best_v or v < best_v - 1e-12 or (math.abs(v - best_v) <= 1e-12 and s > t) then best_v, t = v, s end
      end
    end
  else
    t = hi
  end
  local w = { math.max(a[1] - t * b[1], 0), math.max(a[2] - t * b[2], 0), math.max(a[3] - t * b[3], 0), t }
  local in_gamut = feasible and a[1] - t * b[1] >= -1e-9 and a[2] - t * b[2] >= -1e-9 and a[3] - t * b[3] >= -1e-9
  local m = math.max(w[1], w[2], w[3], w[4])
  if m <= 0 then return 0, 0, 0, 0, in_gamut end
  return w[1] / m, w[2] / m, w[3] / m, w[4] / m, in_gamut
end

-- What the measured emitters produce at the given drive fractions: x, y, lux.
function C.predict(em, r, g, b, w)
  local X, Y, Z = 0, 0, 0
  for _, p in ipairs({ { em.red, r }, { em.green, g }, { em.blue, b }, { em.white, w } }) do
    if p[1] and (p[2] or 0) > 0 then
      local ex, ey, ez = emitter_xyz(p[1])
      X, Y, Z = X + ex * p[2], Y + ey * p[2], Z + ez * p[2]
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
--         white_max = bool (RGBW: white from every emitter), calibration = {red, green, blue
--         [, white]} measured emitters (RGB/RGBW: colour solved from the meter readings),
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

  local kelvin = U.clamp(C.c4_xy_to_cct(x, y), layout.cct_min, layout.cct_max)

  if layout.type == "dimmer" then
    -- nothing to mix
  elseif layout.extended then
    -- The fixture mixes. Colour: hue + saturation in the chosen space, CCT channel at its
    -- colour-mode value. CCT request: saturation 0 and the CCT channel carries the temperature.
    if mode == C.MODE_CCT and layout.has_cct then
      out.saturation = 0
      cct_fraction = (kelvin - layout.cct_min) / (layout.cct_max - layout.cct_min)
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
      cct_fraction = (kelvin - layout.cct_min) / (layout.cct_max - layout.cct_min)
    end
    if layout.has_ww_cw then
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
    if mode == C.MODE_CCT and not (opts.calibration and layout.has_rgb) then x, y = C.c4_cct_to_xy(kelvin) end
    local r, g, b = C.c4_xy_to_rgb(x, y)
    r, g, b = r / 255, g / 255, b / 255
    if layout.has_rgb then
      local cal = opts.calibration
      if cal and (cal.white or not layout.has_white) then
        -- Measured emitters (opt-in): the colour is solved from the meter readings.
        local w
        r, g, b, w = C.solve_emitters(x, y, layout.has_white and cal or
          { red = cal.red, green = cal.green, blue = cal.blue }, opts.white_max and "max" or "white_led")
        if layout.has_white then e.white = w end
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
