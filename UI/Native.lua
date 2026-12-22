-- UI/Native.lua: native Warcraft widget kit (AD-05 3.1-3.6, 3.9; TCUI-018 C64).
-- Extends ns.W (UI/Widgets.lua loads first). Every template/atlas goes through a cached guard with a fallback.
-- Rules: never pass a name to CreateFrame; never use a template whose parts are named with the parent token
-- (AD-05 3.9); font OBJECTS only; no per-frame scripts (animation = AnimationGroup); no new globals.
local addonName, ns = ...

local W = ns.W or {}
ns.W = W

local pcall, type, pairs = pcall, type, pairs
local ICON_UNKNOWN = "Interface\\Icons\\INV_Misc_QuestionMark"
W.ICON_UNKNOWN = ICON_UNKNOWN

local WHITE = "Interface\\Buttons\\WHITE8X8"
local GOLD = { 0.91, 0.73, 0.23, 1 }          -- #E8B93A

----------------------------------------------------------------------
-- 3.1 Guards. W.NewGuards(probes) builds a cached guard set; probes are injectable for headless tests:
--   probes.template(name) -> bool, probes.atlas(name) -> bool, probes.create(kind, name, parent, template) -> frame (real CreateFrame signature)
-- Each name is probed at most once per guard set.
----------------------------------------------------------------------
function W.NewGuards(probes)
  probes = probes or {}
  local G = { probeCount = 0 }
  local tplCache, atlasCache = {}, {}

  local function probeTemplate(name)
    if probes.template then return probes.template(name) and true or false end
    if not (C_XMLUtil and C_XMLUtil.GetTemplateInfo) then return false end
    local ok, info = pcall(C_XMLUtil.GetTemplateInfo, name)
    return ok and info ~= nil
  end
  local function probeAtlas(name)
    if probes.atlas then return probes.atlas(name) and true or false end
    if not (C_Texture and C_Texture.GetAtlasInfo) then return false end
    local ok, info = pcall(C_Texture.GetAtlasInfo, name)
    return ok and info ~= nil
  end

  function G.HasTemplate(name)
    if name == nil then return false end
    local v = tplCache[name]
    if v == nil then
      G.probeCount = G.probeCount + 1
      v = probeTemplate(name)
      tplCache[name] = v
    end
    return v
  end

  function G.HasAtlas(name)
    if name == nil then return false end
    local v = atlasCache[name]
    if v == nil then
      G.probeCount = G.probeCount + 1
      v = probeAtlas(name)
      atlasCache[name] = v
    end
    return v
  end

  -- Atlas when present; else fallback: file string -> SetTexture, colour table -> SetColorTexture, nil -> clear.
  -- Returns true only when the atlas was applied.
  function G.SetAtlas(tex, atlas, fallback)
    if not tex then return false end
    if atlas and G.HasAtlas(atlas) then
      tex:SetAtlas(atlas)
      return true
    end
    if type(fallback) == "string" then
      tex:SetTexture(fallback)
    elseif type(fallback) == "table" then
      tex:SetColorTexture(fallback[1] or 0, fallback[2] or 0, fallback[3] or 0, fallback[4] or 1)
    else
      tex:SetTexture(nil)
    end
    return false
  end

  -- Unnamed frame from a verified template, or nil. NEVER pass a name.
  function G.FromTemplate(kind, parent, template)
    if not G.HasTemplate(template) then return nil end
    local create = probes.create or CreateFrame
    local ok, f = pcall(create, kind, nil, parent, template)
    if ok then return f end
    return nil
  end

  return G
end

local Real = W.NewGuards()
W.HasTemplate = Real.HasTemplate
W.HasAtlas = Real.HasAtlas
W.SetAtlas = Real.SetAtlas
W.FromTemplate = Real.FromTemplate

function W.SafeIcon(tex, path)
  if not tex then return end
  if not tex:SetTexture(path) then tex:SetTexture(ICON_UNKNOWN) end
