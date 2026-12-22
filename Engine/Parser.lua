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

-- TCUI-013 (AD-03 §3.1): tab routing. Pure, deterministic, never errors. Precedence SERVICES > BUYING > SELLING.
function Parser.Category(p)
  if type(p) ~= "table" or not p.primary or p.primary == "CHATTER" then return nil end
  local it = p.intents or {}
  if p.service or it.LF or p.serviceWord or (p.craftLinks and #p.craftLinks > 0) then return "SERVICES" end
  if p.primary == "WTB" then return "BUYING" end
  return "SELLING"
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

  local group = hasPhrase(work, K.GROUP_WORDS)
    or firstPattern(work, K.GROUP_PATTERNS) ~= nil
    or hasPhrase(work, K.DUNGEONS)

  -- Professions (service professions only) + craft links (TCUI-011, AD-02 §8.3).
  local professions, craftLinks = {}, {}
  local aliases, service = K.PROFESSION_ALIASES or {}, K.SERVICE_PROFESSIONS or {}
  local words = K.PROFESSION_WORDS or {}
  for i = 1, #words do
    local canon = aliases[words[i]]
    if canon and service[canon] and not professions[canon] and work:find(phrasePattern(words[i])) then
      professions[canon] = true
    end
  end
  local firstCraft
  for i = 1, #links do
    local l = links[i]
    if l.kind ~= "item" and type(l.name) == "string" then
      local prof, recipe = l.name:match("^%s*([^:]-)%s*:%s*(.-)%s*$")
      if not prof then prof, recipe = l.name:match("^%s*(.-)%s*$"), nil end
      local canon = aliases[(prof or ""):lower()]
      if canon and service[canon] then
        professions[canon] = true
        craftLinks[#craftLinks + 1] = {
          profession = canon, recipe = (recipe ~= "" and recipe) or nil, id = l.id, kind = l.kind,
        }
        if not firstCraft then firstCraft = work:find("[" .. l.name:lower() .. "]", 1, true) or 1 end
      end
    end
  end

  local isService
  local offer
  -- Offer: crafter advert (LFW) with a profession or craft link -> WTS service.
  local op = firstPhrase(work, K.OFFER_TRIGGERS or {})
  if op and (next(professions) or #craftLinks > 0) then
    pos.WTS = math.min(pos.WTS or op, op)
    isService = true
    offer = true
  end
  -- Bare craft link with no other intent -> implicit WTS service (never group noise).
  if not next(pos) and #craftLinks > 0 and not group then
    pos.WTS = firstCraft or 1
    isService = true
  end

  -- TCUI-013: first service-route word on the link-stripped text.
  local bare = work:gsub(OPEN .. "[^" .. CLOSE .. "]*" .. CLOSE, " ")
  local serviceWord
  do
    local bestS
    for i = 1, #K.SERVICE_ROUTE do
      local ss = bare:find(phrasePattern(K.SERVICE_ROUTE[i]))
      if ss and (not bestS or ss < bestS) then bestS, serviceWord = ss, K.SERVICE_ROUTE[i] end
    end
  end

  -- TCUI-027 (AD-13): implicit service offer. Runs only when no intent exists, so no other classification changes.
  if not next(pos) and not group then
    local subject = serviceWord ~= nil
    for i = 1, #words do
      if subject then break end
      local word = words[i]   -- 2-letter aliases excluded ("bs" is also slang)
      subject = #word > 2 and service[aliases[word]] == true and bare:find(phrasePattern(word)) ~= nil
    end
    if subject and hasPhrase(bare, K.OFFER_SIGNALS) and not hasPhrase(bare, K.OFFER_VETO)
      and not K.QUESTION_STARTERS[bare:match("^%A*(%a+)") or ""] then
      pos.WTS = 1
      isService = true
      offer = true
    end
  end

  -- Group-finder blocklist: chatter unless a WTS/WTB token is present.
  if not pos.WTS and not pos.WTB and group then pos.LF = nil end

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
  local result = {
    primary = primary,
    primaryIntent = primary,
    intents = intents,
    links = links,
    itemIDs = ids,
    qty = qty,
    plain = plain,
    hasLink = hasLink,
    professions = professions,
    craftLinks = craftLinks,
    service = isService,
    isTrade = primary ~= "CHATTER",           -- stored as a listing
    rawTag = (primary ~= "CHATTER" or hasLink) and "trade" or "chatter",   -- RawBuffer tag (001 BR-8)
    offer = offer,
    serviceWord = serviceWord,
  }
  result.category = Parser.Category(result)
  result.badge = (primary ~= "CHATTER") and (offer and "LFW" or primary) or nil
  return result
end
