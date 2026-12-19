-- UI/MainWindow.lua: main window shell (AD-01 §7.2, UX §2).
-- One named frame (TradeChatUIMainFrame), unified 4-tab strip, shared footer, first-run tip.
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
local TAB_H, TAB_H_ACTIVE = 28, 32

MW.TABS = {
  { key = "CAN_HELP",   label = "I Can Help" },
  { key = "MIGHT_BUY",  label = "I Might Buy" },
  { key = "TRADE_CHAT", label = "Trade Chat" },
  { key = "ADVERTISE",  label = "Advertise" },
}
local TAB_INDEX = {}
for i, t in ipairs(MW.TABS) do TAB_INDEX[t.key] = i end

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
local function version()
  local meta = (C_AddOns and C_AddOns.GetAddOnMetadata) or rawget(_G, "GetAddOnMetadata")
  local ok, v = pcall(meta, addonName, "Version")
  if ok and type(v) == "string" and v ~= "" then return v end
  return "0.1.0"
end

local function titleText()
  return "TradeChatUI " .. W.Colorize("textMuted", "v" .. version())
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
local function tabLabelText(key)
  local def = MW.TABS[TAB_INDEX[key]]
  local text = def.label
  local c = tabCounts[key]
  if c and (key == "CAN_HELP" or key == "MIGHT_BUY") then
    if (c.unseen or 0) > 0 and key ~= activeKey then
      text = text .. "  " .. W.Colorize("gold", c.unseen)
    elseif (c.total or 0) > 0 then
      text = text .. "  " .. W.Colorize("textMuted", c.total)
    end
  end
  return text
end

local function refreshTab(key)
  local b = tabButtons[key]
  if not b then return end
  local active = (key == activeKey)
  b.Label:SetText(tabLabelText(key))
  if active then
    b:SetHeight(TAB_H_ACTIVE)
    W.Paint(b, "trim", "gold")
    W.SetColor(b.Label, "badgeText")
  else
    b:SetHeight(TAB_H)
    W.Paint(b, b.hover and "bg3" or "bg2", b.hover and "trim" or "line")
    W.SetColor(b.Label, b.hover and "text" or "textMuted")
  end
  b:SetWidth(math.max(96, b.Label:GetStringWidth() + 34))
end

local function buildTabs(f)
  local prev
  for _, def in ipairs(MW.TABS) do
    local b = W.NewFrame(f, "Button")
    b:SetHeight(TAB_H)
    b.key = def.key
    b.Label = W.Text(b, "heading", def.label, "CENTER")
    b.Label:SetPoint("LEFT", b, "LEFT", 8, 0)
    b.Label:SetPoint("RIGHT", b, "RIGHT", -8, 0)
    b.Dot = W.Dot(b, 8)
    b.Dot:SetPoint("TOPRIGHT", b, "TOPRIGHT", -6, -6)
    b.Dot:Hide()
    if prev then
      b:SetPoint("BOTTOMLEFT", prev, "BOTTOMRIGHT", 4, 0)
    else
      b:SetPoint("BOTTOMLEFT", f, "TOPLEFT", 70, -3)
    end
    b:SetScript("OnEnter", function(self) self.hover = true; refreshTab(self.key) end)
    b:SetScript("OnLeave", function(self) self.hover = false; refreshTab(self.key) end)
    b:SetScript("OnClick", function(self) MW.SelectTab(self.key) end)
    tabButtons[def.key] = b
    prev = b
  end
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
  if visible then
    b.Dot:SetToken(color or "positive")
    b.Dot:Show()
  else
    b.Dot:Hide()
  end
end

function MW.SetTabCount(key, unseen, total)
  tabCounts[key] = { unseen = unseen or 0, total = total or 0 }
  refreshTab(key)
end

