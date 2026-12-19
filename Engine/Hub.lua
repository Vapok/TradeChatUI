-- Engine/Hub.lua: TCUI-007 city / Trade-hub visibility predicate, launcher cue limiter and tip helper (AD-01 §14.6-14.8, §14.11).
-- Evaluate and Cue are PURE (API table / clock / effects injected). The event + debounce adapter at the bottom is thin.
-- Events are handled on a PRIVATE frame (ns.events is single-slot per event). IsResting() is deliberately NOT used.
local addonName, ns = ...

local Hub = {}
ns.Hub = Hub

Hub.CITY_MAP_DEPTH = 4
Hub.LAUNCHER_PULSE_MIN_GAP = 5
local DEBOUNCE = 0.5
local PEW_TRAILING = 3
local BADGE_CAP = 99

----------------------------------------------------------------------
-- Pure helper: first-time tutorial callout (BR-10, AC-11)
----------------------------------------------------------------------
function Hub.ShouldShowLauncherTip(visible, tipDone, windowShown)
  return visible == true and tipDone ~= true and windowShown ~= true
end

----------------------------------------------------------------------
-- Evaluate (pure over an injected api table)
-- api = { TradeIndex(), GetBestMapForUnit(unit), IsCityMap(id)|nil, GetMapInfo(id), IsSecret(v), ContinentType }
----------------------------------------------------------------------
local function liveApi()
  local cm = rawget(_G, "C_Map")
  local enum = rawget(_G, "Enum")
  return {
    TradeIndex = function()
      if ns.Channel and ns.Channel.State then return (ns.Channel.State()) end
      return nil
    end,
    GetBestMapForUnit = cm and cm.GetBestMapForUnit,
    IsCityMap = cm and cm.IsCityMap,
    GetMapInfo = cm and cm.GetMapInfo,
    IsSecret = ns.IsSecret,
    ContinentType = enum and enum.UIMapType and enum.UIMapType.Continent or 2,
  }
end
Hub.LiveApi = liveApi

local function secret(api, v)
  local f = api.IsSecret
  return type(f) == "function" and f(v) and true or false
end

-- Returns inCity (true|false|nil when C_Map.IsCityMap is missing), mapID|nil
local function chainIsCity(api)
  if type(api.GetBestMapForUnit) ~= "function" then return false, nil end
  local okMap, id = pcall(api.GetBestMapForUnit, "player")
  if not okMap or type(id) ~= "number" or id == 0 or secret(api, id) then return false, nil end
  local startID = id
  if type(api.IsCityMap) ~= "function" then return nil, startID end
  local continent = api.ContinentType or 2
  for _ = 1, Hub.CITY_MAP_DEPTH do
    if type(id) ~= "number" or id == 0 or secret(api, id) then break end
    local okC, isCity = pcall(api.IsCityMap, id)
    if okC and isCity == true then return true, startID end
    if type(api.GetMapInfo) ~= "function" then break end
    local okI, info = pcall(api.GetMapInfo, id)
    if not okI or type(info) ~= "table" then break end
    local mt = info.mapType
    if type(mt) == "number" and not secret(api, mt) and mt <= continent then break end
    id = info.parentMapID
  end
  return false, startID
end

function Hub.Evaluate(api)
  api = api or liveApi()
  local tradeIndex
  if type(api.TradeIndex) == "function" then
    local ok, v = pcall(api.TradeIndex)
    if ok and type(v) == "number" then tradeIndex = v end
  end
  local okChain, inCity, mapID = pcall(chainIsCity, api)
  if not okChain then inCity, mapID = false, nil end
  local visible = (tradeIndex ~= nil) or (inCity == true)
  local status = tradeIndex and "TRADE_AVAILABLE" or (inCity == true and "TRADE_NOT_JOINED") or "HIDDEN"
  return { visible = visible, status = status, tradeIndex = tradeIndex, inCity = inCity, mapID = mapID }
end

----------------------------------------------------------------------
-- Cue (pure state machine; clock and effects injected)
-- deps = { clock, countUnseen, showBadge(), playSound(), launcherVisible(), pulse(), sound(), onChange(badgeText, glowOn) }
----------------------------------------------------------------------
local Cue = {}
Cue.__index = Cue
Hub.CueClass = Cue

function Hub.NewCue(deps)
  deps = deps or {}
  return setmetatable({
    deps = deps, unseen = 0, ready = false, windowShown = false, lastPulseAt = -math.huge, lastKey = nil,
  }, Cue)
