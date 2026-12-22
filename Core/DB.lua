-- Core/DB.lua: SavedVariables (TradeChatUIDB) schema v3, defaults, clamps, migrations, accessors.
-- PURE apart from reading/writing the TradeChatUIDB SavedVariable handed to DB.Init.
local addonName, ns = ...

local DB = {}
ns.DB = DB

DB.SCHEMA_VERSION = 3

local function copy(v)
  if type(v) ~= "table" then return v end
  local out = {}
  for k, x in pairs(v) do out[k] = copy(x) end
  return out
end

-- AD-01 §4.1 (global part). window.x / window.y are intentionally nil by default.
local function newGlobalDefaults()
  return {
    ttl = 300,
    suppressNativeTrade = true,
    lastSeenChangelogVersion = "",   -- "" = never seen (TCUI-009)
    whisperTemplate = "Hi! Saw your post in Trade — still available?",
    snoozeMinutes = 30,
    whisperExpireMinutes = 15,
    relevance = {
      knownRecipes = true, classServices = true, bagItems = true, professionServices = true,
      watchlist = true, unlearnedRecipes = true, professionMats = true, classItems = false,
    },
    tradeChat = { bufferSize = 300, filter = "TRADE_ONLY", unreadDot = false },
    adDefaults = { interval = 180, spacingEnabled = false, spacingLines = 3 },
    window = { x = nil, y = nil, w = 1000, h = 600, tab = "SELLING" },
    feedFilter = { SELLING = "ALL", BUYING = "ALL", SERVICES = "ALL" },
    launcher = { showBadge = true, playSound = false },
    senderMode = "DIRECT",
    firstRunDone = false,
    launcherTipDone = false,
  }
end

local function newCharDefaults()
  return {
    class = nil, level = 0, lastSeen = 0,
    professions = {}, spells = {}, bags = {},
    bank = { items = {}, scannedAt = 0 },
    watchlist = {}, templates = {},
    activeTemplateId = nil, nextTemplateId = 1,
    snoozes = {},
  }
end

DB.NewGlobalDefaults = newGlobalDefaults
DB.NewCharDefaults = newCharDefaults
DB.DEFAULTS = { schemaVersion = DB.SCHEMA_VERSION, global = newGlobalDefaults(), chars = {} }

----------------------------------------------------------------------
-- Coercion helpers
----------------------------------------------------------------------
local function toBool(v, default)
  if type(v) == "boolean" then return v end
  if v == nil then return default end
  if v == 1 or v == "1" or v == "true" then return true end
  if v == 0 or v == "0" or v == "false" then return false end
  return default
end

local function toNum(v, default, lo, hi, integer)
  if type(v) == "string" then v = tonumber(v) end
  if type(v) ~= "number" or v ~= v or v == math.huge or v == -math.huge then return default end
  if integer then v = math.floor(v + 0.5) end
  if lo and v < lo then v = lo end
  if hi and v > hi then v = hi end
  return v
end
DB.ToBool, DB.ToNum = toBool, toNum

local SNOOZE_CHOICES = { 15, 30, 60, 120 }
local function toSnooze(v, default)
  v = toNum(v, nil, nil, nil, true)
  if not v then return default end
  for i = 1, #SNOOZE_CHOICES do if SNOOZE_CHOICES[i] == v then return v end end
  -- nearest allowed choice
  local best, bestd = default, math.huge
  for i = 1, #SNOOZE_CHOICES do
    local d = math.abs(SNOOZE_CHOICES[i] - v)
    if d < bestd then best, bestd = SNOOZE_CHOICES[i], d end
  end
  return best
end

local function toEnum(v, allowed, default)
  if type(v) == "string" and allowed[v] then return v end
  return default
end

local FILTERS = { TRADE_ONLY = true, ALL = true }
local SENDER_MODES = { DIRECT = true, FALLBACK = true }
local TABS = { SELLING = true, BUYING = true, SERVICES = true, TRADE_CHAT = true, WHISPERS = true,
               ADVERTISE = true }
local FEED_FILTERS = { ALL = true, RELEVANT = true }

