-- UI/FeedPage.lua: Selling / Buying / Services feed pages (AD-03 §3.6, UX §2.3-2.6, §2.10).
-- One shared page class, parameterised by tab key. Each tab lists every captured listing of its category (All) or only
-- the ones that fit this character (Relevant), switched by an All | Relevant toggle after the search box.
-- Toolbar = search + toggle + Clear filters + Snoozed senders popover. ScrollBox + DataProvider with recycled rows (FeedRow).
-- Stable ordering (BR-4): rows never re-sort; new rows enter at the top only when scrolled to top and the pointer
-- is off the list, otherwise they queue behind a "N new" pill. Notifications live in the TCUI-007 launcher, not here.
local addonName, ns = ...

local W = ns.W
local C = W.C
local FeedRow = ns.FeedRow
local MW = ns.MainWindow

local FeedPage = {}
ns.FeedPage = FeedPage

local PAGES = {
  SELLING  = { heading = "Selling \226\128\148 WTS goods",             noun = "Selling",  empty = "WTS posts appear here for %d min." },
  BUYING   = { heading = "Buying \226\128\148 WTB goods",              noun = "Buying",   empty = "WTB posts appear here for %d min." },
  SERVICES = { heading = "Services \226\128\148 offers and requests",  noun = "Services", empty = "Crafting and class-service offers and requests appear here for %d min." },
}
local SEEN_DELAY = 1.5
local SEARCH_DEBOUNCE = 0.15
local POPOVER_ROWS = 8
local HEADER_H = 44       -- level-0 header row (one line)
local HEADER_H2 = 76      -- two-tier header at narrow widths
local TIER_WIDE = 1040    -- >= : search 300 + "Showing" text
local TIER_NARROW = 930   -- <  : search + toggle drop to a second tier

local built = {}       -- key -> page frame

----------------------------------------------------------------------
-- Pure-ish helpers
----------------------------------------------------------------------
local function mode(key)
  local f = ns.G().feedFilter
  return (type(f) == "table" and f[key] == "RELEVANT") and "RELEVANT" or "ALL"
end

local function onPage(l, key)
  return not l.hidden and ns.Store.CategoryOf(l) == key and (mode(key) == "ALL" or ns.Store.IsRelevant(l))
end

