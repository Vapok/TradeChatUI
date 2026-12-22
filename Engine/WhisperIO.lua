-- Engine/WhisperIO.lua: TCUI-023 whisper capture, tag hints, direct send and invite (AD-09 3.2, 3.3, 3.5-3.7,
-- Addendum A; AD-12 3).
-- Thin adapter between the client and the pure model in Engine/Whispers.lua. It listens on a PRIVATE event frame and
-- never filters, hides or edits native chat lines.
-- Memory only: nothing about a whisper is saved. The one setting read is whisperExpireMinutes (account-wide).
-- TCUI_WHISPERS_CHANGED(kind, key) never carries message content.
--   kind = "in" | "out" (a message), "opened", "context" (tag or listing), "evicted" (thread cap),
--          "expired" (city-exit expiry)
-- TCUI_WHISPER_SEND_RESULT(key, ok, reason, msg, text) reports the outcome of a dispatched send. It is the only
-- event here that carries message text. Nothing is ever sent again automatically.
-- The expiry adapter drives the model from one C_Timer, also while the window is closed. No OnUpdate.
local addonName, ns = ...

local WhisperIO = {}
ns.WhisperIO = WhisperIO

local Names = ns.Names

WhisperIO.LISTING_SECONDS = 30 * 60
WhisperIO.LISTING_CAP = 200
WhisperIO.AD_SECONDS = 10 * 60
WhisperIO.MIN_WAKE = 0.1 -- floor for the expiry timer, so overdue work never spins

-- locked: events dropped because a value was secret. gm: GM whispers left to the native window.
local stats = { locked = 0, gm = 0 }
WhisperIO.stats = stats

----------------------------------------------------------------------
-- Model and view
----------------------------------------------------------------------
local model
function WhisperIO.Model()
  if not model then
    local g = ns.G and ns.G()
    local minutes = g and tonumber(g.whisperExpireMinutes)
    model = ns.Whispers.New({ expireSeconds = minutes and minutes * 60 or nil })
  end
  return model
end

local viewProvider -- fn() -> selectedKey|nil, inView (window shown on Whispers, scrollback at the end)
function WhisperIO.SetViewProvider(fn)
  viewProvider = type(fn) == "function" and fn or nil
end

local function view()
  if not viewProvider then return nil, false end
  local ok, key, inView = ns.SafeCall(viewProvider)
  if not ok then return nil, false end
  return key, inView and true or false
end

local function changed(kind, key)
  ns.Bus:Fire("TCUI_WHISPERS_CHANGED", kind, key)
end

----------------------------------------------------------------------
-- City-exit expiry: the model computes, this side holds the single timer (A.4)
----------------------------------------------------------------------
local wakeTimer
local sync

local function arm()
  if wakeTimer then
    wakeTimer:Cancel()
    wakeTimer = nil
  end
  local timer = rawget(_G, "C_Timer")
  if not (timer and timer.NewTimer) then return end
  local now = ns.Clock()
  local wake = WhisperIO.Model():NextWake(now)
  if not wake then return end
  wakeTimer = timer.NewTimer(math.max(wake - now, WhisperIO.MIN_WAKE), function()
    wakeTimer = nil
    ns.SafeCall(sync)
  end)
end

-- Live presence, because the cached Hub state can lag. nil = unknown.
local function inCity()
  local hub = ns.Hub
  if hub and hub.Evaluate then
    local ok, state = ns.SafeCall(hub.Evaluate)
    if ok and type(state) == "table" then return state.visible and true or false end
  end
  if ns.hub then return ns.hub.visible and true or false end
  return nil
end

local function expired(keys)
  for i = 1, #keys do changed("expired", keys[i]) end
end

-- Brings the model up to date, releases what it purged, then re-arms. Both model calls can purge.
function sync()
  local m = WhisperIO.Model()
  local now = ns.Clock()
  local present = inCity()
  if present ~= nil then expired(m:SetPresence(present, now)) end
  expired(m:Tick(now))
  arm()
end

-- Applies the caps, never evicting the selected thread or the one just touched.
local function prune(now, key)
  local protect = { [key] = true }
  local selected = view()
  if selected then protect[selected] = true end
  local evicted = WhisperIO.Model():Prune(now, protect)
  for i = 1, #evicted do changed("evicted", evicted[i]) end
