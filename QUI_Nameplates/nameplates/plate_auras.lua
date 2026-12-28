local ADDON_NAME, ns = ...
local NP = ns.QUI_Nameplates
if not NP then return end

local QUICore = ns.Addon

local type = type
local pcall = pcall

local NPAuras = {}
NP.Auras = NPAuras

local EMPTY_ELEMENTS = {}
local DEFAULT_TINT_COLOR = { 1, 1, 1, 1 }

function NPAuras.IsContextEnabled(auraSettings, instanceKind)
    if not auraSettings then return true end
    if instanceKind == "raid" then
        return auraSettings.enableRaid ~= false
    elseif instanceKind == "dungeon" then
        return auraSettings.enableDungeon ~= false
    end
    return auraSettings.enableWorld ~= false
end

local function GetAuraElements()
    return ns.AuraElements or (_G.QUI and _G.QUI.AuraElements)
end

local function GetAuraSkin()
    return _G.QUI and _G.QUI.AuraSkin
end

function NPAuras.StyleTint(slotFrame, plate, element, level)
    local healthBar = plate and plate.healthBar
    local fill = healthBar and healthBar.GetStatusBarTexture and healthBar:GetStatusBarTexture()
    if not fill then return end

    local cover = slotFrame._quiFeederTint
    if not cover then
        cover = slotFrame:CreateTexture(nil, "OVERLAY")
        -- Shared feeder slots are alpha-muted. Dedicated tint frames and
        -- previews should follow the plate's normal fading.
        if not level and cover.SetIgnoreParentAlpha then cover:SetIgnoreParentAlpha(true) end
        slotFrame._quiFeederTint = cover
    end

    cover:ClearAllPoints()
    cover:SetAllPoints(fill)
    cover:SetTexture((fill.GetTexture and fill:GetTexture()) or "Interface\\Buttons\\WHITE8x8")
    local color = element.color or DEFAULT_TINT_COLOR
    cover:SetVertexColor(color[1] or 1, color[2] or 1, color[3] or 1, 1)
    cover:SetAlpha(color[4] or 1)
    cover:Show()
    slotFrame:SetFrameStrata(healthBar:GetFrameStrata())
    slotFrame:SetFrameLevel((healthBar:GetFrameLevel() or 1) + (level or 1))
end

local function AttachFeederTint(slotFrame, element)
    local container = slotFrame and slotFrame.GetParent and slotFrame:GetParent()
    local plate = container and container.GetParent and container:GetParent()
    NPAuras.StyleTint(slotFrame, plate, element)
end

local function DetachFeederTint(slotFrame)
    local cover = slotFrame and slotFrame._quiFeederTint
    if cover then cover:Hide() end
end

function NPAuras.DefaultNameplateBucket()
    local E = GetAuraElements()
    if not (E and E.NewFilterStripElement) then return {} end

    local debuffs = E.NewFilterStripElement("HARMFUL")
    debuffs.iconSize = 26
    debuffs.maxIcons = 5
    debuffs.spacing = 2
    debuffs.growDirection = "RIGHT"
    debuffs.anchor = "TOP"
    debuffs.offsetX = 0
    debuffs.offsetY = 20
    debuffs.onlyMine = true
    debuffs.nameplateOnly = true
    if type(debuffs.duration) == "table" then debuffs.duration.fontSize = 12 end
    if type(debuffs.stack) == "table" then debuffs.stack.fontSize = 11 end

    local buffs = E.NewFilterStripElement("HELPFUL")
    buffs.iconSize = 24
    buffs.maxIcons = 4
    buffs.spacing = 2
    buffs.growDirection = "RIGHT"
    buffs.anchor = "TOP"
    buffs.offsetX = 0
    buffs.offsetY = 50
    buffs.nameplateOnly = true
    if type(buffs.duration) == "table" then buffs.duration.fontSize = 12 end
    if type(buffs.stack) == "table" then buffs.stack.fontSize = 12 end

    local cc = E.NewFilterStripElement("HARMFUL")
    cc.iconSize = 24
    cc.maxIcons = 3
    cc.spacing = 2
    cc.growDirection = "LEFT"
    cc.anchor = "LEFT"
    cc.offsetX = -4
    cc.offsetY = 0
    if type(cc.duration) == "table" then cc.duration.fontSize = 12 end
    if type(cc.stack) == "table" then cc.stack.fontSize = 12 end
    E.ApplyWhatToShow(cc, "crowdControl")

    return { debuffs, buffs, cc }
end
NP.DefaultNameplateBucket = NPAuras.DefaultNameplateBucket

