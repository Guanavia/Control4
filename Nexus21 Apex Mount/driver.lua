-- Nexus 21 Apex Mount (LensShift). Copyright 2026 David Woychek / Property Renewal Co, LLC dba LensShift Technologies. All rights reserved.
-- Controls a Nexus 21 Apex motorized TV mount by IP (local HTTP API) or IR.
-- Nothing is ever written to the controller's file system.

local VERSION = "@BUILD@"
-- IR must be connection 2: id 1 is reserved for serial in a lua_gen driver.
local IR_BINDING, SSDP_BINDING, SSDP_PORT = 2, 6001, 1900
local SSDP_ADDRESS = "239.255.255.250"
local SSDP_TARGET = "urn:Nexus21:service:basicevent:1"

-- word: sent over IP. ir: code id in driver.xml. link: keypad connection. sent/reached: event ids.
local COMMANDS = {
  ["Home"]              = { word = "HOME",              ir = 1000, link = 301, sent = 8,  reached = 4 },
  ["Memory Position 1"] = { word = "MEMORY POSITION 1", ir = 11,   link = 302, sent = 9,  reached = 5 },
  ["Memory Position 2"] = { word = "MEMORY POSITION 2", ir = 12,   link = 303, sent = 10, reached = 6 },
  ["Memory Position 3"] = { word = "MEMORY POSITION 3", ir = 13,   link = 304, sent = 11, reached = 7 },
  ["Stop"]              = { word = "STOP",              ir = 2,    link = 305, sent = 12 },
}
local BY_LINK = {}
for name, c in pairs(COMMANDS) do BY_LINK[c.link] = name end

local EVENT_ACCEPTED, EVENT_FAILED, EVENT_POSITION = 1, 2, 3
local SWEEP_AT_ONCE, OFFLINE_POLLS_BEFORE_RESCAN = 16, 3

local gShown = {}
local gAddress, gMac                       -- mount in use, and its MAC if it told us
local gFound, gScan = {}, nil              -- gFound[ip] = mac or ""
local gPollTimer, gFastTimer, gPollBusy = nil, nil, false
local gPosition, gPlace = nil, nil         -- raw text from the mount, and the command it matches
local gMisses, gGeneration = 0, 0
local gPushed = {}

local function dbg(msg)
  if Properties["Debug Mode"] == "Print" then print("[Apex] " .. msg) end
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
    "</command><position>" .. xml(gShown["Last Position"] or "") ..
    "</position><place>" .. xml(gPlace or "") .. "</place></apex>"
end

local function show(name, value)
  if gShown[name] == value then return end
  gShown[name] = value
  C4:UpdateProperty(name, value)
  C4:SendDataToUI(panelState())
end

local function setOnline(online, detail)
  show("Connection Status", online and "Online" or detail)
  C4:SetVariable("ONLINE", online and "1" or "0")
end

local function sendLed(name)
  C4:SendToProxy(COMMANDS[name].link, "MATCH_LED_STATE", { STATE = (gPlace == name) })
end

local function setPlace(place)
  if place == gPlace then return end
  gPlace = place
  for name in pairs(COMMANDS) do sendLed(name) end
  C4:SendDataToUI(panelState())
end

---------------------------------------------------------------- HTTP

