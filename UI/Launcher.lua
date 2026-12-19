-- UI/Launcher.lua: TCUI-007 chat-rail city launcher + first-in-city tutorial callout (AD-01 §14.1-14.8, §14.11).
-- A plain NON-secure Button parented to ChatFrame1ButtonFrame, anchored below the lowest shown of the native voice/channel
-- buttons (Placement A). Blizzard frames are only READ (IsShown / HookScript post-hooks); we never mutate or reparent them.
-- Zero globals: every frame is unnamed. Events use a PRIVATE frame (ns.events is single-slot per event).
local addonName, ns = ...

local Launcher = {}
ns.Launcher = Launcher

Launcher.PLACEMENT = "A"            -- "A" below the channel/voice stack (locked) | "B" above the menu button
Launcher.hooked = {}

local GAP = 4
local BTN_W, BTN_H = 27, 26
local GLYPH = "Interface\\AddOns\\TradeChatUI\\Media\\Textures\\tcui-launcher"
local WHITE = "Interface\\Buttons\\WHITE8X8"
local READY_TINT = { 1, 0.886, 0.478 }   -- #FFE27A
local GOLD_BORDER = { 0.886, 0.698, 0.29, 1 }   -- #E2B24A
local TIP_COPY = "This is your |cffffd24aTradeChatUI|r button. Click to open or hide your Trade feed, Trade Chat tab, and advertiser (only appears in cities)."

local button, tip
local lastState = { visible = false, status = "HIDDEN" }
local cueBadge, cueGlow = nil, false
local windowShown = false
local pulseGroup

local function hasAtlas(name)
  local ct = rawget(_G, "C_Texture")
  if not (ct and ct.GetAtlasInfo) then return false end
  local ok, info = pcall(ct.GetAtlasInfo, name)
  return ok and info ~= nil
end

-- Flat 1px chrome on a BackdropTemplate frame (same mixin path as UI/Widgets.lua)
local function flatBackdrop(f)
  local set = BackdropTemplateMixin and BackdropTemplateMixin.SetBackdrop
  if set then set(f, { bgFile = WHITE, edgeFile = WHITE, edgeSize = 1 }) end
end

local function launcherVisible()
  return lastState.visible == true
end

----------------------------------------------------------------------
-- Placement (A, voice-aware)
----------------------------------------------------------------------
-- Returns relativeTo, point, relPoint, x, y  (nil when chat is not built yet)
function Launcher.ResolveAnchor()
  local bf = rawget(_G, "ChatFrame1ButtonFrame")
  if not bf then return nil end
  if Launcher.PLACEMENT == "B" then
    local menu = rawget(_G, "ChatFrameMenuButton")
    if menu then return menu, "BOTTOM", "TOP", 0, GAP end
  end
  local ch = rawget(_G, "ChatFrameChannelButton")
  local mute = rawget(_G, "ChatFrameToggleVoiceMuteButton")
  local def = rawget(_G, "ChatFrameToggleVoiceDeafenButton")
  local last = (mute and mute:IsShown() and mute) or (def and def:IsShown() and def) or ch
  if last then return last, "TOP", "BOTTOM", 0, -GAP end
  return bf, "TOP", "TOP", 0, -(BTN_H + GAP)
end

local function hookVoiceButtons()
  for _, name in ipairs({ "ChatFrameToggleVoiceMuteButton", "ChatFrameToggleVoiceDeafenButton" }) do
    local b = rawget(_G, name)
    if b and not Launcher.hooked[b] and b.HookScript then
      Launcher.hooked[b] = true
      b:HookScript("OnShow", function() Launcher.Reanchor() end)
      b:HookScript("OnHide", function() Launcher.Reanchor() end)
    end
  end
end

-- Moves ONLY our own frame.
function Launcher.Reanchor()
  if not button then return end
  hookVoiceButtons()
  local rel, point, relPoint, x, y = Launcher.ResolveAnchor()
  if not rel then return end
  button:ClearAllPoints()
  button:SetPoint(point, rel, relPoint, x, y)
  Launcher.PositionTip()
end

----------------------------------------------------------------------
-- Tooltip
----------------------------------------------------------------------
local function zoneName()
  local f = rawget(_G, "GetRealZoneText") or rawget(_G, "GetZoneText")
  if not f then return "" end
  local ok, z = pcall(f)
  if ok and type(z) == "string" and not ns.IsSecret(z) then return z end
  return ""
end

local tipOpen = false      -- true while W.Tooltip is open for our button

