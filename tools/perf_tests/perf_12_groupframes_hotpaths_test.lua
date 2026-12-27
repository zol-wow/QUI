-- tools/perf_tests/perf_12_groupframes_hotpaths_test.lua
-- Run: luajit tools/perf_tests/perf_12_groupframes_hotpaths_test.lua
--
-- Comprehensive regression, secret-value, and performance verification suite
-- for Performance Optimization #12:
--   GroupFrames Raid-Combat Hot Paths (UpdateHealth, UpdatePower, Absorb/HealPred,
--   Selective Events, Role-Scoped Power Events, Unit-Scoped Events, Leaked Ticker
--   Cleanup, and Aura Render Micro-Cleanup).
--
-- Loads QUI_GroupFrames/groupframes/groupframes.lua and
-- QUI_GroupFrames/groupframes/groupframes_aura_render.lua through
-- tests/helpers/secret_sentinel.lua's AST-instrumented loader so truthiness,
-- ==/~=, and # on secret sentinels throw identically to WoW Midnight 12.1.

local SecretSentinel = dofile("tests/helpers/secret_sentinel.lua")
local SecretInstrument = dofile("tests/helpers/secret_instrument.lua")

local fails = 0
local checks = 0
local function check(name, ok, detail)
    checks = checks + 1
    if ok then
        print("  ok  " .. name)
    else
        fails = fails + 1
        print("FAIL  " .. name .. (detail and (" — " .. tostring(detail)) or ""))
    end
end

local function readAll(path)
    local fh = assert(io.open(path, "rb"), "failed to open " .. path)
    local data = fh:read("*a")
    fh:close()
    return data
end

-- Install Midnight 12.1 secret sentinel stub BEFORE loading instrumented chunks.
local restoreSecretStub = SecretSentinel.InstallSecretStub()

local function wipeTable(t)
    for k in pairs(t) do t[k] = nil end
    return t
end

local function noop() end

