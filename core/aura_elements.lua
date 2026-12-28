local ADDON_NAME, ns = ...
local E = ns.AuraElements or {}
ns.AuraElements = E
_G.QUI = _G.QUI or {}
_G.QUI.AuraElements = E

local idCounter = 0
E._elementRevisions = E._elementRevisions or setmetatable({}, { __mode = "k" })
function E.ElementRevision(element)
    return (element and E._elementRevisions[element]) or 0
end
local normalizeEpoch = 0
local pendingSoundTargets = setmetatable({}, { __mode = "k" })
local aliasSourcesByElement = setmetatable({}, { __mode = "k" })
local entriesByElement = setmetatable({}, { __mode = "kv" })
-- The edits of an element, which can be inside of each other: `depth` is how many of them are not finished, `level` is the
-- one that runs, and `isRefreshDue` whether the element has to be refreshed after the last one.
local editsByElement = setmetatable({}, { __mode = "k" })

local function SnapshotSounds(sounds)
    local snap = {}
    for sk, sv in pairs(sounds) do
        if not (issecretvalue and (issecretvalue(sk) or issecretvalue(sv))) and type(sv) ~= "table" then
            snap[sk] = sv
        end
    end
    return snap
end

local function SnapshotAuraSounds(auraSounds)
    if type(auraSounds) ~= "table" then return nil end
    local snap = {}
    for rawKey, sounds in pairs(auraSounds) do
        if not (issecretvalue and issecretvalue(rawKey)) and type(sounds) == "table" then
            snap[rawKey] = SnapshotSounds(sounds)
        end
    end
    return snap
end

local function AuraSoundsMatchSnapshot(auraSounds, snap)
    if type(auraSounds) ~= "table" or type(snap) ~= "table" then
        return false
    end
    local count = 0
    for rawKey, sounds in pairs(auraSounds) do
        if (issecretvalue and issecretvalue(rawKey)) or type(sounds) ~= "table" then
            return false
        end
        local expected = snap[rawKey]
        if type(expected) ~= "table" then
            return false
        end
        count = count + 1
        local fieldCount = 0
        for sk, sv in pairs(sounds) do
            if issecretvalue and (issecretvalue(sk) or issecretvalue(sv)) then
                return false
            end
            if type(sv) ~= "table" then
                if expected[sk] ~= sv then
                    return false
                end
                fieldCount = fieldCount + 1
            end
        end
        local expectedFields = 0
        for _ in pairs(expected) do
            expectedFields = expectedFields + 1
        end
        if fieldCount ~= expectedFields then
            return false
        end
    end
    local expectedCount = 0
    for _ in pairs(snap) do
        expectedCount = expectedCount + 1
    end
    return count == expectedCount
end

local function ReadValidPendingSoundRemap(e)
    local raw = type(e) == "table" and type(e._pendingSoundRemap) == "table" and e._pendingSoundRemap or nil
    if not raw or type(e.auraSounds) ~= "table" then
        return nil
    end
    local target = pendingSoundTargets[e]
    if target ~= nil and target ~= e.auraSounds then
        return nil
    end
    local map = type(raw.map) == "table" and raw.map or raw
    local snap = type(raw.snap) == "table" and raw.snap or nil
    local ranks = type(raw.ranks) == "table" and raw.ranks or nil
    if target == nil and snap ~= nil and not AuraSoundsMatchSnapshot(e.auraSounds, snap) then
        return nil
    end
    return map, snap, ranks
end
local function nextId()
    idCounter = idCounter + 1
    return "e" .. tostring(idCounter)
end

local function deepCopyTable(v)
    if type(v) ~= "table" then return v end
    local t = {}
    for k, val in pairs(v) do t[k] = deepCopyTable(val) end
    return t
end

local DISPLAY_TYPES = { icon = true, square = true, bar = true, healthTint = true, border = true }
local DEFAULT_MISSING_RAID_BUFF_CHECKS = {
    intellect = true, stamina = true, attackPower = true,
    versatility = true, skyfury = true, bronze = true,
}

local issecretvalue = _G.issecretvalue

local function IsUsableTrackedSpellID(spellID)
    if issecretvalue and issecretvalue(spellID) then
        return false -- @secret-policy: reject-secret-value
    end
    return type(spellID) == "number" and spellID > 0
end
E.IsUsableTrackedSpellID = IsUsableTrackedSpellID

local function KeepError(err)
    return err
end

-- Gets higher with every refresh, and whenever the catalog was read again and lists something else. If that happens between
-- two lookups, they do not fit together.
local function LookupEpoch()
    local spellData = ns.CDMSpellData
    return normalizeEpoch + (spellData and spellData.mapGen or 0)
end

-- Runs an edit that changes an element in several steps. Any look at the catalog can read it again and refresh the element,
-- which must not get in between them. It is the first look that finds the catalog out of date, so one is taken ahead of the
-- edit. A refresh that still comes up waits until the edit is finished, along with every other one that it is part of. That
-- always happens in the end, even if it fails.
function E.EditElement(element, edit, ...)
    local edits = editsByElement[element] or { depth = 0 }
    editsByElement[element] = edits
    if edits.depth == 0 then E.ResolveTrackedSpellID(1) end
    local outerLevel = edits.level
    edits.depth = edits.depth + 1
    edits.level = edits.depth
    -- The xpcall of Lua 5.1 does not pass on any arguments
    local count, args = select("#", ...), { ... }
    local ok, err = xpcall(function() edit(unpack(args, 1, count)) end, KeepError)
    local isFinished, finishErr = xpcall(function() E.FinishEdit(element) end, KeepError)
    edits.level = outerLevel
    if not ok then error(err, 0) end
    if not isFinished then error(finishErr, 0) end
end

-- For an edit that is complete, before it tells anybody else of it. Does nothing if that edit was finished before.
function E.FinishEdit(element)
    local edits = editsByElement[element]
    if not edits or edits.depth ~= edits.level then return end
    edits.depth = edits.depth - 1
    if edits.depth == 0 and edits.isRefreshDue then
        edits.isRefreshDue = nil
        E.NormalizeElement(element)
    end
end

-- Returns what `ask` does, which looks up things in the catalog that have to fit together. If they do not, all of them have
-- to be looked up once more.
function E.AskCatalog(ask, ...)
    local startEpoch = LookupEpoch()
    local first, second = ask(...)
    if LookupEpoch() ~= startEpoch then first, second = ask(...) end
    return first, second
end

-- Every aura the catalog lists for an ability, across all of its cooldowns.
local function CatalogAuraIDs(spellID)
    local spellData = ns.CDMSpellData
    if not (spellData and spellData.GetAuraIDsForSpell) then return nil, false end
    local ok, auraIDs
    if ns.SafeCall then
        ok, auraIDs = ns.SafeCall(
            "best-effort-style", spellData.GetAuraIDsForSpell, spellData, spellID)
    end
    if not ok then return nil, true end
    return type(auraIDs) == "table" and auraIDs or nil, false
end

-- The auras an ability could stand for when its cooldowns disagree on one, in a fixed order.
local function AmbiguousAuraIDs(spellID)
    local spellData = ns.CDMSpellData
    if not (spellData and spellData.GetAmbiguousAuras and ns.SafeCall) then return nil, false end
    local ok, auraIDs = ns.SafeCall(
        "best-effort-style", spellData.GetAmbiguousAuras, spellData, spellID)
    if not ok then return nil, true end
    return auraIDs, false
end

local function ResolveCatalogAura(spellID)
    local failed = false
    local runtime = ns.CDMAuraRuntime
    if runtime and runtime.ResolveAbilityAuraSpellID then
        local ok, mapped, remapped
        if ns.SafeCall then
            ok, mapped, remapped = ns.SafeCall(
                "best-effort-style", runtime.ResolveAbilityAuraSpellID, spellID)
        end
        if not ok then
            failed = true
        elseif remapped == true and IsUsableTrackedSpellID(mapped) then
            return mapped, false
        end
    end

    local auraIDs, catalogFailed = CatalogAuraIDs(spellID)
    if catalogFailed then
        failed = true
    elseif auraIDs then
        for _, auraID in ipairs(auraIDs) do
            if IsUsableTrackedSpellID(auraID) and auraID ~= spellID then
                return auraID, failed
            end
        end
    end

    return spellID, failed
end

-- The aura an ability is stored as. The catalog's own pick depends on its visit order when the ability is
-- in several cooldowns that disagree, so the first of a fixed order is taken instead.
function E.ResolveTrackedSpellID(spellID)
    if not IsUsableTrackedSpellID(spellID) then return spellID, false end
    local resolved, failed = ResolveCatalogAura(spellID)
    local ambiguous, ambigFailed
    if resolved ~= spellID then
        ambiguous, ambigFailed = AmbiguousAuraIDs(spellID)
        if ambigFailed then failed = true end
    end
    return (ambiguous and ambiguous[1] or resolved), failed
end

-- The first of those auras that `taken` does not hold yet. Nil when all are, or when the ability has just one.
function E.ResolveFreeTrackedSpellID(spellID, taken)
    for _, auraID in ipairs(AmbiguousAuraIDs(spellID) or {}) do
        if not taken[auraID] then return auraID end
    end
end

local function HasSpell(spellIDs, spellID)
    for _, listedID in ipairs(spellIDs) do
        if IsUsableTrackedSpellID(listedID) and listedID == spellID then return true end
    end
    return false
end

-- Whether any cooldown of an ability lists the aura.
local function CatalogListsAura(spellID, auraID)
    local auraIDs = IsUsableTrackedSpellID(spellID) and IsUsableTrackedSpellID(auraID)
        and CatalogAuraIDs(spellID)
    return auraIDs and HasSpell(auraIDs, auraID) or false
end

-- Whether what a spell is stored as leads back to it, so that following it further would never settle. `resolvedID` is the
-- first step. The steps can also end, or go in circles without the spell: `markedID` is one that was passed already, and
-- moves up at ever longer intervals until it lies on such a circle. Nil if the given `epoch` of the lookups is over.
function E.IsAliasCycle(spellID, resolvedID, epoch)
    local markedID, steps, interval = resolvedID, 0, 1
    while true do
        resolvedID = E.ResolveTrackedSpellID(resolvedID)
        if epoch and LookupEpoch() ~= epoch then return nil end
        if not IsUsableTrackedSpellID(resolvedID) or resolvedID == markedID then return false end
        if resolvedID == spellID then return true end
        steps = steps + 1
        if steps == interval then
            markedID, steps, interval = resolvedID, 0, interval * 2
        end
    end
