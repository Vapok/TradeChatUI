-- Engine/Whispers.lua: TCUI-023 whisper thread model and city-exit expiry (AD-09 3.4, Addendum A).
-- PURE and memory only: no client API, no frames, no clock reads, no saved data. Every time is passed in.
--   now   = monotonic seconds (createdAt, lastAt, exitAt, ages, ctx.expiresAt, pending sends)
--   epoch = wall-clock seconds, used only for a message's display time `t`
-- Every method that removes threads returns their keys (or true) so the caller can release its own state.
local addonName, ns = ...

local Whispers = {}
ns.Whispers = Whispers

local Names = ns.Names

Whispers.MAX_THREADS = 50
Whispers.MAX_MSGS = 100
Whispers.MAX_SENT = 10
Whispers.PENDING_SECONDS = 5
Whispers.DEFAULT_EXPIRE_SECONDS = 15 * 60
Whispers.EXIT_CONFIRM = 10
Whispers.LOAD_GRACE = 10

local TAG_RANK = { TRADE = 1, FEED = 2 }

local function usableString(v)
  return type(v) == "string" and not ns.IsSecret(v) and v ~= ""
end

----------------------------------------------------------------------
-- Age label
----------------------------------------------------------------------
function Whispers.Age(seconds)
  local s = tonumber(seconds) or 0
  if s < 60 then return "now" end
  if s < 3600 then return math.floor(s / 60) .. "m" end
  if s < 86400 then return math.floor(s / 3600) .. "h" end
  return math.floor(s / 86400) .. "d"
end

----------------------------------------------------------------------
-- Pending sends (oldest first)
----------------------------------------------------------------------
local Pending = {}
Pending.__index = Pending

function Whispers.NewPending()
  return setmetatable({ list = {} }, Pending)
end

