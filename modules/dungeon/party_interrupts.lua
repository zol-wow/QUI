local _, ns = ...
local tracker = ns.PartyInterrupts
local View = tracker.View
local Read, Plain = tracker.Read, tracker.Plain
local GetSettings = ns.Helpers.CreateDBGetter("partyInterrupts")
local units = { "player", "party1", "party2", "party3", "party4" }
local pets = { "pet", "partypet1", "partypet2", "partypet3", "partypet4" }
local owners = {}
for i, unit in ipairs(units) do
    owners[unit], owners[pets[i]] = unit, unit
end

local events = CreateFrame("Frame")
local unitFrames = {}
local roster, byGUID = {}, {}
local settings, active, preview, friendly, showPlayerSub, interruptSub
local pendingRoster = false
local OnEvent

local function Draw()
    View.Draw(settings, roster, preview)
end

local function GUID(unit)
    local guid = Plain(UnitGUID(unit))
    if type(guid) == "string" and guid ~= "" then return guid end
end

local function Row(member, spell)
    return { member = member, spell = spell }
end

local function CouldBeGlobalCooldown(row, event, info, length)
    if length and length <= 2 then return true end
    -- isOnGCD is reliable only during the spell event. A roster rebuild
    -- or poll with hidden timings cannot identify a new interrupt.
    if event == "SPELL_UPDATE_COOLDOWN" then return Plain(info.isOnGCD) == true end
    return not length and event ~= "cast" and not row.spell.pet and row.status ~= "active"
end

-- Only a direct query of a known local spell can establish readiness.
-- The two public flags can survive restrictions on the timing fields.
local function UpdatePlayer(row, event, spell, base)
    if not row or not row.knownID then return end
    if spell and tracker.spells[spell] ~= row.spell and tracker.spells[base] ~= row.spell then return end
    -- The slot can belong to a replacement pet before UNIT_PET is processed.
    if row.spell.pet and GUID(row.member.petUnit) ~= row.member.petGUID then
        row.knownID, row.cast, row.status, row.native = nil, nil, nil, nil
        return true
    end
    local info
    if row.petBank then
        info = Read(C_SpellBook.GetSpellBookItemCooldown, row.petSlot, row.petBank)
    else
        info = Read(C_Spell and C_Spell.GetSpellCooldown, row.knownID)
    end
    local status, start, duration, native
    if info and Plain(info.isEnabled) == true then
        local running = Plain(info.isActive)
        local at, length = Plain(info.startTime), Plain(info.duration)
        if running == false or (running == nil and at == 0 and length == 0) then
            status = "ready"
        elseif running == true and CouldBeGlobalCooldown(row, event, info, length) then
            status = "pending"
        elseif at and length and length > 2 and at + length > GetTime() and Plain(info.modRate) == 1 then
            status, start, duration = "timed", at, length
        elseif running == true then
            status = "active"
            -- Keep native timers running between events. Each update can
            -- represent a new cast or a change to the original duration.
            if event == "poll" and row.status == status then return false end
            if row.petBank then
                native = Read(C_SpellBook.GetSpellBookItemCooldownDuration, row.petSlot, row.petBank, true)
            else
                native = Read(C_Spell.GetSpellCooldownDuration, row.knownID, true)
            end
        end
    end
    if status == "ready" then row.cast = nil end
    local changed = status == "active" or row.status ~= status or row.start ~= start or row.duration ~= duration
    if not status and row.cast and not row.cast.coverageLost then
        -- A failed direct read cannot validate an expired estimate.
        row.cast.coverageLost = true
        changed = true
    end
    row.status, row.start, row.duration, row.native = status, start, duration, native
    return changed
end

function tracker.Recheck(row)
    return UpdatePlayer(row, "poll")
end

local function ClearTimers(member)
    member.primary, member.extra, member.interruptedAt = nil, nil, nil
end

