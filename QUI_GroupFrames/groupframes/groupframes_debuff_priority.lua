local _, ns = ...
local Priority = {}
ns.QUI_GFDebuffPriority = Priority

local E = ns.AuraElements
local H = ns.Helpers
local IsSecretValue = _G.issecretvalue or H.IsSecretValue
local hasanysecretvalues = _G.hasanysecretvalues
local CanAccessTable = H.CanAccessTable
local SafeValue = H.SafeValue
local type, tonumber, pairs, ipairs, unpack = type, tonumber, pairs, ipairs, unpack
local wipe, sort = wipe, table.sort
local math_max, math_min = math.max, math.min

-- Static per-spell metadata caches (plain non-secret booleans ONLY; never cache
-- secret or failed probes). Invalidated on SPELLS_CHANGED / PLAYER_ENTERING_WORLD;
-- spellPriorityCache also clears on combat transitions matching Blizzard's AuraUtil.
local spellSecrecyCache = {}   -- [spellId] = boolean (true iff NeverSecret)
local spellImportantCache = {} -- [spellId] = boolean (C_Spell.IsSpellImportant)
local spellPriorityCache = {}  -- [spellId] = boolean (AuraUtil.IsPriorityDebuff)

function Priority.ClearSpellCaches()
    wipe(spellSecrecyCache)
    wipe(spellImportantCache)
    wipe(spellPriorityCache)
end

if CreateFrame then
    local cacheFrame = CreateFrame("Frame")
    cacheFrame:RegisterEvent("SPELLS_CHANGED")
    cacheFrame:RegisterEvent("PLAYER_ENTERING_WORLD")
    cacheFrame:RegisterEvent("PLAYER_REGEN_ENABLED")
    cacheFrame:RegisterEvent("PLAYER_REGEN_DISABLED")
    cacheFrame:SetScript("OnEvent", function(_, event)
        if event == "PLAYER_REGEN_ENABLED" or event == "PLAYER_REGEN_DISABLED" then
            wipe(spellPriorityCache)
        else
            Priority.ClearSpellCaches()
        end
    end)
end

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
local activeSourceCache = nil

local function GetSortExpiration(auraData)
    local exp = auraData.expirationTime
    if exp == nil or exp == 0 then return math.huge end
    return exp
end

local function IsCachedFromPlayer(auraData)
    local src = auraData.sourceUnit
    if src == nil then return false end
    return activeSourceCache ~= nil and activeSourceCache[src] == true
end

local function CachedDefaultAuraCompare(a, b)
    local aFromPlayer = IsCachedFromPlayer(a)
    local bFromPlayer = IsCachedFromPlayer(b)
    if aFromPlayer ~= bFromPlayer then return aFromPlayer end
    if a.isPriorityAura ~= b.isPriorityAura then return a.isPriorityAura end
    if a.canApplyAura ~= b.canApplyAura then return a.canApplyAura end
    return a.auraInstanceID < b.auraInstanceID
end

local function CachedBigDefensiveAuraCompare(a, b)
    local aFromPlayer = IsCachedFromPlayer(a)
    local bFromPlayer = IsCachedFromPlayer(b)
    if aFromPlayer ~= bFromPlayer then return not aFromPlayer end
    if a.expirationTime ~= b.expirationTime then return a.expirationTime > b.expirationTime end
    return a.auraInstanceID < b.auraInstanceID
end

local function CachedUnitFrameDebuffComparator(a, b)
    if a.debuffType ~= b.debuffType then return a.debuffType < b.debuffType end
    return CachedDefaultAuraCompare(a, b)
end

local function CachedImportantOnlyAuraCompare(a, b)
    local aImp = a.spellId ~= nil and spellImportantCache[a.spellId] == true
    local bImp = b.spellId ~= nil and spellImportantCache[b.spellId] == true
    if aImp ~= bImp then return aImp end
    return a.auraInstanceID < b.auraInstanceID
end

