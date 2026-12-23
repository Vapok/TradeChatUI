-- Data/Keywords.lua: PURE enUS data tables for Engine/Parser.lua (AD-01 §5.2, D10). No WoW API calls.
local addonName, ns = ...

local Keywords = {}
ns.Keywords = Keywords

-- Base channel names treated as Trade (AD-01 §5.4).
Keywords.TRADE_BASE_NAMES = { "trade" }

-- Intent tokens. All matched on word boundaries against the lowercased plain text.
Keywords.WTS = { "wts", "selling", "sell", "for sale", "lf buyer", "lf buyers" }
Keywords.WTB = { "wtb", "buying", "buy" }

-- "lf" / "looking for" immediately followed by an ITEM link is a WTB.
Keywords.LF_ITEM_TRIGGERS = { "lf", "looking for" }

-- LF (service): a trigger followed by a service noun within LF_WINDOW words.
-- "lfw" is NOT a request: it is a crafter advert (see OFFER_TRIGGERS, TCUI-011).
Keywords.LF_TRIGGERS = { "lf", "looking for", "need", "anyone" }
-- Crafter-offering-work phrases: they classify as WTS (service offer, badge LFW) anywhere in the line (TCUI-028).
Keywords.OFFER_TRIGGERS = { "lfw", "lf work", "looking for work" }
Keywords.LF_WINDOW = 4
-- TCUI-027 (AD-13): service offers without WTS/LFW. A service subject plus an offer signal, unless the sender is asking.
Keywords.OFFER_SIGNALS = {
  "pst", "pm me", "whisper me", "message me", "msg me",
  "tips appreciated", "tip appreciated", "tips welcome", "tips optional",
  "tips not required", "tips not expected", "no tip needed", "no tips needed",
  "your mats", "ur mats", "free mats",
  "let me pop", "let me open", "let me pick", "let me unlock", "let me craft",
  "let me make", "let me enchant", "let me port", "let me summon",
}
Keywords.OFFER_VETO = {          -- the sender is asking, not offering
  "lf", "looking for", "need", "anyone", "anybody", "someone", "somebody",
  "who can", "can you", "can u", "could you", "can a", "can any",
  "if you know", "do you know", "know where", "know a", "know any", "trainer",
  "any1", "any one", "some1", "are there", "is there", "can i get", "can i have", "could i get",
  "want a", "want an", "wanting", "wanted", "seeking", "in search of", "iso", "looking 4",
  "paying", "will pay", "can pay", "tipping", "will tip", "can tip",
  "enchant my", "open my", "unlock my", "pick my",
}
-- "any <crafter>" asks for one; bare "any" is common in offers ("any lockbox", "any city", "any enchant you want").
for _, noun in ipairs({
  "enchanter", "enchanters", "ench", "chanter", "chanters", "alchemist", "alchemists", "alch",
  "blacksmith", "blacksmiths", "bs", "weaponsmith", "armorsmith", "smith", "smiths", "tailor", "tailors",
  "leatherworker", "leatherworkers", "lw", "engineer", "engineers", "engi", "engy", "crafter", "crafters",
  "rogue", "rogues", "mage", "mages", "warlock", "warlocks",
}) do Keywords.OFFER_VETO[#Keywords.OFFER_VETO + 1] = "any " .. noun end
Keywords.QUESTION_STARTERS = { how = true, where = true, what = true, why = true, which = true,
  who = true, does = true, is = true }
Keywords.LF_NOUNS = {
  "enchanter", "enchanters", "ench", "chanter", "enchant", "enchants", "enchanting",
  "alch", "alchemist", "bs", "blacksmith", "blacksmithing", "tailor", "lw", "leatherworker",
  "engi", "engineer", "crafter", "crafters",
  "weaponsmith", "armorsmith", "smith", "alchemy", "transmute", "xmute", "tailoring",
  "leatherworking", "engineering", "rogue", "lockpicking", "lock box", "junkbox", "open box",
  "port", "portal", "summon", "summons", "lockpick", "lockbox",
  "water", "food", "healthstone",
  "can make", "can craft", "who can", "someone to open", "anyone to open",
}

-- Group-finder noise (-> CHATTER unless the line carries a WTS/WTB token).
Keywords.GROUP_WORDS = { "lfg", "lfm" }
Keywords.GROUP_PATTERNS = {          -- Lua patterns applied to plain text (word-bounded by the parser)
  "lf%d+m",
  "lf%s+tank", "lf%s+heal", "lf%s+healer", "lf%s+dps", "lf%s+group",
}
-- TCUI-028 (AD-14 2.2): "lf <group word>" is group finding, wherever it sits in the line.
Keywords.LF_GROUP_WORDS = {
  tank = true, tanks = true, heal = true, heals = true, healer = true, healers = true, dps = true,
  group = true, grp = true, party = true, guild = true, raid = true, quest = true, quests = true,
  questing = true, dungeon = true, instance = true,
}
Keywords.LF_FILLERS = {
  a = true, an = true, the = true, one = true, two = true, three = true, more = true, last = true,
  another = true, some = true, any = true, good = true, melee = true, ranged = true,
}
-- Non-item link kinds that make an LF line a service request.
Keywords.SERVICE_LINK_KINDS = { enchant = true, trade = true, spell = true }
-- A class named beside an item link is a class-service request ("LF rogue [Thorium Lockbox]"); without one it is not.
Keywords.LF_CLASS_WORDS = { "rogue", "rogues", "mage", "mages", "warlock", "warlocks" }

Keywords.DUNGEONS = {
  "rfc", "ragefire", "wc", "wailing caverns", "vc", "deadmines", "sfk", "shadowfang",
  "bfd", "stockade", "stockades", "stocks", "gnomer", "gnomeregan", "rfk", "razorfen",
  "sm", "scarlet monastery", "rfd", "uld", "uldaman", "zf", "zul'farrak", "mara", "maraudon",
  "st", "sunken temple", "brd", "blackrock depths", "lbrs", "ubrs", "brs", "strat", "stratholme",
  "scholo", "scholomance", "dm", "dire maul", "dme", "dmw", "dmn",
  "mc", "molten core", "bwl", "onyxia", "ony", "zg", "aq20", "aq40", "naxx", "naxxramas",
}

-- TCUI-013 (AD-03 §3.1): service routing words. Matched frontier-bounded on the work text WITH ITEM LINKS REMOVED
-- (so [Formula: Enchant Chest], [Thorium Lockbox] never count). Two-letter abbreviations (bs, lw) and bare
-- "craft/crafting" are deliberately excluded (conservative: "WTS crafting mats").
Keywords.SERVICE_ROUTE = {
  -- crafter nouns
  "enchanter", "enchanters", "ench", "chanter", "alchemist", "alchemists", "blacksmith", "blacksmiths",
  "weaponsmith", "armorsmith", "tailor", "tailors", "leatherworker", "leatherworkers", "engineer", "engineers",
  "crafter", "crafters",
  -- service verbs
  "enchant", "enchants", "can make", "can craft", "transmute", "transmutes", "xmute",
  -- class services
  "port", "ports", "portal", "portals", "summon", "summons", "lockpick", "lockpicking", "lockbox", "lockboxes",
  "lock box", "junkbox", "junkboxes", "open box", "pick lock", "unlock",
  "mage water", "mage food", "conjured water", "conjured food", "healthstone", "healthstones",
}

-- Recipe item-name prefixes (profession recipe items).
Keywords.RECIPE_PREFIXES = { "recipe:", "pattern:", "plans:", "formula:", "schematic:", "manual:", "design:" }

-- Profession aliases (lowercase token -> canonical profession name).
Keywords.PROFESSION_ALIASES = {
  alch = "Alchemy", alchemy = "Alchemy", alchemist = "Alchemy",
  bs = "Blacksmithing", blacksmith = "Blacksmithing", blacksmithing = "Blacksmithing",
  ench = "Enchanting", enchant = "Enchanting", enchanter = "Enchanting", enchanting = "Enchanting", chanter = "Enchanting",
  engi = "Engineering", engineer = "Engineering", engineering = "Engineering",
  herb = "Herbalism", herbalism = "Herbalism", herbalist = "Herbalism",
  lw = "Leatherworking", leatherworker = "Leatherworking", leatherworking = "Leatherworking",
  mining = "Mining", miner = "Mining",
  skinning = "Skinning", skinner = "Skinning",
  tailor = "Tailoring", tailoring = "Tailoring",
  cook = "Cooking", cooking = "Cooking",
  fa = "First Aid", ["first aid"] = "First Aid",
  fishing = "Fishing",
  -- TCUI-011 additions (plurals, smith variants, transmute/engy shorthand)
  enchants = "Enchanting", enchanters = "Enchanting",
  weaponsmith = "Blacksmithing", weaponsmithing = "Blacksmithing", armorsmith = "Blacksmithing",
  armorsmithing = "Blacksmithing", smith = "Blacksmithing", blacksmiths = "Blacksmithing",
  transmute = "Alchemy", transmutes = "Alchemy", xmute = "Alchemy", alchemists = "Alchemy",
  tailors = "Tailoring", leatherworkers = "Leatherworking", engineers = "Engineering", engy = "Engineering",
}

-- Crafting/service professions eligible for request matching + LFW (gathering/secondary excluded: conservative).
Keywords.SERVICE_PROFESSIONS = {
  Alchemy = true, Blacksmithing = true, Enchanting = true, Engineering = true,
  Leatherworking = true, Tailoring = true,
}

-- Alias words sorted longest first (built once at load).
Keywords.PROFESSION_WORDS = {}
for word in pairs(Keywords.PROFESSION_ALIASES) do Keywords.PROFESSION_WORDS[#Keywords.PROFESSION_WORDS + 1] = word end
table.sort(Keywords.PROFESSION_WORDS, function(a, b)
  if #a ~= #b then return #a > #b end
  return a < b
end)
