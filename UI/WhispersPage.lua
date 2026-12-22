-- UI/WhispersPage.lua: "Whispers" tab (AD-09 3.8, Addendum A.4/A.5, UX 14.2, 14.3, 14.5; TCUI-023).
-- Page shell, thread list and empty state. The right-hand pane is laid out here and filled by later chunks.
-- Memory only: nothing about a whisper is saved. The list holds thread KEYS, never message references, so a purged
-- thread is released as soon as its DataProvider is replaced. Events are handled while the page is hidden too.
local addonName, ns = ...

local W = ns.W
local C = W.C

local WhispersPage = {}
ns.WhispersPage = WhispersPage

local AGE_TICK = 30
local DEFAULT_W, DEFAULT_H = 976, 500
local TITLE_X = 2
local CHAT_ICON = "Interface\\ChatFrame\\UI-ChatIcon-Chat-Up"
local NATIVE_LINE = "Your normal chat still shows every whisper."
local NOTE_LINE = "Your normal chat still shows every whisper"
local NEUTRAL_NAME = { 0.910, 0.851, 0.690 }   -- #E8D9B0: class unknown

local PILLS = {
  SNOOZED = { label = "Snoozed", rgb = { 0.663, 0.612, 0.510 }, why = "You snoozed this player." },
  FEED = { label = "From Feed", short = "Feed", rgb = { 0.424, 0.706, 0.910 },
    why = "They have a listing in your Feed" },
  TRADE = { label = "Trade", rgb = { 1, 0.690, 0.627 }, why = "First whispered shortly after your ad" },
}
WhispersPage.PILLS = PILLS

local page          -- built page frame (nil until first shown)
local selectedKey   -- held by thread key, never by row index, so a re-sort cannot move it

----------------------------------------------------------------------
-- Pure helpers (unit-testable)
----------------------------------------------------------------------
-- Geometry of UX 14.2 for a page of w x h. hasContext: the thread has a listing bar above the log.
function WhispersPage.Layout(w, h, hasContext)
  w = (tonumber(w) or 0) > 0 and w or DEFAULT_W
  h = (tonumber(h) or 0) > 0 and h or DEFAULT_H
  local compact = w < 800 or h < 360
  local L = {
    compact = compact,
    headerInset = ns.MainWindow and ns.MainWindow.HEADER_INSET or 35,
    headerH = compact and 28 or 44,
    bodyTop = compact and 34 or 52,
    showNote = not compact,
    listW = math.max(212, math.min(300, math.floor(w * 0.30))),
    rowH = compact and 46 or 56,
    gap = compact and 8 or 10,
    threadH = compact and 26 or 34,
    buttonH = compact and 24 or 26,
    ctxH = compact and 22 or 28,
    stackGap = compact and 4 or 6,
    composeH = compact and 30 or 34,
    sendW = compact and 70 or 82,
  }
  L.listH = h - L.bodyTop
  L.viewX = L.listW + L.gap
  L.viewW = w - L.viewX
  L.ctxTop = L.threadH + 4
  L.logTop = hasContext and (L.ctxTop + L.ctxH + L.stackGap) or L.ctxTop
  L.logBottom = L.composeH + L.stackGap
  L.logH = L.listH - L.logTop - L.logBottom
  return L
end

-- One pill at most: Snoozed > From Feed > Trade. Returns a PILLS key or nil.
function WhispersPage.PillKind(tag, snoozed)
  if snoozed then return "SNOOZED" end
  if tag == "FEED" or tag == "TRADE" then return tag end
  return nil
end

