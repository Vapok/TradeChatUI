-- Profile/Relevance.lua: PURE character-relevance engine (AD-01 §6.3). Zero WoW calls at load or in scoring.
-- Relevance.Score(listing, profile, toggles, itemInfoFn) -> { canHelp = {m...}, mightBuy = {m...}, pending = {[itemID]=true} }
-- Relevance.ScoreInto(listing, profile?, toggles?, itemInfoFn?) writes listing.matches / listing.pendingItems.
-- m = { category, detail, sentence }. First match per category wins; every recorded intent is evaluated (O-4),
-- so a mixed WTS+WTB line may appear in BOTH personal tabs.
-- itemInfoFn(itemID) -> { name, classID, subClassID, minLevel, bindType } or nil (not cached => pending, never an error).
local addonName, ns = ...

local Relevance = {}
ns.Relevance = Relevance

Relevance.DEFAULT_TOGGLES = {
  knownRecipes = true, classServices = true, bagItems = true, watchlist = true, professionServices = true,
  unlearnedRecipes = true, professionMats = true, classItems = false,
}

local RECIPE_CLASS = 9          -- Enum.ItemClass.Recipe (constant: no WoW access at load)
local CONSUMABLE_CLASS, ARMOR_CLASS = 0, 4
local BIND_ON_EQUIP = 2
local MAX_GRAM, MIN_RECIPE_PHRASE = 8, 4
local RECIPE_PREFIXES = { "plans", "recipe", "pattern", "formula", "schematic", "manual", "design", "technique" }

-- Adapter hook: Scanner installs the real item-info provider; nil => items are treated as unknown (no pending).
local defaultInfoFn
function Relevance.SetItemInfoFn(fn) defaultInfoFn = type(fn) == "function" and fn or nil end

----------------------------------------------------------------------
-- Text helpers
----------------------------------------------------------------------
-- lowercase, apostrophes dropped, other punctuation -> space, collapsed.
local function norm(s)
  s = tostring(s or ""):lower():gsub("'", ""):gsub("[^%w%s]", " "):gsub("%s+", " ")
  return (s:gsub("^ ", ""):gsub(" $", ""))
end
Relevance.Normalize = norm

local function stripPrefix(name)
  local pfx, tail = tostring(name or ""):match("^%s*(%a+)%s*:%s*(.+)$")
  if pfx then
    local p = pfx:lower()
    for i = 1, #RECIPE_PREFIXES do
      if RECIPE_PREFIXES[i] == p then return tail, true end
    end
  end
  return name, false
end

