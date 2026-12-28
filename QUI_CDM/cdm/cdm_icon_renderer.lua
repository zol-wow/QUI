local GetSpecialization = (C_SpecializationInfo and C_SpecializationInfo.GetSpecialization) or GetSpecialization
local _, ns = ...
local Helpers = ns.Helpers
local QUICore = ns.Addon
local Shared = ns.CDMShared

local CDMIcons = {}
ns.CDMIcons = CDMIcons
---@type fun(...)
CDMIcons.ChargeDebug = function() end
---@type fun(...)
CDMIcons.DebugStackText = function() end
---@type fun(...)
CDMIcons.DebugSpellEvent = function() end
---@type fun(...)
CDMIcons.DebugIconEvent = function() end
---@type fun(...)
CDMIcons.DebugEntryBuild = function() end
---@type fun(...)
CDMIcons.DebugLayoutFilter = function() end
---@type fun(...)
CDMIcons.EventTracePrint = function() end
---@type fun(...): ...
CDMIcons.EventTraceAuraInfo = function() return nil end

local Resolvers = ns.CDMResolvers
local RuntimeQueries = ns.CDMRuntimeQueries
local Sources = ns.CDMSources
local QueryCharges = RuntimeQueries.QueryCharges
local QueryCooldown = RuntimeQueries.QueryCooldown
local QueryDuration = RuntimeQueries.QueryDuration
local QueryOverrideSpell = RuntimeQueries.QueryOverrideSpell
local QueryDisplayCount = RuntimeQueries.QueryDisplayCount
local QuerySpellCount = RuntimeQueries.QuerySpellCount
local _textureCycleCache = Resolvers._textureCycleCache
local GetSpellTexture = Resolvers.GetSpellTexture
local ResolveMacro = Resolvers.ResolveMacro
local GetEntryTexture = Resolvers.GetEntryTexture
local IsAuraEntry = Resolvers.IsAuraEntry
local GetChargeMetadataDB = RuntimeQueries.GetChargeMetadataDB

local durationBindingStats
local fullUpdateScheduleStats
local measureFn

local function GetBuiltinContainerType(containerKey)
    return Shared and Shared.GetBuiltinContainerType
        and Shared.GetBuiltinContainerType(containerKey)
        or nil
end

local function GetBuiltinContainerEntryKind(containerKey)
    return Shared and Shared.GetBuiltinContainerEntryKind
        and Shared.GetBuiltinContainerEntryKind(containerKey)
        or nil
end

local function IsBuiltinCooldownContainerKey(containerKey)
    if Shared and Shared.IsBuiltinCooldownContainerKey then
        return Shared.IsBuiltinCooldownContainerKey(containerKey)
    end
    return GetBuiltinContainerEntryKind(containerKey) == "cooldown"
end

local function IsBuiltinAuraContainerKey(containerKey)
    if Shared and Shared.IsBuiltinAuraContainerKey then
        return Shared.IsBuiltinAuraContainerKey(containerKey)
    end
    return GetBuiltinContainerEntryKind(containerKey) == "aura"
end

local function IsCustomBarContainer(containerDB)
    return Shared and Shared.IsCustomBarContainer
        and Shared.IsCustomBarContainer(containerDB)
        or false
end

local function GetCustomBarVisibilityMode(containerDB)
    return Shared and Shared.GetCustomBarVisibilityMode
        and Shared.GetCustomBarVisibilityMode(containerDB)
        or "always"
end

local LCG = LibStub and LibStub("LibCustomGlow-1.0", true)

function CDMIcons:IsRuntimeEnabled()
    return not Shared or Shared.IsRuntimeEnabled()
end

local CustomCDM = {}
CDMIcons.CustomCDM = CustomCDM

local GetGeneralFont = Helpers.GetGeneralFont
local GetGeneralFontOutline = Helpers.GetGeneralFontOutline

local type = type
local pairs = pairs
local ipairs = ipairs
local CreateFrame = CreateFrame
local GetTime = GetTime
local wipe = wipe
local select = select
local tostring = tostring
local InCombatLockdown = InCombatLockdown
local C_StringUtil = C_StringUtil
local issecretvalue = issecretvalue

local function IsSafeNumeric(val)
    if issecretvalue and issecretvalue(val) then return false end -- @secret-policy: reject-secret-value
    return Shared and Shared.IsSafeNumeric(val) or type(val) == "number"
end

local _resolverRuntimePolicy = {}

local function SafeBoolean(val)
    if issecretvalue and issecretvalue(val) then
        return nil -- @secret-policy: reject-secret-value
    end
    if Shared and Shared.SafeBoolean then
        return Shared.SafeBoolean(val)
    end
    if type(val) == "boolean" then
        return val
    end
    return nil
end

function _resolverRuntimePolicy.ApplyDurationObjectCooldown(cd, durObj, clearWhenZero, reverse)
    if ns.CDMRenderers and ns.CDMRenderers.ApplyDurationObjectCooldown then
        return ns.CDMRenderers.ApplyDurationObjectCooldown(cd, durObj, clearWhenZero, reverse)
    end

    if not cd or type(durObj) == "nil" or not cd.SetCooldownFromDurationObject then
        return false
    end

    if clearWhenZero == nil then
        clearWhenZero = true
    end

    if Helpers.CanMutateCooldown and not Helpers.CanMutateCooldown(cd) then return false end
    cd.SetCooldownFromDurationObject(cd, durObj, clearWhenZero)
    if reverse ~= nil and cd.SetReverse then
        cd.SetReverse(cd, reverse and true or false)
    end
    return true
end

local function GetIconSpellOverride(icon)
    local entry = icon and icon._spellEntry
    if not entry then return nil end
    local CDMSpellData = ns.CDMSpellData
    if not CDMSpellData then return nil end
    local spellID = entry.spellID or entry.id
    local containerKey = entry.viewerType
    if not spellID or not containerKey then return nil end
    return CDMSpellData:GetSpellOverride(containerKey, spellID)
end

local DEFAULT_ICON_SIZE = 39
local BASE_CROP = 0.08
local ICON_FRAME_LEVEL_OFFSET = 1
local COOLDOWN_FRAME_LEVEL_OFFSET = 1
local TEXT_OVERLAY_FRAME_LEVEL_OFFSET = 6
local COOLDOWN_EXPIRY_REFRESH_FUDGE = 0.2
local COOLDOWN_EXPIRY_RESCHEDULE_EPSILON = 0.1

local iconPools   = ns.CDMIconFactory._iconPools
local recyclePool = ns.CDMIconFactory._recyclePool
local Factory = ns.CDMIconFactory
local SyncCooldownBling  = Factory.SyncCooldownBling
local UpdateIconCooldown
local UpdateIconSecureAttributes
local SetStackTextWritesForBatch
local SyncSpellRangeChecks
local DisableSpellRangeChecks
local GetTrackerSettings
local stackPolicy
local GetSpellCountForEntry
local customBarPolicy
local refreshBatch
local refreshWalker
local itemVisualPolicy
local cooldownPolicy = ns.CDMIconCooldownPolicy and ns.CDMIconCooldownPolicy.Create({
    queryCooldown = function(spellID, owner)
        return QueryCooldown and QueryCooldown(spellID, owner) or nil
    end,
    queryOverrideSpell = function(spellID)
        return QueryOverrideSpell and QueryOverrideSpell(spellID) or nil
    end,
})

local function CreateIconRefreshBatch()
    local module = ns.CDMIconRefreshBatch
    if not (module and module.Create) then return nil end
    return module.Create({
        getMemProbes = function()
            local mp = ns._memprobes or {}
            ns._memprobes = mp
            return mp
        end,
        debugRegister = ns.DebugRegister,
        isEditModeActive = function()
            return Helpers.IsEditModeActive()
        end,
        isLayoutModeActive = function()
            return Helpers.IsLayoutModeActive()
        end,
        isGlobalEditModeActive = function()
            return _G.QUI_IsCDMEditModeActive and _G.QUI_IsCDMEditModeActive()
        end,
        getNCDM = function()
            return ns.Addon and ns.Addon.db and ns.Addon.db.profile and ns.Addon.db.profile.ncdm
        end,
        getTime = function()
            return GetTime()
        end,
        isInCombat = function()
            return InCombatLockdown()
        end,
        refreshSwipeBatchSettings = function()
            return _resolverRuntimePolicy.RefreshSwipeBatchSettings()
        end,
        beginRuntimeQueryBatch = function()
            if RuntimeQueries and RuntimeQueries.BeginRuntimeQueryBatch then
                RuntimeQueries.BeginRuntimeQueryBatch()
            end
        end,
        endRuntimeQueryBatch = function()
            if RuntimeQueries and RuntimeQueries.EndRuntimeQueryBatch then
                RuntimeQueries.EndRuntimeQueryBatch()
            end
        end,
        setStackTextWrites = function(enabled)
            if SetStackTextWritesForBatch then
                SetStackTextWritesForBatch(enabled)
            end
        end,
    })
end

refreshBatch = CreateIconRefreshBatch()

_resolverRuntimePolicy.eventProfileStats = {}
_resolverRuntimePolicy.eventProfileLast = {
    time = GetTime and GetTime() or 0,
    counts = {},
    ms = {},
}

function CDMIcons.RecordEventProfile(event, elapsedMS)
    if not event then return end
    local stats = _resolverRuntimePolicy.eventProfileStats[event]
    if not stats then
        stats = { calls = 0, ms = 0 }
        _resolverRuntimePolicy.eventProfileStats[event] = stats
    end
    stats.calls = stats.calls + 1
    stats.ms = stats.ms + (elapsedMS or 0)
end