-- Every match (canHelp union mightBuy) for reason text / search.
local function allMatches(l)
  local out, m = {}, l.matches
  if m then
    for _, x in ipairs(m.canHelp or {}) do out[#out + 1] = x end
    for _, x in ipairs(m.mightBuy or {}) do out[#out + 1] = x end
  end
  return out
end

-- Counts for tab badges: independent of whether the page frame exists yet.
function FeedPage.Counts(key)
  local c = ns.Store.TabCounts()[key]
  if not c then return 0, 0 end
  return c.unseen, (mode(key) == "ALL") and c.all or c.relevant
end

local function updateTabCounts()
  if MW and MW.UpdateTabCounts then MW.UpdateTabCounts() end
  local counts = ns.Store.TabCounts()
  for key, page in pairs(built) do
    local c = counts[key]
    if page.Toggle and c then
      page.Toggle:SetLabel("ALL", string.format("All (%d)", c.all))
      page.Toggle:SetLabel("RELEVANT", string.format("Relevant (%d)", c.relevant))
    end
  end
end

-- Search predicate: one lowercase substring over plain text, sender and reason text (SC-3).
function FeedPage.Matches(l, key, needle)
  if needle == nil or needle == "" then return true end
  local hay = {}
  hay[#hay + 1] = (l.parsed and l.parsed.plain) or ns.Util.PlainText(l.text)
  hay[#hay + 1] = ns.Names.Display(l.sender)
  for _, m in ipairs(allMatches(l)) do
    local def = FeedRow.REASONS[m.category]
    hay[#hay + 1] = def and def.label or tostring(m.category or "")
    hay[#hay + 1] = tostring(m.detail or "")
    hay[#hay + 1] = tostring(m.sentence or "")
  end
  return table.concat(hay, "\n"):lower():find(needle, 1, true) ~= nil
end

local function titleCase(key)
  return (tostring(key):gsub("(%a)([%w']*)", function(a, b) return a:upper() .. b end))
end

local function unscannedProfessions()
  local profs = ns.C().professions
  if type(profs) ~= "table" then return false end
  for _, p in pairs(profs) do
    if type(p) == "table" and (p.scannedAt or 0) == 0 then return true end
  end
  return false
end

local function inTradeChannel()
  if not (ns.Channel and ns.Channel.State) then return true end
  local idx = ns.Channel.State()
  return idx ~= nil
end

local function ttlMinutes()
  return math.max(1, math.floor((ns.G().ttl or 300) / 60 + 0.5))
end

-- Pure. Seconds -> words.
function FeedPage.FormatExpireMinutes(ttlSec)
  local s = tonumber(ttlSec)
  if not s or s ~= s or s <= 0 or s == math.huge then s = 0 end
  s = math.floor(s + 0.5)
  local m, r = math.floor(s / 60), s % 60
  local function unit(n, word) return n .. " " .. word .. (n == 1 and "" or "s") end
  if m == 0 then return unit(r, "second") end
  if r == 0 then return unit(m, "minute") end
  return unit(m, "minute") .. " " .. unit(r, "second")
end

----------------------------------------------------------------------
-- Empty state (UX §2.10)
----------------------------------------------------------------------
local ICON_BUBBLE = "Interface\\ChatFrame\\UI-ChatIcon-Chat-Up"
local ICON_ALERT = "Interface\\DialogFrame\\UI-Dialog-Icon-AlertNew"
local ICON_NOTE = "Interface\\Icons\\INV_Misc_Note_01"

local function buildEmpty(page)
  local e = CreateFrame("Frame", nil, page.ScrollBox:GetParent())
  e:SetPoint("TOPLEFT", page.ScrollBox, "TOPLEFT", 0, 0)
  e:SetPoint("BOTTOMRIGHT", page.ScrollBox, "BOTTOMRIGHT", 0, 0)
  e:SetFrameLevel(page.ScrollBox:GetFrameLevel() + 5)
  e.Icon = e:CreateTexture(nil, "ARTWORK")
  e.Icon:SetSize(40, 40)
  e.Icon:SetPoint("CENTER", e, "CENTER", 0, 60)
  e.Title = W.Text(e, "title", "", "CENTER", "gold")
  e.Title:SetPoint("TOP", e.Icon, "BOTTOM", 0, -10)
  e.Body = W.Text(e, "body", "", "CENTER", "textMuted")
  e.Body:SetPoint("TOP", e.Title, "BOTTOM", 0, -8)
  e.Body:SetWidth(520)
  e.Body:SetWordWrap(true)
  e.Button = W.Button(e, "", "primary", 150, 26)
  e.Button:SetPoint("TOP", e.Body, "BOTTOM", 0, -14)
  e.Button2 = W.Button(e, "Open Watchlist...", "normal", 150, 26)
  e.Button2:SetPoint("LEFT", e.Button, "RIGHT", 8, 0)
  e.Button2.action = "watchlist"
  e.Button2:Hide()
  e:Hide()
  page.Empty = e
end

local function openWatchlist()
  if ns.OpenWatchlist then ns.OpenWatchlist() elseif ns.OpenOptions then ns.OpenOptions() end
end

local function showEmpty(page, totalOnPage, filteredCount, allCount)
  local e, key = page.Empty, page.key
  if filteredCount > 0 then e:Hide() return end
  local def = PAGES[key]
  e.Button:Hide()
  e.Button2:Hide()
  if totalOnPage > 0 then   -- listings exist but the search filters them all out (SC-3)
    e.Icon:SetTexture(W.TEX.search)
    e.Icon:SetVertexColor(C.textMuted[1], C.textMuted[2], C.textMuted[3], 1)
    e.Title:SetText("No listings match \"" .. (page.searchRaw or "") .. "\"")
    e.Body:SetText("Try a different search.")
    e.Button:SetText("Clear search")
    e.Button.action = "clear"
    e.Button:Show()
  elseif not inTradeChannel() then
    e.Icon:SetTexture(ICON_ALERT)
    e.Icon:SetVertexColor(1, 1, 1, 1)
    e.Title:SetText("Trade channel not joined")
    e.Body:SetText("Trade chat only works in capital cities / trade hubs.\n"
      .. "Listings already captured stay visible until they expire.")
  elseif mode(key) == "RELEVANT" and allCount > 0 then
    -- Listings exist in this tab but none fit this character (TCUI-011 AC-1)
    e.Icon:SetTexture(ICON_NOTE)
    e.Icon:SetVertexColor(1, 1, 1, 1)
    e.Title:SetText(string.format("No %s listings match you yet", def.noun))
    local lines = {
      string.format("%d listings in %s right now \226\128\148 none fit your professions, class services, bag items or watchlist. Switch to All to see them.", allCount, def.noun),
    }
    local profs = ns.C().professions
    if unscannedProfessions() or type(profs) ~= "table" or next(profs) == nil then
      lines[#lines + 1] = W.Colorize("warning", "Open your profession windows once") .. " so TradeChatUI can learn your recipes."
    end
    local wl = ns.C().watchlist
    if type(wl) ~= "table" or #wl == 0 then
      lines[#lines + 1] = W.Colorize("warning", "Your watchlist is empty") .. " \226\128\148 add words or items to be alerted."
    end
    e.Body:SetText(table.concat(lines, "\n"))
    e.Button:SetText("Browse Trade Chat")
    e.Button.action = "tradechat"
    e.Button:Show()
    e.Button2:Show()
  else
    e.Icon:SetTexture(ICON_BUBBLE)
    e.Icon:SetVertexColor(1, 1, 1, 1)
    e.Title:SetText(string.format("Nothing in %s right now", def.noun))
    local lines = {
      string.format(def.empty, ttlMinutes()),
      string.format("%d chatter lines dropped so far this session.", (ns.Capture and ns.Capture.stats and ns.Capture.stats.dropped) or 0),
    }
    if unscannedProfessions() then
      lines[#lines + 1] = W.Colorize("warning", "Tip: Open each profession window once") .. " so TradeChatUI can learn your recipes."
    end
    e.Body:SetText(table.concat(lines, "\n"))
  end
  e:Show()
end

----------------------------------------------------------------------
-- Snoozed senders popover (SC-4)
----------------------------------------------------------------------
local function snoozedDisplayName(senderKey)
  for _, l in ipairs(ns.Store.Iterate(function(x) return x.senderKey == senderKey end)) do
    return ns.Names.Display(l.sender)
  end
  return titleCase(senderKey)
end

local function buildPopover(page)
  local p = W.Panel(page)
  p:SetSize(340, 64 + POPOVER_ROWS * 26)
  p:SetPoint("TOPLEFT", page.SnoozedButton, "BOTTOMLEFT", 0, -4)
  p:Hide()
  -- AD-11: window strata inherited, POPOVER tier re-applied on every show; set before the rows are built
  W.Elevate(p, "POPOVER")
  p:HookScript("OnShow", function(self) W.Elevate(self, "POPOVER") end)
  W.CaptureMouse(p)
  W.Backing(p)
  p.Rows = {}
  p.Title = W.Text(p, "heading", "Snoozed senders", "LEFT", "gold")
  p.Title:SetPoint("TOPLEFT", p, "TOPLEFT", 16, -14)
  for i = 1, POPOVER_ROWS do
    local r = CreateFrame("Frame", nil, p)
    r:SetHeight(24)
    r:SetPoint("TOPLEFT", p, "TOPLEFT", 16, -38 - (i - 1) * 26)
    r:SetPoint("TOPRIGHT", p, "TOPRIGHT", -16, -38 - (i - 1) * 26)
    r.Name = W.Text(r, "body", "", "LEFT")
    r.Name:SetPoint("LEFT", r, "LEFT", 0, 0)
    r.Name:SetWidth(150)
    r.Name:SetWordWrap(false)
    r.Time = W.Text(r, "caption", "", "LEFT", "textMuted")
    r.Time:SetPoint("LEFT", r.Name, "RIGHT", 6, 0)
    r.Btn = W.Button(r, "Unsnooze", "secondary", 78, 22)
    r.Btn:SetPoint("RIGHT", r, "RIGHT", 0, 0)
    r.Btn:SetScript("OnClick", function() if r.senderKey then ns.Store.Unsnooze(r.senderKey) end end)
    r:Hide()
    p.Rows[i] = r
  end
  p.Empty = W.Text(p, "body", "No senders are snoozed.", "CENTER", "textMuted")
  p.Empty:SetPoint("TOP", p, "TOP", 0, -48)
  p.More = W.Text(p, "caption", "", "LEFT", "textMuted")
  p.More:SetPoint("BOTTOMLEFT", p, "BOTTOMLEFT", 14, 10)
  page.Popover = p
end

local function refreshPopover(page)
  local p = page.Popover
  if not (p and p:IsShown()) then return end
  local list = ns.Store.ListSnoozed()
  for i = 1, POPOVER_ROWS do
    local r, s = p.Rows[i], list[i]
    if s then
      r.senderKey = s.senderKey
      r.Name:SetText(snoozedDisplayName(s.senderKey))
      r.Time:SetText(FeedRow.FormatClock(s.remaining) .. " left")
      r:Show()
    else
      r.senderKey = nil
      r:Hide()
    end
  end
  p.Empty:SetShown(#list == 0)
  p.More:SetText(#list > POPOVER_ROWS and string.format("+%d more", #list - POPOVER_ROWS) or "")
end

----------------------------------------------------------------------
-- Sync: reconcile the ScrollBox with the store (stable ordering)
----------------------------------------------------------------------
local function sameOrder(a, b)
  if #a ~= #b then return false end
  for i = 1, #a do if a[i] ~= b[i] then return false end end
  return true
end

local function atTop(page)
  local sb = page.ScrollBox
  if not sb:HasScrollableExtent() then return true end
  return (sb:GetScrollPercentage() or 0) <= 0.001
end

local function forEachRow(page, fn)
  page.ScrollBox:ForEachFrame(fn)
end

-- syncMode: "reset" (rebuild order newest-first, scroll top) | "flush" (insert queued rows at top, scroll top) | nil
function FeedPage.Sync(page, syncMode)
  if not page.ScrollBox then return end
  local key = page.key
  local all = ns.Store.Iterate(function(l) return onPage(l, key) end)
  local needle = page.search or ""
  local wanted, wantSet = {}, {}
  for _, l in ipairs(all) do
    if FeedPage.Matches(l, key, needle) then
      wanted[#wanted + 1] = l
      wantSet[l] = true
    end
  end

  local order
  local pending = 0
  if syncMode == "reset" or not page.order then
    order = wanted
  else
    local keep, orderSet = {}, {}
    for _, l in ipairs(page.order) do
      orderSet[l] = true
      if wantSet[l] then keep[#keep + 1] = l end
    end
    local fresh = {}
    for _, l in ipairs(wanted) do if not orderSet[l] then fresh[#fresh + 1] = l end end
    local hovering = page.ScrollBox:IsMouseOver()
    if syncMode == "flush" or (#fresh > 0 and atTop(page) and not hovering) then
      order = {}
      for _, l in ipairs(fresh) do order[#order + 1] = l end
      for _, l in ipairs(keep) do order[#order + 1] = l end
    else
      order = keep
      pending = #fresh
    end
  end

  if not page.order or not sameOrder(order, page.order) then
    page.order = order
    local dp = CreateDataProvider()
    for i = 1, #order do dp:Insert(order[i]) end
    page.ScrollBox:SetDataProvider(dp, (syncMode == "reset" or syncMode == "flush") and nil or ScrollBoxConstants.RetainScrollPosition)
    if syncMode == "flush" or syncMode == "reset" then page.ScrollBox:ScrollToBegin(true) end
  else
    forEachRow(page, FeedRow.Update)
  end

  -- header texts / pills
  local unseen, total = 0, #all
  for _, l in ipairs(all) do if ns.Store.IsRelevant(l) and not l.seen then unseen = unseen + 1 end end
  page.Subtitle:SetText(string.format("%d new  -  rows expire after %s", unseen,
    FeedPage.FormatExpireMinutes(ns.G().ttl or 300)))
  page.Showing:SetText(string.format("Showing %d of %d", #wanted, total))
  page.hasPending = pending > 0
  page.NewPill:SetShown(pending > 0)
  if pending > 0 then
    page.NewPill:SetText(string.format("%d new - show", pending))
  end
  page.ClearBtn:SetShown(needle ~= "")
  page.Layout(page)

  local filterMode = mode(key)
  local snoozed = #ns.Store.ListSnoozed()
  page.SnoozedButton:SetText(string.format("Snoozed senders (%d)", snoozed))
  local counts = ns.Store.TabCounts()[key] or { all = 0, relevant = 0 }
  local hidden = #ns.Store.Iterate(function(l) return l.hidden == "snooze" and ns.Store.CategoryOf(l) == key
    and (filterMode == "ALL" or ns.Store.IsRelevant(l)) end)
  local parts = {}
  if filterMode == "ALL" and counts.relevant > 0 then
    parts[#parts + 1] = string.format("%d of %d listings match you. Switch to Relevant to hide the other %d.",
      counts.relevant, counts.all, counts.all - counts.relevant)
  end
  if hidden > 0 then
    parts[#parts + 1] = string.format("%d listing%s hidden - sender snoozed", hidden, hidden == 1 and "" or "s")
  end
  page.HintStrip:SetShown(#parts > 0)
  if #parts > 0 then page.HintStrip.Text:SetText(table.concat(parts, "  \194\183  ")) end
  if page.Toggle then
    page.Toggle:SetActive(filterMode)
    page.Toggle:SetLabel("ALL", string.format("All (%d)", counts.all))
    page.Toggle:SetLabel("RELEVANT", string.format("Relevant (%d)", counts.relevant))
  end
  refreshPopover(page)
  showEmpty(page, total, #wanted, counts.all)

  -- schedule "seen" marking for what is on screen
  if unseen > 0 and page:IsVisible() and not page.seenTimer then
    page.seenTimer = true
    C_Timer.After(SEEN_DELAY, function()
      page.seenTimer = false
      if not page:IsVisible() then return end
      local changed = false
      for _, l in ipairs(page.order or {}) do
        if ns.Store.IsRelevant(l) and not l.seen then l.seen = true; changed = true end
      end
      if changed and ns.Bus then ns.Bus:Fire("TCUI_LISTINGS_CHANGED", "seen") end
    end)
  end
end

local function tickPage(page)
  if not page:IsVisible() then return end
  forEachRow(page, FeedRow.Tick)
  -- queued rows may now be insertable (pointer left the list / scrolled to top)
  if page.order and page.hasPending then FeedPage.Sync(page) end
  refreshPopover(page)
end

----------------------------------------------------------------------
-- Page construction
----------------------------------------------------------------------
local function buildPage(container, key)
  local def = PAGES[key]
  local page = CreateFrame("Frame", nil, container)
  page.key = key
  page.search, page.searchRaw = "", ""
  built[key] = page

  -- Level-0 page header row (no box): title + muted subtitle left; Snoozed, Clear, All|Relevant, Search right-to-left.
  local hd = CreateFrame("Frame", nil, page)
  hd:SetHeight(HEADER_H)
  hd:SetPoint("TOPLEFT", page, "TOPLEFT", 0, 0)
  hd:SetPoint("TOPRIGHT", page, "TOPRIGHT", 0, 0)
  page.Toolbar = hd

  page.Title = W.Text(hd, "title", def.heading, "LEFT", "gold")
  page.Title:SetPoint("TOPLEFT", hd, "TOPLEFT", 2, -4)
  page.Subtitle = W.Text(hd, "caption", "", "LEFT", "textMuted")
  page.Subtitle:SetPoint("TOPLEFT", page.Title, "BOTTOMLEFT", 0, -3)
  page.Underline = hd:CreateTexture(nil, "ARTWORK")
  page.Underline:SetColorTexture(C.gold[1], C.gold[2], C.gold[3], 0.85)
  page.Underline:SetHeight(1.5)
  page.Underline:SetPoint("BOTTOMLEFT", hd, "BOTTOMLEFT", 0, 0)
  page.Underline:SetPoint("BOTTOMRIGHT", hd, "BOTTOMRIGHT", 0, 0)

  page.SnoozedButton = W.Button(hd, "Snoozed senders (0)", "secondary", 160, 26)
  page.SnoozedButton:SetScript("OnClick", function()
    local p = page.Popover
    if p:IsShown() then p:Hide() else p:Show(); refreshPopover(page) end
  end)
  W.AttachTooltip(page.SnoozedButton, "Snoozed senders", "Senders you snoozed. Unsnooze one to see their listings again.")

  page.ClearBtn = W.Button(hd, "Clear filters", "secondary", 92, 26)
  page.ClearBtn:Hide()
  page.ClearBtn:SetScript("OnClick", function() page.Search:SetText(""); page.Search:ClearFocus() end)

  page.Toggle = W.Segmented(hd, { { "ALL", "All" }, { "RELEVANT", "Relevant" } }, function(v)
    ns.DB.Set("feedFilter." .. key, v)
    FeedPage.Sync(page, "reset")
    updateTabCounts()
  end)
  page.Toggle:SetHeight(26)
  page.Toggle:SetActive(mode(key))

  page.Search = W.Search(hd, 260, 26, "Search items, senders, reasons...")
  page.Search:SetMaxLetters(80)
  page.Search:HookScript("OnTextChanged", function(self)
    local raw = self:GetText() or ""
    page.searchToken = (page.searchToken or 0) + 1
    local token = page.searchToken
    C_Timer.After(SEARCH_DEBOUNCE, function()
      if token ~= page.searchToken then return end
      page.searchRaw = raw
      page.search = ns.Util.Trim(raw):lower()
      FeedPage.Sync(page, "reset")
    end)
  end)

  page.Showing = W.Text(hd, "caption", "", "RIGHT", "textMuted")

  -- Anchors depend on the page width: wide = one line (+ "Showing"); mid = one line; narrow = two tiers (nothing overlaps at 760 px).
  function page.Layout(self)
    local w = self:GetWidth() or 0
    if w <= 0 then w = 1000 end
    local tier = (w >= TIER_NARROW) and 1 or 2
    local searchW = (w >= TIER_WIDE) and 300 or 260
    local h = (tier == 1) and HEADER_H or HEADER_H2
    if self.layoutKey == (tier .. ":" .. searchW .. ":" .. (self.ClearBtn:IsShown() and 1 or 0)) then return end
    self.layoutKey = tier .. ":" .. searchW .. ":" .. (self.ClearBtn:IsShown() and 1 or 0)
    self.Toolbar:SetHeight(h)
    local top2 = -(HEADER_H + 4)
    self.SnoozedButton:ClearAllPoints()
    self.SnoozedButton:SetPoint("TOPRIGHT", self.Toolbar, "TOPRIGHT", 0, -9)
    self.ClearBtn:ClearAllPoints()
    self.ClearBtn:SetPoint("RIGHT", self.SnoozedButton, "LEFT", -8, 0)
    local last = self.ClearBtn:IsShown() and self.ClearBtn or self.SnoozedButton
    self.Search:SetWidth(searchW)
    self.Toggle:ClearAllPoints()
    self.Search:ClearAllPoints()
    if tier == 1 then
      self.Toggle:SetPoint("RIGHT", last, "LEFT", -8, 0)
      self.Search:SetPoint("RIGHT", self.Toggle, "LEFT", -8, 0)
    else
      self.Search:SetPoint("TOPRIGHT", self.Toolbar, "TOPRIGHT", 0, top2)
      self.Toggle:SetPoint("RIGHT", self.Search, "LEFT", -8, 0)
    end
    self.Showing:ClearAllPoints()
    self.Showing:SetPoint("RIGHT", self.Search, "LEFT", -10, 0)
    self.Showing:SetShown(w >= TIER_WIDE)
  end
  page:SetScript("OnSizeChanged", function(self) self.layoutKey = nil; self.Layout(self) end)
  page.Layout(page)

  -- List well: level 1 recessed inset holding the ScrollBox, hint strip, "N new" pill and empty state.
  local card = W.Inset(page)
  card:SetPoint("TOPLEFT", hd, "BOTTOMLEFT", 0, -8)
  card:SetPoint("BOTTOMRIGHT", page, "BOTTOMRIGHT", 0, 0)
  page.Card = card

  page.ScrollBox = CreateFrame("Frame", nil, card, "WowScrollBoxList")
  page.ScrollBar = CreateFrame("EventFrame", nil, card, "MinimalScrollBar")
  page.ScrollBar:SetPoint("TOPRIGHT", card, "TOPRIGHT", -6, -8)
  page.ScrollBar:SetPoint("BOTTOMRIGHT", card, "BOTTOMRIGHT", -6, 30)
  page.ScrollBox:SetPoint("TOPLEFT", card, "TOPLEFT", 6, -6)
  page.ScrollBox:SetPoint("BOTTOMRIGHT", card, "BOTTOMRIGHT", -22, 30)

  local view = CreateScrollBoxListLinearView(0, 0, 0, 0, FeedRow.SPACING)
  view:SetElementExtent(FeedRow.HEIGHT)
  view:SetElementInitializer("Button", function(row, listing)
    FeedRow.Init(row, listing, key)
  end)
  ScrollUtil.InitScrollBoxListWithScrollBar(page.ScrollBox, page.ScrollBar, view)

  -- Snoozed hint strip (only when hidden > 0)
  local hint = CreateFrame("Frame", nil, card)
  hint:SetHeight(24)
  hint:SetPoint("BOTTOMLEFT", card, "BOTTOMLEFT", 10, 6)
  hint:SetPoint("BOTTOMRIGHT", card, "BOTTOMRIGHT", -10, 6)
  hint.Text = W.Text(hint, "caption", "", "CENTER", "textMuted")
  hint.Text:SetAllPoints()
  hint:Hide()
  page.HintStrip = hint

  -- "N new" pill
  page.NewPill = W.Button(card, "", "primary", 120, 22)
  page.NewPill:SetPoint("TOP", card, "TOP", 0, -12)
  page.NewPill:SetFrameLevel(card:GetFrameLevel() + 20)
  page.NewPill:Hide()
  page.NewPill:SetScript("OnClick", function() FeedPage.Sync(page, "flush") end)

  buildEmpty(page)
  page.Empty.Button2:SetScript("OnClick", function() openWatchlist() end)
  page.Empty.Button:SetScript("OnClick", function(self)
    if self.action == "clear" then page.Search:SetText(""); page.Search:ClearFocus()
    elseif self.action == "tradechat" then
      if ns.MainWindow and ns.MainWindow.SelectTab then ns.MainWindow.SelectTab("TRADE_CHAT") end
    elseif self.action == "watchlist" then openWatchlist() end
  end)
  buildPopover(page)

  -- Lifecycle: 1 s ticker only while the page is visible
  page:SetScript("OnShow", function(self)
    FeedPage.Sync(self, "reset")
    if not self.ticker and C_Timer and C_Timer.NewTicker then
      self.ticker = C_Timer.NewTicker(1, function() tickPage(self) end)
    end
  end)
  page:SetScript("OnHide", function(self)
    if self.ticker then self.ticker:Cancel(); self.ticker = nil end
    self.Popover:Hide()
    self.seenTimer = false
  end)
  return page
end

----------------------------------------------------------------------
-- Events (coalesced to the next frame: Capture scores AFTER the store fires "add")
----------------------------------------------------------------------
local dirty = false
local function flush()
  dirty = false
  updateTabCounts()
  for _, page in pairs(built) do
    if page:IsVisible() then
      FeedPage.Sync(page)
    end
  end
end

local function schedule()
  if dirty then return end
  dirty = true
  if C_Timer and C_Timer.After then C_Timer.After(0, flush) else flush() end
end

for _, ev in ipairs({ "TCUI_LISTINGS_CHANGED", "TCUI_CHANNEL_STATE", "TCUI_SETTINGS_CHANGED", "TCUI_PROFILE_CHANGED" }) do
  ns.Bus:Register(ev, FeedPage, schedule)
end

----------------------------------------------------------------------
-- Register both feed tabs with the main window
----------------------------------------------------------------------
if MW and MW.RegisterPage then
  for key in pairs(PAGES) do
    MW.RegisterPage(key, function(container) return buildPage(container, key) end)
  end
end
