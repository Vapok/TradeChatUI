-- UI/WhispersPage.lua: "Whispers" tab (AD-09 3.8, Addendum A.4/A.5, UX 14.2-14.5; TCUI-023).
-- Page shell, thread list, empty state, thread view (header, listing bar, scrollback), reply bar, and the Invite,
-- Snooze and Close actions. Memory only: nothing about a whisper is saved, so drafts and failure lines last for the session at most.
-- The list holds thread KEYS; the log holds the shown thread's messages and drops them when its DataProvider is
-- replaced. Events are handled while the page is hidden too.
local addonName, ns = ...

local W = ns.W
local C = W.C

local WhispersPage = {}
ns.WhispersPage = WhispersPage

local AGE_TICK = 30
local DEFAULT_W, DEFAULT_H = 976, 500
local TITLE_X = 2
local CHAT_ICON = "Interface\\ChatFrame\\UI-ChatIcon-Chat-Up"
local NATIVE_LINE = "Your normal chat still shows every whisper."
local NOTE_LINE = "Your normal chat still shows every whisper"
local NEUTRAL_NAME = { 0.910, 0.851, 0.690 }   -- #E8D9B0: class unknown
local WHISPER_PINK = { r = 1, g = 0.502, b = 1 }   -- #FF80FF, when the chat settings cannot be read
local FEED_ACCENT = { 0.424, 0.706, 0.910 }        -- #6CB4E8
local BUBBLE_SHARE, BUBBLE_INDENT = 0.86, 0.14
local ROW_CHROME = 26                              -- meta line and padding around a message body
local LINE_MIN = 12
local FAIL_CHROME = 10                             -- padding around a failure line
local FAIL_MAX = 5                                 -- failure lines kept per thread
local FAIL_RGB = { 1, 0.416, 0.353 }               -- #FF6A5A
local MAX_VISIBLE = 255
local BACK_LINE = "Your message is back in the reply box."
local UP_LINE = "Press Up to get your message back."
local NO_ROOM_LINE = "No room left in this reply for that link."
local PROBLEMS = {
  EMPTY = "Type a message first.",
  TOO_LONG = "The message is over 255 characters.",
  TOO_MANY_BYTES = "The message has too much link data to send.",
}

local PILLS = {
  SNOOZED = { label = "Snoozed", rgb = { 0.663, 0.612, 0.510 }, why = "You snoozed this player." },
  FEED = { label = "From Feed", short = "Feed", rgb = FEED_ACCENT,
    why = "They have a listing in your Feed" },
  TRADE = { label = "Trade", rgb = { 1, 0.690, 0.627 }, why = "First whispered shortly after your ad" },
}
WhispersPage.PILLS = PILLS

local page          -- built page frame (nil until first shown)
local selectedKey   -- held by thread key, never by row index, so a re-sort cannot move it
local drafts = {}   -- thread key -> unsent reply text
local failures = {} -- thread key -> { { d = "fail", x = line, after = message|nil }, ... }, oldest first
local sending       -- { key, failed } while our Send call is on the stack

----------------------------------------------------------------------
-- Pure helpers (unit-testable)
----------------------------------------------------------------------
-- Geometry of UX 14.2 for a page of w x h. hasContext: the thread has a listing bar above the log.
function WhispersPage.Layout(w, h, hasContext)
  w = (tonumber(w) or 0) > 0 and w or DEFAULT_W
  h = (tonumber(h) or 0) > 0 and h or DEFAULT_H
  local compact = w < 800 or h < 360
  local L = {
    compact = compact,
    headerInset = ns.MainWindow and ns.MainWindow.HEADER_INSET or 35,
    headerH = compact and 28 or 44,
    bodyTop = compact and 34 or 52,
    showNote = not compact,
    listW = math.max(212, math.min(300, math.floor(w * 0.30))),
    rowH = compact and 46 or 56,
    gap = compact and 8 or 10,
    threadH = compact and 26 or 34,
    buttonH = compact and 24 or 26,
    ctxH = compact and 22 or 28,
    stackGap = compact and 4 or 6,
    composeH = compact and 30 or 34,
    sendW = compact and 70 or 82,
    actionsW = compact and 220 or 246,   -- header room for Invite, Snooze and Close
  }
  L.listH = h - L.bodyTop
  L.viewX = L.listW + L.gap
  L.viewW = w - L.viewX
  L.ctxTop = L.threadH + 4
  L.logTop = hasContext and (L.ctxTop + L.ctxH + L.stackGap) or L.ctxTop
  L.logBottom = L.composeH + L.stackGap
  L.logH = L.listH - L.logTop - L.logBottom
  return L
end

-- One pill at most: Snoozed > From Feed > Trade. Returns a PILLS key or nil.
function WhispersPage.PillKind(tag, snoozed)
  if snoozed then return "SNOOZED" end
  if tag == "FEED" or tag == "TRADE" then return tag end
  return nil
end

