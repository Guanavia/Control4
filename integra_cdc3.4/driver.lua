--[[
    Integra CDC-3.4 six-disc CD changer - Control4 DriverWorks driver.

    TWO CONTROL SURFACES
      * RS-232 (binding 1): two-way. 9600 8N1, no flow control, null-modem cable - from Integra's
        own protocol sheet. The changer speaks ISCP: "!" + unit-type char + 3-letter command +
        parameter + line ending; replies end in EOF (0x1A).
      * IR (binding 2): one-way. 55 codes carried verbatim from Control4's own CDC-3.4 [IR]
        driver; every one decodes as NEC on device address D2 2C.

    WHAT IS NOT KNOWN, AND HOW THIS DRIVER DEALS WITH IT
    Integra never published the CDC-3.4's ISCP unit-type character or its command table. Their
    protocol sheet covers only the wire, the owner's manual says only "can be connected to an
    external controller", and the service manual has the UART pins but no command list. So:
      * The unit type is a property, and Detect Serial Protocol asks every candidate for its
        power state and keeps the one that answers (with a negative control - see Detect).
      * Two command sets are offered: the mnemonics Integra's DVD/Blu-ray players use, and
        Integra's published CD vocabulary (CCD...). Neither is confirmed on this unit.
      * Any key the chosen serial set does not cover goes out over IR instead (Control Method
        "Serial (IR fallback)"), so the driver is fully functional while the serial vocabulary is
        still being learned. Feedback still comes from serial.
      * Status keys are decoded only where Integra documents them for a player (PWR, and the
        Blu-ray SST/STC/SET/DST set). Every key the changer sends is recorded in "Status Keys
        Seen", so one bench session with Log Serial Traffic on reveals the real vocabulary.

    Lessons carried over from the YAS-209/YAS-108 drivers, all of which cost a hardware session:
      * C4:Log does not exist; C4:ErrorLog does.
      * Composer Actions arrive via ExecuteCommand as "LUA_ACTION" with the name in tParams.ACTION.
      * The IR connection must be id 2 with class IR_OUT in a lua_gen driver.
      * Repeating timers must pass bRepeat=true; Reset() on a fired one-shot does not re-arm.
      * Diagnostics a dealer deliberately ran must not be silenceable by a log level.
      * Never display a value the driver cannot stand behind.
      * Every learn-by-readback sweep needs a negative control, or an all-pass means nothing.
]]

-------------------------------------------------
-- CONSTANTS
-------------------------------------------------
local SERIAL_BINDING = 1
local IR_BINDING     = 2
local PROXY_BINDING  = 5001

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

-- Serial command sets. A key that is absent here is NOT sent over serial; it falls back to IR
-- when Control Method allows. Nothing here is invented: each string has a published source.
local SERIAL_SETS = {
  -- Exactly what Control4's own Integra DV-SP504 and DBS-30.x serial drivers send (unit types 2
  -- and 7). Covers transport, power and number keys; has no disc-select vocabulary.
  player = {
    POWER_ON = "PWR01", POWER_OFF = "PWR00",
    PLAY = "PLYUP", STOP = "STP", PAUSE = "PAS",
    SKIP_FWD = "SKPUP", SKIP_REV = "SKPDN", FAST_FWD = "SCNUP", FAST_REV = "SCNDN",
    OPEN_CLOSE = "OPC", DISPLAY = "DSP", CLEAR = "CLR",
    NUM0 = "NUM00", NUM1 = "NUM01", NUM2 = "NUM02", NUM3 = "NUM03", NUM4 = "NUM04",
    NUM5 = "NUM05", NUM6 = "NUM06", NUM7 = "NUM07", NUM8 = "NUM08", NUM9 = "NUM09",
    NUM10 = "NUM10",
  },
  -- Integra's published "CCD - CD Player Operation Command" table (ISCP spec v1.15), the full CD
  -- vocabulary including discrete disc select. Published for the receiver's RI relay; whether
  -- the changer's own port accepts it is what this option tests.
  ccd = {
    POWER_ON = "CCDPON", POWER_OFF = "CCDSTBY", POWER_TOGGLE = "CCDPOWER",
    PLAY = "CCDPLAY", STOP = "CCDSTOP", PAUSE = "CCDPAUSE",
    SKIP_FWD = "CCDSKIP.F", SKIP_REV = "CCDSKIP.R", FAST_FWD = "CCDFF", FAST_REV = "CCDREW",
    OPEN_CLOSE = "CCDOP/CL", DISPLAY = "CCDDISP", CLEAR = "CCDCLEAR",
    MEMORY = "CCDMEMORY", REPEAT = "CCDREPEAT", RANDOM = "CCDRANDOM",
    DISC1 = "CCDDISC1", DISC2 = "CCDDISC2", DISC3 = "CCDDISC3",
    DISC4 = "CCDDISC4", DISC5 = "CCDDISC5", DISC6 = "CCDDISC6",
    DISC_NEXT = "CCDDISC.F", DISC_PREV = "CCDDISC.R", DISC_SKIP = "CCDD.SKIP",
    NUM0 = "CCD0", NUM1 = "CCD1", NUM2 = "CCD2", NUM3 = "CCD3", NUM4 = "CCD4",
    NUM5 = "CCD5", NUM6 = "CCD6", NUM7 = "CCD7", NUM8 = "CCD8", NUM9 = "CCD9",
    NUM10 = "CCD10", GT10 = "CCD+10",
  },
}