local function CachedExpirationAuraCompare(a, b)
    local aFromPlayer = IsCachedFromPlayer(a)
    local bFromPlayer = IsCachedFromPlayer(b)
    if aFromPlayer ~= bFromPlayer then return aFromPlayer end
    if a.isPriorityAura ~= b.isPriorityAura then return a.isPriorityAura end
    if a.canApplyAura ~= b.canApplyAura then return a.canApplyAura end
    local aExp, bExp = GetSortExpiration(a), GetSortExpiration(b)
    if aExp ~= bExp then return aExp < bExp end
    return a.auraInstanceID < b.auraInstanceID
end

local function CachedExpirationOnlyAuraCompare(a, b)
    local aExp, bExp = GetSortExpiration(a), GetSortExpiration(b)
    if aExp ~= bExp then return aExp < bExp end
    return a.auraInstanceID < b.auraInstanceID
end

local function CachedNameAuraCompare(a, b)
    local aFromPlayer = IsCachedFromPlayer(a)
    local bFromPlayer = IsCachedFromPlayer(b)
    if aFromPlayer ~= bFromPlayer then return aFromPlayer end
    if a.isPriorityAura ~= b.isPriorityAura then return a.isPriorityAura end
    if a.canApplyAura ~= b.canApplyAura then return a.canApplyAura end
    local aName, bName = a.name or "", b.name or ""
    if aName ~= bName then return aName < bName end
    return a.auraInstanceID < b.auraInstanceID
end

local function CachedNameOnlyAuraCompare(a, b)
    local aName, bName = a.name or "", b.name or ""
    if aName ~= bName then return aName < bName end
    return a.auraInstanceID < b.auraInstanceID
end

local cachedComparators = {
    DefaultAuraCompare = CachedDefaultAuraCompare,
    BigDefensiveAuraCompare = CachedBigDefensiveAuraCompare,
    UnitFrameDebuffComparator = CachedUnitFrameDebuffComparator,
    ImportantOnlyAuraCompare = CachedImportantOnlyAuraCompare,
    ExpirationAuraCompare = CachedExpirationAuraCompare,
    ExpirationOnlyAuraCompare = CachedExpirationOnlyAuraCompare,
    NameAuraCompare = CachedNameAuraCompare,
    NameOnlyAuraCompare = CachedNameOnlyAuraCompare,
}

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
    local plan = { claimed = {}, queue = {}, filterCache = {}, passID = 0 }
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
            local compare
            if method == "ImportantOnlyAuraCompare" then
                if unit then
                    plan.compareImportance = true
                    compare = CachedImportantOnlyAuraCompare
                else
                    compare = SampleImportant
                end
            elseif method then
                if method ~= "NameOnlyAuraCompare" and method ~= "ExpirationOnlyAuraCompare" then
                    plan.compareSource = true
                    plan.sourceCache = plan.sourceCache or {}
                end
                compare = cachedComparators[method] or (AuraUtil and AuraUtil[method]) or ByID
            else
                compare = ByID
            end
            local cap = tonumber(element.maxIcons) or 0
            local candidates = E.CompileCandidateFilters(element)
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
    if IsSecretValue(data) or type(data) ~= "table" or (CanAccessTable and not CanAccessTable(data)) then
        return false
    end
    local isPrivate = data.isPrivate
    if IsSecretValue(isPrivate) or isPrivate then return false end
    local instID = data.auraInstanceID
    if IsSecretValue(instID) or type(instID) ~= "number" then return false end
    local icon = data.icon
    if IsSecretValue(icon) or icon == nil then return false end
    if hasanysecretvalues then
        if hasanysecretvalues(
            data.spellId, data.dispelName, data.isBossAura,
            data.isFromPlayerOrPlayerPet, data.isTankRoleAura,
            data.isHealerRoleAura, data.isDPSRoleAura, data.isStealable,
            data.duration, data.expirationTime, data.timeMod,
            data.applications, data.name, data.sourceUnit,
            data.canApplyAura, data.isPriorityAura, data.debuffType,
            data.isHelpful, data.isHarmful) then
            return false -- @secret-policy: reject-secret-value — reject records with any secret consumed field
        end
        return true
    end
    if IsSecretValue(data.spellId)
        or IsSecretValue(data.dispelName)
        or IsSecretValue(data.isBossAura)
        or IsSecretValue(data.isFromPlayerOrPlayerPet)
        or IsSecretValue(data.isTankRoleAura)
        or IsSecretValue(data.isHealerRoleAura)
        or IsSecretValue(data.isDPSRoleAura)
        or IsSecretValue(data.isStealable)
        or IsSecretValue(data.duration)
        or IsSecretValue(data.expirationTime)
        or IsSecretValue(data.timeMod)
        or IsSecretValue(data.applications)
        or IsSecretValue(data.name)
        or IsSecretValue(data.sourceUnit)
        or IsSecretValue(data.canApplyAura)
        or IsSecretValue(data.isPriorityAura)
        or IsSecretValue(data.debuffType)
        or IsSecretValue(data.isHelpful)
        or IsSecretValue(data.isHarmful) then
        return false -- @secret-policy: reject-secret-value — reject records with any secret consumed field
    end
    return true