local function UpdateMember(member, inspected)
    local previousSpec = member.spec
    tracker.UpdateBuild(member, inspected)
    if previousSpec and member.spec and previousSpec ~= member.spec then ClearTimers(member) end
    local suggested, known, excluded, pet = tracker.Suggest(member)
    local row = member.primary
    if not row or excluded or (row.spell ~= suggested and (suggested or not row.cast)) then
        row = Row(member, suggested)
        member.primary = row
    end
    row.petSlot, row.petBank = nil, nil
    if pet then
        row.petSlot, row.petBank = tracker.PetSlot(known)
        if not row.petSlot then known = nil end
    end
    row.knownID, row.excluded = known, excluded
    if known then
        UpdatePlayer(row)
    else
        row.status, row.native = nil, nil
    end
    if member.extra and member.unit == "player" then
        local id = member.extra.spell.id
        if tracker.Known(id) == true then
            member.extra.knownID = id
            UpdatePlayer(member.extra)
        else
            member.extra = nil
        end
    end
end

local function CheckCoverage(row)
    if not row or not row.cast then return end
    local source = row.spell.pet and row.member.petUnit or row.member.unit
    local check = C_Secrets and C_Secrets.ShouldUnitSpellCastBeSecret
    if check and Read(check, source, row.spell.id) ~= false then
        row.cast.coverageLost = true
    end
end

-- The fourth result requests a recheck even if the row is filtered out.
-- Rendering a prediction never changes it into a confirmed cooldown.
function tracker.Status(row, now)
    if row.member.dead then return "unknown" end
    if row.status == "timed" and row.start + row.duration <= now then
        UpdatePlayer(row)
    end
    if row.status == "timed" then
        local left = row.start + row.duration - now
        if left > 0 then return "timed", left, row.duration end
        return "unknown"
    end
    if row.status == "pending" then return "unknown", nil, nil, true end
    if row.status == "active" then return "active", nil, nil, true end
    if row.status then return row.status end
    local cast = row.cast
    if cast then
        local length = tracker.Duration(row.member, row.spell, cast.interrupted)
        local left = cast.at + length - now
        if left > 0 then return "estimate", left, length end
        if not cast.coverageLost and not cast.unmatchedAt then return "likely" end
    end
    return "unknown"
end

local function Remember(member, spell, id, castGUID, now)
    local row = member.primary
    if spell.extra then row = member.extra end
    if not row then
        row = Row(member, spell)
        member.extra = row
    end
    local last = row.cast
    if last and row.spell == spell then
        local elapsed = now - last.at
        if elapsed < 0.6 or (elapsed < 3 and castGUID and last.guid == castGUID) then return end
    end
    -- The interrupt credit can precede the Shout cast. Resolve only
    -- that credit, never a gap caused by hidden casts.
    local primary = member.primary.cast
    if spell.extra and primary and primary.unmatchedAt and now - primary.unmatchedAt < 0.6 then
        primary.unmatchedAt = nil
    end
    if row.spell ~= spell then
        row.knownID, row.status, row.native = nil, nil, nil
        row.petSlot, row.petBank = nil, nil
    end
    row.spell = spell
    if member.unit == "player" and not spell.pet and (row.knownID ~= id or row.status == "pending")
        and tracker.Known(id) == true then
        -- The cooldown update for a different spell or rank may already
        -- have arrived while we were still watching the previous one.
        row.knownID = id
        UpdatePlayer(row, "cast")
    end
    row.cast = {
        guid = castGUID, at = now,
        interrupted = member.interruptedAt and now - member.interruptedAt < 0.6,
    }
    -- SPELL_UPDATE_COOLDOWN can arrive on either side of the cast event.
    if row.status == "ready" then row.status = nil end
    row.excluded = false
    CheckCoverage(row)
    Draw()
end

local function LoseCoverage(row, spell)
    if row and row.cast and not row.cast.coverageLost and (not spell or row.spell == spell) then
        row.cast.coverageLost = true
        return row.cast.at + tracker.Duration(row.member, row.spell, row.cast.interrupted) <= GetTime()
    end
end