-- Unit types to try, most likely first. 2 (DVD) and 7 (Blu-ray) are the known Integra players;
-- 3 is the unassigned slot between them; 1 last because it is the receiver's.
local DETECT_UNITS   = { "3", "2", "7", "4", "8", "9", "5", "6", "1" }
local DETECT_ENDINGS = { { "CR", "\r" }, { "CR+LF", "\r\n" }, { "LF", "\n" } }
local DETECT_WAIT_MS = 800
-- Status keys to query once the unit type is known. ZZZ is the NEGATIVE CONTROL: no device has
-- it, so a real reply to it means the changer echoes anything and the sweep proves nothing.
local PROBE_KEYS = { "PWR", "SST", "DST", "STC", "SET", "TRK", "DSC", "TIM", "PST", "STA",
                     "RPT", "RDM", "DIM", "CCD", "ZZZ" }

local LINK_LOST_AFTER = 3          -- consecutive unanswered polls
local DISC_ROTATE_MS  = 2500       -- carousel turn before entering a track number

local LOG_LEVEL = { ALERT = 0, ERROR = 1, WARNING = 2, INFO = 3, TRACE = 4, DEBUG = 5 }

-------------------------------------------------
-- STATE
-------------------------------------------------
local gLogLevel, gLogMode = LOG_LEVEL.WARNING, "Off"
local gTraffic   = false
local gInitDone  = false

local gQueue, gPumping = {}, false
local gRxBuf     = ""
local gUnit      = nil       -- detected or configured unit char
local gEol       = "\r"

local gLinkOk     = nil      -- nil = never heard from, true/false after
local gLastRx     = nil
local gMissed     = 0
local gRxSincePoll = false
local gPollTimer  = nil
local gKeysSeen, gKeysOrder = {}, {}
local gUsefulQueries = { PWR = true }   -- keys that have answered with something other than N/A

local gPower, gTransport, gDisc, gTrack, gElapsed = nil, nil, nil, nil, nil

local gDetect = nil          -- detection state machine, nil when idle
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

-- Bypasses Log Mode. Log Mode defaults to Off, so anything a dealer deliberately asked for - a
-- diagnostic, a detection report, traffic logging - has to go here or it reaches nobody.
local function LogCritical(msg, ...)
  local s = fmt(msg, ...)
  pcall(function() C4:ErrorLog("[CDC34] " .. s) end)
  print("[CDC34] " .. s)
end

local function LogInfo(m, ...)    Log(LOG_LEVEL.INFO, m, ...)    end
local function LogWarning(m, ...) Log(LOG_LEVEL.WARNING, m, ...) end
local function LogDebug(m, ...)   Log(LOG_LEVEL.DEBUG, m, ...)   end

-- Make control characters visible in logs: "!3PWR01\26" -> "!3PWR01<1A>".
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

