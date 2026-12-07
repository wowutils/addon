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
  it("are back-filled on Forever as one subtree", function()
    loadDatabase(false)
    assert.same({ lists = {}, awards = {}, presence = {}, log = {} }, WowUtilsDB.localData.reserves)
  end)

  it("never exist on retail", function()
    loadDatabase(true)
    assert.is_nil(WowUtilsDB.localData.reserves)
  end)

  it("move a test build's top level awards, presence and log into the subtree", function()
    local award = { id = "Player-6000-0A1B2C3D:1765313000:17078:1", at = NOW - DAY }
    local presence = { members = { "Tamsin Vale" }, first = NOW - DAY, last = NOW - DAY }
    loadDatabase(false)
    local db = WowUtilsDB
    db.localData.reserves = { lists = { K7Q2MX = { code = "K7Q2MX" } } }
    db.localData.awards = { [award.id] = award }
    db.localData.presence = { K7Q2MX = presence }
    db.localData.softresLog = { "an old line" }
    loadDatabase(false, db)
    local localData = WowUtilsDB.localData
    assert.same({ K7Q2MX = { code = "K7Q2MX" } }, localData.reserves.lists)
    assert.equals(award, localData.reserves.awards[award.id])
    assert.equals(presence, localData.reserves.presence.K7Q2MX)
    assert.same({ "an old line" }, localData.reserves.log)
    assert.is_nil(localData.awards)
    assert.is_nil(localData.presence)
    assert.is_nil(localData.softresLog)
  end)

  it("drop presence older than 30 days on load, with the awards", function()
    loadDatabase(false)
    local db = WowUtilsDB
    db.localData.reserves.presence = {
      OLD = { members = { "Tamsin Vale" }, first = NOW - 40 * DAY, last = NOW - 31 * DAY },
      NEW = { members = { "Tamsin Vale" }, first = NOW - DAY, last = NOW - DAY },
    }
    loadDatabase(false, db)
    assert.is_nil(WowUtilsDB.localData.reserves.presence.OLD)
    assert.is_table(WowUtilsDB.localData.reserves.presence.NEW)
  end)
end)
