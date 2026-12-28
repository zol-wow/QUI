local _, ns = ...
local GF = ns.QUI_GroupFrames
local Chrome = ns.QUI_GroupFrameChrome
local IsSecretValue = ns.Helpers.IsSecretValue
local Status = {}
GF.Status = Status

local party, raid
local memberTokens = { player = true }
local raidTokens = {}
for i = 1, 4 do memberTokens["party" .. i] = true end
for i = 1, 40 do
    raidTokens[i] = "raid" .. i
    memberTokens[raidTokens[i]] = true
end

local function Read(fn, ...)
    if type(fn) ~= "function" then return nil end
    local ok, value = ns.SafeCall("secret-probe", fn, ...)
    if not ok or IsSecretValue(value) then return nil end
    return value
end

local function Settings(frame)
    if frame._isRaid then return raid end
    return party
end

local objectives = {}
local classification = Enum and Enum.PvPUnitClassification
if classification then
    for name, atlas in pairs({
        FlagCarrierHorde = "nameplates-icon-flag-horde",
        FlagCarrierAlliance = "nameplates-icon-flag-alliance",
        FlagCarrierNeutral = "nameplates-icon-flag-neutral",
        CartRunnerHorde = "nameplates-icon-cart-horde",
        CartRunnerAlliance = "nameplates-icon-cart-alliance",
        OrbCarrierBlue = "nameplates-icon-orb-blue",
        OrbCarrierGreen = "nameplates-icon-orb-green",
        OrbCarrierOrange = "nameplates-icon-orb-orange",
        OrbCarrierPurple = "nameplates-icon-orb-purple",
    }) do
        local id = classification[name]
        if type(id) == "number" then objectives[id] = atlas end
    end
end

local function ShowAtlas(tex, atlas)
    if not atlas or not ns.SafeCallMethod("best-effort-style", tex, "SetAtlas", atlas, false) then
        tex:Hide()
        return false
    end
    tex:Show()
    return true
end

-- Keep one deadline per displayed icon. A repeated ping extends the deadline
-- without leaving an older callback able to clear its replacement.
local PING_TIMEOUT = 5
local expires, sources = {}, {}
local timerPending = false

local function ClearPing(frame)
    expires[frame], sources[frame] = nil, nil
    if frame.pingIcon then frame.pingIcon:Hide() end
end

local function ExpirePings()
    local now, earliest = GetTime()
    for frame, deadline in pairs(expires) do
        if deadline <= now then
            ClearPing(frame)
        elseif not earliest or deadline < earliest then
            earliest = deadline
        end
    end
    timerPending = earliest ~= nil
    if earliest then C_Timer.After(earliest - now, ExpirePings) end
end

function Status.ClearPings(source)
    for frame, owner in pairs(sources) do
        if not source or owner == source then ClearPing(frame) end
    end
end

local function ShowPingOnUnit(unit, source, atlas)
    local frames = GF.unitFrameMap[unit]
    if not frames or Read(UnitIsConnected, unit) ~= true then return end
    for i = 1, #frames do
        local frame = frames[i]
        local ind = Settings(frame)
        local current = GF.GetFrameUnit(frame)
        if ind and ind.showPing and frame.pingIcon and not IsSecretValue(current) and current == unit
            and frame:IsShown() and ShowAtlas(frame.pingIcon, atlas) then
            sources[frame] = source
            expires[frame] = GetTime() + PING_TIMEOUT
            if not timerPending then
                timerPending = true
                C_Timer.After(PING_TIMEOUT, ExpirePings)
            end
        end
    end
end

-- Pin events are restricted. Observe only accessible compact-frame visuals
-- after the client has matched the ping to its target. Chat identifies the
-- sender and cannot establish which member was pinged.
local compactOwners = {}
local function OnShowPing(source, kit)
    if not Status.watchPings then return end
    Status.ClearPings(source)
    local owner = compactOwners[source]
    if not owner or (owner.IsForbidden and owner:IsForbidden()) then return end
    if IsSecretValue(kit) or type(kit) ~= "string" or kit == "" then return end
    local unit = owner.unit
    if IsSecretValue(unit) or not memberTokens[unit] then return end
    local guid = Read(UnitGUID, unit)
    if type(guid) ~= "string" or guid == "" then return end
    local atlas = "Ping_Frame_" .. kit
    ShowPingOnUnit(unit, source, atlas)
    local raidUnit = raidTokens[Read(UnitInRaid, unit)]
    if raidUnit and raidUnit ~= unit and Read(UnitGUID, raidUnit) == guid then
        ShowPingOnUnit(raidUnit, source, atlas)
    end
    if unit ~= "player" and GF.unitFrameMap.player and Read(UnitGUID, "player") == guid then
        ShowPingOnUnit("player", source, atlas)
    end
