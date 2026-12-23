-- UI/Widgets.lua: "Treasurer's Ledger" widget kit (AD-01 sec 7.1, UX sec 1).
-- Palette/chrome pattern ported from CommunityDKPForever (AD-16.4): gold NineSlice window, gold-trim cards,
-- medallion overhang. All backdrops go through BackdropTemplate frames; fonts are font OBJECTS only (never SetFont).
local addonName, ns = ...

local W = {}
ns.W = W

local CreateFrame = CreateFrame
local unpack = unpack

----------------------------------------------------------------------
-- Palette (UX sec 1.3). Each token = { r, g, b, a }.
----------------------------------------------------------------------
local function rgb(hex, a)
  local r = tonumber(hex:sub(1, 2), 16) / 255
  local g = tonumber(hex:sub(3, 4), 16) / 255
  local b = tonumber(hex:sub(5, 6), 16) / 255
  return { r, g, b, a or 1 }
end

local HEX = {
  bg0 = "120E0A", bg1 = "1A140F", bg2 = "241C14", bg3 = "2F2519", bg4 = "3B2E1F",
  trim = "D9AD33", trimQuiet = "7A5F2A", line = "5A4731", rule = "3D3024",
  text = "F2E6CF", textMuted = "B9A789", textDisabled = "7E6F59",
  gold = "FFD100", positive = "6CCB5F", negative = "E8574A", warning = "F0A23B",
  ruby = "5A1F1A", rubyHover = "7A2B23",
  intentWTB = "6CB4E8", intentWTS = "F0A23B", intentLF = "4FC9B0", badgeText = "1A1206",
  reasonKnownRecipe = "6CCB5F", reasonClassService = "B58CE8", reasonBagItem = "6CB4E8",
  reasonWatchlist = "FFD100", reasonUnlearned = "F0A23B", reasonMat = "D2B07A", reasonClassItem = "8FD0FF",
  tradeChat = "FFC0C0",
  whisper = "FF80FF",   -- TCUI-029: launcher dot and its tooltip line
  -- AD-02 sec 5.1 / UX sec 10.13 additions (tabs, count badges, opaque tooltip)
  tabActTop = "7A5C1E", tabActMid = "5A4318", tabActBot = "3A2C16",
  tabInTop = "2A2013", tabInBot = "150F09", tabRimIn = "5A4731",
  bevel = "F3D98A", labelActive = "FFF1CC",
  badgeBgA = "120C05", badgeBgI = "120A05", badgeTextA = "FFE27A",
  tipBg = "0B0806",
  -- AD-03 sec 3.3 additions (match highlight, difficulty colours)
  matchTint = "2B2110", matchHover = "3A2C14",
  diffOptimal = "FF8040", diffMedium = "FFD100", diffEasy = "6CCB5F", diffTrivial = "9D9D9D",
}
local C = {}
for k, v in pairs(HEX) do C[k] = rgb(v) end
C.glow = rgb("FFD100", 0.45)
W.C = C
W.HEX = HEX

-- "|cffRRGGBB" escape for a token
function W.Hex(token)
  return "|cff" .. (HEX[token] or HEX.text)
end

-- Colourise text with a token
function W.Colorize(token, text)
  return W.Hex(token) .. tostring(text) .. "|r"
end

function W.IntentColor(intent)
  if intent == "WTB" then return C.intentWTB end
  if intent == "WTS" then return C.intentWTS end
  if intent == "LF" or intent == "LFW" then return C.intentLF end
  return C.textMuted
end

function W.ReasonColor(kind)
  return C["reason" .. tostring(kind or "")] or C.textMuted
end

----------------------------------------------------------------------
-- Fonts: font OBJECT roles (UX sec 1.4). Never SetFont.
----------------------------------------------------------------------
local FONT = {
  -- legacy roles (unchanged)
  caption = "GameFontHighlightSmall",
  label = "GameFontNormalSmall",
  readout = "GameFontNormalHuge",
  badge = "NumberFontNormal",   -- bold outlined digits; falls back to GameFontNormal (font OBJECT only, never SetFont)
  -- AD-05 3.15 type scale
  title = "GameFontNormalLarge",
  pageTitle = "GameFontNormalLarge",
  region = "GameFontNormalLarge",
  heading = "GameFontNormal",
  body = "GameFontHighlight",
  meta = "GameFontHighlightSmall",
  micro = "GameFontNormalSmall",
  statValue = "GameFontNormalLarge",
  statusTitle = "GameFontHighlightLarge",
  disabled = "GameFontDisable",
}
-- Font-object fallbacks when the primary object is missing on a client.
local FONT_FALLBACK = { badge = "GameFontNormal", statusTitle = "GameFontNormalLarge" }
W.FONT = FONT

-- Glyph textures (AD-02 sec 1 / sec 5.1). Path has no extension.
local TEX_PATH = "Interface\\AddOns\\TradeChatUI\\Media\\Textures\\"
W.TEX = {
  check = TEX_PATH .. "tcui-check", close = TEX_PATH .. "tcui-close", search = TEX_PATH .. "tcui-search",
  changelog = TEX_PATH .. "tcui-changelog", gear = TEX_PATH .. "tcui-gear", pip = TEX_PATH .. "tcui-pip",
  medallion = TEX_PATH .. "tcui-medallion",
  countPill = TEX_PATH .. "tcui-countpill", countPillRim = TEX_PATH .. "tcui-countpill-rim",
}

-- Inline |T..|t glyph, tinted. Colour = token string, a {r,g,b} array, or r,g,b numbers (0..1).
function W.InlineGlyph(key, size, r, g, b)
  local path = W.TEX[key]
  if not path then return "" end
  if type(r) == "string" then r = C[r] end
  if type(r) == "table" then r, g, b = r[1], r[2], r[3] end
  r, g, b = r or 1, g or 1, b or 1
  local s = size or 12
  return string.format("|T%s:%d:%d:0:0:64:64:0:64:0:64:%d:%d:%d|t", path, s, s, math.floor(r * 255 + 0.5),
    math.floor(g * 255 + 0.5), math.floor(b * 255 + 0.5))
end

function W.SetFontRole(fs, role)
  local name = FONT[role] or FONT.body
  local obj = _G[name]
  if not obj and FONT_FALLBACK[role] then obj = _G[FONT_FALLBACK[role]] end
  if obj then fs:SetFontObject(obj) end
end

function W.SetColor(fs, token)
  local c = C[token] or C.text
  fs:SetTextColor(c[1], c[2], c[3], c[4])
