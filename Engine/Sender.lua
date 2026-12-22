-- Engine/Sender.lua: THE single outbound Trade-chat path (AD-01 §7.4; 004 AC-4/9, 006 BR-6/8/9, AC-6/12).
-- Send() must be called synchronously from a hardware event (OnClick / OnEnterPressed / key binding), NEVER from a
-- timer or event handler (R2/R3). Echo confirmation: the own CHAT_MSG_CHANNEL line must come back within 3 s
-- (30 s in FALLBACK) or the send resolves FAILED/NO_ECHO. There is NO automatic retry (004 AC-9, 006 BR-8).
-- Fires TCUI_SEND_RESULT(origin, ok, reasonKey, text).
local _, ns = ...

local Sender = {}
ns.Sender = Sender

local Util, Channel = ns.Util, ns.Channel

local MAX_VISIBLE = 255
local ECHO_TIMEOUT, FALLBACK_TIMEOUT = 3, 30
local HISTORY_MAX = 10
Sender.MAX_VISIBLE, Sender.HISTORY_MAX = MAX_VISIBLE, HISTORY_MAX
Sender.ECHO_TIMEOUT, Sender.FALLBACK_TIMEOUT = ECHO_TIMEOUT, FALLBACK_TIMEOUT

local REASONS = {
  EMPTY = "Nothing to send",
  TOO_LONG = "Message is longer than 255 visible characters",
  ERROR = "Chat send failed",
  NO_ECHO = "No confirmation from Trade (not posted?)",
  BLOCKED = "The game blocked this message, so it was not posted",
}
Sender.REASONS = REASONS

function Sender.ReasonText(key)
  return REASONS[key] or (Channel and Channel.REASONS and Channel.REASONS[key]) or tostring(key)
end

----------------------------------------------------------------------
-- Pure helpers
----------------------------------------------------------------------
-- Returns ok, reasonKey, trimmedText. Visible length: links collapse to [Name], colour codes stripped (R9).
function Sender.Validate(text)
  local t = Util.Trim(type(text) == "string" and text or "")
  if t == "" then return false, "EMPTY", t end
  if Util.VisibleLen(t) > MAX_VISIBLE then return false, "TOO_LONG", t end
  return true, nil, t
end

-- Text for the native chat box in FALLBACK mode.
function Sender.FallbackText(index, text)
  return "/" .. tostring(index) .. " " .. tostring(text or "")
end

function Sender.GetMode()
  local g = ns.G and ns.G()
  return (g and g.senderMode == "FALLBACK") and "FALLBACK" or "DIRECT"
end

----------------------------------------------------------------------
-- Sent-history ring for Up/Down recall (006 BR-9; 10 entries, session only)
----------------------------------------------------------------------
local history = {}
local cursor = 1       -- 1 .. #history+1 ; #history+1 = "live draft"
local draft = ""

function Sender.HistoryClear() history, cursor, draft = {}, 1, "" end
function Sender.History() return history end