-- ============================================================================
-- Shared controllable WoW environment for GroupFrames
-- ============================================================================
local function buildGroupFramesHarness()
    local now = 100
    local inCombat = false
    local inRaid = true
    local inGroup = true
    local numGroupMembers = 20

    local counts = {
        UnitClass = 0,
        UnitGroupRolesAssigned = 0,
        UnitPowerType = 0,
        UnitIsConnected = 0,
        UnitIsDeadOrGhost = 0,
        UnitIsGhost = 0,
        ResizeHealthForPower = 0,
        SetBackdropFillColor = 0,
        SetLifeGate = 0,
        StatusUpdate = 0,
        TrackedAssist = 0,
        SafeCall = 0,
        SafeCallMethod = 0,
        skinBorderColor = 0,
    }

    local db = {
        enabled = true,
        party = {
            enabled = true,
            general = {
                useClassColor = true,
                darkMode = false,
                defaultBgColor = { 0.1, 0.1, 0.1, 0.9 },
                defaultHealthOpacity = 1.0,
                defaultBgOpacity = 1.0,
            },
            health = {
                showHealthText = true,
                healthDisplayStyle = "percent",
                hideHealthPercentSymbol = false,
                healthTextColor = { 1, 1, 1, 1 },
                fadeHealthy = false,
            },
            power = {
                showPowerBar = true,
                powerBarUsePowerColor = true,
                powerBarOnlyHealers = false,
                powerBarOnlyTanks = false,
                powerBarHeight = 4,
            },
            absorbs = { enabled = true, useClassColor = true, opacity = 0.3, color = { 1, 1, 1 } },
            healAbsorbs = { enabled = true, opacity = 0.6, color = { 0.5, 0.1, 0.1 } },
            healPrediction = { enabled = true, useClassColor = true, opacity = 0.5, color = { 0.2, 1, 0.2 } },
            indicators = { showThreatBorder = true },
            range = { enabled = true, outOfRangeAlpha = 0.4 },
            layout = { spacing = 2, groupSpacing = 10, growDirection = "DOWN" },
            dimensions = {},
        },
        raid = {
            enabled = true,
            general = {
                useClassColor = true,
                darkMode = false,
                defaultBgColor = { 0.1, 0.1, 0.1, 0.9 },
                defaultHealthOpacity = 1.0,
                defaultBgOpacity = 1.0,
            },
            health = {
                showHealthText = true,
                healthDisplayStyle = "percent",
                hideHealthPercentSymbol = false,
                healthTextColor = { 1, 1, 1, 1 },
                fadeHealthy = false,
            },
            power = {
                showPowerBar = true,
                powerBarUsePowerColor = true,
                powerBarOnlyHealers = false,
                powerBarOnlyTanks = false,
                powerBarHeight = 4,
            },
            absorbs = { enabled = true, useClassColor = true, opacity = 0.3, color = { 1, 1, 1 } },
            healAbsorbs = { enabled = true, opacity = 0.6, color = { 0.5, 0.1, 0.1 } },
            healPrediction = { enabled = true, useClassColor = true, opacity = 0.5, color = { 0.2, 1, 0.2 } },
            indicators = { showThreatBorder = true },
            range = { enabled = true, outOfRangeAlpha = 0.4 },
            layout = { spacing = 2, groupSpacing = 10, growDirection = "DOWN", groupBy = "GROUP" },
            dimensions = {},
        },
    }

    local units = {}
    local function setUnit(unit, spec)
        units[unit] = {
            exists = spec.exists ~= false,
            connected = spec.connected ~= false,
            dead = spec.dead == true,
            ghost = spec.ghost == true,
            class = spec.class or "PRIEST",
            role = spec.role or "DAMAGER",
            powerType = spec.powerType ~= nil and spec.powerType or 0,
            power = spec.power ~= nil and spec.power or 60,
            maxPower = spec.maxPower ~= nil and spec.maxPower or 100,
            health = spec.health ~= nil and spec.health or 80000,
            maxHealth = spec.maxHealth ~= nil and spec.maxHealth or 100000,
            healthPct = spec.healthPct ~= nil and spec.healthPct or 80,
            missing = spec.missing ~= nil and spec.missing or 20000,
            absorb = spec.absorb ~= nil and spec.absorb or 0,
            healAbsorb = spec.healAbsorb ~= nil and spec.healAbsorb or 0,
            incomingHeal = spec.incomingHeal ~= nil and spec.incomingHeal or 0,
            guid = spec.guid or ("Player-1-" .. unit),
            name = spec.name or unit,
            isPlayer = spec.isPlayer ~= false,
        }
        return units[unit]
    end

    local createdTickers = {}
    local afterTimers = {}
    local maxUnitEventArgCount = 0

    local function makeMockFrame(ftype)
        local f = {
            _type = ftype,
            _shown = false,
            _level = 1,
            _w = 140,
            _h = 30,
            events = {},
            unitEvents = {},
            scripts = {},
            attrs = {},
            calls = {
                Show = 0, Hide = 0, SetValue = 0, SetMinMaxValues = 0,
                SetStatusBarColor = 0, SetSize = 0, ClearAllPoints = 0,
                SetPoint = 0, SetText = 0, SetFormattedText = 0, SetTextColor = 0,
                SetBackdropBorderColor = 0,
            },
        }
        function f:Show() self._shown = true; self.calls.Show = self.calls.Show + 1 end
        function f:Hide() self._shown = false; self.calls.Hide = self.calls.Hide + 1 end
        function f:SetShown(v) if v then self:Show() else self:Hide() end end
        function f:IsShown() return self._shown end
        function f:IsVisible() return self._shown end
        function f:SetFont() end
        function f:SetJustifyH() end
        function f:SetJustifyV() end
        function f:SetWordWrap() end
        function f:SetTexture() end
        function f:SetAtlas() end
        function f:SetColorTexture() end
        function f:SetVertexColor() end
        function f:SetBlendMode() end
        function f:SetTexCoord() end
        function f:SetDrawLayer() end
        function f:AddMaskTexture() end
        function f:RegisterForClicks() end
        function f:SetHitRectInsets() end
        function f:SetScript(k, v) self.scripts[k] = v end
        function f:GetScript(k) return self.scripts[k] end
        function f:HookScript(k, v)
            local prev = self.scripts[k]
            self.scripts[k] = function(...)
                if prev then prev(...) end
                v(...)
            end
        end
        function f:RegisterEvent(ev) self.events[ev] = true end
        function f:UnregisterEvent(ev)
            self.events[ev] = nil
            self.unitEvents[ev] = nil
        end
        function f:UnregisterAllEvents()
            wipeTable(self.events)
            wipeTable(self.unitEvents)
        end
        function f:RegisterUnitEvent(ev, ...)
            local n = select("#", ...)
            if n > maxUnitEventArgCount then maxUnitEventArgCount = n end
            local list = {}
            for i = 1, n do list[i] = select(i, ...) end
            self.unitEvents[ev] = list
        end
        function f:SetAttribute(k, v) self.attrs[k] = v end
        function f:GetAttribute(k) return self.attrs[k] end
        function f:SetParent(p) self._parent = p end
        function f:GetParent() return self._parent end
        function f:SetSize(w, h)
            self._w, self._h = w, h
            self.calls.SetSize = self.calls.SetSize + 1
        end
        function f:SetWidth(w) self._w = w end
        function f:SetHeight(h) self._h = h end
        function f:GetWidth() return self._w end
        function f:GetHeight() return self._h end
        function f:SetBackdropColor() end
        function f:SetAllPoints() end
        function f:ClearAllPoints() self.calls.ClearAllPoints = self.calls.ClearAllPoints + 1 end
        function f:SetPoint() self.calls.SetPoint = self.calls.SetPoint + 1 end
        function f:GetNumPoints() return 1 end
        function f:GetFrameLevel() return self._level end
        function f:SetFrameLevel(l) self._level = l end
        function f:GetFrameStrata() return "MEDIUM" end
        function f:SetFrameStrata() end
        function f:SetAlpha(a) self._alpha = a end
        function f:SetAlphaFromBoolean(b, tA, fA) self._alpha = b and tA or fA end
        function f:EnableMouse() end
        function f:SetMovable() end
        function f:SetClampedToScreen() end
        function f:RegisterForDrag() end
        function f:SetBackdrop() end
        function f:SetBackdropBorderColor(r, g, b, a)
            self._borderR, self._borderG, self._borderB, self._borderA = r, g, b, a
            self.calls.SetBackdropBorderColor = self.calls.SetBackdropBorderColor + 1
        end
        function f:SetMinMaxValues(lo, hi)
            self._min, self._max = lo, hi
            self.calls.SetMinMaxValues = self.calls.SetMinMaxValues + 1
        end
        function f:SetValue(v)
            self._value = v
            self.calls.SetValue = self.calls.SetValue + 1
        end
        function f:SetStatusBarColor(r, g, b, a)
            self._r, self._g, self._b, self._a = r, g, b, a
            self.calls.SetStatusBarColor = self.calls.SetStatusBarColor + 1
        end
        function f:SetStatusBarTexture() end
        function f:SetOrientation() end
        function f:SetReverseFill() end
        function f:GetStatusBarTexture()
            if not self._sbTex then
                self._sbTex = {
                    GetTexture = function() return "Interface\\Buttons\\WHITE8X8" end,
                    SetTexCoord = noop, SetHorizTile = noop, SetVertTile = noop,
                }
            end
            return self._sbTex
        end
        function f:SetText(t)
            self._text = t
            self.calls.SetText = self.calls.SetText + 1
        end
        function f:SetFormattedText(fmt, ...)
            self._lastFmt = fmt
            self._lastArgs = { ... }
            self.calls.SetFormattedText = self.calls.SetFormattedText + 1
        end
        function f:SetTextColor(r, g, b, a)
            self._tr, self._tg, self._tb, self._ta = r, g, b, a
            self.calls.SetTextColor = self.calls.SetTextColor + 1
        end
        function f:SetDrawEdge() end
        function f:SetDrawBling() end
        function f:SetHideCountdownNumbers() end
        function f:Clear() end
        function f:CreateTexture()
            local tex = {
                _shown = false,
                calls = { Show = 0, Hide = 0 },
            }
            function tex:Show() self._shown = true; self.calls.Show = self.calls.Show + 1 end
            function tex:Hide() self._shown = false; self.calls.Hide = self.calls.Hide + 1 end
            function tex:SetShown(v) if v then self:Show() else self:Hide() end end
            function tex:IsShown() return self._shown end
            function tex:ClearAllPoints() end
            function tex:SetAllPoints() end
            function tex:SetPoint() end
            function tex:SetSize(w, h) self._w, self._h = w, h end
            function tex:SetHeight(h) self._h = h end
            function tex:SetWidth(w) self._w = w end
            function tex:SetTexCoord() end
            function tex:SetTexture() end
            function tex:SetAtlas() end
            function tex:SetColorTexture() end
            function tex:SetBlendMode() end
            function tex:SetVertexColor() end
            function tex:SetAlpha(a) self._alpha = a end
            function tex:SetDrawLayer() end
            function tex:AddMaskTexture() end
            return tex
        end
        function f:CreateMaskTexture()
            return self:CreateTexture()
        end
        function f:CreateFontString()
            local fs = {
                _shown = false,
                calls = { Show = 0, Hide = 0, SetText = 0, SetFormattedText = 0, SetTextColor = 0 },
            }
            function fs:Show() self._shown = true; self.calls.Show = self.calls.Show + 1 end
            function fs:Hide() self._shown = false; self.calls.Hide = self.calls.Hide + 1 end
            function fs:SetShown(v) if v then self:Show() else self:Hide() end end
            function fs:IsShown() return self._shown end
            function fs:ClearAllPoints() end
            function fs:SetAllPoints() end
            function fs:SetPoint() end
            function fs:SetSize(w, h) self._w, self._h = w, h end
            function fs:SetWidth(w) self._w = w end
            function fs:SetHeight(h) self._h = h end
            function fs:SetFont() end
            function fs:SetJustifyH() end
            function fs:SetJustifyV() end
            function fs:SetWordWrap() end
            function fs:SetAlpha(a) self._alpha = a end
            function fs:SetText(t) self._text = t; self.calls.SetText = self.calls.SetText + 1 end
            function fs:SetFormattedText(fmt, ...)
                self._lastFmt = fmt
                self._lastArgs = { ... }
                self.calls.SetFormattedText = self.calls.SetFormattedText + 1
            end
            function fs:SetTextColor(r, g, b, a)
                self._tr, self._tg, self._tb, self._ta = r, g, b, a
                self.calls.SetTextColor = self.calls.SetTextColor + 1
            end
            return fs
        end
        function f:CreateAnimationGroup()
            return {
                SetLooping = noop,
                Play = noop,
                Stop = noop,
                CreateAnimation = function()
                    return {
                        SetTarget = noop, SetCurveType = noop, SetSmoothing = noop,
                        SetDuration = noop, SetFromAlpha = noop, SetToAlpha = noop,
                        SetOrder = noop,
                        CreateControlPoint = function() return { SetOrder = noop, SetOffset = noop } end,
                    }
                end,
            }
        end
        return f
    end

    local skinBorderRGB = { 0.1, 0.2, 0.3, 1.0 }

    local env = setmetatable({}, { __index = _G })
    env._G = env
    env.wipe = wipeTable
    env.CreateFrame = makeMockFrame
    env.hooksecurefunc = noop
    env.GetTime = function() return now end
    env.InCombatLockdown = function() return inCombat end
    env.IsInRaid = function() return inRaid end
    env.IsInGroup = function() return inGroup end
    env.GetNumGroupMembers = function() return numGroupMembers end
    env.GetRaidRosterInfo = function() return nil end
    env.issecretvalue = _G.issecretvalue
    env.CurveConstants = { ScaleTo100 = {} }
    env.RAID_CLASS_COLORS = {
        WARRIOR = { r = 0.78, g = 0.61, b = 0.43 },
        PRIEST  = { r = 1.00, g = 1.00, b = 1.00 },
        DRUID   = { r = 1.00, g = 0.49, b = 0.04 },
        MAGE    = { r = 0.25, g = 0.78, b = 0.92 },
        PALADIN = { r = 0.96, g = 0.55, b = 0.73 },
    }
    env.UnitExists = function(u) return units[u] ~= nil and units[u].exists end
    env.UnitIsPlayer = function(u) return units[u] ~= nil and units[u].isPlayer end
    env.UnitIsConnected = function(u)
        counts.UnitIsConnected = counts.UnitIsConnected + 1
        return units[u] and units[u].connected
    end
    env.UnitIsDeadOrGhost = function(u)
        counts.UnitIsDeadOrGhost = counts.UnitIsDeadOrGhost + 1
        return units[u] and units[u].dead
    end
    env.UnitIsGhost = function(u)
        counts.UnitIsGhost = counts.UnitIsGhost + 1
        return units[u] and units[u].ghost
    end
    env.UnitClass = function(u)
        counts.UnitClass = counts.UnitClass + 1
        local c = units[u] and units[u].class
        return c, c
    end
    env.UnitGroupRolesAssigned = function(u)
        counts.UnitGroupRolesAssigned = counts.UnitGroupRolesAssigned + 1
        return units[u] and units[u].role or "NONE"
    end
    env.UnitPowerType = function(u)
        counts.UnitPowerType = counts.UnitPowerType + 1
        return units[u] and units[u].powerType
    end
    env.UnitPower = function(u) return units[u] and units[u].power or 0 end
    env.UnitPowerMax = function(u) return units[u] and units[u].maxPower or 100 end
    env.UnitHealth = function(u) return units[u] and units[u].health or 0 end
    env.UnitHealthMax = function(u) return units[u] and units[u].maxHealth or 100 end
    env.UnitHealthPercent = function(u) return units[u] and units[u].healthPct or 0 end
    env.UnitHealthMissing = function(u) return units[u] and units[u].missing or 0 end
    env.UnitGetTotalAbsorbs = function(u) return units[u] and units[u].absorb or 0 end
    env.UnitGetTotalHealAbsorbs = function(u) return units[u] and units[u].healAbsorb or 0 end
    env.UnitGetIncomingHeals = function(u) return units[u] and units[u].incomingHeal or 0 end
    env.UnitGUID = function(u) return units[u] and units[u].guid or nil end
    env.UnitName = function(u) return units[u] and units[u].name or nil end
    env.UnitIsUnit = function(a, b) return a == b end
    env.UnitCanAttack = function() return false end
    env.CheckInteractDistance = function() return true end
    env.UnitInRange = function() return true end
    env.IsPlayerSpell = function() return false end
    env.UnitThreatSituation = function() return 0 end
    env.UnitPhaseReason = function() return nil end
    env.UnitIsGroupLeader = function() return false end
    env.UnitIsGroupAssistant = function() return false end
    env.UnitHasIncomingResurrection = function() return false end
    env.GetRaidTargetIndex = function() return nil end
    env.GetReadyCheckStatus = function() return nil end
    env.AbbreviateNumbers = function(v) return "abbr:" .. tostring(v) end
    env.AbbreviateLargeNumbers = env.AbbreviateNumbers
    env.C_Timer = {
        After = function(delay, cb)
            if type(cb) == "function" then
                afterTimers[#afterTimers + 1] = { delay = delay, cb = cb }
            end
        end,
        NewTicker = function(interval, cb)
            local ticker = { interval = interval, cb = cb, cancelled = false }
            function ticker:Cancel() self.cancelled = true end
            createdTickers[#createdTickers + 1] = ticker
            return ticker
        end,
        NewTimer = function() return { Cancel = noop } end,
    }
    env.C_UnitAuras = {}
    env.C_IncomingSummon = {}
    env.C_SummonInfo = {}
    env.C_CurveUtil = {}
    env.UIParent = makeMockFrame("Frame")
    env.GameTooltip = makeMockFrame("GameTooltip")
    env.QUI = { db = { profile = { hudLayering = {} } } }

    local ns = {
        Addon = {
            Pixels = function(_, n) return n end,
            PixelRound = function(_, n) return n end,
            GetPixelSize = function() return 1 end,
        },
        LSM = { Fetch = function() return "Fonts\\FRIZQT__.TTF" end },
        L = setmetatable({}, { __index = function(_, k) return k end }),
        QUI_GroupFrameIconLayout = {},
        SkinBase = { ApplyPixelBackdrop = noop },
        Helpers = {
            IsSecretValue = function(v) return _G.issecretvalue(v) end,
            SafeValue = function(v, fb)
                if _G.issecretvalue(v) then return fb end
                return v
            end,
            SafeToNumber = function(v, fb)
                if _G.issecretvalue(v) then return fb or 0 end
                return tonumber(v) or fb or 0
            end,
            CreateDBGetter = function() return function() return db end end,
            GetCore = function() return nil end,
            CreateStateTable = function()
                local tbl = {}
                return tbl, function(f)
                    local s = tbl[f]
                    if not s then s = {}; tbl[f] = s end
                    return s
                end
            end,
            GetSkinBorderColor = function()
                counts.skinBorderColor = counts.skinBorderColor + 1
                return skinBorderRGB[1], skinBorderRGB[2], skinBorderRGB[3], skinBorderRGB[4]
            end,
            ApplyBarStyle = noop,
            ApplyFontWithFallback = noop,
            ApplyCooldownSwipeStyle = noop,
            ApplyCooldownFromAura = noop,
            CanMutateCooldown = function() return true end,
            ClearCooldown = noop,
            GetUnitDisplayName = function(u) return units[u] and units[u].name or u end,
            TruncateUTF8 = function(s) return s end,
        },
        QUI_GFDispelFeeder = {
            SetLifeGate = function(frame, alive)
                counts.SetLifeGate = counts.SetLifeGate + 1
                local st = frame and frame._quiDispelFeeder
                if not st then return false end
                st.alive = alive == true
                if st.container then
                    if st.alive then st.container:Show() else st.container:Hide() end
                end
                return true
            end,
            SyncHealthReveal = noop,
        },
    }

    -- Load real core/safecall.lua and instrument spy counters on SafeCall vs SafeCallMethod.
    do
        local scChunk = assert(loadfile("core/safecall.lua"))
        setfenv(scChunk, env)
        scChunk("QUI", ns)
        local realSafeCall = ns.SafeCall
        local realSafeCallMethod = ns.SafeCallMethod
        ns.SafeCall = function(policy, fn, ...)
            counts.SafeCall = counts.SafeCall + 1
            return realSafeCall(policy, fn, ...)
        end
        ns.SafeCallMethod = function(policy, obj, methodName, ...)
            counts.SafeCallMethod = counts.SafeCallMethod + 1
            return realSafeCallMethod(policy, obj, methodName, ...)
        end
    end

    -- Load real core/group_frame_order.lua and core/group_frame_chrome.lua.
    do
        local orderChunk = assert(loadfile("core/group_frame_order.lua"))
        setfenv(orderChunk, env)
        orderChunk("QUI", ns)
        local chromeChunk = assert(loadfile("core/group_frame_chrome.lua"))
        setfenv(chromeChunk, env)
        chromeChunk("QUI", ns)
        local realResize = ns.QUI_GroupFrameChrome.ResizeHealthForPower
        ns.QUI_GroupFrameChrome.ResizeHealthForPower = function(...)
            counts.ResizeHealthForPower = counts.ResizeHealthForPower + 1
            return realResize(...)
        end
        local realSetBg = ns.QUI_GroupFrameChrome.SetBackdropFillColor
        ns.QUI_GroupFrameChrome.SetBackdropFillColor = function(...)
            counts.SetBackdropFillColor = counts.SetBackdropFillColor + 1
            return realSetBg(...)
        end
    end

    -- Load groupframes_aura_render.lua through AST secret instrumentation!
    do
        local renderChunk = assert(SecretSentinel.LoadInstrumented("QUI_GroupFrames/groupframes/groupframes_aura_render.lua"))
        setfenv(renderChunk, env)
        renderChunk("QUI_GroupFrames", ns)
    end

    -- Load groupframes.lua through AST secret instrumentation!
    local gfSrc = readAll("QUI_GroupFrames/groupframes/groupframes.lua")
    local exportSuffix = [[
return {
    _state = _state,
    eventFrame = eventFrame,
    OnEvent = OnEvent,
    RegisterEvents = RegisterEvents,
    UnregisterEvents = UnregisterEvents,
    UpdateSelectiveEvents = UpdateSelectiveEvents,
    UpdateFrame = UpdateFrame,
    DecorateGroupFrame = DecorateGroupFrame,
    UpdateHealth = UpdateHealth,
    UpdatePower = UpdatePower,
    UpdateAbsorbs = UpdateAbsorbs,
    UpdateHealAbsorb = UpdateHealAbsorb,
    UpdateHealPrediction = UpdateHealPrediction,
    InvalidateCache = InvalidateCache,
    GRU_DeferredWork = GRU_DeferredWork,
    QUI_GF = QUI_GF,
}
]]
    local gfChunk = assert(SecretInstrument.loadString(gfSrc .. "\n" .. exportSuffix, "@QUI_GroupFrames/groupframes/groupframes.lua"))
    setfenv(gfChunk, env)
    local gf = gfChunk("QUI_GroupFrames", ns)

    -- Install lightweight Status + Auras spies on QUI_GF / ns.
    gf.QUI_GF.Status = {
        Configure = noop,
        Disable = noop,
        Clear = noop,
        ClearPings = noop,
        UpdateAssignments = noop,
        Update = function() counts.StatusUpdate = counts.StatusUpdate + 1 end,
    }
    ns.QUI_GroupFrameAuras = {
        _configGeneration = 1,
        TrackedAssistStale = function()
            counts.TrackedAssist = counts.TrackedAssist + 1
            return false
        end,
        UpdateStripContainers = noop,
        InvalidateLayout = function(self)
            self._configGeneration = self._configGeneration + 1
        end,
    }

    gf.QUI_GF.initialized = true
    gf._state.cachedModuleEnabled = true

    local function makeGroupUnitFrame(unit, isRaid)
        local frame = makeMockFrame("Button")
        frame._shown = true
        frame._isRaid = isRaid and true or false
        frame.healthBar = makeMockFrame("StatusBar")
        frame.healthText = makeMockFrame("FontString")
        frame.statusText = makeMockFrame("FontString")
        frame.powerBar = makeMockFrame("StatusBar")
        frame._powerSeparator = frame:CreateTexture()
        frame._powerBg = frame:CreateTexture()
        frame.absorbBar = makeMockFrame("StatusBar")
        frame.healAbsorbBar = makeMockFrame("StatusBar")
        frame.healPredictionBar = makeMockFrame("StatusBar")
        frame._quiDispelFeeder = { alive = true, container = makeMockFrame("Frame") }
        gf.QUI_GF.SetFrameUnit(frame, unit)
        gf.QUI_GF.AddFrameToMap(unit, frame)
        return frame
    end

    local function drainAfterTimers(maxRounds)
        for _ = 1, (maxRounds or 4) do
            if #afterTimers == 0 then break end
            local batch = afterTimers
            afterTimers = {}
            for i = 1, #batch do
                batch[i].cb()
            end
        end
    end

    local function resetCounts()
        for k in pairs(counts) do counts[k] = 0 end
    end

    return {
        gf = gf,
        ns = ns,
        env = env,
        db = db,
        units = units,
        setUnit = setUnit,
        counts = counts,
        resetCounts = resetCounts,
        makeGroupUnitFrame = makeGroupUnitFrame,
        createdTickers = createdTickers,
        afterTimers = afterTimers,
        drainAfterTimers = drainAfterTimers,
        skinBorderRGB = skinBorderRGB,
        setMode = function(raid, size)
            inRaid = raid
            inGroup = true
            numGroupMembers = size
        end,
        setCombat = function(c) inCombat = c end,
        advanceTime = function(dt) now = now + dt end,
        getMaxUnitEventArgCount = function() return maxUnitEventArgCount end,
    }
end

-- ============================================================================
-- 1. UpdateSelectiveEvents: power-bar gating across ALL group sizes & roles
-- ============================================================================
print("Section 1: Selective power events (all modes + healer/tank role scoping)")
do
    local h = buildGroupFramesHarness()
    local gf = h.gf
    local state = gf._state

    -- Populate 20-man Mythic raid: 2 tanks, 4 healers, 14 DPS
    local frames = {}
    for i = 1, 20 do
        local unit = "raid" .. i
        local role = (i <= 2) and "TANK" or (i <= 6 and "HEALER" or "DAMAGER")
        h.setUnit(unit, { role = role, class = (i <= 2 and "WARRIOR") or (i <= 6 and "PRIEST") or "MAGE" })
        frames[unit] = h.makeGroupUnitFrame(unit, true)
    end

    gf.RegisterEvents()

    -- Test showPowerBar = false across ALL 4 group modes: party, small (12), medium (20), large (30)
    local modeSpecs = {
        { name = "party",  raid = false, size = 5 },
        { name = "small",  raid = true,  size = 12 },
        { name = "medium", raid = true,  size = 20 },
        { name = "large",  raid = true,  size = 30 },
    }
    for _, spec in ipairs(modeSpecs) do
        h.setMode(spec.raid, spec.size)
        h.db.party.power.showPowerBar = false
        h.db.raid.power.showPowerBar = false
        gf.UpdateSelectiveEvents()
        local anyPowerReg = false
        for i = 1, 20 do
            local uef = state.unitEventFrames["raid" .. i]
            if uef and (uef.unitEvents.UNIT_POWER_UPDATE or uef.unitEvents.UNIT_MAXPOWER or uef.unitEvents.UNIT_DISPLAYPOWER) then
                anyPowerReg = true
            end
        end
        check("showPowerBar=false disables power events in " .. spec.name .. " mode",
            not state.unitEventActive.UNIT_POWER_UPDATE
            and not state.unitEventActive.UNIT_MAXPOWER
            and not state.unitEventActive.UNIT_DISPLAYPOWER
            and not anyPowerReg)
    end

    -- Opposite party vs raid power settings with real party tokens (guards GetGroupMode() selection)
    h.setUnit("party1", { role = "HEALER", class = "PRIEST" })
    h.makeGroupUnitFrame("party1", false)
    h.setMode(false, 5)
    h.db.party.power.showPowerBar = true
    h.db.party.power.powerBarOnlyHealers = false
    h.db.raid.power.showPowerBar = false
    gf.UpdateSelectiveEvents()
    check("party mode enables power events when party=true and raid=false",
        state.unitEventActive.UNIT_POWER_UPDATE == true
        and state.unitEventFrames.party1.unitEvents.UNIT_POWER_UPDATE ~= nil
        and state.unitEventFrames.party1.unitEvents.UNIT_POWER_UPDATE[1] == "party1")
    h.setMode(true, 20)
    gf.UpdateSelectiveEvents()
    check("raid mode disables power events when party=true and raid=false",
        not state.unitEventActive.UNIT_POWER_UPDATE
        and state.unitEventFrames.raid1.unitEvents.UNIT_POWER_UPDATE == nil)
    gf.QUI_GF.RemoveFrameFromMap("party1", gf.QUI_GF.unitFrameMap.party1[1])

    -- nil power settings table: UpdateSelectiveEvents disables power events (handoff line 49),
    -- UpdatePower never lazily creates a new bar, while an existing bar still draws cleanly
    -- (preserving qui_logger_groupframes_full_adapter_test compatibility).
    local savedRaidPower = h.db.raid.power
    h.db.raid.power = nil
    gf.InvalidateCache()
    gf.UpdateSelectiveEvents()
    local savedRaid3Bar = frames.raid3.powerBar
    frames.raid3.powerBar = nil
    gf.UpdatePower(frames.raid3)
    local noLazyCreate = (frames.raid3.powerBar == nil)
    frames.raid3.powerBar = savedRaid3Bar
    local pvExistingBefore = frames.raid3.powerBar.calls.SetValue
    gf.UpdatePower(frames.raid3)
    check("nil power settings disables power events, skips lazy bar creation, and still draws existing bar",
        state.unitEventActive.UNIT_POWER_UPDATE == nil
        and noLazyCreate
        and frames.raid3.powerBar.calls.SetValue == pvExistingBefore + 1)
    h.db.raid.power = savedRaidPower
    gf.InvalidateCache()

    -- Test 20-man Mythic raid with showPowerBar=true, powerBarOnlyHealers=true
    h.setMode(true, 20)
    h.db.raid.layout.groupBy = "NONE"
    h.db.raid.power.showPowerBar = true
    h.db.raid.power.powerBarOnlyHealers = true
    h.db.raid.power.powerBarOnlyTanks = false
    gf.UpdateSelectiveEvents()

    local regCount = 0
    local wrongUnitReg = false
    for i = 1, 20 do
        local u = "raid" .. i
        local uef = state.unitEventFrames[u]
        local hasPwr = uef and uef.unitEvents.UNIT_POWER_UPDATE ~= nil
        local hasMax = uef and uef.unitEvents.UNIT_MAXPOWER ~= nil
        local hasDisp = uef and uef.unitEvents.UNIT_DISPLAYPOWER ~= nil
        if hasPwr then regCount = regCount + 1 end
        local expect = (i >= 3 and i <= 6)
        if hasPwr ~= expect or hasMax ~= expect or hasDisp ~= expect then
            wrongUnitReg = true
        end
    end
    check("powerBarOnlyHealers registers power events ONLY for the 4 healers (80% drop)",
        regCount == 4 and not wrongUnitReg, "regCount=" .. tostring(regCount))
    check("PLAYER_ROLES_ASSIGNED registered on eventFrame when role-filtering power bars",
        gf.eventFrame.events.PLAYER_ROLES_ASSIGNED == true)
    check("RegisterUnitEvent strictly respects WoW <=2 units per frame limit",
        h.getMaxUnitEventArgCount() <= 2, "max=" .. tostring(h.getMaxUnitEventArgCount()))

    -- Dynamic role swap via PLAYER_ROLES_ASSIGNED: raid3 HEALER->DAMAGER, raid10 DAMAGER->HEALER
    h.units.raid3.role = "DAMAGER"
    h.units.raid10.role = "HEALER"
    gf.OnEvent(gf.eventFrame, "PLAYER_ROLES_ASSIGNED")
    check("PLAYER_ROLES_ASSIGNED unregisters power events from demoted healer raid3",
        state.unitEventFrames.raid3.unitEvents.UNIT_POWER_UPDATE == nil)
    check("PLAYER_ROLES_ASSIGNED registers power events on promoted healer raid10",
        state.unitEventFrames.raid10.unitEvents.UNIT_POWER_UPDATE ~= nil)
    check("PLAYER_ROLES_ASSIGNED updates raid3/raid10 powerBar visibility",
        frames.raid3._cachedPowerShown == false and frames.raid10._cachedPowerShown == true)

    -- Test powerBarOnlyTanks=true (without healers)
    h.units.raid3.role = "HEALER"
    h.units.raid10.role = "DAMAGER"
    h.db.raid.power.powerBarOnlyHealers = false
    h.db.raid.power.powerBarOnlyTanks = true
    state.InvalidateRoleCache()
    gf.UpdateSelectiveEvents()
    local tankReg = 0
    local tankWrong = false
    for i = 1, 20 do
        local u = "raid" .. i
        local hasPwr = state.unitEventFrames[u].unitEvents.UNIT_POWER_UPDATE ~= nil
        if hasPwr then tankReg = tankReg + 1 end
        if hasPwr ~= (i <= 2) then tankWrong = true end
    end
    check("powerBarOnlyTanks registers power events ONLY for the 2 tanks",
        tankReg == 2 and not tankWrong, "tankReg=" .. tostring(tankReg))

    -- Secret role fail-open + automatic recovery via ADDON_RESTRICTION_STATE_CHANGED & PLAYER_REGEN_ENABLED
    -- (WITHOUT calling UpdateSelectiveEvents manually!)
    h.units.raid15.role = SecretSentinel.MakeSecretSentinel()
    h.units.raid16.role = SecretSentinel.MakeSecretSentinel()
    gf.OnEvent(gf.eventFrame, "PLAYER_ROLES_ASSIGNED")
    check("secret UnitGroupRolesAssigned fails open (keeps power events, no throw)",
        state.unitEventFrames.raid15.unitEvents.UNIT_POWER_UPDATE ~= nil
        and frames.raid15._cachedPowerShown == true)
    check("secret role is NOT cached in _state.unitRoleCache",
        state.unitRoleCache.raid15 == nil)
    -- Make raid15 readable DAMAGER and fire ADDON_RESTRICTION_STATE_CHANGED -> hides bar & unsubscribes!
    h.units.raid15.role = "DAMAGER"
    gf.OnEvent(gf.eventFrame, "ADDON_RESTRICTION_STATE_CHANGED")
    h.drainAfterTimers(2)
    check("ADDON_RESTRICTION_STATE_CHANGED reconciles previously secret role (hides bar & unsubscribes)",
        state.unitEventFrames.raid15.unitEvents.UNIT_POWER_UPDATE == nil
        and frames.raid15._cachedPowerShown == false)
    -- Make raid16 readable DAMAGER and fire PLAYER_REGEN_ENABLED -> hides bar & unsubscribes!
    h.units.raid16.role = "DAMAGER"
    gf.OnEvent(gf.eventFrame, "PLAYER_REGEN_ENABLED")
    check("PLAYER_REGEN_ENABLED reconciles previously secret role (hides bar & unsubscribes)",
        state.unitEventFrames.raid16.unitEvents.UNIT_POWER_UPDATE == nil
        and frames.raid16._cachedPowerShown == false)

    -- Attach raidHeader with all 20 frames before PLAYER_ENTERING_WORLD & GRU_DeferredWork tests
    local raidHeader = h.env.CreateFrame("Frame")
    raidHeader._shown = true
    for i = 1, 20 do
        local u = "raid" .. i
        frames[u]:SetAttribute("unit", u)
        raidHeader:SetAttribute("child" .. i, frames[u])
    end
    h.db.raid.layout.groupBy = "NONE"
    gf.QUI_GF.headers.raid = raidHeader

    -- Cold login PLAYER_ENTERING_WORLD: raid1 starts with role='NONE', resolves to 'HEALER' before PEW
    h.db.raid.power.powerBarOnlyHealers = true
    h.db.raid.power.powerBarOnlyTanks = false
    h.units.raid1.role = "NONE"
    state.InvalidateRoleCache()
    gf.UpdateSelectiveEvents()
    check("cold login raid1 with initial 'NONE' role has no power events yet",
        state.unitEventFrames.raid1.unitEvents.UNIT_POWER_UPDATE == nil)
    h.units.raid1.role = "HEALER"
    gf.OnEvent(gf.eventFrame, "PLAYER_ENTERING_WORLD")
    h.drainAfterTimers(2)
    check("PLAYER_ENTERING_WORLD invalidates stale 'NONE' role and subscribes raid1 healer power events",
        state.unitEventFrames.raid1.unitEvents.UNIT_POWER_UPDATE ~= nil
        and state.unitEventFrames.raid1.unitEvents.UNIT_POWER_UPDATE[1] == "raid1"
        and frames.raid1._cachedPowerShown == true)
    h.units.raid1.role = "TANK"
    h.db.raid.power.powerBarOnlyHealers = false
    h.db.raid.power.powerBarOnlyTanks = true
    state.InvalidateRoleCache()
    gf.UpdateSelectiveEvents()

    -- Newly added DAMAGER unit directly via RegisterUnitEventsForUnit (no subsequent SyncPowerEventRegistrations!)
    h.setUnit("raid21", { role = "DAMAGER", class = "MAGE" })
    h.makeGroupUnitFrame("raid21", true)
    check("RegisterUnitEventsForUnit directly filters out non-tank power events on new unit",
        state.unitEventFrames.raid21.unitEvents.UNIT_POWER_UPDATE == nil
        and state.unitEventFrames.raid21.unitEvents.UNIT_HEALTH[1] == "raid21")
    gf.QUI_GF.RemoveFrameFromMap("raid21", gf.QUI_GF.unitFrameMap.raid21[1])

    -- Roster swap via GRU_DeferredWork: raid1 (was TANK) swaps with raid8 (was DAMAGER)
    h.units.raid1.role = "DAMAGER"
    h.units.raid8.role = "TANK"
    h.units.raid1.guid = "Player-1-swapped-dps"
    h.units.raid8.guid = "Player-1-swapped-tank"
    gf.GRU_DeferredWork()
    check("GRU_DeferredWork invalidates role cache and re-syncs power events across roster swaps",
        state.unitEventFrames.raid1.unitEvents.UNIT_POWER_UPDATE == nil
        and state.unitEventFrames.raid8.unitEvents.UNIT_POWER_UPDATE ~= nil)
end

-- ============================================================================
-- 2. Unfiltered UNIT_* events moved to per-unit frames & UnregisterEvents cleanup
-- ============================================================================
print("Section 2: Unit-scoped events, UNIT_FLAGS life gate, & UnregisterEvents ticker cleanup")
do
    local h = buildGroupFramesHarness()
    local gf = h.gf
    local state = gf._state

    h.setUnit("raid1", { role = "HEALER", class = "PRIEST" })
    local f1 = h.makeGroupUnitFrame("raid1", true)
    gf.RegisterEvents()

    local movedEvents = {
        "UNIT_THREAT_SITUATION_UPDATE",
        "UNIT_FLAGS",
        "UNIT_PHASE",
        "UNIT_FACTION",
        "INCOMING_RESURRECT_CHANGED",
        "INCOMING_SUMMON_CHANGED",
    }
    local anyGlobal = false
    local allUnitScoped = true
    local allExactToken = true
    for _, ev in ipairs(movedEvents) do
        if gf.eventFrame.events[ev] then anyGlobal = true end
        local reg = state.unitEventFrames.raid1 and state.unitEventFrames.raid1.unitEvents[ev]
        if not reg then
            allUnitScoped = false
        elseif reg[1] ~= "raid1" or #reg ~= 1 then
            allExactToken = false
        end
    end
    check("none of the 6 UNIT_*/INCOMING_* events are globally registered on eventFrame",
        not anyGlobal)
    check("all 6 moved events are unit-scoped via RegisterUnitEvent on active unit frames with exact token",
        allUnitScoped and allExactToken)

    -- Active-scope threat gating: raid threat disabled while party threat enabled unregisters raid threat!
    h.setMode(true, 20)
    h.db.party.indicators.showThreatBorder = true
    h.db.raid.indicators.showThreatBorder = false
    gf.UpdateSelectiveEvents()
    check("raid showThreatBorder=false unregisters UNIT_THREAT_SITUATION_UPDATE even when party threat is true",
        state.unitEventFrames.raid1.unitEvents.UNIT_THREAT_SITUATION_UPDATE == nil)

    -- Live combat RefreshSettings updates power & threat subscriptions immediately!
    h.setCombat(true)
    h.db.raid.indicators.showThreatBorder = true
    h.db.raid.power.showPowerBar = false
    gf.QUI_GF:RefreshSettings()
    check("live combat RefreshSettings updates threat & power subscriptions immediately",
        state.unitEventFrames.raid1.unitEvents.UNIT_THREAT_SITUATION_UPDATE ~= nil
        and state.unitEventFrames.raid1.unitEvents.UNIT_POWER_UPDATE == nil
        and f1._cachedPowerShown == false)
    h.db.raid.power.showPowerBar = true
    gf.QUI_GF:RefreshSettings()
    check("live combat RefreshSettings re-enables power subscriptions and powerBar visibility immediately",
        state.unitEventFrames.raid1.unitEvents.UNIT_POWER_UPDATE ~= nil
        and f1._cachedPowerShown == true)
    h.setCombat(false)

    -- Seed cached life state via UpdateFrame, then fire UNIT_FLAGS with unchanged life state
    gf.UpdateFrame(f1)
    local hpBefore = f1.healthBar.calls.SetValue
    local pwrBefore = f1.powerBar.calls.SetValue
    h.resetCounts()
    gf.OnEvent(state.unitEventFrames.raid1, "UNIT_FLAGS", "raid1")
    check("UNIT_FLAGS with unchanged life state skips UpdateHealth and UpdatePower",
        f1.healthBar.calls.SetValue == hpBefore and f1.powerBar.calls.SetValue == pwrBefore)
    check("UNIT_FLAGS still updates Status indicators and TrackedSlotAssist",
        h.counts.StatusUpdate == 1 and h.counts.TrackedAssist == 1)

    -- UNIT_HEALTH consuming life transition BEFORE UNIT_FLAGS must NOT starve UpdatePower!
    h.units.raid1.power = 82
    gf.UpdateFrame(f1)
    check("initial alive power is 82", f1.powerBar._value == 82)
    h.units.raid1.dead = true
    h.units.raid1.power = 0
    h.advanceTime(1)
    gf.OnEvent(state.unitEventFrames.raid1, "UNIT_HEALTH", "raid1")
    gf.OnEvent(state.unitEventFrames.raid1, "UNIT_FLAGS", "raid1")
    check("UNIT_FLAGS updates power to 0 even when UNIT_HEALTH already consumed death transition",
        f1.powerBar._value == 0, "got " .. tostring(f1.powerBar._value))
    h.units.raid1.dead = false
    h.units.raid1.power = 73
    h.advanceTime(1)
    gf.OnEvent(state.unitEventFrames.raid1, "UNIT_HEALTH", "raid1")
    gf.OnEvent(state.unitEventFrames.raid1, "UNIT_FLAGS", "raid1")
    check("UNIT_FLAGS updates power to 73 even when UNIT_HEALTH already consumed resurrection transition",
        f1.powerBar._value == 73, "got " .. tostring(f1.powerBar._value))

    -- UNIT_FLAGS when unit dies directly DOES trigger UpdateHealth & UpdatePower
    hpBefore = f1.healthBar.calls.SetValue
    pwrBefore = f1.powerBar.calls.SetValue
    h.units.raid1.dead = true
    gf.OnEvent(state.unitEventFrames.raid1, "UNIT_FLAGS", "raid1")
    check("UNIT_FLAGS with death transition DOES run UpdateHealth and UpdatePower",
        f1.healthBar.calls.SetValue == hpBefore + 1
        and f1.powerBar.calls.SetValue == pwrBefore + 1
        and f1.healthBar._value == 0)

    -- UnregisterEvents cancels BOTH assistSweepTicker and rangeCheckTicker
    local assistTicker = state.assistSweepTicker
    local rangeCancelled = false
    state.rangeCheckTicker = { Cancel = function() rangeCancelled = true end }
    check("RegisterEvents created assistSweepTicker", assistTicker ~= nil and not assistTicker.cancelled)
    gf.UnregisterEvents()
    check("UnregisterEvents cancels and nils _state.assistSweepTicker",
        assistTicker.cancelled == true and state.assistSweepTicker == nil)
    check("UnregisterEvents cancels and nils _state.rangeCheckTicker",
        rangeCancelled == true and state.rangeCheckTicker == nil)
end

-- ============================================================================
-- 3. UpdatePower hot-path caching, UNIT_DISPLAYPOWER, & secret-value safety
-- ============================================================================
print("Section 3: UpdatePower caching, UNIT_DISPLAYPOWER, & secret safety")
do
    local h = buildGroupFramesHarness()
    local gf = h.gf
    local state = gf._state

    h.db.raid.power.showPowerBar = true
    h.db.raid.power.powerBarOnlyHealers = true
    h.setUnit("raid1", { role = "HEALER", class = "DRUID", powerType = 0, power = 80, maxPower = 100 })
    local f1 = h.makeGroupUnitFrame("raid1", true)

    h.resetCounts()
    for tick = 1, 50 do
        h.units.raid1.power = tick
        gf.UpdatePower(f1)
    end
    check("UpdatePower calls ResizeHealthForPower only ONCE across 50 ticks",
        h.counts.ResizeHealthForPower == 1, "got " .. h.counts.ResizeHealthForPower)
    check("UpdatePower calls powerBar:Show / separator / bg only ONCE across 50 ticks",
        f1.powerBar.calls.Show == 1
        and f1._powerSeparator.calls.Show == 1
        and f1._powerBg.calls.Show == 1)
    check("UpdatePower queries UnitGroupRolesAssigned only ONCE across 50 ticks",
        h.counts.UnitGroupRolesAssigned == 1, "got " .. h.counts.UnitGroupRolesAssigned)
    check("UpdatePower queries UnitPowerType only ONCE across 50 ticks",
        h.counts.UnitPowerType == 1, "got " .. h.counts.UnitPowerType)
    check("UpdatePower calls SetMinMaxValues only ONCE when maxPower is unchanged",
        f1.powerBar.calls.SetMinMaxValues == 1, "got " .. f1.powerBar.calls.SetMinMaxValues)
    check("UpdatePower calls SetStatusBarColor only ONCE when color is unchanged",
        f1.powerBar.calls.SetStatusBarColor == 1, "got " .. f1.powerBar.calls.SetStatusBarColor)
    check("UpdatePower updates powerBar:SetValue on every tick",
        f1.powerBar.calls.SetValue == 50 and f1.powerBar._value == 50)

    -- UNIT_DISPLAYPOWER (e.g. Druid shifts Mana -> Energy) invalidates power type & maxPower
    h.units.raid1.powerType = 3 -- Energy (yellow: 1, 1, 0)
    h.units.raid1.maxPower = 100 -- same numerical max, must still re-sync
    h.units.raid1.power = 45
    h.advanceTime(1)
    gf.OnEvent(nil, "UNIT_DISPLAYPOWER", "raid1")
    check("UNIT_DISPLAYPOWER re-queries UnitPowerType and updates color to Energy yellow",
        h.counts.UnitPowerType == 2
        and f1.powerBar._r == 1 and f1.powerBar._g == 1 and f1.powerBar._b == 0
        and f1.powerBar.calls.SetMinMaxValues == 2)

    -- Secret power / maxPower / powerType under AST instrumentation
    local secPwr = SecretSentinel.MakeSecretSentinel()
    local secMax = SecretSentinel.MakeSecretSentinel()
    local secType = SecretSentinel.MakeSecretSentinel()
    h.units.raid1.power = secPwr
    h.units.raid1.maxPower = secMax
    h.units.raid1.powerType = secType
    state.unitPowerTypeCache.raid1 = nil
    f1._cachedPowerType = nil
    local minMaxBefore = f1.powerBar.calls.SetMinMaxValues
    local okSecPwr, errSecPwr = pcall(gf.UpdatePower, f1)
    check("UpdatePower handles secret power/maxPower/powerType without throwing or hiding",
        okSecPwr and f1._cachedPowerShown == true
        and f1.powerBar._value == secPwr
        and f1.powerBar._max == secMax
        and f1.powerBar.calls.SetMinMaxValues == minMaxBefore + 1,
        tostring(errSecPwr))
    check("secret maxPower invalidates _lastMaxPower and secret powerType is never cached",
        f1._lastMaxPower == nil and state.unitPowerTypeCache.raid1 == nil)

    -- Post-combat recovery: plain maxPower == pre-combat 100 MUST still call SetMinMaxValues!
    h.units.raid1.power = 70
    h.units.raid1.maxPower = 100
    h.units.raid1.powerType = 0 -- back to Mana
    gf.UpdatePower(f1)
    -- Role-filtering suspension & restoration clears stale powerType across form shift while unsubscribed!
    gf.RegisterEvents()
    gf.UpdateSelectiveEvents()
    h.units.raid1.role = "DAMAGER" -- demote healer -> unsubscribes UNIT_DISPLAYPOWER
    gf.OnEvent(gf.eventFrame, "PLAYER_ROLES_ASSIGNED")
    check("demoting healer calls ResizeHealthForPower(false) and hides power bar",
        f1._cachedPowerShown == false and f1.powerBar._shown == false)
    h.units.raid1.powerType = 3 -- Druid shifts to Energy while UNIT_DISPLAYPOWER is unsubscribed!
    h.units.raid1.role = "HEALER" -- promote back -> must clear cached mana & color yellow Energy!
    gf.OnEvent(gf.eventFrame, "PLAYER_ROLES_ASSIGNED")
    check("re-promoting healer after form shift while unsubscribed displays Energy yellow (not stale Mana)",
        f1.powerBar._r == 1 and f1.powerBar._g == 1 and f1.powerBar._b == 0,
        ("rgb=%s,%s,%s"):format(tostring(f1.powerBar._r), tostring(f1.powerBar._g), tostring(f1.powerBar._b)))
end

-- ============================================================================
-- 4. UpdateHealth hot-path caching, fast sink-forward, & secret-value safety
-- ============================================================================
print("Section 4: UpdateHealth caching, direct SafeCall sink, & secret safety")
do
    local h = buildGroupFramesHarness()
    local gf = h.gf

    h.setUnit("raid1", { class = "PALADIN", healthPct = 85, health = 85000, maxHealth = 100000, missing = 15000 })
    local f1 = h.makeGroupUnitFrame("raid1", true)

    h.resetCounts()
    for tick = 1, 50 do
        h.units.raid1.healthPct = 50 + (tick % 50)
        gf.UpdateHealth(f1)
    end
    check("UpdateHealth calls SetBackdropFillColor (dark mode visuals) only ONCE across 50 ticks",
        h.counts.SetBackdropFillColor == 1, "got " .. h.counts.SetBackdropFillColor)
    check("UpdateHealth calls Feeder.SetLifeGate only ONCE across 50 ticks",
        h.counts.SetLifeGate == 1, "got " .. h.counts.SetLifeGate)
    check("UpdateHealth queries UnitClass only ONCE across 50 ticks",
        h.counts.UnitClass == 1, "got " .. h.counts.UnitClass)
    check("UpdateHealth calls healthBar:SetStatusBarColor only ONCE across 50 ticks",
        f1.healthBar.calls.SetStatusBarColor == 1, "got " .. f1.healthBar.calls.SetStatusBarColor)
    check("UpdateHealth calls healthText:SetTextColor only ONCE across 50 ticks",
        f1.healthText.calls.SetTextColor == 1, "got " .. f1.healthText.calls.SetTextColor)
    check("UpdateHealth uses direct cached-method ns.SafeCall (0 SafeCallMethod calls)",
        h.counts.SafeCall == 50 and h.counts.SafeCallMethod == 0,
        ("SafeCall=%d SafeCallMethod=%d"):format(h.counts.SafeCall, h.counts.SafeCallMethod))
    check("UpdateHealth still updates healthBar:SetValue and healthText:SetFormattedText every tick",
        f1.healthBar.calls.SetValue == 50 and f1.healthText.calls.SetFormattedText == 50)

    -- Death -> Resurrect -> Death updates SetLifeGate AND clears stale health text on second death!
    h.units.raid1.dead = true
    gf.UpdateHealth(f1)
    gf.UpdateHealth(f1) -- repeated dead tick must not re-fire SetLifeGate or SetText("")
    check("dead transition fires SetLifeGate once and skips duplicate dead ticks",
        h.counts.SetLifeGate == 2 and f1.healthText.calls.SetText == 1)

    h.units.raid1.dead = false
    gf.UpdateHealth(f1)
    check("alive transition restores SetLifeGate and clears _lastHealthTextEmpty",
        h.counts.SetLifeGate == 3 and f1._lastHealthTextEmpty == false)

    h.units.raid1.dead = true
    local textCallsBeforeDeath2 = f1.healthText.calls.SetText
    gf.UpdateHealth(f1)
    check("second death after resurrection clears health text again (no stale text)",
        f1.healthText.calls.SetText == textCallsBeforeDeath2 + 1 and f1.healthText._text == "")
    h.units.raid1.dead = false
    gf.UpdateHealth(f1)

    -- Deferred dispel feeder creation during combat must NOT lose the dead-unit life gate!
    h.setUnit("raid9", { class = "PRIEST", dead = true })
    local fDead = h.makeGroupUnitFrame("raid9", true)
    fDead._quiDispelFeeder = nil -- feeder creation deferred during combat
    gf.UpdateHealth(fDead)
    check("UpdateHealth on dead unit with deferred nil feeder does NOT cache _cachedLifeGate=false",
        fDead._cachedLifeGate == nil)
    -- Feeder gets created after combat with default alive=true
    fDead._quiDispelFeeder = { alive = true, container = h.env.CreateFrame("Frame") }
    fDead._quiDispelFeeder.container:Show()
    gf.UpdateHealth(fDead)
    check("next UpdateHealth after deferred feeder creation applies dead life gate and hides container",
        fDead._quiDispelFeeder.alive == false and not fDead._quiDispelFeeder.container:IsShown())

    -- Also verify real groupframes_dispel_feeder.lua initializes alive=false on creation for dead frame
    do
        local dfNs = {
            Helpers = h.ns.Helpers,
            SafeCall = h.ns.SafeCall,
            QUI_GroupFrameChrome = h.ns.QUI_GroupFrameChrome,
        }
        local dfChunk = assert(SecretSentinel.LoadInstrumented("QUI_GroupFrames/groupframes/groupframes_dispel_feeder.lua"))
        setfenv(dfChunk, h.env)
        dfChunk("QUI_GroupFrames", dfNs)
        local realFeeder = assert(dfNs.QUI_GFDispelFeeder)
        local fRealDead = h.env.CreateFrame("Button")
        fRealDead._cachedLifeDead = true
        check("real Feeder.SetLifeGate returns false when _quiDispelFeeder is nil",
            realFeeder.SetLifeGate(fRealDead, false) == false)
        fRealDead._quiDispelFeeder = { alive = true, configShown = true, container = h.env.CreateFrame("Frame") }
        fRealDead._quiDispelFeeder.container:Show()
        check("real Feeder.SetLifeGate applies alive=false and returns true when feeder exists",
            realFeeder.SetLifeGate(fRealDead, false) == true
            and fRealDead._quiDispelFeeder.alive == false
            and not fRealDead._quiDispelFeeder.container:IsShown())
    end

    -- InvalidateCache bumps settingsGen & rosterCacheGen so color/backdrop reapply
    local bgBefore = h.counts.SetBackdropFillColor
    h.db.raid.health.healthTextColor = { 0.8, 0.9, 1.0, 1.0 }
    h.db.raid.general.darkMode = true
    gf.InvalidateCache()
    gf.UpdateHealth(f1)
    check("InvalidateCache refreshes darkMode visuals and healthText color on next UpdateHealth",
        h.counts.SetBackdropFillColor == bgBefore + 1
        and f1.healthText.calls.SetTextColor == 2
        and f1.healthText._tr == 0.8,
        ("bg=%d (was %d) textColorCalls=%d"):format(
            h.counts.SetBackdropFillColor, bgBefore, f1.healthText.calls.SetTextColor))

    -- Secret healthPct / health / missing / class / flags under AST instrumentation
    -- Assert the secret percentage is actually forwarded (not dropped/cleared)!
    h.db.raid.general.darkMode = false
    gf.InvalidateCache()
    for _, style in ipairs({ "percent", "absolute", "both", "deficit" }) do
        h.db.raid.health.healthDisplayStyle = style
        local secPct = SecretSentinel.MakeSecretSentinel()
        h.units.raid1.healthPct = secPct
        h.units.raid1.health = SecretSentinel.MakeSecretSentinel()
        h.units.raid1.missing = SecretSentinel.MakeSecretSentinel()
        h.units.raid1.class = SecretSentinel.MakeSecretSentinel()
        h.units.raid1.connected = SecretSentinel.MakeSecretSentinel()
        h.units.raid1.dead = SecretSentinel.MakeSecretSentinel()
        local fmtBefore = f1.healthText.calls.SetFormattedText
        local okH, errH = pcall(gf.UpdateHealth, f1)
        check("UpdateHealth secret values safe for style=" .. style, okH, tostring(errH))
        if style == "percent" then
            check("secret healthPct is actually forwarded to healthText:SetFormattedText",
                f1.healthText.calls.SetFormattedText == fmtBefore + 1
                and f1.healthText._lastFmt == "%.0f%%"
                and f1.healthText._lastArgs
                and f1.healthText._lastArgs[1] == secPct)
        end
    end
    check("secret UnitClass is never cached in _state.unitClassCache",
        gf._state.unitClassCache.raid1 == nil)

    -- Unit rebind via SetFrameUnit & DecorateGroupFrame OnAttributeChanged clears frame caches
    h.setUnit("raid2", { class = "WARRIOR", healthPct = 42, power = 90 })
    gf.QUI_GF.SetFrameUnit(f1, "raid2")
    check("SetFrameUnit clears cached health/power/life state on unit rebind",
        f1._cachedLifeDead == nil and f1._lastHealthColorR == nil and f1._cachedPowerShown == nil)

    local fDec = h.env.CreateFrame("Button")
    fDec._shown = true
    fDec:SetAttribute("unit", "raid1")
    h.units.raid1.dead = false
    h.units.raid1.connected = true
    h.units.raid1.class = "PALADIN"
    h.units.raid1.healthPct = 80
    h.units.raid1.absorb = 5000
    fDec._lastAbsorbShown = true -- simulate stale cache before Chrome.Apply hides absorbBar
    gf.DecorateGroupFrame(fDec)
    check("DecorateGroupFrame clears _lastAbsorbShown after Chrome.Apply so absorbBar is not stuck hidden",
        fDec._lastAbsorbShown == nil)
    gf.UpdateAbsorbs(fDec)
    check("UpdateAbsorbs shows absorbBar after DecorateGroupFrame", fDec.absorbBar._shown == true)
    -- Exercise real OnAttributeChanged hook rebind raid1 -> raid2
    fDec.scripts.OnAttributeChanged(fDec, "unit", "raid2")
    check("OnAttributeChanged rebind clears caches and repaints new unit raid2",
        gf.QUI_GF.GetFrameUnit(fDec) == "raid2" and fDec.healthBar._value == 42)
end

-- ============================================================================
-- 5. UpdateAbsorbs, UpdateHealAbsorb, UpdateHealPrediction caching & secrets
-- ============================================================================
print("Section 5: Absorb / HealAbsorb / HealPrediction caching & secret safety")
do
    local h = buildGroupFramesHarness()
    local gf = h.gf

    h.setUnit("raid1", {
        class = "PRIEST", maxHealth = 100000,
        absorb = 15000, healAbsorb = 8000, incomingHeal = 12000,
    })
    local f1 = h.makeGroupUnitFrame("raid1", true)

    h.resetCounts()
    for tick = 1, 40 do
        h.units.raid1.absorb = 10000 + tick * 10
        h.units.raid1.healAbsorb = 5000 + tick * 10
        h.units.raid1.incomingHeal = 8000 + tick * 10
        gf.UpdateAbsorbs(f1)
        gf.UpdateHealAbsorb(f1)
        gf.UpdateHealPrediction(f1)
    end

    check("UpdateAbsorbs calls SetMinMaxValues and Show only ONCE across 40 ticks",
        f1.absorbBar.calls.SetMinMaxValues == 1
        and f1.absorbBar.calls.Show == 1
        and f1.absorbBar.calls.SetValue == 40)
    check("UpdateHealAbsorb calls SetMinMaxValues and Show only ONCE across 40 ticks",
        f1.healAbsorbBar.calls.SetMinMaxValues == 1
        and f1.healAbsorbBar.calls.Show == 1
        and f1.healAbsorbBar.calls.SetValue == 40)
    check("UpdateHealPrediction calls SetMinMaxValues and Show only ONCE across 40 ticks",
        f1.healPredictionBar.calls.SetMinMaxValues == 1
        and f1.healPredictionBar.calls.Show == 1
        and f1.healPredictionBar.calls.SetValue == 40)
    check("Absorb/HealAbsorb/HealPred avoid UnitIsConnected and UnitIsGhost calls",
        h.counts.UnitIsConnected == 0 and h.counts.UnitIsGhost == 0)
    check("Absorb/HealPred share cached UnitClass (1 call across 80 ticks)",
        h.counts.UnitClass == 1, "got " .. h.counts.UnitClass)

    -- Zero absorb hides once and skips duplicate Hide/SetValue(0)
    h.units.raid1.absorb = 0
    gf.UpdateAbsorbs(f1)
    gf.UpdateAbsorbs(f1)
    gf.UpdateAbsorbs(f1)
    check("zero absorb hides once and skips redundant Hide/SetValue(0) on subsequent ticks",
        f1.absorbBar.calls.Hide == 1 and f1.absorbBar.calls.SetValue == 41)

    -- Secret maxHP + secret amounts AND explicit secret _maxHP parameter under AST instrumentation
    local secMaxHP = SecretSentinel.MakeSecretSentinel()
    h.units.raid1.maxHealth = secMaxHP
    h.units.raid1.absorb = SecretSentinel.MakeSecretSentinel()
    h.units.raid1.healAbsorb = SecretSentinel.MakeSecretSentinel()
    h.units.raid1.incomingHeal = SecretSentinel.MakeSecretSentinel()
    local okAbs, errAbs = pcall(gf.UpdateAbsorbs, f1)
    local okHA, errHA = pcall(gf.UpdateHealAbsorb, f1)
    local okHP, errHP = pcall(gf.UpdateHealPrediction, f1)
    check("UpdateAbsorbs/HealAbsorb/HealPrediction handle secret maxHP + values without throw",
        okAbs and okHA and okHP
        and f1._lastAbsorbMaxHP == nil
        and f1._lastHealAbsorbMaxHP == nil
        and f1._lastHealPredMaxHP == nil,
        tostring(errAbs or errHA or errHP))
    local okArg1, errArg1 = pcall(gf.UpdateAbsorbs, f1, "raid1", secMaxHP)
    local okArg2, errArg2 = pcall(gf.UpdateHealAbsorb, f1, "raid1", secMaxHP)
    local okArg3, errArg3 = pcall(gf.UpdateHealPrediction, f1, "raid1", secMaxHP)
    check("UpdateAbsorbs/HealAbsorb/HealPrediction accept explicit secret _maxHP arg without throw",
        okArg1 and okArg2 and okArg3, tostring(errArg1 or errArg2 or errArg3))

    -- Plain maxHP recovery after secret re-syncs SetMinMaxValues even when equal to pre-secret 100000
    h.units.raid1.maxHealth = 100000
    h.units.raid1.absorb = 5000
    h.units.raid1.healAbsorb = 4000
    h.units.raid1.incomingHeal = 3000
    gf.UpdateAbsorbs(f1)
    gf.UpdateHealAbsorb(f1)
    gf.UpdateHealPrediction(f1)
    check("plain maxHP after secret maxHP re-syncs SetMinMaxValues on all 3 overlay bars",
        f1.absorbBar.calls.SetMinMaxValues == 4
        and f1.healAbsorbBar.calls.SetMinMaxValues == 4
        and f1.healPredictionBar.calls.SetMinMaxValues == 4)

    -- Dead unit hides all 3 overlay bars
    h.units.raid1.dead = true
    gf.UpdateAbsorbs(f1)
    gf.UpdateHealAbsorb(f1)
    gf.UpdateHealPrediction(f1)
    check("dead unit hides absorb, healAbsorb, and healPrediction bars",
        f1._lastAbsorbShown == false and not f1.absorbBar._shown
        and f1._lastHealAbsorbShown == false and not f1.healAbsorbBar._shown
        and f1._lastHealPredShown == false and not f1.healPredictionBar._shown)
end

-- ============================================================================
-- 6. groupframes_aura_render.lua: SetSize dedupe & GetSkinBorderColor cache
-- ============================================================================
print("Section 6: Aura renderer SetSize dedupe & skin border color caching")
do
    local h = buildGroupFramesHarness()
    local R = h.ns.QUI_GroupFrameAuraRender
    local gf = h.gf

    h.setUnit("raid1", { class = "PRIEST" })
    local f1 = h.makeGroupUnitFrame("raid1", true)

    local iconElement = {
        id = "tracked_buffs",
        mode = "tracked",
        displayType = "icon",
        auraType = "HELPFUL",
        spells = { 17, 139 },
        iconSize = 18,
        spacing = 2,
        anchor = "TOPLEFT",
        maxIcons = 4,
    }
    local matches = {
        [17]  = { auraInstanceID = 101, spellId = 17,  icon = 135940 },
        [139] = { auraInstanceID = 102, spellId = 139, icon = 135953 },
    }

    h.resetCounts()
    for _ = 1, 50 do
        R:RenderIcon(f1, iconElement, matches)
    end
    local icon1 = f1._quiAuraRender.tracked_buffs.icons[1]
    local icon2 = f1._quiAuraRender.tracked_buffs.icons[2]
    -- CreateIconFrame calls SetSize(16, 16) once on creation, then RenderIcon sets 18x18 once = 2 total.
    check("RenderIcon avoids redundant icon:SetSize calls across 50 aura renders",
        icon1.calls.SetSize == 2 and icon2.calls.SetSize == 2,
        ("icon1=%d icon2=%d"):format(icon1.calls.SetSize, icon2.calls.SetSize))
    check("GetSkinBorderColor is cached across 50 RenderIcon calls (called once)",
        h.counts.skinBorderColor == 1, "got " .. h.counts.skinBorderColor)

    -- Changing element.iconSize DOES resize the icons once
    iconElement.iconSize = 22
    R:RenderIcon(f1, iconElement, matches)
    R:RenderIcon(f1, iconElement, matches)
    check("RenderIcon applies SetSize once when iconSize changes",
        icon1.calls.SetSize == 3 and icon1._w == 22)

    -- External non-square resize (22x9) is detected and restored to 22x22 on next RenderIcon
    icon1._h = 9
    R:RenderIcon(f1, iconElement, matches)
    check("RenderIcon detects external dimension change (22x9 -> 22x22) and restores square size",
        icon1.calls.SetSize == 4 and icon1._w == 22 and icon1._h == 22)

    -- RenderSquare also deduplicates SetSize and shares cached GetSkinBorderColor
    local sqElement = {
        id = "tracked_sq",
        mode = "tracked",
        displayType = "square",
        auraType = "HELPFUL",
        spells = { 17 },
        iconSize = 10,
        anchor = "TOPRIGHT",
        color = { 0.2, 0.8, 0.4, 1 },
    }
    for _ = 1, 20 do
        R:RenderSquare(f1, sqElement, matches)
    end
    local sqIcon = f1._quiAuraRender.tracked_sq.icons[1]
    check("RenderSquare avoids redundant icon:SetSize across 20 renders and uses skin border cache",
        sqIcon.calls.SetSize == 2 and h.counts.skinBorderColor == 1,
        ("sqSetSize=%d skinCalls=%d"):format(sqIcon.calls.SetSize, h.counts.skinBorderColor))

    -- InvalidateCache() (from groupframes.lua) invalidates Render's skin border cache!
    h.skinBorderRGB[1], h.skinBorderRGB[2], h.skinBorderRGB[3] = 0.9, 0.4, 0.1
    gf.InvalidateCache()
    R:RenderIcon(f1, iconElement, matches)
    check("groupframes InvalidateCache invalidates aura renderer skin border cache",
        h.counts.skinBorderColor == 2 and icon1._borderR == 0.9,
        ("skinCalls=%d r=%s"):format(h.counts.skinBorderColor, tostring(icon1._borderR)))

    -- _configGeneration increment also invalidates skin border cache!
    h.skinBorderRGB[1] = 0.5
    h.ns.QUI_GroupFrameAuras:InvalidateLayout()
    R:RenderIcon(f1, iconElement, matches)
    check("QUI_GroupFrameAuras _configGeneration bump invalidates skin border cache",
        h.counts.skinBorderColor == 3 and icon1._borderR == 0.5)

    -- Secret GetWidth/GetHeight on aura icon & square must NOT throw (SecretWhenAnchoringSecret)
    local origW, origH = icon1.GetWidth, icon1.GetHeight
    icon1.GetWidth = function() return SecretSentinel.MakeSecretSentinel() end
    icon1.GetHeight = function() return SecretSentinel.MakeSecretSentinel() end
    local okSecIcon, errSecIcon = pcall(R.RenderIcon, R, f1, iconElement, matches)
    icon1.GetWidth, icon1.GetHeight = origW, origH
    check("RenderIcon survives secret GetWidth/GetHeight without throwing",
        okSecIcon, tostring(errSecIcon))

    local origSW, origSH = sqIcon.GetWidth, sqIcon.GetHeight
    sqIcon.GetWidth = function() return SecretSentinel.MakeSecretSentinel() end
    sqIcon.GetHeight = function() return SecretSentinel.MakeSecretSentinel() end
    local okSecSq, errSecSq = pcall(R.RenderSquare, R, f1, sqElement, matches)
    sqIcon.GetWidth, sqIcon.GetHeight = origSW, origSH
    check("RenderSquare survives secret GetWidth/GetHeight without throwing",
        okSecSq, tostring(errSecSq))
end

-- ============================================================================
-- 6b. R3 Hardening: Secret-Role Pending Reconcile, Combat Missing PowerBar, Missing Feeder
-- ============================================================================
print("Section 6b: R3 hardening (secret-role reconcile, combat powerBar create, missing feeder)")
do
    local h = buildGroupFramesHarness()
    local gf = h.gf
    local state = gf._state

    h.setMode(true, 20)
    h.db.raid.layout.groupBy = "NONE"
    h.db.raid.power.showPowerBar = true
    h.db.raid.power.powerBarOnlyHealers = true
    h.setUnit("raid9", { role = SecretSentinel.MakeSecretSentinel(), class = "MAGE", power = 50, maxPower = 100 })
    local f9 = h.makeGroupUnitFrame("raid9", true)
    gf.RegisterEvents()
    gf.UpdateSelectiveEvents()
    check("secret role subscribes power events fail-open and records secretRoleUnits",
        state.unitEventFrames.raid9.unitEvents.UNIT_POWER_UPDATE ~= nil and state.secretRoleUnits.raid9 == true)

    -- Role becomes readable DAMAGER and a power tick arrives BEFORE ReconcileSecretRoleUnits runs
    h.units.raid9.role = "DAMAGER"
    gf.UpdatePower(f9)
    check("DPS power tick hides bar while keeping secretRoleUnits pending for subscription reconcile",
        f9._cachedPowerShown == false and state.secretRoleUnits.raid9 == true)
    state.ReconcileSecretRoleUnits()
    check("ReconcileSecretRoleUnits unsubscribes power events for DPS unit and clears pending marker",
        state.unitEventFrames.raid9.unitEvents.UNIT_POWER_UPDATE == nil and state.secretRoleUnits.raid9 == nil)

    -- Combat power enablement on frame initially created WITHOUT frame.powerBar (showPowerBar = false at Chrome.Apply)
    h.db.raid.power.showPowerBar = false
    h.db.raid.power.powerBarOnlyHealers = false
    gf.InvalidateCache()
    local fNoPwr = h.makeGroupUnitFrame("raid10", true)
    fNoPwr.powerBar = nil
    fNoPwr._powerBg = nil
    fNoPwr._powerSeparator = nil
    h.setUnit("raid10", { role = "HEALER", class = "PRIEST", power = 77, maxPower = 100 })
    gf.QUI_GF.initialized = true
    h.setCombat(true)
    h.db.raid.power.showPowerBar = true
    gf.QUI_GF:RefreshSettings()
    h.setCombat(false)
    check("combat RefreshSettings creates and shows powerBar on initially-disabled frame",
        fNoPwr.powerBar ~= nil and fNoPwr._cachedPowerShown == true and fNoPwr.powerBar._value == 77,
        ("hasBar=%s shown=%s val=%s"):format(
            tostring(fNoPwr.powerBar ~= nil), tostring(fNoPwr._cachedPowerShown),
            tostring(fNoPwr.powerBar and fNoPwr.powerBar._value)))

    -- Missing _quiDispelFeeder skips SetLifeGate across 50 unchanged health ticks, then catches up on attach
    local fNoFeed = h.makeGroupUnitFrame("raid11", true)
    fNoFeed._quiDispelFeeder = nil
    h.setUnit("raid11", { role = "DAMAGER", class = "ROGUE", healthPct = 80 })
    h.resetCounts()
    for _ = 1, 50 do
        gf.UpdateHealth(fNoFeed)
    end
    check("50 health ticks without _quiDispelFeeder make 0 SetLifeGate calls",
        h.counts.SetLifeGate == 0, "got " .. h.counts.SetLifeGate)
    fNoFeed._quiDispelFeeder = {}
    gf.UpdateHealth(fNoFeed)
    check("attaching _quiDispelFeeder triggers exactly 1 SetLifeGate call",
        h.counts.SetLifeGate == 1, "got " .. h.counts.SetLifeGate)
    gf.UpdateHealth(fNoFeed)
    check("subsequent unchanged tick with attached feeder makes 0 extra SetLifeGate calls",
        h.counts.SetLifeGate == 1, "got " .. h.counts.SetLifeGate)
end

-- ============================================================================
-- 6c. R4 Regressions: Existing PowerBar Height on Re-Enable & Secret-Role Stale Cache
-- ============================================================================
print("Section 6c: R4 regressions (powerBar height preserved, nil power settings, secret-role stale cache)")
do
    local h = buildGroupFramesHarness()
    local gf = h.gf
    local state = gf._state

    h.setMode(true, 20)
    h.db.raid.layout.groupBy = "NONE"
    h.db.raid.power.showPowerBar = true
    h.db.raid.power.powerBarHeight = 6
    h.db.raid.power.powerBarOnlyHealers = false
    gf.InvalidateCache()

    local f12 = h.makeGroupUnitFrame("raid12", true)
    f12:Show()
    f12:SetAttribute("unit", "raid12")
    h.setUnit("raid12", { role = "HEALER", class = "PRIEST", power = 80, maxPower = 100 })
    gf.QUI_GF.initialized = true
    gf.QUI_GF.headers.raid = gf.QUI_GF.headers.raid or h.env.CreateFrame("Frame")
    gf.QUI_GF.headers.raid:Show()
    gf.QUI_GF.headers.raid:SetAttribute("child1", f12)

    -- Disable power OOC and run RefreshSettings (calls ApplyChildFrameLayout), then re-enable in combat!
    h.setCombat(false)
    h.db.raid.power.showPowerBar = false
    gf.QUI_GF:RefreshSettings()
    check("OOC disable via ApplyChildFrameLayout preserves configured powerBar height (never sets 0)",
        f12.powerBar:GetHeight() == 6 and f12._cachedPowerShown == false,
        ("h=%s shown=%s"):format(tostring(f12.powerBar:GetHeight()), tostring(f12._cachedPowerShown)))

    h.setCombat(true)
    h.db.raid.power.showPowerBar = true
    h.db.raid.power.powerBarHeight = 8
    gf.QUI_GF:RefreshSettings()
    h.setCombat(false)
    check("combat re-enable of existing powerBar shows bar and applies new configured height (6 -> 8)",
        f12._cachedPowerShown == true and f12.powerBar:IsShown() and f12.powerBar:GetHeight() == 8,
        ("shown=%s vis=%s h=%s"):format(tostring(f12._cachedPowerShown),
            tostring(f12.powerBar:IsShown()), tostring(f12.powerBar:GetHeight())))

    -- Missing vdb.power (nil) after ApplyChildFrameLayout preserves default height 4 (NEVER writes 0) and subscribes power events
    local savedPower = h.db.raid.power
    local powerHeightsWritten = {}
    local origSetHeight = f12.powerBar.SetHeight
    f12.powerBar.SetHeight = function(self, val)
        powerHeightsWritten[#powerHeightsWritten + 1] = val
        return origSetHeight(self, val)
    end
    h.db.raid.power = nil
    gf.InvalidateCache()
    gf.RegisterEvents()
    gf.UpdateSelectiveEvents()
    gf.QUI_GF:RefreshSettings()
    f12.powerBar.SetHeight = origSetHeight
    local wroteZeroHeight = false
    for _, hv in ipairs(powerHeightsWritten) do
        if hv == 0 then wroteZeroHeight = true break end
    end
    check("nil vdb.power keeps default powerBar height 4, NEVER writes SetHeight(0), and disables UNIT_POWER_UPDATE",
        f12.powerBar:GetHeight() == 4
        and not wroteZeroHeight
        and state.unitEventFrames.raid12.unitEvents.UNIT_POWER_UPDATE == nil,
        ("h=%s zero=%s sub=%s"):format(tostring(f12.powerBar:GetHeight()),
            tostring(wroteZeroHeight),
            tostring(state.unitEventFrames.raid12.unitEvents.UNIT_POWER_UPDATE)))
    h.db.raid.power = savedPower
    gf.InvalidateCache()

    -- Secret-role recovery with stale per-frame _cachedRole:
    -- Step A: HEALER cached on frame -> role becomes secret -> resolves to DAMAGER -> Reconcile MUST unsubscribe!
    h.db.raid.power.showPowerBar = true
    h.db.raid.power.powerBarOnlyHealers = true
    h.setUnit("raid13", { role = "HEALER", class = "PRIEST", power = 60, maxPower = 100 })
    local f13 = h.makeGroupUnitFrame("raid13", true)
    gf.RegisterEvents()
    gf.UpdateSelectiveEvents()
    gf.UpdatePower(f13)
    check("initial HEALER caches role on frame and subscribes UNIT_POWER_UPDATE",
        f13._cachedRole == "HEALER" and state.unitEventFrames.raid13.unitEvents.UNIT_POWER_UPDATE ~= nil)

    h.units.raid13.role = SecretSentinel.MakeSecretSentinel()
    state.unitRoleCache.raid13 = nil
    local _, secFlag = state.GetCachedUnitRole("raid13")
    check("secret role probe marks raid13 pending in secretRoleUnits",
        secFlag == true and state.secretRoleUnits.raid13 == true)

    -- Role resolves to DAMAGER while f13 STILL holds stale f13._cachedRole = "HEALER" with current roleCacheGen!
    h.units.raid13.role = "DAMAGER"
    state.ReconcileSecretRoleUnits()
    check("ReconcileSecretRoleUnits refreshes stale frame _cachedRole BEFORE SyncPowerEventsForUnit (HEALER->DAMAGER unsubscribes)",
        f13._cachedRole == "DAMAGER"
        and state.unitEventFrames.raid13.unitEvents.UNIT_POWER_UPDATE == nil
        and f13._cachedPowerShown == false,
        ("role=%s sub=%s shown=%s"):format(tostring(f13._cachedRole),
            tostring(state.unitEventFrames.raid13.unitEvents.UNIT_POWER_UPDATE),
            tostring(f13._cachedPowerShown)))

    -- Step B: Reverse direction — DAMAGER cached on frame -> secret -> resolves to HEALER -> Reconcile MUST subscribe!
    h.units.raid13.role = SecretSentinel.MakeSecretSentinel()
    state.unitRoleCache.raid13 = nil
    state.GetCachedUnitRole("raid13")
    h.units.raid13.role = "HEALER"
    state.ReconcileSecretRoleUnits()
    check("ReconcileSecretRoleUnits refreshes stale frame _cachedRole BEFORE SyncPowerEventsForUnit (DAMAGER->HEALER subscribes)",
        f13._cachedRole == "HEALER"
        and state.unitEventFrames.raid13.unitEvents.UNIT_POWER_UPDATE ~= nil
        and f13._cachedPowerShown == true,
        ("role=%s sub=%s shown=%s"):format(tostring(f13._cachedRole),
            tostring(state.unitEventFrames.raid13.unitEvents.UNIT_POWER_UPDATE),
            tostring(f13._cachedPowerShown)))
end

-- ============================================================================
-- 6d. R5 Regressions: Duplicate-Frame Secret Role, UNIT_CONNECTION Life Sync,
--     Zero Redundant Power Event Churn, Form-Shift Cache Clear & Text Fallback
-- ============================================================================
print("Section 6d: R5 regressions (duplicate-frame secret role, UNIT_CONNECTION life sync, 0 power churn)")
do
    local h = buildGroupFramesHarness()
    local gf = h.gf
    local state = gf._state

    h.setMode(true, 20)
    h.db.raid.layout.groupBy = "NONE"
    h.db.raid.power.showPowerBar = true
    h.db.raid.power.powerBarOnlyHealers = true
    gf.InvalidateCache()

    -- 1. Duplicate frame (raid + spotlight sharing raid14) with secret role:
    --    removing spotlight frame must NOT clear secretRoleUnits.raid14 while raid frame remains!
    h.setUnit("raid14", { role = SecretSentinel.MakeSecretSentinel(), class = "PRIEST", power = 55, maxPower = 100 })
    local fRaid14 = h.makeGroupUnitFrame("raid14", true)
    local fSpot14 = h.makeGroupUnitFrame("raid14", true)
    gf.RegisterEvents()
    gf.UpdateSelectiveEvents()
    gf.UpdatePower(fRaid14)
    check("secret role on shared raid14 marks secretRoleUnits.raid14 pending",
        state.secretRoleUnits.raid14 == true)
    -- Remove spotlight frame from map and clear unit caches (simulating OnAttributeChanged unit->nil)
    gf.QUI_GF.RemoveFrameFromMap("raid14", fSpot14)
    state.ClearUnitCaches("raid14")
    check("removing duplicate spotlight frame preserves pending secretRoleUnits.raid14 while raid frame remains",
        state.secretRoleUnits.raid14 == true and gf.QUI_GF.unitFrameMap.raid14 ~= nil)
    h.units.raid14.role = "DAMAGER"
    state.ReconcileSecretRoleUnits()
    check("ReconcileSecretRoleUnits still reconciles raid14 after duplicate frame removal",
        state.secretRoleUnits.raid14 == nil
        and fRaid14._cachedRole == "DAMAGER"
        and state.unitEventFrames.raid14.unitEvents.UNIT_POWER_UPDATE == nil)

    -- 2. UNIT_CONNECTION disconnect -> reconnect dead -> resurrect via UNIT_HEALTH + UNIT_FLAGS updates power to 73!
    h.db.raid.power.powerBarOnlyHealers = false
    gf.InvalidateCache()
    h.setUnit("raid15", {
        role = "HEALER", class = "PRIEST", connected = true, dead = false, ghost = false,
        health = 100, maxHealth = 100, power = 73, maxPower = 100,
    })
    local f15 = h.makeGroupUnitFrame("raid15", true)
    gf.RegisterEvents()
    gf.UpdateSelectiveEvents()
    gf.UpdateHealth(f15)
    gf.UpdatePower(f15)
    local uef15 = state.unitEventFrames.raid15
    local onEv15 = uef15.scripts.OnEvent
    -- Prime power-life cache via UNIT_FLAGS before disconnect (pins UNIT_CONNECTION life sync!)
    onEv15(uef15, "UNIT_FLAGS", "raid15")
    -- Disconnect
    h.units.raid15.connected = false
    onEv15(uef15, "UNIT_CONNECTION", "raid15", false)
    -- Reconnect dead (power = 0 while dead)
    h.units.raid15.connected = true
    h.units.raid15.dead = true
    h.units.raid15.power = 0
    onEv15(uef15, "UNIT_CONNECTION", "raid15", true)
    check("reconnecting dead sets power bar value to 0 and syncs _cachedPowerLifeDead=true",
        f15.powerBar._value == 0 and f15._cachedPowerLifeDead == true,
        ("val=%s dead=%s"):format(tostring(f15.powerBar._value), tostring(f15._cachedPowerLifeDead)))
    -- Resurrect via UNIT_HEALTH + UNIT_FLAGS (power is 73)
    h.units.raid15.dead = false
    h.units.raid15.power = 73
    h.advanceTime(1)
    onEv15(uef15, "UNIT_HEALTH", "raid15")
    onEv15(uef15, "UNIT_FLAGS", "raid15")
    check("resurrecting after dead reconnect updates power bar value to 73 (not stuck at 0)",
        f15.powerBar._value == 73 and f15._cachedPowerLifeDead == false,
        ("val=%s dead=%s"):format(tostring(f15.powerBar._value), tostring(f15._cachedPowerLifeDead)))

    -- 3. Unchanged 20-player SyncPowerEventRegistrations makes 0 redundant RegisterUnitEvent/UnregisterEvent calls!
    local regChurn, unregChurn = 0, 0
    for i = 1, 20 do
        local u = "raid" .. i
        if not gf.QUI_GF.unitFrameMap[u] then
            h.setUnit(u, { role = (i <= 4 and "HEALER" or "DAMAGER"), class = "PRIEST", power = 50, maxPower = 100 })
            h.makeGroupUnitFrame(u, true)
        end
    end
    h.db.raid.power.powerBarOnlyHealers = true
    gf.InvalidateCache()
    gf.RegisterEvents()
    gf.UpdateSelectiveEvents()
    state.SyncPowerEventRegistrations()
    for i = 1, 20 do
        local ef = state.unitEventFrames["raid" .. i]
        if ef then
            local origReg = ef.RegisterUnitEvent
            local origUnreg = ef.UnregisterEvent
            ef.RegisterUnitEvent = function(self, ev, unit)
                regChurn = regChurn + 1
                return origReg(self, ev, unit)
            end
            ef.UnregisterEvent = function(self, ev)
                unregChurn = unregChurn + 1
                return origUnreg(self, ev)
            end
        end
    end
    state.SyncPowerEventRegistrations()
    check("unchanged 20-player SyncPowerEventRegistrations makes 0 redundant RegisterUnitEvent/UnregisterEvent calls",
        regChurn == 0 and unregChurn == 0,
        ("reg=%d unreg=%d"):format(regChurn, unregChurn))

    -- 4. Opus mutant E31: Druid healer with primed powerType cache demoted -> form-shift while unsubscribed -> promoted!
    h.setUnit("raid16", { role = "HEALER", class = "DRUID", powerType = 0, powerToken = "MANA", power = 80, maxPower = 100 })
    state.InvalidateRoleCache()
    local f16 = gf.QUI_GF.unitFrameMap.raid16[1]
    state.SyncPowerEventsForUnit("raid16")
    gf.UpdatePower(f16)
    check("druid healer primes MANA powerType=0 cache while subscribed",
        state.unitPowerTypeCache.raid16 == 0 and f16.powerBar._b == 1,
        ("cache=%s rgb=%s,%s,%s"):format(tostring(state.unitPowerTypeCache.raid16),
            tostring(f16.powerBar._r), tostring(f16.powerBar._g), tostring(f16.powerBar._b)))
    -- Demote to DAMAGER (unsubscribes UNIT_DISPLAYPOWER -> clears powerType cache)
    h.units.raid16.role = "DAMAGER"
    state.InvalidateRoleCache()
    state.SyncPowerEventsForUnit("raid16")
    -- Shift to Energy (3) while unsubscribed, then promote back to HEALER
    h.units.raid16.powerType = 3
    h.units.raid16.powerToken = "ENERGY"
    h.units.raid16.role = "HEALER"
    state.InvalidateRoleCache()
    state.SyncPowerEventsForUnit("raid16")
    gf.UpdatePower(f16)
    check("re-promoted druid picks up ENERGY yellow after shifting while unsubscribed",
        state.unitPowerTypeCache.raid16 == 3 and f16.powerBar._r == 1 and f16.powerBar._g == 1 and f16.powerBar._b == 0,
        ("cache=%s rgb=%s,%s,%s"):format(tostring(state.unitPowerTypeCache.raid16),
            tostring(f16.powerBar._r), tostring(f16.powerBar._g), tostring(f16.powerBar._b)))

    -- 5. Astra R5 P2: Death -> UNIT_HEALTH -> UNIT_POWER_UPDATE -> Resurrect -> UNIT_HEALTH -> UNIT_FLAGS updates power to 73!
    h.db.raid.power.powerBarOnlyHealers = false
    gf.InvalidateCache()
    h.setUnit("raid17", {
        role = "HEALER", class = "PRIEST", connected = true, dead = false, ghost = false,
        health = 100, maxHealth = 100, power = 80, maxPower = 100,
    })
    local f17 = gf.QUI_GF.unitFrameMap.raid17[1]
    local uef17 = state.unitEventFrames.raid17
    local onEv17 = uef17.scripts.OnEvent
    gf.UpdateHealth(f17)
    gf.UpdatePower(f17)
    onEv17(uef17, "UNIT_FLAGS", "raid17")
    -- Die -> UNIT_HEALTH -> UNIT_POWER_UPDATE (sets power to 0 while dead)
    h.units.raid17.dead = true
    h.units.raid17.power = 0
    onEv17(uef17, "UNIT_HEALTH", "raid17")
    onEv17(uef17, "UNIT_POWER_UPDATE", "raid17")
    check("death via UNIT_HEALTH + UNIT_POWER_UPDATE zeroes powerBar",
        f17.powerBar._value == 0, "val=" .. tostring(f17.powerBar._value))
    -- Resurrect -> UNIT_HEALTH -> UNIT_FLAGS (WITHOUT UNIT_POWER_UPDATE!)
    h.units.raid17.dead = false
    h.units.raid17.power = 73
    h.advanceTime(1)
    onEv17(uef17, "UNIT_HEALTH", "raid17")
    onEv17(uef17, "UNIT_FLAGS", "raid17")
    check("resurrection via UNIT_HEALTH + UNIT_FLAGS refreshes powerBar to 73 (not stuck at 0)",
        f17.powerBar._value == 73, "val=" .. tostring(f17.powerBar._value))

    -- 6. Astra R5 P3: Druid reconnecting with ENERGY after previously showing MANA updates color immediately on UNIT_CONNECTION!
    h.setUnit("raid18", {
        role = "HEALER", class = "DRUID", connected = true, dead = false, ghost = false,
        powerType = 0, powerToken = "MANA", power = 90, maxPower = 100,
    })
    state.unitPowerTypeCache.raid18 = nil
    local f18 = gf.QUI_GF.unitFrameMap.raid18[1]
    local uef18 = state.unitEventFrames.raid18
    local onEv18 = uef18.scripts.OnEvent
    gf.UpdatePower(f18)
    check("druid raid18 initially shows blue MANA (powerType=0)",
        state.unitPowerTypeCache.raid18 == 0 and f18.powerBar._b == 1)
    h.units.raid18.connected = false
    onEv18(uef18, "UNIT_CONNECTION", "raid18", false)
    h.units.raid18.connected = true
    h.units.raid18.powerType = 3
    h.units.raid18.powerToken = "ENERGY"
    onEv18(uef18, "UNIT_CONNECTION", "raid18", true)
    check("druid reconnecting in ENERGY clears unitPowerTypeCache and immediately paints yellow",
        state.unitPowerTypeCache.raid18 == 3 and f18.powerBar._r == 1 and f18.powerBar._g == 1 and f18.powerBar._b == 0,
        ("cache=%s rgb=%s,%s,%s"):format(tostring(state.unitPowerTypeCache.raid18),
            tostring(f18.powerBar._r), tostring(f18.powerBar._g), tostring(f18.powerBar._b)))

    -- 7. Astra R5 P3: Unchanged 20-player AddFrameToMap / roster rebuild emits 0 power register/unregister churn!
    h.db.raid.power.powerBarOnlyHealers = true
    gf.InvalidateCache()
    gf.UpdateSelectiveEvents()
    state.SyncPowerEventRegistrations()
    local rosterRegChurn, rosterUnregChurn = 0, 0
    for i = 1, 20 do
        local u = "raid" .. i
        local ef = state.unitEventFrames[u]
        if ef then
            local origR = ef.RegisterUnitEvent
            local origU = ef.UnregisterEvent
            ef.RegisterUnitEvent = function(self, ev, unit)
                if ev == "UNIT_POWER_UPDATE" or ev == "UNIT_MAXPOWER" or ev == "UNIT_DISPLAYPOWER" or ev == "UNIT_POWER_FREQUENT" then
                    rosterRegChurn = rosterRegChurn + 1
                end
                return origR(self, ev, unit)
            end
            ef.UnregisterEvent = function(self, ev)
                if ev == "UNIT_POWER_UPDATE" or ev == "UNIT_MAXPOWER" or ev == "UNIT_DISPLAYPOWER" or ev == "UNIT_POWER_FREQUENT" then
                    rosterUnregChurn = rosterUnregChurn + 1
                end
                return origU(self, ev)
            end
        end
    end
    -- Simulate GRU_DeferredWork wiping unitFrameMap and re-adding the same 20 frames!
    local savedFrames20 = {}
    for i = 1, 20 do
        local u = "raid" .. i
        savedFrames20[u] = gf.QUI_GF.unitFrameMap[u][1]
        gf.QUI_GF.unitFrameMap[u] = nil
    end
    for i = 1, 20 do
        local u = "raid" .. i
        gf.QUI_GF.AddFrameToMap(u, savedFrames20[u])
    end
    state.SyncPowerEventRegistrations()
    check("unchanged 20-player roster map rebuild emits 0 power RegisterUnitEvent/UnregisterEvent calls",
        rosterRegChurn == 0 and rosterUnregChurn == 0,
        ("reg=%d unreg=%d"):format(rosterRegChurn, rosterUnregChurn))

    -- 7b. Astra R6 P3 #1: Shrinking 30-player raid to 20 then running unchanged RefreshUnitEventRegistrations
    --     emits ZERO unregister calls for already-unregistered departed units (raid21..raid30)!
    for i = 21, 30 do
        local u = "raid" .. i
        h.setUnit(u, { role = "DAMAGER", class = "WARRIOR", power = 50, maxPower = 100 })
        h.makeGroupUnitFrame(u, true)
    end
    state.RefreshUnitEventRegistrations()
    -- Shrink back to 20 players: first refresh unregisters raid21..raid30 once
    for i = 21, 30 do
        gf.QUI_GF.unitFrameMap["raid" .. i] = nil
    end
    state.RefreshUnitEventRegistrations()
    local depTotalUnreg, depPowerUnreg = 0, 0
    for i = 21, 30 do
        local uef = state.unitEventFrames["raid" .. i]
        local origUnregD = uef.UnregisterEvent
        uef.UnregisterEvent = function(self, ev)
            depTotalUnreg = depTotalUnreg + 1
            if ev == "UNIT_POWER_UPDATE" or ev == "UNIT_MAXPOWER" or ev == "UNIT_DISPLAYPOWER" then
                depPowerUnreg = depPowerUnreg + 1
            end
            return origUnregD(self, ev)
        end
    end
    state.RefreshUnitEventRegistrations()
    check("departed raid21..raid30 emit 0 total and 0 power unregister calls on subsequent unchanged rebuild",
        depTotalUnreg == 0 and depPowerUnreg == 0,
        ("totalUnreg=%d powerUnreg=%d"):format(depTotalUnreg, depPowerUnreg))

    -- 8. Astra R6 P3 #2 + Opus R6: Pin appliedPower[event]=true directly via SetUnitEventActive
    --    (without UpdateSelectiveEvents repairing bookkeeping via SyncPowerEventRegistrations!)
    h.setUnit("raid19", { role = "DAMAGER", class = "PRIEST", power = 50, maxPower = 100 })
    state.InvalidateRoleCache()
    state.SyncPowerEventsForUnit("raid19")
    check("raid19 DPS initially has UNIT_POWER_UPDATE unsubscribed",
        state.unitEventFrames.raid19.unitEvents.UNIT_POWER_UPDATE == nil)
    -- Toggle UNIT_POWER_UPDATE off, promote raid19 to HEALER, re-enable directly via SetUnitEventActive!
    state.SetUnitEventActive("UNIT_POWER_UPDATE", false)
    h.units.raid19.role = "HEALER"
    state.InvalidateRoleCache()
    state.SetUnitEventActive("UNIT_POWER_UPDATE", true)
    check("promoted raid19 re-subscribes UNIT_POWER_UPDATE via SetUnitEventActive",
        state.unitEventFrames.raid19.unitEvents.UNIT_POWER_UPDATE ~= nil)
    -- Demote raid19 back to DAMAGER -> SyncPowerEventsForUnit MUST cleanly unregister UNIT_POWER_UPDATE!
    h.units.raid19.role = "DAMAGER"
    state.InvalidateRoleCache()
    state.SyncPowerEventsForUnit("raid19")
    check("demoting raid19 after SetUnitEventActive re-enable cleanly unregisters UNIT_POWER_UPDATE",
        state.unitEventFrames.raid19.unitEvents.UNIT_POWER_UPDATE == nil)

    -- 9. Opus R6 test gaps: (a) unchanged-life UNIT_HEALTH + UNIT_FLAGS skips UpdatePower;
    --    (b) Druid UNIT_CONNECTION with unchanged life still refreshes power color to Energy yellow;
    --    (c) Astra R6 P3 #3: missing powerSettings (nil) disables power events & power bar creation!
    local fLife = gf.QUI_GF.unitFrameMap["raid1"][1]
    h.setUnit("raid1", { role = "HEALER", class = "DRUID", powerType = 0, power = 80, maxPower = 100, dead = false, connected = true })
    state.InvalidateRoleCache()
    state.SyncPowerEventsForUnit("raid1")
    gf.OnEvent(state.unitEventFrames.raid1, "UNIT_HEALTH", "raid1")
    gf.OnEvent(state.unitEventFrames.raid1, "UNIT_POWER_UPDATE", "raid1")
    gf.OnEvent(state.unitEventFrames.raid1, "UNIT_FLAGS", "raid1") -- prime _cachedPowerLifeConnected
    local pvBefore = fLife.powerBar.calls.SetValue
    -- Unchanged life state health tick (past throttle window!) followed by 2 UNIT_FLAGS must NOT trigger UpdatePower!
    h.advanceTime(0.2)
    h.units.raid1.health = 75
    h.units.raid1.healthPct = 75
    gf.OnEvent(state.unitEventFrames.raid1, "UNIT_HEALTH", "raid1")
    gf.OnEvent(state.unitEventFrames.raid1, "UNIT_FLAGS", "raid1")
    gf.OnEvent(state.unitEventFrames.raid1, "UNIT_FLAGS", "raid1")
    check("UNIT_HEALTH with unchanged life updates health to 75 and followed by UNIT_FLAGS does not call powerBar:SetValue",
        fLife.healthBar._value == 75 and fLife.powerBar.calls.SetValue == pvBefore,
        ("hp=%s before=%d after=%d"):format(tostring(fLife.healthBar._value), pvBefore, fLife.powerBar.calls.SetValue))
    -- Druid shifts to Cat (Energy, powerType=3) then receives UNIT_CONNECTION with unchanged life -> yellow bar!
    h.units.raid1.powerType = 3
    gf.OnEvent(state.unitEventFrames.raid1, "UNIT_CONNECTION", "raid1")
    check("Druid UNIT_CONNECTION with unchanged life refreshes power color to Energy yellow",
        fLife.powerBar._r == 1 and fLife.powerBar._g == 1 and fLife.powerBar._b == 0,
        ("rgb=%s,%s,%s"):format(tostring(fLife.powerBar._r), tostring(fLife.powerBar._g), tostring(fLife.powerBar._b)))
    -- Missing powerSettings (nil): UpdateSelectiveEvents disables power events AND UnitWantsPowerEvents returns false!
    local savedRaidPower = h.db.raid.power
    h.db.raid.power = nil
    gf.InvalidateCache()
    state.SetUnitEventActive("UNIT_POWER_UPDATE", true)
    state.SyncPowerEventsForUnit("raid1")
    check("missing raid powerSettings (nil) causes UnitWantsPowerEvents/SyncPowerEventsForUnit to unsubscribe raid1",
        state.unitEventFrames.raid1.unitEvents.UNIT_POWER_UPDATE == nil)
    gf.UpdateSelectiveEvents()
    check("missing raid powerSettings (nil) disables UNIT_POWER_UPDATE & UNIT_MAXPOWER",
        state.unitEventActive.UNIT_POWER_UPDATE == nil and state.unitEventActive.UNIT_MAXPOWER == nil)
    h.db.raid.power = savedRaidPower
    gf.InvalidateCache()
    gf.UpdateSelectiveEvents()
end

-- ============================================================================
-- 7. 20-Man Raid Combat Burst Quantitative Regression Check
-- ============================================================================
print("Section 7: 20-man raid combat burst (500 ticks across 20 units)")
do
    local h = buildGroupFramesHarness()
    local gf = h.gf
    local state = gf._state

    h.setMode(true, 20)
    h.db.raid.layout.groupBy = "NONE"
    h.db.raid.power.showPowerBar = true
    h.db.raid.power.powerBarOnlyHealers = true

    local frames = {}
    for i = 1, 20 do
        local u = "raid" .. i
        local role = (i <= 2) and "TANK" or (i <= 6 and "HEALER" or "DAMAGER")
        h.setUnit(u, { role = role, class = (i <= 6 and "PRIEST" or "WARRIOR"), absorb = 5000 })
        frames[i] = h.makeGroupUnitFrame(u, true)
    end
    gf.RegisterEvents()
    gf.UpdateSelectiveEvents()
    h.resetCounts()

    -- Simulate 25 combat bursts across all 20 frames (500 health ticks, 500 absorb ticks,
    -- and power ticks only delivered to registered units!)
    local deliveredPowerEvents = 0
    for burst = 1, 25 do
        h.advanceTime(0.2)
        for i = 1, 20 do
            local u = "raid" .. i
            h.units[u].healthPct = 60 + (burst % 40)
            h.units[u].power = (burst * 4) % 100
            h.units[u].absorb = 4000 + burst * 50
            local uef = state.unitEventFrames[u]
            gf.OnEvent(uef, "UNIT_HEALTH", u)
            gf.OnEvent(uef, "UNIT_ABSORB_AMOUNT_CHANGED", u)
            if uef.unitEvents.UNIT_POWER_UPDATE then
                deliveredPowerEvents = deliveredPowerEvents + 1
                gf.OnEvent(uef, "UNIT_POWER_UPDATE", u)
            end
        end
    end

    local totalTextColorCalls = 0
    local totalAbsorbMinMax = 0
    local totalHealthSetValues = 0
    local allFinalHealthExact = true
    for i = 1, 20 do
        totalTextColorCalls = totalTextColorCalls + frames[i].healthText.calls.SetTextColor
        totalAbsorbMinMax = totalAbsorbMinMax + frames[i].absorbBar.calls.SetMinMaxValues
        totalHealthSetValues = totalHealthSetValues + frames[i].healthBar.calls.SetValue
        if frames[i].healthBar._value ~= (60 + (25 % 40)) then
            allFinalHealthExact = false
        end
    end

    check("20-man healer-only raid delivers 100 power events instead of 500 (80% reduction)",
        deliveredPowerEvents == 100, "got " .. deliveredPowerEvents)
    check("all 500 health ticks actually updated healthBar values and final health matches",
        totalHealthSetValues == 500 and allFinalHealthExact,
        ("setValues=%d finalOk=%s"):format(totalHealthSetValues, tostring(allFinalHealthExact)))
    check("500 health + 500 absorb ticks make <=20 UnitClass calls (1 per unit, down from 1000)",
        h.counts.UnitClass == 20, "got " .. h.counts.UnitClass)
    check("500 health ticks make <=20 SetBackdropFillColor, SetLifeGate, SetTextColor calls (down from 500 each)",
        h.counts.SetBackdropFillColor == 20
        and h.counts.SetLifeGate == 20
        and totalTextColorCalls == 20)
    check("100 healer power ticks make <=4 ResizeHealthForPower and <=4 UnitPowerType calls",
        h.counts.ResizeHealthForPower == 4 and h.counts.UnitPowerType == 4,
        ("resize=%d pwrType=%d"):format(h.counts.ResizeHealthForPower, h.counts.UnitPowerType))
    check("500 absorb ticks make <=20 SetMinMaxValues calls (1 per unit, down from 500)",
        totalAbsorbMinMax == 20, "got " .. totalAbsorbMinMax)
end

SecretSentinel.RestoreSecretStub(restoreSecretStub)

print(("\nperf_12_groupframes_hotpaths_test: %d/%d checks passed"):format(checks - fails, checks))
if fails > 0 then
    os.exit(1)
end
