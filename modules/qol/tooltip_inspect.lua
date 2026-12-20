local GetSpecialization = (C_SpecializationInfo and C_SpecializationInfo.GetSpecialization) or GetSpecialization
local GetSpecializationInfo = (C_SpecializationInfo and C_SpecializationInfo.GetSpecializationInfo) or GetSpecializationInfo
local ADDON_NAME, ns = ...
local Helpers = ns.Helpers

local TooltipInspect = {}

local GameTooltip = GameTooltip
local GetTime = GetTime
local InCombatLockdown = InCombatLockdown

local CACHE_TTL = 600
local CACHE_MAX_SIZE = 200
local REQUEST_DELAY = 0.05
local REQUEST_TIMEOUT = 1.5
local SUPPRESSED_GUID_TTL = 120

local cache = {}
local cacheSize = 0
local accessCounter = 0
local activeRequest = nil
local activeTimeout = nil
local queuedRequest = nil
local refreshCallbacks = {}
local inspectReadyCallbacks = {}
local suppressedGUIDs = {}

local function GetInspectFrame()
    return _G.InspectFrame
end

local function IsSafeGUID(guid)
    return Helpers.SafeValue(guid) ~= nil
end

local function IsUnitGUIDMatch(unit, expectedGUID)
    if not unit or not UnitExists(unit) or not IsSafeGUID(expectedGUID) then
        return false
    end

    local unitGUID = UnitGUID(unit)
    if not IsSafeGUID(unitGUID) then
        return false
    end

    return Helpers.SafeCompare(unitGUID, expectedGUID) == true
end

local COUNTED_SLOTS = {
    [INVSLOT_HEAD] = true,
    [INVSLOT_NECK] = true,
    [INVSLOT_SHOULDER] = true,
    [INVSLOT_BACK] = true,
    [INVSLOT_CHEST] = true,
    [INVSLOT_WAIST] = true,
    [INVSLOT_LEGS] = true,
    [INVSLOT_FEET] = true,
    [INVSLOT_WRIST] = true,
    [INVSLOT_HAND] = true,
    [INVSLOT_FINGER1] = true,
    [INVSLOT_FINGER2] = true,
    [INVSLOT_TRINKET1] = true,
    [INVSLOT_TRINKET2] = true,
    [INVSLOT_MAINHAND] = true,
    [INVSLOT_OFFHAND] = true,
}

local function TouchCacheEntry(entry)
    accessCounter = accessCounter + 1
    entry.lastAccess = accessCounter
end

local function MarkGUIDSuppressed(guid)
    if not guid then return end
    suppressedGUIDs[guid] = GetTime()
end

local function IsGUIDSuppressed(guid)
    if not guid then return false end
    local suppressedAt = suppressedGUIDs[guid]
    if not suppressedAt then return false end
    if (GetTime() - suppressedAt) > SUPPRESSED_GUID_TTL then
        suppressedGUIDs[guid] = nil
        return false
    end
    return true
end

local function RemoveCacheEntry(guid)
    if cache[guid] then
        cache[guid] = nil
        cacheSize = math.max(0, cacheSize - 1)
    end
end

local function PruneCache()
    if cacheSize <= CACHE_MAX_SIZE then return end

    local oldestGUID, oldestAccess = nil, nil
    for guid, entry in pairs(cache) do
        local entryAccess = entry.lastAccess or 0
        if not oldestAccess or entryAccess < oldestAccess then
            oldestGUID = guid
            oldestAccess = entryAccess
        end
    end

    if oldestGUID then
        RemoveCacheEntry(oldestGUID)
    end
end

local function GetCacheEntry(guid, includeSpecOnly)
    if not guid then return nil end

    local entry = cache[guid]
    if not entry then return nil end

    if (GetTime() - (entry.timestamp or 0)) > CACHE_TTL then
        RemoveCacheEntry(guid)
        return nil
    end

    if not entry.itemLevel and not includeSpecOnly then return nil end
    TouchCacheEntry(entry)
    return entry
end

