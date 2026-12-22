-- Advertise/Advertiser.lua: outbound advertiser campaign FSM + per-character templates + guardrails
-- (AD-01 §8; TCUI-004 BR-1..8, AC-2..9). PURE core (Step / Guards, injectable clock) + thin adapter (ticker, bus, Sender).
--
-- Hard rules (BR-8): NOTHING here ever sends from a timer or event. The only send is Advertiser.PostNow(), which must be
-- called synchronously from a hardware event (button OnClick / key binding / slash). No auto-post, no secure buttons.
-- G1-2: FIRST_POST_IMMEDIATE = true -> Start goes straight to READY (or BLOCKED); later posts wait the interval.
-- SC-6 (price/tip suffix box) is CUT; SC-1 (floating pill) is deferred to v0.2. Neither exists here.
local addonName, ns = ...

local Advertiser = {}
ns.Advertiser = Advertiser

local Util, Channel, Sender = ns.Util, ns.Channel, ns.Sender

Advertiser.FIRST_POST_IMMEDIATE = true
local INTERVAL_MIN, INTERVAL_MAX, INTERVAL_DEFAULT = 60, 600, 180
local FLOOR_SECONDS = 60          -- guard 3: never closer than 60 s to our last own Trade post
local POSTED_FLASH = 1.5
local HINT_RATE = 3               -- keybind reason print rate limit (s)
local MAX_VISIBLE = 255
Advertiser.INTERVAL_MIN, Advertiser.INTERVAL_MAX, Advertiser.INTERVAL_DEFAULT = INTERVAL_MIN, INTERVAL_MAX, INTERVAL_DEFAULT
Advertiser.FLOOR_SECONDS, Advertiser.POSTED_FLASH = FLOOR_SECONDS, POSTED_FLASH

local STATES = { STOPPED = true, READY = true, COOLING = true, BLOCKED = true, POSTING = true, POSTED = true, FAILED = true }
Advertiser.STATES = STATES

local REASONS = {
  NO_TRADE = "Not in Trade \226\128\148 enter a capital city",
  LOCKDOWN = "Chat is locked down right now",
  COMBAT = "You are in combat",
  DEAD = "You are dead",
  SPACING = "Waiting for the spacing / repeat floor",
  TOO_LONG = "Ad is longer than 255 visible characters",
  EMPTY = "Ad text is empty",
}
Advertiser.REASONS = REASONS

function Advertiser.ReasonText(key)
  return REASONS[key] or (Sender and Sender.ReasonText and Sender.ReasonText(key)) or tostring(key)
end

----------------------------------------------------------------------
-- PURE core
----------------------------------------------------------------------
-- 60..600, integer. Returns value, wasClamped. Non-numbers fall back to the default.
function Advertiser.ClampInterval(v)
  if type(v) == "string" then v = tonumber(v) end
  if type(v) ~= "number" or v ~= v then return INTERVAL_DEFAULT, false end
  v = math.floor(v + 0.5)
  if v < INTERVAL_MIN then return INTERVAL_MIN, true end
  if v > INTERVAL_MAX then return INTERVAL_MAX, true end
  return v, false
end

local function visibleLen(text)
  if Util and Util.VisibleLen then return Util.VisibleLen(text) end
  return #text
end

-- Guards in chip order (UX §3.4). ctx = { text, channelReason, now, lastOwnPostAt, spacingEnabled, spacingLines, tradeSince }
-- Returns nil when every guard passes, else reasonKey, detail.
function Advertiser.Guards(ctx)
  local text = type(ctx.text) == "string" and ctx.text or ""
  local trimmed = Util and Util.Trim and Util.Trim(text) or text
  if trimmed == "" then return "EMPTY" end
  if visibleLen(trimmed) > MAX_VISIBLE then return "TOO_LONG", visibleLen(trimmed) end
  if ctx.channelReason then return ctx.channelReason end
  local now, last = ctx.now or 0, ctx.lastOwnPostAt
  if last and (now - last) < FLOOR_SECONDS then return "SPACING", math.ceil(FLOOR_SECONDS - (now - last)) end
  if ctx.spacingEnabled then
    local need = ctx.spacingLines or 0
    local seen = ctx.tradeSince or 0
    if seen < need then return "SPACING", need - seen end
  end
  return nil
