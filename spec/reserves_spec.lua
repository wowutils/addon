-- reserves.lua as the client loads it on Forever, with the client API stubbed: who counts as the host,
-- whose broadcast and list share are trusted, the "!sr" whisper, the drop announce, the version check,
-- the tooltip hook and the saved log.

local function newAddon(opts)
  opts = opts or {}
  local units, leader, mlIndex, aliases = WowStub.leaderFirst(opts)
  WowStub.reset({
    inGroup = opts.inGroup,
    inRaid = opts.inRaid,
    units = units or { player = { "Me", "Self" } },
    aliases = aliases,
    secret = opts.secret,
    faction = opts.faction,
    inInstanceGroup = opts.inInstanceGroup,
    masterLooterRaidIndex = mlIndex,
  })
  local ns = WowStub.load(WowStub.newNs(), { "enums.lua", "helpers.lua", "reservesFormat.lua" })
  ns.debugMode = opts.debugMode
  ns.me = { name = "Me Self" }
  ns.events = {
    eventFrame = CreateFrame("Frame"),
    RegisterEvent = function(event) ns.registered[event] = true end,
    UnregisterEvent = function(event) ns.registered[event] = nil end,
  }
  ns.registered = {}
  ns.notifications = { AddMessage = function(text) table.insert(WowStub.printed, text) end }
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
  _G.WowUtilsDB = { localData = { reserves = { lists = {}, log = {} }, awards = {}, presence = {} } }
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
  local state = { leader = leader }
  _G.UnitIsGroupLeader = function(unit) return state.leader ~= nil and UnitIsUnit(unit, state.leader) end
  ns.setLeader = function(unit) state.leader = unit end
  ns.chat = {}
  _G.ChatThrottleLib = {
    SendChatMessage = function(_, prio, prefix, text, chatType, language, target)
      table.insert(ns.chat, { text = text, chatType = chatType, target = target })
    end,
  }
  WowStub.load(ns, { "mapping.lua" })
  WowStub.load(ns, { "reserves.lua" })
  return ns
end

local function fixtureList(ns)
  return assert(ns.reservesFormat.ParseList(assert(C_EncodingUtil.DeserializeJSON(WowStub.readFile("spec/fixtures/reserves-list.json")))))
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
    WowStub.receive(ns, "TK7Q2MX^abc", "Rowzy Forsen")
    assert.equals("K7Q2MX", ns.reserves.GetActiveCode())
    assert.same({ { msgType = "U", payload = "VK7Q2MX" } }, ns.sent)
  end)

  it("ignores an active list from someone who isn't the host", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid2" })
    WowStub.receive(ns, "TK7Q2MX^abc", "Tamsin Vale")
    assert.is_nil(ns.reserves.GetActiveCode())
    assert.same({}, ns.sent)
  end)

  it("ignores an active code that isn't a code", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid2" })
    WowStub.receive(ns, "TBAD CODE|r^abc", "Rowzy Forsen")
    assert.is_nil(ns.reserves.GetActiveCode())
  end)

  it("stores the followed list from the host it follows", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid2" })
    local payload = ns.mapping.GetMsgData(ns.enums.context.reservesListShare, fixtureList(ns))
    WowStub.receive(ns, payload, "Rowzy Forsen") -- nothing followed yet
    assert.is_nil(WowUtilsDB.localData.reserves.lists.K7Q2MX)
    WowStub.receive(ns, "TK7Q2MX^abc", "Rowzy Forsen")
    WowStub.receive(ns, payload, "Rowzy Forsen")
    assert.equals("Tamsin Vale", ns.reserves.GetActiveList().entries[1].name)
  end)

  it("never takes a list from another raider while following the host", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid2" })
    WowStub.receive(ns, "TK7Q2MX^abc", "Rowzy Forsen")
    local forged = ns.mapping.GetMsgData(ns.enums.context.reservesListShare, assert(ns.reservesFormat.ParseList({
      code = "K7Q2MX", entries = { { name = "Tamsin Vale", items = { { itemId = 17078, bonus = 99 } } } },
    })))
    WowStub.receive(ns, forged, "Tamsin Vale")
    assert.is_nil(WowUtilsDB.localData.reserves.lists.K7Q2MX)
  end)

  it("stops taking lists from a host who handed leadership on", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid2" })
    WowStub.receive(ns, "TK7Q2MX^abc", "Rowzy Forsen")
    -- the client lists the new leader as raid1
    WowStub.units.raid1, WowStub.units.raid3 = WowStub.units.raid3, WowStub.units.raid1
    ns.reserves.GROUP_ROSTER_UPDATE()
    WowStub.receive(ns, ns.mapping.GetMsgData(ns.enums.context.reservesListShare, fixtureList(ns)), "Rowzy Forsen")
    assert.is_nil(WowUtilsDB.localData.reserves.lists.K7Q2MX)
  end)

  it("as the host, shares the list with group members who ask, not with strangers", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid1" })
    useFixture(ns)
    WowStub.receive(ns, "VK7Q2MX", "Random Stranger")
    assert.same({}, ns.sent)
    WowStub.receive(ns, "VK7Q2MX", "Tamsin Vale")
    assert.equals(1, #ns.sent)
    assert.equals("T", ns.sent[1].msgType)
  end)

  it("as the host, keeps its own list whoever sends one", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid1" })
    useFixture(ns)
    local forged = ns.mapping.GetMsgData(ns.enums.context.reservesListShare, assert(ns.reservesFormat.ParseList({
      code = "K7Q2MX", entries = { { name = "Rowzy Forsen", items = { { itemId = 17078, bonus = 99 } } } },
    })))
    WowStub.receive(ns, forged, "Rowzy Forsen")
    ns.reserves.OnLootWindow(drape)
    assert.equals("file", ns.reserves.GetActiveList().source)
    assert.same({ { text = "|Hitem:17078::|h[Sapphiron Drape]|h SR: Tamsin Vale +20", chatType = "RAID" } }, ns.chat)
  end)
end)