-- "serial_ir" | "serial" | "ir". Matched on a leading token so the label wording can change
-- without a code edit (comparing full labels is how a UI tweak silently disables a path).
local function ControlMode()
  local m = tostring(Prop("Control Method") or "Serial (IR fallback)")
  if m:find("^IR") then return "ir" end
  if m:find("fallback") then return "serial_ir" end
  return "serial"
end

local function UsingSerial() return ControlMode() ~= "ir" end
local function IrAllowed()   return ControlMode() ~= "serial" end

local function CommandSet()
  local s = tostring(Prop("Serial Command Set") or "")
  if s:find("CCD") then return SERIAL_SETS.ccd, "ccd" end
  return SERIAL_SETS.player, "player"
end

local function UnitChar()
  local p = tostring(Prop("ISCP Unit Type") or "Auto-detect")
  if p:match("^%d$") then return p end
  return gUnit or "3"
end

local function EolFromProp()
  local p = tostring(Prop("Line Ending") or "CR")
  if p == "CR+LF" then return "\r\n" elseif p == "LF" then return "\n" end
  return "\r"
end

local function Frame(body, unit, eol)
  if body:sub(1, 1) == "!" then return body .. (eol or gEol) end
  return "!" .. (unit or UnitChar()) .. body .. (eol or gEol)
end

local function NotifyProxy(cmd)
  pcall(function() C4:SendToProxy(PROXY_BINDING, cmd, {}) end)
end

local function FireEvent(name)
  pcall(function() C4:FireEvent(name) end)
end

-------------------------------------------------
-- OUTPUT QUEUE  (serial and IR share one queue so a mixed sequence keeps its order)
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
  end
  if item.after then delay = math.max(delay, item.after) end
  C4:SetTimer(delay, function() Pump() end, false)
end

-------------------------------------------------
-- KEYS -> wire
-------------------------------------------------
local POWER_ON_KEYS = { POWER_ON = true, POWER_TOGGLE = true }

-- Send one abstract key. Returns how it went out: "serial", "ir" or nil (nowhere).
local function SendKey(key)
  local after = nil
  if POWER_ON_KEYS[key] then after = (tonumber(Prop("Power On Delay Seconds")) or 3) * 1000 end

  if UsingSerial() then
    local set = CommandSet()
    local cmd = set[key]
    if cmd then
      Enqueue({ kind = "serial", data = Frame(cmd), label = key, after = after })
      return "serial"
    end
  end
  if IrAllowed() and IR[key] then
    Enqueue({ kind = "ir", id = IR[key], label = key, after = after })
    return "ir"
  end
  local _, setName = CommandSet()
  LogCritical("'%s' cannot be sent: not in the %s serial command set and Control Method is '%s'. "
    .. "Choose 'Serial (IR fallback)' and bind IR, or switch Serial Command Set.",
    key, setName, tostring(Prop("Control Method")))
  return nil
end

-- Keys to enter track n the way the remote does: 1-10 direct; over IR 11-20 also direct;
-- beyond that ">10" then the digits.
local function TrackKeys(n)
  if n <= 10 then return { "NUM" .. n } end
  -- Over IR, 11-20 have direct keys. Use them unless serial is handling the >10 sequence itself.
  local serialDoesGt10 = UsingSerial() and CommandSet().GT10
  if n <= 20 and IrAllowed() and not serialDoesGt10 then return { "TRK" .. n } end
  local keys = { "GT10" }
  for d in tostring(n):gmatch("%d") do table.insert(keys, "NUM" .. d) end
  return keys
end

-- A multi-key entry (">10", "2", "3") goes out on ONE surface. Splitting it - ">10" over IR,
-- digits over serial - would depend on two different inputs sharing one entry buffer, which
-- nothing documents. If serial cannot send every key, the whole sequence goes over IR.
local function SendSequence(keys)
  local set = CommandSet()
  local serialAll = UsingSerial()
  for _, k in ipairs(keys) do if not set[k] then serialAll = false end end
  if not serialAll and IrAllowed() then
    local irAll = true
    for _, k in ipairs(keys) do if not IR[k] then irAll = false end end
    if irAll then
      for _, k in ipairs(keys) do Enqueue({ kind = "ir", id = IR[k], label = k }) end
      return
    end
  end
  for _, k in ipairs(keys) do SendKey(k) end