function Pending:Add(key, matchKey, text, now)
  local entry = { key = key, match = matchKey, text = text, at = now }
  self.list[#self.list + 1] = entry
  return entry
end

local function takeFirst(list, key, matchKey)
  for i = 1, #list do
    local e = list[i]
    if e.key == key and (matchKey == nil or e.match == matchKey) then
      return table.remove(list, i)
    end
  end
  return nil
end

-- Delivered: the oldest send to `key` with this match key. Returns it, or nil.
function Pending:Confirm(key, matchKey)
  if matchKey == nil then return nil end
  return takeFirst(self.list, key, matchKey)
end

-- Failed: the oldest send to `key`. Returns it, or nil.
function Pending:Fail(key)
  return takeFirst(self.list, key, nil)
end

-- Removes and returns every send that has waited PENDING_SECONDS or longer.
function Pending:Expire(now)
  local expired, i = {}, 1
  while i <= #self.list do
    if now - self.list[i].at >= Whispers.PENDING_SECONDS then
      expired[#expired + 1] = table.remove(self.list, i)
    else
      i = i + 1
    end
  end
  return expired
end

function Pending:Has(key)
  for i = 1, #self.list do
    if self.list[i].key == key then return true end
  end
  return false
end

function Pending:Drop(key)
  while takeFirst(self.list, key, nil) do end
end

----------------------------------------------------------------------
-- Model
----------------------------------------------------------------------
local Model = {}
Model.__index = Model

-- opts (optional): { expireSeconds = number }
function Whispers.New(opts)
  local m = setmetatable({
    threads = {},
    count = 0,
    pending = Whispers.NewPending(),
    expireSeconds = Whispers.DEFAULT_EXPIRE_SECONDS,
  }, Model)
  if opts then m:SetExpireSeconds(opts.expireSeconds) end
  return m
end

local function newThread(m, key, name, now)
  local thread = { key = key, name = name, createdAt = now, lastAt = now, unread = 0, msgs = {}, sent = {} }
  -- A thread that first appears after the countdown ran out gets its own full countdown (P-3).
  if m.exitAt and now >= m.exitAt + m.expireSeconds then thread.own = true end
  m.threads[key] = thread
  m.count = m.count + 1
  return thread
end

local function remove(m, key)
  if not m.threads[key] then return false end
  m.threads[key] = nil
  m.count = m.count - 1
  m.pending:Drop(key)
  return true
end

local function identify(thread, class, guid)
  if usableString(class) then thread.class = class end
  if usableString(guid) then thread.guid = guid end
end

local function trimMessages(thread)
  local msgs = thread.msgs
  while #msgs > Whispers.MAX_MSGS do table.remove(msgs, 1) end
  if thread.unread > 0 then
    local incoming = 0
    for i = 1, #msgs do
      if msgs[i].d == "in" then incoming = incoming + 1 end
    end
    if thread.unread > incoming then thread.unread = incoming end
  end
end

-- a = { name, class, guid, dir = "in"|"out", text, now, epoch, canCreate, inView }
-- Returns thread|nil, isNew (true when this is the first message of the thread).
function Model:Record(a)
  if type(a) ~= "table" or (a.dir ~= "in" and a.dir ~= "out") then return nil, false end
  if type(a.now) ~= "number" or type(a.text) ~= "string" or ns.IsSecret(a.text) then return nil, false end
  local key = Names.Key(a.name)
  if key == "" then return nil, false end
  local thread = self.threads[key]
  if not thread then
    if a.canCreate == false then return nil, false end
    thread = newThread(self, key, Names.Normalize(a.name), a.now)
  end
  identify(thread, a.class, a.guid)
  local msgs = thread.msgs
  local isNew = #msgs == 0
  msgs[#msgs + 1] = { t = a.epoch, d = a.dir, x = a.text }
  thread.lastAt = a.now
  if a.dir == "out" then
    thread.unread = 0
  elseif not a.inView then
    thread.unread = thread.unread + 1
  end
  trimMessages(thread)
  return thread, isNew
end

-- Creates (or returns) a thread with no message, e.g. from a Feed row. A given ctx is pinned and tags FEED.
-- a = { class, guid, ctx, now }. Returns thread|nil, isNew.
function Model:Open(name, a)
  if type(a) ~= "table" or type(a.now) ~= "number" then return nil, false end
  local key = Names.Key(name)
  if key == "" then return nil, false end
  local thread, isNew = self.threads[key], false
  if not thread then
    thread, isNew = newThread(self, key, Names.Normalize(name), a.now), true
  end
  identify(thread, a.class, a.guid)
  if a.ctx then
    self:SetContext(key, a.ctx, true, a.now)
    self:SetTag(key, "FEED")
  end
  return thread, isNew
end

function Model:Get(key)
  return self.threads[key]
end

-- Newest activity first; key breaks ties.
function Model:List()
  local out = {}
  for _, thread in pairs(self.threads) do out[#out + 1] = thread end
  table.sort(out, function(x, y)
    if x.lastAt ~= y.lastAt then return x.lastAt > y.lastAt end
    return x.key < y.key
  end)
  return out
end

function Model:MarkRead(key)
  local thread = self.threads[key]
  if not thread or thread.unread == 0 then return false end
  thread.unread = 0
  return true
end

function Model:Close(key)
  return remove(self, key)
end

-- isSnoozed(key) is optional; snoozed threads add nothing.
function Model:UnreadTotal(isSnoozed)
  local total = 0
  for key, thread in pairs(self.threads) do
    if not (isSnoozed and isSnoozed(key)) then total = total + thread.unread end
  end
  return total
end

-- Reply history of one thread (oldest first), for Up/Down recall.
function Model:AddSent(key, text)
  local thread = self.threads[key]
  if not thread or not usableString(text) then return false end
  local sent = thread.sent
  sent[#sent + 1] = text
  while #sent > Whispers.MAX_SENT do table.remove(sent, 1) end
  return true
end

----------------------------------------------------------------------
-- Hints: tag and listing context (never affect capture, order or visibility)
----------------------------------------------------------------------
-- FEED may replace TRADE; TRADE never replaces FEED.
function Model:SetTag(key, tag)
  local thread, rank = self.threads[key], TAG_RANK[tag]
  if not thread or not rank or rank <= (TAG_RANK[thread.tag] or 0) then return false end
  thread.tag = tag
  return true
end

-- ctx = { category, text, at, expiresAt } (copied). `pinned` (opened from a Feed row) always wins.
-- Otherwise it replaces only a missing or expired context, or refreshes one with the same text.
-- `now` defaults to ctx.at.
function Model:SetContext(key, ctx, pinned, now)
  local thread = self.threads[key]
  if not thread or type(ctx) ~= "table" then return false end
  local old = thread.ctx
  if old and not pinned and old.text ~= ctx.text
      and self:ContextState(thread, now or ctx.at or 0) ~= "EXPIRED" then
    return false
  end
  thread.ctx = { category = ctx.category, text = ctx.text, at = ctx.at, expiresAt = ctx.expiresAt }
  return true
end

function Model:ContextState(thread, now)
  local ctx = thread and thread.ctx
  if not ctx then return "NONE" end
  if ctx.expiresAt and now >= ctx.expiresAt then return "EXPIRED" end
  return "LIVE"
end

----------------------------------------------------------------------
-- Caps
----------------------------------------------------------------------
local function older(x, y)
  if x.lastAt ~= y.lastAt then return x.lastAt < y.lastAt end
  return x.key < y.key
end

-- Oldest read thread first, then oldest unread. `protect` = { [key] = true }; pending sends are protected too.
local function evictionCandidate(m, protect)
  local read, unread
  for key, thread in pairs(m.threads) do
    if not (protect and protect[key]) and not m.pending:Has(key) then
      if thread.unread == 0 then
        if not read or older(thread, read) then read = thread end
      elseif not unread or older(thread, unread) then
        unread = thread
      end
    end
  end
  return read or unread
end

-- Applies the message and thread caps. Returns the evicted keys.
function Model:Prune(now, protect)
  for _, thread in pairs(self.threads) do trimMessages(thread) end
  local evicted = {}
  while self.count > Whispers.MAX_THREADS do
    local victim = evictionCandidate(self, protect)
    if not victim then break end
    remove(self, victim.key)
    evicted[#evicted + 1] = victim.key
  end
  return evicted
end

----------------------------------------------------------------------
-- City-exit expiry (A.4). Deadlines are computed, never stored.
----------------------------------------------------------------------
function Model:SetExpireSeconds(sec)
  sec = tonumber(sec)
  if sec and sec > 0 then self.expireSeconds = sec end
end

local function asleep(m, now)
  return m.suspendedAt ~= nil or (m.graceUntil ~= nil and now < m.graceUntil)
end

local function deadlineOf(m, thread)
  if thread.own then return thread.createdAt + m.expireSeconds end
  return m.exitAt + m.expireSeconds
end

local function purgeDue(m, cutoff)
  local purged = {}
  for key, thread in pairs(m.threads) do
    if deadlineOf(m, thread) <= cutoff then purged[#purged + 1] = key end
  end
  table.sort(purged)
  for i = 1, #purged do remove(m, purged[i]) end
  return purged
end

-- Returns the keys purged by a re-entry (empty otherwise).
function Model:SetPresence(inCity, now)
  if asleep(self, now) then return {} end
  -- Deadlines that passed during a loading screen or its grace do not count against a return to a city.
  local awakeUntil = self.loadedAt or now
  self.loadedAt = nil
  if inCity then
    local purged = {}
    if self.exitAt then
      purged = purgeDue(self, awakeUntil)
      for _, thread in pairs(self.threads) do thread.own = nil end
    end
    self.exitAt, self.candidateAt = nil, nil
    return purged
  end
  if not self.exitAt then
    if not self.candidateAt then
      self.candidateAt = now
    elseif now - self.candidateAt >= Whispers.EXIT_CONFIRM then
      self.exitAt, self.candidateAt = self.candidateAt, nil
    end
  end
  return {}
end

function Model:Suspend(now)
  self.suspendedAt = self.suspendedAt or now
  self.loadedAt = self.loadedAt or now
end

function Model:Resume(now)
  self.suspendedAt = nil
  self.graceUntil = now + Whispers.LOAD_GRACE
end

-- Returns the purged keys.
function Model:Tick(now)
  if asleep(self, now) or not self.exitAt then return {} end
  return purgeDue(self, now)
end

-- Earliest time something can change, or nil. May be <= now when work is overdue.
function Model:NextWake(now)
  if self.suspendedAt then return nil end
  if self.graceUntil and now < self.graceUntil then return self.graceUntil end
  if self.candidateAt then return self.candidateAt + Whispers.EXIT_CONFIRM end
  if not self.exitAt then return nil end
  local wake
  for _, thread in pairs(self.threads) do
    local deadline = deadlineOf(self, thread)
    if not wake or deadline < wake then wake = deadline end
  end
  return wake
end