-- One-line preview of the newest message; mine starts "You: ". Links show as their [Name].
function WhispersPage.Snippet(thread)
  local msgs = thread and thread.msgs
  local last = msgs and msgs[#msgs]
  if not last then return "" end
  local text = ns.Util.PlainText(last.x):gsub("[\r\n]+", " ")
  if last.d == "out" then return "You: " .. text end
  return text
end

-- What one list row shows. now = monotonic seconds.
function WhispersPage.RowModel(thread, now, snoozed, compact)
  local kind = WhispersPage.PillKind(thread.tag, snoozed)
  local pill = kind and PILLS[kind]
  local unread = thread.unread or 0
  return {
    key = thread.key,
    name = thread.name,
    class = thread.class,
    age = ns.Whispers.Age((now or 0) - (thread.lastAt or 0)),
    snippet = WhispersPage.Snippet(thread),
    pill = kind,
    pillText = pill and (compact and pill.short or pill.label) or nil,
    unread = unread,
    muted = snoozed and true or false,
    bright = unread > 0 and not snoozed,
  }
end

-- The selection stays while its thread exists. A removed one moves to the newest thread. With none selected, the
-- newest is taken only once the page is on screen.
function WhispersPage.PickSelection(list, selected, shown)
  if selected then
    for i = 1, #list do
      if list[i].key == selected then return selected end
    end
  elseif not shown then
    return nil
  end
  return list[1] and list[1].key or nil
end

function WhispersPage.MetaText(threads, unread)
  return string.format("%d %s \194\183 %s unread", threads, threads == 1 and "thread" or "threads",
    unread > 99 and "99+" or tostring(unread))
end

function WhispersPage.EmptyText(minutes)
  return string.format("Whispers you send or receive in a city appear here, one thread per player. Threads are kept "
    .. "in memory only and are cleared %d minutes after you leave a city.", tonumber(minutes) or 15)
end

----------------------------------------------------------------------
-- State
----------------------------------------------------------------------
local function model()
  return ns.WhisperIO and ns.WhisperIO.Model() or nil
end

-- Read live: the snooze is never copied into a thread, and a lapsed one no longer counts.
function WhispersPage.IsSnoozed(key)
  local c = ns.C and ns.C()
  local expiry = c and c.snoozes and c.snoozes[key]
  return type(expiry) == "number" and expiry > ns.Now()
end

local function pageVisible()
  return page and page:IsVisible() and true or false
end

function WhispersPage.Selected()
  return selectedKey
end

local function updateBadge(m)
  local total = m:UnreadTotal(WhispersPage.IsSnoozed)
  local MW = ns.MainWindow
  if MW and MW.SetTabCount then MW.SetTabCount("WHISPERS", total, total) end
  return total
end

----------------------------------------------------------------------
-- Rows
----------------------------------------------------------------------
local function nameColor(class)
  local tbl = rawget(_G, "RAID_CLASS_COLORS")
  local c = tbl and class and tbl[class]
  if type(c) == "table" and type(c.r) == "number" then return c.r, c.g, c.b end
  return NEUTRAL_NAME[1], NEUTRAL_NAME[2], NEUTRAL_NAME[3]
end

local function pressRow(row, down)
  local d = down and 1 or 0
  row.Content:ClearAllPoints()
  row.Content:SetPoint("TOPLEFT", row, "TOPLEFT", d, -d)
  row.Content:SetPoint("BOTTOMRIGHT", row, "BOTTOMRIGHT", d, -d)
end

local function buildRow(row)
  W.RowArt(row, { wash = false })

  row.Wash = row:CreateTexture(nil, "BACKGROUND")
  row.Wash:SetAllPoints()
  row.Wash:SetColorTexture(0.91, 0.73, 0.23, 0.16)
  row.Line = row:CreateTexture(nil, "ARTWORK")
  row.Line:SetColorTexture(C.gold[1], C.gold[2], C.gold[3], 0.75)
  row.Line:SetHeight(2)
  row.Line:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 8, 1)
  row.Line:SetPoint("BOTTOMRIGHT", row, "BOTTOMRIGHT", -8, 1)

  local box = CreateFrame("Frame", nil, row)
  row.Content = box
  pressRow(row, false)

  row.Age = W.Text(box, "caption", "", "RIGHT", "textMuted")
  row.Name = W.Text(box, "heading", "", "LEFT")
  row.Name:SetWordWrap(false)
  row.Pill = W.RoundedPill(box, 15)
  row.Badge = W.CountBadge(box)
  row.Snippet = W.Text(box, "caption", "", "LEFT", "textMuted")
  row.Snippet:SetWordWrap(false)

  row:SetScript("OnClick", function(self) WhispersPage.Select(self.key) end)
  row:SetScript("OnMouseDown", function(self) pressRow(self, true) end)
  row:SetScript("OnMouseUp", function(self) pressRow(self, false) end)
  row:HookScript("OnEnter", function(self)
    if not (self.why and GameTooltip) then return end
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:SetText(self.whyTitle, 1, 0.82, 0)
    GameTooltip:AddLine(self.why, 0.95, 0.9, 0.81, true)
    GameTooltip:Show()
  end)
  row:HookScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
