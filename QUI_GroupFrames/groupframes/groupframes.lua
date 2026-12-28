local ADDON_NAME, ns = ...
local QUICore = ns.Addon
local LSM = ns.LSM
local Helpers = ns.Helpers
local Chrome = ns.QUI_GroupFrameChrome
local Order = ns.QUI_GroupFrameOrder
local IsSecretValue = Helpers.IsSecretValue
local SafeValue = Helpers.SafeValue
local SafeToNumber = Helpers.SafeToNumber
local issecretvalue = _G.issecretvalue
local GetDB = Helpers.CreateDBGetter("quiGroupFrames", true)

local GetCore = Helpers.GetCore

local type = type
local pairs = pairs
local ipairs = ipairs
local pcall = pcall
local wipe = wipe
local tostring = tostring
local table_sort = table.sort
local table_insert = table.insert
local table_concat = table.concat
local select = select
local format = format
local CreateFrame = CreateFrame
local InCombatLockdown = InCombatLockdown
local GetTime = GetTime
local hooksecurefunc = hooksecurefunc
local string_format = string.format
local math_floor = math.floor
local math_min = math.min
local math_max = math.max
local math_ceil = math.ceil

local UnitExists = UnitExists
local UnitHealth = UnitHealth
local UnitHealthMax = UnitHealthMax
local UnitPower = UnitPower
local UnitPowerMax = UnitPowerMax
local UnitClass = UnitClass
local UnitName = UnitName
local UnitIsDeadOrGhost = UnitIsDeadOrGhost
local UnitIsConnected = UnitIsConnected
local UnitGroupRolesAssigned = UnitGroupRolesAssigned
local UnitThreatSituation = UnitThreatSituation
local UnitGetTotalAbsorbs = UnitGetTotalAbsorbs
local UnitGetTotalHealAbsorbs = UnitGetTotalHealAbsorbs
local UnitIsUnit = UnitIsUnit
local UnitIsGhost = UnitIsGhost
local UnitGUID = UnitGUID
local GetNumGroupMembers = GetNumGroupMembers
local GetRaidRosterInfo = GetRaidRosterInfo
local RAID_CLASS_COLORS = RAID_CLASS_COLORS

local _state = {
    inInitSafeWindow = false,
    gruDeferredPending = false,
    cachedVDB_party = nil,
    cachedVDB_raid = nil,
    cachedModuleEnabled = false,
    lastMode = nil,
    rangeCheckTicker = nil,
    unitGuidCache = {},
    cachedMarkers = {},
    lastGroupRosterUpdateTime = 0,
    raidRosterSortCache = {},
    settingsGen = 0,
    rosterCacheGen = 0,
    roleCacheGen = 0,
    unitRoleCache = {},
    unitClassCache = {},
    unitPowerTypeCache = {},
    secretRoleUnits = {},
    unitPowerEventSubscribed = {},
    unitPowerEventApplied = {},
    powerRoleFiltered = false,
    powerUnitEvents = {
        UNIT_POWER_UPDATE = true,
        UNIT_POWER_FREQUENT = true,
        UNIT_MAXPOWER = true,
        UNIT_DISPLAYPOWER = true,
    },
    unitEventRegistrationEnabled = false,
    unitEventFrames = {},
    unitEventRegistered = {},
    rangeListenerFrames = {},
    healAbsorbThrottle = {},
    healthThrottle = {},
    unitEventActive = {
        UNIT_HEALTH = true,
        UNIT_MAXHEALTH = true,
        UNIT_POWER_UPDATE = true,
        UNIT_MAXPOWER = true,
        UNIT_DISPLAYPOWER = true,
        UNIT_ABSORB_AMOUNT_CHANGED = true,
        UNIT_HEAL_ABSORB_AMOUNT_CHANGED = true,
        UNIT_HEAL_PREDICTION = true,
        UNIT_NAME_UPDATE = true,
        UNIT_LEVEL = true,
        UNIT_CONNECTION = true,
        UNIT_THREAT_SITUATION_UPDATE = true,
        UNIT_FLAGS = true,
        UNIT_PHASE = true,
        UNIT_FACTION = true,
        INCOMING_RESURRECT_CHANGED = true,
        INCOMING_SUMMON_CHANGED = true,
    },
    unitEventList = {
        "UNIT_HEALTH",
        "UNIT_MAXHEALTH",
        "UNIT_POWER_UPDATE",
        "UNIT_POWER_FREQUENT",
        "UNIT_MAXPOWER",
        "UNIT_DISPLAYPOWER",
        "UNIT_ABSORB_AMOUNT_CHANGED",
        "UNIT_HEAL_ABSORB_AMOUNT_CHANGED",
        "UNIT_HEAL_PREDICTION",
        "UNIT_NAME_UPDATE",
        "UNIT_LEVEL",
        "UNIT_CONNECTION",
        "UNIT_THREAT_SITUATION_UPDATE",
        "UNIT_FLAGS",
        "UNIT_PHASE",
        "UNIT_FACTION",
        "INCOMING_RESURRECT_CHANGED",
        "INCOMING_SUMMON_CHANGED",
        "PLAYER_FLAGS_CHANGED",
        "UNIT_CLASSIFICATION_CHANGED",
    },
    defaultColors = ns.QUI_GroupFrameChrome.DEFAULT_COLORS,
    backdropReapplyInterval = 0.5,
}

local QUI_GF = {}
ns.QUI_GroupFrames = QUI_GF
_G.QUI_GroupFrames = QUI_GF

QUI_GF.headers = {}
QUI_GF.raidGroupHeaders = {}
QUI_GF.anchorFrames = {}
QUI_GF.spotlightHeader = nil
QUI_GF.spotlightContainer = nil
QUI_GF.allFrames = {}
QUI_GF.unitFrameMap = {}
QUI_GF.initialized = false
QUI_GF.testMode = false
QUI_GF.editMode = false

