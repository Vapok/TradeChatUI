-- Engine/Parser.lua: PURE Trade-chat classifier (AD-01 §5.2). No WoW API calls.
-- Parser.Classify(text) -> { primary, intents, links, itemIDs, qty, plain, hasLink, ... }; never errors.
local addonName, ns = ...

local Parser = {}
ns.Parser = Parser

local LINK_PATTERN = "|H([^|]+)|h%[([^%]]*)%]|h"
local OPEN, CLOSE = "\1", "\2"   -- item-link markers inside the working string

-- Phrase -> frontier-bounded Lua pattern ("for sale" -> "%f[%w]for%s+sale%f[%W]").
local function phrasePattern(phrase)
  local esc = phrase:gsub("([%^%$%(%)%%%.%[%]%*%+%-%?])", "%%%1")
  esc = esc:gsub(" ", "%%s+")
  return "%f[%w]" .. esc .. "%f[%W]"
end

local function boundPattern(p) return "%f[%w]" .. p .. "%f[%W]" end

-- Earliest start position of any phrase in `list`, plus its end position.
local function firstPhrase(text, list)
  local bestS, bestE
  for i = 1, #list do
    local s, e = text:find(phrasePattern(list[i]))
    if s and (not bestS or s < bestS) then bestS, bestE = s, e end
  end
  return bestS, bestE
end

local function firstPattern(text, patterns)
  local bestS
  for i = 1, #patterns do
    local s = text:find(boundPattern(patterns[i]))
    if s and (not bestS or s < bestS) then bestS = s end
  end
  return bestS
end

local function hasPhrase(text, list)
  return (firstPhrase(text, list)) ~= nil
end

-- Does any phrase in `list` occur within the first `n` words of `text`?
local function nounInWindow(text, list, n)
  local words, count = {}, 0
  for w in text:gmatch("%S+") do
    count = count + 1
    words[count] = w
    if count >= n then break end
  end
  if count == 0 then return false end
  local window = table.concat(words, " ")
  return hasPhrase(window, list)
end

local function emptyResult(plain)
  return {
    primary = "CHATTER", primaryIntent = "CHATTER", intents = {}, links = {}, itemIDs = {},
    qty = nil, plain = plain or "", hasLink = false, isTrade = false, rawTag = "chatter",
  }
end

function Parser.Classify(text)
  if type(text) ~= "string" or (ns.IsSecret and ns.IsSecret(text)) then return emptyResult("") end
  local K = ns.Keywords
  if not K then return emptyResult("") end

  -- 1. Links (color-agnostic).
  local links = ns.Util.ExtractLinks(text)

  -- 2. Working text: strip colors, links -> [name] (item links wrapped in markers), lowercase, collapse ws.
  local work = ns.Util.StripColors(text)
  work = work:gsub(LINK_PATTERN, function(data, name)
    if data:match("^item:") then return OPEN .. name .. CLOSE end
    return "[" .. name .. "]"
  end)
  work = work:lower():gsub("%s+", " ")
  work = ns.Util.Trim(work)
  local plain = work:gsub(OPEN, "["):gsub(CLOSE, "]")

  -- 3. Intent tokens (position of first hit orders the primary intent).
  local pos = {}
  local s = firstPhrase(work, K.WTS)
  if s then pos.WTS = s end

  local wtb = firstPhrase(work, K.WTB)
  for i = 1, #K.LF_ITEM_TRIGGERS do
    local ts = work:find(phrasePattern(K.LF_ITEM_TRIGGERS[i]) .. "%s*" .. OPEN)
    if ts and (not wtb or ts < wtb) then wtb = ts end
  end
  if wtb then pos.WTB = wtb end

  -- LF service: trigger + service noun within LF_WINDOW words.
  local lfPos
  for i = 1, #K.LF_TRIGGERS do
    local init = 1
    while true do
      local ts, te = work:find(phrasePattern(K.LF_TRIGGERS[i]), init)
      if not ts then break end
      if nounInWindow(ns.Util.Trim(work:sub(te + 1)), K.LF_NOUNS, K.LF_WINDOW) then
        if not lfPos or ts < lfPos then lfPos = ts end
        break
      end
      init = te + 1
    end
  end
  if lfPos then pos.LF = lfPos end

  -- Group-finder blocklist: chatter unless a WTS/WTB token is present.
  if not pos.WTS and not pos.WTB then
    local group = hasPhrase(work, K.GROUP_WORDS)
      or firstPattern(work, K.GROUP_PATTERNS) ~= nil
      or hasPhrase(work, K.DUNGEONS)
    if group then pos.LF = nil end
  end

  local intents, primary, best = {}, "CHATTER", nil
  for intent, p in pairs(pos) do
    intents[intent] = true
    if not best or p < best then best, primary = p, intent end
  end

  -- Quantity: first "x20" / "20x".
  local qty
  local qs, _, qn = work:find(boundPattern("x(%d+)"))
  local ps, _, pn = work:find("%f[%d](%d+)x%f[%W]")
  if qs and (not ps or qs < ps) then qty = tonumber(qn) elseif ps then qty = tonumber(pn) end

  local ids, seen = {}, {}
  for i = 1, #links do
    local l = links[i]
    if l.kind == "item" and l.id and not seen[l.id] then
      seen[l.id] = true
      ids[#ids + 1] = l.id
    end
  end
  table.sort(ids)

  local hasLink = #links > 0
  return {
    primary = primary,
    primaryIntent = primary,
    intents = intents,
    links = links,
    itemIDs = ids,
    qty = qty,
    plain = plain,
    hasLink = hasLink,
    isTrade = primary ~= "CHATTER",           -- stored as a listing
    rawTag = (primary ~= "CHATTER" or hasLink) and "trade" or "chatter",   -- RawBuffer tag (001 BR-8)
  }
end
