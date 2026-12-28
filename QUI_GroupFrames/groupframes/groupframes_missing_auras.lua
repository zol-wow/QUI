local _, ns = ...
local E = ns.AuraElements
local H = ns.Helpers
local SafeValue = H.SafeValue
local IsSecretValue = _G.issecretvalue or H.IsSecretValue
local type, tonumber, pairs, ipairs, next = type, tonumber, pairs, ipairs, next
local wipe, math_max, math_floor = wipe, math.max, math.floor
local Missing = {}
ns.QUI_GFMissingAuras = Missing

local EMPTY_TABLE = {}
local EMPTY_SPEC = { empty = true }
local GUID_UNAVAILABLE = {}

-- Generation-scoped compiled element & role-plan caches (live only; preview is
-- always compiled fresh). Shared across all group/raid frames so 20-40 frames
-- reuse the same candidate filter tables and resolved spell icons. Invalidated
-- on spell/talent/spec/entering-world/CDM-rebuild events, NormalizeElement
-- mutations, and QUI_GroupFrameAuras._configGeneration changes. Never caches
-- secret or transient-nil spell probes.
local spellGen = 0
local cachedConfigGen = -1
local cachedSpellGen = -1
local cachedCdmIdxVer = -1
local cachedCdmMapGen = -1
local compiledElementsLive = setmetatable({}, { __mode = "k" })
local rolePlanLive = {}

local function InvalidateSpells()
    spellGen = spellGen + 1
end
Missing.InvalidateSpells = InvalidateSpells

if CreateFrame then
    local spellFrame = CreateFrame("Frame")
    spellFrame:RegisterEvent("SPELLS_CHANGED")
    spellFrame:RegisterEvent("COOLDOWN_VIEWER_DATA_LOADED")
    spellFrame:RegisterEvent("COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED")
    spellFrame:RegisterEvent("COOLDOWN_VIEWER_TABLE_HOTFIXED")
    spellFrame:RegisterEvent("PLAYER_TALENT_UPDATE")
    spellFrame:RegisterEvent("PLAYER_ENTERING_WORLD")
    if spellFrame.RegisterUnitEvent then
        spellFrame:RegisterUnitEvent("PLAYER_SPECIALIZATION_CHANGED", "player")
    else
        spellFrame:RegisterEvent("PLAYER_SPECIALIZATION_CHANGED")
    end
    spellFrame:SetScript("OnEvent", InvalidateSpells)
end

local function GetConfigGen()
    local GFA = ns.QUI_GroupFrameAuras
    return (GFA and GFA._configGeneration) or 0
end

local function GetElementRevision(element)
    return (E and E.ElementRevision and E.ElementRevision(element)) or 0
end

local function GetCDMVersions()
    local idx = ns.CDMIndex
    local idxVer = (idx and idx.Version and idx.Version()) or 0
    local sd = ns.CDMSpellData
    local mapGen = (sd and sd.mapGen) or 0
    return idxVer, mapGen
end

local function ReadPlainUnitGUID(unit)
    local getGUID = _G.UnitGUID
    if not getGUID then return GUID_UNAVAILABLE end
    if not unit then return nil end
    local guid = getGUID(unit)
    if IsSecretValue(guid) or type(guid) ~= "string" then
        return nil -- @secret-policy: reject-secret-value — skip diff-gate when GUID unreadable
    end
    return guid
end

local function EnsureCacheGeneration(configGen, cdmIdxVer, cdmMapGen)
    if cachedConfigGen ~= configGen
        or cachedSpellGen ~= spellGen
        or cachedCdmIdxVer ~= cdmIdxVer
        or cachedCdmMapGen ~= cdmMapGen then
        wipe(compiledElementsLive)
        wipe(rolePlanLive)
        cachedConfigGen = configGen
        cachedSpellGen = spellGen
        cachedCdmIdxVer = cdmIdxVer
        cachedCdmMapGen = cdmMapGen
    end
