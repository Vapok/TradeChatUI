-- Core/Util.lua: PURE helpers. No WoW API calls at load time.
-- Names (Normalize/ToServer/Key/Display/CharKey), link extraction, VisibleLen, Trim, sets, rings.
local addonName, ns = ...

local Util = {}
ns.Util = Util

local Names = {}
Util.Names = Names
ns.Names = Names

local function isString(s)
  if type(s) ~= "string" then return false end
  if ns.IsSecret and ns.IsSecret(s) then return false end
  return true
end

----------------------------------------------------------------------
-- Strings
----------------------------------------------------------------------
function Util.Trim(s)
  if type(s) ~= "string" then return "" end
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function collapse(s)
  return (s:gsub("%s+", " "))
end
Util.CollapseWhitespace = collapse

----------------------------------------------------------------------
-- Names (WoW Forever "First Last"; server form "First-Last")
----------------------------------------------------------------------
function Names.Normalize(s)
  if not isString(s) then return "" end
  s = Util.Trim(s)
  if s == "" then return "" end
  if s:find(" ", 1, true) then
    local dash = s:find("-", 1, true)
    if dash then s = s:sub(1, dash - 1) end         -- drop realm
  else
    s = s:gsub("%-", " ", 1)                         -- First-Last -> First Last
  end
  return Util.Trim(collapse(s))
end

function Names.Key(s)
  return (Names.Normalize(s):lower())
end

function Names.Display(s)
  return Names.Normalize(s)
end

function Names.ToServer(s)
  if not isString(s) then return "" end
  s = Util.Trim(s)
  if s == "" then return "" end
  if s:find("-", 1, true) then return s end
  s = collapse(s)
  return (s:gsub(" ", "-", 1))
end

