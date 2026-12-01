--[[
  Offline harness for the Integra CDC-3.4 driver. No controller, no changer.

  lua test/simharness.lua <archetype> <script>

  archetype (the simulated changer on RS-232):
    player   answers ISCP on unit 3 / CR: PWR and SST queries, N/A to anything else
    silent   never replies (cable wrong, or a changer that only listens)
    echo     replies to EVERY query with "01" - the negative control must catch this
    unit7lf  like player but on unit 7 with LF endings (detect must find both)

  script: comma-separated steps, run in order with 1s of virtual time between them
    DETECT | STATUS | RAW | TESTIR | KEY_<name> | PROXY:<CMD>[:k=v;k=v] | PROP:<name>=<value>
    | WAIT:<seconds>

  Proves LOGIC only: the simulated changer's vocabulary is the harness author's guess, exactly
  like the driver's. Only the real changer can say which mnemonics are real.
]]

local archetype, script = arg[1] or "player", arg[2] or "DETECT"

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
local dev = { unit = "3", eol = "\r", power = "01", sst = "03" }
if archetype == "unit7lf" then dev.unit, dev.eol = "7", "\n" end

local function reply(s) addTimer(40, function() ReceivedFromSerial(1, s .. "\26\r\n") end) end

local function deviceReceive(data)
  table.insert(tx, data)
  if archetype == "silent" then return end
  local unit, body, eol = data:match("^!(.)(.-)([\r\n]+)$")
  if not unit then return end
  if archetype ~= "echo" and (unit ~= dev.unit or eol ~= dev.eol) then return end
  local key, q = body:match("^(%u%u%u)(QSTN)$")
  if archetype == "echo" then
    if key then reply("!" .. unit .. key .. "01") end
    return
  end
  if key == "PWR" then reply("!" .. unit .. "PWR" .. dev.power)
  elseif key == "SST" then reply("!" .. unit .. "SST" .. dev.sst)
  elseif key then reply("!" .. unit .. key .. "N/A")
  elseif body == "PWR01" then dev.power = "01"; reply("!" .. unit .. "PWR01")
  elseif body == "PWR00" then dev.power = "00"; reply("!" .. unit .. "PWR00")
  elseif body == "PLYUP" then dev.sst = "01"; reply("!" .. unit .. "SST01")
  elseif body == "PAS" then dev.sst = "02"; reply("!" .. unit .. "SST02")
  elseif body == "STP" then dev.sst = "03"; reply("!" .. unit .. "SST03")
  end
end

-------------------------------------------------------------------- C4 stubs
Properties = {
  ["Control Method"] = "Serial (IR fallback)", ["ISCP Unit Type"] = "Auto-detect",
  ["Serial Command Set"] = "ISCP Player (PWR/PLY/STP)", ["Line Ending"] = "CR",
  ["Status Poll Seconds"] = "15", ["Command Delay Milliseconds"] = "150",
  ["Power On Delay Seconds"] = "3", ["Log Serial Traffic"] = "Off",
  ["Raw ISCP Command"] = "PWRQSTN", ["Log Level"] = "3 - Info", ["Log Mode"] = "Print",
}
PersistData = {}
local props = {}
C4 = {
  UpdateProperty = function(_, n, v) props[n] = v; Properties[n] = Properties[n] and v or Properties[n] end,
  ErrorLog = function() end,
  SetTimer = function(_, ms, fn, rep) return addTimer(ms, fn, rep) end,
  SendToSerial = function(_, b, d) assert(b == 1, "serial on wrong binding " .. tostring(b)); deviceReceive(d) end,
  SendIR = function(_, b, id) assert(b == 2, "IR on wrong binding " .. tostring(b)); table.insert(irFired, id) end,
  SendToProxy = function(_, b, cmd) table.insert(proxyNotes, cmd) end,
  FireEvent = function(_, n) table.insert(events, n) end,
  GetDeviceID = function() return 100 end,
  GetBoundProviderDevice = function() return 42 end,
}
-- Read-only properties are written by the driver; mirror ones the driver reads back.
local _upd = C4.UpdateProperty
C4.UpdateProperty = function(self, n, v) props[n] = v; if n == "Line Ending" then Properties[n] = v end end

-------------------------------------------------------------------- load driver, declared IR ids
local declared = {}
for id in io.open("driver.xml"):read("a"):gmatch("<ircode><id>(%d+)</id>") do declared[tonumber(id)] = true end
local realSendIR = C4.SendIR
C4.SendIR = function(self, b, id)
  assert(declared[id], "driver fired UNDECLARED IR code " .. tostring(id))
  realSendIR(self, b, id)
end

local src = io.open("driver.lua"):read("a"):gsub("@BUILD@", "sim")
assert(load(src, "driver.lua"))()
OnDriverLateInit()

-------------------------------------------------------------------- run script
local t = 1000
for step in script:gmatch("[^,]+") do
  runUntil(t)
  local name = step
  if step == "DETECT" then ExecuteCommand("LUA_ACTION", { ACTION = "DetectProtocol" })
  elseif step == "STATUS" then ExecuteCommand("LUA_ACTION", { ACTION = "GetStatus" })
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
  elseif step == "SILENCE" then archetype = "silent"
  elseif step == "REVIVE" then archetype = "player"
  elseif step:match("^FRONTPANEL:") then           -- changer announces a change unprompted
    local msg = step:match("^FRONTPANEL:(.*)$")
    ReceivedFromSerial(1, "!" .. dev.unit .. msg .. "\26")
  elseif step:match("^WAIT:") then t = t + tonumber(step:match("%d+")) * 1000
  end
  t = t + 1000
  if step == "DETECT" then t = t + 45000 end
end
runUntil(t + 2000)

-------------------------------------------------------------------- report
print("\n==== RESULT (" .. archetype .. ") ====")
for _, k in ipairs({ "Detected Unit Type", "Line Ending", "Serial Link", "Power State", "Transport State",
                     "Status Keys Seen", "Last Serial Message" }) do
  print(string.format("  %-20s %s", k, tostring(props[k])))
end
local non = {}
for _, d in ipairs(tx) do if not d:find("QSTN") then non[#non + 1] = (d:gsub("[\r\n]", "")) end end
print("  serial commands      " .. (#non > 0 and table.concat(non, " ") or "none"))
local irs = {}
for _, id in ipairs(irFired) do irs[#irs + 1] = tostring(id) end
print("  IR fired             " .. (#irs > 0 and table.concat(irs, " ") or "none"))
print("  proxy notifications  " .. (#proxyNotes > 0 and table.concat(proxyNotes, " ") or "none"))
print("  events               " .. (#events > 0 and table.concat(events, " ") or "none"))
print(string.format("  serial frames sent   %d", #tx))