end

function Cue:ShowBadge()
  local f = self.deps.showBadge
  if f == nil then return true end
  if type(f) == "function" then return f() ~= false end
  return f ~= false
end

function Cue:PlaySoundEnabled()
  local f = self.deps.playSound
  if type(f) == "function" then return f() == true end
  return f == true
end

function Cue:LauncherVisible()
  local f = self.deps.launcherVisible
  if type(f) == "function" then return f() == true end
  return f == true
end

function Cue:BadgeText()
  if self.windowShown or not self:ShowBadge() or self.unseen <= 0 then return nil end
  if self.unseen > BADGE_CAP then return BADGE_CAP .. "+" end
  return self.unseen
end

function Cue:GlowOn()
  return (not self.windowShown) and self:ShowBadge() and self.ready and true or false
end

function Cue:Changed()
  local badge, glow = self:BadgeText(), self:GlowOn()
  local key = tostring(badge) .. "|" .. tostring(glow)
  if key ~= self.lastKey then
    self.lastKey = key
    if self.deps.onChange then self.deps.onChange(badge, glow) end
  end
end

function Cue:Notify(kind)
  if self.windowShown or not self:LauncherVisible() then return false end
  local now = (self.deps.clock or ns.Clock)()
  if now - self.lastPulseAt < Hub.LAUNCHER_PULSE_MIN_GAP then return false end
  self.lastPulseAt = now
  if self:ShowBadge() and self.deps.pulse then self.deps.pulse(kind) end
  if self:PlaySoundEnabled() and self.deps.sound then self.deps.sound(kind) end
  return true
end

function Cue:Recount()
  local f = self.deps.countUnseen
  local n = type(f) == "function" and f() or 0
  if type(n) ~= "number" then n = 0 end
  local increased = n > self.unseen
  self.unseen = n
  self:Changed()
  if increased then self:Notify("match") end
  return n
end

function Cue:OnAdState(state)
  local wasReady = self.ready
  self.ready = (state == "READY")
  self:Changed()
  if self.ready and not wasReady then self:Notify("ready") end
end

function Cue:OnWindow(shown)
  self.windowShown = shown == true
  self:Changed()
end

----------------------------------------------------------------------
-- Live state + thin adapter
----------------------------------------------------------------------
local function launcherSetting(key, default)
  local g = ns.G and ns.G()
  local l = g and g.launcher
  if type(l) == "table" and l[key] ~= nil then return l[key] end
  return default
end

local hubState = { visible = false, status = "HIDDEN" }
ns.hub = hubState

function Hub.State() return ns.hub end

Hub.Cue = Hub.NewCue({
  clock = function() return ns.Clock() end,
  countUnseen = function()
    if ns.Store and ns.Store.CountUnseen then return ns.Store.CountUnseen() end
    return 0
  end,
  showBadge = function() return launcherSetting("showBadge", true) end,
  playSound = function() return launcherSetting("playSound", false) end,
  launcherVisible = function() return ns.hub and ns.hub.visible end,
  pulse = function(kind)
    if ns.Launcher and ns.Launcher.PulseOnce then ns.Launcher.PulseOnce(kind) end
  end,
  sound = function()
    local pk, sk = rawget(_G, "PlaySound"), rawget(_G, "SOUNDKIT")
    if pk and sk and sk.TELL_MESSAGE then pcall(pk, sk.TELL_MESSAGE) end
  end,
  onChange = function(badge, glow)
    if ns.Bus then ns.Bus:Fire("TCUI_CUE_CHANGED", badge, glow) end
  end,
})

function Hub.RefreshNow()
  local s = Hub.Evaluate()
  local old = ns.hub
  ns.hub = s
  if not old or old.visible ~= s.visible or old.status ~= s.status or old.tradeIndex ~= s.tradeIndex
     or old.mapID ~= s.mapID or old.inCity ~= s.inCity then
    if ns.Bus then ns.Bus:Fire("TCUI_HUB_STATE", s) end
  end
  return s
end

local gen = 0
local function trailing(delay)
  local timer = rawget(_G, "C_Timer")
  if not (timer and timer.After) then return Hub.RefreshNow() end
  gen = gen + 1
  local mine = gen
  timer.After(delay, function()
    if mine == gen then Hub.RefreshNow() end
  end)
end

-- Debounced (0.5 s trailing)
function Hub.Refresh() trailing(DEBOUNCE) end