local function Cast(unit, castGUID, id)
    local spell = tracker.spells[id]
    if not spell and id then return end
    if not unit then
        -- The unit token itself can be restricted. Keep counting down,
        -- but any compatible observation may have missed a recast.
        local redraw = false
        for _, member in ipairs(roster) do
            if LoseCoverage(member.primary, spell) then redraw = true end
            if LoseCoverage(member.extra, spell) then redraw = true end
        end
        if redraw then Draw() end
        return
    end
    local owner = owners[unit]
    if not owner then return end
    local member = byGUID[GUID(owner)]
    if not member or member.unit ~= owner then return end
    local pet = owner ~= unit
    if pet and (not member.petGUID or GUID(unit) ~= member.petGUID) then return end
    if not spell then
        -- A hidden event might be another use. Never promote old observations.
        local redraw = LoseCoverage(member.primary)
        if LoseCoverage(member.extra) or redraw then Draw() end
        return
    end
    if spell.class ~= member.class or (pet and not spell.pet) then return end
    if spell.pet and (not member.petGUID or GUID(member.petUnit) ~= member.petGUID) then return end
    Remember(member, spell, id, castGUID, GetTime())
end

local function Interrupted(unit, source, member)
    member = member or byGUID[source]
    if not member or type(unit) ~= "string" or GUID(member.unit) ~= member.guid then return end
    if source ~= member.guid and GUID(member.petUnit) ~= source then return end
    if Plain(UnitCanAttack("player", unit)) ~= true then return end
    local now = GetTime()
    -- interruptedBy credits the source, but does not identify its ability.
    -- Only apply success-based reductions to a matching observed cast.
    member.interruptedAt = now
    local row = member.primary
    local extra = member.extra
    if extra and extra.cast and now - extra.cast.at < 0.6 then row = extra end
    if row.cast and now - row.cast.at < 0.6 and not row.cast.interrupted then
        row.cast.interrupted = true
        Draw()
    elseif row.cast and tracker.Status(row, now) == "likely" then
        -- Missing cast or a different interrupt. Retire the stale estimate.
        row.cast.unmatchedAt = now
        Draw()
    end
    if settings.enemyPlates and not preview and unit:match("^nameplate%d+$") then
        View.Credit(unit, member)
    end
end

