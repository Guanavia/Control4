-- Nexus 21 Apex Mount (LensShift). Copyright 2026 David Woychek / Property Renewal Co, LLC dba LensShift Technologies. All rights reserved.
-- Controls a Nexus 21 Apex motorized TV mount by IP (local HTTP API) or IR.
-- Nothing is ever written to the controller's file system.

local VERSION = "@BUILD@"
-- IR must be connection 2: id 1 is reserved for serial in a lua_gen driver.
local IR_BINDING, KEYPAD, SSDP_BINDING, SSDP_PORT = 2, 5002, 6001, 1900
local SSDP_ADDRESS = "239.255.255.250"
local SSDP_TARGET = "urn:Nexus21:service:basicevent:1"

-- word: sent over IP. ir: code id in driver.xml. link: keypad connection. button: id on the
-- built-in keypad. sent: event id.
local COMMANDS = {
  ["Home"]              = { word = "HOME",              ir = 1000, link = 301, button = 0, sent = 8 },
  ["Memory Position 1"] = { word = "MEMORY POSITION 1", ir = 11,   link = 302, button = 1, sent = 9 },
  ["Memory Position 2"] = { word = "MEMORY POSITION 2", ir = 12,   link = 303, button = 2, sent = 10 },
  ["Memory Position 3"] = { word = "MEMORY POSITION 3", ir = 13,   link = 304, button = 3, sent = 11 },
  ["Stop"]              = { word = "STOP",              ir = 2,    link = 305, button = 4, sent = 12 },
}
local BY_LINK, BY_BUTTON = {}, {}
for name, c in pairs(COMMANDS) do BY_LINK[c.link] = name; BY_BUTTON[c.button] = name end

local EVENT_ACCEPTED, EVENT_FAILED = 1, 2
local LED_ON, LED_OFF = "0000ff", "000000"
local SWEEP_AT_ONCE, OFFLINE_POLLS_BEFORE_RESCAN = 16, 3

local gShown = {}
local gAddress, gMac                       -- mount in use, and its MAC if it told us
local gFound, gScan = {}, nil              -- gFound[ip] = mac or ""
local gPollTimer, gPollBusy = nil, false
local gMisses, gGeneration = 0, 0
local gPushed = {}

-- Debug Mode levels: 1 Basic (what happened), 2 Detailed (each step and why), 3 Raw (every byte).
local LEVELS = { ["Print - Basic"] = 1, ["Print - Detailed"] = 2, ["Print - Raw"] = 3, ["Print"] = 2 }

local function say(msg) print("[Apex " .. os.date("%H:%M:%S") .. "] " .. msg) end

local function dbg(level, msg)
  if (LEVELS[Properties["Debug Mode"]] or 0) >= level then say(msg) end
end

local function trim(s) return (tostring(s or ""):gsub("%s", "")) end
local function isIR() return Properties["Control Method"] == "IR" end
local function isAuto() return Properties["Address Mode"] ~= "Manual" end

local function xml(s)
  return (tostring(s):gsub("[&<>\"]", { ["&"] = "&amp;", ["<"] = "&lt;", [">"] = "&gt;", ['"'] = "&quot;" }))
end

local function panelState()
  return "<apex><connection>" .. xml(gShown["Connection Status"] or "") ..
    "</connection><command>" .. xml(gShown["Last Command"] or "") ..
    "</command></apex>"
end

local function show(name, value)
  if gShown[name] == value then return end
  gShown[name] = value
  C4:UpdateProperty(name, value)
  C4:SendDataToUI(panelState())
end

local function setOnline(online, detail)
  local text = online and "Online" or detail
  if gShown["Connection Status"] ~= text then dbg(1, "status: " .. text) end
  show("Connection Status", online and "Online" or detail)
  C4:SetVariable("ONLINE", online and "1" or "0")
end

---------------------------------------------------------------- HTTP

