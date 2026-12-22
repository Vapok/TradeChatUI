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
local TIP_COPY = "TradeChatUI - Click here to open"
local TIP_PULSE = false   -- Gate 1: static native glow (no animation, no per-frame script)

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

-- Pure placement (AD-04 3.4): no frame API calls. btn = {l,r,t,b} and scr = {w,h} in UIParent units; box = {w,h}.
local TIP_GAP, ARROW_IN, GLOW, MARGIN, ARROW_HALF, SLIDE_PAD = 20, 5, 11, 6, 27, 6

local function clamp(v, lo, hi)
  if lo > hi then return (lo + hi) / 2 end
  if v < lo then return lo end
  if v > hi then return hi end
  return v
end

local OPPOSITE = { RIGHT = "LEFT", LEFT = "RIGHT" }

function Launcher.TipLayout(btn, scr, box)
  local E = GLOW + MARGIN
  local cx, cy = (btn.l + btn.r) / 2, (btn.t + btn.b) / 2
  local pref = (cx < scr.w / 2) and "RIGHT" or "LEFT"
  local fits = {
    RIGHT = btn.r + TIP_GAP + box.w + E <= scr.w,
    LEFT = btn.l - TIP_GAP - box.w - E >= 0,
    BELOW = btn.b - TIP_GAP - box.h - E >= 0,
    ABOVE = btn.t + TIP_GAP + box.h + E <= scr.h,
  }
  local side = pref
  for _, s in ipairs({ pref, OPPOSITE[pref], "BELOW", "ABOVE" }) do
    if fits[s] then side = s; break end
  end

  local r = { side = side }
  if side == "RIGHT" or side == "LEFT" then
    local by = clamp(cy, E + box.h / 2, scr.h - E - box.h / 2)
    local maxSlide = math.max(0, box.h / 2 - ARROW_HALF - SLIDE_PAD)
    local ay = clamp(cy - by, -maxSlide, maxSlide)
    r.y = by - cy
    r.arrowY = ay
    r.glowY = 0
    if side == "RIGHT" then
      r.point, r.relPoint, r.x = "LEFT", "RIGHT", TIP_GAP
      r.arrowPoint, r.arrowX, r.deg, r.glowX = "LEFT", -ARROW_IN, 90, -4
    else
      r.point, r.relPoint, r.x = "RIGHT", "LEFT", -TIP_GAP
      r.arrowPoint, r.arrowX, r.deg, r.glowX = "RIGHT", ARROW_IN, 270, 4
    end
  else
    local bx = clamp(cx, E + box.w / 2, scr.w - E - box.w / 2)
    local maxSlide = math.max(0, box.w / 2 - ARROW_HALF - SLIDE_PAD)
    local ax = clamp(cx - bx, -maxSlide, maxSlide)
    r.x = bx - cx
    r.arrowX = ax
    r.glowX = 0
    if side == "BELOW" then
      r.point, r.relPoint, r.y = "TOP", "BOTTOM", -TIP_GAP
      r.arrowPoint, r.arrowY, r.deg, r.glowY = "TOP", ARROW_IN, 180, 4
    else
      r.point, r.relPoint, r.y = "BOTTOM", "TOP", TIP_GAP
      r.arrowPoint, r.arrowY, r.deg, r.glowY = "BOTTOM", -ARROW_IN, 0, -4
    end
  end
  return r
end

local function setRot(tex, deg)
  if not tex then return end
  local f = rawget(_G, "SetClampedTextureRotation")
  if f then f(tex, deg)
  elseif tex.SetRotation then tex:SetRotation(math.rad(deg)) end
end

function Launcher.PositionTip()
  if not (tip and button) then return end
  local parent = rawget(_G, "UIParent")
  local l, r, t, b = button:GetLeft(), button:GetRight(), button:GetTop(), button:GetBottom()
  if not (parent and l and r and t and b) then return end
  local k = button:GetEffectiveScale() / parent:GetEffectiveScale()
  local lay = Launcher.TipLayout(
    { l = l * k, r = r * k, t = t * k, b = b * k },
    { w = parent:GetWidth(), h = parent:GetHeight() },
    { w = tip:GetWidth(), h = tip:GetHeight() })
  tip:ClearAllPoints()
  tip:SetPoint(lay.point, button, lay.relPoint, lay.x, lay.y)
  local ah = tip.Arrow
  if ah then
    ah:ClearAllPoints()
    ah:SetPoint("CENTER", tip, lay.arrowPoint, lay.arrowX, lay.arrowY)
    if tip.arrowIsTemplate then
      setRot(ah.Arrow, lay.deg)
      setRot(ah.Glow, lay.deg)
      if ah.Glow and ah.Arrow then
        ah.Glow:ClearAllPoints()
        ah.Glow:SetPoint("CENTER", ah.Arrow, "CENTER", lay.glowX, lay.glowY)
      end
    end
  end
