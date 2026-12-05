-- reserves.lua as the client loads it on Forever, with the client API stubbed: who counts as the host,
-- whose broadcast and list share are trusted, the "!sr" whisper, the drop announce, the version check,
-- the tooltip hook and the saved log.

local function newAddon(opts)
  opts = opts or {}
  WowStub.reset({
    inGroup = opts.inGroup,
    inRaid = opts.inRaid,
    units = opts.units or { player = { "Me", "Self" } },
    aliases = opts.aliases,
    secret = opts.secret,
  })
  local ns = WowStub.load({}, { "enums.lua", "helpers.lua", "reservesFormat.lua" })
  ns.debugMode = opts.debugMode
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
  ns.gui = {
    ShowDetail = function(_, title, body) ns.shownDetail = { title = title, body = body } end,
  }
  _G.WowUtilsDB = { localData = { reserves = { lists = {} }, awards = {}, softresLog = {} } }
  ns.tooltipHooks = {}
  _G.TooltipDataProcessor = {
    AddTooltipPostCall = function(dataType, fn) table.insert(ns.tooltipHooks, fn) end,
  }
  _G.Enum.TooltipDataType = { Item = 0 }
  _G.GetNumGroupMembers = function()
    local n = 0
    for unit in pairs(WowStub.units) do if unit:match("^raid") then n = n + 1 end end
    return n
  end
  local state = { leader = opts.leader }
  _G.UnitIsGroupLeader = function(unit) return state.leader ~= nil and UnitIsUnit(unit, state.leader) end
  ns.setLeader = function(unit) state.leader = unit end
  _G.GetLootMethod = function()
    if opts.masterLooterRaidIndex then return "master", nil, opts.masterLooterRaidIndex end
    return "group"
  end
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

local function useFixture(ns, by)
  WowUtilsDB.localData.reserves.lists.K7Q2MX = fixtureList(ns)
  WowUtilsDB.localData.reserves.lists.K7Q2MX.source = "file"
  WowUtilsDB.localData.reserves.active = { code = "K7Q2MX", at = GetServerTime(), by = by or "self" }
end

local function runTimers()
  local timers = WowStub.timers
  WowStub.timers = {}
  for _, timer in ipairs(timers) do timer.fn() end
end

local raidUnits = {
  player = { "Me", "Self" },
  raid1 = { "Me", "Self" },
  raid2 = { "Rowzy", "Forsen" },
  raid3 = { "Tamsin", "Vale" },
}
local drape = { { itemLink = "|Hitem:17078::|h[Sapphiron Drape]|h", sourceGuid = "Creature-1" } }

