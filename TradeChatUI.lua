-- TradeChatUI bootstrap: namespace, event bus, secret-value guards, clocks, slash dispatcher.
local addonName, ns = ...
ns.addonName = addonName

----------------------------------------------------------------------
-- Clocks (injectable so pure modules run headlessly)
----------------------------------------------------------------------
-- ns.Clock: monotonic seconds (GetTime). ns.Now: epoch seconds (time).
ns.Clock = function()
  if GetTime then return GetTime() end
  return 0
end
ns.Now = function()
  if time then return time() end
  return 0
end

----------------------------------------------------------------------
-- Secret-value guards (Midnight 12.x)
----------------------------------------------------------------------
local issecretvalue = issecretvalue
local canaccessvalue = canaccessvalue

function ns.IsSecret(v)
  if issecretvalue and issecretvalue(v) then return true end
  if canaccessvalue and not canaccessvalue(v) then return true end
  return false
end

function ns.AnySecret(...)
  for i = 1, select("#", ...) do
    if ns.IsSecret((select(i, ...))) then return true end
  end
  return false
end

----------------------------------------------------------------------
-- SafeCall: errors are reported through the error handler, never thrown
----------------------------------------------------------------------
local geterrorhandler = geterrorhandler
function ns.SafeCall(fn, ...)
  if type(fn) ~= "function" then return false end
  local ok, a, b, c, d = pcall(fn, ...)
  if not ok then
    local handler = geterrorhandler and geterrorhandler()
    if handler then handler(a) end
    return false
  end
  return true, a, b, c, d
end

----------------------------------------------------------------------
-- Internal event bus: Register(event, owner, fn) / Unregister(event, owner) / Fire(event, ...)
----------------------------------------------------------------------
local Bus = { handlers = {} }
ns.Bus = Bus