local function IsDebuffTintElement(element)
    return type(element) == "table" and element.mode == "tracked"
        and element.displayType == "healthTint" and element.auraType == "HARMFUL"
        and element.enabled ~= false
end

-- Bounded by NP.appearanceGen so discarded settings tables release immediately on refresh.
local resolvedCache = setmetatable({}, { __mode = "k" })
local resolvedCacheGen = nil
local IsSecretValue = ns.Helpers and ns.Helpers.IsSecretValue or _G.issecretvalue

local function ClearTable(t)
    if wipe then
        wipe(t)
    else
        for k in pairs(t) do t[k] = nil end
    end
end

function NPAuras.InvalidateCache()
    resolvedCacheGen = nil
    ClearTable(resolvedCache)
end

function NPAuras.GetOriginalSpellID(element, spellID)
    if IsSecretValue and IsSecretValue(spellID) then
        return nil -- @secret-policy: reject-secret-value
    end
    local map = type(element) == "table" and type(element.sourceSpells) == "table" and element.sourceSpells or nil
    if not map or spellID == nil then return nil end
    local orig = map[spellID]
    if IsSecretValue and IsSecretValue(orig) then
        return nil -- @secret-policy: reject-secret-value
    end
    if type(orig) ~= "number" or orig <= 0 or orig % 1 ~= 0 then
        return nil
    end
    return orig
end

local function IsResolvedEntryValid(entry, auras, bucket, E, gen)
    if entry.gen ~= gen or entry.E ~= E or entry.seeded ~= (auras.elementsSeeded == true) then
        return false
    end
    if entry.bucket ~= bucket then return false end
    local n = #bucket
    if entry.bucketLen ~= n or #entry.all ~= entry.allLen then return false end
    local snap = entry.snap
    local snapEnabled = entry.snapEnabled
    local snapTint = entry.snapTint
    for i = 1, n do
        local e = bucket[i]
        if e ~= snap[i] then return false end
        local enabled = type(e) == "table" and e.enabled ~= false
        if enabled ~= snapEnabled[i] then return false end
        if enabled and IsDebuffTintElement(e) ~= snapTint[i] then return false end
    end
    return true
end

local function ResolveElementsEntry(settings, ignoreContext)
    local gen = NP.appearanceGen
    if resolvedCacheGen ~= gen then
        ClearTable(resolvedCache)
        resolvedCacheGen = gen
    end

    local auras = settings and settings.auras
    local isEphemeral = false
    if auras ~= nil then
        if type(auras) ~= "table" or auras.enabled == false then return nil end
    else
        auras = {}
        isEphemeral = true
    end
    if not ignoreContext then
        local context = NP.Extras.GetContext()
        if not NPAuras.IsContextEnabled(auras, context.instanceKind) then return nil end
    end
    local E = GetAuraElements()
    if not E then return nil end

    local entry
    if not isEphemeral then
        local elemsTable = auras.elements
        local bucket = type(elemsTable) == "table" and elemsTable["*"] or nil
        entry = resolvedCache[auras]
        if entry and type(bucket) == "table" and IsResolvedEntryValid(entry, auras, bucket, E, gen) then
            return entry
        end
    end

    if type(auras.elements) ~= "table" then auras.elements = {} end
    if E.EnsureSeeded then
        E.EnsureSeeded(auras, NPAuras.DefaultNameplateBucket)
    end
    local bucket = auras.elements["*"]
    if type(bucket) ~= "table" then return nil end

    if not entry then
        entry = {
            all = {},
            ordinary = {},
            tints = {},
            snap = {},
            snapEnabled = {},
            snapTint = {},
        }
        if not isEphemeral then
            resolvedCache[auras] = entry
        end
    end

    local all = entry.all
    local ordinary = entry.ordinary
    local tints = entry.tints
    local snap = entry.snap
    local snapEnabled = entry.snapEnabled
    local snapTint = entry.snapTint

    local n = #bucket
    local allN, ordN, tintN = 0, 0, 0
    for i = 1, n do
        local e = bucket[i]
        local enabled = type(e) == "table" and e.enabled ~= false
        local isTint = enabled and IsDebuffTintElement(e) or false
        snap[i] = e
        snapEnabled[i] = enabled
        snapTint[i] = isTint
        if enabled then
            allN = allN + 1
            all[allN] = e
            if isTint then
                tintN = tintN + 1
                tints[tintN] = e
            else
                ordN = ordN + 1
                ordinary[ordN] = e
            end
        end
    end
    for i = n + 1, #snap do
        snap[i] = nil
        snapEnabled[i] = nil
        snapTint[i] = nil
    end
    for i = allN + 1, #all do all[i] = nil end
    for i = ordN + 1, #ordinary do ordinary[i] = nil end
    for i = tintN + 1, #tints do tints[i] = nil end

    entry.gen = gen
    entry.E = E
    entry.seeded = auras.elementsSeeded == true
    entry.bucket = bucket
    entry.bucketLen = n
    entry.allLen = allN
    return entry
