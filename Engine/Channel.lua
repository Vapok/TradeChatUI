-- Engine/Channel.lua: Trade channel resolution, availability and send guardrails (AD-01 §5.4).
-- Every WoW call is probed and pcall-wrapped so the file loads and runs headlessly.
-- Events are handled on a PRIVATE frame (ns.events is single-slot per event; other modules may need the same ones).
local addonName, ns = ...

local Channel = {}
ns.Channel = Channel

-- Spike S-1 logs the real zoneChannelID. If it is not 2, change this constant; no other code changes.
local TRADE_ZONE_CHANNEL_ID = 2
local DEFAULT_TRADE_BASE_NAMES = { "trade" }
local DEBOUNCE = 0.5
Channel.TRADE_ZONE_CHANNEL_ID = TRADE_ZONE_CHANNEL_ID

local REASONS = {
  NO_TRADE = "Not in Trade \226\128\148 enter a capital city",
  LOCKDOWN = "Chat is locked down right now",
  COMBAT = "You are in combat",
  DEAD = "You are dead",
}
Channel.REASONS = REASONS

local function isPlainString(v)
  return type(v) == "string" and not (ns.IsSecret and ns.IsSecret(v))
end

local function baseNames()
  local kw = ns.Keywords and ns.Keywords.TRADE_BASE_NAMES
  return type(kw) == "table" and kw or DEFAULT_TRADE_BASE_NAMES
end

-- True when the channel is the Trade (City) channel. Uses NeverSecret args only.
function Channel.IsTrade(zoneChannelID, baseName)
  if type(zoneChannelID) == "number" and not (ns.IsSecret and ns.IsSecret(zoneChannelID))
     and zoneChannelID == TRADE_ZONE_CHANNEL_ID then
    return true
  end
  if isPlainString(baseName) then
    local lower = baseName:lower()
    local names = baseNames()
    for i = 1, #names do
      if lower:sub(1, #names[i]) == names[i] then return true end
    end
  end
  return false
end

----------------------------------------------------------------------
-- Availability
----------------------------------------------------------------------
local cached = { index = nil, name = nil }   -- last resolved Trade channel
local lastGuard                               -- last guardrail reason (nil = can send)
local lastFiredKey

-- "Trade - City" -> "Trade"
local function baseOf(fullName)
  if not isPlainString(fullName) then return nil end
  return (fullName:match("^(.-)%s+%-") or fullName)
end

local function infoFor(name)
  local ci = rawget(_G, "C_ChatInfo")
  if not (ci and ci.GetChannelInfoFromIdentifier) then return nil end
  local ok, info = pcall(ci.GetChannelInfoFromIdentifier, name)
  if ok and type(info) == "table" then return info end
  return nil
end

-- Returns tradeIndex|nil, reasonKey|nil ("NO_TRADE" when unavailable), channelName|nil.
function Channel.State()
  local getName = rawget(_G, "GetChannelName")
  if not getName then return nil, "NO_TRADE", nil end
  local max = rawget(_G, "MAX_WOW_CHAT_CHANNELS") or 20
  for i = 1, max do
    local ok, id, name = pcall(getName, i)
    if ok and type(id) == "number" and id > 0 and isPlainString(name) and name ~= "" then
      local info = infoFor(name)
      local zoneID = info and info.zoneChannelID
      local base = baseOf(name)
      if Channel.IsTrade(zoneID, base) then return id, nil, name end
    end
  end
  return nil, "NO_TRADE", nil
end

-- Capture noticed a Trade line on this index: re-resolve if our cache disagrees.
function Channel.Learn(channelIndex)
  if type(channelIndex) ~= "number" or (ns.IsSecret and ns.IsSecret(channelIndex)) then return end
  if cached.index ~= channelIndex then Channel.Schedule() end
end

----------------------------------------------------------------------
-- Guardrails (shared by 004 BR-5 and 006 BR-7). Order: LOCKDOWN, NO_TRADE, COMBAT, DEAD.
----------------------------------------------------------------------
local function call(fn, ...)
  if type(fn) ~= "function" then return nil end
  local ok, r = pcall(fn, ...)
  if ok then return r end
  return nil
end

function Channel.InLockdown()
  local ci = rawget(_G, "C_ChatInfo")
  return ci and call(ci.InChatMessagingLockdown) and true or false
end

function Channel.InCombat()
  if call(rawget(_G, "InCombatLockdown")) then return true end
  local uac = rawget(_G, "UnitAffectingCombat")
  return uac and call(uac, "player") and true or false
end

function Channel.IsAlive()
  return not call(rawget(_G, "UnitIsDeadOrGhost"), "player")
end

function Channel.InTrade()
  return (Channel.State()) ~= nil
end

function Channel.NotInCombat() return not Channel.InCombat() end
function Channel.NotLocked() return not Channel.InLockdown() end

-- opts.index: precomputed trade index (skips the scan). Returns ok, reasonKey.
function Channel.CanSend(opts)
  if Channel.InLockdown() then return false, "LOCKDOWN" end
  local idx = opts and opts.index
  if idx == nil then idx = (Channel.State()) end
  if not idx then return false, "NO_TRADE" end
  if Channel.InCombat() then return false, "COMBAT" end
  if not Channel.IsAlive() then return false, "DEAD" end
  return true, nil
end

function Channel.ReasonText(key) return REASONS[key] or key end

----------------------------------------------------------------------
-- Re-resolve + TCUI_CHANNEL_STATE (fires only when something changed)
----------------------------------------------------------------------
function Channel.Refresh()
  local idx, reason, name = Channel.State()
  cached.index, cached.name = idx, name
  local _, guard = Channel.CanSend({ index = idx or false })   -- false = known-absent, skips a rescan
  lastGuard = guard
  local key = tostring(idx) .. "|" .. tostring(reason) .. "|" .. tostring(name) .. "|" .. tostring(guard)
  if key ~= lastFiredKey then
    lastFiredKey = key
    ns.Bus:Fire("TCUI_CHANNEL_STATE", idx, reason, name, guard)
  end
  return idx, reason, name
end

function Channel.Cached() return cached.index, cached.name end

local pending = false
function Channel.Schedule()
  if pending then return end
  local timer = rawget(_G, "C_Timer")
  if not (timer and timer.After) then return Channel.Refresh() end
  pending = true
  timer.After(DEBOUNCE, function()
    pending = false
    Channel.Refresh()
  end)
end

local frame
local EVENTS = {
  "PLAYER_ENTERING_WORLD", "ZONE_CHANGED_NEW_AREA", "CHANNEL_UI_UPDATE", "CHAT_MSG_CHANNEL_NOTICE",
  "PLAYER_REGEN_DISABLED", "PLAYER_REGEN_ENABLED", "PLAYER_DEAD", "PLAYER_ALIVE", "PLAYER_UNGHOST",
}
if rawget(_G, "CreateFrame") then
  frame = CreateFrame("Frame")
  for i = 1, #EVENTS do pcall(frame.RegisterEvent, frame, EVENTS[i]) end
  frame:SetScript("OnEvent", function() Channel.Schedule() end)
  Channel.frame = frame
end
