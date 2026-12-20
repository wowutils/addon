---@class wowutilsPrivate
---@field reserves wowutils_reserves?

---@type string, wowutilsPrivate
local addon_name, ns = ...

if not ns.reserves then return end

local sformat, tinsert, tconcat = string.format, table.insert, table.concat
local GetServerTime = GetServerTime

---@class wowutils_reservesTrade
ns.reserves.trade = {}
local private = {}

ns.reserves.trade.warnBefore = 20 * 60 -- a copy this close to its trade time running out gets one warning
local tickSeconds = 30
local bags = { Enum.BagIndex.Backpack, Enum.BagIndex.Bag_1, Enum.BagIndex.Bag_2, Enum.BagIndex.Bag_3, Enum.BagIndex.Bag_4 }
---@type wowutils_owedItem[]
local owed = {}
local warned = {} -- guid -> true, one warning per copy
local ticker
local tradeTimePattern
-- what is still to go in the open trade window, one item per slot the client confirms
---@type {partner:string, items:wowutils_owedItem[], placed:string[], slot:number}?
local placing

function ns.reserves.trade.GetOwed() return owed end

function private.handOver()
  return WowUtilsDB.localData.reserves.handOver
end

function private.refresh()
  if ns.gui and ns.gui.OnReservesChanged then ns.gui:OnReservesChanged() end
end

-- an award no master loot give carried, the host hands it over by trade
function ns.reserves.trade.AddHandOver(awardId)
  private.handOver()[awardId] = {}
  ns.reserves.trade.Scan()
end

function private.readTradeTime(bag, slot)
  local data = C_TooltipInfo.GetBagItem(bag, slot)
  if not (data and data.lines) then return nil end
  tradeTimePattern = tradeTimePattern or ns.reservesFormat.TradeTimePattern(BIND_TRADE_TIME_REMAINING)
  for _, line in ipairs(data.lines) do
    local text = line.leftText
    if text and not issecretvalue(text) then
      local time = text:match(tradeTimePattern)
      if time then return time end
    end
  end
  return nil
end

-- only items a hand over waits for get their tooltip read
---@return wowutils_bagItem[]
function private.bagItems(wanted)
  local items = {}
  for _, bag in ipairs(bags) do
    for slot = 1, C_Container.GetContainerNumSlots(bag) do
      local info = C_Container.GetContainerItemInfo(bag, slot)
      if info and info.itemID then
        local guid = C_Item.GetItemGUID(ItemLocation:CreateFromBagAndSlot(bag, slot))
        if guid then
          tinsert(items, {
            guid = guid, itemId = info.itemID, bag = bag, slot = slot,
            timeText = wanted[info.itemID] and private.readTradeTime(bag, slot) or nil,
          })
        end
      end
    end
  end
  return items
end

function ns.reserves.trade.Scan()
  local handOver, awards, now = private.handOver(), WowUtilsDB.localData.awards, GetServerTime()
  local wanted, any = {}, false
  for _, award in pairs(ns.reservesFormat.OpenHandOvers(handOver, awards, ns.me.name, now)) do
    wanted[award.itemId] = true
    any = true
  end
  if not any then
    private.setOwed({})
    return
  end
  -- bags that haven't loaded read empty, every tied copy would look handed over
  if C_Container.GetContainerNumSlots(Enum.BagIndex.Backpack) == 0 then return end
  local list, handed = ns.reservesFormat.OwedItems(handOver, awards, private.bagItems(wanted), ns.me.name, now)
  for _, id in ipairs(handed) do
    handOver[id].handed = now
    ns.reserves.Log("award %s left our bags, handed over", id)
  end
  private.setOwed(list)
end

function private.setOwed(list)
  owed = list
  for _, item in ipairs(owed) do
    if item.secondsLeft and item.secondsLeft <= ns.reserves.trade.warnBefore and not warned[item.guid] then
      warned[item.guid] = true
      ns.notifications.AddMessage(sformat("Trade %s to %s soon, %s left.", item.itemLink, item.winner, item.timeText))
    end
  end
  -- the times left only change on the clock, so they are read again while something is owed
  if #owed > 0 and not ticker then
    ticker = C_Timer.NewTicker(tickSeconds, ns.reserves.trade.Scan)
  elseif #owed == 0 and ticker then
    ticker:Cancel()
    ticker = nil
  end
  private.refresh()
end

function ns.reserves.trade.BAG_UPDATE_DELAYED()
  ns.reserves.trade.Scan()
end

-- never accepts the trade, the host checks it and presses Trade
function ns.reserves.trade.TRADE_SHOW()
  placing = nil
  ns.reserves.trade.Scan()
  if not WowUtilsDB.options.reserves.autoTrade then return end
  local partner = ns.helpers.Forever_GetFullName("NPC")
  if not partner then
    ns.reserves.LogOnce("trade:noPartner", "a trade opened, the partner's name couldn't be read")
    return
  end
  local items = ns.reservesFormat.TradeItemsFor(owed, partner, ns.reserves.RosterNames())
  if #items == 0 then return end
  -- something the player is already holding stays theirs to place
  if CursorHasItem() then
    ns.reserves.Log("not placing awards for '%s', the cursor holds an item", partner)
    return
  end
  ns.reserves.LogOnce("trade:placing", "placing awards in a trade window")
  placing = { partner = partner, items = items, placed = {}, slot = 0 }
  private.placeNext()
end

function private.placeNext()
  if not placing then return end
  local item = table.remove(placing.items, 1)
  repeat
    placing.slot = placing.slot + 1
  until placing.slot > ns.reservesFormat.maxTradeItems or not GetTradePlayerItemLink(placing.slot)
  if not item or placing.slot > ns.reservesFormat.maxTradeItems then
    private.donePlacing()
    return
  end
  C_Container.PickupContainerItem(item.bag, item.slot)
  if not CursorHasItem() then
    ns.reserves.Log("couldn't pick up %s from bag %d slot %d", item.itemLink, item.bag, item.slot)
    private.donePlacing()
    return
  end
  ClickTradeButton(placing.slot)
  if CursorHasItem() then
    ClearCursor()
    ns.reserves.Log("trade slot %d didn't take %s", placing.slot, item.itemLink)
    private.donePlacing()
    return
  end
  tinsert(placing.placed, item.itemLink)
end

-- a window that closed while placing says nothing, the trade is over either way
function private.donePlacing(closed)
  if placing and #placing.placed > 0 then
    if not closed then
      ns.notifications.AddMessage(sformat("%s ready to trade to %s, check it and press Trade.", tconcat(placing.placed, ", "), placing.partner))
    end
    ns.reserves.Log("placed %d award(s) in the trade with '%s'", #placing.placed, placing.partner)
  end
  placing = nil
end

-- the next item waits for the client to show the last one in its slot
function ns.reserves.trade.TRADE_PLAYER_ITEM_CHANGED()
  private.placeNext()
end

function ns.reserves.trade.TRADE_CLOSED()
  private.donePlacing(true)
end
