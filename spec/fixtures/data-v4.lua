-- wowutils_data envelope v4, as the bridge writes it: an optional reserves block per group
return {
  schemaVersion = 4,
  rev = 11,
  writtenAt = 1765200000,
  groups = {
    {
      schemaVersion = 4,
      groupId = "group-1",
      characters = {},
      syncList = {
        listId = "list-1",
        listVersion = 1765190000,
        characters = {
          { id = 1, name = "Tamsin", surname = "Vale", region = "eu" },
        },
      },
      reserves = {
        lists = {
          {
            code = "K7Q2MX",
            raidSlug = "onyxias-lair",
            startsAt = 1765310400,
            perCharacter = 1,
            entries = {
              { name = "Tamsin Vale", class = "WARRIOR", items = { { itemId = 17078, bonus = 20 } } },
            },
            hard = {},
          },
        },
      },
    },
    {
      schemaVersion = 4,
      groupId = "group-2",
      characters = {},
    },
  },
}
