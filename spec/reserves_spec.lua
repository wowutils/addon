-- reserves.lua as the client loads it on Forever: following the host's broadcast (R50), the share
-- that follows it, the "!sr" whisper and the drop announce, with the client API stubbed.

local function newAddon(opts)
  opts = opts or {}
  WowStub.reset({
    inGroup = opts.inGroup,
    inRaid = opts.inRaid,
    units = opts.units or { player = { "Me", "Self" } },
  })
  local ns = WowStub.load({}, { "enums.lua", "helpers.lua", "reservesFormat.lua" })
  ns.me = { name = "Me Self" }
  ns.events = { eventFrame = CreateFrame("Frame") }
  ns.DealAfterLoadingScreen = function() end
  ns.print = function(text) table.insert(WowStub.printed, text) end
  ns.sent = {}
  ns.communication = {
    SendGroupMessage = function(msgType, build, sendOpts)
      table.insert(ns.sent, { msgType = msgType, payload = type(build) == "function" and build() or build })
    end,
  }
  _G.WowUtilsDB = { localData = { reserves = { lists = {} }, awards = {} } }
  _G.TooltipDataProcessor = { AddTooltipPostCall = function() end }
  _G.Enum.TooltipDataType = { Item = 0 }
  _G.GetNumGroupMembers = function()
    local n = 0
    for unit in pairs(WowStub.units) do if unit:match("^raid") then n = n + 1 end end
    return n
  end
  _G.UnitIsGroupLeader = function(unit)
    if unit == "player" then unit = "raid1" end -- raid1 is us in raidUnits
    return unit == opts.leader
  end
  _G.GetLootMethod = function() return "group" end
  ns.chat = {}
  _G.ChatThrottleLib = {
    SendChatMessage = function(_, prio, prefix, text, chatType, language, target)
      table.insert(ns.chat, { text = text, chatType = chatType, target = target })
    end,
  }
  WowStub.load(ns, { "reserves.lua" })
  return ns
end

local function fixtureList(ns)
  return assert(ns.reservesFormat.ParseList(assert(ns.reservesFormat.DecodeJson(WowStub.readFile("spec/fixtures/reserves-list.json")))))
end

local raidUnits = {
  player = { "Me", "Self" },
  raid1 = { "Me", "Self" },
  raid2 = { "Rowzy", "Forsen" },
  raid3 = { "Tamsin", "Vale" },
}

describe("following the host", function()
  it("follows the leader's active list and asks for a list it doesn't hold", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid2" })
    ns.reserves.OnGroupMessage("S", "K7Q2MX^abc", "RAID", "Rowzy Forsen")
    assert.equals("K7Q2MX", ns.reserves.GetActiveCode())
    assert.same({ { msgType = "U", payload = "K7Q2MX" } }, ns.sent)
  end)

  it("ignores an active list from someone who isn't the leader or master looter", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid2" })
    ns.reserves.OnGroupMessage("S", "K7Q2MX^abc", "RAID", "Tamsin Vale")
    assert.is_nil(ns.reserves.GetActiveCode())
    assert.same({}, ns.sent)
  end)

  it("stores a shared list only when it is the one the raid follows", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid2" })
    local payload = ns.reservesFormat.EncodeListShare(fixtureList(ns))
    ns.reserves.OnGroupMessage("T", payload, "RAID", "Rowzy Forsen")
    assert.is_nil(WowUtilsDB.localData.reserves.lists.K7Q2MX)
    ns.reserves.OnGroupMessage("S", "K7Q2MX^abc", "RAID", "Rowzy Forsen")
    ns.reserves.OnGroupMessage("T", payload, "RAID", "Rowzy Forsen")
    assert.equals("Tamsin Vale", ns.reserves.GetActiveList().entries[1].name)
  end)
end)

describe("host chat", function()
  it("answers !sr by whisper with the raider's reserves", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid1" })
    WowUtilsDB.localData.reserves.lists.K7Q2MX = fixtureList(ns)
    WowUtilsDB.localData.reserves.active = { code = "K7Q2MX", at = GetServerTime(), by = "self" }
    ns.events.CHAT_MSG_WHISPER(" !SR ", "Tamsin-Vale")
    assert.same({ { text = "Your reserves on K7Q2MX: item 17078 +20", chatType = "WHISPER", target = "Tamsin-Vale" } }, ns.chat)
  end)

  it("lets a raider who isn't the host stay quiet", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid2" })
    WowUtilsDB.localData.reserves.lists.K7Q2MX = fixtureList(ns)
    WowUtilsDB.localData.reserves.active = { code = "K7Q2MX", at = GetServerTime(), by = "self" }
    ns.events.CHAT_MSG_WHISPER("!sr", "Tamsin Vale")
    ns.reserves.OnLootWindow({ { itemLink = "|Hitem:17078::|h[Sapphiron Drape]|h", sourceGuid = "Creature-1" } })
    assert.same({}, ns.chat)
  end)

  it("announces a reserved drop to raid chat once per corpse", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid1" })
    WowUtilsDB.localData.reserves.lists.K7Q2MX = fixtureList(ns)
    WowUtilsDB.localData.reserves.active = { code = "K7Q2MX", at = GetServerTime(), by = "self" }
    local window = { { itemLink = "|Hitem:17078::|h[Sapphiron Drape]|h", sourceGuid = "Creature-1" } }
    ns.reserves.OnLootWindow(window)
    ns.reserves.OnLootWindow(window) -- LOOT_READY again for the same corpse
    assert.same({ { text = "|Hitem:17078::|h[Sapphiron Drape]|h SR: Tamsin Vale +20", chatType = "RAID" } }, ns.chat)
  end)
end)