end

-- parent:CreateFontString with a role + optional colour token
function W.Text(parent, role, text, justifyH, colorToken)
  local fs = parent:CreateFontString(nil, "OVERLAY")
  W.SetFontRole(fs, role)
  if justifyH then fs:SetJustifyH(justifyH) end
  if colorToken then W.SetColor(fs, colorToken) end
  if text then fs:SetText(text) end
  return fs
end

----------------------------------------------------------------------
-- Backdrops (BackdropTemplate only)
----------------------------------------------------------------------
local FLAT = "Interface\\Buttons\\WHITE8X8"
local TIP_BORDER = "Interface\\Tooltips\\UI-Tooltip-Border"

local CARD_BACKDROP = {
  bgFile = FLAT, edgeFile = TIP_BORDER, tile = false, edgeSize = 12,
  insets = { left = 3, right = 3, top = 3, bottom = 3 },
}
local FLAT_BACKDROP = {
  bgFile = FLAT, edgeFile = FLAT, tile = false, edgeSize = 1,
  insets = { left = 1, right = 1, top = 1, bottom = 1 },
}

function W.NewFrame(parent, frameType, name)
  return CreateFrame(frameType or "Frame", name, parent, "BackdropTemplate")
end

-- Apply a fill + border (token names or colour arrays) to a BackdropTemplate frame.
function W.Paint(f, bg, border, style)
  local def = (style == "card") and CARD_BACKDROP or FLAT_BACKDROP
  local setBackdrop = BackdropTemplateMixin and BackdropTemplateMixin.SetBackdrop
  if setBackdrop and f.SetBackdropColor then
    setBackdrop(f, def)
    local b = type(bg) == "string" and C[bg] or bg or C.bg1
    local e = type(border) == "string" and C[border] or border or C.line
    f:SetBackdropColor(b[1], b[2], b[3], b[4] or 1)
    f:SetBackdropBorderColor(e[1], e[2], e[3], e[4] or 1)
  end
  return f
end

----------------------------------------------------------------------
-- Tooltip helper: gold title + body (UX sec 2.8)
----------------------------------------------------------------------
function W.AttachTooltip(owner, title, body, anchor)
  owner:HookScript("OnEnter", function(self)
    if not GameTooltip then return end
    local t = type(title) == "function" and title() or title
    local b = type(body) == "function" and body() or body
    GameTooltip:SetOwner(self, anchor or "ANCHOR_TOP")
    GameTooltip:SetText(t or "", 1, 0.82, 0)
    if b and b ~= "" then GameTooltip:AddLine(b, 0.95, 0.9, 0.81, true) end
    GameTooltip:Show()
  end)
  owner:HookScript("OnLeave", function()
    if GameTooltip then GameTooltip:Hide() end
  end)
end

----------------------------------------------------------------------
-- Hover link guard (AD-07): only tooltip-safe link kinds ever reach GameTooltip:SetHyperlink.
-- trade/player/BNplayer/channel/journal/garrmission/battlepet/unknown NEVER reach it on hover.
----------------------------------------------------------------------
W.HOVER_LINK_KINDS = {
  item = true, spell = true, enchant = true, quest = true,
  achievement = true, currency = true, talent = true, instancelock = true,
}

-- Pure. Accepts a raw payload or a full formatted link. Returns the payload when safe, else nil.
function W.HoverLinkPayload(link)
  if type(link) ~= "string" or link == "" then return nil end
  local payload = link:match("|H(.-)|h") or link
  local kind = payload:match("^(%a+):")
  if kind and W.HOVER_LINK_KINDS[kind] then return payload end
  return nil
end

function W.CanHoverTooltipLink(link) return W.HoverLinkPayload(link) ~= nil end

-- The ONLY GameTooltip:SetHyperlink call site in the addon. Rejected link: returns false, GameTooltip untouched.
function W.ShowLinkTooltip(owner, anchor, link)
  local payload = W.HoverLinkPayload(link)
  local tt = rawget(_G, "GameTooltip")
  if not (payload and owner and tt) then return false end
  tt:SetOwner(owner, anchor or "ANCHOR_RIGHT")
  if pcall(tt.SetHyperlink, tt, payload) then return true end
  tt:Hide()
  return false
end

----------------------------------------------------------------------
-- Card / panel: bg1 fill, UI-Tooltip-Border edge in trimQuiet, optional gold heading + 1px rule
----------------------------------------------------------------------
function W.Card(parent, heading)
  -- AD-05 3.2: a card is a recessed well (W.Inset, defined in UI/Native.lua); flat backdrop only if unavailable.
  local card = W.Inset and W.Inset(parent)
  if not card then
    card = W.NewFrame(parent)
    W.Paint(card, "bg1", "trimQuiet", "card")
  end
  if heading then
    card.Heading = W.Text(card, "heading", heading, "LEFT", "gold")
    card.Heading:SetPoint("TOPLEFT", card, "TOPLEFT", 12, -9)
    card.Rule = card:CreateTexture(nil, "ARTWORK")
    card.Rule:SetColorTexture(C.trimQuiet[1], C.trimQuiet[2], C.trimQuiet[3], 0.9)
    card.Rule:SetHeight(1)
    card.Rule:SetPoint("TOPLEFT", card, "TOPLEFT", 10, -26)
    card.Rule:SetPoint("TOPRIGHT", card, "TOPRIGHT", -10, -26)
  end
  return card
end

----------------------------------------------------------------------
-- Buttons (AD-05 3.3): art-only replica of the stock panel button on a plain unnamed Button (no template,
-- so no $parent text part). State art swaps happen in mouse/enable events; there is no per-frame script.
-- Kinds: primary | secondary | destructive | icon (aliases: normal, danger, ready; see W.ButtonStyle).
----------------------------------------------------------------------
local PANEL_ART = "Interface\\Buttons\\UI-Panel-Button-"
local RING_PX = 1   -- D24: the only ring left is the 1 px posted/blocked state cue

local function ringEdges(b)
  local r = {}
  local function tex() local t = b:CreateTexture(nil, "OVERLAY"); t:SetTexture(FLAT); return t end
  r.t = tex(); r.t:SetPoint("TOPLEFT"); r.t:SetPoint("TOPRIGHT"); r.t:SetHeight(RING_PX)
  r.b = tex(); r.b:SetPoint("BOTTOMLEFT"); r.b:SetPoint("BOTTOMRIGHT"); r.b:SetHeight(RING_PX)
  r.l = tex(); r.l:SetPoint("TOPLEFT"); r.l:SetPoint("BOTTOMLEFT"); r.l:SetWidth(RING_PX)
  r.r = tex(); r.r:SetPoint("TOPRIGHT"); r.r:SetPoint("BOTTOMRIGHT"); r.r:SetWidth(RING_PX)
  return r
