-- luacheck: globals UIParent CreateFrame InCombatLockdown GetTime RegisterStateDriver UnregisterStateDriver hooksecurefunc LibStub UnitExists UnitHealth UnitHealthMax UnitHealthMissing UnitPower UnitPowerMax UnitPowerType UnitLevel UnitEffectiveLevel UnitClass UnitIsPlayer UnitReaction UnitGetTotalAbsorbs UnitGetTotalHealAbsorbs UnitGetIncomingHeals UnitGetDetailedHealPrediction CreateUnitHealPredictionCalculator UnitHealthPercent UnitPowerPercent UnitCastingInfo UnitChannelInfo UnitCastingDuration UnitChannelDuration GetUnitEmpowerHoldAtMaxTime UnitGUID UnitIsUnit UnitAffectingCombat IsResting GetShapeshiftForm GetShapeshiftFormInfo GetRaidTargetIndex SetRaidTargetIconTexture IsInGroup IsInRaid UnitIsGroupLeader UnitIsGroupAssistant UnitClassification SetPortraitTexture GameTooltip GameTooltip_SetDefaultAnchor RAID_CLASS_COLORS C_ClassColor C_Timer C_CurveUtil C_Spell C_AddOns C_RestrictedActions EventRegistry Enum CurveConstants AbbreviateNumbers IsSpellKnownOrOverridesKnown issecretvalue wipe jit
--
-- tools/perf_tests/perf_17_unitframes_test.lua
-- Regression + performance test for optimization #17:
--   - UnitFrames & UnitFrameAuras event scoping (no unfiltered UNIT_TARGET,
--     no UNIT_POWER_FREQUENT, unit-scoped UNIT_CLASSIFICATION_CHANGED,
--     scoped PLAYER_TARGET_CHANGED / PLAYER_FOCUS_CHANGED, dynamic optional
--     bar/text/indicator event sync on RefreshFrame)
--   - Target-driven totUpdateTicker parking & selective ForceUpdateToT
--   - Elimination of all 19 inline pcall(function() ... end) closures
--   - Castbar time-text tenth-of-second deduplication, secret-duration guards,
--     and timer-driven OnUpdate parking (target & boss castbars)
--
-- Run: /Users/zol/.local/bin/luajit tools/perf_tests/perf_17_unitframes_test.lua

local function noop() end

function wipe(tbl)
    for k in pairs(tbl) do
        tbl[k] = nil
    end
    return tbl
end

local function readAll(path)
    local fh = assert(io.open(path, "rb"), "failed to open " .. path)
    local src = fh:read("*a")
    fh:close()
    return (src:gsub("\r\n", "\n"))
end

---------------------------------------------------------------------------
-- 1. Static hygiene invariants across unitframes.lua, castbar.lua, auras
---------------------------------------------------------------------------
do
    local files = {
        "QUI_UnitFrames/unitframes/unitframes.lua",
        "QUI_UnitFrames/unitframes/castbar.lua",
        "QUI_UnitFrames/unitframes/unitframe_auras.lua",
    }
    for _, path in ipairs(files) do
        local src = readAll(path)
        assert(not src:find("pcall%s*%(%s*function%s*%("),
            path .. " must not allocate inline pcall(function() ... end) closures")
        assert(not src:find(':RegisterEvent%s*%(%s*"UNIT_TARGET"%s*%)'),
            path .. " must not register unfiltered global UNIT_TARGET")
        assert(not src:find(':RegisterEvent%s*%(%s*"UNIT_CLASSIFICATION_CHANGED"%s*%)'),
            path .. " must not register unfiltered global UNIT_CLASSIFICATION_CHANGED")
        assert(not src:find('RegisterUnitEvent%s*%(%s*"UNIT_POWER_FREQUENT"'),
            path .. " must not register redundant UNIT_POWER_FREQUENT")
        assert(not src:find('RegisterEvent%s*%(%s*"UNIT_POWER_FREQUENT"'),
            path .. " must not register redundant UNIT_POWER_FREQUENT")
    end
end

---------------------------------------------------------------------------
-- 2. Secret-value test helper (real Midnight 12.1 sentinel semantics)
---------------------------------------------------------------------------
local SecretSentinel = dofile("tests/helpers/secret_sentinel.lua")
local restoreIsSecret = SecretSentinel.InstallSecretStub()

---------------------------------------------------------------------------
-- 3. Shared frame / widget mock infrastructure
---------------------------------------------------------------------------
local createdFrames = {}

