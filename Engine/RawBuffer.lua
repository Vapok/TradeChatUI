-- Engine/RawBuffer.lua: PURE raw Trade-line ring buffer (AD-01 §5.5, 001 BR-8). No WoW API calls.
-- Wraps Util.Ring. RawBuffer.New(cap) builds an isolated scratch instance (self-test / headless tests);
-- the module-level functions operate on the lazily created session buffer (cap = DB tradeChat.bufferSize).
local addonName, ns = ...

local RawBuffer = {}
ns.RawBuffer = RawBuffer

local MIN_CAP, MAX_CAP, DEFAULT_CAP = 100, 500, 300
RawBuffer.MIN_CAP, RawBuffer.MAX_CAP, RawBuffer.DEFAULT_CAP = MIN_CAP, MAX_CAP, DEFAULT_CAP

local Ring = ns.Util.Ring
local Inst = {}
Inst.__index = Inst

local function clampCap(cap)
  cap = math.floor(tonumber(cap) or DEFAULT_CAP)
  if cap < MIN_CAP then return MIN_CAP end
  if cap > MAX_CAP then return MAX_CAP end
  return cap
end
RawBuffer.ClampCap = clampCap

function RawBuffer.New(cap)
  return setmetatable({ ring = Ring.New(clampCap(cap)) }, Inst)
end

-- line: { lineID, t, sender, senderKey, guid, class, text, isTrade, primary, own }
-- Adds line.seq and line.tag ("trade"|"chatter"). Returns seq.
function Inst:Push(line)
  if type(line) ~= "table" then return nil end
  line.tag = line.isTrade and "trade" or "chatter"
  line.own = line.own and true or false
  local seq = Ring.Push(self.ring, line)
  line.seq = seq
  return seq
end

-- Oldest -> newest. fn(line, seq); optional fromSeq (inclusive).
function Inst:Iterate(fn, fromSeq) Ring.Iterate(self.ring, fn, fromSeq) end
function Inst:ToArray() return Ring.ToArray(self.ring) end
function Inst:Count() return Ring.Count(self.ring) end
function Inst:Cap() return Ring.Cap(self.ring) end
function Inst:CountWhere(pred) return Ring.CountWhere(self.ring, pred) end
function Inst:Resize(newCap) Ring.Resize(self.ring, clampCap(newCap)); return Ring.Cap(self.ring) end

function Inst:Clear()
  local seq = self.ring.seq
  self.ring = Ring.New(Ring.Cap(self.ring))
  self.ring.seq = seq    -- keep seq monotonic across clears
end

-- mode "TRADE_ONLY" -> only tag == "trade"; anything else ("ALL") -> everything.
-- Returns visible lines (oldest -> newest) and the hidden-chatter count.
function Inst:Filtered(mode)
  local out, hidden = {}, 0
  Ring.Iterate(self.ring, function(l)
    if mode == "TRADE_ONLY" and l.tag ~= "trade" then hidden = hidden + 1 else out[#out + 1] = l end
  end)
  return out, hidden
end

function Inst:HiddenCount(mode)
  if mode ~= "TRADE_ONLY" then return 0 end
  return Ring.CountWhere(self.ring, function(l) return l.tag ~= "trade" end)
end

----------------------------------------------------------------------
-- Session buffer (module-level API delegates to it)
----------------------------------------------------------------------
local session
function RawBuffer.Session()
  if not session then
    local size = ns.G and ns.G().tradeChat and ns.G().tradeChat.bufferSize
    session = RawBuffer.New(size)
  end
  return session
end

for _, name in ipairs({ "Push", "Iterate", "ToArray", "Count", "Cap", "CountWhere", "Resize", "Clear", "Filtered", "HiddenCount" }) do
  RawBuffer[name] = function(...) local s = RawBuffer.Session(); return s[name](s, ...) end
end

ns.Bus:Register("TCUI_SETTINGS_CHANGED", RawBuffer, function(path)
  if path == "tradeChat.bufferSize" or path == "*" then
    local size = ns.G and ns.G().tradeChat and ns.G().tradeChat.bufferSize
    if size then RawBuffer.Session():Resize(size) end
  end
end)
