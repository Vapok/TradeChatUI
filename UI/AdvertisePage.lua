-- UI/AdvertisePage.lua: "Advertise" tab (AD-03 section 6; AD-01 7.2/8 behaviour preserved).
-- Zone 1 Templates strip (full width), zone 2 Source Browser (chips + search + ScrollBox list),
-- zone 3 Message Composer (box, live preview, N / 255 counter, repeat slider, spacing guardrail, status well, action row).
-- HARD RULES: the ONLY send is Advertiser.PostNow() called synchronously from the Post Ad OnClick (BR-8).
-- SC-6 (price/tip suffix box) is CUT; SC-1 (floating "Ad Ready" pill) is deferred to v0.2. Neither exists here.
local addonName, ns = ...

local W = ns.W
local C = W.C
local MW = ns.MainWindow
local Util, Channel, Advertiser = ns.Util, ns.Channel, ns.Advertiser

local AdvertisePage = {}
ns.AdvertisePage = AdvertisePage

local MAX_VISIBLE = 255
local EMDASH = "\226\128\148"
local MIDDOT = "\194\183"
local SEARCH_DEBOUNCE = 0.15
local DIFF_TOKEN = { [0] = "diffOptimal", [1] = "diffMedium", [2] = "diffEasy", [3] = "diffTrivial" }
local DIFF_NAME = { [0] = "Orange", [1] = "Yellow", [2] = "Green", [3] = "Grey" }
local LEGEND_NAME = { [0] = "Optimal", [1] = "Medium", [2] = "Easy", [3] = "Trivial" }

