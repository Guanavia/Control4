-- unit.lua -- off-controller unit tests for the pure modules.
-- Run from dmx_drivers/:  luajit test/unit.lua
-- (LuaJIT because Director runs driver.lua with jit="1": same 5.1 semantics as the controller.)

package.path = "common/?.lua;artnet_node/?.lua;dmx_mover/?.lua;test/?.lua;" .. package.path

local T = require "testlib"
local U = require "util"
local A = require "artnet"
local L = require "layouts"
local C = require "color"

-- A light layout from a channel map, the way a light is configured since 2026-10-10. The maps are
-- exactly the old generic/par built-ins, so the color checks below test the same layouts.
local function lay(map, type_id)
  return assert(L.compile({ channels = assert(L.parse_map(map)) }, type_id))
end
local Universe = require "universe"

---------------------------------------------------------------------------------------------
T.section("artnet")
do
  local slots = {}
  for i = 1, 512 do slots[i] = (i * 7) % 256 end
  local data = A.slots_to_string(slots)
  local pkt = A.pack_dmx(1, 2, 3, 200, data)
  T.eq(#pkt, 530, "ArtDmx is 18 header bytes + 512")
  T.eq(pkt:sub(1, 8), "Art-Net\0", "ID")
  T.eq({ pkt:byte(9, 10) }, { 0x00, 0x50 }, "OpCode 0x5000 little-endian")
  T.eq({ pkt:byte(11, 12) }, { 0x00, 0x0E }, "ProtVer 14")
  T.eq(pkt:byte(13), 200, "sequence")
  T.eq(pkt:byte(14), 0, "physical")
  T.eq(pkt:byte(15), 2 * 16 + 3, "SubUni = subnet<<4 | universe")
  T.eq(pkt:byte(16), 1, "Net")
  T.eq({ pkt:byte(17, 18) }, { 0x02, 0x00 }, "length 512 big-endian")
  T.eq(pkt:byte(19), 7, "slot 1")
  T.eq(pkt:byte(530), (512 * 7) % 256, "slot 512")
  local p = A.parse(pkt)
  T.eq(p.opcode, A.OP_DMX, "parse opcode")
  T.eq({ p.net, p.subnet, p.universe, p.sequence, p.length }, { 1, 2, 3, 200, 512 }, "parse fields")
  T.eq(A.slot(p, 2), 14, "parse slot 2")
  T.eq(A.next_sequence(255), 1, "sequence rolls 255 -> 1, never 0 (0 disables sequencing)")
  T.eq(A.next_sequence(1), 2, "sequence increments")
  T.ok(not pcall(A.pack_dmx, 128, 0, 0, 1, data), "Net 128 rejected")
  T.ok(not pcall(A.pack_dmx, 0, 16, 0, 1, data), "SubNet 16 rejected")
  T.eq(A.port_address(0, 0, 0), 0, "port address 0/0/0")
  T.eq(A.port_address(127, 15, 15), 32767, "port address max")
  local clamp = A.slots_to_string({ -5, 300, 12.6 })
  T.eq({ clamp:byte(1, 3) }, { 0, 255, 13 }, "slot values clamped and rounded")
end

---------------------------------------------------------------------------------------------
T.section("layouts")
do
  local ck16 = L.compile(L.BUILTIN.colorkey_miniwash_quad4_mk2_16)
  T.ok(ck16, "ColorKey 16ch compiles")
  T.eq(ck16.count, 16, "16 channels")
  T.eq(ck16.roles.pan, 0, "pan at offset 0")
  T.eq(ck16.roles.reset, 15, "reset at offset 15")
  T.eq(#ck16.pairs, 2, "pan and tilt pairs")
  T.ok(ck16.has_dimmer and ck16.has_rgb and ck16.has_white, "dimmer + RGBW")
  T.eq(ck16.driver, "mover", "mover driver")
  T.ok(not ck16.verified, "unverified until bench-tested")
  T.eq(L.display_label(L.BUILTIN.colorkey_miniwash_quad4_mk2_16), "ColorKey MiniWash Quad 4 MKII (16ch) (unverified)", "unverified label")
  T.eq(L.display_label({ label = "Generic", generic = true }), "Generic", "generic has no suffix")

  local ck14 = L.compile(L.BUILTIN.colorkey_miniwash_quad4_mk2_14)
  T.eq(ck14.count, 14, "14ch")
  T.eq(#ck14.pairs, 0, "14ch has no fine channels")

  -- A Custom map compiles to exactly the same shape as the built-in it describes.
  local map = L.format_map(L.BUILTIN.colorkey_miniwash_quad4_mk2_16.channels)
  local chans = assert(L.parse_map(map))
  local custom = L.compile({ channels = chans }, "mover_wash")
  T.eq(custom.count, ck16.count, "custom count matches built-in")
  for role, off in pairs(ck16.roles) do T.eq(custom.roles[role], off, "custom role offset " .. role) end
  T.eq(#custom.extras, #ck16.extras, "same extras")

  local parsed = assert(L.parse_map("Red, green ,blue,strobe:8,fixed:255"))
  T.eq(parsed[1].role, "red", "labels accepted")
  T.eq(parsed[4].default, 8, "role:default parsed")
  T.eq(L.format_map(parsed), "red,green,blue,strobe:8,fixed:255", "format round-trip")

  local _, err = L.parse_map("red,bogus")
  T.like(err, "unknown function 'bogus'", "unknown role reported")
  _, err = L.parse_map("red,strobe:300")
  T.like(err, "not 0%-255", "bad default reported")
  _, err = L.compile({ channels = { { role = "pan" } } }, "rgbw")
  T.like(err, "not available for Fixture Type RGBW", "pan refused on a par")
  _, err = L.compile({ channels = { { role = "red" }, { role = "red" } } }, "rgbw")
  T.like(err, "already on channel 1", "duplicate role refused")
  _, err = L.compile({ channels = { { role = "dimmer_fine" } } }, "dimmer")
  T.like(err, "needs a 'Dimmer' channel", "fine without coarse refused")
  local fx = L.compile({ channels = { { role = "fixed", default = 1 }, { role = "fixed", default = 2 }, { role = "red" } } }, "rgbw")
  T.ok(fx, "fixed may repeat")
  _, err = L.compile({ channels = { { role = "red" } } }, "mover_wash")
  T.like(err, "needs at least a Pan or Tilt", "mover without pan/tilt refused")

  T.ok(L.check_start(497, 16), "497 + 16 fits exactly")
  local ok, why = L.check_start(498, 16)
  T.ok(not ok, "498 + 16 overflows")
  T.like(why, "would end at 513", "overflow explained")
  T.eq(L.footprint_text(17, 16), "DMX 17-32 (16 ch)", "footprint text")

  local par4 = lay("red,green,blue,white", "rgbw")
  T.ok(not par4.has_dimmer, "4ch par has no dimmer (virtual dimmer applies)")
  T.eq(#par4.extras, 0, "4ch par has no Extras")
  local par8 = lay("dimmer,red,green,blue,white,strobe,program,macro_speed", "rgbw")
  T.eq(#par8.extras, 3, "8ch par extras: strobe, program, speed")
  T.ok(par8.supports_color and not par8.supports_cct, "RGBW par: color, no CCT (as Control4)")
  local dim = lay("dimmer", "dimmer")
  T.ok(not dim.supports_color and not dim.supports_cct, "dimmer type has no color")
  T.eq(L.types_for_driver("mover")[1].id, "mover_wash", "mover types filtered")
  T.eq(#L.types_for_driver("light"), 9, "light types")
  -- Type fit: what keeps a map across a type change.
  T.ok(L.map_fits(L.type_by_id("rgbw"), L.parse_map("dimmer,red,green,blue,white,strobe")), "RGBW map fits RGBW")
  T.ok(not L.map_fits(L.type_by_id("rgb_tw"), L.parse_map("warm_white,cool_white")), "white-only map does not fit RGB + TW")
  T.ok(not L.map_fits(L.type_by_id("rgb"), L.parse_map("red,green,blue,white")), "white channel not allowed on RGB")
  T.ok(L.map_fits(L.type_by_id("tunable_white"), L.parse_map("dimmer,cct")), "dimmer + CCT channel is Tunable White")
  T.eq(L.legacy_type("Color Par / Wash", L.parse_map("red,green,blue")).id, "rgb", "legacy color par without white -> RGB")
  T.eq(L.legacy_type("Color Par / Wash", L.parse_map("red,green,blue,warm_white,cool_white")).id, "rgb_tw", "legacy -> RGB + TW")
  T.eq(L.legacy_type("Strobe / Effect", nil).id, "rgbw", "legacy strobe/effect with no map -> RGBW")
  T.eq(L.legacy_type("RGBW", nil), nil, "current labels are not legacy")
end

---------------------------------------------------------------------------------------------
T.section("color")
do
  local rgbw = lay("red,green,blue,white", "rgbw")
  local drgbw = lay("dimmer,red,green,blue,white", "rgbw")
  -- sRGB primaries land on their own emitter.
  local r = C.mix(rgbw, { level = 100, x = 0.64, y = 0.33, mode = C.MODE_FULL })
  T.near(r.red, 1, 0.02, "red primary -> red"); T.near(r.green, 0, 0.02, "red primary: no green")
  T.near(r.blue, 0, 0.02, "red primary: no blue"); T.near(r.white, 0, 0.02, "red primary: no white")
  local g = C.mix(rgbw, { level = 100, x = 0.30, y = 0.60, mode = C.MODE_FULL })
  T.near(g.green, 1, 0.02, "green primary -> green")
  local b = C.mix(rgbw, { level = 100, x = 0.15, y = 0.06, mode = C.MODE_FULL })
  T.near(b.blue, 1, 0.02, "blue primary -> blue")
  -- Control4's RGBW (Dave, 2026-11-18): white is the white LED alone, no R=G=B top-up.
  local w = C.mix(rgbw, { level = 100, x = 0.3127, y = 0.3290, mode = C.MODE_FULL })
  T.near(w.white, 1, 0.03, "D65 -> white LED"); T.near(w.red, 0, 0.03, "D65: red extracted")
  T.ok(w.red < 0.03 and w.green < 0.03 and w.blue < 0.03, "D65: R, G, B idle (white LED only)")
  -- Control4's ColorXYtoRGBW (HSV: W = 1 - saturation), reference values from its formula.
  local function bytes(m) return { C.to_byte(m.red), C.to_byte(m.green), C.to_byte(m.blue), C.to_byte(m.white) } end
  local kx, ky = C.kelvin_to_xy(3000)
  local w3 = bytes(C.mix(rgbw, { level = 100, x = kx, y = ky, mode = C.MODE_FULL }))
  T.ok(math.abs(w3[1] - 255) <= 1 and math.abs(w3[2] - 130) <= 3 and w3[3] <= 1 and math.abs(w3[4] - 192) <= 3,
    "3000K as Control4: R255 G130 B0 W192 " .. T.show(w3))
  kx, ky = C.kelvin_to_xy(4000)
  local w4 = bytes(C.mix(rgbw, { level = 100, x = kx, y = ky, mode = C.MODE_FULL }))
  T.ok(math.abs(w4[1] - 139) <= 3 and math.abs(w4[4] - 255) <= 1, "4000K as Control4: R139 .. W255 " .. T.show(w4))
  local over = 0
  for _, pt in ipairs({ {0.64,0.33}, {0.30,0.60}, {0.15,0.06}, {0.25,0.25}, {0.40,0.40}, {0.45,0.41}, {0.20,0.30} }) do
    for _, v in pairs(C.mix(rgbw, { level = 100, x = pt[1], y = pt[2], mode = C.MODE_FULL })) do
      if v > 1 + 1e-9 then over = over + 1 end
    end
  end
  T.eq(over, 0, "RGBW never drives an emitter past full")
  T.ok(not rgbw.supports_cct and rgbw.supports_color, "RGBW: colour picker, no temperature (as Control4)")
  T.ok(not lay("red,green,blue", "rgb").supports_cct, "RGB: no temperature (as Control4)")
  local half = C.mix(rgbw, { level = 50, x = 0.3127, y = 0.3290, mode = C.MODE_FULL }, { gamma = 1 })
  T.near(half.white, 0.5, 0.02, "virtual dimmer scales emitters (gamma 1)")
  local halfg = C.mix(rgbw, { level = 50, x = 0.3127, y = 0.3290, mode = C.MODE_FULL })
  T.near(halfg.white, 0.5, 0.02, "Auto dimming is linear, as Control4 (50% = half)")
  local wm = C.mix(rgbw, { level = 100, x = 0.3127, y = 0.3290, mode = C.MODE_FULL }, { white_mix = 0 })
  T.near(wm.white, 0, 0.001, "White Mix 0 disables extraction")
  local d = C.mix(drgbw, { level = 40, x = 0.64, y = 0.33, mode = C.MODE_FULL })
  T.near(d.dimmer, 0.4, 0.001, "real dimmer carries brightness (gamma 1 auto)")
  T.near(d.red, 1, 0.02, "real dimmer: emitters at full chroma")
  local off = C.mix(rgbw, { level = 0, x = 0.64, y = 0.33, mode = C.MODE_FULL })
  T.near(off.red, 0, 0, "level 0 -> dark")

  local tw = lay("warm_white,cool_white", "tunable_white")
  local warm = C.mix(tw, { level = 100, x = select(1, C.kelvin_to_xy(2700)), y = select(2, C.kelvin_to_xy(2700)), mode = C.MODE_CCT })
  T.near(warm.warm_white, 1, 0.03, "2700K -> all warm"); T.near(warm.cool_white, 0, 0.03, "2700K -> no cool")
  local cx, cy = C.kelvin_to_xy(6500)
  local cool = C.mix(tw, { level = 100, x = cx, y = cy, mode = C.MODE_CCT })
  T.near(cool.cool_white, 1, 0.03, "6500K -> all cool")
  local mx, my = C.kelvin_to_xy(4000)
  local midb = C.mix(tw, { level = 100, x = mx, y = my, mode = C.MODE_CCT })
  T.near(math.max(midb.warm_white, midb.cool_white), 1, 0.001, "WW/CW mid-range: stronger LED at full (Control4's max-channel mix)")
  T.near(midb.warm_white, 1, 1e-9, "4000K (below mid 4600K): warm full, as Control4")
  T.near(midb.cool_white, (4000 - 2700) / (4600 - 2700), 0.01, "cool linear in Kelvin (Control4 ColorCCTtoMaxChannels)")

  -- RGBWW: colour from RGB only, temperature from the whites only (Control4); RGB White Mixing
  -- adds R/G/B at the same temperature.
  local rgbww = lay("red,green,blue,warm_white,cool_white", "rgb_tw")
  T.ok(rgbww.supports_color and rgbww.supports_cct, "RGBWW: picker and temperature")
  local col = C.mix(rgbww, { level = 100, x = 0.64, y = 0.33, mode = C.MODE_FULL })
  T.ok(col.red > 0.98 and col.warm_white == 0 and col.cool_white == 0, "RGBWW colour: RGB only")
  local pale = C.mix(rgbww, { level = 100, x = 0.3127, y = 0.3290, mode = C.MODE_FULL })
  T.ok(pale.warm_white == 0 and pale.cool_white == 0, "RGBWW full-colour white: still RGB only (as Control4)")
  local std = C.mix(rgbww, { level = 100, x = mx, y = my, mode = C.MODE_CCT })
  T.ok(std.red == 0 and std.green == 0 and std.blue == 0, "RGBWW standard: temperature from whites only")
  T.near(math.max(std.warm_white, std.cool_white), 1, 0.001, "and normalised like Tunable White")
  local mixd = C.mix(rgbww, { level = 100, x = mx, y = my, mode = C.MODE_CCT }, { rgb_white_mix = true })
  local r4, g4, b4 = C.c4_xy_to_rgb(C.c4_cct_to_xy(4000))
  r4, g4, b4 = r4 / 255, g4 / 255, b4 / 255
  T.ok(math.abs(mixd.red - r4) < 0.02 and math.abs(mixd.blue - b4) < 0.02 and mixd.green > 0,
    "RGB White Mixing: RGB adds the same 4000K")
  T.near(mixd.warm_white, std.warm_white, 1e-9, "and the whites are unchanged")
  local twcol = C.mix(rgbww, { level = 100, x = 0.64, y = 0.33, mode = C.MODE_FULL }, { rgb_white_mix = true })
  T.ok(twcol.warm_white == 0 and twcol.cool_white == 0, "RGB White Mixing does not touch colours")
  T.near(C.xy_to_kelvin(C.kelvin_to_xy(3000)), 3000, 60, "Kelvin round trip 3000")
  T.near(C.xy_to_kelvin(C.kelvin_to_xy(5600)), 5600, 80, "Kelvin round trip 5600")
  T.eq({ C.to_16(1) }, { 255, 255 }, "16-bit full")
  T.eq({ C.to_16(0.5) }, { 128, 0 }, "16-bit half")
end

---------------------------------------------------------------------------------------------
T.section("universe")
do
  local u = Universe.new()
  u:register(10, { name = "Par A", start = 1, count = 4, kind = "light", layout = "RGBW" })
  u:register(11, { name = "Par B", start = 1, count = 4, kind = "light", layout = "RGBW" })
  T.ok(u:is_accepted(10) and u:is_accepted(11), "two pars may share channels")
  T.like(u:conflict_text(10), "shares channels with 'Par B'", "both sides told (A)")
  T.like(u:conflict_text(11), "shares channels with 'Par A'", "both sides told (B)")
  u:update(10, { 0, 1 }, { 100, 20 }, 0, nil, 0)
  u:update(11, { 0, 1 }, { 50, 200 }, 0, nil, 0)
  local data = u:compose()
  T.eq({ data:byte(1, 2) }, { 100, 200 }, "HTP merge of shared slots")

  u:register(12, { name = "Par C", start = 3, count = 4, kind = "light", layout = "RGBW" })
  T.like(u:conflict_text(12), "WARNING: different address", "partial overlap warned")

  u:register(20, { name = "Mover", start = 4, count = 16, kind = "mover", layout = "CK16" })
  T.ok(not u:is_accepted(20), "mover overlapping a par is refused")
  T.like(u:conflict_text(20), "REFUSED: overlaps fixture 'Par A'", "refusal names the incumbent")
  u:update(20, { 0 }, { 255 }, 0, nil, 0)
  data = u:compose()
  T.eq(data:byte(19), 0, "refused mover outputs nothing")

  u:register(20, { name = "Mover", start = 101, count = 16, kind = "mover", layout = "CK16" })
  T.ok(u:is_accepted(20), "moved mover accepted")
  u:register(21, { name = "Mover 2", start = 110, count = 16, kind = "mover", layout = "CK16" })
  T.ok(not u:is_accepted(21), "second mover overlapping first is refused")
  u:register(22, { name = "Par D", start = 116, count = 4, kind = "light", layout = "RGBW" })
  T.ok(not u:is_accepted(22), "par overlapping a mover is refused")
  local changed = u:unregister(20)
  T.ok(u:is_accepted(21), "removing the incumbent frees the refused mover")
  T.ok(#changed >= 1, "unregister reports status changes")

  -- Re-registering keeps the place in line: the incumbent is never displaced by a re-register.
  u:register(21, { name = "Mover 2", start = 110, count = 16, kind = "mover", layout = "CK16" })
  u:register(23, { name = "Mover 3", start = 110, count = 16, kind = "mover", layout = "CK16" })
  u:register(21, { name = "Mover 2", start = 110, count = 16, kind = "mover", layout = "CK16" })
  T.ok(u:is_accepted(21) and not u:is_accepted(23), "re-register keeps incumbency")

  -- Fades.
  local v = Universe.new()
  v:register(1, { name = "F", start = 1, count = 3, kind = "light" })
  v:update(1, { 0 }, { 200 }, 1000, nil, 0)
  v:tick(500)
  T.eq(v:compose():byte(1), 100, "8-bit fade halfway")
  T.ok(not v:tick(1000), "fade done at its end")
  T.eq(v:compose():byte(1), 200, "8-bit fade end")

  -- 16-bit pair fade: coarse must not jump ahead of fine.
  v:register(2, { name = "M", start = 10, count = 2, kind = "mover" })
  v:update(2, { 0, 1 }, { 0, 0 }, 0, { { coarse = 0, fine = 1 } }, 0)
  v:update(2, { 0, 1 }, { 255, 255 }, 1000, { { coarse = 0, fine = 1 } }, 0)
  v:tick(500)
  local mid = v:compose()
  local v16 = mid:byte(10) * 256 + mid:byte(11)
  T.near(v16, 32768, 2, "16-bit pair fade is linear in 16 bits")
  v:tick(1000)
  local fin = v:compose()
  T.eq({ fin:byte(10, 11) }, { 255, 255 }, "16-bit fade end")

  -- Blackout ends on the next update.
  v.blackout = true
  T.eq(v:compose():byte(1), 0, "blackout")
  v:update(1, { 0 }, { 50 }, 0, nil, 2000)
  T.eq(v:compose():byte(1), 50, "any update ends blackout")

  -- Test channel override.
  v.test = { [300] = 77, [301] = 5 }
  T.eq(v:compose():byte(300), 77, "test channel")
  T.eq(v:compose():byte(301), 5, "second test channel")
  v:tick(60000)
  T.eq(v:compose():byte(300), 77, "test channel holds")
  v.test = nil
  T.eq(v:compose():byte(300), 0, "test channel released")

  local _, ch = v:compose()
  T.ok(not ch, "unchanged frame reports no change")
  T.like(u:patch_text(), "REFUSED", "patch text shows refusals")
end

---------------------------------------------------------------------------------------------
T.section("util")
do
  T.eq(U.int(3.0), "3", "int formatting has no .0")
  T.eq(U.split("a,,b", ","), { "a", "", "b" }, "split keeps empties")
  local j = U.json_encode({ slots = { { name = "Home \"x\"", values = { pan = 32768 } } }, n = 1.5 })
  local back = U.json_decode(j)
  T.eq(back.slots[1].name, 'Home "x"', "json string round trip")
  T.eq(back.slots[1].values.pan, 32768, "json number round trip")
  T.eq(back.n, 1.5, "json float")
  local bad, err = U.json_decode("{nope")
  T.ok(bad == nil and err, "bad json reports an error")
end

---------------------------------------------------------------------------------------------
T.section("pixels: map text, compile, expansion")
do
  local function px(map, type_id)
    local c, p = L.parse_map(map)
    assert(c, p)
    return assert(L.compile({ channels = c, pixels = p }, type_id or "rgbw")), c, p
  end
  -- The Alcon 11260 3ft: 18 RGBW pixels, nothing else.
  local alcon, c, p = px("18x(red,green,blue,white)")
  T.eq({ #c, p.count, p.at, #p.channels }, { 0, 18, 0, 4 }, "18x(rgbw) parses to 0 fixture channels + 18 x 4")
  T.eq(alcon.count, 72, "footprint is 72 channels")
  T.eq({ alcon.pixel_count, alcon.pixel_size, alcon.pixel_at }, { 18, 4, 0 }, "pixel shape recorded")
  T.eq(alcon.channels[5].role, "red", "ch 5 is pixel 2's red")
  T.eq(alcon.channels[5].pixel, 2, "ch 5 belongs to pixel 2")
  T.eq(alcon.channels[72].role, "white", "ch 72 is the last pixel's white")
  T.eq(#alcon.offsets.red, 18, "red occupies 18 offsets")
  T.eq(alcon.roles.red, 0, "first occurrence is pixel 1")
  T.ok(alcon.has_rgb and alcon.has_white and alcon.supports_color, "capabilities from the pixel group")
  T.eq(#alcon.extras, 0, "no Extras on a plain RGBW pixel bar")
  T.eq(L.format_map(c, p), "18x(red,green,blue,white)", "format round-trip")
  T.eq(L.footprint_text(1, 72, 18), "DMX 1-72 (72 ch, 18 pixels)", "footprint names the pixels")
  T.eq(L.summary(alcon), "Ch 1-72 18 pixels x 4 ch: Red, Green, Blue, White", "summary")

  -- Master channels around the pixels, defaults inside and outside the group.
  local bar, c2, p2 = px("dimmer,strobe,4x(red,green,blue,fixed:7),program", "rgb")
  T.eq(p2.at, 2, "two fixture channels before the pixels")
  T.eq(bar.count, 19, "2 + 4x4 + 1")
  T.eq({ bar.channels[1].role, bar.channels[2].role, bar.channels[3].role, bar.channels[19].role },
    { "dimmer", "strobe", "red", "program" }, "wire order: masters, pixels, tail")
  T.eq(bar.channels[18].default, 7, "a fixed value repeats in every pixel")
  T.eq(L.format_map(c2, p2), "dimmer,strobe,4x(red,green,blue,fixed:7),program", "format keeps position + defaults")
  T.eq(L.summary(bar), "Ch 1 Dimmer | Ch 2 Strobe/Shutter | Ch 3-18 4 pixels x 4 ch: Red, Green, Blue, Fixed 7 | Ch 19 Program/Auto", "summary numbers the tail after the pixels")
  T.eq(#bar.extras, 2, "strobe + program are Extras/Set Control once, not per pixel")

  -- Spellings a dealer might type.
  local s1 = L.format_map(L.parse_map(" Dimmer , 6 X ( Red , Green , Blue ) "))
  T.eq(s1, "dimmer,6x(red,green,blue)", "spaces, labels and an upper-case X accepted")
  T.eq(L.format_map(L.parse_map("6*(red,green,blue)")), "6x(red,green,blue)", "6*(...) accepted")
  -- One pixel is no pixels: inlined, and the original text format comes back.
  local c1, p1 = L.parse_map("dimmer,1x(red,green,blue,white),strobe")
  T.eq(p1, nil, "1x(...) means no pixels")
  T.eq(L.format_map(c1), "dimmer,red,green,blue,white,strobe", "1x(...) inlined in place")

  -- 16-bit dimmer per pixel: one node fade pair per pixel.
  local fine = px("10x(dimmer,dimmer_fine)", "dimmer")
  T.eq(#fine.pairs, 10, "one coarse/fine pair per pixel")
  T.eq({ fine.pairs[3].coarse, fine.pairs[3].fine }, { 4, 5 }, "pair 3 at offsets 4/5")

  -- Refusals, each explained.
  local function refuses(map, pattern, label, type_id)
    local c3, p3 = L.parse_map(map)
    local e3 = p3
    if c3 then
      local ok3
      ok3, e3 = L.compile({ channels = c3, pixels = p3 }, type_id or "rgbw")
      if ok3 then e3 = nil end
    end
    T.like(e3 or "(accepted)", pattern, label)
  end
  refuses("130x(red,green,blue,white)", "520 channels, more than a DMX universe", "over 512 refused with the arithmetic")
  refuses("2x(red,green),3x(blue)", "only one pixel group", "two groups refused")
  refuses("dimmer18x(red)", "separate the pixel group", "missing comma refused")
  refuses("4x()", "pixel group has no channels", "empty group refused")
  refuses("4x(red,green", "pixel group not understood", "unclosed group refused")
  refuses("dimmer,2x(red,green,blue,white,dimmer)", "pixel channel 5: 'Dimmer' is already on channel 1", "a role in both places refused")
  refuses("dimmer,4x(red,green,blue,white,dimmer_fine)", "must both be pixel channels or both fixture", "split coarse/fine refused")
  refuses("2x(red,green,blue,white,pan)", "pixel channel 5: 'Pan' is not available", "type rules apply inside the group")
  refuses("4x(red,green,blue)", "not available for Fixture Type", "RGB pixels need an RGB type, not Single Color", "dimmer")
  local _, merr = L.compile({ channels = {}, pixels = { count = 2, at = 0, channels = { { role = "red" } } } }, "mover_wash")
  T.like(merr, "moving head cannot have pixels", "movers refuse pixels")
  -- The NEEDS rule sees the pixel group: an RGBW type is satisfied by RGBW pixels.
  T.ok(L.map_fits(L.type_by_id("rgbw"), {}, { channels = L.parse_map("red,green,blue,white") }), "pixel group satisfies the type")
  T.ok(not L.map_fits(L.type_by_id("rgbw"), {}, { channels = L.parse_map("red,green,blue") }), "a missing white still fails RGBW")
end

T.section("pixels: turning pixels on guesses the repeating group")
do
  local function split(map, type_id)
    local f, p = L.split_for_pixels(assert(L.parse_map(map)), L.type_by_id(type_id or "rgbw"))
    p.count = 6
    return L.format_map(f, p)
  end
  T.eq(split("red,green,blue,white"), "6x(red,green,blue,white)", "a 4ch par map becomes 6 RGBW pixels")
  T.eq(split("dimmer,red,green,blue,white,strobe,program,macro_speed"),
    "dimmer,6x(red,green,blue,white),strobe,program,macro_speed", "masters stay put around the color run")
  T.eq(split("red,green,blue,amber,uv", "rgb"), "6x(red,green,blue,amber,uv)", "Amber/UV count as pixel color")
  T.eq(split("dimmer,dimmer_fine,strobe", "dimmer"), "6x(dimmer,dimmer_fine),strobe", "single color: the dimmer repeats, with its fine")
  T.eq(split("dimmer,strobe"), "dimmer,strobe,6x(red,green,blue,white)", "no color run: the type's starting map becomes the pixel")
  -- And back: flatten undoes the split exactly.
  local f, p = L.split_for_pixels(L.parse_map("dimmer,red,green,blue,white,strobe"), L.type_by_id("rgbw"))
  T.eq(L.format_map(L.flatten(f, p)), "dimmer,red,green,blue,white,strobe", "flatten restores the original order")
end


---------------------------------------------------------------------------------------------
T.section("extended range: hue / saturation / intensity / CCT")
do
  local ex = assert(L.compile({ channels = assert(L.parse_map("dimmer,cct,saturation,hue")) }, "extended"))
  T.ok(ex.supports_color and ex.supports_cct, "picker + temperature (CCT channel present)")
  local _, err = L.compile({ channels = L.parse_map("dimmer,hue") }, "extended")
  T.like(err or "", "needs Dimmer %(intensity%), Hue and Saturation", "refused without saturation")
  T.eq(L.type_by_label("Extended Range / High Color Gamut").id, "extended", "type label")
  T.eq(L.legacy_type("RGB + Tunable White").id, "rgb_tw", "old RGB + Tunable White label -> RGBWW")
  -- sRGB space: primaries land on hues 0/120/240 at full saturation; D65 is unsaturated.
  local function hs(x, y, sp) return C.xy_to_hs(x, y, sp) end
  local h, s = hs(0.64, 0.33); T.near(h, 0, 0.5, "sRGB red hue 0"); T.near(s, 1, 0.01, "sRGB red sat 1")
  h, s = hs(0.30, 0.60); T.near(h, 120, 0.5, "sRGB green hue 120"); T.near(s, 1, 0.01, "sRGB green sat 1")
  h, s = hs(0.15, 0.06); T.near(h, 240, 0.5, "sRGB blue hue 240")
  h, s = hs(0.3127, 0.3290); T.near(s, 0, 0.001, "D65 is unsaturated")
  -- The same space math reproduces the published sRGB matrix (catches a matrix bug).
  local M = C.space_matrix(C.SPACES.srgb)
  T.near(M[1][1], 3.2406, 0.002, "sRGB matrix r/X"); T.near(M[2][2], 1.8758, 0.002, "sRGB matrix g/Y")
  -- Wide gamut: sRGB green is NOT full saturation in Rec. 2020; Rec. 2020 green is.
  h, s = hs(0.30, 0.60, C.SPACES.rec2020)
  T.ok(s < 0.9, "sRGB green is inside Rec. 2020 (sat " .. s .. ")")
  h, s = hs(0.170, 0.797, C.SPACES.rec2020); T.near(s, 1, 0.01, "Rec. 2020 green: full saturation")
  -- Custom primaries parsing.
  T.ok(C.parse_primaries("0.7,0.29,0.17,0.79,0.13,0.05") ~= nil, "custom primaries parse")
  T.like(select(2, C.parse_primaries("0.7,0.29")) or "", "six numbers", "too few refused")
  T.like(select(2, C.parse_primaries("0.3,0.3,0.3,0.3,0.3,0.3")) or "", "triangle", "degenerate refused")
  -- Mix: colour -> hue/sat + CCT-in-colour value; CCT request -> sat 0 + CCT position.
  local m = C.mix(ex, { level = 100, x = 0.15, y = 0.06, mode = C.MODE_FULL }, { cct_in_color = 1 })
  T.near(m.hue, 240 / 360, 0.003, "blue -> hue 240/360"); T.near(m.saturation, 1, 0.01, "full sat")
  T.eq(m.cct, 1, "CCT channel at its colour-mode value"); T.near(m.dimmer, 1, 1e-9, "intensity")
  local off = C.mix(ex, { level = 100, x = 0.64, y = 0.33, mode = C.MODE_FULL }, { hue_offset = 30 })
  T.near(off.hue, 30 / 360, 0.003, "Hue Offset rotates the hue")
  local kx, ky = C.kelvin_to_xy(4600)
  local w = C.mix(ex, { level = 100, x = kx, y = ky, mode = C.MODE_CCT })
  T.eq(w.saturation, 0, "CCT request: saturation 0")
  T.near(w.cct, (4600 - 2700) / (6500 - 2700), 0.02, "CCT channel carries the temperature")
  local ex16 = assert(L.compile({ channels = L.parse_map("dimmer,hue,hue_fine,saturation") }, "extended"))
  T.eq(#ex16.pairs, 1, "16-bit hue fades as one pair")
end

---------------------------------------------------------------------------------------------
T.section("white mode and measured-emitter calibration")
do
  local rgbw = lay("red,green,blue,white", "rgbw")
  local D65 = { 0.3127, 0.3290 }
  local function full(m) return { m.red, m.green, m.blue, m.white } end
  -- Uncalibrated All Emitters: Control4's white part also on R=G=B.
  local w = C.mix(rgbw, { level = 100, x = D65[1], y = D65[2], mode = C.MODE_FULL }, { white_max = true })
  T.ok(w.red > 0.999 and w.green > 0.999 and w.blue > 0.999 and w.white > 0.999, "All Emitters: white = every channel full " .. T.show(full(w)))
  local std = C.mix(rgbw, { level = 100, x = D65[1], y = D65[2], mode = C.MODE_FULL })
  T.ok(std.red == 0 and std.white > 0.999, "White LED Only: white = W alone (as Control4)")
  for _, pt in ipairs({ { 0.64, 0.33 }, { 0.15, 0.06 }, { 0.30, 0.60 } }) do
    local a = C.mix(rgbw, { level = 100, x = pt[1], y = pt[2], mode = C.MODE_FULL })
    local b = C.mix(rgbw, { level = 100, x = pt[1], y = pt[2], mode = C.MODE_FULL }, { white_max = true })
    T.eq({ C.to_byte(a.red), C.to_byte(a.green), C.to_byte(a.blue), C.to_byte(a.white) },
      { C.to_byte(b.red), C.to_byte(b.green), C.to_byte(b.blue), C.to_byte(b.white) }, "All Emitters leaves saturated colour " .. pt[1] .. "," .. pt[2] .. " unchanged")
  end
  local pa = C.mix(rgbw, { level = 100, x = 0.28, y = 0.29, mode = C.MODE_FULL })
  local pb = C.mix(rgbw, { level = 100, x = 0.28, y = 0.29, mode = C.MODE_FULL }, { white_max = true })
  T.ok(pb.red + pb.green + pb.blue + pb.white > pa.red + pa.green + pa.blue + pa.white, "All Emitters: a pastel gets brighter")

  -- Parsing.
  T.ok(C.parse_emitter("0.695, 0.304, 210") ~= nil, "reading parses")
  T.like(select(2, C.parse_emitter("0.695,0.304")) or "", "three numbers", "two numbers refused")
  T.like(select(2, C.parse_emitter("1.2,0.3,10")) or "", "chromaticity", "x out of range refused")
  T.like(select(2, C.parse_emitter("0.3,0.3,0")) or "", "lux", "zero lux refused")

  -- Textbook emitters (sRGB primaries, W = D65 as bright as R+G+B): calibration reproduces the
  -- two white modes exactly.
  local nominal = { red = { x = 0.64, y = 0.33, Y = 0.2126 }, green = { x = 0.30, y = 0.60, Y = 0.7152 },
    blue = { x = 0.15, y = 0.06, Y = 0.0722 }, white = { x = 0.3127, y = 0.3290, Y = 1 } }
  local r, g, b, wl = C.solve_emitters(D65[1], D65[2], nominal, "white_led")
  T.ok(r < 1e-6 and g < 1e-6 and b < 1e-6 and math.abs(wl - 1) < 1e-6, "calibrated, White LED Only: D65 = W alone")
  r, g, b, wl = C.solve_emitters(D65[1], D65[2], nominal, "max")
  T.ok(math.min(r, g, b, wl) > 0.999, "calibrated, All Emitters: D65 = every emitter full")

  -- A 2700K W LED (Alcon-like) with real-ish LED primaries: every in-gamut colour lands on its
  -- xy in both modes, never past full, and All Emitters is never dimmer.
  local alcon = { red = { x = 0.695, y = 0.304, Y = 210 }, green = { x = 0.170, y = 0.700, Y = 640 },
    blue = { x = 0.135, y = 0.055, Y = 95 }, white = { x = 0.4600, y = 0.4110, Y = 820 } }
  local worst, over, dimmer = 0, 0, 0
  local targets = { D65, { 0.4600, 0.4110 }, { 0.3805, 0.3768 }, { 0.3460, 0.3590 }, { 0.30, 0.20 },
    { 0.25, 0.40 }, { 0.55, 0.35 }, { 0.20, 0.15 }, { 0.40, 0.50 } }
  for _, pt in ipairs(targets) do
    local lux = {}
    for _, mode in ipairs({ "white_led", "max" }) do
      local wr, wg, wb, ww, ok = C.solve_emitters(pt[1], pt[2], alcon, mode)
      T.ok(ok, mode .. " in gamut " .. pt[1] .. "," .. pt[2])
      for _, v in ipairs({ wr, wg, wb, ww }) do if v > 1 + 1e-9 or v < 0 then over = over + 1 end end
      T.near(math.max(wr, wg, wb, ww), 1, 1e-9, mode .. ": brightest emitter at full")
      local px, py, l = C.predict(alcon, wr, wg, wb, ww)
      worst = math.max(worst, math.abs(px - pt[1]), math.abs(py - pt[2]))
      lux[mode] = l
    end
    if lux.max < lux.white_led - 1e-6 then dimmer = dimmer + 1 end
  end
  T.ok(worst < 1e-6, "calibrated output lands on the requested xy (worst error " .. worst .. ")")
  T.eq(over, 0, "no emitter outside 0..full")
  T.eq(dimmer, 0, "All Emitters is never dimmer than White LED Only")
  r, g, b, wl = C.solve_emitters(0.4600, 0.4110, alcon, "white_led")
  T.ok(r < 1e-6 and g < 1e-6 and b < 1e-6 and wl > 0.999, "a white matching the W LED is the W LED alone")
  r, g, b, wl = C.solve_emitters(D65[1], D65[2], alcon, "white_led")
  T.ok(wl > 0.999 and b > 0.05, "D65 on a 2700K W LED: W full, blue added to correct it")
  local _, _, _, _, ok = C.solve_emitters(0.08, 0.85, alcon, "max")
  T.ok(not ok, "outside the gamut is reported")
  -- Through mix(): RGB-only calibration, and a temperature request keeps its exact xy.
  local rgb = lay("red,green,blue", "rgb")
  local m = C.mix(rgb, { level = 100, x = D65[1], y = D65[2], mode = C.MODE_FULL }, { calibration = { emit = alcon } })
  local px, py = C.predict(alcon, m.red, m.green, m.blue, 0)
  T.ok(math.abs(px - D65[1]) < 1e-6 and math.abs(py - D65[2]) < 1e-6, "RGB calibrated: D65 lands on D65")
  local kx, ky = C.kelvin_to_xy(2200)
  local mc = C.mix(rgbw, { level = 100, x = kx, y = ky, mode = C.MODE_CCT }, { calibration = { emit = alcon } })
  px, py = C.predict(alcon, mc.red, mc.green, mc.blue, mc.white)
  T.ok(math.abs(px - kx) < 1e-6, "calibrated 2200K preset lands on 2200K (not clamped to CCT Min)")
  local half = C.mix(rgbw, { level = 50, x = D65[1], y = D65[2], mode = C.MODE_FULL }, { calibration = { emit = alcon }, white_max = true })
  T.near(math.max(half.red, half.green, half.blue, half.white), 0.5, 1e-9, "calibrated output still dims")
end

---------------------------------------------------------------------------------------------
T.section("general emitter solver reproduces build 65's RGBW solver")
do
  -- Build 65's closed-form RGBW solver, kept verbatim as the reference.
  local function ref_xyz(e) return e.x / e.y * e.Y, e.Y, (1 - e.x - e.y) / e.y * e.Y end
  local function ref_xy(x, y) return x / y, 1, (1 - x - y) / y end
  local function ref_inverse3(m)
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
local function ref_solve(x, y, em, mode)
  local R, G, B = { ref_xyz(em.red) }, { ref_xyz(em.green) }, { ref_xyz(em.blue) }
  local inv = ref_inverse3({ { R[1], G[1], B[1] }, { R[2], G[2], B[2] }, { R[3], G[3], B[3] } })
  if not inv or not x or not y or y <= 0 then return 0, 0, 0, 0, false end
  local T = { ref_xy(x, y) }
  local function apply(v) -- inv * v
    return { inv[1][1] * v[1] + inv[1][2] * v[2] + inv[1][3] * v[3],
             inv[2][1] * v[1] + inv[2][2] * v[2] + inv[2][3] * v[3],
             inv[3][1] * v[1] + inv[3][2] * v[2] + inv[3][3] * v[3] }
  end
  local a = apply(T)                       -- RGB weights with no white
  local b = em.white and apply({ ref_xyz(em.white) }) or { 0, 0, 0 }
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

  local alcon = { red = { x = 0.695, y = 0.304, Y = 210 }, green = { x = 0.170, y = 0.700, Y = 640 },
    blue = { x = 0.135, y = 0.055, Y = 95 }, white = { x = 0.4600, y = 0.4110, Y = 820 } }
  local worst, tested = 0, 0
  for gx = 0.16, 0.66, 0.02 do
    for gy = 0.08, 0.68, 0.02 do
      for _, mode in ipairs({ "white_led", "max" }) do
        local a = { ref_solve(gx, gy, alcon, mode) }
        if a[5] then
          local b = { C.solve_emitters(gx, gy, alcon, mode) }
          tested = tested + 1
          for k = 1, 4 do worst = math.max(worst, math.abs(a[k] - b[k])) end
        end
      end
    end
  end
  T.ok(tested > 300, "compared " .. tested .. " in-gamut colours x 2 modes")
  T.ok(worst < 1e-6, "every drive level identical to build 65 (worst difference " .. worst .. ")")
end

---------------------------------------------------------------------------------------------
T.section("calibration: tunable white, multi-emitter, CCT channel, hue wheel, Duv")
do
  local function rd(x, y, Y) return { x = x, y = y, Y = Y } end
  -- Warm 2700K-ish and cool 6500K-ish LEDs, slightly off the locus as real ones are.
  local ww, cw = rd(0.4600, 0.4110, 900), rd(0.3130, 0.3370, 1000)
  local kw, kc = C.xy_to_kelvin(ww.x, ww.y), C.xy_to_kelvin(cw.x, cw.y)
  local worst = 0
  for _, k in ipairs({ 3000, 3500, 4000, 4500, 5000, 5600, 6000 }) do
    local a, c = C.solve_whites(k, ww, cw)
    local px, py = C.predict({ warm_white = ww, cool_white = cw }, { warm_white = a, cool_white = c })
    worst = math.max(worst, math.abs(C.xy_to_kelvin(px, py) - k))
    T.near(math.max(a, c), 1, 1e-9, k .. "K: stronger white at full")
  end
  T.ok(worst < 1, "measured whites hit the Kelvin asked for (worst " .. string.format("%.3f", worst) .. "K)")
  local a, c = C.solve_whites(2000, ww, cw)
  T.ok(a == 1 and c == 0, "below the warm LED: warm alone (" .. string.format("%.0f", kw) .. "K)")
  a, c = C.solve_whites(9000, ww, cw)
  T.ok(a == 0 and c == 1, "above the cool LED: cool alone (" .. string.format("%.0f", kc) .. "K)")

  -- Multi-emitter: R, G, B, amber, lime, white. Every in-gamut target lands exactly.
  local em = { red = rd(0.700, 0.299, 180), green = rd(0.170, 0.720, 520), blue = rd(0.135, 0.050, 90),
    amber = rd(0.575, 0.423, 400), lime = rd(0.410, 0.560, 900), white = rd(0.3800, 0.3770, 1100) }
  local list = {}
  for _, role in ipairs({ "red", "amber", "lime", "green", "blue", "white" }) do list[#list + 1] = { role = role, e = em[role] } end
  local miss, dimmer, over = 0, 0, 0
  for _, pt in ipairs({ { 0.3127, 0.3290 }, { 0.38, 0.377 }, { 0.45, 0.41 }, { 0.55, 0.40 }, { 0.30, 0.50 }, { 0.20, 0.20 }, { 0.62, 0.33 } }) do
    local lux = {}
    for _, mode in ipairs({ "white", "max" }) do
      local w, ok = C.solve_mix(pt[1], pt[2], list, mode)
      local px, py, l = C.predict(em, w)
      if not ok or math.abs(px - pt[1]) > 1e-6 or math.abs(py - pt[2]) > 1e-6 then miss = miss + 1 end
      for _, v in pairs(w) do if v < 0 or v > 1 + 1e-9 then over = over + 1 end end
      lux[mode] = l
    end
    if lux.max < lux.white - 1e-6 then dimmer = dimmer + 1 end
  end
  T.eq({ miss, over, dimmer }, { 0, 0, 0 }, "6 emitters: every target exact, nothing past full, All Emitters never dimmer")
  local w = C.solve_mix(0.3800, 0.3770, list, "white")
  T.ok(w.white > 0.999 and w.red < 1e-6 and w.amber < 1e-6, "the white LED's own colour is the white LED alone")
  local w2, ok2 = C.solve_mix(0.05, 0.80, list, "max")
  local bad = 0
  for _, v in pairs(w2) do if v < 0 or v > 1 then bad = bad + 1 end end
  T.ok(not ok2 and bad == 0, "out of gamut: reported, nearest reachable colour, nothing negative")

  -- CCT channel: a fixture whose channel is NOT linear in Kelvin.
  local tab = { { v = 0, k = 2650 }, { v = 64 / 255, k = 3000 }, { v = 128 / 255, k = 3700 }, { v = 191 / 255, k = 4800 }, { v = 1, k = 6400 } }
  local rt = 0
  for _, k in ipairs({ 2800, 3300, 4100, 5200, 6000 }) do
    rt = math.max(rt, math.abs(C.cct_from_channel(C.cct_lookup(k, tab), tab) - k))
  end
  T.ok(rt < 0.5, "CCT channel lookup round-trips through the measured table")
  T.near(C.cct_lookup(3700, tab), 128 / 255, 1e-9, "a measured point maps to its channel value")
  T.eq({ C.cct_lookup(2000, tab), C.cct_lookup(9000, tab) }, { 0, 1 }, "outside the measured range: the nearer end")

  -- Hue wheel: a fixture whose hue 0 is NOT red (rotated 30 deg) and whose edge is uneven.
  local wheel = { white = { x = 0.3127, y = 0.3290 }, points = {} }
  for i = 0, 11 do
    local h = i * 30
    local ang = math.rad(h + 30)
    local r = 0.20 + 0.05 * math.sin(math.rad(h * 2))
    wheel.points[#wheel.points + 1] = { h = h, x = 0.3127 + r * math.cos(ang), y = 0.3290 + r * math.sin(ang) }
  end
  local wr = 0
  for _, hs in ipairs({ { 10, 1 }, { 95, 0.5 }, { 200, 0.8 }, { 333, 0.3 }, { 359, 1 } }) do
    local x, y = C.wheel_forward(hs[1], hs[2], wheel)
    local h, sat = C.wheel_lookup(x, y, wheel)
    local dh = math.abs(h - hs[1]); dh = math.min(dh, 360 - dh)
    wr = math.max(wr, dh, math.abs(sat - hs[2]) * 100)
  end
  T.ok(wr < 1e-6, "hue wheel lookup inverts the measured wheel exactly")
  local h0, s0 = C.wheel_lookup(0.3127, 0.3290, wheel)
  T.eq(s0, 0, "the wheel's white is saturation 0")

  -- Duv: on the locus ~0, above positive (green), below negative (magenta).
  local lx, ly = C.kelvin_to_xy(4000)
  T.near(C.duv(lx, ly), 0, 0.001, "Planckian 4000K: Duv ~0")
  T.ok(C.duv(lx - 0.005, ly + 0.01) > 0 and C.duv(lx + 0.005, ly - 0.01) < 0, "Duv sign: above + / below -")
end

T.finish()