end

local function colorOf(token, fallback)
  local c = W.C and W.C[token]
  return c or fallback
end

local function edge4(owner, thickness, layer)
  local e = {}
  e.t = owner:CreateTexture(nil, layer or "BORDER")
  e.t:SetPoint("TOPLEFT"); e.t:SetPoint("TOPRIGHT"); e.t:SetHeight(thickness)
  e.b = owner:CreateTexture(nil, layer or "BORDER")
  e.b:SetPoint("BOTTOMLEFT"); e.b:SetPoint("BOTTOMRIGHT"); e.b:SetHeight(thickness)
  e.l = owner:CreateTexture(nil, layer or "BORDER")
  e.l:SetPoint("TOPLEFT"); e.l:SetPoint("BOTTOMLEFT"); e.l:SetWidth(thickness)
  e.r = owner:CreateTexture(nil, layer or "BORDER")
  e.r:SetPoint("TOPRIGHT"); e.r:SetPoint("BOTTOMRIGHT"); e.r:SetWidth(thickness)
  return e
end

-- BackdropTemplate frames only; goes through the mixin function so it is safe on the 12.1.5 engine.
local function applyBackdrop(f, def)
  local setBackdrop = BackdropTemplateMixin and BackdropTemplateMixin.SetBackdrop
  if setBackdrop and f.SetBackdropColor then setBackdrop(f, def) return true end
  return false
end

local FLAT = { bgFile = WHITE, edgeFile = WHITE, edgeSize = 1 }

local function flatBackdrop(f, bg, edge)
  if not applyBackdrop(f, FLAT) then return end
  f:SetBackdropColor(bg[1], bg[2], bg[3], bg[4] or 1)
  f:SetBackdropBorderColor(edge[1], edge[2], edge[3], edge[4] or 1)
end

----------------------------------------------------------------------
-- 3.2 Wells and floating panels
----------------------------------------------------------------------
-- Recessed well. Native inset template (Marble Bg + inset NineSlice) or a flat backdrop fallback.
W.INSET_BG_TINT = { 0.80, 0.72, 0.62 }   -- AD-06 3.1: warm, keeps the marble grain visible

function W.Inset(parent)
  local T = W.INSET_BG_TINT
  local f = W.FromTemplate("Frame", parent, "InsetFrameTemplate")
  if f then
    f.isNativeInset = true
    if f.Bg and f.Bg.SetVertexColor then f.Bg:SetVertexColor(T[1], T[2], T[3]) end
    return f
  end
  f = CreateFrame("Frame", nil, parent, "BackdropTemplate")
  f.isNativeInset = false
  if applyBackdrop(f, {
    bgFile = "Interface\\FrameGeneral\\UI-Background-Marble", tile = true, tileSize = 256,
    edgeFile = WHITE, edgeSize = 1,
  }) then
    f:SetBackdropColor(T[1], T[2], T[3], 1)
    f:SetBackdropBorderColor(0.012, 0.008, 0.004, 1)
  end
  local lip = f:CreateTexture(nil, "BORDER")
  lip:SetColorTexture(0.79, 0.65, 0.35, 0.30)
  lip:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 1, 1)
  lip:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -1, 1)
  lip:SetHeight(1)
  f.Lip = lip
  return f
end

-- Floating popover: opaque dialog art, raised above siblings. Never a well.
function W.Panel(parent)
  local f = CreateFrame("Frame", nil, parent, "BackdropTemplate")
  local ok = applyBackdrop(f, {
    bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background-Dark",
    edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
    tile = true, tileSize = 32, edgeSize = 24,
    insets = { left = 5, right = 5, top = 5, bottom = 5 },
  })
  local bg = colorOf("bg1", { 0.1, 0.08, 0.06, 1 })
  if ok then f:SetBackdropColor(bg[1], bg[2], bg[3], 1) end
  if parent and parent.GetFrameLevel then f:SetFrameLevel(parent:GetFrameLevel() + 30) end
  return f
