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
            if method == "ImportantOnlyAuraCompare" then
                if unit then plan.compareImportance = true else compare = SampleImportant end
            elseif method and method ~= "NameOnlyAuraCompare" and method ~= "ExpirationOnlyAuraCompare" then
                plan.compareSource = true
            end
            local cap = tonumber(element.maxIcons) or 0
            local candidates = E.CompileCandidateFilters(element)
            if candidates and (candidates.includeSpellIDs or candidates.excludeSpellIDs) then
                plan.identity = plan.identity or {}
            end
            plan[#plan + 1] = {
                index = i, element = element, rank = Priority.Rank(element),
                filters = filters, candidates = candidates,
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
    if IsSecretValue(data.isPrivate) or data.isPrivate then return false end
    return not H.HasSecretValue(data.auraInstanceID, data.spellId, data.dispelName,
        data.isBossAura, data.isFromPlayerOrPlayerPet, data.isTankRoleAura,
        data.isHealerRoleAura, data.isDPSRoleAura, data.isStealable, data.duration,
        data.expirationTime, data.timeMod, data.icon, data.applications, data.name,
        data.sourceUnit, data.canApplyAura, data.isPriorityAura, data.debuffType,
        data.isHelpful, data.isHarmful)
        and type(data.auraInstanceID) == "number" and data.icon ~= nil
end

-- Only harmful groups participate. Friendly targets permit exact matches
-- solely for never-secret spells, even when the aura is readable right now.
local function CanAssist(unit)
    if not UnitCanAssist then return nil end
    local ok, assist = ns.SafeCall("secret-probe", UnitCanAssist, "player", unit, true, true)
    if not ok or IsSecretValue(assist) or type(assist) ~= "boolean" then return nil end
    return assist
end

local function CanMatchSpell(plan, unit, sid)
    local allowed = plan.identity[sid]
    if allowed ~= nil then return allowed end
    local probe = C_Secrets and C_Secrets.GetSpellAuraSecrecy
    local never = Enum and Enum.SecrecyLevel and Enum.SecrecyLevel.NeverSecret
    if not probe or never == nil then return nil end
    local ok, level = ns.SafeCall("secret-probe", probe, sid)
    if not ok or IsSecretValue(level) or type(level) ~= "number" then return nil end
    if level == never then
        allowed = true
    else
        if plan.assist == nil then
            -- Even an unreadable reaction must be retried on the next
            -- flags/faction event. Never-secret spells need no such work.
            plan.needsReaction = true
            plan.assist = CanAssist(unit)
            if plan.assist == nil then return nil end
        end
        allowed = not plan.assist
    end
    plan.identity[sid] = allowed
    return allowed
end

local function Candidate(plan, unit, data, cf, preview)
    if not cf then return true end
    local sid, school = data.spellId, data.dispelName
    if cf.includeSpellIDs or cf.excludeSpellIDs then
        if type(sid) ~= "number" then return nil end
        local allowed = preview or CanMatchSpell(plan, unit, sid)
        if allowed == nil then return nil end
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

-- Delta additions may carry isHarmful even for nameplate-only auras.
local function InFilter(unit, data, filter)
    local probe = C_UnitAuras and C_UnitAuras.IsAuraFilteredOutByInstanceID
    if not probe then return nil end
    local ok, out = ns.SafeCall("secret-probe", probe, unit, data.auraInstanceID, filter)
    if not ok or IsSecretValue(out) or type(out) ~= "boolean" then return nil end
    return not out
end

-- Return false for the entire family on uncertainty. A partial selection
-- could otherwise suppress an aura in a strip that can still display it.
function Priority.Assign(plan, debuffs, unit, sampleFilter)
    local claimed, queue = plan.claimed, plan.queue
    wipe(claimed)
    if plan.identity then wipe(plan.identity) end
    plan.assist, plan.needsReaction = nil, nil
    plan.lastCustom = nil
    local test = sampleFilter or InFilter
    for i = 1, #debuffs do
        local data = debuffs[i]
        if not Readable(data) then return false end
        -- Native comparators also evaluate these predicates before comparing.
        if plan.compareSource and data.sourceUnit then
            local ok, same = ns.SafeCall("secret-probe", UnitIsUnit, "player", data.sourceUnit)
            if not ok or IsSecretValue(same) or type(same) ~= "boolean" then return false end
        end
        if plan.compareImportance and data.spellId then
            if not (C_Spell and C_Spell.IsSpellImportant) then return false end
            local ok, important = ns.SafeCall("secret-probe", C_Spell.IsSpellImportant, data.spellId)
            if not ok or IsSecretValue(important) or type(important) ~= "boolean" then return false end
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
                local hit = test(unit, data, filter)
                if hit == nil then return false end
                if hit then
                    local eligible = Candidate(plan, unit, data, cf, sampleFilter)
                    if eligible == nil then return false end
                    if eligible then queue[#queue + 1] = data end
                end
            end
            if #queue > 1 then sort(queue, strip.compare) end
            local remaining = strip.cap
            for _, data in ipairs(queue) do
                local id = data.auraInstanceID
                if claimed[id] then
                    strip.custom = true
                    plan.lastCustom = strip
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

-- Private auras have their own update stream, invisible to UNIT_AURA. While
-- replacing groups, provide one set of client-owned icons after the last
-- replacement. Match the compact unit frame's five private slots. Never
-- inspect the children, their visibility, or any private aura data.
local PRIVATE_SLOTS, NATIVE_ICON_SIZE = 5, 11

local function UnregisterPrivate(slot)
    if not ns.SafeCall("bulkhead", C_UnitAuras.RemovePrivateAuraAnchor, slot._quiAnchorID) then return false end
    slot._quiAnchorID = nil
    return true
end

local function ReleasePrivate(frame, plan)
    if not plan.privateStrip then return end
    local slots = frame._quiPriorityAnchors
    for i = 1, PRIVATE_SLOTS do
        local slot = slots[i]
        if slot then
            slot:Hide()
            if slot._quiAnchorID and not UnregisterPrivate(slot) then
                slots[i] = nil -- never reuse a still-bound parent
                ns.AuraGlue.QueueRegenWork(slot, UnregisterPrivate)
            end
        end
    end
    plan.privateStrip, plan.privateCount = nil, nil
end

local function SyncPrivate(frame, plan)
    local strip = plan.lastCustom
    if plan.privateStrip ~= strip then ReleasePrivate(frame, plan) end
    if not strip then return true end
    local count = #strip.matches
    if plan.privateCount == count then return true end
    if not (C_UnitAuras.AddPrivateAuraAnchor and C_UnitAuras.RemovePrivateAuraAnchor) then return false end
    local slots = frame._quiPriorityAnchors or {}
    frame._quiPriorityAnchors = slots
    plan.privateStrip = strip
    local profile = ns.AuraGlue.ElementProfile(strip.element)
    local size = profile.iconSize
    for i = 1, PRIVATE_SLOTS do
        local slot = slots[i]
        if not slot then
            slot = CreateFrame("Frame", nil, frame)
            slots[i] = slot
            -- The client reserves private icons at frame level zero.
            slot:SetFrameStrata("DIALOG")
        end
        local corner, x, y = ns.QUI_GroupFrameIconLayout.StripSlot(profile, count + i, math.max(count, 1))
        slot:ClearAllPoints()
        slot:SetSize(size, size)
        slot:SetPoint(corner, frame, profile.anchor, x, y)
        if not slot._quiAnchorID then
            local id = C_UnitAuras.AddPrivateAuraAnchor({
                unitToken = plan.unit, auraIndex = i, parent = slot, isContainer = false,
                showCooldownFrame = not profile.hideSwipe, showCooldownEdge = false,
                showCountdownNumbers = not profile.duration or profile.duration.show ~= false,
                iconInfo = {
                    iconWidth = size, iconHeight = size, borderScale = size / NATIVE_ICON_SIZE,
                    iconAnchor = { point = "CENTER", relativeTo = slot, relativePoint = "CENTER",
                        offsetX = 0, offsetY = 0 },
                },
            })
            if IsSecretValue(id) then
                slot:Hide()
                slots[i] = nil -- @secret-policy: reject-secret-ids — never reuse an unknown binding
                return false -- @secret-policy: reject-secret-ids — restore native groups
            end
            if type(id) ~= "number" then return false end
            slot._quiAnchorID = id
        end
        slot:Show()
    end
    plan.privateCount = count
    return true
end

-- Leave native strips in charge unless the selected set differs. On a
-- restriction transition restore the original independent filters immediately.
-- Both clients lack an instance exclusion filter for custom aura groups.
function Priority.Restore(frame)
    local plan = frame._quiDebuffPriority
    if not plan or #plan < 2 then return end
    ReleasePrivate(frame, plan)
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
    if plan.identity then wipe(plan.identity) end
    plan.assist, plan.lastCustom = nil, nil
end

function Priority.Update(frame, unit, cache, reactionOnly)
    local plan = frame._quiDebuffPriority
    if not plan or #plan < 2 then return end
    if ns.AuraGlue.AurasAreSecret() or IsSecretValue(unit) or plan.unit ~= unit or not cache or not cache.hasFullScan
        or cache.incompleteDebuffs or not H.SafeValue(UnitIsConnected(unit), false) then
        return Priority.Restore(frame)
    end
    if reactionOnly and plan.assist ~= nil then
        local assist = CanAssist(unit)
        if assist == nil then return Priority.Restore(frame) end
        if assist == plan.assist then return end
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
    if plan.lastCustom or plan.privateStrip then
        local ready, covered = ns.SafeCall("bulkhead", SyncPrivate, frame, plan)
        if not ready or not covered then return Priority.Restore(frame) end
    end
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
local function InitSample(data, i)
    data.auraInstanceID = i
    data.name = data.name or "Sample " .. i
    data.duration = data.duration or 5 + i
    data.expirationTime = data.expirationTime or 30 - i
    data.isPriorityAura = data.IMPORTANT == true
    data.isFromPlayerOrPlayerPet = data.isFromPlayerOrPlayerPet == true
    data.PLAYER = data.isFromPlayerOrPlayerPet
    data.DISPELLABLE = data.dispelName and data.dispelName ~= "Bleed"
    data.RAID_PLAYER_DISPELLABLE = data.DISPELLABLE
end
for i, data in ipairs(samples) do
    data.spellId = -i -- keep placeholders distinct from configured spell IDs
    InitSample(data, i)
end

-- Share a single instance of each requested spell across the entire preview.
-- Sorted IDs keep allocation stable across edits, including overlapping lists.
local function PreviewPool(plan)
    local ids, byID = {}, {}
    for _, strip in ipairs(plan) do
        local cf = strip.candidates
        if cf and cf.includeSpellIDs then
            for sid in pairs(cf.includeSpellIDs) do
                if type(sid) == "number" and sid > 0 and not byID[sid]
                    and not (cf.excludeSpellIDs and cf.excludeSpellIDs[sid]) then
                    ids[#ids + 1], byID[sid] = sid, cf
                end
            end
        end
    end
    if #ids == 0 then return samples end
    sort(ids)
    local pool = { unpack(samples) }
    for _, sid in ipairs(ids) do
        local cf = byID[sid]
        local data = {
            spellId = sid, icon = 134400, duration = math.min(cf.maxDuration or 10, 10), expirationTime = 20,
            isFromPlayerOrPlayerPet = cf.isFromPlayerOrPlayerPet,
            isBossAura = cf.isBossAura or cf.isBossOrRoleAura, isTankRoleAura = cf.isRoleAura,
            isStealable = cf.isStealable, IMPORTANT = cf.isPriorityAura,
        }
        if cf.includeDispelTypes then
            for _, school in ipairs(ns.AuraGlue.DISPEL_TYPES) do
                if cf.includeDispelTypes[school] then data.dispelName = school; break end
            end
        end
        if C_Spell and C_Spell.GetSpellTexture then
            local ok, icon = ns.SafeCall("secret-probe", C_Spell.GetSpellTexture, sid)
            if ok and not IsSecretValue(icon) and icon then data.icon = icon end
        end
        if C_Spell and C_Spell.GetSpellName then
            local ok, name = ns.SafeCall("secret-probe", C_Spell.GetSpellName, sid)
            if ok and not IsSecretValue(name) and type(name) == "string" then data.name = name end
        end
        InitSample(data, #pool + 1)
        pool[#pool + 1] = data
    end
    return pool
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
    if not plan or not Priority.Assign(plan, PreviewPool(plan), nil, SampleFilter) then return end
    local out = {}
    for _, strip in ipairs(plan) do out[strip.element] = strip.matches end
    return out
end