end

local function setRing(b, shown, color)
  if shown and not b.Ring then b.Ring = ringEdges(b) end
  local ring = b.Ring
  if not ring then return end
  for _, t in pairs(ring) do
    if shown then
      t:SetVertexColor(color[1], color[2], color[3], 0.55)
      t:Show()
    else
      t:Hide()
    end
  end
end

local function fontObj(name) return name and _G[name] or nil end

local function applyButtonState(b)
  local def = b.style.def
  local enabled = b:IsEnabled() and true or false
  local state = (not enabled) and "Disabled" or (b.pushed and "Down" or "Up")
  local tint = enabled and def.tint or { 1, 1, 1 }
  for _, t in ipairs(b.Art) do
    t:SetTexture(PANEL_ART .. state)
    t:SetVertexColor(tint[1], tint[2], tint[3], 1)
  end
  local ringColor = b.ringColor or C.positive
  setRing(b, enabled and b.ringOn == true, ringColor)   -- D24/AD-06 3.2: never a default gold ring
  if b.Icon then
    local c
    if not enabled then c = C.textDisabled
    elseif b.pushed then c = { 0.878, 0.69, 0, 1 }   -- #E0B000
    elseif b.hover then c = { 1, 1, 1, 1 }
    else c = C.gold end
    b.Icon:SetVertexColor(c[1], c[2], c[3], 1)
  end
end

local function applyButtonFonts(b)
  local def = b.style.def
  if not def.normalFont then return end
  local n, h, d = fontObj(def.normalFont), fontObj(def.highlightFont), fontObj(def.disabledFont)
  if n then b:SetNormalFontObject(n) end
  if h then b:SetHighlightFontObject(h) end
  if d then b:SetDisabledFontObject(d) end
end

function W.Button(parent, text, kind, width, height)
  local b = CreateFrame("Button", nil, parent)
  b.style = W.ButtonStyle(kind)
  b:SetSize(width or 100, height or 24)
  local L = b:CreateTexture(nil, "BACKGROUND")
  L:SetPoint("TOPLEFT"); L:SetPoint("BOTTOMLEFT"); L:SetWidth(12)
  L:SetTexCoord(0, 0.09375, 0, 0.6875)
  local R = b:CreateTexture(nil, "BACKGROUND")
  R:SetPoint("TOPRIGHT"); R:SetPoint("BOTTOMRIGHT"); R:SetWidth(12)
  R:SetTexCoord(0.53125, 0.625, 0, 0.6875)
  local M = b:CreateTexture(nil, "BACKGROUND")
  M:SetPoint("TOPLEFT", L, "TOPRIGHT"); M:SetPoint("BOTTOMRIGHT", R, "BOTTOMLEFT")
  M:SetTexCoord(0.09375, 0.53125, 0, 0.6875)
  b.Left, b.Middle, b.Right, b.Art = L, M, R, { L, M, R }
  b:SetHighlightTexture(PANEL_ART .. "Highlight", "ADD")
  local hl = b:GetHighlightTexture()
  if hl then hl:SetTexCoord(0, 0.625, 0, 0.6875) end

  b.Label = W.Text(b, "body", text, "CENTER")
  b.Label:SetPoint("LEFT", b, "LEFT", 6, 0)
  b.Label:SetPoint("RIGHT", b, "RIGHT", -6, 0)
  b.Label:SetWordWrap(false)
  b:SetFontString(b.Label)
  b:SetPushedTextOffset(1, -1)
  applyButtonFonts(b)

  b:SetScript("OnEnter", function(self) self.hover = true; applyButtonState(self) end)
  b:SetScript("OnLeave", function(self) self.hover = false; self.pushed = false; applyButtonState(self) end)
  b:SetScript("OnMouseDown", function(self) if self:IsEnabled() then self.pushed = true; applyButtonState(self) end end)
  b:SetScript("OnMouseUp", function(self) self.pushed = false; applyButtonState(self) end)
  b:SetScript("OnShow", applyButtonState)
  b:SetScript("OnEnable", applyButtonState)
  b:SetScript("OnDisable", function(self) self.pushed = false; applyButtonState(self) end)

  function b:SetText(t) self.Label:SetText(t or "") end
  function b:GetText() return self.Label:GetText() end
  -- Swap the kind in place (e.g. Start <-> Stop campaign).
  function b:SetVariant(k)
    self.style = W.ButtonStyle(k)
    applyButtonFonts(self)
    applyButtonState(self)
  end
  -- nil | "posted" | "blocked": word colour via font objects (GameFontGreen / GameFontRed) + matching ring.
  function b:SetLook(look)
    self.lookName = look
    local obj, token
    if look == "posted" then obj, token = _G.GameFontGreen, "positive"
    elseif look == "blocked" then obj, token = _G.GameFontRed, "negative" end
    if token then
      self.ringColor = C[token]
      self.ringOn = true
      if obj then
        self:SetNormalFontObject(obj)
        self:SetHighlightFontObject(obj)
      else
        W.SetColor(self.Label, token)
      end
    else
      self.ringColor, self.ringOn = nil, nil
      applyButtonFonts(self)
    end
    applyButtonState(self)
  end
  applyButtonState(b)
  return b
end

-- Square icon-kind button. texOrGlyph = W.TEX key / "Interface\..." path (texture) or plain text (glyph).
function W.SquareButton(parent, texOrGlyph, size, tooltip)
  local s = size or 26
  local b = W.Button(parent, "", "icon", s, s)
  local path = texOrGlyph and (W.TEX[texOrGlyph] or (tostring(texOrGlyph):find("\\", 1, true) and texOrGlyph))
  if path then
    b.Icon = b:CreateTexture(nil, "OVERLAY")
    b.Icon:SetSize(s - 10, s - 10)
    b.Icon:SetPoint("CENTER", b, "CENTER", 0, 0)
    b.Icon:SetTexture(path)
    applyButtonState(b)
  else
    b:SetText(texOrGlyph or "")
    b.Label:ClearAllPoints()
    b.Label:SetPoint("CENTER", b, "CENTER", 0, 0)
  end
  if tooltip then W.AttachTooltip(b, tooltip, nil, "ANCHOR_BOTTOM") end
  return b
