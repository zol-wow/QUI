-- tools/perf_tests/perf_06_scaling_font_test.lua
-- Regression tests & microbenchmarks for Performance Optimization #06:
--   1. core/scaling.lua: GetPixelSize cache, dynamic scale coherence, secret safety
--   2. core/utils.lua: ApplyFontWithFallback memoization, GetFontFamilyObject 3-level
--      cache, LSM revision/HashTable fast path, InvalidateFontCache, GetBorderKeys cache
--   3. core/utils.lua: IsSecretValue direct alias & HasSecretValue (hasanysecretvalues / unrolled fallback)
--
-- Run:
--   lua tools/perf_tests/perf_06_scaling_font_test.lua
--   luajit -joff tools/perf_tests/perf_06_scaling_font_test.lua   (Lua 5.1 interpreter timing)

-- luacheck: globals UIParent GetPhysicalScreenSize GetScreenWidth GetScreenHeight InCombatLockdown
-- luacheck: globals issecretvalue hasanysecretvalues Round wipe C_Timer LibStub CreateFontFamily Enum

local SecretSentinel = dofile("tests/helpers/secret_sentinel.lua")

local function assertNear(actual, expected, msg)
    assert(type(actual) == "number" and math.abs(actual - expected) <= 1e-12,
        string.format("%s (expected %.15g, got %s)", msg, expected, tostring(actual)))
end

local function makeFrame(scale, opts)
    opts = opts or {}
    local f = {
        _scale = scale or 1,
        _parent = opts.parent,
        _forbidden = opts.forbidden == true,
        _ignoreParentScale = opts.ignoreParentScale == true,
        _throws = opts.throws == true,
        _effectiveScaleCalls = 0,
    }
    if opts.hasIsForbidden ~= false then
        function f:IsForbidden()
            return self._forbidden
        end
    end
    function f:SetScale(s)
        self._scale = s
    end
    function f:GetScale()
        return self._scale
    end
    function f:GetParent()
        return self._parent
    end
    function f:SetIgnoreParentScale(v)
        self._ignoreParentScale = v == true
    end
    function f:GetEffectiveScale()
        self._effectiveScaleCalls = self._effectiveScaleCalls + 1
        if self._throws then
            error("forbidden frame measurement")
        end
        if self._secretScale then
            return self._secretScale
        end
        if self._ignoreParentScale or not self._parent then
            return self._scale
        end
        return self._scale * self._parent:GetEffectiveScale()
    end
    return f
end