end

local function markSelected(row)
  local on = row.key ~= nil and row.key == selectedKey
  row.Wash:SetShown(on)
  row.Line:SetShown(on)
end

local function paintRow(row)
  local m = model()
  local thread = m and row.key and m:Get(row.key)
  if not thread then return end
  local compact = page and page.compact
  local r = WhispersPage.RowModel(thread, ns.Clock(), WhispersPage.IsSnoozed(row.key), compact)
  local y1, y2 = compact and -6 or -10, compact and 6 or 9

  row.Age:ClearAllPoints()
  row.Age:SetPoint("TOPRIGHT", row.Content, "TOPRIGHT", -8, y1)
  row.Age:SetText(r.age)
  row.Name:ClearAllPoints()
  row.Name:SetPoint("TOPLEFT", row.Content, "TOPLEFT", 9, y1)
  row.Name:SetPoint("RIGHT", row.Age, "LEFT", -6, 0)
  row.Name:SetText(r.name)
  local cr, cg, cb = nameColor(r.class)
  row.Name:SetTextColor(cr, cg, cb, 1)
  row.Name:SetAlpha(r.muted and 0.55 or 1)

  local pill = r.pill and PILLS[r.pill]
  row.why, row.whyTitle = pill and pill.why or nil, pill and pill.label or nil
  if pill then
    local c = pill.rgb
    row.Pill:Set(r.pillText, { c[1], c[2], c[3], 0.14 }, c, c)
    row.Pill:ClearAllPoints()
    row.Pill:SetPoint("BOTTOMLEFT", row.Content, "BOTTOMLEFT", 9, y2 - 2)
    row.Pill:Show()
  else
    row.Pill:Hide()
  end

  row.Badge:ClearAllPoints()
  row.Badge:SetPoint("BOTTOMRIGHT", row.Content, "BOTTOMRIGHT", -8, y2 - 2)
  row.Badge:SetCount(r.unread, not r.muted, false)

  row.Snippet:ClearAllPoints()
  if pill then
    row.Snippet:SetPoint("LEFT", row.Pill, "RIGHT", 5, 0)
  else
    row.Snippet:SetPoint("BOTTOMLEFT", row.Content, "BOTTOMLEFT", 9, y2)
  end
  if r.unread > 0 then
    row.Snippet:SetPoint("RIGHT", row.Badge, "LEFT", -5, 0)
  else
    row.Snippet:SetPoint("RIGHT", row.Content, "RIGHT", -8, 0)
  end
  row.Snippet:SetText(r.snippet)
  W.SetColor(row.Snippet, r.bright and "text" or "textMuted")

  markSelected(row)
end

-- A released row keeps no words from a thread.
local function resetRow(row)
  row.key, row.why, row.whyTitle = nil, nil, nil
  if row.Content then
    row.Name:SetText("")
    row.Snippet:SetText("")
    pressRow(row, false)
  end
end

local function forEachRow(p, fn)
  if p.ScrollBox.ForEachFrame then p.ScrollBox:ForEachFrame(fn) end
end

----------------------------------------------------------------------
-- View
----------------------------------------------------------------------
-- Header of the selected thread. Later chunks add its meta, actions, listing bar, log and reply bar.
local function showThread(p)
  local m = model()
  local thread = m and selectedKey and m:Get(selectedKey)
  if not thread then
    p.ThreadName:SetText("")
    return
  end
  p.ThreadName:SetText(thread.name)
  local r, g, b = nameColor(thread.class)
  p.ThreadName:SetTextColor(r, g, b, 1)
end