end

-- What a stored spell's saved origin stands for now. ResolveTrackedSpellID names a single aura even when
-- the origin is in several cooldowns, so a stored spell that any of them still lists is kept.
function E.ResolveTrackedSpellOrigin(originID, storedID)
    if CatalogListsAura(originID, storedID) then return storedID end
    return E.ResolveTrackedSpellID(originID)
end

-- The aura an ability is known by, or the ability itself when its cooldowns disagree on one.
function E.ResolveTrackedSpellIdentity(spellID)
    local resolved = E.ResolveTrackedSpellID(spellID)
    if not IsUsableTrackedSpellID(resolved) then return spellID end
    local spellData = ns.CDMSpellData
    if spellData and spellData.HasAmbiguousAura and ns.SafeCall then
        local _, ambiguous = ns.SafeCall(
            "best-effort-style", spellData.HasAmbiguousAura, spellData, spellID)
        if ambiguous then return spellID end
    end
    return resolved
end

-- Whether two abilities stored as one aura stay two entries. A health tint watches all auras of each entry's
-- ability and can want one Missing and the other Active, so merging them would lose a condition. Every other
-- display just shows the stored aura, and so does an ability the catalog does not list it for.
local function StayApart(element, abilityA, abilityB, storedID)
    return (element.displayType == "healthTint" or type(element.healthTint) == "table")
        and CatalogListsAura(abilityA, storedID)
        and (abilityB == storedID or CatalogListsAura(abilityB, storedID))
end

-- Lists for work that every refresh does, so that a settled element does not allocate. Whoever takes one has it alone
-- until it is put back, as reading the catalog can start another refresh. They are kept for good, so none may hold on to
-- anything: `count` is how far the list was ever filled, which its length does not tell if there are gaps.
local spareLists = {}

local function TakeList()
    return table.remove(spareLists) or {}
end