-- One-line preview of the newest message; mine starts "You: ". Links show as their [Name].
function WhispersPage.Snippet(thread)
  local msgs = thread and thread.msgs
  local last = msgs and msgs[#msgs]
  if not last then return "" end
  local text = ns.Util.PlainText(last.x):gsub("[\r\n]+", " ")
  if last.d == "out" then return "You: " .. text end
  return text
end

-- What one list row shows. now = monotonic seconds.
function WhispersPage.RowModel(thread, now, snoozed, compact)
  local kind = WhispersPage.PillKind(thread.tag, snoozed)
  local pill = kind and PILLS[kind]
  local unread = thread.unread or 0
  return {
    key = thread.key,
    name = thread.name,
    class = thread.class,
    age = ns.Whispers.Age((now or 0) - (thread.lastAt or 0)),
    snippet = WhispersPage.Snippet(thread),
    pill = kind,
    pillText = pill and (compact and pill.short or pill.label) or nil,
    unread = unread,
    muted = snoozed and true or false,
    bright = unread > 0 and not snoozed,
  }
end

-- The selection stays while its thread exists. A removed one moves to the newest thread. With none selected, the
-- newest is taken only once the page is on screen.
function WhispersPage.PickSelection(list, selected, shown)
  if selected then
    for i = 1, #list do
      if list[i].key == selected then return selected end
    end
  elseif not shown then
    return nil
  end
  return list[1] and list[1].key or nil
end

function WhispersPage.MetaText(threads, unread)
  return string.format("%d %s \194\183 %s unread", threads, threads == 1 and "thread" or "threads",
    unread > 99 and "99+" or tostring(unread))
end

function WhispersPage.EmptyText(minutes)
  return string.format("Whispers you send or receive appear here from anywhere, one thread per player. Threads are "
    .. "kept in memory only. Outside a city, a thread closes after %d minutes without a message.",
    tonumber(minutes) or 15)
end

-- list is newest first (Model:List). The first thread with unread that is not snoozed, else nil.
function WhispersPage.NewestUnread(list, isSnoozed)
  for i = 1, #list do
    local t = list[i]
    if (t.unread or 0) > 0 and not (isSnoozed and isSnoozed(t.key)) then return t.key end
  end
  return nil
end

function WhispersPage.JumpLabel(n)
  return "Jump to latest (" .. (n > 99 and "99+" or tostring(n)) .. " new)"
end

-- stick: the log was at its end (or could not scroll) BEFORE the rows were added.
-- Returns follow, and the new "Jump to latest" count.
function WhispersPage.FollowDecision(stick, count, added)
  if stick then return true, 0 end
  return false, (count or 0) + (added or 0)
end

function WhispersPage.ActivityText(thread, now)
  if not (thread and thread.msgs and #thread.msgs > 0) then return "" end
  local age = ns.Whispers.Age((now or 0) - (thread.lastAt or 0))
  if age == "now" then return "active now" end
  return "active " .. age .. " ago"
end

-- The pinned listing bar: one line of text and an age. An expired listing stays, marked.
function WhispersPage.ContextModel(ctx, expired, now)
  local raw = tostring(ctx.text or ""):gsub("[\r\n]+", " ")
  local category = type(ctx.category) == "string" and ctx.category ~= "" and ctx.category or nil
  if category then category = category:sub(1, 1):upper() .. category:sub(2):lower() end
  local right = ""
  if ctx.at then
    local age = ns.Whispers.Age((now or 0) - ctx.at)
    right = age == "now" and "just now" or (age .. " ago")
  end
  if expired then right = right == "" and "(expired)" or (right .. " (expired)") end
  return {
    line = category and (category .. " \194\183 " .. raw) or raw,   -- links stay live
    title = category or "Listing",
    full = ns.Util.PlainText(raw),
    right = right,
    expired = expired and true or false,
  }
end

-- Reply box state: visible length, why it cannot be sent (nil when it can) and the counter's colour token.
function WhispersPage.ComposeState(text)
  local t = ns.Util.Trim(type(text) == "string" and text or "")
  local n = ns.Util.VisibleLen(t)
  local problem
  if t == "" then problem = "EMPTY"
  elseif n > MAX_VISIBLE then problem = "TOO_LONG"
  elseif not ns.Util.FitsChatBytes(t) then problem = "TOO_MANY_BYTES" end
  local token = "positive"
  if problem == "TOO_LONG" or problem == "TOO_MANY_BYTES" then token = "negative"
  elseif n > 200 then token = "warning" end
  return n, problem, token
end

----------------------------------------------------------------------
-- State
----------------------------------------------------------------------
local function model()
  return ns.WhisperIO and ns.WhisperIO.Model() or nil
end

-- Read live: the snooze is never copied into a thread, and a lapsed one no longer counts.
function WhispersPage.IsSnoozed(key)
  local c = ns.C and ns.C()
  local expiry = c and c.snoozes and c.snoozes[key]
  return type(expiry) == "number" and expiry > ns.Now()
end

local function pageVisible()
  return page and page:IsVisible() and true or false
end

function WhispersPage.Selected()
  return selectedKey
end

-- The unsent reply of a thread. The box is authoritative for the thread it is showing.
function WhispersPage.Draft(key)
  if page and key and page.boxKey == key then return page.Box:GetText() or "" end
  return key and drafts[key] or ""
end

local lastUnread = 0

-- The one place that totals unread; it runs while the page is hidden. The launcher is told a number only, on change.
local function updateBadge(m)
  local total = m:UnreadTotal(WhispersPage.IsSnoozed)
  local MW = ns.MainWindow
  if MW and MW.SetTabCount then MW.SetTabCount("WHISPERS", total, total) end
  if total ~= lastUnread then
    lastUnread = total
    ns.Bus:Fire("TCUI_WHISPER_UNREAD", total)
  end
  return total
end

----------------------------------------------------------------------
-- Rows
----------------------------------------------------------------------
local function nameColor(class)
  local tbl = rawget(_G, "RAID_CLASS_COLORS")
  local c = tbl and class and tbl[class]
  if type(c) == "table" and type(c.r) == "number" then return c.r, c.g, c.b end
  return NEUTRAL_NAME[1], NEUTRAL_NAME[2], NEUTRAL_NAME[3]
end

local function pressRow(row, down)
  local d = down and 1 or 0
  row.Content:ClearAllPoints()
  row.Content:SetPoint("TOPLEFT", row, "TOPLEFT", d, -d)
  row.Content:SetPoint("BOTTOMRIGHT", row, "BOTTOMRIGHT", d, -d)
end

-- Hover swaps the age for the close button.
local function showRowClose(row, on)
  row.Close:SetShown(on)
  row.Age:SetShown(not on)
end

-- The close button takes the mouse from its row, so "left" means outside the whole row.
local function overRow(row)
  return row.IsMouseOver and row:IsMouseOver() and true or false
end

local function buildRow(row)
  W.RowArt(row, { wash = false })

  row.Wash = row:CreateTexture(nil, "BACKGROUND")
  row.Wash:SetAllPoints()
  row.Wash:SetColorTexture(0.91, 0.73, 0.23, 0.16)
  row.Line = row:CreateTexture(nil, "ARTWORK")
  row.Line:SetColorTexture(C.gold[1], C.gold[2], C.gold[3], 0.75)
  row.Line:SetHeight(2)
  row.Line:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 8, 1)
  row.Line:SetPoint("BOTTOMRIGHT", row, "BOTTOMRIGHT", -8, 1)

  local box = CreateFrame("Frame", nil, row)
  row.Content = box
  pressRow(row, false)

  row.Age = W.Text(box, "caption", "", "RIGHT", "textMuted")
  row.Name = W.Text(box, "heading", "", "LEFT")
  row.Name:SetWordWrap(false)
  row.Pill = W.RoundedPill(box, 15)
  row.Badge = W.CountBadge(box)
  row.Snippet = W.Text(box, "caption", "", "LEFT", "textMuted")
  row.Snippet:SetWordWrap(false)

  local close = W.CloseButton(box, function() WhispersPage.AskClose(row.key) end)
  close:SetSize(15, 15)
  close.X:SetSize(9, 9)
  close:Hide()
  W.AttachTooltip(close, "Close thread", nil, "ANCHOR_RIGHT")
  close:HookScript("OnLeave", function()
    if overRow(row) then return end
    row:SetHover(false)
    showRowClose(row, false)
  end)
  row.Close = close

  row:SetScript("OnClick", function(self) WhispersPage.Select(self.key) end)
  row:SetScript("OnMouseDown", function(self) pressRow(self, true) end)
  row:SetScript("OnMouseUp", function(self) pressRow(self, false) end)
  row:HookScript("OnEnter", function(self)
    showRowClose(self, true)
    if not (self.why and GameTooltip) then return end
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:SetText(self.whyTitle, 1, 0.82, 0)
    GameTooltip:AddLine(self.why, 0.95, 0.9, 0.81, true)
    GameTooltip:Show()
  end)
  row:HookScript("OnLeave", function(self)
    if overRow(self) then
      self:SetHover(true)
    else
      showRowClose(self, false)
    end
    if GameTooltip then GameTooltip:Hide() end
  end)
end

local function markSelected(row)
  local on = row.key ~= nil and row.key == selectedKey
  row.Wash:SetShown(on)
  row.Line:SetShown(on)
end

local function paintRow(row)
  local m = model()
  local thread = m and row.key and m:Get(row.key)
  if not thread then return end
  local compact = page and page.compact
  local r = WhispersPage.RowModel(thread, ns.Clock(), WhispersPage.IsSnoozed(row.key), compact)
  local y1, y2 = compact and -6 or -10, compact and 6 or 9

  row.Age:ClearAllPoints()
  row.Age:SetPoint("TOPRIGHT", row.Content, "TOPRIGHT", -8, y1)
  row.Age:SetText(r.age)
  row.Close:ClearAllPoints()
  row.Close:SetPoint("TOPRIGHT", row.Content, "TOPRIGHT", -8, y1)
  row.Name:ClearAllPoints()
  row.Name:SetPoint("TOPLEFT", row.Content, "TOPLEFT", 9, y1)
  row.Name:SetPoint("RIGHT", row.Age, "LEFT", -6, 0)
  row.Name:SetText(r.name)
  local cr, cg, cb = nameColor(r.class)
  row.Name:SetTextColor(cr, cg, cb, 1)
  row.Name:SetAlpha(r.muted and 0.55 or 1)

  local pill = r.pill and PILLS[r.pill]
  row.why, row.whyTitle = pill and pill.why or nil, pill and pill.label or nil
  if pill then
    local c = pill.rgb
    row.Pill:Set(r.pillText, { c[1], c[2], c[3], 0.14 }, c, c)
    row.Pill:ClearAllPoints()
    row.Pill:SetPoint("BOTTOMLEFT", row.Content, "BOTTOMLEFT", 9, y2 - 2)
    row.Pill:Show()
  else
    row.Pill:Hide()
  end

  row.Badge:ClearAllPoints()
  row.Badge:SetPoint("BOTTOMRIGHT", row.Content, "BOTTOMRIGHT", -8, y2 - 2)
  row.Badge:SetCount(r.unread, not r.muted, false)

  row.Snippet:ClearAllPoints()
  if pill then
    row.Snippet:SetPoint("LEFT", row.Pill, "RIGHT", 5, 0)
  else
    row.Snippet:SetPoint("BOTTOMLEFT", row.Content, "BOTTOMLEFT", 9, y2)
  end
  if r.unread > 0 then
    row.Snippet:SetPoint("RIGHT", row.Badge, "LEFT", -5, 0)
  else
    row.Snippet:SetPoint("RIGHT", row.Content, "RIGHT", -8, 0)
  end
  row.Snippet:SetText(r.snippet)
  W.SetColor(row.Snippet, r.bright and "text" or "textMuted")

  markSelected(row)
end

-- A released row keeps no words from a thread.
local function resetRow(row)
  row.key, row.why, row.whyTitle = nil, nil, nil
  if row.Content then
    row.Name:SetText("")
    row.Snippet:SetText("")
    showRowClose(row, false)
    pressRow(row, false)
  end
end

local function forEachRow(p, fn)
  if p.ScrollBox.ForEachFrame then p.ScrollBox:ForEachFrame(fn) end
end

----------------------------------------------------------------------
-- Links (TCUI-021): hover only through the shared allowlisted helper; SetItemRef on click only.
----------------------------------------------------------------------
local function linkEnter(self, link)
  W.ShowLinkTooltip(self, "ANCHOR_CURSOR", link)
end

local function linkLeave()
  if GameTooltip then GameTooltip:Hide() end
end

local function enableLinks(f)
  f:EnableMouse(true)
  f:SetHyperlinksEnabled(true)
  f:SetScript("OnHyperlinkEnter", linkEnter)
  f:SetScript("OnHyperlinkLeave", linkLeave)
  f:SetScript("OnHyperlinkClick", function(_, link, text, button)
    local setItemRef = rawget(_G, "SetItemRef")
    if setItemRef then pcall(setItemRef, link, text, button, rawget(_G, "DEFAULT_CHAT_FRAME")) end
  end)
end

----------------------------------------------------------------------
-- Scrollback
----------------------------------------------------------------------
local heights = {}   -- thread key -> { [message] = row height } for the current text width

-- The player's own whisper colours, read live so chat settings apply.
local function whisperColor(dir)
  local info = rawget(_G, "ChatTypeInfo")
  local c = info and info[dir == "out" and "WHISPER_INFORM" or "WHISPER"]
  if type(c) ~= "table" or type(c.r) ~= "number" then c = WHISPER_PINK end
  return c.r, c.g, c.b
end

local function chatFont(fs)
  local fo = rawget(_G, "ChatFontNormal")
  if fo then fs:SetFontObject(fo) end
  fs:SetJustifyH("LEFT")
  fs:SetJustifyV("TOP")
  fs:SetWordWrap(true)
  fs:SetNonSpaceWrap(true)
end

-- Measured on one hidden FontString, once per message and width.
local function messageHeight(p, msg)
  local key = p.logKey or ""
  local cache = heights[key]
  if not cache then
    cache = {}
    heights[key] = cache
  end
  local h = cache[msg]
  if not h then
    local fs = p.Measure
    fs:SetWidth(p.textW)
    fs:SetText(msg.x)
    h = math.max(LINE_MIN, math.ceil(fs:GetStringHeight() or 0)) + (msg.d == "fail" and FAIL_CHROME or ROW_CHROME)
    fs:SetText("")
    cache[msg] = h
  end
  return h
end

local function buildMessage(row)
  row.Wash = row:CreateTexture(nil, "BACKGROUND")
  row.Wash:SetColorTexture(0.91, 0.73, 0.23, 0.09)
  row.Bar = row:CreateTexture(nil, "ARTWORK")
  row.Bar:SetWidth(2)
  row.Bar:SetPoint("TOPLEFT", row, "TOPLEFT", 8, -2)
  row.Bar:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 8, 2)
  row.Who = W.Text(row, "micro", "", "LEFT")
  row.Time = W.Text(row, "caption", "", "LEFT", "textMuted")
  row.Time:SetPoint("LEFT", row.Who, "RIGHT", 6, 0)
  row.Body = row:CreateFontString(nil, "OVERLAY")
  chatFont(row.Body)
  enableLinks(row)
