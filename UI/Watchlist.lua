-- UI/Watchlist.lua: "Watchlist" Settings sub-page (TCUI-005 BR-1, UX §5.2) + ns.Watchlist.Add used by /tcui watch.
-- Data is per character: ns.C().watchlist = array of { type = "item"|"keyword", itemID = n|nil, name = string }.
-- Relevance reads { itemID, name }. Every mutation fires TCUI_PROFILE_CHANGED("watchlist") so live listings re-score.
local addonName, ns = ...

local W = ns.W
local Util = ns.Util
local Watchlist = {}
ns.Watchlist = Watchlist

local ROW_H = 28
local MAX_ENTRIES = 200

local function changed()
  if ns.Bus then ns.Bus:Fire("TCUI_PROFILE_CHANGED", "watchlist") end
end

local function list()
  local c = ns.C()
  if type(c.watchlist) ~= "table" then c.watchlist = {} end
  return c.watchlist
end

local function lower(s) return tostring(s or ""):lower() end

local function find(entries, itemID, name)
  for i, e in ipairs(entries) do
    if itemID and e.itemID == itemID then return i end
    if not itemID and not e.itemID and lower(e.name) == lower(name) then return i end
  end
end

-- Adds an item link / item name / keyword (or several links). Returns addedCount, message.
function Watchlist.Add(input)
  input = Util.Trim(tostring(input or ""))
  if input == "" then return 0, "Nothing to add." end
  local entries = list()
  local added, dup, full = 0, 0, false
  local function push(entry)
    if find(entries, entry.itemID, entry.name) then dup = dup + 1; return end
    if #entries >= MAX_ENTRIES then full = true; return end
    entries[#entries + 1] = entry
    added = added + 1
  end

  local links = Util.ExtractLinks(input)
  local anyItem = false
  for _, l in ipairs(links) do
    if l.kind == "item" and l.id then
      anyItem = true
      push({ type = "item", itemID = l.id, name = l.name or ("Item " .. l.id) })
    end
  end
  if not anyItem then
    local text = Util.Trim(Util.PlainText(input))
    text = text:gsub("^%[(.*)%]$", "%1")
    if text ~= "" then
      -- A bare item name that the client can resolve becomes an Item entry; anything else is a Keyword.
      local itemID
      local info = rawget(_G, "GetItemInfoInstant")
      if not info and rawget(_G, "C_Item") then info = C_Item.GetItemInfoInstant end
      if info then
        local ok, id = pcall(info, text)
        if ok and type(id) == "number" and not ns.IsSecret(id) then itemID = id end
      end
      if itemID then push({ type = "item", itemID = itemID, name = text })
      else push({ type = "keyword", name = text }) end
    end
  end

  if added > 0 then changed() end
  local msg
  if full then msg = "Watchlist is full (" .. MAX_ENTRIES .. ")."
  elseif added > 0 then msg = ("Added %d to your watchlist."):format(added)
  elseif dup > 0 then msg = "Already on your watchlist."
  else msg = "Nothing to add." end
  return added, msg
end

function Watchlist.Remove(index)
  local entries = list()
  if entries[index] then table.remove(entries, index); changed(); return true end
  return false
end

function Watchlist.Rename(index, newName)
  newName = Util.Trim(tostring(newName or ""))
  local e = list()[index]
  if not e or newName == "" or newName == e.name then return false end
  e.name = newName
  changed()
  return true
end

----------------------------------------------------------------------
-- UI
----------------------------------------------------------------------
local panel, scrollChild, addBox, emptyText, header, status
local rowPool = {}
local refreshRows

local function iconFor(itemID)
  local f = rawget(_G, "GetItemIcon")
  if not f and rawget(_G, "C_Item") then f = C_Item.GetItemIconByID end
  if f then
    local ok, tex = pcall(f, itemID)
    if ok and tex then return tex end
  end
  return "Interface\\Icons\\INV_Misc_QuestionMark"
end

local function buildRow()
  local r = W.NewFrame(scrollChild)
  r:SetHeight(ROW_H)
  r.Icon = r:CreateTexture(nil, "ARTWORK")
  r.Icon:SetSize(20, 20)
  r.Icon:SetPoint("LEFT", r, "LEFT", 6, 0)
  r.Quote = W.Text(r, "heading", "\226\128\156", "CENTER", "reasonMat")
  r.Quote:SetPoint("CENTER", r.Icon, "CENTER", 0, -3)

  r.Remove = W.GlyphButton(r, "X", "danger", 22, 20)
  r.Remove:SetPoint("RIGHT", r, "RIGHT", -6, 0)
  W.AttachTooltip(r.Remove, "Remove from watchlist")
  r.EditBtn = W.GlyphButton(r, "Edit", "normal", 34, 20)
  r.EditBtn:SetPoint("RIGHT", r.Remove, "LEFT", -4, 0)
  W.AttachTooltip(r.EditBtn, "Rename")
  r.Pill = W.Pill(r, 17)
  r.Pill:SetPoint("RIGHT", r.EditBtn, "LEFT", -8, 0)

  r.NameBtn = CreateFrame("Button", nil, r)
  r.NameBtn:SetPoint("LEFT", r.Icon, "RIGHT", 8, 0)
  r.NameBtn:SetPoint("RIGHT", r.Pill, "LEFT", -8, 0)
  r.NameBtn:SetHeight(ROW_H)
  r.Name = W.Text(r.NameBtn, "body", "", "LEFT", "text")
  r.Name:SetAllPoints(r.NameBtn)
  r.Name:SetWordWrap(false)
  W.AttachTooltip(r.NameBtn, "Click to rename")

  r.Edit = W.EditBox(r, 100, 22)
  r.Edit:SetPoint("LEFT", r.Icon, "RIGHT", 8, 0)
  r.Edit:SetPoint("RIGHT", r.Pill, "LEFT", -8, 0)
  r.Edit:SetMaxLetters(60)
  r.Edit:Hide()
  local function beginRename()
    r.Edit:SetText(r.entryName or "")
    r.Edit:Show()
    r.Edit:SetFocus()
    r.Edit:HighlightText()
  end
  r.NameBtn:SetScript("OnClick", beginRename)
  r.EditBtn:SetScript("OnClick", beginRename)
  r.Edit:SetScript("OnEnterPressed", function(self)
    Watchlist.Rename(r.index, self:GetText())
    self:Hide()
    refreshRows()
  end)
  r.Edit:SetScript("OnEscapePressed", function(self) self:Hide() end)
  r.Remove:SetScript("OnClick", function()
    Watchlist.Remove(r.index)
    refreshRows()
  end)
  return r
end

function refreshRows()
  if not panel then return end
  local entries = list()
  local n = #entries
  for i = 1, n do
    local r = rowPool[i]
    if not r then r = buildRow(); rowPool[i] = r end
    local e = entries[i]
    r.index, r.entryName = i, e.name
    r:ClearAllPoints()
    r:SetPoint("TOPLEFT", scrollChild, "TOPLEFT", 0, -(i - 1) * ROW_H)
    r:SetPoint("TOPRIGHT", scrollChild, "TOPRIGHT", 0, -(i - 1) * ROW_H)
    W.Paint(r, i % 2 == 1 and "bg2" or "bg1", "rule")
    r.Name:SetText(e.name or "")
    r.Edit:Hide()
    if e.itemID then
      r.Icon:SetTexture(iconFor(e.itemID)); r.Icon:Show(); r.Quote:Hide()
      r.Pill:Set("Item", "gold")
    else
      r.Icon:Hide(); r.Quote:Show()
      r.Pill:Set("Keyword", "intentLF")
    end
    r:Show()
  end
  for i = n + 1, #rowPool do rowPool[i]:Hide() end
  scrollChild:SetHeight(math.max(1, n * ROW_H))
  emptyText:SetShown(n == 0)
  local who = ns.Names and ns.Names.Display and ns.Names.CharKey and ns.Names.Display(ns.Names.CharKey()) or "this character"
  header:SetText(("%s \194\183 %d %s"):format(who, n, n == 1 and "entry" or "entries"))
end

local function doAdd()
  local _, msg = Watchlist.Add(addBox:GetText())
  if msg then status:SetText(msg) end
  addBox:SetText("")
  refreshRows()
end

local function createPanel()
  panel = CreateFrame("Frame", nil, UIParent)
  panel.name = "Watchlist"

  header = W.Text(panel, "heading", "", "LEFT", "gold")
  header:SetPoint("TOPLEFT", panel, "TOPLEFT", 16, -14)

  local addCard = W.Card(panel, "Add")
  addCard:SetPoint("TOPLEFT", panel, "TOPLEFT", 12, -38)
  addCard:SetSize(520, 92)
  addBox = W.EditBox(addCard, 380, 26, "Item name, keyword, or shift-click an item link\226\128\166")
  addBox:SetPoint("TOPLEFT", addCard, "TOPLEFT", 14, -38)
  addBox:SetMaxLetters(120)
  addBox:SetScript("OnEnterPressed", function() doAdd() end)
  local addBtn = W.Button(addCard, "Add", "primary", 90, 26)
  addBtn:SetPoint("LEFT", addBox, "RIGHT", 10, 0)
  addBtn:SetScript("OnClick", doAdd)
  local hint = W.Text(addCard, "caption", "Also: /tcui watch <item or link>", "LEFT", "textMuted")
  hint:SetPoint("TOPLEFT", addCard, "TOPLEFT", 14, -70)
  status = W.Text(addCard, "caption", "", "RIGHT", "textMuted")
  status:SetPoint("TOPRIGHT", addCard, "TOPRIGHT", -14, -70)

  local entriesCard = W.Card(panel, "Entries")
  entriesCard:SetPoint("TOPLEFT", addCard, "BOTTOMLEFT", 0, -10)
  entriesCard:SetPoint("BOTTOMRIGHT", panel, "BOTTOMRIGHT", -12, 12)
  local scroll = CreateFrame("ScrollFrame", nil, entriesCard, "UIPanelScrollFrameTemplate")
  scroll:SetPoint("TOPLEFT", entriesCard, "TOPLEFT", 10, -34)
  scroll:SetPoint("BOTTOMRIGHT", entriesCard, "BOTTOMRIGHT", -28, 10)
  scrollChild = CreateFrame("Frame", nil, scroll)
  scrollChild:SetSize(460, 1)
  scroll:SetScrollChild(scrollChild)
  scroll:SetScript("OnSizeChanged", function(_, w) if w and w > 0 then scrollChild:SetWidth(w) end end)
  emptyText = W.Text(entriesCard, "body", "Nothing watched yet. Shift-click an item into the box above.", "CENTER", "textMuted")
  emptyText:SetPoint("CENTER", entriesCard, "CENTER", 0, 0)

  panel:SetScript("OnShow", function() status:SetText(""); refreshRows() end)
  return panel
end

----------------------------------------------------------------------
-- Shift-click link insertion: only while the Watchlist input has focus (coexists with the Trade Chat / Advertise hooks)
----------------------------------------------------------------------
local function onInsertLink(link)
  local box = addBox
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

----------------------------------------------------------------------
-- Registration (subcategory under TradeChatUI)
----------------------------------------------------------------------
local S = rawget(_G, "Settings")
if S and S.RegisterCanvasLayoutSubcategory and ns.OptionsCategory and CreateFrame and W then
  local ok, sub = pcall(function()
    return S.RegisterCanvasLayoutSubcategory(ns.OptionsCategory, createPanel(), "Watchlist")
  end)
  if ok and sub then
    ns.WatchlistCategoryID = sub.GetID and sub:GetID() or sub.ID
  end
end

function ns.OpenWatchlist()
  if InCombatLockdown and InCombatLockdown() then ns.Print("Options will open when combat ends."); return false end
  local S2 = rawget(_G, "Settings")
  local id = ns.WatchlistCategoryID or ns.OptionsCategoryID
  if not (S2 and S2.OpenToCategory and id) then ns.Print("Options are not available yet."); return false end
  S2.OpenToCategory(id)
  return true
end

if ns.Bus then
  ns.Bus:Register("TCUI_PROFILE_CHANGED", Watchlist, function()
    if panel and panel:IsVisible() then refreshRows() end
  end)
end