end

function NPAuras.ResolveElements(settings, ignoreContext)
    local entry = ResolveElementsEntry(settings, ignoreContext)
    return entry and entry.all or EMPTY_ELEMENTS
end

function NPAuras.ResolveTintsForPlate(plate)
    if not plate or (NP.IsLightweightMode and NP.IsLightweightMode(plate.npRenderMode)) then
        return EMPTY_ELEMENTS
    end
    local settings = NP.GetTypeSettings and NP.GetTypeSettings(plate)
    local entry = ResolveElementsEntry(settings)
    return entry and entry.tints or EMPTY_ELEMENTS
end

local ApplyElementPass

local function ProfileFor(element)
    local AuraGlue = ns.AuraGlue
    return AuraGlue.ElementProfile(element)
end

local function OnContainerReady(container)
    container._quiFeederAttach = AttachFeederTint
    container._quiFeederDetach = DetachFeederTint
end

local function AnchorContainer(container, host, element, profile)
    local AuraSkin = GetAuraSkin()
    container:ClearAllPoints()
    container:SetPoint(AuraSkin.LayoutAnchor(profile), host.healthBar,
        element.anchor or "TOP",
        QUICore:Pixels(element.offsetX or 0, host),
        QUICore:Pixels(element.offsetY or 0, host))
end

local function ReapplyOnRegen(p)
    ApplyElementPass(p, true)
end

local function OnIncomplete(host)
    local AuraGlue = ns.AuraGlue
    if AuraGlue then
        AuraGlue.QueueRegenWork(host, ReapplyOnRegen)
    end
end

local passOpts = {
    unit = nil,
    allowCreate = false,
    cancelEligible = false,
    profileFor = ProfileFor,
    onContainerReady = OnContainerReady,
    anchorContainer = AnchorContainer,
    onIncomplete = OnIncomplete,
}

ApplyElementPass = function(plate, allowCreate)
    if not plate or not plate.unit then return end
    local AuraSurface = ns.AuraSurface
    local AuraSkin = GetAuraSkin()
    local AuraGlue = ns.AuraGlue
    if not (AuraSurface and AuraSkin and AuraGlue) then return end

    local debuffTints = NP.DebuffTints
    local ordinary, tints
    if NP.IsLightweightMode(plate.npRenderMode) then
        ordinary = EMPTY_ELEMENTS
        tints = EMPTY_ELEMENTS
    else
        local settings = NP.GetTypeSettings(plate)
        local entry = ResolveElementsEntry(settings)
        if entry then
            if debuffTints then
                ordinary = entry.ordinary
                tints = entry.tints
            else
                ordinary = entry.all
                tints = EMPTY_ELEMENTS
            end
        else
            ordinary = EMPTY_ELEMENTS
            tints = EMPTY_ELEMENTS
        end
    end

    if debuffTints then
        if debuffTints.ApplySplit then
            debuffTints.ApplySplit(plate, tints)
        else
            local combined = {}
            for i = 1, #ordinary do combined[i] = ordinary[i] end
            for i = 1, #tints do combined[#combined + 1] = tints[i] end
            debuffTints.Apply(plate, combined)
            ordinary = combined
        end
    end

    passOpts.unit = plate.unit
    passOpts.allowCreate = allowCreate == true
    AuraSurface.ApplyElementPass(plate, ordinary, passOpts)
    passOpts.unit = nil
end

function NPAuras.ApplyAppearance(plate)
    if InCombatLockdown() then
        local ok = ns.SafeCall("best-effort-style", ApplyElementPass, plate, true)
        if not ok then
            local AuraGlue = ns.AuraGlue
            if AuraGlue then
                AuraGlue.QueueRegenWork(plate, ReapplyOnRegen)
            end
        end
        return
    end
    ApplyElementPass(plate, true)
end

function NPAuras.Clear(plate)
    if NP.DebuffTints then NP.DebuffTints.Clear(plate) end
    local pool = plate and plate._quiAuraContainers
    if not pool then return end
    for i = 1, #pool do
        local container = pool[i]
        pcall(container.SetEnabled, container, false)
        container:Hide()
    end
end
