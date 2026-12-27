local ADDON_NAME, ns = ...
local NP = ns.QUI_Nameplates
local E = ns.AuraElements
local T = {}
NP.DebuffTints = T

local IsSecretValue = ns.Helpers.IsSecretValue
local FILTER = "HARMFUL|INCLUDE_NAME_PLATE_ONLY"
local PLAYER_FILTER = FILTER .. "|PLAYER"
local HELPFUL_FILTER = "HELPFUL|INCLUDE_NAME_PLATE_ONLY"
local EMPTY_TABLE = {}
local GROUP_KEYS = {}

local function GroupKey(index)
    local key = GROUP_KEYS[index]
    if not key then
        key = "debuff" .. index
        GROUP_KEYS[index] = key
    end
    return key
end

local spellCacheGen = 1
local compiledPlanCache = {}
local compiledPlanGen = nil
local spellExistsCache = {}
local auraNotPrivateCache = {}
local cachedDoesSpellExistFn
local cachedAuraIsPrivateFn
local activeTintPlates = setmetatable({}, { __mode = "k" })
local reapplyPlates = {}
local reapplySeen = {}
local reapplyFallbackTints = {}
local applyingDepth = 0
local reapplyingCatalog = false
local reapplyCatalogDirty = false
local restrictionRechecking = false

local function GetCDMMapGen()
    local spellData = ns.CDMSpellData
    return (spellData and spellData.mapGen) or 0
end

local function InvalidateCache()
    spellCacheGen = spellCacheGen + 1
    compiledPlanGen = nil
    wipe(compiledPlanCache)
    wipe(spellExistsCache)
    wipe(auraNotPrivateCache)
end
T.InvalidateCache = InvalidateCache

local ApplyTintList

local function ReapplyPlateTints(plate)
    if not plate or not plate.unit then return end
    local state = plate.npDebuffTints
    local hasActive = state and state.unit ~= nil
    if NP.Auras and NP.Auras.ResolveTintsForPlate then
        local tints = NP.Auras.ResolveTintsForPlate(plate)
        local tintCount = tints and #tints or 0
        if tintCount == 0 and not hasActive then return end
        local ok = ns.SafeCall("best-effort-style", ApplyTintList, plate, tints, tintCount)
        if not ok and InCombatLockdown and InCombatLockdown()
            and ns.AuraGlue and NP.Auras.ApplyAppearance
        then
            ns.AuraGlue.QueueRegenWork(plate, NP.Auras.ApplyAppearance)
        end
        return
    end
    if not hasActive or #state.rules == 0 then return end
    local count = 0
    for i = 1, #state.rules do
        local el = state.rules[i].element
        if el then
            count = count + 1
            reapplyFallbackTints[count] = el
        end
    end
    if count > 0 then
        ns.SafeCall("best-effort-style", ApplyTintList, plate, reapplyFallbackTints, count)
        for i = 1, count do
            reapplyFallbackTints[i] = nil
        end
    end
end

local catalogChangeSkipPlate = nil

local function CatalogIdentityErr(err)
    return err
end

local function RunOnSpellCatalogChangedBody()
    local skipPlate = catalogChangeSkipPlate
    local passes = 0
    repeat
        reapplyCatalogDirty = false
        passes = passes + 1
        local n = 0
        local livePlates = NP.plates
        if livePlates then
            for _, plate in pairs(livePlates) do
                if plate and plate ~= skipPlate and plate.unit and not reapplySeen[plate] then
                    reapplySeen[plate] = true
                    n = n + 1
                    reapplyPlates[n] = plate
                end
            end
        end
        for plate in pairs(activeTintPlates) do
            if plate and plate ~= skipPlate and plate.unit and not reapplySeen[plate] then
                reapplySeen[plate] = true
                n = n + 1
                reapplyPlates[n] = plate
            end
        end
        wipe(reapplySeen)
        for i = 1, n do
            local plate = reapplyPlates[i]
            reapplyPlates[i] = nil
            ns.SafeCall("best-effort-style", ReapplyPlateTints, plate)
        end
        skipPlate = nil
    until not reapplyCatalogDirty or passes >= 2
end

local function OnSpellCatalogChanged(skipPlate)
    InvalidateCache()
    if reapplyingCatalog or applyingDepth > 0 then
        reapplyCatalogDirty = true
        return
    end
    reapplyingCatalog = true
    catalogChangeSkipPlate = skipPlate
    local ok, err = xpcall(RunOnSpellCatalogChangedBody, CatalogIdentityErr)
    catalogChangeSkipPlate = nil
    wipe(reapplySeen)
    for i = #reapplyPlates, 1, -1 do
        reapplyPlates[i] = nil
    end
    reapplyingCatalog = false
    if not ok then
        error(err, 0)
    end
end
T.OnSpellMapsRebuilt = function() OnSpellCatalogChanged(nil) end