end

----------------------------------------------------------------------
-- Tag hints (never affect capture, order or visibility)
----------------------------------------------------------------------
local recent, recentCount = {}, 0 -- senderKey -> { ctx, seenAt }: public Trade listings, session only
local lastAdAt                    -- monotonic time of our last ad post

local function contextOf(listing)
  local store = ns.Store
  return {
    category = store and store.CategoryOf and store.CategoryOf(listing) or nil,
    text = listing.text,
    at = listing.lastSeen,
    expiresAt = listing.expiresAt, -- monotonic, copied as is
  }
end

local function remember(key, ctx, now)
  if not recent[key] then
    recentCount = recentCount + 1
  end
  recent[key] = { ctx = ctx, seenAt = now }
  while recentCount > WhisperIO.LISTING_CAP do
    local oldestKey, oldestAt
    for k, e in pairs(recent) do
      if k ~= key and (not oldestAt or e.seenAt < oldestAt) then oldestKey, oldestAt = k, e.seenAt end
    end
    recent[oldestKey] = nil
    recentCount = recentCount - 1
  end
end

-- The sender's live Store listing, else the last one seen within LISTING_SECONDS.
local function listingContext(key, now)
  local store = ns.Store
  if store and store.Iterate then
    local live = store.Iterate(function(l) return l.senderKey == key end)[1]
    if live then return contextOf(live) end
  end
  local e = recent[key]
  if e and now - e.seenAt <= WhisperIO.LISTING_SECONDS then return e.ctx end
  return nil
end

-- Returns true when the thread's tag or listing changed.
local function applyListing(key, ctx, now)
  if not ctx then return false end
  local m = WhisperIO.Model()
  local newContext = m:SetContext(key, ctx, false, now)
  local newTag = m:SetTag(key, "FEED")
  return newContext or newTag
end

local function onListings(kind, listing)
  if (kind ~= "add" and kind ~= "refresh") or type(listing) ~= "table" then return end
  local key = listing.senderKey
  if type(key) ~= "string" or key == "" then return end
  local now = ns.Clock()
  local ctx = contextOf(listing)
  remember(key, ctx, now)
  if model and model:Get(key) then
    local before = model:Get(key)
    local oldTag, oldText = before.tag, before.ctx and before.ctx.text
    applyListing(key, ctx, now)
    -- A repeat of the same listing only moves its times; that is not worth a redraw.
    if before.tag ~= oldTag or (before.ctx and before.ctx.text) ~= oldText then changed("context", key) end
  end
end

local function onAdState(state)
  if state == "POSTED" then lastAdAt = ns.Clock() end
end

----------------------------------------------------------------------
-- Threads
----------------------------------------------------------------------
-- Opens a thread from a click. opts = { class, guid, listing }; a listing (Feed row) is pinned and tags FEED.
-- Returns thread|nil, isNew.
function WhisperIO.Open(name, opts)
  opts = opts or {}
  local now = ns.Clock()
  local m = WhisperIO.Model()
  local thread, isNew = m:Open(name, {
    class = opts.class, guid = opts.guid, now = now,
    ctx = opts.listing and contextOf(opts.listing) or nil,
  })
  if not thread then return nil, false end
  if not opts.listing then applyListing(thread.key, listingContext(thread.key, now), now) end
  prune(now, thread.key)
  changed("opened", thread.key)
  arm()
  return thread, isNew
end

----------------------------------------------------------------------
-- Direct send (AD-09 3.6). Its own pending list and history; the Trade sender is never touched.
----------------------------------------------------------------------
-- `msg` for each reason; %s is the player's name. EMPTY and TOO_LONG use the Sender.Validate wording.
local SEND_REASONS = {
  NO_TARGET = "No player to whisper",
  TOO_MANY_BYTES = "Message has too much link data to send",
  RESTRICTED = "Not delivered: chat is restricted right now.",
  BLOCKED = "Not delivered: the game blocked this message.",
  ERROR = "Not delivered: the chat send failed.",
  OFFLINE = "Not delivered: %s is offline.",
  IGNORED = "Not delivered: %s is ignoring you.",
  TIMEOUT = "Not confirmed: %s may not have received this.",
}
WhisperIO.SEND_REASONS = SEND_REASONS