end

-- Incoming sits left with a class-colour bar; mine is indented with a warm wash and says "You".
local function paintMessage(p, row, msg)
  if msg.d == "fail" then
    row.Wash:Hide()
    row.Bar:Hide()
    row.Who:SetText("")
    row.Time:SetText("")
    row.Body:ClearAllPoints()
    row.Body:SetPoint("TOPLEFT", row, "TOPLEFT", 16, -4)
    row.Body:SetWidth(p.textW)
    row.Body:SetText(msg.x)
    row.Body:SetTextColor(FAIL_RGB[1], FAIL_RGB[2], FAIL_RGB[3], 1)
    return
  end
  local mine = msg.d == "out"
  local indent = mine and math.floor(p.rowW * BUBBLE_INDENT) or 8
  local thread = p.logThread
  local r, g, b = nameColor(thread and thread.class)

  row.Wash:ClearAllPoints()
  row.Wash:SetPoint("TOPLEFT", row, "TOPLEFT", indent, -1)
  row.Wash:SetPoint("BOTTOMRIGHT", row, "BOTTOMRIGHT", -4, 1)
  row.Wash:SetShown(mine)
  row.Bar:SetColorTexture(r, g, b, 1)
  row.Bar:SetShown(not mine)

  row.Who:ClearAllPoints()
  row.Who:SetPoint("TOPLEFT", row, "TOPLEFT", indent + 8, -4)
  if mine then
    row.Who:SetText("You")
    W.SetColor(row.Who, "gold")
  else
    row.Who:SetText(thread and thread.name or "")
    row.Who:SetTextColor(r, g, b, 1)
  end
  local dateFn = rawget(_G, "date") or (os and os.date)
  row.Time:SetText(dateFn and msg.t and dateFn("%H:%M", msg.t) or "")

  row.Body:ClearAllPoints()
  row.Body:SetPoint("TOPLEFT", row, "TOPLEFT", indent + 8, -20)
  row.Body:SetWidth(p.textW)
  row.Body:SetText(msg.x)
  local cr, cg, cb = whisperColor(msg.d)
  row.Body:SetTextColor(cr, cg, cb, 1)
end

local function resetMessage(row)
  if row.Body then
    row.Who:SetText("")
    row.Time:SetText("")
    row.Body:SetText("")
  end
end

local function logAtEnd(p)
  return (p.Log:IsAtEnd() or not p.Log:HasScrollableExtent()) and true or false
end

local function scrollLogToEnd(p)
  local constants = rawget(_G, "ScrollBoxConstants")
  p.Log:ScrollToEnd(constants and constants.NoScrollInterpolation)
end

local function updateJump(p)
  local n = p.newCount or 0
  if n > 0 then
    p.Jump:SetText(WhispersPage.JumpLabel(n))
    p.Jump:Show()
  else
    p.Jump:Hide()
  end
end

-- A thread is read only when selected, on screen and scrolled to its newest message.
local function markRead(p)
  local m = model()
  if not (m and selectedKey and p.logKey == selectedKey and pageVisible() and logAtEnd(p)) then return end
  if not m:MarkRead(selectedKey) then return end
  p.Meta:SetText(WhispersPage.MetaText(m.count, updateBadge(m)))
  forEachRow(p, paintRow)
end

