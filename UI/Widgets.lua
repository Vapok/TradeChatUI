-- UI/Widgets.lua: "Treasurer's Ledger" widget kit (AD-01 §7.1, UX §1).
-- Palette/chrome pattern ported from CommunityDKPForever (AD-16.4): gold NineSlice window, gold-trim cards,
-- medallion overhang. All backdrops go through BackdropTemplate frames; fonts are font OBJECTS only (never SetFont).
local addonName, ns = ...

local W = {}
ns.W = W

local CreateFrame = CreateFrame
local unpack = unpack

----------------------------------------------------------------------
-- Palette (UX §1.3). Each token = { r, g, b, a }.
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
  -- AD-02 §5.1 / UX §10.13 additions (tabs, count badges, opaque tooltip)
  tabActTop = "7A5C1E", tabActMid = "5A4318", tabActBot = "3A2C16",
  tabInTop = "2A2013", tabInBot = "150F09", tabRimIn = "5A4731",
  bevel = "F3D98A", labelActive = "FFF1CC",
  badgeBgA = "120C05", badgeBgI = "120A05", badgeTextA = "FFE27A",
  tipBg = "0B0806",
  -- AD-03 §3.3 additions (match highlight, difficulty colours)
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
-- Fonts: font OBJECT roles (UX §1.4). Never SetFont.
----------------------------------------------------------------------
local FONT = {
  title = "GameFontNormalLarge",
  heading = "GameFontNormal",
  body = "GameFontHighlight",
  caption = "GameFontHighlightSmall",
  label = "GameFontNormalSmall",
  readout = "GameFontNormalHuge",
  badge = "NumberFontNormal",   -- bold outlined digits; falls back to GameFontNormal (font OBJECT only, never SetFont)
}
W.FONT = FONT

