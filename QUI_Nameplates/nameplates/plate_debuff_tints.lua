local ADDON_NAME, ns = ...
local NP = ns.QUI_Nameplates
local E = ns.AuraElements
local T = {}
NP.DebuffTints = T

local IsSecretValue = ns.Helpers.IsSecretValue
local FILTER = "HARMFUL|INCLUDE_NAME_PLATE_ONLY"
local PLAYER_FILTER = FILTER .. "|PLAYER"
local HELPFUL_FILTER = "HELPFUL|INCLUDE_NAME_PLATE_ONLY"

local function IsDebuffTint(element)
    return element.mode == "tracked" and element.displayType == "healthTint"
        and element.auraType == "HARMFUL" and element.enabled ~= false
end

local function Priority(element)
    local cfg = element.healthTint
    local n = type(cfg) == "table" and cfg.priority
    return type(n) == "number" and math.min(5, math.max(0, math.floor(n))) or 0
end

local function NewFilter(mine)
    return { filter = mine and PLAYER_FILTER or FILTER, candidates = { includeSpellIDs = {} } }
end

-- One native filter per required active spell for All, one union per caster
-- policy for Any. Alternatives for the same ability always share a filter.
local function Compile(element, index)
    local cfg = type(element.healthTint) == "table" and element.healthTint or {}
    local all = cfg.match == "all"
    local missing = type(cfg.missing) == "table" and cfg.missing or nil
    local rule = { element = element, index = index, priority = Priority(element),
        all = all, active = {}, missing = {} }
    local unions, seen = {}, {}
    if type(element.spells) ~= "table" then return end
    if element.onlyMineSpells ~= nil and type(element.onlyMineSpells) ~= "table" then return end
    for _, id in ipairs(element.spells) do
        if type(id) ~= "number" or id <= 0 or id % 1 ~= 0 then return end
        if not seen[id] then
            seen[id] = true
            local ids = E.TrackedSpellCandidates(id)
            if not next(ids) then return end
            local mine = E.EffectiveOnlyMine(element, id) == true
            if missing and missing[id] == true then
                rule.missing[#rule.missing + 1] = { ids = ids, mine = mine }
            else
                local slot = not all and unions[mine]
                if not slot then
                    slot = NewFilter(mine)
                    rule.active[#rule.active + 1] = slot
                    unions[mine] = slot
                end
                for candidate in pairs(ids) do slot.candidates.includeSpellIDs[candidate] = true end
            end
        end
    end
    if next(seen) then return rule end
end

local function HigherPriority(a, b)
    if a.priority == b.priority then return a.index < b.index end
    return a.priority > b.priority
end

local function InitButton(button)
    button:SetSize(1, 1)
    button:EnableMouse(false)
    if button.SetMouseClickEnabled then button:SetMouseClickEnabled(false) end
end

-- Keep the common case to one slot. AuraButtons cannot change parent and
-- become inaccessible after initialization during restrictions. Only style
-- our own scriptless art frame when a plate is reused.
local function BindSlot(display, spec, bar)
    local container = display.container
    if display.art then
        container:SetAuraSlotFilterString("debuff", spec.filter)
        container:SetAuraSlotCandidateFilters("debuff", spec.candidates)
        return
    end
    container:SetPoint("CENTER", bar)
    container:AddAuraSlot("debuff", spec.filter, {
        candidateFilters = spec.candidates,
        initializeFrame = function(button)
            InitButton(button)
            button:SetPoint("CENTER")
            display.art = CreateFrame("Frame", nil, button)
            display.art:SetAllPoints(bar)
        end,
    })
end

-- Native flow layout skips empty groups. Each matching filter adds exactly
-- one row, regardless of how many applications or aliases match. Clip one
-- tint to that layout, with the bar in row 1 for Any or the last row for
-- All. No button visibility or secret layout dimensions enter Lua.
local function BindGroups(display, rule, plate)
    local container = display.container
    local health = NP.GetTypeSettings(plate).health or {}
    -- Leave room for pixel rounding and the empty layout's 1x1 minimum.
    local pad = 4
    local width = ns.Addon:Pixels(health.width or 210) + 2 * pad
    local height = ns.Addon:Pixels(health.height or 24) + 2 * pad
    local row = rule.all and #rule.active or 1
    container:ClearAllPoints()
    container:SetPoint("TOPLEFT", plate.healthBar, "TOPLEFT", -pad, pad + (row - 1) * height)
    local layout = { elementWidth = width, elementHeight = height, forceNewLine = true }
    for i, spec in ipairs(rule.active) do
        local key = "debuff" .. i
        if i > display.count then
            container:AddAuraGroup(key, spec.filter, {
                maxFrameCount = 1, candidateFilters = spec.candidates,
                initializeFrame = InitButton, layout = layout,
            })
            display.count = i
        else
            container:SetAuraGroupFilterString(key, spec.filter)
            container:SetAuraGroupCandidateFilters(key, spec.candidates)
            container:SetAuraGroupLayout(key, layout)
            container:SetAuraGroupEnabled(key, true)
        end
    end
    for i = #rule.active + 1, display.count do container:SetAuraGroupEnabled("debuff" .. i, false) end
    if not display.art then
        container:SetClipsChildren(true)
        display.art = CreateFrame("Frame", nil, container, "DisableUntrustedLayoutScriptsTemplate")
        display.art:SetAllPoints(plate.healthBar)
    end
end

local function BindActive(plate, rule, pool, index)
    local display = pool[index]
    if not display then
        local container = CreateFrame("AuraContainer", nil, plate, "CustomAuraContainerTemplate")
        container:Hide()
        container:SetSize(1, 1)
        display = { container = container, count = 0 }
        pool[index] = display
    end
    local container = display.container
    container:SetUnit(plate.unit)
    if #rule.active == 1 then
        BindSlot(display, rule.active[1], plate.healthBar)
    else
        BindGroups(display, rule, plate)
    end
    NP.Auras.StyleTint(display.art, plate, rule.element, rule.level)
    container:SetEnabled(true)
    rule.container = container
end

local function Readable(value)
    return not IsSecretValue(value) and type(value) == "table" and (not canaccesstable or canaccesstable(value))
end

local function ValidID(value)
    return not IsSecretValue(value) and type(value) == "number" and value > 0
end

local function PlainTrue(value)
    return not IsSecretValue(value) and value == true
end

local function PlainFalse(value)
    return not IsSecretValue(value) and value == false
end

-- A nil single-spell lookup can also mean hidden data. Only a complete,
-- readable list from a live unit can establish absence. Unknown ownership
-- never establishes the absence of the player's copy.
local function ReadSnapshot(state, unit)
    local auras = C_UnitAuras.GetUnitAuras(unit, FILTER)
    if not Readable(auras) then return false end
    wipe(state.instances)
    wipe(state.present)
    wipe(state.mine)
    local n, count = #auras, 0
    for index, aura in pairs(auras) do
        if not ValidID(index) or index > n or not Readable(aura) then return false end
        count = count + 1
        local id, instance = aura.spellId, aura.auraInstanceID
        if IsSecretValue(id) or IsSecretValue(instance) then
            return false -- @secret-policy: reject-secret-ids — incomplete scans cannot establish absence
        end
        if type(id) ~= "number" or id <= 0 or type(instance) ~= "number" or instance <= 0 then return false end
        if state.instances[instance] ~= nil then return false end
        local filter = state.watched[id]
        state.instances[instance] = filter ~= nil
        if filter then
            state.present[id] = true
            -- isFromPlayerOrPlayerPet includes other players. Use the same
            -- ownership test as the native active filter, per application.
            if filter == PLAYER_FILTER and not state.mine[id] then
                if not C_UnitAuras.IsAuraFilteredOutByInstanceID then return false end
                local excluded = C_UnitAuras.IsAuraFilteredOutByInstanceID(unit, instance, PLAYER_FILTER)
                if IsSecretValue(excluded) or type(excluded) ~= "boolean" then return false end
                if not excluded then state.mine[id] = true end
            end
        end
    end
    return count == n
end

-- Deltas only invalidate the snapshot. True requests a fresh read, false
-- keeps a known result, and nil withdraws it until data is readable again.
local function Relevant(state, info)
    if IsSecretValue(info) then return nil end -- @secret-policy: reject-secret-value — withdraw missing tints
    if info == nil then return true end
    if not Readable(info) or IsSecretValue(info.isFullUpdate) then return nil end
    if info.isFullUpdate then return true end
    local added, updated, removed = info.addedAuras, info.updatedAuraInstanceIDs, info.removedAuraInstanceIDs
    if IsSecretValue(added) or IsSecretValue(updated) or IsSecretValue(removed) then
        return nil -- @secret-policy: reject-secret-value — a partial delta cannot certify absence
    end
    local dirty = not state.valid
    if added then
        if not Readable(added) then return nil end
        for i = 1, #added do
            local aura = added[i]
            if not Readable(aura) or not ValidID(aura.spellId) then return nil end
            if state.watched[aura.spellId] then dirty = true end
        end
    end
    if removed then
        if not Readable(removed) then return nil end
        for i = 1, #removed do
            local id = removed[i]
            if not ValidID(id) then return nil end
            if state.instances[id] then dirty = true end
        end
    end
    if updated then
        if not Readable(updated) then return nil end
        for i = 1, #updated do
            local id = updated[i]
            if not ValidID(id) then return nil end
            local watched = state.instances[id]
            if watched then
                dirty = true
            elseif watched == nil and not dirty then
                -- Buffs never enter the harmful snapshot. Skip the full
                -- scan only when the client confirms a helpful aura.
                local filtered = C_UnitAuras.IsAuraFilteredOutByInstanceID
                dirty = not filtered or not PlainFalse(filtered(state.unit, id, HELPFUL_FILTER))
            end
        end
    end
    return dirty
end

local function RefreshSnapshot(state, unit, info)
    if not (C_Secrets and C_Secrets.ShouldAurasBeSecret and C_Secrets.ShouldSpellAuraBeSecret
        and C_UnitAuras and C_UnitAuras.GetUnitAuras and C_UnitAuras.AuraIsPrivate
        and C_Spell and C_Spell.DoesSpellExist) then return false end
    if not PlainFalse(C_Secrets.ShouldAurasBeSecret()) or not PlainTrue(UnitExists(unit))
        or not PlainTrue(UnitIsVisible(unit)) or not PlainFalse(UnitIsDeadOrGhost(unit)) then return false end
    if state.plate.npBase then
        local base = C_NamePlate.GetNamePlateForUnit(unit)
        if IsSecretValue(base) or base ~= state.plate.npBase then return false end
    end
    local dirty = Relevant(state, info)
    if dirty == nil then return false end
    if not dirty then return nil end
    return ReadSnapshot(state, unit)
end

local function IsMissing(state, condition)
    local present = condition.mine and state.mine or state.present
    for id in pairs(condition.ids) do
        if present[id] or not PlainTrue(C_Spell.DoesSpellExist(id))
            or not PlainFalse(C_UnitAuras.AuraIsPrivate(id))
            or not PlainFalse(C_Secrets.ShouldSpellAuraBeSecret(id)) then return false end
    end
    return true
end

local function MatchMissing(state, rule)
    if not state.valid then return false end
    for i = 1, #rule.missing do
        local missing = IsMissing(state, rule.missing[i])
        if rule.all and not missing then return false end
        if not rule.all and missing then return true end
    end
    return rule.all
end

local function SetActiveEnabled(rule, enabled)
    local container = rule.container
    if not container or rule.activeEnabled == enabled then return end
    -- Hiding the container defers its rebuild until the next visible
    -- OnUpdate. Retire the slot assignment or collapse the clipping area
    -- immediately so reopening it can't reveal the previous match.
    if #rule.active == 1 then
        container:SetAuraSlotEnabled("debuff", enabled)
    elseif not enabled then
        container:SetSize(1, 1)
    end
    container:SetShown(enabled)
    rule.activeEnabled = enabled
end

local function ShowRule(rule, missing)
    -- All needs the missing checks to pass before exposing active art.
    -- Any already paints a full cover when a missing check passes.
    SetActiveEnabled(rule, #rule.missing == 0 or (rule.all == missing))
    if rule.cover then rule.cover:SetShown(missing) end
end

local function Update(state, info, blocked)
    local ok, valid = false, false
    if not blocked then
        ok, valid = ns.SafeCall("secret-probe", RefreshSnapshot, state, state.unit, info)
    end
    if ok and valid == nil then return end
    if not (ok and valid) and state.valid == false then return end
    state.valid = ok and valid == true
    for i = 1, #state.rules do
        local rule = state.rules[i]
        if #rule.missing > 0 then
            local matched, missing = ns.SafeCall("park-fail-closed", MatchMissing, state, rule)
            ShowRule(rule, matched and missing == true)
        end
    end
end

local function OnEvent(frame, event, unit, info)
    local state = frame.state
    if not state.unit or state.plate.unit ~= state.unit then return end
    if event == "ADDON_RESTRICTION_STATE_CHANGED" then
        -- Activating fires BEFORE the predicates change. Clear immediately,
        -- then sample after dispatch, including on clients lifting a restriction.
        state.rechecking = true
        Update(state, nil, true)
        frame:Show()
    elseif state.rechecking then
        return
    elseif IsSecretValue(unit) then
        Update(state, nil, true)
    elseif unit == state.unit then
        if event == "UNIT_AURA" then Update(state, info) else Update(state) end
    end
end

local function AfterRestriction(frame)
    frame:Hide()
    local state = frame.state
    state.rechecking = nil
    if state.unit and state.plate.unit == state.unit then Update(state) end
end

function T.Clear(plate)
    local state = plate and plate.npDebuffTints
    if not state or not state.unit then return end
    state.unit, state.valid, state.rechecking = nil, false, nil
    if state.events then
        state.events:UnregisterAllEvents()
        state.events:Hide()
    end
    for i = 1, #state.rules do
        local rule = state.rules[i]
        SetActiveEnabled(rule, false)
        if rule.container then rule.container:SetEnabled(false) end
    end
    for i = 1, #state.covers do state.covers[i]:Hide() end
    if state.oldTextLevel then
        plate.npTextCarrier:SetFrameLevel(state.oldTextLevel)
        state.oldTextLevel = nil
    end
    wipe(state.instances)
    wipe(state.present)
    wipe(state.mine)
    wipe(state.rules)
    wipe(state.watched)
end

local function WatchMissing(state)
    if not state.events then
        local events = CreateFrame("Frame")
        events:Hide()
        events.state = state
        events:SetScript("OnEvent", OnEvent)
        events:SetScript("OnUpdate", AfterRestriction)
        state.events = events
    end
    state.events:RegisterUnitEvent("UNIT_AURA", state.unit)
    state.events:RegisterUnitEvent("UNIT_FLAGS", state.unit)
    state.events:RegisterEvent("ADDON_RESTRICTION_STATE_CHANGED")
    Update(state)
end

function T.Apply(plate, elements)
    T.Clear(plate)
    local state = plate.npDebuffTints
    -- Even a single default tint needs the nameplate-only filter and plate
    -- alpha. ResolveElements returns a fresh list, so remove all debuff
    -- tints from the shared feeder pass without touching the profile.
    for i = #elements, 1, -1 do
        local element = elements[i]
        if IsDebuffTint(element) then
            if not state then
                state = { plate = plate, rules = {}, watched = {}, instances = {}, present = {}, mine = {},
                    slots = {}, groups = {}, covers = {} }
                plate.npDebuffTints = state
            end
            local rule = Compile(element, i)
            if rule then state.rules[#state.rules + 1] = rule end
            table.remove(elements, i)
        end
    end
    if not state or #state.rules == 0 then return end
    state.unit = plate.unit
    table.sort(state.rules, HigherPriority)

    -- Keep text above even a long list of overlapping tint rules.
    if #state.rules >= 10 and plate.npTextCarrier then
        state.oldTextLevel = plate.npTextCarrier:GetFrameLevel()
        plate.npTextCarrier:SetFrameLevel(plate.healthBar:GetFrameLevel() + #state.rules + 1)
    end
    local nSlots, nGroups, nCovers = 0, 0, 0
    local incomplete = false
    for i, rule in ipairs(state.rules) do
        rule.level = #state.rules - i + 1
        local pool, index
        if #rule.active == 1 then
            nSlots = nSlots + 1
            pool, index = state.slots, nSlots
        elseif #rule.active > 1 then
            nGroups = nGroups + 1
            pool, index = state.groups, nGroups
        end
        -- A failed binding stays hidden. Let the ordinary aura pass and
        -- any other plates in the deferred update finish independently.
        if pool and not ns.SafeCall("best-effort-style", BindActive, plate, rule, pool, index) then
            incomplete = true
        end
        if #rule.missing > 0 then
            for _, condition in ipairs(rule.missing) do
                for id in pairs(condition.ids) do
                    state.watched[id] = condition.mine and PLAYER_FILTER or state.watched[id] or FILTER
                end
            end
            if not rule.all or #rule.active == 0 then
                nCovers = nCovers + 1
                local cover = state.covers[nCovers] or CreateFrame("Frame", nil, plate)
                state.covers[nCovers] = cover
                cover:SetAllPoints(plate.healthBar)
                NP.Auras.StyleTint(cover, plate, rule.element, rule.level)
                rule.cover = cover
            end
        end
        ShowRule(rule, false)
    end
    if next(state.watched) then WatchMissing(state) end
    if incomplete and (InCombatLockdown() or ns.AuraGlue.AurasAreSecret()) then
        ns.AuraGlue.QueueRegenWork(plate, NP.Auras.ApplyAppearance)
    end
end

function T.Preview(plate, elements)
    local best
    for _, element in ipairs(elements) do
        if IsDebuffTint(element) and type(element.spells) == "table" and #element.spells > 0
            and (not best or Priority(element) > Priority(best)) then best = element end
    end
    local cover = plate.npDebuffTintPreview
    if best then
        cover = cover or CreateFrame("Frame", nil, plate)
        plate.npDebuffTintPreview = cover
        cover:SetAllPoints(plate.healthBar)
        NP.Auras.StyleTint(cover, plate, best, 1)
        cover:Show()
    elseif cover then
        cover:Hide()
    end
end