-- ============================================================================
-- SECTION 1: core/scaling.lua correctness, dynamic coherence & secret safety
-- ============================================================================
do
    local restoreSecret = SecretSentinel.InstallSecretStub()
    local secretScale = SecretSentinel.MakeSecretSentinel()
    local secretUIScale = SecretSentinel.MakeSecretSentinel()

    local physW, physH = 2560, 1440
    local inCombat = false
    local pcallCount = 0
    local realPcall = _G.pcall

    _G.GetPhysicalScreenSize = function() return physW, physH end
    _G.GetScreenWidth = function() return 1920 end
    _G.GetScreenHeight = function() return 1080 end
    _G.InCombatLockdown = function() return inCombat end
    _G.Round = function(x) return math.floor(x + 0.5) end
    _G.wipe = function(t) for k in pairs(t) do t[k] = nil end return t end
    _G.C_Timer = { After = function() end, NewTicker = function() return { Cancel = function() end } end }

    local uiParent = makeFrame(1.0)
    _G.UIParent = uiParent

    local ns = {
        Helpers = {
            CreateStateTable = function() return setmetatable({}, { __mode = "k" }) end,
            HasSecretValue = function() return false end,
        },
        Addon = {
            RegisterEvent = function() end,
            UnregisterEvent = function() end,
        },
        SafeCallMethod = function(_, obj, method, ...)
            return realPcall(obj[method], obj, ...)
        end,
    }
    _G.QUI = { QUICore = ns.Addon }
    local combatQueue = dofile("tools/_combat_queue.lua")(ns, { createFrame = false })

    -- Load core/scaling.lua with secret-value throw instrumentation AND pcall counter
    _G.pcall = function(fn, ...)
        pcallCount = pcallCount + 1
        return realPcall(fn, ...)
    end
    local scalingChunk = assert(SecretSentinel.LoadInstrumented("core/scaling.lua"))
    scalingChunk("QUI", ns)
    local core = ns.Addon

    -- 1a. Baseline parity & zero-pcall hot path
    local function baselinePx(height, scale)
        if not scale or scale == 0 or height == 0 then return 1 end
        return 768 / (height * scale)
    end

    pcallCount = 0
    local wowChild = makeFrame(1.0, { parent = uiParent })
    for _ = 1, 50 do
        assertNear(core:GetPixelSize(nil), baselinePx(1440, 1.0), "GetPixelSize(nil) at 1440p/1.0")
        assertNear(core:GetPixelSize(uiParent), baselinePx(1440, 1.0), "GetPixelSize(UIParent) at 1440p/1.0")
    end
    assert(pcallCount == 0, "hot path GetPixelSize(nil/UIParent) must invoke 0 pcalls, got " .. pcallCount)
    for _ = 1, 50 do
        assertNear(core:GetPixelSize(wowChild), baselinePx(1440, 1.0), "GetPixelSize(wowChild) at 1440p/1.0")
    end
    assert(pcallCount == 50, "arbitrary frame GetPixelSize protects GetEffectiveScale via 1 pcall, got " .. pcallCount)

    -- 1b. Dynamic UIParent:SetScale WITHOUT firing UI_SCALE_CHANGED or ApplyUIScale
    pcallCount = 0
    for _, s in ipairs({ 0.53, 0.64, 0.65, 0.8, 1.0, 1.25 }) do
        uiParent:SetScale(s)
        assertNear(core:GetPixelSize(nil), baselinePx(1440, s), "dynamic UIParent scale=" .. s)
        assertNear(core:GetPixelSize(uiParent), baselinePx(1440, s), "dynamic UIParent frame scale=" .. s)
    end
    assert(pcallCount == 0, "dynamic UIParent scale updates must invoke 0 pcalls, got " .. pcallCount)
    for _, s in ipairs({ 0.53, 0.64, 0.65, 0.8, 1.0, 1.25 }) do
        uiParent:SetScale(s)
        assertNear(core:GetPixelSize(wowChild), baselinePx(1440, s), "dynamic child scale=" .. s)
    end

    -- 1c. Stubbing UIParent.GetEffectiveScale directly without events
    local origUIGetES = uiParent.GetEffectiveScale
    uiParent.GetEffectiveScale = function() return 0.75 end
    assertNear(core:GetPixelSize(nil), baselinePx(1440, 0.75), "stubbed UIParent.GetEffectiveScale")
    uiParent.GetEffectiveScale = origUIGetES
    uiParent:SetScale(1.0)
    assertNear(core:GetPixelSize(nil), baselinePx(1440, 1.0), "restored UIParent.GetEffectiveScale")

    -- 1d. Ignore-parent-scale frame must NOT falsely reuse UIParent scale
    uiParent:SetScale(0.65)
    local pinnedFrame = makeFrame(1.0, { parent = uiParent, ignoreParentScale = true })
    assertNear(core:GetPixelSize(pinnedFrame), baselinePx(1440, 1.0), "ignoreParentScale frame at 1.0")
    assertNear(core:GetPixelSize(nil), baselinePx(1440, 0.65), "UIParent still 0.65")

    -- 1e. Custom scaled frame (zoomed preview) + PushPixelReference / PopPixelReference
    local zoomed = makeFrame(3.0, { parent = uiParent })
    local livePx = core:GetPixelSize(nil)
    assertNear(core:GetPixelSize(zoomed), baselinePx(1440, 0.65 * 3.0), "zoomed frame scale")
    core:PushPixelReference(nil)
    assertNear(core:GetPixelSize(zoomed), livePx, "PushPixelReference(nil) overrides zoomed frame")
    core:PushPixelReference(pinnedFrame)
    assertNear(core:GetPixelSize(zoomed), baselinePx(1440, 1.0), "PushPixelReference(frame) overrides with target frame")
    core:PopPixelReference()
    core:PopPixelReference()
    assertNear(core:GetPixelSize(zoomed), baselinePx(1440, 0.65 * 3.0), "PopPixelReference restores frame scale")

    -- 1f. Physical resolution change via PixelScaleChanged (including while in combat!)
    inCombat = true
    physW, physH = 3840, 2160
    core:PixelScaleChanged("DISPLAY_SIZE_CHANGED")
    assertNear(core:GetPixelPerfectScale(), 768 / 2160, "GetPixelPerfectScale updated on DISPLAY_SIZE_CHANGED in combat")
    assertNear(core:GetPixelSize(nil), baselinePx(2160, 0.65), "GetPixelSize updated in combat after DISPLAY_SIZE_CHANGED")
    assertNear(core:GetPixelSize(zoomed), baselinePx(2160, 0.65 * 3.0), "zoomed cache invalidated after DISPLAY_SIZE_CHANGED")

    -- ApplyUIScale & InitializePixelPerfect & InvalidatePixelScaleCache
    inCombat = false
    physW, physH = 1920, 1080
    core:InitializePixelPerfect()
    assertNear(core:GetPixelSize(nil), baselinePx(1080, 0.65), "InitializePixelPerfect refreshes cache")
    core.db = { profile = { general = { uiScale = 0.8 } } }
    core:ApplyUIScale()
    assertNear(core:GetPixelSize(nil), baselinePx(1080, 0.8), "ApplyUIScale updates UIParent scale and cache")

    -- A scale changed in combat is applied by PLAYER_REGEN_ENABLED itself: every pixel size depends on it.
    inCombat = true
    core.db.profile.general.uiScale = 0.7
    core:ApplyUIScale()
    assertNear(uiParent:GetScale(), 0.8, "UIParent keeps its scale in combat")
    inCombat = false
    combatQueue.CombatEnd()
    assertNear(uiParent:GetScale(), 0.7, "combat end applies the scale on frame 0")
    assertNear(core:GetPixelSize(nil), baselinePx(1080, 0.7), "and refreshes the pixel cache with it")
    assert(not combatQueue.Ticking() and not combatQueue.events.PLAYER_REGEN_ENABLED, "nothing is left to tick")
    core.db.profile.general.uiScale = 0.8
    core:ApplyUIScale()

    physW, physH = 2560, 1536
    core:InvalidatePixelScaleCache()
    assertNear(core:GetPixelSize(nil), baselinePx(1536, 0.8), "InvalidatePixelScaleCache picks up new resolution")
    assertNear(core:GetPixelPerfectScale(), 768 / 1536, "GetPixelPerfectScale after InvalidatePixelScaleCache")

    -- 1g. Zero height & zero scale edge cases (must return 1 and never poison cache)
    physW, physH = 0, 0
    core:InvalidatePixelScaleCache()
    assertNear(core:GetPixelSize(nil), 1, "zero physicalHeight returns 1")
    assertNear(core:GetPixelPerfectScale(), 1, "GetPixelPerfectScale with zero height returns 1")
    physW, physH = 2560, 1440
    core:InvalidatePixelScaleCache()
    local zeroScaleFrame = makeFrame(0, { ignoreParentScale = true })
    assertNear(core:GetPixelSize(zeroScaleFrame), 1, "zero frame scale returns 1 without falling back")
    uiParent:SetScale(0)
    assertNear(core:GetPixelSize(nil), 1, "zero UIParent scale returns 1")
    uiParent:SetScale(1.0)
    assertNear(core:GetPixelSize(nil), baselinePx(1440, 1.0), "valid scale works after zero scale")

    -- 1h. Forbidden, secret-IsForbidden & conditionally-restricted throwing frames
    local forbidden = makeFrame(2.0, { forbidden = true, throws = true })
    assertNear(core:GetPixelSize(forbidden), baselinePx(1440, 1.0), "forbidden throwing frame falls back to UIParent")

    local secretForbiddenFrame = makeFrame(2.0)
    secretForbiddenFrame.IsForbidden = function() return SecretSentinel.MakeSecretSentinel() end
    assertNear(core:GetPixelSize(secretForbiddenFrame), baselinePx(1440, 2.0),
        "secret IsForbidden() must never be truth-tested or throw")

    local restrictedNonForbidden = makeFrame(2.0, { forbidden = false, throws = true })
    assertNear(core:GetPixelSize(restrictedNonForbidden), baselinePx(1440, 1.0),
        "non-forbidden conditionally restricted throwing frame falls back cleanly to UIParent")

    local noForbiddenMock = makeFrame(2.0, { hasIsForbidden = false })
    assertNear(core:GetPixelSize(noForbiddenMock), baselinePx(1440, 2.0), "mock without IsForbidden works via pcall")
    local throwingMock = makeFrame(2.0, { hasIsForbidden = false, throws = true })
    assertNear(core:GetPixelSize(throwingMock), baselinePx(1440, 1.0), "throwing mock falls back cleanly to UIParent")

    -- 1i. Midnight 12.x secret scale values (instrumented load proves no truth-test/compare throws!)
    local secretFrame = makeFrame(2.0)
    secretFrame._secretScale = secretScale
    assertNear(core:GetPixelSize(secretFrame), baselinePx(1440, 1.0),
        "secret frame scale must not throw or cache, must fall back to UIParent")

    uiParent._secretScale = secretUIScale
    assertNear(core:GetPixelSize(nil), 1,
        "secret UIParent scale must not throw or cache, must return 1")
    assertNear(core:GetPixelSize(secretFrame), 1,
        "both frame and UIParent secret scales must return 1")
    uiParent._secretScale = nil
    assertNear(core:GetPixelSize(nil), baselinePx(1440, 1.0),
        "readable UIParent scale must recover cleanly after secret scale")

    _G.pcall = realPcall
    SecretSentinel.RestoreSecretStub(restoreSecret)
    print("OK: section 1 (scaling.lua correctness, dynamic coherence, secret safety)")