local function reasonText(reason, name)
  local fmt = SEND_REASONS[reason]
  if not fmt then return ns.Sender.ReasonText(reason) end
  return (fmt:gsub("%%s", function() return name or "" end))
end

-- Reports one dispatched send. The entry has already left the pending list.
local function finish(entry, ok, reason)
  entry.done, entry.ok, entry.reason = true, ok, reason
  entry.msg = not ok and reasonText(reason, entry.name) or nil
  ns.Bus:Fire("TCUI_WHISPER_SEND_RESULT", entry.key, ok, reason, entry.msg, entry.text)
end

local function fail(key, reason)
  local entry = WhisperIO.Model().pending:Fail(key) -- the oldest send to this player
  if entry then finish(entry, false, reason) end
end

-- Removes exactly this entry. False when it is no longer pending.
local function withdraw(entry)
  local list = WhisperIO.Model().pending.list
  for i = 1, #list do
    if list[i] == entry then
      table.remove(list, i)
      return true
    end
  end
  return false
end

-- Times out every send that has waited PENDING_SECONDS (the timer callback; callable with a fake clock).
function WhisperIO.CheckPending(now)
  local due = WhisperIO.Model().pending:Expire(now or ns.Clock())
  for i = 1, #due do finish(due[i], false, "TIMEOUT") end
end

local function armTimeout(entry)
  local timer = rawget(_G, "C_Timer")
  if not (timer and timer.After) then return end
  timer.After(ns.Whispers.PENDING_SECONDS, function()
    if entry.done then return end
    -- The margin covers an early frame and float rounding of (at + 5) - at.
    ns.SafeCall(WhisperIO.CheckPending, math.max(ns.Clock(), entry.at + ns.Whispers.PENDING_SECONDS + 0.001))
  end)
end

local sending -- the entry whose SendChatMessage call is on the stack

-- Call ONLY from Enter or the Send click, never from a timer or event.
-- Returns true, "PENDING" (dispatched; the result follows on the Bus) or false, reason, msg. A false return made
-- before dispatch (EMPTY, TOO_LONG, NO_TARGET, TOO_MANY_BYTES, RESTRICTED) fires no result event; one decided by
-- the call itself (BLOCKED, ERROR, or a failure signal raised inside it) has also fired it.
-- Nothing is added to the thread here: the CHAT_MSG_WHISPER_INFORM echo does that, so there is one copy.
-- AD-12 5: up to SendChatMessage this only reads and updates the model - no Bus event, print or widget call.
function WhisperIO.Send(name, text)
  local ok, reason, t = ns.Sender.Validate(text)
  if not ok then return false, reason, reasonText(reason) end
  local key = Names.Key(name)
  if key == "" then return false, "NO_TARGET", reasonText("NO_TARGET") end
  if not ns.Util.FitsChatBytes(t) then return false, "TOO_MANY_BYTES", reasonText("TOO_MANY_BYTES") end
  if ns.Channel.InLockdown() then return false, "RESTRICTED", reasonText("RESTRICTED") end

  local m = WhisperIO.Model()
  local now = ns.Clock()
  -- A reply from our tab always has its thread, also outside a city, so the echo has somewhere to go.
  local thread, isNew = m:Open(name, { now = now })
  local target = Names.ToServer(thread.name)

  -- Armed BEFORE the call: ADDON_ACTION_* and possibly the echo are raised inside SendChatMessage.
  local entry = m.pending:Add(key, ns.Sender.MatchKey(t), t, now)
  entry.name, entry.inCall = thread.name, true
  sending = entry
  local ci = rawget(_G, "C_ChatInfo")
  local sent = pcall(function() ci.SendChatMessage(t, "WHISPER", nil, target) end)
  sending, entry.inCall = nil, false

  local failure = (entry.blocked and "BLOCKED") or (not sent and "ERROR") or nil
  if entry.done then -- an echo or a failure signal resolved it during the call
    failure = not entry.ok and entry.reason or nil
  elseif failure then
    if withdraw(entry) then finish(entry, false, failure) end
  else
    armTimeout(entry)
  end
  if failure ~= "BLOCKED" and failure ~= "ERROR" then m:AddSent(key, t) end
  if isNew then
    applyListing(key, listingContext(key, now), now)
    prune(now, key)
    changed("opened", key)
  end
  arm()
  if failure then return false, failure, entry.msg end
  return true, "PENDING"
