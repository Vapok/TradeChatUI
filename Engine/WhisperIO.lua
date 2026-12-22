-- Engine/WhisperIO.lua: TCUI-023 whisper capture and tag hints (AD-09 3.2, 3.3, 3.5, Addendum A).
-- Thin adapter between the client and the pure model in Engine/Whispers.lua. It listens on a PRIVATE event frame and
-- never filters, hides or edits native chat lines.
-- Memory only: nothing about a whisper is saved. The one setting read is whisperExpireMinutes (account-wide).
-- TCUI_WHISPERS_CHANGED(kind, key) never carries message content.
--   kind = "in" | "out" (a message), "opened", "context" (tag or listing), "evicted" (thread cap),
--          "expired" (city-exit expiry)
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
-- Private event frame. Later chunks add their events to `handlers` (same guard rule for chat events).
----------------------------------------------------------------------
local handlers = {
  CHAT_MSG_WHISPER = WhisperIO.OnWhisper,
  CHAT_MSG_WHISPER_INFORM = WhisperIO.OnWhisperInform,
  PLAYER_LEAVING_WORLD = WhisperIO.OnLeavingWorld,
  PLAYER_ENTERING_WORLD = WhisperIO.OnEnteringWorld,
}

if rawget(_G, "CreateFrame") then
  local frame = CreateFrame("Frame")
  for event in pairs(handlers) do frame:RegisterEvent(event) end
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