end

-- Square glyph button (close / gear / remove). glyph is plain text drawn with a font object; icon kind.
function W.GlyphButton(parent, glyph, variant, width, height)
  local b = W.Button(parent, glyph, "icon", width or 22, height or 20)
  b.Label:ClearAllPoints()
  b.Label:SetPoint("CENTER", b, "CENTER", 0, 0)
  return b
end

-- Legacy flat look, used only by W.CloseButton (the header X is replaced by the native one in C66).
local BUTTON_LOOK = {
  primary = { bg = "ruby", border = "trim", hoverBg = "rubyHover", hoverBorder = "gold", pushBg = "bg4", text = "gold" },
}

local function refreshButton(b)
  local look = b.look
  if not b:IsEnabled() then
    W.Paint(b, "bg1", "rule")
    W.SetColor(b.Label, "textDisabled")
    return
  end
  local bg, border = look.bg, look.border
  if b.pushed then bg = look.pushBg
  elseif b.hover then bg, border = look.hoverBg, look.hoverBorder end
  W.Paint(b, bg, border)
  W.SetColor(b.Label, look.text)
end

----------------------------------------------------------------------
-- Edit box: bg0 recess, dark edge; focus = warm 2 px gold ring (AD-05 3.5), HookScript-safe
----------------------------------------------------------------------
local FOCUS_RING = { 0.788, 0.635, 0.227, 0.6 }   -- #C9A23A, soft (AD-06 3.4)

local function focusRing(owner, px)
  local r = {}
  local function tex() local t = owner:CreateTexture(nil, "OVERLAY"); t:SetTexture(FLAT); t:SetVertexColor(FOCUS_RING[1], FOCUS_RING[2], FOCUS_RING[3], FOCUS_RING[4]); t:Hide(); return t end
  r.t = tex(); r.t:SetPoint("TOPLEFT"); r.t:SetPoint("TOPRIGHT"); r.t:SetHeight(px)
  r.b = tex(); r.b:SetPoint("BOTTOMLEFT"); r.b:SetPoint("BOTTOMRIGHT"); r.b:SetHeight(px)
  r.l = tex(); r.l:SetPoint("TOPLEFT"); r.l:SetPoint("BOTTOMLEFT"); r.l:SetWidth(px)
  r.r = tex(); r.r:SetPoint("TOPRIGHT"); r.r:SetPoint("BOTTOMRIGHT"); r.r:SetWidth(px)
  function r.Show(on) for _, t in pairs(r) do if type(t) == "table" then t:SetShown(on and true or false) end end end
  return r
end
W.FocusRing = focusRing   -- shared with wells (composer, C69)

-- Recessed art shared look with W.Search: common-search-border 3-slice (8 px caps) when all atlases exist,
-- else a bg0 fill with a visible bronze 1 px edge (never a near-black hole).
local function recessArt(e)
  local has = W.HasAtlas
  if has and has("common-search-border-left") and has("common-search-border-middle")
    and has("common-search-border-right") then
    local l = e:CreateTexture(nil, "BACKGROUND")
    l:SetAtlas("common-search-border-left"); l:SetPoint("TOPLEFT"); l:SetPoint("BOTTOMLEFT"); l:SetWidth(8)
    local r = e:CreateTexture(nil, "BACKGROUND")
    r:SetAtlas("common-search-border-right"); r:SetPoint("TOPRIGHT"); r:SetPoint("BOTTOMRIGHT"); r:SetWidth(8)
    local m = e:CreateTexture(nil, "BACKGROUND")
    m:SetAtlas("common-search-border-middle")
    m:SetPoint("TOPLEFT", l, "TOPRIGHT"); m:SetPoint("BOTTOMRIGHT", r, "BOTTOMLEFT")
    e.Art = { l, m, r }
    return
  end
  local fill = e:CreateTexture(nil, "BACKGROUND")
  fill:SetAllPoints()
  fill:SetColorTexture(C.bg0[1], C.bg0[2], C.bg0[3], 1)
  local ec = C.line
  e.EdgeColor = { ec[1], ec[2], ec[3], 1 }
  local function edge() local t = e:CreateTexture(nil, "BORDER"); t:SetColorTexture(ec[1], ec[2], ec[3], 1); return t end
  local t = edge(); t:SetPoint("TOPLEFT"); t:SetPoint("TOPRIGHT"); t:SetHeight(1)
  local b = edge(); b:SetPoint("BOTTOMLEFT"); b:SetPoint("BOTTOMRIGHT"); b:SetHeight(1)
  local l = edge(); l:SetPoint("TOPLEFT"); l:SetPoint("BOTTOMLEFT"); l:SetWidth(1)
  local r = edge(); r:SetPoint("TOPRIGHT"); r:SetPoint("BOTTOMRIGHT"); r:SetWidth(1)
  e.Art = { fill }
  e.Edge = { t, b, l, r }
end

function W.EditBox(parent, width, height, placeholder)
  local e = CreateFrame("EditBox", nil, parent)
  e:SetSize(width or 200, height or 28)
  e:SetAutoFocus(false)
  e:SetTextInsets(8, 8, 0, 0)
  local fo = _G[FONT.body]
  if fo then e:SetFontObject(fo) end
  recessArt(e)
  e.Focus = focusRing(e, 1)
  if placeholder then
    e.Placeholder = W.Text(e, "body", placeholder, "LEFT", "textDisabled")
    e.Placeholder:SetPoint("LEFT", e, "LEFT", 8, 0)
    e.Placeholder:SetPoint("RIGHT", e, "RIGHT", -8, 0)
  end
  local function sync(self)
    if self.Placeholder then
      self.Placeholder:SetShown((self:GetText() or "") == "" and not self:HasFocus())
    end
  end
  e:HookScript("OnEditFocusGained", function(self) self.Focus.Show(true); sync(self) end)
  e:HookScript("OnEditFocusLost", function(self) self.Focus.Show(false); sync(self) end)
  e:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
  e:HookScript("OnTextChanged", sync)
  sync(e)
  return e
end

----------------------------------------------------------------------
-- Checkbox (AD-05 3.5): plain unnamed 22x22 CheckButton on the classic check art; checked = gold tcui-check glyph
----------------------------------------------------------------------
local CHECK_ART = "Interface\\Buttons\\UI-CheckBox-"

