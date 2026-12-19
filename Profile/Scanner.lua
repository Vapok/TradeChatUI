-- Profile/Scanner.lua: WoW adapter that caches the character profile used by Profile/Relevance.lua (AD-01 §6.1).
-- Every WoW call is rawget-probed and pcall-wrapped; nothing here runs in combat (deferred to PLAYER_REGEN_ENABLED).
-- Recipes are readable ONLY while a profession window is open (R7); professions never opened keep scannedAt = 0.
-- Every scan writes ns.C() and fires TCUI_PROFILE_CHANGED(section); changes coalesce into ONE Store.RescoreAll per 0.25 s.
local addonName, ns = ...

local Scanner = {}
ns.Scanner = Scanner

local BAG_THROTTLE, RESCORE_DELAY, RECIPE_DEBOUNCE, RECIPE_BATCH = 2, 0.25, 0.5, 25

local function api(name) return rawget(_G, name) end
local function ns_(tbl, name)
  local t = rawget(_G, tbl)
  return type(t) == "table" and t[name] or nil
end
local function safe(fn, ...)
  if type(fn) ~= "function" then return false end
  return pcall(fn, ...)   -- all returns pass through (several APIs return many values)
end
local function usable(v) return v ~= nil and not ns.IsSecret(v) end
local function after(delay, fn)
  local after_ = ns_("C_Timer", "After")
  if after_ then after_(delay, fn) else fn() end
end
local function inCombat()
  local f = api("InCombatLockdown")
  if f then local ok, v = safe(f); return ok and v and true or false end
  return false
end

local deferred = {}   -- scan kind -> true (flushed on PLAYER_REGEN_ENABLED)
local function guardCombat(kind)
  if inCombat() then deferred[kind] = true; return true end
  return false
end

local function changed(section) if ns.Bus then ns.Bus:Fire("TCUI_PROFILE_CHANGED", section) end end

local function sameCounts(a, b)
  for k, v in pairs(a) do if b[k] ~= v then return false end end
  for k in pairs(b) do if a[k] == nil then return false end end
  return true
end

----------------------------------------------------------------------
-- Class / level
----------------------------------------------------------------------
function Scanner.ScanClassLevel()
  local c = ns.C()
  local class
  local f = api("UnitClassBase")
  if f then local ok, v = safe(f, "player"); if ok and usable(v) then class = v end end
  if not class and api("UnitClass") then
    local ok, _, v = safe(api("UnitClass"), "player")
    if ok and usable(v) then class = v end
  end
  local level
  if api("UnitLevel") then local ok, v = safe(api("UnitLevel"), "player"); if ok and usable(v) then level = tonumber(v) end end
  local dirty = false
  if class and c.class ~= class then c.class = class; dirty = true end
  if level and c.level ~= level then c.level = level; dirty = true end
  if dirty then changed("class") end
  return dirty
end

----------------------------------------------------------------------
-- Class-service spells (only IDs in Data/ClassServices.lua)
----------------------------------------------------------------------
local function spellKnown(id)
  local probes = { ns_("C_SpellBook", "IsSpellKnown"), api("IsPlayerSpell"), api("IsSpellKnown") }
  for i = 1, 3 do
    if probes[i] then
      local ok, v = safe(probes[i], id)
      if ok and usable(v) and v == true then return true end   -- any true wins; secret => unknown
    end
  end
  return false
end

function Scanner.ScanSpells()
  if guardCombat("spells") then return false end
  local c = ns.C()
  if not (ns.ClassServices and c.class) then return false end
  local spells = {}
  for _, id in ipairs(ns.ClassServices.SpellIDsForClass(c.class)) do
    if spellKnown(id) then spells[id] = true end
  end
  local dirty = not sameCounts(spells, c.spells or {})
  c.spells = spells
  if dirty then changed("spells") end
  return dirty
end