end

----------------------------------------------------------------------
-- Overlay layering and click capture (AD-11 3; TCUI-025). The single source for popover / modal / scrim
-- levels. In-window overlays inherit the window's strata: never call SetFrameStrata on one.
-- Re-elevated on every show, so hide overlay frames' events with HookScript only (SetScript drops hooks).
----------------------------------------------------------------------
W.Elevation = { POPOVER = 100, MODAL = 150, SCRIM = 200 }   -- offsets from the window's level; all < NineSlice (500)
W.WINDOW_OVERLAY_STRATA = "FULLSCREEN_DIALOG"              -- separate windows that must stay over ours

-- Level = owning window (the ancestor parented to UIParent) + tier.
function W.Elevate(frame, tier)
  local root = frame
  while true do
    local parent = root:GetParent()
    if not parent or parent == _G.UIParent then break end
    root = parent
  end
  if root == frame then return end   -- no owning window: offsetting from itself would climb on every show
  -- template frames declared useParentLevel ignore SetFrameLevel until this is cleared
  if frame.SetUsingParentLevel then frame:SetUsingParentLevel(false) end
  frame:SetFrameLevel(root:GetFrameLevel() + W.Elevation[tier])
end

local function swallowWheel() end

-- Clicks and the mouse wheel stop here. An existing OnMouseWheel handler is kept.
function W.CaptureMouse(frame)
  frame:EnableMouse(true)
  frame:EnableMouseWheel(true)
  if not frame:GetScript("OnMouseWheel") then frame:SetScript("OnMouseWheel", swallowWheel) end
end

-- Opaque bg1 fill under a W.Panel backdrop, inset inside its border.
function W.Backing(frame)
  if frame.Backing then return frame.Backing end
  local t = frame:CreateTexture(nil, "BACKGROUND", nil, -8)
  t:SetPoint("TOPLEFT", frame, "TOPLEFT", 5, -5)
  t:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -5, 5)
  local c = colorOf("bg1", { 0.1, 0.08, 0.06, 1 })
  t:SetColorTexture(c[1], c[2], c[3], 1)
  frame.Backing = t
  return t
end

-- Hidden, unnamed, plain Frame (never a template frame as the overlay root), elevated and capturing before
-- the caller adds children. tier = "POPOVER" | "MODAL" | "SCRIM".
-- opts.dismissOnHide: hiding any ancestor hides the overlay for good. opts.backing: add W.Backing.
function W.Overlay(parent, tier, opts)
  local f = CreateFrame("Frame", nil, parent)
  f:Hide()
  W.Elevate(f, tier)
  W.CaptureMouse(f)
  f:HookScript("OnShow", function(self) W.Elevate(self, tier) end)
  if opts and opts.dismissOnHide then f:HookScript("OnHide", function(self) self:Hide() end) end
  if opts and opts.backing then W.Backing(f) end
  return f
end

----------------------------------------------------------------------
-- 3.4 Dropdown field (native replica; the menu itself stays MenuUtil in the page)
----------------------------------------------------------------------
function W.Dropdown(parent, width, height)
  local d = CreateFrame("Button", nil, parent)
  d:SetSize(width or 200, height or 30)
  local bg = d:CreateTexture(nil, "BACKGROUND")
  bg:SetAllPoints()
  W.SetAtlas(bg, "common-dropdown-textholder", colorOf("bg0", { 0.07, 0.05, 0.035, 1 }))
  d.Bg = bg
  local arrow = d:CreateTexture(nil, "ARTWORK")
  arrow:SetSize(18, 18)
  arrow:SetPoint("RIGHT", d, "RIGHT", -6, 0)
  d.Arrow = arrow
  local text = d:CreateFontString(nil, "OVERLAY")
  local fo = _G.GameFontHighlight
  if fo then text:SetFontObject(fo) end
  text:SetPoint("LEFT", d, "LEFT", 10, 0)
  text:SetPoint("RIGHT", arrow, "LEFT", -4, 0)
  text:SetJustifyH("LEFT")
  text:SetWordWrap(false)
  d.Text = text
  function d:SetText(t) self.Text:SetText(t or "") end
  function d:GetText() return self.Text:GetText() or "" end

  local function paintArrow(suffix)
    local base = "common-dropdown-a-button"
    if not (suffix and W.SetAtlas(arrow, base .. suffix, nil)) then
      W.SetAtlas(arrow, base, "Interface\\Buttons\\Arrow-Down-Up")
    end
  end
  paintArrow()
  d:HookScript("OnEnter", function() paintArrow("-hover") end)
  d:HookScript("OnLeave", function() paintArrow() end)
  d:HookScript("OnMouseDown", function() paintArrow("-pressed") end)
  d:HookScript("OnMouseUp", function() paintArrow() end)
  return d
