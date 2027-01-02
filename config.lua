---@class wowutilsPrivate
---@field config wowutils_config|wowutils_config_forever
---@field me wowutils_selfInfo
---@field region number
---@field logoFile string
---@field debugMode boolean
---@field hasDataAddon boolean

---@type string, wowutilsPrivate
local addon_name, ns = ...
ns.region = GetCurrentRegion()
ns.logoFile = [[Interface\AddOns\wowutils\media\logo.png]]
ns.debugMode = WowUtilsDB and WowUtilsDB.debug
---@diagnostic disable-next-line: undefined-global
ns.hasDataAddon = WowUtilsPublicDataAPI and true or false
if ns.IsRetail then
  ---@class wowutils_config
  ---@field lockoutsDisabled boolean? skips lockout scans and drops incoming lockout messages
  ns.config = {
    timestampOffset = 1767225600, -- 	01/01/26 00:00:00 UTC
    currentDBVersion = 4, -- 3: sim items are keyed itemId -> array of entries, so a sim can report the same item for more than one slot/source, 4: itemCache replaced by itemCache2 (short item strings)
    configVersion = 6, -- >= 5 - payloads are zlib wrapped
    -- newest wowutils_data envelope we read, one above the bridge's 4 so a bump for something else keeps reserves
    dataSchemaVersion = 5,
    droptimizerKeepTime = 14*24*60*60, -- 14 days. shared by the import and the cleanup sweep so the two can't fight over the same sims
    itemCacheSync = true,
    itemCacheMinIlvl = 292, -- items below this are left out of the item cache, equipped items are always cached
    itemCacheClasses = { -- bag and bank items of other classes are left out of the item cache
      [Enum.ItemClass.Weapon] = true,
      [Enum.ItemClass.Armor] = true,
    },
    guiIlvlFilter = 250, -- roster "Hide Low ilvl characters" cutoff, compared against the median watermark
    watermarks = {
      startingPoint = 250,
      multiplier = 50,
    },
    bagCacheMinQuality = Enum.ItemQuality.Epic,
    currencies = { -- Cached on login and CURRENCY_DISPLAY_UPDATE
      -- Crests
      [3443] = 1, -- Veteran
      [3444] = 2, -- Champion
      [3445] = 3, -- Hero
      [3446] = 4, -- Mythic

      -- Conversion
      [3465] = 5,

      -- Bonus rolls
      [3418] = 6, -- Nebulous Voidcore

      -- Earned sparks
      [3509] = 7, -- Tidal Spark Dust
    },
    items = { -- Cached on login and BAG_UPDATE_DELAYED
      craftingItems = 274476, -- Spark of Tides
    },
    quests = {
      --[93695] = {  -- for testing purposes, lw quest
        --isWeeklyQuest = true,
      --},
      --[95155] = {}, -- Nulleus ??, could actually be 95154
      [97913] = {}, -- Midnight S2 Nemesis, educated guess, could also be 96417 or 96416
      [97910] = {}, -- Cracked Keystone (Midnight S2)
      [96410] = {}, -- Seeking Knowledge Week 1 of 5: The Omnium Folio
      [96441] = {}, -- Seeking Knowledge Week 2 of 5: Ritualized Arcana
      [96442] = {}, -- Seeking Knowledge Week 3 of 5: Ley Line Assaults
      [96443] = {}, -- Seeking Knowledge Week 4 of 5: Magical Primessence
      [96444] = {}, -- Seeking Knowledge Week 5 of 5: Off-World Magic
      [99509] = {}, -- Seeking Knowledge: Archival Logic
      [99508] = {}, -- Seeking Knowledge: Memories and Tales
    },
    ---@type wowutils_config_lockouts
    lockouts = { -- raid lockouts packed into a single number, a set bit means the boss is still available. bit order follows these tables, so any change needs a configVersion bump and version specific handling for older masks (R handler, full syncs, stored data)
      difficulties = { -- 3 bits per boss, so 17 bosses max before going past 2^53
        ns.enums.difficultyId.RaidNormal,
        ns.enums.difficultyId.RaidHeroic,
        ns.enums.difficultyId.RaidMythic, -- swapped to RaidMythicFlex for encounters tagged with mythicFlex
      },
      raids = {
        { -- Tidebound Grotto
          instanceId = 2987,
          encounters = {
            { id = 3379, mythicFlex = true }, -- Nymrissa Wavecaller
          },
        },
        { -- The Venomous Abyss
          instanceId = 3004,
          encounters = {
            { id = 3470 }, -- Nek'zali The Soulcoiler
            { id = 3445 }, -- Entombed Sentinel
            { id = 3497 }, -- The Lost Explorers
            { id = 3455 }, -- Vashnik the Malignant
            { id = 3420 }, -- Sszorak
            { id = 3421 }, -- The Twin Fangs
            { id = 3429 }, -- The Coiled Altar
            { id = 3492 }, -- Ula'tek
          },
        },
        { -- The Unbinding of Kith'ix
          instanceId = 3095,
          encounters = {
            {id = 3513, mythicFlex = true} -- Kith'ix
          },
        },
      },
    },
  }