end

-- Only harmful groups participate. Friendly targets permit exact matches
-- solely for never-secret spells, even when the aura is readable right now.
local function CanAssist(unit)
    if not UnitCanAssist then return nil end
    local ok, assist = ns.SafeCall("secret-probe", UnitCanAssist, "player", unit, true, true)
    if not ok or IsSecretValue(assist) or type(assist) ~= "boolean" then return nil end
    return assist
end

local function IsSpellNeverSecret(sid)
    local cached = spellSecrecyCache[sid]
    if cached ~= nil then return cached end
    local probe = C_Secrets and C_Secrets.GetSpellAuraSecrecy
    local never = Enum and Enum.SecrecyLevel and Enum.SecrecyLevel.NeverSecret
    if not probe or never == nil then return nil end
    local ok, level = ns.SafeCall("secret-probe", probe, sid)
    if not ok or IsSecretValue(level) or type(level) ~= "number" then return nil end
    local isNever = (level == never)
    spellSecrecyCache[sid] = isNever
    return isNever
end

local function IsSpellImportantSafe(sid)
    local cached = spellImportantCache[sid]
    if cached ~= nil then return cached end
    local probe = C_Spell and C_Spell.IsSpellImportant
    if not probe then return nil end
    local ok, important = ns.SafeCall("secret-probe", probe, sid)
    if not ok or IsSecretValue(important) or type(important) ~= "boolean" then return nil end
    spellImportantCache[sid] = important
    return important
end

local function IsPriorityDebuffSafe(sid)
    local cached = spellPriorityCache[sid]
    if cached ~= nil then return cached end
    local probe = AuraUtil and AuraUtil.IsPriorityDebuff
    if not probe then return nil end
    local ok, priority = ns.SafeCall("secret-probe", probe, sid)
    if not ok or IsSecretValue(priority) or priority == nil then return nil end
    local isPriority = (priority == true)
    spellPriorityCache[sid] = isPriority
    return isPriority
end

local function CanMatchSpell(plan, unit, sid)
    local neverSecret = IsSpellNeverSecret(sid)
    if neverSecret == nil then return nil end
    if neverSecret then return true end
    local assist = plan.assist
    if assist == nil then
        -- Even an unreadable reaction must be retried on the next
        -- flags/faction event. Never-secret spells need no such work.
        plan.needsReaction = true
        assist = CanAssist(unit)
        if assist == nil then return nil end
        plan.assist = assist
    end
    return not assist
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
        if not sid then return nil end
        return IsPriorityDebuffSafe(sid)
    end
    return true
end

local assignPlan, assignDebuffs, assignUnit, assignSampleFilter

local function IdentityErr(e)
    return e
end

