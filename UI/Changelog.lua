-- UI/Changelog.lua: TCUI-009 standalone in-game Change Log window (AD-02 7.3-7.4, UX 10.9).
-- Modeled on CommunityDKPForever CreateChangeLog: own movable chrome frame, medallion, ruby X, in UISpecialFrames.
-- Plain NON-secure frame: Show/Hide are legal in combat; the startup auto-open is deferred until PLAYER_REGEN_ENABLED.
-- Content comes from ns.ChangelogData (Data/Changelog.lua); only entries[1] is shown.
local addonName, ns = ...

local W = ns.W
local Changelog = {}
ns.Changelog = Changelog

local FRAME_NAME = "TradeChatUIChangelogFrame"
local MAIN_NAME = "TradeChatUIMainFrame"
local WIDTH = 640
local MIN_H, MAX_H = 260, 560
local TEXT_W = 580 - 14          -- bullet text wrap width
local BULLET_GAP = 3
local CHROME_V = 38 + 10         -- Content top inset + bottom inset
local HEADING_H = 34             -- version heading band
local FOOTER_H = 40              -- bottom bar band
local KIND_TOKEN = { New = "positive", Changed = "warning", Fixed = "intentWTB", Removed = "negative" }

local frame, box, autoOpened, restoreMain, pending, clShown, heldBox

----------------------------------------------------------------------
-- Data helpers
----------------------------------------------------------------------
local function entry()
  local d = ns.ChangelogData
  return d and d.entries and d.entries[1] or nil
end

function Changelog.CurrentVersion()
  local v
  local getMeta = C_AddOns and C_AddOns.GetAddOnMetadata
  if getMeta then
    local ok, res = pcall(getMeta, addonName, "Version")
    if ok and type(res) == "string" and res ~= "" then v = res end
  end
  if not v then
    local e = entry()
    v = e and e.version
  end
  return (type(v) == "string") and v or ""
end

-- The seen state is keyed on the newest notes, so a .toc bump without new notes does not reopen the window.
function Changelog.NotesVersion()
  local e = entry()
  local v = e and e.version
  if type(v) == "string" and v ~= "" then return v end
  return Changelog.CurrentVersion()
end

----------------------------------------------------------------------
-- UISpecialFrames helpers (Esc ordering, AD-02 7.4)
----------------------------------------------------------------------
local function indexOf(name)
  for i, n in ipairs(UISpecialFrames) do if n == name then return i end end
end

local function suspendMainEsc()
  local i = indexOf(MAIN_NAME)
  if i then
    table.remove(UISpecialFrames, i)
    restoreMain = true
  end
end

local function resumeMainEsc()
  if restoreMain then
    if not indexOf(MAIN_NAME) then table.insert(UISpecialFrames, MAIN_NAME) end
    restoreMain = false
  end
end

-- Esc race: Blizzard's CloseSpecialWindows iterates UISpecialFrames with pairs(); re-inserting the main frame
-- synchronously inside our OnHide lets that same loop see and close it. Defer the restore by one frame.
local function noteShown()
  clShown = true
  suspendMainEsc()
end

local function noteHidden()
  clShown = false
  if C_Timer and C_Timer.After then
    C_Timer.After(0, function()
      if not clShown then resumeMainEsc() end
    end)
  else
    resumeMainEsc()
  end
end
Changelog._noteShown, Changelog._noteHidden = noteShown, noteHidden   -- test hooks

-- AD-11 3.1: a focused overlay edit box would take the first Esc, so hold its focus while we are shown.
local function holdOverlayFocus()
  local getFocus = rawget(_G, "GetCurrentKeyBoardFocus")
  local focus = getFocus and getFocus()
  if focus and focus.isOverlayInput then
    heldBox = focus
    focus:ClearFocus()
  end
end

local function restoreOverlayFocus()
  local held = heldBox
  heldBox = nil
  if held and held:IsVisible() then held:SetFocus() end
end

----------------------------------------------------------------------
-- Write rules (BR-3/4): only an auto-open that closes with the box checked, or an explicit checkbox click, writes.
----------------------------------------------------------------------
local function onClosed()
  if autoOpened and box and box:GetChecked() then
    ns.DB.Set("lastSeenChangelogVersion", Changelog.NotesVersion())
  end
  autoOpened = false
