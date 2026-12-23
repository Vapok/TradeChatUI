-- UI/MainWindow.lua: main window shell (AD-01 sec 7.2, UX sec 2).
-- One named frame (TradeChatUIMainFrame), unified 6-tab strip, shared footer, first-run tip.
-- Pages plug in through MainWindow.RegisterPage(key, builder) so FeedPage / TradeChatPage / AdvertisePage
-- never require changes here. Persists position, size and active tab ONLY (SC-9).
local addonName, ns = ...

local W = ns.W
local C = W.C

local MW = {}
ns.MainWindow = MW

local FRAME_NAME = "TradeChatUIMainFrame"
local DEFAULT_W, DEFAULT_H = 1000, 600
local MIN_W, MIN_H, MAX_W, MAX_H = 760, 400, 1400, 1000

MW.TABS = {
  { key = "SELLING",    label = "Selling" },
  { key = "BUYING",     label = "Buying" },
  { key = "SERVICES",   label = "Services" },
  { key = "TRADE_CHAT", label = "Trade Chat" },
  { key = "WHISPERS",   label = "Whispers" },
  { key = "ADVERTISE",  label = "Advertise" },
}
local TAB_INDEX = {}
for i, t in ipairs(MW.TABS) do TAB_INDEX[t.key] = i end

local FOREVER_BG_TINT = { 0.95, 0.88, 0.78 }   -- AD-05 3.2 / G-1A: lighter Rock canvas
local FOOTER_H = 52
local FEED_TABS = { SELLING = true, BUYING = true, SERVICES = true }
local COUNTED_TABS = { SELLING = true, BUYING = true, SERVICES = true, WHISPERS = true }
local frame            -- built lazily
local tabButtons = {}  -- key -> button
local tabCounts = {}   -- key -> { unseen, total }
local builders = {}    -- key -> function(container, key) -> page frame
local pages = {}       -- key -> built page frame
local activeKey
local adStripState, adStripInfo = "stopped", nil
local statsTicker
local tabStrip      -- unnamed bottom-tab holder

----------------------------------------------------------------------
-- Helpers
----------------------------------------------------------------------
local function titleText()
  return "TradeChatUI"   -- no version suffix (AD-02 BR-9; version lives in the Change Log)
end

-- Font object by name, tolerant of a missing global (headless / older client).
local function setFO(fs, name)
  local fo = rawget(_G, name)
  if fs and fo and fs.SetFontObject then fs:SetFontObject(fo) end
end

-- AD-05 2.1: pure. A header control must sit strictly above the NineSlice border (level 500) and above the
-- tab strip / medallion that were raised relative to it. levels = { nine, frame, tab, medallion }.
function MW.HeaderLevel(levels)
  levels = levels or {}
  local nine = tonumber(levels.nine) or 0
  local base = math.max(nine, tonumber(levels.frame) or 0, tonumber(levels.tab) or 0, tonumber(levels.medallion) or 0)
  return math.max(base, nine + 5) + 15   -- nine 500 -> 520 (> 501, > tab 501, > medallion 505)
end

local function headerLevelOf(f)
  local nine = f.NineSlice and f.NineSlice:GetFrameLevel() or 0
  return MW.HeaderLevel({
    nine = nine, frame = f:GetFrameLevel(),
    tab = tabStrip and tabStrip:GetFrameLevel() or (nine + 1),
    medallion = f.Medallion and f.Medallion:GetFrameLevel() or (nine + 5),
  })
end

local function windowDB()
  return ns.G().window
end

local function saveGeometry()
  if not frame then return end
  local left, top, w, h = frame:GetLeft(), frame:GetTop(), frame:GetWidth(), frame:GetHeight()
  if not (left and top) then return end
  local parentTop = UIParent:GetTop() or 0
  ns.DB.Set("window.x", left)
  ns.DB.Set("window.y", top - parentTop)
  ns.DB.Set("window.w", w)
  ns.DB.Set("window.h", h)
  -- re-anchor to a plain TOPLEFT (StartMoving/StartSizing leave arbitrary anchors)
  local win = windowDB()
  frame:ClearAllPoints()
  frame:SetPoint("TOPLEFT", UIParent, "TOPLEFT", win.x or left, win.y or (top - parentTop))
end

----------------------------------------------------------------------
-- Tabs
----------------------------------------------------------------------
local atlasTabs = false
local relayoutTabs

local function refreshTab(key)
  local b = tabButtons[key]
  if not b then return end
  b:SetActive(key == activeKey)
  if COUNTED_TABS[key] then
    local c = tabCounts[key]
    b:SetCount(c and c.unseen or 0, c and c.total or 0)
  end
  relayoutTabs()
end

-- AD-09 sec 4: six tabs must fit the 760 px minimum window, so padding steps down before anything clips.
local TAB_GAP, TAB_INSET = 3, 12
local TAB_PADS = { 36, 24, 16 }
local TAB_MIN, TAB_MIN_TIGHT = 78, 64

-- Pure. tabs = { { label = labelWidth, slot = 0 | 14 | badgeWidth + 6 }, ... }; minWidth applies at pad 36.
-- Returns pad, widths, rightEdge: the first pad whose strip ends 12 px inside the window, else the last.
function MW.TabLayout(tabs, frameWidth, minWidth)
  local full = minWidth or TAB_MIN
  local limit = (tonumber(frameWidth) or 0) - TAB_INSET
  local pad, widths, rightEdge
  for i, p in ipairs(TAB_PADS) do
    local min = i == 1 and full or math.min(full, TAB_MIN_TIGHT)
    pad, widths, rightEdge = p, {}, TAB_INSET
    for n, t in ipairs(tabs) do
      widths[n] = math.max(min, math.ceil((t.label or 0) + p + (t.slot or 0)))
      rightEdge = rightEdge + widths[n] + (n > 1 and TAB_GAP or 0)
    end
    if rightEdge <= limit then break end
  end
  return pad, widths, rightEdge
end

