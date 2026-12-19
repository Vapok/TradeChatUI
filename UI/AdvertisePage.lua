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
local HYPERLINK_KINDS = { item = true, spell = true, enchant = true, quest = true, talent = true, achievement = true, currency = true }

local page
local editBox
local suppressText = false
local sourceKey, query = nil, ""     -- session state (BR-5): persists across tab switches, never saved to the DB
local rowsCache = {}                 -- key -> AdSources.Rows(...)
local chipList = {}                  -- AdSources.List(...) snapshot
local lastFail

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

-- "Difficulty: Orange — as of your last scan" (nil when the cache has no usable value).
function AdvertisePage.DifficultyLine(d)
  local name = DIFF_NAME[tonumber(d)]
  return name and ("Difficulty: " .. name .. " " .. EMDASH .. " as of your last scan") or nil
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

local function insertIntoBox(text)
  if not (editBox and text) then return end
  editBox:SetFocus()
  editBox:Insert(text)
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
  local token = AdvertisePage.CounterToken(n)
  W.SetColor(p.Counter, token)
  local c = C[token]
  p.BarFill:SetColorTexture(c[1], c[2], c[3], 1)
  p.BarFill:SetWidth(math.max(1, p.Bar:GetWidth() * math.min(n, MAX_VISIBLE) / MAX_VISIBLE))
  p.Bar:SetShown(n <= MAX_VISIBLE)
  if n > MAX_VISIBLE then
    p.OverNote:SetText("Ad is " .. (n - MAX_VISIBLE) .. " characters too long")
    p.OverNote:Show()
    W.Paint(p.PreviewBox, "bg0", "negative")
  else
    p.OverNote:Hide()
    W.Paint(p.PreviewBox, "bg0", "line")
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

-- One status well (F11): tone + single line from the pure Advertiser.StatusLine; guard logic is untouched.
-- A pending post failure overrides the line (no retry loop; the player decides).
local function refreshStatus(p)
  local c = statusContext()
  local tone, text, key = Advertiser.StatusLine(c.state, c)
  if p.StatusWell then
    if lastFail and (c.state == "READY" or c.state == "BLOCKED" or c.state == "FAILED") then
      tone, key = "negative", "FAIL"
      text = "Post failed: " .. Advertiser.ReasonText(lastFail) .. ". Click Post Ad to try again."
    end
    local glyph = (key == "OK") and (W.InlineGlyph("check", 14, "positive") .. " ") or ""
    p.StatusText:SetText(glyph .. text)
    W.SetColor(p.StatusText, tone)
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

local function refreshActionBar(p)
  local info = Advertiser.Info()
  local running = Advertiser.IsRunning()
  p.StartStop:SetText(running and "Stop campaign" or "Start campaign")
  p.StartStop:SetVariant(running and "danger" or "primary")
  local interval = ns.G().adDefaults and ns.G().adDefaults.interval or Advertiser.INTERVAL_DEFAULT
  local m = AdvertisePage.ButtonModel(info.state, info, interval)
  -- status text
  local status
  if not running then status = "Campaign stopped"
  elseif info.state == "READY" then status = "Running " .. EMDASH .. " READY now"
  elseif info.state == "COOLING" or info.state == "POSTED" then
    status = "Running " .. EMDASH .. " next ad in " .. AdvertisePage.FormatClock(info.remaining or 0)
  elseif info.state == "BLOCKED" then status = "Running " .. EMDASH .. " blocked"
  else status = "Campaign running" end
  p.Status:SetText(status)
  -- post button
  local b = p.PostAd
  b:SetText(m.text)
  if m.enabled then b:Enable() else b:Disable() end
  if m.look == "posted" then
    W.Paint(b, "bg1", "positive"); W.SetColor(b.Label, "positive")
  elseif m.look == "blocked" then
    W.Paint(b, "bg1", "negative"); W.SetColor(b.Label, "negative")
  end
  p.Halo:SetShown(m.look == "ready")
  p.PostAd.pulsing = m.look == "ready"
  if m.progress then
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
  W.Paint(st, "bg0", "line")
  W.SetColor(st.Title, "textMuted")
  if kind == "UNSCANNED" then
    W.Paint(st, "bg0", "warning")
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
  local dp = CreateDataProvider(items)
  p.ScrollBox:SetDataProvider(dp, keepPosition and ScrollBoxConstants and ScrollBoxConstants.RetainScrollPosition or nil)
end

local function paintChip(chip)
  local active = chip.key == sourceKey
  if active then
    W.Paint(chip, "bg3", "trim")
    W.SetColor(chip.Label, "labelActive")
  elseif chip.hover then
    W.Paint(chip, "bg0", "trimQuiet")
    W.SetColor(chip.Label, chip.unscanned and "textDisabled" or "text")
  else
    W.Paint(chip, "bg0", "line")
    W.SetColor(chip.Label, chip.unscanned and "textDisabled" or "textMuted")
  end
  chip.Underline:SetShown(active)
end

