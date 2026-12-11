-- scenarios.lua -- the BUILT drivers running together under c4sim (no controller, no node).
-- Run from dmx_drivers/ after ./build.sh:  luajit test/scenarios.lua
--
-- Every check reads the Art-Net bytes the node actually put on the wire, not driver internals,
-- wherever that is possible.

package.path = "common/?.lua;test/?.lua;" .. package.path

local T = require "testlib"
local Sim = require "c4sim"
local C = require "color"

local IP = "192.168.1.50"
-- The bench pars, as a light is now configured: a Fixture Type plus a channel map.
local MAP4 = "red,green,blue,white"
local MAP8 = "dimmer,red,green,blue,white,strobe,program,macro_speed"
local function par(map, extra)
  local p = { ["Fixture Type"] = "RGBW", ["Channel Map"] = map }
  for k, v in pairs(extra or {}) do p[k] = v end
  return p
end
local CK16 = "ColorKey MiniWash Quad 4 MKII (16ch) (unverified)"
local CK14 = "ColorKey MiniWash Quad 4 MKII (14ch) (unverified)"

local function rig(opts)
  opts = opts or {}
  local sim = Sim.new({ persist = opts.persist })
  local node = sim:load("artnet_node", 100, "Stage Node", { ["Node IP Address"] = IP })
  local par1 = sim:load("dmx_light", 201, "Par Left", par(MAP4, { ["Start Address"] = "1" }))
  local par2 = sim:load("dmx_light", 202, "Par Right", par(MAP8, { ["Start Address"] = "5" }))
  local mover = sim:load("dmx_mover", 301, "Mover", { ["Layout"] = CK16, ["Start Address"] = "20" })
  if opts.props then for dev, p in pairs(opts.props) do for k, v in pairs(p) do ({ par1 = par1, par2 = par2, mover = mover, node = node })[dev].env.Properties[k] = v end end end
  -- Bindings already exist when the project loads: OnBindingChanged does NOT fire for them.
  for _, f in ipairs({ par1, par2, mover }) do sim:bind(f, 1, node, 1, true) end
  if opts.node_first then
    sim:init(node); sim:init(par1); sim:init(par2); sim:init(mover)
  else
    sim:init(par1); sim:init(par2); sim:init(mover); sim:init(node)
  end
  sim:advance(100)
  return sim, node, par1, par2, mover
end

local function status(dev) return dev.env.Properties["Status"] end

