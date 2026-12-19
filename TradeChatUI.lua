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
-- Options opener (stub until UI/Options.lua, chunk C22, sets ns.OptionsCategoryID)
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

-- Key binding labels (Bindings.xml is auto-loaded by the client; it must NOT be listed in the .toc)
BINDING_HEADER_TRADECHATUI = "TradeChatUI"
BINDING_NAME_TCUI_TOGGLE = "Toggle TradeChatUI"
BINDING_NAME_TCUI_POST_AD = "Post Ad"

-- Route for the TCUI_POST_AD binding: harmless no-op until the advertiser lands (C20 replaces it).
-- The binding body runs on the key press, which is the hardware event the advertiser will need.
ns.commands.postad = ns.commands.postad or function() end

SLASH_TRADECHATUI1 = "/tcui"
SlashCmdList.TRADECHATUI = function(msg) ns.Dispatch(msg) end