else -- addon is only loaded on retail and forever
  ---@class wowutils_config_forever
  ns.config = {
    timestampOffset = 1767225600, -- 	01/01/26 00:00:00 UTC
    currentDBVersion = 1,
    configVersion = 1,
    -- newest wowutils_data envelope we read, one above the bridge's 4 so a bump for something else keeps reserves
    dataSchemaVersion = 5,
    awardKeepTime = 30*24*60*60, -- soft reserve awards wait this long for the bridge or a results paste
    activeKeepTime = 12*60*60, -- a reserve list pick or a host broadcast stops counting after a raid night
    listKeepTime = 30*24*60*60, -- pasted and shared reserve lists, the data file keeps its own lists current
    rollChoiceGrace = 5, -- seconds a roll pick may arrive after the roll closed, addon messages queue
    reservesLogSize = 200, -- lines /wu sr log keeps
    tradeWarnBefore = 20*60, -- an award still in our bags this close to its trade time running out gets one warning
    tradeTickSeconds = 30, -- how often the trade times left are read while something is owed
    droptimizerKeepTime = 14*24*60*60, -- 14 days. shared by the import and the cleanup sweep so the two can't fight over the same sims
    itemCacheSync = true,
    itemCacheMinIlvl = 45, -- items below this are left out of the item cache, equipped items are always cached
    itemCacheClasses = { -- bag and bank items of other classes are left out of the item cache
      [Enum.ItemClass.Weapon] = true,
      [Enum.ItemClass.Armor] = true,
      [Enum.ItemClass.Questitem] = true, -- tier tokens
    },
    guiIlvlFilter = 1, -- doesnt actually do anything on Forever (at least for now)
    bagCacheMinQuality = Enum.ItemQuality.Uncommon,
    lockoutsDisabled = true,
    currencies = { -- Cached on login and CURRENCY_DISPLAY_UPDATE
    },
    items = { -- Cached on login and BAG_UPDATE_DELAYED
    },
    quests = {
      [6502] = {}, -- Onyxia quest for alliance
      [6602] = {}, -- Onyxia quest for horde
    },
    ---@type wowutils_config_lockouts
    lockouts = { -- raid lockouts packed into a single number, a set bit means the boss is still available. bit order follows these tables, so any change needs a configVersion bump and version specific handling for older masks (R handler, full syncs, stored data)
      difficulties = {},
      raids = {},
    },
  }
end

---@class wowutils_config_lockouts
---@field difficulties wowutils_enums_difficultyId[]
---@field raids wowutils_config_lockoutRaid[]

---@class wowutils_config_lockoutRaid
---@field instanceId number
---@field encounters wowutils_config_lockoutEncounter[]

---@class wowutils_config_lockoutEncounter
---@field id number dungeon encounter id (ENCOUNTER_END / C_RaidLocks), not the journal one
---@field mythicFlex boolean? the mythic bit is checked against RaidMythicFlex instead of RaidMythic

local guid = UnitGUID('player')

---@class wowUtils_guildInfo
---@field name string
---@field realm string
---@field fullSlug string
---@field dbSlug string

---@class wowutils_selfInfo
---@field guildInfo wowUtils_guildInfo?
---@field serverSlug string?
---@field regionId number
---@field realmId number
---@field droptimizerKey string
ns.me = {
  guid = guid,
  name = ns.IsRetail and UnitName('player') or ns.helpers.Forever_GetFullName(),
  ---@diagnostic disable-next-line: need-check-nil
  partialGuid = (guid:gsub("Player%-", "", 1)),
  regionId = GetCurrentRegion(),
  realmId = ns.IsForever and -1 or GetRealmID(),
  droptimizerKey = ns.IsForever and ns.helpers.Forever_GetSlug() or string.format("%s-%s", (UnitName('player'):lower()), GetRealmID()),
}