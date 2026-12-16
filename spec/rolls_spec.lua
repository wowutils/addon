-- reservesRolls.lua as the client loads it on Forever, on top of reserves.lua, with the client API
-- stubbed: roll lines read with RANDOM_ROLL_RESULT, the host's order and flip, what doesn't count,
-- awards with their guild broadcast, presence and the WUR1: results string.

local NOW = 1765313000

local function newAddon(opts)
  opts = opts or {}
  local units, leader, mlIndex = WowStub.leaderFirst(opts)
  WowStub.reset({
    now = NOW,
    inGroup = opts.inGroup,
    inRaid = opts.inRaid,
    units = units or { player = { "Me", "Self" } },
    secret = opts.secret,
    masterLooterRaidIndex = mlIndex,
  })
  local ns = WowStub.load(WowStub.newNs(), { "enums.lua", "helpers.lua", "reservesFormat.lua" })
  ns.me = { name = "Me Self", guid = "Player-6000-0A1B2C3D", partialGuid = "6000-0A1B2C3D" }
  if not opts.realEvents then
    ns.events = {
      eventFrame = CreateFrame("Frame"),
      RegisterEvent = function(event) ns.registered[event] = true end,
      UnregisterEvent = function(event) ns.registered[event] = nil end,
    }
    ns.registered = {}
  end
  ns.notifications = { AddMessage = function(text) table.insert(WowStub.printed, text) end }
  ns.DealAfterLoadingScreen = function() end
  ns.print = function(text) table.insert(WowStub.printed, text) end
  ns.sent = {}
  ns.awardsSent = {}
  ns.communication = {
    SendGroupMessage = function(msgType, build)
      table.insert(ns.sent, { msgType = msgType, payload = type(build) == "function" and build() or build })
    end,
    SendAward = function(id, payload) table.insert(ns.awardsSent, { id = id, payload = payload }) end,
    SendAwardUndo = function(id, payload) table.insert(ns.undosSent, { id = id, payload = payload }) end,
  }
  ns.undosSent = {}
  ns.gui = {
    ShowDetail = function(_, title, body) ns.shownDetail = { title = title, body = body } end,
    ShowRollWindow = function() ns.rollWindowShown = true end,
    ShowRaiderRoll = function() ns.raiderRollShown = true end,
  }
  _G.WowUtilsDB = {
    localData = { reserves = { lists = {}, log = {}, pendingUndos = {} }, awards = {}, presence = {} },
    options = { reserves = { plusOnes = { orderMainSpec = false }, autoAssign = { enabled = false, rules = {} } } },
  }
  _G.Enum.TooltipDataType = { Item = 0 }
  _G.TooltipDataProcessor = { AddTooltipPostCall = function() end }
  _G.GetNumGroupMembers = function()
    local n = 0
    for unit in pairs(WowStub.units) do if unit:match("^raid") then n = n + 1 end end
    return n
  end
  _G.UnitIsGroupLeader = function(unit) return leader ~= nil and UnitIsUnit(unit, leader) end
  _G.RANDOM_ROLL_RESULT = opts.rollFormat or "%s rolls %d (%d-%d)"
  ns.chat = {}
  _G.ChatThrottleLib = {
    SendChatMessage = function(_, prio, prefix, text, chatType, language, target)
      table.insert(ns.chat, { text = text, chatType = chatType, target = target })
    end,
  }
  ns.randomRolls = {}
  _G.RandomRoll = function(low, high) table.insert(ns.randomRolls, { low, high }) end
  _G.GetInstanceInfo = function() return "Onyxia's Lair", "raid", 9, "", 40, 0, false, 249 end
  ns.given = {}
  ns.lootSlots = opts.lootSlots or {}
  _G.GetLootSlotLink = function(slot) return ns.lootSlots[slot] end
  _G.GetMasterLootCandidate = function(slot, index) return (opts.candidates or {})[index] end
  _G.GiveMasterLoot = function(slot, index) table.insert(ns.given, { slot, index }) end
  _G.GetPlayerInfoByGUID = function() return nil end
  WowStub.load(ns, { "mapping.lua" })
  if opts.realEvents then
    -- events.lua itself, on the stubbed frame: its registrations are the frame's events
    WowStub.load(ns, { "events.lua" })
    ns.registered = ns.events.eventFrame.events
  end
  WowStub.load(ns, { "reserves.lua", "reservesRolls.lua" })
  return ns
end

---an event as the client fires it, through the frame events.lua listens on
local function fire(ns, event, ...)
  ns.events.eventFrame:GetScript("OnEvent")(ns.events.eventFrame, event, ...)
end

local drapeLink = "|cffa335ee|Hitem:17078::::::::60:::::|h[Sapphiron Drape]|h|r"
local headLink = "|cffa335ee|Hitem:18423::::::::60:::::|h[Head of Onyxia]|h|r"

local raidUnits = {
  player = { "Me", "Self" },
  raid1 = { "Me", "Self" },
  raid2 = { "Rowzy", "Forsen" },
  raid3 = { "Tamsin", "Vale" },
  raid4 = { "Bob", "Smith" },
  raid5 = { "Ola", "Nordmann" },
}

---the fixture list plus a second reserver of the drape without a bonus
local function useList(ns)
  local F = ns.reservesFormat
  local list = assert(F.ParseList({
    code = "K7Q2MX",
    entries = {
      { name = "Tamsin Vale", class = "WARRIOR", items = { { itemId = 17078, bonus = 20 } } },
      { name = "Bob Smith", items = { { itemId = 17078, bonus = 0 } } },
    },
    hard = {},
  }))
  list.source = "file"
  WowUtilsDB.localData.reserves.lists.K7Q2MX = list
  WowUtilsDB.localData.reserves.active = { code = "K7Q2MX", at = GetServerTime(), by = "self" }
end

local function copy(t)
  local out = {}
  for k, v in pairs(t) do out[k] = v end
  return out
end

local function hostInRaid(extra)
  local opts = { inGroup = true, inRaid = true, units = copy(raidUnits), leader = "raid1" }
  for k, v in pairs(extra or {}) do opts[k] = v end
  local ns = newAddon(opts)
  useList(ns)
  return ns
end

local function roll(ns, text)
  ns.reserves.rolls.CHAT_MSG_SYSTEM(text)
end

local function order(ns)
  local out = {}
  for _, r in ipairs(ns.reservesFormat.SortedRolls(ns.reserves.rolls.GetSession())) do
    table.insert(out, string.format("%s %s %d+%d", r.name, r.rollType, r.roll, r.bonus))
  end
  return out
end

local function runTimers()
  local timers = WowStub.timers
  WowStub.timers = {}
  for _, timer in ipairs(timers) do timer.fn() end
end

---lets the open roll's window and the pick grace pass, then fires its close
local function closeRoll(ns)
  local session = ns.reserves.rolls.GetSession()
  WowStub.time = math.max(WowStub.time, session.endsAt + ns.config.rollChoiceGrace + 0.1)
  runTimers()
end

local function logText()
  return table.concat(WowUtilsDB.localData.reserves.log, "\n")
end

describe("roll lines (RANDOM_ROLL_RESULT)", function()
  it("reads a two part name from the client's format, not the first word", function()
    local match = assert(newAddon().reservesFormat.BuildRollMatcher("%s rolls %d (%d-%d)"))
    assert.same({ "Tamsin Vale", 87, 1, 100 }, { match("Tamsin Vale rolls 87 (1-100)") })
    assert.is_nil((match("Tamsin Vale has come online.")))
  end)

  it("follows a translation that numbers and reorders its arguments", function()
    local F = newAddon().reservesFormat
    local german = assert(F.BuildRollMatcher("%1$s würfelt. Ergebnis: %2$d (%3$d-%4$d)"))
    assert.same({ "Tamsin Vale", 87, 1, 100 }, { german("Tamsin Vale würfelt. Ergebnis: 87 (1-100)") })
    local reordered = assert(F.BuildRollMatcher("(%3$d-%4$d) %2$d: %1$s"))
    assert.same({ "Tamsin Vale", 87, 1, 100 }, { reordered("(1-100) 87: Tamsin Vale") })
  end)

  it("refuses a format it can't read instead of guessing", function()
    local F = newAddon().reservesFormat
    assert.is_nil(F.BuildRollMatcher(nil))
    assert.is_nil(F.BuildRollMatcher("%s rolls %d"))
  end)

  it("counts a raid member's roll line under the name the group knows", function()
    local ns = hostInRaid()
    assert.is_true(ns.reserves.rolls.StartRoll(drapeLink, 20))
    roll(ns, "Tamsin Vale rolls 70 (1-100)")
    assert.same({ "Tamsin Vale SR 70+20" }, order(ns))
  end)

  it("refuses a first name alone that two members share", function()
    local ns = hostInRaid()
    WowStub.units.raid6 = { "Tamsin", "Rook" }
    ns.reserves.rolls.StartRoll(drapeLink, 20)
    roll(ns, "Tamsin rolls 70 (1-100)")
    assert.same({}, order(ns))
    assert.matches("'Tamsin' doesn't name exactly one member of our group, refused", logText(), 1, true)
  end)
end)

