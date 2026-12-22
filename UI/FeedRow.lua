-- UI/FeedRow.lua: recycled 56 px feed row (AD-01 §7.3, UX §2.4). Built once per recycled frame in Lua
-- (no XML template), then re-initialised from a listing by FeedRow.Init. Rows never send anything:
-- Whisper only pre-fills: the Whispers reply box, or the chat edit box if that tab is missing (R6 / 002 AC-2).
local addonName, ns = ...

local W = ns.W
local C = W.C

local FeedRow = {}
ns.FeedRow = FeedRow

FeedRow.HEIGHT = 56
FeedRow.SPACING = 2
FeedRow.NARROW_WIDTH = 900     -- UX §2.6: below this window width the reason detail text is hidden

local FLAT = "Interface\\Buttons\\WHITE8X8"
local ICON_SNOOZE = "Interface\\Icons\\INV_Misc_PocketWatch_01"
local ICON_DIR = "Interface\\Icons\\"
local ICON_UNKNOWN_PATH = ICON_DIR .. "INV_Misc_QuestionMark"
local CRITICAL_SECONDS = 60
local MAX_LINK_BUTTONS = 4

-- Match categories (AD-01 §6.3) -> pill label + colour token (UX §1.3). Plain language, never colour-only.
local REASONS = {
  KNOWN_RECIPE  = { label = "Known Recipe",      token = "reasonKnownRecipe",
                    why = "You know this recipe, so you can craft the item they want." },
  CLASS_SERVICE = { label = "Class Service",     token = "reasonClassService",
                    why = "Your class can provide this service." },
  BAG_ITEM      = { label = "Bag Item",          token = "reasonBagItem",
                    why = "You are carrying (or have banked) an item that matches this line." },
  WATCHLIST     = { label = "Watchlist",         token = "reasonWatchlist",
                    why = "This line mentions something on your watchlist." },
  UNLEARNED     = { label = "Unlearned Recipe",  token = "reasonUnlearned",
                    why = "Your profession can learn this recipe, but you have not learned it yet." },
  MAT           = { label = "Profession Mat",    token = "reasonMat",
                    why = "A crafting material for one of your professions." },
  PROFESSION    = { label = "Your Profession",   token = "reasonKnownRecipe",
                    why = "Someone is asking for a profession you have." },
  CLASS_ITEM    = { label = "Class Item",        token = "reasonClassItem",
                    why = "Gear your class and level can use." },
}
FeedRow.REASONS = REASONS

----------------------------------------------------------------------
-- Pure helpers
----------------------------------------------------------------------
function FeedRow.FormatClock(seconds)
  seconds = math.max(0, math.floor((tonumber(seconds) or 0) + 0.5))
  return string.format("%d:%02d", math.floor(seconds / 60), seconds % 60)
end

local function classColor(class)
  local rc = rawget(_G, "RAID_CLASS_COLORS")
  local c = rc and class and rc[class]
  if c then return c.r, c.g, c.b end
  return C.gold[1], C.gold[2], C.gold[3]   -- unknown class: gold
end

-- Whisper is the primary action on a personal match (UX 13.5), secondary otherwise. Pure.
function FeedRow.ActionKind(isRelevant)
  return isRelevant and "primary" or "secondary"
end

-- Service words -> class icon (AD-06 3.8 step 5). Pure strings, no lookups.
local SERVICE_CLASS_ICON = {}
for _, w in ipairs({ "port", "ports", "portal", "portals", "mage water", "mage food", "conjured water", "conjured food" }) do
  SERVICE_CLASS_ICON[w] = ICON_DIR .. "ClassIcon_Mage"
end
for _, w in ipairs({ "lockpick", "lockpicking", "lockbox", "lockboxes", "lock box", "junkbox", "junkboxes",
                     "open box", "pick lock", "unlock" }) do
  SERVICE_CLASS_ICON[w] = ICON_DIR .. "ClassIcon_Rogue"
end
for _, w in ipairs({ "summon", "summons", "healthstone", "healthstones" }) do
  SERVICE_CLASS_ICON[w] = ICON_DIR .. "ClassIcon_Warlock"
end
FeedRow.SERVICE_CLASS_ICON = SERVICE_CLASS_ICON

-- Non-service professions found by a word scan (the Parser only records the crafting ones).
local SCAN_WORDS = { "mining", "miner", "cooking", "cook", "first aid", "fa" }

local function profIcon(prof)
  local icons = ns.AdSources and ns.AdSources.ICONS
  return icons and prof and icons[prof] or nil
end