function W.CheckBox(parent, label, onChange)
  local cb = CreateFrame("CheckButton", nil, parent)
  cb:SetSize(22, 22)
  cb:SetNormalTexture(CHECK_ART .. "Up")
  cb:SetPushedTexture(CHECK_ART .. "Down")
  cb:SetHighlightTexture(CHECK_ART .. "Highlight", "ADD")
  local function glyph(setter, getter, token)
    setter(cb, W.TEX.check)
    local t = getter(cb)
    if t then
      t:ClearAllPoints()
      t:SetPoint("CENTER", cb, "CENTER", 0, 0)
      t:SetSize(14, 14)
      t:SetVertexColor(C[token][1], C[token][2], C[token][3], 1)
    end
  end
  glyph(cb.SetCheckedTexture, cb.GetCheckedTexture, "gold")
  -- disabled + checked: the native grey check art
  cb:SetDisabledCheckedTexture(CHECK_ART .. "Check-Disabled")
  cb.Label = W.Text(cb, "body", label, "LEFT")
  cb.Label:SetPoint("LEFT", cb, "RIGHT", 6, 0)
  local w = (label and cb.Label:GetStringWidth()) or 0
  cb:SetHitRectInsets(0, -(w + 6), 0, 0)
  cb:SetScript("OnClick", function(self)
    if onChange then onChange(self:GetChecked() and true or false, self) end
  end)
  return cb
end
W.Checkbox = W.CheckBox   -- alias: existing call sites unchanged

-- Borderless glyph button: muted -> gold on hover, +1,-1 when pushed, hit rect +4, tooltip.
function W.IconButton(parent, texKey, size, tooltipTitle, tooltipBody)
  local b = CreateFrame("Button", nil, parent)
  local s = size or 18
  b:SetSize(s, s)
  b:SetHitRectInsets(-4, -4, -4, -4)
  b.Icon = b:CreateTexture(nil, "OVERLAY")
  b.Icon:SetSize(s, s)
  b.Icon:SetPoint("CENTER", b, "CENTER", 0, 0)
  b.Icon:SetTexture(W.TEX[texKey] or texKey)
  local function tint(token) local c = C[token]; b.Icon:SetVertexColor(c[1], c[2], c[3], 1) end
  tint("textMuted")
  b:SetScript("OnEnter", function(self) self.hover = true; tint("gold") end)
  b:SetScript("OnLeave", function(self)
    self.hover = false
    self.Icon:SetPoint("CENTER", self, "CENTER", 0, 0)
    tint("textMuted")
  end)
  b:SetScript("OnMouseDown", function(self) self.Icon:SetPoint("CENTER", self, "CENTER", 1, -1) end)
  b:SetScript("OnMouseUp", function(self) self.Icon:SetPoint("CENTER", self, "CENTER", 0, 0) end)
  if tooltipTitle then W.AttachTooltip(b, tooltipTitle, tooltipBody, "ANCHOR_BOTTOM") end
  return b
end