local coalescePending = false
local function scheduleRecount()
  local timer = rawget(_G, "C_Timer")
  if not (timer and timer.After) then Hub.Cue:Recount() return end
  if coalescePending then return end
  coalescePending = true
  timer.After(DEBOUNCE, function()
    coalescePending = false
    Hub.Cue:Recount()
  end)
end

local EVENTS = {
  "PLAYER_LOGIN", "PLAYER_ENTERING_WORLD", "ZONE_CHANGED_NEW_AREA", "ZONE_CHANGED", "ZONE_CHANGED_INDOORS",
  "CHANNEL_UI_UPDATE", "CHAT_MSG_CHANNEL_NOTICE",
}

-- CHAT_MSG_CHANNEL_NOTICE args: text, playerName, language, channelName, _, _, zoneChannelID, channelIndex, baseName ...
-- Only NeverSecret args are inspected; `text` is NEVER read.
local function onEvent(_, event, ...)
  if event == "CHAT_MSG_CHANNEL_NOTICE" then
    local zoneChannelID, baseName = select(7, ...), select(9, ...)
    if not (ns.Channel and ns.Channel.IsTrade and ns.Channel.IsTrade(zoneChannelID, baseName)) then return end
  end
  Hub.Refresh()
  if event == "PLAYER_ENTERING_WORLD" then
    local timer = rawget(_G, "C_Timer")
    if timer and timer.After then timer.After(PEW_TRAILING, function() Hub.Refresh() end) end
  end
end
Hub.OnEvent = onEvent

if rawget(_G, "CreateFrame") then
  local frame = CreateFrame("Frame")
  for i = 1, #EVENTS do pcall(frame.RegisterEvent, frame, EVENTS[i]) end
  frame:SetScript("OnEvent", onEvent)
  Hub.frame = frame
end

ns.Bus:Register("TCUI_LISTINGS_CHANGED", Hub, scheduleRecount)
ns.Bus:Register("TCUI_AD_STATE", Hub, function(state) Hub.Cue:OnAdState(state) end)
ns.Bus:Register("TCUI_WINDOW_SHOWN", Hub, function() Hub.Cue:OnWindow(true) end)
ns.Bus:Register("TCUI_WINDOW_HIDDEN", Hub, function()
  Hub.Cue:OnWindow(false)
  Hub.Cue:Recount()
end)
ns.Bus:Register("TCUI_SETTINGS_CHANGED", Hub, function(path)
  if path == "*" or (type(path) == "string" and path:find("^launcher")) then Hub.Cue:Changed() end
end)
ns.Bus:Register("TCUI_PLAYER_LOGIN", Hub, function() Hub.RefreshNow() end)

----------------------------------------------------------------------
-- Dev-only probe for /tcui debug hub (Gate 2 spike S-10). Never throws.
----------------------------------------------------------------------
function Hub.DebugInfo()
  local api = liveApi()
  local info = { chain = {} }
  info.tradeIndex = api.TradeIndex()
  local okM, id = false, nil
  if api.GetBestMapForUnit then okM, id = pcall(api.GetBestMapForUnit, "player") end
  info.mapID = okM and id or nil
  info.hasIsCityMap = type(api.IsCityMap) == "function"
  local cur = info.mapID
  for step = 1, Hub.CITY_MAP_DEPTH do
    if type(cur) ~= "number" or cur == 0 or ns.IsSecret(cur) then break end
    local entry = { step = step, id = cur }
    if info.hasIsCityMap then
      local ok, v = pcall(api.IsCityMap, cur)
      entry.isCity = ok and v or ("error")
    end
    local okI, mi
    if api.GetMapInfo then okI, mi = pcall(api.GetMapInfo, cur) end
    if okI and type(mi) == "table" then
      entry.name, entry.mapType, entry.parent = mi.name, mi.mapType, mi.parentMapID
    end
    info.chain[#info.chain + 1] = entry
    if not entry.parent or (type(entry.mapType) == "number" and entry.mapType <= api.ContinentType) then break end
    cur = entry.parent
  end
  local rest = rawget(_G, "IsResting")
  if rest then local ok, v = pcall(rest); info.isResting = ok and v or nil end
  info.hasVoiceToggle = rawget(_G, "ChatFrameToggleVoiceDeafenButton") ~= nil
    or rawget(_G, "ChatFrameToggleVoiceMuteButton") ~= nil
  info.hasEnumerateServerChannels = rawget(_G, "EnumerateServerChannels") ~= nil
  info.state = ns.hub
  return info
end