local function scrollToSelected(p)
  local constants = rawget(_G, "ScrollBoxConstants")
  if not (selectedKey and p.ScrollBox.ScrollToElementDataByPredicate and constants) then return end
  local key = selectedKey
  p.ScrollBox:ScrollToElementDataByPredicate(function(data) return data.key == key end,
    constants.AlignNearest, nil, true)
end

local function emptyMinutes()
  local g = ns.G and ns.G()
  return g and g.whisperExpireMinutes
end

local function applyLayout(p)
  local w, h = p:GetWidth() or 0, p:GetHeight() or 0
  local L = WhispersPage.Layout(w, h, p.ContextBar:IsShown())
  local changedRows = p.compact ~= L.compact
  p.compact = L.compact

  p.Toolbar:SetHeight(L.headerH)
  p.Note:SetShown(L.showNote)
  -- the title keeps its single anchor (AD-10); only the count line moves
  p.Meta:ClearAllPoints()
  if L.compact then
    p.Meta:SetPoint("LEFT", p.Title, "RIGHT", 10, 0)
  else
    p.Meta:SetPoint("TOPLEFT", p.Title, "BOTTOMLEFT", 0, -3)
  end

  p.ListWell:ClearAllPoints()
  p.ListWell:SetPoint("TOPLEFT", p, "TOPLEFT", 0, -L.bodyTop)
  p.ListWell:SetPoint("BOTTOMLEFT", p, "BOTTOMLEFT", 0, 0)
  p.ListWell:SetWidth(L.listW)
  p.View:ClearAllPoints()
  p.View:SetPoint("TOPLEFT", p, "TOPLEFT", L.viewX, -L.bodyTop)
  p.View:SetPoint("BOTTOMRIGHT", p, "BOTTOMRIGHT", 0, 0)
  p.EmptyWell:ClearAllPoints()
  p.EmptyWell:SetPoint("TOPLEFT", p, "TOPLEFT", 0, -L.bodyTop)
  p.EmptyWell:SetPoint("BOTTOMRIGHT", p, "BOTTOMRIGHT", 0, 0)

  p.ThreadHeader:SetHeight(L.threadH)
  p.ContextBar:ClearAllPoints()
  p.ContextBar:SetPoint("TOPLEFT", p.View, "TOPLEFT", 0, -L.ctxTop)
  p.ContextBar:SetPoint("TOPRIGHT", p.View, "TOPRIGHT", 0, -L.ctxTop)
  p.ContextBar:SetHeight(L.ctxH)
  p.ComposeBar:SetHeight(L.composeH)
  p.LogWell:ClearAllPoints()
  p.LogWell:SetPoint("TOPLEFT", p.View, "TOPLEFT", 0, -L.logTop)
  p.LogWell:SetPoint("BOTTOMRIGHT", p.View, "BOTTOMRIGHT", 0, L.logBottom)

  p.EmptyBody:SetWidth(math.min(440, (w > 0 and w or DEFAULT_W) - 40))
  if changedRows then p.ListView:SetElementExtent(L.rowH) end
  return changedRows
end

local function replaceList(p, list)
  local dp = CreateDataProvider()
  for i = 1, #list do dp:Insert({ key = list[i].key }) end
  local constants = rawget(_G, "ScrollBoxConstants")
  p.ScrollBox:SetDataProvider(dp, constants and constants.RetainScrollPosition)
end