if CreateFrame then
    local cacheEventFrame = CreateFrame("Frame")
    cacheEventFrame:Hide()
    cacheEventFrame:RegisterEvent("ADDON_RESTRICTION_STATE_CHANGED")
    cacheEventFrame:RegisterEvent("SPELLS_CHANGED")
    cacheEventFrame:RegisterEvent("PLAYER_SPECIALIZATION_CHANGED")
    cacheEventFrame:RegisterEvent("PLAYER_ENTERING_WORLD")
    cacheEventFrame:SetScript("OnUpdate", function(self)
        self:Hide()
        if restrictionRechecking then
            restrictionRechecking = false
            wipe(auraNotPrivateCache)
        end
    end)
    cacheEventFrame:SetScript("OnEvent", function(self, event)
        if event == "ADDON_RESTRICTION_STATE_CHANGED" then
            -- Flush privacy cache even when zero plates are live, and mark the
            -- current frame as rechecking so interleaved spell refreshes stay fail-closed.
            wipe(auraNotPrivateCache)
            restrictionRechecking = true
            self:Show()
            return
        end
        -- Only invalidate lookup/plan caches here; live plate reapplies are
        -- driven by coalesced, combat-safe CDM spell-map rebuild notifications.
        InvalidateCache()
    end)
    T._cacheEventFrame = cacheEventFrame
end

local function SpellExists(id)
    local fn = C_Spell.DoesSpellExist
    if fn ~= cachedDoesSpellExistFn then
        wipe(spellExistsCache)
        cachedDoesSpellExistFn = fn
    end
    local cached = spellExistsCache[id]
    if cached ~= nil then return cached end
    local exists = fn(id)
    if IsSecretValue(exists) then
        return false -- @secret-policy: reject-secret-value — never cache secret spell existence
    end
    if type(exists) ~= "boolean" then return false end
    spellExistsCache[id] = exists
    return exists
end

local function AuraIsNotPrivate(id)
    local fn = C_UnitAuras.AuraIsPrivate
    if fn ~= cachedAuraIsPrivateFn then
        wipe(auraNotPrivateCache)
        cachedAuraIsPrivateFn = fn
    end
    local cached = auraNotPrivateCache[id]
    if cached ~= nil then return cached end
    local isPrivate = fn(id)
    if IsSecretValue(isPrivate) then
        return false -- @secret-policy: reject-secret-value — never cache secret privacy state
    end
    if type(isPrivate) ~= "boolean" then return false end
    local notPrivate = not isPrivate
    if not restrictionRechecking then
        auraNotPrivateCache[id] = notPrivate
    end
    return notPrivate
end

local function IsDebuffTintConfig(element)
    return element.mode == "tracked" and element.displayType == "healthTint"
        and element.auraType == "HARMFUL"
end

local function IsDebuffTint(element)
    return IsDebuffTintConfig(element) and element.enabled ~= false
end

local function Priority(element)
    local cfg = element.healthTint
    local n = type(cfg) == "table" and cfg.priority
    return type(n) == "number" and math.min(5, math.max(0, math.floor(n))) or 0
end

local function NewFilter(mine)
    return { filter = mine and PLAYER_FILTER or FILTER, candidates = { includeSpellIDs = {} } }
end

local function ReadSpellData(spellData, getter, ...)
    local fn = spellData and spellData[getter]
    if not fn then return nil end
    if not ns.SafeCall then return fn(spellData, ...) end
    local ok, result = ns.SafeCall("best-effort-style", fn, spellData, ...)
    if ok then return result end
end

local function ValidID(value)
    return not IsSecretValue(value) and type(value) == "number" and value > 0
end

-- Fallback for spells the catalog lists in no aura cooldown.
local function ReadLastCooldown(spellData, spellID)
    local cdID = ReadSpellData(spellData, "GetCooldownIDForSpell", spellID)
    return ValidID(cdID) and cdID or nil
end