end

local function ElementSpecMatchesSource(spec, element)
    if not spec or not element then return false end
    if spec.skipped then
        return spec.srcEnabled == (element.enabled ~= false)
            and spec.srcMode == element.mode
            and spec.srcAuraType == element.auraType
            and spec.srcShowMissing == element.showWhenMissing
            and spec.srcDisplayType == element.displayType
            and spec.srcApplyToRoles == element.applyToRoles
    end
    if spec.srcMode ~= element.mode
        or spec.srcAuraType ~= element.auraType
        or spec.srcShowMissing ~= element.showWhenMissing
        or spec.srcDisplayType ~= element.displayType
        or spec.srcApplyToRoles ~= element.applyToRoles
        or spec.srcOnlyMine ~= element.onlyMine
        or spec.srcElemRev ~= GetElementRevision(element)
        or spec.srcOnlyMineRef ~= element.onlyMineSpells then
        return false
    end
    if element.onlyMineSpells ~= nil and type(element.onlyMineSpells) ~= "table" then
        return false
    end
    local spells = element.spells
    if spec.srcSpellsRef ~= spells then return false end
    local spellsLen = type(spells) == "table" and #spells or -1
    if spec.srcSpellsLen ~= spellsLen then return false end
    return true
end

local function PlanElementsStillMatch(plan, elements, count)
    if not plan or plan.srcCount ~= count then return false end
    local src = plan.src
    local specs = plan.allSpecs
    for i = 1, count do
        local e = elements[i]
        if src[i] ~= e then return false end
        if specs[i] ~= nil and not ElementSpecMatchesSource(specs[i], e) then
            return false
        end
    end
    return true
end

local function SnapshotElementSource(spec, element)
    spec.srcMode = element.mode
    spec.srcAuraType = element.auraType
    spec.srcShowMissing = element.showWhenMissing
    spec.srcDisplayType = element.displayType
    spec.srcApplyToRoles = element.applyToRoles
    spec.srcOnlyMine = element.onlyMine
    spec.srcElemRev = GetElementRevision(element)
    spec.srcOnlyMineRef = element.onlyMineSpells
    if element.onlyMineSpells ~= nil and type(element.onlyMineSpells) ~= "table" then
        return false
    end
    local spells = element.spells
    spec.srcSpellsRef = spells
    spec.srcSpellsLen = type(spells) == "table" and #spells or -1
    return true
end

local function GetRoleBucket(roleCache, role, isSelf, create)
    local selfIdx = isSelf and 2 or 1
    local byRole = roleCache[selfIdx]
    if not byRole then
        if not create then return nil end
        byRole = {}
        roleCache[selfIdx] = byRole
    end
    local rKey = role or false
    local bucket = byRole[rKey]
    if not bucket and create then
        bucket = {}
        byRole[rKey] = bucket
    end
    return bucket
end

-- The native layout is one pixel wide when empty. A match advances the
-- clipping window past the entire badge, including the widest frame border.
-- Only the window moves. Its scriptless child stays anchored to the real
-- icon position or health fill. Never inspect a button or the layout rect.
local WINDOW = 1024
local LAYOUT_TEMPLATE = "DisableUntrustedLayoutScriptsTemplate"
local function InitializeButton(button)
    button:EnableMouse(false)
    button:SetSize(1, 1)
    button:SetAlpha(0)
end

local function NewCell(frame, preview)
    local root = CreateFrame("Frame", nil, frame)
    root:Hide()
    local cell = { root = root, parent = root, art = {} }
    if not preview then
        local container = CreateFrame("AuraContainer", nil, root, "CustomAuraContainerTemplate")
        container:SetSize(WINDOW + 1, 1)
        container:SetPoint("TOPLEFT", root)
        container:SetEditModePreviewEnabled(false)
        local clip = CreateFrame("Frame", nil, root, LAYOUT_TEMPLATE)
        clip:SetSize(WINDOW, WINDOW)
        clip:SetClipsChildren(true)
        clip:SetPoint("TOPLEFT", container, "TOPRIGHT", -1, 0)
        cell.parent, cell.container = clip, container
        cell.groups = 0
    end
    return cell
