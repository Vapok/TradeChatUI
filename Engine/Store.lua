-- Engine/Store.lua: PURE listing store (AD-01 §5.3). Dedup/refresh, TTL sweep, cap, dismiss, snooze.
-- Time sources are injected (opts.clock = monotonic seconds, opts.now = epoch seconds). The only WoW
-- dependency is the optional C_Timer sweep ticker, guarded. Store.New(opts) builds an isolated scratch
-- instance (self-test / headless tests); module-level functions operate on the lazily created session store.
-- NOTE: the spec field `repeat` is a Lua keyword, so the count is stored as `repeatCount`.
local addonName, ns = ...

local Store = {}
ns.Store = Store

local SEP = "\31"
local DEFAULT_CAP = 500
local SWEEP_INTERVAL = 5
local FILLER = {
  pst = true, cheap = true, pm = true, me = true, whisper = true, w = true,
  price = true, ea = true, each = true, g = true, gold = true,
}
Store.SWEEP_INTERVAL = SWEEP_INTERVAL

-- Dedup text signature: drop digits/punctuation/filler, keep first 8 tokens.
local function signature(plain)
  local s = tostring(plain or ""):gsub("%d", ""):gsub("%p", " ")
  local out = {}
  for tok in s:gmatch("%S+") do
    if not FILLER[tok] then
      out[#out + 1] = tok
      if #out >= 8 then break end
    end
  end
  return table.concat(out, " ")
end

local function itemSig(parsed)
  local ids = parsed.itemIDs
  if ids and #ids > 0 then return "i:" .. table.concat(ids, ",") end
  return "t:" .. signature(parsed.plain)
end

function Store.MakeKey(senderKey, parsed)
  return senderKey .. SEP .. parsed.primary .. SEP .. itemSig(parsed)
end

-- Pure listing helpers (AD-03 §3.4).
function Store.IsRelevant(l)
  local m = l and l.matches
  return (m and ((m.canHelp and #m.canHelp > 0) or (m.mightBuy and #m.mightBuy > 0))) and true or false
end

function Store.FirstMatch(l)
  local m = l and l.matches
  if not m then return nil end
  return (m.canHelp and m.canHelp[1]) or (m.mightBuy and m.mightBuy[1]) or nil
end

function Store.CategoryOf(l)
  if not l or not l.parsed then return nil end
  return l.parsed.category or (ns.Parser and ns.Parser.Category(l.parsed))
end

local Inst = {}
Inst.__index = Inst

-- opts: clock, now (fns), ttl (number|fn), cap, snoozes (table|fn -> senderKey -> epoch expiry),
--       fire (fn(event, ...)) bus adapter, relevance (fn(listing)) default scorer for RescoreAll.
function Store.New(opts)
  opts = opts or {}
  local self = setmetatable({}, Inst)
  self.clock = opts.clock or ns.Clock or function() return 0 end
  self.now = opts.now or ns.Now or function() return 0 end
  self.ttlSrc = opts.ttl or 300
  self.cap = opts.cap or DEFAULT_CAP
  self.snoozeSrc = opts.snoozes or {}
  self.fireFn = opts.fire
  self.scorer = opts.relevance
  self.listings = {}    -- key -> listing
  self.n = 0
  self.dismissed = {}   -- key -> true (session only)
  return self
end

function Inst:ttl()
  local t = self.ttlSrc
  if type(t) == "function" then t = t() end
  return tonumber(t) or 300
end

function Inst:snoozes()
  local s = self.snoozeSrc
  if type(s) == "function" then s = s() end
  return s or {}
end

function Inst:fire(kind, listing)
  if self.fireFn then self.fireFn("TCUI_LISTINGS_CHANGED", kind, listing) end
end

-- Recomputes listing.hidden from the snooze table; returns true if it changed.
function Inst:applyHidden(l)
  local exp = self:snoozes()[l.senderKey]
  local want = (exp and exp > self.now()) and "snooze" or nil
  if l.hidden ~= want then l.hidden = want; return true end
  return false
end

function Inst:remove(l, kind)
  if self.listings[l.key] == l then
    self.listings[l.key] = nil
    self.n = self.n - 1
    self:fire(kind or "remove", l)
  end
end

function Inst:evictOldest()
  local oldest
  for _, l in pairs(self.listings) do
    if not oldest or l.lastSeen < oldest.lastSeen
      or (l.lastSeen == oldest.lastSeen and l.firstSeen < oldest.firstSeen) then oldest = l end
  end
  if oldest then self:remove(oldest, "remove") end
end

-- meta: { sender, guid, class, text }. Returns the listing, or nil (not a listing / dismissed).
function Inst:Upsert(parsed, meta)
  if type(parsed) ~= "table" or not parsed.primary or parsed.primary == "CHATTER" then return nil end
  meta = meta or {}
  local sender = ns.Names.Normalize(meta.sender)
  local senderKey = ns.Names.Key(sender)
  local key = Store.MakeKey(senderKey, parsed)
  if self.dismissed[key] then return nil end

  local now, ttl = self.clock(), self:ttl()
  local l = self.listings[key]
  if l then
    l.lastSeen = now
    l.expiresAt = now + ttl
    l.repeatCount = l.repeatCount + 1
    l.text = meta.text or l.text
    l.parsed, l.primary, l.intents = parsed, parsed.primary, parsed.intents
    if meta.guid then l.guid = meta.guid end
    if meta.class then l.class = meta.class end
    self:applyHidden(l)
    self:fire("refresh", l)
    return l
  end

  l = {
    key = key, sender = sender, senderKey = senderKey, whisperTarget = ns.Names.ToServer(sender),
    guid = meta.guid, class = meta.class,
    primary = parsed.primary, intents = parsed.intents, parsed = parsed,
    text = meta.text or "",
    firstSeen = now, lastSeen = now, expiresAt = now + ttl, repeatCount = 1,
    matches = { canHelp = {}, mightBuy = {} },
    seen = false,
  }
  self:applyHidden(l)
  self.listings[key] = l
  self.n = self.n + 1
  while self.n > self.cap do self:evictOldest() end
  self:fire("add", l)
  return l
end

function Inst:Get(key) return self.listings[key] end
function Inst:Count() return self.n end

-- Returns an array (newest lastSeen first) of listings passing filterFn (default: all).
function Inst:Iterate(filterFn)
  local out = {}
  for _, l in pairs(self.listings) do
    if not filterFn or filterFn(l) then out[#out + 1] = l end
  end
  table.sort(out, function(a, b)
    if a.lastSeen ~= b.lastSeen then return a.lastSeen > b.lastSeen end
    if a.firstSeen ~= b.firstSeen then return a.firstSeen > b.firstSeen end
    return a.key < b.key
  end)
  return out
end

-- Removes expired listings (fires "remove" once each) and clears lapsed snoozes. Returns removed count.
function Inst:Sweep()
  local now = self.clock()
  local expired = {}
  for _, l in pairs(self.listings) do
    if l.expiresAt <= now then expired[#expired + 1] = l end
  end
  for i = 1, #expired do self:remove(expired[i], "remove") end
  local changed = false
  for _, l in pairs(self.listings) do
    if self:applyHidden(l) then changed = true end
  end
  if changed then self:fire("rescore") end
  return #expired
end

-- TTL changed: expiresAt = lastSeen + ttl for every listing (005 AC-1).
function Inst:Rebase()
  local ttl = self:ttl()
  for _, l in pairs(self.listings) do l.expiresAt = l.lastSeen + ttl end
  self:fire("rescore")
end

-- Dismiss: remove now and suppress the identical key until the message (key) changes.
function Inst:Dismiss(key)
  self.dismissed[key] = true
  local l = self.listings[key]
  if l then self:remove(l, "remove") end
end

function Inst:Snooze(senderKey, minutes)
  senderKey = ns.Names.Key(senderKey)
  if senderKey == "" then return end
  self:snoozes()[senderKey] = self.now() + (tonumber(minutes) or 30) * 60
  for _, l in pairs(self.listings) do self:applyHidden(l) end
  self:fire("rescore")
end

function Inst:Unsnooze(senderKey)
  senderKey = ns.Names.Key(senderKey)
  self:snoozes()[senderKey] = nil
  for _, l in pairs(self.listings) do self:applyHidden(l) end
  self:fire("rescore")
end

-- Active snoozes: array of { senderKey, expiresAt, remaining } sorted by senderKey.
function Inst:ListSnoozed()
  local now, out = self.now(), {}
  for k, exp in pairs(self:snoozes()) do
    if type(exp) == "number" and exp > now then
      out[#out + 1] = { senderKey = k, expiresAt = exp, remaining = exp - now }
    end
  end
  table.sort(out, function(a, b) return a.senderKey < b.senderKey end)
  return out
end

-- Visible, relevant listings not yet seen (TCUI-007 launcher badge source; never non-matching rows).
function Inst:CountUnseen()
  local n = 0
  for _, l in pairs(self.listings) do
    if not l.hidden and Store.IsRelevant(l) and not l.seen then n = n + 1 end
  end
  return n
end

-- One pass, hidden excluded: { SELLING|BUYING|SERVICES = { all, relevant, unseen } } (AD-03 §3.4).
function Inst:TabCounts()
  local out = {
    SELLING = { all = 0, relevant = 0, unseen = 0 },
    BUYING = { all = 0, relevant = 0, unseen = 0 },
    SERVICES = { all = 0, relevant = 0, unseen = 0 },
  }
  for _, l in pairs(self.listings) do
    if not l.hidden then
      local c = out[Store.CategoryOf(l)]
      if c then
        c.all = c.all + 1
        if Store.IsRelevant(l) then
          c.relevant = c.relevant + 1
          if not l.seen then c.unseen = c.unseen + 1 end
        end
      end
    end
  end
  return out
end

-- Listings not hidden (snoozed excluded; dismissed listings are already removed). TCUI-011 BR-3.
function Inst:CountVisible()
  local n = 0
  for _, l in pairs(self.listings) do
    if not l.hidden then n = n + 1 end
  end
  return n
end

-- Visible listings that are relevant (any match); total of per-tab relevant.
function Inst:CountMatches()
  local n = 0
  for _, l in pairs(self.listings) do
    if not l.hidden and Store.IsRelevant(l) then n = n + 1 end
  end
  return n
end

-- Re-run relevance for every listing (profile/toggle change). scoreFn(listing) defaults to the scorer
-- given at construction, else ns.Relevance.ScoreInto when present. Always fires "rescore".
function Inst:RescoreAll(scoreFn)
  scoreFn = scoreFn or self.scorer or (ns.Relevance and ns.Relevance.ScoreInto)
  if scoreFn then
    for _, l in pairs(self.listings) do ns.SafeCall(scoreFn, l) end
  end
  self:fire("rescore")
end

function Inst:Clear()
  self.listings, self.n = {}, 0
  self:fire("rescore")
end

-- Starts the 5 s sweep ticker when C_Timer exists. Idempotent. Returns the ticker or nil.
function Inst:StartSweep()
  if self.ticker or not (rawget(_G, "C_Timer") and C_Timer.NewTicker) then return self.ticker end
  self.ticker = C_Timer.NewTicker(SWEEP_INTERVAL, function() self:Sweep() end)
  return self.ticker
end

function Inst:StopSweep()
  if self.ticker then self.ticker:Cancel(); self.ticker = nil end
end

----------------------------------------------------------------------
-- Session store (module-level API delegates to it)
----------------------------------------------------------------------
local session
function Store.Session()
  if not session then
    session = Store.New({
      clock = function() return ns.Clock() end,
      now = function() return ns.Now() end,
      ttl = function() return ns.G().ttl end,
      snoozes = function() return ns.C().snoozes end,
      fire = function(...) ns.Bus:Fire(...) end,
    })
  end
  return session
end

for _, name in ipairs({ "Upsert", "Get", "Count", "Iterate", "Sweep", "Rebase", "Dismiss", "Snooze", "Unsnooze",
                        "ListSnoozed", "CountUnseen", "TabCounts", "CountVisible", "CountMatches", "RescoreAll", "Clear", "StartSweep", "StopSweep" }) do
  Store[name] = function(...) local s = Store.Session(); return s[name](s, ...) end
end

ns.Bus:Register("TCUI_PLAYER_LOGIN", Store, function() Store.StartSweep() end)
ns.Bus:Register("TCUI_SETTINGS_CHANGED", Store, function(path)
  if path == "ttl" or path == "*" then Store.Rebase() end
end)