-- Deterministic width / label centring (AD-03 sec 4.2). Widths come from MW.TabLayout; a button is only
-- touched when its width, slot or active state changed.
relayoutTabs = function()
  local buttons, tabs = {}, {}
  for _, def in ipairs(MW.TABS) do
    local t = tabButtons[def.key]
    if t then
      local badge, pip = t.Badge, t.Dot
      local slot = (badge and badge:IsShown() and (badge:GetWidth() + 6)) or (pip and pip:IsShown() and 14) or 0
      local text = atlasTabs and t.Text or t.Label
      buttons[#buttons + 1] = t
      tabs[#tabs + 1] = { label = text:GetStringWidth() or 0, slot = slot }
    end
  end
  local frameW = frame and frame:GetWidth() or 0
  if frameW <= 0 then frameW = DEFAULT_W end
  local _, widths = MW.TabLayout(tabs, frameW)
  for i, t in ipairs(buttons) do
    local slot = tabs[i].slot
    if t.layoutW ~= widths[i] then
      t.layoutW = widths[i]
      t:SetWidth(widths[i])
    end
    if t.layoutSlot ~= slot or t.layoutActive ~= t.active then
      t.layoutSlot, t.layoutActive = slot, t.active
      local text = atlasTabs and t.Text or t.Label
      text:ClearAllPoints()
      text:SetPoint("CENTER", t, "CENTER", -slot / 2, (atlasTabs and not t.active) and -2 or 0)
    end
  end
end

local function tabMethods(t)
  function t:SetCount(unseen, total)
    local u = tonumber(unseen) or 0
    local n = tonumber(total)
    if n == nil or n <= 0 then n = u end
    self.Badge:SetCount(n, u > 0 and not self.active, self.active)
    relayoutTabs()
  end
  function t:SetDot(token)
    if not token then
      if self.Dot then self.Dot:Hide() end
    else
      if not self.Dot then
        self.Dot = W.Dot(self, 8)
        if self.Text then self.Dot:SetPoint("LEFT", self.Text, "RIGHT", 6, 0)
        else self.Dot:SetPoint("RIGHT", self, "RIGHT", -8, 0) end
      end
      self.Dot:SetToken(token)
      self.Dot:Show()
    end
    relayoutTabs()
  end
end

local function atlasSize(name, dw, dh)
  local ct = rawget(_G, "C_Texture")
  if ct and ct.GetAtlasInfo then
    local ok, info = pcall(ct.GetAtlasInfo, name)
    if ok and type(info) == "table" and info.width and info.height then return info.width, info.height end
  end
  return dw, dh
end

local function hasAtlas(strip)
  local ct = rawget(_G, "C_Texture")
  if not (ct and ct.GetAtlasInfo) then return false end
  local ok, info = pcall(ct.GetAtlasInfo, "uiframe-tab-left")
  if not (ok and info) then return false end
  local probe = strip:CreateTexture(nil, "BACKGROUND")
  local can = type(probe.SetAtlas) == "function"
  probe:Hide()
  return can
end

-- 3-piece atlas group: endcaps at native atlas size, tiled centre between them.
local function makeGroup(t, left, right, center, dw, dh, drop)
  local g = {}
  local lw, lh = atlasSize(left, dw, dh)
  local rw, rh = atlasSize(right, dw, dh)
  g.L = t:CreateTexture(nil, "BACKGROUND")
  g.L:SetAtlas(left)
  g.L:SetSize(lw, lh)
  g.L:SetPoint("TOPLEFT", t, "TOPLEFT", 0, drop)
  g.R = t:CreateTexture(nil, "BACKGROUND")
  g.R:SetAtlas(right)
  g.R:SetSize(rw, rh)
  g.R:SetPoint("TOPRIGHT", t, "TOPRIGHT", 0, drop)
  g.C = t:CreateTexture(nil, "BACKGROUND")
  g.C:SetAtlas(center)
  g.C:SetHorizTile(true)
  g.C:SetPoint("TOPLEFT", g.L, "TOPRIGHT", 0, 0)
  g.C:SetPoint("BOTTOMRIGHT", g.R, "BOTTOMLEFT", 0, 0)
  function g:Show(on)
    self.L:SetShown(on)
    self.R:SetShown(on)
    self.C:SetShown(on)
  end
  return g
end

local function buildAtlasTabs(strip)
  if not hasAtlas(strip) then return false end
  local prev
  for i, def in ipairs(MW.TABS) do
    local t = CreateFrame("Button", nil, strip)
    t:SetHeight(32)
    t:SetID(i)
    t.key = def.key
    t.Off = makeGroup(t, "uiframe-tab-left", "uiframe-tab-right", "_uiframe-tab-center", 16, 32, -3)
    t.On = makeGroup(t, "uiframe-activetab-left", "uiframe-activetab-right", "_uiframe-activetab-center", 16, 36, 2)
    t.Hi = t:CreateTexture(nil, "HIGHLIGHT")
    t.Hi:SetAtlas("_uiframe-tab-center")
    t.Hi:SetBlendMode("ADD")
    t.Hi:SetAlpha(0.4)
    t.Hi:SetPoint("TOPLEFT", t, "TOPLEFT", 4, -4)
    t.Hi:SetPoint("BOTTOMRIGHT", t, "BOTTOMRIGHT", -4, 4)
    t.Text = t:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    t.Text:SetText(def.label)
    t.Badge = W.CountBadge(t)
    t.Badge:SetPoint("LEFT", t.Text, "RIGHT", 6, 0)
    tabMethods(t)
    function t:SetActive(on)
      self.active = on and true or false
      self.Badge:SetActiveTab(self.active)
      self.On:Show(self.active)
      self.Off:Show(not self.active)
      self.Text:SetFontObject(self.active and GameFontHighlight or GameFontNormal)
    end
    t:SetScript("OnClick", function(self) MW.SelectTab(self.key) end)
    t:SetActive(false)
    if prev then t:SetPoint("TOPLEFT", prev, "TOPRIGHT", 3, 0)
    else t:SetPoint("TOPLEFT", strip, "TOPLEFT", 0, 0) end
    tabButtons[def.key] = t
    prev = t
  end
  atlasTabs = true
  return true
end

local function buildFallbackTabs(strip)
  local prev
  for _, def in ipairs(MW.TABS) do
    local t = W.Button(strip, def.label, "normal", 110, 26)
    t.key = def.key
    t.Badge = W.CountBadge(t)
    t.Badge:SetPoint("RIGHT", t, "RIGHT", -6, 0)
    t.Sel = t:CreateTexture(nil, "OVERLAY")
    t.Sel:SetColorTexture(C.gold[1], C.gold[2], C.gold[3], 1)
    t.Sel:SetHeight(2)
    t.Sel:SetPoint("BOTTOMLEFT", t, "BOTTOMLEFT", 0, 0)
    t.Sel:SetPoint("BOTTOMRIGHT", t, "BOTTOMRIGHT", 0, 0)
    t.Sel:Hide()
    tabMethods(t)
    function t:SetActive(on)
      self.active = on and true or false
      self.Sel:SetShown(self.active)
      self.Badge:SetActiveTab(self.active)
    end
    t:SetScript("OnClick", function(self) MW.SelectTab(self.key) end)
    if prev then t:SetPoint("TOPLEFT", prev, "TOPRIGHT", 3, 0)
    else t:SetPoint("TOPLEFT", strip, "TOPLEFT", 0, 0) end
    tabButtons[def.key] = t
    prev = t
  end
end

local function buildTabs(f)
  local strip = CreateFrame("Frame", nil, f)
  strip:SetFrameLevel(((f.NineSlice and f.NineSlice:GetFrameLevel()) or f:GetFrameLevel()) + 1)
  strip:SetPoint("TOPLEFT", f, "BOTTOMLEFT", 12, 2)
  strip:SetSize(1, 1)
  tabStrip = strip
  local ok = pcall(buildAtlasTabs, strip) and atlasTabs
  if not ok then
    for k, t in pairs(tabButtons) do t:Hide(); tabButtons[k] = nil end
    atlasTabs = false
    buildFallbackTabs(strip)
  end
  relayoutTabs()
end

----------------------------------------------------------------------
-- Header clearance (AD-10): every page's top-left header text starts right of the medallion.
-- Contract: name that element page.Title or set page.HeaderLead; it has a single anchor,
-- set in the builder, and layout code must not re-anchor it.
----------------------------------------------------------------------
MW.HEADER_GAP = 6
-- pure: left inset (page coords) that keeps header content `gap` px right of the medallion
function MW.HeaderInset(medX, medSize, contentX, gap)
  return math.max(0, math.ceil(medX + medSize + gap - contentX))
end
MW.HEADER_INSET = MW.HeaderInset(-13, 54, 12, MW.HEADER_GAP)   -- 35 (mirrors W.AttachMedallion, Content x)

function MW.ApplyHeaderClearance(page)
  local lead = page and (page.HeaderLead or page.Title)
  if not (lead and lead.GetPoint) then return false end
  local point, rel, relPoint, x, y = lead:GetPoint(1)
  if not point then return false end
  if (x or 0) < MW.HEADER_INSET then lead:SetPoint(point, rel, relPoint, MW.HEADER_INSET, y or 0) end
  return true
end

----------------------------------------------------------------------
-- Pages
----------------------------------------------------------------------
function MW.RegisterPage(key, builder)
  if not TAB_INDEX[key] or type(builder) ~= "function" then return false end
  builders[key] = builder
  return true
end

local function buildPage(key)
  if pages[key] or not frame then return pages[key] end
  local page
  local builder = builders[key]
  if builder then
    local ok, res = ns.SafeCall(builder, frame.PageArea, key)
    if ok then
      page = res
      ns.SafeCall(MW.ApplyHeaderClearance, page)
    end
  end
  if not page then   -- placeholder until the owning ticket's page registers
    page = CreateFrame("Frame", nil, frame.PageArea)
    local card = W.Card(page)
    card:SetAllPoints()
    local fs = W.Text(card, "body", MW.TABS[TAB_INDEX[key]].label .. " is coming soon.", "CENTER", "textMuted")
    fs:SetPoint("CENTER")
  end
  page:SetParent(frame.PageArea)
  page:ClearAllPoints()
  page:SetAllPoints(frame.PageArea)
  page:Hide()
  pages[key] = page
  return page
end

function MW.GetPage(key)
  return pages[key]
end

function MW.SelectTab(key)
  if not TAB_INDEX[key] then return false end
  if not frame then MW.Create() end
  local old = activeKey
  if old and old ~= key and pages[old] then
    pages[old]:Hide()
    if pages[old].OnTabHidden then ns.SafeCall(pages[old].OnTabHidden, pages[old]) end
  end
  activeKey = key
  ns.DB.Set("window.tab", key)
  for k in pairs(tabButtons) do refreshTab(k) end
  local page = buildPage(key)
  if page then
    page:Show()
    if page.OnTabShown then ns.SafeCall(page.OnTabShown, page) end
  end
  if ns.Bus then ns.Bus:Fire("TCUI_TAB_CHANGED", key, old) end
  return true
end

function MW.SetTabDot(key, visible, color)
  local b = tabButtons[key]
  if not b then return end
  b:SetDot(visible and (color or "positive") or nil)
end

function MW.SetTabCount(key, unseen, total)
  tabCounts[key] = { unseen = unseen or 0, total = total or 0 }
  refreshTab(key)
end

-- Badge n = All count in ALL mode, Relevant count in RELEVANT mode; gold when unseen relevant rows exist (AD-03 sec 3.4).
function MW.UpdateTabCounts()
  if not (ns.Store and ns.Store.TabCounts) then return end
  local counts = ns.Store.TabCounts()
  local filters = ns.G().feedFilter
  for key in pairs(FEED_TABS) do
    local c = counts[key]
    if c then
      local relevantMode = type(filters) == "table" and filters[key] == "RELEVANT"
      MW.SetTabCount(key, c.unseen, relevantMode and c.relevant or c.all)
    end
  end
end

----------------------------------------------------------------------
-- Footer: stats (SC-7) + suppression + ad strip
----------------------------------------------------------------------
local STAT_CAPTIONS = {
  Seen = { "TRADE LINES SEEN", "LINES SEEN" },
  Dropped = { "CHATTER DROPPED", "DROPPED" },
  Captured = { "CAPTURED (ALL)", "CAPTURED" },
  Matches = { "YOUR MATCHES", "MATCHES" },
}
local STAT_ORDER = { "Seen", "Dropped", "Captured", "Matches" }
local CAP_NUDGE_Y = 0
local footerCompact = false

-- Holder = exact two-line ink box (caption on top, value on bottom); sized in layoutFooter.
local function statCell(parent, caption, tip)
  local cell = CreateFrame("Frame", nil, parent)
  cell:SetSize(60, 24)
  cell.Caption = W.Text(cell, "label", caption, "LEFT", "textMuted")
  setFO(cell.Caption, "GameFontNormalSmall")
  cell.Caption:SetPoint("TOPLEFT", cell, "TOPLEFT", 0, 0)
  cell.Value = W.Text(cell, "body", "0", "LEFT")
  setFO(cell.Value, "GameFontNormalLarge")
  cell.Value:SetPoint("BOTTOMLEFT", cell, "BOTTOMLEFT", 0, 0)
  cell:EnableMouse(true)
  W.AttachTooltip(cell, caption, tip)
  return cell
end

local function updateStats()
  local f = frame
  if not (f and f.Footer and f.Footer:IsVisible()) then return end
  local st = ns.Capture and ns.Capture.stats or {}
  local seen, dropped = st.seen or 0, st.dropped or 0
  local pct = seen > 0 and math.floor(dropped / seen * 100 + 0.5) or 0
  local captured, matches = 0, 0
  if ns.Store and ns.Store.CountVisible then
    local ok, n = pcall(ns.Store.CountVisible)
    if ok and type(n) == "number" then captured = n end
    ok, n = pcall(ns.Store.CountMatches)
    if ok and type(n) == "number" then matches = n end
  end
  f.Footer.Seen.Value:SetText(tostring(seen))
  f.Footer.Dropped.Value:SetText(W.Colorize("gold", string.format("%d (%d%%)", dropped, pct)))
  f.Footer.Captured.Value:SetText(tostring(captured))
  f.Footer.Matches.Value:SetText(W.Colorize(matches > 0 and "positive" or "warning", tostring(matches)))
end

local function applyAdStrip()
  local ft = frame and frame.Footer
  if not ft then return end
  local state, info = adStripState, adStripInfo or {}
  local dot, text, normalBtn, readyBtn = ft.AdDot, ft.AdText, ft.AdButton, ft.AdReadyButton
  normalBtn:Show(); readyBtn:Hide()
  if state == "ready" then
    dot:SetToken("positive"); dot:Show()
    text:SetText("Ready to post"); W.SetColor(text, "positive")
    normalBtn:Hide(); readyBtn:Show()
    readyBtn:SetText(info.buttonText or "Post Ad")
  elseif state == "cooling" then
    dot:SetToken("warning"); dot:Show()
    text:SetText("Cooling down " .. (info.clock or "")); W.SetColor(text, "warning")
    normalBtn:SetText("Post Ad " .. (info.clock or "")); normalBtn:Disable()
  elseif state == "blocked" then
    dot:SetToken("negative"); dot:Show()
    text:SetText(info.reason or "Blocked"); W.SetColor(text, "negative")
    normalBtn:SetText("Post Ad"); normalBtn:Disable()
  else   -- stopped
    dot:Hide()
    text:SetText("Not running"); W.SetColor(text, "textMuted")
    normalBtn:SetText("Start in Advertise"); normalBtn:Enable()
  end
  if state ~= "cooling" and state ~= "blocked" and state ~= "ready" then normalBtn:Enable() end
  MW.FitAdStatus()
end

-- state: "stopped" | "cooling" | "ready" | "blocked"; info = { clock?, reason?, buttonText?, onClick? }
function MW.SetAdStrip(state, info)
  adStripState = state or "stopped"
  adStripInfo = info
  applyAdStrip()
end

local function adClick()
  if adStripState == "ready" then
    -- Hardware click -> the single send path. Synchronous; never deferred to a timer (BR-8).
    if ns.Advertiser and ns.Advertiser.PostNow then ns.Advertiser.PostNow() end
  elseif adStripState == "stopped" then
    MW.SelectTab("ADVERTISE")
  elseif adStripInfo and adStripInfo.onClick then
    ns.SafeCall(adStripInfo.onClick)
  end
end

-- Maps an Advertiser FSM state name + info to the footer strip / tab dot (pure; UX 2.8, 3.5).
-- Returns stripState ("stopped"|"cooling"|"ready"|"blocked"), stripInfo, dotColor|nil.
function MW.AdStripFor(name, info)
  info = info or {}
  if name == "READY" then
    return "ready", { buttonText = "Post Ad" }, "positive"
  elseif name == "COOLING" or name == "POSTED" then
    local sec = math.max(0, math.ceil(tonumber(info.remaining) or 0))
    return "cooling", { clock = string.format("%02d:%02d", math.floor(sec / 60), sec % 60) }, "warning"
  elseif name == "POSTING" then
    return "cooling", { clock = "" }, "warning"
  elseif name == "BLOCKED" or name == "FAILED" then
    local reason = info.reason and ns.Advertiser and ns.Advertiser.ReasonText(info.reason) or "Blocked"
    return "blocked", { reason = reason }, "warning"
  end
  return "stopped", nil, nil
end

local function syncAdState(name, info)
  local state, sinfo, dot = MW.AdStripFor(name, info)
  MW.SetAdStrip(state, sinfo)
  MW.SetTabDot("ADVERTISE", dot ~= nil, dot)
end

local function syncAdFromAdvertiser()
  if ns.Advertiser and ns.Advertiser.Info then
    local i = ns.Advertiser.Info()
    syncAdState(i.state, i)
  end
end

local function syncSuppressBox()
  if frame and frame.Footer then
    frame.Footer.Suppress:SetChecked(ns.G().suppressNativeTrade and true or false)
  end
end

-- Re-measure and place every footer child on the one midline (all anchors LEFT/RIGHT/CENTER at y = 0).
local function layoutFooter(ft)
  local compact = (ft:GetWidth() or 0) < 900
  footerCompact = compact
  local x = 12
  local lastSepX = x
  for i, key in ipairs(STAT_ORDER) do
    local h = ft[key]
    h.Caption:SetText(STAT_CAPTIONS[key][compact and 2 or 1])
    ft.Measure:SetText(key == "Dropped" and "99,999 (100%)" or "99,999")
    local w = math.ceil(math.max(h.Caption:GetStringWidth() or 0, ft.Measure:GetStringWidth() or 0))
    h:SetWidth(w)
    h:SetHeight(math.ceil(h.Caption:GetStringHeight() or 0) + 2 + math.ceil(ft.Measure:GetStringHeight() or 0))
    h:ClearAllPoints()
    h:SetPoint("LEFT", ft, "LEFT", x, 0)
    x = x + w
    lastSepX = x + 11
    local sep = ft.Seps[i]
    sep:ClearAllPoints()
    sep:SetPoint("CENTER", ft, "LEFT", lastSepX, 0)
    x = x + 22
  end
  ft.Suppress:ClearAllPoints()
  ft.Suppress:SetPoint("LEFT", ft, "LEFT", lastSepX + 22, 0)
  local lw = (ft.Suppress.Label and ft.Suppress.Label:GetStringWidth()) or 0
  ft.CheckRight = lastSepX + 22 + 17 + 6 + lw
  MW.FitAdStatus()
end

-- Pure: does the footer carry the right-hand ad strip on this tab? (false on Advertise, AD-05 X-2)
function MW.FooterAdStrip(key)
  return key ~= "ADVERTISE"
end

-- Ad status text/dot/buttons: normal strip, compact (hidden), or Advertise-tab "Campaign" mode (Gate 1 G-3a).
function MW.FitAdStatus()
  local ft = frame and frame.Footer
  if not (ft and ft.AdText) then return end
  local text, dot = ft.AdText, ft.AdDot
  local running = adStripState ~= "stopped"
  text:ClearAllPoints()
  if not MW.FooterAdStrip(activeKey) then
    -- X-2: on Advertise the campaign status lives once, beside Start/Stop campaign in the Composer.
    text:Hide(); dot:Hide()
    ft.AdButton:Hide(); ft.AdReadyButton:Hide()
  else
    text:SetPoint("RIGHT", ft.AdButton, "LEFT", -10, CAP_NUDGE_Y)
    ft.AdButton:SetShown(adStripState ~= "ready")
    ft.AdReadyButton:SetShown(adStripState == "ready")
    text:SetShown(not footerCompact)
    dot:SetShown(not footerCompact and running)
  end
  text:SetWidth(0)
  if text:IsShown() and MW.FooterAdStrip(activeKey) then
    local buttonLeft = (ft:GetWidth() or 0) - 10 - 128
    local available = buttonLeft - 10 - ((ft.CheckRight or 0) + 16) - 14
    if available > 0 and (text:GetStringWidth() or 0) > available then text:SetWidth(available) end
  end
end

local function buildFooter(f)
  local ft = W.Inset(f.Content)
  ft:SetHeight(FOOTER_H)
  ft:SetPoint("BOTTOMLEFT", f.Content, "BOTTOMLEFT", 0, 0)
  ft:SetPoint("BOTTOMRIGHT", f.Content, "BOTTOMRIGHT", 0, 0)
  f.Footer = ft

  ft.Measure = W.Text(ft, "body", "99,999", "LEFT")
  setFO(ft.Measure, "GameFontNormalLarge")
  ft.Measure:Hide()
  ft.Seen = statCell(ft, STAT_CAPTIONS.Seen[1], "Trade channel lines captured this session.")
  ft.Dropped = statCell(ft, STAT_CAPTIONS.Dropped[1],
    "Conversation lines kept out of the listing feed (they remain in the Trade Chat tab).")
  ft.Captured = statCell(ft, STAT_CAPTIONS.Captured[1],
    "Trade listings seen from all players within the listing lifetime (snoozed senders excluded). Click to open Trade Chat.")
  ft.Captured:SetScript("OnMouseUp", function() MW.SelectTab("TRADE_CHAT") end)
  ft.Matches = statCell(ft, STAT_CAPTIONS.Matches[1],
    "Captured listings that match you (professions, class services, recipes, bag items, watchlist). The Relevant filter on Selling, Buying and Services shows only these.")

  ft.Seps = {}
  for i = 1, 4 do
    local t = ft:CreateTexture(nil, "ARTWORK")
    t:SetColorTexture(0.851, 0.678, 0.2, 0.28)   -- #D9AD33 at 28%
    t:SetSize(1, 28)
    ft.Seps[i] = t
  end

  ft.Suppress = W.Checkbox(ft, "Hide Trade in chat windows", function(on)
    ns.DB.Set("suppressNativeTrade", on)
  end)
  W.AttachTooltip(ft.Suppress, "Hide Trade in chat windows",
    "Trade lines are hidden in default chat frames. TradeChatUI still captures everything. Untick to restore.")

  -- Ad strip (wired by TCUI-004 through MW.SetAdStrip)
  ft.AdButton = W.Button(ft, "Start in Advertise", "normal", 128, 30)
  ft.AdButton:SetPoint("RIGHT", ft, "RIGHT", -10, 0)
  ft.AdButton:SetScript("OnClick", adClick)
  ft.AdReadyButton = W.Button(ft, "Post Ad", "ready", 128, 30)
  ft.AdReadyButton:SetPoint("RIGHT", ft, "RIGHT", -10, 0)
  ft.AdReadyButton:SetScript("OnClick", adClick)
  ft.AdReadyButton:Hide()
  ft.AdText = W.Text(ft, "caption", "", "RIGHT")
  ft.AdText:SetWordWrap(false)
  ft.AdText:SetPoint("RIGHT", ft.AdButton, "LEFT", -10, CAP_NUDGE_Y)
  ft.AdDot = W.Dot(ft, 8)
  ft.AdDot:SetPoint("RIGHT", ft.AdText, "LEFT", -6, 0)

  ft:SetScript("OnSizeChanged", function(self) layoutFooter(self) end)
  ft:SetScript("OnShow", function()
    updateStats()
    syncAdFromAdvertiser()
    if not statsTicker and C_Timer and C_Timer.NewTicker then
      statsTicker = C_Timer.NewTicker(1, function()
        updateStats()
        if ns.Advertiser and ns.Advertiser.IsRunning() then syncAdFromAdvertiser() end   -- live cooldown clock
      end)
    end
  end)
  ft:SetScript("OnHide", function()
    if statsTicker then statsTicker:Cancel(); statsTicker = nil end
  end)
  syncSuppressBox()
  layoutFooter(ft)
  applyAdStrip()
end

-- /tcui debug footer: every element's vertical centre vs the footer midline (gate2_11 regression probe).
function MW.DebugFooter()
  local ft = frame and frame.Footer
  if not ft then ns.Print("debug footer: open the window first (/tcui)") return end
  local top, bottom = ft:GetTop(), ft:GetBottom()
  if not (top and bottom) then ns.Print("debug footer: footer not laid out yet; show the window first") return end
  local centre = (top + bottom) / 2
  local function probe(name, obj)
    if not (obj and obj.GetTop and obj:GetTop() and obj:GetBottom()) then
      ns.Print(string.format("  %s: not laid out", name)) return
    end
    local dy = ((obj:GetTop() + obj:GetBottom()) / 2) - centre
    ns.Print(string.format("  %s dy = %.1f %s", name, dy, math.abs(dy) > 1 and "FAIL" or "OK"))
  end
  ns.Print(string.format("debug footer: compact=%s width=%.0f", tostring(footerCompact), ft:GetWidth() or 0))
  for _, key in ipairs(STAT_ORDER) do probe(key, ft[key]) end
  for i = 1, 4 do probe("Sep" .. i, ft.Seps[i]) end
  probe("Suppress", ft.Suppress)
  probe("AdText", ft.AdText)
  probe(ft.AdReadyButton:IsShown() and "AdReadyButton" or "AdButton",
    ft.AdReadyButton:IsShown() and ft.AdReadyButton or ft.AdButton)
end

----------------------------------------------------------------------
-- First-run tip (TCUI-005 BR-5)
----------------------------------------------------------------------
MW.WELCOME_COPY = {
  "Selling / Buying \226\128\148 WTS and WTB goods from all of Trade.",
  "Services \226\128\148 Crafting and class services, offers (WTS / LFW) and requests (LF / WTB).",
  "All | Relevant \226\128\148 Relevant keeps only rows that fit you; matches are gold in All.",
  "Trade Chat - the live Trade scroll with a compose bar, quiet by default.",
  "Whispers - one thread per player, from anywhere. Outside a city, quiet threads clear. Memory only.",
  "Advertise - post your own ad. The game requires a real click, so nothing is ever auto-sent.",
  "Trade is hidden from your regular chat tabs by default. Untick Hide Trade in chat windows at the bottom to bring it back.",
}

-- Pure (AD-05 3.8 / G-4A). Splits each copy line at its first " <em dash> " or " - " into topic + body.
-- Lines with no separator become the footnote. topic .. sep .. body is byte-identical to the input line.
function MW.SplitWelcome(lines)
  local rows, footnote = {}, nil
  local EM = " \226\128\148 "
  for _, line in ipairs(lines or {}) do
    local em = line:find(EM, 1, true)
    local hy = line:find(" - ", 1, true)
    local at, sep
    if em and (not hy or em < hy) then at, sep = em, EM
    elseif hy then at, sep = hy, " - " end
    if at then
      rows[#rows + 1] = { topic = line:sub(1, at - 1), sep = sep, body = line:sub(at + #sep) }
    else
      footnote = footnote and (footnote .. "\n" .. line) or line
    end
  end
  return rows, footnote
end

local WELCOME_W, ROW_H = 520, 64
local WELCOME_ICONS = {
  "Interface\\Icons\\INV_Misc_Bag_08",
  "Interface\\Icons\\INV_Misc_Note_01",
  "check",
  "Interface\\ChatFrame\\UI-ChatIcon-Chat-Up",
  "Interface\\Icons\\INV_Letter_15",
  "medallion",
}

local function welcomeRow(parent, i, row)
  local r = CreateFrame("Frame", nil, parent)
  r:SetHeight(ROW_H)
  r:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, -(i - 1) * ROW_H)
  r:SetPoint("TOPRIGHT", parent, "TOPRIGHT", 0, -(i - 1) * ROW_H)
  local slot = r:CreateTexture(nil, "BACKGROUND")
  slot:SetColorTexture(0.48, 0.36, 0.14, 1)
  slot:SetSize(38, 38)
  slot:SetPoint("LEFT", r, "LEFT", 4, 2)
  local well = r:CreateTexture(nil, "BORDER")
  well:SetColorTexture(0.05, 0.04, 0.03, 1)
  well:SetSize(36, 36)
  well:SetPoint("CENTER", slot, "CENTER", 0, 0)
  local icon = r:CreateTexture(nil, "ARTWORK")
  local key = WELCOME_ICONS[i]
  if key and W.TEX[key] then
    icon:SetSize(24, 24)
    W.SafeIcon(icon, W.TEX[key])
    if key == "check" then icon:SetVertexColor(C.gold[1], C.gold[2], C.gold[3], 1) end
  else
    icon:SetSize(34, 34)
    W.SafeIcon(icon, key)
  end
  icon:SetPoint("CENTER", slot, "CENTER", 0, 0)
  local topic = r:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  topic:SetJustifyH("LEFT")
  topic:SetPoint("TOPLEFT", r, "TOPLEFT", 54, -8)
  topic:SetText(row.topic)
  local body = r:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
  body:SetJustifyH("LEFT")
  body:SetJustifyV("TOP")
  body:SetWordWrap(true)
  body:SetPoint("TOPLEFT", topic, "BOTTOMLEFT", 0, -3)
  body:SetPoint("RIGHT", r, "RIGHT", -6, 0)
  body:SetText(row.body)
  local div = r:CreateTexture(nil, "ARTWORK")
  div:SetColorTexture(0.851, 0.678, 0.2, 0.22)
  div:SetHeight(1)
  div:SetPoint("BOTTOMLEFT", r, "BOTTOMLEFT", 0, 0)
  div:SetPoint("BOTTOMRIGHT", r, "BOTTOMRIGHT", 0, 0)
  return r
end

local function buildTip(f)
  -- Scrim: dims the page area only (never the title bar, tabs, rail or footer) and blocks page clicks.
  -- AD-11: SCRIM tier with mouse and wheel capture. No dismissOnHide: the window's OnHide hides it.
  local scrim = W.Overlay(f, "SCRIM")
  scrim:SetAllPoints(f.PageArea)
  local dim = scrim:CreateTexture(nil, "BACKGROUND")
  dim:SetAllPoints(scrim)
  dim:SetColorTexture(0, 0, 0, 0.60)

  -- Card: W.Panel (AD-05 3.8), 520 wide, height = min(content, page area - 24).
  local tip = W.Panel(scrim)
  W.Backing(tip)
  tip:SetWidth(WELCOME_W)
  tip:SetPoint("CENTER", scrim, "CENTER", 0, 0)

  local rows, footnote = MW.SplitWelcome(MW.WELCOME_COPY)
  local contentH = #rows * ROW_H + (footnote and 44 or 0)
  local HEAD_H, FOOT_H = 56, 54

  tip.Title = W.Text(tip, "title", "Welcome to TradeChatUI", "CENTER", "gold")
  setFO(tip.Title, "GameFontNormalLarge")
  tip.Title:SetPoint("TOP", tip, "TOP", 0, -18)
  local rule = tip:CreateTexture(nil, "ARTWORK")
  rule:SetColorTexture(0.851, 0.678, 0.2, 0.9)
  rule:SetHeight(1.5)
  rule:SetPoint("TOPLEFT", tip, "TOPLEFT", 22, -44)
  rule:SetPoint("TOPRIGHT", tip, "TOPRIGHT", -22, -44)

  local scroll = CreateFrame("ScrollFrame", nil, tip)
  scroll:SetPoint("TOPLEFT", tip, "TOPLEFT", 22, -HEAD_H)
  scroll:SetPoint("BOTTOMRIGHT", tip, "BOTTOMRIGHT", -34, FOOT_H)
  local child = CreateFrame("Frame", nil, scroll)
  child:SetSize(WELCOME_W - 56, contentH)
  scroll:SetScrollChild(child)
  for i, row in ipairs(rows) do welcomeRow(child, i, row) end
  if footnote then
    local fn = child:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    fn:SetJustifyH("LEFT")
    fn:SetJustifyV("TOP")
    fn:SetWordWrap(true)
    fn:SetPoint("TOPLEFT", child, "TOPLEFT", 4, -(#rows * ROW_H + 10))
    fn:SetPoint("RIGHT", child, "RIGHT", -6, 0)
    fn:SetText(footnote)
    W.SetColor(fn, "textMuted")
  end
  local bar = W.FromTemplate("EventFrame", tip, "MinimalScrollBar")
  if bar then
    bar:SetPoint("TOPRIGHT", tip, "TOPRIGHT", -18, -(HEAD_H + 2))
    bar:SetPoint("BOTTOMRIGHT", tip, "BOTTOMRIGHT", -18, FOOT_H + 2)
    if bar.SetHideIfUnscrollable then bar:SetHideIfUnscrollable(true) end
    local su = rawget(_G, "ScrollUtil")
    if su and su.InitScrollFrameWithScrollBar then pcall(su.InitScrollFrameWithScrollBar, scroll, bar) end
  end
  scroll:EnableMouseWheel(true)
  scroll:SetScript("OnMouseWheel", function(self, delta)
    local maxS = math.max(0, contentH - (self:GetHeight() or 0))
    self:SetVerticalScroll(math.max(0, math.min(maxS, (self:GetVerticalScroll() or 0) - delta * 32)))
  end)

  local function fit()
    local avail = (f.PageArea:GetHeight() or 0) - 24
    local h = HEAD_H + contentH + FOOT_H
    if avail > 0 then h = math.min(h, avail) end
    tip:SetHeight(math.max(h, 160))
  end
  -- HookScript: SetScript would drop the overlay's re-elevate hook
  scrim:HookScript("OnShow", function()
    fit()
    -- Enter must not act on a box hidden under the scrim
    local getFocus = rawget(_G, "GetCurrentKeyBoardFocus")
    local box = getFocus and getFocus()
    if box and box.isOverlayInput then box:ClearFocus() end
  end)
  scrim:SetScript("OnSizeChanged", fit)

  tip.Dont = W.CheckBox(tip, "Don't show again", nil)
  tip.Dont:SetPoint("BOTTOMLEFT", tip, "BOTTOMLEFT", 22, 18)
  tip.Dont:SetChecked(true)
  local function dismiss()
    if tip.Dont:GetChecked() then ns.DB.Set("firstRunDone", true) end
    scrim:Hide()
  end
  tip.Ok = W.Button(tip, "Got it", "primary", 110, 28)
  tip.Ok:SetPoint("BOTTOMRIGHT", tip, "BOTTOMRIGHT", -22, 16)
  tip.Ok:SetScript("OnClick", dismiss)

  local x = W.FromTemplate("Button", tip, "UIPanelCloseButton")
  if x then
    x:SetPoint("TOPRIGHT", tip, "TOPRIGHT", -4, -4)
    x:SetScript("OnClick", dismiss)
  else
    x = W.CloseButton(tip, dismiss)
    x:SetPoint("TOPRIGHT", tip, "TOPRIGHT", -10, -10)
  end
  tip.Close = x
  scrim.Card = tip
  f.Tip = scrim
end

-- /tcui debug header: frame level and visibility of every header control vs the NineSlice border.
function MW.DebugHeader()
  local f = frame
  if not f then ns.Print("debug header: open the window first (/tcui)") return end
  local nine = f.NineSlice and f.NineSlice:GetFrameLevel() or 0
  ns.Print(string.format("debug header: NineSlice level=%d window level=%d", nine, f:GetFrameLevel()))
  local bad = 0
  local function probe(name, obj)
    if not obj then ns.Print("  " .. name .. ": missing") return end
    local lv = obj:GetFrameLevel()
    local ok = lv > nine
    if not ok then bad = bad + 1 end
    ns.Print(string.format("  %s level=%d shown=%s %s", name, lv, tostring(obj:IsShown()), ok and "OK" or "FAIL"))
  end
  probe("HeaderRail", f.HeaderRail)
  probe("Scroll", f.ChangelogButton)
  probe("Gear", f.OptionsButton)
  probe("CloseButton", f.CloseButton or f.TCUIClose)
  probe("Grip", f.Grip)
  ns.Print("debug header: " .. (bad == 0 and "OK" or ("FAIL (" .. bad .. " control(s) at or below NineSlice)")))
end

function MW.ShowTip()
  if not frame then MW.Create() end
  frame.Tip:Show()
end

----------------------------------------------------------------------
-- Frame construction
----------------------------------------------------------------------
function MW.Create()
  if frame then return frame end
  local f = W.CreateChromeFrame(FRAME_NAME, UIParent, titleText())
  frame = f
  f:SetFrameStrata("DIALOG")
  f:SetFrameLevel(10)
  f:SetToplevel(true)
  f:SetMovable(true)
  f:SetResizable(true)
  f:EnableMouse(true)
  f:SetClampedToScreen(true)
  f:SetClampRectInsets(-13, 0, 16, -32)
  if f.SetResizeBounds then f:SetResizeBounds(MIN_W, MIN_H, MAX_W, MAX_H) end
  f:RegisterForDrag("LeftButton")

  local win = windowDB()
  f:SetSize(win.w or DEFAULT_W, win.h or DEFAULT_H)
  f:ClearAllPoints()
  if win.x and win.y then
    f:SetPoint("TOPLEFT", UIParent, "TOPLEFT", win.x, win.y)
  else
    f:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 200, -120)
  end

  f:SetScript("OnDragStart", function(self) self:StartMoving() end)
  f:SetScript("OnDragStop", function(self) self:StopMovingOrSizing(); saveGeometry() end)

  -- Esc closes (non-secure frame: legal in combat)
  local exists = false
  for _, n in ipairs(UISpecialFrames) do if n == FRAME_NAME then exists = true break end end
  if not exists then table.insert(UISpecialFrames, FRAME_NAME) end

  W.AttachMedallion(f)

  -- Canvas tint (AD-05 3.2, G-1A)
  if f.Bg and f.Bg.SetVertexColor then f.Bg:SetVertexColor(unpack(FOREVER_BG_TINT)) end

  -- Header rail (AD-05 2.1 / O-3): everything sits above the level-500 NineSlice border.
  local hl = headerLevelOf(f)
  local close = f.CloseButton
  if close and close.SetScript then   -- template-owned native X (UIPanelCloseButton, level 510)
    close:Show()
    close:SetScript("OnClick", function() f:Hide() end)
    if close:GetFrameLevel() < hl then close:SetFrameLevel(hl) end
  else
    close = W.CloseButton(f, function() f:Hide() end)
    close:SetFrameLevel(hl)
    close:SetPoint("CENTER", f, "TOPRIGHT", -22, -11)
    f.TCUIClose = close
  end
  local rail = CreateFrame("Frame", nil, f)
  rail:SetFrameLevel(hl)
  rail:SetSize(54, 24)
  rail:SetPoint("RIGHT", close, "LEFT", -2, 0)
  f.HeaderRail = rail
  local function goldGlyph(b)
    local g = C.gold
    b.Icon:SetVertexColor(g[1], g[2], g[3], 1)
    b:SetHitRectInsets(-3, -3, -3, -3)
    b:HookScript("OnEnter", function(self) self.Icon:SetVertexColor(1, 1, 1, 1) end)
    b:HookScript("OnLeave", function(self) self.Icon:SetVertexColor(g[1], g[2], g[3], 1) end)
  end
  local gear = W.IconButton(rail, "gear", 18, "Options")
  gear:SetFrameLevel(hl)
  gear:SetPoint("RIGHT", rail, "RIGHT", -4, 0)
  gear:SetScript("OnClick", function() if ns.OpenOptions then ns.OpenOptions() end end)
  goldGlyph(gear)
  f.OptionsButton = gear
  local scroll = W.IconButton(rail, "changelog", 18, "Change Log", function()
    return "Version " .. ((ns.Changelog and ns.Changelog.CurrentVersion()) or "")
  end)
  scroll:SetFrameLevel(hl)
  scroll:SetPoint("RIGHT", gear, "LEFT", -6, 0)
  scroll:SetScript("OnClick", function() if ns.Changelog then ns.Changelog.Toggle() end end)
  goldGlyph(scroll)
  f.ChangelogButton = scroll

  -- Title: snug against the medallion (right rim x=41, 6 px gap; AD-02 sec 5.2)
  if f.TitleLabel then
    f.TitleLabel:SetText(titleText())
    f.TitleLabel:ClearAllPoints()
    f.TitleLabel:SetPoint("LEFT", f, "TOPLEFT", 47, -11)
    f.TitleLabel:SetPoint("RIGHT", rail, "LEFT", -8, 0)
  end

  buildFooter(f)

  f.PageArea = CreateFrame("Frame", nil, f.Content)
  f.PageArea:SetPoint("TOPLEFT", f.Content, "TOPLEFT", 0, 0)
  f.PageArea:SetPoint("BOTTOMRIGHT", f.Footer, "TOPRIGHT", 0, 8)

  buildTabs(f)
  f:HookScript("OnSizeChanged", function() relayoutTabs() end)

  -- Resize grip
  local grip = CreateFrame("Button", nil, f)
  f.Grip = grip
  grip:SetSize(16, 16)
  grip:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -2, 2)
  grip:SetFrameLevel(hl)  -- above the NineSlice border (AD-05 2.1)
  for i = 1, 3 do
    local s = grip:CreateTexture(nil, "OVERLAY")
    s:SetColorTexture(C.trimQuiet[1], C.trimQuiet[2], C.trimQuiet[3], 1)
    s:SetSize(2, 2 + i * 3)
    s:SetPoint("BOTTOMRIGHT", grip, "BOTTOMRIGHT", -(i - 1) * 4, 0)
  end
  grip:SetScript("OnMouseDown", function() f:StartSizing("BOTTOMRIGHT") end)
  grip:SetScript("OnMouseUp", function() f:StopMovingOrSizing(); saveGeometry() end)

  buildTip(f)

  f:SetScript("OnShow", function(self)
    if not activeKey or not pages[activeKey] then
      MW.SelectTab(windowDB().tab or "SELLING")
    end
    if not ns.G().firstRunDone then self.Tip:Show() end
    relayoutTabs()   -- label widths are reliable once shown
    syncSuppressBox()
    if ns.Bus then ns.Bus:Fire("TCUI_WINDOW_SHOWN") end
  end)
  f:SetScript("OnHide", function(self)
    self.Tip:Hide()
    if ns.Bus then ns.Bus:Fire("TCUI_WINDOW_HIDDEN") end
  end)

  f:Hide()
  return f
end

----------------------------------------------------------------------
-- Public show/hide
----------------------------------------------------------------------
function MW.Show()
  if not frame then MW.Create() end
  frame:Show()
end

function MW.Hide()
  if frame then frame:Hide() end
end

function MW.IsShown()
  return frame and frame:IsShown() or false
end

function MW.Toggle()
  if MW.IsShown() then MW.Hide() else MW.Show() end
end

function MW.GetFrame()
  return frame
end

function MW.GetActiveTab()
  return activeKey
end

if ns.Bus then
  ns.Bus:Register("TCUI_TAB_CHANGED", MW, function() applyAdStrip() end)
  ns.Bus:Register("TCUI_AD_STATE", MW, function(name, info) syncAdState(name, info) end)
  ns.Bus:Register("TCUI_SETTINGS_CHANGED", MW, function(path)
    if path == "suppressNativeTrade" or path == "*" then syncSuppressBox() end
  end)
end