local recordPoints = true
local function newRegion(frameType, name, parent)
    local region = {
        frameType = frameType or "Frame",
        name = name,
        parent = parent,
        width = 220,
        height = 35,
        shown = true,
        alpha = 1,
        frameLevel = 1,
        frameStrata = "MEDIUM",
        points = {},
        events = {},
        unitEvents = {},
        scripts = {},
        attributes = {},
        protected = false,
        anchoringRestricted = false,
        setFormattedTextCalls = 0,
        setTextCalls = 0,
        setValueCalls = 0,
        setTimerDurationCalls = 0,
        hideCalls = 0,
    }

    function region:SetSize(w, h) self.width = w; self.height = h end
    function region:SetWidth(w) self.width = w end
    function region:SetHeight(h) self.height = h end
    function region:GetWidth() return self.width end
    function region:GetHeight() return self.height end
    function region:GetLeft() return 100 end
    function region:GetRight() return 100 + self.width end
    function region:GetTop() return 400 + self.height end
    function region:GetBottom() return 400 end
    function region:GetCenter() return 100 + self.width / 2, 400 + self.height / 2 end
    function region:GetEffectiveScale() return 1 end
    function region:SetScale(s) self.scale = s end
    function region:SetPoint(...)
        if recordPoints then
            self.points[#self.points + 1] = { ... }
        end
    end
    function region:ClearAllPoints()
        if recordPoints then
            self.points = {}
        end
    end
    function region:SetAllPoints(target) self.allPoints = target or self.parent or true end
    function region:GetNumPoints() return #self.points end
    function region:GetPoint(idx)
        local p = self.points[idx or 1]
        if p then return unpack(p) end
    end
    function region:Show()
        local wasShown = self.shown
        self.shown = true
        if not wasShown and self.scripts.OnShow then
            self.scripts.OnShow(self)
        end
    end
    function region:Hide()
        self.hideCalls = self.hideCalls + 1
        local wasShown = self.shown
        self.shown = false
        if wasShown and self.scripts.OnHide then
            self.scripts.OnHide(self)
        end
    end
    function region:IsShown() return self.shown end
    function region:IsVisible()
        if not issecretvalue(self.alpha) and self.alpha == 0 then return false end
        local cur = self
        while cur do
            if not cur.shown then return false end
            cur = cur.parent
        end
        return true
    end
    function region:SetAlpha(a) self.alpha = a end
    function region:GetAlpha() return self.alpha end
    function region:SetAlphaFromBoolean(flag, ifTrue, ifFalse)
        if issecretvalue(flag) then
            self.alpha = ifTrue
        else
            self.alpha = flag and ifTrue or ifFalse
        end
    end
    function region:SetFrameStrata(s) self.frameStrata = s end
    function region:GetFrameStrata() return self.frameStrata end
    function region:SetFrameLevel(lvl) self.frameLevel = lvl end
    function region:GetFrameLevel() return self.frameLevel end
    function region:GetParent() return self.parent end
    function region:GetName() return self.name end
    function region:IsProtected() return self.protected end
    function region:IsAnchoringRestricted() return self.anchoringRestricted end
    function region:SetMovable(v) self.movable = v end
    function region:SetClampedToScreen(v) self.clamped = v end
    function region:EnableMouse(v) self.mouseEnabled = v end
    function region:RegisterForClicks(...) self.clicks = { ... } end
    function region:RegisterForDrag(...) self.drags = { ... } end
    function region:SetAttribute(k, v) self.attributes[k] = v end
    function region:GetAttribute(k) return self.attributes[k] end
    function region:SetBackdrop(bd) self.backdrop = bd end
    function region:SetBackdropColor(...) self.backdropColor = { ... } end
    function region:SetBackdropBorderColor(...) self.backdropBorderColor = { ... } end

    function region:RegisterEvent(ev)
        self.events[ev] = true
        self.unitEvents[ev] = nil
    end
    function region:RegisterUnitEvent(ev, ...)
        self.unitEvents[ev] = { ... }
        self.events[ev] = nil
    end
    function region:UnregisterEvent(ev)
        self.events[ev] = nil
        self.unitEvents[ev] = nil
    end
    function region:UnregisterAllEvents()
        self.events = {}
        self.unitEvents = {}
    end

    function region:SetScript(scriptName, fn)
        self.scripts[scriptName] = fn
    end
    function region:GetScript(scriptName)
        return self.scripts[scriptName]
    end
    function region:HookScript(scriptName, fn)
        local prev = self.scripts[scriptName]
        if prev then
            self.scripts[scriptName] = function(...)
                prev(...)
                fn(...)
            end
        else
            self.scripts[scriptName] = fn
        end
    end

    function region:SetMinMaxValues(mn, mx)
        self.minValue = mn
        self.maxValue = mx
    end
    function region:SetValue(v)
        self.setValueCalls = self.setValueCalls + 1
        self.value = v
    end
    function region:SetStatusBarColor(r, g, b, a)
        self.sbR, self.sbG, self.sbB, self.sbA = r, g, b, a
    end
    function region:SetStatusBarTexture(tex) self.statusBarTexture = tex end
    function region:GetStatusBarTexture()
        if not self._sbTex then
            self._sbTex = newRegion("Texture", nil, self)
        end
        return self._sbTex
    end
    function region:SetReverseFill(v) self.reverseFill = v end
    function region:SetTimerDuration(durObj, interp, dir)
        self.setTimerDurationCalls = self.setTimerDurationCalls + 1
        self.lastTimerDuration = durObj
        self.lastTimerInterp = interp
        self.lastTimerDir = dir
    end

    function region:SetTexture(t) self.texture = t end
    function region:GetTexture() return self.texture end
    function region:SetAtlas(a) self.atlas = a end
    function region:SetColorTexture(...) self.colorTexture = { ... } end
    function region:SetVertexColor(...) self.vertexColor = { ... } end
    function region:SetTexCoord(...) self.texCoord = { ... } end
    function region:SetHorizTile(v) self.horizTile = v end
    function region:SetVertTile(v) self.vertTile = v end
    function region:SetSnapToPixelGrid(v) self.snapToPixelGrid = v end
    function region:SetTexelSnappingBias(v) self.texelSnappingBias = v end

    function region:CreateTexture()
        return newRegion("Texture", nil, self)
    end

    function region:CreateFontString()
        local fs = newRegion("FontString", nil, self)
        fs.fontPath = "Fonts\\FRIZQT__.TTF"
        fs.fontSize = 12
        fs.fontFlags = "OUTLINE"
        function fs:SetFont(p, s, f) self.fontPath = p; self.fontSize = s; self.fontFlags = f end
        function fs:GetFont() return self.fontPath, self.fontSize, self.fontFlags end
        function fs:SetShadowOffset(...) self.shadowOffset = { ... } end
        function fs:SetJustifyH(v) self.justifyH = v end
        function fs:SetJustifyV(v) self.justifyV = v end
        function fs:SetWordWrap(v) self.wordWrap = v end
        function fs:SetTextColor(r, g, b, a)
            self.tcR, self.tcG, self.tcB, self.tcA = r, g, b, a
        end
        function fs:SetText(txt)
            if self.throwOnSetText then error("mock SetText error") end
            self.setTextCalls = self.setTextCalls + 1
            self.text = txt
        end
        function fs:SetFormattedText(fmt, a1, a2, a3, a4)
            self.setFormattedTextCalls = self.setFormattedTextCalls + 1
            self.lastFmt = fmt
            if issecretvalue(a1) or issecretvalue(a2) or issecretvalue(a3) or issecretvalue(a4) then
                self.text = "<secret-formatted>"
            else
                self.text = string.format(fmt, a1, a2, a3, a4)
            end
        end
        function fs:GetStringWidth()
            return (type(self.text) == "string" and #self.text or 4) * 6
        end
        return fs
    end

    return region
end

---------------------------------------------------------------------------
-- 4. UnitFrames + UnitFrameAuras runtime environment
---------------------------------------------------------------------------
local now = 100
local inCombat = false
local unitState = {
    exists = {
        player = true,
        target = false,
        targettarget = false,
        pet = true,
        focus = true,
        boss1 = true,
        boss2 = true,
        boss3 = false,
        boss4 = false,
        boss5 = false,
        boss1target = true,
    },
    names = {
        player = "Hero",
        target = "Ragnaros",
        targettarget = "MainTank",
        pet = "Wolf",
        focus = "Healer",
        boss1 = "BossOne",
        boss2 = "BossTwo",
        boss1target = "OffTank",
    },
    health = { player = 80000, target = 50000, targettarget = 90000, pet = 40000, focus = 75000, boss1 = 100000, boss2 = 100000 },
    maxHealth = { player = 100000, target = 100000, targettarget = 100000, pet = 50000, focus = 100000, boss1 = 100000, boss2 = 100000 },
    power = { player = 60, target = 40, targettarget = 80, pet = 50, focus = 70, boss1 = 25, boss2 = 50 },
    maxPower = { player = 100, target = 100, targettarget = 100, pet = 100, focus = 100, boss1 = 100, boss2 = 100 },
    level = { player = 80, target = 82, targettarget = 80, pet = 80, focus = 80, boss1 = -1, boss2 = -1 },
    targetBossUnit = nil,
}
local apiCalls = {
    absorbs = 0,
    power = 0,
    healPred = 0,
}

local activeTickers = {}
local activeTickerCount = 0
local tickerHistory = {}
local afterTimers = {}

UIParent = newRegion("Frame", "UIParent")
function GetTime() return now end
function InCombatLockdown() return inCombat end
function CreateFrame(frameType, name, parent)
    local f = newRegion(frameType, name, parent)
    createdFrames[#createdFrames + 1] = f
    return f
end
function RegisterStateDriver() end
function UnregisterStateDriver() end
function hooksecurefunc(obj, method, cb)
    local orig = obj[method]
    if not orig then return end
    obj[method] = function(...)
        local r1, r2, r3, r4 = orig(...)
        cb(...)
        return r1, r2, r3, r4
    end
end
function LibStub() return nil end

function UnitExists(unit)
    local v = unitState.exists[unit]
    if issecretvalue(v) then return v end
    return v == true
end
function UnitHealth(unit)
    return unitState.health[unit] or 0
end
function UnitHealthMax(unit)
    return unitState.maxHealth[unit] or 100
end
function UnitHealthMissing(unit)
    local hp, mx = UnitHealth(unit), UnitHealthMax(unit)
    if issecretvalue(hp) then return hp end
    if issecretvalue(mx) then return mx end
    return mx - hp
end
function UnitHealthPercent(unit, _, curve)
    local hp = unitState.health[unit]
    local mx = unitState.maxHealth[unit]
    if issecretvalue(hp) or issecretvalue(mx) then return hp end
    if hp and mx and mx > 0 then
        local pct = (hp / mx) * 100
        return curve == CurveConstants.ReverseTo100 and 100 - pct or pct
    end
    return 0
end
function UnitPower(unit)
    apiCalls.power = apiCalls.power + 1
    return unitState.power[unit] or 0
end
function UnitPowerMax(unit)
    return unitState.maxPower[unit] or 100
end
function UnitPowerPercent()
    return nil -- force fallback to SafeCalcPercent path in GetPowerPct
end
function UnitPowerType()
    return 0, "MANA"
end
function UnitLevel(unit)
    return unitState.level[unit] or 80
end
function UnitEffectiveLevel(unit)
    return unitState.level[unit] or 80
end
function UnitClass()
    return "Mage", "MAGE"
end
function UnitIsPlayer()
    return true
end
function UnitReaction()
    return 5
end
function UnitGetTotalAbsorbs()
    apiCalls.absorbs = apiCalls.absorbs + 1
    return 5000
end
function UnitGetTotalHealAbsorbs()
    return 0
end
function UnitGetIncomingHeals()
    apiCalls.healPred = apiCalls.healPred + 1
    return 4000
end
function UnitGetDetailedHealPrediction()
    apiCalls.healPred = apiCalls.healPred + 1
end
function CreateUnitHealPredictionCalculator()
    return {
        SetDamageAbsorbClampMode = noop,
        SetMaximumHealthMode = noop,
        SetIncomingHealClampMode = noop,
        SetIncomingHealOverflowPercent = noop,
        GetDamageAbsorbs = function() return 5000, false end,
        GetIncomingHeals = function() return 4000 end,
        EvaluateCurrentHealthPercent = function() return 1 end,
    }
end
function UnitIsUnit(a, b)
    if b == "target" and unitState.targetBossUnit ~= nil then
        if issecretvalue(unitState.targetBossUnit) then
            return unitState.targetBossUnit
        end
        return a == unitState.targetBossUnit
    end
    return a == b
end
function UnitAffectingCombat() return inCombat end
function IsResting() return false end
function GetShapeshiftForm() return 0 end
function GetShapeshiftFormInfo() return nil end
function GetRaidTargetIndex() return nil end
function SetRaidTargetIconTexture() end
function IsInGroup() return false end
function IsInRaid() return false end
function UnitIsGroupLeader() return false end
function UnitIsGroupAssistant() return false end
function UnitClassification(unit)
    if unit == "target" or unit == "boss1" or unit == "boss2" then return "worldboss" end
    return "normal"
end
function SetPortraitTexture() end
function GameTooltip_SetDefaultAnchor() end
GameTooltip = { SetUnit = noop, Show = noop, Hide = noop }
RAID_CLASS_COLORS = { MAGE = { r = 0.25, g = 0.78, b = 0.92 } }
C_ClassColor = {
    GetClassColor = function(class)
        return RAID_CLASS_COLORS[class]
    end,
}
C_CurveUtil = {
    CreateCurve = function()
        return { SetType = noop, AddPoint = noop }
    end,
    EvaluateColorValueFromBoolean = function(b, t, f)
        if issecretvalue(b) then return t end
        return b and t or f
    end,
}
C_Spell = { GetSpellInfo = function() return { name = "Spell", iconID = 135920 } end }
C_AddOns = { IsAddOnLoaded = function() return false, false end }
Enum = {
    LuaCurveType = { Step = 1 },
    UnitMaximumHealthMode = { Default = 0, WithAbsorbs = 1 },
    UnitIncomingHealClampMode = { MissingHealth = 1 },
}
CurveConstants = { ScaleTo100 = 1, ReverseTo100 = 2 }
local abbreviateOverride = nil
AbbreviateNumbers = function(v)
    if abbreviateOverride then return abbreviateOverride(v) end
    if issecretvalue(v) then return SecretSentinel.MakeSecretSentinel() end
    return tostring(v)
end
EventRegistry = { RegisterFrameEventAndCallback = noop }

C_Timer = {
    NewTicker = function(interval, cb)
        local t = {
            interval = interval,
            cb = cb,
            cancelled = false,
        }
        function t:Cancel()
            if not self.cancelled then
                self.cancelled = true
                activeTickers[self] = nil
                activeTickerCount = activeTickerCount - 1
            end
        end
        activeTickers[t] = true
        activeTickerCount = activeTickerCount + 1
        tickerHistory[#tickerHistory + 1] = t
        return t
    end,
    After = function(delay, cb)
        afterTimers[#afterTimers + 1] = { delay = delay, cb = cb }
    end,
}

local profileDB = {
    general = {
        texture = "Flat",
        fontOutline = "OUTLINE",
        defaultUseClassColor = true,
    },
    quiUnitFrames = {
        general = {
            showTooltips = true,
            darkMode = false,
            defaultUseClassColor = true,
        },
        player = {
            enabled = true,
            width = 220,
            height = 35,
            showName = true,
            showHealth = true,
            showLevel = true,
            showPowerBar = true,
            showPowerText = true,
            absorbs = { enabled = true },
            healPrediction = { enabled = true },
            targetMarker = { enabled = false },
            leaderIcon = { enabled = true },
            auras = {},
        },
        target = {
            enabled = true,
            width = 220,
            height = 35,
            showName = true,
            showHealth = true,
            showLevel = true,
            showPowerBar = false,
            showPowerText = false,
            showInlineToT = false,
            absorbs = { enabled = false },
            healPrediction = { enabled = false },
            targetMarker = { enabled = true },
            leaderIcon = { enabled = false },
            classificationIcon = { enabled = true },
            auras = {},
        },
        targettarget = {
            enabled = true,
            width = 140,
            height = 24,
            showName = true,
            showHealth = true,
            showLevel = true,
            showPowerBar = false,
            showPowerText = false,
            absorbs = { enabled = false },
            targetMarker = { enabled = false },
            auras = {},
        },
        pet = {
            enabled = true,
            width = 140,
            height = 24,
            showName = true,
            showHealth = true,
            showPowerBar = false,
            showPowerText = false,
            absorbs = { enabled = false },
            targetMarker = { enabled = false },
            auras = {},
        },
        focus = {
            enabled = true,
            width = 180,
            height = 30,
            showName = true,
            showHealth = true,
            showPowerBar = true,
            showPowerText = false,
            absorbs = { enabled = true },
            targetMarker = { enabled = false },
            leaderIcon = { enabled = false },
            classificationIcon = { enabled = true },
            auras = {},
        },
        boss = {
            enabled = true,
            width = 200,
            height = 32,
            showName = true,
            showHealth = true,
            showLevel = true,
            showPowerBar = false,
            showPowerText = false,
            showInlineToT = false,
            absorbs = { enabled = false },
            targetMarker = { enabled = false },
            classificationIcon = { enabled = true },
            targetHighlight = { enabled = true, color = { 1, 1, 1, 0.8 } },
            range = { enabled = false },
            auras = {},
        },
    },
}

local ns = {
    L = setmetatable({}, { __index = function(_, k) return k end }),
    LSM = { Fetch = function() return "Interface\\Buttons\\WHITE8x8" end },
    Addon = {
        db = { profile = profileDB },
        PixelRound = function(_, v) return math.floor(v + 0.5) end,
        Pixels = function(_, v) return v end,
        GetPixelSize = function() return 1 end,
        Scale = function(_, v) return v end,
        SetSnappedPoint = function(_, f, ...) f:SetPoint(...) end,
        GetHUDFrameLevel = function(_, p) return p * 10 end,
        SetPixelPerfectSize = function(_, f, w, h) f:SetSize(w, h) end,
        SetPixelPerfectHeight = function(_, f, h) f:SetHeight(h) end,
        SetPixelPerfectPoint = function(_, f, ...) f:SetPoint(...) end,
        ApplyPixelSnapping = noop,
        ApplyFont = function(_, fs, _, size, path, outline) fs:SetFont(path, size, outline) end,
    },
    Classification = {
        DATA = { elite = { atlas = "nameplates-icon-elite-gold", color = { 1, 0.82, 0 } } },
        Resolve = function(cls)
            if cls == "worldboss" or cls == "elite" then
                return "nameplates-icon-elite-gold", 1, 0.82, 0
            end
            return nil
        end,
    },
}

assert(loadfile("core/safecall.lua"))("QUI", ns)
ns.Helpers = {
    CreateAlphaStepCurve = C_CurveUtil.CreateCurve,
    IsSecretValue = function(v) return issecretvalue and issecretvalue(v) or false end,
    SafeValue = function(v)
        if issecretvalue(v) then return nil end
        return v
    end,
    SafeToNumber = function(v, fallback)
        if issecretvalue(v) or type(v) ~= "number" then return fallback end
        return v
    end,
    CreateDBGetter = function(key)
        return function() return profileDB[key] end
    end,
    GetCore = function() return ns.Addon end,
    CreateStateTable = function()
        local t = setmetatable({}, { __mode = "k" })
        return t, function(k)
            local s = t[k]
            if not s then s = {}; t[k] = s end
            return s
        end
    end,
    GetGeneralFont = function() return "Fonts\\FRIZQT__.TTF" end,
    GetGeneralFontOutline = function() return "OUTLINE" end,
    ApplyFontWithFallback = function(fs, p, s, f) fs:SetFont(p, s, f) end,
    ApplyBarStyle = function(bar, tex) bar:SetStatusBarTexture(tex) end,
    ApplyTextureStyle = function(_, tex, path) tex:SetTexture(path) end,
    ApplyIconStyle = noop,
    GetSkinBgColor = function() return 0.1, 0.1, 0.1 end,
    GetSkinBorderColor = function() return 0, 0, 0, 1 end,
    SetFrameBackdropColor = function(f, ...) f:SetBackdropColor(...) end,
    SetFrameBackdropBorderColor = function(f, ...) f:SetBackdropBorderColor(...) end,
    GetUnitClassColor = function() return 0.25, 0.78, 0.92, 1 end,
    GetUnitDisplayName = function(unit) return unitState.names[unit] end,
    GetLevelTextColor = function() return 1, 1, 1, 1 end,
    TruncateUTF8 = function(s, maxLen)
        if issecretvalue(s) or type(s) ~= "string" then return s end
        return s:sub(1, maxLen)
    end,
    IsLayoutModeActive = function() return false end,
    IsEditModeActive = function() return false end,
    EnsureDefaults = function(tbl, defaults)
        for k, v in pairs(defaults) do
            if tbl[k] == nil then tbl[k] = v end
        end
    end,
    Clamp = function(v, mn, mx)
        if v < mn then return mn end
        if v > mx then return mx end
        return v
    end,
    CHROME = {
        BORDER_PX = 1,
        BG_FALLBACK = { 0.05, 0.05, 0.05, 0.95 },
        BORDER_FALLBACK = { 0, 0, 0, 1 },
        BUTTON_BOOST = 0.07,
        SCROLLROW_BOOST = 0.03,
        DEPTH = {
            PANEL = { boost = 0, alpha = 0.95 },
            SUBPANEL = { boost = 0.04, alpha = 0.85 },
            ROW = { boost = 0.07, alpha = 0.75 },
        },
    },
}

local combatQueue = dofile("tools/_combat_queue.lua")(ns)

-- Load uikit + unitframes (instrumented for strict 12.1 secret checks!) + unitframe_auras
assert(loadfile("core/uikit.lua"))("QUI", ns)
assert(SecretSentinel.LoadInstrumented("QUI_UnitFrames/unitframes/unitframes.lua"))("QUI", ns)
assert(loadfile("QUI_UnitFrames/unitframes/unitframe_auras.lua"))("QUI", ns)

local QUI_UF = assert(ns.QUI_UnitFrames, "QUI_UnitFrames should load")
QUI_UF.HideBlizzardFrames = noop
QUI_UF.HideBlizzardCastbars = noop
QUI_UF.HookBlizzardEditMode = noop

-- Initialize with NO target selected (verifies /reload without target keeps ToT ticker parked)
QUI_UF:Initialize()

local frames = QUI_UF.frames
local all10 = {
    "player", "target", "targettarget", "pet", "focus",
    "boss1", "boss2", "boss3", "boss4", "boss5",
}
for _, key in ipairs(all10) do
    assert(frames[key], "frame " .. key .. " should be created")
end

---------------------------------------------------------------------------
-- 5. Assert UnitFrame + Aura event scoping across all 10 frames
---------------------------------------------------------------------------
do
    -- ZERO frames may register unfiltered global UNIT_TARGET,
    -- unfiltered global UNIT_CLASSIFICATION_CHANGED, or UNIT_POWER_FREQUENT.
    for _, key in ipairs(all10) do
        local f = frames[key]
        assert(not f.events.UNIT_TARGET, key .. " must NOT register global UNIT_TARGET")
        assert(not f.events.UNIT_CLASSIFICATION_CHANGED, key .. " must NOT register global UNIT_CLASSIFICATION_CHANGED")
        assert(not f.events.UNIT_POWER_FREQUENT and not f.unitEvents.UNIT_POWER_FREQUENT,
            key .. " must NOT register redundant UNIT_POWER_FREQUENT")
    end

    -- player, pet, focus must NEVER register UNIT_TARGET (global or unit).
    for _, key in ipairs({ "player", "pet", "focus" }) do
        local f = frames[key]
        assert(not f.unitEvents.UNIT_TARGET, key .. " must NOT register unit UNIT_TARGET")
    end

    -- targettarget MUST register UNIT_TARGET strictly for "target" (even after SetupAuraTracking!).
    assert(frames.targettarget.unitEvents.UNIT_TARGET
        and frames.targettarget.unitEvents.UNIT_TARGET[1] == "target",
        "targettarget must RegisterUnitEvent('UNIT_TARGET', 'target')")
    assert(not frames.targettarget.events.UNIT_TARGET,
        "SetupAuraTracking must not overwrite targettarget UNIT_TARGET with global RegisterEvent")

    -- target and boss1..5 have showInlineToT = false initially -> no UNIT_TARGET yet.
    assert(not frames.target.unitEvents.UNIT_TARGET, "target should not register UNIT_TARGET when showInlineToT is off")
    for i = 1, 5 do
        assert(not frames["boss" .. i].unitEvents.UNIT_TARGET,
            "boss" .. i .. " should not register UNIT_TARGET when showInlineToT is off")
    end

    -- Toggle showInlineToT ON -> target gets UNIT_TARGET("target"), boss1..5 get UNIT_TARGET("bossN")
    profileDB.quiUnitFrames.target.showInlineToT = true
    profileDB.quiUnitFrames.boss.showInlineToT = true
    QUI_UF:RefreshFrame("target")
    QUI_UF:RefreshFrame("boss")
    assert(frames.target.unitEvents.UNIT_TARGET and frames.target.unitEvents.UNIT_TARGET[1] == "target",
        "target must RegisterUnitEvent('UNIT_TARGET', 'target') when showInlineToT is enabled")
    for i = 1, 5 do
        local bk = "boss" .. i
        assert(frames[bk].unitEvents.UNIT_TARGET and frames[bk].unitEvents.UNIT_TARGET[1] == bk,
            bk .. " must RegisterUnitEvent('UNIT_TARGET', '" .. bk .. "') when showInlineToT is enabled")
    end
    -- Deliver UNIT_TARGET on boss1 after target name changes -> inline ToT name updates
    unitState.names.boss1target = "NewOffTank"
    frames.boss1.scripts.OnEvent(frames.boss1, "UNIT_TARGET", "boss1")
    assert(frames.boss1.nameText.text:find("NewOffTank", 1, true),
        "boss1 UNIT_TARGET should update inline ToT name to changed target")
    unitState.names.boss1target = "OffTank"

    -- Toggle showInlineToT OFF -> UNIT_TARGET unregistered on target and boss1..5
    profileDB.quiUnitFrames.target.showInlineToT = false
    profileDB.quiUnitFrames.boss.showInlineToT = false
    QUI_UF:RefreshFrame("target")
    QUI_UF:RefreshFrame("boss")
    assert(not frames.target.unitEvents.UNIT_TARGET, "target must unregister UNIT_TARGET when showInlineToT disabled")
    for i = 1, 5 do
        assert(not frames["boss" .. i].unitEvents.UNIT_TARGET,
            "boss" .. i .. " must unregister UNIT_TARGET when showInlineToT disabled")
    end

    -- PLAYER_TARGET_CHANGED: ONLY target, targettarget, and central bossTargetEventFrame!
    for _, key in ipairs({ "player", "pet", "focus", "boss1", "boss2", "boss3", "boss4", "boss5" }) do
        assert(not frames[key].events.PLAYER_TARGET_CHANGED,
            key .. " must NOT register PLAYER_TARGET_CHANGED")
    end
    assert(frames.target.events.PLAYER_TARGET_CHANGED, "target must register PLAYER_TARGET_CHANGED")
    assert(frames.targettarget.events.PLAYER_TARGET_CHANGED, "targettarget must register PLAYER_TARGET_CHANGED")

    local bossHighlightListeners = {}
    for _, f in ipairs(createdFrames) do
        if f.events.PLAYER_TARGET_CHANGED and f ~= frames.target and f ~= frames.targettarget then
            bossHighlightListeners[#bossHighlightListeners + 1] = f
        end
    end
    assert(#bossHighlightListeners == 1,
        "boss target highlight must use exactly 1 central PLAYER_TARGET_CHANGED listener, got " .. #bossHighlightListeners)

    -- Verify central bossTargetEventFrame highlights boss2 and handles secret UnitIsUnit
    unitState.targetBossUnit = "boss2"
    bossHighlightListeners[1].scripts.OnEvent(bossHighlightListeners[1], "PLAYER_TARGET_CHANGED")
    assert(frames.boss2.targetHighlight:IsShown() and not frames.boss1.targetHighlight:IsShown(),
        "central boss highlight listener should show highlight on targeted boss2")
    unitState.targetBossUnit = SecretSentinel.MakeSecretSentinel()
    bossHighlightListeners[1].scripts.OnEvent(bossHighlightListeners[1], "PLAYER_TARGET_CHANGED")
    assert(not frames.boss2.targetHighlight:IsShown(),
        "secret UnitIsUnit should clear highlight without throwing")
    unitState.targetBossUnit = nil

    -- PLAYER_FOCUS_CHANGED: ONLY focus!
    for _, key in ipairs(all10) do
        if key == "focus" then
            assert(frames[key].events.PLAYER_FOCUS_CHANGED, "focus must register PLAYER_FOCUS_CHANGED")
        else
            assert(not frames[key].events.PLAYER_FOCUS_CHANGED,
                key .. " must NOT register PLAYER_FOCUS_CHANGED")
        end
    end

    -- UNIT_CLASSIFICATION_CHANGED: unit-scoped on target, focus, boss1..5; unregisters when disabled
    for _, key in ipairs({ "target", "focus", "boss1", "boss5" }) do
        assert(frames[key].unitEvents.UNIT_CLASSIFICATION_CHANGED
            and frames[key].unitEvents.UNIT_CLASSIFICATION_CHANGED[1] == key,
            key .. " must RegisterUnitEvent('UNIT_CLASSIFICATION_CHANGED', '" .. key .. "')")
    end
    profileDB.quiUnitFrames.target.classificationIcon.enabled = false
    QUI_UF:RefreshFrame("target")
    assert(not frames.target.unitEvents.UNIT_CLASSIFICATION_CHANGED
        and not frames.target.events.UNIT_CLASSIFICATION_CHANGED,
        "target must unregister UNIT_CLASSIFICATION_CHANGED when classificationIcon is disabled")
    profileDB.quiUnitFrames.target.classificationIcon.enabled = true
    QUI_UF:RefreshFrame("target")
    assert(frames.target.unitEvents.UNIT_CLASSIFICATION_CHANGED
        and frames.target.unitEvents.UNIT_CLASSIFICATION_CHANGED[1] == "target",
        "target must re-register unit-scoped UNIT_CLASSIFICATION_CHANGED when re-enabled")

    -- Optional bar/text/indicator events: dynamic registration on RefreshFrame
    -- Player has absorbs, healPrediction, power, leaderIcon enabled; targetMarker disabled
    assert(frames.player.unitEvents.UNIT_ABSORB_AMOUNT_CHANGED[1] == "player")
    assert(frames.player.unitEvents.UNIT_HEAL_ABSORB_AMOUNT_CHANGED[1] == "player")
    assert(frames.player.unitEvents.UNIT_HEAL_PREDICTION[1] == "player")
    assert(frames.player.unitEvents.UNIT_POWER_UPDATE[1] == "player")
    assert(frames.player.unitEvents.UNIT_MAXPOWER[1] == "player")
    assert(frames.player.events.PARTY_LEADER_CHANGED and frames.player.events.GROUP_ROSTER_UPDATE)
    assert(not frames.player.events.RAID_TARGET_UPDATE,
        "player should not register RAID_TARGET_UPDATE when targetMarker is disabled")

    -- Target has absorbs, healPrediction, power, leaderIcon disabled; targetMarker enabled
    assert(not frames.target.unitEvents.UNIT_ABSORB_AMOUNT_CHANGED)
    assert(not frames.target.unitEvents.UNIT_HEAL_ABSORB_AMOUNT_CHANGED)
    assert(not frames.target.unitEvents.UNIT_HEAL_PREDICTION)
    assert(not frames.target.unitEvents.UNIT_POWER_UPDATE)
    assert(not frames.target.unitEvents.UNIT_MAXPOWER)
    assert(not frames.target.events.PARTY_LEADER_CHANGED)
    assert(frames.target.events.RAID_TARGET_UPDATE)

    -- Pet/ToT/Boss without healPredictionBar never register UNIT_HEAL_PREDICTION
    assert(not frames.pet.unitEvents.UNIT_HEAL_PREDICTION)
    assert(not frames.targettarget.unitEvents.UNIT_HEAL_PREDICTION)
    assert(not frames.boss1.unitEvents.UNIT_HEAL_PREDICTION)

    -- Enable absorbs + healPrediction + power on target via RefreshFrame -> events register
    profileDB.quiUnitFrames.target.absorbs.enabled = true
    profileDB.quiUnitFrames.target.healPrediction.enabled = true
    profileDB.quiUnitFrames.target.showPowerBar = true
    QUI_UF:RefreshFrame("target")
    assert(frames.target.unitEvents.UNIT_ABSORB_AMOUNT_CHANGED[1] == "target")
    assert(frames.target.unitEvents.UNIT_HEAL_ABSORB_AMOUNT_CHANGED[1] == "target")
    assert(frames.target.unitEvents.UNIT_HEAL_PREDICTION[1] == "target")
    assert(frames.target.unitEvents.UNIT_POWER_UPDATE[1] == "target")
    assert(frames.target.unitEvents.UNIT_MAXPOWER[1] == "target")

    -- Disable them again -> events unregister
    profileDB.quiUnitFrames.target.absorbs.enabled = false
    profileDB.quiUnitFrames.target.healPrediction.enabled = false
    profileDB.quiUnitFrames.target.showPowerBar = false
    QUI_UF:RefreshFrame("target")
    assert(not frames.target.unitEvents.UNIT_ABSORB_AMOUNT_CHANGED)
    assert(not frames.target.unitEvents.UNIT_HEAL_ABSORB_AMOUNT_CHANGED)
    assert(not frames.target.unitEvents.UNIT_HEAL_PREDICTION)
    assert(not frames.target.unitEvents.UNIT_POWER_UPDATE)
    assert(not frames.target.unitEvents.UNIT_MAXPOWER)
end

---------------------------------------------------------------------------
-- 6. Target-driven totUpdateTicker parking & selective ForceUpdateToT
---------------------------------------------------------------------------
do
    -- Started with no target -> ticker MUST be parked!
    assert(activeTickerCount == 0,
        "totUpdateTicker must stay parked when initialized with no target (got " .. activeTickerCount .. ")")

    local totFrame = frames.targettarget

    -- Acquire target (target -> targettarget exist)
    unitState.exists.target = true
    unitState.exists.targettarget = true
    totFrame.scripts.OnEvent(totFrame, "PLAYER_TARGET_CHANGED")
    assert(activeTickerCount == 1,
        "totUpdateTicker must start on PLAYER_TARGET_CHANGED when target exists")

    -- Find the active ToT ticker
    local totTicker
    for t in pairs(activeTickers) do totTicker = t end
    assert(totTicker and totTicker.interval == 0.5, "ToT ticker interval must be 0.5s")

    -- Enable absorbs + powerBar on targettarget -> RefreshFrame creates powerBar & ForceUpdateToT runs them
    profileDB.quiUnitFrames.targettarget.absorbs.enabled = true
    profileDB.quiUnitFrames.targettarget.showPowerBar = true
    QUI_UF:RefreshFrame("targettarget")
    apiCalls.absorbs = 0
    apiCalls.power = 0
    totTicker.cb()
    assert(apiCalls.absorbs > 0 and apiCalls.power > 0,
        "ForceUpdateToT must update absorbs & power when enabled on targettarget")

    -- Now disable them (all 3 widgets exist) -> ForceUpdateToT must skip absorbs, power, powerText!
    -- Count bar:Hide() calls directly (disabled helpers still call Hide() if invoked!)
    profileDB.quiUnitFrames.targettarget.absorbs.enabled = false
    profileDB.quiUnitFrames.targettarget.showPowerBar = false
    QUI_UF:RefreshFrame("targettarget")
    assert(totFrame.absorbBar and totFrame.powerBar and totFrame.powerText,
        "targettarget should have absorbBar, powerBar, and powerText instantiated for skip check")
    apiCalls.absorbs = 0
    apiCalls.power = 0
    totFrame.absorbBar.hideCalls = 0
    totFrame.powerBar.hideCalls = 0
    totFrame.powerText.hideCalls = 0
    for _ = 1, 4 do totTicker.cb() end
    assert(apiCalls.absorbs == 0 and totFrame.absorbBar.hideCalls == 0,
        "ForceUpdateToT must skip UpdateAbsorbs when absorbs disabled (api="
        .. apiCalls.absorbs .. ", hide=" .. totFrame.absorbBar.hideCalls .. ")")
    assert(apiCalls.power == 0 and totFrame.powerBar.hideCalls == 0 and totFrame.powerText.hideCalls == 0,
        "ForceUpdateToT must skip UpdatePower/UpdatePowerText when power bar/text disabled (api="
        .. apiCalls.power .. ", barHide=" .. totFrame.powerBar.hideCalls
        .. ", textHide=" .. totFrame.powerText.hideCalls .. ")")

    -- Clear target -> PLAYER_TARGET_CHANGED parks ticker immediately!
    unitState.exists.target = false
    unitState.exists.targettarget = false
    totFrame.scripts.OnEvent(totFrame, "PLAYER_TARGET_CHANGED")
    assert(activeTickerCount == 0,
        "totUpdateTicker must cancel immediately when PLAYER_TARGET_CHANGED clears target")

    -- Re-acquire target -> restarts cleanly
    unitState.exists.target = true
    unitState.exists.targettarget = true
    totFrame.scripts.OnEvent(totFrame, "PLAYER_TARGET_CHANGED")
    assert(activeTickerCount == 1, "totUpdateTicker must restart when target is re-acquired")

    -- Preview mode parks ticker; exiting preview with target resumes it
    QUI_UF:ShowPreview("targettarget")
    assert(activeTickerCount == 0, "ShowPreview('targettarget') must park totUpdateTicker")
    QUI_UF:HidePreview("targettarget")
    assert(activeTickerCount == 1, "HidePreview('targettarget') with target selected must resume totUpdateTicker")

    -- Hiding ToT frame parks ticker; showing it with target resumes it
    totFrame:Hide()
    assert(activeTickerCount == 0, "hiding targettarget frame must park totUpdateTicker")
    totFrame:Show()
    assert(activeTickerCount == 1, "showing targettarget frame with target selected must resume totUpdateTicker")

    -- Disabling ToT in settings + RefreshFrame parks ticker; re-enabling restarts it
    profileDB.quiUnitFrames.targettarget.enabled = false
    QUI_UF:RefreshFrame("targettarget")
    assert(activeTickerCount == 0, "disabling targettarget in settings must park totUpdateTicker")
    profileDB.quiUnitFrames.targettarget.enabled = true
    QUI_UF:RefreshFrame("targettarget")
    assert(activeTickerCount == 1, "re-enabling targettarget with target selected must resume totUpdateTicker")

    -- Ordinary settings toggle ("Later") via QUI_UF:SyncToTTicker parks immediately
    profileDB.quiUnitFrames.targettarget.enabled = false
    QUI_UF:SyncToTTicker(true)
    assert(activeTickerCount == 0, "SyncToTTicker after disabling targettarget must park ticker")
    profileDB.quiUnitFrames.targettarget.enabled = true
    QUI_UF:SyncToTTicker(true)
    assert(activeTickerCount == 1, "SyncToTTicker after re-enabling targettarget must resume ticker")

    -- Fading frame to alpha 0 parks ticker across PLAYER_ENTERING_WORLD and visibility sync;
    -- restoring alpha resumes ticker and refreshes ToT health immediately
    totFrame:SetAlpha(0)
    totFrame.scripts.OnEvent(totFrame, "PLAYER_ENTERING_WORLD")
    assert(activeTickerCount == 0, "alpha-0 faded targettarget must park totUpdateTicker")
    unitState.health.targettarget = 42000
    totFrame:SetAlpha(1)
    QUI_UF:SyncToTTicker(true)
    assert(activeTickerCount == 1, "restoring targettarget alpha must resume totUpdateTicker")
    assert(totFrame.healthBar.value == 42000,
        "resuming targettarget ticker with refreshOnResume must refresh health immediately")

    -- Gameplay hidden parks ticker; unhide resumes & refreshes immediately
    totFrame._quiGameplayHidden = true
    QUI_UF:SyncToTTicker(false)
    assert(activeTickerCount == 0, "gameplay-hidden targettarget must park totUpdateTicker")
    unitState.health.targettarget = 33000
    totFrame._quiGameplayHidden = nil
    QUI_UF:SyncToTTicker(true)
    assert(activeTickerCount == 1 and totFrame.healthBar.value == 33000,
        "clearing gameplay-hidden must resume totUpdateTicker and refresh health")

    -- Secret UnitExists("target") in SyncToTTicker must not throw (fails open)
    unitState.exists.target = SecretSentinel.MakeSecretSentinel()
    local okSecretExists, errSecretExists = pcall(QUI_UF.SyncToTTicker, QUI_UF, false)
    assert(okSecretExists and activeTickerCount == 1,
        "secret UnitExists('target') must not throw in SyncToTTicker: " .. tostring(errSecretExists))
    unitState.exists.target = true

    -- Secret UnitExists("targettarget") across ticker, UNIT_TARGET, PLAYER_TARGET_CHANGED, and alpha-resume
    unitState.exists.targettarget = SecretSentinel.MakeSecretSentinel()
    local okSecPTC, errSecPTC = pcall(totFrame.scripts.OnEvent, totFrame, "PLAYER_TARGET_CHANGED")
    assert(okSecPTC, "secret UnitExists('targettarget') in PLAYER_TARGET_CHANGED must not throw: " .. tostring(errSecPTC))
    local okSecUT, errSecUT = pcall(totFrame.scripts.OnEvent, totFrame, "UNIT_TARGET", "target")
    assert(okSecUT, "secret UnitExists('targettarget') in UNIT_TARGET must not throw: " .. tostring(errSecUT))
    for t in pairs(activeTickers) do
        if t.interval == 0.5 and not t.cancelled then
            for _ = 1, 4 do
                local okTick, errTick = pcall(t.cb)
                assert(okTick, "secret UnitExists('targettarget') in ToT ticker must not throw: " .. tostring(errTick))
            end
        end
    end
    totFrame:SetAlpha(0)
    QUI_UF:SyncToTTicker(false)
    assert(activeTickerCount == 0)
    totFrame:SetAlpha(1)
    local okSecRes, errSecRes = pcall(QUI_UF.SyncToTTicker, QUI_UF, true)
    assert(okSecRes and activeTickerCount == 1,
        "secret UnitExists('targettarget') on alpha-resume must not throw: " .. tostring(errSecRes))
    unitState.exists.targettarget = true

    -- Hidden parent (UIParent hidden while totFrame.shown remains true) must keep ticker parked across UNIT_TARGET
    UIParent.shown = false
    if totFrame.scripts.OnHide then
        totFrame.scripts.OnHide(totFrame)
    end
    assert(activeTickerCount == 0, "OnHide from hidden parent must park totUpdateTicker")
    totFrame.scripts.OnEvent(totFrame, "UNIT_TARGET", "target")
    assert(activeTickerCount == 0,
        "UNIT_TARGET while parent UIParent is hidden must NOT restart totUpdateTicker")
    UIParent.shown = true
    unitState.health.targettarget = 1234
    totFrame.scripts.OnShow(totFrame)
    assert(activeTickerCount == 1, "direct OnShow after parent unhides must restart totUpdateTicker")
    assert(totFrame.healthBar.value == 1234,
        "direct OnShow resume must immediately refresh ToT health (got " .. tostring(totFrame.healthBar.value) .. ")")

    -- Combat RefreshFrame must still sync optional events + ToT ticker immediately,
    -- and queue full protected layout refresh for PLAYER_REGEN_ENABLED
    inCombat = true
    profileDB.quiUnitFrames.targettarget.enabled = false
    profileDB.quiUnitFrames.target.showPowerText = true
    profileDB.quiUnitFrames.target.showInlineToT = true
    profileDB.quiUnitFrames.boss.showInlineToT = true
    QUI_UF:RefreshFrame("targettarget")
    QUI_UF:RefreshFrame("target")
    QUI_UF:RefreshFrame("boss")
    assert(activeTickerCount == 0, "combat RefreshFrame must still park disabled targettarget ticker")
    assert(frames.target.unitEvents.UNIT_POWER_UPDATE and frames.target.unitEvents.UNIT_TARGET,
        "combat RefreshFrame must immediately register newly enabled target optional events")
    assert(frames.boss1.unitEvents.UNIT_TARGET,
        "combat RefreshFrame must immediately register newly enabled boss optional events")
    inCombat = false
    for _, f in ipairs(createdFrames) do
        if f.events.PLAYER_REGEN_ENABLED and f ~= frames.player and f.scripts.OnEvent then
            f.scripts.OnEvent(f, "PLAYER_REGEN_ENABLED")
        end
    end
    -- Restore targettarget/target/boss settings
    profileDB.quiUnitFrames.targettarget.enabled = true
    profileDB.quiUnitFrames.target.showPowerText = false
    profileDB.quiUnitFrames.target.showInlineToT = false
    profileDB.quiUnitFrames.boss.showInlineToT = false
    QUI_UF:RefreshFrame("targettarget")
    QUI_UF:RefreshFrame("target")
    QUI_UF:RefreshFrame("boss")
    assert(activeTickerCount == 1)

    -- Simulate /reload with target already selected: clear ticker & re-initialize
    totFrame:Hide()
    assert(activeTickerCount == 0)
    QUI_UF.frames = {}
    QUI_UF:Initialize()
    assert(activeTickerCount == 1,
        "Initialize (/reload) with target already selected must start totUpdateTicker")
    frames = QUI_UF.frames
end

---------------------------------------------------------------------------
-- 7. Hoisted pcall helpers: ordinary + secret-value safety in unitframes.lua
---------------------------------------------------------------------------
do
    local secretNum = SecretSentinel.MakeSecretSentinel()
    local pf = frames.player

    -- Health text styles + secret values + nil/false abbreviation fallback in preview/FormatHealthText
    for _, style in ipairs({ "percent", "absolute", "both", "both_reverse", "missing_percent", "missing_value" }) do
        profileDB.quiUnitFrames.player.healthDisplayStyle = style
        unitState.health.player = 75000
        unitState.maxHealth.player = 100000
        pf.scripts.OnEvent(pf, "UNIT_HEALTH", "player")
        assert(pf.healthText.text and pf.healthText.text ~= "",
            "style '" .. style .. "' should format ordinary health text")

        -- Preview path exercises FormatHealthText directly for all styles
        abbreviateOverride = function() return nil end
        QUI_UF:ShowPreview("player")
        if style == "absolute" then
            assert(pf.healthText.text == "75000",
                "nil AbbreviateNumbers in FormatHealthText absolute must fall back to '75000', got "
                .. tostring(pf.healthText.text))
        elseif style == "missing_value" then
            assert(pf.healthText.text == "-25000",
                "nil AbbreviateNumbers in FormatHealthText missing_value must fall back to '-25000', got "
                .. tostring(pf.healthText.text))
        end
        abbreviateOverride = function() return false end
        QUI_UF:ShowPreview("player")
        if style == "absolute" then
            assert(pf.healthText.text == "75000",
                "false AbbreviateNumbers in FormatHealthText absolute must fall back to '75000', got "
                .. tostring(pf.healthText.text))
        end
        -- Secret abbreviation result must not throw in FormatHealthText
        abbreviateOverride = function() return secretNum end
        local okSecHealthAbbr, errSecHealthAbbr = pcall(QUI_UF.ShowPreview, QUI_UF, "player")
        assert(okSecHealthAbbr,
            "secret AbbreviateNumbers in FormatHealthText style '" .. style .. "' must not throw: "
            .. tostring(errSecHealthAbbr))
        abbreviateOverride = nil
        QUI_UF:HidePreview("player")

        -- Secret health must not throw
        unitState.health.player = secretNum
        local ok, err = pcall(pf.scripts.OnEvent, pf, "UNIT_HEALTH", "player")
        assert(ok, "secret health in style '" .. style .. "' must not throw: " .. tostring(err))
    end
    unitState.health.player = 80000

    -- Power text styles + secret power (with secret AbbreviateNumbers sentinel) + nil/false fallback + throwing SetText/__index
    for _, style in ipairs({ "percent", "current", "both" }) do
        profileDB.quiUnitFrames.player.powerTextFormat = style
        unitState.power.player = 60
        pf.scripts.OnEvent(pf, "UNIT_POWER_UPDATE", "player", "MANA")
        assert(pf.powerText:IsShown() and pf.powerText.text ~= "",
            "power style '" .. style .. "' should format ordinary power text")

        -- Fallback to tostring(power) when AbbreviateNumbers returns nil or false
        abbreviateOverride = function() return nil end
        pf.scripts.OnEvent(pf, "UNIT_POWER_UPDATE", "player", "MANA")
        if style == "current" then
            assert(pf.powerText.text == "60", "nil AbbreviateNumbers must fall back to tostring(power)")
        end
        abbreviateOverride = function() return false end
        pf.scripts.OnEvent(pf, "UNIT_POWER_UPDATE", "player", "MANA")
        if style == "current" then
            assert(pf.powerText.text == "60", "false AbbreviateNumbers must fall back to tostring(power)")
        end
        abbreviateOverride = nil

        unitState.power.player = secretNum
        local ok, err = pcall(pf.scripts.OnEvent, pf, "UNIT_POWER_UPDATE", "player", "MANA")
        assert(ok, "secret power with secret AbbreviateNumbers in style '" .. style .. "' must not throw: " .. tostring(err))
        if style == "percent" then
            assert(pf.powerText.text == "", "missing percentage must clear stale power text")
        end
    end
    unitState.power.player = 60
    profileDB.quiUnitFrames.player.powerTextFormat = "current"
    pf.powerText.throwOnSetText = true
    local okSet, errSet = pcall(pf.scripts.OnEvent, pf, "UNIT_POWER_UPDATE", "player", "MANA")
    assert(okSet and not pf.powerText:IsShown(),
        "throwing SetText in UpdatePowerText must be caught and hide powerText: " .. tostring(errSet))
    pf.powerText.throwOnSetText = nil

    -- Throwing __index on powerText & healPredictionCalculator must stay caught (error-swallowing parity)
    local origPowerText = pf.powerText
    pf.powerText = setmetatable({ Hide = noop }, {
        __index = function(_, k)
            if k == "SetText" then error("throwing __index SetText") end
        end,
    })
    local okIdx, errIdx = pcall(pf.scripts.OnEvent, pf, "UNIT_POWER_UPDATE", "player", "MANA")
    pf.powerText = origPowerText
    assert(okIdx, "throwing __index on powerText.SetText must be caught: " .. tostring(errIdx))

    local origCalc = pf.healPredictionCalculator
    pf.healPredictionCalculator = setmetatable({}, {
        __index = function() error("throwing __index calc") end,
    })
    local okCalcIdx, errCalcIdx = pcall(pf.scripts.OnEvent, pf, "UNIT_HEAL_PREDICTION", "player")
    pf.healPredictionCalculator = origCalc
    assert(okCalcIdx, "throwing __index on healPredictionCalculator must be caught: " .. tostring(errCalcIdx))

    -- Level text: normal, boss (-1), 0, secret, throwing UnitEffectiveLevel
    unitState.level.player = -1
    pf.scripts.OnEvent(pf, "UNIT_LEVEL", "player")
    assert(pf.levelText.text == "??" and pf.levelText:IsShown())
    unitState.level.player = 0
    pf.scripts.OnEvent(pf, "UNIT_LEVEL", "player")
    assert(not pf.levelText:IsShown())
    unitState.level.player = secretNum
    pf.scripts.OnEvent(pf, "UNIT_LEVEL", "player")
    assert(not pf.levelText:IsShown(), "secret level must degrade cleanly")
    local origLevel = UnitEffectiveLevel
    UnitEffectiveLevel = function() error("restricted level") end
    local okLvl = pcall(pf.scripts.OnEvent, pf, "UNIT_LEVEL", "player")
    UnitEffectiveLevel = origLevel
    assert(okLvl and not pf.levelText:IsShown(), "throwing UnitEffectiveLevel must be caught")
    unitState.level.player = 80

    -- Heal prediction with hoisted method pcalls (no closure / no { pcall() } table)
    local okPred, errPred = pcall(pf.scripts.OnEvent, pf, "UNIT_HEAL_PREDICTION", "player")
    assert(okPred, "UpdateHealPrediction with hoisted method pcalls must succeed: " .. tostring(errPred))
end

---------------------------------------------------------------------------
-- 8. Castbar tests (instrumented for strict 12.1 secret-value enforcement!)
---------------------------------------------------------------------------
do
    local castState = {
        casting = {},
        channel = {},
        castDuration = {},
        channelDuration = {},
        empowerHoldMS = 0,
    }
    function UnitCastingInfo(unit)
        local c = castState.casting[unit]
        if c then return unpack(c, 1, 9) end
        return nil
    end
    function UnitChannelInfo(unit)
        local c = castState.channel[unit]
        if c then return unpack(c, 1, 10) end
        return nil
    end
    function UnitCastingDuration(unit)
        return castState.castDuration[unit]
    end
    function UnitChannelDuration(unit)
        return castState.channelDuration[unit]
    end
    function GetUnitEmpowerHoldAtMaxTime()
        if castState.empowerHoldError then error("restricted hold time") end
        return castState.empowerHoldMS
    end
    function UnitGUID(unit)
        return "Unit-" .. tostring(unit)
    end
    local allowProtected = true
    C_RestrictedActions = {
        CheckAllowProtectedFunctions = function() return allowProtected end,
    }

    local cbNs = {
        L = ns.L,
        LSM = ns.LSM,
        Addon = ns.Addon,
        Helpers = ns.Helpers,
        UIKit = ns.UIKit,
        SafeCall = ns.SafeCall,
        SafeCallMethod = ns.SafeCallMethod,
        SafeCallMethodIfPresent = ns.SafeCallMethodIfPresent,
    }

    -- Load castbar.lua WITH SecretSentinel instrumentation so ANY unguarded
    -- truthiness/comparison/arithmetic on secret values THROWS!
    assert(SecretSentinel.LoadInstrumented("QUI_UnitFrames/unitframes/castbar.lua"))("QUI", cbNs)
    local QUI_Castbar = assert(cbNs.QUI_Castbar, "QUI_Castbar should load")

    local cbSettings = {
        player = {
            castbar = {
                enabled = true,
                width = 220,
                height = 18,
                borderSize = 1,
                showIcon = true,
                iconSize = 18,
                iconScale = 1,
                showSpellText = true,
                showTimeText = true,
                color = { 1, 0.7, 0, 1 },
                bgColor = { 0.15, 0.15, 0.15, 1 },
                texture = "Flat",
            },
        },
        target = {
            castbar = {
                enabled = true,
                width = 220,
                height = 18,
                borderSize = 1,
                showIcon = true,
                iconSize = 18,
                iconScale = 1,
                showSpellText = true,
                showTimeText = true,
                showChannelTicks = true,
                color = { 1, 0.7, 0, 1 },
                bgColor = { 0.15, 0.15, 0.15, 1 },
                texture = "Flat",
            },
        },
        targettarget = {
            castbar = {
                enabled = true,
                width = 140,
                height = 14,
                borderSize = 1,
                showIcon = false,
                iconSize = 14,
                iconScale = 1,
                showSpellText = true,
                showTimeText = false,
                color = { 1, 0.7, 0, 1 },
                bgColor = { 0.15, 0.15, 0.15, 1 },
                texture = "Flat",
            },
        },
        pet = {
            castbar = {
                enabled = true,
                width = 140,
                height = 14,
                borderSize = 1,
                showIcon = false,
                iconSize = 14,
                iconScale = 1,
                showSpellText = true,
                showTimeText = false,
                color = { 1, 0.7, 0, 1 },
                bgColor = { 0.15, 0.15, 0.15, 1 },
                texture = "Flat",
            },
        },
        focus = {
            castbar = {
                enabled = true,
                width = 180,
                height = 16,
                borderSize = 1,
                showIcon = false,
                iconSize = 16,
                iconScale = 1,
                showSpellText = true,
                showTimeText = false,
                color = { 1, 0.7, 0, 1 },
                bgColor = { 0.15, 0.15, 0.15, 1 },
                texture = "Flat",
            },
        },
        boss = {
            castbar = {
                enabled = true,
                width = 200,
                height = 16,
                borderSize = 1,
                showIcon = true,
                iconSize = 16,
                iconScale = 1,
                showSpellText = true,
                showTimeText = true,
                color = { 1, 0.7, 0, 1 },
                bgColor = { 0.15, 0.15, 0.15, 1 },
                texture = "Flat",
            },
        },
    }

    QUI_Castbar:SetHelpers({
        GetUnitSettings = function(unitKey) return cbSettings[unitKey] end,
        GetGeneralSettings = function() return {} end,
        GetDB = function() return { general = { smootherAnimation = true } } end,
        GetTexturePath = function() return "Interface\\Buttons\\WHITE8x8" end,
        GetUnitClassColor = function() return 1, 1, 1, 1 end,
        TruncateName = function(n, maxLen)
            if _G.issecretvalue(n) then
                error("Helpers.TruncateName must not receive secret string")
            end
            if not n or not maxLen or maxLen <= 0 then return n end
            if #n <= maxLen then return n end
            return n:sub(1, maxLen) .. "..."
        end,
    })

    local ufMock = { castbars = {}, previewMode = {} }
    QUI_Castbar:SetUnitFramesModule(ufMock)

    local playerUF = newRegion("Frame", "MockPlayerUF", UIParent)
    local targetUF = newRegion("Frame", "MockTargetUF", UIParent)
    local totUF = newRegion("Frame", "MockToTUF", UIParent)
    local petUF = newRegion("Frame", "MockPetUF", UIParent)
    local focusUF = newRegion("Frame", "MockFocusUF", UIParent)
    local bossUF = newRegion("Frame", "MockBoss1UF", UIParent)
    local playerCB = assert(QUI_Castbar:CreateCastbar(playerUF, "player", "player"))
    local targetCB = assert(QUI_Castbar:CreateCastbar(targetUF, "target", "target"))
    local totCB = assert(QUI_Castbar:CreateCastbar(totUF, "targettarget", "targettarget"))
    local petCB = assert(QUI_Castbar:CreateCastbar(petUF, "pet", "pet"))
    local focusCB = assert(QUI_Castbar:CreateCastbar(focusUF, "focus", "focus"))
    local bossCB = assert(QUI_Castbar:CreateBossCastbar(bossUF, "boss1", 1))
    ufMock.castbars.player = playerCB
    ufMock.castbars.target = targetCB
    ufMock.castbars.targettarget = totCB
    ufMock.castbars.pet = petCB
    ufMock.castbars.focus = focusCB
    ufMock.castbars.boss1 = bossCB

    -- Helper to flush queued C_Timer.After timers (bounded)
    local function flushAfterTimers(maxRounds)
        for _ = 1, (maxRounds or 1) do
            if #afterTimers == 0 then break end
            local batch = afterTimers
            afterTimers = {}
            for i = 1, #batch do
                batch[i].cb()
            end
        end
    end

    -- Helper to tick any active 0.25s parked-castbar watchdog ticker
    local function tickParkedWatchdog()
        local ran = 0
        for t in pairs(activeTickers) do
            if t.interval == 0.25 and not t.cancelled then
                ran = ran + 1
                t.cb()
            end
        end
        return ran
    end

    -- 8A. Normal CastBar_OnUpdate: 360 frames at 120 FPS (3.0s cast) -> ~10 Hz text writes, 360 smooth bar fills
    now = 500.0
    castState.casting.player = { "Fireball", "Fireball", 135812, 500000, 503000, false, "cast1", false, 133 }
    playerCB:Cast(133, false, true)
    assert(playerCB:GetScript("OnUpdate") ~= nil, "player normal cast must run OnUpdate")
    playerCB.timeText.setFormattedTextCalls = 0
    playerCB.statusBar.setValueCalls = 0

    local dt = 1 / 120
    local onUpdate = playerCB:GetScript("OnUpdate")
    for _ = 1, 359 do
        now = now + dt
        onUpdate(playerCB, dt)
    end
    assert(playerCB.statusBar.setValueCalls == 359,
        "statusBar:SetValue must stay smooth every frame (got " .. playerCB.statusBar.setValueCalls .. ")")
    assert(playerCB.timeText.setFormattedTextCalls >= 28 and playerCB.timeText.setFormattedTextCalls <= 32,
        "120 FPS 3.0s cast must deduplicate timeText to ~30 tenth-of-second writes (got "
        .. playerCB.timeText.setFormattedTextCalls .. ")")

    -- 8A2. Exact half-up rounding consistency (1.25 -> "1.3", 1.24 -> "1.2", no duplicate "1.2")
    --      and hidden timeText early return
    now = 550.0
    castState.casting.player = { "Fireball", "Fireball", 135812, 550000, 552000, false, "cast1b", false, 133 }
    playerCB:Cast(133, false, true)
    now = 550.75 -- remaining = 1.25 -> must round to 1.3
    onUpdate(playerCB, dt)
    assert(playerCB.timeText.text == "1.3",
        "1.25s remaining must format half-up as '1.3', got " .. tostring(playerCB.timeText.text))
    local writesAt125 = playerCB.timeText.setFormattedTextCalls
    now = 550.76 -- remaining = 1.24 -> must round to 1.2
    onUpdate(playerCB, dt)
    assert(playerCB.timeText.text == "1.2" and playerCB.timeText.setFormattedTextCalls == writesAt125 + 1,
        "1.24s remaining must transition cleanly to '1.2', got " .. tostring(playerCB.timeText.text))
    cbSettings.player.castbar.showTimeText = false
    playerCB.timeText:Hide()
    local writesBeforeHide = playerCB.timeText.setFormattedTextCalls
    now = 551.10
    onUpdate(playerCB, dt)
    assert(playerCB.timeText.setFormattedTextCalls == writesBeforeHide,
        "hidden timeText must skip SetFormattedText writes")
    cbSettings.player.castbar.showTimeText = true
    playerCB.timeText:Show()

    -- 8B. Empowered AdjustEmpoweredEndTime (hoisted pcall: plain, secret, error)
    now = 600.0
    castState.casting.player = nil
    castState.channel.player = { "Fire Breath", "Fire Breath", 135812, 600000, 602500, false, false, 357208, false, 3 }
    castState.empowerHoldMS = 750
    playerCB:Cast(357208, true, true)
    assert(math.abs(playerCB.endTime - 603.25) < 0.001,
        "AdjustEmpoweredEndTime must add plain hold time in seconds (got " .. tostring(playerCB.endTime) .. ")")

    castState.empowerHoldMS = SecretSentinel.MakeSecretSentinel()
    playerCB:Cast(357208, true, true)
    assert(math.abs(playerCB.endTime - 602.5) < 0.001,
        "secret hold time must keep base endTime without throwing")

    castState.empowerHoldError = true
    playerCB:Cast(357208, true, true)
    assert(math.abs(playerCB.endTime - 602.5) < 0.001,
        "throwing GetUnitEmpowerHoldAtMaxTime must keep base endTime")
    castState.empowerHoldError = nil
    castState.channel.player = nil

    -- 8C. Timer-driven castbar with plain durationObj + visible timeText:
    --     getter polled at <= 20 Hz, SetFormattedText called at ~10 Hz
    local remNow = 2.0
    local getterCalls = 0
    local plainDurObj = {
        GetRemainingDuration = function()
            getterCalls = getterCalls + 1
            return remNow
        end,
    }
    local secretSpell = SecretSentinel.MakeSecretSentinel()
    local secretStart = SecretSentinel.MakeSecretSentinel()
    local secretEnd = SecretSentinel.MakeSecretSentinel()

    now = 700.0
    castState.casting.target = { secretSpell, secretSpell, 135812, secretStart, secretEnd, false, "tcast1", false, 999 }
    castState.castDuration.target = plainDurObj
    targetCB.timeText:Show()
    cbSettings.target.castbar.showTimeText = true
    targetCB:Cast(999, false, true)
    assert(targetCB.timerDriven == true, "secret timing with durationObj must enter timerDriven mode")
    assert(targetCB.statusBar.setTimerDurationCalls >= 1, "C-side SetTimerDuration must be called")
    assert(targetCB:GetScript("OnUpdate") ~= nil,
        "timerDriven castbar with visible timeText + readable durationObj must keep OnUpdate active")

    getterCalls = 0
    targetCB.timeText.setFormattedTextCalls = 0
    local targetOnUpdate = targetCB:GetScript("OnUpdate")
    for _ = 1, 120 do
        remNow = remNow - dt
        targetOnUpdate(targetCB, dt)
    end
    assert(getterCalls <= 22,
        "timerDriven durationObj getter must be throttled to <= 20 Hz (got " .. getterCalls .. " over 120 frames)")
    assert(targetCB.timeText.setFormattedTextCalls >= 9 and targetCB.timeText.setFormattedTextCalls <= 12,
        "timerDriven plain remaining must deduplicate SetFormattedText to ~10 Hz (got "
        .. targetCB.timeText.setFormattedTextCalls .. ")")

    -- 8D. Timer-driven durationObj whose GetRemainingDuration returns a SECRET number:
    --     MUST NOT throw under SecretSentinel.LoadInstrumented, MUST forward to SetFormattedText throttled
    local secretRem = SecretSentinel.MakeSecretSentinel()
    local secretRemGetterCalls = 0
    local secretRemDurObj = {
        GetRemainingDuration = function()
            secretRemGetterCalls = secretRemGetterCalls + 1
            return secretRem
        end,
    }
    castState.castDuration.target = secretRemDurObj
    targetCB:Cast(999, false, true)
    assert(targetCB:GetScript("OnUpdate") ~= nil, "secret remaining still needs throttled sink-forward OnUpdate")
    secretRemGetterCalls = 0
    targetCB.timeText.setFormattedTextCalls = 0
    targetOnUpdate = targetCB:GetScript("OnUpdate")
    for _ = 1, 120 do
        targetOnUpdate(targetCB, dt)
    end
    assert(secretRemGetterCalls >= 15 and secretRemGetterCalls <= 22
        and targetCB.timeText.setFormattedTextCalls == secretRemGetterCalls,
        "secret remaining must forward to SetFormattedText at ~20 Hz without Lua math/compare (got "
        .. secretRemGetterCalls .. ")")

    -- 8D2. Stale _lastTextRounded cache invalidation across plain -> secret -> plain (3.0 -> secret -> 2.98)
    local seqRem = 3.0
    local seqDurObj = {
        GetRemainingDuration = function() return seqRem end,
    }
    castState.castDuration.target = seqDurObj
    targetCB:Cast(999, false, true)
    assert(targetCB.timeText.text == "3.0", "initial plain remaining should display '3.0'")
    targetOnUpdate = targetCB:GetScript("OnUpdate")
    seqRem = secretRem
    targetOnUpdate(targetCB, 0.06)
    assert(targetCB.timeText.text == "<secret-formatted>", "secret remaining should forward to SetFormattedText")
    seqRem = 2.98 -- rounds to 30 (same tenth as 3.0), MUST overwrite secret-formatted text!
    targetOnUpdate(targetCB, 0.06)
    assert(targetCB.timeText.text == "3.0",
        "plain 2.98 after secret remaining must rewrite '3.0' (got " .. tostring(targetCB.timeText.text) .. ")")

    -- 8D3. durationObj with no getter clears stale text and parks
    castState.castDuration.target = {}
    targetCB:Cast(999, false, true)
    assert(targetCB.timeText.text == "" and targetCB:GetScript("OnUpdate") == nil,
        "durationObj with no getter must clear stale timeText and park OnUpdate")

    -- 8E. Timer-driven castbar with SECRET durationObj -> clears timeText once AND parks OnUpdate!
    local secretDurObj = SecretSentinel.MakeSecretSentinel()
    castState.castDuration.target = secretDurObj
    targetCB.statusBar.setTimerDurationCalls = 0
    targetCB:Cast(999, false, true)
    assert(targetCB.timerDriven == true and targetCB.statusBar.setTimerDurationCalls == 1,
        "secret durationObj must still feed C-side SetTimerDuration")
    assert(targetCB.timeText.text == "", "secret durationObj must clear timeText")
    assert(targetCB:GetScript("OnUpdate") == nil,
        "timerDriven castbar with secret durationObj must park OnUpdate completely")

    -- UNIT_SPELLCAST_STOP tears down parked castbar cleanly
    castState.casting.target = nil
    castState.castDuration.target = nil
    targetCB.scripts.OnEvent(targetCB, "UNIT_SPELLCAST_STOP", "target", "tcast1", 999)
    assert(not targetCB:IsVisible(), "UNIT_SPELLCAST_STOP must hide parked timerDriven castbar")

    -- 8F. Timer-driven castbar with showTimeText = false -> parks OnUpdate;
    --     toggling showTimeText = true live via ApplyLiveCastbarSettings resumes OnUpdate!
    castState.casting.target = { secretSpell, secretSpell, 135812, secretStart, secretEnd, false, "tcast2", false, 999 }
    castState.castDuration.target = plainDurObj
    cbSettings.target.castbar.showTimeText = false
    targetCB:UpdateCastbarElements()
    targetCB:Cast(999, false, true)
    assert(targetCB:GetScript("OnUpdate") == nil,
        "timerDriven castbar with hidden timeText must park OnUpdate")

    cbSettings.target.castbar.showTimeText = true
    QUI_Castbar:ApplyLiveCastbarSettings(targetCB, "target", cbSettings.target.castbar)
    assert(targetCB:GetScript("OnUpdate") ~= nil,
        "enabling showTimeText live during timerDriven cast must resume OnUpdate")

    cbSettings.target.castbar.showTimeText = false
    QUI_Castbar:ApplyLiveCastbarSettings(targetCB, "target", cbSettings.target.castbar)
    assert(targetCB:GetScript("OnUpdate") == nil,
        "disabling showTimeText live during timerDriven cast must re-park OnUpdate")

    -- 8F2. Channel ticks prevent parking while enabled; disabling showChannelTicks mid-channel allows parking!
    targetCB.channelTickPositions = { 0.25, 0.5, 0.75 }
    cbSettings.target.castbar.showChannelTicks = true
    QUI_Castbar:ApplyLiveCastbarSettings(targetCB, "target", cbSettings.target.castbar)
    assert(targetCB:GetScript("OnUpdate") ~= nil,
        "active visible channel ticks must keep timerDriven OnUpdate unparked")
    cbSettings.target.castbar.showChannelTicks = false
    QUI_Castbar:ApplyLiveCastbarSettings(targetCB, "target", cbSettings.target.castbar)
    assert(targetCB:GetScript("OnUpdate") == nil,
        "hiding channel ticks mid-channel must allow timerDriven castbar to park")
    targetCB.channelTickPositions = nil
    cbSettings.target.castbar.showChannelTicks = true
    castState.casting.target = nil
    castState.castDuration.target = nil
    targetCB.scripts.OnEvent(targetCB, "UNIT_SPELLCAST_STOP", "target", "tcast2", 999)
    assert(not targetCB:IsVisible())

    -- 8F3. targettarget castbar must NOT park (WoW fires no UNIT_SPELLCAST_* for compound tokens)
    unitState.exists.targettarget = true
    castState.casting.targettarget = { secretSpell, secretSpell, 135812, secretStart, secretEnd, false, "tot1", false, 999 }
    castState.castDuration.targettarget = plainDurObj
    totCB:Cast(999, false, true)
    assert(totCB:IsVisible() and totCB:GetScript("OnUpdate") ~= nil,
        "targettarget timerDriven castbar must stay unparked so cast end hides it")
    castState.casting.targettarget = nil
    castState.castDuration.targettarget = nil
    totCB:GetScript("OnUpdate")(totCB, 0.05)
    assert(not totCB:IsVisible(), "targettarget castbar must hide when cast ends")

    -- 8F4. pet castbar registers UNIT_PET and hides when pet disappears without SPELLCAST_STOP
    assert(petCB.unitEvents.UNIT_PET and petCB.unitEvents.UNIT_PET[1] == "player",
        "pet castbar must RegisterUnitEvent('UNIT_PET', 'player')")
    unitState.exists.pet = true
    castState.casting.pet = { secretSpell, secretSpell, 135812, secretStart, secretEnd, false, "pet1", false, 999 }
    castState.castDuration.pet = secretDurObj
    petCB:Cast(999, false, true)
    assert(petCB:IsVisible() and petCB:GetScript("OnUpdate") == nil)
    unitState.exists.pet = false
    castState.casting.pet = nil
    castState.castDuration.pet = nil
    petCB.scripts.OnEvent(petCB, "UNIT_PET", "player")
    flushAfterTimers(2)
    assert(not petCB:IsVisible(), "pet disappearing without SPELLCAST_STOP must hide parked pet castbar")
    unitState.exists.pet = true

    -- 8F5. target disappears while CheckAllowProtectedFunctions denies access -> combat-safe teardown
    unitState.exists.target = true
    castState.casting.target = { secretSpell, secretSpell, 135812, secretStart, secretEnd, false, "tcast3", false, 999 }
    castState.castDuration.target = secretDurObj
    targetCB:Cast(999, false, true)
    assert(targetCB:IsVisible() and targetCB:GetScript("OnUpdate") == nil)
    allowProtected = false
    unitState.exists.target = false
    castState.casting.target = nil
    castState.castDuration.target = nil
    targetCB.scripts.OnEvent(targetCB, "PLAYER_TARGET_CHANGED")
    assert(not targetCB:IsVisible(),
        "target disappearing while protected functions are denied must tear down parked castbar")
    allowProtected = true
    unitState.exists.target = true

    -- 8F6. Target changes while cast activity is temporarily unreadable through deferred check, then becomes idle
    castState.casting.target = { secretSpell, secretSpell, 135812, secretStart, secretEnd, false, "tcast4", false, 999 }
    castState.castDuration.target = secretDurObj
    targetCB:Cast(999, false, true)
    assert(targetCB:IsVisible() and targetCB:GetScript("OnUpdate") == nil)
    -- Swap to unreadable target (spellName secret, no durationObj -> castKnown=false, ReadCastActivity unreadable)
    castState.casting.target = { secretSpell, secretSpell, 135812, secretStart, secretEnd, false, "tcast4b", false, 999 }
    castState.castDuration.target = nil
    afterTimers = {}
    targetCB.scripts.OnEvent(targetCB, "PLAYER_TARGET_CHANGED")
    flushAfterTimers(2) -- still unreadable during first checks
    assert(targetCB:IsVisible(), "unreadable cast activity should defer hide rather than misclassify")
    -- Now target becomes readable & idle -> bounded retry hides it!
    castState.casting.target = nil
    flushAfterTimers(2)
    assert(not targetCB:IsVisible(),
        "target becoming idle after temporarily unreadable deferred check must hide parked castbar")

    -- 8F7. Focus loses cast without STOP event -> shared 4 Hz parked watchdog tears down and stops itself
    unitState.exists.focus = true
    castState.casting.focus = { secretSpell, secretSpell, 135812, secretStart, secretEnd, false, "fcast1", false, 999 }
    castState.castDuration.focus = secretDurObj
    focusCB:Cast(999, false, true)
    assert(focusCB:IsVisible() and focusCB:GetScript("OnUpdate") == nil)
    castState.casting.focus = nil
    castState.castDuration.focus = nil
    assert(tickParkedWatchdog() >= 1, "parked castbar watchdog must run while castbars are parked")
    assert(not focusCB:IsVisible(), "parked castbar watchdog must tear down idle focus castbar")
    assert(tickParkedWatchdog() == 0, "parked castbar watchdog must self-cancel to 0 Hz when no castbars are parked")

    -- 8G. BossCastBar: secret durationObj parks OnUpdate AND INSTANCE_ENCOUNTER_ENGAGE_UNIT despawn / slot replace / denied STOP!
    unitState.exists.boss1 = true
    castState.casting.boss1 = { secretSpell, secretSpell, 135812, secretStart, secretEnd, false, "bcast1", false, 888 }
    castState.castDuration.boss1 = secretDurObj
    bossCB.statusBar.setTimerDurationCalls = 0
    bossCB:Cast(true)
    assert(bossCB.timerDriven == true and bossCB.statusBar.setTimerDurationCalls == 1,
        "boss secret durationObj must drive C-side SetTimerDuration")
    assert(bossCB:IsVisible(), "boss castbar should be visible during active secret cast")
    assert(bossCB:GetScript("OnUpdate") == nil,
        "boss timerDriven castbar with secret durationObj must park OnUpdate")

    -- Boss slot replaced by an idle boss while UnitExists("boss1") stays true!
    castState.casting.boss1 = nil
    castState.castDuration.boss1 = nil
    afterTimers = {}
    local despawnFrames = 0
    for _, f in ipairs(createdFrames) do
        if f.events.INSTANCE_ENCOUNTER_ENGAGE_UNIT and f.scripts.OnEvent then
            despawnFrames = despawnFrames + 1
            f.scripts.OnEvent(f, "INSTANCE_ENCOUNTER_ENGAGE_UNIT")
        end
    end
    flushAfterTimers(2)
    assert(despawnFrames >= 1, "boss castbar despawn watcher must be registered")
    assert(not bossCB:IsVisible(),
        "boss slot replacement by idle unit during parked cast must hide boss castbar")

    -- Boss receives SPELLCAST_STOP while CheckAllowProtectedFunctions is denied and activity is idle
    castState.casting.boss1 = { secretSpell, secretSpell, 135812, secretStart, secretEnd, false, "bcast1b", false, 888 }
    castState.castDuration.boss1 = secretDurObj
    bossCB:Cast(true)
    assert(bossCB:IsVisible() and bossCB:GetScript("OnUpdate") == nil)
    allowProtected = false
    castState.casting.boss1 = nil
    castState.castDuration.boss1 = nil
    bossCB.scripts.OnEvent(bossCB, "UNIT_SPELLCAST_STOP", "boss1")
    assert(not bossCB:IsVisible(),
        "boss SPELLCAST_STOP while protected access is denied must hide parked boss castbar")
    allowProtected = true

    -- Boss despawns -> central bossCastDespawnFrame tears down parked boss castbar immediately!
    castState.casting.boss1 = { secretSpell, secretSpell, 135812, secretStart, secretEnd, false, "bcast1c", false, 888 }
    castState.castDuration.boss1 = secretDurObj
    bossCB:Cast(true)
    assert(bossCB:IsVisible() and bossCB:GetScript("OnUpdate") == nil)
    unitState.exists.boss1 = false
    for _, f in ipairs(createdFrames) do
        if f.events.INSTANCE_ENCOUNTER_ENGAGE_UNIT and f.scripts.OnEvent then
            f.scripts.OnEvent(f, "INSTANCE_ENCOUNTER_ENGAGE_UNIT")
        end
    end
    assert(not bossCB:IsVisible(),
        "boss despawn during parked timerDriven cast must hide boss castbar via INSTANCE_ENCOUNTER_ENGAGE_UNIT")
    assert(tickParkedWatchdog() == 0, "boss teardown must stop parked watchdog when no castbars remain parked")

    -- 8H. BossCastBar normal cast: 120 FPS time-text deduplication
    unitState.exists.boss1 = true
    now = 800.0
    castState.casting.boss1 = { "Shadow Bolt", "Shadow Bolt", 135812, 800000, 802000, false, "bcast2", false, 686 }
    castState.castDuration.boss1 = nil
    cbSettings.boss.castbar.showTimeText = true
    bossCB:UpdateCastbarElements()
    bossCB:Cast(true)
    assert(bossCB:GetScript("OnUpdate") ~= nil, "normal boss cast must run OnUpdate")
    bossCB.timeText.setFormattedTextCalls = 0
    local bossOnUpdate = bossCB:GetScript("OnUpdate")
    for _ = 1, 239 do
        now = now + dt
        bossOnUpdate(bossCB, dt)
    end
    assert(bossCB.timeText.setFormattedTextCalls >= 18 and bossCB.timeText.setFormattedTextCalls <= 22,
        "boss 120 FPS 2.0s cast must deduplicate timeText to ~20 writes (got "
        .. bossCB.timeText.setFormattedTextCalls .. ")")

    -- 8I. Secret icon texture IDs on pet & boss replacement handlers (UNIT_PET + INSTANCE_ENCOUNTER_ENGAGE_UNIT)
    local secretTex = SecretSentinel.MakeSecretSentinel()
    cbSettings.pet.castbar.showIcon = true
    cbSettings.boss.castbar.showIcon = true
    unitState.exists.pet = true
    castState.casting.pet = { secretSpell, secretSpell, 135812, secretStart, secretEnd, false, "petOld", false, 999 }
    castState.castDuration.pet = plainDurObj
    petCB:Cast(999, false, true)
    castState.casting.pet = { secretSpell, secretSpell, secretTex, secretStart, secretEnd, false, "petNew", false, 1000 }
    castState.castDuration.pet = plainDurObj
    local okPetTex, errPetTex = pcall(petCB.scripts.OnEvent, petCB, "UNIT_PET", "player")
    assert(okPetTex, "UNIT_PET replacement with secret texture ID must not throw: " .. tostring(errPetTex))
    assert(petCB.iconTexture.texture == secretTex, "pet castbar must forward secret texture ID to iconTexture:SetTexture")

    unitState.exists.boss1 = true
    castState.casting.boss1 = { secretSpell, secretSpell, 135812, secretStart, secretEnd, false, "bOld", false, 888 }
    castState.castDuration.boss1 = plainDurObj
    bossCB:Cast(true)
    castState.casting.boss1 = { secretSpell, secretSpell, secretTex, secretStart, secretEnd, false, "bNew", false, 889 }
    castState.castDuration.boss1 = plainDurObj
    for _, f in ipairs(createdFrames) do
        if f.events.INSTANCE_ENCOUNTER_ENGAGE_UNIT and f.scripts.OnEvent then
            local okBossTex, errBossTex = pcall(f.scripts.OnEvent, f, "INSTANCE_ENCOUNTER_ENGAGE_UNIT")
            assert(okBossTex,
                "INSTANCE_ENCOUNTER_ENGAGE_UNIT replacement with secret texture ID must not throw: " .. tostring(errBossTex))
        end
    end
    assert(bossCB.iconTexture.texture == secretTex, "boss castbar must forward secret texture ID to iconTexture:SetTexture")
    castState.casting.pet = nil
    castState.castDuration.pet = nil
    petCB.scripts.OnEvent(petCB, "UNIT_SPELLCAST_STOP", "pet", "petNew", 1000)

    -- 8J. Boss timer-driven countdown stays unparked & updates after live settings table replacement
    local bossRem = 3.2
    local bossDurObj = { GetRemainingDuration = function() return bossRem end }
    cbSettings.boss.castbar.showTimeText = false
    bossCB:UpdateCastbarElements()
    castState.casting.boss1 = { secretSpell, secretSpell, 135812, secretStart, secretEnd, false, "bLive", false, 890 }
    castState.castDuration.boss1 = bossDurObj
    bossCB:Cast(true)
    assert(bossCB:GetScript("OnUpdate") == nil, "boss timerDriven cast with showTimeText=false must park")
    -- Replace the entire boss castbar settings table with a brand-new table enabling showTimeText
    cbSettings.boss.castbar = {
        enabled = true,
        width = 200,
        height = 16,
        borderSize = 1,
        showIcon = true,
        iconSize = 16,
        iconScale = 1,
        showSpellText = true,
        showTimeText = true,
        color = { 1, 0.7, 0, 1 },
        bgColor = { 0.15, 0.15, 0.15, 1 },
        texture = "Flat",
    }
    QUI_Castbar:RefreshBossCastbar(bossCB, "boss1", cbSettings.boss.castbar, bossUF)
    assert(bossCB:GetScript("OnUpdate") ~= nil, "RefreshBossCastbar enabling showTimeText must resume OnUpdate")
    local liveBossOnUpdate = bossCB:GetScript("OnUpdate")
    liveBossOnUpdate(bossCB, 0.06)
    assert(bossCB.timeText.text == "3.2", "boss timerDriven timeText must display 3.2, got " .. tostring(bossCB.timeText.text))
    assert(bossCB:GetScript("OnUpdate") ~= nil,
        "BossCastBar_OnUpdate must resolve replaced settings table and stay unparked (unreadable branch)")
    bossRem = 2.0
    liveBossOnUpdate(bossCB, 0.06)
    assert(bossCB.timeText.text == "2.0",
        "boss timerDriven timeText must update to 2.0 after settings replacement, got " .. tostring(bossCB.timeText.text))
    -- Also verify readable branch stays unparked with replaced settings table
    castState.casting.boss1 = { "Shadow Bolt", "Shadow Bolt", 135812, secretStart, secretEnd, false, "bLive", false, 890 }
    bossRem = 1.25 -- verifies half-up rounding in timer-driven UpdateTimerDrivenTimeText too!
    liveBossOnUpdate(bossCB, 0.06)
    assert(bossCB.timeText.text == "1.3" and bossCB:GetScript("OnUpdate") ~= nil,
        "BossCastBar_OnUpdate readable branch must stay unparked and round 1.25->1.3, got " .. tostring(bossCB.timeText.text))
    castState.casting.boss1 = nil
    castState.castDuration.boss1 = nil
    bossCB.scripts.OnEvent(bossCB, "UNIT_SPELLCAST_STOP", "boss1")

    -- 8K. Unreadable-cast retry must NOT hide or clear OnUpdate of a newer player GCD
    now = 900.0
    inCombat = true
    cbSettings.player.castbar.showGCD = true
    cbSettings.player.castbar.showGCDMelee = true
    C_Spell.GetSpellCooldown = function()
        return { startTime = now, duration = 1.5, isEnabled = true }
    end
    IsSpellKnownOrOverridesKnown = function() return true end
    -- Unreadable player cast triggers HandleNoCast + schedules retry
    castState.casting.player = { secretSpell, secretSpell, 135812, secretStart, secretEnd, false, "pUnr", false, 133 }
    castState.castDuration.player = nil
    afterTimers = {}
    playerCB.scripts.OnEvent(playerCB, "UNIT_SPELLCAST_DELAYED", "player", "pUnr", 133)
    -- First CheckIdle fires while cast is still unreadable -> schedules 0.2s retry
    flushAfterTimers(1)
    assert(#afterTimers >= 1, "unreadable player cast must schedule a retry CheckIdle")
    -- Now player is idle and triggers a valid GCD via UNIT_SPELLCAST_SUCCEEDED
    castState.casting.player = nil
    playerCB.scripts.OnEvent(playerCB, "UNIT_SPELLCAST_SUCCEEDED", "player", "pGcd", 133)
    assert(playerCB.isGCD == true and playerCB:IsVisible() and playerCB:GetScript("OnUpdate") ~= nil,
        "UNIT_SPELLCAST_SUCCEEDED in combat must start GCD display")
    -- Flush the stale HandleNoCast retry! Must NOT hide or clear OnUpdate of the active GCD
    flushAfterTimers(3)
    assert(playerCB.isGCD == true and playerCB:IsVisible() and playerCB:GetScript("OnUpdate") ~= nil,
        "stale unreadable-cast retry must NOT cancel or hide a newer active player GCD")
    -- Clean up GCD
    now = 902.0
    playerCB:GetScript("OnUpdate")(playerCB, 0.05)
    assert(not playerCB.isGCD and not playerCB:IsVisible())
    cbSettings.player.castbar.showGCD = false
    inCombat = false

    -- 8L. Additional mutation-catching coverage:
    --     (a) Watchdog does NOT tear down parked castbar while ReadCastActivity is unreadable
    castState.casting.focus = { secretSpell, secretSpell, 135812, secretStart, secretEnd, false, "fWatch", false, 999 }
    castState.castDuration.focus = secretDurObj
    focusCB:Cast(999, false, true)
    assert(focusCB:IsVisible() and focusCB:GetScript("OnUpdate") == nil)
    assert(tickParkedWatchdog() >= 1 and focusCB:IsVisible(),
        "parked watchdog must NOT tear down castbar when cast activity is unreadable")
    --     (b) UNIT_SPELLCAST_INTERRUPTED tears down parked castbar
    castState.casting.focus = nil
    castState.castDuration.focus = nil
    focusCB.scripts.OnEvent(focusCB, "UNIT_SPELLCAST_INTERRUPTED", "focus", "fWatch", 999)
    assert(not focusCB:IsVisible(), "UNIT_SPELLCAST_INTERRUPTED must tear down parked castbar")
    assert(tickParkedWatchdog() == 0, "watchdog must stop after interrupt teardown")

    --     (c) Stale HandleNoCast timer invalidated by starting a new cast (retry gen guard)
    castState.casting.target = nil
    castState.castDuration.target = nil
    afterTimers = {}
    targetCB:Cast(999, false, true) -- queues CheckIdle (gen N)
    assert(#afterTimers >= 1)
    castState.casting.target = { secretSpell, secretSpell, 135812, secretStart, secretEnd, false, "tGen", false, 999 }
    castState.castDuration.target = secretDurObj
    targetCB:Cast(999, false, true) -- bumps _noCastCheckGen to N+1
    castState.casting.target = nil -- even if idle now, old gen N timer must be ignored!
    flushAfterTimers(2)
    assert(targetCB:IsVisible(), "stale HandleNoCast timer with superseded _noCastCheckGen must be ignored")
    targetCB.scripts.OnEvent(targetCB, "UNIT_SPELLCAST_STOP", "target", "tGen", 999)
    assert(not targetCB:IsVisible())

    --     (d) Pinned castbar stays unparked even when showTimeText=false and durationObj is secret
    local restrictedTarget = newRegion("Frame", "MockRestrictedTarget", UIParent)
    restrictedTarget.anchoringRestricted = true
    cbNs.Helpers.FrameMutationRestricted = function(f) return f and f.anchoringRestricted == true end
    cbNs.Helpers.PinFrameToTargetAbsolute = function() return true end
    cbSettings.target.castbar.anchor = "unitframe"
    cbSettings.target.castbar.showTimeText = false
    local pinnedCB = assert(QUI_Castbar:CreateCastbar(restrictedTarget, "target", "target"))
    castState.casting.target = { secretSpell, secretSpell, 135812, secretStart, secretEnd, false, "tPin", false, 999 }
    castState.castDuration.target = secretDurObj
    pinnedCB:Cast(999, false, true)
    assert(pinnedCB:GetScript("OnUpdate") ~= nil,
        "pinned castbar must stay unparked so RefreshPinnedCastbar runs while casting")
    QUI_Castbar.DestroyCastbar(pinnedCB)
    cbSettings.target.castbar.anchor = "none"

    --     (e) UpdateCastbarVisuals initial half-up rounding (1.25s remaining -> "1.3")
    now = 950.0
    cbSettings.player.castbar.showTimeText = true
    castState.casting.player = { "Fireball", "Fireball", 135812, 950000, 951250, false, "pRnd", false, 133 }
    playerCB:Cast(133, false, true)
    assert(playerCB.timeText.text == "1.3",
        "UpdateCastbarVisuals must round 1.25s half-up to '1.3', got " .. tostring(playerCB.timeText.text))
    castState.casting.player = nil
    playerCB.scripts.OnEvent(playerCB, "UNIT_SPELLCAST_STOP", "player", "pRnd", 133)

    -- 8M. Integrated UnitFrames + Castbar boss combat refresh with denied CheckAllowProtectedFunctions:
    --     must NOT throw on SetHeight, MUST queue deferred combat refresh, and MUST apply new height on regen!
    local coupledProfile = {
        general = profileDB.general,
        quiUnitFrames = {
            general = profileDB.quiUnitFrames.general,
            boss = {
                enabled = true,
                width = 200,
                height = 32,
                showName = true,
                showHealth = true,
                showLevel = true,
                showPowerBar = false,
                showPowerText = false,
                showInlineToT = false,
                absorbs = { enabled = false },
                targetMarker = { enabled = false },
                classificationIcon = { enabled = false },
                targetHighlight = { enabled = false },
                range = { enabled = false },
                auras = {},
                castbar = {
                    enabled = true,
                    width = 200,
                    height = 16,
                    borderSize = 1,
                    showIcon = true,
                    iconSize = 16,
                    iconScale = 1,
                    showSpellText = true,
                    showTimeText = true,
                    color = { 1, 0.7, 0, 1 },
                    bgColor = { 0.15, 0.15, 0.15, 1 },
                    texture = "Flat",
                },
            },
        },
    }
    local coupledNs = {
        L = ns.L,
        LSM = ns.LSM,
        Addon = {
            db = { profile = coupledProfile },
            PixelRound = ns.Addon.PixelRound,
            Pixels = ns.Addon.Pixels,
            GetPixelSize = ns.Addon.GetPixelSize,
            Scale = ns.Addon.Scale,
            SetSnappedPoint = ns.Addon.SetSnappedPoint,
            GetHUDFrameLevel = ns.Addon.GetHUDFrameLevel,
            SetPixelPerfectSize = ns.Addon.SetPixelPerfectSize,
            SetPixelPerfectHeight = ns.Addon.SetPixelPerfectHeight,
            SetPixelPerfectPoint = ns.Addon.SetPixelPerfectPoint,
            ApplyPixelSnapping = noop,
            ApplyFont = ns.Addon.ApplyFont,
        },
        Classification = ns.Classification,
        SafeCall = ns.SafeCall,
        SafeCallMethod = ns.SafeCallMethod,
        SafeCallMethodIfPresent = ns.SafeCallMethodIfPresent,
        Helpers = {
            IsSecretValue = ns.Helpers.IsSecretValue,
            SafeValue = ns.Helpers.SafeValue,
            SafeToNumber = ns.Helpers.SafeToNumber,
            CreateStateTable = ns.Helpers.CreateStateTable,
            CreateDBGetter = function(key)
                return function() return coupledProfile[key] end
            end,
            GetCore = function() return { db = { profile = coupledProfile } } end,
            GetGeneralFont = ns.Helpers.GetGeneralFont,
            GetGeneralFontOutline = ns.Helpers.GetGeneralFontOutline,
            EnsureDefaults = ns.Helpers.EnsureDefaults,
            ApplyFontWithFallback = ns.Helpers.ApplyFontWithFallback,
            ApplyBarStyle = ns.Helpers.ApplyBarStyle,
            SetFrameBackdropColor = ns.Helpers.SetFrameBackdropColor,
            SetFrameBackdropBorderColor = ns.Helpers.SetFrameBackdropBorderColor,
            GetSkinBgColor = ns.Helpers.GetSkinBgColor,
            GetSkinBorderColor = ns.Helpers.GetSkinBorderColor,
            GetUnitDisplayName = ns.Helpers.GetUnitDisplayName,
            GetLevelTextColor = ns.Helpers.GetLevelTextColor,
            IsLayoutModeActive = function() return false end,
            IsEditModeActive = function() return false end,
        },
        UIKit = ns.UIKit,
    }
    dofile("tools/_combat_queue.lua")(coupledNs)
    local coupledFramesStart = #createdFrames
    assert(SecretSentinel.LoadInstrumented("QUI_UnitFrames/unitframes/castbar.lua"))("QUI", coupledNs)
    assert(SecretSentinel.LoadInstrumented("QUI_UnitFrames/unitframes/unitframes.lua"))("QUI", coupledNs)
    coupledNs.QUI_UnitFrames.SetupAuraTracking = noop
    coupledNs.QUI_UnitFrames.HideBlizzardFrames = noop
    coupledNs.QUI_UnitFrames.HideBlizzardCastbars = noop
    coupledNs.QUI_UnitFrames:Initialize()
    local cBossCB = assert(coupledNs.QUI_UnitFrames.castbars.boss1, "coupled Initialize must create boss1 castbar")
    assert(cBossCB:GetHeight() == 16)
    -- Guard SetHeight to throw whenever protected access is denied in combat (exact WoW behavior!)
    local origBossSetHeight = cBossCB.SetHeight
    cBossCB.SetHeight = function(self, h)
        if inCombat and not allowProtected then
            error("ADDON_ACTION_BLOCKED: protected SetHeight during combat")
        end
        return origBossSetHeight(self, h)
    end
    inCombat = true
    allowProtected = false
    coupledProfile.quiUnitFrames.boss.castbar.height = 30
    coupledProfile.quiUnitFrames.boss.castbar.color = { 0.2, 0.9, 0.4, 1 }
    local okBossCombat, errBossCombat = pcall(coupledNs.QUI_UnitFrames.RefreshFrame, coupledNs.QUI_UnitFrames, "boss")
    assert(okBossCombat,
        "boss RefreshFrame in combat with denied protected access must NOT throw: " .. tostring(errBossCombat))
    assert(cBossCB:GetHeight() == 16, "protected SetHeight must be deferred during combat")
    assert(cBossCB.customColor[2] == 0.9, "non-protected live color update must still apply in combat")
    -- Exit combat and fire PLAYER_REGEN_ENABLED on the coupled combat-refresh frame
    inCombat = false
    allowProtected = true
    castState.casting.boss1 = nil
    castState.castDuration.boss1 = nil
    for idx = coupledFramesStart + 1, #createdFrames do
        local f = createdFrames[idx]
        if f.events.PLAYER_REGEN_ENABLED and f.scripts.OnEvent then
            f.scripts.OnEvent(f, "PLAYER_REGEN_ENABLED")
        end
    end
    local rebuiltBossCB = coupledNs.QUI_UnitFrames.castbars.boss1
    assert(rebuiltBossCB and rebuiltBossCB:GetHeight() == 30,
        "deferred combat refresh on PLAYER_REGEN_ENABLED must apply boss castbar height 30 (got "
        .. tostring(rebuiltBossCB and rebuiltBossCB:GetHeight()) .. ")")

    -- 8N. Round 4 regressions:
    -- (a) Boss refresh whose cast continues through PLAYER_REGEN_ENABLED must queue "boss" (not "boss1")
    --     so cast completion rebuilds with the requested width=270!
    now = 1100.0
    castState.casting.boss1 = { "BossCast", "BossCast", 135812, 1100000, 1105000, false, "bcastR4", false, 888 }
    rebuiltBossCB.scripts.OnEvent(rebuiltBossCB, "UNIT_SPELLCAST_START", "boss1", "bcastR4", 888)
    inCombat = true
    allowProtected = false
    coupledProfile.quiUnitFrames.boss.castbar.width = 270
    coupledNs.QUI_UnitFrames:RefreshFrame("boss")
    inCombat = false
    allowProtected = true
    for idx = coupledFramesStart + 1, #createdFrames do
        local f = createdFrames[idx]
        if f.events.PLAYER_REGEN_ENABLED and f.scripts.OnEvent then
            f.scripts.OnEvent(f, "PLAYER_REGEN_ENABLED")
        end
    end
    assert(rebuiltBossCB._deferredRefreshPending == true and rebuiltBossCB._deferredRefreshKey == "boss",
        "boss refresh during active cast across regen must queue 'boss' (got "
        .. tostring(rebuiltBossCB._deferredRefreshKey) .. ")")
    castState.casting.boss1 = nil
    rebuiltBossCB.scripts.OnEvent(rebuiltBossCB, "UNIT_SPELLCAST_STOP", "boss1", "bcastR4", 888)
    flushAfterTimers(2)
    local postCastBossCB = coupledNs.QUI_UnitFrames.castbars.boss1
    assert(postCastBossCB and postCastBossCB:GetWidth() == 270,
        "post-cast deferred boss refresh must apply width 270 (got "
        .. tostring(postCastBossCB and postCastBossCB:GetWidth()) .. ")")

    -- (b) Standalone player castbar (player UF disabled, frames.player == nil) during combat
    --     must NOT call DestroyCastbar/Hide and must apply geometry after PLAYER_REGEN_ENABLED!
    coupledProfile.quiUnitFrames.player = {
        enabled = false,
        standaloneCastbar = true,
        castbar = {
            enabled = true,
            width = 220,
            height = 18,
            borderSize = 1,
            showIcon = true,
            iconSize = 18,
            iconScale = 1,
            showSpellText = true,
            showTimeText = true,
            color = { 1, 0.7, 0, 1 },
            bgColor = { 0.15, 0.15, 0.15, 1 },
            texture = "Flat",
        },
    }
    coupledNs.QUI_UnitFrames.frames.player = nil
    coupledNs.QUI_UnitFrames:RefreshFrame("player")
    local standaloneCB = assert(coupledNs.QUI_UnitFrames.castbars.player,
        "standalone player castbar must be created OOC when player UF disabled")
    local origStandaloneHide = standaloneCB.Hide
    local standaloneDestroyedInCombat = false
    standaloneCB.Hide = function(self)
        if inCombat and not allowProtected then
            standaloneDestroyedInCombat = true
            error("ADDON_ACTION_BLOCKED: protected Hide on standalone player castbar in combat")
        end
        return origStandaloneHide(self)
    end
    inCombat = true
    allowProtected = false
    coupledProfile.quiUnitFrames.player.castbar.width = 265
    local okStandalone, errStandalone = pcall(coupledNs.QUI_UnitFrames.RefreshFrame, coupledNs.QUI_UnitFrames, "player")
    assert(okStandalone and not standaloneDestroyedInCombat and coupledNs.QUI_UnitFrames.castbars.player == standaloneCB,
        "standalone player castbar RefreshFrame in combat must NOT destroy/Hide: " .. tostring(errStandalone))
    inCombat = false
    allowProtected = true
    for idx = coupledFramesStart + 1, #createdFrames do
        local f = createdFrames[idx]
        if f.events.PLAYER_REGEN_ENABLED and f.scripts.OnEvent then
            f.scripts.OnEvent(f, "PLAYER_REGEN_ENABLED")
        end
    end
    assert(coupledNs.QUI_UnitFrames.castbars.player
        and coupledNs.QUI_UnitFrames.castbars.player:GetWidth() == 265,
        "standalone player castbar must rebuild to width 265 after combat")

    -- (c) Secret spell name replacement with maxLength = 12 (UNIT_PET & INSTANCE_ENCOUNTER_ENGAGE_UNIT)
    cbSettings.pet.castbar.maxLength = 12
    cbSettings.boss.castbar.maxLength = 12
    local sPetSpell = SecretSentinel.MakeSecretSentinel()
    local sBossSpell = SecretSentinel.MakeSecretSentinel()
    now = 1200.0
    castState.casting.pet = { sPetSpell, sPetSpell, 135812, secretStart, secretEnd, false, "petSec", false, 555 }
    castState.castDuration.pet = plainDurObj
    local okPetSec, errPetSec = pcall(petCB.scripts.OnEvent, petCB, "UNIT_PET", "player")
    assert(okPetSec and rawequal(petCB.spellText.text, sPetSpell),
        "secret spell name on UNIT_PET with maxLength=12 must forward directly without throwing: " .. tostring(errPetSec))
    castState.casting.pet = nil
    castState.castDuration.pet = nil

    -- Start boss cast so _quiDesiredVisible == true, then swap to secret spell and fire INSTANCE_ENCOUNTER_ENGAGE_UNIT
    castState.casting.boss1 = { "Initial Boss Cast", "Initial Boss Cast", 135812, 1200000, 1203000, false, "bossInit", false, 556 }
    castState.castDuration.boss1 = plainDurObj
    bossCB.scripts.OnEvent(bossCB, "UNIT_SPELLCAST_START", "boss1", "bossInit", 556)
    assert(bossCB._quiDesiredVisible == true, "boss castbar must be active before INSTANCE_ENCOUNTER_ENGAGE_UNIT")
    castState.casting.boss1 = { sBossSpell, sBossSpell, 135812, secretStart, secretEnd, false, "bossSec", false, 556 }
    local bossDespawnFired = 0
    for idx = 1, #createdFrames do
        local f = createdFrames[idx]
        if f.events.INSTANCE_ENCOUNTER_ENGAGE_UNIT and f.scripts.OnEvent then
            bossDespawnFired = bossDespawnFired + 1
            local okBossSec, errBossSec = pcall(f.scripts.OnEvent, f, "INSTANCE_ENCOUNTER_ENGAGE_UNIT")
            assert(okBossSec, "INSTANCE_ENCOUNTER_ENGAGE_UNIT must survive secret spell name: " .. tostring(errBossSec))
        end
    end
    assert(bossDespawnFired > 0 and rawequal(bossCB.spellText.text, sBossSpell),
        "secret spell name on INSTANCE_ENCOUNTER_ENGAGE_UNIT with maxLength=12 must forward directly")
    castState.castDuration.boss1 = nil

    -- (d) Secret visibility (IsVisible / IsShown on frame & timeText) and secret UnitExists in BossCastBar_OnUpdate
    local savedBossExists = unitState.exists.boss1
    unitState.exists.boss1 = SecretSentinel.MakeSecretSentinel()
    local bossOnU = bossCB:GetScript("OnUpdate")
    if bossOnU then
        local okBossExists, errBossExists = pcall(bossOnU, bossCB, 0.016)
        assert(okBossExists and bossCB._quiDesiredVisible ~= false,
            "BossCastBar_OnUpdate must survive secret UnitExists: " .. tostring(errBossExists))
    end
    unitState.exists.boss1 = savedBossExists
    castState.casting.boss1 = nil
    bossCB.scripts.OnEvent(bossCB, "UNIT_SPELLCAST_STOP", "boss1", "bossSec", 556)

    -- Secret castbar frame:IsShown() during cast startup AND protected target/boss teardown (SetCastbarFrameVisible)
    local origTargetFrameShown = targetCB.IsShown
    targetCB.IsShown = function() return SecretSentinel.MakeSecretSentinel() end
    castState.casting.target = { "SecretShownCast", "SecretShownCast", 135812, 1200000, 1203000, false, "tFrameVis", false, 998 }
    local okStartFrameSec, errStartFrameSec = pcall(targetCB.Cast, targetCB, 998, false, true)
    assert(okStartFrameSec, "SetCastbarFrameVisible(true) must survive secret frame:IsShown(): " .. tostring(errStartFrameSec))
    inCombat = true
    allowProtected = false
    castState.casting.target = nil
    local okStopBlockedSec, errStopBlockedSec = pcall(targetCB.scripts.OnEvent, targetCB, "UNIT_SPELLCAST_STOP", "target", "tFrameVis", 998)
    assert(okStopBlockedSec, "SetCastbarFrameVisible(false) while blocked must survive secret frame:IsShown(): " .. tostring(errStopBlockedSec))
    inCombat = false
    allowProtected = true
    targetCB._quiUseAlphaVisibility = true
    local okStopAlphaSec, errStopAlphaSec = pcall(targetCB.scripts.OnEvent, targetCB, "UNIT_SPELLCAST_STOP", "target", "tFrameVis", 998)
    assert(okStopAlphaSec, "SetCastbarFrameVisible(false) alpha fallback must survive secret frame:IsShown(): " .. tostring(errStopAlphaSec))
    targetCB._quiUseAlphaVisibility = nil
    targetCB.IsShown = origTargetFrameShown

    local origBossFrameShown = bossCB.IsShown
    bossCB.IsShown = function() return SecretSentinel.MakeSecretSentinel() end
    inCombat = true
    allowProtected = false
    castState.casting.boss1 = nil
    local okBossStopSec, errBossStopSec = pcall(bossCB.scripts.OnEvent, bossCB, "UNIT_SPELLCAST_STOP", "boss1", "bossSec", 556)
    assert(okBossStopSec, "boss teardown must survive secret frame:IsShown(): " .. tostring(errBossStopSec))
    -- Enforce short-circuiting: when protectedBlocked is true, IsShown() must not even be called
    bossCB.IsShown = function() error("must not call IsShown when protectedBlocked") end
    local okBossStopShort, errBossStopShort = pcall(bossCB.scripts.OnEvent, bossCB, "UNIT_SPELLCAST_STOP", "boss1", "bossSec2", 556)
    assert(okBossStopShort, "protected teardown must short-circuit before IsShown(): " .. tostring(errBossStopShort))
    inCombat = false
    allowProtected = true
    bossCB.IsShown = origBossFrameShown

    local origTimeShown = targetCB.timeText.IsShown
    targetCB.timeText.IsShown = function() return SecretSentinel.MakeSecretSentinel() end
    castState.casting.target = { secretSpell, secretSpell, 135812, secretStart, secretEnd, false, "tVisSec", false, 999 }
    castState.castDuration.target = plainDurObj
    local okVisCB, errVisCB = pcall(targetCB.Cast, targetCB, 999, false, true)
    assert(okVisCB, "secret timeText:IsShown() in castbar must not throw: " .. tostring(errVisCB))
    targetCB.timeText.IsShown = origTimeShown
    castState.casting.target = nil
    castState.castDuration.target = nil
    targetCB.scripts.OnEvent(targetCB, "UNIT_SPELLCAST_STOP", "target", "tVisSec", 999)

    -- (e) ToT ticker secret IsVisible() AND IsShown() fallback fail-open + alpha < 0.01 park when IsVisible() == true (M17)
    local totF = frames.targettarget
    local origTotVis = totF.IsVisible
    local origTotShown = totF.IsShown
    unitState.exists.target = true
    totF:Hide()
    QUI_UF:SyncToTTicker(false)
    local parkedTickers = activeTickerCount
    totF:Show()
    totF:SetAlpha(1)
    totF.IsVisible = function() return SecretSentinel.MakeSecretSentinel() end
    local okTotSecVis, errTotSecVis = pcall(QUI_UF.SyncToTTicker, QUI_UF, false)
    assert(okTotSecVis and activeTickerCount == parkedTickers + 1,
        "secret totFrame:IsVisible() must fail open and not throw: " .. tostring(errTotSecVis))
    -- Also test IsShown fallback path when IsVisible is absent: plain false parks, secret fails open
    totF.IsVisible = nil
    totF.IsShown = function() return false end
    QUI_UF:SyncToTTicker(false)
    assert(activeTickerCount == parkedTickers,
        "plain false totFrame:IsShown() fallback must park ToT ticker when IsVisible is absent")
    totF.IsShown = function() return SecretSentinel.MakeSecretSentinel() end
    local okTotSecShown, errTotSecShown = pcall(QUI_UF.SyncToTTicker, QUI_UF, false)
    assert(okTotSecShown and activeTickerCount == parkedTickers + 1,
        "secret totFrame:IsShown() fallback must fail open and not throw: " .. tostring(errTotSecShown))
    totF.IsShown = origTotShown
    -- Real WoW: IsVisible() stays true even when alpha == 0; alpha < 0.01 must still park ticker!
    totF.IsVisible = function() return true end
    totF:SetAlpha(0)
    QUI_UF:SyncToTTicker(false)
    assert(activeTickerCount == parkedTickers,
        "alpha < 0.01 must park ToT ticker even when IsVisible() returns true (M17)")
    totF:SetAlpha(1)
    totF.IsVisible = origTotVis
    QUI_UF:SyncToTTicker(false)

    -- (e2) ApplyLiveCastbarSettings: must NOT re-arm deferred refresh during combat, and must preserve numbered boss customColor when settings.color is nil
    local savedBossColor = cbSettings.boss.castbar.color
    local sentinelBossColor = { 0.33, 0.66, 0.99, 1 }
    bossCB.customColor = sentinelBossColor
    bossCB._deferredRefreshPending = nil
    bossCB._deferredRefreshKey = nil
    cbSettings.boss.castbar.color = nil
    inCombat = true
    allowProtected = false
    now = 1250.0
    castState.casting.boss1 = { "CombatBoss", "CombatBoss", 135812, 1250000, 1255000, false, "cbBoss", false, 558 }
    bossCB.scripts.OnEvent(bossCB, "UNIT_SPELLCAST_START", "boss1", "cbBoss", 558)
    bossCB._deferredRefreshPending = nil
    bossCB._deferredRefreshKey = nil
    QUI_Castbar:ApplyLiveCastbarSettings(bossCB, "boss1", cbSettings.boss.castbar)
    assert(bossCB._deferredRefreshPending == nil and bossCB._deferredRefreshKey == nil,
        "ApplyLiveCastbarSettings must NOT arm _deferredRefreshPending/_deferredRefreshKey while InCombatLockdown()")
    assert(bossCB.customColor == sentinelBossColor,
        "ApplyLiveCastbarSettings for numbered boss ('boss1') with nil color must preserve existing customColor")
    inCombat = false
    allowProtected = true
    cbSettings.boss.castbar.color = savedBossColor
    castState.casting.boss1 = nil
    bossCB.scripts.OnEvent(bossCB, "UNIT_SPELLCAST_STOP", "boss1", "cbBoss", 558)

    -- (f) Non-boss combat refresh recovery on PLAYER_REGEN_ENABLED (M04)
    local tgtF = frames.target
    local origTgtW = tgtF:GetWidth()
    inCombat = true
    profileDB.quiUnitFrames.target.width = origTgtW + 35
    QUI_UF:RefreshFrame("target")
    assert(tgtF:GetWidth() == origTgtW, "target frame width change must defer during combat")
    inCombat = false
    for idx = 1, #createdFrames do
        local f = createdFrames[idx]
        if f.events.PLAYER_REGEN_ENABLED and f.scripts.OnEvent then
            f.scripts.OnEvent(f, "PLAYER_REGEN_ENABLED")
        end
    end
    assert(tgtF:GetWidth() == origTgtW + 35,
        "non-boss target frame must apply deferred width on PLAYER_REGEN_ENABLED (M04)")
    assert(not combatQueue.Ticking(), "protected unit frame layout must not wait for a later frame")
    profileDB.quiUnitFrames.target.width = origTgtW
    QUI_UF:RefreshFrame("target")

    -- (g) BossCastBar_OnUpdate live channelFillForward change (M16)
    now = 1300.0
    cbSettings.boss.castbar.channelFillForward = false
    castState.channel.boss1 = { "BossBeam", "BossBeam", 135812, 1300000, 1304000, false, false, 777 }
    bossCB.scripts.OnEvent(bossCB, "UNIT_SPELLCAST_CHANNEL_START", "boss1", nil, 777)
    now = 1301.0 -- 1s elapsed out of 4s: reverse=3.0, forward=1.0
    local bossChanOnU = assert(bossCB:GetScript("OnUpdate"))
    bossChanOnU(bossCB, 0.016)
    local valReverse = bossCB.statusBar.value
    cbSettings.boss.castbar.channelFillForward = true
    bossChanOnU(bossCB, 0.016)
    local valForward = bossCB.statusBar.value
    assert(valReverse > 0.65 and valForward < 0.35,
        ("BossCastBar_OnUpdate must read live channelFillForward (rev=%s fwd=%s)"):format(
            tostring(valReverse), tostring(valForward)))
    castState.channel.boss1 = nil
    bossCB.scripts.OnEvent(bossCB, "UNIT_SPELLCAST_CHANNEL_STOP", "boss1", nil, 777)
end

---------------------------------------------------------------------------
-- 9. Allocation sanity check: zero-closure hot paths stay bounded under GC
---------------------------------------------------------------------------
do
    local pf = frames.player
    profileDB.quiUnitFrames.player.healthDisplayStyle = "missing_value"
    profileDB.quiUnitFrames.player.powerTextFormat = "both"
    unitState.health.player = 65000
    unitState.maxHealth.player = 100000
    unitState.power.player = 45
    unitState.maxPower.player = 100
    unitState.level.player = 80

    -- Warm up JIT/tables
    for _ = 1, 50 do
        pf.scripts.OnEvent(pf, "UNIT_HEALTH", "player")
        pf.scripts.OnEvent(pf, "UNIT_POWER_UPDATE", "player", "MANA")
        pf.scripts.OnEvent(pf, "UNIT_LEVEL", "player")
        pf.scripts.OnEvent(pf, "UNIT_HEAL_PREDICTION", "player")
    end

    recordPoints = false
    local jitWasOn = jit and jit.status and jit.status()
    if jit and jit.off then jit.off() end
    collectgarbage("collect")
    collectgarbage("stop")
    local beforeKB = collectgarbage("count")
    local iters = 500
    for _ = 1, iters do
        pf.scripts.OnEvent(pf, "UNIT_HEALTH", "player")
        pf.scripts.OnEvent(pf, "UNIT_POWER_UPDATE", "player", "MANA")
        pf.scripts.OnEvent(pf, "UNIT_LEVEL", "player")
        pf.scripts.OnEvent(pf, "UNIT_HEAL_PREDICTION", "player")
    end
    local afterKB = collectgarbage("count")
    collectgarbage("restart")
    if jit and jit.on and jitWasOn then jit.on() end
    recordPoints = true
    local bytesPerIter = ((afterKB - beforeKB) * 1024) / iters
    -- With zero inline pcall closures, zero { pcall() } tables, and hoisted fallback colors,
    -- hot event loop allocates near-zero per iteration
    assert(bytesPerIter < 48,
        string.format("expected low allocation per UnitFrame hot-path cycle, got %.1f bytes/iter", bytesPerIter))
end

SecretSentinel.RestoreSecretStub(restoreIsSecret)
print("OK: perf_17_unitframes_test")
