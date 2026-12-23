-- Core/SelfTest.lua: /tcui test (AD-01 §10.2, 001 BR-7 / AC-8). Runs canned fixtures through the LIVE Parser and
-- SCRATCH Store / RawBuffer instances (never the session store). Environment probes are informational only.
-- Never sends chat.
local addonName, ns = ...

local SelfTest = {}
ns.SelfTest = SelfTest

local LINEN = "|cff9d9d9d|Hitem:1251::::::::60:::::|h[Linen Bandage]|h|r"
local LOTUS = "|cffffffff|Hitem:13468::::::::60:::::|h[Black Lotus]|h|r"

-- AD-01 §5.2 fixture contract: { text, primary, stored, tag, intents }
local FIXTURES = {
  { "WTS " .. LINEN .. " x20 cheap pst",       "WTS",     true,  "trade",   { "WTS" } },
  { "anyone seen the new boss lol",             "CHATTER", false, "chatter", {} },
  { "WTS [A] / WTB [B]",                        "WTS",     true,  "trade",   { "WTS", "WTB" } },
  { "LF enchanter for crusader",                "LF",      true,  "trade",   { "LF" } },
  { "LF2M DM tank and heals",                   "CHATTER", false, "chatter", {} },
  { "WTB Elixir of Agility x5",                 "WTB",     true,  "trade",   { "WTB" } },
  { LOTUS .. " where to farm?",                 "CHATTER", false, "trade",   {} },
}

local function setEq(got, want)
  for _, k in ipairs(want) do if not (got and got[k]) then return false end end
  local n = 0
  for _ in pairs(got or {}) do n = n + 1 end
  return n == #want
end