local function selectSource(p, key)
  sourceKey = key
  rowsCache[key] = nil     -- rebuilt on chip change (BR-5 / 6.3)
  for _, chip in ipairs(p.Chips) do if chip:IsShown() then paintChip(chip) end end
  refreshList(p)
end

-- Grid of chips + search + list anchors; depends only on the Browser card width and compact flags.
local function layoutBrowser(p)
  local card = p.Browser
  local w = card:GetWidth()
  if not w or w <= 0 then w = p.compactW and 340 or 482 end
  local innerW = w - 24
  local colW = math.floor((innerW - 6) / 2)
  local chipH = p.compactH and 22 or 26
  local n = #chipList
  for i, chip in ipairs(p.Chips) do
    if i <= n then
      local row, col = math.floor((i - 1) / 2), (i - 1) % 2
      chip:ClearAllPoints()
      chip:SetPoint("TOPLEFT", card, "TOPLEFT", 12 + col * (colW + 6), -(34 + row * (chipH + 4)))
      chip:SetSize(colW, chipH)
    end
  end
  local nrows = math.ceil(n / 2)
  local top = 34 + (nrows > 0 and (nrows * chipH + (nrows - 1) * 4 + 6) or 0)
  local sh = p.compactH and 24 or 28
  p.Search:ClearAllPoints()
  p.Search:SetPoint("TOPLEFT", card, "TOPLEFT", 12, -top)
  p.Search:SetSize(innerW, sh)
  p.ScrollBox:ClearAllPoints()
  p.ScrollBox:SetPoint("TOPLEFT", p.Search, "BOTTOMLEFT", 0, -6)
  p.ScrollBox:SetPoint("BOTTOMRIGHT", card, "BOTTOMRIGHT", -20, 10)
  p.ScrollBar:ClearAllPoints()
  p.ScrollBar:SetPoint("TOPRIGHT", card, "TOPRIGHT", -6, -(top + sh + 6))
  p.ScrollBar:SetPoint("BOTTOMRIGHT", card, "BOTTOMRIGHT", -6, 10)
  local extent = p.compactH and 28 or 30
  if p.View and p.extent ~= extent then
    p.extent = extent
    p.View:SetElementExtent(extent)
    if p.ScrollBox.FullUpdate then pcall(p.ScrollBox.FullUpdate, p.ScrollBox) end
  end
  p.State:ClearAllPoints()
  p.State:SetPoint("TOPLEFT", p.ScrollBox, "TOPLEFT", 0, 0)
  p.State:SetPoint("BOTTOMRIGHT", card, "BOTTOMRIGHT", -12, 10)
end

-- Rebuild chip frames from the profile (pooled), keep the session selection when it still exists.
local function refreshChips(p)
  chipList = ns.AdSources.List(ns.C(), servicesFor)
  if not currentEntry() then sourceKey = ns.AdSources.DefaultKey(chipList) end
  for i, e in ipairs(chipList) do
    local chip = p.Chips[i]
    if not chip then
      chip = W.NewFrame(p.Browser, "Button")
      chip.Label = W.Text(chip, "label", "", "CENTER", "textMuted")
      chip.Label:SetPoint("LEFT", chip, "LEFT", 14, 0)
      chip.Label:SetPoint("RIGHT", chip, "RIGHT", -6, 0)
      chip.Label:SetWordWrap(false)
      chip.Tile = chip:CreateTexture(nil, "ARTWORK")      -- 12 px colour tile (trimQuiet when unscanned)
      chip.Tile:SetSize(12, 12)
      chip.Tile:SetPoint("LEFT", chip, "LEFT", 6, 0)
      chip.Underline = chip:CreateTexture(nil, "OVERLAY")
      chip.Underline:SetColorTexture(C.gold[1], C.gold[2], C.gold[3], 1)
      chip.Underline:SetHeight(2)
      chip.Underline:SetPoint("BOTTOMLEFT", chip, "BOTTOMLEFT", 1, 1)
      chip.Underline:SetPoint("BOTTOMRIGHT", chip, "BOTTOMRIGHT", -1, 1)
      chip:SetScript("OnEnter", function(self) self.hover = true; paintChip(self) end)
      chip:SetScript("OnLeave", function(self) self.hover = false; paintChip(self) end)
      chip:SetScript("OnClick", function(self) selectSource(p, self.key) end)
      p.Chips[i] = chip
    end
    chip.key, chip.unscanned = e.key, not e.scanned
    chip.Label:SetText(e.label)
    local tc = e.scanned and (W.ReasonColor(e.kind == "BAGS" and "BagItem" or (e.kind == "SERVICES" and "ClassService" or "KnownRecipe")))
      or C.trimQuiet
    chip.Tile:SetColorTexture(tc[1], tc[2], tc[3], 1)
    chip:Show()
    paintChip(chip)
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
  local c = on and C.bg3 or C.bg1
  row.Bg:SetColorTexture(c[1], c[2], c[3], 1)
  W.Paint(row.Rim, { 0, 0, 0, 0 }, on and "trim" or { 0, 0, 0, 0 })
  if not on then
    if GameTooltip and GameTooltip:IsOwned(row) then GameTooltip:Hide() end
    return
  end
  local d = row.data
  if d and d.link and GameTooltip then
    GameTooltip:SetOwner(row, "ANCHOR_RIGHT")
    local link = d.link:match("|H(.-)|h") or d.link
    if pcall(GameTooltip.SetHyperlink, GameTooltip, link) then
      local line = AdvertisePage.DifficultyLine(d.difficulty)
      if line then GameTooltip:AddLine(line, 0.95, 0.9, 0.81, true) end
      GameTooltip:Show()
    elseif GameTooltip:IsOwned(row) then
      GameTooltip:Hide()
    end
  end
