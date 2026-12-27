local ADDON_NAME, ns = ...

-- Dispel overlay feeder: engine-driven presence for the healer dispel overlay
-- and cleanse glow. The Lua aura cache freezes whenever ShouldAurasBeSecret
-- (instanced combat), which is exactly when dispels matter, so — like the
-- healthTint feeders in aura_slots — the overlay art is parented into hidden
-- secure aura slots and the engine's (possibly secret) show/hide of the slot
-- decides whether it renders. Colors ride AddDispelTypeTexture with a custom
-- per-type color map, so the engine also picks the right user color without
-- Lua ever observing the aura's dispel type.
--
-- Slot buttons carry DenyTaintedAccessWhenAurasAreSecret: writes into the
-- slot subtree are refused while auras are secret, and no addon script
-- handler may exist anywhere in it or the engine refuses SetShown with
-- secret presence. Consequently ALL art creation/styling happens out of
-- secrecy (Sync reports incomplete otherwise and the caller requeues), and
-- the art is scriptless. CustomAuraButtonTemplate has no visual regions of
-- its own, so the slots are NOT alpha-muted (unlike aura_slots' pooled
-- healthTint feeders, which must smother leftover art from other display
-- styles) — the art inherits the group frame's alpha and follows
-- out-of-range/offline fading exactly like the legacy overlay did.
local F = {}
ns.QUI_GFDispelFeeder = F

local Chrome = ns.QUI_GroupFrameChrome
local LEVELS = (Chrome and Chrome.LEVELS) or { DISPEL = 8 }

local DISPEL_STYLES = Enum and Enum.CustomAuraButtonDispelTypeTextureStyle
local STYLE_PRESERVE_ASSET = (DISPEL_STYLES and DISPEL_STYLES.PreserveAsset) or 3
local STYLE_ICON = (DISPEL_STYLES and DISPEL_STYLES.Icon) or 2
local STYLE_CUSTOM_ASSET = (DISPEL_STYLES and DISPEL_STYLES.CustomAsset) or 4