describe("the night's list", function()
  local function twoGroups(ns)
    local F, store = ns.reservesFormat, WowUtilsDB.localData.reserves
    local startsAt = GetServerTime()
    store.lists.A = assert(F.ParseList({ code = "A", startsAt = startsAt, entries = {
      { name = "Tamsin Vale", items = { { itemId = 17078 } } },
    } }))
    store.lists.B = assert(F.ParseList({ code = "B", startsAt = startsAt, entries = {
      { name = "Rowzy Forsen", items = { { itemId = 17078 } } },
      { name = "Bob Smith", items = { { itemId = 17078 } } },
    } }))
    for _, list in pairs(store.lists) do list.source = "file" end
  end

  it("keeps the list the raid pointed to once the first roll starts", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = copy(raidUnits), leader = "raid1" })
    twoGroups(ns)
    assert.is_nil(WowUtilsDB.localData.reserves.active)
    assert.equals("B", ns.reserves.GetActiveCode())
    assert.is_true((ns.reserves.rolls.StartRoll(drapeLink)))
    WowStub.units.raid2, WowStub.units.raid4 = nil, nil -- B's raiders leave, A's would now win the default
    ns.reserves.GROUP_ROSTER_UPDATE()
    WowStub.now = WowStub.now + 3600
    assert.equals("B", ns.reserves.GetActiveCode())
  end)

  it("still hands over to a list that starts later, after a roll on the earlier one", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = copy(raidUnits), leader = "raid1" })
    twoGroups(ns)
    local store = WowUtilsDB.localData.reserves
    store.lists.LATER = assert(ns.reservesFormat.ParseList({ code = "LATER", startsAt = GetServerTime() + 4 * 3600, entries = {} }))
    store.lists.LATER.source = "file"
    ns.reserves.rolls.StartRoll(drapeLink)
    assert.equals("B", ns.reserves.GetActiveCode())
    WowStub.now = WowStub.now + 4 * 3600 + 60
    assert.equals("LATER", ns.reserves.GetActiveCode())
  end)

  it("keeps the list on an award without a roll too", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = copy(raidUnits), leader = "raid1" })
    twoGroups(ns)
    assert.is_true((ns.reserves.rolls.AwardFree("Rowzy Forsen", headLink)))
    WowStub.units.raid2, WowStub.units.raid4 = nil, nil
    ns.reserves.GROUP_ROSTER_UPDATE()
    assert.equals("B", ns.reserves.GetActiveCode())
  end)

  it("keeps the host's own pick when a roll starts", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = copy(raidUnits), leader = "raid1" })
    twoGroups(ns)
    ns.reserves.SetActive("A")
    local pickedAt = WowUtilsDB.localData.reserves.active.at
    WowStub.time = WowStub.time + 60
    ns.reserves.rolls.StartRoll(drapeLink)
    assert.equals("A", ns.reserves.GetActiveCode())
    assert.equals(pickedAt, WowUtilsDB.localData.reserves.active.at)
  end)
end)

describe("roll order", function()
  it("puts SR first with its bonus, then MS, then OS", function()
    local ns = hostInRaid()
    ns.reserves.rolls.StartRoll(drapeLink, 20)
    roll(ns, "Ola Nordmann rolls 99 (1-99)")
    roll(ns, "Rowzy Forsen rolls 98 (1-100)")
    roll(ns, "Bob Smith rolls 85 (1-100)")
    roll(ns, "Tamsin Vale rolls 70 (1-100)")
    assert.same({
      "Tamsin Vale SR 70+20", -- 90 with SR+ beats Bob's 85
      "Bob Smith SR 85+0",
      "Rowzy Forsen MS 98+0",
      "Ola Nordmann OS 99+0",
    }, order(ns))
  end)
end)