local function StoreCacheEntry(guid, data)
    if not guid or type(data) ~= "table" then return end
    if Helpers.IsSecretValue(data.itemLevel) then
        return
    end

    local itemLevel = tonumber(data.itemLevel)
    if (not itemLevel or itemLevel <= 0) and not data.specID then return end

    local entry = GetCacheEntry(guid, true)
    if not entry then
        entry = {}
        cache[guid] = entry
        cacheSize = cacheSize + 1
    end

    if itemLevel then
        entry.itemLevel = itemLevel
        entry.className = data.className
        entry.classToken = data.classToken
        suppressedGUIDs[guid] = nil
    end
    -- A partial response can refresh gear without a readable specialization.
    -- A real spec change evicts this entry before another hover.
    if data.specID then
        entry.specID = data.specID
        entry.specName = data.specName
    end
    if not entry.timestamp or (itemLevel and data.specID) then entry.timestamp = GetTime() end
    TouchCacheEntry(entry)
    PruneCache()
    return entry
end

local function ResolveTooltipUnit(tooltip)
    if not tooltip or (tooltip.IsForbidden and tooltip:IsForbidden()) then return nil end

    local ok, _, unit = pcall(tooltip.GetUnit, tooltip)
    if not ok or not unit then return nil end

    if Helpers.IsSecretValue(unit) then
        unit = UnitExists("mouseover") and "mouseover" or nil
    end

    return unit
end

local function ResolveLiveUnit(guid, preferredUnit)
    if not IsSafeGUID(guid) then
        return nil
    end

    if preferredUnit and IsUnitGUIDMatch(preferredUnit, guid) then
        return preferredUnit
    end

    if IsUnitGUIDMatch("player", guid) then
        return "player"
    end

    for i = 1, 4 do
        local unit = "party" .. i
        if IsUnitGUIDMatch(unit, guid) then
            return unit
        end
    end

    for i = 1, 40 do
        local unit = "raid" .. i
        if IsUnitGUIDMatch(unit, guid) then
            return unit
        end
    end

    local tooltipUnit = ResolveTooltipUnit(GameTooltip)
    if tooltipUnit and IsUnitGUIDMatch(tooltipUnit, guid) then
        return tooltipUnit
    end

    local inspectFrame = GetInspectFrame()
    local inspectUnit = inspectFrame and inspectFrame.unit
    if inspectUnit and IsUnitGUIDMatch(inspectUnit, guid) then
        return inspectUnit
    end

    if IsUnitGUIDMatch("mouseover", guid) then
        return "mouseover"
    end

    if IsUnitGUIDMatch("target", guid) then
        return "target"
    end

    if IsUnitGUIDMatch("focus", guid) then
        return "focus"
    end

    return nil
end

local function IsMainHand2H(unit)
    local itemLink = GetInventoryItemLink(unit, INVSLOT_MAINHAND)
    if not itemLink then return false end

    local ok, _, _, _, _, _, _, _, _, equipSlot = pcall(C_Item.GetItemInfo, itemLink)
    if not ok then return false end
    return equipSlot == "INVTYPE_2HWEAPON"
end

local function CalculateFallbackItemLevel(unit)
    local shared = ns.QUI and ns.QUI.CharacterShared
    local getSlotItemLevel = shared and shared.GetSlotItemLevel
    if not getSlotItemLevel then return nil end

    local totalItemLevel = 0
    local slotCount = 0
    local is2H = IsMainHand2H(unit)
    local sawSecretValue = false

    for slotId in pairs(COUNTED_SLOTS) do
        if slotId == INVSLOT_OFFHAND and is2H then
            local mainHandLevel = getSlotItemLevel(unit, INVSLOT_MAINHAND)
            if Helpers.IsSecretValue(mainHandLevel) then
                sawSecretValue = true
            else
                local mainHandItemLevel = tonumber(mainHandLevel)
                if mainHandItemLevel and mainHandItemLevel > 0 then
                    totalItemLevel = totalItemLevel + mainHandItemLevel
                    slotCount = slotCount + 1
                end
            end
        else
            local itemLevel = getSlotItemLevel(unit, slotId)
            if Helpers.IsSecretValue(itemLevel) then
                sawSecretValue = true
            else
                local slotItemLevel = tonumber(itemLevel)
                if slotItemLevel and slotItemLevel > 0 then
                    totalItemLevel = totalItemLevel + slotItemLevel
                    slotCount = slotCount + 1
                end
            end
        end
    end

    if slotCount > 0 then
        return totalItemLevel / slotCount, false
    end

    return nil, sawSecretValue
