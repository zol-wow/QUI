local _, ns = ...
local Priority = {}
ns.QUI_GFDebuffPriority = Priority

local E = ns.AuraElements
local H = ns.Helpers
local IsSecretValue = H.IsSecretValue
local wipe, sort = wipe, table.sort

-- Native groups sort and cap each classification separately. Keep the same
-- order within a strip, then let later strips fill gaps from their own queues.
local sortMethods = {
    DEFAULT = "DefaultAuraCompare", EXPIRY = "ExpirationAuraCompare",
    EXPIRY_ONLY = "ExpirationOnlyAuraCompare", NAME = "NameAuraCompare",
    NAME_ONLY = "NameOnlyAuraCompare", IMPORTANT_ONLY = "ImportantOnlyAuraCompare",
    BIG_DEFENSIVE = "BigDefensiveAuraCompare", UF_DEBUFF = "UnitFrameDebuffComparator",
}
local function ByID(a, b) return a.auraInstanceID < b.auraInstanceID end
local function SampleImportant(a, b)
    if a.isPriorityAura ~= b.isPriorityAura then return a.isPriorityAura end
    return ByID(a, b)
end
local function Reverse(compare)
    return function(a, b) return compare(b, a) end
end

function Priority.Rank(e)
    local rank = e.debuffPriority
    if type(rank) == "number" and rank >= 0 and rank <= 4 and rank % 1 == 0 then return rank end
    return 4
end

local function Earlier(a, b)
    if a.rank == b.rank then return a.index < b.index end
    return a.rank < b.rank
end

-- Input is already scoped to a single unit, spec and role. Keep references
-- to the original ordinals so sorting never changes the native container pool.
function Priority.Compile(elements, unit)
    local plan = { claimed = {}, queue = {} }
    for i, element in ipairs(elements) do
        if element.mode == "filterStrip" and element.auraType == "HARMFUL"
            and element.enabled ~= false and Priority.Rank(element) > 0 then
            local filters = E.CompileFilters(element)
            if #filters == 0 then filters[1] = "HARMFUL" end
            for j, filter in ipairs(filters) do
                filters[j] = E.CanonicalizeFilterString(filter)
                if unit and not ns.AuraGlue.FilterStringUsable(unit, filters[j]) then return end
            end
            local method = sortMethods[element.sortRule]
            if unit and method and not (AuraUtil and AuraUtil[method]) then return end
            local compare = method and AuraUtil and AuraUtil[method] or ByID
            if not unit and method == "ImportantOnlyAuraCompare" then compare = SampleImportant end
            if method and method ~= "NameOnlyAuraCompare" and method ~= "ExpirationOnlyAuraCompare"
                and method ~= "ImportantOnlyAuraCompare" then plan.compareSource = true end
            local cap = tonumber(element.maxIcons) or 0
            plan[#plan + 1] = {
                index = i, element = element, rank = Priority.Rank(element),
                filters = filters, candidates = E.CompileCandidateFilters(element),
                compare = element.sortReverse and Reverse(compare) or compare,
                cap = cap > 0 and cap or 40, matches = {},
            }
            if element.nameplateOnly then plan.includeNameplate = true end
        end
    end
    if #plan == 0 then return end
    sort(plan, Earlier)
    return plan
end

-- Check all fields consumed by candidate matching, the native comparators
-- and icon rendering before admitting a record. Never use opaque IDs as keys.
local function Readable(data)
    if IsSecretValue(data) or type(data) ~= "table" or not H.CanAccessTable(data) then return false end
    return not H.HasSecretValue(data.auraInstanceID, data.spellId, data.dispelName,
        data.isBossAura, data.isFromPlayerOrPlayerPet, data.isTankRoleAura,
        data.isHealerRoleAura, data.isDPSRoleAura, data.isStealable, data.duration,
        data.expirationTime, data.timeMod, data.icon, data.applications, data.name,
        data.sourceUnit, data.canApplyAura, data.isPriorityAura, data.debuffType,
        data.isHelpful, data.isHarmful)
        and type(data.auraInstanceID) == "number" and data.icon ~= nil
end