-- Joins UnitName-style returns ("First", "Last") into "First Last"; secret/non-string parts skipped.
function Names.FromUnit(first, last)
  -- Secret first name -> "" (matches Guildy); never return a partial name.
  if ns.IsSecret and ns.IsSecret(first) then return "" end
  local parts = {}
  if isString(first) and first ~= "" then parts[#parts + 1] = first end
  if isString(last) and last ~= "" then parts[#parts + 1] = last end
  return Names.Normalize(table.concat(parts, " "))
end

-- "First Last-Realm". WoW API is touched only when called (never at load).
function Names.CharKey()
  local name = ""
  -- Forever returns first and last name as two values (AD-01 §4.2); FromUnit joins them.
  local unit = "player"
  if UnitName then name = Names.FromUnit(UnitName(unit)) end
  local realm
  if GetNormalizedRealmName then realm = GetNormalizedRealmName() end
  if (not isString(realm)) or realm == "" then
    realm = GetRealmName and GetRealmName() or nil
  end
  if not isString(realm) or realm == "" then realm = "Unknown" end
  if name == "" then name = "Unknown" end
  return name .. "-" .. realm
end

----------------------------------------------------------------------
-- Links / visible length
----------------------------------------------------------------------
local LINK_PATTERN = "|H([^|]+)|h%[([^%]]*)%]|h"

function Util.StripColors(s)
  if type(s) ~= "string" then return "" end
  s = s:gsub("|c%x%x%x%x%x%x%x%x", "")
  s = s:gsub("|cn[^:]*:", "")
  s = s:gsub("|r", "")
  return s
end

-- Returns array of { kind, id, name, data, raw } in order of appearance.
function Util.ExtractLinks(text)
  local out = {}
  if type(text) ~= "string" then return out end
  local init = 1
  while true do
    local s, e, data, name = text:find(LINK_PATTERN, init)
    if not s then break end
    local kind, id = data:match("^([^:]+):(%-?%d+)")
    out[#out + 1] = {
      kind = kind or data,
      id = id and tonumber(id) or nil,
      name = name,
      data = data,
      raw = text:sub(s, e),
    }
    init = e + 1
  end
  return out
end

-- Colors stripped, links collapsed to [Name].
function Util.PlainText(text)
  if type(text) ~= "string" then return "" end
  text = Util.StripColors(text)
  text = text:gsub(LINK_PATTERN, "[%2]")
  return text
end

function Util.VisibleLen(text)
  return #Util.PlainText(text)
end

-- Returns nil unless s is ONE complete trade link and nothing else (AD-08 3.3).
-- { label = "[Enchanting]", guid = "Player-..."|nil, skillLine = number|nil (format A only) }
function Util.ParseTradeLink(s)
  if not isString(s) or #s > 1023 then return nil end
  local body, name = s:match("^|c%x%x%x%x%x%x%x%x|Htrade:([^|]+)|h%[([^%]|]+)%]|h|r$")
  if not body then body, name = s:match("^|cn[^:|]*:|Htrade:([^|]+)|h%[([^%]|]+)%]|h|r$") end
  if not body then body, name = s:match("^|Htrade:([^|]+)|h%[([^%]|]+)%]|h$") end
  if not body or not body:find("%d:") then return nil end
  return { label = "[" .. name .. "]", guid = body:match("Player%-%d+%-%x+"),
           skillLine = tonumber(body:match("^Player%-%d+%-%x+:%d+:(%d+)")) }
end

-- Mirrors ChatFrameEditBoxTemplate: total < 1280 and invisible <= 1023.
function Util.FitsChatBytes(s)
  return type(s) == "string" and #s < 1280 and (#s - Util.VisibleLen(s)) <= 1023
end

----------------------------------------------------------------------
-- Sets
----------------------------------------------------------------------
function Util.Set(list)
  local set = {}
  if type(list) == "table" then
    for i = 1, #list do set[list[i]] = true end
  end
  return set
end

function Util.SetCount(set)
  local n = 0
  for _ in pairs(set) do n = n + 1 end
  return n
end

function Util.SetKeys(set)
  local keys = {}
  for k in pairs(set) do keys[#keys + 1] = k end
  table.sort(keys, function(a, b)
    local ta, tb = type(a), type(b)
    if ta ~= tb then return ta < tb end
    return a < b
  end)
  return keys
end

----------------------------------------------------------------------
-- Ring helpers (fixed capacity, oldest-evicted, monotonic seq)
----------------------------------------------------------------------
local Ring = {}
Util.Ring = Ring

function Ring.New(cap)
  cap = math.max(1, math.floor(tonumber(cap) or 1))
  return { cap = cap, head = 0, count = 0, seq = 0, items = {} }
end

-- Returns seq of the pushed item.
function Ring.Push(r, item)
  r.seq = r.seq + 1
  r.head = (r.head % r.cap) + 1
  r.items[r.head] = { seq = r.seq, v = item }
  if r.count < r.cap then r.count = r.count + 1 end
  return r.seq
end

-- Oldest -> newest. fn(value, seq); optional fromSeq (inclusive).
function Ring.Iterate(r, fn, fromSeq)
  local start = ((r.head - r.count) % r.cap)
  for i = 1, r.count do
    local e = r.items[((start + i - 1) % r.cap) + 1]
    if e and (not fromSeq or e.seq >= fromSeq) then fn(e.v, e.seq) end
  end
end

function Ring.ToArray(r)
  local out = {}
  Ring.Iterate(r, function(v) out[#out + 1] = v end)
  return out
end

-- Keeps newest min(count, newCap) in order.
function Ring.Resize(r, newCap)
  newCap = math.max(1, math.floor(tonumber(newCap) or r.cap))
  local old = {}
  Ring.Iterate(r, function(v, s) old[#old + 1] = { v = v, s = s } end)
  local keep = math.min(#old, newCap)
  r.cap, r.head, r.count, r.items = newCap, 0, 0, {}
  for i = #old - keep + 1, #old do
    r.head = (r.head % r.cap) + 1
    r.items[r.head] = { seq = old[i].s, v = old[i].v }
    r.count = r.count + 1
  end
end

function Ring.Count(r) return r.count end
function Ring.Cap(r) return r.cap end

function Ring.CountWhere(r, pred)
  local n = 0
  Ring.Iterate(r, function(v) if pred(v) then n = n + 1 end end)
  return n
end