end

local function ReadInspectedItemLevel(unit)
    if not unit or not UnitExists(unit) then return nil end

    if C_PaperDollInfo and C_PaperDollInfo.GetInspectItemLevel then
        local ok, itemLevel = pcall(function()
            return C_PaperDollInfo.GetInspectItemLevel(unit)
        end)
        if ok and itemLevel then
            if Helpers.IsSecretValue(itemLevel) then
                return nil, true -- @secret-policy: reject-secret-value
            end
            local inspectedItemLevel = tonumber(itemLevel)
            if inspectedItemLevel and inspectedItemLevel > 0 then
                return inspectedItemLevel, false
            end
        end
    end

    return CalculateFallbackItemLevel(unit)
end

local function GetClassData(unit)
    if not unit or not UnitExists(unit) then return nil, nil end

    local localizedClassName, classToken, classID = UnitClass(unit)
    -- @secret-policy: collapse-only — inspect panel shows nothing for secret units
    if issecretvalue and issecretvalue(classID) then classID = nil end
    -- @secret-policy: collapse-only — inspect panel shows nothing for secret units
    if issecretvalue and issecretvalue(localizedClassName) then localizedClassName = nil end
    -- @secret-policy: collapse-only — inspect panel shows nothing for secret units
    if issecretvalue and issecretvalue(classToken) then classToken = nil end
    if classID and C_CreatureInfo and C_CreatureInfo.GetClassInfo then
        local classInfo = C_CreatureInfo.GetClassInfo(classID)
        if classInfo and classInfo.className then
            localizedClassName = classInfo.className
        end
    end

    return localizedClassName or classToken, classToken
end

-- Only valid for the matched unit during INSPECT_READY. This never initiates
-- an inspection and is also usable when the item level is unavailable.
function TooltipInspect:ReadInspectedSpecID(unit, guid)
    local getSpec = C_SpecializationInfo and C_SpecializationInfo.GetInspectSpecialization or GetInspectSpecialization
    if not getSpec or InCombatLockdown() or Helpers.IsSecretValue(unit) or not unit then return end
    local ok, specID = pcall(getSpec, unit)
    if not ok then return end
    if issecretvalue and issecretvalue(specID) then return end -- @secret-policy: reject-secret-ids
    if type(specID) ~= "number" then return end
    if specID and specID > 0 then
        -- A subscriber may read a spec before gear is available. Retain
        -- that result without suppressing a later hover for the gear.
        if guid and IsSafeGUID(guid) then
            local specName
            if GetSpecializationInfoByID then specName = select(2, GetSpecializationInfoByID(specID)) end
            StoreCacheEntry(guid, { specID = specID, specName = specName })
        end
        return specID
    end
end

local function GetSpecData(unit, useInspectData)
    if not unit or not UnitExists(unit) then return nil end

    if useInspectData then
        local specID = TooltipInspect:ReadInspectedSpecID(unit)
        if specID and GetSpecializationInfoByID then
            local _, specName = GetSpecializationInfoByID(specID)
            return specID, specName
        end
        return specID
    end

    if Helpers.SafeValue(UnitIsUnit(unit, "player")) then
        local specIndex = GetSpecialization()
        if specIndex then
            local specID, specName = GetSpecializationInfo(specIndex)
            return Helpers.SafeValue(specID), specName
        end
    end

    return nil
end

local function BuildPlayerData(unit, itemLevel, useInspectData)
    if Helpers.IsSecretValue(itemLevel) then return nil end -- @secret-policy: reject-secret-value

    itemLevel = tonumber(itemLevel)
    if not itemLevel or itemLevel <= 0 then return nil end

    local className, classToken = GetClassData(unit)
    local specID, specName = GetSpecData(unit, useInspectData)
    return {
        itemLevel = itemLevel,
        specID = specID,
        specName = specName,
        className = className,
        classToken = classToken,
    }
