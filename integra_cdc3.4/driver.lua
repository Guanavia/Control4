--[[
    Integra CDC-3.4 six-disc CD changer - Control4 DriverWorks driver.

    PROTOCOL SOURCE: Onkyo's "Integra Serial Communication Protocol for CD Player/CD Changer",
    Version 1.00, 19 Sept 2003 (RS-232_CD.xls, research/rc_protocol/). Written for the CDC-3.4.
    Everything on the serial side below comes from that sheet:
      * RS-232: 9600 8N1, no flow control, DB9 female (2 TX, 3 RX, 5 GND).
        STRAIGHT-THROUGH cable to a Control4 controller (hardware-confirmed 2026-12). Integra's
        sheet says null modem only for a Xantech MRC-88; do not generalise it.
      * Controller -> changer: "!4" + 3-char command + parameter + CR (or LF, or CR LF).
      * Changer -> controller: "!4" + 3-char notice + parameter + EOF (0x1A).
      * Questions are "!4?STxx" (NOT the receiver-style "QSTN"); the reply is the notice.
      * Unsolicited status on every change once "PMS01" has been sent (on by default).
      * There is no power-status notice: SST 00 IS standby.

    TWO CONTROL SURFACES, chosen by Control Method:
      * Serial (binding 1): two-way. Every proxy function has a serial command.
      * IR (binding 2): one-way. 55 codes carried verbatim from Control4's CDC-3.4 [IR] driver.

    Lessons carried over from the YAS-209/YAS-108 drivers, all of which cost a hardware session:
      * C4:Log does not exist; C4:ErrorLog does.
      * Composer Actions arrive via ExecuteCommand as "LUA_ACTION" with the name in tParams.ACTION.
      * The IR connection must be id 2 with class IR_OUT in a lua_gen driver.
      * Repeating timers must pass bRepeat=true; Reset() on a fired one-shot does not re-arm.
      * Diagnostics a dealer deliberately ran must not be silenceable by a log level.
      * Never display a value the driver cannot stand behind; never show a protocol token.
      * Never resolve a toggle against cached state: read the device, then toggle if needed.
]]

-------------------------------------------------
-- CONSTANTS
-------------------------------------------------
local SERIAL_BINDING = 1
local IR_BINDING     = 2
local PROXY_BINDING  = 5001
local UNIT           = "4"    -- "4 for CD Player/CD Changer" (protocol sheet)

-- IR code ids. MUST match <irsection> in driver.xml (build.sh cross-checks both directions).
local IR = {
  PLAY = 1, STOP = 2, PAUSE = 3, SKIP_FWD = 4, SKIP_REV = 5, FAST_FWD = 6, FAST_REV = 7,
  NUM0 = 10, NUM1 = 11, NUM2 = 12, NUM3 = 13, NUM4 = 14, NUM5 = 15, NUM6 = 16, NUM7 = 17,
  NUM8 = 18, NUM9 = 19, NUM10 = 20,
  POWER_ON = 101, POWER_OFF = 102, POWER_TOGGLE = 103, OPEN_CLOSE = 117, DISPLAY = 125,
  GT10 = 17836,
  TRK11 = 17826, TRK12 = 17827, TRK13 = 17828, TRK14 = 17829, TRK15 = 17830,
  TRK16 = 17831, TRK17 = 17832, TRK18 = 17833, TRK19 = 17834, TRK20 = 17835,
  A_B = 17837, CLEAR = 17838, DIMMER = 17839,
  DISC1 = 17840, DISC2 = 17841, DISC3 = 17842, DISC4 = 17843, DISC5 = 17844, DISC6 = 17845,
  INTRO_SCAN = 17846, MEMORY = 17847, NEXT_SELECTION = 17848, PEAK_SEARCH = 17850,
  RANDOM = 17851, REPEAT = 17852, TIME_EDIT = 17853, TRACK_NEXT = 17854,
  DISC_SKIP = 17858, DISC_NEXT = 17859, DISC_PREV = 17860, FOLDER_NEXT = 17862,
}