-- Ruby 24x24 close button with the tcui-close X (13 px, #FFD36A).
function W.CloseButton(parent, onClick)
  local b = W.NewFrame(parent, "Button")
  b:SetSize(24, 24)
  b.look = BUTTON_LOOK.primary
  b.Label = W.Text(b, "body", "", "CENTER")   -- keeps refreshButton contract
  b.X = b:CreateTexture(nil, "OVERLAY")
  b.X:SetSize(13, 13)
  b.X:SetPoint("CENTER", b, "CENTER", 0, 0)
  b.X:SetTexture(W.TEX.close)
  b.X:SetVertexColor(1, 0.827, 0.416, 1)
  refreshButton(b)
  b:SetScript("OnEnter", function(self) self.hover = true; refreshButton(self) end)
  b:SetScript("OnLeave", function(self)
    self.hover = false; self.pushed = false
    self.X:SetPoint("CENTER", self, "CENTER", 0, 0)
    refreshButton(self)
  end)
  b:SetScript("OnMouseDown", function(self)
    self.pushed = true; self.X:SetPoint("CENTER", self, "CENTER", 1, -1); refreshButton(self)
  end)
  b:SetScript("OnMouseUp", function(self)
    self.pushed = false; self.X:SetPoint("CENTER", self, "CENTER", 0, 0); refreshButton(self)
  end)
  if onClick then b:SetScript("OnClick", onClick) end
  return b
end

----------------------------------------------------------------------
-- Opaque singleton tooltip (AD-02 sec 5.1): our own frame, alpha-1.0 fill so chat never bleeds through.
-- GameTooltip is never restyled (Blizzard-shared).
----------------------------------------------------------------------
local Tooltip = {}
W.Tooltip = Tooltip
local tipFrame

local function ensureTip()
  if tipFrame then return tipFrame end
  local f = CreateFrame("Frame", nil, UIParent, "BackdropTemplate")
  f:SetFrameStrata("TOOLTIP")
  f:SetClampedToScreen(true)
  f:EnableMouse(false)
  W.Paint(f, "tipBg", "trimQuiet")
  local setBackdrop = BackdropTemplateMixin and BackdropTemplateMixin.SetBackdrop
  if setBackdrop and f.SetBackdropColor then
    setBackdrop(f, { bgFile = FLAT, edgeFile = FLAT, tile = false, edgeSize = 2,
      insets = { left = 2, right = 2, top = 2, bottom = 2 } })
    local bg, e = C.tipBg, C.trimQuiet
    f:SetBackdropColor(bg[1], bg[2], bg[3], 1)
    f:SetBackdropBorderColor(e[1], e[2], e[3], 1)
  end
  f.lines = {}
  f.used = 0
  f:Hide()
  tipFrame = f
  return f
end

function Tooltip:Open(owner, anchor)
  local f = ensureTip()
  f.used = 0
  for _, fs in ipairs(f.lines) do fs:Hide() end
  f:ClearAllPoints()
  f:SetPoint("TOP", owner, "BOTTOM", 0, -4)
  if anchor == "RIGHT" then f:ClearAllPoints(); f:SetPoint("LEFT", owner, "RIGHT", 6, 0)
  elseif anchor == "TOP" then f:ClearAllPoints(); f:SetPoint("BOTTOM", owner, "TOP", 0, 4)
  elseif anchor == "LEFT" then f:ClearAllPoints(); f:SetPoint("RIGHT", owner, "LEFT", -6, 0) end
  f:SetSize(20, 20)
  f:Show()
  return f
end

function Tooltip:AddLine(text, color, wrap)
  local f = ensureTip()
  f.used = f.used + 1
  local fs = f.lines[f.used]
  if not fs then
    fs = f:CreateFontString(nil, "OVERLAY")
    f.lines[f.used] = fs
    fs:SetJustifyH("LEFT")
  end
  W.SetFontRole(fs, "body")
  local c = type(color) == "string" and C[color] or color or C.text
  fs:SetTextColor(c[1], c[2], c[3], 1)
  fs:SetWordWrap(wrap and true or false)
  fs:SetWidth(wrap and 240 or 0)
  fs:SetText(text or "")
  fs:ClearAllPoints()
  local prev = f.lines[f.used - 1]
  if prev and f.used > 1 then fs:SetPoint("TOPLEFT", prev, "BOTTOMLEFT", 0, -3)
  else fs:SetPoint("TOPLEFT", f, "TOPLEFT", 10, -10) end
  fs:Show()
  local width, height = 0, 0
  for i = 1, f.used do
    local l = f.lines[i]
    width = math.max(width, l:GetStringWidth())
    height = height + l:GetStringHeight() + (i > 1 and 3 or 0)
  end
  f:SetSize(width + 20, height + 20)
  return fs
end

function Tooltip:Close()
  if tipFrame then tipFrame:Hide() end
end

----------------------------------------------------------------------
-- Rounded capsule (AD-06 3.5): shared 3-slice from tcui-countpill / tcui-countpill-rim (cap = h / 2).
-- Returns { Fill = {l,m,r}, Rim = {l,m,r}, ok }; ok == false -> the art is missing (caller falls back).
----------------------------------------------------------------------
local function slice(tex, path, u0, u1)
  local ok = tex:SetTexture(path)
  tex:SetTexCoord(u0, u1, 0, 1)
  return ok ~= false   -- nil (older clients) is treated as loaded; only an explicit false means missing
end

local function capsule(frame, h)
  local cap = (h or 16) / 2
  local function trio(layer, path)
    local l = frame:CreateTexture(nil, layer)
    l:SetPoint("TOPLEFT"); l:SetPoint("BOTTOMLEFT"); l:SetWidth(cap)
    local r = frame:CreateTexture(nil, layer)
    r:SetPoint("TOPRIGHT"); r:SetPoint("BOTTOMRIGHT"); r:SetWidth(cap)
    local m = frame:CreateTexture(nil, layer)
    m:SetPoint("TOPLEFT", l, "TOPRIGHT"); m:SetPoint("BOTTOMRIGHT", r, "BOTTOMLEFT")
    local ok = slice(l, path, 0, 0.25)
    ok = slice(m, path, 0.25, 0.75) and ok
    ok = slice(r, path, 0.75, 1) and ok
    return { l, m, r }, ok
  end
  local fill, fillOk = trio("BACKGROUND", W.TEX.countPill)
  local rim, rimOk = trio("ARTWORK", W.TEX.countPillRim)
  return { Fill = fill, Rim = rim, ok = (fillOk and rimOk) and true or false }
end
W.Capsule = capsule

local function tintSet(set, c, a)
  for _, t in ipairs(set) do t:SetVertexColor(c[1], c[2], c[3], a or c[4] or 1) end
end

-- Soft rounded pill. :Set(text, fillRGBA, rimRGB, textRGB); width = max(h*2, ceil(textW + 14)).
function W.SoftPill(parent, height)
  local h = height or 16
  local p = W.NewFrame(parent)
  p:SetHeight(h)
  local cap = capsule(p, h)
  p.Fill, p.Rim, p.capsuleOk = cap.Fill, cap.Rim, cap.ok
  if not cap.ok then
    for _, t in ipairs(p.Fill) do t:Hide() end
    for _, t in ipairs(p.Rim) do t:Hide() end
  end
  p.Label = W.Text(p, "caption", "", "CENTER")
  p.Label:SetPoint("CENTER", p, "CENTER", 0, 0)
  function p:Set(text, fill, rim, textc)
    fill = fill or C.bg0
    rim = rim or C.textMuted
    textc = textc or C.text
    self.Label:SetText(text or "")
    self.Label:SetTextColor(textc[1], textc[2], textc[3], 1)
    if self.capsuleOk then
      tintSet(self.Fill, fill)
      tintSet(self.Rim, rim, 1)
    else
      W.Paint(self, C.bg0, { rim[1], rim[2], rim[3], 0.6 })   -- Option A fallback: quiet 1 px edge, never neon
    end
    self:SetWidth(math.max(h * 2, math.ceil((self.Label:GetStringWidth() or 0) + 14)))
  end
  return p
end
W.RoundedPill = W.SoftPill

-- Reason tag (e.g. "Your Profession"): tinted fill 16%, rim 90%, coloured text; no leading dot. :Set(text, token|array)
function W.Pill(parent, height)
  local p = W.SoftPill(parent, height or 16)
  local softSet = p.Set
  function p:Set(text, color)
    local c = type(color) == "string" and C[color] or color or C.textMuted
    softSet(self, text, { c[1], c[2], c[3], 0.16 }, { c[1], c[2], c[3], 0.9 }, c)
  end
  return p
end

-- Solid-ish intent badge (WTB / WTS / LF / LFW): soft pill, intent fill 85%, dark text, fixed width 38.
function W.IntentBadge(parent)
  local b = W.SoftPill(parent, 16)
  b:SetWidth(38)
  local softSet = b.Set
  function b:Set(intent)
    local c = W.IntentColor(intent)
    local rim = { math.min(1, c[1] * 1.15), math.min(1, c[2] * 1.15), math.min(1, c[3] * 1.15) }
    softSet(self, intent or "", { c[1], c[2], c[3], 0.85 }, rim, C.badgeText)
    self:SetWidth(38)
  end
  return b
end

----------------------------------------------------------------------
-- Chrome factory (AD-16.4 pattern): PortraitFrameTemplate + NoPortrait gold NineSlice; plaque fallback.
----------------------------------------------------------------------
local FOREVER_TEMPLATE = "PortraitFrameTemplate"
local FOREVER_LAYOUT = "ButtonFrameTemplateNoPortrait"
local FOREVER_BORDER = { 1, 0.84, 0.45, 1 }
local FOREVER_BG_TINT = { 0.55, 0.45, 0.33 }

local function applyForeverChrome(f)
  local nine = f.NineSlice
  if nine then
    local ok = NineSliceUtil and NineSliceUtil.ApplyLayoutByName
      and pcall(NineSliceUtil.ApplyLayoutByName, nine, FOREVER_LAYOUT)
    if not ok and ButtonFrameTemplate_HidePortrait then pcall(ButtonFrameTemplate_HidePortrait, f) end
    if nine.SetBorderColor then pcall(nine.SetBorderColor, nine, unpack(FOREVER_BORDER)) end
  end
  if f.PortraitContainer and f.PortraitContainer.Hide then f.PortraitContainer:Hide() end
  if f.portrait and f.portrait.Hide then f.portrait:Hide() end
  if f.Bg and f.Bg.SetVertexColor then f.Bg:SetVertexColor(unpack(FOREVER_BG_TINT)) end
  if f.TopTileStreaks and f.TopTileStreaks.Show then f.TopTileStreaks:Show() end
end

-- Returns frame with f.chrome = "window" | "plaque", f.TitleLabel, f.Content (interior anchor frame).
function W.CreateChromeFrame(name, parent, title)
  local f
  if W.HasTemplate and W.HasTemplate(FOREVER_TEMPLATE) then
    local ok, fr = pcall(CreateFrame, "Frame", name, parent, FOREVER_TEMPLATE)
    if ok and fr then
      f = fr
      applyForeverChrome(f)
      if f.SetTitle then f:SetTitle(title or "") end
      local t = (f.GetTitleText and f:GetTitleText()) or (f.TitleContainer and f.TitleContainer.TitleText)
      if t then
        W.SetFontRole(t, "title")
        t:SetJustifyH("LEFT")
        t:SetWordWrap(false)
        if f.TitleContainer then
          t:ClearAllPoints()
          t:SetPoint("LEFT", f.TitleContainer, "LEFT", 62, 0)
          t:SetPoint("RIGHT", f.TitleContainer, "RIGHT", -70, 0)
        end
        f.TitleLabel = t
      end
      f.chrome = "window"
    end
  end
  if not f then
    f = CreateFrame("Frame", name, parent, "BackdropTemplate")
    W.Paint(f, "bg0", "trim", "card")
    f.Header = W.NewFrame(f)
    f.Header:SetPoint("TOPLEFT", f, "TOPLEFT", 3, -3)
    f.Header:SetPoint("TOPRIGHT", f, "TOPRIGHT", -3, -3)
    f.Header:SetHeight(32)
    W.Paint(f.Header, "bg2", "trimQuiet")
    f.TitleLabel = W.Text(f.Header, "title", title or "", "LEFT", "gold")
    f.TitleLabel:SetPoint("LEFT", f.Header, "LEFT", 62, 0)
    f.chrome = "plaque"
  end
  f.Content = CreateFrame("Frame", nil, f)
  f.Content:SetPoint("TOPLEFT", f, "TOPLEFT", 12, f.chrome == "window" and -30 or -38)
  f.Content:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, 10)
  return f