local CLEAR = { 0, 0, 0, 0 }
local HOVER_EDGE = { 0.722, 0.588, 0.18, 1 }     -- #B8962E
local SLOT_ART = "Interface\\Buttons\\UI-Quickslot2"
local CHAT_ICON = "Interface\\ChatFrame\\UI-ChatIcon-Chat-Up"
local NO_ROOM = "No room left in this ad for that."
-- TCUI-028 (AD-14 3 / 4): hint row copy, quick-prefix chips (the page's only tag list) and the refusal notice.
local TIP_FULL = "Include WTS, WTB, LF or LFW so TradeChatUI users see your ad."
local TIP_COMPACT = "Add a tag to get listed:"
local REFUSE_SECONDS = 3
local CHIPS = { { tag = "WTS", width = 48 }, { tag = "WTB", width = 48 }, { tag = "LFW", width = 50 }, { tag = "LF", width = 42 } }
local CHIP_GAP = 4
local TAG_SET = {}
for _, c in ipairs(CHIPS) do TAG_SET[c.tag] = true end

local page
local editBox
local suppressText = false
local sourceKey, query = nil, ""     -- session state (BR-5): persists across tab switches, never saved to the DB
local rowsCache = {}                 -- key -> AdSources.Rows(...)
local chipList = {}                  -- AdSources.List(...) snapshot
local lastFail
local hinted = {}                    -- profession name -> true once the capture hint was printed (session only)
local commitDraft, setDraft          -- TCUI-028: the one draft save path, assigned below the refresh helpers

----------------------------------------------------------------------
-- Pure helpers (unit-testable)
----------------------------------------------------------------------
function AdvertisePage.CounterToken(n)
  local TC = ns.TradeChatPage
  if TC and TC.CounterToken then return TC.CounterToken(n) end
  if n > MAX_VISIBLE then return "negative" end
  if n > 200 then return "warning" end
  return "positive"
end

function AdvertisePage.FormatClock(sec)
  sec = math.max(0, math.ceil(tonumber(sec) or 0))
  return string.format("%d:%02d", math.floor(sec / 60), sec % 60)
end

-- Post Ad button model from an FSM state + info. Returns { text, enabled, look ("ready"|"idle"|"posted"|"blocked"), progress }.
function AdvertisePage.ButtonModel(stateName, info, interval)
  info = info or {}
  if stateName == "READY" then
    return { text = "READY \226\128\148 Click to Post", enabled = true, look = "ready" }
  elseif stateName == "COOLING" then
    local rem = info.remaining or 0
    local frac = (interval and interval > 0) and (1 - rem / interval) or 0
    return { text = "Cooling Down " .. AdvertisePage.FormatClock(rem), enabled = false, look = "idle",
      progress = math.max(0, math.min(1, frac)) }
  elseif stateName == "BLOCKED" then
    return { text = "Blocked \226\128\148 " .. Advertiser.ReasonText(info.reason), enabled = false, look = "blocked" }
  elseif stateName == "POSTED" then
    return { text = "POSTED " .. W.InlineGlyph("check", 14, "positive"), enabled = false, look = "posted" }
  elseif stateName == "POSTING" then
    return { text = "Posting...", enabled = false, look = "idle" }
  elseif stateName == "FAILED" then
    return { text = "Failed", enabled = false, look = "blocked" }
  end
  return { text = "Stopped", enabled = false, look = "idle" }
end

-- Single status block model (AD-05 3.11). Pure. The title never repeats inside the sub-line.
local function stripTitle(text, title)
  text = text or ""
  local prefix = title .. " " .. EMDASH .. " "
  if text:sub(1, #prefix) == prefix then text = text:sub(#prefix + 1)
  elseif text == title then text = "" end
  return (text:gsub("^%l", string.upper))
end

function AdvertisePage.StatusModel(stateName, running, tone, lineText, lineKey)
  if not running then
    local title = "Campaign stopped"
    return { dot = "negative", title = title, sub = stripTitle(lineText, title),
      startStop = { text = "Start campaign", kind = "primary" }, showPost = false }
  end
  local stop = { text = "Stop campaign", kind = "secondary" }
  if stateName == "READY" then
    local title = "Ready to post"
    return { dot = "gold", title = title, sub = stripTitle(lineText, title), startStop = stop, showPost = true }
  elseif stateName == "BLOCKED" or stateName == "FAILED" then
    local title = "Campaign running"
    return { dot = tone or "warning", title = title, sub = stripTitle(lineText, title), startStop = stop, showPost = true }
  end
  local title = "Campaign running"
  return { dot = "positive", title = title, sub = stripTitle(lineText, title), startStop = stop, showPost = true }
end

-- "Difficulty: Orange — as of your last scan" (nil when the cache has no usable value).
function AdvertisePage.DifficultyLine(d)
  local name = DIFF_NAME[tonumber(d)]
  return name and ("Difficulty: " .. name .. " " .. EMDASH .. " as of your last scan") or nil
end

-- AD-08 4.3: header row tooltip copy. Returns title, body.
function AdvertisePage.HeaderTooltip(d)
  local name = d.profession or ""
  if d.linkState == "LINK" then
    return "Inserts a clickable link", "Players can click [" .. name .. "] in chat to see what you can make."
  elseif d.linkState == "NONE" then
    return "Inserts plain text", "The game has no clickable link for " .. name .. "."
  end
  return "Inserts plain text", "Open your " .. name .. " window once to capture a clickable link."
end

-- AD-08 4.2: live read at click time. Capture only writes the open window's own profession, and the row is rebuilt
-- from the clicked profession only, so links cannot cross. Returns d when the profession is gone.
function AdvertisePage.ResolveHeader(d)
  local capture = ns.Scanner and ns.Scanner.CaptureTradeLink
  if capture then pcall(capture) end
  local profs = ns.C().professions
  local p = profs and profs[d.skillLine]
  if not (p and p.name) then return d end
  return ns.AdSources.HeaderRow(p, d.skillLine)
end

-- TCUI-028 (AD-14 4.1): what the hint row shows. text = the trimmed, expanded draft; classify = Parser.Classify.
function AdvertisePage.HintModel(text, classify)
  if text == "" then return { mode = "EMPTY" } end
  local badge = classify(text).badge
  return { mode = badge and "MATCH" or "CHATTER", badge = badge }
end

-- AD-14 4.3: drops every leading WTS/WTB/LF/LFW (any case, optional ":"), then prepends "<TAG> ".
function AdvertisePage.ApplyTag(raw, tag)
  local rest = raw:gsub("^%s+", "")
  while true do
    local word, tail = rest:match("^(%a+)%f[%W]%s*:?%s*(.*)$")
    if not (word and TAG_SET[word:upper()]) then break end
    rest = tail
  end
  return tag .. " " .. rest
end

-- AD-14 4.3: both limits: raw bytes, and 255 visible characters after expansion (same count as the N / 255 counter).
function AdvertisePage.DraftFits(raw, skills)
  return Util.FitsChatBytes(raw) and Util.VisibleLen((Advertiser.ExpandVariables(raw, skills))) <= MAX_VISIBLE
end

-- AD-14 3.2: every composer number, from the page size. relayout reads nothing else.
function AdvertisePage.ComposerLayout(w, h)
  local compactW, compactH = w < 900, h < 420
  local oneRow = compactH or (compactW and h < 450)
  local tight = compactW and compactH
  local oneLineStatus = compactW and oneRow
  return {
    compactW = compactW, compactH = compactH, oneRow = oneRow, oneLineStatus = oneLineStatus, tight = tight,
    holderY = compactH and 28 or 34, holderH = compactH and 40 or 62,
    hintGap = compactH and 2 or 3, hintH = oneRow and 18 or 38,
    previewH = compactH and 36 or 64,
    timerGap = compactH and 2 or 8, timerH = compactH and 26 or 28,
    barInset = tight and 4 or 10, statusGap = tight and 4 or 6,
    statusH = compactH and 32 or 34,
  }
end

----------------------------------------------------------------------
-- Source data (WoW-backed deps injected into the pure ns.AdSources)
----------------------------------------------------------------------
local function itemLink(id)
  local getInfo = (C_Item and C_Item.GetItemInfo) or rawget(_G, "GetItemInfo")
  if getInfo then
    local ok, name, link = pcall(getInfo, id)
    if ok and type(link) == "string" and link ~= "" then return link, name end
  end
  return "|Hitem:" .. id .. "|h[Item " .. id .. "]|h", "Item " .. id
end

local function itemIcon(id)
  local f = (C_Item and C_Item.GetItemIconByID) or rawget(_G, "GetItemIcon")
  if f then
    local ok, icon = pcall(f, id)
    if ok then return icon end
  end
end

local function spellIcon(rid)
  local f = C_Spell and C_Spell.GetSpellTexture
  if f then
    local ok, icon = pcall(f, rid)
    if ok then return icon end
  end
end

local function servicesFor(class)
  return ns.ClassServices and ns.ClassServices.ForClass(class) or {}
end

local function currentEntry()
  for _, e in ipairs(chipList) do if e.key == sourceKey then return e end end
end

local function getRows(key)
  local r = rowsCache[key]
  if not r then
    r = ns.AdSources.Rows(key, ns.C(), { itemLink = itemLink, itemIcon = itemIcon, spellIcon = spellIcon, services = servicesFor })
    rowsCache[key] = r
  end
  return r
end

-- AD-08 4.4: insert all of it or nothing, so a link is never cut in half. Raw length over 255 is fine.
local function fitsBox(box, text)
  if Util.FitsChatBytes((box:GetText() or "") .. text) then return true end
  ns.Print(NO_ROOM)
  return false
end

-- TCUI-028 (AD-14 4.2): into an empty or whitespace-only box the insert starts with the row's keyword.
-- "Empty" is the raw box text, so a lone %sl% counts as text.
local function insertIntoBox(text, tag)
  if not (editBox and text) then return false end
  if tag and Util.Trim(editBox:GetText() or "") == "" then
    local full = tag .. " " .. text
    if not Util.FitsChatBytes(full) then ns.Print(NO_ROOM); return false end
    editBox:SetFocus()
    setDraft(page, full)   -- replaces any whitespace, so the ad starts with the tag
    return true
  end
  if not fitsBox(editBox, text) then return false end
  editBox:SetFocus()
  editBox:Insert(text)
  return true
end

----------------------------------------------------------------------
-- Live refresh helpers
----------------------------------------------------------------------
function AdvertisePage.SkillHintText(lockRank)
  local ex = type(lockRank) == "number" and (" (Lockpicking -> " .. lockRank .. ")") or ""
  return "%sl% or %skill_level% = your live skill in the profession named in this ad" .. ex .. "."
end

local function boxText() return editBox and editBox:GetText() or "" end

-- The one expansion seam for the page: exactly what Advertiser.buildCtx will send (AD-02 §10.2).
local function expandedBox()
  return Advertiser.ExpandVariables(boxText(), Advertiser.LiveSkills())
end

local function previewText()
  local text = Util.Trim((expandedBox()))
  local _, chanName = nil, nil
  local idx, name = Channel.Cached()
  chanName = name or "Trade"
  local player = (ns.Names.CharKey():gsub("%-[^%-]*$", ""))   -- "First Last" (realm stripped)
  if player == "" or player == "Unknown" then player = "You" end
  local class = ns.C().class
  local tbl = rawget(_G, "RAID_CLASS_COLORS")
  local col = tbl and class and tbl[class]
  local nameHex = (type(col) == "table" and type(col.r) == "number")
    and string.format("%02x%02x%02x", col.r * 255 + 0.5, col.g * 255 + 0.5, col.b * 255 + 0.5) or W.HEX.textMuted
  local head = "[" .. tostring(idx or 2) .. ". " .. tostring(chanName) .. "] |Hplayer:" .. player .. "|h|cff" .. nameHex
    .. "[" .. player .. "]|r|h: "
  return head .. (text ~= "" and text or W.Colorize("textDisabled", "(your ad appears here)"))
end

local function refreshPreview(p)
  p.Preview:Clear()
  local ci = rawget(_G, "ChatTypeInfo")
  local info = ci and (ci.CHANNEL or ci["CHANNEL" .. tostring(select(1, Channel.Cached()) or "")])
  local r, g, b = C.tradeChat[1], C.tradeChat[2], C.tradeChat[3]
  if type(info) == "table" and type(info.r) == "number" then r, g, b = info.r, info.g, info.b end
  p.Preview:AddMessage(previewText(), r, g, b)
end

local function refreshCounter(p)
  local n = Util.VisibleLen((expandedBox()))
  p.Counter:SetText(n .. " / " .. MAX_VISIBLE)
  W.SetColor(p.Counter, AdvertisePage.CounterToken(n))
  if n > MAX_VISIBLE then
    p.OverNote:SetText("Ad is " .. (n - MAX_VISIBLE) .. " characters too long")
    p.OverNote:Show()
  else
    p.OverNote:Hide()
  end
end

local function statusContext()
  local info = Advertiser.Info()
  local st = ns.Capture and (ns.Capture.Stats and ns.Capture.Stats() or ns.Capture.stats)
  local d = ns.G().adDefaults or {}
  local now = ns.Clock()
  local _, xinfo = expandedBox()
  return {
    unresolved = xinfo.unresolved,
    state = info.state, reason = info.reason, remaining = info.remaining,
    lastOwnAge = info.lastOwnPostAt and (now - info.lastOwnPostAt) or nil,
    floor = Advertiser.FLOOR_SECONDS,
    spacingEnabled = d.spacingEnabled and true or false, spacingLines = d.spacingLines or 3,
    tradeSince = st and st.tradeSinceLastOwnPost or 0,
  }
end

-- Single status block: tone + line from the pure Advertiser.StatusLine, shaped by AdvertisePage.StatusModel.
-- A pending post failure overrides the line (no retry loop; the player decides).
local function refreshStatus(p)
  local c = statusContext()
  local tone, text, key = Advertiser.StatusLine(c.state, c)
  if p.StatusTitle then
    local running = Advertiser.IsRunning()
    if running and lastFail and (c.state == "READY" or c.state == "BLOCKED" or c.state == "FAILED") then
      tone, key = "negative", "FAIL"
      text = "Post failed: " .. Advertiser.ReasonText(lastFail) .. ". Click Post Ad to try again."
    end
    local m = AdvertisePage.StatusModel(c.state, running, tone, text, key)
    p.statusModel = m
    p.StatusDot:SetToken(m.dot)
    p.StatusTitle:SetText(m.title)
    p.StatusSub:SetText(m.sub)
    p.StatusSub:SetShown(m.sub ~= "")
    p.StatusFull = m.sub
    if p.StatusBlock and p.StatusSub.GetNumLines then
      -- AD-14 3.2: the one-line layouts never grow (full text is on hover).
      local grow = not p.oneLineStatus and m.sub ~= "" and p.StatusSub:GetNumLines() > 1
      p.StatusBlock:SetHeight(grow and 46 or p.statusH or 34)
    end
  end
  if p.Spacing then
    if c.spacingEnabled then
      local seen, need = c.tradeSince, c.spacingLines
      p.SpacingStatus:SetText(seen >= need and "met" or (seen .. " of " .. need .. " seen"))
      W.SetColor(p.SpacingStatus, seen >= need and "positive" or "warning")
    else
      p.SpacingStatus:SetText("")
    end
  end
end

local function keybindText()
  local f = rawget(_G, "GetBindingKey")
  local key = f and f("TCUI_POST_AD")
  return key and ("Post Ad keybind: [" .. key .. "]") or "Post Ad keybind: not set"
end

-- Pure: width of the visible button run (Post Ad only counts while shown), so the status block gets the rest.
function AdvertisePage.ActionBarWidth(showPost, compactW)
  local startW = compactW and 100 or 118
  local postW = compactW and 176 or 190
  return startW + (showPost and (8 + postW) or 0)
end

local function refreshActionBar(p)
  local info = Advertiser.Info()
  local running = Advertiser.IsRunning()
  local interval = ns.G().adDefaults and ns.G().adDefaults.interval or Advertiser.INTERVAL_DEFAULT
  local m = AdvertisePage.ButtonModel(info.state, info, interval)
  refreshStatus(p)   -- keeps the single status block and the buttons in lockstep
  local sm = p.statusModel or AdvertisePage.StatusModel(info.state, running, nil, "", nil)
  p.StartStop:SetText(sm.startStop.text)
  p.StartStop:SetVariant(sm.startStop.kind)
  local b = p.PostAd
  b:SetShown(sm.showPost)
  if not p.compactW then p.ActionBar:SetWidth(AdvertisePage.ActionBarWidth(sm.showPost, false)) end
  p.StartStop:ClearAllPoints()
  if sm.showPost then
    p.StartStop:SetPoint("RIGHT", b, "LEFT", -8, 0)
  else
    p.StartStop:SetPoint("RIGHT", p.ActionBar, "RIGHT", 0, 0)
  end
  b:SetText(m.text)
  if m.enabled then b:Enable() else b:Disable() end
  if m.look == "posted" or m.look == "blocked" then b:SetLook(m.look) else b:SetLook(nil) end
  local ready = sm.showPost and m.look == "ready"
  p.Halo:SetShown(ready)
  W.Pulse(p.Halo, ready)
  p.PostAd.pulsing = ready
  if m.progress and sm.showPost then
    p.Sliver:SetWidth(math.max(1, (b:GetWidth() - 2) * m.progress))
    p.Sliver:Show()
  else
    p.Sliver:Hide()
  end
end

local function refreshTemplateWidgets(p)
  local active = Advertiser.Templates.Active()
  p.DropText:SetText(active and active.name or "No template")
end

----------------------------------------------------------------------
-- TCUI-028 (AD-14 3 / 4): intent pill, chatter tip, quick-prefix chips. Advisory only: nothing here touches
-- Post Ad, Start / Stop or the campaign.
----------------------------------------------------------------------
-- Draws the stored model; never classifies.
local function renderHint(p)
  if not p.Hint then return end
  local m = p.hintModel
  local mode = m and m.mode or "EMPTY"
  local chatter = mode == "CHATTER"
  if mode == "MATCH" then p.Pill:Set(m.badge) end
  p.Pill:SetShown(mode == "MATCH")
  if chatter then
    p.Tip:SetText(p.refused and NO_ROOM or (p.oneRow and TIP_COMPACT or TIP_FULL))
    W.SetColor(p.Tip, p.refused and "negative" or "warning")
  end
  p.Tip:SetShown(chatter)
  for _, chip in ipairs(p.TagChips) do chip:SetShown(chatter) end
end

local function refreshHint(p)
  local text = Util.Trim((expandedBox()))
  if text ~= p.hintText then
    p.hintText = text
    p.hintModel = AdvertisePage.HintModel(text, ns.Parser.Classify)
  end
  renderHint(p)
end

local function clearRefused(p)
  if p.refuseTimer then p.refuseTimer:Cancel() end
  p.refuseTimer, p.refused = nil, false
end

-- "No room left" lasts REFUSE_SECONDS from the last refused click.
local function showRefused(p)
  clearRefused(p)
  p.refused = true
  renderHint(p)
  if C_Timer and C_Timer.NewTimer then
    local timer
    timer = C_Timer.NewTimer(REFUSE_SECONDS, function()
      if p.refuseTimer ~= timer then return end
      p.refuseTimer, p.refused = nil, false
      renderHint(p)
    end)
    p.refuseTimer = timer
  end
end

local function onTagChip(p, tag)
  local raw = boxText()
  local new = AdvertisePage.ApplyTag(raw, tag)
  if new == raw then return end
  if not AdvertisePage.DraftFits(new, Advertiser.LiveSkills()) then
    ns.Print(NO_ROOM)
    showRefused(p)
    return
  end
  setDraft(p, new)
end

local function buildHint(p, card)
  local hint = CreateFrame("Frame", nil, card)
  hint:SetHeight(38)
  p.Hint = hint
  p.Pill = W.IntentBadge(hint)
  p.Pill:Hide()
  p.Tip = W.Text(hint, "meta", "", "LEFT", "warning")
  p.Tip:SetHeight(14)
  p.Tip:SetWordWrap(false)
  p.Tip:Hide()
  p.TagChips = {}
  for i, c in ipairs(CHIPS) do
    local chip = W.Button(hint, "+ " .. c.tag, "secondary", c.width, 20)
    -- AD-14 3.2: small font and 3 px label insets so the labels never clip. Never SetVariant / SetLook a chip.
    if chip.SetNormalFontObject and _G.GameFontNormalSmall then chip:SetNormalFontObject(_G.GameFontNormalSmall) end
    if chip.SetHighlightFontObject and _G.GameFontHighlightSmall then
      chip:SetHighlightFontObject(_G.GameFontHighlightSmall)
    end
    if chip.Label then
      chip.Label:ClearAllPoints()
      chip.Label:SetPoint("LEFT", chip, "LEFT", 3, 0)
      chip.Label:SetPoint("RIGHT", chip, "RIGHT", -3, 0)
    end
    chip:SetScript("OnClick", function() onTagChip(p, c.tag) end)
    chip:Hide()
    p.TagChips[i] = chip
  end
end

-- One row: pill / tip left, chips right. Two rows: pill / tip above the chips.
local function layoutHint(p)
  local hint, one = p.Hint, p.oneRow
  p.Pill:ClearAllPoints()
  p.Pill:SetPoint(one and "LEFT" or "TOPLEFT", hint, one and "LEFT" or "TOPLEFT", 0, 0)
  local total = -CHIP_GAP
  for _, c in ipairs(CHIPS) do total = total + c.width + CHIP_GAP end
  local x = 0
  for i, c in ipairs(CHIPS) do
    local chip = p.TagChips[i]
    chip:ClearAllPoints()
    if one then
      chip:SetPoint("TOPLEFT", hint, "TOPRIGHT", x - total, 0)
    else
      chip:SetPoint("TOPLEFT", hint, "TOPLEFT", x, -18)
    end
    chip:SetSize(c.width, one and 18 or 20)
    x = x + c.width + CHIP_GAP
  end
  p.Tip:ClearAllPoints()
  if one then
    p.Tip:SetPoint("LEFT", hint, "LEFT", 0, 0)
    p.Tip:SetPoint("RIGHT", p.TagChips[1], "LEFT", -6, 0)
  else
    p.Tip:SetPoint("TOPLEFT", hint, "TOPLEFT", 0, 0)
    p.Tip:SetPoint("RIGHT", hint, "RIGHT", 0, 0)
  end
  renderHint(p)
end

----------------------------------------------------------------------
-- Draft save path (typing and programmatic writes)
----------------------------------------------------------------------
-- Autosave: the campaign posts the saved template text, so the preview == what will be sent.
function commitDraft(p)
  clearRefused(p)
  local T = Advertiser.Templates
  local text = boxText()
  local id = T.ActiveId()
  if id then T.Save(id, text)
  elseif Util.Trim(text) ~= "" then T.New("Ad", text) end
  if Advertiser.IsRunning() then Advertiser.Check() end
  refreshPreview(p); refreshCounter(p); refreshStatus(p); refreshActionBar(p)
  refreshTemplateWidgets(p)
  refreshHint(p)
end

-- Saves itself instead of relying on OnTextChanged; a late event only saves the same text again.
function setDraft(p, text)
  suppressText = true
  editBox:SetText(text)
  suppressText = false
  commitDraft(p)
end

----------------------------------------------------------------------
-- Source Browser: list state + data flow (zone 2)
----------------------------------------------------------------------
local function setBrowserHeader(p, entry)
  local right = ""
  if entry then
    if entry.kind == "PROFESSION" then
      right = entry.scanned and (entry.name .. " " .. MIDDOT .. " " .. entry.count .. " recipes") or entry.name
    elseif entry.kind == "SERVICES" then
      right = "Class Services"
    else
      right = "Bag Items " .. MIDDOT .. " " .. entry.count .. " items"
    end
  end
  p.Browser.RightText:SetText(right)
end

local function setSearchPlaceholder(p, entry)
  local ph = p.Search.Placeholder
  if not (ph and entry) then return end
  if entry.kind == "PROFESSION" then
    ph:SetText(("Search %d %s recipes..."):format(entry.count, entry.name))
  elseif entry.kind == "SERVICES" then
    ph:SetText("Search class services...")
  else
    ph:SetText("Search bag items...")
  end
end

-- Overlay for the three non-list states (unscanned / no results / empty bags).
local function showState(p, kind, entry)
  local st = p.State
  if not kind then st:Hide(); return end
  st.Button:Hide()
  st.Icon:Hide()
  W.Paint(st, CLEAR, CLEAR)        -- the state lives inside the list well: no second box
  W.SetColor(st.Title, "textMuted")
  if kind == "UNSCANNED" then
    W.Paint(st, CLEAR, "warning")
    W.SetColor(st.Title, "warning")
    st.Title:SetText("Open your " .. entry.name .. " window once to scan")
    st.Body:SetText("TradeChatUI reads your recipes when the profession window opens.")
  elseif kind == "NORESULTS" then
    st.Icon:Show()
    local what = entry.kind == "PROFESSION" and (entry.name .. " recipes")
      or (entry.kind == "SERVICES" and "class services" or "bag items")
    st.Title:SetText("No " .. what .. " match \"" .. query .. "\"")
    st.Body:SetText("Try a different search.")
    st.Button:Show()
  else
    st.Title:SetText("No items scanned in your bags yet")
    st.Body:SetText("")
  end
  st:Show()
end

local function refreshList(p, keepPosition)
  local entry = currentEntry()
  setBrowserHeader(p, entry)
  setSearchPlaceholder(p, entry)
  local items = {}
  local state
  if not entry then
    state = nil
  elseif not entry.scanned then
    state = "UNSCANNED"
  else
    for _, r in ipairs(ns.AdSources.Filter(getRows(entry.key), query)) do items[#items + 1] = r end
    if #items == 0 then
      state = (query ~= "") and "NORESULTS" or "EMPTY"
    end
  end
  showState(p, state, entry)
  if p.Legend then p.Legend:SetShown(entry ~= nil and entry.kind == "PROFESSION") end
  local dp = CreateDataProvider(items)
  p.ScrollBox:SetDataProvider(dp, keepPosition and ScrollBoxConstants and ScrollBoxConstants.RetainScrollPosition or nil)
end

local function paintChip(chip)
  local active = chip.key == sourceKey
  if active then
    W.Paint(chip, "bg3", { C.trimQuiet[1], C.trimQuiet[2], C.trimQuiet[3], 0.7 })  -- soft: lit gradient + underline, no gold ring
    W.SetColor(chip.Name, "labelActive")
  elseif chip.hover then
    W.Paint(chip, "bg1", HOVER_EDGE)                -- hover edge #B8962E
    W.SetColor(chip.Name, chip.unscanned and "textDisabled" or "text")
  else
    W.Paint(chip, "bg0", "trimQuiet")               -- dark recess, bronze edge
    W.SetColor(chip.Name, chip.unscanned and "textDisabled" or "textMuted")
  end
  chip.Lit:SetShown(active)
  chip.Underline:SetShown(active)
  chip.Icon:SetVertexColor(1, 1, 1, chip.unscanned and 0.55 or 1)
end

-- 30 px slot-framed icon (UI-Quickslot2 edge + W.SafeIcon). Never a coloured square: a bad path shows "?".
local function newSlotIcon(parent, size)
  local slot = parent:CreateTexture(nil, "ARTWORK")
  slot:SetTexture(SLOT_ART)
  slot:SetTexCoord(0.14, 0.86, 0.14, 0.86)
  local icon = parent:CreateTexture(nil, "ARTWORK", nil, 1)
  icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)
  slot:SetPoint("CENTER", icon, "CENTER", 0, 0)
  slot:SetSize(size + 8, size + 8)
  icon:SetSize(size, size)
  return icon, slot
end

local function sizeSlotIcon(icon, slot, size)
  icon:SetSize(size, size)
  slot:SetSize(size + 8, size + 8)
end

-- Option C capsule model: real count (99+ via W.CountBadge), em dash while unscanned, "0" for an empty scanned source.
function AdvertisePage.ChipBadgeModel(entry, active)
  if not entry.scanned then
    return { count = 1, textOverride = EMDASH, active = active and true or false, unseen = false }
  end
  local n = tonumber(entry.count) or 0
  if n <= 0 then
    return { count = 1, textOverride = "0", active = active and true or false, unseen = false }
  end
  return { count = n, textOverride = nil, active = active and true or false, unseen = active and true or false }
end

local function paintChipBadge(chip, e)
  local b = chip.Badge
  local m = AdvertisePage.ChipBadgeModel(e, e.key == sourceKey)
  b:SetCount(m.count, m.unseen)
  b:SetActiveTab(m.active)
  if m.textOverride then
    b.Text:SetText(m.textOverride)
    b:SetWidth(W.CountWidth(b.Text:GetStringWidth() or 0))
  end
end

local function selectSource(p, key)
  sourceKey = key
  rowsCache[key] = nil     -- rebuilt on chip change (BR-5 / 6.3)
  for _, chip in ipairs(p.Chips) do
    if chip:IsShown() then paintChip(chip); paintChipBadge(chip, chip.entry) end
  end
  refreshList(p)
end

-- Grid of chips + search + list well anchors; depends only on the Browser width and compact flags.
local function layoutBrowser(p)
  local card = p.Browser
  local w = card:GetWidth()
  if not w or w <= 0 then w = p.compactW and 340 or 482 end
  local colW = math.floor((w - 6) / 2)
  local chipH = p.compactH and 34 or 40
  local iconSz = p.compactH and 26 or 30
  local n = #chipList
  for i, chip in ipairs(p.Chips) do
    if i <= n then
      local row, col = math.floor((i - 1) / 2), (i - 1) % 2
      chip:ClearAllPoints()
      chip:SetPoint("TOPLEFT", card, "TOPLEFT", col * (colW + 6), -(34 + row * (chipH + 4)))
      chip:SetSize(colW, chipH)
      sizeSlotIcon(chip.Icon, chip.Slot, iconSz)
    end
  end
  local nrows = math.ceil(n / 2)
  local top = 34 + (nrows > 0 and (nrows * chipH + (nrows - 1) * 4 + 6) or 0)
  local sh = p.compactH and 26 or 30
  p.Search:ClearAllPoints()
  p.Search:SetPoint("TOPLEFT", card, "TOPLEFT", 0, -top)
  p.Search:SetSize(w, sh)
  p.Well:ClearAllPoints()
  p.Well:SetPoint("TOPLEFT", p.Search, "BOTTOMLEFT", 0, -6)
  p.Well:SetPoint("BOTTOMRIGHT", card, "BOTTOMRIGHT", 0, 0)
  local extent = p.compactH and 38 or 46
  if p.View and p.extent ~= extent then
    p.extent = extent
    p.View:SetElementExtent(extent)
    if p.ScrollBox.FullUpdate then pcall(p.ScrollBox.FullUpdate, p.ScrollBox) end
  end
end

-- Rebuild chip frames from the profile (pooled), keep the session selection when it still exists.
local function refreshChips(p)
  chipList = ns.AdSources.List(ns.C(), servicesFor)
  if not currentEntry() then sourceKey = ns.AdSources.DefaultKey(chipList) end
  for i, e in ipairs(chipList) do
    local chip = p.Chips[i]
    if not chip then
      chip = W.NewFrame(p.Browser, "Button")
      chip.Lit = chip:CreateTexture(nil, "BACKGROUND", nil, 1)       -- selected: lit gradient (tab-active idiom)
      chip.Lit:SetPoint("TOPLEFT", chip, "TOPLEFT", 2, -2)
      chip.Lit:SetPoint("BOTTOMRIGHT", chip, "BOTTOMRIGHT", -2, 2)
      local lit = C.tabActTop
      local ok = chip.Lit.SetGradient and CreateColor and pcall(chip.Lit.SetGradient, chip.Lit, "VERTICAL",
        CreateColor(C.tabActBot[1], C.tabActBot[2], C.tabActBot[3], 1), CreateColor(lit[1], lit[2], lit[3], 1))
      if not ok then chip.Lit:SetColorTexture(C.tabActMid[1], C.tabActMid[2], C.tabActMid[3], 1) end
      chip.Lit:Hide()
      chip.Underline = chip:CreateTexture(nil, "OVERLAY")             -- selected: crisp 2 px bronze-gold underline (W.Segmented idiom)
      chip.Underline:SetColorTexture(C.gold[1], C.gold[2], C.gold[3], 0.85)
      chip.Underline:SetHeight(2)
      chip.Underline:SetPoint("BOTTOMLEFT", chip, "BOTTOMLEFT", 8, 1)
      chip.Underline:SetPoint("BOTTOMRIGHT", chip, "BOTTOMRIGHT", -8, 1)
      chip.Underline:Hide()
      chip.Icon, chip.Slot = newSlotIcon(chip, 30)
      chip.Icon:SetPoint("LEFT", chip, "LEFT", 9, 0)
      chip.Badge = W.CountBadge(chip)
      chip.Badge:SetPoint("RIGHT", chip, "RIGHT", -8, 0)
      chip.Name = W.Text(chip, "heading", "", "LEFT", "textMuted")
      chip.Name:SetPoint("LEFT", chip.Icon, "RIGHT", 10, 0)
      chip.Name:SetPoint("RIGHT", chip.Badge, "LEFT", -6, 0)
      chip.Name:SetWordWrap(false)
      chip:SetScript("OnEnter", function(self) self.hover = true; paintChip(self) end)
      chip:SetScript("OnLeave", function(self) self.hover = false; paintChip(self) end)
      chip:SetScript("OnClick", function(self) selectSource(p, self.key) end)
      p.Chips[i] = chip
    end
    chip.key, chip.unscanned, chip.entry = e.key, not e.scanned, e
    chip.Name:SetText(e.name)                 -- e.label ("Name (n)") stays intact for the model; the count is the badge
    W.SafeIcon(chip.Icon, e.icon or "Interface\\Icons\\INV_Misc_QuestionMark")
    chip:Show()
    paintChip(chip)
    paintChipBadge(chip, e)
  end
  for i = #chipList + 1, #p.Chips do p.Chips[i]:Hide() end
  layoutBrowser(p)
end

local function refreshBrowser(p)
  if not p then return end
  refreshChips(p)
  refreshList(p, true)
end

----------------------------------------------------------------------
-- Pooled list row (ScrollBox initializer). Built once per recycled frame.
----------------------------------------------------------------------
local function rowHover(row, on)
  row.hover = on
  if row.Art then row.Art.SetHover(on) end
  if not on then
    if GameTooltip and GameTooltip:IsOwned(row) then GameTooltip:Hide() end
    return
  end
  local d = row.data
  if d and d.header then
    if GameTooltip then
      local title, body = AdvertisePage.HeaderTooltip(d)
      GameTooltip:SetOwner(row, "ANCHOR_RIGHT")
      GameTooltip:SetText(title, 1, 0.82, 0)
      GameTooltip:AddLine(body, 0.95, 0.9, 0.81, true)
      GameTooltip:Show()
    end
  elseif d and d.link and W.ShowLinkTooltip(row, "ANCHOR_RIGHT", d.link) then
    local line = AdvertisePage.DifficultyLine(d.difficulty)
    if line then GameTooltip:AddLine(line, 0.95, 0.9, 0.81, true) end
    GameTooltip:Show()
  end
end

local function insertRow(d)
  if d and d.header then
    local r = AdvertisePage.ResolveHeader(d)   -- may refresh the list: only locals are used from here on
    if insertIntoBox(r.insert, r.tag) and r.linkState == "CAPTURE" and not hinted[r.profession] then
      hinted[r.profession] = true
      ns.Print("Open your " .. r.profession .. " window once to make this a clickable link.")
    end
    return
  end
  -- Uncached item (fallback link has no colour code) never inserts until item info loads.
  if d and d.insert and not (d.link and d.link:find("|Hitem:", 1, true) and not d.link:find("|c", 1, true)) then insertIntoBox(d.insert, d.tag) end
end

local function buildSourceRow(row)
  row.built = true
  row.Icon, row.Slot = newSlotIcon(row, 30)
  row.Icon:SetPoint("LEFT", row, "LEFT", 8, 0)
  row.Add = W.SquareButton(row, "+", 26)
  row.Add:SetPoint("RIGHT", row, "RIGHT", -8, 0)
  W.AttachTooltip(row.Add, "Insert into ad", nil, "ANCHOR_TOP")
  -- 9 px difficulty dot with its own small hit area (a texture cannot take a tooltip)
  row.PipHit = CreateFrame("Frame", nil, row)
  row.PipHit:SetSize(16, 16)
  row.PipHit:SetPoint("RIGHT", row.Add, "LEFT", -8, 0)
  row.PipHit:EnableMouse(true)
  row.Pip = W.Dot(row.PipHit, 9)
  row.Pip:SetPoint("CENTER", row.PipHit, "CENTER", 0, 0)
  row.PipHit:SetScript("OnEnter", function(self)
    local d = row.data
    local line = d and AdvertisePage.DifficultyLine(d.difficulty)
    if line and GameTooltip then
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
      GameTooltip:SetText(line, 0.95, 0.9, 0.81, 1, true)
      GameTooltip:Show()
    end
  end)
  row.PipHit:SetScript("OnLeave", function(self)
    if GameTooltip and GameTooltip:IsOwned(self) then GameTooltip:Hide() end
  end)
  row.Count = W.Text(row, "caption", "", "RIGHT", "textMuted")
  row.Count:SetPoint("RIGHT", row.Add, "LEFT", -10, 0)
  row.Name = W.Text(row, "body", "", "LEFT")
  row.Name:SetWordWrap(false)
  row:SetScript("OnEnter", function(self) rowHover(self, true) end)
  row:SetScript("OnLeave", function(self) rowHover(self, false) end)
  row.Add:HookScript("OnEnter", function() rowHover(row, true) end)
  row.Add:HookScript("OnLeave", function() rowHover(row, false) end)
  row.Add:SetScript("OnClick", function() insertRow(row.data) end)
  row:SetScript("OnClick", function(self) insertRow(self.data) end)
  W.RowArt(row, { wash = false })        -- hover wash + divider (no personal-match accent on this page)
end

function AdvertisePage.InitSourceRow(row, d)
  if not row.built then buildSourceRow(row) end
  row.data = d
  rowHover(row, false)
  local uncached = d.link and d.link:find("|Hitem:", 1, true) and not d.link:find("|c", 1, true)
  if uncached then row.Add:Disable() else row.Add:Enable() end
  local compact = page and page.compactH
  sizeSlotIcon(row.Icon, row.Slot, compact and 26 or 30)
  row.Name:SetText(d.name or "")
  if d.header then W.SetColor(row.Name, "textMuted") elseif d.rid then row.Name:SetTextColor(1, 0.816, 0, 1) else W.SetColor(row.Name, "text") end
  if d.header then
    W.SafeIcon(row.Icon, CHAT_ICON)
  else
    local entry = currentEntry()
    W.SafeIcon(row.Icon, d.icon or (entry and entry.icon) or "Interface\\Icons\\INV_Misc_QuestionMark")
  end
  row.Name:ClearAllPoints()
  row.Name:SetPoint("LEFT", row.Icon, "RIGHT", 10, 0)
  local diff = tonumber(d.difficulty)
  if d.count then
    row.Count:SetText("x" .. d.count)
    row.Count:Show()
    row.PipHit:Hide()
    row.Name:SetPoint("RIGHT", row.Count, "LEFT", -8, 0)
  elseif diff and DIFF_TOKEN[diff] then
    row.Count:Hide()
    row.Pip:SetToken(DIFF_TOKEN[diff])
    row.PipHit:Show()
    row.Name:SetPoint("RIGHT", row.PipHit, "LEFT", -8, 0)
  else
    row.Count:Hide()
    row.PipHit:Hide()
    row.Name:SetPoint("RIGHT", row.Add, "LEFT", -8, 0)
  end
end

----------------------------------------------------------------------
-- Live helpers
----------------------------------------------------------------------
local function refreshAll(p)
  if not p then return end
  refreshTemplateWidgets(p)
  refreshBrowser(p)
  refreshPreview(p)
  refreshCounter(p)
  refreshStatus(p)
  refreshActionBar(p)
  refreshHint(p)
end

local function loadActiveIntoBox()
  if not editBox then return end
  if page then clearRefused(page) end
  suppressText = true
  editBox:SetText(Advertiser.GetText())
  suppressText = false
end

----------------------------------------------------------------------
-- Name prompt (New / Rename / Save as)
----------------------------------------------------------------------
local function buildPrompt(p)
  -- AD-11 3.1: an invisible page-area blocker on the MODAL tier holds the card; hiding any ancestor dismisses it.
  local host = W.Overlay(p, "MODAL", { dismissOnHide = true })
  host:SetAllPoints(p)
  local card = W.Card(host, "")
  card:SetSize(320, 104)
  card:SetPoint("CENTER", host, "CENTER", 0, 0)
  card:EnableMouse(true)
  host.Card, host.Heading = card, card.Heading
  host.Heading:SetText("Template name")
  host.Box = W.EditBox(card, 290, 26, "Name")
  host.Box:SetPoint("TOPLEFT", card, "TOPLEFT", 14, -38)
  host.Box:SetMaxLetters(40)
  host.Box.isOverlayInput = true
  host.Ok = W.Button(card, "OK", "primary", 80, 24)
  host.Ok:SetPoint("BOTTOMRIGHT", card, "BOTTOMRIGHT", -14, 10)
  host.Cancel = W.Button(card, "Cancel", "normal", 80, 24)
  host.Cancel:SetPoint("RIGHT", host.Ok, "LEFT", -8, 0)
  local function confirm()
    local name = host.Box:GetText()
    local T = Advertiser.Templates
    if host.mode == "NEW" then
      T.New(name, "")
      loadActiveIntoBox()
    elseif host.mode == "SAVEAS" then
      T.New(name, boxText())
      loadActiveIntoBox()
    elseif host.mode == "RENAME" then
      local id = T.ActiveId()
      if id then T.Rename(id, name) end
    end
    host:Hide()
    refreshAll(page)
  end
  host.Ok:SetScript("OnClick", confirm)
  host.Cancel:SetScript("OnClick", function() host:Hide() end)
  host.Box:SetScript("OnEnterPressed", confirm)
  host.Box:SetScript("OnEscapePressed", function() host:Hide() end)
  p.Prompt = host
end

local function openPrompt(p, mode, preset)
  p.Prompt.mode = mode
  p.Prompt.Box:SetText(preset or "")
  p.Prompt:Show()
  p.Prompt.Box:SetFocus()
end

----------------------------------------------------------------------
-- Zone 1: Templates strip
----------------------------------------------------------------------
local function openTemplateMenu(p)
  if GameTooltip then GameTooltip:Hide() end   -- AD-11: the dropdown's own tooltip must not stay over the menu
  local list = Advertiser.Templates.List()
  local function saveAs() openPrompt(p, "SAVEAS", "Template " .. ((ns.C().nextTemplateId) or 1)) end
  local menu = rawget(_G, "MenuUtil")
  if menu and menu.CreateContextMenu then
    local ok = pcall(menu.CreateContextMenu, p.Dropdown, function(_, root)
      for _, t in ipairs(list) do
        root:CreateRadio(t.name, function() return Advertiser.Templates.ActiveId() == t.id end, function()
          Advertiser.Templates.SetActive(t.id)
          loadActiveIntoBox()
          refreshAll(p)
        end)
      end
      if #list > 0 and root.CreateDivider then root:CreateDivider() end
      root:CreateButton("New from current text...", saveAs)   -- G-9 / O-6: the only Save-as entry point
    end)
    if ok then return end
  end
  -- fallback: no MenuUtil -> save-as when empty, else cycle to the next template
  if #list == 0 then saveAs(); return end
  local cur = Advertiser.Templates.ActiveId()
  local nextT = list[1]
  for i, t in ipairs(list) do if t.id == cur then nextT = list[(i % #list) + 1] end end
  Advertiser.Templates.SetActive(nextT.id)
  loadActiveIntoBox()
  refreshAll(p)
end

local function buildStrip(p)
  -- Level 0 (no card): label, dropdown, New / Rename / Delete, primary Save right-anchored, hairline below.
  local strip = CreateFrame("Frame", nil, p)
  strip:SetPoint("TOPLEFT", p, "TOPLEFT", 0, 0)
  strip:SetPoint("TOPRIGHT", p, "TOPRIGHT", 0, 0)
  strip:SetHeight(40)
  p.Strip = strip
  strip.Hair = strip:CreateTexture(nil, "ARTWORK")
  strip.Hair:SetColorTexture(C.trimQuiet[1], C.trimQuiet[2], C.trimQuiet[3], 0.55)
  strip.Hair:SetHeight(1)
  strip.Hair:SetPoint("BOTTOMLEFT", strip, "BOTTOMLEFT", 0, 0)
  strip.Hair:SetPoint("BOTTOMRIGHT", strip, "BOTTOMRIGHT", 0, 0)

  p.StripLabel = W.Text(strip, "heading", "Saved templates", "LEFT")
  p.StripLabel:SetPoint("LEFT", strip, "LEFT", 0, 2)
  p.StripLabel:SetWidth(100)
  p.HeaderLead = p.StripLabel   -- AD-10: medallion header clearance

  p.Dropdown = W.Dropdown(strip, 330, 30)
  p.Dropdown:SetPoint("LEFT", p.StripLabel, "RIGHT", 8, 0)
  p.DropText = p.Dropdown        -- :SetText("name") lands in the dropdown text
  p.Dropdown:SetScript("OnClick", function() openTemplateMenu(p) end)
  W.AttachTooltip(p.Dropdown, "Template", "Pick the saved template you are editing, or save the current text as a new one.")

  p.New = W.Button(strip, "New", "secondary", 56, 30)
  p.New:SetPoint("LEFT", p.Dropdown, "RIGHT", 8, 0)
  p.Rename = W.Button(strip, "Rename", "secondary", 74, 30)
  p.Rename:SetPoint("LEFT", p.New, "RIGHT", 6, 0)
  p.Delete = W.Button(strip, "Delete", "destructive", 70, 28)
  p.Delete:SetPoint("LEFT", p.Rename, "RIGHT", 6, 0)
  p.Save = W.Button(strip, "Save", "primary", 104, 30)
  p.Save:SetPoint("RIGHT", strip, "RIGHT", 0, 0)
  p.SavedNote = W.Text(strip, "caption", "", "RIGHT", "positive")
  p.SavedNote:SetPoint("RIGHT", p.Save, "LEFT", -8, 0)

  p.New:SetScript("OnClick", function() openPrompt(p, "NEW", "") end)
  p.Rename:SetScript("OnClick", function()
    local t = Advertiser.Templates.Active()
    if t then openPrompt(p, "RENAME", t.name) end
  end)
  local deleteToken = 0
  p.Delete:SetScript("OnClick", function()
    local id = Advertiser.Templates.ActiveId()
    if not id then return end
    if p.Delete.confirming then
      p.Delete.confirming = false
      p.Delete:SetText("Delete")
      Advertiser.Templates.Delete(id)
      loadActiveIntoBox()
      refreshAll(p)
    else
      p.Delete.confirming = true
      p.Delete:SetText("Confirm?")
      deleteToken = deleteToken + 1
      local token = deleteToken
      if C_Timer and C_Timer.After then
        C_Timer.After(4, function()
          if token == deleteToken and p.Delete.confirming then p.Delete.confirming = false; p.Delete:SetText("Delete") end
        end)
      end
    end
  end)
  W.AttachTooltip(p.Delete, "Delete template", "Click twice to confirm. Deletes the template you are editing.")
  p.Save:SetScript("OnClick", function()
    local T = Advertiser.Templates
    local id = T.ActiveId()
    if id then T.Save(id, boxText()) else T.New("Ad", boxText()) end
    p.SavedNote:SetText("Saved")
    if C_Timer and C_Timer.After then
      C_Timer.After(2, function() if p.SavedNote:GetText() == "Saved" then p.SavedNote:SetText("") end end)
    end
    refreshAll(p)
  end)
end

----------------------------------------------------------------------
-- Zone 2: Source Browser
----------------------------------------------------------------------
local function buildBrowser(p)
  -- Level 0 (no card): heading + muted meta + 1.5 px gold underline, chips, search, list well.
  local card = CreateFrame("Frame", nil, p)
  card:SetPoint("TOPLEFT", p.Strip, "BOTTOMLEFT", 0, -8)
  card:SetPoint("BOTTOMRIGHT", p.Composer, "BOTTOMLEFT", -12, 0)
  card.Heading = W.Text(card, "pageTitle", "Source Browser", "LEFT")
  card.Heading:SetPoint("TOPLEFT", card, "TOPLEFT", 0, 0)
  card.RightText = W.Text(card, "meta", "", "RIGHT", "textMuted")
  card.RightText:SetPoint("BOTTOMRIGHT", card, "TOPRIGHT", 0, -20)
  card.Rule = card:CreateTexture(nil, "ARTWORK")
  card.Rule:SetColorTexture(C.trim[1], C.trim[2], C.trim[3], 0.9)
  card.Rule:SetHeight(1.5)
  card.Rule:SetPoint("TOPLEFT", card, "TOPLEFT", 0, -24)
  card.Rule:SetPoint("TOPRIGHT", card, "TOPRIGHT", 0, -24)
  p.Browser = card
  p.Chips = {}

  -- search: recessed W.Search (magnifier + clear (x)), 0.15 s debounce as in FeedPage
  local box = W.Search(card, 100, 30, "Search...")
  box:SetMaxLetters(60)
  local token = 0
  box:HookScript("OnTextChanged", function(self)
    local raw = self:GetText() or ""
    token = token + 1
    local mine = token
    local function apply()
      if mine ~= token then return end
      query = raw
      refreshList(p)
    end
    if C_Timer and C_Timer.After then C_Timer.After(SEARCH_DEBOUNCE, apply) else apply() end
  end)
  p.Search = box

  -- list well (W.Inset) holding the ScrollBox + MinimalScrollBar, the state overlay, and the legend footer
  local well = W.Inset(card)
  p.Well = well
  p.ScrollBox = CreateFrame("Frame", nil, well, "WowScrollBoxList")
  p.ScrollBox:SetPoint("TOPLEFT", well, "TOPLEFT", 4, -4)
  p.ScrollBox:SetPoint("BOTTOMRIGHT", well, "BOTTOMRIGHT", -18, 28)
  p.ScrollBar = CreateFrame("EventFrame", nil, well, "MinimalScrollBar")
  p.ScrollBar:SetWidth(8)
  p.ScrollBar:SetPoint("TOPRIGHT", well, "TOPRIGHT", -6, -6)
  p.ScrollBar:SetPoint("BOTTOMRIGHT", well, "BOTTOMRIGHT", -6, 30)
  p.View = CreateScrollBoxListLinearView(0, 0, 0, 0, 0)
  p.extent = 46
  p.View:SetElementExtent(46)
  p.View:SetElementInitializer("Button", AdvertisePage.InitSourceRow)
  ScrollUtil.InitScrollBoxListWithScrollBar(p.ScrollBox, p.ScrollBar, p.View)

  -- footer: difficulty dot legend (X-7), real dot textures
  local foot = CreateFrame("Frame", nil, well)
  foot:SetHeight(24)
  foot:SetPoint("BOTTOMLEFT", well, "BOTTOMLEFT", 6, 3)
  foot:SetPoint("BOTTOMRIGHT", well, "BOTTOMRIGHT", -6, 3)
  foot.Line = foot:CreateTexture(nil, "ARTWORK")
  foot.Line:SetColorTexture(C.trimQuiet[1], C.trimQuiet[2], C.trimQuiet[3], 0.45)
  foot.Line:SetHeight(1)
  foot.Line:SetPoint("TOPLEFT", foot, "TOPLEFT", 0, 0)
  foot.Line:SetPoint("TOPRIGHT", foot, "TOPRIGHT", 0, 0)
  local lead = W.Text(foot, "meta", "Skill-up:", "LEFT", "textMuted")
  lead:SetPoint("LEFT", foot, "LEFT", 2, -1)
  local prev = lead
  for d = 0, 3 do
    local dot = W.Dot(foot, 9)
    dot:SetToken(DIFF_TOKEN[d])
    dot:SetPoint("LEFT", prev, "RIGHT", d == 0 and 10 or 12, 0)
    local lbl = W.Text(foot, "meta", LEGEND_NAME[d], "LEFT", "textMuted")
    lbl:SetPoint("LEFT", dot, "RIGHT", 4, 0)
    prev = lbl
  end
  p.Legend = foot

  -- state overlay (unscanned / no results / empty bags) lives inside the well
  local st = W.NewFrame(well)
  st:SetFrameLevel(p.ScrollBox:GetFrameLevel() + 5)
  st:SetPoint("TOPLEFT", p.ScrollBox, "TOPLEFT", 0, 0)
  st:SetPoint("BOTTOMRIGHT", well, "BOTTOMRIGHT", -4, 28)
  st:EnableMouse(true)
  st.Icon = st:CreateTexture(nil, "ARTWORK")
  st.Icon:SetSize(24, 24)
  st.Icon:SetPoint("TOP", st, "TOP", 0, -16)
  st.Icon:SetTexture(W.TEX.search)
  st.Icon:SetVertexColor(C.textMuted[1], C.textMuted[2], C.textMuted[3], 1)
  st.Title = W.Text(st, "body", "", "CENTER", "textMuted")
  st.Title:SetPoint("TOPLEFT", st, "TOPLEFT", 12, -46)
  st.Title:SetPoint("TOPRIGHT", st, "TOPRIGHT", -12, -46)
  st.Body = W.Text(st, "caption", "", "CENTER", "textMuted")
  st.Body:SetPoint("TOPLEFT", st.Title, "BOTTOMLEFT", 0, -6)
  st.Body:SetPoint("TOPRIGHT", st.Title, "BOTTOMRIGHT", 0, -6)
  st.Button = W.Button(st, "Clear search", "secondary", 110, 26)
  st.Button:SetPoint("TOP", st.Body, "BOTTOM", 0, -10)
  st.Button:SetScript("OnClick", function() p.Search:SetText(""); p.Search:ClearFocus() end)
  st:Hide()
  p.State = st

  card:HookScript("OnSizeChanged", function() layoutBrowser(p) end)
end

----------------------------------------------------------------------
-- Zone 3: Message Composer (internal stack is tightened in C59; controls kept working here)
----------------------------------------------------------------------
local function buildSlider(p, card)
  local row = CreateFrame("Frame", nil, card)
  row:SetHeight(28)
  p.TimerRow = row
  local label = W.Text(row, "label", "Repeat every", "LEFT", "textMuted")
  label:SetPoint("LEFT", row, "LEFT", 0, 0)
  label:SetWidth(80)
  p.TimerLabel = label
  local s = W.Slider(row, Advertiser.INTERVAL_MIN, Advertiser.INTERVAL_MAX, 15, 196)
  s:SetPoint("LEFT", label, "RIGHT", 6, 0)
  p.Slider = s
  p.SliderValue = W.Text(row, "pageTitle", "3:00", "LEFT", "gold")   -- GameFontNormalLarge gold readout
  p.SliderValue:SetPoint("LEFT", s, "RIGHT", 10, 0)
  p.SliderValue:SetWidth(46)
  s:HookScript("OnValueChanged", function(self, v)
    local val = Advertiser.ClampInterval(v)
    p.SliderValue:SetText(AdvertisePage.FormatClock(val))
    if p.sliderSync then return end
    ns.DB.Set("adDefaults.interval", val)
  end)
  W.AttachTooltip(s, "Repeat interval", "1:00 to 10:00. The first post after Start is ready immediately; later posts wait this long.")
end

-- Buttons row (Start/Stop + Post Ad) and the single status block (dot, title, sub-line).
local function buildActionRow(p, card)
  local bar = CreateFrame("Frame", nil, card)
  bar:SetHeight(30)
  p.ActionBar = bar

  p.StartStop = W.Button(bar, "Start campaign", "primary", 118, 30)
  p.StartStop:SetPoint("RIGHT", bar, "RIGHT", 0, 0)
  p.StartStop:SetScript("OnClick", function()
    if Advertiser.IsRunning() then
      lastFail = nil
      Advertiser.Stop()
    else
      lastFail = nil
      Advertiser.Start()           -- FIRST_POST_IMMEDIATE: goes straight to READY (or BLOCKED)
    end
    refreshActionBar(p)
  end)
  W.AttachTooltip(p.StartStop, "Campaign", "Start: your first ad is ready to post immediately. Later ads wait the repeat interval. "
    .. "Session only: reloading the UI stops the campaign. Nothing is ever sent without your click.")

  -- Post Ad button + pulsing halo (AnimationGroup via W.Pulse; no per-frame script)
  p.PostAd = W.Button(bar, "Post Ad", "primary", 190, 30)
  p.PostAd:SetPoint("RIGHT", bar, "RIGHT", 0, 0)
  p.Halo = p.PostAd:CreateTexture(nil, "ARTWORK", nil, 7)       -- soft inner glow, inside the button (never outside)
  p.Halo:SetTexture("Interface\\Buttons\\UI-Panel-Button-Highlight")
  p.Halo:SetTexCoord(0, 0.625, 0, 0.6875)
  p.Halo:SetBlendMode("ADD")
  p.Halo:SetAllPoints(p.PostAd)
  p.Halo:Hide()
  p.Sliver = p.PostAd:CreateTexture(nil, "ARTWORK")
  p.Sliver:SetColorTexture(C.trimQuiet[1], C.trimQuiet[2], C.trimQuiet[3], 0.9)
  p.Sliver:SetHeight(3)
  p.Sliver:SetPoint("BOTTOMLEFT", p.PostAd, "BOTTOMLEFT", 1, 1)
  p.Sliver:Hide()
  p.PostAd:SetFrameLevel(bar:GetFrameLevel() + 2)
  p.PostAd:SetScript("OnClick", function()
    -- THE only send path from this tab. Synchronous inside the hardware click (BR-8).
    Advertiser.PostNow()
    refreshActionBar(p)
  end)
  W.AttachTooltip(p.PostAd, "Post Ad", function() return keybindText() .. "\nThe game requires a real click for every post." end)

  -- The one place campaign status is written (AD-05 3.11): dot + title + sub-line.
  local blk = CreateFrame("Frame", nil, card)
  blk:SetHeight(34)
  blk:EnableMouse(true)
  p.StatusBlock = blk
  p.StatusDot = W.Dot(blk, 10)
  p.StatusDot:SetPoint("TOPLEFT", blk, "TOPLEFT", 0, -5)
  p.StatusTitle = W.Text(blk, "pageTitle", "Campaign stopped", "LEFT", "text")
  p.StatusTitle:SetPoint("TOPLEFT", blk, "TOPLEFT", 16, 0)
  p.StatusTitle:SetPoint("RIGHT", blk, "RIGHT", 0, 0)
  p.StatusTitle:SetWordWrap(false)
  p.StatusSub = W.Text(blk, "meta", "", "LEFT", "textMuted")
  p.StatusSub:SetPoint("TOPLEFT", p.StatusTitle, "BOTTOMLEFT", 0, -2)
  p.StatusSub:SetPoint("RIGHT", blk, "RIGHT", 0, 0)
  p.StatusSub:SetWordWrap(true)
  if p.StatusSub.SetMaxLines then p.StatusSub:SetMaxLines(2) end
  W.AttachTooltip(blk, "Campaign status", function() return p.StatusFull ~= "" and p.StatusFull or nil end)
end

local function buildComposer(p)
  -- Level 0 (no card): heading + muted meta + 1.5 px gold underline; the edit and preview wells are level-1 siblings.
  local card = CreateFrame("Frame", nil, p)
  card:SetPoint("TOPRIGHT", p.Strip, "BOTTOMRIGHT", 0, -8)
  card:SetPoint("BOTTOMRIGHT", p, "BOTTOMRIGHT", 0, 0)
  card:SetWidth(482)
  card.Heading = W.Text(card, "pageTitle", "Message Composer", "LEFT")
  card.Heading:SetPoint("TOPLEFT", card, "TOPLEFT", 0, 0)
  card.Right = W.Text(card, "meta", "", "RIGHT", "textMuted")
  card.Right:SetPoint("BOTTOMRIGHT", card, "TOPRIGHT", 0, -20)
  card.Rule = card:CreateTexture(nil, "ARTWORK")
  card.Rule:SetColorTexture(C.trim[1], C.trim[2], C.trim[3], 0.9)
  card.Rule:SetHeight(1.5)
  card.Rule:SetPoint("TOPLEFT", card, "TOPLEFT", 0, -24)
  card.Rule:SetPoint("TOPRIGHT", card, "TOPRIGHT", 0, -24)
  p.Composer = card
  p.RightText = card.Right

  -- message edit well (multi-line; any tip or price is typed here: no separate suffix box, SC-6)
  local holder = W.Inset(card)
  holder:SetHeight(62)
  holder:SetPoint("TOPLEFT", card, "TOPLEFT", 0, -34)
  holder:SetPoint("RIGHT", card, "RIGHT", 0, 0)
  p.Holder = holder
  local ring = W.FocusRing(holder, 2)
  local box = CreateFrame("EditBox", nil, holder)
  box:SetMultiLine(true)
  box:SetAutoFocus(false)
  box:SetPoint("TOPLEFT", holder, "TOPLEFT", 8, -6)
  box:SetPoint("BOTTOMRIGHT", holder, "BOTTOMRIGHT", -8, 16)
  local fo = _G[W.FONT.body]
  if fo then box:SetFontObject(fo) end
  if box.SetMaxBytes then box:SetMaxBytes(1280) end
  box:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
  box:HookScript("OnEditFocusGained", function() ring.Show(true) end)
  box:HookScript("OnEditFocusLost", function() ring.Show(false) end)
  box:SetScript("OnTextChanged", function()
    if suppressText then return end
    commitDraft(p)
  end)
  editBox = box
  p.Box = box

  -- counter "N / 255" inside the well, bottom-right (thresholds unchanged); over-limit note bottom-left
  p.Counter = W.Text(holder, "caption", "0 / " .. MAX_VISIBLE, "RIGHT", "positive")
  p.Counter:SetPoint("BOTTOMRIGHT", holder, "BOTTOMRIGHT", -8, 4)
  p.Counter:SetHeight(12)
  p.OverNote = W.Text(holder, "caption", "", "LEFT", "negative")
  p.OverNote:SetPoint("BOTTOMLEFT", holder, "BOTTOMLEFT", 8, 4)
  p.OverNote:SetPoint("RIGHT", p.Counter, "LEFT", -8, 0)
  p.OverNote:SetHeight(12)
  p.OverNote:SetWordWrap(false)
  p.OverNote:Hide()
  local hit = CreateFrame("Frame", nil, holder)
  hit:SetPoint("BOTTOMRIGHT", holder, "BOTTOMRIGHT", -4, 2)
  hit:SetSize(80, 14)
  hit:EnableMouse(true)
  W.AttachTooltip(hit, "Visible characters", "A link counts as its shown name.")

  buildHint(p, card)

  -- %sl% hint (AD-02 10.3): ASCII "->" only; the live example is omitted when the skill is unknown.
  p.SkillHint = W.Text(card, "meta", "", "LEFT", "textMuted")
  p.SkillHint:SetPoint("TOPLEFT", p.Hint, "BOTTOMLEFT", 2, -3)
  p.SkillHint:SetPoint("RIGHT", card, "RIGHT", 0, 0)
  p.SkillHint:SetWordWrap(false)
  p.SkillHint:SetHeight(14)
  p.SkillHint:SetText(AdvertisePage.SkillHintText(Advertiser.LiveSkills().lockpicking))
  W.AttachTooltip(holder, "Message", function()
    local t = "%sl% or %skill_level% = your live skill in the profession named in this ad.\nIt is read when you post, so a rank-up needs no edit."
    if p.compactH then t = t .. "\n" .. (p.SkillHint:GetText() or "") end
    return t
  end)

  -- live preview: CHAT PREVIEW micro-label + a sibling well
  p.PreviewLabel = W.Text(card, "micro", "CHAT PREVIEW", "LEFT", "textMuted")
  p.PreviewLabel:SetHeight(12)
  local pv = W.Inset(card)
  pv:SetHeight(64)
  p.PreviewBox = pv
  local m = CreateFrame("ScrollingMessageFrame", nil, pv)
  m:SetPoint("TOPLEFT", pv, "TOPLEFT", 8, -6)
  m:SetPoint("BOTTOMRIGHT", pv, "BOTTOMRIGHT", -8, 6)
  if _G.ChatFontNormal then m:SetFontObject(_G.ChatFontNormal) end
  m:SetJustifyH("LEFT")
  m:SetFading(false)
  m:SetMaxLines(4)
  m:SetHyperlinksEnabled(true)
  m:SetScript("OnHyperlinkEnter", function(self, link) W.ShowLinkTooltip(self, "ANCHOR_CURSOR", link) end)
  m:SetScript("OnHyperlinkLeave", function() if GameTooltip then GameTooltip:Hide() end end)
  p.Preview = m

  buildSlider(p, card)

  -- spacing guardrail: [x] Wait for [N] lines  (met / n of N seen)  since my last post (not the first)
  p.Spacing = W.Checkbox(card, "Wait for", function(on)
    ns.DB.Set("adDefaults.spacingEnabled", on)
    if Advertiser.IsRunning() then Advertiser.Check() end
    refreshStatus(p); refreshActionBar(p)
  end)
  p.SpacingN = W.EditBox(card, 52, 28)
  p.SpacingN:SetPoint("LEFT", p.Spacing.Label, "RIGHT", 6, 0)
  p.SpacingN:SetNumeric(true)
  p.SpacingN:SetMaxLetters(2)
  p.SpacingN:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
  p.SpacingN:HookScript("OnEditFocusLost", function(self)
    local v = tonumber(self:GetText()) or 3
    ns.DB.Set("adDefaults.spacingLines", v)
    self:SetText(tostring((ns.G().adDefaults or {}).spacingLines or 3))
    if Advertiser.IsRunning() then Advertiser.Check() end
    refreshStatus(p); refreshActionBar(p)
  end)
  local tl = W.Text(card, "body", "lines", "LEFT")
  tl:SetPoint("LEFT", p.SpacingN, "RIGHT", 4, 0)
  p.SpacingLines = tl
  p.SpacingStatus = W.Text(card, "caption", "", "LEFT", "warning")
  p.SpacingStatus:SetPoint("LEFT", tl, "RIGHT", 10, 0)
  p.SpacingCaption = W.Text(card, "caption", "since my last post (not the first)", "LEFT", "textMuted")
  p.SpacingCaption:SetHeight(14)
  p.SpacingCaption:SetWordWrap(false)
  p.SpacingCaption:SetPoint("LEFT", p.SpacingStatus, "RIGHT", 8, 0)
  p.SpacingCaption:SetPoint("RIGHT", card, "RIGHT", 0, 0)
  W.AttachTooltip(p.Spacing, "Spacing guardrail", "Hold the ad until other players have posted this many Trade lines since your last post (1 to 10).")

  buildActionRow(p, card)
end

----------------------------------------------------------------------
-- Layout: zones + default/compact values (AD-03 6.1)
----------------------------------------------------------------------
local function relayout(p)
  local w, h = p:GetWidth() or 0, p:GetHeight() or 0
  if w <= 0 or h <= 0 then w, h = 976, 506 end
  local L = AdvertisePage.ComposerLayout(w, h)
  local compactW, compactH = L.compactW, L.compactH
  p.compactW, p.compactH = compactW, compactH
  p.oneRow, p.oneLineStatus, p.statusH = L.oneRow, L.oneLineStatus, L.statusH
  local gapH = compactW and 8 or 12
  local gapV = compactH and 6 or 8
  p.Strip:SetHeight(compactH and 36 or 40)
  p.StripLabel:SetText(compactW and "Templates" or "Saved templates")
  p.StripLabel:SetWidth(compactW and 60 or 100)
  p.Dropdown:SetWidth(compactW and 250 or 330)

  p.Composer:ClearAllPoints()
  p.Composer:SetPoint("TOPRIGHT", p.Strip, "BOTTOMRIGHT", 0, -gapV)
  p.Composer:SetPoint("BOTTOMRIGHT", p, "BOTTOMRIGHT", 0, 0)
  p.Composer:SetWidth(math.max(388, math.floor((w - gapH) / 2)))
  p.Browser:ClearAllPoints()
  p.Browser:SetPoint("TOPLEFT", p.Strip, "BOTTOMLEFT", 0, -gapV)
  p.Browser:SetPoint("BOTTOMRIGHT", p.Composer, "BOTTOMLEFT", -gapH, 0)

  -- Composer stack (AD-14 3.1, numbers from ComposerLayout). Composer height 452 at 1000x600, 258 at 760x400.
  --   y from the top: edit box, hint row, skill hint + CHAT PREVIEW label (not compactH), preview, repeat, spacing.
  --   From the bottom: action bar, with the status block above it when narrow (one line in the tight layouts).
  local cc = p.Composer
  p.Holder:ClearAllPoints()
  p.Holder:SetPoint("TOPLEFT", cc, "TOPLEFT", 0, -L.holderY)
  p.Holder:SetPoint("RIGHT", cc, "RIGHT", 0, 0)
  p.Holder:SetHeight(L.holderH)
  p.Hint:ClearAllPoints()
  p.Hint:SetPoint("TOPLEFT", p.Holder, "BOTTOMLEFT", 0, -L.hintGap)
  p.Hint:SetPoint("RIGHT", cc, "RIGHT", 0, 0)
  p.Hint:SetHeight(L.hintH)
  layoutHint(p)
  p.SkillHint:SetShown(not compactH)
  p.PreviewLabel:ClearAllPoints()
  p.PreviewBox:ClearAllPoints()
  if compactH then
    p.PreviewLabel:Hide()
    p.PreviewBox:SetPoint("TOPLEFT", p.Hint, "BOTTOMLEFT", 0, -2)
  else
    p.PreviewLabel:Show()
    p.PreviewLabel:SetPoint("TOPLEFT", p.SkillHint, "BOTTOMLEFT", -2, -4)
    p.PreviewBox:SetPoint("TOPLEFT", p.PreviewLabel, "BOTTOMLEFT", 0, -3)
  end
  p.PreviewBox:SetPoint("RIGHT", cc, "RIGHT", 0, 0)
  p.PreviewBox:SetHeight(L.previewH)
  p.TimerRow:ClearAllPoints()
  p.TimerRow:SetPoint("TOPLEFT", p.PreviewBox, "BOTTOMLEFT", 0, -L.timerGap)
  p.TimerRow:SetPoint("RIGHT", cc, "RIGHT", 0, 0)
  p.TimerRow:SetHeight(L.timerH)
  p.TimerLabel:SetText(compactW and "Every" or "Repeat every")
  p.TimerLabel:SetWidth(compactW and 34 or 80)
  p.Slider:SetWidth(compactW and 150 or 196)
  p.Spacing:ClearAllPoints()
  p.Spacing:SetPoint("TOPLEFT", p.TimerRow, "BOTTOMLEFT", 0, compactH and -2 or -4)
  p.SpacingN:SetHeight(compactH and 24 or 28)
  p.SpacingCaption:SetShown(not compactH and not compactW)
  p.SpacingStatus:SetShown(not compactH)

  -- Buttons + the single status block: beside each other when wide, status stacked above the buttons when narrow.
  p.StartStop:SetWidth(compactW and 100 or 118)
  p.PostAd:SetWidth(compactW and 176 or 190)
  p.ActionBar:ClearAllPoints()
  p.StatusBlock:ClearAllPoints()
  p.StatusBlock:SetHeight(L.statusH)
  if p.StatusSub.SetMaxLines then p.StatusSub:SetMaxLines(L.oneLineStatus and 1 or 2) end
  p.StatusSub:SetWordWrap(not L.oneLineStatus)
  if compactW then
    p.ActionBar:SetPoint("BOTTOMLEFT", cc, "BOTTOMLEFT", 0, L.barInset)
    p.ActionBar:SetPoint("BOTTOMRIGHT", cc, "BOTTOMRIGHT", 0, L.barInset)
    p.StatusBlock:SetPoint("BOTTOMLEFT", p.ActionBar, "TOPLEFT", 0, L.statusGap)
    p.StatusBlock:SetPoint("BOTTOMRIGHT", p.ActionBar, "TOPRIGHT", 0, L.statusGap)
  else
    p.ActionBar:SetPoint("BOTTOMRIGHT", cc, "BOTTOMRIGHT", 0, L.barInset)
    p.ActionBar:SetWidth(AdvertisePage.ActionBarWidth(not p.statusModel or p.statusModel.showPost, false))
    p.StatusBlock:SetPoint("BOTTOMLEFT", cc, "BOTTOMLEFT", 0, 8)
    p.StatusBlock:SetPoint("BOTTOMRIGHT", p.ActionBar, "BOTTOMLEFT", -10, -2)
  end

  layoutBrowser(p)
end

local function buildPage(container)
  local p = CreateFrame("Frame", nil, container)
  page = p
  buildStrip(p)
  buildComposer(p)
  buildBrowser(p)
  buildPrompt(p)
  relayout(p)
  p:SetScript("OnSizeChanged", function(self) relayout(self) end)

  local ticker
  function p:OnTabShown()
    p.sliderSync = true
    p.Slider:SetValue((ns.G().adDefaults or {}).interval or Advertiser.INTERVAL_DEFAULT)
    p.sliderSync = false
    p.Spacing:SetChecked((ns.G().adDefaults or {}).spacingEnabled and true or false)
    p.SpacingN:SetText(tostring((ns.G().adDefaults or {}).spacingLines or 3))
    local _, chan = Channel.Cached()
    p.RightText:SetText(chan and tostring(chan) or "Trade")
    loadActiveIntoBox()
    if p.Search:GetText() ~= query then p.Search:SetText(query) end   -- restore session query (BR-5)
    relayout(p)
    rowsCache = {}
    refreshAll(p)
    if C_Timer and C_Timer.NewTicker and not ticker then
      ticker = C_Timer.NewTicker(1, function()
        if not p:IsVisible() then return end
        -- AD-14 4.1: a skill rank change has no event; re-expand and compare.
        if Util.Trim((expandedBox())) ~= p.hintText then
          refreshPreview(p); refreshCounter(p); refreshHint(p)
        end
        refreshStatus(p); refreshActionBar(p)
      end)
    end
  end
  function p:OnTabHidden()
    if ticker then ticker:Cancel(); ticker = nil end
    if editBox then editBox:ClearFocus() end
    clearRefused(p)
    renderHint(p)
    p.Prompt:Hide()
  end
  return p
end

----------------------------------------------------------------------
-- Events
----------------------------------------------------------------------
ns.Bus:Register("TCUI_AD_STATE", AdvertisePage, function(name, info)
  if name == "FAILED" then lastFail = info and info.failReason
  elseif name == "POSTED" or name == "STOPPED" then lastFail = nil end
  if page and page:IsVisible() then refreshActionBar(page); refreshStatus(page) end
end)
ns.Bus:Register("TCUI_AD_TEMPLATES", AdvertisePage, function(kind)
  if not (page and page:IsVisible()) then return end
  if kind == "SAVE" then return end    -- already reflected by the live edit
  refreshTemplateWidgets(page)
end)
ns.Bus:Register("TCUI_CHANNEL_STATE", AdvertisePage, function()
  if page and page:IsVisible() then refreshStatus(page); refreshPreview(page) end
end)
ns.Bus:Register("TCUI_CHAT_LINE", AdvertisePage, function()
  if page and page:IsVisible() then refreshStatus(page) end
end)
ns.Bus:Register("TCUI_PROFILE_CHANGED", AdvertisePage, function()
  rowsCache = {}
  if page and page:IsVisible() then refreshBrowser(page) end
end)

----------------------------------------------------------------------
-- Shift-click link insertion: only while our edit box is focused (same hook as the Trade Chat compose bar).
----------------------------------------------------------------------
local function onInsertLink(link)
  local box = editBox
  if box and type(link) == "string" and box:IsVisible() and box:HasFocus() and fitsBox(box, link) then
    box:Insert(link)
  end
end
if rawget(_G, "hooksecurefunc") then
  local util = rawget(_G, "ChatFrameUtil")
  if type(util) == "table" and util.InsertLink then
    hooksecurefunc(util, "InsertLink", onInsertLink)
  elseif rawget(_G, "ChatEdit_InsertLink") then
    hooksecurefunc("ChatEdit_InsertLink", onInsertLink)
  end
end

if MW and MW.RegisterPage then
  MW.RegisterPage("ADVERTISE", function(container) return buildPage(container) end)
end