local function AddFrameToMap(unit, frame)
    if not unit or not frame then return end
    local list = QUI_GF.unitFrameMap[unit]
    if list then
        for i = 1, #list do
            if list[i] == frame then return end
        end
        list[#list + 1] = frame
    else
        QUI_GF.unitFrameMap[unit] = { frame }
        if _state.RegisterUnitEventsForUnit
            and not (_state.unitEventRegistered and _state.unitEventRegistered[unit])
        then
            _state.RegisterUnitEventsForUnit(unit)
        end
    end
    local targetedSpells = ns.QUI_GroupFrameTargetedSpells
    if targetedSpells and targetedSpells.PrepareFrame then
        targetedSpells:PrepareFrame(frame, #QUI_GF.unitFrameMap[unit])
    end
end

local function RemoveFrameFromMap(unit, frame)
    if not unit or not frame then return end
    local list = QUI_GF.unitFrameMap[unit]
    if not list then return end
    for i = #list, 1, -1 do
        if list[i] == frame then
            table.remove(list, i)
        end
    end
    if #list == 0 then
        QUI_GF.unitFrameMap[unit] = nil
        if _state.UnregisterUnitEventsForUnit then
            _state.UnregisterUnitEventsForUnit(unit)
        end
    end
end

QUI_GF.AddFrameToMap = AddFrameToMap
QUI_GF.RemoveFrameFromMap = RemoveFrameFromMap

local frameState, GetFrameState = Helpers.CreateStateTable()

function _state.ClearFrameCaches(frame)
    if not frame then return end
    frame._lastBackdropColorR = nil
    frame._lastBackdropColorG = nil
    frame._lastBackdropColorB = nil
    frame._lastBackdropColorA = nil
    frame._lastHealthBarAlpha = nil
    frame._lastDarkModeGen = nil
    frame._lastHealthColorR = nil
    frame._lastHealthColorG = nil
    frame._lastHealthColorB = nil
    frame._lastHealthColorA = nil
    frame._lastHealthTextR = nil
    frame._lastHealthTextG = nil
    frame._lastHealthTextB = nil
    frame._lastHealthTextA = nil
    frame._lastHealthTextEmpty = nil
    frame._lastStatusKey = nil
    frame._cachedLifeConnected = nil
    frame._cachedLifeDead = nil
    frame._cachedLifeGhost = nil
    frame._cachedPowerLifeConnected = nil
    frame._cachedPowerLifeDead = nil
    frame._cachedPowerLifeGhost = nil
    frame._cachedLifeGate = nil
    frame._cachedLifeGateFeeder = nil
    frame._cachedClassGen = nil
    frame._cachedClassUnit = nil
    frame._cachedClassR = nil
    frame._cachedClassG = nil
    frame._cachedClassB = nil
    frame._cachedRole = nil
    frame._cachedRoleGen = nil
    frame._cachedRoleUnit = nil
    frame._cachedPowerShown = nil
    frame._cachedPowerType = nil
    frame._cachedPowerTypeGen = nil
    frame._cachedPowerTypeUnit = nil
    frame._lastMaxPower = nil
    frame._lastPowerColorR = nil
    frame._lastPowerColorG = nil
    frame._lastPowerColorB = nil
    frame._lastPowerColorA = nil
    frame._lastAbsorbMaxHP = nil
    frame._lastAbsorbShown = nil
    frame._lastAbsorbColorR = nil
    frame._lastAbsorbColorG = nil
    frame._lastAbsorbColorB = nil
    frame._lastAbsorbColorA = nil
    frame._lastHealAbsorbMaxHP = nil
    frame._lastHealAbsorbShown = nil
    frame._lastHealAbsorbColorR = nil
    frame._lastHealAbsorbColorG = nil
    frame._lastHealAbsorbColorB = nil
    frame._lastHealAbsorbColorA = nil
    frame._lastHealPredMaxHP = nil
    frame._lastHealPredShown = nil
    frame._lastHealPredColorR = nil
    frame._lastHealPredColorG = nil
    frame._lastHealPredColorB = nil
    frame._lastHealPredColorA = nil
end

function _state.ClearUnitPowerTypeCache(unit)
    if not unit then return end
    _state.unitPowerTypeCache[unit] = nil
    local frames = QUI_GF.unitFrameMap[unit]
    if frames then
        for i = 1, #frames do
            local f = frames[i]
            f._cachedPowerType = nil
            f._cachedPowerTypeGen = nil
            f._cachedPowerTypeUnit = nil
            f._lastMaxPower = nil
        end
    end
end

function _state.ClearUnitCaches(unit)
    if not unit then return end
    _state.unitRoleCache[unit] = nil
    _state.unitClassCache[unit] = nil
    _state.unitPowerTypeCache[unit] = nil
    if not QUI_GF.unitFrameMap[unit] then
        _state.secretRoleUnits[unit] = nil
    end
end

function _state.InvalidateRoleCache()
    _state.roleCacheGen = _state.roleCacheGen + 1
    if wipe then
        wipe(_state.unitRoleCache)
        wipe(_state.secretRoleUnits)
    else
        _state.unitRoleCache = {}
        _state.secretRoleUnits = {}
    end
end

function _state.InvalidateRosterCaches()
    _state.rosterCacheGen = _state.rosterCacheGen + 1
    _state.roleCacheGen = _state.roleCacheGen + 1
    if wipe then
        wipe(_state.unitRoleCache)
        wipe(_state.unitClassCache)
        wipe(_state.unitPowerTypeCache)
        wipe(_state.secretRoleUnits)
    else
        _state.unitRoleCache = {}
        _state.unitClassCache = {}
        _state.unitPowerTypeCache = {}
        _state.secretRoleUnits = {}
    end
end

function _state.GetCachedUnitRole(unit, frame)
    local gen = _state.roleCacheGen
    if frame and frame._cachedRoleGen == gen
        and frame._cachedRoleUnit == unit
        and frame._cachedRole ~= nil
    then
        return frame._cachedRole, false
    end
    local cached = _state.unitRoleCache[unit]
    if cached ~= nil then
        if frame then
            frame._cachedRoleGen = gen
            frame._cachedRoleUnit = unit
            frame._cachedRole = cached
        end
        return cached, false
    end
    local rawRole = UnitGroupRolesAssigned(unit)
    if IsSecretValue(rawRole) then
        _state.secretRoleUnits[unit] = true -- @secret-policy: reject-secret-cache
        return nil, true -- @secret-policy: reject-secret-cache
    end
    local role = rawRole or "NONE"
    _state.unitRoleCache[unit] = role
    if frame then
        frame._cachedRoleGen = gen
        frame._cachedRoleUnit = unit
        frame._cachedRole = role
    end
    return role, false
end

function _state.GetUnitClassColor(unit, frame)
    local gen = _state.rosterCacheGen
    if frame and frame._cachedClassGen == gen
        and frame._cachedClassUnit == unit
        and frame._cachedClassR ~= nil
    then
        return frame._cachedClassR, frame._cachedClassG, frame._cachedClassB
    end
    local class = _state.unitClassCache[unit]
    if class == nil then
        local _, rawClass = UnitClass(unit)
        -- @secret-policy: collapse-only — never cache secret class tokens; fallback color below
        if IsSecretValue(rawClass) then
            rawClass = nil
        elseif rawClass then
            _state.unitClassCache[unit] = rawClass
        end
        class = rawClass
    end
    local cc = class and RAID_CLASS_COLORS and RAID_CLASS_COLORS[class]
    if cc then
        if frame then
            frame._cachedClassGen = gen
            frame._cachedClassUnit = unit
            frame._cachedClassR = cc.r
            frame._cachedClassG = cc.g
            frame._cachedClassB = cc.b
        end
        return cc.r, cc.g, cc.b
    end
    return nil
end

function _state.GetCachedUnitPowerType(unit, frame)
    local gen = _state.rosterCacheGen
    if frame and frame._cachedPowerTypeGen == gen
        and frame._cachedPowerTypeUnit == unit
        and frame._cachedPowerType ~= nil
    then
        return frame._cachedPowerType
    end
    local powerType = _state.unitPowerTypeCache[unit]
    if powerType == nil then
        local rawPowerType = UnitPowerType(unit)
        if IsSecretValue(rawPowerType) then
            return nil -- @secret-policy: reject-secret-cache
        end
        if rawPowerType ~= nil then
            _state.unitPowerTypeCache[unit] = rawPowerType
        end
        powerType = rawPowerType
    end
    if powerType ~= nil and frame then
        frame._cachedPowerTypeGen = gen
        frame._cachedPowerTypeUnit = unit
        frame._cachedPowerType = powerType
    end
    return powerType
end

function QUI_GF.GetFrameUnit(frame)
    if not frame then return nil end
    local state = frameState[frame]
    if state and state.groupUnit then return state.groupUnit end
    return frame.previewUnit
end

function QUI_GF.SetFrameUnit(frame, unit)
    if not frame then return end
    local state = GetFrameState(frame)
    if state.groupUnit ~= unit then
        if QUI_GF.Status then QUI_GF.Status.Clear(frame) end
        if _state and _state.ClearFrameCaches then _state.ClearFrameCaches(frame) end
    end
    state.groupUnit = unit
end

local RAID_SECTION_ROLE_ORDER = Order.roles.tokens
local MAX_RAID_SECTION_HEADERS = #Order.classes.tokens + 1 -- one section for unknown classes
local GetRaidDisplaySections
local GetRaidSectionUnitsPerColumn
local CalculateRaidSectionHeaderSize

local powerThrottle = {}
local absorbThrottle = {}
local healPredThrottle = {}
local THROTTLE_INTERVAL = 0.1

ns.QUI_GroupFrameIconLayout.HEADER_INIT_CONFIG_FUNC = [[
        local header = self:GetParent()
        local w = header:GetAttribute("qui-unit-width") or 200
        local h = header:GetAttribute("qui-unit-height") or 40
        self:SetWidth(w)
        self:SetHeight(h)
        self:SetAttribute("*type1", "target")
        self:SetAttribute("*type2", "togglemenu")
        RegisterUnitWatch(self)
        self:GetParent():CallMethod("QUI_OnChildCreated", self:GetName())
    ]]

function ns.QUI_GroupFrameIconLayout.ConfigureHeaderInitialization(header, initConfigFunc)
    if not (ns.Client and ns.Client.restrictedExecutionUnavailable) then
        header:SetAttribute("initialConfigFunction", initConfigFunc)
        return
    end
    header:SetAttribute("initialConfigFunction", nil)
    header:SetAttribute("_initialAttributeNames", "*type1,*type2")
    header:SetAttribute("_initialAttribute-*type1", "target")
    header:SetAttribute("_initialAttribute-*type2", "togglemenu")
    if not header._quiNativeChildHook then
        header._quiNativeChildHook = true
        header:HookScript("OnAttributeChanged", function(self, name, child)
            if not name:match("^child%d+$") or not child
                or (InCombatLockdown() and not _state.inInitSafeWindow) then return end
            child:SetSize(self:GetAttribute("qui-unit-width") or 200, self:GetAttribute("qui-unit-height") or 40)
            ns.QUI_GroupFrames:InitializeHeaderChild(child)
        end)
    end
end

function ns.QUI_GroupFrameIconLayout.PreallocateHeaderChildren(header, count)
    if not (ns.Client and ns.Client.restrictedExecutionUnavailable)
        or (InCombatLockdown() and not _state.inInitSafeWindow) then return end
    if header:GetAttribute("child" .. count) then return end
    local attributes = { "showSolo", "showPlayer", "startingIndex", "maxColumns", "unitsPerColumn" }
    local saved = {}
    for _, name in ipairs(attributes) do saved[name] = header:GetAttribute(name) end
    local shown = header:IsShown()
    header:Hide()
    header:SetAttribute("showSolo", true)
    header:SetAttribute("showPlayer", true)
    header:SetAttribute("maxColumns", 1)
    header:SetAttribute("unitsPerColumn", count)
    header:SetAttribute("startingIndex", -count)
    header:Show()
    header:Hide()
    for _, name in ipairs(attributes) do header:SetAttribute(name, saved[name]) end
    if shown then header:Show() end
end

local GetCachedBackdrop    = Chrome.GetCachedBackdrop
local EnsureBackdrop       = Chrome.EnsureBackdrop
local SetBackdropFillColor = Chrome.SetBackdropFillColor

local gruCoalesceFrame = CreateFrame("Frame")
gruCoalesceFrame:Hide()

local COLORS = {
    BLACK   = { 0, 0, 0, 1 },
    WHITE   = { 1, 1, 1, 1 },
    DEAD    = { 0.5, 0.5, 0.5, 1 },
    OFFLINE = { 0.4, 0.4, 0.4, 1 },
    GHOST   = { 0.6, 0.6, 0.6, 1 },
}

local _dispel = {
    defaultColors = ns.QUI_GroupFrameIconLayout.DISPEL_DEFAULT_COLORS,
    allEnums = {1, 2, 3, 4, 9, 11},
    enumNames = {
        [1] = "Magic", [2] = "Curse", [3] = "Disease", [4] = "Poison",
        [9] = "Bleed", [11] = "Bleed",
    },
    colorCurves = {},
    gradientCurves = {},
    iconCurves = {},
    cachedColors = {},
    auraBorderCurves = {},
    borderKeys = {"borderTop", "borderBottom", "borderLeft", "borderRight"},
}

local GetDispelColors
local InvalidateDispelColors
local UpdateSelectiveEvents
local UpdateDarkModeVisuals

local function DispelContextKey(isRaid)
    return isRaid and "raid" or "party"
end

local function GetDispelColorCurve(isRaid, opacity)
    local key = DispelContextKey(isRaid)
    if _dispel.colorCurves[key] then return _dispel.colorCurves[key] end
    if not C_CurveUtil or not C_CurveUtil.CreateColorCurve then return nil end
    local colors = GetDispelColors(isRaid)
    local curve = C_CurveUtil.CreateColorCurve()
    curve:SetType(Enum.LuaCurveType.Step)
    curve:AddPoint(0, CreateColor(0, 0, 0, 0))
    for _, enumVal in ipairs(_dispel.allEnums) do
        local typeName = _dispel.enumNames[enumVal]
        local c = typeName and colors[typeName]
        if c then
            curve:AddPoint(enumVal, CreateColor(c[1], c[2], c[3], opacity or 0.8))
        end
    end
    _dispel.colorCurves[key] = curve
    return curve
end

-- Like GetDispelColorCurve but at full alpha: the awareness gradient's
-- strength is the texture's own alpha ramp times gradientOpacity, so the
-- curve only supplies the type color. Lives on _dispel rather than a local:
-- this chunk is at Lua's 200-local ceiling.
function _dispel.GetGradientCurve(isRaid)
    local key = DispelContextKey(isRaid)
    if _dispel.gradientCurves[key] then return _dispel.gradientCurves[key] end
    if not C_CurveUtil or not C_CurveUtil.CreateColorCurve then return nil end
    local colors = GetDispelColors(isRaid)
    local curve = C_CurveUtil.CreateColorCurve()
    curve:SetType(Enum.LuaCurveType.Step)
    curve:AddPoint(0, CreateColor(0, 0, 0, 0))
    for _, enumVal in ipairs(_dispel.allEnums) do
        local typeName = _dispel.enumNames[enumVal]
        local c = typeName and colors[typeName]
        if c then
            curve:AddPoint(enumVal, CreateColor(c[1], c[2], c[3], 1))
        end
    end
    _dispel.gradientCurves[key] = curve
    return curve
end

local POWER_COLORS = {
    [0]  = { 0, 0.50, 1 },
    [1]  = { 1, 0, 0 },
    [2]  = { 1, 0.5, 0.25 },
    [3]  = { 1, 1, 0 },
    [6]  = { 0, 0.82, 1 },
    [8]  = { 0.3, 0.52, 0.9 },
    [11] = { 0, 0.5, 1 },
    [13] = { 0.4, 0, 0.8 },
    [17] = { 0.79, 0.26, 0.99 },
    [18] = { 1, 0.61, 0 },
}

local function IsNPCPartyMember(unit)
    return UnitExists(unit) and not UnitIsPlayer(unit)
end

local _pending = {
    resize = false,
    resizeForce = false,
    refreshSettings = false,
    visibilityUpdate = false,
    headerRosterRefresh = false,
    registerClicks = false,
    groupReflow = false,
    anchorUpdate = false,
    markerUpdate = false,
}

local function IsMultiHeaderMode()
    local db = GetDB()
    if not db then return false end
    local raidVdb = db.raid or db
    local raidLayout = raidVdb and raidVdb.layout
    local groupBy = raidLayout and raidLayout.groupBy or "GROUP"
    return groupBy == "GROUP"
end

local function GetSettings()
    return GetDB()
end

-- Profiles saved before the individual switches inherit the master.
function QUI_GF:IsScopeEnabled(scope)
    local db = GetSettings()
    return db and db.enabled and (not db[scope] or db[scope].enabled ~= false)
end

local function GetPartySelfFirst(db)
    db = db or GetSettings()
    if not db then return false end
    if db.partySelfFirst ~= nil then
        return db.partySelfFirst == true
    end
    return db.selfFirst == true
end

local function GetRaidSelfFirst(db)
    db = db or GetSettings()
    if not db then return false end
    if db.raidSelfFirst ~= nil then
        return db.raidSelfFirst == true
    end
    return db.selfFirst == true
end

-- Hidden players: user-maintained name list (db.hiddenPlayers) whose frames
-- are removed from the party/raid headers entirely. The secure header only
-- has include-filters (nameList/groupFilter/roleFilter), so exclusion is
-- expressed by computing include-lists that omit these names. Parse result
-- is cached on the raw string so roster-burst callers don't re-split.
do  -- do-block: keeps the cache upvalues off the main chunk's 200-local budget
    local cacheKey, cacheSet
    _state.GetHiddenPlayerSet = function(db)
        db = db or GetSettings()
        local raw = db and db.hiddenPlayers
        if type(raw) ~= "string" or raw == "" then return nil end
        if raw ~= cacheKey then
            cacheKey = raw
            cacheSet = Helpers.ParseNameListString(raw)
        end
        return cacheSet
    end
end

local function UseRaidSectionHeaders(db)
    db = db or GetSettings()
    if not db then return false end
    local raidVdb = db.raid or db
    local layout = raidVdb and raidVdb.layout
    return IsMultiHeaderMode()
        or GetRaidSelfFirst(db)
        or _state.IsRaidGroupLimitEnabled(layout)
        -- Hidden players need computed nameLists in every raid mode, so the
        -- single groupFilter-driven raid header can't be used.
        or _state.GetHiddenPlayerSet(db) ~= nil
end

_state.UseRaidNameListSections = function(db, layout)
    db = db or GetSettings()
    if not layout and db then
        local raidVdb = db.raid or db
        layout = raidVdb and raidVdb.layout
    end
    if GetRaidSelfFirst(db) then
        return true
    end
    -- A non-empty hidden-players list forces nameList sections: every raid
    -- section header is driven from a computed nameList and
    -- GetRaidDisplaySections skips the hidden names.
    if _state.GetHiddenPlayerSet(db) ~= nil then
        return true
    end
    return _state.IsRaidGroupLimitEnabled(layout)
        and (layout.groupBy or "GROUP") ~= "GROUP"
end

local function GetLayoutGrowDirection(layout, fallback)
    local grow = layout and layout.growDirection
    if grow == "UP" or grow == "DOWN" or grow == "LEFT" or grow == "RIGHT" then
        return grow
    end

    local orientation = layout and layout.orientation
    if orientation == "HORIZONTAL" then
        return "RIGHT"
    elseif orientation == "VERTICAL" then
        return "DOWN"
    end

    return fallback or "DOWN"
end

-- Raid group limits. Two independent layout toggles cap which subgroups the
-- raid headers show:
--   limitGroupsByRaidSize  -> groups 1-4 in Mythic (difficulty 16), 1-6 elsewhere
--   hideBenchGroupsInMythic -> groups 1-6 in Mythic only (7-8 are the bench),
--                             no cap outside Mythic
-- When both are on the stricter cap wins. Either toggle forces the
-- section-header / nameList paths (see UseRaidSectionHeaders) so the cap
-- applies in every Group By mode, including flat layouts.
_state.IsRaidGroupLimitEnabled = function(layout)
    if not layout then return false end
    return layout.limitGroupsByRaidSize == true
        or layout.hideBenchGroupsInMythic == true
end

_state.GetRaidGroupLimit = function(layout)
    if not _state.IsRaidGroupLimitEnabled(layout) then
        return 8
    end

    local difficultyID = _G.GetInstanceInfo and select(3, _G.GetInstanceInfo())
    local isMythic = (difficultyID == 16)
    if layout.limitGroupsByRaidSize == true then
        return isMythic and 4 or 6
    end
    return isMythic and 6 or 8
end

_state.GetRaidGroupFilterString = function(layout)
    local limit = _state.GetRaidGroupLimit(layout)
    if limit == 4 then
        return "1,2,3,4"
    elseif limit == 6 then
        return "1,2,3,4,5,6"
    end
    return "1,2,3,4,5,6,7,8"
end

_state.IsRaidSubgroupAllowed = function(subgroup, layout)
    local limit = _state.GetRaidGroupLimit(layout)
    if limit >= 8 then
        return true
    end
    subgroup = tonumber(subgroup)
    return subgroup ~= nil and subgroup >= 1 and subgroup <= limit
end

local function GetRaidColumnAnchorPoint(layout, grow)
    local horizontal = (grow == "LEFT" or grow == "RIGHT")
    if horizontal then
        return "TOP"
    end

    local groupGrow = layout and layout.groupGrowDirection
    if groupGrow == "LEFT" then
        return "RIGHT"
    end
    return "LEFT"
end

local function GetVisualDB(isRaid)
    if isRaid then
        if _state.cachedVDB_raid then return _state.cachedVDB_raid end
    else
        if _state.cachedVDB_party then return _state.cachedVDB_party end
    end
    local db = GetDB()
    if not db then return nil end
    if isRaid then
        _state.cachedVDB_raid = db.raid or db
        return _state.cachedVDB_raid
    else
        _state.cachedVDB_party = db.party or db
        return _state.cachedVDB_party
    end
end

local function GetGeneralSettings(isRaid)
    local vdb = GetVisualDB(isRaid)
    return vdb and vdb.general
end

local function GetLayoutSettings(isRaid)
    local vdb = GetVisualDB(isRaid)
    return vdb and vdb.layout
end

local function GetHealthSettings(isRaid)
    local vdb = GetVisualDB(isRaid)
    return vdb and vdb.health
end

local function GetHealthFillDirection(isRaid)
    local vdb = GetVisualDB(isRaid)
    local h = vdb and vdb.health
    return h and h.healthFillDirection or "HORIZONTAL"
end

local function GetPowerSettings(isRaid)
    local vdb = GetVisualDB(isRaid)
    return vdb and vdb.power
end

local function GetNameSettings(isRaid)
    local vdb = GetVisualDB(isRaid)
    return vdb and vdb.name
end

local function GetIndicatorSettings(isRaid)
    local vdb = GetVisualDB(isRaid)
    return vdb and vdb.indicators
end

local function GetHealerSettings(isRaid)
    local vdb = GetVisualDB(isRaid)
    return vdb and vdb.healer
end

GetDispelColors = function(isRaid)
    local key = DispelContextKey(isRaid)
    if _dispel.cachedColors[key] then return _dispel.cachedColors[key] end
    local hs = GetHealerSettings(isRaid)
    local dbColors = hs and hs.dispelOverlay and hs.dispelOverlay.colors
    if not dbColors then
        _dispel.cachedColors[key] = _dispel.defaultColors
        return _dispel.defaultColors
    end
    _dispel.cachedColors[key] = {
        Magic   = dbColors.Magic   or _dispel.defaultColors.Magic,
        Curse   = dbColors.Curse   or _dispel.defaultColors.Curse,
        Disease = dbColors.Disease or _dispel.defaultColors.Disease,
        Poison  = dbColors.Poison  or _dispel.defaultColors.Poison,
        Bleed   = dbColors.Bleed   or _dispel.defaultColors.Bleed,
    }
    return _dispel.cachedColors[key]
end

InvalidateDispelColors = function()
    _dispel.cachedColors = {}
    _dispel.colorCurves = {}
    _dispel.gradientCurves = {}
    _dispel.auraBorderCurves = {}
end

-- >>> QUI_TEST_EXTRACT GetAuraBorderColorCurve (sentinel used by
ns.QUI_GroupFrameAuraBorderCurve = function(isRaid)
    local vdb = GetVisualDB(isRaid)
    local auras = vdb and vdb.auras
    if not auras or auras.debuffBorderByType ~= true then return nil end
    local key = isRaid and "raid" or "party"
    if _dispel.auraBorderCurves[key] then return _dispel.auraBorderCurves[key] end
    if not C_CurveUtil or not C_CurveUtil.CreateColorCurve then return nil end
    local colors = GetDispelColors(isRaid)
    local sr, sg, sb, sa = 0, 0, 0, 1
    if ns.Helpers and ns.Helpers.GetSkinBorderColor then
        sr, sg, sb, sa = ns.Helpers.GetSkinBorderColor()
    end
    local curve = C_CurveUtil.CreateColorCurve()
    curve:SetType(Enum.LuaCurveType.Step)
    curve:AddPoint(0, CreateColor(sr, sg, sb, sa))
    for _, enumVal in ipairs(_dispel.allEnums) do
        local typeName = _dispel.enumNames[enumVal]
        local c = typeName and colors[typeName]
        if c then
            curve:AddPoint(enumVal, CreateColor(c[1], c[2], c[3], 1))
        end
    end
    _dispel.auraBorderCurves[key] = curve
    return curve
end
-- <<< QUI_TEST_EXTRACT GetAuraBorderColorCurve

local function GetRangeSettings(isRaid)
    local vdb = GetVisualDB(isRaid)
    return vdb and vdb.range
end

local function GetPortraitSettings(isRaid)
    local vdb = GetVisualDB(isRaid)
    return vdb and vdb.portrait
end

local function GetFontPath(isRaid)
    return Chrome.FontPath(GetGeneralSettings(isRaid))
end

local function GetFontOutline(isRaid)
    return Chrome.FontOutline(GetGeneralSettings(isRaid))
end

local function GetTexturePath(textureName, isRaid)
    return Chrome.TexturePath(textureName, GetGeneralSettings(isRaid))
end

local function ApplyStatusBarTexture(statusBar, textureName, isRaid)
    return Chrome.ApplyStatusBarTexture(statusBar, textureName, GetGeneralSettings(isRaid))
end

-- it from there via the QUI_TEST_EXTRACT sentinel.
local ApplyOverlayBar = Chrome.ApplyOverlayBar
local function InvalidateCache()
    _state.cachedVDB_party = nil
    _state.cachedVDB_raid = nil
    _state.partyFade, _state.raidFade = nil, nil
    _state.settingsGen = _state.settingsGen + 1
    _state.InvalidateRosterCaches()
    InvalidateDispelColors()
    local Render = ns.QUI_GroupFrameAuraRender
    if Render and Render.InvalidateSkinCache then
        Render.InvalidateSkinCache()
    end
end

local GetTextAnchorInfo = Chrome.TextAnchorInfo

function _state.FormatLevelText(unit)
    local ok, text = pcall(function()
        local level = UnitLevel(unit)
        if not level then return "" end
        if level < 0 then return "??" end
        if level == 0 then return "" end
        return tostring(level)
    end)
    return ok and text or ""
end

function _state.UpdateLevelText(frame)
    if not frame or not frame.levelText then return end
    local unit = QUI_GF.GetFrameUnit(frame)
    if not unit then return end

    local nameSettings = GetNameSettings(frame._isRaid)
    if not nameSettings or nameSettings.showLevel ~= true then
        frame.levelText:SetText("")
        frame.levelText:Hide()
        return
    end

    if not UnitExists(unit) then
        frame.levelText:SetText("")
        frame.levelText:Hide()
        return
    end

    local text = _state.FormatLevelText(unit)
    if text == "" then
        frame.levelText:SetText("")
        frame.levelText:Hide()
        return
    end

    frame.levelText:SetText(text)
    local tc = nameSettings.levelTextColor or COLORS.WHITE
    frame.levelText:SetTextColor(tc[1] or 1, tc[2] or 1, tc[3] or 1, tc[4] or 1)
    frame.levelText:Show()
end

local function GetHealthPct(unit)
    return UnitHealthPercent(unit, true, CurveConstants.ScaleTo100)
end

local function GetGroupSize()
    if IsInGroup() then
        return GetNumGroupMembers()
    end
    return 0
end

local function GetGroupMode()
    if IsInRaid and IsInRaid() then
        local size = GetNumGroupMembers and GetNumGroupMembers() or 0
        if size > 25 then return "large" end
        if size > 15 then return "medium" end
        return "small"
    end
    return "party"
end

local function GetFrameDimensions(mode)
    local isRaid = (mode ~= "party")
    return Chrome.FrameDimensions(GetVisualDB(isRaid), mode)
end

local function CalculateHeaderSize(db, memberCount)
    if not db or not memberCount or memberCount <= 0 then return 100, 40 end

    local isRaid = memberCount > 5
    local vdb = isRaid and (db.raid or db) or (db.party or db)
    local layout = vdb.layout or (isRaid and db.raidLayout or db.partyLayout) or db.layout
    local spacing = layout and layout.spacing or 2
    local groupSpacing = layout and layout.groupSpacing or 10
    local grow = GetLayoutGrowDirection(layout, "DOWN")

    local mode
    if memberCount <= 5 then mode = "party"
    elseif memberCount <= 15 then mode = "small"
    elseif memberCount <= 25 then mode = "medium"
    else mode = "large"
    end

    local w, h = GetFrameDimensions(mode)

    local groupBy = layout and layout.groupBy or "GROUP"
    local isFlat = (groupBy == "NONE")
    local framesPerGroup = isFlat and (layout and layout.unitsPerFlat or 5) or 5
    local numGroups = math.ceil(memberCount / framesPerGroup)
    local framesInTallestGroup = math_min(memberCount, framesPerGroup)
    local colSpacing = isFlat and spacing or groupSpacing

    local horizontal = (grow == "LEFT" or grow == "RIGHT")
    local totalW, totalH

    if horizontal then
        totalW = framesInTallestGroup * w + (framesInTallestGroup - 1) * spacing
        totalH = numGroups * h + (numGroups - 1) * colSpacing
    else
        totalW = numGroups * w + (numGroups - 1) * colSpacing
        totalH = framesInTallestGroup * h + (framesInTallestGroup - 1) * spacing
    end

    return math_max(totalW, 100), math_max(totalH, 40)
end

QUI_GF.GetVisualDB = GetVisualDB
QUI_GF.CalculateHeaderSize = CalculateHeaderSize

function _state.TooltipsSuppressed(general)
    if not general or general.showTooltips == false then return true end
    return general.hideTooltipsInCombat == true and InCombatLockdown()
end

local function ShowUnitTooltip(frame)
    if not Helpers.CanAccessFrame(GameTooltip) then return end
    local general = GetGeneralSettings(frame._isRaid)
    if _state.TooltipsSuppressed(general) then return end
    local unit = QUI_GF.GetFrameUnit(frame)
    if not unit or not UnitExists(unit) then return end
    GameTooltip:SetOwner(frame, "ANCHOR_RIGHT")
    GameTooltip:SetUnit(unit)
    GameTooltip:Show()
end

local function HideUnitTooltip()
    local t = _state._tooltipTimer
    if t then t:Cancel(); _state._tooltipTimer = nil end
    _state._tooltipPending = nil
    if Helpers.CanAccessFrame(GameTooltip) then GameTooltip:Hide() end
end

-- Combat start: drop a group-frame tooltip that is already open (or pending)
-- when the owning frame's profile asks for tooltips to stay hidden in combat.
function _state.HideUnitTooltipOnCombatStart()
    local frame = _state._tooltipPending
    if not frame then
        if not Helpers.CanAccessFrame(GameTooltip) or not GameTooltip:IsShown() then return end
        frame = GameTooltip:GetOwner()
    end
    if not Helpers.CanAccessFrame(frame) or not QUI_GF.GetFrameUnit(frame) then return end
    local general = GetGeneralSettings(frame._isRaid)
    if general and general.hideTooltipsInCombat == true then
        HideUnitTooltip()
    end
end

local function GetHealthBarColor(unit, isRaid, frame)
    local general = GetGeneralSettings(isRaid)
    if general and general.darkMode then
        local c = general.darkModeHealthColor or _state.defaultColors.darkHealth
        return c[1], c[2], c[3], c[4] or 1
    end

    if general and general.useClassColor ~= false then
        local r, g, b = _state.GetUnitClassColor(unit, frame)
        if r then
            return r, g, b, 1
        end
    end

    local c = general and general.healthBarColor
    if c then
        return c[1], c[2], c[3], c[4] or 1
    end
    return 0.2, 0.8, 0.2, 1
end

local function GetPowerBarColor(unit, isRaid, frame)
    local db = GetPowerSettings(isRaid)
    if db and not db.powerBarUsePowerColor then
        local c = db.powerBarColor or _state.defaultColors.powerBar
        return c[1], c[2], c[3], c[4] or 1
    end

    local powerType = _state.GetCachedUnitPowerType(unit, frame)
    if powerType then
        local c = POWER_COLORS[powerType]
        if c then return c[1], c[2], c[3], 1 end
    end
    return 0, 0.5, 1, 1
end

local function NormalizeUnitFlag(value, fallback)
    if IsSecretValue(value) then
        return fallback or false
    end
    return value and true or false
end

local function GetUnitLifeState(unit)
    local isConnected = NormalizeUnitFlag(UnitIsConnected(unit), true)
    if not isConnected and IsNPCPartyMember(unit) then
        isConnected = true
    end

    local isDeadOrGhost = NormalizeUnitFlag(UnitIsDeadOrGhost(unit), false)
    local isGhost = false
    if isDeadOrGhost then
        isGhost = NormalizeUnitFlag(UnitIsGhost(unit), false)
    end

    return isConnected, isDeadOrGhost, isGhost
end
_state.GetUnitLifeState = GetUnitLifeState

local function UpdateHealth(frame)
    if not frame then return end
    local unit = QUI_GF.GetFrameUnit(frame)
    if not unit then return end

    local Feeder = ns.QUI_GFDispelFeeder

    if not UnitExists(unit) then
        frame._cachedLifeConnected = nil
        frame._cachedLifeDead = nil
        frame._cachedLifeGhost = nil
        _state.ResetAlpha(frame, true)
        if frame.healthBar then frame.healthBar:SetValue(0) end
        local Render = ns.QUI_GroupFrameAuraRender
        if Render and Render.SyncHealthBarTint then
            Render:SyncHealthBarTint(frame, 0, false)
        end
        if frame.healthText and not frame._lastHealthTextEmpty then
            frame._lastHealthTextEmpty = true
            frame.healthText:SetText("")
        end
        local feederObj = frame._quiDispelFeeder
        if feederObj and Feeder and Feeder.SetLifeGate
            and (frame._cachedLifeGate ~= false or frame._cachedLifeGateFeeder ~= feederObj)
        then
            if Feeder.SetLifeGate(frame, false) ~= false then
                frame._cachedLifeGate = false
                frame._cachedLifeGateFeeder = feederObj
            else
                frame._cachedLifeGate = nil
                frame._cachedLifeGateFeeder = nil
            end
        end
        return
    end

    local isConnected, isDeadOrGhost, isGhost = GetUnitLifeState(unit)
    local lifeChanged = frame._cachedLifeConnected ~= isConnected
        or frame._cachedLifeDead ~= isDeadOrGhost
        or frame._cachedLifeGhost ~= isGhost
    if lifeChanged then
        frame._cachedLifeConnected = isConnected
        frame._cachedLifeDead = isDeadOrGhost
        frame._cachedLifeGhost = isGhost
        frame._cachedPowerLifeConnected = nil
    end

    local settingsGen = _state and _state.settingsGen or 0
    if lifeChanged or frame._lastDarkModeGen ~= settingsGen then
        frame._lastDarkModeGen = settingsGen
        UpdateDarkModeVisuals(frame)
    end

    -- Legacy dispel-overlay parity: dead/ghost units wear no dispel visuals.
    -- Aura presence itself stays engine-driven inside the feeder slots.
    local lifeGate = not isDeadOrGhost
    local feederObj = frame._quiDispelFeeder
    if feederObj and Feeder and Feeder.SetLifeGate
        and (frame._cachedLifeGate ~= lifeGate or frame._cachedLifeGateFeeder ~= feederObj)
    then
        if Feeder.SetLifeGate(frame, lifeGate) ~= false then
            frame._cachedLifeGate = lifeGate
            frame._cachedLifeGateFeeder = feederObj
        else
            frame._cachedLifeGate = nil
            frame._cachedLifeGateFeeder = nil
        end
    end

    local healthPct = 0
    if frame.healthBar then
        if isDeadOrGhost then
            frame.healthBar:SetValue(0)
        else
            healthPct = GetHealthPct(unit)
            frame.healthBar:SetValue(healthPct) -- @secret-safe: UnitHealthPercent returns Quantity
        end

        local r, g, b, a
        if not isConnected then
            r, g, b, a = COLORS.OFFLINE[1], COLORS.OFFLINE[2], COLORS.OFFLINE[3], COLORS.OFFLINE[4]
        elseif isDeadOrGhost then
            r, g, b, a = COLORS.DEAD[1], COLORS.DEAD[2], COLORS.DEAD[3], COLORS.DEAD[4]
        else
            r, g, b, a = GetHealthBarColor(unit, frame._isRaid, frame)
        end
        if r ~= frame._lastHealthColorR
            or g ~= frame._lastHealthColorG
            or b ~= frame._lastHealthColorB
            or a ~= frame._lastHealthColorA
        then
            frame._lastHealthColorR = r
            frame._lastHealthColorG = g
            frame._lastHealthColorB = b
            frame._lastHealthColorA = a
            frame.healthBar:SetStatusBarColor(r, g, b, a)
        end

        local Render = ns.QUI_GroupFrameAuraRender
        if Render and Render.SyncHealthBarTint then
            Render:SyncHealthBarTint(frame, healthPct, isConnected and not isDeadOrGhost) -- @secret-safe: SyncHealthBarTint and StartHealthTintAnimation probe IsSecretValue before any truth-test on healthPct and forward the opaque value to the SetValue sink (round-13 hand-audit)
        end
    end

    if frame.statusText then
        local statusKey
        if not isConnected then statusKey = 1
        elseif isDeadOrGhost then statusKey = isGhost and 3 or 2
        else statusKey = 0 end

        if statusKey ~= frame._lastStatusKey then
            frame._lastStatusKey = statusKey
            if statusKey == 1 then
                frame.statusText:SetText(ns.L["OFFLINE"])
                frame.statusText:SetTextColor(COLORS.OFFLINE[1], COLORS.OFFLINE[2], COLORS.OFFLINE[3])
                frame.statusText:Show()
            elseif statusKey == 2 or statusKey == 3 then
                frame.statusText:SetText(statusKey == 3 and ns.L["GHOST"] or ns.L["DEAD"])
                frame.statusText:SetTextColor(COLORS.DEAD[1], COLORS.DEAD[2], COLORS.DEAD[3])
                frame.statusText:Show()
            else
                frame.statusText:Hide()
            end
        end
    end

    local isRaid = frame._isRaid
    local healthSettings = GetHealthSettings(isRaid)
    if frame.statusText or (healthSettings and healthSettings.fadeHealthy) then
        _state.UpdateFrameAlpha(frame, unit, healthSettings, isConnected, isDeadOrGhost)
    end
    local healthText = frame.healthText
    if healthText and healthSettings and healthSettings.showHealthText ~= false then
        if not isConnected or isDeadOrGhost then
            if not frame._lastHealthTextEmpty then
                frame._lastHealthTextEmpty = true
                healthText:SetText("")
            end
        else
            frame._lastHealthTextEmpty = false
            local style = healthSettings.healthDisplayStyle or "percent"
            local abbr = AbbreviateNumbers or AbbreviateLargeNumbers
            local pctFmt = healthSettings.hideHealthPercentSymbol and "%.0f" or "%.0f%%"
            -- Reuse the bar's opaque percentage for its label.
            if not frame.healthBar and style ~= "absolute" and style ~= "deficit" then
                healthPct = GetHealthPct(unit)
            end
            local safeCall = ns.SafeCall
            local setFmt = frame._healthTextSetFmt
            local setText = frame._healthTextSetText
            if frame._healthTextRef ~= healthText then
                frame._healthTextRef = healthText
                setFmt = healthText.SetFormattedText
                setText = healthText.SetText
                frame._healthTextSetFmt = setFmt
                frame._healthTextSetText = setText
            end
            local ok
            if style == "percent" then
                ok = safeCall("sink-forward", setFmt, healthText, pctFmt, healthPct)
            elseif style == "absolute" then
                local hp = UnitHealth(unit, true)
                if abbr then
                    ok = safeCall("sink-forward", setText, healthText, abbr(hp))
                else
                    ok = safeCall("sink-forward", setFmt, healthText, "%s", hp)
                end
            elseif style == "both" then
                local hp = UnitHealth(unit, true)
                local bothFmt = healthSettings.hideHealthPercentSymbol and "%s | %.0f" or "%s | %.0f%%"
                if abbr then
                    ok = safeCall("sink-forward", setFmt, healthText, bothFmt, abbr(hp), healthPct)
                else
                    ok = safeCall("sink-forward", setFmt, healthText, bothFmt, hp, healthPct)
                end
            elseif style == "deficit" then
                local miss = UnitHealthMissing(unit, true)
                if IsSecretValue(miss) then
                    ok = safeCall("sink-forward", setFmt, healthText, "-%s", miss)
                elseif C_StringUtil and C_StringUtil.TruncateWhenZero and C_StringUtil.WrapString then
                    local truncated = C_StringUtil.TruncateWhenZero(miss)
                    local result = C_StringUtil.WrapString(truncated, "-")
                    ok = safeCall("sink-forward", setText, healthText, result)
                elseif abbr then
                    ok = safeCall("sink-forward", setFmt, healthText, "-%s", abbr(miss))
                else
                    ok = safeCall("sink-forward", setFmt, healthText, "-%s", miss)
                end
            else
                ok = safeCall("sink-forward", setFmt, healthText, pctFmt, healthPct)
            end
            if not ok then
                frame._lastHealthTextEmpty = true
                healthText:SetText("")
            end
            local tc = healthSettings.healthTextColor or COLORS.WHITE
            local tcr, tcg, tcb, tca = tc[1], tc[2], tc[3], tc[4] or 1
            if tcr ~= frame._lastHealthTextR
                or tcg ~= frame._lastHealthTextG
                or tcb ~= frame._lastHealthTextB
                or tca ~= frame._lastHealthTextA
            then
                frame._lastHealthTextR = tcr
                frame._lastHealthTextG = tcg
                frame._lastHealthTextB = tcb
                frame._lastHealthTextA = tca
                healthText:SetTextColor(tcr, tcg, tcb, tca)
            end
        end
    elseif healthText then
        if not frame._lastHealthTextEmpty then
            frame._lastHealthTextEmpty = true
            healthText:SetText("")
        end
    end
end

local function ShouldShowPowerForUnit(unit, isRaid, frame)
    local ps = GetPowerSettings(isRaid)
    if not ps then return true end
    if ps.showPowerBar == false then return false end
    local onlyHealers = ps.powerBarOnlyHealers
    local onlyTanks = ps.powerBarOnlyTanks
    if not onlyHealers and not onlyTanks then return true end
    local role, roleSecret = _state.GetCachedUnitRole(unit, frame)
    if roleSecret then return true end -- @secret-policy: fail-open — never hide healer/tank power bars when role is unreadable
    if onlyHealers and role == "HEALER" then return true end
    if onlyTanks and role == "TANK" then return true end
    return false
end

local function ResizeHealthForPower(frame, showPowerForUnit)
    Chrome.ResizeHealthForPower(frame, GetVisualDB(frame._isRaid), showPowerForUnit, GetFrameState(frame))
end

local function UpdatePower(frame)
    if not frame then return end
    local unit = QUI_GF.GetFrameUnit(frame)
    if not unit then return end

    if not frame.powerBar then
        if not UnitExists(unit) or not GetPowerSettings(frame._isRaid)
            or not ShouldShowPowerForUnit(unit, frame._isRaid, frame) then
            return
        end
        if Chrome and Chrome.EnsurePowerBar then
            Chrome.EnsurePowerBar(frame, GetVisualDB(frame._isRaid))
        end
        if not frame.powerBar then return end
    end

    if not UnitExists(unit) then
        frame.powerBar:SetValue(0)
        return
    end

    if not ShouldShowPowerForUnit(unit, frame._isRaid, frame) then
        if frame._cachedPowerShown ~= false then
            frame._cachedPowerShown = false
            frame.powerBar:Hide()
            if frame._powerSeparator then frame._powerSeparator:Hide() end
            if frame._powerBg then frame._powerBg:Hide() end
            ResizeHealthForPower(frame, false)
        end
        return
    end

    if not UnitPower or not UnitPowerMax then return end
    local power = UnitPower(unit)
    local maxPower = UnitPowerMax(unit)

    if (not IsSecretValue(power) and type(power) ~= "number")
        or (not IsSecretValue(maxPower) and type(maxPower) ~= "number")
    then
        if frame._cachedPowerShown ~= false then
            frame._cachedPowerShown = false
            frame.powerBar:Hide()
            if frame._powerSeparator then frame._powerSeparator:Hide() end
            if frame._powerBg then frame._powerBg:Hide() end
            ResizeHealthForPower(frame, false)
        end
        return
    end

    if frame._cachedPowerShown ~= true then
        frame._cachedPowerShown = true
        local ps = GetPowerSettings(frame._isRaid)
        local rawH = (ps and ps.powerBarHeight) or 4
        local h = (QUICore.PixelRound and QUICore:PixelRound(rawH, frame)) or rawH
        if frame.powerBar.SetHeight then frame.powerBar:SetHeight(h) end
        frame.powerBar:Show()
        if frame._powerSeparator then frame._powerSeparator:Show() end
        if frame._powerBg then frame._powerBg:Show() end
        ResizeHealthForPower(frame, true)
    end

    if IsSecretValue(maxPower) then
        -- @secret-policy: reject-secret-cache — forward secret maxPower straight to SetMinMaxValues and clear cache
        frame._lastMaxPower = nil
        frame.powerBar:SetMinMaxValues(0, maxPower)
    elseif maxPower ~= frame._lastMaxPower then
        frame._lastMaxPower = maxPower
        frame.powerBar:SetMinMaxValues(0, maxPower)
    end
    frame.powerBar:SetValue(power)

    local r, g, b, a = GetPowerBarColor(unit, frame._isRaid, frame)
    if r ~= frame._lastPowerColorR
        or g ~= frame._lastPowerColorG
        or b ~= frame._lastPowerColorB
        or a ~= frame._lastPowerColorA
    then
        frame._lastPowerColorR = r
        frame._lastPowerColorG = g
        frame._lastPowerColorB = b
        frame._lastPowerColorA = a
        frame.powerBar:SetStatusBarColor(r, g, b, a)
    end
end

local function UpdateName(frame)
    if not frame or not frame.nameText then return end
    local unit = QUI_GF.GetFrameUnit(frame)
    if not unit then return end

    local isRaid = frame._isRaid
    local nameSettings = GetNameSettings(isRaid)
    Chrome.AnchorBottomPadded(frame, GetVisualDB(isRaid), frame._bottomPad)
    if not QUI_GF.SetNameText(frame, unit, nameSettings) then return end

    if nameSettings and nameSettings.nameTextUseClassColor then
        local _, class = UnitClass(unit)
        -- @secret-policy: collapse-only — settings text color below
        if IsSecretValue(class) then class = nil end
        if class then
            local cc = RAID_CLASS_COLORS[class]
            if cc then
                frame.nameText:SetTextColor(cc.r, cc.g, cc.b, 1)
                return
            end
        end
    end
    local tc = nameSettings and nameSettings.nameTextColor or COLORS.WHITE
    frame.nameText:SetTextColor(tc[1], tc[2], tc[3], tc[4] or 1)
end

function QUI_GF.SetNameText(frame, unit, nameSettings)
    if (nameSettings and nameSettings.showName == false) or not UnitExists(unit) then
        frame.nameText:SetText("")
        return false
    end

    local name = Helpers.GetUnitDisplayName(unit, nameSettings and nameSettings.showLastName)
    if not IsSecretValue(name) then
        if not name then
            frame.nameText:SetText("")
            return false
        end
        if QUI_GF.Nicknames then name = QUI_GF.Nicknames.ForUnit(unit) or name end
    end
    local maxLen = nameSettings and nameSettings.maxNameLength or 10
    if maxLen > 0 then name = Helpers.TruncateUTF8(name, maxLen) end
    frame.nameText:SetText(name)
    return true
end

-- A nickname update only changes text, even during combat.
function QUI_GF:RefreshNameText(changedUnit)
    for unit, list in pairs(self.unitFrameMap) do
        if not changedUnit or changedUnit == unit then
            for i = 1, #list do
                local frame = list[i]
                if frame.nameText and self.GetFrameUnit(frame) == unit then
                    self.SetNameText(frame, unit, GetNameSettings(frame._isRaid))
                end
            end
        end
    end
end

local function UpdateAbsorbs(frame, _unit, _maxHP)
    if not frame or not frame.absorbBar then return end
    local isRaid = frame._isRaid
    local vdb = GetVisualDB(isRaid)
    if not vdb or not vdb.absorbs or vdb.absorbs.enabled == false then
        if frame._lastAbsorbShown ~= false then
            frame._lastAbsorbShown = false
            frame.absorbBar:Hide()
        end
        return
    end

    local unit = _unit or QUI_GF.GetFrameUnit(frame)
    if not unit then return end

    if not _unit then
        if not UnitExists(unit) or NormalizeUnitFlag(UnitIsDeadOrGhost(unit), false) then
            if frame._lastAbsorbShown ~= false then
                frame._lastAbsorbShown = false
                frame.absorbBar:Hide()
            end
            return
        end
    end

    if not UnitHealthMax or not UnitGetTotalAbsorbs then return end
    local maxHP = _maxHP
    if not IsSecretValue(maxHP) and maxHP == nil then
        maxHP = UnitHealthMax(unit)
    end
    local absorbAmount = UnitGetTotalAbsorbs(unit)

    if not IsSecretValue(absorbAmount)
        and (not absorbAmount or SafeToNumber(absorbAmount, 0) <= 0) then
        if frame._lastAbsorbShown ~= false then
            frame._lastAbsorbShown = false
            frame.absorbBar:SetValue(0)
            frame.absorbBar:Hide()
        end
        return
    end

    if IsSecretValue(maxHP) then
        -- @secret-policy: reject-secret-cache — forward secret maxHP straight to SetMinMaxValues and clear cache
        frame._lastAbsorbMaxHP = nil
        frame.absorbBar:SetMinMaxValues(0, maxHP)
    elseif maxHP ~= frame._lastAbsorbMaxHP then
        frame._lastAbsorbMaxHP = maxHP
        frame.absorbBar:SetMinMaxValues(0, maxHP)
    end
    frame.absorbBar:SetValue(absorbAmount)

    local aa = vdb.absorbs.opacity or 0.3
    local ar, ag, ab
    if vdb.absorbs.useClassColor then
        local cr, cg, cb = _state.GetUnitClassColor(unit, frame)
        if cr then
            ar, ag, ab = cr, cg, cb
        else
            ar, ag, ab = 1, 1, 1
        end
    else
        local ac = vdb.absorbs.color or COLORS.WHITE
        ar, ag, ab = ac[1], ac[2], ac[3]
    end
    if ar ~= frame._lastAbsorbColorR or ag ~= frame._lastAbsorbColorG
        or ab ~= frame._lastAbsorbColorB or aa ~= frame._lastAbsorbColorA then
        frame._lastAbsorbColorR = ar
        frame._lastAbsorbColorG = ag
        frame._lastAbsorbColorB = ab
        frame._lastAbsorbColorA = aa
        frame.absorbBar:SetStatusBarColor(ar, ag, ab, aa)
    end
    if frame._lastAbsorbShown ~= true then
        frame._lastAbsorbShown = true
        frame.absorbBar:Show()
    end
end

local function UpdateHealAbsorb(frame, _unit, _maxHP)
    if not frame or not frame.healAbsorbBar then return end
    local isRaid = frame._isRaid
    local vdb = GetVisualDB(isRaid)
    if not vdb or not vdb.healAbsorbs or vdb.healAbsorbs.enabled == false then
        if frame._lastHealAbsorbShown ~= false then
            frame._lastHealAbsorbShown = false
            frame.healAbsorbBar:Hide()
        end
        return
    end

    local unit = _unit or QUI_GF.GetFrameUnit(frame)
    if not unit then return end

    if not _unit then
        if not UnitExists(unit) or NormalizeUnitFlag(UnitIsDeadOrGhost(unit), false) then
            if frame._lastHealAbsorbShown ~= false then
                frame._lastHealAbsorbShown = false
                frame.healAbsorbBar:Hide()
            end
            return
        end
    end

    if not UnitHealthMax or not UnitGetTotalHealAbsorbs then return end
    local maxHP = _maxHP
    if not IsSecretValue(maxHP) and maxHP == nil then
        maxHP = UnitHealthMax(unit)
    end
    local healAbsorbAmount = UnitGetTotalHealAbsorbs(unit)

    if not IsSecretValue(healAbsorbAmount)
        and (not healAbsorbAmount or SafeToNumber(healAbsorbAmount, 0) <= 0) then
        if frame._lastHealAbsorbShown ~= false then
            frame._lastHealAbsorbShown = false
            frame.healAbsorbBar:SetValue(0)
            frame.healAbsorbBar:Hide()
        end
        return
    end

    if IsSecretValue(maxHP) then
        -- @secret-policy: reject-secret-cache — forward secret maxHP straight to SetMinMaxValues and clear cache
        frame._lastHealAbsorbMaxHP = nil
        frame.healAbsorbBar:SetMinMaxValues(0, maxHP)
    elseif maxHP ~= frame._lastHealAbsorbMaxHP then
        frame._lastHealAbsorbMaxHP = maxHP
        frame.healAbsorbBar:SetMinMaxValues(0, maxHP)
    end
    frame.healAbsorbBar:SetValue(healAbsorbAmount)

    local ha = vdb.healAbsorbs.opacity or 0.6
    local hc = vdb.healAbsorbs.color or _state.defaultColors.healAbsorb
    if hc[1] ~= frame._lastHealAbsorbColorR or hc[2] ~= frame._lastHealAbsorbColorG
        or hc[3] ~= frame._lastHealAbsorbColorB or ha ~= frame._lastHealAbsorbColorA then
        frame._lastHealAbsorbColorR = hc[1]
        frame._lastHealAbsorbColorG = hc[2]
        frame._lastHealAbsorbColorB = hc[3]
        frame._lastHealAbsorbColorA = ha
        frame.healAbsorbBar:SetStatusBarColor(hc[1], hc[2], hc[3], ha)
    end
    if frame._lastHealAbsorbShown ~= true then
        frame._lastHealAbsorbShown = true
        frame.healAbsorbBar:Show()
    end
end

local function UpdateHealPrediction(frame, _unit, _maxHP)
    if not frame or not frame.healPredictionBar then return end
    local isRaid = frame._isRaid
    local vdb = GetVisualDB(isRaid)
    if not vdb or not vdb.healPrediction or vdb.healPrediction.enabled == false then
        if frame._lastHealPredShown ~= false then
            frame._lastHealPredShown = false
            frame.healPredictionBar:Hide()
        end
        return
    end

    local unit = _unit or QUI_GF.GetFrameUnit(frame)
    if not unit then return end

    if not _unit then
        if not UnitExists(unit) or NormalizeUnitFlag(UnitIsDeadOrGhost(unit), false) then
            if frame._lastHealPredShown ~= false then
                frame._lastHealPredShown = false
                frame.healPredictionBar:Hide()
            end
            return
        end
    end

    if not UnitHealthMax or (not CreateUnitHealPredictionCalculator and not UnitGetIncomingHeals) then return end
    local maxHP = _maxHP
    if not IsSecretValue(maxHP) and maxHP == nil then
        maxHP = UnitHealthMax(unit)
    end
    local incomingHeals

    if CreateUnitHealPredictionCalculator then
        if not frame._healPredCalc then
            frame._healPredCalc = CreateUnitHealPredictionCalculator()
            frame._healPredCalc:SetIncomingHealClampMode(0)
            frame._healPredCalc:SetIncomingHealOverflowPercent(1.0)
        end
        local calc = frame._healPredCalc
        UnitGetDetailedHealPrediction(unit, nil, calc)
        incomingHeals = calc:GetIncomingHeals()
    else
        incomingHeals = UnitGetIncomingHeals(unit)
    end

    if IsSecretValue(incomingHeals) then
    elseif not incomingHeals then
        if frame._lastHealPredShown ~= false then
            frame._lastHealPredShown = false
            frame.healPredictionBar:Hide()
        end
        return
    end

    if IsSecretValue(maxHP) then
        -- @secret-policy: reject-secret-cache — forward secret maxHP straight to SetMinMaxValues and clear cache
        frame._lastHealPredMaxHP = nil
        frame.healPredictionBar:SetMinMaxValues(0, maxHP)
    elseif maxHP ~= frame._lastHealPredMaxHP then
        frame._lastHealPredMaxHP = maxHP
        frame.healPredictionBar:SetMinMaxValues(0, maxHP)
    end
    frame.healPredictionBar:SetValue(incomingHeals) -- @secret-safe: both incoming-heal APIs return Quantity

    local pa = vdb.healPrediction.opacity or 0.5
    local pr, pg, pb
    if vdb.healPrediction.useClassColor then
        local cr, cg, cb = _state.GetUnitClassColor(unit, frame)
        if cr then
            pr, pg, pb = cr, cg, cb
        else
            pr, pg, pb = 0.2, 1, 0.2
        end
    else
        local pc = vdb.healPrediction.color
        if pc then
            pr, pg, pb = pc[1], pc[2], pc[3]
        else
            pr, pg, pb = 0.2, 1, 0.2
        end
    end
    if pr ~= frame._lastHealPredColorR or pg ~= frame._lastHealPredColorG
        or pb ~= frame._lastHealPredColorB or pa ~= frame._lastHealPredColorA then
        frame._lastHealPredColorR = pr
        frame._lastHealPredColorG = pg
        frame._lastHealPredColorB = pb
        frame._lastHealPredColorA = pa
        frame.healPredictionBar:SetStatusBarColor(pr, pg, pb, pa)
    end
    if frame._lastHealPredShown ~= true then
        frame._lastHealPredShown = true
        frame.healPredictionBar:Show()
    end
end

local ROLE_ATLAS = {
    TANK   = "roleicon-tiny-tank",
    HEALER = "roleicon-tiny-healer",
    DAMAGER = "roleicon-tiny-dps",
}

local ROLE_TOGGLE_KEY = {
    TANK    = "showRoleTank",
    HEALER  = "showRoleHealer",
    DAMAGER = "showRoleDPS",
}

ns.QUI_GroupFrameRoleAtlas = ROLE_ATLAS
ns.QUI_GroupFrameRoleToggleKey = ROLE_TOGGLE_KEY

local function UpdateRoleIcon(frame)
    if not frame or not frame.roleIcon then return end
    local unit = QUI_GF.GetFrameUnit(frame)
    if not unit then return end
    local isRaid = frame._isRaid
    local indSettings = GetIndicatorSettings(isRaid)
    if not indSettings or indSettings.showRoleIcon == false then
        frame.roleIcon:Hide()
        return
    end

    local role = UnitGroupRolesAssigned(unit)
    -- @secret-policy: collapse-only — a secret role cannot index the
    -- toggle/atlas tables (indexing with a secret key hard-errors).
    if IsSecretValue(role) then
        frame.roleIcon:Hide()
        return
    end
    local toggleKey = ROLE_TOGGLE_KEY[role]
    if toggleKey and indSettings[toggleKey] == false then
        frame.roleIcon:Hide()
        return
    end

    local atlas = ROLE_ATLAS[role]
    if atlas then
        frame.roleIcon:SetAtlas(atlas)
        frame.roleIcon:Show()
    else
        frame.roleIcon:Hide()
    end
end

local READY_CHECK_TEXTURES = {
    ready    = "INTERFACE\\RAIDFRAME\\ReadyCheck-Ready",
    notready = "INTERFACE\\RAIDFRAME\\ReadyCheck-NotReady",
    waiting  = "INTERFACE\\RAIDFRAME\\ReadyCheck-Waiting",
}

local function UpdateReadyCheck(frame)
    if not frame or not frame.readyCheckIcon then return end
    local unit = QUI_GF.GetFrameUnit(frame)
    if not unit then return end
    local isRaid = frame._isRaid
    local indSettings = GetIndicatorSettings(isRaid)
    if not indSettings or indSettings.showReadyCheck == false then
        frame.readyCheckIcon:Hide()
        return
    end

    local status = GetReadyCheckStatus(unit)
    -- @secret-policy: collapse-only — the texture choice needs a readable
    -- status string; keep the current icon state rather than erroring.
    if IsSecretValue(status) then return end
    if status then
        if status == "waiting" then
            local isAFK = UnitIsAFK(unit)
            if not IsSecretValue(isAFK) and isAFK then
                status = "notready"
            end
        end
        local tex = READY_CHECK_TEXTURES[status] or READY_CHECK_TEXTURES.waiting
        frame.readyCheckIcon:SetTexture(tex)
        frame.readyCheckIcon:Show()
    else
        frame.readyCheckIcon:Hide()
    end
end

local function UpdateResurrection(frame)
    if not frame or not frame.resIcon then return end
    local unit = QUI_GF.GetFrameUnit(frame)
    if not unit then return end
    local isRaid = frame._isRaid
    local indSettings = GetIndicatorSettings(isRaid)
    if not indSettings or indSettings.showResurrection == false then
        frame.resIcon:Hide()
        return
    end

    local hasRes = UnitHasIncomingResurrection(unit)
    if IsSecretValue(hasRes) then
        -- @secret-policy: sink-passthrough — the secret res flag feeds
        -- SetShown; a sink failure hides. (An unguarded truth-test here
        -- would abort the whole UpdateFrame chain for the frame.)
        if not pcall(frame.resIcon.SetShown, frame.resIcon, hasRes) then
            frame.resIcon:Hide()
        end
        return
    end
    if hasRes then
        frame.resIcon:Show()
    else
        frame.resIcon:Hide()
    end
end

_state.IsPlayerUnit = function(unit)
    if unit == "player" then return true end
    if UnitIsUnit then
        local ok, isPlayer = pcall(UnitIsUnit, unit, "player")
        if not ok then return false end
        if IsSecretValue(isPlayer) then return false end -- @secret-policy: reject-secret-ids
        return isPlayer == true
    end
    return false
end

_state.IsUnitTarget = function(unit)
    if not unit then return false end
    if UnitIsUnit then
        local ok, isTarget = pcall(UnitIsUnit, unit, "target")
        if not ok then return false end
        if IsSecretValue(isTarget) then return false end -- @secret-policy: reject-secret-value
        return isTarget == true
    end
    return false
end

_state.GetActivePlayerSummonPopup = function()
    if not StaticPopup_FindVisible then return nil, nil end

    local checkedPopup = false
    local popup = StaticPopup_FindVisible("CONFIRM_SUMMON")
    if not IsSecretValue(popup) then
        if popup then return true, "CONFIRM_SUMMON" end
        checkedPopup = true
    end

    popup = StaticPopup_FindVisible("CONFIRM_SUMMON_SCENARIO")
    if not IsSecretValue(popup) then
        if popup then return true, "CONFIRM_SUMMON_SCENARIO" end
        checkedPopup = true
    end

    popup = StaticPopup_FindVisible("CONFIRM_SUMMON_STARTING_AREA")
    if not IsSecretValue(popup) then
        if popup then return true, "CONFIRM_SUMMON_STARTING_AREA" end
        checkedPopup = true
    end

    if checkedPopup then return false, nil end
    return nil, nil
end

_state.HasActivePlayerSummonConfirmation = function()
    local popupVisible = _state.GetActivePlayerSummonPopup()
    if popupVisible ~= nil then return popupVisible end

    if C_SummonInfo and C_SummonInfo.GetSummonConfirmTimeLeft then
        local timeLeft = C_SummonInfo.GetSummonConfirmTimeLeft()
        if not IsSecretValue(timeLeft) then
            return SafeToNumber(timeLeft, 0) > 0
        end
    end
    return false
end

local function UpdateSummonPending(frame)
    if not frame or not frame.summonIcon then return end
    local unit = QUI_GF.GetFrameUnit(frame)
    if not unit then return end
    if not UnitExists(unit) then
        frame.summonIcon:Hide()
        return
    end

    local isRaid = frame._isRaid
    local indSettings = GetIndicatorSettings(isRaid)
    if not indSettings or indSettings.showSummonPending == false then
        frame.summonIcon:Hide()
        return
    end

    local showSummon = false
    if C_IncomingSummon and C_IncomingSummon.HasIncomingSummon and C_IncomingSummon.IncomingSummonStatus then
        local okHas, hasSummon = pcall(C_IncomingSummon.HasIncomingSummon, unit)
        if okHas and IsSecretValue(hasSummon) then
            -- @secret-policy: sink-passthrough — the secret flag feeds
            -- SetShown (textures have no script handlers). The Pending vs
            -- Accepted/Declined refinement needs a readable status, so the
            -- icon can over-display for a resolved summon until
            -- HasIncomingSummon clears; a sink failure hides.
            if not pcall(frame.summonIcon.SetShown, frame.summonIcon, hasSummon) then
                frame.summonIcon:Hide()
            end
            return
        end
        local okStatus, status = pcall(C_IncomingSummon.IncomingSummonStatus, unit)
        if okHas and okStatus and hasSummon == true and IsSecretValue(status) then
            -- Summon known active but status unreadable: show rather than
            -- blank, accepting the same over-display trade-off as above.
            -- @secret-policy: sink-passthrough
            frame.summonIcon:Show()
            return
        end
        if okHas and okStatus and not IsSecretValue(status) and hasSummon == true then
            local pendingStatus = Enum and Enum.SummonStatus and Enum.SummonStatus.Pending or 1
            showSummon = status == pendingStatus
        end
    elseif C_IncomingSummon and C_IncomingSummon.HasIncomingSummon then
        local ok, hasSummon = pcall(C_IncomingSummon.HasIncomingSummon, unit)
        if ok and IsSecretValue(hasSummon) then
            -- @secret-policy: sink-passthrough — see above
            if not pcall(frame.summonIcon.SetShown, frame.summonIcon, hasSummon) then
                frame.summonIcon:Hide()
            end
            return
        end
        if ok then
            showSummon = hasSummon == true
        end
    end

    if showSummon and _state.IsPlayerUnit(unit) then
        showSummon = _state.HasActivePlayerSummonConfirmation()
    end

    if showSummon then
        frame.summonIcon:Show()
    else
        frame.summonIcon:Hide()
    end
end

local function UpdateThreat(frame)
    if not frame or not frame.threatBorder then return end
    local unit = QUI_GF.GetFrameUnit(frame)
    if not unit then return end
    local isRaid = frame._isRaid
    local indSettings = GetIndicatorSettings(isRaid)
    if not indSettings or indSettings.showThreatBorder == false then
        frame.threatBorder:Hide()
        return
    end

    local status = UnitThreatSituation(unit)
    -- @secret-policy: reject-secret-value
    if IsSecretValue(status) then
        frame.threatBorder:Hide()
        return
    end
    if status and status >= 2 then
        local tc = indSettings.threatColor or _state.defaultColors.threat
        Chrome.SetBackdropOverlayColor(frame.threatBorder, tc[1], tc[2], tc[3], tc[4] or 0.8)
        frame.threatBorder:SetFrameLevel(frame:GetFrameLevel() + Chrome.LEVELS.THREAT)
        frame.threatBorder:Show()
    else
        frame.threatBorder:Hide()
    end
end

local function UpdateTargetMarker(frame)
    if not frame or not frame.targetMarker then return end
    local unit = QUI_GF.GetFrameUnit(frame)
    if not unit then return end
    local isRaid = frame._isRaid
    local indSettings = GetIndicatorSettings(isRaid)
    if not indSettings or indSettings.showTargetMarker == false then
        frame.targetMarker:Hide()
        return
    end

    local index = GetRaidTargetIndex(unit)
    if IsSecretValue(index) then
        -- @secret-policy: sink-passthrough — 12.1 returns secret marker
        -- indexes for raid-group units (unmarked units still read as plain
        -- nil), and SetRaidTargetIconTexture accepts the secret. Hand it
        -- through instead of collapsing to hidden; only a sink failure hides.
        frame.targetMarker:SetTexture("Interface\\TargetingFrame\\UI-RaidTargetingIcons")
        if pcall(SetRaidTargetIconTexture, frame.targetMarker, index) then
            frame.targetMarker:Show()
        else
            frame.targetMarker:Hide()
        end
        return
    end
    if index then
        frame.targetMarker:SetTexture("Interface\\TargetingFrame\\UI-RaidTargetingIcons")
        SetRaidTargetIconTexture(frame.targetMarker, index)
        frame.targetMarker:Show()
    else
        frame.targetMarker:Hide()
    end
end

local function UpdateLeaderIcon(frame)
    if not frame or not frame.leaderIcon then return end
    local unit = QUI_GF.GetFrameUnit(frame)
    if not unit then return end
    local isRaid = frame._isRaid
    local indSettings = GetIndicatorSettings(isRaid)
    if not indSettings or indSettings.showLeaderIcon == false then
        frame.leaderIcon:Hide()
        return
    end

    local isLeader = UnitIsGroupLeader(unit)
    local isAssistant = UnitIsGroupAssistant(unit)
    if IsSecretValue(isLeader) then
        -- @secret-policy: sink-passthrough — the secret leader flag feeds
        -- SetShown; assistant dimming needs readable flags and is skipped.
        frame.leaderIcon:SetAtlas("groupfinder-icon-leader")
        frame.leaderIcon:SetAlpha(1)
        if not pcall(frame.leaderIcon.SetShown, frame.leaderIcon, isLeader) then
            frame.leaderIcon:Hide()
        end
        return
    end
    -- @secret-policy: collapse-only — hidden icon fallback
    if IsSecretValue(isAssistant) then isAssistant = nil end
    if isLeader then
        frame.leaderIcon:SetAtlas("groupfinder-icon-leader")
        frame.leaderIcon:Show()
    elseif isAssistant then
        frame.leaderIcon:SetAtlas("groupfinder-icon-leader")
        frame.leaderIcon:SetAlpha(0.6)
        frame.leaderIcon:Show()
    else
        frame.leaderIcon:Hide()
        frame.leaderIcon:SetAlpha(1)
    end
end

local function UpdatePhaseIcon(frame)
    if not frame or not frame.phaseIcon then return end
    local unit = QUI_GF.GetFrameUnit(frame)
    if not unit then return end
    local isRaid = frame._isRaid
    local indSettings = GetIndicatorSettings(isRaid)
    if not indSettings or indSettings.showPhaseIcon == false then
        frame.phaseIcon:Hide()
        return
    end

    -- @secret-policy: collapse-only — hidden icon fallback
    local phaseReason = UnitPhaseReason(unit)
    if IsSecretValue(phaseReason) then phaseReason = nil end
    local phased = phaseReason ~= nil and UnitExists(unit)
    if phased then
        frame.phaseIcon:Show()
    else
        frame.phaseIcon:Hide()
    end
end

local function UpdateTargetHighlight(frame)
    if not frame or not frame.targetHighlight then return end
    local unit = QUI_GF.GetFrameUnit(frame)
    local isRaid = frame._isRaid
    local healerSettings = GetHealerSettings(isRaid)
    if not healerSettings or not healerSettings.targetHighlight or healerSettings.targetHighlight.enabled == false then
        frame.targetHighlight:Hide()
        return
    end

    if unit and _state.IsUnitTarget(unit) then
        local c = healerSettings.targetHighlight.color or _state.defaultColors.targetHighlight
        Chrome.SetBackdropOverlayColor(frame.targetHighlight, c[1], c[2], c[3], c[4] or 0.6)
        frame.targetHighlight:SetFrameLevel(frame:GetFrameLevel() + Chrome.LEVELS.TARGET)
        frame.targetHighlight:Show()
        local list = QUI_GF._targetHighlightFrames
        if not list then
            list = {}
            QUI_GF._targetHighlightFrames = list
        end
        for i = 1, #list do
            if list[i] == frame then return end
        end
        list[#list + 1] = frame
    else
        frame.targetHighlight:Hide()
    end
end

local SetDispelBorderColor = Chrome.SetDispelBorderColor

local function SetDispelBorderColorMixin(overlay, color)
    for _, key in ipairs(_dispel.borderKeys) do
        local border = overlay[key]
        if border then
            local tex = border:GetStatusBarTexture()
            tex:SetVertexColor(color:GetRGBA())
        end
    end
    if overlay.fill then
        local fillA = overlay._fillOpacity or 0
        overlay.fill:SetVertexColor(color:GetRGBA())
        overlay.fill:SetAlpha(fillA)
    end
end

local function ShowConfiguredDispelOverlay(overlay, colors, dispelType, opacity)
    if not dispelType or not colors then return false end

    local c = colors[dispelType]
    if not c then return false end

    SetDispelBorderColor(overlay, c[1], c[2], c[3], opacity)
    overlay:Show()
    return true
end

-- >>> QUI_TEST_EXTRACT DispelTypeIconRuntime
function _dispel.ReadableType(auraData)
    if IsSecretValue(auraData) then
        return nil -- @secret-policy: reject-secret-value
    end
    local dispelName = auraData and auraData.dispelName
    if IsSecretValue(dispelName) then
        -- @secret-policy: reject-secret-value — selection is deferred to the
        dispelName = nil
    end
    if dispelName == "Enrage" then return "Bleed" end
    if dispelName == "Magic" or dispelName == "Curse"
        or dispelName == "Disease" or dispelName == "Poison"
        or dispelName == "Bleed" then
        return dispelName
    end

    local dispelEnum = auraData and auraData.dispelType
    if IsSecretValue(dispelEnum) then
        -- @secret-policy: reject-secret-value
        dispelEnum = nil
    end
    return _dispel.enumNames[dispelEnum]
end

function _dispel.SelectCachedAura(cache, unit, orderKey, setKey, excludeSet, iconSlots)
    local order = cache and cache[orderKey]
    local set = cache and cache[setKey]
    if not order or not set then return nil, nil end

    local GetAuraByInstanceID = C_UnitAuras and C_UnitAuras.GetAuraDataByAuraInstanceID
    if GetAuraByInstanceID and C_Secrets and C_Secrets.ShouldAurasBeSecret
        and C_Secrets.ShouldAurasBeSecret() then
        GetAuraByInstanceID = nil
    end
    -- Preserve the first live aura for the border. Only a multi-icon
    -- request needs to keep scanning for other occupied positions.
    local firstID, firstType, symbols
    local filled = 0
    for i = 1, #order do
        local instID = order[i]
        if instID and set[instID] and not (excludeSet and excludeSet[instID]) then
            local stillLive = true
            if GetAuraByInstanceID and not IsSecretValue(instID) then
                local live = GetAuraByInstanceID(unit, instID) -- @secret-safe: the AurasAreSecret gate above disables this access while restricted
                if not IsSecretValue(live) and live == nil then
                    stillLive = false
                end
            end
            if stillLive then
                local auraData = cache.debuffsByID and cache.debuffsByID[instID]
                local name = _dispel.ReadableType(auraData)
                if not iconSlots then return instID, name end
                if not firstID then firstID, firstType = instID, name end
                if name then
                    local index = Chrome.DispelIconIndex(iconSlots, name)
                    symbols = symbols or {}
                    if not symbols[index] then
                        symbols[index] = name
                        filled = filled + 1
                        if filled == #iconSlots then break end
                    end
                end
            end
        end
    end
    return firstID, firstType, symbols
end

function _dispel.GetIconCurve(typeName)
    local cached = _dispel.iconCurves[typeName]
    if cached then return cached end
    if not C_CurveUtil or not C_CurveUtil.CreateColorCurve then return nil end

    local curve = C_CurveUtil.CreateColorCurve()
    curve:SetType(Enum.LuaCurveType.Step)
    curve:AddPoint(0, CreateColor(1, 1, 1, 0))
    for _, enumVal in ipairs(_dispel.allEnums) do
        local alpha = _dispel.enumNames[enumVal] == typeName and 1 or 0
        curve:AddPoint(enumVal, CreateColor(1, 1, 1, alpha))
    end
    _dispel.iconCurves[typeName] = curve
    return curve
end

function _dispel.ShowIconWithCurves(frame, unit, auraInstanceID)
    local icons = frame and frame.dispelTypeIcons
    local GetTypeColor = C_UnitAuras and C_UnitAuras.GetAuraDispelTypeColor
    Chrome.HideDispelTypeIcons(frame)
    if not icons or not GetTypeColor or not auraInstanceID then return false end

    local showed = false
    for _, typeName in ipairs(Chrome.DISPEL_ICON_TYPES) do
        local icon = icons[typeName]
        local curve = _dispel.GetIconCurve(typeName)
        if icon and curve then
            local ok = pcall(function()
                local color = GetTypeColor(unit, auraInstanceID, curve)
                icon:GetStatusBarTexture():SetVertexColor(color:GetRGBA())
            end)
            if ok then
                icon:Show()
                showed = true
            else
                icon:Hide()
            end
        end
    end
    return showed
end

function _dispel.SelectGlowAura(cache, unit, settings)
    local allTyped = settings and settings.scope == "ALL_TYPED"
    return _dispel.SelectCachedAura(cache, unit,
        allTyped and "typedDebuffOrder" or "playerDispellableOrder",
        allTyped and "typedDebuffs" or "playerDispellable")
end

function _dispel.HideVisuals(frame)
    if frame.dispelOverlay then frame.dispelOverlay:Hide() end
    Chrome.HideDispelTypeIcons(frame)
    if frame.cleanseGlow then frame.cleanseGlow:Hide() end
end
-- <<< QUI_TEST_EXTRACT DispelTypeIconRuntime

-- BY_ME_PLUS_TYPED awareness gradient (legacy/preview path): tint the chrome
-- gradient ramp + flat base with the typed debuff's color, laid out along
-- the health fill direction. Returns whether the gradient ended up shown.
function _dispel.UpdateGradient(frame, unit, dispelCfg, typedInstID, typedType)
    local overlay = frame.dispelOverlay
    local tex = overlay and overlay.gradient
    if not tex then return false end
    if not typedInstID then
        tex:Hide()
        return false
    end

    Chrome.LayoutDispelGradient(tex,
        dispelCfg and dispelCfg.gradientStartOpacity,
        dispelCfg and dispelCfg.gradientEndOpacity,
        frame._isVerticalFill)

    if C_UnitAuras.GetAuraDispelTypeColor then
        local curve = _dispel.GetGradientCurve(frame._isRaid)
        if curve then
            local cOk, color = pcall(C_UnitAuras.GetAuraDispelTypeColor,
                unit, typedInstID, curve)
            if cOk then
                if IsSecretValue(color) then color = nil end
                if color then
                    tex:SetVertexColor(color:GetRGBA())
                    tex:Show()
                    return true
                end
            end
        end
    end

    local colors = GetDispelColors(frame._isRaid)
    local c = (typedType and colors and colors[typedType])
        or (colors and colors.Magic)
        or _state.defaultColors.dispelFallback
    tex:SetVertexColor(c[1], c[2], c[3], 1)
    tex:Show()
    return true
end

local function UpdateDispelOverlay(frame)
    if not frame or not frame.dispelOverlay then return end
    -- Live frames with an active dispel feeder render the overlay through
    -- secure engine slots (see groupframes_dispel_feeder.lua); the cache-fed
    -- legacy art below stays hidden. Preview fakes never get a feeder and
    -- keep using this path.
    if frame._quiDispelFeederActive then
        _dispel.HideVisuals(frame)
        return
    end
    local unit = QUI_GF.GetFrameUnit(frame)
    if not unit then
        _dispel.HideVisuals(frame)
        return
    end

    local healerSettings = GetHealerSettings(frame._isRaid)
    local dispelCfg = healerSettings and healerSettings.dispelOverlay
    local glowCfg = healerSettings and healerSettings.cleanseGlow
    local borderOn = dispelCfg ~= nil and dispelCfg.enabled ~= false
    local iconOn = dispelCfg ~= nil and dispelCfg.showIcon == true
    local glowOn = glowCfg ~= nil and glowCfg.enabled == true
    if not borderOn and not iconOn and not glowOn then
        _dispel.HideVisuals(frame)
        return
    end

    local _, isDeadOrGhost = GetUnitLifeState(unit)
    if not UnitExists(unit) or isDeadOrGhost then
        _dispel.HideVisuals(frame)
        return
    end

    local GFA = ns.QUI_GroupFrameAuras
    local cache = GFA and GFA.unitAuraCache and GFA.unitAuraCache[unit]
    local iconSlots = iconOn and Chrome.GetDispelIconSlots(dispelCfg)
    local visualInstID, visualType, symbols
    local typedInstID, typedType
    local scope = dispelCfg and dispelCfg.scope
    if scope == "ALL_TYPED" then
        visualInstID, visualType, symbols = _dispel.SelectCachedAura(
            cache, unit, "typedDebuffOrder", "typedDebuffs", nil, iconSlots
        )
    else
        visualInstID, visualType, symbols = _dispel.SelectCachedAura(
            cache, unit, "playerDispellableOrder", "playerDispellable", nil, iconSlots
        )
        if scope == "BY_ME_PLUS_TYPED" then
            -- Awareness only: auras the player could dispel already carry the
            -- actionable overlay, so they never feed the gradient.
            typedInstID, typedType = _dispel.SelectCachedAura(
                cache, unit, "typedDebuffOrder", "typedDebuffs",
                cache and cache.playerDispellable
            )
        end
    end

    local glowFrame = frame.cleanseGlow
    if glowFrame then
        local glowInstID, glowType
        if glowOn then
            glowInstID, glowType = _dispel.SelectGlowAura(cache, unit, glowCfg)
        end
        if glowOn and glowInstID then
            Chrome.SetCleanseGlowColor(glowFrame.art, Chrome.GetCleanseGlowColor(glowCfg, glowType),
                Chrome.GetCleanseGlowOpacity(glowCfg))
            glowFrame:Show()
        else
            glowFrame:Hide()
        end
    end

    local gradientShown = _dispel.UpdateGradient(frame, unit, dispelCfg,
        borderOn and typedInstID or nil, typedType)

    if not visualInstID then
        -- BY_ME_PLUS_TYPED: a typed-but-not-actionable debuff shows only the
        -- awareness gradient, so the overlay frame must stay up with the
        -- border art suppressed.
        if gradientShown then
            Chrome.SetDispelBordersShown(frame.dispelOverlay, false)
            frame.dispelOverlay:Show()
        else
            frame.dispelOverlay:Hide()
        end
        Chrome.HideDispelTypeIcons(frame)
        return
    end
    Chrome.SetDispelBordersShown(frame.dispelOverlay, true)

    if symbols then
        Chrome.HideDispelTypeIcons(frame)
        for i = 1, #iconSlots do
            if symbols[i] then Chrome.ShowDispelTypeIcon(frame, symbols[i], true) end
        end
    elseif iconOn then
        local shown = visualType and Chrome.ShowDispelTypeIcon(frame, visualType)
        if not shown then
            _dispel.ShowIconWithCurves(frame, unit, visualInstID)
        end
    else
        Chrome.HideDispelTypeIcons(frame)
    end

    if not borderOn then
        frame.dispelOverlay:Hide()
        return
    end

    local overlay = frame.dispelOverlay
    if C_UnitAuras.GetAuraDispelTypeColor then
        local opacity = dispelCfg.opacity or 0.8
        local curve = GetDispelColorCurve(frame._isRaid, opacity)
        if curve then
            local cOk, color = pcall(C_UnitAuras.GetAuraDispelTypeColor, unit, visualInstID, curve)
            if cOk then
                if IsSecretValue(color) then color = nil end
                if color then
                    SetDispelBorderColorMixin(overlay, color)
                    overlay:Show()
                    return
                end
            end
        end
    end

    local colors = GetDispelColors(frame._isRaid)
    local fallbackOpacity = dispelCfg.opacity or 0.8
    if ShowConfiguredDispelOverlay(overlay, colors, visualType, fallbackOpacity) then
        return
    end

    local fallback = (colors and colors.Magic) or _state.defaultColors.dispelFallback
    SetDispelBorderColor(overlay, fallback[1], fallback[2], fallback[3], fallbackOpacity)
    overlay:Show()
end

local function UpdatePortrait(frame)
    if not frame then return end
    local unit = QUI_GF.GetFrameUnit(frame)
    if not unit then return end
    local isRaid = frame._isRaid
    local portraitSettings = GetPortraitSettings(isRaid)

    if not portraitSettings or not portraitSettings.showPortrait then
        if frame.portrait then frame.portrait:Hide() end
        return
    end

    if not frame.portrait or not frame.portraitTexture then return end

    if not UnitExists(unit) then
        frame.portrait:Hide()
        return
    end

    ns.SafeCall("best-effort-style", SetPortraitTexture, frame.portraitTexture, unit, true)
    frame.portraitTexture:SetTexCoord(0.15, 0.85, 0.15, 0.85)

    local isConnected, isDeadOrGhost = GetUnitLifeState(unit)
    frame.portraitTexture:SetDesaturated(isDeadOrGhost or not isConnected)

    frame.portrait:Show()
end

UpdateDarkModeVisuals = function(frame, force)
    if not frame then return end
    local general = GetGeneralSettings(frame._isRaid)
    local bgColor, healthOpacity, bgOpacity
    if general and general.darkMode then
        bgColor = general.darkModeBgColor or _state.defaultColors.darkModeBg
        healthOpacity = general.darkModeHealthOpacity or 1.0
        bgOpacity = general.darkModeBgOpacity or 1.0
    else
        bgColor = general and general.defaultBgColor or _state.defaultColors.frameBg
        healthOpacity = general and general.defaultHealthOpacity or 1.0
        bgOpacity = general and general.defaultBgOpacity or 1.0
    end
    local bgAlpha = (bgColor[4] or 1) * bgOpacity
    local now
    if force
        or bgColor[1] ~= frame._lastBackdropColorR
        or bgColor[2] ~= frame._lastBackdropColorG
        or bgColor[3] ~= frame._lastBackdropColorB
        or bgAlpha ~= frame._lastBackdropColorA
    then
        frame._lastBackdropColorR = bgColor[1]
        frame._lastBackdropColorG = bgColor[2]
        frame._lastBackdropColorB = bgColor[3]
        frame._lastBackdropColorA = bgAlpha
        now = GetTime()
        frame._lastBackdropReapplyTime = now
        SetBackdropFillColor(frame, bgColor[1], bgColor[2], bgColor[3], bgAlpha)
    else
        now = GetTime()
        if (now - (frame._lastBackdropReapplyTime or 0)) >= _state.backdropReapplyInterval then
            frame._lastBackdropReapplyTime = now
            SetBackdropFillColor(frame, bgColor[1], bgColor[2], bgColor[3], bgAlpha)
        end
    end
    if frame.healthBar then
        if healthOpacity ~= frame._lastHealthBarAlpha then
            frame._lastHealthBarAlpha = healthOpacity
            frame.healthBar:SetAlpha(healthOpacity)
        end
    end
end

local function UpdateFrame(frame)
    if not frame or not QUI_GF.GetFrameUnit(frame) then return end
    UpdateDarkModeVisuals(frame, true)
    UpdateHealth(frame)
    UpdatePower(frame)
    frame._cachedPowerLifeConnected = frame._cachedLifeConnected
    frame._cachedPowerLifeDead = frame._cachedLifeDead
    frame._cachedPowerLifeGhost = frame._cachedLifeGhost
    UpdateName(frame)
    _state.UpdateLevelText(frame)
    UpdateAbsorbs(frame)
    UpdateHealAbsorb(frame)
    UpdateHealPrediction(frame)
    UpdateRoleIcon(frame)
    UpdateReadyCheck(frame)
    UpdateResurrection(frame)
    UpdateSummonPending(frame)
    UpdateThreat(frame)
    UpdateTargetMarker(frame)
    UpdateLeaderIcon(frame)
    UpdatePhaseIcon(frame)
    if QUI_GF.Status then QUI_GF.Status.Update(frame) end
    UpdateTargetHighlight(frame)
    UpdateDispelOverlay(frame)
    UpdatePortrait(frame)
end

local function DecorateGroupFrame(frame)
    if not frame or frame._quiDecorated then return end
    frame._quiDecorated = true

    local parent = frame:GetParent()
    local isRaidParent = (parent == QUI_GF.headers.raid)
        or (parent == QUI_GF.spotlightHeader)
    if not isRaidParent then
        for _, header in ipairs(QUI_GF.raidGroupHeaders) do
            if parent == header then
                isRaidParent = true
                break
            end
        end
    end
    frame._isRaid = isRaidParent
    local isRaid = frame._isRaid

    local vdb = GetVisualDB(isRaid)

    Chrome.Apply(frame, vdb, GetFrameState(frame))
    _state.ClearFrameCaches(frame)

    if not frame._quiHooked then
        frame._quiHooked = true

        frame:HookScript("OnEnter", function(self)
            local general = GetGeneralSettings(self._isRaid)
            if _state.TooltipsSuppressed(general) then return end
            _state._tooltipPending = self
            if _state._tooltipTimer then return end
            _state._tooltipTimer = C_Timer.NewTimer(0.10, function()
                _state._tooltipTimer = nil
                local f = _state._tooltipPending
                _state._tooltipPending = nil
                if f and f.IsShown and f:IsShown() then
                    ShowUnitTooltip(f)
                end
            end)
        end)
        frame:HookScript("OnLeave", HideUnitTooltip)

        frame:HookScript("OnAttributeChanged", function(self, key, value)
            if key ~= "unit" then return end
            if IsSecretValue(value) then value = nil end
            local oldUnit = QUI_GF.GetFrameUnit(self)
            if not oldUnit and not value then return end

            QUI_GF.SetFrameUnit(self, value)

            if oldUnit then
                RemoveFrameFromMap(oldUnit, self)
            end

            if not value then
                _state.ResetAlpha(self)
                _state.ClearFrameCaches(self)
                _state.ClearUnitCaches(oldUnit)
                _state.unitGuidCache[self] = nil
                if self.summonIcon then self.summonIcon:Hide() end
                local GFADisable = ns.QUI_GroupFrameAuras
                if GFADisable and GFADisable.DisableStripContainers then
                    GFADisable.DisableStripContainers(self)
                end
                return
            end

            AddFrameToMap(value, self)

            local GFAStrip = ns.QUI_GroupFrameAuras
            if GFAStrip and GFAStrip.UpdateStripContainers then
                GFAStrip.UpdateStripContainers(self)
            end

            local rawGuid = UnitGUID(value)
            local newGuid = rawGuid
            if IsSecretValue(newGuid) then newGuid = nil end
            local oldGuid = _state.unitGuidCache[self]
            if newGuid then
                _state.unitGuidCache[self] = newGuid
            end

            if oldUnit == value and oldGuid and newGuid and oldGuid == newGuid then
                if QUI_GF.Status then QUI_GF.Status.Update(self) end
                return
            end

            if oldUnit == value and QUI_GF.Status then QUI_GF.Status.Clear(self) end
            _state.ClearFrameCaches(self)
            _state.ClearUnitCaches(oldUnit)
            _state.ClearUnitCaches(value)
            if _state.SyncPowerEventsForUnit then
                _state.SyncPowerEventsForUnit(value)
            end
            self._quiRosterAuraDirty = true
            UpdateFrame(self)
        end)
    end

    local currentUnit = frame:GetAttribute("unit")
    if currentUnit then
        frame._quiRosterAuraDirty = true
        QUI_GF.SetFrameUnit(frame, currentUnit)
        AddFrameToMap(currentUnit, frame)
        local GFADecorate = ns.QUI_GroupFrameAuras
        if GFADecorate and GFADecorate.UpdateStripContainers then
            GFADecorate.UpdateStripContainers(frame)
        end
    end

    if ClickCastFrames then
        ClickCastFrames[frame] = true
    end

    local GFCC = ns.QUI_GroupFrameClickCast
    if GFCC and GFCC:IsEnabled() then
        GFCC:RegisterFrame(frame)
    end

    table.insert(QUI_GF.allFrames, frame)
end

QUI_GF.DecorateGroupFrame = DecorateGroupFrame

function QUI_GF:InitializeHeaderChild(frame)
    if not frame then return end
    DecorateGroupFrame(frame)
    if not InCombatLockdown() then
        frame:RegisterForClicks("AnyUp")
    else
        _pending.registerClicks = true
    end
end

function QUI_GF.HeaderChildCreated(_, childName)
    local child = childName and _G[childName]
    if child then
        QUI_GF:InitializeHeaderChild(child)
    end
end

local function CollectHeaderUnits(header)
    if not header or not header:IsVisible() then return end
    local i = 1
    while true do
        local child = header:GetAttribute("child" .. i)
        if not child then break end
        local unit = child:GetAttribute("unit")
        QUI_GF.SetFrameUnit(child, unit)
        if unit then
            AddFrameToMap(unit, child)
        end
        i = i + 1
    end
end

local function RebuildUnitFrameMap()
    local previousUnits = {}
    for unit in pairs(QUI_GF.unitFrameMap) do
        previousUnits[unit] = true
    end
    wipe(QUI_GF.unitFrameMap)

    CollectHeaderUnits(QUI_GF.headers.party)
    CollectHeaderUnits(QUI_GF.headers.self)

    if UseRaidSectionHeaders() and IsInRaid() then
        for _, header in ipairs(QUI_GF.raidGroupHeaders) do
            CollectHeaderUnits(header)
        end
    else
        CollectHeaderUnits(QUI_GF.headers.raid)
    end

    CollectHeaderUnits(QUI_GF.spotlightHeader)

    if _state.RefreshUnitEventRegistrations then
        _state.RefreshUnitEventRegistrations(previousUnits)
    end
end

local function EnsureAnchorFrame(key)
    local root = QUI_GF.anchorFrames[key]
    if root then return root end

    local name = key == "raid" and "QUI_RaidFramesRoot" or "QUI_PartyFramesRoot"
    local old = _G[name]
    if old then old:Hide() end

    root = CreateFrame("Frame", name, UIParent)
    root:EnableMouse(false)
    root:Hide()

    QUI_GF.anchorFrames[key] = root
    return root
end

local function GetAnchorPosition(key, db)
    local x, y
    if key == "raid" and db and db.unifiedPosition == false then
        local pos = db.raidPosition
        x, y = pos and pos.offsetX or -400, pos and pos.offsetY or 0
    else
        local pos = db and db.position
        x, y = pos and pos.offsetX or -400, pos and pos.offsetY or 0
    end

    if key == "raid" then
        local offX, offY = QUI_GF:GetRaidSizeOffset(db)
        x = x + offX
        y = y + offY
    end

    return x, y
end

function QUI_GF:GetRaidSizeOffset(db)
    if db and db.raidPerSizePositions and db.raidSizeOffsets then
        local off = db.raidSizeOffsets[GetGroupMode()]
        if off then
            return off.offsetX or 0, off.offsetY or 0
        end
    end
    return 0, 0
end

function QUI_GF:ApplyRaidAnchorWithSizeOffset(db)
    if not (_G.QUI_HasFrameAnchor and _G.QUI_HasFrameAnchor("raidFrames")) then
        return false
    end

    local anchoring = ns.QUI_Anchoring
    local faDB = QUICore and QUICore.db and QUICore.db.profile and QUICore.db.profile.frameAnchoring
    local settings = faDB and faDB.raidFrames
    if not (anchoring and anchoring.ApplyFrameAnchor and settings) then
        if _G.QUI_ApplyFrameAnchor then _G.QUI_ApplyFrameAnchor("raidFrames") end
        return true
    end

    local overrides = ns.Settings and ns.Settings.Overrides
    local anchor = overrides and overrides:Anchor("raidFrames", settings) or settings
    local offX, offY = self:GetRaidSizeOffset(db)
    if offX == 0 and offY == 0 then
        anchoring:ApplyFrameAnchor("raidFrames", anchor)
        return true
    end

    local effective = {}
    for k, v in pairs(settings) do effective[k] = v end
    effective.offsetX = (anchor.offsetX or 0) + offX
    effective.offsetY = (anchor.offsetY or 0) + offY
    anchoring:ApplyFrameAnchor("raidFrames", effective)
    return true
end

local function GetAnchorFallbackSize(key, db)
    local isRaid = key == "raid"
    local vdb = isRaid and (db and (db.raid or db)) or (db and (db.party or db))
    local layout = (vdb and vdb.layout)
        or (db and ((isRaid and db.raidLayout) or db.partyLayout))
        or (db and db.layout)

    local count
    if isRaid then
        count = (db and db.testMode and db.testMode.raidCount) or 25
    else
        count = 5
    end

    local framesPerGroup = 5
    local numGroups = math_ceil(count / framesPerGroup)
    local spacing = (layout and layout.spacing) or 2
    local groupSpacing = (layout and layout.groupSpacing) or 10
    local grow = (layout and layout.growDirection) or "DOWN"
    local horizontal = (grow == "LEFT" or grow == "RIGHT")

    local dims = vdb and vdb.dimensions
    local mode
    if count <= 5 then mode = "party"
    elseif count <= 15 then mode = "small"
    elseif count <= 25 then mode = "medium"
    else mode = "large"
    end

    local frameW, frameH
    if mode == "party" then
        frameW, frameH = (dims and dims.partyWidth) or 200, (dims and dims.partyHeight) or 40
    elseif mode == "small" then
        frameW, frameH = (dims and dims.smallRaidWidth) or 180, (dims and dims.smallRaidHeight) or 36
    elseif mode == "medium" then
        frameW, frameH = (dims and dims.mediumRaidWidth) or 160, (dims and dims.mediumRaidHeight) or 30
    else
        frameW, frameH = (dims and dims.largeRaidWidth) or 140, (dims and dims.largeRaidHeight) or 24
    end

    local totalW, totalH
    if horizontal then
        totalW = framesPerGroup * frameW + (framesPerGroup - 1) * spacing
        totalH = numGroups * frameH + (numGroups - 1) * groupSpacing
    else
        totalW = numGroups * frameW + (numGroups - 1) * groupSpacing
        totalH = framesPerGroup * frameH + (framesPerGroup - 1) * spacing
    end

    return math_max(totalW, 1), math_max(totalH, 1)
end

local function GetHeaderLeadEdge(isRaid)
    local layout = GetLayoutSettings(isRaid)
    local grow = GetLayoutGrowDirection(layout, "DOWN")
    local groupBy = isRaid and (layout and layout.groupBy or "GROUP") or "GROUP"
    local leadEdge = "LEFT"

    if grow == "LEFT" then
        leadEdge = "RIGHT"
    elseif isRaid and (grow == "DOWN" or grow == "UP") and groupBy ~= "NONE" and
        (layout and layout.groupGrowDirection) == "LEFT" then
        leadEdge = "RIGHT"
    end

    return grow, leadEdge
end

local function AnchorHeaderToRoot(root, header, grow, leadEdge, attachTo, gap, isSelfHeader)
    if not (root and header) then return end

    header:SetParent(root)
    header:ClearAllPoints()

    if attachTo then
        if grow == "UP" then
            header:SetPoint("BOTTOM" .. leadEdge, attachTo, "TOP" .. leadEdge, 0, gap or 0)
        elseif grow == "LEFT" then
            header:SetPoint("TOPRIGHT", attachTo, "TOPLEFT", -(gap or 0), 0)
        elseif grow == "RIGHT" then
            header:SetPoint("TOPLEFT", attachTo, "TOPRIGHT", gap or 0, 0)
        else
            header:SetPoint("TOP" .. leadEdge, attachTo, "BOTTOM" .. leadEdge, 0, -(gap or 0))
        end
        return
    end

    if grow == "UP" then
        header:SetPoint("BOTTOM" .. leadEdge, root, "BOTTOM" .. leadEdge, 0, 0)
    elseif grow == "LEFT" then
        header:SetPoint("TOPRIGHT", root, "TOPRIGHT", 0, 0)
    elseif grow == "RIGHT" then
        header:SetPoint("TOPLEFT", root, "TOPLEFT", 0, 0)
    else
        header:SetPoint("TOP" .. leadEdge, root, "TOP" .. leadEdge, 0, 0)
    end
end

local function UpdateAnchorRoot(key, mainHeader, selfHeader, isRaid)
    local root = EnsureAnchorFrame(key)
    local grow, leadEdge = GetHeaderLeadEdge(isRaid)
    local db = GetSettings()
    local vdb = db and (isRaid and (db.raid or db) or (db.party or db))
    local layout = vdb and vdb.layout or (db and ((isRaid and db.raidLayout) or db.partyLayout)) or (db and db.layout)
    local gap = layout and layout.spacing or 2

    local mainVisible = mainHeader and mainHeader:IsShown()
    local selfVisible = selfHeader and selfHeader:IsShown()

    if not mainVisible and not selfVisible then
        local fallbackW, fallbackH = GetAnchorFallbackSize(key, db)
        local posX, posY = GetAnchorPosition(key, db)
        root:ClearAllPoints()
        root:SetPoint("CENTER", UIParent, "CENTER", posX, posY)
        root:SetSize(fallbackW, fallbackH)
        root:Hide()
        return
    end

    local mainW = mainVisible and Helpers.SafeValue(mainHeader:GetWidth(), 1) or 0
    local mainH = mainVisible and Helpers.SafeValue(mainHeader:GetHeight(), 1) or 0
    local selfW = selfVisible and Helpers.SafeValue(selfHeader:GetWidth(), 1) or 0
    local selfH = selfVisible and Helpers.SafeValue(selfHeader:GetHeight(), 1) or 0

    local totalW, totalH
    if grow == "LEFT" or grow == "RIGHT" then
        totalW = math_max(1, mainW + (mainVisible and selfVisible and gap or 0) + selfW)
        totalH = math_max(1, math_max(mainH, selfH))
    else
        totalW = math_max(1, math_max(mainW, selfW))
        totalH = math_max(1, mainH + (mainVisible and selfVisible and gap or 0) + selfH)
    end

    root:SetSize(totalW, totalH)

    if selfVisible then
        AnchorHeaderToRoot(root, selfHeader, grow, leadEdge, nil, 0, true)
    end

    if mainVisible then
        AnchorHeaderToRoot(root, mainHeader, grow, leadEdge, selfVisible and selfHeader or nil, selfVisible and gap or 0, false)
    end

    root:Show()
end

local function GetMultiHeaderTotalSize()
    local layout = GetLayoutSettings(true)
    local grow = GetLayoutGrowDirection(layout, "DOWN")
    local groupGrow = layout and layout.groupGrowDirection
    local groupSpacing = layout and layout.groupSpacing or 10
    local horizontal = (grow == "LEFT" or grow == "RIGHT")
    if not groupGrow then
        groupGrow = horizontal and "DOWN" or "RIGHT"
    end

    local totalW, totalH = 0, 0
    local visibleCount = 0
    local populated = not _state.UseRaidNameListSections(GetSettings(), layout) and _state.GetPopulatedRaidGroups() or nil

    for g, header in ipairs(QUI_GF.raidGroupHeaders) do
        if header and header:IsShown() and (not populated or populated[g]) then
            local hW = Helpers.SafeValue(header:GetWidth(), 1)
            local hH = Helpers.SafeValue(header:GetHeight(), 1)
            visibleCount = visibleCount + 1

            if horizontal then
                totalW = math_max(totalW, hW)
                totalH = totalH + hH
            else
                totalW = totalW + hW
                totalH = math_max(totalH, hH)
            end
        end
    end

    if visibleCount > 1 then
        if horizontal then
            totalH = totalH + (visibleCount - 1) * groupSpacing
        else
            totalW = totalW + (visibleCount - 1) * groupSpacing
        end
    end

    return math_max(totalW, 1), math_max(totalH, 1)
end

-- In combat the secure party header can keep showing the subgroup until
-- raid headers take over. Yield immediately only for a native raid layout.
function _state.SetPartyVisibilityDriver(root, condition)
    if _state.partyVisibility == condition then return end
    if condition then
        RegisterStateDriver(root, "visibility", condition)
    else
        UnregisterStateDriver(root, "visibility")
    end
    _state.partyVisibility = condition
end

local function UpdateAnchorFrames()
    if InCombatLockdown() and not _state.inInitSafeWindow then
        _pending.anchorUpdate = true
        return
    end
    local db = GetSettings()
    if not db then return end

    local partyRoot = EnsureAnchorFrame("party")
    local raidRoot = EnsureAnchorFrame("raid")
    local partyX, partyY = GetAnchorPosition("party", db)
    local raidX, raidY = GetAnchorPosition("raid", db)

    local selfHdr = QUI_GF.headers.self
    local selfOnParty = selfHdr and selfHdr:IsShown() and not IsInRaid()

    UpdateAnchorRoot("party", QUI_GF.headers.party, selfOnParty and selfHdr or nil, false)
    local condition
    if partyRoot:IsShown() and QUI_GF:IsScopeEnabled("party") then
        local layout = GetLayoutSettings(false)
        local showSolo = selfOnParty or (layout and layout.showSolo)
        if not QUI_GF:IsScopeEnabled("raid") then
            condition = showSolo and "[group:raid] hide; show" or "[group:raid] hide; [group:party] show; hide"
        elseif not showSolo then
            condition = "[group] show; hide"
        end
    end
    _state.SetPartyVisibilityDriver(partyRoot, condition)

    if QUI_GF:IsScopeEnabled("raid") and UseRaidSectionHeaders(db) and IsInRaid() then
        local root = raidRoot

        local mW, mH = GetMultiHeaderTotalSize()
        local anyVisible = mW > 1 or mH > 1

        if not anyVisible and _state.UseRaidNameListSections(db, GetLayoutSettings(true)) then
            root:ClearAllPoints()
            root:Hide()
            local applyAnchor = _G.QUI_ApplyFrameAnchor
            local hasAnchor = _G.QUI_HasFrameAnchor
            if hasAnchor and hasAnchor("partyFrames") and applyAnchor then
                applyAnchor("partyFrames")
            elseif partyRoot:GetNumPoints() == 0 then
                partyRoot:SetPoint("CENTER", UIParent, "CENTER", partyX, partyY)
            end
            if QUI_GF:ApplyRaidAnchorWithSizeOffset(db) then
            elseif raidRoot:GetNumPoints() == 0 then
                raidRoot:SetPoint("CENTER", UIParent, "CENTER", raidX, raidY)
            end
            return
        end

        root:SetSize(math_max(1, mW), math_max(1, mH))
        root:Show()
    else
        UpdateAnchorRoot("raid", QUI_GF.headers.raid, nil, true)
    end

    local applyAnchor = _G.QUI_ApplyFrameAnchor
    local hasAnchor = _G.QUI_HasFrameAnchor
    if hasAnchor and hasAnchor("partyFrames") and applyAnchor then
        applyAnchor("partyFrames")
    elseif partyRoot:GetNumPoints() == 0 then
        partyRoot:SetPoint("CENTER", UIParent, "CENTER", partyX, partyY)
    end
    if QUI_GF:ApplyRaidAnchorWithSizeOffset(db) then
    elseif raidRoot:GetNumPoints() == 0 then
        raidRoot:SetPoint("CENTER", UIParent, "CENTER", raidX, raidY)
    end
end

-- Keep passive results (including inspections without an item level) while
-- their GUID stays in the group. Role and frame visibility can both change.
do
    local members = {}
    local inspector = ns.TooltipInspect

    function _state.MemberOrderActive(raid)
        -- The first header layout can run before Initialize finishes.
        if QUI_GF.testMode then return false end
        if not _state.inInitSafeWindow and
            (not QUI_GF.initialized or not _state.cachedModuleEnabled) then return false end
        local db = GetSettings()
        if not db or not db.enabled then return false end
        local scope = db[raid and "raid" or "party"]
        return not scope or scope.enabled ~= false
    end

    local function SplitActive(raid)
        local layout = GetLayoutSettings(raid)
        return layout and Order.SplitDPS(layout, raid) and _state.MemberOrderActive(raid)
    end

    function _state.PruneDamageRoster()
        if not next(members) or InCombatLockdown() then return end
        local raid = IsInRaid()
        if not SplitActive(raid) then
            wipe(members)
            return
        end
        local prefix = raid and "raid" or "party"
        local count = raid and GetNumGroupMembers() or GetNumSubgroupMembers()
        for i = 1, count do
            local guid = UnitGUID(prefix .. i)
            if not IsSecretValue(guid) and members[guid] then members[guid].present = true end
        end
        for guid, member in pairs(members) do
            if not member.present then members[guid] = nil end
            member.present = nil
        end
    end

    function _state.ClearDamageRoster()
        wipe(members)
    end

    function _state.DamageType(plan, role, classFile, unit, rosterName)
        if not plan.damage or role ~= "DAMAGER" then return end
        local kind = Order.DamageType(classFile)
        if kind or classFile == "UNKNOWN" or not unit or InCombatLockdown() then return kind end
        if not _state.MemberOrderActive(IsInRaid()) then return end
        if rosterName and not _state.UnitNameMatchesRoster(unit, rosterName) then return end
        if _state.IsPlayerUnit(unit) then
            local specID = Helpers.GetCurrentSpecID()
            if not IsSecretValue(specID) then return Order.DamageType(classFile, specID) end
            return
        end
        local guid = UnitGUID(unit)
        if IsSecretValue(guid) or not guid then return end
        local member = members[guid]
        if not member or member.classFile ~= classFile then
            local specID = inspector and inspector:GetCachedSpecID(guid)
            member = { classFile = classFile, kind = Order.DamageType(classFile, specID) }
            members[guid] = member
        end
        return member.kind
    end

    local function OnInspectReady(guid, unit, data)
        if InCombatLockdown() or IsSecretValue(guid) then return end
        local member = members[guid]
        if not member or IsSecretValue(unit) or not unit or not SplitActive(IsInRaid()) then return end
        local current = UnitGUID(unit)
        if IsSecretValue(current) or current ~= guid then return end
        local specID
        if data then
            specID = data.specID
        else
            specID = inspector:ReadInspectedSpecID(unit, guid)
        end
        -- An incomplete response says nothing about a previous good read.
        if not specID then return end
        local kind = Order.DamageType(member.classFile, specID)
        if member.kind ~= kind then
            member.kind = kind
            _state.ScheduleMemberOrder()
        end
    end
    if inspector and inspector.RegisterInspectReadyCallback then
        inspector:RegisterInspectReadyCallback(OnInspectReady)
    end

    function _state.DamageSpecChanged(unit)
        if IsSecretValue(unit) or type(unit) ~= "string" then return end
        local raid = IsInRaid()
        if not SplitActive(raid) then return end
        if unit ~= "player" then
            if not unit:match(raid and "^raid%d+$" or "^party%d+$") then return end
            local guid = UnitGUID(unit)
            if IsSecretValue(guid) or not guid then return end
            if members[guid] then
                members[guid].kind = nil
            elseif not _state.IsPlayerUnit(unit) then
                return
            end
        end
        _state.ScheduleMemberOrder()
    end
end

---------------------------------------------------------------------------
-- Party include-list (hidden players active). The secure header only honors
-- nameList when NEITHER groupFilter nor roleFilter is set, and its nameList
-- branch ignores groupBy entirely (SecureGroupHeaders.lua:410-495) — so
-- hideDPS and role ordering are folded into the computed list here and the
-- header sorts by NAMELIST order. The header's showPlayer/showParty/showSolo
-- attributes still gate which units are iterated at all.
---------------------------------------------------------------------------
do  -- do-block: keeps these helpers off the main chunk's 200-local budget
local PARTY_NAMELIST_UNITS = { "player", "party1", "party2", "party3", "party4" }

local function BuildPartyNameListEntries(layout, hiddenSet)
    local entries = {}
    local plan = Order.Resolve(layout, false, true)
    local needRole = layout.hideDPS == true or plan.byRole
    local split = plan.damage and not IsInRaid()
    for i = 1, #PARTY_NAMELIST_UNITS do
        local unit = PARTY_NAMELIST_UNITS[i]
        if UnitExists(unit) then
            local name, server = UnitName(unit)
            if IsSecretValue(name) then name = nil end
            if IsSecretValue(server) then server = nil end
            if name then
                -- Mirror SecureGroupHeaders' GetGroupRosterInfo name format
                -- so include-list tokens compare equal for cross-realm units.
                if server and server ~= "" then
                    name = name .. "-" .. server
                end
                local role = "NONE"
                if needRole then
                    role = UnitGroupRolesAssigned(unit)
                    role = IsSecretValue(role) and "NONE" or Order.Role(role)
                end
                local keep = not Helpers.NameListContains(hiddenSet, name)
                if keep and layout.hideDPS == true then
                    -- Same semantics as the roleFilter="TANK,HEALER" path,
                    -- including hiding a DPS-spec player's own frame.
                    keep = role == "TANK" or role == "HEALER"
                end
                if keep then
                    local classFile = "UNKNOWN"
                    if plan.byClass or split then
                        local _, token = UnitClass(unit)
                        if not IsSecretValue(token) then classFile = Order.Class(token) end
                    end
                    entries[#entries + 1] = {
                        name = name, role = role, index = i, classFile = classFile, sortName = name,
                        damageType = split and _state.DamageType(plan, role, classFile, unit),
                    }
                end
            end
        end
    end

    table_sort(entries, function(a, b) return Order.Less(plan, a, b) end)
    return entries
end

-- Returns nil when no hidden-players list is configured (normal attribute
-- path applies). Otherwise: nameList (may be "" — a valid everyone-filtered
-- include list that keeps the header showing nobody), the count of non-player
-- members kept, and whether the player's own entry survived the filters.
_state.GetPartyNameListInfo = function(layout, db)
    local hiddenSet = _state.GetHiddenPlayerSet(db)
    if not hiddenSet then return nil end

    local entries = BuildPartyNameListEntries(layout, hiddenSet)
    local names, memberCount, hasPlayer = {}, 0, false
    for i = 1, #entries do
        names[i] = entries[i].name
        if entries[i].index == 1 then
            hasPlayer = true
        else
            memberCount = memberCount + 1
        end
    end

    return {
        nameList = table_concat(names, ","),
        memberCount = memberCount,
        hasPlayer = hasPlayer,
    }
end
end  -- do-block

local function GetVisiblePartyUnitCount()
    local layout = GetLayoutSettings(false)
    if not layout then return 0 end

    local db = GetSettings()
    local selfFirst = GetPartySelfFirst(db)

    if IsInRaid() then
        return 0
    end

    local info = _state.GetPartyNameListInfo(layout, db)

    if IsInGroup() then
        local subgroupCount
        if info then
            subgroupCount = info.memberCount
        elseif type(GetNumSubgroupMembers) == "function" then
            subgroupCount = GetNumSubgroupMembers() or 0
        else
            subgroupCount = math_max((GetNumGroupMembers() or 0) - 1, 0)
        end

        if selfFirst or layout.showPlayer == false then
            return subgroupCount
        end

        return subgroupCount + ((not info or info.hasPlayer) and 1 or 0)
    end

    if selfFirst or not layout.showSolo then
        return 0
    end

    return (not info or info.hasPlayer) and 1 or 0
end

local function ConfigurePartyHeader(header)
    local layout = GetLayoutSettings(false)
    if not layout then return end

    local mode = "party"
    local w, h = GetFrameDimensions(mode)
    _state.SetHeaderAttributeIfChanged(header, "qui-unit-width", w)
    _state.SetHeaderAttributeIfChanged(header, "qui-unit-height", h)

    local db = GetSettings()
    local selfFirst = GetPartySelfFirst(db)
    local inParty = IsInGroup() and not IsInRaid()
    local showSolo = (not inParty) and layout.showSolo and not selfFirst

    _state.SetHeaderAttributeIfChanged(header, "showParty", true)
    _state.SetHeaderAttributeIfChanged(header, "showPlayer", (not selfFirst and ((inParty and layout.showPlayer ~= false) or showSolo)) and true or false)
    _state.SetHeaderAttributeIfChanged(header, "showRaid", false)
    _state.SetHeaderAttributeIfChanged(header, "showSolo", showSolo or false)
    _state.SetHeaderAttributeIfChanged(header, "maxColumns", 1)
    _state.SetHeaderAttributeIfChanged(header, "unitsPerColumn", 5)

    local spacing = layout.spacing or 2

    local grow = GetLayoutGrowDirection(layout, "DOWN")
    if grow == "DOWN" then
        _state.SetHeaderAttributeIfChanged(header, "point", "TOP")
        _state.SetHeaderAttributeIfChanged(header, "yOffset", -spacing)
        _state.SetHeaderAttributeIfChanged(header, "xOffset", 0)
    elseif grow == "UP" then
        _state.SetHeaderAttributeIfChanged(header, "point", "BOTTOM")
        _state.SetHeaderAttributeIfChanged(header, "yOffset", spacing)
        _state.SetHeaderAttributeIfChanged(header, "xOffset", 0)
    elseif grow == "RIGHT" then
        _state.SetHeaderAttributeIfChanged(header, "point", "LEFT")
        _state.SetHeaderAttributeIfChanged(header, "xOffset", spacing)
        _state.SetHeaderAttributeIfChanged(header, "yOffset", 0)
    elseif grow == "LEFT" then
        _state.SetHeaderAttributeIfChanged(header, "point", "RIGHT")
        _state.SetHeaderAttributeIfChanged(header, "xOffset", -spacing)
        _state.SetHeaderAttributeIfChanged(header, "yOffset", 0)
    end

    local nameListInfo = _state.GetPartyNameListInfo(layout, db)
    header._quiNameListOrder = nameListInfo ~= nil
    if nameListInfo then
        _state.WatchMemberOrder(header)
        -- Include-list mode (hidden players configured): drive the header
        -- from a computed nameList. Ordering discipline mirrors the raid
        -- section path — set nameList/sortMethod FIRST so no intermediate
        -- state leaves the header filterless, then clear roleFilter/groupBy
        -- (a set roleFilter would make the header ignore nameList entirely).
        header._quiSecondaryOrder = nil
        _state.SetHeaderAttributeIfChanged(header, "nameList", nameListInfo.nameList)
        _state.SetHeaderAttributeIfChanged(header, "sortMethod", "NAMELIST")
        _state.SetHeaderAttributeIfChanged(header, "groupBy", nil)
        _state.SetHeaderAttributeIfChanged(header, "groupingOrder", nil)
        _state.SetHeaderAttributeIfChanged(header, "roleFilter", nil)
    else
        _state.ConfigureMemberOrder(header, Order.Resolve(layout, false))
        _state.SetHeaderAttributeIfChanged(header, "roleFilter", layout.hideDPS and "TANK,HEALER" or nil)
        -- Cleared LAST when leaving include-list mode: while roleFilter/groupBy
        -- are being restored above, a still-set nameList keeps the header in a
        -- valid filtered state instead of briefly showing everyone.
        _state.SetHeaderAttributeIfChanged(header, "nameList", nil)
    end
end

local function ConfigureRaidHeader(header)
    local layout = GetLayoutSettings(true)
    if not layout then return end

    local mode = GetGroupMode()
    local w, h = GetFrameDimensions(mode ~= "party" and mode or "small")
    _state.SetHeaderAttributeIfChanged(header, "qui-unit-width", w)
    _state.SetHeaderAttributeIfChanged(header, "qui-unit-height", h)

    _state.SetHeaderAttributeIfChanged(header, "showRaid", true)
    _state.SetHeaderAttributeIfChanged(header, "showParty", false)
    _state.SetHeaderAttributeIfChanged(header, "showPlayer", false)
    _state.SetHeaderAttributeIfChanged(header, "showSolo", false)

    local spacing = layout.spacing or 2
    local groupSpacing = layout.groupSpacing or 10

    local grow = GetLayoutGrowDirection(layout, "DOWN")
    if grow == "DOWN" then
        _state.SetHeaderAttributeIfChanged(header, "point", "TOP")
        _state.SetHeaderAttributeIfChanged(header, "yOffset", -spacing)
        _state.SetHeaderAttributeIfChanged(header, "xOffset", 0)
    elseif grow == "UP" then
        _state.SetHeaderAttributeIfChanged(header, "point", "BOTTOM")
        _state.SetHeaderAttributeIfChanged(header, "yOffset", spacing)
        _state.SetHeaderAttributeIfChanged(header, "xOffset", 0)
    elseif grow == "RIGHT" then
        _state.SetHeaderAttributeIfChanged(header, "point", "LEFT")
        _state.SetHeaderAttributeIfChanged(header, "xOffset", spacing)
        _state.SetHeaderAttributeIfChanged(header, "yOffset", 0)
    elseif grow == "LEFT" then
        _state.SetHeaderAttributeIfChanged(header, "point", "RIGHT")
        _state.SetHeaderAttributeIfChanged(header, "xOffset", -spacing)
        _state.SetHeaderAttributeIfChanged(header, "yOffset", 0)
    end

    local horizontal = (grow == "LEFT" or grow == "RIGHT")
    local groupBy = layout.groupBy or "GROUP"
    local isFlat = (groupBy == "NONE")
    local groupLimit = _state.GetRaidGroupLimit(layout)
    local groupFilter = _state.GetRaidGroupFilterString(layout)

    if isFlat then
        local upc = layout.unitsPerFlat or 5
        _state.SetHeaderAttributeIfChanged(header, "unitsPerColumn", upc)
        _state.SetHeaderAttributeIfChanged(header, "maxColumns", math.ceil((groupLimit * 5) / upc))
        _state.SetHeaderAttributeIfChanged(header, "columnSpacing", spacing)
    else
        _state.SetHeaderAttributeIfChanged(header, "maxColumns", groupLimit)
        _state.SetHeaderAttributeIfChanged(header, "unitsPerColumn", 5)
        _state.SetHeaderAttributeIfChanged(header, "columnSpacing", groupSpacing)
    end

    if horizontal then
        _state.SetHeaderAttributeIfChanged(header, "columnAnchorPoint", "TOP")
    else
        local groupGrow = layout.groupGrowDirection or "RIGHT"
        if groupGrow == "RIGHT" then
            _state.SetHeaderAttributeIfChanged(header, "columnAnchorPoint", "LEFT")
        else
            _state.SetHeaderAttributeIfChanged(header, "columnAnchorPoint", "RIGHT")
        end
    end

    _state.SetHeaderAttributeIfChanged(header, "groupFilter", groupLimit < 8 and groupFilter or nil)
    _state.ConfigureMemberOrder(header, Order.Resolve(layout, true))
end

_state.SetHeaderAttributeIfChanged = function(header, name, value)
    if header:GetAttribute(name) ~= value then
        header:SetAttribute(name, value)
    end
end

-- SecureGroupHeaderTemplate supports one grouping key. For extra keys, ask it
-- to display a permutation of its current members once, outside combat. Restore
-- its live filters synchronously without triggering another layout. The next
-- secure roster event can immediately admit newcomers with the primary order.
do
local function ReadMember(plan, unit, slot)
    local name, classFile, role
    local raidIndex = unit:match("^raid(%d+)$")
    if raidIndex then
        local _
        name, _, _, _, _, classFile, _, _, _, _, _, role = GetRaidRosterInfo(tonumber(raidIndex))
    else
        local player, realm = UnitName(unit)
        if IsSecretValue(player) or IsSecretValue(realm) or not player then return end
        name = realm and realm ~= "" and (player .. "-" .. realm) or player
        classFile = select(2, UnitClass(unit))
        role = UnitGroupRolesAssigned(unit)
    end
    if IsSecretValue(name) or not name or IsSecretValue(classFile) or IsSecretValue(role) then return end
    -- A spec change can merge two previously split groups without a native
    -- roster update. Break new ties by the original unit index or name.
    classFile, role = Order.Class(classFile), Order.Role(role)
    return {
        name = name, slot = slot, classFile = classFile, role = role, sortName = name,
        index = tonumber(raidIndex or unit:match("^party(%d+)$")) or 0,
        damageType = _state.DamageType(plan, role, classFile, unit, raidIndex and name),
    }
end

local function ApplySecondaryOrder(header)
    local plan = header._quiSecondaryOrder
    if not plan or not header:IsVisible() or header:GetAttribute("nameList") then return end
    if InCombatLockdown() then
        _pending.visibilityUpdate = true
        return
    end

    local entries, seen = {}, {}
    for i = 1, 40 do
        local child = header:GetAttribute("child" .. i)
        local unit = child and child:GetAttribute("unit")
        if IsSecretValue(unit) then return end
        if not unit then break end
        local member = ReadMember(plan, unit, i)
        if not member or seen[member.name] then return end
        seen[member.name] = true
        entries[i] = member
    end
    table_sort(entries, function(a, b) return Order.Less(plan, a, b) end)
    local names, changed = {}, false
    for i, member in ipairs(entries) do
        names[i] = member.name
        if member.slot ~= i then changed = true end
    end
    if not changed then return end

    local groupFilter = header:GetAttribute("groupFilter")
    local roleFilter = header:GetAttribute("roleFilter")
    if groupFilter then header:SetAttributeNoHandler("groupFilter", nil) end
    if roleFilter then header:SetAttributeNoHandler("roleFilter", nil) end
    header:SetAttributeNoHandler("sortMethod", "NAMELIST")
    ns.SafeCallMethod("report", header, "SetAttribute", "nameList", table_concat(names, ","))
    header:SetAttributeNoHandler("nameList", nil)
    header:SetAttributeNoHandler("sortMethod", plan.method)
    if groupFilter then header:SetAttributeNoHandler("groupFilter", groupFilter) end
    if roleFilter then header:SetAttributeNoHandler("roleFilter", roleFilter) end
end

function _state.ScheduleMemberOrder()
    if _state.orderRefreshPending or not _state.MemberOrderActive(IsInRaid()) then return end
    if InCombatLockdown() then
        _pending.visibilityUpdate = true
        return
    end
    _state.orderRefreshPending = true
    C_Timer.After(0, function()
        _state.orderRefreshPending = nil
        _state.RefreshMemberOrder()
    end)
end

-- The native OnShow rebinds children even when only a parent was hidden.
-- Wait until all secure handlers have run before restoring extra priorities.
local function ScheduleVisibleOrder(header)
    if (header._quiSecondaryOrder or header._quiNameListOrder) and header:IsVisible() then
        _state.ScheduleMemberOrder()
    end
end

-- GROUP_ROSTER_UPDATE already goes through UpdateHeaderVisibility.
local function OnHeaderEvent(header, event)
    if event == "UNIT_NAME_UPDATE" then ScheduleVisibleOrder(header) end
end

-- A hidden header defers rebinding its children until the native OnShow.
-- Include lists also need target anchors and aura displays refreshed then.
function _state.WatchMemberOrder(header)
    if header._quiOrderHook then return end
    header._quiOrderHook = true
    header:HookScript("OnEvent", OnHeaderEvent)
    header:HookScript("OnShow", ScheduleVisibleOrder)
end

function _state.ConfigureMemberOrder(header, plan, group)
    local key = plan.primary or (group and "GROUP")
    -- A visible header requires a groupingOrder at every update with groupBy set.
    if not key then _state.SetHeaderAttributeIfChanged(header, "groupBy", nil) end
    _state.SetHeaderAttributeIfChanged(header, "groupingOrder", plan.csv or group)
    if key then _state.SetHeaderAttributeIfChanged(header, "groupBy", key) end
    _state.SetHeaderAttributeIfChanged(header, "sortMethod", plan.method)

    if plan.secondary then
        header._quiSecondaryOrder = plan
        _state.WatchMemberOrder(header)
    elseif header._quiSecondaryOrder then
        header._quiSecondaryOrder = nil
        _state.RefreshHeaderRoster(header)
    end
end

function _state.ApplyMemberOrder()
    if IsInRaid() then
        if QUI_GF.headers.raid then ApplySecondaryOrder(QUI_GF.headers.raid) end
        for _, header in ipairs(QUI_GF.raidGroupHeaders) do ApplySecondaryOrder(header) end
    elseif QUI_GF.headers.party then
        ApplySecondaryOrder(QUI_GF.headers.party)
    end
end
end

local function ConfigureRaidGroupHeaders()
    local layout = GetLayoutSettings(true)
    if not layout then return end

    local mode = GetGroupMode()
    local w, h = GetFrameDimensions(mode ~= "party" and mode or "small")
    local spacing = layout.spacing or 2

    local grow = GetLayoutGrowDirection(layout, "DOWN")
    local point, xOff, yOff
    if grow == "DOWN" then
        point, xOff, yOff = "TOP", 0, -spacing
    elseif grow == "UP" then
        point, xOff, yOff = "BOTTOM", 0, spacing
    elseif grow == "RIGHT" then
        point, xOff, yOff = "LEFT", spacing, 0
    elseif grow == "LEFT" then
        point, xOff, yOff = "RIGHT", -spacing, 0
    end
    local columnAnchorPoint = GetRaidColumnAnchorPoint(layout, grow)

    local db = GetSettings()
    local useNameListSections = _state.UseRaidNameListSections(db, layout)
    local sections = useNameListSections and GetRaidDisplaySections() or nil
    local plan = not useNameListSections and Order.Resolve(layout, true)
    local groupLimit = _state.GetRaidGroupLimit(layout)

    for g, header in ipairs(QUI_GF.raidGroupHeaders) do
        local section = sections and sections[g] or nil
        if header then
            _state.SetHeaderAttributeIfChanged(header, "qui-unit-width", w)
            _state.SetHeaderAttributeIfChanged(header, "qui-unit-height", h)
            _state.SetHeaderAttributeIfChanged(header, "point", point)
            _state.SetHeaderAttributeIfChanged(header, "xOffset", xOff)
            _state.SetHeaderAttributeIfChanged(header, "yOffset", yOff)
            _state.SetHeaderAttributeIfChanged(header, "showRaid", true)
            _state.SetHeaderAttributeIfChanged(header, "showParty", false)
            _state.SetHeaderAttributeIfChanged(header, "showPlayer", false)
            _state.SetHeaderAttributeIfChanged(header, "showSolo", false)
            _state.SetHeaderAttributeIfChanged(header, "columnSpacing", spacing)
            _state.SetHeaderAttributeIfChanged(header, "columnAnchorPoint", columnAnchorPoint)
            _state.SetHeaderAttributeIfChanged(header, "sortDir", "ASC")

            if useNameListSections or g > groupLimit then header._quiSecondaryOrder = nil end
            header._quiNameListOrder = section ~= nil
            if section then
                _state.WatchMemberOrder(header)
                local unitsPerColumn = math_max(1, math_min(section.memberCount, GetRaidSectionUnitsPerColumn(layout)))
                _state.SetHeaderAttributeIfChanged(header, "maxColumns", math_max(1, math.ceil(section.memberCount / unitsPerColumn)))
                _state.SetHeaderAttributeIfChanged(header, "unitsPerColumn", unitsPerColumn)
                _state.SetHeaderAttributeIfChanged(header, "nameList", section.nameList)
                _state.SetHeaderAttributeIfChanged(header, "sortMethod", "NAMELIST")
                _state.SetHeaderAttributeIfChanged(header, "sortDir", "ASC")
                _state.SetHeaderAttributeIfChanged(header, "groupBy", nil)
                _state.SetHeaderAttributeIfChanged(header, "groupFilter", nil)
                _state.SetHeaderAttributeIfChanged(header, "groupingOrder", nil)
            elseif useNameListSections then
                _state.SetHeaderAttributeIfChanged(header, "maxColumns", 1)
                _state.SetHeaderAttributeIfChanged(header, "unitsPerColumn", 1)
                _state.SetHeaderAttributeIfChanged(header, "groupBy", nil)
                _state.SetHeaderAttributeIfChanged(header, "groupFilter", nil)
                _state.SetHeaderAttributeIfChanged(header, "groupingOrder", nil)
                _state.SetHeaderAttributeIfChanged(header, "nameList", nil)
                _state.SetHeaderAttributeIfChanged(header, "sortMethod", "INDEX")
            else
                _state.SetHeaderAttributeIfChanged(header, "maxColumns", 1)
                _state.SetHeaderAttributeIfChanged(header, "unitsPerColumn", 5)
                if g <= groupLimit then
                    _state.SetHeaderAttributeIfChanged(header, "groupFilter", tostring(g))
                    _state.ConfigureMemberOrder(header, plan, tostring(g))
                    _state.SetHeaderAttributeIfChanged(header, "nameList", nil)
                else
                    _state.SetHeaderAttributeIfChanged(header, "groupBy", nil)
                    _state.SetHeaderAttributeIfChanged(header, "groupFilter", nil)
                    _state.SetHeaderAttributeIfChanged(header, "groupingOrder", nil)
                    _state.SetHeaderAttributeIfChanged(header, "nameList", nil)
                    _state.SetHeaderAttributeIfChanged(header, "sortMethod", "INDEX")
                end
            end
        end
    end

    return sections
end

function _state.UpdateRaidGroupLabel(header, g, layout)
    if not header then return end
    local vdb = GetVisualDB(true)
    local s = vdb and vdb.groupNumber
    local groupedByGroup = ((layout and layout.groupBy) or "GROUP") == "GROUP"
    local show = s and s.showGroupNumber == true and groupedByGroup and header:IsShown()

    local lbl = header._quiGroupLabel
    if lbl then lbl._quiEnabled = show end
    if not show then
        if lbl then lbl:Hide() end
        return
    end

    if not lbl then
        lbl = CreateFrame("Frame", nil, header)
        lbl:SetAllPoints(header)
        lbl.text = lbl:CreateFontString(nil, "OVERLAY")
        header._quiGroupLabel = lbl
        lbl._quiEnabled = true
        local child = header:GetAttribute("child1")
        if child then
            child:HookScript("OnShow", function()
                if lbl._quiEnabled then lbl:Show() end
            end)
            child:HookScript("OnHide", function() lbl:Hide() end)
        end
    end
    lbl:SetFrameLevel(header:GetFrameLevel() + 10)

    local size = tonumber(s.groupNumberFontSize) or 12
    ns.Helpers.ApplyFontWithFallback(lbl.text, GetFontPath(true), size, GetFontOutline(true))
    lbl.text:SetText(((ns.L and ns.L["Group"]) or "Group") .. " " .. g)
    local c = s.groupNumberTextColor or COLORS.WHITE
    lbl.text:SetTextColor(c[1] or 1, c[2] or 1, c[3] or 1, c[4] or 1)
    lbl.text:SetWordWrap(false)

    local anchor = s.groupNumberAnchor or "TOPRIGHT"
    local selfPoint, blockPoint = anchor, anchor
    if anchor == "CENTER" then
        selfPoint, blockPoint = "CENTER", "CENTER"
    elseif anchor:find("TOP") then
        selfPoint = (anchor:gsub("TOP", "BOTTOM"))
    elseif anchor:find("BOTTOM") then
        selfPoint = (anchor:gsub("BOTTOM", "TOP"))
    elseif anchor == "LEFT" then
        selfPoint = "RIGHT"
    elseif anchor == "RIGHT" then
        selfPoint = "LEFT"
    end
    lbl.text:ClearAllPoints()
    lbl.text:SetPoint(selfPoint, lbl, blockPoint,
        tonumber(s.groupNumberOffsetX) or 0, tonumber(s.groupNumberOffsetY) or 0)

    local child = header:GetAttribute("child1")
    lbl:SetShown(child and child:IsShown())
    lbl.text:Show()
end

local function PositionRaidGroupHeaders()
    if InCombatLockdown() and not _state.inInitSafeWindow then
        _pending.groupReflow = true
        return
    end

    local layout = GetLayoutSettings(true)
    if not layout then return end

    local grow = GetLayoutGrowDirection(layout, "DOWN")
    local groupGrow = layout.groupGrowDirection
    local groupSpacing = layout.groupSpacing or 10
    local horizontal = (grow == "LEFT" or grow == "RIGHT")

    if not groupGrow then
        groupGrow = horizontal and "DOWN" or "RIGHT"
    end

    local raidRoot = QUI_GF.anchorFrames.raid
    local prevHeader = nil

    local populated = not _state.UseRaidNameListSections(GetSettings(), layout) and _state.GetPopulatedRaidGroups() or nil
    local orderedHeaders = {}
    for pass = 1, 2 do
        for g, header in ipairs(QUI_GF.raidGroupHeaders) do
            local hasMembers = not populated or populated[g] ~= nil
            if (pass == 1) == hasMembers then
                orderedHeaders[#orderedHeaders + 1] = header
            end
        end
    end

    for _, header in ipairs(orderedHeaders) do
        if header:IsShown() then
            header:ClearAllPoints()

            if not prevHeader then
                if horizontal then
                    if groupGrow == "UP" then
                        if grow == "RIGHT" then
                            header:SetPoint("BOTTOMLEFT", raidRoot, "BOTTOMLEFT", 0, 0)
                        else
                            header:SetPoint("BOTTOMRIGHT", raidRoot, "BOTTOMRIGHT", 0, 0)
                        end
                    else
                        if grow == "RIGHT" then
                            header:SetPoint("TOPLEFT", raidRoot, "TOPLEFT", 0, 0)
                        else
                            header:SetPoint("TOPRIGHT", raidRoot, "TOPRIGHT", 0, 0)
                        end
                    end
                else
                    if groupGrow == "LEFT" then
                        if grow == "DOWN" then
                            header:SetPoint("TOPRIGHT", raidRoot, "TOPRIGHT", 0, 0)
                        else
                            header:SetPoint("BOTTOMRIGHT", raidRoot, "BOTTOMRIGHT", 0, 0)
                        end
                    else
                        if grow == "DOWN" then
                            header:SetPoint("TOPLEFT", raidRoot, "TOPLEFT", 0, 0)
                        else
                            header:SetPoint("BOTTOMLEFT", raidRoot, "BOTTOMLEFT", 0, 0)
                        end
                    end
                end
            else
                if horizontal then
                    if groupGrow == "UP" then
                        if grow == "RIGHT" then
                            header:SetPoint("BOTTOMLEFT", prevHeader, "TOPLEFT", 0, groupSpacing)
                        else
                            header:SetPoint("BOTTOMRIGHT", prevHeader, "TOPRIGHT", 0, groupSpacing)
                        end
                    else
                        if grow == "RIGHT" then
                            header:SetPoint("TOPLEFT", prevHeader, "BOTTOMLEFT", 0, -groupSpacing)
                        else
                            header:SetPoint("TOPRIGHT", prevHeader, "BOTTOMRIGHT", 0, -groupSpacing)
                        end
                    end
                else
                    if groupGrow == "LEFT" then
                        if grow == "DOWN" then
                            header:SetPoint("TOPRIGHT", prevHeader, "TOPLEFT", -groupSpacing, 0)
                        else
                            header:SetPoint("BOTTOMRIGHT", prevHeader, "BOTTOMLEFT", -groupSpacing, 0)
                        end
                    else
                        if grow == "DOWN" then
                            header:SetPoint("TOPLEFT", prevHeader, "TOPRIGHT", groupSpacing, 0)
                        else
                            header:SetPoint("BOTTOMLEFT", prevHeader, "BOTTOMRIGHT", groupSpacing, 0)
                        end
                    end
                end
            end

            prevHeader = header
        end
        _state.UpdateRaidGroupLabel(header, header._raidGroupIndex, layout)
    end
end

function _state.RefreshAllRaidGroupLabels()
    if InCombatLockdown() then return end
    if not QUI_GF.raidGroupHeaders then return end
    local layout = GetLayoutSettings(true)
    for g, header in ipairs(QUI_GF.raidGroupHeaders) do
        _state.UpdateRaidGroupLabel(header, g, layout)
    end
end

function _state.EnsureRaidHeaders()
    if InCombatLockdown() and not _state.inInitSafeWindow then return end
    if not QUI_GF:IsScopeEnabled("raid") then return end
    local db = GetSettings()
    local useSections = UseRaidSectionHeaders(db)
    local layout = GetLayoutSettings(true)
    local groupBy = layout and layout.groupBy or "GROUP"
    local count = groupBy == "CLASS" and MAX_RAID_SECTION_HEADERS
        or groupBy == "ROLE" and #RAID_SECTION_ROLE_ORDER
        or groupBy == "GROUP" and 8 or 1
    if useSections then
        local ready = #QUI_GF.raidGroupHeaders >= count
        if ready and (groupBy == "GROUP" or (ns.Client and ns.Client.restrictedExecutionUnavailable)) then
            local capacity = groupBy == "GROUP" and 5 or 40
            for g = 1, count do
                if not QUI_GF.raidGroupHeaders[g]:GetAttribute("child" .. capacity) then
                    ready = false
                    break
                end
            end
        end
        if ready then return end
    elseif QUI_GF.headers.raid then
        return
    end

    local raidRoot = EnsureAnchorFrame("raid")
    local rootShown = raidRoot:IsShown()
    local mode = GetGroupMode()
    local w, h = GetFrameDimensions(mode ~= "party" and mode or "small")
    local grow = GetLayoutGrowDirection(layout, "DOWN")
    local spacing = layout and layout.spacing or 2
    local preallocate = not useSections and 40 or groupBy == "GROUP" and 5 or nil

    for g = 1, useSections and count or 1 do
        local header
        if useSections then
            header = QUI_GF.raidGroupHeaders[g]
        else
            header = QUI_GF.headers.raid
        end
        if not header then
            local name = useSections and ("QUI_RaidGroup" .. g .. "Header") or "QUI_RaidHeader"
            header = CreateFrame("Frame", name, raidRoot, "SecureGroupHeaderTemplate")
            header:Hide()
            if useSections then
                header._raidGroupIndex = g
                QUI_GF.raidGroupHeaders[g] = header
            else
                QUI_GF.headers.raid = header
            end
            header:SetAttribute("template", "SecureUnitButtonTemplate,BackdropTemplate,PingableUnitFrameTemplate")
            header.QUI_OnChildCreated = QUI_GF.HeaderChildCreated
            ns.QUI_GroupFrameIconLayout.ConfigureHeaderInitialization(header, ns.QUI_GroupFrameIconLayout.HEADER_INIT_CONFIG_FUNC)
            header:SetMovable(true)
            header:SetClampedToScreen(true)
            header:SetSize(w, h)

            if useSections then
                header:SetAttribute("showRaid", true)
                header:SetAttribute("showParty", false)
                header:SetAttribute("showPlayer", false)
                header:SetAttribute("showSolo", false)
                header:SetAttribute("groupBy", "GROUP")
                header:SetAttribute("groupFilter", tostring(g))
                header:SetAttribute("groupingOrder", tostring(g))
                header:SetAttribute("maxColumns", 1)
                header:SetAttribute("unitsPerColumn", 5)
                header:SetAttribute("point", grow == "UP" and "BOTTOM" or grow == "LEFT" and "RIGHT"
                    or grow == "RIGHT" and "LEFT" or "TOP")
                header:SetAttribute("xOffset", grow == "RIGHT" and spacing or grow == "LEFT" and -spacing or 0)
                header:SetAttribute("yOffset", grow == "UP" and spacing or grow == "DOWN" and -spacing or 0)
                header:SetAttribute("columnAnchorPoint", GetRaidColumnAnchorPoint(layout, grow))
            else
                ConfigureRaidHeader(header)
            end
        end

        _state.SetHeaderAttributeIfChanged(header, "qui-unit-width", w)
        _state.SetHeaderAttributeIfChanged(header, "qui-unit-height", h)

        if preallocate and not header:GetAttribute("child" .. preallocate) then
            local headerShown = header:IsShown()
            header:Hide()
            if useSections then
                header:SetAttribute("maxColumns", 1)
                header:SetAttribute("unitsPerColumn", 5)
            end
            header:SetAttribute("showPlayer", true)
            header:SetAttribute("showSolo", true)
            header:SetAttribute("startingIndex", 1 - preallocate)
            raidRoot:Show()
            header:Show()
            header:SetAttribute("startingIndex", 1)
            header:Hide()
            header:SetAttribute("showPlayer", false)
            header:SetAttribute("showSolo", false)
            if headerShown then header:Show() end
        end
    end
    if ns.Client and ns.Client.restrictedExecutionUnavailable then
        raidRoot:Show()
        for g = 1, useSections and count or 1 do
            local header = useSections and QUI_GF.raidGroupHeaders[g] or QUI_GF.headers.raid
            ns.QUI_GroupFrameIconLayout.PreallocateHeaderChildren(header, groupBy == "GROUP" and useSections and 5 or 40)
        end
    end
    if not rootShown then raidRoot:Hide() end
    _state.ApplyHUDLayering()
end

function _state.EnsurePartyHeaders()
    if QUI_GF.headers.party or not QUI_GF:IsScopeEnabled("party") then return end
    local db = GetSettings()
    local position = db.position
    local partyRoot = EnsureAnchorFrame("party")

    local initConfigFunc = ns.QUI_GroupFrameIconLayout.HEADER_INIT_CONFIG_FUNC

    local partyHeader = CreateFrame("Frame", "QUI_PartyHeader", partyRoot, "SecureGroupHeaderTemplate")
    partyHeader:SetAttribute("template", "SecureUnitButtonTemplate,BackdropTemplate,PingableUnitFrameTemplate")
    partyHeader.QUI_OnChildCreated = QUI_GF.HeaderChildCreated
    ns.QUI_GroupFrameIconLayout.ConfigureHeaderInitialization(partyHeader, initConfigFunc)
    QUI_GF.headers.party = partyHeader
    ConfigurePartyHeader(partyHeader)

    local partyW, partyH = CalculateHeaderSize(db, 5)
    partyHeader:SetSize(partyW, partyH)
    partyRoot:ClearAllPoints()
    local faDB = QUI.db and QUI.db.profile and QUI.db.profile.frameAnchoring
    local faParty = faDB and faDB.partyFrames
    if faParty and faParty.point then
        partyRoot:SetPoint(faParty.point, UIParent, faParty.relative or faParty.point, faParty.offsetX or 0, faParty.offsetY or 0)
    else
        local offsetX = position and position.offsetX or -400
        local offsetY = position and position.offsetY or 0
        partyRoot:SetPoint("CENTER", UIParent, "CENTER", offsetX, offsetY)
    end
    partyHeader:SetMovable(true)
    partyHeader:SetClampedToScreen(true)

    partyRoot:Show()
    partyHeader:SetAttribute("showPlayer", true)
    partyHeader:SetAttribute("showSolo", true)
    partyHeader:SetAttribute("startingIndex", -4)
    partyHeader:Show()
    partyHeader:SetAttribute("startingIndex", 1)
    partyHeader:Hide()
    partyRoot:Hide()
    ConfigurePartyHeader(partyHeader)

    local selfHeader = CreateFrame("Frame", "QUI_SelfHeader", partyRoot, "SecureGroupHeaderTemplate")
    selfHeader:SetAttribute("template", "SecureUnitButtonTemplate,BackdropTemplate,PingableUnitFrameTemplate")
    selfHeader.QUI_OnChildCreated = QUI_GF.HeaderChildCreated
    ns.QUI_GroupFrameIconLayout.ConfigureHeaderInitialization(selfHeader, initConfigFunc)
    QUI_GF.headers.self = selfHeader
    selfHeader:SetAttribute("showPlayer", true)
    selfHeader:SetAttribute("showParty", false)
    selfHeader:SetAttribute("showRaid", false)
    selfHeader:SetAttribute("showSolo", true)
    selfHeader:SetAttribute("maxColumns", 1)
    selfHeader:SetAttribute("unitsPerColumn", 1)

    local partyDims = db.party and db.party.dimensions
    local selfW = partyDims and partyDims.partyWidth or 200
    local selfH = partyDims and partyDims.partyHeight or 40
    selfHeader:SetAttribute("qui-unit-width", selfW)
    selfHeader:SetAttribute("qui-unit-height", selfH)
    selfHeader:SetSize(selfW, selfH)
    selfHeader:SetMovable(true)
    selfHeader:SetClampedToScreen(true)

    partyRoot:Show()
    selfHeader:SetAttribute("startingIndex", 1)
    selfHeader:Show()
    selfHeader:Hide()
    partyRoot:Hide()
    if QUI_GF.initialized then _state.ApplyHUDLayering() end
end

local function CreateHeaders()
    _state.EnsurePartyHeaders()
    if not QUI_GF:IsScopeEnabled("raid") then return end
    local db = GetSettings()
    local raidRoot = EnsureAnchorFrame("raid")
    local faDB = QUI.db and QUI.db.profile and QUI.db.profile.frameAnchoring
    raidRoot:ClearAllPoints()
    local faRaid = faDB and faDB.raidFrames
    if faRaid and faRaid.point then
        raidRoot:SetPoint(faRaid.point, UIParent, faRaid.relative or faRaid.point, faRaid.offsetX or 0, faRaid.offsetY or 0)
    else
        local raidPos = db.raidPosition
        local raidOffX = raidPos and raidPos.offsetX or -400
        local raidOffY = raidPos and raidPos.offsetY or 0
        raidRoot:SetPoint("CENTER", UIParent, "CENTER", raidOffX, raidOffY)
    end

    _state.EnsureRaidHeaders()
end

local function InitSpotlightChildren(header, force)
    if not header then return 0 end
    if InCombatLockdown() and not _state.inInitSafeWindow then
        _pending.visibilityUpdate = true
        return 0
    end

    local s = GetSettings()
    s = s and s.raid and s.raid.spotlight
    local fw = s and s.frameWidth or 180
    local fh = s and s.frameHeight or 36

    local initialized = 0
    local i = 1
    while true do
        local child = header:GetAttribute("child" .. i)
        if not child then break end
        if force then child._quiDecorated = nil end
        if not child._quiDecorated then
            child:SetSize(fw, fh)
            QUI_GF:InitializeHeaderChild(child)
            initialized = initialized + 1
        end
        i = i + 1
    end

    if initialized > 0 then
        local GFCC = ns.QUI_GroupFrameClickCast
        if GFCC and GFCC.RegisterFrame and GFCC:IsEnabled() then
            local j = 1
            while true do
                local child = header:GetAttribute("child" .. j)
                if not child then break end
                GFCC:RegisterFrame(child)
                j = j + 1
            end
        end
    end

    return initialized
end

local _parkedSpotlight = nil

local function ApplySpotlightHeaderConfig(container, header, spot)
    local w = spot.frameWidth or 180
    local h = spot.frameHeight or 36
    _state.SetHeaderAttributeIfChanged(header, "qui-unit-width", w)
    _state.SetHeaderAttributeIfChanged(header, "qui-unit-height", h)

    container:SetSize(w, h)
    container:ClearAllPoints()

    local faDB = QUI.db and QUI.db.profile and QUI.db.profile.frameAnchoring
    local saved = faDB and faDB.spotlightFrames
    if saved and saved.point then
        container:SetPoint(saved.point, UIParent, saved.relative or saved.point,
            saved.offsetX or 0, saved.offsetY or 0)
    else
        local pos = spot.position
        container:SetPoint("CENTER", UIParent, "CENTER",
            pos and pos.offsetX or -400, pos and pos.offsetY or 200)
    end

    local initConfigFunc = ns.QUI_GroupFrameIconLayout.HEADER_INIT_CONFIG_FUNC

    header:SetAttribute("template", "SecureUnitButtonTemplate,BackdropTemplate,PingableUnitFrameTemplate")
    header.QUI_OnChildCreated = QUI_GF.HeaderChildCreated
    ns.QUI_GroupFrameIconLayout.ConfigureHeaderInitialization(header, initConfigFunc)
    header:SetAttribute("showRaid", true)
    header:SetAttribute("showParty", false)
    header:ClearAllPoints()
    header:SetPoint("TOPLEFT")

    header:SetAttribute("roleFilter", nil)
    header:SetAttribute("groupBy", nil)
    header:SetAttribute("groupingOrder", nil)
    header:SetAttribute("nameList", nil)

    local filterMode = spot.filterMode or "ROLE"
    if filterMode == "ROLE" then
        local roles = {}
        if spot.filterTank then roles[#roles + 1] = "TANK" end
        if spot.filterHealer then roles[#roles + 1] = "HEALER" end
        if #roles > 0 then
            header:SetAttribute("roleFilter", table.concat(roles, ","))
            header:SetAttribute("groupBy", "ASSIGNEDROLE")
            header:SetAttribute("groupingOrder", table.concat(roles, ","))
        end
    elseif filterMode == "NAME" then
        local nameList = spot.nameList
        if nameList and nameList ~= "" then
            header:SetAttribute("nameList", nameList)
        end
    end

    header:SetAttribute("point", nil)
    header:SetAttribute("xOffset", nil)
    header:SetAttribute("yOffset", nil)

    local spacing = spot.spacing or 2
    local grow = spot.growDirection or "DOWN"
    if grow == "DOWN" then
        header:SetAttribute("point", "TOP")
        header:SetAttribute("yOffset", -spacing)
    elseif grow == "UP" then
        header:SetAttribute("point", "BOTTOM")
        header:SetAttribute("yOffset", spacing)
    elseif grow == "RIGHT" then
        header:SetAttribute("point", "LEFT")
        header:SetAttribute("xOffset", spacing)
    elseif grow == "LEFT" then
        header:SetAttribute("point", "RIGHT")
        header:SetAttribute("xOffset", -spacing)
    end
end

local function CreateSpotlightHeader()
    if not QUI_GF:IsScopeEnabled("raid") then return end
    local db = GetSettings()
    local spot = db.raid and db.raid.spotlight
    if not spot or not spot.enabled then return end
    if InCombatLockdown() and not _state.inInitSafeWindow then return end

    local container = QUI_GF.spotlightContainer
    local header = QUI_GF.spotlightHeader

    if not container and _parkedSpotlight then
        container = _parkedSpotlight.container
        header = _parkedSpotlight.header
        _parkedSpotlight = nil
    end

    if not container then
        container = CreateFrame("Frame", "QUI_SpotlightContainer", UIParent)
        container:SetMovable(true)
        container:SetClampedToScreen(true)
        header = CreateFrame("Frame", "QUI_SpotlightRTHeader", container, "SecureGroupHeaderTemplate")
    end

    ApplySpotlightHeaderConfig(container, header, spot)

    QUI_GF.spotlightHeader = header
    QUI_GF.spotlightContainer = container

    container:Show()
    ns.QUI_GroupFrameIconLayout.PreallocateHeaderChildren(header, 40)
    if IsInRaid() then
        header:Show()
    else
        header:Hide()
        if not container._previewFrames then container:Hide() end
    end

    C_Timer.After(0, function()
        if header == QUI_GF.spotlightHeader then InitSpotlightChildren(header, true) end
    end)
end

-- Secure buttons survive a scope change. Release both click registries and
-- let the next activation decorate the same buttons with the current profile.
function _state.DeactivateHeader(header)
    if not header then return end
    header:Hide()
    local cc = ns.QUI_GroupFrameClickCast
    for i = 1, 40 do
        local child = header:GetAttribute("child" .. i)
        if child then
            RemoveFrameFromMap(QUI_GF.GetFrameUnit(child), child)
            if ClickCastFrames then ClickCastFrames[child] = nil end
            if cc then cc:UnregisterFrame(child) end
            child._quiDecorated = false
        end
    end
end

local function DestroySpotlightHeader()
    if InCombatLockdown() then return end
    local header = QUI_GF.spotlightHeader
    local container = QUI_GF.spotlightContainer
    if header then
        _state.DeactivateHeader(header)
        QUI_GF.spotlightHeader = nil
    end
    if container then
        container:Hide()
        QUI_GF.spotlightContainer = nil
    end
    if container and header then
        _parkedSpotlight = { container = container, header = header }
    end
end

function QUI_GF:RecreateSpotlightHeader()
    if InCombatLockdown() then
        _pending.spotlight = true
        _pending.refreshSettings = true
        return
    end
    DestroySpotlightHeader()
    CreateSpotlightHeader()
end

_state.GetPopulatedRaidGroups = function()
    local layout = GetLayoutSettings(true)
    local populated = {}
    for i = 1, GetNumGroupMembers() do
        local _, _, subgroup = GetRaidRosterInfo(i)
        if subgroup and _state.IsRaidSubgroupAllowed(subgroup, layout) then
            populated[subgroup] = (populated[subgroup] or 0) + 1
        end
    end
    return populated
end

local function NormalizeRaidRole(role)
    return IsSecretValue(role) and "NONE" or Order.Role(role)
end

_state.GetRaidSortNameParts = function(name)
    if type(name) ~= "string" then
        return "", ""
    end

    local dash = string.find(name, "-", 1, true)
    if dash then
        return string.lower(name:sub(1, dash - 1)), string.lower(name:sub(dash + 1))
    end

    return string.lower(name), ""
end

_state.UnitNameMatchesRoster = function(unit, rosterName)
    if not unit or not rosterName then return false end

    local unitName, unitRealm = UnitName(unit)
    if IsSecretValue(unitName) then return false end -- @secret-policy: reject-secret-ids
    if not unitName then return false end
    if IsSecretValue(unitRealm) then unitRealm = nil end

    if string.find(rosterName, "-", 1, true) then
        if unitRealm and unitRealm ~= "" then
            return rosterName == (unitName .. "-" .. unitRealm)
        end
        return rosterName == unitName
    end

    return rosterName == unitName
end

_state.GetPlayerRosterNames = function()
    local playerName, playerRealm = UnitName("player")
    if IsSecretValue(playerName) then return nil, nil end -- @secret-policy: reject-secret-ids
    if not playerName then return nil, nil end
    if IsSecretValue(playerRealm) then playerRealm = nil end
    if playerRealm and playerRealm ~= "" then
        return playerName, playerName .. "-" .. playerRealm
    end
    return playerName, playerName
end

_state.IsPlayerRosterName = function(name, playerName, playerFullName)
    return name and (name == playerName or name == playerFullName)
end

_state.GetStableRaidRosterRole = function(name, unit, rosterRole, unitMatchesRoster, now)
    local role = NormalizeRaidRole(rosterRole)

    if role == "NONE" and unitMatchesRoster then
        local unitRole = NormalizeRaidRole(UnitGroupRolesAssigned(unit))
        if unitRole ~= "NONE" then
            role = unitRole
        end
    end

    local cache = _state.raidRosterSortCache
    local cached = cache[name]
    local inSettlingWindow = now
        and _state.lastGroupRosterUpdateTime
        and (now - _state.lastGroupRosterUpdateTime) <= 2.0

    if role == "NONE" and inSettlingWindow and cached and cached.role and cached.role ~= "NONE" then
        role = cached.role
    end

    if cached then
        cached.role = role
    else
        cache[name] = { role = role }
    end

    return role
end

GetRaidDisplaySections = function()
    if not IsInRaid() then
        wipe(_state.raidRosterSortCache)
        return {}
    end

    local db = GetSettings()
    local layout = GetLayoutSettings(true)
    if not db or not layout then
        return {}
    end

    local raidSelfFirst = GetRaidSelfFirst(db)
    local hiddenSet = _state.GetHiddenPlayerSet(db)
    local plan = Order.Resolve(layout, true, true)
    local playerSectionKey
    local sectionsByKey = {}
    local sections = {}
    local seenRosterNames = {}
    local playerName, playerFullName = _state.GetPlayerRosterNames()
    local now = GetTime()

    for i = 1, GetNumGroupMembers() do
        local unit = "raid" .. i
        local name, _, subgroup, _, _, rosterClassFile, _, _, _, _, _, rosterRole = GetRaidRosterInfo(i)
        if not IsSecretValue(name) and name and _state.IsRaidSubgroupAllowed(subgroup, layout)
            and not Helpers.NameListContains(hiddenSet, name) then
            seenRosterNames[name] = true

            local unitMatchesRoster = _state.UnitNameMatchesRoster(unit, name)
            local classFile = rosterClassFile
            -- @secret-policy: collapse-only — UNKNOWN section fallback
            if IsSecretValue(classFile) then classFile = nil end
            if not classFile and unitMatchesRoster then
                local _, unitClassFile = UnitClass(unit)
                if IsSecretValue(unitClassFile) then unitClassFile = nil end
                classFile = unitClassFile
            end
            classFile = Order.Class(classFile)

            local role = _state.GetStableRaidRosterRole(name, unit, rosterRole, unitMatchesRoster, now)
            local sortName, sortRealm = _state.GetRaidSortNameParts(name)
            local sectionKey, sectionOrder = Order.Section(plan, role, classFile, subgroup)

            local section = sectionsByKey[sectionKey]
            if not section then
                section = {
                    key = sectionKey,
                    order = sectionOrder,
                    members = {},
                }
                sectionsByKey[sectionKey] = section
                table_insert(sections, section)
            end

            local isPlayer = _state.IsPlayerRosterName(name, playerName, playerFullName)
                or (unitMatchesRoster and _state.IsPlayerUnit(unit))
            table_insert(section.members, {
                name = name,
                index = i,
                subgroup = subgroup or 0,
                classFile = classFile,
                role = role,
                damageType = _state.DamageType(plan, role, classFile, unitMatchesRoster and unit),
                isPlayer = isPlayer,
                sortName = sortName,
                sortRealm = sortRealm,
            })

            if isPlayer then
                playerSectionKey = sectionKey
            end
        end
    end

    for name in pairs(_state.raidRosterSortCache) do
        if not seenRosterNames[name] then
            _state.raidRosterSortCache[name] = nil
        end
    end

    for _, section in ipairs(sections) do
        table_sort(section.members, function(a, b)
            return Order.Less(plan, a, b, raidSelfFirst)
        end)

        local names = {}
        for _, member in ipairs(section.members) do
            table_insert(names, member.name)
        end

        section.memberCount = #section.members
        section.nameList = table_concat(names, ",")
    end

    table_sort(sections, function(a, b)
        if raidSelfFirst and playerSectionKey then
            if a.key == playerSectionKey and b.key ~= playerSectionKey then
                return true
            end
            if b.key == playerSectionKey and a.key ~= playerSectionKey then
                return false
            end
        end

        if a.order ~= b.order then
            return a.order < b.order
        end

        return tostring(a.key) < tostring(b.key)
    end)

    return sections
end

GetRaidSectionUnitsPerColumn = function(layout)
    if not layout then return 5 end
    if (layout.groupBy or "GROUP") == "NONE" then
        return math_max(layout.unitsPerFlat or 5, 1)
    end
    return 5
end

CalculateRaidSectionHeaderSize = function(sectionCount, mode, layout)
    if not sectionCount or sectionCount <= 0 then
        return 1, 1
    end

    local frameW, frameH = GetFrameDimensions(mode)
    local spacing = layout and layout.spacing or 2
    local grow = GetLayoutGrowDirection(layout, "DOWN")
    local unitsPerColumn = math_max(1, math_min(sectionCount, GetRaidSectionUnitsPerColumn(layout)))
    local columnCount = math_max(1, math.ceil(sectionCount / unitsPerColumn))
    local leadingCount = math_min(sectionCount, unitsPerColumn)
    local horizontal = (grow == "LEFT" or grow == "RIGHT")

    if horizontal then
        return leadingCount * frameW + (leadingCount - 1) * spacing,
            columnCount * frameH + (columnCount - 1) * spacing
    end

    return columnCount * frameW + (columnCount - 1) * spacing,
        leadingCount * frameH + (leadingCount - 1) * spacing
end

local ApplyChildFrameLayout

local function UpdateHeaderSizes()
    if InCombatLockdown() and not _state.inInitSafeWindow then return end
    local db = GetSettings()
    if not db then return end

    local partyHdr = QUI_GF.headers.party
    if partyHdr then
        local count = math_max(GetVisiblePartyUnitCount(), 1)
        local w, h = CalculateHeaderSize(db, count)
        partyHdr:SetSize(w, h)
    end

    if QUI_GF:IsScopeEnabled("raid") and UseRaidSectionHeaders(db) and IsInRaid() then
        local mode = GetGroupMode()
        local raidVdb = db.raid or db
        local layout = raidVdb and raidVdb.layout
        local sections = _state.UseRaidNameListSections(db, layout) and GetRaidDisplaySections() or nil
        local populated = sections and nil or _state.GetPopulatedRaidGroups()

        for g, header in ipairs(QUI_GF.raidGroupHeaders) do
            if sections then
                local section = sections[g]
                if section then
                    local hdrW, hdrH = CalculateRaidSectionHeaderSize(section.memberCount, mode, layout)
                    header:SetSize(hdrW, hdrH)
                else
                    header:SetSize(1, 1)
                end
            elseif g <= 8 and _state.IsRaidSubgroupAllowed(g, layout) then
                local hdrW, hdrH = CalculateRaidSectionHeaderSize(math_max(populated[g] or 0, 1), mode, layout)
                header:SetSize(hdrW, hdrH)
            else
                header:SetSize(1, 1)
            end
        end

        if QUI_GF.headers.raid then QUI_GF.headers.raid:SetSize(1, 1) end
    else
        local raidHdr = QUI_GF.headers.raid
        if raidHdr then
            local count = IsInRaid() and GetNumGroupMembers() or 25
            count = math_max(count, 5)
            local w, h = CalculateHeaderSize(db, count)
            raidHdr:SetSize(w, h)
        end
    end

    local selfHdr = QUI_GF.headers.self
    if selfHdr then
        local partyDims = db.party and db.party.dimensions
        local sw = partyDims and partyDims.partyWidth or 200
        local sh = partyDims and partyDims.partyHeight or 40
        _state.SetHeaderAttributeIfChanged(selfHdr, "qui-unit-width", sw)
        _state.SetHeaderAttributeIfChanged(selfHdr, "qui-unit-height", sh)
        selfHdr:SetSize(sw, sh)
        local child = selfHdr:GetAttribute("child1")
        if child then child:SetSize(sw, sh) end
        if not (_G.QUI_HasFrameAnchor and _G.QUI_HasFrameAnchor("partyFrames")) then
            selfHdr:ClearAllPoints()
            if partyHdr then
                selfHdr:SetPoint("BOTTOMLEFT", partyHdr, "TOPLEFT", 0, 4)
            end
        end
    end

    UpdateAnchorFrames()
end

local function ShowRaidGroupHeaders()
    if QUI_GF.headers.raid then QUI_GF.headers.raid:Hide() end

    local db = GetSettings()
    local layout = GetLayoutSettings(true)
    local useNameListSections = _state.UseRaidNameListSections(db, layout)
    local sections = ConfigureRaidGroupHeaders()

    for g, header in ipairs(QUI_GF.raidGroupHeaders) do
        if useNameListSections then
            if sections and sections[g] then
                header:Show()
            else
                header:Hide()
            end
        elseif g <= 8 and _state.IsRaidSubgroupAllowed(g, layout) then
            header:Show()
        else
            header:Hide()
        end
    end

    PositionRaidGroupHeaders()
end

local function HideRaidGroupHeaders()
    for _, header in ipairs(QUI_GF.raidGroupHeaders) do
        if header then header:Hide() end
    end
end

-- Spec changes affect only member order. Rebuild existing include lists or
-- reapply the extra priorities without scheduling a full roster refresh.
function _state.RefreshMemberOrder()
    local raid = IsInRaid()
    if not _state.MemberOrderActive(raid) then return end
    if InCombatLockdown() then
        _pending.visibilityUpdate = true
        return
    end
    local db = GetSettings()
    if raid and _state.UseRaidNameListSections(db) then
        -- A newly resolved name can add or remove a whole section. Keep
        -- visibility in sync so an empty header cannot become unfiltered.
        ShowRaidGroupHeaders()
        UpdateAnchorFrames()
    elseif not raid and QUI_GF.headers.party and _state.GetHiddenPlayerSet(db) then
        ConfigurePartyHeader(QUI_GF.headers.party)
    else
        _state.ApplyMemberOrder()
    end
    -- Each target button keeps its partyNtarget unit when header children
    -- swap. Their unit attribute hooks have now updated the member map.
    if not raid and ns.QUI_GroupFramePartyTargets then
        ns.QUI_GroupFramePartyTargets:Reanchor(QUI_GF)
    end
    -- Child hooks update the unit and strips. A standalone permutation has
    -- no deferred roster pass to redraw the other aura elements.
    local auras = ns.QUI_GroupFrameAuras
    if auras and auras.RefreshFrame then
        for _, frames in pairs(QUI_GF.unitFrameMap) do
            for _, frame in ipairs(frames) do
                if frame._quiRosterAuraDirty and frame:IsVisible() then
                    auras:RefreshFrame(frame)
                    frame._quiRosterAuraDirty = nil
                end
            end
        end
    end
end

_state.EnsureCombatVisibleRoots = function()
    local layoutMode = ns.QUI_LayoutMode
    local hidden = layoutMode and layoutMode._gameplayHidden
    local partyRoot = QUI_GF.anchorFrames and QUI_GF.anchorFrames.party
    if partyRoot and not (hidden and hidden.partyFrames) then
        partyRoot:SetAlpha(1)
    end

    local raidRoot = QUI_GF.anchorFrames and QUI_GF.anchorFrames.raid
    if raidRoot and not (hidden and hidden.raidFrames) then
        raidRoot:SetAlpha(1)
    end

    if QUI_GF.spotlightContainer and not (hidden and hidden.spotlightFrames) then
        QUI_GF.spotlightContainer:SetAlpha(1)
    end
end

_state.RefreshHeaderRoster = function(header)
    if not header or not header:IsShown() then return end
    -- Unchanged layout attributes do not trigger a secure membership update.
    -- Toggle a dedicated attribute so FrameXML re-reads units after world entry.
    header:SetAttribute("qui-roster-refresh", not header:GetAttribute("qui-roster-refresh"))
end

local function UpdateHeaderVisibility(skipDeferredRefresh)
    if InCombatLockdown() and not _state.inInitSafeWindow then
        _state.EnsureCombatVisibleRoots()
        _pending.visibilityUpdate = true
        return
    end

    local db = GetSettings()
    local party = QUI_GF:IsScopeEnabled("party")
    local raid = QUI_GF:IsScopeEnabled("raid")
    local inRaid = IsInRaid()
    local selfHeader = QUI_GF.headers.self
    local partyHeader = QUI_GF.headers.party
    local raidHeader = QUI_GF.headers.raid

    if not party or inRaid then
        if partyHeader then partyHeader:Hide() end
        if selfHeader then selfHeader:Hide() end
    end
    if not raid or not inRaid then
        if raidHeader then raidHeader:Hide() end
        HideRaidGroupHeaders()
        if QUI_GF.spotlightHeader then QUI_GF.spotlightHeader:Hide() end
        -- Layout Mode borrows the live container for its preview shells.
        if QUI_GF.spotlightContainer and (not raid or not QUI_GF.spotlightContainer._previewFrames) then
            QUI_GF.spotlightContainer:Hide()
        end
    end

    -- Native pet headers handle roster changes, including in combat.
    if ns.QUI_GroupFramePets and not skipDeferredRefresh then
        local raidFilter = _state.GetRaidGroupFilterString(GetLayoutSettings(true))
        ns.QUI_GroupFramePets:Configure(QUI_GF, GetPartySelfFirst(db), raidFilter)
    end

    if QUI_GF.testMode then
        UpdateAnchorFrames()
        return
    end

    if raid then _state.EnsureRaidHeaders() end
    if raid and inRaid then
        if UseRaidSectionHeaders(db) then
            ShowRaidGroupHeaders()
        else
            raidHeader = QUI_GF.headers.raid
            ConfigureRaidHeader(raidHeader)
            raidHeader:Show()
            HideRaidGroupHeaders()
        end
    elseif party and not inRaid then
        local partySelfFirst = GetPartySelfFirst(db)
        local layout = GetLayoutSettings(false)
        if partyHeader then
            ConfigurePartyHeader(partyHeader)
            if IsInGroup() or (layout and layout.showSolo and not partySelfFirst) then
                partyHeader:Show()
            else
                partyHeader:Hide()
            end
        end
        if selfHeader then
            _state.SetHeaderAttributeIfChanged(selfHeader, "showSolo", partySelfFirst and true or false)
            if partySelfFirst then selfHeader:Show() else selfHeader:Hide() end
        end
    end

    if raid and inRaid and QUI_GF.spotlightContainer then
        QUI_GF.spotlightContainer:Show()
        if QUI_GF.spotlightHeader then QUI_GF.spotlightHeader:Show() end
        local refreshReason = skipDeferredRefresh and "roster" or nil
        C_Timer.After(0.2, function()
            if InitSpotlightChildren(QUI_GF.spotlightHeader) > 0 then
                RebuildUnitFrameMap()
                QUI_GF:RefreshAllFrames(refreshReason)
            end
        end)
    end

    local needsReveal = not _state.initialLayoutDone
    if needsReveal then
        for _, root in pairs(QUI_GF.anchorFrames) do
            root:SetAlpha(0)
        end
    end

    UpdateHeaderSizes()

    -- Hand off the native fallback with the layout, even when regen runs
    -- before the delayed roster callback or the last preview just closed.
    if party ~= raid and QUI_GF.initialized and ns.QUI_GroupFrameBlizzard then
        ns.QUI_GroupFrameBlizzard:HideBlizzardFrames(true)
    end

    if _pending.headerRosterRefresh then
        _pending.headerRosterRefresh = false
        for _, header in pairs(QUI_GF.headers) do
            _state.RefreshHeaderRoster(header)
        end
        for _, header in ipairs(QUI_GF.raidGroupHeaders) do
            _state.RefreshHeaderRoster(header)
        end
        _state.RefreshHeaderRoster(QUI_GF.spotlightHeader)
    end

    _state.ApplyMemberOrder()
    _state.PruneDamageRoster()

    if skipDeferredRefresh then return end

    C_Timer.After(0, function()
        if not QUI_GF.initialized then return end
        ApplyChildFrameLayout()
        RebuildUnitFrameMap()
        if ns.QUI_GroupFramePartyTargets then ns.QUI_GroupFramePartyTargets:Reanchor(QUI_GF) end
        QUI_GF:RefreshAllFrames()
        UpdateAnchorFrames()

        if needsReveal then
            _state.initialLayoutDone = true
            for _, root in pairs(QUI_GF.anchorFrames) do
                root:SetAlpha(1)
            end
        end
    end)
end

ApplyChildFrameLayout = function()
    local inCombat = InCombatLockdown()
    local partyW, partyH = GetFrameDimensions("party")
    local raidMode = GetGroupMode()
    local raidW, raidH = GetFrameDimensions(raidMode ~= "party" and raidMode or "small")

    local function LayoutChildren(header)
        if not header then return end
        local i = 1
        while true do
            local child = header:GetAttribute("child" .. i)
            if not child then break end
            if not child._quiDecorated and (not inCombat or _state.inInitSafeWindow) then
                QUI_GF:InitializeHeaderChild(child)
            end
            local isRaidChild = child._isRaid and true or false
            if not inCombat then
                local cw, ch = isRaidChild and raidW or partyW, isRaidChild and raidH or partyH
                child:SetSize(cw, ch)
            end
            if child.healthBar and child.powerBar then
                local general = GetGeneralSettings(isRaidChild)
                local borderPx = general and general.borderSize or 1
                local borderSize = borderPx > 0 and (QUICore.Pixels and QUICore:Pixels(borderPx, child) or borderPx) or 0
                local powerSettings = GetPowerSettings(isRaidChild)
                local showPowerSetting = (powerSettings ~= nil) and (powerSettings.showPowerBar ~= false)
                local rawPowerHeight = (powerSettings and powerSettings.powerBarHeight) or 4
                local powerHeight = (QUICore.PixelRound and QUICore:PixelRound(rawPowerHeight, child)) or rawPowerHeight

                local showForUnit
                local unit = QUI_GF.GetFrameUnit(child)
                if unit then
                    showForUnit = ShouldShowPowerForUnit(unit, isRaidChild, child) and true or false
                else
                    showForUnit = showPowerSetting
                end
                ResizeHealthForPower(child, showForUnit)
                child._cachedPowerShown = nil
                ApplyStatusBarTexture(child.healthBar)

                local vertFill = (GetHealthFillDirection(isRaidChild) == "VERTICAL")
                child.healthBar:SetOrientation(vertFill and "VERTICAL" or "HORIZONTAL")
                child._isVerticalFill = vertFill

                if child.powerBar then
                    child.powerBar:ClearAllPoints()
                    child.powerBar:SetPoint("BOTTOMLEFT", child, "BOTTOMLEFT", borderSize, borderSize)
                    child.powerBar:SetPoint("BOTTOMRIGHT", child, "BOTTOMRIGHT", -borderSize, borderSize)
                    child.powerBar:SetHeight(powerHeight)
                    ApplyStatusBarTexture(child.powerBar)
                end
                if child.healPredictionBar then ApplyStatusBarTexture(child.healPredictionBar) end
            end
            i = i + 1
        end
    end

    if QUI_GF:IsScopeEnabled("party") then
        LayoutChildren(QUI_GF.headers.party)
        LayoutChildren(QUI_GF.headers.self)
    end
    if QUI_GF:IsScopeEnabled("raid") then
        LayoutChildren(QUI_GF.headers.raid)
        for _, header in ipairs(QUI_GF.raidGroupHeaders) do LayoutChildren(header) end
    end
end

local function UpdateFrameScaling(forceUpdate)
    local mode = GetGroupMode()
    if not forceUpdate and mode == _state.lastMode then return end

    if InCombatLockdown() and not _state.inInitSafeWindow then
        _pending.resize = true
        _pending.resizeForce = _pending.resizeForce or (forceUpdate and true or false)
        return
    end

    _state.lastMode = mode

    local partyW, partyH = GetFrameDimensions("party")
    local raidW, raidH = GetFrameDimensions(mode ~= "party" and mode or "small")

    local partyHeader = QUI_GF.headers.party
    if partyHeader then
        _state.SetHeaderAttributeIfChanged(partyHeader, "qui-unit-width", partyW)
        _state.SetHeaderAttributeIfChanged(partyHeader, "qui-unit-height", partyH)
    end
    local selfHeader = QUI_GF.headers.self
    if selfHeader then
        _state.SetHeaderAttributeIfChanged(selfHeader, "qui-unit-width", partyW)
        _state.SetHeaderAttributeIfChanged(selfHeader, "qui-unit-height", partyH)
    end
    local raidHeader = QUI_GF.headers.raid
    if raidHeader then
        _state.SetHeaderAttributeIfChanged(raidHeader, "qui-unit-width", raidW)
        _state.SetHeaderAttributeIfChanged(raidHeader, "qui-unit-height", raidH)
    end
    for _, header in ipairs(QUI_GF.raidGroupHeaders) do
        if header then
            _state.SetHeaderAttributeIfChanged(header, "qui-unit-width", raidW)
            _state.SetHeaderAttributeIfChanged(header, "qui-unit-height", raidH)
        end
    end

    ApplyChildFrameLayout()
    UpdateHeaderSizes()
end

local RANGE_SPELLS = {
    spec = {
        [250] = nil, [251] = nil, [252] = nil,
        [577] = nil, [581] = nil,
        [102] = 8936, [103] = 8936, [104] = 8936,
        [105] = 774,
        [1467] = 360995, [1468] = 360995, [1473] = 360995,
        [253] = nil, [254] = nil, [255] = nil,
        [62] = 1459, [63] = 1459, [64] = 1459,
        [268] = 116670, [269] = 116670, [270] = 116670,
        [65] = 19750, [66] = 19750, [70] = 19750,
        [256] = 17, [257] = 2061, [258] = 17,
        [259] = 57934, [260] = 57934, [261] = 57934,
        [262] = 8004, [263] = 8004, [264] = 8004,
        [265] = 5697, [266] = 5697, [267] = 5697,
        [71] = nil, [72] = nil, [73] = nil,
    },
    specHostile = {
        [250] = 47541, [251] = 47541, [252] = 47541,
        [577] = 185123, [581] = 185123,
        [102] = 8921, [103] = 8921, [104] = 8921, [105] = 8921,
        [1467] = 361469, [1468] = 361469, [1473] = 361469,
        [253] = 193455, [254] = 19434, [255] = 259491,
        [62] = 30451, [63] = 133, [64] = 116,
        [268] = 115546, [269] = 115546, [270] = 115546,
        [65] = 62124, [66] = 62124, [70] = 62124,
        [256] = 585, [257] = 585, [258] = 585,
        [259] = 36554, [260] = 185763, [261] = 36554,
        [262] = 188196, [263] = 188196, [264] = 188196,
        [265] = 686, [266] = 686, [267] = 29722,
        [71] = 355, [72] = 355, [73] = 355,
    },
    class = {
        PRIEST      = { 2061, 17 },
        PALADIN     = { 19750 },
        DRUID       = { 8936, 774 },
        SHAMAN      = { 8004 },
        MONK        = { 116670 },
        EVOKER      = { 360995, 361469 },
        MAGE        = { 1459 },
        WARLOCK     = { 5697 },
        ROGUE       = { 57934 },
        DEATHKNIGHT = {},
        WARRIOR     = {},
        DEMONHUNTER = {},
        HUNTER      = {},
    },
    classHostile = {
        DEATHKNIGHT = 47541, DEMONHUNTER = 185123, DRUID = 8921,
        EVOKER = 361469, HUNTER = 75, MAGE = 116, MONK = 115546,
        PALADIN = 62124, PRIEST = 585, ROGUE = 36554,
        SHAMAN = 188196, WARLOCK = 686, WARRIOR = 355,
    },
    res = {
        PRIEST = 2006, PALADIN = 7328, DRUID = 50769,
        SHAMAN = 2008, MONK = 115178, EVOKER = 361227, DEATHKNIGHT = 61999,
    },
}

local _range = {
    playerClass = nil,
    spell = nil,
    hostileSpell = nil,
    resSpell = nil,
    cache = {},
    cacheTime = {},
    -- Unit tokens that are the player, resolved at roster-rebuild time so the
    -- in-combat range tick never depends on a possibly-secret UnitIsUnit.
    selfUnits = {},
}

local function ResolveRangeSpells()
    local GetSpecialization = (C_SpecializationInfo and C_SpecializationInfo.GetSpecialization) or GetSpecialization
    local GetSpecializationInfo = (C_SpecializationInfo and C_SpecializationInfo.GetSpecializationInfo) or GetSpecializationInfo
    if not _range.playerClass then
        _range.playerClass = select(2, UnitClass("player"))
    end

    wipe(_range.cache)

    _range.spell = nil
    local specIndex = GetSpecialization and GetSpecialization()
    local specID = specIndex and GetSpecializationInfo and GetSpecializationInfo(specIndex)
    if specID and RANGE_SPELLS.spec[specID] then
        local spellID = RANGE_SPELLS.spec[specID]
        if spellID and IsPlayerSpell(spellID) then
            _range.spell = spellID
        end
    end

    if not _range.spell then
        local candidates = RANGE_SPELLS.class[_range.playerClass]
        if candidates then
            for _, spellID in ipairs(candidates) do
                if IsPlayerSpell(spellID) then
                    _range.spell = spellID
                    break
                end
            end
        end
    end

    _range.hostileSpell = nil
    if specID and RANGE_SPELLS.specHostile[specID] then
        local hid = RANGE_SPELLS.specHostile[specID]
        if hid and IsPlayerSpell(hid) then
            _range.hostileSpell = hid
        end
    end
    if not _range.hostileSpell then
        local hid = RANGE_SPELLS.classHostile[_range.playerClass]
        if hid and IsPlayerSpell(hid) then
            _range.hostileSpell = hid
        end
    end

    _range.resSpell = nil
    if _range.playerClass == "DRUID" then
        if IsPlayerSpell(20484) then
            _range.resSpell = 20484
        elseif IsPlayerSpell(50769) then
            _range.resSpell = 50769
        end
    else
        local rezID = RANGE_SPELLS.res[_range.playerClass]
        if rezID and IsPlayerSpell(rezID) then
            _range.resSpell = rezID
        end
    end
end

function _state.RefreshTrackedSlotAssist(unit, frames)
    local GFA = ns.QUI_GroupFrameAuras
    if not (GFA and GFA.TrackedAssistStale and GFA.UpdateStripContainers) then return end
    for i = 1, #frames do
        local frame = frames[i]
        if GFA.TrackedAssistStale(frame) then
            GFA.UpdateStripContainers(frame)
        end
    end
end

function _state.SweepTrackedSlotAssist()
    if not _state.cachedModuleEnabled then return end
    local map = QUI_GF.unitFrameMap
    if not map then return end
    for unit, frames in pairs(map) do
        _state.RefreshTrackedSlotAssist(unit, frames)
    end
end

local function CheckUnitRange(unit)
    if _range.selfUnits[unit] then return true end
    local isSelf = UnitIsUnit(unit, "player")
    if IsSecretValue(isSelf) then isSelf = nil end -- @secret-policy: reject-secret-value
    if isSelf then return true end
    if not UnitExists(unit) then return true end

    if UnitPhaseReason then
        -- @secret-policy: collapse-only — restricted phase treated as unphased so the range tick proceeds
        local phaseReason = UnitPhaseReason(unit)
        if IsSecretValue(phaseReason) then phaseReason = nil end
        if phaseReason ~= nil then
            return false
        end
    end

    local connected = UnitIsConnected(unit)
    if IsSecretValue(connected) then connected = true end
    if not connected then
        if not IsNPCPartyMember(unit) then return true end
    end

    local isDead = UnitIsDeadOrGhost(unit)
    if IsSecretValue(isDead) then isDead = false end

    local friendlyReturnedNil = false

    if UnitCanAttack("player", unit) then
        if _range.hostileSpell then
            local inRangeH = C_Spell.IsSpellInRange(_range.hostileSpell, unit)
            if IsSecretValue(inRangeH) or inRangeH ~= nil then
                return inRangeH
            end
        end
        return true
    end

    if _range.spell and not isDead then
        local result = C_Spell.IsSpellInRange(_range.spell, unit)
        if IsSecretValue(result) then return result end
        if result == true then
            return true
        elseif result == false then
            if not InCombatLockdown() and CheckInteractDistance(unit, 4) then
                return true
            end
            return false
        else
            friendlyReturnedNil = true
        end
    end

    if isDead and _range.resSpell then
        local result = C_Spell.IsSpellInRange(_range.resSpell, unit)
        if IsSecretValue(result) or result ~= nil then return result end
    end

    if not InCombatLockdown() then
        return CheckInteractDistance(unit, 4) and true or false
    end

    if UnitInRange then
        local inRange = UnitInRange(unit)
        if issecretvalue and issecretvalue(inRange) then
            return inRange
        end
        if inRange ~= nil then return inRange end
    end

    if _range.spell and friendlyReturnedNil and connected and not isDead then
        return false
    end

    return true
end

QUI_GF.CheckUnitRange = CheckUnitRange

-- A step promotes at the exact threshold, including 100% for full-health only.
-- Cache the curves per context. The results only travel to native alpha sinks.
function _state.GetFadeCurves(isRaid, health)
    local key = isRaid and "raidFade" or "partyFade"
    local curves = _state[key]
    if curves then return curves end
    if not (C_CurveUtil and Enum and Enum.LuaCurveType) then return end
    if Enum.SecretCapability then
        if not C_CurveUtil.CreateColorCurve or not CreateColor then return end
    elseif not C_CurveUtil.CreateCurve then
        return
    end
    local threshold, alpha = Chrome.HealthFadeValues(health)
    local function Step(low, high)
        local curve
        if Enum.SecretCapability then
            curve = C_CurveUtil.CreateColorCurve()
            low, high = CreateColor(1, 1, 1, low), CreateColor(1, 1, 1, high)
        else
            curve = C_CurveUtil.CreateCurve()
        end
        curve:SetType(Enum.LuaCurveType.Step)
        curve:AddPoint(0, low)
        curve:AddPoint(threshold / 100, high)
        return curve
    end
    curves = { frame = Step(1, alpha) }
    if health.revealDispellable ~= false and alpha < 1 then
        curves.reveal = Step(0, 1)
    end
    _state[key] = curves
    return curves
end

local function ApplyRangeAlpha(frame, inRange, outAlpha, alpha)
    if frame.SetAlphaFromBoolean then
        frame:SetAlphaFromBoolean(inRange, alpha, outAlpha)
    elseif not IsSecretValue(inRange) and not inRange then
        frame:SetAlpha(outAlpha)
    else
        frame:SetAlpha(alpha)
    end
end

-- Never derive presence from the feeder, whose slots are inaccessible under
-- aura restrictions. Only cache the public answer, for the current binding.
local function RefreshDispel(state, unit)
    state.dispellable = nil
    if not (state.fade and state.fade.reveal) then return end
    if C_Secrets and C_Secrets.ShouldAurasBeSecret and C_Secrets.ShouldAurasBeSecret() then return end
    if C_Secrets and C_Secrets.ShouldUnitAuraIndexBeSecret
        and C_Secrets.ShouldUnitAuraIndexBeSecret(unit, 1, "HARMFUL|RAID") then return end
    if not (C_UnitAuras and C_UnitAuras.GetAuraDataByIndex) then return end
    local ok, aura = ns.SafeCall("secret-probe", C_UnitAuras.GetAuraDataByIndex, unit, 1, "HARMFUL|RAID")
    if not ok or IsSecretValue(aura) then return end
    state.dispellable = aura ~= nil
end

function _state.ApplyFrameAlpha(frame, state, unit)
    local reveal = frame._quiHealthReveal
    if state.lifeAlpha then
        frame:SetAlpha(state.lifeAlpha)
        if reveal then reveal:SetAlpha(0) end
        return
    end
    local alpha, revealAlpha = 1, 0
    local fade = state.fade
    if fade and not state.dispellable then
        -- Leave the unit visible if a native warning is needed but not yet bound.
        local native = fade.reveal and state.dispellable == nil
        if not native or reveal then
            alpha = Helpers.GetHealthCurveAlpha(unit, fade.frame)
            if native then revealAlpha = Helpers.GetHealthCurveAlpha(unit, fade.reveal) end
        end
    end
    if state.rangeAlpha then
        ApplyRangeAlpha(frame, state.inRange, state.rangeAlpha, alpha)
        if reveal then ApplyRangeAlpha(reveal, state.inRange, 0, revealAlpha) end
    else
        frame:SetAlpha(alpha)
        if reveal then reveal:SetAlpha(revealAlpha) end
    end
end

function _state.UpdateFrameAlpha(frame, unit, health, connected, dead)
    local state = GetFrameState(frame)
    local lifeAlpha = not connected and 0.5 or dead and 0.65 or nil
    local fade
    if health and health.fadeHealthy == true and _state.cachedModuleEnabled
        and not QUI_GF.pendingDisable and QUI_GF:IsScopeEnabled(frame._isRaid and "raid" or "party") then
        fade = _state.GetFadeCurves(frame._isRaid, health)
    end
    local changed = state.alphaUnit ~= unit or state.fade ~= fade or state.lifeAlpha ~= lifeAlpha
    if changed then
        state.alphaUnit, state.fade, state.lifeAlpha = unit, fade, lifeAlpha
        local range = GetRangeSettings(frame._isRaid)
        state.rangeAlpha = range and range.enabled ~= false and (range.outOfRangeAlpha or 0.4) or nil
        if state.rangeAlpha and not lifeAlpha then
            _range.cache[unit], _range.cacheTime[unit] = nil, nil
            state.inRange = CheckUnitRange(unit)
        end
        if not lifeAlpha then RefreshDispel(state, unit) end
    end
    if changed or (fade and not lifeAlpha) then
        _state.ApplyFrameAlpha(frame, state, unit)
    end
end

function QUI_GF.UpdateFadeDispel(frames)
    if not (_state.partyFade or _state.raidFade) then return end
    for i = 1, #frames do
        local frame = frames[i]
        local state = frameState[frame]
        if state and state.fade and state.fade.reveal and not state.lifeAlpha and state.alphaUnit then
            local prior = state.dispellable
            RefreshDispel(state, state.alphaUnit)
            if prior ~= state.dispellable then
                _state.ApplyFrameAlpha(frame, state, state.alphaUnit)
            end
        end
    end
end

function _state.RefreshFadeDispels()
    if not _state.cachedModuleEnabled or not (_state.partyFade or _state.raidFade) then return end
    for _, frames in pairs(QUI_GF.unitFrameMap) do
        QUI_GF.UpdateFadeDispel(frames)
    end
end

function _state.ResetAlpha(frame, keepBinding)
    local state = frameState[frame]
    if not state then return end
    state.fade, state.dispellable, state.alphaUnit = nil, nil, nil
    state.rangeAlpha, state.inRange, state.lifeAlpha = nil, nil, nil
    frame:SetAlpha(1)
    if frame._quiHealthReveal then
        frame._quiHealthReveal:SetAlpha(0)
        if not keepBinding then frame._quiHealthReveal:SetEnabled(false) end
    end
end

local function DoRangeCheck()
    local partyRange = GetRangeSettings(false)
    local raidRange = GetRangeSettings(true)
    if (not partyRange or partyRange.enabled == false) and (not raidRange or raidRange.enabled == false) then return end

    local now = GetTime()
    for unit, list in pairs(QUI_GF.unitFrameMap) do
        local lastEventTime = _range.cacheTime[unit]
        if not (lastEventTime and (now - lastEventTime) < 0.4) then
            local inRange = CheckUnitRange(unit)
            local cached = _range.cache[unit]
            local isSecret = issecretvalue and (issecretvalue(inRange) or issecretvalue(cached))
            local rangeChanged = isSecret or cached ~= inRange
            if rangeChanged then
                _range.cache[unit] = inRange
            end
            local GFA = ns.QUI_GroupFrameAuras
            for i = 1, #list do
                local frame = list[i]
                if frame and frame:IsShown() then
                    if rangeChanged and GFA and GFA.ApplyRangeGate then
                        GFA.ApplyRangeGate(frame, inRange)
                    end
                    local rangeSettings = GetRangeSettings(frame._isRaid)
                    if rangeSettings and rangeSettings.enabled ~= false then
                        local outAlpha = rangeSettings.outOfRangeAlpha or 0.4
                        local state = GetFrameState(frame)
                        if rangeChanged or state.rangeAlpha == nil then
                            state.rangeAlpha = outAlpha
                            state.inRange = inRange
                            if not state.lifeAlpha then _state.ApplyFrameAlpha(frame, state, unit) end
                        end
                    end
                end
            end
        end
    end
end

local function StartRangeCheck()
    if _state.rangeCheckTicker then return end
    local partyRange = GetRangeSettings(false)
    local raidRange = GetRangeSettings(true)
    if (not partyRange or partyRange.enabled == false) and (not raidRange or raidRange.enabled == false) then return end

    if not _range.spell and not _range.resSpell and not _range.hostileSpell then
        ResolveRangeSpells()
    end

    local interval = GetGroupSize() > 25 and 1.0 or 0.75
    _state.rangeCheckTicker = C_Timer.NewTicker(interval, DoRangeCheck)
end

local function GRU_DeferredWork()
    _state.gruDeferredPending = false
    if not QUI_GF.initialized then return end
    RebuildUnitFrameMap()
    local playerGUID = UnitGUID("player")
    if IsSecretValue(playerGUID) then playerGUID = nil end
    wipe(_range.selfUnits)
    for unit, list in pairs(QUI_GF.unitFrameMap) do
        local guid = UnitGUID(unit)
        if IsSecretValue(guid) then guid = nil end
        if guid and playerGUID then
            if guid == playerGUID then
                _range.selfUnits[unit] = true
            end
        else
            -- @secret-policy: collapse-only — secret identity just skips the fast path
            local isSelf = UnitIsUnit(unit, "player")
            if IsSecretValue(isSelf) then isSelf = nil end
            if isSelf then
                _range.selfUnits[unit] = true
            end
        end
        for i = 1, #list do
            _state.unitGuidCache[list[i]] = guid
        end
    end
    wipe(_range.cache)
    wipe(_range.cacheTime)
    wipe(_state.cachedMarkers)
    if _state.InvalidateRosterCaches then
        _state.InvalidateRosterCaches()
    end
    if _state.ClearFrameCaches then
        for _, list in pairs(QUI_GF.unitFrameMap) do
            for i = 1, #list do
                _state.ClearFrameCaches(list[i])
            end
        end
    end
    if _state.SyncPowerEventRegistrations then
        _state.SyncPowerEventRegistrations()
    end
    _state.ResetUnitThrottles()
    local GFA = ns.QUI_GroupFrameAuras
    if GFA and GFA.PruneAuraCache then GFA.PruneAuraCache() end
    UpdateHeaderSizes()
    QUI_GF:RefreshAllFrames("roster")
    StartRangeCheck()
    local PartyTargets = ns.QUI_GroupFramePartyTargets
    if PartyTargets then PartyTargets:Reanchor(QUI_GF) end
end

gruCoalesceFrame:SetScript("OnUpdate", function(self)
    self:Hide()
    UpdateHeaderVisibility(true)
    UpdateFrameScaling()
    UpdateSelectiveEvents()
    if not _state.gruDeferredPending then
        _state.gruDeferredPending = true
        C_Timer.After(0.2, GRU_DeferredWork)
    end
end)

local eventFrame = CreateFrame("Frame")

local function RefreshCachedEnabled()
    _state.cachedModuleEnabled = QUI_GF:IsEnabled() or false
end

-- One reusable driver sleeps when idle. Only scan a family's units once its
-- earliest deadline arrives, even if another family is updating every frame.
local trailingQueues = {
    health = { throttle = _state.healthThrottle, update = UpdateHealth, pending = {} },
    power = { throttle = powerThrottle, update = UpdatePower, pending = {} },
    absorb = { throttle = absorbThrottle, update = UpdateAbsorbs, pending = {} },
    healAbsorb = { throttle = _state.healAbsorbThrottle, update = UpdateHealAbsorb, pending = {} },
    healPred = { throttle = healPredThrottle, update = UpdateHealPrediction, pending = {} },
}
local trailingDeadlines = {}
local trailingDrainers = {}
local trailingFrame = CreateFrame("Frame")
trailingFrame:Hide()

function _state.ResetUnitThrottles(unit)
    for family, queue in pairs(trailingQueues) do
        if unit then
            queue.throttle[unit] = nil
            queue.pending[unit] = nil
        else
            wipe(queue.throttle)
            wipe(queue.pending)
        end
        if not next(queue.pending) then trailingDeadlines[family] = nil end
    end
    if not next(trailingDeadlines) then trailingFrame:Hide() end
end

for family, queue in pairs(trailingQueues) do
    local throttle, pending, update = queue.throttle, queue.pending, queue.update
    trailingDrainers[family] = function()
        local now = GetTime()
        local nextDue
        for unit, last in pairs(pending) do
            local due = last + THROTTLE_INTERVAL
            if throttle[unit] ~= last then
                -- An immediate event beat the drain and already rendered this unit.
                pending[unit] = nil
            elseif now < due then
                if not nextDue or due < nextDue then nextDue = due end
            else
                pending[unit] = nil
                local frames = QUI_GF.unitFrameMap[unit]
                if frames and UnitExists(unit) then
                    throttle[unit] = now
                    for i = 1, #frames do update(frames[i]) end
                end
            end
        end
        trailingDeadlines[family] = nextDue
    end
end

trailingFrame:SetScript("OnUpdate", function(self)
    if not _state.cachedModuleEnabled or not QUI_GF.initialized then
        _state.ResetUnitThrottles()
        return
    end
    local now = GetTime()
    for family, due in pairs(trailingDeadlines) do
        if now >= due then trailingDrainers[family]() end
    end
    if not next(trailingDeadlines) then self:Hide() end
end)

local function ScheduleTrailingDrain(family, unit, last)
    -- Keep the render timestamp, never a snapshot of the unit's values.
    local pending = trailingQueues[family].pending
    if pending[unit] == last then return end
    pending[unit] = last
    local due = last + THROTTLE_INTERVAL
    local earliest = trailingDeadlines[family]
    if not earliest or due < earliest then trailingDeadlines[family] = due end
    if not earliest then trailingFrame:Show() end
end

local function OnEvent(self, event, arg1, ...)
    if not QUI_GF.initialized then return end

    if event == "PLAYER_SPECIALIZATION_CHANGED" then
        if not _state.cachedModuleEnabled then return end
        _state.DamageSpecChanged(arg1)
        if not IsSecretValue(arg1) and (not arg1 or arg1 == "player") then ResolveRangeSpells() end
        return
    end

    if event == "READY_CHECK" then
        if not _state.cachedModuleEnabled then return end
        if QUI_GF._readyCheckHideTimer then
            QUI_GF._readyCheckHideTimer:Cancel()
            QUI_GF._readyCheckHideTimer = nil
        end
        for _, list in pairs(QUI_GF.unitFrameMap) do
            for i = 1, #list do
                UpdateReadyCheck(list[i])
            end
        end
        return
    end

    if type(arg1) == "string" then
        if issecretvalue and issecretvalue(arg1) then return end
        local frames = QUI_GF.unitFrameMap[arg1] -- @secret-safe: READY_CHECK terminated above; arg1 is a plain unit token here

        if not frames then
            local p4 = arg1:sub(1, 4)
            if p4 == "part" or p4 == "raid" or arg1 == "player" then -- @secret-safe: READY_CHECK terminated above; arg1 is a plain unit token here
                local now = GetTime()
                if not QUI_GF.lastMapRebuild or (now - QUI_GF.lastMapRebuild) > 1.0 then
                    QUI_GF.lastMapRebuild = now
                    RebuildUnitFrameMap()
                    frames = QUI_GF.unitFrameMap[arg1] -- @secret-safe: READY_CHECK terminated above; arg1 is a plain unit token here
                end
            end
            if not frames then return end
        end

        if not _state.cachedModuleEnabled then return end
        local nFrames = #frames

        if event == "UNIT_HEALTH" or event == "UNIT_MAXHEALTH" then
            local pf = ns.QUI_PerfFlags
            if pf and pf.disabled and pf.disabled.health then return end
            if not UnitExists(arg1) then return end
            local now = GetTime()
            local last = _state.healthThrottle[arg1]
            if last and now < last + THROTTLE_INTERVAL then
                ScheduleTrailingDrain("health", arg1, last)
                return
            end
            _state.healthThrottle[arg1] = now
            for i = 1, nFrames do UpdateHealth(frames[i]) end

        elseif event == "UNIT_POWER_UPDATE" or event == "UNIT_POWER_FREQUENT" then
            local now = GetTime()
            local last = powerThrottle[arg1]
            if last and now < last + THROTTLE_INTERVAL then
                ScheduleTrailingDrain("power", arg1, last)
                return
            end
            powerThrottle[arg1] = now
            for i = 1, nFrames do UpdatePower(frames[i]) end

        elseif event == "UNIT_MAXPOWER" then
            trailingQueues.power.pending[arg1] = nil
            powerThrottle[arg1] = GetTime()
            for i = 1, nFrames do
                local frame = frames[i]
                frame._lastMaxPower = nil
                UpdatePower(frame)
            end

        elseif event == "UNIT_DISPLAYPOWER" then
            trailingQueues.power.pending[arg1] = nil
            powerThrottle[arg1] = GetTime()
            if _state.unitPowerTypeCache then _state.unitPowerTypeCache[arg1] = nil end
            for i = 1, nFrames do
                local frame = frames[i]
                frame._cachedPowerType = nil
                frame._cachedPowerTypeGen = nil
                frame._cachedPowerTypeUnit = nil
                frame._lastMaxPower = nil
                UpdatePower(frame)
            end

        elseif event == "UNIT_ABSORB_AMOUNT_CHANGED"
            or event == "UNIT_HEAL_ABSORB_AMOUNT_CHANGED"
            or event == "UNIT_HEAL_PREDICTION" then
            local now = GetTime()
            local tbl = absorbThrottle
            if event == "UNIT_HEAL_PREDICTION" then
                tbl = healPredThrottle
            elseif event == "UNIT_HEAL_ABSORB_AMOUNT_CHANGED" then
                tbl = _state.healAbsorbThrottle
            end
            local last = tbl[arg1]
            if last and now < last + THROTTLE_INTERVAL then
                if event == "UNIT_HEAL_PREDICTION" then
                    ScheduleTrailingDrain("healPred", arg1, last)
                elseif event == "UNIT_HEAL_ABSORB_AMOUNT_CHANGED" then
                    ScheduleTrailingDrain("healAbsorb", arg1, last)
                else
                    ScheduleTrailingDrain("absorb", arg1, last)
                end
                return
            end
            tbl[arg1] = now
            if event == "UNIT_ABSORB_AMOUNT_CHANGED" then
                for i = 1, nFrames do UpdateAbsorbs(frames[i]) end
            elseif event == "UNIT_HEAL_ABSORB_AMOUNT_CHANGED" then
                for i = 1, nFrames do UpdateHealAbsorb(frames[i]) end
            else
                for i = 1, nFrames do UpdateHealPrediction(frames[i]) end
            end

        elseif event == "UNIT_NAME_UPDATE" then
            for i = 1, nFrames do
                UpdateName(frames[i])
                _state.UpdateLevelText(frames[i])
            end

        elseif event == "UNIT_LEVEL" then
            for i = 1, nFrames do _state.UpdateLevelText(frames[i]) end

        elseif event == "UNIT_THREAT_SITUATION_UPDATE" then
            for i = 1, nFrames do UpdateThreat(frames[i]) end

        elseif event == "PLAYER_FLAGS_CHANGED" or event == "UNIT_CLASSIFICATION_CHANGED" then
            for i = 1, nFrames do QUI_GF.Status.Update(frames[i], event) end

        elseif event == "UNIT_CONNECTION" or event == "UNIT_FLAGS" then
            if event == "UNIT_CONNECTION" and _state.unitPowerTypeCache then
                _state.unitPowerTypeCache[arg1] = nil
            end
            local GFA = ns.QUI_GroupFrameAuras
            local status = ns.QUI_GroupFrames and ns.QUI_GroupFrames.Status
            local isConn, isDead, isGhost
            local hasLifeState = false
            if UnitIsDeadOrGhost and _state.GetUnitLifeState then
                isConn, isDead, isGhost = _state.GetUnitLifeState(arg1)
                hasLifeState = true
            end
            for i = 1, nFrames do
                local frame = frames[i]
                if event == "UNIT_CONNECTION" then
                    frame._cachedPowerType = nil
                end
                if status then status.Update(frame, event) end
                local healthLifeChanged = (event == "UNIT_CONNECTION")
                    or not hasLifeState
                    or frame._cachedLifeConnected ~= isConn
                    or frame._cachedLifeDead ~= isDead
                    or frame._cachedLifeGhost ~= isGhost
                local powerLifeChanged = not hasLifeState
                    or frame._cachedPowerLifeConnected ~= isConn
                    or frame._cachedPowerLifeDead ~= isDead
                    or frame._cachedPowerLifeGhost ~= isGhost
                if healthLifeChanged then
                    UpdateHealth(frame)
                end
                if healthLifeChanged or powerLifeChanged then
                    if hasLifeState then
                        frame._cachedPowerLifeConnected = isConn
                        frame._cachedPowerLifeDead = isDead
                        frame._cachedPowerLifeGhost = isGhost
                    end
                    UpdatePower(frame)
                end
                if event == "UNIT_CONNECTION" and GFA and GFA.UpdateStripContainers then
                    GFA.UpdateStripContainers(frame)
                end
            end
            _state.RefreshTrackedSlotAssist(arg1, frames)

        elseif event == "UNIT_FACTION" then
            _state.RefreshTrackedSlotAssist(arg1, frames)

        elseif event == "UNIT_PHASE" then
            for i = 1, nFrames do UpdatePhaseIcon(frames[i]) end
            _state.RefreshTrackedSlotAssist(arg1, frames)

        elseif event == "INCOMING_RESURRECT_CHANGED" then
            wipe(_range.cache)
            for i = 1, nFrames do UpdateResurrection(frames[i]) end

        elseif event == "INCOMING_SUMMON_CHANGED" then
            for i = 1, nFrames do UpdateSummonPending(frames[i]) end

        elseif event == "READY_CHECK_CONFIRM" then
            for i = 1, nFrames do UpdateReadyCheck(frames[i]) end
        end
        return
    end

    if not _state.cachedModuleEnabled then return end

    if event == "GROUP_ROSTER_UPDATE" then
        if QUI_GF.Status then QUI_GF.Status.ClearPings() end
        _state.lastGroupRosterUpdateTime = GetTime()
        gruCoalesceFrame:Show()

    elseif event == "PLAYER_ROLES_ASSIGNED" or event == "RAID_ROSTER_UPDATE" then
        if QUI_GF.Status then QUI_GF.Status.UpdateAssignments() end
        if _state.InvalidateRoleCache then _state.InvalidateRoleCache() end
        if _state.IsPowerRoleFiltered and _state.IsPowerRoleFiltered() then
            if _state.SyncPowerEventRegistrations then
                _state.SyncPowerEventRegistrations()
            end
            for _, list in pairs(QUI_GF.unitFrameMap) do
                for i = 1, #list do
                    UpdatePower(list[i])
                end
            end
        end

    elseif event == "PLAYER_TARGET_CHANGED" then
        local prevList = QUI_GF._targetHighlightFrames
        if prevList then
            for i = 1, #prevList do
                local f = prevList[i]
                if f.targetHighlight then f.targetHighlight:Hide() end
            end
            wipe(prevList)
        else
            QUI_GF._targetHighlightFrames = {}
            prevList = QUI_GF._targetHighlightFrames
        end
        local targetUnit = UnitExists("target") and "target" or nil
        if targetUnit then
            for _, list in pairs(QUI_GF.unitFrameMap) do
                for i = 1, #list do
                    local frame = list[i]
                    local unit = QUI_GF.GetFrameUnit(frame)
                    if unit and _state.IsUnitTarget(unit) then
                        UpdateTargetHighlight(frame)
                        prevList[#prevList + 1] = frame
                    end
                end
            end
        end

    elseif event == "READY_CHECK_FINISHED" then
        if QUI_GF._readyCheckHideTimer then
            QUI_GF._readyCheckHideTimer:Cancel()
        end
        QUI_GF._readyCheckHideTimer = C_Timer.NewTimer(6, function()
            for _, list in pairs(QUI_GF.unitFrameMap) do
                for i = 1, #list do
                    local f = list[i]
                    if f.readyCheckIcon then
                        f.readyCheckIcon:Hide()
                    end
                end
            end
            QUI_GF._readyCheckHideTimer = nil
        end)

    elseif event == "RAID_TARGET_UPDATE" then
        local inCombat = InCombatLockdown()
        if inCombat then
            if _pending.markerUpdate then
                return
            end
            _pending.markerUpdate = true
            C_Timer.After(0, function()
                _pending.markerUpdate = false
                for _, list in pairs(QUI_GF.unitFrameMap) do
                    for i = 1, #list do UpdateTargetMarker(list[i]) end
                end
            end)
        else
            for unit, list in pairs(QUI_GF.unitFrameMap) do
                local marker = GetRaidTargetIndex(unit)
                if IsSecretValue(marker) then
                    -- A secret index can't be diffed against the cache:
                    -- always repaint, and keep the cache unset so a later
                    -- readable value is never suppressed.
                    -- @secret-policy: reject-secret-cache
                    _state.cachedMarkers[unit] = nil
                    for i = 1, #list do UpdateTargetMarker(list[i]) end
                else
                    local safeMarker = marker or 0
                    if safeMarker ~= _state.cachedMarkers[unit] then
                        _state.cachedMarkers[unit] = safeMarker
                        for i = 1, #list do UpdateTargetMarker(list[i]) end
                    end
                end
            end
        end

    elseif event == "PARTY_LEADER_CHANGED" then
        for _, list in pairs(QUI_GF.unitFrameMap) do
            for i = 1, #list do
                UpdateLeaderIcon(list[i])
            end
        end

    elseif event == "ADDON_RESTRICTION_STATE_CHANGED" then
        -- Activating restrictions take effect after event dispatch; lifting may
        -- be readable immediately or on the next frame.
        if _state.ReconcileSecretRoleUnits then
            _state.ReconcileSecretRoleUnits()
            if next(_state.secretRoleUnits) ~= nil then
                C_Timer.After(0, _state.ReconcileSecretRoleUnits)
            end
        end
        if _state.partyFade or _state.raidFade then
            C_Timer.After(0, _state.RefreshFadeDispels)
        end

    elseif event == "PLAYER_REGEN_DISABLED" then
        if QUI_GF.Status then QUI_GF.Status.UpdatePlayer() end
        _state.EnsureCombatVisibleRoots()
        wipe(_range.cache)
        wipe(_range.cacheTime)
        _state.HideUnitTooltipOnCombatStart()

    elseif event == "PLAYER_REGEN_ENABLED" then
        wipe(_range.cache)
        wipe(_range.cacheTime)
        local AuraRender = ns.QUI_GroupFrameAuraRender
        if AuraRender and AuraRender.FlushDeferredCooldowns then
            AuraRender.FlushDeferredCooldowns()
        end

        -- Combat-end true-up: indicator reads that were secret during combat
        -- have no change event to repaint them once they become readable, so
        -- re-run the indicator updaters from plain post-combat values.
        wipe(_state.cachedMarkers)
        if _state.ReconcileSecretRoleUnits then
            _state.ReconcileSecretRoleUnits()
        end
        for _, list in pairs(QUI_GF.unitFrameMap) do
            for i = 1, #list do
                local frame = list[i]
                if frame and frame:IsShown() then
                    UpdateTargetMarker(frame)
                    UpdateSummonPending(frame)
                    UpdateLeaderIcon(frame)
                    UpdatePhaseIcon(frame)
                    UpdateResurrection(frame)
                    UpdateReadyCheck(frame)
                    if QUI_GF.Status then QUI_GF.Status.Update(frame) end
                end
            end
        end

        if QUI_GF.pendingDisable then
            QUI_GF:Disable()
            return
        elseif _pending.refreshSettings then
            _pending.refreshSettings = false
            QUI_GF:RefreshSettings()
            if not QUI_GF.initialized then return end
        elseif _pending.resize then
            _pending.resize = false
            local force = _pending.resizeForce
            _pending.resizeForce = false
            UpdateFrameScaling(force)
        end
        if _pending.visibilityUpdate then
            _pending.visibilityUpdate = false
            UpdateHeaderVisibility()
        end
        if _pending.groupReflow then
            _pending.groupReflow = false
            PositionRaidGroupHeaders()
        end
        if _pending.registerClicks then
            _pending.registerClicks = false
            for _, frame in ipairs(QUI_GF.allFrames) do
                frame:RegisterForClicks("AnyUp")
            end
            local GFCC = ns.QUI_GroupFrameClickCast
            if GFCC and GFCC:IsEnabled() then
                GFCC:RegisterAllFrames()
            end
        end
        if _pending.anchorUpdate then
            _pending.anchorUpdate = false
            UpdateAnchorFrames()
        end
    elseif event == "PLAYER_ENTERING_WORLD" then
        if QUI_GF.Status then QUI_GF.Status.ClearPings() end
        C_Timer.After(0.5, function()
            if not QUI_GF.initialized or not _state.cachedModuleEnabled then return end
            -- ADDON_LOADED may precede player/roster data on a cold login.
            -- Invalidate cached roles/classes and resync selective events now
            -- that roster & mode state are settled.
            if _state.InvalidateRosterCaches then
                _state.InvalidateRosterCaches()
            end
            _pending.headerRosterRefresh = true
            UpdateHeaderVisibility()
            UpdateFrameScaling(true)
            _state.ConfigureStatusEvents()
            UpdateSelectiveEvents()
            if _state.SyncPowerEventRegistrations then
                _state.SyncPowerEventRegistrations()
            end
            for _, list in pairs(QUI_GF.unitFrameMap) do
                for i = 1, #list do
                    UpdatePower(list[i])
                end
            end
            ResolveRangeSpells()
            _state.SweepTrackedSlotAssist()
        end)

    elseif event == "ZONE_CHANGED_NEW_AREA" then
        C_Timer.After(0.5, _state.SweepTrackedSlotAssist)

    elseif event == "SPELLS_CHANGED" then
        ResolveRangeSpells()
        _state.RefreshFadeDispels()
    end
end

eventFrame:SetScript("OnEvent", OnEvent)

function _state.HandleRangeUpdate(unit)
    if not _state.cachedModuleEnabled then return end
    local frames = QUI_GF.unitFrameMap[unit]
    if not frames then return end
    local inRange = CheckUnitRange(unit)
    local cached = _range.cache[unit]
    local isSecret = issecretvalue and (issecretvalue(inRange) or issecretvalue(cached))
    if isSecret or cached ~= inRange then
        _range.cache[unit] = inRange
        local GFA = ns.QUI_GroupFrameAuras
        for i = 1, #frames do
            local frame = frames[i]
            if GFA and GFA.ApplyRangeGate then
                GFA.ApplyRangeGate(frame, inRange)
            end
            local rangeSettings = GetRangeSettings(frame._isRaid)
            if rangeSettings and rangeSettings.enabled ~= false then
                local outAlpha = rangeSettings.outOfRangeAlpha or 0.4
                local state = GetFrameState(frame)
                state.rangeAlpha = outAlpha
                state.inRange = inRange
                if not state.lifeAlpha then _state.ApplyFrameAlpha(frame, state, unit) end
            end
        end
    end
    _range.cacheTime[unit] = GetTime()
end

function _state.IsPowerRoleFiltered()
    if _state.powerRoleFiltered then return true end
    local partyPower = QUI_GF:IsScopeEnabled("party") and GetPowerSettings(false)
    if partyPower and partyPower.showPowerBar ~= false
        and (partyPower.powerBarOnlyHealers or partyPower.powerBarOnlyTanks)
    then
        return true
    end
    local raidPower = QUI_GF:IsScopeEnabled("raid") and GetPowerSettings(true)
    if raidPower and raidPower.showPowerBar ~= false
        and (raidPower.powerBarOnlyHealers or raidPower.powerBarOnlyTanks)
    then
        return true
    end
    return false
end

function _state.UnitWantsPowerEvents(unit)
    if not unit then return false end
    local frames = QUI_GF.unitFrameMap[unit]
    if frames and #frames > 0 then
        for i = 1, #frames do
            local f = frames[i]
            local ps = GetPowerSettings(f._isRaid)
            if ps and ps.showPowerBar ~= false then
                local onlyHealers = ps.powerBarOnlyHealers
                local onlyTanks = ps.powerBarOnlyTanks
                if not onlyHealers and not onlyTanks then
                    return true
                end
                local role, roleSecret = _state.GetCachedUnitRole(unit, f)
                -- @secret-policy: fail-open — keep power events registered when role is secret
                if roleSecret then
                    return true
                end
                if (onlyHealers and role == "HEALER") or (onlyTanks and role == "TANK") then
                    return true
                end
            end
        end
        return false
    end
    local isRaid = (GetGroupMode() ~= "party")
    local ps = GetPowerSettings(isRaid)
    if not ps or ps.showPowerBar == false then return false end
    local onlyHealers = ps.powerBarOnlyHealers
    local onlyTanks = ps.powerBarOnlyTanks
    if not onlyHealers and not onlyTanks then return true end
    local role, roleSecret = _state.GetCachedUnitRole(unit)
    if roleSecret then return true end -- @secret-policy: fail-open
    return (onlyHealers and role == "HEALER") or (onlyTanks and role == "TANK")
end

function _state.SyncPowerEventsForUnit(unit)
    if not _state.unitEventRegistrationEnabled or not unit then return end
    local frame = _state.unitEventFrames[unit]
    if not frame or not _state.unitEventRegistered[unit] then return end
    local active = _state.unitEventActive
    local wantsPower = _state.UnitWantsPowerEvents(unit)
    local nowDisplayPowerSub = (active["UNIT_DISPLAYPOWER"] and wantsPower) and true or false
    local wasDisplayPowerSub = _state.unitPowerEventSubscribed[unit]
    if not nowDisplayPowerSub or wasDisplayPowerSub ~= nowDisplayPowerSub then
        _state.ClearUnitPowerTypeCache(unit)
    end
    _state.unitPowerEventSubscribed[unit] = nowDisplayPowerSub
    local applied = _state.unitPowerEventApplied[unit]
    if not applied then
        applied = {}
        _state.unitPowerEventApplied[unit] = applied
    end
    for event in pairs(_state.powerUnitEvents) do
        local want = (active[event] and wantsPower) and true or false
        if applied[event] ~= want then
            applied[event] = want
            if want then
                frame:RegisterUnitEvent(event, unit)
            else
                frame:UnregisterEvent(event)
            end
        end
    end
end

function _state.ReconcileSecretRoleUnits()
    if not next(_state.secretRoleUnits) then return end
    local pending = {}
    for unit in pairs(_state.secretRoleUnits) do
        pending[#pending + 1] = unit
    end
    for i = 1, #pending do
        local unit = pending[i]
        _state.unitRoleCache[unit] = nil
        local role, roleSecret = _state.GetCachedUnitRole(unit)
        if not roleSecret then
            _state.secretRoleUnits[unit] = nil
            local frames = QUI_GF.unitFrameMap[unit]
            if frames then
                for j = 1, #frames do
                    local f = frames[j]
                    f._cachedRole = role
                    f._cachedRoleGen = _state.roleCacheGen
                    f._cachedRoleUnit = unit
                end
            end
            _state.SyncPowerEventsForUnit(unit)
            if frames then
                for j = 1, #frames do
                    UpdatePower(frames[j])
                end
            end
        end
    end
end

function _state.SyncPowerEventRegistrations()
    if not _state.unitEventRegistrationEnabled then return end
    for unit in pairs(QUI_GF.unitFrameMap) do
        _state.SyncPowerEventsForUnit(unit)
    end
end

function _state.RegisterUnitEventsForUnit(unit)
    if not _state.unitEventRegistrationEnabled or not unit or not QUI_GF.unitFrameMap[unit] then return end

    local frame = _state.unitEventFrames[unit]
    if not frame then
        frame = CreateFrame("Frame")
        frame:Hide()
        frame:SetScript("OnEvent", OnEvent)
        _state.unitEventFrames[unit] = frame
    end

    local active = _state.unitEventActive
    local powerEvents = _state.powerUnitEvents
    local appliedPower = _state.unitPowerEventApplied[unit]
    if not appliedPower then
        appliedPower = {}
        _state.unitPowerEventApplied[unit] = appliedPower
    end
    local wantsPower = nil
    for i = 1, #_state.unitEventList do
        local event = _state.unitEventList[i]
        if active[event] then
            if powerEvents and powerEvents[event] then
                if wantsPower == nil then
                    wantsPower = _state.UnitWantsPowerEvents(unit)
                end
                if wantsPower then
                    frame:RegisterUnitEvent(event, unit)
                    appliedPower[event] = true
                else
                    frame:UnregisterEvent(event)
                    appliedPower[event] = false
                end
            else
                frame:RegisterUnitEvent(event, unit)
            end
        else
            frame:UnregisterEvent(event)
            if powerEvents and powerEvents[event] then
                appliedPower[event] = false
            end
        end
    end
    if _state.unitPowerEventSubscribed then
        local nowDisplayPowerSub = (active["UNIT_DISPLAYPOWER"] and wantsPower) and true or false
        if (not nowDisplayPowerSub or _state.unitPowerEventSubscribed[unit] ~= nowDisplayPowerSub)
            and _state.ClearUnitPowerTypeCache then
            _state.ClearUnitPowerTypeCache(unit)
        end
        _state.unitPowerEventSubscribed[unit] = nowDisplayPowerSub
    end

    local rangeListener = _state.rangeListenerFrames[unit]
    if not rangeListener then
        rangeListener = CreateFrame("Frame")
        rangeListener:Hide()
        rangeListener:SetScript("OnEvent", function()
            _state.HandleRangeUpdate(unit)
        end)
        _state.rangeListenerFrames[unit] = rangeListener
    end
    rangeListener:RegisterUnitEvent("UNIT_IN_RANGE_UPDATE", unit)
    _state.unitEventRegistered[unit] = true
end

function _state.UnregisterUnitEventsForUnit(unit)
    _state.ResetUnitThrottles(unit)
    if _state.ClearUnitCaches then
        _state.ClearUnitCaches(unit)
    end
    local frame = unit and _state.unitEventFrames[unit]
    local rangeListener = unit and _state.rangeListenerFrames[unit]
    if rangeListener then
        rangeListener:UnregisterEvent("UNIT_IN_RANGE_UPDATE")
    end
    _state.unitEventRegistered[unit] = nil
    if _state.unitPowerEventSubscribed then
        _state.unitPowerEventSubscribed[unit] = nil
    end
    if _state.unitPowerEventApplied then
        _state.unitPowerEventApplied[unit] = nil
    end
    if not frame then return end

    for i = 1, #_state.unitEventList do
        frame:UnregisterEvent(_state.unitEventList[i])
    end
end

function _state.UnregisterAllUnitEventFrames()
    for unit in pairs(_state.unitEventFrames) do
        _state.UnregisterUnitEventsForUnit(unit)
    end
end

function _state.RefreshUnitEventRegistrations(previousUnits)
    if not _state.unitEventRegistrationEnabled then return end

    for unit in pairs(_state.unitEventFrames) do
        if not QUI_GF.unitFrameMap[unit] and _state.unitEventRegistered[unit] then
            _state.UnregisterUnitEventsForUnit(unit)
        end
    end
    for unit in pairs(QUI_GF.unitFrameMap) do
        if not previousUnits or not previousUnits[unit] or not _state.unitEventRegistered[unit] then
            _state.RegisterUnitEventsForUnit(unit)
        end
    end
end

function _state.SetUnitEventActive(event, active)
    local enabled = active and true or nil
    if _state.unitEventActive[event] == enabled then return end

    _state.unitEventActive[event] = enabled
    if not _state.unitEventRegistrationEnabled then return end

    if enabled then
        for unit in pairs(QUI_GF.unitFrameMap) do
            _state.RegisterUnitEventsForUnit(unit)
        end
    else
        for u, frame in pairs(_state.unitEventFrames) do
            frame:UnregisterEvent(event)
            if _state.powerUnitEvents and _state.powerUnitEvents[event]
                and _state.unitPowerEventApplied and _state.unitPowerEventApplied[u]
            then
                _state.unitPowerEventApplied[u][event] = false
            end
        end
        if event == "UNIT_DISPLAYPOWER" then
            if _state.unitPowerTypeCache then
                if wipe then wipe(_state.unitPowerTypeCache) else _state.unitPowerTypeCache = {} end
            end
            if _state.unitPowerEventSubscribed then
                if wipe then wipe(_state.unitPowerEventSubscribed) else _state.unitPowerEventSubscribed = {} end
            end
            for _, list in pairs(QUI_GF.unitFrameMap) do
                for i = 1, #list do
                    local f = list[i]
                    f._cachedPowerType = nil
                    f._cachedPowerTypeGen = nil
                    f._cachedPowerTypeUnit = nil
                    f._lastMaxPower = nil
                end
            end
        end
    end
end

do
local function SetupDebugInstrumentation()
    local mp = ns._memprobes or {}; ns._memprobes = mp
    mp[#mp + 1] = { name = "GF_powerThrottle",    tbl = powerThrottle }
    mp[#mp + 1] = { name = "GF_absorbThrottle",   tbl = absorbThrottle }
    mp[#mp + 1] = { name = "GF_healAbsorbThrottle", tbl = _state.healAbsorbThrottle }
    mp[#mp + 1] = { name = "GF_healPredThrottle", tbl = healPredThrottle }
    mp[#mp + 1] = { name = "GF_unitGuidCache",  fn = function()
        local n = 0; for _ in pairs(_state.unitGuidCache) do n = n + 1 end; return n, 0
    end }
    mp[#mp + 1] = { name = "GF_cachedMarkers",  fn = function()
        local n = 0; for _ in pairs(_state.cachedMarkers) do n = n + 1 end; return n, 0
    end }
    mp[#mp + 1] = { name = "GF_unitFrameMap",   fn = function()
        local count, deep = 0, 0
        for _, list in pairs(QUI_GF.unitFrameMap) do
            count = count + 1
            if type(list) == "table" then deep = deep + #list end
        end
        return count, deep
    end }
    mp[#mp + 1] = { name = "GF_unitEventFrames",  fn = function()
        local n = 0; for _ in pairs(_state.unitEventFrames) do n = n + 1 end; return n, 0
    end }
    mp[#mp + 1] = { name = "GF_allFrames",      fn = function()
        return #QUI_GF.allFrames, 0
    end }
    mp[#mp + 1] = { name = "GF_backdropCache", tbl = Chrome.BackdropCache }
    ns.QUI_PerfRegistry = ns.QUI_PerfRegistry or {}
    ns.QUI_PerfRegistry[#ns.QUI_PerfRegistry + 1] = { name = "GroupFrames", frame = eventFrame }
end
if ns.DebugRegister then
    ns.DebugRegister(SetupDebugInstrumentation)
else
    SetupDebugInstrumentation()
end
end

function _state.ConfigureStatusEvents()
    if not QUI_GF.Status then return end
    local party = QUI_GF:IsScopeEnabled("party") and GetIndicatorSettings(false)
    local raid = QUI_GF:IsScopeEnabled("raid") and GetIndicatorSettings(true)
    QUI_GF.Status.Configure(party, raid)
    _state.SetUnitEventActive("PLAYER_FLAGS_CHANGED", (party and party.showAFK) or (raid and raid.showAFK))
    _state.SetUnitEventActive("UNIT_CLASSIFICATION_CHANGED", (party and party.showPvPObjective) or (raid and raid.showPvPObjective))
    local partyPower = QUI_GF:IsScopeEnabled("party") and GetPowerSettings(false)
    local raidPower = QUI_GF:IsScopeEnabled("raid") and GetPowerSettings(true)
    local needPowerRoles = (partyPower and partyPower.showPowerBar ~= false
            and (partyPower.powerBarOnlyHealers or partyPower.powerBarOnlyTanks))
        or (raidPower and raidPower.showPowerBar ~= false
            and (raidPower.powerBarOnlyHealers or raidPower.powerBarOnlyTanks))
    if (party and (party.showMainTank or party.showMainAssist))
        or (raid and (raid.showMainTank or raid.showMainAssist))
        or needPowerRoles
    then
        eventFrame:RegisterEvent("PLAYER_ROLES_ASSIGNED")
        eventFrame:RegisterEvent("RAID_ROSTER_UPDATE")
    else
        eventFrame:UnregisterEvent("PLAYER_ROLES_ASSIGNED")
        eventFrame:UnregisterEvent("RAID_ROSTER_UPDATE")
    end
end

local function RegisterEvents()
    _state.ConfigureStatusEvents()
    eventFrame:RegisterEvent("GROUP_ROSTER_UPDATE")
    eventFrame:RegisterEvent("ADDON_RESTRICTION_STATE_CHANGED")
    eventFrame:RegisterEvent("PLAYER_ENTERING_WORLD")
    eventFrame:RegisterEvent("ZONE_CHANGED_NEW_AREA")
    eventFrame:RegisterEvent("PLAYER_REGEN_DISABLED")
    eventFrame:RegisterEvent("PLAYER_REGEN_ENABLED")
    if not _state.assistSweepTicker then
        _state.assistSweepTicker = C_Timer.NewTicker(5, _state.SweepTrackedSlotAssist)
    end

    UpdateSelectiveEvents()
    _state.unitEventRegistrationEnabled = true
    _state.RefreshUnitEventRegistrations()

    eventFrame:RegisterEvent("PLAYER_SPECIALIZATION_CHANGED")
    eventFrame:RegisterEvent("SPELLS_CHANGED")
    eventFrame:RegisterEvent("PLAYER_TARGET_CHANGED")
    eventFrame:RegisterEvent("READY_CHECK")
    eventFrame:RegisterEvent("READY_CHECK_CONFIRM")
    eventFrame:RegisterEvent("READY_CHECK_FINISHED")
    eventFrame:RegisterEvent("RAID_TARGET_UPDATE")
    eventFrame:RegisterEvent("PARTY_LEADER_CHANGED")
end

local function UnregisterEvents()
    if QUI_GF.Status then QUI_GF.Status.Disable() end
    for frame in pairs(frameState) do _state.ResetAlpha(frame) end
    eventFrame:UnregisterAllEvents()
    _state.ClearDamageRoster()
    _state.unitEventRegistrationEnabled = false
    _state.UnregisterAllUnitEventFrames()
    if _state.assistSweepTicker then
        _state.assistSweepTicker:Cancel()
        _state.assistSweepTicker = nil
    end
    if _state.rangeCheckTicker then
        _state.rangeCheckTicker:Cancel()
        _state.rangeCheckTicker = nil
    end
end

UpdateSelectiveEvents = function()
    local mode = GetGroupMode()
    local isRaid = (mode ~= "party")

    local powerSettings = GetPowerSettings(isRaid)
    local powerEnabled = (powerSettings ~= nil) and (powerSettings.showPowerBar ~= false)
    local roleFiltered = powerEnabled
        and powerSettings ~= nil
        and (powerSettings.powerBarOnlyHealers or powerSettings.powerBarOnlyTanks)
        and true or false
    _state.powerRoleFiltered = roleFiltered
    if not powerEnabled then
        _state.SetUnitEventActive("UNIT_POWER_UPDATE", false)
        _state.SetUnitEventActive("UNIT_POWER_FREQUENT", false)
        _state.SetUnitEventActive("UNIT_MAXPOWER", false)
        _state.SetUnitEventActive("UNIT_DISPLAYPOWER", false)
    else
        _state.SetUnitEventActive("UNIT_POWER_UPDATE", true)
        _state.SetUnitEventActive("UNIT_POWER_FREQUENT", false)
        _state.SetUnitEventActive("UNIT_MAXPOWER", true)
        _state.SetUnitEventActive("UNIT_DISPLAYPOWER", true)
        _state.SyncPowerEventRegistrations()
        if roleFiltered then
            eventFrame:RegisterEvent("PLAYER_ROLES_ASSIGNED")
        end
    end

    local vdb = GetVisualDB(isRaid)
    local absorbEnabled = vdb and vdb.absorbs and vdb.absorbs.enabled ~= false
    local healAbsorbEnabled = vdb and vdb.healAbsorbs and vdb.healAbsorbs.enabled ~= false
    local healPredEnabled = vdb and vdb.healPrediction and vdb.healPrediction.enabled ~= false
    _state.SetUnitEventActive("UNIT_ABSORB_AMOUNT_CHANGED", absorbEnabled and true or false)
    _state.SetUnitEventActive("UNIT_HEAL_ABSORB_AMOUNT_CHANGED", healAbsorbEnabled and true or false)
    if healPredEnabled then
        _state.SetUnitEventActive("UNIT_HEAL_PREDICTION", true)
    else
        _state.SetUnitEventActive("UNIT_HEAL_PREDICTION", false)
    end

    local partyInd = GetIndicatorSettings(false)
    local activeInd = isRaid and GetIndicatorSettings(true) or partyInd
    local activeThreat = activeInd and activeInd.showThreatBorder ~= false
    _state.SetUnitEventActive("UNIT_THREAT_SITUATION_UPDATE", activeThreat and true or false)
end

function QUI_GF:UpdateDispelOverlay(frame)
    UpdateDispelOverlay(frame)
end

function QUI_GF:RefreshAllFrames(_reason)
    local GFA = ns.QUI_GroupFrameAuras
    local rosterRefresh = _reason == "roster"
    if not rosterRefresh and GFA and GFA.InvalidateLayout then GFA:InvalidateLayout() end
    local auraCacheAvailable = GFA and GFA.ScanUnitAuras and GFA.RenderFrame

    for unit, list in pairs(self.unitFrameMap) do
        if rosterRefresh and self.UpdateFadeDispel then self.UpdateFadeDispel(list) end
        local auraScanned = false
        for i = 1, #list do
            local frame = list[i]
            if frame and frame:IsShown() then
                if not rosterRefresh then
                    if frame.healthBar then ApplyStatusBarTexture(frame.healthBar) end
                    if frame.healPredictionBar then ApplyStatusBarTexture(frame.healPredictionBar) end
                    if frame.powerBar then ApplyStatusBarTexture(frame.powerBar) end
                end
                local auraDirty = not rosterRefresh or frame._quiRosterAuraDirty
                local auraCacheRender = auraCacheAvailable and auraDirty
                    and (not GFA.HasActiveConsumersForFrame or GFA:HasActiveConsumersForFrame(frame))
                if auraCacheRender and not auraScanned then
                    GFA.ScanUnitAuras(unit)
                    auraScanned = true
                end
                UpdateFrame(frame)

                if auraDirty and auraCacheAvailable then
                    GFA:RenderFrame(frame)
                elseif auraDirty and not auraCacheAvailable and GFA and GFA.RefreshFrame then
                    GFA:RefreshFrame(frame)
                end
                if not rosterRefresh and GFA and GFA.UpdateStripContainers then
                    GFA.UpdateStripContainers(frame)
                end
                if rosterRefresh then
                    frame._quiRosterAuraDirty = nil
                end
            end
        end
    end

end

function _state.RefreshVisualSettings(deferred)
    if QUI_GF.Nicknames then QUI_GF.Nicknames.Configure() end
    for frame, state in pairs(frameState) do
        local unit = state.groupUnit
        state.alphaUnit = nil
        if deferred and unit and UnitExists(unit)
            and QUI_GF:IsScopeEnabled(frame._isRaid and "raid" or "party") then
            local health = GetHealthSettings(frame._isRaid)
            local feeder = ns.QUI_GFDispelFeeder
            if feeder then
                ns.SafeCall("best-effort-style", feeder.SyncHealthReveal,
                    frame, unit, health, GetHealerSettings(frame._isRaid))
            end
            _state.UpdateFrameAlpha(frame, unit, health, GetUnitLifeState(unit))
        elseif state.fade or state.lifeAlpha or state.rangeAlpha then
            _state.ResetAlpha(frame)
        end
    end
    StartRangeCheck()
end

function QUI_GF:RefreshSettings()
    self.pendingDisable = nil
    if InCombatLockdown() then
        -- Keep the current ownership and the regen listener until it is safe
        -- to change protected headers, including when both switches go off.
        -- Non-protected event subscriptions and live bar/visibility caches
        -- refresh immediately so combat toggles take effect right away.
        if self.initialized then
            InvalidateCache()
            _state.ConfigureStatusEvents()
            UpdateSelectiveEvents()
            for _, list in pairs(self.unitFrameMap) do
                for i = 1, #list do
                    local f = list[i]
                    f._cachedPowerShown = nil
                    f._lastPowerColorR = nil
                    f._lastAbsorbShown = nil
                    f._lastHealAbsorbShown = nil
                    f._lastHealPredShown = nil
                    UpdatePower(f)
                    UpdateAbsorbs(f)
                    UpdateHealAbsorb(f)
                    UpdateHealPrediction(f)
                    UpdateThreat(f)
                end
            end
            _state.RefreshVisualSettings(true)
            _pending.refreshSettings = true
        else
            _state.DeferInitialization()
        end
        return
    end

    InvalidateCache()
    RefreshCachedEnabled()
    if not self.initialized then
        if _state.loaded and self:IsEnabled() then
            self:Initialize()
            if ns.QUI_GroupFrameTargetedSpells then ns.QUI_GroupFrameTargetedSpells:ApplySettings() end
        end
        return
    end
    if not self:IsEnabled() then
        self:Disable()
        return
    end

    if not _state.unitEventRegistrationEnabled then RegisterEvents() end
    _state.RefreshVisualSettings(false)

    local db = GetSettings()
    if self:IsScopeEnabled("party") then
        _state.EnsurePartyHeaders()
    else
        _state.DeactivateHeader(self.headers.party)
        _state.DeactivateHeader(self.headers.self)
    end
    if self:IsScopeEnabled("raid") then
        _state.EnsureRaidHeaders()
    else
        _state.DeactivateHeader(self.headers.raid)
        for _, header in ipairs(self.raidGroupHeaders) do _state.DeactivateHeader(header) end
    end
    if _pending.spotlight then
        _pending.spotlight = nil
        self:RecreateSpotlightHeader()
    elseif self:IsScopeEnabled("raid") and db.raid and db.raid.spotlight and db.raid.spotlight.enabled then
        if not self.spotlightHeader then CreateSpotlightHeader() end
    else
        DestroySpotlightHeader()
    end

    local faDB = QUI.db and QUI.db.profile and QUI.db.profile.frameAnchoring
    local partyRoot = self.anchorFrames and self.anchorFrames.party
    if partyRoot and not (_G.QUI_HasFrameAnchor and _G.QUI_HasFrameAnchor("partyFrames")) then
        local faParty = faDB and faDB.partyFrames
        partyRoot:ClearAllPoints()
        if faParty and faParty.point then
            partyRoot:SetPoint(faParty.point, UIParent, faParty.relative or faParty.point, faParty.offsetX or 0, faParty.offsetY or 0)
        else
            local position = db.position
            local offsetX = position and position.offsetX or -400
            local offsetY = position and position.offsetY or 0
            partyRoot:SetPoint("CENTER", UIParent, "CENTER", offsetX, offsetY)
        end
    end
    local raidRoot = self.anchorFrames and self.anchorFrames.raid
    if raidRoot and not (_G.QUI_HasFrameAnchor and _G.QUI_HasFrameAnchor("raidFrames")) then
        local faRaid = faDB and faDB.raidFrames
        raidRoot:ClearAllPoints()
        if faRaid and faRaid.point then
            raidRoot:SetPoint(faRaid.point, UIParent, faRaid.relative or faRaid.point, faRaid.offsetX or 0, faRaid.offsetY or 0)
        else
            local raidPos = db.raidPosition
            local raidOffX = raidPos and raidPos.offsetX or -400
            local raidOffY = raidPos and raidPos.offsetY or 0
            if db.raidPerSizePositions and db.raidSizeOffsets then
                local szOff = db.raidSizeOffsets[GetGroupMode()]
                if szOff then
                    raidOffX = raidOffX + (szOff.offsetX or 0)
                    raidOffY = raidOffY + (szOff.offsetY or 0)
                end
            end
            raidRoot:SetPoint("CENTER", UIParent, "CENTER", raidOffX, raidOffY)
        end
    end

    for _, frame in pairs(self.allFrames) do
        frame._quiDecorated = false
        _state.ClearFrameCaches(frame)
    end
    wipe(self.allFrames)

    local function ClearDecoratedFlags(header)
        if not header then return end
        local i = 1
        while true do
            local child = header:GetAttribute("child" .. i)
            if not child then break end
            child._quiDecorated = false
            _state.ClearFrameCaches(child)
            i = i + 1
        end
    end
    for _, headerKey in ipairs({"party", "raid", "self"}) do
        ClearDecoratedFlags(self.headers[headerKey])
    end
    for _, header in ipairs(self.raidGroupHeaders) do
        ClearDecoratedFlags(header)
    end

    UpdateHeaderVisibility()
    UpdateFrameScaling(true)
    RebuildUnitFrameMap()
    UpdateSelectiveEvents()
    _state.ConfigureStatusEvents()

    self:RefreshAllFrames()

    _state.RefreshAllRaidGroupLabels()

    local PartyTargets = ns.QUI_GroupFramePartyTargets
    if PartyTargets then PartyTargets:Configure(self) end
    if ns.QUI_GroupFrameFriendlyBosses then ns.QUI_GroupFrameFriendlyBosses:Configure() end
    if ns.QUI_GroupFrameBlizzard then ns.QUI_GroupFrameBlizzard:HideBlizzardFrames() end
    if ns.QUI_GroupFrameTargetedSpells then ns.QUI_GroupFrameTargetedSpells:ApplySettings() end
end

function _state.ApplyHUDLayering()
    local profile = QUI.db and QUI.db.profile
    local layering = profile and profile.hudLayering
    local level = layering and layering.groupFrames or 4

    if QUICore.GetHUDFrameLevel then
        local frameLevel = QUICore:GetHUDFrameLevel(level)
        for _, headerKey in ipairs({"party", "raid", "self"}) do
            local header = QUI_GF.headers[headerKey]
            if header then
                ns.SafeCallMethod("sink-forward", header, "SetFrameLevel", frameLevel)
            end
        end
        for _, header in ipairs(QUI_GF.raidGroupHeaders) do
            if header then
                ns.SafeCallMethod("sink-forward", header, "SetFrameLevel", frameLevel)
            end
        end
    end
end

function QUI_GF:Initialize()
    if not self:IsEnabled() then return end
    if InCombatLockdown() and not _state.inInitSafeWindow then
        _state.DeferInitialization()
        return
    end

    _state.initialLayoutDone = false

    CreateHeaders()

    CreateSpotlightHeader()

    RegisterEvents()

    _state.ApplyHUDLayering()

    UpdateHeaderVisibility()
    UpdateFrameScaling(true)

    ResolveRangeSpells()
    StartRangeCheck()

    self.initialized = true
    RefreshCachedEnabled()
    if self.Nicknames then self.Nicknames.Configure() end

    if ns.QUI_GroupFrameFriendlyBosses then ns.QUI_GroupFrameFriendlyBosses:Configure() end
    local GFCC = ns.QUI_GroupFrameClickCast
    if GFCC then
        GFCC:Initialize()
        if GFCC:IsEnabled() then
            GFCC:RegisterAllFrames()
        end
    end

    if ns.QUI_GroupFrameBlizzard and ns.QUI_GroupFrameBlizzard.HideBlizzardFrames then
        ns.QUI_GroupFrameBlizzard:HideBlizzardFrames()
    end
end

function QUI_GF:Disable()
    _state.ResetUnitThrottles()
    if self.Nicknames then self.Nicknames.Disable() end
    if InCombatLockdown() then
        for frame in pairs(frameState) do _state.ResetAlpha(frame) end
        self.pendingDisable = true
        return
    end
    self.pendingDisable = nil
    _state.cachedModuleEnabled = false
    gruCoalesceFrame:Hide()
    UnregisterEvents()
    -- slot — see QUI_TEST_EXTRACT ApplyOverlayBar note in task-2-report.md)
    if _state.rangeCheckTicker then
        _state.rangeCheckTicker:Cancel()
        _state.rangeCheckTicker = nil
    end
    if _state.assistSweepTicker then
        _state.assistSweepTicker:Cancel()
        _state.assistSweepTicker = nil
    end
    wipe(_range.cache)
    wipe(_range.cacheTime)
    if _state.InvalidateRosterCaches then
        _state.InvalidateRosterCaches()
    end

    local PartyTargets = ns.QUI_GroupFramePartyTargets
    if PartyTargets then PartyTargets:Teardown() end
    if ns.QUI_GroupFramePets then ns.QUI_GroupFramePets:Teardown() end
    if ns.QUI_GroupFrameFriendlyBosses then ns.QUI_GroupFrameFriendlyBosses:Teardown() end

    for _, header in pairs(self.headers) do _state.DeactivateHeader(header) end
    for _, header in ipairs(self.raidGroupHeaders) do _state.DeactivateHeader(header) end
    DestroySpotlightHeader()
    _state.SetPartyVisibilityDriver(self.anchorFrames.party, nil)

    for _, proxy in pairs(self.anchorFrames) do
        proxy:Hide()
    end

    wipe(self.allFrames)
    wipe(self.unitFrameMap)
    if ns.QUI_GroupFrameTargetedSpells then ns.QUI_GroupFrameTargetedSpells:ApplySettings() end
    self.initialized = false

    if ns.QUI_GroupFrameBlizzard and ns.QUI_GroupFrameBlizzard.RestoreBlizzardFrames then
        ns.QUI_GroupFrameBlizzard:RestoreBlizzardFrames()
    end
end

local initFrame = CreateFrame("Frame")
initFrame:RegisterEvent("ADDON_LOADED")

function _state.InitializeAfterCombat()
    QUI_GF:RefreshSettings()
end

function _state.DeferInitialization()
    ns.CombatQueue.Enqueue("GroupFrames.Initialize", _state.InitializeAfterCombat, "immediate")
end

initFrame:SetScript("OnEvent", function(self, event, arg1)
    if event == "ADDON_LOADED" then
        if arg1 ~= ADDON_NAME then return end
        self:UnregisterEvent("ADDON_LOADED")
        _state.loaded = true
        -- This login module can build its secure headers during a combat
        -- reload. Later settings changes must wait for combat to end.
        _state.inInitSafeWindow = true
        local ok, err = pcall(QUI_GF.Initialize, QUI_GF)
        _state.inInitSafeWindow = false
        if not ok then error(err, 0) end
    end
end)

function QUI_GF:GetAnchorFrame(frameType)
    if self.editMode or self.testMode then
        return nil
    end
    local frame = self.anchorFrames and self.anchorFrames[frameType]
    if frame and frame:IsShown() then
        return frame
    end
    return nil
end

function QUI_GF:RefreshHeaderVisibility()
    if self.initialized then UpdateHeaderVisibility() end
end

function QUI_GF:UpdateAnchorFrames()
    UpdateAnchorFrames()
end

function QUI_GF:IsEnabled()
    local db = GetSettings()
    return db and db.enabled and (not db.party or db.party.enabled ~= false
        or not db.raid or db.raid.enabled ~= false
        or (db.friendlyBosses ~= nil and db.friendlyBosses.enabled == true))
end

_G.QUI_RefreshGroupFrames = function()
    QUI_GF:RefreshSettings()
    local editMode = ns.QUI_GroupFrameEditMode
    if editMode and editMode.RefreshTestMode then
        editMode:RefreshTestMode()
    end
end

ns.QUI_RefreshGroupFrameAuras = function()
    if QUI_GF and QUI_GF.RefreshAllFrames then
        QUI_GF:RefreshAllFrames("auraContext")
    end
    if _G.QUI_RefreshGroupFramePreview then
        _G.QUI_RefreshGroupFramePreview()
    end
end

if ns.Registry then
    ns.Registry:Register("groupframes", {
        refresh = _G.QUI_RefreshGroupFrames,
        priority = 20,
        group = "frames",
        importCategories = { "groupFrames" },
    })
    ns.Registry:Register("groupframesSkin", {
        refresh = _G.QUI_RefreshGroupFrames,
        priority = 20,
        group = "skinning",
        importCategories = { "skinning", "theme" },
    })
end