end

-- Records only, so no UI code runs inside SendChatMessage; blocks outside our call are ignored (AD-12 6.1).
local function onBlocked(addon, func)
  if not sending then return end
  WhisperIO.lastBlock = { addon = addon, func = func }
  sending.blocked = true
end

-- The echo carries the recipient and the text we sent.
local function confirm(text, playerName)
  if type(text) ~= "string" or type(playerName) ~= "string" then return end
  local entry = WhisperIO.Model().pending:Confirm(Names.Key(playerName), ns.Sender.MatchKey(text))
  if entry then finish(entry, true) end
end

-- The system line says "First Last" or "First-Last". Without the global string the 5 s rule applies.
function WhisperIO.OnSystem(text)
  if ns.AnySecret(text) then stats.locked = stats.locked + 1 return end
  local fmt = rawget(_G, "ERR_CHAT_PLAYER_NOT_FOUND_S")
  if type(fmt) ~= "string" or type(text) ~= "string" then return end
  local line = text:lower()
  local list = WhisperIO.Model().pending.list
  for i = 1, #list do
    local name = list[i].name
    local ok1, spaced = pcall(string.format, fmt, name)
    local ok2, dashed = pcall(string.format, fmt, Names.ToServer(name))
    if (ok1 and line == spaced:lower()) or (ok2 and line == dashed:lower()) then
      return fail(list[i].key, "OFFLINE")
    end
  end
end

function WhisperIO.OnIgnored(text, playerName)
  if ns.AnySecret(text, playerName) then stats.locked = stats.locked + 1 return end
  if type(playerName) == "string" then fail(Names.Key(playerName), "IGNORED") end
end

-- A restriction notice that names nobody belongs to the oldest waiting send.
function WhisperIO.OnRestricted(text, playerName)
  if ns.AnySecret(text, playerName) then stats.locked = stats.locked + 1 return end
  local key = type(playerName) == "string" and Names.Key(playerName) or ""
  if key == "" then
    local oldest = WhisperIO.Model().pending.list[1]
    key = oldest and oldest.key or ""
  end
  fail(key, "RESTRICTED")
end

----------------------------------------------------------------------
-- Invite (AD-09 3.7). "CHATBOX" until probe H-0 shows a direct invite is allowed; no runtime fallback.
-- Never ConfirmInviteUnit and never a secure button.
----------------------------------------------------------------------
WhisperIO.INVITE_ROUTE = "CHATBOX"

local function inGroup(key)
  local unitName = rawget(_G, "UnitName")
  if not unitName then return false end
  for prefix, count in pairs({ party = 4, raid = 40 }) do
    for i = 1, count do
      local ok, first, last = pcall(unitName, prefix .. i)
      if ok and Names.Key(Names.FromUnit(first, last)) == key then return true end
    end
  end
  return false
end

-- Returns true, or false and "NO_TARGET" | "SELF" | "GROUPED" | "NOT_ALLOWED" (for the button tooltip).
function WhisperIO.CanInvite(name)
  local key = Names.Key(name)
  if key == "" then return false, "NO_TARGET" end
  local unitName = rawget(_G, "UnitName")
  if unitName and Names.Key(Names.FromUnit(unitName("player"))) == key then return false, "SELF" end
  if inGroup(key) then return false, "GROUPED" end
  local party = rawget(_G, "C_PartyInfo")
  if party and party.CanInvite then
    local ok, allowed = pcall(party.CanInvite)
    if ok and allowed == false then return false, "NOT_ALLOWED" end
  end
  return true
end

-- Call synchronously from OnClick. Returns true, route or false, reason.
function WhisperIO.Invite(name)
  local can, why = WhisperIO.CanInvite(name)
  if not can then return false, why end
  local route, target = WhisperIO.INVITE_ROUTE, Names.ToServer(name)
  local ok
  if route == "DIRECT" then
    ok = pcall(function() C_PartyInfo.InviteUnit(target) end)
  else
    ok = pcall(function() ChatFrameUtil.OpenChat("/invite " .. target) end)
  end
  if not ok then return false, "ERROR" end
  return true, route
end