end

-- Pure %sl% / %skill_level% / %lockpicking% expander (AD-02 §10.1, TCUI-012 BR-1..3).
-- skills = { [lowerSkillName] = number|nil }. Returns expanded, info = { tokens, unresolved, bound = { skillKey, ... } }.
-- A token binds to the LAST skill word before it (links count by name), else the FIRST one after it, else it is
-- unresolved and expands to "" (a literal token never reaches chat). The tidy pass only touches plain segments.
local LOCK_WORDS = { lockpicking = true, lockpick = true, lockpicks = true, lockbox = true, lockboxes = true, junkbox = true, lp = true }
local TOKEN_NAMES = { sl = "bind", skill_level = "bind", lockpicking = "lockpicking" }
local LINK_PAT = "|H[^|]+|h%[[^%]]*%]|h"

local function skillKeyOf(word)
  if LOCK_WORDS[word] then return "lockpicking" end
  local K = ns.Keywords
  local canon = K and K.PROFESSION_ALIASES and K.PROFESSION_ALIASES[word]
  return canon and canon:lower() or nil
end

local function lastSkillWord(plain)
  local found
  for w in plain:gmatch("%a+") do found = skillKeyOf(w) or found end
  return found
end

local function firstSkillWord(plain)
  for w in plain:gmatch("%a+") do
    local k = skillKeyOf(w)
    if k then return k end
  end
  return nil
end

local function tidyPlain(seg)
  seg = seg:gsub("%(%s*%)", ""):gsub("%[%s*%]", "")
  seg = seg:gsub(" +", " "):gsub(" ([,%.!%?])", "%1")
  return seg
end