describe("following the host", function()
  it("follows the leader's active list and asks for a list it doesn't hold", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid2" })
    ns.reserves.OnGroupMessage("S", "K7Q2MX^abc", "RAID", "Rowzy Forsen")
    assert.equals("K7Q2MX", ns.reserves.GetActiveCode())
    assert.same({ { msgType = "U", payload = "K7Q2MX" } }, ns.sent)
  end)

  it("ignores an active list from someone who isn't the host", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid2" })
    ns.reserves.OnGroupMessage("S", "K7Q2MX^abc", "RAID", "Tamsin Vale")
    assert.is_nil(ns.reserves.GetActiveCode())
    assert.same({}, ns.sent)
  end)

  it("ignores an active code that isn't a code", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid2" })
    ns.reserves.OnGroupMessage("S", "BAD CODE|r^abc", "RAID", "Rowzy Forsen")
    assert.is_nil(ns.reserves.GetActiveCode())
  end)

  it("stores the followed list from the host it follows", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid2" })
    local payload = ns.reservesFormat.EncodeListShare(fixtureList(ns))
    ns.reserves.OnGroupMessage("T", payload, "RAID", "Rowzy Forsen") -- nothing followed yet
    assert.is_nil(WowUtilsDB.localData.reserves.lists.K7Q2MX)
    ns.reserves.OnGroupMessage("S", "K7Q2MX^abc", "RAID", "Rowzy Forsen")
    ns.reserves.OnGroupMessage("T", payload, "RAID", "Rowzy Forsen")
    assert.equals("Tamsin Vale", ns.reserves.GetActiveList().entries[1].name)
  end)

  it("never takes a list from another raider while following the host", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid2" })
    ns.reserves.OnGroupMessage("S", "K7Q2MX^abc", "RAID", "Rowzy Forsen")
    local forged = ns.reservesFormat.EncodeListShare(assert(ns.reservesFormat.ParseList({
      code = "K7Q2MX", entries = { { name = "Tamsin Vale", items = { { itemId = 17078, bonus = 99 } } } },
    })))
    ns.reserves.OnGroupMessage("T", forged, "RAID", "Tamsin Vale")
    assert.is_nil(WowUtilsDB.localData.reserves.lists.K7Q2MX)
  end)

  it("stops taking lists from a host who handed leadership on", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid2" })
    ns.reserves.OnGroupMessage("S", "K7Q2MX^abc", "RAID", "Rowzy Forsen")
    ns.setLeader("raid3")
    ns.reserves.OnGroupMessage("T", ns.reservesFormat.EncodeListShare(fixtureList(ns)), "RAID", "Rowzy Forsen")
    assert.is_nil(WowUtilsDB.localData.reserves.lists.K7Q2MX)
  end)

  it("as the host, shares the list with group members who ask, not with strangers", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid1" })
    useFixture(ns)
    ns.reserves.OnGroupMessage("U", "K7Q2MX", "RAID", "Random Stranger")
    assert.same({}, ns.sent)
    ns.reserves.OnGroupMessage("U", "K7Q2MX", "RAID", "Tamsin Vale")
    assert.equals(1, #ns.sent)
    assert.equals("T", ns.sent[1].msgType)
  end)

  it("as the host, keeps its own list whoever sends one", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid1" })
    useFixture(ns)
    local forged = ns.reservesFormat.EncodeListShare(assert(ns.reservesFormat.ParseList({
      code = "K7Q2MX", entries = { { name = "Rowzy Forsen", items = { { itemId = 17078, bonus = 99 } } } },
    })))
    ns.reserves.OnGroupMessage("T", forged, "RAID", "Rowzy Forsen")
    ns.reserves.OnLootWindow(drape)
    assert.equals("file", ns.reserves.GetActiveList().source)
    assert.same({ { text = "|Hitem:17078::|h[Sapphiron Drape]|h SR: Tamsin Vale +20", chatType = "RAID" } }, ns.chat)
  end)
end)

describe("who a sender is", function()
  local bobs = { player = { "Me", "Self" }, raid1 = { "Me", "Self" }, raid2 = { "Bob", "Smith" }, raid3 = { "Bob", "Jones" } }

  it("doesn't let a first name alone borrow another member's host status", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = bobs, leader = "raid2" })
    ns.reserves.OnGroupMessage("S", "EVIL^x", "RAID", "Bob")
    assert.is_nil(ns.reserves.GetActiveCode())
  end)

  it("accepts a first name alone when only one member has it", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid2" })
    ns.reserves.OnGroupMessage("S", "K7Q2MX^x", "RAID", "Rowzy")
    assert.equals("K7Q2MX", ns.reserves.GetActiveCode())
  end)

  it("asks the client about a spelling it can't match itself, and logs that it did", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid2", aliases = { ["Rowzy@Realm"] = "raid2" } })
    ns.reserves.OnGroupMessage("S", "K7Q2MX^x", "RAID", "Rowzy@Realm")
    assert.equals("K7Q2MX", ns.reserves.GetActiveCode())
    assert.matches("resolved to raid2 by client", table.concat(WowUtilsDB.localData.softresLog, "\n"), 1, true)
  end)
end)