end

local function buildTip()
  if tip then return tip end
  local f
  local ok, made = pcall(CreateFrame, "Frame", nil, UIParent, "GlowBoxTemplate")
  if ok and made then
    f = made
  else
    f = CreateFrame("Frame", nil, UIParent, "BackdropTemplate")
    flatBackdrop(f)
    f:SetBackdropColor(0, 0, 0, 1)
    f:SetBackdropBorderColor(GOLD_BORDER[1], GOLD_BORDER[2], GOLD_BORDER[3], 1)
    local cc = rawget(_G, "CreateColor")
    if cc then
      local bg = f:CreateTexture(nil, "BACKGROUND")
      bg:SetPoint("TOPLEFT", 1, -1)
      bg:SetPoint("BOTTOMRIGHT", -1, 1)
      bg:SetColorTexture(1, 1, 1, 1)
      pcall(bg.SetGradient, bg, "VERTICAL", cc(0.23, 0.19, 0, 1), cc(0, 0, 0, 1))
    end
  end
  f:SetFrameStrata("FULLSCREEN_DIALOG")
  f:SetFrameLevel(100)
  f:SetToplevel(true)
  ns.W.CaptureMouse(f)   -- AD-11: clicks and wheel stop at the callout
  f:SetClampedToScreen(true)

  local text = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightLeft")
  text:SetJustifyH("LEFT")
  text:SetJustifyV("MIDDLE")
  text:SetText(TIP_COPY)
  local tw, th = text:GetStringWidth() or 190, text:GetStringHeight() or 14
  f:SetSize(math.max(236, math.ceil(tw) + 50), math.max(56, math.ceil(32 + th)))
  text:SetPoint("LEFT", 16, 0)
  text:SetPoint("RIGHT", -26, 0)
  f.Text = text

  local okA, holder = pcall(CreateFrame, "Frame", nil, f, "GlowBoxArrowTemplate")
  if okA and holder then
    f.arrowIsTemplate = true
  else
    holder = CreateFrame("Frame", nil, f)
    local d = holder:CreateTexture(nil, "OVERLAY")
    d:SetTexture(WHITE)
    d:SetSize(12, 12)
    d:SetPoint("CENTER")
    d:SetVertexColor(GOLD_BORDER[1], GOLD_BORDER[2], GOLD_BORDER[3], 1)
    if d.SetRotation then d:SetRotation(math.rad(45)) end
    holder.Arrow = d
  end
  holder:SetSize(61, 61)
  holder:SetFrameLevel(f:GetFrameLevel() + 1)
  f.Arrow = holder

  local close
  if hasAtlas("common-icon-yellowx") then
    close = CreateFrame("Button", nil, f)
    close:SetSize(18, 18)
    close:SetPoint("TOPRIGHT", -2, -2)
    close:SetNormalAtlas("common-icon-yellowx")
    if hasAtlas("common-icon-yellowx-down") then close:SetPushedAtlas("common-icon-yellowx-down") end
    close:SetHighlightAtlas("common-icon-yellowx", "ADD")
    local hl = close:GetHighlightTexture()
    if hl then hl:SetAlpha(0.4) end
  else
    close = CreateFrame("Button", nil, f, "UIPanelCloseButtonNoScripts")
    close:SetPoint("TOPRIGHT", 3, 3)
  end
  close:SetFrameLevel(f:GetFrameLevel() + 10)
  close:SetScript("OnClick", function() Launcher.DismissTip() end)
  f.Close = close

  f:SetScript("OnShow", function() Launcher.PositionTip() end)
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
  for _, e in ipairs({ "PLAYER_ENTERING_WORLD", "UPDATE_CHAT_WINDOWS", "UPDATE_FLOATING_CHAT_WINDOWS", "UI_SCALE_CHANGED", "DISPLAY_SIZE_CHANGED" }) do
    pcall(ef.RegisterEvent, ef, e)
  end
  ef:SetScript("OnEvent", function()
    if not button then Launcher.Create() else Launcher.Reanchor() end
    Launcher.RefreshTip()
  end)
  Launcher.eventFrame = ef

  -- Re-aim after chat moves / Edit Mode (post-hooks; only our own frame is moved)
  local hsf = rawget(_G, "hooksecurefunc")
  if hsf and rawget(_G, "FCF_StopDragging") then
    hsf("FCF_StopDragging", function() Launcher.Reanchor() end)
  end
  local reg = rawget(_G, "EventRegistry")
  if reg and reg.RegisterCallback then
    reg:RegisterCallback("EditMode.Exit", function() Launcher.Reanchor() end, Launcher)
  end
end