end

-- Overhanging 54 px medallion (UX sec 2.1): TOPLEFT -13,+16, click-through, above the border.
W.MEDALLION_TEXTURE = "Interface\\AddOns\\TradeChatUI\\Media\\Textures\\tcui-medallion"
function W.AttachMedallion(f)
  if f.Medallion then return f.Medallion end
  local m = CreateFrame("Frame", nil, f)
  m:SetSize(54, 54)
  m:SetPoint("TOPLEFT", f, "TOPLEFT", -13, 16)
  m:SetFrameLevel(((f.NineSlice and f.NineSlice:GetFrameLevel()) or f:GetFrameLevel()) + 5)
  m:EnableMouse(false)
  m.Icon = m:CreateTexture(nil, "ARTWORK")
  m.Icon:SetAllPoints()
  m.Icon:SetTexture(W.MEDALLION_TEXTURE)
  f.Medallion = m
  return m
end

-- Small coloured status dot (tab dots, ad strip)
function W.Dot(parent, size)
  local d = parent:CreateTexture(nil, "OVERLAY")
  d:SetSize(size or 8, size or 8)
  d:SetTexture(W.TEX.pip)
  function d:SetToken(token)
    local c = type(token) == "string" and C[token] or token or C.textMuted
    self:SetVertexColor(c[1], c[2], c[3], c[4] or 1)
  end
  return d
end

----------------------------------------------------------------------
-- CountBadge (AD-05 13.12, Option C): soft rounded crimson capsule, 3-slice, height 16,
-- width max(20, ceil(textW + 12)). Two addon textures: tcui-countpill (fill) + tcui-countpill-rim (rim),
-- each 32x16 white RGBA, tinted per state. Falls back to Option A (inline text, no box) if they fail to load.
----------------------------------------------------------------------
local BADGE_STYLE = "capsule"   -- "inline" | "paren" | "capsule"
W.BADGE_STYLE = BADGE_STYLE
local PILL_H, PILL_CAP, PILL_MINW, PILL_PAD = 16, 8, 20, 12

-- Pure: text for a count. n <= 0 / nil -> "". style "paren" wraps in parentheses.
function W.CountText(n, style)
  n = tonumber(n) or 0
  if n <= 0 then return "" end
  local txt = n > 99 and "99+" or tostring(math.floor(n))
  if style == "paren" then return "(" .. txt .. ")" end
  return txt
end

-- Pure: colour role of the count text. Gold when unseen or on the active tab, muted when idle.
function W.CountColorRole(active, unseen)
  if unseen or active then return "gold" end
  return "textMuted"
end

-- Pure: capsule palette (hex) per state. Unseen/active = crimson + gold rim; idle = dark + bronze rim.
function W.CountPalette(active, unseen)
  if active then return { fill = "8F1D18", rim = "FFD100", text = "FFE27A" } end
  if unseen then return { fill = "8F1D18", rim = "E2B24A", text = "FFE27A" } end
  return { fill = "261E1A", rim = "7A5B2A", text = "B9A789" }
end

-- Pure: capsule width for a measured text width.
function W.CountWidth(textW)
  return math.max(PILL_MINW, math.ceil((tonumber(textW) or 0) + PILL_PAD))
end