local function scanProfession(text)
  local K = ns.Keywords
  local aliases = K and K.PROFESSION_ALIASES
  if not aliases or type(text) ~= "string" then return nil end
  local plain = ns.Util.PlainText(text):lower()
  local bestPos, bestProf
  for _, w in ipairs(SCAN_WORDS) do
    local pos = plain:find("%f[%w]" .. w:gsub("%s", "%%s") .. "%f[%W]")
    if pos and aliases[w] and (not bestPos or pos < bestPos) then bestPos, bestProf = pos, aliases[w] end
  end
  return bestProf
end

-- Pure icon resolver (AD-06 3.8). Item icon (cached getInstant) -> craft link profession -> parsed profession
-- -> mining/cooking/first-aid word scan -> class service word -> question mark. Returns path, itemID.
function FeedRow.IconFor(listing, getInstant)
  local parsed = listing and listing.parsed
  local ids = parsed and parsed.itemIDs
  local id = ids and ids[1]
  if id and getInstant then
    local ok, _, _, _, _, icon = pcall(getInstant, id)
    if ok and icon then return icon, id end
  end
  if parsed then
    local cl = parsed.craftLinks and parsed.craftLinks[1]
    local p = cl and profIcon(cl.profession)
    if p then return p, id end
    if parsed.professions and next(parsed.professions) then
      local tiers = (ns.AdSources and ns.AdSources.RECIPE_PROFESSIONS) or {}
      local best
      for name in pairs(parsed.professions) do
        if profIcon(name) then
          local t = tiers[name] or 9
          if not best or t < best.t or (t == best.t and name < best.name) then best = { t = t, name = name } end
        end
      end
      if best then return profIcon(best.name), id end
    end
  end
  local scanned = profIcon(scanProfession(listing and listing.text))
  if scanned then return scanned, id end
  local svc = parsed and parsed.serviceWord
  if svc and SERVICE_CLASS_ICON[svc] then return SERVICE_CLASS_ICON[svc], id end
  return (ns.W and ns.W.ICON_UNKNOWN) or ICON_UNKNOWN_PATH, id
end

local function itemIcon(listing)
  local ci = rawget(_G, "C_Item")
  local getInstant = (ci and ci.GetItemInfoInstant) or rawget(_G, "GetItemInfoInstant")
  return FeedRow.IconFor(listing, getInstant)
end

local function firstItemLink(listing)
  for _, l in ipairs(ns.Util.ExtractLinks(listing.text)) do
    if l.kind == "item" then return l.data end
  end
end

local function showTip(owner, title, body, anchor)
  if not GameTooltip then return end
  GameTooltip:SetOwner(owner, anchor or "ANCHOR_TOP")
  GameTooltip:SetText(title or "", 1, 0.82, 0)
  if body and body ~= "" then GameTooltip:AddLine(body, 0.95, 0.9, 0.81, true) end
  GameTooltip:Show()
end

----------------------------------------------------------------------
-- Actions (never auto-send)
----------------------------------------------------------------------
function FeedRow.Whisper(listing)
  if not listing then return false end
  local template = ns.G().whisperTemplate or ""
  local target = listing.whisperTarget or ns.Names.ToServer(listing.sender)   -- "First-Last"
  if target == "" then return false end
  local page = ns.WhispersPage
  if page and page.OpenThread then
    return page.OpenThread(listing.sender, {
      class = listing.class, guid = listing.guid, listing = listing, prefill = template,
    })
  end
  local util = rawget(_G, "ChatFrameUtil")
  local fn = (util and util.SendTellWithMessage) or rawget(_G, "ChatFrame_SendTellWithMessage")
  if not fn then return false end
  local ok = pcall(fn, target, template)
  return ok
end

function FeedRow.Snooze(listing)
  if listing then ns.Store.Snooze(listing.senderKey, ns.G().snoozeMinutes) end
end

function FeedRow.Dismiss(listing)
  if listing then ns.Store.Dismiss(listing.key) end
end

----------------------------------------------------------------------
-- Construction (once per recycled frame)
----------------------------------------------------------------------
local function refreshHover(row)
  local over = row:IsMouseOver()
  row.hover = over
  if row.Art then row.Art.SetHover(over) end
  local a = over and 1 or 0.6
  for _, b in ipairs(row.Actions) do b:SetAlpha(a) end
end

local function hookHover(frame, row)
  frame:HookScript("OnEnter", function() refreshHover(row) end)
  frame:HookScript("OnLeave", function() refreshHover(row) end)
end

