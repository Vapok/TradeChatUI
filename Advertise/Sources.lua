-- Advertise/Sources.lua: pure source-chip / row model for the Advertise page (AD-03 section 6.2). ZERO WoW API calls.
local _, ns = ...

local AdSources = {}
ns.AdSources = AdSources

local EMDASH = "\226\128\148"
local TIP = " " .. EMDASH .. " tip appreciated"   -- AD-02 10.3 (matches AdvertisePage TIP_SUFFIX)

-- tier: 1 crafting, 2 gathering-with-recipes, 3 secondary. Herbalism/Skinning/Fishing never get a chip.
AdSources.RECIPE_PROFESSIONS = { Alchemy = 1, Blacksmithing = 1, Enchanting = 1, Engineering = 1, Leatherworking = 1,
                                 Tailoring = 1, Mining = 2, Cooking = 3, ["First Aid"] = 3 }

-- AD-05 3.10: static icon paths (pure strings, no runtime lookups). Painted via W.SafeIcon, so a bad path shows "?".
local ICON_DIR = "Interface\\Icons\\"
local FALLBACK_ICON = ICON_DIR .. "INV_Misc_QuestionMark"
AdSources.ICONS = {
  Enchanting = ICON_DIR .. "Trade_Engraving", Mining = ICON_DIR .. "Trade_Mining",
  Alchemy = ICON_DIR .. "Trade_Alchemy", Blacksmithing = ICON_DIR .. "Trade_BlackSmithing",
  Engineering = ICON_DIR .. "Trade_Engineering", Leatherworking = ICON_DIR .. "Trade_LeatherWorking",
  Tailoring = ICON_DIR .. "Trade_Tailoring", Cooking = ICON_DIR .. "INV_Misc_Food_15",
  ["First Aid"] = ICON_DIR .. "Spell_Holy_SealOfSacrifice",
  BAGS = ICON_DIR .. "INV_Misc_Bag_08", FALLBACK = FALLBACK_ICON,
}

function AdSources.IconFor(entry, classFile)
  if type(entry) ~= "table" then return FALLBACK_ICON end
  if entry.kind == "SERVICES" then
    if type(classFile) == "string" and classFile ~= "" then return ICON_DIR .. "ClassIcon_" .. classFile end
    return FALLBACK_ICON
  elseif entry.kind == "BAGS" then
    return AdSources.ICONS.BAGS
  elseif entry.kind == "PROFESSION" then
    return AdSources.ICONS[entry.name] or FALLBACK_ICON
  end
  return FALLBACK_ICON
end

local function count(t)
  local n = 0
  if type(t) == "table" then for _ in pairs(t) do n = n + 1 end end
  return n
end

local function servicesOf(profile, fn)
  if type(fn) ~= "function" then return {} end
  local ok, list = pcall(fn, profile and profile.class)
  return (ok and type(list) == "table") and list or {}
end

function AdSources.List(profile, servicesFn)
  profile = type(profile) == "table" and profile or {}
  local profs = {}
  if type(profile.professions) == "table" then
    for skillLine, p in pairs(profile.professions) do
      local tier = type(p) == "table" and type(p.name) == "string" and AdSources.RECIPE_PROFESSIONS[p.name]
      if tier then
        local n = count(p.known)
        local scanned = (tonumber(p.scannedAt) or 0) > 0
        profs[#profs + 1] = { key = "PROFESSION:" .. tostring(skillLine), kind = "PROFESSION", name = p.name,
          count = n, scanned = scanned, skillLine = skillLine, tier = tier,
          label = scanned and ("%s (%d)"):format(p.name, n) or (p.name .. " (" .. EMDASH .. ")") }
      end
    end
  end
  table.sort(profs, function(a, b)
    if a.tier ~= b.tier then return a.tier < b.tier end
    if a.name ~= b.name then return a.name < b.name end
    return tostring(a.skillLine) < tostring(b.skillLine)
  end)
  local out = profs
  for _, e in ipairs(out) do e.icon = AdSources.IconFor(e) end
  local sn = #servicesOf(profile, servicesFn)
  if sn > 0 then
    out[#out + 1] = { key = "SERVICES", kind = "SERVICES", name = "Class Services", count = sn, scanned = true,
      label = ("Class Services (%d)"):format(sn), icon = AdSources.IconFor({ kind = "SERVICES" }, profile.class) }
  end
  local bn = count(profile.bags)
  out[#out + 1] = { key = "BAGS", kind = "BAGS", name = "Bag Items", count = bn, scanned = true,
    label = ("Bag Items (%d)"):format(bn), icon = AdSources.IconFor({ kind = "BAGS" }) }
  return out