end

local function buildSourceRow(row)
  row.built = true
  row.Bg = row:CreateTexture(nil, "BACKGROUND")
  row.Bg:SetAllPoints()
  row.Bg:SetColorTexture(C.bg1[1], C.bg1[2], C.bg1[3], 1)
  row.Rim = W.NewFrame(row)
  row.Rim:SetAllPoints()
  row.Rim:EnableMouse(false)
  row.Icon = row:CreateTexture(nil, "ARTWORK")
  row.Icon:SetSize(22, 22)
  row.Icon:SetPoint("LEFT", row, "LEFT", 4, 0)
  row.Add = W.Button(row, "+", "normal", 30, 22)
  row.Add:SetPoint("RIGHT", row, "RIGHT", -4, 0)
  row.Pip = W.Dot(row, 8)
  row.Pip:SetPoint("RIGHT", row.Add, "LEFT", -10, 0)
  row.Count = W.Text(row, "caption", "", "RIGHT", "textMuted")
  row.Count:SetPoint("RIGHT", row.Add, "LEFT", -10, 0)
  row.Name = W.Text(row, "body", "", "LEFT")
  row.Name:SetWordWrap(false)
  row:SetScript("OnEnter", function(self) rowHover(self, true) end)
  row:SetScript("OnLeave", function(self) rowHover(self, false) end)
  row.Add:HookScript("OnEnter", function() rowHover(row, true) end)
  row.Add:HookScript("OnLeave", function() rowHover(row, false) end)
  row.Add:SetScript("OnClick", function()
    local d = row.data
    if d and d.insert and not (d.link and d.link:find("|Hitem:", 1, true) and not d.link:find("|c", 1, true)) then insertIntoBox(d.insert) end
  end)
  row:SetScript("OnClick", function(self)
    local d = self.data
    if d and d.insert and not (d.link and d.link:find("|Hitem:", 1, true) and not d.link:find("|c", 1, true)) then insertIntoBox(d.insert) end
  end)
end

function AdvertisePage.InitSourceRow(row, d)
  if not row.built then buildSourceRow(row) end
  row.data = d
  rowHover(row, false)
  -- Uncached item (fallback link has no colour code): block + until item info loads.
  local uncached = d.link and d.link:find("|Hitem:", 1, true) and not d.link:find("|c", 1, true)
  if uncached then row.Add:Disable() else row.Add:Enable() end
  row.Name:SetText(d.name or "")
  if d.header then W.SetColor(row.Name, "textMuted") elseif d.rid then row.Name:SetTextColor(1, 0.816, 0, 1) else W.SetColor(row.Name, "text") end
  if d.icon then row.Icon:SetTexture(d.icon); row.Icon:Show() else row.Icon:Hide() end
  row.Name:ClearAllPoints()
  row.Name:SetPoint("LEFT", row.Icon, "RIGHT", 6, 0)
  local diff = tonumber(d.difficulty)
  if d.count then
    row.Count:SetText("x" .. d.count)
    row.Count:Show()
    row.Pip:Hide()
    row.Name:SetPoint("RIGHT", row.Count, "LEFT", -8, 0)
  else
    row.Count:Hide()
    if diff and DIFF_TOKEN[diff] then row.Pip:SetToken(DIFF_TOKEN[diff]); row.Pip:Show() else row.Pip:Hide() end
    row.Name:SetPoint("RIGHT", row.Pip, "LEFT", -8, 0)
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
end

local function loadActiveIntoBox()
  if not editBox then return end
  suppressText = true
  editBox:SetText(Advertiser.GetText())
  suppressText = false
end