end

----------------------------------------------------------------------
-- 3.5 Search box (plain EditBox + art; no search-box template, so no global parts)
----------------------------------------------------------------------
function W.Search(parent, width, height, placeholder)
  local e = CreateFrame("EditBox", nil, parent)
  e:SetSize(width or 220, height or 26)
  e:SetAutoFocus(false)
  e:SetTextInsets(24, 22, 0, 0)
  local fo = _G.GameFontHighlight
  if fo then e:SetFontObject(fo) end

  local nativeArt = W.HasAtlas("common-search-border-left") and W.HasAtlas("common-search-border-middle")
    and W.HasAtlas("common-search-border-right")
  if nativeArt then
    local l = e:CreateTexture(nil, "BACKGROUND")
    l:SetAtlas("common-search-border-left"); l:SetPoint("TOPLEFT"); l:SetPoint("BOTTOMLEFT"); l:SetWidth(8)
    local r = e:CreateTexture(nil, "BACKGROUND")
    r:SetAtlas("common-search-border-right"); r:SetPoint("TOPRIGHT"); r:SetPoint("BOTTOMRIGHT"); r:SetWidth(8)
    local m = e:CreateTexture(nil, "BACKGROUND")
    m:SetAtlas("common-search-border-middle")
    m:SetPoint("TOPLEFT", l, "TOPRIGHT"); m:SetPoint("BOTTOMRIGHT", r, "BOTTOMLEFT")
    e.Art = { l, m, r }
  else
    local fill = e:CreateTexture(nil, "BACKGROUND")
    fill:SetAllPoints()
    local c = colorOf("bg0", { 0.07, 0.05, 0.035, 1 })
    fill:SetColorTexture(c[1], c[2], c[3], 1)
    e.Edge = edge4(e, 1, "BORDER")
    for _, t in pairs(e.Edge) do t:SetColorTexture(0.012, 0.008, 0.004, 1) end
    e.Art = { fill }
  end

  local mag = e:CreateTexture(nil, "ARTWORK")
  mag:SetSize(14, 14)
  mag:SetPoint("LEFT", e, "LEFT", 6, 0)
  if not W.SetAtlas(mag, "common-search-magnifyingglass", W.TEX and W.TEX.search) then
    mag:SetVertexColor(0.73, 0.65, 0.54)
  end
  e.Magnifier = mag

  local clear = CreateFrame("Button", nil, e)
  clear:SetSize(14, 14)
  clear:SetPoint("RIGHT", e, "RIGHT", -5, 0)
  local ct = clear:CreateTexture(nil, "ARTWORK")
  ct:SetAllPoints()
  W.SetAtlas(ct, "common-search-clearbutton", W.TEX and W.TEX.close)
  clear.Tex = ct
  clear:Hide()
  e.Clear = clear

  local function sync(self)
    local has = (self:GetText() or "") ~= ""
    clear:SetShown(has and (self:HasFocus() or self.hovered) and true or false)
    if self.Placeholder then self.Placeholder:SetShown(not has and not self:HasFocus()) end
  end
  clear:SetScript("OnClick", function()
    e:SetText("")
    e:ClearFocus()
  end)

  function e:SetPlaceholder(text)
    if not self.Placeholder then
      local ph = self:CreateFontString(nil, "OVERLAY")
      local pf = _G.GameFontHighlight
      if pf then ph:SetFontObject(pf) end
      ph:SetTextColor(0.494, 0.447, 0.345)
      ph:SetPoint("LEFT", self, "LEFT", 24, 0)
      ph:SetPoint("RIGHT", self, "RIGHT", -22, 0)
      ph:SetJustifyH("LEFT")
      ph:SetWordWrap(false)
      self.Placeholder = ph
    end
    self.Placeholder:SetText(text or "")
    sync(self)
  end

  e:HookScript("OnTextChanged", sync)
  e:HookScript("OnEditFocusGained", sync)
  e:HookScript("OnEditFocusLost", sync)
  e:HookScript("OnEnter", function(self) self.hovered = true; sync(self) end)
  e:HookScript("OnLeave", function(self) self.hovered = false; sync(self) end)
  e:SetScript("OnEscapePressed", function(self) self:SetText(""); self:ClearFocus() end)
  if placeholder then e:SetPlaceholder(placeholder) end
  return e
