local ADDON_NAME, ns = ...

local pairs = pairs
local ipairs = ipairs
local type = type
local wipe = wipe
local tostring = tostring
local pcall = pcall
local table_remove = table.remove
local CreateFrame = CreateFrame
local InCombatLockdown = InCombatLockdown
local issecretvalue = issecretvalue
local canaccesstable = canaccesstable

local AuraEvents = {}
ns.AuraEvents = AuraEvents

local subscribers = {
    player    = {},
    group     = {},
    roster    = {},
    nameplate = {},
    all       = {},
}

local PARTY_UNITS = { "party1", "party2", "party3", "party4" }
local RAID_UNITS = {}
local NAMEPLATE_UNITS = {}

local rosterUnits = { player = true }
for i = 1, 4 do
    rosterUnits[PARTY_UNITS[i]] = true
end
for i = 1, 40 do
    local u = "raid" .. i
    RAID_UNITS[i] = u
    rosterUnits[u] = true
end

local nameplateUnits = {}
for i = 1, 40 do
    local u = "nameplate" .. i
    NAMEPLATE_UNITS[i] = u
    nameplateUnits[u] = true
end

function AuraEvents:Subscribe(filter, callback)
    local list = subscribers[filter]
    if not list then
        error("AuraEvents:Subscribe invalid filter '" .. tostring(filter) .. "', use 'player', 'group', 'roster', 'nameplate', or 'all'")
    end
    for _, cb in ipairs(list) do
        if cb == callback then return end
    end
    list[#list + 1] = callback
    if self._RecountSubscribers then self:_RecountSubscribers() end
end

function AuraEvents:Unsubscribe(filter, callback)
    local list = subscribers[filter]
    if not list then return end
    for i = #list, 1, -1 do
        if list[i] == callback then
            table_remove(list, i)
            if self._RecountSubscribers then self:_RecountSubscribers() end
            return
        end
    end
end

local pendingUnits = {}
local pendingAllEligible = {}
local drainingUnits = {}
local drainingAllEligible = {}
local coalesceFrame = CreateFrame("Frame")
coalesceFrame:Hide()
local coalescePending = false

local nAll, nRoster, nPlayer, nGroup, nNameplate = 0, 0, 0, 0, 0
local subAll, subRoster, subPlayer, subGroup, subNameplate =
    subscribers.all, subscribers.roster, subscribers.player, subscribers.group, subscribers.nameplate

local mergedInfoPool = {}
local mergedInfoPoolCount = 0
local MERGED_POOL_CAP = 64

local function AcquireMergedInfo()
    if mergedInfoPoolCount > 0 then
        local m = mergedInfoPool[mergedInfoPoolCount]
        mergedInfoPool[mergedInfoPoolCount] = nil
        mergedInfoPoolCount = mergedInfoPoolCount - 1
        m._isMerged = true
        return m
    end
    return {
        addedAuras = {},
        removedAuraInstanceIDs = {},
        updatedAuraInstanceIDs = {},
        _isMerged = true,
    }
end

local function ReleaseMergedInfo(m)
    if not m or not m._isMerged then return end
    m._isMerged = nil
    wipe(m.addedAuras)
    wipe(m.removedAuraInstanceIDs)
    wipe(m.updatedAuraInstanceIDs)
    if mergedInfoPoolCount < MERGED_POOL_CAP then
        mergedInfoPoolCount = mergedInfoPoolCount + 1
        mergedInfoPool[mergedInfoPoolCount] = m
    end
end

local isDraining = false
local currentDispatchingUnit = nil

local function ClearPendingUnit(unit)
    local existing = pendingUnits[unit]
    if type(existing) == "table" and existing._isMerged then
        ReleaseMergedInfo(existing)
    end
    pendingUnits[unit] = nil
    pendingAllEligible[unit] = nil

    if isDraining and unit ~= currentDispatchingUnit then
        local drainExisting = drainingUnits[unit]
        if drainExisting ~= nil then
            if type(drainExisting) == "table" and drainExisting._isMerged then
                ReleaseMergedInfo(drainExisting)
            end
            drainingUnits[unit] = nil
        end
        drainingAllEligible[unit] = nil
    end
end

local pendingSubscriberErr = nil
local function InvokeErrorHandler()
    local getter = _G.geterrorhandler
    local handler = getter and getter()
    if handler then
        handler(pendingSubscriberErr)
    end
end
local function IgnoreHandlerError() end

local function ReportSubscriberError(err)
    pendingSubscriberErr = err
    xpcall(InvokeErrorHandler, IgnoreHandlerError)
    pendingSubscriberErr = nil
end

local fanoutSnapshots = {}
local fanoutDepth = 0

local function ProtectedFanout(list, n, unit, info)
    if n <= 0 then return end
    fanoutDepth = fanoutDepth + 1
    local snap = fanoutSnapshots[fanoutDepth]
    if not snap then
        snap = {}
        fanoutSnapshots[fanoutDepth] = snap
    end
    for i = 1, n do
        snap[i] = list[i]
    end
    for i = 1, n do
        local fn = snap[i]
        snap[i] = nil
        if fn then
            local ok, err = pcall(fn, unit, info)
            if not ok then
                ReportSubscriberError(err)
            end
        end
    end
    fanoutDepth = fanoutDepth - 1
end

local function DispatchUnit(unit, info, isRoster, isNameplate, allEligible)
    if (not isNameplate or allEligible) and nAll > 0 then
        ProtectedFanout(subAll, nAll, unit, info)
    end

    if isNameplate then
        if nNameplate > 0 then
            ProtectedFanout(subNameplate, nNameplate, unit, info)
        end
    elseif isRoster then
        if nRoster > 0 then
            ProtectedFanout(subRoster, nRoster, unit, info)
        end

        if unit == "player" then
            if nPlayer > 0 then
                ProtectedFanout(subPlayer, nPlayer, unit, info)
            end
        elseif nGroup > 0 then
            ProtectedFanout(subGroup, nGroup, unit, info)
        end
    end
end

coalesceFrame:SetScript("OnUpdate", function(self)
    self:Hide()
    coalescePending = false

    local batchUnits = pendingUnits
    local batchAllEligible = pendingAllEligible
    pendingUnits = drainingUnits
    pendingAllEligible = drainingAllEligible
    drainingUnits = batchUnits
    drainingAllEligible = batchAllEligible

    isDraining = true
    for unit, updateInfo in pairs(batchUnits) do
        currentDispatchingUnit = unit
        local info = updateInfo ~= true and updateInfo or nil

        DispatchUnit(unit, info, rosterUnits[unit],
            nameplateUnits[unit], batchAllEligible[unit])

        batchUnits[unit] = nil
        batchAllEligible[unit] = nil
        if info and info._isMerged then
            ReleaseMergedInfo(info)
        end
    end
    currentDispatchingUnit = nil
    isDraining = false
    wipe(batchUnits)
    wipe(batchAllEligible)
end)

local function AppendDeltaArray(dst, src)
    if issecretvalue and issecretvalue(src) then return end -- @secret-policy: reject-secret-value
    if src then
        local n = #dst
        for i = 1, #src do
            dst[n + i] = src[i]
        end
    end
end

local function AccumulateDelta(merged, updateInfo)
    AppendDeltaArray(merged.addedAuras, updateInfo.addedAuras)
    AppendDeltaArray(merged.removedAuraInstanceIDs, updateInfo.removedAuraInstanceIDs)
    AppendDeltaArray(merged.updatedAuraInstanceIDs, updateInfo.updatedAuraInstanceIDs)
end

local function PayloadIsSecret(updateInfo)
    local isS = issecretvalue
    if not isS then return false end
    local added = updateInfo.addedAuras
    local updated = updateInfo.updatedAuraInstanceIDs
    local removed = updateInfo.removedAuraInstanceIDs
    if isS(added) or isS(updated) or isS(removed) then
        return true -- @secret-policy: report-secret-detected
    end
    if added then
        if canaccesstable and type(added) == "table" and not canaccesstable(added) then
            return true -- @secret-policy: report-secret-detected
        end
        for i = 1, #added do
            local data = added[i]
            if isS(data) then return true end -- @secret-policy: report-secret-detected
            if type(data) == "table" then
                if canaccesstable and not canaccesstable(data) then
                    return true -- @secret-policy: report-secret-detected
                end
                if isS(data.auraInstanceID)
                    or isS(data.spellId)
                    or isS(data.spellID) then
                    return true -- @secret-policy: report-secret-detected
                end
            end
        end
    end
    if updated then
        if canaccesstable and type(updated) == "table" and not canaccesstable(updated) then
            return true -- @secret-policy: report-secret-detected
        end
        for i = 1, #updated do
            if isS(updated[i]) then return true end -- @secret-policy: report-secret-detected
        end
    end
    if removed then
        if canaccesstable and type(removed) == "table" and not canaccesstable(removed) then
            return true -- @secret-policy: report-secret-detected
        end
        for i = 1, #removed do
            if isS(removed[i]) then return true end -- @secret-policy: report-secret-detected
        end
    end
    return false
end

local function PromoteToFullUpdate(unit, existing)
    if type(existing) == "table" and existing._isMerged then
        ReleaseMergedInfo(existing)
    end
    pendingUnits[unit] = true
end

local function QueueAuraEvent(unit, updateInfo)
    local existing = pendingUnits[unit]
    if existing == true then
        if not coalescePending then
            coalescePending = true
            coalesceFrame:Show()
        end
        return
    end

    local isS = issecretvalue
    if isS and isS(updateInfo) then
        PromoteToFullUpdate(unit, existing) -- @secret-policy: report-secret-detected (full-update sentinel promotion)
    elseif updateInfo == nil then
        PromoteToFullUpdate(unit, existing)
    elseif type(updateInfo) ~= "table" then
        PromoteToFullUpdate(unit, existing)
    elseif canaccesstable and not canaccesstable(updateInfo) then
        PromoteToFullUpdate(unit, existing)
    else
        local isFull = updateInfo.isFullUpdate
        if isS and isS(isFull) then
            PromoteToFullUpdate(unit, existing) -- @secret-policy: report-secret-detected (per-field secret isFullUpdate)
        elseif isFull then
            PromoteToFullUpdate(unit, existing)
        elseif PayloadIsSecret(updateInfo) then
            PromoteToFullUpdate(unit, existing)
        elseif existing then
            local merged
            if type(existing) == "table" and existing._isMerged then
                merged = existing
            else
                merged = AcquireMergedInfo()
                if type(existing) == "table" then
                    AccumulateDelta(merged, existing)
                end
            end
            AccumulateDelta(merged, updateInfo)
            pendingUnits[unit] = merged
        else
            pendingUnits[unit] = updateInfo
        end
    end

    if not coalescePending then
        coalescePending = true
        coalesceFrame:Show()
    end
end

local rosterFrames = {}
local activeRosterUnits = {}

local nameplateFrames = {}
local activeNameplateUnits = {}
local nameplateEventsRegistered = false

local targetFrame = nil
local targetRegistered = false

local tooltipAuraFrame = nil
local tooltipTrackedUnit = nil
local tooltipRegisteredUnit = nil
local tooltipScriptHooksInstalled = false
local tooltipPostCallInstalled = false
local combatEventsRegistered = false

local SyncTooltipUnit
local ClearTooltipUnit

local function IsTooltipForbidden(tt)
    if tt and tt.CanBeAccessedInContext then return not ns.Helpers.CanAccessFrame(tt) end
    if not (tt and tt.IsForbidden) then return false end
    local forbidden = tt:IsForbidden()
    if issecretvalue and issecretvalue(forbidden) then
        return true -- @secret-policy: reject-secret-value (fail closed on secret forbidden state)
    end
    return forbidden and true or false
end

local function ReadTooltipUnit()
    if InCombatLockdown and InCombatLockdown() then return nil end
    local tt = _G.GameTooltip
    if not tt then return nil end
    if IsTooltipForbidden(tt) then return nil end
    if not tt.IsShown then return nil end
    local shown = tt:IsShown()
    if issecretvalue and issecretvalue(shown) then
        return nil -- @secret-policy: reject-secret-value
    end
    if not shown then return nil end
    if not tt.GetUnit then return nil end
    local ok, _, ttUnit = pcall(tt.GetUnit, tt)
    if not ok then return nil end
    if issecretvalue and issecretvalue(ttUnit) then
        return nil -- @secret-policy: reject-secret-value (unknown tooltip unit = not interesting)
    end
    if ttUnit == nil or type(ttUnit) ~= "string" then
        return nil
    end
    return ttUnit
end

-- Shared 1-unit handler: self._unit is always a plain non-secret unit token,
-- keeping dispatch immune to secret arg1 unit tokens without per-frame closures.
local function OnBoundAuraEvent(self, _, _, updateInfo)
    local unit = self._unit
    if not unit then return end
    if self._isNameplate and unit == tooltipTrackedUnit then
        if nAll > 0 and ReadTooltipUnit() == unit then
            pendingAllEligible[unit] = true
        else
            ClearTooltipUnit()
        end
    end
    QueueAuraEvent(unit, updateInfo)
end

local function OnTooltipAuraEvent(self, _, _, updateInfo)
    if nAll == 0 or (InCombatLockdown and InCombatLockdown()) then
        ClearTooltipUnit()
        return
    end
    local unit = self._unit
    if not unit then return end
    if ReadTooltipUnit() ~= unit then
        SyncTooltipUnit()
        return
    end
    pendingAllEligible[unit] = true
    QueueAuraEvent(unit, updateInfo)
end

local function IsUnitCoveredByDedicatedFrame(unit)
    if unit == "target" and targetRegistered then
        return true
    end
    if activeRosterUnits[unit] then
        return true
    end
    if activeNameplateUnits[unit] then
        return true
    end
    return false
end

local function ClearAllEligibility(unit)
    pendingAllEligible[unit] = nil
    if isDraining and unit ~= currentDispatchingUnit then
        drainingAllEligible[unit] = nil
    end
end

local function UnregisterTooltipAuraFrame(preservePending)
    if tooltipAuraFrame and tooltipRegisteredUnit ~= nil then
        local prevUnit = tooltipRegisteredUnit
        if tooltipAuraFrame.UnregisterEvent then
            tooltipAuraFrame:UnregisterEvent("UNIT_AURA")
        end
        tooltipAuraFrame._unit = nil
        tooltipRegisteredUnit = nil
        if not preservePending then
            if not IsUnitCoveredByDedicatedFrame(prevUnit) then
                ClearPendingUnit(prevUnit)
            else
                ClearAllEligibility(prevUnit)
            end
        end
    end
end

ClearTooltipUnit = function()
    local prevTracked = tooltipTrackedUnit
    tooltipTrackedUnit = nil
    UnregisterTooltipAuraFrame(false)
    if prevTracked ~= nil then
        ClearAllEligibility(prevTracked)
    end
end

local EnsureTooltipHooks

SyncTooltipUnit = function()
    if nAll == 0 then
        ClearTooltipUnit()
        return
    end
    if not tooltipScriptHooksInstalled or not tooltipPostCallInstalled then
        EnsureTooltipHooks()
    end
    local ttUnit = ReadTooltipUnit()
    if not ttUnit then
        ClearTooltipUnit()
        return
    end
    local prevTracked = tooltipTrackedUnit
    if prevTracked ~= nil and prevTracked ~= ttUnit then
        ClearAllEligibility(prevTracked)
        if tooltipRegisteredUnit == prevTracked then
            UnregisterTooltipAuraFrame(false)
        end
    end
    tooltipTrackedUnit = ttUnit
    if IsUnitCoveredByDedicatedFrame(ttUnit) then
        UnregisterTooltipAuraFrame(tooltipRegisteredUnit == ttUnit)
        return
    end
    if tooltipRegisteredUnit == ttUnit then
        return
    end
    if not tooltipAuraFrame then
        tooltipAuraFrame = CreateFrame("Frame")
        tooltipAuraFrame:SetScript("OnEvent", OnTooltipAuraEvent)
    elseif tooltipRegisteredUnit ~= nil then
        UnregisterTooltipAuraFrame(false)
    end
    tooltipAuraFrame._unit = ttUnit
    tooltipAuraFrame:RegisterUnitEvent("UNIT_AURA", ttUnit)
    tooltipRegisteredUnit = ttUnit
end

local function OnTooltipUnitPostCall(tooltip)
    if tooltip == _G.GameTooltip then
        SyncTooltipUnit()
    end
end

EnsureTooltipHooks = function()
    local tt = _G.GameTooltip
    if not tooltipScriptHooksInstalled and tt and not IsTooltipForbidden(tt) and tt.HookScript then
        tt:HookScript("OnShow", SyncTooltipUnit)
        tt:HookScript("OnHide", ClearTooltipUnit)
        if tt.HasScript and tt:HasScript("OnTooltipCleared") then
            tt:HookScript("OnTooltipCleared", ClearTooltipUnit)
        end
        tooltipScriptHooksInstalled = true
    end
    if not tooltipPostCallInstalled then
        local tdp = _G.TooltipDataProcessor
        local enumTbl = _G.Enum
        local unitTooltipType = enumTbl and enumTbl.TooltipDataType and enumTbl.TooltipDataType.Unit
        if tdp and tdp.AddTooltipPostCall and unitTooltipType then
            tdp.AddTooltipPostCall(unitTooltipType, OnTooltipUnitPostCall)
            tooltipPostCallInstalled = true
        elseif tt and not IsTooltipForbidden(tt) and tt.SetUnit and _G.hooksecurefunc then
            _G.hooksecurefunc(tt, "SetUnit", SyncTooltipUnit)
            tooltipPostCallInstalled = true
        end
    end
end

local function SetRosterUnitActive(unit, active)
    if active then
        if activeRosterUnits[unit] then return end
        local f = rosterFrames[unit]
        if not f then
            f = CreateFrame("Frame")
            f._unit = unit
            f:SetScript("OnEvent", OnBoundAuraEvent)
            rosterFrames[unit] = f
        end
        f:RegisterUnitEvent("UNIT_AURA", unit)
        activeRosterUnits[unit] = true
    else
        if not activeRosterUnits[unit] then return end
        local f = rosterFrames[unit]
        if f and f.UnregisterEvent then
            f:UnregisterEvent("UNIT_AURA")
        end
        activeRosterUnits[unit] = nil
        ClearPendingUnit(unit)
    end
end

local function SetNameplateUnitActive(unit, active, preserveTooltipHandoff)
    if active then
        if activeNameplateUnits[unit] then return end
        local f = nameplateFrames[unit]
        if not f then
            f = CreateFrame("Frame")
            f._unit = unit
            f._isNameplate = true
            f:SetScript("OnEvent", OnBoundAuraEvent)
            nameplateFrames[unit] = f
        end
        f:RegisterUnitEvent("UNIT_AURA", unit)
        activeNameplateUnits[unit] = true
    else
        if not activeNameplateUnits[unit] then return end
        local f = nameplateFrames[unit]
        if f and f.UnregisterEvent then
            f:UnregisterEvent("UNIT_AURA")
        end
        activeNameplateUnits[unit] = nil
        if not (preserveTooltipHandoff and nAll > 0 and tooltipTrackedUnit == unit) then
            ClearPendingUnit(unit)
        end
    end
end

local function UpdateRosterRegistration()
    local needPlayer = nPlayer > 0 or nRoster > 0 or nAll > 0
    local needGroup = nGroup > 0 or nRoster > 0 or nAll > 0

    SetRosterUnitActive("player", needPlayer)

    local wantParty = false
    local wantRaidCount = 0

    if needGroup then
        local isInRaidFn = _G.IsInRaid
        local isInGroupFn = _G.IsInGroup
        if isInRaidFn and isInRaidFn() then
            local getNumFn = _G.GetNumGroupMembers
            local count = getNumFn and getNumFn() or 40
            if type(count) ~= "number" or count > 40 then
                count = 40
            elseif count < 0 then
                count = 0
            end
            wantRaidCount = count
        elseif isInGroupFn and isInGroupFn() then
            wantParty = true
        elseif not isInRaidFn and not isInGroupFn then
            -- Fallback for minimal test harnesses that do not stub WoW group APIs.
            wantParty = true
            wantRaidCount = 40
        end
    end

    for i = 1, 4 do
        SetRosterUnitActive(PARTY_UNITS[i], wantParty)
    end
    for i = 1, 40 do
        SetRosterUnitActive(RAID_UNITS[i], i <= wantRaidCount)
    end

    if tooltipTrackedUnit ~= nil then
        SyncTooltipUnit()
    end
end

local function UpdateTargetRegistration()
    if nAll > 0 then
        if not targetRegistered then
            if not targetFrame then
                targetFrame = CreateFrame("Frame")
                targetFrame._unit = "target"
                targetFrame:SetScript("OnEvent", OnBoundAuraEvent)
            end
            targetFrame:RegisterUnitEvent("UNIT_AURA", "target")
            targetRegistered = true
            if tooltipTrackedUnit == "target" then
                SyncTooltipUnit()
            end
        end
    else
        if targetRegistered then
            if targetFrame and targetFrame.UnregisterEvent then
                targetFrame:UnregisterEvent("UNIT_AURA")
            end
            targetRegistered = false
            ClearPendingUnit("target")
        end
    end
end

local lifecycleFrame = CreateFrame("Frame")
local visiblePlatesScratch = {}

local function RefreshVisibleNameplates()
    local C_NamePlate = _G.C_NamePlate
    local unitExistsFn = _G.UnitExists
    local hasGetNamePlates = C_NamePlate and C_NamePlate.GetNamePlates
    if not hasGetNamePlates and not unitExistsFn then return end

    local isS = issecretvalue
    wipe(visiblePlatesScratch)

    if hasGetNamePlates then
        local plates = C_NamePlate.GetNamePlates()
        if not (isS and isS(plates)) and type(plates) == "table"
            and (not canaccesstable or canaccesstable(plates)) then
            for i = 1, #plates do
                local plate = plates[i]
                if not (isS and isS(plate)) and type(plate) == "table"
                    and (not canaccesstable or canaccesstable(plate)) then
                    local unit = plate.unitToken
                    if isS and isS(unit) then
                        unit = nil -- @secret-policy: reject-secret-value
                    end
                    if unit == nil then
                        local fallback = plate.namePlateUnitToken
                        if not (isS and isS(fallback)) then
                            unit = fallback
                        end
                    end
                    if type(unit) == "string" and nameplateUnits[unit] then
                        visiblePlatesScratch[unit] = true
                        SetNameplateUnitActive(unit, true)
                    end
                end
            end
        end
    end

    if unitExistsFn then
        for i = 1, 40 do
            local u = NAMEPLATE_UNITS[i]
            local exists = unitExistsFn(u)
            if not (isS and isS(exists)) and exists then
                visiblePlatesScratch[u] = true
                SetNameplateUnitActive(u, true)
            end
        end
    end

    for i = 1, 40 do
        local u = NAMEPLATE_UNITS[i]
        if activeNameplateUnits[u] and not visiblePlatesScratch[u] then
            SetNameplateUnitActive(u, false)
        end
    end
    wipe(visiblePlatesScratch)
end

local function UpdateNameplateRegistration()
    if nNameplate > 0 then
        if not nameplateEventsRegistered then
            lifecycleFrame:RegisterEvent("NAME_PLATE_UNIT_ADDED")
            lifecycleFrame:RegisterEvent("NAME_PLATE_UNIT_REMOVED")
            lifecycleFrame:RegisterEvent("FORBIDDEN_NAME_PLATE_UNIT_ADDED")
            lifecycleFrame:RegisterEvent("FORBIDDEN_NAME_PLATE_UNIT_REMOVED")
            nameplateEventsRegistered = true
            RefreshVisibleNameplates()
            if tooltipTrackedUnit ~= nil then
                SyncTooltipUnit()
            end
        end
    else
        if nameplateEventsRegistered then
            if lifecycleFrame.UnregisterEvent then
                lifecycleFrame:UnregisterEvent("NAME_PLATE_UNIT_ADDED")
                lifecycleFrame:UnregisterEvent("NAME_PLATE_UNIT_REMOVED")
                lifecycleFrame:UnregisterEvent("FORBIDDEN_NAME_PLATE_UNIT_ADDED")
                lifecycleFrame:UnregisterEvent("FORBIDDEN_NAME_PLATE_UNIT_REMOVED")
            end
            nameplateEventsRegistered = false
            local preserveTooltip = nAll > 0
            for i = 1, 40 do
                SetNameplateUnitActive(NAMEPLATE_UNITS[i], false, preserveTooltip)
            end
            if tooltipTrackedUnit ~= nil then
                SyncTooltipUnit()
            end
        end
    end
end

local function UpdateTooltipRegistration()
    if nAll > 0 then
        EnsureTooltipHooks()
        if not combatEventsRegistered then
            lifecycleFrame:RegisterEvent("PLAYER_REGEN_DISABLED")
            lifecycleFrame:RegisterEvent("PLAYER_REGEN_ENABLED")
            combatEventsRegistered = true
        end
        SyncTooltipUnit()
    else
        if combatEventsRegistered then
            if lifecycleFrame.UnregisterEvent then
                lifecycleFrame:UnregisterEvent("PLAYER_REGEN_DISABLED")
                lifecycleFrame:UnregisterEvent("PLAYER_REGEN_ENABLED")
            end
            combatEventsRegistered = false
        end
        ClearTooltipUnit()
    end
end

local function RecountSubscribers()
    nAll = #subAll
    nRoster = #subRoster
    nPlayer = #subPlayer
    nGroup = #subGroup
    nNameplate = #subNameplate

    UpdateRosterRegistration()
    UpdateTargetRegistration()
    UpdateNameplateRegistration()
    UpdateTooltipRegistration()
end
AuraEvents._RecountSubscribers = RecountSubscribers

lifecycleFrame:RegisterEvent("GROUP_ROSTER_UPDATE")
lifecycleFrame:RegisterEvent("PLAYER_ENTERING_WORLD")
lifecycleFrame:RegisterEvent("ADDON_RESTRICTION_STATE_CHANGED")
lifecycleFrame:SetScript("OnEvent", function(_, event, arg1)
    if event == "GROUP_ROSTER_UPDATE" or event == "PLAYER_ENTERING_WORLD" then
        UpdateRosterRegistration()
        if event == "PLAYER_ENTERING_WORLD" then
            if nNameplate > 0 then
                RefreshVisibleNameplates()
            end
            if nAll > 0 then
                SyncTooltipUnit()
            end
        end
    elseif event == "NAME_PLATE_UNIT_ADDED" or event == "FORBIDDEN_NAME_PLATE_UNIT_ADDED" then
        if issecretvalue and issecretvalue(arg1) then
            return -- @secret-policy: reject-secret-value
        end
        if nNameplate > 0 and arg1 and nameplateUnits[arg1] then
            SetNameplateUnitActive(arg1, true)
            if tooltipTrackedUnit == arg1 then
                SyncTooltipUnit()
            end
        end
    elseif event == "NAME_PLATE_UNIT_REMOVED" or event == "FORBIDDEN_NAME_PLATE_UNIT_REMOVED" then
        if issecretvalue and issecretvalue(arg1) then
            return -- @secret-policy: reject-secret-value
        end
        if arg1 and nameplateUnits[arg1] then
            SetNameplateUnitActive(arg1, false)
            if tooltipTrackedUnit == arg1 then
                SyncTooltipUnit()
            end
        end
    elseif event == "PLAYER_REGEN_DISABLED" then
        ClearTooltipUnit()
    elseif event == "PLAYER_REGEN_ENABLED" then
        if nAll > 0 then
            if not tooltipScriptHooksInstalled or not tooltipPostCallInstalled then
                EnsureTooltipHooks()
            end
            SyncTooltipUnit()
        end
    elseif event == "ADDON_RESTRICTION_STATE_CHANGED" then
        local C_Secrets = _G.C_Secrets
        if C_Secrets and C_Secrets.ShouldAurasBeSecret and C_Secrets.ShouldAurasBeSecret() then
            return
        end
        for unit in pairs(activeRosterUnits) do
            QueueAuraEvent(unit, nil)
        end
        if nAll > 0 then
            QueueAuraEvent("target", nil)
        end
        if nNameplate > 0 then
            for unit in pairs(activeNameplateUnits) do
                QueueAuraEvent(unit, nil)
            end
        end
    end
end)

local function SetupDebugInstrumentation()
    local mp = ns._memprobes or {}; ns._memprobes = mp
    mp[#mp + 1] = { name = "AuraEvt_mergedInfoPool", tbl = mergedInfoPool }
    ns.QUI_PerfRegistry = ns.QUI_PerfRegistry or {}
    ns.QUI_PerfRegistry[#ns.QUI_PerfRegistry + 1] = { name = "AuraDispatch", frame = coalesceFrame, scriptType = "OnUpdate" }
    ns.QUI_PerfRegistry[#ns.QUI_PerfRegistry + 1] = { name = "AuraRouter", frame = lifecycleFrame }
end
if ns.DebugRegister then
    ns.DebugRegister(SetupDebugInstrumentation)
else
    SetupDebugInstrumentation()
end