describe("sharing inside the 30 second window", function()
  local function sentOf(ns, msgType)
    local out = {}
    for _, message in ipairs(ns.sent) do
      if message.msgType == msgType then table.insert(out, message.payload) end
    end
    return out
  end

  it("sends a list changed just after a share once the window ends", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid1" })
    useFixture(ns)
    ns.reserves.SetActive("K7Q2MX")
    assert.equals(1, #sentOf(ns, "T"))
    WowStub.time = WowStub.time + 5
    WowUtilsDB.localData.reserves.lists.K7Q2MX.entries[1].items[1].bonus = 30
    ns.reserves.SetActive("K7Q2MX")
    assert.equals(1, #sentOf(ns, "T"))
    WowStub.time = WowStub.time + 25
    runTimers()
    local shares = sentOf(ns, "T")
    assert.equals(2, #shares)
    local list = ns.reservesFormat.ParseList(C_EncodingUtil.DeserializeCBOR(shares[2]:sub(2)))
    assert.equals(30, list.entries[1].items[1].bonus)
  end)

  it("asks again once the window ends when the host's list changed meanwhile", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid2" })
    WowStub.receive(ns, "TK7Q2MX^abc", "Rowzy Forsen")
    WowStub.time = WowStub.time + 5
    WowStub.receive(ns, "TK7Q2MX^def", "Rowzy Forsen")
    assert.equals(1, #sentOf(ns, "U"))
    WowStub.time = WowStub.time + 25
    runTimers()
    assert.equals(2, #sentOf(ns, "U"))
  end)

  it("doesn't ask again when the list arrived meanwhile", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid2" })
    WowStub.receive(ns, "TK7Q2MX^abc", "Rowzy Forsen")
    WowStub.time = WowStub.time + 5
    WowStub.receive(ns, "TK7Q2MX^def", "Rowzy Forsen")
    WowStub.receive(ns, ns.mapping.GetMsgData(ns.enums.context.reservesListShare, fixtureList(ns)), "Rowzy Forsen")
    WowStub.time = WowStub.time + 25
    runTimers()
    assert.equals(1, #sentOf(ns, "U"))
  end)
end)

describe("who a sender is", function()
  local bobs = { player = { "Me", "Self" }, raid1 = { "Me", "Self" }, raid2 = { "Bob", "Smith" }, raid3 = { "Bob", "Jones" } }

  it("doesn't let a first name alone borrow another member's host status", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = bobs, leader = "raid2" })
    WowStub.receive(ns, "TEVIL^x", "Bob")
    assert.is_nil(ns.reserves.GetActiveCode())
  end)

  it("accepts a first name alone when only one member has it", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid2" })
    WowStub.receive(ns, "TK7Q2MX^x", "Rowzy")
    assert.equals("K7Q2MX", ns.reserves.GetActiveCode())
  end)

  it("asks the client about a spelling it can't match itself, and logs that it did", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid2", aliases = { ["Rowzy@Realm"] = "raid2" } })
    WowStub.receive(ns, "TK7Q2MX^x", "Rowzy@Realm")
    assert.equals("K7Q2MX", ns.reserves.GetActiveCode())
    assert.matches("resolved to raid1 by client", table.concat(WowUtilsDB.localData.reserves.log, "\n"), 1, true)
  end)
end)

describe("one host under master loot", function()
  it("follows the master looter, not the leader", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid2", masterLooterRaidIndex = 3 })
    WowStub.receive(ns, "TLEADER^x", "Rowzy Forsen")
    assert.is_nil(ns.reserves.GetActiveCode())
    WowStub.receive(ns, "TK7Q2MX^x", "Tamsin Vale")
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
    asLeader.reserves.CHAT_MSG_WHISPER("!sr", "Tamsin Vale")
    assert.same({}, asLeader.chat)
  end)
end)

describe("!sr", function()
  it("answers a group member by whisper with their reserves", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid1" })
    useFixture(ns)
    ns.reserves.CHAT_MSG_WHISPER(" !SR ", "Tamsin-Vale")
    assert.same({ { text = "Your reserves on K7Q2MX: item 17078 +20", chatType = "WHISPER", target = "Tamsin-Vale" } }, ns.chat)
  end)

  it("answers each raider once per 10 seconds", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid1" })
    useFixture(ns)
    ns.reserves.CHAT_MSG_WHISPER("!sr", "Tamsin Vale")
    ns.reserves.CHAT_MSG_WHISPER("!sr", "Tamsin Vale")
    assert.equals(1, #ns.chat)
    WowStub.time = WowStub.time + 11
    ns.reserves.CHAT_MSG_WHISPER("!sr", "Tamsin Vale")
    assert.equals(2, #ns.chat)
  end)

  it("ignores strangers, in a group or alone", function()
    local inGroup = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid1" })
    useFixture(inGroup)
    inGroup.reserves.CHAT_MSG_WHISPER("!sr", "Random Stranger")
    assert.same({}, inGroup.chat)

    local alone = newAddon({ inGroup = false })
    useFixture(alone)
    alone.reserves.CHAT_MSG_WHISPER("!sr", "Random Stranger")
    assert.same({}, alone.chat)
  end)

  it("answers a whisper to ourselves alone, which is how the reply is tried out", function()
    local ns = newAddon({ inGroup = false })
    useFixture(ns)
    ns.reserves.CHAT_MSG_WHISPER("!sr", "Me-Self")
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
    ns.reserves.CHAT_MSG_WHISPER("!sr", "Tamsin Vale")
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
    ns.reserves.OnLootWindow(noGuid) -- LOOT_READY twice for one window
    assert.equals(2, #ns.chat)
    ns.reserves.LOOT_CLOSED()
    ns.reserves.OnLootWindow(noGuid) -- a second corpse whose guid we couldn't read
    assert.equals(3, #ns.chat)
  end)

  it("counts reservers who aren't in the raid instead of naming them", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = { player = { "Me", "Self" }, raid1 = { "Me", "Self" }, raid2 = { "Rowzy", "Forsen" } }, leader = "raid1" })
    useFixture(ns)
    ns.reserves.OnLootWindow(drape)
    assert.same({ { text = "|Hitem:17078::|h[Sapphiron Drape]|h SR: none here (1 not in raid), roll MS", chatType = "RAID" } }, ns.chat)
  end)

  it("names every reserver to a host trying the list out alone", function()
    local ns = newAddon({ inGroup = false })
    useFixture(ns)
    ns.reserves.OnLootWindow(drape)
    assert.same({ "|Hitem:17078::|h[Sapphiron Drape]|h SR: Tamsin Vale +20" }, WowStub.printed)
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
    ns.reserves.CHAT_MSG_WHISPER("!sr", "Tamsin Vale")
    ns.reserves.CHAT_MSG_WHISPER("!sr", "Rowzy Forsen")
    local log = table.concat(WowUtilsDB.localData.reserves.log, "\n")
    assert.matches("whisper reply to 'Tamsin Vale' was dropped", log, 1, true)
    assert.matches("whisper reply to 'Rowzy Forsen' was dropped", log, 1, true)
  end)

  it("doesn't hold whisper replies, the raider asks again", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid1" })
    useFixture(ns)
    ns.restrictedAddonMessages = true
    ns.reserves.CHAT_MSG_WHISPER("!sr", "Tamsin Vale")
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
    WowStub.receive(ns, "X1.0.12^1^Rowzy Forsen", "Rowzy Forsen")
    runTimers()
    local rows = {}
    for _, row in ipairs(ns.reserves.lastVersionCheck.rows) do rows[row.name] = row.status end
    assert.same({ ["Me Self"] = "ok", ["Rowzy Forsen"] = "ok", ["Tamsin Vale"] = "none" }, rows)
  end)

  it("counts a recent answer in a second check, when the member stays quiet for 30 seconds", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid1" })
    ns.reserves.StartVersionCheck()
    WowStub.receive(ns, "X1.0.12^1^Rowzy Forsen", "Rowzy Forsen")
    WowStub.receive(ns, "X1.0.12^1^Tamsin Vale", "Tamsin Vale")
    runTimers()
    WowStub.time = WowStub.time + 20
    ns.reserves.StartVersionCheck() -- nobody answers this one, they answered 20 seconds ago
    runTimers()
    for _, row in ipairs(ns.reserves.lastVersionCheck.rows) do
      assert.equals("ok", row.status, row.name)
    end
  end)

  it("doesn't count an answer older than 30 seconds in the next check", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid1" })
    WowStub.receive(ns, "X1.0.12^1^Rowzy Forsen", "Rowzy Forsen")
    WowStub.time = WowStub.time + 20
    WowStub.receive(ns, "X1.0.12^1^Tamsin Vale", "Tamsin Vale")
    WowStub.time = WowStub.time + 15
    ns.reserves.StartVersionCheck()
    runTimers()
    local rows = {}
    for _, row in ipairs(ns.reserves.lastVersionCheck.rows) do rows[row.name] = row.status end
    assert.same({ ["Me Self"] = "ok", ["Rowzy Forsen"] = "none", ["Tamsin Vale"] = "ok" }, rows)
  end)

  it("answers a ping at most once per 30 seconds", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid2" })
    WowStub.receive(ns, "W?", "Rowzy Forsen")
    WowStub.receive(ns, "W?", "Tamsin Vale")
    assert.equals(1, #ns.sent)
    assert.equals("W", ns.sent[1].msgType)
    assert.equals("X1.0.11^1^Me Self", ns.sent[1].payload)
    WowStub.time = WowStub.time + 31
    WowStub.receive(ns, "W?", "Rowzy Forsen")
    assert.equals(2, #ns.sent)
  end)
end)

describe("hidden list", function()
  local function useHidden(ns, by)
    useFixture(ns, by)
    local list = WowUtilsDB.localData.reserves.lists.K7Q2MX
    list.hidden = true
    table.insert(list.entries, { name = "Me Self", items = { { itemId = 17078, bonus = 0 } } })
  end

  local function tooltipLines(ns, itemId)
    local lines = {}
    ns.tooltipHooks[1]({
      AddLine = function(_, text) table.insert(lines, text) end,
      AddDoubleLine = function(_, left, right) table.insert(lines, left .. " | " .. right) end,
    }, { id = itemId })
    return lines
  end

  it("shows a raider only their own reserve in the tooltip, the hard reserve as it is", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid2" })
    useHidden(ns, "Rowzy Forsen")
    assert.same({ "Soft reserves (K7Q2MX)", "Me Self |  " }, tooltipLines(ns, 17078))
    assert.same({ "Soft reserves (K7Q2MX)", "Hard reserve: Rowzy Forsen (Raid leader for the buff)" }, tooltipLines(ns, 18423))
  end)

  it("shows a raider alone only their own reserve, out of a group nobody is the host", function()
    local ns = newAddon({ inGroup = false })
    useHidden(ns)
    assert.same({ "Soft reserves (K7Q2MX)", "Me Self |  " }, tooltipLines(ns, 17078))
  end)

  it("shows the host every reserver", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid1" })
    useHidden(ns)
    assert.same({ "Soft reserves (K7Q2MX)", "Tamsin Vale | +20", "Me Self |  " }, tooltipLines(ns, 17078))
  end)

  it("doesn't ask the host again once it holds the shared copy", function()
    local host = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid1" })
    useHidden(host)
    local share = host.mapping.GetMsgData(host.enums.context.reservesListShare, host.reserves.GetActiveList())
    local active = host.mapping.GetMsgData(host.enums.context.reservesActive, host.reserves.GetActiveList())

    local ns = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid2" })
    WowStub.receive(ns, active, "Rowzy Forsen")
    WowStub.receive(ns, share, "Rowzy Forsen")
    assert.same({}, ns.reserves.GetActiveList().entries)
    ns.sent = {}
    WowStub.time = WowStub.time + 60
    WowStub.receive(ns, active, "Rowzy Forsen")
    assert.same({}, ns.sent)
  end)

  it("answers /wu sr test from a raider's copy with their own reserves only", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid2" })
    useHidden(ns, "Rowzy Forsen")
    ns.reserves.SlashCommand("test Tamsin Vale")
    assert.same({ "You have no reserves on K7Q2MX." }, WowStub.printed)
  end)

  it("doesn't post who is missing from a raider's copy", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid2" })
    useHidden(ns, "Rowzy Forsen")
    local ok, message = ns.reserves.PostMissing()
    assert.is_false(ok)
    assert.equals("Only the raid leader sees who reserved on this list.", message)
    assert.same({}, ns.chat)
  end)

  it("keeps an officer's full copy when the host shares the list hidden", function()
    local host = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid1" })
    useHidden(host)
    local share = host.mapping.GetMsgData(host.enums.context.reservesListShare, host.reserves.GetActiveList())
    local active = host.mapping.GetMsgData(host.enums.context.reservesActive, host.reserves.GetActiveList())

    local officer = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid2" })
    useHidden(officer, "Rowzy Forsen") -- the same list from the data file, reserves and all
    local entries = #WowUtilsDB.localData.reserves.lists.K7Q2MX.entries
    WowStub.receive(officer, active, "Rowzy Forsen")
    WowStub.receive(officer, share, "Rowzy Forsen")
    local kept = WowUtilsDB.localData.reserves.lists.K7Q2MX
    assert.equals("file", kept.source)
    assert.is_nil(kept.stripped)
    assert.equals(entries, #kept.entries)
  end)

  it("won't host with a raider's copy of a hidden list, it has nobody's reserves", function()
    local host = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid1" })
    useHidden(host)
    local share = host.mapping.GetMsgData(host.enums.context.reservesListShare, host.reserves.GetActiveList())
    local active = host.mapping.GetMsgData(host.enums.context.reservesActive, host.reserves.GetActiveList())

    local ns = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid2" })
    WowStub.receive(ns, active, "Rowzy Forsen")
    WowStub.receive(ns, share, "Rowzy Forsen")
    assert.is_true(ns.reserves.GetActiveList().stripped)
    -- Rowzy hands us the lead: the client lists us as raid1
    WowStub.units.raid1, WowStub.units.raid2 = WowStub.units.raid2, WowStub.units.raid1
    ns.reserves.GROUP_ROSTER_UPDATE()
    assert.is_true(ns.reserves.IsHost())
    local ok, message = ns.reserves.PostMissing()
    assert.is_false(ok)
    assert.equals("Your copy of K7Q2MX has no reserves, it was shared hidden. Paste it from the site first.", message)
    ns.reserves.CHAT_MSG_WHISPER("!sr", "Tamsin Vale")
    assert.same({}, ns.chat)
  end)

  it("doesn't post who is missing from a full copy kept outside a group", function()
    local ns = newAddon({ inGroup = false })
    useHidden(ns)
    local ok, message = ns.reserves.PostMissing()
    assert.is_false(ok)
    assert.equals("Only the raid leader sees who reserved on this list.", message)
  end)
end)

describe("the default list", function()
  local function twoGroups(ns)
    local lists = WowUtilsDB.localData.reserves.lists
    for code, name in pairs({ A = "Tamsin Vale", B = "Rowzy Forsen" }) do
      lists[code] = assert(ns.reservesFormat.ParseList({ code = code, startsAt = GetServerTime(), entries = {
        { name = name, items = { { itemId = 17078 } } },
      } }))
      lists[code].source = "file"
    end
  end

  it("reads the roster once until the group changes, and follows the change", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = { player = { "Me", "Self" }, raid1 = { "Me", "Self" }, raid2 = { "Rowzy", "Forsen" } }, leader = "raid2" })
    twoGroups(ns)
    local reads, rosterNames = 0, ns.reserves.RosterNames
    ns.reserves.RosterNames = function() reads = reads + 1 return rosterNames() end
    assert.equals("B", ns.reserves.GetActiveCode())
    assert.equals("B", ns.reserves.GetActiveCode())
    assert.equals(1, reads)
    WowStub.units.raid2 = { "Tamsin", "Vale" }
    ns.reserves.GROUP_ROSTER_UPDATE()
    assert.equals("A", ns.reserves.GetActiveCode())
  end)
end)

describe("pasting a list", function()
  it("imports a list for the other faction and says whose it is", function()
    local ns = newAddon({ inGroup = false, faction = "Alliance" })
    local ok, message = ns.reserves.ImportString(WowStub.readFile("spec/fixtures/reserves-list-group.wul1.txt"))
    assert.is_true(ok)
    assert.equals("Imported R4N2GB with 1 reserver. This list is for the Horde.", message)
    assert.equals("R4N2GB", ns.reserves.GetActiveCode())
  end)

  it("imports a list for our own faction without a note", function()
    local ns = newAddon({ inGroup = false, faction = "Horde" })
    local _, message = ns.reserves.ImportString(WowStub.readFile("spec/fixtures/reserves-list-group.wul1.txt"))
    assert.equals("Imported R4N2GB with 1 reserver.", message)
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

describe("saved log", function()
  it("keeps what was detected without debug mode, the last 200 lines", function()
    local ns = newAddon({ inGroup = false })
    local log = WowUtilsDB.localData.reserves.log
    assert.matches("item tooltips hooked through TooltipDataProcessor", log[1], 1, true)
    for i = 1, 250 do ns.reserves.Log("line %d", i) end
    assert.equals(200, #log)
    assert.matches("line 250$", log[200])
    ns.reserves.SlashCommand("log")
    assert.equals("Soft reserve log", ns.shownDetail.title)
  end)
end)

describe("telling the raid again", function()
  local function activeSent(ns)
    local n = 0
    for _, message in ipairs(ns.sent) do
      if message.msgType == "S" then n = n + 1 end
    end
    return n
  end

  it("after a reload or a login, not on every loading screen", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid1" })
    useFixture(ns)
    ns.reserves.PLAYER_ENTERING_WORLD(false, false) -- zoning into the raid
    runTimers()
    assert.equals(0, activeSent(ns))
    ns.reserves.PLAYER_ENTERING_WORLD(false, true)
    runTimers()
    assert.equals(1, activeSent(ns))
  end)

  it("when the loot method makes us the master looter", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid2" })
    useFixture(ns)
    assert.is_false(ns.reserves.IsHost())
    C_PartyInfo.GetLootMethod = function() return Enum.LootMethod.Masterlooter, nil, 2 end -- we are raid2
    ns.reserves.PARTY_LOOT_METHOD_CHANGED()
    runTimers()
    assert.equals(1, activeSent(ns))
  end)
end)

describe("chat in an instance group", function()
  it("announces to instance chat", function()
    local ns = newAddon({ inGroup = true, inRaid = true, inInstanceGroup = true, units = raidUnits, leader = "raid1" })
    useFixture(ns)
    ns.reserves.OnLootWindow(drape)
    assert.equals("INSTANCE_CHAT", ns.chat[1].chatType)
  end)
end)
