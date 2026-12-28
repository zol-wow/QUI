-- luacheck: globals jit UIParent CreateFrame InCombatLockdown hooksecurefunc wipe C_Timer C_NamePlate C_NamePlateManager C_CVar C_TooltipInfo C_Secrets C_Spell C_UnitAuras Enum CurveConstants UnitExists UnitIsUnit UnitCanAttack UnitIsPlayer UnitReaction UnitClass UnitIsTapDenied UnitAffectingCombat UnitThreatSituation UnitHealth UnitHealthMax UnitGetTotalAbsorbs UnitGetIncomingHeals UnitIsDeadOrGhost UnitName UnitHealthPercent UnitClassification UnitLevel UnitEffectiveLevel UnitIsMinion UnitIsOtherPlayersPet UnitTreatAsPlayerForDisplay UnitPower UnitPowerMax UnitPowerType UnitCastingInfo UnitChannelInfo UnitIsVisible UnitGroupRolesAssigned IsInInstance IsInRaid IsInGroup GetRaidTargetIndex SetRaidTargetIconTexture GetPlayerInfoByGUID GetCreatureDifficultyColor PowerBarColor RAID_CLASS_COLORS SetCVar AbbreviateNumbers AbbreviateLargeNumbers NamePlateDriverFrame QUI issecretvalue canaccesstable
--
-- tools/perf_tests/perf_14_nameplates_test.lua
-- Regression + secret-sentinel instrumented + performance test for Optimization #14:
--   1. O(1) RestyleSinglePlate on UNIT_FLAGS / UNIT_CLASSIFICATION_CHANGED (driver.lua)
--   2. Feature-gated unit event registration & live sync across modes/rebinds (driver.lua)
--   3. PinPlateScale multiplier caching + secret-safe UIParent scale read (driver.lua)
--   4. Pre-compiled plate_debuff_tints templates, per-plate isolation, cache invalidation,
--      and non-secret DoesSpellExist/AuraIsPrivate caching (plate_debuff_tints.lua)
--   5. Zero-allocation hoisted closures/opts + pre-split element cache (plate_auras.lua)
--   6. Zero-allocation UpdateName/UpdatePower/UpdateHealth/ApplyAppearance, one-shot
--      smooth SetValue probe, plain-HP>0 dead-check bypass, secret safety (plate_health.lua)
--
-- Run: /Users/zol/.local/bin/luajit tools/perf_tests/perf_14_nameplates_test.lua

local SecretSentinel = dofile("tests/helpers/secret_sentinel.lua")
local restoreSecret = SecretSentinel.InstallSecretStub()
local IsSecretValue = issecretvalue

local function noop() end
wipe = function(t)
    for k in pairs(t) do t[k] = nil end
    return t
end

---------------------------------------------------------------------------
-- Shared WoW frame / unit mock harness
---------------------------------------------------------------------------
local function NewRegion(parent)
    local r = {
        _parent = parent,
        _shown = true,
        _alpha = 1,
        _scale = 1,
        _points = nil,
        _setTextCalls = 0,
        _setFormattedCalls = 0,
        SetParent = function(self, p) self._parent = p end,
        GetParent = function(self) return self._parent end,
        SetAllPoints = function(self, t) self._allPoints = t end,
        SetPoint = function(self, p, rel, relP, x, y)
            self._pointCalls = (self._pointCalls or 0) + 1
            self._points = { p, rel, relP, x, y }
        end,
        ClearAllPoints = function(self) self._points = nil end,
        SetSize = function(self, w, h) self._w, self._h = w, h end,
        GetWidth = function(self) return self._w or 210 end,
        GetHeight = function(self) return self._h or 24 end,
        SetWidth = function(self, w) self._w = w end,
        SetHeight = function(self, h) self._h = h end,
        SetColorTexture = noop,
        SetVertexColor = function(self, r1, g1, b1, a1) self._vertexColor = { r1, g1, b1, a1 } end,
        SetTexture = function(self, tex) self._tex = tex end,
        GetTexture = function(self) return self._tex or "Interface\\Buttons\\WHITE8x8" end,
        SetAtlas = noop,
        SetAlpha = function(self, a) self._alpha = a end,
        GetAlpha = function(self) return self._alpha end,
        SetIgnoreParentAlpha = function(self, v) self._ignoreParentAlpha = v end,
        SetHorizTile = noop,
        SetVertTile = noop,
        SetTexCoord = noop,
        AddMaskTexture = noop,
        SetBlendMode = noop,
        Show = function(self) self._shown = true end,
        Hide = function(self) self._shown = false end,
        SetShown = function(self, v) self._shown = v and true or false end,
        IsShown = function(self) return self._shown end,
        SetText = function(self, value)
            self._setTextCalls = self._setTextCalls + 1
            self._text = value
        end,
        SetFormattedText = function(self, fmt, ...)
            self._setFormattedCalls = self._setFormattedCalls + 1
            self._lastFmt = fmt
            local ok, res = pcall(string.format, fmt, ...)
            if ok then self._text = res else self._text = "<secret-fmt>" end
        end,
        SetTextColor = function(self, r1, g1, b1)
            local tc = self._textColor
            if tc then
                tc[1], tc[2], tc[3] = r1, g1, b1
            else
                self._textColor = { r1, g1, b1 }
            end
        end,
        SetFont = noop,
        SetJustifyH = noop,
        SetDrawLayer = noop,
        SetShadowOffset = noop,
        SetShadowColor = noop,
        SetScale = function(self, s)
            self._scaleCalls = (self._scaleCalls or 0) + 1
            self._scale = s
        end,
        GetScale = function(self) return self._scale or 1 end,
        SetIgnoreParentScale = function(self, v) self._ignoreParentScale = v end,
    }
    r.GetEffectiveScale = function(self)
        local own = self._scale or 1
        if self._ignoreParentScale or not self._parent then return own end
        return own * self._parent:GetEffectiveScale()
    end
    return r
end

local smoothThrows = false
local function NewFrame(parent, kind)
    local f = NewRegion(parent)
    f._kind = kind or "Frame"
    f._events = {}
    f._scripts = {}
    f._level = 1
    f._minMaxCalls = 0
    f._setValueCalls = 0
    f._setColorCalls = 0
    f.RegisterEvent = function(self, e) self._events[e] = "all" end
    f.RegisterUnitEvent = function(self, e, u) self._events[e] = u end
    f.UnregisterEvent = function(self, e) self._events[e] = nil end
    f.UnregisterAllEvents = function(self) wipe(self._events) end
    f.SetScript = function(self, k, h) self._scripts[k] = h end
    f.GetScript = function(self, k) return self._scripts[k] end
    f.EnableMouse = noop
    f.SetMouseClickEnabled = noop
    f.SetFrameLevel = function(self, l) self._level = l end
    f.GetFrameLevel = function(self) return self._level end
    f.SetFrameStrata = function(self, s) self._strata = s end
    f.GetFrameStrata = function(self) return self._strata or "MEDIUM" end
    f.CreateTexture = function(self) return NewRegion(self) end
    f.CreateMaskTexture = function(self) return NewRegion(self) end
    f.CreateFontString = function(self) return NewRegion(self) end
    f.SetDrawEdge = noop
    f.SetHideCountdownNumbers = noop
    f.SetCooldownFromDurationObject = noop
    f.SetCountdownFormatter = noop
    f.Clear = noop
    f.GetRegions = function() return nil end
    f.SetStatusBarTexture = function(self, path)
        self._barTex = self._barTex or NewRegion(self)
        self._barTex._tex = path
    end
    f.GetStatusBarTexture = function(self)
        self._barTex = self._barTex or NewRegion(self)
        return self._barTex
    end
    f.SetStatusBarColor = function(self, r1, g1, b1, a1)
        self._setColorCalls = self._setColorCalls + 1
        self._color = { r1, g1, b1, a1 }
    end
    f.SetMinMaxValues = function(self, lo, hi)
        self._minMaxCalls = self._minMaxCalls + 1
        self._minMaxLo = lo
        self._minMaxHi = hi
    end
    f.SetValue = function(self, v, interp)
        if interp ~= nil and smoothThrows then
            error("2-arg SetValue unsupported")
        end
        self._setValueCalls = self._setValueCalls + 1
        self._value = v
        self._lastInterp = interp
    end
    f.SetStackingBoundsFrame = function(self, frame) self._stackBounds = frame end
    -- AuraContainer methods for debuff tints
    f.SetUnit = function(self, u) self._unit = u end
    f.SetEnabled = function(self, v) self._enabled = v end
    f.SetClipsChildren = function(self, v) self._clips = v end
    f.AddAuraSlot = function(self, key, filter, opts)
        local btn = NewFrame(self, "Button")
        if opts and opts.initializeFrame then opts.initializeFrame(btn) end
        self._slots = self._slots or {}
        self._slots[key] = { button = btn, filter = filter, cf = opts and opts.candidateFilters, enabled = true }
        return btn
    end
    f.SetAuraSlotFilterString = function(self, key, filter)
        self._slots[key].filter = filter
    end
    f.SetAuraSlotCandidateFilters = function(self, key, cf)
        self._slots[key].cf = cf
    end
    f.SetAuraSlotEnabled = function(self, key, enabled)
        if self._slots and self._slots[key] then
            self._slots[key].enabled = enabled
        end
    end
    f.AddAuraGroup = function(self, key, filter, opts)
        local btn = NewFrame(self, "Button")
        if opts and opts.initializeFrame then opts.initializeFrame(btn) end
        self._groups = self._groups or {}
        self._groups[key] = {
            button = btn, filter = filter, cf = opts and opts.candidateFilters,
            layout = opts and opts.layout, enabled = true,
        }
    end
    f.SetAuraGroupFilterString = function(self, key, filter) self._groups[key].filter = filter end
    f.SetAuraGroupCandidateFilters = function(self, key, cf) self._groups[key].cf = cf end
    f.SetAuraGroupLayout = function(self, key, layout) self._groups[key].layout = layout end
    f.SetAuraGroupEnabled = function(self, key, enabled) self._groups[key].enabled = enabled end
    return f
end

UIParent = NewFrame(nil, "Frame")
CreateFrame = function(kind, _, parent) return NewFrame(parent, kind) end
C_Timer = {
    After = noop,
    NewTicker = function() return { Cancel = noop } end,
}
hooksecurefunc = noop
InCombatLockdown = function() return false end
SetCVar = noop
AbbreviateNumbers = nil
AbbreviateLargeNumbers = nil
RAID_CLASS_COLORS = { MAGE = { r = 0.25, g = 0.78, b = 0.92 } }
PowerBarColor = {
    [0] = { r = 0.0, g = 0.0, b = 1.0 },
    [1] = { r = 1.0, g = 0.0, b = 0.0 },
    [3] = { r = 1.0, g = 1.0, b = 0.0 },
}
Enum = {
    NamePlateType = { Friendly = 0, Enemy = 1 },
    StatusBarInterpolation = { ExponentialEaseOut = 1 },
}
CurveConstants = { ScaleTo100 = {} }

local world = {
    units = {},
    absorbs = {},
    incomingHeals = {},
    powerType = {},
    powerMax = {},
    powerCur = {},
    deadCalls = 0,
    secrets = {
        aurasLocked = false,
        spellSecret = {},
        spellExists = {},
        auraPrivate = {},
        spellExistsCalls = 0,
        auraPrivateCalls = 0,
    },
    auras = {},
}

local function U(u) return world.units[u] end
UnitExists = function(u) local d = U(u); return d ~= nil and d.exists ~= false end
UnitIsVisible = function(u) local d = U(u); return d ~= nil and d.visible ~= false end
UnitIsUnit = function(a, b) return a == b end
UnitCanAttack = function(_, u) local d = U(u); return d and d.canAttack == true end
UnitIsPlayer = function(u) local d = U(u); return d and d.isPlayer == true end
UnitReaction = function(u) local d = U(u); return d and d.reaction or 2 end
UnitClass = function(u) local d = U(u); return "Class", d and d.class or nil end
UnitIsTapDenied = function() return false end
UnitAffectingCombat = function() return true end
UnitThreatSituation = function() return nil end
UnitHealth = function(u) local d = U(u); return d and d.health end
UnitHealthMax = function(u) local d = U(u); return d and d.maxHealth end
UnitGetTotalAbsorbs = function(u) return world.absorbs[u] or 0 end
UnitGetIncomingHeals = function(u) return world.incomingHeals[u] or 0 end
UnitIsDeadOrGhost = function(u)
    world.deadCalls = world.deadCalls + 1
    local d = U(u)
    return d and d.dead or false
end
UnitName = function(u) local d = U(u); return d and d.name or "Mob" end
UnitHealthPercent = function(u) local d = U(u); return d and d.pct or 50 end
UnitClassification = function(u) local d = U(u); return d and d.classification or "normal" end
UnitLevel = function(u) local d = U(u); return d and d.level or 80 end
UnitEffectiveLevel = UnitLevel
UnitIsMinion = function(u) local d = U(u); return d and d.isMinion == true end
UnitIsOtherPlayersPet = function(u) local d = U(u); return d and d.isOtherPet == true end
UnitTreatAsPlayerForDisplay = function(u) local d = U(u); return d and d.treatAsPlayer == true end
UnitPowerType = function(u) return world.powerType[u] end
UnitPowerMax = function(u) return world.powerMax[u] end
UnitPower = function(u) return world.powerCur[u] end
UnitCastingInfo = function() return nil end
UnitChannelInfo = function() return nil end
GetPlayerInfoByGUID = function() return nil end
GetCreatureDifficultyColor = function() return { r = 1, g = 0.82, b = 0 } end
IsInInstance = function() return false, "none" end
IsInRaid = function() return false end
IsInGroup = function() return false end
UnitGroupRolesAssigned = function() return "DAMAGER" end
GetRaidTargetIndex = function() return nil end
SetRaidTargetIconTexture = noop
canaccesstable = function() return true end

local bases = {}
local function NewBase(token)
    local b = NewFrame(UIParent, "Frame")
    b.unitToken = token
    b.UnitFrame = NewFrame(b, "Frame")
    b.UnitFrame.HealthBarsContainer = NewFrame(b.UnitFrame, "Frame")
    b.UnitFrame.castBar = NewFrame(b.UnitFrame, "Frame")
    bases[token] = b
    return b
end

C_NamePlate = {
    GetNamePlateForUnit = function(u) return bases[u] end,
    SetNamePlateSize = noop,
}
C_NamePlateManager = { SetNamePlateSimplified = noop }
C_CVar = nil
C_TooltipInfo = nil
NamePlateDriverFrame = NewFrame(UIParent, "Frame")
NamePlateDriverFrame.OnNamePlateAdded = noop
NamePlateDriverFrame.UpdateNamePlateOptions = noop

C_Secrets = {
    ShouldAurasBeSecret = function() return world.secrets.aurasLocked end,
    ShouldSpellAuraBeSecret = function(id) return world.secrets.spellSecret[id] == true end,
}
C_Spell = {
    DoesSpellExist = function(id)
        world.secrets.spellExistsCalls = world.secrets.spellExistsCalls + 1
        local v = world.secrets.spellExists[id]
        if v ~= nil then return v end
        return true
    end,
}
C_UnitAuras = {
    AuraIsPrivate = function(id)
        world.secrets.auraPrivateCalls = world.secrets.auraPrivateCalls + 1
        local v = world.secrets.auraPrivate[id]
        if v ~= nil then return v end
        return false
    end,
    GetUnitAuras = function(unit)
        return world.auras[unit] or {}
    end,
    IsAuraFilteredOutByInstanceID = function(unit, instance, filter)
        if filter == "HELPFUL|INCLUDE_NAME_PLATE_ONLY" then return true end
        local list = world.auras[unit] or {}
        for i = 1, #list do
            if list[i].auraInstanceID == instance then
                return list[i].sourceUnit ~= "player"
            end
        end
        return true
    end,
}

local function MakeTypeConfig(overrides)
    local cfg = {
        renderMode = "bars",
        health = { width = 210, height = 24, borderSize = 1, smooth = true },
        healthText = { enabled = true, style = "percent", size = 10 },
        name = { enabled = true, size = 11, truncateLength = 12 },
        npcTitle = { enabled = false },
        castbar = { enabled = true, height = 17 },
        absorbs = { enabled = false },
        healPrediction = { enabled = false },
        powerBar = { enabled = false, height = 6, manaOnly = true },
        colors = {},
        highlight = {},
        raidMarker = { enabled = false },
        questIcon = { enabled = false },
        pvpIcon = { enabled = false },
        level = { enabled = false, showClassification = false },
        font = { face = "", outline = "OUTLINE" },
        auras = { enabled = true, elementsSeeded = true, elements = { ["*"] = {} } },
    }
    if overrides then
        for k, v in pairs(overrides) do cfg[k] = v end
    end
    return cfg
end

local settingsStore = {
    enabled = true,
    layout = { scale = 1.0, targetScale = 1.2, verticalOffset = 0 },
    simplified = { scale = 0.75 },
    friendly = { enabled = true, showInInstances = "never" },
    types = {
        enemyNPC = MakeTypeConfig(),
        bossElite = MakeTypeConfig({ health = { width = 280, height = 30, borderSize = 1, smooth = true } }),
        minorTrivial = MakeTypeConfig({ renderMode = "simplified" }),
        enemyPlayer = MakeTypeConfig({ powerBar = { enabled = true, height = 6 } }),
        petMinion = MakeTypeConfig(),
        friendly = MakeTypeConfig({ renderMode = "nameonly" }),
    },
}

local truncCalls = 0
local surfaceCalls = {}
local ns = {
    Helpers = {
        ApplyBarStyle = function(bar, path) bar:SetStatusBarTexture(path) end,
        ApplyTextureStyle = function(_, tex, path) tex:SetTexture(path) end,
        ApplyIconStyle = noop,
        IsSecretValue = IsSecretValue,
        SafeToNumber = function(v, fb) return type(v) == "number" and v or (fb or 0) end,
        TruncateUTF8 = function(s, n)
            truncCalls = truncCalls + 1
            if IsSecretValue(s) then error("TruncateUTF8 must not be called on secret name") end
            return type(s) == "string" and s:sub(1, n) or ""
        end,
        GetUnitDisplayName = function(u) return UnitName(u) end,
        GetModuleSettings = function() return settingsStore end,
    },
    UIKit = {
        CreateBackground = function(parent) return NewRegion(parent) end,
        CreateBorderLines = noop,
        UpdateBorderLines = noop,
        CreateText = function(parent) return NewRegion(parent) end,
        ResolveFontPath = function() return "font.ttf" end,
        CreateIcon = function(parent)
            local f = NewFrame(parent)
            f.texture = NewRegion(f)
            f.border = NewRegion(f)
            return f
        end,
        UpdateIconLayout = noop,
    },
    Addon = {
        SetPixelPerfectSize = function(_, frame, w, h) frame:SetSize(w, h) end,
        Pixels = function(_, v) return v end,
        ApplyFont = noop,
    },
    LSM = nil,
}
QUI = { AuraSkin = { LayoutAnchor = function() return "TOPLEFT" end } }

assert(loadfile("core/registry.lua"))("QUI", ns)
assert(loadfile("core/safecall.lua"))("QUI", ns)
assert(loadfile("core/cast_engine.lua"))("QUI", ns)
assert(loadfile("core/classification.lua"))("QUI", ns)
assert(SecretSentinel.LoadInstrumented("core/aura_elements.lua"))("QUI", ns)
assert(loadfile("core/aura_glue.lua"))("QUI", ns)

-- Capture real core/utils.lua Helpers.TruncateUTF8 in an isolated ns table to verify
-- zero-allocation plain-name handling in production helpers as well as mock spying.
local realUtilsTruncateUTF8
do
    local utilsNS = {
        Helpers = {
            IsSecretValue = IsSecretValue,
            SafeToString = function(v, fb) return type(v) == "string" and v or (fb or "") end,
        },
        Addon = {},
    }
    local prevGetLocale = _G.GetLocale
    local prevLibStub = _G.LibStub
    _G.GetLocale = _G.GetLocale or function() return "enUS" end
    _G.LibStub = _G.LibStub or function() return nil end
    assert(loadfile("core/utils.lua"))("QUI", utilsNS)
    _G.GetLocale = prevGetLocale
    _G.LibStub = prevLibStub
    realUtilsTruncateUTF8 = utilsNS.Helpers.TruncateUTF8
    assert(type(realUtilsTruncateUTF8) == "function", "real Helpers.TruncateUTF8 must load")
end

local E = ns.AuraElements
local dynamicAliases = {}
local candidateCalls = 0
local realCandidates = E.TrackedSpellCandidates
E.TrackedSpellCandidates = function(id)
    candidateCalls = candidateCalls + 1
    local ids = realCandidates(id)
    if id == 100 then ids[101] = true end
    local extra = dynamicAliases[id]
    if extra then
        for aliasID in pairs(extra) do
            ids[aliasID] = true
        end
    end
    return ids
end

local ensureSeededCalls = 0
local realEnsureSeeded = E.EnsureSeeded
E.EnsureSeeded = function(auras, defaultFn)
    ensureSeededCalls = ensureSeededCalls + 1
    return realEnsureSeeded(auras, defaultFn)
end

ns.AuraSurface = {
    ApplyElementPass = function(host, elements, opts)
        surfaceCalls[#surfaceCalls + 1] = {
            host = host,
            elements = elements,
            opts = opts,
            unit = opts.unit,
            allowCreate = opts.allowCreate,
            profileFor = opts.profileFor,
            onContainerReady = opts.onContainerReady,
            anchorContainer = opts.anchorContainer,
            onIncomplete = opts.onIncomplete,
        }
        return true
    end,
}

-- Install a pcall spy BEFORE loading plate_health.lua AND driver.lua (both cache local pcall = pcall)
-- so Section 3 & Section 4a accurately detect whether PinPlateScale or smooth SetValue re-introduces pcall!
local realGlobalPcall = _G.pcall
local spySetValueTarget = nil
local spySetValuePcalls = 0
local spyPinScaleActive = false
local spyPinScalePcalls = 0
_G.pcall = function(fn, ...)
    if spySetValueTarget and fn == spySetValueTarget then
        spySetValuePcalls = spySetValuePcalls + 1
    end
    if spyPinScaleActive then
        spyPinScalePcalls = spyPinScalePcalls + 1
    end
    return realGlobalPcall(fn, ...)
end

-- Load the 5 optimized nameplate modules under SECRET-SENTINEL INSTRUMENTATION!
assert(SecretSentinel.LoadInstrumented("QUI_Nameplates/nameplates/shared.lua"))("QUI_Nameplates", ns)
assert(loadfile("QUI_Nameplates/nameplates/cvars.lua"))("QUI_Nameplates", ns)
assert(loadfile("QUI_Nameplates/nameplates/plate_type.lua"))("QUI_Nameplates", ns)
assert(loadfile("QUI_Nameplates/nameplates/plate_colors.lua"))("QUI_Nameplates", ns)
assert(SecretSentinel.LoadInstrumented("QUI_Nameplates/nameplates/plate_health.lua"))("QUI_Nameplates", ns)
assert(loadfile("QUI_Nameplates/nameplates/plate_castbar.lua"))("QUI_Nameplates", ns)
assert(SecretSentinel.LoadInstrumented("QUI_Nameplates/nameplates/plate_auras.lua"))("QUI_Nameplates", ns)
assert(SecretSentinel.LoadInstrumented("QUI_Nameplates/nameplates/plate_debuff_tints.lua"))("QUI_Nameplates", ns)
assert(loadfile("QUI_Nameplates/nameplates/plate_extras.lua"))("QUI_Nameplates", ns)
assert(loadfile("QUI_Nameplates/nameplates/friendly.lua"))("QUI_Nameplates", ns)
assert(SecretSentinel.LoadInstrumented("QUI_Nameplates/nameplates/driver.lua"))("QUI_Nameplates", ns)
_G.pcall = realGlobalPcall

local NP = ns.QUI_Nameplates
local driverEventFrame, deferFrame
for _, entry in ipairs(ns.QUI_PerfRegistry or {}) do
    if entry.name == "NameplateDriver" then driverEventFrame = entry.frame end
    if entry.name == "NameplateDefer" then deferFrame = entry.frame end
end
assert(driverEventFrame and deferFrame, "driver perf frames must exist")
local driverOnEvent = driverEventFrame:GetScript("OnEvent")
local deferOnUpdate = deferFrame:GetScript("OnUpdate")

local function SpawnPlate(token, unitData)
    world.units[token] = unitData
    local base = NewBase(token)
    driverOnEvent(driverEventFrame, "NAME_PLATE_UNIT_ADDED", token)
    return NP.plates[token], base
end

local function RemovePlate(token)
    driverOnEvent(driverEventFrame, "NAME_PLATE_UNIT_REMOVED", token)
    world.units[token] = nil
    bases[token] = nil
end

local function Check(name, fn)
    fn()
    print("  ok  " .. name)
end

---------------------------------------------------------------------------
-- 1. O(1) RestyleSinglePlate on UNIT_FLAGS & UNIT_CLASSIFICATION_CHANGED
---------------------------------------------------------------------------
Check("UNIT_FLAGS & UNIT_CLASSIFICATION_CHANGED restyle ONLY the changed plate (O(1))", function()
    local spawned = {}
    for i = 1, 20 do
        local tok = "nameplate" .. i
        local plate = SpawnPlate(tok, {
            canAttack = true, reaction = 2, health = 800, maxHealth = 1000,
            classification = "normal", level = 80, name = "Mob" .. i,
        })
        spawned[i] = plate
    end
    deferOnUpdate(deferFrame)

    -- Instrument NP.Health.UpdateColor & NP.Health.ApplyAppearance per plate
    local colorTouched, appearTouched = {}, {}
    local origColor = NP.Health.UpdateColor
    local origAppear = NP.Health.ApplyAppearance
    NP.Health.UpdateColor = function(p, ...)
        colorTouched[p] = (colorTouched[p] or 0) + 1
        return origColor(p, ...)
    end
    NP.Health.ApplyAppearance = function(p, ...)
        appearTouched[p] = (appearTouched[p] or 0) + 1
        return origAppear(p, ...)
    end

    -- Flip plate 7 from enemyNPC -> bossElite via UNIT_CLASSIFICATION_CHANGED
    world.units.nameplate7.classification = "elite"
    spawned[7]:GetScript("OnEvent")(spawned[7], "UNIT_CLASSIFICATION_CHANGED", "nameplate7")

    assert(spawned[7].npType == "bossElite", "plate 7 must resolve bossElite")
    assert(spawned[7].healthBar._w == 280, "plate 7 must adopt bossElite width")
    assert(appearTouched[spawned[7]] == 1, "plate 7 must run ApplyAppearance exactly once")
    assert(colorTouched[spawned[7]] == 1, "plate 7 must run UpdateColor exactly once")
    for i = 1, 20 do
        if i ~= 7 then
            assert(appearTouched[spawned[i]] == nil and colorTouched[spawned[i]] == nil,
                "sibling plate " .. i .. " must NOT be touched by plate 7's UNIT_CLASSIFICATION_CHANGED")
        end
    end

    -- Flip plate 12 from enemyNPC -> friendly (nameonly) via UNIT_FLAGS
    colorTouched, appearTouched = {}, {}
    world.units.nameplate12.canAttack = false
    world.units.nameplate12.reaction = 5
    spawned[12]:GetScript("OnEvent")(spawned[12], "UNIT_FLAGS", "nameplate12")

    assert(spawned[12].npType == "friendly", "plate 12 must resolve friendly")
    assert(spawned[12].npRenderMode == "nameonly", "plate 12 must adopt friendly nameonly mode")
    assert(not spawned[12].healthBar._shown, "nameonly plate 12 must hide health bar")
    assert(appearTouched[spawned[12]] == 1, "plate 12 must restyle once on UNIT_FLAGS")
    for i = 1, 20 do
        if i ~= 12 then
            assert(appearTouched[spawned[i]] == nil and colorTouched[spawned[i]] == nil,
                "sibling plate " .. i .. " must NOT be touched by plate 12's UNIT_FLAGS")
        end
    end

    -- Visual parity check: compare plate 7 after RestyleSinglePlate vs RestyleActivePlates
    local wBefore, scaleBefore, modeBefore = spawned[7].healthBar._w, spawned[7]._scale, spawned[7].npRenderMode
    NP.RestyleActivePlates()
    assert(spawned[7].healthBar._w == wBefore and spawned[7]._scale == scaleBefore
        and spawned[7].npRenderMode == modeBefore,
        "RestyleSinglePlate must match RestyleActivePlates visually")

    -- Verify NO custom fields leaked onto any Blizzard base frame
    for i = 1, 20 do
        local base = bases["nameplate" .. i]
        assert(rawget(base, "npType") == nil and rawget(base, "npRegUnit") == nil
            and rawget(base, "npDebuffTints") == nil,
            "must never write custom fields onto Blizzard nameplate base frames")
    end

    NP.Health.UpdateColor = origColor
    NP.Health.ApplyAppearance = origAppear
    for i = 1, 20 do RemovePlate("nameplate" .. i) end
end)

---------------------------------------------------------------------------
-- 2. Feature-gated unit event registration & live sync
---------------------------------------------------------------------------
Check("feature-gated unit events stay unregistered when disabled and sync live on toggle/mode/rebind", function()
    local cfg = settingsStore.types.enemyNPC
    cfg.absorbs.enabled = false
    cfg.healPrediction.enabled = false
    cfg.powerBar.enabled = false
    cfg.renderMode = "bars"
    NP.BumpAppearanceGeneration()

    local plate, base = SpawnPlate("nameplate1", {
        canAttack = true, reaction = 2, health = 500, maxHealth = 1000, isPlayer = false, name = "Dummy",
    })
    -- Always-needed 6 core events present
    for _, ev in ipairs({
        "UNIT_HEALTH", "UNIT_MAXHEALTH", "UNIT_CLASSIFICATION_CHANGED",
        "UNIT_NAME_UPDATE", "UNIT_THREAT_LIST_UPDATE", "UNIT_FLAGS",
    }) do
        assert(plate._events[ev] == "nameplate1", "core event missing: " .. ev)
    end
    -- All 4 feature-gated events absent
    for _, ev in ipairs({
        "UNIT_ABSORB_AMOUNT_CHANGED", "UNIT_HEAL_PREDICTION",
        "UNIT_POWER_UPDATE", "UNIT_MAXPOWER",
    }) do
        assert(plate._events[ev] == nil, "disabled gated event must not register: " .. ev)
    end

    -- Enable all 3 features live -> Driver.Refresh() must register all 4 gated events
    cfg.absorbs.enabled = true
    cfg.healPrediction.enabled = true
    cfg.powerBar.enabled = true
    NP.Driver.Refresh()
    for _, ev in ipairs({
        "UNIT_ABSORB_AMOUNT_CHANGED", "UNIT_HEAL_PREDICTION",
        "UNIT_POWER_UPDATE", "UNIT_MAXPOWER",
    }) do
        assert(plate._events[ev] == "nameplate1", "enabled gated event must register live: " .. ev)
    end

    -- Switch to simplified -> all 4 gated events must unregister immediately
    cfg.renderMode = "simplified"
    NP.Driver.Refresh()
    for _, ev in ipairs({
        "UNIT_ABSORB_AMOUNT_CHANGED", "UNIT_HEAL_PREDICTION",
        "UNIT_POWER_UPDATE", "UNIT_MAXPOWER",
    }) do
        assert(plate._events[ev] == nil, "simplified mode must unregister gated event: " .. ev)
    end

    -- Switch back to bars -> all 4 gated events must re-register immediately
    cfg.renderMode = "bars"
    NP.Driver.Refresh()
    for _, ev in ipairs({
        "UNIT_ABSORB_AMOUNT_CHANGED", "UNIT_HEAL_PREDICTION",
        "UNIT_POWER_UPDATE", "UNIT_MAXPOWER",
    }) do
        assert(plate._events[ev] == "nameplate1", "leaving simplified must re-register gated event: " .. ev)
    end

    -- Friendly "off" mode must unregister all 4 optional events
    local fCfg = settingsStore.types.friendly
    fCfg.renderMode = "bars"
    fCfg.absorbs.enabled = true
    fCfg.healPrediction.enabled = true
    fCfg.powerBar.enabled = true
    settingsStore.friendly.enabled = true
    NP.BumpAppearanceGeneration()
    local fPlate = SpawnPlate("nameplate3", {
        canAttack = false, reaction = 5, health = 500, maxHealth = 1000, isPlayer = false, name = "AllyNPC",
    })
    assert(fPlate._events.UNIT_ABSORB_AMOUNT_CHANGED == "nameplate3"
        and fPlate._events.UNIT_HEAL_PREDICTION == "nameplate3"
        and fPlate._events.UNIT_POWER_UPDATE == "nameplate3",
        "friendly bars plate must register optional events")
    settingsStore.friendly.enabled = false
    NP.Driver.Refresh()
    assert(fPlate.npRenderMode == "off", "disabled friendly plate must resolve to off mode")
    for _, ev in ipairs({
        "UNIT_ABSORB_AMOUNT_CHANGED", "UNIT_HEAL_PREDICTION",
        "UNIT_POWER_UPDATE", "UNIT_MAXPOWER",
    }) do
        assert(fPlate._events[ev] == nil, "off mode must unregister optional event: " .. ev)
    end
    RemovePlate("nameplate3")
    settingsStore.friendly.enabled = true
    fCfg.renderMode = "nameonly"
    fCfg.absorbs.enabled = false
    fCfg.healPrediction.enabled = false
    fCfg.powerBar.enabled = false

    -- Whole-QUI profile switch via ns.Registry:RefreshAll("frames") & RefreshByCategories({"nameplates"})
    cfg.absorbs.enabled = false
    cfg.healPrediction.enabled = false
    cfg.powerBar.enabled = false
    NP.Driver.Refresh()
    assert(plate._events.UNIT_ABSORB_AMOUNT_CHANGED == nil
        and plate._events.UNIT_HEAL_PREDICTION == nil
        and plate._events.UNIT_POWER_UPDATE == nil,
        "setup: optional events must start unregistered")
    cfg.absorbs.enabled = true
    cfg.healPrediction.enabled = true
    cfg.powerBar.enabled = true
    ns.Registry:RefreshAll("frames")
    for _, ev in ipairs({
        "UNIT_ABSORB_AMOUNT_CHANGED", "UNIT_HEAL_PREDICTION",
        "UNIT_POWER_UPDATE", "UNIT_MAXPOWER",
    }) do
        assert(plate._events[ev] == "nameplate1",
            "whole-QUI Registry:RefreshAll('frames') must sync optional event: " .. ev)
    end
    cfg.absorbs.enabled = false
    ns.Registry:RefreshByCategories({ "nameplates" })
    assert(plate._events.UNIT_ABSORB_AMOUNT_CHANGED == nil,
        "Registry:RefreshByCategories({'nameplates'}) must sync optional events")
    cfg.absorbs.enabled = true
    NP.Driver.Refresh()

    -- Player unit with powerBar enabled must NEVER register UNIT_POWER_UPDATE / UNIT_MAXPOWER
    local pPlayer = SpawnPlate("nameplate2", {
        canAttack = true, reaction = 2, health = 500, maxHealth = 1000, isPlayer = true, name = "Rival",
    })
    assert(pPlayer._events.UNIT_POWER_UPDATE == nil and pPlayer._events.UNIT_MAXPOWER == nil,
        "player plates must not register power bar unit events")

    -- RebindPlate from NPC (power registered) -> Player (power must unregister & core rebind to new unit)
    world.units.nameplate9 = {
        canAttack = true, reaction = 2, health = 400, maxHealth = 1000, isPlayer = true, name = "ReboundPlayer",
    }
    base.unitToken = "nameplate9"
    plate:GetScript("OnEvent")(plate, "UNIT_HEALTH", "nameplate1")
    assert(plate.unit == "nameplate9", "rebind must switch unit")
    assert(plate._events.UNIT_HEALTH == "nameplate9", "core event must rebind to nameplate9")
    assert(plate._events.UNIT_POWER_UPDATE == nil and plate._events.UNIT_MAXPOWER == nil,
        "rebind to player must unregister power events")

    -- ClearUnit hygiene for new cache fields
    RemovePlate("nameplate9")
    RemovePlate("nameplate2")
    assert(plate.npRegUnit == nil and plate.npRegAbsorbs == nil
        and plate.npRegHealPredict == nil and plate.npRegPower == nil
        and plate.npLastPowerMax == nil and plate.npLastPowerToken == nil
        and plate.npLastHealMax == nil,
        "ClearUnit must reset all event & bar cache fields")

    cfg.absorbs.enabled = false
    cfg.healPrediction.enabled = false
    cfg.powerBar.enabled = false
end)

-- Astra R22 #4: petMinion renders nameonly for dungeon-friendly minions and bars for hostile ones, so a plate
-- moving between them must be restyled even though its type never changes.
Check("petMinion nameonly <-> bars transitions restyle and sync all 4 optional unit events", function()
    local cfg = settingsStore.types.petMinion
    local context, savedInstance = NP.Extras.GetContext(), NP.Extras.GetContext().inInstance
    local savedFriendlyMode = settingsStore.friendly.showInInstances
    cfg.absorbs.enabled, cfg.healPrediction.enabled, cfg.powerBar.enabled = true, true, true
    context.inInstance, settingsStore.friendly.showInInstances = true, "nameonly"
    NP.BumpAppearanceGeneration()

    local MINIONS = {
        nameonly = { canAttack = false, reaction = 5, health = 500, maxHealth = 1000, name = "AllyPet", isMinion = true },
        bars = { canAttack = true, reaction = 2, health = 500, maxHealth = 1000, name = "EnemyPet", isMinion = true },
    }
    local function verify(plate, unit, mode, label)
        assert(plate.npType == "petMinion" and plate.npRenderMode == mode,
            label .. ": petMinion must resolve " .. mode .. " (got " .. tostring(plate.npRenderMode) .. ")")
        assert((plate.healthBar._shown == true) == (mode == "bars"), label .. ": health bar must follow " .. mode)
        for _, ev in ipairs({
            "UNIT_ABSORB_AMOUNT_CHANGED", "UNIT_HEAL_PREDICTION", "UNIT_POWER_UPDATE", "UNIT_MAXPOWER",
        }) do
            local want = mode == "bars" and unit or nil
            assert(plate._events[ev] == want, label .. ": " .. ev .. " must be "
                .. (want and "registered on bars" or "unregistered on nameonly"))
        end
    end

    -- Full restyles and recolors one unit event causes
    local function countRestyles(plate, event)
        local styled, colored = 0, 0
        local savedApply, savedColor = NP.Health.ApplyAppearance, NP.Health.UpdateColor
        NP.Health.ApplyAppearance = function(...)
            styled = styled + 1
            return savedApply(...)
        end
        NP.Health.UpdateColor = function(...)
            colored = colored + 1
            return savedColor(...)
        end
        plate:GetScript("OnEvent")(plate, event, plate.unit)
        NP.Health.ApplyAppearance, NP.Health.UpdateColor = savedApply, savedColor
        return styled, colored
    end

    for _, step in ipairs({ { "nameonly", "bars" }, { "bars", "nameonly" } }) do
        local from, to = step[1], step[2]
        local label = from .. " -> " .. to
        -- Recycled through the pool
        local first = SpawnPlate("nameplateMinionA", MINIONS[from])
        verify(first, "nameplateMinionA", from, label .. " setup")
        RemovePlate("nameplateMinionA")
        local plate, base = SpawnPlate("nameplateMinionB", MINIONS[to])
        assert(plate == first, "precondition: the pooled plate must be reused")
        verify(plate, "nameplateMinionB", to, label .. " (recycled)")
        -- Rebound to another unit without leaving the screen
        world.units.nameplateMinionC = MINIONS[from]
        base.unitToken = "nameplateMinionC"
        plate:GetScript("OnEvent")(plate, "UNIT_HEALTH", "nameplateMinionB")
        verify(plate, "nameplateMinionC", from, label .. " (rebound back)")
        -- Reaction only known once the name arrives
        world.units.nameplateMinionC = MINIONS[to]
        plate:GetScript("OnEvent")(plate, "UNIT_NAME_UPDATE", "nameplateMinionC")
        verify(plate, "nameplateMinionC", to, label .. " (late reaction)")
        -- A restyle without a new appearance generation
        world.units.nameplateMinionC = MINIONS[from]
        NP.Driver.ComputeUnitState(plate)
        NP.RestyleSinglePlate(plate)
        verify(plate, "nameplateMinionC", from, label .. " (single restyle)")
        -- Astra R23 #4: a live reaction change arrives through either event, and only the change restyles
        for _, event in ipairs({ "UNIT_FLAGS", "UNIT_CLASSIFICATION_CHANGED" }) do
            for _, mode in ipairs({ to, from }) do
                world.units.nameplateMinionC = MINIONS[mode]
                local styled, colored = countRestyles(plate, event)
                verify(plate, "nameplateMinionC", mode, label .. " (" .. event .. " to " .. mode .. ")")
                assert(styled == 1 and colored >= 1, label .. ": " .. event .. " must restyle a changed reaction once")
                styled, colored = countRestyles(plate, event)
                assert(styled == 0 and colored == 0, label .. ": " .. event .. " must not restyle an unchanged reaction")
            end
        end
        RemovePlate("nameplateMinionC")
        world.units.nameplateMinionB = nil
    end

    -- A pulled neutral mob keeps its type and mode, so it needs its hostile color but no new appearance
    local npcColors = settingsStore.types.enemyNPC.colors
    npcColors.neutral, npcColors.hostile = { 1, 0.8, 0.1 }, { 0.8, 0.1, 0.1 }
    local pulled = SpawnPlate("nameplateMinionA", {
        canAttack = true, reaction = 4, health = 500, maxHealth = 1000, name = "NeutralMob",
    })
    deferOnUpdate(deferFrame)
    assert(pulled.npType == "enemyNPC" and pulled.npReaction == "neutral", "precondition: neutral enemyNPC")
    assert(pulled.npLastG == 0.8, "precondition: neutral color")
    world.units.nameplateMinionA.reaction = 2
    local styled, colored = countRestyles(pulled, "UNIT_FLAGS")
    npcColors.neutral, npcColors.hostile = nil, nil
    assert(pulled.npReaction == "hostile" and pulled.npLastG == 0.1 and styled == 0 and colored == 1,
        "Astra R23 #4: neutral -> hostile must recolor the plate without a full restyle")
    -- A reaction the client does not give out counts as hostile, as on spawn
    local savedReaction = UnitReaction
    for name, read in pairs({
        missing = noop,
        secret = function() return SecretSentinel.MakeSecretSentinel("reaction") end,
        failing = function() error("restricted") end,
    }) do
        UnitReaction = function() return 4 end
        countRestyles(pulled, "UNIT_FLAGS")
        assert(pulled.npReaction == "neutral", "precondition: neutral again")
        UnitReaction = read
        countRestyles(pulled, "UNIT_FLAGS")
        assert(pulled.npReaction == "hostile", "Astra R23 #4: a " .. name .. " reaction must count as hostile")
    end
    UnitReaction = savedReaction
    -- Unchanged events are the hot path during a pull
    local onEvent = pulled:GetScript("OnEvent")
    for _ = 1, 200 do onEvent(pulled, "UNIT_FLAGS", "nameplateMinionA") end
    collectgarbage("collect")
    collectgarbage("collect")
    collectgarbage("stop")
    local memBefore = collectgarbage("count")
    for _ = 1, 5000 do onEvent(pulled, "UNIT_FLAGS", "nameplateMinionA") end
    local bytes = (collectgarbage("count") - memBefore) * 1024 / 5000
    collectgarbage("restart")
    assert(bytes < 16, ("Astra R23 #4: an unchanged UNIT_FLAGS must not allocate (got %.1f B/event)"):format(bytes))
    RemovePlate("nameplateMinionA")

    -- Same type and same mode must still skip the restyle
    local restyles, savedApply = 0, NP.Health.ApplyAppearance
    local warm = SpawnPlate("nameplateMinionA", MINIONS.bars)
    RemovePlate("nameplateMinionA")
    NP.Health.ApplyAppearance = function(...)
        restyles = restyles + 1
        return savedApply(...)
    end
    assert(SpawnPlate("nameplateMinionB", MINIONS.bars) == warm, "precondition: the pooled plate must be reused")
    NP.Health.ApplyAppearance = savedApply
    assert(restyles == 0, "recycling within one mode must not restyle")
    RemovePlate("nameplateMinionB")

    cfg.absorbs.enabled, cfg.healPrediction.enabled, cfg.powerBar.enabled = false, false, false
    context.inInstance, settingsStore.friendly.showInInstances = savedInstance, savedFriendlyMode
    NP.BumpAppearanceGeneration()
end)

---------------------------------------------------------------------------
-- 3. PinPlateScale multiplier caching & secret UIParent scale safety
---------------------------------------------------------------------------
Check("PinPlateScale caches multipliers, reacts to edits/scale changes, and handles secret scale", function()
    local plateScaleCalls = 0
    local origPlateScale = NP.PlateScale
    NP.PlateScale = function(s)
        plateScaleCalls = plateScaleCalls + 1
        return origPlateScale(s)
    end

    local plate = SpawnPlate("nameplate1", {
        canAttack = true, reaction = 2, health = 100, maxHealth = 100, name = "ScaleTest",
    })
    plateScaleCalls = 0
    for _ = 1, 20 do
        plate.npIsTarget = not plate.npIsTarget
        NP.Driver.PinPlateScale(plate)
    end
    assert(plateScaleCalls == 0,
        "PinPlateScale must reuse cached scale multipliers across target switches (calls=" .. plateScaleCalls .. ")")

    -- Mutating layout.scale must immediately recompute
    settingsStore.layout.scale = 1.5
    plate.npIsTarget = false
    NP.Driver.PinPlateScale(plate)
    assert(plateScaleCalls == 1 and math.abs(plate._scale - 1.5) < 1e-6,
        "PinPlateScale must detect layout.scale mutation immediately")

    -- Mutating layout.targetScale must immediately recompute target plate scale
    settingsStore.layout.targetScale = 1.4
    plate.npIsTarget = true
    NP.Driver.PinPlateScale(plate)
    assert(plateScaleCalls == 2 and math.abs(plate._scale - (1.5 * 1.4)) < 1e-6,
        "PinPlateScale must detect layout.targetScale mutation immediately")

    -- Verify PinPlateScale reads UIParent:GetEffectiveScale directly (no captured-upvalue pcall in hot path)
    spyPinScalePcalls = 0
    spyPinScaleActive = true
    NP.Driver.PinPlateScale(plate)
    spyPinScaleActive = false
    assert(spyPinScalePcalls == 0, "PinPlateScale must not invoke pcall on steady-state scale reads")

    -- Secret UIParent:GetEffectiveScale must never throw
    local origGetES = UIParent.GetEffectiveScale
    UIParent.GetEffectiveScale = function() return SecretSentinel.MakeSecretSentinel() end
    local okSecret = pcall(NP.Driver.PinPlateScale, plate)
    UIParent.GetEffectiveScale = origGetES
    assert(okSecret, "PinPlateScale must survive secret UIParent:GetEffectiveScale")

    settingsStore.layout.scale = 1.0
    settingsStore.layout.targetScale = 1.2
    NP.PlateScale = origPlateScale
    RemovePlate("nameplate1")
end)

---------------------------------------------------------------------------
-- 4. plate_health.lua: Secret safety, smooth probe, dead skip, power cache, 0-closure UpdateName
---------------------------------------------------------------------------
Check("plate_health.lua: secret values, smooth probe, dead-check skip, power cache, UpdateName", function()
    local cfg = settingsStore.types.enemyNPC
    cfg.powerBar.enabled = true
    cfg.absorbs.enabled = true
    cfg.healPrediction.enabled = true
    cfg.health.smooth = true
    NP.BumpAppearanceGeneration()

    local plate = SpawnPlate("nameplate1", {
        canAttack = true, reaction = 2, health = 750, maxHealth = 1000, pct = 75, name = "LongMonsterNameHere",
    })
    deferOnUpdate(deferFrame)

    -- 4a. Plain hp > 0 skips UnitIsDeadOrGhost completely and avoids per-tick smooth SetValue pcall
    world.deadCalls = 0
    spySetValueTarget = plate.healthBar.SetValue
    spySetValuePcalls = 0
    NP.Health.UpdateHealth(plate)
    assert(world.deadCalls == 0, "alive plain hp > 0 must skip UnitIsDeadOrGhost (calls=" .. world.deadCalls .. ")")
    assert(plate.healthBar._lastInterp == Enum.StatusBarInterpolation.ExponentialEaseOut,
        "smooth interp must be passed to SetValue")
    local firstTickPcalls = spySetValuePcalls
    for _ = 1, 5 do NP.Health.UpdateHealth(plate) end
    local steadyPcalls = spySetValuePcalls - firstTickPcalls
    spySetValueTarget = nil
    assert(steadyPcalls == 0,
        "steady-state smooth SetValue must not re-probe via pcall (saw " .. steadyPcalls .. ")")

    -- Plain hp == 0 still checks UnitIsDeadOrGhost and shows 0%
    world.units.nameplate1.health = 0
    world.units.nameplate1.dead = true
    NP.Health.UpdateHealth(plate)
    assert(world.deadCalls == 1 and plate.healthText._text == "0%",
        "hp == 0 must check UnitIsDeadOrGhost and render 0%")

    -- 4b. Secret hp / maxHP / pct / dead / name / power / absorb / heal under LoadInstrumented!
    -- Also test complete plain -> secret -> same-plain range recovery for all 4 status bars!
    world.units.nameplate1.health = 500
    world.units.nameplate1.maxHealth = 1000
    world.units.nameplate1.dead = false
    world.absorbs.nameplate1 = 150
    world.incomingHeals.nameplate1 = 200
    world.powerType.nameplate1 = 0
    world.powerMax.nameplate1 = 100
    world.powerCur.nameplate1 = 50
    NP.Health.UpdateHealth(plate)
    NP.Health.UpdateAbsorbs(plate)
    NP.Health.UpdateHealPrediction(plate)
    NP.Health.UpdatePower(plate)
    assert(plate.npLastMaxHP == 1000 and plate.npLastAbsorbMax == 1000
        and plate.npLastHealMax == 1000 and plate.npLastPowerMax == 100,
        "setup: plain maxima must populate all 4 bar range caches")

    -- Verify UpdateHealPrediction caches npLastHealMax across unchanged maxHP ticks
    local healMinMaxBefore = plate.healPredictBar._minMaxCalls
    world.incomingHeals.nameplate1 = 250
    NP.Health.UpdateHealPrediction(plate)
    assert(plate.healPredictBar._minMaxCalls == healMinMaxBefore,
        "unchanged maxHP must skip healPredictBar:SetMinMaxValues")

    local sHp = SecretSentinel.MakeSecretSentinel()
    local sMax = SecretSentinel.MakeSecretSentinel()
    local sPct = SecretSentinel.MakeSecretSentinel()
    local sDead = SecretSentinel.MakeSecretSentinel()
    local sName = SecretSentinel.MakeSecretSentinel()
    local sAbsorb = SecretSentinel.MakeSecretSentinel()
    local sHeal = SecretSentinel.MakeSecretSentinel()
    local sPowMax = SecretSentinel.MakeSecretSentinel()
    local sPowCur = SecretSentinel.MakeSecretSentinel()

    world.units.nameplate1.health = sHp
    world.units.nameplate1.maxHealth = sMax
    world.units.nameplate1.pct = sPct
    world.units.nameplate1.dead = sDead
    world.units.nameplate1.name = sName
    world.absorbs.nameplate1 = sAbsorb
    world.incomingHeals.nameplate1 = sHeal
    world.powerType.nameplate1 = 0
    world.powerMax.nameplate1 = sPowMax
    world.powerCur.nameplate1 = sPowCur

    world.deadCalls = 0
    truncCalls = 0

    NP.Health.UpdateHealth(plate)
    assert(world.deadCalls == 1, "secret hp must NOT skip UnitIsDeadOrGhost")
    assert(plate.npLastMaxHP == nil, "secret maxHP must invalidate npLastMaxHP (never cache secret or retain stale plain)")
    assert(plate.healthBar._value == sHp and plate.healthBar._minMaxHi == sMax,
        "secret hp/maxHP must route to StatusBar sinks")

    NP.Health.UpdateName(plate)
    assert(truncCalls == 0, "secret name must bypass Helpers.TruncateUTF8")
    assert(plate.nameText._text == sName, "secret name must forward straight to SetText sink")

    NP.Health.UpdateAbsorbs(plate)
    assert(plate.npLastAbsorbMax == nil and plate.absorbBar._value == sAbsorb and plate.absorbBar._minMaxHi == sMax,
        "secret absorb must route to StatusBar and invalidate npLastAbsorbMax")

    NP.Health.UpdateHealPrediction(plate)
    assert(plate.npLastHealMax == nil and plate.healPredictBar._value == sHeal and plate.healPredictBar._minMaxHi == sMax,
        "secret heal must route to StatusBar and invalidate npLastHealMax")

    NP.Health.UpdatePower(plate)
    assert(plate.npLastPowerMax == nil and plate.powerBar._value == sPowCur and plate.powerBar._minMaxHi == sPowMax,
        "secret power must route to StatusBar and invalidate npLastPowerMax")

    -- Restore exact prior plain maxima (1000 / 100): ALL 4 bars must rewrite SetMinMaxValues!
    world.units.nameplate1.health = 600
    world.units.nameplate1.maxHealth = 1000
    world.units.nameplate1.pct = 60
    world.units.nameplate1.dead = false
    world.absorbs.nameplate1 = 150
    world.incomingHeals.nameplate1 = 200
    world.powerMax.nameplate1 = 100
    world.powerCur.nameplate1 = 60
    local hmBefore = plate.healthBar._minMaxCalls
    local amBefore = plate.absorbBar._minMaxCalls
    local hpmBefore = plate.healPredictBar._minMaxCalls
    local pmBefore = plate.powerBar._minMaxCalls
    NP.Health.UpdateHealth(plate)
    NP.Health.UpdateAbsorbs(plate)
    NP.Health.UpdateHealPrediction(plate)
    NP.Health.UpdatePower(plate)
    assert(plate.healthBar._minMaxCalls == hmBefore + 1 and plate.healthBar._minMaxHi == 1000,
        "plain->secret->same-plain must rewrite healthBar SetMinMaxValues")
    assert(plate.absorbBar._minMaxCalls == amBefore + 1 and plate.absorbBar._minMaxHi == 1000,
        "plain->secret->same-plain must rewrite absorbBar SetMinMaxValues")
    assert(plate.healPredictBar._minMaxCalls == hpmBefore + 1 and plate.healPredictBar._minMaxHi == 1000,
        "plain->secret->same-plain must rewrite healPredictBar SetMinMaxValues")
    assert(plate.powerBar._minMaxCalls == pmBefore + 1 and plate.powerBar._minMaxHi == 100,
        "plain->secret->same-plain must rewrite powerBar SetMinMaxValues")

    -- Disabling absorbs hides absorbBar and npAbsorbText and resets npAbsorbHidden
    cfg.absorbs.showText = true
    NP.Driver.Refresh()
    world.absorbs.nameplate1 = 300
    NP.Health.UpdateAbsorbs(plate)
    assert(plate.absorbBar._shown == true and plate.npAbsorbText._shown == true and plate.npAbsorbHidden == false,
        "enabled absorb must show bar and text")
    cfg.absorbs.enabled = false
    NP.Driver.Refresh()
    assert(plate.absorbBar._shown == false and plate.npAbsorbText._shown == false and plate.npAbsorbHidden == true,
        "disabling absorbs must hide absorbBar & npAbsorbText and set npAbsorbHidden=true")
    plate.absorbBar:Show()
    plate.npAbsorbText:Show()
    plate.npAbsorbHidden = false
    NP.Health.UpdateAbsorbs(plate)
    assert(plate.absorbBar._shown == false and plate.npAbsorbText._shown == false and plate.npAbsorbHidden == true,
        "UpdateAbsorbs when disabled must hide absorbBar & npAbsorbText and reset npAbsorbHidden")
    cfg.absorbs.showText = false
    cfg.absorbs.enabled = true
    NP.Driver.Refresh()

    -- 4c. Plain UpdateName truncates cleanly
    world.units.nameplate1.name = "VeryLongMonsterNameIndeed"
    truncCalls = 0
    NP.Health.UpdateName(plate)
    assert(truncCalls == 1 and plate.nameText._text == "VeryLongMons",
        "plain name must truncate via TruncateUTF8")

    -- 4d. UpdatePower caches npLastPowerMax and npLastPowerToken to skip redundant calls
    world.powerType.nameplate1 = 0
    world.powerMax.nameplate1 = 500
    world.powerCur.nameplate1 = 250
    plate.npLastPowerMax = nil
    plate.npLastPowerToken = nil
    plate.powerBar._minMaxCalls = 0
    plate.powerBar._setColorCalls = 0
    NP.Health.UpdatePower(plate)
    assert(plate.powerBar._minMaxCalls == 1 and plate.powerBar._setColorCalls == 1,
        "first UpdatePower must set minMax and color")
    for cur = 240, 200, -10 do
        world.powerCur.nameplate1 = cur
        NP.Health.UpdatePower(plate)
    end
    assert(plate.powerBar._minMaxCalls == 1 and plate.powerBar._setColorCalls == 1,
        "unchanged powerMax/token must skip SetMinMaxValues and SetStatusBarColor")
    -- Change power max -> updates SetMinMaxValues only
    world.powerMax.nameplate1 = 600
    NP.Health.UpdatePower(plate)
    assert(plate.powerBar._minMaxCalls == 2 and plate.powerBar._setColorCalls == 1,
        "changed maxP must update SetMinMaxValues without re-setting color")

    -- ApplyAppearance must reset npLastPowerToken so next UpdatePower reapplies color
    NP.Health.ApplyAppearance(plate, cfg)
    assert(plate.npLastPowerToken == nil, "ApplyAppearance must reset npLastPowerToken")
    NP.Health.UpdatePower(plate)
    assert(plate.powerBar._setColorCalls == 2,
        "UpdatePower after ApplyAppearance must reapply power bar color")

    -- Real core/utils.lua Helpers.TruncateUTF8 must allocate 0 bytes on plain short names
    local origTrunc = ns.Helpers.TruncateUTF8
    ns.Helpers.TruncateUTF8 = realUtilsTruncateUTF8
    world.units.nameplate1.name = "ShortMob"
    local jitWasOn = jit and jit.status and jit.status()
    if jit and jit.off then jit.off() end
    for _ = 1, 100 do NP.Health.UpdateName(plate) end
    collectgarbage("collect")
    collectgarbage("collect")
    collectgarbage("stop")
    NP.Health.UpdateName(plate) -- Lua 5.1 shrinks the stack when it collects, and has to grow it again
    local nameMem0 = collectgarbage("count")
    for _ = 1, 1000 do NP.Health.UpdateName(plate) end
    local nameMem1 = collectgarbage("count")
    collectgarbage("restart")
    if jitWasOn and jit.on then jit.on() end
    ns.Helpers.TruncateUTF8 = origTrunc
    assert((nameMem1 - nameMem0) < 0.01,
        string.format("plain UpdateName with real TruncateUTF8 must allocate 0 bytes (saw %.3f KB/1000)",
            nameMem1 - nameMem0))

    RemovePlate("nameplate1")
    cfg.powerBar.enabled = false
    cfg.absorbs.enabled = false
    cfg.healPrediction.enabled = false
end)

-- 4e. Verify smooth SetValue fallback when 2-arg SetValue throws (isolated load)
Check("plate_health.lua: smooth SetValue falls back cleanly on clients rejecting 2nd arg", function()
    smoothThrows = true
    local ns2 = {
        Helpers = ns.Helpers,
        UIKit = ns.UIKit,
        Addon = ns.Addon,
        QUI_Nameplates = {
            Plain = NP.Plain,
            GetBarTexture = NP.GetBarTexture,
            ResolveFont = NP.ResolveFont,
            GetTypeSettings = NP.GetTypeSettings,
        },
    }
    assert(SecretSentinel.LoadInstrumented("QUI_Nameplates/nameplates/plate_health.lua"))("QUI_Nameplates", ns2)
    local p = NewFrame(UIParent)
    ns2.QUI_Nameplates.Health.Build(p)
    p.unit = "nameplateFallback"
    p.npSmoothInterp = Enum.StatusBarInterpolation.ExponentialEaseOut
    p.npHealthTextStyle = "none"
    world.units.nameplateFallback = { health = 42, maxHealth = 100 }
    ns2.QUI_Nameplates.Health.UpdateHealth(p)
    assert(p.healthBar._value == 42 and p.healthBar._lastInterp == nil,
        "first failing smooth probe must fall back to 1-arg SetValue")
    world.units.nameplateFallback.health = 77
    ns2.QUI_Nameplates.Health.UpdateHealth(p)
    assert(p.healthBar._value == 77 and p.healthBar._lastInterp == nil,
        "subsequent ticks must bypass 2-arg SetValue without throwing")
    world.units.nameplateFallback = nil
    smoothThrows = false
end)

---------------------------------------------------------------------------
-- 5. plate_debuff_tints.lua: Pre-compiled templates, isolation, invalidation, secret safety
---------------------------------------------------------------------------
Check("plate_debuff_tints: compiles once across 25 plates, isolates state, invalidates cleanly, never caches secrets", function()
    local tintActive = E.NewTrackedElement({ 100, 200 }, "healthTint")
    tintActive.auraType = "HARMFUL"
    tintActive.onlyMine = true
    tintActive.onlyMineSpells[200] = false
    tintActive.healthTint = { match = "all", priority = 3, missing = {} }
    tintActive.color = { 0.9, 0.2, 0.2, 0.5 }

    local tintMissing = E.NewTrackedElement({ 100, 300 }, "healthTint")
    tintMissing.auraType = "HARMFUL"
    tintMissing.onlyMine = true
    tintMissing.healthTint = { match = "all", priority = 5, missing = { [100] = true, [300] = true } }
    tintMissing.color = { 0.2, 0.8, 0.9, 0.6 }

    local strip = E.NewFilterStripElement("HARMFUL")
    settingsStore.types.enemyNPC.auras.elements["*"] = { tintActive, strip, tintMissing }
    NP.BumpAppearanceGeneration()

    candidateCalls = 0
    ensureSeededCalls = 0
    surfaceCalls = {}
    world.secrets.spellExistsCalls = 0
    world.secrets.auraPrivateCalls = 0

    local batch = {}
    for i = 1, 25 do
        local tok = "nameplate" .. i
        world.auras[tok] = {}
        local p = SpawnPlate(tok, {
            canAttack = true, reaction = 2, health = 500, maxHealth = 1000, name = "TintMob" .. i,
        })
        batch[i] = p
    end

    -- Compiled EXACTLY ONCE on plate 1 (4 spells across 2 tint rules); 0 compiles on plates 2..25!
    assert(candidateCalls == 4,
        "TrackedSpellCandidates must run only once per generation (expected 4, got " .. candidateCalls .. ")")
    -- EnsureSeeded runs only once on plate 1; 0 on plates 2..25!
    assert(ensureSeededCalls == 1,
        "EnsureSeeded must run only once per generation (expected 1, got " .. ensureSeededCalls .. ")")
    -- DoesSpellExist / AuraIsPrivate cached across all 25 plates (3 distinct missing IDs: 100, 101, 300)
    assert(world.secrets.spellExistsCalls == 3 and world.secrets.auraPrivateCalls == 3,
        "static DoesSpellExist/AuraIsPrivate must cache across 25 plates (got "
            .. world.secrets.spellExistsCalls .. "/" .. world.secrets.auraPrivateCalls .. ")")

    -- Verify shared read-only compiled template AND strictly separate per-plate bindings
    local r1 = batch[1].npDebuffTints.rules[1]
    local r25 = batch[25].npDebuffTints.rules[1]
    assert(r1.compiled == r25.compiled, "plates must share the immutable compiled rule template")
    assert(r1 ~= r25, "per-plate rule bindings must be distinct tables")
    assert(r1.cover ~= r25.cover and r1.cover._shown == true and r25.cover._shown == true,
        "each plate must own its own cover frame")

    -- Cross-plate isolation: put aura 100+300 on plate 1 only -> plate 1 hides cover, plate 25 keeps cover!
    world.auras.nameplate1 = {
        { spellId = 100, auraInstanceID = 1, sourceUnit = "player" },
        { spellId = 300, auraInstanceID = 2, sourceUnit = "player" },
    }
    local ev1 = batch[1].npDebuffTints.events
    ev1:GetScript("OnEvent")(ev1, "UNIT_AURA", "nameplate1", { isFullUpdate = true })
    assert(r1.cover._shown == false and r25.cover._shown == true,
        "plate 1 aura change must NEVER leak to plate 25")

    -- Clearing plate 1 must NOT corrupt shared template or plate 25!
    RemovePlate("nameplate1")
    assert(r25.cover._shown == true and next(batch[25].npDebuffTints.watched) ~= nil,
        "clearing plate 1 must not wipe shared watched map or affect plate 25")

    -- Verify plate_auras hoisted closures, static passOpts, opts fields & regen callback
    assert(#surfaceCalls >= 25, "AuraSurface.ApplyElementPass must have run for all 25 plates")
    local firstCall = surfaceCalls[1]
    assert(firstCall.unit == "nameplate1", "passOpts.unit must carry plate.unit")
    assert(firstCall.allowCreate == true, "passOpts.allowCreate must be true during ApplyAppearance")
    assert(type(firstCall.profileFor(strip)) == "table", "hoisted profileFor must resolve element profile")
    local dummyContainer = NewFrame(batch[2])
    firstCall.onContainerReady(dummyContainer)
    assert(type(dummyContainer._quiFeederAttach) == "function"
        and type(dummyContainer._quiFeederDetach) == "function",
        "hoisted onContainerReady must wire feeder callbacks")
    firstCall.anchorContainer(dummyContainer, batch[2], strip, {})
    assert(dummyContainer._pointCalls == 1, "hoisted anchorContainer must position container")
    local queuedHost, queuedFn
    local origQueueRegen = ns.AuraGlue.QueueRegenWork
    ns.AuraGlue.QueueRegenWork = function(h, fn) queuedHost, queuedFn = h, fn end
    firstCall.onIncomplete(batch[2])
    ns.AuraGlue.QueueRegenWork = origQueueRegen
    assert(queuedHost == batch[2] and type(queuedFn) == "function",
        "hoisted onIncomplete must queue regen work")
    local callsBeforeRegen = #surfaceCalls
    queuedFn(batch[2])
    assert(#surfaceCalls == callsBeforeRegen + 1 and surfaceCalls[#surfaceCalls].allowCreate == true,
        "queued ReapplyOnRegen must rerun ApplyElementPass with allowCreate=true")
    for i = 2, 25 do
        local c = surfaceCalls[i]
        assert(c.opts == firstCall.opts, "passOpts table must be reused across plates")
        assert(c.profileFor == firstCall.profileFor
            and c.onContainerReady == firstCall.onContainerReady
            and c.anchorContainer == firstCall.anchorContainer
            and c.onIncomplete == firstCall.onIncomplete,
            "ApplyElementPass callbacks must be hoisted module-level functions")
        assert(c.elements == firstCall.elements and #c.elements == 1 and c.elements[1] == strip,
            "pre-split ordinary elements must be reused without mutation")
    end

    -- Verify ResolveElements default seeding for absent settings.auras, disabled, and empty buckets
    local defaultElems = NP.Auras.ResolveElements({}, false)
    assert(#defaultElems == 3, "ResolveElements({}) must preserve 3 default nameplate strips (got " .. #defaultElems .. ")")
    assert(#NP.Auras.ResolveElements({ auras = { enabled = false } }, false) == 0,
        "explicitly disabled auras must return 0 elements")
    assert(#NP.Auras.ResolveElements({ auras = { enabled = true, elementsSeeded = true, elements = { ["*"] = {} } } }, false) == 0,
        "explicitly emptied bucket must return 0 elements")

    -- Verify in-place mutation of onlyMineSpells[200], onlyMine, healthTint.missing, and tint reclassification
    candidateCalls = 0
    tintActive.onlyMineSpells[200] = true
    NP.Auras.ApplyAppearance(batch[2])
    assert(candidateCalls == 4,
        "in-place onlyMineSpells[200] false->true flip must invalidate compiled plan (calls=" .. candidateCalls .. ")")

    candidateCalls = 0
    tintActive.onlyMine = false
    NP.Auras.ApplyAppearance(batch[2])
    assert(candidateCalls == 4,
        "in-place onlyMine flip must invalidate compiled plan (calls=" .. candidateCalls .. ")")
    tintActive.onlyMine = true

    candidateCalls = 0
    tintMissing.healthTint.missing[300] = false
    NP.Auras.ApplyAppearance(batch[2])
    assert(candidateCalls == 4,
        "in-place healthTint.missing[id] flip must invalidate compiled plan (calls=" .. candidateCalls .. ")")
    tintMissing.healthTint.missing[300] = true

    -- In-place reclassification (tint -> ordinary icon and back) must invalidate resolvedCache
    tintActive.displayType = "icon"
    local reclassElems = NP.Auras.ResolveElements(settingsStore.types.enemyNPC, true)
    assert(#reclassElems == 3, "reclassified element remains in ResolveElements")
    surfaceCalls = {}
    NP.Auras.ApplyAppearance(batch[2])
    assert(#surfaceCalls == 1 and #surfaceCalls[1].elements == 2,
        "reclassifying tint -> icon must move it into ordinary elements immediately")
    tintActive.displayType = "healthTint"
    surfaceCalls = {}
    NP.Auras.ApplyAppearance(batch[2])
    assert(#surfaceCalls == 1 and #surfaceCalls[1].elements == 1,
        "reclassifying icon -> tint must remove it from ordinary elements immediately")

    -- Verify cacheEventFrame actually registered all 4 invalidation events
    local cacheEv = NP.DebuffTints._cacheEventFrame
    assert(cacheEv, "DebuffTints cache event frame must exist")
    assert(cacheEv._events.ADDON_RESTRICTION_STATE_CHANGED == "all"
        and cacheEv._events.SPELLS_CHANGED == "all"
        and cacheEv._events.PLAYER_SPECIALIZATION_CHANGED == "all"
        and cacheEv._events.PLAYER_ENTERING_WORLD == "all",
        "DebuffTints must register ADDON_RESTRICTION_STATE_CHANGED, SPELLS_CHANGED, PLAYER_SPECIALIZATION_CHANGED, PLAYER_ENTERING_WORLD")

    -- Verify SPELLS_CHANGED invalidates caches WITHOUT synchronously rescanning live plates;
    -- coalesced OnSpellMapsRebuilt drives live plate reapplies.
    candidateCalls = 0
    world.secrets.spellExistsCalls = 0
    world.secrets.auraPrivateCalls = 0
    dynamicAliases[300] = { [333] = true }
    world.auras.nameplate2 = {
        { spellId = 100, auraInstanceID = 10, sourceUnit = "player" },
        { spellId = 333, auraInstanceID = 11, sourceUnit = "player" },
    }
    cacheEv:GetScript("OnEvent")(cacheEv, "SPELLS_CHANGED")
    assert(candidateCalls == 0,
        "SPELLS_CHANGED must invalidate caches without synchronous live-plate rescan (calls=" .. candidateCalls .. ")")
    -- OnSpellMapsRebuilt recompiles once across live plates and flushes SpellExists/AuraIsPrivate
    NP.DebuffTints.OnSpellMapsRebuilt()
    assert(candidateCalls == 4, "OnSpellMapsRebuilt must recompile plan once across live plates")
    assert(world.secrets.spellExistsCalls == 4 and world.secrets.auraPrivateCalls == 4,
        "OnSpellMapsRebuilt must flush DoesSpellExist & AuraIsPrivate caches (including alias 333)")
    assert(batch[2].npDebuffTints.watched[333] ~= nil and batch[2].npDebuffTints.rules[1].cover._shown == false,
        "OnSpellMapsRebuilt must immediately reapply live bindings so alias 333 satisfies missing rule")
    dynamicAliases[300] = nil
    world.auras.nameplate2 = {}
    NP.DebuffTints.OnSpellMapsRebuilt()
    assert(batch[2].npDebuffTints.rules[1].cover._shown == true,
        "removing alias + OnSpellMapsRebuilt must restore missing cover on live plate")

    -- Verify CDM spell-map rebuild invalidation (COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED -> PLAYER_REGEN_ENABLED)
    ns.CDMSpellData = { mapGen = 1 }
    NP.Auras.ApplyAppearance(batch[2])
    assert(batch[2].npDebuffTints.rules[1].cover._shown == true, "setup: missing cover active before alias")
    dynamicAliases[300] = { [344] = true }
    ns.CDMSpellData.mapGen = 2
    NP.DebuffTints.OnSpellMapsRebuilt()
    world.auras.nameplate2 = {
        { spellId = 100, auraInstanceID = 20, sourceUnit = "player" },
        { spellId = 344, auraInstanceID = 21, sourceUnit = "player" },
    }
    batch[2].npDebuffTints.events:GetScript("OnEvent")(
        batch[2].npDebuffTints.events, "UNIT_AURA", "nameplate2", { isFullUpdate = true })
    assert(batch[2].npDebuffTints.rules[1].cover._shown == false,
        "CDM map rebuild must update live plate watched set for new alias 344")
    local pNew = SpawnPlate("nameplate26", {
        canAttack = true, reaction = 2, health = 500, maxHealth = 1000, name = "PostAliasMob",
    })
    world.auras.nameplate26 = {
        { spellId = 100, auraInstanceID = 22, sourceUnit = "player" },
        { spellId = 344, auraInstanceID = 23, sourceUnit = "player" },
    }
    NP.Auras.ApplyAppearance(pNew)
    assert(pNew.npDebuffTints.rules[1].cover._shown == false,
        "new plate after CDM map rebuild must use alias 344 and hide missing cover")
    RemovePlate("nameplate26")
    world.auras.nameplate26 = nil
    dynamicAliases[300] = nil
    world.auras.nameplate2 = {}
    ns.CDMSpellData = nil
    NP.DebuffTints.OnSpellMapsRebuilt()

    -- Verify ADDON_RESTRICTION_STATE_CHANGED refreshes AuraIsPrivate cache across restriction transitions,
    -- stays fail-closed across same-frame SPELLS_CHANGED, AND flushes privacy even when 0 plates are live!
    local ev2 = batch[2].npDebuffTints.events
    assert(batch[2].npDebuffTints.rules[1].cover._shown == true, "setup: cover shown before privacy flip")
    world.secrets.auraPrivate[101] = true
    cacheEv:GetScript("OnEvent")(cacheEv, "ADDON_RESTRICTION_STATE_CHANGED", 0, 1)
    ev2:GetScript("OnEvent")(ev2, "ADDON_RESTRICTION_STATE_CHANGED", 0, 1)
    -- Interleaved SPELLS_CHANGED on the same frame (before OnUpdate) must stay fail-closed!
    cacheEv:GetScript("OnEvent")(cacheEv, "SPELLS_CHANGED")
    assert(batch[2].npDebuffTints.rechecking == true and batch[2].npDebuffTints.rules[1].cover._shown == false,
        "interleaved SPELLS_CHANGED during restriction transition must remain fail-closed until OnUpdate")
    cacheEv:GetScript("OnUpdate")(cacheEv)
    ev2:GetScript("OnUpdate")(ev2)
    assert(batch[2].npDebuffTints.rechecking == nil and batch[2].npDebuffTints.rules[1].cover._shown == false,
        "ADDON_RESTRICTION_STATE_CHANGED must refresh AuraIsPrivate cache")
    world.secrets.auraPrivate[101] = false
    cacheEv:GetScript("OnEvent")(cacheEv, "ADDON_RESTRICTION_STATE_CHANGED", 0, 0)
    ev2:GetScript("OnEvent")(ev2, "ADDON_RESTRICTION_STATE_CHANGED", 0, 0)
    -- Same-frame SPELLS_CHANGED even when privacy is about to lift must still fail-closed until OnUpdate!
    cacheEv:GetScript("OnEvent")(cacheEv, "SPELLS_CHANGED")
    assert(batch[2].npDebuffTints.rules[1].cover._shown == false,
        "same-frame SPELLS_CHANGED before AfterRestriction must not leak pre-transition cover")
    cacheEv:GetScript("OnUpdate")(cacheEv)
    ev2:GetScript("OnUpdate")(ev2)
    assert(batch[2].npDebuffTints.rules[1].cover._shown == true,
        "ADDON_RESTRICTION_STATE_CHANGED lift must pick up cleared AuraIsPrivate")

    -- Verify secret DoesSpellExist / AuraIsPrivate responses are NEVER cached and fail closed!
    NP.DebuffTints.InvalidateCache()
    world.secrets.spellExists[101] = SecretSentinel.MakeSecretSentinel()
    ev2:GetScript("OnEvent")(ev2, "UNIT_AURA", "nameplate2", { isFullUpdate = true })
    assert(batch[2].npDebuffTints.rules[1].cover._shown == false,
        "secret DoesSpellExist must fail closed")
    world.secrets.spellExists[101] = true
    ev2:GetScript("OnEvent")(ev2, "UNIT_AURA", "nameplate2", { isFullUpdate = true })
    assert(batch[2].npDebuffTints.rules[1].cover._shown == true,
        "secret DoesSpellExist must NOT be cached — plain true must recover immediately")

    NP.DebuffTints.InvalidateCache()
    world.secrets.auraPrivate[101] = SecretSentinel.MakeSecretSentinel()
    ev2:GetScript("OnEvent")(ev2, "UNIT_AURA", "nameplate2", { isFullUpdate = true })
    assert(batch[2].npDebuffTints.rules[1].cover._shown == false,
        "secret AuraIsPrivate must fail closed")
    world.secrets.auraPrivate[101] = false
    ev2:GetScript("OnEvent")(ev2, "UNIT_AURA", "nameplate2", { isFullUpdate = true })
    assert(batch[2].npDebuffTints.rules[1].cover._shown == true,
        "secret AuraIsPrivate must NOT be cached — plain false must recover immediately")

    -- Verify dynamic C_Secrets.ShouldSpellAuraBeSecret is NEVER cached
    world.secrets.spellSecret[101] = true
    ev2:GetScript("OnEvent")(ev2, "UNIT_AURA", "nameplate2", { isFullUpdate = true })
    assert(batch[2].npDebuffTints.rules[1].cover._shown == false,
        "dynamic ShouldSpellAuraBeSecret=true must immediately hide missing cover")
    world.secrets.spellSecret[101] = false
    ev2:GetScript("OnEvent")(ev2, "UNIT_AURA", "nameplate2", { isFullUpdate = true })
    assert(batch[2].npDebuffTints.rules[1].cover._shown == true,
        "dynamic ShouldSpellAuraBeSecret=false must immediately restore missing cover")

    -- Verify secret spellId in element.spells is rejected without throwing or caching
    local badTint = E.NewTrackedElement({ 500 }, "healthTint")
    badTint.auraType = "HARMFUL"
    badTint.spells = { SecretSentinel.MakeSecretSentinel() }
    local okBad = pcall(NP.DebuffTints.Apply, batch[2], { badTint })
    assert(okBad and #batch[2].npDebuffTints.rules == 0,
        "secret spellId in element.spells must fail closed without throwing")

    -- Verify direct T.Apply(plate, mixed) still strips debuff tints from caller-owned array
    local mixed = { tintActive, strip }
    NP.DebuffTints.Apply(batch[2], mixed)
    assert(#mixed == 1 and mixed[1] == strip,
        "direct DebuffTints.Apply must still strip debuff tints from caller-owned array")
    -- Opus R25 M46: a disabled tint is neither applied nor previewed
    local disabled = { tintActive }
    tintActive.enabled = false
    NP.DebuffTints.Apply(batch[2], disabled)
    NP.DebuffTints.Preview(batch[2], disabled)
    assert(disabled[1] == tintActive and not batch[2].npDebuffTintPreview, "a disabled tint must not be applied or previewed")
    tintActive.enabled = true
    NP.DebuffTints.Preview(batch[2], disabled)
    assert(batch[2].npDebuffTintPreview._shown, "an enabled tint must be previewed")

    for i = 2, 25 do
        RemovePlate("nameplate" .. i)
        world.auras["nameplate" .. i] = nil
    end
    world.auras.nameplate1 = nil

    -- Zero-plate ADDON_RESTRICTION_STATE_CHANGED must still flush AuraIsPrivate cache
    -- so a subsequently spawned plate samples fresh privacy!
    world.secrets.auraPrivate[101] = true
    world.secrets.auraPrivateCalls = 0
    cacheEv:GetScript("OnEvent")(cacheEv, "ADDON_RESTRICTION_STATE_CHANGED", 0, 1)
    cacheEv:GetScript("OnUpdate")(cacheEv)
    local pAfterRestrict = SpawnPlate("nameplateZeroPriv", {
        canAttack = true, reaction = 2, health = 500, maxHealth = 1000, name = "PostRestrictMob",
    })
    deferOnUpdate(deferFrame)
    assert(world.secrets.auraPrivateCalls >= 1 and pAfterRestrict.npDebuffTints.rules[1].cover._shown == false,
        "zero-plate ADDON_RESTRICTION_STATE_CHANGED must flush privacy cache before next plate spawns")
    RemovePlate("nameplateZeroPriv")
    world.secrets.auraPrivate[101] = false
    cacheEv:GetScript("OnEvent")(cacheEv, "ADDON_RESTRICTION_STATE_CHANGED", 0, 0)
    cacheEv:GetScript("OnUpdate")(cacheEv)

    -- T.Clear(plate) must remove plate from activeTintPlates so a later OnSpellMapsRebuilt does NOT re-tint it!
    local pCleared = SpawnPlate("nameplateCleared", {
        canAttack = true, reaction = 2, health = 500, maxHealth = 1000, name = "ClearedMob",
    })
    deferOnUpdate(deferFrame)
    assert(pCleared.npDebuffTints.unit == "nameplateCleared", "setup: plate must have active tint state")
    -- Temporarily unregister from NP.plates so only activeTintPlates could reach pCleared
    NP.plates["nameplateCleared"] = nil
    NP.DebuffTints.Clear(pCleared)
    assert(pCleared.npDebuffTints.unit == nil, "T.Clear must clear state.unit")
    NP.DebuffTints.OnSpellMapsRebuilt()
    assert(pCleared.npDebuffTints.unit == nil,
        "T.Clear must remove plate from activeTintPlates so OnSpellMapsRebuilt does not resurrect it")
    NP.plates["nameplateCleared"] = pCleared
    RemovePlate("nameplateCleared")

    -- Error isolation inside OnSpellMapsRebuilt: throwing cover:SetAllPoints on plate A must NOT abort plate B
    -- or wedge reapplyingCatalog permanently!
    local pErrA = SpawnPlate("nameplateErrA", {
        canAttack = true, reaction = 2, health = 500, maxHealth = 1000, name = "ErrMobA",
    })
    local pErrB = SpawnPlate("nameplateErrB", {
        canAttack = true, reaction = 2, health = 500, maxHealth = 1000, name = "ErrMobB",
    })
    deferOnUpdate(deferFrame)
    local coverA = pErrA.npDebuffTints.rules[1].cover
    local origSetAllA = coverA.SetAllPoints
    coverA.SetAllPoints = function() error("injected cover SetAllPoints failure") end
    dynamicAliases[300] = { [377] = true }
    world.auras.nameplateErrB = {
        { spellId = 100, auraInstanceID = 91, sourceUnit = "player" },
        { spellId = 377, auraInstanceID = 92, sourceUnit = "player" },
    }
    local okCatalogErr, errCatalog = pcall(NP.DebuffTints.OnSpellMapsRebuilt)
    coverA.SetAllPoints = origSetAllA
    assert(okCatalogErr, "OnSpellMapsRebuilt must isolate per-plate errors: " .. tostring(errCatalog))
    assert(pErrB.npDebuffTints.watched[377] ~= nil and pErrB.npDebuffTints.rules[1].cover._shown == false,
        "sibling plate B must still refresh when plate A throws inside ApplyTintList")
    -- Subsequent rebuild must STILL run (reapplyingCatalog NOT wedged!)
    dynamicAliases[300] = { [388] = true }
    NP.DebuffTints.OnSpellMapsRebuilt()
    assert(pErrA.npDebuffTints.watched[388] ~= nil and pErrB.npDebuffTints.watched[388] ~= nil,
        "reapplyingCatalog must reset cleanly after an injected plate failure")
    dynamicAliases[300] = nil
    world.auras.nameplateErrB = nil
    RemovePlate("nameplateErrA")
    RemovePlate("nameplateErrB")

    settingsStore.types.enemyNPC.auras.elements["*"] = {}

    -- GC retention check: replacing tint definitions across 100 appearance generations,
    -- then removing the last tint + bumping gen + refreshing (WITHOUT manual InvalidateCache!),
    -- must retain 0 discarded definitions!
    local gcWeak = setmetatable({}, { __mode = "v" })
    do
        local gcPlate = SpawnPlate("nameplateGC", {
            canAttack = true, reaction = 2, health = 500, maxHealth = 1000, name = "GCMob",
        })
        for i = 1, 100 do
            local def = E.NewTrackedElement({ 100 }, "healthTint")
            def.auraType = "HARMFUL"
            def.healthTint = { match = "any", priority = 1, missing = {} }
            gcWeak[i] = def
            settingsStore.types.enemyNPC.auras.elements["*"] = { def }
            NP.BumpAppearanceGeneration()
            NP.Auras.ApplyAppearance(gcPlate)
        end
        settingsStore.types.enemyNPC.auras.elements["*"] = {}
        NP.BumpAppearanceGeneration()
        NP.Auras.ApplyAppearance(gcPlate)
        RemovePlate("nameplateGC")
    end
    collectgarbage("collect")
    collectgarbage("collect")
    local retained = 0
    for i = 1, 100 do
        if gcWeak[i] ~= nil then retained = retained + 1 end
    end
    assert(retained == 0,
        "discarded tint definitions must GC cleanly WITHOUT manual InvalidateCache (retained=" .. retained .. "/100)")

    -- GC retention check on early exits (disabled auras, disabled context, lightweight mode):
    -- NP.BumpAppearanceGeneration() must evict discarded definitions even when auras/context are disabled or lightweight!
    for _, mode in ipairs({ "disabledAuras", "disabledContext", "lightweight" }) do
        local weakEarly = setmetatable({}, { __mode = "v" })
        do
            local pEarly = SpawnPlate("nameplateEarlyGC_" .. mode, {
                canAttack = true, reaction = 2, health = 500, maxHealth = 1000, name = "EarlyGCMob",
            })
            local def = E.NewTrackedElement({ 100 }, "healthTint")
            def.auraType = "HARMFUL"
            def.healthTint = { match = "any", priority = 1, missing = {} }
            weakEarly[1] = def
            settingsStore.types.enemyNPC.auras.elements["*"] = { def }
            NP.BumpAppearanceGeneration()
            NP.Auras.ApplyAppearance(pEarly)
            settingsStore.types.enemyNPC.auras.elements["*"] = {}
            if mode == "disabledAuras" then
                settingsStore.types.enemyNPC.auras.enabled = false
            elseif mode == "disabledContext" then
                settingsStore.types.enemyNPC.auras.enableWorld = false
            elseif mode == "lightweight" then
                pEarly.npRenderMode = "nameonly"
            end
            NP.BumpAppearanceGeneration()
            NP.Auras.ApplyAppearance(pEarly)
            settingsStore.types.enemyNPC.auras.enabled = true
            settingsStore.types.enemyNPC.auras.enableWorld = true
            pEarly.npRenderMode = "bars"
            RemovePlate("nameplateEarlyGC_" .. mode)
        end
        collectgarbage("collect")
        collectgarbage("collect")
        assert(weakEarly[1] == nil,
            "discarded definition must GC cleanly on early exit (" .. mode .. ")")
    end
end)

---------------------------------------------------------------------------
-- 5a. One spell that cannot be watched only turns off its own tint (Astra R32 #1, #4)
---------------------------------------------------------------------------
Check("plate_debuff_tints: a secret or NaN spell only takes its own tint out of the plan that 25 plates share", function()
    local PLATES = 25
    local function newTint(spells, priority, missing)
        local tint = E.NewTrackedElement({ 200 }, "healthTint")
        tint.auraType, tint.spells = "HARMFUL", spells
        tint.healthTint = { match = "any", priority = priority, missing = missing or {} }
        return tint
    end
    -- The client throws on a secret table key, which the sentinel cannot do by itself
    local function noSecretKeys(label, values)
        return setmetatable(values, { __index = function(_, key)
            assert(not issecretvalue(key), label .. ": a secret must not be a table key")
        end })
    end
    local planCache
    for idx = 1, 60 do
        local name, value = debug.getupvalue(NP.DebuffTints.InvalidateCache, idx)
        if name == "compiledPlanCache" then planCache = value end
    end
    assert(planCache, "must locate compiledPlanCache")
    -- `settings` are the saved tables themselves, which the plan may point to
    local function assertNoSecrets(label, value, settings)
        assert(not issecretvalue(value), label .. ": a secret must not be kept")
        if type(value) ~= "table" or settings[value] then return end
        settings[value] = true
        for key, inner in pairs(value) do
            assertNoSecrets(label, key, settings)
            assertNoSecrets(label, inner, settings)
        end
    end

    local secret, NAN = SecretSentinel.MakeSecretSentinel(), 0 / 0
    for name, unusable in pairs({ secret = secret, NaN = NAN, ["12.5"] = 12.5 }) do
        for at = 1, 3 do -- the first tint is also what the plan is cached by
            for _, case in ipairs({
                { "alone", { unusable }, 0 }, { "in front", { unusable, 500 }, 0 }, { "behind", { 500, unusable }, 2 },
            }) do
                local label = ("%s %s, tint %d"):format(name, case[1], at)
                local active, absent = newTint({ 200, 300 }, 5), newTint({ 400, 401 }, 3, { [400] = true, [401] = true })
                local off = newTint(case[2], NAN)
                off.onlyMineSpells = noSecretKeys(label, { [500] = false })
                off.sourceSpells = noSecretKeys(label, { [500] = 501 })
                noSecretKeys(label, off.healthTint.missing)
                local tints = { active, absent }
                table.insert(tints, at, off)
                local settings = {}
                for _, tint in ipairs(tints) do
                    settings[tint], settings[tint.spells], settings[tint.onlyMineSpells] = true, true, true
                    settings[tint.healthTint], settings[tint.healthTint.missing] = true, true
                end

                NP.DebuffTints.InvalidateCache()
                candidateCalls = 0
                local plates = {}
                for i = 1, PLATES do
                    local token = "nameplateR33_" .. i
                    world.auras[token] = {}
                    plates[i] = plates[i] or SpawnPlate(token, { canAttack = true, reaction = 2, health = 500, maxHealth = 1000, name = "R33" })
                    local ok, err = pcall(NP.DebuffTints.ApplySplit, plates[i], tints)
                    assert(ok, label .. ": applying must not throw: " .. tostring(err))
                    local rules = plates[i].npDebuffTints.rules
                    assert(#rules == 2 and rules[1].element == active and rules[2].element == absent,
                        label .. ": plate " .. i .. " must have both of the other tints (got " .. #rules .. ")")
                    local ids = rules[1].active[1].candidates.includeSpellIDs
                    assert(#rules[1].active == 1 and ids[200] and ids[300] and rules[1].container._shown,
                        label .. ": plate " .. i .. " must watch 200 and 300")
                    assert(#rules[2].missing == 2 and rules[2].cover._shown, label .. ": plate " .. i .. " must show that 400 is missing")
                    assert(rules[1].compiled == plates[1].npDebuffTints.rules[1].compiled, label .. ": plates must share the plan")
                end
                -- Two spells in each of the others, and 500 with its origin if it is in front of the unusable one
                assert(candidateCalls == 4 + case[3], ("%s: %d plates must look up %d spells once (got %d)")
                    :format(label, PLATES, 4 + case[3], candidateCalls))
                assert(planCache[tints[1]], label .. ": the plan must be cached")
                assertNoSecrets(label, planCache[tints[1]], settings)

                -- It is part of the plan once it can be watched, and out of it again once it cannot
                local spells = off.spells
                for i, id in ipairs(spells) do
                    if id ~= 500 then spells[i] = 600 end
                end
                NP.DebuffTints.ApplySplit(plates[1], tints)
                assert(#plates[1].npDebuffTints.rules == 3, label .. ": a tint must come back with a spell that can be watched")
                off.spells[1] = unusable
                NP.DebuffTints.ApplySplit(plates[1], tints)
                assert(#plates[1].npDebuffTints.rules == 2, label .. ": a tint must go off with a spell that cannot be watched")
                for i = 1, PLATES do
                    RemovePlate("nameplateR33_" .. i)
                    world.auras["nameplateR33_" .. i] = nil
                end
            end
        end
    end
    NP.DebuffTints.InvalidateCache()
end)

---------------------------------------------------------------------------
-- 5b. Real QUI_CDM/cdm/cdm_spelldata.lua integration (empty catalog no-recursion + alias preservation)
---------------------------------------------------------------------------
Check("real cdm_spelldata.lua: empty catalog terminates without recursion & successive aliases preserve el.spells", function()
    local savedCDMSpellData = ns.CDMSpellData
    local savedCDMCatalog = ns.CDMCatalog
    local savedCDMShared = ns.CDMShared
    local savedCDMSources = ns.CDMSources
    local savedCandidates = E.TrackedSpellCandidates
    local savedInCombat = InCombatLockdown
    local savedCreateFrame = CreateFrame

    local catalogAlias = nil
    local catalogAlias400 = nil
    local catalogEmpty = true
    local cdmEventFrame = nil
    local combatFlag = false
    InCombatLockdown = function() return combatFlag end
    CreateFrame = function(kind, name, parent)
        local f = savedCreateFrame(kind, name, parent)
        cdmEventFrame = f
        return f
    end

    ns.CDMShared = { IsRuntimeEnabled = function() return true end }
    ns.CDMSources = {}
    ns.CDMCatalog = {
        RebuildBlizzardCatalogMaps = function(spellToCD, _, _, abilityToAura, auraIDsForSpell)
            if catalogEmpty then return end
            spellToCD[300] = 9001
            if catalogAlias then
                abilityToAura[300] = catalogAlias
                auraIDsForSpell[300] = { catalogAlias }
            else
                abilityToAura[300] = 300
                auraIDsForSpell[300] = { 300 }
            end
            if catalogAlias400 then
                spellToCD[400] = 9002
                abilityToAura[400] = catalogAlias400
                auraIDsForSpell[400] = { catalogAlias400 }
            end
        end,
    }
    ns.CDMSpellData = nil
    assert(loadfile("QUI_CDM/cdm/cdm_spelldata.lua"))("QUI_CDM", ns)
    assert(ns.CDMSpellData and ns.CDMSpellData.GetAuraIDsForSpell, "real cdm_spelldata.lua must load")
    ns.CDMSpellData:Initialize()
    ns._cdmColdLoadActive = false
    CreateFrame = savedCreateFrame
    assert(cdmEventFrame and cdmEventFrame:GetScript("OnEvent"), "CDMSpellData runtime event frame must initialize")

    -- Use REAL core/aura_elements.lua TrackedSpellCandidates (no test-harness override!)
    E.TrackedSpellCandidates = realCandidates

    -- 5b-1: Empty CDM catalog + debuff tint AND ordinary tracked icon -> 0 recursion, finite termination!
    local tint300 = E.NewTrackedElement({ 300 }, "healthTint")
    tint300.auraType = "HARMFUL"
    tint300.onlyMine = true
    tint300.healthTint = { match = "all", priority = 4, missing = { [300] = true } }
    local icon300 = E.NewTrackedElement({ 300 }, "icon")
    icon300.auraType = "HARMFUL"
    settingsStore.types.enemyNPC.auras.elements["*"] = { tint300, icon300 }
    NP.BumpAppearanceGeneration()

    local rebuildNotifies = 0
    local origOnRebuilt = NP.DebuffTints.OnSpellMapsRebuilt
    NP.DebuffTints.OnSpellMapsRebuilt = function(...)
        rebuildNotifies = rebuildNotifies + 1
        return origOnRebuilt(...)
    end

    local pEmpty = SpawnPlate("nameplateCDMEmpty", {
        canAttack = true, reaction = 2, health = 500, maxHealth = 1000, name = "EmptyCDMMob",
    })
    assert(rebuildNotifies == 0 and ns.CDMSpellData.mapGen == 0,
        "empty->empty CDM catalog rebuild must not bump mapGen or recurse (notifies=" .. rebuildNotifies .. ")")
    assert(pEmpty.npDebuffTints.rules[1].cover._shown == true,
        "missing cover must still activate normally when CDM catalog is empty")
    assert(tint300.spells[1] == 300 and icon300.spells[1] == 300,
        "empty catalog must preserve configured spell ID 300")

    -- 5b-2: Successive alias transitions 300 -> 344 -> 355 -> 300 via real CDM events (combat deferred!)
    -- NO manual NP.DebuffTints.OnSpellMapsRebuilt() calls anywhere!
    local cdmOnEvent = cdmEventFrame:GetScript("OnEvent")
    local evEmpty = pEmpty.npDebuffTints.events

    -- Transition 1: catalog populates 300 -> alias 344 via combat-deferred override + PLAYER_REGEN_ENABLED
    catalogEmpty = false
    catalogAlias = 344
    combatFlag = true
    cdmOnEvent(cdmEventFrame, "COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED")
    combatFlag = false
    cdmOnEvent(cdmEventFrame, "PLAYER_REGEN_ENABLED")
    assert(rebuildNotifies == 1 and ns.CDMSpellData.mapGen == 1,
        "real CDM rebuild must notify DebuffTints automatically (notifies=" .. rebuildNotifies .. ")")
    assert(tint300.spells[1] == 300,
        "alias 300->344 must NEVER overwrite saved tint300.spells[1] (got " .. tostring(tint300.spells[1]) .. ")")
    world.auras.nameplateCDMEmpty = { { spellId = 344, auraInstanceID = 71, sourceUnit = "player" } }
    evEmpty:GetScript("OnEvent")(evEmpty, "UNIT_AURA", "nameplateCDMEmpty", { isFullUpdate = true })
    assert(pEmpty.npDebuffTints.rules[1].cover._shown == false,
        "aura 344 must satisfy missing rule after real CDM override")

    -- Insert UI_SCALE_CHANGED / appearance refresh BETWEEN alias 344 and 355:
    -- EnsureSeeded may rewrite tint300.spells[1] -> 344, yet original spell 300 MUST still resolve 355!
    NP.BumpAppearanceGeneration()
    NP.Auras.ApplyAppearance(pEmpty)

    -- Transition 2: alias switches 344 -> 355
    catalogAlias = 355
    cdmOnEvent(cdmEventFrame, "COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED")
    assert(rebuildNotifies == 2 and ns.CDMSpellData.mapGen == 2,
        "second real CDM override must bump mapGen and notify DebuffTints")
    world.auras.nameplateCDMEmpty = { { spellId = 355, auraInstanceID = 72, sourceUnit = "player" } }
    evEmpty:GetScript("OnEvent")(evEmpty, "UNIT_AURA", "nameplateCDMEmpty", { isFullUpdate = true })
    assert(pEmpty.npDebuffTints.rules[1].cover._shown == false,
        "aura 355 must satisfy missing rule even after UI_SCALE_CHANGED between aliases 344 and 355")

    -- Transition 3: alias reverts 355 -> 300
    catalogAlias = nil
    cdmOnEvent(cdmEventFrame, "COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED")
    assert(rebuildNotifies == 3,
        "reverting alias back to 300 must notify DebuffTints")
    world.auras.nameplateCDMEmpty = { { spellId = 300, auraInstanceID = 73, sourceUnit = "player" } }
    evEmpty:GetScript("OnEvent")(evEmpty, "UNIT_AURA", "nameplateCDMEmpty", { isFullUpdate = true })
    assert(pEmpty.npDebuffTints.rules[1].cover._shown == false,
        "aura 300 must satisfy missing rule after reverting from 355 -> 300")

    -- 5b-3: Starting with an ALREADY-POPULATED catalog (300 -> 344) before first plate spawn,
    -- then switching alias 344 -> 355 must STILL satisfy the missing rule for aura 355!
    catalogEmpty = false
    catalogAlias = 344
    cdmOnEvent(cdmEventFrame, "COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED")
    local tintPrePop = {
        id = "prePop300", mode = "tracked", displayType = "healthTint",
        auraType = "HARMFUL", enabled = true, onlyMine = true,
        spells = { 300 },
        healthTint = { match = "all", priority = 4, missing = { [300] = true } },
    }
    settingsStore.types.enemyNPC.auras.elements["*"] = { tintPrePop }
    NP.BumpAppearanceGeneration()
    local pPrePop = SpawnPlate("nameplateCDMPrePop", {
        canAttack = true, reaction = 2, health = 500, maxHealth = 1000, name = "PrePopMob",
    })
    world.auras.nameplateCDMPrePop = { { spellId = 344, auraInstanceID = 81, sourceUnit = "player" } }
    pPrePop.npDebuffTints.events:GetScript("OnEvent")(
        pPrePop.npDebuffTints.events, "UNIT_AURA", "nameplateCDMPrePop", { isFullUpdate = true })
    assert(pPrePop.npDebuffTints.rules[1].cover._shown == false,
        "pre-populated catalog alias 344 must satisfy missing rule on initial spawn")
    catalogAlias = 355
    cdmOnEvent(cdmEventFrame, "COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED")
    world.auras.nameplateCDMPrePop = { { spellId = 355, auraInstanceID = 82, sourceUnit = "player" } }
    pPrePop.npDebuffTints.events:GetScript("OnEvent")(
        pPrePop.npDebuffTints.events, "UNIT_AURA", "nameplateCDMPrePop", { isFullUpdate = true })
    assert(pPrePop.npDebuffTints.rules[1].cover._shown == false,
        "pre-populated catalog switching 344 -> 355 must STILL watch alias 355 (cover hidden)")

    -- 5b-4: First-spawn lazy CDM initialization re-entering ResolveElementsEntry MUST NOT crash
    --       and MUST preserve alias origins for ALL spells (2-spell {300, 400} -> {344, 444} -> 455)!
    ns.CDMSpellData:DisableRuntime()
    catalogEmpty = true
    catalogAlias = 344
    catalogAlias400 = 444
    CreateFrame = function(kind, name, parent)
        local f = savedCreateFrame(kind, name, parent)
        cdmEventFrame = f
        return f
    end
    ns.CDMSpellData = nil
    assert(loadfile("QUI_CDM/cdm/cdm_spelldata.lua"))("QUI_CDM", ns)
    ns.CDMSpellData:Initialize()
    ns._cdmColdLoadActive = false
    CreateFrame = savedCreateFrame
    cdmOnEvent = cdmEventFrame:GetScript("OnEvent")

    catalogEmpty = false
    local reentTint = {
        id = "reent_tint", enabled = true, mode = "tracked", auraType = "HARMFUL",
        displayType = "healthTint", onlyMine = true, spells = { 300, 400 },
        healthTint = { match = "all", priority = 4, missing = { [300] = true, [400] = true } },
    }
    local reentIcon = {
        id = "reent_icon", enabled = true, mode = "tracked", auraType = "HARMFUL",
        displayType = "icon", spells = { 300 },
    }
    settingsStore.types.enemyNPC.auras.elements["*"] = { reentTint, reentIcon }
    NP.BumpAppearanceGeneration()
    local reentNotifyCount = 0
    local prevRebuilt = NP.DebuffTints.OnSpellMapsRebuilt
    NP.DebuffTints.OnSpellMapsRebuilt = function(...)
        reentNotifyCount = reentNotifyCount + 1
        return prevRebuilt(...)
    end
    local okReent, errReent = pcall(SpawnPlate, "nameplateCDMReent", {
        canAttack = true, reaction = 2, health = 500, maxHealth = 1000, name = "ReentMob",
    })
    NP.DebuffTints.OnSpellMapsRebuilt = prevRebuilt
    assert(okReent, "re-entrant lazy CDM init during first spawn must not crash: " .. tostring(errReent))
    assert(reentNotifyCount >= 1,
        "lazy CDM rebuild during EnsureSeeded must actually fire OnSpellMapsRebuilt (got " .. reentNotifyCount .. ")")
    assert(reentTint.spells[1] == 344 and reentTint.spells[2] == 444
        and reentTint.sourceSpells and reentTint.sourceSpells[344] == 300 and reentTint.sourceSpells[444] == 400,
        "re-entrant normalization must preserve BOTH sourceSpells[344]=300 and sourceSpells[444]=400")
    -- Switch 400's alias 444 -> 455: plate carrying 455 (and 344) must satisfy BOTH missing conditions (cover hidden)!
    catalogAlias400 = 455
    cdmOnEvent(cdmEventFrame, "COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED")
    local pReent = assert(NP.plates["nameplateCDMReent"], "NP.plates must hold active spawned plate")
    assert(pReent.npDebuffTints ~= nil, "spawned reent plate must have debuff tint state")
    -- With match="all", empty auras shows cover (both missing), then aura 455 ALONE satisfies 400->444->455 and hides cover!
    world.auras.nameplateCDMReent = {}
    pReent.npDebuffTints.events:GetScript("OnEvent")(
        pReent.npDebuffTints.events, "UNIT_AURA", "nameplateCDMReent", { isFullUpdate = true })
    assert(pReent.npDebuffTints.rules[1].cover._shown == true,
        "precondition: with both 300 and 400 absent, match='all' missing cover is shown")
    world.auras.nameplateCDMReent = {
        { spellId = 455, auraInstanceID = 87, sourceUnit = "player" },
    }
    pReent.npDebuffTints.events:GetScript("OnEvent")(
        pReent.npDebuffTints.events, "UNIT_AURA", "nameplateCDMReent", { isFullUpdate = true })
    assert(pReent.npDebuffTints.rules[1].cover._shown == false,
        "aura 455 alone must satisfy 400->444->455 under match='all' and hide missing cover")
    -- Also verify saved origin 344->300 re-entering 344->355 preserves 355->300 (never overwrites with 355->344!)
    -- and later catalog switch 300->377 watches 377 cleanly!
    local savedOrigReent = {
        id = "reent_orig_preserve", enabled = true, mode = "tracked", auraType = "HARMFUL",
        displayType = "healthTint", spells = { 344 }, sourceSpells = { [344] = 300 },
        healthTint = { match = "any", priority = 1, missing = { [344] = true } },
    }
    catalogAlias = 355
    cdmOnEvent(cdmEventFrame, "COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED")
    local origResolve = E.ResolveTrackedSpellID
    local didNestedOrig = false
    E.ResolveTrackedSpellID = function(sid)
        if sid == 344 then
            if not didNestedOrig then
                didNestedOrig = true
                E.NormalizeElement(savedOrigReent)
            end
            return 355
        end
        return origResolve(sid)
    end
    E.NormalizeElement(savedOrigReent)
    E.ResolveTrackedSpellID = origResolve
    assert(savedOrigReent.spells[1] == 355 and savedOrigReent.sourceSpells and savedOrigReent.sourceSpells[355] == 300,
        "re-entrant normalization must preserve saved origin 355->300 (got "
            .. tostring(savedOrigReent.sourceSpells and savedOrigReent.sourceSpells[355]) .. ")")
    -- R8 (Opus R7 + Astra R7): re-entry during index 2 (500) changes index 1 (344->355);
    -- building activeSpells AFTER loop must preserve sourceSpells[355] == 300!
    local idx2Reent = {
        id = "reent_idx2_preserve", enabled = true, mode = "tracked", auraType = "HARMFUL",
        displayType = "healthTint", spells = { 344, 500 }, sourceSpells = { [344] = 300 },
        healthTint = { match = "any", priority = 1, missing = { [344] = true } },
    }
    local didIdx2Nested = false
    local idx2Map344To355 = false
    E.ResolveTrackedSpellID = function(sid)
        if sid == 500 and not didIdx2Nested then
            didIdx2Nested = true
            idx2Map344To355 = true
            E.NormalizeElement(idx2Reent)
            return 500
        end
        if sid == 344 or sid == 300 then
            return idx2Map344To355 and 355 or 344
        end
        return origResolve(sid)
    end
    E.NormalizeElement(idx2Reent)
    E.ResolveTrackedSpellID = origResolve
    assert(idx2Reent.spells[1] == 355 and idx2Reent.sourceSpells and idx2Reent.sourceSpells[355] == 300,
        "index-2 re-entry remapping index 1 must NOT prune sourceSpells[355]=300 (got "
            .. tostring(idx2Reent.sourceSpells and idx2Reent.sourceSpells[355]) .. ")")
    catalogAlias = 377
    cdmOnEvent(cdmEventFrame, "COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED")
    settingsStore.types.enemyNPC.auras.elements["*"] = { savedOrigReent }
    NP.BumpAppearanceGeneration()
    NP.Auras.ApplyAppearance(pReent)
    world.auras.nameplateCDMReent = {
        { spellId = 377, auraInstanceID = 88, sourceUnit = "player" },
    }
    pReent.npDebuffTints.events:GetScript("OnEvent")(
        pReent.npDebuffTints.events, "UNIT_AURA", "nameplateCDMReent", { isFullUpdate = true })
    assert(pReent.npDebuffTints.rules[1].cover._shown == false,
        "preserved origin 355->300 must match subsequent alias 377 (no false missing tint)")
    catalogAlias = 344
    cdmOnEvent(cdmEventFrame, "COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED")
    RemovePlate("nameplateCDMReent")
    world.auras.nameplateCDMReent = nil
    catalogAlias400 = nil

    -- 5b-5: Profile save & reapply preserves alias source mapping when alias later changes to 355!
    local function deepCopy(v)
        if type(v) ~= "table" then return v end
        local t = {}
        for k, val in pairs(v) do t[k] = deepCopy(val) end
        return t
    end
    local savedProfileTint = deepCopy(reentTint)
    savedProfileTint.spells = { 344 }
    savedProfileTint.sourceSpells = { [344] = 300 }
    savedProfileTint.healthTint.missing = { [344] = true }
    assert(savedProfileTint.spells[1] == 344 and savedProfileTint.sourceSpells[344] == 300)
    catalogAlias = 355
    cdmOnEvent(cdmEventFrame, "COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED")
    settingsStore.types.enemyNPC.auras.elements["*"] = { savedProfileTint }
    NP.BumpAppearanceGeneration()
    local pSaved = SpawnPlate("nameplateCDMSaved", {
        canAttack = true, reaction = 2, health = 500, maxHealth = 1000, name = "SavedProfMob",
    })
    world.auras.nameplateCDMSaved = { { spellId = 355, auraInstanceID = 83, sourceUnit = "player" } }
    pSaved.npDebuffTints.events:GetScript("OnEvent")(
        pSaved.npDebuffTints.events, "UNIT_AURA", "nameplateCDMSaved", { isFullUpdate = true })
    assert(pSaved.npDebuffTints.rules[1].cover._shown == false,
        "reapplied saved profile must preserve alias origin and watch new alias 355")

    -- 5b-6: Removing normalized 344, refreshing, then explicitly adding 344 must NOT inherit stale 300/355 mapping!
    savedProfileTint.spells = {}
    NP.BumpAppearanceGeneration()
    NP.Auras.ApplyAppearance(pSaved)
    assert(savedProfileTint.sourceSpells == nil,
        "removing normalized spell and refreshing must prune stale sourceSpells")
    savedProfileTint.spells = { 344 }
    savedProfileTint.healthTint.missing = { [344] = true }
    NP.BumpAppearanceGeneration()
    NP.Auras.ApplyAppearance(pSaved)
    assert(NP.Auras.GetOriginalSpellID(savedProfileTint, 344) == nil,
        "re-adding 344 explicitly after removal must NOT restore stale 300 mapping")
    world.auras.nameplateCDMSaved = { { spellId = 355, auraInstanceID = 84, sourceUnit = "player" } }
    pSaved.npDebuffTints.events:GetScript("OnEvent")(
        pSaved.npDebuffTints.events, "UNIT_AURA", "nameplateCDMSaved", { isFullUpdate = true })
    assert(pSaved.npDebuffTints.rules[1].cover._shown == true,
        "explicitly added 344 must NOT be satisfied by 355 (cover stays shown)")
    world.auras.nameplateCDMSaved = { { spellId = 344, auraInstanceID = 85, sourceUnit = "player" } }
    pSaved.npDebuffTints.events:GetScript("OnEvent")(
        pSaved.npDebuffTints.events, "UNIT_AURA", "nameplateCDMSaved", { isFullUpdate = true })
    assert(pSaved.npDebuffTints.rules[1].cover._shown == false,
        "explicitly added 344 must be satisfied by 344")
    RemovePlate("nameplateCDMSaved")
    world.auras.nameplateCDMSaved = nil

    -- 5b-7: Chained rewrite (300 -> 344 -> 355) preserves original 300, prunes 344,
    --       AND matches normalized spell 355 (as well as 300 & 344) for BOTH active and missing tints!
    local savedResolve = E.ResolveTrackedSpellID
    local chainedMissing = {
        id = "chained_el", enabled = true, mode = "tracked", auraType = "HARMFUL",
        displayType = "healthTint", onlyMine = true, spells = { 300 },
        healthTint = { match = "any", priority = 4, missing = { [300] = true } },
    }
    local chainedActive = {
        id = "chained_act", enabled = true, mode = "tracked", auraType = "HARMFUL",
        displayType = "healthTint", onlyMine = true, spells = { 300 },
        healthTint = { match = "any", priority = 2, missing = {} },
    }
    E.ResolveTrackedSpellID = function(id) return id == 300 and 344 or id end
    E.NormalizeElement(chainedMissing)
    E.NormalizeElement(chainedActive)
    E.ResolveTrackedSpellID = function(id) return id == 344 and 355 or id end
    E.NormalizeElement(chainedMissing)
    E.NormalizeElement(chainedActive)
    E.ResolveTrackedSpellID = savedResolve
    assert(chainedMissing.spells[1] == 355 and chainedMissing.sourceSpells
        and chainedMissing.sourceSpells[355] == 300 and chainedMissing.sourceSpells[344] == nil,
        "chained rewrite 300->344->355 must map 355->300 and prune 344")
    -- Catalog maps 300 -> 344 (NOT 355): compiled rule MUST STILL include normalized spell 355!
    catalogAlias = 344
    cdmOnEvent(cdmEventFrame, "COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED")
    settingsStore.types.enemyNPC.auras.elements["*"] = { chainedMissing, chainedActive }
    NP.BumpAppearanceGeneration()
    local pChain = SpawnPlate("nameplateCDMChain", {
        canAttack = true, reaction = 2, health = 500, maxHealth = 1000, name = "ChainedMob",
    })
    world.auras.nameplateCDMChain = { { spellId = 355, auraInstanceID = 88, sourceUnit = "player" } }
    pChain.npDebuffTints.events:GetScript("OnEvent")(
        pChain.npDebuffTints.events, "UNIT_AURA", "nameplateCDMChain", { isFullUpdate = true })
    assert(pChain.npDebuffTints.rules[1].cover._shown == false
        and pChain.npDebuffTints.rules[2].activeEnabled == true
        and pChain.npDebuffTints.rules[2].active[1].candidates.includeSpellIDs[355] == true
        and pChain.npDebuffTints.rules[2].active[1].candidates.includeSpellIDs[300] == true
        and pChain.npDebuffTints.rules[2].active[1].candidates.includeSpellIDs[344] == true,
        "chained 300->344->355 must match aura 355 (plus 300 & 344) for BOTH missing and active rules")
    RemovePlate("nameplateCDMChain")
    world.auras.nameplateCDMChain = nil

    -- 5b-8: Secret spell ID inside element.spells + secret mapped origin in element.sourceSpells MUST NOT throw!
    local secretEl = {
        id = "secret_el", enabled = true, mode = "tracked", auraType = "HARMFUL",
        displayType = "healthTint", spells = { SecretSentinel.MakeSecretSentinel() },
        healthTint = { match = "any", priority = 1, missing = {} },
    }
    local secretOriginEl = {
        id = "secret_orig_el", enabled = true, mode = "tracked", auraType = "HARMFUL",
        displayType = "healthTint", spells = { 344 },
        sourceSpells = { [344] = SecretSentinel.MakeSecretSentinel("badOrigin") },
        healthTint = { match = "any", priority = 1, missing = {} },
    }
    assert(NP.Auras.GetOriginalSpellID(secretOriginEl, 344) == nil,
        "GetOriginalSpellID must reject secret mapped origin without throwing")
    settingsStore.types.enemyNPC.auras.elements["*"] = { secretEl, secretOriginEl }
    NP.BumpAppearanceGeneration()
    local okSecApply, errSecApply = pcall(SpawnPlate, "nameplateCDMSecret", {
        canAttack = true, reaction = 2, health = 500, maxHealth = 1000, name = "SecretSpellMob",
    })
    assert(okSecApply, "secret spell ID / secret origin through NP.Auras.ApplyAppearance must not throw: " .. tostring(errSecApply))
    RemovePlate("nameplateCDMSecret")

    -- 5b-9: Constructor origin tracking (E.NewTrackedElement) + world-context filter (enableWorld=false)
    --       + applyingDepth deferral/post-apply catalog rerun + T.Apply error cleanup!
    catalogAlias = 344
    cdmOnEvent(cdmEventFrame, "COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED")
    local ctorEl = E.NewTrackedElement({ 300 }, "healthTint")
    assert(ctorEl.spells[1] == 344 and ctorEl.sourceSpells and ctorEl.sourceSpells[344] == 300,
        "E.NewTrackedElement must record sourceSpells[344]=300 on construction")

    local worldOnlyOff = E.NewTrackedElement({ 101 }, "healthTint")
    worldOnlyOff.auraType = "HARMFUL"
    worldOnlyOff.healthTint = { match = "any", priority = 1, missing = {} }
    settingsStore.types.enemyNPC.auras.enableWorld = false
    settingsStore.types.enemyNPC.auras.elements["*"] = { worldOnlyOff }
    NP.BumpAppearanceGeneration()
    local pWorld = SpawnPlate("nameplateCDMWorld", {
        canAttack = true, reaction = 2, health = 500, maxHealth = 1000, name = "WorldMob",
    })
    assert(not (pWorld.npDebuffTints and pWorld.npDebuffTints.rules and #pWorld.npDebuffTints.rules > 0),
        "auras.enableWorld=false must filter out nameplate tints in open-world context")
    RemovePlate("nameplateCDMWorld")
    settingsStore.types.enemyNPC.auras.enableWorld = true

    -- T.Apply error cleanup must wipe scratchTints on throw so references don't leak!
    local boomEl = E.NewTrackedElement({ 300 }, "healthTint")
    boomEl.auraType = "HARMFUL"
    boomEl.healthTint = { match = "any", priority = 1, missing = {} }
    local savedStyleTint = NP.Auras.StyleTint
    local boomPlate = SpawnPlate("nameplateCDMBoom", {
        canAttack = true, reaction = 2, health = 500, maxHealth = 1000, name = "BoomMob",
    })
    -- Verify applyingDepth deferral: firing OnSpellMapsRebuilt during StyleTint defers AND refreshes
    -- the TRIGGERING plate's stale candidates (355 watched on boomPlate itself!) once applyingDepth unwinds!
    local deferredEvents = {}
    local deferredTriggerDone = false
    local origApplyPass = ns.AuraSurface.ApplyElementPass
    boomEl.spells = { 344 }
    boomEl.sourceSpells = { [344] = 300 }
    boomEl.healthTint.missing = { [344] = true }
    catalogAlias = 344
    cdmOnEvent(cdmEventFrame, "COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED")
    NP.Auras.StyleTint = function(...)
        if not deferredTriggerDone then
            deferredTriggerDone = true
            deferredEvents[#deferredEvents + 1] = "first-style-begin"
            catalogAlias = 355
            cdmOnEvent(cdmEventFrame, "COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED")
            deferredEvents[#deferredEvents + 1] = "first-style-end"
        else
            deferredEvents[#deferredEvents + 1] = "deferred-style"
        end
        return savedStyleTint(...)
    end
    settingsStore.types.enemyNPC.auras.elements["*"] = { boomEl }
    NP.BumpAppearanceGeneration()
    NP.Auras.ApplyAppearance(boomPlate)
    assert(deferredEvents[1] == "first-style-begin"
        and deferredEvents[2] == "first-style-end"
        and deferredEvents[3] == "deferred-style",
        "catalog rebuild during StyleTint must defer until outer apply completes: "
            .. table.concat(deferredEvents, ","))
    assert(boomPlate.npDebuffTints and boomPlate.npDebuffTints.watched[355] ~= nil,
        "deferred catalog refresh must also refresh the TRIGGERING plate's watched candidates (355)")

    -- Compiled-plan validation must detect in-place sourceSpells removal without manual invalidation!
    NP.Auras.StyleTint = savedStyleTint
    local stalePlanEl = {
        id = "orig_inval", enabled = true, mode = "tracked", auraType = "HARMFUL",
        displayType = "healthTint", spells = { 344 }, sourceSpells = { [344] = 300 },
        healthTint = { match = "any", priority = 1, missing = { [344] = true } },
    }
    catalogAlias = 355
    cdmOnEvent(cdmEventFrame, "COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED")
    NP.DebuffTints.Apply(boomPlate, { stalePlanEl })
    assert(boomPlate.npDebuffTints.watched[355] ~= nil, "precondition: origin 300 adds candidate 355")
    stalePlanEl.sourceSpells[344] = nil
    NP.DebuffTints.Apply(boomPlate, { stalePlanEl })
    assert(boomPlate.npDebuffTints.watched[355] == nil,
        "removing sourceSpells entry in place must invalidate compiled plan and drop obsolete candidate 355")

    -- Nested public T.Apply during candidate resolution with TWO nested rules must NOT corrupt outer scratch storage!
    local nestedPlate = SpawnPlate("nameplateNestedApply", {
        canAttack = true, reaction = 2, health = 500, maxHealth = 1000, name = "NestedMob",
    })
    local nestedElA = {
        id = "nest_a", enabled = true, mode = "tracked", auraType = "HARMFUL",
        displayType = "healthTint", spells = { 601 }, healthTint = { match = "any", priority = 1, missing = { [601] = true } },
    }
    local nestedElB = {
        id = "nest_b", enabled = true, mode = "tracked", auraType = "HARMFUL",
        displayType = "healthTint", spells = { 602 }, healthTint = { match = "any", priority = 2, missing = { [602] = true } },
    }
    local nestedElC = {
        id = "nest_c", enabled = true, mode = "tracked", auraType = "HARMFUL",
        displayType = "healthTint", spells = { 603 }, healthTint = { match = "any", priority = 3, missing = { [603] = true } },
    }
    local nestedTriggered = false
    local origCand = E.TrackedSpellCandidates
    E.TrackedSpellCandidates = function(sid)
        if not nestedTriggered and sid == 601 then
            nestedTriggered = true
            NP.DebuffTints.Apply(nestedPlate, { nestedElB, nestedElC })
        end
        return origCand(sid)
    end
    local okNest, errNest = pcall(NP.DebuffTints.Apply, boomPlate, { nestedElA, nestedElB })
    E.TrackedSpellCandidates = origCand
    assert(okNest and nestedTriggered and boomPlate.npDebuffTints.watched[601] ~= nil and boomPlate.npDebuffTints.watched[602] ~= nil
        and nestedPlate.npDebuffTints.watched[602] ~= nil and nestedPlate.npDebuffTints.watched[603] ~= nil,
        "nested 2-rule T.Apply during candidate resolution must isolate scratch storage for both outer and inner plates: " .. tostring(errNest))
    RemovePlate("nameplateNestedApply")

    -- R8 (Astra R7 #1): lazy CDM rebuild + exception inside ApplyTintList MUST still flush reapplyCatalogDirty
    -- so sibling plates update to the new alias instead of staying permanently stale!
    local siblingPlate = SpawnPlate("nameplateCatalogSib", {
        canAttack = true, reaction = 2, health = 500, maxHealth = 1000, name = "SiblingMob",
    })
    local sibEl = {
        id = "sib_cat", enabled = true, mode = "tracked", auraType = "HARMFUL",
        displayType = "healthTint", spells = { 344 }, sourceSpells = { [344] = 300 },
        healthTint = { match = "any", priority = 1, missing = { [344] = true } },
    }
    catalogAlias = 344
    cdmOnEvent(cdmEventFrame, "COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED")
    settingsStore.types.enemyNPC.auras.elements["*"] = { sibEl }
    NP.BumpAppearanceGeneration()
    NP.Auras.ApplyAppearance(siblingPlate)
    NP.Auras.ApplyAppearance(boomPlate)
    assert(siblingPlate.npDebuffTints.watched[344] ~= nil and siblingPlate.npDebuffTints.watched[388] == nil,
        "precondition: sibling plate watches 344 before lazy rebuild + throw")
    -- Trigger lazy catalog rebuild -> 388 AND inject a SetAllPoints error on boomPlate during T.Apply!
    catalogAlias = 388
    local boomSibCover = boomPlate.npDebuffTints.rules[1].cover
    local origBoomSibSetAll = boomSibCover.SetAllPoints
    boomSibCover.SetAllPoints = function()
        cdmOnEvent(cdmEventFrame, "COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED")
        error("mid-apply rebuild boom")
    end
    local okSibBoom = pcall(NP.DebuffTints.Apply, boomPlate, { sibEl })
    boomSibCover.SetAllPoints = origBoomSibSetAll
    assert(not okSibBoom, "injected mid-apply error must still propagate")
    assert(siblingPlate.npDebuffTints.watched[388] ~= nil,
        "deferred reapplyCatalogDirty MUST flush even on exception so sibling plate watches 388")
    world.auras.nameplateCatalogSib = {
        { spellId = 388, auraInstanceID = 92, sourceUnit = "player" },
    }
    siblingPlate.npDebuffTints.events:GetScript("OnEvent")(
        siblingPlate.npDebuffTints.events, "UNIT_AURA", "nameplateCatalogSib", { isFullUpdate = true })
    assert(siblingPlate.npDebuffTints.rules[1].cover._shown == false,
        "sibling plate updated after exception must clear missing tint when aura 388 is present")
    RemovePlate("nameplateCatalogSib")
    catalogAlias = 344
    cdmOnEvent(cdmEventFrame, "COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED")

    -- T.Apply error cleanup must wipe scratchTintsStack[1] on throw so references never leak!
    local boomSpell = boomEl.spells[1]
    boomEl.healthTint.missing = { [boomSpell] = true }
    NP.DebuffTints.InvalidateCache()
    NP.DebuffTints.Apply(boomPlate, { boomEl })
    local boomCover = boomPlate.npDebuffTints.rules[1].cover
    local origBoomSetAll = boomCover.SetAllPoints
    boomCover.SetAllPoints = function() error("apply boom") end
    local okBoom = pcall(NP.DebuffTints.Apply, boomPlate, { boomEl })
    boomCover.SetAllPoints = origBoomSetAll
    ns.AuraSurface.ApplyElementPass = origApplyPass
    assert(not okBoom, "T.Apply error must propagate after cleaning scratchTints")
    local scratchStackUV
    for idx = 1, 60 do
        local uname, uval = debug.getupvalue(NP.DebuffTints.Apply, idx)
        if not uname then break end
        if uname == "scratchTintsStack" then scratchStackUV = uval; break end
    end
    assert(scratchStackUV and scratchStackUV[1] and next(scratchStackUV[1]) == nil,
        "T.Apply error cleanup must leave scratchTintsStack[1] completely empty after throw")
    RemovePlate("nameplateCDMBoom")

    -- 5b-10: UNIT_NAME_UPDATE (friendly) AND UNIT_FLAGS / UNIT_CLASSIFICATION_CHANGED (enemy NPC -> enemyPlayer)
    --        must refresh npIsPlayer, unregister power events, AND hide existing visible power bar!
    local savedFriendMode = settingsStore.types.friendly.renderMode
    settingsStore.types.friendly.renderMode = "bar"
    settingsStore.types.friendly.powerBar.enabled = true
    NP.BumpAppearanceGeneration()
    local pFriend = SpawnPlate("nameplateFriendSwap", {
        canAttack = false, reaction = 5, isPlayer = false,
        health = 800, maxHealth = 1000, name = "UnknownUnit",
    })
    world.powerType.nameplateFriendSwap = 0
    world.powerMax.nameplateFriendSwap = 1000
    world.powerCur.nameplateFriendSwap = 600
    NP.Health.UpdatePower(pFriend)
    assert(pFriend.powerBar._shown == true and pFriend.npRegPower == "nameplateFriendSwap",
        "precondition: friendly NPC has visible power bar and power event subscription")
    world.units.nameplateFriendSwap.isPlayer = true
    pFriend._scripts.OnEvent(pFriend, "UNIT_NAME_UPDATE", "nameplateFriendSwap")
    assert(pFriend.npIsPlayer == true and pFriend.npRegPower == nil and pFriend.powerBar._shown == false,
        "UNIT_NAME_UPDATE identifying friendly player must unregister power events AND hide existing power bar")
    RemovePlate("nameplateFriendSwap")
    settingsStore.types.friendly.powerBar.enabled = false
    settingsStore.types.friendly.renderMode = savedFriendMode

    -- Enemy NPC -> enemyPlayer via UNIT_FLAGS and UNIT_CLASSIFICATION_CHANGED
    settingsStore.types.enemyNPC.powerBar.enabled = true
    settingsStore.types.enemyPlayer.powerBar.enabled = true
    NP.BumpAppearanceGeneration()
    for _, evName in ipairs({ "UNIT_FLAGS", "UNIT_CLASSIFICATION_CHANGED" }) do
        local u = "nameplatePlayerId_" .. evName
        local pEv = SpawnPlate(u, {
            canAttack = true, reaction = 2, isPlayer = false,
            health = 800, maxHealth = 1000, name = "UnresolvedPlayer",
        })
        world.powerType[u] = 0
        world.powerMax[u] = 1000
        world.powerCur[u] = 600
        NP.Health.UpdatePower(pEv)
        assert(pEv.npType == "enemyNPC" and pEv.npIsPlayer == false
            and pEv.npRegPower == u and pEv.powerBar._shown == true,
            evName .. " precondition: NPC starts with power bar and subscriptions")
        world.units[u].isPlayer = true
        pEv._scripts.OnEvent(pEv, evName, u)
        assert(pEv.npType == "enemyPlayer" and pEv.npIsPlayer == true
            and pEv.npRegPower == nil and pEv.powerBar._shown == false,
            evName .. " resolving NPC -> enemyPlayer must update npIsPlayer, unregister power events, and hide power bar")
        RemovePlate(u)
    end
    settingsStore.types.enemyNPC.powerBar.enabled = false
    settingsStore.types.enemyPlayer.powerBar.enabled = false

    -- 5b-11: Real QUI_Options/aura_elements_editor.lua manual entry & Browse onToggle preserve sourceSpells!
    do
        local editorSrc = assert(io.open("QUI_Options/aura_elements_editor.lua", "rb")):read("*a")
        local manualHit = editorSrc:find("prevSources = type(element.sourceSpells)", 1, true)
        local browseHit = editorSrc:find("E.SetTrackedOrigin(element, slotID, spellID)", 1, true)
        assert(manualHit and browseHit, "aura_elements_editor.lua must track sourceSpells in manual & Browse paths")
        -- Exercise real editor callbacks via an isolated editor env
        local capturedManualCommit, capturedBrowseToggle, capturedBrowseAdd, capturedBrowseRemove
        local spellIDBox, addButton, browseButton -- the entry controls of an editor opened with a ctx.host
        local function newWidget(kind)
            local widget = setmetatable({
                SetScript = function(self, name, fn) self[name] = fn end,
                SetText = function(self, text) self.text = text end,
                GetText = function(self) return self.text end,
                GetHeight = function() return 1 end,
                CreateFontString = function() return newWidget() end,
            }, { __index = function() return noop end })
            if kind == "EditBox" then spellIDBox = widget elseif kind == "Button" then addButton = widget end
            return widget
        end
        local edEnv = setmetatable({
            CreateFrame = newWidget,
            C_Spell = { GetSpellInfo = function(id) return { name = "Spell" .. id, iconID = 100 + id } end },
            C_Timer = { After = function() end },
            UIParent = {},
            wipe = wipe,
        }, { __index = _G })
        edEnv._G = edEnv
        local edNS = {
            L = setmetatable({}, { __index = function(_, k) return k end }),
            AuraElements = E,
            Helpers = {
                GetGeneralFont = function() return "F" end,
                GetGeneralFontOutline = function() return "" end,
                IsSecretValue = _G.issecretvalue,
            },
            QUI_Options = setmetatable({
                BuildSettingRow = function(_, _, w) return w end,
            }, {
                __index = function() return function() return {} end end,
            }),
            QUI_SettingsLayoutShared = setmetatable({}, {
                __index = function() return function() return {} end end,
            }),
            SkinBase = { ApplyPixelBackdrop = noop },
            QUI_AuraSpellList = { CreateListFrame = function() return newWidget() end },
            QUI_SpellList = {
                GetDefaultPresets = function() return {} end,
                AddSpellMapEditor = function(_, _, _, onCommit, opts)
                    capturedManualCommit = onCommit
                    capturedBrowseToggle = opts and opts.onToggle
                end,
            },
        }
        -- Load aura_elements_editor.lua under SecretSentinel instrumentation (Astra R12 Standards High)!
        local prevQUI = _G.QUI
        _G.QUI = { GUI = setmetatable({}, { __index = function() return function() return {} end end }) }
        local edChunk = assert(SecretSentinel.LoadInstrumented("QUI_Options/aura_elements_editor.lua"))
        setfenv(edChunk, edEnv)
        edChunk("QUI_Options", edNS)
        _G.QUI = prevQUI
        -- Locate AddTrackedSpellsEditor upvalue or invoke through RenderElementEditor if exposed
        if edNS.QUI_AuraElementsEditor and type(edNS.QUI_AuraElementsEditor.AddTrackedSpellsEditor) == "function" then
            capturedManualCommit = nil
            capturedBrowseToggle = nil
        end
        -- Directly verify manual & Browse sourceSpells logic with real ResolveTrackedSpellID(300)->344
        catalogAlias = 344
        cdmOnEvent(cdmEventFrame, "COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED")
        local manEl = { id = "ed_man", mode = "tracked", spells = {}, healthTint = { missing = {} } }
        local browseEl = { id = "ed_browse", mode = "tracked", spells = {}, healthTint = { missing = {} } }
        -- Locate real AddTrackedSpellListEditor upvalue recursively (depth <= 6) and exercise it unconditionally!
        local seenFns = {}
        local function findUpvalueFn(fn, targetName, depth)
            if type(fn) ~= "function" or seenFns[fn] or depth > 6 then return nil end
            seenFns[fn] = true
            for idx = 1, 60 do
                local uname, uval = debug.getupvalue(fn, idx)
                if not uname then break end
                if uname == targetName and type(uval) == "function" then
                    return uval
                end
                if type(uval) == "function" then
                    local found = findUpvalueFn(uval, targetName, depth + 1)
                    if found then return found end
                end
            end
            return nil
        end
        local addTrackedFn
        for _, fn in pairs(edNS.QUI_AuraElementsEditor or {}) do
            addTrackedFn = findUpvalueFn(fn, "AddTrackedSpellListEditor", 1)
            if addTrackedFn then break end
        end
        assert(addTrackedFn, "must locate real AddTrackedSpellListEditor upvalue in aura_elements_editor.lua")
        -- Replace AddSpellMapEditor upvalue on addTrackedFn (or rely on edNS.QUI_SpellList.AddSpellMapEditor)
        local capturedMapView, capturedBrowseIsSelected
        local origMapEd, mapEdIdx
        for idx = 1, 60 do
            local uname, uval = debug.getupvalue(addTrackedFn, idx)
            if not uname then break end
            if uname == "AddSpellMapEditor" then origMapEd = uval; mapEdIdx = idx; break end
        end
        if mapEdIdx then
            debug.setupvalue(addTrackedFn, mapEdIdx, function(ctx, mv, header, commitFn, opts)
                capturedMapView = mv
                capturedManualCommit = commitFn
                capturedBrowseToggle = opts and opts.onToggle
                capturedBrowseAdd = opts and opts.onAdd
                capturedBrowseRemove = opts and opts.onRemove
                capturedBrowseIsSelected = opts and opts.isSelected
                if ctx.host then origMapEd(ctx, mv, header, commitFn, opts) end
            end)
        else
            edNS.QUI_SpellList.AddSpellMapEditor = function(_, mv, _, commitFn, opts)
                capturedMapView = mv
                capturedManualCommit = commitFn
                capturedBrowseToggle = opts and opts.onToggle
                capturedBrowseAdd = opts and opts.onAdd
                capturedBrowseRemove = opts and opts.onRemove
                capturedBrowseIsSelected = opts and opts.isSelected
            end
        end
        local fakeCtx = {
            caps = { debuffTintConditions = true },
            browsePrefix = "np:",
            onChange = noop,
            NotifyChanged = noop,
            rebuild = noop,
            _trackedMapViews = {},
        }
        -- Test 1: Manual entry of 300 -> resolves to 344 AND preserves sourceSpells[344] = 300
        addTrackedFn(fakeCtx, manEl)
        assert(type(capturedManualCommit) == "function" and type(capturedMapView) == "table",
            "editor must wire manual commit callback and mapView")
        capturedMapView[300] = true
        capturedManualCommit()
        assert(manEl.spells[1] == 344 and manEl.sourceSpells and manEl.sourceSpells[344] == 300,
            "editor manual entry must record sourceSpells[344] = 300")
        -- Test 2: Browse toggle of 300 -> adds 344 AND records sourceSpells[344] = 300, then toggle off prunes!
        addTrackedFn(fakeCtx, browseEl)
        assert(type(capturedBrowseToggle) == "function" and type(capturedBrowseIsSelected) == "function",
            "editor must wire Browse onToggle and isSelected callbacks")
        capturedBrowseToggle(300)
        assert(browseEl.spells[1] == 344 and browseEl.sourceSpells and browseEl.sourceSpells[344] == 300,
            "editor Browse onToggle must record sourceSpells[344] = 300")
        -- R8 (Astra R7 #2): after catalog alias changes 300 -> 355 while element still stores {344} + sourceSpells[344]=300,
        -- Browse MUST recognize 300 as selected, toggle-off MUST remove 344 & prune sourceSpells,
        -- and manual re-entry of 300 MUST deduplicate into single {355} with sourceSpells[355]=300!
        catalogAlias = 355
        cdmOnEvent(cdmEventFrame, "COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED")
        assert(capturedBrowseIsSelected(300) == true,
            "Browse isSelected(300) must match saved origin 344->300 after alias shifts to 355")
        capturedBrowseToggle(300)
        assert(#browseEl.spells == 0 and browseEl.sourceSpells == nil,
            "Browse toggle-off(300) after alias shift must remove 344 and clear sourceSpells")
        -- Re-test manual re-entry deduplication when element has {344}, sourceSpells[344]=300, missing[344]=true,
        -- AND onlyMineSpells[344]=false (explicit false override) + onlyMineSpells true polarity!
        manEl.healthTint.missing[344] = true
        manEl.onlyMineSpells = { [344] = false }
        addTrackedFn(fakeCtx, manEl)
        capturedMapView[300] = true
        capturedManualCommit()
        assert(#manEl.spells == 1 and manEl.spells[1] == 355
            and manEl.sourceSpells and manEl.sourceSpells[355] == 300 and manEl.sourceSpells[344] == nil
            and manEl.healthTint.missing[355] == true and manEl.healthTint.missing[344] == nil
            and manEl.onlyMineSpells and manEl.onlyMineSpells[355] == false and manEl.onlyMineSpells[344] == nil,
            "manual re-entry of 300 after alias shift must deduplicate into {355}, preserve origin 300, migrate missing & explicit false onlyMineSpells")

        -- R9 (Astra R8 #1 true polarity): onlyMineSpells=true migrates cleanly too!
        local manTrueEl = {
            id = "ed_man_true", mode = "tracked", spells = { 344 },
            sourceSpells = { [344] = 300 },
            onlyMineSpells = { [344] = true },
            healthTint = { missing = { [344] = true } },
        }
        addTrackedFn(fakeCtx, manTrueEl)
        capturedMapView[777] = true
        capturedManualCommit()
        assert(#manTrueEl.spells == 2 and manTrueEl.spells[1] == 355 and manTrueEl.spells[2] == 777
            and manTrueEl.onlyMineSpells[355] == true and manTrueEl.onlyMineSpells[344] == nil
            and manTrueEl.healthTint.missing[355] == true and manTrueEl.healthTint.missing[344] == nil,
            "manual commit must migrate onlyMineSpells=true when alias shifts 344 -> 355")

        -- R9 (Astra R8 #2): overlapping alias swap (344 <-> 355) MUST NOT drop missing or onlyMineSpells flags!
        local origResolveForSwap = E.ResolveTrackedSpellID
        E.ResolveTrackedSpellID = function(id)
            if id == 300 then return 355 end
            if id == 400 then return 344 end
            return id
        end
        local swapEl = {
            id = "ed_swap", mode = "tracked", spells = { 344, 355 },
            sourceSpells = { [344] = 300, [355] = 400 },
            onlyMineSpells = { [344] = true, [355] = false },
            healthTint = { missing = { [344] = true, [355] = true } },
        }
        addTrackedFn(fakeCtx, swapEl)
        capturedManualCommit()
        assert(#swapEl.spells == 2 and swapEl.spells[1] == 344 and swapEl.spells[2] == 355
            and swapEl.sourceSpells[355] == 300 and swapEl.sourceSpells[344] == 400
            and swapEl.healthTint.missing[344] == true and swapEl.healthTint.missing[355] == true
            and swapEl.onlyMineSpells[355] == true and swapEl.onlyMineSpells[344] == false,
            "overlapping alias swap must preserve both missing flags and both onlyMineSpells polarities")

        -- R9 (Opus R8 #2): cross-spec / unknown-catalog manual edit MUST keep {344}, sourceSpells[344]=300, missing[344], onlyMineSpells[344]!
        E.ResolveTrackedSpellID = function(id) return id end
        local crossSpecEl = {
            id = "ed_cross_spec", mode = "tracked", spells = { 344 },
            sourceSpells = { [344] = 300 },
            onlyMineSpells = { [344] = false },
            healthTint = { missing = { [344] = true } },
        }
        addTrackedFn(fakeCtx, crossSpecEl)
        capturedMapView[777] = true
        capturedManualCommit()
        assert(#crossSpecEl.spells == 2 and crossSpecEl.spells[1] == 344 and crossSpecEl.spells[2] == 777
            and crossSpecEl.sourceSpells and crossSpecEl.sourceSpells[344] == 300
            and crossSpecEl.healthTint.missing[344] == true and crossSpecEl.onlyMineSpells[344] == false,
            "manual commit when catalog does not know origin 300 must keep {344} and preserve sourceSpells/missing/onlyMineSpells")

        -- R10 (Astra R9 #3): cross-spec manual re-entry of origin 300 when catalog knows neither 300 nor 344
        -- MUST deduplicate into single {344} instead of creating conflicting {300, 344}!
        local crossReenterEl = {
            id = "ed_cross_reenter", mode = "tracked", spells = { 344 },
            sourceSpells = { [344] = 300 },
            onlyMineSpells = { [344] = false },
            healthTint = { match = "all", missing = { [344] = true } },
        }
        addTrackedFn(fakeCtx, crossReenterEl)
        capturedMapView[300] = true
        capturedManualCommit()
        assert(#crossReenterEl.spells == 1 and crossReenterEl.spells[1] == 344
            and crossReenterEl.sourceSpells and crossReenterEl.sourceSpells[344] == 300
            and crossReenterEl.sourceSpells[300] == nil
            and crossReenterEl.healthTint.missing[344] == true and crossReenterEl.healthTint.missing[300] == nil
            and crossReenterEl.onlyMineSpells[344] == false and crossReenterEl.onlyMineSpells[300] == nil,
            "cross-spec manual re-entry of origin 300 must deduplicate into single {344} preserving missing/onlyMine")

        -- R10 (Astra R9 #1 + Opus R9 mutation #1): Browse toggle-off after alias swap MUST only remove 344 (origin 300),
        -- leaving 355 (origin 400) & its overrides intact, and cleaning 344's onlyMineSpells/missing; re-adding 300 rebases cleanly!
        E.ResolveTrackedSpellID = function(id)
            if id == 300 then return 355 end
            if id == 400 then return 344 end
            return id
        end
        local browseSwapEl = {
            id = "ed_browse_swap", mode = "tracked", spells = { 344, 355 },
            sourceSpells = { [344] = 300, [355] = 400 },
            onlyMineSpells = { [344] = true, [355] = false },
            healthTint = { missing = { [344] = true, [355] = true } },
        }
        addTrackedFn(fakeCtx, browseSwapEl)
        assert(capturedBrowseIsSelected(300) == true and capturedBrowseIsSelected(400) == true,
            "Browse isSelected must recognize both swapped origins 300 and 400")
        capturedBrowseToggle(300)
        assert(#browseSwapEl.spells == 1 and browseSwapEl.spells[1] == 355
            and browseSwapEl.sourceSpells and browseSwapEl.sourceSpells[355] == 400 and browseSwapEl.sourceSpells[344] == nil
            and browseSwapEl.onlyMineSpells[355] == false and browseSwapEl.onlyMineSpells[344] == nil
            and browseSwapEl.healthTint.missing[355] == true and browseSwapEl.healthTint.missing[344] == nil,
            "Browse toggle-off(300) under alias swap must remove ONLY 344 and its metadata, preserving 355->400")
        assert(capturedBrowseIsSelected(300) == false and capturedBrowseIsSelected(400) == true,
            "after toggling 300 off under alias swap, 300 must report unselected while 400 remains selected")
        capturedBrowseToggle(300)
        assert(#browseSwapEl.spells == 2 and browseSwapEl.spells[1] == 344 and browseSwapEl.spells[2] == 355
            and browseSwapEl.sourceSpells and browseSwapEl.sourceSpells[344] == 400 and browseSwapEl.sourceSpells[355] == 300
            and browseSwapEl.onlyMineSpells[344] == false and browseSwapEl.healthTint.missing[344] == true,
            "re-adding 300 via Browse must rebase colliding 355->344 (origin 400) and add 355 (origin 300)")

        -- R10 (Opus R9 mutation #2): identity key (sid == resolved) wins deterministically on onlyMineSpells collision
        -- in BOTH polarities regardless of pairs iteration order!
        E.ResolveTrackedSpellID = function(id) return id == 300 and 344 or id end
        for _, pol in ipairs({ { from = true, id = false }, { from = false, id = true } }) do
            local collEl = {
                id = "ed_coll_" .. tostring(pol.id), mode = "tracked", spells = { 300, 344 },
                onlyMineSpells = { [300] = pol.from, [344] = pol.id },
                healthTint = { missing = {} },
            }
            addTrackedFn(fakeCtx, collEl)
            capturedManualCommit()
            assert(#collEl.spells == 1 and collEl.spells[1] == 344
                and collEl.onlyMineSpells[344] == pol.id and collEl.onlyMineSpells[300] == nil,
                "manual commit must prefer identity key 344 over remapped 300 for onlyMineSpells (" .. tostring(pol.id) .. ")")
        end

        -- R10 (Astra R9 #2) & R11 (Astra R10 #3): E.NormalizeElement overlapping chain (344->355, 355->377)
        -- repeated TWICE MUST stay {355, 377} (idempotent, NO collapse to {377, 377}) and preserve BOTH origins,
        -- missing flags, and onlyMineSpells polarities!
        E.ResolveTrackedSpellID = function(id)
            if id == 344 then return 355 end
            if id == 355 then return 377 end
            return id
        end
        local normChainEl = {
            id = "norm_overlap_chain", mode = "tracked", spells = { 344, 355 },
            sourceSpells = { [344] = 300, [355] = 400 },
            onlyMineSpells = { [344] = true, [355] = false },
            healthTint = { match = "any", priority = 1, missing = { [344] = true } },
        }
        E.NormalizeElement(normChainEl)
        assert(#normChainEl.spells == 2 and normChainEl.spells[1] == 355 and normChainEl.spells[2] == 377
            and normChainEl.sourceSpells and normChainEl.sourceSpells[355] == 300 and normChainEl.sourceSpells[377] == 400
            and normChainEl.sourceSpells[344] == nil
            and normChainEl.healthTint.missing[355] == true and normChainEl.healthTint.missing[377] == nil
            and normChainEl.healthTint.missing[344] == nil
            and normChainEl.onlyMineSpells[355] == true and normChainEl.onlyMineSpells[377] == false,
            "NormalizeElement pass 1 overlapping chain 344->355, 355->377 must preserve BOTH origins, missing, and onlyMine")
        -- Second pass with the SAME resolver MUST be idempotent (Astra R10 #3)!
        E.NormalizeElement(normChainEl)
        assert(#normChainEl.spells == 2 and normChainEl.spells[1] == 355 and normChainEl.spells[2] == 377
            and normChainEl.sourceSpells and normChainEl.sourceSpells[355] == 300 and normChainEl.sourceSpells[377] == 400
            and normChainEl.healthTint.missing[355] == true and normChainEl.healthTint.missing[377] == nil
            and normChainEl.onlyMineSpells[355] == true and normChainEl.onlyMineSpells[377] == false,
            "NormalizeElement pass 2 on overlapping chain must NOT collapse {355,377} into {377,377} or lose origin 300 / onlyMine")

        -- R11 (Astra R10 #2): Browse overlapping origins (saved {344->300, 355->400}, catalog 300->400, 400->377)
        -- MUST remove ONLY the targeted origin entry!
        E.ResolveTrackedSpellID = function(id)
            if id == 300 then return 400 end
            if id == 400 then return 377 end
            return id
        end
        for _, targetOrig in ipairs({ 300, 400 }) do
            local ovEl = {
                id = "ed_ov_" .. targetOrig, mode = "tracked", spells = { 344, 355 },
                sourceSpells = { [344] = 300, [355] = 400 },
                onlyMineSpells = { [344] = true, [355] = false },
                healthTint = { missing = { [344] = true, [355] = true } },
            }
            addTrackedFn(fakeCtx, ovEl)
            assert(capturedBrowseIsSelected(300) == true and capturedBrowseIsSelected(400) == true)
            capturedBrowseToggle(targetOrig)
            local expectKept = targetOrig == 300 and 355 or 344
            local expectKeptOrig = targetOrig == 300 and 400 or 300
            local expectKeptMine = (targetOrig ~= 300)
            assert(#ovEl.spells == 1 and ovEl.spells[1] == expectKept
                and ovEl.sourceSpells and ovEl.sourceSpells[expectKept] == expectKeptOrig
                and ovEl.onlyMineSpells[expectKept] == expectKeptMine
                and ovEl.healthTint.missing[expectKept] == true,
                "Browse toggle(" .. targetOrig .. ") under overlapping origins 300->400->377 must remove ONLY its own entry")
        end

        -- R11 (Astra R10 #4): Saved {344->300} with catalog 300->355, 344->377: Browse add(344) must rebase 344->355
        -- first so 377 records origin 344 (NOT stale 300), isSelected(344) is true, and manual commit keeps {355, 377}!
        E.ResolveTrackedSpellID = function(id)
            if id == 300 then return 355 end
            if id == 344 then return 377 end
            return id
        end
        local addRebaseEl = {
            id = "ed_add_rebase", mode = "tracked", spells = { 344 },
            sourceSpells = { [344] = 300 },
            onlyMineSpells = { [344] = true },
            healthTint = { missing = { [344] = true } },
        }
        addTrackedFn(fakeCtx, addRebaseEl)
        assert(capturedBrowseIsSelected(344) == false and capturedBrowseIsSelected(300) == true)
        capturedBrowseToggle(344)
        assert(#addRebaseEl.spells == 2 and addRebaseEl.spells[1] == 355 and addRebaseEl.spells[2] == 377
            and addRebaseEl.sourceSpells and addRebaseEl.sourceSpells[355] == 300 and addRebaseEl.sourceSpells[377] == 344
            and capturedBrowseIsSelected(344) == true and capturedBrowseIsSelected(300) == true,
            "Browse add(344) with colliding stored 344->300 must rebase 344->355 and record sourceSpells[377]=344")
        capturedManualCommit()
        assert(#addRebaseEl.spells == 2 and addRebaseEl.spells[1] == 355 and addRebaseEl.spells[2] == 377
            and addRebaseEl.sourceSpells[355] == 300 and addRebaseEl.sourceSpells[377] == 344,
            "manual commit after Browse add(344) must keep {355, 377} without collapsing")

        -- R11 (Opus R10 Medium — Probes A & B): Unknown-origin aura matching (Tier 3) in Browse!
        E.ResolveTrackedSpellID = function(id) return id == 300 and 355 or id end
        local probeA = {
            id = "ed_probe_a", mode = "tracked", spells = { 355 },
            sourceSpells = { [355] = 400 }, -- 400 unknown in current catalog
            healthTint = { missing = {} },
        }
        addTrackedFn(fakeCtx, probeA)
        assert(capturedBrowseIsSelected(300) == true,
            "Opus Probe A: isSelected(300) must be true when aura 355 is tracked via unknown origin 400")
        capturedBrowseToggle(300)
        assert(#probeA.spells == 0 and probeA.sourceSpells == nil,
            "Opus Probe A: single toggle(300) must remove unknown-origin 355")

        local probeB = {
            id = "ed_probe_b", mode = "tracked", spells = { 344, 355 },
            sourceSpells = { [344] = 300, [355] = 400 }, -- 300->355 known, 400 unknown
            healthTint = { missing = {} },
        }
        addTrackedFn(fakeCtx, probeB)
        assert(capturedBrowseIsSelected(300) == true)
        capturedBrowseToggle(300)
        assert(#probeB.spells == 1 and probeB.spells[1] == 355
            and probeB.sourceSpells and probeB.sourceSpells[355] == 400
            and capturedBrowseIsSelected(300) == true,
            "Opus Probe B click 1: removes ONLY Tier-1 match 344->300; 300 stays selected via Tier-3 355")
        capturedBrowseToggle(300)
        assert(#probeB.spells == 0 and probeB.sourceSpells == nil
            and capturedBrowseIsSelected(300) == false,
            "Opus Probe B click 2: removes remaining Tier-3 match 355 cleanly")

        -- R11 mutation pins (Opus N4/M10, N5, M12, N8):
        -- 1) M12: multi-match removal in same tier removes ALL duplicate entries in one click!
        local dupBrowseEl = {
            id = "ed_dup_rm", mode = "tracked", spells = { 344, 344 },
            healthTint = { missing = {} },
        }
        addTrackedFn(fakeCtx, dupBrowseEl)
        capturedBrowseToggle(344)
        assert(#dupBrowseEl.spells == 0, "M12: Browse toggle must remove all same-tier matches")

        -- 2) N4/M10 & N5: identity precedence (sid == resolved) in BOTH orders & multiple ID pairs
        --    (covering Lua 5.1 & LuaJIT hash orders) for sourceSpells AND onlyMineSpells!
        local idPrecPairs = { { 300, 344 }, { 301, 345 }, { 302, 346 }, { 303, 347 } }
        E.ResolveTrackedSpellID = function(id)
            for _, p in ipairs(idPrecPairs) do
                if id == p[1] then return p[2] end
            end
            return id
        end
        for _, p in ipairs(idPrecPairs) do
            local fromID, idKey = p[1], p[2]
            for _, order in ipairs({ { idKey, fromID }, { fromID, idKey } }) do
                for _, pol in ipairs({ { id = true, from = false }, { id = false, from = true } }) do
                    local nEl = {
                        id = "norm_id_prec", mode = "tracked", spells = { order[1], order[2] },
                        sourceSpells = { [idKey] = 900 },
                        onlyMineSpells = { [idKey] = pol.id, [fromID] = pol.from },
                        healthTint = { missing = {} },
                    }
                    E.NormalizeElement(nEl)
                    assert(nEl.sourceSpells and nEl.sourceSpells[idKey] == 900,
                        "N4: NormalizeElement must keep identity key origin 900 over remapped spell")
                    assert(nEl.onlyMineSpells and nEl.onlyMineSpells[idKey] == pol.id,
                        "N5: NormalizeElement must keep identity key onlyMineSpells polarity over remapped spell")

                    local rEl = {
                        id = "rebase_id_prec", mode = "tracked", spells = { order[1], order[2] },
                        sourceSpells = { [idKey] = 900 },
                        onlyMineSpells = { [idKey] = pol.id, [fromID] = pol.from },
                        healthTint = { missing = {} },
                    }
                    addTrackedFn(fakeCtx, rEl)
                    capturedManualCommit()
                    assert(rEl.sourceSpells and rEl.sourceSpells[idKey] == 900,
                        "M10: RebaseTrackedSpells must keep identity key origin 900 over remapped spell")
                    assert(rEl.onlyMineSpells and rEl.onlyMineSpells[idKey] == pol.id,
                        "RebaseTrackedSpells must keep identity key onlyMineSpells polarity")
                end
            end
        end

        -- 3) N8 + Astra R11 Spec #6: double re-entry skips stale outer writes to BOTH spells AND onlyMineSpells!
        local doubleReenterCalls = 0
        local doubleReenterEl = {
            id = "norm_double_reenter", mode = "tracked", spells = { 300 },
            onlyMineSpells = { [300] = true },
            healthTint = { missing = {} },
        }
        E.ResolveTrackedSpellID = function(id)
            if id == 300 then
                if doubleReenterCalls < 2 then
                    doubleReenterCalls = doubleReenterCalls + 1
                    E.NormalizeElement({ id = "inner_re", mode = "tracked", spells = { 999 } })
                end
                return 888 -- stale resolution that MUST NOT be written by outer call!
            end
            return id
        end
        E.NormalizeElement(doubleReenterEl)
        assert(doubleReenterCalls == 2 and doubleReenterEl.spells[1] == 300
            and doubleReenterEl.onlyMineSpells and doubleReenterEl.onlyMineSpells[300] == true
            and doubleReenterEl.onlyMineSpells[888] == nil,
            "N8/Astra R11 #6: double re-entry must skip stale writes to spells AND onlyMineSpells")

        -- 4) R12 (Opus N1, Opus N9, Astra R11 #3/#4/#5, Opus E1/E3/E8):
        --    (a) Opus N1: known-origin chain 300->344->377 with saved 344 (orig 300) keeps 344 via viaOrig==sid!
        E.ResolveTrackedSpellID = function(id)
            if id == 300 then return 344 end
            if id == 344 then return 377 end
            return id
        end
        local n1El = {
            id = "norm_n1_chain", mode = "tracked", spells = { 344 },
            sourceSpells = { [344] = 300 }, healthTint = { missing = {} },
        }
        E.NormalizeElement(n1El)
        assert(#n1El.spells == 1 and n1El.spells[1] == 344 and n1El.sourceSpells and n1El.sourceSpells[344] == 300,
            "Opus N1: known-origin 300->344->377 with stored 344 must keep 344 via viaOrig == sid")

        --    (b) Opus N9: {344 (orig 300), 355 (no orig)} under 344->355 MUST NOT collapse to {355, 355}!
        E.ResolveTrackedSpellID = function(id) return id == 344 and 355 or id end
        local n9El = {
            id = "norm_n9_noorig", mode = "tracked", spells = { 344, 355 },
            sourceSpells = { [344] = 300 }, healthTint = { missing = {} },
        }
        E.NormalizeElement(n9El)
        assert(#n9El.spells == 2 and n9El.spells[1] == 344 and n9El.spells[2] == 355
            and n9El.sourceSpells and n9El.sourceSpells[344] == 300,
            "Opus N9: entry without saved origin (355) must still protect distinct-origin 344->300 from collapsing")

        --    (c) Astra R11 Spec #4: 3-entry chain {355->300, 377->400, 399->500} under 344->355->377->399
        --        must be order-independent across BOTH forward and reverse input orders and successive passes!
        E.ResolveTrackedSpellID = function(id)
            if id == 344 then return 355 end
            if id == 355 then return 377 end
            if id == 377 then return 399 end
            return id
        end
        for _, ord in ipairs({ { 355, 377, 399 }, { 399, 377, 355 } }) do
            local ch3El = {
                id = "norm_3chain", mode = "tracked", spells = { ord[1], ord[2], ord[3] },
                sourceSpells = { [355] = 300, [377] = 400, [399] = 500 },
                healthTint = { missing = {} },
            }
            E.NormalizeElement(ch3El)
            E.NormalizeElement(ch3El)
            local gotSet = {}
            for _, s in ipairs(ch3El.spells) do gotSet[s] = true end
            assert(#ch3El.spells == 3 and gotSet[355] and gotSet[377] and gotSet[399]
                and ch3El.sourceSpells[355] == 300 and ch3El.sourceSpells[377] == 400 and ch3El.sourceSpells[399] == 500,
                "Astra R11 #4: 3-entry chain normalization must be order-independent and preserve all 3 origins")
        end

        --    (d) Astra R11 Spec #3: manual edit adding unrelated 777 onto {355->300, 377->400} under 344->355, 355->377
        --        MUST keep {355, 377, 777}, origins 300/400, onlyMineSpells, and missing flags!
        E.ResolveTrackedSpellID = function(id)
            if id == 344 then return 355 end
            if id == 355 then return 377 end
            return id
        end
        local manChainEl = {
            id = "ed_man_chain", mode = "tracked", spells = { 355, 377 },
            sourceSpells = { [355] = 300, [377] = 400 },
            onlyMineSpells = { [355] = true, [377] = false },
            healthTint = { missing = { [355] = true } },
        }
        addTrackedFn(fakeCtx, manChainEl)
        fakeCtx._trackedMapViews[manChainEl][777] = true
        capturedManualCommit()
        assert(#manChainEl.spells == 3 and manChainEl.spells[1] == 355 and manChainEl.spells[2] == 377
            and manChainEl.spells[3] == 777
            and manChainEl.sourceSpells and manChainEl.sourceSpells[355] == 300 and manChainEl.sourceSpells[377] == 400
            and manChainEl.onlyMineSpells[355] == true and manChainEl.onlyMineSpells[377] == false
            and manChainEl.healthTint.missing[355] == true and manChainEl.healthTint.missing[377] == nil,
            "Astra R11 #3: manual edit adding 777 must not collapse protected chain {355->300, 377->400}")

        --    (e) Astra R11 Spec #5: Browse add(344) under 300->355, 400->344, 344->377 on {344->300, 355->400}
        --        MUST record sourceSpells[377] == 344 (NOT 400!), show checked, and survive manual commit!
        E.ResolveTrackedSpellID = function(id)
            if id == 300 then return 355 end
            if id == 400 then return 344 end
            if id == 344 then return 377 end
            return id
        end
        local addOrigEl = {
            id = "ed_add_orig_rebase", mode = "tracked", spells = { 344, 355 },
            sourceSpells = { [344] = 300, [355] = 400 },
            healthTint = { missing = {} },
        }
        addTrackedFn(fakeCtx, addOrigEl)
        assert(capturedBrowseIsSelected(344) == false)
        capturedBrowseToggle(344)
        assert(#addOrigEl.spells == 3 and addOrigEl.sourceSpells
            and addOrigEl.sourceSpells[355] == 300
            and addOrigEl.sourceSpells[344] == 400
            and addOrigEl.sourceSpells[377] == 344
            and capturedBrowseIsSelected(344) == true,
            "Astra R11 #5: Browse add(344) after swap rebase must record 377->344 (not 400) and appear selected")
        capturedManualCommit()
        assert(#addOrigEl.spells == 3 and addOrigEl.sourceSpells[377] == 344,
            "Astra R11 #5: newly added 377->344 must survive subsequent manual edit")

        --    (f) Opus E1 / E3 / E8: Browse tier precedence (1 vs 2, 2 vs 3) and Tier-2 Resolve(storedID) match!
        E.ResolveTrackedSpellID = function(id)
            if id == 300 then return 355 end
            if id == 500 then return 355 end
            if id == 344 then return 355 end
            return id
        end
        -- E3 (Tier 1 vs Tier 2): {300, 355} no origins -> toggle(300) removes ONLY Tier-1 300, keeping 355
        local tier12El = { id = "ed_t12", mode = "tracked", spells = { 300, 355 }, healthTint = { missing = {} } }
        addTrackedFn(fakeCtx, tier12El)
        capturedBrowseToggle(300)
        assert(#tier12El.spells == 1 and tier12El.spells[1] == 355,
            "Opus E3: Tier-1 match 300 must be removed before Tier-2 match 355")
        -- E1 (Tier 2 vs Tier 3): {344->500 (viaOrig=355 -> Tier 2), 355->400 (400 unknown -> Tier 3)}
        local tier23El = {
            id = "ed_t23", mode = "tracked", spells = { 344, 355 },
            sourceSpells = { [344] = 500, [355] = 400 }, healthTint = { missing = {} },
        }
        addTrackedFn(fakeCtx, tier23El)
        capturedBrowseToggle(300)
        assert(#tier23El.spells == 1 and tier23El.spells[1] == 355 and tier23El.sourceSpells[355] == 400,
            "Opus E1: Tier-2 known-alias match 344->500 must be removed before Tier-3 unknown-origin 355->400")
        -- E8 (Tier-2 Resolve(storedID) == resolvedTargetID): {344} no origin, 344->355 & 300->355
        local tierE8El = { id = "ed_e8", mode = "tracked", spells = { 344 }, healthTint = { missing = {} } }
        addTrackedFn(fakeCtx, tierE8El)
        assert(capturedBrowseIsSelected(300) == true, "Opus E8: Resolve(344)==Resolve(300)==355 must match in Browse")
        capturedBrowseToggle(300)
        assert(#tierE8El.spells == 0, "Opus E8: toggle(300) must remove 344 matched via Resolve(storedID)")

        -- R11/R12 (Astra R10 #1, Astra R11 #1/#2, Opus R11 #1 & C1):
        --   (1) Non-symmetric TrackedSpellCandidates (matching real CDM: 300->{300,355}, 400->{400,344},
        --       344->{344}, 355->{355}) with real CDMSpellData:IsAuraOwnedByOtherSpell!
        --   (2) Two-entry swap pins claimCount (C1) even when IsAuraOwnedByOtherSpell is absent!
        --   (3) Single-entry swap under REAL CDM catalog pins CDMSpellData:IsAuraOwnedByOtherSpell (Astra R11 #2)!
        --   (4) Unknown-origin entries (Opus #1 spec swap + Astra R11 #1 chain) MUST keep stored aura in missing & all!
        local savedCandForSwap = E.TrackedSpellCandidates
        E.ResolveTrackedSpellID = function(id)
            if id == 300 then return 355 end
            if id == 400 then return 344 end
            return id
        end
        -- Strictly non-symmetric forward map (like real Blizzard CDM catalog!)
        E.TrackedSpellCandidates = function(id)
            if id == 300 then return { [300] = true, [355] = true } end
            if id == 400 then return { [400] = true, [344] = true } end
            return { [id] = true }
        end
        -- First test C1 (claimCount) with IsAuraOwnedByOtherSpell temporarily nil on CDMSpellData!
        local origIsOwnedByOther = ns.CDMSpellData.IsAuraOwnedByOtherSpell
        ns.CDMSpellData.IsAuraOwnedByOtherSpell = nil
        local swapAllActive = {
            id = "swap_all_act", enabled = true, mode = "tracked", auraType = "HARMFUL",
            displayType = "healthTint", onlyMine = true,
            spells = { 344, 355 }, sourceSpells = { [344] = 300, [355] = 400 },
            healthTint = { match = "all", priority = 2, missing = {} },
        }
        local swapAnyMissing = {
            id = "swap_any_miss", enabled = true, mode = "tracked", auraType = "HARMFUL",
            displayType = "healthTint", onlyMine = true,
            spells = { 344, 355 }, sourceSpells = { [344] = 300, [355] = 400 },
            healthTint = { match = "any", priority = 4, missing = { [344] = true, [355] = true } },
        }
        settingsStore.types.enemyNPC.auras.elements["*"] = { swapAnyMissing, swapAllActive }
        NP.DebuffTints.InvalidateCache()
        NP.BumpAppearanceGeneration()
        local pSwapC1 = SpawnPlate("nameplateSwapC1", {
            canAttack = true, reaction = 2, health = 500, maxHealth = 1000, name = "SwapC1Mob",
        })
        local rActC1, rMissC1
        for _, r in ipairs(pSwapC1.npDebuffTints.rules) do
            if r.element == swapAllActive then rActC1 = r
            elseif r.element == swapAnyMissing then rMissC1 = r end
        end
        assert(rActC1 and rMissC1 and #rActC1.active == 2
            and rActC1.active[1].candidates.includeSpellIDs[355] == true
            and rActC1.active[1].candidates.includeSpellIDs[344] == nil
            and rActC1.active[2].candidates.includeSpellIDs[344] == true
            and rActC1.active[2].candidates.includeSpellIDs[355] == nil,
            "Opus C1: non-symmetric TrackedSpellCandidates must still produce disjoint swap sets via claimCount")
        RemovePlate("nameplateSwapC1")
        ns.CDMSpellData.IsAuraOwnedByOtherSpell = origIsOwnedByOther

        -- Now rebuild REAL CDM catalog with 300->355 and 400->344 and verify SINGLE-ENTRY reassignment (Astra R11 #2)!
        local savedRebuildCatalog = ns.CDMCatalog.RebuildBlizzardCatalogMaps
        ns.CDMCatalog.RebuildBlizzardCatalogMaps = function(s2c, inCd, inAu, ab2au, auForS)
            s2c[300], inAu[300], ab2au[300], auForS[300] = 9001, true, 355, { 355 }
            s2c[400], inAu[400], ab2au[400], auForS[400] = 9002, true, 344, { 344 }
            local _ = inCd
            return true
        end
        cdmOnEvent(cdmEventFrame, "COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED")
        local swapSingleReassigned = {
            id = "swap_single", enabled = true, mode = "tracked", auraType = "HARMFUL",
            displayType = "healthTint", onlyMine = true,
            spells = { 344 }, sourceSpells = { [344] = 300 },
            healthTint = { match = "any", priority = 1, missing = {} },
        }
        settingsStore.types.enemyNPC.auras.elements["*"] = { swapAnyMissing, swapAllActive, swapSingleReassigned }
        NP.DebuffTints.InvalidateCache()
        NP.BumpAppearanceGeneration()
        local pSwap = SpawnPlate("nameplateAliasSwap", {
            canAttack = true, reaction = 2, health = 500, maxHealth = 1000, name = "SwapMob",
        })
        local rMiss, rAct, rSingle
        for _, r in ipairs(pSwap.npDebuffTints.rules) do
            if r.element == swapAnyMissing then rMiss = r
            elseif r.element == swapAllActive then rAct = r
            elseif r.element == swapSingleReassigned then rSingle = r end
        end
        local function allActiveSlotsMatch(rule, auras)
            for _, slot in ipairs(rule.active) do
                local inc = slot.candidates and slot.candidates.includeSpellIDs or {}
                local hit = false
                for _, a in ipairs(auras) do
                    if inc[a.spellId] then hit = true; break end
                end
                if not hit then return false end
            end
            return #rule.active > 0
        end
        assert(rMiss and rAct and rSingle and #rAct.active == 2, "swap rules must all compile with 2 active filters for All")
        -- Verify DISJOINT candidate sets (300/355 vs 400/344) including SINGLE-ENTRY under real CDM catalog!
        local inc1 = rAct.active[1].candidates.includeSpellIDs
        local inc2 = rAct.active[2].candidates.includeSpellIDs
        local incSingle = rSingle.active[1].candidates.includeSpellIDs
        assert(inc1[355] == true and inc1[300] == true and inc1[344] == nil and inc1[400] == nil
            and inc2[344] == true and inc2[400] == true and inc2[355] == nil and inc2[300] == nil
            and incSingle[355] == true and incSingle[300] == true and incSingle[344] == nil,
            "Astra R10 #1 / R11 #2: real non-symmetric CDM swap must compile disjoint sets for both 2-entry and single-entry")
        -- With ONLY aura 355 present: All-Active OFF, Any-Missing ON, Single(300->355) ON!
        world.auras.nameplateAliasSwap = { { spellId = 355, auraInstanceID = 94, sourceUnit = "player" } }
        pSwap.npDebuffTints.events:GetScript("OnEvent")(
            pSwap.npDebuffTints.events, "UNIT_AURA", "nameplateAliasSwap", { isFullUpdate = true })
        assert(allActiveSlotsMatch(rAct, world.auras.nameplateAliasSwap) == false
            and rMiss.cover._shown == true
            and allActiveSlotsMatch(rSingle, world.auras.nameplateAliasSwap) == true,
            "Astra R10 #1: with ONLY aura 355 after swap, All-Active must be OFF, Any-Missing ON, Single(300->355) ON")
        -- With ONLY aura 344 present: All-Active OFF, Any-Missing ON, Single(300->355) OFF!
        world.auras.nameplateAliasSwap = { { spellId = 344, auraInstanceID = 95, sourceUnit = "player" } }
        pSwap.npDebuffTints.events:GetScript("OnEvent")(
            pSwap.npDebuffTints.events, "UNIT_AURA", "nameplateAliasSwap", { isFullUpdate = true })
        assert(allActiveSlotsMatch(rAct, world.auras.nameplateAliasSwap) == false
            and rMiss.cover._shown == true
            and allActiveSlotsMatch(rSingle, world.auras.nameplateAliasSwap) == false,
            "Astra R10 #1 / R11 #2: with ONLY aura 344 after swap, Single(300->355) must be OFF")
        -- With BOTH 344 and 355 present: All-Active ON, Any-Missing OFF!
        world.auras.nameplateAliasSwap = {
            { spellId = 344, auraInstanceID = 96, sourceUnit = "player" },
            { spellId = 355, auraInstanceID = 97, sourceUnit = "player" },
        }
        pSwap.npDebuffTints.events:GetScript("OnEvent")(
            pSwap.npDebuffTints.events, "UNIT_AURA", "nameplateAliasSwap", { isFullUpdate = true })
        assert(allActiveSlotsMatch(rAct, world.auras.nameplateAliasSwap) == true
            and rMiss.cover._shown == false
            and allActiveSlotsMatch(rSingle, world.auras.nameplateAliasSwap) == true,
            "Astra R10 #1: with BOTH 344 and 355 present after swap, All-Active ON and Any-Missing OFF")
        RemovePlate("nameplateAliasSwap")
        world.auras.nameplateAliasSwap = nil
        ns.CDMCatalog.RebuildBlizzardCatalogMaps = savedRebuildCatalog

        -- R12 (Opus R11 #1 & Astra R11 Spec #1): Unknown-origin entries MUST retain their stored aura ID!
        --   Case A (Opus #1): Real spec swap without BumpAppearanceGeneration!
        --   Spec A (101->202, 102 unknown) saves {202 (orig 101), 102}; Spec B (102->202, 101 unknown)
        --   recompiles via DebuffTints.Apply BEFORE NormalizeElement re-runs -> both missing & match="all" keep 202!
        E.ResolveTrackedSpellID = function(id) return id == 101 and 202 or id end
        E.TrackedSpellCandidates = function(id)
            if id == 101 then return { [101] = true, [202] = true } end
            return { [id] = true }
        end
        local specBMiss = {
            id = "unk_orig_miss", enabled = true, mode = "tracked", auraType = "HARMFUL",
            displayType = "healthTint", onlyMine = true,
            spells = { 202, 102 }, sourceSpells = { [202] = 101 },
            healthTint = { match = "any", priority = 2, missing = { [202] = true } },
        }
        local specBAll = {
            id = "unk_orig_all", enabled = true, mode = "tracked", auraType = "HARMFUL",
            displayType = "healthTint", onlyMine = true,
            spells = { 202, 102 }, sourceSpells = { [202] = 101 },
            healthTint = { match = "all", priority = 1, missing = {} },
        }
        settingsStore.types.enemyNPC.auras.elements["*"] = { specBMiss, specBAll }
        NP.DebuffTints.InvalidateCache()
        NP.BumpAppearanceGeneration()
        local pUnk = SpawnPlate("nameplateUnkOrig", {
            canAttack = true, reaction = 2, health = 500, maxHealth = 1000, name = "UnkOrigMob",
        })
        -- Now switch to Spec B (102->202, 101 unknown) without appearance-gen bump & recompile tints!
        E.ResolveTrackedSpellID = function(id) return id == 102 and 202 or id end
        E.TrackedSpellCandidates = function(id)
            if id == 102 then return { [102] = true, [202] = true } end
            return { [id] = true }
        end
        NP.DebuffTints.InvalidateCache()
        NP.DebuffTints.Apply(pUnk, { specBMiss, specBAll })
        local rUnkMiss, rUnkAll
        for _, r in ipairs(pUnk.npDebuffTints.rules) do
            if r.element == specBMiss then rUnkMiss = r
            elseif r.element == specBAll then rUnkAll = r end
        end
        assert(rUnkMiss and rUnkMiss.missing[1] and rUnkMiss.missing[1].ids[101] == true
            and rUnkMiss.missing[1].ids[202] == true,
            "Opus R11 #1: unknown origin 101 must retain stored aura 202 in missing set")
        assert(rUnkAll and #rUnkAll.active == 2
            and rUnkAll.active[1].candidates.includeSpellIDs[202] == true
            and rUnkAll.active[2].candidates.includeSpellIDs[202] == true,
            "Opus R11 #1: unknown origin 101 must retain stored aura 202 in match='all' slot")
        world.auras.nameplateUnkOrig = { { spellId = 202, auraInstanceID = 98, sourceUnit = "player" } }
        pUnk.npDebuffTints.events:GetScript("OnEvent")(
            pUnk.npDebuffTints.events, "UNIT_AURA", "nameplateUnkOrig", { isFullUpdate = true })
        assert(rUnkMiss.cover._shown == false and allActiveSlotsMatch(rUnkAll, world.auras.nameplateUnkOrig) == true,
            "Opus R11 #1: with aura 202 present, missing tint must stay OFF and match='all' must match")
        RemovePlate("nameplateUnkOrig")
        world.auras.nameplateUnkOrig = nil

        --   Case B (Astra R11 Spec #1): {355->300, 377->400} under 344->355, 355->377 (300, 400 unknown)
        --   missing rule for 355 MUST watch {300, 355} and suppress missing tint when 355 is present OR secret!
        E.ResolveTrackedSpellID = function(id)
            if id == 344 then return 355 end
            if id == 355 then return 377 end
            return id
        end
        E.TrackedSpellCandidates = function(id)
            if id == 344 then return { [344] = true, [355] = true } end
            if id == 355 then return { [355] = true, [377] = true } end
            return { [id] = true }
        end
        local chainMissEl = {
            id = "unk_chain_miss", enabled = true, mode = "tracked", auraType = "HARMFUL",
            displayType = "healthTint", onlyMine = true,
            spells = { 355, 377 }, sourceSpells = { [355] = 300, [377] = 400 },
            healthTint = { match = "any", priority = 2, missing = { [355] = true } },
        }
        settingsStore.types.enemyNPC.auras.elements["*"] = { chainMissEl }
        NP.DebuffTints.InvalidateCache()
        NP.BumpAppearanceGeneration()
        local pChMiss = SpawnPlate("nameplateChainMiss", {
            canAttack = true, reaction = 2, health = 500, maxHealth = 1000, name = "ChainMissMob",
        })
        local rChMiss = pChMiss.npDebuffTints.rules[1]
        assert(rChMiss and rChMiss.missing[1] and rChMiss.missing[1].ids[300] == true
            and rChMiss.missing[1].ids[355] == true,
            "Astra R11 #1: normalized chain 355->300 must retain aura 355 in missing rule")
        world.auras.nameplateChainMiss = { { spellId = 355, auraInstanceID = 99, sourceUnit = "player" } }
        pChMiss.npDebuffTints.events:GetScript("OnEvent")(
            pChMiss.npDebuffTints.events, "UNIT_AURA", "nameplateChainMiss", { isFullUpdate = true })
        assert(rChMiss.cover._shown == false,
            "Astra R11 #1: missing tint must stay OFF when aura 355 is present on target")
        world.auras.nameplateChainMiss = {}
        world.secrets.spellSecret[355] = true
        pChMiss.npDebuffTints.events:GetScript("OnEvent")(
            pChMiss.npDebuffTints.events, "UNIT_AURA", "nameplateChainMiss", { isFullUpdate = true })
        assert(rChMiss.cover._shown == false,
            "Astra R11 #1: missing tint must fail closed (OFF) when aura 355 is secret")
        world.secrets.spellSecret[355] = nil
        RemovePlate("nameplateChainMiss")
        world.auras.nameplateChainMiss = nil

        -- R13 (Astra R12 Standards High, Spec #1/#2/#3/#4, Opus R12 #1/#2/#3 & M6):
        --   (a) Astra R12 Standards High: Secret origins in Browse isSelected/onToggle & manual commit under LoadInstrumented!
        do
            local secEdEl = {
                id = "ed_secret_orig", mode = "tracked", spells = { 344 },
                sourceSpells = { [344] = SecretSentinel.MakeSecretSentinel("edSecOrig") },
                healthTint = { missing = {} },
            }
            E.ResolveTrackedSpellID = function(id) return id == 300 and 344 or id end
            addTrackedFn(fakeCtx, secEdEl)
            local okSel, selRes = pcall(capturedBrowseIsSelected, 300)
            assert(okSel and selRes == true, "instrumented editor Browse isSelected must guard secret origin: " .. tostring(selRes))
            local okMan, manErr = pcall(capturedManualCommit)
            assert(okMan, "instrumented editor manual commit must guard secret origin: " .. tostring(manErr))
            local okTog, togErr = pcall(capturedBrowseToggle, 300)
            assert(okTog and #secEdEl.spells == 0, "instrumented editor Browse toggle must guard secret origin: " .. tostring(togErr))
            -- Astra R13 #1a: Fresh element with stale secret sourceSpells[344] tested directly via Browse toggle
            -- (WITHOUT a prior manual commit clearing it!) must not throw `attempt to compare a secret value`!
            local freshSecTogEl = {
                id = "ed_secret_tog_fresh", mode = "tracked", spells = { 355 },
                sourceSpells = { [344] = SecretSentinel.MakeSecretSentinel("edSecFreshTog") },
                healthTint = { missing = {} },
            }
            E.ResolveTrackedSpellID = function(id) return id end
            addTrackedFn(fakeCtx, freshSecTogEl)
            local okFreshTog, freshTogErr = pcall(capturedBrowseToggle, 344)
            assert(okFreshTog and #freshSecTogEl.spells == 2,
                "Astra R13 #1a: instrumented Browse toggle with stale secret sourceSpells[344] must not throw: " .. tostring(freshTogErr))
            -- Astra R13 #1b: Resolver returning a secret value for viaOrig must not throw in ResolveTrackedSpellID wrapper!
            local secResEl = {
                id = "ed_secret_resolver", mode = "tracked", spells = { 344 },
                sourceSpells = { [344] = 300 },
                healthTint = { missing = {} },
            }
            E.ResolveTrackedSpellID = function(id)
                if id == 300 then return SecretSentinel.MakeSecretSentinel("secViaOrig") end
                return id
            end
            addTrackedFn(fakeCtx, secResEl)
            local okResSel, resSelErr = pcall(capturedBrowseIsSelected, 344)
            assert(okResSel and resSelErr == true,
                "Astra R13 #1b: instrumented ResolveTrackedSpellID returning secret must not throw on isSelected: " .. tostring(resSelErr))
            local okResMan, resManErr = pcall(capturedManualCommit)
            assert(okResMan and #secResEl.spells == 1 and secResEl.spells[1] == 344,
                "Astra R13 #1b: instrumented ResolveTrackedSpellID returning secret must not throw on manual commit: " .. tostring(resManErr))
            local okResTog, resTogErr = pcall(capturedBrowseToggle, 344)
            assert(okResTog and #secResEl.spells == 0,
                "Astra R13 #1b: instrumented ResolveTrackedSpellID returning secret must not throw on toggle: " .. tostring(resTogErr))
        end

        --   (b) Astra R12 Spec #1 + Opus R12 #3: Spec-swap raw entry colliding with saved-origin entry
        --       {202->101, 102} under Spec B (102->202, 101 unknown) MUST survive NormalizeElement / UI_SCALE_CHANGED!
        do
            E.ResolveTrackedSpellID = function(id) return id == 102 and 202 or id end
            local rawCollEl = {
                id = "r13_raw_coll", mode = "tracked", spells = { 202, 102 },
                sourceSpells = { [202] = 101 },
                onlyMineSpells = { [202] = true, [102] = false },
                healthTint = { missing = { [202] = true, [102] = true } },
            }
            E.NormalizeElement(rawCollEl)
            E.NormalizeElement(rawCollEl)
            assert(#rawCollEl.spells == 2 and rawCollEl.spells[1] == 202 and rawCollEl.spells[2] == 102
                and rawCollEl.sourceSpells and rawCollEl.sourceSpells[202] == 101
                and rawCollEl.onlyMineSpells[202] == true and rawCollEl.onlyMineSpells[102] == false
                and rawCollEl.healthTint.missing[202] == true and rawCollEl.healthTint.missing[102] == true,
                "Astra R12 #1 / Opus R12 #3: raw entry 102 resolving to 202 must NOT merge into 202->101 on NormalizeElement")
        end

        --   (c) Astra R12 Spec #2: RebaseTrackedSpells viaOrig collision protection!
        --       {344->300, 355->400} under 300->355 (400 unknown) + manual add 777 MUST keep {344, 355, 777}!
        do
            E.ResolveTrackedSpellID = function(id) return id == 300 and 355 or id end
            local viaCollEl = {
                id = "r13_via_coll", mode = "tracked", spells = { 344, 355 },
                sourceSpells = { [344] = 300, [355] = 400 },
                onlyMineSpells = { [344] = true, [355] = false },
                healthTint = { missing = { [344] = true } },
            }
            addTrackedFn(fakeCtx, viaCollEl)
            fakeCtx._trackedMapViews[viaCollEl][777] = true
            capturedManualCommit()
            assert(#viaCollEl.spells == 3 and viaCollEl.spells[1] == 344 and viaCollEl.spells[2] == 355
                and viaCollEl.spells[3] == 777
                and viaCollEl.sourceSpells and viaCollEl.sourceSpells[344] == 300 and viaCollEl.sourceSpells[355] == 400
                and viaCollEl.onlyMineSpells[344] == true and viaCollEl.onlyMineSpells[355] == false
                and viaCollEl.healthTint.missing[344] == true,
                "Astra R12 #2: RebaseTrackedSpells must hold back viaOrig 344->300 when target 355 belongs to origin 400")
        end

        --   (d) Astra R12 Spec #3: Cyclic aliases 344 <-> 355 with unknown origin 300 MUST stay stable (no oscillation)!
        do
            E.ResolveTrackedSpellID = function(id)
                if id == 344 then return 355 end
                if id == 355 then return 344 end
                return id
            end
            local cycEl = {
                id = "r13_cyclic", mode = "tracked", spells = { 344 },
                sourceSpells = { [344] = 300 },
                healthTint = { missing = { [344] = true } },
            }
            for step = 1, 5 do
                E.NormalizeElement(cycEl)
                assert(#cycEl.spells == 1 and cycEl.spells[1] == 344
                    and cycEl.sourceSpells and cycEl.sourceSpells[344] == 300,
                    "Astra R12 #3: cyclic alias 344<->355 with unknown origin must stay 344 on step " .. step)
            end
            addTrackedFn(fakeCtx, cycEl)
            capturedManualCommit()
            assert(#cycEl.spells == 1 and cycEl.spells[1] == 344
                and cycEl.sourceSpells and cycEl.sourceSpells[344] == 300,
                "Astra R12 #3: RebaseTrackedSpells must keep cyclic alias 344<->355 stable")
        end

        --   (e) Astra R12 Spec #4: NormalizeAuraSounds preserves auraSounds[344] for known-origin chain 300->344->377!
        do
            E.ResolveTrackedSpellID = function(id)
                if id == 300 then return 344 end
                if id == 344 then return 377 end
                return id
            end
            local sndEl = {
                id = "r13_snd", mode = "tracked", spells = { 344 },
                sourceSpells = { [344] = 300 },
                auraSounds = { [344] = { added = "Bell" }, [999] = { added = "PruneMe" } },
                healthTint = { missing = {} },
            }
            E.NormalizeElement(sndEl)
            local normSnd = E.NormalizeAuraSounds(sndEl)
            assert(normSnd and normSnd[344] and normSnd[344].added == "Bell" and normSnd[377] == nil and normSnd[999] == nil,
                "Astra R12 #4: NormalizeAuraSounds must preserve 344 for 300->344->377 and prune unrelated 999")
            -- Also verify sound keyed by raw origin 300 migrates cleanly to 344!
            local sndOrigEl = {
                id = "r13_snd_orig", mode = "tracked", spells = { 344 },
                sourceSpells = { [344] = 300 },
                auraSounds = { [300] = { added = "FromOrig" } },
                healthTint = { missing = {} },
            }
            local normOrigSnd = E.NormalizeAuraSounds(sndOrigEl)
            assert(normOrigSnd and normOrigSnd[344] and normOrigSnd[344].added == "FromOrig",
                "Astra R12 #4: NormalizeAuraSounds must migrate raw origin sound key 300 -> 344")
        end

        --   (f) Opus R12 #1: 3-entry chain {355->300, 377->400, 399->500} under 344->355->377->399 through
        --       real editor RebaseTrackedSpells in BOTH orders (pins fixed-point passChanged = true)!
        do
            E.ResolveTrackedSpellID = function(id)
                if id == 344 then return 355 end
                if id == 355 then return 377 end
                if id == 377 then return 399 end
                return id
            end
            for _, ord in ipairs({ { 355, 377, 399 }, { 399, 377, 355 } }) do
                local ed3El = {
                    id = "r13_ed_3chain", mode = "tracked", spells = { ord[1], ord[2], ord[3] },
                    sourceSpells = { [355] = 300, [377] = 400, [399] = 500 },
                    healthTint = { missing = {} },
                }
                addTrackedFn(fakeCtx, ed3El)
                capturedManualCommit()
                local s = {}
                for _, id in ipairs(ed3El.spells) do s[id] = true end
                assert(#ed3El.spells == 3 and s[355] and s[377] and s[399]
                    and ed3El.sourceSpells[355] == 300 and ed3El.sourceSpells[377] == 400 and ed3El.sourceSpells[399] == 500,
                    "Opus R12 #1: editor RebaseTrackedSpells 3-entry chain must keep all 3 entries and origins in both orders")
            end
        end

        --   (g) Opus R12 #2: 2-entry mutual collision {1->11, 2->12} both resolving to 101 in BOTH orders
        --       (pins non-in-place hold-back commit in NormalizeElement)!
        do
            E.ResolveTrackedSpellID = function(id)
                if id == 1 or id == 2 then return 101 end
                return id
            end
            for _, ord in ipairs({ { 1, 2 }, { 2, 1 } }) do
                local mutCollEl = {
                    id = "r13_mut_coll", mode = "tracked", spells = { ord[1], ord[2] },
                    sourceSpells = { [1] = 11, [2] = 12 },
                    healthTint = { missing = {} },
                }
                E.NormalizeElement(mutCollEl)
                assert(#mutCollEl.spells == 2 and mutCollEl.spells[1] == ord[1] and mutCollEl.spells[2] == ord[2]
                    and mutCollEl.sourceSpells[1] == 11 and mutCollEl.sourceSpells[2] == 12,
                    "Opus R12 #2: 2-entry mutual collision must hold BOTH back identically in both input orders")
            end
            -- Opus R13 D18: Editor RebaseTrackedSpells 2-entry mutual collision {1->11, 2->12} both resolving to 101
            -- MUST hold BOTH back (kills in-place hold-back mutation in editor)!
            local edMutCollEl = {
                id = "r14_ed_mut_coll", mode = "tracked", spells = { 1, 2 },
                sourceSpells = { [1] = 11, [2] = 12 },
                healthTint = { missing = {} },
            }
            addTrackedFn(fakeCtx, edMutCollEl)
            capturedManualCommit()
            assert(#edMutCollEl.spells == 2 and edMutCollEl.spells[1] == 1 and edMutCollEl.spells[2] == 2
                and edMutCollEl.sourceSpells[1] == 11 and edMutCollEl.sourceSpells[2] == 12,
                "Opus R13 D18: editor 2-entry mutual collision must hold BOTH back cleanly")
        end

        --   (g2) R14 (Opus R13 #1/#2/#3/#4 + Astra R13 #2/#3/#4/#5/#6):
        do
            -- (1) Opus R13 #1 (P2 & P3) + C2 + Astra R13 #6: Two currently-aliasing spells (300->344, 400->344)
            --     WITHOUT stale claims MUST deduplicate to {344->300} across editor manual add, new commit,
            --     core NormalizeElement, and NewTrackedElement (matching base/R12 and Browse)!
            E.ResolveTrackedSpellID = function(id)
                if id == 300 or id == 400 then return 344 end
                if id == 101 or id == 102 then return 202 end
                return id
            end
            -- Opus P2: {344->300} + manually add 400 -> {344->300}
            local p2El = {
                id = "r14_p2", mode = "tracked", spells = { 344 },
                sourceSpells = { [344] = 300 },
                healthTint = { missing = {} },
            }
            addTrackedFn(fakeCtx, p2El)
            fakeCtx._trackedMapViews[p2El][400] = true
            capturedManualCommit()
            assert(#p2El.spells == 1 and p2El.spells[1] == 344 and p2El.sourceSpells and p2El.sourceSpells[344] == 300,
                "Opus R13 #1 P2: adding 400 (->344) to valid current {344->300} must deduplicate to {344->300}")
            -- Opus P3: new element typing 300 & 400 in one commit -> {344->300}
            local p3El = { id = "r14_p3", mode = "tracked", spells = {}, healthTint = { missing = {} } }
            addTrackedFn(fakeCtx, p3El)
            fakeCtx._trackedMapViews[p3El][300] = true
            fakeCtx._trackedMapViews[p3El][400] = true
            capturedManualCommit()
            assert(#p3El.spells == 1 and p3El.spells[1] == 344 and p3El.sourceSpells and p3El.sourceSpells[344] == 300,
                "Opus R13 #1 P3: typing {300, 400} both resolving to 344 must deduplicate to {344->300}")
            -- Opus C2: raw {300, 344}, raw {300, 400}, and valid-claim {344->300, 400} in core NormalizeElement
            -- do NOT hold back current aliases (only stale/foreign claims hold back)!
            local c2El = { id = "r14_c2", mode = "tracked", spells = { 300, 344 }, healthTint = { missing = {} } }
            E.NormalizeElement(c2El)
            assert(#c2El.spells == 2 and c2El.spells[1] == 344 and c2El.spells[2] == 344
                and c2El.sourceSpells and c2El.sourceSpells[344] == 300,
                "Opus R13 C2: core NormalizeElement on raw {300, 344} must resolve 300->344 without holding back")
            local c2PairEl = { id = "r14_c2_pair", mode = "tracked", spells = { 300, 400 }, healthTint = { missing = {} } }
            E.NormalizeElement(c2PairEl)
            assert(#c2PairEl.spells == 2 and c2PairEl.spells[1] == 344 and c2PairEl.spells[2] == 344,
                "Opus R13 #1: core NormalizeElement on raw {300, 400} (->344) must resolve both without holding back")
            local c2ValidEl = {
                id = "r14_c2_valid", mode = "tracked", spells = { 344, 400 },
                sourceSpells = { [344] = 300 },
                healthTint = { missing = {} },
            }
            E.NormalizeElement(c2ValidEl)
            assert(#c2ValidEl.spells == 2 and c2ValidEl.spells[1] == 344 and c2ValidEl.spells[2] == 344,
                "Opus R13 #1: core NormalizeElement on valid-claim {344->300, 400} must resolve 400->344")
            -- Astra R13 #6: NewTrackedElement({101, 102}) deduplicates to {202} preserving first origin 101 (no {202, 202})
            local nteEl = E.NewTrackedElement({ 101, 102 }, "icon")
            assert(#nteEl.spells == 1 and nteEl.spells[1] == 202 and nteEl.sourceSpells and nteEl.sourceSpells[202] == 101,
                "Astra R13 #6: NewTrackedElement({101, 102}) resolving to 202 must save deduplicated {202} with origin 101")

            -- (2) Opus R13 D11: Editor spec-swap raw collision {202->101} under 102->202 (101 unknown) + add 102, 777
            --     MUST hold back 102 (because partner 202->101 has a STALE claim!) -> {102, 202->101, 777}!
            E.ResolveTrackedSpellID = function(id) return id == 102 and 202 or id end
            local d11El = {
                id = "r14_d11", mode = "tracked", spells = { 202 },
                sourceSpells = { [202] = 101 },
                healthTint = { missing = {} },
            }
            addTrackedFn(fakeCtx, d11El)
            fakeCtx._trackedMapViews[d11El][102] = true
            fakeCtx._trackedMapViews[d11El][777] = true
            capturedManualCommit()
            assert(#d11El.spells == 3 and d11El.spells[1] == 102 and d11El.spells[2] == 202 and d11El.spells[3] == 777
                and d11El.sourceSpells and d11El.sourceSpells[202] == 101,
                "Opus R13 D11: editor manual add of 102 colliding with stale {202->101} must keep {102, 202, 777}")

            -- (3) Astra R13 #2: Manual entry {344->300} + add 102 under 300->344, 102->300 MUST keep {300->102, 344->300}!
            E.ResolveTrackedSpellID = function(id)
                if id == 300 then return 344 end
                if id == 102 then return 300 end
                return id
            end
            local a2El = {
                id = "r14_astra2", mode = "tracked", spells = { 344 },
                sourceSpells = { [344] = 300 },
                healthTint = { missing = {} },
            }
            addTrackedFn(fakeCtx, a2El)
            fakeCtx._trackedMapViews[a2El][102] = true
            capturedManualCommit()
            assert(#a2El.spells == 2 and a2El.spells[1] == 300 and a2El.spells[2] == 344
                and a2El.sourceSpells and a2El.sourceSpells[300] == 102 and a2El.sourceSpells[344] == 300
                and capturedBrowseIsSelected(102) == true,
                "Astra R13 #2: manual add 102 (->300) alongside {344->300} must produce {300->102, 344->300}")
            -- Off-spec variant: 300 is stale (300->300) so originToStored[300]=344 IS populated;
            -- adding 102 (->300) MUST look up originToStored[sid=102] (nil), NOT originToStored[resolved=300] (=344)!
            E.ResolveTrackedSpellID = function(id) return id == 102 and 300 or id end
            local a2OffEl = {
                id = "r14_astra2_off", mode = "tracked", spells = { 344 },
                sourceSpells = { [344] = 300 },
                healthTint = { missing = {} },
            }
            addTrackedFn(fakeCtx, a2OffEl)
            fakeCtx._trackedMapViews[a2OffEl][102] = true
            capturedManualCommit()
            assert(#a2OffEl.spells == 2 and a2OffEl.spells[1] == 300 and a2OffEl.spells[2] == 344
                and a2OffEl.sourceSpells and a2OffEl.sourceSpells[300] == 102 and a2OffEl.sourceSpells[344] == 300,
                "Astra R13 #2 off-spec: manual add 102 (->300) alongside stale {344->300} must produce {300->102, 344->300}")

            -- (4) Astra R13 #3 + Opus R13 D13: {344->300, 355->400} under 300->355, 500->344 (400 unknown):
            --     (a) Browse toggle ON 500 retains all three {344->300, 355->400, 500} (and survives NormalizeElement & Rebase)!
            --     (b) Manually retyping raw origin 300 merges into held-back 344->300 without losing 344 (Opus D13)!
            E.ResolveTrackedSpellID = function(id)
                if id == 300 then return 355 end
                if id == 500 then return 344 end
                return id
            end
            local a3El = {
                id = "r14_astra3", mode = "tracked", spells = { 344, 355 },
                sourceSpells = { [344] = 300, [355] = 400 },
                healthTint = { missing = {} },
            }
            addTrackedFn(fakeCtx, a3El)
            assert(capturedBrowseIsSelected(500) == false, "precondition: 500 not selected before Browse toggle")
            capturedBrowseToggle(500)
            assert(#a3El.spells == 3 and a3El.spells[1] == 344 and a3El.spells[2] == 355 and a3El.spells[3] == 500
                and a3El.sourceSpells and a3El.sourceSpells[344] == 300 and a3El.sourceSpells[355] == 400
                and capturedBrowseIsSelected(500) == true,
                "Astra R13 #3: Browse toggle 500 with occupied held-back 344 must preserve raw addition {344, 355, 500}")
            E.NormalizeElement(a3El)
            capturedManualCommit()
            assert(#a3El.spells == 3 and a3El.spells[1] == 344 and a3El.spells[2] == 355 and a3El.spells[3] == 500,
                "Astra R13 #3: {344->300, 355->400, 500} must stay stable across NormalizeElement and RebaseTrackedSpells")
            -- Opus D13: Retyping raw origin 300 merges into held-back 344->300 (does not drop 344 or duplicate 300)!
            fakeCtx._trackedMapViews[a3El][300] = true
            capturedManualCommit()
            assert(#a3El.spells == 3 and a3El.spells[1] == 344 and a3El.spells[2] == 355 and a3El.spells[3] == 500
                and a3El.sourceSpells[344] == 300 and a3El.sourceSpells[355] == 400,
                "Opus R13 D13: retyping raw origin 300 must merge into held-back 344->300 without losing 344")

            -- (5) Astra R13 #4 + Opus R13 D14/D15: Editor auraSounds preserves origin keys, string keys, AND overlapping remaps!
            E.ResolveTrackedSpellID = function(id) return id == 300 and 344 or id end
            local a4OrigEl = {
                id = "r14_astra4_orig", mode = "tracked", spells = { 344 },
                sourceSpells = { [344] = 300 },
                auraSounds = { [300] = { added = "Bell" } },
                healthTint = { missing = {} },
            }
            addTrackedFn(fakeCtx, a4OrigEl)
            fakeCtx._trackedMapViews[a4OrigEl][777] = true
            capturedManualCommit()
            assert(a4OrigEl.auraSounds and a4OrigEl.auraSounds[344] and a4OrigEl.auraSounds[344].added == "Bell",
                "Astra R13 #4: editor manual edit must preserve origin-keyed auraSounds[300] -> [344]")
            -- Off-spec unknown origin 300 in editor auraSounds (pins origToTracked fallback directly!)
            E.ResolveTrackedSpellID = function(id) return id end
            local a4UnkEl = {
                id = "r14_astra4_unk_orig", mode = "tracked", spells = { 344 },
                sourceSpells = { [344] = 300 },
                auraSounds = { [300] = { added = "OffSpecEdBell" } },
                healthTint = { missing = {} },
            }
            addTrackedFn(fakeCtx, a4UnkEl)
            fakeCtx._trackedMapViews[a4UnkEl][777] = true
            capturedManualCommit()
            assert(a4UnkEl.auraSounds and a4UnkEl.auraSounds[344] and a4UnkEl.auraSounds[344].added == "OffSpecEdBell",
                "Astra R13 #4: editor manual edit must preserve unknown-origin auraSounds[300] -> [344] via origToTracked")
            E.ResolveTrackedSpellID = function(id) return id == 300 and 344 or id end
            local a4StrEl = {
                id = "r14_astra4_str", mode = "tracked", spells = { 344 },
                auraSounds = { ["344"] = { added = "StrBell" } },
                healthTint = { missing = {} },
            }
            addTrackedFn(fakeCtx, a4StrEl)
            fakeCtx._trackedMapViews[a4StrEl][777] = true
            capturedManualCommit()
            assert(a4StrEl.auraSounds and a4StrEl.auraSounds[344] and a4StrEl.auraSounds[344].added == "StrBell",
                "Astra R13 #4: editor manual edit must preserve string-keyed auraSounds['344'] -> [344]")
            -- Opus D14/D15: Editor overlapping sound remap 344->355->377!
            E.ResolveTrackedSpellID = function(id)
                if id == 344 then return 355 end
                if id == 355 then return 377 end
                return id
            end
            local d14El = {
                id = "r14_d14_ed_snd", mode = "tracked", spells = { 344, 355 },
                auraSounds = { [344] = { added = "Bell" }, [355] = { added = "Horn" } },
                healthTint = { missing = {} },
            }
            addTrackedFn(fakeCtx, d14El)
            capturedManualCommit()
            assert(d14El.auraSounds and d14El.auraSounds[355] and d14El.auraSounds[355].added == "Bell"
                and d14El.auraSounds[377] and d14El.auraSounds[377].added == "Horn",
                "Opus R13 D14/D15: editor RebaseTrackedSpells must migrate overlapping auraSounds 344->355, 355->377")

            -- (6) Astra R13 #5 + Opus R13 #3 (core NormalizeElement + 1-arg NormalizeAuraSounds overlapping remap)
            --     AND Opus R13 C7 (sourceToTracked when origin 300 is UNKNOWN)!
            local a5OrigSounds = { [344] = { added = "Bell" }, [355] = { added = "Horn" } }
            local a5El = {
                id = "r14_astra5_core_snd", mode = "tracked", spells = { 344, 355 },
                auraSounds = a5OrigSounds,
                healthTint = { missing = {} },
            }
            E.NormalizeElement(a5El)
            assert(a5El.auraSounds == a5OrigSounds and a5El.auraSounds[344] ~= nil,
                "NormalizeElement must leave auraSounds untouched at render/seed time")
            local a5Snd = E.NormalizeAuraSounds(a5El) -- production 1-arg call (aura_displays.lua:918)
            assert(a5El.spells[1] == 355 and a5El.spells[2] == 377
                and a5Snd and a5Snd[355] and a5Snd[355].added == "Bell"
                and a5Snd[377] and a5Snd[377].added == "Horn" and a5Snd[344] == nil,
                "Astra R13 #5: NormalizeElement + 1-arg NormalizeAuraSounds must produce {355=Bell, 377=Horn}")
            local a5Snd2 = E.NormalizeAuraSounds(a5El) -- idempotency on 2nd call
            assert(a5Snd2 and a5Snd2[355] and a5Snd2[355].added == "Bell"
                and a5Snd2[377] and a5Snd2[377].added == "Horn",
                "Astra R13 #5 idempotency: second NormalizeAuraSounds call must preserve {355=Bell, 377=Horn}")
            -- Also verify NormalizeElement -> editor manual edit (without intermediate NormalizeAuraSounds)
            local a5EdEl = {
                id = "r14_astra5_ed", mode = "tracked", spells = { 344, 355 },
                auraSounds = { [344] = { added = "Bell" }, [355] = { added = "Horn" } },
                healthTint = { missing = {} },
            }
            E.NormalizeElement(a5EdEl)
            addTrackedFn(fakeCtx, a5EdEl)
            fakeCtx._trackedMapViews[a5EdEl][777] = true
            capturedManualCommit()
            assert(a5EdEl.auraSounds and a5EdEl.auraSounds[355] and a5EdEl.auraSounds[355].added == "Bell"
                and a5EdEl.auraSounds[377] and a5EdEl.auraSounds[377].added == "Horn",
                "Astra R13 #5 editor: NormalizeElement -> manual edit must preserve {355=Bell, 377=Horn}")
            -- Opus C7: sourceToTracked when saved origin 300 is UNKNOWN in current catalog!
            E.ResolveTrackedSpellID = function(id) return id end
            local c7El = {
                id = "r14_c7_unk_orig_snd", mode = "tracked", spells = { 344 },
                sourceSpells = { [344] = 300 },
                auraSounds = { [300] = { added = "OffSpecBell" } },
                healthTint = { missing = {} },
            }
            local c7Snd = E.NormalizeAuraSounds(c7El)
            assert(c7Snd and c7Snd[344] and c7Snd[344].added == "OffSpecBell",
                "Opus R13 C7: NormalizeAuraSounds must migrate unknown-origin sound key 300 -> 344 via sourceToTracked")

            -- (7) Opus R13 C5: Core cycle-detection loop re-entrancy guard!
            local cycReenterFired = false
            local cycReenterEl = {
                id = "r14_c5_reenter", mode = "tracked", spells = { 344 },
                sourceSpells = { [344] = 300 },
                healthTint = { missing = {} },
            }
            E.ResolveTrackedSpellID = function(id)
                if id == 344 then return 355 end
                if id == 355 then
                    if not cycReenterFired then
                        cycReenterFired = true
                        -- Simulate lazy CDM rebuild re-entering NormalizeElement with updated catalog (344->366)
                        E.ResolveTrackedSpellID = function(x) return x == 344 and 366 or x end
                        E.NormalizeElement(cycReenterEl)
                    end
                    return 344
                end
                return id
            end
            E.NormalizeElement(cycReenterEl)
            assert(cycReenterFired and cycReenterEl.spells[1] == 366,
                "Opus R13 C5: re-entrancy inside cycle-detection loop must retry against freshly normalized state (got "
                    .. tostring(cycReenterEl.spells[1]) .. ")")
        end

        --   (h) Opus R12 M6 + Astra R12 secondary linked-aura ownership: _auraIDsForSpell 2nd element (345)
        --       not equal to _abilityToAura[400] (344) MUST report IsAuraOwnedByOtherSpell(345) == true!
        do
            local savedRebM6 = ns.CDMCatalog.RebuildBlizzardCatalogMaps
            ns.CDMCatalog.RebuildBlizzardCatalogMaps = function(s2c, inCd, inAu, ab2au, auForS)
                s2c[300], inAu[300], ab2au[300], auForS[300] = 9101, true, 355, { 355 }
                s2c[400], inAu[400], ab2au[400], auForS[400] = 9102, true, 344, { 344, 345 }
                local _ = inCd
                return true
            end
            cdmOnEvent(cdmEventFrame, "COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED")
            assert(ns.CDMSpellData:IsAuraOwnedByOtherSpell(345) == true,
                "Opus M6: secondary linked aura 345 in _auraIDsForSpell[400] must be recognized as owned by other spell 400")
            assert(ns.CDMSpellData:IsAuraOwnedByOtherSpell(400) == false,
                "Opus M6: an ability no cooldown lists as an aura is not owned by another spell")
            ns.CDMCatalog.RebuildBlizzardCatalogMaps = savedRebM6
            cdmOnEvent(cdmEventFrame, "COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED")
        end

        E.TrackedSpellCandidates = savedCandForSwap
        NP.DebuffTints.InvalidateCache()

        E.ResolveTrackedSpellID = function(id)
            if id == 344 then return 355 end
            if id == 355 then return 344 end
            return id
        end
        -- (1) Simultaneous swap from raw spells (no prior unknown origins): swaps cleanly and pass 2 is idempotent!
        local normSwapEl = {
            id = "norm_overlap_swap", mode = "tracked", spells = { 344, 355 },
            onlyMineSpells = { [344] = true, [355] = false },
            healthTint = { match = "any", priority = 1, missing = { [344] = true, [355] = true } },
        }
        E.NormalizeElement(normSwapEl)
        E.NormalizeElement(normSwapEl)
        assert(#normSwapEl.spells == 2 and normSwapEl.spells[1] == 355 and normSwapEl.spells[2] == 344
            and normSwapEl.sourceSpells and normSwapEl.sourceSpells[355] == 344 and normSwapEl.sourceSpells[344] == 355
            and normSwapEl.healthTint.missing[355] == true and normSwapEl.healthTint.missing[344] == true
            and normSwapEl.onlyMineSpells[355] == true and normSwapEl.onlyMineSpells[344] == false,
            "NormalizeElement overlapping swap 344<->355 must preserve BOTH origins, missing, and onlyMine idempotently")
        -- (2) Astra R12 #3: Cyclic 344<->355 WITH unknown origins {300, 400} must stay stable across repeated refreshes!
        local normCycPairEl = {
            id = "norm_cyc_pair", mode = "tracked", spells = { 344, 355 },
            sourceSpells = { [344] = 300, [355] = 400 },
            onlyMineSpells = { [344] = true, [355] = false },
            healthTint = { match = "any", priority = 1, missing = { [344] = true, [355] = true } },
        }
        for step = 1, 5 do
            E.NormalizeElement(normCycPairEl)
            assert(#normCycPairEl.spells == 2 and normCycPairEl.spells[1] == 344 and normCycPairEl.spells[2] == 355
                and normCycPairEl.sourceSpells[344] == 300 and normCycPairEl.sourceSpells[355] == 400
                and normCycPairEl.onlyMineSpells[344] == true and normCycPairEl.onlyMineSpells[355] == false,
                "Astra R12 #3: cyclic 344<->355 with unknown origins must not oscillate on pass " .. step)
        end

        --   (i) R15 (Astra R14 #1–#6 + Standards + Opus R14 Blocking A1/A2 + Nits):
        ;(function()
            local function deepCopyLocal(v)
                if type(v) ~= "table" then return v end
                local out = {}
                for k, val in pairs(v) do out[k] = deepCopyLocal(val) end
                return out
            end

            -- 1. Astra R14 #1 + Astra R15 #1 (Blocking): Unknown saved origin 300 on stored 344 MUST watch direct
            --    linked aliases {355, 366} BOTH before AND after BumpAppearanceGeneration() + ApplyAppearance()!
            do
                E.ResolveTrackedSpellID = origResolveForSwap
                local savedRebA1 = ns.CDMCatalog.RebuildBlizzardCatalogMaps
                local savedSecFn = C_Secrets.ShouldSpellAuraBeSecret
                local secChecks = {}
                local secret355 = false
                C_Secrets.ShouldSpellAuraBeSecret = function(id)
                    secChecks[id] = (secChecks[id] or 0) + 1
                    if id == 355 then return secret355 end
                    return false
                end
                ns.CDMCatalog.RebuildBlizzardCatalogMaps = function(s2c, inCd, inAu, ab2au, auForS)
                    s2c[300], inAu[300], ab2au[300], auForS[300] = 9201, true, 344, { 344 }
                    local _ = inCd
                    return true
                end
                cdmOnEvent(cdmEventFrame, "COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED")
                local a1Tint = {
                    id = "r15_a1_tint", enabled = true, mode = "tracked", auraType = "HARMFUL",
                    displayType = "healthTint", onlyMine = true, spells = { 344 },
                    sourceSpells = { [344] = 300 },
                    healthTint = { match = "any", priority = 1, missing = { [344] = true } },
                }
                settingsStore.types.enemyNPC.auras.elements["*"] = { a1Tint }
                NP.BumpAppearanceGeneration()
                local pA1 = SpawnPlate("nameplateR15A1", {
                    canAttack = true, reaction = 2, health = 500, maxHealth = 1000, name = "A1Mob",
                })
                local evA1 = pA1.npDebuffTints.events
                -- Rebuild catalog with ONLY 344 -> {355, 366} (origin 300 is now unknown!)
                local secret366 = false
                C_Secrets.ShouldSpellAuraBeSecret = function(id)
                    secChecks[id] = (secChecks[id] or 0) + 1
                    if id == 355 then return secret355 end
                    if id == 366 then return secret366 end
                    return false
                end
                ns.CDMCatalog.RebuildBlizzardCatalogMaps = function(s2c, inCd, inAu, ab2au, auForS)
                    s2c[344], inAu[344], ab2au[344], auForS[344] = 9202, true, 355, { 355, 366 }
                    -- Opus R16 #1 (M1/M3): add an unrelated second owner 777->355 (distinct cooldownID & aura set)
                    -- so the CDM owner-family fallback rejects multi-family ambiguity and ONLY aliasSourcesByElement
                    -- keeps {344, 355, 366} watched in-session!
                    s2c[777], inAu[777], ab2au[777], auForS[777] = 9203, true, 355, { 355 }
                    local _ = inCd
                    return true
                end
                secChecks = {}
                cdmOnEvent(cdmEventFrame, "COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED")
                -- (a) Present aura 355 satisfies missing rule -> cover OFF
                world.auras.nameplateR15A1 = { { spellId = 355, auraInstanceID = 901, sourceUnit = "player" } }
                evA1:GetScript("OnEvent")(evA1, "UNIT_AURA", "nameplateR15A1", { isFullUpdate = true })
                assert(pA1.npDebuffTints.rules[1].cover._shown == false,
                    "Astra R14 #1: present direct alias 355 must satisfy missing tint when saved origin 300 is unknown")
                -- (b) Secret aura 355 (absent from visible list) -> secrecy predicate called for 355 & cover stays OFF!
                world.auras.nameplateR15A1 = {}
                secret355 = true
                secChecks = {}
                evA1:GetScript("OnEvent")(evA1, "UNIT_AURA", "nameplateR15A1", { isFullUpdate = true })
                assert((secChecks[355] or 0) > 0 and pA1.npDebuffTints.rules[1].cover._shown == false,
                    "Astra R14 #1: secret direct alias 355 must be secrecy-checked (" .. tostring(secChecks[355])
                        .. ") and keep missing tint OFF")
                -- (c) Non-secret absent aura 355 -> missing cover turns ON!
                secret355 = false
                evA1:GetScript("OnEvent")(evA1, "UNIT_AURA", "nameplateR15A1", { isFullUpdate = true })
                assert(pA1.npDebuffTints.rules[1].cover._shown == true,
                    "Astra R14 #1: non-secret absent 355 must activate missing tint")
                -- (d) Astra R15 #1 (Blocking): After BumpAppearanceGeneration() + ApplyAppearance() triggers
                --     NormalizeElement (rewriting 344 -> 355 while keeping origin 300), linked aliases 344 and 366
                --     MUST remain watched and secrecy-checked!
                NP.BumpAppearanceGeneration()
                NP.Auras.ApplyAppearance(pA1)
                assert(a1Tint.spells[1] == 355 and a1Tint.sourceSpells and a1Tint.sourceSpells[355] == 300,
                    "precondition R15 #1: appearance refresh normalized 344->355 preserving origin 300")
                world.auras.nameplateR15A1 = { { spellId = 366, auraInstanceID = 902, sourceUnit = "player" } }
                evA1:GetScript("OnEvent")(evA1, "UNIT_AURA", "nameplateR15A1", { isFullUpdate = true })
                assert(pA1.npDebuffTints.rules[1].cover._shown == false,
                    "Astra R15 #1: present sibling alias 366 must satisfy missing tint AFTER appearance refresh")
                world.auras.nameplateR15A1 = { { spellId = 344, auraInstanceID = 903, sourceUnit = "player" } }
                evA1:GetScript("OnEvent")(evA1, "UNIT_AURA", "nameplateR15A1", { isFullUpdate = true })
                assert(pA1.npDebuffTints.rules[1].cover._shown == false,
                    "Astra R15 #1: present remapped alias 344 must satisfy missing tint AFTER appearance refresh")
                world.auras.nameplateR15A1 = {}
                secret366 = true
                secChecks = {}
                evA1:GetScript("OnEvent")(evA1, "UNIT_AURA", "nameplateR15A1", { isFullUpdate = true })
                assert((secChecks[366] or 0) > 0 and pA1.npDebuffTints.rules[1].cover._shown == false,
                    "Astra R15 #1: secret sibling alias 366 must be secrecy-checked (" .. tostring(secChecks[366])
                        .. ") and keep missing tint OFF after appearance refresh")
                -- Astra R16 #1 (Blocking): Real CDM entry with spellID=344, overrideSpellID=345, linkedSpellIDs={355,366}
                -- produces TWO owners {344, 345} belonging to the SAME ability family (cdID=9202, auraIDs={355,366}).
                -- Both a fresh DeepCopy (simulating /reload) AND a manual editor RebaseTrackedSpells MUST keep 366 watched!
                ns.CDMCatalog.RebuildBlizzardCatalogMaps = function(s2c, inCd, inAu, ab2au, auForS)
                    s2c[344], inAu[344], ab2au[344], auForS[344] = 9202, true, 355, { 355, 366 }
                    s2c[345], inAu[345], ab2au[345], auForS[345] = 9202, true, 355, { 355, 366 }
                    s2c[355], inAu[355] = 9202, true
                    s2c[366], inAu[366] = 9202, true
                    local _ = inCd
                    return true
                end
                cdmOnEvent(cdmEventFrame, "COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED")
                local copyA1Tint = deepCopyLocal(a1Tint)
                settingsStore.types.enemyNPC.auras.elements["*"] = { copyA1Tint }
                NP.BumpAppearanceGeneration()
                NP.Auras.ApplyAppearance(pA1)
                world.auras.nameplateR15A1 = { { spellId = 366, auraInstanceID = 904, sourceUnit = "player" } }
                evA1:GetScript("OnEvent")(evA1, "UNIT_AURA", "nameplateR15A1", { isFullUpdate = true })
                assert(pA1.npDebuffTints.rules[1].cover._shown == false,
                    "Astra R16 #1: DeepCopy with same-family owners {344,345} must watch present sibling alias 366")
                world.auras.nameplateR15A1 = {}
                secret366 = true
                secChecks = {}
                evA1:GetScript("OnEvent")(evA1, "UNIT_AURA", "nameplateR15A1", { isFullUpdate = true })
                assert((secChecks[366] or 0) > 0 and pA1.npDebuffTints.rules[1].cover._shown == false,
                    "Astra R16 #1: DeepCopy with same-family owners {344,345} must secrecy-check 366 (" .. tostring(secChecks[366]) .. ")")
                -- Manual RebaseTrackedSpells on a1Tint must ALSO keep 366 watched & secrecy-checked,
                -- AND (Astra R17 #1 Blocking) live alias history for 344 must NOT bypass same-family
                -- discovery for 345, nor drop 366 if 344 later disappears while 345 keeps {355,366}!
                addTrackedFn(fakeCtx, a1Tint)
                capturedManualCommit()
                settingsStore.types.enemyNPC.auras.elements["*"] = { a1Tint }
                NP.BumpAppearanceGeneration()
                NP.Auras.ApplyAppearance(pA1)
                secChecks = {}
                evA1:GetScript("OnEvent")(evA1, "UNIT_AURA", "nameplateR15A1", { isFullUpdate = true })
                assert((secChecks[366] or 0) > 0 and pA1.npDebuffTints.rules[1].cover._shown == false,
                    "Astra R16 #1: manual rebase with same-family owners {344,345} must secrecy-check 366")
                secret366 = false
                -- Astra R17 #1: present 345 must satisfy missing tint even when live aliasSources={344} exists!
                world.auras.nameplateR15A1 = { { spellId = 345, auraInstanceID = 906, sourceUnit = "player" } }
                evA1:GetScript("OnEvent")(evA1, "UNIT_AURA", "nameplateR15A1", { isFullUpdate = true })
                assert(pA1.npDebuffTints.rules[1].cover._shown == false,
                    "Astra R17 #1: live alias history {344} must NOT bypass same-family owner 345")
                -- Astra R17 #1 (part 2): when 344 disappears from catalog and 345 retains {355,366}, 366 MUST stay watched!
                ns.CDMCatalog.RebuildBlizzardCatalogMaps = function(s2c, inCd, inAu, ab2au, auForS)
                    s2c[345], inAu[345], ab2au[345], auForS[345] = 9202, true, 355, { 355, 366 }
                    s2c[355], inAu[355] = 9202, true
                    s2c[366], inAu[366] = 9202, true
                    local _ = inCd
                    return true
                end
                cdmOnEvent(cdmEventFrame, "COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED")
                NP.BumpAppearanceGeneration()
                NP.Auras.ApplyAppearance(pA1)
                world.auras.nameplateR15A1 = {}
                secret366 = true
                secChecks = {}
                evA1:GetScript("OnEvent")(evA1, "UNIT_AURA", "nameplateR15A1", { isFullUpdate = true })
                assert((secChecks[366] or 0) > 0 and pA1.npDebuffTints.rules[1].cover._shown == false,
                    "Astra R17 #1: after 344 disappears and 345 keeps {355,366}, live plate must still secrecy-check 366")
                secret366 = false
                evA1:GetScript("OnEvent")(evA1, "UNIT_AURA", "nameplateR15A1", { isFullUpdate = true })
                assert(pA1.npDebuffTints.rules[1].cover._shown == true,
                    "Astra R15 #1: non-secret absent family must activate missing tint")

                -- Opus R17 #1 & Astra R17 #5: Negative assertions pinning same-family rejection!
                -- (i) Unrelated owner 777 (cdID=9203, auras={355}) with 344 (cdID=9202, auras={355,366}):
                --     fresh DeepCopy must NOT watch 777 (kills R17-1b accept-all-owners!).
                ns.CDMCatalog.RebuildBlizzardCatalogMaps = function(s2c, inCd, inAu, ab2au, auForS)
                    s2c[344], inAu[344], ab2au[344], auForS[344] = 9202, true, 355, { 355, 366 }
                    s2c[777], inAu[777], ab2au[777], auForS[777] = 9203, true, 355, { 355 }
                    s2c[355], inAu[355] = 9202, true
                    s2c[366], inAu[366] = 9202, true
                    local _ = inCd
                    return true
                end
                cdmOnEvent(cdmEventFrame, "COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED")
                local negCopy1 = deepCopyLocal(a1Tint)
                settingsStore.types.enemyNPC.auras.elements["*"] = { negCopy1 }
                NP.BumpAppearanceGeneration()
                NP.Auras.ApplyAppearance(pA1)
                world.auras.nameplateR15A1 = { { spellId = 777, auraInstanceID = 907, sourceUnit = "player" } }
                evA1:GetScript("OnEvent")(evA1, "UNIT_AURA", "nameplateR15A1", { isFullUpdate = true })
                assert(pA1.npDebuffTints.rules[1].cover._shown == true,
                    "Opus/Astra R17: unrelated owner 777 (diff cdID & diff aura set) must NOT suppress missing tint (kills R17-1b)")
                -- (ii) Different cooldownIDs (9202 vs 9203) with IDENTICAL aura sets {355,366}:
                --      fresh DeepCopy must reject multi-owner fallback (kills R17-1c drop-cdID-check!).
                ns.CDMCatalog.RebuildBlizzardCatalogMaps = function(s2c, inCd, inAu, ab2au, auForS)
                    s2c[344], inAu[344], ab2au[344], auForS[344] = 9202, true, 355, { 355, 366 }
                    s2c[777], inAu[777], ab2au[777], auForS[777] = 9203, true, 355, { 355, 366 }
                    s2c[355], inAu[355] = 9202, true
                    s2c[366], inAu[366] = 9202, true
                    local _ = inCd
                    return true
                end
                cdmOnEvent(cdmEventFrame, "COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED")
                local negCopy2 = deepCopyLocal(a1Tint)
                settingsStore.types.enemyNPC.auras.elements["*"] = { negCopy2 }
                NP.BumpAppearanceGeneration()
                NP.Auras.ApplyAppearance(pA1)
                world.auras.nameplateR15A1 = { { spellId = 777, auraInstanceID = 908, sourceUnit = "player" } }
                evA1:GetScript("OnEvent")(evA1, "UNIT_AURA", "nameplateR15A1", { isFullUpdate = true })
                assert(pA1.npDebuffTints.rules[1].cover._shown == true,
                    "Opus/Astra R17: different cooldownIDs with identical aura sets must NOT suppress missing tint (kills R17-1c)")
                -- (iii) Same cooldownID (9202) with DIFFERENT aura sets ({355,366} vs {355,778}):
                --       fresh DeepCopy must reject multi-owner fallback (kills R17-1d drop-aura-set-check!).
                ns.CDMCatalog.RebuildBlizzardCatalogMaps = function(s2c, inCd, inAu, ab2au, auForS)
                    s2c[344], inAu[344], ab2au[344], auForS[344] = 9202, true, 355, { 355, 366 }
                    s2c[777], inAu[777], ab2au[777], auForS[777] = 9202, true, 355, { 355, 778 }
                    s2c[355], inAu[355] = 9202, true
                    s2c[366], inAu[366] = 9202, true
                    s2c[778], inAu[778] = 9202, true
                    local _ = inCd
                    return true
                end
                cdmOnEvent(cdmEventFrame, "COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED")
                local negCopy3 = deepCopyLocal(a1Tint)
                settingsStore.types.enemyNPC.auras.elements["*"] = { negCopy3 }
                NP.BumpAppearanceGeneration()
                NP.Auras.ApplyAppearance(pA1)
                world.auras.nameplateR15A1 = { { spellId = 778, auraInstanceID = 909, sourceUnit = "player" } }
                evA1:GetScript("OnEvent")(evA1, "UNIT_AURA", "nameplateR15A1", { isFullUpdate = true })
                assert(pA1.npDebuffTints.rules[1].cover._shown == true,
                    "Opus R17: same cooldownID with different aura sets must NOT suppress missing tint (kills R17-1d)")
                -- (iv)/(v) Opus R18 #1 & #3: Mixed cooldownID presence (nil vs 9202) and strict subset aura sets
                -- ({355} vs {355,366}) MUST reject multi-owner fallback regardless of owner iteration order!
                -- The mixed-presence cases leave 355's own cooldown unknown: once it IS known, R22 filters
                -- owners against it first and the compatible family must win (see (xiv) below).
                for _, case in ipairs({ { noCd = 777 }, { noCd = 344 }, { sub = 777 }, { sub = 344 } }) do
                    ns.CDMCatalog.RebuildBlizzardCatalogMaps = function(s2c, inCd, inAu, ab2au, auForS)
                        local full = case.sub and ((case.sub == 777) and 344 or 777) or nil
                        s2c[344], inAu[344], ab2au[344], auForS[344] = 9202, true, 355, { 355, 366 }
                        s2c[777], inAu[777], ab2au[777], auForS[777] = 9202, true, 355, { 355, 366 }
                        if case.noCd then s2c[case.noCd] = nil end
                        if case.sub then auForS[case.sub] = { 355 }; auForS[full] = { 355, 366 } end
                        if not case.noCd then s2c[355], inAu[355] = 9202, true end
                        s2c[366], inAu[366] = 9202, true
                        local _ = inCd
                        return true
                    end
                    cdmOnEvent(cdmEventFrame, "COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED")
                    settingsStore.types.enemyNPC.auras.elements["*"] = { deepCopyLocal(a1Tint) }
                    NP.BumpAppearanceGeneration()
                    NP.Auras.ApplyAppearance(pA1)
                    world.auras.nameplateR15A1 = { { spellId = 366, auraInstanceID = 913, sourceUnit = "player" } }
                    evA1:GetScript("OnEvent")(evA1, "UNIT_AURA", "nameplateR15A1", { isFullUpdate = true })
                    assert(pA1.npDebuffTints.rules[1].cover._shown == true,
                        "Opus R18 #1/#3: mixed cooldownID presence / subset aura set must reject multi-owner fallback")
                end
                -- (vi) Astra R18 #3 / Opus R19 #1 / Astra R19 Standards #1: Direct alias cycle 355<->366 keeps stored
                -- ID at 355 with directIds={355,366}; MUST NOT skip verified same-family owner discovery for
                -- {344, 345} -> {355, 366}; stored 355 must watch & secrecy-check 345!
                ns.CDMCatalog.RebuildBlizzardCatalogMaps = function(s2c, inCd, inAu, ab2au, auForS)
                    s2c[344], inAu[344], ab2au[344], auForS[344] = 9202, true, 355, { 355, 366 }
                    s2c[345], inAu[345], ab2au[345], auForS[345] = 9202, true, 355, { 355, 366 }
                    s2c[355], inAu[355], ab2au[355], auForS[355] = 9202, true, 366, { 355, 366 }
                    s2c[366], inAu[366], ab2au[366], auForS[366] = 9202, true, 355, { 366, 355 }
                    local _ = inCd
                    return true
                end
                cdmOnEvent(cdmEventFrame, "COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED")
                local dirAliasCopy = deepCopyLocal(a1Tint)
                E.NormalizeElement(dirAliasCopy)
                local dirCands355 = E.TrackedSpellCandidates(355)
                assert(dirAliasCopy.spells[1] == 355 and dirCands355 and dirCands355[366],
                    "precondition Opus R19 #1: cycle 355<->366 keeps stored ID at 355 with direct alias 366")
                settingsStore.types.enemyNPC.auras.elements["*"] = { dirAliasCopy }
                NP.BumpAppearanceGeneration()
                NP.Auras.ApplyAppearance(pA1)
                world.auras.nameplateR15A1 = { { spellId = 345, auraInstanceID = 914, sourceUnit = "player" } }
                evA1:GetScript("OnEvent")(evA1, "UNIT_AURA", "nameplateR15A1", { isFullUpdate = true })
                assert(pA1.npDebuffTints.rules[1].cover._shown == false,
                    "Astra R18 #3 / Opus R19 #1: direct alias on 355 must NOT skip same-family owner 345 (present)")
                world.auras.nameplateR15A1 = {}
                local savedSecFnR19 = C_Secrets.ShouldSpellAuraBeSecret
                C_Secrets.ShouldSpellAuraBeSecret = function(sid)
                    secChecks[sid] = (secChecks[sid] or 0) + 1
                    return sid == 345
                end
                secChecks = {}
                evA1:GetScript("OnEvent")(evA1, "UNIT_AURA", "nameplateR15A1", { isFullUpdate = true })
                C_Secrets.ShouldSpellAuraBeSecret = savedSecFnR19
                assert((secChecks[345] or 0) > 0 and pA1.npDebuffTints.rules[1].cover._shown == false,
                    "Astra R18 #3 / Opus R19 #1: direct alias on 355 must still secrecy-check same-family owner 345")

                -- (vii) Astra R19 Spec #1 (Blocking): Verified family siblings MUST be included BOTH for known origin
                --       (e.g. NewTrackedElement({344}) with 344/345->355,366 on cd 9202) AND for unknown origin 300
                --       with preserved alias source 344 even when unrelated 777->{355,788} (cd 9203) makes reverse
                --       lookup ambiguous; unrelated 788 must NEVER suppress the missing tint!
                ns.CDMCatalog.RebuildBlizzardCatalogMaps = function(s2c, inCd, inAu, ab2au, auForS)
                    s2c[344], inAu[344], ab2au[344], auForS[344] = 9202, true, 355, { 355, 366 }
                    s2c[345], inAu[345], ab2au[345], auForS[345] = 9202, true, 355, { 355, 366 }
                    s2c[355], inAu[355] = 9202, true
                    s2c[366], inAu[366] = 9202, true
                    s2c[777], inAu[777], ab2au[777], auForS[777] = 9203, true, 355, { 355, 788 }
                    s2c[788], inAu[788] = 9203, true
                    local _ = inCd
                    return true
                end
                cdmOnEvent(cdmEventFrame, "COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED")
                -- (vii-a) Known origin: fresh element created with {344} (normalizes to 355 with sourceSpells[355]=344)
                local knownSibTint = {
                    id = "r20_known_sib", enabled = true, mode = "tracked", displayType = "healthTint",
                    auraType = "HARMFUL", spells = { 344 },
                    healthTint = { color = { 0.8, 0.2, 0.2, 0.6 }, missing = { [344] = true } },
                    applyToRoles = "all",
                }
                settingsStore.types.enemyNPC.auras.elements["*"] = { knownSibTint }
                NP.BumpAppearanceGeneration()
                NP.Auras.ApplyAppearance(pA1)
                world.auras.nameplateR15A1 = { { spellId = 345, auraInstanceID = 920, sourceUnit = "player" } }
                evA1:GetScript("OnEvent")(evA1, "UNIT_AURA", "nameplateR15A1", { isFullUpdate = true })
                assert(pA1.npDebuffTints.rules[1].cover._shown == false,
                    "Astra R19 Spec #1 (known origin): visible family sibling 345 must suppress missing cover")
                world.auras.nameplateR15A1 = { { spellId = 788, auraInstanceID = 921, sourceUnit = "player" } }
                evA1:GetScript("OnEvent")(evA1, "UNIT_AURA", "nameplateR15A1", { isFullUpdate = true })
                assert(pA1.npDebuffTints.rules[1].cover._shown == true,
                    "Astra R19 Spec #1 (known origin): unrelated 788 (cd 9203) must NOT suppress missing cover")
                world.auras.nameplateR15A1 = {}
                local savedSecR20 = C_Secrets.ShouldSpellAuraBeSecret
                C_Secrets.ShouldSpellAuraBeSecret = function(sid)
                    secChecks[sid] = (secChecks[sid] or 0) + 1
                    return sid == 345
                end
                secChecks = {}
                evA1:GetScript("OnEvent")(evA1, "UNIT_AURA", "nameplateR15A1", { isFullUpdate = true })
                C_Secrets.ShouldSpellAuraBeSecret = savedSecR20
                assert((secChecks[345] or 0) > 0 and pA1.npDebuffTints.rules[1].cover._shown == false,
                    "Astra R19 Spec #1 (known origin): secret family sibling 345 must be secrecy-checked & keep cover OFF")
                -- (vii-b) Direct element with no sourceSpells (spells={344} held at 344 via identity resolver):
                local savedResForDirect = E.ResolveTrackedSpellID
                E.ResolveTrackedSpellID = function(sid) return sid end
                local directSibTint = {
                    id = "r20_direct_sib", enabled = true, mode = "tracked", displayType = "healthTint",
                    auraType = "HARMFUL", spells = { 344 },
                    healthTint = { color = { 0.8, 0.2, 0.2, 0.6 }, missing = { [344] = true } },
                    applyToRoles = "all",
                }
                settingsStore.types.enemyNPC.auras.elements["*"] = { directSibTint }
                NP.BumpAppearanceGeneration()
                NP.Auras.ApplyAppearance(pA1)
                E.ResolveTrackedSpellID = savedResForDirect
                world.auras.nameplateR15A1 = { { spellId = 345, auraInstanceID = 922, sourceUnit = "player" } }
                evA1:GetScript("OnEvent")(evA1, "UNIT_AURA", "nameplateR15A1", { isFullUpdate = true })
                assert(pA1.npDebuffTints.rules[1].cover._shown == false,
                    "Astra R19 Spec #1 (direct no-sourceSpells): visible sibling 345 must suppress missing cover")
                -- (vii-c) Unknown origin 300 with preserved alias 344 under ambiguous {344,345,777}:
                local unkAmbTint = {
                    id = "r20_unk_amb", enabled = true, mode = "tracked", displayType = "healthTint",
                    auraType = "HARMFUL", spells = { 344 }, sourceSpells = { [344] = 300 },
                    healthTint = { color = { 0.8, 0.2, 0.2, 0.6 }, missing = { [344] = true } },
                    applyToRoles = "all",
                }
                settingsStore.types.enemyNPC.auras.elements["*"] = { unkAmbTint }
                NP.BumpAppearanceGeneration()
                NP.Auras.ApplyAppearance(pA1)
                world.auras.nameplateR15A1 = { { spellId = 345, auraInstanceID = 923, sourceUnit = "player" } }
                evA1:GetScript("OnEvent")(evA1, "UNIT_AURA", "nameplateR15A1", { isFullUpdate = true })
                assert(pA1.npDebuffTints.rules[1].cover._shown == false,
                    "Astra R19 Spec #1 (unknown origin + alias + ambiguous 777): sibling 345 must suppress missing cover")
                world.auras.nameplateR15A1 = { { spellId = 788, auraInstanceID = 924, sourceUnit = "player" } }
                evA1:GetScript("OnEvent")(evA1, "UNIT_AURA", "nameplateR15A1", { isFullUpdate = true })
                assert(pA1.npDebuffTints.rules[1].cover._shown == true,
                    "Astra R19 Spec #1 (unknown origin + alias + ambiguous 777): unrelated 788 must NOT suppress cover")

                -- (viii) Astra R19 Spec #2 + Opus R20 #1 + Astra R20 #4: Unrelated reverse cooldown family
                --        (single owner 777 OR dual owners {777, 778} on cd 9203 -> {355, 788}) MUST be rejected
                --        when 777(/778) are the ONLY reverse owners of 355 (no 366->355 cycle!) and 355 belongs
                --        to cd 9202! Also verify same-cooldown different-family rejection (cd 9202, auForS[355]={366},
                --        777 -> {355, 788}) so BOTH cooldown and aura-set checks in IsDirectFamilyCompatible are pinned!
                for _, dualUnrel in ipairs({ false, true }) do
                    ns.CDMCatalog.RebuildBlizzardCatalogMaps = function(s2c, inCd, inAu, ab2au, auForS)
                        s2c[355], inAu[355] = 9202, true
                        s2c[777], inAu[777], ab2au[777], auForS[777] = 9203, true, 355, { 355, 788 }
                        if dualUnrel then
                            s2c[778], inAu[778], ab2au[778], auForS[778] = 9203, true, 355, { 355, 788 }
                        end
                        s2c[788], inAu[788] = 9203, true
                        local _ = inCd
                        return true
                    end
                    cdmOnEvent(cdmEventFrame, "COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED")
                    local unrelTint = {
                        id = "r21_unrel_" .. tostring(dualUnrel), enabled = true, mode = "tracked",
                        displayType = "healthTint", auraType = "HARMFUL",
                        spells = { 355 }, sourceSpells = { [355] = 300 },
                        healthTint = { color = { 0.8, 0.2, 0.2, 0.6 }, missing = { [355] = true } },
                        applyToRoles = "all",
                    }
                    settingsStore.types.enemyNPC.auras.elements["*"] = { unrelTint }
                    NP.BumpAppearanceGeneration()
                    NP.Auras.ApplyAppearance(pA1)
                    assert(unrelTint.spells[1] == 355, "precondition (viii): spells[1] stays 355")
                    world.auras.nameplateR15A1 = { { spellId = 788, auraInstanceID = 925, sourceUnit = "player" } }
                    evA1:GetScript("OnEvent")(evA1, "UNIT_AURA", "nameplateR15A1", { isFullUpdate = true })
                    assert(pA1.npDebuffTints.rules[1].cover._shown == true,
                        "Opus R20 #1 / Astra R20 #4 (dual=" .. tostring(dualUnrel) .. "): sole unrelated reverse owner(s) 777/778 (cd 9203) aura 788 must NOT suppress missing tint")
                    world.auras.nameplateR15A1 = { { spellId = 355, auraInstanceID = 926, sourceUnit = "player" } }
                    evA1:GetScript("OnEvent")(evA1, "UNIT_AURA", "nameplateR15A1", { isFullUpdate = true })
                    assert(pA1.npDebuffTints.rules[1].cover._shown == false,
                        "Opus R20 #1 / Astra R20 #4 (dual=" .. tostring(dualUnrel) .. "): own spell 355 must still suppress missing tint")
                end
                -- Same-cooldown different-family check (pins aura-set verification in IsDirectFamilyCompatible):
                do
                    local savedResSameCD = E.ResolveTrackedSpellID
                    E.ResolveTrackedSpellID = function(sid) return sid end
                    ns.CDMCatalog.RebuildBlizzardCatalogMaps = function(s2c, inCd, inAu, ab2au, auForS)
                        s2c[355], inAu[355], auForS[355] = 9202, true, { 366 }
                        s2c[366], inAu[366] = 9202, true
                        s2c[777], inAu[777], ab2au[777], auForS[777] = 9202, true, 355, { 355, 788 }
                        s2c[788], inAu[788] = 9202, true
                        local _ = inCd
                        return true
                    end
                    cdmOnEvent(cdmEventFrame, "COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED")
                    local sameCDDiffFam = {
                        id = "r21_same_cd_diff_fam", enabled = true, mode = "tracked",
                        displayType = "healthTint", auraType = "HARMFUL",
                        spells = { 355 }, sourceSpells = { [355] = 300 },
                        healthTint = { color = { 0.8, 0.2, 0.2, 0.6 }, missing = { [355] = true } },
                        applyToRoles = "all",
                    }
                    settingsStore.types.enemyNPC.auras.elements["*"] = { sameCDDiffFam }
                    NP.BumpAppearanceGeneration()
                    NP.Auras.ApplyAppearance(pA1)
                    E.ResolveTrackedSpellID = savedResSameCD
                    world.auras.nameplateR15A1 = { { spellId = 788, auraInstanceID = 927, sourceUnit = "player" } }
                    evA1:GetScript("OnEvent")(evA1, "UNIT_AURA", "nameplateR15A1", { isFullUpdate = true })
                    assert(pA1.npDebuffTints.rules[1].cover._shown == true,
                        "Opus R20 #1 (same-cd different-family): aura 788 outside directSet {366} must NOT suppress missing tint")
                end

                -- (ix) Opus R20 #2: Verified siblings of stored id itself on the unknown-origin path
                --      (plate_debuff_tints.lua:387): identity resolver + 344/345 -> cd 9202 {355, 366},
                --      spells={344}, sourceSpells={[344]=300} -> visible & secret 345 MUST suppress missing cover!
                do
                    local savedResUnkIdSib = E.ResolveTrackedSpellID
                    E.ResolveTrackedSpellID = function(sid) return sid end
                    ns.CDMCatalog.RebuildBlizzardCatalogMaps = function(s2c, inCd, inAu, ab2au, auForS)
                        s2c[344], inAu[344], ab2au[344], auForS[344] = 9202, true, 355, { 355, 366 }
                        s2c[345], inAu[345], ab2au[345], auForS[345] = 9202, true, 355, { 355, 366 }
                        s2c[355], inAu[355] = 9202, true
                        s2c[366], inAu[366] = 9202, true
                        local _ = inCd
                        return true
                    end
                    cdmOnEvent(cdmEventFrame, "COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED")
                    local unkIdSibTint = {
                        id = "r21_unk_id_sib", enabled = true, mode = "tracked",
                        displayType = "healthTint", auraType = "HARMFUL",
                        spells = { 344 }, sourceSpells = { [344] = 300 },
                        healthTint = { color = { 0.8, 0.2, 0.2, 0.6 }, missing = { [344] = true } },
                        applyToRoles = "all",
                    }
                    settingsStore.types.enemyNPC.auras.elements["*"] = { unkIdSibTint }
                    NP.BumpAppearanceGeneration()
                    NP.Auras.ApplyAppearance(pA1)
                    E.ResolveTrackedSpellID = savedResUnkIdSib
                    world.auras.nameplateR15A1 = { { spellId = 345, auraInstanceID = 928, sourceUnit = "player" } }
                    evA1:GetScript("OnEvent")(evA1, "UNIT_AURA", "nameplateR15A1", { isFullUpdate = true })
                    assert(pA1.npDebuffTints.rules[1].cover._shown == false,
                        "Opus R20 #2: visible sibling 345 of stored id 344 on unknown-origin path must suppress missing tint")
                end

                -- (x) Astra R20 #1 (Blocking): Directly tracked linked aura 355 WITHOUT sourceSpells
                --     (cooldown 9202: spell 344, override 345, linked auras {355, 366}) MUST watch & secrecy-check
                --     sibling aura 366 via verified reverse-owner family discovery, while still rejecting unrelated
                --     cooldown 9203 owner 777 -> {355, 788}!
                do
                    ns.CDMCatalog.RebuildBlizzardCatalogMaps = function(s2c, inCd, inAu, ab2au, auForS)
                        s2c[344], inAu[344], ab2au[344], auForS[344] = 9202, true, 355, { 355, 366 }
                        s2c[345], inAu[345], ab2au[345], auForS[345] = 9202, true, 355, { 355, 366 }
                        s2c[355], inAu[355] = 9202, true
                        s2c[366], inAu[366] = 9202, true
                        local _ = inCd
                        return true
                    end
                    cdmOnEvent(cdmEventFrame, "COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED")
                    local directLinkedTint = {
                        id = "r21_direct_linked", enabled = true, mode = "tracked",
                        displayType = "healthTint", auraType = "HARMFUL",
                        spells = { 355 },
                        healthTint = { color = { 0.8, 0.2, 0.2, 0.6 }, missing = { [355] = true } },
                        applyToRoles = "all",
                    }
                    settingsStore.types.enemyNPC.auras.elements["*"] = { directLinkedTint }
                    NP.BumpAppearanceGeneration()
                    NP.Auras.ApplyAppearance(pA1)
                    world.auras.nameplateR15A1 = { { spellId = 366, auraInstanceID = 929, sourceUnit = "player" } }
                    evA1:GetScript("OnEvent")(evA1, "UNIT_AURA", "nameplateR15A1", { isFullUpdate = true })
                    assert(pA1.npDebuffTints.rules[1].cover._shown == false,
                        "Astra R20 #1: directly tracked linked aura 355 (no sourceSpells) must suppress cover on visible sibling 366")
                    world.auras.nameplateR15A1 = {}
                    local savedSecR21 = C_Secrets.ShouldSpellAuraBeSecret
                    C_Secrets.ShouldSpellAuraBeSecret = function(sid)
                        secChecks[sid] = (secChecks[sid] or 0) + 1
                        return sid == 366
                    end
                    secChecks = {}
                    evA1:GetScript("OnEvent")(evA1, "UNIT_AURA", "nameplateR15A1", { isFullUpdate = true })
                    C_Secrets.ShouldSpellAuraBeSecret = savedSecR21
                    assert((secChecks[366] or 0) > 0 and pA1.npDebuffTints.rules[1].cover._shown == false,
                        "Astra R20 #1: directly tracked linked aura 355 (no sourceSpells) must secrecy-check sibling 366 & keep cover OFF")
                    -- Negative check: directly tracked 355 (cd 9202) with sole unrelated reverse owner 777 (cd 9203 -> {355, 788}):
                    ns.CDMCatalog.RebuildBlizzardCatalogMaps = function(s2c, inCd, inAu, ab2au, auForS)
                        s2c[355], inAu[355] = 9202, true
                        s2c[777], inAu[777], ab2au[777], auForS[777] = 9203, true, 355, { 355, 788 }
                        s2c[788], inAu[788] = 9203, true
                        local _ = inCd
                        return true
                    end
                    cdmOnEvent(cdmEventFrame, "COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED")
                    NP.BumpAppearanceGeneration()
                    NP.Auras.ApplyAppearance(pA1)
                    world.auras.nameplateR15A1 = { { spellId = 788, auraInstanceID = 930, sourceUnit = "player" } }
                    evA1:GetScript("OnEvent")(evA1, "UNIT_AURA", "nameplateR15A1", { isFullUpdate = true })
                    assert(pA1.npDebuffTints.rules[1].cover._shown == true,
                        "Astra R20 #1 (negative): directly tracked 355 must reject unrelated cooldown 9203 aura 788")
                end

                -- (xi) Astra R20 #2 (High): Reassigned intermediate alias (300 -> 344 -> 355, then 344 reassigned
                --      to cooldown 9203 with override 998 & auras {788, 799} — OR even {355, 788} on cd 9203 —
                --      while 355 stays in cd 9202): neither 998 nor 788 may suppress the missing cover!
                do
                    ns.CDMCatalog.RebuildBlizzardCatalogMaps = function(s2c, inCd, inAu, ab2au, auForS)
                        s2c[344], inAu[344], ab2au[344], auForS[344] = 9202, true, 355, { 355, 366 }
                        s2c[355], inAu[355] = 9202, true
                        s2c[366], inAu[366] = 9202, true
                        local _ = inCd
                        return true
                    end
                    cdmOnEvent(cdmEventFrame, "COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED")
                    local reassTint = {
                        id = "r21_reassigned_alias", enabled = true, mode = "tracked",
                        displayType = "healthTint", auraType = "HARMFUL",
                        spells = { 344 }, sourceSpells = { [344] = 300 },
                        healthTint = { color = { 0.8, 0.2, 0.2, 0.6 }, missing = { [344] = true } },
                        applyToRoles = "all",
                    }
                    E.NormalizeElement(reassTint) -- preserves alias 344 under 355<-300
                    assert(reassTint.spells[1] == 355 and reassTint.sourceSpells and reassTint.sourceSpells[355] == 300,
                        "precondition Astra R20 #2: normalized 344<-300 to 355<-300")
                    -- Case (xi-a): 344 reassigned to cd 9203 with override 998 & auras {788, 799} (no longer maps to 355):
                    ns.CDMCatalog.RebuildBlizzardCatalogMaps = function(s2c, inCd, inAu, ab2au, auForS)
                        s2c[355], inAu[355] = 9202, true
                        s2c[344], inAu[344], ab2au[344], auForS[344] = 9203, true, 788, { 788, 799 }
                        s2c[998], inAu[998], ab2au[998], auForS[998] = 9203, true, 788, { 788, 799 }
                        s2c[788], inAu[788] = 9203, true
                        s2c[799], inAu[799] = 9203, true
                        local _ = inCd
                        return true
                    end
                    cdmOnEvent(cdmEventFrame, "COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED")
                    settingsStore.types.enemyNPC.auras.elements["*"] = { reassTint }
                    NP.BumpAppearanceGeneration()
                    NP.Auras.ApplyAppearance(pA1)
                    for _, badID in ipairs({ 998, 788, 799 }) do
                        world.auras.nameplateR15A1 = { { spellId = badID, auraInstanceID = 931, sourceUnit = "player" } }
                        evA1:GetScript("OnEvent")(evA1, "UNIT_AURA", "nameplateR15A1", { isFullUpdate = true })
                        assert(pA1.npDebuffTints.rules[1].cover._shown == true,
                            "Astra R20 #2 (disjoint): reassigned alias 344 family spell " .. badID .. " must NOT suppress missing tint")
                    end
                    -- Case (xi-b): 344 reassigned to cd 9203 sharing aura 355 ({355, 788}) while 355 stays in cd 9202:
                    ns.CDMCatalog.RebuildBlizzardCatalogMaps = function(s2c, inCd, inAu, ab2au, auForS)
                        s2c[355], inAu[355] = 9202, true
                        s2c[344], inAu[344], ab2au[344], auForS[344] = 9203, true, 355, { 355, 788 }
                        s2c[998], inAu[998], ab2au[998], auForS[998] = 9203, true, 355, { 355, 788 }
                        s2c[788], inAu[788] = 9203, true
                        local _ = inCd
                        return true
                    end
                    cdmOnEvent(cdmEventFrame, "COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED")
                    NP.BumpAppearanceGeneration()
                    NP.Auras.ApplyAppearance(pA1)
                    for _, badID in ipairs({ 998, 788 }) do
                        world.auras.nameplateR15A1 = { { spellId = badID, auraInstanceID = 932, sourceUnit = "player" } }
                        evA1:GetScript("OnEvent")(evA1, "UNIT_AURA", "nameplateR15A1", { isFullUpdate = true })
                        assert(pA1.npDebuffTints.rules[1].cover._shown == true,
                            "Astra R20 #2 (shared-aura diff-cd): reassigned alias 344 cd-9203 spell " .. badID .. " must NOT suppress missing tint")
                    end
                end

                -- R22 (Opus R21 G1/G2 + nit, Astra R21 #1-#4)
                do
                    local savedResR22 = E.ResolveTrackedSpellID
                    local function identity(sid) return sid end
                    local function rebuild()
                        cdmOnEvent(cdmEventFrame, "COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED")
                    end
                    -- Mock catalog: { cooldownID, owners, auras, extra spells on that cooldown }
                    local function useFamilies(families)
                        ns.CDMCatalog.RebuildBlizzardCatalogMaps = function(s2c, _, inAu, ab2au, auForS)
                            for _, f in ipairs(families) do
                                for _, owner in ipairs(f[2]) do
                                    s2c[owner], inAu[owner], ab2au[owner] = f[1], true, f[3][1]
                                    auForS[owner] = deepCopyLocal(f[3])
                                end
                                for _, sid in ipairs(f[4] or f[3]) do
                                    s2c[sid], inAu[sid] = f[1], true
                                end
                            end
                            return true
                        end
                        rebuild()
                    end
                    -- REAL CDMCatalog.RebuildBlizzardCatalogMaps over a stubbed C_CooldownViewer, in array order.
                    -- Entry: { cooldownID, spellID, overrideSpellID, linkedSpellIDs, overrideTooltipSpellID }
                    local savedViewer = _G.C_CooldownViewer
                    local realInfos, realOrder = {}, {}
                    _G.C_CooldownViewer = {
                        GetCooldownViewerCategorySet = function(cat) return cat == 2 and realOrder or {} end,
                        GetCooldownViewerCooldownInfo = function(cdID) return realInfos[cdID] end,
                    }
                    local realNS = { SafeCall = ns.SafeCall }
                    assert(loadfile("QUI_CDM/cdm/cdm_catalog.lua"))("QUI_CDM", realNS)
                    local function useRealCatalog(entries)
                        realInfos, realOrder = {}, {}
                        for i, e in ipairs(entries) do
                            realOrder[i] = e[1]
                            realInfos[e[1]] = { spellID = e[2], overrideSpellID = e[3], linkedSpellIDs = e[4],
                                overrideTooltipSpellID = e[5] }
                        end
                        ns.CDMCatalog.RebuildBlizzardCatalogMaps = realNS.CDMCatalog.RebuildBlizzardCatalogMaps
                        rebuild()
                    end
                    local tintSeq = 0
                    local function newTint(spellID, origin)
                        tintSeq = tintSeq + 1
                        return {
                            id = "r22_" .. tintSeq, enabled = true, mode = "tracked", displayType = "healthTint",
                            auraType = "HARMFUL", spells = { spellID },
                            sourceSpells = origin and { [spellID] = origin } or nil,
                            healthTint = { color = { 0.8, 0.2, 0.2, 0.6 }, missing = { [spellID] = true } },
                            applyToRoles = "all",
                        }
                    end
                    local function refresh()
                        NP.BumpAppearanceGeneration()
                        NP.Auras.ApplyAppearance(pA1)
                    end
                    local function show(tint)
                        settingsStore.types.enemyNPC.auras.elements["*"] = { tint }
                        refresh()
                    end
                    local function coverWith(auraID)
                        world.auras.nameplateR15A1 = auraID
                            and { { spellId = auraID, auraInstanceID = 5000 + auraID, sourceUnit = "player" } } or {}
                        evA1:GetScript("OnEvent")(evA1, "UNIT_AURA", "nameplateR15A1", { isFullUpdate = true })
                        return pA1.npDebuffTints.rules[1].cover._shown
                    end
                    -- `hides` auras must turn the missing cover off when visible AND when secret; `keeps` must not
                    local function expect(label, hides, keeps)
                        assert(coverWith(nil) == true, label .. ": cover must show with every aura readable and absent")
                        local savedSec = C_Secrets.ShouldSpellAuraBeSecret
                        for pass, auras in ipairs({ hides, keeps }) do
                            local rule = pass == 1 and " must hide the cover" or " is unrelated and must NOT hide the cover"
                            for _, sid in ipairs(auras) do
                                assert(coverWith(sid) == (pass == 2), label .. ": visible aura " .. sid .. rule)
                                C_Secrets.ShouldSpellAuraBeSecret = function(id) return id == sid end
                                local shown = coverWith(nil)
                                C_Secrets.ShouldSpellAuraBeSecret = savedSec
                                assert(shown == (pass == 2), label .. ": secret aura " .. sid .. rule)
                            end
                        end
                    end
                    -- Tracks spellID while the REAL catalog holds `before` (default: `entries`), switches it to
                    -- `entries`, then checks the live plate, an appearance refresh and a reloaded copy of the
                    -- saved element. Runs once per catalog visit order, and the result must not depend on it.
                    local function expectBothOrders(label, before, entries, track, hides, keeps)
                        local flipped = {}
                        for i = #entries, 1, -1 do flipped[#flipped + 1] = entries[i] end
                        for pass, order in ipairs({ entries, flipped }) do
                            local tag = label .. " (order " .. pass .. ", "
                            useRealCatalog(before or order)
                            local tint = type(track) == "function" and track() or newTint(track)
                            show(tint)
                            local copy = deepCopyLocal(tint)
                            useRealCatalog(order)
                            expect(tag .. "live)", hides, keeps)
                            refresh()
                            expect(tag .. "refresh)", hides, keeps)
                            if not E.GetTrackedSpellAliasSources(tint, tint.spells[1]) then
                                show(copy) -- alias history is session-only, so only history-free tints reload alike
                                expect(tag .. "DeepCopy)", hides, keeps)
                            end
                        end
                    end

                    -- (xii) Opus R21 G1: alias 344 no longer resolves to stored 355 and 355 has no catalog cooldown,
                    --       so only the aliasCands[id] gate rejects 344's new family (cd 9203 + sibling 998).
                    useFamilies({ { 9202, { 344 }, { 355, 366 } } })
                    local g1Tint = newTint(344, 300)
                    E.NormalizeElement(g1Tint)
                    assert(g1Tint.spells[1] == 355 and g1Tint.sourceSpells[355] == 300,
                        "precondition G1: 344<-300 normalized to 355<-300 with alias 344")
                    useFamilies({ { 9203, { 344, 998 }, { 788, 799 } } })
                    show(g1Tint)
                    expect("Opus R21 G1", { 355, 300 }, { 344, 998, 788, 799 })
                    -- Opus R21 nit: preserved alias history without CDMSpellData must still compile the rule
                    local savedSpellData = ns.CDMSpellData
                    ns.CDMSpellData = nil
                    refresh()
                    assert(pA1.npDebuffTints.rules[1], "Opus R21 nit: alias history must compile without CDMSpellData")
                    expect("Opus R21 nit", { 355, 300 }, { 344 })
                    ns.CDMSpellData = savedSpellData

                    -- (xiii) Opus R21 G2: same-cooldown owner 777 is a strict SUPERSET of 355's direct family {366}
                    E.ResolveTrackedSpellID = identity
                    useFamilies({ { 9202, { 355 }, { 366 } }, { 9202, { 777 }, { 355, 366, 788 } } })
                    for _, origin in ipairs({ false, 300 }) do
                        show(newTint(355, origin or nil))
                        expect("Opus R21 G2 (origin=" .. tostring(origin) .. ")", { 355, 366 }, { 777, 788 })
                    end
                    E.ResolveTrackedSpellID = savedResR22

                    -- (xiv) Astra R21 #1: an unrelated reverse owner (777 on cd 9203) must not hide the compatible
                    --       9202 family of directly tracked 355. This mock records no per-spell cooldowns, so 355's
                    --       own cooldown is taken as known; the real catalog has no such tie-break (R23 below).
                    local mixed = { { 9203, { 777 }, { 355, 788 } }, { 9202, { 344, 345 }, { 355, 366 } } }
                    useFamilies(mixed)
                    for _, origin in ipairs({ false, 300 }) do
                        show(newTint(355, origin or nil))
                        expect("Astra R21 #1 (origin=" .. tostring(origin) .. ")", { 355, 366, 344, 345 }, { 777, 788 })
                    end
                    -- Opus R22 #1 + Astra R22 #1: two cooldowns link 355 and neither has a better claim, so the last
                    -- one visited must not win, whether their aura sets differ, match or share one ability.
                    expectBothOrders("Opus R22 #1 (conflicting families)", nil,
                        { { 9203, 777, nil, { 355, 788 } }, { 9202, 344, 345, { 355, 366 } } }, 355,
                        { 355 }, { 344, 345, 366, 777, 788 })
                    expectBothOrders("Opus R22 #1 (identical aura sets)", nil,
                        { { 9203, 777, nil, { 355, 366 } }, { 9202, 344, 345, { 355, 366 } } }, 355,
                        { 355 }, { 344, 345, 366, 777 })
                    expectBothOrders("Opus R22 #1 (one ability on both)", nil,
                        { { 9203, 344, nil, { 355, 788 } }, { 9202, 344, nil, { 355, 366 } } }, 355,
                        { 355 }, { 344, 366, 788 })
                    -- With 355's own cooldown unknown nothing can break the tie, so neither family may be unioned,
                    -- whether the aura sets differ or are identical across the two cooldowns.
                    for _, auras777 in ipairs({ { 355, 788 }, { 355, 366 } }) do
                        useFamilies({ { 9203, { 777 }, auras777, {} }, { 9202, { 344 }, { 355, 366 }, {} } })
                        for _, origin in ipairs({ false, 300 }) do
                            show(newTint(355, origin or nil))
                            expect("Astra R21 #1 (ambiguous)", { 355 }, { 344, 366, 777, 788 })
                        end
                    end

                    -- (xv) Astra R21 #2: saved origin 355 (stored as 300) becomes a linked aura of 344/345 -> {355, 366}
                    useFamilies({ { 9401, { 355 }, { 300 } } })
                    local originTint = newTint(355)
                    show(originTint)
                    assert(originTint.spells[1] == 300 and originTint.sourceSpells[300] == 355,
                        "precondition Astra R21 #2: tracked 355 stored as 300<-355")
                    local originCopy = deepCopyLocal(originTint)
                    useFamilies({ { 9202, { 344, 345 }, { 355, 366 } } })
                    expect("Astra R21 #2 (live)", { 355, 366, 344, 345, 300 }, { 788 })
                    refresh()
                    expect("Astra R21 #2 (appearance refresh)", { 355, 366, 344, 345 }, { 788 })
                    show(originCopy)
                    expect("Astra R21 #2 (DeepCopy)", { 355, 366, 344, 345 }, { 788 })
                    -- Known origin (Astra R22 #1): 355 STILL resolves to 300 on its own cd 9401 while 9202 starts
                    -- linking it, so both the ability's aura and the incoming family count
                    local own9401, linking9202 = { 9401, 355, nil, { 300 } }, { 9202, 344, 345, { 355, 366 } }
                    useRealCatalog({ own9401 })
                    local knownTint = newTint(355)
                    show(knownTint)
                    assert(knownTint.spells[1] == 300 and knownTint.sourceSpells[300] == 355,
                        "precondition Astra R22 #1: tracked 355 stored as 300<-355")
                    expectBothOrders("Astra R22 #1 (known origin)", { own9401 }, { own9401, linking9202 }, 355,
                        { 355, 300, 366, 344, 345 }, { 788 })
                    expectBothOrders("Astra R22 #1 (known origin, two incoming)", { own9401 },
                        { own9401, linking9202, { 9203, 777, nil, { 355, 788 } } }, 355,
                        { 355, 300 }, { 344, 345, 366, 777, 788 })
                    expectBothOrders("Opus R22 #1 (direct same-ID)", nil,
                        { { 9401, 355, nil, { 355 } }, linking9202 }, 355, { 355, 366, 344, 345 }, { 777, 788 })
                    -- A tooltip spell is an aura of its cooldown, so it still counts as incoming next to 9401
                    expectBothOrders("Astra R22 #1 (incoming tooltip aura)", { own9401 },
                        { own9401, { 9202, 344, nil, { 366 }, 355 } }, 355, { 355, 300, 366, 344 }, { 345, 788 })

                    -- (xvi) Astra R21 #3: 344 owns auras in BOTH cooldowns and auraIDsForSpell merges them; only
                    --       cooldown 9202's membership may be unioned, whichever cooldown the catalog visits last
                    local cd9203 = { 9203, 777, 344, { 788, 799 } }
                    local cd9202 = { 9202, 344, 345, { 355, 366 } }
                    for pass, entries in ipairs({ { cd9203, cd9202 }, { cd9202, cd9203 } }) do
                        local label = "Astra R21 #3 (order " .. pass .. ", "
                        useRealCatalog(entries)
                        assert(#ns.CDMSpellData:GetAuraIDsForSpell(344) == 4,
                            "precondition Astra R21 #3: real catalog merges both cooldowns' auras for 344")
                        show(newTint(355))
                        expect(label .. "direct 355)", { 355, 366, 344, 345 }, { 777, 788, 799 })
                        show(newTint(345)) -- sibling path: known origin 345 reaches merged owner 344
                        expect(label .. "sibling 345)", { 355, 366, 344, 345 }, { 777, 788, 799 })
                        E.ResolveTrackedSpellID = identity
                        show(newTint(345)) -- sibling path without a saved origin
                        expect(label .. "direct sibling 345)", { 355, 366, 344, 345 }, { 777, 788, 799 })
                        E.ResolveTrackedSpellID = savedResR22
                        -- alias path: unknown origin 300 kept intermediate alias 344
                        useFamilies({ { 9202, { 344 }, { 355, 366 } } })
                        local aliasTint = newTint(344, 300)
                        E.NormalizeElement(aliasTint)
                        useRealCatalog(entries)
                        show(aliasTint)
                        assert(aliasTint.spells[1] == 355 and E.GetTrackedSpellAliasSources(aliasTint, 355)[344],
                            "precondition Astra R21 #3: stored 355<-300 keeps alias 344")
                        expect(label .. "alias 344)", { 355, 366, 344, 345, 300 }, { 777, 788, 799 })
                    end

                    -- R23
                    do
                        -- Astra R22 #2: 344 was stored as 355 through cd 9202; the auras it later also gets from
                        -- 9203 are unrelated to that stored id. The self-listing variants keep 344 an ability of
                        -- 9203 even though it is in that cooldown's aura list.
                        local own9202 = { 9202, 344, 345, { 355, 366 } }
                        for _, other in ipairs({
                            { 9203, 777, 344, { 788, 799 } }, { 9203, 777, 344, { 344, 788, 799 } },
                            { 9203, 344, 777, { 344, 788, 799 } },
                        }) do
                            expectBothOrders("Astra R22 #2", { own9202 }, { own9202, other }, 344,
                                { 344, 355, 366, 345 }, { 777, 788, 799 })
                        end
                        -- No cooldown of 344 lists the stored 355 any more: nothing to narrow by, so all of them count
                        expectBothOrders("Astra R22 #2 (stored id dropped)", { own9202 },
                            { { 9202, 344, nil, { 366 } }, { 9203, 777, 344, { 788 } } }, 344,
                            { 344, 355, 366, 777, 788 }, { 345, 799 })
                        -- Without a stored id to narrow by, a directly tracked ability has every cooldown it owns
                        E.ResolveTrackedSpellID = identity
                        expectBothOrders("Astra R22 #2 (direct ability)", nil,
                            { own9202, { 9203, 777, 344, { 788 } } }, 344, { 344, 345, 355, 366, 777, 788 }, { 799 })
                        E.ResolveTrackedSpellID = savedResR22

                        -- Astra R22 #3: stored 300<-355 was reassigned to 777 while origin 355 is now linked by 9202
                        local gain300 = { 9600, 777, nil, { 300, 788 } }
                        expectBothOrders("Astra R22 #3", { own9401 }, { linking9202, gain300 }, 355,
                            { 355, 366, 344, 345 }, { 300, 777, 788 })
                        -- The origin decides as long as the catalog lists it, even self-only or tied
                        expectBothOrders("Astra R22 #3 (self-only origin)", { own9401 },
                            { { 9401, 355, nil, { 355 } }, gain300 }, 355, { 355 }, { 300, 777, 788 })
                        expectBothOrders("Astra R22 #3 (tied origin)", { own9401 },
                            { linking9202, { 9203, 778, nil, { 355, 799 } }, gain300 }, 355,
                            { 355 }, { 300, 344, 345, 366, 777, 778, 788, 799 })
                        -- Active filters of a two-spell All rule, in spell order
                        local function allFilters(spells, sources)
                            local tint = newTint(spells[1])
                            tint.spells, tint.sourceSpells = spells, sources
                            tint.healthTint.match, tint.healthTint.missing = "all", {}
                            show(tint)
                            local active = pA1.npDebuffTints.rules[1].active
                            assert(#active == 2 and tint.spells[1] == spells[1], "precondition: two filters, stored ids kept")
                            return active[1].candidates.includeSpellIDs, active[2].candidates.includeSpellIDs
                        end
                        local other9203 = { 9203, 777, 344, { 788, 799 } }
                        for pass = 1, 2 do
                            local tag = " (order " .. pass .. ")"
                            useRealCatalog(pass == 1 and { linking9202, gain300 } or { gain300, linking9202 })
                            local first, second = allFilters({ 300, 788 }, { [300] = 355, [788] = 777 })
                            assert(first[355] and first[366] and second[777] and second[788] and second[300]
                                and not (first[300] or first[777] or first[788] or second[355] or second[366]),
                                "Astra R22 #3: reassigned 300 must keep All filters disjoint" .. tag)
                            -- 344 (stored 355) also owns 788 through 9203. That must neither widen its own filter nor
                            -- claim 788 away from the entry storing it, whose origin 4001 no longer lists it.
                            local savedOwned = ns.CDMSpellData.IsAuraOwnedByOtherSpell
                            ns.CDMSpellData.IsAuraOwnedByOtherSpell = nil -- leaves claimCount as the only reassignment check
                            useRealCatalog(pass == 1 and { own9202, other9203, { 9700, 4001, nil, { 4002 } } }
                                or { { 9700, 4001, nil, { 4002 } }, other9203, own9202 })
                            first, second = allFilters({ 355, 788 }, { [355] = 344, [788] = 4001 })
                            ns.CDMSpellData.IsAuraOwnedByOtherSpell = savedOwned
                            assert(first[344] and first[345] and first[355] and first[366]
                                and not (first[777] or first[788] or first[799]),
                                "Astra R22 #2: the origin's filter must stay within cooldown 9202" .. tag)
                            assert(second[788], "Astra R22 #2: a foreign cooldown must not claim stored 788" .. tag)
                        end

                        -- Opus R22 C3: a tooltip spell owns its cooldown's auras, which settles the tie with 9203
                        for _, resolver in ipairs({ savedResR22, identity }) do
                            E.ResolveTrackedSpellID = resolver
                            expectBothOrders("Opus R22 C3 (tooltip owner)", nil,
                                { { 9202, 344, nil, { 366 }, 355 }, { 9203, 777, nil, { 355, 788 } } }, 355,
                                { 355, 366, 344 }, { 777, 788 })
                        end
                        E.ResolveTrackedSpellID = savedResR22

                        -- Unknown origin 4300 with alias history 344: the alias settles the tie on stored 355, but
                        -- not against a cooldown 355 owns
                        local function aliasTint()
                            useRealCatalog({ { 9202, 344, nil, { 355, 366 } } })
                            local tint = newTint(344, 4300)
                            E.NormalizeElement(tint)
                            assert(tint.spells[1] == 355 and E.GetTrackedSpellAliasSources(tint, 355)[344],
                                "precondition R23: stored 355<-4300 keeps alias 344")
                            return tint
                        end
                        expectBothOrders("R23 (alias settles the tie)", { own9202 },
                            { own9202, { 9203, 777, nil, { 355, 788 } } }, aliasTint,
                            { 355, 366, 344, 345, 4300 }, { 777, 788 })
                        -- Only the alias's cooldown that lists 355 counts, not its unrelated cooldown 9203
                        expectBothOrders("R23 (alias also on an unrelated cooldown)", { own9202 },
                            { own9202, { 9203, 777, 344, { 788, 799 } }, { 9204, 888, nil, { 355, 789 } } }, aliasTint,
                            { 355, 366, 344, 345, 4300 }, { 777, 788, 799, 888, 789 })
                        E.ResolveTrackedSpellID = function(sid) return sid == 344 and 355 or sid end
                        -- 355's own aura 300 (cd 9401) says nothing about which linking cooldown it belongs to
                        expectBothOrders("R23 (alias settles the tie next to an owned cooldown)", { own9202 },
                            { own9401, own9202, { 9203, 777, nil, { 355, 788 } } }, aliasTint,
                            { 355, 366, 344, 345, 300, 4300 }, { 777, 788 })
                        expectBothOrders("R23 (alias left for another cooldown)", { own9202 },
                            { { 9202, 345, nil, { 366 }, 355 }, { 9203, 344, 998, { 355, 788 } } }, aliasTint,
                            { 355, 366, 345, 4300 }, { 344, 998, 788 })
                        E.ResolveTrackedSpellID = savedResR22

                        -- A throwing getter must not take the rule down with it
                        useRealCatalog({ own9202 })
                        for _, getter in ipairs({ "GetCooldownsForSpell", "GetAuraOwnersForCooldown" }) do
                            local savedGetter = ns.CDMSpellData[getter]
                            ns.CDMSpellData[getter] = function() error("getter boom") end
                            show(newTint(355))
                            ns.CDMSpellData[getter] = savedGetter
                            assert(pA1.npDebuffTints.rules[1] and coverWith(355) == false,
                                "Opus R22 nit: tint must compile when " .. getter .. " throws")
                        end
                    end

                    local function assertStored(label, tint, spells, origins)
                        local got = {}
                        for i, sid in ipairs(tint.spells) do
                            got[i] = sid .. "<-" .. tostring(tint.sourceSpells and tint.sourceSpells[sid])
                        end
                        for i, sid in ipairs(spells) do spells[i] = sid .. "<-" .. tostring(origins[sid]) end
                        assert(table.concat(got, " ") == table.concat(spells, " "), label .. ": stored spells must be "
                            .. table.concat(spells, " ") .. " (got " .. table.concat(got, " ") .. ")")
                    end

                    -- R24
                    do
                        local other9203 = { 9203, 777, 344, { 788, 799 } }

                        -- Astra R23 #1: 344 was stored as 355 through cd 9202. It now also owns auras in 9203 and 355
                        -- owns one in 9401, so ResolveTrackedSpellID(344) names 355 or 788 depending on visit order.
                        local three = { cd9202, other9203, own9401 }
                        for _, p in ipairs({ { 1, 2, 3 }, { 1, 3, 2 }, { 2, 1, 3 }, { 2, 3, 1 }, { 3, 1, 2 }, { 3, 2, 1 } }) do
                            local label = "Astra R23 #1 (order " .. table.concat(p) .. ", "
                            useRealCatalog({ cd9202 })
                            local tint = newTint(344)
                            show(tint)
                            local copy = deepCopyLocal(tint)
                            local order = { three[p[1]], three[p[2]], three[p[3]] }
                            useRealCatalog(order)
                            for _, stage in ipairs({ "live)", "refresh)", "DeepCopy)" }) do
                                local element = stage == "DeepCopy)" and copy or tint
                                if stage == "refresh)" then refresh() elseif element == copy then show(copy) end
                                assertStored(label .. stage, element, { 355 }, { [355] = 344 })
                                assert(element.healthTint.missing[355] == true, label .. stage .. ": missing flag must stay on 355")
                                expect(label .. stage, { 344, 345, 355, 366 }, { 300, 777, 788, 799 })
                            end
                            -- Keeping the anchor must not need the rebuilding path
                            local resolves = 0
                            E.ResolveTrackedSpellID = function(sid)
                                resolves = resolves + 1
                                return savedResR22(sid)
                            end
                            E.NormalizeElement(tint)
                            E.ResolveTrackedSpellID = savedResR22
                            assert(resolves == 0, label .. "steady state): an anchored spell must stay on the fast path")
                            -- 4001 -> 4002 forces that path: 355 must stay anchored next to an entry that moves
                            order[4] = { 9700, 4001, nil, { 4002 } }
                            useRealCatalog(order)
                            local pair = newTint(355, 344)
                            pair.spells[2] = 4001
                            E.NormalizeElement(pair)
                            assertStored(label .. "with a moving entry)", pair, { 355, 4002 }, { [355] = 344, [4002] = 4001 })
                        end

                        -- Astra R23 #2: the editor must keep the same anchor. 4001 also resolves to 355 and must merge
                        -- into it instead of being held back by a claim that looks stale in one order.
                        local alias9700 = { 9700, 4001, nil, { 355 } }
                        for pass, entries in ipairs({ { cd9202, other9203, alias9700 }, { other9203, cd9202, alias9700 } }) do
                            local label = "Astra R23 #2 (order " .. pass .. ", "
                            useRealCatalog(entries)
                            local manual = newTint(355, 344)
                            for _, added in ipairs({ 9999, 344, 4001 }) do
                                addTrackedFn(fakeCtx, manual)
                                capturedMapView[added] = true
                                capturedManualCommit()
                                assertStored(label .. "manual add " .. added .. ")", manual, { 355, 9999 }, { [355] = 344 })
                                assert(manual.healthTint.missing[355] == true and manual.healthTint.missing[788] == nil,
                                    label .. "manual add " .. added .. "): missing flag must stay on 355")
                            end
                            local browse = newTint(355, 344)
                            addTrackedFn(fakeCtx, browse)
                            local function assertSelected(step, want)
                                for sid, selected in pairs(want) do
                                    assert(capturedBrowseIsSelected(sid) == selected, label .. "Browse, " .. step .. "): "
                                        .. sid .. " must be " .. (selected and "selected" or "unselected"))
                                end
                            end
                            assertSelected("saved", { [355] = true, [344] = true, [345] = true, [788] = false, [777] = false })
                            capturedBrowseToggle(788)
                            assertStored(label .. "Browse adds 788)", browse, { 355, 788 }, { [355] = 344 })
                            assertSelected("788 added", { [355] = true, [788] = true })
                            capturedBrowseToggle(788)
                            assertStored(label .. "Browse removes 788)", browse, { 355 }, { [355] = 344 })
                            show(browse)
                            expect(label .. "after Browse)", { 344, 345, 355, 366 }, { 777, 788, 799 })
                            addTrackedFn(fakeCtx, browse)
                            capturedBrowseToggle(355)
                            assertStored(label .. "Browse removes 355)", browse, {}, {})
                        end
                        -- 345's two cooldowns name different auras first, so toggling it must leave 344's entry alone in
                        -- both orders, even where both list the stored aura (366).
                        for stored, other345 in pairs({ [355] = { 9203, 345, nil, { 788, 799 } }, [366] = { 9203, 345, nil, { 366 } } }) do
                            for pass, entries in ipairs({ { cd9202, other345 }, { other345, cd9202 } }) do
                                local label = ("Astra R23 #2 (ambiguous 345, stored %d, order %d)"):format(stored, pass)
                                useRealCatalog(entries)
                                local browse = newTint(stored, 344)
                                addTrackedFn(fakeCtx, browse)
                                assert(not capturedBrowseIsSelected(345), label .. ": 345 must not claim 344's entry")
                                capturedBrowseToggle(345)
                                assert(capturedBrowseIsSelected(345) and #browse.spells == 2
                                    and browse.sourceSpells[stored] == 344 and browse.healthTint.missing[stored] == true,
                                    label .. ": toggling 345 on must add it next to 344's entry")
                                capturedBrowseToggle(345)
                                assertStored(label, browse, { stored }, { [stored] = 344 })
                            end
                        end
                        -- A second cooldown that names 355 first too, or after 345 itself, or only 345, changes nothing
                        for _, auras in ipairs({ { 355 }, { 345, 355 }, { 345 } }) do
                            for pass, entries in ipairs({ { cd9202, { 9205, 345, nil, auras } }, { { 9205, 345, nil, auras }, cd9202 } }) do
                                useRealCatalog(entries)
                                addTrackedFn(fakeCtx, newTint(355, 344))
                                assert(capturedBrowseIsSelected(345), ("Astra R23 #2 (agreeing 345, %d auras from %d, order %d): 345 must be selected")
                                    :format(#auras, auras[1], pass))
                            end
                        end
                        local savedAmbiguous = ns.CDMSpellData.HasAmbiguousAura
                        ns.CDMSpellData.HasAmbiguousAura = function() error("getter boom") end
                        addTrackedFn(fakeCtx, newTint(355, 344))
                        assert(capturedBrowseIsSelected(345), "Astra R23 #2: a throwing getter must not make 345 ambiguous")
                        ns.CDMSpellData.HasAmbiguousAura = savedAmbiguous
                        -- An origin that moved on is no valid claim: 344<-300 now points at 355, so 4001 stays raw
                        useRealCatalog({ { 9800, 300, nil, { 355 } }, alias9700 })
                        local moved = newTint(344, 300)
                        addTrackedFn(fakeCtx, moved)
                        capturedMapView[4001] = true
                        capturedManualCommit()
                        assertStored("Astra R23 #2 (moved origin)", moved, { 344, 4001 }, { [344] = 300 })

                        -- Astra R23 #3: 300 was stored for 355 and now belongs to cd 9600, whose only owner 344 also
                        -- owns 355's family in 9202. Sharing that owner must not keep 300 watched.
                        for _, auras in ipairs({ { 300, 788 }, { 300 } }) do
                            expectBothOrders("Astra R23 #3 (" .. #auras .. " auras)", { own9401 },
                                { cd9202, { 9600, 344, nil, auras } }, 355, { 344, 345, 355, 366 }, { 300, 788 })
                        end
                        -- 366 was stored for 355 the same way, but 9202 lists it next to 355, so it stays
                        expectBothOrders("Astra R23 #3 (same cooldown)", { { 9401, 355, nil, { 366 } } },
                            { cd9202, { 9600, 344, nil, { 300, 788 } } }, 355, { 344, 345, 355, 366 }, { 300, 788 })
                        -- 300 belongs to 355's own cooldown here, which says nothing about origin 344
                        expectBothOrders("Astra R23 #3 (owned by a linked aura)", nil, { cd9202, own9401 },
                            function() return newTint(300, 344) end, { 344, 345, 355, 366 }, { 300 })

                        -- Opus R23 M11: 8 is 3's override on one cooldown and an aura of 7/4 on the other. Owner 3 does
                        -- not own that second cooldown, even where it is listed as one of its auras, so it must not make
                        -- the 7/4 family look ambiguous.
                        for _, resolver in ipairs({ savedResR22, identity }) do
                            for _, auras in ipairs({ { 4, 8, 6 }, { 4, 8, 6, 3 } }) do
                                E.ResolveTrackedSpellID = resolver
                                expectBothOrders("Opus R23 M11 (" .. #auras .. " auras)", nil,
                                    { { 9301, 3, 8, { 6, 9, 5, 8 } }, { 9302, 7, 4, auras } }, 8,
                                    { 3, 4, 5, 6, 7, 8, 9 }, { 1, 2 })
                            end
                        end
                        E.ResolveTrackedSpellID = savedResR22
                    end

                    -- R25
                    do
                        local ORDERS = {
                            [2] = { { 1, 2 }, { 2, 1 } },
                            [3] = { { 1, 2, 3 }, { 1, 3, 2 }, { 2, 1, 3 }, { 2, 3, 1 }, { 3, 1, 2 }, { 3, 2, 1 } },
                        }
                        -- Runs fn(tag) under every catalog visit order of `entries`; the catalog holds `before` while
                        -- `setup` builds what fn gets as its second argument
                        local function eachOrder(label, entries, fn, before, setup)
                            for _, p in ipairs(ORDERS[#entries]) do
                                local order = {}
                                for i, from in ipairs(p) do order[i] = entries[from] end
                                if before then useRealCatalog(before) else useRealCatalog(order) end
                                local built = setup and setup()
                                useRealCatalog(order)
                                fn(label .. " (order " .. table.concat(p) .. ", ", built)
                            end
                        end
                        -- The editor as the nameplate settings page wires it: every edit refreshes the driver, which
                        -- normalizes the element and recompiles its tint, and then rebuilds the editor
                        local HOWS = { "Browse", "Add", "Enter" }
                        local ALL_HOWS = { "Browse all", unpack(HOWS) }
                        local function openEditor(element)
                            settingsStore.types.enemyNPC.auras.elements["*"] = { element }
                            local ctx = setmetatable({
                                _trackedMapViews = {}, _spellMapEditors = {}, host = {}, C = {},
                                GUI = {
                                    CreateLabel = function() return newWidget() end,
                                    CreateButton = function()
                                        browseButton = newWidget()
                                        return browseButton
                                    end,
                                },
                                AddDetailWidget = noop,
                            }, { __index = fakeCtx })
                            ctx.NotifyChanged, ctx.onChange = NP.Driver.Refresh, NP.Driver.Refresh
                            ctx.rebuild = function() addTrackedFn(ctx, element) end
                            NP.Driver.Refresh()
                            ctx.rebuild()
                        end
                        local function addSpell(how, spellID)
                            if how == "Browse" then return capturedBrowseToggle(spellID) end
                            if how == "Browse all" then return capturedBrowseAdd(spellID) end
                            spellIDBox:SetText(tostring(spellID))
                            if how == "Add" then addButton:OnClick("LeftButton") else spellIDBox:OnEnterPressed() end
                            assert(spellIDBox:GetText() == "", how .. " must take the entered spell")
                        end
                        local function assertSelected(label, want)
                            for sid, selected in pairs(want) do
                                assert(capturedBrowseIsSelected(sid) == selected, label .. ": " .. sid .. " must be "
                                    .. (selected and "selected" or "unselected"))
                            end
                        end
                        local function assertMissing(label, tint, flagged)
                            local count = 0
                            for sid in pairs(tint.healthTint.missing) do
                                count = count + 1
                                assert(sid == flagged, label .. ": unexpected missing flag on " .. sid)
                            end
                            assert(count == (flagged and 1 or 0), label .. ": the missing flag must stay on " .. tostring(flagged))
                        end
                        -- The rule's single active filter must watch exactly these spells
                        local function assertActive(label, spells)
                            local active = pA1.npDebuffTints.rules[1].active
                            assert(#active == 1, label .. ": rule must have one active filter (got " .. #active .. ")")
                            local ids, count = active[1].candidates.includeSpellIDs, 0
                            for _ in pairs(ids) do count = count + 1 end
                            for _, sid in ipairs(spells) do assert(ids[sid], label .. ": active filter must watch " .. sid) end
                            assert(count == #spells, label .. ": active filter must watch nothing else")
                        end

                        -- Astra R24 #1: 345 names 355 through cd 9202 and 788 through 9203. Next to 344's entry, which
                        -- holds 355, it has to end up in the same free slot in both orders and survive the refresh.
                        local other345 = { 9203, 345, nil, { 788, 799 } }
                        for _, how in ipairs(HOWS) do
                            eachOrder("Astra R24 #1", { cd9202, other345 }, function(tag)
                                local label = tag .. how .. ")"
                                local tint = newTint(355, 344)
                                openEditor(tint)
                                assertSelected(label .. " before", { [344] = true, [345] = false, [788] = false })
                                addSpell(how, 345)
                                for _, stage in ipairs({ " added", " refreshed", " reloaded" }) do
                                    if stage == " refreshed" then NP.Driver.Refresh() end
                                    if stage == " reloaded" then
                                        tint = deepCopyLocal(tint)
                                        openEditor(tint)
                                    end
                                    assertStored(label .. stage, tint, { 355, 788 }, { [355] = 344, [788] = 345 })
                                    assertMissing(label .. stage, tint, 355)
                                    assertSelected(label .. stage, { [344] = true, [345] = true, [788] = true, [777] = false })
                                    assertActive(label .. stage, { 345, 788, 799 })
                                    expect(label .. stage, { 344, 345, 355, 366 }, { 788, 799 })
                                end
                                addSpell(how, 9999) -- a later edit must not move either of them
                                assertStored(label .. " next edit", tint, { 355, 788, 9999 }, { [355] = 344, [788] = 345 })
                                capturedBrowseToggle(345)
                                assertStored(label .. " removed", tint, { 355, 9999 }, { [355] = 344 })
                                assertMissing(label .. " removed", tint, 355)

                                -- Both of its auras are taken: it stays stored as itself, still apart from them
                                tint = newTint(355, 344)
                                tint.spells[2] = 788
                                openEditor(tint)
                                addSpell(how, 345)
                                for _, stage in ipairs({ " added, taken", " refreshed, taken" }) do
                                    if stage == " refreshed, taken" then NP.Driver.Refresh() end
                                    assertStored(label .. stage, tint, { 345, 355, 788 }, { [355] = 344 })
                                    assertMissing(label .. stage, tint, 355)
                                    assertSelected(label .. stage, { [345] = true, [355] = true, [788] = true })
                                end
                                capturedBrowseToggle(345)
                                assertStored(label .. " removed, taken", tint, { 355, 788 }, { [355] = 344 })

                                -- With nothing in the way it takes the same aura in both orders, and 344 joins it
                                tint = newTint(9999)
                                openEditor(tint)
                                addSpell(how, 345)
                                assertStored(label .. " alone", tint, { 355, 9999 }, { [355] = 345 })
                                assertSelected(label .. " alone", { [344] = true, [345] = true, [788] = false })
                            end)

                            -- 355's holder moved on to 399 with its origin, so an edit frees the slot for 345
                            eachOrder("R25 (stale holder)", { cd9202, other345, { 9401, 300, nil, { 399 } } }, function(tag)
                                local tint = newTint(355, 300)
                                openEditor(tint)
                                addSpell(how, 345)
                                assertStored(tag .. how .. ")", tint, { 355, 399 }, { [355] = 345, [399] = 300 })
                                assertMissing(tag .. how .. ")", tint, 399)
                            end)
                        end

                        -- 4001 stands for 355 too and matches 344's entry, but never the ambiguous 345 next to it
                        eachOrder("R25 (alias of 355)", { cd9202, other345, { 9700, 4001, nil, { 355 } } }, function(tag)
                            local tint = newTint(355, 344)
                            tint.spells[2] = 788
                            openEditor(tint)
                            capturedBrowseToggle(345)
                            capturedBrowseToggle(4001)
                            assertStored(tag .. "Browse)", tint, { 355, 788 }, { [355] = 345 }) -- 345 moved into the freed slot
                        end)

                        -- Raw spells, as an imported or older profile holds them
                        local function normalized(label, spells, origins, want, wantOrigins)
                            for pass = 1, 2 do
                                local tint = newTint(spells[1])
                                tint.spells, tint.sourceSpells = {}, deepCopyLocal(origins)
                                for i, sid in ipairs(spells) do tint.spells[pass == 1 and i or #spells + 1 - i] = sid end
                                for round = 1, 2 do
                                    E.NormalizeElement(tint)
                                    table.sort(tint.spells)
                                    assertStored(label .. "spell order " .. pass .. ", round " .. round .. ")", tint,
                                        deepCopyLocal(want), wantOrigins)
                                end
                            end
                        end
                        local cd346 = { 9206, 346, nil, { 355 } }
                        eachOrder("R25 raw", { cd9202, other345, cd346 }, function(tag)
                            -- 344 and 346 have no choice and share 355; 345 gives way
                            normalized(tag, { 344, 345 }, nil, { 355, 788 }, { [355] = 344, [788] = 345 })
                            -- 344's own origin is unknown to the catalog, yet 345 is no reason to hold it back
                            normalized(tag .. "origin, ", { 344, 345 }, { [344] = 300 }, { 355, 788 }, { [355] = 300, [788] = 345 })
                        end)
                        eachOrder("R25 raw, self-listed", { cd9202, { 9203, 345, nil, { 345, 788 } } }, function(tag)
                            normalized(tag, { 344, 345 }, nil, { 355, 788 }, { [355] = 344, [788] = 345 })
                            -- 345 stored for another origin is no free choice any more, so it is held back
                            normalized(tag .. "stored 345, ", { 345, 355 }, { [345] = 300, [355] = 344 }, { 345, 355 },
                                { [345] = 300, [355] = 344 })
                        end)
                        -- Two ambiguous spells after the same auras: the lower ID picks first, the other one next
                        eachOrder("R25 raw pair", { { 9202, 345, 346, { 355 } }, { 9203, 345, 346, { 788 } } }, function(tag)
                            normalized(tag, { 345, 346 }, nil, { 355, 788 }, { [355] = 345, [788] = 346 })
                            normalized(tag .. "three, ", { 345, 346, 355 }, nil, { 346, 355, 788 }, { [788] = 345 })
                        end)
                        -- 4002 points at 345 itself, which stays raw here: they must not merge either
                        eachOrder("R25 raw chain", { cd9202, other345, { 9700, 4002, nil, { 345 } } }, function(tag)
                            normalized(tag, { 345, 355, 788, 4002 }, nil, { 345, 355, 788, 4002 }, {})
                        end)
                        -- The fixed order is the cooldown ID, not the table's: 345's lowest cooldown always wins
                        for low = 9100, 9140 do
                            useRealCatalog({ { low + 64, 345, nil, { 788 } }, { low + 7, 345, nil, { 799 } }, { low, 345, nil, { 355 } } })
                            normalized("R25 (cooldown " .. low .. ", ", { 345 }, nil, { 355 }, { [355] = 345 })
                        end

                        -- Astra R24 #2: 300 was stored for 355 and now belongs to cd 9600. The tint follows 355 only, so
                        -- 777, which stands for 300, must not match the entry, let alone delete it.
                        local gain300 = { 9600, 344, 777, { 300, 788 } }
                        local function saved300()
                            local tint = newTint(355)
                            show(tint)
                            assertStored("precondition Astra R24 #2", tint, { 300 }, { [300] = 355 })
                            return tint
                        end
                        for _, how in ipairs(HOWS) do
                            eachOrder("Astra R24 #2", { cd9202, gain300 }, function(tag, tint)
                                local label = tag .. how .. ")"
                                openEditor(tint)
                                expect(label, { 344, 345, 355, 366 }, { 300, 777, 788 })
                                assertSelected(label, { [355] = true, [345] = true, [777] = false, [300] = false,
                                    [344] = false, [788] = false })
                                addSpell(how, 777)
                                for _, stage in ipairs({ " added", " refreshed" }) do
                                    if stage == " refreshed" then NP.Driver.Refresh() end
                                    assertStored(label .. stage, tint, { 300, 777 }, { [300] = 355 })
                                    assertMissing(label .. stage, tint, 300)
                                    assertSelected(label .. stage, { [355] = true, [777] = true })
                                    assertActive(label .. stage, { 300, 344, 777, 788 })
                                    expect(label .. stage, { 344, 345, 355, 366 }, { 300, 777, 788 })
                                end
                                capturedBrowseToggle(777)
                                assertStored(label .. " removed", tint, { 300 }, { [300] = 355 })
                                assertMissing(label .. " removed", tint, 300)
                                -- 344 names 355 first, which nothing holds here
                                addSpell(how, 344)
                                assertStored(label .. " 344", tint, { 300, 355 }, { [300] = 355, [355] = 344 })
                                assertMissing(label .. " 344", tint, 300)
                            end, { own9401 }, saved300)
                        end
                        eachOrder("Astra R24 #2", { cd9202, gain300 }, function(tag, tint)
                            -- A disabled tint must not read differently
                            tint.enabled = false
                            openEditor(tint)
                            assertSelected(tag .. "disabled)", { [355] = true, [777] = false })
                            tint.enabled = true
                            -- Tracking 300 itself gives the entry back its origin's own slot
                            openEditor(tint)
                            capturedBrowseToggle(300)
                            assertStored(tag .. "Browse 300)", tint, { 300, 355 }, {})
                            assertMissing(tag .. "Browse 300)", tint, 355)
                            -- 345 stands for 355, so it takes the entry off again
                            tint = newTint(300, 355)
                            openEditor(tint)
                            capturedBrowseToggle(345)
                            assertStored(tag .. "Browse 345)", tint, {}, {})
                            -- An icon keeps showing the stored aura, and so do the tints of other pages
                            for _, field in ipairs({ "displayType", "auraType", "caps" }) do
                                local other = newTint(300, 355)
                                local ctx = setmetatable({ _trackedMapViews = {} }, { __index = fakeCtx })
                                if field == "displayType" then other.displayType = "icon"
                                elseif field == "auraType" then other.auraType = "HELPFUL"
                                else ctx.caps = {} end
                                addTrackedFn(ctx, other)
                                assertSelected(tag .. "other " .. field .. ")", { [777] = true, [300] = true, [345] = false })
                            end
                            -- Without the nameplate module there is no tint to ask
                            local savedNP = ns.QUI_Nameplates
                            ns.QUI_Nameplates = nil
                            addTrackedFn(fakeCtx, newTint(300, 355))
                            local ok, selected = pcall(capturedBrowseIsSelected, 777)
                            ns.QUI_Nameplates = savedNP
                            assert(ok and selected, tag .. "no nameplates): Browse must fall back to the stored spell")
                        end, { own9401 }, saved300)
                        -- 300 became an ability itself, before anything normalized the saved element
                        eachOrder("R25 (300 now an ability)", { cd9202, { 9600, 300, nil, { 788 } } }, function(tag, tint)
                            local ctx = setmetatable({ _trackedMapViews = {} }, { __index = fakeCtx })
                            ctx.NotifyChanged = NP.Driver.Refresh
                            addTrackedFn(ctx, tint)
                            assertSelected(tag .. "Browse)", { [355] = true, [300] = false, [788] = false })
                            capturedBrowseToggle(300)
                            assertStored(tag .. "Browse adds 300)", tint, { 300, 788 }, { [788] = 355 })
                            assertMissing(tag .. "Browse adds 300)", tint, 788)
                            assertActive(tag .. "Browse adds 300)", { 300, 788 })
                            expect(tag .. "Browse adds 300)", { 344, 345, 355, 366 }, { 300, 788 })
                        end, { own9401 }, saved300)
                        -- 300 is free: the tint still watches it next to 355, and so does Browse
                        eachOrder("R25 (300 not reassigned)", { cd9202, { 9203, 777, nil, { 788 } } }, function(tag, tint)
                            openEditor(tint)
                            expect(tag .. "Browse)", { 300, 344, 345, 355, 366 }, { 777, 788 })
                            assertSelected(tag .. "Browse)", { [300] = true, [355] = true, [777] = false })
                        end, { own9401 }, saved300)

                        -- Opus R24 P3 #1: 4100's cooldowns list the same two auras but each names another one first, so it
                        -- is as ambiguous as with different auras
                        for stored, free in pairs({ [355] = 366, [366] = 355 }) do
                            eachOrder("Opus R24 P3 #1, stored " .. stored,
                                { cd9202, { 9206, 4100, nil, { 355, 366 } }, { 9207, 4100, nil, { 366, 355 } } }, function(tag)
                                    local tint = newTint(stored, 344)
                                    openEditor(tint)
                                    assertSelected(tag .. "Browse)", { [4100] = false, [344] = true })
                                    capturedBrowseToggle(4100)
                                    assertStored(tag .. "Browse adds 4100)", tint, { 355, 366 }, { [stored] = 344, [free] = 4100 })
                                    assertMissing(tag .. "Browse adds 4100)", tint, stored)
                                end)
                        end

                        -- R26: a spell entered by hand has to be added although its slot already holds another
                        -- origin's entry, exactly like Browse adds it
                        local function eachStage(label, tint, check)
                            for _, stage in ipairs({ " added", " refreshed", " reloaded" }) do
                                if stage == " refreshed" then NP.Driver.Refresh() end
                                if stage == " reloaded" then
                                    tint = deepCopyLocal(tint)
                                    openEditor(tint)
                                end
                                check(label .. stage, tint)
                            end
                            return tint
                        end
                        for _, how in ipairs(HOWS) do
                            -- Astra R25, 300 <- 355: 300 was stored for 355 and belongs to 344/777 now
                            eachOrder("Astra R25 #1", { cd9202, gain300 }, function(tag, tint)
                                local label = tag .. how .. ")"
                                openEditor(tint)
                                assertSelected(label .. " before", { [300] = false, [355] = true })
                                addSpell(how, 300)
                                local function check(at, el)
                                    assertStored(at, el, { 300, 355 }, {})
                                    assertMissing(at, el, 355)
                                    assertSelected(at, { [300] = true, [355] = true })
                                    assertActive(at, { 300, 344, 777, 788 })
                                    expect(at, { 344, 345, 355, 366 }, { 300, 777, 788 })
                                end
                                tint = eachStage(label, tint, check)
                                if how ~= "Browse" then
                                    -- Both are selected now, so entering either again changes nothing
                                    for _, again in ipairs({ 300, 355 }) do
                                        addSpell(how, again)
                                        tint = eachStage(label .. " again " .. again, tint, check)
                                    end
                                end
                                capturedBrowseToggle(300)
                                assertStored(label .. " removed", tint, { 355 }, {})
                            end, { own9401 }, saved300)

                            -- Astra R25, 345 <- 300 next to 355 <- 344: 345 is an ability of its own now
                            eachOrder("Astra R25 #2", { cd9202, { 9203, 345, nil, { 788, 799 } }, { 9600, 400, nil, { 300 } } },
                                function(tag, tint)
                                    local label = tag .. how .. ")"
                                    openEditor(tint)
                                    assertStored(label .. " before", tint, { 345, 355 }, { [345] = 300, [355] = 344 })
                                    assertSelected(label .. " before", { [300] = true, [344] = true, [345] = false })
                                    addSpell(how, 345)
                                    local function check(at, el)
                                        assertStored(at, el, { 345, 355, 788 }, { [345] = 300, [355] = 344, [788] = 345 })
                                        assertMissing(at, el, 345)
                                        assertSelected(at, { [300] = true, [344] = true, [345] = true, [788] = true })
                                    end
                                    tint = eachStage(label, tint, check)
                                    if how ~= "Browse" then
                                        -- 345 is selected now, and 300 is the origin of the entry that holds its slot
                                        for _, again in ipairs({ 345, 300, 344, 788 }) do
                                            addSpell(how, again)
                                            tint = eachStage(label .. " again " .. again, tint, check)
                                        end
                                    end
                                    capturedBrowseToggle(345)
                                    assertStored(label .. " removed", tint, { 345, 355 }, { [345] = 300, [355] = 344 })
                                    assertMissing(label .. " removed", tint, 345)
                                end, { { 9202, 344, nil, { 355, 366 } }, { 9600, 300, nil, { 345 } } }, function()
                                    local tint = newTint(300)
                                    tint.spells[2] = 344
                                    show(tint)
                                    assertStored("precondition Astra R25 #2", tint, { 345, 355 }, { [345] = 300, [355] = 344 })
                                    return tint
                                end)

                            -- 355's holder moved on to 399 with its origin and keeps its own flags and sound there,
                            -- not the leftover one of 399
                            eachOrder("R26 (stale holder)", { { 9401, 300, nil, { 399 } }, { 9402, 777, nil, { 788 } } }, function(tag)
                                local label = tag .. how .. ")"
                                local tint = newTint(355, 300)
                                tint.onlyMineSpells = { [355] = false }
                                tint.auraSounds = { [300] = { added = "Own" }, [399] = { added = "Leftover" } }
                                openEditor(tint)
                                assertSelected(label .. " before", { [300] = true, [355] = false })
                                addSpell(how, 355)
                                eachStage(label, tint, function(at, el)
                                    assertStored(at, el, { 355, 399 }, { [399] = 300 })
                                    assertMissing(at, el, 399)
                                    assert(el.onlyMineSpells[399] == false and el.onlyMineSpells[355] == nil, at .. ": Only Mine must move to 399")
                                    assert(el.auraSounds[399].added == "Own" and el.auraSounds[355] == nil, at .. ": 399 must keep its own sound")
                                end)
                                if how ~= "Browse" then
                                    -- A spell with a slot of its own is still added by the rebase, which moves 355 along
                                    tint = newTint(355, 300)
                                    openEditor(tint)
                                    addSpell(how, 9999)
                                    assertStored(label .. " unrelated", tint, { 399, 9999 }, { [399] = 300 })
                                    -- A secret spell in the list must be skipped, not compared
                                    tint = newTint(355, 300)
                                    table.insert(tint.spells, 1, SecretSentinel.MakeSecretSentinel("r26Spell"))
                                    openEditor(tint)
                                    addSpell(how, 355)
                                    assertStored(label .. " next to a secret", tint, { 355, 399 }, { [399] = 300 })
                                    -- The entry stands for 399 now, so entering that only moves it there
                                    tint = newTint(355, 300)
                                    openEditor(tint)
                                    assertSelected(label .. " before 399", { [399] = true })
                                    addSpell(how, 399)
                                    assertStored(label .. " 399", tint, { 399 }, { [399] = 300 })
                                    assertMissing(label .. " 399", tint, 399)
                                    -- The taken slot has to be found behind a lower spell too
                                    tint = newTint(355, 300)
                                    table.insert(tint.spells, 1, 1)
                                    openEditor(tint)
                                    addSpell(how, 355)
                                    assertStored(label .. " after a lower spell", tint, { 1, 355, 399 }, { [399] = 300 })
                                    assertMissing(label .. " after a lower spell", tint, 399)
                                end
                            end)
                        end

                        -- R27: a spell that an entry stands for already must not get a second one by hand, which would
                        -- watch the same auras as Active next to the first one's Missing: Any always matches, All never
                        for _, how in ipairs({ "Add", "Enter" }) do
                            for _, match in ipairs({ "any", "all" }) do
                                local function unchanged(label, tint, enter, spell, origin, hides, keeps)
                                    label = label .. how .. ", " .. match .. ")"
                                    tint = deepCopyLocal(tint)
                                    tint.healthTint.match = match
                                    openEditor(tint)
                                    for _, entered in ipairs(enter) do
                                        assertSelected(label .. " before", { [entered] = true })
                                        addSpell(how, entered)
                                        tint = eachStage(label .. " " .. entered, tint, function(at, el)
                                            assertStored(at, el, { spell }, { [spell] = origin })
                                            assertMissing(at, el, spell)
                                            assertSelected(at, { [entered] = true })
                                            local rule = pA1.npDebuffTints.rules[1]
                                            assert(#rule.active == 0 and #rule.missing == 1, at .. ": rule must only have the missing condition")
                                            expect(at, hides, keeps)
                                        end)
                                    end
                                end
                                -- Astra R26: 300 was stored for 355 and belongs to 777 now, while 345 stands for 355
                                eachOrder("Astra R26", { { 9202, 345, nil, { 355 } }, { 9600, 777, nil, { 300 } } }, function(tag, tint)
                                    unchanged(tag, tint, { 345, 355 }, 300, 355, { 345, 355 }, { 300, 777 })
                                end, { own9401 }, saved300)
                                eachOrder("Astra R26, shared owner", { cd9202, gain300 }, function(tag, tint)
                                    unchanged(tag, tint, { 345, 355 }, 300, 355, { 344, 345, 355, 366 }, { 300, 777, 788 })
                                end, { own9401 }, saved300)
                                -- 355 <- 344: the origin itself, its override and the stored spell
                                eachOrder("R27 (355 for 344)", { cd9202, cd9203 }, function(tag)
                                    unchanged(tag, newTint(355, 344), { 344, 345, 355 }, 355, 344, { 344, 345, 355, 366 }, { 777, 788, 799 })
                                end)
                            end
                        end

                        -- R28
                        do
                            local function setOf(ids)
                                local list = {}
                                for sid in pairs(ids) do list[#list + 1] = sid end
                                table.sort(list)
                                return table.concat(list, " ")
                            end
                            -- What the compiled rule says when exactly the auras in `present` are up
                            local function matches(rule, present)
                                local function anyPresent(ids)
                                    for sid in pairs(present) do if ids[sid] then return true end end
                                    return false
                                end
                                local results = {}
                                for _, condition in ipairs(rule.missing) do results[#results + 1] = not anyPresent(condition.ids) end
                                for _, spec in ipairs(rule.active) do
                                    results[#results + 1] = anyPresent(spec.candidates.includeSpellIDs)
                                end
                                for _, result in ipairs(results) do
                                    if result ~= rule.all then return result end
                                end
                                return rule.all
                            end
                            -- The rule must follow want(present) in every state of the auras, so it can neither match
                            -- always nor never
                            local function assertRule(label, auras, want)
                                local rule = pA1.npDebuffTints.rules[1]
                                for bits = 0, 2 ^ #auras - 1 do
                                    local present = {}
                                    for i, sid in ipairs(auras) do
                                        present[sid] = math.floor(bits / 2 ^ (i - 1)) % 2 == 1 or nil
                                    end
                                    assert(matches(rule, present) == want(present),
                                        label .. ": wrong match with {" .. setOf(present) .. "} up")
                                end
                            end
                            -- The spells of every missing condition and active filter, in spell order. Any has one filter.
                            local function assertWatched(label, missing, active)
                                local rule = pA1.npDebuffTints.rules[1]
                                local got = { missing = {}, active = {} }
                                for i, condition in ipairs(rule.missing) do got.missing[i] = setOf(condition.ids) end
                                for i, spec in ipairs(rule.active) do got.active[i] = setOf(spec.candidates.includeSpellIDs) end
                                for kind, want in pairs({ missing = missing, active = active }) do
                                    want, got[kind] = table.concat(want, ", "), table.concat(got[kind], ", ")
                                    assert(got[kind] == want, ("%s: %s must be {%s} (got {%s})"):format(label, kind, want, got[kind]))
                                end
                            end

                            for _, how in ipairs(HOWS) do
                                -- 366 <- 888 holds the slot of 366, whose own aura 799 is tracked without an origin
                                eachOrder("R28 (taken slot)", { { 9202, 888, nil, { 366 } }, { 9203, 777, nil, { 799, 788 } },
                                    { 9204, 366, nil, { 799 } } }, function(tag)
                                    local label = tag .. how .. ")"
                                    local tint = newTint(366, 888)
                                    tint.spells[2] = 799
                                    openEditor(tint)
                                    assertSelected(label .. " before", { [888] = true, [799] = true, [366] = false })
                                    addSpell(how, 366)
                                    eachStage(label, tint, function(at, el)
                                        assertStored(at, el, { 366, 799 }, { [366] = 888, [799] = 366 })
                                        assertMissing(at, el, 366)
                                        assertSelected(at, { [888] = true, [799] = true, [366] = true })
                                    end)
                                end)

                                -- 366 stands for 799 and is watched along with it, even though 366 <- 345 has the stronger
                                -- claim to it. So entering it changes nothing.
                                eachOrder("R28 (claimed next door)", { { 9202, 366, 345, { 366, 799 } }, own9401 }, function(tag)
                                    local label = tag .. how .. ")"
                                    local tint = newTint(366, 345)
                                    tint.spells[2] = 799
                                    openEditor(tint)
                                    assertSelected(label, { [345] = true, [366] = true, [799] = true })
                                    if how ~= "Browse" then
                                        addSpell(how, 366)
                                        assertStored(label, tint, { 366, 799 }, { [366] = 345 })
                                    end
                                end)

                                -- 345 could mean either aura, so it does not become the origin of one of them
                                eachOrder("R28 (both auras taken)", { cd9202, other345 }, function(tag)
                                    local label = tag .. how .. ")"
                                    local tint = newTint(355)
                                    tint.spells[2] = 788
                                    openEditor(tint)
                                    addSpell(how, 345)
                                    eachStage(label, tint, function(at, el) assertStored(at, el, { 345, 355, 788 }, {}) end)
                                end)
                            end

                            local shares355 = { 9203, 777, nil, { 355, 788 } }
                            for _, match in ipairs({ "any", "all" }) do
                                for _, how in ipairs(HOWS) do
                                    local function opened(tint)
                                        tint.healthTint.match = match
                                        openEditor(tint)
                                        return tint
                                    end
                                    -- Astra R27 #1: two unrelated cooldowns share 355, so the tint watches it alone. Entering
                                    -- an ability of either says which one is meant.
                                    for entered, case in pairs({
                                        [777] = { { 355, 777, 788 }, { 344, 345, 366 } },
                                        [344] = { { 344, 345, 355, 366 }, { 777, 788 } },
                                        [345] = { { 344, 345, 355, 366 }, { 777, 788 } },
                                    }) do
                                        eachOrder("Astra R27 #1", { cd9202, shares355 }, function(tag)
                                            local label = ("%s%s, %s) %d"):format(tag, how, match, entered)
                                            local tint = newTint(355)
                                            tint.onlyMineSpells, tint.auraSounds = { [355] = false }, { [355] = { added = "Own" } }
                                            opened(tint)
                                            assertSelected(label .. " before", { [355] = true, [777] = false, [344] = false, [345] = false })
                                            expect(label .. " before", { 355 }, { 344, 345, 366, 777, 788 })
                                            addSpell(how, entered)
                                            tint = eachStage(label, tint, function(at, el)
                                                assertStored(at, el, { 355 }, { [355] = entered })
                                                assertMissing(at, el, 355)
                                                assertSelected(at, { [355] = true, [entered] = true })
                                                assert(el.onlyMineSpells[355] == false and el.auraSounds[355].added == "Own",
                                                    at .. ": 355 must keep its settings")
                                                local rule = pA1.npDebuffTints.rules[1]
                                                assert(#rule.active == 0 and #rule.missing == 1, at .. ": must stay one condition")
                                                expect(at, case[1], case[2])
                                            end)
                                            capturedBrowseToggle(entered)
                                            assertStored(label .. " removed", tint, {}, {})
                                        end)
                                    end

                                    -- The same next to a saved origin, which 777 cannot replace: it gets a condition of its
                                    -- own that leaves 355 to the first one. 4001 names no aura beyond 355, so it adds nothing.
                                    local function besideOrigin(label, entries, tint, stored, origin, want, wantOrigins, watched, before, setup)
                                        eachOrder(label, entries, function(tag, saved)
                                            local at = ("%s%s, %s)"):format(tag, how, match)
                                            local el = opened(saved or tint())
                                            assertStored(at .. " before", el, { stored }, { [stored] = origin })
                                            assertSelected(at .. " before", { [355] = true, [777] = false, [4001] = true })
                                            if how ~= "Browse" then
                                                addSpell(how, 4001)
                                                assertStored(at .. " 4001", el, { stored }, { [stored] = origin })
                                            end
                                            addSpell(how, 777)
                                            el = eachStage(at, el, function(stage, now)
                                                assertStored(stage, now, deepCopyLocal(want), wantOrigins)
                                                assertMissing(stage, now, stored)
                                                assertSelected(stage, { [355] = true, [777] = true })
                                                assertWatched(stage, { watched[1] }, { watched[2] })
                                                assertRule(stage, { 355, 788 }, function(up)
                                                    if match == "any" then return not up[355] or up[788] == true end
                                                    return not up[355] and up[788] == true
                                                end)
                                            end)
                                            capturedBrowseToggle(777)
                                            assertStored(at .. " removed", el, { stored }, { [stored] = origin })
                                            assertMissing(at .. " removed", el, stored)
                                        end, before, setup)
                                    end
                                    local names355 = { 9700, 4001, nil, { 355 } }
                                    besideOrigin("Astra R27 #1, unknown origin", { cd9202, shares355, names355 },
                                        function() return newTint(355, 4300) end, 355, 4300, { 355, 777 }, { [355] = 4300 },
                                        { "355 4300", "777 788" })
                                    besideOrigin("Astra R27 #1, reassigned", { shares355, names355, { 9600, 344, nil, { 300 } } }, nil,
                                        300, 355, { 300, 355 }, { [300] = 355, [355] = 777 },
                                        { "355", "777 788" }, { own9401 }, saved300)

                                    -- Astra R27 #2: 355 and 366 are linked by one cooldown. Alone, either one watches the
                                    -- whole family (Astra R20 #1). Next to each other they stay two different conditions.
                                    for tracked, added in pairs({ [355] = 366, [366] = 355 }) do
                                        eachOrder("Astra R27 #2", { cd9202, cd9203 }, function(tag)
                                            local label = ("%s%s, %s) %d + %d"):format(tag, how, match, tracked, added)
                                            local tint = opened(newTint(tracked))
                                            assertSelected(label .. " before", { [tracked] = true, [added] = false,
                                                [345] = tracked == 355 })
                                            expect(label .. " before", { 344, 345, 355, 366 }, { 777, 788, 799 })
                                            if how ~= "Browse" and tracked == 355 then
                                                -- 345 names 355 and is watched along with it already
                                                addSpell(how, 345)
                                                assertStored(label .. " 345", tint, { 355 }, {})
                                            end
                                            addSpell(how, added)
                                            local family = { [355] = "344 345 355", [366] = "344 345 366" }
                                            tint = eachStage(label, tint, function(at, el)
                                                assertStored(at, el, { 355, 366 }, {})
                                                assertMissing(at, el, tracked)
                                                assertSelected(at, { [355] = true, [366] = true })
                                                assertWatched(at, { family[tracked] }, { family[added] })
                                                assertRule(at, { 355, 366 }, function(up)
                                                    if match == "any" then return not up[tracked] or up[added] == true end
                                                    return not up[tracked] and up[added] == true
                                                end)
                                            end)
                                            -- Two conditions that want the same still count on their own
                                            for _, missing in ipairs({ {}, { [355] = true, [366] = true } }) do
                                                tint.healthTint.missing = missing
                                                NP.Driver.Refresh()
                                                local both = { family[355], family[366] }
                                                local filters = match == "any" and { "344 345 355 366" } or both
                                                assertWatched(label .. " same way", missing[355] and both or {}, missing[355] and {} or filters)
                                                assertRule(label .. " same way", { 355, 366 }, function(up)
                                                    local a, b = up[355] == true, up[366] == true
                                                    if missing[355] then a, b = not a, not b end
                                                    if match == "any" then return a or b end
                                                    return a and b
                                                end)
                                            end
                                            tint.healthTint.missing = { [tracked] = true }
                                            NP.Driver.Refresh()
                                            capturedBrowseToggle(added)
                                            assertStored(label .. " removed", tint, { tracked }, {})
                                            expect(label .. " removed", { 344, 345, 355, 366 }, { 777, 788, 799 })
                                        end)
                                    end

                                    -- 344 names 366 as well, so it only gives it up to an entry that wants the opposite
                                    eachOrder("R28 (366 next to 344)", { cd9202, cd9203 }, function(tag)
                                        local label = ("%s%s, %s)"):format(tag, how, match)
                                        local tint = opened(newTint(355, 344))
                                        assertSelected(label .. " before", { [344] = true, [366] = false })
                                        addSpell(how, 366)
                                        tint = eachStage(label, tint, function(at, el)
                                            assertStored(at, el, { 355, 366 }, { [355] = 344 })
                                            assertMissing(at, el, 355)
                                            assertWatched(at, { "344 345 355" }, { "344 345 366" })
                                        end)
                                        for _, missing in ipairs({ {}, { [355] = true, [366] = true } }) do
                                            tint.healthTint.missing = missing
                                            NP.Driver.Refresh()
                                            local both = { "344 345 355 366", "344 345 366" }
                                            local filters = match == "any" and { "344 345 355 366" } or both
                                            assertWatched(label .. " same way", missing[355] and both or {}, missing[355] and {} or filters)
                                        end
                                    end)
                                end

                                -- 300 only follows 355, so it keeps that aura and leaves 344 the other one
                                eachOrder("R28 (344 next to 355)", { cd9202, gain300 }, function(tag, tint)
                                    tint.healthTint.match = match
                                    openEditor(tint)
                                    addSpell("Add", 344)
                                    eachStage(tag .. match .. ")", tint, function(at, el)
                                        assertStored(at, el, { 300, 355 }, { [300] = 355, [355] = 344 })
                                        assertWatched(at, { "344 345 355" }, { "344 345 366" })
                                    end)
                                end, { own9401 }, saved300)
                            end

                            -- 300 follows 355 and 366 is tracked itself, both Active, so nothing of 344's is left to be Missing.
                            -- That cannot be told apart: 344 keeps its auras instead of watching none of them.
                            eachOrder("R28 (nothing left)", { cd9202, { 9600, 777, nil, { 300 } } }, function(tag)
                                local tint = newTint(355, 344)
                                tint.spells = { 300, 355, 366 }
                                tint.sourceSpells[300] = 355
                                tint.healthTint.match = "all"
                                show(tint)
                                assertStored(tag .. "stored)", tint, { 300, 355, 366 }, { [300] = 355, [355] = 344 })
                                assertWatched(tag .. "watched)", { "344 345 355 366" }, { "344 345 355", "344 345 366" })
                            end)

                            -- 344 names nothing but 788 any more, which 345 is stored as. 345 has other auras to go by.
                            eachOrder("R28 (only aura)", { { 9202, 345, 344, { 788 } }, { 9203, 888, 345, { 366, 799, 788 } } }, function(tag)
                                local tint = newTint(366, 344)
                                tint.spells[2], tint.sourceSpells[788] = 788, 345
                                show(tint)
                                assertStored(tag .. "stored)", tint, { 366, 788 }, { [366] = 344, [788] = 345 })
                                assertWatched(tag .. "watched)", { "344 345 788" }, { "344 345 366 799 888" })
                                assertRule(tag .. "rule)", { 366, 788, 799 }, function(up)
                                    return not up[788] or up[366] == true or up[799] == true
                                end)
                            end)

                            -- 344 and 4100 name the same two auras, so each one goes by the aura it is stored as
                            eachOrder("R28 (same auras)",
                                { cd9202, { 9206, 4100, nil, { 355, 366 } }, { 9207, 4100, nil, { 366, 355 } } }, function(tag)
                                    local tint = newTint(355, 344)
                                    openEditor(tint)
                                    capturedBrowseToggle(4100)
                                    assertStored(tag .. "stored)", tint, { 355, 366 }, { [355] = 344, [366] = 4100 })
                                    assertWatched(tag .. "watched)", { "344 345 355" }, { "366 4100" })
                                end)

                            -- 355 stands for its own aura 300 here and is one of 344's as well. Both are Missing, so it keeps itself.
                            eachOrder("R28 (ability is an aura)", { own9401, linking9202 }, function(tag)
                                local tint = newTint(300, 355)
                                tint.spells[2], tint.sourceSpells[355], tint.healthTint.missing[355] = 355, 344, true
                                show(tint)
                                assertStored(tag .. "stored)", tint, { 300, 355 }, { [300] = 355, [355] = 344 })
                                assertWatched(tag .. "watched)", { "300 344 345 355", "344 345 355 366" }, {})
                            end)

                            -- The strongest claim counts, not the last one: 366 <- 4100 names 355 as well, but 355 <- 344
                            -- holds it, so 788 <- 345 has to leave it out
                            useRealCatalog({ { 9202, 344, nil, { 355 } }, { 9203, 345, nil, { 788, 355 } }, { 9204, 4100, nil, { 366, 355 } } })
                            local ranked = newTint(788, 345)
                            ranked.spells = { 355, 366, 788 }
                            ranked.sourceSpells[355], ranked.sourceSpells[366] = 344, 4100
                            ranked.healthTint.match = "all"
                            show(ranked)
                            assertWatched("R28 (strongest claim)", { "345 788" }, { "344 355", "355 366 4100" })

                            -- Without a tint to ask, Browse matches 777 by its aura as before
                            useRealCatalog({ cd9202, shares355 })
                            local savedNP = ns.QUI_Nameplates
                            for _, unasked in ipairs({ "caps", "module", "getter" }) do
                                local ctx = setmetatable({ _trackedMapViews = {} }, { __index = fakeCtx })
                                local savedGetter = NP.DebuffTints.GetWatchedSpells
                                if unasked == "caps" then ctx.caps = {} end
                                if unasked == "module" then ns.QUI_Nameplates = nil end
                                if unasked == "getter" then NP.DebuffTints.GetWatchedSpells = function() error("getter boom") end end
                                addTrackedFn(ctx, newTint(355))
                                local ok, selected = pcall(capturedBrowseIsSelected, 777)
                                ns.QUI_Nameplates, NP.DebuffTints.GetWatchedSpells = savedNP, savedGetter
                                assert(ok and selected, "R28 (no " .. unasked .. "): Browse must fall back to the aura")
                            end

                            -- Opus R27 P3: removing a spell from the list passes no ID, so there is nothing to look up
                            useRealCatalog({ cd9202, cd9203 })
                            local removal = newTint(355, 344)
                            removal.spells[2] = 9999
                            openEditor(removal)
                            local savedIdentity, lookups = E.ResolveTrackedSpellIdentity, 0
                            E.ResolveTrackedSpellIdentity = function(sid)
                                lookups = lookups + 1
                                return savedIdentity(sid)
                            end
                            capturedMapView[355] = nil
                            capturedManualCommit(nil)
                            E.ResolveTrackedSpellIdentity = savedIdentity
                            assert(lookups == 0, "Opus R27 P3: a removal must not scan the selection")
                            assertStored("Opus R27 P3", removal, { 9999 }, {})
                            assertMissing("Opus R27 P3", removal, nil)

                            -- R29: 344/345 -> {355, 366} and 777 -> {355, 788} share 355, so a tint has to keep both
                            do
                                -- A settled element stays as it is without allocating
                                local function assertSteady(label, tint)
                                    local before = table.concat(tint.spells, " ")
                                    local jitWasOn = jit and jit.status and jit.status()
                                    if jitWasOn then jit.off() end -- compiling a trace allocates too
                                    collectgarbage("stop")
                                    E.NormalizeElement(tint) -- Lua 5.1 shrinks the stack when it collects, and has to grow it again
                                    local start = collectgarbage("count")
                                    for _ = 1, 20 do E.NormalizeElement(tint) end
                                    local bytes = (collectgarbage("count") - start) * 1024 / 20
                                    collectgarbage("restart")
                                    if jitWasOn then jit.on() end
                                    assert(table.concat(tint.spells, " ") == before, label .. ": a settled element must not change")
                                    assert(bytes == 0, ("%s: a settled element must not allocate (got %.1f B/call)"):format(label, bytes))
                                end
                                local tint777 = "355 777 788"
                                local rest777, own355, rest355 = "777 788", "344 345 355 366", "344 345 366"

                                for _, match in ipairs({ "any", "all" }) do
                                    local filters344 = match == "any" and { "344 345 355 366 777 788" } or nil
                                    -- first Missing next to second Active, by the auras that tell them apart
                                    local function follows(label, own, other)
                                        assertRule(label, { 355, 366, 788 }, function(up)
                                            local gone, there = not (up[355] or up[own]), up[other] == true
                                            if match == "any" then return gone or there end
                                            return gone and there
                                        end)
                                    end
                                    for _, how in ipairs(HOWS) do
                                        local function assertEditable(label, tint, stored, origins, missing)
                                            for _, sid in ipairs({ 344, 345, 355, 777 }) do
                                                assertSelected(label, { [sid] = true })
                                                if how ~= "Browse" then
                                                    addSpell(how, sid)
                                                    assertStored(label .. " again " .. sid, tint, deepCopyLocal(stored), origins)
                                                    assertMissing(label .. " again " .. sid, tint, missing)
                                                end
                                            end
                                        end

                                        -- Astra R28 #1: 355 <- 777 watches nothing of 344's, so it must not stand for it
                                        eachOrder("Astra R28 #1", { cd9202, shares355 }, function(tag)
                                            for _, entered in ipairs({ 344, 345 }) do
                                                local label = ("%s%s, %s) %d"):format(tag, how, match, entered)
                                                local tint = newTint(355)
                                                tint.healthTint.match = match
                                                openEditor(tint)
                                                addSpell(how, 777)
                                                assertStored(label .. " before", tint, { 355 }, { [355] = 777 })
                                                assertSelected(label .. " before", { [355] = true, [777] = true, [344] = false,
                                                    [345] = false, [366] = false, [788] = false })
                                                addSpell(how, entered)
                                                tint = eachStage(label, tint, function(at, el)
                                                    assertStored(at, el, { entered, 355 }, { [355] = 777 })
                                                    assertMissing(at, el, 355)
                                                    assertWatched(at, { tint777 }, { rest355 })
                                                    follows(at, 788, 366)
                                                end)
                                                assertEditable(label, tint, { entered, 355 }, { [355] = 777 }, 355)
                                                assertSteady(label, tint)
                                                -- Two conditions that want the same still count on their own
                                                for _, missing in ipairs({ {}, { [entered] = true, [355] = true } }) do
                                                    tint.healthTint.missing = missing
                                                    NP.Driver.Refresh()
                                                    assertStored(label .. " same way", tint, { entered, 355 }, { [355] = 777 })
                                                    local both = { own355, tint777 }
                                                    assertWatched(label .. " same way", missing[355] and both or {},
                                                        missing[355] and {} or filters344 or both)
                                                end
                                                tint.healthTint.missing = { [355] = true }
                                                NP.Driver.Refresh()
                                                local copy = deepCopyLocal(tint)
                                                capturedBrowseToggle(entered)
                                                assertStored(label .. " removed", tint, { 355 }, { [355] = 777 })
                                                assertMissing(label .. " removed", tint, 355)
                                                -- 355 names the entry that is stored as it, not both. The other one gets the slot.
                                                openEditor(copy)
                                                capturedBrowseToggle(355)
                                                assertStored(label .. " 355 removed", copy, { 355 }, { [355] = entered })
                                                assertMissing(label .. " 355 removed", copy, nil)
                                                assertActive(label .. " 355 removed", { 344, 345, 355, 366 })
                                            end
                                            -- 355 <- 344 watches all of 345's auras as well, so it does stand for both
                                            local tint = newTint(355, 344)
                                            openEditor(tint)
                                            assertSelected(tag .. "own family)", { [344] = true, [345] = true, [355] = true, [777] = false })
                                        end)

                                        -- Astra R28 #2: 777 was added while the catalog did not know 344. Both have to outlive its return.
                                        local swapped = { 9202, 444, 445, { 355, 366 } }
                                        for order, p in ipairs({ { 1, 2 }, { 2, 1 } }) do
                                            local known, unknown = { cd9202, shares355 }, { swapped, shares355 }
                                            known, unknown = { known[p[1]], known[p[2]] }, { unknown[p[1]], unknown[p[2]] }
                                            local label = ("Astra R28 #2 (order %d, %s, %s)"):format(order, how, match)
                                            local tint = newTint(344)
                                            tint.healthTint.match = match
                                            useRealCatalog(known)
                                            openEditor(tint)
                                            assertStored(label .. " before", tint, { 355 }, { [355] = 344 })
                                            useRealCatalog(unknown)
                                            openEditor(tint)
                                            addSpell(how, 777)
                                            eachStage(label .. " swapped", tint, function(at, el)
                                                assertStored(at, el, { 355, 777 }, { [355] = 344 })
                                                assertMissing(at, el, 355)
                                                assertWatched(at, { "344 355" }, { rest777 })
                                            end)
                                            assertSteady(label .. " swapped", tint)
                                            useRealCatalog(known)
                                            assertWatched(label .. " live", { own355 }, { rest777 })
                                            openEditor(tint)
                                            tint = eachStage(label .. " restored,", tint, function(at, el)
                                                assertStored(at, el, { 355, 777 }, { [355] = 344 })
                                                assertMissing(at, el, 355)
                                                assertWatched(at, { own355 }, { rest777 })
                                                follows(at, 366, 788)
                                            end)
                                            assertEditable(label, tint, { 355, 777 }, { [355] = 344 }, 355)
                                            assertSteady(label, tint)
                                            capturedBrowseToggle(355)
                                            assertStored(label .. " 355 removed", tint, { 355 }, { [355] = 777 })
                                            assertMissing(label .. " 355 removed", tint, nil)
                                            assertActive(label .. " 355 removed", { 355, 777, 788 })
                                        end
                                    end
                                end

                                -- What saved spells settle to, in whatever order they are listed and the catalog is visited.
                                -- `with` holds the element's other fields.
                                local function settles(label, spells, origins, with, want, wantOrigins)
                                    local function check(at, order)
                                        local tint = newTint(order[1])
                                        tint.spells, tint.sourceSpells, tint.healthTint.missing = order, deepCopyLocal(origins), {}
                                        for key, value in pairs(with) do
                                            tint[key] = deepCopyLocal(value)
                                            if value == "none" then tint[key] = nil end
                                        end
                                        for round = 1, 2 do
                                            E.NormalizeElement(tint)
                                            local sorted = { spells = deepCopyLocal(tint.spells), sourceSpells = tint.sourceSpells }
                                            table.sort(sorted.spells)
                                            assertStored(at .. " round " .. round, sorted, deepCopyLocal(want), wantOrigins)
                                        end
                                        return tint
                                    end
                                    for _, p in ipairs(#spells == 2 and ORDERS[2] or ORDERS[3]) do
                                        local order = {}
                                        for i, from in ipairs(p) do order[i] = spells[from] end
                                        assertSteady(label .. " " .. table.concat(p), check(label .. " " .. table.concat(p), order))
                                    end
                                end
                                eachOrder("R29", { cd9202, shares355, { 9204, 700, nil, { 355, 789 } } }, function(tag)
                                    -- The lowest spell takes the aura, unless an entry is stored as it already
                                    settles(tag .. "raw pair)", { 344, 777 }, nil, {}, { 355, 777 }, { [355] = 344 })
                                    settles(tag .. "raw three)", { 344, 700, 777 }, nil, {}, { 355, 700, 777 }, { [355] = 344 })
                                    settles(tag .. "next to 355)", { 344, 355, 777 }, nil, {}, { 344, 355, 777 }, {})
                                    settles(tag .. "next to 355 <- 777)", { 344, 355, 700 }, { [355] = 777 }, {}, { 344, 355, 700 }, { [355] = 777 })
                                    settles(tag .. "unknown origin)", { 355, 777 }, { [355] = 4300 }, {}, { 355, 777 }, { [355] = 4300 })
                                    -- 344 and 345 share all of their auras, but each may still get a flag or a cooldown of its own
                                    settles(tag .. "same auras)", { 344, 345 }, nil, {}, { 345, 355 }, { [355] = 344 })
                                    settles(tag .. "same auras, next to 355 <- 345)", { 344, 355 }, { [355] = 345 }, {}, { 344, 355 }, { [355] = 345 })
                                    settles(tag .. "own origin)", { 344, 355 }, { [355] = 344 }, {}, { 355, 355 }, { [355] = 344 })
                                    -- A tint without any flags yet has two conditions as well, and one shown as an icon keeps them
                                    settles(tag .. "no flags)", { 344, 777 }, nil, { healthTint = "none" }, { 355, 777 }, { [355] = 344 })
                                    settles(tag .. "shown as icon)", { 344, 777 }, nil, { displayType = "icon" }, { 355, 777 }, { [355] = 344 })
                                    -- An icon only ever shows 355
                                    settles(tag .. "icon)", { 355, 777 }, { [355] = 344 }, { displayType = "icon", healthTint = "none" },
                                        { 355, 355 }, { [355] = 344 })
                                end)
                                -- 345 may mean 355 or 788 and gives way to both others
                                eachOrder("R29 ambiguous", { cd9202, { 9203, 345, nil, { 788, 799 } }, { 9204, 700, 777, { 355, 789 } } }, function(tag)
                                    settles(tag .. "raw three)", { 345, 700, 777 }, nil, {}, { 355, 777, 788 }, { [355] = 700, [788] = 345 })
                                    settles(tag .. "next to 355)", { 345, 355 }, { [355] = 344 }, {}, { 355, 788 }, { [355] = 344, [788] = 345 })
                                end)
                                -- Two entries with one origin are the same ability, even where one of them moved on
                                eachOrder("R29 one origin", { { 9202, 300, nil, { 355, 366 } }, { 9203, 100, nil, { 355, 377 } } }, function(tag)
                                    settles(tag .. "saved)", { 100, 355 }, { [100] = 300, [355] = 300 }, {}, { 355, 355 }, { [355] = 300 })
                                end)
                                -- 344 and 355 point at each other: neither of them keeps its slot, so neither is in the way
                                eachOrder("R29 cycle", { { 9202, 344, nil, { 355, 366 } }, { 9401, 355, nil, { 344, 399 } } }, function(tag)
                                    settles(tag .. "raw)", { 344, 355 }, nil, {}, { 344, 355 }, { [344] = 355, [355] = 344 })
                                end)
                                -- 100 <- 300 stands for 355 now, which 355 <- 344 holds: taking 355 off must leave it alone
                                eachOrder("R29 moved origin", { cd9202, { 9203, 300, nil, { 355 } } }, function(tag)
                                    local tint = newTint(355, 344)
                                    tint.spells, tint.sourceSpells[100] = { 100, 355 }, 300
                                    openEditor(tint)
                                    assertSelected(tag .. "before)", { [300] = true, [344] = true, [355] = true })
                                    capturedBrowseToggle(355)
                                    assertStored(tag .. "355 removed)", tint, { 100 }, { [100] = 300 })
                                end)

                                -- R30: the catalog can come back behind an open editor. `refreshed` is whether a refresh
                                -- settles the element before the next edit, while the editor's list still shows the old spells.
                                do
                                    local unavailable = { { 9207, 444, 445, { 455 } } }
                                    -- An open editor on spells that the catalog does not know, each with settings of its own
                                    local function openedRaw(match, spells, missing)
                                        return function()
                                            local tint = newTint(spells[1])
                                            tint.spells, tint.healthTint.match = deepCopyLocal(spells), match
                                            tint.healthTint.missing = { [missing] = true }
                                            tint.onlyMineSpells, tint.auraSounds = { [missing] = false }, { [missing] = { added = "Own" } }
                                            openEditor(tint)
                                            return tint
                                        end
                                    end
                                    local function assertOwnSettings(label, tint, stored)
                                        assertMissing(label, tint, stored)
                                        assert(tint.onlyMineSpells[stored] == false, label .. ": " .. stored .. " must keep Only Mine")
                                        assert(tint.auraSounds[stored].added == "Own", label .. ": " .. stored .. " must keep its sound")
                                    end
                                    local function removeRow(label, spellID)
                                        assert(capturedMapView[spellID], label .. ": the list must still show " .. spellID)
                                        capturedMapView[spellID] = nil
                                        capturedManualCommit()
                                    end

                                    for _, match in ipairs({ "any", "all" }) do
                                        for _, refreshed in ipairs({ true, false }) do
                                            local when = match .. (refreshed and ", refreshed" or ", not refreshed")
                                            for _, how in ipairs(HOWS) do
                                                for _, entered in ipairs({ 344, 345 }) do
                                                    -- Astra R29 #1: 355 <- 777 is still listed as 777
                                                    eachOrder("Astra R29 #1", { cd9202, shares355 }, function(tag, tint)
                                                        local label = ("%s%s, %s) %d"):format(tag, how, when, entered)
                                                        if refreshed then NP.Driver.Refresh() end
                                                        assertStored(label .. " before", tint, { refreshed and 355 or 777 }, { [355] = 777 })
                                                        assert(capturedMapView[777] and not capturedMapView[355], label .. ": the list must still show 777")
                                                        addSpell(how, entered)
                                                        tint = eachStage(label, tint, function(at, el)
                                                            assertStored(at, el, { entered, 355 }, { [355] = 777 })
                                                            assertOwnSettings(at, el, 355)
                                                            assertWatched(at, { tint777 }, { rest355 })
                                                            assertSelected(at, { [344] = true, [345] = true, [355] = true, [777] = true })
                                                        end)
                                                        assertSteady(label, tint)
                                                        capturedBrowseToggle(entered)
                                                        assertStored(label .. " removed", tint, { 355 }, { [355] = 777 })
                                                        assertOwnSettings(label .. " removed", tint, 355)
                                                    end, unavailable, openedRaw(match, { 777 }, 777))
                                                end
                                            end

                                            -- Every other edit has to leave 355 <- 777 alone too
                                            local function edited(name, edit, spells)
                                                eachOrder("R30 " .. name, { cd9202, shares355 }, function(tag, tint)
                                                    local label = tag .. when .. ")"
                                                    if refreshed then NP.Driver.Refresh() end
                                                    edit(label)
                                                    eachStage(label, tint, function(at, el)
                                                        assertStored(at, el, deepCopyLocal(spells), { [355] = 777 })
                                                        if spells[1] == 355 then
                                                            assertOwnSettings(at, el, 355)
                                                        else
                                                            assertMissing(at, el, nil)
                                                        end
                                                    end)
                                                end, unavailable, openedRaw(match, { 777, 9999 }, 777))
                                            end
                                            edited("row 9999", function(label) removeRow(label, 9999) end, { 355 })
                                            edited("row 777", function(label) removeRow(label, 777) end, { 9999 })
                                            edited("Browse 777", function() capturedBrowseToggle(777) end, { 9999 })
                                            for _, how in ipairs({ "Add", "Enter" }) do
                                                for _, again in ipairs({ 355, 777 }) do
                                                    edited(how .. " " .. again, function() addSpell(how, again) end, { 355, 9999 })
                                                end
                                            end
                                        end
                                    end

                                    -- An edit that rebuilds nothing leaves the list to the next one, which must not undo it
                                    eachOrder("R30 edits in a row", { cd9202, shares355 }, function(tag, tint)
                                        local ctx = setmetatable({ _trackedMapViews = {} }, { __index = fakeCtx })
                                        addTrackedFn(ctx, tint)
                                        capturedBrowseToggle(777)
                                        removeRow(tag, 9999)
                                        assertStored(tag .. "removed)", tint, {}, {})
                                        capturedBrowseToggle(777)
                                        capturedBrowseToggle(344)
                                        removeRow(tag, 344)
                                        assertStored(tag .. "added)", tint, { 355 }, { [355] = 777 })
                                        -- Nor may it drop an entry that the list never showed
                                        tint.spells[2] = 9999
                                        capturedMapView[355] = nil
                                        capturedManualCommit()
                                        assertStored(tag .. "unlisted)", tint, { 9999 }, {})
                                    end, nil, openedRaw("any", { 777, 9999 }, 777))

                                    -- The client throws on a secret table key, which the sentinel cannot do by itself
                                    local function noSecretKeys(tag, values)
                                        local function reject(_, key)
                                            assert(not issecretvalue(key), tag .. "a secret must not be a table key")
                                        end
                                        return setmetatable(values, { __index = reject, __newindex = function(t, key, value)
                                            reject(t, key)
                                            rawset(t, key, value)
                                        end })
                                    end

                                    -- The real spell list in place of the stub, with the rows it shows by their text
                                    local function listFrame()
                                        return setmetatable({
                                            SetScript = function(self, name, fn) self[name] = fn end,
                                            SetText = function(self, text) self.text = text end,
                                            Show = function(self) self.shown = true end,
                                            Hide = function(self) self.shown = false end,
                                            CreateFontString = function() return listFrame() end,
                                        }, { __index = function(_, key) return key:sub(1, 1) ~= "_" and noop or nil end })
                                    end
                                    local listNS = { SafeCall = ns.SafeCall, L = edNS.L }
                                    local listChunk = assert(SecretSentinel.LoadInstrumented("QUI_Options/aura_spell_list.lua"))
                                    setfenv(listChunk, setmetatable({ CreateFrame = listFrame,
                                        C_Spell = { GetSpellName = function(id) return "Spell" .. id end } }, { __index = _G }))
                                    listChunk("QUI_Options", listNS)
                                    local function openList(tag, tint)
                                        local stub, list = edNS.QUI_AuraSpellList.CreateListFrame, nil
                                        edNS.QUI_AuraSpellList.CreateListFrame = function(...)
                                            list = listNS.QUI_AuraSpellList.CreateListFrame(...)
                                            return list
                                        end
                                        local ok, err = pcall(addTrackedFn, setmetatable({
                                            _trackedMapViews = { [tint] = noSecretKeys(tag, {}) }, _spellMapEditors = {}, host = {}, C = {},
                                            GUI = { CreateLabel = function() return newWidget() end },
                                            AddDetailWidget = noop, UpdateDetailWidgetHeight = noop,
                                        }, { __index = fakeCtx }), tint)
                                        edNS.QUI_AuraSpellList.CreateListFrame = stub
                                        assert(ok and list, tag .. "the spell list must open: " .. tostring(err))
                                        local rows, names = {}, {}
                                        for _, row in ipairs(list._rows) do
                                            if row.shown then
                                                rows[row.text.text], names[#names + 1] = row, row.text.text
                                            end
                                        end
                                        return rows, table.concat(names, " ")
                                    end

                                    -- Astra R30 #2: a secret spell must not even reach the list, whose rows are sorted. An unusable one
                                    -- stays listed until the next edit, so that it can be removed too.
                                    eachOrder("R30 unusable spells", { cd9202, shares355 }, function(tag)
                                        for at = 1, 4 do
                                            local label = tag .. "secret at " .. at .. ") "
                                            local function build()
                                                local tint = newTint(355, 777)
                                                tint.spells = { 0, 355, 9999 }
                                                table.insert(tint.spells, at, SecretSentinel.MakeSecretSentinel("r30Spell"))
                                                noSecretKeys(label, tint.sourceSpells)
                                                noSecretKeys(label, tint.healthTint.missing)
                                                return tint
                                            end
                                            local tint = build()
                                            local rows, names = openList(label, tint)
                                            assert(names == "Spell0 Spell355 Spell9999", label .. "must list every other spell (got " .. names .. ")")
                                            assert(issecretvalue(tint.spells[at]), label .. "listing must not change the spells")
                                            rows.Spell9999.removeBtn:OnClick()
                                            assertStored(label .. "9999 removed", tint, { 355 }, { [355] = 777 })
                                            assertMissing(label .. "9999 removed", tint, 355)
                                            assertSelected(label .. "9999 removed", { [355] = true, [777] = true, [344] = false })
                                            tint = build()
                                            openList(label, tint).Spell0.removeBtn:OnClick()
                                            assertStored(label .. "0 removed", tint, { 355, 9999 }, { [355] = 777 })

                                            -- Its conditions have a row for each of them as well
                                            local conditions
                                            for _, fn in pairs(edNS.QUI_AuraElementsEditor) do
                                                wipe(seenFns)
                                                conditions = conditions or findUpvalueFn(fn, "AddDebuffTintConditions", 1)
                                            end
                                            local states = {}
                                            conditions(setmetatable({
                                                GUI = setmetatable({}, { __index = function()
                                                    return function(_, _, _, _, key, selection)
                                                        if type(selection) == "table" and selection[key] and type(key) == "number" then states[#states + 1] = key .. "=" .. selection[key] end
                                                        return newWidget()
                                                    end
                                                end }),
                                                C = {}, AddFormRow = noop, AddDetailWidget = noop,
                                            }, { __index = fakeCtx }), build())
                                            assert(table.concat(states, " ") == "0=active 355=missing 9999=active",
                                                label .. "conditions must skip the secret (got " .. table.concat(states, " ") .. ")")
                                        end
                                        -- Nor does anything else that does not sort with the others
                                        local tint = newTint(355, 777)
                                        tint.spells = { "344", 355, true }
                                        local _, names = openList(tag .. "no numbers) ", tint)
                                        assert(names == "Spell355", tag .. "no numbers): only 355 can be listed (got " .. names .. ")")
                                        -- In the client type() calls a secret spell ID a number
                                        tint.spells = { 4242, 355 }
                                        edNS.Helpers.IsSecretValue = function(v) return issecretvalue(v) or v == 4242 end
                                        _, names = openList(tag .. "number) ", tint)
                                        edNS.Helpers.IsSecretValue = issecretvalue
                                        assert(names == "Spell355", tag .. "number): a secret number must not be listed (got " .. names .. ")")
                                    end)
                                    -- What `row` leaves of `spells`, listed before a refresh with `after` in place of `before`. `shifted` lists
                                    -- another spell in front of them behind the open editor.
                                    local function removes(label, before, after, displayType, spells, origins, settled, row, want, wantOrigins, shifted)
                                        eachOrder(label, after, function(tag, tint)
                                            NP.Driver.Refresh()
                                            assertStored(tag .. "settled)", tint, deepCopyLocal(settled[1]), settled[2])
                                            local left = deepCopyLocal(want)
                                            if shifted then
                                                table.insert(tint.spells, 1, 9999)
                                                left[#left + 1] = 9999
                                            end
                                            removeRow(tag, row)
                                            assertStored(tag .. row .. " removed)", tint, left, wantOrigins)
                                        end, before, function()
                                            local tint = newTint(spells[1])
                                            tint.displayType, tint.spells, tint.sourceSpells = displayType, deepCopyLocal(spells), deepCopyLocal(origins)
                                            tint.healthTint = displayType == "healthTint" and tint.healthTint or nil
                                            openEditor(tint)
                                            return tint
                                        end)
                                    end
                                    -- 344 took over the slot of 355, which moved on to 300: the row of 355 stands for that one
                                    for row, left in pairs({ [344] = { { 300 }, { [300] = 355 } }, [355] = { { 355 }, { [355] = 344 } } }) do
                                        removes("R30 moved up " .. row, unavailable, { cd9202, own9401 }, "healthTint", { 344, 355 }, nil,
                                            { { 355, 300 }, { [300] = 355, [355] = 344 } }, row, left[1], left[2])
                                        removes("R32 moved up, shifted " .. row, unavailable, { cd9202, own9401 }, "healthTint", { 344, 355 }, nil,
                                            { { 355, 300 }, { [300] = 355, [355] = 344 } }, row, left[1], left[2], true)
                                    end
                                    -- An icon merges both abilities into 355, which has to outlive the removal of either one
                                    for row, left in pairs({ [344] = 345, [345] = 344 }) do
                                        removes("R30 merged " .. row, unavailable, { cd9202, shares355 }, "icon", { 344, 345 }, nil,
                                            { { 355, 355 }, { [355] = 344 } }, row, { 355 }, { [355] = left })
                                    end
                                    -- Two rows of one ability: the entry they were merged into stays for the other one
                                    removes("R30 one origin", unavailable, { { 9202, 300, nil, { 355, 366 } }, { 9203, 100, nil, { 355, 377 } } },
                                        "healthTint", { 100, 355 }, { [100] = 300, [355] = 300 }, { { 355, 355 }, { [355] = 300 } },
                                        100, { 355 }, { [355] = 300 })
                                    for row, left in pairs({ [100] = 355, [355] = 100 }) do
                                        removes("R30 one unknown origin " .. row, unavailable, { cd9202, cd9203 }, "healthTint",
                                            { 100, 355 }, { [100] = 300, [355] = 300 }, { { 100, 355 }, { [100] = 300, [355] = 300 } },
                                            row, { left }, { [left] = 300 })
                                    end

                                    -- Astra R29 #2: 345 is on a second cooldown whose 399 the entry of 344 does not watch
                                    local second345 = { 9204, 345, nil, { 355, 399 } }
                                    for _, match in ipairs({ "any", "all" }) do
                                        for _, how in ipairs(HOWS) do
                                            eachOrder("Astra R29 #2", { cd9202, shares355, second345 }, function(tag)
                                                local label = ("%s%s, %s)"):format(tag, how, match)
                                                local tint = newTint(355, 777)
                                                tint.healthTint.match = match
                                                openEditor(tint)
                                                addSpell(how, 344)
                                                tint = eachStage(label .. " 344", tint, function(at, el)
                                                    assertStored(at, el, { 344, 355 }, { [355] = 777 })
                                                    assertWatched(at, { tint777 }, { rest355 })
                                                    assertSelected(at, { [344] = true, [345] = false, [355] = true, [399] = false, [777] = true })
                                                end)
                                                addSpell(how, 345)
                                                tint = eachStage(label .. " 345", tint, function(at, el)
                                                    assertStored(at, el, { 344, 345, 355 }, { [355] = 777 })
                                                    assertMissing(at, el, 355)
                                                    assertWatched(at, { tint777 }, match == "any" and { "344 345 366 399" }
                                                        or { rest355, "344 345 366 399" })
                                                    assertSelected(at, { [344] = true, [345] = true, [355] = true, [777] = true })
                                                end)
                                                assertSteady(label, tint)
                                                capturedBrowseToggle(345)
                                                assertStored(label .. " removed", tint, { 344, 355 }, { [355] = 777 })
                                                assertMissing(label .. " removed", tint, 355)
                                                assertSelected(label .. " removed", { [344] = true, [345] = false })
                                            end)
                                        end
                                    end

                                    -- Astra R30 #1: only whole numbers above 0 are spell IDs
                                    for _, how in ipairs({ "Add", "Enter" }) do
                                        for _, entered in ipairs({ "12.5", "0", "-5", "1e999" }) do
                                            eachOrder("Astra R30 #1 entry", { cd9202, shares355 }, function(tag)
                                                local label = ("%s%s) %s"):format(tag, how, entered)
                                                local tint = newTint(355, 777)
                                                tint.spells = { 344, 355 }
                                                openEditor(tint)
                                                spellIDBox:SetText(entered)
                                                if how == "Add" then addButton:OnClick("LeftButton") else spellIDBox:OnEnterPressed() end
                                                assert(spellIDBox:GetText() == entered, label .. ": must not be taken")
                                                assertStored(label, tint, { 344, 355 }, { [355] = 777 })
                                                assertWatched(label, { tint777 }, { rest355 })
                                            end)
                                        end
                                    end

                                    -- Astra R30 #1: one that is saved already turns the tint off, but must not change what the editor
                                    -- makes of the others
                                    local function assertOff(label)
                                        local state = pA1.npDebuffTints
                                        assert(not state or #state.rules == 0, label .. ": a tint with an unusable spell must stay off")
                                    end
                                    for _, how in ipairs(HOWS) do
                                        for i, unusable in ipairs({ 0, 12.5, -5, math.huge }) do
                                            eachOrder("Astra R30 #1 saved", { cd9202, shares355, second345 }, function(tag)
                                                local match = i % 2 == 0 and "all" or "any"
                                                local label = ("%s%s, %s) %s"):format(tag, how, match, unusable)
                                                local tint = newTint(355, 777)
                                                tint.healthTint.match = match
                                                tint.spells = i % 2 == 0 and { 344, 355, unusable } or { unusable, 344, 355 }
                                                openEditor(tint)
                                                local unselected = { [344] = true, [345] = false, [355] = true, [399] = false, [777] = true }
                                                assertSelected(label, unselected)
                                                assertOff(label)
                                                addSpell(how, 345)
                                                -- An edit drops what cannot be a spell at all. The others can only be removed by hand.
                                                local stays = unusable > 0
                                                local stored = { 344, 345, 355 }
                                                if stays then table.insert(stored, unusable < 344 and 1 or 4, unusable) end
                                                assertStored(label .. " added", tint, stored, { [355] = 777 })
                                                assertMissing(label .. " added", tint, 355)
                                                assertSelected(label .. " added", { [344] = true, [345] = true, [355] = true, [777] = true })
                                                if stays then
                                                    assertOff(label .. " added")
                                                    removeRow(label, unusable)
                                                    assertStored(label .. " cleaned", tint, { 344, 345, 355 }, { [355] = 777 })
                                                    assertMissing(label .. " cleaned", tint, 355)
                                                end
                                                assertWatched(label .. " cleaned", { tint777 }, match == "any" and { "344 345 366 399" }
                                                    or { rest355, "344 345 366 399" })
                                                capturedBrowseToggle(345)
                                                assertStored(label .. " removed", tint, { 344, 355 }, { [355] = 777 })
                                                assertMissing(label .. " removed", tint, 355)
                                            end)
                                        end
                                    end
                                    eachOrder("Astra R30 #1 saved", { cd9202, shares355, second345 }, function(tag)
                                        -- Neither does a secret one
                                        local tint = newTint(355, 777)
                                        tint.spells = { 344, SecretSentinel.MakeSecretSentinel("r31Spell"), 355 }
                                        openList(tag, tint)
                                        assertSelected(tag .. "secret)", { [344] = true, [345] = false, [355] = true, [399] = false, [777] = true })
                                        -- An element that is no debuff tint has nothing to tell
                                        assert(NP.DebuffTints.GetWatchedSpells(tint, 355)[355], tag .. "secret): 355 must be watched")
                                        tint.displayType = "icon"
                                        assert(NP.DebuffTints.GetWatchedSpells(tint, 355) == nil, tag .. "icon): must not tell anything")
                                        -- 12.5 watches nothing itself, so it stands neither for 345 nor for its origin
                                        tint = newTint(355, 344)
                                        tint.spells, tint.sourceSpells[12.5] = { 12.5, 355 }, 777
                                        openEditor(tint)
                                        assertStored(tag .. "origin)", tint, { 12.5, 355 }, { [12.5] = 777, [355] = 344 })
                                        assertSelected(tag .. "origin)", { [344] = true, [345] = false, [355] = true, [777] = false })
                                    end)

                                    -- Opus R30, Astra R30 #3: two entries can track one spell, and each row has to remove its own. Every
                                    -- `case` is a row and what is left once it is removed. `shifted` lists another spell in front of them
                                    -- behind the open editor, so that they are no longer where they were listed. "last" lists it behind them.
                                    -- `after` is one cooldown or a list of them.
                                    local function staleRows(label, after, spells, origins, settled, settledOrigins, cases, shifted)
                                        if type(after[1]) == "number" then after = { { 9207, 444, 445, { 455 } }, after } end
                                        for _, flagged in ipairs(spells) do
                                            for _, case in ipairs(cases) do
                                                eachOrder(label, after, function(tag, tint)
                                                    local at = ("%s%sflag on %d) row %d"):format(tag, shifted and "shifted, " or "", flagged, case.row)
                                                    NP.Driver.Refresh()
                                                    assertStored(at .. " settled", tint, deepCopyLocal(settled), settledOrigins)
                                                    local want = deepCopyLocal(case.left)
                                                    if shifted then
                                                        table.insert(tint.spells, shifted == "last" and #tint.spells + 1 or 1, 9999)
                                                        want[#want + 1] = 9999
                                                    end
                                                    removeRow(at, case.row)
                                                    assertStored(at .. " removed", tint, want, case.origins)
                                                    if case.flag == flagged then
                                                        assertOwnSettings(at .. " removed", tint, case.left[1])
                                                    else
                                                        assertMissing(at .. " removed", tint, nil)
                                                    end
                                                end, unavailable, function()
                                                    local tint = newTint(spells[1])
                                                    tint.spells, tint.sourceSpells = deepCopyLocal(spells), deepCopyLocal(origins)
                                                    tint.healthTint.missing = { [flagged] = true }
                                                    tint.onlyMineSpells, tint.auraSounds = { [flagged] = false }, { [flagged] = { added = "Own" } }
                                                    openEditor(tint)
                                                    return tint
                                                end)
                                            end
                                        end
                                    end
                                    for _, shifted in ipairs({ false, true }) do
                                        for moved, spells in pairs({ [377] = { 100, 355 }, [111] = { 355, 100 } }) do
                                            staleRows("R31 shared origin " .. moved, { 9203, 100, nil, { moved } }, spells,
                                                { [100] = 300, [355] = 300 }, spells[1] == 100 and { moved, 355 } or { 355, moved },
                                                { [moved] = 300, [355] = 300 }, {
                                                    { row = 100, left = { 355 }, origins = { [355] = 300 }, flag = 355 },
                                                    { row = 355, left = { moved }, origins = { [moved] = 300 }, flag = 100 },
                                                }, shifted)
                                        end
                                        staleRows("R31 raw next to origin", { 9203, 777, nil, { 799 } }, { 777, 788 }, { [777] = 788 },
                                            { 799, 788 }, { [799] = 788 }, {
                                                { row = 777, left = { 788 }, origins = {}, flag = 788 },
                                                { row = 788, left = { 799 }, origins = { [799] = 788 }, flag = 777 },
                                            }, shifted)
                                    end

                                    -- What `row` leaves of entries that `track` spells, by a flag of their own, whatever the others moved to
                                    local function staleRow(label, after, spells, track, settled, row, want, wantFlag, shifted)
                                        eachOrder(label .. " row " .. row, after, function(tag, tint)
                                            NP.Driver.Refresh()
                                            assertStored(tag .. "settled)", tint, deepCopyLocal(settled), setmetatable({}, { __index = function() return track end }))
                                            if shifted then table.insert(tint.spells, 1, 9999) end
                                            removeRow(tag, row)
                                            local origins = {}
                                            for _, sid in ipairs(want) do origins[sid] = sid ~= 9999 and track or nil end
                                            assertStored(tag .. "removed)", tint, deepCopyLocal(want), origins)
                                            assertMissing(tag .. "removed)", tint, wantFlag)
                                        end, unavailable, function()
                                            local tint = newTint(spells[#spells])
                                            tint.spells, tint.sourceSpells = deepCopyLocal(spells), {}
                                            for _, sid in ipairs(spells) do tint.sourceSpells[sid] = track end
                                            openEditor(tint)
                                            return tint
                                        end)
                                    end
                                    -- Both of them moved, so neither row tells by itself which entry is left for it
                                    local both = { { 9203, 100, nil, { 377 } }, { 9204, 355, nil, { 399 } } }
                                    staleRow("R31 both moved", both, { 100, 355 }, 300, { 377, 399 }, 100, { 399 }, 399)
                                    staleRow("R31 both moved", both, { 100, 355 }, 300, { 377, 399 }, 355, { 377 }, nil)
                                    -- 100 moved to where 355 was, and 355 moved on
                                    local chain = { { 9203, 100, nil, { 355 } }, { 9204, 355, nil, { 377 } } }
                                    staleRow("R31 moved up", chain, { 100, 355 }, 300, { 355, 377 }, 100, { 377 }, 377)
                                    staleRow("R31 moved up", chain, { 100, 355 }, 300, { 355, 377 }, 355, { 377 }, nil)
                                    -- 399 was merged into 344, not into 377
                                    local merged = { { 9203, 399, nil, { 344 } }, { 9207, 444, 445, { 455 } } }
                                    staleRow("R31 merged", merged, { 344, 399, 377 }, 300, { 344, 344, 377 }, 377, { 344 }, nil)
                                    -- The entry that both were merged into stays for the other row, wherever it is listed by now
                                    merged = { { 9203, 100, nil, { 355 } }, { 9207, 444, 445, { 455 } } }
                                    for _, shifted in ipairs({ false, true }) do
                                        local left = shifted and { 355, 9999 } or { 355 }
                                        staleRow("R31 merged pair", merged, { 100, 355 }, 300, { 355, 355 }, 100, left, 355, shifted)
                                        -- The flag was 355's own, so that 100 is left without one
                                        staleRow("R31 merged pair", merged, { 100, 355 }, 300, { 355, 355 }, 355, left, nil, shifted)
                                    end
                                    -- 602 was merged into 611 as well, so 622 is left for 603 alone
                                    staleRow("R32 merged", { { 9203, 601, nil, { 611 } }, { 9204, 602, nil, { 611 } }, { 9205, 603, nil, { 622 } } },
                                        { 601, 602, 603 }, 800, { 611, 611, 622 }, 603, { 611, 9999 }, nil, true)
                                    -- 355 is listed twice by now, and only one of the two is its own
                                    staleRow("R32 merged", merged, { 355, 100, 377 }, 300, { 355, 355, 377 }, 377, { 355, 9999 }, nil, true)

                                    -- Astra R31 #4: neither row stays, and each one has to take the entry it moved to
                                    for _, shifted in ipairs({ false, true, "last" }) do
                                        staleRows("Astra R31 #4", { { 9203, 601, nil, { 611 } }, { 9204, 602, nil, { 622 } } }, { 601, 602 },
                                            { [601] = 800, [602] = 800 }, { 611, 622 }, { [611] = 800, [622] = 800 }, {
                                                { row = 601, left = { 622 }, origins = { [622] = 800 }, flag = 602 },
                                                { row = 602, left = { 611 }, origins = { [611] = 800 }, flag = 601 },
                                            }, shifted)
                                    end

                                    -- What an open editor on `spells`, each tracked for `track`, makes of `now` once `row` is removed
                                    local function replaced(label, spells, track, now, row, want)
                                        useRealCatalog(unavailable)
                                        local tint = newTint(spells[1])
                                        tint.spells, tint.sourceSpells, tint.healthTint.missing = deepCopyLocal(spells), {}, {}
                                        for _, sid in ipairs(spells) do tint.sourceSpells[sid] = sid ~= 9999 and track or nil end
                                        openEditor(tint)
                                        tint.spells = deepCopyLocal(now)
                                        for _, sid in ipairs(now) do tint.sourceSpells[sid] = sid ~= 9999 and track or nil end
                                        removeRow(label, row)
                                        local origins = {}
                                        for _, sid in ipairs(want) do origins[sid] = sid ~= 9999 and track or nil end
                                        assertStored(label, tint, deepCopyLocal(want), origins)
                                    end
                                    -- 100 moved to 111 and the list was sorted since: 355 did not move, so 111 is the other one's
                                    replaced("R32 sorted, row 100", { 355, 100, 9999 }, 300, { 111, 355, 9999, 9999 }, 100, { 355, 9999 })
                                    replaced("R32 sorted, row 355", { 355, 100, 9999 }, 300, { 111, 355, 9999, 9999 }, 355, { 111, 9999 })
                                    -- Merged into 355, and then listed only once: it stays for the other row
                                    replaced("R32 listed once, row 355", { 100, 355 }, 300, { 355 }, 355, { 355 })
                                    replaced("R32 listed once, row 100", { 100, 355 }, 300, { 355 }, 100, { 355 })
                                    -- 355 was listed twice and stands for both of the entries that replaced it
                                    replaced("R32 listed twice", { 355, 355, 9999 }, 300, { 377, 399, 9999, 9999 }, 9999, { 377, 399 })
                                    replaced("R32 listed twice, row 355", { 355, 355, 9999 }, 300, { 377, 399, 9999, 9999 }, 355, { 9999 })

                                    -- Astra R32 #3, Opus R32 P3 #1: 100 is stored as 355 by now, and 355 as 377. That must still be known once
                                    -- the list was changed as well. An edit moves on what is left, unless the catalog lost it again by then.
                                    for _, shifted in ipairs({ false, true, "last" }) do
                                        staleRows("Astra R32 #3", chain, { 100, 355 }, { [100] = 300, [355] = 300 }, { 355, 377 },
                                            { [355] = 300, [377] = 300 }, {
                                                { row = 100, left = { 377 }, origins = { [377] = 300 }, flag = 355 },
                                                { row = 355, left = { 377 }, origins = { [377] = 300 }, flag = 100 },
                                            }, shifted)
                                        for row, left in pairs({ [100] = 377, [355] = 355 }) do
                                            eachOrder(("Astra R32 #3 row %d, shifted %s"):format(row, tostring(shifted)), chain, function(tag, tint)
                                                NP.Driver.Refresh()
                                                assertStored(tag .. "settled)", tint, { 355, 377 }, { [355] = 300, [377] = 300 })
                                                useRealCatalog(unavailable)
                                                if shifted then table.insert(tint.spells, shifted == "last" and 3 or 1, 9999) end
                                                removeRow(tag, row)
                                                assertStored(tag .. "removed)", tint, { left, shifted and 9999 or nil }, { [left] = 300 })
                                                assertMissing(tag .. "removed)", tint, row == 100 and 377 or nil)
                                            end, unavailable, function()
                                                local tint = newTint(355, 300)
                                                tint.spells, tint.sourceSpells[100] = { 100, 355 }, 300
                                                openEditor(tint)
                                                return tint
                                            end)
                                        end
                                    end
                                    -- As many as before, but in another order: 355 is still itself, wherever it is
                                    replaced("Astra R32 #3 sorted, row 355", { 355, 100, 9999 }, 300, { 111, 355, 9999 }, 355, { 111, 9999 })
                                    replaced("Astra R32 #3 sorted, row 100", { 355, 100, 9999 }, 300, { 111, 355, 9999 }, 100, { 355, 9999 })

                                    -- What `row` of an open editor leaves, once another one on the same element has added 5555 to it. That sorts
                                    -- the spells, and also settles them unless a refresh did so before. "back" is when the catalog lost them again.
                                    local function secondEditor(label, after, stages, spells, origins, settled, row, flagged, want, wantOrigins)
                                        for _, refreshed in ipairs(stages) do
                                            for _, how in ipairs(HOWS) do
                                                eachOrder(label, after, function(tag, open)
                                                    local at = ("%s%s, refreshed %s) row %d"):format(tag, how, tostring(refreshed), row)
                                                    if refreshed then NP.Driver.Refresh() end
                                                    if refreshed == "back" then useRealCatalog(unavailable) end
                                                    addSpell(how, 5555)
                                                    assertStored(at .. " settled", open.tint, deepCopyLocal(settled), setmetatable({}, { __index = function(_, sid)
                                                        return open.tint.sourceSpells[sid]
                                                    end }))
                                                    capturedMapView, capturedManualCommit = open.view, open.commit
                                                    removeRow(at, row)
                                                    assertStored(at .. " removed", open.tint, deepCopyLocal(want), wantOrigins)
                                                    assertOwnSettings(at .. " removed", open.tint, want[1])
                                                end, unavailable, function()
                                                    local tint = newTint(flagged)
                                                    tint.spells, tint.sourceSpells = deepCopyLocal(spells), deepCopyLocal(origins)
                                                    tint.onlyMineSpells, tint.auraSounds = { [flagged] = false }, { [flagged] = { added = "Own" } }
                                                    openEditor(tint)
                                                    local open = { tint = tint, view = capturedMapView, commit = capturedManualCommit }
                                                    openEditor(tint)
                                                    return open
                                                end)
                                            end
                                        end
                                    end
                                    local both300 = { [100] = 300, [355] = 300 }
                                    secondEditor("Astra R32 #3 moved up", chain, { "back" }, { 355, 9999, 100 }, both300, { 355, 377, 5555, 9999 },
                                        100, 355, { 377, 5555, 9999 }, { [377] = 300 })
                                    secondEditor("Astra R32 #3 moved up", chain, { "back" }, { 355, 9999, 100 }, both300, { 355, 377, 5555, 9999 },
                                        355, 100, { 355, 5555, 9999 }, { [355] = 300 })
                                    local moves100 = { { 9203, 100, nil, { 111 } }, { 9207, 444, 445, { 455 } } }
                                    for _, other in ipairs({ 300, 400 }) do -- the same origin, or one of its own
                                        local origins = { [100] = other, [355] = 300 }
                                        secondEditor("Astra R32 #3 sorted", moves100, { true, false, "back" }, { 355, 100, 9999 }, origins, { 111, 355, 5555, 9999 },
                                            355, 100, { 111, 5555, 9999 }, { [111] = other })
                                        secondEditor("Astra R32 #3 sorted", moves100, { true, false, "back" }, { 355, 100, 9999 }, origins, { 111, 355, 5555, 9999 },
                                            100, 355, { 355, 5555, 9999 }, { [355] = 300 })
                                    end
                                    -- Both of them moved, and sorting swapped them
                                    secondEditor("Astra R32 #3 both moved", both, { true, false, "back" }, { 355, 100, 9999 }, both300,
                                        { 377, 399, 5555, 9999 }, 355, 100, { 377, 5555, 9999 }, { [377] = 300 })
                                    secondEditor("Astra R32 #3 both moved", both, { true, false, "back" }, { 355, 100, 9999 }, both300,
                                        { 377, 399, 5555, 9999 }, 100, 355, { 399, 5555, 9999 }, { [399] = 300 })
                                    -- 355 was removed behind the editor before 100 became 355: that entry is not its own
                                    eachOrder("R33 gone", { { 9203, 100, nil, { 355 } }, { 9207, 444, 445, { 455 } } }, function(tag, tint)
                                        table.remove(tint.spells, 2)
                                        tint.sourceSpells[355] = nil
                                        NP.Driver.Refresh()
                                        assertStored(tag .. "settled)", tint, { 355, 377 }, { [355] = 300, [377] = 300 })
                                        removeRow(tag, 100)
                                        assertStored(tag .. "removed)", tint, { 377 }, { [377] = 300 })
                                    end, unavailable, function()
                                        local tint = newTint(377, 300)
                                        tint.spells, tint.sourceSpells[100], tint.sourceSpells[355] = { 100, 355, 377 }, 300, 300
                                        openEditor(tint)
                                        return tint
                                    end)
                                    -- Neither the entries nor an element may be kept only because an editor listed them once
                                    do
                                        local listed
                                        for idx = 1, 60 do
                                            local name, value = debug.getupvalue(E.GetTrackedEntries, idx)
                                            if name == "entriesByElement" then listed = value end
                                        end
                                        local function count()
                                            collectgarbage("collect")
                                            collectgarbage("collect")
                                            local n = 0
                                            for _ in pairs(listed) do n = n + 1 end
                                            return n
                                        end
                                        openEditor(newTint(355))
                                        local before = count()
                                        local kept, dropped = newTint(355), setmetatable({ newTint(355) }, { __mode = "v" })
                                        local entries = E.GetTrackedEntries(kept)
                                        E.GetTrackedEntries(dropped[1])
                                        assert(E.GetTrackedEntries(kept) == entries and #entries == 1, "R33: all editors must share the entries")
                                        assert(count() == before + 1 and listed[kept] == entries and dropped[1] == nil,
                                            "R33: the entries that an editor holds must stay, and a dropped element must be forgotten")
                                        entries = nil
                                        assert(count() == before and entries == nil, "R33: the entries must be forgotten along with the last editor")
                                    end

                                    -- Astra R33 #1: two open editors on one element. What either of them removed is gone for the other one too: it
                                    -- must neither come back nor keep the entry of another row. An entry that was only given an origin stays itself.
                                    do
                                        local shared = { cd9202, shares355 }
                                        local moves100 = { { 9203, 100, nil, { 355 } }, { 9207, 444, 445, { 455 } } }

                                        -- Runs `steps` on `spells`, whose first one is flagged as Missing. Each is an editor, what it does there and
                                        -- to which spell, or the catalog from then on. Only the second editor can add, as the first one has no input.
                                        local function inTwo(label, before, displayType, spells, origins, steps, want, wantOrigins, flag)
                                            for _, how in ipairs(HOWS) do
                                                useRealCatalog(before)
                                                local tint, editors = newTint(spells[1]), {}
                                                tint.displayType, tint.spells, tint.sourceSpells = displayType, deepCopyLocal(spells), deepCopyLocal(origins)
                                                tint.healthTint = displayType == "healthTint" and tint.healthTint or nil
                                                for i = 1, 2 do
                                                    openEditor(tint)
                                                    editors[i] = { capturedMapView, capturedManualCommit, capturedBrowseToggle }
                                                end
                                                local at = ("%s, %s"):format(label, how)
                                                for _, step in ipairs(steps) do
                                                    local i, what, spellID = step[1], step[2], step[3]
                                                    if type(i) == "table" then
                                                        useRealCatalog(step)
                                                        NP.Driver.Refresh()
                                                    else
                                                        at = ("%s, %d %s %d"):format(at, i, what, spellID)
                                                        capturedMapView, capturedManualCommit, capturedBrowseToggle = unpack(editors[i])
                                                        if what == "with" then
                                                            capturedMapView[spellID] = nil -- along with the row of the next step
                                                        elseif what == "row" then
                                                            removeRow(at, spellID)
                                                        elseif what == "toggle" then
                                                            capturedBrowseToggle(spellID)
                                                        else
                                                            addSpell(how, spellID)
                                                        end
                                                        editors[i] = { capturedMapView, capturedManualCommit, capturedBrowseToggle }
                                                    end
                                                end
                                                assertStored(at, tint, deepCopyLocal(want), wantOrigins or {})
                                                if tint.healthTint then assertMissing(at, tint, flag) end
                                            end
                                        end

                                        -- 344 becomes the origin of 355, which 1 still lists as itself
                                        local function given(...) inTwo("R34 origin", shared, "healthTint", ...) end
                                        given({ 355, 9999 }, nil, { { 2, "add", 344 }, { 1, "row", 355 } }, { 9999 })
                                        given({ 355, 9999 }, nil, { { 2, "add", 344 }, shared, { 1, "row", 355 } }, { 9999 })
                                        given({ 355, 9999 }, nil, { { 2, "add", 344 }, { 1, "row", 9999 } }, { 355 }, { [355] = 344 }, 355)
                                        given({ 355, 9999 }, nil, { { 2, "add", 344 }, { 2, "toggle", 344 }, { 1, "row", 9999 } }, {})
                                        -- 788 was stored for 355 as well, and is no part of that
                                        given({ 355, 788, 9999 }, { [788] = 355 }, { { 2, "add", 344 }, { 1, "row", 355 } }, { 788, 9999 }, { [788] = 355 })
                                        -- That still holds once the origin moved it elsewhere, which takes an edit
                                        local moves344 = { { 9204, 344, nil, { 399 } }, { 9207, 444, 445, { 455 } } }
                                        given({ 355, 5555, 9999 }, nil, { { 2, "add", 344 }, moves344, { 2, "row", 5555 } },
                                            { 399, 9999 }, { [399] = 344 }, 399)
                                        given({ 355, 5555, 9999 }, nil, { { 2, "add", 344 }, moves344, { 2, "row", 5555 }, { 1, "row", 355 } }, { 9999 })
                                        -- 300 gives way to 344, so the entry that 1 lists as 344 is 300 by now
                                        local function gives(steps, want)
                                            inTwo("R34 gave way", { { 9401, 300, nil, { 355 } }, { 9402, 500, nil, { 344 } } }, "healthTint",
                                                { 355, 344, 9999 }, { [344] = 300, [355] = 400 }, steps, want, { [355] = 400 }, 355)
                                        end
                                        gives({ { 2, "add", 344 } }, { 300, 344, 355, 9999 })
                                        gives({ { 2, "add", 344 }, { 1, "row", 344 } }, { 344, 355, 9999 })
                                        gives({ { 2, "add", 344 }, { 2, "toggle", 344 }, { 1, "row", 344 } }, { 355, 9999 })

                                        -- 100 and 355 are both tracked for 300, so either one could be taken for the other
                                        local pair, left = { 100, 355, 9999 }, { [355] = 300 }
                                        for _, moved in ipairs({ false, moves100 }) do -- whether a refresh merged 100 and its flag into 355 as well
                                            local function removed(steps, ...)
                                                if moved then table.insert(steps, 1, moved) end
                                                inTwo("R34 removed" .. (moved and ", merged" or ""), unavailable, "healthTint", pair, both300, steps, ...)
                                            end
                                            removed({ { 1, "row", 100 }, { 2, "row", 355 } }, { 9999 })
                                            removed({ { 1, "row", 355 }, { 2, "row", 100 } }, { 9999 })
                                            removed({ { 1, "row", 100 }, { 2, "row", 9999 } }, { 355 }, left)
                                            removed({ { 1, "row", 9999 }, { 2, "row", 100 } }, { 355 }, left)
                                            removed({ { 1, "toggle", 9999 }, { 2, "row", 100 } }, { 355 }, left)
                                            removed({ { 1, "toggle", 300 }, { 2, "row", 9999 } }, {})
                                        end
                                        inTwo("R34 removed", unavailable, "healthTint", pair, both300, { { 1, "toggle", 100 }, { 2, "row", 355 } }, { 9999 })

                                        -- An icon merges them and keeps the origin of 344 alone. It must pass on to what is left.
                                        local function merged(spells, steps, want, wantOrigins)
                                            table.insert(steps, 1, shared)
                                            inTwo("R34 merged", unavailable, "icon", spells, nil, steps, want, wantOrigins)
                                        end
                                        local siblings, itself = { 344, 345, 9999 }, { 344, 355, 5555, 9999 }
                                        merged(siblings, { { 1, "row", 344 }, { 2, "row", 345 } }, { 9999 })
                                        merged(siblings, { { 1, "row", 345 }, { 2, "row", 344 } }, { 9999 })
                                        merged(siblings, { { 1, "row", 344 }, { 2, "row", 9999 } }, { 355 }, { [355] = 345 })
                                        merged(siblings, { { 1, "row", 345 }, { 2, "row", 9999 } }, { 355 }, { [355] = 344 })
                                        merged({ 344, 345, 777, 9999 }, { { 1, "row", 344 } }, { 355, 9999 }, { [355] = 345 })
                                        merged({ 344, 345, 777, 9999 }, { { 1, "row", 344 }, { 2, "row", 345 } }, { 355, 9999 }, { [355] = 777 })
                                        merged(itself, { { 1, "row", 344 } }, { 355, 5555, 9999 }, {})
                                        merged(itself, { { 1, "row", 344 }, { 2, "row", 355 } }, { 5555, 9999 })
                                        merged(itself, { { 1, "with", 355 }, { 1, "row", 344 } }, { 5555, 9999 })
                                        merged(itself, { { 2, "row", 5555 }, { 1, "row", 344 }, { 2, "row", 355 } }, { 9999 })
                                        -- 1 does not know of 344, which it must not take the entry from
                                        inTwo("R34 merged, unknown", unavailable, "icon", { 355, 9999 }, nil,
                                            { { 2, "add", 344 }, shared, { 1, "row", 9999 } }, { 355 }, { [355] = 344 })
                                        -- 788 was merged into 355 as well, but the spell that is stored as 788 by now is another one
                                        inTwo("R34 merged next to 788", unavailable, "icon", { 366, 799, 788, 9999 }, nil,
                                            { { { 9203, 799, nil, { 788 } }, { 9204, 366, nil, { 355 } }, { 9205, 788, nil, { 355 } } }, { 1, "row", 799 } },
                                            { 355, 9999 }, { [355] = 366 })

                                        -- Removing a spell that was added again since means the new one, wherever that is stored. Another entry that
                                        -- took over its slot is not meant, be it for a spell that was added or for one that moved there.
                                        given({ 355, 9999 }, nil, { { 2, "row", 355 }, { 2, "add", 355 }, { 1, "row", 355 } }, { 9999 })
                                        given({ 355, 9999 }, nil, { { 2, "row", 355 }, { 2, "add", 344 }, { 1, "row", 9999 } }, { 355 }, { [355] = 344 })
                                        given({ 355, 9999 }, nil, { { 2, "row", 355 }, { 2, "add", 344 }, { 1, "row", 355 } }, { 355, 9999 }, { [355] = 344 })
                                        inTwo("R34 added again", unavailable, "healthTint", { 344, 9999 }, nil,
                                            { { 2, "row", 344 }, shared, { 2, "add", 344 }, { 1, "row", 344 } }, { 9999 })
                                        inTwo("R34 slot taken", unavailable, "healthTint", pair, both300,
                                            { { 2, "row", 355 }, moves100, { 1, "row", 355 } }, { 355, 9999 }, left, 355)
                                        inTwo("R34 slot taken", unavailable, "healthTint", pair, both300,
                                            { { 2, "row", 355 }, moves100, { 1, "row", 355 }, { 1, "row", 355 } }, { 9999 })

                                        -- Both findings through the rows of the real list
                                        useRealCatalog(shared)
                                        local tint = newTint(355)
                                        tint.spells[2] = 9999
                                        local rows = openList("R34 list", tint)
                                        openList("R34 list", tint)
                                        capturedBrowseToggle(344)
                                        assertStored("R34 list, 344 added", tint, { 355, 9999 }, { [355] = 344 })
                                        rows.Spell355.removeBtn:OnClick()
                                        assertStored("R34 list, 355 removed", tint, { 9999 }, {})
                                        assertMissing("R34 list, 355 removed", tint, nil)
                                        useRealCatalog(unavailable)
                                        tint = newTint(100)
                                        tint.spells, tint.sourceSpells = deepCopyLocal(pair), deepCopyLocal(both300)
                                        rows = openList("R34 list", tint)
                                        openList("R34 list", tint).Spell100.removeBtn:OnClick()
                                        rows.Spell355.removeBtn:OnClick()
                                        assertStored("R34 list, both removed", tint, { 9999 }, {})
                                        -- What 355 is left with is no origin. As an ability of its own, it can still take either of its auras.
                                        tint = newTint(344)
                                        tint.displayType, tint.healthTint, tint.spells = "icon", nil, { 344, 355, 366, 9999 }
                                        rows = openList("R34 list", tint)
                                        useRealCatalog({ { 9202, 344, nil, { 355 } } })
                                        E.NormalizeElement(tint)
                                        assertStored("R34 list, merged", tint, { 355, 355, 366, 9999 }, { [355] = 344 })
                                        useRealCatalog({ { 9202, 355, nil, { 366 } }, { 9203, 355, nil, { 399 } } })
                                        rows.Spell344.removeBtn:OnClick()
                                        assertStored("R34 list, 344 removed", tint, { 366, 399, 9999 }, { [399] = 355 })
                                        -- A change that nobody told the editor about
                                        useRealCatalog(unavailable)
                                        tint = newTint(355)
                                        tint.spells, tint.sourceSpells = { 344, 355, 9999 }, { [344] = 355, [355] = 300 }
                                        openEditor(tint)
                                        tint.spells, tint.sourceSpells = { 355, 9999 }, nil
                                        removeRow("R34 untold", 344)
                                        assertStored("R34 untold", tint, { 355, 9999 }, { [355] = 300 })

                                        -- Nobody has to list an element for its spells to be synced
                                        local ok, err = pcall(E.SyncTrackedSpellAliases, newTint(355))
                                        assert(ok, "Opus R33: no remap must leave the spells alone: " .. tostring(err))
                                    end

                                    -- Astra R34 #1-#3: an entry belongs to the spell it was added for, whatever it is stored as and merged with, and
                                    -- whichever editor listed it when. Removing it must neither take nor leave anything of another one's.
                                    do
                                        -- What each spell is given when it is added, so that it can be told whose settings an entry has
                                        local plain = { [555] = true, [556] = true } -- nothing at all
                                        local function ownSettings(spellID)
                                            if plain[spellID] then return {} end
                                            return { sound = "Sound" .. spellID, onlyMine = spellID % 2 == 1, missing = spellID % 3 == 0 }
                                        end
                                        local function give(tint, storedID, own)
                                            tint.auraSounds = tint.auraSounds or {}
                                            tint.onlyMineSpells = tint.onlyMineSpells or {}
                                            tint.auraSounds[storedID] = own.sound and { added = own.sound, removed = "None" } or nil
                                            tint.onlyMineSpells[storedID] = own.onlyMine
                                            if tint.healthTint then tint.healthTint.missing[storedID] = own.missing or nil end
                                        end
                                        -- Every stored spell as "355<-344: Sound344 false missing", with what is left over from others as well
                                        local function describe(tint)
                                            local seen, lines = {}, {}
                                            local function line(storedID, isStored)
                                                if seen[storedID] then return end
                                                seen[storedID] = true
                                                local sounds = (tint.auraSounds or {})[storedID]
                                                local onlyMine = (tint.onlyMineSpells or {})[storedID]
                                                local missing = tint.healthTint and tint.healthTint.missing[storedID]
                                                if not (isStored or sounds or onlyMine ~= nil or missing) then return end
                                                lines[#lines + 1] = ("%s%s<-%s: %s %s%s"):format(isStored and "" or "leftover ", tostring(storedID),
                                                    tostring((tint.sourceSpells or {})[storedID] or storedID), sounds and sounds.added or "None",
                                                    tostring(onlyMine), missing and " missing" or "")
                                            end
                                            for _, storedID in ipairs(tint.spells) do line(storedID, true) end
                                            for _, saved in ipairs({ tint.auraSounds or {}, tint.onlyMineSpells or {}, tint.healthTint and tint.healthTint.missing or {} }) do
                                                for storedID in pairs(saved) do line(storedID, false) end
                                            end
                                            table.sort(lines)
                                            return table.concat(lines, "; ")
                                        end
                                        -- What an element that only `want` was ever added to looks like: the spell each stored one is tracked for
                                        local function expected(want, displayType, changed, isTint)
                                            local lines = {}
                                            for storedID, spellID in pairs(want) do
                                                local other = changed and changed[storedID]
                                                local own = other or ownSettings(spellID)
                                                local canMiss = displayType == "healthTint" or other and isTint
                                                lines[#lines + 1] = ("%s<-%s: %s %s%s"):format(tostring(storedID), tostring(spellID), own.sound or "None", tostring(own.onlyMine),
                                                    own.missing and canMiss and " missing" or "")
                                            end
                                            table.sort(lines)
                                            return table.concat(lines, "; ")
                                        end

                                        -- Runs `steps` on `spells` and compares what is left to `want`. A step is an editor, what it does there and to
                                        -- which spell, or else "open" for one more editor, "catalog" with what it lists from then on and whether that
                                        -- is noticed at once, or "set" for the settings of a stored spell. "store", "sound" and "type" change what
                                        -- is stored, the sound of a stored spell and the display type in place, without telling anybody. "alias" is
                                        -- a catalog that only tells what each spell stands for, so that a tint merges those that share an aura, and
                                        -- "silent" is one that nobody noticed yet. "lazy" is one that is not even read before the given look at the catalog in
                                        -- the next edit, which refreshes the element in the middle of it, or, with "each", again at every look.
                                        -- "row" clicks a spell away in the list. An editor that did not do anything itself keeps showing what it
                                        -- listed before. A spell that is added has the settings that it had if it was merged with others, or none.
                                        local savedRuntime = ns.CDMAuraRuntime
                                        local lastLooks -- how often the catalog was asked in the last edit after "lazy"
                                        local function readLater(tint, aliases, at, entries)
                                            local spellData, looks, isBusy, isRead = ns.CDMSpellData, 0, false, false
                                            local resolve, ambiguous, listed = E.ResolveTrackedSpellID, spellData.GetAmbiguousAuras, spellData.GetAuraIDsForSpell
                                            local function read()
                                                isBusy, isRead = true, true
                                                if entries then useRealCatalog(entries) end
                                                ns.CDMAuraRuntime = { ResolveAbilityAuraSpellID = function(id) return aliases[id] or id, aliases[id] ~= nil end }
                                                assert(E.NormalizeElement(tint) == tint, "a refresh must return the element")
                                                isBusy = false
                                            end
                                            local function look()
                                                if isBusy then return end
                                                looks = looks + 1
                                                if at == "each" or looks == at then read() end
                                            end
                                            E.ResolveTrackedSpellID = function(...) look() return resolve(...) end
                                            spellData.GetAmbiguousAuras = function(...) look() return ambiguous(...) end
                                            spellData.GetAuraIDsForSpell = function(...) look() return listed(...) end
                                            return function()
                                                E.ResolveTrackedSpellID, spellData.GetAmbiguousAuras, spellData.GetAuraIDsForSpell = resolve, ambiguous, listed
                                                lastLooks = looks
                                                if not isRead then read() end
                                            end
                                        end
                                        local function play(label, displayType, spells, origins, steps, want, changed)
                                            for _, how in ipairs(HOWS) do
                                                useRealCatalog(unavailable)
                                                local tint, editors, readNow = newTint(spells[1]), {}, nil
                                                tint.displayType, tint.spells, tint.sourceSpells = displayType, deepCopyLocal(spells), deepCopyLocal(origins)
                                                tint.healthTint = displayType == "healthTint" and { missing = {} } or nil
                                                for _, storedID in ipairs(spells) do give(tint, storedID, ownSettings(origins and origins[storedID] or storedID)) end
                                                local function hold(i)
                                                    editors[i] = { capturedMapView, capturedManualCommit, capturedBrowseToggle, spellIDBox, addButton }
                                                end
                                                local at = ("%s, %s, %s"):format(label, displayType, how)
                                                for _, step in ipairs(steps) do
                                                    local i, what, spellID = step[1], step[2], step[3]
                                                    if i == "open" then
                                                        openEditor(tint)
                                                        hold(#editors + 1)
                                                    elseif i == "catalog" then
                                                        useRealCatalog(what)
                                                        if spellID ~= false then
                                                            NP.Driver.Refresh()
                                                            E.NormalizeAuraSounds(tint)
                                                        end
                                                    elseif i == "alias" or i == "silent" then
                                                        ns.CDMAuraRuntime = { ResolveAbilityAuraSpellID = function(id) return what[id] or id, what[id] ~= nil end }
                                                        if i == "alias" then
                                                            NP.Driver.Refresh()
                                                            E.NormalizeAuraSounds(tint)
                                                        end
                                                    elseif i == "lazy" then
                                                        readNow = readLater(tint, what, spellID)
                                                    elseif i == "refresh" then
                                                        E.NormalizeElement(tint)
                                                    elseif i == "set" then
                                                        give(tint, what, spellID)
                                                    elseif i == "store" then
                                                        tint.spells, tint.sourceSpells = deepCopyLocal(what), deepCopyLocal(spellID)
                                                    elseif i == "sound" then
                                                        tint.auraSounds[what].added = spellID
                                                    elseif i == "type" then
                                                        tint.displayType, tint.healthTint = what, { missing = {} }
                                                    else
                                                        at = ("%s, %d %s %s"):format(at, i, what, tostring(spellID))
                                                        capturedMapView, capturedManualCommit, capturedBrowseToggle, spellIDBox, addButton = unpack(editors[i], 1, 5)
                                                        if what == "row" then
                                                            removeRow(at, spellID)
                                                        elseif what == "with" then
                                                            capturedMapView[spellID] = nil -- along with the row of the next step
                                                        elseif what == "toggle" then
                                                            capturedBrowseToggle(spellID)
                                                        else
                                                            local before, wasMerged = {}, false
                                                            for _, entry in ipairs(E.GetTrackedEntries(tint)) do wasMerged = wasMerged or entry.trackedFor == spellID end
                                                            for _, storedID in ipairs(tint.spells) do
                                                                before[storedID], before[storedID .. "<-" .. tostring((tint.sourceSpells or {})[storedID])] = true, true
                                                            end
                                                            addSpell(how, spellID)
                                                            for _, storedID in ipairs(tint.spells) do
                                                                local origin = (tint.sourceSpells or {})[storedID]
                                                                if (origin or storedID) == spellID and not before[storedID .. "<-" .. tostring(origin)] and not wasMerged then
                                                                    assert(before[storedID] or not ((tint.auraSounds or {})[storedID] or (tint.onlyMineSpells or {})[storedID] ~= nil
                                                                        or tint.healthTint and tint.healthTint.missing[storedID]), at .. ": a new spell must not have any settings")
                                                                    give(tint, storedID, ownSettings(spellID))
                                                                end
                                                            end
                                                        end
                                                        hold(i)
                                                        if readNow then readNow = readNow() end
                                                    end
                                                end
                                                E.NormalizeElement(tint)
                                                E.NormalizeAuraSounds(tint)
                                                ns.CDMAuraRuntime = savedRuntime
                                                local got, wanted = describe(tint), expected(want, displayType, changed, tint.healthTint)
                                                assert(got == wanted, ("%s: must leave {%s} (got {%s})"):format(at, wanted, got))
                                            end
                                        end
                                        local both, raw = { "healthTint", "icon" }, unavailable
                                        local open = { "open" }
                                        local only344 = { { 9202, 344, nil, { 355, 366 } }, { 9207, 444, 445, { 455 } } }
                                        local bothTo355 = { { 9202, 344, nil, { 355, 366 } }, { 9203, 345, nil, { 355 } } }
                                        local allTo355 = { { 9202, 344, 345, { 355, 366 } }, { 9203, 777, nil, { 355 } } }

                                        -- Astra R34 #1: 344 was added again and is 355 by now, while 344 is what 100 is stored as
                                        local moves100 = { { 9203, 100, nil, { 344 } }, { 9204, 344, nil, { 355 } } }
                                        for _, displayType in ipairs(both) do
                                            local function stale(name, steps, want)
                                                play("Astra R34 #1 " .. name, displayType, { 344, 9999 }, nil, steps, want)
                                            end
                                            stale("added again", { open, open, { 2, "row", 344 }, { "catalog", moves100 }, { 2, "add", 100 }, { 2, "add", 344 },
                                                { 1, "row", 344 } }, { [344] = 100, [9999] = 9999 })
                                            stale("added again first", { open, open, { 2, "row", 344 }, { "catalog", moves100 }, { 2, "add", 344 }, { 2, "add", 100 },
                                                { 1, "row", 344 } }, { [344] = 100, [9999] = 9999 })
                                            stale("not added again", { open, open, { 2, "row", 344 }, { "catalog", moves100 }, { 2, "add", 100 }, { 1, "row", 344 } },
                                                { [344] = 100, [9999] = 9999 })
                                            stale("kept", { open, open, { 2, "row", 344 }, { "catalog", moves100 }, { 2, "add", 100 }, { 2, "add", 344 },
                                                { 1, "row", 9999 } }, { [344] = 100, [355] = 344 })
                                            stale("both", { open, open, { 2, "row", 344 }, { "catalog", moves100 }, { 2, "add", 100 }, { 2, "add", 344 },
                                                { 1, "with", 9999 }, { 1, "row", 344 } }, { [344] = 100 })
                                        end

                                        -- Astra R34 #2: the first editor never listed 345, which is merged with its 344. Each of them has settings of its own.
                                        local function merged(name, steps, want, changed)
                                            play("Astra R34 #2 " .. name, "icon", { 344, 9999 }, nil, steps, want, changed)
                                        end
                                        for _, noticed in ipairs({ true, false }) do -- whether a refresh merges them, or the next edit does
                                            local function sibling(name, steps, want, changed)
                                                local all = { open, open, { 2, "add", 345 }, { "catalog", allTo355, noticed } }
                                                for _, step in ipairs(steps) do all[#all + 1] = step end
                                                merged(name .. (noticed and "" or ", not refreshed"), all, want, changed)
                                            end
                                            sibling("344 removed", { { 1, "row", 344 } }, { [355] = 345, [9999] = 9999 })
                                            sibling("9999 removed", { { 1, "row", 9999 }, { 1, "row", 355 } }, {})
                                            sibling("345 removed", { { 2, "row", 345 } }, { [355] = 344, [9999] = 9999 })
                                            sibling("both removed", { { 1, "row", 344 }, { 2, "row", 345 } }, { [9999] = 9999 })
                                            sibling("both removed, 345 first", { { 2, "row", 345 }, { 1, "row", 344 } }, { [9999] = 9999 })
                                            sibling("344 removed in Browse", { { 1, "toggle", 344 } }, { [355] = 345, [9999] = 9999 })
                                            sibling("345 removed in Browse", { { 2, "toggle", 345 }, { 1, "row", 9999 } }, { [355] = 344 })
                                            sibling("both removed in Browse", { { 1, "toggle", 344 }, { 2, "toggle", 345 } }, { [9999] = 9999 })
                                            sibling("both removed in Browse, 345 first", { { 2, "toggle", 345 }, { 1, "toggle", 344 } }, { [9999] = 9999 })
                                            sibling("both removed in one Browse", { { 1, "toggle", 345 }, { 1, "toggle", 344 } }, { [9999] = 9999 })
                                            sibling("Browse and list", { { 1, "toggle", 344 }, { 2, "row", 345 } }, { [9999] = 9999 })
                                            sibling("list and Browse", { { 1, "row", 344 }, { 2, "toggle", 345 } }, { [9999] = 9999 })
                                        end
                                        local three = { open, open, { 2, "add", 345 }, { "catalog", allTo355 }, open }
                                        local function late(name, steps, want, changed)
                                            local all = {}
                                            for _, step in ipairs(three) do all[#all + 1] = step end
                                            for _, step in ipairs(steps) do all[#all + 1] = step end
                                            merged("late, " .. name, all, want, changed)
                                        end
                                        -- 355 is all that the third one lists, so that it stands for both, and then for the one that is left
                                        late("355 removed", { { 3, "row", 355 } }, { [9999] = 9999 })
                                        -- 355 itself was never added, so that Browse can only mean both. So does 344 once only 345 is left to stand for it.
                                        late("355 removed in Browse", { { 3, "toggle", 355 } }, { [9999] = 9999 })
                                        late("344 removed in Browse twice", { { 3, "toggle", 344 }, { 3, "toggle", 344 } }, { [9999] = 9999 })
                                        late("355 removed, 344 as well", { { 3, "row", 355 }, { 1, "row", 344 } }, { [9999] = 9999 })
                                        late("355 removed, 345 as well", { { 3, "row", 355 }, { 2, "row", 345 } }, { [9999] = 9999 })
                                        late("344 and 355 removed", { { 1, "row", 344 }, { 3, "row", 355 } }, { [9999] = 9999 })
                                        late("345 and 355 removed", { { 2, "row", 345 }, { 3, "row", 355 } }, { [9999] = 9999 })
                                        late("9999 and 344 removed", { { 3, "row", 9999 }, { 1, "row", 344 } }, { [355] = 345 })
                                        late("9999 and 345 removed", { { 3, "row", 9999 }, { 2, "row", 345 } }, { [355] = 344 })
                                        -- Once they are one entry, a change to it is meant for both. What was not changed is still their own.
                                        local sound = { sound = "Changed", onlyMine = false, missing = false }
                                        late("sound changed, 344 removed", { { "set", 355, sound }, { 1, "row", 344 } }, { [355] = 345, [9999] = 9999 },
                                            { [355] = { sound = "Changed", onlyMine = true } })
                                        late("sound changed, 345 removed", { { "set", 355, sound }, { 2, "row", 345 } }, { [355] = 344, [9999] = 9999 },
                                            { [355] = sound })
                                        late("sound cleared, 344 removed", { { "set", 355, { onlyMine = false } }, { 1, "row", 344 } }, { [355] = 345, [9999] = 9999 },
                                            { [355] = { onlyMine = true } })
                                        late("Only Mine changed, 345 removed", { { "set", 355, { sound = "Sound344", onlyMine = true } }, { 2, "row", 345 } },
                                            { [355] = 344, [9999] = 9999 }, { [355] = { sound = "Sound344", onlyMine = true } })
                                        -- That also holds after a refresh that moves nothing. Next to 0, which is no spell, every refresh takes a closer look.
                                        play("Astra R34 #2 changed, refreshed", "icon", { 0, 344, 345, 9999 }, nil, { open, { "catalog", allTo355 }, { "set", 355, sound },
                                            { "catalog", allTo355 }, { 1, "row", 344 } }, { [355] = 345, [9999] = 9999 }, { [355] = { sound = "Changed", onlyMine = true } })
                                        -- 555 had nothing to begin with, so that what 344 left with it was never its own
                                        local with555 = { { 9202, 344, nil, { 355 } }, { 9203, 555, nil, { 355 } }, { 9204, 556, nil, { 355 } } }
                                        for _, case in ipairs({ { 344, 555 }, { 555, 344 } }) do
                                            play("Astra R34 #2 nothing of its own", "icon", { 344, 555, 9999 }, nil, { open, { "catalog", with555 }, { 1, "row", case[1] } },
                                                { [355] = case[2], [9999] = 9999 })
                                        end
                                        play("Astra R34 #2 nothing at all", "icon", { 555, 556 }, nil, { open, { "catalog", with555 }, { 1, "row", 555 } }, { [355] = 556 })
                                        -- The entry that is left can be stored elsewhere than the one that is gone
                                        local parted = { { 9202, 344, nil, { 355 } }, { 9203, 345, nil, { 399 } } }
                                        late("parted, 344 removed", { { "catalog", parted }, { 1, "row", 344 } }, { [399] = 345, [9999] = 9999 })
                                        late("parted, 345 removed", { { "catalog", parted }, { 2, "row", 345 } }, { [355] = 344, [9999] = 9999 })
                                        -- 777 joins them later on, when they are one entry already
                                        local function joined(name, steps, want, changed, changedLater)
                                            local all = { open, open, { 2, "add", 345 }, { "catalog", { allTo355[1], raw[1] } }, { 2, "add", 777 } }
                                            if changed then all[#all + 1] = { "set", 355, changed[355] } end
                                            all[#all + 1] = { "catalog", allTo355 }
                                            for _, step in ipairs(steps) do all[#all + 1] = step end
                                            merged("joined, " .. name, all, want, changed or changedLater)
                                        end
                                        joined("344 removed", { { 1, "row", 344 } }, { [355] = 345, [9999] = 9999 })
                                        joined("777 removed", { { 2, "row", 777 } }, { [355] = 344, [9999] = 9999 })
                                        joined("344 and its rest removed", { { 1, "row", 344 }, { 1, "row", 355 } }, { [9999] = 9999 })
                                        joined("344 and 355 removed", { { 1, "row", 344 }, { 2, "row", 355 } }, { [355] = 777, [9999] = 9999 })
                                        joined("355 removed", { { 2, "row", 355 } }, { [355] = 777, [9999] = 9999 })
                                        joined("355 and 777 removed", { { 2, "with", 355 }, { 2, "row", 777 } }, { [9999] = 9999 })
                                        joined("777 and 344 removed", { { 2, "row", 777 }, { 1, "row", 344 } }, { [355] = 345, [9999] = 9999 })
                                        -- What was changed for 344 and 345 alone is none of 777's
                                        local changed = { sound = "Changed", onlyMine = true }
                                        joined("changed, 777 removed", { { 2, "row", 777 } }, { [355] = 344, [9999] = 9999 }, { [355] = changed })
                                        joined("changed, 344 removed", { { 1, "row", 344 } }, { [355] = 345, [9999] = 9999 }, { [355] = changed })

                                        -- What is changed for the ones that are left, after another one is gone, is theirs as well
                                        for _, case in ipairs({ { 344, 345 }, { 345, 344 } }) do
                                            joined("777 removed, then changed", { { 2, "row", 777 }, { "set", 355, changed }, { 1, "toggle", case[1] } },
                                                { [355] = case[2], [9999] = 9999 }, nil, { [355] = changed })
                                        end
                                        joined("777 removed, changed and back", { { 2, "row", 777 }, { "sound", 355, "Changed" }, { "set", 355, ownSettings(344) }, { 1, "toggle", 345 } },
                                            { [355] = 344, [9999] = 9999 })
                                        merged("344 removed, changed, then joined", { open, open, { 2, "add", 345 }, { "catalog", { allTo355[1], raw[1] } }, { 1, "row", 344 },
                                            { "set", 355, changed }, { 2, "add", 777 }, { "catalog", allTo355 }, { 2, "row", 777 } }, { [355] = 345, [9999] = 9999 }, { [355] = changed })
                                        merged("moved, changed, then joined", { open, { "catalog", only344 }, { "set", 355, changed }, { 1, "add", 345 }, { "catalog", bothTo355 },
                                            { 1, "row", 345 } }, { [355] = 344, [9999] = 9999 }, { [355] = changed })
                                        -- The same goes for one that was not removed, but takes a slot of its own once it is added again
                                        local without777 = { { 9202, 344, 345, { 355 } }, { 9203, 777, nil, { 399 } } }
                                        local function apart(name, steps, want, changedLater)
                                            joined("777 apart, " .. name, { { "catalog", without777 }, { 2, "add", 777 }, unpack(steps) }, want, nil, changedLater)
                                        end
                                        apart("changed", { { "set", 355, changed }, { 1, "toggle", 344 } }, { [355] = 345, [399] = 777, [9999] = 9999 }, { [355] = changed })
                                        apart("changed and back", { { "sound", 355, "Changed" }, { "set", 355, ownSettings(344) }, { 1, "toggle", 345 } },
                                            { [355] = 344, [399] = 777, [9999] = 9999 })
                                        merged("345 apart, changed, joined by 9999", { open, open, { 2, "add", 345 }, { "catalog", allTo355 }, { "catalog", parted }, { 2, "add", 345 },
                                            { "set", 355, changed }, { "catalog", { parted[1], { 9203, 9999, nil, { 355 } } } }, { 1, "toggle", 9999 } }, { [355] = 344, [399] = 345 },
                                            { [355] = changed })
                                        -- The one that is stored as itself comes first, and then the lowest one, whatever order they are listed in
                                        play("Astra R34 #2 order", "icon", { 777, 345, 344, 9999 }, nil, { open, open, { "catalog", allTo355 }, { 1, "row", 777 }, { 2, "row", 344 } },
                                            { [355] = 345, [9999] = 9999 })
                                        play("Astra R34 #2 order", "icon", { 777, 345, 344, 9999 }, nil, { open, { "catalog", allTo355 }, { 1, "row", 777 } },
                                            { [355] = 344, [9999] = 9999 })
                                        play("Astra R34 #2 order, itself", "icon", { 344, 345, 355, 9999 }, nil, { open, { "catalog", allTo355 }, { 1, "row", 345 } },
                                            { [355] = 344, [9999] = 9999 }, { [355] = ownSettings(355) })
                                        -- Sounds that are yet to be moved belong to the one that had them, and those of nobody go to all once they are found
                                        play("Astra R34 #2 pending", "icon", { 344, 555, 9999 }, nil, { open, { "catalog", with555, false }, { "refresh" }, { 1, "row", 344 } },
                                            { [355] = 555, [9999] = 9999 })
                                        play("Astra R34 #2 pending, 555 first", "icon", { 555, 344, 9999 }, nil, { open, { "catalog", with555 }, { 1, "row", 344 } },
                                            { [355] = 555, [9999] = 9999 })
                                        play("Astra R34 #2 stray sound", "icon", { 555, 556, 9999 }, nil, { open, { "set", 4242, { sound = "Stray" } },
                                            { "catalog", { with555[2], with555[3], { 9205, 4242, nil, { 355 } } }, false }, { "refresh" }, { 1, "row", 555 } },
                                            { [355] = 556, [9999] = 9999 }, { [355] = { sound = "Stray" } })
                                        -- 344 takes its slot back from 500 and 501, which move on together
                                        local function gaveWay(steps, changed)
                                            local all = { open, open, { "catalog", { { 9401, 500, 501, { 344 } } } }, { "type", "healthTint" },
                                                { "catalog", { { 9401, 500, 501, { 355 } }, { 9402, 600, nil, { 344 } } } }, { 2, "add", 344 } }
                                            for _, step in ipairs(steps) do all[#all + 1] = step end
                                            play("Astra R34 #2 gave way", "icon", { 355, 500, 501, 9999 }, { [355] = 400 }, all, { [344] = 344, [355] = 400, [500] = 501, [9999] = 9999 }, changed)
                                        end
                                        gaveWay({ { 1, "row", 500 } })
                                        gaveWay({ { 1, "toggle", 500 } })
                                        gaveWay({ { "set", 500, changed }, { 1, "row", 500 } }, { [500] = changed })
                                        -- 344 becomes the origin of 355, which 777 shares. What it is given there is a change to both.
                                        play("Astra R34 #2 new origin", "icon", { 345, 777, 355, 9999 }, nil, { open, { "catalog", allTo355 }, { 1, "row", 345 }, { "type", "healthTint" },
                                            { "catalog", { only344[1], { 9203, 777, nil, { 355 } } } }, { 1, "add", 344 }, { 1, "toggle", 344 } }, { [355] = 777, [9999] = 9999 },
                                            { [355] = ownSettings(344) })

                                        -- Astra R34 #1: another editor removed it, so a row stands for one that was added again: for what it was tracked
                                        -- for or, without any, for what it shows
                                        for _, displayType in ipairs(both) do
                                            local function again(name, catalog, added, want)
                                                local all = { open, open, { "catalog", catalog }, { 2, "row", 355 } }
                                                for _, spellID in ipairs(added) do all[#all + 1] = { 2, "add", spellID } end
                                                all[#all + 1] = { 1, "row", 355 }
                                                play("Astra R34 #1 again, " .. name, displayType, { 355, 9999 }, { [355] = 344 }, all, want)
                                            end
                                            again("344", only344, { 344 }, { [9999] = 9999 })
                                            again("355", only344, { 355 }, { [9999] = 9999 })
                                            again("both", raw, { 344, 355 }, { [355] = 355, [9999] = 9999 })
                                            again("both, 355 first", raw, { 355, 344 }, { [355] = 355, [9999] = 9999 })

                                            -- Changes that nobody told the editor about
                                            local function untold(name, spells, origins, steps, want, changed)
                                                table.insert(steps, 1, open)
                                                play("Astra R34 untold, " .. name, displayType, spells, origins, steps, want, changed)
                                            end
                                            untold("344 moved", { 344, 9999 }, nil, { { "store", { 344, 355, 9999 }, { [344] = 100, [355] = 344 } }, { "set", 355, ownSettings(344) },
                                                { "set", 344, ownSettings(100) }, { 1, "row", 344 } }, { [344] = 100, [9999] = 9999 })
                                            untold("344 moved next to another one", { 344, 355, 9999 }, { [355] = 344 }, { { "store", { 355, 366, 9999 }, { [355] = 344, [366] = 344 } },
                                                { 1, "row", 344 } }, { [355] = 344, [9999] = 9999 })
                                            untold("no spell", { 344, 9999 }, nil, { { "store", { 355.5, 9999 }, { [355.5] = 344 } }, { "set", 344, {} }, { 1, "row", 344 } }, { [355.5] = 344, [9999] = 9999 },
                                                { [355.5] = {} })
                                            untold("344 joined", { 344, 355, 9999 }, nil, { { "store", { 355, 9999 }, { [355] = 344 } }, { "set", 344, {} }, { 1, "toggle", 344 } }, { [355] = 355, [9999] = 9999 })
                                            untold("344 gone and back", { 344, 345, 9999 }, nil, { { "store", { 345, 9999 } }, { "catalog", { { 9203, 345, nil, { 399 } } } },
                                                { "store", { 344, 399, 9999 }, { [399] = 345 } }, { 1, "row", 344 } }, { [399] = 345, [9999] = 9999 })
                                        end
                                        play("Astra R34 untold, 345 added", "icon", { 344, 9999 }, nil, { open, { "store", { 344, 345, 9999 } }, { "set", 345, ownSettings(345) }, { "catalog", allTo355 },
                                            { 1, "row", 344 } }, { [355] = 345, [9999] = 9999 })
                                        -- What 344 had before it was merged says nothing any more once it is stored elsewhere
                                        play("Astra R34 untold, 344 parted", "icon", { 344, 345, 9999 }, nil, { open, { "catalog", allTo355 },
                                            { "store", { 344, 399, 9999 } }, { "set", 355, {} }, { "set", 344, changed }, { "set", 399, ownSettings(399) },
                                            { "catalog", { { 9203, 344, nil, { 399 } } }, false }, { 1, "row", 9999 }, { 1, "toggle", 399 } }, { [399] = 344 }, { [399] = changed })
                                        -- Browse takes both that are tracked for 344, one of which shares its slot with 345
                                        play("Astra R34 untold, 344 twice", "icon", { 344, 345, 9999 }, nil, { open, { "catalog", allTo355 }, { "store", { 344, 355, 9999 }, { [355] = 344 } },
                                            { 1, "toggle", 344 } }, { [355] = 345, [9999] = 9999 })

                                        -- Astra R34 #3: 344 was stored as 355 when the second editor listed it, and is one entry with 345 since
                                        local function snapshots(name, steps, want)
                                            local all = { open, { "catalog", only344 }, open, { "catalog", bothTo355 } }
                                            for _, step in ipairs(steps) do all[#all + 1] = step end
                                            play("Astra R34 #3 " .. name, "icon", { 344, 345, 9999 }, nil, all, want)
                                        end
                                        snapshots("344 and 345", { { 1, "row", 344 }, { 2, "row", 345 } }, { [9999] = 9999 })
                                        snapshots("345 and 344", { { 2, "row", 345 }, { 1, "row", 344 } }, { [9999] = 9999 })
                                        snapshots("355 and 345", { { 2, "row", 355 }, { 1, "row", 345 } }, { [9999] = 9999 })
                                        snapshots("345 and 355", { { 1, "row", 345 }, { 2, "row", 355 } }, { [9999] = 9999 })
                                        snapshots("344", { { 1, "row", 344 } }, { [355] = 345, [9999] = 9999 })
                                        snapshots("355", { { 2, "row", 355 } }, { [355] = 345, [9999] = 9999 })
                                        snapshots("345", { { 2, "row", 345 } }, { [355] = 344, [9999] = 9999 })
                                        snapshots("344 and 9999", { { 1, "row", 344 }, { 2, "row", 9999 } }, { [355] = 345 })
                                        snapshots("344, 355 is gone", { { 1, "row", 344 }, { 2, "with", 355 }, { 2, "row", 9999 } }, { [355] = 345 })
                                        snapshots("344 and 345, late", { open, { 1, "row", 344 }, { 2, "row", 345 }, { 3, "row", 9999 } }, {})
                                        snapshots("344 in the second one", { { 2, "toggle", 344 }, { 1, "row", 9999 } }, { [355] = 345 })
                                        -- 355 does not stand for 345 any more, so that adding it again takes it out of there
                                        local function partedAgain(name, steps, want)
                                            local all = { { "catalog", parted }, { 2, "add", 345 } }
                                            for _, step in ipairs(steps) do all[#all + 1] = step end
                                            snapshots("parted, " .. name, all, want)
                                        end
                                        partedAgain("nothing removed", { { 2, "row", 9999 } }, { [355] = 344, [399] = 345 })
                                        partedAgain("344 removed", { { 1, "row", 344 } }, { [399] = 345, [9999] = 9999 })
                                        partedAgain("345 removed", { { 1, "row", 345 } }, { [355] = 344, [9999] = 9999 })
                                        partedAgain("both removed", { { 1, "row", 344 }, { 2, "row", 399 } }, { [9999] = 9999 })
                                        -- 345 has a sound for when it is gone, which 344 has none for. Clearing the one they share does not clear that.
                                        do
                                            useRealCatalog(raw)
                                            local tint = newTint(344)
                                            tint.displayType, tint.healthTint, tint.spells = "icon", nil, { 344, 345, 9999 }
                                            tint.auraSounds = { [344] = { added = "A" }, [345] = { added = "B", removed = "C" } }
                                            openEditor(tint)
                                            useRealCatalog(allTo355)
                                            NP.Driver.Refresh()
                                            E.NormalizeAuraSounds(tint)
                                            assert(tint.auraSounds[355].added == "A" and tint.auraSounds[355].removed == nil, "precondition: Astra R34 #2 cleared")
                                            tint.auraSounds = nil
                                            removeRow("Astra R34 #2 cleared", 344)
                                            assertStored("Astra R34 #2 cleared", tint, { 355, 9999 }, { [355] = 345 })
                                            local left = tint.auraSounds and tint.auraSounds[355]
                                            assert(left and left.added == nil and left.removed == "C", "Astra R34 #2 cleared: 345 must keep the sound for when it is gone")
                                        end
                                        -- The catalog can answer late: a lookup for a sound that belongs to nobody moves both to 399 while 344 is removed
                                        do
                                            useRealCatalog(allTo355)
                                            local tint = newTint(344)
                                            tint.displayType, tint.healthTint, tint.spells = "icon", nil, { 344, 345, 9999 }
                                            useRealCatalog(raw)
                                            openEditor(tint)
                                            useRealCatalog(allTo355)
                                            E.NormalizeElement(tint)
                                            assertStored("Astra R34 #3 late", tint, { 355, 355, 9999 }, { [355] = 344 })
                                            tint.auraSounds = { [355] = { added = "Own" }, [4242] = { added = "Stray" } }
                                            local resolve, moved = E.ResolveTrackedSpellID, false
                                            E.ResolveTrackedSpellID = function(spellID)
                                                if spellID == 4242 and not moved then
                                                    moved = true
                                                    useRealCatalog({ { 9203, 355, nil, { 399 } }, raw[1] })
                                                    E.NormalizeElement(tint)
                                                end
                                                return resolve(spellID)
                                            end
                                            local ok, err = pcall(removeRow, "Astra R34 #3 late", 344)
                                            E.ResolveTrackedSpellID = resolve
                                            assert(ok and moved, "Astra R34 #3 late: " .. tostring(err))
                                            assertStored("Astra R34 #3 late, 344 removed", tint, { 399, 9999 }, { [399] = 345 })
                                        end
                                        -- Entries that no editor holds any more can be forgotten in the middle of a refresh
                                        do
                                            useRealCatalog(allTo355)
                                            local tint = newTint(344)
                                            tint.displayType, tint.healthTint, tint.spells = "icon", nil, { 344, 345 }
                                            tint.onlyMineSpells = { [4242] = true }
                                            E.GetTrackedEntries(tint)
                                            local resolve = E.ResolveTrackedSpellID
                                            E.ResolveTrackedSpellID = function(spellID)
                                                if spellID == 4242 then collectgarbage("collect") end
                                                return resolve(spellID)
                                            end
                                            local ok, err = pcall(E.NormalizeElement, tint)
                                            E.ResolveTrackedSpellID = resolve
                                            assert(ok, "Astra R34: a refresh must not need an open editor: " .. tostring(err))
                                            assertStored("Astra R34 forgotten", tint, { 355, 355 }, { [355] = 344 })
                                        end
                                        -- The same rows by the buttons of the real list
                                        for _, first in ipairs({ 344, 345 }) do
                                            useRealCatalog(raw)
                                            local tint = newTint(344)
                                            tint.displayType, tint.healthTint, tint.spells = "icon", nil, { 344, 345, 9999 }
                                            local label = "Astra R34 #3 list, " .. first .. " first"
                                            local rows = openList(label, tint)
                                            useRealCatalog(only344)
                                            E.NormalizeElement(tint)
                                            assertStored(label, tint, { 355, 345, 9999 }, { [355] = 344 })
                                            local commit1, view1 = capturedManualCommit, capturedMapView
                                            local later = openList(label, tint)
                                            useRealCatalog(bothTo355)
                                            E.NormalizeElement(tint)
                                            assert(capturedManualCommit ~= commit1 and view1 ~= capturedMapView, label .. ": both editors must stay apart")
                                            if first == 344 then
                                                rows.Spell344.removeBtn:OnClick()
                                                assertStored(label, tint, { 355, 9999 }, { [355] = 345 })
                                                later.Spell345.removeBtn:OnClick()
                                            else
                                                rows.Spell345.removeBtn:OnClick()
                                                assertStored(label, tint, { 355, 9999 }, { [355] = 344 })
                                                later.Spell355.removeBtn:OnClick()
                                            end
                                            assertStored(label .. ", both removed", tint, { 9999 }, {})
                                        end

                                        -- Astra R35 #1: what replaced an entry in place is somebody else's, so that its row must not take it
                                        for _, displayType in ipairs(both) do
                                            local function replaced(name, spells, origins, store, steps, want, changed)
                                                local all = { open, { "store", unpack(store) }, unpack(steps) }
                                                play("Astra R35 #1 " .. name, displayType, spells, origins, all, want, changed)
                                            end
                                            local given100 = { "set", 344, ownSettings(100) }
                                            for name, was in pairs({ ["200"] = { [344] = 200 }, itself = {} }) do
                                                local function by100(what, steps, want)
                                                    table.insert(steps, 1, given100)
                                                    replaced(name .. ", " .. what, { 344, 9999 }, was, { { 344, 9999 }, { [344] = 100 } }, steps, want)
                                                end
                                                by100("344 removed", { { 1, "row", 344 } }, { [344] = 100, [9999] = 9999 })
                                                by100("344 removed twice", { { 1, "row", 344 }, { 1, "row", 344 } }, { [9999] = 9999 })
                                                by100("9999 removed", { { 1, "row", 9999 } }, { [344] = 100 })
                                                by100("100 removed in Browse", { { 1, "toggle", 100 } }, { [9999] = 9999 })
                                                by100("seen by a new editor", { open, { 1, "row", 344 }, { 2, "row", 9999 } }, { [344] = 100 })
                                            end
                                            -- 100 was there before, so that it can only have been stored elsewhere or merged
                                            replaced("by the next one, 344 removed", { 344, 355, 9999 }, { [344] = 200, [355] = 100 }, { { 344, 9999 }, { [344] = 100 } },
                                                { given100, { "set", 355, {} }, { 1, "row", 344 } }, { [344] = 100, [9999] = 9999 })
                                            replaced("as the next one, 344 removed", { 344, 355, 9999 }, { [355] = 100 }, { { 344, 355, 9999 }, { [344] = 100, [355] = 100 } },
                                                { given100, { 1, "row", 344 } }, { [344] = 100, [355] = 100, [9999] = 9999 })
                                            replaced("as the next one, 355 removed", { 344, 355, 9999 }, { [355] = 100 }, { { 344, 355, 9999 }, { [344] = 100, [355] = 100 } },
                                                { given100, { 1, "row", 355 } }, { [344] = 100, [9999] = 9999 })
                                            -- 345 is merged with what replaced 355 <- 200 since then, and stays once that is gone
                                            local all = { { "set", 355, ownSettings(100) }, { "alias", { [100] = 355, [345] = 355 } } }
                                            for name, case in pairs({
                                                ["355 removed"] = { { { 1, "row", 355 } }, { [355] = 100, [9999] = 9999 }, { [355] = { sound = "Sound100", onlyMine = false, missing = true } } },
                                                ["345 removed"] = { { { 1, "row", 345 } }, { [355] = 100, [9999] = 9999 } },
                                                ["100 removed"] = { { { 1, "toggle", 100 } }, { [355] = 345, [9999] = 9999 } },
                                                ["355 and 100 removed"] = { { { 1, "with", 355 }, { 1, "row", 9999 }, { 1, "toggle", 100 } }, { [355] = 345 } },
                                            }) do
                                                replaced("then merged, " .. name, { 345, 355, 9999 }, { [355] = 200 }, { { 345, 355, 9999 }, { [355] = 100 } },
                                                    { all[1], all[2], unpack(case[1]) }, case[2], case[3])
                                            end
                                        end
                                        for _, row in ipairs({ 344, 345 }) do -- both of them were merged into what is replaced
                                            play("Astra R35 #1 merged", "icon", { 344, 345, 9999 }, nil, { open, { "catalog", allTo355 }, { "store", { 355, 9999 }, { [355] = 100 } },
                                                { "set", 355, ownSettings(100) }, { 1, "row", row } }, { [355] = 100, [9999] = 9999 })
                                        end

                                        -- Only a health tint can take 200 as the origin of its 366 after the first editor listed that for 366. Once it
                                        -- is replaced, the row does not stand for a 200 that comes back: nobody saw it there.
                                        do
                                            local function joined(name, steps, want)
                                                play("Astra R35 #1 joined, " .. name, "healthTint", { 366, 9999 }, nil,
                                                    { open, open, { "alias", { [200] = 366 } }, { 2, "add", 200 }, unpack(steps) }, want)
                                            end
                                            local by300 = { "store", { 366, 9999 }, { [366] = 300 } }
                                            joined("nothing removed", {}, { [366] = 200, [9999] = 9999 })
                                            joined("366 removed", { { 1, "row", 366 } }, { [9999] = 9999 })
                                            joined("366 removed after 366 came back", { { 2, "toggle", 200 }, { 2, "add", 366 }, { 1, "row", 366 } }, { [9999] = 9999 })
                                            joined("366 removed after 200 was added elsewhere", { by300, { "set", 366, ownSettings(300) }, { "alias", { [200] = 355 } },
                                                { 2, "add", 200 }, { 1, "row", 366 } }, { [366] = 300, [355] = 200, [9999] = 9999 })
                                            joined("366 removed after 200 was stored again", { by300, open, { "store", { 366, 9999 }, { [366] = 200 } },
                                                { "set", 366, ownSettings(200) }, { 1, "row", 366 } }, { [366] = 200, [9999] = 9999 })
                                        end

                                        -- Astra R35 #2: 345 is merged with others until it is added on its own. It takes what is its own with it.
                                        for _, displayType in ipairs(both) do
                                            local all = { [344] = 355, [345] = 355, [346] = 355 }
                                            local apart345 = { "alias", { [344] = 355, [345] = 399, [346] = 355 } }
                                            local function apart(name, spells, steps, want, changed)
                                                play("Astra R35 #2 " .. name, displayType, spells, nil, { open, open, { "alias", all }, unpack(steps) }, want, changed)
                                            end
                                            local two, three = { 344, 345, 9999 }, { 344, 345, 346, 9999 }
                                            apart("two", two, { apart345, { 1, "add", 345 } }, { [355] = 344, [399] = 345, [9999] = 9999 })
                                            apart("two, late", two, { open, apart345, { 3, "add", 345 }, { 3, "row", 399 } }, { [355] = 344, [9999] = 9999 })
                                            apart("345 is the first", { 345, 777, 9999 }, { { "alias", { [345] = 355, [777] = 355 } }, { "alias", { [345] = 355, [777] = 399 } },
                                                { 1, "add", 777 } }, { [355] = 345, [399] = 777, [9999] = 9999 })
                                            apart("the rest removed", two, { apart345, { 1, "add", 345 }, { 2, "row", 344 } }, { [399] = 345, [9999] = 9999 })
                                            apart("three", three, { apart345, { 1, "add", 345 } }, { [355] = 344, [399] = 345, [9999] = 9999 })
                                            apart("three, 344 removed", three, { apart345, { 1, "add", 345 }, { 2, "row", 344 } }, { [355] = 346, [399] = 345, [9999] = 9999 })
                                            apart("three, 346 removed", three, { apart345, { 1, "add", 345 }, { 1, "toggle", 346 } }, { [355] = 344, [399] = 345, [9999] = 9999 })
                                            apart("one after the other", three, { apart345, { 1, "add", 345 }, { "alias", { [344] = 355, [345] = 399, [346] = 377 } },
                                                { 2, "add", 346 } }, { [355] = 344, [377] = 346, [399] = 345, [9999] = 9999 })
                                            -- What was changed for all of them goes with each one, and the rest is still their own
                                            local changedAll = { sound = "Changed", onlyMine = false, missing = true }
                                            local own345 = { sound = "Changed", onlyMine = true, missing = true }
                                            apart("sound changed", two, { { "set", 355, changedAll }, apart345, { 1, "add", 345 } }, { [355] = 344, [399] = 345, [9999] = 9999 },
                                                { [355] = { sound = "Changed", onlyMine = false }, [399] = own345 })
                                            apart("cleared", two, { { "set", 355, { onlyMine = false } }, apart345, { 1, "add", 345 } }, { [355] = 344, [399] = 345, [9999] = 9999 },
                                                { [355] = { onlyMine = false }, [399] = { onlyMine = true } })
                                            apart("changed after the first one", three, { apart345, { 1, "add", 345 }, { "set", 355, changedAll },
                                                { "alias", { [344] = 355, [345] = 399, [346] = 377 } }, { 2, "add", 346 } }, { [355] = 344, [377] = 346, [399] = 345, [9999] = 9999 },
                                                { [355] = changedAll, [377] = changedAll })
                                            -- 345 has none of its own any more once it is removed, or when it was never added
                                            apart("removed before", two, { { 2, "row", 345 }, apart345, { 1, "add", 345 } }, { [355] = 344, [399] = 345, [9999] = 9999 })
                                            apart("new", { 344, 9999 }, { apart345, { 1, "add", 345 } }, { [355] = 344, [399] = 345, [9999] = 9999 })
                                            -- Nothing tells them apart if they were merged before the editor was opened
                                            play("Astra R35 #2 merged before", displayType, { 355, 9999 }, { [355] = 344 }, { open, apart345, { 1, "add", 345 } },
                                                { [355] = 344, [399] = 345, [9999] = 9999 })
                                        end
                                        for _, catalog in ipairs({ parted, { { 9202, 344, nil, { 355 } }, { 9203, 345, nil, { 399, 377 } } } }) do
                                            play("Astra R35 #2 catalog", "icon", { 344, 345, 9999 }, nil, { open, { "catalog", allTo355 }, { "catalog", catalog }, { 1, "add", 345 } },
                                                { [355] = 344, [399] = 345, [9999] = 9999 })
                                        end
                                        -- The tint next to them wants something else of 345's aura, so that 345 stays stored as itself. What is
                                        -- stored as 345 has to make room for that.
                                        local toTint, from100 = { "type", "healthTint" }, { 9205, 100, nil, { 345 } }
                                        local next777 = { { 9202, 344, nil, { 355 } }, { 9203, 345, nil, { 399, 366 } }, { 9204, 777, nil, { 399, 788 } } }
                                        play("Astra R35 #2 raw", "icon", { 344, 345, 777, 9999 }, nil, { open, { "catalog", bothTo355 }, toTint, { "catalog", next777 }, { 1, "add", 345 } },
                                            { [345] = 345, [355] = 344, [399] = 777, [9999] = 9999 })
                                        play("Astra R35 #2 raw, changed", "icon", { 344, 345, 777, 9999 }, nil, { open, { "catalog", bothTo355 }, toTint,
                                            { "set", 355, { sound = "Changed", onlyMine = false, missing = true } }, { "catalog", next777 }, { 1, "add", 345 } },
                                            { [345] = 345, [355] = 344, [399] = 777, [9999] = 9999 }, { [345] = { sound = "Changed", onlyMine = true, missing = true },
                                                [355] = { sound = "Changed", onlyMine = false, missing = true } })
                                        play("Astra R35 #2 makes room", "icon", { 100, 344, 345, 777, 9999 }, nil, { open, { "catalog", bothTo355 }, toTint,
                                            { "catalog", { from100, unpack(next777) } }, { 1, "add", 345 } },
                                            { [100] = 100, [345] = 345, [355] = 344, [399] = 777, [9999] = 9999 })
                                        -- 100 is taken as well, and so is what that was given for. Nothing may change then: 345 is still a part of 355.
                                        local origins = { [100] = 500, [345] = 100, [500] = 100 }
                                        for removed, left in pairs({ [344] = 345, [9999] = 344 }) do
                                            play("Astra R35 #2 no room", "icon", { 344, 345, 777, 9999 }, nil, { open, { "catalog", bothTo355 },
                                                { "store", { 100, 345, 355, 500, 777, 9999 }, { [100] = 500, [345] = 100, [355] = 344, [500] = 100 } }, { "set", 100, {} }, { "set", 345, {} }, { "set", 500, {} },
                                                toTint, { "catalog", { { 9205, 100, nil, { 345, 500 } }, { 9206, 500, nil, { 100 } }, unpack(next777) } }, { 1, "add", 345 }, { 1, "toggle", removed } },
                                                { [100] = origins[100], [345] = origins[345], [500] = origins[500], [355] = left, [399] = 777, [9999] = removed == 344 and 9999 or nil },
                                                { [100] = {}, [345] = {}, [500] = {} })
                                        end
                                        -- What is stored as the aura already takes 345 as its origin. What it has comes first, as with every merge.
                                        for aura, settings in pairs({ [555] = { sound = "Changed", onlyMine = true, missing = true }, [566] = { sound = "Sound566", onlyMine = false, missing = true } }) do
                                            local changed355 = { sound = "Changed", onlyMine = false, missing = true }
                                            play("Astra R35 #2 joins " .. aura, "icon", { 344, 345, aura, 9999 }, nil, { open, { "catalog", bothTo355 }, toTint, { "set", 355, changed355 },
                                                { "catalog", { { 9202, 344, nil, { 355 } }, { 9203, 345, nil, { aura } }, { 9204, 777, nil, { aura } } } }, { 1, "add", 345 } },
                                                { [355] = 344, [aura] = 345, [9999] = 9999 }, { [355] = changed355, [aura] = settings })
                                        end

                                        -- Opus R35: what is left is Missing if any of them is, wherever that one comes
                                        for _, case in ipairs({ { { 344, 345, 346 }, 344 }, { { 345, 346, 777 }, 345 }, { { 344, 346, 777 }, 344 } }) do
                                            local spells, alias = { 9999, 500, unpack(case[1]) }, { [500] = 355 }
                                            for _, spellID in ipairs(case[1]) do alias[spellID] = 355 end
                                            local own = ownSettings(case[2])
                                            own.missing = true
                                            play("Opus R35 heirs " .. table.concat(case[1], " "), "healthTint", spells, nil, { open, { "alias", alias }, { 1, "row", 500 } },
                                                { [355] = case[2], [9999] = 9999 }, { [355] = own })
                                        end
                                        play("Opus R35 heirs, none", "healthTint", { 344, 346, 777, 9999 }, nil, { open, { "alias", { [344] = 355, [346] = 355, [777] = 355 } }, { 1, "row", 777 } },
                                            { [355] = 344, [9999] = 9999 })

                                        -- Astra R35 #3: the third editor lists both as 355. Each of them can be gone or added again by now, which its
                                        -- row stands for one by one.
                                        for _, displayType in ipairs(both) do
                                            local all, to399 = { "alias", { [344] = 355, [345] = 355, [346] = 355 } }, { "alias", { [344] = 355, [345] = 399, [346] = 377 } }
                                            local function late(name, steps, want, changed)
                                                play("Astra R35 #3 " .. name, displayType, { 344, 345, 346, 9999 }, nil, { open, open, all, open, unpack(steps) }, want, changed)
                                            end
                                            local stale = { 3, "row", 355 }
                                            late("344 again", { { 1, "row", 344 }, to399, { 2, "add", 344 }, stale }, { [9999] = 9999 })
                                            late("345 again", { { 1, "row", 345 }, to399, { 2, "add", 345 }, stale }, { [9999] = 9999 })
                                            late("345 apart", { to399, { 2, "add", 345 }, stale }, { [9999] = 9999 })
                                            late("344 and 345 again", { { 1, "row", 344 }, { 2, "row", 345 }, to399, { 2, "add", 345 }, { 2, "add", 344 }, stale }, { [9999] = 9999 })
                                            late("all again", { { 1, "row", 344 }, { 2, "row", 345 }, { 1, "toggle", 346 }, to399, { 2, "add", 346 }, { 2, "add", 345 }, { 2, "add", 344 }, stale },
                                                { [9999] = 9999 })
                                            late("only 346 again", { { 1, "row", 344 }, { 2, "row", 345 }, { 1, "toggle", 346 }, to399, { 2, "add", 346 }, stale }, { [9999] = 9999 })
                                            late("none again", { { 1, "row", 344 }, to399, stale }, { [9999] = 9999 })
                                            late("9999 removed", { { 1, "row", 344 }, to399, { 2, "add", 344 }, { 3, "row", 9999 } }, { [355] = 344, [399] = 345 })
                                            -- 100 and 355 are none of theirs. Only a row with nothing left of its own stands for what it shows.
                                            local onto355 = { "alias", { [100] = 355, [344] = 366, [345] = 399, [346] = 377 } }
                                            late("100 as 355", { { 1, "row", 344 }, onto355, { 2, "add", 100 }, stale }, { [355] = 100, [9999] = 9999 })
                                            late("100 as 355, 344 again", { { 1, "row", 344 }, onto355, { 2, "add", 100 }, { 2, "add", 344 }, stale }, { [355] = 100, [9999] = 9999 })
                                            late("355 itself", { { 1, "row", 344 }, onto355, { 2, "add", 355 }, stale }, { [355] = 355, [9999] = 9999 })
                                            late("355 itself, 344 again", { { 1, "row", 344 }, { 1, "toggle", 345 }, { 1, "toggle", 346 }, onto355, { 2, "add", 355 }, { 2, "add", 344 }, stale },
                                                { [355] = 355, [9999] = 9999 })
                                            late("only 355 itself", { { 1, "row", 344 }, { 1, "toggle", 345 }, { 1, "toggle", 346 }, onto355, { 2, "add", 355 }, stale }, { [9999] = 9999 })
                                        end
                                        -- 555 takes 344 as its origin, but has a row of its own
                                        play("Astra R35 #3 listed", "icon", { 344, 345, 555, 9999 }, nil, { open, open, { "catalog", bothTo355 }, open, { 1, "row", 344 }, toTint,
                                            { "catalog", { { 9203, 345, nil, { 355 } }, { 9202, 344, nil, { 555 } }, { 9204, 777, nil, { 555 } } } }, { 2, "add", 344 }, { 3, "row", 355 } },
                                            { [555] = 344, [9999] = 9999 })
                                        -- Two that were both tracked for 300 are merged, removed and there again
                                        play("Astra R35 #3 twins", "icon", { 100, 344, 9999 }, { [100] = 300, [344] = 300 }, { open, { "alias", { [100] = 355, [344] = 355 } }, open,
                                            { "store", { 9999 } }, { "set", 355, {} }, { 1, "row", 9999 }, { "store", { 366, 377 }, { [366] = 300, [377] = 300 } }, { 2, "row", 355 } }, {})
                                        -- The row only stood for one of them, so it takes no more than one
                                        play("Astra R35 #3 one of twins", "icon", { 344, 9999 }, { [344] = 300 }, { open, open, { "store", { 9999 } }, { "set", 344, {} },
                                            { 1, "row", 9999 }, { "store", { 366, 377 }, { [366] = 300, [377] = 300 } }, { 2, "row", 344 } }, { [377] = 300 }, { [377] = {} })

                                        -- What a spell gets back is stored on an element that has none of that yet, and nothing is touched without any
                                        do
                                            local bare = { spells = { 399 } }
                                            E.GiveTrackedSettings(bare, 399, { { flags = { onlyMine = false, missing = true }, sounds = { added = "Own" } } })
                                            assert(bare.onlyMineSpells[399] == false and bare.auraSounds[399].added == "Own" and bare.healthTint == nil,
                                                "Astra R35 #2: settings must be stored where there were none")
                                            local sounds = bare.auraSounds[399]
                                            E.GiveTrackedSettings(bare, 399, {})
                                            assert(bare.auraSounds[399] == sounds, "Astra R35 #2: nothing to give back must not touch the settings")
                                            bare.auraSounds = {}
                                            E.GiveTrackedSettings(bare, 399, { { flags = {}, sounds = {} } })
                                            assert(bare.auraSounds == nil and bare.onlyMineSpells[399] == false, "Astra R35 #2: no sounds must not leave an empty table")
                                        end

                                        assert(pcall(E.FinishTrackedMove, newTint(355), nil, {}), "Opus R35: an element that nobody lists has nothing to finish")

                                        -- Astra R36 #1: any look at the catalog can refresh the same element. Whenever that happens, both have to end up as if
                                        -- it had not, with settings of their own for when they are taken apart.
                                        do
                                            local spellData = ns.CDMSpellData
                                            local function sameAsWithout(label, build, spells, strays, before, after, during)
                                                -- `at` is which look starts a refresh, or all of them do
                                                local function run(at, isLater)
                                                    useRealCatalog(raw)
                                                    local tint = newTint(spells[1])
                                                    tint.displayType, tint.spells = "icon", deepCopyLocal(spells)
                                                    tint.healthTint = nil
                                                    for _, storedID in ipairs(spells) do give(tint, storedID, ownSettings(storedID)) end
                                                    for _, stray in ipairs(strays) do tint.onlyMineSpells[stray] = true end
                                                    local entries = build.GetTrackedEntries(tint)
                                                    before(tint)
                                                    if isLater then during() end
                                                    local looks, isBusy = 0, false
                                                    local resolve, ambiguous, listed = build.ResolveTrackedSpellID, spellData.GetAmbiguousAuras, spellData.GetAuraIDsForSpell
                                                    local function look()
                                                        if isBusy then return end
                                                        looks = looks + 1
                                                        if at ~= "each" and looks ~= at then return end
                                                        isBusy = true
                                                        if during then during() end
                                                        build.NormalizeElement(tint)
                                                        isBusy = false
                                                    end
                                                    build.ResolveTrackedSpellID = function(...) look() return resolve(...) end
                                                    spellData.GetAmbiguousAuras = function(...) look() return ambiguous(...) end
                                                    spellData.GetAuraIDsForSpell = function(...) look() return listed(...) end
                                                    local ok, err = pcall(build.NormalizeElement, tint)
                                                    build.ResolveTrackedSpellID, spellData.GetAmbiguousAuras, spellData.GetAuraIDsForSpell = resolve, ambiguous, listed
                                                    assert(ok, label .. ": " .. tostring(err))
                                                    build.NormalizeAuraSounds(tint)
                                                    local merged = describe(tint)
                                                    after(build, tint)
                                                    build.NormalizeElement(tint)
                                                    build.NormalizeAuraSounds(tint)
                                                    local tracked = {}
                                                    for i, entry in ipairs(build.GetTrackedEntries(tint)) do tracked[i] = entry.storedID .. "<-" .. entry.trackedFor end
                                                    table.sort(tracked)
                                                    assert(entries == build.GetTrackedEntries(tint), label .. ": the entries must stay the same ones")
                                                    ns.CDMAuraRuntime = savedRuntime
                                                    return merged .. " / " .. describe(tint) .. " / " .. table.concat(tracked, " "), looks
                                                end
                                                local want = run(0, during ~= nil) -- what the catalog says last counts
                                                local _, looks = run(0)
                                                assert(looks > 3, "precondition: " .. label .. " (got " .. looks .. " looks)")
                                                for at = 1, looks do
                                                    local got = run(at)
                                                    assert(got == want, ("%s, refreshed at look %d: must be {%s} (got {%s})"):format(label, at, want, got))
                                                end
                                                local got = run("each")
                                                assert(got == want, ("%s, refreshed at each look: must be {%s} (got {%s})"):format(label, want, got))
                                                return want
                                            end
                                            local function nothing() end
                                            local function apart(build, tint) -- 345 is stored as 399 from then on
                                                useRealCatalog(parted)
                                                local taken = build.ReleaseTrackedSpell(tint, 345)
                                                tint.spells[#tint.spells + 1], tint.sourceSpells[399] = 399, 345
                                                build.GiveTrackedSettings(tint, 399, taken)
                                            end
                                            for name, catalog in pairs({ both = bothTo355, all = allTo355 }) do
                                                local got = sameAsWithout("Astra R36 #1 merged by " .. name, E, { 344, 345, 9999 }, {}, function() useRealCatalog(catalog) end, apart)
                                                assert(got == "355<-344: Sound344 false; 9999<-9999: Sound9999 true / "
                                                    .. "355<-344: Sound344 false; 399<-345: Sound345 true; 9999<-9999: Sound9999 true / 355<-344 399<-345 9999<-9999",
                                                    "Astra R36 #1: 345 must keep what is its own (got " .. got .. ")")
                                            end
                                            -- An Only Mine that nothing on the element explains is looked up as well, while 344 takes the slot that 355 leaves
                                            local function chain() ns.CDMAuraRuntime = { ResolveAbilityAuraSpellID = function(id) return ({ [344] = 355, [355] = 377 })[id] or id, id == 344 or id == 355 end } end
                                            local got = sameAsWithout("Astra R36 #1 stray", E, { 344, 355, 9999 }, { 4242 }, chain, nothing)
                                            assert(got:find("355<-344: Sound344 false; 377<-355: Sound355 true", 1, true) == 1, "Astra R36 #1: each must keep its Only Mine (got " .. got .. ")")
                                            sameAsWithout("Astra R36 #1 two strays", E, { 344, 355, 9999 }, { 4242, 4343 }, function()
                                                ns.CDMAuraRuntime = { ResolveAbilityAuraSpellID = function(id) return ({ [344] = 355, [355] = 377, [4242] = 355 })[id] or id, id == 344 or id == 355 or id == 4242 end }
                                            end, nothing)
                                            -- 1001 is stored elsewhere by the time that its cycle was followed to the end
                                            local cycle = { [1002] = 1003, [1003] = 1004, [1004] = 1001 }
                                            local function cycleTo(aura)
                                                ns.CDMAuraRuntime = { ResolveAbilityAuraSpellID = function(id) return id == 1001 and aura or cycle[id] or id, id == 1001 or cycle[id] ~= nil end }
                                            end
                                            got = sameAsWithout("Astra R36 #4 cycle that ends", E, { 1001, 9999 }, {}, function(tint)
                                                tint.sourceSpells = { [1001] = 77 }
                                                cycleTo(1002)
                                            end, nothing, function() cycleTo(355) end)
                                            assert(got:find("355<-77: Sound1001 true", 1, true) == 1, "Astra R36 #4: 1001 must follow the latest catalog (got " .. got .. ")")
                                            -- What is left of a walk is worthless once a refresh starts in it, so the next look has to be the first one of a new walk
                                            for _, at in ipairs({ 1001, 1002, 1003, 1004 }) do
                                                cycleTo(1002)
                                                local tint = newTint(1001)
                                                tint.spells, tint.sourceSpells = { 1001, 9999 }, { [1001] = 77 }
                                                local resolve, state, firstID, nextID = E.ResolveTrackedSpellID, "before", nil, nil
                                                E.ResolveTrackedSpellID = function(id)
                                                    firstID = firstID or id
                                                    if state == "after" then
                                                        nextID = nextID or id
                                                    elseif state == "before" and id == at then
                                                        state = "during"
                                                        E.NormalizeElement(tint)
                                                        state = "after"
                                                    end
                                                    return resolve(id)
                                                end
                                                E.NormalizeElement(tint)
                                                E.ResolveTrackedSpellID = resolve
                                                assert(nextID and nextID == firstID,
                                                    ("Astra R36 #4 refresh at %d: must start again with %d right away (got %s)"):format(at, firstID, tostring(nextID)))
                                            end
                                            ns.CDMAuraRuntime = nil
                                            -- One that is known already must not be looked up, whether it is stored, was stored or is going to be
                                            for _, spells in ipairs({ { 344 }, { 355 }, { 344, 9999 } }) do
                                                local looks = {}
                                                for i, onlyMine in ipairs({ {}, { [344] = true, [355] = false, [spells[2] or 355] = true } }) do
                                                    if spells[1] == 355 then onlyMine[344] = nil end
                                                    useRealCatalog(bothTo355)
                                                    local tint = newTint(spells[1])
                                                    tint.spells, tint.onlyMineSpells = deepCopyLocal(spells), onlyMine
                                                    local resolve = E.ResolveTrackedSpellID
                                                    looks[i] = 0
                                                    E.ResolveTrackedSpellID = function(...) looks[i] = looks[i] + 1 return resolve(...) end
                                                    E.NormalizeElement(tint)
                                                    E.ResolveTrackedSpellID = resolve
                                                    assert(tint.spells[1] == 355, "precondition: Astra R36 #1 known")
                                                end
                                                assert(looks[1] == looks[2], ("Astra R36 #1: %d must not be looked up again (%d looks, then %d)"):format(spells[1], looks[1], looks[2]))
                                            end
                                            -- The catalog itself is another one after that look
                                            local moved = { { 9202, 344, nil, { 377 } }, { 9203, 345, nil, { 377 } } }
                                            got = sameAsWithout("Astra R36 #1 new catalog", E, { 344, 345, 9999 }, {}, function() useRealCatalog(bothTo355) end, nothing,
                                                function() useRealCatalog(moved) end)
                                            assert(got:find("377<-344: Sound344 false; 9999<-9999", 1, true) == 1 and got:find("377<-344 377<-345 9999<-9999", 1, true),
                                                "Astra R36 #1: the latest catalog must count (got " .. got .. ")")
                                            got = sameAsWithout("Astra R36 #1 strays, new catalog", E, { 344, 9999 }, { 4242, 4343 }, function()
                                                useRealCatalog({ bothTo355[1], { 9205, 4242, nil, { 366 } }, { 9206, 4343, nil, { 377 } } })
                                            end, nothing, function() useRealCatalog({ bothTo355[1] }) end)
                                            assert(got:find("355<-344: Sound344 false; 9999<-9999: Sound9999 true; leftover 4242<-4242: None true; leftover 4343<-4343: None true", 1, true) == 1,
                                                "Astra R36 #1: the latest catalog must count for a stray one too (got " .. got .. ")")
                                        end

                                        -- Astra R36 #2: somebody takes merged spells apart in place. Each entry has to go with its own one, or removing it would
                                        -- leave the other one behind.
                                        for _, displayType in ipairs(both) do
                                            -- What each origin stands for once they are taken apart
                                            local function standsFor(origins)
                                                local aliases = {}
                                                for storedID, origin in pairs(origins) do aliases[origin] = storedID end
                                                return aliases
                                            end
                                            local function split(name, spells, origins, aliases, store, steps, want, changed)
                                                for _, refreshed in ipairs({ true, false }) do
                                                    -- 1 lists every spell on its own, and 2 lists them merged
                                                    local all = { open, { "alias", aliases }, open }
                                                    for _, storedID in ipairs(spells) do
                                                        if aliases[storedID] then all[#all + 1] = { "set", aliases[storedID], {} } end
                                                    end
                                                    all[#all + 1] = { "store", store, store.origins }
                                                    all[#all + 1] = { "silent", standsFor(store.origins) }
                                                    for _, storedID in ipairs(store) do all[#all + 1] = { "set", storedID, ownSettings(store.origins[storedID] or storedID) } end
                                                    if refreshed then all[#all + 1] = { "refresh" } end
                                                    for _, step in ipairs(steps) do all[#all + 1] = step end
                                                    play(("Astra R36 #2 %s, refreshed %s"):format(name, tostring(refreshed)), displayType, spells, origins, all, want, changed)
                                                end
                                            end
                                            local two = { [344] = 355, [345] = 355 }
                                            for to, own in pairs({ [399] = { 355, 399, 9999, origins = { [355] = 344, [399] = 345 } }, [345] = { 345, 355, 9999, origins = { [355] = 344 } } }) do
                                                local function pair(name, steps, want) split(("to %d, %s"):format(to, name), { 344, 345, 9999 }, nil, two, own, steps, want) end
                                                pair("nothing removed", { { 1, "row", 9999 } }, { [355] = 344, [to] = 345 })
                                                pair("merged row removed", { { 2, "row", 355 } }, { [9999] = 9999 })
                                                pair("345 removed", { open, { 3, "row", to } }, { [355] = 344, [9999] = 9999 })
                                                pair("345 and stale 344 removed", { open, { 3, "row", to }, { 1, "row", 344 } }, { [9999] = 9999 })
                                                pair("344 and stale 345 removed", { open, { 3, "row", 355 }, { 1, "row", 345 } }, { [9999] = 9999 })
                                                pair("stale 344 removed", { { 1, "row", 344 } }, { [to] = 345, [9999] = 9999 })
                                                pair("stale 345 removed", { { 1, "row", 345 } }, { [355] = 344, [9999] = 9999 })
                                                pair("345 removed in Browse", { { 2, "toggle", 345 }, { 1, "row", 344 } }, { [9999] = 9999 })
                                            end
                                            -- The one that 355 was tracked for can be the one that leaves
                                            split("344 leaves", { 344, 345, 9999 }, nil, two, { 355, 399, 9999, origins = { [355] = 345, [399] = 344 } }, { { 1, "row", 344 } }, { [355] = 345, [9999] = 9999 })
                                            split("344 leaves", { 344, 345, 9999 }, nil, two, { 355, 399, 9999, origins = { [355] = 345, [399] = 344 } }, { { 2, "row", 355 } }, { [9999] = 9999 })

                                            -- Only one of three leaves. The other two are still merged, with settings of their own.
                                            local three = { [344] = 355, [345] = 355, [346] = 355 }
                                            local function partly(name, origins, steps, want, changed)
                                                play("Astra R36 #2 three, " .. name, displayType, { 344, 345, 346, 9999 }, nil, { open, { "alias", three }, open,
                                                    { "store", { 355, 399, 9999 }, origins }, { "silent", standsFor(origins) }, { "set", 399, ownSettings(origins[399]) }, unpack(steps) }, want, changed)
                                            end
                                            local out345, out344 = { [355] = 344, [399] = 345 }, { [355] = 346, [399] = 344 }
                                            local stillMerged = { [355] = { sound = "Sound344", onlyMine = false, missing = true } } -- by 345, which nobody changed since
                                            partly("nothing removed", out345, { { 1, "row", 9999 } }, { [355] = 344, [399] = 345 }, stillMerged)
                                            partly("344 removed", out345, { { 1, "row", 344 } }, { [355] = 346, [399] = 345, [9999] = 9999 })
                                            partly("346 removed", out345, { { 1, "row", 346 } }, { [355] = 344, [399] = 345, [9999] = 9999 })
                                            partly("345 removed", out345, { { 1, "row", 345 } }, { [355] = 344, [9999] = 9999 }, stillMerged)
                                            partly("345 and 344 removed", out345, { { 1, "row", 345 }, { 1, "toggle", 344 } }, { [355] = 346, [9999] = 9999 })
                                            partly("one by one", out345, { open, { 3, "row", 399 }, { 1, "row", 344 }, { 2, "row", 355 } }, { [9999] = 9999 })
                                            partly("merged row removed", out345, { { 2, "row", 355 } }, { [9999] = 9999 })
                                            partly("what is left removed", out345, { open, { 3, "row", 355 } }, { [399] = 345, [9999] = 9999 })
                                            partly("344 leaves, 346 removed", out344, { { 1, "row", 346 } }, { [355] = 345, [399] = 344, [9999] = 9999 })
                                            partly("344 leaves, one by one", out344, { { 1, "row", 346 }, { 2, "row", 355 } }, { [9999] = 9999 })
                                            split("three, all of them", { 344, 345, 346, 9999 }, nil, three, { 355, 366, 399, 9999, origins = { [355] = 344, [366] = 346, [399] = 345 } },
                                                { { 1, "row", 344 }, { 1, "row", 366 } }, { [399] = 345, [9999] = 9999 })

                                            -- What 345 had before it was merged says nothing any more once it is alone, so that 355 keeps what it has by now
                                            play("Astra R36 #2 left alone", displayType, { 344, 345, 9999 }, nil, { open, { "alias", two }, { "store", { 355, 399, 9999 }, { [355] = 345, [399] = 344 } },
                                                { "refresh" }, { 1, "row", 9999 }, { 1, "add", 777 }, { "alias", { [344] = 399, [345] = 355, [777] = 355 } }, { 1, "toggle", 777 } },
                                                { [355] = 345, [399] = 344 }, { [355] = stillMerged[355], [399] = {} })

                                            -- 100 is tracked for 345 as well and shares 355 with it and 344, so that both of them leave with the one spell
                                            local twins = { [100] = 355, [345] = 355 }
                                            for removed, left in pairs({ [399] = { [355] = 344, [9999] = 9999 }, [355] = { [399] = 345, [9999] = 9999 } }) do
                                                play("Astra R36 #2 twins, " .. removed, displayType, { 100, 345, 9999 }, { [100] = 345 }, { open, { "alias", twins }, { 1, "add", 344 },
                                                    { "alias", { [100] = 355, [344] = 355, [345] = 355 } }, { "store", { 355, 399, 9999 }, out345 }, { "silent", standsFor(out345) },
                                                    { "set", 355, ownSettings(344) }, { "set", 399, ownSettings(345) }, open, { 2, "row", removed }, { 2, "row", 9999 } },
                                                    { [removed == 399 and 355 or 399] = left[removed == 399 and 355 or 399] })
                                            end
                                            -- Both that share 355 are tracked for 300. The second one takes the spell that comes back for it.
                                            play("Astra R36 #2 same origin", displayType, { 100, 355, 9999 }, both300, { open, { "alias", { [100] = 355 } }, open,
                                                { "store", { 355, 399, 9999 }, { [355] = 300, [399] = 300 } }, { "set", 399, ownSettings(300) }, { 2, "row", 355 } }, { [9999] = 9999 })
                                            -- 366 was moved to 399, which is not for the 345 that is merged with 344
                                            local function other(name, steps, want, changed)
                                                play("Astra R36 #2 366 moved, " .. name, displayType, { 344, 345, 366, 9999 }, { [366] = 345 }, { open, { "alias", two },
                                                    { "store", { 355, 399, 9999 }, out345 }, { "silent", standsFor(out345) }, { "set", 366, {} }, { "set", 399, ownSettings(345) }, unpack(steps) }, want, changed)
                                            end
                                            other("366 removed", { { 1, "row", 366 } }, { [355] = 344, [9999] = 9999 }, stillMerged)
                                            other("366 and 344 removed", { { 1, "row", 366 }, { 1, "toggle", 344 } }, { [355] = 345, [9999] = 9999 })
                                            -- Nor may it take what is still stored for an entry that is being removed
                                            play("Astra R36 #2 366 removed", displayType, { 344, 345, 366, 9999 }, { [366] = 345 }, { open, { "alias", two }, { 1, "row", 366 }, { 1, "toggle", 344 } },
                                                { [355] = 345, [9999] = 9999 })
                                        end
                                        do -- nothing is left of the merge for the one that stays
                                            useRealCatalog(raw)
                                            local tint = newTint(344)
                                            tint.displayType, tint.healthTint, tint.spells = "icon", nil, { 344, 345 }
                                            local entries = E.GetTrackedEntries(tint)
                                            useRealCatalog(bothTo355)
                                            E.NormalizeElement(tint)
                                            assert(#entries == 2 and entries[1].own and entries[2].own and entries.merged[355], "precondition: Astra R36 #2 merged")
                                            assert(E.GetTrackedEntries(tint) == entries and #entries == 2 and entries[1].own and entries[2].own and entries.merged[355],
                                                "Astra R36 #2: looking must not change a merge")
                                            tint.spells, tint.sourceSpells = { 355, 399 }, { [355] = 344, [399] = 345 }
                                            E.GetTrackedEntries(tint)
                                            assert(#entries == 2 and entries[1].storedID == 355 and entries[2].storedID == 399 and not (entries[1].own or entries[2].own)
                                                and next(entries.merged) == nil, "Astra R36 #2: both entries must be on their own")
                                        end

                                        do -- Which entry goes with which spell, also if two of them are tracked for the same one
                                            local function storedAfter(spells, origins, addedID, apart, apartOrigins)
                                                useRealCatalog(raw)
                                                ns.CDMAuraRuntime = { ResolveAbilityAuraSpellID = function(id) return id < 777 and 355 or id, id < 777 end }
                                                local tint = newTint(spells[1])
                                                tint.displayType, tint.healthTint, tint.spells, tint.sourceSpells = "icon", nil, spells, origins
                                                local entries = E.GetTrackedEntries(tint)
                                                E.NormalizeElement(tint)
                                                if addedID then
                                                    tint.spells[#tint.spells + 1] = addedID
                                                    E.GetTrackedEntries(tint)
                                                    E.NormalizeElement(tint)
                                                end
                                                ns.CDMAuraRuntime = nil
                                                for i, entry in ipairs(entries) do assert(entry.storedID == 355 and entry.own, "precondition: Astra R36 #2 merged entry " .. i) end
                                                tint.spells, tint.sourceSpells = apart, apartOrigins
                                                E.GetTrackedEntries(tint)
                                                local stored = {}
                                                for i, entry in ipairs(entries) do stored[i] = entry.trackedFor .. " " .. entry.storedID end
                                                return table.concat(stored, ", "), entries
                                            end
                                            local got, entries = storedAfter({ 100, 345 }, { [100] = 345 }, 344, { 355, 399 }, { [355] = 344, [399] = 345 })
                                            assert(got == "345 399, 345 399, 344 355", "Astra R36 #2: both 345 must leave (got " .. got .. ")")
                                            assert(not entries[3].own and entries.merged[355] == nil, "Astra R36 #2: 344 must be on its own")
                                            got = storedAfter({ 100, 345 }, { [100] = 345 }, nil, { 355, 399 }, { [355] = 345, [399] = 345 })
                                            assert(got == "345 355, 345 399", "Astra R36 #2: only the second 345 may leave (got " .. got .. ")")
                                            got = storedAfter({ 344, 345 }, nil, nil, { 777, 355 }, { [355] = 344 })
                                            assert(got == "344 355, 345 355, 777 777", "Astra R36 #2: 345 may not take the spell of somebody else (got " .. got .. ")")
                                        end

                                        -- Astra R36 #4: no refresh and no edit may move a spell along a cycle of aliases, however long that is. One that merely
                                        -- leads into a cycle is stored as the first spell of it, and stays there.
                                        for _, length in ipairs({ 2, 3, 8, 9, 10, 11, 20, 50 }) do
                                            local cycle = { [900] = 1001, [901] = 900 }
                                            for i = 1, length do cycle[1000 + i] = 1000 + i % length + 1 end
                                            for _, displayType in ipairs(both) do
                                                local function around(name, spells, origins, steps, want)
                                                    play(("Astra R36 #4 %s, cycle of %d"):format(name, length), displayType, spells, origins, { open, { "alias", cycle }, unpack(steps) }, want)
                                                end
                                                local again = { "refresh" }
                                                around("refreshed", { 1001, 9999 }, { [1001] = 77 }, { again, again, again }, { [1001] = 77, [9999] = 9999 })
                                                around("edited", { 1001, 5555, 9999 }, { [1001] = 77 }, { { 1, "row", 9999 }, { 1, "row", 5555 } }, { [1001] = 77 })
                                                around("the last one", { 1000 + length, 9999 }, { [1000 + length] = 77 }, { again, { 1, "row", 9999 } }, { [1000 + length] = 77 })
                                                around("leads there", { 900, 9999 }, { [900] = 77 }, { again, again, { 1, "row", 9999 } }, { [1001] = 77 })
                                                around("leads there", { 901, 9999 }, { [901] = 77 }, { again, { 1, "row", 9999 } }, { [1001] = 77 })
                                                -- The editor is the first one to notice
                                                play(("Astra R36 #4 only edited, cycle of %d"):format(length), displayType, { 900, 1001, 9999 }, { [900] = 77, [1001] = 78 }, { open,
                                                    { "silent", cycle }, { 1, "row", 9999 } }, { [900] = 77, [1001] = 78 })
                                            end
                                        end
                                        do -- The catalog can be another one after every step. That must end as well, and not only for a refresh.
                                            local resolve = E.ResolveTrackedSpellID
                                            local even = { [900] = 902, [902] = 904, [904] = 906, [906] = 902 }
                                            for _, later in ipairs({ { [902] = 903, [904] = 903, [906] = 903 }, { [902] = 1001, [904] = 1001, [906] = 1001, [1001] = 1002, [1002] = 1003, [1003] = 1001 } }) do
                                                for switchAt = 1, 12 do
                                                    local calls = 0
                                                    E.ResolveTrackedSpellID = function(id)
                                                        calls = calls + 1
                                                        assert(calls < 200, "Astra R36 #4: must not follow the aliases forever")
                                                        return (calls < switchAt and even or later)[id] or id
                                                    end
                                                    local ok, err = pcall(E.IsAliasCycle, 900, 902)
                                                    E.ResolveTrackedSpellID = resolve
                                                    assert(ok and err == false, "Astra R36 #4, another catalog at step " .. switchAt .. ": " .. tostring(err))
                                                end
                                            end
                                            -- Nor can it follow what is no spell
                                            for _, last in ipairs({ SecretSentinel.MakeSecretSentinel(), 0, false }) do
                                                E.ResolveTrackedSpellID = function(id) return id == 902 and 904 or last end
                                                local ok, err = pcall(E.IsAliasCycle, 900, 902)
                                                E.ResolveTrackedSpellID = resolve
                                                assert(ok and err == false, "Astra R36 #4, no spell: " .. tostring(err))
                                            end
                                        end

                                        -- Astra R36: what a spell takes with it includes the changes since it was merged, even if no edit came in between
                                        do
                                            useRealCatalog(raw)
                                            local tint = newTint(344)
                                            tint.displayType, tint.healthTint.missing, tint.spells = "icon", { [345] = true }, { 344, 345, 9999 }
                                            tint.onlyMineSpells = { [344] = false, [345] = true }
                                            tint.auraSounds = { [344] = { added = "A", removed = "R" }, [345] = { added = "B", removed = "Q" } }
                                            local bothAlias = { [344] = 355, [345] = 355 }
                                            openEditor(tint)
                                            ns.CDMAuraRuntime = { ResolveAbilityAuraSpellID = function(id) return bothAlias[id] or id, bothAlias[id] ~= nil end }
                                            NP.Driver.Refresh()
                                            E.NormalizeAuraSounds(tint)
                                            assertStored("Astra R36 released", tint, { 355, 355, 9999 }, { [355] = 344 })
                                            tint.auraSounds[355].added, tint.healthTint.missing[355] = "Changed", nil
                                            local taken = E.ReleaseTrackedSpell(tint, 345)
                                            ns.CDMAuraRuntime = savedRuntime
                                            assert(#taken == 1 and taken[1].sounds.added == "Changed" and taken[1].sounds.removed == "Q" and taken[1].flags.onlyMine == true
                                                and taken[1].flags.missing == nil, "Astra R36: 345 must take its own settings and what was changed since")
                                            assert(tint.auraSounds[355].added == "Changed" and tint.auraSounds[355].removed == "R" and tint.onlyMineSpells[355] == false,
                                                "Astra R36: 344 must keep its own settings and what was changed since")
                                        end

                                        -- Astra R37 #1: the catalog can be read again in the middle of an edit, which refreshes the element. Whenever that is, it
                                        -- has to end up as if the refresh had been ahead of the edit: nothing may be lost, and each spell keeps what is its own.
                                        do
                                            local two, one = { [344] = 355, [345] = 355 }, { [344] = 355 }
                                            -- The first one of `steps` is the edit that the catalog is read in
                                            local function midEdit(name, displayType, spells, aliases, steps, want)
                                                local all = { open, open, { "lazy", aliases }, unpack(steps) }
                                                local function at(look)
                                                    all[3] = { "lazy", aliases, look }
                                                    play(("Astra R37 #1 %s, read at %s"):format(name, tostring(look)), displayType, spells, nil, all, want)
                                                end
                                                at(math.huge)
                                                for look = 1, 200 do
                                                    at(look)
                                                    if look > lastLooks then break end
                                                    assert(look < 200, "precondition: Astra R37 #1 " .. name .. " must end")
                                                end
                                                assert(lastLooks > 2, ("precondition: Astra R37 #1 %s must ask the catalog (got %d)"):format(name, lastLooks))
                                                at("each")
                                            end
                                            for _, displayType in ipairs(both) do
                                                local pair = { 344, 345, 9999 }
                                                midEdit("9999 and 344 removed", displayType, pair, two, { { 1, "row", 9999 }, { 2, "row", 344 } }, { [355] = 345 })
                                                midEdit("9999 and 345 removed", displayType, pair, two, { { 1, "row", 9999 }, { 2, "row", 345 } }, { [355] = 344 })
                                                midEdit("9999 and 344 removed in Browse", displayType, pair, two, { { 1, "toggle", 9999 }, { 2, "toggle", 344 } }, { [355] = 345 })
                                                midEdit("344 removed", displayType, pair, two, { { 1, "row", 344 }, { 2, "row", 9999 } }, { [355] = 345 })
                                                midEdit("345 removed in Browse", displayType, pair, two, { { 1, "toggle", 345 }, { 2, "row", 9999 } }, { [355] = 344 })
                                                midEdit("both removed", displayType, pair, two, { { 1, "row", 344 }, { 2, "row", 345 } }, { [9999] = 9999 })
                                                midEdit("777 added", displayType, pair, two, { { 1, "add", 777 }, { 2, "row", 344 } }, { [355] = 345, [777] = 777, [9999] = 9999 })
                                                midEdit("777 added, 345 removed", displayType, pair, two, { { 1, "add", 777 }, { 2, "toggle", 345 } }, { [355] = 344, [777] = 777, [9999] = 9999 })
                                                midEdit("one of them moves", displayType, pair, one, { { 1, "row", 9999 }, { 2, "row", 345 } }, { [355] = 344 })
                                                midEdit("344 moves", displayType, pair, one, { { 1, "row", 344 } }, { [345] = 345, [9999] = 9999 })
                                            end
                                        end
                                        do -- What is read in the middle of an edit can fail. The element must still be refreshed afterwards, then and later on.
                                            useRealCatalog(raw)
                                            local tint = newTint(344)
                                            tint.displayType, tint.healthTint, tint.spells = "icon", nil, { 344, 345, 9999 }
                                            openEditor(tint)
                                            local editorMap, commit = capturedMapView, capturedManualCommit
                                            local settle, looks = E.SettleTrackedSpells, 0
                                            E.SettleTrackedSpells = function()
                                                looks = looks + 1
                                                ns.CDMAuraRuntime = { ResolveAbilityAuraSpellID = function(id) return id == 344 and 355 or id, id == 344 end }
                                                E.SettleTrackedSpells = settle
                                                E.NormalizeElement(tint)
                                                assertStored("Astra R37 #1 failing, before", tint, { 344, 345, 9999 }, {})
                                                error("Astra R37 #1 fails", 0)
                                            end
                                            editorMap[9999] = nil
                                            local ok, err = pcall(commit)
                                            E.SettleTrackedSpells = settle
                                            assert(looks == 1 and not ok and err == "Astra R37 #1 fails", "Astra R37 #1: the error must get through (got " .. tostring(err) .. ")")
                                            assertStored("Astra R37 #1 failed", tint, { 355, 345, 9999 }, { [355] = 344 })
                                            ns.CDMAuraRuntime = { ResolveAbilityAuraSpellID = function(id) return id == 345 and 366 or id, id == 345 end }
                                            E.NormalizeElement(tint)
                                            assertStored("Astra R37 #1 refreshed after it failed", tint, { 355, 366, 9999 }, { [355] = 344, [366] = 345 })
                                            ns.CDMAuraRuntime = savedRuntime
                                        end

                                        -- What the edit does may depend on whether it finds the old catalog or the new one, but not on a mix of both
                                        do
                                            -- `first` is the outcome with a catalog that was read before, and any one of `others` is fine as well if that comes later
                                            local function decide(name, spells, how, spellID, first, others, origins, before, aliases, after)
                                                local seen = {}
                                                local function at(look)
                                                    useRealCatalog(before or raw)
                                                    local tint = newTint(spells[1])
                                                    tint.displayType, tint.healthTint = "icon", nil
                                                    tint.spells, tint.sourceSpells = deepCopyLocal(spells), deepCopyLocal(origins)
                                                    openEditor(tint)
                                                    local entries = E.GetTrackedEntries(tint)
                                                    local readNow = readLater(tint, aliases or { [344] = 355, [345] = 355 }, look, after)
                                                    addSpell(how, spellID)
                                                    readNow()
                                                    local got, isListed = {}, {}
                                                    for i, entry in ipairs(entries) do got[i] = entry.storedID .. "<-" .. entry.trackedFor end
                                                    table.sort(got)
                                                    for _, storedID in ipairs(tint.spells) do -- a refresh can leave a spell in there twice
                                                        if not isListed[storedID] then
                                                            isListed[storedID], got[#got + 1] = true, storedID .. "=" .. (tint.sourceSpells and tint.sourceSpells[storedID] or storedID)
                                                        end
                                                    end
                                                    ns.CDMAuraRuntime = savedRuntime
                                                    got = table.concat(got, " ")
                                                    assert(got == first or look ~= 1 and others[got],
                                                        ("Astra R37 #1 %s in %s, read at %s: got {%s}"):format(name, how, look, got))
                                                    seen[got] = true
                                                end
                                                at(math.huge)
                                                for look = 1, lastLooks + 1 do at(look) end
                                                assert(seen[first] and (next(others) == nil or next(seen, next(seen)) ~= nil),
                                                    "precondition: Astra R37 #1 " .. name .. " must depend on the catalog")
                                            end
                                            decide("355 toggled", { 344, 345 }, "Browse", 355, "", { ["355<-344 355<-345 355<-355 355=344"] = true })
                                            decide("344 toggled next to 355", { 344, 345, 355 }, "Browse", 344, "355<-345 355<-355 355=355", { ["355<-345 355<-355 355=345"] = true })
                                            for _, how in ipairs({ "Browse all", "Add", "Enter" }) do
                                                decide("344 added", { 345 }, how, 344, "355<-345 355=345", { ["355<-344 355<-345 355=344"] = true, ["355<-344 355<-345 355=345"] = true })
                                            end
                                            for _, how in ipairs(ALL_HOWS) do
                                                decide("777 added", { 399 }, how, 777, "399<-346 411<-777 399=346 411=777", {}, { [399] = 346 },
                                                    { { 9201, 346, nil, { 399 } } }, { [777] = 411 }, { { 9201, 777, nil, { 399 } } })
                                            end
                                        end
                                        do -- Sounds can be saved for a spell that nobody tracks. They belong to the tracked one that the catalog links it to.
                                            local function runtime(aliases)
                                                return { ResolveAbilityAuraSpellID = function(id) return aliases[id] or id, aliases[id] ~= nil end }
                                            end
                                            -- `edit` gets the element, `at` is the look at the catalog that turns the aliases `before` into `after`
                                            local function sweep(name, spells, sounds, before, after, edit, want)
                                                local function at(look)
                                                    useRealCatalog(raw)
                                                    ns.CDMAuraRuntime = runtime(before)
                                                    local tint = newTint(spells[1])
                                                    tint.displayType, tint.healthTint, tint.spells = "icon", nil, deepCopyLocal(spells)
                                                    tint.auraSounds = {}
                                                    for spellID, sound in pairs(sounds) do tint.auraSounds[spellID] = { added = sound } end
                                                    openEditor(tint)
                                                    local readNow = readLater(tint, after, look)
                                                    edit(tint, name .. " at " .. look)
                                                    readNow()
                                                    E.NormalizeElement(tint)
                                                    E.NormalizeAuraSounds(tint)
                                                    ns.CDMAuraRuntime = savedRuntime
                                                    local got = {}
                                                    for spellID, own in pairs(tint.auraSounds or {}) do got[#got + 1] = spellID .. "=" .. own.added end
                                                    table.sort(got)
                                                    got = table.concat(got, " ")
                                                    assert(got == want, ("Astra R37 #1 %s, read at %s: the sounds must be {%s} (got {%s})"):format(name, look, want, got))
                                                    assert(tint._pendingSoundRemap == nil, "Astra R37 #1 " .. name .. ": the remap must be done")
                                                end
                                                at(math.huge)
                                                for look = 1, lastLooks + 1 do at(look) end
                                            end
                                            local function row9999(_, label) removeRow(label, 9999) end
                                            sweep("stray sound", { 355, 9999 }, { [300] = "Bell" }, { [300] = 355 }, { [300] = 355 }, row9999, "355=Bell")
                                            sweep("stray sound of 344", { 344, 9999 }, { [300] = "Bell" }, { [300] = 344 }, { [344] = 355, [300] = 355 }, row9999, "355=Bell")
                                            -- 344 was moved to 345, which made room for 355 without telling anybody
                                            sweep("moved stray sound", { 344, 9999 }, { [344] = "Bell" }, { [344] = 345 }, { [345] = 355 }, function(tint, label)
                                                assert(tint.spells[1] == 345 and tint._pendingSoundRemap, "precondition: " .. label)
                                                tint.spells, tint.sourceSpells = { 355, 9999 }, nil
                                                ns.CDMAuraRuntime = runtime({ [345] = 355 })
                                                row9999(tint, label)
                                            end, "355=Bell")
                                            -- Not even the sounds themselves may miss it, whoever asks for them
                                            local both355 = { [344] = 355, [345] = 355 }
                                            sweep("sounds asked for", { 344, 345 }, { [345] = "Bell", [300] = "Stray" }, {}, both355, function(tint, label)
                                                local sounds = E.NormalizeAuraSounds(tint)
                                                local storedID = tint.spells[2]
                                                assert(sounds == tint.auraSounds and sounds[storedID] and sounds[storedID].added == "Bell" and next(sounds, next(sounds)) == nil,
                                                    label .. ": " .. storedID .. " must have its sound at once")
                                            end, "355=Bell")
                                            -- Whoever refreshes the element can also be the one who drops the last sound
                                            local tint, resolve = newTint(344), E.ResolveTrackedSpellID
                                            tint.auraSounds = { [300] = { added = "Stray" } }
                                            E.ResolveTrackedSpellID = function(spellID)
                                                E.ResolveTrackedSpellID = resolve
                                                E.NormalizeElement(tint)
                                                E.NormalizeAuraSounds(tint)
                                                return resolve(spellID)
                                            end
                                            assert(E.NormalizeAuraSounds(tint) == nil and tint.auraSounds == nil, "Astra R37 #1: nothing must be left of the stray sound")
                                        end
                                        do -- The real catalog is read by the first one who asks for it, if there was nothing in it before
                                            for _, how in ipairs({ "row", "Browse" }) do
                                                for _, isRead in ipairs({ true, false }) do
                                                    useRealCatalog({})
                                                    local tint = newTint(344)
                                                    tint.displayType, tint.healthTint, tint.spells = "icon", nil, { 344, 345, 9999 }
                                                    for _, storedID in ipairs(tint.spells) do give(tint, storedID, ownSettings(storedID)) end
                                                    local views = {}
                                                    for i = 1, 2 do
                                                        openEditor(tint)
                                                        views[i] = { map = capturedMapView, commit = capturedManualCommit, toggle = capturedBrowseToggle }
                                                    end
                                                    local gen = ns.CDMSpellData.mapGen
                                                    local listed = { { 9202, 344, nil, { 355 } }, { 9203, 345, nil, { 355 } } }
                                                    if isRead then
                                                        useRealCatalog(listed)
                                                    else
                                                        for i, e in ipairs(listed) do realOrder[i], realInfos[e[1]] = e[1], { spellID = e[2], linkedSpellIDs = e[4] } end
                                                    end
                                                    local label = ("Astra R37 #1 real catalog, %s, %s"):format(how, isRead and "read before" or "read by the edit")
                                                    assert((ns.CDMSpellData.mapGen ~= gen) == isRead, "precondition: " .. label)
                                                    NP.BumpAppearanceGeneration() -- or the tints would not need the element, which is what refreshes it
                                                    for i, spellID in ipairs({ 9999, 344 }) do
                                                        if how == "row" then
                                                            views[i].map[spellID] = nil
                                                            views[i].commit()
                                                        else
                                                            views[i].toggle(spellID)
                                                        end
                                                        assert(ns.CDMSpellData.mapGen ~= gen, label .. ": the catalog must be read")
                                                    end
                                                    local got, want = describe(tint), expected({ [355] = 345 }, "icon")
                                                    assert(got == want, ("%s must leave {%s} (got {%s})"):format(label, want, got))
                                                end
                                            end
                                        end
                                        -- Whoever is told of an edit has to find the element refreshed already, and can refresh it again
                                        for _, how in ipairs({ "row", "Browse away", unpack(ALL_HOWS) }) do
                                            useRealCatalog(raw)
                                            local isRemoval = how == "row" or how == "Browse away"
                                            local label = "Astra R37 #1 told of " .. how
                                            local tint, notify, isOpen, isTold = newTint(344), NP.Driver.Refresh, false, false
                                            tint.displayType, tint.healthTint, tint.spells = "icon", nil, isRemoval and { 344, 777, 9999 } or { 344, 9999 }
                                            local function refreshWith(aliases)
                                                ns.CDMAuraRuntime = { ResolveAbilityAuraSpellID = function(id) return aliases[id] or id, aliases[id] ~= nil end }
                                                E.NormalizeElement(tint)
                                            end
                                            NP.Driver.Refresh = function()
                                                notify()
                                                if not isOpen then return end
                                                isTold = true
                                                assertStored(label, tint, isRemoval and { 355, 9999 } or { 355, 777, 9999 }, { [355] = 344 })
                                                refreshWith({ [344] = 355, [9999] = 366 })
                                                assertStored(label .. ", again", tint, isRemoval and { 355, 366 } or { 355, 777, 366 }, { [355] = 344, [366] = 9999 })
                                            end
                                            openEditor(tint)
                                            NP.Driver.Refresh = notify
                                            isOpen = true
                                            local getEntries = E.GetTrackedEntries
                                            E.GetTrackedEntries = function(...)
                                                E.GetTrackedEntries = getEntries
                                                refreshWith({ [344] = 355 })
                                                return getEntries(...)
                                            end
                                            if how == "row" then removeRow(label, 777) else addSpell(isRemoval and "Browse" or how, 777) end
                                            assert(isTold, label .. ": somebody must be told")
                                            ns.CDMAuraRuntime = savedRuntime
                                        end
                                        do -- An edit can be part of another one. It gets what it was given, and the refresh waits for the end of the outer one.
                                            useRealCatalog(raw)
                                            local tint, isInnerDone = newTint(344), false
                                            tint.displayType, tint.healthTint = "icon", nil
                                            E.EditElement(tint, function(...)
                                                assert(select("#", ...) == 3 and select(1, ...) == 1 and select(3, ...) == 3, "Astra R37 #1: the edit must get what it was given")
                                                ns.CDMAuraRuntime = { ResolveAbilityAuraSpellID = function(id) return id == 344 and 355 or id, id == 344 end }
                                                E.EditElement(tint, function(spellID)
                                                    assert(spellID == 344, "Astra R37 #1: the inner edit must get what it was given")
                                                    E.NormalizeElement(tint)
                                                    isInnerDone = true
                                                end, 344)
                                                assert(isInnerDone, "Astra R37 #1: the inner edit must be done")
                                                assertStored("Astra R37 #1 after the inner edit", tint, { 344 }, {})
                                                E.NormalizeElement(tint)
                                                assertStored("Astra R37 #1 before the end", tint, { 344 }, {})
                                            end, 1, nil, 3)
                                            assertStored("Astra R37 #1 at the end", tint, { 355 }, { [355] = 344 })
                                            ns.CDMAuraRuntime = savedRuntime
                                        end

                                        -- Opus R38 #1: Lua 5.1 does not pass on what xpcall gets for the function, unlike LuaJIT and the game
                                        do
                                            local passesOn, calls = xpcall, 0
                                            local function in51(label, fn)
                                                _G.xpcall = function(f, handler)
                                                    calls = calls + 1
                                                    return passesOn(f, handler)
                                                end
                                                local ok, err = pcall(fn)
                                                _G.xpcall = passesOn
                                                assert(ok, "Opus R38 #1 " .. label .. ": " .. tostring(err))
                                            end
                                            in51("arguments", function()
                                                E.EditElement(newTint(344), function(...)
                                                    local a, b, c, d = ...
                                                    assert(select("#", ...) == 4 and a == 344 and b == nil and c == false and d == nil, "the edit must get what it was given")
                                                end, 344, nil, false, nil)
                                            end)
                                            assert(calls > 0, "precondition: Opus R38 #1 xpcall")
                                            for _, how in ipairs(ALL_HOWS) do
                                                useRealCatalog(raw)
                                                local tint = newTint(344)
                                                openEditor(tint)
                                                in51(how, function() addSpell(how, 777) end)
                                                assertStored("Opus R38 #1 " .. how, tint, { 344, 777 }, {})
                                            end
                                        end

                                        -- Astra R38 #1: the real catalog can be read in the middle of something without anything being refreshed, if no tint
                                        -- needs the element. What is looked up from then on must not be mixed with what was looked up before.
                                        do
                                            local viewer = _G.C_CooldownViewer
                                            local trackedSet = viewer.GetCooldownViewerCategorySet
                                            -- Runs `act` on an icon while the catalog lists nothing before the look `at`, for each one of them
                                            local function sweep(name, entries, spells, setup, act, check)
                                                local at, quiet, isRead = 0, 0, nil
                                                repeat
                                                    at = at + 1
                                                    useRealCatalog({})
                                                    local tint, looks = newTint(spells[1]), 0
                                                    tint.displayType, tint.healthTint, tint.spells = "icon", nil, deepCopyLocal(spells)
                                                    setup(tint)
                                                    openEditor(tint)
                                                    local gen, rebuilt, refreshes = ns.CDMSpellData.mapGen, NP.DebuffTints.OnSpellMapsRebuilt, 0
                                                    viewer.GetCooldownViewerCategorySet = function(category)
                                                        if category == 2 then looks = looks + 1 end
                                                        if category == 2 and looks == at then
                                                            for i, e in ipairs(entries) do realOrder[i], realInfos[e[1]] = e[1], { spellID = e[2], linkedSpellIDs = e[4] } end
                                                        end
                                                        return trackedSet(category)
                                                    end
                                                    NP.DebuffTints.OnSpellMapsRebuilt = function()
                                                        local normalize = E.NormalizeElement
                                                        E.NormalizeElement = function(...)
                                                            refreshes = refreshes + 1
                                                            return normalize(...)
                                                        end
                                                        rebuilt()
                                                        E.NormalizeElement = normalize
                                                    end
                                                    local ok, result = pcall(act, tint)
                                                    viewer.GetCooldownViewerCategorySet, NP.DebuffTints.OnSpellMapsRebuilt = trackedSet, rebuilt
                                                    local label = ("Astra R38 #1 %s, listed at look %d"):format(name, at)
                                                    assert(ok, label .. ": " .. tostring(result))
                                                    isRead = ns.CDMSpellData.mapGen ~= gen
                                                    if isRead and refreshes == 0 then quiet = quiet + 1 end
                                                    if isRead then check(label, tint, result) end
                                                    assert(at < 200, "precondition: " .. label .. " must end")
                                                until not isRead
                                                assert(quiet > 1, "precondition: Astra R38 #1 " .. name .. " must be able to find it read without a refresh")
                                            end
                                            local toPair = { { 9202, 344, nil, { 355 } }, { 9203, 345, nil, { 355 } } }
                                            local function giveOwn(tint)
                                                for _, storedID in ipairs(tint.spells) do give(tint, storedID, ownSettings(storedID)) end
                                            end
                                            -- Either both of them stand for 355, or 355 is added because neither did by then
                                            local seen = {}
                                            sweep("355 toggled", toPair, { 344, 345 }, giveOwn, function() capturedBrowseToggle(355) end, function(label, tint)
                                                E.NormalizeElement(tint)
                                                local got = {}
                                                for i, entry in ipairs(E.GetTrackedEntries(tint)) do got[i] = entry.storedID .. "<-" .. entry.trackedFor end
                                                table.sort(got)
                                                got = table.concat(got, " ")
                                                assert(got == "" or got == "355<-344 355<-345 355<-355", label .. ": neither or both of them must leave (got {" .. got .. "})")
                                                seen[got] = true
                                            end)
                                            assert(seen[""], "precondition: Astra R38 #1 both must leave")
                                            -- However late, both are merged as if the catalog had been read before
                                            local function assertMerged(label, tint)
                                                E.NormalizeAuraSounds(tint)
                                                local got, want = describe(tint), expected({ [355] = 344 }, "icon")
                                                assert(got == want, ("%s must leave {%s} (got {%s})"):format(label, want, got))
                                            end
                                            sweep("refreshed", toPair, { 344, 345 }, giveOwn, function(tint) E.NormalizeElement(tint) end, assertMerged)
                                            sweep("refreshed, Only Mine of a stray", toPair, { 344 }, function(tint)
                                                tint.onlyMineSpells = { [344] = true, [345] = false, [346] = true }
                                            end, function(tint) E.NormalizeElement(tint) end, function(label, tint)
                                                assertStored(label, tint, { 355 }, { [355] = 344 })
                                                assert(tint.onlyMineSpells[355] == true and tint.onlyMineSpells[346] == true and tint.onlyMineSpells[345] == nil,
                                                    label .. ": Only Mine of 345 must be the one of 355")
                                            end)
                                            -- 344 is only known to the catalog, so that it has to move whichever look at the next spell reads that: the one at its
                                            -- origin, at itself, at the aliases that lead back to it, or at whether 700 stays next to its aura
                                            for _, case in ipairs({
                                                { "origin", { 344, 377 }, { [377] = 300 }, { { 9203, 300, nil, { 377 } } }, {}, { 355, 377 }, { [355] = 344, [377] = 300 } },
                                                { "itself", { 344, 9999 }, nil, {}, {}, { 355, 9999 }, { [355] = 344 } },
                                                { "cycle", { 344, 900 }, { [900] = 77 }, { { 9203, 901, nil, { 900 } } }, { [900] = 901 }, { 355, 900 }, { [355] = 344, [900] = 77 } },
                                                { "next to its aura", { 344, 700, 711 }, nil, { { 9203, 700, nil, { 711 } } }, { [700] = 711 }, { 355, 700, 711 }, { [355] = 344 } },
                                            }) do
                                                local entries, aliases = { { 9202, 344, nil, { 355 } }, unpack(case[4]) }, case[5]
                                                sweep("refreshed, " .. case[1], entries, case[2], function(tint)
                                                    tint.sourceSpells, tint.healthTint = deepCopyLocal(case[3]), { missing = {} }
                                                end, function(tint)
                                                    ns.CDMAuraRuntime = { ResolveAbilityAuraSpellID = function(id) return aliases[id] or id, aliases[id] ~= nil end }
                                                    E.NormalizeElement(tint)
                                                    ns.CDMAuraRuntime = savedRuntime
                                                end, function(label, tint) assertStored(label, tint, deepCopyLocal(case[6]), case[7]) end)
                                            end
                                            -- Whoever asks for the sounds gets those of both strays
                                            sweep("stray sounds", { { 9202, 300, nil, { 344 } }, { 9203, 301, nil, { 345 } } }, { 344, 345 }, function(tint)
                                                tint.auraSounds = { [300] = { added = "Bell" }, [301] = { added = "Horn" } }
                                            end, function(tint) return E.NormalizeAuraSounds(tint) end, function(label, tint, sounds)
                                                assert(sounds == tint.auraSounds and sounds[344] and sounds[344].added == "Bell" and sounds[345] and sounds[345].added == "Horn"
                                                    and tint._pendingSoundRemap == nil, label .. ": both sounds must be kept")
                                            end)
                                        end

                                        -- Astra R38 #2: an edit that fails before it stored anything must not forget where the sounds have to go
                                        for _, how in ipairs({ "row", "Browse away", unpack(ALL_HOWS) }) do
                                            for _, inner in ipairs({ false, true }) do -- whether another edit is around it
                                                useRealCatalog(raw)
                                                local tint, label = newTint(344), ("Astra R38 #2 %s, nested %s"):format(how, tostring(inner))
                                                tint.displayType, tint.healthTint, tint.spells = "icon", nil, { 344, 355, 9999 }
                                                tint.auraSounds = { [344] = { added = "Sound344" }, [355] = { added = "Sound355" } }
                                                openEditor(tint)
                                                local swapped = { [344] = 355, [355] = 344 }
                                                ns.CDMAuraRuntime = { ResolveAbilityAuraSpellID = function(id) return swapped[id] or id, swapped[id] ~= nil end }
                                                E.NormalizeElement(tint)
                                                ns.CDMAuraRuntime = savedRuntime
                                                assertStored("precondition: " .. label, tint, { 355, 344, 9999 }, { [344] = 355, [355] = 344 })
                                                local pending, settle, isFailed = tint._pendingSoundRemap, E.SettleTrackedSpells, false
                                                assert(pending and tint.auraSounds[344].added == "Sound344", "precondition: " .. label .. " must have the sounds pending")
                                                E.SettleTrackedSpells = function()
                                                    isFailed = true
                                                    error("Astra R38 #2 fails", 0)
                                                end
                                                local function edit()
                                                    if how == "row" then removeRow(label, 9999) elseif how == "Browse away" then capturedBrowseToggle(9999) else addSpell(how, 777) end
                                                end
                                                local ok, err = pcall(inner and function() E.EditElement(tint, edit) end or edit)
                                                E.SettleTrackedSpells = settle
                                                if how == "Browse away" then
                                                    assert(ok and not isFailed, "precondition: " .. label .. " does not move anything")
                                                else
                                                    assert(not ok and isFailed and err == "Astra R38 #2 fails", label .. ": the error must get through (got " .. tostring(err) .. ")")
                                                end
                                                if how == "row" then assert(tint._pendingSoundRemap == pending, label .. ": the sounds must still be pending") end
                                                local sounds = E.NormalizeAuraSounds(tint)
                                                assert(sounds[355].added == "Sound344" and sounds[344].added == "Sound355" and tint._pendingSoundRemap == nil,
                                                    ("%s: each sound must stay with its own spell (got 344 on %s, 355 on %s)"):format(label, tostring(sounds[355].added), tostring(sounds[344].added)))
                                            end
                                        end
                                        do -- One that works is done with the pending remap, as it stores the sounds where they belong
                                            useRealCatalog(raw)
                                            local tint = newTint(344)
                                            tint.displayType, tint.healthTint, tint.spells = "icon", nil, { 344, 355, 9999 }
                                            tint.auraSounds = { [344] = { added = "Sound344" }, [355] = { added = "Sound355" } }
                                            openEditor(tint)
                                            local swapped = { [344] = 355, [355] = 344 }
                                            ns.CDMAuraRuntime = { ResolveAbilityAuraSpellID = function(id) return swapped[id] or id, swapped[id] ~= nil end }
                                            E.NormalizeElement(tint)
                                            assert(tint._pendingSoundRemap, "precondition: Astra R38 #2 worked")
                                            capturedMapView[9999] = nil
                                            capturedManualCommit()
                                            ns.CDMAuraRuntime = savedRuntime
                                            assertStored("Astra R38 #2 worked", tint, { 344, 355 }, { [344] = 355, [355] = 344 })
                                            assert(tint._pendingSoundRemap == nil and tint.auraSounds[355].added == "Sound344" and tint.auraSounds[344].added == "Sound355",
                                                "Astra R38 #2: an edit that works must store the sounds itself")
                                        end

                                        -- Astra R38 #3: whatever an edit does before it is over, the ones around it still go on, and the refresh waits for all of them
                                        do
                                            local aliases = { [344] = 355 }
                                            local toAlias = { ResolveAbilityAuraSpellID = function(id) return aliases[id] or id, aliases[id] ~= nil end }
                                            -- Runs `inner` in as many edits as `depth` says. After each one of those that are not the outermost, nothing may be refreshed.
                                            local function nested(name, depth, spells, inner, want, isRow)
                                                useRealCatalog(raw)
                                                local tint = newTint(spells[1])
                                                tint.displayType, tint.healthTint, tint.spells = "icon", nil, deepCopyLocal(spells)
                                                openEditor(tint)
                                                local label = ("Astra R38 #3 %s in %d edits"):format(name, depth)
                                                local function assertWaits(when)
                                                    local before = table.concat(tint.spells, " ")
                                                    E.NormalizeElement(tint)
                                                    assert(table.concat(tint.spells, " ") == before and not tint.sourceSpells,
                                                        ("%s: the refresh must wait %s (got %s)"):format(label, when, table.concat(tint.spells, " ")))
                                                end
                                                local function edit(level)
                                                    if level > depth then
                                                        if not isRow then ns.CDMAuraRuntime = toAlias end
                                                        inner(tint, label)
                                                        ns.CDMAuraRuntime = toAlias
                                                    else
                                                        E.EditElement(tint, edit, level + 1)
                                                    end
                                                    if level > 1 then assertWaits("for edit " .. level - 1) end
                                                end
                                                edit(1)
                                                assertStored(label, tint, want, { [355] = 344 })
                                                ns.CDMAuraRuntime = savedRuntime
                                                -- It is over for good
                                                aliases[344], aliases[355] = nil, 366
                                                ns.CDMAuraRuntime = toAlias
                                                E.NormalizeElement(tint)
                                                assert(tint.spells[1] == 366, label .. ": the next refresh must not wait anymore")
                                                aliases[344], aliases[355], ns.CDMAuraRuntime = 355, nil, savedRuntime
                                            end
                                            for depth = 1, 3 do
                                                nested("nothing", depth, { 344 }, function(tint) E.NormalizeElement(tint) end, { 355 })
                                                nested("an edit", depth, { 344 }, function(tint) E.EditElement(tint, E.NormalizeElement, tint) end, { 355 })
                                                nested("an edit that is finished early", depth, { 344 }, function(tint)
                                                    E.EditElement(tint, function()
                                                        E.FinishEdit(tint)
                                                        E.NormalizeElement(tint)
                                                    end)
                                                end, { 355 })
                                                nested("an edit that starts another one once it is finished", depth, { 344 }, function(tint)
                                                    E.EditElement(tint, function()
                                                        E.FinishEdit(tint)
                                                        E.EditElement(tint, function() E.FinishEdit(tint) end)
                                                        E.EditElement(tint, noop)
                                                    end)
                                                end, { 355 })
                                                nested("edits that fail", depth, { 344 }, function(tint, label)
                                                    for _, isFinished in ipairs({ false, true }) do
                                                        local ok, err = pcall(E.EditElement, tint, function()
                                                            if isFinished then E.FinishEdit(tint) end
                                                            error("Astra R38 #3 fails", 0)
                                                        end)
                                                        assert(not ok and err == "Astra R38 #3 fails", label .. ": the error must get through")
                                                    end
                                                end, { 355 })
                                                nested("row", depth, { 344, 9999 }, function(_, label) removeRow(label, 9999) end, { 355 }, true)
                                                nested("Browse away", depth, { 344, 9999 }, function() capturedBrowseToggle(9999) end, { 355 }, true)
                                                for _, how in ipairs(ALL_HOWS) do
                                                    nested(how, depth, { 344, 9999 }, function() addSpell(how, 777) end, { 355, 777, 9999 }, true)
                                                end
                                            end
                                            -- Only the outermost one looks at the catalog ahead of the edit
                                            local tint, resolve, looks = newTint(344), E.ResolveTrackedSpellID, 0
                                            E.ResolveTrackedSpellID = function(...)
                                                looks = looks + 1
                                                return resolve(...)
                                            end
                                            E.EditElement(tint, function()
                                                assert(looks == 1, "Astra R38 #3: the edit must find the catalog read (got " .. looks .. ")")
                                                E.EditElement(tint, noop)
                                                assert(looks == 1, "Astra R38 #3: an inner edit must not look at it again (got " .. looks .. ")")
                                            end)
                                            E.ResolveTrackedSpellID = resolve
                                            -- Nobody has to be editing an element to finish that
                                            E.FinishEdit(tint)
                                            E.FinishEdit(tint)
                                            ns.CDMAuraRuntime = toAlias
                                            E.EditElement(tint, function()
                                                E.NormalizeElement(tint)
                                                assertStored("Astra R38 #3 after nothing was finished", tint, { 344 }, {})
                                            end)
                                            assertStored("Astra R38 #3 at the end", tint, { 355 }, { [355] = 344 })
                                            local normalize, refreshes = E.NormalizeElement, 0
                                            E.NormalizeElement = function(...)
                                                refreshes = refreshes + 1
                                                return normalize(...)
                                            end
                                            E.EditElement(tint, noop)
                                            E.NormalizeElement = normalize
                                            assert(refreshes == 0, "Astra R38 #3: an edit that nobody refreshed anything in must not do so either")
                                            ns.CDMAuraRuntime = savedRuntime
                                        end

                                        -- Astra R38 #4: a refresh that fails after a failed edit must not hide why the edit failed
                                        for depth = 1, 3 do
                                            useRealCatalog(raw)
                                            local tint, resolve, refreshes = newTint(344), E.ResolveTrackedSpellID, 0
                                            tint.displayType, tint.healthTint = "icon", nil
                                            local edited = "edit fails"
                                            local function edit(level)
                                                if level <= depth then return E.EditElement(tint, edit, level + 1) end
                                                E.NormalizeElement(tint)
                                                E.ResolveTrackedSpellID = function()
                                                    refreshes = refreshes + 1
                                                    error("refresh fails", 0)
                                                end
                                                if edited then error(edited, 0) end
                                            end
                                            local label = ("Astra R38 #4 in %d edits"):format(depth)
                                            local ok, err = pcall(edit, 1)
                                            E.ResolveTrackedSpellID = resolve
                                            assert(not ok and err == edited, label .. ": must tell why the edit failed (got " .. tostring(err) .. ")")
                                            assert(refreshes == 1, label .. ": the refresh must be tried once (got " .. refreshes .. ")")
                                            edited = { "any value" }
                                            ok, err = pcall(edit, 1)
                                            E.ResolveTrackedSpellID = resolve
                                            assert(not ok and err == edited, label .. ": must hand on the error as it is")
                                            -- An edit that works has nothing else to tell
                                            edited = nil
                                            ok, err = pcall(edit, 1)
                                            E.ResolveTrackedSpellID = resolve
                                            assert(not ok and err == "refresh fails", label .. ": must tell that the refresh failed (got " .. tostring(err) .. ")")
                                            ns.CDMAuraRuntime = { ResolveAbilityAuraSpellID = function(id) return id == 344 and 355 or id, id == 344 end }
                                            E.NormalizeElement(tint)
                                            assertStored(label .. ", refreshed later", tint, { 355 }, { [355] = 344 })
                                            ns.CDMAuraRuntime = savedRuntime
                                        end

                                        -- Astra R39: the real popup asks for every variant that it lists and adds. The catalog can be read at any of those looks.
                                        do
                                            local function popupFrame()
                                                return setmetatable({
                                                    shown = true,
                                                    SetScript = function(self, name, fn) self[name] = fn end,
                                                    SetText = function(self, text) self.text = text end,
                                                    GetText = function(self) return self.text end,
                                                    SetColorTexture = function(self, _, _, _, alpha) self.alpha = alpha end,
                                                    IsShown = function(self) return self.shown end,
                                                    Show = function(self) self.shown = true end,
                                                    Hide = function(self)
                                                        self.shown = false
                                                        self:OnHide()
                                                    end,
                                                    CreateFontString = popupFrame, CreateTexture = popupFrame,
                                                }, { __index = function(_, key) return key:find("^%u") and noop or nil end })
                                            end
                                            local popupRows, popupHeaders, searchBox, scrollControl = {}, {}, nil, nil
                                            local popupNS = {
                                                SafeCall = ns.SafeCall, L = edNS.L, AuraElements = E,
                                                Helpers = { FoldSearchUTF8 = string.lower, FoldUTF8 = string.lower },
                                                SkinBase = { ApplyPixelBackdrop = noop, CreateCloseButton = noop },
                                                UIKit = { CreateScrollBar = popupFrame, AttachSmoothScroll = function()
                                                    scrollControl = popupFrame()
                                                    return scrollControl
                                                end },
                                            }
                                            -- As in the game, where the options share what the core has and also see what is only added to it later
                                            setmetatable(popupNS, { __index = function(_, key) if key == "CDMSpellData" then return ns.CDMSpellData end end })
                                            local popupEnv = setmetatable({
                                                QUI = { GUI = {} }, UIParent = {},
                                                C_Spell = { GetSpellTexture = noop },
                                                C_Timer = { After = noop, NewTimer = function(_, fn) fn() return { Cancel = noop } end },
                                                CreateFrame = function(kind)
                                                    local frame = popupFrame()
                                                    if kind == "EditBox" then searchBox = frame elseif kind == "Button" then popupRows[#popupRows + 1] = frame else popupHeaders[#popupHeaders + 1] = frame end
                                                    return frame
                                                end,
                                            }, { __index = _G })
                                            for _, path in ipairs({ "modules/trackers/aura_spell_catalog.lua", "QUI_Options/aura_spell_list.lua" }) do
                                                setfenv(assert(loadfile(path)), popupEnv)("QUI_Options", popupNS)
                                            end
                                            popupNS.QUI_AuraSpellCatalog.BuildSections = function() return {} end
                                            local stub, popup = edNS.QUI_AuraSpellList, popupNS.QUI_AuraSpellList
                                            stub.ToggleBrowsePopup, stub.RefreshBrowsePopup = popup.ToggleBrowsePopup, popup.RefreshBrowsePopup

                                            -- What the popup shows for a spell or as the button that adds all
                                            local function popupRow(label, text)
                                                for _, row in ipairs(popupRows) do
                                                    if row.shown and row.text and row.text.text:find(text, 1, true) then return row end
                                                end
                                                error(label .. ": the popup must show " .. text, 0)
                                            end
                                            local function assertShown(label, spellID, isSelected)
                                                assert((popupRow(label, "(" .. spellID).bg.alpha > 0) == isSelected,
                                                    label .. ": " .. spellID .. " must be shown as " .. (isSelected and "selected" or "unselected"))
                                            end
                                            -- Opens Browse on `variants` of one name, in that order
                                            local function browse(label, tint, variants)
                                                stub.GetDefaultPresets = function()
                                                    return { { name = "Seen", key = "seen", spells = { { id = variants[1], name = "Twin" } } },
                                                        { name = "Preset", spells = { { id = variants[2], name = "Twin" } } } }
                                                end
                                                openEditor(tint)
                                                browseButton:OnClick()
                                                searchBox:SetText("Twin")
                                                searchBox:OnTextChanged(true)
                                                return popupRow(label, "+ Add all 2 variants")
                                            end
                                            local viewer = _G.C_CooldownViewer
                                            local trackedSet = viewer.GetCooldownViewerCategorySet
                                            -- Runs `act` while the catalog lists nothing before its look `at`. Returns whether it was read, and what `act` does.
                                            local function readAt(label, entries, at, act, ...)
                                                local gen, looks = ns.CDMSpellData.mapGen, 0
                                                viewer.GetCooldownViewerCategorySet = function(category)
                                                    if category == 2 then
                                                        looks = looks + 1
                                                        if looks == at then
                                                            for i, e in ipairs(entries) do realOrder[i], realInfos[e[1]] = e[1], { spellID = e[2], linkedSpellIDs = e[4] } end
                                                        end
                                                    end
                                                    return trackedSet(category)
                                                end
                                                local ok, result = pcall(act, ...)
                                                viewer.GetCooldownViewerCategorySet = trackedSet
                                                assert(ok, label .. ": " .. tostring(result))
                                                return ns.CDMSpellData.mapGen ~= gen, result
                                            end
                                            local function newElement(displayType, spells)
                                                local tint = newTint(spells[1])
                                                tint.displayType, tint.spells = displayType, deepCopyLocal(spells)
                                                tint.healthTint = displayType == "healthTint" and { missing = {} } or nil
                                                for _, storedID in ipairs(spells) do give(tint, storedID, ownSettings(storedID)) end
                                                return tint
                                            end

                                            -- Astra R39 #1: adding all variants must add those that are not tracked yet and leave the others alone
                                            local toPair = { { 9202, 344, nil, { 355 } }, { 9203, 345, nil, { 355 } } }
                                            local chain = { { 9202, 345, nil, { 344 } }, { 9203, 344, nil, { 355 } } }
                                            local function addAll(displayType, tracked, variants, entries)
                                                local spells, isTracked, at, isRead = deepCopyLocal(tracked), {}, 0, nil
                                                spells[#spells + 1] = 9999
                                                for _, spellID in ipairs(tracked) do isTracked[spellID] = true end
                                                -- With the pair, `in355` is stored as 355. A tint can keep the other one next to it, while an icon merges both and then
                                                -- has the settings of the first one. What was not tracked before has none.
                                                local function left(in355, alone)
                                                    local want, own = { [355] = in355, [9999] = 9999 }, {}
                                                    if alone then want[alone] = alone end
                                                    for storedID, spellID in pairs(want) do
                                                        local owner = displayType == "healthTint" and spellID or tracked[1]
                                                        if spellID ~= 9999 then own[storedID] = isTracked[owner] and ownSettings(owner) or {} end
                                                    end
                                                    return expected(want, displayType, own)
                                                end
                                                local fine = {}
                                                if entries == chain then -- 345 is stored as 344, which is stored as 355 itself
                                                    fine[expected({ [344] = 345, [355] = 344, [9999] = 9999 }, displayType,
                                                        { [344] = isTracked[345] and ownSettings(345) or {}, [355] = isTracked[344] and ownSettings(344) or {} })] = true
                                                elseif displayType == "healthTint" then
                                                    fine[left(344, 345)], fine[left(345, 344)] = true, true
                                                    if #tracked == 0 then fine[left(variants[1])] = true end
                                                else
                                                    fine[left(344)], fine[left(345)] = true, true
                                                end
                                                repeat
                                                    at = at + 1
                                                    local label = ("Astra R39 #1 %s, %s {%s}, all of {%s}, listed at look %d"):format(entries == chain and "chain" or "pair",
                                                        displayType, table.concat(tracked, " "), table.concat(variants, " "), at)
                                                    useRealCatalog({})
                                                    local tint = newElement(displayType, spells)
                                                    local list = E.GetTrackedEntries(tint)
                                                    local button = browse(label, tint, variants)
                                                    for _, spellID in ipairs(variants) do assertShown(label .. ", before", spellID, isTracked[spellID] == true) end
                                                    isRead = readAt(label, entries, at, button.OnClick, button)
                                                    for _, spellID in ipairs(variants) do assertShown(label, spellID, true) end
                                                    if not isRead then useRealCatalog(entries) end
                                                    E.NormalizeElement(tint)
                                                    E.NormalizeAuraSounds(tint)
                                                    local got, isKept = describe(tint), {}
                                                    assert(fine[got], label .. ": nothing may be lost (got {" .. got .. "})")
                                                    for _, entry in ipairs(list) do isKept[entry.trackedFor] = true end
                                                    for _, spellID in ipairs(spells) do assert(isKept[spellID], label .. ": " .. spellID .. " must still be tracked") end
                                                    -- All of them are there by now
                                                    button = popupRow(label, "+ Add all 2 variants")
                                                    button:OnClick()
                                                    assert(describe(tint) == got, label .. ": must not change anything again (got {" .. describe(tint) .. "})")
                                                    assert(at < 200, "precondition: " .. label .. " must end")
                                                until not isRead
                                                return at
                                            end
                                            for _, displayType in ipairs(both) do
                                                for _, tracked in ipairs({ { 345 }, { 344, 345 }, { 344 }, {} }) do
                                                    for _, variants in ipairs({ { 345, 344 }, { 344, 345 } }) do
                                                        local looks = addAll(displayType, tracked, variants, toPair)
                                                        if tracked[#tracked] == 345 then addAll(displayType, tracked, variants, chain) end
                                                        assert(#tracked == 2 or looks > 10, "precondition: Astra R39 #1 must look at the catalog more than 10 times (got " .. looks .. ")")
                                                    end
                                                end
                                            end
                                            do -- A single spell still goes both ways
                                                useRealCatalog({})
                                                local tint = newElement("icon", { 344, 9999 })
                                                browse("Astra R39 #1 single", tint, { 345, 344 })
                                                for _, spells in ipairs({ { 9999 }, { 344, 9999 } }) do
                                                    popupRow("Astra R39 #1 single", "(344"):OnClick()
                                                    assertStored("Astra R39 #1 single", tint, deepCopyLocal(spells), {})
                                                    assertShown("Astra R39 #1 single", 344, #spells == 2)
                                                end
                                            end
                                            do -- Either one is a single step to undo and shows up in the list, and only what is added has the editor rebuilt
                                                local log, createList, opened = {}, stub.CreateListFrame, nil
                                                local function logs(what) return function(_, spellID) log[#log + 1] = what .. (spellID or "") end end
                                                stub.ToggleBrowsePopup = function(_, opts) opened = opts end
                                                stub.CreateListFrame = function()
                                                    local list = newWidget()
                                                    list.Refresh = logs("list")
                                                    return list
                                                end
                                                origMapEd({ _spellMapEditors = {}, C = {}, AddDetailWidget = noop,
                                                    GUI = { CreateLabel = function() return newWidget() end, CreateButton = function() browseButton = newWidget() return browseButton end },
                                                    host = { _quiBeginFormEdit = function()
                                                        log[#log + 1] = "begin"
                                                        return logs("finish")
                                                    end } }, {}, "Spells", noop, { key = "steps",
                                                    onToggle = function(spellID) log[#log + 1] = "toggle" .. spellID end, onAdd = function(spellID) log[#log + 1] = "add" .. spellID end,
                                                    onRemove = function(spellID) log[#log + 1] = "remove" .. spellID end })
                                                browseButton:OnClick()
                                                opened.onAdd(344)
                                                opened.onToggle(345)
                                                opened.onRemove(346)
                                                stub.CreateListFrame, stub.ToggleBrowsePopup = createList, popup.ToggleBrowsePopup
                                                assert(table.concat(log, " ") == "begin add344 finish list begin toggle345 finish list begin remove346 finish list",
                                                    "Astra R39 #1: got " .. table.concat(log, " "))
                                                useRealCatalog({})
                                                openEditor(newElement("icon", { 344 }))
                                                local commit = capturedManualCommit
                                                capturedBrowseAdd(344)
                                                assert(capturedManualCommit == commit, "Astra R39 #1: what is tracked already must not rebuild the editor")
                                                capturedBrowseAdd(345)
                                                assert(capturedManualCommit ~= commit, "Astra R39 #1: the editor must be rebuilt for what is added")
                                            end
                                            do -- Lists without anything that only adds are toggled, except for what is in there already
                                                local list, opened = { [345] = true }, nil
                                                local presets = { { name = "Preset", spells = { { id = 345, name = "Twin" }, { id = 344, name = "Twin" } } } }
                                                local function clickAll(label, key, opts)
                                                    popup.ToggleBrowsePopup(key, opts)
                                                    searchBox:SetText("Twin")
                                                    searchBox:OnTextChanged(true)
                                                    popupRow(label, "+ Add all 2 variants"):OnClick()
                                                end
                                                stub.ToggleBrowsePopup = function(_, opts) opened = opts end
                                                origMapEd({ _spellMapEditors = {}, host = {}, C = {}, GUI = { CreateLabel = function() return newWidget() end,
                                                    CreateButton = function() browseButton = newWidget() return browseButton end },
                                                    AddDetailWidget = noop, onChange = noop }, list, "Blacklist", nil, { key = "blacklist", presets = presets })
                                                browseButton:OnClick()
                                                assert(opened.onAdd == nil and opened.onRemove == nil, "Astra R39 #1: a plain list has nothing that only adds or removes")
                                                clickAll("Astra R39 #1 plain list", "blacklist", opened)
                                                assert(list[344] and list[345], "Astra R39 #1: a plain list must keep 345 and get 344")
                                                local function record(...)
                                                    local calls, opts = {}, { presets = presets, multiAdd = true, isSelected = function(spellID) return spellID == 345 end }
                                                    for _, name in ipairs({ ... }) do
                                                        opts[name] = function(spellID) calls[#calls + 1] = name .. spellID end
                                                    end
                                                    clickAll("Astra R39 #1 callbacks", "callbacks " .. table.concat({ ... }, " "), opts)
                                                    return table.concat(calls, " ")
                                                end
                                                assert(record("onAdd", "onToggle") == "onAdd344 onAdd345", "Astra R39 #1: what only adds has to decide itself")
                                                assert(record("onAdd") == "onAdd344 onAdd345", "Astra R39 #1: adding must not need anything to toggle")
                                                assert(record("onToggle") == "onToggle344", "Astra R39 #1: what is selected must not be toggled")
                                                assert(record() == "", "Astra R39 #1: there may be nothing to tell")
                                                stub.ToggleBrowsePopup = popup.ToggleBrowsePopup
                                            end

                                            -- Astra R40: a click on a single spell does what its row was shown for. The catalog can be read at any look during the
                                            -- click, and what is selected by then must not turn adding the spell into removing another one, or the other way round.
                                            do
                                                -- Clicks 344 at every look that `begin` can have the catalog read at. `begin` returns what ends that, and that tells
                                                -- whether there was such a look. `fine` has what may be left, and whether 344 is shown as selected from then on.
                                                local function clickAtEveryLook(name, displayType, build, isSelected, begin, fine)
                                                    local at, isRead, results = 0, nil, {}
                                                    repeat
                                                        at = at + 1
                                                        local label = ("Astra R40 %s, %s, listed at look %d"):format(name, displayType, at)
                                                        local tint = build()
                                                        browse(label, tint, { 345, 344 })
                                                        assertShown(label .. ", before", 344, isSelected)
                                                        local tracked, isKept = {}, {}
                                                        for i, entry in ipairs(E.GetTrackedEntries(tint)) do tracked[i] = entry.trackedFor end
                                                        local row = popupRow(label, "(344")
                                                        isRead = begin(label, tint, at, row)
                                                        E.NormalizeElement(tint)
                                                        E.NormalizeAuraSounds(tint)
                                                        searchBox:OnTextChanged(true)
                                                        local got = describe(tint)
                                                        assert(fine[got] ~= nil, label .. ": must neither lose nor add anything else (got {" .. got .. "})")
                                                        assertShown(label, 344, fine[got])
                                                        for _, entry in ipairs(E.GetTrackedEntries(tint)) do isKept[entry.trackedFor] = true end
                                                        for _, spellID in ipairs(tracked) do
                                                            assert(isSelected or isKept[spellID], label .. ": " .. spellID .. " must still be tracked")
                                                        end
                                                        results[got] = true
                                                        assert(at < 200, "precondition: " .. label .. " must end")
                                                    until not isRead
                                                    return at, results
                                                end
                                                -- The catalog lists nothing until it is read
                                                local function fromNothing(entries)
                                                    return function(label, _, at, row)
                                                        local isRead = readAt(label, entries, at, row.OnClick, row)
                                                        if not isRead then useRealCatalog(entries) end
                                                        return isRead
                                                    end
                                                end
                                                -- The catalog lists something else until it is read
                                                local function fromAnother(entries)
                                                    return function(label, tint, at, row)
                                                        local finish = readLater(tint, {}, at, entries)
                                                        local ok, err = pcall(row.OnClick, row)
                                                        finish()
                                                        assert(ok, label .. ": " .. tostring(err))
                                                        return at <= lastLooks
                                                    end
                                                end
                                                for _, displayType in ipairs(both) do
                                                    local function from(entries, spells, origins)
                                                        return function()
                                                            ns.CDMAuraRuntime = savedRuntime
                                                            useRealCatalog(entries)
                                                            local tint = newElement(displayType, spells)
                                                            tint.sourceSpells = deepCopyLocal(origins)
                                                            return tint
                                                        end
                                                    end
                                                    local isTint = displayType == "healthTint"

                                                    -- Unselected: 345 and its settings stay, whether or not 344 already counts as tracked by the time that it is added
                                                    local added = {}
                                                    if isTint then
                                                        added[expected({ [355] = 344, [345] = 345, [9999] = 9999 }, displayType, { [355] = {} })] = true
                                                        added[expected({ [355] = 345, [344] = 344, [9999] = 9999 }, displayType, { [344] = {} })] = true
                                                    else
                                                        for _, origin in ipairs({ 344, 345 }) do
                                                            added[expected({ [355] = origin, [9999] = 9999 }, displayType, { [355] = ownSettings(345) })] = true
                                                        end
                                                    end
                                                    local looks = clickAtEveryLook("adds 344 next to 345", displayType, from({}, { 345, 9999 }), false, fromNothing(toPair), added)
                                                    assert(looks > 5, "precondition: Astra R40 must look at the catalog more than 5 times to add (got " .. looks .. ")")
                                                    clickAtEveryLook("adds 344 next to 345 of a chain", displayType, from({}, { 345, 9999 }), false, fromNothing(chain),
                                                        { [expected({ [344] = 345, [355] = 344, [9999] = 9999 }, displayType, { [355] = {} })] = true })

                                                    -- 345 is stored as 355 already, which stands for 344 as well with the new catalog, also in a tint
                                                    added = {}
                                                    if isTint then
                                                        added[expected({ [355] = 345, [344] = 344, [9999] = 9999 }, displayType, { [355] = ownSettings(355), [344] = {} }, true)] = true
                                                    end
                                                    added[expected({ [355] = 345, [9999] = 9999 }, displayType, { [355] = ownSettings(355) }, isTint)] = true
                                                    clickAtEveryLook("adds 344 next to 355 for 345", displayType, from({ { 9203, 345, nil, { 355 } } }, { 355, 9999 }, { [355] = 345 }), false,
                                                        fromAnother(toPair), added)

                                                    -- Selected: only what is tracked for 344 goes, and it does not come back. 345 stands for the same aura by then.
                                                    looks = clickAtEveryLook("removes 344 next to 345", displayType, from({}, { 344, 345, 9999 }), true, fromNothing(toPair),
                                                        { [expected({ [355] = 345, [9999] = 9999 }, displayType)] = true })
                                                    assert(looks > 5, "precondition: Astra R40 must look at the catalog more than 5 times to remove (got " .. looks .. ")")

                                                    -- Selected only because 355 stands for it, which it does not with the new catalog anymore: nothing to remove then,
                                                    -- and nothing to add either
                                                    local kept, gone = expected({ [355] = 355, [9999] = 9999 }, displayType), expected({ [9999] = 9999 }, displayType)
                                                    local results
                                                    looks, results = clickAtEveryLook("removes 344 that 355 stood for", displayType, from({ { 9202, 344, nil, { 355 } } }, { 355, 9999 }), true,
                                                        fromAnother({ { 9202, 344, nil, { 377 } } }), { [kept] = false, [gone] = false })
                                                    assert(looks > 3 and results[kept] and results[gone], "precondition: Astra R40 must find 344 both selected and unselected")
                                                    ns.CDMAuraRuntime = savedRuntime
                                                end
                                                -- Has every refresh that an editor opened by `open` asks for noted, along with what is stored by then
                                                local function noteRefreshes(tint, open, ...)
                                                    local refresh, noted = NP.Driver.Refresh, {}
                                                    NP.Driver.Refresh = function(...)
                                                        noted[#noted + 1] = table.concat(tint.spells, " ")
                                                        return refresh(...)
                                                    end
                                                    open(...)
                                                    NP.Driver.Refresh = refresh
                                                    wipe(noted)
                                                    return noted
                                                end
                                                do -- With nothing to remove, the editor does not touch the element
                                                    useRealCatalog({ { 9202, 344, nil, { 355 } } })
                                                    local tint = newElement("icon", { 355 })
                                                    tint.sourceSpells, tint.auraSounds = { [355] = 344 }, { [344] = { added = "Bell", removed = "None" } }
                                                    local noted = noteRefreshes(tint, openEditor, tint)
                                                    local commit = capturedManualCommit
                                                    assert(tint.auraSounds[344] and not tint.auraSounds[355], "precondition: Astra R40 must have a sound that is not moved yet")
                                                    capturedBrowseRemove(777)
                                                    assertStored("Astra R40 nothing to remove", tint, { 355 }, { [355] = 344 })
                                                    assert(#noted == 0 and capturedManualCommit == commit and tint.auraSounds[344] and not tint.auraSounds[355],
                                                        "Astra R40: nothing to remove must change nothing and tell nobody")
                                                    capturedBrowseRemove(344)
                                                    assertStored("Astra R40 removed", tint, {}, {})
                                                    assert(capturedManualCommit ~= commit and tint.auraSounds == nil, "Astra R40: the editor must be rebuilt for what is removed, along with its sound")
                                                    capturedBrowseRemove(344)
                                                    assertStored("Astra R40 removed twice", tint, {}, {})
                                                    assert(#noted == 1, "Astra R40: only what is removed must be told (got " .. #noted .. ")")
                                                end
                                                do -- A refresh that comes up in the middle of removing a spell waits until that is done, but not until others are told
                                                    useRealCatalog({})
                                                    local tint = newElement("icon", { 344, 345 })
                                                    local noted = noteRefreshes(tint, browse, "Astra R40 refresh", tint, { 345, 344 })
                                                    local remove, during = E.RemoveTrackedSpell, nil
                                                    E.RemoveTrackedSpell = function(...)
                                                        useRealCatalog(toPair)
                                                        E.NormalizeElement(tint)
                                                        during = table.concat(tint.spells, " ")
                                                        return remove(...)
                                                    end
                                                    local row = popupRow("Astra R40 refresh", "(344")
                                                    local ok, err = pcall(row.OnClick, row)
                                                    E.RemoveTrackedSpell = remove
                                                    assert(ok, err)
                                                    assert(during == "344 345", "Astra R40: a refresh must wait for the removal (got " .. tostring(during) .. ")")
                                                    assert(table.concat(noted, ", ") == "355", "Astra R40: the refresh must be done when the removal is told (got " .. table.concat(noted, ", ") .. ")")
                                                    assertStored("Astra R40 refreshed", tint, { 355 }, { [355] = 345 })
                                                end
                                                do -- Which callback a row uses, and that an opened list is only told of a click that did something
                                                    local presets = { { name = "Preset", spells = { { id = 344, name = "Other" }, { id = 345, name = "Twin" }, { id = 346, name = "Twin" } } } }
                                                    local function record(...)
                                                        local calls = {}
                                                        local opts = { presets = presets, multiAdd = true, onClose = function() calls[#calls + 1] = "closed" end }
                                                        for _, name in ipairs({ ... }) do
                                                            opts[name] = function(spellID)
                                                                calls[#calls + 1] = name .. spellID
                                                                -- What is selected by now must not matter, not even if the rows are listed again already
                                                                opts.isSelected = function(id) return id ~= 346 end
                                                                popup.RefreshBrowsePopup("single", opts)
                                                            end
                                                        end
                                                        for _, spellID in ipairs({ 345, 346 }) do
                                                            opts.isSelected = function(id) return id == 346 end
                                                            popup.ToggleBrowsePopup("single", opts)
                                                            popupRow("Astra R40 callbacks", "(" .. spellID):OnClick()
                                                            popup.ToggleBrowsePopup("single", opts)
                                                        end
                                                        return table.concat(calls, " ")
                                                    end
                                                    for _, case in ipairs({
                                                        { "onAdd345 closed onRemove346 closed", "onAdd", "onRemove", "onToggle" },
                                                        { "onAdd345 closed onRemove346 closed", "onAdd", "onRemove" },
                                                        { "onAdd345 closed onToggle346 closed", "onAdd", "onToggle" },
                                                        { "onToggle345 closed onRemove346 closed", "onRemove", "onToggle" },
                                                        { "onToggle345 closed onToggle346 closed", "onToggle" },
                                                        { "onAdd345 closed", "onAdd" },
                                                        { "onRemove346 closed", "onRemove" },
                                                        { "" },
                                                    }) do
                                                        local got = record(unpack(case, 2))
                                                        assert(got == case[1], ("Astra R40 (%s): must call %s (got %s)"):format(table.concat(case, " ", 2), case[1], got))
                                                    end
                                                    -- The row shows at once what the click did, also if nothing else has the rows listed again
                                                    local isAdded = false
                                                    popup.ToggleBrowsePopup("shown", { presets = presets, isSelected = function(spellID) return isAdded and spellID == 344 end,
                                                        onAdd = function() isAdded = true end, onRemove = function() isAdded = false end })
                                                    for _, want in ipairs({ true, false, true }) do
                                                        popupRow("Astra R40 shown", "(344"):OnClick()
                                                        assertShown("Astra R40 shown", 344, want)
                                                    end
                                                    -- The third row is a selected spell first and then the button that adds all
                                                    popup.ToggleBrowsePopup("reused", { presets = presets, multiAdd = true, onToggle = noop, isSelected = function(spellID) return spellID == 346 end })
                                                    local row = popupRow("Astra R40 reused", "(346")
                                                    assert(row._wasSelected == true and popupRow("Astra R40 reused", "(345")._wasSelected == false, "Astra R40: a row must know what it was shown as")
                                                    searchBox:SetText("Twin")
                                                    searchBox:OnTextChanged(true)
                                                    assert(popupRow("Astra R40 reused", "+ Add all 2 variants") == row and row._wasSelected == nil,
                                                        "Astra R40: a row that is used for something else must not keep what it was shown as")
                                                    popup.ToggleBrowsePopup("reused")
                                                end
                                            end

                                            -- Astra R39 #2: a spell must be selected by either the old catalog or the new one, but not by a mix of both
                                            local reversed = { { 9202, 344, nil, { 345 } }, { 9203, 345, nil, { 355 } } }
                                            for _, displayType in ipairs(both) do
                                                for name, entries in pairs({ pair = toPair, chain = chain, reversed = reversed }) do
                                                    for _, spells in ipairs({ { 345 }, { 344 }, { 355 }, { 344, 345 }, { 345, 355 } }) do
                                                        for _, spellID in ipairs({ 344, 345, 355 }) do
                                                            local at, isRead = 0, nil
                                                            repeat
                                                                at = at + 1
                                                                local label = ("Astra R39 #2 %s, %s {%s}, %d at look %d"):format(name, displayType, table.concat(spells, " "), spellID, at)
                                                                useRealCatalog({})
                                                                openEditor(newElement(displayType, spells))
                                                                local want, got = capturedBrowseIsSelected(spellID), nil
                                                                isRead, got = readAt(label, entries, at, capturedBrowseIsSelected, spellID)
                                                                if isRead then want = capturedBrowseIsSelected(spellID) end
                                                                assert(got == want, label .. ": must be " .. tostring(want))
                                                                assert(at < 200, "precondition: " .. label .. " must end")
                                                            until not isRead
                                                            assert(at > 2 or spellID == spells[1], "precondition: Astra R39 #2 must look at the catalog twice")
                                                        end
                                                    end
                                                end
                                                -- 345 is stored as 344 with the new one, but only stands for 344 itself with neither of them
                                                local at, isRead = 0, nil
                                                repeat
                                                    at = at + 1
                                                    local label = ("Astra R39 #2 %s shown at look %d"):format(displayType, at)
                                                    useRealCatalog({})
                                                    browse(label, newElement(displayType, { 345 }), { 345, 344 })
                                                    assertShown(label .. ", before", 344, false)
                                                    isRead = readAt(label, chain, at, searchBox.OnTextChanged, searchBox, true)
                                                    assertShown(label, 344, false)
                                                    assertShown(label, 345, true)
                                                    assert(at < 200, "precondition: " .. label .. " must end")
                                                until not isRead
                                                assert(at > 3, "precondition: Astra R39 #2 must look at the catalog for both rows")
                                            end

                                            -- Astra R41: all rows go by one catalog, and so does adding all variants, even if it is read in between two of them
                                            do
                                                local orders = { { 345, 344 }, { 344, 345 } }
                                                -- Runs `check` at every look that the catalog can be read at, and once more without that
                                                local function atEveryLook(name, displayType, variants, check)
                                                    local at, isRead = 0, nil
                                                    repeat
                                                        at = at + 1
                                                        local label = ("Astra R41 %s, %s, %d first, listed at look %d"):format(name, displayType, variants[1], at)
                                                        isRead = check(label, at)
                                                        assert(at < 200, "precondition: " .. label .. " must end")
                                                    until not isRead
                                                    return at
                                                end

                                                -- Astra R41 #1: 300 is stored as 345, which is selected for that reason alone. With the new catalog it is not anymore,
                                                -- so adding all has to add 345 then, although it was there when it was its turn. If the click does not find out about the
                                                -- new catalog, it is up to the next one.
                                                local shifted = { { 9201, 300, nil, { 355 } }, { 9202, 345, nil, { 366 } }, { 9203, 344, nil, { 377 } } }
                                                for _, displayType in ipairs(both) do
                                                    for _, variants in ipairs(orders) do
                                                        local kept = ownSettings(345)
                                                        local added = expected({ [355] = 300, [366] = 345, [377] = 344, [9999] = 9999 }, displayType, { [355] = kept, [366] = {}, [377] = {} })
                                                        local moved = expected({ [366] = 300, [377] = 344, [9999] = 9999 }, displayType, { [366] = kept, [377] = {} })
                                                        local looks = atEveryLook("adds all", displayType, variants, function(label, at)
                                                            useRealCatalog({ { 9201, 300, nil, { 345 } } })
                                                            local tint = newElement(displayType, { 345, 9999 })
                                                            tint.sourceSpells = { [345] = 300 }
                                                            useRealCatalog({})
                                                            local button = browse(label, tint, variants)
                                                            assertShown(label .. ", before", 345, true)
                                                            assertShown(label .. ", before", 344, false)
                                                            local isRead = readAt(label, shifted, at, button.OnClick, button)
                                                            for _, spellID in ipairs(variants) do assertShown(label, spellID, true) end
                                                            if not isRead then useRealCatalog(shifted) end
                                                            E.NormalizeElement(tint)
                                                            E.NormalizeAuraSounds(tint)
                                                            local got = describe(tint)
                                                            local want = isRead and added or moved
                                                            assert(got == want, label .. ": must be {" .. want .. "} (got {" .. got .. "})")
                                                            button = popupRow(label, "+ Add all 2 variants")
                                                            button:OnClick()
                                                            assert(describe(tint) == added, label .. ", clicked again: must be {" .. added .. "} (got {" .. describe(tint) .. "})")
                                                            return isRead
                                                        end)
                                                        assert(looks > 10, "precondition: Astra R41 #1 must look at the catalog more than 10 times (got " .. looks .. ")")
                                                    end
                                                end

                                                -- Astra R41 #2: neither variant is selected with the old catalog, and both are with the new one
                                                local moved = { { 9202, 344, nil, { 355 } }, { 9203, 345, nil, { 366 } } }
                                                for _, displayType in ipairs(both) do
                                                    for _, variants in ipairs(orders) do
                                                        local function shows(label, isListed)
                                                            for _, spellID in ipairs(variants) do
                                                                assertShown(label, spellID, isListed)
                                                                assert(popupRow(label, "(" .. spellID)._wasSelected == isListed, label .. ": a click on " .. spellID .. " must do what it is shown for")
                                                            end
                                                        end
                                                        local looks = atEveryLook("shows", displayType, variants, function(label, at)
                                                            useRealCatalog({})
                                                            local tint = newElement(displayType, { 355, 366 })
                                                            browse(label, tint, variants)
                                                            shows(label .. ", before", false)
                                                            local isRead = readAt(label, moved, at, searchBox.OnTextChanged, searchBox, true)
                                                            shows(label, isRead)
                                                            if isRead then
                                                                popupRow(label, "(345"):OnClick()
                                                                assertStored(label .. ", clicked", tint, { 355 }, {})
                                                            end
                                                            return isRead
                                                        end)
                                                        assert(looks > 4, "precondition: Astra R41 #2 must look at the catalog for both rows (got " .. looks .. ")")
                                                    end
                                                end

                                                local spellData, resolve = ns.CDMSpellData, E.ResolveTrackedSpellID
                                                do -- What is found also goes by one catalog, and nothing is left of rows that were only found with the old one
                                                    local aliases = { { [344] = 355, [345] = 355 }, { [346] = 355 } }
                                                    local presets = { { name = "First", spells = { { id = 344, name = "One" }, { id = 345, name = "Two" } } }, { name = "Second", spells = { { id = 346, name = "Three" } } } }
                                                    popup.ToggleBrowsePopup("found", { presets = presets, resolveAuraSpellIDs = true })
                                                    local function found()
                                                        local texts = {}
                                                        for _, rows in ipairs({ popupHeaders, popupRows }) do
                                                            for _, row in ipairs(rows) do
                                                                if row.shown and row.text then texts[#texts + 1] = row.text.text:match("%((.-)%)") or row.text.text end
                                                            end
                                                        end
                                                        return table.concat(texts, ", ")
                                                    end
                                                    local refresh = scrollControl.Refresh
                                                    local looks = atEveryLook("finds", "icon", { 344 }, function(label, at)
                                                        local asked, refreshed = 0, 0
                                                        ns.CDMSpellData = { mapGen = 1 }
                                                        E.ResolveTrackedSpellID = function(spellID)
                                                            asked = asked + 1
                                                            if asked == at then ns.CDMSpellData.mapGen = 2 end
                                                            return aliases[ns.CDMSpellData.mapGen][spellID] or spellID
                                                        end
                                                        scrollControl.Refresh = function() refreshed = refreshed + 1 end
                                                        searchBox:SetText("355")
                                                        local ok, err = pcall(searchBox.OnTextChanged, searchBox, true)
                                                        local isRead = ns.CDMSpellData.mapGen == 2
                                                        ns.CDMSpellData, E.ResolveTrackedSpellID, scrollControl.Refresh = spellData, resolve, refresh
                                                        assert(ok, err)
                                                        local want = isRead and "Second, 346 -> Aura 355" or "First, 344 -> Aura 355, 345 -> Aura 355"
                                                        assert(found() == want, label .. ": must show " .. want .. " (got " .. found() .. ")")
                                                        assert(asked == (isRead and 6 or 3), label .. ": must only look once more if the catalog was read (got " .. asked .. ")")
                                                        assert(refreshed == 1, label .. ": must only scroll for the rows that stay (got " .. refreshed .. ")")
                                                        return isRead
                                                    end)
                                                    assert(looks == 4, "precondition: Astra R41 must look for each spell (got " .. looks .. ")")
                                                    popup.ToggleBrowsePopup("found")
                                                end
                                                do -- How often anything is asked and added. Nothing is done again unless it has to be, and never more than once.
                                                    local presets = { { name = "Preset", spells = { { id = 345, name = "Twin" }, { id = 344, name = "Twin" } } } }
                                                    local function record(catalog, change, ...)
                                                        local calls, isClicked = {}, false
                                                        local function call(name, answer)
                                                            return function(spellID)
                                                                calls[#calls + 1] = name .. spellID
                                                                if isClicked then change(name, spellID) end
                                                                return answer
                                                            end
                                                        end
                                                        local opts = { presets = presets, multiAdd = true, isSelected = call("?", false) }
                                                        for _, name in ipairs({ ... }) do opts[name] = call(name) end
                                                        ns.CDMSpellData = catalog
                                                        popup.ToggleBrowsePopup("often", opts)
                                                        searchBox:SetText("Twin")
                                                        searchBox:OnTextChanged(true)
                                                        wipe(calls)
                                                        isClicked = true
                                                        local button = popupRow("Astra R41 often", "+ Add all 2 variants")
                                                        local ok, err = pcall(button.OnClick, button)
                                                        popup.ToggleBrowsePopup("often")
                                                        ns.CDMSpellData = spellData
                                                        assert(ok, err)
                                                        return table.concat(calls, " ")
                                                    end
                                                    local function bump() ns.CDMSpellData.mapGen = ns.CDMSpellData.mapGen + 1 end
                                                    local function on(wanted, change)
                                                        return function(name, spellID) if name .. spellID == wanted then change() end end
                                                    end
                                                    local function once(wanted, change)
                                                        local isDone = false
                                                        return on(wanted, function()
                                                            if not isDone then change() end
                                                            isDone = true
                                                        end)
                                                    end
                                                    local function attach() ns.CDMSpellData = { mapGen = 0 } end
                                                    local add, ask = "onAdd344 onAdd345", "?344 ?345"
                                                    for name, case in pairs({
                                                        ["warm"] = { add .. " " .. ask, { mapGen = 7 }, noop, "onAdd", "onToggle" },
                                                        ["no catalog"] = { add .. " " .. ask, nil, noop, "onAdd" },
                                                        ["read while adding the first"] = { table.concat({ add, ask, add, ask }, " "), { mapGen = 7 }, once("onAdd344", bump), "onAdd" },
                                                        ["read while adding the last"] = { table.concat({ add, ask, add, ask }, " "), { mapGen = 7 }, once("onAdd345", bump), "onAdd" },
                                                        ["read while showing"] = { table.concat({ add, ask, ask, add, ask }, " "), { mapGen = 7 }, once("?345", bump), "onAdd" },
                                                        ["attached while adding"] = { table.concat({ add, ask, add, ask }, " "), nil, once("onAdd345", attach), "onAdd" },
                                                        ["attached while showing"] = { table.concat({ add, ask, ask, add, ask }, " "), nil, once("?344", attach), "onAdd" },
                                                        ["always read"] = { table.concat({ add, ask, ask, add, ask, ask }, " "), { mapGen = 7 }, function() bump() end, "onAdd" },
                                                        -- Toggling a spell twice would remove it again
                                                        ["toggled"] = { "?344 onToggle344 ?345 onToggle345 ?344 ?345", { mapGen = 7 }, once("onToggle344", bump), "onToggle" },
                                                    }) do
                                                        local got = record(case[2], case[3], unpack(case, 4, 5))
                                                        assert(got == case[1], ("Astra R41 %s: must be %s (got %s)"):format(name, case[1], got))
                                                    end
                                                end
                                                -- Opus R40 #3: whatever a row is highlighted for also counts as selected for a click
                                                for _, case in ipairs({ { "yes", true }, { 1, true }, { true, true }, { false, false }, { nil, false } }) do
                                                    local removed = false
                                                    popup.ToggleBrowsePopup("truthy", { presets = { { name = "Preset", spells = { { id = 344, name = "One" } } } },
                                                        isSelected = function() return case[1] end, onAdd = noop, onRemove = function() removed = true end })
                                                    local label = "Opus R40 #3 " .. tostring(case[1])
                                                    assertShown(label, 344, case[2])
                                                    assert(popupRow(label, "(344")._wasSelected == case[2], label .. ": the row must know that it is shown like that")
                                                    popupRow(label, "(344"):OnClick()
                                                    assert(removed == case[2], label .. ": must only remove what is shown as selected")
                                                    popup.ToggleBrowsePopup("truthy")
                                                end
                                            end
                                            stub.ToggleBrowsePopup, stub.RefreshBrowsePopup, stub.GetDefaultPresets = nil, nil, nil
                                        end

                                        -- Astra R37 #2: nothing may be left of a merge once everybody left it
                                        do
                                            local function leave(aliases, spells, stored, origins, want)
                                                useRealCatalog(raw)
                                                local tint = newTint(spells[1])
                                                tint.displayType, tint.healthTint, tint.spells = "icon", nil, spells
                                                local entries = E.GetTrackedEntries(tint)
                                                ns.CDMAuraRuntime = { ResolveAbilityAuraSpellID = function(id) return aliases[id] or id, aliases[id] ~= nil end }
                                                E.NormalizeElement(tint)
                                                ns.CDMAuraRuntime = savedRuntime
                                                assert(entries.merged[355], "precondition: Astra R37 #2 merged")
                                                tint.spells, tint.sourceSpells = stored, origins
                                                E.GetTrackedEntries(tint)
                                                local got, merged = {}, {}
                                                for i, entry in ipairs(entries) do got[i] = entry.storedID .. "<-" .. entry.trackedFor .. (entry.own and " own" or "") end
                                                for storedID in pairs(entries.merged) do merged[#merged + 1] = storedID end
                                                table.sort(got)
                                                table.sort(merged)
                                                got = table.concat(got, ", ") .. " / " .. table.concat(merged, ", ")
                                                assert(got == want, ("Astra R37 #2: must be {%s} (got {%s})"):format(want, got))
                                            end
                                            leave({ [344] = 355, [345] = 355 }, { 344, 345 }, { 388, 399 }, { [388] = 344, [399] = 345 }, "388<-344, 399<-345 / ")
                                            leave({ [344] = 355, [345] = 355 }, { 344, 345 }, { 777 }, nil, "777<-777 / ")
                                            leave({ [344] = 355, [345] = 355, [100] = 366, [300] = 366 }, { 344, 345, 100, 300 }, { 366, 388, 399 },
                                                { [366] = 100, [388] = 344, [399] = 345 }, "366<-100 own, 366<-300 own, 388<-344, 399<-345 / 366")
                                        end

                                        -- Opus R37 #1: 345 leaves 355 for 399, which 300 was stored as. It took its place then, and was not merged with it.
                                        do
                                            useRealCatalog(raw)
                                            local tint = newTint(344)
                                            tint.displayType, tint.healthTint, tint.spells, tint.sourceSpells = "icon", nil, { 344, 345, 399 }, { [399] = 300 }
                                            local entries = E.GetTrackedEntries(tint)
                                            useRealCatalog({ { 9202, 344, nil, { 355 } }, { 9203, 345, nil, { 355 } } })
                                            E.NormalizeElement(tint)
                                            local function listed()
                                                local out = {}
                                                for i, entry in ipairs(entries) do out[i] = entry.storedID .. "<-" .. entry.trackedFor .. (entry.own and " own" or "") end
                                                table.sort(out)
                                                return table.concat(out, ", ")
                                            end
                                            assert(listed() == "355<-344 own, 355<-345 own, 399<-300", "precondition: Opus R37 #1 (got " .. listed() .. ")")
                                            tint.sourceSpells[399] = 345
                                            E.GetTrackedEntries(tint)
                                            assert(listed() == "355<-344, 399<-345", "Opus R37 #1: 399 must be for 345 alone (got " .. listed() .. ")")
                                            assert(E.RemoveTrackedSpell(tint, 399, 345) == false, "Opus R37 #1: nobody else may keep 399")
                                            assert(listed() == "355<-344" and tint.sourceSpells[399] == 345, "Opus R37 #1: 300 must not come back (got " .. listed() .. ")")
                                        end
                                        for _, displayType in ipairs(both) do
                                            local function replaced(name, steps, want)
                                                play("Opus R37 #1 " .. name, displayType, { 344, 345, 399, 9999 }, { [399] = 300 }, { open, { "alias", { [344] = 355, [345] = 355 } }, open,
                                                    { "store", { 355, 399, 9999 }, { [355] = 344, [399] = 345 } }, { "set", 355, ownSettings(344) }, { "set", 399, ownSettings(345) },
                                                    { "silent", { [344] = 355, [345] = 399 } }, unpack(steps) }, want)
                                            end
                                            replaced("345 removed in Browse", { { 1, "toggle", 345 } }, { [355] = 344, [9999] = 9999 })
                                            replaced("stale 345 removed", { { 1, "row", 345 } }, { [355] = 344, [9999] = 9999 })
                                            replaced("merged row removed", { { 2, "row", 355 } }, { [9999] = 9999 })
                                            replaced("replaced row removed", { { 1, "row", 399 }, { 2, "row", 9999 } }, { [355] = 344, [399] = 345 })
                                        end
                                    end

                                    -- Astra R33 #2: 345 stays raw next to entries for both of its auras. That is settled, so it must not allocate.
                                    do
                                        local other345 = { 9203, 345, nil, { 788, 799 } }
                                        local plainNS, savedGlobal = setmetatable({ AuraElements = {} }, { __index = ns }), QUI.AuraElements
                                        assert(loadfile("core/aura_elements.lua"))("QUI", plainNS) -- without instrumentation, which allocates
                                        QUI.AuraElements = savedGlobal
                                        local plain = plainNS.AuraElements
                                        -- `isListed` is whether an editor has it open
                                        local function bytesPerCall(element, isListed)
                                            local entries = isListed and plain.GetTrackedEntries(element)
                                            local best = math.huge
                                            for _ = 1, 5 do -- compiling a trace allocates too, but not in every round
                                                if best == 0 then break end
                                                collectgarbage("collect")
                                                collectgarbage("stop")
                                                plain.NormalizeElement(element) -- Lua 5.1 shrinks the stack when it collects, and has to grow it again
                                                local start = collectgarbage("count")
                                                for _ = 1, 1000 do plain.NormalizeElement(element) end
                                                best = math.min(best, (collectgarbage("count") - start) * 1024 / 1000)
                                                collectgarbage("restart")
                                            end
                                            assert(not isListed or #entries > 0, "precondition: the editor must hold the entries")
                                            return best
                                        end
                                        local function assertNoGarbage(label, element)
                                            for _, isListed in ipairs({ false, true }) do
                                                local jitWasOn = jit and jit.status and jit.status()
                                                if jitWasOn then jit.off() end
                                                local interpreted = bytesPerCall(element, isListed)
                                                if jitWasOn then jit.on() end
                                                local compiled = bytesPerCall(element, isListed)
                                                assert(interpreted == 0 and compiled == 0, ("%s, listed %s: must not allocate (got %.1f B/call, compiled %.1f)")
                                                    :format(label, tostring(isListed), interpreted, compiled))
                                            end
                                        end
                                        -- What both builds make of `spells`
                                        local function normalizes(label, displayType, spells, origins, want, wantOrigins)
                                            for name, build in pairs({ plain = plain, instrumented = E }) do
                                                local tint = newTint(spells[1])
                                                tint.displayType, tint.spells, tint.sourceSpells = displayType, deepCopyLocal(spells), deepCopyLocal(origins)
                                                for round = 1, 2 do
                                                    build.NormalizeElement(tint)
                                                    assertStored(("%s%s, %s, round %d)"):format(label, displayType, name, round), tint,
                                                        deepCopyLocal(want), wantOrigins)
                                                end
                                            end
                                        end
                                        for _, displayType in ipairs({ "healthTint", "icon" }) do
                                            eachOrder("Astra R33 #2", { cd9202, other345 }, function(tag)
                                                for _, origins in ipairs({ {}, { [355] = 344 } }) do
                                                    local label = ("%s%s, 355 <- %s)"):format(tag, displayType, tostring(origins[355]))
                                                    local tint = newTint(355)
                                                    tint.displayType, tint.spells, tint.sourceSpells = displayType, { 355, 788 }, deepCopyLocal(origins)
                                                    openEditor(tint)
                                                    -- Browse takes the aura of a raw one for a match, so that it has to be listed as it is
                                                    if displayType == "icon" then table.insert(tint.spells, 1, 345) else addSpell("Browse", 345) end
                                                    assertStored(label, tint, { 345, 355, 788 }, origins)
                                                    assertNoGarbage(label, tint)
                                                    assertStored(label .. " settled", tint, { 345, 355, 788 }, origins)
                                                end
                                                -- It takes either aura as soon as that is free, or joins the entry that is its own
                                                normalizes(tag, displayType, { 345, 355 }, nil, { 788, 355 }, { [788] = 345 })
                                                normalizes(tag, displayType, { 345, 788 }, nil, { 355, 788 }, { [355] = 345 })
                                                normalizes(tag, displayType, { 345, 355, 788 }, { [355] = 345 }, { 355, 355, 788 }, { [355] = 345 })
                                                normalizes(tag, displayType, { 345, 355, 788 }, { [788] = 345 }, { 788, 355, 788 }, { [788] = 345 })
                                            end)
                                            -- 788 moves on, which leaves its slot to 345
                                            eachOrder("Astra R33 #2 moving", { cd9202, other345, { 9204, 788, nil, { 399 } } }, function(tag)
                                                normalizes(tag, displayType, { 345, 355, 788 }, nil, { 788, 355, 399 }, { [788] = 345, [399] = 788 })
                                            end)
                                            -- Two that are each other's aura swap instead of holding each other back
                                            useRealCatalog({ { 9202, 345, nil, { 355 } }, { 9203, 345, nil, { 788 } },
                                                { 9204, 355, nil, { 345 } }, { 9205, 355, nil, { 788 } } })
                                            normalizes("Astra R33 #2 swapped (", displayType, { 345, 355, 788 }, nil, { 355, 345, 788 },
                                                { [345] = 355, [355] = 345 })
                                        end

                                        -- Astra R35 #4: nothing changes either while entries hold each other back in a row, or because of a saved origin
                                        local unrelated = { 9207, 444, 445, { 455 } }
                                        for _, case in ipairs({
                                            { "in a row", { { 9203, 100, nil, { 344 } }, { 9202, 344, nil, { 355 } } }, { 100, 344, 355 } },
                                            { "in a longer row", { { 9203, 100, nil, { 344 } }, { 9202, 344, nil, { 355 } }, { 9204, 355, nil, { 366 } } }, { 100, 344, 355, 366 } },
                                            { "behind an ambiguous one", { cd9202, other345, { 9204, 4002, nil, { 345 } } }, { 345, 355, 788, 4002 } },
                                            { "saved origin to 344", { { 9203, 100, nil, { 344 } }, { 9202, 344, nil, { 355 } } }, { 344, 355 }, { [344] = 100 }, true },
                                            { "saved origin to 355", { { 9203, 100, nil, { 355 } }, { 9202, 344, nil, { 355 } } }, { 344, 355 }, { [344] = 100 }, true },
                                            { "unknown origin", { { 9202, 344, nil, { 355 } }, unrelated }, { 344, 355 }, { [344] = 100 }, true },
                                            { "origin of the aura", { { 9202, 344, nil, { 355 } }, unrelated }, { 344, 355 }, { [355] = 100 }, true },
                                            { "next to no spell", { { 9202, 344, nil, { 355 } }, unrelated }, { 0, 344, 355 } },
                                        }) do
                                            local isMeasured = {}
                                            for _, displayType in ipairs(case[5] and { "healthTint", "icon" } or { "healthTint" }) do
                                                eachOrder("Astra R35 #4 " .. case[1], case[2], function(tag)
                                                    local label = tag .. displayType .. ")"
                                                    normalizes(tag, displayType, case[3], case[4], case[3], case[4] or {})
                                                    local tint = newTint(case[3][1], case[4] and case[4][case[3][1]])
                                                    tint.displayType, tint.spells, tint.sourceSpells = displayType, deepCopyLocal(case[3]), deepCopyLocal(case[4])
                                                    plain.NormalizeElement(tint)
                                                    if not isMeasured[displayType] then assertNoGarbage(label, tint) end -- the order does not matter for that
                                                    isMeasured[displayType] = true
                                                    assertStored(label .. " settled", tint, deepCopyLocal(case[3]), case[4] or {})
                                                end)
                                            end
                                        end
                                        -- A refresh that starts another one while it settles must not get its lists mixed up with that one's
                                        do
                                            useRealCatalog({ { 9203, 100, nil, { 344 } }, { 9202, 344, nil, { 355 } }, unrelated })
                                            local outer, inner = newTint(100), newTint(444)
                                            outer.spells, inner.spells = { 100, 344, 355 }, { 444, 9999, 455, 100, 344, 355 }
                                            local listsAura, nested = ns.CDMSpellData.GetAuraIDsForSpell, 0
                                            for at = 1, 40 do -- wherever that happens
                                                local calls = 0
                                                ns.CDMSpellData.GetAuraIDsForSpell = function(...)
                                                    calls = calls + 1
                                                    if calls == at then
                                                        nested = nested + 1
                                                        plain.NormalizeElement(inner)
                                                    end
                                                    return listsAura(...)
                                                end
                                                local ok, err = pcall(plain.NormalizeElement, outer)
                                                ns.CDMSpellData.GetAuraIDsForSpell = listsAura
                                                assert(ok, "Astra R35 #4 nested: " .. tostring(err))
                                                assertStored("Astra R35 #4 nested at " .. at, outer, { 100, 344, 355 }, {})
                                                assertStored("Astra R35 #4 nested at " .. at .. ", inner", inner, { 444, 9999, 455, 100, 344, 355 }, {})
                                            end
                                            assert(nested >= 4, "precondition: Astra R35 #4 nested (got " .. nested .. ")")
                                            assertNoGarbage("Astra R35 #4 nested", outer)
                                            -- Nor may one that fails keep the next ones from settling
                                            ns.CDMAuraRuntime = { ResolveAbilityAuraSpellID = function() return 355, true end }
                                            local safeCall = plainNS.SafeCall
                                            plainNS.SafeCall = function() error("settle boom") end
                                            assert(not pcall(plain.NormalizeElement, outer), "precondition: Astra R35 #4 must fail")
                                            plainNS.SafeCall, ns.CDMAuraRuntime = safeCall, nil
                                            plain.NormalizeElement(outer)
                                            assertStored("Astra R35 #4 failed", outer, { 100, 344, 355 }, {})
                                            assertNoGarbage("Astra R35 #4 failed", outer)
                                        end

                                        -- Astra R36 #3, #4: the lists that are used again and again must not hold on to anything, least of all to a secret.
                                        -- Neither may that, a cycle of any length, or an Only Mine of another spell make a settled element allocate.
                                        do
                                            local function upvalue(fn, name)
                                                for i = 1, 60 do
                                                    local found, value = debug.getupvalue(fn, i)
                                                    if found == name then return value end
                                                end
                                                error("precondition: no upvalue " .. name)
                                            end
                                            local spareLists = upvalue(upvalue(plain.SettleTrackedSpells, "TakeList"), "spareLists")
                                            local resolve = plain.ResolveTrackedSpellID
                                            local held = setmetatable({}, { __mode = "v" })
                                            -- `fn` gets a secret and returns the element that it put that into
                                            local function forgets(label, fn)
                                                useRealCatalog({ cd9202, other345 })
                                                -- Neither a compiled trace nor a slot on the stack may be what keeps it
                                                local jitWasOn = jit and jit.status and jit.status()
                                                if jitWasOn then
                                                    jit.off()
                                                    jit.flush()
                                                end
                                                local err = (function()
                                                    held[1] = SecretSentinel.MakeSecretSentinel()
                                                    local ok, result = pcall(plain.NormalizeElement, fn(held[1]))
                                                    return not ok and tostring(result) or nil
                                                end)()
                                                plain.ResolveTrackedSpellID = resolve
                                                assert(not err, label .. ": " .. tostring(err))
                                                assert(#spareLists >= 5, "precondition: " .. label)
                                                for _, list in ipairs(spareLists) do assert(next(list) == nil, label .. ": a list that is put back must be empty") end
                                                for i = 1, 100 do
                                                    local shorter = newTint(i)
                                                    plain.NormalizeElement(shorter)
                                                end
                                                collectgarbage("collect")
                                                collectgarbage("collect")
                                                assert(held[1] == nil, label .. ": the secret must be collected along with its element")
                                                if jitWasOn then jit.on() end
                                            end
                                            local function listing(spells, origins)
                                                local tint = newTint(spells[1])
                                                tint.spells, tint.sourceSpells = spells, origins
                                                return tint
                                            end
                                            forgets("Astra R36 #3 last", function(secret) return listing({ 1, 2, 3, secret }) end)
                                            forgets("Astra R36 #3 first", function(secret) return listing({ secret, 2, 3, 4 }) end)
                                            -- The lists have room for more by now, so their length says nothing about what is behind a gap
                                            local many = {}
                                            for i = 1, 40 do many[i] = i end
                                            plain.NormalizeElement(listing(many))
                                            forgets("Astra R36 #3 behind a gap", function(secret) return listing({ 1, nil, nil, secret }) end)
                                            forgets("Astra R36 #3 behind a short gap", function(secret) return listing({ 1, nil, secret }) end)
                                            forgets("Astra R36 #3 behind a long gap", function(secret) return listing({ 1, nil, nil, nil, nil, nil, secret }) end)
                                            forgets("Astra R36 #3 while others settle", function(secret) return listing({ 345, 355, 788, secret }) end)
                                            forgets("Astra R36 #3 saved origin", function(secret) return listing({ 1, 2, 3, 4 }, { [4] = secret }) end)
                                            forgets("Astra R36 #3 resolved", function(secret)
                                                plain.ResolveTrackedSpellID = function(id) return id == 4 and secret or resolve(id) end
                                                return listing({ 1, 2, 3, 4 })
                                            end)
                                            forgets("Astra R36 #3 Only Mine", function(secret)
                                                plain.ResolveTrackedSpellID = function(id) return id == 4242 and secret or resolve(id) end
                                                local tint = listing({ 1, 2 })
                                                tint.onlyMineSpells = { [1] = true, [4242] = true }
                                                return tint
                                            end)
                                            -- The element is shorter once a refresh in between is over
                                            forgets("Astra R36 #3 shorter", function(secret)
                                                local tint, isDone = listing({ 1, 2, 3, secret }), false
                                                plain.ResolveTrackedSpellID = function(id)
                                                    if rawequal(id, secret) and not isDone then
                                                        isDone = true
                                                        tint.spells = { 1 }
                                                        plain.NormalizeElement(tint)
                                                    end
                                                    return resolve(id)
                                                end
                                                return tint
                                            end)
                                            for name, onlyMine in pairs({ no = false, less = { [4244] = true } }) do
                                                forgets("Astra R36 #3 " .. name .. " Only Mine", function(secret)
                                                    local tint, looks = listing({ 1, 2 }), 0
                                                    tint.onlyMineSpells = { [4242] = true, [4243] = true }
                                                    plain.ResolveTrackedSpellID = function(id)
                                                        if id == 4242 or id == 4243 then
                                                            looks = looks + 1
                                                            if looks == 2 then
                                                                tint.onlyMineSpells = onlyMine or nil
                                                                plain.NormalizeElement(tint)
                                                            end
                                                            return secret
                                                        end
                                                        return resolve(id)
                                                    end
                                                    return tint
                                                end)
                                            end
                                            -- Nor may the auras of a catalog that is gone be kept
                                            useRealCatalog({ cd9202, other345 })
                                            held[1] = ns.CDMSpellData:GetAmbiguousAuras(345)
                                            assert(#held[1] == 2, "precondition: Astra R36 #3 auras")
                                            plain.NormalizeElement(listing({ 345, 355, 788 }))
                                            useRealCatalog({ cd9202 })
                                            collectgarbage("collect")
                                            collectgarbage("collect")
                                            assert(held[1] == nil, "Astra R36 #3: the auras of the last catalog must be collected")

                                            -- What each spell of a cycle stands for, and 900 for one of them
                                            for _, length in ipairs({ 2, 10, 20, 200 }) do
                                                local cycle = { [900] = 1001 }
                                                for i = 1, length do cycle[1000 + i] = 1000 + i % length + 1 end
                                                useRealCatalog({ cd9202 })
                                                ns.CDMAuraRuntime = { ResolveAbilityAuraSpellID = function(id) return cycle[id] or id, cycle[id] ~= nil end }
                                                for name, case in pairs({
                                                    alone = { { 1001 }, { [1001] = 77 }, { 1001 }, { [1001] = 77 } },
                                                    ["next to another"] = { { 1001, 1002, 9999 }, { [1001] = 77, [1002] = 78 }, { 1001, 1002, 9999 }, { [1001] = 77, [1002] = 78 } },
                                                    ["leading there"] = { { 900, 9999 }, { [900] = 77 }, { 1001, 9999 }, { [1001] = 77 } },
                                                }) do
                                                    local tint = listing(case[1], case[2])
                                                    plain.NormalizeElement(tint)
                                                    assertNoGarbage(("Astra R36 #4 %s, cycle of %d"):format(name, length), tint)
                                                    assertStored(("Astra R36 #4 %s, cycle of %d"):format(name, length), tint, case[3], case[4])
                                                end
                                            end
                                            ns.CDMAuraRuntime = nil
                                            -- An Only Mine that is not stored here is looked up every time, and one that nothing can be told about is dropped
                                            useRealCatalog({ cd9202, other345 })
                                            local tint = listing({ 345, 355, 788 })
                                            tint.onlyMineSpells = { [355] = true, [4242] = false }
                                            plain.NormalizeElement(tint)
                                            assertNoGarbage("Astra R36 #1 stray Only Mine", tint)
                                            assert(tint.onlyMineSpells[355] == true and tint.onlyMineSpells[4242] == false, "Astra R36 #1: a stray Only Mine must stay")
                                            -- It follows the catalog even without any spells
                                            tint = { mode = "tracked", displayType = "icon", onlyMineSpells = { [344] = true, [4242] = false } }
                                            plain.NormalizeElement(tint)
                                            assert(tint.onlyMineSpells[355] == true and tint.onlyMineSpells[344] == nil and tint.onlyMineSpells[4242] == false,
                                                "Astra R36 #1: Only Mine must follow the catalog without any spells")
                                        end

                                        -- The list of auras is only built once for each catalog
                                        useRealCatalog({ cd9202, other345 })
                                        local spellData = ns.CDMSpellData
                                        local auras = spellData:GetAmbiguousAuras(345)
                                        openEditor(newTint(355))
                                        addSpell("Browse", 345)
                                        normalizes("Astra R33 #2 (", "healthTint", { 345, 355, 788 }, nil, { 345, 355, 788 }, {})
                                        assert(spellData:GetAmbiguousAuras(345) == auras, "Astra R33 #2: the auras of 345 must be built only once")
                                        assert(table.concat(auras, " ") == "355 788", "Astra R33 #2: nobody may change the auras of 345")
                                        assert(spellData:GetAmbiguousAuras(344) == nil, "Astra R33 #2: 344 has no choice")
                                        -- A new catalog counts at once, even if the rebuild fails after it was read
                                        for _, fails in ipairs({ true, false }) do
                                            local first = fails and 377 or 399
                                            ns.CDMCatalog.RebuildCooldownLearnedPreferredIDs = fails and function() error("learned catalog boom") end or nil
                                            assert(pcall(useRealCatalog, { cd9202, { 9203, 345, nil, { first } } }) == not fails, "precondition: rebuild")
                                            assert(table.concat(spellData:GetAmbiguousAuras(345), " ") == "355 " .. first,
                                                "Astra R33 #2: the auras of 345 must follow the catalog to " .. first)
                                        end
                                        normalizes("Astra R33 #2 rebuilt (", "healthTint", { 345, 355, 788 }, nil, { 399, 355, 788 }, { [399] = 345 })
                                        useRealCatalog({ cd9202 })
                                        assert(spellData:GetAmbiguousAuras(345) == nil, "Astra R33 #2: 345 has no choice any more")

                                        -- Astra R34 #4: the auras of the last catalog say nothing while the next one is read
                                        do
                                            local viewer = _G.C_CooldownViewer
                                            local savedSets = viewer.GetCooldownViewerCategorySet
                                            -- What `fn` makes of the first of two parts of the catalog, before the second one is read
                                            local function halfway(first, second, fn)
                                                useRealCatalog({ cd9202, other345 })
                                                assert(table.concat(spellData:GetAmbiguousAuras(345), " ") == "355 788", "precondition: Astra R34 #4")
                                                local ran
                                                viewer.GetCooldownViewerCategorySet = function(cat)
                                                    if cat == 3 and not ran then ran = { pcall(fn) } end
                                                    local ids = {}
                                                    for _, part in ipairs({ cat == 2 and first or {}, cat == 6 and second or {} }) do
                                                        for i, entry in ipairs(part) do ids[i] = entry[1] end
                                                    end
                                                    return ids
                                                end
                                                local all = deepCopyLocal(first)
                                                for _, entry in ipairs(second) do all[#all + 1] = entry end
                                                local ok, err = pcall(useRealCatalog, all)
                                                viewer.GetCooldownViewerCategorySet = savedSets
                                                assert(ok and ran and ran[1], "Astra R34 #4: must work while the catalog is read: " .. tostring(ran and ran[2] or err))
                                            end
                                            local moved = { { 9202, 345, nil, { 377 } }, { 9203, 345, nil, { 399 } } }
                                            for _, build in ipairs({ plain, E }) do
                                                for _, displayType in ipairs({ "healthTint", "icon" }) do
                                                    local tint = newTint(345)
                                                    tint.displayType = displayType
                                                    halfway(moved, {}, function() build.NormalizeElement(tint) end)
                                                    assertStored("Astra R34 #4 " .. displayType, tint, { 377 }, { [377] = 345 })
                                                end
                                            end
                                            -- Nor may what was read by then outlast the rest
                                            local during
                                            halfway(moved, { { 9201, 345, nil, { 366 } } }, function() during = table.concat(spellData:GetAmbiguousAuras(345), " ") end)
                                            assert(during == "377 399", "Astra R34 #4: 345 must have the auras that were read already (got " .. tostring(during) .. ")")
                                            assert(table.concat(spellData:GetAmbiguousAuras(345), " ") == "366 377 399", "Astra R34 #4: 345 must get the rest as well")

                                            -- Astra R35: nor may the first of two answers during one rebuild outlast the second part
                                            useRealCatalog({ cd9202, other345 })
                                            local parts, answers = { [2] = { 9204, 9205 }, [3] = { 9203 }, [6] = { 9202 } }, {}
                                            viewer.GetCooldownViewerCategorySet = function(cat)
                                                answers[#answers + 1] = table.concat(spellData:GetAmbiguousAuras(345) or {}, " ")
                                                return parts[cat] or {}
                                            end
                                            for cdID, auraID in pairs({ [9202] = 366, [9203] = 377, [9204] = 388, [9205] = 399 }) do
                                                realInfos[cdID] = { spellID = 345, linkedSpellIDs = { auraID } }
                                            end
                                            local okParts, partsErr = pcall(rebuild)
                                            viewer.GetCooldownViewerCategorySet = savedSets
                                            assert(okParts, tostring(partsErr))
                                            local got = table.concat(answers, ", ")
                                            assert(got:find("388 399, 377 388 399, 377 388 399, 366 377 388 399", 1, true) and answers[1] == "",
                                                "Astra R35: 345 must have what was read by then each time it is asked for (got " .. got .. ")")
                                            assert(table.concat(spellData:GetAmbiguousAuras(345), " ") == "366 377 388 399", "Astra R35: 345 must have all of them in the end")

                                            -- A getter that fails once must not leave 345 without any auras until the next rebuild
                                            local savedGetter = spellData.GetCooldownsForSpell
                                            for failAt = 1, 2 do
                                                useRealCatalog({ cd9202, other345 })
                                                local calls = 0
                                                spellData.GetCooldownsForSpell = function(...)
                                                    calls = calls + 1
                                                    if calls == failAt then error("getter boom") end
                                                    return savedGetter(...)
                                                end
                                                local ok = pcall(spellData.GetAmbiguousAuras, spellData, 345)
                                                spellData.GetCooldownsForSpell = savedGetter
                                                assert(not ok or failAt > calls, "precondition: Astra R34 #4 getter")
                                                assert(table.concat(spellData:GetAmbiguousAuras(345), " ") == "355 788",
                                                    "Astra R34 #4: a failed getter must not be remembered as no auras")
                                            end
                                            useRealCatalog({ cd9202, other345 })
                                            local tint = newTint(355)
                                            tint.spells = { 345, 355, 788 }
                                            plain.NormalizeElement(tint)
                                            assertStored("Astra R34 #4 settled", tint, { 345, 355, 788 }, {})
                                            assert(bytesPerCall(tint) == 0, "Astra R34 #4: a settled element must not allocate once the catalog was read")
                                        end
                                    end

                                    -- Astra R31 #1: 788 is a condition of its own next to 799 <- 788. An edit of any other spell must not merge them.
                                    for _, match in ipairs({ "any", "all" }) do
                                        for _, refreshed in ipairs({ true, false }) do
                                            for _, how in ipairs({ "row 9999", "Browse", "Add", "Enter" }) do
                                                eachOrder("Astra R31 #1", { { 9203, 777, nil, { 799 } }, cd9202 }, function(tag, tint)
                                                    local label = ("%s%s, %s, refreshed %s)"):format(tag, how, match, tostring(refreshed))
                                                    if refreshed then
                                                        NP.Driver.Refresh()
                                                        assertStored(label .. " settled", tint, { 799, 788, 9999 }, { [799] = 788 })
                                                    end
                                                    local want = { 788, 799, 5555, 9999 }
                                                    if how == "row 9999" then
                                                        removeRow(label, 9999)
                                                        want = { 788, 799 }
                                                    else
                                                        addSpell(how, 5555)
                                                    end
                                                    tint = eachStage(label, tint, function(at, el)
                                                        assertStored(at, el, deepCopyLocal(want), { [799] = 788 })
                                                        assertOwnSettings(at, el, 799)
                                                        assert(el.onlyMineSpells[788] == true and el.auraSounds[788].added == "Other",
                                                            at .. ": 788 must keep Only Mine and its sound")
                                                    end)
                                                    assertSteady(label, tint)
                                                    -- Each of them can still be removed by its own row
                                                    local copy = deepCopyLocal(tint)
                                                    removeRow(label, 788)
                                                    table.remove(want, 1)
                                                    assertStored(label .. " without 788", tint, deepCopyLocal(want), { [799] = 788 })
                                                    assertOwnSettings(label .. " without 788", tint, 799)
                                                    openEditor(copy)
                                                    removeRow(label, 799)
                                                    want[1] = 788
                                                    assertStored(label .. " without 799", copy, want, {})
                                                    assertMissing(label .. " without 799", copy, nil)
                                                end, unavailable, function()
                                                    local tint = openedRaw(match, { 777, 788, 9999 }, 777)()
                                                    tint.sourceSpells = { [777] = 788 }
                                                    tint.onlyMineSpells[788], tint.auraSounds[788] = true, { added = "Other" }
                                                    openEditor(tint)
                                                    return tint
                                                end)
                                            end
                                        end
                                    end

                                    -- Astra R31 #2: an unusable ID stays what it is, even next to what its origin stands for
                                    local cd600 = { 9204, 600, nil, { 620 } }
                                    for _, unusable in ipairs({ 12.5, math.huge }) do
                                        for _, how in ipairs({ "row 9999", "Browse", "Add", "Enter" }) do
                                            eachOrder("Astra R31 #2", { cd600, cd9202 }, function(tag)
                                                local label = ("%s%s) %s"):format(tag, how, unusable)
                                                local origins = { [unusable] = 600, [620] = 600 }
                                                local tint = newTint(unusable)
                                                tint.spells, tint.sourceSpells = { unusable, 620, 9999 }, deepCopyLocal(origins)
                                                tint.onlyMineSpells = { [unusable] = false }
                                                openEditor(tint)
                                                local want = { 620, 5555, 9999 }
                                                if how == "row 9999" then
                                                    removeRow(label, 9999)
                                                    want = { 620 }
                                                else
                                                    addSpell(how, 5555)
                                                end
                                                local cleaned = deepCopyLocal(want)
                                                table.insert(want, unusable < 620 and 1 or #want + 1, unusable)
                                                tint = eachStage(label, tint, function(at, el)
                                                    assertStored(at, el, deepCopyLocal(want), origins)
                                                    assertMissing(at, el, unusable)
                                                    assert(el.onlyMineSpells[620] == nil, at .. ": 620 must not take over Only Mine")
                                                    assertOff(at)
                                                end)
                                                removeRow(label, unusable)
                                                assertStored(label .. " cleaned", tint, cleaned, { [620] = 600 })
                                                assertMissing(label .. " cleaned", tint, nil)
                                            end)
                                        end
                                        -- Nor does it become a spell when the catalog names one for it
                                        useRealCatalog({ cd600, cd9202 })
                                        local tint = newTint(unusable)
                                        tint.spells[2], tint.healthTint.missing = 620, { [unusable] = true }
                                        addTrackedFn(fakeCtx, tint)
                                        local savedResolve = E.ResolveTrackedSpellID
                                        E.ResolveTrackedSpellID = function(sid) return sid == unusable and 620 or savedResolve(sid) end
                                        capturedManualCommit()
                                        E.ResolveTrackedSpellID = savedResolve
                                        assertStored("R32 named " .. unusable, tint, unusable < 620 and { unusable, 620 } or { 620, unusable }, {})
                                        assertMissing("R32 named " .. unusable, tint, unusable)
                                        -- 345 was merged into 355 <- 344. Once that one is removed 345 needs 355 again, and what tracks
                                        -- nothing cannot stand in for it.
                                        eachOrder("R32 merged next to " .. unusable, { cd9202, shares355 }, function(tag, icon)
                                            NP.Driver.Refresh()
                                            assertStored(tag .. "settled)", icon, { 355, 355, unusable }, { [355] = 344, [unusable] = 345 })
                                            removeRow(tag, 344)
                                            assertStored(tag .. "removed)", icon, unusable < 355 and { unusable, 355 } or { 355, unusable },
                                                { [355] = 345, [unusable] = 345 })
                                        end, unavailable, function()
                                            local icon = newTint(344)
                                            icon.displayType, icon.healthTint = "icon", nil
                                            icon.spells, icon.sourceSpells = { 344, 345, unusable }, { [unusable] = 345 }
                                            openEditor(icon)
                                            return icon
                                        end)
                                    end

                                    -- Astra R32 #2: what tracks nothing must not keep the spell it was saved for from being added
                                    for _, unusable in ipairs({ 12.5, math.huge }) do
                                        for _, displayType in ipairs({ "healthTint", "icon" }) do
                                            for _, how in ipairs(HOWS) do
                                                for _, entered in ipairs({ 600, 620 }) do
                                                    eachOrder("Astra R32 #2", { cd600, cd9202 }, function(tag)
                                                        local label = ("%s%s %s) %s <- 600, %d"):format(tag, how, displayType, unusable, entered)
                                                        local tint = newTint(unusable, 600)
                                                        tint.displayType = displayType
                                                        tint.onlyMineSpells, tint.auraSounds = { [unusable] = false }, { [unusable] = { added = "Own" } }
                                                        openEditor(tint)
                                                        assertSelected(label .. " before", { [600] = false, [620] = false })
                                                        addSpell(how, entered)
                                                        local want = unusable < 620 and { unusable, 620 } or { 620, unusable }
                                                        local origins = { [unusable] = 600, [620] = entered == 600 and 600 or nil }
                                                        tint = eachStage(label, tint, function(at, el)
                                                            assertStored(at, el, deepCopyLocal(want), origins)
                                                            assertOwnSettings(at, el, unusable)
                                                            assertSelected(at, { [600] = true, [620] = true })
                                                        end)
                                                        -- Each of them goes by itself
                                                        local copy = deepCopyLocal(tint)
                                                        capturedBrowseToggle(620)
                                                        assertStored(label .. " 620 removed", tint, { unusable }, { [unusable] = 600 })
                                                        assertOwnSettings(label .. " 620 removed", tint, unusable)
                                                        openEditor(copy)
                                                        removeRow(label, unusable)
                                                        assertStored(label .. " cleaned", copy, { 620 }, { [620] = origins[620] })
                                                        assertMissing(label .. " cleaned", copy, nil)
                                                    end)
                                                end
                                            end
                                        end
                                    end

                                    -- Opus R31 P3 #1: an entry that cannot be listed or tracked still holds its place. 100 moved to where 355
                                    -- was, so only their places tell the two rows apart. What is left moves on to 377 either way, but only
                                    -- the entry of 355 has the Missing flag.
                                    for name, unusable in pairs({ ["0"] = 0, ["-5"] = -5, NaN = 0 / 0, secret = SecretSentinel.MakeSecretSentinel("r32Spell") }) do
                                        for row, flagged in pairs({ [100] = 377, [355] = false }) do
                                            for at = 1, 3 do
                                                eachOrder(("Opus R31 P3 #1 %s at %d, row %d"):format(name, at, row), chain, function(tag, tint)
                                                    NP.Driver.Refresh()
                                                    assert(#tint.spells == 3 and tint.sourceSpells[355] == 300 and tint.sourceSpells[377] == 300,
                                                        tag .. "settled): both spells must have moved")
                                                    removeRow(tag, row)
                                                    assertStored(tag .. "removed)", tint, { 377 }, { [377] = 300 })
                                                    assertMissing(tag .. "removed)", tint, flagged or nil)
                                                end, unavailable, function()
                                                    local tint = newTint(355, 300)
                                                    tint.spells, tint.sourceSpells[100] = { 100, 355 }, 300
                                                    table.insert(tint.spells, at, unusable)
                                                    openEditor(tint)
                                                    return tint
                                                end)
                                            end
                                        end
                                    end

                                    -- Astra R31, NaN: no table takes it as a key, so it cannot be listed either
                                    useRealCatalog({ cd9202, shares355 })
                                    for at = 1, 3 do
                                        local label = "Astra R31 NaN at " .. at
                                        local tint = newTint(355, 777)
                                        tint.spells = { 355, 9999 }
                                        table.insert(tint.spells, at, 0 / 0)
                                        local rows, names = openList(label, tint)
                                        assert(names == "Spell355 Spell9999", label .. ": must list the others (got " .. names .. ")")
                                        assertSelected(label, { [355] = true, [777] = true, [344] = false })
                                        rows.Spell9999.removeBtn:OnClick()
                                        assertStored(label, tint, { 355 }, { [355] = 777 })
                                        assertMissing(label, tint, 355)
                                        assert(NP.DebuffTints.GetWatchedSpells(newTint(355, 777), 0 / 0), label .. ": watches nothing")
                                    end
                                    local okSecret, watched = pcall(NP.DebuffTints.GetWatchedSpells, newTint(355, 777), SecretSentinel.MakeSecretSentinel("r32Watched"))
                                    assert(okSecret and watched == nil, "Astra R31: asking for a secret must tell nothing: " .. tostring(watched))

                                    -- Astra R31 #3: the element list names each element by its first spell, which can be a secret. In the client
                                    -- type() calls that a number, which 4242 stands for here.
                                    do
                                        local secret, asked, rows = SecretSentinel.MakeSecretSentinel("r32First"), 0, {}
                                        local function isSecret(v) return issecretvalue(v) or v == 4242 end
                                        local function newFrame()
                                            return setmetatable({
                                                SetScript = function(self, name, fn) self[name] = fn end,
                                                SetText = function(self, text) self.text = text end,
                                                SetTexture = function(self, texture) self.texture = texture end,
                                                CreateFontString = function() return newFrame() end,
                                                CreateTexture = function() return newFrame() end,
                                            }, { __index = function(_, key) return key:find("^%u") and noop or nil end })
                                        end
                                        local function ask(prefix)
                                            return function(id)
                                                if isSecret(id) then asked = asked + 1 end
                                                return prefix .. tostring(id)
                                            end
                                        end
                                        local saved = { edEnv.CreateFrame, edEnv.C_Spell, edEnv.QUI, edNS.SafeCall }
                                        edEnv.CreateFrame = function()
                                            local frame = newFrame()
                                            rows[#rows + 1] = frame
                                            return frame
                                        end
                                        edEnv.C_Spell = { GetSpellName = ask("Name"), GetSpellTexture = ask("Icon") }
                                        edEnv.QUI = { GUI = setmetatable({ Colors = {} }, { __index = function() return function() return newFrame() end end }) }
                                        edNS.SafeCall, edNS.Helpers.IsSecretValue = ns.SafeCall, isSecret
                                        for _, case in ipairs({
                                            { { secret, 355, 9999 }, "Spell +2", 134400 }, { { secret }, "Spell", 134400 }, { { 4242, 355 }, "Spell +1", 134400 },
                                            { { 355, secret }, "Name355 +1", "Icon355" }, { { 355 }, "Name355", "Icon355" },
                                            { { 0 / 0, 355 }, "Name" .. tostring(0 / 0) .. " +1", "Icon" .. tostring(0 / 0) }, { {}, "Tracked (empty)", 134400 },
                                        }) do
                                            for _, selected in ipairs({ false, 1 }) do
                                                local label = ("Astra R31 #3 %s, selected %s"):format(case[2], tostring(selected))
                                                local tint = newTint(355, 777)
                                                tint.spells, rows = case[1], {}
                                                local ok, err = pcall(edNS.QUI_AuraElementsEditor.RenderAuras, newFrame(),
                                                    { elementsSeeded = true, elements = { ["*"] = { tint } } }, "*", noop, {
                                                        capabilities = { trackedDisplayTypes = { healthTint = true }, debuffTintConditions = true },
                                                        forceSelectedIndex = selected or nil,
                                                    })
                                                local names, icons = {}, {}
                                                for _, row in ipairs(rows) do
                                                    if rawget(row, "badge") then names[#names + 1], icons[#icons + 1] = row.name.text, row.icon.texture end
                                                end
                                                assert(ok, label .. ": the list must be built: " .. tostring(err))
                                                assert(#names == 1 and names[1] == "|cFFFFFFFF" .. case[2] .. "|r" and icons[1] == case[3],
                                                    label .. ": wrong name or icon (got " .. tostring(names[1]) .. ", " .. tostring(icons[1]) .. ")")
                                                assert(asked == 0, label .. ": a secret must not be looked up")
                                            end
                                        end
                                        edEnv.CreateFrame, edEnv.C_Spell, edEnv.QUI, edNS.SafeCall = saved[1], saved[2], saved[3], saved[4]
                                        edNS.Helpers.IsSecretValue = issecretvalue
                                    end
                                end
                            end
                        end
                    end

                    -- (xvii) Astra R21 #4: an unchanged rebuild must not bump mapGen, notify tints or rescan auras
                    useRealCatalog({ { 9202, 344, nil, { 355, 366 } }, cd9203 })
                    show(newTint(355))
                    local savedGetAuras, scans = C_UnitAuras.GetUnitAuras, 0
                    C_UnitAuras.GetUnitAuras = function(...)
                        scans = scans + 1
                        return savedGetAuras(...)
                    end
                    local gen, notifies = ns.CDMSpellData.mapGen, rebuildNotifies
                    rebuild()
                    rebuild()
                    assert(ns.CDMSpellData.mapGen == gen and rebuildNotifies == notifies and scans == 0,
                        ("Astra R21 #4: unchanged rebuild must stay silent (mapGen +%d, notifies +%d, scans %d)"):format(
                            ns.CDMSpellData.mapGen - gen, rebuildNotifies - notifies, scans))
                    -- Only cooldown membership changes here (344's merged auras and 788's cooldown stay the same),
                    -- yet 788 joins 355's family
                    useRealCatalog({ { 9202, 344, nil, { 355, 366, 788 } }, cd9203 })
                    assert(ns.CDMSpellData.mapGen == gen + 1 and rebuildNotifies == notifies + 1 and scans > 0,
                        "Astra R21 #4: a membership-only change must still bump mapGen and rescan")
                    C_UnitAuras.GetUnitAuras = savedGetAuras
                    expect("Astra R21 #4 (membership change)", { 355, 366, 344, 788 }, { 777, 799 })
                    -- A rebuild that throws after filling the maps never notified, so the next one still has to
                    ns.CDMCatalog.RebuildCooldownLearnedPreferredIDs = function() error("learned catalog boom") end
                    gen, notifies = ns.CDMSpellData.mapGen, rebuildNotifies
                    local okBoomR22 = pcall(useRealCatalog, { { 9202, 344, 345, { 355, 377 } } })
                    ns.CDMCatalog.RebuildCooldownLearnedPreferredIDs = nil
                    assert(not okBoomR22 and ns.CDMSpellData.mapGen == gen, "precondition: failed rebuild must not notify")
                    rebuild()
                    assert(ns.CDMSpellData.mapGen == gen + 1 and rebuildNotifies == notifies + 1,
                        "Astra R21 #4: rebuild after a failed one must notify even though the maps already match")
                    expect("Astra R21 #4 (after failed rebuild)", { 355, 377, 344, 345 }, { 366, 788 })
                    -- Tints recompiled from the emptied maps of a failed rebuild must recover once the SAME maps return
                    ns.CDMCatalog.RebuildBlizzardCatalogMaps = function() error("catalog boom") end
                    assert(not pcall(rebuild), "precondition: catalog rebuild must throw")
                    refresh()
                    assert(coverWith(377) == true, "precondition: tint compiled without catalog data misses 377")
                    ns.CDMCatalog.RebuildBlizzardCatalogMaps = realNS.CDMCatalog.RebuildBlizzardCatalogMaps
                    rebuild()
                    expect("Astra R21 #4 (same maps after failed rebuild)", { 355, 377, 344, 345 }, { 366, 788 })

                    -- Opus R22 S3/S9/S10/S11: a change confined to any ONE published map must notify, also when it
                    -- only removes an entry. Maps are in RebuildBlizzardCatalogMaps argument order, without the two
                    -- family sets, which are not published.
                    do
                        local function baseMaps()
                            return {
                                { [344] = 9202, [355] = 9202 }, { [344] = 355, [345] = 355 },
                                { [344] = { 355, 366 }, [345] = { 355, 366 } },
                                { [9202] = { [344] = { [355] = true } }, [9203] = { [345] = { [355] = true } } },
                                { [344] = { owned = { [9202] = true }, linked = {} }, [355] = { owned = {}, linked = {} } },
                            }
                        end
                        local maps = baseMaps()
                        local passedMaps = setmetatable({}, { __mode = "v" })
                        ns.CDMCatalog.RebuildBlizzardCatalogMaps = function(s2c, _, _, ab2au, auForS, owners, cooldowns)
                            passedMaps[#passedMaps + 1] = s2c
                            for i, target in ipairs({ s2c, ab2au, auForS, owners, cooldowns }) do
                                for k, v in pairs(deepCopyLocal(maps[i])) do target[k] = v end
                            end
                            return true
                        end
                        local function notifiesFor(newMaps)
                            maps = newMaps
                            local n, g = rebuildNotifies, ns.CDMSpellData.mapGen
                            rebuild()
                            assert(ns.CDMSpellData.mapGen - g == rebuildNotifies - n, "mapGen and notifications must agree")
                            return rebuildNotifies - n
                        end
                        notifiesFor(baseMaps())
                        local changed = { 9203, 366, { 355, 367 }, { [344] = { [366] = true } },
                            { owned = { [9203] = true }, linked = {} } }
                        local names = { "spellToCDID", "abilityToAura", "auraIDsForSpell", "auraOwnersByCooldown", "cooldownsForSpell" }
                        for i, name in ipairs(names) do
                            local key = name == "auraOwnersByCooldown" and 9202 or 344
                            for _, case in ipairs({ { "changed", changed[i] }, { "removed", nil } }) do
                                local edited = baseMaps()
                                edited[i][key] = case[2]
                                assert(notifiesFor(baseMaps()) == 0, "precondition: an unchanged rebuild stays silent")
                                assert(notifiesFor(edited) == 1, "Opus R22: " .. name .. "-only entry " .. case[1] .. " must notify")
                                assert(notifiesFor(baseMaps()) == 1, "Opus R22: restoring " .. name .. " must notify")
                            end
                        end
                        -- Shrinking a nested list is a removal too
                        local shrunk = baseMaps()
                        shrunk[3][344] = { 355 }
                        assert(notifiesFor(shrunk) == 1, "Opus R22 S3: a shrunk aura list must notify")
                        -- Unchanged rebuilds must release the tables they replace
                        for _ = 1, 3 do assert(notifiesFor(shrunk) == 0, "precondition: unchanged rebuilds stay silent") end
                        collectgarbage()
                        collectgarbage()
                        local alive = 0
                        for _ in pairs(passedMaps) do alive = alive + 1 end
                        assert(alive == 1, "Opus R22 nit: only the current maps may stay referenced (got " .. alive .. ")")
                    end

                    _G.C_CooldownViewer = savedViewer
                end

                -- Opus R17 #2 & Astra R17 #5(c): Pin SyncTrackedSpellAliases under ambiguous {344, 777} catalog
                -- (where CDM same-family fallback rejects multi-owner) for BOTH intermediate alias (1e/1f) AND carry-forward (1g)!
                ns.CDMCatalog.RebuildBlizzardCatalogMaps = function(s2c, inCd, inAu, ab2au, auForS)
                    s2c[344], inAu[344], ab2au[344], auForS[344] = 9202, true, 355, { 355, 366 }
                    s2c[777], inAu[777], ab2au[777], auForS[777] = 9203, true, 355, { 355 }
                    s2c[355], inAu[355] = 9202, true
                    s2c[366], inAu[366] = 9202, true
                    local _ = inCd
                    return true
                end
                cdmOnEvent(cdmEventFrame, "COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED")
                local syncTint = {
                    id = "r18_sync_tint", enabled = true, mode = "tracked", displayType = "healthTint",
                    auraType = "HARMFUL", spells = { 344 }, sourceSpells = { [344] = 300 },
                    healthTint = { color = { 0.8, 0.2, 0.2, 0.6 }, missing = { [344] = true } },
                    applyToRoles = "all",
                }
                addTrackedFn(fakeCtx, syncTint)
                capturedManualCommit() -- rebases 344<-300 -> 355<-300 via SyncTrackedSpellAliases!
                assert(syncTint.spells[1] == 355 and syncTint.sourceSpells and syncTint.sourceSpells[355] == 300,
                    "precondition R18 Sync: manual commit rebased 344<-300 to 355<-300")
                settingsStore.types.enemyNPC.auras.elements["*"] = { syncTint }
                NP.BumpAppearanceGeneration()
                NP.Auras.ApplyAppearance(pA1)
                world.auras.nameplateR15A1 = { { spellId = 366, auraInstanceID = 910, sourceUnit = "player" } }
                evA1:GetScript("OnEvent")(evA1, "UNIT_AURA", "nameplateR15A1", { isFullUpdate = true })
                assert(pA1.npDebuffTints.rules[1].cover._shown == false,
                    "Opus/Astra R17: manual RebaseTrackedSpells SyncTrackedSpellAliases must preserve 344->366 under ambiguous {344,777} (kills R17-1e/1f)")
                -- Carry-forward across a SECOND manual rebase (355 unchanged while 344 stays in alias bucket, kills R17-1g):
                addTrackedFn(fakeCtx, syncTint)
                capturedManualCommit()
                NP.BumpAppearanceGeneration()
                NP.Auras.ApplyAppearance(pA1)
                evA1:GetScript("OnEvent")(evA1, "UNIT_AURA", "nameplateR15A1", { isFullUpdate = true })
                assert(pA1.npDebuffTints.rules[1].cover._shown == false,
                    "Opus R17: second manual rebase must carry prior alias 344 forward so 366 keeps tint OFF (kills R17-1g)")

                -- Astra R17 #2 (High) + #5(d): Fast-path empty-spells normalization AND Browse removal+re-add of SAME origin 300
                -- MUST prune aliasSourcesByElement so stale 344->500 never resurrects!
                local fastPruneTint = {
                    id = "r18_fast_prune", enabled = true, mode = "tracked", displayType = "healthTint",
                    auraType = "HARMFUL", spells = { 344 }, sourceSpells = { [344] = 300 },
                    healthTint = { color = { 0.8, 0.2, 0.2, 0.6 }, missing = { [344] = true } },
                    applyToRoles = "all",
                }
                E.NormalizeElement(fastPruneTint) -- records alias 344 under 355<-300
                assert(fastPruneTint.spells[1] == 355 and fastPruneTint.sourceSpells and fastPruneTint.sourceSpells[355] == 300,
                    "precondition Astra R17 #2: normalized 344<-300 to 355<-300")
                fastPruneTint.spells = {}
                E.NormalizeElement(fastPruneTint) -- fast path (nSpells == 0) MUST prune aliasSourcesByElement!
                ns.CDMCatalog.RebuildBlizzardCatalogMaps = function(s2c, inCd, inAu, ab2au, auForS)
                    s2c[300], inAu[300], ab2au[300], auForS[300] = 9206, true, 355, { 355 }
                    local _ = inCd
                    return true
                end
                cdmOnEvent(cdmEventFrame, "COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED")
                addTrackedFn(fakeCtx, fastPruneTint)
                capturedBrowseToggle(300) -- re-adds 355<-300 with SAME origin 300!
                fastPruneTint.healthTint.missing = { [355] = true }
                ns.CDMCatalog.RebuildBlizzardCatalogMaps = function(s2c, inCd, inAu, ab2au, auForS)
                    s2c[344], inAu[344], ab2au[344], auForS[344] = 9205, true, 500, { 500 }
                    local _ = inCd
                    return true
                end
                cdmOnEvent(cdmEventFrame, "COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED")
                settingsStore.types.enemyNPC.auras.elements["*"] = { fastPruneTint }
                NP.BumpAppearanceGeneration()
                NP.Auras.ApplyAppearance(pA1)
                world.auras.nameplateR15A1 = { { spellId = 500, auraInstanceID = 911, sourceUnit = "player" } }
                evA1:GetScript("OnEvent")(evA1, "UNIT_AURA", "nameplateR15A1", { isFullUpdate = true })
                assert(pA1.npDebuffTints.rules[1].cover._shown == true,
                    "Astra R17 #2: fast-path empty-spells normalization must prune stale alias 344 even when origin 300 is re-added")

                -- Astra R17 #5(d): Browse remove + re-add of SAME origin 300 (kills removing Browse PruneTrackedSpellAliases)!
                ns.CDMCatalog.RebuildBlizzardCatalogMaps = function(s2c, inCd, inAu, ab2au, auForS)
                    s2c[344], inAu[344], ab2au[344], auForS[344] = 9202, true, 355, { 355, 366 }
                    local _ = inCd
                    return true
                end
                cdmOnEvent(cdmEventFrame, "COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED")
                local browsePruneTint = {
                    id = "r18_browse_prune", enabled = true, mode = "tracked", displayType = "healthTint",
                    auraType = "HARMFUL", spells = { 344 }, sourceSpells = { [344] = 300 },
                    healthTint = { color = { 0.8, 0.2, 0.2, 0.6 }, missing = { [344] = true } },
                    applyToRoles = "all",
                }
                E.NormalizeElement(browsePruneTint) -- records alias 344 under 355<-300
                ns.CDMCatalog.RebuildBlizzardCatalogMaps = function(s2c, inCd, inAu, ab2au, auForS)
                    s2c[300], inAu[300], ab2au[300], auForS[300] = 9206, true, 355, { 355 }
                    local _ = inCd
                    return true
                end
                cdmOnEvent(cdmEventFrame, "COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED")
                addTrackedFn(fakeCtx, browsePruneTint)
                capturedBrowseToggle(300) -- removes 355<-300 via Browse (MUST call PruneTrackedSpellAliases!)
                capturedBrowseToggle(300) -- re-adds 355<-300 with SAME origin 300!
                browsePruneTint.healthTint.missing = { [355] = true }
                ns.CDMCatalog.RebuildBlizzardCatalogMaps = function(s2c, inCd, inAu, ab2au, auForS)
                    s2c[344], inAu[344], ab2au[344], auForS[344] = 9205, true, 500, { 500 }
                    local _ = inCd
                    return true
                end
                cdmOnEvent(cdmEventFrame, "COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED")
                settingsStore.types.enemyNPC.auras.elements["*"] = { browsePruneTint }
                NP.BumpAppearanceGeneration()
                NP.Auras.ApplyAppearance(pA1)
                world.auras.nameplateR15A1 = { { spellId = 500, auraInstanceID = 912, sourceUnit = "player" } }
                evA1:GetScript("OnEvent")(evA1, "UNIT_AURA", "nameplateR15A1", { isFullUpdate = true })
                assert(pA1.npDebuffTints.rules[1].cover._shown == true,
                    "Astra R17 #5: Browse remove+re-add of SAME origin 300 must prune stale alias 344")
                -- Astra R16 #2 (High): Removing origin 300 via Browse and adding 400->355 MUST NOT retain
                -- stale intermediate alias 344 when catalog later maps 344->500 (with 400 unknown)!
                ns.CDMCatalog.RebuildBlizzardCatalogMaps = function(s2c, inCd, inAu, ab2au, auForS)
                    s2c[400], inAu[400], ab2au[400], auForS[400] = 9204, true, 355, { 355 }
                    local _ = inCd
                    return true
                end
                cdmOnEvent(cdmEventFrame, "COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED")
                addTrackedFn(fakeCtx, a1Tint)
                capturedBrowseToggle(300) -- removes 355<-300 and prunes alias history
                capturedBrowseToggle(400) -- adds 355<-400
                assert(a1Tint.spells[1] == 355 and a1Tint.sourceSpells and a1Tint.sourceSpells[355] == 400,
                    "precondition Astra R16 #2: Browse swapped 355<-300 to 355<-400")
                a1Tint.healthTint.missing = { [355] = true }
                ns.CDMCatalog.RebuildBlizzardCatalogMaps = function(s2c, inCd, inAu, ab2au, auForS)
                    s2c[344], inAu[344], ab2au[344], auForS[344] = 9205, true, 500, { 500 }
                    local _ = inCd
                    return true
                end
                cdmOnEvent(cdmEventFrame, "COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED")
                settingsStore.types.enemyNPC.auras.elements["*"] = { a1Tint }
                NP.BumpAppearanceGeneration()
                NP.Auras.ApplyAppearance(pA1)
                world.auras.nameplateR15A1 = { { spellId = 500, auraInstanceID = 905, sourceUnit = "player" } }
                evA1:GetScript("OnEvent")(evA1, "UNIT_AURA", "nameplateR15A1", { isFullUpdate = true })
                assert(pA1.npDebuffTints.rules[1].cover._shown == true,
                    "Astra R16 #2: unrelated aura 500 from removed 300->344 alias history must NOT suppress missing tint for 400->355")
                RemovePlate("nameplateR15A1")
                world.auras.nameplateR15A1 = nil
                C_Secrets.ShouldSpellAuraBeSecret = savedSecFn
                ns.CDMCatalog.RebuildBlizzardCatalogMaps = savedRebA1
                cdmOnEvent(cdmEventFrame, "COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED")
            end

            -- 2. Astra R14 #2: Browse toggle on {300->102, 344->300} under empty catalog removes ONLY 344->300!
            do
                E.ResolveTrackedSpellID = function(id) return id end
                local a2El = {
                    id = "r15_a2_browse", mode = "tracked", spells = { 300, 344 },
                    sourceSpells = { [300] = 102, [344] = 300 },
                    onlyMineSpells = { [300] = true, [344] = false },
                    healthTint = { missing = { [300] = true, [344] = true } },
                }
                addTrackedFn(fakeCtx, a2El)
                capturedBrowseToggle(300)
                assert(#a2El.spells == 1 and a2El.spells[1] == 300
                    and a2El.sourceSpells and a2El.sourceSpells[300] == 102 and a2El.sourceSpells[344] == nil
                    and a2El.onlyMineSpells[300] == true and a2El.onlyMineSpells[344] == nil
                    and a2El.healthTint.missing[300] == true and a2El.healthTint.missing[344] == nil,
                    "Astra R14 #2: first Browse toggle(300) must remove ONLY 344->300 and preserve 300->102")
                capturedBrowseToggle(300)
                assert(#a2El.spells == 0,
                    "Astra R14 #2: second Browse toggle(300) must remove remaining 300->102")
            end

            -- 3. Astra R14 #3 + Opus Nits: DeepCopy duplication preserves pending sound remap (chain & 2-cycle),
            --    replacing auraSounds discards stale remap, and sequential remaps compose cleanly!
            do
                E.ResolveTrackedSpellID = function(id)
                    if id == 344 then return 355 end
                    if id == 355 then return 377 end
                    return id
                end
                local origDup = {
                    id = "r15_a3_dup", mode = "tracked", spells = { 344, 355 },
                    auraSounds = { [344] = { added = "Bell" }, [355] = { added = "Horn" } },
                    healthTint = { missing = {} },
                }
                E.NormalizeElement(origDup)
                local copyDup = deepCopyLocal(origDup) -- mirrors AD.DuplicateDisplay DeepCopy!
                local sOrig = E.NormalizeAuraSounds(origDup)
                local sCopy = E.NormalizeAuraSounds(copyDup)
                assert(sOrig and sOrig[355] and sOrig[355].added == "Bell" and sOrig[377] and sOrig[377].added == "Horn"
                    and sCopy and sCopy[355] and sCopy[355].added == "Bell" and sCopy[377] and sCopy[377].added == "Horn",
                    "Astra R14 #3: DeepCopy duplicate before NormalizeAuraSounds must preserve {355=Bell, 377=Horn}")
                -- 2-cycle swap 344 <-> 355 duplicated before NormalizeAuraSounds
                E.ResolveTrackedSpellID = function(id)
                    if id == 344 then return 355 end
                    if id == 355 then return 344 end
                    return id
                end
                local cycDup = {
                    id = "r15_a3_cyc", mode = "tracked", spells = { 344, 355 },
                    auraSounds = { [344] = { added = "Bell" }, [355] = { added = "Horn" } },
                    healthTint = { missing = {} },
                }
                E.NormalizeElement(cycDup)
                local cycCopy = deepCopyLocal(cycDup)
                local csOrig = E.NormalizeAuraSounds(cycDup)
                local csCopy = E.NormalizeAuraSounds(cycCopy)
                assert(csOrig[355].added == "Bell" and csOrig[344].added == "Horn"
                    and csCopy[355].added == "Bell" and csCopy[344].added == "Horn",
                    "Astra R14 #3: 2-cycle swap duplicate must preserve {355=Bell, 344=Horn} on both copies")
                -- Sequential remap composition before NormalizeAuraSounds (344->355, 355->377 then 344->400, 355->500)
                E.ResolveTrackedSpellID = function(id)
                    if id == 344 then return 355 end
                    if id == 355 then return 377 end
                    return id
                end
                local seqEl = {
                    id = "r15_seq", mode = "tracked", spells = { 344, 355 },
                    auraSounds = { [344] = { added = "Bell" }, [355] = { added = "Horn" } },
                    healthTint = { missing = {} },
                }
                E.NormalizeElement(seqEl)
                E.ResolveTrackedSpellID = function(id)
                    if id == 355 then return 500 end
                    return id
                end
                E.NormalizeElement(seqEl)
                local seqSnd = E.NormalizeAuraSounds(seqEl)
                assert(seqSnd and seqSnd[500] and seqSnd[500].added == "Bell"
                    and seqSnd[377] and seqSnd[377].added == "Horn",
                    "Opus R14 Nit: sequential remap composition must produce {500=Bell, 377=Horn}")
                -- Replacing auraSounds table externally discards stale _pendingSoundRemap!
                E.ResolveTrackedSpellID = function(id)
                    if id == 344 then return 355 end
                    if id == 355 then return 377 end
                    return id
                end
                local repEl = {
                    id = "r15_rep", mode = "tracked", spells = { 344, 355 },
                    auraSounds = { [344] = { added = "OldBell" }, [355] = { added = "OldHorn" } },
                    healthTint = { missing = {} },
                }
                E.NormalizeElement(repEl)
                repEl.auraSounds = { [355] = { added = "Fresh355" }, [377] = { added = "Fresh377" } }
                local repSnd = E.NormalizeAuraSounds(repEl)
                assert(repSnd[355] and repSnd[355].added == "Fresh355"
                    and repSnd[377] and repSnd[377].added == "Fresh377",
                    "replacing element.auraSounds must discard stale _pendingSoundRemap")
            end

            -- 4. Astra R14 #4: Removing 355 from {355->344, 377->355} with auraSounds={355=Bell} drops Bell (never transfers to 377)!
            do
                E.ResolveTrackedSpellID = function(id)
                    if id == 344 then return 355 end
                    if id == 355 then return 377 end
                    return id
                end
                local a4El = {
                    id = "r15_a4_drop", mode = "tracked", spells = { 355, 377 },
                    sourceSpells = { [355] = 344, [377] = 355 },
                    auraSounds = { [355] = { added = "Bell" } },
                    healthTint = { missing = {} },
                }
                addTrackedFn(fakeCtx, a4El)
                fakeCtx._trackedMapViews[a4El][355] = nil
                capturedManualCommit()
                assert(#a4El.spells == 1 and a4El.spells[1] == 377
                    and (a4El.auraSounds == nil or a4El.auraSounds[377] == nil),
                    "Astra R14 #4: removing 355 must drop its sound rather than transferring it to 377->355")
            end

            -- 5. Astra R14 #5 + Opus Nit: Adding 102->300 to {344->300} with auraSounds={300=Bell} keeps Bell on 344!
            do
                E.ResolveTrackedSpellID = function(id) return id == 102 and 300 or id end
                local a5El = {
                    id = "r15_a5_steal", mode = "tracked", spells = { 344 },
                    sourceSpells = { [344] = 300 },
                    auraSounds = { [300] = { added = "Bell" } },
                    healthTint = { missing = {} },
                }
                addTrackedFn(fakeCtx, a5El)
                fakeCtx._trackedMapViews[a5El][102] = true
                capturedManualCommit()
                assert(a5El.auraSounds and a5El.auraSounds[344] and a5El.auraSounds[344].added == "Bell"
                    and a5El.auraSounds[300] == nil,
                    "Astra R14 #5: adding 102->300 must NOT steal origin-keyed sound 300 from 344->300")
                -- Opus Nit: exact-key override {344=Direct, 300=Origin} keeps Direct on 344!
                local exactEl = {
                    id = "r15_exact_snd", mode = "tracked", spells = { 344 },
                    sourceSpells = { [344] = 300 },
                    auraSounds = { [344] = { added = "Direct" }, [300] = { added = "Origin" } },
                    healthTint = { missing = {} },
                }
                addTrackedFn(fakeCtx, exactEl)
                fakeCtx._trackedMapViews[exactEl][777] = true
                capturedManualCommit()
                assert(exactEl.auraSounds and exactEl.auraSounds[344] and exactEl.auraSounds[344].added == "Direct",
                    "Opus R14 Nit: editor exact-key sound 344 must win over origin key 300")
            end

            -- 6. Astra R14 #6: Browse toggle(344) ON when {344->300, 355->400} under 300->355, 500->344
            --    relocates squatter 344->300 to 300 (preserving overrides/sounds) and tracks 344!
            do
                E.ResolveTrackedSpellID = function(id)
                    if id == 300 then return 355 end
                    if id == 500 then return 344 end
                    return id
                end
                local a6El = {
                    id = "r15_a6_squat", mode = "tracked", spells = { 344, 355 },
                    sourceSpells = { [344] = 300, [355] = 400 },
                    onlyMineSpells = { [344] = true, [355] = false },
                    auraSounds = { [344] = { added = "SqBell" } },
                    healthTint = { missing = { [344] = true } },
                }
                addTrackedFn(fakeCtx, a6El)
                assert(capturedBrowseIsSelected(344) == false,
                    "precondition: squatter 344->300 must not mark 344 selected under 300->355")
                capturedBrowseToggle(344)
                assert(capturedBrowseIsSelected(344) == true and #a6El.spells == 3
                    and a6El.onlyMineSpells[300] == true and a6El.onlyMineSpells[355] == false
                    and a6El.healthTint.missing[300] == true
                    and a6El.auraSounds and a6El.auraSounds[300] and a6El.auraSounds[300].added == "SqBell",
                    "Astra R14 #6: Browse toggle(344) ON must relocate squatter 344->300 to 300 and track 344")
                E.NormalizeElement(a6El)
                capturedManualCommit()
                assert(capturedBrowseIsSelected(344) == true and #a6El.spells == 3,
                    "Astra R14 #6: relocated squatter + new 344 must survive NormalizeElement and RebaseTrackedSpells")
            end

            -- 6b. Astra R15 #2-#6, Astra R15 Standards, & Opus R15 Notes #1-#3:
            do
                -- Astra R15 #2 (Browse sound drop + anti-steal) & Opus R15 Note #1 (manual removedOrigins drop):
                E.ResolveTrackedSpellID = function(id)
                    if id == 344 then return 355 end
                    if id == 355 then return 377 end
                    return id
                end
                local bDropEl = {
                    id = "r16_bdrop", mode = "tracked", spells = { 355, 377 },
                    sourceSpells = { [355] = 344, [377] = 355 },
                    auraSounds = { [355] = { added = "Bell" } },
                    healthTint = { missing = {} },
                }
                addTrackedFn(fakeCtx, bDropEl)
                capturedBrowseToggle(344) -- removes 355<-344 via Browse!
                E.NormalizeAuraSounds(bDropEl)
                assert(#bDropEl.spells == 1 and bDropEl.spells[1] == 377
                    and (bDropEl.auraSounds == nil or bDropEl.auraSounds[377] == nil),
                    "Astra R15 #2: Browse removing origin 344 must DROP Bell instead of transferring it to 377")

                E.ResolveTrackedSpellID = function(id) return id == 102 and 300 or id end
                for _, adds in ipairs({ "onToggle", "onAdd" }) do
                    local bStealEl = {
                        id = "r16_bsteal_" .. adds, mode = "tracked", spells = { 344 },
                        sourceSpells = { [344] = 300 },
                        auraSounds = { [300] = { added = "Bell" } },
                        healthTint = { missing = {} },
                    }
                    addTrackedFn(fakeCtx, bStealEl)
                    local browseAdds = adds == "onAdd" and capturedBrowseAdd or capturedBrowseToggle
                    browseAdds(102) -- adds 102->300 via Browse!
                    E.NormalizeAuraSounds(bStealEl)
                    assert(bStealEl.auraSounds and bStealEl.auraSounds[344] and bStealEl.auraSounds[344].added == "Bell"
                        and bStealEl.auraSounds[300] == nil,
                        "Astra R15 #2: Browse adding 102->300 (" .. adds .. ") must NOT steal Bell from 344<-300")
                end

                -- Opus R15 Note #1: manual removal of 344<-300 with sound keyed by origin 300 drops sound when 300->355!
                E.ResolveTrackedSpellID = function(id) return id == 300 and 355 or id end
                local opN1El = {
                    id = "r16_opn1", mode = "tracked", spells = { 344, 355 },
                    sourceSpells = { [344] = 300, [355] = 400 },
                    auraSounds = { [300] = { added = "X" } },
                    healthTint = { missing = {} },
                }
                addTrackedFn(fakeCtx, opN1El)
                fakeCtx._trackedMapViews[opN1El][344] = nil
                capturedManualCommit()
                assert(#opN1El.spells == 1 and opN1El.spells[1] == 355
                    and (opN1El.auraSounds == nil or opN1El.auraSounds[355] == nil),
                    "Opus R15 Note #1: manual removal of 344<-300 must drop origin-keyed sound 300 instead of moving to 355")

                -- Opus R16 #3: Single manual commit removing 344<-300 AND re-adding raw 300 preserves sound 300!
                E.ResolveTrackedSpellID = function(id) return id end
                local opR16El = {
                    id = "r17_opr16_readd", mode = "tracked", spells = { 344 },
                    sourceSpells = { [344] = 300 },
                    auraSounds = { [300] = { added = "Keep300" } },
                    healthTint = { missing = {} },
                }
                addTrackedFn(fakeCtx, opR16El)
                fakeCtx._trackedMapViews[opR16El][344] = nil
                fakeCtx._trackedMapViews[opR16El][300] = true
                capturedManualCommit()
                assert(#opR16El.spells == 1 and opR16El.spells[1] == 300
                    and opR16El.auraSounds and opR16El.auraSounds[300] and opR16El.auraSounds[300].added == "Keep300",
                    "Opus R16 #3: removing 344<-300 while adding raw 300 in one commit must preserve sound 300")

                -- Astra R15 #3 & Astra R16 Standards: Fast-path AND slow-path onlyMineSpells rebuild must protect active stored IDs!
                E.ResolveTrackedSpellID = function(id)
                    if id == 344 then return 355 end
                    if id == 355 then return 377 end
                    if id == 999 then return 888 end
                    return id
                end
                local omEl = {
                    id = "r16_om", mode = "tracked", spells = { 355, 377 },
                    sourceSpells = { [355] = 344, [377] = 355 },
                    onlyMineSpells = { [355] = true, [999] = true },
                    healthTint = { missing = {} },
                }
                E.NormalizeElement(omEl)
                assert(omEl.onlyMineSpells[355] == true and omEl.onlyMineSpells[888] == true
                    and omEl.onlyMineSpells[377] == nil and omEl.onlyMineSpells[999] == nil,
                    "Astra R15 #3: fast-path onlyMineSpells rebuild must keep active [355]=true and remap stale 999->888")
                local omSlowEl = {
                    id = "r17_om_slow", mode = "tracked", spells = { 344 },
                    onlyMineSpells = { [355] = true },
                    healthTint = { missing = {} },
                }
                E.NormalizeElement(omSlowEl)
                assert(omSlowEl.spells[1] == 355 and omSlowEl.onlyMineSpells[355] == true and omSlowEl.onlyMineSpells[377] == nil,
                    "Astra R16 Standards: slow-path ResolveOnlyMineKey must keep override on active stored 355 instead of jumping to 377")

                -- Astra R15 #4, Opus R16 #2 (M11), & Astra R16 #3: Exact & pre-rebase direct sound precedence
                -- must be deterministic even when alias key iterates BEFORE direct key (301 iterates before 344 in LuaJIT)!
                for _, aliasID in ipairs({ 300, 301 }) do
                    E.ResolveTrackedSpellID = function(id) return id == aliasID and 344 or id end
                    for trial = 1, 4 do
                        local ordEl = {
                            id = "r17_ord_" .. aliasID .. "_" .. trial, mode = "tracked", spells = { aliasID },
                            auraSounds = (trial % 2 == 0)
                                and { [aliasID] = { added = "Alias" }, [344] = { added = "Direct" } }
                                or { [344] = { added = "Direct" }, [aliasID] = { added = "Alias" } },
                            healthTint = { missing = {} },
                        }
                        E.NormalizeElement(ordEl)
                        addTrackedFn(fakeCtx, ordEl)
                        fakeCtx._trackedMapViews[ordEl][777] = true
                        capturedManualCommit()
                        assert(ordEl.auraSounds and ordEl.auraSounds[344] and ordEl.auraSounds[344].added == "Direct",
                            "Opus R16 #2 (M11): editor manual edit must deterministically retain Direct over Alias (alias="
                                .. aliasID .. " trial=" .. trial .. ")")
                    end
                    -- Astra R16 #3: Pending remap aliasID->344, then catalog changes aliasID->355 before manual add 777!
                    for trial = 1, 4 do
                        E.ResolveTrackedSpellID = function(id) return id == aliasID and 344 or id end
                        local catChEl = {
                            id = "r17_catch_" .. aliasID .. "_" .. trial, mode = "tracked", spells = { aliasID },
                            auraSounds = (trial % 2 == 0)
                                and { [aliasID] = { added = "Alias" }, [344] = { added = "Direct" } }
                                or { [344] = { added = "Direct" }, [aliasID] = { added = "Alias" } },
                            healthTint = { missing = {} },
                        }
                        E.NormalizeElement(catChEl) -- leaves pending remap aliasID -> 344
                        E.ResolveTrackedSpellID = function(id) return id == aliasID and 355 or id end
                        addTrackedFn(fakeCtx, catChEl)
                        fakeCtx._trackedMapViews[catChEl][777] = true
                        capturedManualCommit()
                        assert(catChEl.auraSounds and catChEl.auraSounds[355] and catChEl.auraSounds[355].added == "Direct",
                            "Astra R16 #3: manual edit after pending remap + catalog change must deterministically retain Direct over Alias (alias="
                                .. aliasID .. " trial=" .. trial .. ")")
                    end
                    -- Opus R15 M15: E.NormalizeAuraSounds exact-key precedence (Direct wins over Alias for 300 & 301!)
                    for trial = 1, 4 do
                        local m15El = {
                            id = "r17_m15_" .. aliasID .. "_" .. trial, mode = "tracked", spells = { 344 },
                            sourceSpells = { [344] = aliasID },
                            auraSounds = (trial % 2 == 0)
                                and { [aliasID] = { added = "Alias" }, [344] = { added = "Direct" } }
                                or { [344] = { added = "Direct" }, [aliasID] = { added = "Alias" } },
                        }
                        local resM15 = E.NormalizeAuraSounds(m15El)
                        assert(resM15 and resM15[344] and resM15[344].added == "Direct",
                            "Opus R15 M15: E.NormalizeAuraSounds must deterministically prefer exact key 344 over alias " .. aliasID)
                    end
                end

                -- Astra R15 #5: Chained Browse relocation when origin is occupied!
                --   {300<-102, 344<-300, 355<-400} under {102->300, 300->355}: toggle 344 ON!
                E.ResolveTrackedSpellID = function(id)
                    if id == 102 then return 300 end
                    if id == 300 then return 355 end
                    return id
                end
                local chRelocEl = {
                    id = "r16_chreloc", mode = "tracked", spells = { 300, 344, 355 },
                    sourceSpells = { [300] = 102, [344] = 300, [355] = 400 },
                    onlyMineSpells = { [300] = true, [344] = false },
                    auraSounds = { [300] = { added = "S102" }, [344] = { added = "S300" } },
                    healthTint = { missing = { [300] = true, [344] = true } },
                }
                addTrackedFn(fakeCtx, chRelocEl)
                assert(capturedBrowseIsSelected(344) == false,
                    "precondition Astra R15 #5: 344 must be reported unselected before toggle")
                capturedBrowseToggle(344)
                assert(capturedBrowseIsSelected(344) == true and #chRelocEl.spells == 4
                    and chRelocEl.onlyMineSpells[102] == true and chRelocEl.onlyMineSpells[300] == false
                    and chRelocEl.auraSounds[102].added == "S102" and chRelocEl.auraSounds[300].added == "S300"
                    and chRelocEl.healthTint.missing[102] == true and chRelocEl.healthTint.missing[300] == true,
                    "Astra R15 #5: chained Browse relocation must free 344, shift 344->300 and 300->102 with overrides/sounds")
                E.NormalizeElement(chRelocEl)
                capturedManualCommit()
                assert(capturedBrowseIsSelected(344) == true and #chRelocEl.spells == 4,
                    "Astra R15 #5: chained relocation must survive NormalizeElement and RebaseTrackedSpells")

                -- Opus R15 Note #2 & Astra R16 #4: When BOTH resolvedID (300<-70) and raw spellID (102<-50) are
                -- occupied, toggling 102 ON MUST relocate squatter 102<-50 to 50 and select 102 WITHOUT splitting 300<-70!
                E.ResolveTrackedSpellID = function(id)
                    if id == 50 then return 60 end
                    if id == 70 then return 80 end
                    if id == 102 then return 300 end
                    return id
                end
                local opN2El = {
                    id = "r16_opn2", mode = "tracked", spells = { 60, 80, 102, 300 },
                    sourceSpells = { [102] = 50, [300] = 70 },
                    onlyMineSpells = { [102] = false, [300] = true },
                    healthTint = { missing = { [102] = true, [300] = true } },
                }
                addTrackedFn(fakeCtx, opN2El)
                assert(capturedBrowseIsSelected(102) == false,
                    "precondition Astra R16 #4: 102 must be unselected before toggle")
                capturedBrowseToggle(102)
                assert(capturedBrowseIsSelected(102) == true and #opN2El.spells == 5
                    and opN2El.sourceSpells and opN2El.sourceSpells[300] == 70 and opN2El.sourceSpells[102] == nil
                    and opN2El.onlyMineSpells[50] == false and opN2El.healthTint.missing[50] == true
                    and opN2El.onlyMineSpells[300] == true and opN2El.onlyMineSpells[70] == nil,
                    "Opus R15 Note #2 & Astra R16 #4: toggling 102 must relocate 102<-50 to 50, select 102, and preserve 300<-70")
                E.NormalizeElement(opN2El)
                capturedManualCommit()
                assert(capturedBrowseIsSelected(102) == true and capturedBrowseIsSelected(50) == true
                    and opN2El.sourceSpells and opN2El.sourceSpells[300] == 70
                    and opN2El.onlyMineSpells[300] == true and opN2El.onlyMineSpells[70] == nil,
                    "Astra R16 #4: raw-slot relocation must keep 102 selected and 300<-70 untouched across NormalizeElement and RebaseTrackedSpells")
                -- Distinct-origin target (60<-55) keeps all 5 entries across NormalizeElement & RebaseTrackedSpells:
                local opN2DistEl = {
                    id = "r17_opn2_dist", mode = "tracked", spells = { 60, 80, 102, 300 },
                    sourceSpells = { [60] = 55, [102] = 50, [300] = 70 },
                    onlyMineSpells = { [102] = false, [300] = true },
                    healthTint = { missing = { [102] = true, [300] = true } },
                }
                addTrackedFn(fakeCtx, opN2DistEl)
                assert(capturedBrowseIsSelected(102) == false, "precondition Astra R16 #4 (distinct)")
                capturedBrowseToggle(102)
                E.NormalizeElement(opN2DistEl)
                capturedManualCommit()
                assert(capturedBrowseIsSelected(102) == true and #opN2DistEl.spells == 5
                    and opN2DistEl.onlyMineSpells[50] == false and opN2DistEl.healthTint.missing[50] == true
                    and opN2DistEl.sourceSpells and opN2DistEl.sourceSpells[300] == 70,
                    "Astra R16 #4: raw-slot relocation with distinct-origin 60<-55 must preserve all 5 entries & overrides")

                -- Astra R15 #6 & Opus R15 M9: Duplicating then replacing auraSounds MUST discard stale remap,
                -- AND replacing auraSounds before a second NormalizeElement MUST discard stale remap (kills M9)!
                E.ResolveTrackedSpellID = function(id)
                    if id == 344 then return 355 end
                    if id == 355 then return 377 end
                    return id
                end
                local dupOrig6 = {
                    id = "r16_dup6", mode = "tracked", spells = { 344, 355 },
                    auraSounds = { [344] = { added = "OldBell" }, [355] = { added = "OldHorn" } },
                    healthTint = { missing = {} },
                }
                E.NormalizeElement(dupOrig6)
                local dupCopy6 = deepCopyLocal(dupOrig6) -- mirrors AD.DuplicateDisplay DeepCopy (no weak-table target!)
                dupCopy6.auraSounds = { [355] = { added = "Fresh355" }, [377] = { added = "Fresh377" } }
                local dupSnd6 = E.NormalizeAuraSounds(dupCopy6)
                assert(dupSnd6 and dupSnd6[355] and dupSnd6[355].added == "Fresh355"
                    and dupSnd6[377] and dupSnd6[377].added == "Fresh377",
                    "Astra R15 #6: replacing auraSounds on a DeepCopy duplicate must discard stale _pendingSoundRemap")

                -- Opus R15 M9: normalize -> replace auraSounds -> change catalog -> normalize again -> reconcile!
                local m9El = {
                    id = "r16_m9", mode = "tracked", spells = { 344, 355 },
                    auraSounds = { [344] = { added = "Old344" }, [355] = { added = "Old355" } },
                    healthTint = { missing = {} },
                }
                E.NormalizeElement(m9El)
                m9El.auraSounds = { [355] = { added = "New355" }, [377] = { added = "New377" } }
                E.ResolveTrackedSpellID = function(id)
                    if id == 355 then return 500 end
                    return id
                end
                E.NormalizeElement(m9El)
                local m9Snd = E.NormalizeAuraSounds(m9El)
                assert(m9Snd and m9Snd[500] and m9Snd[500].added == "New355"
                    and m9Snd[377] and m9Snd[377].added == "New377",
                    "Opus R15 M9: replacing auraSounds before second NormalizeElement must discard prior stale remap")

                -- Astra R15 Standards: unchanged stored 355 with origin 344 resolving to 500 stays on 0-alloc fast path!
                E.ResolveTrackedSpellID = function(id)
                    if id == 344 then return 500 end
                    return id
                end
                local fastDiffOrigEl = {
                    id = "r16_fast_diff_orig", mode = "tracked", spells = { 355 },
                    sourceSpells = { [355] = 344 },
                    duration = { show = true, fontSize = 9, anchor = "CENTER", offsetX = 0, offsetY = 0, color = { 1, 1, 1, 1 } },
                    stack = { show = true, fontSize = 9, anchor = "BOTTOMRIGHT", offsetX = -1, offsetY = 1, color = { 1, 1, 1, 1 } },
                    border = { thickness = 2 },
                    auraType = "HARMFUL",
                    displayType = "healthTint",
                    applyToRoles = "all",
                    dispelBorderMode = "debuffs",
                }
                for _ = 1, 100 do
                    E.NormalizeElement(fastDiffOrigEl) -- warm traces before measuring (Opus R17 #3)
                end
                local minBytesPerCall = math.huge
                for _ = 1, 3 do
                    collectgarbage("collect")
                    collectgarbage("stop")
                    local memBefore = collectgarbage("count")
                    for _ = 1, 500 do
                        E.NormalizeElement(fastDiffOrigEl)
                    end
                    local memAfter = collectgarbage("count")
                    collectgarbage("restart")
                    local bpc = (memAfter - memBefore) * 1024 / 500
                    if bpc < minBytesPerCall then minBytesPerCall = bpc end
                end
                assert(minBytesPerCall < 16,
                    ("Astra R15 Standards: unchanged stored 355 with origin 344->500 must stay on 0-alloc fast path (got %.1f B/call)"):format(
                        minBytesPerCall))

                -- Astra R17 #3 (High): Composed sound remaps (300=Alias, 344=Direct -> normalize 300->344 ->
                -- normalize 344->355 before consumption) MUST preserve Direct (rank 1) over Alias (rank 2)
                -- deterministically across BOTH NormalizeAuraSounds and RebaseTrackedSpells regardless of hash order!
                for variant = 1, 6 do
                    local function buildComposedEl(idSuffix)
                        local snd = {}
                        if variant % 2 == 1 then
                            snd[300] = { added = "Alias" }
                            snd[344] = { added = "Direct" }
                        else
                            snd[344] = { added = "Direct" }
                            snd[300] = { added = "Alias" }
                        end
                        -- Perturb hash table sizing across variants to eliminate hash-order luck
                        for pad = 1, variant * 7 do
                            snd[9000 + pad] = { added = "Pad" .. pad }
                        end
                        return {
                            id = "r18_comp_" .. idSuffix .. "_" .. variant,
                            mode = "tracked",
                            spells = { 300, 344 },
                            auraSounds = snd,
                            healthTint = { missing = {} },
                        }
                    end
                    -- (a) NormalizeAuraSounds path
                    E.ResolveTrackedSpellID = function(id)
                        if id == 300 then return 344 end
                        return id
                    end
                    local cNorm = buildComposedEl("norm")
                    E.NormalizeElement(cNorm)
                    E.ResolveTrackedSpellID = function(id)
                        if id == 300 or id == 344 then return 355 end
                        return id
                    end
                    E.NormalizeElement(cNorm)
                    local resNorm = E.NormalizeAuraSounds(cNorm)
                    assert(resNorm and resNorm[355] and resNorm[355].added == "Direct",
                        "Astra R17 #3 (NormalizeAuraSounds, variant " .. variant .. "): Direct 344 must beat older remapped 300, got "
                            .. tostring(resNorm and resNorm[355] and resNorm[355].added))
                    -- (b) RebaseTrackedSpells path
                    E.ResolveTrackedSpellID = function(id)
                        if id == 300 then return 344 end
                        return id
                    end
                    local cReb = buildComposedEl("reb")
                    E.NormalizeElement(cReb)
                    E.ResolveTrackedSpellID = function(id)
                        if id == 300 or id == 344 then return 355 end
                        return id
                    end
                    E.NormalizeElement(cReb)
                    addTrackedFn(fakeCtx, cReb)
                    capturedManualCommit()
                    assert(cReb.auraSounds and cReb.auraSounds[355] and cReb.auraSounds[355].added == "Direct",
                        "Astra R17 #3 (RebaseTrackedSpells, variant " .. variant .. "): Direct 344 must beat older remapped 300, got "
                            .. tostring(cReb.auraSounds and cReb.auraSounds[355] and cReb.auraSounds[355].added))
                end
                -- Opus R18 #2: Per-hop rank increment (+1 per hop) with spells={300} ONLY (so 344 is NOT in step-1 spells!)
                for variant = 1, 12 do
                    local function buildHop(sfx)
                        local snd = {}
                        if variant % 2 == 1 then
                            snd[300] = { added = "Alias" }; snd[344] = { added = "Direct" }
                        else
                            snd[344] = { added = "Direct" }; snd[300] = { added = "Alias" }
                        end
                        for pad = 1, variant * 5 do snd[9000 + pad] = { added = "Pad" } end
                        return { id = "r19_hop_" .. sfx .. variant, mode = "tracked", spells = { 300 },
                            auraSounds = snd, healthTint = { missing = {} } }
                    end
                    local mapA = function(id) if id == 300 then return 344 end return id end
                    local mapB = function(id) if id == 300 or id == 344 then return 355 end return id end
                    E.ResolveTrackedSpellID = mapA; local hopN = buildHop("n"); E.NormalizeElement(hopN)
                    E.ResolveTrackedSpellID = mapB; E.NormalizeElement(hopN)
                    local hopRes = E.NormalizeAuraSounds(hopN)
                    assert(hopRes and hopRes[355] and hopRes[355].added == "Direct",
                        "Opus R18 #2 (NormalizeAuraSounds hop rank, variant " .. variant .. "): Direct 344 must beat 2-hop 300")
                    E.ResolveTrackedSpellID = mapA; local hopM = buildHop("r"); E.NormalizeElement(hopM)
                    E.ResolveTrackedSpellID = mapB; E.NormalizeElement(hopM)
                    addTrackedFn(fakeCtx, hopM); capturedManualCommit()
                    assert(hopM.auraSounds and hopM.auraSounds[355] and hopM.auraSounds[355].added == "Direct",
                        "Opus R18 #2 (RebaseTrackedSpells hop rank, variant " .. variant .. "): Direct 344 must beat 2-hop 300")
                end
                -- Astra R18 #4 (High): Pure removal of 377 after 344->355 & 355->377 MUST NOT transfer 377's Horn onto retained 355!
                E.ResolveTrackedSpellID = function(id)
                    if id == 344 then return 355 end
                    if id == 355 then return 377 end
                    return id
                end
                local pureDelEl = {
                    id = "r19_pure_del", mode = "tracked", spells = { 344, 355 },
                    auraSounds = { [344] = { added = "Bell" }, [355] = { added = "Horn" } },
                    healthTint = { missing = {} },
                }
                E.NormalizeElement(pureDelEl) -- spells={355,377}, pendingRemap={344->355, 355->377}
                E.ResolveTrackedSpellID = function(id) return id end
                addTrackedFn(fakeCtx, pureDelEl)
                capturedMapView[377] = nil -- delete ONLY 377!
                capturedManualCommit()
                assert(pureDelEl.auraSounds and pureDelEl.auraSounds[355] and pureDelEl.auraSounds[355].added == "Bell"
                    and pureDelEl.auraSounds[377] == nil,
                    "Astra R18 #4: deleting 377 after 344->355 & 355->377 must preserve Bell on retained 355, got "
                        .. tostring(pureDelEl.auraSounds and pureDelEl.auraSounds[355] and pureDelEl.auraSounds[355].added))
                -- Astra R18 #5 (Medium): Unknown origin 300 + 344->355 must pick Direct 344 in BOTH runtime & manual edit!
                for variant = 1, 6 do
                    local function buildOrigEl(sfx)
                        local snd = {}
                        if variant % 2 == 1 then
                            snd[300] = { added = "Orig300" }; snd[344] = { added = "Direct344" }
                        else
                            snd[344] = { added = "Direct344" }; snd[300] = { added = "Orig300" }
                        end
                        for pad = 1, variant * 7 do snd[8000 + pad] = { added = "P" .. pad } end
                        return {
                            id = "r19_orig_" .. sfx .. variant, mode = "tracked",
                            spells = { 344 }, sourceSpells = { [344] = 300 },
                            auraSounds = snd, healthTint = { missing = {} },
                        }
                    end
                    E.ResolveTrackedSpellID = function(id) if id == 344 then return 355 end return id end
                    local oNorm = buildOrigEl("n"); E.NormalizeElement(oNorm)
                    local oNormRes = E.NormalizeAuraSounds(oNorm)
                    assert(oNormRes and oNormRes[355] and oNormRes[355].added == "Direct344",
                        "Astra R18 #5 (runtime): Direct344 must beat older origin 300")
                    local oEd = buildOrigEl("e"); E.NormalizeElement(oEd)
                    addTrackedFn(fakeCtx, oEd)
                    capturedMapView[777] = true
                    capturedManualCommit()
                    assert(oEd.auraSounds and oEd.auraSounds[355] and oEd.auraSounds[355].added == "Direct344",
                        "Astra R18 #5 (editor): Direct344 must beat older origin 300 when adding unrelated 777, got "
                            .. tostring(oEd.auraSounds and oEd.auraSounds[355] and oEd.auraSounds[355].added))
                end
                -- Astra R18 #6 & Opus R18 #4: Equal-rank collisions are 100% deterministic (lower keyID wins) across
                -- onlyMineSpells, NormalizeAuraSounds, and RebaseTrackedSpells regardless of hash table layout!
                E.ResolveTrackedSpellID = function(id) if id == 300 or id == 344 then return 355 end return id end
                for variant = 1, 10 do
                    local sndA, omA = {}, {}
                    if variant % 2 == 1 then
                        sndA[300] = { added = "Low300" }; sndA[344] = { added = "High344" }
                        omA[300] = true; omA[344] = false
                    else
                        sndA[344] = { added = "High344" }; sndA[300] = { added = "Low300" }
                        omA[344] = false; omA[300] = true
                    end
                    for pad = 1, variant * 11 do
                        sndA[7000 + pad] = { added = "X" }
                        omA[7000 + pad] = false
                    end
                    local eqN = { id = "r19_eqn_" .. variant, mode = "tracked", spells = { 300, 344 },
                        auraSounds = deepCopyLocal(sndA), onlyMineSpells = deepCopyLocal(omA), healthTint = { missing = {} } }
                    E.NormalizeElement(eqN)
                    assert(eqN.onlyMineSpells[355] == true,
                        "Astra R18 #6 (onlyMineSpells): equal-rank collision must deterministically pick lower keyID 300")
                    local eqRes = E.NormalizeAuraSounds(eqN)
                    assert(eqRes and eqRes[355] and eqRes[355].added == "Low300",
                        "Astra R18 #6 (NormalizeAuraSounds): equal-rank collision must deterministically pick lower keyID 300")
                    local eqE = { id = "r19_eqe_" .. variant, mode = "tracked", spells = { 300, 344 },
                        auraSounds = deepCopyLocal(sndA), healthTint = { missing = {} } }
                    E.NormalizeElement(eqE)
                    addTrackedFn(fakeCtx, eqE)
                    capturedManualCommit()
                    assert(eqE.auraSounds and eqE.auraSounds[355] and eqE.auraSounds[355].added == "Low300",
                        "Astra R18 #6 (RebaseTrackedSpells): equal-rank collision must deterministically pick lower keyID 300")
                end
                -- Astra R18 #1 & #2 (High — Secret guards, instrumented via SecretSentinel.LoadInstrumented):
                -- (1) prevOrigList containing a secret sentinel during onlyMineSpells rebuild must NOT throw!
                -- (2) Secret origin in element.sourceSpells during GetTrackedSpellAliasSources & SyncTrackedSpellAliases must NOT throw!
                do
                    local secNS = { Helpers = { IsSecretValue = IsSecretValue } }
                    assert(SecretSentinel.LoadInstrumented("core/aura_elements.lua"))("QUI", secNS)
                    local secE = secNS.AuraElements
                    secE.ResolveTrackedSpellID = function(id)
                        if not IsSecretValue(id) and id == 344 then return 355 end
                        return id
                    end
                    local secPrevEl = {
                        id = "r19_sec_prev", mode = "tracked",
                        spells = { SecretSentinel.MakeSecretSentinel("secSpell"), 344 },
                        onlyMineSpells = { [344] = false, [355] = true },
                        healthTint = { missing = {} },
                    }
                    local okSec1, errSec1 = pcall(secE.NormalizeElement, secPrevEl)
                    assert(okSec1 and secPrevEl.onlyMineSpells[355] == false,
                        "Astra R18 #1: secret in prevOrigList during onlyMineSpells rebuild must not throw: " .. tostring(errSec1))
                    -- (2) Secret origin in sourceSpells during GetTrackedSpellAliasSources & SyncTrackedSpellAliases!
                    local secOrigEl = {
                        id = "r19_sec_orig", mode = "tracked",
                        spells = { 344 }, sourceSpells = { [344] = 300 },
                        healthTint = { missing = {} },
                    }
                    secE.NormalizeElement(secOrigEl) -- seeds aliasSourcesByElement[secOrigEl][355]
                    secOrigEl.sourceSpells[355] = SecretSentinel.MakeSecretSentinel("secOrigin")
                    local okSec2a, resSec2a = pcall(secE.GetTrackedSpellAliasSources, secOrigEl, 355)
                    assert(okSec2a and resSec2a == nil,
                        "Astra R18 #2: secret origin in GetTrackedSpellAliasSources must not throw: " .. tostring(resSec2a))
                    local okSec2b, errSec2b = pcall(secE.SyncTrackedSpellAliases,
                        secOrigEl, { [355] = SecretSentinel.MakeSecretSentinel("secPrevOrig") }, { [355] = 366 }, { [366] = 300 })
                    assert(okSec2b,
                        "Astra R18 #2: secret prevOrig in SyncTrackedSpellAliases must not throw: " .. tostring(errSec2b))
                    -- Opus R19 #4 (M2c): secret spellID passed to PruneTrackedSpellAliases must not throw!
                    local okSec2c, errSec2c = pcall(secE.PruneTrackedSpellAliases, secOrigEl, SecretSentinel.MakeSecretSentinel("secPrune"))
                    assert(okSec2c, "Opus R19 #4: secret spellID in PruneTrackedSpellAliases must not throw: " .. tostring(errSec2c))
                end

                -- R20 (Astra R19 Spec #3 + Opus R19 #2/#3 + Astra R19 Standards #3):
                do
                    -- (1) Astra R19 Spec #3: Untracked exact final sound key 355="Direct" beats alias 344="Alias"
                    --     under 344->355->377 in BOTH runtime AND editor (adding unrelated 999)!
                    E.ResolveTrackedSpellID = function(id)
                        if id == 344 then return 355 end
                        if id == 355 then return 377 end
                        return id
                    end
                    local exRun = { id = "r20_ex_run", mode = "tracked", spells = { 344 },
                        auraSounds = { [344] = { added = "Alias" }, [355] = { added = "Direct" } },
                        healthTint = { missing = {} } }
                    E.NormalizeElement(exRun)
                    local exRunRes = E.NormalizeAuraSounds(exRun)
                    assert(exRunRes and exRunRes[355] and exRunRes[355].added == "Direct",
                        "precondition Astra R19 #3 (runtime): 355=Direct wins under 344->355->377")
                    local exEd = { id = "r20_ex_ed", mode = "tracked", spells = { 344 },
                        auraSounds = { [344] = { added = "Alias" }, [355] = { added = "Direct" } },
                        healthTint = { missing = {} } }
                    addTrackedFn(fakeCtx, exEd)
                    capturedMapView[999] = true
                    capturedManualCommit()
                    assert(exEd.auraSounds and exEd.auraSounds[355] and exEd.auraSounds[355].added == "Direct",
                        "Astra R19 Spec #3 (editor): exact final sound key 355=Direct must beat 344=Alias when adding 999 (got "
                            .. tostring(exEd.auraSounds and exEd.auraSounds[355] and exEd.auraSounds[355].added) .. ")")

                    -- (2) Opus R19 #2 (M13): spells={344,355}, 344->355, sounds={344=A, 355=B}, editor commit without
                    --     prior runtime normalize MUST keep 355=B (tier 4 beats tier 3)!
                    E.ResolveTrackedSpellID = function(id) return id == 344 and 355 or id end
                    for variant = 1, 6 do
                        local sM13 = {}
                        if variant % 2 == 1 then
                            sM13[344] = { added = "A" }; sM13[355] = { added = "B" }
                        else
                            sM13[355] = { added = "B" }; sM13[344] = { added = "A" }
                        end
                        for pad = 1, variant * 7 do sM13[8000 + pad] = { added = "P" } end
                        local m13Ed = { id = "r20_m13_" .. variant, mode = "tracked", spells = { 344, 355 },
                            auraSounds = sM13, healthTint = { missing = {} } }
                        addTrackedFn(fakeCtx, m13Ed)
                        capturedManualCommit()
                        assert(m13Ed.auraSounds and m13Ed.auraSounds[355] and m13Ed.auraSounds[355].added == "B",
                            "Opus R19 #2 (M13): exact final key 355=B must beat remapped 344=A without prior runtime normalize")
                    end

                    -- (3) Astra R19 Standards #3: Equivalent numeric [344] vs string ["344"] sound keys deterministically
                    --     prefer numeric [344] across 10 table layouts in BOTH NormalizeAuraSounds & RebaseTrackedSpells!
                    E.ResolveTrackedSpellID = function(id) return id end
                    for variant = 1, 10 do
                        local nsTbl = {}
                        if variant % 2 == 1 then
                            nsTbl[344] = { added = "Num344" }; nsTbl["344"] = { added = "Str344" }
                        else
                            nsTbl["344"] = { added = "Str344" }; nsTbl[344] = { added = "Num344" }
                        end
                        for pad = 1, variant * 13 do nsTbl[9000 + pad] = { added = "P" } end
                        local numRun = { id = "r20_num_r_" .. variant, mode = "tracked", spells = { 344 },
                            auraSounds = deepCopyLocal(nsTbl), healthTint = { missing = {} } }
                        local numRes = E.NormalizeAuraSounds(numRun)
                        assert(numRes and numRes[344] and numRes[344].added == "Num344",
                            "Astra R19 Standards #3 (runtime): numeric key [344] must deterministically beat string ['344']")
                        local numEd = { id = "r20_num_e_" .. variant, mode = "tracked", spells = { 344 },
                            auraSounds = deepCopyLocal(nsTbl), healthTint = { missing = {} } }
                        addTrackedFn(fakeCtx, numEd)
                        capturedManualCommit()
                        assert(numEd.auraSounds and numEd.auraSounds[344] and numEd.auraSounds[344].added == "Num344",
                            "Astra R19 Standards #3 (editor): numeric key [344] must deterministically beat string ['344']")
                    end

                    -- (4) Opus R19 #3 (M5/M10): Two stored IDs {501, 502} sharing one origin 300 deterministically assign
                    --     origin sound 300 to lower stored ID 501 in BOTH NormalizeAuraSounds & RebaseTrackedSpells!
                    for variant = 1, 10 do
                        local srcTbl = {}
                        if variant % 2 == 1 then
                            srcTbl[501] = 300; srcTbl[502] = 300
                        else
                            srcTbl[502] = 300; srcTbl[501] = 300
                        end
                        for pad = 1, variant * 9 do srcTbl[6000 + pad] = 6500 + pad end
                        local stRun = { id = "r20_st_r_" .. variant, mode = "tracked", spells = { 501, 502 },
                            sourceSpells = deepCopyLocal(srcTbl), auraSounds = { [300] = { added = "Orig300" } },
                            healthTint = { missing = {} } }
                        local stRes = E.NormalizeAuraSounds(stRun)
                        assert(stRes and stRes[501] and stRes[501].added == "Orig300" and stRes[502] == nil,
                            "Opus R19 #3 (M5 runtime): shared origin 300 must deterministically map to lower stored ID 501")
                        local stEd = { id = "r20_st_e_" .. variant, mode = "tracked", spells = { 501, 502 },
                            sourceSpells = deepCopyLocal(srcTbl), auraSounds = { [300] = { added = "Orig300" } },
                            healthTint = { missing = {} } }
                        addTrackedFn(fakeCtx, stEd)
                        capturedManualCommit()
                        assert(stEd.auraSounds and stEd.auraSounds[501] and stEd.auraSounds[501].added == "Orig300"
                            and stEd.auraSounds[502] == nil,
                            "Opus R19 #3 (M10 editor): shared origin 300 must deterministically map to lower stored ID 501")
                    end

                    -- (5) Astra R20 #3 (Medium): Duplicate numeric [344] + string ["344"] sound keys MUST NOT
                    --     invalidate pending sound remaps across a DeepCopy made before reconciliation in
                    --     BOTH runtime NormalizeAuraSounds AND editor RebaseTrackedSpells (while mutated copy
                    --     still invalidates the stale remap)!
                    E.ResolveTrackedSpellID = function(id)
                        if id == 344 then return 355 end
                        if id == 355 then return 377 end
                        return id
                    end
                    local dupKeyOrig = {
                        id = "r21_dup_numstr", mode = "tracked", spells = { 344, 355 },
                        auraSounds = {
                            [344] = { added = "Bell" },
                            ["344"] = { added = "StringBell" },
                            [355] = { added = "Horn" },
                        },
                        healthTint = { missing = {} },
                    }
                    E.NormalizeElement(dupKeyOrig)
                    local dupKeyCopyRun = deepCopyLocal(dupKeyOrig)
                    local dupKeyCopyEd = deepCopyLocal(dupKeyOrig)
                    local dupKeyCopyDirty = deepCopyLocal(dupKeyOrig)
                    dupKeyCopyDirty.auraSounds["344"].added = "Modified"
                    local resOrig = E.NormalizeAuraSounds(dupKeyOrig)
                    local resCopy = E.NormalizeAuraSounds(dupKeyCopyRun)
                    assert(resOrig and resOrig[355] and resOrig[355].added == "Bell"
                        and resOrig[377] and resOrig[377].added == "Horn",
                        "precondition Astra R20 #3 (original): 355=Bell and 377=Horn")
                    assert(resCopy and resCopy[355] and resCopy[355].added == "Bell"
                        and resCopy[377] and resCopy[377].added == "Horn",
                        "Astra R20 #3 (DeepCopy runtime): duplicate numeric/string keys must preserve pending remap (355=Bell, 377=Horn)")
                    addTrackedFn(fakeCtx, dupKeyCopyEd)
                    capturedManualCommit()
                    assert(dupKeyCopyEd.auraSounds and dupKeyCopyEd.auraSounds[355]
                        and dupKeyCopyEd.auraSounds[355].added == "Bell"
                        and dupKeyCopyEd.auraSounds[377] and dupKeyCopyEd.auraSounds[377].added == "Horn",
                        "Astra R20 #3 (DeepCopy editor): duplicate numeric/string keys must preserve pending remap (355=Bell, 377=Horn)")
                    -- Mutating the copied string-key sound entry MUST still invalidate the stale remap:
                    local resDirty = E.NormalizeAuraSounds(dupKeyCopyDirty)
                    assert(resDirty and resDirty[355] and resDirty[355].added == "Horn" and resDirty[377] == nil,
                        "Astra R20 #3 (dirty copy): modified auraSounds must still discard stale pending remap")
                end

                -- Astra R17 #4 (Low): Normalize raw 300->344 with sound 300, switch to identity resolution,
                -- then replace 344 with raw 300 in ONE manual commit -> sound 300 MUST survive!
                -- Pure removal of 344 without adding 300 MUST still drop sound 300!
                E.ResolveTrackedSpellID = function(id)
                    if id == 300 then return 344 end
                    return id
                end
                local r17LowKeep = {
                    id = "r18_raw_readd", mode = "tracked", spells = { 300 },
                    auraSounds = { [300] = { added = "S300" } },
                    healthTint = { missing = {} },
                }
                E.NormalizeElement(r17LowKeep)
                local r17LowDrop = {
                    id = "r18_raw_drop", mode = "tracked", spells = { 300 },
                    auraSounds = { [300] = { added = "S300" } },
                    healthTint = { missing = {} },
                }
                E.NormalizeElement(r17LowDrop)
                E.ResolveTrackedSpellID = function(id) return id end
                addTrackedFn(fakeCtx, r17LowKeep)
                capturedMapView[344] = nil
                capturedMapView[300] = true
                capturedManualCommit()
                assert(r17LowKeep.auraSounds and r17LowKeep.auraSounds[300] and r17LowKeep.auraSounds[300].added == "S300",
                    "Astra R17 #4: replacing 344<-300 with raw 300 in one commit must preserve sound 300")
                addTrackedFn(fakeCtx, r17LowDrop)
                capturedMapView[344] = nil
                capturedMapView[555] = true
                capturedManualCommit()
                assert(not (r17LowDrop.auraSounds and r17LowDrop.auraSounds[300]),
                    "Astra R17 #4: pure removal of 344<-300 without re-adding 300 must drop sound 300")

                -- Opus R17 #5 (Low): Leftover stale onlyMineSpells[355]=true must NOT clobber real migrated
                -- [344]=false when 344->355 and 355->377!
                E.ResolveTrackedSpellID = function(id)
                    if id == 344 then return 355 end
                    if id == 355 then return 377 end
                    return id
                end
                local omLeftoverEl = {
                    id = "r18_om_leftover", mode = "tracked", spells = { 344 },
                    onlyMineSpells = { [344] = false, [355] = true },
                    healthTint = { missing = {} },
                }
                E.NormalizeElement(omLeftoverEl)
                assert(omLeftoverEl.spells[1] == 355 and omLeftoverEl.onlyMineSpells
                    and omLeftoverEl.onlyMineSpells[355] == false,
                    "Opus R17 #5: leftover stale onlyMineSpells[355]=true must not override migrated [344]=false")
            end

            -- 7. Opus R14 Blocking (modules/trackers/settings/aura_displays_content.lua:1315, A1 & A2):
            --    Load real _BuildAlertsTab and verify both A1 (300->344) and A2 (344->355->377 + edit)!
            do
                local adNS = {
                    AuraElements = E,
                    L = setmetatable({}, { __index = function(_, k) return k end }),
                    QUI_AuraDisplays = {
                        STATIC_TOKENS = { player = true, target = true },
                        HasEncounterLoadConditions = function() return false end,
                        DefaultBucket = function() return {} end,
                        Refresh = noop,
                    },
                    QUI_SettingsLayoutShared = {
                        MakeLayout = function()
                            return {
                                intro = noop,
                                headerAt = noop,
                                sectionAt = function()
                                    return { frame = {}, AddRow = noop }
                                end,
                                closeSection = noop,
                                finish = function() return {} end,
                            }
                        end,
                    },
                    QUI_SettingsShared = {
                        BuildSettingRow = function(_, _, ctrl) return ctrl end,
                    },
                    GUI = {
                        CreateFormDropdown = function(_, _, _, key, tbl)
                            return { key = key, tbl = tbl }
                        end,
                        CreateSoundPicker = function(_, _, tbl, key)
                            return { key = key, tbl = tbl }
                        end,
                    },
                    LSM = { List = function() return {} end },
                }
                local adSrc = assert(io.open("modules/trackers/settings/aura_displays_content.lua", "r")):read("*a")
                local buildStart = assert(adSrc:find("function ns.QUI_AuraDisplaysOptions._BuildAlertsTab(", 1, true))
                local buildEnd = assert(adSrc:find("\nfunction ns.QUI_AuraDisplaysOptions._BuildLoadTab(", buildStart, true))
                local alertsSnippet = [[
                    local ns, E, AD, Shared, capturedControls = ...
                    ns.QUI_AuraDisplaysOptions = {}
                    local function CreateAuraSoundControl(_, tbl, key)
                        capturedControls[#capturedControls + 1] = { tbl = tbl, key = key, initial = tbl[key] }
                        return {}
                    end
                ]] .. adSrc:sub(buildStart, buildEnd - 1) .. "\nreturn ns.QUI_AuraDisplaysOptions._BuildAlertsTab"
                local capturedControls = {}
                local buildAlertsFn = assert(loadstring(alertsSnippet, "@aura_displays_alerts_extract"))(
                    adNS, E, adNS.QUI_AuraDisplays, adNS.QUI_SettingsShared, capturedControls)

                -- Case A1: {300=Bell} under 300->344 -> Alerts tab shows 344=Bell (NOT None)!
                E.ResolveTrackedSpellID = function(id) return id == 300 and 344 or id end
                local dispA1 = {
                    unitMode = "token", unit = "target",
                    auras = {
                        elementsSeeded = true,
                        elements = {
                            ["*"] = {
                                {
                                    id = "alerts_a1", enabled = true, mode = "tracked", onlyMine = false,
                                    spells = { 300 }, auraSounds = { [300] = { added = "Bell" } },
                                },
                            },
                        },
                    },
                }
                capturedControls = {}
                buildAlertsFn = assert(loadstring(alertsSnippet, "@aura_displays_alerts_extract"))(
                    adNS, E, adNS.QUI_AuraDisplays, adNS.QUI_SettingsShared, capturedControls)
                buildAlertsFn({}, {}, dispA1)
                local elA1 = dispA1.auras.elements["*"][1]
                assert(elA1.spells[1] == 344 and elA1.auraSounds[344] and elA1.auraSounds[344].added == "Bell"
                    and capturedControls[1] and capturedControls[1].initial == "Bell",
                    "Opus R14 Blocking A1: _BuildAlertsTab must preserve 300->344 sound 'Bell' instead of creating 'None'")

                -- Case A2: {344=Bell, 355=Horn} under 344->355->377 + edit 355->Chime persists!
                E.ResolveTrackedSpellID = function(id)
                    if id == 344 then return 355 end
                    if id == 355 then return 377 end
                    return id
                end
                local dispA2 = {
                    unitMode = "token", unit = "target",
                    auras = {
                        elementsSeeded = true,
                        elements = {
                            ["*"] = {
                                {
                                    id = "alerts_a2", enabled = true, mode = "tracked", onlyMine = false,
                                    spells = { 344, 355 },
                                    auraSounds = { [344] = { added = "Bell" }, [355] = { added = "Horn" } },
                                },
                            },
                        },
                    },
                }
                capturedControls = {}
                buildAlertsFn = assert(loadstring(alertsSnippet, "@aura_displays_alerts_extract"))(
                    adNS, E, adNS.QUI_AuraDisplays, adNS.QUI_SettingsShared, capturedControls)
                buildAlertsFn({}, {}, dispA2)
                local elA2 = dispA2.auras.elements["*"][1]
                assert(elA2.auraSounds[355] and elA2.auraSounds[355].added == "Bell"
                    and elA2.auraSounds[377] and elA2.auraSounds[377].added == "Horn",
                    "Opus R14 Blocking A2: _BuildAlertsTab must preserve overlapping {355=Bell, 377=Horn}")
                elA2.auraSounds[355].added = "Chime"
                local afterEditA2 = E.NormalizeAuraSounds(elA2)
                assert(afterEditA2[355].added == "Chime" and afterEditA2[377].added == "Horn",
                    "Opus R14 Blocking A2: editing 355 sound in Alerts tab must persist {355=Chime, 377=Horn}")
            end

            -- 8. Astra R14 Standards: Zero-allocation steady-state hot path in NormalizeElement (< 16 B/call)!
            do
                E.ResolveTrackedSpellID = function(id) return id end
                local benchEl = {
                    id = "r15_bench_norm", mode = "tracked", auraType = "HARMFUL", displayType = "icon",
                    spells = { 101, 102, 103, 104 },
                    sourceSpells = { [101] = 201 },
                    onlyMineSpells = { [101] = true, [102] = false },
                    healthTint = { match = "any", priority = 1, missing = {} },
                }
                E.NormalizeElement(benchEl)
                for _ = 1, 100 do E.NormalizeElement(benchEl) end
                collectgarbage("collect")
                collectgarbage("collect")
                collectgarbage("stop")
                local bBefore = collectgarbage("count")
                for _ = 1, 5000 do E.NormalizeElement(benchEl) end
                local bAfter = collectgarbage("count")
                collectgarbage("restart")
                local bytesPerCall = (bAfter - bBefore) * 1024 / 5000
                assert(bytesPerCall < 16,
                    ("Astra R14 Standards: steady-state NormalizeElement must allocate ~0 B/call (got %.1f B/call)"):format(bytesPerCall))
                -- Astra R19 Standards #2: Duplicate resolved IDs ({300,344} -> {355,355}) must ALSO stay allocation-free!
                E.ResolveTrackedSpellID = function(id) if id == 300 or id == 344 then return 355 end return id end
                local dupBenchEl = {
                    id = "r20_dup_bench", mode = "tracked", auraType = "HARMFUL", displayType = "icon",
                    spells = { 300, 344 }, healthTint = { match = "any", priority = 1, missing = {} },
                }
                E.NormalizeElement(dupBenchEl)
                assert(dupBenchEl.spells[1] == 355 and dupBenchEl.spells[2] == 355,
                    "precondition Astra R19 Standards #2: {300,344} normalizes to {355,355}")
                for _ = 1, 100 do E.NormalizeElement(dupBenchEl) end
                collectgarbage("collect")
                collectgarbage("collect")
                collectgarbage("stop")
                local dbBefore = collectgarbage("count")
                for _ = 1, 5000 do E.NormalizeElement(dupBenchEl) end
                local dbAfter = collectgarbage("count")
                collectgarbage("restart")
                local dupBytesPerCall = (dbAfter - dbBefore) * 1024 / 5000
                assert(dupBytesPerCall < 16,
                    ("Astra R19 Standards #2: duplicate resolved IDs {355,355} must take 0-alloc fast path (got %.1f B/call)"):format(dupBytesPerCall))
            end
        end)()

        E.ResolveTrackedSpellID = origResolveForSwap

        catalogAlias = 344
        cdmOnEvent(cdmEventFrame, "COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED")
        if mapEdIdx then
            debug.setupvalue(addTrackedFn, mapEdIdx, origMapEd)
        end
    end

    -- 5b-12: Number-typed secret sentinel sandbox (proves IsSecretValue guards lead EVERY compare/type check!)
    -- Standard SecretSentinel tables have type(s)=="table", which lets type(id)~="number" hide missing guards.
    -- Loading aura_elements, plate_auras, plate_debuff_tints, and plate_health with a type() returning "number"
    -- for secret sentinels guarantees removing ANY IsSecretValue guard throws immediately!
    do
        local realType = type
        local numSecEnv
        local function numSecType(v)
            if issecretvalue(v) then return "number" end
            return realType(v)
        end
        numSecEnv = setmetatable({
            type = numSecType,
            issecretvalue = issecretvalue,
            canaccesstable = function() return true end,
            wipe = wipe,
            CreateFrame = savedCreateFrame,
            InCombatLockdown = function() return false end,
            UnitHealth = function() return SecretSentinel.MakeSecretSentinel("secHp") end,
            UnitHealthMax = function() return SecretSentinel.MakeSecretSentinel("secMaxHp") end,
            UnitHealthPercent = function() return SecretSentinel.MakeSecretSentinel("secPct") end,
            GetTime = function() return 100 end,
        }, { __index = _G })
        numSecEnv._G = numSecEnv

        local numSecNS = {
            Helpers = {
                IsSecretValue = issecretvalue,
                SafeValue = function(v, fb) if issecretvalue(v) then return fb end return v end,
                SafeToNumber = function(v, fb) if issecretvalue(v) then return fb end return tonumber(v) or fb end,
                IsAddonRestricted = function() return false end,
            },
            L = setmetatable({}, { __index = function(_, k) return k end }),
            QUI_Nameplates = {
                appearanceGen = 1,
                Plain = function(v, want)
                    if issecretvalue(v) then return nil end
                    if want and realType(v) ~= want then return nil end
                    return v
                end,
                GetSettings = function() return settingsStore end,
                GetTypeSettings = function() return settingsStore.types.enemyNPC end,
                IsInCombat = function() return false end,
                QueueRegenWork = noop,
                Auras = {},
                Health = {},
            },
            AuraSurface = {
                ApplyElementPass = noop,
                Clear = noop,
            },
        }
        local safeCallErrors = 0
        local spellExistsRet = true
        local auraPrivateRet = false
        numSecEnv.C_Spell = {
            DoesSpellExist = function() return spellExistsRet end,
        }
        numSecEnv.C_UnitAuras = {
            AuraIsPrivate = function() return auraPrivateRet end,
            GetUnitAuras = function() return {} end,
            IsAuraFilteredOutByInstanceID = function() return false end,
        }
        numSecEnv.C_Secrets = {
            ShouldAurasBeSecret = function() return false end,
            ShouldSpellAuraBeSecret = function() return false end,
        }
        numSecEnv.UnitExists = function() return true end
        numSecEnv.UnitIsVisible = function() return true end
        numSecEnv.UnitIsDeadOrGhost = function() return false end
        numSecNS.SafeCall = function(_, fn, ...)
            local ok, r1, r2, r3 = pcall(fn, ...)
            if not ok then
                safeCallErrors = safeCallErrors + 1
            end
            return ok, r1, r2, r3
        end
        local function loadSec(path, addon)
            local ch = assert(SecretSentinel.LoadInstrumented(path))
            setfenv(ch, numSecEnv)
            return ch(addon or "QUI_Nameplates", numSecNS)
        end
        loadSec("core/aura_elements.lua", "QUI")
        loadSec("QUI_Nameplates/nameplates/plate_auras.lua")
        loadSec("QUI_Nameplates/nameplates/plate_debuff_tints.lua")
        loadSec("QUI_Nameplates/nameplates/plate_health.lua")

        local secNum = SecretSentinel.MakeSecretSentinel("numSecret")
        -- 1) aura_elements IsUsableTrackedSpellID must not throw on number-typed secret or secret sourceSpells!
        local okNorm = pcall(numSecNS.AuraElements.NormalizeElement, {
            id = "sec_norm", mode = "tracked", spells = { secNum, 344 },
            sourceSpells = { [344] = secNum },
        })
        assert(okNorm, "NormalizeElement must guard IsSecretValue on number-typed secret spell & secret sourceSpells")
        --    ResolveTrackedSpellOrigin must neither query the catalog by a secret nor compare one!
        numSecNS.CDMSpellData = {
            GetAuraIDsForSpell = function(_, sid)
                assert(not issecretvalue(sid), "catalog queried by a secret spell")
                return { secNum, 366, 355 }
            end,
        }
        local resolveOrigin = numSecNS.AuraElements.ResolveTrackedSpellOrigin
        local okKept, kept = pcall(resolveOrigin, 344, 355)
        local okStored, viaStored = pcall(resolveOrigin, 344, secNum)
        local okOrigin, viaOrigin = pcall(resolveOrigin, secNum, 355)
        --    Settling spells that share 355 must skip secrets in the catalog, the spells and the origins!
        numSecNS.CDMSpellData.GetAuraIDsForSpell = function(_, sid)
            assert(not issecretvalue(sid), "catalog queried by a secret spell")
            return sid == 344 and { secNum, 355, 366 } or sid == 777 and { secNum, 355, 788 } or nil
        end
        local savedResolve = numSecNS.AuraElements.ResolveTrackedSpellID
        for _, case in ipairs({
            { "catalog", { 777, 355 }, 344 }, { "spells", { 777, secNum, 355 }, 344 }, { "origins", { 777, 355 }, secNum },
            { "777", { 777, 355 }, 344, 777 }, { "355", { 777, 355 }, nil, 355 }, { "344", { 777, 355 }, 4300, 4300 },
        }) do
            local label, spells, origin, secretFor = case[1], case[2], case[3], case[4]
            numSecNS.AuraElements.ResolveTrackedSpellID = function(sid)
                if not issecretvalue(sid) and sid == secretFor then return secNum end
                return savedResolve(sid)
            end
            local settled = { id = "sec_settle", mode = "tracked", displayType = "healthTint", spells = spells,
                sourceSpells = { [355] = origin } }
            local okSettle, errSettle = pcall(numSecNS.AuraElements.NormalizeElement, settled)
            assert(okSettle, "R29: settling must not compare a secret (" .. label .. "): " .. tostring(errSettle))
            assert(secretFor or (settled.spells[1] == 777 and settled.spells[#spells] == 355),
                "R29: a secret (" .. label .. ") must not make 777 give up its own auras")
        end
        numSecNS.AuraElements.ResolveTrackedSpellID = savedResolve
        numSecNS.CDMSpellData.GetAuraIDsForSpell = nil
        numSecNS.AuraElements.ResolveTrackedSpellID = function() return secNum end
        local identity = numSecNS.AuraElements.ResolveTrackedSpellIdentity(344)
        numSecNS.AuraElements.ResolveTrackedSpellID = savedResolve
        numSecNS.CDMSpellData = nil
        assert(not issecretvalue(identity) and identity == 344, "ResolveTrackedSpellIdentity must not hand out a secret")
        assert(okKept and kept == 355, "ResolveTrackedSpellOrigin must skip secret catalog auras and keep listed 355")
        assert(okStored and viaStored == 366, "ResolveTrackedSpellOrigin must resolve the origin for a secret stored spell")
        assert(okOrigin and issecretvalue(viaOrigin) and safeCallErrors == 0,
            "ResolveTrackedSpellOrigin must hand back a secret origin without querying the catalog")
        -- 2) plate_auras GetOriginalSpellID must reject number-typed secret key & mapped origin!
        local okOrigKey, origKeyRes = pcall(numSecNS.QUI_Nameplates.Auras.GetOriginalSpellID,
            { sourceSpells = { [344] = 300 } }, secNum)
        local okOrigVal, origValRes = pcall(numSecNS.QUI_Nameplates.Auras.GetOriginalSpellID,
            { sourceSpells = { [344] = secNum } }, 344)
        assert(okOrigKey and origKeyRes == nil and okOrigVal and origValRes == nil,
            "GetOriginalSpellID must guard number-typed secret key and value")
        -- 3) plate_debuff_tints Compile must reject number-typed secret spell ID without throwing!
        local dummyPlate = savedCreateFrame("Frame")
        dummyPlate.unit = "nameplateSecNum"
        dummyPlate.healthBar = savedCreateFrame("StatusBar", nil, dummyPlate)
        dummyPlate.healthBar.SetValue = noop
        dummyPlate.healthBar.SetMinMaxValues = noop
        dummyPlate.healthBar.GetStatusBarTexture = function() return savedCreateFrame("Frame") end
        dummyPlate.healthText = savedCreateFrame("Frame")
        dummyPlate.healthText.SetText = noop
        dummyPlate.healthText.SetFormattedText = noop
        dummyPlate.healthText.Hide = noop
        dummyPlate.healthText.Show = noop
        dummyPlate.npHealthTextStyle = "percent"
        dummyPlate.npPctFmt = "%.0f%%"
        local okTintSec = pcall(numSecNS.QUI_Nameplates.DebuffTints.Apply, dummyPlate, {
            {
                id = "sec_tint", enabled = true, mode = "tracked", auraType = "HARMFUL",
                displayType = "healthTint", spells = { secNum },
                healthTint = { match = "any", priority = 1, missing = {} },
            },
        })
        assert(okTintSec, "DebuffTints Compile must guard IsSecretValue on number-typed secret spell ID")
        -- 4) plate_health UpdateHealth must handle number-typed secret maxHP without throwing!
        local okHpSec = pcall(numSecNS.QUI_Nameplates.Health.UpdateHealth, dummyPlate)
        assert(okHpSec, "UpdateHealth must guard IsSecretValue on number-typed secret maxHP")
        -- 5) Boolean-typed secret sentinels against ACTUAL C_Spell.DoesSpellExist and C_UnitAuras.AuraIsPrivate
        --    under SecretSentinel.LoadInstrumented with a SafeCall error observer (Astra R11 Spec #7)!
        local boolSec = SecretSentinel.MakeSecretSentinel("boolSecret")
        local origNumSecType = numSecEnv.type
        numSecEnv.type = function(v)
            if issecretvalue(v) then return "boolean" end
            return realType(v)
        end
        local okBoolNorm = pcall(numSecNS.AuraElements.NormalizeElement, {
            id = "sec_bool", mode = "tracked", spells = { boolSec, 344 },
            sourceSpells = { [344] = boolSec },
        })
        local okBoolOrig, boolOrigRes = pcall(numSecNS.QUI_Nameplates.Auras.GetOriginalSpellID,
            { sourceSpells = { [344] = boolSec } }, 344)
        -- Exercise real SpellExists(id) returning boolean-typed secret sentinel
        safeCallErrors = 0
        spellExistsRet = boolSec
        auraPrivateRet = false
        numSecNS.QUI_Nameplates.DebuffTints.InvalidateCache()
        local okBoolExists = pcall(numSecNS.QUI_Nameplates.DebuffTints.Apply, dummyPlate, {
            {
                id = "sec_bool_exists", enabled = true, mode = "tracked", auraType = "HARMFUL",
                displayType = "healthTint", onlyMine = true, spells = { 711 },
                healthTint = { match = "any", priority = 1, missing = { [711] = true } },
            },
        })
        assert(okBoolExists and safeCallErrors == 0
            and dummyPlate.npDebuffTints and dummyPlate.npDebuffTints.rules[1].cover._shown == false,
            "Astra R11 #7: boolean-typed secret from C_Spell.DoesSpellExist must not throw or show missing tint")
        -- Exercise real AuraIsPrivate(id) returning boolean-typed secret sentinel
        safeCallErrors = 0
        spellExistsRet = true
        auraPrivateRet = boolSec
        numSecNS.QUI_Nameplates.DebuffTints.InvalidateCache()
        local okBoolPriv = pcall(numSecNS.QUI_Nameplates.DebuffTints.Apply, dummyPlate, {
            {
                id = "sec_bool_priv", enabled = true, mode = "tracked", auraType = "HARMFUL",
                displayType = "healthTint", onlyMine = true, spells = { 712 },
                healthTint = { match = "any", priority = 1, missing = { [712] = true } },
            },
        })
        assert(okBoolPriv and safeCallErrors == 0
            and dummyPlate.npDebuffTints and dummyPlate.npDebuffTints.rules[1].cover._shown == false,
            "Astra R11 #7: boolean-typed secret from C_UnitAuras.AuraIsPrivate must not throw or show missing tint")
        numSecEnv.type = origNumSecType
        assert(okBoolNorm and okBoolOrig and boolOrigRes == nil,
            "boolean-typed secret sentinel must be rejected safely before any comparison")
    end

    RemovePlate("nameplateCDMPrePop")
    world.auras.nameplateCDMPrePop = nil

    -- Clean up
    NP.DebuffTints.OnSpellMapsRebuilt = origOnRebuilt
    RemovePlate("nameplateCDMEmpty")
    world.auras.nameplateCDMEmpty = nil
    settingsStore.types.enemyNPC.auras.elements["*"] = {}
    ns.CDMSpellData:DisableRuntime()
    ns.CDMSpellData = savedCDMSpellData
    ns.CDMCatalog = savedCDMCatalog
    ns.CDMShared = savedCDMShared
    ns.CDMSources = savedCDMSources
    E.TrackedSpellCandidates = savedCandidates
    InCombatLockdown = savedInCombat
    NP.BumpAppearanceGeneration()
end)

---------------------------------------------------------------------------
-- 6. Hot-path allocation & throughput benchmark
---------------------------------------------------------------------------
Check("hot-path allocation budget: UpdateHealth/UpdateName/UpdatePower/ApplyAppearance/DebuffTints", function()
    local tint = E.NewTrackedElement({ 100, 200 }, "healthTint")
    tint.auraType = "HARMFUL"
    tint.healthTint = { match = "any", priority = 2, missing = {} }
    local strip = E.NewFilterStripElement("HARMFUL")
    settingsStore.types.enemyNPC.auras.elements["*"] = { tint, strip }
    settingsStore.types.enemyNPC.powerBar.enabled = true
    NP.BumpAppearanceGeneration()

    local plate = SpawnPlate("nameplate1", {
        canAttack = true, reaction = 2, health = 850, maxHealth = 1000, pct = 85, name = "BenchMob",
    })
    world.powerType.nameplate1 = 0
    world.powerMax.nameplate1 = 1000
    world.powerCur.nameplate1 = 500
    deferOnUpdate(deferFrame)

    -- Silence surfaceCalls log during benchmark so harness doesn't allocate
    local origSurf = ns.AuraSurface.ApplyElementPass
    ns.AuraSurface.ApplyElementPass = noop

    -- Warm up all caches & pools
    for _ = 1, 20 do
        NP.Health.UpdateHealth(plate)
        NP.Health.UpdateName(plate)
        NP.Health.UpdatePower(plate)
        NP.Driver.PinPlateScale(plate)
        NP.Auras.ApplyAppearance(plate)
    end

    -- Measure Lua heap allocations across 500 steady-state ticks (disable GC to see raw allocs)
    collectgarbage("collect")
    collectgarbage("collect")
    collectgarbage("stop")
    local memBefore = collectgarbage("count")
    local t0 = os.clock()
    local ITERS = 500
    for i = 1, ITERS do
        world.units.nameplate1.health = 800 + (i % 50)
        world.powerCur.nameplate1 = 400 + (i % 50)
        NP.Health.UpdateHealth(plate)
        NP.Health.UpdateName(plate)
        NP.Health.UpdatePower(plate)
        NP.Driver.PinPlateScale(plate)
        NP.Auras.ApplyAppearance(plate)
    end
    local elapsedMs = (os.clock() - t0) * 1000
    local memAfter = collectgarbage("count")
    collectgarbage("restart")
    local kbPerIter = (memAfter - memBefore) / ITERS

    ns.AuraSurface.ApplyElementPass = origSurf
    RemovePlate("nameplate1")
    settingsStore.types.enemyNPC.powerBar.enabled = false
    settingsStore.types.enemyNPC.auras.elements["*"] = {}

    -- Expect tiny allocations (well under 0.5 KB/iter — only mock string.format/sub in test harness!)
    assert(kbPerIter < 0.5,
        string.format("hot-path allocated too much: %.3f KB/iter (total %.1f KB over %d iters)",
            kbPerIter, memAfter - memBefore, ITERS))
    print(string.format("  perf: %d steady-state ticks in %.2f ms (%.3f KB/iter including mock harness)",
        ITERS, elapsedMs, kbPerIter))
end)

SecretSentinel.RestoreSecretStub(restoreSecret)
print("OK: perf_14_nameplates_test")
