local ADDON_NAME, ns = ...
local Bags = ns.Bags or {}; ns.Bags = Bags
local Storage = ns.Storage

local Details = {}
Bags.Details = Details

-- A live search and a categories repaint ask about the same items over and over. The result is shared: read it, don't change it.
local function NewCache() return setmetatable({}, { __mode = "k" }) end
local built = NewCache()

function Details.Invalidate()
    if next(built) ~= nil then built = NewCache() end
end

function Details.Build(entry)
    if not entry then return nil end
    -- The record belongs to this item and link. A new one means the client has learned something, such as the level of this copy.
    local extended = Storage.ItemInfo.GetExtended(entry.itemID, entry.link)
    local known = built[entry]
    if known and known.extended == extended
        and known.count == entry.count and known.quality == entry.quality and known.isBound == entry.isBound then
        return known
    end
    local derived = Storage.ItemInfo.GetDerived(entry.itemID)
    local details = {
        extended     = extended,
        itemID       = entry.itemID,
        link         = entry.link,
        count        = entry.count,
        quality      = entry.quality,
        isBound      = entry.isBound,
        classID      = derived and derived.classID      or nil,
        subClassID   = derived and derived.subClassID   or nil,
        equipLoc     = derived and derived.equipLoc     or nil,
        isEquippable = derived and derived.isEquippable or nil,
        name         = extended and extended.name       or nil,
        ilvl         = extended and extended.ilvl       or nil,
        expacID      = extended and extended.expacID    or nil,
        bindType     = extended and extended.bindType   or nil,
        isReagent    = extended and extended.isReagent  or nil,
    }
    -- The client is still loading an item it has no answer for, so that one is asked again.
    built[entry] = derived and extended and details or nil
    return details
end

if Storage and Storage.Bus then
    for _, event in ipairs({ "BagsChanged", "BankChanged", "WarbandChanged", "GuildChanged", "ItemInfoUpdated" }) do
        Storage.Bus.Subscribe(event, Details.Invalidate)
    end
end
