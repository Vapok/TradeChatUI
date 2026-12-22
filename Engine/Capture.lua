-- Engine/Capture.lua: Trade-channel capture on a PRIVATE event frame + pure native-chat suppression (AD-01 §5.4).
-- R1: text / playerName / guid may be secret in chat-messaging lockdown -> drop the line, count it, never store it.
-- R5: the suppression filter is pure (returns true/false only) and is never used for capture.
local addonName, ns = ...

local Capture = {}
ns.Capture = Capture

local Channel, Names, Parser = ns.Channel, ns.Names, ns.Parser

-- seen: Trade lines accepted. chatter: non-own lines classified CHATTER. dropped: non-own CHATTER lines kept out of the
-- Store (still in RawBuffer). locked: lines dropped because a value was secret. tradeSinceLastOwnPost: non-own Trade
-- lines seen since our last own post (advertiser "buried" metric).
local stats = { seen = 0, chatter = 0, dropped = 0, locked = 0, tradeSinceLastOwnPost = 0 }
Capture.stats = stats

function Capture.ResetStats()
  for k in pairs(stats) do stats[k] = 0 end
end

-- Hook points wired by later tickets (nil = inert).
local scorer        -- fn(listing): TCUI-003 relevance (falls back to ns.Relevance.ScoreInto)
-- fn(text, lineID, line): TCUI-006 send echo-confirmation. Defaults to Sender.OnOwnEcho (resolved lazily so any
-- load order and headless tests work). SetEchoHandler(nil) restores the default.
local function defaultEcho(...)
  local s = ns.Sender
  if s and s.OnOwnEcho then return s.OnOwnEcho(...) end
end
local echoHandler = defaultEcho
function Capture.SetScorer(fn) scorer = type(fn) == "function" and fn or nil end
function Capture.SetEchoHandler(fn) echoHandler = type(fn) == "function" and fn or defaultEcho end

----------------------------------------------------------------------
-- Helpers
----------------------------------------------------------------------
local function ownKey()
  local unitName = rawget(_G, "UnitName")
  if not unitName then return "" end
  local ok, a, b = pcall(unitName, "player")
  if not ok then return "" end
  return Names.Key(Names.FromUnit(a, b))
end

-- guid first (both non-secret), else normalized-name match.
function Capture.IsOwn(guid, sender)
  local unitGUID = rawget(_G, "UnitGUID")
  if unitGUID and type(guid) == "string" and not ns.IsSecret(guid) then
    local ok, mine = pcall(unitGUID, "player")
    if ok and type(mine) == "string" and not ns.IsSecret(mine) and mine == guid then return true end
  end
  local key = Names.Key(sender)
  return key ~= "" and key == ownKey()
end

-- englishClass or nil (R10). Missing / secret / error -> nil (UI falls back to textMuted).
function Capture.ClassOf(guid)
  local info = rawget(_G, "GetPlayerInfoByGUID")
  if not info or type(guid) ~= "string" then return nil end
  local ok, _, englishClass = pcall(info, guid)
  if ok and type(englishClass) == "string" and not ns.IsSecret(englishClass) and englishClass ~= "" then
    return englishClass
  end
  return nil
end

----------------------------------------------------------------------
-- Event handler (args are the CHAT_MSG_CHANNEL payload)
----------------------------------------------------------------------
function Capture.OnChatMsgChannel(text, playerName, _, _, _, _, zoneChannelID, channelIndex, channelBaseName, _, lineID, guid)
  if not Channel.IsTrade(zoneChannelID, channelBaseName) then return end   -- NeverSecret args only
  Channel.Learn(channelIndex)
  if ns.AnySecret(text, playerName, guid) then
    stats.locked = stats.locked + 1
    return
  end
  if type(text) ~= "string" then return end

  local sender = Names.Normalize(playerName)
  local own = Capture.IsOwn(guid, sender)
  local parsed = Parser.Classify(text)
  local chatter = parsed.primary == "CHATTER"
  local class = Capture.ClassOf(guid)

  local line = {
    lineID = lineID, t = ns.Now(), sender = sender, senderKey = Names.Key(sender),
    guid = guid, class = class, text = text,
    isTrade = own or (not chatter) or parsed.hasLink or false,   -- own posts are never tagged chatter
    primary = parsed.primary, own = own,
  }
  ns.RawBuffer.Push(line)

  stats.seen = stats.seen + 1
  if chatter and not own then stats.chatter = stats.chatter + 1 end
  if own then
    stats.tradeSinceLastOwnPost = 0
    if echoHandler then ns.SafeCall(echoHandler, text, lineID, line) end
  else
    stats.tradeSinceLastOwnPost = stats.tradeSinceLastOwnPost + 1
    if chatter then
      stats.dropped = stats.dropped + 1
    else
      local listing = ns.Store.Upsert(parsed, { sender = sender, guid = guid, class = class, text = text })
      local score = scorer or (ns.Relevance and ns.Relevance.ScoreInto)
      if listing and score then ns.SafeCall(score, listing) end
    end
  end
  ns.Bus:Fire("TCUI_CHAT_LINE", line)
end

----------------------------------------------------------------------
-- Private event frame
----------------------------------------------------------------------
local frame
if rawget(_G, "CreateFrame") then
  frame = CreateFrame("Frame")
  frame:RegisterEvent("CHAT_MSG_CHANNEL")
  frame:SetScript("OnEvent", function(_, event, ...)
    if event == "CHAT_MSG_CHANNEL" then ns.SafeCall(Capture.OnChatMsgChannel, ...) end
  end)
  Capture.frame = frame
end

----------------------------------------------------------------------
-- Pure native-chat suppression. One stable function reference; OFF => removed => zero footprint.
-- Filters are called as fn(chatFrame, event, ...eventArgs): zoneChannelID = arg 7, channelBaseName = arg 9.
----------------------------------------------------------------------
local function suppressFilter(_, _, ...)
  return Channel.IsTrade((select(7, ...)), (select(9, ...)))
end
Capture.SuppressFilter = suppressFilter

local suppressing = false
local function filterAPI()
  local util = rawget(_G, "ChatFrameUtil")
  local add = (util and util.AddMessageEventFilter) or rawget(_G, "ChatFrame_AddMessageEventFilter")
  local remove = (util and util.RemoveMessageEventFilter) or rawget(_G, "ChatFrame_RemoveMessageEventFilter")
  return add, remove
end

function Capture.SetSuppression(on)
  on = on and true or false
  if on == suppressing then return suppressing end
  local add, remove = filterAPI()
  if on then
    if add then pcall(add, "CHAT_MSG_CHANNEL", suppressFilter); suppressing = true end
  else
    if remove then pcall(remove, "CHAT_MSG_CHANNEL", suppressFilter) end
    suppressing = false
  end
  return suppressing
end

function Capture.IsSuppressing() return suppressing end

local function applySetting()
  local g = ns.G and ns.G()
  Capture.SetSuppression(g and g.suppressNativeTrade)
end

ns.Bus:Register("TCUI_PLAYER_LOGIN", Capture, applySetting)
ns.Bus:Register("TCUI_SETTINGS_CHANGED", Capture, function(path)
  if path == "suppressNativeTrade" or path == "*" then applySetting() end
end)
