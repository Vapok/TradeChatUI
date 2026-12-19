-- UI/AdvertisePage.lua: "Advertise" tab (AD-01 §7.2/§8, UX §3, TCUI-004 C21).
-- Left card "1 Build your ad" (source picker + per-character template CRUD), right card "2 Compose & post"
-- (template dropdown, edit box, live preview, N / 255 counter, repeat slider, spacing guardrail, one status well),
-- bottom action bar (Start/Stop campaign, status, keybind hint, Post Ad).
-- HARD RULES: the ONLY send is Advertiser.PostNow() called synchronously from the Post Ad OnClick (BR-8).
-- SC-6 (price/tip suffix box) is CUT; SC-1 (floating "Ad Ready" pill) is deferred to v0.2. Neither exists here.
local addonName, ns = ...

local W = ns.W
local C = W.C
local MW = ns.MainWindow
local Util, Channel, Advertiser = ns.Util, ns.Channel, ns.Advertiser

local AdvertisePage = {}
ns.AdvertisePage = AdvertisePage

local MAX_VISIBLE = 255
local SOURCE_ROWS, SOURCE_ROW_H = 4, 34
local TEMPLATE_ROWS, TEMPLATE_ROW_H = 3, 29
local SOURCE_TOP = 68               -- first source row y (sub-tabs 34..62 + 6)
local TIP_SUFFIX = " \226\128\148 tip appreciated"
local EMDASH = "\226\128\148"
local SOURCES = {
  { key = "BAGS", label = "Bag Items" },
  { key = "RECIPES", label = "Recipes" },
  { key = "SERVICES", label = "Services" },
  { key = "TEMPLATES", label = "Templates" },
}
local HYPERLINK_KINDS = { item = true, spell = true, enchant = true, quest = true, talent = true, achievement = true, currency = true }

local page
local editBox
local suppressText = false
local sourceKey, sourceOffset = "BAGS", 0
local lastFail

----------------------------------------------------------------------
-- Pure helpers (unit-testable)
----------------------------------------------------------------------
function AdvertisePage.CounterToken(n)
  local TC = ns.TradeChatPage
  if TC and TC.CounterToken then return TC.CounterToken(n) end
  if n > MAX_VISIBLE then return "negative" end
  if n > 200 then return "warning" end
  return "positive"
end

function AdvertisePage.FormatClock(sec)
  sec = math.max(0, math.ceil(tonumber(sec) or 0))
  return string.format("%d:%02d", math.floor(sec / 60), sec % 60)
end

-- Post Ad button model from an FSM state + info. Returns { text, enabled, look ("ready"|"idle"|"posted"|"blocked"), progress }.
function AdvertisePage.ButtonModel(stateName, info, interval)
  info = info or {}
  if stateName == "READY" then
    return { text = "READY \226\128\148 Click to Post", enabled = true, look = "ready" }
  elseif stateName == "COOLING" then
    local rem = info.remaining or 0
    local frac = (interval and interval > 0) and (1 - rem / interval) or 0
    return { text = "Cooling Down " .. AdvertisePage.FormatClock(rem), enabled = false, look = "idle",
      progress = math.max(0, math.min(1, frac)) }
  elseif stateName == "BLOCKED" then
    return { text = "Blocked \226\128\148 " .. Advertiser.ReasonText(info.reason), enabled = false, look = "blocked" }
  elseif stateName == "POSTED" then
    return { text = "POSTED " .. W.InlineGlyph("check", 14, "positive"), enabled = false, look = "posted" }
  elseif stateName == "POSTING" then
    return { text = "Posting...", enabled = false, look = "idle" }
  elseif stateName == "FAILED" then
    return { text = "Failed", enabled = false, look = "blocked" }
  end
  return { text = "Stopped", enabled = false, look = "idle" }
end

----------------------------------------------------------------------
-- Source data (read-only views of the profile cache)
----------------------------------------------------------------------
local function itemLink(id)
  local getInfo = (C_Item and C_Item.GetItemInfo) or rawget(_G, "GetItemInfo")
  if getInfo then
    local ok, name, link = pcall(getInfo, id)
    if ok and type(link) == "string" and link ~= "" then return link, name end
  end
  return "|Hitem:" .. id .. "|h[Item " .. id .. "]|h", "Item " .. id
end

local function itemIcon(id)
  local f = (C_Item and C_Item.GetItemIconByID) or rawget(_G, "GetItemIcon")
  if f then
    local ok, icon = pcall(f, id)
    if ok then return icon end
  end
end