----------------------------------------------------------------------
-- Name prompt (New / Rename / Save as)
----------------------------------------------------------------------
local function buildPrompt(p)
  local f = W.Card(p, "")
  f:SetSize(320, 104)
  f:SetPoint("CENTER", p, "CENTER", 0, 0)
  f:SetFrameLevel(p:GetFrameLevel() + 30)
  f:EnableMouse(true)
  f:Hide()
  f.Heading:SetText("Template name")
  f.Box = W.EditBox(f, 290, 26, "Name")
  f.Box:SetPoint("TOPLEFT", f, "TOPLEFT", 14, -38)
  f.Box:SetMaxLetters(40)
  f.Ok = W.Button(f, "OK", "primary", 80, 24)
  f.Ok:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -14, 10)
  f.Cancel = W.Button(f, "Cancel", "normal", 80, 24)
  f.Cancel:SetPoint("RIGHT", f.Ok, "LEFT", -8, 0)
  local function confirm()
    local name = f.Box:GetText()
    local T = Advertiser.Templates
    if f.mode == "NEW" then
      T.New(name, "")
      loadActiveIntoBox()
    elseif f.mode == "SAVEAS" then
      T.New(name, boxText())
      loadActiveIntoBox()
    elseif f.mode == "RENAME" then
      local id = T.ActiveId()
      if id then T.Rename(id, name) end
    end
    f:Hide()
    refreshAll(page)
  end
  f.Ok:SetScript("OnClick", confirm)
  f.Cancel:SetScript("OnClick", function() f:Hide() end)
  f.Box:SetScript("OnEnterPressed", confirm)
  f.Box:SetScript("OnEscapePressed", function() f:Hide() end)
  p.Prompt = f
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
  local strip = W.Card(p)
  strip:SetPoint("TOPLEFT", p, "TOPLEFT", 0, 0)
  strip:SetPoint("TOPRIGHT", p, "TOPRIGHT", 0, 0)
  strip:SetHeight(38)
  p.Strip = strip

  p.StripLabel = W.Text(strip, "label", "Saved templates", "LEFT", "textMuted")
  p.StripLabel:SetPoint("LEFT", strip, "LEFT", 12, 0)
  p.StripLabel:SetWidth(100)

  p.Dropdown = W.NewFrame(strip, "Button")
  p.Dropdown:SetSize(290, 26)
  p.Dropdown:SetPoint("LEFT", p.StripLabel, "RIGHT", 8, 0)
  W.Paint(p.Dropdown, "bg2", "line")
  p.DropText = W.Text(p.Dropdown, "body", "No template", "LEFT")
  p.DropText:SetPoint("LEFT", p.Dropdown, "LEFT", 8, 0)
  p.DropText:SetPoint("RIGHT", p.Dropdown, "RIGHT", -20, 0)
  p.DropText:SetWordWrap(false)
  local arrow = W.Text(p.Dropdown, "caption", "v", "RIGHT", "textMuted")
  arrow:SetPoint("RIGHT", p.Dropdown, "RIGHT", -8, 0)
  p.Dropdown:SetScript("OnClick", function() openTemplateMenu(p) end)
  W.AttachTooltip(p.Dropdown, "Template", "Pick the saved template you are editing, or save the current text as a new one.")

  p.New = W.Button(strip, "New", "normal", 52, 26)
  p.New:SetPoint("LEFT", p.Dropdown, "RIGHT", 8, 0)
  p.Rename = W.Button(strip, "Rename", "normal", 68, 26)
  p.Rename:SetPoint("LEFT", p.New, "RIGHT", 6, 0)
  p.Delete = W.Button(strip, "Delete", "danger", 62, 26)
  p.Delete:SetPoint("LEFT", p.Rename, "RIGHT", 6, 0)
  p.Save = W.Button(strip, "Save", "primary", 86, 26)
  p.Save:SetPoint("RIGHT", strip, "RIGHT", -12, 0)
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
  local card = W.Card(p, "Source Browser")
  card:SetPoint("TOPLEFT", p.Strip, "BOTTOMLEFT", 0, -8)
  card:SetPoint("BOTTOMRIGHT", p.Composer, "BOTTOMLEFT", -12, 0)
  card.RightText = W.Text(card, "caption", "", "RIGHT", "textMuted")
  card.RightText:SetPoint("TOPRIGHT", card, "TOPRIGHT", -14, -11)
  p.Browser = card
  p.Chips = {}

  -- search box (magnifier + clear button + 0.15 s debounce, as in FeedPage)
  local box = W.EditBox(card, 100, 28, "Search...")
  box:SetMaxLetters(60)
  box.Icon = box:CreateTexture(nil, "OVERLAY")
  box.Icon:SetSize(14, 14)
  box.Icon:SetPoint("LEFT", box, "LEFT", 7, 0)
  box.Icon:SetTexture(W.TEX.search)
  box.Icon:SetVertexColor(C.textMuted[1], C.textMuted[2], C.textMuted[3], 1)
  box:SetTextInsets(28, 26, 0, 0)
  box.Placeholder:ClearAllPoints()
  box.Placeholder:SetPoint("LEFT", box, "LEFT", 28, 0)
  box.Placeholder:SetPoint("RIGHT", box, "RIGHT", -26, 0)
  box.Placeholder:SetWordWrap(false)
  box.Clear = W.GlyphButton(box, "x", "normal", 18, 18)
  box.Clear:SetPoint("RIGHT", box, "RIGHT", -5, 0)
  box.Clear:Hide()
  box.Clear:SetScript("OnClick", function() box:SetText(""); box:ClearFocus() end)
  box:SetScript("OnEscapePressed", function(self) self:SetText(""); self:ClearFocus() end)
  local token = 0
  box:HookScript("OnTextChanged", function(self)
    local raw = self:GetText() or ""
    box.Clear:SetShown(raw ~= "")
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

  -- scrollable list
  p.ScrollBox = CreateFrame("Frame", nil, card, "WowScrollBoxList")
  p.ScrollBar = CreateFrame("EventFrame", nil, card, "MinimalScrollBar")
  p.ScrollBar:SetWidth(8)
  p.View = CreateScrollBoxListLinearView(0, 0, 0, 0, 2)
  p.extent = 30
  p.View:SetElementExtent(30)
  p.View:SetElementInitializer("Button", AdvertisePage.InitSourceRow)
  ScrollUtil.InitScrollBoxListWithScrollBar(p.ScrollBox, p.ScrollBar, p.View)

  -- state overlay (unscanned / no results / empty bags)
  local st = W.NewFrame(card)
  st:SetFrameLevel(p.ScrollBox:GetFrameLevel() + 5)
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
  st.Button = W.Button(st, "Clear search", "normal", 110, 24)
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
  local s = CreateFrame("Slider", nil, row, "BackdropTemplate")
  s:SetOrientation("HORIZONTAL")
  s:SetSize(196, 14)
  s:SetPoint("LEFT", label, "RIGHT", 4, 0)
  s:SetMinMaxValues(Advertiser.INTERVAL_MIN, Advertiser.INTERVAL_MAX)
  s:SetValueStep(15)
  if s.SetObeyStepOnDrag then s:SetObeyStepOnDrag(true) end
  W.Paint(s, "bg0", "line")
  s:SetThumbTexture("Interface\\Buttons\\WHITE8X8")
  local thumb = s:GetThumbTexture()
  if thumb then thumb:SetSize(10, 18); thumb:SetVertexColor(C.gold[1], C.gold[2], C.gold[3], 1) end
  p.Slider = s
  p.SliderValue = W.Text(row, "body", "3:00", "LEFT", "gold")
  p.SliderValue:SetPoint("LEFT", s, "RIGHT", 4, 0)
  p.SliderValue:SetWidth(32)
  s:SetScript("OnValueChanged", function(self, v)
    local val = Advertiser.ClampInterval(v)
    p.SliderValue:SetText(AdvertisePage.FormatClock(val))
    if p.sliderSync then return end
    ns.DB.Set("adDefaults.interval", val)
  end)
  W.AttachTooltip(s, "Repeat interval", "1:00 to 10:00. The first post after Start is ready immediately; later posts wait this long.")
end

local function buildActionRow(p, card)
  local bar = CreateFrame("Frame", nil, card)
  bar:SetHeight(30)
  bar:SetPoint("BOTTOMLEFT", card, "BOTTOMLEFT", 12, 10)
  bar:SetPoint("BOTTOMRIGHT", card, "BOTTOMRIGHT", -12, 10)
  p.ActionBar = bar

  p.StartStop = W.Button(bar, "Start campaign", "primary", 118, 30)
  p.StartStop:SetPoint("LEFT", bar, "LEFT", 0, 0)
  p.StartStop:SetScript("OnClick", function()
    if Advertiser.IsRunning() then
      lastFail = nil
      Advertiser.Stop()
    else
      lastFail = nil
      Advertiser.Start()           -- FIRST_POST_IMMEDIATE: goes straight to READY (or BLOCKED)
    end
    refreshActionBar(p)
    refreshStatus(p)
  end)
  W.AttachTooltip(p.StartStop, "Campaign", "Start: your first ad is ready to post immediately. Later ads wait the repeat interval. "
    .. "Session only: reloading the UI stops the campaign. Nothing is ever sent without your click.")

  -- Post Ad button + pulsing halo
  p.Halo = bar:CreateTexture(nil, "BACKGROUND")
  p.PostAd = W.Button(bar, "Stopped", "ready", 190, 30)
  p.PostAd:SetPoint("RIGHT", bar, "RIGHT", 0, 0)
  p.Halo:SetColorTexture(C.gold[1], C.gold[2], C.gold[3], 0.4)
  p.Halo:SetPoint("TOPLEFT", p.PostAd, "TOPLEFT", -4, 4)
  p.Halo:SetPoint("BOTTOMRIGHT", p.PostAd, "BOTTOMRIGHT", 4, -4)
  p.Halo:Hide()
  p.Sliver = p.PostAd:CreateTexture(nil, "ARTWORK")
  p.Sliver:SetColorTexture(C.trimQuiet[1], C.trimQuiet[2], C.trimQuiet[3], 0.9)
  p.Sliver:SetHeight(3)
  p.Sliver:SetPoint("BOTTOMLEFT", p.PostAd, "BOTTOMLEFT", 1, 1)
  p.Sliver:Hide()
  p.PostAd:SetFrameLevel(bar:GetFrameLevel() + 2)

  p.Status = W.Text(bar, "body", "Campaign stopped", "LEFT")
  p.Status:SetPoint("LEFT", p.StartStop, "RIGHT", 8, 0)
  p.Status:SetPoint("RIGHT", p.PostAd, "LEFT", -8, 0)
  p.Status:SetWordWrap(false)

  p.PostAd:SetScript("OnClick", function()
    -- THE only send path from this tab. Synchronous inside the hardware click (BR-8).
    Advertiser.PostNow()
    refreshActionBar(p)
  end)
  W.AttachTooltip(p.PostAd, "Post Ad", function() return keybindText() .. "\nThe game requires a real click for every post." end)
  bar:SetScript("OnUpdate", function()
    if not p.PostAd.pulsing then return end
    local t = (rawget(_G, "GetTime") and GetTime() or 0)
    p.Halo:SetAlpha(0.4 + 0.25 * math.sin(t * 2 * math.pi * 0.8))
  end)
end

local function buildComposer(p)
  local card = W.Card(p, "Message Composer")
  card:SetPoint("TOPRIGHT", p.Strip, "BOTTOMRIGHT", 0, -8)
  card:SetPoint("BOTTOMRIGHT", p, "BOTTOMRIGHT", 0, 0)
  card:SetWidth(482)
  card.Right = W.Text(card, "caption", "", "RIGHT", "textMuted")
  card.Right:SetPoint("TOPRIGHT", card, "TOPRIGHT", -12, -11)
  p.Composer = card
  p.RightText = card.Right

  -- message edit box (multi-line; any tip or price is typed here: no separate suffix box, SC-6)
  local holder = W.NewFrame(card)
  W.Paint(holder, "bg0", "line")
  holder:SetHeight(62)
  holder:SetPoint("TOPLEFT", card, "TOPLEFT", 12, -34)
  holder:SetPoint("RIGHT", card, "RIGHT", -12, 0)
  p.Holder = holder
  local box = CreateFrame("EditBox", nil, holder)
  box:SetMultiLine(true)
  box:SetAutoFocus(false)
  box:SetPoint("TOPLEFT", holder, "TOPLEFT", 8, -6)
  box:SetPoint("BOTTOMRIGHT", holder, "BOTTOMRIGHT", -8, 6)
  local fo = _G[W.FONT.body]
  if fo then box:SetFontObject(fo) end
  if box.SetMaxBytes then box:SetMaxBytes(1280) end
  box:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
  box:SetScript("OnEditFocusGained", function() W.Paint(holder, "bg0", "trim") end)
  box:SetScript("OnEditFocusLost", function() W.Paint(holder, "bg0", "line") end)
  box:SetScript("OnTextChanged", function()
    if suppressText then return end
    -- Autosave: the campaign posts the saved template text, so the preview == what will be sent.
    local T = Advertiser.Templates
    local text = box:GetText() or ""
    local id = T.ActiveId()
    if id then T.Save(id, text)
    elseif Util.Trim(text) ~= "" then T.New("Ad", text) end
    if Advertiser.IsRunning() then Advertiser.Check() end
    refreshPreview(p); refreshCounter(p); refreshStatus(p); refreshActionBar(p)
    refreshTemplateWidgets(p)
  end)
  editBox = box
  p.Box = box

  -- %sl% hint (AD-02 §10.3): ASCII "->" only; the live example is omitted when the skill is unknown.
  p.SkillHint = W.Text(card, "caption", "", "LEFT", "textMuted")
  p.SkillHint:SetPoint("TOPLEFT", holder, "BOTTOMLEFT", 2, -3)
  p.SkillHint:SetPoint("RIGHT", card, "RIGHT", -12, 0)
  p.SkillHint:SetWordWrap(false)
  p.SkillHint:SetHeight(14)
  p.SkillHint:SetText(AdvertisePage.SkillHintText(Advertiser.LiveSkills().lockpicking))
  W.AttachTooltip(holder, "Message", function()
    local t = "%sl% or %skill_level% = your live skill in the profession named in this ad.\nIt is read when you post, so a rank-up needs no edit."
    if p.compactH then t = t .. "\n" .. (p.SkillHint:GetText() or "") end
    return t
  end)

  -- live preview
  local pv = W.NewFrame(card)
  W.Paint(pv, "bg0", "line")
  pv:SetHeight(58)
  pv:SetPoint("TOPLEFT", p.SkillHint, "BOTTOMLEFT", -2, -8)
  pv:SetPoint("RIGHT", card, "RIGHT", -12, 0)
  p.PreviewBox = pv
  local m = CreateFrame("ScrollingMessageFrame", nil, pv)
  m:SetPoint("TOPLEFT", pv, "TOPLEFT", 8, -6)
  m:SetPoint("BOTTOMRIGHT", pv, "BOTTOMRIGHT", -8, 6)
  if _G.ChatFontNormal then m:SetFontObject(_G.ChatFontNormal) end
  m:SetJustifyH("LEFT")
  m:SetFading(false)
  m:SetMaxLines(4)
  m:SetHyperlinksEnabled(true)
  m:SetScript("OnHyperlinkEnter", function(self, link)
    local kind = type(link) == "string" and link:match("^(%a+):")
    if not (kind and HYPERLINK_KINDS[kind]) or not GameTooltip then return end
    GameTooltip:SetOwner(self, "ANCHOR_CURSOR")
    if not pcall(GameTooltip.SetHyperlink, GameTooltip, link) then GameTooltip:Hide() end
  end)
  m:SetScript("OnHyperlinkLeave", function() if GameTooltip then GameTooltip:Hide() end end)
  p.Preview = m

  -- counter: bar + "N / 255"
  local crow = CreateFrame("Frame", nil, card)
  crow:SetHeight(14)
  crow:SetPoint("TOPLEFT", pv, "BOTTOMLEFT", 0, -4)
  crow:SetPoint("RIGHT", card, "RIGHT", -12, 0)
  p.CounterRow = crow
  p.Bar = CreateFrame("Frame", nil, crow)
  p.Bar:SetHeight(8)
  p.Bar:SetPoint("LEFT", crow, "LEFT", 0, 0)
  p.Bar:SetPoint("RIGHT", crow, "RIGHT", -88, 0)
  local barBg = p.Bar:CreateTexture(nil, "BACKGROUND")
  barBg:SetAllPoints()
  barBg:SetColorTexture(C.bg0[1], C.bg0[2], C.bg0[3], 1)
  p.BarFill = p.Bar:CreateTexture(nil, "ARTWORK")
  p.BarFill:SetPoint("TOPLEFT")
  p.BarFill:SetPoint("BOTTOMLEFT")
  p.BarFill:SetWidth(1)
  p.Counter = W.Text(crow, "body", "0 / " .. MAX_VISIBLE, "RIGHT", "positive")
  p.Counter:SetPoint("LEFT", p.Bar, "RIGHT", 8, 0)
  p.Counter:SetPoint("RIGHT", crow, "RIGHT", 0, 0)
  p.OverNote = W.Text(crow, "caption", "", "LEFT", "negative")
  p.OverNote:SetPoint("LEFT", crow, "LEFT", 0, 0)
  p.OverNote:SetPoint("RIGHT", p.Bar, "RIGHT", 0, 0)
  p.OverNote:SetWordWrap(false)
  p.OverNote:Hide()
  p.Counter:SetHeight(14)
  local hit = CreateFrame("Frame", nil, card)
  hit:SetAllPoints(p.Counter)
  hit:EnableMouse(true)
  W.AttachTooltip(hit, "Visible characters", "A link counts as its shown name.")
  p.Bar:SetScript("OnSizeChanged", function() refreshCounter(p) end)

  buildSlider(p, card)

  -- spacing guardrail
  p.Spacing = W.Checkbox(card, "Wait for", function(on)
    ns.DB.Set("adDefaults.spacingEnabled", on)
    if Advertiser.IsRunning() then Advertiser.Check() end
    refreshStatus(p); refreshActionBar(p)
  end)
  p.Spacing:SetPoint("LEFT", p.SliderValue, "RIGHT", 8, 0)   -- relayout() moves it to its own row at default size
  p.SpacingN = W.EditBox(card, 36, 22)
  p.SpacingN:SetPoint("LEFT", p.Spacing.Label, "RIGHT", 6, 0)
  p.SpacingN:SetNumeric(true)
  p.SpacingN:SetMaxLetters(2)
  p.SpacingN:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
  p.SpacingN:SetScript("OnEditFocusLost", function(self)
    local v = tonumber(self:GetText()) or 3
    ns.DB.Set("adDefaults.spacingLines", v)
    self:SetText(tostring((ns.G().adDefaults or {}).spacingLines or 3))
    if Advertiser.IsRunning() then Advertiser.Check() end
    refreshStatus(p); refreshActionBar(p)
  end)
  local tl = W.Text(card, "body", "lines", "LEFT")
  tl:SetPoint("LEFT", p.SpacingN, "RIGHT", 4, 0)
  p.SpacingStatus = W.Text(card, "caption", "", "LEFT", "warning")
  p.SpacingStatus:SetPoint("LEFT", tl, "RIGHT", 10, 0)
  p.SpacingCaption = W.Text(card, "caption", "since my last post (not the first)", "LEFT", "textMuted")
  p.SpacingCaption:SetHeight(14)
  p.SpacingCaption:SetWordWrap(false)
  W.AttachTooltip(p.Spacing, "Spacing guardrail", "Hold the ad until other players have posted this many Trade lines since your last post (1 to 10).")

  buildActionRow(p, card)

  -- single status well (F11), pinned just above the action row
  local well = W.NewFrame(card)
  W.Paint(well, "bg0", "line")
  well:SetHeight(28)
  well:SetPoint("BOTTOMLEFT", p.ActionBar, "TOPLEFT", 0, 8)
  well:SetPoint("BOTTOMRIGHT", p.ActionBar, "TOPRIGHT", 0, 8)
  p.StatusWell = well
  p.StatusText = W.Text(well, "body", "", "LEFT")
  p.StatusText:SetPoint("LEFT", well, "LEFT", 10, 0)
  p.StatusText:SetPoint("RIGHT", well, "RIGHT", -10, 0)
  p.StatusText:SetWordWrap(false)
end

----------------------------------------------------------------------
-- Layout: zones + default/compact values (AD-03 6.1)
----------------------------------------------------------------------
local function relayout(p)
  local w, h = p:GetWidth() or 0, p:GetHeight() or 0
  if w <= 0 or h <= 0 then w, h = 976, 506 end
  local compactW, compactH = w < 900, h < 420
  p.compactW, p.compactH = compactW, compactH
  local gapH = compactW and 8 or 12
  local gapV = compactH and 6 or 8
  p.Strip:SetHeight(compactH and 32 or 38)
  p.StripLabel:SetText(compactW and "Templates" or "Saved templates")
  p.StripLabel:SetWidth(compactW and 60 or 100)
  p.Dropdown:SetWidth(compactW and 224 or 290)

  p.Composer:ClearAllPoints()
  p.Composer:SetPoint("TOPRIGHT", p.Strip, "BOTTOMRIGHT", 0, -gapV)
  p.Composer:SetPoint("BOTTOMRIGHT", p, "BOTTOMRIGHT", 0, 0)
  p.Composer:SetWidth(math.max(388, math.floor((w - gapH) / 2)))
  p.Browser:ClearAllPoints()
  p.Browser:SetPoint("TOPLEFT", p.Strip, "BOTTOMLEFT", 0, -gapV)
  p.Browser:SetPoint("BOTTOMRIGHT", p.Composer, "BOTTOMLEFT", -gapH, 0)
  p.Prompt:ClearAllPoints()
  p.Prompt:SetPoint("CENTER", p, "CENTER", 0, 0)

  -- Composer stack (AD-03 6.5), default / compact.
  -- Top: 30 + 62 + 17 + 66 + 18 + 38 + 36 = 267  /  30 + 44 + 6 + 38 + 4 + 14 + 8 + 28 = 172.
  -- Bottom (10 inset + action row 30 + 8 + status well 28 / 22): 76 / 70.  267 + 76 = 343 <= 460; 172 + 70 = 242 <= 268.
  local cc = p.Composer
  p.Holder:SetHeight(compactH and 44 or 62)
  p.SkillHint:SetShown(not compactH)
  p.PreviewBox:ClearAllPoints()
  if compactH then
    p.PreviewBox:SetPoint("TOPLEFT", p.Holder, "BOTTOMLEFT", 0, -6)
  else
    p.PreviewBox:SetPoint("TOPLEFT", p.SkillHint, "BOTTOMLEFT", -2, -8)
  end
  p.PreviewBox:SetPoint("RIGHT", cc, "RIGHT", -12, 0)
  p.PreviewBox:SetHeight(compactH and 38 or 58)
  p.TimerRow:ClearAllPoints()
  p.TimerRow:SetPoint("TOPLEFT", p.CounterRow, "BOTTOMLEFT", 0, compactH and -8 or -10)
  p.TimerRow:SetPoint("RIGHT", cc, "RIGHT", -12, 0)
  p.TimerLabel:SetText(compactW and "Every" or "Repeat every")
  p.TimerLabel:SetWidth(compactW and 34 or 80)
  p.Slider:SetWidth(compactW and 150 or 196)
  p.Spacing:ClearAllPoints()
  p.SpacingCaption:ClearAllPoints()
  if compactH then
    -- "[x] Wait for [3] lines" shares the timer row, right of the slider (<= 364 px)
    p.Spacing:SetPoint("LEFT", p.SliderValue, "RIGHT", 8, 0)
    p.SpacingCaption:Hide()
    p.SpacingStatus:Hide()
  else
    p.Spacing:SetPoint("TOPLEFT", p.TimerRow, "BOTTOMLEFT", 0, -3)   -- own 22 px row (17 px checkbox)
    p.SpacingCaption:SetPoint("TOPLEFT", p.TimerRow, "BOTTOMLEFT", 23, -22)
    p.SpacingCaption:SetPoint("RIGHT", cc, "RIGHT", -12, 0)
    p.SpacingCaption:Show()
    p.SpacingStatus:Show()
  end
  p.StartStop:SetWidth(compactW and 100 or 118)
  p.PostAd:SetWidth(compactW and 176 or 190)
  p.StatusWell:SetHeight(compactH and 22 or 28)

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
        if p:IsVisible() then refreshStatus(p); refreshActionBar(p) end
      end)
    end
  end
  function p:OnTabHidden()
    if ticker then ticker:Cancel(); ticker = nil end
    if editBox then editBox:ClearFocus() end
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
  if box and type(link) == "string" and box:IsVisible() and box:HasFocus() then box:Insert(link) end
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