function Sender.HistoryPush(text)
  if type(text) ~= "string" or text == "" then return end
  if history[#history] ~= text then
    history[#history + 1] = text
    if #history > HISTORY_MAX then table.remove(history, 1) end
  end
  cursor, draft = #history + 1, ""
end

-- Older entry (stashes `current` as the draft on the first step back). Returns text or nil (nothing older).
function Sender.HistoryPrev(current)
  if #history == 0 then return nil end
  if cursor > #history then
    draft = current or ""
    cursor = #history + 1
  end
  if cursor <= 1 then return nil end
  cursor = cursor - 1
  return history[cursor]
end

-- Newer entry, or the stashed draft once past the newest. Returns text or nil (already at the draft).
function Sender.HistoryNext()
  if cursor > #history then return nil end
  cursor = cursor + 1
  if cursor > #history then return draft end
  return history[cursor]
end

----------------------------------------------------------------------
-- Pending send + echo confirmation
----------------------------------------------------------------------
local pending   -- { origin, text, key, deadline, fallback, inCall, blocked }

-- Compare what the player sees: links collapse to [Name], so a trade: payload reformatted by the server still
-- confirms (AD-08 4.5). Safe because only our own echoes reach this, and only while a send is pending.
local function matchKey(text) return Util.Trim(Util.PlainText(text or "")) end
Sender.MatchKey = matchKey

local function resolve(ok, reason)
  local p = pending
  if not p then return end
  pending = nil
  ns.Bus:Fire("TCUI_SEND_RESULT", p.origin, ok, reason, p.text)
end

function Sender.IsPending() return pending ~= nil end

-- Capture calls this for every own Trade line (Capture.SetEchoHandler default).
function Sender.OnOwnEcho(text)
  if pending and matchKey(text) == pending.key then resolve(true, nil) end
end

-- Resolves an expired pending send (the C_Timer callback; callable with a fake clock in tests).
function Sender.CheckTimeout(now)
  local p = pending
  if not p then return false end
  if (now or ns.Clock()) < p.deadline then return false end
  if p.fallback then
    pending = nil            -- the player may simply not have pressed Enter: no failure line
  else
    resolve(false, "NO_ECHO")
  end
  return true
end

local function armTimeout(p)
  local timer = rawget(_G, "C_Timer")
  if not (timer and timer.After) then return end
  timer.After(p.fallback and FALLBACK_TIMEOUT or ECHO_TIMEOUT, function()
    if pending == p then Sender.CheckTimeout(p.deadline) end
  end)
end

----------------------------------------------------------------------
-- Raw dispatch (also used by the S-1 spike so it exercises the exact production call)
----------------------------------------------------------------------
function Sender.Dispatch(text, index)
  local ci = rawget(_G, "C_ChatInfo")
  local send = (ci and ci.SendChatMessage) or rawget(_G, "SendChatMessage")
  if type(send) ~= "function" then return false, "ERROR" end
  local ok = pcall(send, text, "CHANNEL", nil, index)
  if not ok then return false, "ERROR" end
  return true
end

----------------------------------------------------------------------
-- Send. opts is for the dev spike only: { index = n, skipChannel = true }.
-- Returns ok, code: (true,"PENDING") | (true,"OPENED_NATIVE") | (false, reasonKey).
----------------------------------------------------------------------
function Sender.Send(text, origin, opts)
  origin = origin or "compose"
  local ok, reason, t = Sender.Validate(text)
  if not ok then return false, reason end
  local index = opts and opts.index
  if not (opts and opts.skipChannel) then
    local can, why = Channel.CanSend()
    if not can then return false, why end
  end
  index = index or (Channel.State())
  if not index then return false, "NO_TRADE" end

  if Sender.GetMode() == "FALLBACK" then
    local util = rawget(_G, "ChatFrameUtil")
    local open = (util and util.OpenChat) or rawget(_G, "ChatFrame_OpenChat")
    if type(open) ~= "function" then return false, "ERROR" end
    if not pcall(open, Sender.FallbackText(index, t)) then return false, "ERROR" end
    pending = { origin = origin, text = t, key = matchKey(t), deadline = ns.Clock() + FALLBACK_TIMEOUT, fallback = true }
    armTimeout(pending)
    Sender.HistoryPush(t)
    return true, "OPENED_NATIVE"
  end

  -- Pending is armed BEFORE the call: ADDON_ACTION_* and (possibly) the echo are raised inside SendChatMessage.
  local p = { origin = origin, text = t, key = matchKey(t), deadline = ns.Clock() + ECHO_TIMEOUT, inCall = true }
  pending = p
  local sent, err = Sender.Dispatch(t, index)
  p.inCall = false
  if pending == p then                   -- an echo that resolved during the call counts as success
    if p.blocked or not sent then
      pending = nil
      local why = p.blocked and "BLOCKED" or err
      ns.Bus:Fire("TCUI_SEND_RESULT", origin, false, why, t)
      return false, why
    end
    armTimeout(p)
  end
  Sender.HistoryPush(t)
  return true, "PENDING"
end

----------------------------------------------------------------------
-- ADDON_ACTION_BLOCKED / FORBIDDEN raised inside our SendChatMessage call -> BLOCKED (AD-12 6.1)
-- The handler only records: Send() resolves after the call returns, so no UI code runs inside SendChatMessage.
-- No addon-name filter (the call in progress is ours); blocks outside the call are ignored.
----------------------------------------------------------------------
if rawget(_G, "CreateFrame") then
  local f = CreateFrame("Frame")
  pcall(f.RegisterEvent, f, "ADDON_ACTION_BLOCKED")
  pcall(f.RegisterEvent, f, "ADDON_ACTION_FORBIDDEN")
  f:SetScript("OnEvent", function(_, event, name, func)
    if not (pending and pending.inCall) then return end
    Sender.lastBlock = { event = event, addon = name, func = func }
    pending.blocked = true
  end)
  Sender.frame = f
end