-- An aura can never have a max duration of 0, so this candidate filter keeps
-- an unwanted slot permanently empty (slots are add-only; same trick as
-- aura_slots' PARK_FILTER).
local PARK_FILTER = { maxDuration = 0 }

-- RAID on harmful auras means "the player can dispel" (AuraUtil.AuraFilters),
-- matching ClassifyDispellable's HARMFUL|RAID probe and the PLAYER_DISPELLABLE
-- scope's promise. RAID_PLAYER_DISPELLABLE is broader — "someone in the
-- player's raid can dispel" — and would light non-actionable overlays.
local BY_ME_FILTER = "HARMFUL|RAID"
local ALL_TYPED_FILTER = "HARMFUL"
-- Enrage rides along like the legacy _dispel.ReadableType did (it renders in
-- the Bleed color via the map alias below).
local ALL_TYPED_CF = {
    includeDispelTypes = {
        Magic = true, Curse = true, Disease = true, Poison = true, Bleed = true,
        Enrage = true,
    },
}

local DISPEL_TYPES = Chrome.DISPEL_ICON_TYPES
local SYMBOL_KEYS = { "symbol1", "symbol2", "symbol3", "symbol4", "symbol5" }
local SYMBOL_ASSETS = {}
for _, typeName in ipairs(DISPEL_TYPES) do
    SYMBOL_ASSETS[typeName] = { asset = Chrome.DISPEL_ICON_ATLASES[typeName] }
end
SYMBOL_ASSETS.Enrage = SYMBOL_ASSETS.Bleed

-- One awareness slot per dispel type: the engine hands each slot a single
-- aura, so a shared slot would let an actionable Magic debuff crowd out a
-- concurrent non-actionable Bleed. The candidate-filter API has no per-aura
-- "player can dispel this" probe (RAID exists only as an aura-query filter
-- token), so an actionable aura also paints its type's gradient — under the
-- full overlay of the same color, where the extra signal stays truthful.
-- Bleed and Enrage share a slot; they alias to one color via the map below.
local GRADIENT_SLOTS = {
    { key = "typedMagic", cf = { includeDispelTypes = { Magic = true } } },
    { key = "typedCurse", cf = { includeDispelTypes = { Curse = true } } },
    { key = "typedDisease", cf = { includeDispelTypes = { Disease = true } } },
    { key = "typedPoison", cf = { includeDispelTypes = { Poison = true } } },
    { key = "typedBleed",
        cf = { includeDispelTypes = { Bleed = true, Enrage = true } } },
}

-- White alpha ramp (opaque bottom -> transparent top) the engine tints with
-- the dispel-type color for the BY_ME_PLUS_TYPED awareness gradient.
local Helpers = ns.Helpers
local GRADIENT_TEXTURE = ((Helpers and Helpers.AssetPath)
    or "Interface\\AddOns\\QUI\\assets\\") .. "dispel_gradient.tga"

local function AurasAreSecret()
    return C_Secrets and C_Secrets.ShouldAurasBeSecret and C_Secrets.ShouldAurasBeSecret()
end

local function InCombat()
    return InCombatLockdown and InCombatLockdown()
end

-- Overlay config colors are stored as {r, g, b, a} arrays; the engine's
-- customDispelColorMap wants {r=, g=, b=} keyed by dispel type name. "None"
-- mirrors the legacy fallback-to-Magic for auras without a readable type,
-- and Enrage aliases Bleed exactly like _dispel.ReadableType did.
function F.BuildColorMap(colors)
    if type(colors) ~= "table" then return nil end
    local map = {}
    for _, typeName in ipairs(DISPEL_TYPES) do
        local c = colors[typeName]
        if type(c) == "table" then
            map[typeName] = { r = c[1] or 1, g = c[2] or 1, b = c[3] or 1 }
        end
    end
    if map.Bleed then map.Enrage = map.Bleed end
    if map.Magic then map.None = map.Magic end
    if next(map) == nil then return nil end
    return map
end

local function PixelSize(frame)
    local QUICore = ns.Addon
    local px = QUICore and QUICore.GetPixelSize and QUICore:GetPixelSize(frame)
    if type(px) == "number" and px > 0 then return px end
    return 1
end

-- Scriptless slot hygiene. No alpha muting: the template carries no visual
-- regions, and an untouched slot alpha lets the attached art inherit the
-- group frame's fading (out of range, offline) like the legacy overlay.
local function PrepareSlot(slot)
    slot:SetSize(1, 1)
    if slot.EnableMouse then slot:EnableMouse(false) end
    if slot.SetMouseClickEnabled then slot:SetMouseClickEnabled(false) end
end

local function EnsureArtTexture(slot, art, key, layer)
    local tex = art[key]
    if not tex then
        tex = slot:CreateTexture(nil, layer)
        if tex.DisablePixelSnap then tex:DisablePixelSnap() end
        art[key] = tex
    end
    return tex
end

local BORDER_EDGES = { "top", "bottom", "left", "right" }

local function BindIcon(slot, art, host, settings, index, slots)
    local icon = EnsureArtTexture(slot, art, "icon", "ARTWORK")
    -- SetAlpha survives the engine's asset swap and vertex color reset.
    Chrome.LayoutDispelIcon(icon, host, settings, index, slots)
    if slot.AddDispelTypeTexture then
        slot:AddDispelTypeTexture(icon, {
            style = slots and STYLE_CUSTOM_ASSET or STYLE_ICON,
            customDispelAssetMap = slots and SYMBOL_ASSETS or nil,
            showWhenHarmful = true,
            showWhenHelpful = false,
        })
    end
    icon:Show()
end

-- Build/refresh the overlay art inside the visual slot and (re)bind it to the
-- engine's dispel-type tinting. Must only run while auras are not secret.
local function StyleVisualSlot(slot, host, dispelCfg, borderOn, iconOn)
    PrepareSlot(slot)
    local art = slot._quiDispelArt
    if not art then
        art = {}
        slot._quiDispelArt = art
    end

    local colorMap = F.BuildColorMap(dispelCfg and dispelCfg.colors)
    local opacity = (dispelCfg and dispelCfg.opacity) or 0.8
    local fillOpacity = (dispelCfg and dispelCfg.fillOpacity) or 0
    local borderSize = PixelSize(host) * ((dispelCfg and dispelCfg.borderSize) or 3)

    if slot.ClearDispelTypeTextures then slot:ClearDispelTypeTextures() end

    local borderOpts = {
        style = STYLE_PRESERVE_ASSET,
        showWhenHarmful = true,
        showWhenHelpful = false,
        showWithoutDispelType = true,
    }
    if colorMap then borderOpts.customDispelColorMap = colorMap end

    -- The engine owns registered dispel-type textures from AddDispelTypeTexture
    -- onward and rewrites their alpha when it shows them, so SetAlpha cannot
    -- carry the configured opacity (in-game confirmed: the fill rendered fully
    -- opaque regardless of fillOpacity). Opacity rides the asset alpha of the
    -- solid color texture instead, which STYLE_PRESERVE_ASSET keeps intact.
    for _, edge in ipairs(BORDER_EDGES) do
        local tex = EnsureArtTexture(slot, art, edge, "BORDER")
        tex:SetColorTexture(1, 1, 1, borderOn and opacity or 0)
        Chrome.LayoutDispelBorderEdge(tex, host, edge, borderSize)
        tex:SetAlpha(1)
        if slot.AddDispelTypeTexture then
            slot:AddDispelTypeTexture(tex, borderOpts)
        end
        tex:Show()
    end

    local fill = EnsureArtTexture(slot, art, "fill", "BACKGROUND")
    fill:SetColorTexture(1, 1, 1, borderOn and fillOpacity or 0)
    fill:ClearAllPoints()
    fill:SetAllPoints(host)
    fill:SetAlpha(1)
    if slot.AddDispelTypeTexture then
        slot:AddDispelTypeTexture(fill, borderOpts)
    end
    fill:Show()

    if iconOn then
        BindIcon(slot, art, host, dispelCfg, 1)
    elseif art.icon then
        art.icon:SetAlpha(0)
        art.icon:Hide()
    end
end

-- Awareness gradient for the BY_ME_PLUS_TYPED scope: any typed debuff paints
-- a fill that runs from gradientStartOpacity at the health bar's fill origin
-- to gradientEndOpacity at the far end, so types the player cannot dispel
-- stay visible without lighting the actionable border.
--
-- Both endpoints ride the ASSET's per-pixel alpha, sampled through a texcoord
-- sub-range (the ramp asset's alpha equals its v coordinate, so sampling
-- v across [end, start] fades between exactly those opacities). Nothing else
-- survives here: the engine owns a registered dispel-type texture and
-- rewrites SetAlpha when it shows it, while its RGB-only customDispelColorMap
-- overwrites vertex color on every aura update. Mirrors the contract of
-- Chrome.LayoutDispelGradient, kept local so slot styling stays chrome-free.
local function StyleGradientSlot(slot, host, dispelCfg, verticalFill)
    PrepareSlot(slot)
    local art = slot._quiDispelArt
    if not art then
        art = {}
        slot._quiDispelArt = art
    end

    local colorMap = F.BuildColorMap(dispelCfg and dispelCfg.colors)

    if slot.ClearDispelTypeTextures then slot:ClearDispelTypeTextures() end

    local opts = {
        style = STYLE_PRESERVE_ASSET,
        showWhenHarmful = true,
        showWhenHelpful = false,
        showWithoutDispelType = true,
    }
    if colorMap then opts.customDispelColorMap = colorMap end

    local s = tonumber(dispelCfg and dispelCfg.gradientStartOpacity) or 1
    local e = tonumber(dispelCfg and dispelCfg.gradientEndOpacity) or 0
    if s < 0 then s = 0 elseif s > 1 then s = 1 end
    if e < 0 then e = 0 elseif e > 1 then e = 1 end

    local tex = EnsureArtTexture(slot, art, "gradient", "BACKGROUND")
    tex:SetTexture(GRADIENT_TEXTURE)
    tex:ClearAllPoints()
    tex:SetAllPoints(host)
    if verticalFill then
        -- Fill origin is the bottom edge.
        tex:SetTexCoord(0, 1, e, s)
    else
        -- Rotate 90 degrees: fill origin is the left edge.
        tex:SetTexCoord(0, s, 1, s, 0, e, 1, e)
    end
    tex:SetAlpha(1)
    if slot.AddDispelTypeTexture then
        slot:AddDispelTypeTexture(tex, opts)
    end
    tex:Show()
end

-- Glow art is the shared border-hugging gradient (scriptless textures only,
-- so it satisfies the slot-subtree constraint above).
local function StyleGlowSlot(slot, host, glowCfg)
    PrepareSlot(slot)
    local art = slot._quiDispelArt
    if not art then
        art = {}
        slot._quiDispelArt = art
    end
    local GFChrome = ns.QUI_GroupFrameChrome
    if GFChrome and GFChrome.StyleCleanseGlowArt then
        local typed = glowCfg and glowCfg.colorMode == "TYPE"
        local color = typed and { 1, 1, 1, 1 } or (glowCfg and glowCfg.color)
        GFChrome.StyleCleanseGlowArt(slot, art, host, color, typed and 1 or GFChrome.GetCleanseGlowOpacity(glowCfg))
        -- Engine tinting owns each registered texture's alpha. Carry global
        -- opacity on the scriptless slot, above the type-tinted glow art.
        local opacity = typed and GFChrome.GetCleanseGlowOpacity(glowCfg) or 1
        -- Keep animation timelines on the visible host; secret slot visibility
        -- only gates their targets, so a newly present aura needs no Lua OnShow.
        slot._quiGlowAnimationHost = host
        GFChrome.ConfigureCleanseGlowAnimation(slot, art, glowCfg, opacity)
        if slot.ClearDispelTypeTextures then slot:ClearDispelTypeTextures() end
        if typed and slot.AddDispelTypeTexture then
            local options = {
                style = STYLE_PRESERVE_ASSET, showWhenHarmful = true,
                showWhenHelpful = false, showWithoutDispelType = true,
                customDispelColorMap = F.BuildColorMap(GFChrome.GetCleanseGlowColorMap(glowCfg, art._quiGlowBaseStrength)),
            }
            for _, key in ipairs(GFChrome.GLOW_PARTS) do
                slot:AddDispelTypeTexture(art[key], options)
            end
            if glowCfg.animation == "MOVING" then
                local highlightOptions = {
                    style = STYLE_PRESERVE_ASSET, showWhenHarmful = true,
                    showWhenHelpful = false, showWithoutDispelType = true,
                    customDispelColorMap = F.BuildColorMap(GFChrome.GetCleanseGlowColorMap(glowCfg)),
                }
                for _, key in ipairs(GFChrome.GLOW_PARTS) do
                    slot:AddDispelTypeTexture(art.movingHighlights[key], highlightOptions)
                end
            end
        end

    end
end

local function SetSlotFilters(state, container, key, filter, cf)
    local slot = state.slots[key]
    if not slot then return false end
    if slot.filter ~= filter then
        container:SetAuraSlotFilterString(key, filter)
        slot.filter = filter
    end
    -- Candidate filters are always re-applied: parking and unparking swap the
    -- table, and the engine securecopies it so identity comparisons lie.
    container:SetAuraSlotCandidateFilters(key, cf or nil)
    slot.parked = (cf == PARK_FILTER)
    return true
end

local function EnsureSlot(state, container, key, filter, cf, canCreate)
    if state.slots[key] then
        return SetSlotFilters(state, container, key, filter, cf)
    end
    if not canCreate then return false end
    local frame = container:AddAuraSlot(key, filter, {
        candidateFilters = cf or nil,
        initializeFrame = PrepareSlot,
    })
    if not frame then return false end
    state.slots[key] = { frame = frame, filter = filter, parked = (cf == PARK_FILTER) }
    return true
end

local function SyncSymbols(state, host, settings, slots, filter, canCreate, secret)
    -- The single icon uses the visual slot. Only allocate separate buttons
    -- for a multi-icon strip, parking surplus buttons on a later reduction.
    if not slots and not state.iconSlots then return true end
    local complete = true
    local container = state.container
    for i, key in ipairs(SYMBOL_KEYS) do
        if slots and slots[i] then
            if not EnsureSlot(state, container, key, filter, slots[i], canCreate) then
                complete = false
            elseif not secret then
                local slot = state.slots[key].frame
                slot._quiDispelArt = slot._quiDispelArt or {}
                if slot.ClearDispelTypeTextures then slot:ClearDispelTypeTextures() end
                BindIcon(slot, slot._quiDispelArt, host, settings, i, slots)
            end
        elseif state.slots[key] and not state.slots[key].parked then
            SetSlotFilters(state, container, key, BY_ME_FILTER, PARK_FILTER)
        end
    end
    state.iconSlots = slots
    return complete
end

-- A separate actionable slot can lift the health fill out of a faded frame
-- even when the overlay is off or its filter also shows non-actionable types.
-- Only the outer container receives health and range alpha. The native slot
-- owns presence and color, and follows the real bar's fill by anchoring.
local function StyleHealthReveal(slot, fill, colors)
    PrepareSlot(slot)
    local texture = slot._quiRevealFill or slot:CreateTexture(nil, "BACKGROUND")
    slot._quiRevealFill = texture
    slot:ClearDispelTypeTextures()
    texture:ClearAllPoints()
    texture:SetAllPoints(fill)
    texture:SetTexture(fill:GetTexture())
    slot:AddDispelTypeTexture(texture, {
        style = STYLE_PRESERVE_ASSET,
        showWhenHarmful = true,
        showWhenHelpful = false,
        showWithoutDispelType = true,
        customDispelColorMap = F.BuildColorMap(colors),
    })
end

function F.SyncHealthReveal(frame, unit, health, healer)
    local container = frame._quiHealthReveal
    if not (health and health.fadeHealthy == true and health.revealDispellable ~= false
            and (tonumber(health.healthyAlpha) or 0.5) < 1) then
        if container then
            container:SetAlpha(0)
            container:SetEnabled(false)
        end
        return true
    end
    local bar = frame.healthBar
    local fill = bar and bar:GetStatusBarTexture()
    if not fill then return false end
    local overlay = healer and healer.dispelOverlay
    local colors = overlay and overlay.colors
    if not container then
        container = CreateFrame("AuraContainer", nil, frame, "CustomAuraContainerTemplate")
        container:SetSize(1, 1)
        container:SetPoint("TOPLEFT", frame, "TOPLEFT")
        container:SetFrameLevel(bar:GetFrameLevel())
        container:SetIgnoreParentAlpha(true)
        container:SetAlpha(0)
        container:SetUnit(unit)
        -- The native provider calls initializeFrame before applying access
        -- restrictions. This is the only styling window for a combat join.
        container.revealSlot = container:AddAuraSlot("healthReveal", BY_ME_FILTER, {
            initializeFrame = function(slot) StyleHealthReveal(slot, fill, colors) end,
        })
        frame._quiHealthReveal = container
    else
        container:SetUnit(unit)
        if InCombat() or AurasAreSecret() then
            container:SetEnabled(true)
            return false
        end
        container:SetFrameLevel(bar:GetFrameLevel())
        StyleHealthReveal(container.revealSlot, fill, colors)
    end
    container:SetEnabled(true)
    return true
end

-- Container visibility = configured AND alive. Aura presence stays fully
-- engine-driven inside the slots; this only mirrors the legacy rule that a
-- nonexistent or dead/ghost unit wears no dispel visuals. Show/Hide touch the
-- QUI-owned container, not the slot subtree, so they are safe under secrecy.
local function ApplyShown(state)
    if state.configShown and state.alive ~= false then
        state.container:Show()
    else
        state.container:Hide()
    end
end

-- Life-state gate, driven from the health/connection update path in
-- groupframes.lua (UpdateHealth), which already normalizes secret unit flags
-- fail-open toward alive.
function F.SetLifeGate(frame, alive)
    local state = frame and frame._quiDispelFeeder
    if not state then return false end
    alive = alive == true
    if state.alive == alive then return true end
    state.alive = alive
    ApplyShown(state)
    return true
end

-- Synchronize the feeder with the current healer settings. fillDirection is
-- the health bar's healthFillDirection ("HORIZONTAL"/"VERTICAL"), which
-- orients the BY_ME_PLUS_TYPED awareness gradient. Returns true when fully
-- applied; false means structural or styling work is still pending and the
-- caller must requeue (QueueRegenWork polls until out of combat/secrecy).
function F.Sync(frame, unit, allowCreate, healerSettings, fillDirection)
    if not frame or type(unit) ~= "string" then return true end

    local dispelCfg = healerSettings and healerSettings.dispelOverlay
    local glowCfg = healerSettings and healerSettings.cleanseGlow
    local borderOn = dispelCfg ~= nil and dispelCfg.enabled ~= false
    local iconOn = dispelCfg ~= nil and dispelCfg.showIcon == true
    local glowOn = glowCfg ~= nil and glowCfg.enabled == true
    local anyOn = borderOn or iconOn or glowOn
    local state = frame._quiDispelFeeder
    if not state and not anyOn then
        frame._quiDispelFeederActive = nil
        return true
    end

    local secret = AurasAreSecret()
    local canCreate = allowCreate and not InCombat() and not secret
    if not state then
        if not canCreate or not CreateFrame then return false end
        local container = CreateFrame("AuraContainer", nil, frame, "CustomAuraContainerTemplate")
        if not container then return false end
        container:SetSize(1, 1)
        container:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
        state = { container = container, slots = {}, alive = frame._cachedLifeDead ~= true }
        frame._quiDispelFeeder = state
    end

    local container = state.container
    container:SetUnit(unit)

    if not anyOn then
        -- Feature off: park everything and let the (hidden) legacy path rest.
        for key in pairs(state.slots) do
            SetSlotFilters(state, container, key, BY_ME_FILTER, PARK_FILTER)
        end
        container:SetEnabled(false)
        state.configShown = false
        ApplyShown(state)
        frame._quiDispelFeederActive = true
        -- Defer even inspecting animation state on a restricted button.
        if secret then return false end
        local glowSlot = state.slots.glow
        if glowSlot and glowSlot.frame and glowSlot.frame._quiGlowAnimation then
            Chrome.ConfigureCleanseGlowAnimation(glowSlot.frame, glowSlot.frame._quiDispelArt, { enabled = false })
        end
        return true
    end

    local complete = true

    local scope = dispelCfg and dispelCfg.scope
    local visualFilter, visualCF
    if scope == "ALL_TYPED" then
        visualFilter, visualCF = ALL_TYPED_FILTER, ALL_TYPED_CF
    else
        -- BY_ME_PLUS_TYPED keeps the actionable border/icon on the by-me
        -- filter; the broader typed presence rides the gradient slot below.
        visualFilter, visualCF = BY_ME_FILTER, nil
    end
    local iconSlots = iconOn and Chrome.GetDispelIconSlots(dispelCfg) or nil
    -- Never unpark a second set of symbols while the old icon cannot be
    -- unbound. Keep the last layout until the queued safe pass can restyle.
    if iconOn and not canCreate and iconSlots ~= state.iconSlots then
        iconSlots = state.iconSlots
        complete = false
    end
    local singleIcon = iconOn and not iconSlots
    local wantVisual = borderOn or singleIcon
    local wantGradient = borderOn and scope == "BY_ME_PLUS_TYPED"

    -- Explicit branches: a live slot's candidate-filter set may legitimately
    -- be nil, so `wanted and cf or PARK_FILTER` would park it by accident.
    local slotFilter, slotCF = BY_ME_FILTER, PARK_FILTER
    if wantVisual then
        slotFilter, slotCF = visualFilter, visualCF
    end
    if not EnsureSlot(state, container, "visual", slotFilter, slotCF, canCreate) then
        complete = false
    end
    -- Typed slots are created lazily: most profiles never use the gradient
    -- scope and slots are add-only, so don't spend five on every frame.
    for i = 1, #GRADIENT_SLOTS do
        local spec = GRADIENT_SLOTS[i]
        if wantGradient or state.slots[spec.key] then
            local typedFilter, typedCF = BY_ME_FILTER, PARK_FILTER
            if wantGradient then
                typedFilter, typedCF = ALL_TYPED_FILTER, spec.cf
            end
            if not EnsureSlot(state, container, spec.key, typedFilter, typedCF, canCreate) then
                complete = false
            end
        end
    end
    local glowFilter, glowSlotCF = BY_ME_FILTER, nil
    if glowCfg and glowCfg.scope == "ALL_TYPED" then
        glowFilter, glowSlotCF = ALL_TYPED_FILTER, ALL_TYPED_CF
    end
    if not glowOn then glowSlotCF = PARK_FILTER end
    if not EnsureSlot(state, container, "glow", glowFilter, glowSlotCF, canCreate) then
        complete = false
    end

    -- Styling writes into the slot subtree, which the engine refuses while
    -- auras are secret; report incomplete so the caller retries at regen.
    if secret then
        complete = false
    else
        local visualSlot = state.slots.visual
        if (wantVisual or iconSlots) and visualSlot and visualSlot.frame then
            StyleVisualSlot(visualSlot.frame, frame, dispelCfg, borderOn, singleIcon)
        end
        if wantGradient then
            for i = 1, #GRADIENT_SLOTS do
                local typedSlot = state.slots[GRADIENT_SLOTS[i].key]
                if typedSlot and typedSlot.frame then
                    StyleGradientSlot(typedSlot.frame, frame, dispelCfg,
                        fillDirection == "VERTICAL")
                end
            end
        end
        local glowSlot = state.slots.glow
        if glowSlot and glowSlot.frame then
            if glowOn then
                StyleGlowSlot(glowSlot.frame, frame, glowCfg)
            elseif glowSlot.frame._quiGlowAnimation then
                Chrome.ConfigureCleanseGlowAnimation(glowSlot.frame, glowSlot.frame._quiDispelArt, { enabled = false })
            end
        end
    end

    if not SyncSymbols(state, frame, dispelCfg, iconSlots, visualFilter, canCreate, secret) then
        complete = false
    end

    if not InCombat() then
        container:SetFrameLevel(frame:GetFrameLevel() + (LEVELS.DISPEL or 8))
    elseif container:GetFrameLevel() ~= frame:GetFrameLevel() + (LEVELS.DISPEL or 8) then
        complete = false
    end

    container:SetEnabled(true)
    state.configShown = true
    ApplyShown(state)
    frame._quiDispelFeederActive = true
    return complete
end

return F
