-- UI/MainWindow.lua: main window shell (AD-01 sec 7.2, UX sec 2).
-- One named frame (TradeChatUIMainFrame), unified 5-tab strip, shared footer, first-run tip.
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
  { key = "ADVERTISE",  label = "Advertise" },
}
local TAB_INDEX = {}
for i, t in ipairs(MW.TABS) do TAB_INDEX[t.key] = i end

local FEED_TABS = { SELLING = true, BUYING = true, SERVICES = true }
local frame            -- built lazily
local tabButtons = {}  -- key -> button
local tabCounts = {}   -- key -> { unseen, total }
local builders = {}    -- key -> function(container, key) -> page frame
local pages = {}       -- key -> built page frame
local activeKey
local adStripState, adStripInfo = "stopped", nil
local statsTicker

----------------------------------------------------------------------
-- Helpers
----------------------------------------------------------------------
local function titleText()
  return "TradeChatUI"   -- no version suffix (AD-02 BR-9; version lives in the Change Log)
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
local tabStrip      -- unnamed bottom-tab holder
local atlasTabs = false
local relayoutTabs

local function refreshTab(key)
  local b = tabButtons[key]
  if not b then return end
  b:SetActive(key == activeKey)
  if FEED_TABS[key] then
    local c = tabCounts[key]
    b:SetCount(c and c.unseen or 0, c and c.total or 0)
  end
  relayoutTabs()
end

-- Deterministic width / label centring (AD-03 sec 4.2): pure function of label width + badge/pip slot.
relayoutTabs = function()
  local prev
  for _, def in ipairs(MW.TABS) do
    local t = tabButtons[def.key]
    if t then
      local badge, pip = t.Badge, t.Dot
      local slot = (badge and badge:IsShown() and (badge:GetWidth() + 6)) or (pip and pip:IsShown() and 14) or 0
      if atlasTabs then
        local labelW = t.Text:GetStringWidth() or 0
        t:SetWidth(math.max(78, math.ceil(labelW + 36 + slot)))
        t.Text:ClearAllPoints()
        t.Text:SetPoint("CENTER", t, "CENTER", -slot / 2, t.active and 0 or -2)
        t:ClearAllPoints()
        if prev then t:SetPoint("TOPLEFT", prev, "TOPRIGHT", 3, 0)
        else t:SetPoint("TOPLEFT", tabStrip, "TOPLEFT", 0, 0) end
      else
        t:SetWidth(math.max(110, (t.Label:GetStringWidth() or 0) + 24 + slot))
        t.Label:ClearAllPoints()
        t.Label:SetPoint("CENTER", t, "CENTER", -slot / 2, 0)
      end
      prev = t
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
    tabButtons[def.key] = t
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
    if ok then page = res end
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
  cell.Caption:SetPoint("TOPLEFT", cell, "TOPLEFT", 0, 0)
  cell.Value = W.Text(cell, "body", "0", "LEFT")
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

-- Ad status text/dot/buttons: normal strip, compact (hidden), or Advertise-tab "Campaign" mode (Gate 1 G-3a).
function MW.FitAdStatus()
  local ft = frame and frame.Footer
  if not (ft and ft.AdText) then return end
  local text, dot = ft.AdText, ft.AdDot
  local running = adStripState ~= "stopped"
  text:ClearAllPoints()
  if activeKey == "ADVERTISE" then
    ft.AdButton:Hide(); ft.AdReadyButton:Hide()
    text:SetPoint("RIGHT", ft, "RIGHT", -14, CAP_NUDGE_Y)
    text:SetText(running and "Campaign running" or "Campaign stopped")
    W.SetColor(text, running and "positive" or "textMuted")
    if running then dot:SetToken("positive") end
    text:SetShown(true)
    dot:SetShown(running)
  else
    text:SetPoint("RIGHT", ft.AdButton, "LEFT", -10, CAP_NUDGE_Y)
    ft.AdButton:SetShown(adStripState ~= "ready")
    ft.AdReadyButton:SetShown(adStripState == "ready")
    text:SetShown(not footerCompact)
    dot:SetShown(not footerCompact and running)
  end
  text:SetWidth(0)
  if text:IsShown() and activeKey ~= "ADVERTISE" then
    local buttonLeft = (ft:GetWidth() or 0) - 10 - 128
    local available = buttonLeft - 10 - ((ft.CheckRight or 0) + 16) - 14
    if available > 0 and (text:GetStringWidth() or 0) > available then text:SetWidth(available) end
  end