----------------------------------------------------------------------
-- Footer: stats (SC-7) + suppression + ad strip
----------------------------------------------------------------------
local function statCell(parent, caption, anchor, x, width, tip)
  local cell = CreateFrame("Frame", nil, parent)
  cell:SetSize(width, 34)
  cell:SetPoint("LEFT", anchor, anchor == parent and "LEFT" or "RIGHT", x, 0)
  cell.Caption = W.Text(cell, "label", caption, "LEFT", "textMuted")
  cell.Caption:SetPoint("TOPLEFT", cell, "TOPLEFT", 0, -2)
  cell.Value = W.Text(cell, "body", "0", "LEFT")
  cell.Value:SetPoint("TOPLEFT", cell.Caption, "BOTTOMLEFT", 0, -2)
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
  local live = 0
  if ns.Store and ns.Store.Count then
    local ok, n = pcall(ns.Store.Count)
    if ok and type(n) == "number" then live = n end
  end
  f.Footer.Seen.Value:SetText(tostring(seen))
  f.Footer.Dropped.Value:SetText(W.Colorize("gold", string.format("%d (%d%%)", dropped, pct)))
  f.Footer.Live.Value:SetText(tostring(live))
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

local function buildFooter(f)
  local ft = W.Card(f.Content)
  ft:SetHeight(46)
  ft:SetPoint("BOTTOMLEFT", f.Content, "BOTTOMLEFT", 0, 0)
  ft:SetPoint("BOTTOMRIGHT", f.Content, "BOTTOMRIGHT", 0, 0)
  f.Footer = ft

  local pad = CreateFrame("Frame", nil, ft)
  pad:SetSize(1, 1)
  pad:SetPoint("LEFT", ft, "LEFT", 12, 0)
  ft.Seen = statCell(ft, "TRADE LINES SEEN", pad, 0, 120,
    "Trade channel lines captured this session.")
  ft.Dropped = statCell(ft, "CHATTER DROPPED", ft.Seen, 6, 120,
    "Conversation lines kept out of the listing feed (they remain in the Trade Chat tab).")
  ft.Live = statCell(ft, "LIVE LISTINGS", ft.Dropped, 6, 100,
    "Listings currently held in the feed. They expire after the listing lifetime.")

  ft.Suppress = W.Checkbox(ft, "Hide Trade in chat windows", function(on)
    ns.DB.Set("suppressNativeTrade", on)
  end)
  ft.Suppress:SetPoint("LEFT", ft.Live, "RIGHT", 20, 0)
  W.AttachTooltip(ft.Suppress, "Hide Trade in chat windows",
    "Trade lines are hidden in default chat frames. TradeChatUI still captures everything. Untick to restore.")

  -- Ad strip (wired by TCUI-004 through MW.SetAdStrip)
  ft.AdButton = W.Button(ft, "Start in Advertise", "normal", 128, 26)
  ft.AdButton:SetPoint("RIGHT", ft, "RIGHT", -10, 0)
  ft.AdButton:SetScript("OnClick", adClick)
  ft.AdReadyButton = W.Button(ft, "Post Ad", "ready", 128, 26)
  ft.AdReadyButton:SetPoint("RIGHT", ft, "RIGHT", -10, 0)
  ft.AdReadyButton:SetScript("OnClick", adClick)
  ft.AdReadyButton:Hide()
  ft.AdText = W.Text(ft, "caption", "", "RIGHT")
  ft.AdText:SetPoint("RIGHT", ft.AdButton, "LEFT", -8, 0)
  ft.AdText:SetWidth(150)
  ft.AdDot = W.Dot(ft, 8)
  ft.AdDot:SetPoint("RIGHT", ft.AdText, "LEFT", -6, 0)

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
  applyAdStrip()
end