end

local function GoToTrack(n)
  n = tonumber(n)
  if not n or n < 1 or n > 99 then LogWarning("GO_TO_TRACK: bad track %s", tostring(n)); return end
  SendSequence(TrackKeys(n))
end

local function GoToDisc(n)
  n = tonumber(n)
  if not n or n < 1 or n > 6 then LogWarning("GO_TO_DISC: bad disc %s", tostring(n)); return end
  SendKey("DISC" .. n)
end

-------------------------------------------------
-- STATUS
-------------------------------------------------
local SERIAL_ONLY = "Serial control only - IR has no feedback"

local function ResetStatusProps()
  if not UsingSerial() then
    for _, p in ipairs({ "Serial Link", "Power State", "Transport State", "Current Disc",
                         "Current Track", "Elapsed Time" }) do UpdateProp(p, SERIAL_ONLY) end
  else
    UpdateProp("Serial Link", gLinkOk == nil and "nothing received yet" or (gLinkOk and "OK" or "NO REPLY"))
    UpdateProp("Power State", gPower == nil and "unknown" or (gPower and "On" or "Standby"))
    UpdateProp("Transport State", gTransport or "unknown")
    UpdateProp("Current Disc", gDisc and tostring(gDisc) or "unknown")
    UpdateProp("Current Track", gTrack and tostring(gTrack) or "unknown")
    UpdateProp("Elapsed Time", gElapsed or "unknown")
  end
end

local function SetPower(on, why)
  if gPower == on then return end
  gPower = on
  UpdateProp("Power State", on and "On" or "Standby")
  NotifyProxy(on and "ON" or "OFF")
  LogInfo("power -> %s (%s)", on and "On" or "Standby", why)
end

local function SetTransport(state)
  if gTransport == state then return end
  gTransport = state
  UpdateProp("Transport State", state)
  if state == "Playing" then NotifyProxy("PLAY")
  elseif state == "Paused" then NotifyProxy("PAUSE")
  elseif state == "Stopped" then NotifyProxy("STOP") end
end

local function SetDisc(n)
  if gDisc == n then return end
  gDisc = n
  UpdateProp("Current Disc", tostring(n))
  FireEvent("Disc Changed")
end

local function SetTrack(n)
  if gTrack == n then return end
  gTrack = n
  UpdateProp("Current Track", tostring(n))
  FireEvent("Track Changed")
end

-- A status value is shown only when it parses as a plain number; anything else stays in the
-- logs. A raw protocol token is never put in a status field.
local function AsNumber(v)
  if v:match("^%d+$") then return tonumber(v) end
  if v:match("^[%x]+$") then return tonumber(v, 16) end
  return nil
end

local function SetLink(ok)
  if gLinkOk == ok then return end
  local was = gLinkOk
  gLinkOk = ok
  if ok then
    UpdateProp("Serial Link", "OK")
    if was == false then FireEvent("Serial Link Restored"); LogCritical("serial link restored") end
  else
    UpdateProp("Serial Link", "NO REPLY - check cable (null modem), unit type, line ending")
    -- Only a link that existed can be lost; never-answered is a setup problem, not an event.
    if was == true then
      FireEvent("Serial Link Lost")
      LogCritical("serial link LOST: %d polls unanswered", LINK_LOST_AFTER)
    end
  end
end

-------------------------------------------------
-- RECEIVE
-------------------------------------------------
local DECODERS = {
  -- Universal ISCP power status.
  PWR = function(v)
    if v == "00" then SetPower(false, "PWR")
    elseif v == "01" then SetPower(true, "PWR") end
  end,
  -- Integra Blu-ray "action status" (DBS series), included in case the changer shares it.
  SST = function(v)
    if v == "00" then SetPower(false, "SST"); SetTransport("Stopped")
    else
      if gPower ~= true then SetPower(true, "SST") end
      if v == "01" then SetTransport("Playing")
      elseif v == "02" then SetTransport("Paused")
      elseif v == "03" then SetTransport("Stopped") end
    end
  end,
  DST = function(v) local n = AsNumber(v); if n and n >= 1 and n <= 6 then SetDisc(n) end end,
  STC = function(v) local n = AsNumber(v); if n then SetTrack(n) end end,
  SET = function(v)
    local h, m, s = v:match("^(%d%d)(%d%d)(%d%d)$")
    if h then gElapsed = string.format("%d:%s:%s", tonumber(h), m, s); UpdateProp("Elapsed Time", gElapsed) end
  end,
}