local function request(method, url, body, onDone, timeout)
  dbg(3, ">> " .. method .. " " .. url .. (body and ("  body " .. body) or ""))
  local t = C4:url()
    :OnDone(function(_, responses, errCode, errMsg)
      local r = responses and responses[#responses]
      if errCode ~= 0 or not r then
        local why = tostring(errMsg or "error") .. ", code " .. tostring(errCode)
        dbg(3, "<< " .. url .. "  no reply (" .. why .. ")")
        return onDone(nil, "no reply (" .. why .. ")")
      end
      if (LEVELS[Properties["Debug Mode"]] or 0) >= 3 then
        local h = {}
        for k, v in pairs(r.headers or {}) do h[#h + 1] = tostring(k) .. "=" .. tostring(v) end
        dbg(3, "<< " .. url .. "  HTTP " .. tostring(r.code) .. " [" .. table.concat(h, "; ") .. "] " .. tostring(r.body))
      end
      onDone(tostring(r.body or ""), nil, r.code)
    end)
    :SetOptions({ fail_on_error = false, timeout = timeout or 10, connect_timeout = math.min(timeout or 5, 5) })
  if method == "POST" then return t:Post(url, body, { ["Content-Type"] = "application/json" }) end
  return t:Get(url, {})
end

local function decode(body)
  local ok, data = pcall(function() return C4:JsonDecode(body) end)
  if ok and type(data) == "table" then return data end
end

local function getJson(ip, path, onDone, timeout)
  request("GET", "http://" .. ip .. path, nil, function(body, problem, code)
    if not body then return onDone(nil, problem) end
    local data = decode(body)
    if not data then return onDone(nil, "unexpected reply (HTTP " .. tostring(code) .. ")", body) end
    onDone(data, nil, body)
  end, timeout)
end

---------------------------------------------------------------- Status

local startScan

-- asked: someone ran Check Status, so always print the answer.
local function poll(asked)
  local tell = asked and say or function(msg) dbg(2, msg) end
  if isIR() then return tell("Control Method is IR: one-way, so there is no status to read") end
  if not gAddress then return tell("no mount address yet: run Find Mounts, or enter Manual IP Address") end
  if gPollBusy then return end
  gPollBusy = true
  local generation = gGeneration
  getJson(gAddress, "/api/status", function(data, problem, body)
    gPollBusy = false
    if generation ~= gGeneration then return poll(asked) end   -- settings changed while waiting
    tell("status of " .. tostring(gAddress) .. ": " .. (data and body or problem))
    if not data then
      gMisses = gMisses + 1
      setOnline(false, "Offline: " .. problem)
      if gMisses % 20 == OFFLINE_POLLS_BEFORE_RESCAN and isAuto() then startScan(false) end
      return
    end
    gMisses = 0
    setOnline(true)
  end)
end

local function startPolling()
  if gPollTimer then gPollTimer:Cancel(); gPollTimer = nil end
  local seconds = tonumber(Properties["Status Poll Seconds"]) or 0
  if seconds > 0 and not isIR() then
    gPollTimer = C4:SetTimer(seconds * 1000, function() poll() end, true)
  end
end

---------------------------------------------------------------- Choosing a mount

local function useAddress(ip, mac)
  if ip ~= gAddress then
    gGeneration = gGeneration + 1
    gMisses = 0
  end
  gAddress, gMac = ip, mac
  show("Mount Address", ip or "None")
end

local function remember(ip, mac)
  C4:PersistSetValue("mount", { ip = ip, mac = mac or "" })
  useAddress(ip, mac)
end

local function label(ip, mac) return mac ~= "" and (ip .. " (" .. mac .. ")") or ip end

local function updateList()
  local items = {}
  for ip, mac in pairs(gFound) do items[#items + 1] = label(ip, mac) end
  table.sort(items)
  table.insert(items, 1, "Select a mount")
  local current = items[1]
  if gAddress and gFound[gAddress] then current = label(gAddress, gFound[gAddress]) end
  C4:UpdatePropertyList("Discovered Mounts", table.concat(items, ","), current)
end

-- Never switches to a different mount on its own: only the first pick, or the same MAC at a new address.
local function chooseMount()
  if not isAuto() then return end
  local count, only = 0, nil
  for ip in pairs(gFound) do count = count + 1; only = ip end
  if gAddress and gFound[gAddress] then
    remember(gAddress, gFound[gAddress])
  elseif gAddress and gMac and gMac ~= "" then
    for ip, mac in pairs(gFound) do
      if mac == gMac then dbg(1, "same mount found at a new address: " .. ip); remember(ip, mac); return poll() end
    end
    return setOnline(false, "Offline: saved mount not found")
  elseif gAddress then
    return setOnline(false, "Offline: saved mount not found, check Discovered Mounts")
  elseif count == 1 then
    remember(only, gFound[only])
  elseif count > 1 then
    return setOnline(false, count .. " mounts found: pick one in Discovered Mounts")
  else
    return setOnline(false, "No mount found: set Address Mode to Manual")
  end
  poll()
end

---------------------------------------------------------------- Discovery

local function finishScan()
  local scan = gScan
  gScan = nil
  if scan.timer then scan.timer:Cancel() end
  C4:NetDisconnect(SSDP_BINDING, SSDP_PORT)
  -- A quick scan can miss mounts, so it only adds to the list. A full scan replaces it.
  if scan.full then gFound = scan.found
  else
    if gAddress then gFound[gAddress] = nil end   -- it stopped answering, so it must be found again
    for ip, mac in pairs(scan.found) do gFound[ip] = mac end
  end
  local n = 0
  for _ in pairs(scan.found) do n = n + 1 end
  local reasons = {}
  for why, count in pairs(scan.reasons) do reasons[#reasons + 1] = count .. " x " .. why end
  table.sort(reasons)
  dbg(1, "scan finished: " .. n .. " Apex found, " .. scan.asked .. " addresses asked, " ..
    scan.answered .. " answered, " .. scan.ssdp .. " discovery replies")
  for _, line in ipairs(reasons) do dbg(2, "  " .. line) end
  updateList()
  chooseMount()
end

local function maybeFinish(scan)
  if scan == gScan and scan.pending == 0 and scan.listened and scan.swept then finishScan() end
end

-- An Apex has POSITION in its status. Nexus 21 lifts have VERTICAL and HORIZONTAL, so they are
-- skipped. This reads the raw text on purpose: a null POSITION can vanish when the JSON is decoded.
local function notApex(body, data, problem)
  if not body then return problem end
  if not data then return "answered, but not with JSON" end
  if body:find('"VERTICAL"', 1, true) then return "Nexus 21 lift, not an Apex" end
  if not (body:find('"STATUS"', 1, true) and body:find('"POSITION"', 1, true)) then
    return "answered with JSON, but not an Apex status"
  end
end

local function check(scan, ip, timeout, done)
  if scan.checked[ip] then if done then done() end return end
  scan.checked[ip] = true
  scan.pending = scan.pending + 1
  scan.asked = scan.asked + 1
  local function over()
    scan.pending = scan.pending - 1
    if done then done() end
    maybeFinish(scan)
  end
  getJson(ip, "/api/status", function(data, problem, body)
    if body then scan.answered = scan.answered + 1 end
    local why = notApex(body, data, problem)
    if why then
      scan.reasons[why] = (scan.reasons[why] or 0) + 1
      if body then dbg(2, "  " .. ip .. ": " .. why .. ": " .. body:sub(1, 120):gsub("%c", " ")) end
      return over()
    end
    request("GET", "http://" .. ip .. "/api/mac", nil, function(reply)
      local mac = (reply or ""):match("%x%x[:-]%x%x[:-]%x%x[:-]%x%x[:-]%x%x[:-]%x%x") or ""
      scan.found[ip] = mac:gsub("-", ":"):upper()
      dbg(1, "found an Apex at " .. ip .. (mac ~= "" and (", MAC " .. scan.found[ip]) or ", no MAC given"))
      over()
    end, 4)
  end, timeout)
end

local function sweep(scan)
  local own = trim(C4:GetControllerNetworkAddress())
  local net, host = own:match("^(%d+%.%d+%.%d+%.)(%d+)$")
  if not net then
    dbg(1, "cannot check the subnet: controller address reads as '" .. own .. "'")
    scan.swept = true
    return maybeFinish(scan)
  end
  dbg(1, "controller is " .. own .. ", checking " .. net .. "1-254")
  local at, active = 0, 0
  local function more()
    while active < SWEEP_AT_ONCE and at < 254 do
      at = at + 1
      if at ~= tonumber(host) then
        active = active + 1
        check(scan, net .. at, 4, function() active = active - 1; C4:SetTimer(1, more) end)
      end
    end
    if at >= 254 and active == 0 and not scan.swept then scan.swept = true; maybeFinish(scan) end
  end
  more()
end

-- full: ask over SSDP, then also check every address on the controller's subnet.
startScan = function(full)
  if isIR() then return dbg(1, "not scanning: Control Method is IR") end
  if gScan then return dbg(1, "a scan is already running") end
  local scan = { asked = 0, answered = 0, ssdp = 0, reasons = {}, full = full, found = {}, checked = {}, pending = 0, listened = false, swept = not full }
  gScan = scan
  if not gAddress then setOnline(false, "Searching for a mount...") end
  dbg(1, full and "full scan: asking for mounts, then checking the subnet" or "quick scan: asking for mounts")
  C4:NetConnect(SSDP_BINDING, SSDP_PORT, "UDP")
  if gAddress then check(scan, gAddress, 5) end   -- a known mount is the best test of the checks
  scan.timer = C4:SetTimer(6000, function()
    scan.timer = nil
    scan.listened = true
    if full then sweep(scan) else maybeFinish(scan) end
  end)
end

function OnConnectionStatusChanged(idBinding, nPort, strStatus)
  if idBinding ~= SSDP_BINDING then return end
  dbg(2, "discovery socket " .. tostring(strStatus))
  if strStatus ~= "ONLINE" or not gScan then return end
  local packet = table.concat({ "M-SEARCH * HTTP/1.1", "HOST: " .. SSDP_ADDRESS .. ":1900",
    'MAN: "ssdp:discover"', "MX: 2", "ST: " .. SSDP_TARGET, "", "" }, "\r\n")
  for _ = 1, 3 do C4:SendToNetwork(SSDP_BINDING, SSDP_PORT, packet) end
end

function ReceivedFromNetwork(idBinding, nPort, strData)
  if idBinding ~= SSDP_BINDING or not gScan then return end
  dbg(3, "discovery reply: " .. strData:gsub("%c+", " | "))
  if not strData:lower():find("nexus21", 1, true) then return end
  gScan.ssdp = gScan.ssdp + 1
  local ip = strData:match("[Ll][Oo][Cc][Aa][Tt][Ii][Oo][Nn]:%s*[Hh][Tt][Tt][Pp]://(%d+%.%d+%.%d+%.%d+)")
  dbg(2, "Nexus 21 device announced itself at " .. tostring(ip))
  if ip then check(gScan, ip, 5) end
end

---------------------------------------------------------------- Commands

local function finish(name, problem)
  if problem then
    say(name .. " FAILED: " .. problem)
    show("Last Command", name .. " - failed: " .. problem)
    C4:FireEventByID(EVENT_FAILED)
  else
    dbg(1, name .. ": accepted")
    show("Last Command", name .. " - accepted")
    C4:FireEventByID(EVENT_ACCEPTED)
  end
end

-- Sent once, immediately. Movement is never retried or queued, so Stop always goes straight out.
local function send(name)
  local c = COMMANDS[name]
  if isIR() then
    dbg(1, name .. ": sending IR code " .. c.ir)
    C4:SendIR(IR_BINDING, c.ir)
    show("Last Command", name .. " - sent by IR (not confirmed)")
    C4:FireEventByID(c.sent)
    return
  end
  if not gAddress then return finish(name, "no mount address") end
  local body = '{"COMMAND":"' .. c.word .. '"}'
  dbg(1, name .. ": sending to " .. gAddress)
  show("Last Command", name .. " - sent")
  C4:FireEventByID(c.sent)
  request("POST", "http://" .. gAddress .. "/api/command", body, function(reply, problem, code)
    if not reply then return finish(name, problem) end
    dbg(2, name .. ": mount replied " .. reply)
    setOnline(true)
    local data = decode(reply)
    if not data then return finish(name, "unexpected reply (HTTP " .. tostring(code) .. ")") end
    if data.STATUS ~= "OK" then
      local why = data.EXCEPTION or data.STATUS
      return finish(name, "mount said " .. (type(why) == "string" and why or "nothing useful"))
    end
    finish(name)
  end)
end

-- Everything (programming, Actions tab, panel, keypads) comes through here.
local function run(name)
  if COMMANDS[name] then send(name) return true end
  if name == "Check Status" then poll(true) return true end
  if name == "Find Mounts" then startScan(true) return true end
end

function ExecuteCommand(strCommand, tParams)
  if strCommand == "LUA_ACTION" then strCommand = tParams and tParams.ACTION end
  if strCommand == "GetState" then return C4:SendDataToUI(panelState()) end
  if not run(strCommand) then dbg(2, "ignored command " .. tostring(strCommand)) end
end

function UIRequest(strCommand)
  if strCommand ~= "GetState" then run(strCommand) end
  return panelState()
end

-- Act on the push, which is immediate. A click on its own counts too: some virtual buttons send
-- nothing else. A click that belongs to a push already acted on is dropped.
local function press(key, name, action)
  if action == "push" then
    gPushed[key] = os.time()
    send(name)
  elseif action == "click" then
    local at = gPushed[key]
    gPushed[key] = nil
    if not at or os.time() - at > 2 then send(name) end
  end
end

local LINK_ACTIONS = { DO_PUSH = "push", DO_CLICK = "click" }
local KEYPAD_ACTIONS = { [1] = "push", [2] = "click" }

function ReceivedFromProxy(idBinding, strCommand, tParams)
  dbg(3, "from connection " .. tostring(idBinding) .. ": " .. tostring(strCommand))
  if idBinding == KEYPAD then
    if strCommand ~= "KEYPAD_BUTTON_ACTION" then return end
    local id, action = tonumber(tParams.BUTTON_ID), tonumber(tParams.ACTION)
    local name = BY_BUTTON[id]
    if not name then return end
    C4:SendToProxy(KEYPAD, "KEYPAD_BUTTON_ACTION", { BUTTON_ID = id, ACTION = action }, "NOTIFY")
    return press("keypad" .. id, name, KEYPAD_ACTIONS[action])
  end
  local name = BY_LINK[idBinding]
  if not name then return end               -- opening the panel (SELECT) must never move the mount
  if strCommand == "REQUEST_BUTTON_COLORS" then
    C4:SendToProxy(idBinding, "BUTTON_COLORS", { ON_COLOR = LED_ON, OFF_COLOR = LED_OFF }, "NOTIFY")
    return C4:SendToProxy(idBinding, "MATCH_LED_STATE", { STATE = false })
  end
  press(idBinding, name, LINK_ACTIONS[strCommand])
end

local function addKeypadButtons()
  for id = 0, 4 do
    local name = BY_BUTTON[id]
    C4:SendToProxy(KEYPAD, "NEW_KEYPAD_BUTTON", { BUTTON_ID = id, NAME = name,
      ENGRAVING = (name:gsub("Memory Position", "Memory")), SLOTS = 1,
      ON_COLOR = LED_ON, OFF_COLOR = LED_OFF, LOCK_COLORS = true }, "NOTIFY")
  end
end

---------------------------------------------------------------- Settings and startup

local function applySettings()
  gGeneration = gGeneration + 1
  gMisses = 0
  startPolling()
  if isIR() then
    show("Mount Address", "Not used (IR)")
    return setOnline(false, "IR: one-way, no status")
  end
  if isAuto() then
    local saved = C4:PersistGetValue("mount")
    if type(saved) == "table" and saved.ip then
      useAddress(saved.ip, saved.mac)
      poll()
    else
      useAddress(nil)
      startScan(true)
    end
  else
    local ip = trim(Properties["Manual IP Address"])
    if ip == "" then
      useAddress(nil)
      return setOnline(false, "Manual IP Address is empty")
    end
    useAddress(ip)
    poll()
  end
end

-- Typing an address, or picking a mount, is a clear choice: make Address Mode follow it.
local function setMode(mode)
  dbg(1, "Address Mode set to " .. mode)
  C4:UpdateProperty("Address Mode", mode)
  Properties["Address Mode"] = mode
end

function OnPropertyChanged(name)
  if name == "Control Method" or name == "Address Mode" then
    applySettings()
  elseif name == "Manual IP Address" then
    if trim(Properties[name]) ~= "" and isAuto() then setMode("Manual") end
    if not isAuto() then applySettings() end
  elseif name == "Status Poll Seconds" then
    startPolling()
  elseif name == "Discovered Mounts" then
    local ip = (Properties[name] or ""):match("^%d+%.%d+%.%d+%.%d+")
    if ip and not isIR() then
      if not isAuto() then setMode("Auto Discovery") end
      remember(ip, gFound[ip])
      poll()
    end
  end
end

function OnDriverInit()
  C4:AddVariable("ONLINE", "0", "BOOL", true)
end

function OnDriverLateInit()
  show("Driver Version", VERSION)
  C4:ErrorLog("Nexus 21 Apex Mount (LensShift) " .. VERSION .. " loaded")
  C4:CreateNetworkConnection(SSDP_BINDING, SSDP_ADDRESS)
  addKeypadButtons()
  updateList()
  applySettings()
end

function OnDriverDestroyed()
  if gPollTimer then gPollTimer:Cancel() end
  if gScan and gScan.timer then gScan.timer:Cancel() end
end
