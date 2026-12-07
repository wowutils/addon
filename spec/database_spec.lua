-- database.lua's soft reserve part, loaded on a fresh install the way the client runs it: Forever
-- back-fills the soft reserve stores and prunes presence with the awards, retail never creates them.

local NOW = 1765313000
local DAY = 24 * 60 * 60

local function loadDatabase(retail, existing)
  WowStub.reset({ now = NOW })
  if retail then _G.WOW_PROJECT_ID = _G.WOW_PROJECT_MAINLINE end
  local ns = WowStub.load(WowStub.newNs(), { "enums.lua", "helpers.lua", "json.lua", "reservesFormat.lua" })
  ns.print = function() end
  ns.Debug = { print = function() end }
  ns.config.droptimizerKeepTime = 14 * DAY
  ns.me = { guid = "Player-6000-0A1B2C3D", name = "Me Self", droptimizerKey = "me-self", regionId = 3 }
  _G.C_DateAndTime = { GetWeeklyResetStartTime = function() return NOW - DAY end }
  _G.C_MythicPlus = { RequestMapInfo = function() end, GetCurrentSeason = function() return 1 end }
  _G.UnitClass = function() return "Warrior", "WARRIOR" end
  _G.WowUtilsDB = existing
  WowStub.load(ns, { "database.lua" })
  return ns
end

describe("soft reserve stores in the saved variables", function()
  it("are back-filled on Forever, awards and presence at the top of localData", function()
    loadDatabase(false)
    local localData = WowUtilsDB.localData
    assert.same({ lists = {}, log = {}, pendingUndos = {} }, localData.reserves)
    assert.same({}, localData.awards)
    assert.same({}, localData.presence)
  end)

  it("never exist on retail", function()
    loadDatabase(true)
    local localData = WowUtilsDB.localData
    assert.is_nil(localData.reserves)
    assert.is_nil(localData.awards)
    assert.is_nil(localData.presence)
    assert.is_nil(WowUtilsDB.options.plusOnes)
    assert.is_nil(WowUtilsDB.options.autoAssign)
  end)

  it("back-fill auto assign off with no rules, and keep the rules once set", function()
    loadDatabase(false)
    assert.same({ enabled = false, rules = {} }, WowUtilsDB.options.autoAssign)
    local db = WowUtilsDB
    db.options.autoAssign.rules[1] = { match = "quality", quality = 0, target = "self" }
    loadDatabase(false, db)
    assert.same({ { match = "quality", quality = 0, target = "self" } }, WowUtilsDB.options.autoAssign.rules)
  end)

  it("back-fill the host's +1 option off, and keep it once set", function()
    loadDatabase(false)
    assert.same({ orderMainSpec = false }, WowUtilsDB.options.plusOnes)
    local db = WowUtilsDB
    db.options.plusOnes.orderMainSpec = true
    loadDatabase(false, db)
    assert.is_true(WowUtilsDB.options.plusOnes.orderMainSpec)
  end)

  it("keep awards and presence where the desktop app reads them", function()
    local award = { id = "Player-6000-0A1B2C3D:1765313000:17078:1", at = NOW - DAY }
    local presence = { members = { "Tamsin Vale" }, first = NOW - DAY, last = NOW - DAY }
    loadDatabase(false)
    local db = WowUtilsDB
    db.localData.awards = { [award.id] = award }
    db.localData.presence = { K7Q2MX = presence }
    loadDatabase(false, db)
    local localData = WowUtilsDB.localData
    assert.equals(award, localData.awards[award.id])
    assert.equals(presence, localData.presence.K7Q2MX)
    assert.is_nil(localData.reserves.awards)
    assert.is_nil(localData.reserves.presence)
  end)

  it("move a test build's log into the subtree", function()
    loadDatabase(false)
    local db = WowUtilsDB
    db.localData.reserves = nil
    db.localData.softresLog = { "an old line" }
    loadDatabase(false, db)
    assert.same({ "an old line" }, WowUtilsDB.localData.reserves.log)
    assert.is_nil(WowUtilsDB.localData.softresLog)
  end)

  it("merge a test build's log into one that already exists, nothing lost", function()
    loadDatabase(false)
    local db = WowUtilsDB
    db.localData.reserves.log = { "new 1", "new 2" }
    db.localData.softresLog = { "old 1", "old 2" }
    loadDatabase(false, db)
    assert.same({ "new 1", "new 2", "old 1", "old 2" }, WowUtilsDB.localData.reserves.log)
    assert.is_nil(WowUtilsDB.localData.softresLog)
  end)

  it("keep the log's cap when merging, the newest lines stay", function()
    loadDatabase(false)
    local db = WowUtilsDB
    local size = 200
    for i = 1, size - 1 do db.localData.reserves.log[i] = "new " .. i end
    db.localData.softresLog = { "old 1", "old 2", "old 3" }
    loadDatabase(false, db)
    local log = WowUtilsDB.localData.reserves.log
    assert.equals(size, #log)
    assert.equals("new 3", log[1])
    assert.same({ "old 1", "old 2", "old 3" }, { log[size - 2], log[size - 1], log[size] })
  end)

  it("drop undos kept for awards older than 30 days on load", function()
    loadDatabase(false)
    local db = WowUtilsDB
    local old = string.format("Player-6000-0B0B0B0B:%d:17078:1", NOW - 31 * DAY)
    local new = string.format("Player-6000-0B0B0B0B:%d:17078:1", NOW - DAY)
    db.localData.reserves.pendingUndos = { [old] = NOW - 30 * DAY, [new] = NOW - DAY }
    loadDatabase(false, db)
    assert.same({ [new] = NOW - DAY }, WowUtilsDB.localData.reserves.pendingUndos)
  end)

  it("drop presence older than 30 days on load, with the awards", function()
    loadDatabase(false)
    local db = WowUtilsDB
    db.localData.presence = {
      OLD = { members = { "Tamsin Vale" }, first = NOW - 40 * DAY, last = NOW - 31 * DAY },
      NEW = { members = { "Tamsin Vale" }, first = NOW - DAY, last = NOW - DAY },
    }
    loadDatabase(false, db)
    assert.is_nil(WowUtilsDB.localData.presence.OLD)
    assert.is_table(WowUtilsDB.localData.presence.NEW)
  end)
end)