local function AssignBody()
    local plan, debuffs, unit, sampleFilter = assignPlan, assignDebuffs, assignUnit, assignSampleFilter
    local claimed, queue = plan.claimed, plan.queue
    wipe(claimed)
    plan.assist, plan.needsReaction = nil, nil
    plan.lastCustom = nil
    local passID = (plan.passID or 0) + 1
    plan.passID = passID
    local filterCache = plan.filterCache
    if not filterCache then
        filterCache = {}
        plan.filterCache = filterCache
    end
    local safeCall = ns.SafeCall
    local compareSource = plan.compareSource
    local compareImportance = plan.compareImportance
    local sourceCache
    if compareSource then
        sourceCache = plan.sourceCache
        if not sourceCache then
            sourceCache = {}
            plan.sourceCache = sourceCache
        else
            wipe(sourceCache)
        end
    end
    local nDebuffs = #debuffs
    for i = 1, nDebuffs do
        local data = debuffs[i]
        if not Readable(data) then return false end
        -- Pre-validate and memoize source identity and spell importance so
        -- cache-aware comparators perform zero Blizzard API calls during sort.
        if compareSource then
            local src = data.sourceUnit
            if src and sourceCache[src] == nil then
                if not UnitIsUnit then return false end
                local ok, same = safeCall("secret-probe", UnitIsUnit, "player", src)
                if plan.passID ~= passID then return false end
                if not ok or IsSecretValue(same) or type(same) ~= "boolean" then return false end
                sourceCache[src] = same
            end
        end
        if compareImportance and data.spellId then
            local imp = IsSpellImportantSafe(data.spellId)
            if plan.passID ~= passID then return false end
            if imp == nil then return false end
        end
    end
    activeSourceCache = sourceCache
    local filterProbe = not sampleFilter and C_UnitAuras and C_UnitAuras.IsAuraFilteredOutByInstanceID or nil
    for s = 1, #plan do
        local strip = plan[s]
        local matches, cf, filters = strip.matches, strip.candidates, strip.filters
        wipe(matches)
        strip.custom = false
        for f = 1, #filters do
            local filter = filters[f]
            wipe(queue)
            local bucket = filterCache[filter]
            if not bucket then
                bucket = {}
                filterCache[filter] = bucket
            end
            if bucket._pass ~= passID then
                wipe(bucket)
                bucket._pass = passID
            end
            for i = 1, nDebuffs do
                local data = debuffs[i]
                local id = data.auraInstanceID
                local hit = bucket[id]
                if hit == nil then
                    if sampleFilter then
                        hit = sampleFilter(unit, data, filter)
                    else
                        -- Delta additions may carry isHarmful even for nameplate-only auras.
                        if not filterProbe then return false end
                        local ok, out = safeCall("secret-probe", filterProbe, unit, id, filter)
                        if plan.passID ~= passID then return false end
                        if not ok or IsSecretValue(out) or type(out) ~= "boolean" then return false end
                        hit = not out
                    end
                    if plan.passID ~= passID then return false end
                    if hit == nil then return false end
                    bucket[id] = hit
                end
                if hit then
                    if not cf then
                        queue[#queue + 1] = data
                    else
                        local eligible = Candidate(plan, unit, data, cf, sampleFilter)
                        if plan.passID ~= passID then return false end
                        if eligible == nil then return false end
                        if eligible then queue[#queue + 1] = data end
                    end
                end
            end
            local nQueue = #queue
            if nQueue > 1 then
                sort(queue, strip.compare)
                if plan.passID ~= passID then return false end
            end
            local remaining = strip.cap
            for q = 1, nQueue do
                local data = queue[q]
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

-- Return false for the entire family on uncertainty. A partial selection
-- could otherwise suppress an aura in a strip that can still display it.
function Priority.Assign(plan, debuffs, unit, sampleFilter)
    -- Reject nested re-entry on the same plan BEFORE mutating shared scratch
    -- (claimed, queue, sourceCache) so an outer sort is never corrupted.
    if plan._assigning then return false end
    local prevPlan, prevDebuffs, prevUnit, prevFilter = assignPlan, assignDebuffs, assignUnit, assignSampleFilter
    local prevSourceCache = activeSourceCache
    plan._assigning = true
    assignPlan, assignDebuffs, assignUnit, assignSampleFilter = plan, debuffs, unit, sampleFilter
    local ok, res = xpcall(AssignBody, IdentityErr)
    plan._assigning = nil
    assignPlan, assignDebuffs, assignUnit, assignSampleFilter = prevPlan, prevDebuffs, prevUnit, prevFilter
    activeSourceCache = prevSourceCache
    if not ok then
        error(res, 0)
    end
    return res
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
        local corner, x, y = ns.QUI_GroupFrameIconLayout.StripSlot(profile, count + i, math_max(count, 1))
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

local function ResolveStripCasterIdentity(cfg, source)
    local getName = _G.GetUnitName
    local rawName
    if source and getName then
        local ok, value = ns.SafeCall("secret-probe", getName, source, cfg.showRealmName == true)
        if not ok then return nil, nil, true end
        rawName = value
    end
    if IsSecretValue(rawName) then
        return nil, nil, true -- @secret-policy: reject-secret-value — bypass snapshot suppression on secret caster name
    end
    local name = rawName or ""
    local class = false
    if cfg.useClassColors then
        local getClass = _G.UnitClassBase
        local rawClass
        if source and getClass then
            local ok, value = ns.SafeCall("secret-probe", getClass, source)
            if not ok then return nil, nil, true end
            rawClass = value
        end
        if IsSecretValue(rawClass) then
            return nil, nil, true -- @secret-policy: reject-secret-value — bypass snapshot suppression on secret caster class
        end
        class = rawClass or false
    end
    return name, class, false
end

local function StripMatchesUnchanged(strip, matches, cfgGen)
    if not strip.drawn or strip._lastCfgGen ~= cfgGen then return false end
    local n = #matches
    if strip._lastCount ~= n then return false end
    if n == 0 then return true end
    local casterCfg = strip.element and strip.element.casterName
    local lastID = strip._lastID
    local lastIcon = strip._lastIcon
    local lastDur = strip._lastDur
    local lastExp = strip._lastExp
    local lastTimeMod = strip._lastTimeMod
    local lastApps = strip._lastApps
    local lastSource = strip._lastSource
    local lastDispel = strip._lastDispel
    local lastDebuffType = strip._lastDebuffType
    local lastSpell = strip._lastSpell
    local lastCasterName = strip._lastCasterName
    local lastCasterClass = strip._lastCasterClass
    if casterCfg and (not lastCasterName or not lastCasterClass) then
        return false
    end
    for i = 1, n do
        local m = matches[i]
        if lastID[i] ~= m.auraInstanceID
            or lastIcon[i] ~= m.icon
            or lastDur[i] ~= m.duration
            or lastExp[i] ~= m.expirationTime
            or lastTimeMod[i] ~= m.timeMod
            or lastApps[i] ~= m.applications
            or lastSource[i] ~= m.sourceUnit
            or lastDispel[i] ~= m.dispelName
            or lastDebuffType[i] ~= m.debuffType
            or lastSpell[i] ~= m.spellId then
            return false
        end
        if casterCfg then
            local cName, cClass, isSecret = ResolveStripCasterIdentity(casterCfg, m.sourceUnit)
            if isSecret or lastCasterName[i] ~= cName or lastCasterClass[i] ~= cClass then
                return false
            end
        end
    end
    return true
end

local function RecordStripSnapshot(strip, matches, cfgGen, frame)
    local n = #matches
    strip._lastCount = n
    strip._lastCfgGen = cfgGen
    if n == 0 then return end
    local casterCfg = strip.element and strip.element.casterName
    local lastID = strip._lastID
    if not lastID then
        lastID = {}
        strip._lastID = lastID
        strip._lastIcon = {}
        strip._lastDur = {}
        strip._lastExp = {}
        strip._lastTimeMod = {}
        strip._lastApps = {}
        strip._lastSource = {}
        strip._lastDispel = {}
        strip._lastDebuffType = {}
        strip._lastSpell = {}
    end
    local lastIcon = strip._lastIcon
    local lastDur = strip._lastDur
    local lastExp = strip._lastExp
    local lastTimeMod = strip._lastTimeMod
    local lastApps = strip._lastApps
    local lastSource = strip._lastSource
    local lastDispel = strip._lastDispel
    local lastDebuffType = strip._lastDebuffType
    local lastSpell = strip._lastSpell
    local lastCasterName, lastCasterClass
    if casterCfg then
        lastCasterName = strip._lastCasterName or {}
        lastCasterClass = strip._lastCasterClass or {}
        strip._lastCasterName = lastCasterName
        strip._lastCasterClass = lastCasterClass
    end
    local renderedState = casterCfg and frame and frame._quiAuraRender
        and strip.element and frame._quiAuraRender[strip.element.id]
    local renderedIcons = renderedState and renderedState.icons
    for i = 1, n do
        local m = matches[i]
        lastID[i] = m.auraInstanceID
        lastIcon[i] = m.icon
        lastDur[i] = m.duration
        lastExp[i] = m.expirationTime
        lastTimeMod[i] = m.timeMod
        lastApps[i] = m.applications
        lastSource[i] = m.sourceUnit
        lastDispel[i] = m.dispelName
        lastDebuffType[i] = m.debuffType
        lastSpell[i] = m.spellId
        if casterCfg then
            local icon = renderedIcons and renderedIcons[i]
            if icon and icon._priorityStrip then
                lastCasterName[i] = icon._renderedCasterName or ""
                lastCasterClass[i] = icon._renderedCasterClass or false
            else
                local cName, cClass, isSecret = ResolveStripCasterIdentity(casterCfg, m.sourceUnit)
                if isSecret then
                    strip._lastCount = nil
                    return
                end
                lastCasterName[i] = cName
                lastCasterClass[i] = cClass
            end
        end
    end
end

-- Leave native strips in charge unless the selected set differs. On a
-- restriction transition restore the original independent filters immediately.
-- Both clients lack an instance exclusion filter for custom aura groups.
function Priority.Restore(frame)
    local plan = frame._quiDebuffPriority
    if not plan or #plan < 2 then return end
    ReleasePrivate(frame, plan)
    for s = 1, #plan do
        local strip = plan[s]
        if strip.drawn then
            ns.QUI_GroupFrameAuraRender:Release(frame, strip.element.id)
            strip.drawn = nil
            strip.container:Show()
        end
        strip._lastCount = nil
        strip._lastCfgGen = nil
        wipe(strip.matches)
    end
    wipe(plan.queue)
    wipe(plan.claimed)
    if plan.sourceCache then wipe(plan.sourceCache) end
    if plan.filterCache then
        for _, bucket in pairs(plan.filterCache) do wipe(bucket) end
    end
    plan.assist, plan.lastCustom = nil, nil
end

function Priority.Update(frame, unit, cache, reactionOnly)
    local plan = frame._quiDebuffPriority
    if not plan or #plan < 2 or plan._assigning then return end
    if ns.AuraGlue.AurasAreSecret() or IsSecretValue(unit) or plan.unit ~= unit or not cache or not cache.hasFullScan
        or cache.incompleteDebuffs or not SafeValue(UnitIsConnected(unit), false) then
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
        if not ok or IsSecretValue(list) or type(list) ~= "table"
            or (CanAccessTable and not CanAccessTable(list)) then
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
    local gfa = ns.QUI_GroupFrameAuras
    local cfgGen = (gfa and gfa._configGeneration) or 0
    for s = 1, #plan do
        local strip = plan[s]
        if strip.custom then
            if not StripMatchesUnchanged(strip, strip.matches, cfgGen) then
                local drawn, renderComplete = ns.SafeCall("bulkhead", render.Dispatch, render, frame, strip.element, strip.matches)
                if not drawn then
                    render:Release(frame, strip.element.id)
                    return Priority.Restore(frame)
                end
                if not strip.drawn then strip.container:Hide() end
                strip.drawn = true
                if renderComplete ~= false then
                    RecordStripSnapshot(strip, strip.matches, cfgGen, frame)
                else
                    strip._lastCount = nil
                    strip._lastCfgGen = nil
                end
            end
        elseif strip.drawn then
            render:Release(frame, strip.element.id)
            strip.container:Show()
            strip.drawn = nil
            strip._lastCount = nil
            strip._lastCfgGen = nil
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
            spellId = sid, icon = 134400, duration = math_min(cf.maxDuration or 10, 10), expirationTime = 20,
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