-- Opaque W.Tooltip (F10/AC-9): solid #0B0806 backdrop, never the semi-transparent GameTooltip.
local function fillTooltip()
  local W, tt = ns.W, ns.W and ns.W.Tooltip
  if not (button and tt) then return end
  tt:Open(button, "RIGHT")
  tipOpen = true
  local C = W.C
  tt:AddLine("TradeChatUI", "gold")
  local s = lastState
  if s.status == "TRADE_AVAILABLE" then
    local z = zoneName()
    tt:AddLine(W.InlineGlyph("pip", 10, C.positive[1], C.positive[2], C.positive[3]) .. " Trade available"
      .. (z ~= "" and (" \226\128\148 " .. z) or ""), "positive")
  elseif s.status == "TRADE_NOT_JOINED" then
    tt:AddLine(W.InlineGlyph("pip", 10, C.warning[1], C.warning[2], C.warning[3]) .. " Trade not joined (in city)", "warning")
    tt:AddLine("Use /join Trade or the chat channel list", "textMuted", true)
  end
  if type(cueBadge) == "number" or type(cueBadge) == "string" then
    tt:AddLine(tostring(cueBadge) .. " unseen matches", "text")
  end
  if cueGlow then tt:AddLine("Ad READY \226\128\148 open window to post", "gold") end
  tt:AddLine("Left-click: Toggle window", "textMuted")
  tt:AddLine("Right-click: Options", "textMuted")
end

local function closeTooltip()
  tipOpen = false
  local tt = ns.W and ns.W.Tooltip
  if tt then tt:Close() end
end

local function refreshTooltip()
  if button and tipOpen then fillTooltip() end
end

----------------------------------------------------------------------
-- First-time tutorial callout (BR-10, AC-11)
----------------------------------------------------------------------
local function tipDone()
  local g = ns.G and ns.G()
  return g and g.launcherTipDone == true
end

function Launcher.DismissTip()
  if tipDone() then return end
  if ns.DB and ns.DB.Set then ns.DB.Set("launcherTipDone", true) end
  Launcher.RefreshTip()
end

function Launcher.PositionTip()
  if not (tip and button) then return end
  local cx = button:GetCenter()
  local parent = rawget(_G, "UIParent")
  tip:ClearAllPoints()
  tip.arrow:ClearAllPoints()
  if cx and parent and cx >= parent:GetWidth() / 2 then
    tip:SetPoint("RIGHT", button, "LEFT", -10, 0)
    tip.arrow:SetPoint("CENTER", tip, "RIGHT", 0, 0)
  else
    tip:SetPoint("LEFT", button, "RIGHT", 10, 0)
    tip.arrow:SetPoint("CENTER", tip, "LEFT", 0, 0)
  end
end

local function buildTip()
  if tip then return tip end
  local f = CreateFrame("Frame", nil, UIParent, "BackdropTemplate")
  f:SetFrameStrata("DIALOG")
  f:SetWidth(230)
  f:SetClampedToScreen(true)
  f:EnableMouse(true)
  flatBackdrop(f)
  f:SetBackdropColor(0.078, 0.063, 0.039, 0.95)
  f:SetBackdropBorderColor(GOLD_BORDER[1], GOLD_BORDER[2], GOLD_BORDER[3], 1)

  -- Code-drawn pointer: a 45-degree rotated gold square centred on the edge facing the button
  local arrow = f:CreateTexture(nil, "OVERLAY")
  arrow:SetTexture(WHITE)
  arrow:SetSize(12, 12)
  arrow:SetVertexColor(GOLD_BORDER[1], GOLD_BORDER[2], GOLD_BORDER[3], 1)
  if arrow.SetRotation then arrow:SetRotation(math.rad(45)) end
  f.arrow = arrow

  local text = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  text:SetPoint("TOPLEFT", 8, -8)
  text:SetWidth(230 - 16 - 16)
  text:SetJustifyH("LEFT")
  text:SetJustifyV("TOP")
  text:SetWordWrap(true)
  text:SetText(TIP_COPY)
  f.text = text
  f:SetHeight(math.max(74, (text:GetStringHeight() or 58) + 16))

  local close = CreateFrame("Button", nil, f)
  close:SetSize(16, 16)
  close:SetPoint("TOPRIGHT", -4, -4)
  local x = close:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  x:SetPoint("CENTER")
  x:SetText("X")
  close:SetScript("OnEnter", function() x:SetTextColor(1, 1, 1) end)
  close:SetScript("OnLeave", function() x:SetTextColor(1, 0.82, 0) end)
  close:SetScript("OnClick", function() Launcher.DismissTip() end)
  f.close = close

  f:Hide()
  tip = f
  return f
end