-- Brings selection, tab badge and (once built) the page up to date. Runs also while the page is hidden.
function WhispersPage.Sync()
  local m = model()
  if not m then return end
  local list = m:List()
  local before = selectedKey
  selectedKey = WhispersPage.PickSelection(list, selectedKey, pageVisible())
  local unread = updateBadge(m)
  local p = page
  if not p then return end

  local empty = #list == 0
  p.EmptyWell:SetShown(empty)
  p.ListWell:SetShown(not empty)
  p.View:SetShown(not empty)
  p.Meta:SetShown(not empty)
  p.Meta:SetText(WhispersPage.MetaText(#list, unread))
  p.EmptyBody:SetText(WhispersPage.EmptyText(emptyMinutes()))
  replaceList(p, list)
  showThread(p)

  local index
  for i = 1, #list do
    if list[i].key == selectedKey then index = i break end
  end
  if selectedKey ~= before or index ~= p.selectedIndex then scrollToSelected(p) end
  p.selectedIndex = index
end

function WhispersPage.Select(key)
  local m = model()
  if not (m and key and m:Get(key)) then return false end
  selectedKey = key
  if page then
    forEachRow(page, markSelected)
    showThread(page)
  end
  return true
end

-- Entry point for a click elsewhere in the addon: opens (or finds) the thread and shows this tab. Sends nothing.
-- opts = { class, guid, listing }.
function WhispersPage.OpenThread(name, opts)
  local MW = ns.MainWindow
  local thread = ns.WhisperIO and ns.WhisperIO.Open(name, opts)
  if not (thread and MW) then return false end
  selectedKey = thread.key
  MW.Show()
  MW.SelectTab("WHISPERS")
  WhispersPage.Sync()
  if page then scrollToSelected(page) end
  return true
end

-- 30 s: row ages and lapsed snoozes, updated in place.
local function tick()
  local m = model()
  if not (m and pageVisible()) then return end
  local unread = updateBadge(m)
  page.Meta:SetText(WhispersPage.MetaText(m.count, unread))
  forEachRow(page, paintRow)
end

local function stopTicker(p)
  if p.ticker then
    p.ticker:Cancel()
    p.ticker = nil
  end
end

----------------------------------------------------------------------
-- Build
----------------------------------------------------------------------
local function buildHeader(p)
  local tb = CreateFrame("Frame", nil, p)
  tb:SetPoint("TOPLEFT", p, "TOPLEFT", 0, 0)
  tb:SetPoint("TOPRIGHT", p, "TOPRIGHT", 0, 0)
  p.Toolbar = tb
  p.Title = W.Text(tb, "title", "Whispers", "LEFT", "gold")
  p.Title:SetPoint("TOPLEFT", tb, "TOPLEFT", TITLE_X, -4)
  p.Meta = W.Text(tb, "caption", "", "LEFT", "textMuted")
  p.Note = W.Text(tb, "caption", NOTE_LINE, "RIGHT", "textMuted")
  p.Note:SetPoint("RIGHT", tb, "RIGHT", -6, 4)
  local rule = tb:CreateTexture(nil, "ARTWORK")
  rule:SetColorTexture(C.gold[1], C.gold[2], C.gold[3], 0.85)
  rule:SetHeight(1.5)
  rule:SetPoint("BOTTOMLEFT", tb, "BOTTOMLEFT", 0, 0)
  rule:SetPoint("BOTTOMRIGHT", tb, "BOTTOMRIGHT", 0, 0)
  p.Underline = rule
end

local function buildList(p)
  local well = W.Inset(p)
  p.ListWell = well
  p.ScrollBox = CreateFrame("Frame", nil, well, "WowScrollBoxList")
  p.ScrollBox:SetPoint("TOPLEFT", well, "TOPLEFT", 4, -4)
  p.ScrollBox:SetPoint("BOTTOMRIGHT", well, "BOTTOMRIGHT", -14, 4)
  p.ScrollBar = CreateFrame("EventFrame", nil, well, "MinimalScrollBar")
  p.ScrollBar:SetPoint("TOPRIGHT", well, "TOPRIGHT", -4, -6)
  p.ScrollBar:SetPoint("BOTTOMRIGHT", well, "BOTTOMRIGHT", -4, 6)

  local view = CreateScrollBoxListLinearView(0, 0, 0, 0, 0)
  view:SetElementExtent(56)
  view:SetElementInitializer("Button", function(row, data)
    if not row.Content then buildRow(row) end
    row.key = data.key
    paintRow(row)
  end)
  if view.SetElementResetter then view:SetElementResetter(resetRow) end
  ScrollUtil.InitScrollBoxListWithScrollBar(p.ScrollBox, p.ScrollBar, view)
  p.ListView = view
end

local function buildView(p)
  local v = CreateFrame("Frame", nil, p)
  p.View = v

  local head = CreateFrame("Frame", nil, v)
  head:SetPoint("TOPLEFT", v, "TOPLEFT", 0, 0)
  head:SetPoint("TOPRIGHT", v, "TOPRIGHT", 0, 0)
  p.ThreadHeader = head
  p.ThreadName = W.Text(head, "title", "", "LEFT")
  p.ThreadName:SetPoint("LEFT", head, "LEFT", 4, 0)
  p.ThreadName:SetWordWrap(false)

  p.ContextBar = CreateFrame("Frame", nil, v)
  p.ContextBar:Hide()
  p.LogWell = W.Inset(v)
  p.ComposeBar = CreateFrame("Frame", nil, v)
  p.ComposeBar:SetPoint("BOTTOMLEFT", v, "BOTTOMLEFT", 0, 0)
  p.ComposeBar:SetPoint("BOTTOMRIGHT", v, "BOTTOMRIGHT", 0, 0)
end

local function buildEmpty(p)
  local well = W.Inset(p)
  p.EmptyWell = well
  local icon = well:CreateTexture(nil, "ARTWORK")
  icon:SetSize(32, 32)
  icon:SetPoint("BOTTOM", well, "CENTER", 0, 36)
  W.SafeIcon(icon, CHAT_ICON)
  p.EmptyIcon = icon
  p.EmptyTitle = W.Text(well, "title", "No whispers yet", "CENTER", "gold")
  p.EmptyTitle:SetPoint("TOP", icon, "BOTTOM", 0, -8)
  p.EmptyBody = W.Text(well, "body", "", "CENTER", "text")
  p.EmptyBody:SetWordWrap(true)
  p.EmptyBody:SetPoint("TOP", p.EmptyTitle, "BOTTOM", 0, -8)
  p.EmptyNative = W.Text(well, "caption", NATIVE_LINE, "CENTER", "textMuted")
  p.EmptyNative:SetPoint("TOP", p.EmptyBody, "BOTTOM", 0, -12)
end

local function buildPage(container)
  local p = CreateFrame("Frame", nil, container)
  buildHeader(p)
  buildList(p)
  buildView(p)
  buildEmpty(p)
  applyLayout(p)

  p:SetScript("OnSizeChanged", function(self)
    if applyLayout(self) then WhispersPage.Sync() end
  end)
  p:SetScript("OnShow", function(self)
    applyLayout(self)
    WhispersPage.Sync()
    if not self.ticker and C_Timer and C_Timer.NewTicker then
      self.ticker = C_Timer.NewTicker(AGE_TICK, tick)
    end
  end)
  p:SetScript("OnHide", stopTicker)
  -- MainWindow hook: the page is visible by now, so a first selection can be made.
  function p:OnTabShown()
    applyLayout(self)
    WhispersPage.Sync()
  end

  page = p
  WhispersPage.Sync()
  return p
end

----------------------------------------------------------------------
-- Events
----------------------------------------------------------------------
if ns.WhisperIO then
  -- inView needs the log: the page reports its end position once it has one.
  ns.WhisperIO.SetViewProvider(function()
    local inView = pageVisible() and page.IsAtEnd and page.IsAtEnd() or false
    return selectedKey, inView
  end)
end

ns.Bus:Register("TCUI_WHISPERS_CHANGED", WhispersPage, function() WhispersPage.Sync() end)
ns.Bus:Register("TCUI_WINDOW_SHOWN", WhispersPage, function() WhispersPage.Sync() end)
-- Snooze and Unsnooze arrive as a Store rescore.
ns.Bus:Register("TCUI_LISTINGS_CHANGED", WhispersPage, function(kind)
  if kind == "rescore" then WhispersPage.Sync() end
end)
ns.Bus:Register("TCUI_SETTINGS_CHANGED", WhispersPage, function(path)
  if path == "whisperExpireMinutes" or path == "*" then WhispersPage.Sync() end
end)

if ns.MainWindow and ns.MainWindow.RegisterPage then
  ns.MainWindow.RegisterPage("WHISPERS", function(container) return buildPage(container) end)
end