-- Validators keyed by dotted path under `global`. fn(value, default) -> sanitized value.
local VALIDATORS = {
  ["ttl"] = function(v, d) return toNum(v, d, 60, 900, true) end,
  ["suppressNativeTrade"] = toBool,
  ["lastSeenChangelogVersion"] = function(v, d)
    if type(v) == "string" and #v <= 32 then return v end
    return d
  end,
  ["whisperTemplate"] = function(v, d) if type(v) == "string" and v ~= "" then return v end return d end,
  ["snoozeMinutes"] = toSnooze,
  ["whisperExpireMinutes"] = function(v, d) return toNum(v, d, 5, 120, true) end,
  ["tradeChat.bufferSize"] = function(v, d) return toNum(v, d, 100, 500, true) end,
  ["tradeChat.filter"] = function(v, d) return toEnum(v, FILTERS, d) end,
  ["tradeChat.unreadDot"] = toBool,
  ["adDefaults.interval"] = function(v, d) return toNum(v, d, 60, 600, true) end,
  ["adDefaults.spacingEnabled"] = toBool,
  ["adDefaults.spacingLines"] = function(v, d) return toNum(v, d, 1, 10, true) end,
  ["window.x"] = function(v) return toNum(v, nil) end,
  ["window.y"] = function(v) return toNum(v, nil) end,
  ["window.w"] = function(v, d) return toNum(v, d, 400, 4000, true) end,
  ["window.h"] = function(v, d) return toNum(v, d, 300, 4000, true) end,
  ["window.tab"] = function(v, d) return toEnum(v, TABS, d) end,
  ["feedFilter.SELLING"] = function(v, d) return toEnum(v, FEED_FILTERS, d) end,
  ["feedFilter.BUYING"] = function(v, d) return toEnum(v, FEED_FILTERS, d) end,
  ["feedFilter.SERVICES"] = function(v, d) return toEnum(v, FEED_FILTERS, d) end,
  ["launcher.showBadge"] = toBool,
  ["launcher.playSound"] = toBool,
  ["senderMode"] = function(v, d) return toEnum(v, SENDER_MODES, d) end,
  ["firstRunDone"] = toBool,
  ["launcherTipDone"] = toBool,
}
for _, k in ipairs({ "knownRecipes", "classServices", "bagItems", "professionServices", "watchlist",
                     "unlearnedRecipes", "professionMats", "classItems" }) do
  VALIDATORS["relevance." .. k] = toBool
end

local function getDefault(path)
  local node = DB.DEFAULTS.global
  for key in path:gmatch("[^%.]+") do
    if type(node) ~= "table" then return nil end
    node = node[key]
  end
  return node
end

-- Legacy / cut keys that must never exist (Gate 1 removals).
local function pruneCut(g)
  g.notify, g.pill = nil, nil
  if type(g.launcher) == "table" then g.launcher.angle, g.launcher.hide = nil, nil end
end

-- Fill missing keys from defaults (never overwrite) and sanitize every known leaf.
local function mergeSanitize(dst, def, prefix)
  for k, dv in pairs(def) do
    local path = prefix and (prefix .. "." .. k) or k
    if type(dv) == "table" then
      if type(dst[k]) ~= "table" then dst[k] = {} end
      mergeSanitize(dst[k], dv, path)
    else
      local fn = VALIDATORS[path]
      if fn then dst[k] = fn(dst[k], dv) elseif dst[k] == nil then dst[k] = dv end
    end
  end
  -- window.x/y default to nil, so they are not in `def`; sanitize them explicitly.
  if prefix == "window" then
    dst.x = VALIDATORS["window.x"](dst.x)
    dst.y = VALIDATORS["window.y"](dst.y)
  end
end

----------------------------------------------------------------------
-- Migrations: [n] upgrades schema (n-1) -> n. Idempotent.
----------------------------------------------------------------------
local LEGACY_GLOBAL_KEYS = {
  "ttl", "suppressNativeTrade", "whisperTemplate", "snoozeMinutes", "relevance", "tradeChat",
  "adDefaults", "window", "launcher", "senderMode", "firstRunDone", "launcherTipDone",
}

DB.MIGRATIONS = {
  -- v0 -> v1: nil or legacy flat table; move known top-level keys into `global`.
  [1] = function(db)
    if type(db.global) ~= "table" then db.global = {} end
    if type(db.chars) ~= "table" then db.chars = {} end
    for i = 1, #LEGACY_GLOBAL_KEYS do
      local k = LEGACY_GLOBAL_KEYS[i]
      if db[k] ~= nil then
        if db.global[k] == nil then db.global[k] = db[k] end
        db[k] = nil
      end
    end
    db.notify, db.pill = nil, nil
  end,
  -- v1 -> v2 (TCUI-010 BR-2): v1 cannot tell "never touched" from "chose OFF", so flip once.
  -- Runs only from schemaVersion 1, so a later manual opt-out persists.
  [2] = function(db)
    if type(db.global) ~= "table" then db.global = {} end
    db.global.suppressNativeTrade = true
    -- lastSeenChangelogVersion intentionally untouched: mergeSanitize fills "" so an upgrade shows the Change Log.
  end,
  -- v2 -> v3 (TCUI-013, AD-03 §3.8): tabs become Selling/Buying/Services; feedFilter filled by mergeSanitize.
  [3] = function(db)
    if type(db.global) ~= "table" then db.global = {} end
    local g = db.global
    if type(g.window) == "table" then
      if g.window.tab == "CAN_HELP" then g.window.tab = "SERVICES"
      elseif g.window.tab == "MIGHT_BUY" then g.window.tab = "SELLING" end
    end
    g.feedFilter = nil
  end,
}
DB.migrations = DB.MIGRATIONS