-- `/tcui debug spells`: prints which service spells this character knows (verify data table in game).
function Scanner.DebugSpells()
  local c = ns.C()
  local out = {}
  for _, svc in ipairs(ns.ClassServices.ForClass(c.class)) do
    local known = {}
    for _, id in ipairs(svc.spellIDs) do if spellKnown(id) then known[#known + 1] = id end end
    out[#out + 1] = ("%s: %s"):format(svc.id, #known > 0 and table.concat(known, ",") or "none")
  end
  return out
end

----------------------------------------------------------------------
-- Bags / bank (tradeable only: isBound items excluded)
----------------------------------------------------------------------
local function scanContainers(bagList)
  local numSlots, getInfo = ns_("C_Container", "GetContainerNumSlots"), ns_("C_Container", "GetContainerItemInfo")
  if not (numSlots and getInfo) then return nil end
  local items = {}
  for _, bag in ipairs(bagList) do
    local okN, n = safe(numSlots, bag)
    if okN and usable(n) and type(n) == "number" then
      for slot = 1, n do
        local ok, info = safe(getInfo, bag, slot)
        if ok and type(info) == "table" and usable(info.itemID) and info.isBound ~= true then
          items[info.itemID] = (items[info.itemID] or 0) + (tonumber(info.stackCount) or 1)
        end
      end
    end
  end
  return items
end

function Scanner.ScanBags()
  if guardCombat("bags") then return false end
  local last = rawget(_G, "NUM_BAG_SLOTS")
  local bags = {}
  for b = 0, (type(last) == "number" and last or 4) do bags[#bags + 1] = b end
  local items = scanContainers(bags)
  if not items then return false end
  local c = ns.C()
  local dirty = not sameCounts(items, c.bags or {})
  c.bags = items
  if dirty then changed("bags") end
  return dirty
end

function Scanner.ScanBank()
  if guardCombat("bank") then return false end
  local list = {}
  local enum = rawget(_G, "Enum")
  local bankIdx = enum and enum.BagIndex and enum.BagIndex.Bank
  list[#list + 1] = bankIdx or -1
  local first = (rawget(_G, "NUM_BAG_SLOTS") or 4) + 1
  local last = first + (rawget(_G, "NUM_BANKBAGSLOTS") or 7) - 1
  for b = first, last do list[#list + 1] = b end
  local items = scanContainers(list)
  if not items then return false end
  local c = ns.C()
  c.bank = { items = items, scannedAt = ns.Now() }
  changed("bank")
  return true
end

----------------------------------------------------------------------
-- Professions (list + ranks; GetProfessions has nil holes)
----------------------------------------------------------------------
function Scanner.ScanProfessionList()
  local getProfs, getInfo = api("GetProfessions"), api("GetProfessionInfo")
  if not (getProfs and getInfo) then return false end
  local ok, a, b, cI, d, e, f = safe(getProfs)
  if not ok then return false end
  local c = ns.C()
  local seen, any, dirty = {}, false, false
  for _, idx in pairs({ a, b, cI, d, e, f }) do   -- pairs: tolerate nil holes
    if type(idx) == "number" then
      local okI, name, _, rank, max, _, _, skillLine = safe(getInfo, idx)
      if okI and usable(name) and usable(skillLine) and type(skillLine) == "number" then
        any = true
        seen[skillLine] = true
        local p = c.professions[skillLine]
        if not p then
          p = { known = {}, unlearned = {}, outputs = {}, mats = {}, scannedAt = 0 }
          c.professions[skillLine] = p
        end
        if p.name ~= name or p.rank ~= rank or p.max ~= max then dirty = true end
        p.name, p.rank, p.max = name, tonumber(rank) or 0, tonumber(max) or 0
      end
    end
  end
  if any then   -- prune dropped professions only when the list was non-empty
    for id in pairs(c.professions) do
      if not seen[id] then c.professions[id] = nil; dirty = true end
    end
  end
  if dirty then changed("professions") end
  return dirty
end

----------------------------------------------------------------------
-- Skills (Lockpicking is not a GetProfessions entry; AD-02 §9.2)
----------------------------------------------------------------------
Scanner.LOCKPICKING_SKILL_ID = 633

local function effectiveOf(info)
  if type(info) ~= "table" then return nil end
  local rank, mod = info.skillLevel or info.rank, info.skillModifier or info.modifier
  if not usable(rank) or type(rank) ~= "number" then return nil end
  if not usable(mod) or type(mod) ~= "number" then mod = 0 end
  return rank + math.max(0, mod)
end

-- Returns effective|nil, rank, modifier (for debug). ByID(633) first, then a by-name scan of the skill lines.
function Scanner.ReadLockpicking()
  local S = rawget(_G, "C_SkillInfo")
  if type(S) ~= "table" then return nil end
  if type(S.GetSkillLineInfoByID) == "function" then
    local ok, info = pcall(S.GetSkillLineInfoByID, Scanner.LOCKPICKING_SKILL_ID)
    if ok then
      local eff = effectiveOf(info)
      if eff then return eff, info.skillLevel or info.rank, info.skillModifier or info.modifier or 0 end
    end
  end
  local getLines = S.GetSkillLines or S.GetAllSkillLines
  local getInfo = S.GetSkillLineInfo
  if type(getLines) == "function" and type(getInfo) == "function" then
    local okL, lines = pcall(getLines)
    if okL and type(lines) == "table" then
      for _, line in pairs(lines) do
        local okI, info = pcall(getInfo, line)
        if okI and type(info) == "table" and usable(info.skillLineName or info.name) then
          local nm = tostring(info.skillLineName or info.name):lower()
          if nm == "lockpicking" or nm:find("lockpicking", 1, true) then
            local eff = effectiveOf(info)
            if eff then return eff, info.skillLevel or info.rank, info.skillModifier or info.modifier or 0 end
          end
        end
      end
    end
  end
  return nil
end

function Scanner.ScanSkills()
  local c = ns.C()
  if type(c) ~= "table" then return false end
  local ok, eff = pcall(Scanner.ReadLockpicking)
  if not ok then eff = nil end
  local old = c.skills and c.skills.lockpicking
  if eff == nil and c.skills == nil then return false end
  c.skills = c.skills or {}
  c.skills.lockpicking = eff
  if old ~= eff then changed("skills"); return true end
  return false
end

-- Live ranks right now: { [lowerName] = rank }. Never errors.
function Scanner.LiveSkillRanks()
  local out = {}
  pcall(function()
    local lp = Scanner.ReadLockpicking()
    if lp then out.lockpicking = lp end
    local getProfs, getInfo = api("GetProfessions"), api("GetProfessionInfo")
    if getProfs and getInfo then
      local ok, a, b, cI, d, e, f = safe(getProfs)
      if ok then
        for _, idx in pairs({ a, b, cI, d, e, f }) do
          if type(idx) == "number" then
            local okI, name, _, rank = safe(getInfo, idx)
            if okI and usable(name) and type(name) == "string" and usable(rank) and type(rank) == "number" then
              out[name:lower()] = rank
            end
          end
        end
      end
    end
  end)
  return out
end

----------------------------------------------------------------------
-- Recipes: ONLY while a profession window is open. Batched, atomic assignment at the end.
----------------------------------------------------------------------
local scanGen = 0
local function someoneElsesBook()
  local T = rawget(_G, "C_TradeSkillUI")
  if type(T) ~= "table" then return true end
  for _, name in ipairs({ "IsNPCCrafting", "IsTradeSkillLinked", "IsTradeSkillGuild", "IsTradeSkillGuildMember" }) do
    if T[name] then
      local ok, v = safe(T[name])
      if ok and usable(v) and v then return true end
    end
  end
  return false
end

function Scanner.ScanRecipes()
  if guardCombat("recipes") then return false end
  local T = rawget(_G, "C_TradeSkillUI")
  if type(T) ~= "table" or someoneElsesBook() then return false end
  if T.IsTradeSkillReady then
    local okR, ready = safe(T.IsTradeSkillReady)
    if okR and ready == false then return false end
  end
  if T.IsDataSourceChanging then
    local okC, changing = safe(T.IsDataSourceChanging)
    if okC and changing == true then return false end
  end
  local okB, base = safe(T.GetBaseProfessionInfo)
  if not (okB and type(base) == "table" and usable(base.professionID)) then return false end
  local okI, ids = safe(T.GetAllRecipeIDs or T.GetFilteredRecipeIDs)
  if not (okI and type(ids) == "table") then return false end
  if #ids == 0 then return false end   -- window not populated yet: keep the existing cache, don't stamp scannedAt
  local complete = T.GetAllRecipeIDs ~= nil

  local c = ns.C()
  local pid = base.professionID
  local p = c.professions[pid]
  if not p then
    for id, cand in pairs(c.professions) do   -- fall back to name match
      if cand.name and cand.name == base.professionName then pid, p = id, cand; break end
    end
  end
  if not p then
    p = { name = base.professionName, known = {}, unlearned = {}, outputs = {}, mats = {}, scannedAt = 0 }
    c.professions[pid] = p
  end

  scanGen = scanGen + 1
  local gen = scanGen
  local known, unlearned, outputs, mats, difficulty = {}, {}, {}, {}, {}
  local i, total = 1, #ids
  local function slice()
    if gen ~= scanGen then return end            -- superseded by a newer scan
    if inCombat() then deferred.recipes = true; return end
    local last = math.min(i + RECIPE_BATCH - 1, total)
    for k = i, last do
      local rid = ids[k]
      local okR, info = safe(T.GetRecipeInfo, rid)
      if okR and type(info) == "table" and usable(info.name) then
        if info.learned then
          known[rid] = info.name
          local d = info.relativeDifficulty   -- 0 Optimal, 1 Medium, 2 Easy, 3 Trivial; secret/odd values skipped
          if usable(d) and type(d) == "number" and d >= 0 and d <= 3 and d == math.floor(d) then difficulty[rid] = d end
          if T.GetRecipeOutputItemData then
            local okO, out = safe(T.GetRecipeOutputItemData, rid)
            if okO and type(out) == "table" and usable(out.itemID) then outputs[out.itemID] = rid end
          end
          if T.GetRecipeSchematic then
            local okS, schem = safe(T.GetRecipeSchematic, rid, false)
            if okS and type(schem) == "table" and type(schem.reagentSlotSchematics) == "table" then
              for _, slot in ipairs(schem.reagentSlotSchematics) do
                for _, reagent in ipairs(slot.reagents or {}) do
                  if usable(reagent.itemID) then mats[reagent.itemID] = true end
                end
              end
            end
          end
        else
          unlearned[rid] = info.name
        end
      end
    end
    i = last + 1
    if i <= total then
      after(0, slice)
    else
      p.known, p.unlearned, p.outputs, p.mats = known, unlearned, outputs, mats
      p.difficulty = difficulty
      p.scannedAt = ns.Now()
      p.scanComplete = complete
      changed("professions")
    end
  end
  slice()
  return true
end

----------------------------------------------------------------------
-- Async item info (GET_ITEM_INFO_RECEIVED / ITEM_DATA_LOAD_RESULT)
----------------------------------------------------------------------
local requested = {}   -- itemID -> true while a load is outstanding
local infoCache = {}   -- itemID -> info table (positive results only)

-- Relevance item-info provider: nil while uncached (a load is requested), never errors.
function Scanner.ItemInfo(itemID)
  local hit = infoCache[itemID]
  if hit then return hit end
  local getInfo = ns_("C_Item", "GetItemInfo") or api("GetItemInfo")
  if getInfo then
    local ok, name, _, _, _, minLevel, _, _, _, _, _, _, classID, subClassID, bindType = safe(getInfo, itemID)
    if ok and usable(name) and type(name) == "string" then
      local info = { name = name, minLevel = minLevel, classID = classID, subClassID = subClassID, bindType = bindType }
      infoCache[itemID] = info
      return info
    end
  end
  if not requested[itemID] then
    requested[itemID] = true
    local req = ns_("C_Item", "RequestLoadItemDataByID")
    if req then safe(req, itemID) end
  end
  return nil
end

function Scanner.OnItemInfo(itemID, success)
  if type(itemID) ~= "number" or not requested[itemID] then return false end
  requested[itemID] = nil
  if success == false then return false end   -- nothing new to learn
  changed("items")
  return true
end

----------------------------------------------------------------------
-- Coalesced rescore (<= 1 RescoreAll per 0.25 s)
----------------------------------------------------------------------
local rescorePending = false
function Scanner.FlushRescore()
  rescorePending = false
  if ns.Store and ns.Relevance then ns.Store.RescoreAll(ns.Relevance.LiveScorer()) end
end

local function scheduleRescore()
  if rescorePending then return end
  rescorePending = true
  after(RESCORE_DELAY, Scanner.FlushRescore)
end

----------------------------------------------------------------------
-- Event routing
----------------------------------------------------------------------
local gen = { recipes = 0, skill = 0 }
local lastBags = -math.huge
local bagPending = false

local function debounced(key, delay, fn)
  gen[key] = gen[key] + 1
  local mine = gen[key]
  after(delay, function() if mine == gen[key] then fn() end end)
end

local handlers = {}
handlers.TRADE_SKILL_SHOW = function() debounced("recipes", RECIPE_DEBOUNCE, Scanner.ScanRecipes) end
handlers.TRADE_SKILL_LIST_UPDATE = handlers.TRADE_SKILL_SHOW
handlers.SKILL_LINES_CHANGED = function() debounced("skill", 1, function() Scanner.ScanProfessionList(); Scanner.ScanSkills() end) end
handlers.LEARNED_SPELL_IN_TAB = function() Scanner.ScanSpells() end
handlers.PLAYER_LEVEL_UP = function() Scanner.ScanClassLevel(); Scanner.ScanSpells() end
handlers.BANKFRAME_OPENED = function() Scanner.ScanBank() end
handlers.GET_ITEM_INFO_RECEIVED = function(itemID, success) Scanner.OnItemInfo(itemID, success) end
handlers.ITEM_DATA_LOAD_RESULT = handlers.GET_ITEM_INFO_RECEIVED
handlers.BAG_UPDATE_DELAYED = function()
  local now = ns.Clock()
  if now - lastBags >= BAG_THROTTLE then
    lastBags = now
    Scanner.ScanBags()
  elseif not bagPending then   -- trailing scan so the last change inside the window is never lost
    bagPending = true
    after(BAG_THROTTLE - (now - lastBags), function()
      bagPending = false
      lastBags = ns.Clock()
      Scanner.ScanBags()
    end)
  end
end
handlers.PLAYER_REGEN_ENABLED = function()
  local todo = deferred
  deferred = {}
  if todo.spells then Scanner.ScanSpells() end
  if todo.bags then Scanner.ScanBags() end
  if todo.bank then Scanner.ScanBank() end
  if todo.recipes then Scanner.ScanRecipes() end
end

function Scanner.OnEvent(event, ...)
  local h = handlers[event]
  if h then h(...) end
end

local frame
if rawget(_G, "CreateFrame") then
  frame = CreateFrame("Frame")
  for event in pairs(handlers) do pcall(frame.RegisterEvent, frame, event) end   -- unknown events must not break load
  frame:SetScript("OnEvent", function(_, event, ...) ns.SafeCall(Scanner.OnEvent, event, ...) end)
  Scanner.frame = frame
end

function Scanner.Init()
  Scanner.ScanClassLevel()
  Scanner.ScanSpells()
  Scanner.ScanBags()
  Scanner.ScanSkills()
  after(3, function() Scanner.ScanProfessionList(); Scanner.ScanSkills() end)
end

ns.Bus:Register("TCUI_PLAYER_LOGIN", Scanner, Scanner.Init)
ns.Bus:Register("TCUI_PROFILE_CHANGED", Scanner, scheduleRescore)
ns.Bus:Register("TCUI_SETTINGS_CHANGED", Scanner, function(path)
  if path == "*" or (type(path) == "string" and path:find("^relevance")) then scheduleRescore() end
end)

if ns.Relevance and ns.Relevance.SetItemInfoFn then ns.Relevance.SetItemInfoFn(Scanner.ItemInfo) end