-- Abstract key -> serial command, from the protocol sheet's command list.
local SERIAL = {
  POWER_ON = "PWR01", POWER_OFF = "PWR00", POWER_TOGGLE = "PWR02",
  PLAY = "PLY", STOP = "STP", PAUSE = "PAS",
  SKIP_FWD = "SKPUP", SKIP_REV = "SKPDN",
  FAST_FWD = "SCNFF", FAST_REV = "SCNFR",
  OPEN_CLOSE = "OPC", DISPLAY = "DSP", CLEAR = "CLR",
  REPEAT = "RPT", RANDOM = "RND", MEMORY = "MEM", NEXT_SELECTION = "NSL",
  DISC1 = "DSC01", DISC2 = "DSC02", DISC3 = "DSC03",
  DISC4 = "DSC04", DISC5 = "DSC05", DISC6 = "DSC06",
  DISC_NEXT = "DSCUP", DISC_PREV = "DSCDN", DISC_SKIP = "DSCUP",
  DIMMER = "DIMDN",
  -- "00" is "number 0 or number 10" on this changer (the remote's 10/0 key).
  NUM0 = "NUM00", NUM1 = "NUM01", NUM2 = "NUM02", NUM3 = "NUM03", NUM4 = "NUM04",
  NUM5 = "NUM05", NUM6 = "NUM06", NUM7 = "NUM07", NUM8 = "NUM08", NUM9 = "NUM09",
  GT10 = "NUM10",
  SEARCH_TRACK = "SRCTR", SEARCH_DISC = "SRCDC", SEARCH_FOLDER = "SRCFD",
}

-- Status questions ("!4?STxx") and the notice each one is answered with.
local QUERY_NOTICE = {
  ST = "SST", DS = "DST", CD = "CDS", CF = "CFS", CT = "CTS", DN = "CDN", FN = "CFN",
  TN = "CTN", TF = "TFS", TT = "TTS", TI = "CTI", AR = "CAR", AL = "CAL",
  MM = "MMS", RN = "RNS", RP = "RPS", MS = "MST", FS = "FST",
}
-- Asked on connect / after a link comes back / by Get Device Status.
local FULL_REFRESH = { "ST", "DS", "CD", "CT", "CF", "RP", "RN", "MM", "MS", "FS",
                       "DN", "TN", "TI", "AR", "AL" }

local DISC_TYPE  = { ["00"] = "No disc", ["04"] = "Audio CD", ["07"] = "MP3 CD", ["EF"] = "Error", ["FF"] = "Unknown" }
local SLOT_SHORT = { ["00"] = "empty", ["04"] = "CD", ["07"] = "MP3", ["EF"] = "error", ["FF"] = "?" }
local SAMPLE_RATE = { ["00"] = "32 kHz", ["01"] = "44.1 kHz", ["02"] = "48 kHz", ["07"] = "No signal" }
local DIMMER_LEVELS = { "Bright", "Dim", "Dark", "Dark, display lights off" }  -- DIM/MST 00..03
local TRANSPORT = { ["00"] = "Standby", ["01"] = "Playing", ["02"] = "Paused", ["03"] = "Stopped" }

local LINK_LOST_AFTER = 3          -- consecutive unanswered polls
local DISC_SETTLE_MS  = 3000       -- carousel turn before entering a track number
local READBACK_MS     = 1500       -- wait for a reply before giving up on a read-then-toggle

local LOG_LEVEL = { ALERT = 0, ERROR = 1, WARNING = 2, INFO = 3, TRACE = 4, DEBUG = 5 }

-------------------------------------------------
-- STATE
-------------------------------------------------
local gLogLevel, gLogMode = LOG_LEVEL.WARNING, "Off"
local gTraffic  = false
local gInitDone = false

local gQueue, gPumping = {}, false
local gRxBuf = ""

local gLinkOk, gLastRx, gMissed, gRxSincePoll = nil, nil, 0, false
local gPollTimer = nil
local gWaiters = {}        -- notice -> list of one-shot callbacks waiting for it
local gToggleBusy = {}     -- setting property -> true / "again" while a set is in flight

-- Everything the CHANGER reported. Nothing is written here from a command we sent.
local S = { slots = {} }
local gProxyParamLogs = 0

-------------------------------------------------
-- LOGGING
-------------------------------------------------
local function fmt(msg, ...)
  local ok, s = pcall(string.format, msg, ...)
  return ok and s or tostring(msg)
end

local function Log(level, msg, ...)
  if gLogMode == "Off" or level > gLogLevel then return end
  local line = string.format("[CDC34][%s] %s", os.date("%H:%M:%S"), fmt(msg, ...))
  if gLogMode == "Print" or gLogMode == "Print and Log" then print(line) end
  if gLogMode == "Log" or gLogMode == "Print and Log" then pcall(function() C4:ErrorLog(line) end) end
end

-- Bypasses Log Mode, which defaults to Off: anything a dealer deliberately asked for has to go
-- here or it reaches nobody.
local function LogCritical(msg, ...)
  local s = fmt(msg, ...)
  pcall(function() C4:ErrorLog("[CDC34] " .. s) end)
  print("[CDC34] " .. s)
end

local function LogInfo(m, ...)    Log(LOG_LEVEL.INFO, m, ...)    end
local function LogWarning(m, ...) Log(LOG_LEVEL.WARNING, m, ...) end
local function LogDebug(m, ...)   Log(LOG_LEVEL.DEBUG, m, ...)   end

local function Visible(s)
  return (tostring(s):gsub("[%c]", function(c) return string.format("<%02X>", c:byte()) end))
end

-------------------------------------------------
-- HELPERS
-------------------------------------------------
local function UpdateProp(name, value)
  pcall(function() C4:UpdateProperty(name, tostring(value)) end)
end

local function Prop(name)
  return Properties and Properties[name] or nil
end

-- Matched on the leading token so the label wording can change without a code edit.
local function UsingIR() return tostring(Prop("Control Method") or "Serial"):find("^IR") ~= nil end
local function UsingSerial() return not UsingIR() end

local function Eol()
  local p = tostring(Prop("Line Ending") or "CR")
  if p == "CR+LF" then return "\r\n" elseif p == "LF" then return "\n" end
  return "\r"
end

local function Frame(body)
  if body:sub(1, 1) == "!" then return body .. Eol() end
  return "!" .. UNIT .. body .. Eol()
end

local function NotifyProxy(cmd) pcall(function() C4:SendToProxy(PROXY_BINDING, cmd, {}) end) end
local function FireEvent(name)  pcall(function() C4:FireEvent(name) end) end

local function Trim(s) return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", "")) end

-------------------------------------------------
-- OUTPUT QUEUE  (serial and IR share one queue so sequences keep their order)
-------------------------------------------------
local Pump   -- forward declaration

local function RawSerialSend(data)
  if gTraffic then LogCritical("TX %s", Visible(data)) end
  LogDebug("TX %s", Visible(data))
  C4:SendToSerial(SERIAL_BINDING, data)
end

local function Enqueue(item)
  table.insert(gQueue, item)
  if not gPumping then Pump() end
end

Pump = function()
  local item = table.remove(gQueue, 1)
  if not item then gPumping = false; return end
  gPumping = true
  local delay = tonumber(Prop("Command Delay Milliseconds")) or 150
  if item.kind == "serial" then
    RawSerialSend(item.data)
  elseif item.kind == "ir" then
    if gTraffic then LogCritical("IR %s (code %d)", item.label or "?", item.id) end
    C4:SendIR(IR_BINDING, item.id)
  elseif item.kind == "wait" then
    delay = item.ms
  elseif item.kind == "call" then
    pcall(item.fn)
  end
  if item.after then delay = math.max(delay, item.after) end
  C4:SetTimer(delay, function() Pump() end, false)
end

local function SendSerial(cmd, after) Enqueue({ kind = "serial", data = Frame(cmd), label = cmd, after = after }) end
local function Query(code) SendSerial("?ST" .. code) end

-------------------------------------------------
-- KEYS -> wire
-------------------------------------------------
local POWER_ON_KEYS = { POWER_ON = true, POWER_TOGGLE = true }

local function SendKey(key)
  local after = nil
  if POWER_ON_KEYS[key] then after = (tonumber(Prop("Power On Delay Seconds")) or 3) * 1000 end
  if UsingSerial() then
    if SERIAL[key] then SendSerial(SERIAL[key], after); return "serial" end
  elseif IR[key] then
    Enqueue({ kind = "ir", id = IR[key], label = key, after = after })
    return "ir"
  end
  LogCritical("'%s' has no %s command on the CDC-3.4", key, UsingSerial() and "serial" or "IR")
  return nil
end

-- Serial: the number is keyed in digit by digit and then "SRC TR" makes it a track number.
-- IR: the remote's way - 1-10 direct, 11-20 direct, otherwise ">10" then the digits.
local function TrackKeys(n)
  local keys = {}
  if UsingSerial() then
    for d in tostring(n):gmatch("%d") do keys[#keys + 1] = "NUM" .. d end
    keys[#keys + 1] = "SEARCH_TRACK"
  elseif n <= 10 then
    keys[1] = "NUM" .. n
  elseif n <= 20 then
    keys[1] = "TRK" .. n
  else
    keys[1] = "GT10"
    for d in tostring(n):gmatch("%d") do keys[#keys + 1] = "NUM" .. d end
  end
  return keys
end

local function GoToTrack(n)
  n = tonumber(n)
  if not n or n < 1 or n > 499 then LogWarning("GO_TO_TRACK: bad track %s", tostring(n)); return end
  for _, k in ipairs(TrackKeys(n)) do SendKey(k) end
end

local function GoToDisc(n)
  n = tonumber(n)
  if not n or n < 1 or n > 6 then LogWarning("GO_TO_DISC: bad disc %s", tostring(n)); return end
  SendKey("DISC" .. n)
end

-------------------------------------------------
-- STATUS -> properties / proxy / events
-------------------------------------------------
local SERIAL_ONLY = "Serial control only - IR has no feedback"
local STATUS_PROPS = { "Serial Link", "Power State", "Transport State", "Current Disc", "Disc Type",
  "Current Track", "Disc Name", "Track Name", "Title", "Artist", "Album", "Disc Slots",
  "Digital Output Rate" }

local function SetLink(ok)
  if gLinkOk == ok then return end
  local was = gLinkOk
  gLinkOk = ok
  if ok then
    UpdateProp("Serial Link", "OK")
    if was == false then
      FireEvent("Serial Link Restored")
      LogCritical("serial link restored - refreshing state")
      for _, q in ipairs(FULL_REFRESH) do Query(q) end
    end
  else
    UpdateProp("Serial Link", "NO REPLY - check the cable is straight-through (not null modem) and the changer has power")
    if was == true then
      FireEvent("Serial Link Lost")
      LogCritical("serial link LOST: %d polls unanswered", LINK_LOST_AFTER)
    end
  end
end

local function SetText(key, prop, value)
  value = Trim(value)
  if S[key] == value then return end
  S[key] = value
  UpdateProp(prop, value ~= "" and value or "none")
end

local function UpdateSlots()
  local parts = {}
  for i = 1, 6 do parts[#parts + 1] = i .. " " .. (S.slots[i] or "?") end
  UpdateProp("Disc Slots", table.concat(parts, ", "))
end

-- Writable settings that the changer reports back. The property is updated ONLY from the
-- changer, and OnPropertyChanged acts only when the property differs from what the changer last
-- said - so a readback never echoes back out as a command.
local function ReportSetting(key, prop, value)
  S[key] = value
  -- While a set is in flight the property holds the user's WANTED value; overwriting it with the
  -- current one would cancel the edit before it is applied. The set reports when it finishes.
  if gToggleBusy[prop] then return end
  if Prop(prop) ~= value then UpdateProp(prop, value) end
end

local NOTICE = {
  SST = function(v)
    local t = TRANSPORT[v]
    if not t then return end
    local on = (v ~= "00")
    if S.power ~= on then
      local wasKnown = S.power ~= nil
      S.power = on
      UpdateProp("Power State", on and "On" or "Standby")
      NotifyProxy(on and "ON" or "OFF")
      -- Coming out of standby, refresh: the carousel may have been changed by hand.
      if on and wasKnown then for _, q in ipairs(FULL_REFRESH) do Query(q) end end
    end
    if S.transport ~= t then
      S.transport = t
      UpdateProp("Transport State", t)
      if v == "01" then NotifyProxy("PLAY") elseif v == "02" then NotifyProxy("PAUSE")
      elseif v == "03" then NotifyProxy("STOP") end
    end
  end,
  DST = function(v) if DISC_TYPE[v] then UpdateProp("Disc Type", DISC_TYPE[v]) end end,
  CDS = function(v)
    local n = tonumber(v)
    if not n then return end
    if S.disc ~= n then
      local known = S.disc ~= nil   -- the first report after load is learning, not a change
      S.disc = n
      UpdateProp("Current Disc", n == 0 and "No disc" or tostring(n))
      if n > 0 and known then FireEvent("Disc Changed") end
    end
  end,
  CTS = function(v)
    local n = (v == "ALL") and "All" or tonumber(v)
    if not n then return end
    if S.track ~= n then
      local known = S.track ~= nil
      S.track = n
      UpdateProp("Current Track", tostring(n))
      if type(n) == "number" and known then FireEvent("Track Changed") end
    end
  end,
  CFS = function(v) S.folder = Trim(v) end,
  CDN = function(v) SetText("discName", "Disc Name", v) end,
  CTN = function(v) SetText("trackName", "Track Name", v) end,
  CFN = function(v) S.folderName = Trim(v) end,
  CTI = function(v) SetText("title", "Title", v) end,
  CAR = function(v) SetText("artist", "Artist", v) end,
  CAL = function(v) SetText("album", "Album", v) end,
  TTS = function(v) S.entry = Trim(v) end,   -- number being keyed in; shown in Get Device Status
  TFS = function(v) S.folderEntry = Trim(v) end,
  RPS = function(v) if v == "00" or v == "01" then ReportSetting("repeatMode", "Repeat", v == "01" and "On" or "Off") end end,
  RNS = function(v) if v == "00" or v == "01" then ReportSetting("random", "Random", v == "01" and "On" or "Off") end end,
  MMS = function(v) if v == "00" or v == "01" then ReportSetting("memory", "Memory", v == "01" and "On" or "Off") end end,
  MST = function(v)
    local i = tonumber(v)
    if i and DIMMER_LEVELS[i + 1] then ReportSetting("dimmer", "Display Dimmer", DIMMER_LEVELS[i + 1]) end
  end,
  FST = function(v) if SAMPLE_RATE[v] then UpdateProp("Digital Output Rate", SAMPLE_RATE[v]) end end,
  SPM = function(v) S.notify = (v == "01") end,
}
-- Disc slot notices C01..C06.
for i = 1, 6 do
  NOTICE[string.format("C%02d", i)] = function(v)
    if SLOT_SHORT[v] then S.slots[i] = SLOT_SHORT[v]; UpdateSlots() end
  end
end

-------------------------------------------------
-- RECEIVE
-------------------------------------------------
local function HandleFrame(f)
  local bang = f:find("!", 1, true)
  if not bang then LogDebug("non-ISCP data: %s", Visible(f)); return end
  f = f:sub(bang)
  if #f < 5 then return end
  local cmd, val = f:sub(3, 5), f:sub(6)

  gLastRx, gRxSincePoll, gMissed = os.time(), true, 0
  SetLink(true)
  UpdateProp("Last Serial Message", f)

  local fn = NOTICE[cmd]
  if fn then fn(val) else LogInfo("unhandled notice %s=%s", cmd, val) end

  local waiting = gWaiters[cmd]
  if waiting then
    gWaiters[cmd] = nil
    for _, cb in ipairs(waiting) do pcall(cb, val) end
  end
end

function ReceivedFromSerial(idBinding, strData)
  if gTraffic then LogCritical("RX %s", Visible(strData)) end
  gRxBuf = gRxBuf .. strData
  while true do
    -- Notices end in EOF; CR/LF are tolerated as terminators too. Track names may contain
    -- spaces but not these.
    local pos = gRxBuf:find("[\26\r\n]")
    if not pos then break end
    local seg = gRxBuf:sub(1, pos - 1)
    gRxBuf = gRxBuf:sub(pos + 1)
    if #seg > 0 then HandleFrame(seg) end
  end
  if #gRxBuf > 512 then gRxBuf = "" end
end

-- Ask, then call back with the answer (or nil after a timeout).
-- The waiter is registered from the queue, immediately before ITS question goes out, so it can
-- only hear the answer to that question - never a reply to an earlier one still in flight.
local function AskThen(code, cb)
  local notice = QUERY_NOTICE[code]
  local done = false
  Enqueue({ kind = "call", fn = function()
    gWaiters[notice] = gWaiters[notice] or {}
    table.insert(gWaiters[notice], function(v) if not done then done = true; cb(v) end end)
    C4:SetTimer(READBACK_MS, function() if not done then done = true; cb(nil) end end, false)
  end })
  Query(code)
end

-------------------------------------------------
-- WRITABLE SETTINGS
-------------------------------------------------
-- Repeat / Random / Memory are TOGGLES on the changer. Read the changer first, toggle only if it
-- is not already in the wanted state, never from a cached belief.
local TOGGLE_SETTINGS = {
  Repeat = { query = "RP", cmd = "RPT", key = "repeatMode" },
  Random = { query = "RN", cmd = "RND", key = "random" },
  Memory = { query = "MM", cmd = "MEM", key = "memory" },
}

-- One operation per setting at a time. A second edit while one is in flight is remembered and
-- re-run when the first finishes. The wanted value is read from the property AT REPLY TIME, so the
-- latest edit always wins. Without this, two quick edits both acted on the same stale reading and
-- the changer ended up opposite to what was last asked (caught in the harness).
local ApplyToggleSetting   -- forward declaration (re-entered from its own completion)

local function FinishToggle(prop, v)
  local t = TOGGLE_SETTINGS[prop]
  local again = gToggleBusy[prop] == "again"
  gToggleBusy[prop] = nil
  if again then ApplyToggleSetting(prop); return end
  if v == "00" or v == "01" then ReportSetting(t.key, prop, v == "01" and "On" or "Off") end
end

ApplyToggleSetting = function(prop)
  local t = TOGGLE_SETTINGS[prop]
  if UsingIR() then
    LogCritical("%s: over IR this can only be toggled (Actions), not set - IR cannot read the "
      .. "current state.", prop)
    if S[t.key] then UpdateProp(prop, S[t.key]) end
    return
  end
  if gToggleBusy[prop] then gToggleBusy[prop] = "again"; return end
  gToggleBusy[prop] = true
  AskThen(t.query, function(v)
    if v ~= "00" and v ~= "01" then
      LogCritical("%s: the changer did not report its current state, so it was NOT toggled "
        .. "(toggling blind could do the opposite).", prop)
      gToggleBusy[prop] = nil
      if S[t.key] then UpdateProp(prop, S[t.key]) end
      return
    end
    local cur, want = (v == "01") and "On" or "Off", Prop(prop)
    if cur ~= want then
      SendSerial(t.cmd)
      AskThen(t.query, function(v2)
        if v2 == v and gToggleBusy[prop] ~= "again" then
          LogCritical("%s: the changer did not change it%s. Showing what the changer reports.", prop,
            S.power == false and " (it is in standby)" or "")
        end
        FinishToggle(prop, v2)
      end)
    else
      FinishToggle(prop, v)
    end
  end)
end

local function ApplyDimmer()
  local want = Prop("Display Dimmer")
  for i, name in ipairs(DIMMER_LEVELS) do
    if name == want then
      if UsingIR() then
        LogCritical("Display Dimmer: IR has only a cycling dimmer key; use the Dimmer action.")
        return
      end
      SendSerial(string.format("DIM%02d", i - 1))
      Query("MS")
      return
    end
  end
end

-------------------------------------------------
-- POLLING
-------------------------------------------------
local function PollTick()
  if UsingIR() then return end
  if gRxSincePoll then gMissed = 0 else gMissed = gMissed + 1 end
  gRxSincePoll = false
  if gMissed >= LINK_LOST_AFTER then SetLink(false) end
  Query("ST")
end

local function StartPolling()
  if gPollTimer then pcall(function() gPollTimer:Cancel() end); gPollTimer = nil end
  local secs = tonumber(Prop("Status Poll Seconds")) or 30
  if secs <= 0 or UsingIR() then return end
  gRxSincePoll = true
  -- bRepeat = true: a one-shot re-armed with Reset() does NOT repeat (YAS-209, 2026-07-31).
  gPollTimer = C4:SetTimer(secs * 1000, function() PollTick() end, true)
end

-- Turn unsolicited feedback on (the sheet says it defaults on, but a previous controller may
-- have turned it off and the setting would survive) and read everything.
local function Connect()
  if UsingIR() then return end
  SendSerial("PMS01")
  for _, q in ipairs(FULL_REFRESH) do Query(q) end
  for i = 1, 6 do SendSerial(string.format("?CH%02d", i)) end
end

local function ResetStatusProps()
  if UsingIR() then
    for _, p in ipairs(STATUS_PROPS) do UpdateProp(p, SERIAL_ONLY) end
  end
end

-------------------------------------------------
-- ACTIONS
-------------------------------------------------
local function SendRaw()
  local raw = Trim(Prop("Raw ISCP Command") or "")
  if raw == "" then LogCritical("Raw ISCP Command is empty"); return end
  LogCritical("raw -> %s", Visible(Frame(raw)))
  SendSerial(raw)
end

local function GetStatus()
  if UsingIR() then
    LogCritical("status: Control Method is IR, which is one-way. Nothing can be read back, so "
      .. "nothing is shown rather than guessed.")
    return
  end
  Connect()
  C4:SetTimer(1500 + 160 * #gQueue, function()
    local function v(x) if x == nil or x == "" then return "unknown" end return tostring(x) end
    LogCritical("---- Integra CDC-3.4 status ----")
    LogCritical("serial link   : %s%s", gLinkOk == nil and "never heard from" or (gLinkOk and "OK" or "NO REPLY"),
      gLastRx and (", last reply " .. os.date("%H:%M:%S", gLastRx)) or "")
    LogCritical("power         : %s", S.power == nil and "unknown" or (S.power and "On" or "Standby"))
    LogCritical("transport     : %s", v(S.transport))
    LogCritical("disc / track  : %s / %s   (folder %s)", v(S.disc), v(S.track), v(S.folder))
    LogCritical("disc slots    : %s", v(Prop("Disc Slots")))
    LogCritical("names         : disc '%s', track '%s'", v(S.discName), v(S.trackName))
    LogCritical("CD-Text       : '%s' / '%s' / '%s'", v(S.title), v(S.artist), v(S.album))
    LogCritical("repeat/random/memory : %s / %s / %s", v(S.repeatMode), v(S.random), v(S.memory))
    LogCritical("dimmer        : %s", v(S.dimmer))
    LogCritical("number entry  : %s", v(S.entry))
    LogCritical("status notify : %s", S.notify == nil and "unknown" or (S.notify and "on" or "OFF"))
  end, false)
end

local function TestIr()
  local okB, bound = pcall(function() return C4:GetBoundProviderDevice(C4:GetDeviceID(), IR_BINDING) end)
  LogCritical("IR test: firing DISPLAY (code %d) on binding %d. Bound provider device: %s. "
    .. "Watch the emitter LED and the changer's display.", IR.DISPLAY, IR_BINDING,
    okB and tostring(bound) or "unknown")
  C4:SendIR(IR_BINDING, IR.DISPLAY)
end

local ACTIONS = { SendRaw = SendRaw, GetStatus = GetStatus, TestIr = TestIr }

-------------------------------------------------
-- PROXY
-------------------------------------------------
local function FirstNumber(t, ...)
  for _, k in ipairs({ ... }) do if t[k] and tonumber(t[k]) then return tonumber(t[k]) end end
  return nil
end

local function ParamsSummary(t)
  local parts = {}
  for k, v in pairs(t or {}) do parts[#parts + 1] = k .. "=" .. tostring(v) end
  return table.concat(parts, " ")
end

local PROXY_KEYS = {
  ON = "POWER_ON", OFF = "POWER_OFF", PLAY = "PLAY", STOP = "STOP", PAUSE = "PAUSE",
  SKIP_FWD = "SKIP_FWD", SKIP_REV = "SKIP_REV", SCAN_FWD = "FAST_FWD", SCAN_REV = "FAST_REV",
  START_SCAN_FWD = "FAST_FWD", START_SCAN_REV = "FAST_REV",
  EJECT = "OPEN_CLOSE", OPEN_CLOSE = "OPEN_CLOSE", DISPLAY = "DISPLAY", INFO = "DISPLAY",
  CANCEL = "CLEAR", DISC_UP = "DISC_NEXT", DISC_DOWN = "DISC_PREV",
}

function ReceivedFromProxy(idBinding, strCommand, tParams)
  tParams = tParams or {}
  LogDebug("proxy %s %s", strCommand, ParamsSummary(tParams))

  -- discchanger.c4i does not document GO_TO_* parameter names, so the handler accepts the
  -- plausible ones and logs the real names the first few times.
  if strCommand:match("^GO_TO") and gProxyParamLogs < 5 then
    gProxyParamLogs = gProxyParamLogs + 1
    LogCritical("proxy %s params: %s", strCommand, ParamsSummary(tParams))
  end

  local key = PROXY_KEYS[strCommand]
  if key then SendKey(key); return end

  local digit = strCommand:match("^NUMBER_(%d)$")
  if digit then SendKey("NUM" .. digit); return end

  local disc = strCommand:match("^SET_DISC_(%d)$") or strCommand:match("^DISC_(%d)$")
  if disc then GoToDisc(disc); return end

  if strCommand == "GO_TO_DISC" then
    GoToDisc(FirstNumber(tParams, "DISC", "DISC_NUMBER", "NUMBER", "INTEGER", "VALUE"))
  elseif strCommand == "GO_TO_TRACK" then
    GoToTrack(FirstNumber(tParams, "TRACK", "TRACK_NUMBER", "NUMBER", "INTEGER", "VALUE"))
  elseif strCommand == "GO_TO_DISC_TRACK" then
    local d = FirstNumber(tParams, "DISC", "DISC_NUMBER")
    local t = FirstNumber(tParams, "TRACK", "TRACK_NUMBER")
    if d then
      GoToDisc(d)
      if t then Enqueue({ kind = "wait", ms = DISC_SETTLE_MS }) end
    end
    if t then GoToTrack(t) end
  elseif strCommand:match("^STOP_SCAN") then
    -- Scan is a pulse on this changer; nothing to release.
  else
    LogInfo("unhandled proxy command %s", strCommand)
  end
end

-------------------------------------------------
-- COMMANDS / PROPERTIES / LIFECYCLE
-------------------------------------------------
function ExecuteCommand(strCommand, tParams)
  tParams = tParams or {}
  if strCommand == "LUA_ACTION" then strCommand = tParams.ACTION or "" end
  local key = strCommand:match("^KEY_(.+)$")
  if key then
    local how = SendKey(key)
    if how then LogCritical("%s sent over %s", key, how) end
    return
  end
  local fn = ACTIONS[strCommand]
  if fn then fn() else LogInfo("unknown command %s", strCommand) end
end

local function ApplyLogProps()
  gLogLevel = tonumber(tostring(Prop("Log Level") or "2"):match("^(%d)")) or 2
  gLogMode  = tostring(Prop("Log Mode") or "Off")
  gTraffic  = Prop("Log Serial Traffic") == "On"
end

function OnPropertyChanged(strName)
  ApplyLogProps()
  if not gInitDone then return end   -- Composer walks every property on load; push nothing then
  if TOGGLE_SETTINGS[strName] then
    -- Act only on a real user edit, not on our own readback of what the changer reported.
    if Prop(strName) ~= S[TOGGLE_SETTINGS[strName].key] then ApplyToggleSetting(strName) end
  elseif strName == "Display Dimmer" then
    if Prop(strName) ~= S.dimmer then ApplyDimmer() end
  elseif strName == "Control Method" then
    ResetStatusProps()
    gLinkOk = nil
    StartPolling()
    Connect()
  elseif strName == "Status Poll Seconds" then
    StartPolling()
  end
end

function OnBindingChanged(idBinding, strClass, bIsBound)
  if idBinding == SERIAL_BINDING and bIsBound and gInitDone then
    LogInfo("serial bound - connecting")
    Connect()
  end
end

function OnDriverLateInit()
  ApplyLogProps()
  UpdateProp("Driver Version", "@BUILD@")
  LogCritical("Integra CDC-3.4 driver @BUILD@ loaded; control %s", UsingIR() and "IR" or "Serial")
  ResetStatusProps()
  gInitDone = true
  StartPolling()
  Connect()
end

function OnDriverDestroyed()
  if gPollTimer then pcall(function() gPollTimer:Cancel() end) end
end