end

local function buildFooter(f)
  local ft = W.Card(f.Content)
  ft:SetHeight(46)
  ft:SetPoint("BOTTOMLEFT", f.Content, "BOTTOMLEFT", 0, 0)
  ft:SetPoint("BOTTOMRIGHT", f.Content, "BOTTOMRIGHT", 0, 0)
  f.Footer = ft

  ft.Measure = W.Text(ft, "body", "99,999", "LEFT")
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
    t:SetColorTexture(C.rule[1], C.rule[2], C.rule[3], 1)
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
local function buildTip(f)
  -- Scrim: dims the page area only (never the title bar, tabs, rail or footer) and blocks page clicks.
  local scrim = CreateFrame("Frame", nil, f)
  scrim:SetAllPoints(f.PageArea)
  scrim:SetFrameLevel(f:GetFrameLevel() + 40)
  scrim:EnableMouse(true)
  local dim = scrim:CreateTexture(nil, "BACKGROUND")
  dim:SetAllPoints(scrim)
  dim:SetColorTexture(0, 0, 0, 0.60)
  scrim:Hide()

  -- Card: 420x266 (AD-03 sec 3.7; was 248), gold border + inner rule, drop shadow behind.
  local tip = W.NewFrame(scrim)
  tip:SetSize(420, 266)
  tip:SetPoint("CENTER", scrim, "CENTER", 0, 0)
  tip:SetFrameLevel(scrim:GetFrameLevel() + 2)
  W.Paint(tip, "bg1", { 0.851, 0.678, 0.2, 1 }, "card")
  local shadow = tip:CreateTexture(nil, "BACKGROUND", nil, -8)
  shadow:SetColorTexture(0, 0, 0, 0.5)
  shadow:SetPoint("TOPLEFT", tip, "TOPLEFT", 4, -4)
  shadow:SetPoint("BOTTOMRIGHT", tip, "BOTTOMRIGHT", 6, -6)
  local inner = W.NewFrame(tip)
  inner:SetPoint("TOPLEFT", tip, "TOPLEFT", 5, -5)
  inner:SetPoint("BOTTOMRIGHT", tip, "BOTTOMRIGHT", -5, 5)
  inner:SetFrameLevel(tip:GetFrameLevel() + 1)
  W.Paint(inner, { 0, 0, 0, 0 }, "trimQuiet")

  tip.Title = W.Text(tip, "title", "Welcome to TradeChatUI", "CENTER", "gold")
  tip.Title:SetPoint("TOP", tip, "TOP", 0, -14)
  local rule = tip:CreateTexture(nil, "ARTWORK")
  rule:SetColorTexture(C.trimQuiet[1], C.trimQuiet[2], C.trimQuiet[3], 0.9)
  rule:SetHeight(1)
  rule:SetPoint("TOPLEFT", tip, "TOPLEFT", 14, -38)
  rule:SetPoint("TOPRIGHT", tip, "TOPRIGHT", -14, -38)

  tip.Body = W.Text(tip, "body", "", "LEFT")
  tip.Body:SetPoint("TOPLEFT", tip, "TOPLEFT", 18, -48)
  tip.Body:SetWidth(384)
  tip.Body:SetJustifyV("TOP")
  tip.Body:SetWordWrap(true)
  tip.Body:SetText(table.concat({
    W.Colorize("gold", "Selling / Buying") .. " \226\128\148 WTS and WTB goods from all of Trade.",
    W.Colorize("gold", "Services") .. " \226\128\148 Crafting and class services, offers (WTS / LFW) and requests (LF / WTB).",
    W.Colorize("gold", "All | Relevant") .. " \226\128\148 Relevant keeps only rows that fit you; matches are gold in All.",
    W.Colorize("gold", "Trade Chat") .. " - the live Trade scroll with a compose bar, quiet by default.",
    W.Colorize("gold", "Advertise") .. " - post your own ad. The game requires a real click, so nothing is ever auto-sent.",
    "Trade is hidden from your regular chat tabs by default. Untick Hide Trade in chat windows at the bottom to bring it back.",
  }, "\n"))   -- single breaks: 6 entries (~11 wrapped lines) must clear the footer controls at 266 high
  tip.Dont = W.CheckBox(tip, "Don't show again", nil)
  tip.Dont:SetPoint("BOTTOMLEFT", tip, "BOTTOMLEFT", 16, 16)
  tip.Dont:SetChecked(true)
  tip.Ok = W.Button(tip, "Got it", "primary", 106, 28)
  tip.Ok:SetPoint("BOTTOMRIGHT", tip, "BOTTOMRIGHT", -16, 14)
  tip.Ok:SetScript("OnClick", function()
    if tip.Dont:GetChecked() then ns.DB.Set("firstRunDone", true) end
    scrim:Hide()
  end)
  scrim.Card = tip
  f.Tip = scrim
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

  -- Title: snug against the medallion (right rim x=41, 6 px gap; AD-02 sec 5.2)
  if f.TitleLabel then
    f.TitleLabel:SetText(titleText())
    f.TitleLabel:ClearAllPoints()
    f.TitleLabel:SetPoint("LEFT", f, "TOPLEFT", 47, -11)
    f.TitleLabel:SetPoint("RIGHT", f, "TOPRIGHT", -92, -11)
  end

  -- Header rail (right to left, centred y=-11): ruby X @ -22, gear @ -52, Change Log scroll @ -78
  if f.CloseButton and f.CloseButton.Hide then   -- hide the template's own close button
    f.CloseButton:Hide()
    f.CloseButton:SetAlpha(0)
    f.CloseButton:EnableMouse(false)
  end
  local close = W.CloseButton(f, function() f:Hide() end)
  close:SetFrameLevel(f:GetFrameLevel() + 20)
  close:SetPoint("CENTER", f, "TOPRIGHT", -22, -11)
  f.TCUIClose = close
  local gear = W.IconButton(f, "gear", 18, "Options")
  gear:SetFrameLevel(f:GetFrameLevel() + 20)
  gear:SetPoint("CENTER", f, "TOPRIGHT", -52, -11)
  gear:SetScript("OnClick", function() if ns.OpenOptions then ns.OpenOptions() end end)
  f.OptionsButton = gear
  local scroll = W.IconButton(f, "changelog", 18, "Change Log", function()
    return "Version " .. ((ns.Changelog and ns.Changelog.CurrentVersion()) or "")
  end)
  scroll:SetFrameLevel(f:GetFrameLevel() + 20)
  scroll:SetPoint("CENTER", f, "TOPRIGHT", -78, -11)
  scroll:SetScript("OnClick", function() if ns.Changelog then ns.Changelog.Toggle() end end)
  f.ChangelogButton = scroll

  buildFooter(f)

  f.PageArea = CreateFrame("Frame", nil, f.Content)
  f.PageArea:SetPoint("TOPLEFT", f.Content, "TOPLEFT", 0, 0)
  f.PageArea:SetPoint("BOTTOMRIGHT", f.Footer, "TOPRIGHT", 0, 8)

  buildTabs(f)

  -- Resize grip
  local grip = CreateFrame("Button", nil, f)
  grip:SetSize(16, 16)
  grip:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -2, 2)
  grip:SetFrameLevel(f:GetFrameLevel() + 50)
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