end

local function ClearActiveRequest()
    activeRequest = nil

    if activeTimeout and activeTimeout.Cancel then
        activeTimeout:Cancel()
    end
    activeTimeout = nil
end

local ProcessQueuedRequest

local function FinalizeRequest(matchingGUID)
    if activeRequest and IsSafeGUID(activeRequest.guid) and IsSafeGUID(matchingGUID) and Helpers.SafeCompare(activeRequest.guid, matchingGUID) == true then
        local inspectFrame = GetInspectFrame()
        if not (inspectFrame and inspectFrame:IsShown()) then
            if type(ClearInspectPlayer) == "function" then
                ns.SafeCall("best-effort-style", ClearInspectPlayer)
            end
        end
        ClearActiveRequest()
        ProcessQueuedRequest()
    end
end

local function AbandonForUserInspect()
    ClearActiveRequest()
    queuedRequest = nil
end

local function InstallInspectFrameOnShowGuard()
    if not InspectFrame or InspectFrame.__qui_tooltip_inspect_hook then return end
    InspectFrame.__qui_tooltip_inspect_hook = true
    InspectFrame:HookScript("OnShow", AbandonForUserInspect)
end

do
    local ev = CreateFrame("Frame")
    ev:RegisterEvent("ADDON_LOADED")
    ev:SetScript("OnEvent", function(_, _, addon)
        if addon == "Blizzard_InspectUI" then
            InstallInspectFrameOnShowGuard()
        end
    end)
    InstallInspectFrameOnShowGuard()
end