function W.CountBadge(parent)
  local b = CreateFrame("Frame", nil, parent)
  b:SetHeight(PILL_H)
  b:SetFrameLevel(parent:GetFrameLevel() + 3)
  b:EnableMouse(false)

  b.Text = b:CreateFontString(nil, "OVERLAY")
  W.SetFontRole(b.Text, "badge")
  b.count, b.emphasized, b.active = 0, false, false
  b.inline = (BADGE_STYLE ~= "capsule")
  if not b.inline then
    local cap = capsule(b, PILL_H)
    b.Fill, b.Rim = cap.Fill, cap.Rim
    if not cap.ok then
      for _, t in ipairs(b.Fill) do t:Hide() end
      for _, t in ipairs(b.Rim) do t:Hide() end
      b.inline = true   -- Option A fallback: no box, ever a square
    end
  end
  if b.inline then
    b.Text:SetPoint("LEFT", b, "LEFT", 0, 0)
  else
    b.Text:SetPoint("CENTER", b, "CENTER", 0, 0)
  end

  local function tint(set, hex)
    local c = rgb(hex)
    for _, t in ipairs(set) do t:SetVertexColor(c[1], c[2], c[3], 1) end
  end

  function b:Refresh()
    local n = tonumber(self.count) or 0
    if n <= 0 then self:Hide(); return end
    local style = (BADGE_STYLE == "paren") and "paren" or "capsule"
    self.Text:SetText(W.CountText(n, style))
    local tw = self.Text:GetStringWidth() or 0
    local unseen = self.emphasized
    if self.inline then
      self:SetWidth(math.max(1, tw))
      W.SetColor(self.Text, W.CountColorRole(self.active, unseen))
    else
      local pal = W.CountPalette(self.active, unseen)
      self:SetWidth(W.CountWidth(tw))
      tint(self.Fill, pal.fill)
      tint(self.Rim, pal.rim)
      local c = rgb(pal.text)
      self.Text:SetTextColor(c[1], c[2], c[3], 1)
    end
    self:Show()
  end

  -- n: nil/0 hides. emphasized: unseen matches on an inactive tab. active: parent tab is selected.
  function b:SetCount(n, emphasized, active)
    self.count = n
    self.emphasized = emphasized and true or false
    if active ~= nil then self.active = active and true or false end
    self:Refresh()
  end
  function b:SetActiveTab(active)
    self.active = active and true or false
    self:Refresh()
  end
  b:Hide()
  return b
end

----------------------------------------------------------------------
-- W.Segmented (AD-03 sec 4.5): flat toggle. items = { {key, label}, ... }; unnamed frames only.
----------------------------------------------------------------------
function W.Segmented(parent, items, onSelect)
  local f = W.NewFrame(parent)
  f:SetHeight(28)
  W.Paint(f, "bg0", { C.line[1], C.line[2], C.line[3], 0.6 })   -- one quiet outer edge
  f.segs, f.byKey, f.activeKey = {}, {}, nil

  -- AD-06 3.3: active = warm lit fill (8A6A22 -> 3B2A0D) + soft 2 px gold underline, NO box edge; words FFF1B8.
  -- Idle = dark recess, transparent edge, words B8962E.
  local LIT_TOP, LIT_BOT = rgb("8A6A22"), rgb("3B2A0D")
  local NO_EDGE = { 0, 0, 0, 0 }
  local function paint(seg)
    local active = (f.activeKey == seg.key)
    if active then
      W.Paint(seg, LIT_BOT, NO_EDGE)
      seg.Lit:Show()
      seg.Label:SetTextColor(1, 0.945, 0.722, 1)
    else
      seg.Lit:Hide()
      if seg.hover then
        W.Paint(seg, "bg0", { C.trimQuiet[1], C.trimQuiet[2], C.trimQuiet[3], 0.5 })
        W.SetColor(seg.Label, "text")
      else
        W.Paint(seg, "bg0", NO_EDGE)
        seg.Label:SetTextColor(0.722, 0.588, 0.18, 1)
      end
    end
    seg.Underline:SetShown(active)
  end

  local function relayout()
    local x = 0
    for _, seg in ipairs(f.segs) do
      local w = math.max(56, math.ceil((seg.Label:GetStringWidth() or 0) + 24))
      seg:SetWidth(w)
      seg:ClearAllPoints()
      seg:SetPoint("TOPLEFT", f, "TOPLEFT", x, 0)
      seg:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", x, 0)
      x = x + w
    end
    f:SetWidth(math.max(1, x))
  end

  for _, it in ipairs(items or {}) do
    local seg = W.NewFrame(f, "Button")
    seg.key = it[1]
    seg.Label = W.Text(seg, "label", it[2] or "", "CENTER", "textMuted")
    seg.Label:SetPoint("CENTER")
    seg.Lit = seg:CreateTexture(nil, "BORDER")
    seg.Lit:SetPoint("TOPLEFT", seg, "TOPLEFT", 1, -1)
    seg.Lit:SetPoint("BOTTOMRIGHT", seg, "BOTTOMRIGHT", -1, 1)
    seg.Lit:SetColorTexture((LIT_TOP[1] + LIT_BOT[1]) / 2, (LIT_TOP[2] + LIT_BOT[2]) / 2, (LIT_TOP[3] + LIT_BOT[3]) / 2, 1)
    if seg.Lit.SetGradient and _G.CreateColor then
      pcall(seg.Lit.SetGradient, seg.Lit, "VERTICAL", _G.CreateColor(LIT_BOT[1], LIT_BOT[2], LIT_BOT[3], 1),
        _G.CreateColor(LIT_TOP[1], LIT_TOP[2], LIT_TOP[3], 1))
    end
    seg.Lit:Hide()
    seg.Underline = seg:CreateTexture(nil, "OVERLAY")
    seg.Underline:SetColorTexture(C.gold[1], C.gold[2], C.gold[3], 0.85)
    seg.Underline:SetHeight(2)
    seg.Underline:SetPoint("BOTTOMLEFT", seg, "BOTTOMLEFT", 6, 1)
    seg.Underline:SetPoint("BOTTOMRIGHT", seg, "BOTTOMRIGHT", -6, 1)
    seg.Underline:Hide()
    seg:SetScript("OnEnter", function(self) self.hover = true; paint(self) end)
    seg:SetScript("OnLeave", function(self) self.hover = false; paint(self) end)
    seg:SetScript("OnClick", function(self)
      f:SetActive(self.key)
      if onSelect then onSelect(self.key) end
    end)
    f.segs[#f.segs + 1] = seg
    f.byKey[seg.key] = seg
    paint(seg)
  end

  function f:SetActive(key)
    self.activeKey = key
    for _, seg in ipairs(self.segs) do paint(seg) end
  end

  function f:SetLabel(key, text)
    local seg = self.byKey[key]
    if not seg then return end
    seg.Label:SetText(text or "")
    relayout()
  end

  relayout()
  return f
end