-- Cooldowns the spell owns, as a list and its length. When some of them list anchorID as an
-- aura only those count: the others are unrelated to the anchor.
local function OwnedCooldowns(spellData, spellID, anchorID)
    local cooldowns = ReadSpellData(spellData, "GetCooldownsForSpell", spellID)
    if not cooldowns then return { ReadLastCooldown(spellData, spellID) }, 1 end
    local owned, anchored = {}, {}
    for cdID in pairs(cooldowns.owned) do
        owned[#owned + 1] = cdID
        local owners = anchorID and ReadSpellData(spellData, "GetAuraOwnersForCooldown", cdID)
        if owners and owners[spellID] and owners[spellID][anchorID] then
            anchored[#anchored + 1] = cdID
        end
    end
    if #anchored > 0 then owned = anchored end
    return owned, #owned
end

-- The cooldown whose family an aura belongs to: the only one linking it, else the only linking
-- one it also owns. The second result is true when the catalog knows the spell but no single
-- cooldown claims it, so unrelated families are never picked by visit order.
local function AuraCooldown(spellData, auraID)
    local cooldowns = ReadSpellData(spellData, "GetCooldownsForSpell", auraID)
    if not cooldowns then return ReadLastCooldown(spellData, auraID), false end
    local linked, linkedCount, owned, ownedCount = nil, 0, nil, 0
    for cdID in pairs(cooldowns.linked) do
        linked, linkedCount = cdID, linkedCount + 1
        if cooldowns.owned[cdID] then
            owned, ownedCount = cdID, ownedCount + 1
        end
    end
    if linkedCount == 1 then return linked, false end
    if ownedCount == 1 then return owned, false end
    return nil, true
end

-- The cooldown to compare an owner by: preferredCD if the owner is in it, else a mismatch.
local function OwnerCooldown(spellData, ownerID, preferredCD)
    local cooldowns = ReadSpellData(spellData, "GetCooldownsForSpell", ownerID)
    if not cooldowns then return ReadLastCooldown(spellData, ownerID) end
    return cooldowns.owned[preferredCD] and preferredCD or nil
end

-- An ability can own auras in several cooldowns and GetAuraIDsForSpell merges them, so the
-- signature is scoped to one cooldown. Merged auras contributed only by other cooldowns come
-- back separately as `foreign`.
local function ReadCDMFamilySignature(spellData, spellID, cdID)
    local owners = cdID and ReadSpellData(spellData, "GetAuraOwnersForCooldown", cdID)
    local scoped = owners and (owners[spellID] or EMPTY_TABLE)
    local auraSet, auraCount, foreign = {}, 0, nil
    local list = ReadSpellData(spellData, "GetAuraIDsForSpell", spellID)
    if type(list) == "table" then
        for k = 1, #list do
            local aid = list[k]
            if ValidID(aid) and not auraSet[aid] then
                if scoped and not scoped[aid] then
                    foreign = foreign or {}
                    foreign[aid] = true
                else
                    auraSet[aid] = true
                    auraCount = auraCount + 1
                end
            end
        end
    end
    return auraSet, auraCount, foreign
end

local function SameCDMFamily(cdA, setA, countA, cdB, setB, countB)
    if countA == 0 or countA ~= countB or cdA ~= cdB then
        return false
    end
    for aid in pairs(setB) do
        if not setA[aid] then
            return false
        end
    end
    return true
end

local function IsDirectFamilyCompatible(candCD, candSet, candCount, id, directCD, directSet, directCount, directIds, directForeign)
    if directCD ~= nil and candCD ~= directCD then
        return false
    end
    if directCount > 0 then
        if candCount == 0 then
            return false
        end
        for aid in pairs(directSet) do
            if not candSet[aid] then
                return false
            end
        end
        for aid in pairs(candSet) do
            if aid ~= id and not directSet[aid] then
                return false
            end
        end
    end
    if candCount > 0 and directIds then
        for cand in pairs(directIds) do
            if cand ~= id and not candSet[cand] and not (directForeign and directForeign[cand]) then
                return false
            end
        end
    end
    return true
end

local function AddOwnerCandidates(ids, ownerID, foreign)
    ids[ownerID] = true
    local candidates = E.TrackedSpellCandidates(ownerID)
    if not candidates then return end
    for candidate in pairs(candidates) do
        if not (foreign and foreign[candidate]) then
            ids[candidate] = true
        end
    end
end

local function CopyIds(ids)
    local fresh = {}
    if ids then
        for k, v in pairs(ids) do fresh[k] = v end
    end
    return fresh
end

-- A saved origin's candidates, without auras merged in from cooldowns unrelated to the stored id.
local function OriginCandidates(spellData, sourceID, id)
    local candidates = E.TrackedSpellCandidates(sourceID)
    if not candidates then return nil end
    local cooldowns, count = OwnedCooldowns(spellData, sourceID, id)
    local own, foreign = {}, {}
    for i = 1, count do
        local auraSet, _, others = ReadCDMFamilySignature(spellData, sourceID, cooldowns[i])
        for aid in pairs(auraSet) do own[aid] = true end
        for aid in pairs(others or EMPTY_TABLE) do foreign[aid] = true end
    end
    local scoped = {}
    for candidate in pairs(candidates) do
        if candidate == sourceID or own[candidate] or not foreign[candidate] then
            scoped[candidate] = true
        end
    end
    return scoped
end

local function AddVerifiedReverseCDMFamily(ids, id, directIds, spellData, copyOnWrite)
    local owners = ReadSpellData(spellData, "GetAuraOwnersForSpell", id)
    if type(owners) ~= "table" then
        return ids
    end
    -- Drop owners outside the id's own aura cooldown first, so an unrelated cooldown sharing this
    -- aura cannot hide a compatible one. The owners left must still agree: different families
    -- stay ambiguous and are never unioned.
    local directCD, unclaimed = AuraCooldown(spellData, id)
    if unclaimed then
        return ids
    end
    local directSet, directCount, directForeign = ReadCDMFamilySignature(spellData, id, directCD)
    local compatible = {}
    local refCD, refSet, refCount
    for ownerID in pairs(owners) do
        if ValidID(ownerID) then
            local oCD = OwnerCooldown(spellData, ownerID, directCD)
            local oSet, oCount, oForeign = ReadCDMFamilySignature(spellData, ownerID, oCD)
            if IsDirectFamilyCompatible(
                oCD, oSet, oCount, id, directCD, directSet, directCount, directIds, directForeign)
            then
                if next(compatible) == nil then
                    refCD, refSet, refCount = oCD, oSet, oCount
                elseif not SameCDMFamily(refCD, refSet, refCount, oCD, oSet, oCount) then
                    return ids
                end
                compatible[ownerID] = oForeign or EMPTY_TABLE
            end
        end
    end
    if next(compatible) == nil then
        return ids
    end
    if copyOnWrite then ids = CopyIds(ids) end
    for ownerID, foreign in pairs(compatible) do
        AddOwnerCandidates(ids, ownerID, foreign)
    end
    return ids
end

-- Other owners of the seed's family in one of its cooldowns.
local function AddVerifiedCDMFamilySiblings(ids, seedID, seedCD, spellData, copyOnWrite)
    local seedSet, seedCount = ReadCDMFamilySignature(spellData, seedID, seedCD)
    local checkedOwners = {}
    local copied = not copyOnWrite
    for aid in pairs(seedSet) do
        local owners = ReadSpellData(spellData, "GetAuraOwnersForSpell", aid)
        if type(owners) == "table" then
            for oid in pairs(owners) do
                if ValidID(oid) and oid ~= seedID and not checkedOwners[oid] then
                    checkedOwners[oid] = true
                    local oCD = OwnerCooldown(spellData, oid, seedCD)
                    local oSet, oCount, oForeign = ReadCDMFamilySignature(spellData, oid, oCD)
                    if SameCDMFamily(seedCD, seedSet, seedCount, oCD, oSet, oCount) then
                        if not copied then
                            ids = CopyIds(ids)
                            copied = true
                        end
                        AddOwnerCandidates(ids, oid, oForeign)
                    end
                end
            end
        end
    end
    return ids
end

local function AddOwnedCDMFamilies(ids, seedID, spellData, copyOnWrite, anchorID)
    local shared = copyOnWrite and ids or nil
    local cooldowns, count = OwnedCooldowns(spellData, seedID, anchorID)
    for i = 1, count do
        ids = AddVerifiedCDMFamilySiblings(ids, seedID, cooldowns[i], spellData, ids == shared)
    end
    return ids
end

-- The one aura an entry tracks, or nil when its ability names several. A spell without auras is its own.
local function OnlyAura(entry, ability)
    local only
    for spellID in pairs(entry.ids) do
        if spellID ~= ability and (spellID == entry.id or entry.named[spellID]) then
            if only then return nil end
            only = spellID
        end
    end
    return only or ability
end

-- How strong an entry's claim on a spell it watches is: 4 for its only aura, 3 for the one it stores, 2 for
-- another its ability names, 1 for the ability itself and 0 when they only share a cooldown.
local function ClaimOn(entry, spellID)
    if spellID == entry.only then return 4 end
    if spellID == entry.ability then return 1 end
    if spellID == entry.id then return 3 end
    return entry.named[spellID] and 2 or 0
end

-- Leaves every aura to the entry with the strongest claim. Two linked auras of one cooldown would otherwise both
-- watch its whole family, so 355 Missing next to 366 Active matched always (Any) or never (All). An aura its
-- ability names is only given up to an entry that wants the opposite.
local function SeparateEntries(entries)
    local claims = { [true] = {}, [false] = {} }
    for _, entry in ipairs(entries) do
        entry.ability = entry.origIds and entry.sourceID or entry.id
        entry.named = entry.origIds or entry.directIds
        entry.only = OnlyAura(entry, entry.ability)
        local strongest = claims[entry.missing]
        for spellID in pairs(entry.ids) do
            local claim = ClaimOn(entry, spellID)
            if claim > 1 and claim > (strongest[spellID] or 0) then strongest[spellID] = claim end
        end
    end
    for _, entry in ipairs(entries) do
        local same, opposite = claims[entry.missing], claims[not entry.missing]
        local kept, keepsAura = {}, false
        for spellID in pairs(entry.ids) do
            local claim = ClaimOn(entry, spellID)
            if claim >= (opposite[spellID] or 0) and (claim > 0 or not same[spellID]) then
                kept[spellID] = true
                keepsAura = keepsAura or claim > 1
            end
        end
        -- Without an aura left the condition would mean nothing: it asks for just what the others rule out
        if keepsAura then entry.ids = kept end
    end
end

-- The spells each tracked entry of a tint watches by itself, as `ids`. Nil when the element cannot be compiled.
-- One unusable spell is enough for that, unless `skipUnusable` leaves it out.
local function ResolveEntries(element, skipUnusable)
    if type(element.spells) ~= "table" then return end
    if element.onlyMineSpells ~= nil and type(element.onlyMineSpells) ~= "table" then return end
    local cfg = element.healthTint
    local missing = type(cfg) == "table" and type(cfg.missing) == "table" and cfg.missing or EMPTY_TABLE
    local seen = {}
    local spellData = ns.CDMSpellData
    local entries = {}
    local claimCount = {}
    for _, id in ipairs(element.spells) do
        if IsSecretValue(id) or type(id) ~= "number" or id <= 0 or id % 1 ~= 0 then
            if not skipUnusable then return end
        elseif not seen[id] then
            seen[id] = true
            local sourceID = NP.Auras and NP.Auras.GetOriginalSpellID
                and NP.Auras.GetOriginalSpellID(element, id)
            local directIds = E.TrackedSpellCandidates(id)
            local origIds = (sourceID and sourceID ~= id) and OriginCandidates(spellData, sourceID, id) or nil
            if origIds and not next(origIds) then origIds = nil end
            local authIds = origIds or directIds
            if authIds then
                for candidate in pairs(authIds) do
                    claimCount[candidate] = (claimCount[candidate] or 0) + 1
                end
            end
            entries[#entries + 1] = { id = id, sourceID = sourceID, directIds = directIds, origIds = origIds,
                missing = missing[id] == true }
        end
    end
    for i = 1, #entries do
        local entry = entries[i]
        local id = entry.id
        local ids
        if entry.origIds then
            -- The saved origin can itself be a linked aura of another ability's cooldown.
            ids = AddVerifiedReverseCDMFamily(CopyIds(entry.origIds), entry.sourceID, entry.origIds, spellData, false)
            -- An origin the catalog still lists has authority over the stored id, whose own
            -- family may by now belong to an unrelated ability.
            local origKnown = ReadSpellData(spellData, "GetCooldownsForSpell", entry.sourceID) ~= nil
            for candidate in pairs(ids) do
                if candidate ~= entry.sourceID then
                    origKnown = true
                    break
                end
            end
            if not origKnown then
                -- Origin is unknown in the current catalog (e.g. spec swap or catalog rebuild):
                -- include all direct candidates for stored id, verified siblings of preserved
                -- alias sources (and of id itself), and a direct-family-validated reverse
                -- CDM aura owner family so linked/sibling aliases stay watched while unrelated
                -- cooldown families are excluded.
                ids[id] = true
                if entry.directIds then
                    for candidate in pairs(entry.directIds) do
                        ids[candidate] = true
                    end
                end
                ids = AddOwnedCDMFamilies(ids, id, spellData, false)
                local aliasSources = E.GetTrackedSpellAliasSources
                    and E.GetTrackedSpellAliasSources(element, id) or nil
                if spellData and aliasSources then
                    local directCD, unclaimed = AuraCooldown(spellData, id)
                    local directSet, directCount, directForeign = ReadCDMFamilySignature(spellData, id, directCD)
                    for aliasID in pairs(aliasSources) do
                        if ValidID(aliasID) and aliasID ~= id then
                            local aliasCands = E.TrackedSpellCandidates(aliasID)
                            if aliasCands and aliasCands[id] then
                                local cooldowns, count = OwnedCooldowns(spellData, aliasID, id)
                                for c = 1, count do
                                    local aCD = cooldowns[c]
                                    local aSet, aCount, aForeign = ReadCDMFamilySignature(spellData, aliasID, aCD)
                                    -- The alias settles which cooldown an unclaimed id belongs to.
                                    if unclaimed or IsDirectFamilyCompatible(
                                        aCD, aSet, aCount, id, directCD, directSet, directCount, entry.directIds, directForeign)
                                    then
                                        AddOwnerCandidates(ids, aliasID, aForeign)
                                        ids = AddVerifiedCDMFamilySiblings(ids, aliasID, aCD, spellData, false)
                                    end
                                end
                            end
                        end
                    end
                end
                ids = AddVerifiedReverseCDMFamily(ids, id, entry.directIds, spellData, false)
            else
                ids = AddOwnedCDMFamilies(ids, entry.sourceID, spellData, false, id)
                if not ids[id] then
                    -- Keep stored id alongside its origin candidates when stored id has not been
                    -- reassigned in the catalog or claimed as an authoritative candidate by another entry.
                    local reassigned = (claimCount[id] or 0) > 0
                    if not reassigned and entry.directIds then
                        for candidate in pairs(entry.directIds) do
                            if candidate ~= id and not ids[candidate] then
                                reassigned = true
                                break
                            end
                        end
                    end
                    -- The origin's cooldowns added all of their auras above, so any owner left holds id in an
                    -- unrelated cooldown, even an ability that owns the origin's family too.
                    if not reassigned
                        and ReadSpellData(spellData, "IsAuraOwnedByOtherSpell", id) ~= true
                    then
                        ids[id] = true
                    end
                end
            end
        else
            ids = AddOwnedCDMFamilies(entry.directIds, id, spellData, true)
            ids = AddVerifiedReverseCDMFamily(ids, id, entry.directIds, spellData, ids == entry.directIds)
        end
        if not ids or not next(ids) then return end
        entry.ids = ids
    end
    return entries
end

-- One native filter per required active spell for All, one union per caster
-- policy for Any. Alternatives for the same ability always share a filter.
local function Compile(element, index)
    local entries = ResolveEntries(element)
    if not entries or #entries == 0 then return end
    if #entries > 1 then SeparateEntries(entries) end
    local all = type(element.healthTint) == "table" and element.healthTint.match == "all"
    local rule = { element = element, index = index, priority = Priority(element),
        all = all, active = {}, missing = {} }
    local unions = {}
    for _, entry in ipairs(entries) do
        local mine = E.EffectiveOnlyMine(element, entry.id) == true
        if entry.missing then
            rule.missing[#rule.missing + 1] = { ids = entry.ids, mine = mine }
        else
            local slot = not all and unions[mine]
            if not slot then
                slot = NewFilter(mine)
                rule.active[#rule.active + 1] = slot
                unions[mine] = slot
            end
            for candidate in pairs(entry.ids) do slot.candidates.includeSpellIDs[candidate] = true end
        end
    end
    return rule
end

-- The spells a stored spell makes its tint watch, whichever of them another entry has the stronger claim to.
-- The stored spell itself is not one of them when the tint only follows its saved origin. An unusable spell
-- watches none and does not keep the others from telling theirs, although the tint is off until it is removed.
-- Nil when the element is no debuff tint or cannot be compiled for another reason.
function T.GetWatchedSpells(element, storedID)
    if IsSecretValue(storedID) then return nil end -- @secret-policy: reject-secret-ids
    local entries = IsDebuffTintConfig(element) and ResolveEntries(element, true) or nil
    for _, entry in ipairs(entries or EMPTY_TABLE) do
        if entry.id == storedID then return entry.ids end
    end
    return entries and EMPTY_TABLE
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
    local typeSettings = NP.GetTypeSettings(plate)
    local health = (typeSettings and typeSettings.health) or EMPTY_TABLE
    -- Leave room for pixel rounding and the empty layout's 1x1 minimum.
    local pad = 4
    local width = ns.Addon:Pixels(health.width or 210) + 2 * pad
    local height = ns.Addon:Pixels(health.height or 24) + 2 * pad
    local row = rule.all and #rule.active or 1
    container:ClearAllPoints()
    container:SetPoint("TOPLEFT", plate.healthBar, "TOPLEFT", -pad, pad + (row - 1) * height)
    local layout = display.layout
    if not layout then
        layout = { elementWidth = width, elementHeight = height, forceNewLine = true }
        display.layout = layout
    else
        layout.elementWidth = width
        layout.elementHeight = height
    end
    for i = 1, #rule.active do
        local spec = rule.active[i]
        local key = GroupKey(i)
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
    for i = #rule.active + 1, display.count do container:SetAuraGroupEnabled(GroupKey(i), false) end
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
        if present[id] or not SpellExists(id)
            or not AuraIsNotPrivate(id)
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
        wipe(auraNotPrivateCache)
        restrictionRechecking = true
        if T._cacheEventFrame then T._cacheEventFrame:Show() end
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
    if restrictionRechecking then
        restrictionRechecking = false
        wipe(auraNotPrivateCache)
    end
    if state.unit and state.plate.unit == state.unit then Update(state) end
end

function T.Clear(plate)
    if plate then activeTintPlates[plate] = nil end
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
        rule.compiled = nil
        rule.element = nil
        rule.level = nil
        rule.all = nil
        rule.active = nil
        rule.missing = nil
        rule.container = nil
        rule.cover = nil
        rule.activeEnabled = nil
        state.rules[i] = nil
    end
    for i = 1, #state.covers do state.covers[i]:Hide() end
    if state.oldTextLevel then
        plate.npTextCarrier:SetFrameLevel(state.oldTextLevel)
        state.oldTextLevel = nil
    end
    wipe(state.instances)
    wipe(state.present)
    wipe(state.mine)
    state.watched = EMPTY_TABLE
end

local function WatchMissing(state, keepRechecking)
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
    if keepRechecking or restrictionRechecking then
        state.rechecking = true
        Update(state, nil, true)
        state.events:Show()
    else
        Update(state)
    end
end

-- What a plan remembers a setting by. A secret must not be kept or used as a key, and NaN does not equal itself.
local SECRET_MARKER, NAN_MARKER = {}, {}
local function PlanKey(value)
    if IsSecretValue(value) then
        return SECRET_MARKER -- @secret-policy: reject-secret-value — a plan only knows where its secrets are
    end
    if value ~= value then return NAN_MARKER end
    return value
end

local function IsPlanValid(plan, tints, count)
    if plan.gen ~= NP.appearanceGen or plan.spellGen ~= spellCacheGen
        or plan.cdmMapGen ~= GetCDMMapGen()
        or plan.srcCount ~= count or plan.candidatesFn ~= E.TrackedSpellCandidates
        or plan.onlyMineFn ~= E.EffectiveOnlyMine then
        return false
    end
    local srcElements = plan.srcElements
    local srcOnlyMine = plan.srcOnlyMine
    local srcHealthTint = plan.srcHealthTint
    local srcMatch = plan.srcMatch
    local srcPriority = plan.srcPriority
    local srcMissingRef = plan.srcMissingRef
    local srcSpellsRef = plan.srcSpellsRef
    local srcSpellsLen = plan.srcSpellsLen
    local srcOnlyMineRef = plan.srcOnlyMineRef
    local chkIds = plan.chkIds
    local chkMine = plan.chkMine
    local chkMissing = plan.chkMissing
    local chkOrigins = plan.chkOrigins
    local getOrig = NP.Auras and NP.Auras.GetOriginalSpellID
    local k = 0
    for i = 1, count do
        local el = tints[i]
        if el ~= srcElements[i] or not IsDebuffTint(el) then return false end
        if el.onlyMine ~= srcOnlyMine[i] then return false end
        local cfg = el.healthTint
        if cfg ~= srcHealthTint[i] then return false end
        local isCfgTbl = type(cfg) == "table"
        local match = isCfgTbl and cfg.match or nil
        local prio = isCfgTbl and PlanKey(cfg.priority) or nil
        local miss = isCfgTbl and type(cfg.missing) == "table" and cfg.missing or nil
        if match ~= srcMatch[i] or prio ~= srcPriority[i] or miss ~= srcMissingRef[i] then return false end
        local spells = el.spells
        local onlyMineSpells = el.onlyMineSpells
        if spells ~= srcSpellsRef[i] or onlyMineSpells ~= srcOnlyMineRef[i] then return false end
        local spellsLen = type(spells) == "table" and #spells or -1
        if spellsLen ~= srcSpellsLen[i] then return false end
        if spellsLen > 0 then
            local omTbl = type(onlyMineSpells) == "table" and onlyMineSpells or nil
            for j = 1, spellsLen do
                k = k + 1
                local id = PlanKey(spells[j])
                if id ~= chkIds[k] then return false end
                local orig = getOrig and getOrig(el, id) or false
                if orig ~= chkOrigins[k] then return false end
                local omVal = omTbl and omTbl[id]
                local mine
                if omVal ~= nil then
                    mine = omVal == true
                else
                    mine = el.onlyMine == true
                end
                if mine ~= chkMine[k] then return false end
                local isMiss = (miss ~= nil and miss[id] == true)
                if isMiss ~= chkMissing[k] then return false end
            end
        end
    end
    return k == plan.chkCount
end

local function CompilePlan(tints, count)
    local rules = {}
    local watched = {}
    local srcElements = {}
    local srcOnlyMine = {}
    local srcHealthTint = {}
    local srcMatch = {}
    local srcPriority = {}
    local srcMissingRef = {}
    local srcSpellsRef = {}
    local srcSpellsLen = {}
    local srcOnlyMineRef = {}
    local chkIds = {}
    local chkMine = {}
    local chkMissing = {}
    local chkOrigins = {}
    local getOrig = NP.Auras and NP.Auras.GetOriginalSpellID
    local k = 0

    for i = 1, count do
        local el = tints[i]
        srcElements[i] = el
        srcOnlyMine[i] = el.onlyMine
        local cfg = el.healthTint
        srcHealthTint[i] = cfg
        local isCfgTbl = type(cfg) == "table"
        local miss = isCfgTbl and type(cfg.missing) == "table" and cfg.missing or nil
        srcMatch[i] = isCfgTbl and cfg.match or nil
        srcPriority[i] = isCfgTbl and PlanKey(cfg.priority) or nil
        srcMissingRef[i] = miss
        local spells = el.spells
        local onlyMineSpells = el.onlyMineSpells
        srcSpellsRef[i] = spells
        srcOnlyMineRef[i] = onlyMineSpells
        local spellsLen = type(spells) == "table" and #spells or -1
        srcSpellsLen[i] = spellsLen
        if spellsLen > 0 then
            local omTbl = type(onlyMineSpells) == "table" and onlyMineSpells or nil
            for j = 1, spellsLen do
                k = k + 1
                local id = PlanKey(spells[j])
                chkIds[k] = id
                chkOrigins[k] = getOrig and getOrig(el, id) or false
                local omVal = omTbl and omTbl[id]
                if omVal ~= nil then
                    chkMine[k] = omVal == true
                else
                    chkMine[k] = el.onlyMine == true
                end
                chkMissing[k] = (miss ~= nil and miss[id] == true)
            end
        end
        -- An unusable or secret spell only takes its own element out of the plan
        local rule = Compile(el, i)
        if rule then rules[#rules + 1] = rule end
    end

    table.sort(rules, HigherPriority)
    local ruleCount = #rules
    for i = 1, ruleCount do
        local rule = rules[i]
        rule.level = ruleCount - i + 1
        if #rule.missing > 0 then
            for j = 1, #rule.missing do
                local condition = rule.missing[j]
                for id in pairs(condition.ids) do
                    watched[id] = condition.mine and PLAYER_FILTER or watched[id] or FILTER
                end
            end
        end
    end

    return {
        gen = NP.appearanceGen,
        spellGen = spellCacheGen,
        cdmMapGen = GetCDMMapGen(),
        candidatesFn = E.TrackedSpellCandidates,
        onlyMineFn = E.EffectiveOnlyMine,
        srcCount = count,
        srcElements = srcElements,
        srcOnlyMine = srcOnlyMine,
        srcHealthTint = srcHealthTint,
        srcMatch = srcMatch,
        srcPriority = srcPriority,
        srcMissingRef = srcMissingRef,
        srcSpellsRef = srcSpellsRef,
        srcSpellsLen = srcSpellsLen,
        srcOnlyMineRef = srcOnlyMineRef,
        chkIds = chkIds,
        chkMine = chkMine,
        chkMissing = chkMissing,
        chkOrigins = chkOrigins,
        chkCount = k,
        rules = rules,
        watched = watched,
        hasWatched = next(watched) ~= nil,
    }
end

local function GetCompiledPlan(tints, count)
    local gen = NP.appearanceGen
    if compiledPlanGen ~= gen then
        wipe(compiledPlanCache)
        compiledPlanGen = gen
    end
    local first = tints[1]
    local plan = first and compiledPlanCache[first] or nil
    if plan and IsPlanValid(plan, tints, count) then
        return plan
    end
    plan = CompilePlan(tints, count)
    if first then
        compiledPlanCache[first] = plan
    end
    return plan
end

local function ApplyTintListBody(plate, tints, count)
    local prevState = plate and plate.npDebuffTints
    local wasRechecking = (prevState and prevState.rechecking == true) or restrictionRechecking
    T.Clear(plate)
    local gen = NP.appearanceGen
    if compiledPlanGen ~= gen then
        wipe(compiledPlanCache)
        compiledPlanGen = gen
    end
    if count == 0 then return end

    local plan = GetCompiledPlan(tints, count)
    local compiledRules = plan.rules
    local ruleCount = #compiledRules
    if ruleCount == 0 then return end

    local state = plate.npDebuffTints
    if not state then
        state = {
            plate = plate,
            rules = {},
            rulePool = {},
            watched = EMPTY_TABLE,
            instances = {},
            present = {},
            mine = {},
            slots = {},
            groups = {},
            covers = {},
        }
        plate.npDebuffTints = state
    end

    state.unit = plate.unit
    state.watched = plan.watched
    activeTintPlates[plate] = true

    -- Keep text above even a long list of overlapping tint rules.
    if ruleCount >= 10 and plate.npTextCarrier then
        state.oldTextLevel = plate.npTextCarrier:GetFrameLevel()
        plate.npTextCarrier:SetFrameLevel(plate.healthBar:GetFrameLevel() + ruleCount + 1)
    end
    local nSlots, nGroups, nCovers = 0, 0, 0
    local incomplete = false
    local rulePool = state.rulePool
    local activeRules = state.rules
    for i = 1, ruleCount do
        local compiled = compiledRules[i]
        local rule = rulePool[i]
        if not rule then
            rule = {}
            rulePool[i] = rule
        end
        rule.compiled = compiled
        rule.element = compiled.element
        rule.level = compiled.level
        rule.all = compiled.all
        rule.active = compiled.active
        rule.missing = compiled.missing
        rule.container = nil
        rule.cover = nil
        rule.activeEnabled = nil
        activeRules[i] = rule

        local pool, index
        if #compiled.active == 1 then
            nSlots = nSlots + 1
            pool, index = state.slots, nSlots
        elseif #compiled.active > 1 then
            nGroups = nGroups + 1
            pool, index = state.groups, nGroups
        end
        -- A failed binding stays hidden. Let the ordinary aura pass and
        -- any other plates in the deferred update finish independently.
        if pool and not ns.SafeCall("best-effort-style", BindActive, plate, rule, pool, index) then
            incomplete = true
        end
        if #compiled.missing > 0 and (not compiled.all or #compiled.active == 0) then
            nCovers = nCovers + 1
            local cover = state.covers[nCovers] or CreateFrame("Frame", nil, plate)
            state.covers[nCovers] = cover
            cover:SetAllPoints(plate.healthBar)
            NP.Auras.StyleTint(cover, plate, compiled.element, compiled.level)
            rule.cover = cover
        end
        ShowRule(rule, false)
    end
    if plan.hasWatched then WatchMissing(state, wasRechecking) end
    if incomplete and (InCombatLockdown() or ns.AuraGlue.AurasAreSecret()) then
        ns.AuraGlue.QueueRegenWork(plate, NP.Auras.ApplyAppearance)
    end
end

local applyPlateStack = {}
local applyTintsStack = {}
local applyCountStack = {}

local function IdentityErrHandler(e)
    return e
end

local function RunApplyTintListBody()
    local d = applyingDepth
    ApplyTintListBody(applyPlateStack[d], applyTintsStack[d], applyCountStack[d])
end

ApplyTintList = function(plate, tints, count)
    local d = applyingDepth + 1
    applyingDepth = d
    applyPlateStack[d] = plate
    applyTintsStack[d] = tints
    applyCountStack[d] = count
    local ok, err = xpcall(RunApplyTintListBody, IdentityErrHandler)
    applyPlateStack[d] = nil
    applyTintsStack[d] = nil
    applyCountStack[d] = nil
    applyingDepth = d - 1
    if applyingDepth == 0 and reapplyCatalogDirty and not reapplyingCatalog then
        if ok then
            OnSpellCatalogChanged(nil)
        elseif ns.SafeCall then
            ns.SafeCall("bulkhead", OnSpellCatalogChanged, nil)
        else
            OnSpellCatalogChanged(nil)
        end
    end
    if not ok then
        error(err, 0)
    end
end

function T.ApplySplit(plate, tints)
    ApplyTintList(plate, tints, tints and #tints or 0)
end

local scratchApplyDepth = 0
local scratchTintsStack = {}
local scratchPlateStack = {}
local scratchCountStack = {}

local function RunScratchApply()
    local d = scratchApplyDepth
    ApplyTintList(scratchPlateStack[d], scratchTintsStack[d], scratchCountStack[d])
end

function T.Apply(plate, elements)
    local d = scratchApplyDepth + 1
    local scratch = scratchTintsStack[d]
    if not scratch then
        scratch = {}
        scratchTintsStack[d] = scratch
    end
    local n = elements and #elements or 0
    local tintCount = 0
    local writeIdx = 0
    for i = 1, n do
        local element = elements[i]
        if IsDebuffTint(element) then
            tintCount = tintCount + 1
            scratch[tintCount] = element
        else
            writeIdx = writeIdx + 1
            if writeIdx ~= i then
                elements[writeIdx] = element
            end
        end
    end
    for i = writeIdx + 1, n do
        elements[i] = nil
    end
    scratchApplyDepth = d
    scratchPlateStack[d] = plate
    scratchCountStack[d] = tintCount
    local ok, err = xpcall(RunScratchApply, IdentityErrHandler)
    scratchPlateStack[d] = nil
    scratchCountStack[d] = nil
    scratchApplyDepth = d - 1
    for i = 1, tintCount do
        scratch[i] = nil
    end
    if not ok then error(err, 0) end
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