function Bus:Register(event, owner, fn)
  if type(event) ~= "string" or owner == nil or type(fn) ~= "function" then return end
  local list = self.handlers[event]
  if not list then
    list = {}
    self.handlers[event] = list
  end
  for i = 1, #list do
    if list[i].owner == owner then
      list[i].fn = fn
      return
    end
  end
  list[#list + 1] = { owner = owner, fn = fn }
end

function Bus:Unregister(event, owner)
  local list = self.handlers[event]
  if not list then return end
  for i = #list, 1, -1 do
    if list[i].owner == owner then table.remove(list, i) end
  end
end

function Bus:Fire(event, ...)
  local list = self.handlers[event]
  if not list then return end
  -- snapshot so handlers may (un)register during dispatch
  local snap = {}
  for i = 1, #list do snap[i] = list[i] end
  for i = 1, #snap do
    ns.SafeCall(snap[i].fn, ...)
  end
end

----------------------------------------------------------------------
-- WoW event frame + dispatch table
----------------------------------------------------------------------
ns.events = {}   -- event -> function(...)

function ns.RegisterWoWEvent(event, fn)
  ns.events[event] = fn
  if ns.frame then pcall(ns.frame.RegisterEvent, ns.frame, event) end
end

local function onEvent(_, event, ...)
  local fn = ns.events[event]
  if fn then ns.SafeCall(fn, event, ...) end
  Bus:Fire(event, ...)
end

if CreateFrame then
  ns.frame = CreateFrame("Frame")
  ns.frame:SetScript("OnEvent", onEvent)
  ns.frame:RegisterEvent("ADDON_LOADED")
  ns.frame:RegisterEvent("PLAYER_LOGIN")
end
ns.OnWoWEvent = onEvent

ns.events.ADDON_LOADED = function(_, name)
  if name ~= addonName then return end
  ns.loaded = true
  -- DB.Init hook (Core/DB.lua, chunk C03)
  if ns.DB and ns.DB.Init then ns.DB.Init(_G.TradeChatUIDB) end
  Bus:Fire("TCUI_ADDON_LOADED")
end

ns.events.PLAYER_LOGIN = function()
  ns.loggedIn = true
  Bus:Fire("TCUI_PLAYER_LOGIN")
end

----------------------------------------------------------------------
-- Slash dispatcher: /tcui <sub> [args]
----------------------------------------------------------------------
ns.commands = {}   -- sub -> function(rest)

function ns.Print(msg)
  local text = "|cffd4af37TradeChatUI:|r " .. tostring(msg)
  if DEFAULT_CHAT_FRAME and DEFAULT_CHAT_FRAME.AddMessage then
    DEFAULT_CHAT_FRAME:AddMessage(text)
  elseif print then
    print(text)
  end
end

function ns.Dispatch(msg)
  msg = tostring(msg or "")
  local sub, rest = msg:match("^%s*(%S*)%s*(.-)%s*$")
  sub = (sub or ""):lower()
  if sub == "" then sub = "toggle" end
  local fn = ns.commands[sub]
  if fn then
    ns.SafeCall(fn, rest)
  else
    ns.Print("Unknown command '" .. sub .. "'. Try /tcui help.")
  end
end

-- Default command: toggle the main window (UI/MainWindow.lua)
ns.commands.toggle = function()
  if ns.MainWindow then ns.MainWindow.Toggle() end
end

----------------------------------------------------------------------
-- Options opener (UI/Options.lua sets ns.OptionsCategoryID)
-- Deferred safely during combat lockdown.
----------------------------------------------------------------------
local optionsPending = false

function ns.OpenOptions()
  if InCombatLockdown and InCombatLockdown() then
    if not optionsPending then
      optionsPending = true
      ns.Print("Options will open when combat ends.")
    end
    return false
  end
  local id = ns.OptionsCategoryID
  if not id or not (Settings and Settings.OpenToCategory) then
    ns.Print("Options are not available yet.")
    return false
  end
  Settings.OpenToCategory(id)
  return true
end

ns.RegisterWoWEvent("PLAYER_REGEN_ENABLED", function()
  if optionsPending then
    optionsPending = false
    ns.OpenOptions()
  end
end)

ns.commands.options = function() ns.OpenOptions() end

-- /tcui watch <item or link>: same logic as the Watchlist page's Add button. Empty -> open the Watchlist page.
ns.commands.watch = function(rest)
  rest = tostring(rest or "")
  if rest:match("^%s*$") then
    if ns.OpenWatchlist then ns.OpenWatchlist() else ns.OpenOptions() end
    return
  end
  if ns.Watchlist and ns.Watchlist.Add then
    local _, msg = ns.Watchlist.Add(rest)
    ns.Print(msg)
  else
    ns.Print("Watchlist is not available yet.")
  end
end

-- /tcui ad: open the window on the Advertise tab.
ns.commands.ad = function()
  local MW = ns.MainWindow
  if not MW then return end
  MW.Show()
  MW.SelectTab("ADVERTISE")
end

-- /tcui help: plain-player commands only (debug commands are intentionally unlisted).
ns.commands.help = function()
  local function line(cmd, desc) ns.Print("  |cffffd100" .. cmd .. "|r " .. desc) end
  ns.Print("Commands:")
  line("/tcui", "toggle the feed window")
  line("/tcui options", "open settings")
  line("/tcui ad", "open the Advertise tab")
  line("/tcui watch <item or link>", "add to your watchlist")
  line("/tcui test", "run the self-test")
  line("/tcui help", "show this list")
  -- TCUI-005 BR-5 / AC-4: help reopens the first-run tip.
  local MW = ns.MainWindow
  if MW then
    if MW.Show then MW.Show() end
    if MW.ShowTip then MW.ShowTip() end
  end
end

-- Key binding labels (Bindings.xml is auto-loaded by the client; it must NOT be listed in the .toc)
BINDING_HEADER_TRADECHATUI = "TradeChatUI"
BINDING_NAME_TCUI_TOGGLE = "Toggle TradeChatUI"
BINDING_NAME_TCUI_POST_AD = "Post Ad"

-- Route for the TCUI_POST_AD binding and /tcui postad (kept out of help; it is the keybind route). The binding body runs on the key press,
-- which IS the hardware event, so PostNow -> Sender.Send stays synchronous (TCUI-004 AC-4). Never called from a timer.
ns.commands.postad = function()
  if ns.Advertiser and ns.Advertiser.PostNow then ns.Advertiser.PostNow() end
end

----------------------------------------------------------------------
-- Dev-only: /tcui debug spike | channel | spells   (NOT listed in help). AD-01 §9 Feasibility Spike S-1.
-- The spike never sends to Trade; it posts to the private custom channel "tcuispike" (/join tcuispike first),
-- through the exact production Sender path, and records echo / ADDON_ACTION_* / error text.
----------------------------------------------------------------------
local SPIKE_CHANNEL = "tcuispike"
local spike

local function spikeIndex()
  local getName = rawget(_G, "GetChannelName")
  local id = getName and getName(SPIKE_CHANNEL)
  if type(id) == "number" and id > 0 then return id end
  return nil
end

local function spikeLog(msg)
  if not spike then return end
  local lines = spike.lines
  lines[#lines + 1] = date("%H:%M:%S", time()) .. " " .. msg
  while #lines > 9 do table.remove(lines, 1) end
  spike.Log:SetText(table.concat(lines, "\n"))
end

local function spikeSend(label)
  local idx = spikeIndex()
  if not idx then
    spikeLog("Not joined: type /join " .. SPIKE_CHANNEL .. " first")
    return
  end
  local ok, code = ns.Sender.Send("TCUI S-1 " .. label .. " " .. date("%H:%M:%S", time()), "spike",
    { index = idx, skipChannel = true })
  spikeLog(label .. " -> Send returned " .. tostring(ok) .. " / " .. tostring(code) .. " (channel #" .. idx .. ")")
end

local function buildSpike()
  local W = ns.W
  local f = CreateFrame("Frame", nil, UIParent, "BackdropTemplate")
  f:SetSize(380, 250)
  f:SetPoint("CENTER", UIParent, "CENTER", 0, 120)
  f:SetFrameStrata("DIALOG")
  f:SetMovable(true)
  f:EnableMouse(true)
  f:RegisterForDrag("LeftButton")
  f:SetScript("OnDragStart", f.StartMoving)
  f:SetScript("OnDragStop", f.StopMovingOrSizing)
  if W and W.Paint then W.Paint(f, "bg1", "trim") end
  f.lines = {}
  local title = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  title:SetPoint("TOPLEFT", f, "TOPLEFT", 10, -10)
  title:SetText("TradeChatUI spike S-1 (dev)")

  local function button(text, y, onClick)
    local b = W.Button(f, text, "normal", 170, 24)
    b:SetPoint("TOPLEFT", f, "TOPLEFT", 10, y)
    b:SetScript("OnClick", onClick)
    return b
  end
  button("Click-send to tcuispike", -34, function() spikeSend("S-1a click") end)
  button("Arm timer-send", -62, function()
    spikeLog("S-1b armed: sending in 2 s WITHOUT a hardware event")
    C_Timer.After(2, function() spikeSend("S-1b timer") end)
  end)
  local close = W.Button(f, "Close", "normal", 70, 24)
  close:SetPoint("TOPRIGHT", f, "TOPRIGHT", -10, -34)
  close:SetScript("OnClick", function() f:Hide() end)

  f.Log = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  f.Log:SetPoint("TOPLEFT", f, "TOPLEFT", 10, -96)
  f.Log:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -10, 10)
  f.Log:SetJustifyH("LEFT")
  f.Log:SetJustifyV("TOP")

  for _, ev in ipairs({ "CHAT_MSG_CHANNEL", "ADDON_ACTION_BLOCKED", "ADDON_ACTION_FORBIDDEN", "UI_ERROR_MESSAGE", "CHAT_MSG_SYSTEM" }) do
    pcall(f.RegisterEvent, f, ev)
  end
  f:SetScript("OnEvent", function(_, event, ...)
    if event == "CHAT_MSG_CHANNEL" then
      local text, playerName, _, _, _, _, _, channelIndex, baseName, _, _, guid = ...
      if ns.AnySecret(text, playerName, guid) then return end
      if type(baseName) == "string" and baseName:lower():find(SPIKE_CHANNEL, 1, true)
         and ns.Capture.IsOwn(guid, ns.Names.Normalize(playerName)) then
        spikeLog("ECHO seen on #" .. tostring(channelIndex))
        ns.Sender.OnOwnEcho(text)
      end
    elseif event == "UI_ERROR_MESSAGE" or event == "CHAT_MSG_SYSTEM" then
      local msg = select(event == "UI_ERROR_MESSAGE" and 2 or 1, ...)
      if not ns.IsSecret(msg) and type(msg) == "string" then spikeLog(event .. ": " .. msg) end
    else
      spikeLog(event .. " arg1=" .. tostring((...)))
    end
  end)
  ns.Bus:Register("TCUI_SEND_RESULT", f, function(origin, ok, reason)
    if origin == "spike" then spikeLog("TCUI_SEND_RESULT ok=" .. tostring(ok) .. " reason=" .. tostring(reason)) end
  end)
  return f
end

local function debugChannel()
  local ch = ns.Channel
  local idx, reason, name = ch.State()
  ns.Print("debug channel: tradeIndex=" .. tostring(idx) .. " name=" .. tostring(name) .. " reason=" .. tostring(reason)
    .. " constZoneChannelID=" .. tostring(ch.TRADE_ZONE_CHANNEL_ID))
  local getName = rawget(_G, "GetChannelName")
  local ci = rawget(_G, "C_ChatInfo")
  for i = 1, (rawget(_G, "MAX_WOW_CHAT_CHANNELS") or 20) do
    local ok, id, cname = pcall(getName, i)
    if ok and type(id) == "number" and id > 0 then
      local info = ci and ci.GetChannelInfoFromIdentifier and select(2, pcall(ci.GetChannelInfoFromIdentifier, cname))
      ns.Print(("  slot %d: id=%s name=%s zoneChannelID=%s isTrade=%s"):format(i, tostring(id), tostring(cname),
        tostring(type(info) == "table" and info.zoneChannelID or nil), tostring(ch.IsTrade(type(info) == "table" and info.zoneChannelID or nil, cname))))
    end
  end
  local can, why = ch.CanSend()
  ns.Print("  CanSend=" .. tostring(can) .. " reason=" .. tostring(why) .. " senderMode=" .. tostring(ns.Sender.GetMode())
    .. " tradeLinesSeen=" .. tostring(ns.Capture.stats.seen))
end

-- Gate 2 spike S-10 (TCUI-007): map chain + IsCityMap per step, Trade index, IsResting (probe only), API existence.
local function debugHub()
  if not (ns.Hub and ns.Hub.DebugInfo) then ns.Print("debug hub: Hub module not loaded") return end
  local d = ns.Hub.DebugInfo()
  ns.Print("debug hub: mapID=" .. tostring(d.mapID) .. " tradeIndex=" .. tostring(d.tradeIndex)
    .. " IsCityMap exists=" .. tostring(d.hasIsCityMap) .. " IsResting=" .. tostring(d.isResting))
  for _, e in ipairs(d.chain) do
    ns.Print(("  step %d: id=%s name=%s mapType=%s parent=%s IsCityMap=%s"):format(e.step, tostring(e.id),
      tostring(e.name), tostring(e.mapType), tostring(e.parent), tostring(e.isCity)))
  end
  ns.Print("  ChatFrameToggleVoice*Button exists=" .. tostring(d.hasVoiceToggle)
    .. " EnumerateServerChannels exists=" .. tostring(d.hasEnumerateServerChannels))
  local s = d.state
  if s then ns.Print("  hub state: visible=" .. tostring(s.visible) .. " status=" .. tostring(s.status)
    .. " inCity=" .. tostring(s.inCity)) end
end

-- S-13: live skill read (dev-only).
local function debugSkills()
  local S = ns.Scanner
  if not (S and S.ReadLockpicking) then ns.Print("debug skills: Scanner not loaded") return end
  local eff, rank, mod = S.ReadLockpicking()
  ns.Print("debug skills: Lockpicking " .. tostring(S.LOCKPICKING_SKILL_ID) .. " rank=" .. tostring(rank)
    .. " modifier=" .. tostring(mod) .. " effective=" .. tostring(eff))
  local names = {}
  local ranks = S.LiveSkillRanks()
  for name in pairs(ranks) do names[#names + 1] = name end
  table.sort(names)
  for _, name in ipairs(names) do ns.Print("  " .. name .. " = " .. tostring(ranks[name])) end
end

-- S-15: compare Data/Lockboxes.lua levels with item tooltips (dev-only).
local function debugLockbox()
  if not (ns.Lockboxes and ns.Lockboxes.LIST) then ns.Print("debug lockbox: Lockboxes not loaded") return end
  local T, I = rawget(_G, "C_TooltipInfo"), rawget(_G, "C_Item")
  if not (type(T) == "table" and type(T.GetItemByID) == "function") then
    ns.Print("debug lockbox: C_TooltipInfo.GetItemByID unavailable") return
  end
  local function probe()
    local mismatches = 0
    for _, e in ipairs(ns.Lockboxes.LIST) do
      local ok, data = pcall(T.GetItemByID, e.itemID)
      local found
      if ok and type(data) == "table" and type(data.lines) == "table" then
        for _, line in ipairs(data.lines) do
          local txt = line and line.leftText
          if type(txt) == "string" and not ns.IsSecret(txt) then
            found = txt:match("Lockpicking %((%d+)%)")
            if found then break end
          end
        end
      end
      local m = found and tonumber(found)
      if m == nil then
        ns.Print("  " .. e.itemID .. " " .. e.short .. " table=" .. e.req .. " tooltip=? (not cached / no line)")
      elseif m ~= e.req then
        mismatches = mismatches + 1
        ns.Print("  " .. e.itemID .. " " .. e.short .. " table=" .. e.req .. " tooltip=" .. m .. "  MISMATCH")
      end
    end
    ns.Print("debug lockbox: " .. mismatches .. " mismatch(es)")
  end
  if type(I) == "table" and type(I.RequestLoadItemDataByID) == "function" then
    for _, e in ipairs(ns.Lockboxes.LIST) do pcall(I.RequestLoadItemDataByID, e.itemID) end
  end
  ns.Print("debug lockbox: probing " .. #ns.Lockboxes.LIST .. " items...")
  local after_ = type(rawget(_G, "C_Timer")) == "table" and rawget(_G, "C_Timer").After
  if after_ then after_(1.5, probe) else probe() end
end

ns.commands.debug = function(rest)
  local sub = (tostring(rest or ""):match("^(%S*)") or ""):lower()
  if sub == "spike" then
    spike = spike or buildSpike()
    spike:Show()
    spikeLog("/join " .. SPIKE_CHANNEL .. " then click. Echo + ADDON_ACTION_* are logged here.")
  elseif sub == "channel" then
    debugChannel()
  elseif sub == "hub" then
    debugHub()
  elseif sub == "spells" then
    if ns.Scanner and ns.Scanner.DebugSpells then
      local out = ns.Scanner.DebugSpells()
      ns.Print("debug spells (class services known):")
      for _, l in ipairs(out or {}) do ns.Print("  " .. l) end
    end
  elseif sub == "skills" then
    debugSkills()
  elseif sub == "lockbox" then
    debugLockbox()
  elseif sub == "footer" then
    if ns.MainWindow and ns.MainWindow.DebugFooter then ns.MainWindow.DebugFooter()
    else ns.Print("debug footer: MainWindow not loaded") end
  elseif sub == "header" then
    if ns.MainWindow and ns.MainWindow.DebugHeader then ns.MainWindow.DebugHeader()
    else ns.Print("debug header: MainWindow not loaded") end
  else
    ns.Print("debug: spike | channel | hub | spells | skills | lockbox")
  end
end

SLASH_TRADECHATUI1 = "/tcui"
SlashCmdList.TRADECHATUI = function(msg) ns.Dispatch(msg) end