-- Ordered array of every 1..MAX_GRAM word n-gram of the normalized text, plus a lookup set.
local function buildGrams(plain)
  local words = {}
  for w in norm(plain):gmatch("%S+") do words[#words + 1] = w end
  local list, set = {}, {}
  for i = 1, #words do
    local g
    for n = 0, MAX_GRAM - 1 do
      local w = words[i + n]
      if not w then break end
      g = g and (g .. " " .. w) or w
      list[#list + 1] = g
      set[g] = true
    end
  end
  return list, set
end

local function firstIn(list, lookup)
  for i = 1, #list do
    local v = lookup[list[i]]
    if v then return v, list[i] end
  end
end

----------------------------------------------------------------------
-- Profile preparation (index built once per scorer)
----------------------------------------------------------------------
local ARMOR_CLOTH, ARMOR_LEATHER, ARMOR_MAIL, ARMOR_PLATE, ARMOR_SHIELD = 1, 2, 3, 4, 6
local function allowedArmor(class, level)
  level = tonumber(level) or 1
  if class == "MAGE" or class == "WARLOCK" or class == "PRIEST" then return { [ARMOR_CLOTH] = true } end
  if class == "ROGUE" or class == "DRUID" then return { [ARMOR_LEATHER] = true } end
  if class == "HUNTER" then return { [level < 40 and ARMOR_LEATHER or ARMOR_MAIL] = true } end
  if class == "SHAMAN" then return { [level < 40 and ARMOR_LEATHER or ARMOR_MAIL] = true, [ARMOR_SHIELD] = true } end
  if class == "WARRIOR" or class == "PALADIN" then
    return { [level < 40 and ARMOR_MAIL or ARMOR_PLATE] = true, [ARMOR_SHIELD] = true }
  end
  return {}
end

local function prepare(profile)
  profile = type(profile) == "table" and profile or {}
  local P = {
    profile = profile, class = profile.class, level = tonumber(profile.level) or 1,
    knownByName = {}, knownByID = {}, outputKnown = {}, unlearnedPhrase = {}, unlearnedNames = {},
    mats = {}, bags = profile.bags or {}, bank = (profile.bank and profile.bank.items) or {},
    watch = {}, services = {}, profNames = {},
  }
  local profs = type(profile.professions) == "table" and profile.professions or {}
  for _, prof in pairs(profs) do
    if type(prof.name) == "string" and prof.name ~= "" then P.profNames[prof.name] = true end
    for rid, name in pairs(prof.known or {}) do
      P.knownByID[rid] = name
      local n = norm(name)
      if #n >= MIN_RECIPE_PHRASE then P.knownByName[n] = name end
    end
  end
  for _, prof in pairs(profs) do
    for itemID, rid in pairs(prof.outputs or {}) do
      if prof.known and prof.known[rid] then P.outputKnown[itemID] = prof.known[rid] end
    end
    for itemID in pairs(prof.mats or {}) do P.mats[itemID] = prof.name or "your profession" end
    for _, name in pairs(prof.unlearned or {}) do
      local base = norm((stripPrefix(name)))
      if base ~= "" and not P.knownByName[base] then
        P.unlearnedNames[base] = name
        for i = 1, #RECIPE_PREFIXES do P.unlearnedPhrase[RECIPE_PREFIXES[i] .. " " .. base] = name end
      end
    end
  end
  for _, w in ipairs(profile.watchlist or {}) do
    local label = w.name or w.text
    local n = norm(label)
    if (w.itemID or n ~= "") then P.watch[#P.watch + 1] = { itemID = w.itemID, phrase = n, label = label } end
  end
  local spells = profile.spells or {}
  if ns.ClassServices then
    for _, svc in ipairs(ns.ClassServices.ForClass(profile.class)) do
      local known = false
      for _, sid in ipairs(svc.spellIDs) do if spells[sid] then known = true; break end end
      if known and P.level >= (svc.minLevel or 1) then
        local pats = {}
        for _, p in ipairs(svc.patterns) do pats[norm(p)] = true end
        local dests
        if svc.destinations then
          dests = {}
          for _, d in ipairs(svc.destinations) do dests[norm(d)] = d end
        end
        P.services[#P.services + 1] = { svc = svc, patterns = pats, dests = dests }
      end
    end
  end
  return P
end

----------------------------------------------------------------------
-- Rules
----------------------------------------------------------------------
local function enabled(toggles, key)
  local v = toggles and toggles[key]
  if v == nil then return Relevance.DEFAULT_TOGGLES[key] end
  return v and true or false
end

local function match(category, detail, sentence)
  return { category = category, detail = detail, sentence = sentence }
end

local function ruleKnown(P, ctx)
  for _, id in ipairs(ctx.itemIDs) do
    if P.outputKnown[id] then return match("KNOWN_RECIPE", P.outputKnown[id], "You know: " .. P.outputKnown[id]) end
  end
  for _, l in ipairs(ctx.links) do
    if l.kind ~= "item" and l.id and P.knownByID[l.id] then
      return match("KNOWN_RECIPE", P.knownByID[l.id], "You know: " .. P.knownByID[l.id])
    end
  end
  local name = firstIn(ctx.gramList, P.knownByName)
  if name then return match("KNOWN_RECIPE", name, "You know: " .. name) end
end

local function ruleService(P, ctx)
  for _, s in ipairs(P.services) do
    repeat   -- Lua 5.1: no goto; `break` acts as continue
      if not firstIn(ctx.gramList, s.patterns) then break end
      local detail = s.svc.label
      if s.dests then
        local d = firstIn(ctx.gramList, s.dests)
        if d then detail = s.svc.label .. " (" .. d .. ")" end
      end
      if s.svc.id == "ROGUE_LOCKPICK" and ns.Lockboxes then
        local box, req = ns.Lockboxes.Resolve(ctx.idSet, ctx.gramSet, ctx.gramList)
        local have = P.profile.skills and P.profile.skills.lockpicking   -- number or nil (unknown)
        if req and have and req > have then break end                    -- too high for this rogue: exclude
        detail = box and ("Lockpicking \194\183 " .. box.short .. " (req " .. req .. ")")
          or (req and ("Lockpicking (req " .. req .. ")") or s.svc.label)
      end
      return match("CLASS_SERVICE", detail, "Class service: " .. s.svc.label)
    until true
  end
end

-- LF intent ONLY (conservative: a WTB for "enchanting mats" must not match). Names come from the login profession list.
local function ruleProfession(P, ctx)
  for _, name in ipairs(ctx.professionsSorted) do
    if P.profNames[name] then return match("PROFESSION", name, "You have: " .. name) end
  end
end

local function ruleBag(P, ctx, infoFn)
  local function sentence(count, where) return "In your " .. where .. " (x" .. count .. ")" end
  for _, id in ipairs(ctx.itemIDs) do
    if (P.bags[id] or 0) > 0 then return match("BAG_ITEM", tostring(id), sentence(P.bags[id], "bags")) end
    if (P.bank[id] or 0) > 0 then return match("BAG_ITEM", tostring(id), sentence(P.bank[id], "bank")) end
  end
  if infoFn then   -- exact item-name phrase for unlinked requests; only cached names are considered
    for _, store in ipairs({ { P.bags, "bags" }, { P.bank, "bank" } }) do
      for id, count in pairs(store[1]) do
        if count > 0 then
          local info = infoFn(id)
          local n = info and info.name and norm(info.name)
          if n and #n >= MIN_RECIPE_PHRASE and ctx.gramSet[n] then
            return match("BAG_ITEM", info.name, sentence(count, store[2]))
          end
        end
      end
    end
  end
end

local function ruleWatch(P, ctx)
  for _, w in ipairs(P.watch) do
    if w.itemID and ctx.idSet[w.itemID] then return match("WATCHLIST", w.label, "Watchlist") end
    if w.phrase ~= "" and ctx.gramSet[w.phrase] then return match("WATCHLIST", w.label, "Watchlist") end
  end
end

local function ruleUnlearned(P, ctx, infoFn, pending)
  if next(P.unlearnedNames) == nil then return end
  local phrase = firstIn(ctx.gramList, P.unlearnedPhrase)   -- text form: "plans x"
  if phrase then return match("UNLEARNED", phrase, "Unlearned recipe") end
  for _, l in ipairs(ctx.links) do
    if l.kind == "item" and l.id then
      local base, prefixed = stripPrefix(l.name)
      local n = norm(base)
      if prefixed then
        if P.unlearnedNames[n] then return match("UNLEARNED", l.name, "Unlearned recipe") end
      elseif infoFn then
        local info = infoFn(l.id)
        if info == nil then
          pending[l.id] = true
        elseif info.classID == RECIPE_CLASS then
          local n2 = norm((stripPrefix(info.name or l.name)))
          if P.unlearnedNames[n2] then return match("UNLEARNED", l.name, "Unlearned recipe") end
        end
      end
    end
  end
end

local function ruleMat(P, ctx)
  for _, id in ipairs(ctx.itemIDs) do
    if P.mats[id] then return match("MAT", P.mats[id], "Material for " .. P.mats[id]) end
  end
end

-- Conservative: consumables / BoE armor within level-10..level; no weapons, no gear scoring.
local function ruleClassItem(P, ctx, infoFn, pending)
  if not infoFn then return end
  local armor = allowedArmor(P.class, P.level)
  for _, id in ipairs(ctx.itemIDs) do
    local info = infoFn(id)
    if info == nil then
      pending[id] = true
    else
      local lvl = tonumber(info.minLevel) or 0
      if lvl >= P.level - 10 and lvl <= P.level then
        local ok = info.classID == CONSUMABLE_CLASS
          or (info.classID == ARMOR_CLASS and info.bindType == BIND_ON_EQUIP and armor[info.subClassID])
        if ok then return match("CLASS_ITEM", info.name or tostring(id), "Usable by your class/level") end
      end
    end
  end
end

----------------------------------------------------------------------
-- Public API
----------------------------------------------------------------------
-- Builds a reusable scorer: prepare once, score many listings. fn(listing) -> result table.
function Relevance.NewScorer(profile, toggles, itemInfoFn)
  local P = prepare(profile)
  local infoFn = itemInfoFn or defaultInfoFn
  return function(listing)
    local result = { canHelp = {}, mightBuy = {}, pending = {} }
    if type(listing) ~= "table" then return result end
    local parsed = listing.parsed or {}
    local intents = listing.intents or parsed.intents or {}
    if next(intents) == nil and listing.primary then intents = { [listing.primary] = true } end

    local plain = parsed.plain or listing.text or ""
    local list, set = buildGrams(plain)
    local ids, idSet = {}, {}
    for _, id in ipairs(parsed.itemIDs or {}) do ids[#ids + 1] = id; idSet[id] = true end
    local profsSorted = {}
    for name in pairs(parsed.professions or {}) do profsSorted[#profsSorted + 1] = name end
    table.sort(profsSorted)
    local ctx = { gramList = list, gramSet = set, itemIDs = ids, idSet = idSet, links = parsed.links or {},
                  professionsSorted = profsSorted }
    local pending = result.pending

    if intents.WTB or intents.LF then   -- Can Help (every recorded intent is evaluated: O-4)
      local ch = result.canHelp
      local m
      if enabled(toggles, "knownRecipes") then m = ruleKnown(P, ctx); if m then ch[#ch + 1] = m end end
      if enabled(toggles, "classServices") then m = ruleService(P, ctx); if m then ch[#ch + 1] = m end end
      if intents.LF and enabled(toggles, "professionServices") then
        m = ruleProfession(P, ctx); if m then ch[#ch + 1] = m end
      end
      if enabled(toggles, "bagItems") then m = ruleBag(P, ctx, infoFn); if m then ch[#ch + 1] = m end end
    end
    if intents.WTS then
      local mb = result.mightBuy
      local m
      if enabled(toggles, "watchlist") then m = ruleWatch(P, ctx); if m then mb[#mb + 1] = m end end
      if enabled(toggles, "unlearnedRecipes") then m = ruleUnlearned(P, ctx, infoFn, pending); if m then mb[#mb + 1] = m end end
      if enabled(toggles, "professionMats") then m = ruleMat(P, ctx); if m then mb[#mb + 1] = m end end
      if enabled(toggles, "classItems") then m = ruleClassItem(P, ctx, infoFn, pending); if m then mb[#mb + 1] = m end end
    end
    return result
  end
end

function Relevance.Score(listing, profile, toggles, itemInfoFn)
  return Relevance.NewScorer(profile, toggles, itemInfoFn)(listing)
end

-- Applies a scorer result to the listing. Returns listing.matches.
local function apply(listing, result)
  listing.matches = { canHelp = result.canHelp, mightBuy = result.mightBuy }
  listing.pendingItems = next(result.pending) and result.pending or nil
  return listing.matches
end

-- profile/toggles default to the live character profile and global toggles (adapter use).
function Relevance.ScoreInto(listing, profile, toggles, itemInfoFn)
  if type(listing) ~= "table" then return nil end
  if profile == nil and ns.C then profile = ns.C() end
  if toggles == nil and ns.G then toggles = ns.G().relevance end
  return apply(listing, Relevance.Score(listing, profile, toggles, itemInfoFn))
end

-- Scorer bound to the live profile/toggles, for batch rescoring: Store.RescoreAll(Relevance.LiveScorer()).
function Relevance.LiveScorer()
  local score = Relevance.NewScorer(ns.C and ns.C() or nil, ns.G and ns.G().relevance or nil)
  return function(listing) return apply(listing, score(listing)) end
end