----------------------------------------------------------------------
-- First-run tip (TCUI-005 BR-5)
----------------------------------------------------------------------
local function buildTip(f)
  local tip = W.Card(f, "Welcome to TradeChatUI")
  tip:SetSize(500, 214)
  tip:SetFrameLevel(f:GetFrameLevel() + 40)
  tip:SetPoint("TOPLEFT", f.PageArea, "TOPLEFT", 30, -24)
  tip:Hide()
  tip.Body = W.Text(tip, "body", "", "LEFT")
  tip.Body:SetPoint("TOPLEFT", tip, "TOPLEFT", 14, -36)
  tip.Body:SetWidth(470)
  tip.Body:SetJustifyV("TOP")
  tip.Body:SetWordWrap(true)
  tip.Body:SetText(table.concat({
    W.Colorize("gold", "I Can Help") .. " - WTB / LF requests you can fill.",
    W.Colorize("gold", "I Might Buy") .. " - WTS listings that match your needs.",
    W.Colorize("gold", "Trade Chat") .. " - the live Trade scroll with a compose bar, quiet by default.",
    W.Colorize("gold", "Advertise") .. " - post your own ad. The game requires a real click, so nothing is ever auto-sent.",
  }, "\n\n"))
  tip.Dont = W.Checkbox(tip, "Don't show again", nil)
  tip.Dont:SetPoint("BOTTOMLEFT", tip, "BOTTOMLEFT", 14, 12)
  tip.Dont:SetChecked(true)
  tip.Ok = W.Button(tip, "Got it", "primary", 90, 26)
  tip.Ok:SetPoint("BOTTOMRIGHT", tip, "BOTTOMRIGHT", -14, 10)
  tip.Ok:SetScript("OnClick", function()
    if tip.Dont:GetChecked() then ns.DB.Set("firstRunDone", true) end
    tip:Hide()
  end)
  f.Tip = tip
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
  if f.TitleLabel then f.TitleLabel:SetText(titleText()) end
  f:SetFrameStrata("DIALOG")
  f:SetFrameLevel(10)
  f:SetToplevel(true)
  f:SetMovable(true)
  f:SetResizable(true)
  f:EnableMouse(true)
  f:SetClampedToScreen(true)
  f:SetClampRectInsets(-13, 0, 38, 0)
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

  -- Right cluster: close (template's own, or ruby fallback) + gear
  local close = f.CloseButton
  if not close then
    close = W.GlyphButton(f, "X", "primary", 24, 24)
    close:SetPoint("TOPRIGHT", f, "TOPRIGHT", -10, -6)
    close:SetScript("OnClick", function() f:Hide() end)
    f.CloseButton = close
  end
  local gear = W.GlyphButton(f, "", "normal", 22, 20)
  gear:SetPoint("RIGHT", close, "LEFT", -6, 0)
  gear.Icon = gear:CreateTexture(nil, "OVERLAY")
  gear.Icon:SetSize(14, 14)
  gear.Icon:SetPoint("CENTER")
  gear.Icon:SetTexture("Interface\\Buttons\\UI-OptionsButton")
  gear.Icon:SetVertexColor(C.textMuted[1], C.textMuted[2], C.textMuted[3], 1)
  gear:HookScript("OnEnter", function(self) self.Icon:SetVertexColor(C.gold[1], C.gold[2], C.gold[3], 1) end)
  gear:HookScript("OnLeave", function(self) self.Icon:SetVertexColor(C.textMuted[1], C.textMuted[2], C.textMuted[3], 1) end)
  gear:SetScript("OnClick", function() if ns.OpenOptions then ns.OpenOptions() end end)
  W.AttachTooltip(gear, "Options", nil, "ANCHOR_BOTTOM")
  f.OptionsButton = gear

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

  -- Responsive footer (UX §2.6): narrow windows drop the ad status text
  f:SetScript("OnSizeChanged", function(self, w)
    local narrow = (w or self:GetWidth()) < 900
    self.Footer.AdText:SetShown(not narrow)
    self.Footer.AdDot:SetShown(not narrow and adStripState ~= "stopped")
  end)

  buildTip(f)

  f:SetScript("OnShow", function(self)
    if not activeKey or not pages[activeKey] then
      MW.SelectTab(windowDB().tab or "CAN_HELP")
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
  ns.Bus:Register("TCUI_AD_STATE", MW, function(name, info) syncAdState(name, info) end)
  ns.Bus:Register("TCUI_SETTINGS_CHANGED", MW, function(path)
    if path == "suppressNativeTrade" or path == "*" then syncSuppressBox() end
  end)
end