-- Drivers pcall their handlers and log failures critically, so a thrown error never crashes a
-- test on its own. Every section ends by asserting nothing was logged as failed.
local SIMS = {}
local _new = Sim.new
Sim.new = function(...) local s = _new(...); SIMS[#SIMS + 1] = s; return s end
local function no_failures()
  local bad = {}
  for _, sim in ipairs(SIMS) do
    for _, d in pairs(sim.devices) do
      for _, line in ipairs(d.errorlog) do
        if line:find(" failed: ") then bad[#bad + 1] = d.name .. ": " .. line end
      end
    end
  end
  T.eq(bad, {}, "no command/property handler threw")
  SIMS = {}
end
local _section = T.section
T.section = function(name)
  if T.current then no_failures() end
  _section(name)
end
local _finish = T.finish
T.finish = function() no_failures(); _finish() end

---------------------------------------------------------------------------------------------
T.section("boot: fixtures load before the node")
do
  local sim, node, par1, par2, mover = rig()
  T.like(status(par1), "^OK: DMX 1%-4", "par1 registered")
  T.like(status(par2), "^OK: DMX 5%-12", "par2 registered")
  T.like(status(mover), "^OK: DMX 20%-35", "mover registered")
  T.like(status(node), "3 fixture%(s%)", "node counts 3 fixtures")
  T.like(node.env.Properties["Patch"], "DMX 20%-35  Mover", "patch lists the mover")
  local online = sim:last_notify(par1, "ONLINE_CHANGED")
  T.ok(online and online.params.STATE == true, "light_v2 told ONLINE")
  local f = sim:frame()
  T.ok(f ~= nil, "a frame was sent")
  T.eq({ f.net, f.subnet, f.universe }, { 0, 0, 0 }, "frame port address 0/0/0")
  T.eq(sim.packets[#sim.packets].ip, IP, "unicast to the node IP")
  T.eq(sim.packets[#sim.packets].kind, "UDP", "over UDP")
  T.eq(sim.packets[#sim.packets].port, 6454, "port 6454")
  T.eq(sim:slots(20, 35)[16], 0, "mover reset channel at its default")
  T.like(par1.errorlog[1], "loaded v0%.1%.0 %(build %d+, %x+%)", "build stamp logged unsilenceably")
  -- An UPDATE keeps stored property values: Driver Version must be written on every load.
  local sim2 = Sim.new()
  local stale = sim2:load("dmx_light", 299, "Stale", { ["Driver Version"] = "v0.1.0 (build 37, deadbeef)" })
  local nd = sim2:load("artnet_node", 199, "Stale Node", { ["Driver Version"] = "v0.1.0 (build 1, deadbeef)" })
  sim2:init(stale); sim2:init(nd)
  T.like(stale.env.Properties["Driver Version"], "^v0%.1%.0 %(build %d+, %x+%)$", "light: Driver Version rewritten on load")
  T.ok(not stale.env.Properties["Driver Version"]:find("deadbeef"), "light: the stale value is gone")
  T.ok(not nd.env.Properties["Driver Version"]:find("deadbeef"), "node: the stale value is gone")
end

T.section("boot: node loads first")
do
  local sim, node, par1, _, mover = rig({ node_first = true })
  T.like(status(par1), "^OK", "par1 registered")
  T.like(status(mover), "^OK", "mover registered")
end

---------------------------------------------------------------------------------------------
T.section("par: color and brightness reach the wire")
do
  local sim, node, par1 = rig()
  -- Color chosen while off is remembered and used when the light comes on.
  sim:proxy(par1, "SET_COLOR_TARGET", { LIGHT_COLOR_TARGET_X = 0.64, LIGHT_COLOR_TARGET_Y = 0.33, LIGHT_COLOR_TARGET_MODE = 0 })
  sim:advance(50)
  T.eq(sim:slots(1, 4), { 0, 0, 0, 0 }, "still dark while off")
  T.ok(sim:last_notify(par1, "LIGHT_COLOR_CHANGED") ~= nil, "color change notified while off")
  sim:proxy(par1, "SET_BRIGHTNESS_TARGET", { LIGHT_BRIGHTNESS_TARGET = 100, RATE = 0 })
  sim:advance(50)
  T.eq(sim:slots(1, 4), { 255, 0, 0, 0 }, "full red on a 4ch par (virtual dimmer)")
  -- D65 white: the white LED alone (Control4's RGBW behaviour).
  sim:proxy(par1, "SET_COLOR_TARGET", { LIGHT_COLOR_TARGET_X = 0.3127, LIGHT_COLOR_TARGET_Y = 0.3290, LIGHT_COLOR_TARGET_MODE = 0 })
  sim:advance(50)
  local s = sim:slots(1, 4)
  T.ok(s[4] >= 250 and s[1] <= 6 and s[2] <= 6 and s[3] <= 6, "white point -> white LED only " .. T.show(s))
  -- 50% on a virtual dimmer: linear, as Control4 (was a 2.2 curve before 2026-11-22).
  sim:proxy(par1, "SET_BRIGHTNESS_TARGET", { LIGHT_BRIGHTNESS_TARGET = 50, RATE = 0 })
  sim:advance(50)
  T.near(sim:slots(4, 4)[1], 128, 1, "50% = half output, linear as Control4")
  -- OFF
  sim:proxy(par1, "OFF", {})
  sim:advance(50)
  T.eq(sim:slots(1, 4), { 0, 0, 0, 0 }, "OFF -> dark")
  local changed = sim:last_notify(par1, "LIGHT_BRIGHTNESS_CHANGED")
  T.eq(changed.params.LIGHT_BRIGHTNESS_CURRENT, 0, "OFF notified")
end

T.section("par: fades run on the node, notifies bracket them")
do
  local sim, node, par1 = rig()
  sim:proxy(par1, "SET_COLOR_TARGET", { LIGHT_COLOR_TARGET_X = 0.3127, LIGHT_COLOR_TARGET_Y = 0.3290, LIGHT_COLOR_TARGET_MODE = 0 })
  sim:set_property(par1, "Dimming Curve", "1.0 (linear)")
  sim:clear(par1)
  local t0 = sim.clock
  sim:proxy(par1, "SET_BRIGHTNESS_TARGET", { LIGHT_BRIGHTNESS_TARGET = 100, RATE = 2000 })
  local changing = sim:notifies(par1, "LIGHT_BRIGHTNESS_CHANGING")
  T.eq(#changing, 1, "one CHANGING at the start")
  T.eq(changing[1].params.RATE, 2000, "CHANGING carries the rate")
  sim:advance(1000)
  local mid = sim:slots(4, 4)[1]
  T.near(mid, 128, 12, "halfway through a 2 s fade")
  T.eq(#sim:notifies(par1, "LIGHT_BRIGHTNESS_CHANGED"), 0, "no CHANGED mid-fade (no level streaming)")
  sim:advance(1100)
  T.eq(sim:slots(4, 4)[1], 255, "fade complete")
  T.eq(#sim:notifies(par1, "LIGHT_BRIGHTNESS_CHANGED"), 1, "exactly one CHANGED at the end")
  -- Frame-rate cap: a 2 s fade at 30 fps is at most ~61 frames, plus keepalives.
  local frames = sim:packets_between(t0, t0 + 2000)
  T.ok(frames <= 64, "frame rate capped during the fade (" .. frames .. " frames in 2 s)")
  T.ok(frames >= 40, "fade actually streamed frames (" .. frames .. ")")
end

T.section("par: hold-to-ramp from a keypad button link")
do
  local sim, node, par1 = rig()
  sim:proxy(par1, "SET_COLOR_TARGET", { LIGHT_COLOR_TARGET_X = 0.3127, LIGHT_COLOR_TARGET_Y = 0.3290, LIGHT_COLOR_TARGET_MODE = 0 })
  sim:clear(par1)
  sim:proxy(par1, "BUTTON_ACTION", { BUTTON_ID = 0, ACTION = 1 })  -- press TOP
  T.eq(sim:last_notify(par1, "BUTTON_ACTION").params.ACTION, 1, "press echoed to the proxy")
  sim:advance(250 + 2500)                                          -- debounce, then half a 5 s hold
  sim:proxy(par1, "BUTTON_ACTION", { BUTTON_ID = 0, ACTION = 0 })  -- release (hold)
  local lvl = sim:last_notify(par1, "LIGHT_BRIGHTNESS_CHANGED").params.LIGHT_BRIGHTNESS_CURRENT
  T.ok(lvl >= 40 and lvl <= 60, "hold stopped midway (" .. tostring(lvl) .. "%)")
  sim:advance(3000)
  T.eq(sim:last_notify(par1, "LIGHT_BRIGHTNESS_CHANGED").params.LIGHT_BRIGHTNESS_CURRENT, lvl, "stays where it stopped")
  -- A click on BOTTOM turns it off.
  sim:proxy(par1, "BUTTON_ACTION", { BUTTON_ID = 1, ACTION = 1 })
  sim:advance(100)
  sim:proxy(par1, "BUTTON_ACTION", { BUTTON_ID = 1, ACTION = 2 })
  sim:advance(1000)
  T.eq(sim:slots(1, 4), { 0, 0, 0, 0 }, "click BOTTOM -> off")
end

T.section("par: button LED colors (device screen + linked keypad)")
do
  local sim, node, par1 = rig()
  -- A keypad bound to the par's Toggle Button Link (provider 302).
  local keypad = { id = 900, name = "keypad", errorlog = {}, printed = {}, notifies = {} }
  sim.devices[900] = keypad
  sim.bindings[#sim.bindings + 1] = { consumer = 900, cbinding = 1, provider = par1.id, pbinding = 302 }
  local function sent(binding, cmd)
    local last
    for _, n in ipairs(par1.notifies) do if n.binding == binding and n.cmd == cmd then last = n end end
    return last
  end
  local function info(id)
    local last
    for _, n in ipairs(par1.notifies) do
      if n.binding == 5001 and n.cmd == "BUTTON_INFO" and tonumber(n.params.BUTTON_ID) == id then last = n end
    end
    return last and last.raw   -- hex colors are strings on the wire (raw, not number-normalised)
  end
  sim:clear(par1)
  sim:call(par1, "ReceivedFromProxy", 5001, "SET_BUTTON_COLOR", { BUTTON_ID = "2", ON_COLOR = "ff8800", OFF_COLOR = "001122" })
  T.eq(info(2).ON_COLOR, "ff8800", "SET_BUTTON_COLOR reported to the proxy (device screen)")
  T.eq(info(2).CURRENT_COLOR, "001122", "light off -> Toggle shows its OFF color")
  T.eq(sent(302, "BUTTON_COLORS").raw.ON_COLOR, "ff8800", "colors pushed down the linked Toggle Button Link")
  T.eq(sent(302, "MATCH_LED_STATE").params.STATE, false, "linked LED told the load is off")
  T.ok(not sent(300, "BUTTON_COLORS"), "nothing sent down an unbound link")
  sim:clear(par1)
  sim:proxy(par1, "ON")
  sim:advance(1000)
  T.eq(sent(302, "MATCH_LED_STATE").params.STATE, true, "linked LED follows the load on")
  T.eq(info(2).CURRENT_COLOR, "ff8800", "device screen Toggle shows its ON color")
  T.eq(info(1).CURRENT_COLOR, "000000", "Off button is dark while the load is on (lit blue only when off)")
  sim:clear(par1)
  sim:call(par1, "ReceivedFromProxy", 302, "REQUEST_BUTTON_COLORS", {})
  T.eq(sent(302, "BUTTON_COLORS").raw.OFF_COLOR, "001122", "keypad request answered on its own link")
  -- Colors survive a reload.
  sim:call(par1, "ReceivedFromProxy", 5001, "SET_BUTTON_COLOR", { BUTTON_ID = "0", ON_COLOR = "#00FF00" })
  T.eq(info(0).ON_COLOR, "00ff00", "hex normalised")
  sim:call(par1, "ReceivedFromProxy", 5001, "SET_BUTTON_COLOR", { BUTTON_ID = "0", ON_COLOR = "nonsense" })
  T.eq(info(0).ON_COLOR, "00ff00", "invalid color ignored, previous kept")
end

T.section("par: 8ch layout, Extras and the real dimmer channel")
do
  local sim, node, _, par2 = rig()
  sim:proxy(par2, "SET_COLOR_TARGET", { LIGHT_COLOR_TARGET_X = 0.15, LIGHT_COLOR_TARGET_Y = 0.06, LIGHT_COLOR_TARGET_MODE = 0 })
  sim:proxy(par2, "SET_BRIGHTNESS_TARGET", { LIGHT_BRIGHTNESS_TARGET = 40, RATE = 0 })
  sim:advance(50)
  local s = sim:slots(5, 12)
  T.eq(s[1], 102, "dimmer channel carries brightness (40% linear)")
  T.ok(s[4] >= 250 and s[2] <= 4, "blue at full chroma behind the dimmer")
  local setup = sim:last_notify(par2, "EXTRAS_SETUP_CHANGED")
  T.ok(setup ~= nil, "Extras setup sent")
  T.like(setup.params.XML, 'id="r_strobe"', "strobe slider on the Extras tab")
  T.like(setup.params.XML, 'id="r_program"', "program list on the Extras tab")
  local caps = sim:last_notify(par2, "DYNAMIC_CAPABILITIES_CHANGED").params
  T.eq(caps.has_extras, true, "has_extras set from the layout")
  T.eq(caps.supports_color, true, "color capability")
  sim:proxy(par2, "EXTRA_r_strobe", { value = "200" })
  sim:advance(50)
  T.eq(sim:slots(10, 10)[1], 200, "Extras strobe slider reaches channel 6")
  T.like(sim:last_notify(par2, "EXTRAS_STATE_CHANGED").params.XML, 'id="r_strobe" value="200"', "Extras change echoed (UI reverts after 10 s otherwise)")
  sim:command(par2, "Restore Control Defaults", {})
  sim:advance(50)
  T.eq(sim:slots(10, 10)[1], 0, "Restore Control Defaults")
  sim:command(par2, "Set Control", { Control = "Strobe/Shutter", Value = 77 })
  sim:advance(50)
  T.eq(sim:slots(10, 10)[1], 77, "Set Control programming command")
  -- 4ch par: no Extras at all.
  local _, _, par1 = rig()
end

---------------------------------------------------------------------------------------------
T.section("fixture types: how a light maps onto Control4's controls")
do
  local function caps(dev) return dev.env and nil end
  local function lastcaps(sim, dev)
    local n = sim:last_notify(dev, "DYNAMIC_CAPABILITIES_CHANGED")
    return n and n.params or {}
  end
  local sim = Sim.new()
  local node = sim:load("artnet_node", 100, "Stage Node", { ["Node IP Address"] = IP })
  local function light(id, props, start)
    props["Start Address"] = tostring(start)
    local d = sim:load("dmx_light", id, "L" .. id, props)
    sim:bind(d, 1, node, 1, true)
    return d
  end
  -- An installed project from before the redesign: old type label, map in the Channel Map text.
  local old = light(501, { ["Fixture Type"] = "Color Par / Wash", ["Channel Map"] = "dimmer,red,green,blue,white" }, 1)
  local olddim = light(502, { ["Fixture Type"] = "Dimmer", ["Channel Map"] = "dimmer" }, 10)
  -- A brand-new fixture: nothing set.
  local fresh = light(503, {}, 20)
  local manual = light(504, { ["Fixture Type"] = "Manual Color", ["Channel Map"] = "dimmer,red,green,blue,white,amber" }, 30)
  local onoff = light(505, { ["Fixture Type"] = "Single Color (On/Off)", ["Channel Map"] = "dimmer" }, 40)
  for _, d in ipairs({ old, olddim, fresh, manual, onoff }) do sim:init(d) end
  sim:init(node)
  sim:advance(100)

  T.eq(old.env.Properties["Fixture Type"], "RGBW", "old 'Color Par / Wash' with a white channel becomes RGBW")
  T.eq(old.env.Properties["Channel Map"], "dimmer,red,green,blue,white", "...and keeps its channel map")
  T.like(status(old), "^OK", "...and still outputs")
  T.eq(olddim.env.Properties["Fixture Type"], "Single Color Dimmable", "old 'Dimmer' becomes Single Color Dimmable")
  T.eq(fresh.env.Properties["Fixture Type"], "RGBW", "new fixture defaults to RGBW")
  T.eq(fresh.env.Properties["Channel Map"], "red,green,blue,white", "...with the RGBW starting map")

  -- RGBW: colour picker only, as Control4's own DMX Light (Dave, 2026-11-18; replaces 2026-10-10).
  local c = lastcaps(sim, old)
  -- Every capability update restates the rate ranges (proxy defaults are a 0-0 range, which made
  -- Composer throw "default color rate out of range").
  for _, d in ipairs({ old, olddim, fresh, manual, onoff }) do
    local k = sim:last_notify(d, "DYNAMIC_CAPABILITIES_CHANGED").raw
    T.ok(k.color_rate_behavior == "2" and k.color_rate_max == "6553500" and k.brightness_rate_max == "6553500",
      d.name .. ": rate ranges sent with capabilities")
  end
  T.eq(c.supports_color, true, "RGBW: color picker")
  T.eq(c.on_off, true, "On/Off declared in the capability update (switch + scene OFF)")
  local xml = assert(io.open("build/dmx_light/driver.xml")):read("*a")
  T.ok(xml:find("<on_off>True</on_off>", 1, true) ~= nil, "and statically in driver.xml")
  local mxml = assert(io.open("build/dmx_mover/driver.xml")):read("*a")
  T.ok(mxml:find("<on_off>True</on_off>", 1, true) ~= nil, "mover declares On/Off too")
  T.eq(c.supports_color_correlated_temperature, false, "RGBW: no temperature slider (as Control4)")
  sim:proxy(old, "SET_COLOR_TARGET", { LIGHT_COLOR_TARGET_X = 0.4578, LIGHT_COLOR_TARGET_Y = 0.4101, LIGHT_COLOR_TARGET_MODE = 1 })
  sim:proxy(old, "SET_LEVEL", { LEVEL = 100 })
  sim:advance(200)
  local w = sim:slots(1, 5)
  T.ok(w[1] == 255 and w[5] > 0, "RGBW: a stray 2700K request (old scene) still drives dimmer + white")

  -- Manual Color: no picker; brightness drives only the Dimmer; color channels are Extras.
  c = lastcaps(sim, manual)
  T.eq(c.supports_color, false, "Manual Color: no color picker")
  T.eq(c.supports_color_correlated_temperature, false, "Manual Color: no temperature slider")
  T.eq(c.has_extras, true, "Manual Color: Extras tab")
  sim:proxy(manual, "SET_LEVEL", { LEVEL = 100 })
  sim:advance(200)
  T.eq(table.concat(sim:slots(30, 35), ","), "255,0,0,0,0,0", "brightness moves the Dimmer only")
  sim:command(manual, "Set Control", { Control = "Red", Value = 200 })
  sim:command(manual, "Set Control", { Control = "Amber", Value = 90 })
  sim:advance(100)
  T.eq(table.concat(sim:slots(30, 35), ","), "255,200,0,0,0,90", "color channels set by hand, as Extras")
  sim:set_property(manual, "Channel Map", "red,green,blue")
  T.like(status(manual), "Manual Color needs a Dimmer channel", "Manual Color without a Dimmer is refused")

  -- On/Off: a switch. Any level is full, nothing fades.
  c = lastcaps(sim, onoff)
  T.eq(c.dimmer, false, "On/Off: no dimmer slider")
  sim:proxy(onoff, "RAMP_TO_LEVEL", { LEVEL = 30, TIME = 5000 })
  sim:advance(100)
  T.eq(sim:slots(40, 40)[1], 255, "On/Off: any level is full, immediately")
  sim:proxy(onoff, "OFF")
  sim:advance(100)
  T.eq(sim:slots(40, 40)[1], 0, "On/Off: off")

  -- Changing type: keep the map when it fits, else start from the new type's map.
  sim:set_property(old, "Fixture Type", "Manual Color")
  T.eq(old.env.Properties["Channel Map"], "dimmer,red,green,blue,white", "map kept when it fits the new type")
  sim:set_property(fresh, "Fixture Type", "Manual Color")
  T.eq(fresh.env.Properties["Channel Map"], "dimmer,red,green,blue,white", "RGBW map with no Dimmer -> Manual Color's starting map")
  sim:set_property(fresh, "Fixture Type", "Tunable White")
  T.eq(fresh.env.Properties["Channel Map"], "warm_white,cool_white", "incompatible map -> Tunable White's starting map")
  c = lastcaps(sim, fresh)
  T.eq(c.supports_color, false, "Tunable White: no color picker")
  T.eq(c.supports_color_correlated_temperature, true, "Tunable White: temperature slider")
  sim:set_property(fresh, "Fixture Type", "RGBWW")
  T.eq(fresh.env.Properties["Channel Map"], "red,green,blue,warm_white,cool_white", "RGB + Tunable White starting map")
  c = lastcaps(sim, fresh)
  T.eq(c.supports_color and c.supports_color_correlated_temperature, true, "RGB + Tunable White: picker and temperature")
end

---------------------------------------------------------------------------------------------
T.section("Extras: XML shape and the UI asking for it")
do
  local sim, node, par1, par2 = rig()
  local xml = sim:last_notify(par2, "EXTRAS_SETUP_CHANGED").params.XML
  T.like(xml, "<buttontext>Restore</buttontext>", "button text is a child element (Snap One sample)")
  T.ok(not xml:find('buttontext="'), "no buttontext attribute")
  T.like(xml, '<object type="slider" id="r_strobe"[^>]* min="0" max="255"', "slider range as attributes")
  T.like(xml, "<min>0</min><max>255</max><resolution>1</resolution>", "...and as child elements")
  T.ok(not status(par1):find("verified"), "no 'unverified layout' note on a channel-map light")
  sim:clear(par2)
  sim:call(par2, "ReceivedFromProxy", 5001, "GET_EXTRAS_SETUP", {})
  T.ok(sim:last_notify(par2, "EXTRAS_SETUP_CHANGED") ~= nil, "GET_EXTRAS_SETUP answered even when unchanged")
  T.ok(sim:last_notify(par2, "EXTRAS_STATE_CHANGED") ~= nil, "...with the current state")
  sim:action(par2, "SHOW_PROXY_CAPS")
  local log = table.concat(par2.errorlog, "\n")
  T.like(log, "proxy 202 holds: <DynamicCapabilities>.*<has_extras>true</has_extras>", "Show Proxy Capabilities reads the proxy variable")
  T.like(log, "last sent: .*has_extras=true", "...next to what the driver sent")
end

---------------------------------------------------------------------------------------------
T.section("configuration errors: refused, reverted, explained")
do
  local sim, node, par1, par2 = rig()
  sim:set_property(par2, "Start Address", "510")
  T.eq(par2.env.Properties["Start Address"], "5", "overflowing start address reverted")
  T.like(status(par2), "Start Address 510 refused: .*would end at 517", "status explains the overflow")
  T.like(par2.errorlog[#par2.errorlog], "Start Address 510 refused", "logged through the unsilenceable path")
  T.like(status(par2), "still running the previous layout", "still outputting")

  sim:set_property(par1, "Channel Map", "dimmer,red,green,bogus")
  T.like(status(par1), "unknown function 'bogus'", "bad channel map explained")
  T.eq(par1.env.Properties["Channel Map"], MAP4, "map reverted after a bad edit")

  sim:set_property(par1, "Channel Map", "dimmer,red,green,blue,white")
  -- A plain fixture is ONE pixel (2026-12-11): the colour run is the emitter set, the dimmer an
  -- Other Channel before it.
  T.eq({ par1.env.Properties["Channel Count"], par1.env.Properties["Other Channels Before Pixels"],
    par1.env.Properties["Pixel Count"], par1.env.Properties["Channels Per Pixel"] }, { "1", "1", "1", "4" },
    "pasted map: 1 other channel (before) + one pixel of 4 emitters")
  T.eq({ par1.env.Properties["Channel 1 Function"], par1.env.Properties["Pixel Channel 4 Function"] },
    { "Dimmer", "White" }, "dimmer in Other Channels, white the 4th emitter")
  T.eq(par1.env.Properties["Footprint"], "DMX 1-5 (5 ch)", "footprint updated")
  T.like(node.env.Properties["Patch"], "DMX 1%-5  Par Left", "node re-registered the new footprint")
  T.like(status(par1), "^OK", "custom layout running")

  -- The Channel Map a fixture loaded with fills in the per-channel settings.
  -- An 8ch par loaded from an older version: emitters split out, the rest Other Channels.
  T.eq(par2.env.Properties["Channel Count"], "4", "other channels from the loaded map (dimmer, strobe, program, speed)")
  T.eq(par2.env.Properties["Channel 2 Function"], "Strobe/Shutter", "per-channel property seeded")
  T.eq(par2.env.Properties["Other Channels Before Pixels"], "1", "dimmer before the emitters, the rest after")
  T.ok(not par2.hidden["Channel 4 Function"] and par2.hidden["Channel 5 Function"], "only the used channel properties are shown")
  T.eq(par2.env.Properties["Channel Map"], "dimmer,red,green,blue,white,strobe,program,macro_speed", "map text unchanged by the split")

  -- Editing one channel updates the map mirror.
  sim:set_property(par2, "Channel 4 Function", "Unused")
  T.eq(par2.env.Properties["Channel Map"], "dimmer,red,green,blue,white,strobe,program,unused", "map mirrors a channel edit")

  -- A pan channel is not available on a par; the running layout stays.
  sim:set_property(par2, "Channel Map", "dimmer,pan")
  T.like(status(par2), "'Pan' is not available for Fixture Type RGBW", "type restrictions enforced")

  -- No node bound.
  local sim2 = Sim.new()
  local lonely = sim2:load("dmx_light", 400, "Lonely Par", par(MAP4))
  sim2:init(lonely)
  T.like(status(lonely), "nothing bound %(Connections: bind this fixture.s .Art%-Net Node. input", "unbound fixture says so")
  T.like(lonely.errorlog[#lonely.errorlog], "nothing bound %(Connections: bind this fixture.s .Art%-Net Node. input", "...unsilenceably")
  local claimed = false
  for _, n in ipairs(sim2:notifies(lonely, "ONLINE_CHANGED")) do if n.params.STATE == true then claimed = true end end
  T.ok(not claimed, "never claimed online")
end

---------------------------------------------------------------------------------------------
T.section("overlap policy")
do
  local sim, node, par1, par2, mover = rig()
  local par3 = sim:load("dmx_light", 203, "Par Twin", par(MAP4, { ["Start Address"] = "1" }))
  sim:init(par3)
  sim:bind(par3, 1, node, 1)
  sim:advance(50)
  T.like(status(par3), "^OK.*shares channels with 'Par Left'", "twin par shares, and is told")
  T.like(status(par1), "shares channels with 'Par Twin'", "the incumbent is told too")
  sim:proxy(par1, "SET_COLOR_TARGET", { LIGHT_COLOR_TARGET_X = 0.64, LIGHT_COLOR_TARGET_Y = 0.33, LIGHT_COLOR_TARGET_MODE = 0 })
  sim:proxy(par1, "ON", {})
  sim:proxy(par3, "SET_COLOR_TARGET", { LIGHT_COLOR_TARGET_X = 0.15, LIGHT_COLOR_TARGET_Y = 0.06, LIGHT_COLOR_TARGET_MODE = 0 })
  sim:proxy(par3, "ON", {})
  sim:advance(50)
  local s = sim:slots(1, 4)
  T.ok(s[1] == 255 and s[3] == 255, "HTP merge: red from one, blue from the other " .. T.show(s))

  local mover2 = sim:load("dmx_mover", 302, "Mover Two", { ["Layout"] = CK16, ["Start Address"] = "30" })
  sim:init(mover2)
  sim:bind(mover2, 1, node, 1)
  sim:advance(50)
  T.like(status(mover2), "NOT OUTPUTTING: REFUSED: overlaps moving fixture 'Mover'", "overlapping mover refused")
  T.like(status(mover), "^OK", "the incumbent keeps running")
  local off = sim:last_notify(mover2, "ONLINE_CHANGED")
  T.ok(off == nil or off.params.STATE == false, "refused mover's load is not online")
  sim:proxy(mover2, "ON", {})
  sim:advance(50)
  T.eq(sim:slots(36, 45), { 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 }, "refused mover outputs nothing past the incumbent")
  T.like(node.env.Properties["Status"], "1 REFUSED", "node status counts the refusal")

  -- A par that lands on the mover is refused too.
  local par4 = sim:load("dmx_light", 204, "Stray Par", par(MAP4, { ["Start Address"] = "22" }))
  sim:init(par4)
  sim:bind(par4, 1, node, 1)
  sim:advance(50)
  T.like(status(par4), "REFUSED: overlaps moving fixture 'Mover'", "par on a mover's channels refused")

  -- Move the incumbent away: the refused mover takes over.
  sim:set_property(mover, "Start Address", "100")
  sim:advance(50)
  T.like(status(mover2), "^OK: DMX 30%-45", "refused mover accepted once the conflict is gone")
end

---------------------------------------------------------------------------------------------
T.section("mover: position")
do
  local sim, node, _, _, mover = rig()
  local base = 20
  sim:proxy(mover, "EXTRA_p_pan", { value = "25" })
  sim:advance(300)
  local s = sim:slots(base, base + 3)
  local pan16 = s[1] * 256 + s[2]
  T.near(pan16, 0.25 * 65535, 1, "pan 25% as 16-bit coarse+fine")
  T.like(sim:last_notify(mover, "EXTRAS_STATE_CHANGED").params.XML, 'id="p_pan" value="25"', "pan slider echoed")
  sim:proxy(mover, "EXTRA_p_tilt", { value = "80" })
  sim:advance(300)
  s = sim:slots(base, base + 3)
  T.near(s[3] * 256 + s[4], 0.80 * 65535, 1, "tilt 80%")

  -- Nudge (default Medium 2%).
  sim:proxy(mover, "EXTRA_a_right", { value = "" })
  sim:advance(300)
  s = sim:slots(base, base + 3)
  T.near(s[1] * 256 + s[2], 0.27 * 65535, 2, "nudge right 2%")

  -- Soft limits clamp everything, including what is already set.
  sim:set_property(mover, "Pan Min (%)", "40")
  sim:advance(600)
  s = sim:slots(base, base + 3)
  T.near(s[1] * 256 + s[2], 0.40 * 65535, 2, "soft limit pulls pan to 40%")
  sim:command(mover, "Set Position", { ["Pan %"] = 10, ["Tilt %"] = 50, ["Fade (s)"] = 0 })
  sim:advance(50)
  s = sim:slots(base, base + 3)
  T.near(s[1] * 256 + s[2], 0.40 * 65535, 2, "programming cannot pass the soft limit")

  sim:command(mover, "Home Position", {})
  sim:advance(1000)
  s = sim:slots(base, base + 3)
  T.near(s[1] * 256 + s[2], 0.70 * 65535, 2, "Home = centre of the 40-100 window")

  -- Invert
  sim:set_property(mover, "Invert Tilt", "Yes")
  sim:advance(600)
  s = sim:slots(base, base + 3)
  T.near(s[3] * 256 + s[4], 0.50 * 65535, 2, "inverted tilt at 50% is still 50%")
  sim:command(mover, "Set Position", { ["Pan %"] = 70, ["Tilt %"] = 20, ["Fade (s)"] = 0 })
  sim:advance(50)
  s = sim:slots(base, base + 3)
  T.near(s[3] * 256 + s[4], 0.80 * 65535, 2, "inverted tilt 20% -> 80% on the wire")

  -- 16-bit fade: coarse never leads fine.
  sim:set_property(mover, "Invert Tilt", "No")
  sim:command(mover, "Set Position", { ["Pan %"] = 40, ["Tilt %"] = 0, ["Fade (s)"] = 0 })
  sim:advance(50)
  sim:command(mover, "Set Position", { ["Pan %"] = 100, ["Tilt %"] = 0, ["Fade (s)"] = 2 })
  sim:advance(1000)
  s = sim:slots(base, base + 1)
  T.near(s[1] * 256 + s[2], 0.70 * 65535, 400, "pan fade halfway is halfway in 16 bits")
end

T.section("mover: color on the native light, speed and reset")
do
  local sim, node, _, _, mover = rig()
  local base = 20
  sim:proxy(mover, "SET_COLOR_TARGET", { LIGHT_COLOR_TARGET_X = 0.30, LIGHT_COLOR_TARGET_Y = 0.60, LIGHT_COLOR_TARGET_MODE = 0 })
  sim:proxy(mover, "SET_BRIGHTNESS_TARGET", { LIGHT_BRIGHTNESS_TARGET = 100, RATE = 0 })
  sim:advance(50)
  local s = sim:slots(base, base + 15)
  T.eq(s[6], 255, "mover dimmer (ch 6) at full")
  T.ok(s[9] >= 250 and s[8] <= 5 and s[10] <= 5, "green on ch 9 " .. T.show(s))
  local setup = sim:last_notify(mover, "EXTRAS_SETUP_CHANGED").params.XML
  T.like(setup, '<section label="Position">.*id="p_pan".*id="r_pt_speed"', "Position section: sliders then speed")
  T.like(setup, '<section label="Presets">', "Presets section")
  T.like(setup, 'id="r_movement_macro".-<item text="Auto %(fast%)"', "stepped role shown as named steps")
  sim:proxy(mover, "EXTRA_r_movement_macro", { value = "2" })
  sim:advance(50)
  T.eq(sim:slots(base + 11, base + 11)[1], 16, "named step sends the low end of its range")
  sim:clear(mover)
  sim:action(mover, "RESET_MOTORS")
  sim:advance(50)
  T.eq(sim:slots(base + 15, base + 15)[1], 255, "reset value while resetting")
  T.eq(mover.events[1], "Reset Started", "Reset Started event")
  sim:advance(5100)
  T.eq(sim:slots(base + 15, base + 15)[1], 0, "reset channel back to default after the hold")
  T.eq(mover.events[2], "Reset Finished", "Reset Finished event")
end

---------------------------------------------------------------------------------------------
T.section("mover: presets")
do
  local sim, node, _, _, mover = rig()
  local base = 20
  local M = mover.env.DMX_MOVER
  sim:command(mover, "Set Position", { ["Pan %"] = 30, ["Tilt %"] = 60, ["Fade (s)"] = 0 })
  sim:proxy(mover, "SET_COLOR_TARGET", { LIGHT_COLOR_TARGET_X = 0.64, LIGHT_COLOR_TARGET_Y = 0.33, LIGHT_COLOR_TARGET_MODE = 0 })
  sim:proxy(mover, "SET_BRIGHTNESS_TARGET", { LIGHT_BRIGHTNESS_TARGET = 80, RATE = 0 })
  sim:proxy(mover, "EXTRA_r_strobe", { value = "33" })
  sim:advance(50)
  local saved = sim:slots(base, base + 15)
  -- Save from the Extras tab: slot 1, a name, Everything.
  sim:proxy(mover, "EXTRA_ps_slot", { value = "1" })
  sim:proxy(mover, "EXTRA_ps_name", { value = "Stage Left" })
  sim:proxy(mover, "EXTRA_ps_mode", { value = "3" })
  sim:proxy(mover, "EXTRA_a_save", { value = "" })
  T.eq(M.presets:get(1).name, "Stage Left", "preset saved with its name")
  T.like(mover.env.Properties["Selected Preset"], "^1: Stage Left", "Composer preset list refreshed")

  -- Change everything, then recall.
  sim:command(mover, "Set Position", { ["Pan %"] = 90, ["Tilt %"] = 10, ["Fade (s)"] = 0 })
  sim:proxy(mover, "SET_COLOR_TARGET", { LIGHT_COLOR_TARGET_X = 0.15, LIGHT_COLOR_TARGET_Y = 0.06, LIGHT_COLOR_TARGET_MODE = 0 })
  sim:proxy(mover, "OFF", {})
  sim:proxy(mover, "EXTRA_r_strobe", { value = "0" })
  sim:advance(50)
  sim:clear(mover)
  sim:command(mover, "Recall Preset", { Preset = "1: Stage Left", ["Fade (s)"] = 0 })
  sim:advance(50)
  T.eq(sim:slots(base, base + 15), saved, "recall restores every channel exactly")
  T.eq(mover.events[1], "Preset Recalled", "Preset Recalled event")
  T.eq(mover.variables.CURRENT_PRESET, "1", "CURRENT_PRESET variable")
  T.eq(mover.variables.CURRENT_PRESET_NAME, "Stage Left", "CURRENT_PRESET_NAME variable")
  T.eq(sim:last_notify(mover, "LIGHT_BRIGHTNESS_CHANGED").params.LIGHT_BRIGHTNESS_CURRENT, 80, "the light load reflects the recalled level")

  -- Position-only preset leaves color alone.
  sim:command(mover, "Set Position", { ["Pan %"] = 10, ["Tilt %"] = 10, ["Fade (s)"] = 0 })
  sim:proxy(mover, "EXTRA_ps_slot", { value = "2" })
  sim:proxy(mover, "EXTRA_ps_mode", { value = "1" })
  sim:proxy(mover, "EXTRA_a_save", { value = "" })
  sim:proxy(mover, "OFF", {})
  sim:command(mover, "Recall Preset", { Preset = "2: Preset 2", ["Fade (s)"] = 0 })
  sim:advance(50)
  T.eq(sim:slots(base + 5, base + 5)[1], 0, "position-only preset did not turn the light on")

  -- Recall on a different layout: the fine channels are skipped, the rest applies.
  sim:set_property(mover, "Layout", CK14)
  sim:advance(50)
  sim:command(mover, "Recall Preset", { Preset = "1: Stage Left", ["Fade (s)"] = 0 })
  sim:advance(50)
  local s14 = sim:slots(base, base + 13)
  T.near(s14[1], saved[1], 1, "pan coarse on the 14ch layout")
  T.eq(s14[5], 33, "strobe (ch 5 on 14ch) restored")

  -- Export / import round trip.
  sim:action(mover, "EXPORT_PRESETS")
  local json = mover.env.Properties["Presets Export/Import"]
  T.like(json, '"Stage Left"', "export writes JSON")
  sim:action(mover, "DELETE_PRESET")          -- deletes the selected slot (1)
  T.eq(M.presets:get(1), nil, "deleted")
  sim:set_property(mover, "Presets Export/Import", json)
  T.eq(M.presets:get(1).name, "Stage Left", "import restores")
  T.eq(mover.env.Properties["Presets Export/Import"], "", "import field cleared after use")
  sim:set_property(mover, "Presets Export/Import", "{broken")
  T.like(mover.errorlog[#mover.errorlog], "Presets Import: not valid JSON", "bad import explained, presets kept")
  T.eq(M.presets:get(1).name, "Stage Left", "bad import changed nothing")
end

T.section("mover: setup from Composer only (Aim, Nudge, Save Mode, scene links)")
do
  -- Light Extras do not render on this system (2026-10-11): everything a dealer needs must work
  -- from Composer properties and Actions alone. No EXTRA_* command is used in this section.
  local sim, node, _, _, mover = rig()
  local base = 20
  local M = mover.env.DMX_MOVER
  local function pan() local s = sim:slots(base, base + 1); return (s[1] * 256 + s[2]) / 65535 * 100 end
  local function tilt() local s = sim:slots(base + 2, base + 3); return (s[1] * 256 + s[2]) / 65535 * 100 end

  sim:set_property(mover, "Aim Pan (%)", "25")
  sim:set_property(mover, "Aim Tilt (%)", "80")
  sim:advance(400)
  T.near(pan(), 25, 0.1, "Aim Pan moves the head")
  T.near(tilt(), 80, 0.1, "Aim Tilt moves the head")

  sim:set_property(mover, "Nudge Size", "Coarse (5%)")
  sim:action(mover, "NUDGE_RIGHT")
  sim:action(mover, "NUDGE_UP")
  sim:advance(300)
  T.near(pan(), 30, 0.1, "Nudge Right by the Coarse step")
  T.eq(mover.env.Properties["Aim Pan (%)"], "30", "Aim Pan follows a nudge")

  sim:set_property(mover, "Pan Max (%)", "28")
  sim:advance(600)
  T.eq(mover.env.Properties["Aim Pan (%)"], "28", "Aim Pan shows the clamped position, not the request")
  sim:set_property(mover, "Aim Pan (%)", "90")
  sim:advance(400)
  T.near(pan(), 28, 0.1, "Aim cannot pass a soft limit")
  T.eq(mover.env.Properties["Aim Pan (%)"], "28", "...and says so")
  sim:set_property(mover, "Pan Max (%)", "100")
  sim:command(mover, "Set Position", { ["Pan %"] = 60, ["Tilt %"] = 40, ["Fade (s)"] = 0 })
  sim:advance(50)
  T.eq(mover.env.Properties["Aim Pan (%)"], "60", "Aim follows programming moves too")

  -- Save Mode "Position only", saved and named through properties + Actions.
  sim:set_property(mover, "Selected Preset", mover.env.Properties["Selected Preset"])
  local labels = mover.env.DMX_MOVER.presets:labels(true)
  sim:set_property(mover, "Selected Preset", labels[3])
  sim:set_property(mover, "Save Mode", "Position only")
  sim:set_property(mover, "Preset Name", "Podium")
  sim:action(mover, "SAVE_PRESET")
  T.like(mover.env.Properties["Selected Preset"], "^3: Podium", "saved to slot 3 with its name")
  T.eq(M.presets:get(3).scope.color, nil, "Save Mode 'Position only' stored no color")
  sim:set_property(mover, "Aim Pan (%)", "10")
  sim:advance(400)
  sim:action(mover, "RECALL_PRESET")
  sim:advance(2000)
  T.near(pan(), 60, 0.1, "Recall Selected Preset returns to the aimed spot")

  -- Scene links through Actions.
  sim:proxy(mover, "PUSH_SCENE", { SCENE_ID = 9, ELEMENTS = "<element><delay>0</delay><rate>0</rate><level>50</level></element>", FLASH = "False", IGNORE_RAMP = "False" })
  sim:action(mover, "LINK_SCENE")
  T.like(mover.errorlog[#mover.errorlog], "no lighting scene has been activated yet", "linking before any scene is explained")
  sim:proxy(mover, "ACTIVATE_SCENE", { SCENE_ID = 9 })
  sim:action(mover, "LINK_SCENE")
  T.eq(M.presets.links[9], 3, "Link Selected Preset to Last Scene")
  T.like(mover.env.Properties["Scene Links"], "scene 9 %-> 3", "Scene Links shows it")
  sim:action(mover, "UNLINK_SCENE")
  T.eq(M.presets.links[9], nil, "Unlink Last Scene")
  sim:action(mover, "UNLINK_SCENE")
  T.like(mover.errorlog[#mover.errorlog], "has no preset linked", "unlinking nothing is explained")
end

T.section("mover: a position preset linked to a lighting scene (full ALS)")
do
  local sim, node, _, _, mover = rig()
  local base = 20
  local M = mover.env.DMX_MOVER
  local cx, cy = C.kelvin_to_xy(3000)
  local elements = string.format("<element><delay>0</delay><rate>0</rate><level>70</level><brightnessEnabled>True</brightnessEnabled><colorEnabled>True</colorEnabled><colorRate>0</colorRate><colorX>%.4f</colorX><colorY>%.4f</colorY><colorMode>1</colorMode></element>", cx, cy)
  sim:proxy(mover, "PUSH_SCENE", { SCENE_ID = 7, ELEMENTS = elements, FLASH = "False", IGNORE_RAMP = "False" })
  sim:command(mover, "Set Position", { ["Pan %"] = 20, ["Tilt %"] = 30, ["Fade (s)"] = 0 })
  sim:proxy(mover, "EXTRA_ps_slot", { value = "5" })
  sim:proxy(mover, "EXTRA_ps_mode", { value = "3" })
  sim:proxy(mover, "EXTRA_a_save", { value = "" })
  -- Fire the scene, then link.
  sim:proxy(mover, "ACTIVATE_SCENE", { SCENE_ID = 7 })
  sim:advance(50)
  T.eq(sim:last_notify(mover, "LIGHT_BRIGHTNESS_CHANGED").params.LIGHT_BRIGHTNESS_CURRENT, 70, "scene element applied")
  sim:proxy(mover, "EXTRA_a_link", { value = "" })
  T.eq(M.presets.links[7], 5, "preset 5 linked to scene 7")
  T.like(mover.env.Properties["Scene Links"], "scene 7 %-> 5", "Scene Links property")
  -- Move away and change color, then fire the scene again.
  sim:command(mover, "Set Position", { ["Pan %"] = 90, ["Tilt %"] = 90, ["Fade (s)"] = 0 })
  sim:advance(50)
  sim:proxy(mover, "ACTIVATE_SCENE", { SCENE_ID = 7 })
  sim:advance(50)
  local s = sim:slots(base, base + 3)
  T.near(s[1] * 256 + s[2], 0.20 * 65535, 2, "linked scene moves pan back")
  T.near(s[3] * 256 + s[4], 0.30 * 65535, 2, "linked scene moves tilt back")
  T.eq(sim:slots(base + 5, base + 5)[1], math.floor(0.70 * 255 + 0.5), "scene, not preset, owns intensity")
  -- An unlinked scene does not move the head.
  sim:proxy(mover, "PUSH_SCENE", { SCENE_ID = 8, ELEMENTS = "<element><delay>0</delay><rate>0</rate><level>10</level></element>" })
  sim:command(mover, "Set Position", { ["Pan %"] = 90, ["Tilt %"] = 90, ["Fade (s)"] = 0 })
  sim:proxy(mover, "ACTIVATE_SCENE", { SCENE_ID = 8 })
  sim:advance(50)
  s = sim:slots(base, base + 1)
  T.near(s[1] * 256 + s[2], 0.90 * 65535, 2, "unlinked scene leaves position alone")
  -- Unlink
  sim:proxy(mover, "ACTIVATE_SCENE", { SCENE_ID = 7 })
  sim:proxy(mover, "EXTRA_a_unlink", { value = "" })
  T.eq(M.presets.links[7], nil, "unlinked")
end

---------------------------------------------------------------------------------------------
T.section("node: keepalive, blackout, test channel, health")
do
  local sim, node = rig()
  sim:advance(2000)
  local t0 = sim.clock
  sim:advance(10000)
  local n = sim:packets_between(t0, sim.clock)
  T.ok(n >= 9 and n <= 11, "idle keepalive about 1 Hz (" .. n .. " frames in 10 s)")

  sim:action(node, "BLACKOUT")
  T.like(node.env.Properties["Status"], "BLACKOUT", "blackout shown in status")
  -- Channel Test: a fixture with master on 300 and RGBW on 301-304, driven live.
  T.ok(node.hidden["Test Ch 1"] and node.hidden["Test Start Channel"], "test sliders hidden while Off")
  sim:set_property(node, "Test Start Channel", "300")
  sim:set_property(node, "Test Ch 1", "255")
  sim:set_property(node, "Test Ch 4", "40")
  T.eq(sim:slots(300, 300)[1], 0, "nothing driven while Test Channels is Off")
  sim:set_property(node, "Test Channels", "5")
  sim:advance(50)
  T.ok(not node.hidden["Test Ch 5"] and node.hidden["Test Ch 6"], "exactly 5 sliders shown")
  T.eq(table.concat(sim:slots(300, 305), ","), "255,0,0,40,0,0", "5 test channels on the wire, 305 untouched")
  T.like(node.env.Properties["Status"], "CHANNEL TEST ACTIVE on DMX 300%-304", "test shown in status")
  T.like(node.env.Properties["Test Addresses"], "Ch 5 = DMX 304", "address map shown")
  sim:set_property(node, "Test Ch 2", "128")
  sim:advance(50)
  T.eq(sim:slots(301, 301)[1], 128, "slider takes effect as it moves")
  sim:advance(10000)
  T.eq(sim:slots(300, 300)[1], 255, "test holds (no 5 s expiry)")
  sim:set_property(node, "Test Channels", "Off")
  sim:advance(50)
  T.eq(table.concat(sim:slots(300, 304), ","), "0,0,0,0,0", "Off releases every test channel")
  T.ok(node.hidden["Test Ch 1"], "sliders hidden again")
  T.ok(not tostring(node.env.Properties["Status"]):find("TEST ACTIVE"), "status clears")
  sim:set_property(node, "Test Start Channel", "510")
  sim:set_property(node, "Test Channels", "4")
  sim:advance(50)
  T.like(node.env.Properties["Test Addresses"], "Ch 4 = past 512, ignored", "channels past 512 are refused, not wrapped")
  sim:set_property(node, "Test Channels", "Off")

  sim.ping_ok[IP] = false
  sim:advance(30100)
  T.like(node.env.Properties["Status"], "NODE NOT REACHABLE", "failed ping reported")
  local par1 = sim.devices[201]
  T.like(status(par1), "node reports its Art%-Net device is not reachable", "fixtures told")
  sim.ping_ok[IP] = true
  sim:advance(30100)
  T.like(node.env.Properties["Status"], "node answers ping", "recovery reported")

  sim:set_property(node, "Node IP Address", "")
  T.like(node.env.Properties["Status"], "NOT SENDING: set Node IP Address", "missing IP explained")
  sim:set_property(node, "Node IP Address", "192.168.1.255")
  T.like(node.env.Properties["Status"], "NOT SENDING", "broadcast address refused")
  sim:set_property(node, "Node IP Address", IP)
  sim:set_property(node, "Art-Net Universe", "3")
  sim:advance(100)
  T.eq(sim:frame().universe, 3, "universe change reaches the wire")
end

T.section("node: duplicate drivers for the same node")
do
  local sim, node = rig()
  local node2 = sim:load("artnet_node", 101, "Second Node", { ["Node IP Address"] = IP })
  sim:init(node2)
  T.like(node2.env.Properties["Status"], "WARNING: 'Stage Node' also sends to", "new node warned")
  T.like(node.env.Properties["Status"], "WARNING: 'Second Node' also sends to", "existing node warned")
  sim:set_property(node2, "Art-Net Universe", "1")
  T.ok(not node2.env.Properties["Status"]:find("WARNING"), "different universe is fine")
end

---------------------------------------------------------------------------------------------
T.section("restart: the node reloads while fixtures run")
do
  local sim, node, par1 = rig()
  sim:proxy(par1, "SET_COLOR_TARGET", { LIGHT_COLOR_TARGET_X = 0.64, LIGHT_COLOR_TARGET_Y = 0.33, LIGHT_COLOR_TARGET_MODE = 0 })
  sim:proxy(par1, "ON", {})
  sim:advance(100)
  local before = sim:slots(1, 40)
  -- Replace the node driver with a fresh instance (driver update / Director restart of the node).
  local node2 = sim:load("artnet_node", 100, "Stage Node", { ["Node IP Address"] = IP })
  sim:init(node2)
  sim:advance(100)
  T.eq(sim:slots(1, 40), before, "fresh node rebuilt the same frame from the fixtures")
  T.like(node2.env.Properties["Patch"], "Par Left", "fresh node has the patch")
end

T.section("restart: controller reboot restores the rig without jumps")
do
  local store = {}
  local sim, node, par1, par2, mover = rig({ persist = store })
  sim:proxy(par1, "SET_COLOR_TARGET", { LIGHT_COLOR_TARGET_X = 0.15, LIGHT_COLOR_TARGET_Y = 0.06, LIGHT_COLOR_TARGET_MODE = 0 })
  sim:proxy(par1, "SET_BRIGHTNESS_TARGET", { LIGHT_BRIGHTNESS_TARGET = 60, RATE = 0 })
  sim:command(mover, "Set Position", { ["Pan %"] = 33, ["Tilt %"] = 66, ["Fade (s)"] = 0 })
  sim:proxy(mover, "ON", {})
  sim:advance(6000)                       -- past the 5 s persistence debounce
  local before = sim:slots(1, 40)
  -- Reboot: every driver reloads from persisted state + properties.
  local props = {}
  for id, d in pairs(sim.devices) do props[id] = d.env.Properties end
  local sim2 = Sim.new({ persist = store })
  local n2 = sim2:load("artnet_node", 100, "Stage Node", props[100])
  local p1 = sim2:load("dmx_light", 201, "Par Left", props[201])
  local p2 = sim2:load("dmx_light", 202, "Par Right", props[202])
  local m2 = sim2:load("dmx_mover", 301, "Mover", props[301])
  for _, f in ipairs({ p1, p2, m2 }) do sim2:bind(f, 1, n2, 1, true) end
  sim2:init(p1); sim2:init(p2); sim2:init(m2); sim2:init(n2)
  sim2:advance(100)
  -- Every frame the node sent after the reboot must equal the pre-reboot look: no jump through
  -- black or through defaults.
  local jumps = 0
  for _, p in ipairs(sim2.packets) do
    local f = require("artnet").parse(p.data)
    for n = 1, 40 do if require("artnet").slot(f, n) ~= before[n] then jumps = jumps + 1; break end end
  end
  T.eq(sim2:slots(1, 40), before, "same look after reboot")
  T.eq(jumps, 0, "no frame after the reboot differed from the restored look")
  T.eq(sim2:last_notify(p1, "LIGHT_BRIGHTNESS_CHANGED").params.LIGHT_BRIGHTNESS_CURRENT, 60, "light load announces its restored level")
end

---------------------------------------------------------------------------------------------
-- Pixels. A pixel fixture is ONE light whose color repeats in every pixel; the reference is a
-- plain 4ch RGBW par given the same commands, so "every pixel matches the par" proves the pixel
-- path adds nothing to the color engine's output.
local function pixel_rig(bar_props, extra)
  local sim = Sim.new()
  local node = sim:load("artnet_node", 100, "Stage Node", { ["Node IP Address"] = IP })
  local ref = sim:load("dmx_light", 201, "Reference Par", par(MAP4, { ["Start Address"] = "501" }))
  local bar = sim:load("dmx_light", 210, "Pixel Bar", bar_props)
  local devs = { ref, bar }
  for _, d in ipairs(extra or {}) do devs[#devs + 1] = sim:load(d[1], d[2], d[3], d[4]) end
  for _, d in ipairs(devs) do sim:bind(d, 1, node, 1, true) end
  for _, d in ipairs(devs) do sim:init(d) end
  sim:init(node)
  sim:advance(100)
  return sim, node, ref, bar, devs
end
local function both(sim, devs, cmd, p) for _, d in ipairs(devs) do sim:proxy(d, cmd, p) end; sim:advance(50) end
local function color(x, y) return { LIGHT_COLOR_TARGET_X = x, LIGHT_COLOR_TARGET_Y = y, LIGHT_COLOR_TARGET_MODE = 0 } end
-- Does every 4-channel pixel from `first` match the reference par's 4 bytes?
local function pixels_match(sim, first, pixels, label)
  local ref = sim:slots(501, 504)
  local bad = {}
  for p = 1, pixels do
    local a = first + (p - 1) * 4
    local got = sim:slots(a, a + 3)
    if table.concat(got, ",") ~= table.concat(ref, ",") then bad[#bad + 1] = p .. "=" .. T.show(got) end
  end
  T.eq(bad, {}, label .. " (reference " .. T.show(ref) .. ")")
  return ref
end

T.section("pixels: an 18-pixel RGBW bar (Alcon 11260 3ft) is one light")
do
  local sim, node, ref, bar = pixel_rig({ ["Fixture Type"] = "RGBW", ["Channel Map"] = "18x(red,green,blue,white)", ["Start Address"] = "101" })
  local P = bar.env.Properties
  T.like(status(bar), "^OK: DMX 101%-172 %(72 ch, 18 pixels%)", "registered as 72 channels")
  T.eq(P["Footprint"], "DMX 101-172 (72 ch, 18 pixels)", "Footprint")
  T.eq(P["Layout Summary"], "Ch 1-72 18 pixels x 4 ch: Red, Green, Blue, White", "Layout Summary")
  T.eq({ P["Pixel Count"], P["Channels Per Pixel"], P["Channel Count"] }, { "18", "4", "0" }, "the map text filled in the pixel properties on load")
  T.eq({ P["Pixel Channel 1 Function"], P["Pixel Channel 4 Function"] }, { "Red", "White" }, "pixel rows")
  T.like(node.env.Properties["Patch"], "DMX 101%-172  Pixel Bar", "node patch lists the bar")
  T.eq(bar.hidden["Channel 1 Function"], true, "no fixture-channel rows shown (Channel Count 0)")
  T.eq(bar.hidden["Pixel Channel 4 Function"], false, "4 pixel rows shown")
  T.eq(bar.hidden["Pixel Channel 5 Function"], true, "pixel row 5 hidden")
  T.eq(bar.hidden["Other Channels Before Pixels"], true, "'Before Pixels' hidden with no fixture channels")
  local devs = { ref, bar }
  both(sim, devs, "SET_BRIGHTNESS_TARGET", { LIGHT_BRIGHTNESS_TARGET = 100, RATE = 0 })
  local s = pixels_match(sim, 101, 18, "full: every pixel matches the par")
  T.ok(s[1] + s[2] + s[3] + s[4] > 0, "and the par is actually lit")
  for _, c in ipairs({ { 0.64, 0.33, "red" }, { 0.15, 0.06, "blue" }, { 0.3127, 0.3290, "D65" }, { 0.38, 0.36, "pastel" } }) do
    both(sim, devs, "SET_COLOR_TARGET", color(c[1], c[2]))
    pixels_match(sim, 101, 18, c[3] .. ": every pixel matches the par")
  end
  both(sim, devs, "SET_COLOR_TARGET", { LIGHT_COLOR_TARGET_X = 0, LIGHT_COLOR_TARGET_Y = 0, LIGHT_COLOR_TARGET_CCT = 2700, LIGHT_COLOR_TARGET_MODE = 1 })
  pixels_match(sim, 101, 18, "2700K: every pixel matches the par")
  both(sim, devs, "SET_BRIGHTNESS_TARGET", { LIGHT_BRIGHTNESS_TARGET = 50, RATE = 0 })
  pixels_match(sim, 101, 18, "50% (virtual dimmer gamma): every pixel matches the par")
  T.eq(sim:slots(173, 173)[1], 0, "nothing written past the last pixel")
  -- A fade runs on the node and stays in step across all 72 channels.
  both(sim, devs, "SET_BRIGHTNESS_TARGET", { LIGHT_BRIGHTNESS_TARGET = 100, RATE = 2000 })
  sim:advance(950)
  local mid = pixels_match(sim, 101, 18, "mid-fade: every pixel in step with the par")
  sim:advance(2000)
  local done = pixels_match(sim, 101, 18, "fade end: every pixel matches")
  T.ok(table.concat(mid, ",") ~= table.concat(done, ","), "the mid-fade sample really was mid-fade")
  -- Identify flashes the whole bar.
  sim:action(bar, "IDENTIFY")
  sim:advance(510)
  T.eq(sim:slots(101, 172), (function() local z = {} for i = 1, 72 do z[i] = 0 end return z end)(), "Identify: the whole bar goes dark together")
  sim:advance(3000)
  both(sim, devs, "OFF", {})
  T.eq(sim:slots(101, 104), { 0, 0, 0, 0 }, "OFF")
  pixels_match(sim, 101, 18, "OFF: every pixel dark")
end

T.section("pixels: set up from Composer, one property at a time")
do
  local sim, node, ref, bar = pixel_rig({ ["Fixture Type"] = "RGBW", ["Channel Map"] = "red,green,blue,white", ["Start Address"] = "101" })
  local P = bar.env.Properties
  T.eq(P["Pixel Count"], "1", "a new light starts as one cell")
  T.eq(bar.hidden["Channels Per Pixel"], false, "emitter rows shown at Pixel Count 1 (one pixel)")
  T.eq({ P["Channel Count"], P["Channels Per Pixel"] }, { "0", "4" }, "a plain RGBW par: 4 emitters, no other channels")
  T.eq(P["Emitter Setup Note"], "1 Pixel = 1 set of emitter channels. See documentation.", "note written on load")
  T.eq(P["Layout Summary"], "Ch 1 Red | Ch 2 Green | Ch 3 Blue | Ch 4 White", "summary of a plain par")
  -- The Alcon setup is TWO edits: type RGBW (the default) and Pixel Count 18.
  sim:set_property(bar, "Pixel Count", "18")
  T.eq(P["Channel Map"], "18x(red,green,blue,white)", "Pixel Count 18 turns the RGBW map into 18 RGBW pixels")
  T.eq({ P["Channel Count"], P["Channels Per Pixel"] }, { "0", "4" }, "no fixture channels left, 4 per pixel")
  T.eq(bar.hidden["Pixel Channel 1 Function"], false, "pixel rows appear")
  T.like(status(bar), "^OK: DMX 101%-172", "re-registered at 72 channels")
  both(sim, { ref, bar }, "SET_BRIGHTNESS_TARGET", { LIGHT_BRIGHTNESS_TARGET = 100, RATE = 0 })
  pixels_match(sim, 101, 18, "output on every pixel")
  -- Back to one cell restores the original map exactly.
  sim:set_property(bar, "Pixel Count", "1")
  T.eq(P["Channel Map"], "red,green,blue,white", "Pixel Count 1 puts one copy back")
  T.like(status(bar), "^OK: DMX 101%-104 %(4 ch%)", "and re-registers at 4 channels")
  T.eq(bar.hidden["Pixel Channel 1 Function"], false, "emitter rows stay at Pixel Count 1")
  T.eq({ P["Channel Count"], P["Channels Per Pixel"] }, { "0", "4" }, "still one pixel of 4 emitters")

  -- A bar with master channels: the masters stay fixture channels around the color run.
  sim:set_property(bar, "Channel Map", "dimmer,red,green,blue,white,strobe")
  sim:set_property(bar, "Pixel Count", "4")
  T.eq(P["Channel Map"], "dimmer,4x(red,green,blue,white),strobe", "masters kept around the pixels")
  T.eq(P["Other Channels Before Pixels"], "1", "one fixture channel before the pixels")
  T.eq(bar.hidden["Other Channels Before Pixels"], false, "'Before Pixels' shown")
  T.eq(P["Layout Summary"], "Ch 1 Dimmer | Ch 2-17 4 pixels x 4 ch: Red, Green, Blue, White | Ch 18 Strobe/Shutter", "summary reads like the manual")
  -- The manual actually puts strobe first too: move it before the pixels.
  sim:set_property(bar, "Other Channels Before Pixels", "2")
  T.eq(P["Channel Map"], "dimmer,strobe,4x(red,green,blue,white)", "Before Pixels 2 moves strobe ahead of the pixels")
  sim:command(bar, "Set Control", { Control = "Strobe/Shutter", Value = "77" })
  sim:advance(50)
  T.eq(sim:slots(102, 102)[1], 77, "Set Control drives the one strobe channel at Ch 2")
  sim:proxy(bar, "SET_COLOR_TARGET", color(0.64, 0.33))
  sim:proxy(bar, "SET_BRIGHTNESS_TARGET", { LIGHT_BRIGHTNESS_TARGET = 100, RATE = 0 })
  sim:advance(50)
  T.eq(sim:slots(101, 101)[1], 255, "the master dimmer carries brightness")
  local reds = {}
  for p = 1, 4 do reds[p] = sim:slots(103 + (p - 1) * 4, 103 + (p - 1) * 4)[1] end
  T.eq(reds, { 255, 255, 255, 255 }, "every pixel's red is full")
  -- Adding a fixture channel while all are before the pixels: the new one joins them.
  sim:set_property(bar, "Channel Count", "3")
  sim:set_property(bar, "Channel 3 Function", "Program/Auto")
  T.eq(P["Channel Map"], "dimmer,strobe,program,4x(red,green,blue,white)", "a new master row lands before the pixels too")
  -- Growing the pixel: a 5th channel per pixel (new rows start Unused, then get a function).
  sim:set_property(bar, "Channels Per Pixel", "5")
  T.eq(bar.hidden["Pixel Channel 5 Function"], false, "pixel row 5 appears")
  sim:set_property(bar, "Pixel Channel 5 Function", "Fixed Value")
  sim:set_property(bar, "Pixel Channel 5 Default", "9")
  T.eq(P["Channel Map"], "dimmer,strobe,program,4x(red,green,blue,white,fixed:9)", "the map follows the pixel rows")
  T.like(P["Footprint"], "%(23 ch, 4 pixels%)", "3 + 4 x 5 channels")
  sim:advance(50)
  T.eq(sim:slots(108, 108)[1], 9, "pixel 1's fixed channel is on the wire at Ch 8")
end

T.section("pixels: changing the type keeps pixels and masters")
do
  local sim, node, ref, bar = pixel_rig({ ["Fixture Type"] = "RGBW", ["Channel Map"] = "dimmer,strobe,18x(red,green,blue,white)", ["Start Address"] = "101" })
  local P = bar.env.Properties
  sim:set_property(bar, "Fixture Type", "RGB")
  T.eq(P["Channel Map"], "dimmer,strobe,18x(red,green,blue)", "RGB: pixels become RGB, count and masters kept")
  sim:set_property(bar, "Fixture Type", "RGBWW")
  T.eq(P["Channel Map"], "dimmer,strobe,18x(red,green,blue,warm_white,cool_white)", "RGB + TW pixels")
  sim:set_property(bar, "Fixture Type", "Single Color Dimmable")
  T.eq(P["Channel Map"], "strobe,18x(dimmer)", "single color: the dimmer repeats per pixel, so the master dimmer goes; strobe stays")
  T.like(status(bar), "^OK: DMX 101%-119 %(19 ch, 18 pixels%)", "and the result is a working layout")
end

T.section("pixels: zones, overlaps and limits")
do
  -- One 18-pixel bar split into two Control4 lights of 9 pixels each.
  local sim, node, ref, left, devs = pixel_rig(
    { ["Fixture Type"] = "RGBW", ["Channel Map"] = "9x(red,green,blue,white)", ["Start Address"] = "101" },
    { { "dmx_light", 211, "Bar Right", { ["Fixture Type"] = "RGBW", ["Channel Map"] = "9x(red,green,blue,white)", ["Start Address"] = "137" } } })
  local right = devs[3]
  T.like(status(left), "^OK: DMX 101%-136 %(36 ch, 9 pixels%) on 'Stage Node'$", "left zone, no overlap note")
  T.like(status(right), "^OK: DMX 137%-172 %(36 ch, 9 pixels%) on 'Stage Node'$", "right zone, no overlap note")
  sim:proxy(left, "SET_COLOR_TARGET", color(0.64, 0.33)); sim:proxy(left, "ON", {})
  sim:proxy(right, "SET_COLOR_TARGET", color(0.15, 0.06)); sim:proxy(right, "ON", {})
  sim:advance(50)
  T.eq(sim:slots(133, 140), { 255, 0, 0, 0, 0, 0, 255, 0 }, "the color changes exactly at the zone boundary")

  -- A pixel bar landing on a moving head is refused like any light.
  local sim2 = Sim.new()
  local node2 = sim2:load("artnet_node", 100, "N", { ["Node IP Address"] = IP })
  local mover = sim2:load("dmx_mover", 301, "Mover", { ["Layout"] = CK16, ["Start Address"] = "60" })
  local bar = sim2:load("dmx_light", 210, "Pixel Bar", { ["Fixture Type"] = "RGBW", ["Channel Map"] = "18x(red,green,blue,white)", ["Start Address"] = "1" })
  for _, d in ipairs({ mover, bar }) do sim2:bind(d, 1, node2, 1, true) end
  sim2:init(mover); sim2:init(bar); sim2:init(node2); sim2:advance(100)
  T.like(status(bar), "REFUSED: overlaps moving fixture 'Mover'", "72 channels reaching the mover at 60 are refused")

  -- Too many pixels for the universe: refused with the arithmetic, previous layout kept running.
  sim:set_property(left, "Pixel Count", "200")
  T.like(status(left), "CONFIG ERROR: 200 pixels x 4 channels = 800 channels, more than a DMX universe holds", "over 512 explained")
  T.like(status(left), "still running the previous layout", "and the old layout keeps running")
  -- Fits the universe but not from this address: the address check names the end.
  sim:set_property(left, "Pixel Count", "120")
  T.like(status(left), "would end at 580, past the end of the universe", "480 channels from address 101 explained")

  -- A pasted map with pixels is refused on a moving head (it has no pixel properties).
  sim2:set_property(mover, "Layout", "Custom")
  sim2:set_property(mover, "Channel Map", "pan,tilt,4x(red,green,blue)")
  T.like(status(mover), "Channel Map: a moving head cannot have pixels", "mover refuses a pixel map")
end

---------------------------------------------------------------------------------------------
-- Output through a Control4 DMX gateway (Creative Lighting eDIDIO) instead of an Art-Net Node:
-- the light's second input, class DMX_DLG, speaking what Control4's own DMX Light Driver speaks.
-- The fake gateway below only records DMX_LEVEL messages and replays them into per-line channel
-- tables, which is all a gateway is from the light's side.
local function fake_gateway(sim, id)
  local gw = { id = id, name = "eDIDIO", env = {}, errorlog = {}, notifies = {} }
  return gw
end
-- Replay every DMX_LEVEL the light sent: lines[line][channel] = value.
local function gateway_lines(light)
  local lines = {}
  for _, n in ipairs(light.notifies) do
    if n.cmd == "DMX_LEVEL" then
      T.eq(n.binding, 2, "DMX_LEVEL goes out on the DMX Gateway binding")
      local line = tonumber(n.params.LINE)
      lines[line] = lines[line] or {}
      for k, v in pairs(n.params) do
        if type(k) == "number" then lines[line][k] = tonumber(v) end
      end
    end
  end
  return lines
end
local function gw_slots(light, line, first, last)
  local l = gateway_lines(light)[line] or {}
  local out = {}
  for ch = first, last do out[#out + 1] = l[ch] or 0 end
  return out
end
local function gw_from(sim, light, cmd, params)
  sim:call(light, "ReceivedFromProxy", 2, cmd, params)
end

T.section("gateway: a light outputs through a DMX gateway driver")
do
  local sim = Sim.new()
  local node = sim:load("artnet_node", 100, "Stage Node", { ["Node IP Address"] = IP })
  local ref = sim:load("dmx_light", 201, "Reference Par", par(MAP4, { ["Start Address"] = "501" }))
  local bar = sim:load("dmx_light", 210, "Pixel Bar", { ["Fixture Type"] = "RGBW", ["Channel Map"] = "18x(red,green,blue,white)", ["Start Address"] = "101" })
  local gw = fake_gateway(sim, 400)
  sim:bind(ref, 1, node, 1, true)
  sim:bind(bar, 2, gw, 7, true)     -- already bound when the project loads
  sim:init(ref); sim:init(bar); sim:init(node)
  sim:advance(100)
  local P = bar.env.Properties
  T.like(status(bar), "^OK: DMX 101%-172 %(72 ch, 18 pixels%) on DMX gateway line 1 |", "status names the gateway line")
  T.ok(not node.env.Properties["Patch"]:find("Pixel Bar"), "the Art-Net node never hears of it")
  T.ok(sim:last_notify(bar, "ONLINE_CHANGED").params.STATE == true, "the light is online")
  T.eq(bar.hidden["Gateway Line"], false, "Gateway Line always shown")
  T.eq(bar.lists["Gateway Line"], "1", "before the gateway reports its lines, only the current line is listed (no phantom line 2)")
  T.like(status(bar), "Note: the gateway has not reported its DMX lines yet", "and Status says so")
  local first = sim:last_notify(bar, "DMX_LEVEL")
  T.eq({ first.params.LINE, first.params.DEVICE_ID }, { 1, 210 }, "every message carries LINE and DEVICE_ID")
  T.eq(gw_slots(bar, 1, 101, 104), { 0, 0, 0, 0 }, "the whole footprint was sent dark on load")

  -- Same commands to the bar (gateway) and the reference par (node): identical channel values.
  for _, d in ipairs({ ref, bar }) do
    sim:proxy(d, "SET_COLOR_TARGET", color(0.38, 0.36))
    sim:proxy(d, "SET_BRIGHTNESS_TARGET", { LIGHT_BRIGHTNESS_TARGET = 60, RATE = 0 })
  end
  sim:advance(50)
  local want = sim:slots(501, 504)
  T.ok(want[1] > 0, "reference par is lit " .. T.show(want))
  local bad = {}
  for p = 1, 18 do
    local a = 101 + (p - 1) * 4
    local got = gw_slots(bar, 1, a, a + 3)
    if table.concat(got, ",") ~= table.concat(want, ",") then bad[#bad + 1] = p .. "=" .. T.show(got) end
  end
  T.eq(bad, {}, "every pixel on the gateway matches the par on the node")

  -- The gateway runs the fade: ONE message carrying the time, not a stream.
  sim:clear(bar)
  sim:proxy(bar, "SET_BRIGHTNESS_TARGET", { LIGHT_BRIGHTNESS_TARGET = 100, RATE = 2000 })
  sim:advance(3000)
  local fades = sim:notifies(bar, "DMX_LEVEL")
  T.eq(#fades, 1, "a 2 s fade is one DMX_LEVEL")
  T.eq(fades[1] and fades[1].params.TIME, 2000, "with TIME = 2000 ms")
  T.ok(sim:last_notify(bar, "LIGHT_BRIGHTNESS_CHANGED") ~= nil, "the light still reports the change")
end

T.section("gateway: lines, moves, offline, both inputs")
do
  local sim = Sim.new()
  local node = sim:load("artnet_node", 100, "Stage Node", { ["Node IP Address"] = IP })
  local bar = sim:load("dmx_light", 210, "Bar", { ["Fixture Type"] = "RGBW", ["Channel Map"] = "red,green,blue,white", ["Start Address"] = "11" })
  local gw = fake_gateway(sim, 400)
  sim:init(bar); sim:init(node); sim:advance(50)
  sim:bind(bar, 2, gw, 7)           -- bound in Connections while running
  sim:advance(50)
  T.like(status(bar), "^OK: DMX 11%-14 %(4 ch%) on DMX gateway line 1", "binding the gateway starts output")
  sim:proxy(bar, "SET_COLOR_TARGET", color(0.64, 0.33))
  sim:proxy(bar, "ON", {})
  sim:advance(50)
  T.eq(gw_slots(bar, 1, 11, 14), { 255, 0, 0, 0 }, "red on line 1")

  -- The gateway reports two DMX lines: the property lists them; moving lines darkens the old one.
  gw_from(sim, bar, "LINES_INFO", { ["1"] = "DMX", ["2"] = "DMX" })
  T.eq(bar.lists["Gateway Line"], "1,2", "Gateway Line offers both DMX lines")
  local logged = false
  for _, l in ipairs(bar.errorlog) do if l:find("from gateway: LINES_INFO {1=DMX, 2=DMX}", 1, true) then logged = true end end
  T.ok(logged, "gateway messages are logged unsilenceably")
  T.eq(bar.hidden["Gateway Line"], false, "and is shown")
  sim:set_property(bar, "Gateway Line", "2")
  sim:advance(50)
  T.eq(gw_slots(bar, 1, 11, 14), { 0, 0, 0, 0 }, "the old line is released to 0")
  T.eq(gw_slots(bar, 2, 11, 14), { 255, 0, 0, 0 }, "the look moves to line 2")
  T.like(status(bar), "on DMX gateway line 2", "status follows")

  -- Only one DMX line: chosen automatically, property hidden.
  gw_from(sim, bar, "LINES_INFO", { ["1"] = "DALI", ["2"] = "DMX" })
  T.eq(bar.hidden["Gateway Line"], false, "one DMX line: still shown")
  T.eq({ bar.lists["Gateway Line"], bar.env.Properties["Gateway Line"] }, { "2", "2" }, "listing only line 2, and showing it")
  T.like(status(bar), "on DMX gateway line 2", "and used")
  -- A DALI-only line set: refused, explained.
  gw_from(sim, bar, "LINES_INFO", { ["1"] = "DALI" })
  T.like(status(bar), "NOT OUTPUTTING: the gateway reports no DMX lines", "no DMX line: not outputting, says why")
  -- The gateway driver may also send it with SendToDevice (Control4's light accepts both).
  sim:command(bar, "LINES_INFO", { ["1"] = "DMX", ["2"] = "DMX" })
  sim:set_property(bar, "Gateway Line", "1")
  T.like(status(bar), "on DMX gateway line 1", "LINES_INFO via ExecuteCommand works too")

  -- Moving the Start Address releases channels no longer driven.
  sim:clear(bar)
  sim:set_property(bar, "Start Address", "13")
  sim:advance(50)
  local l1 = gateway_lines(bar)[1]
  T.eq({ l1[11], l1[12] }, { 0, 0 }, "11-12 released after moving to 13")
  T.eq({ l1[13], l1[14], l1[15], l1[16] }, { 255, 0, 0, 0 }, "13-16 carry the look")

  -- Gateway offline then back: the whole look is resent.
  gw_from(sim, bar, "NETWORK_STATUS", { STATUS = "false" })
  T.like(status(bar), "gateway reports it is offline", "offline noted")
  T.ok(sim:last_notify(bar, "ONLINE_CHANGED").params.STATE == false, "light goes offline")
  sim:clear(bar)
  gw_from(sim, bar, "NETWORK_STATUS", { STATUS = "true" })
  local resend = sim:last_notify(bar, "DMX_LEVEL")
  T.ok(resend and resend.params[13] == 255 and resend.params[16] == 0, "back online: full footprint resent")
  T.ok(sim:last_notify(bar, "ONLINE_CHANGED").params.STATE == true, "light back online")

  -- Both inputs bound: refused, nothing sent anywhere.
  sim:bind(bar, 1, node, 1)
  sim:advance(50)
  T.like(status(bar), "NOT OUTPUTTING: both inputs are bound", "both bound: refused")
  sim:clear(bar)
  sim:proxy(bar, "SET_COLOR_TARGET", color(0.15, 0.06))
  sim:advance(50)
  T.eq(#sim:notifies(bar, "DMX_LEVEL"), 0, "nothing to the gateway while both are bound")
  T.ok(not node.env.Properties["Patch"]:find("Bar"), "and the node did not accept it")
  -- Unbind the gateway: the node takes over with the current look.
  sim:unbind(bar, 2, gw, 7)
  sim:advance(50)
  T.like(status(bar), "^OK: DMX 13%-16 %(4 ch%) on 'Stage Node'", "node output after unbinding the gateway")
  T.eq(sim:slots(13, 16), { 0, 0, 255, 0 }, "blue on the Art-Net wire")
end

---------------------------------------------------------------------------------------------
T.section("RGBWW, Extended Range and the RGB + Tunable White rename")
do
  local sim = Sim.new()
  local node = sim:load("artnet_node", 100, "Stage Node", { ["Node IP Address"] = IP })
  -- An old project stores the pre-rename label: it loads as RGBWW, channels kept.
  local tw = sim:load("dmx_light", 220, "RGBWW Tape", { ["Fixture Type"] = "RGB + Tunable White",
    ["Channel Map"] = "red,green,blue,warm_white,cool_white", ["Start Address"] = "1" })
  local ex = sim:load("dmx_light", 221, "ETC-ish", { ["Fixture Type"] = "Extended Range / High Color Gamut",
    ["Channel Map"] = "dimmer,cct,saturation,hue,hue_fine", ["Start Address"] = "11" })
  for _, d in ipairs({ tw, ex }) do sim:bind(d, 1, node, 1, true) end
  sim:init(tw); sim:init(ex); sim:init(node); sim:advance(100)
  T.eq(tw.env.Properties["Fixture Type"], "RGBWW", "old 'RGB + Tunable White' loads as RGBWW")
  T.eq(tw.env.Properties["Channel Map"], "red,green,blue,warm_white,cool_white", "channels kept")
  T.eq(tw.hidden["Tunable White Mode"], false, "Tunable White Mode shown for RGBWW")
  T.eq(ex.hidden["Tunable White Mode"], true, "...and only for RGBWW")
  T.eq({ ex.hidden["Color Space"], ex.hidden["Hue Offset (deg)"], ex.hidden["Custom Primaries"] },
    { false, false, true }, "Extended options shown, Custom Primaries only for Custom")

  -- RGBWW: 4000K standard = whites only; RGB White Mixing adds RGB.
  local kx, ky = C.kelvin_to_xy(4000)
  sim:proxy(tw, "SET_COLOR_TARGET", { LIGHT_COLOR_TARGET_X = kx, LIGHT_COLOR_TARGET_Y = ky, LIGHT_COLOR_TARGET_MODE = 1 })
  sim:proxy(tw, "SET_LEVEL", { LEVEL = 100 })
  sim:advance(100)
  local a = sim:slots(1, 5)
  T.ok(a[1] == 0 and a[2] == 0 and a[3] == 0 and math.max(a[4], a[5]) == 255, "standard: whites only " .. T.show(a))
  sim:set_property(tw, "Tunable White Mode", "RGB White Mixing")
  sim:advance(100)
  local b = sim:slots(1, 5)
  T.ok(b[1] > 200 and b[2] > 120 and b[3] > 60 and b[4] == a[4] and b[5] == a[5], "RGB White Mixing: RGB added, whites unchanged " .. T.show(b))

  -- Extended: blue -> hue 240 (16-bit), full saturation, CCT channel at 255, intensity on dimmer.
  local caps = sim:last_notify(ex, "DYNAMIC_CAPABILITIES_CHANGED").params
  T.ok(caps.supports_color == true and caps.supports_color_correlated_temperature == true, "Extended: picker + temperature")
  sim:proxy(ex, "SET_COLOR_TARGET", color(0.15, 0.06))
  sim:proxy(ex, "SET_LEVEL", { LEVEL = 100 })
  sim:advance(100)
  local e = sim:slots(11, 15)
  local hue16 = e[4] * 256 + e[5]
  T.eq({ e[1], e[2], e[3] }, { 255, 255, 255 }, "dimmer full, CCT at colour-mode 255, saturation full")
  T.ok(math.abs(hue16 - 65535 * 240 / 360) < 200, "16-bit hue ~240 deg (" .. hue16 .. ")")
  -- Temperature request: saturation 0, CCT channel positioned.
  sim:proxy(ex, "SET_COLOR_TARGET", { LIGHT_COLOR_TARGET_X = kx, LIGHT_COLOR_TARGET_Y = ky, LIGHT_COLOR_TARGET_MODE = 1 })
  sim:advance(100)
  e = sim:slots(11, 15)
  T.eq(e[3], 0, "CCT request: saturation 0")
  T.ok(math.abs(e[2] - 255 * (4000 - 2700) / (6500 - 2700)) < 6, "CCT channel at 4000K's position (" .. e[2] .. ")")
  -- A bad Custom Primaries entry is explained and sRGB is used meanwhile.
  sim:set_property(ex, "Color Space", "Custom (fixture primaries)")
  T.eq(ex.hidden["Custom Primaries"], false, "Custom Primaries appears")
  sim:set_property(ex, "Custom Primaries", "0.7,0.3")
  T.like(status(ex), "Custom Primaries needs six numbers.*using sRGB until fixed", "bad primaries explained")
  sim:set_property(ex, "Custom Primaries", "0.708,0.292,0.170,0.797,0.131,0.046")
  T.ok(not status(ex):find("CONFIG ERROR"), "fixed primaries clear the error")
end

---------------------------------------------------------------------------------------------
T.section("light: lighting scenes turn it on AND off (full ALS)")
do
  local sim, node, par1 = rig()
  local xml = assert(io.open("build/dmx_light/driver.xml")):read("*a")
  local dc = sim:last_notify(par1, "DYNAMIC_CAPABILITIES_CHANGED").params
  T.ok(dc.advanced_scene_support == true and dc.reduced_als_support == false, "full ALS also sent at runtime (the proxy kept the old static value)")
  T.ok(xml:find("<advanced_scene_support>True</advanced_scene_support>", 1, true) and
    xml:find("<reduced_als_support>False</reduced_als_support>", 1, true), "light declares full ALS, as Control4's DMX Light")
  -- The agent pushes the scene and its off-toggle side, then fires them by id. Element fields as
  -- Control4's own DMX Light parses them.
  local on = "<element><delay>0</delay><rate>750</rate><level>100</level><brightnessEnabled>True</brightnessEnabled><colorEnabled>True</colorEnabled><colorRate>750</colorRate><colorX>0.3127</colorX><colorY>0.329</colorY><colorMode>0</colorMode></element>"
  local off = "<element><delay>0</delay><rate>750</rate><level>0</level><brightnessEnabled>True</brightnessEnabled><colorEnabled>False</colorEnabled></element>"
  sim:proxy(par1, "PUSH_SCENE", { SCENE_ID = 0, ELEMENTS = on, FLASH = "False", IGNORE_RAMP = "False" })
  sim:proxy(par1, "PUSH_SCENE", { SCENE_ID = 1, ELEMENTS = off, FLASH = "False", IGNORE_RAMP = "False" })
  sim:proxy(par1, "ALL_SCENES_PUSHED", {})
  sim:proxy(par1, "ACTIVATE_SCENE", { SCENE_ID = 0 })
  sim:advance(1500)
  T.eq(sim:last_notify(par1, "LIGHT_BRIGHTNESS_CHANGED").params.LIGHT_BRIGHTNESS_CURRENT, 100, "scene on: 100")
  local s = sim:slots(1, 4)
  T.ok(s[4] >= 250 and s[1] <= 6, "scene on: D65 = the white LED " .. T.show(s))
  sim:proxy(par1, "ACTIVATE_SCENE", { SCENE_ID = 1 })
  sim:advance(1500)
  T.eq(sim:last_notify(par1, "LIGHT_BRIGHTNESS_CHANGED").params.LIGHT_BRIGHTNESS_CURRENT, 0, "off-toggle scene: 0")
  T.eq(sim:slots(1, 4), { 0, 0, 0, 0 }, "scene off: dark on the wire")
end

---------------------------------------------------------------------------------------------
T.section("light: scenes built from brightness and colour presets")
do
  local sim, node, par1 = rig()
  -- What the light_v2 proxy answers to GET_SETUP (attributes, as Control4's DMX Light reads them).
  local function setup(dim_level, red_x)
    return '<setup><brightnesses><brightness id="1" name="On" level="100"/><brightness id="2" name="Dim" level="' ..
      dim_level .. '"/><brightness id="3" name="Off" level="0"/></brightnesses><colors>' ..
      '<color origin="2" id="5" name="Red" color_x="' .. red_x .. '" color_y="0.33" color_mode="0"/>' ..
      '<color origin="1" id="1" name="Daylight" color_x="0.3127" color_y="0.329" color_mode="0"/></colors></setup>'
  end
  par1.proxy_setup = setup(40, 0.64)
  -- The element's own level/colour (100, blue) must be IGNORED in favour of the presets.
  local function el(bp, cp, origin)
    return string.format("<element><delay>0</delay><rate>0</rate><level>100</level><brightnessEnabled>True</brightnessEnabled><colorEnabled>%s</colorEnabled><colorRate>0</colorRate><colorX>0.15</colorX><colorY>0.06</colorY><colorMode>0</colorMode><brightnessPresetID>%d</brightnessPresetID><colorPresetID>%d</colorPresetID><colorPresetOrigin>%d</colorPresetOrigin></element>",
      cp > 0 and "True" or "False", bp, cp, origin)
  end
  sim:proxy(par1, "PUSH_SCENE", { SCENE_ID = 3, ELEMENTS = el(2, 5, 2), FLASH = "False", IGNORE_RAMP = "False" })
  sim:proxy(par1, "PUSH_SCENE", { SCENE_ID = 4, ELEMENTS = el(3, 0, 0), FLASH = "False", IGNORE_RAMP = "False" })
  sim:proxy(par1, "ACTIVATE_SCENE", { SCENE_ID = 3 })
  sim:advance(200)
  T.eq(sim:last_notify(par1, "LIGHT_BRIGHTNESS_CHANGED").params.LIGHT_BRIGHTNESS_CURRENT, 40, "brightness preset 'Dim' = 40 (element's 100 ignored)")
  local c = sim:last_notify(par1, "LIGHT_COLOR_CHANGED").params
  T.near(c.LIGHT_COLOR_CURRENT_X, 0.64, 0.001, "colour preset 'Red' (element's blue ignored)")
  local s = sim:slots(1, 4)
  T.ok(s[1] > 0 and s[3] == 0, "red on the wire " .. T.show(s))
  -- The scene's off side, built from the 'Off' brightness preset.
  sim:proxy(par1, "ACTIVATE_SCENE", { SCENE_ID = 4 })
  sim:advance(200)
  T.eq(sim:last_notify(par1, "LIGHT_BRIGHTNESS_CHANGED").params.LIGHT_BRIGHTNESS_CURRENT, 0, "'Off' preset scene turns it off")
  T.eq(sim:slots(1, 4), { 0, 0, 0, 0 }, "dark on the wire")
  -- Editing a preset takes effect the next time the scene fires, with no re-push.
  par1.proxy_setup = setup(70, 0.60)
  sim:proxy(par1, "ACTIVATE_SCENE", { SCENE_ID = 3 })
  sim:advance(200)
  T.eq(sim:last_notify(par1, "LIGHT_BRIGHTNESS_CHANGED").params.LIGHT_BRIGHTNESS_CURRENT, 70, "edited 'Dim' preset (70) used without a re-push")
  -- An unknown preset falls back to the element's own values and says so unsilenceably.
  sim:proxy(par1, "PUSH_SCENE", { SCENE_ID = 5, ELEMENTS = el(9, 0, 0), FLASH = "False", IGNORE_RAMP = "False" })
  sim:clear(par1)
  sim:proxy(par1, "ACTIVATE_SCENE", { SCENE_ID = 5 })
  sim:advance(200)
  T.eq(sim:last_notify(par1, "LIGHT_BRIGHTNESS_CHANGED").params.LIGHT_BRIGHTNESS_CURRENT, 100, "unknown preset: element level used")
  local warned = false
  for _, l in ipairs(par1.errorlog) do if l:find("brightness preset 9", 1, true) then warned = true end end
  T.ok(warned, "and the missing preset is logged regardless of Debug Mode")
end

---------------------------------------------------------------------------------------------
T.section("light: Control4 DMX Light parity (on-modes, presets, sequences, LEDs, link presses)")
do
  local sim = Sim.new()
  local node = sim:load("artnet_node", 100, "N", { ["Node IP Address"] = IP })
  local l = sim:load("dmx_light", 230, "Parity", { ["Fixture Type"] = "RGBWW", ["Channel Map"] = "red,green,blue,warm_white,cool_white", ["Start Address"] = "1" })
  -- The proxy's presets as GET_SETUP lists them: On colour = red (to make it visible), Off/dim = blue.
  l.proxy_setup = '<setup><brightnesses><brightness id="1" level="100"/><brightness id="2" level="30"/></brightnesses><colors>' ..
    '<color origin="1" id="1" color_x="0.64" color_y="0.33" color_mode="0"/>' ..
    '<color origin="1" id="2" color_x="0.15" color_y="0.06" color_mode="0"/></colors></setup>'
  sim:bind(l, 1, node, 1, true); sim:init(l); sim:init(node); sim:advance(100)
  local function lvl() local n = sim:last_notify(l, "LIGHT_BRIGHTNESS_CHANGED"); return n and n.params.LIGHT_BRIGHTNESS_CURRENT or -1 end
  local function cx() local n = sim:last_notify(l, "LIGHT_COLOR_CHANGED"); return n and n.params.LIGHT_COLOR_CURRENT_X or -1 end
  -- Capabilities declared as Control4's DMX Light.
  local xml = assert(io.open("build/dmx_light/driver.xml")):read("*a")
  for _, cap in ipairs({ "level_target", "has_preset", "brightness_on_mode_preset", "brightness_on_mode_previous",
      "color_on_mode_preset", "color_on_mode_previous", "color_on_mode_fade", "supports_default_on" }) do
    T.ok(xml:find("<" .. cap .. ">True</" .. cap .. ">", 1, true) ~= nil, cap .. " declared")
  end
  -- Turning ON from off takes the On colour preset (seeded from GET_SETUP on load).
  sim:proxy(l, "ON", {}); sim:advance(100)
  T.near(cx(), 0.64, 0.001, "ON: colour preset 1 ('On') applied")
  -- Turning OFF takes the Off/dim colour preset.
  sim:proxy(l, "OFF", {}); sim:advance(100)
  T.near(cx(), 0.15, 0.001, "OFF: colour preset 2 ('Off') applied"); T.eq(lvl(), 0, "and dark")
  -- Brightness on-mode: ON goes to its level.
  sim:proxy(l, "UPDATE_BRIGHTNESS_ON_MODE", { BRIGHTNESS_PRESET_ID = 2, BRIGHTNESS_PRESET_LEVEL = 30 })
  sim:proxy(l, "ON", {}); sim:advance(100)
  T.eq(lvl(), 30, "ON goes to the brightness on-mode preset (30)")
  sim:proxy(l, "UPDATE_BRIGHTNESS_PRESET", { COMMAND = "MODIFIED", ID = 2, LEVEL = 45 })
  sim:proxy(l, "OFF", {}); sim:proxy(l, "ON", {}); sim:advance(100)
  T.eq(lvl(), 45, "an edited on-mode preset level follows")
  -- Colour on-mode presets override presets 1/2.
  sim:proxy(l, "OFF", {}); sim:advance(50)
  local kx, ky = C.kelvin_to_xy(3000)
  sim:proxy(l, "UPDATE_COLOR_ON_MODE", { COLOR_PRESET_ID = 7, COLOR_PRESET_ORIGIN = 2, COLOR_PRESET_COLOR_X = kx, COLOR_PRESET_COLOR_Y = ky, COLOR_PRESET_COLOR_MODE = 1,
    COLOR_FADE_PRESET_ID = 0, COLOR_FADE_PRESET_ORIGIN = 0 })
  sim:proxy(l, "ON", {}); sim:advance(100)
  T.near(cx(), kx, 0.001, "colour on-mode preset (3000K) used on turn-on")
  local w = sim:slots(1, 5)
  T.ok(w[1] == 0 and w[4] > 0, "RGBWW: 3000K from the white LEDs " .. T.show(w))
  -- A colour picked while off is used on the next ON instead of the on-mode colour.
  sim:proxy(l, "OFF", {}); sim:advance(50)
  sim:proxy(l, "SET_COLOR_TARGET", color(0.30, 0.60)); sim:proxy(l, "ON", {}); sim:advance(100)
  T.near(cx(), 0.30, 0.001, "colour picked while off wins on the next ON")
  -- Colour sequences (proxy-driven): brightness + colour, or colour only.
  sim:proxy(l, "COLOR_SEQUENCE_COMMAND", { X = 0.15, Y = 0.06, BRIGHTNESS = 80, TIME = 0, COLOR_MODE = 0 }); sim:advance(50)
  T.eq(lvl(), 80, "sequence step: brightness"); T.near(cx(), 0.15, 0.001, "sequence step: colour")
  sim:proxy(l, "COLOR_SEQUENCE_COMMAND", { X = 0.64, Y = 0.33, TIME = 0, COLOR_MODE = 0 }); sim:advance(50)
  T.near(cx(), 0.64, 0.001, "colour-only sequence step"); T.eq(lvl(), 80, "brightness kept")
  -- SET_ALL_LED: every button LED to one colour.
  sim:clear(l)
  sim:proxy(l, "SET_ALL_LED", { COLOR = "ff0000" })
  local infos = sim:notifies(l, "BUTTON_INFO")
  T.eq(#infos, 3, "BUTTON_INFO for all three buttons")
  T.ok(infos[1].raw.ON_COLOR == "ff0000" and infos[3].raw.OFF_COLOR == "ff0000", "all LEDs ff0000")
  -- A press on the Off button link binding (301).
  sim:call(l, "ReceivedFromProxy", 301, "DO_CLICK", {}); sim:advance(1000)
  T.eq(lvl(), 0, "DO_CLICK on the Off link turns it off")
  sim:call(l, "ReceivedFromProxy", 302, "DO_CLICK", {}); sim:advance(1000)
  T.ok(lvl() > 0, "DO_CLICK on the Toggle link turns it back on")
  -- An Action is not a gateway message (it was logged as "from gateway: LUA_ACTION").
  sim:action(l, "SHOW_PROXY_CAPS")
  local noise = false
  for _, line in ipairs(l.errorlog) do if line:find("from gateway: LUA_ACTION", 1, true) then noise = true end end
  T.ok(not noise, "Actions are not logged as gateway messages")
  -- The app's button-link binding requests.
  local ui = rawget(l.env, "UIRequest")
  T.eq(ui("GET_BUTTON_LINK_BINDING_TOGGLE", {}), "<BUTTON_LINK_BINDING_TOGGLE><ID>302</ID></BUTTON_LINK_BINDING_TOGGLE>", "UIRequest: toggle link = 302")
  T.eq(ui("GET_BUTTON_LINK_BINDING_UP", {}), "<BUTTON_LINK_BINDING_UP><ID>300</ID></BUTTON_LINK_BINDING_UP>", "UIRequest: on link = 300")
  -- Scene presets resolve from what the proxy PUSHED when GET_SETUP has nothing.
  l.proxy_setup = ""
  sim:proxy(l, "UPDATE_BRIGHTNESS_PRESET", { COMMAND = "ADDED", ID = 6, LEVEL = 55 })
  sim:proxy(l, "PUSH_SCENE", { SCENE_ID = 8, ELEMENTS = "<element><delay>0</delay><rate>0</rate><level>100</level><brightnessEnabled>True</brightnessEnabled><brightnessPresetID>6</brightnessPresetID></element>", FLASH = "False", IGNORE_RAMP = "False" })
  sim:proxy(l, "ACTIVATE_SCENE", { SCENE_ID = 8 }); sim:advance(100)
  T.eq(lvl(), 55, "scene preset from a pushed UPDATE_BRIGHTNESS_PRESET")
  -- A light with no colour control is untouched by colour presets.
  local d = sim:load("dmx_light", 231, "Plain", { ["Fixture Type"] = "Single Color Dimmable", ["Channel Map"] = "dimmer", ["Start Address"] = "20" })
  d.proxy_setup = l.proxy_setup
  sim:bind(d, 1, node, 1, true); sim:init(d); sim:advance(50)
  sim:proxy(d, "ON", {}); sim:advance(50)
  T.eq(sim:slots(20, 20)[1], 255, "dimmer ON")
end

---------------------------------------------------------------------------------------------
---------------------------------------------------------------------------------------------
---------------------------------------------------------------------------------------------
T.section("light: a plain fixture is one pixel (emitters + Other Channels)")
do
  local sim, node, par1, par2 = rig()
  local P = par1.env.Properties
  T.eq({ P["Pixel Count"], P["Channels Per Pixel"], P["Channel Count"] }, { "1", "4", "0" }, "4ch par: one pixel of 4, no others")
  -- Adding a master dimmer: it goes BEFORE the emitters (where masters usually are).
  sim:set_property(par1, "Channel Count", "1")
  sim:set_property(par1, "Channel 1 Function", "Dimmer")
  T.eq(P["Channel Map"], "dimmer,red,green,blue,white", "a new Other Channel joins before the pixel")
  T.eq(P["Layout Summary"], "Ch 1 Dimmer | Ch 2 Red | Ch 3 Green | Ch 4 Blue | Ch 5 White", "summary of the plain fixture")
  -- Type change on the 8ch par keeps the Other Channels the new type allows.
  sim:set_property(par2, "Fixture Type", "RGB")
  T.eq(par2.env.Properties["Channel Map"], "dimmer,red,green,blue,strobe,program,macro_speed", "RGBW -> RGB: emitters reset, others kept")
  T.like(status(par2), "^OK", "and it runs")
  no_failures()
end

T.section("light: White Mode, measured calibration, Meter Test, Show Output")
do
  local sim, node, par1, par2 = rig()
  T.eq({ par1.hidden["White Mode"], par1.hidden["Color Calibration"], par1.hidden["Meter Test"] },
    { false, false, false }, "RGBW: White Mode, Color Calibration and Meter Test shown")
  T.eq(par1.hidden["Red Emitter Reading"], true, "readings hidden while calibration is Off")
  sim:proxy(par1, "SET_COLOR_TARGET", color(0.3127, 0.3290))
  sim:proxy(par1, "SET_LEVEL", { LEVEL = 100 })
  sim:advance(100)
  T.eq(sim:slots(1, 4), { 0, 0, 0, 255 }, "default: white = W alone (as Control4)")
  sim:set_property(par1, "White Mode", "All Emitters (Max Brightness)")
  sim:advance(100)
  T.eq(sim:slots(1, 4), { 255, 255, 255, 255 }, "All Emitters: white = RGB+W all at 255")
  sim:proxy(par1, "SET_COLOR_TARGET", color(0.64, 0.33))
  sim:advance(100)
  T.eq(sim:slots(1, 4), { 255, 0, 0, 0 }, "All Emitters: red unchanged")

  -- Calibration on with a bad reading: Status says so, output stays on Control4's maths.
  sim:set_property(par1, "Color Calibration", "Measured Emitters")
  T.eq({ par1.hidden["Red Emitter Reading"], par1.hidden["White Emitter Reading"] }, { false, false }, "readings shown when calibrating")
  T.like(status(par1), "CALIBRATION:.*Red Emitter Reading", "missing readings reported in Status")
  sim:set_property(par1, "Red Emitter Reading", "0.695, 0.304, 210")
  sim:set_property(par1, "Green Emitter Reading", "0.170, 0.700, 640")
  sim:set_property(par1, "Blue Emitter Reading", "0.135, 0.055, 95")
  sim:set_property(par1, "White Emitter Reading", "0.4600, 0.4110, 820")
  T.ok(not status(par1):find("CALIBRATION", 1, true), "complete readings clear the Status warning")
  sim:proxy(par1, "SET_COLOR_TARGET", color(0.4600, 0.4110))
  sim:set_property(par1, "White Mode", "White LED Only (as Control4)")
  sim:advance(100)
  T.eq(sim:slots(1, 4), { 0, 0, 0, 255 }, "calibrated: the W LED's own white is W alone")
  sim:proxy(par1, "SET_COLOR_TARGET", color(0.3127, 0.3290))
  sim:advance(100)
  local d = sim:slots(1, 4)
  T.ok(d[4] == 255 and d[3] > 10, "calibrated D65 on a 2700K W: W full + blue correction " .. T.show(d))
  local pr = C.predict({ red = C.parse_emitter("0.695,0.304,210"), green = C.parse_emitter("0.170,0.700,640"),
    blue = C.parse_emitter("0.135,0.055,95"), white = C.parse_emitter("0.46,0.411,820") }, d[1] / 255, d[2] / 255, d[3] / 255, d[4] / 255)
  T.near(pr, 0.3127, 0.002, "the bytes on the wire produce D65 (within 8-bit rounding)")
  sim:set_property(par1, "White Mode", "All Emitters (Max Brightness)")
  sim:advance(100)
  local m = sim:slots(1, 4)
  T.ok(m[1] + m[2] + m[3] > d[1] + d[2] + d[3] and math.max(m[1], m[2], m[3], m[4]) == 255, "calibrated All Emitters: brighter D65 " .. T.show(m))

  -- Show Output prints the bytes and the expected meter reading.
  par1.printed = {}
  sim:action(par1, "SHOW_OUTPUT")
  local text = table.concat(par1.printed, "\n")
  T.like(text, "DMX 1 red=" .. m[1], "Show Output lists the channel values")
  T.like(text, "Expected at the meter: x 0%.31", "Show Output predicts the meter reading")

  -- Meter Test: one emitter at full whatever the light is doing, then back.
  sim:proxy(par1, "SET_LEVEL", { LEVEL = 0 })
  sim:advance(100)
  sim:set_property(par1, "Meter Test", "Blue Only")
  sim:advance(100)
  T.eq(sim:slots(1, 4), { 0, 0, 255, 0 }, "Meter Test Blue Only: blue alone at full, light off or not")
  T.like(status(par1), "METER TEST ACTIVE", "Status flags the meter test")
  sim:set_property(par1, "Meter Test", "All Emitters Full")
  sim:advance(100)
  T.eq(sim:slots(1, 4), { 255, 255, 255, 255 }, "Meter Test All Emitters Full")
  sim:set_property(par1, "Meter Test", "Off")
  sim:advance(100)
  T.eq(sim:slots(1, 4), { 0, 0, 0, 0 }, "Meter Test Off: back to the light (off)")
  T.ok(not status(par1):find("METER TEST", 1, true), "and the Status flag clears")
  -- A real dimmer channel goes to full during the test.
  sim:set_property(par2, "Meter Test", "Red Only")
  sim:advance(100)
  T.eq(sim:slots(5, 9), { 255, 255, 0, 0, 0 }, "8ch par: dimmer full + red alone")
  sim:set_property(par2, "Meter Test", "Off")
  -- Identify is not clobbered by Meter Test Off.
  T.eq(par2.env.Properties["Meter Test"], "Off", "par2 test off")
  no_failures()
end

---------------------------------------------------------------------------------------------
T.section("calibration: tunable white, RGBWW, CCT channel, Extended hue wheel, Multi-Emitter")
do
  local sim = Sim.new()
  local node = sim:load("artnet_node", 100, "Stage Node", { ["Node IP Address"] = IP })
  local function light(id, name, props)
    local d = sim:load("dmx_light", id, name, props)
    sim:bind(d, 1, node, 1, true)
    return d
  end
  local tw = light(230, "TW Tape", { ["Fixture Type"] = "Tunable White", ["Channel Map"] = "warm_white,cool_white", ["Start Address"] = "1" })
  local ww5 = light(231, "RGBWW Tape", { ["Fixture Type"] = "RGBWW", ["Channel Map"] = "red,green,blue,warm_white,cool_white", ["Start Address"] = "11" })
  local cct = light(232, "CCT Downlight", { ["Fixture Type"] = "Tunable White", ["Channel Map"] = "dimmer,cct", ["Start Address"] = "21" })
  local ext = light(233, "HSI Wash", { ["Fixture Type"] = "Extended Range / High Color Gamut", ["Channel Map"] = "dimmer,saturation,hue,hue_fine", ["Start Address"] = "31" })
  local mul = light(234, "RGBAL+W", { ["Fixture Type"] = "Multi-Emitter (Measured)", ["Channel Map"] = "red,green,blue,amber,lime,white,uv", ["Start Address"] = "41" })
  for _, d in ipairs({ tw, ww5, cct, ext, mul }) do sim:init(d) end
  sim:init(node); sim:advance(100)
  local function kxy(k) return C.kelvin_to_xy(k) end
  local function ct(x, y) return { LIGHT_COLOR_TARGET_X = x, LIGHT_COLOR_TARGET_Y = y, LIGHT_COLOR_TARGET_MODE = 1 } end
  local function on(d, target)
    sim:proxy(d, "SET_COLOR_TARGET", target)
    sim:proxy(d, "SET_LEVEL", { LEVEL = 100 })
    sim:advance(100)
  end
  local function set(d, props) for k, v in pairs(props) do sim:set_property(d, k, v) end end

  -- What each type offers.
  T.eq({ tw.hidden["Color Calibration"], tw.hidden["White Mode"] }, { false, true }, "tunable white: calibration, no White Mode")
  set(tw, { ["Color Calibration"] = "Measured Emitters" })
  T.eq({ tw.hidden["Warm White Emitter Reading"], tw.hidden["Cool White Emitter Reading"], tw.hidden["Red Emitter Reading"] },
    { false, false, true }, "tunable white asks for warm + cool readings only")
  T.like(status(tw), "CALIBRATION:.*Warm White Emitter Reading", "missing readings reported")
  -- Readings: warm 2700K-ish, cool 6500K-ish. CCT Min/Max follow the meter.
  local WW, CW = "0.4600, 0.4110, 900", "0.3130, 0.3370, 1000"
  set(tw, { ["Warm White Emitter Reading"] = WW, ["Cool White Emitter Reading"] = CW })
  T.ok(not status(tw):find("CALIBRATION", 1, true), "readings complete")
  local kw = C.xy_to_kelvin(0.46, 0.411)
  T.eq(tw.env.Properties["CCT Min (K)"], tostring(math.floor(kw / 10 + 0.5) * 10), "CCT Min set from the warm reading")
  local caps = sim:last_notify(tw, "DYNAMIC_CAPABILITIES_CHANGED").params
  T.eq(tostring(caps.color_correlated_temperature_min), tw.env.Properties["CCT Min (K)"], "and the app's temperature range follows")
  on(tw, ct(kxy(4000)))
  local b = sim:slots(1, 2)
  local em = { warm_white = C.parse_emitter(WW), cool_white = C.parse_emitter(CW) }
  local px, py = C.predict(em, { warm_white = b[1] / 255, cool_white = b[2] / 255 })
  T.near(C.xy_to_kelvin(px, py), 4000, 15, "calibrated tunable white: 4000K on the wire is 4000K at the meter " .. T.show(b))
  T.eq(math.max(b[1], b[2]), 255, "stronger LED at full")

  -- RGBWW: Standard = whites only; RGB White Mixing / All Emitters add RGB and hit the xy exactly.
  set(ww5, { ["Color Calibration"] = "Measured Emitters", ["Red Emitter Reading"] = "0.695, 0.304, 210",
    ["Green Emitter Reading"] = "0.170, 0.700, 640", ["Blue Emitter Reading"] = "0.135, 0.055, 95",
    ["Warm White Emitter Reading"] = WW, ["Cool White Emitter Reading"] = CW })
  T.ok(not status(ww5):find("CALIBRATION", 1, true), "RGBWW readings complete")
  local x4, y4 = kxy(4000)
  on(ww5, ct(x4, y4))
  local s1 = sim:slots(11, 15)
  T.ok(s1[1] == 0 and s1[2] == 0 and s1[3] == 0, "RGBWW Standard: whites only " .. T.show(s1))
  local em5 = { red = C.parse_emitter("0.695,0.304,210"), green = C.parse_emitter("0.170,0.700,640"),
    blue = C.parse_emitter("0.135,0.055,95"), warm_white = em.warm_white, cool_white = em.cool_white }
  local function pred5(v) return C.predict(em5, { red = v[1] / 255, green = v[2] / 255, blue = v[3] / 255, warm_white = v[4] / 255, cool_white = v[5] / 255 }) end
  set(ww5, { ["Tunable White Mode"] = "RGB White Mixing" }); sim:advance(100)
  local s2 = sim:slots(11, 15)
  local x2, y2, l2 = pred5(s2)
  T.ok(math.abs(x2 - x4) < 0.002 and math.abs(y2 - y4) < 0.002, "RGB White Mixing: exactly on the 4000K point " .. T.show(s2))
  set(ww5, { ["Tunable White Mode"] = "All Emitters (Max Brightness)" }); sim:advance(100)
  local s3 = sim:slots(11, 15)
  local x3, y3, l3 = pred5(s3)
  T.ok(math.abs(x3 - x4) < 0.002 and math.abs(y3 - y4) < 0.002 and l3 >= l2 - 1, "All Emitters: same point, at least as bright " .. T.show(s3))

  -- CCT channel: the readings map Kelvin to the channel value the fixture really needs.
  T.eq(cct.hidden["Warm White Emitter Reading"], true, "CCT-channel fixture: no emitter readings")
  set(cct, { ["Color Calibration"] = "Measured Emitters" })
  T.eq({ cct.hidden["CCT Channel 0 Reading"], cct.hidden["CCT Channel 255 Reading"] }, { false, false }, "CCT channel readings shown")
  local pts = { [0] = 2650, [64] = 3000, [128] = 3700, [191] = 4800, [255] = 6400 }
  for v, k in pairs(pts) do
    local x, y = C.kelvin_to_xy(k)
    sim:set_property(cct, "CCT Channel " .. v .. " Reading", string.format("%.5f, %.5f", x, y))
  end
  T.ok(not status(cct):find("CALIBRATION", 1, true), "CCT readings complete")
  T.ok(math.abs(tonumber(cct.env.Properties["CCT Min (K)"]) - 2650) <= 30 and math.abs(tonumber(cct.env.Properties["CCT Max (K)"]) - 6400) <= 30,
    "CCT Min/Max from the CCT readings")
  on(cct, ct(kxy(3700)))
  T.ok(math.abs(sim:slots(22, 22)[1] - 128) <= 2, "3700K -> channel ~128, where the fixture measured 3700K (linear would give " ..
    math.floor((3700 - 2650) / (6400 - 2650) * 255) .. ")")
  sim:set_property(cct, "Meter Test", "CCT Channel 191")
  sim:advance(100)
  T.eq(sim:slots(21, 22), { 255, 191 }, "Meter Test CCT Channel 191: dimmer full, CCT 191")
  sim:set_property(cct, "Meter Test", "Off")

  -- Extended: a fixture whose hue channel starts 30 deg away from red.
  set(ext, { ["Color Calibration"] = "Measured Emitters" })
  T.eq(ext.hidden["Hue 0 Reading"], false, "Extended: hue wheel readings shown")
  for i = 0, 11 do
    local ang = math.rad(i * 30 + 30)
    sim:set_property(ext, "Hue " .. (i * 30) .. " Reading", string.format("%.5f, %.5f", 0.3127 + 0.2 * math.cos(ang), 0.3290 + 0.2 * math.sin(ang)))
  end
  sim:set_property(ext, "Hue White Reading", "0.3127, 0.3290")
  T.ok(not status(ext):find("CALIBRATION", 1, true), "wheel readings complete")
  -- A colour 50 deg around the white point, 60% out: hue channel 20 deg, saturation 60%.
  local tx, ty = 0.3127 + 0.12 * math.cos(math.rad(50)), 0.3290 + 0.12 * math.sin(math.rad(50))
  sim:proxy(ext, "SET_COLOR_TARGET", color(tx, ty)); sim:proxy(ext, "SET_LEVEL", { LEVEL = 100 }); sim:advance(100)
  local e = sim:slots(31, 34)
  local hue = (e[3] * 256 + e[4]) / 65535 * 360
  -- Between readings the wheel's edge is the straight line between them (radius 0.2 cos15/cos5 here).
  local want_sat = math.floor(255 * 0.12 / (0.2 * math.cos(math.rad(15)) / math.cos(math.rad(5))) + 0.5)
  T.ok(math.abs(hue - 20) < 0.5 and math.abs(e[2] - want_sat) <= 1, string.format("measured wheel: hue %.1f deg (want 20), sat %d (want %d)", hue, e[2], want_sat))
  sim:set_property(ext, "Meter Test", "Hue 90")
  sim:advance(100)
  local mt = sim:slots(31, 34)
  T.ok(mt[1] == 255 and mt[2] == 255 and math.abs((mt[3] * 256 + mt[4]) / 65535 * 360 - 90) < 0.1, "Meter Test Hue 90 " .. T.show(mt))
  sim:set_property(ext, "Meter Test", "Off")

  -- Multi-Emitter: amber and lime are MIXED (not Set Control), UV stays Set Control.
  local items = mul.env.GetCommandParamList("Set Control", "Control")
  local has = {}
  for _, it in ipairs(items) do has[it] = true end
  T.ok(has["UV"] and not has["Amber"] and not has["Lime"], "Multi-Emitter: UV is a control, amber/lime are mixed")
  set(mul, { ["Color Calibration"] = "Measured Emitters" })
  T.eq({ mul.hidden["Amber Emitter Reading"], mul.hidden["Lime Emitter Reading"], mul.hidden["Cyan Emitter Reading"] },
    { false, false, true }, "readings for the emitters present only")
  local R = { red = "0.700, 0.299, 180", green = "0.170, 0.720, 520", blue = "0.135, 0.050, 90",
    amber = "0.575, 0.423, 400", lime = "0.410, 0.560, 900", white = "0.3800, 0.3770, 1100" }
  local labels = { red = "Red", green = "Green", blue = "Blue", amber = "Amber", lime = "Lime", white = "White" }
  local emm = {}
  for role, v in pairs(R) do sim:set_property(mul, labels[role] .. " Emitter Reading", v); emm[role] = C.parse_emitter(v) end
  T.ok(not status(mul):find("CALIBRATION", 1, true), "multi readings complete")
  local caps2 = sim:last_notify(mul, "DYNAMIC_CAPABILITIES_CHANGED").params
  T.ok(caps2.supports_color == true and caps2.supports_color_correlated_temperature == true, "Multi-Emitter: picker and temperature")
  local function predm()
    local v = sim:slots(41, 46)
    local x, y = C.predict(emm, { red = v[1] / 255, green = v[2] / 255, blue = v[3] / 255, amber = v[4] / 255, lime = v[5] / 255, white = v[6] / 255 })
    return x, y, v
  end
  sim:proxy(mul, "SET_COLOR_TARGET", color(0.52, 0.42)); sim:proxy(mul, "SET_LEVEL", { LEVEL = 100 }); sim:advance(100)
  local mx, my, v = predm()
  T.ok(math.abs(mx - 0.52) < 0.002 and math.abs(my - 0.42) < 0.002, "Multi-Emitter: a warm amber colour is exact " .. T.show(v))
  T.ok(v[4] > 0, "and amber is in the mix")
  sim:set_property(mul, "Meter Test", "Lime Only")
  sim:advance(100)
  T.eq(sim:slots(41, 47), { 0, 0, 0, 0, 255, 0, 0 }, "Meter Test Lime Only (UV untouched at its default)")
  sim:set_property(mul, "Meter Test", "Off")
  mul.printed = {}
  sim:action(mul, "SHOW_OUTPUT")
  T.like(table.concat(mul.printed, "\n"), "Expected at the meter: x 0%.5", "Show Output predicts the multi-emitter mix")
  no_failures()
end

T.section("negative controls: the checks above can fail")
do
  -- If the frame decoder or the slot helper were broken, every "reaches the wire" check would be
  -- meaningless. Poke a known value in and read it back.
  local sim, node = rig()
  sim:set_property(node, "Test Start Channel", "17")
  sim:set_property(node, "Test Ch 1", "201")
  sim:set_property(node, "Test Channels", "1")
  sim:advance(50)
  T.eq(sim:slots(17, 17)[1], 201, "decoder reads a known injected value")
  -- A one-shot timer must fire exactly once in the stub (a stub that repeated it would hide the
  -- YAS209 one-shot-poll bug class).
  local count = 0
  node.env.C4:SetTimer(10, function() count = count + 1 end)
  sim:advance(1000)
  T.eq(count, 1, "one-shot timers fire once")
  local ok = pcall(function() return node.env.C4:ReadFile("x") end)
  T.ok(not ok, "an undocumented C4 call raises instead of silently passing")
end

T.finish()
