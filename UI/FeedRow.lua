-- UI/FeedRow.lua: recycled 56 px feed row (AD-01 §7.3, UX §2.4). Built once per recycled frame in Lua
-- (no XML template), then re-initialised from a listing by FeedRow.Init. Rows never send anything:
-- Whisper only pre-fills the chat edit box (R6 / 002 AC-2).
local addonName, ns = ...

local W = ns.W
local C = W.C

local FeedRow = {}
ns.FeedRow = FeedRow

FeedRow.HEIGHT = 56
FeedRow.SPACING = 2
FeedRow.NARROW_WIDTH = 900     -- UX §2.6: below this window width the reason detail text is hidden

local FLAT = "Interface\\Buttons\\WHITE8X8"
local ICON_TEXT = "Interface\\Icons\\INV_Misc_Note_01"
local ICON_WHISPER = "Interface\\ChatFrame\\UI-ChatIcon-Chat-Up"
local ICON_SNOOZE = "Interface\\Icons\\INV_Misc_PocketWatch_01"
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
  PROFESSION    = { label = "Your profession",   token = "reasonKnownRecipe",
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

-- First match of the page's list (CAN_HELP -> canHelp, MIGHT_BUY -> mightBuy)
function FeedRow.PageMatches(listing, pageKey)
  local m = listing and listing.matches
  if not m then return nil end
  if pageKey == "CAN_HELP" then return m.canHelp end
  if pageKey == "MIGHT_BUY" then return m.mightBuy end
  return nil
end

function FeedRow.IsSeen(listing, pageKey)
  if pageKey == "CAN_HELP" then return listing.seenCanHelp and true or false end
  return listing.seenMightBuy and true or false
end

local function classColor(class)
  local rc = rawget(_G, "RAID_CLASS_COLORS")
  local c = rc and class and rc[class]
  if c then return c.r, c.g, c.b end
  return C.textMuted[1], C.textMuted[2], C.textMuted[3]
end

local function itemIcon(listing)
  local ids = listing.parsed and listing.parsed.itemIDs
  local id = ids and ids[1]
  if id then
    local ci = rawget(_G, "C_Item")
    local getInstant = (ci and ci.GetItemInfoInstant) or rawget(_G, "GetItemInfoInstant")
    if getInstant then
      local ok, _, _, _, _, icon = pcall(getInstant, id)
      if ok and icon then return icon, id end
    end
  end
  return ICON_TEXT, id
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
  row.Bg:SetColorTexture(over and C.bg3[1] or C.bg1[1], over and C.bg3[2] or C.bg1[2], over and C.bg3[3] or C.bg1[3], 1)
  local a = over and 1 or 0.6
  for _, b in ipairs(row.Actions) do b:SetAlpha(a) end
end

local function hookHover(frame, row)
  frame:HookScript("OnEnter", function() refreshHover(row) end)
  frame:HookScript("OnLeave", function() refreshHover(row) end)
end

local function actionButton(row, kind, xOffset, icon, glyph, hoverColor)
  local b = W.NewFrame(row, "Button")
  b:SetSize(26, 26)
  b:SetPoint("TOPRIGHT", row, "TOPRIGHT", xOffset, -12)
  W.Paint(b, "bg2", "line")
  if icon then
    b.Icon = b:CreateTexture(nil, "OVERLAY")
    b.Icon:SetSize(16, 16)
    b.Icon:SetPoint("CENTER")
    b.Icon:SetTexture(icon)
  else
    b.Label = W.Text(b, "heading", glyph, "CENTER", "textMuted")
    b.Label:SetPoint("CENTER")
  end
  b:HookScript("OnEnter", function(self)
    W.Paint(self, "bg3", hoverColor or "trim")
    if self.Label then W.SetColor(self.Label, hoverColor == "negative" and "negative" or "gold") end
  end)
  b:HookScript("OnLeave", function(self)
    W.Paint(self, "bg2", "line")
    if self.Label then W.SetColor(self.Label, "textMuted") end
  end)
  hookHover(b, row)
  b.kind = kind
  row.Actions[#row.Actions + 1] = b
  return b
end

local function build(row)
  row.built = true
  row.Actions = {}
  row.Bg = row:CreateTexture(nil, "BACKGROUND")
  row.Bg:SetAllPoints()
  row.Bg:SetColorTexture(C.bg1[1], C.bg1[2], C.bg1[3], 1)
  row.Rule = row:CreateTexture(nil, "BORDER")
  row.Rule:SetColorTexture(C.rule[1], C.rule[2], C.rule[3], 1)
  row.Rule:SetHeight(1)
  row.Rule:SetPoint("BOTTOMLEFT")
  row.Rule:SetPoint("BOTTOMRIGHT")

  row.NewEdge = row:CreateTexture(nil, "ARTWORK")
  row.NewEdge:SetColorTexture(C.gold[1], C.gold[2], C.gold[3], 1)
  row.NewEdge:SetWidth(3)
  row.NewEdge:SetPoint("TOPLEFT")
  row.NewEdge:SetPoint("BOTTOMLEFT")

  -- Icon (hover -> native item tooltip)
  row.IconBtn = CreateFrame("Button", nil, row)
  row.IconBtn:SetSize(36, 36)
  row.IconBtn:SetPoint("LEFT", row, "LEFT", 12, 0)
  row.IconBorder = row.IconBtn:CreateTexture(nil, "BACKGROUND")
  row.IconBorder:SetPoint("TOPLEFT", -1, 1)
  row.IconBorder:SetPoint("BOTTOMRIGHT", 1, -1)
  row.IconBorder:SetColorTexture(C.line[1], C.line[2], C.line[3], 1)
  row.Icon = row.IconBtn:CreateTexture(nil, "ARTWORK")
  row.Icon:SetAllPoints()
  row.IconBtn:SetScript("OnEnter", function(self)
    local link = row.iconLink
    if link and GameTooltip then
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
      pcall(GameTooltip.SetHyperlink, GameTooltip, link)
      GameTooltip:Show()
    end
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
  row.Message:SetPoint("TOPRIGHT", row, "TOPRIGHT", -236, -30)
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
      if not (self.link and GameTooltip) then return end
      GameTooltip:SetOwner(self, "ANCHOR_CURSOR_RIGHT")
      pcall(GameTooltip.SetHyperlink, GameTooltip, self.link)
      GameTooltip:Show()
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

  -- TTL bar (3 px)
  row.TTL = CreateFrame("StatusBar", nil, row)
  row.TTL:SetHeight(3)
  row.TTL:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 58, 4)
  row.TTL:SetPoint("BOTTOMRIGHT", row, "BOTTOMRIGHT", -112, 4)
  row.TTL:SetStatusBarTexture(FLAT)
  row.TTL:SetMinMaxValues(0, 1)
  row.TTL.Bg = row.TTL:CreateTexture(nil, "BACKGROUND")
  row.TTL.Bg:SetAllPoints()
  row.TTL.Bg:SetColorTexture(C.bg0[1], C.bg0[2], C.bg0[3], 1)

  -- Quick actions
  local whisper = actionButton(row, "whisper", -98, ICON_WHISPER, nil, "trim")
  local snooze = actionButton(row, "snooze", -68, ICON_SNOOZE, nil, "trim")
  local dismiss = actionButton(row, "dismiss", -38, nil, "x", "negative")
  -- Age / Chip / ReasonDetail chain off the Whisper button: 32 px clearance before it (F18)
  row.Age:ClearAllPoints()
  row.Age:SetPoint("TOPRIGHT", whisper, "TOPLEFT", -32, 4)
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
    row.TTL:SetStatusBarColor(C.negative[1], C.negative[2], C.negative[3], 1)
    W.SetColor(row.Age, "warning")
    row:SetAlpha(0.55)
  else
    row.TTL:SetStatusBarColor(C.gold[1], C.gold[2], C.gold[3], 1)
    W.SetColor(row.Age, "textMuted")
    row:SetAlpha(1)
  end
end

-- Full field refresh (in place, no re-sort).
function FeedRow.Update(row)
  local l = row.listing
  if not l then return end
  local list = FeedRow.PageMatches(l, row.pageKey)
  local m = list and list[1]
  row.match = m

  local icon, itemID = itemIcon(l)
  row.Icon:SetTexture(icon)
  row.iconLink = firstItemLink(l)
  row.IconBtn:EnableMouse(row.iconLink ~= nil)

  row.Intent:Set(l.primary)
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

  row.NewEdge:SetShown(not FeedRow.IsSeen(l, row.pageKey))
  FeedRow.Tick(row)
end

function FeedRow.Init(row, listing, pageKey)
  if not row.built then build(row) end
  row.listing = listing
  row.pageKey = pageKey
  row:SetHeight(FeedRow.HEIGHT)
  FeedRow.Update(row)
end