end

-- ============================================================================
-- SECTION 2: core/utils.lua ApplyFontWithFallback, GetFontFamilyObject, GetBorderKeys
-- ============================================================================
do
    local QUII = [[Interface\AddOns\QUI\assets\Quazii.ttf]]
    local QUII_SLASH = "Interface/AddOns/QUI/assets/Quazii.ttf"
    local OTHER = [[Fonts\ARIALN.TTF]]

    local lsmFetchCalls = 0
    local lsmFonts = {
        Quazii = QUII,
        ["My/UI"] = OTHER,
        ["My\\UI"] = OTHER,
    }
    local lsmGlobalFont = nil
    local lsmCallbacks = { LibSharedMedia_Registered = {}, LibSharedMedia_SetGlobal = {} }
    local mockLSM = {
        HashTable = function(_, mediaType)
            if mediaType == "font" then return lsmFonts end
            return nil
        end,
        GetGlobal = function(_, mediaType)
            if mediaType == "font" then return lsmGlobalFont end
            return nil
        end,
        SetGlobal = function(_, mediaType, key)
            if mediaType == "font" then
                lsmGlobalFont = (key and lsmFonts[key]) and key or nil
                for _, cb in ipairs(lsmCallbacks.LibSharedMedia_SetGlobal) do
                    cb("LibSharedMedia_SetGlobal", "font", lsmGlobalFont)
                end
            end
        end,
        Register = function(_, mediaType, key, data)
            if mediaType == "font" then
                lsmFonts[key] = data
                for _, cb in ipairs(lsmCallbacks.LibSharedMedia_Registered) do
                    cb("LibSharedMedia_Registered", "font", key)
                end
            end
        end,
        RegisterCallback = function(_, event, cb)
            local list = lsmCallbacks[event]
            if list then list[#list + 1] = cb end
        end,
        Fetch = function(_, mediaType, key)
            lsmFetchCalls = lsmFetchCalls + 1
            if mediaType == "font" then
                if lsmGlobalFont and lsmFonts[lsmGlobalFont] then
                    return lsmFonts[lsmGlobalFont]
                end
                return lsmFonts[key]
            end
            return nil
        end,
    }
    _G.LibStub = function(name)
        if name == "LibSharedMedia-3.0" then return mockLSM end
        return nil
    end

    local createFamilyCalls = 0
    local createdFamilyNames = {}
    local function mockCreateFontFamily(name, members)
        createFamilyCalls = createFamilyCalls + 1
        assert(not createdFamilyNames[name], "duplicate CreateFontFamily name: " .. tostring(name))
        createdFamilyNames[name] = true
        assert(#members == 5, "family must have 5 alphabet members")
        return {
            __name = name,
            members = members,
            file = members[1].file,
            height = members[1].height,
            flags = members[1].flags,
        }
    end
    _G.CreateFontFamily = mockCreateFontFamily
    _G.Enum = {
        FontAlphabet = {
            Roman = 0,
            Korean = 1,
            SimplifiedChinese = 2,
            TraditionalChinese = 3,
            Russian = 4,
        },
    }

    local ns = {}
    assert(loadfile("core/utils.lua"))("QUI", ns)
    local Helpers = ns.Helpers

    -- 2a. GetFontFamilyObject nested cache & pre-resolved Enum.FontAlphabet
    local fam1 = Helpers.GetFontFamilyObject(QUII, 12, "OUTLINE")
    assert(fam1 and fam1.members[1].alphabet == 0 and fam1.members[2].alphabet == 1,
        "must pre-resolve Enum.FontAlphabet numeric values including 0")
    local afterFirst = createFamilyCalls
    assert(Helpers.GetFontFamilyObject(QUII, 12, "OUTLINE") == fam1, "3-level cache hit returns same family")
    assert(createFamilyCalls == afterFirst, "cache hit must not call CreateFontFamily")
    local fam2 = Helpers.GetFontFamilyObject(QUII, 14, "OUTLINE")
    assert(fam2 and fam2 ~= fam1 and createFamilyCalls == afterFirst + 1, "different size builds new family")
    local fam3 = Helpers.GetFontFamilyObject(QUII, 12, "THICKOUTLINE")
    assert(fam3 and fam3 ~= fam1 and createFamilyCalls == afterFirst + 2, "different flags builds new family")
    assert(Helpers.GetFontFamilyObject(QUII, 0, "") == nil, "size 0 returns nil")
    assert(Helpers.GetFontFamilyObject(QUII, -4, "") == nil, "negative size returns nil")
    assert(Helpers.GetFontFamilyObject(QUII, 0 / 0, "") == nil, "NaN size returns nil safely")

    -- Near-equal sizes that tostring() collapses to the same key must reuse family without duplicate CreateFontFamily
    local callsBeforeNear = createFamilyCalls
    local famNear = Helpers.GetFontFamilyObject(QUII, 12 + 2 ^ -49, "OUTLINE")
    assert(famNear == fam1 and createFamilyCalls == callsBeforeNear,
        "tostring-collapsing sizes must reuse existing family by unsanitized key without duplicate CreateFontFamily")

    -- Distinct paths whose sanitized names collide (UI-Bold.ttf vs UI_Bold.ttf) MUST produce distinct families!
    local famDash = Helpers.GetFontFamilyObject("Fonts\\UI-Bold.ttf", 12, "OUTLINE")
    local famUnder = Helpers.GetFontFamilyObject("Fonts\\UI_Bold.ttf", 12, "OUTLINE")
    assert(famDash and famUnder and famDash ~= famUnder
        and famDash.file == "Fonts\\UI-Bold.ttf" and famUnder.file == "Fonts\\UI_Bold.ttf"
        and famDash.__name ~= famUnder.__name,
        "distinct font paths with colliding sanitized names must create distinct families")

    -- 2b. ApplyFontWithFallback memoization, drift detection, LSM bypass, justify/color preservation
    local function makeFontString(opts)
        opts = opts or {}
        local fs = {
            _jh = "RIGHT", _jv = "BOTTOM",
            _r = 0.25, _g = 0.5, _b = 0.75, _a = 0.9,
            _fontObj = nil,
            _font = nil, _size = nil, _flags = nil,
            setFontObjectCalls = 0,
            setFontCalls = 0,
            getJustifyCalls = 0,
            getColorCalls = 0,
            setJustifyCalls = 0,
            setColorCalls = 0,
        }
        function fs:SetFont(path, size, flags)
            self.setFontCalls = self.setFontCalls + 1
            if self._failSetFont then return false end
            self._font, self._size, self._flags = path, size, flags
            self._fontObj = nil
            return true
        end
        function fs:GetFont()
            return self._font, self._size, self._flags
        end
        if opts.hasFontObject ~= false then
            function fs:SetFontObject(obj)
                self.setFontObjectCalls = self.setFontObjectCalls + 1
                self._fontObj = obj
                self._jh, self._jv = "LEFT", "TOP"
                self._r, self._g, self._b, self._a = 1, 1, 1, 1
                if type(obj) == "table" and obj.file then
                    self._font, self._size, self._flags = obj.file, obj.height, obj.flags
                end
            end
            if opts.hasGetFontObject ~= false then
                function fs:GetFontObject()
                    return self._fontObj
                end
            end
        end
        function fs:GetJustifyH() self.getJustifyCalls = self.getJustifyCalls + 1; return self._jh end
        function fs:GetJustifyV() return self._jv end
        function fs:SetJustifyH(v) self.setJustifyCalls = self.setJustifyCalls + 1; self._jh = v end
        function fs:SetJustifyV(v) self._jv = v end
        function fs:GetTextColor() self.getColorCalls = self.getColorCalls + 1; return self._r, self._g, self._b, self._a end
        function fs:SetTextColor(r, g, b, a) self.setColorCalls = self.setColorCalls + 1; self._r, self._g, self._b, self._a = r, g, b, a end
        return fs
    end

    local fs = makeFontString()
    lsmFetchCalls = 0
    Helpers.ApplyFontWithFallback(fs, QUII, 12, "OUTLINE")
    assert(lsmFetchCalls == 0, "backslash direct path must skip LSM:Fetch")
    assert(fs.setFontObjectCalls == 1, "first apply must call SetFontObject once")
    assert(fs._jh == "RIGHT" and fs._jv == "BOTTOM", "justify must be preserved")
    assert(fs._r == 0.25 and fs._g == 0.5 and fs._b == 0.75 and fs._a == 0.9, "text color must be preserved")

    -- Repeated identical calls skip SetFontObject and all justify/color reads/writes
    for _ = 1, 10 do
        Helpers.ApplyFontWithFallback(fs, QUII, 12, "OUTLINE")
    end
    assert(lsmFetchCalls == 0, "repeated direct-path calls must skip LSM:Fetch")
    assert(fs.setFontObjectCalls == 1, "repeated identical calls must skip SetFontObject, got " .. fs.setFontObjectCalls)
    assert(fs.getJustifyCalls == 1 and fs.getColorCalls == 1, "repeated calls must skip GetJustifyH/GetTextColor")
    assert(fs.setJustifyCalls == 1 and fs.setColorCalls == 1, "repeated calls must skip SetJustifyH/SetTextColor")

    -- Forward-slash direct path also skips LSM:Fetch
    Helpers.ApplyFontWithFallback(fs, QUII_SLASH, 12, "OUTLINE")
    assert(lsmFetchCalls == 0, "forward-slash direct path must skip LSM:Fetch")
    assert(fs.setFontObjectCalls == 2, "different path must re-apply")

    -- LSM font name resolves to QUII via HashTable without LSM:Fetch overhead
    Helpers.ApplyFontWithFallback(fs, "Quazii", 12, "OUTLINE")
    assert(lsmFetchCalls == 0, "HashTable LSM lookup avoids LSM:Fetch when no global override is set")
    assert(fs.setFontObjectCalls == 3 and fs._fontObj == fam1, "LSM name resolves and applies family")

    -- Slash-containing registered LSM font names MUST resolve (not be misclassified as raw file paths)
    Helpers.ApplyFontWithFallback(fs, "My/UI", 12, "OUTLINE")
    assert(fs._font == OTHER, "LSM font name containing '/' must resolve to registered path")
    Helpers.ApplyFontWithFallback(fs, "My\\UI", 12, "OUTLINE")
    assert(fs._font == OTHER, "LSM font name containing '\\' must resolve to registered path")

    -- Late LSM registration of a slash-containing font name invalidates cache and resolves immediately
    Helpers.ApplyFontWithFallback(fs, "My/Late", 12, "OUTLINE")
    assert(fs._font == "My/Late", "unregistered slash string stays literal before registration")
    mockLSM:Register("font", "My/Late", OTHER)
    Helpers.ApplyFontWithFallback(fs, "My/Late", 12, "OUTLINE")
    assert(fs._font == OTHER, "late LSM registration must invalidate cache and resolve slash name")

    -- LSM global override overrides even cached direct paths, then clearing restores
    Helpers.ApplyFontWithFallback(fs, QUII, 12, "OUTLINE")
    assert(fs._font == QUII, "direct path applied before global override")
    mockLSM:SetGlobal("font", "My/UI")
    Helpers.ApplyFontWithFallback(fs, QUII, 12, "OUTLINE")
    assert(fs._font == OTHER, "LSM global font override must override cached direct path")
    mockLSM:SetGlobal("font", nil)
    Helpers.ApplyFontWithFallback(fs, QUII, 12, "OUTLINE")
    assert(fs._font == QUII, "clearing LSM global override restores direct path")

    -- Subsequent direct-path call with same resolved path hits cache!
    local callsBeforeHit = fs.setFontObjectCalls
    Helpers.ApplyFontWithFallback(fs, QUII, 12, "OUTLINE")
    assert(fs.setFontObjectCalls == callsBeforeHit, "repeated direct path matching cached family must hit cache")

    -- External SetFont that preserves _fontObj (EditBox behavior) MUST still trigger re-apply!
    local editBox = makeFontString()
    function editBox:SetFont(path, size, flags)
        self.setFontCalls = self.setFontCalls + 1
        self._font, self._size, self._flags = path, size, flags
        -- Deliberately preserves self._fontObj (matches communities_chat_global_font_test EditBox)
        return true
    end
    Helpers.ApplyFontWithFallback(editBox, QUII, 12, "OUTLINE")
    assert(editBox.setFontObjectCalls == 1 and editBox._font == QUII)
    editBox:SetFont("External.ttf", 18, "")
    assert(editBox:GetFontObject() == fam1, "EditBox keeps GetFontObject intact after SetFont")
    Helpers.ApplyFontWithFallback(editBox, QUII, 12, "OUTLINE")
    assert(editBox.setFontObjectCalls == 2 and editBox._font == QUII and editBox._size == 12,
        "external SetFont keeping GetFontObject must be detected and re-applied")

    -- Small external font-size drift (12 -> 12.005) MUST be detected and restored!
    editBox:SetFont(QUII, 12.005, "OUTLINE")
    Helpers.ApplyFontWithFallback(editBox, QUII, 12, "OUTLINE")
    assert(editBox.setFontObjectCalls == 3 and editBox._size == 12,
        "small external font-size drift (12.005 vs 12) must be detected and restored")

    -- Size / flags / path changes trigger re-apply
    local baseCalls = fs.setFontObjectCalls
    Helpers.ApplyFontWithFallback(fs, QUII, 14, "OUTLINE")
    assert(fs.setFontObjectCalls == baseCalls + 1, "size change must re-apply")
    Helpers.ApplyFontWithFallback(fs, QUII, 14, "THICKOUTLINE")
    assert(fs.setFontObjectCalls == baseCalls + 2, "flags change must re-apply")
    Helpers.ApplyFontWithFallback(fs, OTHER, 14, "THICKOUTLINE")
    assert(fs.setFontObjectCalls == baseCalls + 3, "font path change must re-apply")

    -- External SetFontObject drift MUST trigger re-apply
    fs._fontObj = "GameFontHighlight"
    Helpers.ApplyFontWithFallback(fs, OTHER, 14, "THICKOUTLINE")
    assert(fs.setFontObjectCalls == baseCalls + 4 and fs._fontObj ~= "GameFontHighlight",
        "external SetFontObject drift must trigger re-apply")

    -- External SetFont drift clears _fontObj, triggering re-apply
    fs:SetFont(QUII, 10, "")
    Helpers.ApplyFontWithFallback(fs, OTHER, 14, "THICKOUTLINE")
    assert(fs.setFontObjectCalls == baseCalls + 5 and fs._font == OTHER,
        "external SetFont drift must trigger re-apply")

    -- InvalidateFontCache(fs) and InvalidateFontCache() force re-apply
    Helpers.InvalidateFontCache(fs)
    Helpers.ApplyFontWithFallback(fs, OTHER, 14, "THICKOUTLINE")
    assert(fs.setFontObjectCalls == baseCalls + 6, "InvalidateFontCache(fs) must force re-apply")
    Helpers.InvalidateFontCache()
    Helpers.ApplyFontWithFallback(fs, OTHER, 14, "THICKOUTLINE")
    assert(fs.setFontObjectCalls == baseCalls + 7, "InvalidateFontCache() must clear all cached entries")

    -- Mock without GetFontObject never falsely skips (protects LockFontObject tests)
    local noGetObj = makeFontString({ hasGetFontObject = false })
    Helpers.ApplyFontWithFallback(noGetObj, QUII, 12, "OUTLINE")
    noGetObj._fontObj = "GameFontNormal"
    Helpers.ApplyFontWithFallback(noGetObj, QUII, 12, "OUTLINE")
    assert(noGetObj.setFontObjectCalls == 2 and noGetObj._fontObj == fam1,
        "widget without GetFontObject must not skip when drift cannot be checked")

    -- Fallback SetFont path when CreateFontFamily is unavailable
    _G.CreateFontFamily = nil
    local fallbackFS = makeFontString({ hasFontObject = false })
    Helpers.ApplyFontWithFallback(fallbackFS, QUII, 13, "OUTLINE")
    assert(fallbackFS.setFontCalls == 1, "fallback first call invokes SetFont")
    Helpers.ApplyFontWithFallback(fallbackFS, QUII, 13, "OUTLINE")
    assert(fallbackFS.setFontCalls == 1, "fallback identical call skips SetFont")
    -- Fallback small external font-size drift (13 -> 13.005) MUST be detected
    fallbackFS:SetFont(QUII, 13.005, "OUTLINE")
    Helpers.ApplyFontWithFallback(fallbackFS, QUII, 13, "OUTLINE")
    assert(fallbackFS._size == 13, "fallback small external size drift must be restored")
    fallbackFS:SetFont(OTHER, 10, "") -- external drift
    Helpers.ApplyFontWithFallback(fallbackFS, QUII, 13, "OUTLINE")
    assert(fallbackFS._font == QUII and fallbackFS._size == 13, "external SetFont drift must trigger fallback re-apply")

    -- Failed SetFont (returns false) must NOT be cached
    local failFS = makeFontString({ hasFontObject = false })
    failFS._failSetFont = true
    Helpers.ApplyFontWithFallback(failFS, QUII, 12, "")
    failFS._failSetFont = false
    Helpers.ApplyFontWithFallback(failFS, QUII, 12, "")
    assert(failFS.setFontCalls == 2 and failFS._font == QUII, "failed SetFont must not poison cache")

    -- 2c. Real bundled LibSharedMedia-3.0 end-to-end verification (slash names, late register, global override)
    do
        local prevLibStub = _G.LibStub
        local prevLocale = _G.GetLocale
        local prevIsKnown = _G.C_UIFileAsset
        local prevStrMatch = _G.strmatch
        local prevStrFind = _G.strfind
        local prevGetErrorHandler = _G.geterrorhandler
        local prevBit = _G.bit
        local prevSecureCall = _G.securecallfunction
        _G.LibStub = nil
        _G.GetLocale = function() return "enUS" end
        _G.C_UIFileAsset = { IsKnownFile = function() return true end }
        _G.strmatch = string.match
        _G.strfind = string.find
        _G.geterrorhandler = _G.geterrorhandler or function() return function(e) error(e) end end
        _G.securecallfunction = function(fn, ...) return fn(...) end
        if not _G.bit then
            _G.bit = { band = function(a, b) return (a == b) and a or 0 end }
        end
        assert(loadfile("libs/LibStub/LibStub.lua"))()
        assert(loadfile("libs/CallbackHandler-1.0/CallbackHandler-1.0.lua"))()
        assert(loadfile("libs/LibSharedMedia-3.0/LibSharedMedia-3.0.lua"))()
        local realLSM = _G.LibStub("LibSharedMedia-3.0")
        realLSM:Register("font", "My/UI", OTHER)
        realLSM:Register("font", "My\\UI", OTHER)

        local realNS = {}
        assert(loadfile("core/utils.lua"))("QUI", realNS)
        local realHelpers = realNS.Helpers
        local realCreatedNames = {}
        _G.CreateFontFamily = function(name, members)
            assert(not realCreatedNames[name], "duplicate bundled CreateFontFamily name: " .. tostring(name))
            realCreatedNames[name] = true
            return { __name = name, members = members, file = members[1].file, height = members[1].height, flags = members[1].flags }
        end

        local rfs = makeFontString()
        realHelpers.ApplyFontWithFallback(rfs, "My/UI", 12, "OUTLINE")
        assert(rfs._font == OTHER, "bundled LSM slash name 'My/UI' must resolve")
        realHelpers.ApplyFontWithFallback(rfs, "My\\UI", 12, "OUTLINE")
        assert(rfs._font == OTHER, "bundled LSM backslash name 'My\\UI' must resolve")
        realHelpers.ApplyFontWithFallback(rfs, QUII, 12, "OUTLINE")
        assert(rfs._font == QUII, "bundled LSM direct path resolves normally")
        realLSM:SetGlobal("font", "My/UI")
        realHelpers.ApplyFontWithFallback(rfs, QUII, 12, "OUTLINE")
        assert(rfs._font == OTHER, "bundled LSM SetGlobal must invalidate cache and override direct path")
        realLSM:SetGlobal("font", nil)
        realHelpers.ApplyFontWithFallback(rfs, QUII, 12, "OUTLINE")
        assert(rfs._font == QUII, "bundled LSM clearing SetGlobal restores direct path")
        realHelpers.ApplyFontWithFallback(rfs, "Late/Font", 12, "OUTLINE")
        assert(rfs._font == "Late/Font", "unregistered late slash font stays literal")
        realLSM:Register("font", "Late/Font", OTHER)
        realHelpers.ApplyFontWithFallback(rfs, "Late/Font", 12, "OUTLINE")
        assert(rfs._font == OTHER, "bundled LSM late Register must invalidate cache and resolve")
        assert(rfs.setFontObjectCalls >= 6 and rfs.setFontCalls == 0,
            "bundled LSM test must apply families cleanly with zero silent SetFont fallback")

        _G.LibStub = prevLibStub
        _G.GetLocale = prevLocale
        _G.C_UIFileAsset = prevIsKnown
        _G.strmatch = prevStrMatch
        _G.strfind = prevStrFind
        _G.geterrorhandler = prevGetErrorHandler
        _G.bit = prevBit
        _G.securecallfunction = prevSecureCall
    end

    -- 2d. GetBorderKeys zero-alloc caching
    local defA = Helpers.GetBorderKeys(nil)
    local defB = Helpers.GetBorderKeys("")
    assert(defA == defB, "GetBorderKeys(nil) and GetBorderKeys('') must return same cached table")
    assert(defA.source == "borderColorSource" and defA.color == "borderColor" and defA.hide == "hideBorder",
        "default border keys mismatch")
    local barA = Helpers.GetBorderKeys("bar")
    local barB = Helpers.GetBorderKeys("bar")
    assert(barA == barB, "GetBorderKeys('bar') must return same cached table")
    assert(barA.source == "barBorderColorSource" and barA.color == "barBorderColor" and barA.hide == "barHideBorder",
        "prefixed border keys mismatch")
    assert(barA ~= defA, "distinct prefixes must have distinct tables")

    _G.CreateFontFamily = nil
    _G.Enum = nil
    print("OK: section 2 (ApplyFontWithFallback, GetFontFamilyObject, GetBorderKeys)")
end

-- ============================================================================
-- SECTION 3: core/utils.lua IsSecretValue & HasSecretValue (instrumented!)
-- ============================================================================
do
    _G.LibStub = function() return nil end

    -- 3a. With issecretvalue installed + secret throw instrumentation
    local restoreSecret = SecretSentinel.InstallSecretStub()
    local secret = SecretSentinel.MakeSecretSentinel()
    local ns = {}
    local utilsChunk = assert(SecretSentinel.LoadInstrumented("core/utils.lua"))
    utilsChunk("QUI", ns)
    local Helpers = ns.Helpers

    assert(Helpers.IsSecretValue == _G.issecretvalue,
        "Helpers.IsSecretValue must alias _G.issecretvalue directly when present")
    assert(Helpers.IsSecretValue(secret) == true, "IsSecretValue(secret)")
    assert(Helpers.IsSecretValue(42) == false, "IsSecretValue(42)")
    assert(Helpers.IsSecretValue(nil) == false, "IsSecretValue(nil)")

    assert(Helpers.HasSecretValue() == false, "HasSecretValue() with 0 args")
    assert(Helpers.HasSecretValue(nil) == false, "HasSecretValue(nil)")
    assert(Helpers.HasSecretValue(1, 2, 3, 4, 5) == false, "HasSecretValue 5 non-secrets")
    assert(Helpers.HasSecretValue(nil, nil, nil, nil, nil, nil, nil, nil, nil, nil,
        nil, nil, nil, nil, nil, nil, nil, nil, nil, nil, nil, nil) == false,
        "HasSecretValue 22 nils")

    -- Verify every single position 1..25 (including 1, 2, 3, 4, 5, 10, 22) with both dense values AND nil holes!
    local unpackFn = unpack or table.unpack
    for _, total in ipairs({ 1, 2, 3, 4, 5, 6, 10, 22, 25 }) do
        for pos = 1, total do
            local dense = {}
            local sparse = {}
            for i = 1, total do
                dense[i] = i
                sparse[i] = nil
            end
            dense[pos] = secret
            sparse[pos] = secret
            assert(Helpers.HasSecretValue(unpackFn(dense, 1, total)) == true,
                string.format("HasSecretValue dense failed at pos %d/%d", pos, total))
            assert(Helpers.HasSecretValue(unpackFn(sparse, 1, total)) == true,
                string.format("HasSecretValue sparse (nil holes) failed at pos %d/%d", pos, total))
        end
    end

    -- Non-secret 22-arg call (matches debuff_priority.lua:83 shape)
    assert(Helpers.HasSecretValue(1, 2, "Magic", 4, 5, nil, 7, 8, nil, 10,
        11, nil, 13, 14, 15, nil, 17, 18, 19, nil, 21, 22) == false,
        "HasSecretValue 22 non-secrets with nil holes")

    -- 3b. Native hasanysecretvalues is preferred when present (Midnight 12.x C API)
    local nativeCalled = 0
    local prevNativeHasAny = _G.hasanysecretvalues
    _G.hasanysecretvalues = function(...)
        nativeCalled = nativeCalled + 1
        for i = 1, select("#", ...) do
            if _G.issecretvalue(select(i, ...)) then return true end
        end
        return false
    end
    local nsNative = {}
    assert(loadfile("core/utils.lua"))("QUI", nsNative)
    assert(nsNative.Helpers.HasSecretValue == _G.hasanysecretvalues,
        "Helpers.HasSecretValue must prefer native hasanysecretvalues when available")
    assert(nsNative.Helpers.HasSecretValue(1, nil, secret) == true and nativeCalled == 1)
    assert(nsNative.Helpers.HasSecretValue(1, nil, 3) == false and nativeCalled == 2)
    _G.hasanysecretvalues = prevNativeHasAny

    -- 3c. Secret GetTextColor during ApplyFontWithFallback must not throw
    _G.CreateFontFamily = function(name, members)
        return { __name = name, file = members[1].file, height = members[1].height, flags = members[1].flags }
    end
    local secR = SecretSentinel.MakeSecretSentinel()
    local secFS = {
        _fontObj = nil, _font = nil, _size = nil, _flags = nil,
        SetFont = function(self, p, s, f) self._font, self._size, self._flags = p, s, f; return true end,
        GetFont = function(self) return self._font, self._size, self._flags end,
        SetFontObject = function(self, obj) self._fontObj = obj; self._font, self._size, self._flags = obj.file, obj.height, obj.flags end,
        GetFontObject = function(self) return self._fontObj end,
        GetTextColor = function() return secR, 1, 1, 1 end,
        SetTextColor = function(self, r) self._restoredR = r end,
    }
    Helpers.ApplyFontWithFallback(secFS, [[Fonts\ARIALN.TTF]], 12, "OUTLINE")
    assert(secFS._restoredR == secR, "secret GetTextColor component must be forwarded without truth-testing")

    -- 3c-2. Secret GetFont() snapshot during apply must reject later cache hits after external SetFont
    local secFontMetric = SecretSentinel.MakeSecretSentinel()
    local secDriftFS = {
        _fontObj = nil, _font = nil, _size = nil, _flags = nil,
        _returnSecretFont = true,
        setFontObjectCalls = 0,
        SetFont = function(self, p, s, f) self._font, self._size, self._flags = p, s, f; return true end,
        GetFont = function(self)
            if self._returnSecretFont then return secFontMetric, secFontMetric, "" end
            return self._font, self._size, self._flags
        end,
        SetFontObject = function(self, obj)
            self.setFontObjectCalls = self.setFontObjectCalls + 1
            self._fontObj = obj
            self._font, self._size, self._flags = obj.file, obj.height, obj.flags
        end,
        GetFontObject = function(self) return self._fontObj end,
    }
    Helpers.ApplyFontWithFallback(secDriftFS, [[Fonts\ARIALN.TTF]], 12, "OUTLINE")
    assert(secDriftFS.setFontObjectCalls == 1)
    secDriftFS._returnSecretFont = false
    secDriftFS:SetFont("External.ttf", 18, "")
    Helpers.ApplyFontWithFallback(secDriftFS, [[Fonts\ARIALN.TTF]], 12, "OUTLINE")
    assert(secDriftFS.setFontObjectCalls == 2 and secDriftFS._font == [[Fonts\ARIALN.TTF]],
        "secret snapshot must prevent blind cache hit when external SetFont changes font later")
    _G.CreateFontFamily = nil

    SecretSentinel.RestoreSecretStub(restoreSecret)

    -- 3d. With issecretvalue == nil (pre-12.0 / Forever fallback)
    local prevIsSecret = _G.issecretvalue
    _G.issecretvalue = nil
    local nsNoSecret = {}
    assert(loadfile("core/utils.lua"))("QUI", nsNoSecret)
    assert(nsNoSecret.Helpers.IsSecretValue(123) == false, "no-secret IsSecretValue returns false")
    assert(nsNoSecret.Helpers.HasSecretValue(1, 2, 3, 4, 5, 6) == false, "no-secret HasSecretValue returns false")
    _G.issecretvalue = prevIsSecret

    print("OK: section 3 (IsSecretValue & HasSecretValue across positions 1..25 with nil holes)")
end

-- ============================================================================
-- SECTION 4: Microbenchmarks (100,000 iterations each — before vs after)
-- ============================================================================
do
    local N = 100000
    local clock = os.clock
    local function bench(fn)
        local t0 = clock()
        fn()
        return (clock() - t0) * 1000 -- ms
    end

    -- 4a. GetPixelSize() benchmark
    _G.GetPhysicalScreenSize = function() return 2560, 1440 end
    _G.GetScreenWidth = function() return 1920 end
    _G.GetScreenHeight = function() return 1080 end
    _G.InCombatLockdown = function() return false end
    _G.Round = function(x) return math.floor(x + 0.5) end
    _G.wipe = function(t) for k in pairs(t) do t[k] = nil end return t end
    local uiParent = makeFrame(0.64)
    _G.UIParent = uiParent
    local secretMarker = {}
    _G.issecretvalue = function(v) return v == secretMarker end

    local ns = {
        Helpers = { CreateStateTable = function() return setmetatable({}, { __mode = "k" }) end },
        Addon = { RegisterEvent = function() end, UnregisterEvent = function() end },
    }
    _G.QUI = { QUICore = ns.Addon }
    assert(loadfile("core/scaling.lua"))("QUI", ns)
    local core = ns.Addon
    local childFrame = makeFrame(1.0, { parent = uiParent })

    -- Original baseline GetPixelSize
    local origPhysH = 1440
    local issec = _G.issecretvalue
    local function origGetPixelSize(self, frame)
        local ref = self._pixelRef
        if ref ~= nil then frame = ref or nil end
        local es
        if frame then
            local ok, val = pcall(frame.GetEffectiveScale, frame)
            if ok and not (issec and issec(val)) then es = val end
        end
        if not es then
            local ok2, val2 = pcall(uiParent.GetEffectiveScale, uiParent)
            if ok2 and not (issec and issec(val2)) then es = val2 end
        end
        if not es or es == 0 or origPhysH == 0 then return 1 end
        return 768 / (origPhysH * es)
    end

    local pxSink = 0
    local tPxBeforeNil = bench(function()
        for _ = 1, N do pxSink = pxSink + origGetPixelSize(core, nil) end
    end)
    local tPxAfterNil = bench(function()
        for _ = 1, N do pxSink = pxSink + core:GetPixelSize(nil) end
    end)
    local tPxBeforeFrame = bench(function()
        for _ = 1, N do pxSink = pxSink + origGetPixelSize(core, childFrame) end
    end)
    local tPxAfterFrame = bench(function()
        for _ = 1, N do pxSink = pxSink + core:GetPixelSize(childFrame) end
    end)

    -- 4b. ApplyFontWithFallback() benchmark
    local QUII = [[Interface\AddOns\QUI\assets\Quazii.ttf]]
    local emptyFonts = {}
    local mockLSM = {
        Fetch = function() return nil end,
        HashTable = function() return emptyFonts end,
        GetGlobal = function() return nil end,
        RegisterCallback = function() end,
    }
    _G.LibStub = function(name) return name == "LibSharedMedia-3.0" and mockLSM or nil end
    _G.CreateFontFamily = function(name) return { __name = name } end
    local utilsNS = {}
    assert(loadfile("core/utils.lua"))("QUI", utilsNS)
    local Helpers = utilsNS.Helpers

    local benchFS = {
        _jh = "LEFT", _jv = "MIDDLE", _r = 1, _g = 1, _b = 1, _a = 1,
        _font = QUII, _size = 12, _flags = "OUTLINE",
        SetFont = function(self, p, s, f) self._font, self._size, self._flags = p, s, f; return true end,
        GetFont = function(self) return self._font, self._size, self._flags end,
        SetFontObject = function(self, obj) self._obj = obj end,
        GetFontObject = function(self) return self._obj end,
        GetJustifyH = function(self) return self._jh end,
        GetJustifyV = function(self) return self._jv end,
        SetJustifyH = function(self, v) self._jh = v end,
        SetJustifyV = function(self, v) self._jv = v end,
        GetTextColor = function(self) return self._r, self._g, self._b, self._a end,
        SetTextColor = function(self, r, g, b, a) self._r, self._g, self._b, self._a = r, g, b, a end,
    }

    local origFamCache = {}
    local function origApplyFont(fs, fontNameOrPath, size, flags)
        if not fs or not fs.SetFont then return end
        flags = flags or ""
        local fontPath = fontNameOrPath
        if mockLSM and type(fontNameOrPath) == "string" then
            local fetched = mockLSM:Fetch("font", fontNameOrPath, true)
            if fetched then fontPath = fetched end
        end
        local key = fontPath .. "|" .. size .. "|" .. flags
        local fam = origFamCache[key]
        if not fam then
            fam = _G.CreateFontFamily("QUIFB_" .. key:gsub("[^%w]", "_"))
            origFamCache[key] = fam
        end
        local jh = fs:GetJustifyH()
        local jv = fs:GetJustifyV()
        local r, g, b, a = fs:GetTextColor()
        if pcall(fs.SetFontObject, fs, fam) then
            if jh then fs:SetJustifyH(jh) end
            if jv then fs:SetJustifyV(jv) end
            if r then fs:SetTextColor(r, g, b, a) end
        end
    end

    -- Warm caches
    origApplyFont(benchFS, QUII, 12, "OUTLINE")
    Helpers.ApplyFontWithFallback(benchFS, QUII, 12, "OUTLINE")

    local tFontBefore = bench(function()
        for _ = 1, N do origApplyFont(benchFS, QUII, 12, "OUTLINE") end
    end)
    -- Re-warm after origApplyFont swapped _obj to origFamCache's object
    Helpers.ApplyFontWithFallback(benchFS, QUII, 12, "OUTLINE")
    local tFontAfter = bench(function()
        for _ = 1, N do Helpers.ApplyFontWithFallback(benchFS, QUII, 12, "OUTLINE") end
    end)

    -- 4c. HasSecretValue() (22 args) benchmark
    local function origHasSecret(...)
        if not issec then return false end
        for i = 1, select("#", ...) do
            if issec(select(i, ...)) then return true end
        end
        return false
    end
    local optHasSecret = Helpers.HasSecretValue
    local secHits = 0
    local tSecBefore = bench(function()
        for _ = 1, N do
            if origHasSecret(1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22) then
                secHits = secHits + 1
            end
        end
    end)
    local tSecAfter = bench(function()
        for _ = 1, N do
            if optHasSecret(1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22) then
                secHits = secHits + 1
            end
        end
    end)

    -- 4d. GetBorderKeys("bar") benchmark
    local function origGetBorderKeys(prefix)
        if not prefix or prefix == "" then
            return { source = "borderColorSource", color = "borderColor", hide = "hideBorder" }
        end
        return {
            source = prefix .. "BorderColorSource",
            color  = prefix .. "BorderColor",
            hide   = prefix .. "HideBorder",
        }
    end
    local keySink = 0
    local tKeysBefore = bench(function()
        for _ = 1, N do
            local k = origGetBorderKeys("bar")
            if k.source then keySink = keySink + 1 end
        end
    end)
    local tKeysAfter = bench(function()
        for _ = 1, N do
            local k = Helpers.GetBorderKeys("bar")
            if k.source then keySink = keySink + 1 end
        end
    end)

    assert(pxSink > 0 and secHits == 0 and keySink == N * 2)
    print(string.format("BENCH (%d iters):", N))
    print(string.format("  GetPixelSize(nil):           before=%.2fms  after=%.2fms  speedup=%.2fx",
        tPxBeforeNil, tPxAfterNil, tPxBeforeNil / math.max(tPxAfterNil, 0.001)))
    print(string.format("  GetPixelSize(wowFrame):      before=%.2fms  after=%.2fms  speedup=%.2fx",
        tPxBeforeFrame, tPxAfterFrame, tPxBeforeFrame / math.max(tPxAfterFrame, 0.001)))
    print(string.format("  ApplyFontWithFallback(hit):  before=%.2fms  after=%.2fms  speedup=%.2fx",
        tFontBefore, tFontAfter, tFontBefore / math.max(tFontAfter, 0.001)))
    print(string.format("  HasSecretValue(22 args):     before=%.2fms  after=%.2fms  speedup=%.2fx",
        tSecBefore, tSecAfter, tSecBefore / math.max(tSecAfter, 0.001)))
    print(string.format("  GetBorderKeys('bar'):        before=%.2fms  after=%.2fms  speedup=%.2fx",
        tKeysBefore, tKeysAfter, tKeysBefore / math.max(tKeysAfter, 0.001)))
end

print("OK: perf_06_scaling_font_test")