end

----------------------------------------------------------------------
-- Build
----------------------------------------------------------------------
-- Pure: kind -> { label text, color token } (AD-05 3.8)
function Changelog.KindTag(kind)
  local token = KIND_TOKEN[kind]
  if token then return { tostring(kind):upper(), token } end
  return { tostring(kind):upper(), "text" }
end

local TAG_W, TAG_H, TAG_GAP = 76, 18, 10
local WARM_TINT = { 0.95, 0.88, 0.78 }   -- same Rock canvas tint as MainWindow (C66)

local function colorOf(token)
  return (W.C and W.C[token]) or { 1, 1, 1, 1 }
end

local function buildBullets(child, e)
  local y = 0
  local rows = {}
  local textW = TEXT_W + 14 - TAG_W - TAG_GAP
  for _, note in ipairs((e and e.notes) or {}) do
    local row = CreateFrame("Frame", nil, child)
    row:SetPoint("TOPLEFT", child, "TOPLEFT", 0, -y)
    row:SetWidth(TEXT_W + 14)
    local tag = Changelog.KindTag(note.kind or "")
    local pill = W.Pill(row, TAG_H)
    pill:SetPoint("TOPLEFT", row, "TOPLEFT", 0, -1)
    pill:Set(tag[1], tag[2])
    local fs = row:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    fs:SetPoint("TOPLEFT", row, "TOPLEFT", TAG_W + TAG_GAP, 0)
    fs:SetWidth(textW)
    fs:SetJustifyH("LEFT")
    fs:SetJustifyV("TOP")
    fs:SetWordWrap(true)
    fs:SetText(tostring(note.text or ""))
    local h = math.max(TAG_H + 2, math.ceil(fs:GetStringHeight() or 14))
    row:SetHeight(h)
    local hair = row:CreateTexture(nil, "ARTWORK")
    local tq = colorOf("trimQuiet")
    hair:SetColorTexture(tq[1], tq[2], tq[3], 0.6)
    hair:SetHeight(1)
    hair:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 0, -(BULLET_GAP + 1) / 2)
    hair:SetPoint("BOTTOMRIGHT", row, "BOTTOMRIGHT", 0, -(BULLET_GAP + 1) / 2)
    rows[#rows + 1] = row
    y = y + h + BULLET_GAP + 4
  end
  return y
end

local function build()
  if frame then return frame end
  local e = entry()
  local f = W.CreateChromeFrame(FRAME_NAME, UIParent, "TradeChatUI Change Log")
  frame = f
  f:SetFrameStrata(W.WINDOW_OVERLAY_STRATA)   -- the main window's toplevel raise cannot cover us
  f:SetToplevel(true)
  f:SetMovable(true)
  W.CaptureMouse(f)
  f:SetClampedToScreen(true)
  f:SetClampRectInsets(-13, 0, 16, 0)
  f:RegisterForDrag("LeftButton")
  f:SetScript("OnDragStart", function(self) self:StartMoving() end)
  f:SetScript("OnDragStop", function(self) self:StopMovingOrSizing() end)
  f:SetPoint("TOP", UIParent, "TOP", 0, -200)

  W.AttachMedallion(f)
  if f.TitleLabel then   -- snug against the medallion rim, no version in the title bar
    f.TitleLabel:SetText("TradeChatUI Change Log")
    f.TitleLabel:ClearAllPoints()
    f.TitleLabel:SetPoint("LEFT", f, "TOPLEFT", 47, -11)
    f.TitleLabel:SetPoint("RIGHT", f, "TOPRIGHT", -40, -11)
  end
  if f.Bg and f.Bg.SetVertexColor then f.Bg:SetVertexColor(WARM_TINT[1], WARM_TINT[2], WARM_TINT[3]) end
  -- Native X (AD-05 2.1 / O-3): template-owned CloseButton, raised above the NineSlice border.
  local close = f.CloseButton
  if close and close.SetScript then
    close:Show()
    close:SetAlpha(1)
    close:EnableMouse(true)
    close:SetScript("OnClick", function() f:Hide() end)
    local lvl = (f.NineSlice and f.NineSlice.GetFrameLevel and f.NineSlice:GetFrameLevel() or f:GetFrameLevel()) + 10
    if close:GetFrameLevel() < lvl then close:SetFrameLevel(lvl) end
  else
    close = W.CloseButton(f, function() f:Hide() end)
    close:SetFrameLevel(f:GetFrameLevel() + 20)
    close:SetPoint("CENTER", f, "TOPRIGHT", -22, -11)
    f.TCUIClose = close
  end

  -- Version heading (the only place the version shows, BR-8 / AC-11)
  local head = W.Text(f.Content, "readout", "Version " .. ((e and e.version) or Changelog.CurrentVersion()), "CENTER", "gold")
  head:SetPoint("TOP", f.Content, "TOP", 0, -4)
  f.Heading = head

  -- "What's New" card with a scroll region
  local card = W.Inset(f.Content)
  card:SetPoint("TOPLEFT", f.Content, "TOPLEFT", 0, -HEADING_H)
  card:SetPoint("BOTTOMRIGHT", f.Content, "BOTTOMRIGHT", 0, FOOTER_H)
  local sf = CreateFrame("ScrollFrame", nil, card)
  sf:SetPoint("TOPLEFT", card, "TOPLEFT", 10, -8)
  sf:SetPoint("BOTTOMRIGHT", card, "BOTTOMRIGHT", -26, 8)
  local child = CreateFrame("Frame", nil, sf)
  child:SetWidth(TEXT_W + 14)
  sf:SetScrollChild(child)

  local bodyH = buildBullets(child, e)
  local capText = ns.ChangelogData and ns.ChangelogData.caption
  local rule = child:CreateTexture(nil, "ARTWORK")
  rule:SetColorTexture(W.C.trimQuiet[1], W.C.trimQuiet[2], W.C.trimQuiet[3], 1)
  rule:SetHeight(1)
  rule:SetPoint("TOPLEFT", child, "TOPLEFT", 0, -(bodyH + 6))
  rule:SetPoint("TOPRIGHT", child, "TOPRIGHT", 0, -(bodyH + 6))
  local cap = W.Text(child, "caption", capText or "Maintained by Vapok", "LEFT", "textMuted")
  cap:SetPoint("TOPLEFT", child, "TOPLEFT", 0, -(bodyH + 14))
  local childH = bodyH + 14 + 16
  child:SetHeight(childH)

  -- Auto height clamp 260-560
  local want = CHROME_V + HEADING_H + FOOTER_H + childH + 20
  local height = math.max(MIN_H, math.min(MAX_H, want))
  f:SetSize(WIDTH, height)

  -- Scrollbar: native MinimalScrollBar when available, else a slim muted-bronze rail.
  local bar = W.FromTemplate and W.FromTemplate("EventFrame", card, "MinimalScrollBar")
  local su = rawget(_G, "ScrollUtil")
  local native = false
  local rail, thumb
  if bar and su and su.InitScrollFrameWithScrollBar then
    bar:SetPoint("TOPRIGHT", card, "TOPRIGHT", -8, -8)
    bar:SetPoint("BOTTOMRIGHT", card, "BOTTOMRIGHT", -8, 8)
    if bar.SetHideIfUnscrollable then bar:SetHideIfUnscrollable(true) end
    native = pcall(su.InitScrollFrameWithScrollBar, sf, bar)
    f.ScrollBar = bar
  end
  if not native then
    if bar and bar.Hide then bar:Hide() end
    rail = CreateFrame("Frame", nil, card)
    rail:SetWidth(4)
    rail:SetPoint("TOPRIGHT", card, "TOPRIGHT", -8, -8)
    rail:SetPoint("BOTTOMRIGHT", card, "BOTTOMRIGHT", -8, 8)
    local track = rail:CreateTexture(nil, "BACKGROUND")
    track:SetAllPoints()
    track:SetColorTexture(W.C.bg0[1], W.C.bg0[2], W.C.bg0[3], 0.5)
    thumb = rail:CreateTexture(nil, "ARTWORK")
    thumb:SetWidth(4)
    thumb:SetColorTexture(W.C.trimQuiet[1], W.C.trimQuiet[2], W.C.trimQuiet[3], 0.9)   -- muted bronze, never bright gold
    rail:Hide()
    f.Rail = rail
  end

  local function viewH() return sf:GetHeight() or 0 end
  local function maxScroll() return math.max(0, childH - viewH()) end
  local function updateRail()
    local ms = maxScroll()
    if not rail then return end
    if ms <= 0 then
      rail:Hide(); sf:SetVerticalScroll(0)
      return
    end
    rail:Show()
    local railH = rail:GetHeight() or 1
    local thumbH = math.max(18, railH * viewH() / childH)
    thumb:SetHeight(thumbH)
    thumb:ClearAllPoints()
    thumb:SetPoint("TOP", rail, "TOP", 0, -((railH - thumbH) * (sf:GetVerticalScroll() / ms)))
  end
  sf:EnableMouseWheel(true)
  sf:SetScript("OnMouseWheel", function(self, delta)
    local ms = maxScroll()
    if ms <= 0 then return end
    self:SetVerticalScroll(math.max(0, math.min(ms, self:GetVerticalScroll() - delta * 40)))
    updateRail()
  end)
  sf:SetScript("OnSizeChanged", updateRail)
  f.UpdateRail = updateRail

  -- Footer
  box = W.CheckBox(f.Content, "Don't show again for this version", function(checked)
    ns.DB.Set("lastSeenChangelogVersion", checked and Changelog.NotesVersion() or "")
  end)
  box:SetPoint("BOTTOMLEFT", f.Content, "BOTTOMLEFT", 14, 8)
  f.DontShow = box
  local btn = W.Button(f.Content, "Close", "primary", 100, 30)
  btn:SetPoint("BOTTOMRIGHT", f.Content, "BOTTOMRIGHT", -14, 0)
  btn:SetScript("OnClick", function() f:Hide() end)
  f.CloseBtn = btn

  -- Esc: first Esc closes the Change Log only (main window's Esc entry is suspended while we are shown)
  if not indexOf(FRAME_NAME) then table.insert(UISpecialFrames, FRAME_NAME) end
  f:SetScript("OnShow", function(self)
    noteShown()
    holdOverlayFocus()
    self:Raise()
    sf:SetVerticalScroll(0)
    updateRail()
  end)
  f:SetScript("OnHide", function()
    noteHidden()
    restoreOverlayFocus()
    onClosed()
  end)
  f:Hide()
  return f
end

----------------------------------------------------------------------
-- Public API
----------------------------------------------------------------------
-- manual = true: opened on demand (header icon); never writes the seen version on its own.
function Changelog.Open(manual)
  local f = build()
  if manual then
    autoOpened = false
    box:SetChecked(ns.G().lastSeenChangelogVersion == Changelog.NotesVersion())
  else
    autoOpened = true
    box:SetChecked(true)   -- Gate 1 U-1: checked by default on an auto-open
  end
  f:Show()
  f:Raise()
end

function Changelog.Close()
  if frame and frame:IsShown() then frame:Hide() end
end

function Changelog.Toggle()
  if frame and frame:IsShown() then
    Changelog.Close()
  else
    Changelog.Open(true)
  end
end

----------------------------------------------------------------------
-- Startup sequencing (BR-5): fresh install -> Welcome only (silently seen); upgrade -> Change Log only; defer in combat.
----------------------------------------------------------------------
local function inCombat()
  return InCombatLockdown and InCombatLockdown() and true or false
end

ns.Bus:Register("TCUI_PLAYER_LOGIN", Changelog, function()
  C_Timer.After(2, function()
    local current = Changelog.NotesVersion()
    local surface, markSeen = ns.DB.StartupSurface(ns.G(), current)
    if markSeen then ns.DB.Set("lastSeenChangelogVersion", current) end
    if surface == "CHANGELOG" then
      if inCombat() then pending = true else Changelog.Open(false) end
    end
  end)
end)

ns.Bus:Register("PLAYER_REGEN_ENABLED", Changelog, function()
  if pending then
    pending = false
    Changelog.Open(false)
  end
end)