end

----------------------------------------------------------------------
-- 3.5 Slider (minimal slider template, backdrop fallback). Callers use HookScript("OnValueChanged").
----------------------------------------------------------------------
function W.Slider(parent, minV, maxV, step, width)
  local s = W.FromTemplate("Slider", parent, "MinimalSliderTemplate")
  if s then
    s.sliderArt = "native"
  else
    s = CreateFrame("Slider", nil, parent, "BackdropTemplate")
    s:SetOrientation("HORIZONTAL")
    s:SetHeight(17)
    -- classic 8x8 Blizzard slider art; no flat colour
    applyBackdrop(s, {
      bgFile = "Interface\\Buttons\\UI-SliderBar-Background",
      edgeFile = "Interface\\Buttons\\UI-SliderBar-Border",
      tile = true, tileEdge = true, tileSize = 8, edgeSize = 8,
      insets = { left = 3, right = 3, top = 6, bottom = 6 },
    })
    s:SetThumbTexture("Interface\\Buttons\\UI-SliderBar-Button-Horizontal")
    local thumb = s.GetThumbTexture and s:GetThumbTexture()
    if thumb and thumb.SetSize then thumb:SetSize(32, 32) end
    s.isFallback = true
    s.sliderArt = "classic"
  end
  s:SetMinMaxValues(minV or 0, maxV or 1)
  s:SetValueStep(step or 1)
  if s.SetObeyStepOnDrag then s:SetObeyStepOnDrag(true) end
  if width then s:SetWidth(width) end
  return s
end