describe("one host under master loot", function()
  it("follows the master looter, not the leader", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid2", masterLooterRaidIndex = 3 })
    ns.reserves.OnGroupMessage("S", "LEADER^x", "RAID", "Rowzy Forsen")
    assert.is_nil(ns.reserves.GetActiveCode())
    ns.reserves.OnGroupMessage("S", "K7Q2MX^x", "RAID", "Tamsin Vale")
    assert.equals("K7Q2MX", ns.reserves.GetActiveCode())
  end)

  it("announces as the master looter and stays quiet as a leader who isn't", function()
    local asLooter = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid2", masterLooterRaidIndex = 1 })
    useFixture(asLooter)
    asLooter.reserves.OnLootWindow(drape)
    assert.equals(1, #asLooter.chat)

    local asLeader = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid1", masterLooterRaidIndex = 3 })
    useFixture(asLeader)
    asLeader.reserves.OnLootWindow(drape)
    asLeader.events.CHAT_MSG_WHISPER("!sr", "Tamsin Vale")
    assert.same({}, asLeader.chat)
  end)
end)

describe("!sr", function()
  it("answers a group member by whisper with their reserves", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid1" })
    useFixture(ns)
    ns.events.CHAT_MSG_WHISPER(" !SR ", "Tamsin-Vale")
    assert.same({ { text = "Your reserves on K7Q2MX: item 17078 +20", chatType = "WHISPER", target = "Tamsin-Vale" } }, ns.chat)
  end)

  it("answers each raider once per 10 seconds", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid1" })
    useFixture(ns)
    ns.events.CHAT_MSG_WHISPER("!sr", "Tamsin Vale")
    ns.events.CHAT_MSG_WHISPER("!sr", "Tamsin Vale")
    assert.equals(1, #ns.chat)
    WowStub.time = WowStub.time + 11
    ns.events.CHAT_MSG_WHISPER("!sr", "Tamsin Vale")
    assert.equals(2, #ns.chat)
  end)

  it("ignores strangers, in a group or alone", function()
    local inGroup = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid1" })
    useFixture(inGroup)
    inGroup.events.CHAT_MSG_WHISPER("!sr", "Random Stranger")
    assert.same({}, inGroup.chat)

    local alone = newAddon({ inGroup = false })
    useFixture(alone)
    alone.events.CHAT_MSG_WHISPER("!sr", "Random Stranger")
    assert.same({}, alone.chat)
  end)

  it("answers a whisper to ourselves alone, which is how the reply is tried out", function()
    local ns = newAddon({ inGroup = false })
    useFixture(ns)
    ns.events.CHAT_MSG_WHISPER("!sr", "Me-Self")
    assert.same({ { text = "You have no reserves on K7Q2MX.", chatType = "WHISPER", target = "Me-Self" } }, ns.chat)
  end)

  it("prints the reply for any name with /wu sr test", function()
    local ns = newAddon({ inGroup = false })
    useFixture(ns)
    ns.reserves.SlashCommand("test Tamsin Vale")
    assert.same({ "Your reserves on K7Q2MX: item 17078 +20" }, WowStub.printed)
  end)

  it("ignores a whisper whose text or sender is a secret value", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid1", secret = { ["!sr"] = true } })
    useFixture(ns)
    ns.events.CHAT_MSG_WHISPER("!sr", "Tamsin Vale")
    assert.same({}, ns.chat)
  end)
end)

describe("drop announce", function()
  it("announces a corpse once, and a window without a source guid once per window", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid1" })
    useFixture(ns)
    ns.reserves.OnLootWindow(drape)
    ns.reserves.OnLootWindow(drape) -- LOOT_READY again for the same corpse
    assert.equals(1, #ns.chat)
    local noGuid = { { itemLink = drape[1].itemLink }, { itemLink = drape[1].itemLink } }
    ns.reserves.OnLootWindow(noGuid)
    ns.reserves.OnLootWindow(noGuid) -- a second corpse whose guid we couldn't read
    assert.equals(3, #ns.chat)
  end)

  it("holds raid lines while chat is restricted and sends them once lifted", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid1" })
    useFixture(ns)
    ns.restrictedAddonMessages = true
    ns.reserves.OnLootWindow(drape)
    assert.equals(0, #ns.chat)
    ns.restrictedAddonMessages = false
    ns.reserves.ChatRestrictionsLifted()
    assert.equals(1, #ns.chat)
  end)

  it("holds at most 20 raid lines, the newest, and none older than a minute", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid1" })
    useFixture(ns)
    ns.restrictedAddonMessages = true
    for i = 1, 25 do
      ns.reserves.OnLootWindow({ { itemLink = drape[1].itemLink, sourceGuid = "Creature-" .. i } })
    end
    ns.restrictedAddonMessages = false
    ns.reserves.ChatRestrictionsLifted()
    assert.equals(20, #ns.chat)

    ns.chat = {}
    ns.restrictedAddonMessages = true
    ns.reserves.OnLootWindow({ { itemLink = drape[1].itemLink, sourceGuid = "Creature-old" } })
    WowStub.time = WowStub.time + 61
    ns.restrictedAddonMessages = false
    ns.reserves.ChatRestrictionsLifted()
    assert.same({}, ns.chat)
  end)

  it("logs a dropped whisper reply once per raider, naming them", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid1" })
    useFixture(ns)
    ns.restrictedAddonMessages = true
    ns.events.CHAT_MSG_WHISPER("!sr", "Tamsin Vale")
    ns.events.CHAT_MSG_WHISPER("!sr", "Rowzy Forsen")
    local log = table.concat(WowUtilsDB.localData.softresLog, "\n")
    assert.matches("whisper reply to 'Tamsin Vale' was dropped", log, 1, true)
    assert.matches("whisper reply to 'Rowzy Forsen' was dropped", log, 1, true)
  end)

  it("doesn't hold whisper replies, the raider asks again", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid1" })
    useFixture(ns)
    ns.restrictedAddonMessages = true
    ns.events.CHAT_MSG_WHISPER("!sr", "Tamsin Vale")
    ns.restrictedAddonMessages = false
    ns.reserves.ChatRestrictionsLifted()
    assert.same({}, ns.chat)
  end)
end)

describe("version check", function()
  it("names who didn't answer once the replies are in", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid1", debugMode = true })
    ns.reserves.StartVersionCheck()
    assert.equals("V", ns.sent[1].msgType)
    ns.reserves.OnGroupMessage("W", "1.0.12^1^Rowzy Forsen", "RAID", "Rowzy Forsen")
    runTimers()
    local rows = {}
    for _, row in ipairs(ns.reserves.lastVersionCheck.rows) do rows[row.name] = row.status end
    assert.same({ ["Me Self"] = "ok", ["Rowzy Forsen"] = "ok", ["Tamsin Vale"] = "none" }, rows)
  end)

  it("counts a recent answer in a second check, when the member stays quiet for 30 seconds", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid1" })
    ns.reserves.StartVersionCheck()
    ns.reserves.OnGroupMessage("W", "1.0.12^1^Rowzy Forsen", "RAID", "Rowzy Forsen")
    ns.reserves.OnGroupMessage("W", "1.0.12^1^Tamsin Vale", "RAID", "Tamsin Vale")
    runTimers()
    WowStub.time = WowStub.time + 20
    ns.reserves.StartVersionCheck() -- nobody answers this one, they answered 20 seconds ago
    runTimers()
    for _, row in ipairs(ns.reserves.lastVersionCheck.rows) do
      assert.equals("ok", row.status, row.name)
    end
  end)

  it("forgets answers older than the keep time when the next check starts", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid1" })
    ns.reserves.OnGroupMessage("W", "1.0.12^1^Rowzy Forsen", "RAID", "Rowzy Forsen")
    WowStub.time = WowStub.time + 20
    ns.reserves.OnGroupMessage("W", "1.0.12^1^Tamsin Vale", "RAID", "Tamsin Vale")
    WowStub.time = WowStub.time + 15
    ns.reserves.StartVersionCheck()
    local kept = {}
    for slug in pairs(ns.reserves.heardReplies) do table.insert(kept, slug) end
    assert.same({ "tamsin-vale" }, kept)
  end)

  it("answers a ping at most once per 30 seconds", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid2" })
    ns.reserves.OnGroupMessage("V", "?", "RAID", "Rowzy Forsen")
    ns.reserves.OnGroupMessage("V", "?", "RAID", "Tamsin Vale")
    assert.equals(1, #ns.sent)
    assert.equals("W", ns.sent[1].msgType)
    assert.equals("1.0.11^1^Me Self", ns.sent[1].payload)
    WowStub.time = WowStub.time + 31
    ns.reserves.OnGroupMessage("V", "?", "RAID", "Rowzy Forsen")
    assert.equals(2, #ns.sent)
  end)
end)

describe("item tooltip", function()
  it("lists reservers with their bonus and a hard reserve with its note", function()
    local ns = newAddon({ inGroup = false })
    useFixture(ns)
    local lines = {}
    local tooltip = {
      AddLine = function(_, text) table.insert(lines, text) end,
      AddDoubleLine = function(_, left, right) table.insert(lines, left .. " | " .. right) end,
    }
    assert.equals(1, #ns.tooltipHooks)
    ns.tooltipHooks[1](tooltip, { id = 17078 })
    ns.tooltipHooks[1](tooltip, { id = 18423 })
    ns.tooltipHooks[1](tooltip, { id = 1 })
    assert.same({
      "Soft reserves (K7Q2MX)", "Tamsin Vale | +20",
      "Soft reserves (K7Q2MX)", "Hard reserve: Rowzy Forsen (Raid leader for the buff)",
    }, lines)
  end)
end)

describe("saved log (R68)", function()
  it("keeps what was detected without debug mode, the last 200 lines", function()
    local ns = newAddon({ inGroup = false })
    local log = WowUtilsDB.localData.softresLog
    assert.matches("item tooltips hooked through TooltipDataProcessor", log[1], 1, true)
    for i = 1, 250 do ns.reserves.Log("line %d", i) end
    assert.equals(200, #log)
    assert.matches("line 250$", log[200])
    ns.reserves.SlashCommand("log")
    assert.equals("Soft reserve log", ns.shownDetail.title)
  end)
end)
