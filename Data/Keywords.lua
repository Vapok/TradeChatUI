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
Keywords.LF_TRIGGERS = { "lf", "looking for", "lfw", "need", "anyone" }
Keywords.LF_WINDOW = 4
Keywords.LF_NOUNS = {
  "enchanter", "enchanters", "ench", "chanter",
  "alch", "alchemist", "bs", "blacksmith", "tailor", "lw", "leatherworker",
  "engi", "engineer", "crafter", "crafters",
  "port", "portal", "summon", "summons", "lockpick", "lockbox",
  "water", "food", "healthstone",
  "can make", "can craft", "who can",
}

-- Group-finder noise (-> CHATTER unless the line carries a WTS/WTB token).
Keywords.GROUP_WORDS = { "lfg", "lfm" }
Keywords.GROUP_PATTERNS = {          -- Lua patterns applied to plain text (word-bounded by the parser)
  "lf%d+m",
  "lf%s+tank", "lf%s+heal", "lf%s+healer", "lf%s+dps", "lf%s+group",
}
Keywords.DUNGEONS = {
  "rfc", "ragefire", "wc", "wailing caverns", "vc", "deadmines", "sfk", "shadowfang",
  "bfd", "stockade", "stockades", "stocks", "gnomer", "gnomeregan", "rfk", "razorfen",
  "sm", "scarlet monastery", "rfd", "uld", "uldaman", "zf", "zul'farrak", "mara", "maraudon",
  "st", "sunken temple", "brd", "blackrock depths", "lbrs", "ubrs", "brs", "strat", "stratholme",
  "scholo", "scholomance", "dm", "dire maul", "dme", "dmw", "dmn",
  "mc", "molten core", "bwl", "onyxia", "ony", "zg", "aq20", "aq40", "naxx", "naxxramas",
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
}