local function Candidate(unit, data, cf, preview)
    if not cf then return true end
    local sid, school = data.spellId, data.dispelName
    if cf.includeSpellIDs or cf.excludeSpellIDs then
        if not sid then return nil end
        -- Follow the native identity policy on friendly units, including
        -- never-secret exceptions. An unobservable verdict defers the plan.
        local allowed = true
        if not preview then
            local util = _G.AuraContainerUtil
            local canApply = util and util.CanApplyIdentityCandidateFilters
            if not canApply then return nil end
            local ok, value = ns.SafeCall("secret-probe", canApply, unit, data)
            if not ok or IsSecretValue(value) or value == nil then return nil end
            allowed = value
        end
        if allowed and cf.excludeSpellIDs and cf.excludeSpellIDs[sid] then return false end
        if cf.includeSpellIDs and (not allowed or not cf.includeSpellIDs[sid]) then return false end
    end
    if cf.includeDispelTypes and not cf.includeDispelTypes[school] then return false end
    if cf.excludeDispelTypes and cf.excludeDispelTypes[school] then return false end
    if cf.isBossAura and not data.isBossAura then return false end
    if cf.isStealable and not data.isStealable then return false end
    if cf.isFromPlayerOrPlayerPet ~= nil and data.isFromPlayerOrPlayerPet ~= cf.isFromPlayerOrPlayerPet then
        return false
    end
    if cf.maxDuration and (not data.duration or data.duration <= 0 or data.duration > cf.maxDuration) then
        return false
    end
    local role = data.isTankRoleAura or data.isHealerRoleAura or data.isDPSRoleAura
    if cf.isRoleAura and not role then return false end
    if cf.isBossOrRoleAura and not (data.isBossAura or role) then return false end
    if cf.isPriorityAura then
        if preview then return data.isPriorityAura == true end
        if not (sid and AuraUtil and AuraUtil.IsPriorityDebuff) then return nil end
        local ok, priority = ns.SafeCall("secret-probe", AuraUtil.IsPriorityDebuff, sid)
        if not ok or IsSecretValue(priority) or priority == nil then return nil end
        return priority == true
    end
    return true
end

local function InFilter(unit, data, filter, expanded)
    if filter == "HARMFUL" and not expanded then return true end
    local probe = C_UnitAuras and C_UnitAuras.IsAuraFilteredOutByInstanceID
    if not probe then return nil end
    local ok, out = ns.SafeCall("secret-probe", probe, unit, data.auraInstanceID, filter)
    if not ok or IsSecretValue(out) or out == nil then return nil end
    return out == false
end