end

local function byName(a, b)
  local x, y = tostring(a.name), tostring(b.name)
  if x ~= y then return x < y end
  return tostring(a.rid or "") < tostring(b.rid or "")
end

-- AD-08 4.1: profession header row. linkState "LINK" (clickable), "CAPTURE" (plain text, open the window once) or
-- "NONE" (the game gives no link: never nag). The stored link is re-validated, so a corrupt value falls back to text.
-- Never sets row.link: that field feeds the hover tooltip path (TCUI-021).
-- TCUI-028 (AD-14 4.2): every row carries "tag", the keyword an insert into an empty box starts with.
function AdSources.HeaderRow(p, skillLine)
  local parse = ns.Util and ns.Util.ParseTradeLink
  local info = parse and parse(p.tradeLink) or nil
  local tail = " " .. EMDASH .. " pst"
  return { header = true, tag = "LFW", skillLine = skillLine, profession = p.name, hasTradeLink = info ~= nil,
    linkState = info and "LINK" or (p.tradeLinkSupported == false and "NONE" or "CAPTURE"),
    name = "Crafting " .. (info and info.label or p.name) .. tail,
    insert = "Crafting " .. (info and p.tradeLink or p.name) .. tail }
end

function AdSources.Rows(key, profile, deps)
  profile = type(profile) == "table" and profile or {}
  deps = type(deps) == "table" and deps or {}
  local rows = {}
  if type(key) == "string" and key:sub(1, 11) == "PROFESSION:" then
    local sl = key:sub(12)
    local p, pkey
    for skillLine, v in pairs(type(profile.professions) == "table" and profile.professions or {}) do
      if tostring(skillLine) == sl then p, pkey = v, skillLine; break end
    end
    if type(p) == "table" and p.name then
      rows[1] = AdSources.HeaderRow(p, pkey)
      local sub = {}
      for rid, name in pairs(type(p.known) == "table" and p.known or {}) do
        sub[#sub + 1] = { name = name, rid = rid, tag = "LFW",
          insert = "|cffffd000|Henchant:" .. rid .. "|h[" .. name .. "]|h|r", link = "enchant:" .. rid,
          difficulty = (p.difficulty and p.difficulty[rid] or nil),
          icon = deps.spellIcon and deps.spellIcon(rid) or nil }
      end
      table.sort(sub, byName)
      for _, r in ipairs(sub) do rows[#rows + 1] = r end
    end
  elseif key == "SERVICES" then
    for _, svc in ipairs(servicesOf(profile, deps.services)) do
      rows[#rows + 1] = { name = svc.label, tag = "LFW",
        insert = svc.skill and (svc.label .. " (%sl%)" .. TIP) or (svc.label .. TIP) }
    end
  elseif key == "BAGS" then
    for id, n in pairs(type(profile.bags) == "table" and profile.bags or {}) do
      local link, name
      if deps.itemLink then link, name = deps.itemLink(id) end
      rows[#rows + 1] = { name = name or tostring(id), link = link, insert = link, count = n, tag = "WTS",
        icon = deps.itemIcon and deps.itemIcon(id) or nil }
    end
    table.sort(rows, byName)
  end
  for _, r in ipairs(rows) do r.search = tostring(r.name or ""):lower() end
  return rows
end

function AdSources.Filter(rows, query)
  query = tostring(query or ""):match("^%s*(.-)%s*$"):lower()
  if query == "" then return rows end
  local out = {}
  for _, r in ipairs(rows or {}) do
    if not r.header and (r.search or ""):find(query, 1, true) then out[#out + 1] = r end
  end
  return out
end

function AdSources.DefaultKey(list)
  for _, e in ipairs(list or {}) do if e.kind == "PROFESSION" then return e.key end end
  for _, e in ipairs(list or {}) do if e.key == "SERVICES" then return "SERVICES" end end
  return "BAGS"
end