-- Glyph textures (AD-02 §1 / §5.1). Path has no extension.
local TEX_PATH = "Interface\\AddOns\\TradeChatUI\\Media\\Textures\\"
W.TEX = {
  check = TEX_PATH .. "tcui-check", close = TEX_PATH .. "tcui-close", search = TEX_PATH .. "tcui-search",
  changelog = TEX_PATH .. "tcui-changelog", gear = TEX_PATH .. "tcui-gear", pip = TEX_PATH .. "tcui-pip",
  medallion = TEX_PATH .. "tcui-medallion",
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
  if not obj and role == "badge" then obj = _G.GameFontNormal end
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
-- Tooltip helper: gold title + body (UX §2.8)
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
-- Card / panel: bg1 fill, UI-Tooltip-Border edge in trimQuiet, optional gold heading + 1px rule
----------------------------------------------------------------------
function W.Card(parent, heading)
  local card = W.NewFrame(parent)
  W.Paint(card, "bg1", "trimQuiet", "card")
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
-- Buttons: normal | primary (ruby) | danger | ready (gold)
----------------------------------------------------------------------
local BUTTON_LOOK = {
  normal  = { bg = "bg2", border = "line", hoverBg = "bg3", hoverBorder = "trim", pushBg = "bg4", text = "text" },
  primary = { bg = "ruby", border = "trim", hoverBg = "rubyHover", hoverBorder = "gold", pushBg = "bg4", text = "gold" },
  danger  = { bg = "bg2", border = "negative", hoverBg = "bg3", hoverBorder = "negative", pushBg = "bg4", text = "text" },
  ready   = { bg = "trim", border = "gold", hoverBg = "gold", hoverBorder = "gold", pushBg = "trimQuiet", text = "badgeText" },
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

function W.Button(parent, text, variant, width, height)
  local b = W.NewFrame(parent, "Button")
  b.look = BUTTON_LOOK[variant or "normal"] or BUTTON_LOOK.normal
  b:SetSize(width or 100, height or 24)
  b.Label = W.Text(b, "body", text, "CENTER")
  b.Label:SetPoint("LEFT", b, "LEFT", 6, 0)
  b.Label:SetPoint("RIGHT", b, "RIGHT", -6, 0)
  b.Label:SetWordWrap(false)
  b:SetScript("OnEnter", function(self) self.hover = true; refreshButton(self) end)
  b:SetScript("OnLeave", function(self) self.hover = false; self.pushed = false; refreshButton(self) end)
  b:SetScript("OnMouseDown", function(self) self.pushed = true; refreshButton(self) end)
  b:SetScript("OnMouseUp", function(self) self.pushed = false; refreshButton(self) end)
  local baseEnable, baseDisable = b.Enable, b.Disable
  function b:Enable() baseEnable(self); refreshButton(self) end
  function b:Disable() baseDisable(self); refreshButton(self) end
  function b:SetText(t) self.Label:SetText(t or "") end
  function b:GetText() return self.Label:GetText() end
  refreshButton(b)
  return b
end

-- Square glyph button (close / gear). glyph is plain text drawn with a font object.
function W.GlyphButton(parent, glyph, variant, width, height)
  local b = W.Button(parent, glyph, variant, width or 22, height or 20)
  b.Label:ClearAllPoints()
  b.Label:SetPoint("CENTER", b, "CENTER", 0, 0)
  return b
end

----------------------------------------------------------------------
-- Edit box: bg0 well, line border, trim on focus
----------------------------------------------------------------------
function W.EditBox(parent, width, height, placeholder)
  local e = CreateFrame("EditBox", nil, parent, "BackdropTemplate")
  e:SetSize(width or 200, height or 28)
  e:SetAutoFocus(false)
  e:SetTextInsets(8, 8, 0, 0)
  local fo = _G[FONT.body]
  if fo then e:SetFontObject(fo) end
  W.Paint(e, "bg0", "line")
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
  e:SetScript("OnEditFocusGained", function(self) W.Paint(self, "bg0", "trim"); sync(self) end)
  e:SetScript("OnEditFocusLost", function(self) W.Paint(self, "bg0", "line"); sync(self) end)
  e:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
  e:HookScript("OnTextChanged", sync)
  sync(e)
  return e
end

----------------------------------------------------------------------
-- Checkbox: 17x17 well, gold check, optional right-hand label
----------------------------------------------------------------------
-- Native CheckButton (toggles itself); checked state = real tcui-check glyph, never a filled square.
function W.CheckBox(parent, label, onChange)
  local cb = CreateFrame("CheckButton", nil, parent, "BackdropTemplate")
  cb:SetSize(17, 17)
  W.Paint(cb, "bg0", "trimQuiet")
  local function glyph(setter, token)
    setter(cb, W.TEX.check)
    local t = (setter == cb.SetCheckedTexture) and cb:GetCheckedTexture() or cb:GetDisabledCheckedTexture()
    if t then
      t:ClearAllPoints()
      t:SetPoint("CENTER", cb, "CENTER", 0, 0)
      t:SetSize(13, 13)
      t:SetVertexColor(C[token][1], C[token][2], C[token][3], 1)
    end
  end
  glyph(cb.SetCheckedTexture, "gold")
  glyph(cb.SetDisabledCheckedTexture, "textDisabled")
  cb.Label = W.Text(cb, "body", label, "LEFT")
  cb.Label:SetPoint("LEFT", cb, "RIGHT", 6, 0)
  local w = (label and cb.Label:GetStringWidth()) or 0
  cb:SetHitRectInsets(0, -(w + 6), 0, 0)
  cb:SetScript("OnEnter", function(self) if self:IsEnabled() then W.Paint(self, "bg0", "trim") end end)
  cb:SetScript("OnLeave", function(self) W.Paint(self, "bg0", self:IsEnabled() and "trimQuiet" or "rule") end)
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
-- Opaque singleton tooltip (AD-02 §5.1): our own frame, alpha-1.0 fill so chat never bleeds through.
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
-- Pill: tinted fill (14%), 1px border (85%), coloured text + leading dot. :Set(text, colorTokenOrArray)
----------------------------------------------------------------------
function W.Pill(parent, height)
  local p = W.NewFrame(parent)
  p:SetHeight(height or 17)
  p.Dot = p:CreateTexture(nil, "ARTWORK")
  p.Dot:SetSize(6, 6)
  p.Dot:SetPoint("LEFT", p, "LEFT", 6, 0)
  p.Label = W.Text(p, "caption", "", "LEFT")
  p.Label:SetPoint("LEFT", p.Dot, "RIGHT", 4, 0)
  function p:Set(text, color)
    local c = type(color) == "string" and C[color] or color or C.textMuted
    self.Label:SetText(text or "")
    self.Label:SetTextColor(c[1], c[2], c[3], 1)
    self.Dot:SetColorTexture(c[1], c[2], c[3], 1)
    W.Paint(self, { c[1], c[2], c[3], 0.14 }, { c[1], c[2], c[3], 0.85 })
    self:SetWidth(self.Label:GetStringWidth() + 26)
  end
  return p
end

-- Solid intent badge (WTB / WTS / LF / LFW), dark text
function W.IntentBadge(parent)
  local b = W.NewFrame(parent)
  b:SetSize(38, 17)
  b.Label = W.Text(b, "caption", "", "CENTER", "badgeText")
  b.Label:SetAllPoints()
  function b:Set(intent)
    local c = W.IntentColor(intent)
    self.Label:SetText(intent or "")
    W.Paint(self, c, c)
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

function W.HasTemplate(name)
  return (C_XMLUtil and C_XMLUtil.GetTemplateInfo and C_XMLUtil.GetTemplateInfo(name) ~= nil) and true or false
end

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
  if W.HasTemplate(FOREVER_TEMPLATE) then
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

-- Overhanging 54 px medallion (UX §2.1): TOPLEFT -13,+16, click-through, above the border.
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
-- CountBadge (AD-02 §5.1 / UX §10.13): bold pill, height 18, width max(24, textW+16), "99+" never clips.
-- Contrast: active 15.19, inactive-emphasised 13.42, inactive-muted >= 6.8.
----------------------------------------------------------------------
function W.CountBadge(parent)
  local b = W.NewFrame(parent)
  b:SetHeight(18)
  b:SetFrameLevel(parent:GetFrameLevel() + 3)
  b:EnableMouse(false)
  b.Text = b:CreateFontString(nil, "OVERLAY")
  W.SetFontRole(b.Text, "badge")
  b.Text:SetPoint("CENTER", b, "CENTER", 0, 0)
  b.count, b.emphasized, b.active = 0, false, false

  function b:Refresh()
    local n = tonumber(self.count) or 0
    if n <= 0 then self:Hide(); return end
    self.Text:SetText(n > 99 and "99+" or tostring(n))
    self:SetWidth(math.max(24, self.Text:GetStringWidth() + 16))
    local bg, fg
    if self.active then bg, fg = "badgeBgA", "badgeTextA"
    elseif self.emphasized then bg, fg = "badgeBgI", "gold"
    else bg, fg = "badgeBgI", "textMuted" end
    W.Paint(self, bg, "trim")
    W.SetColor(self.Text, fg)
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
-- Tab (AD-02 §5.1 / UX §10.2, §10.13): chamfered, beveled, gold-trimmed. kind = "main" | "sub" | "pill".
-- Layers (WHITE8X8): Rim (border colour), FillTop/FillBot (gradient stops), Bevel (1 px), Fuse (main+active).
----------------------------------------------------------------------
local TAB_KIND = {
  main = { h = 21, hActive = 27, chamfer = 9, font = "heading", width = 96 },
  sub  = { h = 28, hActive = 28, chamfer = 5, font = "body", width = 91 },
  pill = { h = 28, hActive = 28, chamfer = 5, font = "body", width = 108 },
}

local function setChamfer(tex, c)
  if tex.SetVertexOffset and c and c > 0 then
    tex:SetVertexOffset(1, c, 0)    -- UPPER_LEFT_VERTEX
    tex:SetVertexOffset(3, -c, 0)   -- UPPER_RIGHT_VERTEX
  end
end

-- Vertical gradient from bottom colour to top colour (token or {r,g,b}); flat top colour if unsupported.
local function setVGradient(tex, bottom, top)
  local cb = type(bottom) == "string" and C[bottom] or bottom
  local ct = type(top) == "string" and C[top] or top
  local ok = false
  if tex.SetGradient and CreateColor then
    ok = pcall(tex.SetGradient, tex, "VERTICAL", CreateColor(cb[1], cb[2], cb[3], 1), CreateColor(ct[1], ct[2], ct[3], 1))
  end
  if not ok then tex:SetColorTexture(ct[1], ct[2], ct[3], 1) end
end

local function layoutTab(t)
  local k = t.kindDef
  local active = t.active
  t:SetHeight(active and k.hActive or k.h)
  local bw = active and 2 or 1
  t.Rim:ClearAllPoints()
  t.Rim:SetAllPoints(t)
  t.FillTop:ClearAllPoints()
  t.FillTop:SetPoint("TOPLEFT", t, "TOPLEFT", bw, -bw)
  t.FillTop:SetPoint("BOTTOMRIGHT", t, "RIGHT", -bw, 0)
  t.FillBot:ClearAllPoints()
  t.FillBot:SetPoint("TOPLEFT", t, "LEFT", bw, 0)
  t.FillBot:SetPoint("BOTTOMRIGHT", t, "BOTTOMRIGHT", -bw, bw)
  t.Bevel:ClearAllPoints()
  t.Bevel:SetPoint("TOPLEFT", t, "TOPLEFT", k.chamfer + bw, -bw)
  t.Bevel:SetPoint("TOPRIGHT", t, "TOPRIGHT", -(k.chamfer + bw), -bw)
  t.Bevel:SetHeight(1)
  t.Underline:SetShown(active and t.kind == "main")
  if t.Fuse then t.Fuse:SetShown(active) end
end

local function paintTab(t)
  local active, hover = t.active, t.hover
  local rim
  if active then
    rim = "trim"
    setVGradient(t.FillTop, "tabActMid", "tabActTop")   -- top half: mid -> top stop
    setVGradient(t.FillBot, "tabActBot", "tabActMid")   -- bottom half: bot -> mid stop
  else
    rim = hover and "trim" or (t.kind == "main" and "tabRimIn" or "trimQuiet")
    local ct, cb = C.tabInTop, C.tabInBot
    local m = { (ct[1] + cb[1]) / 2, (ct[2] + cb[2]) / 2, (ct[3] + cb[3]) / 2 }
    setVGradient(t.FillTop, m, ct)
    setVGradient(t.FillBot, cb, m)
  end
  local r = C[rim]
  t.Rim:SetColorTexture(r[1], r[2], r[3], 1)
  local bv = C.bevel
  t.Bevel:SetColorTexture(bv[1], bv[2], bv[3], active and 1 or 0)
  local label
  if active then label = "labelActive"
  elseif hover then label = "gold"
  else label = (t.kind == "main") and "textMuted" or "text" end
  W.SetColor(t.Label, label)
  if t.Badge then t.Badge:SetActiveTab(active) end
end

function W.Tab(parent, kind, label)
  kind = TAB_KIND[kind] and kind or "main"
  local k = TAB_KIND[kind]
  local t = CreateFrame("Button", nil, parent)
  t.kind, t.kindDef, t.active, t.hover = kind, k, false, false
  t:SetSize(k.width, k.h)

  t.Rim = t:CreateTexture(nil, "BACKGROUND", nil, 0)
  t.FillTop = t:CreateTexture(nil, "BACKGROUND", nil, 1)
  t.FillBot = t:CreateTexture(nil, "BACKGROUND", nil, 1)
  t.Rim:SetTexture(FLAT)
  t.FillTop:SetTexture(FLAT)
  t.FillBot:SetTexture(FLAT)
  t.Bevel = t:CreateTexture(nil, "ARTWORK")
  t.Bevel:SetTexture(FLAT)
  t.Underline = t:CreateTexture(nil, "ARTWORK")
  t.Underline:SetColorTexture(C.gold[1], C.gold[2], C.gold[3], 1)
  t.Underline:SetHeight(2)
  t.Underline:SetPoint("BOTTOMLEFT", t, "BOTTOMLEFT", k.chamfer, 0)
  t.Underline:SetPoint("BOTTOMRIGHT", t, "BOTTOMRIGHT", -k.chamfer, 0)
  t.Underline:Hide()
  setChamfer(t.Rim, k.chamfer)
  setChamfer(t.FillTop, k.chamfer)

  if kind == "main" then
    -- Fuse: 4 px strip (tabActBot) reaching 3 px below the tab, above the window NineSlice, hiding the gold frame edge.
    local fuse = CreateFrame("Frame", nil, t)
    local host = parent.NineSlice
    if not host and parent.GetParent and parent:GetParent() then host = parent:GetParent().NineSlice end
    fuse:SetFrameLevel(math.max(t:GetFrameLevel() + 1, (host and host:GetFrameLevel() or 0) + 2))
    fuse:SetHeight(4)
    fuse:SetPoint("BOTTOMLEFT", t, "BOTTOMLEFT", k.chamfer, -3)
    fuse:SetPoint("BOTTOMRIGHT", t, "BOTTOMRIGHT", -k.chamfer, -3)
    fuse.Tex = fuse:CreateTexture(nil, "ARTWORK")
    fuse.Tex:SetAllPoints()
    fuse.Tex:SetColorTexture(C.tabActBot[1], C.tabActBot[2], C.tabActBot[3], 1)
    fuse:Hide()
    t.Fuse = fuse
  end

  t.Label = t:CreateFontString(nil, "OVERLAY")
  W.SetFontRole(t.Label, k.font)
  t.Label:SetJustifyH("CENTER")
  t.Label:SetWordWrap(false)
  t.Label:SetText(label or "")
  t.Label:SetPoint("LEFT", t, "LEFT", 8, 0)
  t.Label:SetPoint("RIGHT", t, "RIGHT", -8, 0)
  if kind == "main" then
    t.Badge = W.CountBadge(t)
    t.Badge:SetPoint("RIGHT", t, "RIGHT", -10, 0)
  end

  function t:SetText(text) self.Label:SetText(text or ""); self:Relayout() end
  function t:GetText() return self.Label:GetText() end

  -- Main tabs grow to fit label + badge (+6 px gap); the label shifts left of the badge.
  function t:Relayout()
    if self.kind ~= "main" then return end
    local lw = self.Label:GetStringWidth() or 0
    local bw = (self.Badge and self.Badge:IsShown()) and (self.Badge:GetWidth() + 6) or 0
    self:SetWidth(math.max(96, lw + 34 + bw))
    self.Label:ClearAllPoints()
    self.Label:SetPoint("LEFT", self, "LEFT", 8, 0)
    self.Label:SetPoint("RIGHT", self, "RIGHT", -(8 + bw), 0)
  end

  function t:SetActive(on)
    self.active = on and true or false
    layoutTab(self)
    paintTab(self)
    self:Relayout()
  end

  -- unseen/total (main only): badge shows total (or unseen if total absent); emphasised when unseen > 0 on an inactive tab.
  function t:SetCount(unseen, total)
    if not self.Badge then return end
    local u = tonumber(unseen) or 0
    local n = tonumber(total)
    if n == nil or n <= 0 then n = u end
    self.Badge:SetCount(n, u > 0 and not self.active, self.active)
    self:Relayout()
  end

  -- Status pip (Advertise): colour token, or nil to hide.
  function t:SetDot(token)
    if not token then
      if self.Pip then self.Pip:Hide() end
      return
    end
    if not self.Pip then
      self.Pip = W.Dot(self, 8)
      self.Pip:SetPoint("TOPRIGHT", self, "TOPRIGHT", -6, -5)
    end
    self.Pip:SetToken(token)
    self.Pip:Show()
  end

  t:SetScript("OnEnter", function(self) self.hover = true; paintTab(self) end)
  t:SetScript("OnLeave", function(self) self.hover = false; paintTab(self) end)
  layoutTab(t)
  paintTab(t)
  t:Relayout()
  return t
end

----------------------------------------------------------------------
-- W.Segmented (AD-03 §4.5): flat toggle. items = { {key, label}, ... }; unnamed frames only.
----------------------------------------------------------------------
function W.Segmented(parent, items, onSelect)
  local f = W.NewFrame(parent)
  f:SetHeight(28)
  W.Paint(f, "bg0", "line")
  f.segs, f.byKey, f.activeKey = {}, {}, nil

  local function paint(seg)
    local active = (f.activeKey == seg.key)
    if active then
      W.Paint(seg, "bg3", "trim")
      W.SetColor(seg.Label, "labelActive")
    else
      if seg.hover then
        W.Paint(seg, "bg0", "trimQuiet")
        W.SetColor(seg.Label, "text")
      else
        W.Paint(seg, "bg0", "line")
        W.SetColor(seg.Label, "textMuted")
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
    seg.Underline = seg:CreateTexture(nil, "OVERLAY")
    seg.Underline:SetColorTexture(C.gold[1], C.gold[2], C.gold[3], 1)
    seg.Underline:SetHeight(2)
    seg.Underline:SetPoint("BOTTOMLEFT", seg, "BOTTOMLEFT", 1, 1)
    seg.Underline:SetPoint("BOTTOMRIGHT", seg, "BOTTOMRIGHT", -1, 1)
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