end

local function BindGroup(cell, index, filters)
    local container = cell.container
    local key = "buff" .. index
    local filter = filters.isFromPlayerOrPlayerPet and "HELPFUL|PLAYER" or "HELPFUL"
    if index > cell.groups then
        container:AddAuraGroup(key, filter, {
            maxFrameCount = 1, candidateFilters = filters,
            layout = { elementWidth = WINDOW + 1, elementHeight = 1 },
            initializeFrame = InitializeButton,
        })
        cell.groups = index
    else
        container:SetAuraGroupFilterString(key, filter)
        container:SetAuraGroupCandidateFilters(key, filters)
        container:SetAuraGroupEnabled(key, true)
    end
end

local function BindCell(cell, unit, any, mine)
    local container = cell.container
    container:SetUnit(unit)
    BindGroup(cell, 1, any or mine)
    if any and mine then
        BindGroup(cell, 2, mine)
    elseif cell.groups == 2 then
        container:SetAuraGroupEnabled("buff2", false)
    end
    container:SetEnabled(true)
end

local function StyleIcon(badge, icon, profile)
    local edge = badge.edge or badge:CreateTexture(nil, "BACKGROUND")
    badge.edge = edge
    edge:SetAllPoints(badge)
    local border = profile.borderColor or EMPTY_TABLE
    edge:SetColorTexture(border[1] or 0, border[2] or 0, border[3] or 0, border[4] or 1)
    edge:SetShown(profile.showBorder)
    local inset = profile.showBorder and profile.borderSize or 0
    local tex = badge.texture
    tex:ClearAllPoints()
    tex:SetPoint("TOPLEFT", badge, "TOPLEFT", inset, -inset)
    tex:SetPoint("BOTTOMRIGHT", badge, "BOTTOMRIGHT", -inset, inset)
    tex:SetTexture(icon)
    tex:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    tex:SetDesaturated(true)
end

local function StyleCell(cell, frame, element, index, icon, priority, bottomPad)
    local kind = element.displayType
    local root = cell.root
    local badge = cell.art[kind]
    if not badge then
        badge = CreateFrame("Frame", nil, cell.parent, LAYOUT_TEMPLATE)
        badge:SetAllPoints(root)
        cell.art[kind] = badge
    end
    if cell.active ~= badge then
        if cell.active then cell.active:Hide() end
        cell.active = badge
        badge:Show()
    end
    local bar = frame.healthBar
    local level = frame:GetFrameLevel() + ns.QUI_GroupFrameChrome.LEVELS.AURA_HOST
    local color = element.color or EMPTY_TABLE
    root:ClearAllPoints()
    if kind == "border" then
        local size = math_max(1, tonumber(element.border and element.border.thickness) or 2)
        local anchor = bar or frame
        root:SetPoint("TOPLEFT", anchor, "TOPLEFT", -size, size)
        root:SetPoint("BOTTOMRIGHT", anchor, "BOTTOMRIGHT", size, -size)
        ns.QUI_GroupFrameAuraRender:StyleBorderSlot(badge, anchor, size, color, priority)
    elseif kind == "healthTint" then
        local fill = bar and bar:GetStatusBarTexture()
        if not fill then return false end
        root:SetAllPoints(bar)
        level = bar:GetFrameLevel() + 1
        local tint = badge.tint or badge:CreateTexture(nil, "OVERLAY")
        badge.tint = tint
        tint:ClearAllPoints()
        tint:SetAllPoints(fill)
        tint:SetColorTexture(color[1] or 1, color[2] or 1, color[3] or 1, color[4] or 1)
    else
        local layout = ns.QUI_GroupFrameIconLayout
        local p = ns.AuraGlue.ElementProfile(element)
        local vertical = p.grow == "UP" or p.grow == "DOWN"
        local wrap = p.wrap
        if vertical then wrap = p.anchor:find("RIGHT") and "LEFT" or "RIGHT" end
        local dx, dy = layout.CalculateSlotOffset(index, p.iconSize, p.spacing, p.grow,
            p.maxIcons, p.maxPerRow, wrap, p.rowSpacing)
        if bottomPad and p.anchor:find("BOTTOM") then dy = dy + bottomPad end
        root:SetSize(p.iconSize, p.iconSize)
        root:SetPoint(layout.GetIconAnchorForGrow(p.anchor, p.grow), frame, p.anchor,
            p.offsetX + dx, p.offsetY + dy)
        local tex = badge.texture or badge:CreateTexture(nil, "ARTWORK")
        badge.texture = tex
        if kind == "square" then
            tex:SetAllPoints(badge)
            tex:SetColorTexture(color[1] or 1, color[2] or 1, color[3] or 1, color[4] or 1)
        else
            StyleIcon(badge, icon, p)
        end
    end
    badge:SetFrameLevel(level)
    return true