local function RecordKey(cmd, val)
  if not gKeysSeen[cmd] then
    gKeysSeen[cmd] = true
    table.insert(gKeysOrder, cmd)
    UpdateProp("Status Keys Seen", table.concat(gKeysOrder, " "))
  end
end

local function HandleFrame(f)
  local bang = f:find("!", 1, true)
  if not bang then LogDebug("non-ISCP data: %s", Visible(f)); return end
  f = f:sub(bang)
  if #f < 5 then return end
  local unit, cmd, val = f:sub(2, 2), f:sub(3, 5), f:sub(6)

  gLastRx, gRxSincePoll, gMissed = os.time(), true, 0
  SetLink(true)
  UpdateProp("Last Serial Message", f)
  if val == "N/A" then LogDebug("%s not supported (N/A)", cmd) else RecordKey(cmd, val) end

  -- During detection a reply is EVIDENCE, not state: it may be the answer to a junk query (the
  -- negative control) or from a guessed unit type. Applying it would put fiction in the status
  -- fields and fire Disc/Track Changed for nothing - which the harness caught happening.
  if gDetect then gDetect.onFrame(unit, cmd, val, f); return end

  if val == "N/A" then return end
  local dec = DECODERS[cmd]
  if dec then dec(val) else LogInfo("unhandled status %s=%s", cmd, val) end
end

function ReceivedFromSerial(idBinding, strData)
  if gTraffic then LogCritical("RX %s", Visible(strData)) end
  gRxBuf = gRxBuf .. strData
  while true do
    local pos = gRxBuf:find("[\26\r\n]")
    if not pos then break end
    local seg = gRxBuf:sub(1, pos - 1)
    gRxBuf = gRxBuf:sub(pos + 1)
    if #seg > 0 then HandleFrame(seg) end
  end
  if #gRxBuf > 512 then gRxBuf = "" end   -- never grow without bound on line noise
end

-------------------------------------------------
-- POLLING
-------------------------------------------------
local function SendQueries()
  for key, useful in pairs(gUsefulQueries) do
    if useful then Enqueue({ kind = "serial", data = Frame(key .. "QSTN"), label = key .. "QSTN" }) end
  end
end

local function PollTick()
  if gDetect or not UsingSerial() then return end
  if gRxSincePoll then gMissed = 0 else gMissed = gMissed + 1 end
  gRxSincePoll = false
  if gMissed >= LINK_LOST_AFTER then SetLink(false) end
  SendQueries()
end

local function StartPolling()
  if gPollTimer then pcall(function() gPollTimer:Cancel() end); gPollTimer = nil end
  local secs = tonumber(Prop("Status Poll Seconds")) or 15
  if secs <= 0 or not UsingSerial() then return end
  gRxSincePoll = true
  -- bRepeat = true: a one-shot re-armed with Reset() does NOT repeat (YAS-209, 2026-07-31).
  gPollTimer = C4:SetTimer(secs * 1000, function() PollTick() end, true)
end

-------------------------------------------------
-- DETECT SERIAL PROTOCOL
-------------------------------------------------
local function FinishDetect(report)
  gDetect = nil
  for _, line in ipairs(report) do LogCritical("%s", line) end
  StartPolling()
end