end

function Status.ObserveCompactFrame(frame)
    if not Status.watchPings or InCombatLockdown() or (frame.IsForbidden and frame:IsForbidden()) then return end
    local source = frame.pingIconFrame
    if IsSecretValue(source) or not source or compactOwners[source] then return end
    if source.IsForbidden and source:IsForbidden() then return end
    if type(source.ShowPing) ~= "function" or type(source.ClearPing) ~= "function" then return end
    if ns.SafeCall("compat", hooksecurefunc, source, "ShowPing", OnShowPing) then
        compactOwners[source] = frame
        ns.SafeCall("compat", hooksecurefunc, source, "ClearPing", Status.ClearPings)
    end
end

function Status.Clear(frame)
    if sources[frame] then expires[frame], sources[frame] = nil, nil end
    for _, spec in ipairs(Chrome.STATUS_ICONS) do
        local icon = frame[spec.key]
        if icon then icon:Hide() end
    end
end

local function ShowFlag(icon, enabled, reader, ...)
    if icon then icon:SetShown(enabled == true and Read(reader, ...) == true) end
end

function Status.Update(frame, event)
    local ind = Settings(frame)
    if not ind then return end
    if frame._quiStatusPending and not InCombatLockdown() then Chrome.PrepareStatusIcons(frame, ind) end
    local unit = GF.GetFrameUnit(frame)
    if IsSecretValue(unit) or not memberTokens[unit] or Read(UnitIsConnected, unit) ~= true then
        Status.Clear(frame)
        return
    end
    if not event or event == "UNIT_CONNECTION" or event == "PLAYER_ROLES_ASSIGNED" then
        ShowFlag(frame.mainTankIcon, ind.showMainTank, _G.GetPartyAssignment, "MAINTANK", unit)
        ShowFlag(frame.mainAssistIcon, ind.showMainAssist, _G.GetPartyAssignment, "MAINASSIST", unit)
        if event == "PLAYER_ROLES_ASSIGNED" then return end
    end
    if event ~= "UNIT_CLASSIFICATION_CHANGED" then
        ShowFlag(frame.afkIcon, ind.showAFK, UnitIsAFK, unit)
        ShowFlag(frame.combatIcon, ind.showCombat, UnitAffectingCombat, unit)
    end
    if frame.pvpObjectiveIcon and event ~= "PLAYER_FLAGS_CHANGED" and event ~= "UNIT_FLAGS" then
        local id = ind.showPvPObjective and Read(UnitPvpClassification, unit)
        ShowAtlas(frame.pvpObjectiveIcon, objectives[id])
    end
end

function Status.UpdateAssignments()
    for _, frames in pairs(GF.unitFrameMap) do
        for i = 1, #frames do Status.Update(frames[i], "PLAYER_ROLES_ASSIGNED") end
    end
end

function Status.UpdatePlayer()
    if not ((party and party.showCombat) or (raid and raid.showCombat)) then return end
    local frames = GF.unitFrameMap.player
    if frames then
        for i = 1, #frames do Status.Update(frames[i], "UNIT_FLAGS") end
    end
    frames = GF.unitFrameMap[raidTokens[Read(UnitInRaid, "player")]]
    if frames then
        for i = 1, #frames do Status.Update(frames[i], "UNIT_FLAGS") end
    end
end

local function EnabledSettings(ind)
    if ind then
        for _, spec in ipairs(Chrome.STATUS_ICONS) do
            if ind[spec.show] then return ind end
        end
    end
end

function Status.Configure(partyInd, raidInd)
    Status.ClearPings()
    party, raid = EnabledSettings(partyInd), EnabledSettings(raidInd)
    local watch = (party and party.showPing) or (raid and raid.showPing)
    local blizzard = ns.QUI_GroupFrameBlizzard
    local starting = watch and not Status.watchPings
    Status.watchPings = watch
    if starting and blizzard then
        blizzard:ForEachSuppressedFrame(Status.ObserveCompactFrame)
    end
end

function Status.Disable()
    Status.Configure(nil, nil)
    for _, frame in ipairs(GF.allFrames) do Status.Clear(frame) end
end