local function build(row)
  row.built = true
  row.Actions = {}
  W.RowArt(row)   -- hover, divider, gold accent + warm wash on a personal match (one call per pooled row)

  -- Icon (hover -> native item tooltip)
  row.IconBtn = CreateFrame("Button", nil, row)
  row.IconBtn:SetSize(36, 36)
  row.IconBtn:SetPoint("LEFT", row, "LEFT", 12, 0)
  row.Icon = row.IconBtn:CreateTexture(nil, "ARTWORK")
  row.Icon:SetPoint("TOPLEFT", 2, -2)
  row.Icon:SetPoint("BOTTOMRIGHT", -2, 2)
  row.IconBorder = row.IconBtn:CreateTexture(nil, "OVERLAY")   -- native action-slot frame
  row.IconBorder:SetTexture("Interface\\Buttons\\UI-Quickslot2")
  row.IconBorder:SetSize(62, 62)
  row.IconBorder:SetPoint("CENTER", row.IconBtn, "CENTER", 0, 0)
  row.IconBtn:SetScript("OnEnter", function(self)
    if W.ShowLinkTooltip(self, "ANCHOR_RIGHT", row.iconLink) then GameTooltip:Show() end
  end)
  row.IconBtn:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
  hookHover(row.IconBtn, row)

  row.Intent = W.IntentBadge(row)
  row.Intent:SetPoint("TOPLEFT", row, "TOPLEFT", 58, -8)

  row.Sender = W.Text(row, "heading", "", "LEFT")
  row.Sender:SetPoint("LEFT", row.Intent, "RIGHT", 8, 0)
  row.Sender:SetWidth(190)
  row.Sender:SetWordWrap(false)

  row.Reason = W.Pill(row, 17)
  row.Reason:SetPoint("TOPLEFT", row, "TOPLEFT", 290, -7)
  row.Reason:EnableMouse(true)
  row.Reason:SetScript("OnEnter", function(self)
    local m = row.match
    if not m then return end
    local def = REASONS[m.category]
    local body = m.sentence or (def and def.why) or ""
    showTip(self, "Why am I seeing this?", nil)
    GameTooltip:AddLine(def and def.label or tostring(m.category), 1, 0.82, 0)
    if body ~= "" then GameTooltip:AddLine(body, 0.95, 0.9, 0.81, true) end
    if def then GameTooltip:AddLine(def.why, 0.73, 0.65, 0.54, true) end
    GameTooltip:AddLine("Matched from your profile and settings.", 0.73, 0.65, 0.54, true)
    GameTooltip:Show()
  end)
  row.Reason:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
  hookHover(row.Reason, row)
  row.ReasonDetail = W.Text(row, "caption", "", "LEFT", "textMuted")
  row.ReasonDetail:SetPoint("LEFT", row.Reason, "RIGHT", 8, 0)
  row.ReasonDetail:SetWordWrap(false)

  row.Message = W.Text(row, "body", "", "LEFT")
  row.Message:SetPoint("TOPLEFT", row, "TOPLEFT", 58, -30)
  row.Message:SetPoint("TOPRIGHT", row, "TOPRIGHT", -180, -30)
  row.Message:SetHeight(16)
  row.Message:SetWordWrap(false)
  row.Measure = W.Text(row, "body", "", "LEFT")      -- hidden: measures link offsets inside the message
  row.Measure:Hide()
  row.Measure:SetWordWrap(false)
  row.LinkBtns = {}
  for i = 1, MAX_LINK_BUTTONS do
    local lb = CreateFrame("Button", nil, row)
    lb:SetHeight(16)
    lb:Hide()
    lb:RegisterForClicks("LeftButtonUp")
    lb:SetScript("OnEnter", function(self)
      if W.ShowLinkTooltip(self, "ANCHOR_CURSOR_RIGHT", self.link) then GameTooltip:Show() end
    end)
    lb:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
    lb:SetScript("OnClick", function(self, button)
      if not self.link then return end
      local setItemRef = rawget(_G, "SetItemRef")
      if setItemRef then pcall(setItemRef, self.link, self.raw or self.link, button) end
    end)
    hookHover(lb, row)
    row.LinkBtns[i] = lb
  end

  -- Repeat chip
  row.Chip = W.NewFrame(row)
  row.Chip:SetSize(32, 17)
  W.Paint(row.Chip, "bg0", "trimQuiet")
  row.Chip.Label = W.Text(row.Chip, "caption", "", "CENTER", "gold")
  row.Chip.Label:SetAllPoints()
  row.Chip:EnableMouse(true)
  row.Chip:SetScript("OnEnter", function(self)
    local l = row.listing
    if not l then return end
    local ago = FeedRow.FormatClock(ns.Clock() - (l.lastSeen or 0))
    showTip(self, "Repeated post", string.format("Posted %d times (last refreshed %s ago).", l.repeatCount or 1, ago))
  end)
  row.Chip:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
  hookHover(row.Chip, row)

  row.Age = W.Text(row, "caption", "", "RIGHT", "textMuted")
  row.Age:SetWidth(44)   -- "10:00" fits; anchored after the quick-action block (F18)

  -- TTL hairline (1 px, no track) sitting on the row divider
  row.TTL = CreateFrame("StatusBar", nil, row)
  row.TTL:SetHeight(1)
  row.TTL:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 58, 1)
  row.TTL:SetPoint("BOTTOMRIGHT", row, "BOTTOMRIGHT", -12, 1)
  row.TTL:SetStatusBarTexture(FLAT)
  row.TTL:SetMinMaxValues(0, 1)
  row.TTL.Bg = row.TTL:CreateTexture(nil, "BACKGROUND")
  row.TTL.Bg:SetAllPoints()
  row.TTL.Bg:SetColorTexture(C.bg0[1], C.bg0[2], C.bg0[3], 0)

  -- Quick actions
  local whisper = W.Button(row, "Whisper", FeedRow.ActionKind(false), 74, 24)
  whisper:SetPoint("RIGHT", row, "RIGHT", -72, 0)
  local snooze = W.IconButton(row, ICON_SNOOZE, 18)
  snooze:SetPoint("LEFT", whisper, "RIGHT", 8, 0)
  local dismiss = W.IconButton(row, "close", 14)
  dismiss:SetPoint("LEFT", whisper, "RIGHT", 34, 0)
  for _, b in ipairs({ whisper, snooze, dismiss }) do
    hookHover(b, row)
    row.Actions[#row.Actions + 1] = b
  end
  row.WhisperBtn = whisper
  -- Age / Chip / ReasonDetail chain off the Whisper button: 32 px clearance before it (F18)
  row.Age:ClearAllPoints()
  row.Age:SetPoint("TOPRIGHT", whisper, "TOPLEFT", -16, 8)
  row.Chip:ClearAllPoints()
  row.Chip:SetPoint("TOPRIGHT", row.Age, "TOPLEFT", -12, 0)
  row.ReasonDetail:ClearAllPoints()
  row.ReasonDetail:SetPoint("LEFT", row.Reason, "RIGHT", 8, 0)
  row.ReasonDetail:SetPoint("RIGHT", row.Chip, "LEFT", -8, 0)
  whisper:SetScript("OnClick", function() FeedRow.Whisper(row.listing) end)
  snooze:SetScript("OnClick", function() FeedRow.Snooze(row.listing) end)
  dismiss:SetScript("OnClick", function() FeedRow.Dismiss(row.listing) end)
  whisper:HookScript("OnEnter", function(self)
    local name = row.listing and ns.Names.Display(row.listing.sender) or "the sender"
    showTip(self, "Whisper", "Opens a whisper to " .. name .. " with your template. Nothing is sent until you press Enter.")
  end)
  snooze:HookScript("OnEnter", function(self)
    showTip(self, "Snooze sender",
      string.format("Hides all listings from this sender for %d minutes (Options > Snooze).", ns.G().snoozeMinutes or 30))
  end)
  dismiss:HookScript("OnEnter", function(self)
    showTip(self, "Dismiss",
      "Removes this listing. An identical repeat will not bring it back until the message changes.")
  end)
  for _, b in ipairs({ whisper, snooze, dismiss }) do
    b:HookScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
  end

  -- Row hover + full-text tooltip
  row:EnableMouse(true)
  row:SetScript("OnEnter", function(self)
    refreshHover(self)
    local l = self.listing
    if l and GameTooltip then
      GameTooltip:SetOwner(self, "ANCHOR_NONE")
      GameTooltip:SetPoint("BOTTOMLEFT", self, "TOPLEFT", 58, 2)
      GameTooltip:SetText(ns.Names.Display(l.sender) .. " - " .. tostring(l.primary or ""), 1, 0.82, 0)
      GameTooltip:AddLine(ns.Util.PlainText(l.text), 0.95, 0.9, 0.81, true)
      GameTooltip:Show()
    end
  end)
  row:SetScript("OnLeave", function(self)
    refreshHover(self)
    if GameTooltip and GameTooltip:GetOwner() == self then GameTooltip:Hide() end
  end)
  refreshHover(row)
end

----------------------------------------------------------------------
-- Message with clickable links: overlay one transparent button per link at its measured offset
----------------------------------------------------------------------
local function layoutLinks(row, listing)
  local text = listing.text or ""
  for i = 1, MAX_LINK_BUTTONS do row.LinkBtns[i]:Hide() end
  local links = ns.Util.ExtractLinks(text)
  if #links == 0 then return end
  local maxW = row.Message:GetWidth()
  if not maxW or maxW <= 0 then maxW = 400 end
  local searchFrom = 1
  for i = 1, math.min(#links, MAX_LINK_BUTTONS) do
    local lk = links[i]
    local s = text:find(lk.raw, searchFrom, true)
    if not s then break end
    -- an enclosing colour escape (|cffxxxxxx) before the link belongs to its visible width
    local startIdx = s
    local colorStart = text:sub(1, s - 1):match("()|c%x%x%x%x%x%x%x%x$")
    if colorStart then startIdx = colorStart end
    row.Measure:SetText(text:sub(1, startIdx - 1))
    local x = (startIdx > 1) and row.Measure:GetStringWidth() or 0
    row.Measure:SetText(ns.Util.PlainText(lk.raw))
    local w = row.Measure:GetStringWidth()
    if x < maxW then
      local lb = row.LinkBtns[i]
      lb.link, lb.raw = lk.data, lk.raw
      lb:ClearAllPoints()
      lb:SetPoint("TOPLEFT", row.Message, "TOPLEFT", x, 0)
      lb:SetWidth(math.max(8, math.min(w, maxW - x)))
      lb:Show()
    end
    searchFrom = s + #lk.raw
  end
end

----------------------------------------------------------------------
-- Update / Tick
----------------------------------------------------------------------
-- Cheap per-second refresh: age text, TTL bar, <60 s fade.
function FeedRow.Tick(row)
  local l = row.listing
  if not l then return end
  local now = ns.Clock()
  local remaining = (l.expiresAt or now) - now
  local ttl = math.max(1, ns.G().ttl or 300)
  row.Age:SetText(FeedRow.FormatClock(now - (l.lastSeen or now)))
  local critical = remaining < CRITICAL_SECONDS
  row.TTL:SetValue(math.max(0, math.min(1, remaining / ttl)))
  if critical then
    row.TTL:SetStatusBarColor(C.negative[1], C.negative[2], C.negative[3], 0.7)
    W.SetColor(row.Age, "warning")
    row:SetAlpha(0.55)
  else
    row.TTL:SetStatusBarColor(C.trimQuiet[1], C.trimQuiet[2], C.trimQuiet[3], 0.45)
    W.SetColor(row.Age, "textMuted")
    row:SetAlpha(1)
  end
end

-- Full field refresh (in place, no re-sort).
function FeedRow.Update(row)
  local l = row.listing
  if not l then return end
  local m = ns.Store.FirstMatch(l)
  row.match = m

  local icon = itemIcon(l)
  W.SafeIcon(row.Icon, icon)
  row.iconLink = firstItemLink(l)
  row.IconBtn:EnableMouse(row.iconLink ~= nil)

  row.Intent:Set((l.parsed and l.parsed.badge) or l.primary)
  row.Sender:SetText(ns.Names.Display(l.sender))
  row.Sender:SetTextColor(classColor(l.class))

  if m then
    local def = REASONS[m.category]
    row.Reason:Set(def and def.label or tostring(m.category), def and def.token or "textMuted")
    row.Reason:Show()
    local mw = ns.MainWindow and ns.MainWindow.GetFrame and ns.MainWindow.GetFrame()
    local narrow = mw and mw:GetWidth() < FeedRow.NARROW_WIDTH
    local detail = m.detail and tostring(m.detail) or ""
    if detail:match("^%d+$") then detail = "" end      -- bare item IDs are not human-readable
    row.ReasonDetail:SetText(detail)
    row.ReasonDetail:SetShown(not narrow and detail ~= "")
  else
    row.Reason:Hide()
    row.ReasonDetail:SetText("")
  end

  row.Message:SetText(l.text or "")
  layoutLinks(row, l)

  local rc = l.repeatCount or 1
  row.Chip:SetShown(rc >= 2)
  row.Chip.Label:SetText("x" .. rc)

  local rel = ns.Store.IsRelevant(l) and true or false
  row.Art.SetMatch(rel)
  local kind = FeedRow.ActionKind(rel)
  if row.whisperKind ~= kind then
    row.whisperKind = kind
    row.WhisperBtn:SetVariant(kind)
  end
  refreshHover(row)
  FeedRow.Tick(row)
end

function FeedRow.Init(row, listing, pageKey)
  if not row.built then build(row) end
  row.listing = listing
  row.pageKey = pageKey
  row:SetHeight(FeedRow.HEIGHT)
  FeedRow.Update(row)
end
