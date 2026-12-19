-- Data/Lockboxes.lua: PURE lockbox/junkbox table + resolver (AD-02 §9.1). No WoW API calls.
-- Item IDs and levels are data: verify in game with `/tcui debug lockbox` (tooltip "Lockpicking (N)").
-- When values are uncertain the table takes the LOWER requirement (understating only shows a box the rogue may fail).
local addonName, ns = ...

local Lockboxes = {}
ns.Lockboxes = Lockboxes

-- itemID, req, short label, plain-text names (normalized, longest matched first)
Lockboxes.LIST = {
  { itemID = 4632,  req = 1,   short = "Ornate Bronze",    names = { "ornate bronze lockbox", "ornate bronze box", "ornate bronze" } },
  { itemID = 4633,  req = 25,  short = "Heavy Bronze",     names = { "heavy bronze lockbox", "heavy bronze box", "heavy bronze" } },
  { itemID = 4634,  req = 70,  short = "Iron",             names = { "iron lockbox", "iron box", "ironbound lockbox", "ironbound box" } },
  { itemID = 4636,  req = 125, short = "Strong Iron",      names = { "strong iron lockbox", "strong iron box", "strong iron" } },
  { itemID = 4637,  req = 175, short = "Steel",            names = { "steel lockbox", "steel box" } },
  { itemID = 4638,  req = 225, short = "Reinforced Steel", names = { "reinforced steel lockbox", "reinforced steel box", "reinforced steel" } },
  { itemID = 5758,  req = 225, short = "Mithril",          names = { "mithril lockbox", "mithril box", "mithril lock box" } },
  { itemID = 5759,  req = 225, short = "Thorium",          names = { "thorium lockbox", "thorium box", "thorium lock box" } },
  { itemID = 5760,  req = 225, short = "Eternium",         names = { "eternium lockbox", "eternium box", "eternium lock box" } },
  { itemID = 16882, req = 1,   short = "Battered Junkbox", names = { "battered junkbox", "battered junk box" } },  -- VERIFY (PM: 75)
  { itemID = 16883, req = 70,  short = "Worn Junkbox",     names = { "worn junkbox", "worn junk box" } },          -- VERIFY (PM: 125)
  { itemID = 16884, req = 175, short = "Sturdy Junkbox",   names = { "sturdy junkbox", "sturdy junk box" } },
  { itemID = 16885, req = 250, short = "Heavy Junkbox",    names = { "heavy junkbox", "heavy junk box" } },
}

local SKILL_WORDS = { lockpick = true, lockpicking = true, lp = true, pick = true, picking = true, skill = true }
local NEAR = 2   -- words

-- Explicit "lockpick 250" style number: integer 1..400, not followed by a letter, within NEAR words of a skill word.
local function explicitNumber(gramList)
  local words = {}
  for i = 1, #gramList do
    local g = gramList[i]
    if not g:find(" ", 1, true) then words[#words + 1] = g end   -- single-word grams, in text order
  end
  for i, w in ipairs(words) do
    local n = w:match("^(%d+)$")   -- "50g" / "x20" never match: a letter on either side fails the anchors
    n = n and tonumber(n)
    if n and n >= 1 and n <= 400 then
      for j = math.max(1, i - NEAR), math.min(#words, i + NEAR) do
        if j ~= i and SKILL_WORDS[words[j]] then return n end
      end
    end
  end
end

-- 1) itemID in idSet  2) longest names[] phrase in gramSet  3) explicit number. Box beats number.
-- Returns entry|nil, requiredLevel|nil.
function Lockboxes.Resolve(idSet, gramSet, gramList)
  idSet, gramSet = idSet or {}, gramSet or {}
  for _, e in ipairs(Lockboxes.LIST) do
    if idSet[e.itemID] then return e, e.req end
  end
  local best, bestLen
  for _, e in ipairs(Lockboxes.LIST) do
    for _, name in ipairs(e.names) do
      if gramSet[name] and (not bestLen or #name > bestLen) then best, bestLen = e, #name end
    end
  end
  if best then return best, best.req end
  local n = explicitNumber(gramList or {})
  if n then return nil, n end
  return nil, nil
end
