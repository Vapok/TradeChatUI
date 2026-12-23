-- UI/Options.lua: "TradeChatUI" Settings canvas page (TCUI-005 BR-1..4, UX §5.1, AD-01 R8).
-- Registered through Settings.RegisterCanvasLayoutCategory / RegisterAddOnCategory (never InterfaceOptions_AddCategory).
-- Every control applies live through DB.Set; widgets are built lazily on first show (DB is not initialised at file load).
-- Gate 1 rulings: NO minimap option, NO "Focus compose" keybind; launcher shows in cities, or while a whisper is unread.
local addonName, ns = ...

local W, DB = ns.W, ns.DB
local Options = {}
ns.Options = Options

local rows = {}   -- { refresh = fn } re-read from DB on show / settings change
local built = false

local function set(path, value) return DB.Set(path, value) end
local function G() return ns.G() end
local function fmtTime(sec) return ("%d:%02d"):format(math.floor(sec / 60), sec % 60) end

----------------------------------------------------------------------
-- Local widgets
----------------------------------------------------------------------
-- Horizontal slider with a value readout. get() -> value, apply(value) on user change.
local function makeSlider(parent, width, minV, maxV, step, fmt, get, apply)
  local s = CreateFrame("Slider", nil, parent, "BackdropTemplate")
  s:SetOrientation("HORIZONTAL")
  s:SetSize(width, 14)
  s:SetMinMaxValues(minV, maxV)
  s:SetValueStep(step)
  if s.SetObeyStepOnDrag then s:SetObeyStepOnDrag(true) end
  W.Paint(s, "bg0", "line")
  local thumb = s:CreateTexture(nil, "OVERLAY")
  thumb:SetColorTexture(W.C.gold[1], W.C.gold[2], W.C.gold[3], 1)
  thumb:SetSize(8, 16)
  s:SetThumbTexture(thumb)
  s.Value = W.Text(s, "body", "", "LEFT", "text")
  s.Value:SetPoint("LEFT", s, "RIGHT", 10, 0)
  s.refresh = function()
    s.updating = true
    local v = get()
    s:SetValue(v)
    s.Value:SetText(fmt(v))
    s.updating = false
  end
  s:SetScript("OnValueChanged", function(self, v)
    if self.updating then return end
    v = math.floor(v / step + 0.5) * step
    self.Value:SetText(fmt(v))
    apply(v)
  end)
  return s
end

local function makeCheck(parent, label, tip, get, apply)
  local cb = W.Checkbox(parent, label, function(checked) apply(checked) end)
  if tip then W.AttachTooltip(cb, label, tip) end
  cb.refresh = function() cb:SetChecked(get() and true or false) end
  return cb
end

----------------------------------------------------------------------
-- Layout helper: vertical stack of cards inside a scroll child
----------------------------------------------------------------------
local PAD, CARD_W = 12, 520

local function newCard(child, y, heading, height)
  local card = W.Card(child, heading)
  card:SetPoint("TOPLEFT", child, "TOPLEFT", PAD, -y)
  card:SetSize(CARD_W, height)
  return card
end

local function note(card, text, x, y, width)
  local fs = W.Text(card, "caption", text, "LEFT", "textMuted")
  fs:SetPoint("TOPLEFT", card, "TOPLEFT", x, -y)
  fs:SetWidth(width or (CARD_W - 2 * x))
  fs:SetWordWrap(true)
  return fs
end