local function warn(msg)
  if ns.Print then ns.Print(msg) end
end

local function runMigrations(db)
  local from = toNum(db.schemaVersion, 0, 0, nil, true)
  if from > DB.SCHEMA_VERSION then return end        -- written by a newer build: leave version alone
  for v = from + 1, DB.SCHEMA_VERSION do
    local fn = DB.MIGRATIONS[v]
    if fn then
      local ok, err = pcall(fn, db)
      if not ok then
        warn("SavedVariables migration to v" .. v .. " failed (defaults applied): " .. tostring(err))
        break
      end
    end
    db.schemaVersion = v
  end
end

----------------------------------------------------------------------
-- Init / accessors
----------------------------------------------------------------------
local db            -- live TradeChatUIDB
local charKey       -- computed at login
local throwaway     -- returned by C() before the key is known

function DB.Init(saved)
  if type(saved) ~= "table" then saved = {} end
  runMigrations(saved)
  if type(saved.global) ~= "table" then saved.global = {} end
  if type(saved.chars) ~= "table" then saved.chars = {} end
  pruneCut(saved.global)
  mergeSanitize(saved.global, DB.DEFAULTS.global)
  if saved.schemaVersion == nil or saved.schemaVersion < DB.SCHEMA_VERSION then
    saved.schemaVersion = DB.SCHEMA_VERSION
  end
  db = saved
  _G.TradeChatUIDB = saved
  charKey, throwaway = nil, nil
  return saved
end

function DB.Get() return db end

-- Startup surface decision (AD-02 §4.2). Pure; never errors.
-- Returns surface ("WELCOME"|"CHANGELOG"|"NONE"), markSeen (bool).
function DB.StartupSurface(g, current)
  if type(current) ~= "string" or current == "" or type(g) ~= "table" then return "NONE", false end
  if g.firstRunDone ~= true then return "WELCOME", true end
  if g.lastSeenChangelogVersion ~= current then return "CHANGELOG", false end
  return "NONE", false
end

function ns.G()
  if not db then DB.Init(_G.TradeChatUIDB) end
  return db.global
end

local function ensureChar(key)
  local c = db.chars[key]
  if type(c) ~= "table" then c = {}; db.chars[key] = c end
  local def = newCharDefaults()
  for k, v in pairs(def) do
    if c[k] == nil then c[k] = v end
  end
  return c
end

function DB.CharKey() return charKey end

-- Computes the key (login time) and prunes expired snoozes (epoch via ns.Now).
function DB.SetupChar()
  if not db then DB.Init(_G.TradeChatUIDB) end
  local key = ns.Names and ns.Names.CharKey and ns.Names.CharKey() or "Unknown-Unknown"
  charKey = key
  local c = ensureChar(key)
  local now = ns.Now and ns.Now() or 0
  for sender, expiry in pairs(c.snoozes) do
    if type(expiry) ~= "number" or expiry <= now then c.snoozes[sender] = nil end
  end
  c.lastSeen = now
  return c
end

function ns.C()
  if not db then DB.Init(_G.TradeChatUIDB) end
  if not charKey then
    if ns.loggedIn then return DB.SetupChar() end
    throwaway = throwaway or newCharDefaults()
    return throwaway
  end
  return ensureChar(charKey)
end

-- Set a global setting by dotted path ("tradeChat.bufferSize"). Returns ok, storedValue.
function DB.Set(path, value)
  if type(path) ~= "string" then return false end
  local fn = VALIDATORS[path]
  if not fn then return false end
  local g = ns.G()
  local node = g
  local parts = {}
  for key in path:gmatch("[^%.]+") do parts[#parts + 1] = key end
  for i = 1, #parts - 1 do node = node[parts[i]] end
  local default = getDefault(path)
  local v = fn(value, default)
  node[parts[#parts]] = v
  if ns.Bus then ns.Bus:Fire("TCUI_SETTINGS_CHANGED", path) end
  return true, v
end

-- Reset-to-Defaults (005 AC-2): `global` only; per-character data survives.
function DB.Reset()
  if not db then DB.Init(_G.TradeChatUIDB) end
  db.global = newGlobalDefaults()
  if ns.Bus then
    ns.Bus:Fire("TCUI_SETTINGS_CHANGED", "*")
    ns.Bus:Fire("TCUI_PROFILE_CHANGED", "toggles")
  end
end
DB.ResetGlobal = DB.Reset

if ns.Bus then
  ns.Bus:Register("TCUI_PLAYER_LOGIN", DB, function() DB.SetupChar() end)
end