-- Show/Hide only on change; NEVER writes launcherTipDone (hiding outside a city is not a dismissal).
function Launcher.RefreshTip()
  local want = ns.Hub and ns.Hub.ShouldShowLauncherTip(launcherVisible() and button ~= nil, tipDone(), windowShown) or false
  if want then
    buildTip()
    Launcher.PositionTip()
    if not tip:IsShown() then tip:Show() end
  elseif tip and tip:IsShown() then
    tip:Hide()
  end
end

----------------------------------------------------------------------
-- Cue visuals
----------------------------------------------------------------------
local function applyGlyphTint()
  if not button then return end
  if cueGlow then button.glyph:SetVertexColor(READY_TINT[1], READY_TINT[2], READY_TINT[3])
  else button.glyph:SetVertexColor(1, 1, 1) end
end

function Launcher.SetCue(badgeText, glowOn)
  cueBadge, cueGlow = badgeText, glowOn and true or false
  if not button then return end
  if badgeText ~= nil and badgeText ~= "" then
    button.badgeText:SetText(tostring(badgeText))
    local w = math.max(13, (button.badgeText:GetStringWidth() or 0) + 6)
    button.badge:SetSize(math.min(w, 21), 12)
    button.badge:Show()
  else
    button.badge:Hide()
  end
  if cueGlow then
    button.flash:Show()
    if not button.flashAnim:IsPlaying() then button.flashAnim:Play() end
  else
    button.flashAnim:Stop()
    button.flash:Hide()
  end
  applyGlyphTint()
  button:SetIgnoreParentAlpha(button.badge:IsShown() or cueGlow)
  refreshTooltip()
end

-- One 2 s flash cycle (badge case); the READY glow loops on its own.
function Launcher.PulseOnce()
  if not (button and button:IsShown() and pulseGroup) then return end
  button.pulse:Show()
  pulseGroup:Stop()
  pulseGroup:Play()
end

----------------------------------------------------------------------
-- Visibility
----------------------------------------------------------------------
function Launcher.Apply(state)
  if type(state) == "table" then lastState = state end
  if button then
    local want = launcherVisible()
    if want ~= button:IsShown() then
      if want then Launcher.Reanchor(); button:Show() else button:Hide() end
    end
  end
  Launcher.RefreshTip()
  refreshTooltip()
end