describe("+1s", function()
  local written = 0
  ---an award from before this roll, written straight into the log
  local function pastAward(ns, winner, rollType, listCode, heardFrom)
    written = written + 1
    local at = NOW - 3600 - written
    local guid = heardFrom and "Player-6000-0B0B0B0B" or "Player-6000-0A1B2C3D"
    local award = assert(ns.reservesFormat.ParseAward({
      id = string.format("%s:%d:18423:1", guid, at), listCode = listCode, itemId = 18423, itemLink = headLink,
      winner = winner, rollType = rollType, roll = rollType ~= "FREE" and 50 or nil, at = at,
    }))
    award.heardFrom = heardFrom
    WowUtilsDB.localData.awards[award.id] = award
  end

  local function sortedOrder(ns)
    local out = {}
    for _, r in ipairs((ns.reserves.rolls.SortedRolls())) do
      table.insert(out, string.format("%s %s %d", r.name, r.rollType, r.roll))
    end
    return out
  end

  it("counts main spec awards on the list only, heard ones too", function()
    local ns = hostInRaid()
    pastAward(ns, "Rowzy Forsen", "MS", "K7Q2MX")
    pastAward(ns, "Rowzy Forsen", "MS", "K7Q2MX")
    pastAward(ns, "Rowzy Forsen", "SR", "K7Q2MX")
    pastAward(ns, "Rowzy Forsen", "OS", "K7Q2MX")
    pastAward(ns, "Rowzy Forsen", "FREE", "K7Q2MX")
    pastAward(ns, "Rowzy Forsen", "MS", "OTHER")
    pastAward(ns, "Ola Nordmann", "MS", nil)
    pastAward(ns, "Bob Smith", "MS", "K7Q2MX", "rowzy-forsen")
    assert.same({ ["rowzy-forsen"] = 2, ["bob-smith"] = 1 }, ns.reserves.rolls.PlusOnes("K7Q2MX"))
    assert.same({ ["rowzy-forsen"] = 1 }, ns.reserves.rolls.PlusOnes("OTHER"))
    assert.same({}, ns.reserves.rolls.PlusOnes(nil))
  end)

  it("orders main spec by fewest +1s only with the option on, SR and OS keep their order", function()
    local ns = hostInRaid()
    pastAward(ns, "Rowzy Forsen", "MS", "K7Q2MX")
    pastAward(ns, "Bob Smith", "MS", "K7Q2MX")
    ns.reserves.rolls.StartRoll(drapeLink, 20)
    roll(ns, "Tamsin Vale rolls 40 (1-100)")
    roll(ns, "Rowzy Forsen rolls 98 (1-100)")
    roll(ns, "Ola Nordmann rolls 50 (1-100)")
    roll(ns, "Bob Smith rolls 99 (1-99)")
    roll(ns, "Me Self rolls 10 (1-99)")
    local byRoll = { "Tamsin Vale SR 40", "Rowzy Forsen MS 98", "Ola Nordmann MS 50", "Bob Smith OS 99", "Me Self OS 10" }
    assert.same(byRoll, sortedOrder(ns))
    WowUtilsDB.options.reserves.plusOnes.orderMainSpec = true
    assert.same({ "Tamsin Vale SR 40", "Ola Nordmann MS 50", "Rowzy Forsen MS 98", "Bob Smith OS 99", "Me Self OS 10" }, sortedOrder(ns))
  end)

  it("suggests the main spec roller with fewer +1s when the roll closes", function()
    local ns = hostInRaid()
    WowUtilsDB.options.reserves.plusOnes.orderMainSpec = true
    pastAward(ns, "Rowzy Forsen", "MS", "K7Q2MX")
    ns.reserves.rolls.StartRoll(headLink, 20)
    roll(ns, "Rowzy Forsen rolls 98 (1-100)")
    roll(ns, "Ola Nordmann rolls 50 (1-100)")
    closeRoll(ns)
    assert.equals("Rolls closed for " .. headLink .. ". Top: Ola Nordmann (MS 50)", ns.chat[#ns.chat].text)
  end)

  it("lets the roll decide between main spec rollers with as many +1s", function()
    local ns = hostInRaid()
    WowUtilsDB.options.reserves.plusOnes.orderMainSpec = true
    pastAward(ns, "Rowzy Forsen", "MS", "K7Q2MX")
    pastAward(ns, "Ola Nordmann", "MS", "K7Q2MX")
    ns.reserves.rolls.StartRoll(headLink, 20)
    roll(ns, "Rowzy Forsen rolls 30 (1-100)")
    roll(ns, "Ola Nordmann rolls 70 (1-100)")
    roll(ns, "Bob Smith rolls 10 (1-100)")
    assert.same({ "Bob Smith MS 10", "Ola Nordmann MS 70", "Rowzy Forsen MS 30" }, sortedOrder(ns))
  end)

  it("skips main spec awards that were taken back", function()
    local ns = hostInRaid()
    pastAward(ns, "Rowzy Forsen", "MS", "K7Q2MX")
    pastAward(ns, "Rowzy Forsen", "MS", "K7Q2MX", "rowzy-forsen")
    pastAward(ns, "Bob Smith", "MS", "K7Q2MX")
    for _, award in pairs(WowUtilsDB.localData.awards) do
      if award.winner == "Bob Smith" or award.heardFrom then award.undone = NOW end
    end
    assert.same({ ["rowzy-forsen"] = 1 }, ns.reserves.rolls.PlusOnes("K7Q2MX"))
  end)

  it("puts the winner's +1s in the result line, none at zero", function()
    local ns = hostInRaid()
    pastAward(ns, "Rowzy Forsen", "MS", "K7Q2MX")
    pastAward(ns, "Rowzy Forsen", "MS", "K7Q2MX")
    ns.reserves.rolls.StartRoll(headLink, 20)
    roll(ns, "Rowzy Forsen rolls 98 (1-100)")
    roll(ns, "Ola Nordmann rolls 50 (1-100)")
    closeRoll(ns)
    ns.reserves.rolls.AwardRoll("rowzy-forsen")
    assert.equals(headLink .. " goes to Rowzy Forsen (+2) (MS 98)", ns.chat[#ns.chat].text)
    ns.reserves.rolls.AwardRoll("ola-nordmann")
    assert.equals(headLink .. " goes to Ola Nordmann (MS 50)", ns.chat[#ns.chat].text)
  end)
end)

describe("roll types and the host's flip", function()
  it("counts 1-100 as SR for a reserver and MS for anyone else, 1-99 as OS for anyone", function()
    local ns = hostInRaid()
    ns.reserves.rolls.StartRoll(drapeLink, 20)
    roll(ns, "Tamsin Vale rolls 50 (1-100)")
    roll(ns, "Rowzy Forsen rolls 60 (1-100)")
    roll(ns, "Bob Smith rolls 90 (1-99)")
    assert.same({ "Tamsin Vale SR 50+20", "Rowzy Forsen MS 60+0", "Bob Smith OS 90+0" }, order(ns))
  end)

  it("lets the host flip SR to MS, which drops the bonus, and round to OS and back", function()
    local ns = hostInRaid()
    ns.reserves.rolls.StartRoll(drapeLink, 20)
    roll(ns, "Tamsin Vale rolls 50 (1-100)")
    roll(ns, "Rowzy Forsen rolls 60 (1-100)")
    ns.reserves.rolls.FlipRoll("tamsin-vale")
    assert.same({ "Rowzy Forsen MS 60+0", "Tamsin Vale MS 50+0" }, order(ns))
    ns.reserves.rolls.FlipRoll("tamsin-vale")
    assert.same({ "Rowzy Forsen MS 60+0", "Tamsin Vale OS 50+0" }, order(ns))
    ns.reserves.rolls.FlipRoll("tamsin-vale")
    assert.same({ "Tamsin Vale SR 50+20", "Rowzy Forsen MS 60+0" }, order(ns))
  end)

  it("keeps the host's flip when the raider's pick arrives after it", function()
    local ns = hostInRaid()
    ns.reserves.rolls.StartRoll(drapeLink, 20)
    roll(ns, "Tamsin Vale rolls 50 (1-100)")
    ns.reserves.rolls.FlipRoll("tamsin-vale") -- MS
    WowStub.receive(ns, "a" .. ns.reserves.rolls.GetSession().id .. "^OS", "Tamsin Vale")
    assert.same({ "Tamsin Vale MS 50+0" }, order(ns))
  end)

  it("never counts an SR pick from someone without a reserve", function()
    local ns = hostInRaid()
    ns.reserves.rolls.StartRoll(drapeLink, 20)
    local id = ns.reserves.rolls.GetSession().id
    WowStub.receive(ns, "a" .. id .. "^SR", "Rowzy Forsen")
    roll(ns, "Rowzy Forsen rolls 60 (1-100)")
    assert.same({ "Rowzy Forsen MS 60+0" }, order(ns))
  end)

  it("takes a reserver's MS pick, only the first one, even when it lands after the roll", function()
    local ns = hostInRaid()
    ns.reserves.rolls.StartRoll(drapeLink, 20)
    local id = ns.reserves.rolls.GetSession().id
    roll(ns, "Tamsin Vale rolls 99 (1-100)")
    WowStub.receive(ns, "a" .. id .. "^MS", "Tamsin Vale")
    WowStub.receive(ns, "a" .. id .. "^SR", "Tamsin Vale")
    assert.same({ "Tamsin Vale MS 99+0" }, order(ns))
  end)

  it("takes a pick up to the grace after the window, not later", function()
    local ns = hostInRaid()
    ns.reserves.rolls.StartRoll(drapeLink, 20)
    local id = ns.reserves.rolls.GetSession().id
    roll(ns, "Tamsin Vale rolls 99 (1-100)")
    roll(ns, "Bob Smith rolls 50 (1-100)")
    WowStub.time = WowStub.time + 20 + ns.config.rollChoiceGrace - 1
    WowStub.receive(ns, "a" .. id .. "^MS", "Tamsin Vale")
    WowStub.time = WowStub.time + 2
    WowStub.receive(ns, "a" .. id .. "^MS", "Bob Smith")
    assert.same({ "Bob Smith SR 50+0", "Tamsin Vale MS 99+0" }, order(ns))
  end)

  it("refuses a pick under a first name two members share", function()
    local ns = hostInRaid()
    WowStub.units.raid6 = { "Tamsin", "Rook" }
    ns.reserves.rolls.StartRoll(drapeLink, 20)
    roll(ns, "Tamsin Vale rolls 99 (1-100)")
    WowStub.receive(ns, "a" .. ns.reserves.rolls.GetSession().id .. "^MS", "Tamsin")
    assert.same({ "Tamsin Vale SR 99+20" }, order(ns))
  end)

  it("counts a first name alone on the list only when one member has that first name", function()
    local ns = hostInRaid()
    WowUtilsDB.localData.reserves.lists.K7Q2MX.entries[1].name = "Tamsin"
    ns.reserves.rolls.StartRoll(drapeLink, 20)
    roll(ns, "Tamsin Vale rolls 50 (1-100)")
    assert.same({ "Tamsin Vale SR 50+20" }, order(ns))

    local shared = hostInRaid()
    WowStub.units.raid6 = { "Tamsin", "Rook" }
    WowUtilsDB.localData.reserves.lists.K7Q2MX.entries[1].name = "Tamsin"
    shared.reserves.rolls.StartRoll(drapeLink, 20)
    roll(shared, "Tamsin Rook rolls 50 (1-100)")
    roll(shared, "Tamsin Vale rolls 40 (1-100)")
    assert.same({ "Tamsin Rook MS 50+0", "Tamsin Vale MS 40+0" }, order(shared))
  end)
end)

describe("who reserved, for the missing list and the !sr answer", function()
  local function itemText(itemId) return "[item " .. itemId .. "]" end

  it("counts a first name alone on the list for nobody when two members have that first name", function()
    local ns = hostInRaid()
    WowStub.units.raid6 = { "Tamsin", "Rook" }
    local list = WowUtilsDB.localData.reserves.lists.K7Q2MX
    list.entries[1].name = "Tamsin"
    local F, rosterNames = ns.reservesFormat, ns.reserves.RosterNames()
    assert.same({ "Me Self", "Rowzy Forsen", "Tamsin Vale", "Ola Nordmann", "Tamsin Rook" }, F.FindMissing(list, rosterNames))
    assert.same({ "You have no reserves on K7Q2MX." }, F.BuildSrReply(list, "Tamsin Rook", itemText, rosterNames))
  end)

  it("counts a first name alone when only one member has it", function()
    local ns = hostInRaid()
    local list = WowUtilsDB.localData.reserves.lists.K7Q2MX
    list.entries[1].name = "Tamsin"
    local F, rosterNames = ns.reservesFormat, ns.reserves.RosterNames()
    assert.same({ "Me Self", "Rowzy Forsen", "Ola Nordmann" }, F.FindMissing(list, rosterNames))
    assert.same({ "Your reserves on K7Q2MX: [item 17078] +20" }, F.BuildSrReply(list, "Tamsin Vale", itemText, rosterNames))
  end)

  it("matches the exact name only without the group's names", function()
    local ns = hostInRaid()
    local list = WowUtilsDB.localData.reserves.lists.K7Q2MX
    list.entries[1].name = "Tamsin"
    local F = ns.reservesFormat
    assert.same({ "You have no reserves on K7Q2MX." }, F.BuildSrReply(list, "Tamsin Vale", itemText))
    assert.same({ "Your reserves on K7Q2MX: [item 17078] +20" }, F.BuildSrReply(list, "Tamsin", itemText))
  end)
end)

describe("rolls that don't count", function()
  it("ignores out of range rolls, a second roll and rolls after the window, with a log line", function()
    local ns = hostInRaid()
    ns.reserves.rolls.StartRoll(drapeLink, 20)
    roll(ns, "Rowzy Forsen rolls 900 (1-1000)")
    roll(ns, "Bob Smith rolls 99 (50-100)")
    roll(ns, "Tamsin Vale rolls 40 (1-100)")
    roll(ns, "Tamsin Vale rolls 95 (1-100)")
    WowStub.time = WowStub.time + 21
    roll(ns, "Ola Nordmann rolls 77 (1-100)")
    assert.same({ "Tamsin Vale SR 40+20" }, order(ns))
    local text = logText()
    assert.matches("'Rowzy Forsen' on roll %S+: out of range %(900, 1%-1000%)", text)
    assert.matches("'Bob Smith' on roll %S+: out of range %(99, 50%-100%)", text)
    assert.matches("'Tamsin Vale' on roll %S+: a second roll", text)
    assert.matches("'Ola Nordmann' on roll %S+: outside the roll window", text)
  end)

  it("ignores roll lines from outside the group", function()
    local ns = hostInRaid()
    ns.reserves.rolls.StartRoll(drapeLink, 20)
    roll(ns, "Random Stranger rolls 100 (1-100)")
    assert.same({}, order(ns))
  end)

  it("leaves rolls to the host", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = copy(raidUnits), leader = "raid2" })
    useList(ns)
    local ok, message = ns.reserves.rolls.StartRoll(drapeLink, 20)
    assert.is_false(ok)
    assert.matches("Only the master looter", message, 1, true)
    assert.is_nil(ns.reserves.rolls.GetSession())
  end)
end)

describe("a roll's life", function()
  it("opens one roll at a time", function()
    local ns = hostInRaid()
    assert.is_true(ns.reserves.rolls.StartRoll(drapeLink, 20))
    local ok, message = ns.reserves.rolls.StartRoll(headLink, 20)
    assert.is_false(ok)
    assert.equals("End the roll for " .. drapeLink .. " first.", message)
    closeRoll(ns)
    assert.is_true(ns.reserves.rolls.StartRoll(headLink, 20))
  end)

  it("gives only once the roll closed and the pick grace passed", function()
    local ns = hostInRaid()
    ns.reserves.rolls.StartRoll(drapeLink, 20)
    roll(ns, "Tamsin Vale rolls 87 (1-100)")
    WowStub.time = WowStub.time + 21
    assert.is_nil(ns.reserves.rolls.AwardRoll("tamsin-vale"))
    assert.is_false(ns.reserves.rolls.CanGive())
    closeRoll(ns)
    assert.is_true(ns.reserves.rolls.CanGive())
    assert.is_table(ns.reserves.rolls.AwardRoll("tamsin-vale"))
  end)

  it("calls a tie at the top instead of picking one by name", function()
    local ns = hostInRaid()
    ns.reserves.rolls.StartRoll(headLink, 20)
    roll(ns, "Rowzy Forsen rolls 90 (1-100)")
    roll(ns, "Ola Nordmann rolls 90 (1-100)")
    roll(ns, "Bob Smith rolls 40 (1-100)")
    closeRoll(ns)
    assert.equals("Rolls closed for " .. headLink .. ". Tie: Ola Nordmann (MS 90), Rowzy Forsen (MS 90)", ns.chat[#ns.chat].text)
  end)

  it("sends the seconds left when the start leaves the queue, and nothing once the roll ended", function()
    local ns = hostInRaid()
    local start
    ns.communication.SendGroupMessage = function(msgType, build)
      if msgType == ns.enums.addonMessagesTypes.rollStart then start = build end
    end
    ns.reserves.rolls.StartRoll(drapeLink, 20)
    WowStub.time = WowStub.time + 8 -- behind other messages in the send queue
    assert.equals("Z1765313000-1^17078^12^" .. drapeLink, start())
    ns.reserves.rolls.EndRoll()
    assert.is_nil(start())
  end)

  it("won't roll on a copy of a hidden list that came without its reserves", function()
    local ns = hostInRaid()
    WowUtilsDB.localData.reserves.lists.K7Q2MX.stripped = true
    local ok, message = ns.reserves.rolls.StartRoll(drapeLink, 20)
    assert.is_false(ok)
    assert.equals("Your copy of K7Q2MX has no reserves, it was shared hidden. Paste it from the site first.", message)
    assert.is_nil(ns.reserves.rolls.GetSession())
  end)

  it("closes once when the host ends the roll early", function()
    local ns = hostInRaid()
    ns.reserves.rolls.StartRoll(drapeLink, 20)
    roll(ns, "Tamsin Vale rolls 87 (1-100)")
    ns.reserves.rolls.EndRoll()
    WowStub.time = WowStub.time + 1
    roll(ns, "Bob Smith rolls 99 (1-100)") -- after the end
    WowStub.time = WowStub.time + 30
    runTimers() -- the end's close and the original one
    local closed = 0
    for _, line in ipairs(ns.chat) do
      if line.text:match("^Rolls closed") then closed = closed + 1 end
    end
    assert.equals(1, closed)
    assert.same({ "Tamsin Vale SR 87+20" }, order(ns))
  end)

  it("queues no second close when the host ends the roll twice in one frame", function()
    local ns = hostInRaid()
    ns.reserves.rolls.StartRoll(drapeLink, 20)
    ns.reserves.rolls.EndRoll()
    local queued = #WowStub.timers
    ns.reserves.rolls.EndRoll()
    assert.equals(queued, #WowStub.timers)
  end)
end)

describe("the raider's buttons", function()
  local function offer(ns, sender)
    WowStub.receive(ns, "Z1765313000-1^17078^20^" .. drapeLink, sender or "Me Self")
  end

  local function raider(first, last)
    local ns = newAddon({ inGroup = true, inRaid = true, units = { player = { first, last }, raid1 = { "Me", "Self" }, raid2 = { first, last }, raid3 = { "Tamsin", "Vale" } }, leader = "raid1" })
    ns.me.name = first .. " " .. last
    useList(ns)
    return ns
  end

  it("offers SR only to a raider who reserved the item, and rolls 1-100 for it without a message", function()
    local reserver = raider("Bob", "Smith")
    offer(reserver)
    assert.is_true(reserver.raiderRollShown)
    assert.is_true(reserver.reserves.rolls.GetOffered().reserved)
    assert.is_true(reserver.reserves.rolls.Pick("SR"))
    assert.same({ { 1, 100 } }, reserver.randomRolls)
    assert.same({}, reserver.sent)
    assert.is_false(reserver.reserves.rolls.Pick("MS")) -- one roll per offer

    local other = raider("Rowzy", "Forsen")
    offer(other)
    assert.is_false(other.reserves.rolls.GetOffered().reserved)
    assert.is_false(other.reserves.rolls.Pick("SR"))
    assert.same({}, other.randomRolls)
  end)

  it("tells the host when a reserver rolls MS", function()
    local ns = raider("Bob", "Smith")
    offer(ns)
    assert.is_true(ns.reserves.rolls.Pick("MS"))
    assert.same({ { 1, 100 } }, ns.randomRolls)
    assert.same({ { msgType = "Z", payload = "a1765313000-1^MS" } }, ns.sent)
  end)

  it("keeps a reserve the raider's copy lacks: no MS pick goes out, the host's copy counts SR", function()
    local ns = raider("Bob", "Smith")
    -- an older copy from before Bob reserved, or a hidden list's share, which has nobody's reserves
    table.remove(WowUtilsDB.localData.reserves.lists.K7Q2MX.entries, 2)
    offer(ns)
    assert.is_false(ns.reserves.rolls.GetOffered().reserved)
    assert.is_true(ns.reserves.rolls.Pick("MS"))
    assert.same({ { 1, 100 } }, ns.randomRolls)
    assert.same({}, ns.sent)

    local host = hostInRaid()
    host.reserves.rolls.StartRoll(drapeLink, 20)
    roll(host, "Bob Smith rolls 85 (1-100)")
    assert.same({ "Bob Smith SR 85+0" }, order(host))
  end)

  it("ends the raider's roll when the host's ends, however long the start waited to go out", function()
    local ns = raider("Rowzy", "Forsen")
    WowStub.receive(ns, "Z1765313000-1^17078^2^" .. drapeLink, "Me Self") -- sent with 2 seconds left
    assert.equals(WowStub.time + 2, ns.reserves.rolls.GetOffered().endsAt)
  end)

  it("rolls 1-99 for OS, which the server's line says by itself", function()
    local ns = raider("Rowzy", "Forsen")
    offer(ns)
    assert.is_true(ns.reserves.rolls.Pick("OS"))
    assert.same({ { 1, 99 } }, ns.randomRolls)
    assert.same({}, ns.sent)
  end)

  it("ignores a roll offered by someone who isn't the host", function()
    local ns = raider("Rowzy", "Forsen")
    offer(ns, "Tamsin Vale")
    assert.is_nil(ns.reserves.rolls.GetOffered())
  end)

end)

describe("awards", function()
  it("writes the winner's award in the website's shape, with a lootMasterGuid:serverTime:itemId:counter id", function()
    local ns = hostInRaid()
    ns.reserves.rolls.StartRoll(drapeLink, 20)
    roll(ns, "Tamsin Vale rolls 87 (1-100)")
    roll(ns, "Rowzy Forsen rolls 60 (1-100)")
    closeRoll(ns)
    local award = assert(ns.reserves.rolls.AwardRoll("tamsin-vale"))
    local id = "Player-6000-0A1B2C3D:1765313000:17078:1"
    assert.same({
      id = id,
      listCode = "K7Q2MX",
      itemId = 17078,
      itemLink = drapeLink,
      winner = "Tamsin Vale",
      rollType = "SR",
      roll = 87,
      at = NOW,
      instanceId = 249,
    }, WowUtilsDB.localData.awards[id])
    assert.equals(award, WowUtilsDB.localData.awards[id])
    -- a second copy given in the same second gets the next counter
    local second = assert(ns.reserves.rolls.AwardRoll("rowzy-forsen"))
    assert.equals("Player-6000-0A1B2C3D:1765313000:17078:2", second.id)
    assert.equals("MS", second.rollType)
    assert.same({ id, second.id }, { ns.awardsSent[1].id, ns.awardsSent[2].id })
    assert.same(WowUtilsDB.localData.awards[id], ns.reservesFormat.ParseAward(C_EncodingUtil.DeserializeCBOR(ns.awardsSent[1].payload:sub(2))))
    assert.same({ text = drapeLink .. " goes to Tamsin Vale (SR 87 +20)", chatType = "RAID" }, ns.chat[#ns.chat - 1])
  end)

  it("writes a free award with no roll, to a group member only", function()
    local ns = hostInRaid()
    assert.is_true(ns.reserves.rolls.AwardFree("Rowzy Forsen", headLink))
    local award = WowUtilsDB.localData.awards["Player-6000-0A1B2C3D:1765313000:18423:1"]
    assert.equals("FREE", award.rollType)
    assert.is_nil(award.roll)
    assert.equals("Rowzy Forsen", award.winner)
    local ok, message = ns.reserves.rolls.AwardFree("Random Stranger", headLink)
    assert.is_false(ok)
    assert.equals("Random Stranger isn't exactly one member of the group.", message)
  end)
end)

describe("master loot give", function()
  local function masterLooter(candidates, extraUnits)
    local ns = hostInRaid({ masterLooterRaidIndex = 1, candidates = candidates, lootSlots = { [2] = drapeLink, [3] = drapeLink } })
    for unit, name in pairs(extraUnits or {}) do WowStub.units[unit] = name end
    ns.reserves.OnLootWindow({
      { itemLink = headLink, slot = 1, quality = 4, sourceGuid = "Creature-1" },
      { itemLink = drapeLink, slot = 2, quality = 4, sourceGuid = "Creature-1" },
      { itemLink = drapeLink, slot = 3, quality = 4, sourceGuid = "Creature-1" },
    })
    return ns
  end

  it("gives the item from the loot window to the winner's candidate", function()
    local ns = masterLooter({ "Me", "Rowzy", "Tamsin" })
    ns.reserves.rolls.StartRoll(drapeLink, 20)
    roll(ns, "Tamsin Vale rolls 87 (1-100)")
    closeRoll(ns)
    ns.reserves.rolls.AwardRoll("tamsin-vale")
    assert.same({ { 2, 3 } }, ns.given)
  end)

  it("gives a second copy from the next slot, never the one already given", function()
    local ns = masterLooter({ "Me", "Rowzy", "Tamsin" })
    ns.reserves.rolls.AwardFree("Tamsin Vale", drapeLink)
    ns.reserves.rolls.AwardFree("Rowzy Forsen", drapeLink) -- slot 2 still reads full right after the give
    assert.same({ { 2, 3 }, { 3, 2 } }, ns.given)
  end)

  it("forgets given slots when the loot closes", function()
    local ns = masterLooter({ "Me", "Rowzy", "Tamsin" })
    ns.reserves.rolls.AwardFree("Tamsin Vale", drapeLink)
    assert.same({ [2] = true }, ns.reserves.rolls.GetGivenSlots())
    ns.reserves.rolls.LOOT_CLOSED()
    assert.same({}, ns.reserves.rolls.GetGivenSlots())
    assert.same({}, ns.reserves.rolls.GetLootItems())
  end)

  it("refuses when the winner isn't a candidate and another Tamsin is", function()
    local ns = masterLooter({ "Me", "Rowzy", "Tamsin Rook" }, { raid6 = { "Tamsin", "Rook" } })
    local _, message = ns.reserves.rolls.AwardFree("Tamsin Vale", drapeLink)
    assert.same({}, ns.given)
    assert.matches("Couldn't tell which candidate is Tamsin Vale", message, 1, true)
  end)

  it("refuses a first name alone when two members have it, whatever the client guesses", function()
    local ns = masterLooter({ "Me", "Rowzy", "Tamsin" }, { raid6 = { "Tamsin", "Rook" } })
    WowStub.aliases.Tamsin = "raid3" -- the client's own reading would pick Tamsin Vale
    ns.reserves.rolls.AwardFree("Tamsin Vale", drapeLink)
    assert.same({}, ns.given)
  end)

  it("writes and announces the award only once the slot empties", function()
    local ns = masterLooter({ "Me", "Rowzy", "Tamsin" })
    ns.reserves.rolls.StartRoll(drapeLink, 20)
    roll(ns, "Tamsin Vale rolls 87 (1-100)")
    closeRoll(ns)
    local chatBefore = #ns.chat
    local award, message, giving = ns.reserves.rolls.AwardRoll("tamsin-vale")
    assert.is_nil(award)
    assert.is_true(giving)
    assert.equals("Giving " .. drapeLink .. " to Tamsin Vale.", message)
    assert.same({}, WowUtilsDB.localData.awards)
    assert.equals(chatBefore, #ns.chat)
    assert.is_true(ns.reserves.rolls.IsGiven("tamsin-vale")) -- no second give while it lands
    assert.is_nil(ns.reserves.rolls.AwardRoll("tamsin-vale"))

    ns.reserves.rolls.LOOT_SLOT_CLEARED(2)
    local id, written = next(WowUtilsDB.localData.awards)
    assert.equals("Tamsin Vale", written.winner)
    assert.equals(id, ns.reserves.rolls.GetSession().awarded["tamsin-vale"])
    assert.matches(" goes to Tamsin Vale (SR 87 +20)", ns.chat[#ns.chat].text, 1, true)
    assert.equals(1, #ns.awardsSent)
  end)

  it("records nothing for a give that didn't land, and gives the slot again", function()
    local ns = masterLooter({ "Me", "Rowzy", "Tamsin" })
    assert.is_true(ns.reserves.rolls.AwardFree("Tamsin Vale", drapeLink))
    runTimers() -- the slot still holds the drape: full bags, out of range
    assert.same({}, WowUtilsDB.localData.awards)
    assert.same({}, ns.awardsSent)
    assert.same({}, ns.reserves.rolls.GetGivenSlots())
    assert.matches("didn't reach Tamsin Vale", WowStub.printed[#WowStub.printed], 1, true)
    ns.reserves.rolls.AwardFree("Tamsin Vale", drapeLink)
    assert.same({ { 2, 3 }, { 2, 3 } }, ns.given)
  end)

  it("counts a give as landed when its slot reads empty, or the loot closed, without LOOT_SLOT_CLEARED", function()
    local ns = masterLooter({ "Me", "Rowzy", "Tamsin" })
    ns.reserves.rolls.AwardFree("Tamsin Vale", drapeLink)
    ns.lootSlots[2] = nil
    runTimers()
    assert.equals(1, CountTable(WowUtilsDB.localData.awards))

    local closed = masterLooter({ "Me", "Rowzy", "Tamsin" })
    closed.reserves.rolls.AwardFree("Rowzy Forsen", drapeLink)
    closed.reserves.rolls.LOOT_CLOSED()
    local _, award = next(WowUtilsDB.localData.awards)
    assert.equals("Rowzy Forsen", award.winner)
  end)
end)

describe("auto assign rules", function()
  local greyLink = "|cff9d9d9d|Hitem:2934::::::::60:::::|h[Ruined Leather Scraps]|h|r"
  local reservedGreyLink = "|cff9d9d9d|Hitem:2935::::::::60:::::|h[Broken Fang]|h|r"
  local greenLink = "|cff1eff00|Hitem:2101::::::::60:::::|h[Light Quiver]|h|r"
  local blueLink = "|cff0070dd|Hitem:13965::::::::60:::::|h[Blackhand's Breadth]|h|r"
  local window = {
    { itemLink = greyLink, slot = 1, quality = 0, sourceGuid = "Creature-1" },
    { itemLink = reservedGreyLink, slot = 2, quality = 0, sourceGuid = "Creature-1" },
    { itemLink = greenLink, slot = 3, quality = 2, sourceGuid = "Creature-1" },
    { itemLink = blueLink, slot = 4, quality = 3, sourceGuid = "Creature-1" },
    { itemLink = headLink, slot = 5, quality = 4, sourceGuid = "Creature-1" },
  }
  local slots = { greyLink, reservedGreyLink, greenLink, blueLink, headLink }

  ---the host as master looter with the rules on, and a list on which Ola reserved the grey in slot 2
  local function lootMaster(rules, extra)
    local opts = { masterLooterRaidIndex = 1, candidates = { "Me", "Rowzy", "Tamsin" }, lootSlots = slots }
    for k, v in pairs(extra or {}) do opts[k] = v end
    local ns = hostInRaid(opts)
    ns.debugMode = true
    WowUtilsDB.localData.reserves.lists.K7Q2MX = assert(ns.reservesFormat.ParseList({
      code = "K7Q2MX",
      entries = { { name = "Ola Nordmann", items = { { itemId = 2935 } } } },
      hard = {},
    }))
    WowUtilsDB.options.reserves.autoAssign = { enabled = true, rules = rules }
    return ns
  end

  local function debugText()
    return table.concat(WowStub.printed, "\n")
  end

  it("gives a grey by a quality rule and keeps a reserved grey back", function()
    local ns = lootMaster({ { match = "quality", quality = 0, target = "Rowzy Forsen" } })
    ns.reserves.OnLootWindow(window)
    assert.same({ { 1, 2 } }, ns.given)
    assert.matches("kept " .. reservedGreyLink .. " back, reserved on K7Q2MX", debugText(), 1, true)
  end)

  it("gives an item by an item rule, to the master looter for self", function()
    local ns = lootMaster({ { match = "item", itemId = 2101, target = "self" } })
    ns.reserves.OnLootWindow(window)
    assert.same({ { 3, 1 } }, ns.given)
  end)

  it("gives nothing when we aren't the master looter or the loot isn't master loot", function()
    local rules = { { match = "quality", quality = 0, target = "Rowzy Forsen" } }
    local other = lootMaster(rules, { masterLooterRaidIndex = 2 })
    other.reserves.OnLootWindow(window)
    assert.same({}, other.given)
    assert.same({}, WowUtilsDB.localData.awards)
    -- the rules aren't even tried, not just refused at the give
    assert.is_nil(debugText():find("auto assign", 1, true))
    local group = lootMaster(rules, { masterLooterRaidIndex = false })
    group.reserves.OnLootWindow(window)
    assert.same({}, group.given)
    assert.same({}, WowUtilsDB.localData.awards)
    assert.is_nil(debugText():find("auto assign", 1, true))
  end)

  it("never gives a quality rule above uncommon with no list active", function()
    local ns = lootMaster({
      { match = "quality", quality = 3, target = "Rowzy Forsen" },
      { match = "quality", quality = 2, target = "Rowzy Forsen" },
    })
    WowUtilsDB.localData.reserves.active = nil
    ns.reserves.OnLootWindow(window)
    assert.same({ { 3, 2 } }, ns.given)
    assert.matches("kept " .. blueLink .. " back, a quality 3 rule with no list active", debugText(), 1, true)
  end)

  it("keeps back an item at or above the list's reserve quality, even by an item rule", function()
    local ns = lootMaster({ { match = "item", itemId = 18423, target = "Rowzy Forsen" } })
    ns.reserves.OnLootWindow(window)
    assert.same({}, ns.given)
    assert.matches("kept " .. headLink .. " back, quality 4 is at or above what K7Q2MX reserves", debugText(), 1, true)
  end)

  it("writes a free award for each give once it lands, told to the guild, not the raid", function()
    local ns = lootMaster({ { match = "quality", quality = 0, target = "Rowzy Forsen" } })
    ns.reserves.OnLootWindow(window)
    assert.same({}, WowUtilsDB.localData.awards)
    ns.reserves.rolls.LOOT_SLOT_CLEARED(1)
    local id = "Player-6000-0A1B2C3D:1765313000:2934:1"
    local award = WowUtilsDB.localData.awards[id]
    assert.same({
      id = id, listCode = "K7Q2MX", itemId = 2934, itemLink = greyLink, winner = "Rowzy Forsen",
      rollType = "FREE", at = NOW, instanceId = 249, autoAssigned = true,
    }, award)
    assert.equals(id, ns.awardsSent[1].id)
    -- the flag stays on our copy, the guild gets the award as the format writes it
    assert.same(ns.reservesFormat.AwardToWire(award), C_EncodingUtil.DeserializeCBOR(ns.awardsSent[1].payload:sub(2)))
    for _, line in ipairs(ns.chat) do
      assert.is_nil(line.text:find("goes to", 1, true))
    end
    assert.equals("Gave 1 item by your rules", ns.reserves.rolls.GetAutoAssignNote().text)
  end)

  it("adds a rule from the options window, our own name as self, and refuses a repeat or a bad value", function()
    local ns = lootMaster({})
    local rolls = ns.reserves.rolls
    assert.is_true(rolls.AddAutoAssignRule({ match = "quality", quality = 0, target = "Me Self" }))
    assert.is_true(rolls.AddAutoAssignRule({ match = "item", itemId = 2101, target = " Rowzy Forsen " }))
    assert.same({
      { match = "quality", quality = 0, target = "self" },
      { match = "item", itemId = 2101, target = "Rowzy Forsen" },
    }, rolls.GetAutoAssignRules())
    assert.same({ false, "There's a rule for that already, remove it first." }, { rolls.AddAutoAssignRule({ match = "quality", quality = 0, target = "Ola Nordmann" }) })
    assert.same({ false, "Pick a quality from poor to epic." }, { rolls.AddAutoAssignRule({ match = "quality", quality = 5, target = "self" }) })
    assert.same({ false, "Type the item's id." }, { rolls.AddAutoAssignRule({ match = "item", itemId = 0, target = "self" }) })
    rolls.RemoveAutoAssignRule(1)
    assert.same({ { match = "item", itemId = 2101, target = "Rowzy Forsen" } }, rolls.GetAutoAssignRules())
  end)

  it("gives nothing on a copy of a hidden list that came without its reserves", function()
    local ns = lootMaster({ { match = "quality", quality = 0, target = "Rowzy Forsen" } })
    WowUtilsDB.localData.reserves.lists.K7Q2MX.stripped = true
    ns.reserves.OnLootWindow(window)
    assert.same({}, ns.given)
  end)

  it("writes no award when the target isn't a master loot candidate", function()
    local ns = lootMaster({ { match = "quality", quality = 0, target = "Rowzy Forsen" } }, { candidates = { "Me" } })
    ns.reserves.OnLootWindow(window)
    assert.same({}, WowUtilsDB.localData.awards)
    assert.is_nil(ns.reserves.rolls.GetAutoAssignNote())
  end)
end)

describe("the roll window coming up", function()
  local epic = { { itemLink = drapeLink, slot = 1, quality = 4, sourceGuid = "Creature-1" } }

  it("comes up once per corpse for the host with a list", function()
    local ns = hostInRaid()
    ns.reserves.OnLootWindow(epic)
    assert.is_true(ns.rollWindowShown)
    ns.rollWindowShown = nil
    ns.reserves.OnLootWindow(epic)
    assert.is_nil(ns.rollWindowShown)
  end)

  it("stays down without a list or master loot", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = copy(raidUnits), leader = "raid1" })
    ns.reserves.OnLootWindow(epic)
    assert.is_nil(ns.rollWindowShown)
    local ml = newAddon({ inGroup = true, inRaid = true, units = copy(raidUnits), leader = "raid1", masterLooterRaidIndex = 1 })
    ml.reserves.OnLootWindow(epic)
    assert.is_true(ml.rollWindowShown)
  end)
end)

describe("award broadcast", function()
  local DAY = 24 * 60 * 60
  local function payload(ns, overrides)
    local award = {
      id = "Player-6000-0B0B0B0B:1765313000:17078:1", listCode = "K7Q2MX", itemId = 17078, itemLink = drapeLink,
      winner = "Tamsin Vale", rollType = "SR", roll = 87, at = NOW,
    }
    for k, v in pairs(overrides or {}) do award[k] = v end
    if overrides and overrides.at and not overrides.id then
      award.id = string.format("Player-6000-0B0B0B0B:%d:17078:1", overrides.at)
    end
    return award
  end

  it("stores a guildmate's award by id once with who sent it, a repeat changes nothing", function()
    local ns = newAddon()
    ns.reserves.OnGuildAward(payload(ns), "Rowzy Forsen", "6000-0B0B0B0B")
    ns.reserves.OnGuildAward(payload(ns, { winner = "Rowzy Forsen" }), "Rowzy Forsen", "6000-0B0B0B0B")
    local stored = {}
    for id, award in pairs(WowUtilsDB.localData.awards) do stored[id] = award.winner .. " from " .. award.heardFrom end
    assert.same({ ["Player-6000-0B0B0B0B:1765313000:17078:1"] = "Tamsin Vale from rowzy-forsen" }, stored)
    local _, count = logText():gsub("stored award", "")
    assert.equals(1, count)
  end)

  it("refuses awards from more than 30 days ago or more than an hour ahead", function()
    local ns = newAddon()
    ns.reserves.OnGuildAward(payload(ns, { at = NOW - 31 * DAY }), "Rowzy Forsen", "6000-0B0B0B0B")
    ns.reserves.OnGuildAward(payload(ns, { at = NOW + 2 * 3600 }), "Rowzy Forsen", "6000-0B0B0B0B")
    assert.same({}, WowUtilsDB.localData.awards)
    ns.reserves.OnGuildAward(payload(ns, { at = NOW - 29 * DAY }), "Rowzy Forsen", "6000-0B0B0B0B")
    ns.reserves.OnGuildAward(payload(ns, { at = NOW + 1800 }), "Rowzy Forsen", "6000-0B0B0B0B")
    local count = 0
    for _ in pairs(WowUtilsDB.localData.awards) do count = count + 1 end
    assert.equals(2, count)
    local text = logText()
    assert.matches("wasn't stored: outside the 30 day window", text, 1, true)
    assert.matches("wasn't stored: too far in the future", text, 1, true)
  end)

  it("makes room by dropping a loot master's oldest award past their cap", function()
    local ns = newAddon()
    ns.reservesFormat.maxHeardPerLootMaster = 2
    for i = 3, 1, -1 do -- oldest first, as they were handed out
      ns.reserves.OnGuildAward(payload(ns, { at = NOW - i * 60 }), "Rowzy Forsen", "6000-0B0B0B0B")
    end
    assert.is_nil(WowUtilsDB.localData.awards[string.format("Player-6000-0B0B0B0B:%d:17078:1", NOW - 180)])
    assert.is_table(WowUtilsDB.localData.awards[string.format("Player-6000-0B0B0B0B:%d:17078:1", NOW - 60)])
    assert.is_table(WowUtilsDB.localData.awards[string.format("Player-6000-0B0B0B0B:%d:17078:1", NOW - 120)])
  end)

  it("makes room in a full log by dropping the oldest heard award, never one of ours", function()
    local ns = newAddon()
    local F = ns.reservesFormat
    F.maxAwards = 3
    local awards = WowUtilsDB.localData.awards
    awards.own = { id = "own", at = NOW - 20 * DAY } -- older than anything heard, and ours
    ns.reserves.OnGuildAward(payload(ns, { at = NOW - 60 }), "Rowzy Forsen", "6000-0B0B0B0B")
    ns.reserves.OnGuildAward(payload(ns, { at = NOW - 120 }), "Rowzy Forsen", "6000-0B0B0B0B")
    ns.reserves.OnGuildAward(payload(ns, { at = NOW - 30 }), "Rowzy Forsen", "6000-0B0B0B0B")
    assert.is_table(awards.own)
    assert.is_nil(awards[string.format("Player-6000-0B0B0B0B:%d:17078:1", NOW - 120)])
    assert.is_table(awards[string.format("Player-6000-0B0B0B0B:%d:17078:1", NOW - 30)])

    -- a log full of our own awards takes nothing heard
    F.maxAwards = 1
    for id in pairs(awards) do if id ~= "own" then awards[id] = nil end end
    ns.reserves.OnGuildAward(payload(ns), "Rowzy Forsen", "6000-0B0B0B0B")
    assert.same({ "own" }, (function() local ids = {} for id in pairs(awards) do table.insert(ids, id) end return ids end)())
  end)

  ---a broadcast award from one sender, with an id under the loot master GUID it claims
  local function heard(ns, guidHex, at, sender)
    local id = string.format("Player-6000-%s:%d:17078:1", guidHex, at)
    ns.reserves.OnGuildAward(payload(ns, { id = id, at = at }), sender, "6000-" .. guidHex)
    return id
  end

  it("caps each sender, so one sender naming many loot masters can't push out another's awards", function()
    local ns = newAddon()
    local F = ns.reservesFormat
    F.maxAwards = 4
    F.maxHeardPerSender = 2
    local real = heard(ns, "0B0B0B0B", NOW - 600, "Rowzy Forsen")
    for i = 1, 4 do heard(ns, string.format("EEEE000%d", i), NOW - 10 + i, "Evil Guy") end
    local awards = WowUtilsDB.localData.awards
    local fromEvil = {}
    for id, a in pairs(awards) do if a.heardFrom == "evil-guy" then table.insert(fromEvil, id) end end
    table.sort(fromEvil)
    assert.is_table(awards[real])
    assert.same({ string.format("Player-6000-EEEE0003:%d:17078:1", NOW - 7), string.format("Player-6000-EEEE0004:%d:17078:1", NOW - 6) }, fromEvil)
  end)

  it("never lets an award older than all of a sender's kept ones push one out", function()
    local ns = newAddon()
    ns.reservesFormat.maxHeardPerSender = 2
    local a = heard(ns, "0B0B0B0B", NOW - 60, "Rowzy Forsen")
    local b = heard(ns, "0C0C0C0C", NOW - 30, "Rowzy Forsen")
    local old = heard(ns, "0D0D0D0D", NOW - 29 * DAY, "Rowzy Forsen")
    local awards = WowUtilsDB.localData.awards
    assert.is_table(awards[a])
    assert.is_table(awards[b])
    assert.is_nil(awards[old])
    assert.matches("wasn't stored: older than every award kept", logText(), 1, true)
  end)

  it("never lets an award older than every heard one push one out of a full log", function()
    local ns = newAddon()
    ns.reservesFormat.maxAwards = 2
    local a = heard(ns, "0B0B0B0B", NOW - 60, "Rowzy Forsen")
    local b = heard(ns, "0C0C0C0C", NOW - 30, "Bob Smith")
    local old = heard(ns, "0D0D0D0D", NOW - 29 * DAY, "Ola Nordmann")
    local awards = WowUtilsDB.localData.awards
    assert.is_table(awards[a])
    assert.is_table(awards[b])
    assert.is_nil(awards[old])
    assert.matches("wasn't stored: older than every award kept", logText(), 1, true)
  end)

  it("logs each cap that refuses one sender's award, not only the first", function()
    local ns = newAddon()
    ns.reservesFormat.maxHeardPerSender = 2
    ns.reservesFormat.maxAwards = 3
    heard(ns, "0B0B0B0B", NOW - 60, "Rowzy Forsen")
    heard(ns, "0C0C0C0C", NOW - 30, "Rowzy Forsen")
    heard(ns, "0D0D0D0D", NOW - 20, "Bob Smith")
    heard(ns, "0E0E0E0E", NOW - 29 * DAY, "Rowzy Forsen") -- refused by the sender cap
    ns.reservesFormat.maxHeardPerSender = 200
    heard(ns, "0F0F0F0F", NOW - 28 * DAY, "Rowzy Forsen") -- refused by the full log
    assert.matches("older than every award kept from this sender", logText(), 1, true)
    assert.matches("older than every award kept in the full log", logText(), 1, true)
  end)

  it("ignores an award whose id names another loot master than the sender", function()
    local ns = newAddon()
    ns.reserves.OnGuildAward(payload(ns), "Rowzy Forsen", "6000-0C0C0C0C")
    assert.same({}, WowUtilsDB.localData.awards)
  end)

  it("ignores an award whose loot master the client knows by another name, and logs both spellings", function()
    local ns = newAddon()
    _G.GetPlayerInfoByGUID = function() return "Warrior", "WARRIOR", "Human", "Human", 2, "Tamsin", "" end
    ns.reserves.OnGuildAward(payload(ns), "Rowzy Forsen", "6000-0B0B0B0B")
    assert.same({}, WowUtilsDB.localData.awards)
    assert.matches("the client names Player-6000-0B0B0B0B 'Tamsin' but the sender is 'Rowzy Forsen'", logText(), 1, true)
  end)

  it("ignores awards that don't read as an award", function()
    local ns = newAddon()
    for _, bad in ipairs({
      { rollType = "NEED" },
      { roll = 101 },
      { rollType = "FREE" }, -- a free award carries no roll
      { at = NOW + 1, id = "Player-6000-0B0B0B0B:1765313000:17078:1" }, -- the id's time
      { itemLink = headLink }, -- another item than the id's
      { itemLink = "|cffa335ee|Hitem:17078|h[Drape]|h|r|Kq1|k" },
    }) do
      ns.reserves.OnGuildAward(payload(ns, bad), "Rowzy Forsen", "6000-0B0B0B0B")
    end
    assert.same({}, WowUtilsDB.localData.awards)
  end)
end)

describe("taking an award back", function()
  local heardId = "Player-6000-0B0B0B0B:1765313000:17078:1"
  local function heardAward()
    return { id = heardId, listCode = "K7Q2MX", itemId = 17078, itemLink = drapeLink, winner = "Tamsin Vale", rollType = "SR", roll = 87, at = NOW }
  end

  it("marks our own award undone, tells the guild the id and time, and the raid one line", function()
    local ns = hostInRaid()
    assert.is_true(ns.reserves.rolls.AwardFree("Rowzy Forsen", headLink))
    local id = "Player-6000-0A1B2C3D:1765313000:18423:1"
    WowStub.now = NOW + 120
    local ok, message = ns.reserves.rolls.UndoAward(id)
    assert.is_true(ok)
    assert.equals("Taken back: " .. headLink .. " from Rowzy Forsen", message)
    assert.equals(NOW + 120, WowUtilsDB.localData.awards[id].undone)
    assert.equals(1, #ns.undosSent)
    assert.equals(id, ns.undosSent[1].id)
    local payload = ns.undosSent[1].payload
    assert.equals("b", payload:sub(1, 1))
    assert.same({ id = id, undone = NOW + 120 }, C_EncodingUtil.DeserializeCBOR(payload:sub(2)))
    assert.same({ text = "Taken back: " .. headLink .. " from Rowzy Forsen", chatType = "RAID" }, ns.chat[#ns.chat])
  end)

  it("refuses someone else's award and one taken back already", function()
    local ns = hostInRaid()
    ns.reserves.OnGuildAward(heardAward(), "Rowzy Forsen", "6000-0B0B0B0B")
    local ok, message = ns.reserves.rolls.UndoAward(heardId)
    assert.is_false(ok)
    assert.equals("Only the loot master who gave an item can take it back.", message)
    assert.is_nil(WowUtilsDB.localData.awards[heardId].undone)
    -- another loot master's award not marked as heard is refused all the same
    local other = assert(ns.reservesFormat.ParseAward(heardAward()))
    other.id = "Player-6000-0C0C0C0C:1765313000:17078:1"
    WowUtilsDB.localData.awards[other.id] = other
    assert.is_false((ns.reserves.rolls.UndoAward(other.id)))
    assert.is_nil(other.undone)

    ns.reserves.rolls.AwardFree("Rowzy Forsen", headLink)
    local id = "Player-6000-0A1B2C3D:1765313000:18423:1"
    assert.is_true((ns.reserves.rolls.UndoAward(id)))
    WowStub.now = NOW + 60
    ok, message = ns.reserves.rolls.UndoAward(id)
    assert.is_false(ok)
    assert.equals(headLink .. " was taken back from Rowzy Forsen already.", message)
    assert.equals(NOW, WowUtilsDB.localData.awards[id].undone)
    assert.equals(1, #ns.undosSent)
  end)

  it("takes back our last award with /wu sr undo, and says so when it was already", function()
    local ns = hostInRaid()
    ns.reserves.rolls.AwardFree("Rowzy Forsen", headLink)
    WowStub.now = NOW + 30
    ns.reserves.rolls.AwardFree("Bob Smith", drapeLink)
    ns.reserves.SlashCommand("undo")
    local awards = WowUtilsDB.localData.awards
    assert.is_nil(awards["Player-6000-0A1B2C3D:1765313000:18423:1"].undone)
    assert.equals(NOW + 30, awards["Player-6000-0A1B2C3D:1765313030:17078:1"].undone)
    assert.equals("Taken back: " .. drapeLink .. " from Bob Smith", WowStub.printed[#WowStub.printed])
    ns.reserves.SlashCommand("undo")
    assert.equals(drapeLink .. " was taken back from Bob Smith already.", WowStub.printed[#WowStub.printed])
    assert.is_nil(awards["Player-6000-0A1B2C3D:1765313000:18423:1"].undone)
  end)

  it("lets the host give a taken back roll's item again, to the same roller too", function()
    local ns = hostInRaid()
    ns.reserves.rolls.StartRoll(drapeLink, 20)
    roll(ns, "Tamsin Vale rolls 87 (1-100)")
    closeRoll(ns)
    local first = assert(ns.reserves.rolls.AwardRoll("tamsin-vale"))
    assert.is_true(ns.reserves.rolls.IsGiven("tamsin-vale"))
    assert.is_nil(ns.reserves.rolls.AwardRoll("tamsin-vale"))
    ns.reserves.rolls.UndoAward(first.id)
    assert.is_false(ns.reserves.rolls.IsGiven("tamsin-vale"))
    local second = assert(ns.reserves.rolls.AwardRoll("tamsin-vale"))
    assert.are_not.equal(first.id, second.id)
    assert.is_true(ns.reserves.rolls.IsGiven("tamsin-vale"))
  end)

  it("applies a guildmate's undo only from the award's own loot master", function()
    local ns = newAddon()
    ns.reserves.OnGuildAward(heardAward(), "Rowzy Forsen", "6000-0B0B0B0B")
    local award = WowUtilsDB.localData.awards[heardId]
    -- someone else, whether the header names their own GUID or the loot master's
    ns.reserves.OnGuildAwardUndo({ id = heardId, undone = NOW + 60 }, "Bob Smith", "6000-0C0C0C0C")
    assert.is_nil(award.undone)
    _G.GetPlayerInfoByGUID = function() return "Warrior", "WARRIOR", "Human", "Human", 2, "Rowzy", "Forsen" end
    ns.reserves.OnGuildAwardUndo({ id = heardId, undone = NOW + 60 }, "Bob Smith", "6000-0B0B0B0B")
    assert.is_nil(award.undone)
    assert.same({}, WowUtilsDB.localData.reserves.pendingUndos)
    ns.reserves.OnGuildAwardUndo({ id = heardId, undone = NOW + 60 }, "Rowzy Forsen", "6000-0B0B0B0B")
    assert.equals(NOW + 60, award.undone)
    -- final: a later undo doesn't move its time
    ns.reserves.OnGuildAwardUndo({ id = heardId, undone = NOW + 90 }, "Rowzy Forsen", "6000-0B0B0B0B")
    assert.equals(NOW + 60, award.undone)
  end)

  it("never applies a guildmate's undo to one of our own awards", function()
    local ns = hostInRaid()
    ns.reserves.rolls.AwardFree("Rowzy Forsen", headLink)
    local id = "Player-6000-0A1B2C3D:1765313000:18423:1"
    ns.reserves.OnGuildAwardUndo({ id = id, undone = NOW + 60 }, "Me Self", "6000-0A1B2C3D")
    assert.is_nil(WowUtilsDB.localData.awards[id].undone)
  end)

  it("ignores undos that don't read as one", function()
    local ns = newAddon()
    ns.reserves.OnGuildAward(heardAward(), "Rowzy Forsen", "6000-0B0B0B0B")
    for _, bad in ipairs({
      { id = heardId, undone = 0 },
      { id = heardId, undone = "1765313060" },
      { id = heardId, undone = NOW - 1 }, -- before the award was given
      { id = heardId, undone = NOW + 2 * 3600 }, -- too far ahead of our clock
      { id = "Player-6000-0B0B0B0B:nope", undone = NOW + 60 },
    }) do
      ns.reserves.OnGuildAwardUndo(bad, "Rowzy Forsen", "6000-0B0B0B0B")
    end
    assert.is_nil(WowUtilsDB.localData.awards[heardId].undone)
    assert.same({}, WowUtilsDB.localData.reserves.pendingUndos)
  end)

  it("keeps an undo heard before its award, and the award lands undone", function()
    local ns = newAddon()
    ns.reserves.OnGuildAwardUndo({ id = heardId, undone = NOW + 60 }, "Rowzy Forsen", "6000-0B0B0B0B")
    assert.is_nil(WowUtilsDB.localData.awards[heardId])
    ns.reserves.OnGuildAward(heardAward(), "Rowzy Forsen", "6000-0B0B0B0B")
    assert.equals(NOW + 60, WowUtilsDB.localData.awards[heardId].undone)
    assert.same({}, WowUtilsDB.localData.reserves.pendingUndos)
  end)

  it("keeps a bounded number of early undos, the one for the oldest award makes room", function()
    local ns = newAddon()
    ns.reservesFormat.maxPendingUndos = 2
    local function id(at) return string.format("Player-6000-0B0B0B0B:%d:17078:1", at) end
    for _, at in ipairs({ NOW - 60, NOW - 120, NOW - 30, NOW - 600 }) do
      ns.reserves.OnGuildAwardUndo({ id = id(at), undone = NOW }, "Rowzy Forsen", "6000-0B0B0B0B")
    end
    assert.same({ [id(NOW - 60)] = NOW, [id(NOW - 30)] = NOW }, WowUtilsDB.localData.reserves.pendingUndos)
  end)

  it("reads undone as a positive whole server time, anything else as absent", function()
    local F = newAddon().reservesFormat
    local function undoneOf(value)
      local raw = heardAward()
      raw.undone = value
      return assert(F.ParseAward(raw)).undone
    end
    assert.equals(NOW + 60, undoneOf(NOW + 60))
    for _, bad in ipairs({ 0, -5, 1.5, "1765313060", true }) do
      assert.is_nil(undoneOf(bad))
    end
  end)
end)

describe("presence", function()
  it("keeps the union of everyone seen, with the first and last time", function()
    local ns = newAddon()
    local presence = {}
    ns.reservesFormat.AddPresence(presence, "K7Q2MX", { "Me Self", "Tamsin Vale" }, NOW)
    ns.reservesFormat.AddPresence(presence, "K7Q2MX", { "Tamsin-Vale", "Rowzy Forsen" }, NOW + 600)
    assert.same({ K7Q2MX = { members = { "Me Self", "Tamsin Vale", "Rowzy Forsen" }, first = NOW, last = NOW + 600 } }, presence)
  end)

  it("is recorded by the host at a roll and an award, under the active list", function()
    local ns = hostInRaid()
    ns.reserves.rolls.StartRoll(drapeLink, 20)
    WowStub.units.raid6 = { "Late", "Joiner" }
    WowStub.now = NOW + 300
    ns.reserves.rolls.AwardFree("Late Joiner", headLink)
    local record = WowUtilsDB.localData.presence.K7Q2MX
    assert.equals(6, #record.members)
    assert.equals("Late Joiner", record.members[6])
    assert.same({ NOW, NOW + 300 }, { record.first, record.last })
  end)

  it("is pruned with the awards after 30 days", function()
    local ns = newAddon()
    local presence = { OLD = { members = {}, first = 0, last = NOW - 31 * 86400 }, NEW = { members = {}, first = NOW, last = NOW } }
    assert.equals(1, ns.reservesFormat.PrunePresence(presence, NOW))
    assert.is_nil(presence.OLD)
    assert.is_table(presence.NEW)
  end)
end)

describe("WUR1 results string", function()
  local thunderfury = "|cffff8000|Hitem:19019::::::::60:::::|h[Thunderfury]|h|r"

  local function expected(ns)
    local raw = assert(C_EncodingUtil.DeserializeJSON(WowStub.readFile("spec/fixtures/reserves-results.json")))
    local awards = {}
    for _, a in ipairs(raw.awards) do table.insert(awards, (assert(ns.reservesFormat.ParseAward(a)))) end
    return { v = 1, listCode = raw.listCode, awards = awards, present = raw.present }
  end

  local function award(ns, fields)
    local a = assert(ns.reservesFormat.ParseAward(fields))
    WowUtilsDB.localData.awards[a.id] = a
    return a
  end

  it("reads the string node's zlib wrote for the fixture", function()
    local ns = newAddon()
    assert.same(expected(ns), (ns.reservesFormat.DecodeResultsString(WowStub.readFile("spec/fixtures/reserves-results.wur1.txt"))))
  end)

  it("writes only our own awards of the active list with its presence, and reads them back the same", function()
    local ns = hostInRaid()
    local want = expected(ns)
    for _, a in ipairs(want.awards) do WowUtilsDB.localData.awards[a.id] = a end
    award(ns, { id = "Player-6000-0A1B2C3D:1765313100:19019:1", listCode = "OTHER", itemId = 19019,
      itemLink = thunderfury, winner = "Bob Smith", rollType = "MS", roll = 3, at = 1765313100 })
    -- another loot master's award on the same list, even one not marked as heard, stays out
    award(ns, { id = "Player-6000-0C0C0C0C:1765313100:19019:1", listCode = "K7Q2MX", itemId = 19019,
      itemLink = thunderfury, winner = "Bob Smith", rollType = "MS", roll = 3, at = 1765313100 })
    local heard = assert(ns.reservesFormat.ParseAward({ id = "Player-6000-0B0B0B0B:1765313100:19019:1", listCode = "K7Q2MX", itemId = 19019,
      itemLink = thunderfury, winner = "Bob Smith", rollType = "MS", roll = 3, at = 1765313100 }))
    assert.is_true(ns.reservesFormat.StoreHeardAward(WowUtilsDB.localData.awards, heard, "rowzy-forsen", NOW))
    WowUtilsDB.localData.presence.K7Q2MX = { members = want.present, first = NOW, last = NOW }
    ns.reserves.SlashCommand("results")
    assert.equals("WUR1:", ns.shownDetail.body:sub(1, 5))
    assert.matches("K7Q2MX, 2 awards", ns.shownDetail.title, 1, true)
    assert.same(want, (ns.reservesFormat.DecodeResultsString(ns.shownDetail.body)))
  end)

  it("writes our awards without a list from the last 12 hours with 'none', even while a list is active", function()
    local ns = hostInRaid()
    local recent = award(ns, { id = "Player-6000-0A1B2C3D:1765312000:19019:1", itemId = 19019,
      itemLink = thunderfury, winner = "Bob Smith", rollType = "FREE", at = NOW - 1000 })
    award(ns, { id = "Player-6000-0A1B2C3D:1765263000:19019:1", itemId = 19019, -- 13 hours old
      itemLink = thunderfury, winner = "Bob Smith", rollType = "FREE", at = NOW - 50000 })
    local heard = assert(ns.reservesFormat.ParseAward({ id = "Player-6000-0B0B0B0B:1765312000:19019:1", itemId = 19019,
      itemLink = thunderfury, winner = "Bob Smith", rollType = "FREE", at = NOW - 1000 }))
    ns.reservesFormat.StoreHeardAward(WowUtilsDB.localData.awards, heard, "rowzy-forsen", NOW)
    ns.reserves.SlashCommand("results none")
    assert.matches("without a list, 1 award", ns.shownDetail.title, 1, true)
    local results = ns.reservesFormat.DecodeResultsString(ns.shownDetail.body)
    assert.is_nil(results.listCode)
    assert.same({ recent }, results.awards)
  end)

  it("carries awards taken back with their undone time, and counts them apart", function()
    local ns = hostInRaid()
    ns.reserves.rolls.AwardFree("Rowzy Forsen", headLink)
    ns.reserves.rolls.AwardFree("Bob Smith", drapeLink)
    WowStub.now = NOW + 60
    ns.reserves.rolls.UndoAward("Player-6000-0A1B2C3D:1765313000:18423:1")
    ns.reserves.SlashCommand("results")
    assert.matches("K7Q2MX, 1 award, 1 taken back", ns.shownDetail.title, 1, true)
    local results = assert(ns.reservesFormat.DecodeResultsString(ns.shownDetail.body))
    local undone = {}
    for _, a in ipairs(results.awards) do undone[a.winner] = a.undone or false end
    assert.same({ ["Rowzy Forsen"] = NOW + 60, ["Bob Smith"] = false }, undone)
    local raw = C_EncodingUtil.DeserializeJSON(C_EncodingUtil.DecompressString(C_EncodingUtil.DecodeBase64(ns.shownDetail.body:sub(6)), Enum.CompressionMethod.Zlib))
    local wired = {}
    for _, a in ipairs(raw.awards) do wired[a.winner] = a.undone or false end
    assert.same({ ["Rowzy Forsen"] = NOW + 60, ["Bob Smith"] = false }, wired)
  end)

  it("says no list is active instead of an empty string, and still writes awards made without one", function()
    local ns = newAddon()
    ns.reserves.SlashCommand("results")
    assert.is_nil(ns.shownDetail)
    assert.same({ "No list is active. Pick one in the Reserves tab, or paste one from the site." }, WowStub.printed)
    local recent = award(ns, { id = "Player-6000-0A1B2C3D:1765312000:19019:1", itemId = 19019,
      itemLink = thunderfury, winner = "Bob Smith", rollType = "FREE", at = NOW - 1000 })
    ns.reserves.SlashCommand("results")
    assert.matches("without a list, 1 award", ns.shownDetail.title, 1, true)
    assert.same({ recent }, ns.reservesFormat.DecodeResultsString(ns.shownDetail.body).awards)
  end)

  it("says so when the typed code isn't one, instead of using the active list", function()
    local ns = hostInRaid()
    ns.reserves.SlashCommand("results BAD|CODE")
    assert.is_nil(ns.shownDetail)
    assert.same({ "'BAD|CODE' isn't a list code." }, WowStub.printed)
  end)

  it("refuses a newer version whole and says to update", function()
    local ns = newAddon()
    local F = ns.reservesFormat
    local body = WowStub.readFile("spec/fixtures/reserves-results.wur1.txt"):sub(6)
    local results, err = F.DecodeResultsString("WUR2:" .. body)
    assert.is_nil(results)
    assert.matches("Update the WowUtils addon", err, 1, true)
    local inner = F.EncodeResultsString({ v = 2, listCode = "K7Q2MX", awards = {} })
    results, err = F.DecodeResultsString(inner)
    assert.is_nil(results)
    assert.matches("Update the WowUtils addon", err, 1, true)
  end)
end)

local reserveEvents = { "CHAT_MSG_WHISPER", "GROUP_ROSTER_UPDATE", "PARTY_LOOT_METHOD_CHANGED", "LOOT_CLOSED", "LOOT_SLOT_CLEARED", "CHAT_MSG_SYSTEM" }

describe("events.lua on Forever", function()
  it("registers the soft reserve events, the roll lines only while a roll counts", function()
    local ns = newAddon({ realEvents = true })
    for _, event in ipairs(reserveEvents) do
      assert.equals(event ~= "CHAT_MSG_SYSTEM" or nil, ns.registered[event], event)
    end
  end)

  it("forwards each soft reserve event to its handler", function()
    local ns = newAddon({ realEvents = true })
    local handlers = {
      CHAT_MSG_WHISPER = ns.reserves,
      GROUP_ROSTER_UPDATE = ns.reserves,
      PARTY_LOOT_METHOD_CHANGED = ns.reserves,
      LOOT_CLOSED = ns.reserves,
      LOOT_SLOT_CLEARED = ns.reserves.rolls,
      CHAT_MSG_SYSTEM = ns.reserves.rolls,
    }
    local got = {}
    for event, module in pairs(handlers) do
      module[event] = function(...) got[event] = { ... } end
    end
    for _, event in ipairs(reserveEvents) do
      fire(ns, event, "first " .. event, 2)
      assert.same({ "first " .. event, 2 }, got[event], event)
    end
  end)

  it("listens to roll lines from a roll's start to its close", function()
    local ns = hostInRaid({ realEvents = true })
    assert.is_nil(ns.registered.CHAT_MSG_SYSTEM)
    assert.is_true(ns.reserves.rolls.StartRoll(drapeLink))
    assert.is_true(ns.registered.CHAT_MSG_SYSTEM)
    fire(ns, "CHAT_MSG_SYSTEM", "Rowzy Forsen rolls 87 (1-100)")
    assert.same({ "Rowzy Forsen MS 87+0" }, order(ns))
    closeRoll(ns)
    assert.is_nil(ns.registered.CHAT_MSG_SYSTEM)
  end)
end)

describe("retail", function()
  it("never loads the soft reserve files", function()
    local toc = WowStub.readFile("wowutils.toc")
    for _, file in ipairs({ "reservesFormat.lua", "reserves.lua", "reservesRolls.lua" }) do
      assert.matches("\n" .. file:gsub("%.", "%%.") .. " %[ExcludeLoadGameType standard%]", toc)
    end
  end)

  it("registers none of their events, and its loading screens find no reserves", function()
    WowStub.reset()
    _G.WOW_PROJECT_ID = _G.WOW_PROJECT_MAINLINE
    _G.WowUtilsDB = { options = { warboundOptions = { enabled = false } } }
    local ns = WowStub.load(WowStub.newNs(), { "enums.lua", "helpers.lua" })
    WowStub.load(ns, { "mapping.lua", "events.lua" })
    assert.is_nil(ns.reserves)
    ns.events.PLAYER_ENTERING_WORLD(false, true)
    local registered = ns.events.eventFrame.events
    assert.is_true(registered.CURRENCY_DISPLAY_UPDATE) -- events.lua ran
    for _, event in ipairs(reserveEvents) do
      assert.is_nil(registered[event], event)
      assert.is_nil(ns.events[event], event)
    end
  end)
end)