function Advertiser.ExpandVariables(text, skills)
  local info = { tokens = 0, unresolved = 0, bound = {} }
  if type(text) ~= "string" or text == "" then return type(text) == "string" and text or "", info end
  skills = type(skills) == "table" and skills or {}
  local plainOf = Util and Util.PlainText or function(t) return t end
  -- split into plain / link segments (absolute byte offsets into text)
  local segs, pos = {}, 1
  while true do
    local a, b = text:find(LINK_PAT, pos)
    if not a then break end
    if a > pos then segs[#segs + 1] = { s = pos, e = a - 1 } end
    segs[#segs + 1] = { s = a, e = b, link = true }
    pos = b + 1
  end
  if pos <= #text then segs[#segs + 1] = { s = pos, e = #text } end
  local lower = text:lower()
  for _, seg in ipairs(segs) do
    if seg.link then
      seg.out = text:sub(seg.s, seg.e)
    else
      local out, p = {}, seg.s
      while true do
        local a, b = lower:find("%%[%w_]+%%", p)
        if not a or a > seg.e then break end
        local name = lower:sub(a + 1, b - 1)
        local kind = TOKEN_NAMES[name]
        if not kind or b > seg.e then
          out[#out + 1] = text:sub(p, a)           -- not ours: keep the % and rescan after it
          p = a + 1
        else
          out[#out + 1] = text:sub(p, a - 1)
          info.tokens = info.tokens + 1
          local key = kind
          if kind == "bind" then
            key = lastSkillWord(plainOf(text:sub(1, a - 1)):lower()) or firstSkillWord(plainOf(text:sub(b + 1)):lower())
          end
          local n = key and skills[key]
          if type(n) == "number" then
            out[#out + 1] = tostring(n)
            info.bound[#info.bound + 1] = key
          else
            info.unresolved = info.unresolved + 1
          end
          p = b + 1
        end
      end
      out[#out + 1] = text:sub(p, seg.e)
      seg.out = table.concat(out)
    end
  end
  if info.unresolved > 0 then
    for _, seg in ipairs(segs) do
      if not seg.link then seg.out = tidyPlain(seg.out) end
    end
    local first, last = segs[1], segs[#segs]
    if first and not first.link then first.out = first.out:gsub("^%s+", "") end
    if last and not last.link then last.out = last.out:gsub("%s+$", "") end
  end
  local parts = {}
  for i, seg in ipairs(segs) do parts[i] = seg.out end
  return table.concat(parts), info
end

local function liveSkills()
  local S = ns.Scanner
  return (S and S.LiveSkillRanks and S.LiveSkillRanks()) or {}
end
Advertiser.LiveSkills = liveSkills

local function clock(sec)
  sec = math.max(0, math.ceil(tonumber(sec) or 0))
  return string.format("%d:%02d", math.floor(sec / 60), sec % 60)
end

-- Pure, read-only status summary for the Advertise page status well (AD-02 §5.6, F11). Guards are NOT changed.
-- state = FSM state name; info = { reason, detail, remaining, spacingEnabled, spacingLines, tradeSince, lastOwnAge, floor, unresolved }
-- Returns tone ("positive"|"warning"|"negative"|"textMuted"), text, key. Priority:
-- combat, dead, channel, spacing, interval, then the skill-token warning (lowest, never blocks).
function Advertiser.StatusLine(state, info)
  info = info or {}
  local EM = "\226\128\148"
  state = state or "STOPPED"
  if state == "STOPPED" then
    return "textMuted", "Campaign stopped " .. EM .. " press Start campaign to arm Post Ad", "STOPPED"
  elseif state == "FAILED" then
    return "negative", "Last post failed " .. EM .. " click Post Ad to try again", "FAILED"
  elseif state == "POSTING" then
    return "warning", "Posting...", "POSTING"
  elseif state == "BLOCKED" then
    local r = info.reason
    if r == "COMBAT" then return "negative", "In combat " .. EM .. " Post Ad waits until combat ends", "COMBAT" end
    if r == "DEAD" then return "negative", "You are dead " .. EM .. " posting resumes when you are alive", "DEAD" end
    if r == "EMPTY" then return "warning", "Ad text is empty " .. EM .. " write or load a template", "EMPTY" end
    if r == "TOO_LONG" then return "negative", "Ad is longer than 255 visible characters", "TOO_LONG" end
    if r ~= nil and r ~= "SPACING" then
      return "negative", Advertiser.ReasonText(r), "CHANNEL"
    end
    local need, seen = info.spacingLines or 0, info.tradeSince or 0
    if info.spacingEnabled and seen < need then
      local more = need - seen
      return "warning", string.format("Waiting for %d more Trade line%s (%d of %d)", more, more == 1 and "" or "s", seen, need), "SPACING"
    end
    local floor = info.floor or FLOOR_SECONDS
    if info.lastOwnAge and info.lastOwnAge < floor then
      return "warning", "Last Trade post too recent " .. EM .. " " .. clock(floor - info.lastOwnAge) .. " to go", "INTERVAL"
    end
    return "warning", Advertiser.ReasonText(r or "SPACING"), "SPACING"
  end
  -- READY / COOLING / POSTED
  if (info.unresolved or 0) > 0 then
    return "warning", "Skill level unknown for this ad " .. EM .. " %sl% will be left out", "SKILL"
  end
  if state == "COOLING" then
    return "positive", "Cooling down " .. EM .. " next ad in " .. clock(info.remaining), "COOLING"
  elseif state == "POSTED" then
    return "positive", "Posted " .. EM .. " next ad in " .. clock(info.remaining), "POSTED"
  end
  return "positive", "All checks pass " .. EM .. " Post Ad is armed. You still click it yourself", "OK"
end

local function newState()
  return { name = "STOPPED", reason = nil, detail = nil, nextAt = nil, flashUntil = nil, lastOwnPostAt = nil, failReason = nil }
end
Advertiser.NewState = newState

local function clone(s)
  local o = {}
  for k, v in pairs(s) do o[k] = v end
  return o
end

local function settle(s, ctx)
  local reason, detail = Advertiser.Guards(ctx)
  if reason then s.name, s.reason, s.detail = "BLOCKED", reason, detail
  else s.name, s.reason, s.detail = "READY", nil, nil end
end

-- Pure transition. state is never mutated. Returns newState, effects (array of { kind = ..., ... }).
-- ctx: Guards fields + { now, interval }. Events:
--   START, STOP, TICK, CHECK, CLICK, POST_OK, POST_FAIL(reason), ABORT, OWN_POST
function Advertiser.Step(state, event, ctx)
  local s = clone(state or newState())
  local effects = {}
  local now = ctx.now or 0
  local interval = Advertiser.ClampInterval(ctx.interval)
  ctx.lastOwnPostAt = s.lastOwnPostAt

  if event == "START" then
    local v, clamped = Advertiser.ClampInterval(ctx.interval)
    if clamped then effects[#effects + 1] = { kind = "INTERVAL_CLAMPED", value = v } end
    s.nextAt, s.flashUntil, s.failReason = nil, nil, nil
    settle(s, ctx)               -- FIRST_POST_IMMEDIATE: READY now, or BLOCKED with the reason
    return s, effects
  elseif event == "STOP" then
    s.name, s.reason, s.detail, s.nextAt, s.flashUntil, s.failReason = "STOPPED", nil, nil, nil, nil, nil
    return s, effects
  end

  if s.name == "STOPPED" then return s, effects end

  if event == "CLICK" then
    if s.name == "READY" then
      s.name = "POSTING"
      effects[#effects + 1] = { kind = "SEND" }
    else
      effects[#effects + 1] = { kind = "IGNORED", state = s.name, reason = s.reason }
    end
    return s, effects
  elseif event == "POST_OK" then
    if s.name == "POSTING" then
      s.name, s.reason, s.detail = "POSTED", nil, nil
      s.lastOwnPostAt, s.nextAt, s.flashUntil = now, now + interval, now + POSTED_FLASH
    end
    return s, effects
  elseif event == "POST_FAIL" then
    if s.name == "POSTING" then
      s.name, s.reason, s.detail = "FAILED", nil, nil
      s.failReason = ctx.failReason or "ERROR"
      effects[#effects + 1] = { kind = "MESSAGE", reason = s.failReason }   -- once; never retried
    end
    return s, effects
  elseif event == "ABORT" then
    if s.name == "POSTING" then settle(s, ctx) end   -- send never resolved (fallback chat box left unsent): no failure
    return s, effects
  elseif event == "OWN_POST" then
    -- Any own Trade post (compose bar or native box) restarts the repeat floor and spacing (BR-7).
    if s.name ~= "POSTING" and s.name ~= "POSTED" then
      s.lastOwnPostAt, s.nextAt, s.flashUntil = now, now + interval, nil
      s.name, s.reason, s.detail = "COOLING", nil, nil
    end
    return s, effects
  end

  -- TICK / CHECK
  if s.name == "POSTED" then
    if event == "TICK" and now >= (s.flashUntil or 0) then s.name, s.flashUntil = "COOLING", nil end
  elseif s.name == "FAILED" then
    settle(s, ctx)                                    -- back to READY / BLOCKED; the player decides to retry
  elseif s.name == "COOLING" then
    if event == "TICK" and now >= (s.nextAt or 0) then settle(s, ctx) end
  elseif s.name == "READY" or s.name == "BLOCKED" then
    settle(s, ctx)                                    -- guards are re-evaluated live; timer keeps running
  end
  return s, effects
end

----------------------------------------------------------------------
-- Adapter: state, context, ticker, bus
----------------------------------------------------------------------
local state = newState()
local ticker
local lastHintAt

local function charData() return ns.C() end

local function currentInterval()
  local g = ns.G and ns.G()
  local v = g and g.adDefaults and g.adDefaults.interval
  return (Advertiser.ClampInterval(v))
end

local function captureStats()
  local c = ns.Capture
  if not c then return nil end
  if c.Stats then return c.Stats() end
  return c.stats
end

local function buildCtx(override)
  local g = ns.G and ns.G()
  local d = g and g.adDefaults or {}
  local st = captureStats()
  local canSend, why
  if Channel and Channel.CanSend then canSend, why = Channel.CanSend() end
  local expanded, xinfo = Advertiser.ExpandVariables(Advertiser.GetText(), liveSkills())
  local ctx = {
    text = expanded,
    unresolved = xinfo.unresolved,
    channelReason = (canSend == false) and (why or "NO_TRADE") or nil,
    now = ns.Clock(),
    interval = d.interval,
    spacingEnabled = d.spacingEnabled and true or false,
    spacingLines = d.spacingLines,
    tradeSince = st and st.tradeSinceLastOwnPost or 0,
  }
  if override then for k, v in pairs(override) do ctx[k] = v end end
  return ctx
end

local function info()
  local now = ns.Clock()
  return {
    state = state.name, reason = state.reason, detail = state.detail,
    nextAt = state.nextAt, remaining = state.nextAt and math.max(0, state.nextAt - now) or nil,
    failReason = state.failReason, lastOwnPostAt = state.lastOwnPostAt,
  }
end

function Advertiser.State() return state.name, state.reason end
function Advertiser.Info() return info() end
function Advertiser.IsRunning() return state.name ~= "STOPPED" end

local function applyEffects(effects)
  for i = 1, #effects do
    local e = effects[i]
    if e.kind == "MESSAGE" then
      if ns.Print then ns.Print("Post failed: " .. Advertiser.ReasonText(e.reason) .. ".") end
    elseif e.kind == "INTERVAL_CLAMPED" then
      if ns.Print then ns.Print("Repeat interval clamped to " .. e.value .. " s (allowed 60-600 s).") end
    end
  end
end

local function stopTicker()
  if ticker and ticker.Cancel then ticker:Cancel() end
  ticker = nil
end

local function startTicker()
  stopTicker()
  local timer = rawget(_G, "C_Timer")
  if timer and timer.NewTicker then
    ticker = timer.NewTicker(1, function() Advertiser.Tick() end)
  end
end

-- Runs one pure step, commits it, applies effects, fires TCUI_AD_STATE on a name/reason change.
local function dispatch(event, override)
  local prev = state
  local ctx = buildCtx(override)
  local new, effects = Advertiser.Step(prev, event, ctx)
  state = new
  applyEffects(effects)
  if new.name ~= prev.name or new.reason ~= prev.reason then
    ns.Bus:Fire("TCUI_AD_STATE", new.name, info())
  end
  return effects
end

-- Start campaign: FIRST_POST_IMMEDIATE -> READY (or BLOCKED) right away. rawInterval optional (clamped, 60..600).
function Advertiser.Start(rawInterval)
  if rawInterval ~= nil then
    local v, clamped = Advertiser.ClampInterval(rawInterval)
    ns.DB.Set("adDefaults.interval", v)
    if clamped and ns.Print then ns.Print("Repeat interval clamped to " .. v .. " s (allowed 60-600 s).") end
  end
  state = newState()                       -- fresh campaign; lastOwnPostAt resets (Start never delays the first post)
  local prev = "STOPPED"
  local ctx = buildCtx()
  local new, effects = Advertiser.Step(state, "START", ctx)
  state = new
  applyEffects(rawInterval == nil and effects or {})
  startTicker()
  ns.Bus:Fire("TCUI_AD_STATE", new.name, info())
  return new.name, new.reason, prev
end

function Advertiser.Stop()
  if state.name == "STOPPED" then return end
  stopTicker()
  dispatch("STOP")
end

function Advertiser.Tick()
  if state.name == "STOPPED" then return end
  if state.name == "POSTING" and not (Sender and Sender.IsPending and Sender.IsPending()) then
    dispatch("ABORT")
    return
  end
  dispatch("TICK")
end

function Advertiser.Check()
  if state.name == "STOPPED" then return end
  dispatch("CHECK")
end

-- THE only send. MUST be called synchronously from a hardware event (OnClick / key binding / slash from a binding).
-- Returns ok, code ("PENDING" | "OPENED_NATIVE" | reasonKey).
function Advertiser.PostNow()
  if state.name ~= "READY" then
    local why = state.name == "STOPPED" and "STOPPED" or (state.reason or state.name)
    local now = ns.Clock()
    if (not lastHintAt or now - lastHintAt >= HINT_RATE) and ns.Print then
      lastHintAt = now
      if why == "STOPPED" then ns.Print("No ad campaign is running. Start one on the Advertise tab.")
      elseif state.reason then ns.Print("Ad not ready: " .. Advertiser.ReasonText(state.reason) .. ".")
      else ns.Print("Ad not ready (" .. string.lower(state.name) .. ").") end
    end
    return false, why
  end
  -- Re-check guards right now (state may be a tick stale).
  local ctx = buildCtx()
  local reason = Advertiser.Guards(ctx)
  if reason then
    dispatch("CHECK")
    return false, reason
  end
  local text = ctx.text
  state = Advertiser.Step(state, "CLICK", ctx)        -- silent READY -> POSTING before the send: exactly-once (AC-4)
  local ok, code = Sender.Send(text, "ad")            -- AD-12 §5: nothing may run UI code before this line
  -- A result raised during Send (echo, block, error) has already moved the state on: no stale POSTING.
  if state.name == "POSTING" then ns.Bus:Fire("TCUI_AD_STATE", state.name, info()) end
  if not ok then
    if state.name == "POSTING" then dispatch("POST_FAIL", { failReason = code }) end
    return false, code
  end
  return true, code
end
Advertiser.Click = Advertiser.PostNow

----------------------------------------------------------------------
-- Templates (per character: ns.C().templates, activeTemplateId, nextTemplateId). AD-01 §8, AC-8.
----------------------------------------------------------------------
local Templates = {}
Advertiser.Templates = Templates

local function findIndex(id)
  local list = charData().templates
  for i = 1, #list do if list[i].id == id then return i, list[i] end end
  return nil
end

local function cleanName(name, fallback)
  name = Util and Util.Trim and Util.Trim(tostring(name or "")) or tostring(name or "")
  if name == "" then return fallback end
  return name:sub(1, 40)
end

function Templates.List() return charData().templates end
function Templates.Get(id) local _, t = findIndex(id); return t end
Templates.Load = Templates.Get
function Templates.ActiveId() return charData().activeTemplateId end
function Templates.Active() return Templates.Get(charData().activeTemplateId) end

-- New template (becomes active). Returns id.
function Templates.New(name, text)
  local c = charData()
  local id = c.nextTemplateId or 1
  c.nextTemplateId = id + 1
  c.templates[#c.templates + 1] = {
    id = id, name = cleanName(name, "Template " .. id), text = type(text) == "string" and text or "",
  }
  c.activeTemplateId = id
  ns.Bus:Fire("TCUI_AD_TEMPLATES", "NEW", id)
  return id
end

function Templates.Save(id, text)
  local _, t = findIndex(id)
  if not t then return false end
  t.text = type(text) == "string" and text or ""
  ns.Bus:Fire("TCUI_AD_TEMPLATES", "SAVE", id)
  return true
end

function Templates.Rename(id, name)
  local _, t = findIndex(id)
  if not t then return false end
  t.name = cleanName(name, t.name)
  ns.Bus:Fire("TCUI_AD_TEMPLATES", "RENAME", id)
  return true
end

function Templates.Delete(id)
  local i = findIndex(id)
  if not i then return false end
  local c = charData()
  table.remove(c.templates, i)
  if c.activeTemplateId == id then
    local nxt = c.templates[math.min(i, #c.templates)]
    c.activeTemplateId = nxt and nxt.id or nil
  end
  ns.Bus:Fire("TCUI_AD_TEMPLATES", "DELETE", id)
  return true
end

function Templates.SetActive(id)
  if not findIndex(id) then return false end
  charData().activeTemplateId = id
  ns.Bus:Fire("TCUI_AD_TEMPLATES", "ACTIVE", id)
  return true
end

-- Body of the active template ("" when none). This is the ONLY text the campaign posts (SC-6: no suffix box).
function Advertiser.GetText()
  local t = Templates.Active()
  return t and t.text or ""
end

----------------------------------------------------------------------
-- Bus wiring (reads only; none of these ever send)
----------------------------------------------------------------------
if ns.Bus then
  -- Own post via the compose bar resets the repeat floor + spacing (BR-7). Ad results drive the FSM.
  ns.Bus:Register("TCUI_SEND_RESULT", Advertiser, function(origin, ok, reason)
    if state.name == "STOPPED" then return end
    if origin == "ad" then
      if ok then dispatch("POST_OK") elseif state.name == "POSTING" then dispatch("POST_FAIL", { failReason = reason }) end
    elseif origin == "compose" and ok then
      dispatch("OWN_POST")
    end
  end)
  -- Own line typed in the native chat box (no SEND_RESULT) also counts as an own post.
  ns.Bus:Register("TCUI_CHAT_LINE", Advertiser, function(line)
    if state.name == "STOPPED" or type(line) ~= "table" or not line.own then return end
    if state.name == "POSTING" or state.name == "POSTED" then return end
    if Sender and Sender.IsPending and Sender.IsPending() then return end
    dispatch("OWN_POST")
  end)
  ns.Bus:Register("TCUI_CHANNEL_STATE", Advertiser, function() Advertiser.Check() end)
end