-- Return false for the entire family on uncertainty. A partial selection
-- could otherwise suppress an aura in a strip that can still display it.
function Priority.Assign(plan, debuffs, unit, sampleFilter)
    local claimed, queue = plan.claimed, plan.queue
    wipe(claimed)
    local test = sampleFilter or InFilter
    for i = 1, #debuffs do
        local data = debuffs[i]
        if not Readable(data) then return false end
        -- Some native sort methods compare the caster with the player.
        if plan.compareSource and data.sourceUnit then
            local ok, same = ns.SafeCall("secret-probe", UnitIsUnit, "player", data.sourceUnit)
            if not ok or IsSecretValue(same) or same == nil then return false end
        end
    end
    for _, strip in ipairs(plan) do
        local matches, cf = strip.matches, strip.candidates
        wipe(matches)
        strip.custom = false
        for _, filter in ipairs(strip.filters) do
            wipe(queue)
            for i = 1, #debuffs do
                local data = debuffs[i]
                local eligible = Candidate(unit, data, cf, sampleFilter)
                if eligible == nil then return false end
                if eligible then
                    local hit = test(unit, data, filter, plan.includeNameplate)
                    if hit == nil then return false end
                    if hit then queue[#queue + 1] = data end
                end
            end
            if #queue > 1 then sort(queue, strip.compare) end
            local remaining = strip.cap
            for _, data in ipairs(queue) do
                local id = data.auraInstanceID
                if claimed[id] then
                    strip.custom = true
                else
                    claimed[id] = true
                    matches[#matches + 1] = data
                    remaining = remaining - 1
                    if remaining <= 0 then break end
                end
            end
        end
    end
    return true
end

-- Leave native strips in charge unless the selected set differs. On a
-- restriction transition restore the original independent filters immediately.
-- Both clients lack an instance exclusion filter for custom aura groups.
function Priority.Restore(frame)
    local plan = frame._quiDebuffPriority
    if not plan or #plan < 2 then return end
    for _, strip in ipairs(plan) do
        if strip.drawn then
            ns.QUI_GroupFrameAuraRender:Release(frame, strip.element.id)
            strip.drawn = nil
            strip.container:Show()
        end
        wipe(strip.matches)
    end
    wipe(plan.queue)
    wipe(plan.claimed)
end

function Priority.Update(frame, unit, cache)
    local plan = frame._quiDebuffPriority
    if not plan or #plan < 2 then return end
    if ns.AuraGlue.AurasAreSecret() or plan.unit ~= unit or not cache or not cache.hasFullScan
        or cache.incompleteDebuffs or not H.SafeValue(UnitIsConnected(unit), false) then
        return Priority.Restore(frame)
    end
    local debuffs = cache.debuffs
    if plan.includeNameplate then
        local ok, list = ns.SafeCall("secret-probe", C_UnitAuras.GetUnitAuras,
            unit, "HARMFUL|INCLUDE_NAME_PLATE_ONLY")
        if not ok or IsSecretValue(list) or type(list) ~= "table" or not H.CanAccessTable(list) then
            return Priority.Restore(frame)
        end
        debuffs = list
    end
    local ok, complete = ns.SafeCall("secret-probe", Priority.Assign, plan, debuffs, unit)
    if not ok or not complete then return Priority.Restore(frame) end
    local render = ns.QUI_GroupFrameAuraRender
    for _, strip in ipairs(plan) do
        if strip.custom then
            local drawn = ns.SafeCall("bulkhead", render.Dispatch, render, frame, strip.element, strip.matches)
            if not drawn then
                render:Release(frame, strip.element.id)
                return Priority.Restore(frame)
            end
            if not strip.drawn then strip.container:Hide() end
            strip.drawn = true
        elseif strip.drawn then
            render:Release(frame, strip.element.id)
            strip.container:Show()
            strip.drawn = nil
        end
    end
end

-- Both previews share one synthetic pool so changing a rank or a cap moves
-- the same recognizable icons between strips without querying a live unit.
local samples = {
    { icon = 136207, dispelName = "Magic", isBossAura = true, RAID = true, IMPORTANT = true },
    { icon = 136130, dispelName = "Curse", RAID = true, CROWD_CONTROL = true },
    { icon = 136067, dispelName = "Magic", RAID = true },
    { icon = 135813, dispelName = "Poison", isBossAura = true, isTankRoleAura = true },
    { icon = 136118, dispelName = "Disease", CROWD_CONTROL = true },
    { icon = 136182, dispelName = "Bleed", isFromPlayerOrPlayerPet = true },
    { icon = 136145 },
}
for i, data in ipairs(samples) do
    data.auraInstanceID, data.spellId = i, 3000 + i
    data.name, data.duration, data.expirationTime = "Sample " .. i, 5 + i, 30 - i
    data.isPriorityAura = data.IMPORTANT == true
    data.isFromPlayerOrPlayerPet = data.isFromPlayerOrPlayerPet == true
    data.PLAYER = data.isFromPlayerOrPlayerPet
    data.DISPELLABLE = data.dispelName and data.dispelName ~= "Bleed"
    data.RAID_PLAYER_DISPELLABLE = data.DISPELLABLE
end

local function SampleFilter(_, data, filter)
    for token in filter:gmatch("[^| ]+") do
        if token ~= "HARMFUL" and token ~= "INCLUDE_NAME_PLATE_ONLY" then
            local exclude = token:sub(1, 1) == "!"
            local present = data[exclude and token:sub(2) or token] == true
            if present == exclude then return false end
        end
    end
    return true
end

function Priority.Preview(elements)
    local plan = Priority.Compile(elements)
    if not plan or not Priority.Assign(plan, samples, nil, SampleFilter) then return end
    local out = {}
    for _, strip in ipairs(plan) do out[strip.element] = strip.matches end
    return out
end