local function place(card, widget, x, y)
  widget:SetPoint("TOPLEFT", card, "TOPLEFT", x, -y)
  rows[#rows + 1] = widget
  return widget
end

local function label(card, text, x, y)
  local fs = W.Text(card, "body", text, "LEFT", "text")
  fs:SetPoint("TOPLEFT", card, "TOPLEFT", x, -y)
  return fs
end

local function openKeyBindings()
  local S = rawget(_G, "Settings")
  local id = S and S.KEYBINDINGS_CATEGORY_ID
  if S and S.OpenToCategory and id then
    if pcall(S.OpenToCategory, id, rawget(_G, "BINDING_HEADER_TRADECHATUI")) then return end
    if pcall(S.OpenToCategory, id) then return end
  end
  local panel = rawget(_G, "SettingsPanel")
  if panel and panel.Open then pcall(panel.Open, panel) end
end

----------------------------------------------------------------------
-- Build
----------------------------------------------------------------------
local SNOOZE = { 15, 30, 60, 120 }
local RELEVANCE = {
  { "knownRecipes",     "Known recipes & enchants",      "Listings asking for a recipe or enchant you know." },
  { "classServices",    "Class services",                "Listings asking for a service your class can provide (portals, summons...)." },
  { "bagItems",         "Items in my bags",              "Listings asking for something you are carrying and can trade." },
  { "professionServices", "Profession requests",         "Requests for a profession you have (LF enchanter, LF blacksmith...)." },
  { "watchlist",        "Watchlist",                     "Sellers offering something on your Watchlist." },
  { "unlearnedRecipes", "Unlearned recipes",             "Sellers offering a recipe you have not learned." },
  { "professionMats",   "Profession materials",          "Sellers offering materials your professions use." },
  { "classItems",       "Class/level consumables",       "Sellers offering consumables for your class and level. Conservative: off by default." },
}

local function build(child)
  local y = 8

  -- Feed ------------------------------------------------------------
  local feed = newCard(child, y, "Feed", 214)
  label(feed, "Listing lifetime", 14, 38)
  place(feed, makeSlider(feed, 220, 1, 15, 1, function(v) return v .. " min" end,
    function() return G().ttl / 60 end,
    function(v) set("ttl", v * 60) end), 160, 40)
  W.AttachTooltip(rows[#rows], "Listing lifetime", "How long a listing stays after its last post.")

  label(feed, "Snooze sender", 14, 70)
  local snoozeBtns = {}
  for i, mins in ipairs(SNOOZE) do
    local b = W.Button(feed, mins .. " min", "normal", 64, 22)
    b:SetPoint("TOPLEFT", feed, "TOPLEFT", 160 + (i - 1) * 70, -66)
    b.mins = mins
    b:SetScript("OnClick", function() set("snoozeMinutes", mins); Options.Refresh() end)
    snoozeBtns[i] = b
  end
  rows[#rows + 1] = { refresh = function()
    for _, b in ipairs(snoozeBtns) do
      b.Label:SetTextColor(unpack(G().snoozeMinutes == b.mins and W.C.gold or W.C.text))
    end
  end }

  place(feed, makeCheck(feed, "Hide Trade lines in default chat windows",
    "Trade only. The feed still captures everything. Fully reversible.",
    function() return G().suppressNativeTrade end,
    function(v) set("suppressNativeTrade", v) end), 14, 102)

  label(feed, "Whisper template", 14, 130)
  local tpl = W.EditBox(feed, CARD_W - 28, 26)
  tpl:SetMaxLetters(200)
  tpl:SetPoint("TOPLEFT", feed, "TOPLEFT", 14, -150)
  local function commitTemplate(self)
    set("whisperTemplate", self:GetText())
    self:SetText(G().whisperTemplate)
  end
  tpl:SetScript("OnEnterPressed", function(self) commitTemplate(self); self:ClearFocus() end)
  tpl:HookScript("OnEditFocusLost", commitTemplate)
  W.AttachTooltip(tpl, "Whisper template", "Prefilled into the whisper box; never sent automatically.")
  rows[#rows + 1] = { refresh = function() if not tpl:HasFocus() then tpl:SetText(G().whisperTemplate) end end }
  note(feed, "Prefilled when you click Whisper. Never sent automatically.", 14, 182)
  y = y + 214 + 10

  -- Relevance -------------------------------------------------------
  local rel = newCard(child, y, "Relevance \226\128\148 what counts as a match", 52 + #RELEVANCE * 24 + 20)
  for i, r in ipairs(RELEVANCE) do
    local key = r[1]
    place(rel, makeCheck(rel, r[2], r[3],
      function() return G().relevance[key] end,
      function(v)
        set("relevance." .. key, v)
        if ns.Bus then ns.Bus:Fire("TCUI_PROFILE_CHANGED", "toggles") end   -- feed re-scores immediately
      end), 14, 36 + (i - 1) * 24)
  end
  note(rel, "The first four mark requests you can fill; the rest mark offers you may want. Matching rows are highlighted in every tab and kept by the Relevant filter.", 14, 36 + #RELEVANCE * 24 + 2)
  y = y + 52 + #RELEVANCE * 24 + 20 + 10

  -- Trade Chat tab --------------------------------------------------
  local tc = newCard(child, y, "Trade Chat tab", 130)
  label(tc, "Scrollback", 14, 38)
  place(tc, makeSlider(tc, 220, 100, 500, 25, function(v) return v .. " lines" end,
    function() return G().tradeChat.bufferSize end,
    function(v) set("tradeChat.bufferSize", v) end), 160, 40)
  W.AttachTooltip(rows[#rows], "Scrollback", "Lines kept in memory for the Trade Chat tab; not saved between sessions.")
  place(tc, makeCheck(tc, "Unread dot on the Trade Chat tab",
    "Shows a small dot on the tab when new Trade lines arrive while you are elsewhere.",
    function() return G().tradeChat.unreadDot end,
    function(v) set("tradeChat.unreadDot", v) end), 14, 68)
  note(tc, "Default view: Trade Only. Works even if Trade is hidden in chat windows.", 14, 96)
  y = y + 130 + 10

  -- Whispers --------------------------------------------------------
  local wh = newCard(child, y, "Whispers", 110)
  label(wh, "Clear threads after", 14, 38)
  place(wh, makeSlider(wh, 220, 5, 120, 1, function(v) return v .. " min" end,
    function() return G().whisperExpireMinutes end,
    function(v) set("whisperExpireMinutes", v) end), 160, 40)
  note(wh, "Outside a city, a thread closes after this long without a message. Kept in memory only.", 14, 70)
  y = y + 110 + 10

  -- Chat launcher button -------------------------------------------
  local ln = newCard(child, y, "Chat launcher button", 120)
  place(ln, makeCheck(ln, "Show unseen-match badge / READY glow",
    "Shows a count of unseen matches and a gold glow when an ad is READY.",
    function() return G().launcher.showBadge end,
    function(v) set("launcher.showBadge", v) end), 14, 38)
  place(ln, makeCheck(ln, "Play sound on new match or Ad READY",
    "Rate-limited; off by default.",
    function() return G().launcher.playSound end,
    function(v) set("launcher.playSound", v) end), 14, 62)
  note(ln, "Shows in cities, and anywhere while a whisper is unread. /tcui and the keybind work anywhere.", 14, 90)
  y = y + 120 + 10

  -- Advertiser defaults --------------------------------------------
  local ad = newCard(child, y, "Advertiser defaults", 170)
  label(ad, "Default repeat interval", 14, 38)
  place(ad, makeSlider(ad, 200, 60, 600, 15, fmtTime,
    function() return G().adDefaults.interval end,
    function(v) set("adDefaults.interval", v) end), 190, 40)
  W.AttachTooltip(rows[#rows], "Default repeat interval", "Interval below 1:00 is not allowed.")
  local waitCb = place(ad, makeCheck(ad, "Wait for",
    "Wait for this many Trade lines from others after your last post before the ad is READY again.",
    function() return G().adDefaults.spacingEnabled end,
    function(v) set("adDefaults.spacingEnabled", v) end), 14, 70)
  local lines = W.EditBox(ad, 40, 22)
  lines:SetNumeric(true)
  lines:SetMaxLetters(2)
  lines:SetPoint("TOPLEFT", ad, "TOPLEFT", 110, -67)
  local function commitLines(self)
    set("adDefaults.spacingLines", tonumber(self:GetText()))
    self:SetText(tostring(G().adDefaults.spacingLines))
  end
  lines:SetScript("OnEnterPressed", function(self) commitLines(self); self:ClearFocus() end)
  lines:HookScript("OnEditFocusLost", commitLines)
  local linesLbl = W.Text(ad, "body", "Trade lines (1-10)", "LEFT", "text")
  linesLbl:SetPoint("LEFT", lines, "RIGHT", 8, 0)
  rows[#rows + 1] = { refresh = function() if not lines:HasFocus() then lines:SetText(tostring(G().adDefaults.spacingLines)) end end }
  note(ad, "Key bindings: Toggle TradeChatUI and Post Ad.", 14, 106)
  local kb = W.Button(ad, "Open Key Bindings", "normal", 150, 24)
  kb:SetPoint("TOPLEFT", ad, "TOPLEFT", 14, -130)
  kb:SetScript("OnClick", openKeyBindings)
  y = y + 170 + 10

  -- Footer ----------------------------------------------------------
  local reset = W.Button(child, "Reset to Defaults", "danger", 150, 26)
  reset:SetPoint("TOPLEFT", child, "TOPLEFT", PAD, -y)
  local armed
  reset:SetScript("OnClick", function(self)
    if not armed then
      armed = true
      self:SetText("Click again to confirm")
      if C_Timer and C_Timer.After then
        C_Timer.After(4, function() armed = nil; self:SetText("Reset to Defaults") end)
      end
      return
    end
    armed = nil
    self:SetText("Reset to Defaults")
    DB.Reset()
    Options.Refresh()
  end)
  local foot = W.Text(child, "caption", "Changes apply live; saved to TradeChatUIDB.", "LEFT", "textMuted")
  foot:SetPoint("LEFT", reset, "RIGHT", 12, 0)
  y = y + 26 + 16
  return y
end

function Options.Refresh()
  if not built then return end
  for _, r in ipairs(rows) do
    local fn = r.refresh
    if fn then fn() end
  end
end

----------------------------------------------------------------------
-- Settings registration
----------------------------------------------------------------------
local function createPanel()
  local panel = CreateFrame("Frame", nil, UIParent)
  panel.name = "TradeChatUI"
  local scroll = CreateFrame("ScrollFrame", nil, panel, "UIPanelScrollFrameTemplate")
  scroll:SetPoint("TOPLEFT", panel, "TOPLEFT", 4, -8)
  scroll:SetPoint("BOTTOMRIGHT", panel, "BOTTOMRIGHT", -28, 8)
  local child = CreateFrame("Frame", nil, scroll)
  child:SetSize(CARD_W + 2 * PAD, 10)
  scroll:SetScrollChild(child)
  panel:SetScript("OnShow", function()
    if not built then
      local h = build(child)
      child:SetHeight(h)
      built = true
    end
    Options.Refresh()
  end)
  return panel
end

local S = rawget(_G, "Settings")
if S and S.RegisterCanvasLayoutCategory and S.RegisterAddOnCategory and CreateFrame and W then
  local ok, category = pcall(function()
    local panel = createPanel()
    local cat = S.RegisterCanvasLayoutCategory(panel, "TradeChatUI")
    S.RegisterAddOnCategory(cat)
    return cat
  end)
  if ok and category then
    ns.OptionsCategory = category
    ns.OptionsCategoryID = category.GetID and category:GetID() or category.ID
  end
end

if ns.Bus then
  ns.Bus:Register("TCUI_SETTINGS_CHANGED", Options, function() Options.Refresh() end)
end