function CDMIcons.SnapshotEventProfile(limit)
    local now = GetTime and GetTime() or 0
    local last = _resolverRuntimePolicy.eventProfileLast
    local elapsed = now - (last.time or now)
    if elapsed <= 0 then elapsed = 1 end

    local rows = {}
    for event, stats in pairs(_resolverRuntimePolicy.eventProfileStats) do
        local prevCalls = last.counts[event] or 0
        local prevMS = last.ms[event] or 0
        local calls = (stats.calls or 0) - prevCalls
        local ms = (stats.ms or 0) - prevMS
        if calls > 0 or ms > 0 then
            rows[#rows + 1] = {
                event = event,
                calls = calls,
                ms = ms,
                callsPerSec = calls / elapsed,
                msPerSec = ms / elapsed,
            }
        end
        last.counts[event] = stats.calls or 0
        last.ms[event] = stats.ms or 0
    end
    last.time = now

    table.sort(rows, function(a, b)
        if a.ms ~= b.ms then return a.ms > b.ms end
        return a.calls > b.calls
    end)
    limit = limit or 5
    while #rows > limit do
        rows[#rows] = nil
    end
    return rows, elapsed
end

---@type fun(...)
local ChargeDebug = function() end

local function IsTotemSlotEntry(entry)
    return entry and entry._isTotemInstance and entry._totemSlot ~= nil
end

local GetDB = Helpers.CreateDBGetter("ncdm")

local function GetLegacyCustomData(trackerKey)
    if QUICore and QUICore.db and QUICore.db.char and QUICore.db.char.ncdm
        and QUICore.db.char.ncdm[trackerKey] and QUICore.db.char.ncdm[trackerKey].customEntries then
        return QUICore.db.char.ncdm[trackerKey].customEntries
    end
    return nil
end

local function GetCustomData(trackerKey)
    if type(trackerKey) ~= "string" or trackerKey == "" then
        return nil
    end

    if Helpers and Helpers.GetNCDMCustomEntries then
        local activeData = Helpers.GetNCDMCustomEntries(trackerKey)
        if activeData then
            return activeData
        end
    end

    return GetLegacyCustomData(trackerKey)
end

local function CreateIconItemVisualPolicy()
    local module = ns.CDMIconItemVisualPolicy
    if not (module and module.Create) then return nil end
    return module.Create({
        getNCDM = function()
            return ns.Addon and ns.Addon.db and ns.Addon.db.profile and ns.Addon.db.profile.ncdm
        end,
        resolveBestOwnedItemVariant = function(itemID)
            return (Sources and Sources.QueryBestOwnedItemVariant
                and Sources.QueryBestOwnedItemVariant(itemID)) or itemID
        end,
        queryInventoryItemLink = function(unit, slotID)
            return Sources and Sources.QueryInventoryItemLink and Sources.QueryInventoryItemLink(unit, slotID)
        end,
        queryInventoryItemID = function(unit, slotID)
            return Sources and Sources.QueryInventoryItemID and Sources.QueryInventoryItemID(unit, slotID)
        end,
        queryItemIconByID = function(itemID)
            return Sources and Sources.QueryItemIconByID and Sources.QueryItemIconByID(itemID)
        end,
        queryItemInfoInstant = function(itemID)
            if Sources and Sources.QueryItemInfoInstant then
                return Sources.QueryItemInfoInstant(itemID)
            end
        end,
        updateSecureAttributes = function(icon, entry, viewerType)
            if UpdateIconSecureAttributes then
                UpdateIconSecureAttributes(icon, entry, viewerType)
            end
        end,
    })
end

itemVisualPolicy = CreateIconItemVisualPolicy()

local function ClearIconProfessionQuality(icon)
    if itemVisualPolicy then
        itemVisualPolicy:ClearProfessionQuality(icon)
    end
end

local function UpdateIconProfessionQuality(icon)
    if itemVisualPolicy then
        itemVisualPolicy:UpdateProfessionQuality(icon)
    end
end

local function QueryItemVisualTexture(itemID)
    if itemVisualPolicy then
        return itemVisualPolicy:GetItemTexture(itemID)
    end
    if Sources and Sources.QueryItemIconByID then
        local texture = Sources.QueryItemIconByID(itemID)
        if texture then return texture end
    end
    if Sources and Sources.QueryItemInfoInstant then
        local _, _, _, _, texture = Sources.QueryItemInfoInstant(itemID)
        return texture
    end
    return nil
end

local function GetItemIDForEntry(entry)
    if not entry then return nil end
    local entryType = entry.type
    if entryType == "item" then
        return (Sources and Sources.QueryBestOwnedItemVariant
            and Sources.QueryBestOwnedItemVariant(entry.id)) or entry.id
    end
    if (entryType == "trinket" or entryType == "slot")
        and Sources and Sources.QueryInventoryItemID then
        return Sources.QueryInventoryItemID("player", entry.id)
    end
    if entryType == "consumable" then
        local itemID = Sources and Sources.QueryConsumableCategoryItem
            and Sources.QueryConsumableCategoryItem(entry.id)
        if itemID then return itemID end
        return ns.CDMCatalog and ns.CDMCatalog.GetConsumableCategoryItemID
            and ns.CDMCatalog.GetConsumableCategoryItemID(entry.id)
    end
    return nil
end

function _resolverRuntimePolicy.MarkGCDSwipe(icon)
    if cooldownPolicy then
        cooldownPolicy:MarkGCDSwipe(icon)
    end
end

function _resolverRuntimePolicy.ClearGCDSwipe(icon)
    if cooldownPolicy then
        cooldownPolicy:ClearGCDSwipe(icon)
    end
end

local function ReapplySwipeStyle(cd, icon)
    if not cd then return end
    local CooldownSwipe = ns._OwnedSwipe or (QUI and QUI.CooldownSwipe)
    if CooldownSwipe and CooldownSwipe.ApplyToIcon then
        CooldownSwipe.ApplyToIcon(icon)
    end
    if _resolverRuntimePolicy.ApplyCustomBarSwipeStyle then
        _resolverRuntimePolicy.ApplyCustomBarSwipeStyle(icon)
    end
end

local function IsGCDSwipeEnabled()
    local swipe = ns._OwnedSwipe
    local settings = swipe and swipe.GetSettings and swipe.GetSettings()
    return settings and settings.showGCDSwipe == true
end
CDMIcons.IsGCDSwipeEnabled = IsGCDSwipeEnabled

local function GetAuraDataInstanceID(auraData)
    if not auraData then return nil end
    return auraData.auraInstanceID
end

local function GetAuraDisplaySourceID(r, fallbackID)
    if not r then return fallbackID end
    local sourceID = r.auraInstanceID or r.totemSlot
    return sourceID or fallbackID
end

local function ClearPandemicStateForIcon(icon)
    if not icon then return end
    icon._blizzPandemicActive = nil
    icon._blizzPandemicStateKnown = nil

    local glows = ns._OwnedGlows
    if glows and glows.ClearPandemicState then
        glows.ClearPandemicState(icon)
    elseif icon.PandemicGlow then
        icon.PandemicGlow:SetAlpha(0)
    end
end

local function ClearAuraStateForIcon(icon, entry)
    if not icon then return end
    local hadAuraState = icon._auraActive == true
        or icon._lastAuraDurObj ~= nil
        or icon._blizzPandemicStateKnown == true
        or icon.PandemicGlow ~= nil
    icon._auraActive = false
    icon._auraUnit = nil
    icon._auraInstanceID = nil
    icon._totemSlot = entry and entry._totemSlot or nil
    icon._isTotemInstance = nil
    icon._lastAuraDurObj = nil
    icon._lastAuraSourceID = nil
    icon._activeAuraSpellID = nil
    icon._auraIsHarmful = nil
    if hadAuraState then
        ClearPandemicStateForIcon(icon)
    end
end

function _resolverRuntimePolicy.SetAbsorbTextFromPoints(fs, pts)
    fs:SetText(AbbreviateNumbers(pts[1]))
    fs:Show()
end

function _resolverRuntimePolicy.UpdateIconAbsorbText(icon, entry, r)
    local fs = icon and icon.AbsorbText
    if not fs then return end
    local show = false
    local rowConfig = icon._rowConfig
    if r
        and entry and entry.viewerType == "buff"
        and rowConfig and rowConfig.showAbsorbAmount then
        local pts = r.absorbPoints
        if pts and pts[1] ~= nil then
            if pcall(_resolverRuntimePolicy.SetAbsorbTextFromPoints, fs, pts) then
                show = true
            end
        end
    end
    if not show then
        fs:SetText("")
        fs:Hide()
    end
end

function _resolverRuntimePolicy.ApplyBuffGrowPopEdge(icon)
    local glows = ns._OwnedGlows
    if not glows then return end
    if icon._auraActive == true then
        if glows.PlayGrowPop then glows.PlayGrowPop(icon) end
    elseif glows.StopGrowPop then
        glows.StopGrowPop(icon)
    end
end

local function ApplyAuraStateToIcon(icon, entry, sid, r)
    if not r then
        ClearAuraStateForIcon(icon, entry)
        return nil, false, nil
    end

    local auraActive = r.auraActive
    if auraActive == nil then
        auraActive = r.isActive
    end

    if auraActive then
        local sourceID = GetAuraDisplaySourceID(r, sid)
        icon._auraActive = true
        icon._auraUnit = r.auraUnit
        icon._auraInstanceID = r.auraInstanceID
        icon._totemSlot = r.totemSlot or entry._totemSlot or nil
        icon._isTotemInstance = r.isTotemInstance and true or nil
        icon._activeAuraSpellID = r.resolvedAuraSpellID
        if not icon._activeAuraSpellID and r.auraData then
            local sid2 = r.auraData.spellId
            if type(sid2) == "number" and sid2 > 0 then
                icon._activeAuraSpellID = sid2
            end
        end
        if not icon._activeAuraSpellID and sid then
            icon._activeAuraSpellID = sid
        end

        if r.auraData then
            local harmful = r.auraData.isHarmful
            if type(harmful) == "boolean" then
                icon._auraIsHarmful = harmful and true or false
            end
        end

        if r.durObj then
            icon._lastAuraDurObj = r.durObj
            icon._lastAuraSourceID = sourceID
            return r.durObj, true, sourceID
        end

        if r.durationStateUnknown and icon._lastAuraDurObj then
            return icon._lastAuraDurObj, true, icon._lastAuraSourceID or sourceID
        end

        icon._lastAuraDurObj = nil
        icon._lastAuraSourceID = sourceID
        return nil, true, sourceID
    end

    ClearAuraStateForIcon(icon, entry)
    return nil, false, nil
end

function _resolverRuntimePolicy.ResolveIconStackText(icon)
    if stackPolicy then
        return stackPolicy:ResolveIconStackText(icon)
    end
    return nil
end

local function ResolveTrackerSettingsNow(viewerType)
    if type(GetTrackerSettings) == "function" then
        return GetTrackerSettings(viewerType)
    end
    local db = GetDB and GetDB()
    if not db or not viewerType then return nil end
    if (Shared and Shared.IsBuiltinContainerKey and Shared.IsBuiltinContainerKey(viewerType))
        or (Shared and Shared.GetBuiltinContainerEntryKind
            and Shared.GetBuiltinContainerEntryKind(viewerType) ~= nil)
        or GetBuiltinContainerType(viewerType) then
        return db[viewerType]
    end
    return db.containers and db.containers[viewerType] or nil
end

local function IsCustomBarSettingsNow(settings)
    return IsCustomBarContainer(settings)
end

local function ChargeSpellShouldStaySaturated(icon, entry)
    local nativeFrame = icon and icon._blizzCooldown
    if nativeFrame and type(nativeFrame.HasVisualDataSource_Charges) == "function" then
        local active = nativeFrame:HasVisualDataSource_Charges()
        if not (issecretvalue and issecretvalue(active)) and type(active) == "boolean" then
            return active
        end
    end
    local sid = icon and icon._runtimeSpellID
    if not sid and entry then
        sid = entry.spellID or entry.overrideSpellID or entry.id
    end
    if not sid then return false end
    local cdInfo = QueryCooldown(sid)
    if not cdInfo then return false end
    return cdInfo.isActive == false
end

local _cooldownDesatCurve = nil
local function GetCooldownDesatCurve()
    if _cooldownDesatCurve ~= nil then
        return _cooldownDesatCurve or nil
    end
    if not (C_CurveUtil and C_CurveUtil.CreateCurve) then
        _cooldownDesatCurve = false
        return nil
    end
    local curve = C_CurveUtil.CreateCurve()
    curve:AddPoint(-1.0, 0)
    curve:AddPoint(0.0, 0)
    curve:AddPoint(0.02, 1)
    curve:AddPoint(1.0, 1)
    _cooldownDesatCurve = curve
    return curve
end
ns._CDM_GetCooldownDesatCurve = GetCooldownDesatCurve

local function ApplyCooldownDesaturation(icon, entry, settings, resolvedMode, resolvedSpellID, resolvedDurObj)
    if not icon or not entry or not icon.Icon or not icon.Icon.SetDesaturated then
        return
    end

    settings = settings or ResolveTrackerSettingsNow(entry.viewerType)
    resolvedMode = resolvedMode or icon._resolvedCooldownMode

    local showOnlyCooldownMode = settings and settings.showOnlyOnCooldown == true
    local customBar = IsCustomBarSettingsNow(settings)
    local auraBlocks = (icon._auraActive or (customBar and icon._customBarActive))
        and not icon._desaturateIgnoreAura
        and not showOnlyCooldownMode

    local shouldDesaturate = settings and settings.desaturateOnCooldown
    local desatOverride = icon._spellOverrideDesaturate
    if desatOverride == true then
        shouldDesaturate = true
    elseif desatOverride == false then
        shouldDesaturate = false
    end

    local hasRealCD = icon._hasCooldownActive == true
        and resolvedMode ~= "aura"
        and resolvedMode ~= "gcd-only"
        and resolvedMode ~= "inactive"

    if _G.QUI_CDM_CHARGE_DEBUG then
        ChargeDebug(entry.name, "DESAT result: hasRealCD=", hasRealCD,
            "_hasCooldownActive=", icon._hasCooldownActive,
            "mode=", tostring(resolvedMode),
            "entryHasCharges=", entry.hasCharges,
            "viewerType=", entry.viewerType)
    end

    if shouldDesaturate then
        if (entry.hasCharges == true or entry.charges == true)
            and ChargeSpellShouldStaySaturated(icon, entry) then
            shouldDesaturate = false
        end
    end

    local gatesAllowCooldownDesat = entry.viewerType ~= "buff"
        and not auraBlocks
        and shouldDesaturate

    icon._cdDesaturated = (gatesAllowCooldownDesat and hasRealCD) and true or nil

    if not gatesAllowCooldownDesat then
        icon.Icon:SetDesaturated(false)
        return
    end

    local realCdDur
    if resolvedMode == "item-cooldown" then
        if type(resolvedDurObj) ~= "nil" then
            realCdDur = resolvedDurObj
        end
    elseif type(resolvedSpellID) ~= "nil"
        and Sources and Sources.QuerySpellCooldownDuration then
        realCdDur = Sources.QuerySpellCooldownDuration(resolvedSpellID, true)
    end
    local curve = GetCooldownDesatCurve()
    if type(realCdDur) ~= "nil"
        and type(curve) ~= "nil"
        and realCdDur.EvaluateRemainingPercent
        and icon.Icon.SetDesaturation then
        local amount = realCdDur:EvaluateRemainingPercent(curve)
        if Helpers.TrySetScalar(icon.Icon, icon.Icon.SetDesaturation, amount) then return end
    end

    icon.Icon:SetDesaturated(hasRealCD == true)
end

local GetRecentCastAliasForEntry
local RecordRecentPlayerSpellCast
local ApplyResolvedCooldown

local function CancelCooldownExpiryRefresh(icon)
    if not icon then return end

    local timer = icon._cooldownExpiryTimer
    if timer and timer.Cancel then
        timer.Cancel(timer)
    end
    icon._cooldownExpiryTimer = nil
    icon._cooldownExpiryTimerKey = nil
    icon._cooldownExpiryAt = nil
end
local function ScheduleCooldownExpiryRefreshAt(icon, key, expiresAt)
    if not icon or not key or not C_Timer then return end
    if not GetTime or not IsSafeNumeric(expiresAt) then return end
    if not (C_Timer.NewTimer or C_Timer.After) then return end

    local delta = icon._cooldownExpiryAt and (icon._cooldownExpiryAt - expiresAt) or nil
    if delta and delta < 0 then delta = -delta end
    if icon._cooldownExpiryTimerKey == key
       and delta
       and delta <= COOLDOWN_EXPIRY_RESCHEDULE_EPSILON then
        return
    end

    local existing = icon._cooldownExpiryTimer
    if existing and existing.Cancel then
        existing.Cancel(existing)
    end

    local delay = expiresAt - GetTime()
    if delay < 0 then delay = 0 end
    delay = delay + COOLDOWN_EXPIRY_REFRESH_FUDGE

    icon._cooldownExpiryTimerKey = key
    icon._cooldownExpiryAt = expiresAt

    local function refresh()
        if icon._cooldownExpiryTimerKey ~= key
           or icon._cooldownExpiryAt ~= expiresAt then
            return
        end
        icon._cooldownExpiryTimer = nil
        icon._cooldownExpiryTimerKey = nil
        icon._cooldownExpiryAt = nil
        if ApplyResolvedCooldown then
            if Resolvers and Resolvers.SetResolveCallerTag then Resolvers.SetResolveCallerTag("expiry") end
            ApplyResolvedCooldown(icon)
            if Resolvers and Resolvers.SetResolveCallerTag then Resolvers.SetResolveCallerTag(nil) end
        end
    end

    if C_Timer.NewTimer then
        icon._cooldownExpiryTimer = C_Timer.NewTimer(delay, refresh)
    elseif C_Timer.After then
        icon._cooldownExpiryTimer = nil
        C_Timer.After(delay, refresh)
    end
end

function _resolverRuntimePolicy.IsRealCooldownDurationMode(mode)
    return mode == "cooldown"
        or mode == "item-cooldown"
end

local function BuildDurationBindingKey(mode, sourceID)
    local sourceType = type(sourceID)
    if (sourceType == "number" or sourceType == "string")
        and type(mode) == "string"
        and not (issecretvalue and issecretvalue(sourceID))
        and (mode == "gcd-only" or _resolverRuntimePolicy.IsRealCooldownDurationMode(mode)) then
        local cache = _resolverRuntimePolicy.durationBindingKeyCache
        if not cache then
            cache = {}
            _resolverRuntimePolicy.durationBindingKeyCache = cache
        end
        local modeCache = cache[mode]
        if not modeCache then
            modeCache = {}
            cache[mode] = modeCache
        end
        local typeCache = modeCache[sourceType]
        if not typeCache then
            typeCache = {}
            modeCache[sourceType] = typeCache
        end
        local key = typeCache[sourceID]
        if key then
            if durationBindingStats then durationBindingStats.keyCacheHits = durationBindingStats.keyCacheHits + 1 end
            return key
        end
        key = mode .. ":" .. tostring(sourceID)
        typeCache[sourceID] = key
        if durationBindingStats then durationBindingStats.keyBuilds = durationBindingStats.keyBuilds + 1 end
        return key
    end

    if durationBindingStats then durationBindingStats.keyBuilds = durationBindingStats.keyBuilds + 1 end
    return mode .. ":" .. tostring(sourceID)
end

function _resolverRuntimePolicy.ClearDurationBindingKeyCache()
    _resolverRuntimePolicy.durationBindingKeyCache = nil
end

local function DurationBindingSourceCanCompare(sourceID)
    return not (issecretvalue and issecretvalue(sourceID))
end

function _resolverRuntimePolicy.DurationBindingSourcesMatch(left, right)
    if not DurationBindingSourceCanCompare(left)
        or not DurationBindingSourceCanCompare(right) then
        return false
    end

    local leftType = type(left)
    local rightType = type(right)
    if leftType == rightType then
        return left == right
    end
    if leftType == "number" and rightType == "string" then
        return tonumber(right) == left
    end
    if leftType == "string" and rightType == "number" then
        return tonumber(left) == right
    end
    return false
end

function _resolverRuntimePolicy.DurationBindingFieldMatches(icon, mode, sourceID)
    return icon
        and icon._lastResolvedMode == mode
        and _resolverRuntimePolicy.DurationBindingSourcesMatch(icon._lastResolvedSourceID, sourceID)
end

function _resolverRuntimePolicy.DurationBindingLegacyKeyMatches(icon, mode, sourceID)
    local key = icon and icon._lastDurObjKey
    if type(key) ~= "string" or type(mode) ~= "string" then return false end
    if not DurationBindingSourceCanCompare(sourceID) then return false end

    local modeLength = #mode
    local sourceStart = modeLength + 2
    if key:byte(modeLength + 1) ~= 58 then return false end
    if key:find(mode, 1, true) ~= 1 then return false end

    local sourceType = type(sourceID)
    if sourceType == "string" then
        if key:find(sourceID, sourceStart, true) ~= sourceStart then return false end
        if sourceStart + #sourceID - 1 ~= #key then return false end
    elseif sourceType == "number" then
        local numericSource = tonumber(key:sub(sourceStart))
        if numericSource ~= sourceID then return false end
    else
        return false
    end

    icon._lastResolvedMode = mode
    icon._lastResolvedSourceID = sourceID
    return true
end

local function DurationBindingMatches(icon, mode, sourceID, durObj)
    if not icon then return false end

    local sameBinding = _resolverRuntimePolicy.DurationBindingFieldMatches(icon, mode, sourceID)
        or _resolverRuntimePolicy.DurationBindingLegacyKeyMatches(icon, mode, sourceID)

    if not sameBinding then return false end
    if mode == "aura" then
        return durObj == icon._lastDurObj
    end

    local getEpoch = RuntimeQueries and RuntimeQueries.GetActiveBatchEpoch
    local epoch = getEpoch and getEpoch()
    return epoch ~= nil
        and icon._lastDurationBindingEpoch == epoch
        and durObj == icon._lastDurObj
end

local function GetDurationBindingKey(icon, mode, sourceID)
    local key = icon and icon._lastDurObjKey
    if type(key) == "string"
        and (_resolverRuntimePolicy.DurationBindingFieldMatches(icon, mode, sourceID)
            or _resolverRuntimePolicy.DurationBindingLegacyKeyMatches(icon, mode, sourceID)) then
        return key
    end
    return BuildDurationBindingKey(mode, sourceID)
end

local _iconCooldownStateContextOptions = {}

local function BuildIconCooldownStateContext(icon, entry, runtimeSpellID, useBuffSwipe, skipAuraPhase, totemSlot, trustIsOnGCD)
    local builder = Resolvers and Resolvers.BuildCooldownStateContext
    if not builder then return nil end

    local options = _iconCooldownStateContextOptions
    options.containerKey = entry and entry.viewerType
    options.totemSlot = totemSlot or (icon and icon._totemSlot)
    options.useBuffSwipe = useBuffSwipe
    options.skipAuraPhase = skipAuraPhase == true
    options.showGCDSwipe = IsGCDSwipeEnabled()
    options.trustIsOnGCD = trustIsOnGCD == true
    options.lastChargeRuntimeSpellID = icon and icon._lastChargeRuntimeSpellID
    return builder(icon, entry, runtimeSpellID, options)
end

function _resolverRuntimePolicy.ResolvedAuraStateIsActive(state)
    if not state then return false end
    if state.auraActive ~= nil then
        return state.auraActive == true
    end
    return state.isActive == true
end

function _resolverRuntimePolicy.ResolveResolvedStateForIcon(icon, entry, runtimeSpellID, useBuffSwipe, skipAuraPhase, trustIsOnGCD)
    if not (Resolvers.ResolveCooldownState and icon and entry) then
        return nil
    end

    local totemSlot = icon._totemSlot
    if IsTotemSlotEntry(entry) then
        totemSlot = entry._totemSlot
    end

    local context = BuildIconCooldownStateContext(
        icon, entry, runtimeSpellID, useBuffSwipe, skipAuraPhase, totemSlot, trustIsOnGCD)
    if not context then return nil end

    return Resolvers.ResolveCooldownState(context)
end

function _resolverRuntimePolicy.ResolveAuraFactsForIcon(icon, entry, runtimeSpellID, useBuffSwipe, trustIsOnGCD)
    local state = _resolverRuntimePolicy.ResolveResolvedStateForIcon(
        icon, entry, runtimeSpellID, useBuffSwipe, false, trustIsOnGCD)
    if not state then return nil end
    if state.auraResolved == true or state.mode == "aura" or state.auraActive ~= nil then
        return state
    end
    return nil
end

function _resolverRuntimePolicy.StoreIconRuntimeState(icon, mode, sourceID, spellID, durObj,
                                                       resolvedStart, resolvedDuration, cdActive,
                                                       hasNumericCooldown, rechargeActive,
                                                       hasCharges, hasChargesRemaining,
                                                       resolvedState)
    local store = ns.CDMRuntimeStore
    if not (store and store.SetIconState) then return end

    local state = _resolverRuntimePolicy.iconRuntimeStateScratch
    if not state then
        state = {}
        _resolverRuntimePolicy.iconRuntimeStateScratch = state
    end

    state.mode = mode
    state.sourceID = sourceID
    state.spellID = spellID
    state.durObj = durObj
    state.start = resolvedStart
    state.duration = resolvedDuration
    state.active = cdActive
    state.numericCooldownActive = hasNumericCooldown
    state.isOnCooldown = cdActive
    state.rechargeActive = rechargeActive == true
    state.hasCharges = hasCharges == true
    state.hasChargesRemaining = hasChargesRemaining == true
    state.gcdOnly = mode == "gcd-only"
    state.key = nil
    state.auraActive = resolvedState and resolvedState.auraActive or nil
    state.auraInstanceID = resolvedState and resolvedState.auraInstanceID or nil
    state.auraUnit = resolvedState and resolvedState.auraUnit or nil
    state.resolvedAuraSpellID = resolvedState and resolvedState.resolvedAuraSpellID or nil
    state.hasExpirationTime = resolvedState and resolvedState.hasExpirationTime or nil
    state.hideDurationText = resolvedState and resolvedState.hideDurationText or nil
    state.durationStateUnknown = resolvedState and resolvedState.durationStateUnknown or nil
    state.countValue = resolvedState and resolvedState.countValue or nil
    state.countSinkText = resolvedState and resolvedState.countSinkText or nil
    state.countShown = resolvedState and resolvedState.countShown == true or false
    state.countSource = resolvedState and resolvedState.countSource or nil

    store.SetIconState(icon, state)
end

-- with verified non-secret numeric item timing. SetCooldownFromDurationObject
ApplyResolvedCooldown = function(icon, preResolvedState, trustIsOnGCD)
    local addonCD = icon and icon.Cooldown
    if not addonCD then return false end

    local entry = icon._spellEntry
    local useBuffSwipe = _resolverRuntimePolicy.ShouldUseBuffSwipeForIcon(icon, entry)
    local skipAuraPhase = _resolverRuntimePolicy.ShouldSkipAuraPhaseForCooldownIcon(icon, entry)
    trustIsOnGCD = trustIsOnGCD == true
    local measure = measureFn
    local stateContext
    local resolvedState = preResolvedState
    if resolvedState then
        if durationBindingStats then durationBindingStats.resolvedStateReuses = durationBindingStats.resolvedStateReuses + 1 end
    else
        if measure then
            stateContext = measure(
                "CDM_applyBuildContext",
                BuildIconCooldownStateContext,
                icon, entry, icon._runtimeSpellID, useBuffSwipe, skipAuraPhase, nil, trustIsOnGCD)
        else
            stateContext = BuildIconCooldownStateContext(
                icon, entry, icon._runtimeSpellID, useBuffSwipe, skipAuraPhase, nil, trustIsOnGCD)
        end
        if not stateContext then return false end

        if measure then
            resolvedState = measure("CDM_applyResolveState", Resolvers.ResolveCooldownState, stateContext)
        else
            resolvedState = Resolvers.ResolveCooldownState(stateContext)
        end
    end
    if not resolvedState then return false end
    local entryIsAura = entry and IsAuraEntry(entry)
    local itemEntryForCooldown = entry
        and (entry.type == "item" or entry.type == "trinket" or entry.type == "slot"
            or entry.type == "consumable")
    if resolvedState
       and resolvedState.hasRenderableCooldown ~= true
       and not entryIsAura
       and not itemEntryForCooldown then
        local aliasID = GetRecentCastAliasForEntry(entry)
        local runtimeSpellID = stateContext and stateContext.runtimeSpellID or icon._runtimeSpellID
        if aliasID and aliasID ~= runtimeSpellID then
            local aliasContext
            if measure then
                aliasContext = measure(
                    "CDM_applyBuildContext",
                    BuildIconCooldownStateContext,
                    icon, entry, aliasID, useBuffSwipe, skipAuraPhase, nil, trustIsOnGCD)
            else
                aliasContext = BuildIconCooldownStateContext(
                    icon, entry, aliasID, useBuffSwipe, skipAuraPhase, nil, trustIsOnGCD)
            end
            local aliasState
            if aliasContext and measure then
                aliasState = measure("CDM_applyResolveState", Resolvers.ResolveCooldownState, aliasContext)
            elseif aliasContext then
                aliasState = Resolvers.ResolveCooldownState(aliasContext)
            end
            if aliasState and aliasState.hasRenderableCooldown == true then
                resolvedState = aliasState
                icon._runtimeSpellID = aliasID
            end
        end
    end
    local durObj = resolvedState.durObj
    local mode = resolvedState.mode
    local sourceID = resolvedState.sourceID
    local resolvedStart = resolvedState.start
    local resolvedDuration = resolvedState.duration
    local resolvedSpellID = resolvedState.spellID
    if trustIsOnGCD then
        icon._gcdOnlySuppressed = resolvedState.cooldownInfoOnGCD == true or nil
    end
    icon._resolvedCooldownMode = mode
    icon._itemAuraCooldownActive = nil
    icon._itemAuraCooldownDurObj = nil

    local sid = resolvedSpellID
    if not sid and entry and not itemEntryForCooldown then
        sid = icon._runtimeSpellID
            or entry.overrideSpellID or entry.spellID or entry.id
    end
    if sid and not entryIsAura then
        sid = QueryOverrideSpell(sid) or sid
    end
    if resolvedState.auraResolved == true then
        local auraDur, auraActive, auraSourceID =
            ApplyAuraStateToIcon(icon, entry, sid or resolvedSpellID, resolvedState)
        if mode == "aura" then
            durObj = auraDur
            sourceID = auraSourceID or sourceID
            resolvedState.durObj = durObj
            resolvedState.sourceID = sourceID
            if auraActive ~= true then
                mode = "inactive"
                resolvedState.mode = mode
                icon._resolvedCooldownMode = mode
            end
        end
    elseif mode ~= "aura" then
        ClearAuraStateForIcon(icon, entry)
    end

    local cdActive = mode ~= "inactive" and resolvedState.isOnCooldown == true
    local _dbgIsActive = resolvedState.cooldownInfoActive
    local _dbgIsOnGCD = resolvedState.cooldownInfoOnGCD

    if CDMIcons._desatTraceName and entry and entry.name == CDMIcons._desatTraceName then
        local prevActive = icon._desatTracePrev
        if prevActive ~= cdActive then
            icon._desatTracePrev = cdActive
            print(string.format(
                "|cffff8800[desat]|r %s sid=%s cd.isActive=%s cd.isOnGCD=%s -> cdActive=%s",
                tostring(entry.name), tostring(sid),
                tostring(_dbgIsActive), tostring(_dbgIsOnGCD),
                tostring(cdActive)))
        end
    end
    icon._hasCooldownActive = cdActive
    icon._hasRealCooldownActive = cdActive
    ApplyCooldownDesaturation(icon, entry, nil, mode, sid or resolvedSpellID, durObj)

    local hasNumericCooldown = resolvedState.numericCooldownActive == true
    local keySource = sourceID
    local hasCharges = resolvedState.hasCharges == true
    local rechargeActive = resolvedState.rechargeActive == true
    local hasChargesRemaining = resolvedState.hasChargesRemaining == true
    local hasRenderableCooldown = resolvedState.hasRenderableCooldown
    if hasRenderableCooldown == nil then
        hasRenderableCooldown = durObj ~= nil or hasNumericCooldown == true
    end
    if measure then
        measure(
            "CDM_applyStoreState",
            _resolverRuntimePolicy.StoreIconRuntimeState,
            icon, mode, sourceID, sid or resolvedSpellID, durObj,
            resolvedStart, resolvedDuration, cdActive, hasNumericCooldown,
            rechargeActive, hasCharges, hasChargesRemaining, resolvedState)
    else
        _resolverRuntimePolicy.StoreIconRuntimeState(
            icon, mode, sourceID, sid or resolvedSpellID, durObj,
            resolvedStart, resolvedDuration, cdActive, hasNumericCooldown,
            rechargeActive, hasCharges, hasChargesRemaining, resolvedState)
    end

    if hasRenderableCooldown ~= true or mode == "inactive" then
        CancelCooldownExpiryRefresh(icon)
        if mode == "aura"
           and InCombatLockdown()
           and icon._lastAuraDurObj
           and DurationBindingMatches(icon, mode, keySource, durObj)
        then
            icon._showingRealCooldownSwipe = true
            _resolverRuntimePolicy.ClearGCDSwipe(icon)
            return true
        end
        if mode == "aura" then
            icon._lastDurObjKey = nil
            icon._lastDurObj = nil
            icon._lastResolvedMode = nil
            icon._lastResolvedSourceID = nil
            icon._lastResolvedSpellID = nil
            if ns.CDMRenderers and ns.CDMRenderers.ClearCooldown then
                ns.CDMRenderers.ClearCooldown(addonCD, false)
            else
                if addonCD.SetReverse then
                    addonCD.SetReverse(addonCD, false)
                end
                if Helpers.ClearCooldown then Helpers.ClearCooldown(addonCD) else addonCD:Clear() end
            end
            _resolverRuntimePolicy.ClearGCDSwipe(icon)
            icon._showingRealCooldownSwipe = nil
            return false
        end
        if icon._lastDurObjKey ~= nil then
            icon._lastDurObjKey = nil
            icon._lastDurObj = nil
            icon._lastResolvedMode = nil
            icon._lastResolvedSourceID = nil
            icon._lastResolvedSpellID = nil
            if ns.CDMRenderers and ns.CDMRenderers.ClearCooldown then
                ns.CDMRenderers.ClearCooldown(addonCD, false)
            else
                if addonCD.SetReverse then
                    addonCD.SetReverse(addonCD, false)
                end
                if Helpers.ClearCooldown then Helpers.ClearCooldown(addonCD) else addonCD:Clear() end
            end
        end
        _resolverRuntimePolicy.ClearGCDSwipe(icon)
        icon._showingRealCooldownSwipe = nil
        return false
    end

    local shouldScheduleExpiry = hasNumericCooldown == true
        and (mode == "aura"
            or (cdActive == true and (mode == "cooldown" or mode == "item-cooldown")))
    if addonCD.Show then
        addonCD:Show()
    end
    local sameDurationBinding = DurationBindingMatches(icon, mode, keySource, durObj)
    if sameDurationBinding then
        if shouldScheduleExpiry then
            local key = GetDurationBindingKey(icon, mode, keySource)
            ScheduleCooldownExpiryRefreshAt(icon, key, resolvedStart + resolvedDuration)
        else
            CancelCooldownExpiryRefresh(icon)
        end
        if mode == "aura" or mode == "cooldown" or mode == "item-cooldown" then
            icon._lastResolvedMode = mode
            icon._lastResolvedSourceID = sourceID
            icon._lastResolvedSpellID = sid or resolvedSpellID
            icon._showingRealCooldownSwipe = true
            _resolverRuntimePolicy.ClearGCDSwipe(icon)
        elseif mode == "gcd-only" then
            _resolverRuntimePolicy.MarkGCDSwipe(icon)
        end
        if measure then
            measure("CDM_applySwipeStyle", ReapplySwipeStyle, addonCD, icon)
        else
            ReapplySwipeStyle(addonCD, icon)
        end
        return true
    end
    local key = BuildDurationBindingKey(mode, keySource)
    icon._lastDurObjKey = key
    icon._lastDurObj = durObj
    icon._lastResolvedMode = mode
    icon._lastResolvedSourceID = sourceID
    icon._lastResolvedSpellID = sid or resolvedSpellID

    local applied
    if type(durObj) ~= "nil" then
        if measure then
            applied = measure(
                "CDM_applyCooldownFrame",
                _resolverRuntimePolicy.ApplyDurationObjectCooldown,
                addonCD, durObj, true, mode == "aura")
        else
            applied = _resolverRuntimePolicy.ApplyDurationObjectCooldown(
                addonCD, durObj, true, mode == "aura")
        end
    elseif hasNumericCooldown then
        if ns.CDMRenderers and ns.CDMRenderers.ApplyNumericCooldown then
            if measure then
                applied = measure(
                    "CDM_applyCooldownFrame",
                    ns.CDMRenderers.ApplyNumericCooldown,
                    addonCD, resolvedStart, resolvedDuration, mode == "aura")
            else
                applied = ns.CDMRenderers.ApplyNumericCooldown(addonCD, resolvedStart, resolvedDuration, mode == "aura")
            end
        end
    end
    if not applied then
        icon._lastDurObjKey = nil
        icon._lastDurObj = nil
        icon._lastResolvedMode = nil
        icon._lastResolvedSourceID = nil
        icon._lastResolvedSpellID = nil
        CancelCooldownExpiryRefresh(icon)
        return false
    end

    if mode ~= "aura" and RuntimeQueries and RuntimeQueries.GetActiveBatchEpoch then
        icon._lastDurationBindingEpoch = RuntimeQueries.GetActiveBatchEpoch()
    else
        icon._lastDurationBindingEpoch = nil
    end

    if shouldScheduleExpiry then
        ScheduleCooldownExpiryRefreshAt(icon, key, resolvedStart + resolvedDuration)
    else
        CancelCooldownExpiryRefresh(icon)
    end

    if mode == "aura" or mode == "cooldown" or mode == "item-cooldown" then
        icon._showingRealCooldownSwipe = true
        _resolverRuntimePolicy.ClearGCDSwipe(icon)
    elseif mode == "gcd-only" then
        icon._showingRealCooldownSwipe = nil
        _resolverRuntimePolicy.MarkGCDSwipe(icon)
    end
    if measure then
        measure("CDM_applySwipeStyle", ReapplySwipeStyle, addonCD, icon)
    else
        ReapplySwipeStyle(addonCD, icon)
    end

    return true
end

local function UnmirrorBlizzCooldown(icon)
    if not icon then return end
    icon._blizzCooldown = nil
    icon._auraActive = nil
    icon._auraUnit = nil
    icon._lastAuraDurObj = nil
    icon._lastAuraSourceID = nil
    icon._activeAuraSpellID = nil
end
CDMIcons.ApplyResolvedCooldown = function(icon) return ApplyResolvedCooldown(icon) end

local function HookTextHasDisplay(text)
    if stackPolicy then
        return stackPolicy:TextHasDisplay(text)
    end
    if issecretvalue and issecretvalue(text) then
        return true -- @secret-policy: route-to-text-sink
    end
    return text ~= nil
end
function _resolverRuntimePolicy.ValueIsPresent(value)
    if stackPolicy then
        return stackPolicy:ValueIsPresent(value)
    end
    if issecretvalue and issecretvalue(value) then
        return true -- @secret-policy: opaque-value-present
    end
    return value ~= nil
end

function _resolverRuntimePolicy.ValueIsMissing(value)
    return stackPolicy and stackPolicy:ValueIsMissing(value)
        or not _resolverRuntimePolicy.ValueIsPresent(value)
end

local function ClearIconStackText(icon)
    if stackPolicy then
        stackPolicy:Clear(icon)
    elseif icon and icon.StackText then
        icon.StackText.SetText(icon.StackText, "")
        icon.StackText.Hide(icon.StackText)
        icon._stackTextSource = nil
    end
end

local _spellNameCache = {}

local function GetCachedSpellName(spellID)
    if not spellID then return nil end
    local cached = _spellNameCache[spellID]
    if cached then return cached end
    if InCombatLockdown() then return nil end
    if not (Sources and Sources.QuerySpellInfo) then return nil end
    local info = Sources.QuerySpellInfo(spellID)
    if not info then return nil end
    local name = info.name
    if name == nil then return nil end
    _spellNameCache[spellID] = name
    return name
end

local _recentCastSpellByName = {}
local RECENT_CAST_ALIAS_TTL = 600

local function NormalizeSpellAliasName(name)
    if issecretvalue and issecretvalue(name) then return nil end -- @secret-policy: reject-secret-ids
    if type(name) ~= "string" or name == "" then return nil end
    return string.lower(name)
end

local function GetSpellNameForAlias(spellID)
    if not spellID then return nil end
    local cached = GetCachedSpellName(spellID)
    if cached then return cached end
    if Sources and Sources.QuerySpellName then
        local name = Sources.QuerySpellName(spellID)
        if name and not (issecretvalue and issecretvalue(name)) then
            return name
        end
    end
    if not (Sources and Sources.QuerySpellInfo) then return nil end
    local info = Sources.QuerySpellInfo(spellID)
    local name = info and info.name
    if name and not (issecretvalue and issecretvalue(name)) then
        return name
    end
    return nil
end

RecordRecentPlayerSpellCast = function(spellID)
    if not spellID then return end
    local key = NormalizeSpellAliasName(GetSpellNameForAlias(spellID))
    if not key then return end
    _recentCastSpellByName[key] = {
        spellID = spellID,
        time = GetTime(),
    }
end

GetRecentCastAliasForEntry = function(entry)
    if not entry then return nil end
    local key = NormalizeSpellAliasName(entry.name)
    if not key then
        key = NormalizeSpellAliasName(GetSpellNameForAlias(entry.spellID or entry.overrideSpellID or entry.id))
    end
    local rec = key and _recentCastSpellByName[key]
    if not rec then return nil end
    if (GetTime() - (rec.time or 0)) > RECENT_CAST_ALIAS_TTL then
        _recentCastSpellByName[key] = nil
        return nil
    end
    return rec.spellID
end

ns._GetCachedSpellName = GetCachedSpellName

stackPolicy = ns.CDMIconStackPolicy and ns.CDMIconStackPolicy.Create({
    getSink = function()
        return ns.CDMIconStackText
    end,
    getSources = function()
        return Sources
    end,
    safeBoolean = SafeBoolean,
    isAuraEntry = IsAuraEntry,
    isBuiltinAuraContainerKey = IsBuiltinAuraContainerKey,
    isTotemSlotEntry = IsTotemSlotEntry,
    getChargeMetadataDB = function()
        return GetChargeMetadataDB and GetChargeMetadataDB() or nil
    end,
    queryOverrideSpell = function(spellID)
        return QueryOverrideSpell and QueryOverrideSpell(spellID) or nil
    end,
    queryDisplayCount = function(spellID, owner)
        if QueryDisplayCount then
            return QueryDisplayCount(spellID, owner)
        end
        return nil
    end,
    querySpellCount = function(spellID, owner)
        if QuerySpellCount then
            return QuerySpellCount(spellID, owner)
        end
        return nil
    end,
    getEntryTexture = function(entry)
        return GetEntryTexture and GetEntryTexture(entry) or nil
    end,
    getAuraDataInstanceID = GetAuraDataInstanceID,
    getCachedSpellName = GetCachedSpellName,
    getTrackerSettings = function(viewerType)
        return GetTrackerSettings and GetTrackerSettings(viewerType) or nil
    end,
    debugStackText = function(icon, op, value, reason)
        return CDMIcons.DebugStackText(icon, op, value, reason)
    end,
    chargeDebug = ChargeDebug,
})





function _resolverRuntimePolicy.GetSpellCountForEntry(spellID, entry, icon)
    if stackPolicy then
        return stackPolicy:GetSpellCountForEntry(spellID, entry, icon)
    end
    return nil
end


GetSpellCountForEntry = function(spellID, entryOrName, icon)
    if stackPolicy then
        return stackPolicy:GetSpellCountForEntry(spellID, entryOrName, icon)
    end
    return nil
end

local function ApplyAuraCountText(icon, count, showZero, preserveWhenMissing)
    if stackPolicy then
        stackPolicy:ApplyAuraCountText(icon, count, showZero, preserveWhenMissing)
    end
end

local function SyncClickButtonFrameLevel(icon, minLevel)
    if not icon or not icon.clickButton then return end
    if InCombatLockdown() then return end

    local requiredLevel = minLevel
    if icon.TextOverlay and icon.TextOverlay.GetFrameLevel then
        local textLevel = icon.TextOverlay:GetFrameLevel() + 2
        if not requiredLevel or requiredLevel < textLevel then
            requiredLevel = textLevel
        end
    end
    if icon.GetFrameLevel then
        local shellLevel = icon:GetFrameLevel() + TEXT_OVERLAY_FRAME_LEVEL_OFFSET + 2
        if not requiredLevel or requiredLevel < shellLevel then
            requiredLevel = shellLevel
        end
    end
    if not requiredLevel then return end

    if icon.GetFrameStrata and icon.clickButton.SetFrameStrata then
        icon.clickButton:SetFrameStrata(icon:GetFrameStrata())
    end
    if icon.clickButton.GetFrameLevel and icon.clickButton.SetFrameLevel
        and icon.clickButton:GetFrameLevel() ~= requiredLevel then
        icon.clickButton:SetFrameLevel(requiredLevel)
    end
end

function CDMIcons:EnsureTextOverlayLevel(icon, minLevel)
    if not icon or not icon.TextOverlay then return end

    local requiredLevel = minLevel
    if icon.Cooldown and icon.Cooldown.GetFrameLevel then
        local baselineLevel = icon.Cooldown:GetFrameLevel() + 2
        if not requiredLevel or requiredLevel < baselineLevel then
            requiredLevel = baselineLevel
        end
    end
    if icon.GetFrameLevel then
        local baselineLevel = icon:GetFrameLevel() + TEXT_OVERLAY_FRAME_LEVEL_OFFSET
        if not requiredLevel or requiredLevel < baselineLevel then
            requiredLevel = baselineLevel
        end
    end

    if requiredLevel and icon.TextOverlay:GetFrameLevel() < requiredLevel then
        icon.TextOverlay:SetFrameLevel(requiredLevel)
    end

    SyncClickButtonFrameLevel(icon)
end

local function NormalizeIconFrameLevels(icon)
    if not icon then return end

    local parent = icon.GetParent and icon:GetParent()
    if parent and parent.GetFrameLevel and icon.GetFrameLevel and icon.SetFrameLevel then
        local requiredIconLevel = parent:GetFrameLevel() + ICON_FRAME_LEVEL_OFFSET
        if icon:GetFrameLevel() < requiredIconLevel then
            icon:SetFrameLevel(requiredIconLevel)
        end
    end

    if icon.Cooldown and icon.GetFrameLevel
        and icon.Cooldown.GetFrameLevel and icon.Cooldown.SetFrameLevel then
        local requiredCooldownLevel = icon:GetFrameLevel() + COOLDOWN_FRAME_LEVEL_OFFSET
        if icon.Cooldown:GetFrameLevel() < requiredCooldownLevel then
            icon.Cooldown:SetFrameLevel(requiredCooldownLevel)
        end
    end

    CDMIcons:EnsureTextOverlayLevel(icon)
end

local function EnsureClickButton(icon)
    if icon.clickButton then
        CDMIcons:EnsureTextOverlayLevel(icon)
        SyncClickButtonFrameLevel(icon)
        if ns.SyncCDMClickVisibility then ns.SyncCDMClickVisibility(icon) end
        return icon.clickButton
    end

    local template = icon._quiLayoutRestricted
        and "SecureActionButtonTemplate, DisableUntrustedLayoutScriptsTemplate"
        or "SecureActionButtonTemplate, SecureHandlerStateTemplate"
    local btn = CreateFrame("Button", nil, icon, template)
    btn:SetAllPoints()
    btn:RegisterForClicks("AnyUp", "AnyDown")
    btn:EnableMouse(true)
    btn:Hide()

    btn:SetScript("OnEnter", function(self)
        local parent = self:GetParent()
        if parent then
            local onEnter = parent:GetScript("OnEnter")
            if onEnter then onEnter(parent) end
        end
    end)
    btn:SetScript("OnLeave", Factory.HideEntryTooltip)

    icon.clickButton = btn
    if ns.SyncCDMClickVisibility then ns.SyncCDMClickVisibility(icon) end
    CDMIcons:EnsureTextOverlayLevel(icon)
    SyncClickButtonFrameLevel(icon)
    return btn
end

local function ClearClickButtonAttributes(btn)
    btn:SetAttribute("type", nil)
    btn:SetAttribute("spell", nil)
    btn:SetAttribute("item", nil)
    btn:SetAttribute("macro", nil)
end
local MAX_ACCOUNT_MACROS_FALLBACK = 120
local MAX_CHARACTER_MACROS_FALLBACK = 30

local function GetMacroScanLimit()
    local consts = Constants and Constants.MacroConsts
    local account = consts and consts.MAX_ACCOUNT_MACROS
    local character = consts and consts.MAX_CHARACTER_MACROS
    if type(account) ~= "number" then account = MAX_ACCOUNT_MACROS_FALLBACK end
    if type(character) ~= "number" then character = MAX_CHARACTER_MACROS_FALLBACK end
    return account + character
end

local function GetMacroTooltipSpell(body)
    if not body then return nil end
    local name = body:match("^#showtooltip%s+(.+)") or body:match("\n#showtooltip%s+(.+)")
    if not name then
        name = body:match("^#show%s+(.+)") or body:match("\n#show%s+(.+)")
    end
    if name then
        name = name:match("^(.-)%s*$")
        if name and name ~= "" then return Helpers.FoldUTF8(name) end
    end
    return nil
end

local _macroCache = {}

local function InvalidateMacroCache()
    wipe(_macroCache)
end

local function FindMacroForSpell(spellID, overrideSpellID)
    if not spellID and not overrideSpellID then return nil end

    local cacheKey = spellID or overrideSpellID
    local cached = _macroCache[cacheKey]
    if cached ~= nil then return cached or nil end

    local names = {}
    if spellID and Sources and Sources.QuerySpellInfo then
        local info = Sources.QuerySpellInfo(spellID)
        local name = info and info.name
        if type(name) == "string" then names[Helpers.FoldUTF8(name)] = true end
    end
    if overrideSpellID and overrideSpellID ~= spellID and Sources and Sources.QuerySpellInfo then
        local info = Sources.QuerySpellInfo(overrideSpellID)
        local name = info and info.name
        if type(name) == "string" then names[Helpers.FoldUTF8(name)] = true end
    end
    if not next(names) then
        _macroCache[cacheKey] = false
        return nil
    end

    local scanLimit = GetMacroScanLimit()

    for i = 1, scanLimit do
        local macroName = GetMacroInfo(i)
        if macroName then
            local macroSpell = GetMacroSpell(i)
            if macroSpell and (macroSpell == spellID or macroSpell == overrideSpellID) then
                _macroCache[cacheKey] = macroName
                return macroName
            end
        end
    end

    for i = 1, scanLimit do
        local macroName = GetMacroInfo(i)
        if macroName then
            local tooltipSpell = GetMacroTooltipSpell(GetMacroBody(i))
            if tooltipSpell and names[tooltipSpell] then
                _macroCache[cacheKey] = macroName
                return macroName
            end
        end
    end

    for i = 1, scanLimit do
        local macroName = GetMacroInfo(i)
        if macroName then
            local body = GetMacroBody(i)
            if body then
                local tooltipSpell = GetMacroTooltipSpell(body)
                if (not tooltipSpell) or names[tooltipSpell] then
                    local lowerBody = Helpers.FoldUTF8(body)
                    for name in pairs(names) do
                        if lowerBody:find(name, 1, true) then
                            _macroCache[cacheKey] = macroName
                            return macroName
                        end
                    end
                end
            end
        end
    end
    _macroCache[cacheKey] = false
    return nil
end

UpdateIconSecureAttributes = function(icon, entry, viewerType)
    if not icon then return end

    if InCombatLockdown() then
        icon._pendingSecureUpdate = true
        return
    end
    icon._pendingSecureUpdate = nil
    icon._quiCdmClickViewerType = viewerType

    if viewerType == "buff" then
        if icon.clickButton then
            ClearClickButtonAttributes(icon.clickButton)
            icon.clickButton:Hide()
        end
        return
    end

    local viewerDB = GetTrackerSettings and GetTrackerSettings(viewerType)

    if not viewerDB or not viewerDB.clickableIcons then
        if icon.clickButton then
            ClearClickButtonAttributes(icon.clickButton)
            icon.clickButton:Hide()
        end
        return
    end

    if not entry then
        if icon.clickButton then
            ClearClickButtonAttributes(icon.clickButton)
            icon.clickButton:Hide()
        end
        return
    end

    local btn = EnsureClickButton(icon)

    if entry.type == "macro" and entry.macroName then
        btn:SetAttribute("type", "macro")
        btn:SetAttribute("macro", entry.macroName)
        btn:Show()
    elseif entry.type == "trinket" or entry.type == "slot" then
        local itemID = entry.itemID
        if not itemID and Sources and Sources.QueryInventoryItemID then
            itemID = Sources.QueryInventoryItemID("player", entry.id)
        end
        if itemID then
            local itemName = Sources and Sources.QueryItemNameByID and Sources.QueryItemNameByID(itemID)
            if itemName then
                btn:SetAttribute("type", "item")
                btn:SetAttribute("item", itemName)
                btn:Show()
            else
                ClearClickButtonAttributes(btn)
                btn:Hide()
            end
        else
            ClearClickButtonAttributes(btn)
            btn:Hide()
        end
    elseif entry.type == "item" or entry.type == "consumable" then
        local itemID = GetItemIDForEntry(entry)
        local itemName = Sources and Sources.QueryItemNameByID and Sources.QueryItemNameByID(itemID)
        if itemName then
            btn:SetAttribute("type", "item")
            btn:SetAttribute("item", itemName)
            btn:Show()
            if entry.type == "consumable" then
                icon._lastConsumableSecureItemID = itemID
            end
        else
            ClearClickButtonAttributes(btn)
            btn:Hide()
        end
    else
        local spellID = entry.overrideSpellID or entry.spellID
        local macroName = FindMacroForSpell(entry.spellID, entry.overrideSpellID)
        if macroName then
            btn:SetAttribute("type", "macro")
            btn:SetAttribute("macro", macroName)
            btn:Show()
        elseif spellID then
            local spellInfo = Sources and Sources.QuerySpellInfo and Sources.QuerySpellInfo(spellID)
            if spellInfo and spellInfo.name then
                btn:SetAttribute("type", "spell")
                btn:SetAttribute("spell", spellInfo.name)
                btn:Show()
            else
                ClearClickButtonAttributes(btn)
                btn:Hide()
            end
        else
            ClearClickButtonAttributes(btn)
            btn:Hide()
        end
    end

end

function CDMIcons.UpdateSecureClickOverlay(icon, entry, viewerType)
    if icon then
        icon._spellEntry = entry
        icon._quiCdmClickViewerType = viewerType
    end
    UpdateIconSecureAttributes(icon, entry, viewerType)
end

local function RefreshItemIconVisuals(icon, entry, itemID)
    return itemVisualPolicy and itemVisualPolicy:RefreshItemVisuals(icon, entry, itemID) or false
end

local function RefreshInventoryItemVisuals(icon, entry, itemID)
    return itemVisualPolicy and itemVisualPolicy:RefreshInventoryItemVisuals(icon, entry, itemID) or false
end

local BLIZZ_ICON_CHROME_ATLASES = {
    ["UI-HUD-CoolDownManager-IconOverlay"] = true,
}

local function IsIconChromeTexture(region)
    if not (region and region.GetAtlas) then return false end
    local atlas = region:GetAtlas()
    return atlas and BLIZZ_ICON_CHROME_ATLASES[atlas] or false
end

local function BuildTexCoord(zoom, aspectRatioCrop)
    local z = zoom or 0
    local aspectRatio = aspectRatioCrop or 1.0

    local left = BASE_CROP + z
    local right = 1 - BASE_CROP - z
    local top = BASE_CROP + z
    local bottom = 1 - BASE_CROP - z

    if aspectRatio > 1.0 then
        local cropAmount = 1.0 - (1.0 / aspectRatio)
        local availableHeight = bottom - top
        local offset = (cropAmount * availableHeight) / 2.0
        top = top + offset
        bottom = bottom - offset
    end

    return left, right, top, bottom
end

local function ApplyTexCoordToTexture(texture, left, right, top, bottom)
    if not (texture and texture.SetTexCoord) then return end
    if IsIconChromeTexture(texture) then return end
    texture.SetTexCoord(texture, left, right, top, bottom)
end

local function ApplyTexCoordToTarget(target, left, right, top, bottom, visited)
    if not target then return end
    visited = visited or {}
    if visited[target] then return end
    visited[target] = true

    local objType
    if target.GetObjectType then
        objType = target:GetObjectType()
    end
    if objType == "Texture" then
        ApplyTexCoordToTexture(target, left, right, top, bottom)
        return
    end

    if target.Icon and target.Icon ~= target then
        ApplyTexCoordToTarget(target.Icon, left, right, top, bottom, visited)
    end
    if target.IconTexture and target.IconTexture ~= target then
        ApplyTexCoordToTarget(target.IconTexture, left, right, top, bottom, visited)
    end
    if target.Texture and target.Texture ~= target then
        ApplyTexCoordToTarget(target.Texture, left, right, top, bottom, visited)
    end

    if target.GetRegions then
        local regions = { target:GetRegions() }
        for _, region in ipairs(regions) do
            if region and region.GetObjectType and region:GetObjectType() == "Texture" then
                ApplyTexCoordToTexture(region, left, right, top, bottom)
            end
        end
    end

    if target.GetChildren then
        local children = { target:GetChildren() }
        for _, child in ipairs(children) do
            local childType
            if child and child.GetObjectType then
                childType = child:GetObjectType()
            end
            if childType ~= "Cooldown" then
                ApplyTexCoordToTarget(child, left, right, top, bottom, visited)
            end
        end
    end
end

local function ApplyTexCoord(icon, zoom, aspectRatioCrop)
    if not icon then return end
    local left, right, top, bottom = BuildTexCoord(zoom, aspectRatioCrop)

    ApplyTexCoordToTarget(icon.Icon, left, right, top, bottom)
end

function CDMIcons.NeutralizeBlizzardItemChrome(frame, rowConfig)
    if not frame then return end
    local iconHost, iconTex = frame, frame.Icon
    if iconTex and iconTex.GetObjectType and iconTex:GetObjectType() ~= "Texture" then
        iconHost = iconTex
        iconTex = iconHost.Icon
    end

    if iconHost.GetRegions then
        local regions = { iconHost:GetRegions() }
        for i = 1, #regions do
            local region = regions[i]
            if region and region.GetObjectType and region:GetObjectType() == "Texture"
                and IsIconChromeTexture(region) then
                region:SetAlpha(0)
            end
        end
    end

    if not (iconTex and iconTex.GetObjectType and iconTex:GetObjectType() == "Texture") then
        return
    end

    if iconTex.GetNumMaskTextures and iconTex.RemoveMaskTexture then
        for i = iconTex:GetNumMaskTextures(), 1, -1 do
            local mask = iconTex:GetMaskTexture(i)
            if mask then iconTex:RemoveMaskTexture(mask) end
        end
    end

    if iconTex.SetTexCoord then
        local zoom = rowConfig and rowConfig.zoom or 0
        local aspect = rowConfig and rowConfig.aspectRatioCrop or 1.0
        local left, right, top, bottom = BuildTexCoord(zoom, aspect)
        iconTex:SetTexCoord(left, right, top, bottom)
    end
end

local function ConfigureIcon(icon, rowConfig)
    if not icon or not rowConfig then return end
    icon._rowConfig = rowConfig

    local size = rowConfig.size or DEFAULT_ICON_SIZE
    local aspectRatio = rowConfig.aspectRatioCrop or 1.0
    local width = size
    local height = size / aspectRatio

    if QUICore and QUICore.PixelRound then
        width = QUICore:PixelRound(width, icon)
        height = QUICore:PixelRound(height, icon)
    end

    icon:SetSize(width, height)

    if icon.Icon then
        icon.Icon:ClearAllPoints()
        icon.Icon:SetAllPoints(icon)
    end

    if icon.Cooldown then
        icon.Cooldown:ClearAllPoints()
        icon.Cooldown:SetAllPoints(icon)
    end
    NormalizeIconFrameLevels(icon)

    local borderSize = rowConfig.borderSize or 0
    if borderSize > 0 then
        local bs = (QUICore and QUICore.Pixels) and QUICore:Pixels(borderSize, icon) or borderSize
        local br, bg, bb, ba = Helpers.GetSkinBorderColor(rowConfig, "")

        icon.Border:SetColorTexture(br, bg, bb, ba)
        icon.Border:ClearAllPoints()
        icon.Border:SetPoint("TOPLEFT", icon, "TOPLEFT", -bs, bs)
        icon.Border:SetPoint("BOTTOMRIGHT", icon, "BOTTOMRIGHT", bs, -bs)
        icon.Border:Show()

        icon:SetHitRectInsets(-bs, -bs, -bs, -bs)
        if icon.clickButton then
            icon.clickButton:SetHitRectInsets(-bs, -bs, -bs, -bs)
        end
    else
        icon.Border:Hide()
        icon:SetHitRectInsets(0, 0, 0, 0)
        if icon.clickButton then
            icon.clickButton:SetHitRectInsets(0, 0, 0, 0)
        end
    end

    do
        if not icon._quiBackdrop then
            local bd = icon:CreateTexture(nil, "BACKGROUND", nil, -8)
            bd:SetColorTexture(0, 0, 0, 1)
            bd:SetAllPoints(icon)
            icon._quiBackdrop = bd
        end
        if not icon._quiGloss then
            local gl = icon:CreateTexture(nil, "OVERLAY")
            gl:SetTexture(ns.IconSkin and ns.IconSkin.GlossTexture)
            gl:SetBlendMode("ADD")
            gl:SetAllPoints(icon)
            icon._quiGloss = gl
        end

        local db = GetDB()
        local extOn = db and db.externalSkinning
        local Bridge = ns.ExternalSkinBridge
        if extOn and Bridge and Bridge.IsAvailable() then
            local r = icon._quiRegions
            if not r then
                r = {}
                icon._quiRegions = r
            end
            r.Icon     = icon.Icon
            r.Border   = icon.Border
            r.Cooldown = icon.Cooldown
            if not icon._quiBridged then
                Bridge.AddButton("cdm", icon, r)
                icon._quiBridged = true
            end
            if icon.Border then icon.Border:Hide() end
            icon._quiBackdrop:Hide()
            icon._quiGloss:Hide()
            Helpers.ApplyIconStyle(icon, icon.Icon, "External")
        else
            if icon._quiBridged and Bridge then
                Bridge.RemoveButton("cdm", icon)
                icon._quiBridged = nil
            end
            local skinName = db and db.iconSkin or "Default"
            if ns.IconSkin and skinName ~= "Default" then
                local r = icon._quiRegions
                if not r then
                    r = {}
                    icon._quiRegions = r
                end
                r.Backdrop = icon._quiBackdrop
                r.Gloss    = icon._quiGloss
                ns.IconSkin.ApplySkin(icon, r, skinName)
            else
                icon._quiBackdrop:Hide()
                icon._quiGloss:Hide()
            end
            Helpers.ApplyIconStyle(icon, icon.Icon, skinName)
        end
    end

    ApplyTexCoord(icon, rowConfig.zoom or 0, aspectRatio)

    local generalFont = GetGeneralFont()
    local generalOutline = GetGeneralFontOutline()
    local durationFont = generalFont
    local stackFont = generalFont
    if rowConfig.durationFont and rowConfig.durationFont ~= "" then
        durationFont = Helpers.FetchMedia("font", rowConfig.durationFont) or durationFont
    end
    if rowConfig.stackFont and rowConfig.stackFont ~= "" then
        stackFont = Helpers.FetchMedia("font", rowConfig.stackFont) or stackFont
    end

    local durationSize = rowConfig.durationSize or 14
    local hideDurationText = rowConfig.hideDurationText
    if durationSize > 0 and not hideDurationText then
        local dtc = rowConfig.durationTextColor or {1, 1, 1, 1}
        local dAnchor = rowConfig.durationAnchor or "CENTER"
        local dox = rowConfig.durationOffsetX or 0
        local doy = rowConfig.durationOffsetY or 0

        local function styleDurationFontString(region)
            if not (region and region.GetObjectType and region:GetObjectType() == "FontString") then return end
            if ns.Helpers and ns.Helpers.ApplyFontWithFallback then
                ns.Helpers.ApplyFontWithFallback(region, durationFont, durationSize, generalOutline)
            else
                region:SetFont(durationFont, durationSize, generalOutline)
            end
            region:SetTextColor(dtc[1], dtc[2], dtc[3], dtc[4] or 1)
            region:Show()

;(function()
                region:ClearAllPoints()
                region:SetPoint(dAnchor, icon, dAnchor, dox, doy)
                region:SetDrawLayer("OVERLAY", 7)
            end)()
        end

        local function styleCDFontStrings(cd)
            if not cd then return end
            if cd.SetHideCountdownNumbers then
                cd.SetHideCountdownNumbers(cd, false)
            end
            if cd.GetCountdownFontString then
                styleDurationFontString(cd:GetCountdownFontString())
            end
            local regions = { cd:GetRegions() }
            for _, region in ipairs(regions) do
                styleDurationFontString(region)
            end
        end

        styleCDFontStrings(icon.Cooldown)

        if ns.Helpers and ns.Helpers.ApplyFontWithFallback then
            ns.Helpers.ApplyFontWithFallback(icon.DurationText, durationFont, durationSize, generalOutline)
        else
            icon.DurationText:SetFont(durationFont, durationSize, generalOutline)
        end
        icon.DurationText:SetTextColor(dtc[1], dtc[2], dtc[3], dtc[4] or 1)
        icon.DurationText:ClearAllPoints()
        icon.DurationText:SetPoint(dAnchor, icon, dAnchor, dox, doy)
        icon.DurationText:Show()
    elseif hideDurationText then
        local function hideDurationFontString(region)
            if region and region.GetObjectType
               and region:GetObjectType() == "FontString"
               and region.Hide then
                region:Hide()
            end
        end

        local function hideCDFontStrings(cd)
            if not cd then return end
            if cd.SetHideCountdownNumbers then
                cd.SetHideCountdownNumbers(cd, true)
            end
            if cd.GetCountdownFontString then
                hideDurationFontString(cd:GetCountdownFontString())
            end
            local regions = { cd:GetRegions() }
            for _, region in ipairs(regions) do
                hideDurationFontString(region)
            end
        end
        hideCDFontStrings(icon.Cooldown)
        icon.DurationText:Hide()
    end

    local stackSize = rowConfig.stackSize or 14
    local hideStackText = rowConfig.hideStackText
    if stackSize > 0 and not hideStackText then
        local stc = rowConfig.stackTextColor or {1, 1, 1, 1}
        local sAnchor = rowConfig.stackAnchor or "BOTTOMRIGHT"
        local sox = rowConfig.stackOffsetX or 0
        local soy = rowConfig.stackOffsetY or 0

        if ns.Helpers and ns.Helpers.ApplyFontWithFallback then
            ns.Helpers.ApplyFontWithFallback(icon.StackText, stackFont, stackSize, generalOutline)
        else
            icon.StackText:SetFont(stackFont, stackSize, generalOutline)
        end
        icon.StackText:SetTextColor(stc[1], stc[2], stc[3], stc[4] or 1)
        icon.StackText:ClearAllPoints()
        icon.StackText:SetPoint(sAnchor, icon, sAnchor, sox, soy)
        icon.StackText:SetDrawLayer("OVERLAY", 7)

    elseif hideStackText then
        icon.StackText:Hide()
    end

    if icon.AbsorbText then
        if rowConfig.showAbsorbAmount then
            local absorbSize = (durationSize and durationSize > 0) and durationSize or 12
            local atc = rowConfig.durationTextColor or {1, 1, 1, 1}
            if ns.Helpers and ns.Helpers.ApplyFontWithFallback then
                ns.Helpers.ApplyFontWithFallback(icon.AbsorbText, durationFont, absorbSize, generalOutline)
            else
                icon.AbsorbText:SetFont(durationFont, absorbSize, generalOutline)
            end
            icon.AbsorbText:SetTextColor(atc[1], atc[2], atc[3], atc[4] or 1)
            icon.AbsorbText:ClearAllPoints()
            icon.AbsorbText:SetPoint("BOTTOM", icon, "BOTTOM", 0, 0)
            icon.AbsorbText:SetDrawLayer("OVERLAY", 7)
        else
            icon.AbsorbText:SetText("")
            icon.AbsorbText:Hide()
        end
    end

    local opacity = rowConfig.opacity or 1.0
    icon:SetAlpha(opacity)
    icon._rowOpacity = opacity

    local spellOvr = GetIconSpellOverride(icon)
    if spellOvr then
        if spellOvr.iconSizeOverride then
            local ovrSize = spellOvr.iconSizeOverride
            local aspectRatio = rowConfig.aspectRatioCrop or 1.0
            local ovrW = ovrSize
            local ovrH = ovrSize / aspectRatio
            if QUICore and QUICore.PixelRound then
                ovrW = QUICore:PixelRound(ovrW, icon)
                ovrH = QUICore:PixelRound(ovrH, icon)
            end
            icon:SetSize(ovrW, ovrH)
            if icon.Cooldown then
                icon.Cooldown:ClearAllPoints()
                icon.Cooldown:SetAllPoints(icon)
            end
            if icon.Icon then
                icon.Icon:ClearAllPoints()
                icon.Icon:SetAllPoints(icon)
            end
        end

        if spellOvr.hideDurationText == true then
            local function hideDurationForCooldown(cd)
                if not cd then return end
                if cd.SetHideCountdownNumbers then
                    cd.SetHideCountdownNumbers(cd, true)
                end
                local regions = { cd:GetRegions() }
                for _, region in ipairs(regions) do
                    if region and region.GetObjectType and region:GetObjectType() == "FontString" then
                        region:Hide()
                    end
                end
            end
            hideDurationForCooldown(icon.Cooldown)
            icon.DurationText:Hide()
        elseif spellOvr.hideDurationText == false then
            if icon.Cooldown and icon.Cooldown.SetHideCountdownNumbers then
                icon.Cooldown.SetHideCountdownNumbers(icon.Cooldown, false)
            end
            icon.DurationText:Show()
        end

        if spellOvr.customBorderColor and icon.Border and icon.Border:IsShown() then
            local bc = spellOvr.customBorderColor
            icon.Border:SetColorTexture(bc[1] or 0, bc[2] or 0, bc[3] or 0, bc[4] or 1)
        end

        icon._spellOverrideDesaturate = spellOvr.desaturate

        icon._desaturateIgnoreAura = spellOvr.desaturateIgnoreAura or nil
    else
        icon._spellOverrideDesaturate = nil
        icon._desaturateIgnoreAura = nil
    end

    SyncCooldownBling(icon)
end

function GetTrackerSettings(viewerType)
    if Shared and Shared.GetContainerDB then
        local containerDB = Shared.GetContainerDB(viewerType)
        if containerDB then return containerDB end
    end

    local db = GetDB()
    if not db or not viewerType then return nil end
    if (Shared and Shared.IsBuiltinContainerKey and Shared.IsBuiltinContainerKey(viewerType))
        or (Shared and Shared.GetBuiltinContainerEntryKind
            and Shared.GetBuiltinContainerEntryKind(viewerType) ~= nil)
        or GetBuiltinContainerType(viewerType) then
        return db[viewerType]
    end
    return db.containers and db.containers[viewerType] or nil
end

customBarPolicy = ns.CDMIconCustomBarPolicy and ns.CDMIconCustomBarPolicy.Create({
    getSources = function()
        return Sources
    end,
    getSpellData = function()
        return ns.CDMSpellData
    end,
    getGlowLib = function()
        return LCG
    end,
    getTime = function()
        return GetTime()
    end,
    getTrackerSettings = function(viewerType)
        return GetTrackerSettings and GetTrackerSettings(viewerType) or nil
    end,
    isCustomBarContainer = IsCustomBarContainer,
    getCustomBarVisibilityMode = GetCustomBarVisibilityMode,
    resolveMacro = function(entry)
        return ResolveMacro(entry)
    end,
    resolveSpellActiveState = function(spellID, icon, entry)
        return Resolvers and Resolvers.ResolveSpellActiveState
            and Resolvers.ResolveSpellActiveState(spellID, icon, entry)
            or false
    end,
    resolveCooldownActivityState = function(icon, entry, containerDB, now)
        return _resolverRuntimePolicy.ResolveIconCooldownActivityState(icon, entry, containerDB, now)
    end,
    reapplySwipeStyle = function(cooldown, icon)
        return ReapplySwipeStyle(cooldown, icon)
    end,
    isPlayerInCombat = function()
        return UnitAffectingCombat and UnitAffectingCombat("player") or false
    end,
    debugIconEvent = function(...)
        return CDMIcons.DebugIconEvent and CDMIcons.DebugIconEvent(...)
    end,
    after = function(delay, callback)
        if C_Timer and C_Timer.After then
            return C_Timer.After(delay, callback)
        end
        callback()
    end,
})

function _resolverRuntimePolicy.ResolveItemActiveState(itemID, icon, entry)
    return customBarPolicy
        and customBarPolicy:ResolveItemActiveState(itemID, icon, entry)
        or false
end

function _resolverRuntimePolicy.CooldownHasVisualPriority(icon, entry, containerDB, now)
    return customBarPolicy
        and customBarPolicy:CooldownHasVisualPriority(icon, entry, containerDB, now)
        or false
end

function _resolverRuntimePolicy.ComputeCustomBarVisibility(icon, entry, containerDB, now)
    return customBarPolicy
        and customBarPolicy:ComputeVisibility(icon, entry, containerDB, now)
        or {
            baseVisible = true,
            layoutVisible = true,
            renderVisible = true,
            isActive = false,
            isUsable = true,
            isOnCooldown = false,
            rechargeActive = false,
            hasChargesRemaining = false,
            visibilityMode = "always",
        }
end

function _resolverRuntimePolicy.StopCustomBarActiveGlow(icon)
    if customBarPolicy then
        customBarPolicy:StopActiveGlow(icon)
    end
end

function _resolverRuntimePolicy.ApplyCustomBarSwipeStyle(icon, containerDB, cooldownState)
    if customBarPolicy then
        customBarPolicy:ApplySwipeStyle(icon, containerDB, cooldownState)
    end
end

function _resolverRuntimePolicy.ApplyCustomBarActiveState(icon, entry, containerDB)
    if customBarPolicy then
        customBarPolicy:ApplyActiveState(icon, entry, containerDB)
    end
end

function _resolverRuntimePolicy.ApplyCustomBarActiveGlow(icon, containerDB, visibility)
    if customBarPolicy then
        customBarPolicy:ApplyActiveGlow(icon, containerDB, visibility)
    end
end

function _resolverRuntimePolicy.ShouldHideIconStackText(icon, containerDB)
    return stackPolicy and stackPolicy:ShouldHideIconStackText(icon, containerDB) or false
end

function _resolverRuntimePolicy.ShowIconStackText(icon, value, containerDB, reason)
    if stackPolicy then
        stackPolicy:ShowIconStackText(icon, value, containerDB, reason)
    end
end

function _resolverRuntimePolicy.HideIconStackText(icon, reason)
    if stackPolicy then
        stackPolicy:HideIconStackText(icon, reason)
    end
end

local function GetRefreshBatchTime()
    if refreshBatch then
        return refreshBatch:GetTime()
    end
    return GetTime and GetTime() or 0
end

local _showGCDSwipe = false
local _showBuffSwipe = true
local _showCooldownIconAuraPhase = true

function _resolverRuntimePolicy.RefreshSwipeBatchSettings()
    local swipeMod = ns._OwnedSwipe
    local swipeSettings = swipeMod and swipeMod.GetSettings and swipeMod.GetSettings()
    _showGCDSwipe = swipeSettings and swipeSettings.showGCDSwipe or false
    _showBuffSwipe = swipeSettings and (swipeSettings.showBuffSwipe ~= false) or false
    if swipeSettings then
        _showCooldownIconAuraPhase = swipeSettings.showCooldownIconAuraPhase ~= false
    else
        _showCooldownIconAuraPhase = true
    end
end

function _resolverRuntimePolicy.ShouldSkipAuraPhaseForCooldownIcon(icon, entry)
    if not entry then return false end
    if IsAuraEntry(entry) then return false end
    if entry._isCustomEntry == true and entry.kind == "cooldown"
        and (entry.type == nil or entry.type == "spell") then
        return icon and icon._customAuraOverlayPrepared == true
            or _showCooldownIconAuraPhase == false
    end
    return _showCooldownIconAuraPhase == false
end

function _resolverRuntimePolicy.ShouldUseBuffSwipeForIcon(icon, entry)
    if not entry then return false end
    if not _showBuffSwipe then return false end
    if _resolverRuntimePolicy.ShouldSkipAuraPhaseForCooldownIcon(icon, entry) then
        return false
    end
    local settings = ResolveTrackerSettingsNow(entry and entry.viewerType)
    if settings and settings.showOnlyOnCooldown == true then
        return false
    end
    if IsCustomBarContainer(settings) then
        if settings.showActiveState == false then
            return false
        end
    end
    return true
end

function _resolverRuntimePolicy.ResolveIconCooldownActivityState(icon, entry, containerDB, now)
    local runtimeStore = ns.CDMRuntimeStore
    local storedState = runtimeStore and runtimeStore.GetFrameState
        and runtimeStore.GetFrameState(icon)
    local fromResolved = storedState
        and Resolvers
        and Resolvers.ResolveCooldownActivityStateFromResolvedState
        and Resolvers.ResolveCooldownActivityStateFromResolvedState(entry, storedState)
    if fromResolved then
        return fromResolved
    end

    local resolver = Resolvers and Resolvers.ResolveCooldownActivityState
    if not resolver then return nil end
    local options = _resolverRuntimePolicy
    options.useBuffSwipe = _resolverRuntimePolicy.ShouldUseBuffSwipeForIcon(icon, entry)
    options.skipAuraPhase = _resolverRuntimePolicy.ShouldSkipAuraPhaseForCooldownIcon(icon, entry)
    options.showGCDSwipe = IsGCDSwipeEnabled()
    return resolver(icon, entry, containerDB, now, options)
end

local function ClearItemIconInactive(icon, entry, itemID)
    ClearAuraStateForIcon(icon, entry)
    icon._resolvedCooldownMode = "inactive"
    icon._hasCooldownActive = false
    icon._hasRealCooldownActive = false
    ApplyCooldownDesaturation(icon, entry, nil, "inactive")
    _resolverRuntimePolicy.StoreIconRuntimeState(
        icon, "inactive", nil,
        itemID or (entry and (entry.id or entry.spellID)),
        nil, nil, nil, false, false, false, false, false,
        nil)
end

local function UpdateIconCooldownOwned(icon, trustIsOnGCD)
    if not icon or not icon._spellEntry then return end

    local entry = icon._spellEntry
    local stackTextWritesAllowed = CDMIcons.ShouldAllowStackTextWrites and CDMIcons.ShouldAllowStackTextWrites() == true
    local auraCountAppliedThisTick = false
    local preResolvedCooldownState = nil

    local _runtimeSid = entry._runtimeSpellID or entry.spellID or entry.overrideSpellID or entry.id
    if _runtimeSid and not IsAuraEntry(entry) then
        local ovId = QueryOverrideSpell(_runtimeSid)
        if ovId then _runtimeSid = ovId end
    end
    icon._runtimeSpellID = _runtimeSid

    local macroResolvedID, macroResolvedType, macroFallbackTex
    if entry.type == "macro" then
        macroResolvedID, macroResolvedType, macroFallbackTex = ResolveMacro(entry)
        if macroResolvedID and macroResolvedType == "spell" then
            _runtimeSid = macroResolvedID
            icon._runtimeSpellID = macroResolvedID
        end
    end

    do
        if IsAuraEntry(entry) then
            local auraSpellID = _runtimeSid
            if not auraSpellID then
                return
            end

            local r = _resolverRuntimePolicy.ResolveAuraFactsForIcon(
                icon, entry, auraSpellID, true,
                trustIsOnGCD)
            if not r then
                if entry.type == "item" or entry.type == "trinket" or entry.type == "slot" then
                    local _auraNilItemID
                    if entry.type == "slot" or entry.type == "trinket" then
                        _auraNilItemID = Sources and Sources.QueryInventoryItemID
                            and Sources.QueryInventoryItemID("player", entry.id)
                    else
                        _auraNilItemID = (Sources and Sources.QueryBestOwnedItemVariant
                            and Sources.QueryBestOwnedItemVariant(entry.id)) or entry.id
                    end
                    ClearItemIconInactive(icon, entry, _auraNilItemID)
                end
                return
            end
            icon._totemSlot = entry._totemSlot or nil

            if _resolverRuntimePolicy.ResolvedAuraStateIsActive(r) then
                ApplyAuraStateToIcon(icon, entry, auraSpellID, r)
                _resolverRuntimePolicy.UpdateIconAbsorbText(icon, entry, r)

                if r.isTotemInstance then
                    ClearIconStackText(icon)
                else
                    ApplyAuraCountText(icon, r.count, entry.hasCharges, InCombatLockdown())
                end

                if icon.Icon then
                    local mirrored = false
                    if r.isTotemInstance then
                        if r.totemIcon then
                            icon._totemIconCache = r.totemIcon
                        end
                        local totemTex = r.totemIcon or icon._totemIconCache
                        if totemTex then
                            icon._desiredTexture = nil
                            icon.Icon.SetTexture(icon.Icon, totemTex)
                            icon._lastTexture = totemTex
                            mirrored = true
                        end
                    end
                    if not mirrored and not r.isTotemInstance then
                        local auraIcon = r.auraData and r.auraData.icon
                        if auraIcon then
                            icon._desiredTexture = nil
                            icon.Icon.SetTexture(icon.Icon, auraIcon)
                            icon._lastTexture = nil
                            mirrored = true
                        end
                        if not mirrored then
                            local texID = GetSpellTexture(r.resolvedAuraSpellID or auraSpellID)
                            if texID and texID ~= icon._lastTexture then
                                icon.Icon:SetTexture(texID)
                                icon._lastTexture = texID
                            end
                        end
                    end
                end

                ApplyResolvedCooldown(icon, r)
                ReapplySwipeStyle(icon.Cooldown, icon)
                return
            else
                local wasAuraActive = icon._auraActive
                ApplyAuraStateToIcon(icon, entry, auraSpellID, r)
                _resolverRuntimePolicy.UpdateIconAbsorbText(icon, entry, nil)

                if icon.Icon then
                    local baseTex = GetEntryTexture(entry) or GetSpellTexture(auraSpellID)
                    icon._desiredTexture = nil
                    if baseTex and baseTex ~= icon._lastTexture then
                        icon.Icon.SetTexture(icon.Icon, baseTex)
                        icon._lastTexture = baseTex
                    end
                end

                ClearIconStackText(icon)
                if wasAuraActive then
                    ApplyResolvedCooldown(icon, r)
                end
                return
            end
        end
    end

    if entry.type == "macro" then
        local newTex
        if macroResolvedID then
            if macroResolvedType == "item" then
                newTex = QueryItemVisualTexture(macroResolvedID)
            else
                newTex = GetSpellTexture(macroResolvedID)
            end
        else
            newTex = macroFallbackTex
        end
        if newTex and icon.Icon and newTex ~= icon._lastTexture then
            icon.Icon:SetTexture(newTex)
            icon._lastTexture = newTex
            UpdateIconProfessionQuality(icon)
        end
    elseif entry.type == "trinket" or entry.type == "slot" then
        local slotID = entry.id
        local itemID
        if Sources and Sources.QueryInventoryItemID then
            itemID = Sources.QueryInventoryItemID("player", slotID)
        end
        if itemID and icon.Icon then
            RefreshInventoryItemVisuals(icon, entry, itemID)
        end
        if stackTextWritesAllowed then
            _resolverRuntimePolicy.HideIconStackText(icon, "slot-clear")
        end
    elseif entry.type == "item" or entry.type == "consumable" then
        local itemID = GetItemIDForEntry(entry)
        if itemID and entry.type == "item" then
            RefreshItemIconVisuals(icon, entry, itemID)
        end
        if itemID and entry.type == "consumable"
            and icon._lastConsumableSecureItemID ~= itemID then
            UpdateIconSecureAttributes(icon, entry, entry.viewerType)
        end
        if itemID and stackTextWritesAllowed and Sources and Sources.QueryItemCount then
            local containerDB = GetTrackerSettings(entry.viewerType)
            local includeUses = containerDB and containerDB.showItemCharges == true
            local count = Sources.QueryItemCount(itemID, false, includeUses, true)
            local baseCount
            if includeUses then
                baseCount = Sources.QueryItemCount(itemID, false, false, true)
            end
            if issecretvalue and issecretvalue(count) then
                _resolverRuntimePolicy.ShowIconStackText(icon, count, containerDB, "item-count")
            elseif IsSafeNumeric(count) then
                local stackColor = icon._rowConfig and icon._rowConfig.stackTextColor or {1, 1, 1, 1}
                local numericCount = count
                if numericCount > 1 then
                    if icon.StackText.SetTextColor then
                        icon.StackText:SetTextColor(stackColor[1], stackColor[2], stackColor[3], stackColor[4] or 1)
                    end
                    _resolverRuntimePolicy.ShowIconStackText(icon, tostring(numericCount), containerDB, "item-count")
                elseif numericCount == 1 then
                    _resolverRuntimePolicy.HideIconStackText(icon, "item-count-one")
                elseif includeUses
                    and (issecretvalue and issecretvalue(baseCount)
                        or (IsSafeNumeric(baseCount) and baseCount > 0)) then
                    _resolverRuntimePolicy.HideIconStackText(icon, "item-count-no-uses")
                else
                    if icon.StackText.SetTextColor then
                        icon.StackText:SetTextColor((stackColor[1] or 1) * 0.5, (stackColor[2] or 1) * 0.5, (stackColor[3] or 1) * 0.5, stackColor[4] or 1)
                    end
                    _resolverRuntimePolicy.ShowIconStackText(icon, "0", containerDB, "item-count-zero")
                end
            elseif includeUses
                and (issecretvalue and issecretvalue(baseCount)
                    or (IsSafeNumeric(baseCount) and baseCount > 0)) then
                _resolverRuntimePolicy.HideIconStackText(icon, "item-count-no-uses")
            else
                _resolverRuntimePolicy.ShowIconStackText(icon, "0", containerDB, "item-count-fallback")
            end
        elseif stackTextWritesAllowed then
            _resolverRuntimePolicy.HideIconStackText(icon, "item-count-missing-item")
        end
    else
        local _chargedAuraActive = false
        local _chargedTotemTexture = nil
        local useBuffSwipe = _resolverRuntimePolicy.ShouldUseBuffSwipeForIcon(icon, entry)
        if useBuffSwipe then
            local _cBaseID = _runtimeSid
            local r = _resolverRuntimePolicy.ResolveAuraFactsForIcon(
                icon, entry, _cBaseID, true, trustIsOnGCD)
            preResolvedCooldownState = r
            if _resolverRuntimePolicy.ResolvedAuraStateIsActive(r) then
                ApplyAuraStateToIcon(icon, entry, _cBaseID, r)
                if IsTotemSlotEntry(entry) then
                    icon._isTotemInstance = true
                    if r.totemIcon then
                        icon._totemIconCache = r.totemIcon
                    end
                    _chargedTotemTexture = r.totemIcon or icon._totemIconCache
                    icon.StackText:SetText("")
                    icon.StackText:Hide()
                else
                    icon._isTotemInstance = nil
                end
                if icon.Cooldown and r.durObj then
                    _chargedAuraActive = true
                    ReapplySwipeStyle(icon.Cooldown, icon)
                end
                if not entry.hasCharges and not IsTotemSlotEntry(entry) then
                    local count = r.count
                    auraCountAppliedThisTick = count and count.shown == true or false
                    ApplyAuraCountText(icon, r.count, false, InCombatLockdown())
                end
            elseif r then
                local wasAuraActive = icon._auraActive
                ApplyAuraStateToIcon(icon, entry, _cBaseID, r)
                if wasAuraActive and icon.Cooldown then
                    ReapplySwipeStyle(icon.Cooldown, icon)
                end
            end
        elseif icon._auraActive then
            ClearAuraStateForIcon(icon, entry)
            if icon.Cooldown then ReapplySwipeStyle(icon.Cooldown, icon) end
        end

        if icon.Icon and _chargedAuraActive and _chargedTotemTexture then
            icon._desiredTexture = nil
            icon.Icon.SetTexture(icon.Icon, _chargedTotemTexture)
            icon._lastTexture = _chargedTotemTexture
        elseif icon.Icon and not entry.isAura then
            local texID = GetSpellTexture(_runtimeSid)
            if texID and icon._desiredTexture ~= texID then
                icon._desiredTexture = texID
                icon.Icon.SetTexture(icon.Icon, texID)
            end
        elseif icon.Icon then
            icon._desiredTexture = nil
        end
    end


    local resolvedApplied = ApplyResolvedCooldown(icon, preResolvedCooldownState, trustIsOnGCD) == true
    local resolvedState = ns.CDMRuntimeStore and ns.CDMRuntimeStore.GetFrameState
        and ns.CDMRuntimeStore.GetFrameState(icon) or nil
    local startTime = resolvedState and resolvedState.start
    local duration = resolvedState and resolvedState.duration
    local durObj = resolvedState and resolvedState.durObj
    local resolvedMode = resolvedState and resolvedState.mode or icon._resolvedCooldownMode
    local resolvedActive = resolvedState and resolvedState.active == true
        or icon._hasCooldownActive == true
    local runtimeHasCharges = entry.hasCharges == true
        or (resolvedState and resolvedState.hasCharges == true)

    if _G.QUI_CDM_ICON_DEBUG and CDMIcons.DebugIconEvent then
        CDMIcons.DebugIconEvent(icon, "resolve",
            "sid=", tostring(_runtimeSid),
            "mode=", tostring(resolvedMode),
            "start=", tostring(startTime),
            "duration=", tostring(duration),
            "durObj=", type(durObj) ~= "nil" and "yes" or "no",
            "active=", tostring(resolvedActive),
            "hasCharges=", tostring(runtimeHasCharges),
            "entryHasCharges=", tostring(entry.hasCharges),
            "kind=", tostring(entry.kind),
            "type=", tostring(entry.type))
    end

    local hasSafeStart = IsSafeNumeric(startTime)
    local hasSafeDuration = IsSafeNumeric(duration)
    if hasSafeDuration then
        icon._lastDuration = duration
    end
    if hasSafeStart then
        icon._lastStart = startTime
    end
    if hasSafeDuration and duration == 0 then
        icon._lastStart = 0
        icon._lastDuration = 0
    end
    if not startTime and not duration then
        icon._lastStart = 0
        icon._lastDuration = 0
    end

    if icon.Cooldown then
        local realCooldownActive = icon._hasCooldownActive == true
            and _resolverRuntimePolicy.IsRealCooldownDurationMode(resolvedMode)
        if _G.QUI_CDM_ICON_DEBUG and CDMIcons.DebugIconEvent then
            CDMIcons.DebugIconEvent(icon, "classify",
                "real=", tostring(realCooldownActive),
                "gcdOnly=", tostring(resolvedMode == "gcd-only"),
                "resolvedActive=", tostring(resolvedActive),
                "durObj=", type(durObj) ~= "nil" and "yes" or "no")
        end

        local prevGCD = icon._wasShowingGCDSwipe or false
        local curGCD = icon._showingGCDSwipe or false
        local prevActive = icon._wasResolvedCooldownActive
        local curActive = icon._hasCooldownActive == true
        if resolvedApplied or prevGCD ~= curGCD or prevActive ~= curActive then
            icon._wasShowingGCDSwipe = curGCD
            icon._wasResolvedCooldownActive = curActive
            ReapplySwipeStyle(icon.Cooldown, icon)
        end

        if realCooldownActive and icon._usabilityTinted then
            icon.Icon:SetVertexColor(1, 1, 1, 1)
            icon._usabilityTinted = nil
        end
    end

    do
        local containerDB = GetTrackerSettings(entry.viewerType)
        if IsCustomBarContainer(containerDB) then
            _resolverRuntimePolicy.ApplyCustomBarActiveState(icon, entry, containerDB)
        else
            icon._customBarActive = nil
            _resolverRuntimePolicy.StopCustomBarActiveGlow(icon)
        end
    end

    if resolvedApplied
        and icon._hasCooldownActive == true
        and icon._resolvedCooldownMode ~= "inactive"
        and icon.Cooldown.Show then
        icon.Cooldown:Show()
    end

    local _cachedChargeInfo = nil
    local _cachedChargeInfoQueried = false

    local _stackTextResolved = false
    local _stackVal
    local _stackSource

    if stackTextWritesAllowed and entry.type == "spell" and _resolverRuntimePolicy.ResolveIconStackText then
        _stackVal, _stackSource = _resolverRuntimePolicy.ResolveIconStackText(icon)
        _stackTextResolved = true
    end

    local _chargeCountForwarded = false
    if stackTextWritesAllowed and entry.type == "spell" then
        local chargeQueryID = _runtimeSid
        local baseSid = entry.spellID or entry.id
        if chargeQueryID and not _cachedChargeInfoQueried then
            _cachedChargeInfo = QueryCharges(chargeQueryID)
            _cachedChargeInfoQueried = true
        end
        local ci = _cachedChargeInfo
        local ciMax = ci and ci.maxCharges
        local ciMaxIsMulti = IsSafeNumeric(ciMax) and ciMax > 1
        if (not ciMaxIsMulti)
            and baseSid
            and baseSid ~= chargeQueryID then
            local bci = QueryCharges(baseSid)
            local bciMax = bci and bci.maxCharges
            if IsSafeNumeric(bciMax) and bciMax > 1 then
                ci = bci
                ciMax = bciMax
                ciMaxIsMulti = true
                chargeQueryID = baseSid
                if _G.QUI_CDM_CHARGE_DEBUG then
                    ChargeDebug(entry.name, "FWD base fallback: baseSid=", baseSid,
                        "maxCharges=", bciMax, "currentCharges=", bci.currentCharges)
                end
            end
        end
        if (not ciMaxIsMulti)
            and entry.overrideSpellID
            and entry.overrideSpellID ~= chargeQueryID
            and entry.overrideSpellID ~= baseSid then
            local oci = QueryCharges(entry.overrideSpellID)
            local ociMax = oci and oci.maxCharges
            if IsSafeNumeric(ociMax) and ociMax > 1 then
                ci = oci
                ciMax = ociMax
                ciMaxIsMulti = true
                chargeQueryID = entry.overrideSpellID
                if _G.QUI_CDM_CHARGE_DEBUG then
                    ChargeDebug(entry.name, "FWD override fallback: overrideSpellID=", entry.overrideSpellID,
                        "maxCharges=", ociMax, "currentCharges=", oci.currentCharges)
                end
            end
        end
        if ci and (ciMaxIsMulti or runtimeHasCharges) then
            local ccc = ci.currentCharges
            local cccIsSecret = issecretvalue and issecretvalue(ccc)
            if _G.QUI_CDM_CHARGE_DEBUG then
                local _dbgCccSource = (cccIsSecret or ccc ~= nil) and "api" or nil
                ChargeDebug(entry.name, "FWD path: baseSid=", baseSid,
                    "runtimeSid=", _runtimeSid,
                    "chargeQueryID=", chargeQueryID,
                    "maxCharges=", ciMax, "currentCharges=", ci.currentCharges,
                    "ccc=", ccc, "cccSource=", _dbgCccSource or "nil",
                    "hasCharges=", runtimeHasCharges,
                    "entryHasCharges=", entry.hasCharges,
                    "overrideSpellID=", entry.overrideSpellID)
            end
            if (cccIsSecret or ccc ~= nil) and stackTextWritesAllowed then
                _resolverRuntimePolicy.ShowIconStackText(icon, ccc, GetTrackerSettings(entry.viewerType), "fwd-charge-count")
                _chargeCountForwarded = true
            end
        end
    end

    if _G.QUI_CDM_CHARGE_DEBUG and _chargeCountForwarded then
        ChargeDebug(entry.name, "SKIP API path: chargeCountForwarded=", _chargeCountForwarded)
    end
    if not _chargeCountForwarded and stackTextWritesAllowed and entry.type == "spell" then
            local spellID = _runtimeSid
            local stackVal = _stackVal
            local stackSource = _stackSource

            if not _stackTextResolved and _resolverRuntimePolicy.ResolveIconStackText then
                stackVal, stackSource = _resolverRuntimePolicy.ResolveIconStackText(icon)
            end

            local cachedMaxCharges = _cachedChargeInfo and _cachedChargeInfo.maxCharges
            local isMultiCharge = IsSafeNumeric(cachedMaxCharges) and cachedMaxCharges > 1

            if _resolverRuntimePolicy.ValueIsMissing(stackVal)
                and (isMultiCharge or runtimeHasCharges) then
                local ccc = _cachedChargeInfo and _cachedChargeInfo.currentCharges
                local cccIsSecret = issecretvalue and issecretvalue(ccc)
                if cccIsSecret or ccc ~= nil then
                    stackVal = ccc
                    stackSource = "spell-charge-count"
                elseif spellID then
                    stackVal = QueryDisplayCount(spellID)
                    if _resolverRuntimePolicy.ValueIsPresent(stackVal) then
                        stackSource = "spell-display-count"
                    end
                end
                if _G.QUI_CDM_CHARGE_DEBUG then
                    local dbgChargeInfo = _cachedChargeInfo or {}
                    ChargeDebug(entry.name, "API path: spellID=", spellID,
                        "maxCharges=", dbgChargeInfo.maxCharges,
                        "currentCharges=", dbgChargeInfo.currentCharges,
                        "displayCount=", stackVal, "isMultiCharge=", isMultiCharge)
                end
            elseif _resolverRuntimePolicy.ValueIsMissing(stackVal) then
                if _G.QUI_CDM_CHARGE_DEBUG then
                    ChargeDebug(entry.name, "no stack text: spellID=", spellID,
                        "isMultiCharge=", tostring(isMultiCharge))
                end
            end

            if _resolverRuntimePolicy.ValueIsPresent(stackVal) then
                if isMultiCharge then
                    _resolverRuntimePolicy.ShowIconStackText(icon, stackVal, GetTrackerSettings(entry.viewerType), "api-charge-count")
                else
                    local displayText
                    if issecretvalue and issecretvalue(stackVal) then
                        displayText = stackVal
                    elseif type(stackVal) == "number" then
                        if stackSource == "ChargeCount" or stackSource == "spell-charge-count" then
                            displayText = tostring(stackVal)
                        else
                            displayText = C_StringUtil.TruncateWhenZero(stackVal)
                        end
                    else
                        displayText = stackVal
                    end
                    if HookTextHasDisplay(displayText) then
                        _resolverRuntimePolicy.ShowIconStackText(icon, displayText, GetTrackerSettings(entry.viewerType), stackSource or "api-aura-stack")
                    else
                        _resolverRuntimePolicy.HideIconStackText(icon, "api-aura-stack-empty")
                    end
                end
            elseif not InCombatLockdown() and not runtimeHasCharges then
                _resolverRuntimePolicy.HideIconStackText(icon, "api-stack-nil")
            end
        elseif stackTextWritesAllowed and not _chargeCountForwarded
            and (entry.type == "trinket" or entry.type == "slot") then
            local stackVal
            local stackSource
            if resolvedMode == "aura" and icon._auraActive == true then
                if resolvedState and resolvedState.countShown == true then
                    stackVal = resolvedState.countSinkText
                    if _resolverRuntimePolicy.ValueIsMissing(stackVal) then
                        stackVal = resolvedState.countValue
                    end
                    stackSource = resolvedState.countSource
                end

            end

            if _resolverRuntimePolicy.ValueIsPresent(stackVal) then
                local displayText
                if issecretvalue and issecretvalue(stackVal) then
                    displayText = stackVal
                elseif type(stackVal) == "number" then
                    displayText = C_StringUtil.TruncateWhenZero(stackVal)
                else
                    displayText = stackVal
                end
                local hasText = HookTextHasDisplay(displayText)
                if hasText then
                    _resolverRuntimePolicy.ShowIconStackText(icon, displayText, GetTrackerSettings(entry.viewerType), stackSource or "item-aura-stack")
                else
                    _resolverRuntimePolicy.HideIconStackText(icon, "item-aura-stack-empty")
                end
            elseif not InCombatLockdown() then
                _resolverRuntimePolicy.HideIconStackText(icon, "item-aura-stack-nil")
            end
        elseif stackTextWritesAllowed and not _chargeCountForwarded
            and entry.type ~= "item" and entry.type ~= "consumable" then
            local stackVal = GetSpellCountForEntry(_runtimeSid, entry, icon)
            if _resolverRuntimePolicy.ValueIsPresent(stackVal) then
                local displayText
                if issecretvalue and issecretvalue(stackVal) then
                    displayText = stackVal
                elseif type(stackVal) == "number" then
                    displayText = C_StringUtil.TruncateWhenZero(stackVal)
                else
                    displayText = stackVal
                end
                local hasText = HookTextHasDisplay(displayText)
                if hasText then
                    _resolverRuntimePolicy.ShowIconStackText(icon, displayText, GetTrackerSettings(entry.viewerType), "harvested-aura-stack")
                else
                    _resolverRuntimePolicy.HideIconStackText(icon, "harvested-aura-stack-empty")
                end
            elseif not InCombatLockdown() then
                _resolverRuntimePolicy.HideIconStackText(icon, "harvested-stack-nil")
            end
    end

    if icon._lastVisualState == "unusable"
       and not icon._usabilityTinted
       and not _resolverRuntimePolicy.CooldownHasVisualPriority(icon, entry, GetTrackerSettings(entry.viewerType), GetRefreshBatchTime()) then
        icon.Icon:SetVertexColor(0.4, 0.4, 0.4, 1)
        icon._usabilityTinted = true
    end
end

UpdateIconCooldown = function(icon, trustIsOnGCD)
    if icon and icon._spellEntry and icon._spellEntry._useManagedAura then return end
    return UpdateIconCooldownOwned(icon, trustIsOnGCD)
end

local function IsCustomBarEntryUsableOnCurrentClass(entry, viewerType)
    if type(entry) ~= "table" then return true end
    if entry.type ~= "spell" then return true end
    if type(entry.id) ~= "number" then return true end
    local spellData = ns.CDMSpellData
    if spellData and type(spellData.IsEntryApplicableForContainer) == "function"
        and spellData:IsEntryApplicableForContainer(viewerType, entry) ~= true then
        return false
    end
    if spellData and type(spellData.IsEntryDormantForContainer) == "function" then
        return spellData:IsEntryDormantForContainer(viewerType, entry) ~= true
    end
    if entry.kind == "aura" then return true end
    if not spellData or type(spellData.IsSpellKnown) ~= "function" then
        return true
    end
    return spellData:IsSpellKnown(entry.id) == true
end

local function BuildSpellEntryFromCustom(entry, idx, viewerType)
    if type(entry) ~= "table" or entry.id == nil then return nil end
    local rules
    if entry.talentConditions ~= nil then
        rules = ns.CDMTalentConditions.ForEntry(viewerType, entry)
        if not ns.CDMTalentConditions.Matches(rules) then return nil end
    end
    local isSpellType = (entry.type ~= "item" and entry.type ~= "trinket"
        and entry.type ~= "slot" and entry.type ~= "consumable")
    local kind = entry.kind
    if not (kind == "aura" or kind == "cooldown") then
        if not isSpellType then
            kind = "cooldown"
        else
            local impliedKind = Shared and Shared.GetContainerEntryKind
                and Shared.GetContainerEntryKind(viewerType)
                or GetBuiltinContainerEntryKind(viewerType)
            if impliedKind then
                kind = impliedKind
            else
                local CDMSpellData = ns.CDMSpellData
                kind = (CDMSpellData and CDMSpellData.ResolveEntryKind
                    and CDMSpellData.ResolveEntryKind(entry, viewerType)) or "cooldown"
            end
        end
    end
    local isAuraEntry = (kind == "aura")
    local auraRuns = ns.CDMCustomAuraRuns
    local spellData = ns.CDMSpellData
    local selfAura
    if isAuraEntry and spellData and spellData.IsSelfAuraSpell then
        selfAura = spellData:IsSelfAuraSpell(entry.id)
    end
    local itemID = (entry.type == "item")
        and ((Sources and Sources.QueryBestOwnedItemVariant
            and Sources.QueryBestOwnedItemVariant(entry.id)) or entry.id)
        or nil
    local spellEntry = {
        spellID = isSpellType and entry.id or nil,
        overrideSpellID = isSpellType and entry.id or nil,
        name = "",
        isAura = isAuraEntry or false,
        kind = kind,
        layoutIndex = 99000 + (idx or 0),
        viewerType = viewerType,
        type = entry.type,
        id = itemID or entry.id,
        itemID = itemID,
        _isCustomEntry = true,
        _sourceSpecID = entry._sourceSpecID,
        _isTotemInstance = entry._isTotemInstance,
        _totemSlot = entry._totemSlot or entry.totemSlot,
        source = entry.source,
        displayMode = entry.displayMode,
        auraUnit = entry.auraUnit,
        auraFilter = entry.auraFilter,
        quiAlerts = entry.quiAlerts,
        _alertSource = entry.quiAlerts and not isAuraEntry and entry or nil,
        talentConditions = rules,
        linkedSpellID = entry.linkedSpellID,
        linkedSpellIDs = entry.linkedSpellIDs,
        _selfAura = selfAura,
    }
    if entry.type == "macro" then
        spellEntry.macroName = entry.macroName
        spellEntry.name = entry.macroName or ""
        local resolvedID = ResolveMacro(spellEntry)
        if resolvedID then
            spellEntry.spellID = resolvedID
            spellEntry.overrideSpellID = resolvedID
        end
    elseif entry.type == "trinket" or entry.type == "slot" then
        local itemID = Sources and Sources.QueryInventoryItemID and Sources.QueryInventoryItemID("player", entry.id)
        if itemID then
            local itemName = Sources and Sources.QueryItemNameByID and Sources.QueryItemNameByID(itemID)
            spellEntry.name = itemName or ""
        end
    elseif entry.type == "item" then
        local itemName = Sources and Sources.QueryItemNameByID and Sources.QueryItemNameByID(spellEntry.id)
        spellEntry.name = itemName or ""
    else
        local storedName = entry.name
        if type(storedName) == "string" and storedName ~= "" then
            spellEntry.name = storedName
        else
            spellEntry.name = GetCachedSpellName(entry.id) or ""
        end
    end
    local auraOnlyItem = not isSpellType and spellEntry.displayMode == "auraOnly"
        and not IsBuiltinCooldownContainerKey(viewerType)
    local managedAuraRoute = (isAuraEntry or auraOnlyItem)
        and not spellEntry._isTotemInstance
        and auraRuns and auraRuns.ResolveRoute and auraRuns.ResolveRoute(spellEntry)
    spellEntry._managedAuraRoute = managedAuraRoute
    spellEntry._useManagedAura = managedAuraRoute and true or nil
    if _G.QUI_CDM_ICON_DEBUG and CDMIcons.DebugEntryBuild then
        CDMIcons.DebugEntryBuild(entry, spellEntry, viewerType)
    end
    return spellEntry
end

function CDMIcons.ResolveCustomSpellEntries(viewerType)
    if not IsBuiltinCooldownContainerKey(viewerType) then return {} end
    local customData = GetCustomData(viewerType)
    if not (customData and customData.enabled and customData.entries) then return {} end
    local out = {}
    for idx, entry in ipairs(customData.entries) do
        if entry.enabled ~= false then
            local spellEntry = BuildSpellEntryFromCustom(entry, idx, viewerType)
            if spellEntry then
                out[#out + 1] = spellEntry
            end
        end
    end
    return out
end

function CDMIcons.ResolveCustomContainerEntries(viewerType)
    local settings = GetTrackerSettings(viewerType)
    if not settings then return {} end
    local entries = settings.specSpecific and ns.CDMSpellData
        and ns.CDMSpellData.GetSpecEntries and ns.CDMSpellData:GetSpecEntries(viewerType)
    if type(entries) ~= "table" then entries = settings.entries end
    local out = {}
    for idx, entry in ipairs(entries or {}) do
        if entry.enabled ~= false and IsCustomBarEntryUsableOnCurrentClass(entry, viewerType) then
            local resolved = BuildSpellEntryFromCustom(entry, idx, viewerType)
            if resolved then out[#out + 1] = resolved end
        end
    end
    return out
end

local function AppendSignaturePart(parts, value)
    parts[#parts + 1] = tostring(value == nil and "" or value)
end

local function AppendEntrySignature(parts, prefix, entry, idx)
    AppendSignaturePart(parts, prefix)
    AppendSignaturePart(parts, idx)
    if type(entry) ~= "table" then
        AppendSignaturePart(parts, "nil")
        return
    end
    AppendSignaturePart(parts, entry.type or "spell")
    AppendSignaturePart(parts, entry.kind)
    AppendSignaturePart(parts, entry.id)
    AppendSignaturePart(parts, entry.spellID)
    AppendSignaturePart(parts, entry.overrideSpellID)
    AppendSignaturePart(parts, entry.source)
    if entry.talentConditions ~= nil then
        -- Rules are replaced atomically. Rebind pooled icons on profile or
        -- rule changes, including changes between two passing rules.
        AppendSignaturePart(parts, entry.talentConditions)
        AppendSignaturePart(parts, ns.CDMTalentConditions.Matches(entry.talentConditions))
    end
    AppendSignaturePart(parts, "linked")
    local linkedSpellIDs = entry.linkedSpellIDs
    if type(linkedSpellIDs) == "table" then
        AppendSignaturePart(parts, #linkedSpellIDs)
        for linkedIdx, linkedID in ipairs(linkedSpellIDs) do
            AppendSignaturePart(parts, linkedIdx)
            if issecretvalue and issecretvalue(linkedID) then
                AppendSignaturePart(parts, "secret")
            else
                AppendSignaturePart(parts, linkedID)
            end
        end
    else
        AppendSignaturePart(parts, "none")
    end
    AppendSignaturePart(parts, entry.isAura and 1 or 0)
    AppendSignaturePart(parts, entry.enabled == false and 0 or 1)
    AppendSignaturePart(parts, entry.position)
    AppendSignaturePart(parts, entry.row)
    AppendSignaturePart(parts, entry._assignedRow)
    AppendSignaturePart(parts, entry._instanceKey)
    AppendSignaturePart(parts, entry._sourceSpecID)
end

local function AppendEntryListSignature(parts, prefix, list)
    if type(list) ~= "table" then
        AppendSignaturePart(parts, prefix)
        AppendSignaturePart(parts, "none")
        return
    end
    AppendSignaturePart(parts, prefix)
    AppendSignaturePart(parts, #list)
    for idx, entry in ipairs(list) do
        AppendEntrySignature(parts, prefix, entry, idx)
    end
end

local function BuildIconListSignature(viewerType, container, spellData)
    local parts = {}
    AppendSignaturePart(parts, viewerType)
    AppendEntryListSignature(parts, "harvested", spellData)

    local ncdm = ns.Addon and ns.Addon.db and ns.Addon.db.profile and ns.Addon.db.profile.ncdm
    local cDB = ncdm and ncdm.containers and ncdm.containers[viewerType]
    if cDB and cDB.builtIn == false then
        AppendSignaturePart(parts, "container")
        AppendSignaturePart(parts, cDB.specSpecific and 1 or 0)
        local entryList
        if cDB.specSpecific and ns.CDMSpellData and ns.CDMSpellData.GetSpecEntries then
            entryList = ns.CDMSpellData:GetSpecEntries(viewerType)
        end
        if type(entryList) ~= "table" then
            entryList = cDB.entries
        end
        AppendEntryListSignature(parts, "containerEntries", entryList)
        if type(entryList) == "table" then
            local spellDataAPI = ns.CDMSpellData
            local AuraRuntime = ns.CDMAuraRuntime
            for idx, entry in ipairs(entryList) do
                AppendSignaturePart(parts, "AppendCustomRuntimeEntrySignature")
                AppendSignaturePart(parts, idx)
                if type(entry) ~= "table" then
                    AppendSignaturePart(parts, "nil")
                else
                    local resolvedKind = entry.kind
                    if not (resolvedKind == "aura" or resolvedKind == "cooldown") then
                        resolvedKind = spellDataAPI and spellDataAPI.ResolveEntryKind
                            and spellDataAPI.ResolveEntryKind(entry, viewerType)
                            or ""
                    end
                    AppendSignaturePart(parts, resolvedKind)

                    local selfAura = resolvedKind == "aura"
                        and spellDataAPI
                        and spellDataAPI.IsSelfAuraSpell
                        and spellDataAPI:IsSelfAuraSpell(entry.id)
                    AppendSignaturePart(parts, "selfAura")
                    AppendSignaturePart(parts, selfAura == nil and "" or (selfAura and 1 or 0))

                    local mappedID, remapped
                    if AuraRuntime and AuraRuntime.ResolveAbilityAuraSpellID then
                        mappedID, remapped = AuraRuntime.ResolveAbilityAuraSpellID(entry.id)
                    end
                    if issecretvalue and issecretvalue(mappedID) then
                        AppendSignaturePart(parts, "secret")
                    else
                        AppendSignaturePart(parts, mappedID)
                    end
                    AppendSignaturePart(parts, remapped and 1 or 0)

                    local auraIDs = spellDataAPI and spellDataAPI.GetAuraIDsForSpell
                        and spellDataAPI:GetAuraIDsForSpell(entry.id)
                    AppendSignaturePart(parts, "runtimeAuraIDs")
                    if type(auraIDs) == "table" then
                        AppendSignaturePart(parts, #auraIDs)
                        for auraIdx, auraID in ipairs(auraIDs) do
                            AppendSignaturePart(parts, auraIdx)
                            if issecretvalue and issecretvalue(auraID) then
                                AppendSignaturePart(parts, "secret")
                            else
                                AppendSignaturePart(parts, auraID)
                            end
                        end
                    else
                        AppendSignaturePart(parts, "none")
                    end
                end
            end
        end
        local specID = GetSpecialization and GetSpecialization()
        AppendSignaturePart(parts, "spec")
        AppendSignaturePart(parts, specID or "")
    end

    if IsBuiltinCooldownContainerKey(viewerType) then
        local customData = GetCustomData(viewerType)
        AppendSignaturePart(parts, "legacyCustom")
        AppendSignaturePart(parts, customData and customData.enabled and 1 or 0)
        AppendSignaturePart(parts, customData and customData.placement or "")
        AppendEntryListSignature(parts, "legacyEntries", customData and customData.entries)
    end

    return table.concat(parts, "|")
end

local function PoolMatchesContainer(pool, container)
    if not pool or not container or #pool == 0 then return false end
    for _, icon in ipairs(pool) do
        if icon and icon.GetParent and icon:GetParent() ~= container then
            return false
        end
    end
    return true
end

local _customPositionedScratch = {}
local _customUnpositionedScratch = {}

function CDMIcons:BuildIcons(viewerType, container, reuseOnly)
    if not container then return {} end

    local spellData = ns.CDMSpellData and ns.CDMSpellData:GetSpellList(viewerType) or {}
    local clickViewerDB = GetTrackerSettings and GetTrackerSettings(viewerType)
    local auraRuns = ns.CDMCustomAuraRuns
    local layoutRestricted = auraRuns
        and auraRuns.ShouldUseSettings(clickViewerDB, viewerType)
        and auraRuns.HasAuraEntries(clickViewerDB, viewerType)
        or false
    local signature = BuildIconListSignature(viewerType, container, spellData)
        .. "|layoutRestricted:" .. tostring(layoutRestricted)
    local pool = Factory:GetIconPool(viewerType)
    local clickable = (clickViewerDB and clickViewerDB.clickableIcons) and true or false
    local reusePool = pool
        and container._lastBuildSignature == signature
        and container._lastBuildPool == pool
        and PoolMatchesContainer(pool, container)
    if reuseOnly and not reusePool then return nil end

    if not reusePool then
        pool = Factory:ClearPool(viewerType)
        pool = Factory:EnsurePool(viewerType)

        for _, entry in ipairs(spellData) do
            local icon = Factory:AcquireIcon(container, entry, clickable, layoutRestricted)
            pool[#pool + 1] = icon
        end

        do
            local ncdm = ns.Addon and ns.Addon.db and ns.Addon.db.profile and ns.Addon.db.profile.ncdm
            local cDB = ncdm and ncdm.containers and ncdm.containers[viewerType]
            if cDB and cDB.builtIn == false then
                local entryList
                if cDB.specSpecific and ns.CDMSpellData and ns.CDMSpellData.GetSpecEntries then
                    entryList = ns.CDMSpellData:GetSpecEntries(viewerType)
                end
                if type(entryList) ~= "table" then
                    entryList = cDB.entries
                end
                if type(entryList) == "table" then
                    for idx, entry in ipairs(entryList) do
                        if entry and entry.enabled ~= false
                            and IsCustomBarEntryUsableOnCurrentClass(entry, viewerType) then
                            local spellEntry = BuildSpellEntryFromCustom(entry, idx, viewerType)
                            if spellEntry then
                                local icon = Factory:AcquireIcon(container, spellEntry, clickable, layoutRestricted)
                                pool[#pool + 1] = icon
                            end
                        end
                    end
                end
            end
        end

        if IsBuiltinCooldownContainerKey(viewerType) then
            local customData = GetCustomData(viewerType)
            if customData and customData.enabled and customData.entries then
                local placement = customData.placement or "after"

                local positioned = _customPositionedScratch
                local unpositioned = _customUnpositionedScratch
                wipe(positioned)
                wipe(unpositioned)
                for idx, entry in ipairs(customData.entries) do
                    if entry.enabled ~= false then
                        local spellEntry = BuildSpellEntryFromCustom(entry, idx, viewerType)
                        if spellEntry then
                            if entry.position and entry.position > 0 then
                                positioned[#positioned + 1] = { entry = spellEntry, position = entry.position, origIndex = idx }
                            else
                                unpositioned[#unpositioned + 1] = spellEntry
                            end
                        end
                    end
                end

                if #unpositioned > 0 then
                    if placement == "before" then
                        local prefixCount = #unpositioned
                        for i = #pool, 1, -1 do
                            pool[i + prefixCount] = pool[i]
                        end
                        for i, entry in ipairs(unpositioned) do
                            pool[i] = Factory:AcquireIcon(container, entry, clickable, layoutRestricted)
                        end
                    else
                        for _, entry in ipairs(unpositioned) do
                            local icon = Factory:AcquireIcon(container, entry, clickable, layoutRestricted)
                            pool[#pool + 1] = icon
                        end
                    end
                end

                table.sort(positioned, function(a, b)
                    if a.position ~= b.position then return a.position > b.position end
                    return a.origIndex < b.origIndex
                end)
                for _, item in ipairs(positioned) do
                    local icon = Factory:AcquireIcon(container, item.entry, clickable, layoutRestricted)
                    local insertAt = math.min(item.position, #pool + 1)
                    table.insert(pool, insertAt, icon)
                end
                wipe(positioned)
                wipe(unpositioned)
            end
        end
    end

    container._lastBuildSignature = signature
    container._lastBuildPool = pool

    for _, icon in ipairs(pool) do
        local entry = icon._spellEntry
        if entry then
            local containerDB = GetTrackerSettings(entry.viewerType)
            local tooltipContext = containerDB and containerDB.tooltipContext
            if IsCustomBarContainer(containerDB) then
                tooltipContext = tooltipContext or "customTrackers"
            end
            icon._quiTooltipContext = tooltipContext or "cdm"
            icon.__quiTooltipContext = icon._quiTooltipContext
            icon.__customTrackerIcon = icon._quiTooltipContext == "customTrackers" or nil

            local addonCD = icon.Cooldown
            if addonCD then
                addonCD:SetDrawSwipe(true)
                addonCD:SetHideCountdownNumbers(false)
                addonCD:SetSwipeTexture("Interface\\Buttons\\WHITE8X8")
                addonCD:SetSwipeColor(0, 0, 0, 0.8)
                addonCD:Show()
            end
            if IsAuraEntry(entry) then
                icon._auraActive = false
                icon._auraUnit = nil
            end
        end
    end

    for _, icon in ipairs(pool) do
        local entry = icon._spellEntry
        if entry and entry.viewerType == "buff" then
            icon._auraActive = false
            icon._auraUnit = nil
        end
    end

    if reusePool then
        for _, icon in ipairs(pool) do
            local entry = icon._spellEntry
            if entry and entry.viewerType ~= "buff" then
                UpdateIconSecureAttributes(icon, entry, entry.viewerType or viewerType)
            end
        end
    else
        for _, icon in ipairs(pool) do
            if icon._pendingSecureUpdate then
                local entry = icon._spellEntry
                if entry and entry.viewerType ~= "buff" then
                    UpdateIconSecureAttributes(icon, entry, entry.viewerType or viewerType)
                end
            end
        end
    end

    iconPools[viewerType] = pool

    self:UpdateCooldownsForType(viewerType)

    return pool
end

local visibilityPolicy = ns.CDMIconVisibilityPolicy and ns.CDMIconVisibilityPolicy.Create({
    isCustomBarContainer = function(containerDB)
        return IsCustomBarContainer(containerDB)
    end,
    computeCustomBarVisibility = function(icon, entry, containerDB)
        return _resolverRuntimePolicy.ComputeCustomBarVisibility(icon, entry, containerDB, GetTime())
    end,
    resolveCooldownActivityState = function(icon, entry, containerDB)
        return _resolverRuntimePolicy.ResolveIconCooldownActivityState(icon, entry, containerDB, GetTime())
    end,
    queryItemCount = function(...)
        return Sources and Sources.QueryItemCount and Sources.QueryItemCount(...)
    end,
    queryInventoryItemID = function(...)
        return Sources and Sources.QueryInventoryItemID and Sources.QueryInventoryItemID(...)
    end,
    queryItemSpell = function(...)
        return Sources and Sources.QueryItemSpell and Sources.QueryItemSpell(...)
    end,
    querySpellUsable = function(...)
        return Sources and Sources.QuerySpellUsable and Sources.QuerySpellUsable(...)
    end,
    isSpellKnown = function(spellID)
        local spellData = ns.CDMSpellData
        if spellData and type(spellData.IsSpellKnown) == "function" then
            return spellData:IsSpellKnown(spellID) == true
        end
        return nil
    end,
    debugLayoutFilter = function(icon, filterHides, containerDB, isOnCD)
        if _G.QUI_CDM_ICON_DEBUG and CDMIcons.DebugLayoutFilter then
            CDMIcons.DebugLayoutFilter(icon, filterHides, containerDB, isOnCD)
        end
    end,
    isHiddenByAnchor = function(anchorKey)
        return _G.QUI_IsFrameHiddenByAnchor and _G.QUI_IsFrameHiddenByAnchor(anchorKey)
    end,
    getContainer = function(containerKey)
        return ns.CDMContainers and ns.CDMContainers.GetContainer
            and ns.CDMContainers.GetContainer(containerKey)
    end,
    scheduleAfter = function(delay, callback)
        if C_Timer and C_Timer.After then
            C_Timer.After(delay, callback)
        end
    end,
    onBuffLayoutReady = function()
        if ns.CDMBuffLayout and ns.CDMBuffLayout.OnLayoutReady then
            ns.CDMBuffLayout:OnLayoutReady()
        end
    end,
    forceLayoutContainer = function(trackerKey)
        if _G.QUI_ForceLayoutContainer then
            _G.QUI_ForceLayoutContainer(trackerKey, true)
        end
    end,
})

local function ComputeFilterHides(icon, entry, containerDB, inCombat, isOnCD)
    return visibilityPolicy and visibilityPolicy:ComputeFilterHides(icon, entry, containerDB, inCombat, isOnCD)
        or false
end

function CDMIcons.ShouldContainerLayoutPlaceIcon(icon, entry, containerDB, inCombat)
    if entry and entry._useManagedAura then return true end
    return not visibilityPolicy
        or visibilityPolicy:ShouldPlaceLayoutIcon(icon, entry, containerDB, inCombat)
end

function _resolverRuntimePolicy.WakeBuffIconContainer()
    if visibilityPolicy then
        visibilityPolicy:WakeBuffIconContainer()
    end
end

function _resolverRuntimePolicy.RequestBuffIconLayoutRefresh()
    if visibilityPolicy then
        visibilityPolicy:RequestBuffIconLayoutRefresh()
    end
end

local function MarkLayoutDirtyOnFilterFlip(icon, entry, containerDB, filterHidesNow)
    if visibilityPolicy then
        visibilityPolicy:MarkLayoutDirtyOnFilterFlip(icon, entry, containerDB, filterHidesNow)
    end
end

local function DrainLayoutDirty()
    if visibilityPolicy then
        visibilityPolicy:DrainLayoutDirty()
    end
end

local function ApplyIconVisibility(icon, shouldShow, dynamicLayout)
    if visibilityPolicy then
        visibilityPolicy:ApplyIconVisibility(icon, shouldShow, dynamicLayout)
    end
end

local function GetRuntimeContainerDB(containerKey, ncdm, ncdmContainers)
    if ncdm and GetBuiltinContainerType(containerKey) then
        return ncdm[containerKey]
    end
    return ncdmContainers and ncdmContainers[containerKey] or nil
end

local function ResolveContainerDBAndType(entry, ncdm, ncdmContainers)
    if not entry then return nil, "cooldown" end

    local containerDB = GetRuntimeContainerDB(entry.viewerType, ncdm, ncdmContainers)
    local cType = containerDB and containerDB.containerType
    if not cType then
        local vt = entry.viewerType
        cType = Shared and Shared.GetContainerType
            and Shared.GetContainerType(vt, containerDB)
            or GetBuiltinContainerType(vt)
            or "cooldown"
    end

    return containerDB, cType
end

local function PrepareCooldownUpdateBatch()
    if refreshBatch then
        return refreshBatch:Prepare()
    end

    local editMode = Helpers.IsEditModeActive()
        or Helpers.IsLayoutModeActive()
        or (_G.QUI_IsCDMEditModeActive and _G.QUI_IsCDMEditModeActive())
    local ncdm = ns.Addon and ns.Addon.db and ns.Addon.db.profile and ns.Addon.db.profile.ncdm
    _resolverRuntimePolicy.RefreshSwipeBatchSettings()
    return editMode, ncdm, ncdm and ncdm.containers, InCombatLockdown()
end

local function BeginIconRefreshBatch(reason)
    if refreshBatch then
        refreshBatch:Begin(reason)
    elseif RuntimeQueries and RuntimeQueries.BeginRuntimeQueryBatch then
        RuntimeQueries.BeginRuntimeQueryBatch()
    end
end

local function EndIconRefreshBatch()
    if refreshBatch then
        refreshBatch:End()
    elseif RuntimeQueries and RuntimeQueries.EndRuntimeQueryBatch then
        RuntimeQueries.EndRuntimeQueryBatch()
    end
end

local function SetRefreshBatchStackTextWrites(enabled)
    if refreshBatch then
        refreshBatch:SetStackTextWrites(enabled)
    elseif SetStackTextWritesForBatch then
        SetStackTextWritesForBatch(enabled)
    end
end

local function ConsumeStackTextWriteRequest()
    return refreshBatch and refreshBatch:ConsumeStackTextWriteRequest() or false
end

local function RequestStackTextUpdate()
    if refreshBatch then
        refreshBatch:RequestStackTextUpdate()
    end
end

local function UpdateCooldownContainerVisibility(icon, entry, containerDB, editMode, inCombat)
    local spellOvr = (not editMode) and GetIconSpellOverride(icon) or nil
    local isHiddenOverride = spellOvr and spellOvr.hidden
    local mode = containerDB and containerDB.iconDisplayMode or "always"
    local mirrors = ns.CDMManagedAuraMirrors
    if mirrors and mirrors.ConfigureCombatVisibility then
        mirrors.ConfigureCombatVisibility(icon, entry and entry._useManagedAura
            and icon.clickButton ~= nil
            and not editMode and not isHiddenOverride and not icon._quiManagedAuraProxy
            and (mode == "combat" or (mode == "always" and containerDB
                and containerDB.showOnlyInCombat == true and not containerDB.showOnlyWhenActive)))
    end
    if icon._quiCDMCombatVisibility then
        if icon.Icon and icon.Icon.SetDesaturated then icon.Icon:SetDesaturated(not editMode) end
        SyncCooldownBling(icon)
        return
    end

    if isHiddenOverride or icon._quiManagedAuraProxy then
        if icon:IsShown() then icon:Hide() end
        if _G.QUI_CDM_ICON_DEBUG and CDMIcons.DebugIconEvent then
            CDMIcons.DebugIconEvent(icon, isHiddenOverride and "hidden-override" or "native-aura-proxy",
                "auraActive=", tostring(icon._auraActive == true),
                "shown=", tostring(icon:IsShown()))
        end
        SyncCooldownBling(icon)
        return
    end

    if entry and entry._useManagedAura then
        local placeholder = editMode or (mode == "always"
            and not (containerDB and containerDB.showOnlyWhenActive))
            or (mode == "combat" and inCombat)
        if not editMode and containerDB and containerDB.showOnlyInCombat and not inCombat then placeholder = false end
        if icon._quiManagedAuraProxy then placeholder = false end
        if placeholder then
            icon:Show()
            if icon.Icon and icon.Icon.SetDesaturated then icon.Icon:SetDesaturated(not editMode) end
        else
            icon:Hide()
        end
        SyncCooldownBling(icon)
        return
    end
    if editMode then
        icon:SetAlpha(1)
        icon:Show()
        SyncCooldownBling(icon)
        return
    end

    local entryIsAura = IsAuraEntry(entry)
    if IsCustomBarContainer(containerDB) then
        local visibility = _resolverRuntimePolicy.ComputeCustomBarVisibility(icon, entry, containerDB, GetRefreshBatchTime())
        local effectiveMode = containerDB and containerDB.iconDisplayMode or "always"
        if effectiveMode == "combat" then
            effectiveMode = (UnitAffectingCombat and UnitAffectingCombat("player")) and "always" or "active"
        end

        local shouldShow = visibility.renderVisible
        local displayActive = entryIsAura and visibility.isActive
            or (not entryIsAura and (visibility.isOnCooldown or visibility.rechargeActive))
        if effectiveMode == "active" and not displayActive then
            local keepForGlow = false
            if ns._OwnedGlows and ns._OwnedGlows.ShouldIconGlow then
                keepForGlow = ns._OwnedGlows.ShouldIconGlow(icon)
            end
            shouldShow = shouldShow and keepForGlow
        elseif effectiveMode ~= "always" and effectiveMode ~= "active" then
            shouldShow = false
        end

        local filterHidesNow = not visibility.layoutVisible
        MarkLayoutDirtyOnFilterFlip(icon, entry, containerDB, filterHidesNow)
        ApplyIconVisibility(icon, shouldShow, containerDB.dynamicLayout == true)
        if _G.QUI_CDM_ICON_DEBUG and CDMIcons.DebugIconEvent then
            CDMIcons.DebugIconEvent(icon, "show",
                "shouldShow=", tostring(shouldShow),
                "shown=", tostring(icon:IsShown()),
                "alpha=", tostring(icon.GetAlpha and icon:GetAlpha() or nil),
                "effectiveMode=", tostring(effectiveMode),
                "filterHidden=", tostring(filterHidesNow),
                "dynamic=", tostring(containerDB and containerDB.dynamicLayout))
        end
        _resolverRuntimePolicy.ApplyCustomBarActiveGlow(icon, containerDB, visibility)
        SyncCooldownBling(icon)
        return
    end

    if entryIsAura then
        local isActive = icon._auraActive == true
        local effectiveMode = containerDB and containerDB.iconDisplayMode or "always"
        if effectiveMode == "combat" then
            effectiveMode = inCombat and "always" or "active"
        end

        if effectiveMode == "always" then
            ApplyIconVisibility(icon, true, containerDB and containerDB.dynamicLayout)
        elseif effectiveMode == "active" then
            if isActive then
                ApplyIconVisibility(icon, true, containerDB and containerDB.dynamicLayout)
            else
                if icon:IsShown() then icon:Hide() end
            end
        else
            if icon:IsShown() then icon:Hide() end
        end

        if _G.QUI_CDM_ICON_DEBUG and CDMIcons.DebugIconEvent then
            CDMIcons.DebugIconEvent(icon, "aura-show",
                "active=", tostring(isActive),
                "shown=", tostring(icon:IsShown()),
                "effectiveMode=", tostring(effectiveMode),
                "containerType=", tostring(containerDB and containerDB.containerType))
        end
        SyncCooldownBling(icon)
        return
    end

    local cooldownState = _resolverRuntimePolicy.ResolveIconCooldownActivityState(
        icon, entry, containerDB, GetRefreshBatchTime())
    local isOnCD = cooldownState.isOnCooldown or cooldownState.rechargeActive

    local effectiveMode = containerDB and containerDB.iconDisplayMode or "always"
    if effectiveMode == "combat" then
        effectiveMode = inCombat and "always" or "active"
    end

    local shouldShow
    if effectiveMode == "always" then
        shouldShow = true
    elseif effectiveMode == "active" then
        if isOnCD then
            shouldShow = true
        else
            local keepForGlow = false
            if ns._OwnedGlows and ns._OwnedGlows.ShouldIconGlow then
                keepForGlow = ns._OwnedGlows.ShouldIconGlow(icon)
            end
            shouldShow = keepForGlow
        end
    else
        shouldShow = false
    end

    local filterHidesNow = ComputeFilterHides(icon, entry, containerDB, inCombat, isOnCD)
    if filterHidesNow then shouldShow = false end
    MarkLayoutDirtyOnFilterFlip(icon, entry, containerDB, filterHidesNow)

    ApplyIconVisibility(icon, shouldShow, containerDB and containerDB.dynamicLayout)
    if _G.QUI_CDM_ICON_DEBUG and CDMIcons.DebugIconEvent then
        CDMIcons.DebugIconEvent(icon, "show",
            "shouldShow=", tostring(shouldShow),
            "shown=", tostring(icon:IsShown()),
            "alpha=", tostring(icon.GetAlpha and icon:GetAlpha() or nil),
            "displayMode=", tostring(containerDB and containerDB.iconDisplayMode),
            "effectiveMode=", tostring(effectiveMode),
            "filterHidden=", tostring(filterHidesNow),
            "isOnCD=", tostring(isOnCD),
            "isOnCooldown=", tostring(cooldownState and cooldownState.isOnCooldown),
            "rechargeActive=", tostring(cooldownState and cooldownState.rechargeActive),
            "hasChargesRemaining=", tostring(cooldownState and cooldownState.hasChargesRemaining),
            "dynamic=", tostring(containerDB and containerDB.dynamicLayout))
    end
    SyncCooldownBling(icon)
end

local function RefreshAllIcon(icon, context)
    context = context or {}
    local entry = icon and icon._spellEntry
    local wasAuraActive = icon and icon._auraActive == true

    UpdateIconCooldown(icon)

    if entry and entry.viewerType == "buff"
       and wasAuraActive ~= (icon._auraActive == true) then
        _resolverRuntimePolicy.RequestBuffIconLayoutRefresh()
        _resolverRuntimePolicy.ApplyBuffGrowPopEdge(icon)
    end

    local editMode = context.editMode
    local ncdm = context.ncdm
    local ncdmContainers = context.ncdmContainers
    local inCombat = context.inCombat

    local spellOvr = (not editMode) and GetIconSpellOverride(icon) or nil
    local isHiddenOverride = spellOvr and spellOvr.hidden

    if entry then
        local containerDB = GetRuntimeContainerDB(entry.viewerType, ncdm, ncdmContainers)

        UpdateCooldownContainerVisibility(icon, entry, containerDB, editMode, inCombat)

        if not isHiddenOverride and not editMode and not IsAuraEntry(entry) then
            local greyOutDebuffs = containerDB and containerDB.greyOutInactive
            local greyOutBuffs = containerDB and containerDB.greyOutInactiveBuffs
            local shouldGreyOut = false
            if (greyOutDebuffs or greyOutBuffs) and icon.Icon and icon.Icon.SetDesaturated then
                local hasAbilityAuraMapping = false
                local AuraRuntime = ns.CDMAuraRuntime
                if AuraRuntime and AuraRuntime.HasAbilityAuraMapping then
                    hasAbilityAuraMapping = AuraRuntime.HasAbilityAuraMapping(entry.id)
                end
                local hasAuraLink = entry.linkedSpellIDs
                    or (icon._spellEntry and icon._spellEntry.linkedSpellIDs)
                    or hasAbilityAuraMapping
                    or icon._auraActive ~= nil
                if hasAuraLink then
                    local spellName = entry.name
                    if not spellName then
                        local sid = icon._runtimeSpellID or entry.spellID or entry.overrideSpellID or entry.id
                        if sid then
                            local info = Sources and Sources.QuerySpellInfo and Sources.QuerySpellInfo(sid)
                            spellName = info and info.name
                        end
                    end

                    if not icon._greyType and spellName then
                        local isHarm = Sources and Sources.QuerySpellHarmful and Sources.QuerySpellHarmful(spellName)
                        local isHelp = Sources and Sources.QuerySpellHelpful and Sources.QuerySpellHelpful(spellName)
                        if isHarm then
                            icon._greyType = "debuff"
                        elseif isHelp then
                            icon._greyType = "buff"
                        end
                    end

                    if greyOutDebuffs and icon._greyType == "debuff" then
                        local hasTarget = UnitExists("target")
                            and not UnitIsDead("target")
                            and UnitCanAttack("player", "target")
                        if hasTarget and not icon._auraActive then
                            shouldGreyOut = true
                        end
                    end
                    if not shouldGreyOut and greyOutBuffs and icon._greyType == "buff" then
                        if not icon._auraActive then
                            shouldGreyOut = true
                        end
                    end
                end
            end
            if shouldGreyOut then
                if not icon._greyedOut then
                    if icon.Icon then icon.Icon:SetAlpha(0.4) end
                    if icon.Cooldown then icon.Cooldown:SetAlpha(0.4) end
                    if icon.Border then icon.Border:SetAlpha(0.4) end
                    if icon.DurationText then icon.DurationText:SetAlpha(0.4) end
                    if icon.StackText then icon.StackText:SetAlpha(0.4) end
                    if not icon._cdDesaturated then
                        icon.Icon:SetDesaturated(true)
                    end
                    icon._greyedOut = true
                end
            elseif icon._greyedOut then
                if icon.Icon then icon.Icon:SetAlpha(1) end
                if icon.Cooldown then icon.Cooldown:SetAlpha(1) end
                if icon.Border then icon.Border:SetAlpha(1) end
                if icon.DurationText then icon.DurationText:SetAlpha(1) end
                if icon.StackText then icon.StackText:SetAlpha(1) end
                if icon.Icon and icon.Icon.SetDesaturated and not icon._cdDesaturated then
                    icon.Icon:SetDesaturated(false)
                end
                icon._greyedOut = nil
            end
        end
    end
end

local function UpdateCooldownOnlyIcon(icon, entry, context)
    if context and context.forceResolveIdle ~= true
        and ns._cdmPollSkipIdle ~= false
        and icon._resolvedCooldownMode == "inactive"
        and icon._hasCooldownActive ~= true
        and entry
        and entry.type ~= "macro"
        and not IsAuraEntry(entry) then
        if durationBindingStats then durationBindingStats.pollIdleSkips = durationBindingStats.pollIdleSkips + 1 end
        return
    end
    if durationBindingStats then durationBindingStats.pollIdleResolved = durationBindingStats.pollIdleResolved + 1 end
    UpdateIconCooldown(icon, context and context.trustIsOnGCD == true)
end

local function CreateIconRefreshWalker()
    local module = ns.CDMIconRefreshWalker
    if not (module and module.Create) then return nil end
    return module.Create({
        getIconPools = function()
            return iconPools
        end,
        refreshAllIcon = RefreshAllIcon,
        resolveContainerDBAndType = ResolveContainerDBAndType,
        refreshCooldownOnlyIcon = UpdateCooldownOnlyIcon,
        updateIconVisibility = UpdateCooldownContainerVisibility,
        refreshTypeIcon = function(icon)
            UpdateIconCooldown(icon)
        end,
    })
end

local function GetIconRefreshWalker()
    if not refreshWalker then
        refreshWalker = CreateIconRefreshWalker()
    end
    return refreshWalker
end

function CDMIcons:UpdateAllCooldowns()
    local editMode, _ncdm, _ncdmContainers, inCombat = PrepareCooldownUpdateBatch()
    SetRefreshBatchStackTextWrites(true)
    BeginIconRefreshBatch("updateAll")

    local context = {
        editMode = editMode,
        ncdm = _ncdm,
        ncdmContainers = _ncdmContainers,
        inCombat = inCombat,
    }
    if Resolvers and Resolvers.SetResolveCallerTag then Resolvers.SetResolveCallerTag("walk") end
    local walker = GetIconRefreshWalker()
    if walker then
        walker:RefreshAll(context)
    else
        for _, pool in pairs(iconPools) do
            for _, icon in ipairs(pool) do
                RefreshAllIcon(icon, context)
            end
        end
    end
    if Resolvers and Resolvers.SetResolveCallerTag then Resolvers.SetResolveCallerTag(nil) end

    SetRefreshBatchStackTextWrites(false)
    SyncSpellRangeChecks()
    EndIconRefreshBatch()
    DrainLayoutDirty()
end

function CDMIcons:UpdateCooldownOnly(trustIsOnGCD, forceResolveIdle)
    local editMode, ncdm, ncdmContainers, inCombat = PrepareCooldownUpdateBatch()
    local allowStackTextWrites = ConsumeStackTextWriteRequest()
    SetRefreshBatchStackTextWrites(allowStackTextWrites)
    BeginIconRefreshBatch("cooldownOnly")

    local context = {
        editMode = editMode,
        ncdm = ncdm,
        ncdmContainers = ncdmContainers,
        inCombat = inCombat,
        trustIsOnGCD = trustIsOnGCD == true,
        forceResolveIdle = forceResolveIdle == true,
    }
    if Resolvers and Resolvers.SetResolveCallerTag then Resolvers.SetResolveCallerTag("cooldownOnly") end
    local walker = GetIconRefreshWalker()
    if walker then
        walker:RefreshCooldownOnly(context)
    else
        for _, pool in pairs(iconPools) do
            for _, icon in ipairs(pool) do
                local entry = icon._spellEntry
                if entry then
                    local containerDB, cType = ResolveContainerDBAndType(entry, ncdm, ncdmContainers)
                    if cType ~= "aura" and cType ~= "auraBar" then
                        UpdateCooldownOnlyIcon(icon, entry, context)
                        UpdateCooldownContainerVisibility(icon, entry, containerDB, editMode, inCombat)
                    end
                end
            end
        end
    end
    if Resolvers and Resolvers.SetResolveCallerTag then Resolvers.SetResolveCallerTag(nil) end

    SetRefreshBatchStackTextWrites(false)
    EndIconRefreshBatch()
    DrainLayoutDirty()
end

function CDMIcons:UpdateCooldownsForType(viewerType)
    local pool = iconPools[viewerType]
    if pool then
        PrepareCooldownUpdateBatch()
        SetRefreshBatchStackTextWrites(true)
        BeginIconRefreshBatch("type")
        if Resolvers and Resolvers.SetResolveCallerTag then Resolvers.SetResolveCallerTag("typeRefresh") end
        local walker = GetIconRefreshWalker()
        if walker then
            walker:RefreshType(viewerType)
        else
            for _, icon in ipairs(pool) do
                UpdateIconCooldown(icon)
            end
        end
        if Resolvers and Resolvers.SetResolveCallerTag then Resolvers.SetResolveCallerTag(nil) end
        SetRefreshBatchStackTextWrites(false)
        SyncSpellRangeChecks()
        EndIconRefreshBatch()
    end
end

function CDMIcons:UpdateRuntimeForType(viewerType)
    local pool = iconPools[viewerType]
    if not pool then return end

    local editMode, ncdm, ncdmContainers, inCombat = PrepareCooldownUpdateBatch()
    SetRefreshBatchStackTextWrites(true)
    BeginIconRefreshBatch("typeRuntime")

    local context = {
        editMode = editMode,
        ncdm = ncdm,
        ncdmContainers = ncdmContainers,
        inCombat = inCombat,
    }
    if Resolvers and Resolvers.SetResolveCallerTag then Resolvers.SetResolveCallerTag("runtimeTypeRefresh") end
    local walker = GetIconRefreshWalker()
    if walker and walker.RefreshRuntimeType then
        walker:RefreshRuntimeType(viewerType, context)
    else
        for _, icon in ipairs(pool) do
            local entry = icon._spellEntry
            if entry then
                local containerDB, cType = ResolveContainerDBAndType(entry, ncdm, ncdmContainers)
                if cType ~= "aura" and cType ~= "auraBar" then
                        UpdateCooldownOnlyIcon(icon, entry, context)
                    UpdateCooldownContainerVisibility(icon, entry, containerDB, editMode, inCombat)
                end
            end
        end
    end
    if Resolvers and Resolvers.SetResolveCallerTag then Resolvers.SetResolveCallerTag(nil) end

    SetRefreshBatchStackTextWrites(false)
    SyncSpellRangeChecks()
    EndIconRefreshBatch()
    DrainLayoutDirty()
end

function CDMIcons.OnContainerIconPlaced(icon, rowConfig)
    if not icon then return end
    ConfigureIcon(icon, rowConfig)
    BeginIconRefreshBatch("placed")
    if Resolvers and Resolvers.SetResolveCallerTag then Resolvers.SetResolveCallerTag("iconPlaced") end
    UpdateIconCooldown(icon, true)
    if Resolvers and Resolvers.SetResolveCallerTag then Resolvers.SetResolveCallerTag(nil) end
    EndIconRefreshBatch()
end

function CDMIcons.OnIconRowConfigApplied(icon, rowConfig)
    ConfigureIcon(icon, rowConfig)
end

local CDM_UPDATE_COOLDOWN = "cooldown"
local CDM_UPDATE_FULL = "full"
local updateScheduler
local ScheduleCDMUpdate
local pendingCooldownForceResolveIdle = false
local pendingCooldownTrustIsOnGCD

local function BindCooldownDoneRefresh(icon)
    local cooldown = icon and icon.Cooldown
    if not cooldown or not cooldown.SetScript or icon._quiCooldownDoneBound then return end
    cooldown:SetScript("OnCooldownDone", function()
        ScheduleCDMUpdate(true, CDM_UPDATE_COOLDOWN, "cooldown_done")
    end)
    icon._quiCooldownDoneBound = true
end

function CDMIcons.OnFactoryIconCreated(icon, entry)
    if not icon then return end
    BindCooldownDoneRefresh(icon)
    UpdateIconProfessionQuality(icon)
end

function CDMIcons.OnFactoryIconAcquired(icon, entry, reused)
    if not icon then return end
    local mirrors = ns.CDMManagedAuraMirrors
    if mirrors and mirrors.ConfigureCombatVisibility then mirrors.ConfigureCombatVisibility(icon, false) end
    icon._quiManagedAuraProxy = nil
    icon._customAuraOverlayPrepared = nil
    local highlighter = ns._OwnedHighlighter
    if highlighter and highlighter.PrepareIcon then highlighter.PrepareIcon(icon) end
    if reused then
        CancelCooldownExpiryRefresh(icon)
        _resolverRuntimePolicy.StopCustomBarActiveGlow(icon)
        UpdateIconProfessionQuality(icon)
    end
    if _G.QUI_CDM_CHARGE_DEBUG then
        ChargeDebug(entry and entry.name, "ACQUIRE",
            reused and "reused" or "new",
            "viewerType=", entry and entry.viewerType)
    end
    if entry and entry.viewerType ~= "buff" then
        UpdateIconSecureAttributes(icon, entry, entry.viewerType)
    end
    if CDMIcons.EventTraceMaybeProbeIcon then
        CDMIcons.EventTraceMaybeProbeIcon(icon)
    end
end

function CDMIcons.OnFactoryIconReleased(icon)
    if not icon then return end
    local mirrors = ns.CDMManagedAuraMirrors
    if mirrors and mirrors.ConfigureCombatVisibility then mirrors.ConfigureCombatVisibility(icon, false) end
    local auraRuns = ns.CDMCustomAuraRuns
    if auraRuns and auraRuns.SetNativeProcGlow then auraRuns.SetNativeProcGlow(icon, false) end
    icon._quiNativeProcGlows = nil
    icon._quiNativeProcGlowActive = nil
    icon._quiManagedAuraProxy = nil
    icon._customAuraOverlayPrepared = nil
    local entry = icon._spellEntry
    if _G.QUI_CDM_CHARGE_DEBUG then
        ChargeDebug(entry and entry.name, "RELEASE",
            "viewerType=", entry and entry.viewerType,
            "shown=", icon.IsShown and icon:IsShown())
    end
    CancelCooldownExpiryRefresh(icon)
    if ns.CDMRuntimeStore and ns.CDMRuntimeStore.ClearFrame then
        ns.CDMRuntimeStore.ClearFrame(icon)
    end
    UnmirrorBlizzCooldown(icon)
    if ns._OwnedGlows and ns._OwnedGlows.StopGlow then
        ns._OwnedGlows.StopGlow(icon)
    end
    if ns._OwnedGlows and ns._OwnedGlows.ClearPandemicState then
        ns._OwnedGlows.ClearPandemicState(icon)
    end
    if ns._OwnedGlows and ns._OwnedGlows.StopGrowPop then
        ns._OwnedGlows.StopGrowPop(icon)
    end
    if ns._OwnedHighlighter and ns._OwnedHighlighter.OnIconRelease then
        ns._OwnedHighlighter.OnIconRelease(icon)
    end
    if _G.QUI_ClearKeybindIconState then
        _G.QUI_ClearKeybindIconState(icon)
    end
    _resolverRuntimePolicy.StopCustomBarActiveGlow(icon)
    ClearIconProfessionQuality(icon)
    if icon.clickButton and not InCombatLockdown() then
        ClearClickButtonAttributes(icon.clickButton)
        icon.clickButton:Hide()
    end
end

function CDMIcons.OnContainerIconInteractionRestored(icon, viewerType)
    if not icon then return end
    UpdateIconSecureAttributes(icon, icon._spellEntry, viewerType or icon._quiCdmClickViewerType)
end

function CustomCDM:GetIcons(viewerName)
    if viewerName == "QUI_EssentialContainer" then
        return iconPools["essential"] or {}
    elseif viewerName == "QUI_UtilityContainer" then
        return iconPools["utility"] or {}
    end
    return {}
end

function CustomCDM:UpdateAllCooldowns() CDMIcons:UpdateAllCooldowns() end

local rangePolicy = ns.CDMIconRangePolicy and ns.CDMIconRangePolicy.Create({
    getDB = GetDB,
    resolveSettings = function(viewerType, cachedDB)
        if cachedDB and GetBuiltinContainerType(viewerType) then
            return cachedDB[viewerType]
        end
        if cachedDB and cachedDB.containers then
            return cachedDB.containers[viewerType]
        end
        return GetTrackerSettings(viewerType)
    end,
    querySpellInRange = function(spellID, unit)
        return Sources and Sources.QuerySpellInRange and Sources.QuerySpellInRange(spellID, unit)
    end,
    querySpellUsable = function(spellID)
        return Sources and Sources.QuerySpellUsable and Sources.QuerySpellUsable(spellID)
    end,
    queryItemUsable = function(itemID)
        return Sources and Sources.QueryItemUsable and Sources.QueryItemUsable(itemID)
    end,
    getItemIDForEntry = GetItemIDForEntry,
    querySpellHasRange = function(spellID)
        return Sources and Sources.QuerySpellHasRange and Sources.QuerySpellHasRange(spellID)
    end,
    enableSpellRangeCheck = function(spellID, enable)
        return Sources and Sources.EnableSpellRangeCheck and Sources.EnableSpellRangeCheck(spellID, enable)
    end,
    cooldownHasVisualPriority = function(icon, entry, settings)
        return _resolverRuntimePolicy.CooldownHasVisualPriority(icon, entry, settings, GetTime())
    end,
    resolveCooldownActivityState = function(icon, entry, settings)
        return _resolverRuntimePolicy.ResolveIconCooldownActivityState(icon, entry, settings, GetTime())
    end,
    isAuraEntry = function(entry)
        return IsAuraEntry and IsAuraEntry(entry)
    end,
})

SetStackTextWritesForBatch = function(enabled)
    if rangePolicy then
        rangePolicy:SetStackTextWritesForBatch(enabled)
    end
end

function CDMIcons.ShouldAllowStackTextWrites()
    return rangePolicy and rangePolicy:ShouldAllowStackTextWrites() or false
end

function _resolverRuntimePolicy.IconNeedsUsabilityVisualRefresh(icon, cachedDB)
    return rangePolicy and rangePolicy:IconNeedsUsabilityVisualRefresh(icon, cachedDB) or false
end

function _resolverRuntimePolicy.UpdateIconRangesForUsabilityEvent()
    if rangePolicy then
        rangePolicy:UpdateIconRangesForUsabilityEvent(iconPools)
    end
end

function CDMIcons:UpdateAllIconRanges()
    if rangePolicy then
        rangePolicy:UpdateAllIconRanges(iconPools)
    end
end

SyncSpellRangeChecks = function()
    if rangePolicy then
        rangePolicy:SyncSpellRangeChecks(iconPools)
    end
end

DisableSpellRangeChecks = function()
    if rangePolicy then
        rangePolicy:DisableSpellRangeChecks()
    end
end

local function UpdateIconsForSpellRangeEvent(spellIdentifier, isInRange, checksRange)
    if rangePolicy then
        rangePolicy:UpdateIconsForSpellRangeEvent(iconPools, spellIdentifier, isInRange, checksRange)
    end
end

local cdEventFrame = CreateFrame("Frame")
cdEventFrame:RegisterEvent("BAG_UPDATE_COOLDOWN")
cdEventFrame:RegisterEvent("BAG_UPDATE_DELAYED")
cdEventFrame:RegisterEvent("ITEM_COUNT_CHANGED")
cdEventFrame:RegisterEvent("PLAYER_EQUIPMENT_CHANGED")
cdEventFrame:RegisterEvent("PLAYER_TARGET_CHANGED")
cdEventFrame:RegisterEvent("PLAYER_FOCUS_CHANGED")
cdEventFrame:RegisterEvent("PLAYER_SOFT_ENEMY_CHANGED")
cdEventFrame:RegisterEvent("PLAYER_SOFT_FRIEND_CHANGED")
cdEventFrame:RegisterUnitEvent("UNIT_FACTION", "target")
cdEventFrame:RegisterEvent("PLAYER_TOTEM_UPDATE")
cdEventFrame:RegisterEvent("PLAYER_REGEN_DISABLED")
cdEventFrame:RegisterEvent("PLAYER_REGEN_ENABLED")
cdEventFrame:RegisterEvent("UPDATE_MACROS")
cdEventFrame:RegisterEvent("SPELLS_CHANGED")
cdEventFrame:RegisterEvent("UPDATE_SHAPESHIFT_FORM")
cdEventFrame:RegisterEvent("UPDATE_SHAPESHIFT_FORMS")
cdEventFrame:RegisterEvent("SPELL_UPDATE_USABLE")
cdEventFrame:RegisterEvent("SPELL_RANGE_CHECK_UPDATE")
cdEventFrame:RegisterEvent("SPELL_ACTIVATION_OVERLAY_GLOW_SHOW")
cdEventFrame:RegisterEvent("SPELL_ACTIVATION_OVERLAY_GLOW_HIDE")
cdEventFrame:RegisterUnitEvent("UNIT_SPELLCAST_STOP", "player")
cdEventFrame:RegisterUnitEvent("UNIT_SPELLCAST_CHANNEL_START", "player")
cdEventFrame:RegisterUnitEvent("UNIT_SPELLCAST_CHANNEL_STOP", "player")
cdEventFrame:RegisterEvent("COOLDOWN_VIEWER_TABLE_HOTFIXED")
cdEventFrame:RegisterEvent("COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED")

local function CreateIconUpdateScheduler()
    local module = ns.CDMIconUpdateScheduler
    if not (module and module.Create) then return nil end
    return module.Create({
        isRuntimeEnabled = function()
            return CDMIcons:IsRuntimeEnabled()
        end,
        getTime = function()
            return GetTime()
        end,
        isInCombat = function()
            return InCombatLockdown()
        end,
        isInRaid = function()
            return IsInRaid and IsInRaid()
        end,
        getScheduler = function()
            return ns.CDMScheduler
        end,
        updateAllCooldowns = function()
            pendingCooldownTrustIsOnGCD = nil
            CDMIcons:UpdateAllCooldowns()
        end,
        updateCooldownOnly = function()
            local forceResolveIdle = pendingCooldownForceResolveIdle
            local trustIsOnGCD = pendingCooldownTrustIsOnGCD
            pendingCooldownForceResolveIdle = false
            pendingCooldownTrustIsOnGCD = nil
            CDMIcons:UpdateCooldownOnly(trustIsOnGCD, forceResolveIdle)
        end,
        getBars = function()
            return ns.CDMBars
        end,
    })
end

updateScheduler = CreateIconUpdateScheduler()

local function NoteFullUpdateSchedule(reason)
    if not fullUpdateScheduleStats then return end
    fullUpdateScheduleStats.total = fullUpdateScheduleStats.total + 1
    if reason == "request" then
        fullUpdateScheduleStats.request = fullUpdateScheduleStats.request + 1
    elseif reason == "runtime" then
        fullUpdateScheduleStats.runtime = fullUpdateScheduleStats.runtime + 1
    elseif reason == "deferred" then
        fullUpdateScheduleStats.deferred = fullUpdateScheduleStats.deferred + 1
    elseif reason == "hotfix" then
        fullUpdateScheduleStats.hotfix = fullUpdateScheduleStats.hotfix + 1
    else
        fullUpdateScheduleStats.other = fullUpdateScheduleStats.other + 1
    end
end

ScheduleCDMUpdate = function(fast, mode, reason, trustIsOnGCD)
    if mode == CDM_UPDATE_COOLDOWN then
        pendingCooldownForceResolveIdle = true
        if trustIsOnGCD == false then
            pendingCooldownTrustIsOnGCD = false
        elseif trustIsOnGCD == true and pendingCooldownTrustIsOnGCD ~= false then
            pendingCooldownTrustIsOnGCD = true
        end
    end
    if mode == CDM_UPDATE_FULL then
        NoteFullUpdateSchedule(reason)
    end
    if updateScheduler then
        updateScheduler:Schedule(fast, mode)
    end
end

local function RunDirtyBarUpdate()
    if updateScheduler then
        updateScheduler:RunDirtyBarUpdate()
    end
end

function _resolverRuntimePolicy.ApplyAuraScopedResolvedCooldown(icon, entry, editMode, ncdm, ncdmContainers, inCombat)
    if not (icon and entry) then return false end

    local wasAuraActive = icon._auraActive == true
    if Resolvers and Resolvers.SetResolveCallerTag then Resolvers.SetResolveCallerTag("auraScopedCooldown") end
    ApplyResolvedCooldown(icon)
    if Resolvers and Resolvers.SetResolveCallerTag then Resolvers.SetResolveCallerTag(nil) end

    local containerDB, cType = ResolveContainerDBAndType(entry, ncdm, ncdmContainers)
    if IsAuraEntry(entry) or cType == "aura" or cType == "auraBar" then
        UpdateCooldownContainerVisibility(icon, entry, containerDB, editMode, inCombat)
    end

    if entry.viewerType == "buff"
       and wasAuraActive ~= (icon._auraActive == true)
       and _resolverRuntimePolicy.RequestBuffIconLayoutRefresh then
        _resolverRuntimePolicy.RequestBuffIconLayoutRefresh()
        _resolverRuntimePolicy.ApplyBuffGrowPopEdge(icon)
    end

    return true
end

cdEventFrame:SetScript("OnEvent", function(self, event, arg1, arg2, arg3, arg4, arg5)
    if event == "PLAYER_REGEN_ENABLED" then
        local highlighter = ns._OwnedHighlighter
        if highlighter and highlighter.DrainPreparedTargets then
            highlighter.DrainPreparedTargets()
        end
    end
    local profileStart = _resolverRuntimePolicy.eventProfilingActive and debugprofilestop and debugprofilestop()
    CDMIcons.EventTracePrint("frame-pre", event, arg1, arg2, arg3, arg4, arg5)
    _resolverRuntimePolicy.HandleRuntimeRefresh(event, arg1, arg2, arg3, arg4, self)
    CDMIcons.EventTracePrint("frame-post", event, arg1, arg2, arg3, arg4, arg5)
    if _resolverRuntimePolicy.eventProfilingActive then
        if profileStart and debugprofilestop then
            CDMIcons.RecordEventProfile(event, debugprofilestop() - profileStart)
        else
            CDMIcons.RecordEventProfile(event, 0)
        end
    end
end)

local function SetupDebugInstrumentation()
    durationBindingStats = { keyBuilds = 0, keyCacheHits = 0, resolvedStateReuses = 0,
        pollIdleSkips = 0, pollIdleResolved = 0 }
    fullUpdateScheduleStats = {
        total = 0,
        request = 0,
        runtime = 0,
        deferred = 0,
        hotfix = 0,
        other = 0,
    }
    local mp = ns._memprobes or {}; ns._memprobes = mp
    mp[#mp + 1] = { name = "CDM_macroCache", tbl = _macroCache }
    mp[#mp + 1] = { name = "CDM_durationBindingKeys", counter = true, fn = function() return durationBindingStats.keyBuilds end }
    mp[#mp + 1] = { name = "CDM_durationBindingKeyCacheHits", counter = true, fn = function() return durationBindingStats.keyCacheHits end }
    mp[#mp + 1] = { name = "CDM_applyResolvedStateReuses", counter = true, fn = function() return durationBindingStats.resolvedStateReuses end }
    mp[#mp + 1] = { name = "CDM_pollIdleSkips", counter = true, fn = function() return durationBindingStats.pollIdleSkips end }
    mp[#mp + 1] = { name = "CDM_pollIdleResolved", counter = true, fn = function() return durationBindingStats.pollIdleResolved end }
    mp[#mp + 1] = { name = "CDM_fullUpdateSchedules", counter = true, fn = function() return fullUpdateScheduleStats.total end }
    mp[#mp + 1] = { name = "CDM_fullUpdateScheduleRequest", counter = true, fn = function() return fullUpdateScheduleStats.request end }
    mp[#mp + 1] = { name = "CDM_fullUpdateScheduleRuntime", counter = true, fn = function() return fullUpdateScheduleStats.runtime end }
    mp[#mp + 1] = { name = "CDM_fullUpdateScheduleDeferred", counter = true, fn = function() return fullUpdateScheduleStats.deferred end }
    mp[#mp + 1] = { name = "CDM_fullUpdateScheduleHotfix", counter = true, fn = function() return fullUpdateScheduleStats.hotfix end }
    mp[#mp + 1] = { name = "CDM_fullUpdateScheduleOther", counter = true, fn = function() return fullUpdateScheduleStats.other end }
    ns.QUI_PerfRegistry = ns.QUI_PerfRegistry or {}
    ns.QUI_PerfRegistry[#ns.QUI_PerfRegistry + 1] = { name = "CDM_Icons", frame = cdEventFrame }
    measureFn = ns.DebugIsolate and ns.DebugIsolate(ns.MemAuditProfilerMeasure)
        or ns.MemAuditProfilerMeasure
    _resolverRuntimePolicy.eventProfilingActive = true
end
if ns.DebugRegister then
    ns.DebugRegister(SetupDebugInstrumentation)
else
    SetupDebugInstrumentation()
end

function CDMIcons:ClearTextureCycleCache()
    wipe(_textureCycleCache)
end

function CDMIcons:RequestFullUpdate()
    if not CDMIcons:IsRuntimeEnabled() then return end
    if updateScheduler then
        updateScheduler:SetBarsDirty(true)
    end
    ScheduleCDMUpdate(true, CDM_UPDATE_FULL, "request")
end

do
    function CDMIcons:GetCacheStats()
        local n = 0
        for _ in pairs(_textureCycleCache) do n = n + 1 end
        local activePools = 0
        local activeIcons = 0
        for _, pool in pairs(iconPools) do
            activePools = activePools + 1
            activeIcons = activeIcons + #pool
        end
        local updateStats = updateScheduler and updateScheduler:GetStats() or {}
        local iconEventProfileTop, iconEventProfileWindow = CDMIcons.SnapshotEventProfile(5)
        return {
            textureCycleCache = n,
            activeIconPools    = activePools,
            activeIcons        = activeIcons,
            recycleIcons       = #recyclePool,
            barsDirty         = updateStats.barsDirty == true,
            updatePending     = updateStats.updatePending == true,
            iconEventProfileTop = iconEventProfileTop,
            iconEventProfileWindow = iconEventProfileWindow,
        }
    end
end

local runtimeRefresh
do
    local callbacks = {
        isRuntimeEnabled = function()
            return CDMIcons:IsRuntimeEnabled()
        end,
        getIconPools = function()
            return iconPools
        end,
        isSecretValue = function(value)
            return issecretvalue and issecretvalue(value) or false
        end,
        eventTracePrint = function(...)
            return CDMIcons.EventTracePrint(...)
        end,
        eventTraceAuraInfo = function(unit, updateInfo)
            return CDMIcons.EventTraceAuraInfo(unit, updateInfo)
        end,
        setBarsDirty = function(dirty)
            if updateScheduler then
                updateScheduler:SetBarsDirty(dirty == true)
            end
        end,
        scheduleFullUpdate = function()
            ScheduleCDMUpdate(true, CDM_UPDATE_FULL, "runtime")
        end,
        scheduleUpdate = function(fast, mode, reason, trustIsOnGCD)
            ScheduleCDMUpdate(fast, mode, reason or "runtime", trustIsOnGCD)
        end,
        prepareBatch = PrepareCooldownUpdateBatch,
        beginBatch = function(reason)
            BeginIconRefreshBatch(reason)
        end,
        endBatch = EndIconRefreshBatch,
        setStackTextWrites = SetRefreshBatchStackTextWrites,
        applyResolvedCooldown = ApplyResolvedCooldown,
        updateIconCooldown = UpdateIconCooldown,
        updateCooldownOnly = function(trustIsOnGCD)
            CDMIcons:UpdateCooldownOnly(trustIsOnGCD == true, true)
        end,
        applyAuraScopedResolvedCooldown = function(icon, entry, editMode, ncdm, ncdmContainers, inCombat)
            return _resolverRuntimePolicy.ApplyAuraScopedResolvedCooldown(
                icon, entry, editMode, ncdm, ncdmContainers, inCombat)
        end,
        resolveContainerDBAndType = ResolveContainerDBAndType,
        updateContainerVisibility = UpdateCooldownContainerVisibility,
        syncCooldownBling = SyncCooldownBling,
        drainLayoutDirty = DrainLayoutDirty,
        isAuraEntry = function(entry)
            return IsAuraEntry and IsAuraEntry(entry)
        end,
        getItemIDForEntry = GetItemIDForEntry,
        getLinkedSpellIDsForSpellID = function(spellID)
            local spellData = ns.CDMSpellData
            if spellData and spellData.GetLinkedSpellIDsForSpellID then
                return spellData.GetLinkedSpellIDsForSpellID(spellID)
            end
        end,
        queryItemSpell = function(itemID)
            if Sources and Sources.QueryItemSpell then
                return Sources.QueryItemSpell(itemID)
            end
        end,
        clearDurationBinding = function(icon)
            icon._lastDurObjKey = nil
            icon._lastDurObj = nil
            icon._lastResolvedMode = nil
            icon._lastResolvedSourceID = nil
            icon._lastResolvedSpellID = nil
        end,
        updateIconRangesForUsabilityEvent = function()
            _resolverRuntimePolicy.UpdateIconRangesForUsabilityEvent()
        end,
        requestStackTextUpdate = function()
            RequestStackTextUpdate()
        end,
        recordRecentPlayerSpellCast = function(spellID)
            if RecordRecentPlayerSpellCast then
                RecordRecentPlayerSpellCast(spellID)
            end
        end,
        getHighlighter = function()
            return ns._OwnedHighlighter
        end,
        runDirtyBarUpdate = RunDirtyBarUpdate,
        onRuntimeDisabled = function(frame)
            frame = frame or cdEventFrame
            if frame and frame.SetScript then
                frame:SetScript("OnUpdate", nil)
            end
            if updateScheduler then
                updateScheduler:Cancel()
            end
            DisableSpellRangeChecks()
        end,
        updateAllIconRanges = function()
            CDMIcons:UpdateAllIconRanges()
        end,
        chargeDebug = function(...)
            if _G.QUI_CDM_CHARGE_DEBUG then
                ChargeDebug(...)
            end
        end,
        invalidateMacroCache = InvalidateMacroCache,
        invalidateConsumableCategoryItems = function()
            if Sources and Sources.InvalidateConsumableCategoryItems then
                Sources.InvalidateConsumableCategoryItems()
            end
        end,
        updateIconsForSpellRangeEvent = UpdateIconsForSpellRangeEvent,
        clearTextureCycleCache = function()
            wipe(_textureCycleCache)
        end,
        clearDurationBindingKeyCache = function()
            _resolverRuntimePolicy.ClearDurationBindingKeyCache()
        end,
        clearStableCaches = function()
            if RuntimeQueries and RuntimeQueries.ClearStableCaches then
                RuntimeQueries.ClearStableCaches()
            end
        end,
        invalidateSpellCaches = function(spellID)
            if spellID == nil then return end
            _textureCycleCache[spellID] = nil
            if RuntimeQueries and RuntimeQueries.InvalidateStableOverrideForSpell then
                RuntimeQueries.InvalidateStableOverrideForSpell(spellID)
            end
        end,
        isPlayerInCombat = function()
            return InCombatLockdown and InCombatLockdown() or false
        end,
        getCombatQueueDelay = function()
            return updateScheduler and updateScheduler:GetCombatQueueDelay() or 0.3
        end,
        isDefinitivelySelfAuraIcon = function(icon)
            return icon ~= nil
                and icon._auraActive == true
                and icon._auraUnit == "player"
        end,
        refreshCustomAuraTargets = function(identityChanged, unit)
            if ns.CDMCustomAuraRuns and ns.CDMCustomAuraRuns.RefreshTargets then
                ns.CDMCustomAuraRuns.RefreshTargets(identityChanged, unit)
            end
            local boot = ns._cdmBoot
            if identityChanged and boot and boot.RefreshAuraMirrors then
                boot:RefreshAuraMirrors(unit)
            end
        end,
        refreshPendingSecureAttributes = function()
            for _, pool in pairs(iconPools) do
                for _, icon in ipairs(pool) do
                    if icon and icon._pendingSecureUpdate then
                        local entry = icon._spellEntry
                        UpdateIconSecureAttributes(icon, entry, entry and entry.viewerType)
                    end
                end
            end
        end,
    }
    runtimeRefresh = ns.CDMIconRuntimeRefresh and ns.CDMIconRuntimeRefresh.Create(callbacks)

    function _resolverRuntimePolicy.HandleRuntimeRefresh(event, arg1, arg2, arg3, arg4, frame)
        if runtimeRefresh then
            return runtimeRefresh:Handle(event, arg1, arg2, arg3, arg4, frame)
        end
    end
end

function CDMIcons.HandleRuntimeRefresh(event, arg1, arg2, arg3, arg4)
    return _resolverRuntimePolicy.HandleRuntimeRefresh(event, arg1, arg2, arg3, arg4)
end

local function OnCDMCooldownChanged(_, spellID, baseSpellID, kind, category, startRecoveryCategory, itemID)
    if runtimeRefresh then
        return runtimeRefresh:HandleCooldownChanged(
            _, spellID, baseSpellID, kind, category, startRecoveryCategory, itemID)
    end
end

local function OnCDMChargesChanged(_, spellID, baseSpellID)
    if runtimeRefresh then
        return runtimeRefresh:HandleChargesChanged(_, spellID, baseSpellID)
    end
end

ns.CDMResolvers.Subscribe("CDM:COOLDOWN_CHANGED", OnCDMCooldownChanged)
ns.CDMResolvers.Subscribe("CDM:CHARGES_CHANGED", OnCDMChargesChanged)

cdEventFrame:SetScript("OnUpdate", nil)

function CDMIcons:DisableRuntime()
    cdEventFrame:UnregisterAllEvents()
    cdEventFrame:SetScript("OnEvent", nil)
    cdEventFrame:SetScript("OnUpdate", nil)
    if updateScheduler then
        updateScheduler:Cancel()
        updateScheduler:SetBarsDirty(false)
    end
    DisableSpellRangeChecks()
end

function CDMIcons._BindDebugImports()
    local d = ns.CDMDebug
    if d then
        ChargeDebug           = d.Charge or ChargeDebug
    end
end