----------------------------------------------------------------------
-- 3.6 Row art kit: one call per pooled row, textures created once
----------------------------------------------------------------------
function W.RowArt(row, opts)
  opts = opts or {}
  local art = {}
  local washOn = opts.wash ~= false          -- G-3A: warm wash enabled by default

  -- Personal-match wash: one texture, horizontal gradient 26% -> 2%.
  local wash = row:CreateTexture(nil, "BACKGROUND", nil, 1)
  wash:SetAllPoints()
  local applied = false
  if washOn and wash.SetGradient and _G.CreateColor then
    applied = pcall(wash.SetGradient, wash, "HORIZONTAL",
      _G.CreateColor(GOLD[1], GOLD[2], GOLD[3], 0.26), _G.CreateColor(GOLD[1], GOLD[2], GOLD[3], 0.02))
  end
  if washOn and not applied then wash:SetColorTexture(GOLD[1], GOLD[2], GOLD[3], 0.12) end
  wash:Hide()
  art.Wash = wash

  local accent = row:CreateTexture(nil, "ARTWORK")
  accent:SetColorTexture(GOLD[1], GOLD[2], GOLD[3], 1)
  accent:SetPoint("TOPLEFT"); accent:SetPoint("BOTTOMLEFT"); accent:SetWidth(3)
  accent:Hide()
  art.Accent = accent

  local hover = row:CreateTexture(nil, "HIGHLIGHT")
  hover:SetTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight")
  hover:SetBlendMode("ADD")
  hover:SetVertexColor(1, 0.847, 0.459, 0.30)
  hover:SetAllPoints()
  hover:Hide()
  art.Hover = hover

  if opts.divider ~= false then
    local tq = colorOf("trimQuiet", { 0.55, 0.45, 0.30, 1 })
    local div = row:CreateTexture(nil, "BORDER")
    div:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 8, 0)
    div:SetPoint("BOTTOMRIGHT", row, "BOTTOMRIGHT", -12, 0)
    div:SetHeight(1)
    div:SetColorTexture(tq[1], tq[2], tq[3], 0.35)
    art.Divider = div
  end

  function art.SetHover(on) hover:SetShown(on and true or false) end
  function art.SetMatch(on)
    accent:SetShown(on and true or false)
    wash:SetShown((on and washOn) and true or false)
  end
  row.Art = art
  function row:SetHover(on) art.SetHover(on) end
  function row:SetMatch(on) art.SetMatch(on) end
  if row.HookScript then
    row:HookScript("OnEnter", function() art.SetHover(true) end)
    row:HookScript("OnLeave", function() art.SetHover(false) end)
  end
  return art
end

----------------------------------------------------------------------
-- 3.11 Pulse: one AnimationGroup (Alpha 0.40 -> 0.65, 0.625 s, BOUNCE). No per-frame scripts.
----------------------------------------------------------------------
function W.Pulse(target, enable)
  if not target then return nil end
  local ag = target.TCUIPulse
  if not ag then
    ag = target:CreateAnimationGroup()
    ag:SetLooping("BOUNCE")
    local a = ag:CreateAnimation("Alpha")
    a:SetFromAlpha(0.40)
    a:SetToAlpha(0.65)
    a:SetDuration(0.625)
    a:SetOrder(1)
    target.TCUIPulse = ag
  end
  if enable == false then
    if ag:IsPlaying() then ag:Stop() end
  elseif not ag:IsPlaying() then
    ag:Play()
  end
  return ag
end

----------------------------------------------------------------------
-- 3.3 Button kinds (pure table) + alias resolution. W.Button itself is rebuilt in C65.
----------------------------------------------------------------------
W.BUTTON_KINDS = {
  primary = {
    tint = { 1, 1, 1 }, ring = false,   -- D24: no gold ring on any kind
    normalFont = "GameFontNormal", highlightFont = "GameFontHighlight", disabledFont = "GameFontDisable",
  },
  secondary = {
    tint = { 0.62, 0.50, 0.46 }, ring = false,
    normalFont = "GameFontNormal", highlightFont = "GameFontHighlight", disabledFont = "GameFontDisable",
  },
  destructive = {
    tint = { 1, 0.86, 0.82 }, ring = false,
    normalFont = "GameFontHighlight", highlightFont = "GameFontHighlight", disabledFont = "GameFontDisable",
  },
  icon = {
    tint = { 0.62, 0.50, 0.46 }, ring = false, square = true,
  },
}

local KIND_ALIASES = { normal = "secondary", danger = "destructive", ready = "primary" }

-- -> { kind = canonical, pulse = bool, def = BUTTON_KINDS entry }; unknown/nil -> secondary.
function W.ButtonStyle(kind)
  local k = KIND_ALIASES[kind] or kind
  if type(k) ~= "string" or not W.BUTTON_KINDS[k] then k = "secondary" end
  return { kind = k, pulse = (kind == "ready"), def = W.BUTTON_KINDS[k] }
end
