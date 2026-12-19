-- Data/ClassServices.lua: PURE class-service table (AD-01 §6.2). No WoW API calls.
-- A service is relevant only when the character's class matches AND at least one listed spell is known.
-- Spell IDs are data: verify in game with `/tcui debug spells` (Scanner.DebugSpells).
-- Patterns are matched as whole words/phrases against the lowercased, punctuation-stripped listing text.
local addonName, ns = ...

local ClassServices = {}
ns.ClassServices = ClassServices

local PORTAL_DESTINATIONS = {
  "stormwind", "ironforge", "darnassus", "exodar", "orgrimmar", "undercity", "thunder bluff",
  "silvermoon", "shattrath", "theramore", "stonard", "sw", "darn", "org", "uc", "tb", "smc",
}

ClassServices.list = {
  { class = "MAGE", id = "MAGE_PORTAL", label = "Mage Portal", minLevel = 40,
    spellIDs = { 10059, 11416, 11417, 11418, 11419, 11420, 32266, 32267, 33691, 35717, 49360, 49361 },
    patterns = { "port", "portal", "portals" }, destinations = PORTAL_DESTINATIONS },
  { class = "MAGE", id = "MAGE_FOOD", label = "Mage Food/Water", minLevel = 1,
    spellIDs = { 587, 597, 990, 6129, 10144, 10145, 28612, 33717,
                 5504, 5505, 5506, 6127, 10138, 10139, 10140, 37420, 27090 },
    patterns = { "water", "food", "mage water", "mage food", "conjured water", "conjured food" } },
  { class = "ROGUE", id = "ROGUE_LOCKPICK", label = "Lockpicking", minLevel = 16,
    skill = "lockpicking", skillLineID = 633,
    spellIDs = { 1804 },
    patterns = { "lockpick", "lockpicking", "lockbox", "lock box", "open box", "pick lock" } },
  { class = "WARLOCK", id = "LOCK_SUMMON", label = "Warlock Summon", minLevel = 20,
    spellIDs = { 698 },
    patterns = { "summon", "summons" } },
  { class = "WARLOCK", id = "LOCK_HS", label = "Healthstones", minLevel = 10,
    spellIDs = { 6201, 6202, 5699, 11729, 11730, 27230 },
    patterns = { "healthstone", "healthstones", "hs" } },
}

-- class -> array of services (built once at load; pure table work).
ClassServices.byClass = {}
for _, svc in ipairs(ClassServices.list) do
  local t = ClassServices.byClass[svc.class]
  if not t then t = {}; ClassServices.byClass[svc.class] = t end
  t[#t + 1] = svc
end

function ClassServices.ForClass(class)
  return ClassServices.byClass[class] or {}
end

-- All spell IDs relevant to `class` (Scanner only probes these).
function ClassServices.SpellIDsForClass(class)
  local out = {}
  for _, svc in ipairs(ClassServices.ForClass(class)) do
    for _, id in ipairs(svc.spellIDs) do out[#out + 1] = id end
  end
  return out
end