-- The thread's messages with its failure lines, each after the message that was newest when the send failed.
-- A line whose message was dropped by the cap goes with it.
local function logRecords(thread)
  if not thread then return {} end
  local lines = failures[thread.key]
  if not lines then return thread.msgs end
  local out, kept = {}, {}
  local function after(msg)
    for i = 1, #lines do
      if lines[i].after == msg then
        out[#out + 1] = lines[i]
        kept[#kept + 1] = lines[i]
      end
    end
  end
  after(nil)
  for i = 1, #thread.msgs do
    out[#out + 1] = thread.msgs[i]
    after(thread.msgs[i])
  end
  failures[thread.key] = kept[1] and kept or nil
  return out
end

local function newLog(p, msgs)
  local dp = CreateDataProvider()
  p.items = {}
  for i = 1, #msgs do
    local data = { msg = msgs[i] }
    p.items[i] = data
    dp:Insert(data)
  end
  p.provider = dp
  local constants = rawget(_G, "ScrollBoxConstants")
  p.Log:SetDataProvider(dp, constants and constants.RetainScrollPosition)
end

-- Appends in place, so a reader scrolled up is not moved. Returns how many messages arrived.
local function appendLog(p, msgs)
  local items = p.items
  local cache = heights[p.logKey or ""]
  local keep = {}
  for i = 1, #msgs do keep[msgs[i]] = true end
  for i = #items, 1, -1 do   -- the message and failure-line caps drop the oldest
    if not keep[items[i].msg] then
      local data = table.remove(items, i)
      if cache then cache[data.msg] = nil end
      p.provider:Remove(data)
    end
  end
  local added = 0
  for i = #items + 1, #msgs do
    local data = { msg = msgs[i] }
    items[i] = data
    p.provider:Insert(data)
    added = added + 1
  end
  return added
end

-- stick: logAtEnd() taken before anything on the page changed.
local function refreshLog(p, thread, stick)
  local same = thread ~= nil and thread == p.logThread
  local resized = p.textW ~= p.builtW
  local added = 0
  p.busy = true   -- scroll callbacks during the update describe a half-built log
  if resized then
    heights = {}
    p.builtW = p.textW
  end
  local drop = p.dropLog   -- a purge: pooled rows must hold no message, so start a new provider
  p.dropLog = nil
  if same and not resized and not drop then
    added = appendLog(p, logRecords(thread))
  elseif drop or resized or thread ~= p.logThread or not p.provider then
    p.logThread, p.logKey = thread, thread and thread.key or nil
    newLog(p, logRecords(thread))
  end
  local follow, count = WhispersPage.FollowDecision(stick or not same, p.newCount, added)
  p.newCount = count
  if follow then scrollLogToEnd(p) end
  p.busy = false
  updateJump(p)
end

local function onLogScroll(p)
  if p.busy or not logAtEnd(p) then return end
  p.newCount = 0
  updateJump(p)
  markRead(p)
end

----------------------------------------------------------------------
-- Header and listing bar
----------------------------------------------------------------------
local function paintHeader(p, thread)
  local L = p.layout
  local kind = thread and WhispersPage.PillKind(thread.tag, WhispersPage.IsSnoozed(thread.key))
  local pill = kind and PILLS[kind]
  if pill then
    local c = pill.rgb
    p.ThreadPill:Set(pill.label, { c[1], c[2], c[3], 0.14 }, c, c)
    p.ThreadPill:Show()
  else
    p.ThreadPill:Hide()
  end

  -- the name truncates first, so the pill stays clear of the buttons
  local name = p.ThreadName
  name:SetWidth(0)
  name:SetText(thread and thread.name or "")
  local room = L.viewW - L.actionsW - 8 - (pill and (p.ThreadPill:GetWidth() or 0) + 8 or 0)
  local wanted = name.GetUnboundedStringWidth and name:GetUnboundedStringWidth() or name:GetStringWidth() or 0
  name:SetWidth(math.max(1, math.min(math.ceil(wanted), room)))
  local r, g, b = nameColor(thread and thread.class)
  name:SetTextColor(r, g, b, 1)

  p.ThreadMeta:ClearAllPoints()
  p.ThreadMeta:SetPoint("LEFT", pill and p.ThreadPill or name, "RIGHT", 8, 0)
  p.ThreadMeta:SetPoint("RIGHT", p.Actions, "LEFT", -8, 0)
  p.ThreadMeta:SetText(WhispersPage.ActivityText(thread, ns.Clock()))
  p.ThreadMeta:SetShown(not L.compact)

  if thread then
    local can, why = ns.WhisperIO.CanInvite(thread.name)
    p.Invite.why = why
    p.Invite:SetEnabled(can)
    p.Snooze:SetText(WhispersPage.IsSnoozed(thread.key) and "Unsnooze" or "Snooze")
  end
end

local function paintContext(p, thread)
  local bar = p.ContextBar
  local now = ns.Clock()
  local state = thread and model():ContextState(thread, now) or "NONE"
  if state == "NONE" then
    bar.full, bar.title = nil, nil
    bar.Text:SetText("")
    bar.Age:SetText("")
    bar:Hide()
    return
  end
  local c = WhispersPage.ContextModel(thread.ctx, state == "EXPIRED", now)
  bar.full, bar.title = c.full, c.title
  local accent = c.expired and C.textMuted or FEED_ACCENT
  bar.Band:SetColorTexture(accent[1], accent[2], accent[3], c.expired and 0.07 or 0.12)
  bar.Accent:SetColorTexture(accent[1], accent[2], accent[3], 1)
  bar.Text:SetText(c.line)
  W.SetColor(bar.Text, c.expired and "textMuted" or "text")
  bar.Age:SetText(c.right)
  bar:Show()
end

----------------------------------------------------------------------
-- Reply bar
----------------------------------------------------------------------
local function updateCompose(p)
  local n, problem, token = WhispersPage.ComposeState(p.Box:GetText())
  p.Counter:SetText(n .. " / " .. MAX_VISIBLE)
  W.SetColor(p.Counter, token)
  p.problem, p.canSend = problem, problem == nil
  p.Send:SetEnabled(p.canSend)
end

local function setReply(p, text)
  p.Box:SetText(text)
  p.Box:SetCursorPosition(#text)
  updateCompose(p)
end

-- Keeps the box text under its thread. A thread that no longer exists keeps nothing.
local function saveDraft(p)
  local key = p and p.boxKey
  if not key then return end
  local m = model()
  local text = p.Box:GetText() or ""
  drafts[key] = (m and m:Get(key) and text ~= "") and text or nil
end

-- Points the reply box at a thread, swapping drafts when the thread changes.
local function bindReply(p, thread)
  local key = thread and thread.key or nil
  if key == p.boxKey then return end
  saveDraft(p)
  p.boxKey, p.recall = key, nil
  if p.Box.Placeholder then p.Box.Placeholder:SetText(thread and ("Reply to " .. thread.name .. "...") or "") end
  setReply(p, key and drafts[key] or "")
end

-- Writes the one line for a failed send and puts the text back where it cannot replace anything newer.
local function noteFailure(key, msg, text)
  local m = model()
  local thread = m and key and m:Get(key)
  if not thread then return end
  local line = msg or "Not delivered."
  if not line:find("[%.!%?]$") then line = line .. "." end
  if text and text ~= "" then
    local current = ns.Util.Trim(WhispersPage.Draft(key))
    if current == "" then
      if page and page.boxKey == key then setReply(page, text) else drafts[key] = text end
      line = line .. " " .. BACK_LINE
    elseif current == text then
      line = line .. " " .. BACK_LINE
    else
      line = line .. " " .. UP_LINE
    end
  end
  local lines = failures[key] or {}
  failures[key] = lines
  lines[#lines + 1] = { d = "fail", x = line, after = thread.msgs[#thread.msgs] }
  while #lines > FAIL_MAX do table.remove(lines, 1) end
end

-- Only from Enter or the Send click. The box is cleared only once the send is on its way.
local function doSend(p)
  local m = model()
  local thread = m and p.boxKey and m:Get(p.boxKey)
  if not thread then return end
  local text = p.Box:GetText() or ""
  if select(2, WhispersPage.ComposeState(text)) then return end
  local key = thread.key
  local call = { key = key }
  sending = call
  local ok, _, msg = ns.WhisperIO.Send(thread.name, text)
  sending = nil
  if ok then
    drafts[key], p.recall = nil, nil
    setReply(p, "")
    p.Box:ClearFocus()
    return
  end
  -- a failure raised by the call has already written its line through TCUI_WHISPER_SEND_RESULT
  if not call.failed then noteFailure(key, msg, ns.Util.Trim(text)) end
  WhispersPage.Sync()
end

-- Up and Down walk this thread's sent replies; Down past the newest returns what was being typed.
local function recallSent(p, arrow)
  local m = model()
  local thread = m and p.boxKey and m:Get(p.boxKey)
  local sent = thread and thread.sent
  if not (sent and #sent > 0) then return end
  local r = p.recall
  local text
  if arrow == "UP" then
    if not r or r.index > #sent then
      r = { index = #sent + 1, stash = p.Box:GetText() or "" }
      p.recall = r
    end
    if r.index <= 1 then return end
    r.index = r.index - 1
    text = sent[r.index]
  elseif arrow == "DOWN" then
    if not r or r.index > #sent then return end
    r.index = r.index + 1
    text = sent[r.index] or r.stash
  end
  if text then setReply(p, text) end
end

local function buildCompose(p)
  local bar = p.ComposeBar
  local send = W.Button(bar, "Send", "primary", 82, 34)
  send:SetPoint("BOTTOMRIGHT", bar, "BOTTOMRIGHT", 0, 0)
  if send.SetMotionScriptsWhileDisabled then send:SetMotionScriptsWhileDisabled(true) end
  p.Send = send

  -- no visible or byte limit on the box: over-limit text must show as over limit, never be cut
  local box = W.EditBox(bar, 200, 34, "Reply...")
  box:SetPoint("BOTTOMLEFT", bar, "BOTTOMLEFT", 0, 0)
  box:SetPoint("BOTTOMRIGHT", send, "BOTTOMLEFT", -6, 0)
  box:SetTextInsets(8, 70, 0, 0)
  if box.SetAltArrowKeyMode then box:SetAltArrowKeyMode(false) end
  p.Box = box
  p.Counter = W.Text(box, "caption", "", "RIGHT", "positive")
  p.Counter:SetPoint("BOTTOMRIGHT", box, "BOTTOMRIGHT", -8, 4)

  box:SetScript("OnEnterPressed", function() doSend(p) end)
  box:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
  box:SetScript("OnArrowPressed", function(_, arrow) recallSent(p, arrow) end)
  box:HookScript("OnTextChanged", function() updateCompose(p) end)
  send:SetScript("OnClick", function() doSend(p) end)
  W.AttachTooltip(send, function() return p.canSend and "Send" or "Can't send" end,
    function() return p.canSend and "" or PROBLEMS[p.problem] or "" end)
  updateCompose(p)
end

----------------------------------------------------------------------
-- Close confirmation (AD-09 3.9, AD-11): a MODAL overlay over the page. Every way out except "Close thread" is Keep.
----------------------------------------------------------------------
local function welcomeShown()
  local MW = ns.MainWindow
  local f = MW and MW.GetFrame and MW.GetFrame()
  return f and f.Tip and f.Tip:IsShown() and true or false
end

-- restore: give the reply box its focus back, but only while it still shows the thread it showed before.
local function dismissClose(p, restore)
  local d = p and p.CloseDialog
  if not (d and d.key) then return end
  local had, boxKey = d.hadFocus, d.boxKey
  d.key, d.hadFocus, d.boxKey = nil, nil, nil
  d.Body:SetText("")
  d.KeyBox:ClearFocus()
  d:Hide()
  if restore and had and boxKey and p.boxKey == boxKey and pageVisible() and not welcomeShown() then
    p.Box:SetFocus()
  end
end

-- Asks before closing a thread. It does not select it.
function WhispersPage.AskClose(key)
  local p, m = page, model()
  local thread = m and key and m:Get(key)
  if not (p and thread and pageVisible()) then return false end
  local d = p.CloseDialog
  if d.key then return false end
  if GameTooltip then GameTooltip:Hide() end
  d.key, d.boxKey, d.hadFocus = key, p.boxKey, p.Box:HasFocus() and true or false
  d.Body:SetText(thread.name .. ": the messages in this thread are deleted. A new whisper starts over.")
  d:Show()
  d.KeyBox:SetFocus()
  return true
end

local function confirmClose(p)
  local key, m = p.CloseDialog.key, model()
  dismissClose(p, false)
  if key and m and m:Close(key) then ns.Bus:Fire("TCUI_WHISPERS_CHANGED", "closed", key) end
end

local function buildCloseDialog(p)
  local host = W.Overlay(p, "MODAL", { dismissOnHide = true })
  host:SetAllPoints(p)
  local card = W.Card(host, "Close this thread?")
  card:SetSize(340, 128)
  card:SetPoint("CENTER", host, "CENTER", 0, 0)
  card:EnableMouse(true)
  W.Backing(card)
  host.Card = card
  host.Body = W.Text(card, "body", "", "LEFT", "text")
  host.Body:SetPoint("TOPLEFT", card, "TOPLEFT", 14, -36)
  host.Body:SetPoint("TOPRIGHT", card, "TOPRIGHT", -14, -36)
  host.Body:SetWordWrap(true)
  host.Ok = W.Button(card, "Close thread", "primary", 110, 24)
  host.Ok:SetPoint("BOTTOMRIGHT", card, "BOTTOMRIGHT", -14, 10)
  host.Keep = W.Button(card, "Keep", "secondary", 80, 24)
  host.Keep:SetPoint("RIGHT", host.Ok, "LEFT", -8, 0)
  host.Ok:SetScript("OnClick", function() confirmClose(p) end)
  host.Keep:SetScript("OnClick", function() dismissClose(p, true) end)

  -- invisible, only there to hear Esc: the frame is unnamed, so UISpecialFrames cannot be used
  local keys = CreateFrame("EditBox", nil, card)
  keys:SetSize(1, 1)
  keys:SetPoint("BOTTOMLEFT", card, "BOTTOMLEFT", 8, 8)
  keys:SetAutoFocus(false)
  local font = rawget(_G, "ChatFontNormal")
  if font then keys:SetFontObject(font) end
  keys:SetAlpha(0)
  keys.isOverlayInput = true
  keys:SetScript("OnEscapePressed", function() dismissClose(p, true) end)
  keys:SetScript("OnEnterPressed", function() end)
  keys:SetScript("OnTextChanged", function(self)
    if (self:GetText() or "") ~= "" then self:SetText("") end
  end)
  host.KeyBox = keys
  host:HookScript("OnHide", function(self) self.key, self.hadFocus, self.boxKey = nil, nil, nil end)
  p.CloseDialog = host
end

----------------------------------------------------------------------
-- Header actions
----------------------------------------------------------------------
local function selectedThread()
  local m = model()
  return m and selectedKey and m:Get(selectedKey) or nil
end

local function inviteTip()
  local thread = selectedThread()
  local name = thread and thread.name or "this player"
  local why = page and page.Invite.why
  if why == "SELF" then return "You can't invite yourself." end
  if why == "GROUPED" then return name .. " is already in your group." end
  if why == "NOT_ALLOWED" then return "You can't invite right now. Only a group leader or assistant can." end
  if why then return "There is no player to invite." end
  if ns.WhisperIO.INVITE_ROUTE == "DIRECT" then return "Sends " .. name .. " a group invite." end
  return "Puts /invite " .. ns.Names.ToServer(name) .. " in the chat box. Press Enter to send it."
end

-- Synchronous from the click, as the invite call requires.
local function doInvite()
  local thread = selectedThread()
  if not thread then return end
  local ok, why = ns.WhisperIO.Invite(thread.name)
  if ok then return end
  if why == "ERROR" then ns.Print("Could not invite " .. thread.name .. ".") end
  WhispersPage.Sync()   -- the group may have changed since the button was painted
end

-- Same Store calls and duration as the Feed; the "rescore" they fire repaints both pages.
local function toggleSnooze()
  local thread = selectedThread()
  if not thread then return end
  if WhispersPage.IsSnoozed(thread.key) then
    ns.Store.Unsnooze(thread.key)
  else
    ns.Store.Snooze(thread.key, ns.G().snoozeMinutes)
  end
end

local function snoozeTip()
  local thread = selectedThread()
  if thread and WhispersPage.IsSnoozed(thread.key) then
    return "Shows their Feed listings again and counts their whispers as unread."
  end
  return string.format("Hides their Feed listings and leaves their whispers out of the unread count for %d minutes.",
    (ns.G and ns.G().snoozeMinutes) or 30)
end

local function buildActions(p)
  p.CloseButton = W.Button(p.Actions, "Close", "secondary", 68, 26)
  p.CloseButton:SetPoint("TOPRIGHT", p.Actions, "TOPRIGHT", 0, 0)
  p.CloseButton:SetScript("OnClick", function() WhispersPage.AskClose(selectedKey) end)
  p.Snooze = W.Button(p.Actions, "Snooze", "secondary", 92, 26)
  p.Snooze:SetScript("OnClick", toggleSnooze)
  W.AttachTooltip(p.Snooze, function() return p.Snooze:GetText() end, snoozeTip)
  p.Invite = W.Button(p.Actions, "Invite", "secondary", 74, 26)
  if p.Invite.SetMotionScriptsWhileDisabled then p.Invite:SetMotionScriptsWhileDisabled(true) end
  p.Invite:SetScript("OnClick", doInvite)
  W.AttachTooltip(p.Invite, "Invite", inviteTip)
end

-- Widths and gaps fill Layout().actionsW exactly.
local function layoutActions(p, L)
  local gap, invite, snooze, close = 6, 74, 92, 68
  if L.compact then gap, invite, snooze, close = 4, 66, 86, 60 end
  p.Actions:SetSize(L.actionsW, L.buttonH)
  p.CloseButton:SetSize(close, L.buttonH)
  p.Snooze:SetSize(snooze, L.buttonH)
  p.Snooze:ClearAllPoints()
  p.Snooze:SetPoint("RIGHT", p.CloseButton, "LEFT", -gap, 0)
  p.Invite:SetSize(invite, L.buttonH)
  p.Invite:ClearAllPoints()
  p.Invite:SetPoint("RIGHT", p.Snooze, "LEFT", -gap, 0)
end

----------------------------------------------------------------------
-- View
----------------------------------------------------------------------
local function emptyMinutes()
  local g = ns.G and ns.G()
  return g and g.whisperExpireMinutes
end

local function applyLayout(p)
  local w, h = p:GetWidth() or 0, p:GetHeight() or 0
  local L = WhispersPage.Layout(w, h, p.ContextBar:IsShown())
  local changedRows = p.compact ~= L.compact
  p.compact, p.layout = L.compact, L
  p.rowW = L.viewW - 18   -- the log well's insets and scroll bar
  p.textW = math.max(40, math.floor(p.rowW * BUBBLE_SHARE) - 16)

  p.Toolbar:SetHeight(L.headerH)
  p.Note:SetShown(L.showNote)
  -- the title keeps its single anchor (AD-10); only the count line moves
  p.Meta:ClearAllPoints()
  if L.compact then
    p.Meta:SetPoint("LEFT", p.Title, "RIGHT", 10, 0)
  else
    p.Meta:SetPoint("TOPLEFT", p.Title, "BOTTOMLEFT", 0, -3)
  end

  p.ListWell:ClearAllPoints()
  p.ListWell:SetPoint("TOPLEFT", p, "TOPLEFT", 0, -L.bodyTop)
  p.ListWell:SetPoint("BOTTOMLEFT", p, "BOTTOMLEFT", 0, 0)
  p.ListWell:SetWidth(L.listW)
  p.View:ClearAllPoints()
  p.View:SetPoint("TOPLEFT", p, "TOPLEFT", L.viewX, -L.bodyTop)
  p.View:SetPoint("BOTTOMRIGHT", p, "BOTTOMRIGHT", 0, 0)
  p.EmptyWell:ClearAllPoints()
  p.EmptyWell:SetPoint("TOPLEFT", p, "TOPLEFT", 0, -L.bodyTop)
  p.EmptyWell:SetPoint("BOTTOMRIGHT", p, "BOTTOMRIGHT", 0, 0)

  p.ThreadHeader:SetHeight(L.threadH)
  layoutActions(p, L)
  p.ContextBar:ClearAllPoints()
  p.ContextBar:SetPoint("TOPLEFT", p.View, "TOPLEFT", 0, -L.ctxTop)
  p.ContextBar:SetPoint("TOPRIGHT", p.View, "TOPRIGHT", 0, -L.ctxTop)
  p.ContextBar:SetHeight(L.ctxH)
  p.ComposeBar:SetHeight(L.composeH)
  p.Send:SetSize(L.sendW, L.composeH)
  p.Box:SetHeight(L.composeH)
  p.LogWell:ClearAllPoints()
  p.LogWell:SetPoint("TOPLEFT", p.View, "TOPLEFT", 0, -L.logTop)
  p.LogWell:SetPoint("BOTTOMRIGHT", p.View, "BOTTOMRIGHT", 0, L.logBottom)

  p.EmptyBody:SetWidth(math.min(440, (w > 0 and w or DEFAULT_W) - 40))
  if changedRows then p.ListView:SetElementExtent(L.rowH) end
  return changedRows
end

-- Everything right of the list, for the selected thread.
local function showThread(p)
  local m = model()
  local thread = m and selectedKey and m:Get(selectedKey) or nil
  local stick = logAtEnd(p)
  paintContext(p, thread)
  applyLayout(p)   -- the log starts below the listing bar when there is one
  paintHeader(p, thread)
  bindReply(p, thread)
  if p.CloseDialog.key and p.CloseDialog.boxKey ~= p.boxKey then dismissClose(p, false) end   -- thread switched
  refreshLog(p, thread, stick)
  markRead(p)
end

local function scrollToSelected(p)
  local constants = rawget(_G, "ScrollBoxConstants")
  if not (selectedKey and p.ScrollBox.ScrollToElementDataByPredicate and constants) then return end
  local key = selectedKey
  p.ScrollBox:ScrollToElementDataByPredicate(function(data) return data.key == key end,
    constants.AlignNearest, nil, true)
end

local function replaceList(p, list)
  local dp = CreateDataProvider()
  for i = 1, #list do dp:Insert({ key = list[i].key }) end
  local constants = rawget(_G, "ScrollBoxConstants")
  p.ScrollBox:SetDataProvider(dp, constants and constants.RetainScrollPosition)
end

-- Brings selection, tab badge and (once built) the page up to date. Runs also while the page is hidden.
function WhispersPage.Sync()
  local m = model()
  if not m then return end
  local list = m:List()
  local before = selectedKey
  selectedKey = WhispersPage.PickSelection(list, selectedKey, pageVisible())
  local unread = updateBadge(m)
  local p = page
  if not p then return end

  local empty = #list == 0
  p.EmptyWell:SetShown(empty)
  p.ListWell:SetShown(not empty)
  p.View:SetShown(not empty)
  p.Meta:SetShown(not empty)
  p.Meta:SetText(WhispersPage.MetaText(#list, unread))
  p.EmptyBody:SetText(WhispersPage.EmptyText(emptyMinutes()))
  replaceList(p, list)
  showThread(p)

  local index
  for i = 1, #list do
    if list[i].key == selectedKey then index = i break end
  end
  if selectedKey ~= before or index ~= p.selectedIndex then scrollToSelected(p) end
  p.selectedIndex = index
end

function WhispersPage.Select(key)
  local m = model()
  if not (m and key and m:Get(key)) then return false end
  selectedKey = key
  if page then
    forEachRow(page, markSelected)
    showThread(page)
  end
  return true
end

-- Entry point for a click elsewhere in the addon: opens (or finds) the thread and shows this tab. Sends nothing.
-- opts = { class, guid, listing, prefill }. A prefill never replaces a draft or anything typed.
local function applyPrefill(key, text)
  if type(text) ~= "string" or text == "" then return end
  local shown = page and page.boxKey == key
  if ns.Util.Trim(WhispersPage.Draft(key)) == "" then
    if shown then setReply(page, text) else drafts[key] = text end
  end
  if shown and pageVisible() and not welcomeShown() then page.Box:SetFocus() end
end

-- Shows the window on this tab with the thread selected. The selection is set BEFORE the window shows: with Whispers
-- as the saved tab, showing first would display, and mark read, the previously selected thread.
local function reveal(key)
  local MW = ns.MainWindow
  dismissClose(page, false)
  selectedKey = key
  MW.Show()
  MW.SelectTab("WHISPERS")
  WhispersPage.Sync()
  if page then scrollToSelected(page) end
end

function WhispersPage.OpenThread(name, opts)
  local thread = ns.WhisperIO and ns.WhisperIO.Open(name, opts)
  if not (thread and ns.MainWindow) then return false end
  reveal(thread.key)
  applyPrefill(thread.key, opts and opts.prefill)
  return true
end

-- Launcher click while the dot shows. false (nothing unread) lets the caller toggle the window instead.
function WhispersPage.OpenNewestUnread()
  local m = model()
  if not (m and ns.MainWindow) then return false end
  local key = WhispersPage.NewestUnread(m:List(), WhispersPage.IsSnoozed)
  if not key then return false end
  reveal(key)
  return true
end

-- 30 s: row ages, lapsed snoozes, header age and an expiring listing, updated in place.
local function tick()
  local m = model()
  if not (m and pageVisible()) then return end
  local unread = updateBadge(m)
  page.Meta:SetText(WhispersPage.MetaText(m.count, unread))
  forEachRow(page, paintRow)
  showThread(page)
end

local function stopTicker(p)
  if p.ticker then
    p.ticker:Cancel()
    p.ticker = nil
  end
end

----------------------------------------------------------------------
-- Build
----------------------------------------------------------------------
local function buildHeader(p)
  local tb = CreateFrame("Frame", nil, p)
  tb:SetPoint("TOPLEFT", p, "TOPLEFT", 0, 0)
  tb:SetPoint("TOPRIGHT", p, "TOPRIGHT", 0, 0)
  p.Toolbar = tb
  p.Title = W.Text(tb, "title", "Whispers", "LEFT", "gold")
  p.Title:SetPoint("TOPLEFT", tb, "TOPLEFT", TITLE_X, -4)
  p.Meta = W.Text(tb, "caption", "", "LEFT", "textMuted")
  p.Note = W.Text(tb, "caption", NOTE_LINE, "RIGHT", "textMuted")
  p.Note:SetPoint("RIGHT", tb, "RIGHT", -6, 4)
  local rule = tb:CreateTexture(nil, "ARTWORK")
  rule:SetColorTexture(C.gold[1], C.gold[2], C.gold[3], 0.85)
  rule:SetHeight(1.5)
  rule:SetPoint("BOTTOMLEFT", tb, "BOTTOMLEFT", 0, 0)
  rule:SetPoint("BOTTOMRIGHT", tb, "BOTTOMRIGHT", 0, 0)
  p.Underline = rule
end

local function buildList(p)
  local well = W.Inset(p)
  p.ListWell = well
  p.ScrollBox = CreateFrame("Frame", nil, well, "WowScrollBoxList")
  p.ScrollBox:SetPoint("TOPLEFT", well, "TOPLEFT", 4, -4)
  p.ScrollBox:SetPoint("BOTTOMRIGHT", well, "BOTTOMRIGHT", -14, 4)
  p.ScrollBar = CreateFrame("EventFrame", nil, well, "MinimalScrollBar")
  p.ScrollBar:SetPoint("TOPRIGHT", well, "TOPRIGHT", -4, -6)
  p.ScrollBar:SetPoint("BOTTOMRIGHT", well, "BOTTOMRIGHT", -4, 6)

  local view = CreateScrollBoxListLinearView(0, 0, 0, 0, 0)
  view:SetElementExtent(56)
  view:SetElementInitializer("Button", function(row, data)
    if not row.Content then buildRow(row) end
    row.key = data.key
    paintRow(row)
  end)
  if view.SetElementResetter then view:SetElementResetter(resetRow) end
  ScrollUtil.InitScrollBoxListWithScrollBar(p.ScrollBox, p.ScrollBar, view)
  p.ListView = view
end

local function buildContext(bar)
  bar.Band = bar:CreateTexture(nil, "BACKGROUND")
  bar.Band:SetAllPoints()
  bar.Accent = bar:CreateTexture(nil, "ARTWORK")
  bar.Accent:SetWidth(3)
  bar.Accent:SetPoint("TOPLEFT", bar, "TOPLEFT", 0, 0)
  bar.Accent:SetPoint("BOTTOMLEFT", bar, "BOTTOMLEFT", 0, 0)
  local hair = bar:CreateTexture(nil, "BORDER")
  hair:SetColorTexture(C.gold[1], C.gold[2], C.gold[3], 0.25)
  hair:SetHeight(1)
  hair:SetPoint("BOTTOMLEFT", bar, "BOTTOMLEFT", 3, 0)
  hair:SetPoint("BOTTOMRIGHT", bar, "BOTTOMRIGHT", 0, 0)
  bar.Age = W.Text(bar, "caption", "", "RIGHT", "textMuted")
  bar.Age:SetPoint("RIGHT", bar, "RIGHT", -8, 0)
  bar.Text = W.Text(bar, "caption", "", "LEFT", "text")
  bar.Text:SetPoint("LEFT", bar, "LEFT", 10, 0)
  bar.Text:SetPoint("RIGHT", bar.Age, "LEFT", -8, 0)
  bar.Text:SetWordWrap(false)
  enableLinks(bar)
  bar:SetScript("OnEnter", function(self)
    if not (self.full and GameTooltip) then return end
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    GameTooltip:SetText(self.title, 1, 0.82, 0)
    GameTooltip:AddLine(self.full, 0.95, 0.9, 0.81, true)
    GameTooltip:Show()
  end)
  bar:SetScript("OnLeave", linkLeave)
end

local function buildLog(p)
  local well = W.Inset(p.View)
  p.LogWell = well
  p.Log = CreateFrame("Frame", nil, well, "WowScrollBoxList")
  p.Log:SetPoint("TOPLEFT", well, "TOPLEFT", 4, -4)
  p.Log:SetPoint("BOTTOMRIGHT", well, "BOTTOMRIGHT", -14, 4)
  p.LogBar = CreateFrame("EventFrame", nil, well, "MinimalScrollBar")
  p.LogBar:SetPoint("TOPRIGHT", well, "TOPRIGHT", -4, -6)
  p.LogBar:SetPoint("BOTTOMRIGHT", well, "BOTTOMRIGHT", -4, 6)
  p.Measure = well:CreateFontString(nil, "OVERLAY")
  chatFont(p.Measure)
  p.Measure:Hide()

  local view = CreateScrollBoxListLinearView()
  view:SetElementExtentCalculator(function(_, data) return messageHeight(p, data.msg) end)
  view:SetElementInitializer("Frame", function(row, data)
    if not row.Body then buildMessage(row) end
    paintMessage(p, row, data.msg)
  end)
  if view.SetElementResetter then view:SetElementResetter(resetMessage) end
  ScrollUtil.InitScrollBoxListWithScrollBar(p.Log, p.LogBar, view)

  local jump = W.Button(well, "", "secondary", 192, 26)
  jump:SetPoint("BOTTOM", well, "BOTTOM", 0, 8)
  jump:SetFrameLevel((p.Log:GetFrameLevel() or 0) + 10)
  jump:Hide()
  jump:SetScript("OnClick", function()
    scrollLogToEnd(p)
    p.newCount = 0
    updateJump(p)
    markRead(p)
  end)
  p.Jump = jump

  local events = rawget(_G, "BaseScrollBoxEvents")
  p.Log:RegisterCallback(events and events.OnScroll or "OnScroll", function() onLogScroll(p) end, p)
end

local function buildView(p)
  local v = CreateFrame("Frame", nil, p)
  p.View = v

  local head = CreateFrame("Frame", nil, v)
  head:SetPoint("TOPLEFT", v, "TOPLEFT", 0, 0)
  head:SetPoint("TOPRIGHT", v, "TOPRIGHT", 0, 0)
  p.ThreadHeader = head
  p.Actions = CreateFrame("Frame", nil, head)   -- Invite, Snooze and Close
  p.Actions:SetPoint("TOPRIGHT", head, "TOPRIGHT", 0, -4)
  buildActions(p)
  p.ThreadName = W.Text(head, "title", "", "LEFT")
  p.ThreadName:SetPoint("LEFT", head, "LEFT", 4, 0)
  p.ThreadName:SetWordWrap(false)
  p.ThreadPill = W.RoundedPill(head, 15)
  p.ThreadPill:SetPoint("LEFT", p.ThreadName, "RIGHT", 8, 0)
  p.ThreadPill:Hide()
  p.ThreadMeta = W.Text(head, "caption", "", "LEFT", "textMuted")
  p.ThreadMeta:SetWordWrap(false)

  p.ContextBar = CreateFrame("Frame", nil, v)
  p.ContextBar:Hide()
  buildContext(p.ContextBar)
  buildLog(p)
  p.ComposeBar = CreateFrame("Frame", nil, v)
  p.ComposeBar:SetPoint("BOTTOMLEFT", v, "BOTTOMLEFT", 0, 0)
  p.ComposeBar:SetPoint("BOTTOMRIGHT", v, "BOTTOMRIGHT", 0, 0)
  buildCompose(p)
end

local function buildEmpty(p)
  local well = W.Inset(p)
  p.EmptyWell = well
  local icon = well:CreateTexture(nil, "ARTWORK")
  icon:SetSize(32, 32)
  icon:SetPoint("BOTTOM", well, "CENTER", 0, 36)
  W.SafeIcon(icon, CHAT_ICON)
  p.EmptyIcon = icon
  p.EmptyTitle = W.Text(well, "title", "No whispers yet", "CENTER", "gold")
  p.EmptyTitle:SetPoint("TOP", icon, "BOTTOM", 0, -8)
  p.EmptyBody = W.Text(well, "body", "", "CENTER", "text")
  p.EmptyBody:SetWordWrap(true)
  p.EmptyBody:SetPoint("TOP", p.EmptyTitle, "BOTTOM", 0, -8)
  p.EmptyNative = W.Text(well, "caption", NATIVE_LINE, "CENTER", "textMuted")
  p.EmptyNative:SetPoint("TOP", p.EmptyBody, "BOTTOM", 0, -12)
end

local function buildPage(container)
  local p = CreateFrame("Frame", nil, container)
  p.items, p.newCount = {}, 0
  -- True only while the log shows the selected thread at its newest message.
  p.IsAtEnd = function()
    return p.logKey ~= nil and p.logKey == selectedKey and logAtEnd(p)
  end
  buildHeader(p)
  buildList(p)
  buildView(p)
  buildEmpty(p)
  buildCloseDialog(p)
  applyLayout(p)

  p:SetScript("OnSizeChanged", function(self)
    local stick = logAtEnd(self)
    if applyLayout(self) then WhispersPage.Sync() end
    showThread(self)   -- re-wraps the messages when the width changed
    if stick then scrollLogToEnd(self) end
  end)
  p:SetScript("OnShow", function(self)
    applyLayout(self)
    WhispersPage.Sync()
    if not self.ticker and C_Timer and C_Timer.NewTicker then
      self.ticker = C_Timer.NewTicker(AGE_TICK, tick)
    end
  end)
  -- Invite depends on who is in the group
  p:RegisterEvent("GROUP_ROSTER_UPDATE")
  p:SetScript("OnEvent", function(self)
    if pageVisible() then paintHeader(self, selectedThread()) end
  end)
  p:SetScript("OnHide", function(self)
    dismissClose(self, false)
    stopTicker(self)
    saveDraft(self)
    self.Box:ClearFocus()
  end)
  function p:OnTabHidden()
    dismissClose(self, false)
    saveDraft(self)
    self.Box:ClearFocus()
  end
  -- MainWindow hook: the page is visible by now, so a first selection can be made.
  function p:OnTabShown()
    applyLayout(self)
    WhispersPage.Sync()
  end

  page = p
  WhispersPage.Sync()
  return p
end

----------------------------------------------------------------------
-- Events
----------------------------------------------------------------------
if ns.WhisperIO then
  -- inView: the selected thread is on screen with its newest message showing.
  ns.WhisperIO.SetViewProvider(function()
    local inView = pageVisible() and page.IsAtEnd and page.IsAtEnd() or false
    return selectedKey, inView
  end)
end

-- A purged or closed thread leaves nothing behind: draft, failure lines, row heights, jump count, the text in the
-- box, its Close dialog and both DataProviders (Sync replaces the list's; dropLog replaces the log's).
local function release(key)
  heights[key], drafts[key], failures[key] = nil, nil, nil
  if not page then return end
  page.dropLog = true
  if page.logKey == key then page.newCount = 0 end
  if page.boxKey == key then
    page.boxKey, page.recall = nil, nil
    setReply(page, "")
    page.Box:ClearFocus()   -- typing must not carry over to the thread selected next
  end
  if page.CloseDialog.key == key then dismissClose(page, true) end
end

ns.Bus:Register("TCUI_WHISPERS_CHANGED", WhispersPage, function(kind, key)
  if kind == "expired" or kind == "evicted" or kind == "closed" then release(key) end
  WhispersPage.Sync()
end)
ns.Bus:Register("TCUI_WHISPER_SEND_RESULT", WhispersPage, function(key, ok, _, msg, text)
  if ok then return end
  if sending and sending.key == key then sending.failed = true end
  noteFailure(key, msg, text)
  WhispersPage.Sync()
end)
ns.Bus:Register("TCUI_WINDOW_HIDDEN", WhispersPage, function()
  dismissClose(page, false)
  saveDraft(page)
end)
ns.Bus:Register("TCUI_WINDOW_SHOWN", WhispersPage, function() WhispersPage.Sync() end)
-- Snooze and Unsnooze arrive as a Store rescore.
ns.Bus:Register("TCUI_LISTINGS_CHANGED", WhispersPage, function(kind)
  if kind == "rescore" then WhispersPage.Sync() end
end)
ns.Bus:Register("TCUI_SETTINGS_CHANGED", WhispersPage, function(path)
  if path == "whisperExpireMinutes" or path == "*" then WhispersPage.Sync() end
end)

----------------------------------------------------------------------
-- Shift-click link insertion, as on the other pages: only into our box while it is visible and focused, and the
-- whole link or nothing.
----------------------------------------------------------------------
local function onInsertLink(link)
  local box = page and page.Box
  if not (box and type(link) == "string" and box:IsVisible() and box:HasFocus()) then return end
  if not ns.Util.FitsChatBytes((box:GetText() or "") .. link) then
    ns.Print(NO_ROOM_LINE)
    return
  end
  box:Insert(link)
end

if rawget(_G, "hooksecurefunc") then
  local util = rawget(_G, "ChatFrameUtil")
  if type(util) == "table" and util.InsertLink then
    hooksecurefunc(util, "InsertLink", onInsertLink)
  elseif rawget(_G, "ChatEdit_InsertLink") then
    hooksecurefunc("ChatEdit_InsertLink", onInsertLink)
  end
end

if ns.MainWindow and ns.MainWindow.RegisterPage then
  ns.MainWindow.RegisterPage("WHISPERS", function(container) return buildPage(container) end)
end