local function DetectPhase2(unit, eolName, eol)
  local results, i = {}, 0
  local report = { string.format("[detect] UNIT TYPE %s, line ending %s - the changer answers.", unit, eolName),
                   "[detect] querying status keys (ZZZ is the negative control):" }
  local current, got
  gDetect = { onFrame = function(_, cmd, val) if cmd == current then got = val end end }

  local function nextKey()
    if current then results[current] = got end
    i = i + 1
    local key = PROBE_KEYS[i]
    if not key then
      local useful = {}
      for _, k in ipairs(PROBE_KEYS) do
        local v = results[k]
        local verdict = (v == nil) and "no reply" or (v == "N/A" and "N/A (not supported)" or ("ANSWERS: " .. v))
        table.insert(report, string.format("[detect]   %sQSTN -> %s", k, verdict))
        if v and v ~= "N/A" and k ~= "ZZZ" then useful[#useful + 1] = k; gUsefulQueries[k] = true end
      end
      if results.ZZZ and results.ZZZ ~= "N/A" then
        table.insert(report, "[detect] WARNING: the negative control ZZZ got a real reply, so the changer "
          .. "answers anything and the key list above is NOT evidence. Use Log Serial Traffic instead.")
        for _, k in ipairs(useful) do if k ~= "PWR" then gUsefulQueries[k] = nil end end
      else
        table.insert(report, "[detect] negative control passed (ZZZ not answered).")
        table.insert(report, "[detect] polling from now on: " .. (#useful > 0 and table.concat(useful, " ") or "PWR"))
      end
      table.insert(report, "[detect] NEXT: set Log Serial Traffic = On and press buttons on the changer's front "
        .. "panel; any status it announces is logged and listed in Status Keys Seen.")
      FinishDetect(report)
      return
    end
    current, got = key, nil
    RawSerialSend(Frame(key .. "QSTN", unit, eol))
    C4:SetTimer(DETECT_WAIT_MS, function() nextKey() end, false)
  end
  current = nil
  nextKey()
end

local function StartDetect()
  if gDetect then LogCritical("[detect] already running"); return end
  if not UsingSerial() then
    LogCritical("[detect] Control Method is IR only - set it to a Serial option first."); return
  end
  if gPollTimer then pcall(function() gPollTimer:Cancel() end); gPollTimer = nil end
  gQueue = {}

  local combos = {}
  for _, e in ipairs(DETECT_ENDINGS) do
    for _, u in ipairs(DETECT_UNITS) do combos[#combos + 1] = { u = u, en = e[1], e = e[2] } end
  end
  LogCritical("[detect] asking %d unit-type/line-ending combinations for power state (~%ds)...",
    #combos, math.ceil(#combos * DETECT_WAIT_MS / 1000))

  local idx, hit = 0, nil
  gDetect = { onFrame = function(unit, cmd) if cmd == "PWR" and not hit then hit = unit end end }

  local function nextCombo()
    if hit then
      local c = combos[idx]
      -- Trust the unit char the changer put in its own reply over the one we guessed.
      local unit = hit:match("^%d$") and hit or c.u
      gUnit, gEol = unit, c.e
      PersistData = PersistData or {}
      PersistData.unit, PersistData.eolName = unit, c.en
      UpdateProp("Detected Unit Type", unit .. " (" .. c.en .. ")")
      UpdateProp("Line Ending", c.en)
      DetectPhase2(unit, c.en, c.e)
      return
    end
    idx = idx + 1
    local c = combos[idx]
    if not c then
      UpdateProp("Detected Unit Type", "NO ANSWER on any unit type")
      FinishDetect({
        "[detect] NOTHING ANSWERED on any unit type or line ending.",
        "[detect] Check in this order: (1) cable is NULL MODEM (Integra requires it); (2) the changer is "
          .. "plugged in - it should answer even in standby; (3) the controller serial port is 9600 8N1.",
        "[detect] If the cable is right and still nothing, the changer may only accept commands and never "
          .. "reply: choose 'Serial (IR fallback)' and test commands by ear with Send Raw ISCP Command." })
      return
    end
    RawSerialSend(Frame("PWRQSTN", c.u, c.e))
    C4:SetTimer(DETECT_WAIT_MS, function() nextCombo() end, false)
  end
  nextCombo()
end

-------------------------------------------------
-- ACTIONS
-------------------------------------------------
local function SendRaw()
  local raw = tostring(Prop("Raw ISCP Command") or "")
  if raw == "" then LogCritical("Raw ISCP Command is empty"); return end
  local data = Frame(raw)
  LogCritical("raw -> %s", Visible(data))
  Enqueue({ kind = "serial", data = data, label = "raw" })
end

local function GetStatus()
  if not UsingSerial() then
    LogCritical("status: Control Method is IR only, so nothing can be read back. Values shown "
      .. "would be guesses, so none are shown.")
    return
  end
  SendQueries()
  C4:SetTimer(1500, function()
    local _, setName = CommandSet()
    LogCritical("---- CDC-3.4 status ----")
    LogCritical("control method : %s, command set: %s", tostring(Prop("Control Method")), setName)
    LogCritical("unit type      : %s (property: %s), line ending %s", UnitChar(),
      tostring(Prop("ISCP Unit Type")), Visible(gEol))
    LogCritical("serial link    : %s%s", gLinkOk == nil and "never heard from" or (gLinkOk and "OK" or "NO REPLY"),
      gLastRx and (", last reply " .. os.date("%H:%M:%S", gLastRx)) or "")
    LogCritical("power          : %s", gPower == nil and "unknown" or (gPower and "On" or "Standby"))
    LogCritical("transport      : %s", gTransport or "unknown")
    LogCritical("disc / track   : %s / %s", tostring(gDisc or "unknown"), tostring(gTrack or "unknown"))
    LogCritical("keys seen      : %s", #gKeysOrder > 0 and table.concat(gKeysOrder, " ") or "none")
  end, false)
end

local function TestIr()
  local okB, bound = pcall(function() return C4:GetBoundProviderDevice(C4:GetDeviceID(), IR_BINDING) end)
  LogCritical("IR test: firing DISPLAY (code %d) on binding %d. Bound provider device: %s. "
    .. "Watch the emitter LED and the changer's display.", IR.DISPLAY, IR_BINDING,
    okB and tostring(bound) or "unknown")
  C4:SendIR(IR_BINDING, IR.DISPLAY)
end

local ACTIONS = {
  DetectProtocol = StartDetect,
  SendRaw        = SendRaw,
  GetStatus      = GetStatus,
  TestIr         = TestIr,
}

-------------------------------------------------
-- PROXY
-------------------------------------------------
local function FirstNumber(t, ...)
  for _, k in ipairs({ ... }) do if t[k] and tonumber(t[k]) then return tonumber(t[k]) end end
  return nil
end

-- Parameter names for GO_TO_* are not documented in discchanger.c4i (its descriptions say
-- "INTEGER"), so the handler looks for any plausible key and logs the raw params the first few
-- times so the real names can be confirmed on the bench.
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
      Enqueue({ kind = "wait", ms = DISC_ROTATE_MS })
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
  if strName == "Line Ending" then
    gEol = EolFromProp()
  elseif strName == "ISCP Unit Type" then
    local p = tostring(Prop("ISCP Unit Type"))
    if p:match("^%d$") then
      gUnit = p
      UpdateProp("Detected Unit Type", "set by hand: " .. p)
    end
  elseif strName == "Control Method" or strName == "Status Poll Seconds" then
    ResetStatusProps()
    if gInitDone then StartPolling() end
  end
end

function OnBindingChanged(idBinding, strClass, bIsBound)
  if idBinding == SERIAL_BINDING and bIsBound and gInitDone and UsingSerial() then
    LogInfo("serial bound - querying")
    SendQueries()
  end
end

function OnDriverLateInit()
  ApplyLogProps()
  gEol = EolFromProp()
  PersistData = PersistData or {}
  local p = tostring(Prop("ISCP Unit Type") or "Auto-detect")
  if p:match("^%d$") then gUnit = p
  elseif PersistData.unit then
    gUnit = PersistData.unit
    UpdateProp("Detected Unit Type", gUnit .. " (" .. tostring(PersistData.eolName or "CR") .. ")")
  end
  UpdateProp("Driver Version", "@BUILD@")
  LogCritical("Integra CDC-3.4 driver @BUILD@ loaded; control %s, unit %s", ControlMode(),
    gUnit or "not detected")
  ResetStatusProps()
  gInitDone = true
  StartPolling()

  -- Auto-detect on first load: nothing has been learned yet and the dealer chose Auto-detect.
  if UsingSerial() and not gUnit then
    C4:SetTimer(5000, function() if not gUnit and not gDetect then StartDetect() end end, false)
  end
end

function OnDriverDestroyed()
  if gPollTimer then pcall(function() gPollTimer:Cancel() end) end
end