end

function Missing.Eligible(unit)
    if IsSecretValue(unit) or type(unit) ~= "string"
        or not (unit == "player" or unit:match("^party%d+$") or unit:match("^raid%d+$")) then
        return false
    end
    return SafeValue(UnitExists(unit)) == true
        and SafeValue(UnitIsConnected(unit)) == true
        and SafeValue(UnitIsDeadOrGhost(unit), true) == false
        and SafeValue(UnitIsVisible(unit)) == true
        and SafeValue(UnitCanAssist("player", unit)) == true
        and SafeValue(UnitPhaseReason(unit), true) == nil
end

-- Some aura IDs are aliases of a learned cast. A missing spellbook entry
-- alone is insufficient to identify the cast, especially after a spec swap.
-- Returns (isKnown, retryable) so secret or transient-nil results are never cached.
local function KnownSpell(id)
    local retryable = false
    if C_SpellBook and C_SpellBook.IsSpellKnown then
        local rawKnown = C_SpellBook.IsSpellKnown(id)
        if IsSecretValue(rawKnown) then
            retryable = true
        elseif rawKnown == true then
            return true, false
        elseif rawKnown == nil then
            retryable = true
        end
    end
    local catalog = ns.CDMCatalog
    if catalog and catalog.IsCooldownViewerReady and not catalog.IsCooldownViewerReady() then
        retryable = true
    end
    local entry = ns.CDMIndex and ns.CDMIndex.Get(id)
    if entry and catalog and catalog.GetCooldownInfo then
        local info = catalog.GetCooldownInfo(entry.cooldownID)
        if info then
            local rawInfoKnown = info.isKnown
            if IsSecretValue(rawInfoKnown) then
                return false, true -- @secret-policy: reject-secret-value — never cache secret spell-known probe
            end
            if rawInfoKnown == true then
                return true, retryable
            end
        else
            retryable = true
        end
    end
    return false, retryable
end

local function Candidates(element, id, preview)
    if IsSecretValue(id) then
        return nil, nil, true -- @secret-policy: reject-secret-value — never cache secret spell ID
    end
    if type(id) ~= "number" or id <= 0 or id ~= math_floor(id) then return nil, nil, false end
    if not (C_Spell and C_Spell.DoesSpellExist) then return nil, nil, true end
    local rawExist = C_Spell.DoesSpellExist(id)
    if IsSecretValue(rawExist) then
        return nil, nil, true -- @secret-policy: reject-secret-value — never cache secret DoesSpellExist result
    end
    if rawExist == nil then return nil, nil, true end
    if rawExist ~= true then return nil, nil, false end
    if element.onlyMineSpells ~= nil and type(element.onlyMineSpells) ~= "table" then return nil, nil, false end
    local mine = E.EffectiveOnlyMine(element, id)
    if IsSecretValue(mine) then
        return nil, nil, true -- @secret-policy: reject-secret-value — never cache secret caster-policy value
    end
    if type(mine) ~= "boolean" then return nil, nil, false end
    local retryable = false
    if not preview and mine then
        local known, knownRetryable = KnownSpell(id)
        if knownRetryable then retryable = true end
        if not known then return nil, nil, retryable end
    end
    local ids, lookupFailed = E.TrackedSpellCandidates(id)
    if lookupFailed then retryable = true end
    if not next(ids) then return nil, nil, true end
    return ids, mine, retryable
