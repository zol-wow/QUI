local ADDON_NAME, ns = ...
local NP = ns.QUI_Nameplates
local E = ns.AuraElements
local T = {}
NP.DebuffTints = T

local IsSecretValue = ns.Helpers.IsSecretValue
local FILTER = "HARMFUL|INCLUDE_NAME_PLATE_ONLY"
local PLAYER_FILTER = FILTER .. "|PLAYER"

local function IsDebuffTint(element)
    return element.mode == "tracked" and element.displayType == "healthTint"
        and element.auraType == "HARMFUL" and element.enabled ~= false
end

local function Priority(element)
    local cfg = element.healthTint
    local n = type(cfg) == "table" and cfg.priority
    return type(n) == "number" and math.min(5, math.max(0, math.floor(n))) or 0
end

-- A single ordinary union stays on the shared feeder path, including
-- profiles opened in the editor and saved with the default choices.
local function NeedsConditions(element)
    local cfg = element.healthTint
    if type(cfg) == "table" and (cfg.match == "all" or Priority(element) > 0
        or (type(cfg.missing) == "table" and next(cfg.missing))) then return true end
    return type(element.onlyMineSpells) == "table" and next(element.onlyMineSpells) ~= nil
end

local function NewFilter(mine)
    local candidates = { includeSpellIDs = {} }
    if mine then candidates.isFromPlayerOrPlayerPet = true end
    return { filter = mine and PLAYER_FILTER or FILTER, candidates = candidates }
end

-- One native slot per required active spell for All, one union per caster
-- policy for Any. Alternatives for the SAME ability always share one slot.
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

-- Only plain, scriptless art lives under the native buttons. A child frame
-- provides the next attachment point so the next initializer never needs
-- to operate on an already restricted button. The engine is the sole owner
-- of each button's visibility.
local function PrepareSlot(frame, slot, parent, plate, rule, last)
    if not slot.ready then
        if parent then frame:SetParent(parent) end
        frame:SetSize(1, 1)
        frame:SetPoint("CENTER")
        frame:EnableMouse(false)
        if frame.SetMouseClickEnabled then frame:SetMouseClickEnabled(false) end
        slot.ready = true
    end
    if last then
        NP.Auras.StyleTint(frame, plate, rule.element, rule.level)
    else
        if frame._quiFeederTint then frame._quiFeederTint:Hide() end
        if not slot.link then
            slot.link = CreateFrame("Frame", nil, frame)
            slot.link:SetAllPoints(frame)
        end
    end
end

local function BindActive(plate, rule, chain, first, count)
    local container = chain.container
    if not container then
        container = CreateFrame("AuraContainer", nil, plate, "CustomAuraContainerTemplate")
        chain.container = container
        container:SetSize(1, 1)
        container:SetPoint("CENTER", plate.healthBar)
    end
    container:Hide()
    local restricted = ns.AuraGlue.AurasAreSecret()
    if restricted and #chain > 0 and (chain.count ~= count or chain.element ~= rule.element
        or chain.generation ~= NP.appearanceGen or chain.level ~= rule.level) then
        -- A recycled plate may need different art. Don't display its former
        -- tint or touch its restricted slot subtree while waiting to restyle.
        return false
    end
    container:SetUnit(plate.unit)
    local parent
    for i = 1, count do
        local spec = rule.active[first + i - 1]
        local slot = chain[i]
        if not slot then
            slot = { key = "debuff" .. i }
            slot.frame = container:AddAuraSlot(slot.key, spec.filter, {
                candidateFilters = spec.candidates,
                initializeFrame = function(frame)
                    PrepareSlot(frame, slot, parent, plate, rule, i == count)
                end,
            })
            chain[i] = slot
        else
            container:SetAuraSlotFilterString(slot.key, spec.filter)
            container:SetAuraSlotCandidateFilters(slot.key, spec.candidates)
            container:SetAuraSlotEnabled(slot.key, true)
            if not restricted then PrepareSlot(slot.frame, slot, parent, plate, rule, i == count) end
        end
        if not slot.ready or (i < count and not slot.link) then return false end
        parent = slot.link
    end
    for i = count + 1, #chain do container:SetAuraSlotEnabled(chain[i].key, false) end
    chain.count, chain.element, chain.level, chain.generation = count, rule.element, rule.level, NP.appearanceGen
    container:SetEnabled(true)
    return true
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
        state.instances[instance] = state.watched[id] == true
        if state.watched[id] then
            state.present[id] = true
            local own = aura.isFromPlayerOrPlayerPet
            if IsSecretValue(own) then
                return false -- @secret-policy: reject-secret-value — unobservable caster
            end
            if type(own) ~= "boolean" then return false end
            if own then state.mine[id] = true end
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
            if state.instances[id] ~= false then dirty = true end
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

local function ShowRule(rule, missing)
    -- All needs the missing checks to pass before exposing the active
    -- slots. Any already paints a full cover when a missing check passes.
    local showActive = #rule.missing == 0 or (rule.all == missing)
    for i = 1, #rule.chains do
        rule.chains[i].container:SetShown(showActive)
    end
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
    for i = 1, #state.chains do
        local c = state.chains[i].container
        if c then
            c:Hide()
            c:SetEnabled(false)
        end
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
    local found, advanced = false, false
    for i = 1, #elements do
        local element = elements[i]
        if IsDebuffTint(element) then
            -- Multiple tints need a stable draw order even when priorities tie.
            if found or NeedsConditions(element) then advanced = true break end
            found = true
        end
    end
    if not advanced then return end

    local state = plate.npDebuffTints
    if not state then
        state = { plate = plate, rules = {}, watched = {}, instances = {}, present = {}, mine = {},
            chains = {}, covers = {} }
        plate.npDebuffTints = state
    end
    state.unit = plate.unit
    -- ResolveElements returns a fresh list. Remove only the debuff tints
    -- handled here so a second, unconditional union cannot paint over them.
    for i = #elements, 1, -1 do
        local element = elements[i]
        if IsDebuffTint(element) then
            local rule = Compile(element, i)
            if rule then state.rules[#state.rules + 1] = rule end
            table.remove(elements, i)
        end
    end
    table.sort(state.rules, HigherPriority)

    -- Keep text above even a long list of overlapping tint rules.
    if #state.rules >= 10 and plate.npTextCarrier then
        state.oldTextLevel = plate.npTextCarrier:GetFrameLevel()
        plate.npTextCarrier:SetFrameLevel(plate.healthBar:GetFrameLevel() + #state.rules + 1)
    end
    local nChains, nCovers, incomplete = 0, 0, false
    for i, rule in ipairs(state.rules) do
        rule.level = #state.rules - i + 1
        rule.chains = {}
        local count = rule.all and #rule.active or 1
        for first = 1, #rule.active, math.max(1, count) do
            nChains = nChains + 1
            local chain = state.chains[nChains] or {}
            state.chains[nChains] = chain
            if BindActive(plate, rule, chain, first, count) then
                rule.chains[#rule.chains + 1] = chain
            else
                incomplete = true
            end
        end
        if #rule.missing > 0 then
            for _, condition in ipairs(rule.missing) do
                for id in pairs(condition.ids) do state.watched[id] = true end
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