local function sourceRows(key)
  local rows = {}
  local cd = ns.C()
  if key == "BAGS" then
    for id, n in pairs(cd.bags or {}) do
      local link, name = itemLink(id)
      rows[#rows + 1] = { name = name, link = link, count = n, icon = itemIcon(id), insert = link }
    end
    table.sort(rows, function(a, b) return tostring(a.name) < tostring(b.name) end)
  elseif key == "RECIPES" then
    local profs = {}
    for _, p in pairs(cd.professions or {}) do profs[#profs + 1] = p end
    table.sort(profs, function(a, b) return tostring(a.name) < tostring(b.name) end)
    for _, p in ipairs(profs) do
      if p.name then
        rows[#rows + 1] = { name = "Crafting " .. p.name .. " " .. EMDASH .. " pst", header = true,
          insert = "Crafting " .. p.name .. " " .. EMDASH .. " pst" }
      end
      local sub = {}
      for rid, name in pairs(p.known or {}) do
        sub[#sub + 1] = { name = name, insert = "|cffffd000|Henchant:" .. rid .. "|h[" .. name .. "]|h|r" }
      end
      table.sort(sub, function(a, b) return a.name < b.name end)
      for _, r in ipairs(sub) do rows[#rows + 1] = r end
    end
  elseif key == "SERVICES" then
    local list = ns.ClassServices and ns.ClassServices.ForClass(cd.class) or {}
    for _, svc in ipairs(list) do
      rows[#rows + 1] = { name = svc.label,
        insert = svc.skill and (svc.label .. " (%sl%)" .. TIP_SUFFIX) or (svc.label .. TIP_SUFFIX) }
    end
  elseif key == "TEMPLATES" then
    for _, t in ipairs(Advertiser.Templates.List()) do
      rows[#rows + 1] = { name = t.name, template = t.id }
    end
  end
  return rows
end

local function insertIntoBox(text)
  if not (editBox and text) then return end
  editBox:SetFocus()
  editBox:Insert(text)
end

----------------------------------------------------------------------
-- Live refresh helpers
----------------------------------------------------------------------
function AdvertisePage.SkillHintText(lockRank)
  local ex = type(lockRank) == "number" and (" (Lockpicking -> " .. lockRank .. ")") or ""
  return "%sl% or %skill_level% = your live skill in the profession named in this ad" .. ex .. "."
end

local function boxText() return editBox and editBox:GetText() or "" end

-- The one expansion seam for the page: exactly what Advertiser.buildCtx will send (AD-02 §10.2).
local function expandedBox()
  return Advertiser.ExpandVariables(boxText(), Advertiser.LiveSkills())
end

local function previewText()
  local text = Util.Trim((expandedBox()))
  local _, chanName = nil, nil
  local idx, name = Channel.Cached()
  chanName = name or "Trade"
  local player = (ns.Names.CharKey():gsub("%-[^%-]*$", ""))   -- "First Last" (realm stripped)
  if player == "" or player == "Unknown" then player = "You" end
  local class = ns.C().class
  local tbl = rawget(_G, "RAID_CLASS_COLORS")
  local col = tbl and class and tbl[class]
  local nameHex = (type(col) == "table" and type(col.r) == "number")
    and string.format("%02x%02x%02x", col.r * 255 + 0.5, col.g * 255 + 0.5, col.b * 255 + 0.5) or W.HEX.textMuted
  local head = "[" .. tostring(idx or 2) .. ". " .. tostring(chanName) .. "] |Hplayer:" .. player .. "|h|cff" .. nameHex
    .. "[" .. player .. "]|r|h: "
  return head .. (text ~= "" and text or W.Colorize("textDisabled", "(your ad appears here)"))
end

local function refreshPreview(p)
  p.Preview:Clear()
  local ci = rawget(_G, "ChatTypeInfo")
  local info = ci and (ci.CHANNEL or ci["CHANNEL" .. tostring(select(1, Channel.Cached()) or "")])
  local r, g, b = C.tradeChat[1], C.tradeChat[2], C.tradeChat[3]
  if type(info) == "table" and type(info.r) == "number" then r, g, b = info.r, info.g, info.b end
  p.Preview:AddMessage(previewText(), r, g, b)
end

local function refreshCounter(p)
  local n = Util.VisibleLen((expandedBox()))
  p.Counter:SetText(n .. " / " .. MAX_VISIBLE)
  local token = AdvertisePage.CounterToken(n)
  W.SetColor(p.Counter, token)
  local c = C[token]
  p.BarFill:SetColorTexture(c[1], c[2], c[3], 1)
  p.BarFill:SetWidth(math.max(1, p.Bar:GetWidth() * math.min(n, MAX_VISIBLE) / MAX_VISIBLE))
  if n > MAX_VISIBLE then
    p.OverNote:SetText("Ad is " .. (n - MAX_VISIBLE) .. " characters too long")
    p.OverNote:Show()
    W.Paint(p.PreviewBox, "bg0", "negative")
  else
    p.OverNote:Hide()
    W.Paint(p.PreviewBox, "bg0", "line")
  end
end

local function statusContext()
  local info = Advertiser.Info()
  local st = ns.Capture and (ns.Capture.Stats and ns.Capture.Stats() or ns.Capture.stats)
  local d = ns.G().adDefaults or {}
  local now = ns.Clock()
  local _, xinfo = expandedBox()
  return {
    unresolved = xinfo.unresolved,
    state = info.state, reason = info.reason, remaining = info.remaining,
    lastOwnAge = info.lastOwnPostAt and (now - info.lastOwnPostAt) or nil,
    floor = Advertiser.FLOOR_SECONDS,
    spacingEnabled = d.spacingEnabled and true or false, spacingLines = d.spacingLines or 3,
    tradeSince = st and st.tradeSinceLastOwnPost or 0,
  }
end

-- One status well (F11): tone + single line from the pure Advertiser.StatusLine; guard logic is untouched.
local function refreshStatus(p)
  local c = statusContext()
  local tone, text, key = Advertiser.StatusLine(c.state, c)
  if p.StatusWell then
    local glyph = (key == "OK") and (W.InlineGlyph("check", 14, "positive") .. " ") or ""
    p.StatusText:SetText(glyph .. text)
    W.SetColor(p.StatusText, tone)
  end
  if p.Spacing then
    if c.spacingEnabled then
      local seen, need = c.tradeSince, c.spacingLines
      p.SpacingStatus:SetText(seen >= need and "met" or (seen .. " of " .. need .. " seen"))
      W.SetColor(p.SpacingStatus, seen >= need and "positive" or "warning")
    else
      p.SpacingStatus:SetText("")
    end
  end
end

local function keybindText()
  local f = rawget(_G, "GetBindingKey")
  local key = f and f("TCUI_POST_AD")
  return key and ("Post Ad keybind: [" .. key .. "]") or "Post Ad keybind: not set"
end

local function refreshActionBar(p)
  local info = Advertiser.Info()
  local running = Advertiser.IsRunning()
  p.StartStop:SetText(running and "Stop campaign" or "Start campaign")
  local interval = ns.G().adDefaults and ns.G().adDefaults.interval or Advertiser.INTERVAL_DEFAULT
  local m = AdvertisePage.ButtonModel(info.state, info, interval)
  -- status text
  local status
  if not running then status = "Campaign stopped"
  elseif info.state == "READY" then status = "Campaign running " .. EMDASH .. " READY now"
  elseif info.state == "COOLING" or info.state == "POSTED" then
    status = "Campaign running " .. EMDASH .. " next ad in " .. AdvertisePage.FormatClock(info.remaining or 0)
  elseif info.state == "BLOCKED" then status = "Campaign running " .. EMDASH .. " blocked"
  else status = "Campaign running" end
  p.Status:SetText(status)
  p.KeyHint:SetText(keybindText())
  -- post button
  local b = p.PostAd
  b:SetText(m.text)
  if m.enabled then b:Enable() else b:Disable() end
  if m.look == "posted" then
    W.Paint(b, "bg1", "positive"); W.SetColor(b.Label, "positive")
  elseif m.look == "blocked" then
    W.Paint(b, "bg1", "negative"); W.SetColor(b.Label, "negative")
  end
  p.Halo:SetShown(m.look == "ready")
  p.PostAd.pulsing = m.look == "ready"
  if m.progress then
    p.Sliver:SetWidth(math.max(1, (b:GetWidth() - 2) * m.progress))
    p.Sliver:Show()
  else
    p.Sliver:Hide()
  end
  -- failure line (no retry loop; the player decides)
  if lastFail and (info.state == "READY" or info.state == "BLOCKED" or info.state == "FAILED") then
    p.Fail:SetText("Post failed: " .. Advertiser.ReasonText(lastFail) .. ". Click Post Ad to try again.")
    p.Fail:Show()
  else
    p.Fail:Hide()
  end
end

local function refreshTemplateWidgets(p)
  local active = Advertiser.Templates.Active()
  p.DropText:SetText(active and active.name or "No template")
  local rows = Advertiser.Templates.List()
  local activeId = Advertiser.Templates.ActiveId()
  local tpl = p.tplRows or TEMPLATE_ROWS
  for i = 1, TEMPLATE_ROWS do
    local row = p.TemplateRows[i]
    local t = (i <= tpl) and rows[i] or nil
    if t then
      row.id = t.id
      row.Name:SetText(t.name)
      local sel = t.id == activeId
      W.Paint(row, sel and "bg3" or "bg1", sel and "trim" or "rule")
      row.Editing:SetShown(sel)
      row:Show()
    else
      row.id = nil
      row:Hide()
    end
  end
  if #rows > tpl then
    p.TemplateMore:SetText(tpl == 0 and (#rows .. " templates (use the dropdown)")
      or ("+" .. (#rows - tpl) .. " more (use the dropdown)"))
  else
    p.TemplateMore:SetText("")
  end
  if #rows == 0 then p.TemplateEmpty:Show() else p.TemplateEmpty:Hide() end
end

local function refreshSource(p)
  local rows = sourceRows(sourceKey)
  local nrows = p.srcRows or SOURCE_ROWS
  local maxOffset = math.max(0, #rows - nrows)
  if sourceOffset > maxOffset then sourceOffset = maxOffset end
  for i = 1, SOURCE_ROWS do
    local row = p.SourceRowFrames[i]
    local d = (i <= nrows) and rows[sourceOffset + i] or nil
    row.data = d
    if d then
      row.Name:SetText(d.name or "")
      row.Count:SetText(d.count and ("x" .. d.count) or "")
      if d.icon then row.Icon:SetTexture(d.icon); row.Icon:Show() else row.Icon:Hide() end
      row.Add:SetText(d.template and "Load" or "+ Add")
      row:Show()
    else
      row:Hide()
    end
  end
  p.SourceEmpty:SetShown(#rows == 0)
  if #rows == 0 then
    local msg = {
      BAGS = "No tradeable items in your bags.",
      RECIPES = "Open a profession window once to learn your recipes.",
      SERVICES = "No class services for your class.",
      TEMPLATES = "No templates yet. Click New below.",
    }
    p.SourceEmpty:SetText(msg[sourceKey] or "")
  end
  for key, b in pairs(p.SourceButtons) do b:SetActive(key == sourceKey) end
end

local function refreshAll(p)
  if not p then return end
  refreshTemplateWidgets(p)
  refreshSource(p)
  refreshPreview(p)
  refreshCounter(p)
  refreshStatus(p)
  refreshActionBar(p)
end

local function loadActiveIntoBox()
  if not editBox then return end
  suppressText = true
  editBox:SetText(Advertiser.GetText())
  suppressText = false
end

----------------------------------------------------------------------
-- Name prompt (New / Rename / Save as)
----------------------------------------------------------------------
local function buildPrompt(p)
  local f = W.Card(p, "")
  f:SetSize(320, 104)
  f:SetPoint("CENTER", p.BuildCard, "CENTER", 0, 0)
  f:SetFrameLevel(p:GetFrameLevel() + 30)
  f:EnableMouse(true)
  f:Hide()
  f.Heading:SetText("Template name")
  f.Box = W.EditBox(f, 290, 26, "Name")
  f.Box:SetPoint("TOPLEFT", f, "TOPLEFT", 14, -38)
  f.Box:SetMaxLetters(40)
  f.Ok = W.Button(f, "OK", "primary", 80, 24)
  f.Ok:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -14, 10)
  f.Cancel = W.Button(f, "Cancel", "normal", 80, 24)
  f.Cancel:SetPoint("RIGHT", f.Ok, "LEFT", -8, 0)
  local function confirm()
    local name = f.Box:GetText()
    local T = Advertiser.Templates
    if f.mode == "NEW" then
      T.New(name, "")
      loadActiveIntoBox()
    elseif f.mode == "SAVEAS" then
      T.New(name, boxText())
      loadActiveIntoBox()
    elseif f.mode == "RENAME" then
      local id = T.ActiveId()
      if id then T.Rename(id, name) end
    end
    f:Hide()
    refreshAll(page)
  end
  f.Ok:SetScript("OnClick", confirm)
  f.Cancel:SetScript("OnClick", function() f:Hide() end)
  f.Box:SetScript("OnEnterPressed", confirm)
  f.Box:SetScript("OnEscapePressed", function() f:Hide() end)
  p.Prompt = f
end

local function openPrompt(p, mode, preset)
  p.Prompt.mode = mode
  p.Prompt.Box:SetText(preset or "")
  p.Prompt:Show()
  p.Prompt.Box:SetFocus()
end

----------------------------------------------------------------------
-- Build
----------------------------------------------------------------------
local function sourceRow(parent)
  local row = W.NewFrame(parent, "Button")
  row:SetHeight(SOURCE_ROW_H - 2)
  W.Paint(row, "bg1", "rule")
  row.Icon = row:CreateTexture(nil, "ARTWORK")
  row.Icon:SetSize(24, 24)
  row.Icon:SetPoint("LEFT", row, "LEFT", 4, 0)
  row.Add = W.Button(row, "+ Add", "normal", 54, 24)
  row.Add:SetPoint("RIGHT", row, "RIGHT", -4, 0)
  row.Count = W.Text(row, "caption", "", "RIGHT", "textMuted")
  row.Count:SetPoint("RIGHT", row.Add, "LEFT", -6, 0)
  row.Name = W.Text(row, "body", "", "LEFT")
  row.Name:SetPoint("LEFT", row.Icon, "RIGHT", 6, 0)
  row.Name:SetPoint("RIGHT", row.Count, "LEFT", -4, 0)
  row.Name:SetWordWrap(false)
  local function act(self)
    local d = (self.data or self:GetParent().data)
    if not d then return end
    if d.template then
      Advertiser.Templates.SetActive(d.template)
      loadActiveIntoBox()
      refreshAll(page)
    elseif d.insert then
      insertIntoBox(d.insert)
    end
  end
  row.Add:SetScript("OnClick", act)
  row:SetScript("OnClick", act)
  row:SetScript("OnEnter", function(self)
    local d = self.data
    if d and d.link and GameTooltip then
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
      if not pcall(GameTooltip.SetHyperlink, GameTooltip, (d.link:match("|H(.-)|h"))) then GameTooltip:Hide() end
    end
  end)
  row:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
  return row
end

local function buildBuildCard(p)
  local card = W.Card(p, "1  Build your ad")
  card:SetWidth(400)
  card:SetPoint("TOPLEFT", p, "TOPLEFT", 0, 0)
  card:SetPoint("BOTTOMLEFT", p.ActionBar, "TOPLEFT", 0, 8)
  card.Hint = W.Text(card, "caption", "click + Add to insert a link", "RIGHT", "textMuted")
  card.Hint:SetPoint("TOPRIGHT", card, "TOPRIGHT", -12, -11)
  p.BuildCard = card

  p.SourceButtons = {}
  local prev
  for _, def in ipairs(SOURCES) do
    local b = W.Tab(card, "sub", def.label)
    if prev then b:SetPoint("LEFT", prev, "RIGHT", 4, 0) else b:SetPoint("TOPLEFT", card, "TOPLEFT", 12, -34) end
    b:SetScript("OnClick", function()
      sourceKey, sourceOffset = def.key, 0
      refreshSource(p)
    end)
    p.SourceButtons[def.key] = b
    prev = b
  end

  p.SourceRowFrames = {}
  for i = 1, SOURCE_ROWS do
    local row = sourceRow(card)
    row:SetPoint("TOPLEFT", card, "TOPLEFT", 12, -SOURCE_TOP - (i - 1) * SOURCE_ROW_H)
    row:SetPoint("RIGHT", card, "RIGHT", -12, 0)
    p.SourceRowFrames[i] = row
  end
  p.SourceEmpty = W.Text(card, "caption", "", "CENTER", "textMuted")
  p.SourceEmpty:SetPoint("TOPLEFT", card, "TOPLEFT", 12, -(SOURCE_TOP + 24))
  p.SourceEmpty:SetPoint("RIGHT", card, "RIGHT", -12, 0)
  card:EnableMouseWheel(true)
  card:SetScript("OnMouseWheel", function(_, delta)
    sourceOffset = math.max(0, sourceOffset - delta)
    refreshSource(p)
  end)

  local tHead = W.Text(card, "label", "Saved templates (this character)", "LEFT", "textMuted")
  tHead:SetPoint("TOPLEFT", card, "TOPLEFT", 12, -SOURCE_TOP - SOURCE_ROWS * SOURCE_ROW_H - 4)
  p.TemplateHead = tHead
  p.TemplateRows = {}
  for i = 1, TEMPLATE_ROWS do
    local row = W.NewFrame(card, "Button")
    row:SetHeight(28)
    row:SetPoint("TOPLEFT", tHead, "BOTTOMLEFT", 0, -4 - (i - 1) * TEMPLATE_ROW_H)
    row:SetPoint("RIGHT", card, "RIGHT", -12, 0)
    row.Name = W.Text(row, "body", "", "LEFT")
    row.Name:SetPoint("LEFT", row, "LEFT", 8, 0)
    row.Name:SetPoint("RIGHT", row, "RIGHT", -60, 0)
    row.Name:SetWordWrap(false)
    row.Editing = W.Text(row, "caption", "editing", "RIGHT", "gold")
    row.Editing:SetPoint("RIGHT", row, "RIGHT", -8, 0)
    row:SetScript("OnClick", function(self)
      if self.id then
        Advertiser.Templates.SetActive(self.id)
        loadActiveIntoBox()
        refreshAll(p)
      end
    end)
    p.TemplateRows[i] = row
  end
  p.TemplateEmpty = W.Text(card, "caption", "No templates yet.", "LEFT", "textMuted")
  p.TemplateEmpty:SetPoint("TOPLEFT", tHead, "BOTTOMLEFT", 4, -8)
  p.TemplateMore = W.Text(card, "caption", "", "LEFT", "textMuted")
  p.TemplateMore:SetPoint("TOPLEFT", tHead, "BOTTOMLEFT", 4, -4 - TEMPLATE_ROWS * TEMPLATE_ROW_H)

  -- CRUD buttons (two rows pinned to the bottom)
  p.SaveAs = W.Button(card, "Save current text as template", "normal", 376, 28)
  p.SaveAs:SetPoint("BOTTOMLEFT", card, "BOTTOMLEFT", 12, 10)
  p.New = W.Button(card, "New", "normal", 100, 24)
  p.New:SetPoint("BOTTOMLEFT", p.SaveAs, "TOPLEFT", 0, 4)
  p.Rename = W.Button(card, "Rename", "normal", 100, 24)
  p.Rename:SetPoint("LEFT", p.New, "RIGHT", 6, 0)
  p.Delete = W.Button(card, "Delete", "danger", 100, 24)
  p.Delete:SetPoint("LEFT", p.Rename, "RIGHT", 6, 0)

  p.New:SetScript("OnClick", function() openPrompt(p, "NEW", "") end)
  p.Rename:SetScript("OnClick", function()
    local t = Advertiser.Templates.Active()
    if t then openPrompt(p, "RENAME", t.name) end
  end)
  p.SaveAs:SetScript("OnClick", function()
    openPrompt(p, "SAVEAS", "Template " .. ((ns.C().nextTemplateId) or 1))
  end)
  local deleteToken = 0
  p.Delete:SetScript("OnClick", function()
    local id = Advertiser.Templates.ActiveId()
    if not id then return end
    if p.Delete.confirming then
      p.Delete.confirming = false
      p.Delete:SetText("Delete")
      Advertiser.Templates.Delete(id)
      loadActiveIntoBox()
      refreshAll(p)
    else
      p.Delete.confirming = true
      p.Delete:SetText("Confirm?")
      deleteToken = deleteToken + 1
      local token = deleteToken
      if C_Timer and C_Timer.After then
        C_Timer.After(4, function()
          if token == deleteToken and p.Delete.confirming then p.Delete.confirming = false; p.Delete:SetText("Delete") end
        end)
      end
    end
  end)
  W.AttachTooltip(p.Delete, "Delete template", "Click twice to confirm. Deletes the template you are editing.")

  -- Adaptive rows (F15): fit source/template rows to the card height so the CRUD block never collides or clips.
  local function relayoutBuild()
    local h = card:GetHeight() or 0
    if h <= 0 then return end
    local avail = h - SOURCE_TOP - (10 + 28 + 4 + 24 + 8)
    local src = math.max(1, math.min(SOURCE_ROWS, math.floor(avail * 0.55 / SOURCE_ROW_H)))
    local tpl = math.max(0, math.min(TEMPLATE_ROWS, math.floor((avail - src * SOURCE_ROW_H - 22) / TEMPLATE_ROW_H)))
    if src == p.srcRows and tpl == p.tplRows then return end
    p.srcRows, p.tplRows = src, tpl
    tHead:ClearAllPoints()
    tHead:SetPoint("TOPLEFT", card, "TOPLEFT", 12, -SOURCE_TOP - src * SOURCE_ROW_H - 4)
    p.TemplateMore:ClearAllPoints()
    p.TemplateMore:SetPoint("TOPLEFT", tHead, "BOTTOMLEFT", 4, -4 - tpl * TEMPLATE_ROW_H)
    refreshSource(p)
    refreshTemplateWidgets(p)
  end
  card:HookScript("OnSizeChanged", relayoutBuild)
  p.RelayoutBuild = relayoutBuild
end

local function openTemplateMenu(p)
  local list = Advertiser.Templates.List()
  if #list == 0 then return end
  local menu = rawget(_G, "MenuUtil")
  if menu and menu.CreateContextMenu then
    local ok = pcall(menu.CreateContextMenu, p.Dropdown, function(_, root)
      for _, t in ipairs(list) do
        root:CreateRadio(t.name, function() return Advertiser.Templates.ActiveId() == t.id end, function()
          Advertiser.Templates.SetActive(t.id)
          loadActiveIntoBox()
          refreshAll(p)
        end)
      end
    end)
    if ok then return end
  end
  -- fallback: cycle to the next template
  local cur = Advertiser.Templates.ActiveId()
  local nextT = list[1]
  for i, t in ipairs(list) do if t.id == cur then nextT = list[(i % #list) + 1] end end
  Advertiser.Templates.SetActive(nextT.id)
  loadActiveIntoBox()
  refreshAll(p)
end

local function buildSlider(p, card)
  local label = W.Text(card, "label", "Repeat every", "LEFT", "textMuted")
  label:SetPoint("TOPLEFT", p.Bar, "BOTTOMLEFT", 0, -14)
  local s = CreateFrame("Slider", nil, card, "BackdropTemplate")
  s:SetOrientation("HORIZONTAL")
  s:SetSize(300, 14)
  s:SetPoint("LEFT", label, "RIGHT", 12, 0)
  s:SetMinMaxValues(Advertiser.INTERVAL_MIN, Advertiser.INTERVAL_MAX)
  s:SetValueStep(15)
  if s.SetObeyStepOnDrag then s:SetObeyStepOnDrag(true) end
  W.Paint(s, "bg0", "line")
  s:SetThumbTexture("Interface\\Buttons\\WHITE8X8")
  local thumb = s:GetThumbTexture()
  if thumb then thumb:SetSize(10, 18); thumb:SetVertexColor(C.gold[1], C.gold[2], C.gold[3], 1) end
  p.Slider = s
  p.SliderValue = W.Text(card, "body", "3:00", "LEFT", "gold")
  p.SliderValue:SetPoint("LEFT", s, "RIGHT", 10, 0)
  s:SetScript("OnValueChanged", function(self, v)
    local val = Advertiser.ClampInterval(v)
    p.SliderValue:SetText(AdvertisePage.FormatClock(val))
    if p.sliderSync then return end
    ns.DB.Set("adDefaults.interval", val)
  end)
  W.AttachTooltip(s, "Repeat interval", "1:00 to 10:00. The first post after Start is ready immediately; later posts wait this long.")
end

local function buildComposeCard(p)
  local card = W.Card(p, "2  Compose & post")
  card:SetPoint("TOPLEFT", p.BuildCard, "TOPRIGHT", 12, 0)
  card:SetPoint("BOTTOMRIGHT", p.ActionBar, "TOPRIGHT", 0, 8)
  card.Right = W.Text(card, "caption", "", "RIGHT", "textMuted")
  card.Right:SetPoint("TOPRIGHT", card, "TOPRIGHT", -12, -11)
  p.ComposeCard = card
  p.RightText = card.Right

  -- template dropdown + Save
  p.Dropdown = W.NewFrame(card, "Button")
  p.Dropdown:SetSize(330, 26)
  p.Dropdown:SetPoint("TOPLEFT", card, "TOPLEFT", 12, -34)
  W.Paint(p.Dropdown, "bg2", "line")
  p.DropText = W.Text(p.Dropdown, "body", "No template", "LEFT")
  p.DropText:SetPoint("LEFT", p.Dropdown, "LEFT", 8, 0)
  p.DropText:SetPoint("RIGHT", p.Dropdown, "RIGHT", -20, 0)
  p.DropText:SetWordWrap(false)
  local arrow = W.Text(p.Dropdown, "caption", "v", "RIGHT", "textMuted")
  arrow:SetPoint("RIGHT", p.Dropdown, "RIGHT", -8, 0)
  p.Dropdown:SetScript("OnClick", function() openTemplateMenu(p) end)
  W.AttachTooltip(p.Dropdown, "Template", "Pick the saved template you are editing.")
  p.Save = W.Button(card, "Save", "primary", 70, 26)
  p.Save:SetPoint("LEFT", p.Dropdown, "RIGHT", 8, 0)
  p.SavedNote = W.Text(card, "caption", "", "LEFT", "positive")
  p.SavedNote:SetPoint("LEFT", p.Save, "RIGHT", 8, 0)

  -- message edit box (multi-line; any tip or price is typed here: no separate suffix box, SC-6)
  local holder = W.NewFrame(card)
  W.Paint(holder, "bg0", "line")
  holder:SetHeight(70)
  holder:SetPoint("TOPLEFT", p.Dropdown, "BOTTOMLEFT", 0, -8)
  holder:SetPoint("RIGHT", card, "RIGHT", -12, 0)
  local box = CreateFrame("EditBox", nil, holder)
  box:SetMultiLine(true)
  box:SetAutoFocus(false)
  box:SetPoint("TOPLEFT", holder, "TOPLEFT", 8, -6)
  box:SetPoint("BOTTOMRIGHT", holder, "BOTTOMRIGHT", -8, 6)
  local fo = _G[W.FONT.body]
  if fo then box:SetFontObject(fo) end
  if box.SetMaxBytes then box:SetMaxBytes(1280) end
  box:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
  box:SetScript("OnEditFocusGained", function() W.Paint(holder, "bg0", "trim") end)
  box:SetScript("OnEditFocusLost", function() W.Paint(holder, "bg0", "line") end)
  box:SetScript("OnTextChanged", function()
    if suppressText then return end
    -- Autosave: the campaign posts the saved template text, so the preview == what will be sent.
    local T = Advertiser.Templates
    local text = box:GetText() or ""
    local id = T.ActiveId()
    if id then T.Save(id, text)
    elseif Util.Trim(text) ~= "" then T.New("Ad", text) end
    if Advertiser.IsRunning() then Advertiser.Check() end
    refreshPreview(p); refreshCounter(p); refreshStatus(p); refreshActionBar(p)
    refreshTemplateWidgets(p)
  end)
  editBox = box
  p.Box = box

  -- %sl% hint (AD-02 §10.3): ASCII "->" only; the live example is omitted when the skill is unknown.
  p.SkillHint = W.Text(card, "caption", "", "LEFT", "textMuted")
  p.SkillHint:SetPoint("TOPLEFT", holder, "BOTTOMLEFT", 2, -3)
  p.SkillHint:SetPoint("RIGHT", card, "RIGHT", -12, 0)
  p.SkillHint:SetWordWrap(false)
  p.SkillHint:SetHeight(14)
  p.SkillHint:SetText(AdvertisePage.SkillHintText(Advertiser.LiveSkills().lockpicking))
  local hintHit = CreateFrame("Frame", nil, card)
  hintHit:SetPoint("TOPLEFT", holder, "TOPLEFT")
  hintHit:SetPoint("BOTTOMRIGHT", p.SkillHint, "BOTTOMRIGHT")
  hintHit:EnableMouse(true)
  hintHit:SetFrameLevel(holder:GetFrameLevel())
  W.AttachTooltip(holder, "Message", "%sl% or %skill_level% = your live skill in the profession named in this ad.\nIt is read when you post, so a rank-up needs no edit.")

  -- live preview
  local pv = W.NewFrame(card)
  W.Paint(pv, "bg0", "line")
  pv:SetHeight(56)
  pv:SetPoint("TOPLEFT", holder, "BOTTOMLEFT", 0, -20)
  pv:SetPoint("RIGHT", card, "RIGHT", -12, 0)
  p.PreviewBox = pv
  local m = CreateFrame("ScrollingMessageFrame", nil, pv)
  m:SetPoint("TOPLEFT", pv, "TOPLEFT", 8, -6)
  m:SetPoint("BOTTOMRIGHT", pv, "BOTTOMRIGHT", -8, 6)
  if _G.ChatFontNormal then m:SetFontObject(_G.ChatFontNormal) end
  m:SetJustifyH("LEFT")
  m:SetFading(false)
  m:SetMaxLines(4)
  m:SetHyperlinksEnabled(true)
  m:SetScript("OnHyperlinkEnter", function(self, link)
    local kind = type(link) == "string" and link:match("^(%a+):")
    if not (kind and HYPERLINK_KINDS[kind]) or not GameTooltip then return end
    GameTooltip:SetOwner(self, "ANCHOR_CURSOR")
    if not pcall(GameTooltip.SetHyperlink, GameTooltip, link) then GameTooltip:Hide() end
  end)
  m:SetScript("OnHyperlinkLeave", function() if GameTooltip then GameTooltip:Hide() end end)
  p.Preview = m
  local pvLabel = W.Text(card, "label", "Preview", "LEFT", "textMuted")
  pvLabel:SetPoint("BOTTOMLEFT", pv, "TOPLEFT", 2, 1)
  pvLabel:Hide()

  -- counter: bar + "N / 255"
  p.Bar = CreateFrame("Frame", nil, card)
  p.Bar:SetHeight(8)
  p.Bar:SetPoint("TOPLEFT", pv, "BOTTOMLEFT", 0, -12)
  p.Bar:SetPoint("RIGHT", card, "RIGHT", -100, 0)
  local barBg = p.Bar:CreateTexture(nil, "BACKGROUND")
  barBg:SetAllPoints()
  barBg:SetColorTexture(C.bg0[1], C.bg0[2], C.bg0[3], 1)
  p.BarFill = p.Bar:CreateTexture(nil, "ARTWORK")
  p.BarFill:SetPoint("TOPLEFT")
  p.BarFill:SetPoint("BOTTOMLEFT")
  p.BarFill:SetWidth(1)
  p.Counter = W.Text(card, "body", "0 / " .. MAX_VISIBLE, "RIGHT", "positive")
  p.Counter:SetPoint("LEFT", p.Bar, "RIGHT", 8, 0)
  p.Counter:SetPoint("RIGHT", card, "RIGHT", -12, 0)
  p.OverNote = W.Text(card, "caption", "", "LEFT", "negative")
  p.OverNote:SetPoint("TOPLEFT", p.Bar, "BOTTOMLEFT", 0, -2)
  p.OverNote:Hide()
  p.Counter:SetHeight(16)
  local hit = CreateFrame("Frame", nil, card)
  hit:SetAllPoints(p.Counter)
  hit:EnableMouse(true)
  W.AttachTooltip(hit, "Visible characters", "A link counts as its shown name.")
  p.Bar:SetScript("OnSizeChanged", function() refreshCounter(p) end)

  buildSlider(p, card)

  -- spacing guardrail
  p.Spacing = W.Checkbox(card, "Wait for", function(on)
    ns.DB.Set("adDefaults.spacingEnabled", on)
    if Advertiser.IsRunning() then Advertiser.Check() end
    refreshStatus(p); refreshActionBar(p)
  end)
  p.Spacing:SetPoint("TOPLEFT", p.Bar, "BOTTOMLEFT", 0, -46)
  p.SpacingN = W.EditBox(card, 36, 22)
  p.SpacingN:SetPoint("LEFT", p.Spacing.Label, "RIGHT", 6, 0)
  p.SpacingN:SetNumeric(true)
  p.SpacingN:SetMaxLetters(2)
  p.SpacingN:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
  p.SpacingN:SetScript("OnEditFocusLost", function(self)
    local v = tonumber(self:GetText()) or 3
    ns.DB.Set("adDefaults.spacingLines", v)
    self:SetText(tostring((ns.G().adDefaults or {}).spacingLines or 3))
    if Advertiser.IsRunning() then Advertiser.Check() end
    refreshStatus(p); refreshActionBar(p)
  end)
  local tl = W.Text(card, "body", "Trade lines since my last post", "LEFT")
  tl:SetPoint("LEFT", p.SpacingN, "RIGHT", 6, 0)
  p.SpacingStatus = W.Text(card, "caption", "", "LEFT", "warning")
  p.SpacingStatus:SetPoint("LEFT", tl, "RIGHT", 10, 0)
  W.AttachTooltip(p.Spacing, "Spacing guardrail", "Hold the ad until other players have posted this many Trade lines since your last post (1 to 10).")

  -- single status well (F11): replaces the Guardrails chip row
  local well = W.NewFrame(card)
  W.Paint(well, "bg0", "line")
  well:SetHeight(30)
  well:SetPoint("TOPLEFT", p.Spacing, "BOTTOMLEFT", 0, -10)
  well:SetPoint("RIGHT", card, "RIGHT", -12, 0)
  p.StatusWell = well
  p.StatusText = W.Text(well, "body", "", "LEFT")
  p.StatusText:SetPoint("LEFT", well, "LEFT", 10, 0)
  p.StatusText:SetPoint("RIGHT", well, "RIGHT", -10, 0)
  p.StatusText:SetWordWrap(false)
  p.Save:SetScript("OnClick", function()
    local T = Advertiser.Templates
    local id = T.ActiveId()
    if id then T.Save(id, boxText()) else T.New("Ad", boxText()) end
    p.SavedNote:SetText("Saved")
    if C_Timer and C_Timer.After then
      C_Timer.After(2, function() if p.SavedNote:GetText() == "Saved" then p.SavedNote:SetText("") end end)
    end
    refreshAll(p)
  end)
end

local function buildActionBar(p)
  local bar = W.Card(p)
  bar:SetHeight(64)
  bar:SetPoint("BOTTOMLEFT", p, "BOTTOMLEFT", 0, 0)
  bar:SetPoint("BOTTOMRIGHT", p, "BOTTOMRIGHT", 0, 0)
  p.ActionBar = bar

  p.StartStop = W.Button(bar, "Start campaign", "primary", 150, 34)
  p.StartStop:SetPoint("LEFT", bar, "LEFT", 12, 0)
  p.StartStop:SetScript("OnClick", function()
    if Advertiser.IsRunning() then
      lastFail = nil
      Advertiser.Stop()
    else
      lastFail = nil
      Advertiser.Start()           -- FIRST_POST_IMMEDIATE: goes straight to READY (or BLOCKED)
    end
    refreshActionBar(p)
  end)
  W.AttachTooltip(p.StartStop, "Campaign", "Start: your first ad is ready to post immediately. Later ads wait the repeat interval. "
    .. "Session only: reloading the UI stops the campaign. Nothing is ever sent without your click.")

  p.Status = W.Text(bar, "body", "Campaign stopped", "LEFT")
  p.Status:SetPoint("TOPLEFT", p.StartStop, "TOPRIGHT", 14, -2)
  p.KeyHint = W.Text(bar, "caption", "", "LEFT", "textMuted")
  p.KeyHint:SetPoint("TOPLEFT", p.Status, "BOTTOMLEFT", 0, -3)
  p.Fail = W.Text(bar, "caption", "", "LEFT", "negative")
  p.Fail:SetPoint("BOTTOMLEFT", bar, "BOTTOMLEFT", 176, 4)
  p.Fail:Hide()

  -- Post Ad button + pulsing halo
  p.Halo = bar:CreateTexture(nil, "BACKGROUND")
  p.PostAd = W.Button(bar, "Stopped", "ready", 240, 40)
  p.PostAd:SetPoint("RIGHT", bar, "RIGHT", -14, 0)
  p.Halo:SetColorTexture(C.gold[1], C.gold[2], C.gold[3], 0.4)
  p.Halo:SetPoint("TOPLEFT", p.PostAd, "TOPLEFT", -4, 4)
  p.Halo:SetPoint("BOTTOMRIGHT", p.PostAd, "BOTTOMRIGHT", 4, -4)
  p.Halo:Hide()
  p.Sliver = p.PostAd:CreateTexture(nil, "ARTWORK")
  p.Sliver:SetColorTexture(C.trimQuiet[1], C.trimQuiet[2], C.trimQuiet[3], 0.9)
  p.Sliver:SetHeight(3)
  p.Sliver:SetPoint("BOTTOMLEFT", p.PostAd, "BOTTOMLEFT", 1, 1)
  p.Sliver:Hide()
  p.PostAd:SetFrameLevel(bar:GetFrameLevel() + 2)
  p.PostAd:SetScript("OnClick", function()
    -- THE only send path from this tab. Synchronous inside the hardware click (BR-8).
    Advertiser.PostNow()
    refreshActionBar(p)
  end)
  W.AttachTooltip(p.PostAd, "Post Ad", function() return keybindText() .. "\nThe game requires a real click for every post." end)
  bar:SetScript("OnUpdate", function(self)
    if not p.PostAd.pulsing then return end
    local t = (rawget(_G, "GetTime") and GetTime() or 0)
    p.Halo:SetAlpha(0.4 + 0.25 * math.sin(t * 2 * math.pi * 0.8))
  end)
end

local function buildPage(container)
  local p = CreateFrame("Frame", nil, container)
  page = p
  buildActionBar(p)
  buildBuildCard(p)
  buildComposeCard(p)
  buildPrompt(p)

  local ticker
  function p:OnTabShown()
    p.sliderSync = true
    p.Slider:SetValue((ns.G().adDefaults or {}).interval or Advertiser.INTERVAL_DEFAULT)
    p.sliderSync = false
    p.Spacing:SetChecked((ns.G().adDefaults or {}).spacingEnabled and true or false)
    p.SpacingN:SetText(tostring((ns.G().adDefaults or {}).spacingLines or 3))
    local _, chan = Channel.Cached()
    p.RightText:SetText(chan and tostring(chan) or "Trade")
    loadActiveIntoBox()
    if p.RelayoutBuild then p.RelayoutBuild() end
    refreshAll(p)
    if C_Timer and C_Timer.NewTicker and not ticker then
      ticker = C_Timer.NewTicker(1, function()
        if p:IsVisible() then refreshStatus(p); refreshActionBar(p) end
      end)
    end
  end
  function p:OnTabHidden()
    if ticker then ticker:Cancel(); ticker = nil end
    if editBox then editBox:ClearFocus() end
    p.Prompt:Hide()
  end
  return p
end

----------------------------------------------------------------------
-- Events
----------------------------------------------------------------------
ns.Bus:Register("TCUI_AD_STATE", AdvertisePage, function(name, info)
  if name == "FAILED" then lastFail = info and info.failReason
  elseif name == "POSTED" or name == "STOPPED" then lastFail = nil end
  if page and page:IsVisible() then refreshActionBar(page); refreshStatus(page) end
end)
ns.Bus:Register("TCUI_AD_TEMPLATES", AdvertisePage, function(kind)
  if not (page and page:IsVisible()) then return end
  if kind == "SAVE" then return end    -- already reflected by the live edit
  refreshTemplateWidgets(page); refreshSource(page)
end)
ns.Bus:Register("TCUI_CHANNEL_STATE", AdvertisePage, function()
  if page and page:IsVisible() then refreshStatus(page); refreshPreview(page) end
end)
ns.Bus:Register("TCUI_CHAT_LINE", AdvertisePage, function()
  if page and page:IsVisible() then refreshStatus(page) end
end)
ns.Bus:Register("TCUI_PROFILE_CHANGED", AdvertisePage, function()
  if page and page:IsVisible() then refreshSource(page) end
end)

----------------------------------------------------------------------
-- Shift-click link insertion: only while our edit box is focused (same hook as the Trade Chat compose bar).
----------------------------------------------------------------------
local function onInsertLink(link)
  local box = editBox
  if box and type(link) == "string" and box:IsVisible() and box:HasFocus() then box:Insert(link) end
end
if rawget(_G, "hooksecurefunc") then
  local util = rawget(_G, "ChatFrameUtil")
  if type(util) == "table" and util.InsertLink then
    hooksecurefunc(util, "InsertLink", onInsertLink)
  elseif rawget(_G, "ChatEdit_InsertLink") then
    hooksecurefunc("ChatEdit_InsertLink", onInsertLink)
  end
end

if MW and MW.RegisterPage then
  MW.RegisterPage("ADVERTISE", function(container) return buildPage(container) end)
end