end

local function Activate(state, frame, element, index, icon, priority, bottomPad, any, mine)
    local n = state.count + 1
    local cell = state[n]
    if not cell then
        cell = NewCell(frame, state.preview)
        state[n] = cell
    end
    if not StyleCell(cell, frame, element, index, icon, priority, bottomPad) then
        return false
    end
    if cell.container then
        -- Wait for the range sink to receive a fresh answer for this unit.
        cell.root:SetAlpha(0)
        BindCell(cell, state.unit, any, mine)
    end
    state.count = n
    cell.root:Show()
    return true
end

local function CompileElement(element, preview)
    if not preview then
        local cached = compiledElementsLive[element]
        if cached ~= nil and ElementSpecMatchesSource(cached, element) then
            return cached, false
        end
    end

    local spells = element.spells
    if type(spells) ~= "table" or #spells == 0 then
        if not preview then
            local emptySpec = { empty = true }
            if SnapshotElementSource(emptySpec, element) then
                compiledElementsLive[element] = emptySpec
                return emptySpec, false
            end
        end
        return EMPTY_SPEC, false
    end

    local displayType = element.displayType
    local shared = displayType == "healthTint" or displayType == "border"
    local retryable = false
    local any, mine, items

    for i = 1, #spells do
        local id = spells[i]
        local ids, onlyMine, candRetryable = Candidates(element, id, preview)
        if candRetryable then retryable = true end
        if shared then
            -- All candidates must be checkable to conclude that none match.
            -- One group per caster policy preserves per-spell overrides.
            if not ids then
                if not preview and not retryable then
                    local emptySpec = { empty = true }
                    if SnapshotElementSource(emptySpec, element) then
                        compiledElementsLive[element] = emptySpec
                        return emptySpec, false
                    end
                end
                return EMPTY_SPEC, retryable
            end
            if onlyMine then
                mine = mine or { includeSpellIDs = {}, isFromPlayerOrPlayerPet = true }
            else
                any = any or { includeSpellIDs = {} }
            end
            local filters = onlyMine and mine or any
            for candidate in pairs(ids) do filters.includeSpellIDs[candidate] = true end
        elseif ids then
            local icon
            if displayType == "icon" then
                local rawIcon = C_Spell and C_Spell.GetSpellTexture and C_Spell.GetSpellTexture(id)
                if IsSecretValue(rawIcon) then
                    retryable = true
                elseif rawIcon == nil then
                    retryable = true
                else
                    icon = rawIcon
                end
            end
            if icon or displayType == "square" then
                items = items or {}
                items[#items + 1] = {
                    index = i,
                    icon = icon,
                    filters = { includeSpellIDs = ids, isFromPlayerOrPlayerPet = onlyMine or nil },
                }
            end
        end
    end

    local spec
    if shared then
        spec = { shared = true, any = any, mine = mine }
    elseif items then
        spec = { shared = false, items = items }
    else
        spec = { empty = true }
    end

    if not preview and not retryable then
        if SnapshotElementSource(spec, element) then
            compiledElementsLive[element] = spec
        else
            retryable = true
        end
    end
    return spec, retryable
end

local MAX_ROLE_BUCKET_PLANS = 8

