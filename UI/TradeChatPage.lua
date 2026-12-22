-- UI/TradeChatPage.lua: "Trade Chat" tab (AD-01 §7.5, UX §2.12, TCUI-006).
-- Messenger-style ScrollingMessageFrame fed by RawBuffer/TCUI_CHAT_LINE (append-only; full re-render only on first
-- show, filter switch or buffer resize), a Trade Only | All filter, a "Jump to latest" button, and a compose bar that
-- posts ONLY through Sender.Send from a hardware event (Enter / Send click). Independent of suppressNativeTrade (BR-11).
local addonName, ns = ...

local W = ns.W
local C = W.C
local MW = ns.MainWindow
local Util, Names, Channel, Sender = ns.Util, ns.Names, ns.Channel, ns.Sender

local TradeChatPage = {}
ns.TradeChatPage = TradeChatPage

local MAX_VISIBLE = 255
local UNREAD_CLEAR_DELAY = 1.5
local WHEEL_LINES = 3
local FAIL_LINE_SECONDS = 8
local CHATTER_DIM = 0.55
local SEND_LABEL, SEND_LABEL_FALLBACK = "Send", "Send \194\187 open chat"   -- U+00BB: safe in every client font
local JUMP_ICON = "Interface\\ChatFrame\\UI-ChatIcon-ScrollEnd-Up"
local HINT = "Enter to send \194\183 Esc to leave the box \194\183 Shift-click an item or spell to insert its link \194\183 Up/Down recall sent"

local PLACEHOLDER = {
  NO_TRADE = "Not in Trade \226\128\148 enter a capital city",
  COMBAT = "In combat \226\128\148 can't send",
  DEAD = "You are dead \226\128\148 can't send",
  LOCKDOWN = "Chat restricted here (instance)",
}
local REASON_LINE = {
  NO_TRADE = { "warning", "Outside Trade channel \194\183 enter a capital city / trade hub" },
  COMBAT = { "negative", "In combat \226\128\148 can't send. Re-enables when combat ends." },
  DEAD = { "negative", "You are dead or a ghost \226\128\148 can't send. Re-enables when you are alive." },
  LOCKDOWN = { "warning", "Chat restricted here (instance) \226\128\148 Trade lines resume outside." },
}
TradeChatPage.PLACEHOLDER, TradeChatPage.REASON_LINE = PLACEHOLDER, REASON_LINE

local page            -- built page frame (nil until first shown)
local composeBox      -- exposed for the InsertLink hook
local unreadToken = 0

----------------------------------------------------------------------
-- Pure helpers (unit-testable)
----------------------------------------------------------------------
-- Counter colour token for a visible length (UX §2.12.6): green <= 200, amber 201-255, red > 255.
function TradeChatPage.CounterToken(n)
  if n > MAX_VISIBLE then return "negative" end
  if n > 200 then return "warning" end
  return "positive"
end

-- F5: the scrollback height is a whole multiple of the line height (>= one line) so the top visible line is
-- never clipped. cardH = well height, top/bottom = insets inside the well.
function TradeChatPage.SnapHeight(cardH, lineH, top, bottom)
  local lh = tonumber(lineH) or 14
  if lh < 1 then lh = 14 end
  local avail = (tonumber(cardH) or 0) - (top or 0) - (bottom or 0)
  return math.max(lh, math.floor(avail / lh) * lh)
end

function TradeChatPage.JumpLabel(n)
  return "Jump to latest (" .. (n > 99 and "99+" or tostring(n)) .. " new)"
end

-- Does a raw-buffer line pass the in-tab filter? mode "TRADE_ONLY" | "ALL".
function TradeChatPage.Passes(line, mode)
  return mode == "ALL" or line.tag == "trade"
end

local function hex2(v) return string.format("%02x", math.floor(math.max(0, math.min(1, v or 0)) * 255 + 0.5)) end

-- englishClass -> "rrggbb" or nil (unknown / restricted class -> caller falls back to textMuted).
local function classHex(class)
  local tbl = rawget(_G, "RAID_CLASS_COLORS")
  local c = tbl and class and tbl[class]
  if type(c) ~= "table" or type(c.r) ~= "number" then return nil end
  return hex2(c.r) .. hex2(c.g) .. hex2(c.b)
end

