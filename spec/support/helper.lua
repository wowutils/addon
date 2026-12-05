-- Loaded by busted before the specs (see .busted). A minimal WoW API: only what the addon files the
-- specs load touch, plus a loader that runs an addon file the way the client does, with
-- (addonName, ns) as its varargs. C_EncodingUtil is backed by real zlib (lua-zlib), so compressed
-- payloads are checked against the same format the client and the site produce.

local zlib = require("zlib")

local WowStub = {}
_G.WowStub = WowStub

--#region base64, standard alphabet with padding
local alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local decodeMap = {}
for i = 1, #alphabet do
  decodeMap[alphabet:sub(i, i)] = i - 1
end

local function encodeBase64(data)
  local out = {}
  for i = 1, #data, 3 do
    local a, b, c = data:byte(i, i + 2)
    local n = a * 65536 + (b or 0) * 256 + (c or 0)
    local c1 = math.floor(n / 262144) % 64
    local c2 = math.floor(n / 4096) % 64
    local c3 = math.floor(n / 64) % 64
    local c4 = n % 64
    out[#out + 1] = alphabet:sub(c1 + 1, c1 + 1) .. alphabet:sub(c2 + 1, c2 + 1)
      .. (b and alphabet:sub(c3 + 1, c3 + 1) or "=") .. (c and alphabet:sub(c4 + 1, c4 + 1) or "=")
  end
  return table.concat(out)
end

local function decodeBase64(str)
  str = str:gsub("=+$", "")
  if str:find("[^%w%+/]") then error("invalid base64") end
  local out = {}
  for i = 1, #str, 4 do
    local chunk = str:sub(i, i + 3)
    local n, bits = 0, 0
    for j = 1, #chunk do
      n = n * 64 + decodeMap[chunk:sub(j, j)]
      bits = bits + 6
    end
    local bytes = math.floor(bits / 8)
    n = math.floor(n / 2 ^ (bits - bytes * 8))
    local part = {}
    for k = bytes, 1, -1 do
      part[k] = string.char(n % 256)
      n = math.floor(n / 256)
    end
    out[#out + 1] = table.concat(part)
  end
  return table.concat(out)
end
--#endregion

local function strsplit(delimiters, str, pieces)
  local result = {}
  local pattern = "[" .. delimiters:gsub("[%^%]%-%%]", "%%%0") .. "]"
  local pos = 1
  while true do
    if pieces and #result == pieces - 1 then
      result[#result + 1] = str:sub(pos)
      break
    end
    local s, e = str:find(pattern, pos)
    if not s then
      result[#result + 1] = str:sub(pos)
      break
    end
    result[#result + 1] = str:sub(pos, s - 1)
    pos = e + 1
  end
  return unpack(result)
end

local function copyTable(t)
  local copy = {}
  for k, v in pairs(t) do
    copy[k] = type(v) == "table" and copyTable(v) or v
  end
  return copy
end

---a frame that only remembers its scripts, enough for AceComm and the event dispatcher
local function createFrame()
  local frame = { scripts = {}, events = {} }
  function frame:SetScript(name, fn) self.scripts[name] = fn end
  function frame:GetScript(name) return self.scripts[name] end
  function frame:HookScript(name, fn) self.scripts[name] = fn end
  function frame:RegisterEvent(event) self.events[event] = true end
  function frame:RegisterUnitEvent(event) self.events[event] = true end
  function frame:UnregisterEvent(event) self.events[event] = nil end
  function frame:UnregisterAllEvents() self.events = {} end
  function frame:Show() end
  function frame:Hide() end
  return frame
end

local function slug(name)
  return (name:gsub("^[%s%-]+", ""):gsub("[%s%-]+$", ""):gsub("[%s%-]+", "-"):lower())
end

---A unit token's name, or the argument itself when it is a name. The client accepts names of group
---members wherever it takes a unit, aliases stand in for spellings only the client would know.
local function unitKey(unitOrName)
  if WowStub.aliases[unitOrName] then unitOrName = WowStub.aliases[unitOrName] end
  local name = WowStub.units[unitOrName]
  if name then
    return slug(name[2] and (name[1] .. " " .. name[2]) or name[1])
  end
  return slug(unitOrName)
end

---Fresh globals for one spec. opts.units maps unit tokens to {first, last}.
---@param opts {now:number?, units:table?, inGroup:boolean?, inRaid:boolean?, noInstanceCategory:boolean?, secret:table?}?
function WowStub.reset(opts)
  opts = opts or {}
  WowStub.now = opts.now or 1765310400
  WowStub.time = 1000
  WowStub.timers = {}
  WowStub.tickers = {} -- C_Timer.NewTicker callbacks, run them to stand in for a tick
  WowStub.units = opts.units or { player = { "Me", "Self" } }
  WowStub.printed = {}
  WowStub.aliases = opts.aliases or {}

  _G.WOW_PROJECT_MAINLINE = 1
  _G.WOW_PROJECT_CAMELOT = 18
  _G.WOW_PROJECT_ID = _G.WOW_PROJECT_CAMELOT
  _G.LE_PARTY_CATEGORY_INSTANCE = (not opts.noInstanceCategory) and 2 or nil
  _G.date = os.date
  _G.issecretvalue = opts.secret and function(value) return opts.secret[value] == true end or nil
  _G.UNKNOWNOBJECT = "Unknown"
  local slots = { HEAD = 1, NECK = 2, SHOULDER = 3, BODY = 4, CHEST = 5, WAIST = 6, LEGS = 7, FEET = 8, WRIST = 9,
    HAND = 10, FINGER1 = 11, FINGER2 = 12, TRINKET1 = 13, TRINKET2 = 14, BACK = 15, MAINHAND = 16, OFFHAND = 17 }
  for name, id in pairs(slots) do
    _G["INVSLOT_" .. name] = id
  end
  _G.INVTYPE_FINGER = "Finger"
  _G.INVTYPE_TRINKET = "Trinket"
  _G.Enum = {
    CompressionMethod = { Deflate = 0, Zlib = 1 },
    CompressionLevel = { Default = 0, OptimizeForSpeed = 1, OptimizeForSize = 2 },
  }
  _G.C_EncodingUtil = {
    CompressString = function(data, method)
      local windowBits = method == Enum.CompressionMethod.Deflate and -15 or 15
      return zlib.deflate(9, windowBits)(data, "finish")
    end,
    DecompressString = function(data, method)
      local windowBits = method == Enum.CompressionMethod.Deflate and -15 or 15
      local inflated, eof = zlib.inflate(windowBits)(data)
      if not eof then error("incomplete stream") end
      return inflated
    end,
    EncodeBase64 = encodeBase64,
    DecodeBase64 = decodeBase64,
  }
  _G.C_AddOns = { GetAddOnMetadata = function() return "1.0.11" end }
  _G.C_Timer = {
    After = function(seconds, fn) table.insert(WowStub.timers, { seconds = seconds, fn = fn }) end,
    NewTicker = function(seconds, fn)
      table.insert(WowStub.tickers, fn)
      return { Cancel = function() end }
    end,
    NewTimer = function(seconds, fn)
      table.insert(WowStub.timers, { seconds = seconds, fn = fn })
      return { Cancel = function() end }
    end,
  }
  _G.CreateAtlasMarkup = function() return "" end
  _G.CreateFrame = createFrame
  _G.strsplit = strsplit
  _G.wipe = function(t) for k in pairs(t) do t[k] = nil end return t end
  _G.CopyTable = copyTable
  _G.CountTable = function(t) local n = 0 for _ in pairs(t) do n = n + 1 end return n end
  _G.GetServerTime = function() return WowStub.now end
  _G.GetTime = function() return WowStub.time end
  _G.GetCurrentRegion = function() return 3 end
  _G.UnitName = function(unit)
    local name = WowStub.units[unit]
    if not name then return nil end
    return name[1], name[2]
  end
  _G.UnitGUID = function() return "Player-6000-0A1B2C3D" end
  _G.UnitIsUnit = function(a, b)
    if a == nil or b == nil then return false end
    return unitKey(a) == unitKey(b)
  end
  _G.IsInGuild = function() return true end
  _G.IsInGroup = function(category)
    if category ~= nil then return false end -- never in an instance group
    return opts.inGroup or false
  end
  _G.IsInRaid = function() return opts.inRaid or false end
  _G.Ambiguate = function(name) return name end
  _G.securecallfunction = function(fn, ...) return fn(...) end
  _G.geterrorhandler = function() return error end
  _G.print = function(...) table.insert(WowStub.printed, table.concat({ tostringAll(...) }, " ")) end
  _G.LibStub = nil
end

function tostringAll(...)
  local out = {}
  for i = 1, select("#", ...) do out[i] = tostring((select(i, ...))) end
  return unpack(out)
end

---Runs addon files in order against one ns, as the client does with the toc.
---@param ns table
---@param files string[] paths relative to the addon root
function WowStub.load(ns, files)
  for _, file in ipairs(files) do
    local chunk = assert(loadfile(file))
    chunk("wowutils", ns)
  end
  return ns
end

---@param path string
---@return string
function WowStub.readFile(path)
  local f = assert(io.open(path, "rb"))
  local content = f:read("*a")
  f:close()
  return content
end