local function SameSourceElementRefs(plan, elements, count)
    if not plan or plan.srcCount ~= count then return false end
    local src = plan.src
    for i = 1, count do
        if src[i] ~= elements[i] then return false end
    end
    return true
end

local function GetCompiledPlan(elements, role, isSelf, preview)
    local n = #elements
    local bucket
    local replaceIndex = nil
    if not preview then
        bucket = GetRoleBucket(rolePlanLive, role, isSelf, false)
        if bucket then
            for b = 1, #bucket do
                local plan = bucket[b]
                if PlanElementsStillMatch(plan, elements, n) then
                    return plan, false
                end
                if not replaceIndex and SameSourceElementRefs(plan, elements, n) then
                    replaceIndex = b
                end
            end
        end
    end

    local src = {}
    local allSpecs = {}
    local entries = {}
    local anyRetryable = false
    for priority = 1, n do
        local element = elements[priority]
        src[priority] = element
        if E.SupportsMissingIndicator(element) and E.ElementAppliesToRole(element, role, isSelf) then
            local spec, retryable = CompileElement(element, preview)
            if retryable then anyRetryable = true end
            allSpecs[priority] = spec
            if not spec.empty then
                entries[#entries + 1] = {
                    element = element,
                    priority = priority,
                    spec = spec,
                }
            end
        elseif not preview then
            allSpecs[priority] = {
                empty = true,
                skipped = true,
                srcEnabled = element.enabled ~= false,
                srcMode = element.mode,
                srcAuraType = element.auraType,
                srcShowMissing = element.showWhenMissing,
                srcDisplayType = element.displayType,
                srcApplyToRoles = element.applyToRoles,
            }
        end
    end

    local plan = { src = src, srcCount = n, allSpecs = allSpecs, entries = entries }
    if not preview and not anyRetryable then
        bucket = bucket or GetRoleBucket(rolePlanLive, role, isSelf, true)
        if replaceIndex then
            bucket[replaceIndex] = plan
        elseif #bucket >= MAX_ROLE_BUCKET_PLANS then
            local cursor = (bucket._nextEvict or 0) % MAX_ROLE_BUCKET_PLANS + 1
            bucket._nextEvict = cursor
            bucket[cursor] = plan
        else
            bucket[#bucket + 1] = plan
        end
    end
    return plan, anyRetryable
end

function Missing.Clear(frame)
    local state = frame._quiMissingAuras
    if not state then return end
    -- Invalidate completion BEFORE any cell mutation so an error mid-clear
    -- never leaves hidden cells marked complete and suppressing recovery.
    state.complete = false
    state.plan = nil
    for i = 1, state.count do
        local cell = state[i]
        cell.root:Hide()
        if cell.container then cell.container:SetEnabled(false) end
    end
    state.count = 0
    state.unit = nil
    state.guid = nil
    state.eligible = nil
    state.complete = nil
    state.configGen = nil
    state.spellGen = nil
    state.cdmIdxVer = nil
    state.cdmMapGen = nil
    state.hadRetryable = nil
end

local function Sync(frame, unit, elements, role, isSelf, preview, bottomPad)
    local n = #elements
    local state = frame._quiMissingAuras
    if n == 0 then
        if state and (state.count > 0 or state.unit ~= nil or state.eligible ~= nil) then
            Missing.Clear(frame)
        end
        return
    end

    -- @secret-policy: collapse-only — unreadable role/isSelf fall back safely
    if IsSecretValue(role) then role = nil end
    if IsSecretValue(isSelf) then isSelf = false end

    local isPreview = preview == true
    local eligible = isPreview or Missing.Eligible(unit)
    local configGen = GetConfigGen()
    local curSpellGen = spellGen
    local cdmIdxVer, cdmMapGen = GetCDMVersions()

    if not state then
        state = { count = 0, preview = isPreview }
        frame._quiMissingAuras = state
    end

    if not eligible then
        if state.count > 0 then
            Missing.Clear(frame)
        end
        if IsSecretValue(unit) then
            state.unit = nil -- @secret-policy: reject-secret-value — never retain secret unit token
        else
            state.unit = unit
        end
        state.guid = nil
        state.role, state.isSelf = role, isSelf
        state.preview = isPreview
        state.eligible = false
        state.complete = true
        state.configGen = configGen
        state.spellGen = curSpellGen
        state.cdmIdxVer = cdmIdxVer
        state.cdmMapGen = cdmMapGen
        state.bottomPad = bottomPad
        state.plan = nil
        state.hadRetryable = nil
        return
    end

    local curGuid = not isPreview and ReadPlainUnitGUID(unit) or nil

    -- Fast diff-gate for live frames: skip container teardown/rebind and styling
    -- only when the prior Sync completed cleanly and every key + element matches.
    if not isPreview
        and state.complete == true
        and curGuid ~= nil
        and state.guid == curGuid
        and state.unit == unit
        and state.role == role
        and state.isSelf == isSelf
        and state.eligible == true
        and state.preview == false
        and state.configGen == configGen
        and state.spellGen == curSpellGen
        and state.cdmIdxVer == cdmIdxVer
        and state.cdmMapGen == cdmMapGen
        and state.bottomPad == bottomPad
        and not state.hadRetryable
        and PlanElementsStillMatch(state.plan, elements, n) then
        return
    end

    -- Mark incomplete BEFORE and AFTER clearing so any error or styling
    -- failure leaves state.complete explicitly false for combat-end recovery.
    state.complete = false
    if state.count > 0 then
        Missing.Clear(frame)
    end
    state.complete = false

    state.unit, state.role, state.isSelf = unit, role, isSelf
    state.preview = isPreview
    state.eligible = true
    state.guid = curGuid
    state.configGen = configGen
    state.spellGen = curSpellGen
    state.cdmIdxVer = cdmIdxVer
    state.cdmMapGen = cdmMapGen
    state.bottomPad = bottomPad

    if not isPreview then
        EnsureCacheGeneration(configGen, cdmIdxVer, cdmMapGen)
    end
    local plan, anyRetryable = GetCompiledPlan(elements, role, isSelf, isPreview)
    state.plan = not isPreview and plan or nil
    state.hadRetryable = anyRetryable or nil

    local allActivated = true
    local entries = plan.entries
    for i = 1, #entries do
        local entry = entries[i]
        local spec = entry.spec
        if spec.shared then
            if not Activate(state, frame, entry.element, 1, nil, entry.priority, bottomPad, spec.any, spec.mine) then
                allActivated = false
            end
        else
            local items = spec.items
            for j = 1, #items do
                local item = items[j]
                if not Activate(state, frame, entry.element, item.index, item.icon,
                    entry.priority, bottomPad, item.filters) then
                    allActivated = false
                end
            end
        end
    end

    if not isPreview and allActivated and not anyRetryable and curGuid ~= nil then
        state.complete = true
    end
end

function Missing.Sync(frame, unit, elements, role, isSelf)
    Sync(frame, unit, elements, role, isSelf, false)
end

function Missing.Preview(frame, elements, role, isSelf, bottomPad)
    local missing, regular = {}, {}
    for _, element in ipairs(elements) do
        if element.mode == "tracked" and element.showWhenMissing == true then
            missing[#missing + 1] = element
        else
            regular[#regular + 1] = element
        end
    end
    Sync(frame, nil, missing, role, isSelf, true, bottomPad)
    return regular
end

function Missing.ApplyRange(frame, inRange)
    local state = frame._quiMissingAuras
    if not (state and state.unit) then return end
    if not IsSecretValue(inRange) and inRange == nil then inRange = false end
    for i = 1, state.count do
        state[i].root:SetAlphaFromBoolean(inRange, 1, 0)
    end
end