function TooltipInspect:RegisterRefreshCallback(callback)
    if type(callback) ~= "function" then return false end
    refreshCallbacks[#refreshCallbacks + 1] = callback
    return true
end

-- Passive consumers receive the matched GUID, unit, and optional player
-- record before inspection data is cleared. A spec can be read without gear.
function TooltipInspect:RegisterInspectReadyCallback(callback)
    if type(callback) ~= "function" then return false end
    inspectReadyCallbacks[#inspectReadyCallbacks + 1] = callback
    return true
end

-- A readable specialization can outlive a failed or restricted gear lookup.
function TooltipInspect:GetCachedSpecID(guid)
    if not IsSafeGUID(guid) then return nil end
    local entry = GetCacheEntry(guid, true)
    return entry and entry.specID
end

function TooltipInspect:GetCachedPlayerData(unit)
    if not unit or not UnitExists(unit) then return nil end

    local guid = UnitGUID(unit)
    if not IsSafeGUID(guid) then return nil end
    if IsGUIDSuppressed(guid) then return nil end

    if Helpers.SafeValue(UnitIsUnit(unit, "player")) then
        local _, equipped = GetAverageItemLevel()
        if Helpers.IsSecretValue(equipped) then
            equipped = nil
        else
            equipped = tonumber(equipped)
        end
        if equipped and equipped > 0 then
            local playerData = BuildPlayerData(unit, equipped, false)
            if playerData then
                StoreCacheEntry(guid, playerData)
                return playerData
            end
        end
    end

    return GetCacheEntry(guid)
end

function TooltipInspect:GetPlayerDataByGUID(guid)
    if not IsSafeGUID(guid) or IsGUIDSuppressed(guid) then return nil end

    local playerData = GetCacheEntry(guid)
    if playerData then return playerData end

    local unit = ResolveLiveUnit(guid)
    if not unit then return nil end

    playerData = self:GetCachedPlayerData(unit)
    if not playerData then
        self:QueueInspect(unit)
    end
    return playerData
end

local function SafeCanInspect(unit)
    local ok, canInspect = pcall(function()
        return CanInspect(unit)
    end)
    return ok and canInspect
end

function TooltipInspect:QueueInspect(unit)
    if not unit or not UnitExists(unit) or InCombatLockdown() then return false end
    if not UnitIsPlayer(unit) then return false end
    if Helpers.SafeValue(UnitIsUnit(unit, "player")) then return false end

    local guid = UnitGUID(unit)
    if not IsSafeGUID(guid) or GetCacheEntry(guid) then return false end
    if IsGUIDSuppressed(guid) then return false end

    local inspectFrame = GetInspectFrame()
    if inspectFrame and inspectFrame:IsShown() then
        return false
    end

    if activeRequest and Helpers.SafeCompare(activeRequest.guid, guid) == true then
        return false
    end

    if queuedRequest and Helpers.SafeCompare(queuedRequest.guid, guid) == true then
        return false
    end

    if not SafeCanInspect(unit) then
        return false
    end

    queuedRequest = {
        guid = guid,
        unit = unit,
    }

    ProcessQueuedRequest()
    return true
end

ProcessQueuedRequest = function()
    if activeRequest or not queuedRequest then return end

    local request = queuedRequest
    queuedRequest = nil

    C_Timer.After(REQUEST_DELAY, function()
        if activeRequest then
            queuedRequest = request
            return
        end

        local unit = request.unit
        local guid = request.guid
        if not unit or not IsSafeGUID(guid) then return end
        if not IsUnitGUIDMatch(unit, guid) then return end
        if InCombatLockdown() then return end

        local inspectFrame = GetInspectFrame()
        if inspectFrame and inspectFrame:IsShown() then return end

        if not SafeCanInspect(unit) then
            return
        end

        activeRequest = {
            guid = guid,
            unit = unit,
            startedAt = GetTime(),
        }

        NotifyInspect(unit)

        activeTimeout = C_Timer.NewTimer(REQUEST_TIMEOUT, function()
            FinalizeRequest(guid)
        end)
    end)
end

local eventFrame = CreateFrame("Frame")
eventFrame:RegisterEvent("INSPECT_READY")
eventFrame:RegisterEvent("PLAYER_SPECIALIZATION_CHANGED")
eventFrame:SetScript("OnEvent", function(_, event, arg1)
    if event == "PLAYER_SPECIALIZATION_CHANGED" then
        -- Allow the next hover to inspect again, even with sorting off.
        -- An unrelated or unreadable token cannot invalidate the group.
        local unit = Helpers.SafeValue(arg1)
        if type(unit) ~= "string" then return end
        local ok, changed = pcall(UnitGUID, unit)
        if ok and IsSafeGUID(changed) then RemoveCacheEntry(changed) end
        return
    end
    local guid = arg1
    if event ~= "INSPECT_READY" or not IsSafeGUID(guid) then
        if activeRequest and IsSafeGUID(activeRequest.guid) then
            FinalizeRequest(activeRequest.guid)
        end
        return
    end

    if InCombatLockdown() then
        FinalizeRequest(guid)
        return
    end
    local preferredUnit = activeRequest and IsSafeGUID(activeRequest.guid) and Helpers.SafeCompare(activeRequest.guid, guid) == true and activeRequest.unit or nil
    local unit = ResolveLiveUnit(guid, preferredUnit)
    if unit then
        local itemLevel, isRestricted = ReadInspectedItemLevel(unit)
        if isRestricted then
            MarkGUIDSuppressed(guid)
        end
        local playerData = BuildPlayerData(unit, itemLevel, true)
        -- Publish the merged inspection, including any earlier spec-only
        -- response, before listeners update their own roster state.
        local inspected = playerData and StoreCacheEntry(guid, playerData) or GetCacheEntry(guid)
        if inspected and not playerData then
            -- An inspection without gear can supersede an earlier spec.
            -- Keep the original item-level expiration and hover behavior.
            local specID, specName = GetSpecData(unit, true)
            if specID then inspected.specID, inspected.specName = specID, specName end
        end
        for _, callback in ipairs(inspectReadyCallbacks) do
            ns.SafeCall("best-effort-style", callback, guid, unit, inspected)
        end
        if playerData then
            for _, callback in ipairs(refreshCallbacks) do
                ns.SafeCall("best-effort-style", callback, guid, inspected)
            end
        end
    end

    FinalizeRequest(guid)
end)

ns.TooltipInspect = TooltipInspect