local function PutBackList(list, count)
    for i = 1, count do list[i] = nil end
    spareLists[#spareLists + 1] = list
end

-- Whether entry i has to leave the aura that it and entry j resolve to
local function MustMove(i, j, storedIDs, resolvedIDs, savedOrigins, anchored, openAuras, heldBack, element, added)
    if (savedOrigins[i] or storedIDs[i]) == (savedOrigins[j] or storedIDs[j]) then return false end
    if openAuras[i] then
        return not openAuras[j] or storedIDs[j] < storedIDs[i]
    end
    if openAuras[j] then return false end
    if savedOrigins[i] or (savedOrigins[j] and not anchored[j]) or heldBack[j] then return true end
    return (resolvedIDs[j] == storedIDs[j] or storedIDs[j] < storedIDs[i]) and not (added and added[i])
        and StayApart(element, storedIDs[i], savedOrigins[j] or storedIDs[j], resolvedIDs[i])
end

-- Keeps entries of different origins from collapsing onto one stored spell, whatever order they come in.
-- savedOrigins holds each entry's saved origin, `anchored` whether that origin still confirms the stored
-- spell, and `added` (optional) which spells the user is only adding now. Rewrites resolvedIDs in place.
--   * An ambiguous ability without a saved origin gives way to every other entry: it moves on to the next
--     aura its cooldowns name and, once they are all taken, stays stored as itself.
--   * Any other entry is held back at its stored spell when it, or the one it runs into, has a saved origin
--     that does not fit, or was held back itself.
--   * Current aliases of one aura merge. On a health tint the entry stored as that aura keeps it instead, or
--     the lowest spell if there is none, and the others are held back.
function E.SettleTrackedSpells(count, storedIDs, resolvedIDs, savedOrigins, anchored, element, added)
    -- The auras an ambiguous ability can still take, and which one of them it is at
    local openAuras, auraIndex = TakeList(), TakeList()
    local heldBack, moving = TakeList(), TakeList()
    for i = 1, count do
        local moves = not savedOrigins[i] and IsUsableTrackedSpellID(resolvedIDs[i]) and resolvedIDs[i] ~= storedIDs[i]
        openAuras[i], auraIndex[i] = moves and AmbiguousAuraIDs(storedIDs[i]) or false, 1
        heldBack[i] = false
    end

    local movingCount
    repeat
        movingCount = 0
        for i = 1, count do
            local resolved = resolvedIDs[i]
            if IsUsableTrackedSpellID(resolved) and resolved ~= storedIDs[i] then
                for j = 1, count do
                    if j ~= i and IsUsableTrackedSpellID(resolvedIDs[j]) and resolvedIDs[j] == resolved
                        and MustMove(i, j, storedIDs, resolvedIDs, savedOrigins, anchored, openAuras, heldBack, element, added)
                    then
                        movingCount = movingCount + 1
                        moving[movingCount] = i
                        break
                    end
                end
            end
        end
        for at = 1, movingCount do
            local i = moving[at]
            local nextAura
            if openAuras[i] then
                auraIndex[i] = auraIndex[i] + 1
                nextAura = openAuras[i][auraIndex[i]]
            end
            if not nextAura then
                openAuras[i], heldBack[i] = false, true
            end
            resolvedIDs[i] = nextAura or storedIDs[i]
        end
    until movingCount == 0

    PutBackList(openAuras, count)
    PutBackList(auraIndex, count)
    PutBackList(heldBack, count)
    PutBackList(moving, count)
end

-- The spells a stored spell makes its debuff tint watch, or nil when there is no tint to tell. The nameplate
-- module compiles the tints, so it is the one to ask.
function E.GetTintWatchedSpells(element, storedID)
    local tints = ns.QUI_Nameplates and ns.QUI_Nameplates.DebuffTints
    if not (tints and tints.GetWatchedSpells and ns.SafeCall) then return nil end
    local _, watched = ns.SafeCall("best-effort-style", tints.GetWatchedSpells, element, storedID)
    return watched
end

function E.TrackedSpellCandidates(spellID)
    local candidates = {}
    if not IsUsableTrackedSpellID(spellID) then return candidates, false end
    candidates[spellID] = true

    local resolved, failed = E.ResolveTrackedSpellID(spellID)
    if IsUsableTrackedSpellID(resolved) then candidates[resolved] = true end

    local auraIDs, catalogFailed = CatalogAuraIDs(spellID)
    if catalogFailed then
        failed = true
    elseif auraIDs then
        for _, auraID in ipairs(auraIDs) do
            if IsUsableTrackedSpellID(auraID) then candidates[auraID] = true end
        end
    end

    return candidates, failed
end

function E.GetTrackedSpellAliasSources(element, spellID)
    if type(element) ~= "table" or not IsUsableTrackedSpellID(spellID) then
        return nil
    end
    local bySpell = aliasSourcesByElement[element]
    local entry = bySpell and bySpell[spellID]
    if type(entry) ~= "table" or type(entry.aliases) ~= "table" then
        return nil
    end
    local curOrig
    if type(element.sourceSpells) == "table" then
        curOrig = element.sourceSpells[spellID]
    end
    if not IsUsableTrackedSpellID(curOrig) or entry.origin ~= curOrig then
        return nil
    end
    return entry.aliases
end

function E.PruneTrackedSpellAliases(element, spellID)
    if type(element) ~= "table" then return end
    local bySpell = aliasSourcesByElement[element]
    if not bySpell then return end
    if not (issecretvalue and issecretvalue(spellID)) and spellID ~= nil then
        bySpell[spellID] = nil
        if next(bySpell) == nil then
            aliasSourcesByElement[element] = nil
        end
        return
    end
    local sources = type(element.sourceSpells) == "table" and element.sourceSpells or nil
    if not sources then
        aliasSourcesByElement[element] = nil
        return
    end
    local kept = false
    for sid, entry in pairs(bySpell) do
        local curOrig = sources[sid]
        if type(entry) == "table" and IsUsableTrackedSpellID(curOrig) and entry.origin == curOrig then
            kept = true
        else
            bySpell[sid] = nil
        end
    end
    if not kept then
        aliasSourcesByElement[element] = nil
    end
end

-- The sounds of each tracked spell, whatever ID they are saved under. `remap` is where a pending remap moves those IDs,
-- and `ranks` how often it did. Only with `useCatalog` can that be an ID that nothing but the catalog links to the spell.
local function ResolveAuraSounds(e, remap, ranks, useCatalog)
    local trackedSpellIDs = {}
    for _, spellID in ipairs(e.spells or {}) do
        if IsUsableTrackedSpellID(spellID) then trackedSpellIDs[spellID] = true end
    end
    local sourceToTracked
    if type(e.sourceSpells) == "table" then
        for storedID, origID in pairs(e.sourceSpells) do
            if IsUsableTrackedSpellID(storedID) and trackedSpellIDs[storedID]
                and IsUsableTrackedSpellID(origID) and not trackedSpellIDs[origID]
            then
                sourceToTracked = sourceToTracked or {}
                if sourceToTracked[origID] == nil or storedID < sourceToTracked[origID] then
                    sourceToTracked[origID] = storedID
                end
            end
        end
    end
    local normalizedAuraSounds = {}
    local bestScore = {}
    local bestKey = {}
    local bestIsNum = {}
    for spellID, sounds in pairs(e.auraSounds) do
        local isNumKey = (not (issecretvalue and issecretvalue(spellID))) and (type(spellID) == "number")
        local keyID = not (issecretvalue and issecretvalue(spellID)) and (tonumber(spellID) or spellID) or nil
        local resolvedID
        local score = 2000
        if IsUsableTrackedSpellID(keyID) then
            if remap and remap[keyID] ~= nil then
                resolvedID = remap[keyID]
                score = (ranks and ranks[keyID]) or 1
            elseif trackedSpellIDs[keyID] then
                resolvedID = keyID
                score = 0
            elseif sourceToTracked and sourceToTracked[keyID] ~= nil then
                resolvedID = sourceToTracked[keyID]
                score = 1000
            elseif useCatalog then
                resolvedID = E.ResolveTrackedSpellID(keyID)
                score = 2000
            end
        end
        if IsUsableTrackedSpellID(resolvedID) and trackedSpellIDs[resolvedID] and type(sounds) == "table" then
            if keyID == resolvedID then
                score = 0
            end
            if bestScore[resolvedID] == nil
                or score < bestScore[resolvedID]
                or (score == bestScore[resolvedID] and (keyID < bestKey[resolvedID]
                    or (keyID == bestKey[resolvedID] and isNumKey and not bestIsNum[resolvedID])))
            then
                normalizedAuraSounds[resolvedID] = sounds
                bestScore[resolvedID] = score
                bestKey[resolvedID] = keyID
                bestIsNum[resolvedID] = isNumKey
            end
        end
    end
    return normalizedAuraSounds
end

-- While an editor has an element open, the element's entries are known by more than what they are stored as. Entries that
-- resolve to one aura are merged into one stored spell, which only one of them can be saved as the origin of. All editors
-- list the same entries, so one that any of them removes is gone for the others too, whatever they list it as.
-- An entry has these fields:
--   * storedID: what it is stored as, or false once it was removed.
--   * trackedFor: the spell it was added for, which is the stored one if that has no saved origin.
--   * own: its settings from before it was merged. Nil if the stored spell is its alone, or if nobody knows.
-- `merged` holds the settings of every stored spell that several entries share, as merging them left it. Whatever is
-- different by now was changed for all of them. The entries are forgotten along with the editors, which hold on to them.

local function TrackedFor(element, storedID)
    -- Only a whole number can be a spell ID, so any other one stands for no spell but itself
    if storedID % 1 ~= 0 then return storedID end
    local origin = type(element.sourceSpells) == "table" and element.sourceSpells[storedID]
    return IsUsableTrackedSpellID(origin) and origin or storedID
end

local function AddNewEntries(element, entries)
    local known = {}
    for _, entry in ipairs(entries) do known[entry.storedID] = true end
    for _, storedID in ipairs(element.spells) do
        if IsUsableTrackedSpellID(storedID) and not known[storedID] then
            entries[#entries + 1] = { storedID = storedID, trackedFor = TrackedFor(element, storedID) }
        end
    end
end

local function ReplaceEntries(entries, list)
    for i = 1, math.max(#entries, #list) do entries[i] = list[i] end
end

-- For stored spells that were changed by nobody that moves the entries along. One that is not stored where it was takes
-- a spell that is tracked for the same one and that no other entry has. Once those run out, it shares one. Without any
-- it is gone, whatever replaced it: that is somebody else's. One that shares the spell of another entry stays there, unless
-- a spell of its own is left over after that: then somebody took them apart.
local function FindEntries(element, entries)
    local current, spellIDs, shared, home, isTaken = {}, {}, {}, {}, {}
    for _, storedID in ipairs(element.spells) do
        if IsUsableTrackedSpellID(storedID) then
            local trackedFor = TrackedFor(element, storedID)
            current[storedID], shared[trackedFor] = trackedFor, storedID
            spellIDs[#spellIDs + 1] = storedID
        end
    end
    for _, entry in ipairs(entries) do
        local storedID = entry.storedID
        if not home[storedID] and current[storedID] == entry.trackedFor then home[storedID] = entry end
    end
    local function TakeSpell(trackedFor)
        for _, otherID in ipairs(spellIDs) do
            if current[otherID] == trackedFor and not home[otherID] and not isTaken[otherID] then
                isTaken[otherID] = true
                return otherID
            end
        end
    end
    local moved, hasJoined, parted = {}, {}, {}
    for _, entry in ipairs(entries) do
        if not home[entry.storedID] then
            local movedID = TakeSpell(entry.trackedFor) or shared[entry.trackedFor] or false
            moved[entry] = movedID
            if movedID then hasJoined[movedID] = true end
        end
    end
    for _, entry in ipairs(entries) do
        local storedID, trackedFor = entry.storedID, entry.trackedFor
        if home[storedID] and home[storedID] ~= entry then
            -- Others that share it for the same spell leave along with this one
            parted[storedID] = parted[storedID] or {}
            parted[storedID][trackedFor] = TakeSpell(trackedFor) or parted[storedID][trackedFor]
            moved[entry] = parted[storedID][trackedFor]
        end
    end
    local found, count = {}, {}
    for _, entry in ipairs(entries) do
        local movedID = moved[entry]
        if movedID ~= nil then
            -- If the one that took its place had lost its own before, they were merged. One that only left a spell it
            -- shared has replaced this one instead.
            entry.storedID, entry.own = movedID or hasJoined[entry.storedID] and entry.storedID or false, nil
        end
        if entry.storedID then
            found[#found + 1] = entry
            count[entry.storedID] = (count[entry.storedID] or 0) + 1
        end
    end
    for _, entry in ipairs(found) do
        -- Whoever shared it is gone, and what is stored there by now is this one's
        if count[entry.storedID] == 1 then entry.own = nil end
    end
    for storedID in pairs(entries.merged) do
        if (count[storedID] or 0) < 2 then entries.merged[storedID] = nil end
    end
    ReplaceEntries(entries, found)
end

-- The entries of an element by now. Whoever lists them has to keep the result as well, or they are forgotten.
function E.GetTrackedEntries(element)
    local entries = entriesByElement[element]
    if entries then
        FindEntries(element, entries)
    else
        entries = { merged = {} }
        entriesByElement[element] = entries
    end
    AddNewEntries(element, entries)
    return entries
end

-- The settings of every stored spell, as copies
local function ReadSettings(element, entries)
    local missing = type(element.healthTint) == "table" and type(element.healthTint.missing) == "table"
        and element.healthTint.missing or {}
    local onlyMine = type(element.onlyMineSpells) == "table" and element.onlyMineSpells or {}
    local auraSounds = {}
    if type(element.auraSounds) == "table" then
        local remap, _, ranks = ReadValidPendingSoundRemap(element)
        auraSounds = ResolveAuraSounds(element, remap, ranks)
    end
    local settings = {}
    for _, entry in ipairs(entries) do
        local storedID = entry.storedID
        settings[storedID] = settings[storedID] or {
            flags = { missing = missing[storedID] or nil, onlyMine = onlyMine[storedID] },
            sounds = SnapshotSounds(auraSounds[storedID] or {}),
        }
    end
    return settings
end

-- `own` with everything that is different in `now` than in `before`
local function ApplyChanges(own, before, now)
    local result = {}
    for key, value in pairs(own) do result[key] = value end
    for key in pairs(before) do
        if now[key] == nil then result[key] = nil end
    end
    for key, value in pairs(now) do
        if value ~= before[key] then result[key] = value end
    end
    return result
end

-- What an entry's settings are apart from those it is merged with. `now` holds the ones of its stored spell.
local function OwnSettings(entries, entry, now)
    local own, before = entry.own, entries.merged[entry.storedID]
    if not (own and before) then return own or now end
    return {
        flags = ApplyChanges(own.flags, before.flags, now.flags),
        sounds = ApplyChanges(own.sounds, before.sounds, now.sounds),
    }
end

-- Moving the entries along with an edit takes three steps: reading their settings ahead of it, moving them to what
-- `remap` stores each spell as, and noting what those that were merged have in common once the edit is complete.
-- The first one hands out the entries too, as the last editor that holds them can be gone at any time.
local function PrepareMove(element)
    if not entriesByElement[element] then return nil end
    local entries = E.GetTrackedEntries(element)
    return { entries = entries, settings = ReadSettings(element, entries) }
end

local function MoveEntries(prepared, remap)
    local entries, settings = prepared.entries, prepared.settings
    local moves, count = {}, {}
    for i, entry in ipairs(entries) do
        local storedID = entry.storedID
        local movedID = remap[storedID]
        if movedID then
            count[movedID] = (count[movedID] or 0) + 1
            -- Where settings disagree, the spell that is stored as itself comes first, and then the lowest one
            moves[#moves + 1] = { entry = entry, to = movedID, rank = movedID == storedID and 0 or storedID, at = i,
                own = OwnSettings(entries, entry, settings[storedID]) }
        else
            entry.storedID = false
        end
    end
    table.sort(moves, function(a, b)
        if a.to ~= b.to then return a.to < b.to end
        if a.rank ~= b.rank then return a.rank < b.rank end
        return a.at < b.at
    end)
    for i, move in ipairs(moves) do
        move.entry.storedID = move.to
        move.entry.own = count[move.to] > 1 and move.own or nil
        moves[i] = move.entry
    end
    ReplaceEntries(entries, moves)
    entries.merged = {}
end

local function NoteMergedSettings(element, entries)
    local settings = ReadSettings(element, entries)
    local seen = {}
    for _, entry in ipairs(entries) do
        local storedID = entry.storedID
        if seen[storedID] then entries.merged[storedID] = settings[storedID] end
        seen[storedID] = true
    end
end

-- For an editor, which has the entries already. Those that it removed are still stored then, so they must not be looked for
-- again: another entry would take what is left of them for a spell of its own.
function E.PrepareTrackedMove(element, entries)
    return { entries = entries, settings = ReadSettings(element, entries) }
end

function E.FinishTrackedMove(element, prepared, remap)
    if not prepared then return end
    MoveEntries(prepared, remap)
    NoteMergedSettings(element, prepared.entries)
end

-- An edit stored everything that was stored as `storedID` as `movedID` instead, where nothing was
function E.MoveTrackedSpell(element, storedID, movedID)
    local entries = entriesByElement[element]
    if not entries then return end
    for _, entry in ipairs(entries) do
        if entry.storedID == storedID then entry.storedID = movedID end
    end
    entries.merged[movedID], entries.merged[storedID] = entries.merged[storedID], nil
end

local function SaveOrigin(element, storedID, originID)
    if type(element.sourceSpells) ~= "table" then element.sourceSpells = {} end
    element.sourceSpells[storedID] = originID ~= storedID and originID or nil
    if next(element.sourceSpells) == nil then element.sourceSpells = nil end
end

-- Gives a stored spell another origin. The entry that it was tracked for stays the same one.
function E.SetTrackedOrigin(element, storedID, originID)
    local trackedFor = TrackedFor(element, storedID)
    SaveOrigin(element, storedID, originID)
    for _, entry in ipairs(entriesByElement[element] or {}) do
        if entry.storedID == storedID and entry.trackedFor == trackedFor then entry.trackedFor = originID end
    end
end

-- What entries have in common once they are merged, by the settings of each one. Those that come first decide.
local function CombineSettings(list)
    local missing, onlyMine, sounds
    for _, own in ipairs(list) do
        missing = missing or own.flags.missing
        if onlyMine == nil then onlyMine = own.flags.onlyMine end
        if not sounds and next(own.sounds) ~= nil then sounds = own.sounds end
    end
    return { flags = { missing = missing, onlyMine = onlyMine }, sounds = sounds or {} }
end

local function WriteSettings(element, storedID, settings)
    local missing, onlyMine, sounds = settings.flags.missing, settings.flags.onlyMine, settings.sounds
    if type(element.healthTint) == "table" and type(element.healthTint.missing) == "table" then
        element.healthTint.missing[storedID] = missing
    end
    if type(element.onlyMineSpells) ~= "table" and onlyMine ~= nil then element.onlyMineSpells = {} end
    if type(element.onlyMineSpells) == "table" then element.onlyMineSpells[storedID] = onlyMine end
    local hasSounds = next(sounds) ~= nil
    if type(element.auraSounds) ~= "table" and hasSounds then element.auraSounds = {} end
    if type(element.auraSounds) == "table" then
        element.auraSounds[storedID] = hasSounds and SnapshotSounds(sounds) or nil
        if next(element.auraSounds) == nil then element.auraSounds = nil end
    end
end

-- Leaves a stored spell to the `heirs` among the entries that shared it, with the settings that those would have if
-- nothing else had ever been merged with them.
local function HandOverSpell(element, entries, storedID, heirs, now)
    local settings = {}
    local origin, isTracked = TrackedFor(element, storedID), false
    for i, entry in ipairs(heirs) do
        entry.own = OwnSettings(entries, entry, now)
        settings[i] = entry.own
        isTracked = isTracked or entry.trackedFor == origin
    end
    if not isTracked then SaveOrigin(element, storedID, heirs[1].trackedFor) end
    WriteSettings(element, storedID, CombineSettings(settings))

    if #heirs == 1 then heirs[1].own = nil end
    entries.merged[storedID] = #heirs > 1 and ReadSettings(element, heirs)[storedID] or nil
end

-- The entries that are not in the set `gone`, and those of them that share a stored spell with one that is
local function SplitEntries(entries, gone)
    local left, isTouched, heirs = {}, {}, {}
    for _, entry in ipairs(entries) do
        if gone[entry] then isTouched[entry.storedID] = true else left[#left + 1] = entry end
    end
    for _, entry in ipairs(left) do
        local storedID = entry.storedID
        if isTouched[storedID] then
            heirs[storedID] = heirs[storedID] or {}
            table.insert(heirs[storedID], entry)
        end
    end
    return left, heirs
end

-- Removes the entries in the set `gone`. What they are stored as is still in use while another entry shares it. The caller
-- has to take the rest off the element. Returns the own settings of the removed ones if there was anything to share.
function E.RemoveTrackedEntries(element, gone)
    local entries = entriesByElement[element]
    local left, heirs = SplitEntries(entries, gone)
    local taken = {}
    if next(heirs) ~= nil then
        -- This asks the catalog, which can be read again for that and move the entries
        E.NormalizeAuraSounds(element)
        left, heirs = SplitEntries(entries, gone)
        local settings = ReadSettings(element, entries)
        for _, entry in ipairs(entries) do
            if gone[entry] then taken[#taken + 1] = OwnSettings(entries, entry, settings[entry.storedID]) end
        end
        for storedID, list in pairs(heirs) do
            HandOverSpell(element, entries, storedID, list, settings[storedID])
        end
    end
    for entry in pairs(gone) do entry.storedID = false end
    ReplaceEntries(entries, left)
    return taken
end

-- The entries that were added for `spellID`, out of those stored as `storedID` or, without that, out of all
local function EntriesFor(element, spellID, storedID)
    local found = {}
    for _, entry in ipairs(entriesByElement[element]) do
        if entry.trackedFor == spellID and (storedID == nil or entry.storedID == storedID) then found[entry] = true end
    end
    return found
end

-- Removes `spellID` from what is stored as `storedID`, or everything if none of that was added for it and it only stands
-- for it. Returns whether other entries still share the stored spell.
function E.RemoveTrackedSpell(element, storedID, spellID)
    local entries = entriesByElement[element]
    local gone = EntriesFor(element, spellID, storedID)
    if next(gone) == nil then
        for _, entry in ipairs(entries) do
            if entry.storedID == storedID then gone[entry] = true end
        end
    end
    E.RemoveTrackedEntries(element, gone)
    for _, entry in ipairs(entries) do
        if entry.storedID == storedID then return true end
    end
    return false
end

-- Before a spell is added that no stored one stands for. One that it was merged into can be left over from another catalog.
-- Returns what it had for settings of its own then, for GiveTrackedSettings.
function E.ReleaseTrackedSpell(element, spellID)
    return E.RemoveTrackedEntries(element, EntriesFor(element, spellID))
end

-- Gives a stored spell the settings that ReleaseTrackedSpell returned. Any that it has already come first.
function E.GiveTrackedSettings(element, storedID, taken)
    if #taken == 0 then return end
    table.insert(taken, 1, ReadSettings(element, { { storedID = storedID } })[storedID])
    WriteSettings(element, storedID, CombineSettings(taken))
end

function E.SyncTrackedSpellAliases(element, prevSources, sidToResolved, nextSources)
    if type(element) ~= "table" then return end
    local prevBySpell = aliasSourcesByElement[element]
    if not prevBySpell and type(prevSources) ~= "table" then
        return
    end
    local nextBySpell
    if type(sidToResolved) == "table" and type(nextSources) == "table" then
        for sid, resolved in pairs(sidToResolved) do
            if IsUsableTrackedSpellID(sid) and IsUsableTrackedSpellID(resolved) then
                local nextOrig = nextSources[resolved]
                if IsUsableTrackedSpellID(nextOrig) and nextOrig ~= resolved then
                    local prevEntry = prevBySpell and prevBySpell[sid]
                    local hasValidPrior = type(prevEntry) == "table"
                        and type(prevEntry.aliases) == "table"
                        and prevEntry.origin == nextOrig
                    local prevOrig
                    if type(prevSources) == "table" then
                        prevOrig = prevSources[sid]
                    end
                    local addIntermediate = (resolved ~= sid)
                        and IsUsableTrackedSpellID(prevOrig)
                        and prevOrig == nextOrig
                        and prevOrig ~= sid
                    if hasValidPrior or addIntermediate then
                        nextBySpell = nextBySpell or {}
                        local bucket = nextBySpell[resolved]
                        if not bucket then
                            bucket = { origin = nextOrig, aliases = {} }
                            nextBySpell[resolved] = bucket
                        end
                        if hasValidPrior then
                            for aid in pairs(prevEntry.aliases) do
                                if aid ~= resolved then
                                    bucket.aliases[aid] = true
                                end
                            end
                        end
                        if addIntermediate then
                            bucket.aliases[sid] = true
                        end
                    end
                end
            end
        end
    end
    aliasSourcesByElement[element] = nextBySpell
end

local BUFF_CLASSIFICATION_MAP = {
    helpful           = { "HELPFUL|RAID", "HELPFUL|RAID_IN_COMBAT" },
    raid              = "HELPFUL|RAID",
    raidInCombat      = "HELPFUL|RAID_IN_COMBAT",
    cancelable        = "HELPFUL|CANCELABLE",
    notCancelable     = "HELPFUL|!CANCELABLE",
    bigDefensive      = "HELPFUL|BIG_DEFENSIVE",
    externalDefensive = "HELPFUL|EXTERNAL_DEFENSIVE",
    important         = "HELPFUL|IMPORTANT",
}
local DEBUFF_CLASSIFICATION_MAP = {
    harmful      = { "HARMFUL|RAID" },
    raid         = "HARMFUL|RAID",
    important    = "HARMFUL|IMPORTANT",
    dispellable  = "HARMFUL|RAID",
    crowdControl = "HARMFUL|CROWD_CONTROL",
}

local BUFF_CLASSIFICATION_PRIORITY = {
    "raid", "raidInCombat", "cancelable", "notCancelable", "bigDefensive", "externalDefensive",
    "important",
}
local DEBUFF_CLASSIFICATION_PRIORITY = {
    "raid", "crowdControl",
    "important",
}

local function ClassificationComponent(entry)
    local fs = type(entry) == "string" and entry or nil
    if not fs then return nil end
    local comp = fs:match("^[A-Z_]+|(.+)$")
    return comp
end

local function NegateComponent(comp)
    if comp:sub(1, 1) == "!" then
        return comp:sub(2), true
    end
    return comp, false
end

local function IsClassificationEnabled(classifications, key)
    return classifications[key] == true
end

local function defaultClassifications(auraType)
    if auraType == "HARMFUL" then
        return { raid = true, crowdControl = true }
    end
    return { raid = false, raidInCombat = false, cancelable = false, notCancelable = false,
             bigDefensive = false, externalDefensive = false }
end

local function defaultDuration()
    return { show = true, fontSize = 9, anchor = "CENTER", offsetX = 0, offsetY = 0,
             color = { 1, 1, 1, 1 } }
end
local function defaultStack()
    return { show = true, fontSize = 9, anchor = "BOTTOMRIGHT", offsetX = -1, offsetY = 1,
             color = { 1, 1, 1, 1 } }
end

function E.NewFilterStripElement(auraType)
    return {
        id = nextId(), enabled = true, mode = "filterStrip",
        auraType = auraType or "HELPFUL",
        applyToRoles = "all",
        anchor = (auraType == "HARMFUL") and "BOTTOMRIGHT" or "TOPLEFT",
        offsetX = 0, offsetY = 0,
        growDirection = (auraType == "HARMFUL") and "LEFT" or "RIGHT",
        spacing = 2, iconSize = 14, maxIcons = 3, iconsPerRow = 0,
        hideSwipe = false, reverseSwipe = false,
        swipeStyle = "radial",
        duration = defaultDuration(),
        stack = defaultStack(),
        filterMode = "off", filterFlags = {},
        onlyMine = false, hidePermanent = false,
        classifications = defaultClassifications(auraType),
        whitelist = {}, blacklist = {},
        dispelFilterMode = "off", dispelTypes = {},
        maxDurationSec = 0,
        sortRule = "INDEX", sortReverse = false,
        rightClickCancel = true,
    }
end

function E.NewTrackedElement(spells, displayType)
    local normalizedSpells = {}
    local seen = {}
    local sourceSpells
    for _, spellID in ipairs(spells or {}) do
        local resolved = E.ResolveTrackedSpellID(spellID)
        local key = IsUsableTrackedSpellID(resolved) and resolved or nil
        if key == nil or not seen[key] then
            if key ~= nil then
                seen[key] = true
            end
            if IsUsableTrackedSpellID(spellID) and key ~= nil and resolved ~= spellID then
                sourceSpells = sourceSpells or {}
                if sourceSpells[resolved] == nil then
                    sourceSpells[resolved] = spellID
                end
            end
            normalizedSpells[#normalizedSpells + 1] = resolved
        end
    end
    return {
        id = nextId(), enabled = true, mode = "tracked",
        auraType = "HELPFUL",
        spells = normalizedSpells, sourceSpells = sourceSpells, onlyMine = false, onlyMineSpells = {},
        displayType = displayType or "icon",
        applyToRoles = "all",
        anchor = "TOPLEFT", offsetX = 0, offsetY = 0,
        growDirection = "RIGHT", spacing = 2, iconSize = 16, iconsPerRow = 0,
        dynamicLayout = false, showWhenMissing = false,
        hideSwipe = false, reverseSwipe = false,
        swipeStyle = "radial",
        duration = { show = false, fontSize = 9, anchor = "CENTER", offsetX = 0, offsetY = 0,
                     color = { 1, 1, 1, 1 } },
        stack = defaultStack(),
        color = { 1, 1, 1 },
        bar = { thickness = 12, length = 48 },
        border = { thickness = 2 },
    }
end

function E.SupportsMissingIndicator(element)
    if element.mode ~= "tracked" or element.auraType ~= "HELPFUL" then return false end
    local display = element.displayType
    return display == "icon" or display == "square" or display == "healthTint" or display == "border"
end

function E.TrackedSpellCount(element)
    local spells = type(element) == "table" and element.spells
    if type(spells) ~= "table" then return 0 end
    local count = 0
    for i = 1, #spells do
        if type(spells[i]) == "number" then count = count + 1 end
    end
    return count
end

function E.NewMissingRaidBuffElement()
    local checks = {}
    for key, value in pairs(DEFAULT_MISSING_RAID_BUFF_CHECKS) do checks[key] = value end
    return {
        id = nextId(), enabled = true, mode = "missingRaidBuff",
        applyToRoles = "all",
        classDetection = true, buffChecks = checks,
        anchor = "CENTER", offsetX = 0, offsetY = 0,
        growDirection = "RIGHT", spacing = 2, iconSize = 16, maxIcons = 1, iconsPerRow = 0,
        hideSwipe = true, reverseSwipe = false,
        swipeStyle = "radial",
        duration = { show = false, fontSize = 9, anchor = "CENTER", offsetX = 0, offsetY = 0,
                     color = { 1, 1, 1, 1 } },
        stack = defaultStack(),
    }
end

function E.Validate(e)
    if type(e) ~= "table" then return false end
    if e.mode == "filterStrip" then
        return e.auraType == "HELPFUL" or e.auraType == "HARMFUL"
    elseif e.mode == "tracked" then
        if not DISPLAY_TYPES[e.displayType] then return false end
        return type(e.spells) == "table" and #e.spells > 0
    elseif e.mode == "missingRaidBuff" then
        return true
    end
    return false
end

function E.EffectiveOnlyMine(e, spellID)
    if e.onlyMineSpells and e.onlyMineSpells[spellID] ~= nil then
        return e.onlyMineSpells[spellID]
    end
    return e.onlyMine == true
end

-- Whether a refresh that stores origSpells as resolvedSpells tells what the spell is stored as
local function IsStoredSpell(spellID, origSpells, resolvedSpells, count)
    for i = 1, count do
        local origID, resolvedID = origSpells[i], resolvedSpells[i]
        if IsUsableTrackedSpellID(resolvedID)
            and (resolvedID == spellID or IsUsableTrackedSpellID(origID) and origID == spellID)
        then
            return true
        end
    end
    return false
end

-- `strays` holds each spell that only the catalog can tell this for, followed by what it told
local function ResolveOnlyMineKey(spellID, spellRemap, activeList, activeLen, strays, strayLen)
    if not IsUsableTrackedSpellID(spellID) then
        return nil
    end
    if spellRemap then
        local mapped = spellRemap[spellID]
        if mapped ~= nil then
            return mapped
        end
    end
    if activeList then
        for i = 1, activeLen do
            local sp = activeList[i]
            if IsUsableTrackedSpellID(sp) and sp == spellID then
                return spellID
            end
        end
    end
    for i = 1, strayLen, 2 do
        if strays[i] == spellID then return strays[i + 1] end
    end
    return E.ResolveTrackedSpellID(spellID)
end

function E.NormalizeElement(e)
    if type(e) ~= "table" then return e end
    local edits = editsByElement[e]
    if edits and edits.depth > 0 then
        edits.isRefreshDue = true
        normalizeEpoch = normalizeEpoch + 1
        return e
    end
    if type(e.duration) ~= "table" then
        e.duration = {
            show     = (e.showDurationText ~= false),
            fontSize = e.durationFontSize or 9,
            anchor   = e.durationAnchor or "CENTER",
            offsetX  = e.durationOffsetX or 0,
            offsetY  = e.durationOffsetY or 0,
            color    = e.durationColor or { 1, 1, 1, 1 },
        }
    end
    if type(e.stack) ~= "table" then
        e.stack = defaultStack()
    end
    e.showDurationText = nil
    e.durationFontSize = nil
    e.durationAnchor = nil
    e.durationOffsetX = nil
    e.durationOffsetY = nil
    e.durationColor = nil
    e.durationUseTimeColor = nil
    e.showDurationColor = nil
    e.showExpiringPulse = nil
    if e.mode == "filterStrip" then
        if e.sortRule == nil then e.sortRule = "INDEX" end
        if e.sortReverse == nil then e.sortReverse = false end
        if e.rightClickCancel == nil then e.rightClickCancel = true end
        if e.filterFlags == nil then e.filterFlags = {} end
        for tok, v in pairs(e.filterFlags) do
            if v ~= true and v ~= "exclude" then
                e.filterFlags[tok] = v and true or nil
            end
        end
        if e.filterFlags.NOT_CANCELABLE ~= nil then
            if e.filterFlags.NOT_CANCELABLE == true and e.filterFlags.CANCELABLE == nil then
                e.filterFlags.CANCELABLE = "exclude"
            end
            e.filterFlags.NOT_CANCELABLE = nil
        end
        if e.filterFlags.INCLUDE_NAME_PLATE_ONLY ~= nil then
            if e.filterFlags.INCLUDE_NAME_PLATE_ONLY == true and e.nameplateOnly == nil then
                e.nameplateOnly = true
            end
            e.filterFlags.INCLUDE_NAME_PLATE_ONLY = nil
        end
        if e.dispelFilterMode == nil then e.dispelFilterMode = "off" end
        if type(e.dispelTypes) ~= "table" and e.dispelTypes ~= "mine" then e.dispelTypes = {} end
        if type(e.maxDurationSec) ~= "number" then e.maxDurationSec = 0 end
        if e.filterMode == "classification" then e.filterMode = "classify" end
    elseif e.mode == "tracked" then
        local mutated = false
        if e.auraType == nil then e.auraType = "HELPFUL"; mutated = true end
        if e.dynamicLayout ~= true then e.dynamicLayout = false end
        local nextMissing = e.showWhenMissing == true and E.SupportsMissingIndicator(e)
        if e.showWhenMissing ~= nextMissing then
            e.showWhenMissing = nextMissing
            mutated = true
        end
        if type(e.border) ~= "table" then e.border = { thickness = 2 } end
        local spellRemap, movedEntries
        local prevOrigList
        local prevOrigLen = 0
        local reentered = false
        local origSpells, resolvedSpells, resolvedViaOrig, prevOrigs, strays
        local strayLen, maxSpells, maxStrays = 0, 0, 0
        if type(e.spells) == "table" then
            local nSpells, anyMoves
            origSpells, resolvedSpells = TakeList(), TakeList()
            resolvedViaOrig, prevOrigs = TakeList(), TakeList()
            strays = TakeList()
            -- Everything that asks the catalog has to be in here, as it can refresh the same element. Nothing is changed before
            -- all is known.
            for _ = 1, 2 do
                normalizeEpoch = normalizeEpoch + 1
                local startEpoch = LookupEpoch()
                nSpells, anyMoves, strayLen = #e.spells, false, 0
                maxSpells = math.max(maxSpells, nSpells)
                local curSources = type(e.sourceSpells) == "table" and e.sourceSpells or nil
                reentered = false
                for i = 1, nSpells do
                    local sid = e.spells[i]
                    origSpells[i] = sid
                    local prevOrig
                    if curSources and IsUsableTrackedSpellID(sid) then
                        prevOrig = curSources[sid]
                    end
                    if not IsUsableTrackedSpellID(prevOrig) then
                        prevOrig = nil
                    end
                    prevOrigs[i] = prevOrig or false
                    local res
                    local viaOrigFlag = false
                    if prevOrig then
                        local viaOrig = E.ResolveTrackedSpellOrigin(prevOrig, sid)
                        if LookupEpoch() ~= startEpoch then
                            reentered = true
                            break
                        end
                        if IsUsableTrackedSpellID(viaOrig) and viaOrig == sid then
                            res = sid
                            viaOrigFlag = true
                        end
                    end
                    if not viaOrigFlag then
                        res = E.ResolveTrackedSpellID(sid)
                        -- Re-entrancy guard: ResolveTrackedSpellID may trigger a lazy CDM rebuild
                        -- that re-enters NormalizeElement on the same element. Retry once against
                        -- the freshly updated element state instead of writing stale resolutions.
                        if LookupEpoch() ~= startEpoch then
                            reentered = true
                            break
                        end
                        -- Guard against cyclic alias oscillation (e.g. 344 <-> 355) when an entry
                        -- carries a saved origin unknown in the current catalog: keep sid stable
                        -- instead of alternating every refresh.
                        if prevOrig and IsUsableTrackedSpellID(sid) and IsUsableTrackedSpellID(res) and res ~= sid then
                            local isCycle = E.IsAliasCycle(sid, res, startEpoch)
                            if isCycle == nil then
                                reentered = true
                                break
                            end
                            if isCycle then res = sid end
                        end
                    end
                    resolvedSpells[i] = res
                    resolvedViaOrig[i] = viaOrigFlag
                    anyMoves = anyMoves
                        or (IsUsableTrackedSpellID(sid) and IsUsableTrackedSpellID(res) and res ~= sid)
                end
                if anyMoves and not reentered then
                    E.SettleTrackedSpells(nSpells, origSpells, resolvedSpells, prevOrigs, resolvedViaOrig, e)
                    reentered = LookupEpoch() ~= startEpoch
                end
                if not reentered and type(e.onlyMineSpells) == "table" then
                    for spellID in pairs(e.onlyMineSpells) do
                        if IsUsableTrackedSpellID(spellID)
                            and not IsStoredSpell(spellID, origSpells, resolvedSpells, nSpells)
                        then
                            strays[strayLen + 1], strays[strayLen + 2] = spellID, E.ResolveTrackedSpellID(spellID)
                            strayLen = strayLen + 2
                            maxStrays = math.max(maxStrays, strayLen)
                            if LookupEpoch() ~= startEpoch then
                                reentered = true
                                break
                            end
                        end
                    end
                end
                if not reentered then
                    break
                end
            end
            if not reentered then
                local prevMissing = type(e.healthTint) == "table" and type(e.healthTint.missing) == "table"
                    and e.healthTint.missing or nil
                local prevSources = type(e.sourceSpells) == "table" and e.sourceSpells or nil
                local anyChanged = false
                if anyMoves then
                    for i = 1, nSpells do
                        local spellID, resolved = origSpells[i], resolvedSpells[i]
                        if IsUsableTrackedSpellID(spellID) and IsUsableTrackedSpellID(resolved) and resolved ~= spellID then
                            anyChanged = true
                            break
                        end
                    end
                end
                -- A settled element is done here, and must not have allocated anything
                local prepared = anyChanged and PrepareMove(e)
                for i = 1, nSpells do
                    e.spells[i] = resolvedSpells[i]
                end
                if anyChanged then
                    mutated = true
                    spellRemap = {}
                    for i = 1, nSpells do
                        local spellID, resolved = origSpells[i], resolvedSpells[i]
                        if IsUsableTrackedSpellID(spellID) and IsUsableTrackedSpellID(resolved)
                            and spellRemap[spellID] == nil
                        then
                            spellRemap[spellID] = resolved
                        end
                    end
                    if prepared then
                        MoveEntries(prepared, spellRemap)
                        movedEntries = prepared.entries
                    end
                    if prevMissing then
                        local movedFrom = {}
                        local nextMissing = {}
                        for i = 1, nSpells do
                            local spellID = origSpells[i]
                            local resolved = resolvedSpells[i]
                            if IsUsableTrackedSpellID(spellID) and IsUsableTrackedSpellID(resolved) and resolved ~= spellID then
                                movedFrom[spellID] = true
                            end
                        end
                        for k, v in pairs(prevMissing) do
                            if not movedFrom[k] then
                                nextMissing[k] = v
                            end
                        end
                        for i = 1, nSpells do
                            local spellID = origSpells[i]
                            local resolved = resolvedSpells[i]
                            if IsUsableTrackedSpellID(spellID) and IsUsableTrackedSpellID(resolved)
                                and resolved ~= spellID and prevMissing[spellID] == true
                            then
                                nextMissing[resolved] = true
                            end
                        end
                        e.healthTint.missing = nextMissing
                    end
                    local prevAliasBySpell = aliasSourcesByElement[e]
                    local nextAliasBySpell
                    local nextSources
                    for i = 1, nSpells do
                        local spellID = origSpells[i]
                        local resolved = resolvedSpells[i]
                        if IsUsableTrackedSpellID(spellID) and IsUsableTrackedSpellID(resolved) then
                            local orig = prevSources and prevSources[spellID]
                            if resolved ~= spellID and not IsUsableTrackedSpellID(orig) then
                                orig = spellID
                            end
                            if IsUsableTrackedSpellID(orig) and orig ~= resolved then
                                nextSources = nextSources or {}
                                if nextSources[resolved] == nil or spellID == resolved then
                                    nextSources[resolved] = orig
                                end
                            end
                            -- Preserve intermediate remapped IDs bound to their originating
                            -- spell (e.g. 300->344 then 344->{355,366}) so linked alias
                            -- families remain reachable while removed entries never leak.
                            local priorEntry = prevAliasBySpell and prevAliasBySpell[spellID]
                            local priorAliases = (type(priorEntry) == "table"
                                and type(priorEntry.aliases) == "table"
                                and IsUsableTrackedSpellID(orig)
                                and priorEntry.origin == orig)
                                and priorEntry.aliases or nil
                            if IsUsableTrackedSpellID(orig) and orig ~= resolved
                                and (priorAliases or (resolved ~= spellID and orig ~= spellID))
                            then
                                nextAliasBySpell = nextAliasBySpell or {}
                                local bucket = nextAliasBySpell[resolved]
                                if not bucket or spellID == resolved then
                                    bucket = { origin = orig, aliases = {} }
                                    nextAliasBySpell[resolved] = bucket
                                end
                                if bucket.origin == orig then
                                    if priorAliases then
                                        for aid in pairs(priorAliases) do
                                            if aid ~= resolved then bucket.aliases[aid] = true end
                                        end
                                    end
                                    if resolved ~= spellID then
                                        bucket.aliases[spellID] = true
                                    end
                                end
                            end
                        end
                    end
                    prevOrigList = origSpells
                    prevOrigLen = nSpells
                    e.sourceSpells = nextSources
                    aliasSourcesByElement[e] = nextAliasBySpell
                    if type(e.auraSounds) == "table" then
                        local prevRemap, prevSnap, prevRanks = ReadValidPendingSoundRemap(e)
                        local composed = {}
                        local composedRanks = {}
                        if prevRemap then
                            for k, v in pairs(prevRemap) do
                                local nextV = spellRemap[v]
                                local prevR = (prevRanks and prevRanks[k]) or ((k == v) and 0 or 1)
                                if nextV ~= nil then
                                    composed[k] = nextV
                                    composedRanks[k] = prevR + ((nextV == v) and 0 or 1)
                                else
                                    composed[k] = v
                                    composedRanks[k] = prevR
                                end
                            end
                        end
                        for k, v in pairs(spellRemap) do
                            if composed[k] == nil then
                                composed[k] = v
                                composedRanks[k] = (k == v) and 0 or 1
                            end
                        end
                        e._pendingSoundRemap = {
                            map = composed,
                            ranks = composedRanks,
                            snap = prevSnap or SnapshotAuraSounds(e.auraSounds),
                        }
                        pendingSoundTargets[e] = e.auraSounds
                    end
                elseif prevSources then
                    local hasRemaining = false
                    for k, v in pairs(prevSources) do
                        local found = false
                        if IsUsableTrackedSpellID(k) and IsUsableTrackedSpellID(v) and v ~= k then
                            for i = 1, nSpells do
                                local sp = e.spells[i]
                                if IsUsableTrackedSpellID(sp) and sp == k then
                                    found = true
                                    break
                                end
                            end
                        end
                        if not found then
                            prevSources[k] = nil
                            mutated = true
                        else
                            hasRemaining = true
                        end
                    end
                    if not hasRemaining then
                        e.sourceSpells = nil
                    end
                    if aliasSourcesByElement[e] then
                        E.PruneTrackedSpellAliases(e)
                    end
                elseif aliasSourcesByElement[e] then
                    aliasSourcesByElement[e] = nil
                end
            end
        elseif e.sourceSpells ~= nil or aliasSourcesByElement[e] ~= nil then
            if e.sourceSpells ~= nil then mutated = true end
            e.sourceSpells = nil
            aliasSourcesByElement[e] = nil
        end
        if not reentered and type(e.onlyMineSpells) == "table" then
            local needOnlyMineRebuild = false
            local activeList = type(e.spells) == "table" and e.spells or nil
            local activeLen = activeList and #activeList or 0
            for spellID in pairs(e.onlyMineSpells) do
                local resolved = ResolveOnlyMineKey(spellID, spellRemap, activeList, activeLen, strays, strayLen)
                if not IsUsableTrackedSpellID(resolved) or resolved ~= spellID then
                    needOnlyMineRebuild = true
                    break
                end
            end
            if needOnlyMineRebuild then
                mutated = true
                local normalizedOnlyMine = {}
                local bestOnlyMinePrio = {}
                local bestOnlyMineKey = {}
                for spellID, value in pairs(e.onlyMineSpells) do
                    local resolved = ResolveOnlyMineKey(spellID, spellRemap, activeList, activeLen, strays, strayLen)
                    if IsUsableTrackedSpellID(resolved) then
                        local prio = 0
                        local keyNum = IsUsableTrackedSpellID(spellID) and spellID or math.huge
                        if IsUsableTrackedSpellID(spellID) then
                            if spellID == resolved then
                                local wasPrev = (prevOrigList == nil)
                                if not wasPrev then
                                    for i = 1, prevOrigLen do
                                        local prevID = prevOrigList[i]
                                        if IsUsableTrackedSpellID(prevID) and prevID == spellID then
                                            wasPrev = true
                                            break
                                        end
                                    end
                                end
                                prio = wasPrev and 3 or 1
                            elseif spellRemap and spellRemap[spellID] == resolved then
                                prio = 2
                            end
                        end
                        if bestOnlyMinePrio[resolved] == nil
                            or prio > bestOnlyMinePrio[resolved]
                            or (prio == bestOnlyMinePrio[resolved] and keyNum < bestOnlyMineKey[resolved])
                        then
                            normalizedOnlyMine[resolved] = value
                            bestOnlyMinePrio[resolved] = prio
                            bestOnlyMineKey[resolved] = keyNum
                        end
                    end
                end
                e.onlyMineSpells = normalizedOnlyMine
            end
        end
        if movedEntries then NoteMergedSettings(e, movedEntries) end
        if origSpells then
            PutBackList(origSpells, maxSpells)
            PutBackList(resolvedSpells, maxSpells)
            PutBackList(resolvedViaOrig, maxSpells)
            PutBackList(prevOrigs, maxSpells)
            PutBackList(strays, maxStrays)
        end
        if mutated then
            E._elementRevisions[e] = (E._elementRevisions[e] or 0) + 1
        end
    end
    if e.dispelBorderMode ~= "stealable" and e.dispelBorderMode ~= "all" then
        e.dispelBorderMode = "debuffs"
    end
    local dur = e.duration
    if type(dur) == "table" and type(dur.pandemicColor) == "table" then
        if e.pandemicGlow == nil then
            local c = dur.pandemicColor
            e.pandemicGlow = { color = { c[1] or 1, c[2] or 0.85, c[3] or 0.2, 1 } }
        end
        dur.pandemicColor = nil
    end
    if e.applyToRoles == nil then e.applyToRoles = "all" end
    return e
end

-- Where the IDs that sounds are saved under have moved, and how often. Nil if none has.
function E.ReadPendingSoundRemap(e)
    local remap, _, ranks = ReadValidPendingSoundRemap(e)
    return remap, ranks
end

-- For whoever stores the sounds where that moves them
function E.ConsumePendingSoundRemap(e)
    e._pendingSoundRemap = nil
    pendingSoundTargets[e] = nil
end

local function AskAuraSounds(e)
    if type(e.auraSounds) ~= "table" then return {} end
    local remap, ranks = E.ReadPendingSoundRemap(e)
    return ResolveAuraSounds(e, remap, ranks, true)
end

function E.NormalizeAuraSounds(e)
    if type(e.auraSounds) ~= "table" then
        E.ConsumePendingSoundRemap(e)
        return nil
    end
    local auraSounds = E.AskCatalog(AskAuraSounds, e)
    E.ConsumePendingSoundRemap(e)
    e.auraSounds = next(auraSounds) and auraSounds or nil
    return e.auraSounds
end

local ROLE_GATE_TO_ASSIGNED = { tank = "TANK", healer = "HEALER", dps = "DAMAGER" }
function E.ElementAppliesToRole(element, frameRole, isSelf)
    local gate = element and element.applyToRoles
    if gate == nil or gate == "all" then return true end
    if gate == "me" then return isSelf == true end
    local want = ROLE_GATE_TO_ASSIGNED[gate]
    if not want then return true end
    return frameRole == want
end

local WHAT_TO_SHOW_KEYS = {
    HELPFUL = { "all", "mine", "defensives", "important", "purgeable", "whitelist" },
    HARMFUL = { "all", "dispellable", "crowdControl", "important", "boss", "roleBoss", "encounter", "whitelist" },
}

function E.WhatToShowKeys(auraType)
    return WHAT_TO_SHOW_KEYS[auraType] or WHAT_TO_SHOW_KEYS.HELPFUL
end

local function clearShowFields(e)
    e.filterMode = "off"
    e.filterFlags = {}
    e.classifications = defaultClassifications(e.auraType)
    e.onlyMine = false
    e.dispelFilterMode = "off"
    e.dispelTypes = {}
    e.gateStealable = nil
    e.gateBossAura = nil
    e.gatePriorityAura = nil
    e.gateRoleAura = nil
    e.gateBossOrRoleAura = nil
    e.gateEncounterDebuffs = nil
end

function E.ApplyWhatToShow(element, key)
    clearShowFields(element)
    if key == "mine" then
        element.onlyMine = true
    elseif key == "defensives" then
        element.filterMode = "classify"
        element.classifications = { bigDefensive = true, externalDefensive = true }
    elseif key == "important" then
        element.filterMode = "classify"
        element.classifications = { important = true }
    elseif key == "purgeable" then
        element.gateStealable = true
    elseif key == "dispellable" then
        element.filterMode = "classify"
        element.classifications = { dispellable = true }
    elseif key == "crowdControl" then
        element.filterMode = "classify"
        element.classifications = { crowdControl = true }
    elseif key == "boss" then
        element.gateBossAura = true
    elseif key == "roleBoss" then
        element.gateBossOrRoleAura = true
    elseif key == "encounter" and element.auraType == "HARMFUL" then
        element.gateEncounterDebuffs = true
        element.nameplateOnly = false
        element.hidePermanent = false
        element.maxDurationSec = 0
    elseif key == "whitelist" then
        element.filterMode = "whitelist"
    end
    return element
end

local function onlyClassKeys(tbl, wanted)
    local want = {}
    for _, k in ipairs(wanted) do want[k] = true; if tbl[k] ~= true then return false end end
    for k, v in pairs(tbl) do
        if v == true and not want[k] then return false end
    end
    return true
end

function E.DeriveWhatToShow(element)
    local mode = element.filterMode or "off"
    if element.gateEncounterDebuffs == true and element.auraType == "HARMFUL" and mode ~= "off" then
        return "custom"
    end
    if mode == "whitelist" then return "whitelist" end
    if mode == "flags" then return "custom" end
    if mode == "classify" then
        local c = element.classifications or {}
        if onlyClassKeys(c, { "bigDefensive", "externalDefensive" }) then return "defensives" end
        if onlyClassKeys(c, { "important" }) then return "important" end
        if onlyClassKeys(c, { "crowdControl" }) then return "crowdControl" end
        if onlyClassKeys(c, { "dispellable" }) then return "dispellable" end
        return "custom"
    end
    if next(element.filterFlags or {}) ~= nil then return "custom" end
    if element.dispelFilterMode == "exclude" then return "custom" end
    if element.gatePriorityAura == true or element.gateRoleAura == true then return "custom" end
    local mods = {}
    if element.onlyMine == true then mods[#mods + 1] = "mine" end
    if element.gateStealable == true then mods[#mods + 1] = "purgeable" end
    if element.gateBossAura == true then mods[#mods + 1] = "boss" end
    if element.gateBossOrRoleAura == true then mods[#mods + 1] = "roleBoss" end
    if element.gateEncounterDebuffs == true and element.auraType == "HARMFUL" then mods[#mods + 1] = "encounter" end
    if element.dispelFilterMode == "include" then mods[#mods + 1] = "dispellable" end
    if #mods == 0 then return "all" end
    if #mods == 1 then return mods[1] end
    return "custom"
end

local HELPFUL_ONLY_TOKENS = { RAID_IN_COMBAT = true }

local VALID_FILTER_TOKENS = {
    HELPFUL = true, HARMFUL = true, RAID = true, INCLUDE_NAME_PLATE_ONLY = true,
    PLAYER = true, CANCELABLE = true, MAW = true,
    EXTERNAL_DEFENSIVE = true, CROWD_CONTROL = true, RAID_IN_COMBAT = true,
    RAID_PLAYER_DISPELLABLE = true, BIG_DEFENSIVE = true,
    IMPORTANT = true, DISPELLABLE = true,
}
E.VALID_FILTER_TOKENS = VALID_FILTER_TOKENS

local NON_NEGATABLE_TOKENS = { INCLUDE_NAME_PLATE_ONLY = true, MAW = true }

local function IsKnownFilterString(filterString)
    if type(filterString) ~= "string" or filterString == "" then return false end
    local any = false
    for component in filterString:gmatch("[^| ]+") do
        any = true
        local negated = component:sub(1, 1) == "!"
        local tok = negated and component:sub(2) or component
        if tok == "" then return false end
        if not VALID_FILTER_TOKENS[tok] then return false end
    end
    return any
end
E.IsKnownFilterString = IsKnownFilterString

function E.CanonicalizeFilterString(filterString)
    if not IsKnownFilterString(filterString) then
        return filterString
    end
    local reqSeen, excSeen = {}, {}
    local req, exc = {}, {}
    local polarity
    for component in filterString:gmatch("[^| ]+") do
        local negated = component:sub(1, 1) == "!"
        local tok = (negated and component:sub(2) or component):upper()
        if negated then
            if not excSeen[tok] then excSeen[tok] = true; exc[#exc + 1] = tok end
        elseif (tok == "HELPFUL" or tok == "HARMFUL") and not polarity then
            polarity = tok
        elseif not reqSeen[tok] then
            reqSeen[tok] = true; req[#req + 1] = tok
        end
    end
    table.sort(req)
    table.sort(exc)
    local parts = {}
    if polarity then parts[#parts + 1] = polarity end
    for i = 1, #req do parts[#parts + 1] = req[i] end
    for i = 1, #exc do parts[#parts + 1] = "!" .. exc[i] end
    return table.concat(parts, "|")
end

local function AppendNameplateOnly(element, out)
    if not element.nameplateOnly then return out end
    for i = 1, #out do
        if not out[i]:find("INCLUDE_NAME_PLATE_ONLY", 1, true) then
            out[i] = out[i] .. "|INCLUDE_NAME_PLATE_ONLY"
        end
    end
    if #out == 0 then
        out[1] = (element.auraType or "HELPFUL") .. "|INCLUDE_NAME_PLATE_ONLY"
    end
    return out
end

local function HasFilterToken(filterString, want)
    for component in filterString:gmatch("[^| ]+") do
        if component == want then return true end
    end
    return false
end

-- onlyMine must ride the filter string, not just candidate filters: the
-- engine enforces PLAYER on secret (in-combat) aura data, while the Lua-side
-- isFromPlayerOrPlayerPet candidate filter cannot discriminate there.
local function AppendPlayerOnly(element, out)
    if element.onlyMine ~= true then return out end
    for i = 1, #out do
        if not HasFilterToken(out[i], "PLAYER") then
            out[i] = out[i] .. "|PLAYER"
        end
    end
    if #out == 0 then
        out[1] = (element.auraType or "HELPFUL") .. "|PLAYER"
    end
    return out
end

function E.CompileFilters(element)
    local out = {}
    if element.filterMode == "flags" then
        local flags = element.filterFlags or {}
        local harmful = (element.auraType == "HARMFUL")
        local req, exc = {}, {}
        for tok, v in pairs(flags) do
            if VALID_FILTER_TOKENS[tok] and not (harmful and HELPFUL_ONLY_TOKENS[tok]) then
                if v == true then
                    req[#req + 1] = tok
                elseif v == "exclude" and not NON_NEGATABLE_TOKENS[tok] then
                    exc[#exc + 1] = "!" .. tok
                end
            end
        end
        if #req > 0 or #exc > 0 then
            table.sort(req)
            table.sort(exc)
            local parts = { element.auraType or "HELPFUL" }
            for i = 1, #req do parts[#parts + 1] = req[i] end
            for i = 1, #exc do parts[#parts + 1] = exc[i] end
            out[1] = table.concat(parts, "|")
        end
        return AppendPlayerOnly(element, AppendNameplateOnly(element, out))
    end
    if element.filterMode ~= "classify" then return AppendPlayerOnly(element, AppendNameplateOnly(element, out)) end
    local harmful = (element.auraType == "HARMFUL")
    local map = harmful and DEBUFF_CLASSIFICATION_MAP or BUFF_CLASSIFICATION_MAP
    local priority = harmful and DEBUFF_CLASSIFICATION_PRIORITY or BUFF_CLASSIFICATION_PRIORITY
    local classifications = element.classifications or {}
    local seen = {}
    local handled = {}
    local requireAcc, excludeAcc = {}, {}
    for _, key in ipairs(priority) do
        handled[key] = true
        local comp = ClassificationComponent(map[key])
        if comp and IsClassificationEnabled(classifications, key) then
            local reqSeen, excSeen = {}, {}
            local req, exc = {}, {}
            local ownNegated = comp:sub(1, 1) == "!"
            local ownTok = ownNegated and comp:sub(2) or comp
            if ownNegated then
                excSeen[ownTok] = true; exc[#exc + 1] = ownTok
            else
                reqSeen[ownTok] = true; req[#req + 1] = ownTok
            end
            for tok in pairs(requireAcc) do
                if not reqSeen[tok] then reqSeen[tok] = true; req[#req + 1] = tok end
            end
            for tok in pairs(excludeAcc) do
                if not excSeen[tok] then excSeen[tok] = true; exc[#exc + 1] = tok end
            end
            local unsatisfiable = false
            for i = 1, #req do
                if excSeen[req[i]] then unsatisfiable = true; break end
            end
            if not unsatisfiable then
                table.sort(req)
                table.sort(exc)
                local parts = { element.auraType or "HELPFUL" }
                for i = 1, #req do parts[#parts + 1] = req[i] end
                for i = 1, #exc do parts[#parts + 1] = "!" .. exc[i] end
                local fs = table.concat(parts, "|")
                if not seen[fs] then seen[fs] = true; out[#out + 1] = fs end
            end

            local negTok, becomesRequired = NegateComponent(comp)
            if becomesRequired then
                requireAcc[negTok] = true
            else
                excludeAcc[negTok] = true
            end
        end
    end
    for key, entry in pairs(map) do
        if not handled[key] and IsClassificationEnabled(classifications, key) then
            if type(entry) == "table" then
                for _, fs in ipairs(entry) do
                    if not seen[fs] then seen[fs] = true; out[#out + 1] = fs end
                end
            else
                if not seen[entry] then seen[entry] = true; out[#out + 1] = entry end
            end
        end
    end
    return AppendPlayerOnly(element, AppendNameplateOnly(element, out))
end

function E.CompileCandidateFilters(element)
    local cf = nil
    local function ensure()
        if not cf then cf = {} end
        return cf
    end
    if element.onlyMine == true then
        ensure().isFromPlayerOrPlayerPet = true
    end
    if element.gateEncounterDebuffs == true and element.auraType == "HARMFUL" then
        ensure().isFromPlayerOrPlayerPet = false
        cf.excludeSpellIDs = {
            [57723] = true,
            [80354] = true,
            [57724] = true,
            [390435] = true,
            [264689] = true,
            [160455] = true,
            [95809] = true,
            [124255] = true,
            [71041] = true,
            [206151] = true,
        }
    end
    local maxDur = tonumber(element.maxDurationSec) or 0
    if maxDur > 0 then
        ensure().maxDuration = maxDur
    elseif element.hidePermanent == true then
        ensure().maxDuration = 999999
    end
    if element.filterMode == "whitelist" and type(element.whitelist) == "table" and next(element.whitelist) then
        local inc = {}
        for sid, on in pairs(element.whitelist) do
            if on then inc[sid] = true end
        end
        if next(inc) then ensure().includeSpellIDs = inc end
    end
    if type(element.blacklist) == "table" and next(element.blacklist) then
        local exc = cf and cf.excludeSpellIDs or {}
        for sid, on in pairs(element.blacklist) do
            if on then exc[sid] = true end
        end
        if next(exc) then ensure().excludeSpellIDs = exc end
    end
    local dmode = element.dispelFilterMode
    if dmode == "include" or dmode == "exclude" then
        local types = element.dispelTypes
        if types == "mine" then
            local DR = ns and ns.QUI_DispelRoles
            local ok, mine = false, nil
            if DR and type(DR.PlayerDispelSchools) == "function" then
                ok, mine = pcall(DR.PlayerDispelSchools)
            end
            types = (ok and type(mine) == "table" and mine)
                or { Magic = true, Curse = true, Disease = true, Poison = true }
            if dmode == "include" and next(types) == nil then
                types = { ["QUI-none"] = true }
            end
        end
        if type(types) == "table" then
            local set = {}
            for name, on in pairs(types) do
                if on then set[name] = true end
            end
            if next(set) then
                if dmode == "include" then
                    ensure().includeDispelTypes = set
                else
                    ensure().excludeDispelTypes = set
                end
            end
        end
    end
    if element.gateStealable == true then ensure().isStealable = true end
    if element.gateBossAura == true then ensure().isBossAura = true end
    if element.gatePriorityAura == true then ensure().isPriorityAura = true end
    if element.gateRoleAura == true then ensure().isRoleAura = true end
    if element.gateBossOrRoleAura == true then ensure().isBossOrRoleAura = true end
    return cf
end

function E.EnsureSeeded(auras, defaultBucketFn)
    if type(auras) ~= "table" then return end

    if not auras._specBucketsNormalized and type(auras.elements) == "table" then
        auras._specBucketsNormalized = true
        local drop = {}
        for key, bucket in pairs(auras.elements) do
            if key ~= "*" and type(bucket) == "table" and #bucket == 0 then
                drop[#drop + 1] = key
            end
        end
        for _, key in ipairs(drop) do
            auras.elements[key] = nil
        end
    end

    if not auras._elementIDsBackfilled and type(auras.elements) == "table" then
        auras._elementIDsBackfilled = true
        local seen = {}
        for _, bucket in pairs(auras.elements) do
            if type(bucket) == "table" then
                for _, e in ipairs(bucket) do
                    local id = type(e) == "table" and e.id
                    if id ~= nil then
                        seen[id] = true
                        local n = type(id) == "string" and tonumber(id:match("^e(%d+)$"))
                        if n and n > idCounter then idCounter = n end
                    end
                end
            end
        end
        for _, bucket in pairs(auras.elements) do
            if type(bucket) == "table" then
                local inBucket = {}
                for _, e in ipairs(bucket) do
                    if type(e) == "table" then
                        if e.id == nil or inBucket[e.id] then
                            local newId = nextId()
                            while seen[newId] do newId = nextId() end
                            e.id = newId
                            seen[newId] = true
                        end
                        inBucket[e.id] = true
                    end
                end
            end
        end
    end

    if type(auras.elements) == "table" then
        for _, bucket in pairs(auras.elements) do
            if type(bucket) == "table" then
                for _, e in ipairs(bucket) do E.NormalizeElement(e) end
            end
        end
    end

    if auras.elementsSeeded then return end
    auras.elementsSeeded = true
    auras.elements = auras.elements or {}
    if auras.elements["*"] == nil then
        local bucket = defaultBucketFn and defaultBucketFn() or {}
        for _, e in ipairs(bucket) do E.NormalizeElement(e) end
        auras.elements["*"] = bucket
    end
end

function E.NormalizeSingleStripBucket(store, auraType)
    if type(store) ~= "table" or type(store.elements) ~= "table" then
        return false
    end
    local bucket = store.elements["*"]
    if type(bucket) ~= "table" then
        return false
    end
    local firstIndex
    for i = 1, #bucket do
        local e = bucket[i]
        if type(e) == "table" and e.mode == "filterStrip" then
            firstIndex = i
            break
        end
    end
    if not firstIndex then
        return false
    end
    local changed = false
    for i = #bucket, firstIndex + 1, -1 do
        local e = bucket[i]
        if type(e) == "table" and e.mode == "filterStrip" then
            table.remove(bucket, i)
            changed = true
        end
    end
    local strip = bucket[firstIndex]
    if auraType and strip.auraType ~= auraType then
        strip.auraType = auraType
        changed = true
    end
    if strip.enabled ~= true then
        strip.enabled = true
        changed = true
    end
    return changed
end

function E.ActiveElementsForSpec(auras, specID, out)
    if out then
        for i = #out, 1, -1 do out[i] = nil end
    else
        out = {}
    end
    local elements = auras and auras.elements
    if not elements then return out end
    local bucket
    if specID ~= nil and elements[specID] ~= nil then bucket = elements[specID]
    else bucket = elements["*"] end
    if bucket then
        for _, e in ipairs(bucket) do
            if e.enabled ~= false then out[#out + 1] = e end
        end
    end
    return out
end

function E.MaxBucketElementCount(auras)
    local elements = auras and auras.elements
    if type(elements) ~= "table" then return 0 end
    local max = 0
    for key, bucket in pairs(elements) do
        if (key == "*" or type(key) == "number")
            and type(bucket) == "table" and #bucket > max then
            max = #bucket
        end
    end
    return max
end

function E.HasSpecOverride(elements, bucketKey)
    return bucketKey ~= nil and bucketKey ~= "*"
        and type(elements) == "table" and elements[bucketKey] ~= nil
end

function E.EnableSpecOverride(auras, bucketKey)
    if type(auras) ~= "table" or bucketKey == nil or bucketKey == "*" then return end
    auras.elements = auras.elements or {}
    if auras.elements[bucketKey] ~= nil then return end
    local src = auras.elements["*"] or {}
    local copy = {}
    for _, e in ipairs(src) do
        local c = deepCopyTable(e)
        if type(c.id) ~= "string" or c.id:match("^e%d+$") then
            c.id = nextId()
        end
        copy[#copy + 1] = c
    end
    auras.elements[bucketKey] = copy
end

function E.DisableSpecOverride(auras, bucketKey)
    if type(auras) ~= "table" or bucketKey == nil or bucketKey == "*" then return end
    if type(auras.elements) == "table" then
        auras.elements[bucketKey] = nil
    end
end

return E