----------------------------------------------------------------------
-- Creation
----------------------------------------------------------------------
function Launcher.Create()
  if button then return button end
  local parent = rawget(_G, "ChatFrame1ButtonFrame")
  if not parent then return nil end
  local b = CreateFrame("Button", nil, parent)
  b:SetSize(BTN_W, BTN_H)
  b:SetFrameStrata("MEDIUM")
  local ref = rawget(_G, "ChatFrameChannelButton") or parent
  b:SetFrameLevel(ref:GetFrameLevel() + 1)
  b:RegisterForClicks("LeftButtonUp", "RightButtonUp")

  if hasAtlas("chatframe-button-up") then
    b:SetNormalAtlas("chatframe-button-up")
    b:SetPushedAtlas("chatframe-button-down")
    b:SetHighlightAtlas("chatframe-button-highlight")
  else
    -- Fallback flat chrome so a missing atlas never errors
    local chrome = CreateFrame("Frame", nil, b, "BackdropTemplate")
    chrome:SetAllPoints()
    chrome:SetFrameLevel(b:GetFrameLevel())
    flatBackdrop(chrome)
    chrome:SetBackdropColor(0.08, 0.06, 0.04, 0.9)
    chrome:SetBackdropBorderColor(0.4, 0.3, 0.12, 1)
    b.chrome = chrome
    local hl = b:CreateTexture(nil, "HIGHLIGHT")
    hl:SetAllPoints()
    hl:SetColorTexture(1, 0.82, 0.29, 0.25)
  end

  local glyph = b:CreateTexture(nil, "OVERLAY")
  glyph:SetTexture(GLYPH)
  glyph:SetSize(15, 15)
  glyph:SetPoint("CENTER")
  b.glyph = glyph

  -- READY flash overlay (native "Flash": 1 s in / 1 s out, repeating)
  local flash = b:CreateTexture(nil, "OVERLAY", nil, 2)
  flash:SetBlendMode("ADD")
  if hasAtlas("chatframe-button-highlightalert") then
    flash:SetAtlas("chatframe-button-highlightalert", true)
  else
    flash:SetColorTexture(1, 0.82, 0.29, 0.5)
    flash:SetAllPoints()
  end
  flash:SetPoint("CENTER")
  flash:SetAlpha(0)
  flash:Hide()
  b.flash = flash
  local ag = flash:CreateAnimationGroup()
  ag:SetLooping("REPEAT")
  local a1 = ag:CreateAnimation("Alpha")
  a1:SetFromAlpha(0); a1:SetToAlpha(1); a1:SetDuration(1); a1:SetOrder(1)
  local a2 = ag:CreateAnimation("Alpha")
  a2:SetFromAlpha(1); a2:SetToAlpha(0); a2:SetDuration(1); a2:SetOrder(2)
  b.flashAnim = ag

  -- One-shot pulse overlay (badge cue): one 2 s cycle, no loop
  local pulse = b:CreateTexture(nil, "OVERLAY", nil, 2)
  pulse:SetBlendMode("ADD")
  if hasAtlas("chatframe-button-highlightalert") then
    pulse:SetAtlas("chatframe-button-highlightalert", true)
  else
    pulse:SetColorTexture(1, 0.82, 0.29, 0.5)
    pulse:SetAllPoints()
  end
  pulse:SetPoint("CENTER")
  pulse:SetAlpha(0)
  pulse:Hide()
  b.pulse = pulse
  pulseGroup = pulse:CreateAnimationGroup()
  local p1 = pulseGroup:CreateAnimation("Alpha")
  p1:SetFromAlpha(0); p1:SetToAlpha(1); p1:SetDuration(1); p1:SetOrder(1)
  local p2 = pulseGroup:CreateAnimation("Alpha")
  p2:SetFromAlpha(1); p2:SetToAlpha(0); p2:SetDuration(1); p2:SetOrder(2)
  pulseGroup:SetScript("OnFinished", function() pulse:Hide() end)

  -- Badge (red pill)
  local badge = CreateFrame("Frame", nil, b, "BackdropTemplate")
  badge:SetSize(13, 12)
  badge:SetPoint("BOTTOMRIGHT", -1, 1)
  badge:SetFrameLevel(b:GetFrameLevel() + 3)
  flatBackdrop(badge)
  badge:SetBackdropColor(0.761, 0.227, 0.169, 1)             -- #C23A2B
  badge:SetBackdropBorderColor(0.102, 0.039, 0.027, 1)       -- #1A0A07
  local bt = badge:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  bt:SetPoint("CENTER", 0, 0)
  bt:SetTextColor(1, 1, 1)
  badge:Hide()
  b.badge, b.badgeText = badge, bt

  b:SetScript("OnMouseDown", function(self)
    self.glyph:ClearAllPoints()
    self.glyph:SetPoint("CENTER", -1, -2)
    self.glyph:SetAlpha(0.75)
  end)
  b:SetScript("OnMouseUp", function(self)
    self.glyph:ClearAllPoints()
    self.glyph:SetPoint("CENTER")
    self.glyph:SetAlpha(1)
  end)
  b:SetScript("OnClick", function(_, mouse)
    Launcher.DismissTip()                                  -- before the action; permanent
    if mouse == "RightButton" then
      if ns.OpenOptions then ns.OpenOptions() end
    else
      if ns.MainWindow and ns.MainWindow.Toggle then ns.MainWindow.Toggle() end
    end
  end)
  b:SetScript("OnEnter", function() fillTooltip() end)
  b:SetScript("OnLeave", closeTooltip)

  b:Hide()
  button = b
  Launcher.Reanchor()
  Launcher.SetCue(cueBadge, cueGlow)
  Launcher.Apply(ns.hub or lastState)
  return b
end

----------------------------------------------------------------------
-- Wiring
----------------------------------------------------------------------
ns.Bus:Register("TCUI_PLAYER_LOGIN", Launcher, function() Launcher.Create() end)
ns.Bus:Register("TCUI_HUB_STATE", Launcher, function(state) Launcher.Apply(state) end)
ns.Bus:Register("TCUI_CUE_CHANGED", Launcher, function(badge, glow) Launcher.SetCue(badge, glow) end)
ns.Bus:Register("TCUI_WINDOW_SHOWN", Launcher, function()
  windowShown = true
  Launcher.DismissTip()
  Launcher.RefreshTip()
end)
ns.Bus:Register("TCUI_WINDOW_HIDDEN", Launcher, function()
  windowShown = false
  Launcher.RefreshTip()
end)
ns.Bus:Register("TCUI_SETTINGS_CHANGED", Launcher, function(path)
  if path == "*" or path == "launcherTipDone" then Launcher.RefreshTip() end
end)

if rawget(_G, "CreateFrame") then
  local ef = CreateFrame("Frame")
  for _, e in ipairs({ "PLAYER_ENTERING_WORLD", "UPDATE_CHAT_WINDOWS", "UPDATE_FLOATING_CHAT_WINDOWS" }) do
    pcall(ef.RegisterEvent, ef, e)
  end
  ef:SetScript("OnEvent", function()
    if not button then Launcher.Create() else Launcher.Reanchor() end
    Launcher.RefreshTip()
  end)
  Launcher.eventFrame = ef
end