----------------------------------------------------------------------
-- Whisper events (18-argument payload; `playerName` is the recipient for _INFORM)
----------------------------------------------------------------------
local function capture(dir, text, playerName, specialFlags, guid)
  if specialFlags == "GM" then
    stats.gm = stats.gm + 1
    return
  end
  if type(text) ~= "string" or type(playerName) ~= "string" then return end

  local m = WhisperIO.Model()
  local now = ns.Clock()
  local key = Names.Key(playerName)
  local selected, inView = view()
  local classOf = ns.Capture and ns.Capture.ClassOf
  local thread, isNew = m:Record({
    name = playerName, guid = guid, class = classOf and classOf(guid) or nil,
    dir = dir, text = text, now = now, epoch = ns.Now(),
    canCreate = (ns.hub and ns.hub.visible) and true or false, -- new threads start in a city / Trade joined
    inView = inView and selected == key,
  })
  if not thread then return end

  if not applyListing(key, listingContext(key, now), now)
      and dir == "in" and isNew and lastAdAt and now - lastAdAt <= WhisperIO.AD_SECONDS then
    m:SetTag(key, "TRADE") -- never replaces FEED
  end
  prune(now, key)
  changed(dir, key)
  arm()
end

-- The secret guard is the FIRST statement: nothing may compare, join, index or log these values before it.
function WhisperIO.OnWhisper(text, playerName, _, _, _, specialFlags, _, _, _, _, _, guid)
  if ns.AnySecret(text, playerName, guid) then stats.locked = stats.locked + 1 return end
  capture("in", text, playerName, specialFlags, guid)
end

function WhisperIO.OnWhisperInform(text, playerName, _, _, _, specialFlags, _, _, _, _, _, guid)
  if ns.AnySecret(text, playerName, guid) then stats.locked = stats.locked + 1 return end
  capture("out", text, playerName, specialFlags, guid)
  confirm(text, playerName)
end

----------------------------------------------------------------------
-- Expiry triggers
----------------------------------------------------------------------
function WhisperIO.OnLeavingWorld()
  WhisperIO.Model():Suspend(ns.Clock())
  arm() -- suspended: cancels the timer
end

-- Presence is not read here: the model ignores it during the load grace, and the timer wakes when that ends.
function WhisperIO.OnEnteringWorld()
  WhisperIO.Model():Resume(ns.Clock())
  arm()
end

local function onHubState() sync() end

local function onSettings(path)
  if path ~= "whisperExpireMinutes" and path ~= "*" then return end
  local g = ns.G and ns.G()
  local minutes = g and tonumber(g.whisperExpireMinutes)
  if minutes then WhisperIO.Model():SetExpireSeconds(minutes * 60) end
  sync() -- a lower value purges at once
end

----------------------------------------------------------------------
-- Private event frame. Chat events keep the secret guard as their first statement.
----------------------------------------------------------------------
local handlers = {
  CHAT_MSG_WHISPER = WhisperIO.OnWhisper,
  CHAT_MSG_WHISPER_INFORM = WhisperIO.OnWhisperInform,
  CHAT_MSG_SYSTEM = WhisperIO.OnSystem,
  CHAT_MSG_IGNORED = WhisperIO.OnIgnored,
  CHAT_MSG_RESTRICTED = WhisperIO.OnRestricted,
  ADDON_ACTION_BLOCKED = onBlocked,
  ADDON_ACTION_FORBIDDEN = onBlocked,
  PLAYER_LEAVING_WORLD = WhisperIO.OnLeavingWorld,
  PLAYER_ENTERING_WORLD = WhisperIO.OnEnteringWorld,
}

if rawget(_G, "CreateFrame") then
  local frame = CreateFrame("Frame")
  for event in pairs(handlers) do pcall(frame.RegisterEvent, frame, event) end
  frame:SetScript("OnEvent", function(_, event, ...)
    local fn = handlers[event]
    if fn then ns.SafeCall(fn, ...) end
  end)
  WhisperIO.frame = frame
end

ns.Bus:Register("TCUI_LISTINGS_CHANGED", WhisperIO, onListings)
ns.Bus:Register("TCUI_AD_STATE", WhisperIO, onAdState)
ns.Bus:Register("TCUI_HUB_STATE", WhisperIO, onHubState)
ns.Bus:Register("TCUI_SETTINGS_CHANGED", WhisperIO, onSettings)