local function baseColor(dim)
  local r, g, b = C.tradeChat[1], C.tradeChat[2], C.tradeChat[3]
  local info = rawget(_G, "ChatTypeInfo")
  local idx = ns.Channel and select(1, ns.Channel.Cached())
  local ci = info and (idx and info["CHANNEL" .. idx] or info.CHANNEL)
  if type(ci) == "table" and type(ci.r) == "number" then r, g, b = ci.r, ci.g, ci.b end
  local m = dim and CHATTER_DIM or 1
  return r * m, g * m, b * m
end

-- Returns text, r, g, b for ScrollingMessageFrame:AddMessage. mode = current filter.
function TradeChatPage.Format(line, mode)
  local dateFn = rawget(_G, "date") or (os and os.date)
  local stamp = dateFn and dateFn("%H:%M", line.t or 0) or "--:--"
  local display = Names.Display(line.sender)
  if display == "" then display = "?" end
  local nameHex = classHex(line.class) or W.HEX.textMuted
  local parts = {
    "|cff" .. W.HEX.textMuted .. stamp .. "|r ",
    "|Hplayer:" .. Names.ToServer(display) .. "|h|cff" .. nameHex .. "[" .. display .. "]|r|h",
  }
  if line.own then parts[#parts + 1] = " |cff" .. W.HEX.gold .. "(you)|r" end
  parts[#parts + 1] = ": " .. tostring(line.text or "")
  local chatter = line.tag ~= "trade"
  if chatter and mode == "ALL" then parts[#parts + 1] = "  |cff" .. W.HEX.textMuted .. "chatter|r" end
  local r, g, b = baseColor(chatter and mode == "ALL")
  return table.concat(parts), r, g, b
end

----------------------------------------------------------------------
-- State helpers
----------------------------------------------------------------------
local function filterMode()
  local tc = ns.G().tradeChat
  return (tc and tc.filter == "ALL") and "ALL" or "TRADE_ONLY"
end

local function pageVisible()
  return page and page:IsVisible() and true or false
end

local function atBottom(p)
  return (p.Messages:GetScrollOffset() or 0) == 0
end

local function updateJump(p)
  if atBottom(p) then
    p.newCount = 0
    p.Jump:Hide()
  else
    p.Jump.Label:SetText(TradeChatPage.JumpLabel(p.newCount or 0))
    p.Jump:SetWidth(math.max(192, p.Jump.Label:GetStringWidth() + 48))
    p.Jump:Show()
  end
end

local function updateCounts(p)
  local RB = ns.RawBuffer
  p.Meta:SetText(string.format("%d / %d lines buffered", RB.Count(), RB.Cap()))
  if filterMode() == "TRADE_ONLY" then
    p.Hidden:SetText("chatter hidden: " .. RB.HiddenCount("TRADE_ONLY"))
    p.Hidden:Show()
  else
    p.Hidden:Hide()
  end
end

local function render(p)
  local m = p.Messages
  m:Clear()
  m:SetMaxLines(ns.RawBuffer.Cap())
  local mode = filterMode()
  ns.RawBuffer.Iterate(function(line)
    if TradeChatPage.Passes(line, mode) then m:AddMessage(TradeChatPage.Format(line, mode)) end
  end)
  m:ScrollToBottom()
  p.newCount = 0
  p.rendered = true
  updateJump(p)
  updateCounts(p)
end

----------------------------------------------------------------------
-- Compose bar state
----------------------------------------------------------------------
local function setBoxEnabled(box, on)
  if box.SetEnabled then box:SetEnabled(on) end
  box:EnableMouse(on)
  if not on then box:ClearFocus() end
  local c = on and C.text or C.textDisabled
  box:SetTextColor(c[1], c[2], c[3], 1)
  W.Paint(box, "bg0", on and "line" or "rule")
end

local function refreshCompose(p)
  if not p then return end
  local can, why = Channel.CanSend()
  local fallback = Sender.GetMode() == "FALLBACK"
  p.Send:SetText(fallback and SEND_LABEL_FALLBACK or SEND_LABEL)
  p.Send:SetWidth(fallback and 150 or 116)
  local box = p.Box
  if can then
    setBoxEnabled(box, true)
    box.Placeholder:SetText("Message Trade...")
    p.Hint:SetText(HINT)
    W.SetColor(p.Hint, "textMuted")
    p.Send:Enable()
    W.SetColor(p.ChannelLabel, "tradeChat")
  else
    setBoxEnabled(box, false)
    box.Placeholder:SetText(PLACEHOLDER[why] or Channel.ReasonText(why))
    box.Placeholder:Show()
    local line = REASON_LINE[why] or { "warning", Channel.ReasonText(why) }
    p.Hint:SetText(line[2])
    W.SetColor(p.Hint, line[1])
    p.Send:Disable()
    W.SetColor(p.ChannelLabel, "textDisabled")
  end
  p.canSend, p.whyNot = can, why
  -- toolbar channel status
  local idx, _, name = Channel.State()
  if idx then
    p.StatusDot:SetToken("positive")
    -- Show the channel name once (e.g. "Trade - English 51"); never prepend "Trade" (F14)
    local label = tostring(name or "")
    if label == "" then label = "Trade" end
    p.Status:SetText(label)
  else
    p.StatusDot:SetToken(why == "NO_TRADE" and "warning" or "negative")
    p.Status:SetText("Trade unavailable")
  end
end

local function updateCounter(p)
  local n = Util.VisibleLen(p.Box:GetText() or "")
  p.Counter:SetText(n .. " / " .. MAX_VISIBLE)
  W.SetColor(p.Counter, TradeChatPage.CounterToken(n))
end

local function showFail(p, reason, note)
  p.failToken = (p.failToken or 0) + 1
  local token = p.failToken
  p.Fail:SetText("Post failed: " .. Sender.ReasonText(reason) .. "." .. (note and (" " .. note) or ""))
  p.Fail:Show()
  if C_Timer and C_Timer.After then
    C_Timer.After(FAIL_LINE_SECONDS, function()
      if token == p.failToken then p.Fail:Hide() end
    end)
  end
end

-- Enter / Send click. MUST stay synchronous inside the hardware-event handler.
local function doSend(p)
  p.Fail:Hide()
  local shown = p.failToken     -- dispatched failures are written by the TCUI_SEND_RESULT listener, during Send
  local ok, code = Sender.Send(p.Box:GetText() or "", "compose")
  if ok then
    p.Box:SetText("")
    p.Box:ClearFocus()          -- G1-5: Enter defocuses
  elseif code ~= "EMPTY" and p.failToken == shown then
    showFail(p, code)           -- guard refusals fire no result; the text stays so nothing typed is lost
  end
  updateCounter(p)
end

----------------------------------------------------------------------
-- Unread dot (BR-10, default OFF)
----------------------------------------------------------------------
local function dotEnabled()
  local tc = ns.G().tradeChat
  return tc and tc.unreadDot == true
end

local function clearDot() if MW and MW.SetTabDot then MW.SetTabDot("TRADE_CHAT", false) end end

local function scheduleDotClear()
  unreadToken = unreadToken + 1
  local token = unreadToken
  if C_Timer and C_Timer.After then
    C_Timer.After(UNREAD_CLEAR_DELAY, function()
      if token == unreadToken and pageVisible() then clearDot() end
    end)
  else
    clearDot()
  end
end

----------------------------------------------------------------------
-- Sender name click
----------------------------------------------------------------------
-- Opens the sender's whisper thread with the template ready, or the chat box if the Whispers tab is missing.
-- Sends nothing. target = "First-Last" from the player: link.
local function whisperSender(target)
  local whispers = ns.WhispersPage
  if whispers and whispers.OpenThread then
    local key, class, guid = Names.Key(target), nil, nil
    ns.RawBuffer.Iterate(function(line)     -- the link carries only the name
      if line.senderKey == key then class, guid = line.class or class, line.guid or guid end
    end)
    whispers.OpenThread(target, { class = class, guid = guid, prefill = ns.G().whisperTemplate })
    return
  end
  local util = rawget(_G, "ChatFrameUtil")
  local tell = (util and util.SendTellWithMessage) or rawget(_G, "ChatFrame_SendTellWithMessage")
  if tell then pcall(tell, target, "") end            -- opens the whisper box; never sent (BR-2)
end

----------------------------------------------------------------------
-- Build
----------------------------------------------------------------------
local function buildPage(container)
  local p = CreateFrame("Frame", nil, container)
  page = p
  p.newCount = 0

  -- Level-0 page header row (no box): title + muted meta left; Show filter, channel status, "Session only" right.
  local tb = CreateFrame("Frame", nil, p)
  tb:SetHeight(44)
  tb:SetPoint("TOPLEFT", p, "TOPLEFT", 0, 0)
  tb:SetPoint("TOPRIGHT", p, "TOPRIGHT", 0, 0)
  p.Toolbar = tb

  p.Title = W.Text(tb, "title", "Trade Chat", "LEFT", "gold")
  p.Title:SetPoint("TOPLEFT", tb, "TOPLEFT", 2, -4)
  p.Meta = W.Text(tb, "caption", "", "LEFT", "textMuted")
  p.Meta:SetPoint("TOPLEFT", p.Title, "BOTTOMLEFT", 0, -3)
  p.Hidden = W.Text(tb, "caption", "", "LEFT", "textMuted")
  p.Hidden:SetPoint("LEFT", p.Meta, "RIGHT", 10, 0)
  p.Underline = tb:CreateTexture(nil, "ARTWORK")
  p.Underline:SetColorTexture(C.gold[1], C.gold[2], C.gold[3], 0.85)
  p.Underline:SetHeight(1.5)
  p.Underline:SetPoint("BOTTOMLEFT", tb, "BOTTOMLEFT", 0, 0)
  p.Underline:SetPoint("BOTTOMRIGHT", tb, "BOTTOMRIGHT", 0, 0)

  local note = W.Text(tb, "caption", "Session only", "RIGHT", "textMuted")
  note:SetPoint("RIGHT", tb, "RIGHT", -6, 4)
  p.Status = W.Text(tb, "caption", "", "LEFT", "textMuted")
  p.Status:SetWidth(150)
  p.Status:SetWordWrap(false)
  p.Status:SetPoint("RIGHT", note, "LEFT", -14, 0)
  p.StatusDot = W.Dot(tb, 8)
  p.StatusDot:SetPoint("RIGHT", p.Status, "LEFT", -6, 0)

  p.FilterSeg = W.Segmented(tb, { { "TRADE_ONLY", "Trade Only" }, { "ALL", "All" } }, function(key)
    if filterMode() == key then return end
    ns.DB.Set("tradeChat.filter", key)
    p.FilterSeg:SetActive(filterMode())
    render(p)
  end)
  p.FilterSeg:SetPoint("RIGHT", p.StatusDot, "LEFT", -18, 0)
  p.FilterSeg:SetActive(filterMode())
  for _, seg in ipairs(p.FilterSeg.segs) do
    W.AttachTooltip(seg, "Show", "Trade Only hides chatter. All shows every Trade line.")
  end
  local showLabel = W.Text(tb, "label", "Show", "RIGHT", "textMuted")
  showLabel:SetPoint("RIGHT", p.FilterSeg, "LEFT", -8, 0)

  -- Scrollback well (level 1 inset); the compose block (hint, fail line, bar) sits below it.
  local COMPOSE_H = 36
  local WELL_BOTTOM = 72           -- compose bar 36 + fail/hint lines + gaps
  local card = W.Inset(p)
  card:SetPoint("TOPLEFT", tb, "BOTTOMLEFT", 0, -8)
  card:SetPoint("BOTTOMRIGHT", p, "BOTTOMRIGHT", 0, WELL_BOTTOM)
  p.Card = card

  local WELL_TOP, WELL_PAD = 6, 6
  local m = CreateFrame("ScrollingMessageFrame", nil, card)
  m:SetPoint("TOPLEFT", card, "TOPLEFT", 8, -WELL_TOP)
  m:SetPoint("TOPRIGHT", card, "TOPRIGHT", -22, -WELL_TOP)
  if _G.ChatFontNormal then m:SetFontObject(_G.ChatFontNormal) end
  m:SetJustifyH("LEFT")
  m:SetFading(false)
  m:SetMaxLines(ns.RawBuffer.Cap())
  pcall(m.SetIndentedWordWrap, m, true)
  m:SetHyperlinksEnabled(true)
  m:EnableMouseWheel(true)
  p.Messages = m

  local bar = CreateFrame("EventFrame", nil, card, "MinimalScrollBar")
  bar:SetPoint("TOPRIGHT", card, "TOPRIGHT", -6, -8)
  bar:SetPoint("BOTTOMRIGHT", card, "BOTTOMRIGHT", -6, 8)
  local su = rawget(_G, "ScrollUtil")
  local okBar = false
  if su and su.InitScrollingMessageFrameWithScrollBar then
    okBar = pcall(su.InitScrollingMessageFrameWithScrollBar, m, bar)
  end
  if not okBar then bar:Hide() end
  p.ScrollBar = bar

  local function snap()
    local _, fh = m:GetFont()
    local lh = math.ceil(fh or 14) + (m.GetSpacing and m:GetSpacing() or 0)
    m:SetHeight(TradeChatPage.SnapHeight(card:GetHeight() or 0, lh, WELL_TOP, WELL_PAD))
  end
  card:HookScript("OnSizeChanged", snap)
  snap()

  m:SetScript("OnMouseWheel", function(self, delta)
    if IsShiftKeyDown and IsShiftKeyDown() then
      if delta > 0 then self:ScrollToTop() else self:ScrollToBottom() end
    else
      for _ = 1, WHEEL_LINES do
        if delta > 0 then self:ScrollUp() else self:ScrollDown() end
      end
    end
    updateJump(p)
  end)
  m:SetScript("OnHyperlinkEnter", function(self, link) W.ShowLinkTooltip(self, "ANCHOR_CURSOR", link) end)
  m:SetScript("OnHyperlinkLeave", function() if GameTooltip then GameTooltip:Hide() end end)
  m:SetScript("OnHyperlinkClick", function(_, link, text, button)
    local plain = not (IsModifierKeyDown and IsModifierKeyDown())
    local target = type(link) == "string" and link:match("^player:([^:]+)")
    if target and button == "LeftButton" and plain then
      whisperSender(target)
      return
    end
    local setItemRef = rawget(_G, "SetItemRef")
    if setItemRef then pcall(setItemRef, link, text, button, rawget(_G, "DEFAULT_CHAT_FRAME")) end
  end)

  -- Jump to latest
  local jump = W.Button(card, "", "primary", 192, 26)
  jump:SetPoint("BOTTOM", m, "BOTTOM", 0, 6)
  jump:SetFrameLevel(m:GetFrameLevel() + 5)
  jump.Icon = jump:CreateTexture(nil, "OVERLAY")
  jump.Icon:SetTexture(JUMP_ICON)
  jump.Icon:SetSize(18, 18)
  jump.Icon:SetPoint("LEFT", jump, "LEFT", 8, 0)
  jump.Label:ClearAllPoints()
  jump.Label:SetPoint("LEFT", jump.Icon, "RIGHT", 4, 0)
  jump.Label:SetPoint("RIGHT", jump, "RIGHT", -8, 0)
  jump:Hide()
  jump:SetScript("OnClick", function() m:ScrollToBottom(); p.newCount = 0; updateJump(p) end)
  W.AttachTooltip(jump, "Jump to latest", function()
    return (p.newCount or 0) .. " lines arrived while you were reading."
  end)
  p.Jump = jump

  -- Hint + failure line (below the well), then the compose bar.
  p.Fail = W.Text(p, "caption", "", "LEFT", "negative")
  p.Fail:SetPoint("BOTTOMLEFT", p, "BOTTOMLEFT", 4, COMPOSE_H + 22)
  p.Fail:Hide()
  p.Hint = W.Text(p, "caption", HINT, "LEFT", "textMuted")
  p.Hint:SetPoint("BOTTOMLEFT", p, "BOTTOMLEFT", 4, COMPOSE_H + 6)
  p.Hint:SetPoint("BOTTOMRIGHT", p, "BOTTOMRIGHT", -4, COMPOSE_H + 6)
  p.Hint:SetWordWrap(false)

  local chip = W.NewFrame(p)
  chip:SetSize(58, COMPOSE_H)
  chip:SetPoint("BOTTOMLEFT", p, "BOTTOMLEFT", 0, 0)
  W.Paint(chip, "bg0", "rule")
  p.ChannelLabel = W.Text(chip, "heading", "Trade", "CENTER", "tradeChat")
  p.ChannelLabel:SetPoint("CENTER", chip, "CENTER", 0, 0)
  p.Chip = chip

  p.Send = W.Button(p, SEND_LABEL, "primary", 116, COMPOSE_H)
  p.Send:SetPoint("BOTTOMRIGHT", p, "BOTTOMRIGHT", 0, 0)

  local box = W.EditBox(p, 200, COMPOSE_H, "Message Trade...")
  box:SetPoint("BOTTOMLEFT", chip, "BOTTOMRIGHT", 6, 0)
  box:SetPoint("BOTTOMRIGHT", p.Send, "BOTTOMLEFT", -6, 0)
  box:SetHeight(COMPOSE_H)
  box:SetTextInsets(8, 84, 0, 0)
  p.Counter = W.Text(box, "caption", "0 / " .. MAX_VISIBLE, "RIGHT", "positive")
  p.Counter:SetPoint("BOTTOMRIGHT", box, "BOTTOMRIGHT", -8, 4)
  if box.SetVisibleTextByteLimit then box:SetVisibleTextByteLimit(MAX_VISIBLE) end   -- R9
  if box.SetMaxBytes then box:SetMaxBytes(1280) end
  if box.SetAltArrowKeyMode then box:SetAltArrowKeyMode(false) end
  box:SetScript("OnEnterPressed", function() doSend(p) end)
  box:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
  box:SetScript("OnArrowPressed", function(self, key)
    local text
    if key == "UP" then text = Sender.HistoryPrev(self:GetText() or "")
    elseif key == "DOWN" then text = Sender.HistoryNext() end
    if text then self:SetText(text); self:SetCursorPosition(#text) end
  end)
  box:HookScript("OnTextChanged", function() updateCounter(p) end)
  W.AttachTooltip(box, "Visible characters", "A link counts as its shown name.")
  p.Box = box
  composeBox = box

  p.Send:SetScript("OnClick", function() doSend(p) end)
  W.AttachTooltip(p.Send, function() return p.canSend and "Send" or "Can't send" end, function()
    if not p.canSend then return (REASON_LINE[p.whyNot] or {})[2] or "" end
    if Sender.GetMode() == "FALLBACK" then
      return "Opens the chat box with your text; press Enter to post."
    end
    return "Posts to Trade. Nothing is sent until you click or press Enter."
  end)

  -- Page hooks (called by MainWindow)
  function p:OnTabShown()
    if not p.rendered then render(p) else updateJump(p); updateCounts(p) end
    refreshCompose(p)
    updateCounter(p)
    p.FilterSeg:SetActive(filterMode())
    if dotEnabled() then scheduleDotClear() else clearDot() end
  end
  function p:OnTabHidden() p.Box:ClearFocus() end

  refreshCompose(p)
  return p
end

----------------------------------------------------------------------
-- Events
----------------------------------------------------------------------
ns.Bus:Register("TCUI_CHAT_LINE", TradeChatPage, function(line)
  local mode = filterMode()
  local passes = TradeChatPage.Passes(line, mode)
  if page then
    if page.rendered then
      if passes then
        local atEnd = atBottom(page)
        page.Messages:AddMessage(TradeChatPage.Format(line, mode))
        if not atEnd then page.newCount = (page.newCount or 0) + 1 end
        updateJump(page)
      end
      if pageVisible() then updateCounts(page) end
    end
  end
  if passes and dotEnabled() and not pageVisible() and MW and MW.SetTabDot then
    MW.SetTabDot("TRADE_CHAT", true, "gold")
  end
end)

ns.Bus:Register("TCUI_CHANNEL_STATE", TradeChatPage, function() refreshCompose(page) end)
ns.Bus:Register("TCUI_SEND_RESULT", TradeChatPage, function(origin, ok, reason, text)
  if origin ~= "compose" or not page then return end
  if ok then page.Fail:Hide() return end
  local note
  -- NO_ECHO arrives after the box was cleared: give the text back, never over a newer draft (AD-12 6.1).
  if reason == "NO_ECHO" and text then
    if (page.Box:GetText() or "") == "" then
      page.Box:SetText(text)
      page.Box:SetCursorPosition(#text)
      updateCounter(page)
    else
      note = "Press Up to get your message back."
    end
  end
  showFail(page, reason, note)
end)
ns.Bus:Register("TCUI_SETTINGS_CHANGED", TradeChatPage, function(path)
  if not page then return end
  if path == "tradeChat.bufferSize" or path == "*" then
    if page.rendered then render(page) end
  end
  if path == "senderMode" or path == "*" then refreshCompose(page) end
  if path == "tradeChat.unreadDot" and not dotEnabled() then clearDot() end
end)

----------------------------------------------------------------------
-- Shift-click link insertion (AD-01 R4): hook ChatFrameUtil.InsertLink, NOT ChatEdit_InsertLink.
-- Inserts ONLY when our compose box is visible and focused.
----------------------------------------------------------------------
local function onInsertLink(link)
  local box = composeBox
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
  MW.RegisterPage("TRADE_CHAT", function(container) return buildPage(container) end)
end