local function request(onDone, timeout)
  return C4:url()
    :OnDone(function(_, responses, errCode, errMsg)
      local r = responses and responses[#responses]
      if errCode ~= 0 or not r then
        return onDone(nil, "no reply (" .. tostring(errMsg or errCode) .. ")")
      end
      onDone(r.body or "", nil, r.code)
    end)
    :SetOptions({ fail_on_error = false, timeout = timeout or 10, connect_timeout = timeout or 5 })
end

local function decode(body)
  local ok, data = pcall(function() return C4:JsonDecode(body) end)
  if ok and type(data) == "table" then return data end
end

local function getJson(ip, path, onDone, timeout)
  request(function(body, problem, code)
    if not body then return onDone(nil, problem) end
    local data = decode(body)
    if not data then return onDone(nil, "unexpected reply (HTTP " .. tostring(code) .. ")") end
    onDone(data)
  end, timeout):Get("http://" .. ip .. path, {})
end

---------------------------------------------------------------- Status and position

local function matchPlace(text)
  local t = text:upper()
  if t:find("HOME", 1, true) then return "Home" end
  local n = t:match("^MEM[%a%s_]*([123])$") or t:match("^M([123])$")
  return n and ("Memory Position " .. n) or nil
end

local startScan

local function clearPosition(text)
  gPosition = nil
  show("Last Position", text)
  setPlace(nil)
end

local function poll()
  if isIR() then return end
  if not gAddress then return end
  if gPollBusy then return end
  gPollBusy = true
  local generation = gGeneration
  getJson(gAddress, "/api/status", function(data, problem)
    gPollBusy = false
    if generation ~= gGeneration then return poll() end   -- settings changed while waiting
    if not data then
      gMisses = gMisses + 1
      setOnline(false, "Offline: " .. problem)
      if gMisses % 20 == OFFLINE_POLLS_BEFORE_RESCAN and isAuto() then startScan(false) end
      return
    end
    gMisses = 0
    setOnline(true)
    dbg("status " .. tostring(data.STATUS) .. ", position " .. tostring(data.POSITION))
    local pos = data.POSITION
    if type(pos) == "number" then pos = tostring(pos) end
    if type(pos) ~= "string" or trim(pos) == "" then
      -- Blank means "not at a known spot". Keep the last real position on display.
      gShown.started = true
      show("Last Position", gPosition or "Not reported")
      return setPlace(nil)
    end
    show("Last Position", pos)
    if pos ~= gPosition then
      local first = gPosition == nil and gShown.started == nil
      gPosition = pos
      C4:SetVariable("LAST_POSITION", pos)
      if not first then C4:FireEventByID(EVENT_POSITION) end
    end
    local place = matchPlace(pos)
    if place ~= gPlace then
      setPlace(place)
      if place and gShown.started then C4:FireEventByID(COMMANDS[place].reached) end
    end
    gShown.started = true
  end)
end

-- After a command, look every 2 seconds for a minute so arrival is noticed promptly.
local function pollFast()
  if gFastTimer then gFastTimer:Cancel() end
  local left = 30
  gFastTimer = C4:SetTimer(2000, function(timer)
    left = left - 1
    poll()
    if left <= 0 then timer:Cancel(); gFastTimer = nil end
  end, true)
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
    gShown.started = nil
    clearPosition("Not reported")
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
      if mac == gMac then dbg("mount moved to " .. ip); remember(ip, mac); return poll() end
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
  dbg("scan finished, " .. n .. " found")
  updateList()
  chooseMount()
end

local function maybeFinish(scan)
  if scan == gScan and scan.pending == 0 and scan.listened and scan.swept then finishScan() end
end

-- An Apex reports POSITION. Nexus 21 lifts report VERTICAL and HORIZONTAL, so they are skipped.
local function check(scan, ip, timeout, done)
  if scan.checked[ip] then if done then done() end return end
  scan.checked[ip] = true
  scan.pending = scan.pending + 1
  local function over()
    scan.pending = scan.pending - 1
    if done then done() end
    maybeFinish(scan)
  end
  getJson(ip, "/api/status", function(data)
    if not data or data.STATUS == nil or data.POSITION == nil or data.VERTICAL ~= nil then return over() end
    request(function(body)
      local mac = (body or ""):match("%x%x[:-]%x%x[:-]%x%x[:-]%x%x[:-]%x%x[:-]%x%x") or ""
      scan.found[ip] = mac:gsub("-", ":"):upper()
      dbg("found Apex at " .. ip .. " " .. scan.found[ip])
      over()
    end, 4):Get("http://" .. ip .. "/api/mac", {})
  end, timeout)
end

local function sweep(scan)
  local own = trim(C4:GetControllerNetworkAddress())
  local net, host = own:match("^(%d+%.%d+%.%d+%.)(%d+)$")
  if not net then scan.swept = true return maybeFinish(scan) end
  dbg("checking " .. net .. "1-254")
  local at, active = 0, 0
  local function more()
    while active < SWEEP_AT_ONCE and at < 254 do
      at = at + 1
      if at ~= tonumber(host) then
        active = active + 1
        check(scan, net .. at, 2, function() active = active - 1; C4:SetTimer(1, more) end)
      end
    end
    if at >= 254 and active == 0 and not scan.swept then scan.swept = true; maybeFinish(scan) end
  end
  more()
end

-- full: ask over SSDP, then also check every address on the controller's subnet.
startScan = function(full)
  if gScan or isIR() then return end
  local scan = { full = full, found = {}, checked = {}, pending = 0, listened = false, swept = not full }
  gScan = scan
  if not gAddress then setOnline(false, "Searching for a mount...") end
  dbg(full and "full scan" or "quick scan")
  C4:NetConnect(SSDP_BINDING, SSDP_PORT, "UDP")
  scan.timer = C4:SetTimer(6000, function()
    scan.timer = nil
    scan.listened = true
    if full then sweep(scan) else maybeFinish(scan) end
  end)
end

function OnConnectionStatusChanged(idBinding, nPort, strStatus)
  if idBinding ~= SSDP_BINDING or strStatus ~= "ONLINE" or not gScan then return end
  local packet = table.concat({ "M-SEARCH * HTTP/1.1", "HOST: " .. SSDP_ADDRESS .. ":1900",
    'MAN: "ssdp:discover"', "MX: 2", "ST: " .. SSDP_TARGET, "", "" }, "\r\n")
  for _ = 1, 3 do C4:SendToNetwork(SSDP_BINDING, SSDP_PORT, packet) end
end

function ReceivedFromNetwork(idBinding, nPort, strData)
  if idBinding ~= SSDP_BINDING or not gScan then return end
  if not strData:lower():find("nexus21", 1, true) then return end
  local ip = strData:match("[Ll][Oo][Cc][Aa][Tt][Ii][Oo][Nn]:%s*[Hh][Tt][Tt][Pp]://(%d+%.%d+%.%d+%.%d+)")
  if ip then check(gScan, ip, 5) end
end

---------------------------------------------------------------- Commands

local function finish(name, problem)
  if problem then
    print("[Apex] " .. name .. " FAILED: " .. problem)
    show("Last Command", name .. " - failed: " .. problem)
    C4:FireEventByID(EVENT_FAILED)
  else
    show("Last Command", name .. " - accepted")
    C4:FireEventByID(EVENT_ACCEPTED)
  end
end

-- Sent once, immediately. Movement is never retried or queued, so Stop always goes straight out.
local function send(name)
  local c = COMMANDS[name]
  if isIR() then
    dbg("IR " .. name)
    C4:SendIR(IR_BINDING, c.ir)
    show("Last Command", name .. " - sent by IR (not confirmed)")
    C4:FireEventByID(c.sent)
    return
  end
  if not gAddress then return finish(name, "no mount address") end
  local body = '{"COMMAND":"' .. c.word .. '"}'
  dbg("POST http://" .. gAddress .. "/api/command " .. body)
  show("Last Command", name .. " - sent")
  C4:FireEventByID(c.sent)
  request(function(reply, problem, code)
    if not reply then return finish(name, problem) end
    dbg("reply " .. tostring(code) .. ": " .. reply)
    local data = decode(reply)
    if not data then return finish(name, "unexpected reply (HTTP " .. tostring(code) .. ")") end
    if data.STATUS ~= "OK" then
      local why = data.EXCEPTION or data.STATUS
      return finish(name, "mount said " .. (type(why) == "string" and why or "nothing useful"))
    end
    finish(name)
    pollFast()
  end):Post("http://" .. gAddress .. "/api/command", body, { ["Content-Type"] = "application/json" })
end

-- Everything (programming, Actions tab, panel, keypads) comes through here.
local function run(name)
  if COMMANDS[name] then send(name) return true end
  if name == "Check Status" then
    if gAddress or isIR() then poll() else startScan(true) end
    return true
  end
  if name == "Find Mounts" then startScan(true) return true end
end

function ExecuteCommand(strCommand, tParams)
  if strCommand == "LUA_ACTION" then strCommand = tParams and tParams.ACTION end
  if strCommand == "GetState" then return C4:SendDataToUI(panelState()) end
  if not run(strCommand) then dbg("ignored command " .. tostring(strCommand)) end
end

function UIRequest(strCommand)
  if strCommand ~= "GetState" then run(strCommand) end
  return panelState()
end

function ReceivedFromProxy(idBinding, strCommand)
  local name = BY_LINK[idBinding]
  if not name then return end               -- opening the panel (SELECT) must never move the mount
  if strCommand == "DO_PUSH" then
    gPushed[idBinding] = true
    send(name)
  elseif strCommand == "DO_CLICK" then      -- some virtual buttons send a click with no push
    if not gPushed[idBinding] then send(name) end
    gPushed[idBinding] = nil
  elseif strCommand == "DO_RELEASE" then
    gPushed[idBinding] = nil
  elseif strCommand == "REQUEST_BUTTON_COLORS" then
    C4:SendToProxy(idBinding, "BUTTON_COLORS", { ON_COLOR = "0000ff", OFF_COLOR = "000000" })
    sendLed(name)
  end
end

---------------------------------------------------------------- Settings and startup

local function applySettings()
  gGeneration = gGeneration + 1
  gMisses = 0
  if gFastTimer then gFastTimer:Cancel(); gFastTimer = nil end
  startPolling()
  if isIR() then
    clearPosition("Not available over IR")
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
  if not gPosition then show("Last Position", "Not reported") end
end

function OnPropertyChanged(name)
  if name == "Control Method" or name == "Address Mode" then
    applySettings()
  elseif name == "Manual IP Address" then
    if not isAuto() then applySettings() end
  elseif name == "Status Poll Seconds" then
    startPolling()
  elseif name == "Discovered Mounts" then
    local ip = (Properties[name] or ""):match("^%d+%.%d+%.%d+%.%d+")
    if ip and isAuto() and not isIR() then
      remember(ip, gFound[ip])
      poll()
    end
  end
end

function OnDriverInit()
  C4:AddVariable("ONLINE", "0", "BOOL", true)
  C4:AddVariable("LAST_POSITION", "", "STRING", true)
end

function OnDriverLateInit()
  show("Driver Version", VERSION)
  C4:ErrorLog("Nexus 21 Apex Mount (LensShift) " .. VERSION .. " loaded")
  C4:CreateNetworkConnection(SSDP_BINDING, SSDP_ADDRESS)
  updateList()
  applySettings()
end

function OnDriverDestroyed()
  if gPollTimer then gPollTimer:Cancel() end
  if gFastTimer then gFastTimer:Cancel() end
  if gScan and gScan.timer then gScan.timer:Cancel() end
end