local function Collect(previous, unit, petUnit)
    local guid = GUID(unit)
    if not guid or byGUID[guid] or Plain(UnitIsConnected(unit)) ~= true then return end
    local _, class = UnitClass(unit)
    class = Plain(class)
    local name, realm = UnitName(unit)
    name, realm = Plain(name), Plain(realm)
    if not class or not name then return end
    if realm and realm ~= "" then name = name .. "-" .. realm end
    local member = previous[guid]
    if not member or member.class ~= class then member = { guid = guid, class = class } end
    member.name, member.unit, member.petUnit = name, unit, petUnit
    member.dead = Plain(UnitIsDeadOrGhost(unit))
    local petGUID = class == "WARLOCK" and GUID(petUnit) or nil
    if petGUID ~= member.petGUID then
        if member.primary and member.primary.spell and member.primary.spell.pet then member.primary = nil end
        member.interruptedAt = nil
        member.petGUID = petGUID
    end
    UpdateMember(member)
    CheckCoverage(member.primary)
    CheckCoverage(member.extra)
    byGUID[guid] = member
    if petGUID then byGUID[petGUID] = member end
    roster[#roster + 1] = member
end

local baseEvents = { "PLAYER_ENTERING_WORLD", "GROUP_ROSTER_UPDATE", "ZONE_CHANGED_NEW_AREA" }
local liveEvents = {
    "SPELLS_CHANGED", "PLAYER_TALENT_UPDATE",
    "INSPECT_READY", "CHALLENGE_MODE_START", "CHALLENGE_MODE_RESET", "CHALLENGE_MODE_COMPLETED",
    "ADDON_RESTRICTION_STATE_CHANGED", "PLAYER_REGEN_ENABLED",
}
local unitOwnerEvents = {
    "UNIT_PET", "UNIT_CONNECTION", "UNIT_NAME_UPDATE", "UNIT_FLAGS",
    "PLAYER_SPECIALIZATION_CHANGED",
}

local function UnregisterUnitFrames()
    for i = 1, #units do
        local uf = unitFrames[i]
        if uf then uf:UnregisterAllEvents() end
    end
end

local function Subscribe()
    events:UnregisterAllEvents()
    UnregisterUnitFrames()
    if preview then events:RegisterEvent("PLAYER_REGEN_DISABLED") end
    if not settings or not settings.enabled then return end
    for _, event in ipairs(baseEvents) do events:RegisterEvent(event) end
    if not active then return end
    for _, event in ipairs(liveEvents) do events:RegisterEvent(event) end
    if interruptSub then
        -- Interrupt credit comes from enemy-unit casts whose unit tokens are arbitrary,
        -- so these two events must stay global while party interrupt tracking is live
        -- and reject non-party sources on the source GUID before touching unit APIs.
        events:RegisterEvent("UNIT_SPELLCAST_INTERRUPTED")
        events:RegisterEvent("UNIT_SPELLCAST_CHANNEL_STOP")
    end
    if settings.showPlayer then
        events:RegisterEvent("SPELL_UPDATE_COOLDOWN")
        events:RegisterEvent("PET_BAR_UPDATE_COOLDOWN")
    end
    -- Keep each party slot + pet pair on its own 2-token unit-event frame sharing
    -- one OnEvent handler for conservative cross-client RegisterUnitEvent scoping.
    local first = settings.showPlayer and 1 or 2
    for i = first, #units do
        local uf = unitFrames[i]
        if not uf then
            uf = CreateFrame("Frame")
            uf:SetScript("OnEvent", OnEvent)
            unitFrames[i] = uf
        end
        local u, p = units[i], pets[i]
        uf:RegisterUnitEvent("UNIT_SPELLCAST_SUCCEEDED", u, p)
        for _, event in ipairs(unitOwnerEvents) do
            uf:RegisterUnitEvent(event, u)
        end
    end
    if friendly or settings.enemyPlates then
        events:RegisterEvent("NAME_PLATE_UNIT_ADDED")
        events:RegisterEvent("NAME_PLATE_UNIT_REMOVED")
    end
end

local function Rebuild(reset, force)
    pendingRoster = false
    local previous = reset and {} or byGUID
    local wasActive, wasFriendly = active, friendly
    local wasShowPlayer, wasInterruptSub = showPlayerSub, interruptSub
    roster, byGUID = {}, {}
    local inInstance, kind = IsInInstance()
    active = settings and settings.enabled and IsInGroup() and not IsInRaid()
        and (not settings.dungeonsOnly or kind == "party")
        and (settings.showBars or settings.enemyPlates or (settings.friendlyPlates and not inInstance))
    friendly = active and settings.friendlyPlates and not inInstance
    if active then
        for i = settings.showPlayer and 1 or 2, #units do
            Collect(previous, units[i], pets[i])
        end
    end
    showPlayerSub = active and settings.showPlayer == true or false
    interruptSub = active and (settings.enemyPlates == true or #roster > 0) or false
    if force or active ~= wasActive or friendly ~= wasFriendly
        or showPlayerSub ~= wasShowPlayer or interruptSub ~= wasInterruptSub then
        if active and not wasActive and View.InvalidateSpellCache then
            View.InvalidateSpellCache()
        end
        Subscribe()
    end
    View.ClearPlates(active and settings.enemyPlates and not preview and byGUID)
    Draw()
    if friendly and not preview then View.ScanPlates(byGUID) end
end

local function QueueRoster()
    if pendingRoster then return end
    pendingRoster = true
    C_Timer.After(0, function()
        if pendingRoster then Rebuild() end
    end)
end

function tracker.Reset()
    -- A keystone start resets cooldowns but keeps the same party builds.
    for _, member in ipairs(roster) do ClearTimers(member) end
    View.ClearPlates()
    Rebuild()
end

function tracker.Refresh()
    local db = GetSettings()
    local changed = settings ~= db
    settings = db
    if changed then preview = nil end
    View.Configure(settings)
    Rebuild(changed, true)
end

function tracker.IsPreview(owner)
    return preview == owner
end

function tracker.Preview(enabled, owner)
    if enabled and InCombatLockdown() then return end
    if not enabled and preview ~= owner then return end
    preview = enabled and owner or nil
    Rebuild(false, true)
end

OnEvent = function(_, event, unit, castGUID, id, source)
    if event == "UNIT_SPELLCAST_SUCCEEDED" then
        if pendingRoster and tracker.spells[Plain(id)] then Rebuild() end
        Cast(Plain(unit), Plain(castGUID), Plain(id))
    elseif event == "UNIT_SPELLCAST_INTERRUPTED" or event == "UNIT_SPELLCAST_CHANNEL_STOP" then
        local src = Plain(source)
        local member = src and byGUID[src]
        if member then
            Interrupted(Plain(unit), src, member)
        end
    elseif event == "UNIT_FLAGS" then
        local member = Plain(unit) and byGUID[GUID(unit)]
        if member then
            local dead = Plain(UnitIsDeadOrGhost(unit))
            if member.dead ~= dead then
                member.dead = dead
                Draw()
            end
        end
    elseif event == "SPELL_UPDATE_COOLDOWN" or event == "PET_BAR_UPDATE_COOLDOWN" then
        local player = roster[1]
        if not player or player.unit ~= "player" then return end
        local spell, base = Plain(unit), Plain(castGUID)
        if event == "PET_BAR_UPDATE_COOLDOWN" and not player.petGUID then return end
        local changed = UpdatePlayer(player.primary, event, spell, base)
        if UpdatePlayer(player.extra, event, spell, base) or changed then Draw() end
    elseif event == "NAME_PLATE_UNIT_REMOVED" or event == "NAME_PLATE_UNIT_ADDED" then
        unit = Plain(unit)
        if not unit then
            View.ClearPlates()
            return
        end
        View.RemovePlate(unit)
        if event == "NAME_PLATE_UNIT_ADDED" and friendly and not preview then
            View.Attach(unit, byGUID[GUID(unit)])
        end
    elseif event == "INSPECT_READY" then
        local guid = Plain(unit)
        local member = byGUID[guid]
        if member and member.guid == guid and member.unit ~= "player"
            and GUID(member.unit) == member.guid and not InCombatLockdown() then
            local prevSpec = member.spec
            local prevMod = member.modifier
            local prevPrimary = member.primary
            local prevSpell = prevPrimary and prevPrimary.spell
            local prevExcluded = prevPrimary and prevPrimary.excluded
            UpdateMember(member, true)
            local curPrimary = member.primary
            if member.spec ~= prevSpec or member.modifier ~= prevMod
                or curPrimary ~= prevPrimary
                or (curPrimary and (curPrimary.spell ~= prevSpell or curPrimary.excluded ~= prevExcluded)) then
                Draw()
            end
        end
    elseif event == "PLAYER_SPECIALIZATION_CHANGED" then
        local member = Plain(unit) and byGUID[GUID(unit)]
        if member then
            ClearTimers(member)
            if member.unit ~= "player" then member.staleSpec = member.spec or member.staleSpec end
            member.spec, member.modifier = nil, nil
        end
        Rebuild()
    elseif event == "PLAYER_REGEN_DISABLED" then
        tracker.Preview(false, preview)
    elseif event == "PLAYER_ENTERING_WORLD" then
        Rebuild(true)
    elseif event == "SPELLS_CHANGED" then
        if View.InvalidateSpellCache then View.InvalidateSpellCache() end
        QueueRoster()
    elseif event:find("^CHALLENGE_MODE_") then
        tracker.Reset()
    else
        QueueRoster()
    end
end
events:SetScript("OnEvent", OnEvent)

ns.WhenLoggedIn(tracker.Refresh)
ns.Registry:Register("partyInterrupts", {
    refresh = tracker.Refresh, priority = 40, group = "trackers", importCategories = { "trackersTimers" },
})
