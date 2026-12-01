--[[
  Offline harness for the Integra CDC-3.4 driver. No controller, no changer.

  lua test/simharness.lua <archetype> "<steps>"

  archetype (the simulated changer on RS-232, built from Onkyo's protocol sheet v1.00):
    changer   behaves per the sheet: unit 4, ?STxx questions, EOF-terminated notices,
              unsolicited notices on every change while PMS is 01
    quiet     same, but never sends unsolicited notices (answers questions only)
    silent    never replies at all (wrong cable)

  steps (comma-separated, 1s of virtual time apart):
    STATUS | RAW | TESTIR | KEY_<name> | PROXY:<CMD>[:k=v;k=v] | PROP:<name>=<value>
    | FRONTPANEL:<cmd>   (someone presses a button on the changer itself)
    | SILENCE | REVIVE   (cable pulled / restored)  | WAIT:<seconds>

  Proves LOGIC against the published protocol. Only the real changer proves the changer.
]]

local archetype, script = arg[1] or "changer", arg[2] or "STATUS"

-------------------------------------------------------------------- virtual time + timers
local now, timers, seq = 0, {}, 0
local function addTimer(ms, fn, rep)
  seq = seq + 1
  local t = { at = now + ms, ms = ms, fn = fn, rep = rep, id = seq, fires = 0 }
  function t:Cancel() self.dead = true end
  table.insert(timers, t)
  return t
end
local function runUntil(limit)
  while true do
    table.sort(timers, function(a, b) if a.at == b.at then return a.id < b.id end return a.at < b.at end)
    local t = timers[1]
    if not t or t.at > limit then break end
    table.remove(timers, 1)
    if not t.dead then
      now = t.at
      t.fires = t.fires + 1
      t.fn(t)
      if t.rep and not t.dead and t.fires < 50 then t.at = now + t.ms; table.insert(timers, t) end
    end
  end
  now = limit
end

-------------------------------------------------------------------- simulated changer
local tx, irFired, events, proxyNotes = {}, {}, {}, {}
local dev = {
  sst = "00", disc = 1, track = 1, entry = "", rp = "00", rn = "00", mm = "00", ms = "00",
  pms = "01", slots = { "04", "04", "00", "07", "04", "00" },
  tracks = { [1] = 12, [2] = 30, [4] = 99, [5] = 8 },
  names = { CDN = "Kind of Blue", CTN = "So What", CTI = "So What", CAR = "Miles Davis", CAL = "Kind of Blue" },
}

local function send(s) addTimer(30, function() ReceivedFromSerial(1, "!4" .. s .. "\26") end) end
local function notify(s) if archetype == "changer" and dev.pms == "01" then send(s) end end

local Q = {
  ST = function() return "SST" .. dev.sst end,
  DS = function() return "DST" .. (dev.slots[dev.disc] or "00") end,
  CD = function() return string.format("CDS%02d", dev.disc) end,
  CT = function() return string.format("CTS%03d", dev.track) end,
  CF = function() return "CFSALL" end,
  RP = function() return "RPS" .. dev.rp end, RN = function() return "RNS" .. dev.rn end,
  MM = function() return "MMS" .. dev.mm end, MS = function() return "MST" .. dev.ms end,
  FS = function() return dev.sst == "01" and "FST01" or "FST07" end,
  DN = function() return "CDN" .. dev.names.CDN end, TN = function() return "CTN" .. dev.names.CTN end,
  TI = function() return "CTI" .. dev.names.CTI end, AR = function() return "CAR" .. dev.names.CAR end,
  AL = function() return "CAL" .. dev.names.CAL end,
}

local function setSst(v) if dev.sst ~= v then dev.sst = v; notify("SST" .. v) end end
local function setTrack(n) dev.track = n; notify(string.format("CTS%03d", n)); notify("CTN" .. dev.names.CTN) end
local function setDisc(n)
  dev.disc = n; dev.track = 1
  notify(string.format("CDS%02d", n)); notify("DST" .. dev.slots[n]); notify("CTS001")
  if dev.slots[n] ~= "00" then setSst("01") end   -- "playback starts automatically"
end

local function deviceCommand(body)
  local c, p = body:sub(1, 3), body:sub(4)
  if c == "?ST" then if Q[p] then send(Q[p]()) end return end
  if c == "?CH" then local i = tonumber(p); if dev.slots[i] then send(string.format("C%02d%s", i, dev.slots[i])) end return end
  if c == "PMS" then dev.pms = p; send("SPM" .. p); return end
  if c == "PWR" then
    local on = (p == "01") or (p == "02" and dev.sst == "00")
    setSst(on and (dev.sst == "00" and "03" or dev.sst) or "00"); return
  end
  if dev.sst == "00" then return end                      -- standby: nothing else works
  if c == "PLY" then setSst("01")
  elseif c == "STP" then setSst("03")
  elseif c == "PAS" then setSst("02")
  elseif c == "SKP" then setTrack(math.max(1, dev.track + (p == "UP" and 1 or -1)))
  elseif c == "DSC" then
    local n = tonumber(p) or (p == "UP" and dev.disc % 6 + 1) or ((dev.disc + 4) % 6 + 1)
    setDisc(n)
  elseif c == "NUM" then
    local d = (p == "10") and "+" or tostring(tonumber(p))
    if d ~= "+" then dev.entry = (dev.entry .. d):sub(-3) end
    notify("TTS" .. dev.entry)
  elseif c == "SRC" and p == "TR" then
    local n = tonumber(dev.entry); dev.entry = ""
    if n and n >= 1 and n <= (dev.tracks[dev.disc] or 0) then setTrack(n); setSst("01") end
  elseif c == "RPT" then dev.rp = dev.rp == "01" and "00" or "01"; notify("RPS" .. dev.rp)
  elseif c == "RND" then dev.rn = dev.rn == "01" and "00" or "01"; notify("RNS" .. dev.rn)
  elseif c == "MEM" then dev.mm = dev.mm == "01" and "00" or "01"; notify("MMS" .. dev.mm)
  elseif c == "DIM" then
    if p == "DN" then dev.ms = string.format("%02d", (tonumber(dev.ms) + 1) % 4) else dev.ms = p end
    notify("MST" .. dev.ms)
  end
end

local function deviceReceive(data)
  table.insert(tx, data)
  if archetype == "silent" then return end
  local unit, body = data:match("^!(.)(.-)[\r\n]+$")
  if unit ~= "4" then return end            -- the sheet: unit type 4 only
  deviceCommand(body)
end

-------------------------------------------------------------------- C4 stubs
Properties = {
  ["Control Method"] = "Serial", ["Line Ending"] = "CR", ["Status Poll Seconds"] = "30",
  ["Command Delay Milliseconds"] = "150", ["Power On Delay Seconds"] = "3",
  ["Repeat"] = "Off", ["Random"] = "Off", ["Memory"] = "Off", ["Display Dimmer"] = "Bright",
  ["Log Serial Traffic"] = "Off", ["Raw ISCP Command"] = "?STST",
  ["Log Level"] = "3 - Info", ["Log Mode"] = "Print",
}
PersistData = {}
local props, propWrites = {}, {}
C4 = {
  -- Like Composer: UpdateProperty changes the value the driver reads back, and it does fire
  -- OnPropertyChanged. That is exactly the echo path the driver must guard against.
  UpdateProperty = function(_, n, v)
    props[n] = v
    propWrites[n] = (propWrites[n] or 0) + 1
    if Properties[n] ~= nil and Properties[n] ~= v then
      Properties[n] = v
      if OnPropertyChanged then OnPropertyChanged(n) end
    end
  end,
  ErrorLog = function() end,
  SetTimer = function(_, ms, fn, rep) return addTimer(ms, fn, rep) end,
  SendToSerial = function(_, b, d) assert(b == 1, "serial on wrong binding " .. tostring(b)); deviceReceive(d) end,
  SendToProxy = function(_, b, cmd) table.insert(proxyNotes, cmd) end,
  FireEvent = function(_, n) table.insert(events, n) end,
  GetDeviceID = function() return 100 end,
  GetBoundProviderDevice = function() return 42 end,
}

local declared = {}
for id in io.open("driver.xml"):read("a"):gmatch("<ircode><id>(%d+)</id>") do declared[tonumber(id)] = true end
C4.SendIR = function(_, b, id)
  assert(b == 2, "IR on wrong binding " .. tostring(b))
  assert(declared[id], "driver fired UNDECLARED IR code " .. tostring(id))
  table.insert(irFired, id)
end

local src = io.open("driver.lua"):read("a"):gsub("@BUILD@", "sim")
assert(load(src, "driver.lua"))()
OnDriverLateInit()

-------------------------------------------------------------------- run script
local t = 3000
for step in script:gmatch("[^,]+") do
  runUntil(t)
  if step == "STATUS" then ExecuteCommand("LUA_ACTION", { ACTION = "GetStatus" })
  elseif step == "RAW" then ExecuteCommand("LUA_ACTION", { ACTION = "SendRaw" })
  elseif step == "TESTIR" then ExecuteCommand("LUA_ACTION", { ACTION = "TestIr" })
  elseif step:match("^KEY_") then ExecuteCommand("LUA_ACTION", { ACTION = step })
  elseif step:match("^PROXY:") then
    local cmd, ps = step:match("^PROXY:([^:]+):?(.*)$")
    local tp = {}
    for k, v in ps:gmatch("(%w+)=(%w+)") do tp[k] = v end
    ReceivedFromProxy(5001, cmd, tp)
  elseif step:match("^PROP:") then
    local n, v = step:match("^PROP:(.-)=(.*)$")
    Properties[n] = v; OnPropertyChanged(n)
  elseif step:match("^FRONTPANEL:") then deviceCommand(step:match("^FRONTPANEL:(.*)$"))
  elseif step == "SILENCE" then archetype = "silent"
  elseif step == "REVIVE" then archetype = "changer"
  elseif step:match("^WAIT:") then t = t + tonumber(step:match("%d+")) * 1000
  end
  t = t + 1000
end
runUntil(t + 8000)

-------------------------------------------------------------------- report
print("\n==== RESULT (" .. archetype .. ") ====")
for _, k in ipairs({ "Serial Link", "Power State", "Transport State", "Current Disc", "Disc Type",
    "Current Track", "Track Name", "Artist", "Album", "Disc Slots", "Digital Output Rate",
    "Repeat", "Random", "Display Dimmer" }) do
  print(string.format("  %-20s %s", k, tostring(Properties[k] ~= nil and Properties[k] or props[k])))
end
local cmds = {}
for _, d in ipairs(tx) do
  local b = d:gsub("[\r\n]", "")
  if not b:find("?", 1, true) then cmds[#cmds + 1] = b end
end
print("  commands sent        " .. (#cmds > 0 and table.concat(cmds, " ") or "none"))
local irs = {}
for _, id in ipairs(irFired) do irs[#irs + 1] = tostring(id) end
print("  IR fired             " .. (#irs > 0 and table.concat(irs, " ") or "none"))
print("  proxy notifications  " .. (#proxyNotes > 0 and table.concat(proxyNotes, " ") or "none"))
print("  events               " .. (#events > 0 and table.concat(events, " ") or "none"))
print(string.format("  changer state        sst=%s disc=%d track=%d repeat=%s random=%s dim=%s",
  dev.sst, dev.disc, dev.track, dev.rp, dev.rn, dev.ms))
print(string.format("  serial frames sent   %d", #tx))