-- Each group returns ok, detail. Pure over the injected scratch instances.
function SelfTest.RunParser()
  local P = ns.Parser
  local passed = 0
  local fails = {}
  for i, f in ipairs(FIXTURES) do
    local ok, p = pcall(P.Classify, f[1])
    local good = ok and type(p) == "table" and p.primary == f[2] and setEq(p.intents, f[5])
    if good then
      local tag = (p.primary ~= "CHATTER" or p.hasLink) and "trade" or "chatter"
      local stored = p.primary ~= "CHATTER"
      good = tag == f[4] and stored == f[3]
    end
    if good then passed = passed + 1 else fails[#fails + 1] = i end
  end
  return passed == #FIXTURES, passed, #FIXTURES, fails
end

function SelfTest.RunTTL()
  local clock, now = 1000, 1700000000
  local s = ns.Store.New({ clock = function() return clock end, now = function() return now end, ttl = 10 })
  local p = ns.Parser.Classify("WTB Elixir of Agility x5")
  local l = s:Upsert(p, { sender = "Test Sender", text = "WTB Elixir of Agility x5" })
  if not l or s:Count() ~= 1 then return false end
  clock = clock + 9
  if s:Sweep() ~= 0 or s:Count() ~= 1 then return false end
  clock = clock + 2
  return s:Sweep() == 1 and s:Count() == 0
end

function SelfTest.RunDedup()
  local clock = 1000
  local s = ns.Store.New({ clock = function() return clock end, now = function() return 0 end, ttl = 300 })
  local text = "WTS " .. LINEN .. " x20 cheap pst"
  local p = ns.Parser.Classify(text)
  local a = s:Upsert(p, { sender = "Test Sender", text = text })
  clock = clock + 5
  local b = s:Upsert(ns.Parser.Classify("WTS " .. LINEN .. " x20 pm me"), { sender = "Test-Sender", text = text })
  local c = s:Upsert(p, { sender = "Other Person", text = text })
  return a ~= nil and a == b and a.repeatCount == 2 and s:Count() == 2 and c ~= nil and c ~= a
end

function SelfTest.RunBuffer()
  local rb = ns.RawBuffer.New(100)
  for i = 1, 120 do
    rb:Push({ text = "m" .. i, isTrade = (i % 2 == 0) })
  end
  if rb:Count() ~= 100 then return false end
  local arr = rb:ToArray()
  if arr[1].text ~= "m21" or arr[100].text ~= "m120" then return false end
  if arr[100].tag ~= "trade" or arr[99].tag ~= "chatter" then return false end
  local vis, hidden = rb:Filtered("TRADE_ONLY")
  return #vis == 50 and hidden == 50
end

-- Relevance: canned scratch profile + scratch Store; never touches the live profile, toggles, or session store.
function SelfTest.RunRelevance()
  local R = ns.Relevance
  if not (R and R.Score) then return false end
  local profile = {
    class = "WARRIOR", level = 60, professions = {}, spells = {}, bags = {},
    bank = { items = {}, scannedAt = 0 },
    watchlist = { { type = "item", itemID = 13468, name = "Black Lotus" } },
  }
  local text = "WTS " .. LOTUS .. " 50g"
  local store = ns.Store.New({ fire = function() end })
  local l = store:Upsert(ns.Parser.Classify(text), { sender = "Test Sender", text = text })
  if not l then return false end
  local on = R.Score(l, profile, { watchlist = true })
  local off = R.Score(l, profile, { watchlist = false })
  local none = R.Score(l, { class = "WARRIOR", level = 60, professions = {}, spells = {}, bags = {}, watchlist = {} },
    { watchlist = true })
  return #on.mightBuy >= 1 and #off.mightBuy == 0 and #none.mightBuy == 0 and #on.canHelp == 0
end

-- Advertiser: pure Step/Guards/ClampInterval only. Never calls Start/PostNow/Sender, so nothing is sent or mutated.
function SelfTest.RunAdvertiser()
  local A = ns.Advertiser
  if not (A and A.Step and A.Guards and A.ClampInterval) then return false end
  if A.ClampInterval(10) ~= 60 or A.ClampInterval(9999) ~= 600 or A.ClampInterval(180) ~= 180 then return false end
  if A.Guards({ text = "", now = 100 }) ~= "EMPTY" then return false end
  if A.Guards({ text = "WTS stuff", now = 100, lastOwnPostAt = 90 }) ~= "SPACING" then return false end
  if A.Guards({ text = "WTS stuff", now = 100 }) ~= nil then return false end
  local ctx = { text = "WTS stuff", now = 100, interval = 180 }
  local st = A.Step(A.NewState(), "START", ctx)
  if st.name ~= "READY" then return false end
  local posting, effects = A.Step(st, "CLICK", ctx)
  if posting.name ~= "POSTING" or not effects[1] or effects[1].kind ~= "SEND" then return false end
  local posted = A.Step(posting, "POST_OK", ctx)
  if posted.name ~= "POSTED" or posted.nextAt ~= 280 then return false end
  local blocked = A.Step(A.NewState(), "START", { text = "", now = 100, interval = 180 })
  return blocked.name == "BLOCKED" and blocked.reason == "EMPTY"
end

-- TCUI-029 (AD-15 3.2): the launcher's one pure decision, including the unread-whisper dot. No frames.
function SelfTest.CheckLauncherView(L)
  if not L.View then return false end
  local function is(city, unread, window, shown, dot, badge, glow, action, tip)
    local v = L.View({ inCity = city, unread = unread, windowShown = window, badge = "3", glow = true })
    return v.shown == shown and v.dot == dot and v.badge == badge and v.glow == glow and v.action == action
      and v.tip == tip
  end
  return is(true, 1, false, true, true, "3", true, "WHISPERS", true)
    and is(false, 1, false, true, true, nil, false, "WHISPERS", false)
    and is(false, 1, true, false, false, nil, false, "TOGGLE", false)
    and is(false, 0, false, false, false, nil, false, "TOGGLE", false)
    and is(true, 0, false, true, false, "3", true, "TOGGLE", true)
end

-- Hub: pure Evaluate over a canned api, Cue limiter over an injected clock, the tip truth table and the launcher view.
-- No live WoW state.
function SelfTest.RunHub()
  local H = ns.Hub
  if not (H and H.Evaluate and H.NewCue and H.ShouldShowLauncherTip) then return false end
  local maps = { [10] = { mapType = 2, parentMapID = 1 }, [100] = { mapType = 3, parentMapID = 10 },
                 [101] = { mapType = 5, parentMapID = 100 }, [200] = { mapType = 3, parentMapID = 10 } }
  local function api(map, trade)
    return { TradeIndex = function() return trade end, GetBestMapForUnit = function() return map end,
             IsCityMap = function(id) return id == 100 end, GetMapInfo = function(id) return maps[id] end,
             IsSecret = function() return false end, ContinentType = 2 }
  end
  local city = H.Evaluate(api(101, nil))
  if not (city.visible and city.status == "TRADE_NOT_JOINED") then return false end
  local trade = H.Evaluate(api(200, 2))
  if not (trade.visible and trade.status == "TRADE_AVAILABLE") then return false end
  if H.Evaluate(api(200, nil)).visible then return false end
  local clock, unseen, pulses = 100, 0, 0
  local cue = H.NewCue({ clock = function() return clock end, countUnseen = function() return unseen end,
    launcherVisible = function() return true end, pulse = function() pulses = pulses + 1 end })
  unseen = 120; cue:Recount()
  if cue:BadgeText() ~= "99+" or pulses ~= 1 then return false end
  clock = 102; unseen = 121; cue:Recount()
  if pulses ~= 1 then return false end
  clock = 106; unseen = 122; cue:Recount()
  if pulses ~= 2 then return false end
  cue:OnWindow(true)
  if cue:BadgeText() ~= nil then return false end
  local T = H.ShouldShowLauncherTip
  if not (T(true, false, false) == true and T(true, true, false) == false and T(true, false, true) == false
    and T(false, false, false) == false and T(nil, nil, nil) == false) then return false end
  local L = ns.Launcher
  return not L or SelfTest.CheckLauncherView(L)
end

-- v1.0.1 ships with the 1.0.0 notes (TCUI-029 BR-14). Exact pairs only: .toc version -> notes version.
local CARRIED_NOTES = { ["1.0.1"] = "1.0.0" }

function SelfTest.ChangelogVersionOK(tocVersion, notesVersion)
  if type(tocVersion) ~= "string" or tocVersion == "" then return false end
  if type(notesVersion) ~= "string" or notesVersion == "" then return false end
  return notesVersion == tocVersion or CARRIED_NOTES[tocVersion] == notesVersion
end

-- TCUI-009: Change Log data shape + version matches the .toc (when metadata is readable).
function SelfTest.RunChangelog()
  local d = ns.ChangelogData
  if type(d) ~= "table" or type(d.entries) ~= "table" or #d.entries == 0 then return false end
  local kinds = { New = true, Changed = true, Fixed = true, Removed = true }
  for _, e in ipairs(d.entries) do
    if type(e.version) ~= "string" or e.version == "" or type(e.notes) ~= "table" or #e.notes == 0 then return false end
    for _, n in ipairs(e.notes) do
      if not kinds[n.kind] or type(n.text) ~= "string" or n.text == "" then return false end
    end
  end
  local getMeta = C_AddOns and C_AddOns.GetAddOnMetadata
  if getMeta then
    local ok, v = pcall(getMeta, addonName, "Version")
    if ok and type(v) == "string" and v ~= "" and not SelfTest.ChangelogVersionOK(v, d.entries[1].version) then
      return false
    end
  end
  return true
end

-- TCUI-012: lockbox resolver + %sl% expander over scratch data only (no session state, no live skills, no sends).
function SelfTest.RunSkills()
  local L, A = ns.Lockboxes, ns.Advertiser
  if not (L and L.Resolve and A and A.ExpandVariables) then return false end
  local box, req = L.Resolve({}, { ["thorium lockbox"] = true }, { "thorium", "lockbox", "thorium lockbox" })
  if not (box and box.short == "Thorium" and req == 225) then return false end
  if L.Resolve({}, { ["thorium bars"] = true }, { "thorium", "bars", "thorium bars" }) ~= nil then return false end
  local byId = L.Resolve({ [5759] = true }, {}, {})
  if not (byId and byId.short == "Thorium") then return false end
  local skills = { lockpicking = 225, enchanting = 300 }
  local out, info = A.ExpandVariables("Lockpicking (%sl%) Enchanting %skill_level% %lockpicking%", skills)
  if out ~= "Lockpicking (225) Enchanting 300 225" or info.tokens ~= 3 or info.unresolved ~= 0 then return false end
  out, info = A.ExpandVariables("Lockpicking (%sl%) pst", {})
  return out == "Lockpicking pst" and info.unresolved == 1 and not out:find("%", 1, true)
end

-- TCUI-015 C60: Routing (Parser.Category / badge) over canned lines. Pure, no WoW API.
function SelfTest.RunRouting()
  local P = ns.Parser
  if not (P and P.Classify) then return false end
  local EM = "\226\128\148"
  local rows = {
    { "WTS [Linen Cloth] x40", "SELLING", "WTS" },
    { "WTB [Thorium Ore]", "BUYING", "WTB" },
    { "WTB thorium lockbox unlock", "SERVICES", "WTB" },
    { "LFW Blacksmith 300 " .. EM .. " Arcanite / Thorium gear, tips appreciated", "SERVICES", "LFW" },
    -- TCUI-028 (AD-14 2): LF / LFW count anywhere; group finding stays chatter (nil, nil).
    { "LFW Crafting Cooking " .. EM .. " pst", "SERVICES", "LFW" },
    { "LF anything", "SERVICES", "LF" },
    { "|cffffffff|Hitem:2840::::::::60:::::|h[Copper Bar]|h|r LF", "BUYING", "WTB" },
    { "In Org, LF tank for SM" },
  }
  for _, r in ipairs(rows) do
    local ok, p = pcall(P.Classify, r[1])
    if not (ok and type(p) == "table" and p.category == r[2] and p.badge == r[3]) then return false end
  end
  local AP = ns.AdvertisePage
  return not AP or SelfTest.CheckAdvertiseHints(AP, P.Classify)
end

-- TCUI-028 C106: the Advertise page's pure hint helpers. No frames, nothing saved or sent.
function SelfTest.CheckAdvertiseHints(AP, classify)
  if not (AP.HintModel and AP.ApplyTag and AP.DraftFits and AP.ComposerLayout) then return false end
  if AP.HintModel("", classify).mode ~= "EMPTY" or AP.HintModel("hello there", classify).mode ~= "CHATTER" then
    return false
  end
  for _, tag in ipairs({ "WTS", "WTB", "LFW", "LF" }) do
    local m = AP.HintModel(AP.ApplyTag("hello there", tag), classify)
    if m.mode ~= "MATCH" or m.badge ~= tag then return false end
  end
  if AP.ApplyTag("LF LFW stuff", "WTB") ~= "WTB stuff" or AP.ApplyTag("LF2M DM", "WTS") ~= "WTS LF2M DM" then
    return false
  end
  if not AP.DraftFits(string.rep("x", 255), {}) or AP.DraftFits(string.rep("x", 256), {}) then return false end
  local small, large = AP.ComposerLayout(736, 300), AP.ComposerLayout(976, 500)
  return small.oneRow and small.oneLineStatus and small.hintH == 18
    and not large.oneRow and not large.oneLineStatus and large.hintH == 38
end

-- TCUI-015 C60: Sources (AdSources.List) over a canned dual-profession profile. Pure, no WoW API.
function SelfTest.RunSources()
  local S = ns.AdSources
  if not (S and S.List) then return false end
  local EM = "\226\128\148"
  local profile = { class = "ROGUE", bags = { [10] = 5 }, professions = {
    [164] = { name = "Blacksmithing", known = { [1] = true, [2] = true }, scannedAt = 1 },
    [333] = { name = "Enchanting", known = {}, scannedAt = 0 },
    [182] = { name = "Herbalism", known = { [3] = true }, scannedAt = 1 },
  } }
  local list = S.List(profile, function() return { { label = "Pick Pocket" } } end)
  if #list ~= 4 then return false end
  if list[1].label ~= "Blacksmithing (2)" or list[2].label ~= "Enchanting (" .. EM .. ")" then return false end
  if list[3].key ~= "SERVICES" or list[4].key ~= "BAGS" then return false end
  for _, e in ipairs(list) do if e.name == "Herbalism" then return false end end

  -- TCUI-022: profession header row with and without a canned trade link, byte limit, echo key. Nothing is sent.
  local U, Se = ns.Util, ns.Sender
  if not (S.HeaderRow and U and U.ParseTradeLink and U.FitsChatBytes and Se and Se.MatchKey) then return false end
  local link = "|cffffd000|Htrade:Player-1-0000000A:7411:333|h[Enchanting]|h|r"
  local echo = "|cffffd000|Htrade:7411:300:300:Player-1-0000000A:AAAA|h[Enchanting]|h|r"
  local info = U.ParseTradeLink(link)
  if not (info and info.label == "[Enchanting]" and info.skillLine == 333) then return false end
  if U.ParseTradeLink("[Enchanting]") or U.ParseTradeLink(link .. " pst") then return false end
  local with = S.HeaderRow({ name = "Enchanting", tradeLink = link }, 333)
  if with.linkState ~= "LINK" or with.insert ~= "Crafting " .. link .. " " .. EM .. " pst" then return false end
  if with.link or with.name ~= "Crafting [Enchanting] " .. EM .. " pst" then return false end
  local without = S.HeaderRow({ name = "Enchanting" }, 333)
  if without.linkState ~= "CAPTURE" or without.insert ~= "Crafting Enchanting " .. EM .. " pst" then return false end
  if not U.FitsChatBytes(with.insert) or U.FitsChatBytes(string.rep("a", 1280)) then return false end
  if Se.MatchKey(with.insert) ~= Se.MatchKey("Crafting " .. echo .. " " .. EM .. " pst") then return false end
  if Se.MatchKey(with.insert) == Se.MatchKey(without.insert) then return false end

  -- TCUI-028: every row type carries its empty-box keyword.
  if with.tag ~= "LFW" or without.tag ~= "LFW" then return false end
  local canned = { bags = { [10] = 1 }, professions = { [164] = { name = "Blacksmithing", known = { [1] = "Plate" } } } }
  local function tagOf(key, i)
    local row = S.Rows(key, canned, { services = function() return { { label = "Pick Pocket" } } end })[i]
    return row and row.tag
  end
  return tagOf("PROFESSION:164", 1) == "LFW" and tagOf("PROFESSION:164", 2) == "LFW"
    and tagOf("SERVICES", 1) == "LFW" and tagOf("BAGS", 1) == "WTS"
end

-- TCUI-023: Whispers model on a SCRATCH instance with canned data. Never touches the live model or WhisperIO, so
-- nothing is sent. Returns a boolean only; no name or message text is ever printed.
function SelfTest.RunWhispers()
  local Wh = ns.Whispers
  if not (Wh and Wh.New) then return false end
  local m = Wh.New({ expireSeconds = 900 })
  local function rec(name, dir, now)
    return m:Record({ name = name, dir = dir, text = "test", now = now, epoch = 0 })
  end
  local t, isNew = rec("Test Sender", "in", 2)
  if not (t and isNew and rec("Test-Sender", "in", 3) == t) then return false end
  if m.count ~= 1 or #t.msgs ~= 2 or t.unread ~= 2 then return false end
  if m:UnreadTotal() ~= 2 or m:UnreadTotal(function() return true end) ~= 0 then return false end
  rec("Test Sender", "out", 4)
  if t.unread ~= 0 or m:UnreadTotal() ~= 0 then return false end

  m:Open("Other Person", { now = 5, ctx = { category = "SELLING", text = "test", at = 5, expiresAt = 100 } })
  local o = m:List()[1]
  if not (o and o ~= t and o.tag == "FEED" and m:ContextState(o, 99) == "LIVE") then return false end
  if m:ContextState(o, 100) ~= "EXPIRED" or m:SetTag(o.key, "TRADE") then return false end

  local pending = Wh.NewPending()
  pending:Add(t.key, "a", "test", 10)
  if pending:Confirm(t.key, "b") or not pending:Confirm(t.key, "a") then return false end
  pending:Add(t.key, "a", "test", 10)
  if #pending:Expire(14) ~= 0 or #pending:Expire(15) ~= 1 then return false end

  -- city exit at 100, confirmed 10 s later: a thread lasts 15 minutes from the later of the exit and its last message
  m:SetPresence(false, 100)
  m:SetPresence(false, 110)
  rec("Test Sender", "in", 500)
  if #m:Tick(999) ~= 0 or m.count ~= 2 then return false end
  if #m:Tick(1000) ~= 1 or m:Get(t.key) ~= t then return false end
  return #m:Tick(1399) == 0 and #m:Tick(1400) == 1 and m.count == 0
end

-- TCUI-025 (AD-11 5): tier order, and a built W.Overlay really reports root + tier on this engine.
-- Returns ok, measured. measured = false when there is no client frame system to probe.
local probeRoot, probePage
local probes = {}
function SelfTest.RunLayering()
  local W = ns.W
  if not W then return true, false end
  local E = W.Elevation
  if not (E and W.Overlay) then return false, false end
  if not (E.POPOVER < E.MODAL and E.MODAL < E.SCRIM and E.SCRIM < 500) then return false, false end
  local parent, cf = rawget(_G, "UIParent"), rawget(_G, "CreateFrame")
  if not (parent and cf) then return true, false end
  if not probeRoot then   -- hidden, unnamed, built once
    probeRoot = cf("Frame", nil, parent)
    probeRoot:Hide()
    probePage = cf("Frame", nil, cf("Frame", nil, probeRoot))
  end
  probeRoot:SetFrameLevel(10)
  local base = probeRoot:GetFrameLevel()
  for _, tier in ipairs({ "POPOVER", "MODAL", "SCRIM" }) do
    probes[tier] = probes[tier] or W.Overlay(probePage, tier)
    W.Elevate(probes[tier], tier)
    if probes[tier]:GetFrameLevel() ~= base + E[tier] then return false, true end
  end
  return true, true
end

local function yn(v) return v and "yes" or "no" end

-- Informational, non-failing probes.
function SelfTest.Probes()
  local out = {}
  local idx, reason, name = ns.Channel.State()
  out[#out + 1] = "Trade index: " .. (idx and (tostring(idx) .. " (" .. tostring(name) .. ")") or ("none (" .. tostring(reason) .. ")"))

  local zone = "?"
  local ci = rawget(_G, "C_ChatInfo")
  if name and ci and ci.GetChannelInfoFromIdentifier then
    local ok, info = pcall(ci.GetChannelInfoFromIdentifier, name)
    if ok and type(info) == "table" then zone = tostring(info.zoneChannelID) end
  end
  out[#out + 1] = "zoneChannelID: " .. zone .. " (expected " .. ns.Channel.TRADE_ZONE_CHANNEL_ID .. ")"

  local lock = "n/a"
  if ci and ci.InChatMessagingLockdown then
    local ok, v = pcall(ci.InChatMessagingLockdown)
    lock = ok and yn(v) or "error"
  end
  out[#out + 1] = "InChatMessagingLockdown: " .. lock
  local util = rawget(_G, "ChatFrameUtil")
  out[#out + 1] = "ChatFrameUtil.InsertLink: " .. yn(util and util.InsertLink)
  out[#out + 1] = "Native suppression: " .. (ns.Capture.IsSuppressing() and "on" or "off")
  local st = ns.Capture.stats
  out[#out + 1] = ("Capture: seen %d \194\183 locked %d \194\183 chatter %d"):format(st.seen, st.locked, st.chatter)
  local wio = ns.WhisperIO
  out[#out + 1] = "Whispers: locked " .. (wio and wio.stats and tostring(wio.stats.locked) or "n/a")
  local okSend, why = ns.Channel.CanSend()
  out[#out + 1] = "CanSend: " .. (okSend and "yes" or ("no (" .. tostring(why) .. ")"))
  -- Hub probe (non-failing): live city/Trade state
  local okH, hs = pcall(function() return ns.Hub.Evaluate() end)
  if okH and type(hs) == "table" then
    out[#out + 1] = ("Hub: %s \194\183 inCity=%s \194\183 mapID=%s (/tcui debug hub for detail)"):format(
      tostring(hs.status), tostring(hs.inCity), tostring(hs.mapID))
  else
    out[#out + 1] = "Hub: probe error"
  end
  local okN, native = pcall(SelfTest.NativeProbes)
  if okN and type(native) == "table" then
    for _, line in ipairs(native) do out[#out + 1] = line end
  else
    out[#out + 1] = "Native probe: error"
  end
  return out
end

-- AD-05 3.9 / 3.10 native probe tables (names only; pure data).
local PROBE_TEMPLATES = {
  "PortraitFrameTemplate", "InsetFrameTemplate", "UIPanelCloseButton", "MinimalSliderTemplate",
  "MinimalScrollBar", "WowScrollBoxList", "WowStyle1DropdownTemplate",
}
local BUILD_PROBES = {
  { "Frame", "InsetFrameTemplate" }, { "Slider", "MinimalSliderTemplate" },
  { "EventFrame", "MinimalScrollBar" }, { "Button", "UIPanelCloseButton" },
}
local PROBE_ATLASES = {
  "RedButton-Exit", "common-search-border-left", "common-search-border-middle", "common-search-border-right",
  "common-search-magnifyingglass", "common-search-clearbutton", "Minimal_SliderBar_Left",
  "common-dropdown-textholder", "common-dropdown-a-button", "uiframe-tab-left", "uiframe-activetab-left",
}
local PROBE_FILES = {
  "Interface\\Buttons\\UI-Panel-Button-Up", "Interface\\Buttons\\UI-Panel-Button-Down",
  "Interface\\Buttons\\UI-Panel-Button-Disabled", "Interface\\Buttons\\UI-Panel-Button-Highlight",
  "Interface\\Buttons\\UI-CheckBox-Up", "Interface\\Buttons\\UI-CheckBox-Down",
  "Interface\\Buttons\\UI-CheckBox-Highlight", "Interface\\Buttons\\UI-CheckBox-Check-Disabled",
  "Interface\\QuestFrame\\UI-QuestTitleHighlight", "Interface\\Common\\UI-TooltipDivider-Transparent",
  "Interface\\FrameGeneral\\UI-Background-Rock", "Interface\\FrameGeneral\\UI-Background-Marble",
  "Interface\\DialogFrame\\UI-DialogBox-Background-Dark", "Interface\\DialogFrame\\UI-DialogBox-Border",
}
-- 3.10 chip icons
local PROBE_ICONS = {
  "Trade_Engraving", "Trade_Mining", "Trade_Alchemy", "Trade_BlackSmithing", "Trade_Engineering",
  "Trade_LeatherWorking", "Trade_Tailoring", "INV_Misc_Food_15", "Spell_Holy_SealOfSacrifice",
  "ClassIcon_Rogue", "INV_Misc_Bag_08", "INV_Misc_QuestionMark", "INV_Misc_PocketWatch_01",
}
local PROBE_ADDON_TEX = { "tcui-countpill.tga", "tcui-countpill-rim.tga" }   -- Option C capsule badge (AD-05 13.12)

-- Does a texture path load? Uses one scratch texture; headless / no client -> nil (unknown).
local function fileLoads(tex, path)
  if not tex then return nil end
  local ok, res = pcall(tex.SetTexture, tex, path)
  if not ok then return false end
  return res ~= false
end

local function guard(fn, name)
  if not fn then return nil end
  local ok, res = pcall(fn, name)
  if not ok then return nil end
  return res and true or false
end

-- One line per template / atlas / file: "OK" or "fallback". Pure and safe headlessly (no client -> "n/a").
function SelfTest.NativeProbes()
  local out = {}
  local W = ns.W
  local ok, bad, total = 0, 0, 0
  local function add(kind, name, present)
    total = total + 1
    local word
    if present == nil then word = "n/a"
    elseif present then word = "OK"; ok = ok + 1
    else word = "fallback"; bad = bad + 1 end
    out[#out + 1] = ("native %s %s: %s"):format(kind, name, word)
  end
  for _, n in ipairs(PROBE_TEMPLATES) do
    add("template", n, guard(W and W.HasTemplate, n))
  end
  -- Build probes (AD-06 3.9): actually construct, then discard, a frame through W.FromTemplate.
  if W and W.FromTemplate and rawget(_G, "UIParent") then
    for _, spec in ipairs(BUILD_PROBES) do
      local okB, fr = pcall(W.FromTemplate, spec[1], _G.UIParent, spec[2])
      local built = okB and fr ~= nil
      if built then
        pcall(fr.Hide, fr)
        pcall(fr.ClearAllPoints, fr)
      end
      local present = guard(W.HasTemplate, spec[2])
      if present == false then built = nil end    -- template really missing: not a build bug
      total = total + 1
      local word = "n/a"
      if present == false then word = "fallback"; bad = bad + 1
      elseif built then word = "OK"; ok = ok + 1
      else word = "FAILED"; bad = bad + 1 end
      out[#out + 1] = ("native build %s: %s"):format(spec[2], word)
    end
  end
  for _, n in ipairs(PROBE_ATLASES) do
    add("atlas", n, guard(W and W.HasAtlas, n))
  end
  local tex
  local cf, parent = rawget(_G, "CreateFrame"), rawget(_G, "UIParent")
  if cf and parent then
    local okF, fr = pcall(cf, "Frame", nil, parent)
    if okF and fr and fr.CreateTexture then
      local okT, t = pcall(fr.CreateTexture, fr)
      if okT then tex = t end
    end
  end
  for _, n in ipairs(PROBE_FILES) do add("file", n:match("[^\\]+$"), fileLoads(tex, n)) end
  for _, n in ipairs(PROBE_ICONS) do add("icon", n, fileLoads(tex, "Interface\\Icons\\" .. n)) end
  local base = "Interface\\AddOns\\" .. tostring(addonName) .. "\\Media\\Textures\\"
  for _, n in ipairs(PROBE_ADDON_TEX) do add("texture", n, fileLoads(tex, base .. n)) end
  table.insert(out, 1, ("Native probe: %d OK \194\183 %d fallback \194\183 %d total"):format(ok, bad, total))
  return out
end

function SelfTest.Run()
  local pOK, pN, pT = SelfTest.RunParser()
  local ttl, dedup, buf = SelfTest.RunTTL(), SelfTest.RunDedup(), SelfTest.RunBuffer()
  local okR, rel = pcall(SelfTest.RunRelevance)
  local okA, adv = pcall(SelfTest.RunAdvertiser)
  local okH, hub = pcall(SelfTest.RunHub)
  local okC, chg = pcall(SelfTest.RunChangelog)
  local okS, skl = pcall(SelfTest.RunSkills)
  local okRt, rte = pcall(SelfTest.RunRouting)
  local okSo, src = pcall(SelfTest.RunSources)
  local okL, lay, measured = pcall(SelfTest.RunLayering)
  local okW, whi = pcall(SelfTest.RunWhispers)
  lay = okL and lay or false
  whi = okW and whi or false
  rte, src = okRt and rte or false, okSo and src or false
  rel, adv, hub, chg = okR and rel or false, okA and adv or false, okH and hub or false, okC and chg or false
  skl = okS and skl or false
  local function word(b) return b and "PASS" or "FAIL" end
  local line = ("TradeChatUI self-test: Parser %s (%d/%d) \194\183 TTL %s \194\183 Dedup %s \194\183 Buffer %s \194\183 Relevance %s \194\183 Advertiser %s \194\183 Hub %s \194\183 Changelog %s \194\183 Skills %s \194\183 Routing %s \194\183 Sources %s \194\183 Layering %s \194\183 Whispers %s"):format(
    word(pOK), pN, pT, word(ttl), word(dedup), word(buf), word(rel), word(adv), word(hub), word(chg), word(skl), word(rte), word(src),
    (lay and not measured) and "n/a" or word(lay), word(whi))
  ns.Print(line)
  for _, p in ipairs(SelfTest.Probes()) do ns.Print("  " .. p) end
  return pOK and ttl and dedup and buf and rel and adv and hub and chg and skl and rte and src and lay and whi, line
end

ns.commands.test = function() SelfTest.Run() end
