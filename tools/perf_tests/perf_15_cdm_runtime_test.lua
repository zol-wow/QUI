-- luacheck: globals newproxy setfenv
--
-- tools/perf_tests/perf_15_cdm_runtime_test.lua
-- Behavioral, secret-safety, and performance regression tests for Perf Optimization #15:
--   1. cdm_reanchor_runtime.lua: unit-scoped centered aura row listeners (2-unit limit +
--      overflow frames) and full event unregistration on deactivation.
--   2. cdm_bar_renderer.lua: dedicated pairedBars list, parking pairedMirrorFrame when
--      zero paired bars are active, reliable wake on activation, diff-gated visual writes,
--      30 Hz interpolation interval, and Midnight 12.x secret-sentinel safety.
--   3. cdm_buff_layout.lua: gated ApplyBuffIconAnchor, throttled BuffIconViewer_OnUpdate,
--      and secret-safe fingerprint-gated barAuraCoalesce -> LayoutBuffBars.
--   4. hud_visibility.lua: parking 10 Hz AuraDisplays & ActionBars mouseover detectors
--      whenever elements are forced visible / not hidden, waking immediately on hide.
--
-- Run: luajit tools/perf_tests/perf_15_cdm_runtime_test.lua

local passed = 0
local function pass(name)
    passed = passed + 1
    print("  ok  " .. name)
end

local function makeEnv(overrides)
    local env = setmetatable({}, { __index = _G })
    env._G = env
    if overrides then
        for k, v in pairs(overrides) do
            env[k] = v
        end
    end
    return env
end

local function loadInEnv(path, env, ...)
    local chunk = assert(loadfile(path))
    setfenv(chunk, env)
    return chunk(...)
end

-- Create an instrumented secret sentinel whose metamethods throw if any Lua
-- code compares, orders, concatenates, converts, or indexes it.
local secretRegistry = setmetatable({}, { __mode = "k" })
local secretTypes = setmetatable({}, { __mode = "k" })
-- typeName: what type() reports for the secret in environments that use secretAwareType, as the
-- client reports the type of the value behind it.
local function makeSecret(label, typeName)
    local function trap(op)
        return function()
            error("ILLEGAL operation '" .. op .. "' on secret sentinel (" .. tostring(label) .. ")")
        end
    end
    local sentinel = setmetatable({}, {
        __eq = trap("=="),
        __lt = trap("<"),
        __le = trap("<="),
        __add = trap("+"),
        __sub = trap("-"),
        __concat = trap(".."),
        __index = trap("index"),
        __tostring = trap("tostring"),
    })
    secretRegistry[sentinel] = true
    secretTypes[sentinel] = typeName
    return sentinel
end

local function secretAwareType(value)
    return value ~= nil and secretTypes[value] or type(value)
end

local function isSecretSentinel(value)
    return value ~= nil and secretRegistry[value] == true
end

local function makeSafeCallNS(extra)
    local ns = {
        SafeCall = function(_policy, fn, ...) return pcall(fn, ...) end,
        SafeCallMethod = function(_policy, obj, name, ...)
            return pcall(function(...) return obj[name](obj, ...) end, ...)
        end,
        SafeCallMethodIfPresent = function(_policy, obj, name, ...)
            if obj == nil then return nil end
            local okP, m = pcall(function() return obj[name] end)
            if not okP then return false end
            if m == nil then return nil end
            return pcall(m, obj, ...)
        end,
    }
    if extra then
        for k, v in pairs(extra) do ns[k] = v end
    end
    return ns
end

local function noop() end

---------------------------------------------------------------------------
-- 1. cdm_reanchor_runtime.lua: unit-scoped centered aura row listeners
---------------------------------------------------------------------------
print("=== 1. cdm_reanchor_runtime: centered aura row unit-scoped listeners ===")
do
    local createdFrames = {}
    local function makeRowFrame(parent)
        local f = {
            parent = parent,
            shown = true,
            scripts = {},
            events = {},
            unitEvents = {},
            registerEventCalls = 0,
            registerUnitEventCalls = 0,
            unregisterAllCalls = 0,
            points = {},
            resizeCount = 0,
        }
        function f:Show()
            local was = self.shown
            self.shown = true
            if not was and self.scripts.OnShow then
                self.scripts.OnShow(self)
            end
        end
        function f:Hide() self.shown = false end
        function f:IsShown() return self.shown end
        function f:SetScript(name, fn) self.scripts[name] = fn end
        function f:GetScript(name) return self.scripts[name] end
        function f:RegisterEvent(ev)
            self.registerEventCalls = self.registerEventCalls + 1
            self.events[ev] = true
        end
        function f:RegisterUnitEvent(ev, u1, u2, u3)
            assert(u3 == nil, "WoW RegisterUnitEvent only accepts at most 2 units per frame")
            self.registerUnitEventCalls = self.registerUnitEventCalls + 1
            self.unitEvents[ev] = { u1, u2 }
        end
        function f:UnregisterEvent(ev)
            self.events[ev] = nil
            self.unitEvents[ev] = nil
        end
        function f:UnregisterAllEvents()
            self.unregisterAllCalls = self.unregisterAllCalls + 1
            self.events = {}
            self.unitEvents = {}
        end
        function f:SetSize(w, h) self.w, self.h = w, h end
        function f:ResizeToBoundsRect() self.resizeCount = self.resizeCount + 1 end
        function f:ClearAllPoints() self.points = {} end
        function f:SetPoint(...) self.points[#self.points + 1] = { ... } end
        createdFrames[#createdFrames + 1] = f
        return f
    end

    local env = makeEnv({
        CreateFrame = function(_, _, parent) return makeRowFrame(parent) end,
        issecretvalue = isSecretSentinel,
        GetTime = function() return 100 end,
    })
    local ns = makeSafeCallNS()
    loadInEnv("QUI_CDM/cdm/cdm_reanchor_runtime.lua", env, "QUI", ns)

    local runtime = ns.CDMReanchorRuntime.New({
        bridge = { InstallAnchorGuard = noop, OverlayRect = noop },
        positionOwned = noop,
        positionAuraMirror = function() return true end,
    })

    local container = makeRowFrame(nil)
    local function makeDynamicPlacement(unit, rowNum, x)
        local host = makeRowFrame(container)
        host._unit = unit
        function host:GetUnit() return self._unit end
        local icon = makeRowFrame(container)
        return {
            icon = {
                frame = icon,
                auraMirror = {
                    dynamic = true,
                    reserved = false,
                    host = host,
                    run = { vertical = false, forward = true },
                },
            },
            x = x or 0,
            y = 0,
            w = 32,
            h = 32,
            rowConfig = { rowNum = rowNum or 1, size = 32, padding = 2, flowAlignment = "CENTER" },
        }
    end

    -- 1.1 Single-unit centered row ("player" only)
    local p1 = makeDynamicPlacement("player", 1, -17)
    local p2 = makeDynamicPlacement("player", 1, 17)
    runtime:PositionEntries(container, { placements = { p1, p2 } }, "buff")

    local row1 = assert(container._quiCenteredAuraRows and container._quiCenteredAuraRows[1],
        "centered aura row 1 must be created")
    assert(row1.events.UNIT_AURA == nil,
        "centered aura row must NEVER register global unfiltered UNIT_AURA")
    assert(row1.unitEvents.UNIT_AURA and row1.unitEvents.UNIT_AURA[1] == "player"
        and row1.unitEvents.UNIT_AURA[2] == nil,
        "single-unit row must RegisterUnitEvent('UNIT_AURA', 'player')")
    assert(row1.events.PLAYER_TARGET_CHANGED == nil,
        "player-only row must not register PLAYER_TARGET_CHANGED")
    assert(row1.events.PLAYER_FOCUS_CHANGED == nil,
        "player-only row must not register PLAYER_FOCUS_CHANGED")
    assert(row1._extraAuraListeners == nil,
        "single-unit row must not allocate overflow listener frames")
    pass("1.1 single-unit centered row uses RegisterUnitEvent('UNIT_AURA', 'player') only")

    -- 1.2 Repeated identical passes perform zero event registration churn
    local prevRegUnit = row1.registerUnitEventCalls
    local prevUnreg = row1.unregisterAllCalls
    for _ = 1, 20 do
        runtime:PositionEntries(container, { placements = { p1, p2 } }, "buff")
    end
    assert(row1.registerUnitEventCalls == prevRegUnit and row1.unregisterAllCalls == prevUnreg,
        "repeated identical passes must not churn RegisterUnitEvent/UnregisterAllEvents")
    pass("1.2 repeated identical passes cause zero event registration churn")

    -- 1.3 Multi-unit (4 units) respects 2-unit RegisterUnitEvent limit via overflow frame
    local pt = makeDynamicPlacement("target", 1, 51)
    local pf = makeDynamicPlacement("focus", 1, 85)
    local pp = makeDynamicPlacement("pet", 1, 119)
    runtime:PositionEntries(container, { placements = { p1, pt, pf, pp } }, "buff")

    assert(row1.events.UNIT_AURA == nil, "multi-unit row must never register global UNIT_AURA")
    -- Sorted: focus, pet, player, target
    assert(row1.unitEvents.UNIT_AURA[1] == "focus" and row1.unitEvents.UNIT_AURA[2] == "pet",
        "primary row frame should take first 2 sorted units (focus, pet)")
    assert(row1._extraAuraListeners and #row1._extraAuraListeners == 1,
        "4 units should allocate 1 overflow listener frame")
    local extra1 = row1._extraAuraListeners[1]
    assert(extra1.parent == nil,
        "overflow listener frame must not parent to row (keeps ResizeToBoundsRect clean)")
    assert(extra1.unitEvents.UNIT_AURA[1] == "player" and extra1.unitEvents.UNIT_AURA[2] == "target",
        "overflow listener frame should take units 3..4 (player, target)")
    assert(row1.events.PLAYER_TARGET_CHANGED == true,
        "row with target unit must register PLAYER_TARGET_CHANGED")
    assert(row1.events.PLAYER_FOCUS_CHANGED == true,
        "row with focus unit must register PLAYER_FOCUS_CHANGED")

    -- Firing UNIT_AURA on overflow frame must arm row1's OnUpdate
    row1:SetScript("OnUpdate", nil)
    extra1.scripts.OnEvent(extra1, "UNIT_AURA", "target")
    assert(type(row1.scripts.OnUpdate) == "function",
        "overflow frame UNIT_AURA must forward to primary row and arm OnUpdate")
    row1.scripts.OnUpdate(row1, 0.05)
    assert(row1.scripts.OnUpdate == nil, "settled row must clear OnUpdate")
    -- Astra R13/R14 Standards: PLAYER_TARGET_CHANGED, PLAYER_FOCUS_CHANGED & row OnShow must all arm OnUpdate!
    row1.scripts.OnEvent(row1, "PLAYER_TARGET_CHANGED")
    assert(type(row1.scripts.OnUpdate) == "function",
        "Astra R14 Standards: PLAYER_TARGET_CHANGED on row with target unit must arm OnUpdate")
    row1:SetScript("OnUpdate", nil)
    row1.scripts.OnEvent(row1, "PLAYER_FOCUS_CHANGED")
    assert(type(row1.scripts.OnUpdate) == "function",
        "Astra R13 Standards P2: PLAYER_FOCUS_CHANGED on row with focus unit must arm OnUpdate")
    row1:SetScript("OnUpdate", nil)
    row1:Hide()
    row1:Show()
    assert(type(row1.scripts.OnUpdate) == "function",
        "Astra R13 Standards P2: row OnShow must arm OnUpdate")
    row1.scripts.OnUpdate(row1, 0.05)
    pass("1.3 4-unit centered row chunks RegisterUnitEvent by 2 and forwards overflow events")

    -- 1.4 Shrinking back to 1 unit cleans up overflow listeners and target/focus events
    runtime:PositionEntries(container, { placements = { p1, p2 } }, "buff")
    assert(extra1.unitEvents.UNIT_AURA == nil,
        "shrinking units must unregister overflow listener frame")
    assert(row1.events.PLAYER_TARGET_CHANGED == nil and row1.events.PLAYER_FOCUS_CHANGED == nil,
        "shrinking to player-only must drop target/focus events")
    assert(row1.unitEvents.UNIT_AURA[1] == "player" and row1.unitEvents.UNIT_AURA[2] == nil,
        "primary row must hold only player after shrink")
    row1:SetScript("OnUpdate", nil)
    row1.scripts.OnEvent(row1, "PLAYER_TARGET_CHANGED")
    assert(row1.scripts.OnUpdate == nil,
        "Astra R14 Standards: PLAYER_TARGET_CHANGED after dropping target unit must NOT arm OnUpdate")
    pass("1.4 shrinking units unregisters overflow frames and unused target/focus events")

    -- 1.5 Secret unit tokens never index row.units or crash PositionEntries
    local secretUnit = makeSecret("unit")
    local ps = makeDynamicPlacement(secretUnit, 1, 51)
    runtime:PositionEntries(container, { placements = { p1, p2, ps } }, "buff")
    assert(row1.unitEvents.UNIT_AURA[1] == "player" and row1.unitEvents.UNIT_AURA[2] == nil,
        "secret GetUnit() must be ignored safely without polluting unit registrations")
    row1:SetScript("OnUpdate", nil)
    row1.scripts.OnEvent(row1, "UNIT_AURA", "raid15")
    assert(row1.scripts.OnUpdate == nil, "unrelated raid unit must not arm OnUpdate")
    row1.scripts.OnEvent(row1, "UNIT_AURA", secretUnit)
    assert(type(row1.scripts.OnUpdate) == "function",
        "secret unit on unit-scoped event must arm OnUpdate without indexing row.units")
    pass("1.5 secret unit tokens handled cleanly without comparison or table indexing")

    -- 1.6 Deactivating row unregisters ALL events on primary + overflow frames
    --     AND Opus F3: retiring row 2 while row 1 remains active deactivates ONLY row 2!
    local pRow2a = makeDynamicPlacement("target", 2, 61)
    local pRow2b = makeDynamicPlacement("focus", 2, 62)
    runtime:PositionEntries(container, { placements = { p1, p2, pRow2a, pRow2b } }, "buff")
    local row2 = container._quiCenteredAuraRows[2]
    assert(row1.active and row2 and row2.active and row2.unitEvents.UNIT_AURA ~= nil,
        "setup: both row 1 and row 2 active with centered aura listeners")
    runtime:PositionEntries(container, { placements = { p1, p2 } }, "buff")
    assert(row1.active and not row2.active and not row2.shown and next(row2.unitEvents) == nil and next(row2.events) == nil,
        "Opus F3: retiring row 2 while row 1 stays active must deactivate & unregister row 2 via end-of-pass sweep")
    runtime:PositionEntries(container, { placements = { p1, pt, pf, pp } }, "buff")
    assert(row1.active and row1.shown and extra1.unitEvents.UNIT_AURA ~= nil)
    runtime:PositionEntries(container, nil, "buff")
    assert(not row1.active and not row1.shown and row1.scripts.OnUpdate == nil,
        "deactivated row must hide and stop OnUpdate")
    assert(next(row1.events) == nil and next(row1.unitEvents) == nil,
        "deactivated row must unregister all events")
    assert(next(extra1.events) == nil and next(extra1.unitEvents) == nil,
        "deactivated row must unregister all overflow listener events")
    assert(next(row1.units) == nil, "deactivated row must wipe units map")
    pass("1.6 deactivating centered aura row unregisters all primary and overflow events")

    -- 1.7 Early RefreshContainer teardown (empty viewers or nil settings) tears down rows & listeners
    runtime:PositionEntries(container, { placements = { p1, pt, pf, pp } }, "buff")
    assert(row1.active and extra1.unitEvents.UNIT_AURA ~= nil, "setup: row1 active with overflow")
    runtime:RefreshContainer("buff", { viewers = {}, container = container, settings = {} })
    assert(not row1.active and not row1.shown and row1.scripts.OnUpdate == nil
        and next(row1.events) == nil and next(row1.unitEvents) == nil
        and next(extra1.unitEvents) == nil,
        "empty viewers RefreshContainer teardown must deactivate centered aura rows & overflow listeners")

    runtime:PositionEntries(container, { placements = { p1, pt, pf, pp } }, "buff")
    runtime:RefreshContainer("buff", { viewers = { makeRowFrame(nil) }, container = container, settings = nil })
    assert(not row1.active and next(row1.unitEvents) == nil and next(extra1.unitEvents) == nil,
        "missing settings RefreshContainer teardown must deactivate centered aura rows")

    -- Even if container is nil on teardown, remembered _lastContainerByKey must still deactivate rows
    runtime:PositionEntries(container, { placements = { p1, pt, pf, pp } }, "buff")
    runtime:RefreshContainer("buff", { viewers = {}, container = nil, settings = {} })
    assert(not row1.active and next(row1.unitEvents) == nil and next(extra1.unitEvents) == nil,
        "nil container teardown must still deactivate previously registered centered aura rows")
    pass("1.7 RefreshContainer early teardown paths clean up centered rows & overflow listeners")

    -- 1.8 Replacing a container deactivates the previous container's centered rows & overflow listeners
    local containerA = makeRowFrame(nil)
    local containerB = makeRowFrame(nil)
    runtime:RefreshContainer("buff", { viewers = {}, container = containerA, settings = {} })
    runtime:PositionEntries(containerA, { placements = { p1, pt, pf, pp } }, "buff")
    local rowA = containerA._quiCenteredAuraRows[1]
    local extraA = rowA._extraAuraListeners[1]
    assert(rowA.active and rowA.unitEvents.UNIT_AURA ~= nil and extraA.unitEvents.UNIT_AURA ~= nil,
        "setup: containerA centered row active with primary + overflow UNIT_AURA")
    -- Replace containerA with containerB -> containerA must be deactivated immediately before containerB takes over!
    runtime:RefreshContainer("buff", { viewers = { makeRowFrame(nil) }, container = containerB, settings = { enabled = false } })
    runtime:RefreshContainer("buff", { viewers = {}, container = containerB, settings = {} })
    assert(not rowA.active and not rowA.shown and rowA.scripts.OnUpdate == nil
        and next(rowA.unitEvents) == nil and next(extraA.unitEvents) == nil,
        "replacing a container must deactivate previous container's primary and overflow UNIT_AURA listeners")
    pass("1.8 replacing a container deactivates previous container's primary and overflow row listeners")
end

---------------------------------------------------------------------------
-- 2. cdm_bar_renderer.lua: pairedBars list, parking, diff-gate & secrets
---------------------------------------------------------------------------
print("=== 2. cdm_bar_renderer: pairedBars, parking, diff-gate, 30Hz & secrets ===")
do
    local function runBarRendererSuite(useInterpolation)
        local now = 1000
        local auraSubscribers = {}
        local createdFrames = {}
        local secureHooks = {}

        local function makeFrame()
            local f = {
                shown = true,
                scripts = {},
                hooks = {},
                events = {},
                unitEvents = {},
                alpha = 1,
                frameLevel = 1,
            }
            function f:Show()
                local was = self.shown
                self.shown = true
                if not was and self.hooks.OnShow then
                    for _, fn in ipairs(self.hooks.OnShow) do fn(self) end
                end
            end
            function f:Hide()
                local was = self.shown
                self.shown = false
                if was and self.hooks.OnHide then
                    for _, fn in ipairs(self.hooks.OnHide) do fn(self) end
                end
            end
            function f:IsShown() return self.shown end
            function f:SetScript(name, fn) self.scripts[name] = fn end
            function f:GetScript(name) return self.scripts[name] end
            function f:RegisterEvent(ev) self.events[ev] = true end
            function f:RegisterUnitEvent(ev, u1, u2) self.unitEvents[ev] = { u1, u2 } end
            function f:UnregisterAllEvents() self.events = {}; self.unitEvents = {} end
            function f:HookScript(name, fn)
                self.hooks[name] = self.hooks[name] or {}
                self.hooks[name][#self.hooks[name] + 1] = fn
            end
            function f:SetSize(w, h) self.w, self.h = w, h end
            function f:SetAlpha(a) self.alpha = a end
            function f:GetAlpha() return self.alpha end
            function f:SetParent(p) self.parent = p end
            function f:GetParent() return self.parent end
            function f:ClearAllPoints() end
            function f:SetPoint() end
            function f:SetAllPoints() end
            function f:SetFrameStrata() end
            function f:SetFrameLevel(lvl) self.frameLevel = lvl end
            function f:GetFrameLevel() return self.frameLevel end
            function f:SetOrientation() end
            function f:SetReverseFill() end
            function f:SetStatusBarTexture() end
            function f:SetStatusBarColor() end
            function f:SetMinMaxValues() end
            function f:SetValue() end
            function f:CreateTexture()
                return {
                    SetAllPoints = noop,
                    SetAlpha = noop,
                    SetColorTexture = noop,
                    SetTexCoord = noop,
                    SetTexture = noop,
                    SetDesaturated = noop,
                    SetVertexColor = noop,
                    ClearAllPoints = noop,
                    SetPoint = noop,
                    SetWidth = noop,
                    SetHeight = noop,
                    Show = noop,
                    Hide = noop,
                }
            end
            function f:CreateFontString()
                return {
                    SetFont = noop,
                    SetPoint = noop,
                    SetJustifyH = noop,
                    SetTextColor = noop,
                    SetShadowColor = noop,
                    SetShadowOffset = noop,
                    SetText = noop,
                    SetFormattedText = noop,
                    SetAlpha = noop,
                }
            end
            function f:CreateAnimationGroup()
                local g = { playing = false }
                function g:CreateAnimation() return { SetDuration = noop } end
                function g:SetLooping() end
                function g:SetScript(n, fn) self[n] = fn end
                function g:IsPlaying() return self.playing end
                function g:Play() self.playing = true end
                function g:Stop() self.playing = false end
                self.animGroup = g
                return g
            end
            createdFrames[#createdFrames + 1] = f
            return f
        end

        local editMode = false
        local env = makeEnv({
            CreateFrame = function() return makeFrame() end,
            GetTime = function() return now end,
            InCombatLockdown = function() return true end,
            UnitClass = function() return "Rogue", "ROGUE" end,
            RAID_CLASS_COLORS = {},
            C_Timer = { After = noop },
            issecretvalue = isSecretSentinel,
            securecallfunction = function(fn, ...) return fn(...) end,
            hooksecurefunc = function(target, method, hook)
                local orig = target[method]
                secureHooks[target] = (secureHooks[target] or 0) + 1
                target[method] = function(...)
                    if orig then orig(...) end
                    hook(...)
                end
            end,
            Enum = useInterpolation and {
                StatusBarInterpolation = { ExponentialEaseOut = 1 },
            } or nil,
        })

        local ns = makeSafeCallNS({
            Helpers = {
                GetGeneralFont = function() return "Fonts\\FRIZQT__.TTF" end,
                GetGeneralFontOutline = function() return "" end,
                IsSecretValue = isSecretSentinel,
                CanAccessFrame = function(frame) return frame ~= nil end,
                TrySetScalar = function(widget, setter, ...)
                    setter(widget, ...)
                    return true
                end,
                IsEditModeActive = function() return editMode end,
                IsLayoutModeActive = function() return false end,
                ApplyBarStyle = noop,
                ApplyTextureStyle = noop,
                GetSkinBorderColor = function() return 0, 0, 0, 1 end,
            },
            Addon = {
                db = { profile = { hudLayering = { buffBar = 5 } } },
                PixelRound = function(_, v) return v end,
                GetHUDFrameLevel = function(_, v) return 200 + (v or 0) end,
            },
            LSM = { Fetch = function() return nil end },
            CDMSources = {},
            CDMSpellData = {
                GetSpellOverride = function() return nil end,
                ResolveDisplayName = function(_, e) return e and e.name or "" end,
                GetSpellList = function() return nil end,
            },
            AuraEvents = {
                Subscribe = function(_, filter, cb)
                    auraSubscribers[filter] = auraSubscribers[filter] or {}
                    auraSubscribers[filter][#auraSubscribers[filter] + 1] = cb
                end,
            },
        })

        loadInEnv("QUI_CDM/cdm/cdm_bar_renderer.lua", env, "QUI", ns)

        local barTimerFrame = assert(createdFrames[1], "barTimerFrame should be created")
        local mirrorFrame = assert(createdFrames[2], "pairedMirrorFrame should be created")
        local layoutCoalesceFrame = assert(createdFrames[3], "pairedLayoutCoalesceFrame should be created")
        local nonPlayerWakeFrame = assert(createdFrames[4], "pairedNonPlayerWakeFrame should be created")
        local petWakeFrame = assert(createdFrames[5], "pairedPetWakeFrame should be created")
        assert(mirrorFrame.shown == false, "pairedMirrorFrame must start parked (hidden)")

        local function newBlzChild(cid, active, opts)
            opts = opts or {}
            local c = makeFrame()
            c.cooldownID = cid
            c.active = active
            c.shown = active
            c.minV = opts.minV or 0
            c.maxV = opts.maxV or 30
            c.val = opts.val or 15
            c.durText = opts.durText or "15"
            c.nameText = opts.nameText or "Broadside"
            c.iconTex = opts.iconTex or 135988
            function c:IsActive() return self.active end
            if not opts.noActiveHook then
                function c:OnActiveStateChanged() end
                function c:RefreshSpellTexture() end
                function c:RefreshData() end
                function c:RefreshName() end
                function c:SetCooldownID(newCid)
                    if newCid ~= nil then self.cooldownID = newCid end
                end
            end
            if opts.noHookScript then
                c.HookScript = nil
            end
            c.Icon = { Icon = { GetTexture = function() return c.iconTex end } }
            c.Bar = {
                GetMinMaxValues = function() return c.minV, c.maxV end,
                GetValue = function() return c.val end,
                Duration = { GetText = function() return c.durText end },
                Name = { GetText = function() return c.nameText end },
            }
            return c
        end

        local function instrumentBar(bar)
            local counts = { minMax = 0, value = 0, smoothValue = 0, dur = 0, name = 0, icon = 0 }
            local last = {}
            bar.StatusBar.SetMinMaxValues = function(_, mn, mx)
                counts.minMax = counts.minMax + 1
                last.minV, last.maxV = mn, mx
            end
            bar.StatusBar.SetValue = function(_, v, interp)
                counts.value = counts.value + 1
                if interp == 1 then counts.smoothValue = counts.smoothValue + 1 end
                last.val, last.interp = v, interp
            end
            bar.DurationText.SetText = function(_, t)
                counts.dur = counts.dur + 1
                last.dur = t
            end
            bar.NameText.SetText = function(_, t)
                counts.name = counts.name + 1
                last.name = t
            end
            bar.IconTexture.SetTexture = function(_, tex)
                counts.icon = counts.icon + 1
                last.icon = tex
            end
            return counts, last
        end

        return {
            ns = ns,
            env = env,
            bars = ns.CDMBars,
            barTimerFrame = barTimerFrame,
            mirrorFrame = mirrorFrame,
            layoutCoalesceFrame = layoutCoalesceFrame,
            nonPlayerWakeFrame = nonPlayerWakeFrame,
            petWakeFrame = petWakeFrame,
            auraSubscribers = auraSubscribers,
            firePlayerAura = function()
                for _, cb in ipairs(auraSubscribers.player or {}) do cb("player") end
            end,
            newBlzChild = newBlzChild,
            instrumentBar = instrumentBar,
            makeFrame = makeFrame,
            setEditMode = function(v) editMode = v end,
            advanceTime = function(dt) now = now + dt end,
        }
    end

    -- 2.1 Parking when inactive, wake via OnActiveStateChanged, diff-gated writes, 30 Hz
    local h = runBarRendererSuite(true)
    local container = h.makeFrame()
    local blz = h.newBlzChild(7001, false)
    h.env.BuffBarCooldownViewer = {
        itemFramePool = {
            EnumerateActive = function()
                local i = 0
                local list = { blz }
                return function() i = i + 1; return list[i] end
            end,
        },
    }

    -- Build 1 paired bar + 15 non-paired bars
    local spellList = {
        { id = 315508, spellID = 315508, name = "Broadside", type = "spell", kind = "aura",
          isAura = true, viewerType = "trackedBar", cooldownID = 7001, _blzFrame = blz },
    }
    for i = 1, 15 do
        spellList[#spellList + 1] = {
            id = 500000 + i, spellID = 500000 + i, name = "Other" .. i,
            type = "spell", kind = "cooldown", viewerType = "trackedBar",
        }
    end

    local settings = {
        enabled = true, barWidth = 215, barHeight = 25, spacing = 2,
        inactiveMode = "hide", iconDisplayMode = "active", borderSize = 0,
    }
    h.bars:BuildBarsFromOwned(container, spellList)
    h.bars:LayoutBars(container, settings)

    local pool = h.bars:GetActiveBars("trackedBar")
    local pairedBar = pool[1]
    assert(pairedBar._active == false, "inactive paired bar must start inactive")
    assert(h.mirrorFrame.shown == false,
        "pairedMirrorFrame MUST park (Hide) when zero paired bars are active")

    local counts, last = h.instrumentBar(pairedBar)
    -- Verify non-paired bars never get touched by mirror
    local nonPairedTouched = 0
    for i = 2, #pool do
        pool[i].StatusBar.SetValue = function() nonPairedTouched = nonPairedTouched + 1 end
    end

    -- Activate Blizzard child -> OnActiveStateChanged hook MUST wake pairedMirrorFrame immediately
    blz.active = true
    blz:OnActiveStateChanged()
    assert(pairedBar._active == true, "OnActiveStateChanged must activate paired bar")
    assert(h.mirrorFrame.shown == true, "pairedMirrorFrame MUST wake when a paired bar activates")
    assert(counts.minMax == 1 and counts.value == 1 and counts.smoothValue == 0 and last.interp == 0,
        "activation must snap value (no interpolation) and set min/max once")
    assert(counts.dur == 1 and counts.name == 1 and counts.icon == 1,
        "activation must populate duration, name, and icon once")
    assert(last.name == "Broadside" and last.icon == 135988 and last.dur == "15")
    pass("2.1 pairedMirrorFrame parks when idle and wakes immediately on OnActiveStateChanged")

    -- Verify 30 Hz rate when barFillInterpolation is active
    h.mirrorFrame.scripts.OnUpdate(h.mirrorFrame, 0.016)
    assert(counts.value == 1,
        "0.016s tick must be throttled when 30 Hz C-side interpolation is active")
    h.mirrorFrame.scripts.OnUpdate(h.mirrorFrame, 0.018) -- accum = 0.034 >= 0.033
    assert(counts.value == 2 and counts.smoothValue == 1,
        "0.033s tick must mirror fill with smooth interpolation")

    -- Run 60 more ticks with unchanged min/max, duration, name, icon (only fill value changing)
    for step = 1, 60 do
        blz.val = 15 - step * 0.01
        h.mirrorFrame.scripts.OnUpdate(h.mirrorFrame, 0.034)
    end
    assert(counts.value == 62 and counts.smoothValue == 61, "fill value ticks at 30 Hz")
    assert(counts.minMax == 1, "unchanged min/max must NOT call SetMinMaxValues again: got " .. counts.minMax)
    assert(counts.dur == 1, "unchanged duration text must NOT call SetText again: got " .. counts.dur)
    assert(counts.name == 1, "unchanged name must NOT call SetText again: got " .. counts.name)
    assert(counts.icon == 1, "unchanged icon must NOT call SetTexture again: got " .. counts.icon)
    assert(nonPairedTouched == 0, "pairedMirrorFrame must iterate only pairedBars, never non-paired bars")
    pass("2.2 diff-gating skips redundant SetMinMaxValues/SetText/SetTexture at 30 Hz")

    -- Duration text change updates once, variant aura change via OnActiveStateChanged updates name & icon once
    blz.durText = "14"
    blz.maxV = 45
    h.mirrorFrame.scripts.OnUpdate(h.mirrorFrame, 0.034)
    h.mirrorFrame.scripts.OnUpdate(h.mirrorFrame, 0.034)
    assert(counts.dur == 2 and last.dur == "14", "changed duration text must update once")
    assert(counts.minMax == 2 and last.maxV == 45, "changed max value must update once")

    blz.nameText = "Ruthless Precision"
    blz.iconTex = 135989
    blz:OnActiveStateChanged()
    assert(counts.name == 2 and last.name == "Ruthless Precision",
        "variant aura OnActiveStateChanged must refresh NameText")
    assert(counts.icon == 2 and last.icon == 135989,
        "variant aura OnActiveStateChanged must refresh IconTexture")
    pass("2.3 changed duration/max and variant aura swap update cleanly once")

    -- EditMode overwrite invalidates mirror caches so exiting EditMode restores live visuals
    h.setEditMode(true)
    h.bars:LayoutBars(container, settings)
    h.setEditMode(false)
    h.bars:LayoutBars(container, settings)
    local prevMinMax, prevDur = counts.minMax, counts.dur
    h.mirrorFrame.scripts.OnUpdate(h.mirrorFrame, 0.034)
    assert(counts.minMax == prevMinMax + 1 and counts.dur == prevDur + 1,
        "EditMode must invalidate mirror caches so live min/max and duration restore on exit")
    pass("2.4 EditMode invalidates mirror caches cleanly")

    -- Deactivating last active paired bar parks pairedMirrorFrame again
    blz.active = false
    blz:OnActiveStateChanged()
    assert(pairedBar._active == false, "deactivated paired bar must mark _active = false")
    assert(h.mirrorFrame.shown == false,
        "pairedMirrorFrame MUST re-park when last active paired bar deactivates")
    local countsBeforeIdle = counts.value
    h.mirrorFrame.scripts.OnUpdate(h.mirrorFrame, 0.034)
    assert(counts.value == countsBeforeIdle,
        "MirrorPairedBarVisuals must skip inactive bars completely")
    pass("2.5 deactivating last paired bar re-parks pairedMirrorFrame and skips mirroring")

    -- Wake via OnShow and via ns.AuraEvents safety net
    blz.active = true
    blz:Show()
    assert(pairedBar._active == true and h.mirrorFrame.shown == true,
        "OnShow hook must wake pairedMirrorFrame")
    blz.active = false
    blz:Hide()
    assert(pairedBar._active == false and h.mirrorFrame.shown == false,
        "OnHide hook must re-park pairedMirrorFrame")

    blz.active = true
    for _, cb in ipairs(h.auraSubscribers.player or {}) do cb("player") end
    assert(pairedBar._active == true and h.mirrorFrame.shown == true,
        "AuraEvents safety net must wake parked pairedMirrorFrame")

    -- ClearPool/ReleaseBar unregisters paired bar and parks pairedMirrorFrame
    h.bars:ClearPool("trackedBar")
    assert(h.mirrorFrame.shown == false,
        "ClearPool/ReleaseBar must unregister paired bars and park pairedMirrorFrame")
    pass("2.6 OnShow/OnHide, AuraEvents safety net, and ClearPool lifecycle verified")

    -- 2.7 Fallback 60 Hz when Enum.StatusBarInterpolation is absent
    local h60 = runBarRendererSuite(false)
    local c60 = h60.makeFrame()
    local blz60 = h60.newBlzChild(7002, true)
    h60.bars:BuildBarsFromOwned(c60, {
        { id = 315508, spellID = 315508, name = "Test", type = "spell", kind = "aura",
          isAura = true, viewerType = "trackedBar", cooldownID = 7002, _blzFrame = blz60 },
    })
    h60.bars:LayoutBars(c60, settings)
    local bar60 = h60.bars:GetActiveBars("trackedBar")[1]
    local counts60 = h60.instrumentBar(bar60)
    h60.mirrorFrame.scripts.OnUpdate(h60.mirrorFrame, 0.017)
    assert(counts60.value == 1, "without barFillInterpolation, 0.016s fallback interval must apply")
    pass("2.7 0.016s fallback interval preserved when barFillInterpolation is unavailable")

    -- 2.8 Midnight 12.x secret-sentinel torture test (hooked AND unhooked Blizzard child)
    for _, mode in ipairs({ "hooked", "unhooked" }) do
        local hs = runBarRendererSuite(true)
        local cs = hs.makeFrame()
        local sActive = makeSecret("IsActive")
        local sMin = makeSecret("minVal")
        local sMax = makeSecret("maxVal")
        local sVal = makeSecret("val")
        local sDur = makeSecret("durText")
        local sName = makeSecret("nameText")
        local sIcon = makeSecret("iconTex")

        local blzS = hs.newBlzChild(7099, sActive, {
            minV = sMin, maxV = sMax, val = sVal, durText = sDur,
            nameText = sName, iconTex = sIcon,
            noActiveHook = (mode == "unhooked"),
            noHookScript = (mode == "unhooked"),
        })
        hs.bars:BuildBarsFromOwned(cs, {
            { id = 315508, spellID = 315508, name = "SecretBar", type = "spell", kind = "aura",
              isAura = true, viewerType = "trackedBar", cooldownID = 7099, _blzFrame = blzS },
        })
        hs.bars:LayoutBars(cs, settings)
        local barS = hs.bars:GetActiveBars("trackedBar")[1]
        assert(barS._active == true,
            "secret IsActive must fail open (keep-visible-when-unknown) in " .. mode)
        assert(hs.mirrorFrame.shown == true, "secret-active bar must keep mirror awake")
        assert(not isSecretSentinel(barS._lastMin) and not isSecretSentinel(barS._lastMax)
            and not isSecretSentinel(barS._lastDurText)
            and not isSecretSentinel(barS._lastNameText) and not isSecretSentinel(barS._lastIconTex),
            "secret values must NEVER be cached in bar._last* fields")

        local cntS, lastS = hs.instrumentBar(barS)
        for _ = 1, 10 do
            hs.mirrorFrame.scripts.OnUpdate(hs.mirrorFrame, 0.034)
        end
        assert(cntS.minMax == 10 and rawequal(lastS.minV, sMin) and rawequal(lastS.maxV, sMax),
            "secret min/max must forward directly to sink without comparison")
        assert(cntS.value == 10 and rawequal(lastS.val, sVal),
            "secret value must forward directly to sink")
        assert(cntS.dur == 10 and rawequal(lastS.dur, sDur),
            "secret duration text must forward directly to sink without comparison")
        if mode == "hooked" then
            assert(cntS.name == 0 and cntS.icon == 0,
                "hooked secret bar must skip redundant 30 Hz Name/Icon writes until OnActiveStateChanged")
            local sName2 = makeSecret("nameText2")
            local sIcon2 = makeSecret("iconTex2")
            blzS.nameText, blzS.iconTex = sName2, sIcon2
            blzS:OnActiveStateChanged()
            assert(cntS.name == 1 and rawequal(lastS.name, sName2),
                "OnActiveStateChanged must forward new secret NameText")
            assert(cntS.icon == 1 and rawequal(lastS.icon, sIcon2),
                "OnActiveStateChanged must forward new secret IconTexture")
        else
            assert(cntS.name == 10 and rawequal(lastS.name, sName),
                "unhooked secret bar must forward secret NameText directly")
            assert(cntS.icon == 10 and rawequal(lastS.icon, sIcon),
                "unhooked secret bar must forward secret IconTexture directly")
        end

        -- Transition secret -> plain non-secret values must work cleanly and diff-gate,
        -- including secret -> plain nil texture (CACHE_UNSET sentinel)!
        blzS.minV, blzS.maxV, blzS.val, blzS.durText, blzS.nameText, blzS.iconTex = 0, 20, 10, "10", "Plain", nil
        if mode == "hooked" then blzS:OnActiveStateChanged() end
        hs.mirrorFrame.scripts.OnUpdate(hs.mirrorFrame, 0.034)
        assert(lastS.icon == nil and cntS.icon > 0,
            "secret -> plain nil icon texture must overwrite stale icon via CACHE_UNSET sentinel")
        local snapMin, snapDur = cntS.minMax, cntS.dur
        hs.mirrorFrame.scripts.OnUpdate(hs.mirrorFrame, 0.034)
        assert(cntS.minMax == snapMin and cntS.dur == snapDur,
            "transitioning from secret to non-secret must resume diff-gating cleanly")
    end
    pass("2.8 secret-sentinel torture test passed for hooked and unhooked paired bars")

    -- 2.9 Visible inactive paired bars clear fill & duration on deactivation and Edit Mode exit,
    --     AND mirror self-parks when poll detects deactivation without a hook signal
    do
        local hi = runBarRendererSuite(true)
        local ci = hi.makeFrame()
        local blzI = hi.newBlzChild(7101, true, { minV = 0, maxV = 30, val = 15, durText = "15" })
        hi.env.BuffBarCooldownViewer = {
            itemFramePool = {
                EnumerateActive = function()
                    local i = 0
                    local list = { blzI }
                    return function() i = i + 1; return list[i] end
                end,
            },
        }
        local alwaysSettings = {
            enabled = true, barWidth = 215, barHeight = 25, spacing = 2,
            inactiveMode = "always", iconDisplayMode = "always", borderSize = 0,
        }
        hi.bars:BuildBarsFromOwned(ci, {
            { id = 315508, spellID = 315508, name = "Broadside", type = "spell", kind = "aura",
              isAura = true, viewerType = "trackedBar", cooldownID = 7101, _blzFrame = blzI },
        })
        hi.bars:LayoutBars(ci, alwaysSettings)
        local barI = hi.bars:GetActiveBars("trackedBar")[1]
        local cntI, lastI = hi.instrumentBar(barI)

        -- Deactivate via OnActiveStateChanged while Blizzard reverts to base spell name & icon
        blzI.active = false
        blzI.val, blzI.maxV, blzI.durText = 0, 0, ""
        blzI.nameText, blzI.iconTex = "Roll the Bones", 1111
        blzI:OnActiveStateChanged()
        assert(barI._active == false and hi.mirrorFrame.shown == false,
            "deactivated paired bar must park mirror")
        assert(lastI.val == 0 and lastI.dur == "",
            "visible inactiveMode=always paired bar must clear stale fill & duration on deactivation")
        assert(lastI.name == "Roll the Bones" and lastI.icon == 1111,
            "deactivated visible paired bar must revert to base spell name & icon (not keep Broadside)")

        -- Inactive native RefreshName / RefreshSpellTexture signal updates visible inactive bar while staying parked!
        blzI.nameText, blzI.iconTex = "Roll the Bones (Base)", 1112
        blzI:RefreshName()
        blzI:RefreshSpellTexture()
        assert(lastI.name == "Roll the Bones (Base)" and lastI.icon == 1112 and hi.mirrorFrame.shown == false,
            "inactive RefreshName/RefreshSpellTexture must update visible inactive bar without waking mirror")

        -- Enter Edit Mode while inactive -> repeated UpdateOwnedBars() must NOT wipe preview "0:32" / 0.65!
        hi.setEditMode(true)
        hi.bars:LayoutBars(ci, alwaysSettings)
        assert(lastI.val == 0.65 and lastI.dur == "0:32", "Edit Mode must show preview")
        hi.bars:UpdateOwnedBars()
        hi.bars:UpdateOwnedBars()
        assert(lastI.val == 0.65 and lastI.dur == "0:32",
            "repeated inactive UpdateOwnedBars() during Edit Mode must preserve 0.65 / '0:32' preview")
        hi.setEditMode(false)
        hi.bars:LayoutBars(ci, alwaysSettings)
        assert(lastI.val == 0 and lastI.dur == "",
            "exiting Edit Mode must clear preview fill & '0:32' on inactive paired bar")
        assert(hi.mirrorFrame.shown == false, "mirror stays parked after Edit Mode exit while inactive")

        -- Poll-detected deactivation (no hook fired) self-parks pairedMirrorFrame
        blzI.active = true
        blzI.val, blzI.maxV, blzI.durText = 12, 30, "12"
        blzI:OnActiveStateChanged()
        assert(barI._active == true and hi.mirrorFrame.shown == true)
        blzI.active = false
        blzI.val, blzI.maxV, blzI.durText = 0, 0, ""
        hi.mirrorFrame.scripts.OnUpdate(hi.mirrorFrame, 0.034)
        assert(barI._active == false and hi.mirrorFrame.shown == false and lastI.val == 0 and lastI.dur == "",
            "poll-detected deactivation must clear visuals and self-park mirror")

        -- Static mirror caches: plain native name/icon updates while active, child replacement,
        -- and ClearPerBarCaches / ConfigureBar theme reset
        blzI.active = true
        blzI.nameText, blzI.iconTex = "Alpha", 111
        blzI:OnActiveStateChanged()
        assert(lastI.name == "Alpha" and lastI.icon == 111)
        blzI.nameText, blzI.iconTex = "Beta", 222 -- changed while active without OnActiveStateChanged
        hi.mirrorFrame.scripts.OnUpdate(hi.mirrorFrame, 0.034)
        assert(lastI.name == "Beta" and lastI.icon == 222,
            "active native name/icon change must refresh on mirror tick")
        -- Replace child with already-active child carrying same cooldownID
        local blzI2 = hi.newBlzChild(7101, true, { nameText = "Gamma", iconTex = 333 })
        blzI.cooldownID = nil
        hi.env.BuffBarCooldownViewer = {
            itemFramePool = {
                EnumerateActive = function()
                    local i = 0
                    local list = { blzI2 }
                    return function() i = i + 1; return list[i] end
                end,
            },
        }
        hi.mirrorFrame.scripts.OnUpdate(hi.mirrorFrame, 0.034)
        assert(lastI.name == "Gamma" and lastI.icon == 333,
            "replacing with already-active child carrying same cooldownID must refresh name & icon")
        -- ClearPerBarCaches alone (with unchanged settings!) must invalidate mirror caches so next tick re-writes (M13)
        local prevNameCnt, prevIconCnt, prevMinMax = cntI.name, cntI.icon, cntI.minMax
        hi.bars:ClearPerBarCaches()
        hi.mirrorFrame.scripts.OnUpdate(hi.mirrorFrame, 0.034)
        assert(cntI.name > prevNameCnt and cntI.icon > prevIconCnt and cntI.minMax > prevMinMax,
            "ClearPerBarCaches alone must invalidate paired bar mirror caches (M13)")
        -- RefreshName & SetCooldownID hooks while active (M10 / M11)
        blzI2.nameText = "Delta"
        local beforeRefName = cntI.name
        blzI2:RefreshName()
        assert(cntI.name == beforeRefName + 1 and lastI.name == "Delta",
            "RefreshName hook must update paired bar name immediately (M10)")
        hi.bars:ClearPool("trackedBar")
    end
    pass("2.9 inactive revert, Edit Mode preview preservation, poll self-park, and cache invalidation verified")

    -- 2.10 Miss-cache bypass on signal, bounded unresolved retry, non-player wake, mixed-timer isolation,
    --      and O(1) indexed burst coalescing (10 activations -> 1 LayoutBars)
    do
        local hm = runBarRendererSuite(true)
        local cm = hm.makeFrame()
        local blzList = {}
        hm.env.BuffBarCooldownViewer = {
            itemFramePool = {
                EnumerateActive = function()
                    local i = 0
                    return function() i = i + 1; return blzList[i] end
                end,
            },
        }
        local blzA = hm.newBlzChild(7201, false)
        blzList[1] = blzA
        local mSettings = {
            enabled = true, barWidth = 215, barHeight = 25, spacing = 2,
            inactiveMode = "hide", iconDisplayMode = "active", borderSize = 0,
        }
        hm.bars:BuildBarsFromOwned(cm, {
            { id = 315508, spellID = 315508, name = "A", type = "spell", kind = "aura",
              isAura = true, viewerType = "trackedBar", cooldownID = 7201, _blzFrame = blzA },
        })
        hm.bars:LayoutBars(cm, mSettings)
        local barA = hm.bars:GetActiveBars("trackedBar")[1]

        -- Repro A: temporarily strip cooldownID + hide + aura update -> sets miss cache;
        -- restore cooldownID + OnActiveStateChanged within 0.25s -> MUST bypass miss cache!
        blzA.cooldownID = nil
        blzA:Hide()
        for _, cb in ipairs(hm.auraSubscribers.player or {}) do cb("player") end
        hm.advanceTime(0.05) -- still inside 0.25s miss cooldown!
        blzA.cooldownID = 7201
        blzA.active = true
        blzA:OnActiveStateChanged()
        assert(barA._active == true and hm.mirrorFrame.shown == true,
            "child signal within miss cooldown must bypass negative lookup cache and wake bar")

        -- Non-player unit wake (target aura event wakes parked paired bar without OnActiveStateChanged)
        blzA.active = false
        blzA:OnActiveStateChanged()
        assert(barA._active == false and hm.mirrorFrame.shown == false)
        assert(hm.nonPlayerWakeFrame.unitEvents.UNIT_AURA ~= nil
            and hm.petWakeFrame.unitEvents.UNIT_AURA ~= nil,
            "paired non-player wake frames must register target/focus and pet UNIT_AURA")
        blzA.active = true
        hm.nonPlayerWakeFrame.scripts.OnEvent(hm.nonPlayerWakeFrame, "UNIT_AURA", "target")
        assert(barA._active == true and hm.mirrorFrame.shown == true,
            "target UNIT_AURA wake frame must wake parked paired bar")

        -- Activation burst: 10 paired bars activating sequentially in one pool -> O(1) reads & 1 coalesced LayoutBars!
        hm.bars:ClearPool("trackedBar")
        local burstBlz = {}
        local burstSpells = {}
        local isActiveReads = 0
        for i = 1, 10 do
            local bc = hm.newBlzChild(7300 + i, false)
            local origIsActive = bc.IsActive
            bc.IsActive = function(self)
                isActiveReads = isActiveReads + 1
                return origIsActive(self)
            end
            burstBlz[i] = bc
            blzList[i] = bc
            burstSpells[i] = {
                id = 315500 + i, spellID = 315500 + i, name = "Burst" .. i,
                type = "spell", kind = "aura", isAura = true,
                viewerType = "trackedBar", cooldownID = 7300 + i, _blzFrame = bc,
            }
        end
        hm.bars:BuildBarsFromOwned(cm, burstSpells)
        hm.bars:LayoutBars(cm, mSettings)
        local layoutCalls = 0
        local origLayout = hm.bars.LayoutBars
        hm.bars.LayoutBars = function(self, ...)
            layoutCalls = layoutCalls + 1
            return origLayout(self, ...)
        end
        isActiveReads = 0
        for i = 1, 10 do
            burstBlz[i].active = true
            burstBlz[i]:OnActiveStateChanged()
        end
        -- Flush coalesced layout once
        assert(hm.layoutCoalesceFrame.shown == true, "activation burst must schedule coalesced layout")
        hm.layoutCoalesceFrame.scripts.OnUpdate(hm.layoutCoalesceFrame, 0.016)
        assert(layoutCalls == 1,
            "10 sequential activations must coalesce into 1 LayoutBars call (got " .. layoutCalls .. ")")
        assert(isActiveReads <= 20,
            "indexed activation burst must do O(1) active reads per signal (got " .. isActiveReads .. ")")
        -- Reverse-order activation burst (20 -> 1) and O(N) inactive UpdateOwnedBars scaling
        hm.bars:ClearPool("trackedBar")
        local revBlz, revSpells = {}, {}
        isActiveReads = 0
        for i = 1, 20 do
            local bc = hm.newBlzChild(7400 + i, false)
            local origIsActive = bc.IsActive
            bc.IsActive = function(self)
                isActiveReads = isActiveReads + 1
                return origIsActive(self)
            end
            revBlz[i] = bc
            blzList[i] = bc
            revSpells[i] = {
                id = 316000 + i, spellID = 316000 + i, name = "Rev" .. i,
                type = "spell", kind = "aura", isAura = true,
                viewerType = "trackedBar", cooldownID = 7400 + i, _blzFrame = bc,
            }
        end
        hm.bars:BuildBarsFromOwned(cm, revSpells)
        hm.bars:LayoutBars(cm, mSettings)
        isActiveReads = 0
        hm.bars:UpdateOwnedBars()
        assert(isActiveReads <= 20,
            "UpdateOwnedBars across 20 inactive paired bars must be O(N) (got " .. isActiveReads .. ")")
        isActiveReads = 0
        for i = 20, 1, -1 do
            revBlz[i].active = true
            revBlz[i]:OnActiveStateChanged()
        end
        assert(isActiveReads <= 40,
            "reverse-order activation of 20 bars must stay O(N) (got " .. isActiveReads .. ")")
        hm.bars.LayoutBars = origLayout
        hm.bars:ClearPool("trackedBar")
        assert(next(hm.nonPlayerWakeFrame.unitEvents) == nil and next(hm.petWakeFrame.unitEvents) == nil,
            "clearing all paired bars must unregister non-player wake events")
    end
    pass("2.10 miss-cache bypass, non-player wake, burst O(1) indexing & O(N) scaling verified")

    -- 2.11 R3 regressions: lost active child bounded retry, lookup-counted budget, unhookable inactive retry,
    --      SetCooldownID child swap (M11), mixed-timer OnLoop exclusion (M09), secret tCid & IsShown fallback
    do
        local hr = runBarRendererSuite(true)
        local cr = hr.makeFrame()
        local blzPool = {}
        local enumCalls = 0
        hr.env.BuffBarCooldownViewer = {
            itemFramePool = {
                EnumerateActive = function()
                    enumCalls = enumCalls + 1
                    local i = 0
                    return function() i = i + 1; return blzPool[i] end
                end,
            },
        }
        local rSettings = {
            enabled = true, barWidth = 215, barHeight = 25, spacing = 2,
            inactiveMode = "always", iconDisplayMode = "always", borderSize = 0,
        }
        -- (a) Active paired bar loses its Blizzard child -> bounded retry deactivates, clears visuals, and parks!
        local blzLost = hr.newBlzChild(7501, true, { val = 18, maxV = 30, durText = "18" })
        blzPool[1] = blzLost
        hr.bars:BuildBarsFromOwned(cr, {
            { id = 317001, spellID = 317001, name = "LostChild", type = "spell", kind = "aura",
              isAura = true, viewerType = "trackedBar", cooldownID = 7501, _blzFrame = blzLost },
        })
        hr.bars:LayoutBars(cr, rSettings)
        local barLost = hr.bars:GetActiveBars("trackedBar")[1]
        local _, lastLost = hr.instrumentBar(barLost)
        assert(barLost._active == true and hr.mirrorFrame.shown == true)
        -- Strip child from pool and invalidate its cooldownID
        blzLost.cooldownID = nil
        blzPool[1] = nil
        enumCalls = 0
        -- Advance 32 ticks @ 0.25s (8 simulated seconds) -> MUST deactivate & park within 8 lookups!
        for _ = 1, 32 do
            hr.advanceTime(0.26)
            if hr.mirrorFrame.shown then
                hr.mirrorFrame.scripts.OnUpdate(hr.mirrorFrame, 0.26)
            end
        end
        assert(barLost._active == false and hr.mirrorFrame.shown == false,
            "losing active Blizzard child must deactivate bar and park mirror after bounded retries")
        assert(lastLost.val == 0 and lastLost.dur == "",
            "expired lost-child retry must clear stale fill & duration")
        assert(enumCalls <= 8,
            "lost-child retry must bound pool scans to <=8 (got " .. enumCalls .. ")")

        -- (b) Lookup-counted budget: 10 rapid 30 Hz ticks (0.34s) while another bar is active must NOT exhaust 8 retries!
        hr.bars:ClearPool("trackedBar")
        local blzOther = hr.newBlzChild(7502, true, { val = 10, maxV = 20, durText = "10" })
        local blzGone = hr.newBlzChild(7503, false)
        blzPool[1] = blzOther
        blzPool[2] = blzGone
        hr.bars:BuildBarsFromOwned(cr, {
            { id = 317002, spellID = 317002, name = "ActiveOther", type = "spell", kind = "aura",
              isAura = true, viewerType = "trackedBar", cooldownID = 7502, _blzFrame = blzOther },
            { id = 317003, spellID = 317003, name = "WaitingMissing", type = "spell", kind = "aura",
              isAura = true, viewerType = "trackedBar", cooldownID = 7503, _blzFrame = blzGone },
        })
        hr.bars:LayoutBars(cr, rSettings)
        local barsB = hr.bars:GetActiveBars("trackedBar")
        local barWaiting = barsB[2]
        -- Remove blzGone from pool so barWaiting becomes an unresolved paired bar waiting for cooldownID 7503
        blzGone.cooldownID = nil
        blzPool[2] = nil
        for _ = 1, 10 do
            hr.advanceTime(0.034)
            hr.mirrorFrame.scripts.OnUpdate(hr.mirrorFrame, 0.034)
        end
        assert((barWaiting._blzResolveRetries or 0) <= 2 and (barWaiting._blzResolveRetries or 0) >= 1,
            "30 Hz ticks from sibling bar must count actual lookups, not ticks (got "
                .. tostring(barWaiting._blzResolveRetries) .. ")")

        -- (c) SetCooldownID hook wakes waiting bar when hooked child swaps identity onto its cooldownID (M11)
        blzOther.active = false
        blzOther:OnActiveStateChanged()
        blzOther.active = true
        blzOther:SetCooldownID(7503)
        assert(barWaiting._active == true and barWaiting._blzChild == blzOther,
            "SetCooldownID identity swap on hooked child must wake waiting bar (M11)")

        -- (d) Secret tCid on child signal & secret IsShown() fallback (when IsActive absent) MUST NOT throw!
        local blzSec = hr.newBlzChild(makeSecret("secretCid"), false)
        blzSec.IsActive = nil
        blzSec.IsShown = function() return makeSecret("secretShown") end
        local okSecSig, errSecSig = pcall(function()
            blzOther.cooldownID = makeSecret("secretCid2")
            blzOther:OnActiveStateChanged()
            blzOther:RefreshName()
            blzOther:RefreshSpellTexture()
            blzOther:SetCooldownID(makeSecret("secretCid3"))
        end)
        assert(okSecSig, "secret cooldownID during native child signals must not throw: " .. tostring(errSecSig))
        -- Child with IsActive=nil and secret IsShown() fails open safely without throwing
        blzSec.cooldownID = 7504
        blzPool[1] = blzSec
        hr.bars:ClearPool("trackedBar")
        hr.bars:BuildBarsFromOwned(cr, {
            { id = 317004, spellID = 317004, name = "SecShown", type = "spell", kind = "aura",
              isAura = true, viewerType = "trackedBar", cooldownID = 7504, _blzFrame = blzSec },
        })
        local okSecShown, errSecShown = pcall(hr.bars.LayoutBars, hr.bars, cr, rSettings)
        assert(okSecShown, "secret blz:IsShown() fallback must not throw: " .. tostring(errSecShown))
        local barSecShown = hr.bars:GetActiveBars("trackedBar")[1]
        assert(barSecShown._active == true, "secret blz:IsShown() fallback must fail open")

        -- (e) Mixed-timer isolation (M09): barTimerGroup OnLoop MUST skip paired bars (never touch their durObj/text)
        local pairedBar = barSecShown
        local durCalls = 0
        pairedBar._durObj = { GetRemainingDuration = function() durCalls = durCalls + 1; return 5 end }
        hr.barTimerFrame.animGroup.OnLoop(hr.barTimerFrame.animGroup)
        assert(durCalls == 0, "barTimerGroup OnLoop must skip paired bars handled by pairedMirrorFrame (M09)")
        hr.bars:ClearPool("trackedBar")
    end
    -- (f) Unhookable inactive child exhausts retry budget and self-parks mirror!
    do
        local hu = runBarRendererSuite(true)
        local cu = hu.makeFrame()
        local blzU = hu.newBlzChild(7601, false, { noActiveHook = true, noHookScript = true })
        hu.env.BuffBarCooldownViewer = {
            itemFramePool = {
                EnumerateActive = function()
                    local i = 0
                    local list = { blzU }
                    return function() i = i + 1; return list[i] end
                end,
            },
        }
        hu.bars:BuildBarsFromOwned(cu, {
            { id = 318001, spellID = 318001, name = "Unhookable", type = "spell", kind = "aura",
              isAura = true, viewerType = "trackedBar", cooldownID = 7601, _blzFrame = blzU },
        })
        hu.bars:LayoutBars(cu, { enabled = true, barWidth = 215, barHeight = 25, spacing = 2,
            inactiveMode = "always", iconDisplayMode = "always", borderSize = 0 })
        assert(hu.mirrorFrame.shown == true, "unhookable inactive child initially watches")
        for _ = 1, 16 do
            hu.advanceTime(0.26)
            if hu.mirrorFrame.shown then
                hu.mirrorFrame.scripts.OnUpdate(hu.mirrorFrame, 0.26)
            end
        end
        assert(hu.mirrorFrame.shown == false,
            "unhookable inactive child must exhaust retry budget and self-park mirror")
        hu.bars:ClearPool("trackedBar")
    end
    pass("2.11 lost-child retry, lookup budget, unhookable park, SetCooldownID, M09, and secret probes verified")

    -- 2.12 Multi-bar active + inactive sibling counter integrity (both orders + RefreshName + lost child!)
    do
        local orders = {
            { true, false },
            { false, true },
            { true, true, true, false },
        }
        for _, pattern in ipairs(orders) do
            local hm = runBarRendererSuite(true)
            local cm = hm.makeFrame()
            local blzList = {}
            local spellEntries = {}
            local activeIdx = nil
            local inactiveIdx = nil
            for idx, isAct in ipairs(pattern) do
                local cid = 7700 + idx
                local blz = hm.newBlzChild(cid, isAct, { val = 10, maxV = 20, durText = "10" })
                blzList[idx] = blz
                spellEntries[idx] = {
                    id = 320000 + idx, spellID = 320000 + idx, name = "Sib" .. idx,
                    type = "spell", kind = "aura", isAura = true, viewerType = "trackedBar",
                    cooldownID = cid, _blzFrame = blz,
                }
                if isAct and not activeIdx then activeIdx = idx end
                if not isAct and not inactiveIdx then inactiveIdx = idx end
            end
            hm.env.BuffBarCooldownViewer = {
                itemFramePool = {
                    EnumerateActive = function()
                        local i = 0
                        return function() i = i + 1; return blzList[i] end
                    end,
                },
            }
            hm.bars:BuildBarsFromOwned(cm, spellEntries)
            hm.bars:LayoutBars(cm, { enabled = true, barWidth = 215, barHeight = 25, spacing = 2,
                inactiveMode = "always", iconDisplayMode = "always", borderSize = 0 })
            assert(hm.mirrorFrame.shown == true,
                "active+inactive sibling mix must keep pairedMirrorFrame shown")
            local activeBar = hm.bars:GetActiveBars("trackedBar")[activeIdx]
            local setValCalls = 0
            local origSetVal = activeBar.StatusBar.SetValue
            activeBar.StatusBar.SetValue = function(self, ...)
                setValCalls = setValCalls + 1
                return origSetVal(self, ...)
            end
            for t = 1, 10 do
                blzList[activeIdx].val = 10 - t * 0.5
                hm.advanceTime(0.034)
                assert(hm.mirrorFrame.shown == true, "mirrorFrame must remain shown on tick " .. t)
                hm.mirrorFrame.scripts.OnUpdate(hm.mirrorFrame, 0.034)
            end
            assert(setValCalls == 10,
                "active sibling must receive all 10 mirror SetValue writes (got " .. setValCalls .. ")")
            -- Inactive sibling's RefreshName() must NOT park the running mirror!
            blzList[inactiveIdx].nameText = "RenamedInactive"
            blzList[inactiveIdx]:RefreshName()
            assert(hm.mirrorFrame.shown == true,
                "inactive sibling RefreshName must NOT park running mirror")
            hm.bars:ClearPool("trackedBar")
        end

        -- Lost active child with an inactive hooked sibling MUST still deactivate after 8 lookups and park!
        local hl = runBarRendererSuite(true)
        local cl = hl.makeFrame()
        local blzLost = hl.newBlzChild(7751, true, { val = 10, maxV = 20, durText = "10" })
        local blzIdle = hl.newBlzChild(7752, false)
        local lPool = { blzLost, blzIdle }
        hl.env.BuffBarCooldownViewer = {
            itemFramePool = {
                EnumerateActive = function()
                    local i = 0
                    return function() i = i + 1; return lPool[i] end
                end,
            },
        }
        hl.bars:BuildBarsFromOwned(cl, {
            { id = 321001, spellID = 321001, name = "LostWithIdle", type = "spell", kind = "aura",
              isAura = true, viewerType = "trackedBar", cooldownID = 7751, _blzFrame = blzLost },
            { id = 321002, spellID = 321002, name = "IdleHooked", type = "spell", kind = "aura",
              isAura = true, viewerType = "trackedBar", cooldownID = 7752, _blzFrame = blzIdle },
        })
        hl.bars:LayoutBars(cl, { enabled = true, barWidth = 215, barHeight = 25, spacing = 2,
            inactiveMode = "always", iconDisplayMode = "always", borderSize = 0 })
        local lostBar = hl.bars:GetActiveBars("trackedBar")[1]
        blzLost.cooldownID = nil
        lPool = { blzIdle }
        for _ = 1, 20 do
            hl.advanceTime(0.26)
            if hl.mirrorFrame.shown then
                hl.mirrorFrame.scripts.OnUpdate(hl.mirrorFrame, 0.26)
            end
        end
        assert(lostBar._active == false and hl.mirrorFrame.shown == false,
            "lost active child with inactive sibling must deactivate after 8 lookups and park mirror")
        hl.bars:ClearPool("trackedBar")
    end
    pass("2.12 multi-bar active+inactive sibling mirror writes, RefreshName, and lost-child deactivation verified")

    -- 2.13 Aura traffic retry cap, UpdateOwnedBars recovery budget reset, cubic cooldownID clear O(N),
    --      throw safety (no suppress-depth wedge), EditMode active->inactive, & secret-guard source order!
    do
        -- (a) 100 player + 100 target aura events during lost child MUST expire after 8 scans and park!
        for _, kind in ipairs({ "player", "target" }) do
            local ha = runBarRendererSuite(true)
            local ca = ha.makeFrame()
            local blzA = ha.newBlzChild(7801, true, { val = 10, maxV = 20, durText = "10" })
            local poolA = { blzA }
            local scansA = 0
            ha.env.BuffBarCooldownViewer = {
                itemFramePool = {
                    EnumerateActive = function()
                        scansA = scansA + 1
                        local i = 0
                        return function() i = i + 1; return poolA[i] end
                    end,
                },
            }
            ha.bars:BuildBarsFromOwned(ca, {
                { id = 322001, spellID = 322001, name = "LostAuraSpam", type = "spell", kind = "aura",
                  isAura = true, viewerType = "trackedBar", cooldownID = 7801, _blzFrame = blzA },
            })
            ha.bars:LayoutBars(ca, { enabled = true, barWidth = 215, barHeight = 25, spacing = 2,
                inactiveMode = "always", iconDisplayMode = "always", borderSize = 0 })
            local barA = ha.bars:GetActiveBars("trackedBar")[1]
            blzA.cooldownID = nil
            poolA = {}
            ha.advanceTime(0.05)
            ha.mirrorFrame.scripts.OnUpdate(ha.mirrorFrame, 0.05)
            scansA = 0
            for _ = 1, 100 do
                ha.advanceTime(0.05) -- spaced 50ms apart across 5 seconds!
                if kind == "player" then
                    for _, cb in ipairs(ha.auraSubscribers.player or {}) do cb("player") end
                else
                    ha.nonPlayerWakeFrame.scripts.OnEvent(ha.nonPlayerWakeFrame, "UNIT_AURA", "target")
                end
            end
            assert(barA._active == false and ha.mirrorFrame.shown == false and scansA <= 8,
                kind .. " aura storm (50ms spaced) during lost child must cap retries/scans<=8 and park (active="
                    .. tostring(barA._active) .. " shown=" .. tostring(ha.mirrorFrame.shown)
                    .. " scans=" .. scansA .. ")")

            -- Recovery via UpdateOwnedBars MUST reset _blzResolveRetries to 0 so 1 future miss doesn't deactivate!
            blzA.cooldownID = 7801
            blzA.active = true
            poolA = { blzA }
            ha.advanceTime(0.30)
            ha.bars:BuildBarsFromOwned(ca, {
                { id = 322001, spellID = 322001, name = "LostAuraSpam", type = "spell", kind = "aura",
                  isAura = true, viewerType = "trackedBar", cooldownID = 7801, _blzFrame = blzA },
            })
            assert(barA._active == true and (barA._blzResolveRetries or 0) == 0,
                "recovery rebuild must reset _blzResolveRetries to 0 (got "
                    .. tostring(barA._blzResolveRetries) .. ")")
            blzA.cooldownID = nil
            poolA = {}
            ha.advanceTime(0.30)
            ha.mirrorFrame.scripts.OnUpdate(ha.mirrorFrame, 0.30)
            assert(barA._active == true and barA._blzResolveRetries == 1,
                "single miss after recovery must not immediately deactivate")
            ha.bars:ClearPool("trackedBar")
        end

        -- (a2) R5 (Astra R4 P1 #1): 39 lost children + 1 active sibling across 300 mirror ticks
        --      must exhaust lost children after <= 8 scans each and do ZERO further scans/visits!
        do
            local h39 = runBarRendererSuite(true)
            local c39 = h39.makeFrame()
            local blzLive = h39.newBlzChild(8100, true, { val = 10, maxV = 20, durText = "10" })
            local pool39 = { blzLive }
            local scans39, visits39 = 0, 0
            local entries39 = {
                { id = 330000, spellID = 330000, name = "Live", type = "spell", kind = "aura",
                  isAura = true, viewerType = "trackedBar", cooldownID = 8100, _blzFrame = blzLive },
            }
            for idx = 1, 39 do
                local lost = h39.newBlzChild(8100 + idx, false)
                entries39[#entries39 + 1] = {
                    id = 330000 + idx, spellID = 330000 + idx, name = "Lost" .. idx,
                    type = "spell", kind = "aura", isAura = true, viewerType = "trackedBar",
                    cooldownID = 8100 + idx, _blzFrame = lost,
                }
                lost.cooldownID = nil -- lost from pool immediately!
            end
            h39.env.BuffBarCooldownViewer = {
                itemFramePool = {
                    EnumerateActive = function()
                        scans39 = scans39 + 1
                        local i = 0
                        return function()
                            i = i + 1
                            if pool39[i] then visits39 = visits39 + 1 end
                            return pool39[i]
                        end
                    end,
                },
            }
            h39.bars:BuildBarsFromOwned(c39, entries39)
            h39.bars:LayoutBars(c39, { enabled = true, barWidth = 215, barHeight = 25, spacing = 2,
                inactiveMode = "always", iconDisplayMode = "always", borderSize = 0 })
            scans39, visits39 = 0, 0
            for _ = 1, 300 do
                h39.advanceTime(0.05)
                h39.mirrorFrame.scripts.OnUpdate(h39.mirrorFrame, 0.05)
            end
            assert(scans39 <= 39 * 8 and visits39 <= 39 * 8,
                "39 lost bars + 1 active bar over 300 ticks must stop scanning once exhausted (scans="
                    .. scans39 .. " visits=" .. visits39 .. ")")
            h39.bars:ClearPool("trackedBar")
        end

        -- (b) 40 bars sequentially clearing cooldownID = nil + RefreshData() stays O(N) in BOTH scans AND child visits!
        --     Also verifies reverse-index dispatch catches a single bar clearing cooldownID=nil without scanning all 40!
        local hc = runBarRendererSuite(true)
        local cc = hc.makeFrame()
        local blz40 = {}
        local entries40 = {}
        local scans40, visits40 = 0, 0
        for idx = 1, 40 do
            local cid = 7900 + idx
            blz40[idx] = hc.newBlzChild(cid, true, { val = 10, maxV = 20, durText = "10" })
            entries40[idx] = {
                id = 323000 + idx, spellID = 323000 + idx, name = "Clear" .. idx,
                type = "spell", kind = "aura", isAura = true, viewerType = "trackedBar",
                cooldownID = cid, _blzFrame = blz40[idx],
            }
        end
        hc.env.BuffBarCooldownViewer = {
            itemFramePool = {
                EnumerateActive = function()
                    scans40 = scans40 + 1
                    local i = 0
                    return function()
                        i = i + 1
                        if blz40[i] then visits40 = visits40 + 1 end
                        return blz40[i]
                    end
                end,
            },
        }
        hc.bars:BuildBarsFromOwned(cc, entries40)
        hc.bars:LayoutBars(cc, { enabled = true, barWidth = 215, barHeight = 25, spacing = 2,
            inactiveMode = "always", iconDisplayMode = "always", borderSize = 0 })
        -- Single bar reverse-index dispatch check (Opus R4 #3): clearing blz40[1].cooldownID = nil
        -- must update ONLY bar 1 (1 scan, not 0 — proves reverse-index dispatched bar 1 even with cooldownID==nil!)
        scans40, visits40 = 0, 0
        blz40[1].cooldownID = nil
        blz40[1]:RefreshData()
        assert(scans40 == 1,
            "reverse-index dispatch must find bar 1 on cooldownID=nil RefreshData (scans=" .. scans40 .. ")")
        for idx = 2, 40 do
            blz40[idx].cooldownID = nil
            blz40[idx]:RefreshData()
        end
        assert(scans40 == 1 and visits40 == 40,
            "sequential cooldownID clearing across 40 bars must scale O(N): 1 scan, 40 visits (scans="
                .. scans40 .. " visits=" .. visits40 .. ")")
        hc.bars:ClearPool("trackedBar")

        -- (c) Throwing GetValue during activation MUST NOT commit _active=true (Astra R4 P1 #2),
        --     AND throwing SetText MUST NOT cache the failed text!
        local ht = runBarRendererSuite(true)
        local ct = ht.makeFrame()
        local blzT = ht.newBlzChild(7851, false, { val = 10, maxV = 20, durText = "10", nameText = "InitName" })
        ht.env.BuffBarCooldownViewer = {
            itemFramePool = {
                EnumerateActive = function()
                    local i = 0
                    local l = { blzT }
                    return function() i = i + 1; return l[i] end
                end,
            },
        }
        ht.bars:BuildBarsFromOwned(ct, {
            { id = 324001, spellID = 324001, name = "ThrowBar", type = "spell", kind = "aura",
              isAura = true, viewerType = "trackedBar", cooldownID = 7851, _blzFrame = blzT },
        })
        ht.bars:LayoutBars(ct, { enabled = true, barWidth = 215, barHeight = 25, spacing = 2,
            inactiveMode = "hide", iconDisplayMode = "active", borderSize = 0 })
        local barT = ht.bars:GetActiveBars("trackedBar")[1]
        local origGetValT = blzT.Bar.GetValue
        blzT.Bar.GetValue = function() error("injected activation GetValue error") end
        blzT.active = true
        pcall(blzT.OnActiveStateChanged, blzT)
        assert(barT._active == false,
            "activation error in GetValue must NOT commit bar._active=true")
        blzT.Bar.GetValue = origGetValT
        blzT:RefreshName()
        ht.layoutCoalesceFrame.scripts.OnUpdate(ht.layoutCoalesceFrame, 0.016)
        assert(barT._active == true and barT.shown == true,
            "bar must recover, activate, and show once GetValue stops throwing")
        -- Failed SetText must NOT poison _lastNameText cache!
        local origSetTextT = barT.NameText.SetText
        local lastWrittenName
        barT.NameText.SetText = function() error("injected SetText failure") end
        blzT.nameText = "RecoveredName"
        pcall(blzT.RefreshName, blzT)
        barT.NameText.SetText = function(self, txt)
            lastWrittenName = txt
            return origSetTextT(self, txt)
        end
        blzT:RefreshName()
        assert(lastWrittenName == "RecoveredName",
            "failed SetText must not poison _lastNameText cache (got " .. tostring(lastWrittenName) .. ")")
        -- Throwing GetValue during mirror tick still keeps ClearPool clean!
        blzT.Bar.GetValue = function() error("injected GetValue error") end
        ht.advanceTime(0.05)
        pcall(ht.mirrorFrame.scripts.OnUpdate, ht.mirrorFrame, 0.05)
        ht.bars:ClearPool("trackedBar")
        assert(ht.mirrorFrame.shown == false,
            "throwing GetValue on mirror tick must NOT wedge RefreshPairedMirrorRunState after ClearPool")

        -- (f) R5 (Astra R4 P2 #5): Departing inactive child discovering another inactive replacement child
        --     MUST sync the replacement child's name & icon onto the visible bar while staying parked!
        do
            local hrp = runBarRendererSuite(true)
            local crp = hrp.makeFrame()
            local blzOld = hrp.newBlzChild(8201, false, { nameText = "OldInactive", iconTex = 401 })
            local blzNew = hrp.newBlzChild(8201, false, { nameText = "NewInactive", iconTex = 402 })
            local poolRP = { blzOld }
            hrp.env.BuffBarCooldownViewer = {
                itemFramePool = {
                    EnumerateActive = function()
                        local i = 0
                        return function() i = i + 1; return poolRP[i] end
                    end,
                },
            }
            hrp.bars:BuildBarsFromOwned(crp, {
                { id = 331001, spellID = 331001, name = "OldInactive", type = "spell", kind = "aura",
                  isAura = true, viewerType = "trackedBar", cooldownID = 8201, _blzFrame = blzOld },
            })
            hrp.bars:LayoutBars(crp, { enabled = true, barWidth = 215, barHeight = 25, spacing = 2,
                inactiveMode = "always", iconDisplayMode = "always", borderSize = 0 })
            local barRP = hrp.bars:GetActiveBars("trackedBar")[1]
            local _, lastRP = hrp.instrumentBar(barRP)
            -- Swap pool to inactive replacement blzNew and clear cooldownID on departing blzOld
            poolRP = { blzNew }
            blzOld.cooldownID = nil
            blzOld:RefreshData()
            assert(barRP._active == false and hrp.mirrorFrame.shown == false
                and lastRP.name == "NewInactive" and lastRP.icon == 402,
                "inactive replacement child must sync new name/icon while staying parked (name="
                    .. tostring(lastRP.name) .. " icon=" .. tostring(lastRP.icon) .. ")")
            hrp.bars:ClearPool("trackedBar")
        end

        -- (g) R6 (Astra R5 P1 #2): Error recovery during 8th lost-child reset AND activation runtime-store failure!
        do
            -- (g1) One-shot DurationText:SetText throw on 8th lost-child reset must NOT park mirror or desync bar!
            local hl = runBarRendererSuite(true)
            local cl = hl.makeFrame()
            local blzLost = hl.newBlzChild(8301, true, { val = 10, maxV = 20, durText = "10", nameText = "LostAct" })
            local lostPool = { blzLost }
            hl.env.BuffBarCooldownViewer = {
                itemFramePool = {
                    EnumerateActive = function()
                        local i = 0
                        return function() i = i + 1; return lostPool[i] end
                    end,
                },
            }
            hl.bars:BuildBarsFromOwned(cl, {
                { id = 332001, spellID = 332001, name = "LostAct", type = "spell", kind = "aura",
                  isAura = true, viewerType = "trackedBar", cooldownID = 8301, _blzFrame = blzLost },
            })
            hl.bars:LayoutBars(cl, { enabled = true, barWidth = 215, barHeight = 25, spacing = 2,
                inactiveMode = "hide", iconDisplayMode = "active", borderSize = 0 })
            local barL = hl.bars:GetActiveBars("trackedBar")[1]
            assert(barL._active == true and barL.shown == true)
            -- Drop native child from pool and trigger 7 misses first
            lostPool = {}
            blzLost.cooldownID = nil
            for _ = 1, 7 do
                hl.advanceTime(0.30)
                hl.mirrorFrame.scripts.OnUpdate(hl.mirrorFrame, 0.30)
            end
            assert(barL._blzResolveRetries == 7 and barL._active == true)
            -- Inject one-shot SetText throw during the 8th miss reset!
            local origDurSetTextL = barL.DurationText.SetText
            local threwOnce = false
            barL.DurationText.SetText = function(self, txt)
                if not threwOnce then
                    threwOnce = true
                    error("one-shot 8th-miss SetText failure")
                end
                return origDurSetTextL(self, txt)
            end
            hl.advanceTime(0.30)
            local ok8 = pcall(hl.mirrorFrame.scripts.OnUpdate, hl.mirrorFrame, 0.30)
            barL.DurationText.SetText = origDurSetTextL
            assert(not ok8 and threwOnce and barL._active == true and hl.mirrorFrame.shown == true,
                "one-shot reset failure on 8th miss must keep bar._active=true and mirror unparked for retry")
            -- Next tick MUST retry, complete deactivation, hide bar, and park mirror!
            hl.advanceTime(0.30)
            hl.mirrorFrame.scripts.OnUpdate(hl.mirrorFrame, 0.30)
            assert(barL._active == false and barL.shown == false and hl.mirrorFrame.shown == false,
                "next tick after 8th-miss reset error must deactivate bar, hide it, and park mirror")
            hl.bars:ClearPool("trackedBar")

            -- (g2) One-shot CDMRuntimeStore.SetBarState throw during activation must keep bar retryable!
            local ha = runBarRendererSuite(true)
            local ca = ha.makeFrame()
            local blzAct = ha.newBlzChild(8302, false, { val = 10, maxV = 20, durText = "10", nameText = "StoreFail" })
            ha.env.BuffBarCooldownViewer = {
                itemFramePool = {
                    EnumerateActive = function()
                        local i = 0
                        local l = { blzAct }
                        return function() i = i + 1; return l[i] end
                    end,
                },
            }
            local storeShouldThrow = false
            ha.ns.CDMRuntimeStore = {
                SetBarState = function()
                    if storeShouldThrow then error("one-shot runtime store error") end
                end,
            }
            ha.bars:BuildBarsFromOwned(ca, {
                { id = 332002, spellID = 332002, name = "StoreFail", type = "spell", kind = "aura",
                  isAura = true, viewerType = "trackedBar", cooldownID = 8302, _blzFrame = blzAct },
            })
            ha.bars:LayoutBars(ca, { enabled = true, barWidth = 215, barHeight = 25, spacing = 2,
                inactiveMode = "hide", iconDisplayMode = "active", borderSize = 0 })
            local barA = ha.bars:GetActiveBars("trackedBar")[1]
            assert(barA._active == false and barA.shown == false)
            storeShouldThrow = true
            blzAct.active = true
            local okStore = pcall(blzAct.OnActiveStateChanged, blzAct)
            storeShouldThrow = false
            assert(not okStore and barA._active == false,
                "runtime store error during activation must NOT commit bar._active=true before layout invalidation")
            ha.firePlayerAura()
            ha.layoutCoalesceFrame.scripts.OnUpdate(ha.layoutCoalesceFrame, 0.016)
            assert(barA._active == true and barA.shown == true,
                "next aura after one-shot runtime store failure must activate and show bar")
            ha.bars:ClearPool("trackedBar")
        end

        -- (h) R6 (Astra R5 P2 #4): 1 active + 39 hidden inactive bars over 300 ticks -> 0 inactive name/icon reads;
        --     39 parked inactive bars with secret name/icon over 100 unrelated player auras -> 0 secret writes!
        do
            local hi = runBarRendererSuite(true)
            local ci = hi.makeFrame()
            local blzList = {}
            local entList = {}
            local inactiveNameReads, inactiveIconReads = 0, 0
            local secNameI = makeSecret("secInactiveName")
            local secIconI = makeSecret("secInactiveIcon")
            for idx = 1, 40 do
                local cid = 8400 + idx
                local isFirst = (idx == 1)
                local b = hi.newBlzChild(cid, isFirst, {
                    val = 10, maxV = 20, durText = "10",
                    nameText = isFirst and "ActiveOne" or secNameI,
                    iconTex = isFirst and 501 or secIconI,
                })
                if not isFirst then
                    local origGetName = b.Bar.Name.GetText
                    b.Bar.Name.GetText = function(self)
                        inactiveNameReads = inactiveNameReads + 1
                        return origGetName(self)
                    end
                    local origGetTex = b.Icon.Icon.GetTexture
                    b.Icon.Icon.GetTexture = function(self)
                        inactiveIconReads = inactiveIconReads + 1
                        return origGetTex(self)
                    end
                end
                blzList[idx] = b
                entList[idx] = {
                    id = 333000 + idx, spellID = 333000 + idx, name = "Bar" .. idx,
                    type = "spell", kind = "aura", isAura = true, viewerType = "trackedBar",
                    cooldownID = cid, _blzFrame = b,
                }
            end
            hi.env.BuffBarCooldownViewer = {
                itemFramePool = {
                    EnumerateActive = function()
                        local i = 0
                        return function() i = i + 1; return blzList[i] end
                    end,
                },
            }
            hi.bars:BuildBarsFromOwned(ci, entList)
            hi.bars:LayoutBars(ci, { enabled = true, barWidth = 215, barHeight = 25, spacing = 2,
                inactiveMode = "hide", iconDisplayMode = "active", borderSize = 0 })
            local activeBarsI = hi.bars:GetActiveBars("trackedBar")
            local inactiveNameWrites, inactiveIconWrites = 0, 0
            local lastWrittenName, lastWrittenIcon
            local failNextNameWrite, failNextIconWrite = false, false
            for idx = 2, 40 do
                local bar = activeBarsI[idx]
                local oSetN = bar.NameText.SetText
                bar.NameText.SetText = function(self, v)
                    if idx == 2 and failNextNameWrite then
                        failNextNameWrite = false
                        error("transient secret name write error")
                    end
                    inactiveNameWrites = inactiveNameWrites + 1
                    if idx == 2 then lastWrittenName = v end
                    return oSetN(self, v)
                end
                local oSetI = bar.IconTexture.SetTexture
                bar.IconTexture.SetTexture = function(self, v)
                    if idx == 2 and failNextIconWrite then
                        failNextIconWrite = false
                        error("transient secret icon write error")
                    end
                    inactiveIconWrites = inactiveIconWrites + 1
                    if idx == 2 then lastWrittenIcon = v end
                    return oSetI(self, v)
                end
            end
            -- 300 ticks while bar 1 is active and bars 2..40 are hidden inactive -> 0 inactive reads!
            inactiveNameReads, inactiveIconReads = 0, 0
            for _ = 1, 300 do
                hi.advanceTime(0.05)
                hi.mirrorFrame.scripts.OnUpdate(hi.mirrorFrame, 0.05)
            end
            assert(inactiveNameReads == 0 and inactiveIconReads == 0,
                "300 active ticks must perform 0 name/icon reads on 39 synced inactive bars (reads="
                    .. inactiveNameReads .. "/" .. inactiveIconReads .. ")")
            -- Park bar 1 too, then fire 100 unrelated player auras -> 0 secret writes on inactive bars!
            blzList[1].active = false
            blzList[1]:OnActiveStateChanged()
            assert(hi.mirrorFrame.shown == false, "all bars inactive must park mirror")
            inactiveNameWrites, inactiveIconWrites = 0, 0
            for _ = 1, 100 do
                hi.firePlayerAura()
            end
            assert(inactiveNameWrites == 0 and inactiveIconWrites == 0,
                "100 unrelated player auras while parked must perform 0 secret name/icon writes on inactive bars (writes="
                    .. inactiveNameWrites .. "/" .. inactiveIconWrites .. ")")
            -- Hidden inactive bar skips RefreshName while hidden; once shown via inactiveMode="always",
            -- LayoutBars syncs invalidated bar once; plain RefreshName syncs immediately while unchanged
            -- secret RefreshName on an already-synced visible inactive bar performs 0 redundant writes!
            blzList[2]:RefreshName()
            assert(inactiveNameWrites == 0,
                "hidden inactive bar skips RefreshName writes until visible or active (writes=" .. inactiveNameWrites .. ")")
            hi.bars:LayoutBars(ci, { enabled = true, barWidth = 215, barHeight = 25, spacing = 2,
                inactiveMode = "always", iconDisplayMode = "always", borderSize = 0 })
            assert(inactiveNameWrites >= 1,
                "LayoutBars showing previously invalidated inactive bar must sync its secret name (writes=" .. inactiveNameWrites .. ")")
            inactiveNameWrites = 0
            blzList[2]:RefreshName()
            assert(inactiveNameWrites == 0,
                "unchanged secret RefreshName on already-synced visible inactive bar must do 0 redundant writes (writes=" .. inactiveNameWrites .. ")")
            blzList[2].nameText = "PlainUpdatedSpell"
            blzList[2].iconTex = 999111
            blzList[2]:RefreshName()
            blzList[2]:RefreshSpellTexture()
            assert(inactiveNameWrites == 1,
                "plain changed RefreshName on visible inactive bar must sync immediately (writes=" .. inactiveNameWrites .. ")")
            -- R13/R14 (Astra R12 P2 #2, Astra R13 P2 #2 + Standards P2, Opus R13 Nit #3):
            --   (a) Failed one-shot secret write on plain->secret MUST NOT commit CACHE_UNSET so next update retries!
            --   (b) Once succeeded, commits exact secret payload, clears dirty flags, and suppresses 200 redundant calls!
            inactiveNameWrites, inactiveIconWrites = 0, 0
            lastWrittenName, lastWrittenIcon = nil, nil
            local secP2SName = makeSecret("PlainToSecretName")
            local secP2SIcon = makeSecret("PlainToSecretIcon")
            blzList[2].nameText = secP2SName
            blzList[2].iconTex = secP2SIcon
            failNextNameWrite, failNextIconWrite = true, true
            pcall(blzList[2].RefreshName, blzList[2])
            pcall(blzList[2].RefreshSpellTexture, blzList[2])
            assert(inactiveNameWrites == 0 and inactiveIconWrites == 0,
                "precondition: one-shot secret setter failures prevented initial write")
            for _ = 1, 100 do
                blzList[2]:RefreshData()
                blzList[2]:RefreshName()
                blzList[2]:RefreshSpellTexture()
            end
            for _ = 1, 100 do
                hi.bars:UpdateOwnedBarAura(activeBarsI[2])
            end
            assert(inactiveNameWrites == 1 and inactiveIconWrites == 1
                and rawequal(lastWrittenName, secP2SName) and rawequal(lastWrittenIcon, secP2SIcon),
                ("Astra R13 P2 #2: failed plain->secret must retry, write exact secret payload once, then suppress 200 calls (got %d/%d)"):format(
                    inactiveNameWrites, inactiveIconWrites))
            -- Also verify dirty flags clear immediately on the 1st successful plain->secret write (Opus R13/R14 Nit #1):
            blzList[2].nameText = "ResetPlainBeforeSecretCheck"
            blzList[2].iconTex = 999222
            blzList[2]:RefreshName()
            blzList[2]:RefreshSpellTexture()
            activeBarsI[2]._mirrorNameDirty = true
            activeBarsI[2]._mirrorIconDirty = true
            blzList[2].nameText = secP2SName
            blzList[2].iconTex = secP2SIcon
            blzList[2]:RefreshName()
            blzList[2]:RefreshSpellTexture()
            assert(activeBarsI[2]._mirrorNameDirty == nil and activeBarsI[2]._mirrorIconDirty == nil,
                "Opus R14 Nit #1: one-time plain->secret forward on inactive bar must clear pre-set dirty flags")
            -- Opus R13 Nit #3 + Astra R14 Standards: ACTIVE bar transitioning plain->secret on RefreshData MUST stay
            -- strictly on 30 Hz cadence, flush the EXACT secret payloads, AND commit cache AFTER setter succeeds!
            local bar1 = activeBarsI[1]
            local b1NameWrites, b1IconWrites = 0, 0
            local lastB1Name, lastB1Icon
            local failB1Name, failB1Icon = false, false
            local oB1SetN = bar1.NameText.SetText
            bar1.NameText.SetText = function(self, v)
                if failB1Name then failB1Name = false; error("active one-shot SetText failure") end
                b1NameWrites = b1NameWrites + 1
                lastB1Name = v
                return oB1SetN(self, v)
            end
            local oB1SetI = bar1.IconTexture.SetTexture
            bar1.IconTexture.SetTexture = function(self, v)
                if failB1Icon then failB1Icon = false; error("active one-shot SetTexture failure") end
                b1IconWrites = b1IconWrites + 1
                lastB1Icon = v
                return oB1SetI(self, v)
            end
            blzList[1].active = true
            blzList[1].nameText = "ActivePlainBeforeSecret"
            blzList[1].iconTex = 555001
            blzList[1]:OnActiveStateChanged()
            b1NameWrites, b1IconWrites = 0, 0
            lastB1Name, lastB1Icon = nil, nil
            local secActiveName = makeSecret("ActiveSecretName")
            local secActiveIcon = makeSecret("ActiveSecretIcon")
            blzList[1].nameText = secActiveName
            blzList[1].iconTex = secActiveIcon
            blzList[1]:RefreshData()
            assert(b1NameWrites == 0 and b1IconWrites == 0,
                ("Opus R13 Nit #3: active bar plain->secret on RefreshData must defer to 30 Hz cadence (got %d/%d)"):format(
                    b1NameWrites, b1IconWrites))
            hi.advanceTime(0.05)
            hi.mirrorFrame.scripts.OnUpdate(hi.mirrorFrame, 0.05)
            assert(b1NameWrites == 1 and b1IconWrites == 1
                and rawequal(lastB1Name, secActiveName) and rawequal(lastB1Icon, secActiveIcon),
                ("Astra R14 Standards: active bar 30 Hz cadence tick must flush exact deferred secret payloads once (got %d/%d)"):format(
                    b1NameWrites, b1IconWrites))
            -- Active setter cache ordering: failed SetText / SetTexture during MirrorPairedBarIdentity must NOT
            -- prematurely commit _lastNameText / _lastIconTex, so next 30 Hz tick retries and writes!
            blzList[1].nameText = "ActivePlainBase"
            blzList[1].iconTex = 555002
            hi.advanceTime(0.05)
            hi.mirrorFrame.scripts.OnUpdate(hi.mirrorFrame, 0.05)
            assert(bar1._lastNameText == "ActivePlainBase" and bar1._lastIconTex == 555002,
                "precondition: active bar settled on ActivePlainBase / 555002")
            b1NameWrites, b1IconWrites = 0, 0
            blzList[1].nameText = "ActivePlainRetry"
            blzList[1].iconTex = 555003
            failB1Name = true
            hi.advanceTime(0.05)
            pcall(hi.mirrorFrame.scripts.OnUpdate, hi.mirrorFrame, 0.05)
            assert(b1NameWrites == 0 and bar1._lastNameText == "ActivePlainBase",
                "Astra R14 Standards: failed active SetText must leave _lastNameText at previous value (got "
                    .. tostring(bar1._lastNameText) .. ")")
            failB1Icon = true
            hi.advanceTime(0.05)
            pcall(hi.mirrorFrame.scripts.OnUpdate, hi.mirrorFrame, 0.05)
            assert(b1NameWrites == 1 and bar1._lastNameText == "ActivePlainRetry"
                and b1IconWrites == 0 and bar1._lastIconTex == 555002,
                "Astra R14 Standards: retry writes name and failed active SetTexture must keep _lastIconTex at 555002 (got "
                    .. tostring(bar1._lastIconTex) .. ")")
            hi.advanceTime(0.05)
            hi.mirrorFrame.scripts.OnUpdate(hi.mirrorFrame, 0.05)
            assert(b1IconWrites == 1 and bar1._lastIconTex == 555003 and lastB1Icon == 555003,
                "Astra R14 Standards: next 30 Hz tick must retry failed active SetTexture and commit 555003")
            bar1.NameText.SetText = oB1SetN
            bar1.IconTexture.SetTexture = oB1SetI
            blzList[1].active = false
            blzList[1]:OnActiveStateChanged()
            -- R13 (Opus R12 M21): Direct UpdateOwnedBarAura (no RefreshName hook!) with plain change MUST write immediately!
            inactiveNameWrites = 0
            blzList[2].nameText = "DirectOwnedPlainUpdate"
            hi.bars:UpdateOwnedBarAura(activeBarsI[2])
            assert(inactiveNameWrites == 1,
                "Opus R12 M21: direct UpdateOwnedBarAura plain name change on synced visible inactive bar must write (got " .. inactiveNameWrites .. ")")
            -- R13 (Opus R12 M19): Unsynced visible inactive bar (_mirrorStaticSynced=nil) receiving UpdateOwnedBarAura
            -- with secret identity MUST write secret identity immediately!
            blzList[2].nameText = makeSecret("UnsyncedOwnedSecret")
            activeBarsI[2]._lastNameText = nil
            blzList[2]:RefreshName() -- brings _lastNameText back to CACHE_UNSET
            activeBarsI[2]._mirrorStaticSynced = nil
            inactiveNameWrites = 0
            hi.bars:UpdateOwnedBarAura(activeBarsI[2])
            assert(inactiveNameWrites == 1,
                "Opus R12 M19: unsynced visible inactive bar on UpdateOwnedBarAura must sync secret identity (got " .. inactiveNameWrites .. ")")
            -- R13 (Opus R12 M24): Non-deferred signal (SetCooldownID) on already-synced visible inactive bar
            -- with secret identity MUST force-sync secret identity immediately!
            inactiveNameWrites = 0
            blzList[2]:SetCooldownID(blzList[2].cooldownID)
            assert(inactiveNameWrites == 1,
                "Opus R12 M24: non-deferred SetCooldownID signal on visible inactive bar must force secret identity sync (got " .. inactiveNameWrites .. ")")
            -- R13 (Opus R12 M23): Child swap (blz2 <-> blz3, both already hooked) during RefreshData
            -- (deferSecretIdentity=true) on synced visible inactive bar MUST write secret identity immediately!
            blzList[2].cooldownID = 8403
            blzList[3].cooldownID = 8402
            blzList[3].nameText = makeSecret("SwappedSecretName")
            blzList[3].iconTex = makeSecret("SwappedSecretIcon")
            inactiveNameWrites, inactiveIconWrites = 0, 0
            blzList[3]:RefreshData()
            assert(inactiveNameWrites >= 1 and inactiveIconWrites >= 1,
                ("Opus R12 M23: child swap on RefreshData must force secret identity sync on visible inactive bar (got %d/%d)"):format(
                    inactiveNameWrites, inactiveIconWrites))
            hi.bars:ClearPool("trackedBar")
            assert(activeBarsI[2] == nil or activeBarsI[2]._layoutShown == nil,
                "ReleaseBar via ClearPool must reset _layoutShown to nil (M15)")
        end

        -- (h2) R7 (Opus R6 Blocker #2 & Astra R6 P2 #4, M9): Hidden inactive bar identity changes
        --      must invalidate _mirrorStaticSynced without reading while hidden, then sync immediately
        --      when LayoutBars transitions the bar back to visible!
        do
            local hst = runBarRendererSuite(true)
            local cst = hst.makeFrame()
            local blzST = hst.newBlzChild(8451, false, { nameText = "OldName", iconTex = 701 })
            local nameReadsST, iconReadsST = 0, 0
            local origGetN = blzST.Bar.Name.GetText
            blzST.Bar.Name.GetText = function(self)
                nameReadsST = nameReadsST + 1
                return origGetN(self)
            end
            local origGetI = blzST.Icon.Icon.GetTexture
            blzST.Icon.Icon.GetTexture = function(self)
                iconReadsST = iconReadsST + 1
                return origGetI(self)
            end
            hst.env.BuffBarCooldownViewer = {
                itemFramePool = {
                    EnumerateActive = function()
                        local i = 0
                        local l = { blzST }
                        return function() i = i + 1; return l[i] end
                    end,
                },
            }
            hst.bars:BuildBarsFromOwned(cst, {
                { id = 333501, spellID = 333501, name = "OldName", type = "spell", kind = "aura",
                  isAura = true, viewerType = "trackedBar", cooldownID = 8451, _blzFrame = blzST },
            })
            local barST = hst.bars:GetActiveBars("trackedBar")[1]
            local lastNameST, lastIconST
            local origSetNameST = barST.NameText.SetText
            barST.NameText.SetText = function(self, v)
                lastNameST = v
                return origSetNameST(self, v)
            end
            local origSetIconST = barST.IconTexture.SetTexture
            barST.IconTexture.SetTexture = function(self, v)
                lastIconST = v
                return origSetIconST(self, v)
            end
            -- Step 1: Visible inactive synced to "OldName" / 701
            barST._mirrorStaticSynced = nil
            barST._lastNameText = nil
            barST._lastIconTex = nil
            hst.bars:LayoutBars(cst, { enabled = true, barWidth = 215, barHeight = 25, spacing = 2,
                inactiveMode = "always", iconDisplayMode = "always", borderSize = 0 })
            assert(lastNameST == "OldName" and lastIconST == 701,
                "precondition: visible inactive bar synced to OldName/701 (got "
                    .. tostring(lastNameST) .. "/" .. tostring(lastIconST) .. ")")
            -- Step 2: Hide via iconDisplayMode="active"
            hst.bars:LayoutBars(cst, { enabled = true, barWidth = 215, barHeight = 25, spacing = 2,
                inactiveMode = "hide", iconDisplayMode = "active", borderSize = 0 })
            assert(barST.shown == false)
            -- Step 3: While hidden, Blizzard child updates to "NewName" / 702 and fires hooks + auras (0 reads!)
            nameReadsST, iconReadsST = 0, 0
            blzST.nameText = "NewName"
            blzST.iconTex = 702
            blzST:RefreshName()
            blzST:RefreshSpellTexture()
            blzST:RefreshData()
            for _ = 1, 10 do hst.firePlayerAura() end
            assert(nameReadsST == 0 and iconReadsST == 0,
                "hidden inactive bar must perform 0 name/icon reads while hidden (reads="
                    .. nameReadsST .. "/" .. iconReadsST .. ")")
            -- Step 4: Show again via iconDisplayMode="always" -> LayoutBars ITSELF writes "NewName" / 702!
            hst.bars:LayoutBars(cst, { enabled = true, barWidth = 215, barHeight = 25, spacing = 2,
                inactiveMode = "always", iconDisplayMode = "always", borderSize = 0 })
            assert(lastNameST == "NewName" and lastIconST == 702,
                "showing previously hidden inactive bar must sync NewName/702 in LayoutBars (got "
                    .. tostring(lastNameST) .. "/" .. tostring(lastIconST) .. ")")
            hst.bars:ClearPool("trackedBar")
            assert(barST._layoutShown == nil, "ClearPool must reset bar._layoutShown to nil")
        end

        -- (h3) R7 (Astra R6 P1 #3 + Opus R6 double-layout): One-shot Show/Hide/SetPoint failure inside
        --      FlushDirtyPairedLayouts MUST preserve dirtyLayoutPools & keep coalescer shown for retry,
        --      AND UpdateOwnedBars must run LayoutBars ONCE (not twice) on activation!
        do
            local hf = runBarRendererSuite(true)
            local cf = hf.makeFrame()
            local blzF = hf.newBlzChild(8461, false, { val = 10, maxV = 20, durText = "10", nameText = "RetryBar" })
            hf.env.BuffBarCooldownViewer = {
                itemFramePool = {
                    EnumerateActive = function()
                        local i = 0
                        local l = { blzF }
                        return function() i = i + 1; return l[i] end
                    end,
                },
            }
            hf.bars:BuildBarsFromOwned(cf, {
                { id = 333601, spellID = 333601, name = "RetryBar", type = "spell", kind = "aura",
                  isAura = true, viewerType = "trackedBar", cooldownID = 8461, _blzFrame = blzF },
            })
            hf.bars:LayoutBars(cf, { enabled = true, barWidth = 215, barHeight = 25, spacing = 2,
                inactiveMode = "hide", iconDisplayMode = "active", borderSize = 0 })
            local barF = hf.bars:GetActiveBars("trackedBar")[1]
            -- Activate -> inject one-shot Show error during coalesced FlushDirtyPairedLayouts!
            local origShowF = barF.Show
            local threwShow = false
            barF.Show = function(self)
                if not threwShow then
                    threwShow = true
                    error("one-shot Show error")
                end
                return origShowF(self)
            end
            blzF.active = true
            blzF:OnActiveStateChanged()
            assert(hf.layoutCoalesceFrame.shown == true)
            local okFlushShow = pcall(hf.layoutCoalesceFrame.scripts.OnUpdate, hf.layoutCoalesceFrame, 0.016)
            barF.Show = origShowF
            assert(not okFlushShow and threwShow and barF.shown == false and hf.layoutCoalesceFrame.shown == true,
                "one-shot Show failure in FlushDirtyPairedLayouts must keep coalescer shown for retry")
            hf.layoutCoalesceFrame.scripts.OnUpdate(hf.layoutCoalesceFrame, 0.016)
            assert(barF.shown == true and hf.layoutCoalesceFrame.shown == false,
                "next coalescer tick must retry failed Show and hide coalescer once succeeded")
            -- Deactivate -> inject one-shot Hide error during coalesced FlushDirtyPairedLayouts!
            local origHideF = barF.Hide
            local threwHide = false
            barF.Hide = function(self)
                if not threwHide then
                    threwHide = true
                    error("one-shot Hide error")
                end
                return origHideF(self)
            end
            blzF.active = false
            blzF:OnActiveStateChanged()
            local okFlushHide = pcall(hf.layoutCoalesceFrame.scripts.OnUpdate, hf.layoutCoalesceFrame, 0.016)
            barF.Hide = origHideF
            assert(not okFlushHide and threwHide and barF.shown == true and hf.layoutCoalesceFrame.shown == true,
                "one-shot Hide failure in FlushDirtyPairedLayouts must keep coalescer shown for retry")
            hf.layoutCoalesceFrame.scripts.OnUpdate(hf.layoutCoalesceFrame, 0.016)
            assert(barF.shown == false and hf.layoutCoalesceFrame.shown == false,
                "next coalescer tick must retry failed Hide and hide coalescer once succeeded")
            -- Opus R6: UpdateOwnedBars on activation must invoke LayoutBars ONCE (not twice via leftover dirtyLayoutPools)!
            local layoutCallsUOB = 0
            local origLayoutF = hf.bars.LayoutBars
            hf.bars.LayoutBars = function(self, ...)
                layoutCallsUOB = layoutCallsUOB + 1
                return origLayoutF(self, ...)
            end
            blzF.active = true
            hf.bars:UpdateOwnedBars()
            hf.advanceTime(0.05)
            hf.mirrorFrame.scripts.OnUpdate(hf.mirrorFrame, 0.05)
            hf.bars.LayoutBars = origLayoutF
            assert(layoutCallsUOB == 1 and barF.shown == true,
                "UpdateOwnedBars activation must run LayoutBars ONCE (not twice; got " .. layoutCallsUOB .. ")")
            hf.bars:ClearPool("trackedBar")
        end

        -- (h4) R8 (Astra R7 P1 #2, P2 #1, P2 #2, P2 #3):
        --   (1) Failed SetPoint moving bar 2 into slot 1 MUST NOT commit _lastPosKey/_lastAnchor before SetPoint succeeds!
        --   (2) Direct UpdateOwnedBars Hide failure MUST arm coalescer so next-frame retry hides the inactive bar!
        --   (3) Nested Blizzard RefreshData() (RefreshSpellTexture + RefreshName + RefreshData) 20x across 60 frames
        --       with secret name/icon keeps fill writes strictly on cadence (~30, NOT 90) and secret identity <= 20 (NOT 60)!
        --   (4) 100 UpdateOwnedBars calls on a hidden inactive bar with secret name/icon produce 0 name/icon writes!
        do
            local h8 = runBarRendererSuite(true)
            local c8 = h8.makeFrame()
            local b1 = h8.newBlzChild(8601, true, { val = 10, maxV = 20, durText = "10", nameText = "Bar1", iconTex = 801 })
            local b2 = h8.newBlzChild(8602, true, { val = 12, maxV = 20, durText = "12", nameText = "Bar2", iconTex = 802 })
            h8.env.BuffBarCooldownViewer = {
                itemFramePool = {
                    EnumerateActive = function()
                        local i = 0
                        local l = { b1, b2 }
                        return function() i = i + 1; return l[i] end
                    end,
                },
            }
            h8.bars:BuildBarsFromOwned(c8, {
                { id = 334001, spellID = 334001, name = "Bar1", type = "spell", kind = "aura",
                  isAura = true, viewerType = "trackedBar", cooldownID = 8601, _blzFrame = b1 },
                { id = 334002, spellID = 334002, name = "Bar2", type = "spell", kind = "aura",
                  isAura = true, viewerType = "trackedBar", cooldownID = 8602, _blzFrame = b2 },
            })
            local cfg8 = { enabled = true, barWidth = 215, barHeight = 25, spacing = 2,
                inactiveMode = "hide", iconDisplayMode = "active", borderSize = 0 }
            h8.bars:LayoutBars(c8, cfg8)
            local bars8 = h8.bars:GetActiveBars("trackedBar")
            local bar1, bar2 = bars8[1], bars8[2]
            assert(bar1.shown == true and bar2.shown == true)

            -- (1) Astra R7 P1 #2: bar1 deactivates -> bar2 moves from slot 2 into slot 1 -> inject one-shot SetPoint fail!
            local origClear2, origSP2 = bar2.ClearAllPoints, bar2.SetPoint
            local threwSP2, bar2Anchored = false, true
            bar2.ClearAllPoints = function(self)
                bar2Anchored = false
                return origClear2(self)
            end
            bar2.SetPoint = function(self, ...)
                if not threwSP2 then
                    threwSP2 = true
                    error("one-shot SetPoint failure moving bar2 to slot 1")
                end
                bar2Anchored = true
                return origSP2(self, ...)
            end
            b1.active = false
            b1:OnActiveStateChanged()
            local okMove = pcall(h8.layoutCoalesceFrame.scripts.OnUpdate, h8.layoutCoalesceFrame, 0.016)
            assert(not okMove and threwSP2 and bar2Anchored == false and h8.layoutCoalesceFrame.shown == true,
                "failed SetPoint must leave bar2 unanchored with coalescer still shown")
            h8.layoutCoalesceFrame.scripts.OnUpdate(h8.layoutCoalesceFrame, 0.016)
            bar2.ClearAllPoints, bar2.SetPoint = origClear2, origSP2
            assert(bar2Anchored == true and h8.layoutCoalesceFrame.shown == false,
                "coalesced retry after failed SetPoint must re-anchor bar2 into slot 1")

            -- (2) Astra R7 P2 #1: direct UpdateOwnedBars one-shot Hide failure MUST keep coalescer armed for retry!
            local origHide2 = bar2.Hide
            local threwHide2 = false
            bar2.Hide = function(self)
                if not threwHide2 then
                    threwHide2 = true
                    error("one-shot direct UpdateOwnedBars Hide failure")
                end
                return origHide2(self)
            end
            b2.active = false
            local okDirectHide = pcall(h8.bars.UpdateOwnedBars, h8.bars)
            bar2.Hide = origHide2
            assert(not okDirectHide and threwHide2 and bar2.shown == true and h8.layoutCoalesceFrame.shown == true,
                "direct UpdateOwnedBars Hide failure must leave coalescer armed for retry")
            h8.layoutCoalesceFrame.scripts.OnUpdate(h8.layoutCoalesceFrame, 0.016)
            assert(bar2.shown == false and h8.layoutCoalesceFrame.shown == false,
                "next coalescer tick must hide stranded inactive bar after direct UpdateOwnedBars failure")

            -- (2b) Astra R14 P2 #1: Deactivating last active bar while a sibling's secret SetText throws inside
            --      UpdateOwnedBars() MUST already have armed pairedLayoutCoalesceFrame via MarkPoolDirtyForLayout
            --      so the deactivated bar drops from alpha 1.0 to inactiveAlpha (0.3) instead of stranding at 1.0!
            do
                local hs = runBarRendererSuite(true)
                local sCont = hs.makeFrame()
                local sb1 = hs.newBlzChild(8921, true, { val = 4, maxV = 10, durText = "4", nameText = "ActiveFirst", iconTex = 11101 })
                local sb2 = hs.newBlzChild(8922, false, { val = 0, maxV = 10, durText = "", nameText = "PlainSecond", iconTex = 11102 })
                hs.env.BuffBarCooldownViewer = {
                    itemFramePool = {
                        EnumerateActive = function()
                            local i = 0
                            local l = { sb1, sb2 }
                            return function() i = i + 1; return l[i] end
                        end,
                    },
                }
                hs.bars:BuildBarsFromOwned(sCont, {
                    { id = 338921, spellID = 338921, name = "ActiveFirst", type = "spell", kind = "aura",
                      isAura = true, viewerType = "trackedBar", cooldownID = 8921, _blzFrame = sb1 },
                    { id = 338922, spellID = 338922, name = "PlainSecond", type = "spell", kind = "aura",
                      isAura = true, viewerType = "trackedBar", cooldownID = 8922, _blzFrame = sb2 },
                })
                local sSettings = {
                    enabled = true, barWidth = 200, barHeight = 20, spacing = 2,
                    orientation = "horizontal", growUp = true,
                    inactiveMode = "fade", inactiveAlpha = 0.3, borderSize = 0,
                }
                hs.bars:LayoutBars(sCont, sSettings)
                local sPool = hs.bars:GetActiveBars("trackedBar")
                local sbar1, sbar2 = sPool[1], sPool[2]
                assert(sbar1._active == true and sbar1.alpha == 1 and sbar2._active == false and sbar2.shown == true,
                    "precondition: sbar1 active at alpha 1, sbar2 visible inactive")
                -- Deactivate sbar1 (the last active bar!) and force sbar2's plain->secret SetText to throw mid-loop!
                sb1.active = false
                sb2.nameText = makeSecret("ThrowingSiblingSecret")
                local origSibSetText = sbar2.NameText.SetText
                local sibThrew = false
                sbar2.NameText.SetText = function(self, v)
                    if not sibThrew then
                        sibThrew = true
                        error("sibling secret SetText failure")
                    end
                    return origSibSetText(self, v)
                end
                local okSib = pcall(hs.bars.UpdateOwnedBars, hs.bars)
                sbar2.NameText.SetText = origSibSetText
                assert(not okSib and sibThrew and hs.layoutCoalesceFrame.shown == true,
                    "Astra R14 P2 #1: deactivating last active bar before sibling SetText throws must arm layout coalescer")
                hs.layoutCoalesceFrame.scripts.OnUpdate(hs.layoutCoalesceFrame, 0.016)
                assert(sbar1.alpha == 0.3 and hs.layoutCoalesceFrame.shown == false,
                    ("Astra R14 P2 #1: coalesced flush must lower deactivated sbar1 alpha to 0.3 (got %s)"):format(
                        tostring(sbar1.alpha)))

                -- Astra R15 Standards (fallback pool scheduling when bar._barState == nil):
                sb1.active = true
                sb2.nameText = "PlainBeforeFallback"
                hs.bars:UpdateOwnedBars()
                hs.layoutCoalesceFrame.scripts.OnUpdate(hs.layoutCoalesceFrame, 0.016)
                assert(sbar1.alpha == 1 and hs.layoutCoalesceFrame.shown == false)
                local savedBarState = sbar1._barState
                sbar1._barState = nil
                sb1.active = false
                sb2.nameText = makeSecret("ThrowingFallbackSecret")
                sibThrew = false
                sbar2.NameText.SetText = function(self, v)
                    if not sibThrew then sibThrew = true; error("sibling secret SetText failure fallback") end
                    return origSibSetText(self, v)
                end
                local okSibFb = pcall(hs.bars.UpdateOwnedBars, hs.bars)
                sbar2.NameText.SetText = origSibSetText
                sbar1._barState = savedBarState
                assert(not okSibFb and sibThrew and hs.layoutCoalesceFrame.shown == true,
                    "Astra R15 Standards: MarkBarPoolDirtyForLayout nil-_barState fallback must arm layout coalescer")
                hs.layoutCoalesceFrame.scripts.OnUpdate(hs.layoutCoalesceFrame, 0.016)
                assert(sbar1.alpha == 0.3 and hs.layoutCoalesceFrame.shown == false,
                    "Astra R15 Standards: fallback pool coalesced flush must lower sbar1 alpha to 0.3")

                -- Opus R15 Nit #3 (W9): SetMinMaxValues plain (0, 10) -> secret -> original plain (0, 10) MUST re-write!
                sb1.active = true
                hs.bars:UpdateOwnedBars()
                hs.layoutCoalesceFrame.scripts.OnUpdate(hs.layoutCoalesceFrame, 0.016)
                local mmCalls = 0
                local origMM = sbar1.StatusBar.SetMinMaxValues
                sbar1.StatusBar.SetMinMaxValues = function(self, lo, hi)
                    mmCalls = mmCalls + 1
                    return origMM(self, lo, hi)
                end
                sb1.minV, sb1.maxV = 0, 10
                hs.advanceTime(0.05)
                hs.mirrorFrame.scripts.OnUpdate(hs.mirrorFrame, 0.05)
                mmCalls = 0
                sb1.minV, sb1.maxV = makeSecret("secMin"), makeSecret("secMax")
                hs.advanceTime(0.05)
                hs.mirrorFrame.scripts.OnUpdate(hs.mirrorFrame, 0.05)
                assert(mmCalls == 1, "secret min/max passthrough writes once")
                sb1.minV, sb1.maxV = 0, 10
                hs.advanceTime(0.05)
                hs.mirrorFrame.scripts.OnUpdate(hs.mirrorFrame, 0.05)
                assert(mmCalls == 2,
                    "Opus R15 Nit #3 (W9): returning from secret min/max to prior plain (0, 10) must re-write SetMinMaxValues (got "
                        .. mmCalls .. ")")
                -- Astra R16/R17 Standards: plain min + secret max ONLY must never cache secret in _lastMax,
                -- must keep re-writing on repeated identical secret payload, and must re-write on return to (0, 10)!
                mmCalls = 0
                local secMaxObj = makeSecret("secMaxOnly")
                sb1.minV, sb1.maxV = 0, secMaxObj
                hs.advanceTime(0.05)
                hs.mirrorFrame.scripts.OnUpdate(hs.mirrorFrame, 0.05)
                assert(mmCalls == 1 and sbar1._lastMax ~= secMaxObj,
                    "Astra R17: plain min + secret max must write once and never cache secret in _lastMax")
                -- Repeat identical secret max sentinel: must write again (kills removing max-secret guard!)
                hs.advanceTime(0.05)
                hs.mirrorFrame.scripts.OnUpdate(hs.mirrorFrame, 0.05)
                assert(mmCalls == 2,
                    "Astra R17: repeated identical secret max must re-write SetMinMaxValues (got " .. mmCalls .. ")")
                sb1.minV, sb1.maxV = 0, 10
                hs.advanceTime(0.05)
                hs.mirrorFrame.scripts.OnUpdate(hs.mirrorFrame, 0.05)
                sbar1.StatusBar.SetMinMaxValues = origMM
                assert(mmCalls == 3,
                    "Astra R16 Standards: returning from plain min + secret max to (0, 10) must re-write SetMinMaxValues (got "
                        .. mmCalls .. ")")
            end

            -- (4) Astra R7 P2 #3: 100 UpdateOwnedBars calls on hidden inactive bar with secret name/icon = 0 writes!
            b2.nameText = makeSecret("hiddenSecName")
            b2.iconTex = makeSecret("hiddenSecIcon")
            local hidNameW, hidIconW = 0, 0
            local origN2 = bar2.NameText.SetText
            bar2.NameText.SetText = function(self, v) hidNameW = hidNameW + 1; return origN2(self, v) end
            local origI2 = bar2.IconTexture.SetTexture
            bar2.IconTexture.SetTexture = function(self, v) hidIconW = hidIconW + 1; return origI2(self, v) end
            for _ = 1, 100 do
                h8.bars:UpdateOwnedBars()
            end
            assert(hidNameW == 0 and hidIconW == 0,
                "100 UpdateOwnedBars calls on hidden inactive bar must perform 0 secret identity writes (got "
                    .. hidNameW .. "/" .. hidIconW .. ")")

            -- (3) Astra R7 P2 #2: Nested Blizzard RefreshData() (RefreshSpellTexture + RefreshName + RefreshData)
            --     20 times across 60 frames (1.0s at 60fps) on active bar with secret name/icon!
            b2.active = true
            h8.bars:UpdateOwnedBars()
            assert(bar2.shown == true and bar2._active == true)
            -- Wire RefreshData to invoke RefreshSpellTexture & RefreshName just like CooldownViewer.lua:1668!
            local origRD = b2.RefreshData
            b2.RefreshData = function(self)
                self:RefreshSpellTexture()
                self:RefreshName()
                return origRD(self)
            end
            local fillW, secNameW, secIconW = 0, 0, 0
            local origSBVal = bar2.StatusBar.SetValue
            bar2.StatusBar.SetValue = function(self, ...) fillW = fillW + 1; return origSBVal(self, ...) end
            bar2.NameText.SetText = function(self, v) secNameW = secNameW + 1; return origN2(self, v) end
            bar2.IconTexture.SetTexture = function(self, v) secIconW = secIconW + 1; return origI2(self, v) end
            -- Burst of 3 nested RefreshData calls within a single frame must coalesce onto cadence (0 immediate secret writes)!
            b2:RefreshData()
            b2:RefreshData()
            b2:RefreshData()
            assert(fillW == 0 and secNameW == 0 and secIconW == 0,
                ("nested RefreshData burst must defer secret identity and fill onto cadence (got fill=%d name=%d icon=%d)"):format(
                    fillW, secNameW, secIconW))
            h8.advanceTime(0.04)
            h8.mirrorFrame.scripts.OnUpdate(h8.mirrorFrame, 0.04)
            assert(fillW == 1 and secNameW == 1 and secIconW == 1,
                ("single cadence tick after 3 nested RefreshData bursts must flush once (got fill=%d name=%d icon=%d)"):format(
                    fillW, secNameW, secIconW))
            fillW, secNameW, secIconW = 0, 0, 0
            for frame = 1, 60 do
                if frame % 3 == 0 then
                    b2:RefreshData()
                end
                h8.advanceTime(1 / 60)
                h8.mirrorFrame.scripts.OnUpdate(h8.mirrorFrame, 1 / 60)
            end
            assert(fillW <= 31 and secNameW <= 20 and secIconW <= 20,
                ("nested Blizzard RefreshData 20x over 60 frames must stay on cadence (fill=%d<=31 name=%d<=20 icon=%d<=20)"):format(
                    fillW, secNameW, secIconW))

            -- (5) R9 (Astra R8 P2 #1): Direct UpdateOwnedBars() on an active unchanged paired bar MUST stay on
            --     the 30 Hz mirror cadence (0 fill/secret-identity writes on burst, <=31 over 60 frames)!
            fillW, secNameW, secIconW = 0, 0, 0
            for _ = 1, 100 do
                h8.bars:UpdateOwnedBars()
            end
            assert(fillW == 0 and secNameW == 0 and secIconW == 0,
                ("100 direct UpdateOwnedBars() calls on active unchanged bar must stay on cadence (fill=%d name=%d icon=%d)"):format(
                    fillW, secNameW, secIconW))
            for frame = 1, 60 do
                if frame % 3 == 0 then
                    h8.bars:UpdateOwnedBars()
                end
                h8.advanceTime(1 / 60)
                h8.mirrorFrame.scripts.OnUpdate(h8.mirrorFrame, 1 / 60)
            end
            assert(fillW <= 31 and secNameW <= 31 and secIconW <= 31,
                ("20 direct UpdateOwnedBars() over 60 frames must stay on 30 Hz cadence (fill=%d name=%d icon=%d)"):format(
                    fillW, secNameW, secIconW))
            bar2.StatusBar.SetValue = origSBVal
            bar2.NameText.SetText = origN2
            bar2.IconTexture.SetTexture = origI2

            -- (6) R9 (Astra R8 Standards P2): Failed SetPoint moving bar2 from slot 2 -> slot 1, then reverting
            --     bar1 active (so bar2 returns to its PREVIOUS cached slot 2!) MUST still re-anchor bar2!
            b1.active = true
            b1:OnActiveStateChanged()
            h8.layoutCoalesceFrame.scripts.OnUpdate(h8.layoutCoalesceFrame, 0.016)
            assert(bar1.shown == true and bar2.shown == true)
            local revThrew, revAnchored = false, true
            bar2.ClearAllPoints = function(self) revAnchored = false; return origClear2(self) end
            bar2.SetPoint = function(self, ...)
                if not revThrew then
                    revThrew = true
                    error("one-shot SetPoint fail before revert to cached slot 2")
                end
                revAnchored = true
                return origSP2(self, ...)
            end
            b1.active = false
            b1:OnActiveStateChanged()
            pcall(h8.layoutCoalesceFrame.scripts.OnUpdate, h8.layoutCoalesceFrame, 0.016)
            assert(revThrew and revAnchored == false)
            -- Now b1 becomes active again BEFORE retry -> bar2 wants its PREVIOUS slot 2 key!
            b1.active = true
            b1:OnActiveStateChanged()
            h8.layoutCoalesceFrame.scripts.OnUpdate(h8.layoutCoalesceFrame, 0.016)
            bar2.ClearAllPoints, bar2.SetPoint = origClear2, origSP2
            assert(revAnchored == true,
                "reverting to previously cached slot 2 after failed ClearAllPoints/SetPoint must re-anchor bar2")

            -- (7) R9 (Opus R8 #1 & #2):
            --     (a) Direct CDMBars:Refresh() one-shot SetPoint error must keep coalescer armed for retry!
            --     (b) One-shot Show error must NOT commit bar._layoutShown = true!
            local origShow1 = bar1.Show
            local show1Threw = false
            b1.active = false
            h8.bars:UpdateOwnedBars()
            assert(bar1.shown == false and bar1._layoutShown == false)
            bar1.Show = function(self)
                if not show1Threw then
                    show1Threw = true
                    error("one-shot Show error in LayoutBars")
                end
                return origShow1(self)
            end
            b1.active = true
            pcall(h8.bars.UpdateOwnedBars, h8.bars)
            bar1.Show = origShow1
            assert(show1Threw and bar1.shown == false and bar1._layoutShown ~= true,
                "Opus R8 #2: one-shot Show error must NOT commit bar._layoutShown = true")
            h8.bars:LayoutBars(c8, cfg8)
            assert(bar1.shown == true and bar1._layoutShown == true,
                "Opus R8 #2: subsequent LayoutBars after failed Show must call Show and commit _layoutShown")

            local refreshSpThrew, refreshAnchored = false, true
            bar2.ClearAllPoints = function(self) refreshAnchored = false; return origClear2(self) end
            bar2.SetPoint = function(self, ...)
                if not refreshSpThrew then
                    refreshSpThrew = true
                    error("one-shot SetPoint error in Refresh")
                end
                refreshAnchored = true
                return origSP2(self, ...)
            end
            local cfg8Flip = { enabled = true, barWidth = 215, barHeight = 25, spacing = 2, growUp = false,
                inactiveMode = "hide", iconDisplayMode = "active", borderSize = 0 }
            local okRef = pcall(h8.bars.Refresh, h8.bars, c8, cfg8Flip, 215, "trackedBar", {
                { spellID = 334001, name = "Bar1", cooldownID = 8601, frame = b1, isActive = true, shown = true },
                { spellID = 334002, name = "Bar2", cooldownID = 8602, frame = b2, isActive = true, shown = true },
            })
            assert(not okRef and refreshSpThrew and refreshAnchored == false and h8.layoutCoalesceFrame.shown == true,
                "Opus R8 #1: direct CDMBars:Refresh() SetPoint failure must keep coalescer armed for retry")
            h8.layoutCoalesceFrame.scripts.OnUpdate(h8.layoutCoalesceFrame, 0.016)
            bar2.ClearAllPoints, bar2.SetPoint = origClear2, origSP2
            assert(refreshAnchored == true and h8.layoutCoalesceFrame.shown == false,
                "Opus R8 #1: coalescer retry after failed Refresh must re-anchor bar2")

            h8.bars:ClearPool("trackedBar")
        end

        -- (h5) R9 (Astra R8 P1 #1 & P1 #2):
        --   (1) Recycled Blizzard child nested SetCooldownID -> RefreshData -> RefreshSpellTexture/RefreshName
        --       must NEVER overwrite bar 401's name/icon with bar 402's identity, and must route 402 to bar 402!
        --   (2) One-shot ConfigureBar failure inside LayoutBars must NOT leave bar._cfgActive/fingerprint committed,
        --       so the next LayoutBars with unchanged settings recovers active visibility/alpha cleanly!
        do
            local h9 = runBarRendererSuite(true)
            local c9 = h9.makeFrame()
            local blzShared = h9.newBlzChild(401, true, { val = 10, maxV = 20, durText = "10", nameText = "Spell401", iconTex = 1401 })
            local blz402Old = h9.newBlzChild(402, false, { val = 0, maxV = 20, durText = "", nameText = "Old402", iconTex = 1400 })
            local pool9 = { blzShared, blz402Old }
            h9.env.BuffBarCooldownViewer = {
                itemFramePool = {
                    EnumerateActive = function()
                        local i = 0
                        return function() i = i + 1; return pool9[i] end
                    end,
                },
            }
            h9.bars:BuildBarsFromOwned(c9, {
                { id = 335401, spellID = 335401, name = "Spell401", type = "spell", kind = "aura",
                  isAura = true, viewerType = "trackedBar", cooldownID = 401, _blzFrame = blzShared },
                { id = 335402, spellID = 335402, name = "Spell402", type = "spell", kind = "aura",
                  isAura = true, viewerType = "trackedBar", cooldownID = 402, _blzFrame = blz402Old },
            })
            -- Release blz402Old from Blizzard's pool, then recycle blzShared 401 -> 402
            blz402Old.cooldownID = nil
            pool9 = { blzShared }
            local cfg9 = { enabled = true, barWidth = 215, barHeight = 25, spacing = 2,
                inactiveMode = "always", inactiveAlpha = 0.25, iconDisplayMode = "always", borderSize = 0 }
            h9.bars:LayoutBars(c9, cfg9)
            local bars9 = h9.bars:GetActiveBars("trackedBar")
            local bar401, bar402 = bars9[1], bars9[2]
            local name401, icon401 = "Spell401", 1401
            local name402, icon402 = nil, nil
            local origN401, origI401 = bar401.NameText.SetText, bar401.IconTexture.SetTexture
            bar401.NameText.SetText = function(self, v) name401 = v; return origN401(self, v) end
            bar401.IconTexture.SetTexture = function(self, v) icon401 = v; return origI401(self, v) end
            local origN402, origI402 = bar402.NameText.SetText, bar402.IconTexture.SetTexture
            bar402.NameText.SetText = function(self, v) name402 = v; return origN402(self, v) end
            bar402.IconTexture.SetTexture = function(self, v) icon402 = v; return origI402(self, v) end

            -- Simulate Blizzard's nested SetCooldownID(402) -> RefreshData -> RefreshSpellTexture + RefreshName!
            blzShared.cooldownID = 402
            blzShared.nameText = "Spell402"
            blzShared.iconTex = 1402
            blzShared:RefreshSpellTexture()
            blzShared:RefreshName()
            blzShared:RefreshData()
            blzShared:SetCooldownID(402)
            assert(name401 == "Spell401" and icon401 == 1401,
                ("Astra R8 P1 #1: recycled child 401->402 must NOT overwrite bar401 identity (got %s/%s)"):format(
                    tostring(name401), tostring(icon401)))
            assert(name402 == "Spell402" and icon402 == 1402 and bar402._blzChild == blzShared,
                ("Astra R8 P1 #1: recycled child 401->402 must route identity to bar402 (got %s/%s)"):format(
                    tostring(name402), tostring(icon402)))

            -- (2) Astra R8 P1 #2: One-shot ConfigureBar failure during inactive -> active transition
            blzShared.active = false
            h9.bars:UpdateOwnedBars()
            assert(bar402._active == false and bar402._cfgActive == false)
            local cfgThrew = false
            local origSBSP = bar402.StatusBar.SetPoint
            bar402.StatusBar.SetPoint = function(self, ...)
                if not cfgThrew then
                    cfgThrew = true
                    error("one-shot StatusBar:SetPoint failure inside ConfigureBar")
                end
                return origSBSP(self, ...)
            end
            local origSetAlpha402 = bar402.SetAlpha
            local lastAlpha402 = 0.25
            bar402.SetAlpha = function(self, a) lastAlpha402 = a; return origSetAlpha402(self, a) end
            blzShared.active = true
            local okCfg = pcall(h9.bars.UpdateOwnedBars, h9.bars)
            bar402.StatusBar.SetPoint = origSBSP
            assert(not okCfg and cfgThrew and bar402._cfgActive == nil,
                "Astra R8 P1 #2: failed ConfigureBar must leave bar._cfgActive nil (not committed)")
            -- Retry LayoutBars with IDENTICAL settings & active state -> must re-run ConfigureBar and restore alpha=1!
            h9.bars:LayoutBars(c9, cfg9)
            bar402.SetAlpha = origSetAlpha402
            assert(bar402._cfgActive == true and lastAlpha402 == 1,
                ("Astra R8 P1 #2: next LayoutBars after ConfigureBar error must recover active alpha=1 (got cfg=%s alpha=%s)"):format(
                    tostring(bar402._cfgActive), tostring(lastAlpha402)))

            -- (3) R10 (Astra R9 P2 #4): Blizzard ClearCooldownID sets blz.cooldownID = nil before
            --     calling RefreshName("") / RefreshSpellTexture(nil) / RefreshData(). Visible inactive bar
            --     (inactiveMode="always") must perform 0 identity writes and preserve its existing name/icon!
            blzShared.active = false
            h9.bars:UpdateOwnedBars()
            assert(bar402._active == false and bar402.shown == true and bar402._layoutIdentityVisible == true)
            local clearNameW, clearIconW = 0, 0
            bar402.NameText.SetText = function(self, v) clearNameW = clearNameW + 1; name402 = v; return origN402(self, v) end
            bar402.IconTexture.SetTexture = function(self, v) clearIconW = clearIconW + 1; icon402 = v; return origI402(self, v) end
            blzShared.cooldownID = nil
            blzShared.nameText = ""
            blzShared.iconTex = nil
            blzShared:RefreshName()
            blzShared:RefreshSpellTexture()
            blzShared:RefreshData()
            bar402.NameText.SetText = origN402
            bar402.IconTexture.SetTexture = origI402
            assert(clearNameW == 0 and clearIconW == 0 and name402 == "Spell402" and icon402 == 1402 and bar402.shown == true,
                ("Astra R9 P2 #4: ClearCooldownID (cooldownID=nil) must not blank visible inactive bar (writes=%d/%d name=%s icon=%s)"):format(
                    clearNameW, clearIconW, tostring(name402), tostring(icon402)))

            -- (4) R11 (Astra R10 P2 #3): Recycled child with SECRET cooldownID must NOT forward its new
            --     name/icon onto the previous visible inactive bar!
            blzShared.cooldownID = 402
            blzShared.nameText = "Spell402"
            blzShared.iconTex = 1402
            h9.advanceTime(0.3)
            h9.bars:UpdateOwnedBars()
            assert(bar402._blzChild == blzShared and bar402.shown == true and bar402._active == false)
            local secCidNameW, secCidIconW = 0, 0
            bar402.NameText.SetText = function(self, v) secCidNameW = secCidNameW + 1; name402 = v; return origN402(self, v) end
            bar402.IconTexture.SetTexture = function(self, v) secCidIconW = secCidIconW + 1; icon402 = v; return origI402(self, v) end
            blzShared.cooldownID = makeSecret("recycledSecCid")
            blzShared.nameText = "WrongSpell999"
            blzShared.iconTex = 9999
            blzShared:RefreshName()
            blzShared:RefreshSpellTexture()
            blzShared:RefreshData()
            bar402.NameText.SetText = origN402
            bar402.IconTexture.SetTexture = origI402
            assert(secCidNameW == 0 and secCidIconW == 0 and name402 == "Spell402" and icon402 == 1402,
                ("Astra R10 P2 #3: recycled child with secret cooldownID must perform 0 identity writes (got %d/%d name=%s icon=%s)"):format(
                    secCidNameW, secCidIconW, tostring(name402), tostring(icon402)))
            h9.bars:ClearPool("trackedBar")
            assert(bar402._layoutIdentityVisible == nil, "ClearPool must reset bar._layoutIdentityVisible to nil")
        end

        -- (h6) R10 (Astra R9 P2 #5): Reserved invisible blank slot (inactiveMode="hide",
        --      reserveSlotWhenInactive=true, alpha=0, mirror parked) must perform ZERO secret
        --      identity writes on 100 direct UpdateOwnedBars() and 100 nested RefreshData() calls,
        --      and must sync immediately when switching to inactiveMode="always" or becoming active!
        do
            local h10 = runBarRendererSuite(true)
            local c10 = h10.makeFrame()
            local secName10 = makeSecret("blankSlotName")
            local secIcon10 = makeSecret("blankSlotIcon")
            local blz10 = h10.newBlzChild(410, false, { val = 0, maxV = 20, durText = "", nameText = secName10, iconTex = secIcon10 })
            local origRD10 = blz10.RefreshData
            blz10.RefreshData = function(self)
                self:RefreshSpellTexture()
                self:RefreshName()
                return origRD10(self)
            end
            h10.env.BuffBarCooldownViewer = {
                itemFramePool = {
                    EnumerateActive = function()
                        local i = 0
                        local list = { blz10 }
                        return function() i = i + 1; return list[i] end
                    end,
                },
            }
            h10.bars:BuildBarsFromOwned(c10, {
                { id = 335410, spellID = 335410, name = "BlankSlot", type = "spell", kind = "aura",
                  isAura = true, viewerType = "trackedBar", cooldownID = 410, _blzFrame = blz10 },
            })
            local cfg10 = { enabled = true, barWidth = 215, barHeight = 25, spacing = 2,
                inactiveMode = "hide", reserveSlotWhenInactive = true, iconDisplayMode = "always", borderSize = 0 }
            h10.bars:LayoutBars(c10, cfg10)
            local bar10 = h10.bars:GetActiveBars("trackedBar")[1]
            assert(bar10.shown == true and bar10:GetAlpha() == 0 and bar10._layoutIdentityVisible == false
                and h10.mirrorFrame.shown == false,
                "precondition: reserved blank slot is shown at alpha=0 with _layoutIdentityVisible=false and mirror parked")
            local bNameW, bIconW = 0, 0
            local origN10, origI10 = bar10.NameText.SetText, bar10.IconTexture.SetTexture
            bar10.NameText.SetText = function(self, v) bNameW = bNameW + 1; return origN10(self, v) end
            bar10.IconTexture.SetTexture = function(self, v) bIconW = bIconW + 1; return origI10(self, v) end
            for _ = 1, 100 do h10.bars:UpdateOwnedBars() end
            assert(bNameW == 0 and bIconW == 0,
                ("Astra R9 P2 #5: 100 direct UpdateOwnedBars on reserved blank slot must do 0 identity writes (got %d/%d)"):format(
                    bNameW, bIconW))
            for _ = 1, 100 do blz10:RefreshData() end
            assert(bNameW == 0 and bIconW == 0,
                ("Astra R9 P2 #5: 100 nested RefreshData on reserved blank slot must do 0 identity writes (got %d/%d)"):format(
                    bNameW, bIconW))
            -- Switching inactiveMode="hide" -> "always" makes the bar visible and must sync identity & alpha=1!
            cfg10.inactiveMode = "always"
            h10.bars:LayoutBars(c10, cfg10)
            assert(bNameW == 1 and bIconW == 1 and bar10._layoutIdentityVisible == true and bar10:GetAlpha() == 1,
                ("Astra R9 P2 #5: switching reserved slot hide->always must sync identity & restore alpha=1 (writes=%d/%d alpha=%s)"):format(
                    bNameW, bIconW, tostring(bar10:GetAlpha())))
            -- Back to blank reserved slot, then activate -> must sync immediately!
            cfg10.inactiveMode = "hide"
            h10.bars:LayoutBars(c10, cfg10)
            assert(bar10._layoutIdentityVisible == false and bar10:GetAlpha() == 0)
            bNameW, bIconW = 0, 0
            blz10.active = true
            h10.bars:UpdateOwnedBars()
            assert(bNameW >= 1 and bIconW >= 1 and bar10._layoutIdentityVisible == true and bar10:GetAlpha() == 1,
                ("Astra R9 P2 #5: activating reserved blank slot must sync identity & restore alpha=1 (writes=%d/%d)"):format(
                    bNameW, bIconW))

            -- R11 (Astra R10 P2 #4, Standards P2, Mirror-Tick Gate Survivor):
            --   (a) inactiveMode="fade", inactiveAlpha=0: 0 secret writes across 100 UpdateOwnedBars,
            --       100 nested RefreshData, AND direct pairedMirrorFrame OnUpdate ticks!
            --   (b) Omitted inactiveAlpha defaults to 0.3 (matching ConfigureBar); setting explicit 0.35
            --       updates rendered alpha from 0.3 -> 0.35 (kills 0.35 vs 0.3 default mismatch & fingerprint survivor)!
            blz10.active = false
            cfg10.inactiveMode = "fade"
            cfg10.inactiveAlpha = 0
            cfg10.reserveSlotWhenInactive = false
            h10.bars:UpdateOwnedBars()
            -- Reset write counters BEFORE LayoutBars so Opus X4 (syncing on shouldShow vs identityVisible) is caught!
            bNameW, bIconW = 0, 0
            bar10._mirrorStaticSynced = nil
            h10.bars:LayoutBars(c10, cfg10)
            assert(bar10.shown == true and bar10:GetAlpha() == 0 and bar10._layoutIdentityVisible == false
                and bNameW == 0 and bIconW == 0,
                ("Astra R10 P2 #4 / Opus X4: fade+inactiveAlpha=0 bar must be alpha=0 with 0 LayoutBars writes (w=%d/%d)"):format(
                    bNameW, bIconW))
            for _ = 1, 100 do h10.bars:UpdateOwnedBars() end
            for _ = 1, 100 do blz10:RefreshData() end
            -- Also drive pairedMirrorFrame OnUpdate directly while _mirrorStaticSynced=nil (pins mirror-tick gate!)
            bar10._mirrorStaticSynced = nil
            h10.advanceTime(0.3)
            h10.mirrorFrame.scripts.OnUpdate(h10.mirrorFrame, 0.3)

            -- R22 (Astra R21 #4): cdm_bar_renderer.lua:1568 QuerySpellInfo must guard inaccessible tables AND secret iconID!
            do
                local hR22 = runBarRendererSuite(true)
                local savedCA = hR22.env.canaccesstable
                local savedQS = hR22.ns.CDMSources and hR22.ns.CDMSources.QuerySpellInfo
                local forbiddenQ = setmetatable({}, { __index = function() error("forbidden renderer QuerySpellInfo") end })
                hR22.env.canaccesstable = function(t) return t ~= forbiddenQ end
                hR22.ns.CDMSources = hR22.ns.CDMSources or {}
                local qMode = "forbidden"
                local qCalls = 0
                hR22.ns.CDMSources.QuerySpellInfo = function(sid)
                    if sid == 777123 then
                        qCalls = qCalls + 1
                        if qMode == "forbidden" then return forbiddenQ end
                        return { iconID = makeSecret("secRendererIconID") }
                    end
                    return savedQS and savedQS(sid) or nil
                end
                local cR22 = hR22.makeFrame()
                local blzR22 = hR22.newBlzChild(422, true, { val = 5, maxV = 10, durText = "5.0", nameText = "R22Spell" })
                local okForb, errForb = pcall(hR22.bars.BuildBarsFromOwned, hR22.bars, cR22, {
                    { id = 777123, spellID = 777123, name = "R22Spell", type = "spell", kind = "aura",
                      isAura = true, viewerType = "trackedBar", cooldownID = 422, _blzFrame = blzR22 },
                })
                local bR22 = hR22.bars:GetActiveBars("trackedBar")[1]
                assert(okForb and qCalls == 1 and bR22 and bR22._spellID == 777123 and bR22._desiredTexture == nil,
                    ("Astra R21 #4 / Opus R22 P2: inaccessible QuerySpellInfo in cdm_bar_renderer must be reached (calls=%d) and leave bar active: %s"):format(
                        qCalls, tostring(errForb)))
                qMode = "secretIcon"
                local okSecIcon, errSecIcon = pcall(hR22.bars.BuildBarsFromOwned, hR22.bars, cR22, {
                    { id = 777123, spellID = 777123, name = "R22Spell", type = "spell", kind = "aura",
                      isAura = true, viewerType = "trackedBar", cooldownID = 422, _blzFrame = blzR22 },
                })
                local bR22b = hR22.bars:GetActiveBars("trackedBar")[1]
                assert(okSecIcon and qCalls >= 2 and bR22b and bR22b._desiredTexture == nil,
                    ("Astra R21 #4 / Opus R22 P2: secret iconID from QuerySpellInfo must be reached (calls=%d) and not poison _desiredTexture: %s"):format(
                        qCalls, tostring(errSecIcon)))
                hR22.ns.CDMSources.QuerySpellInfo = savedQS
                hR22.env.canaccesstable = savedCA
            end
            assert(bNameW == 0 and bIconW == 0,
                ("Astra R10 P2 #4: fade+alpha=0 must do 0 secret writes across UpdateOwnedBars/RefreshData/OnUpdate (got %d/%d)"):format(
                    bNameW, bIconW))
            -- Omitted inactiveAlpha -> default 0.3, then explicit 0.35 -> updates rendered alpha to 0.35!
            cfg10.inactiveAlpha = nil
            h10.bars:LayoutBars(c10, cfg10)
            assert(bar10:GetAlpha() == 0.3 and bNameW == 1 and bIconW == 1 and bar10._layoutIdentityVisible == true,
                ("Astra R10 Standards P2: nil inactiveAlpha must render 0.3 & sync identity (alpha=%s w=%d/%d)"):format(
                    tostring(bar10:GetAlpha()), bNameW, bIconW))
            cfg10.inactiveAlpha = 0.35
            h10.bars:LayoutBars(c10, cfg10)
            assert(bar10:GetAlpha() == 0.35,
                ("Astra R10 Standards P2: changing omitted inactiveAlpha (0.3) to explicit 0.35 must update alpha (got %s)"):format(
                    tostring(bar10:GetAlpha())))
            -- R12 (Astra R11 Spec P2 #4): Visible-inactive bar at fade alpha 0.35 with secret identity MUST perform
            -- 0 redundant secret writes across 100 UpdateOwnedBars() AND 100 nested RefreshData() calls!
            bNameW, bIconW = 0, 0
            for _ = 1, 100 do h10.bars:UpdateOwnedBars() end
            assert(bNameW == 0 and bIconW == 0,
                ("Astra R11 P2 #4: 100 UpdateOwnedBars on synced visible-inactive fade(0.35) bar must do 0 secret writes (got %d/%d)"):format(
                    bNameW, bIconW))
            for _ = 1, 100 do blz10:RefreshData() end
            assert(bNameW == 0 and bIconW == 0,
                ("Astra R11 P2 #4: 100 nested RefreshData on synced visible-inactive fade(0.35) bar must do 0 secret writes (got %d/%d)"):format(
                    bNameW, bIconW))
            cfg10.inactiveAlpha = -0.5
            h10.bars:LayoutBars(c10, cfg10)
            assert(bar10:GetAlpha() == 0 and bar10._layoutIdentityVisible == false,
                "NormalizeInactiveSettings must clamp negative inactiveAlpha to 0")
            cfg10.inactiveAlpha = 2.5
            h10.bars:LayoutBars(c10, cfg10)
            assert(bar10:GetAlpha() == 1 and bar10._layoutIdentityVisible == true,
                "NormalizeInactiveSettings must clamp inactiveAlpha > 1 to 1")
            bar10.NameText.SetText = origN10
            bar10.IconTexture.SetTexture = origI10
            h10.bars:ClearPool("trackedBar")
        end

        -- (i) R6 (Astra/Opus mutation pins): Failed SetMinMaxValues, DurationText:SetText, and IconTexture:SetTexture
        --     MUST NOT poison _lastMin/_lastMax, _lastDurText, or _lastIconTex caches!
        do
            local hm = runBarRendererSuite(true)
            local cm = hm.makeFrame()
            local blzM = hm.newBlzChild(8501, true, { val = 5, maxV = 20, durText = "5", nameText = "MutBar", iconTex = 601 })
            hm.env.BuffBarCooldownViewer = {
                itemFramePool = {
                    EnumerateActive = function()
                        local i = 0
                        local l = { blzM }
                        return function() i = i + 1; return l[i] end
                    end,
                },
            }
            hm.bars:BuildBarsFromOwned(cm, {
                { id = 334001, spellID = 334001, name = "MutBar", type = "spell", kind = "aura",
                  isAura = true, viewerType = "trackedBar", cooldownID = 8501, _blzFrame = blzM },
            })
            hm.bars:LayoutBars(cm, { enabled = true, barWidth = 215, barHeight = 25, spacing = 2,
                inactiveMode = "hide", iconDisplayMode = "active", borderSize = 0 })
            local barM = hm.bars:GetActiveBars("trackedBar")[1]
            -- Min/Max throw -> retry writes new max 45
            local origMM = barM.StatusBar.SetMinMaxValues
            local wroteMax
            barM.StatusBar.SetMinMaxValues = function() error("mm fail") end
            blzM.maxV = 45
            hm.advanceTime(0.05)
            pcall(hm.mirrorFrame.scripts.OnUpdate, hm.mirrorFrame, 0.05)
            barM.StatusBar.SetMinMaxValues = function(self, mn, mx) wroteMax = mx; return origMM(self, mn, mx) end
            hm.advanceTime(0.05)
            hm.mirrorFrame.scripts.OnUpdate(hm.mirrorFrame, 0.05)
            assert(wroteMax == 45, "failed SetMinMaxValues must not poison _lastMax cache (got " .. tostring(wroteMax) .. ")")
            -- DurationText throw -> retry writes new dur "42"
            local origDurM = barM.DurationText.SetText
            local wroteDur
            barM.DurationText.SetText = function() error("dur fail") end
            blzM.durText = "42"
            hm.advanceTime(0.05)
            pcall(hm.mirrorFrame.scripts.OnUpdate, hm.mirrorFrame, 0.05)
            barM.DurationText.SetText = function(self, t) wroteDur = t; return origDurM(self, t) end
            hm.advanceTime(0.05)
            hm.mirrorFrame.scripts.OnUpdate(hm.mirrorFrame, 0.05)
            assert(wroteDur == "42", "failed DurationText:SetText must not poison _lastDurText cache")
            -- IconTexture throw -> retry writes new icon 602
            local origIconM = barM.IconTexture.SetTexture
            local wroteIcon
            barM.IconTexture.SetTexture = function() error("icon fail") end
            blzM.iconTex = 602
            hm.advanceTime(0.05)
            pcall(hm.mirrorFrame.scripts.OnUpdate, hm.mirrorFrame, 0.05)
            barM.IconTexture.SetTexture = function(self, tx) wroteIcon = tx; return origIconM(self, tx) end
            hm.advanceTime(0.05)
            hm.mirrorFrame.scripts.OnUpdate(hm.mirrorFrame, 0.05)
            assert(wroteIcon == 602, "failed IconTexture:SetTexture must not poison _lastIconTex cache")
            hm.bars:ClearPool("trackedBar")
        end

        -- (d) Active -> inactive transition while _editModePreviewed preserves preview bar value & "0:32"
        local he = runBarRendererSuite(true)
        local ce = he.makeFrame()
        local blzE = he.newBlzChild(7861, true, { val = 10, maxV = 20, durText = "10" })
        he.env.BuffBarCooldownViewer = {
            itemFramePool = {
                EnumerateActive = function()
                    local i = 0
                    local l = { blzE }
                    return function() i = i + 1; return l[i] end
                end,
            },
        }
        he.bars:BuildBarsFromOwned(ce, {
            { id = 325001, spellID = 325001, name = "EditActiveToIdle", type = "spell", kind = "aura",
              isAura = true, viewerType = "trackedBar", cooldownID = 7861, _blzFrame = blzE },
        })
        local barE = he.bars:GetActiveBars("trackedBar")[1]
        local _, lastE = he.instrumentBar(barE)
        he.setEditMode(true)
        he.bars:LayoutBars(ce, { enabled = true, barWidth = 215, barHeight = 25, spacing = 2,
            inactiveMode = "always", iconDisplayMode = "always", borderSize = 0 })
        assert(barE._editModePreviewed == true and lastE.dur == "0:32")
        blzE.active = false
        blzE:OnActiveStateChanged()
        assert(barE._active == false and lastE.dur == "0:32",
            "active->inactive transition during EditMode must preserve preview text (got "
                .. tostring(lastE.dur) .. ")")
        he.setEditMode(false)
        he.bars:ClearPool("trackedBar")

        -- (e) Source-order check pinning IsSecretValue BEFORE value comparisons in hot guards
        local fBar = assert(io.open("QUI_CDM/cdm/cdm_bar_renderer.lua", "r"))
        local barSrc = fBar:read("*a")
        fBar:close()
        assert(barSrc:find("not IsSecretValue(cid) and cid ~= nil", 1, true) ~= nil,
            "IndexPairedBarCid must probe IsSecretValue(cid) before cid ~= nil")
        assert(barSrc:find("not IsSecretValue(tCid) and tCid == bar._blzCooldownID", 1, true) ~= nil,
            "SyncSinglePairedBar must probe IsSecretValue(tCid) before equality")
        assert(barSrc:find("not IsSecretValue(tCid) and tCid ~= nil", 1, true) ~= nil,
            "SyncPairedBarsState must probe IsSecretValue(tCid) before tCid ~= nil")
        local fBuf = assert(io.open("QUI_CDM/cdm/cdm_buff_layout.lua", "r"))
        local bufSrc = fBuf:read("*a")
        fBuf:close()
        assert(bufSrc:find("not (WoW_IsSecretValue and WoW_IsSecretValue(cdInfo)) and type(cdInfo) == \"table\"", 1, true) ~= nil,
            "GetTrackedBarSpellData must probe IsSecretValue(cdInfo) before type/truthiness")
    end
    pass("2.13 aura-storm retry cap, UpdateOwnedBars budget reset, O(N) clear, throw safety, EditMode & secret-order verified")
end

---------------------------------------------------------------------------
-- 3. cdm_buff_layout.lua: anchor gating, OnUpdate throttle & barAuraCoalesce
---------------------------------------------------------------------------
print("=== 3. cdm_buff_layout: anchor gating, 1Hz fallback & barAuraCoalesce ===")
do
    local now = 100
    local inCombat = false
    local cooldownViewerReady = true
    local pixelRoundCalls = 0
    local hasFrameAnchorCalls = 0
    local barRefreshCalls = 0
    local auraCallbacks = {}
    local createdFrames = {}
    local stateTables = {}

    local function makeWidget(opts)
        opts = opts or {}
        local w = {
            shown = opts.shown ~= false,
            alpha = opts.alpha or 1,
            width = opts.width or 200,
            height = opts.height or 30,
            points = opts.points or { { "CENTER", nil, "CENTER", 0, 0 } },
            scripts = {},
            hooks = {},
            setPointCalls = 0,
            clearPointCalls = 0,
            objectType = opts.objectType or "Frame",
        }
        function w:IsShown() return self.shown end
        function w:Show() self.shown = true end
        function w:Hide() self.shown = false end
        function w:GetAlpha() return self.alpha end
        function w:GetWidth() return self.width end
        function w:GetHeight() return self.height end
        function w:GetScale() return 1 end
        function w:GetEffectiveScale() return 1 end
        function w:GetLeft() return self.left or 0 end
        function w:GetRight() return (self.left or 0) + (self.width or 200) end
        function w:GetTop() return (self.bottom or 0) + (self.height or 30) end
        function w:GetBottom() return self.bottom or 0 end
        function w:SetScale() end
        function w:SetSize(wd, ht) self.width, self.height = wd, ht end
        function w:SetFrameLevel() end
        function w:IsObjectType(t) return self.objectType == t end
        function w:GetNumPoints() return #self.points end
        function w:GetPoint(idx)
            local p = self.points[idx or 1]
            if not p then return nil end
            return p[1], p[2], p[3], p[4], p[5]
        end
        function w:ClearAllPoints()
            self.clearPointCalls = self.clearPointCalls + 1
            self.points = {}
        end
        function w:SetPoint(...)
            self.setPointCalls = self.setPointCalls + 1
            local slot = #self.points + 1
            for i, p in ipairs(self.points) do
                if p[1] == (...) then slot = i end -- like the client, one anchor per point name
            end
            self.points[slot] = { ... }
        end
        function w:RegisterEvent(ev) self.events = self.events or {}; self.events[ev] = true end
        function w:RegisterUnitEvent(ev, unit) self.events = self.events or {}; self.events[ev] = unit or true end
        function w:UnregisterEvent(ev) if self.events then self.events[ev] = nil end end
        function w:SetScript(name, fn) self.scripts[name] = fn end
        function w:HookScript(name, fn)
            self.hooks[name] = self.hooks[name] or {}
            self.hooks[name][#self.hooks[name] + 1] = fn
        end
        createdFrames[#createdFrames + 1] = w
        return w
    end

    local iconViewer = makeWidget({ shown = true })
    local barViewer = makeWidget({ shown = true })
    local essentialViewer = makeWidget({ shown = true })
    local currentBarViewer = barViewer
    local currentEssentialViewer = essentialViewer
    local essentialProtected = false
    local essentialPinX = 100
    local lastPinnedX = nil
    local lastBarRefreshWidth = nil
    local lastBarRefreshEntries = nil
    local barRefreshShouldThrow = false
    local barSetPointShouldThrow = false
    local catalogCooldownInfo = {}
    local querySpellInfoMap = {}
    local querySpellInfoCalls = {}
    local buffBarExternallyAnchored = false
    local buffIconExternallyAnchored = false
    local nativeBarViewer = makeWidget({ shown = true })
    local nativeChildren = {}
    local nativeBarEnumCount = 0
    nativeBarViewer.itemFramePool = {
        EnumerateActive = function()
            nativeBarEnumCount = nativeBarEnumCount + 1
            local i = 0
            return function()
                i = i + 1
                return nativeChildren[i]
            end
        end,
    }

    local iconPool = {}
    local buffSettings = {
        enabled = true,
        iconSize = 42,
        borderSize = 2,
        aspectRatioCrop = 1.0,
        zoom = 0,
        padding = 2,
        opacity = 1.0,
        growthDirection = "CENTERED_HORIZONTAL",
        anchorTo = "disabled",
        anchorPlacement = "center",
        anchorSpacing = 0,
        anchorSourcePoint = "CENTER",
        anchorTargetPoint = "CENTER",
        anchorOffsetX = 0,
        anchorOffsetY = 0,
    }
    local trackedBarSettings = {
        enabled = true,
        barHeight = 25,
        barWidth = 215,
        anchorTo = "disabled",
        colorOverrides = {},
    }

    local env = makeEnv({
        CreateFrame = function() return makeWidget({ shown = true }) end,
        GetTime = function() return now end,
        InCombatLockdown = function() return inCombat end,
        C_Timer = { After = noop },
        C_CooldownViewer = { IsCooldownViewerAvailable = function() return cooldownViewerReady end },
        UIParent = makeWidget({ shown = true }),
        type = secretAwareType,
        issecretvalue = isSecretSentinel,
        BuffBarCooldownViewer = nativeBarViewer,
        QUI_GetCDMViewerFrame = function(key)
            if key == "buffIcon" then return iconViewer end
            if key == "buffBar" then return currentBarViewer end
            if key == "essential" then return currentEssentialViewer end
            return nil
        end,
        QUI_HasFrameAnchor = function(key)
            hasFrameAnchorCalls = hasFrameAnchorCalls + 1
            if key == "buffBar" then return buffBarExternallyAnchored end
            if key == "buffIcon" then return buffIconExternallyAnchored end
            return false
        end,
    })

    local harnessCore = nil
    local editModeActive = false
    local ns = makeSafeCallNS({
        Addon = {
            PixelRound = function(_, v)
                pixelRoundCalls = pixelRoundCalls + 1
                return v
            end,
            GetPixelSize = function() return 1 end,
            PixelSnapCenter = function(_, x) return x end,
        },
        Helpers = {
            CanAccessFrame = function(frame) return frame ~= nil end,
            GetCore = function() return harnessCore end,
            CreateStateTable = function()
                stateTables[#stateTables + 1] = {}
                return stateTables[#stateTables]
            end,
            CreateDBGetter = function()
                return function() return { buff = buffSettings, trackedBar = trackedBarSettings } end
            end,
            IsEditModeActive = function() return editModeActive end,
            FrameIsProtected = function(f) return essentialProtected and f == currentEssentialViewer end,
            FrameIsAnchoringRestricted = function(f)
                return f ~= nil and f.IsAnchoringRestricted ~= nil and f:IsAnchoringRestricted() == true
            end,
            PinFrameToTargetAbsolute = function(v, sp, _t, _tp, ox, oy)
                lastPinnedX = essentialPinX + (ox or 0)
                if v and v.ClearAllPoints and v.SetPoint then
                    v:ClearAllPoints()
                    v:SetPoint(sp or "CENTER", env.UIParent, "BOTTOMLEFT", lastPinnedX, oy or 0)
                end
                return true, lastPinnedX, oy or 0
            end,
        },
        CDMIconFactory = {
            GetIconPool = function() return iconPool end,
        },
        CDMCatalog = {
            GetCooldownInfo = function(cid) return catalogCooldownInfo[cid] end,
        },
        CDMSources = {
            QuerySpellInfo = function(q)
                querySpellInfoCalls[q] = (querySpellInfoCalls[q] or 0) + 1
                return querySpellInfoMap[q]
            end,
        },
        CDMBars = {
            Refresh = function(_, _v, _s, w, _k, entries)
                if barRefreshShouldThrow then
                    error("simulated refresh failure")
                end
                barRefreshCalls = barRefreshCalls + 1
                lastBarRefreshWidth = w
                lastBarRefreshEntries = entries
            end,
        },
        AuraEvents = {
            Subscribe = function(_, filter, cb)
                auraCallbacks[filter] = auraCallbacks[filter] or {}
                auraCallbacks[filter][#auraCallbacks[filter] + 1] = cb
            end,
        },
    })

    loadInEnv("QUI_CDM/cdm/cdm_buff_layout.lua", env, "QUI_CDM", ns)
    ns.CDMBuffLayout.Initialize()

    -- Locate iconViewer OnUpdate hook and barAuraCoalesce / iconAuraCoalesce frames
    local iconOnUpdate = assert(iconViewer.hooks.OnUpdate and iconViewer.hooks.OnUpdate[1],
        "BuffIconViewer_OnUpdate hook must be installed")
    local barCoalesceFrame, iconCoalesceFrame
    for i = #createdFrames, 1, -1 do
        local f = createdFrames[i]
        if f.scripts.OnUpdate and f.shown == false then
            if not barCoalesceFrame then
                barCoalesceFrame = f
            else
                iconCoalesceFrame = f
                break
            end
        end
    end
    assert(barCoalesceFrame and iconCoalesceFrame, "barAuraCoalesce and iconAuraCoalesce frames must be created")

    -- 3.1 With anchorTo = "disabled", repeated 0.25s/1.0s OnUpdate ticks do ZERO PixelRound/ApplyBuffIconAnchor
    now = now + 5
    local icon1 = makeWidget({ shown = true })
    iconPool[1] = icon1
    iconOnUpdate(iconViewer, 1.0) -- first tick registers count=1 and lays out once
    local pxAfterFirst = pixelRoundCalls
    local hasAnchorAfterFirst = hasFrameAnchorCalls
    local setPointsAfterFirst = iconViewer.setPointCalls

    -- 3.2 Verify 1.0s throttle: 0.25s ticks must NOT trigger CheckIconChanges when AuraEvents present
    now = now + 2
    iconOnUpdate(iconViewer, 0.25)
    iconOnUpdate(iconViewer, 0.25)
    iconOnUpdate(iconViewer, 0.25)
    assert(hasFrameAnchorCalls == hasAnchorAfterFirst and pixelRoundCalls == pxAfterFirst,
        "0.25s ticks must be throttled to 1.0s when ns.AuraEvents is active")

    -- Even after full 1.0s ticks with unchanged state, ApplyBuffIconAnchor must NOT run
    for _ = 1, 10 do
        now = now + 2
        iconOnUpdate(iconViewer, 1.0)
    end
    assert(pixelRoundCalls == pxAfterFirst and hasFrameAnchorCalls == hasAnchorAfterFirst
        and iconViewer.setPointCalls == setPointsAfterFirst,
        "unchanged CheckIconChanges ticks must NEVER invoke ApplyBuffIconAnchor or PixelRound")
    pass("3.1 CheckIconChanges skips ApplyBuffIconAnchor and 1.0s throttle works when anchor disabled")

    -- 3.3 Anchored mode: anchors once, skips steady-state ticks, re-anchors on setting change, restores on disable
    buffSettings.anchorTo = "essential"
    buffSettings.anchorOffsetX = 4
    now = now + 2
    iconOnUpdate(iconViewer, 1.0)
    assert(iconViewer.setPointCalls == setPointsAfterFirst + 1,
        "changing anchorTo must apply anchor once")
    local anchoredSetPoints = iconViewer.setPointCalls
    local anchoredPx = pixelRoundCalls
    local anchoredChecks = hasFrameAnchorCalls

    for _ = 1, 10 do
        now = now + 2
        iconOnUpdate(iconViewer, 1.0)
    end
    assert(iconViewer.setPointCalls == anchoredSetPoints
        and pixelRoundCalls == anchoredPx
        and hasFrameAnchorCalls == anchoredChecks,
        "already-anchored unchanged ticks must NOT re-run ApplyBuffIconAnchor")

    -- Changing anchorOffsetX updates anchor once
    buffSettings.anchorOffsetX = 12
    now = now + 2
    iconOnUpdate(iconViewer, 1.0)
    assert(iconViewer.setPointCalls == anchoredSetPoints + 1,
        "anchorOffsetX change must re-anchor")

    -- Disabling anchor restores originalPoints once
    local beforeDisablePoints = iconViewer.setPointCalls
    buffSettings.anchorTo = "disabled"
    now = now + 2
    iconOnUpdate(iconViewer, 1.0)
    assert(iconViewer.setPointCalls == beforeDisablePoints + 1,
        "disabling anchor must restore originalPoints")
    local afterDisablePx = pixelRoundCalls
    now = now + 2
    iconOnUpdate(iconViewer, 1.0)
    assert(pixelRoundCalls == afterDisablePx,
        "subsequent ticks after disable must skip PixelRound")
    pass("3.2 anchor gating updates on settings change, restores on disable, skips steady-state")

    -- 3.4 Late-appearing anchor target (anchorCache == nil retries until target shows, then stops)
    essentialViewer.shown = false
    buffSettings.anchorTo = "essential"
    now = now + 2
    iconOnUpdate(iconViewer, 1.0) -- target hidden -> cannot anchor yet (anchorCache remains nil)
    local beforeTargetShown = iconViewer.setPointCalls
    essentialViewer.shown = true
    now = now + 2
    iconOnUpdate(iconViewer, 1.0) -- state unchanged, but anchorCache is nil -> retries and anchors!
    assert(iconViewer.setPointCalls == beforeTargetShown + 1,
        "late-appearing anchor target must anchor once it becomes shown")
    local afterLatePin = pixelRoundCalls
    now = now + 2
    iconOnUpdate(iconViewer, 1.0)
    assert(pixelRoundCalls == afterLatePin, "after late target pins, steady-state skips anchor")
    buffSettings.anchorTo = "disabled"
    now = now + 2
    iconOnUpdate(iconViewer, 1.0)
    pass("3.3 late-appearing anchor target pins cleanly then parks")

    -- 3.3b Switching screen -> hidden essential retries when essential shows;
    --      target replacement re-anchors; moving protected target re-pins on 1s tick!
    buffSettings.anchorTo = "screen"
    now = now + 2
    iconOnUpdate(iconViewer, 1.0)
    assert(iconViewer.points[1] and iconViewer.points[1][2] == env.UIParent, "anchored to screen")
    currentEssentialViewer.shown = false
    buffSettings.anchorTo = "essential"
    now = now + 2
    iconOnUpdate(iconViewer, 1.0) -- hidden essential -> anchorPending = true, still at screen
    currentEssentialViewer.shown = true
    now = now + 2
    iconOnUpdate(iconViewer, 1.0) -- state unchanged, anchorPending retries & anchors to essential!
    assert(iconViewer.points[1] and iconViewer.points[1][2] == currentEssentialViewer,
        "switching screen -> hidden essential must retry & anchor once essential shows")

    -- Target replacement under same key "essential" must re-anchor
    local replacementEssential = makeWidget({ shown = true })
    currentEssentialViewer = replacementEssential
    now = now + 2
    iconOnUpdate(iconViewer, 1.0)
    assert(iconViewer.points[1] and iconViewer.points[1][2] == replacementEssential,
        "replacing target frame under same anchor key must re-anchor")

    -- Moving protected target re-pins on 1s tick
    essentialProtected = true
    essentialPinX = 100
    replacementEssential.left = 100
    buffSettings.anchorOffsetX = 0
    now = now + 2
    iconOnUpdate(iconViewer, 1.0)
    assert(lastPinnedX == 100, "protected target initial pin at 100")
    essentialPinX = 300
    replacementEssential.left = 300
    now = now + 2
    iconOnUpdate(iconViewer, 1.0)
    assert(lastPinnedX == 300, "moving protected target must re-pin to 300 on 1s tick")

    essentialProtected = false
    currentEssentialViewer = essentialViewer
    buffSettings.anchorTo = "disabled"
    now = now + 2
    iconOnUpdate(iconViewer, 1.0)

    -- 3.3c R9 (Astra R8 P2 #3): Buff-icon external ownership handoff + failed icon SetPoint revert!
    do
        buffSettings.anchorTo = "essential"
        buffSettings.anchorOffsetX = 10
        now = now + 2
        iconOnUpdate(iconViewer, 1.0)
        assert(iconViewer.points[1] and iconViewer.points[1][2] == currentEssentialViewer
            and iconViewer.points[1][4] == 10, "precondition: buffIcon anchored to essential at x=10")
        -- External Frame Anchoring takes over and moves iconViewer to an external frame
        local externalFrame = makeWidget({ shown = true })
        buffIconExternallyAnchored = true
        iconViewer:ClearAllPoints()
        iconViewer:SetPoint("CENTER", externalFrame, "CENTER", 55, 0)
        local spBeforeExtIcon = iconViewer.setPointCalls
        ns.CDMBuffLayout.LayoutIcons()
        now = now + 2
        iconOnUpdate(iconViewer, 1.0)
        assert(iconViewer.setPointCalls == spBeforeExtIcon and iconViewer.points[1][2] == externalFrame,
            "Astra R8 P2 #3: external buffIcon ownership must not be overwritten")
        -- Release external ownership with UNCHANGED buffSettings -> must re-pin to essential at x=10!
        buffIconExternallyAnchored = false
        now = now + 2
        iconOnUpdate(iconViewer, 1.0)
        assert(iconViewer.setPointCalls == spBeforeExtIcon + 1
            and iconViewer.points[1] and iconViewer.points[1][2] == currentEssentialViewer
            and iconViewer.points[1][4] == 10,
            "Astra R8 P2 #3: releasing external buffIcon ownership must invalidate stale anchorCache and re-pin")

        -- Astra R16 P2 #3 & R17/Opus R17: Protection-mode transition, symmetric resize, scale-aware
        -- target movement, exact >0.5 boundary, and cumulative 0.4+0.4 movement on buff icons!
        local origIconPin = ns.Helpers.PinFrameToTargetAbsolute
        local origIconUIScale = env.UIParent.GetEffectiveScale
        local origIconVScale = iconViewer.GetEffectiveScale
        local origIconNumPts = iconViewer.GetNumPoints
        local iconPinCalls = 0
        local iconUIScaleVal, iconVScaleVal, iconTScaleVal = 1.0, 1.0, 1.0
        local PIN_FRAC_TEST = {
            TOPLEFT = { 0, 1 }, TOP = { 0.5, 1 }, TOPRIGHT = { 1, 1 },
            LEFT = { 0, 0.5 }, CENTER = { 0.5, 0.5 }, RIGHT = { 1, 0.5 },
            BOTTOMLEFT = { 0, 0 }, BOTTOM = { 0.5, 0 }, BOTTOMRIGHT = { 1, 0 },
        }
        env.UIParent.GetEffectiveScale = function() return iconUIScaleVal end
        iconViewer.GetEffectiveScale = function() return iconVScaleVal end
        iconViewer.GetNumPoints = function(self) return #self.points end
        ns.Helpers.PinFrameToTargetAbsolute = function(frame, srcPt, target, tgtPt, ox, oy)
            iconPinCalls = iconPinCalls + 1
            local tL, tR = target:GetLeft(), target:GetRight()
            local tB, tT = target:GetBottom(), target:GetTop()
            local tS = target:GetEffectiveScale()
            local uiS = env.UIParent:GetEffectiveScale()
            local fS = frame:GetEffectiveScale()
            if isSecretSentinel(tL) or isSecretSentinel(tR) or isSecretSentinel(tB) or isSecretSentinel(tT)
                or isSecretSentinel(tS) or isSecretSentinel(uiS) or isSecretSentinel(fS)
                or not tS or tS <= 0 or not uiS or uiS <= 0 or not fS or fS <= 0 then
                return false
            end
            local frac = PIN_FRAC_TEST[tgtPt] or PIN_FRAC_TEST.CENTER
            local k = tS / uiS
            local frameToUI = fS / uiS
            local l, r, b, t = tL * k, tR * k, tB * k, tT * k
            local px = l + (r - l) * frac[1] + (ox or 0)
            local py = b + (t - b) * frac[2] + (oy or 0)
            if frame:GetNumPoints() == 1 then
                local okP, p, rel, relP, cx, cy = pcall(frame.GetPoint, frame, 1)
                if okP and not (isSecretSentinel(p) or isSecretSentinel(rel) or isSecretSentinel(relP)
                    or isSecretSentinel(cx) or isSecretSentinel(cy))
                    and p == srcPt and rel == env.UIParent and relP == "BOTTOMLEFT"
                    and type(cx) == "number" and type(cy) == "number"
                    and math.abs(cx * frameToUI - px) <= 0.5 and math.abs(cy * frameToUI - py) <= 0.5 then
                    return true, px, py
                end
            end
            frame:ClearAllPoints()
            frame:SetPoint(srcPt, env.UIParent, "BOTTOMLEFT", px / frameToUI, py / frameToUI)
            return true, px, py
        end
        local origEssRestr = currentEssentialViewer.IsAnchoringRestricted
        local essRestrictedNow = false
        currentEssentialViewer.IsAnchoringRestricted = function() return essRestrictedNow end
        currentEssentialViewer.left = 300
        currentEssentialViewer.bottom = 200
        currentEssentialViewer.width = 200
        currentEssentialViewer.height = 40
        currentEssentialViewer.GetLeft = function(self) return self.left end
        currentEssentialViewer.GetRight = function(self) return self.left + self.width end
        currentEssentialViewer.GetBottom = function(self) return self.bottom end
        currentEssentialViewer.GetTop = function(self) return self.bottom + self.height end
        currentEssentialViewer.GetEffectiveScale = function() return iconTScaleVal end
        -- Transition false -> true on SAME target: next fallback tick switches immediately to UIParent!
        essRestrictedNow = true
        now = now + 2
        iconOnUpdate(iconViewer, 1.0)
        assert(iconViewer.points[1] and iconViewer.points[1][2] == env.UIParent and iconPinCalls == 1,
            ("Astra R16 P2 #3: IsAnchoringRestricted false->true on same target must switch to UIParent immediately (rel=%s pins=%d)"):format(
                tostring(iconViewer.points[1] and iconViewer.points[1][2]), iconPinCalls))
        -- 10 unchanged fallback ticks on absolute anchor must invoke pin helper ZERO times!
        local pinsBeforeSteady = iconPinCalls
        for _ = 1, 10 do
            now = now + 2
            iconOnUpdate(iconViewer, 1.0)
        end
        assert(iconPinCalls == pinsBeforeSteady,
            "Astra R16 P2 #3: 10 unchanged fallback ticks on absolute buffIcon anchor must do 0 pin calls (got "
                .. (iconPinCalls - pinsBeforeSteady) .. ")")
        -- Opus/Astra R17 P2 #1: Symmetric resize (center unchanged at 400 -> pin 410) must do 0 pin calls across 10 ticks!
        currentEssentialViewer.left = 290
        currentEssentialViewer.width = 220
        for _ = 1, 10 do
            now = now + 2
            iconOnUpdate(iconViewer, 1.0)
        end
        assert(iconPinCalls == pinsBeforeSteady,
            "R17 P2 #1 (buffIcon): symmetric resize leaving CENTER unchanged must do 0 pin calls across 10 ticks (got "
                .. (iconPinCalls - pinsBeforeSteady) .. ")")
        -- Moving protected target by +2 re-pins ONCE, then 5 steady ticks do 0 more pin calls!
        currentEssentialViewer.left = 292
        now = now + 2
        iconOnUpdate(iconViewer, 1.0)
        assert(iconPinCalls == pinsBeforeSteady + 1,
            "Astra R16 P2 #3: moving protected target must re-pin buffIcon once (got "
                .. (iconPinCalls - pinsBeforeSteady) .. ")")
        for _ = 1, 5 do
            now = now + 2
            iconOnUpdate(iconViewer, 1.0)
        end
        assert(iconPinCalls == pinsBeforeSteady + 1,
            "Opus R17: 5 steady ticks after +2 move must do 0 extra pin calls (got "
                .. (iconPinCalls - pinsBeforeSteady - 1) .. ")")
        -- Opus R17 M13 (exact >0.5 boundary on buffIcon) & M8/M14 (cumulative 0.4+0.4 across LayoutIcons):
        iconTScaleVal, iconVScaleVal, iconUIScaleVal = 1.0, 0.5, 0.5
        currentEssentialViewer.left = 100
        currentEssentialViewer.width = 200
        buffSettings.anchorOffsetX = 20
        ns.CDMBuffLayout.LayoutIcons()
        assert(iconViewer.points[1] and math.abs(iconViewer.points[1][4] - 420) <= 0.05,
            "precondition buffIcon M8/M13: pinned at x=420 (got "
                .. tostring(iconViewer.points[1] and iconViewer.points[1][4]) .. ")")
        local pinsBeforeExact = iconPinCalls
        currentEssentialViewer.left = 100.25 -- exact 0.50 UI units at tS=1/uiS=0.5 -> MUST NOT re-pin (kills M13!)
        for _ = 1, 5 do
            now = now + 2
            iconOnUpdate(iconViewer, 1.0)
        end
        assert(iconPinCalls == pinsBeforeExact,
            "Opus R17 M13: exact 0.50 UI-unit target move on buffIcon must do 0 pin calls (got "
                .. (iconPinCalls - pinsBeforeExact) .. ")")
        -- Cumulative 0.4 + 0.4 UI units across LayoutIcons() (kills M8 & M14!)
        currentEssentialViewer.left = 100.2 -- +0.4 UI units
        ns.CDMBuffLayout.LayoutIcons() -- pin helper keeps physical x=420 while returning desired px=420.4!
        assert(iconViewer.points[1] and math.abs(iconViewer.points[1][4] - 420) <= 0.05,
            "precondition buffIcon M8/M14: +0.4 move keeps physical x=420")
        currentEssentialViewer.left = 100.4 -- +0.8 UI units total from physical 420!
        now = now + 2
        iconOnUpdate(iconViewer, 1.0)
        assert(iconViewer.points[1] and math.abs(iconViewer.points[1][4] - 420.8) <= 0.05,
            ("Opus R17 M8/M14: cumulative 0.4+0.4 buffIcon move across LayoutIcons must re-pin 420->420.8 (got %s)"):format(
                tostring(iconViewer.points[1] and iconViewer.points[1][4])))
        -- Opus R17 M11 (scale-aware buffIcon move: tS=2.0/uiS=1.0, 0.30 target move = 0.60 UI units > 0.5!)
        iconTScaleVal, iconVScaleVal, iconUIScaleVal = 2.0, 1.0, 1.0
        currentEssentialViewer.left = 100
        ns.CDMBuffLayout.LayoutIcons()
        local iconXBeforeScale = iconViewer.points[1] and iconViewer.points[1][4]
        local pinsBeforeScale = iconPinCalls
        currentEssentialViewer.left = 100.3 -- 0.30 target * (2/1) = 0.60 UI units > 0.5!
        now = now + 2
        iconOnUpdate(iconViewer, 1.0)
        assert(iconPinCalls == pinsBeforeScale + 1
            and iconViewer.points[1] and math.abs((iconViewer.points[1][4] - iconXBeforeScale) - 0.6) <= 0.05,
            "Opus R17 M11: buffIcon tS=2.0/uiS=1.0 0.30 move (0.60 UI units) must re-pin +0.6")
        for _ = 1, 5 do
            now = now + 2
            iconOnUpdate(iconViewer, 1.0)
        end
        assert(iconPinCalls == pinsBeforeScale + 1, "Opus R17 M11: 5 steady ticks after scaled move do 0 extra pins")
        -- Secret target GetLeft & secret viewer scale on buffIcon: BOTH OnUpdate ticks AND explicit LayoutIcons()
        -- must preserve last pin with 0 pin calls (kills Opus R18 J/K/K2/R and Astra R18 Standards)!
        local origIconEssGL = currentEssentialViewer.GetLeft
        currentEssentialViewer.GetLeft = function() return makeSecret("iconTargetLeft") end
        local pinsBeforeSecIcon = iconPinCalls
        ns.CDMBuffLayout.LayoutIcons()
        for _ = 1, 5 do
            now = now + 2
            iconOnUpdate(iconViewer, 1.0)
        end
        currentEssentialViewer.GetLeft = origIconEssGL
        assert(iconPinCalls == pinsBeforeSecIcon,
            "R18/R19 (buffIcon): explicit LayoutIcons + ticks with secret target GetLeft must do 0 pin calls (got "
                .. (iconPinCalls - pinsBeforeSecIcon) .. ")")
        local savedIconVScale = iconVScaleVal
        iconVScaleVal = makeSecret("iconViewerScale")
        pinsBeforeSecIcon = iconPinCalls
        ns.CDMBuffLayout.LayoutIcons()
        for _ = 1, 5 do
            now = now + 2
            iconOnUpdate(iconViewer, 1.0)
        end
        iconVScaleVal = savedIconVScale
        assert(iconPinCalls == pinsBeforeSecIcon,
            "R19 (buffIcon): explicit LayoutIcons + ticks with secret viewer scale must do 0 pin calls (got "
                .. (iconPinCalls - pinsBeforeSecIcon) .. ")")
        -- Astra R18 P3: Opposing sub-tolerance movement (-0.4 viewer + +0.4 target = 0.8 separation) MUST repair!
        iconTScaleVal, iconVScaleVal, iconUIScaleVal = 1.0, 1.0, 1.0
        currentEssentialViewer.left = 100
        currentEssentialViewer.width = 200
        buffSettings.anchorOffsetX = 0
        ns.CDMBuffLayout.LayoutIcons()
        assert(iconViewer.points[1] and math.abs(iconViewer.points[1][4] - 200) <= 0.05, "precondition opposing icon")
        iconViewer:ClearAllPoints()
        iconViewer:SetPoint("CENTER", env.UIParent, "BOTTOMLEFT", 199.6, 220) -- -0.4 from 200
        currentEssentialViewer.left = 100.4 -- +0.4 -> desired 200.4 (0.8 from live 199.6!)
        now = now + 2
        iconOnUpdate(iconViewer, 1.0)
        assert(iconViewer.points[1] and math.abs(iconViewer.points[1][4] - 200.4) <= 0.05,
            ("Astra R18 P3 (buffIcon): opposing -0.4/+0.4 separation (0.8) must repair to 200.4 (got %s)"):format(
                tostring(iconViewer.points[1] and iconViewer.points[1][4])))
        -- Opus R18 P3 & Astra R18 Standards: Non-CENTER placement ("onTop" -> targetPoint="TOP") + Y-axis cumulative 0.4+0.4!
        local savedIconPlacement = buffSettings.anchorPlacement
        buffSettings.anchorPlacement = "onTop"
        iconTScaleVal, iconVScaleVal, iconUIScaleVal = 1.0, 0.5, 0.5
        currentEssentialViewer.left = 100
        currentEssentialViewer.bottom = 200
        currentEssentialViewer.width = 200
        currentEssentialViewer.height = 40 -- TOP = 240 -> scaled k=2 -> py = 480
        ns.CDMBuffLayout.LayoutIcons()
        assert(iconViewer.points[1] and math.abs(iconViewer.points[1][5] - 480) <= 0.05,
            "precondition buffIcon Y onTop: py=480 (got " .. tostring(iconViewer.points[1] and iconViewer.points[1][5]) .. ")")
        -- Cumulative vertical 0.4 + 0.4 UI units across LayoutIcons() (kills physical-Y retention & desired-Y compare!)
        currentEssentialViewer.bottom = 200.2 -- +0.4 UI units -> py desired 480.4, physical stays 480!
        ns.CDMBuffLayout.LayoutIcons()
        assert(iconViewer.points[1] and math.abs(iconViewer.points[1][5] - 480) <= 0.05,
            "precondition buffIcon Y: +0.4 keeps physical py=480")
        currentEssentialViewer.bottom = 200.4 -- +0.8 UI units total from physical 480!
        now = now + 2
        iconOnUpdate(iconViewer, 1.0)
        assert(iconViewer.points[1] and math.abs(iconViewer.points[1][5] - 480.8) <= 0.05,
            ("Astra/Opus R18 (buffIcon Y): cumulative 0.4+0.4 vertical move onTop must re-pin 480->480.8 (got %s)"):format(
                tostring(iconViewer.points[1] and iconViewer.points[1][5])))
        -- Opus R19 #1: Steady-state onTop loop (5 ticks -> 0 pins, kills PIN_POINT_FRAC.CENTER / fixed-0.5 py!)
        local pinsOnTopSteady = iconPinCalls
        for _ = 1, 5 do
            now = now + 2
            iconOnUpdate(iconViewer, 1.0)
        end
        assert(iconPinCalls == pinsOnTopSteady,
            "Opus R19 #1 (buffIcon onTop): 5 steady ticks must do 0 pin calls (got " .. (iconPinCalls - pinsOnTopSteady) .. ")")
        -- Opus R19 #2: Y-axis opposing -0.4/+0.4 separation on buff icons repairs to 480.4!
        iconTScaleVal, iconVScaleVal, iconUIScaleVal = 1.0, 1.0, 1.0
        currentEssentialViewer.left = 100
        currentEssentialViewer.bottom = 200
        currentEssentialViewer.height = 40 -- TOP = 240
        ns.CDMBuffLayout.LayoutIcons()
        assert(iconViewer.points[1] and math.abs(iconViewer.points[1][5] - 240) <= 0.05, "precondition opposing icon Y")
        iconViewer:ClearAllPoints()
        iconViewer:SetPoint("BOTTOM", env.UIParent, "BOTTOMLEFT", 200, 239.6) -- -0.4 Y
        currentEssentialViewer.bottom = 200.4 -- +0.4 Y -> desired 240.4 (0.8 separation!)
        now = now + 2
        iconOnUpdate(iconViewer, 1.0)
        assert(iconViewer.points[1] and math.abs(iconViewer.points[1][5] - 240.4) <= 0.05,
            ("Opus R19 #2 (buffIcon Y): opposing -0.4/+0.4 Y separation must repair to 240.4 (got %s)"):format(
                tostring(iconViewer.points[1] and iconViewer.points[1][5])))
        buffSettings.anchorPlacement = savedIconPlacement
        currentEssentialViewer.bottom = 200
        -- Astra R19 Standards #3: Secret X offset during originalPoints capture with rejecting SetPoint sink
        -- MUST reject corrupt original points and never strand viewer at 0 points when disabling anchor!
        do
            local origVbs = ns.Helpers.CreateStateTable -- locate fresh viewer via new icon viewer swap? No, clear & test on a fresh stub!
            local _ = origVbs
            local savedViewerFn = env.QUI_GetCDMViewerFrame
            local origCapViewer = makeWidget({
                name = "BuffIconOrigCapViewer",
                points = { { "CENTER", env.UIParent, "CENTER", 55, 66 } },
            })
            local secOrigMode = true
            local origGetPtCap = origCapViewer.GetPoint
            function origCapViewer:GetPoint(idx)
                local pt, rel, rpt, x, y = origGetPtCap(self, idx)
                if secOrigMode then
                    return pt, rel, rpt, makeSecret("origX"), y
                end
                return pt, rel, rpt, x, y
            end
            local origSetPtCap = origCapViewer.SetPoint
            function origCapViewer:SetPoint(pt, rel, rpt, x, y)
                if env.issecretvalue(x) or env.issecretvalue(y) then
                    error("reject secret SetPoint")
                end
                return origSetPtCap(self, pt, rel, rpt, x, y)
            end
            env.QUI_GetCDMViewerFrame = function(which)
                if which == "buffIcon" then return origCapViewer end
                return savedViewerFn(which)
            end
            essRestrictedNow = false
            buffSettings.anchorTo = "essential"
            ns.CDMBuffLayout.LayoutIcons() -- secret X in originalPoints MUST abort before overwriting points!
            assert(origCapViewer:GetNumPoints() == 1,
                "Astra R19 Standards #3: secret X in originalPoints capture must not clear viewer points")
            buffSettings.anchorTo = "disabled"
            for _ = 1, 5 do
                ns.CDMBuffLayout.LayoutIcons()
            end
            assert(origCapViewer:GetNumPoints() == 1,
                "Astra R19 Standards #3: disabling anchor after rejected secret originalPoints must never strand at 0 points")
            secOrigMode = false
            buffSettings.anchorTo = "essential"
            ns.CDMBuffLayout.LayoutIcons()
            assert(origCapViewer.points[1] and origCapViewer.points[1][2] == currentEssentialViewer,
                "Astra R19 Standards #3: once originalPoints readable, anchor applies cleanly")
            buffSettings.anchorTo = "disabled"
            ns.CDMBuffLayout.LayoutIcons()
            assert(origCapViewer:GetNumPoints() == 1 and origCapViewer.points[1][4] == 55,
                "Astra R19 Standards #3: disabling anchor restores validated originalPoints (x=55)")
            env.QUI_GetCDMViewerFrame = savedViewerFn
            buffSettings.anchorTo = "essential"
            essRestrictedNow = true
        end
        -- Transition true -> false on SAME target switches back to relative anchor!
        buffSettings.anchorOffsetX = 10
        iconTScaleVal, iconVScaleVal, iconUIScaleVal = 1.0, 1.0, 1.0
        essRestrictedNow = false
        now = now + 2
        iconOnUpdate(iconViewer, 1.0)
        assert(iconViewer.points[1] and iconViewer.points[1][2] == currentEssentialViewer,
            "Astra R16 P2 #3: IsAnchoringRestricted true->false on same target must switch back to relative anchor")
        currentEssentialViewer.IsAnchoringRestricted = origEssRestr
        ns.Helpers.PinFrameToTargetAbsolute = origIconPin
        env.UIParent.GetEffectiveScale = origIconUIScale
        iconViewer.GetEffectiveScale = origIconVScale
        iconViewer.GetNumPoints = origIconNumPts

        -- Failed icon SetPoint on offset 10 -> 30, then revert back to 10 (old cached value!) MUST re-pin!
        local origIconSP = iconViewer.SetPoint
        local iconSpThrew = false
        iconViewer.SetPoint = function(self, ...)
            if not iconSpThrew then
                iconSpThrew = true
                error("one-shot buffIcon SetPoint failure")
            end
            return origIconSP(self, ...)
        end
        buffSettings.anchorOffsetX = 30
        now = now + 2
        iconOnUpdate(iconViewer, 1.0) -- ClearAllPoints empties iconViewer.points, SetPoint throws -> clears anchorCache!
        iconViewer.SetPoint = origIconSP
        assert(iconSpThrew and #iconViewer.points == 0, "failed buffIcon SetPoint left iconViewer unanchored")
        buffSettings.anchorOffsetX = 10 -- revert to PREVIOUSLY cached offset!
        now = now + 2
        iconOnUpdate(iconViewer, 1.0)
        assert(#iconViewer.points == 1 and iconViewer.points[1][2] == currentEssentialViewer
            and iconViewer.points[1][4] == 10,
            "Astra R8 P2 #3: reverting buffIcon offset after failed SetPoint must re-pin (stale anchorCache cleared)")

        -- 3.3d R10 (Astra R9 P1 #2, P2 #3, Standards P2; Opus R9 P2-2 M15/M17/M18 & Nit):
        -- (1) Failed SetPoint followed immediately by anchorTo="disabled" MUST restore originalPoints!
        iconSpThrew = false
        iconViewer.SetPoint = function(self, ...)
            if not iconSpThrew then
                iconSpThrew = true
                error("one-shot buffIcon SetPoint fail before disable")
            end
            return origIconSP(self, ...)
        end
        buffSettings.anchorOffsetX = 40
        now = now + 2
        iconOnUpdate(iconViewer, 1.0)
        iconViewer.SetPoint = origIconSP
        assert(iconSpThrew and #iconViewer.points == 0, "precondition: failed move left iconViewer with 0 points")
        buffSettings.anchorTo = "disabled"
        buffSettings.anchorOffsetX = 0
        now = now + 2
        iconOnUpdate(iconViewer, 1.0)
        assert(#iconViewer.points == 1 and iconViewer.points[1][1] == "CENTER"
            and iconViewer.points[1][2] == nil and iconViewer.points[1][4] == 0,
            "Astra R9 P1 #2: disabling anchoring after failed SetPoint must restore originalPoints")

        -- (2) Switching to a hidden target before disabling MUST ALSO restore originalPoints!
        --     AND re-showing the hidden target with same settings MUST re-pin (Opus R9 M17)!
        buffSettings.anchorTo = "essential"
        buffSettings.anchorOffsetX = 10
        now = now + 2
        iconOnUpdate(iconViewer, 1.0)
        assert(iconViewer.points[1] and iconViewer.points[1][2] == currentEssentialViewer and iconViewer.points[1][4] == 10)
        currentEssentialViewer.shown = false
        buffSettings.anchorOffsetX = 15
        now = now + 2
        iconOnUpdate(iconViewer, 1.0) -- hidden target clears anchorCache & sets anchorPending
        -- Re-show with PREVIOUS offset 10 WITHOUT moving iconViewer (pins M17: anchorCache cleared when target hidden!)
        local spBeforeHiddenReshow = iconViewer.setPointCalls
        buffSettings.anchorOffsetX = 10
        currentEssentialViewer.shown = true
        now = now + 2
        iconOnUpdate(iconViewer, 1.0)
        assert(iconViewer.setPointCalls == spBeforeHiddenReshow + 1
            and iconViewer.points[1] and iconViewer.points[1][2] == currentEssentialViewer and iconViewer.points[1][4] == 10,
            "Opus R9 M17: showing hidden target must re-pin cleanly even without physical drift (anchorCache cleared)")
        -- Now hide target, then disable anchoring -> MUST restore originalPoints!
        currentEssentialViewer.shown = false
        now = now + 2
        iconOnUpdate(iconViewer, 1.0)
        buffSettings.anchorTo = "disabled"
        buffSettings.anchorOffsetX = 0
        now = now + 2
        iconOnUpdate(iconViewer, 1.0)
        currentEssentialViewer.shown = true
        assert(#iconViewer.points == 1 and iconViewer.points[1][1] == "CENTER"
            and iconViewer.points[1][2] == nil and iconViewer.points[1][4] == 0,
            "Astra R9 P1 #2: disabling anchoring after switching to hidden target must restore originalPoints")

        -- (3) Physical drift WITHOUT ownership change: moved essential x=10 -> screen x=55 between ticks
        --     must repair back to essential x=10 on tick 1 and do 0 PixelRound/SetPoint on ticks 2..5!
        buffSettings.anchorTo = "essential"
        buffSettings.anchorOffsetX = 10
        now = now + 2
        iconOnUpdate(iconViewer, 1.0)
        iconViewer:ClearAllPoints()
        iconViewer:SetPoint("CENTER", env.UIParent, "CENTER", 55, 0)
        now = now + 2
        iconOnUpdate(iconViewer, 1.0)
        assert(iconViewer.points[1] and iconViewer.points[1][2] == currentEssentialViewer and iconViewer.points[1][4] == 10,
            "Astra R9 P2 #3: physical drift between ticks must repair back to essential x=10 on tick 1")
        local pxAfterDriftRepair = pixelRoundCalls
        local spAfterDriftRepair = iconViewer.setPointCalls
        for _ = 1, 4 do
            now = now + 2
            iconOnUpdate(iconViewer, 1.0)
        end
        assert(pixelRoundCalls == pxAfterDriftRepair and iconViewer.setPointCalls == spAfterDriftRepair,
            "Astra R9 P2 #3: ticks 2..5 after drift repair must do 0 PixelRound/SetPoint calls")
        -- Direct LayoutIcons() after drift must ALSO repair!
        iconViewer:ClearAllPoints()
        iconViewer:SetPoint("CENTER", env.UIParent, "CENTER", 77, 0)
        ns.CDMBuffLayout.LayoutIcons()
        assert(iconViewer.points[1] and iconViewer.points[1][2] == currentEssentialViewer and iconViewer.points[1][4] == 10,
            "Astra R9 P2 #3: direct LayoutIcons() must repair physical drift")

        -- (4) Between-ticks external ownership takeover WITHOUT calling LayoutIcons() (Astra R9 Standards P2 / Opus M15)!
        local extFrame2 = makeWidget({ shown = true })
        buffIconExternallyAnchored = true
        iconViewer:ClearAllPoints()
        iconViewer:SetPoint("CENTER", extFrame2, "CENTER", 88, 0)
        local spDuringExt2 = iconViewer.setPointCalls
        for _ = 1, 3 do
            now = now + 2
            iconOnUpdate(iconViewer, 1.0)
        end
        assert(iconViewer.setPointCalls == spDuringExt2 and iconViewer.points[1][2] == extFrame2,
            "Opus R9 M15: between-ticks external takeover (no LayoutIcons) must stay on external frame")
        buffIconExternallyAnchored = false
        now = now + 2
        iconOnUpdate(iconViewer, 1.0)
        assert(iconViewer.setPointCalls == spDuringExt2 + 1
            and iconViewer.points[1] and iconViewer.points[1][2] == currentEssentialViewer
            and iconViewer.points[1][4] == 10,
            "Opus R9 M15 / Astra R9 Standards P2: releasing between-ticks external takeover must re-pin cleanly")

        -- (5) Secret GetPoint return value (matching points, secret xOfs!) must NOT throw (Opus R9 M18) and must
        --     preserve the cache with 0 writes, both while secret and on the next readable tick (Astra R23 Spec P2 #3)!
        local origIconGP = iconViewer.GetPoint
        local secretGpReads = 0
        iconViewer.GetPoint = function()
            secretGpReads = secretGpReads + 1
            return "CENTER", currentEssentialViewer, "CENTER", makeSecret("secX"), 0
        end
        local spBeforeSecGP = iconViewer.setPointCalls
        now = now + 2
        local okSecGP, errSecGP = pcall(iconOnUpdate, iconViewer, 1.0)
        iconViewer.GetPoint = origIconGP
        assert(okSecGP, "Opus R9 M18: secret GetPoint return must not throw: " .. tostring(errSecGP))
        assert(secretGpReads >= 1, "precondition: fallback tick must have read the secret GetPoint")
        now = now + 2
        iconOnUpdate(iconViewer, 1.0)
        assert(iconViewer.setPointCalls == spBeforeSecGP,
            "Opus R9 M18 / Astra R23 Spec P2 #3: secret GetPoint return must preserve the cache with 0 writes")

        -- (6) R11 (Astra R10 P1 #2, P2 #5; Opus R10 offset-only drift):
        --     (a) Offset-only drift (SAME relTo=currentEssentialViewer, x=10 -> x=55) MUST repair back to x=10!
        iconViewer:ClearAllPoints()
        iconViewer:SetPoint("CENTER", currentEssentialViewer, "CENTER", 55, 0)
        now = now + 2
        iconOnUpdate(iconViewer, 1.0)
        assert(iconViewer.points[1] and iconViewer.points[1][2] == currentEssentialViewer
            and iconViewer.points[1][4] == 10,
            "Opus R10: offset-only drift on same anchorFrame must repair x=55 -> x=10")

        --     (b) One-shot GetPoint(1) error during direct LayoutIcons() MUST NOT wedge isIconLayoutRunning!
        local gpThrew = false
        iconViewer.GetPoint = function(self, idx)
            if not gpThrew then
                gpThrew = true
                error("one-shot GetPoint failure inside LayoutIcons")
            end
            return origIconGP(self, idx)
        end
        ns.CDMBuffLayout.LayoutIcons()
        iconViewer.GetPoint = origIconGP
        assert(gpThrew, "precondition: GetPoint threw during direct LayoutIcons")
        buffSettings.anchorOffsetX = 30
        now = now + 2
        iconOnUpdate(iconViewer, 1.0)
        assert(iconViewer.points[1] and iconViewer.points[1][2] == currentEssentialViewer
            and iconViewer.points[1][4] == 30,
            "Astra R10 P1 #2: failed GetPoint probe during LayoutIcons must not wedge isIconLayoutRunning (offset 30 applied)")
        --     (b2) GetPoint(1) error during the 1 Hz OnUpdate probe (NeedsBuffIconAnchorRetry) must NOT throw or
        --          write (Astra R23 Spec P2 #3), AND the next readable tick must still repair the drift x=99->30!
        iconViewer:ClearAllPoints()
        iconViewer:SetPoint("CENTER", currentEssentialViewer, "CENTER", 99, 0)
        local tickGpFails = 0
        iconViewer.GetPoint = function()
            tickGpFails = tickGpFails + 1
            error("GetPoint failure inside OnUpdate")
        end
        local spBeforeGpFail = iconViewer.setPointCalls
        now = now + 2
        iconOnUpdate(iconViewer, 1.0)
        iconViewer.GetPoint = origIconGP
        assert(tickGpFails >= 1 and iconViewer.setPointCalls == spBeforeGpFail,
            "Astra R10 P1 #2 / Astra R23 Spec P2 #3: failed GetPoint probe during 1 Hz OnUpdate must do 0 writes")
        now = now + 2
        iconOnUpdate(iconViewer, 1.0)
        assert(iconViewer.points[1] and iconViewer.points[1][4] == 30,
            "Astra R10 P1 #2 / Opus R11-6: first readable GetPoint after a failed probe must re-pin x=99->30")

        --     (b3) One-shot error inside LayoutBuffIconsBody (e.g. QUI_SetCDMViewerBounds) during CheckIconChanges
        --          (after UpdateIconState already committed offset 36!) MUST NOT wedge isIconLayoutRunning AND
        --          MUST call InvalidateIconState() so the next fallback tick recovers with unchanged settings & count!
        buffSettings.anchorOffsetX = 35
        now = now + 2
        iconOnUpdate(iconViewer, 1.0)
        local boundsThrew = false
        local origSetBounds = env.QUI_SetCDMViewerBounds
        env.QUI_SetCDMViewerBounds = function(...)
            if not boundsThrew then
                boundsThrew = true
                error("one-shot QUI_SetCDMViewerBounds failure inside LayoutBuffIconsBody")
            end
            if origSetBounds then return origSetBounds(...) end
        end
        local boundsRecovered = false
        buffSettings.anchorOffsetX = 36
        now = now + 2
        iconOnUpdate(iconViewer, 1.0) -- UpdateIconState commits 36, LayoutBuffIconsBody pins 36 then throws before SyncIconState!
        env.QUI_SetCDMViewerBounds = function(...)
            boundsRecovered = true
            if origSetBounds then return origSetBounds(...) end
        end
        assert(boundsThrew, "precondition: QUI_SetCDMViewerBounds threw inside LayoutBuffIconsBody")
        -- Unchanged settings & count on next fallback tick MUST still invoke LayoutBuffIcons because InvalidateIconState ran!
        now = now + 2
        iconOnUpdate(iconViewer, 1.0)
        env.QUI_SetCDMViewerBounds = origSetBounds
        assert(boundsRecovered and iconViewer.points[1] and iconViewer.points[1][2] == currentEssentialViewer
            and iconViewer.points[1][4] == 36,
            "Astra R11 P1 #1: failed LayoutBuffIconsBody must reset running flag and invalidate lastIconState for fallback recovery")

        --     (b4) R12/R13 (Astra R11 P1 #1, Opus R12 P2-2 / M02): Direct LayoutIcons() with 2 icons holding
        --          settings CONSTANT (iconSize=42) MUST commit count=2 via SyncIconState, so hiding 1 icon
        --          restores width=42 & X=0 on the next fallback tick (not stale width=86)!
        local bi1 = makeWidget({ shown = true, width = 42, height = 42 })
        local bi2 = makeWidget({ shown = false, width = 42, height = 42 })
        iconPool[1], iconPool[2] = bi1, bi2
        buffSettings.iconSize = 42
        buffSettings.padding = 2
        now = now + 2
        iconOnUpdate(iconViewer, 1.0)
        assert(iconViewer.width == 42 and bi1.points[1] and bi1.points[1][4] == 0,
            "precondition: 1 icon at size 42 lays out width=42 x=0")
        bi2.shown = true
        ns.CDMBuffLayout.LayoutIcons()
        assert(iconViewer.width == 86 and bi1.points[1] and bi1.points[1][4] == -22,
            ("precondition: direct LayoutIcons with 2 icons at constant size 42 gives width=86 x=-22 (got w=%s x=%s)"):format(
                tostring(iconViewer.width), tostring(bi1.points[1] and bi1.points[1][4])))
        bi2.shown = false
        now = now + 2
        iconOnUpdate(iconViewer, 1.0)
        assert(iconViewer.width == 42 and bi1.points[1] and bi1.points[1][4] == 0,
            ("Opus R12 P2-2 (M02): hiding 1 icon after constant-settings direct LayoutIcons(2) must restore width=42 x=0 on fallback tick (got w=%s x=%s)"):format(
                tostring(iconViewer.width), tostring(bi1.points[1] and bi1.points[1][4])))
        iconPool[1], iconPool[2] = nil, nil
        buffSettings.iconSize = 42

        --     (b4b) R13/R14 (Opus R12/R13 P2-1 + Nits #1/#2/#4, Astra R12/R13 P2 #1 + Standards P2):
        --           Native engine (ns._cdmBoot set) WITH a visible custom icon in pool AND a functioning
        --           GetCore/GetHUDFrameLevel MUST settle to 0 PixelRound AND 0 SetFrameLevel across 60 ticks,
        --           respect 1.0s fallback interval when AuraEvents exists, react to anchor setting changes,
        --           AND trigger legacy layout immediately upon _cdmBoot teardown!
        do
            local visBootIcon = makeWidget({ shown = true, width = 42, height = 42 })
            iconPool[1] = visBootIcon
            local savedGetHUD = ns.Addon.GetHUDFrameLevel
            ns.Addon.GetHUDFrameLevel = function(_, prio) return 200 + (prio or 0) end
            harnessCore = ns.Addon
            ns._cdmBoot = {}
            buffSettings.anchorTo = "essential"
            buffSettings.anchorOffsetX = 14
            ns.CDMBuffLayout.LayoutIcons()
            local prCalls, flCalls, bootPoolReads = 0, 0, 0
            local origPR = ns.Addon.PixelRound
            local origSFL = iconViewer.SetFrameLevel
            local origBootGetPool = ns.CDMIconFactory.GetIconPool
            ns.Addon.PixelRound = function(self, val, fr)
                prCalls = prCalls + 1
                return origPR(self, val, fr)
            end
            iconViewer.SetFrameLevel = function(self, lvl)
                flCalls = flCalls + 1
                if origSFL then return origSFL(self, lvl) end
            end
            ns.CDMIconFactory.GetIconPool = function(self, key)
                bootPoolReads = bootPoolReads + 1
                return origBootGetPool(self, key)
            end
            for _ = 1, 60 do
                now = now + 2
                iconOnUpdate(iconViewer, 1.0)
            end
            assert(prCalls == 0 and flCalls == 0 and bootPoolReads == 0,
                ("Opus/Astra R13/R14 P2-1: 60 steady ticks under ns._cdmBoot with visible icon & HUD getter must do 0 PixelRound, 0 SetFrameLevel & 0 GetIconPool (got %d/%d/%d)"):format(
                    prCalls, flCalls, bootPoolReads))
            -- Astra R14 Standards (native-hook pool scanning): iconAuraCoalesce under _cdmBoot + _cdmReanchorHooks
            -- MUST delegate to MarkDirty("buff") and skip GetIconPool completely!
            local markDirtyCalls, markDirtyKey = 0, nil
            ns._cdmReanchorHooks = {
                MarkDirty = function(_, k)
                    markDirtyCalls = markDirtyCalls + 1
                    markDirtyKey = k
                end,
            }
            for _, cb in ipairs(auraCallbacks.player or {}) do cb("player") end
            if iconCoalesceFrame.shown then
                iconCoalesceFrame.scripts.OnUpdate(iconCoalesceFrame, 0.016)
            end
            ns._cdmReanchorHooks = nil
            assert(markDirtyCalls == 1 and markDirtyKey == "buff" and bootPoolReads == 0,
                ("Astra R14 Standards: iconAuraCoalesce under _cdmBoot + _cdmReanchorHooks must call MarkDirty('buff') with 0 GetIconPool calls (got md=%d key=%s pool=%d)"):format(
                    markDirtyCalls, tostring(markDirtyKey), bootPoolReads))
            -- Opus R13 Nit #4: elapsed=0.25 with ns.AuraEvents present must NOT fire CheckIconChanges!
            buffSettings.anchorOffsetX = 16
            now = now + 2
            iconOnUpdate(iconViewer, 0.25)
            assert(iconViewer.points[1] and iconViewer.points[1][4] == 14,
                "Opus R13 Nit #4: 0.25s tick with AuraEvents present must wait for 1.0s fallback interval")
            now = now + 2
            iconOnUpdate(iconViewer, 0.75) -- completes 1.0s interval
            assert(iconViewer.points[1] and iconViewer.points[1][4] == 16 and flCalls >= 1,
                "ns._cdmBoot anchor offset change 14->16 must apply at 1.0s interval and reach SetFrameLevel")
            ns.Addon.PixelRound = origPR
            iconViewer.SetFrameLevel = origSFL
            ns.CDMIconFactory.GetIconPool = origBootGetPool
            harnessCore = nil
            ns.Addon.GetHUDFrameLevel = savedGetHUD
            -- Opus R13 Nit #2 + Astra Standards P2: tearing down _cdmBoot with unchanged settings/count MUST
            -- re-run legacy layout (restoring iconViewer.width from 999 to 42)!
            iconPool[1] = nil -- count=0 matches boot count=0 so ONLY engineOwned flip triggers relayout!
            iconViewer.width = 999
            ns._cdmBoot = nil
            now = now + 2
            iconOnUpdate(iconViewer, 1.0)
            assert(iconViewer.width == 42,
                "Opus R13 Nit #2 / Astra Standards P2: clearing _cdmBoot with count=0 must flip engineOwned and run legacy layout (got w="
                    .. tostring(iconViewer.width) .. ")")
        end

        --     (b4d) R14 (Astra R13 P2 #3): Ownership preserved during Edit Mode AND across failed restore!
        do
            local emViewer = makeWidget({ shown = true, width = 42, height = 42,
                points = { { "CENTER", nil, "CENTER", 0, 0 } } })
            local prevIV = iconViewer
            iconViewer = emViewer
            buffSettings.enabled = true
            buffSettings.anchorTo = "essential"
            buffSettings.anchorOffsetX = 10
            ns.CDMBuffLayout.Refresh()
            assert(emViewer.points[1] and emViewer.points[1][4] == 10, "precondition: anchored at offset 10")
            -- (1) Enter Edit Mode while disabling anchor -> exit Edit Mode -> restore MUST still run!
            editModeActive = true
            buffSettings.anchorTo = "disabled"
            ns.CDMBuffLayout.Refresh()
            editModeActive = false
            now = now + 2
            iconOnUpdate(emViewer, 1.0)
            assert(emViewer.points[1] and emViewer.points[1][4] == 0,
                "Astra R13 P2 #3a: Edit Mode must preserve anchor ownership so disabling anchor restores offset 0 after exit (got "
                    .. tostring(emViewer.points[1] and emViewer.points[1][4]) .. ")")
            -- (2) Transient SetPoint failure during originalPoints restore (after ClearAllPoints!) MUST retain ownership & retry!
            buffSettings.anchorTo = "essential"
            buffSettings.anchorOffsetX = 10
            ns.CDMBuffLayout.Refresh()
            assert(emViewer.points[1] and emViewer.points[1][4] == 10, "precondition: re-anchored at offset 10")
            local origEmSetPt = emViewer.SetPoint
            local restoreThrew = false
            emViewer.SetPoint = function(self, ...)
                if not restoreThrew then
                    restoreThrew = true
                    error("transient restore SetPoint error")
                end
                return origEmSetPt(self, ...)
            end
            buffSettings.anchorTo = "disabled"
            ns.CDMBuffLayout.Refresh()
            emViewer.SetPoint = origEmSetPt
            assert(restoreThrew and emViewer.points[1] and emViewer.points[1][4] == 10,
                "precondition: failed restore rolled back to previous anchor instead of leaving viewer unanchored")
            now = now + 2
            iconOnUpdate(emViewer, 1.0)
            assert(emViewer.points[1] and emViewer.points[1][4] == 0,
                "Astra R13 P2 #3b: failed anchor restore must retain ownership and retry on next tick to restore offset 0 (got "
                    .. tostring(emViewer.points[1] and emViewer.points[1][4]) .. ")")
            -- (3) R23 (Astra R22 P3 + Opus R22 M3c): nil, throwing, and secret GetNumPoints during restore rollback capture
            --     MUST defer ClearAllPoints() (0 clears) and preserve current anchor until readable!
            for _, gnpMode in ipairs({ "nil", "throw", "secret" }) do
                buffSettings.anchorTo = "essential"
                buffSettings.anchorOffsetX = 10
                ns.CDMBuffLayout.Refresh()
                assert(emViewer.points[1] and emViewer.points[1][4] == 10, "precondition R23 rollback (" .. gnpMode .. ")")
                local origGNP = emViewer.GetNumPoints
                local origCAP = emViewer.ClearAllPoints
                local capCalls = 0
                emViewer.ClearAllPoints = function(self)
                    capCalls = capCalls + 1
                    return origCAP(self)
                end
                emViewer.GetNumPoints = function()
                    if gnpMode == "nil" then return nil end
                    if gnpMode == "throw" then error("throwing GetNumPoints") end
                    return makeSecret("secRollbackNumPts")
                end
                buffSettings.anchorTo = "disabled"
                ns.CDMBuffLayout.Refresh()
                emViewer.GetNumPoints = origGNP
                emViewer.ClearAllPoints = origCAP
                assert(capCalls == 0 and emViewer.points[1] and emViewer.points[1][4] == 10,
                    ("R23 (%s): unreadable/nil GetNumPoints during restore must defer ClearAllPoints (clears=%d x=%s)"):format(
                        gnpMode, capCalls, tostring(emViewer.points[1] and emViewer.points[1][4])))
                now = now + 2
                iconOnUpdate(emViewer, 1.0)
                assert(emViewer.points[1] and emViewer.points[1][4] == 0,
                    "R23 (" .. gnpMode .. "): restore must succeed once GetNumPoints is readable")
            end
            buffSettings.anchorTo = "essential"
            iconViewer = prevIV
        end

        --     (b4c) R13 (Astra R12 P2 #3 + Opus M05): Disabling styling (enabled=false) AND anchoring (anchorTo="disabled")
        --           together MUST restore viewer originalPoints (offset 0) both via Refresh() AND via fallback ticks,
        --           AND re-enabling styling MUST relayout immediately!
        do
            local disViewer = makeWidget({ shown = true, width = 42, height = 42,
                points = { { "CENTER", nil, "CENTER", 0, 0 } } })
            local prevIV = iconViewer
            iconViewer = disViewer
            buffSettings.enabled = true
            buffSettings.anchorTo = "essential"
            buffSettings.anchorOffsetX = 10
            ns.CDMBuffLayout.Refresh()
            assert(disViewer.points[1] and disViewer.points[1][2] == currentEssentialViewer
                and disViewer.points[1][4] == 10, "precondition: anchored to offset 10")
            buffSettings.enabled = false
            buffSettings.anchorTo = "disabled"
            ns.CDMBuffLayout.Refresh()
            assert(disViewer.points[1] and disViewer.points[1][4] == 0,
                "Astra R12 P2 #3 (Refresh): disabling styling + anchoring together must restore original offset 0 (got "
                    .. tostring(disViewer.points[1] and disViewer.points[1][4]) .. ")")
            -- Fallback-tick variant (without calling Refresh directly):
            buffSettings.enabled = true
            buffSettings.anchorTo = "essential"
            buffSettings.anchorOffsetX = 10
            now = now + 2
            iconOnUpdate(disViewer, 1.0)
            assert(disViewer.points[1] and disViewer.points[1][4] == 10, "precondition: re-enabled anchor offset 10")
            buffSettings.enabled = false
            buffSettings.anchorTo = "disabled"
            now = now + 2
            iconOnUpdate(disViewer, 1.0)
            assert(disViewer.points[1] and disViewer.points[1][4] == 0,
                "Astra R12 P2 #3 (fallback tick): disabling styling + anchoring together must restore original offset 0 (got "
                    .. tostring(disViewer.points[1] and disViewer.points[1][4]) .. ")")
            -- Re-enabling styling with UNCHANGED settings (same anchorTo="essential", same count=0) after direct
            -- LayoutIcons() while disabled MUST relayout on next tick (kills Opus M05)!
            buffSettings.enabled = true
            buffSettings.anchorTo = "essential"
            buffSettings.anchorOffsetX = 10
            now = now + 2
            iconOnUpdate(disViewer, 1.0)
            assert(disViewer.points[1] and disViewer.points[1][2] == currentEssentialViewer
                and disViewer.points[1][4] == 10, "precondition: enabled at offset 10")
            buffSettings.enabled = false
            ns.CDMBuffLayout.LayoutIcons() -- calls LayoutBuffIconsBody's InvalidateIconState() without changing anchorTo!
            disViewer.width = 999
            buffSettings.enabled = true
            now = now + 2
            iconOnUpdate(disViewer, 1.0)
            assert(disViewer.width == 42,
                "Opus R12 M05: re-enabling styling with unchanged settings after direct disabled LayoutIcons must relayout (got w="
                    .. tostring(disViewer.width) .. ")")
            buffSettings.anchorTo = "essential"
            iconViewer = prevIV
        end

        --     (b5) R12 (Astra R11 P2 #3): Incomplete anchor error recovery in CheckIconChanges & ApplyBuffIconAnchor:
        --          (i) Transient target IsShown() throw while offset changes 12->19 must NOT escape and must recover to 19!
        buffSettings.anchorOffsetX = 12
        now = now + 2
        iconOnUpdate(iconViewer, 1.0)
        assert(iconViewer.points[1] and iconViewer.points[1][4] == 12)
        local origEssShown = currentEssentialViewer.IsShown
        local shownThrew = false
        currentEssentialViewer.IsShown = function(self)
            if not shownThrew then
                shownThrew = true
                error("transient target IsShown error")
            end
            return origEssShown(self)
        end
        buffSettings.anchorOffsetX = 19
        now = now + 2
        local okShownTick, errShownTick = pcall(iconOnUpdate, iconViewer, 1.0)
        currentEssentialViewer.IsShown = origEssShown
        assert(okShownTick and shownThrew, "Astra R11 P2 #3: transient target IsShown throw must not escape: " .. tostring(errShownTick))
        now = now + 2
        iconOnUpdate(iconViewer, 1.0)
        assert(iconViewer.points[1] and iconViewer.points[1][4] == 19,
            "Astra R11 P2 #3: offset 12->19 must apply on next tick after transient target IsShown failure (got "
                .. tostring(iconViewer.points[1] and iconViewer.points[1][4]) .. ")")
        -- Secret target IsShown() must be treated as unavailable (not crash with secret truth-test) and recover when plain!
        local secretShownOnce = true
        currentEssentialViewer.IsShown = function(self)
            if secretShownOnce then
                secretShownOnce = false
                return makeSecret("secTargetShown")
            end
            return origEssShown(self)
        end
        buffSettings.anchorOffsetX = 21
        now = now + 2
        local okSecShown, errSecShown = pcall(iconOnUpdate, iconViewer, 1.0)
        currentEssentialViewer.IsShown = origEssShown
        assert(okSecShown and not secretShownOnce, "secret target IsShown must not crash: " .. tostring(errSecShown))
        assert(iconViewer.points[1] and iconViewer.points[1][4] == 19,
            "Astra R12 Standards P2: secret target IsShown must reject anchor write and keep intermediate offset 19 (got "
                .. tostring(iconViewer.points[1] and iconViewer.points[1][4]) .. ")")
        now = now + 2
        iconOnUpdate(iconViewer, 1.0)
        assert(iconViewer.points[1] and iconViewer.points[1][4] == 21,
            "secret target IsShown must recover to offset 21 once plain (got "
                .. tostring(iconViewer.points[1] and iconViewer.points[1][4]) .. ")")
        --          (ii) First-available-target originalPoints GetPoint throw inside CheckIconChanges:1790 must NOT escape,
        --               must NOT store empty originalPoints (intermediate offset stays 0!), must apply 24 on recovery,
        --               AND disabling anchorTo must restore original offset 0 (kills Astra Standards P2 + Opus M13)!
        local savedIconViewer = iconViewer
        local freshViewer = makeWidget({ shown = true, points = { { "CENTER", nil, "CENTER", 0, 0 } } })
        iconViewer = freshViewer
        buffSettings.anchorOffsetX = 24
        now = now + 2
        iconOnUpdate(freshViewer, 1.0) -- first tick with freshViewer while target hidden to seed lastIconState cleanly
        currentEssentialViewer.shown = false
        local freshViewer2 = makeWidget({ shown = true, points = { { "CENTER", nil, "CENTER", 0, 0 } } })
        iconViewer = freshViewer2
        now = now + 2
        iconOnUpdate(freshViewer2, 1.0) -- anchorPending=true, originalPoints still nil, lastIconState synced at offset 24!
        currentEssentialViewer.shown = true
        local origFreshGP = freshViewer2.GetPoint
        local freshGpThrew = false
        freshViewer2.GetPoint = function(self, idx)
            if not freshGpThrew then
                freshGpThrew = true
                error("first-available-target originalPoints GetPoint failure")
            end
            return origFreshGP(self, idx)
        end
        now = now + 2
        local okFirstGP, errFirstGP = pcall(iconOnUpdate, freshViewer2, 1.0)
        freshViewer2.GetPoint = origFreshGP
        assert(okFirstGP and freshGpThrew,
            "Astra R11 P2 #3: first-available-target GetPoint throw in CheckIconChanges must not escape: " .. tostring(errFirstGP))
        assert(freshViewer2.points[1] and freshViewer2.points[1][4] == 0,
            "Astra R12 Standards P2 / Opus M13: failed originalPoints capture must abort anchor write (keep intermediate offset 0, got "
                .. tostring(freshViewer2.points[1] and freshViewer2.points[1][4]) .. ")")
        now = now + 2
        iconOnUpdate(freshViewer2, 1.0)
        assert(freshViewer2.points[1] and freshViewer2.points[1][2] == currentEssentialViewer
            and freshViewer2.points[1][4] == 24,
            "Astra R11 P2 #3: fresh viewer must recover and pin to x=24 on next tick after originalPoints GetPoint failure")
        buffSettings.anchorTo = "disabled"
        now = now + 2
        iconOnUpdate(freshViewer2, 1.0)
        assert(freshViewer2.points[1] and freshViewer2.points[1][4] == 0,
            "Astra R12 Standards P2 / Opus M13: disabling anchor after recovered originalPoints capture must restore original offset 0 (got "
                .. tostring(freshViewer2.points[1] and freshViewer2.points[1][4]) .. ")")
        buffSettings.anchorTo = "essential"
        iconViewer = savedIconViewer

        --     (c) Direct LayoutIcons() at offset 20 after tick at offset 10, then settings revert to 10 ->
        --         next fallback tick MUST restore offset 10 (kills stale lastIconState after direct LayoutIcons)!
        buffSettings.anchorOffsetX = 10
        now = now + 2
        iconOnUpdate(iconViewer, 1.0)
        assert(iconViewer.points[1] and iconViewer.points[1][4] == 10)
        buffSettings.anchorOffsetX = 20
        ns.CDMBuffLayout.LayoutIcons()
        assert(iconViewer.points[1] and iconViewer.points[1][4] == 20, "precondition: direct LayoutIcons set x=20")
        buffSettings.anchorOffsetX = 10
        now = now + 2
        iconOnUpdate(iconViewer, 1.0)
        assert(iconViewer.points[1] and iconViewer.points[1][4] == 10,
            "Astra R10 P2 #5: reverting anchorOffsetX 20->10 after direct LayoutIcons must restore x=10 on fallback tick")

        --     (d) R21 (Opus R20 #1/#4 + Astra R20 P1 Spec): Protected buff icon offset change while target is unreadable
        --         preserves pin with 0 failing pins during direct LayoutIcons() & unreadable fallback ticks, AND recovers
        --         to the new offset (410 -> 440) on the first readable fallback tick!
        do
            local savedPinBI = ns.Helpers.PinFrameToTargetAbsolute
            local savedUIScaleBI = env.UIParent.GetEffectiveScale
            local savedIVScaleBI = iconViewer.GetEffectiveScale
            local savedIVNumPtsBI = iconViewer.GetNumPoints
            local savedEssProtBI = essentialProtected
            local savedEssViewerBI = currentEssentialViewer
            local protTargetBI = makeWidget({ shown = true, width = 200 }) -- center X = 400
            protTargetBI.left = 300
            protTargetBI.GetRight = function(self) return self.left + self.width end
            protTargetBI.GetTop = function() return 300 end
            protTargetBI.GetBottom = function() return 200 end
            protTargetBI.GetEffectiveScale = function() return 1.0 end
            env.UIParent.GetEffectiveScale = function() return 1.0 end
            iconViewer.GetEffectiveScale = function() return 1.0 end
            iconViewer.GetNumPoints = function(self) return #self.points end
            currentEssentialViewer = protTargetBI
            essentialProtected = true
            local biPinCalls = 0
            ns.Helpers.PinFrameToTargetAbsolute = function(frame, srcPt, target, tgtPt, ox, oy)
                biPinCalls = biPinCalls + 1
                local tL, tR = target:GetLeft(), target:GetRight()
                local tB, tT = target:GetBottom(), target:GetTop()
                if isSecretSentinel(tL) or isSecretSentinel(tR) or isSecretSentinel(tB) or isSecretSentinel(tT) then
                    return false
                end
                local px = (tL + tR) * 0.5 + (ox or 0)
                local py = (tB + tT) * 0.5 + (oy or 0)
                frame:ClearAllPoints()
                frame:SetPoint(srcPt, env.UIParent, "BOTTOMLEFT", px, py)
                return true, px, py
            end
            buffSettings.anchorTo = "essential"
            buffSettings.anchorPlacement = "center"
            buffSettings.anchorOffsetX = 10
            ns.CDMBuffLayout.LayoutIcons()
            assert(iconViewer.points[1] and math.abs(iconViewer.points[1][4] - 410) <= 0.05,
                "precondition R21 buffIcon: pinned at x=410 (got " .. tostring(iconViewer.points[1] and iconViewer.points[1][4]) .. ")")
            local origBILeft = protTargetBI.GetLeft
            protTargetBI.GetLeft = function() return makeSecret("biLeftSec") end
            buffSettings.anchorOffsetX = 40
            local pinsBeforeBI = biPinCalls
            ns.CDMBuffLayout.LayoutIcons() -- Opus M6: offset-agnostic preserve must do 0 failing pin calls!
            assert(biPinCalls == pinsBeforeBI and iconViewer.points[1] and math.abs(iconViewer.points[1][4] - 410) <= 0.05,
                "Opus R20 #4 (M6): buffIcon LayoutIcons with unreadable target & changed offset must preserve pin with 0 pin calls (got "
                    .. tostring(biPinCalls - pinsBeforeBI) .. ")")
            for _ = 1, 3 do
                now = now + 2
                iconOnUpdate(iconViewer, 1.0)
            end
            assert(biPinCalls == pinsBeforeBI and iconViewer.points[1] and math.abs(iconViewer.points[1][4] - 410) <= 0.05,
                "Opus R20 #1: unreadable fallback ticks must keep x=410 with 0 failing pin calls")
            protTargetBI.GetLeft = origBILeft
            now = now + 2
            iconOnUpdate(iconViewer, 1.0)
            assert(biPinCalls == pinsBeforeBI + 1 and iconViewer.points[1] and math.abs(iconViewer.points[1][4] - 440) <= 0.05,
                ("Opus R20 #1 / Astra R20 P1 Spec: buffIcon must recover to x=440 with 1 pin on first readable fallback tick (x=%s pins=%d)"):format(
                    tostring(iconViewer.points[1] and iconViewer.points[1][4]), biPinCalls - pinsBeforeBI))
            for _ = 1, 5 do
                now = now + 2
                iconOnUpdate(iconViewer, 1.0)
            end
            assert(biPinCalls == pinsBeforeBI + 1,
                "Opus R20 #1: subsequent readable fallback ticks must settle at 0 pins")
            -- Opus R21 P3 #3: Buff-icon preserve branch under BOTH secret AND throwing IsShown() with changed offset!
            local origBIShown = protTargetBI.IsShown
            protTargetBI.IsShown = function() return makeSecret("biShownSec") end
            buffSettings.anchorOffsetX = 55
            local pinsBeforeSecShowBI = biPinCalls
            ns.CDMBuffLayout.LayoutIcons()
            now = now + 2
            iconOnUpdate(iconViewer, 1.0)
            assert(biPinCalls == pinsBeforeSecShowBI and iconViewer.points[1] and math.abs(iconViewer.points[1][4] - 440) <= 0.05,
                "Opus R21 P3 #3: buffIcon preserve branch under secret IsShown must keep x=440 with 0 pins")
            protTargetBI.IsShown = function() error("biShownThrow") end
            ns.CDMBuffLayout.LayoutIcons()
            assert(biPinCalls == pinsBeforeSecShowBI and iconViewer.points[1] and math.abs(iconViewer.points[1][4] - 440) <= 0.05,
                "Opus R21 P3 #3: buffIcon preserve branch under throwing IsShown must keep x=440 with 0 pins")
            protTargetBI.IsShown = origBIShown
            now = now + 2
            iconOnUpdate(iconViewer, 1.0)
            assert(biPinCalls == pinsBeforeSecShowBI + 1 and iconViewer.points[1] and math.abs(iconViewer.points[1][4] - 455) <= 0.05,
                "Opus R21 P3 #3: buffIcon must recover to x=455 on first readable fallback tick after secret/throwing IsShown")
            buffSettings.anchorOffsetX = 40
            ns.CDMBuffLayout.LayoutIcons()
            -- Astra R20/R21 P2 Standards (Unsafe anchor restoration: inaccessible relativeTo at capture & restore,
            -- failed rollback capture deferring ClearAllPoints, AND rejecting SetPoint rolling back!)
            local savedCanAccessBI = env.canaccesstable
            local blockedRel = setmetatable({}, { __index = function() error("forbidden relTo") end })
            local relBlocked = true
            env.canaccesstable = function(t) return not (relBlocked and t == blockedRel) end
            local savedIVForRest = iconViewer
            local capViewer = makeWidget({ shown = true, width = 42, height = 42,
                points = { { "CENTER", blockedRel, "CENTER", 5, 5 } } })
            capViewer.GetEffectiveScale = function() return 1.0 end
            capViewer.GetNumPoints = function(self) return #self.points end
            iconViewer = capViewer
            ns.CDMBuffLayout.LayoutIcons()
            assert(capViewer.points[1] and capViewer.points[1][2] == blockedRel,
                "Astra R20 P2 Standards: inaccessible relativeTo during originalPoints capture must abort anchoring")
            -- Valid capture, then relativeTo becomes inaccessible OR rollback capture fails OR SetPoint rejects -> never 0 points!
            relBlocked = false
            local restViewer = makeWidget({ shown = true, width = 42, height = 42,
                points = { { "CENTER", blockedRel, "CENTER", 5, 5 } } })
            restViewer.GetEffectiveScale = function() return 1.0 end
            restViewer.GetNumPoints = function(self) return #self.points end
            iconViewer = restViewer
            ns.CDMBuffLayout.LayoutIcons()
            assert(restViewer.points[1] and restViewer.points[1][2] == env.UIParent,
                "precondition Astra R20 restore: anchored cleanly")
            relBlocked = true
            buffSettings.anchorTo = "disabled"
            local clearsBeforeRelBlocked = restViewer.clearPointCalls
            ns.CDMBuffLayout.LayoutIcons()
            assert(#restViewer.points >= 1 and restViewer.clearPointCalls == clearsBeforeRelBlocked,
                "Astra R20 P2 / Opus R21 P3 #4: inaccessible saved relativeTo on disable must abort BEFORE ClearAllPoints")
            relBlocked = false
            local origRestSetPoint = restViewer.SetPoint
            local rejectOrigRel = true
            restViewer.SetPoint = function(self, pt, rel, relPt, x, y)
                if rejectOrigRel and rel == blockedRel then error("SetPoint rejected relativeTo") end
                return origRestSetPoint(self, pt, rel, relPt, x, y)
            end
            -- Astra R21 #3: throwing current GetPoint during rollback capture MUST defer restore BEFORE ClearAllPoints!
            local origRestGetPoint = restViewer.GetPoint
            restViewer.GetPoint = function() error("throwing current GetPoint during rollback capture") end
            local clearsBeforeThrowGP = restViewer.clearPointCalls
            ns.CDMBuffLayout.LayoutIcons()
            assert(#restViewer.points >= 1 and restViewer.clearPointCalls == clearsBeforeThrowGP,
                "Astra R21 #3: failed rollback capture (throwing GetPoint) must defer restore without calling ClearAllPoints")
            restViewer.GetPoint = origRestGetPoint
            ns.CDMBuffLayout.LayoutIcons()
            assert(#restViewer.points >= 1,
                "Astra R20 P2 Standards: rejecting SetPoint during restore must roll back and never leave 0 anchors")
            rejectOrigRel = false
            now = now + 2
            iconOnUpdate(restViewer, 1.0)
            assert(restViewer.points[1] and restViewer.points[1][2] == blockedRel and restViewer.points[1][4] == 5,
                "Astra R20 P2 Standards: once SetPoint succeeds, fallback tick restores original point")
            iconViewer = savedIVForRest
            env.canaccesstable = savedCanAccessBI
            -- Astra R20 P2 Standards + Opus R21 P3 #4: throwing IsShown on iconViewer in OnUpdate, AuraEvents, AND iconAuraCoalesce!
            local savedIVShown = iconViewer.IsShown
            iconViewer.IsShown = function() error("throwing iconViewer IsShown") end
            local okIVTick, errIVTick = pcall(iconOnUpdate, iconViewer, 1.0)
            assert(okIVTick, "Astra R20 P2 Standards: throwing iconViewer:IsShown in OnUpdate must not escape: " .. tostring(errIVTick))
            local okIVAura, errIVAura = pcall(function()
                for _, cb in ipairs(auraCallbacks.player or {}) do cb("player") end
            end)
            assert(okIVAura, "Astra R20 P2 Standards: throwing viewer:IsShown in AuraEvents callback must not escape: " .. tostring(errIVAura))
            iconCoalesceFrame.shown = true
            local okIVCoal, errIVCoal = pcall(iconCoalesceFrame.scripts.OnUpdate, iconCoalesceFrame, 0.016)
            assert(okIVCoal, "Opus R21 P3 #4: throwing iconViewer:IsShown in iconAuraCoalesce OnUpdate must not escape: " .. tostring(errIVCoal))
            iconViewer.IsShown = savedIVShown
            buffSettings.anchorTo = "essential"
            ns.Helpers.PinFrameToTargetAbsolute = savedPinBI
            env.UIParent.GetEffectiveScale = savedUIScaleBI
            iconViewer.GetEffectiveScale = savedIVScaleBI
            iconViewer.GetNumPoints = savedIVNumPtsBI
            essentialProtected = savedEssProtBI
            currentEssentialViewer = savedEssViewerBI
        end

        buffSettings.anchorOffsetX = 0
        buffSettings.anchorTo = "disabled"
        now = now + 2
        iconOnUpdate(iconViewer, 1.0)
    end
    pass("3.3b obsolete anchor retry, target replacement, moving protected target, and ownership/fail recovery verified")

    -- 3.5 Recent AuraEvents sync suppresses redundant 1.0s fallback scan within 1.0s
    local poolCountReads = 0
    ns.CDMIconFactory.GetIconPool = function()
        poolCountReads = poolCountReads + 1
        return iconPool
    end
    ns.CDMBuffLayout.LayoutIcons() -- records lastIconAuraSyncAt = now
    local readsAfterLayout = poolCountReads
    now = now + 0.5 -- < 1.0s since last layout
    iconOnUpdate(iconViewer, 1.0)
    assert(poolCountReads == readsAfterLayout,
        "1.0s fallback must skip CheckIconChanges if layout synced < 1.0s ago")
    pass("3.4 recent icon sync suppresses redundant fallback poll")

    -- 3.6 barAuraCoalesce fingerprint gating on player UNIT_AURA
    local function firePlayerBarAura()
        for _, cb in ipairs(auraCallbacks.player or {}) do cb("player") end
        if barCoalesceFrame.shown then
            barCoalesceFrame.scripts.OnUpdate(barCoalesceFrame, 0.016)
        end
    end

    local function makeNativeBarChild(cid, lidx, shown, isActive, linkedSpellID)
        local child = makeWidget({ shown = shown, objectType = "Frame" })
        child.cooldownID = cid
        child.layoutIndex = lidx
        child.isActive = isActive
        child.cooldownInfo = { spellID = cid, linkedSpellID = linkedSpellID }
        child.Bar = makeWidget({ shown = true, objectType = "StatusBar" })
        return child
    end

    local refreshesBefore = barRefreshCalls
    -- 0 tracked bars: 50 unrelated player UNIT_AURA events -> ZERO LayoutBuffBars calls
    for _ = 1, 50 do firePlayerBarAura() end
    assert(barRefreshCalls == refreshesBefore,
        "50 player UNIT_AURA events with 0 unchanged tracked bars must trigger 0 LayoutBuffBars")

    -- Adding a tracked bar child -> triggers 1 LayoutBuffBars
    local child1 = makeNativeBarChild(8001, 1, false, false, nil)
    nativeChildren[1] = child1
    firePlayerBarAura()
    assert(barRefreshCalls == refreshesBefore + 1,
        "adding a tracked bar child must trigger LayoutBuffBars once")

    -- 30 unrelated player UNIT_AURA events while child1 is unchanged -> ZERO calls
    for _ = 1, 30 do firePlayerBarAura() end
    assert(barRefreshCalls == refreshesBefore + 1,
        "30 player UNIT_AURA events with unchanged child1 must trigger 0 LayoutBuffBars")

    -- Toggling child1 shown -> triggers 1 LayoutBuffBars
    child1.shown = true
    firePlayerBarAura()
    assert(barRefreshCalls == refreshesBefore + 2,
        "changing child shown state must trigger LayoutBuffBars")

    -- Changing child1 linkedSpellID -> triggers 1 LayoutBuffBars
    child1.cooldownInfo.linkedSpellID = 999001
    firePlayerBarAura()
    assert(barRefreshCalls == refreshesBefore + 3,
        "changing child linkedSpellID must trigger LayoutBuffBars")

    -- Independent snapshot input tests: layoutIndex, isActive, linkedSpellIDs list, name,
    -- autoWidth anchor resize, removing last bar, and unavailable QUI viewer recovery!
    child1.layoutIndex = 2
    firePlayerBarAura()
    assert(barRefreshCalls == refreshesBefore + 4,
        "layoutIndex-only change must trigger LayoutBuffBars")

    child1.isActive = true
    firePlayerBarAura()
    assert(barRefreshCalls == refreshesBefore + 5,
        "isActive-only change must trigger LayoutBuffBars")

    child1.cooldownInfo.linkedSpellIDs = { 2222 }
    firePlayerBarAura()
    assert(barRefreshCalls == refreshesBefore + 6,
        "adding spell to linkedSpellIDs list must trigger LayoutBuffBars")

    -- M19: same-length element change inside linkedSpellIDs MUST trigger LayoutBuffBars!
    child1.cooldownInfo.linkedSpellIDs = { 3333 }
    firePlayerBarAura()
    assert(barRefreshCalls == refreshesBefore + 7,
        "changing element inside same-length linkedSpellIDs must trigger LayoutBuffBars (M19)")

    -- auraInstanceID change MUST trigger LayoutBuffBars!
    child1.cooldownInfo.auraInstanceID = 42
    firePlayerBarAura()
    assert(barRefreshCalls == refreshesBefore + 8,
        "changing auraInstanceID must trigger LayoutBuffBars")

    child1.cooldownInfo.name = "Updated Bar Name"
    firePlayerBarAura()
    assert(barRefreshCalls == refreshesBefore + 9,
        "changing bar name must trigger LayoutBuffBars")

    -- Auto-width anchor resize (355 -> 750) must trigger LayoutBuffBars
    trackedBarSettings.autoWidth = true
    trackedBarSettings.anchorTo = "essential"
    currentEssentialViewer.width = 355
    firePlayerBarAura()
    assert(lastBarRefreshWidth == 355, "autoWidth must resolve 355")
    local beforeResize = barRefreshCalls
    currentEssentialViewer.width = 750
    firePlayerBarAura()
    assert(barRefreshCalls == beforeResize + 1 and lastBarRefreshWidth == 750,
        "resizing autoWidth anchor 355 -> 750 must invalidate snapshot and update bar width")
    trackedBarSettings.autoWidth = false

    -- Fixed-width tracked bar anchoring: late target show, target replacement, and protected target move!
    trackedBarSettings.anchorTo = "disabled"
    firePlayerBarAura() -- clear prior anchorCache cleanly
    currentEssentialViewer.shown = false
    trackedBarSettings.anchorTo = "essential"
    barViewer.points = {}
    firePlayerBarAura()
    assert(#barViewer.points == 0, "hidden target cannot anchor tracked bars yet")
    currentEssentialViewer.shown = true
    firePlayerBarAura()
    assert(barViewer.points[1] and barViewer.points[1][2] == currentEssentialViewer,
        "late-appearing anchor target must anchor fixed-width tracked bars on next aura event")
    local repBarEssential = makeWidget({ shown = true, left = 100, width = 200 })
    currentEssentialViewer = repBarEssential
    firePlayerBarAura()
    assert(barViewer.points[1] and barViewer.points[1][2] == repBarEssential,
        "replaced anchor target must re-anchor fixed-width tracked bars")
    essentialProtected = true
    essentialPinX = 100
    repBarEssential.left = 100
    firePlayerBarAura()
    assert(lastPinnedX == 100, "protected tracked-bar target initial pin at 100")
    essentialPinX = 400
    repBarEssential.left = 400
    firePlayerBarAura()
    assert(lastPinnedX == 400, "moving protected tracked-bar target 100->400 must re-pin immediately")

    -- Astra R14 P2 #2: Protected tracked-bar anchor displacement & effective-scale changes MUST repair
    -- using protected-anchor-only repair WITHOUT triggering full CDMBars:Refresh!
    do
        local savedPinHelper = ns.Helpers.PinFrameToTargetAbsolute
        local savedUIScale = env.UIParent.GetEffectiveScale
        local savedBVScale = barViewer.GetEffectiveScale
        local savedBVNumPts = barViewer.GetNumPoints
        local uiScaleVal, bvScaleVal = 1.0, 1.0
        env.UIParent.GetEffectiveScale = function() return uiScaleVal end
        barViewer.GetEffectiveScale = function() return bvScaleVal end
        barViewer.GetNumPoints = function(self) return #self.points end
        repBarEssential.left = 100
        repBarEssential.width = 200
        repBarEssential.GetRight = function(self) return self.left + self.width end
        repBarEssential.GetTop = function() return 300 end
        repBarEssential.GetBottom = function() return 200 end
        repBarEssential.GetEffectiveScale = function() return 1.0 end
        -- Exact production absolute-pin math from core/utils.lua:PinFrameToTargetAbsolute (all 9 anchor points!)
        local BAR_PIN_FRAC = {
            TOPLEFT = { 0, 1 }, TOP = { 0.5, 1 }, TOPRIGHT = { 1, 1 },
            LEFT = { 0, 0.5 }, CENTER = { 0.5, 0.5 }, RIGHT = { 1, 0.5 },
            BOTTOMLEFT = { 0, 0 }, BOTTOM = { 0.5, 0 }, BOTTOMRIGHT = { 1, 0 },
        }
        local pinHelperCalls = 0
        ns.Helpers.PinFrameToTargetAbsolute = function(frame, srcPt, target, tgtPt, ox, oy)
            pinHelperCalls = pinHelperCalls + 1
            local tL, tR = target:GetLeft(), target:GetRight()
            local tB, tT = target:GetBottom(), target:GetTop()
            local tS = target:GetEffectiveScale()
            local uiS = env.UIParent:GetEffectiveScale()
            local fS = frame:GetEffectiveScale()
            if isSecretSentinel(tL) or isSecretSentinel(tR) or isSecretSentinel(tB) or isSecretSentinel(tT)
                or isSecretSentinel(tS) or isSecretSentinel(uiS) or isSecretSentinel(fS)
                or not tS or tS <= 0 or not uiS or uiS <= 0 or not fS or fS <= 0 then
                return false
            end
            local frac = BAR_PIN_FRAC[tgtPt] or BAR_PIN_FRAC.CENTER
            local k = tS / uiS
            local frameToUI = fS / uiS
            local l, r, b, t = tL * k, tR * k, tB * k, tT * k
            local px = l + (r - l) * frac[1] + (ox or 0)
            local py = b + (t - b) * frac[2] + (oy or 0)
            if frame:GetNumPoints() == 1 then
                local okP, p, rel, relP, cx, cy = pcall(frame.GetPoint, frame, 1)
                if okP and not (isSecretSentinel(p) or isSecretSentinel(rel) or isSecretSentinel(relP)
                    or isSecretSentinel(cx) or isSecretSentinel(cy))
                    and p == srcPt and rel == env.UIParent and relP == "BOTTOMLEFT"
                    and type(cx) == "number" and type(cy) == "number"
                    and math.abs(cx * frameToUI - px) <= 0.5 and math.abs(cy * frameToUI - py) <= 0.5 then
                    return true, px, py
                end
            end
            frame:ClearAllPoints()
            frame:SetPoint(srcPt, env.UIParent, "BOTTOMLEFT", px / frameToUI, py / frameToUI)
            return true, px, py
        end
        -- Trigger initial full pin -> center x = (100+300)/2 = 200
        trackedBarSettings.anchorOffsetX = 0
        ns.CDMBuffLayout.LayoutBars()
        assert(barViewer.points[1] and barViewer.points[1][2] == env.UIParent
            and math.abs(barViewer.points[1][4] - 200) <= 0.5,
            "precondition: production absolute pin places barViewer at x=200 (got "
                .. tostring(barViewer.points[1] and barViewer.points[1][4]) .. ")")
        -- 1. External displacement to x=55 -> 10 aura events repair x=200 once with 0 full refreshes AND 1 pin call!
        barViewer:ClearAllPoints()
        barViewer:SetPoint("BOTTOM", env.UIParent, "BOTTOMLEFT", 55, 250)
        local refBeforeDisp = barRefreshCalls
        local spBeforeDisp = barViewer.setPointCalls
        local pinBeforeDisp = pinHelperCalls
        for _ = 1, 10 do firePlayerBarAura() end
        assert(barViewer.points[1] and math.abs(barViewer.points[1][4] - 200) <= 0.5
            and barRefreshCalls == refBeforeDisp
            and barViewer.setPointCalls == spBeforeDisp + 1
            and pinHelperCalls == pinBeforeDisp + 1,
            ("Astra R14 P2 #2 / Opus Nit #1 (displacement): 10 aura events must repair x=55->200 once with 0 refreshes & 1 pin call (x=%s ref=%d/%d sp=%d/%d pin=%d/%d)"):format(
                tostring(barViewer.points[1] and barViewer.points[1][4]),
                barRefreshCalls, refBeforeDisp, barViewer.setPointCalls, spBeforeDisp + 1, pinHelperCalls, pinBeforeDisp + 1))
        -- 1b. Multi-point drift (GetNumPoints() == 2 with matching point 1) must still trigger repair across 10 events!
        barViewer.points[2] = { "TOP", env.UIParent, "TOP", 0, 0 }
        local refBeforePts = barRefreshCalls
        local spBeforePts = barViewer.setPointCalls
        local pinBeforePts = pinHelperCalls
        for _ = 1, 10 do firePlayerBarAura() end
        assert(#barViewer.points == 1 and barRefreshCalls == refBeforePts
            and barViewer.setPointCalls == spBeforePts + 1 and pinHelperCalls == pinBeforePts + 1,
            "Astra R15/R16 Standards: GetNumPoints()==2 drift across 10 events must repair once back to 1 point with 0 refreshes")
        -- 1c. Y displacement drift must also repair once with 0 refreshes & 1 pin call (kills ignore-Y mutant)!
        local origYDisp = barViewer.points[1][5]
        barViewer:ClearAllPoints()
        barViewer:SetPoint("BOTTOM", env.UIParent, "BOTTOMLEFT", 200, origYDisp - 45)
        local refBeforeYDisp = barRefreshCalls
        local spBeforeYDisp = barViewer.setPointCalls
        local pinBeforeYDisp = pinHelperCalls
        for _ = 1, 10 do firePlayerBarAura() end
        assert(barViewer.points[1] and math.abs(barViewer.points[1][5] - origYDisp) <= 0.5
            and barRefreshCalls == refBeforeYDisp and barViewer.setPointCalls == spBeforeYDisp + 1
            and pinHelperCalls == pinBeforeYDisp + 1,
            "Astra R16 Standards: Y displacement drift must repair once with 0 refreshes & 1 pin call")
        -- 2. Double viewer effective scale (1.0 -> 2.0) -> 10 aura events repair x=200->100 once with 0 refreshes & 1 pin call!
        bvScaleVal = 2.0
        local refBeforeScale = barRefreshCalls
        local spBeforeScale = barViewer.setPointCalls
        local pinBeforeScale = pinHelperCalls
        for _ = 1, 10 do firePlayerBarAura() end
        assert(barViewer.points[1] and math.abs(barViewer.points[1][4] - 100) <= 0.5
            and barRefreshCalls == refBeforeScale
            and barViewer.setPointCalls == spBeforeScale + 1
            and pinHelperCalls == pinBeforeScale + 1,
            ("Astra R14 P2 #2 / Opus Nit #1 (viewer scale): 10 aura events must repair x=200->100 once with 0 refreshes & 1 pin call (x=%s ref=%d/%d sp=%d/%d pin=%d/%d)"):format(
                tostring(barViewer.points[1] and barViewer.points[1][4]),
                barRefreshCalls, refBeforeScale, barViewer.setPointCalls, spBeforeScale + 1, pinHelperCalls, pinBeforeScale + 1))
        -- 3. UIParent effective scale change (1.0 -> 0.5) with non-zero offsetX=20 -> repairs anchor (110 -> 105) once with 0 refreshes & 1 pin call!
        trackedBarSettings.anchorOffsetX = 20
        ns.CDMBuffLayout.LayoutBars()
        assert(barViewer.points[1] and math.abs(barViewer.points[1][4] - 110) <= 0.5,
            "precondition: offsetX=20 at viewerScale=2 uiScale=1 pins barViewer at x=110 (got "
                .. tostring(barViewer.points[1] and barViewer.points[1][4]) .. ")")
        uiScaleVal = 0.5
        local refBeforeUI = barRefreshCalls
        local spBeforeUI = barViewer.setPointCalls
        local pinBeforeUI = pinHelperCalls
        for _ = 1, 10 do firePlayerBarAura() end
        assert(barViewer.points[1] and math.abs(barViewer.points[1][4] - 105) <= 0.5
            and barRefreshCalls == refBeforeUI
            and barViewer.setPointCalls == spBeforeUI + 1
            and pinHelperCalls == pinBeforeUI + 1,
            ("Astra R14 P2 #2 / Opus Nit #1 (UIParent scale): UIParent scale 1.0->0.5 must repair x=110->105 once with 0 refreshes & 1 pin call (x=%s ref=%d/%d sp=%d/%d pin=%d/%d)"):format(
                tostring(barViewer.points[1] and barViewer.points[1][4]),
                barRefreshCalls, refBeforeUI, barViewer.setPointCalls, spBeforeUI + 1, pinHelperCalls, pinBeforeUI + 1))
        -- 4. Astra R15 P2 + Standards (keep anchorOffsetX=20 UNCHANGED so drift detector actually runs!):
        --    50 aura events with unreadable protected geometry (secret X, throwing GetPoint, secret viewer scale,
        --    secret UIParent scale) MUST preserve last pin with 0 SetPoint, 0 pinHelperCalls, and 0 full refreshes!
        local origBVGP = barViewer.GetPoint
        local secX = makeSecret("x")
        -- 4a) Secret GetNumPoints & secret X offset (both preserve last pin with 0 refreshes/SetPoint/pin!)
        local origBVNP = barViewer.GetNumPoints
        barViewer.GetNumPoints = function() return makeSecret("numPts") end
        local ref4, sp4, pin4 = barRefreshCalls, barViewer.setPointCalls, pinHelperCalls
        for _ = 1, 20 do firePlayerBarAura() end
        barViewer.GetNumPoints = origBVNP
        assert(barRefreshCalls == ref4 and barViewer.setPointCalls == sp4 and pinHelperCalls == pin4,
            "Astra R15 P2 (secret GetNumPoints): 20 aura events must do 0 refreshes/SetPoint/pin")
        barViewer.GetPoint = function() return "BOTTOM", env.UIParent, "BOTTOMLEFT", secX, 250 end
        ref4, sp4, pin4 = barRefreshCalls, barViewer.setPointCalls, pinHelperCalls
        for _ = 1, 50 do firePlayerBarAura() end
        barViewer.GetPoint = origBVGP
        assert(barRefreshCalls == ref4 and barViewer.setPointCalls == sp4 and pinHelperCalls == pin4,
            ("Astra R15 P2 (secret X): 50 aura events must do 0 refreshes/SetPoint/pin (got ref=%d sp=%d pin=%d)"):format(
                barRefreshCalls - ref4, barViewer.setPointCalls - sp4, pinHelperCalls - pin4))
        -- 4b) Throwing GetPoint
        barViewer.GetPoint = function() error("unreadable GetPoint") end
        ref4, sp4, pin4 = barRefreshCalls, barViewer.setPointCalls, pinHelperCalls
        for _ = 1, 50 do firePlayerBarAura() end
        barViewer.GetPoint = origBVGP
        assert(barRefreshCalls == ref4 and barViewer.setPointCalls == sp4 and pinHelperCalls == pin4,
            ("Astra R15 P2 (throwing GetPoint): 50 aura events must do 0 refreshes/SetPoint/pin (got ref=%d sp=%d pin=%d)"):format(
                barRefreshCalls - ref4, barViewer.setPointCalls - sp4, pinHelperCalls - pin4))
        -- 4c) Secret viewer scale
        local savedBVScaleVal = bvScaleVal
        bvScaleVal = makeSecret("bvScale")
        ref4, sp4, pin4 = barRefreshCalls, barViewer.setPointCalls, pinHelperCalls
        for _ = 1, 50 do firePlayerBarAura() end
        bvScaleVal = savedBVScaleVal
        assert(barRefreshCalls == ref4 and barViewer.setPointCalls == sp4 and pinHelperCalls == pin4,
            ("Astra R15 P2 (secret viewer scale): 50 aura events must do 0 refreshes/SetPoint/pin (got ref=%d sp=%d pin=%d)"):format(
                barRefreshCalls - ref4, barViewer.setPointCalls - sp4, pinHelperCalls - pin4))
        -- 4d) Secret UIParent scale
        local savedUIScaleVal = uiScaleVal
        uiScaleVal = makeSecret("uiScale")
        ref4, sp4, pin4 = barRefreshCalls, barViewer.setPointCalls, pinHelperCalls
        for _ = 1, 50 do firePlayerBarAura() end
        uiScaleVal = savedUIScaleVal
        assert(barRefreshCalls == ref4 and barViewer.setPointCalls == sp4 and pinHelperCalls == pin4,
            ("Astra R15 P2 (secret UIParent scale): 50 aura events must do 0 refreshes/SetPoint/pin (got ref=%d sp=%d pin=%d)"):format(
                barRefreshCalls - ref4, barViewer.setPointCalls - sp4, pinHelperCalls - pin4))
        -- 4e) Once readable again after displacement, drift detector immediately recovers with 0 full refreshes!
        barViewer:ClearAllPoints()
        barViewer:SetPoint("BOTTOM", env.UIParent, "BOTTOMLEFT", 55, 250)
        ref4, sp4, pin4 = barRefreshCalls, barViewer.setPointCalls, pinHelperCalls
        firePlayerBarAura()
        assert(barViewer.points[1] and math.abs(barViewer.points[1][4] - 105) <= 0.5
            and barRefreshCalls == ref4 and barViewer.setPointCalls == sp4 + 1 and pinHelperCalls == pin4 + 1,
            "Astra R15 P2: returning to readable geometry with drift must recover x=55->105 with 0 refreshes")
        -- 4f. Astra R16 P2 #1: Production-like 1440p PixelRound with viewerScale=2, uiScale=0.5, offsetX=20
        --     and secret viewer scale must preserve rounded offsetX=20 with 0 pin calls & 0 full refreshes!
        local savedCorePR = ns.Addon.PixelRound
        ns.Addon.PixelRound = function(_, val, fr)
            local s = fr and fr.GetEffectiveScale and fr:GetEffectiveScale()
            if (not s) or isSecretSentinel(s) or type(s) ~= "number" or s <= 0 then
                s = uiScaleVal
            end
            local pxUnit = (768 / 1440) / s
            return math.floor(val / pxUnit + 0.5) * pxUnit
        end
        ns.CDMBuffLayout.LayoutBars()
        bvScaleVal = makeSecret("bvScale1440p")
        ref4, sp4, pin4 = barRefreshCalls, barViewer.setPointCalls, pinHelperCalls
        for _ = 1, 50 do firePlayerBarAura() end
        assert(barRefreshCalls == ref4 and barViewer.setPointCalls == sp4 and pinHelperCalls == pin4,
            ("Astra R16 P2 #1: 1440p PixelRound with secret viewer scale must do 0 refreshes/SetPoint/pin (got ref=%d sp=%d pin=%d)"):format(
                barRefreshCalls - ref4, barViewer.setPointCalls - sp4, pinHelperCalls - pin4))
        -- Astra R17 P3 #4: 1440p PixelRound with autoWidth=true & secret viewer scale must preserve rounded bar width!
        bvScaleVal = savedBVScaleVal
        trackedBarSettings.autoWidth = true
        repBarEssential.width = 200
        ns.CDMBuffLayout.LayoutBars()
        bvScaleVal = makeSecret("bvScaleAutoW1440p")
        ref4, sp4, pin4 = barRefreshCalls, barViewer.setPointCalls, pinHelperCalls
        for _ = 1, 20 do firePlayerBarAura() end
        trackedBarSettings.autoWidth = false
        bvScaleVal = savedBVScaleVal
        ns.Addon.PixelRound = savedCorePR
        assert(barRefreshCalls == ref4 and barViewer.setPointCalls == sp4 and pinHelperCalls == pin4,
            ("Astra R17 P3 #4: 1440p autoWidth PixelRound with secret viewer scale must do 0 refreshes/SetPoint/pin (got ref=%d sp=%d pin=%d)"):format(
                barRefreshCalls - ref4, barViewer.setPointCalls - sp4, pinHelperCalls - pin4))
        -- 4g. Astra R16 P2 #2 & Opus R17 M17: Physical drift while UIParent scale, viewer scale, or target rect
        --     is secret must validate ALL probes BEFORE repair (0 pin calls, 0 full refreshes), and recover once readable!
        ns.CDMBuffLayout.LayoutBars()
        barViewer:ClearAllPoints()
        barViewer:SetPoint("BOTTOM", env.UIParent, "BOTTOMLEFT", 55, 250)
        uiScaleVal = makeSecret("uiScaleDrifted")
        ref4, sp4, pin4 = barRefreshCalls, barViewer.setPointCalls, pinHelperCalls
        for _ = 1, 50 do firePlayerBarAura() end
        assert(barRefreshCalls == ref4 and barViewer.setPointCalls == sp4 and pinHelperCalls == pin4,
            ("Astra R16 P2 #2: displaced bar + secret UIParent scale must do 0 refreshes/SetPoint/pin (got ref=%d sp=%d pin=%d)"):format(
                barRefreshCalls - ref4, barViewer.setPointCalls - sp4, pinHelperCalls - pin4))
        uiScaleVal = savedUIScaleVal
        -- Opus R17 M17: Displaced viewer + secret viewer scale must also do 0 refreshes/SetPoint/pin!
        bvScaleVal = makeSecret("bvScaleDrifted")
        ref4, sp4, pin4 = barRefreshCalls, barViewer.setPointCalls, pinHelperCalls
        for _ = 1, 20 do firePlayerBarAura() end
        bvScaleVal = savedBVScaleVal
        assert(barRefreshCalls == ref4 and barViewer.setPointCalls == sp4 and pinHelperCalls == pin4,
            ("Opus R17 M17: displaced bar + secret viewer scale must do 0 refreshes/SetPoint/pin (got ref=%d sp=%d pin=%d)"):format(
                barRefreshCalls - ref4, barViewer.setPointCalls - sp4, pinHelperCalls - pin4))
        -- Opus R17 M17: Displaced viewer + secret target GetLeft must also do 0 refreshes/SetPoint/pin!
        local origRepGL = repBarEssential.GetLeft
        repBarEssential.GetLeft = function() return makeSecret("targetLeftDrifted") end
        ref4, sp4, pin4 = barRefreshCalls, barViewer.setPointCalls, pinHelperCalls
        for _ = 1, 20 do firePlayerBarAura() end
        repBarEssential.GetLeft = origRepGL
        assert(barRefreshCalls == ref4 and barViewer.setPointCalls == sp4 and pinHelperCalls == pin4,
            ("Opus R17 M17: displaced bar + secret target GetLeft must do 0 refreshes/SetPoint/pin (got ref=%d sp=%d pin=%d)"):format(
                barRefreshCalls - ref4, barViewer.setPointCalls - sp4, pinHelperCalls - pin4))
        -- Restoring readable geometry repairs x=55->105 with 0 full refreshes!
        firePlayerBarAura()
        assert(barViewer.points[1] and math.abs(barViewer.points[1][4] - 105) <= 0.5
            and barRefreshCalls == ref4 and barViewer.setPointCalls == sp4 + 1 and pinHelperCalls == pin4 + 1,
            ("Astra R16 P2 #2: restoring scale/rect after displacement must repair x=55->105 with 0 refreshes (x=%s ref=%d)"):format(
                tostring(barViewer.points[1] and barViewer.points[1][4]), barRefreshCalls - ref4))
        -- Astra R17 P3 #4: Displace viewer BEFORE returning nil GetNumPoints (kills removing numeric count check!)
        barViewer:ClearAllPoints()
        barViewer:SetPoint("BOTTOM", env.UIParent, "BOTTOMLEFT", 55, 250)
        barViewer.GetNumPoints = function() return nil end
        ref4, sp4, pin4 = barRefreshCalls, barViewer.setPointCalls, pinHelperCalls
        for _ = 1, 10 do firePlayerBarAura() end
        barViewer.GetNumPoints = origBVNP
        assert(barRefreshCalls == ref4 and barViewer.setPointCalls == sp4 and pinHelperCalls == pin4,
            "Astra R17 P3 #4: displaced bar + nil GetNumPoints must trigger 0 refreshes/SetPoint/pin")
        firePlayerBarAura()
        assert(barViewer.points[1] and math.abs(barViewer.points[1][4] - 105) <= 0.5
            and barRefreshCalls == ref4 and barViewer.setPointCalls == sp4 + 1 and pinHelperCalls == pin4 + 1,
            "Astra R17 P3 #4: restoring GetNumPoints after nil repairs x=55->105 with 0 refreshes")
        barViewer.GetPoint = function() return nil end
        ref4, sp4, pin4 = barRefreshCalls, barViewer.setPointCalls, pinHelperCalls
        for _ = 1, 10 do firePlayerBarAura() end
        barViewer.GetPoint = origBVGP
        assert(barRefreshCalls == ref4 and barViewer.setPointCalls == sp4 and pinHelperCalls == pin4,
            "Astra R16 P2 #2: nil GetPoint must trigger 0 writes")
        -- 4g2. Astra R17 P2 #2 & Opus R17 P3 #3: Unreadable target GetLeft or GetEffectiveScale on non-displaced
        --      tracked bar must preserve last pin with 0 refreshes & 0 pin calls across 10 aura events (even after
        --      an unrelated bar refresh while unreadable!), then update once readable and moved!
        ns.CDMBuffLayout.LayoutBars()
        repBarEssential.GetLeft = function() return makeSecret("targetLeftSteady") end
        ref4, sp4, pin4 = barRefreshCalls, barViewer.setPointCalls, pinHelperCalls
        for _ = 1, 10 do firePlayerBarAura() end
        assert(barRefreshCalls == ref4 and barViewer.setPointCalls == sp4 and pinHelperCalls == pin4,
            ("Astra R17 P2 #2 (secret target GetLeft): 10 aura events must do 0 refreshes/SetPoint/pin (got ref=%d sp=%d pin=%d)"):format(
                barRefreshCalls - ref4, barViewer.setPointCalls - sp4, pinHelperCalls - pin4))
        -- Unrelated LayoutBars while target GetLeft is secret preserves cache with 0 failing pin calls!
        ns.CDMBuffLayout.LayoutBars()
        assert(pinHelperCalls == pin4,
            "Astra R17 P2 #2: unrelated LayoutBars while target GetLeft is secret must do 0 failing pin calls")
        ref4, sp4, pin4 = barRefreshCalls, barViewer.setPointCalls, pinHelperCalls
        for _ = 1, 10 do firePlayerBarAura() end
        repBarEssential.GetLeft = origRepGL
        assert(barRefreshCalls == ref4 and barViewer.setPointCalls == sp4 and pinHelperCalls == pin4,
            "Astra R17 P2 #2: 10 aura events after unrelated LayoutBars while target secret must still do 0 refreshes/pin")
        local origRepTS = repBarEssential.GetEffectiveScale
        repBarEssential.GetEffectiveScale = function() return makeSecret("targetScaleSteady") end
        ref4, sp4, pin4 = barRefreshCalls, barViewer.setPointCalls, pinHelperCalls
        for _ = 1, 10 do firePlayerBarAura() end
        repBarEssential.GetEffectiveScale = origRepTS
        assert(barRefreshCalls == ref4 and barViewer.setPointCalls == sp4 and pinHelperCalls == pin4,
            ("Astra R17 P2 #2 (secret target GetEffectiveScale): 10 aura events must do 0 refreshes/SetPoint/pin (got ref=%d sp=%d pin=%d)"):format(
                barRefreshCalls - ref4, barViewer.setPointCalls - sp4, pinHelperCalls - pin4))
        -- 4h. Astra R16 P3 #4 / Opus M5: Secret GetNumPoints during pin-cache write must NOT disable later 2-point repair!
        --     Only the read after pinning is secret; an earlier one would preserve the old pin instead (R26).
        local countingPin4h = ns.Helpers.PinFrameToTargetAbsolute
        ns.Helpers.PinFrameToTargetAbsolute = function(...)
            local placed4h, px4h, py4h = countingPin4h(...)
            barViewer.GetNumPoints = function() return makeSecret("writeSecNumPts") end
            return placed4h, px4h, py4h
        end
        ns.CDMBuffLayout.LayoutBars()
        ns.Helpers.PinFrameToTargetAbsolute = countingPin4h
        assert(barViewer.GetNumPoints ~= origBVNP, "precondition 4h: the bar was pinned again")
        barViewer.GetNumPoints = origBVNP
        barViewer.points[2] = { "TOP", env.UIParent, "TOP", 0, 0 }
        ref4, sp4, pin4 = barRefreshCalls, barViewer.setPointCalls, pinHelperCalls
        for _ = 1, 10 do firePlayerBarAura() end
        assert(#barViewer.points == 1 and barRefreshCalls == ref4
            and barViewer.setPointCalls == sp4 + 1 and pinHelperCalls == pin4 + 1,
            "Astra R16 P3 #4: secret post-write GetNumPoints must still repair subsequent 2-point drift back to 1 point")
        -- 5. Astra R15 P3 + R16 Standards + R16 P3 #5: Protected target movement tolerance in UIParent coords!
        --    5a) With tS=1.0, viewer/UIParent scale=0.5, moving target by 0.5 shifts UIParent center by 1.0 (420 -> 421)!
        bvScaleVal = 0.5
        uiScaleVal = 0.5
        repBarEssential.left = 100
        repBarEssential.width = 200
        trackedBarSettings.anchorOffsetX = 20
        ns.CDMBuffLayout.LayoutBars()
        assert(barViewer.points[1] and math.abs(barViewer.points[1][4] - 420) <= 0.1,
            "precondition: tS=1.0 vS=0.5 uiS=0.5 left=100 w=200 ox=20 pins barViewer at x=420 (got "
                .. tostring(barViewer.points[1] and barViewer.points[1][4]) .. ")")
        -- Exact tolerance boundary: 0.25 target units at tS=1.0/uiS=0.5 = 0.50 UI units (<= 0.5) -> 0 refreshes!
        local refExact = barRefreshCalls
        repBarEssential.left = 100.25
        firePlayerBarAura()
        assert(barRefreshCalls == refExact,
            "Astra R16 Standards: exact 0.50 UI-unit target move must not trigger refresh (tolerance is > 0.5)")
        repBarEssential.left = 100.5
        firePlayerBarAura()
        assert(barViewer.points[1] and math.abs(barViewer.points[1][4] - 421) <= 0.1,
            ("Astra R15 P3: 0.5 target move at tS=1.0/uiS=0.5 (1.0 UI unit) must update x=420->421 (got %s)"):format(
                tostring(barViewer.points[1] and barViewer.points[1][4])))
        -- 5b) Target-scale numerator (tS=2.0, uiS=1.0): 0.30 target move = 0.60 UI units > 0.5 -> MUST update!
        local origTargetScale = repBarEssential.GetEffectiveScale
        repBarEssential.GetEffectiveScale = function() return 2.0 end
        bvScaleVal = 1.0
        uiScaleVal = 1.0
        repBarEssential.left = 100
        ns.CDMBuffLayout.LayoutBars()
        local xBeforeTS = barViewer.points[1] and barViewer.points[1][4]
        local refTS = barRefreshCalls
        repBarEssential.left = 100.3
        firePlayerBarAura()
        local xAfterTS = barViewer.points[1] and barViewer.points[1][4]
        repBarEssential.GetEffectiveScale = origTargetScale
        assert(barRefreshCalls == refTS + 1 and xAfterTS and math.abs((xAfterTS - xBeforeTS) - 0.6) <= 0.1,
            ("Astra R16 Standards: tS=2.0/uiS=1.0 0.30 move (0.60 UI units) must refresh and move +0.6 (before=%s after=%s ref=%d)"):format(
                tostring(xBeforeTS), tostring(xAfterTS), barRefreshCalls - refTS))
        -- 5c) Astra R16 P3 #5 & R17 P3 #3: Cumulative 0.4 + 0.4 UI-unit movement across LayoutBars() AND public Refresh()!
        bvScaleVal = 0.5
        uiScaleVal = 0.5
        repBarEssential.left = 100
        repBarEssential.width = 200
        trackedBarSettings.anchorOffsetX = 20
        ns.CDMBuffLayout.LayoutBars()
        assert(barViewer.points[1] and math.abs(barViewer.points[1][4] - 420) <= 0.05,
            "precondition 5c: pinned at x=420")
        -- First 0.4 UI-unit move (0.2 target units at tS=1/uiS=0.5) + intervening LayoutBars (pin helper keeps x=420!)
        repBarEssential.left = 100.2
        ns.CDMBuffLayout.LayoutBars()
        assert(barViewer.points[1] and math.abs(barViewer.points[1][4] - 420) <= 0.05,
            "precondition 5c: 0.4 UI-unit move leaves physical pin at 420")
        -- Second 0.4 UI-unit move (total 0.8 UI units > 0.5 from physical 420!)
        repBarEssential.left = 100.4
        firePlayerBarAura()
        assert(barViewer.points[1] and math.abs(barViewer.points[1][4] - 420.8) <= 0.05,
            ("Astra R16 P3 #5: cumulative 0.4+0.4 movement across LayoutBars must update x=420->420.8 (got %s)"):format(
                tostring(barViewer.points[1] and barViewer.points[1][4])))
        -- Repeat with intervening public CDMBuffLayout.Refresh() (Astra R17 P3 #3!)
        repBarEssential.left = 100
        ns.CDMBuffLayout.LayoutBars()
        assert(barViewer.points[1] and math.abs(barViewer.points[1][4] - 420) <= 0.05,
            "precondition 5c-refresh: pinned at x=420")
        repBarEssential.left = 100.2
        ns.CDMBuffLayout.Refresh()
        assert(barViewer.points[1] and math.abs(barViewer.points[1][4] - 420) <= 0.05,
            "precondition 5c-refresh: Refresh after 0.4 move leaves physical pin at 420")
        repBarEssential.left = 100.4
        firePlayerBarAura()
        assert(barViewer.points[1] and math.abs(barViewer.points[1][4] - 420.8) <= 0.05,
            ("Astra R17 P3 #3: cumulative 0.4+0.4 movement across public Refresh() must update x=420->420.8 (got %s)"):format(
                tostring(barViewer.points[1] and barViewer.points[1][4])))
        -- 5d) Opus/Astra R17 P2 #1: Symmetric resize leaving CENTER stationary must produce 0 refreshes & 0 pin calls
        --     across 20 aura events; asymmetric resize shifting CENTER refreshes & pins once then settles to 0!
        bvScaleVal = 1.0
        uiScaleVal = 1.0
        trackedBarSettings.anchorOffsetX = 0
        repBarEssential.left = 100
        repBarEssential.width = 200
        ns.CDMBuffLayout.LayoutBars()
        assert(barViewer.points[1] and math.abs(barViewer.points[1][4] - 200) <= 0.05,
            "precondition 5d: centered at x=200")
        repBarEssential.left = 90
        repBarEssential.width = 220 -- center stays 200!
        local refSym, pinSym = barRefreshCalls, pinHelperCalls
        for _ = 1, 20 do firePlayerBarAura() end
        assert(barRefreshCalls == refSym and pinHelperCalls == pinSym,
            ("R17 P2 #1 (tracked bars): symmetric resize leaving CENTER stationary must do 0 refreshes & 0 pins across 20 events (got ref=%d pin=%d)"):format(
                barRefreshCalls - refSym, pinHelperCalls - pinSym))
        -- Asymmetric resize: left=90, width=240 -> center moves 200 -> 210 (+10): 1 refresh & 1 pin, then 0 across 10 events!
        repBarEssential.width = 240
        firePlayerBarAura()
        assert(barRefreshCalls == refSym + 1 and pinHelperCalls == pinSym + 1
            and barViewer.points[1] and math.abs(barViewer.points[1][4] - 210) <= 0.05,
            "R17 P2 #1: asymmetric resize shifting CENTER must refresh & re-pin once to x=210")
        local refAsym, pinAsym = barRefreshCalls, pinHelperCalls
        for _ = 1, 10 do firePlayerBarAura() end
        assert(barRefreshCalls == refAsym and pinHelperCalls == pinAsym,
            "R17 P2 #1: 10 unchanged events after asymmetric resize must do 0 refreshes & 0 pins")
        -- 5e) Opus & Astra R18 P2: Moving protected target while viewer scale is secret OR throwing MUST produce
        --     0 refreshes & 0 pin calls across 20 aura events (and explicit LayoutBars with secret viewer scale
        --     preserves cache with 0 pin calls!), then recover in 1 refresh & 1 pin when readable!
        repBarEssential.left = 100
        repBarEssential.width = 200
        ns.CDMBuffLayout.LayoutBars()
        bvScaleVal = makeSecret("barViewerScaleMoved")
        -- Explicit LayoutBars with secret viewer scale preserves cache with 0 pin calls (kills Opus H!)
        local pinBeforeExplicitVS = pinHelperCalls
        ns.CDMBuffLayout.LayoutBars()
        assert(pinHelperCalls == pinBeforeExplicitVS,
            "Opus/Astra R18 (H): explicit LayoutBars while viewer scale secret must do 0 failing pin calls")
        -- Move target 200 -> 202 while viewer scale is secret: 20 aura events = 0 refreshes & 0 pin calls!
        repBarEssential.left = 102
        local refVS, pinVS = barRefreshCalls, pinHelperCalls
        for _ = 1, 20 do firePlayerBarAura() end
        assert(barRefreshCalls == refVS and pinHelperCalls == pinVS,
            ("R18 P2 (secret viewer scale + moved target): 20 aura events must do 0 refreshes & 0 pins (got ref=%d pin=%d)"):format(
                barRefreshCalls - refVS, pinHelperCalls - pinVS))
        -- Also throwing GetEffectiveScale on viewer with moved target: 20 aura events = 0 refreshes & 0 pin calls!
        local savedBVScaleFn = barViewer.GetEffectiveScale
        barViewer.GetEffectiveScale = function() error("unreadable viewer scale") end
        for _ = 1, 20 do firePlayerBarAura() end
        barViewer.GetEffectiveScale = savedBVScaleFn
        assert(barRefreshCalls == refVS and pinHelperCalls == pinVS,
            ("R18 P2 (throwing viewer scale + moved target): 20 aura events must do 0 refreshes & 0 pins (got ref=%d pin=%d)"):format(
                barRefreshCalls - refVS, pinHelperCalls - pinVS))
        bvScaleVal = 1.0
        firePlayerBarAura()
        assert(barRefreshCalls == refVS + 1 and pinHelperCalls == pinVS + 1
            and barViewer.points[1] and math.abs(barViewer.points[1][4] - 202) <= 0.05,
            "R18 P2: first readable aura event after secret/throwing viewer scale must refresh & pin once to x=202")
        -- 5f) Astra R18 P3: Opposing sub-tolerance movement on tracked bars (-0.4 viewer + +0.4 target = 0.8) repairs!
        repBarEssential.left = 100
        ns.CDMBuffLayout.LayoutBars()
        barViewer:ClearAllPoints()
        barViewer:SetPoint("BOTTOM", env.UIParent, "BOTTOMLEFT", 199.6, 250) -- -0.4
        repBarEssential.left = 100.4 -- +0.4 -> desired 200.4 (0.8 separation!)
        local refOpp, pinOpp = barRefreshCalls, pinHelperCalls
        firePlayerBarAura()
        assert(barViewer.points[1] and math.abs(barViewer.points[1][4] - 200.4) <= 0.05
            and barRefreshCalls == refOpp and pinHelperCalls == pinOpp + 1,
            ("Astra R18 P3 (tracked bars): opposing -0.4/+0.4 separation must repair to 200.4 with 0 refreshes (x=%s ref=%d pin=%d)"):format(
                tostring(barViewer.points[1] and barViewer.points[1][4]),
                barRefreshCalls - refOpp, pinHelperCalls - pinOpp))
        -- 5g) Opus/Astra R18 P3: Non-CENTER tracked-bar placement ("onTop" -> TOP) + vertical move & cumulative Y!
        local savedBarPlacement = trackedBarSettings.anchorPlacement
        local origRepTop, origRepBot = repBarEssential.GetTop, repBarEssential.GetBottom
        local repTopY, repBotY = 300, 200
        repBarEssential.GetTop = function() return repTopY end
        repBarEssential.GetBottom = function() return repBotY end
        trackedBarSettings.anchorPlacement = "onTop"
        bvScaleVal, uiScaleVal = 0.5, 0.5
        repBarEssential.left = 100
        ns.CDMBuffLayout.LayoutBars()
        assert(barViewer.points[1] and math.abs(barViewer.points[1][5] - 600) <= 0.05,
            "precondition 5g onTop: py=600 (got " .. tostring(barViewer.points[1] and barViewer.points[1][5]) .. ")")
        -- Cumulative vertical 0.4 + 0.4 UI units across LayoutBars() -> py moves 600 -> 600.8!
        repTopY = 300.2 -- +0.4 UI units -> physical stays 600
        ns.CDMBuffLayout.LayoutBars()
        assert(barViewer.points[1] and math.abs(barViewer.points[1][5] - 600) <= 0.05,
            "precondition 5g: +0.4 vertical move keeps physical py=600")
        repTopY = 300.4 -- +0.8 UI units total from physical 600!
        firePlayerBarAura()
        assert(barViewer.points[1] and math.abs(barViewer.points[1][5] - 600.8) <= 0.05,
            ("Opus/Astra R18 (tracked bar Y onTop): cumulative 0.4+0.4 vertical move must update 600->600.8 (got %s)"):format(
                tostring(barViewer.points[1] and barViewer.points[1][5])))
        -- Opus R19 #1: Steady-state onTop loop (10 aura events -> 0 refreshes & 0 pins, kills PIN_POINT_FRAC.CENTER / fixed-0.5 py!)
        local refOnTopSteady, pinOnTopSteady = barRefreshCalls, pinHelperCalls
        for _ = 1, 10 do firePlayerBarAura() end
        assert(barRefreshCalls == refOnTopSteady and pinHelperCalls == pinOnTopSteady,
            ("Opus R19 #1 (tracked bar onTop): 10 steady aura events must do 0 refreshes & 0 pins (got ref=%d pin=%d)"):format(
                barRefreshCalls - refOnTopSteady, pinHelperCalls - pinOnTopSteady))
        -- Opus R19 #2: Y-axis opposing -0.4/+0.4 drift on tracked bars (live 599.6 vs desired 600.4 -> repairs to 600.4, 0 refreshes, 1 pin!)
        bvScaleVal, uiScaleVal = 1.0, 1.0
        repTopY = 600
        ns.CDMBuffLayout.LayoutBars()
        assert(barViewer.points[1] and math.abs(barViewer.points[1][5] - 600) <= 0.05, "precondition 5g opposing Y")
        barViewer:ClearAllPoints()
        barViewer:SetPoint("BOTTOM", env.UIParent, "BOTTOMLEFT", 200, 599.6) -- -0.4 Y
        repTopY = 600.4 -- +0.4 Y -> desired 600.4 (0.8 separation!)
        local refOppY, pinOppY = barRefreshCalls, pinHelperCalls
        firePlayerBarAura()
        assert(barViewer.points[1] and math.abs(barViewer.points[1][5] - 600.4) <= 0.05
            and barRefreshCalls == refOppY and pinHelperCalls == pinOppY + 1,
            ("Opus R19 #2 (tracked bar Y): opposing -0.4/+0.4 Y separation must repair to 600.4 with 0 refreshes (y=%s ref=%d pin=%d)"):format(
                tostring(barViewer.points[1] and barViewer.points[1][5]),
                barRefreshCalls - refOppY, pinHelperCalls - pinOppY))
        -- Astra R19 Spec #1: Combined unreadable geometry at 1440p (offset 21, scale change altering rounded offset
        -- WHILE target GetLeft() is secret -> 20 aura events MUST do 0 refreshes & 0 failed pins, then 1+1 when readable!)
        trackedBarSettings.anchorPlacement = "center"
        trackedBarSettings.anchorOffsetX = 21
        local savedPixelRound1440 = ns.Addon.PixelRound
        ns.Addon.PixelRound = function(_, val, frame)
            local s = (frame and frame.GetEffectiveScale) and frame:GetEffectiveScale() or 1
            if env.issecretvalue(s) or type(s) ~= "number" or s <= 0 then s = 1 end
            local px = 768 / (1440 * s)
            return math.floor(val / px + 0.5) * px
        end
        bvScaleVal, uiScaleVal = 2.0, 0.5
        repBarEssential.left = 100
        ns.CDMBuffLayout.LayoutBars()
        local savedGetLeft1440 = repBarEssential.GetLeft
        repBarEssential.GetLeft = function() return makeSecret("left1440") end
        bvScaleVal, uiScaleVal = 1.5, 0.75 -- alters 1440p pixel-rounded offset 21 while target GetLeft is secret!
        local ref1440, pin1440 = barRefreshCalls, pinHelperCalls
        for _ = 1, 20 do firePlayerBarAura() end
        assert(barRefreshCalls == ref1440 and pinHelperCalls == pin1440,
            ("Astra R19 Spec #1 (1440p combined unreadable): 20 aura events must do 0 refreshes & 0 pins (got ref=%d pin=%d)"):format(
                barRefreshCalls - ref1440, pinHelperCalls - pin1440))
        repBarEssential.GetLeft = savedGetLeft1440
        firePlayerBarAura()
        assert(barRefreshCalls == ref1440 + 1 and pinHelperCalls == pin1440 + 1,
            ("Astra R19 Spec #1 (1440p recovery): first readable aura event must refresh & pin once (ref=%d pin=%d)"):format(
                barRefreshCalls - ref1440, pinHelperCalls - pin1440))
        ns.Addon.PixelRound = savedPixelRound1440
        trackedBarSettings.anchorOffsetX = 0
        -- Astra R19 Spec #2: Single target-rect read per unchanged protected aura event (<= 100 GetLeft reads across 100 events!)
        bvScaleVal, uiScaleVal = 1.0, 1.0
        ns.CDMBuffLayout.LayoutBars()
        local targetLeftReads = 0
        local origLeftCountFn = repBarEssential.GetLeft
        repBarEssential.GetLeft = function(self)
            targetLeftReads = targetLeftReads + 1
            return origLeftCountFn(self)
        end
        for _ = 1, 100 do firePlayerBarAura() end
        repBarEssential.GetLeft = origLeftCountFn
        assert(targetLeftReads <= 100,
            ("Astra R19 Spec #2: 100 unchanged protected aura events must read target GetLeft <= 100 times (got %d)"):format(
                targetLeftReads))
        -- Astra R19 Standards #1 + Opus R20 #3 (kills M1, M18, M19): Secret IsShown() on unanchored target
        -- must NOT throw, must fall back autoWidth to trackedBarSettings.barWidth, AND must NOT anchor to target!
        do
            local savedAutoW = trackedBarSettings.autoWidth
            local savedBarW = trackedBarSettings.barWidth
            local origRepShown, origRepWidth = repBarEssential.IsShown, repBarEssential.GetWidth
            trackedBarSettings.anchorTo = "disabled"
            ns.CDMBuffLayout.LayoutBars()
            barViewer.points = { { "CENTER", env.UIParent, "CENTER", 0, 0 } }
            essentialProtected = false
            trackedBarSettings.anchorTo = "essential"
            trackedBarSettings.autoWidth = true
            trackedBarSettings.barWidth = 215
            repBarEssential.width = 333
            repBarEssential.IsShown = function() return makeSecret("anchorShown") end
            local okSecShown, errSecShown = pcall(ns.CDMBuffLayout.LayoutBars)
            assert(okSecShown, "Astra R19 Standards #1: secret anchor IsShown must not throw: " .. tostring(errSecShown))
            assert(lastBarRefreshWidth == trackedBarSettings.barWidth,
                ("Opus R20 #3 (M1/M19): secret IsShown must keep barWidth=%d instead of autoWidth=%d (got %s)"):format(
                    trackedBarSettings.barWidth, repBarEssential.width, tostring(lastBarRefreshWidth)))
            assert(barViewer.points[1] and barViewer.points[1][2] ~= repBarEssential,
                "Opus R20 #3 (M18): secret IsShown must NOT re-anchor barViewer to repBarEssential")
            repBarEssential.IsShown = origRepShown
            repBarEssential.GetWidth = function() error("throwing anchor GetWidth") end
            local okThrowW, errThrowW = pcall(firePlayerBarAura)
            assert(okThrowW, "Astra R19 Standards #1: throwing anchor GetWidth with autoWidth must not throw: " .. tostring(errThrowW))
            repBarEssential.GetWidth = origRepWidth
            repBarEssential.width = 200
            trackedBarSettings.barWidth = savedBarW
            trackedBarSettings.autoWidth = savedAutoW
            essentialProtected = true
            ns.CDMBuffLayout.LayoutBars()
        end
        -- Opus R20 #4 (M5): Tracked-bar offset-agnostic preserve in ApplyTrackedBarAnchor during unreadable target
        -- must do 0 failing pins across LayoutBars() + 5 aura events, then pin once to new offset when readable!
        do
            trackedBarSettings.anchorOffsetX = 0
            repBarEssential.left = 100
            ns.CDMBuffLayout.LayoutBars()
            local savedLeftM5 = repBarEssential.GetLeft
            repBarEssential.GetLeft = function() return makeSecret("leftM5") end
            trackedBarSettings.anchorOffsetX = 30
            local refM5, pinM5 = barRefreshCalls, pinHelperCalls
            ns.CDMBuffLayout.LayoutBars()
            for _ = 1, 5 do firePlayerBarAura() end
            assert(barRefreshCalls == refM5 + 1 and pinHelperCalls == pinM5,
                ("Opus R20 #4 (M5): ApplyTrackedBarAnchor with unreadable target & changed offset must do 1 refresh & 0 pins across LayoutBars+5 auras (got ref=%d pin=%d)"):format(
                    barRefreshCalls - refM5, pinHelperCalls - pinM5))
            repBarEssential.GetLeft = savedLeftM5
            firePlayerBarAura()
            assert(pinHelperCalls == pinM5 + 1 and barViewer.points[1] and math.abs(barViewer.points[1][4] - 230) <= 0.05,
                ("Opus R20 #4 (M5 recovery): first readable aura must pin once to x=230 (x=%s pins=%d)"):format(
                    tostring(barViewer.points[1] and barViewer.points[1][4]), pinHelperCalls - pinM5))
            trackedBarSettings.anchorOffsetX = 0
            ns.CDMBuffLayout.LayoutBars()
        end
        -- Astra R20 P2 Spec (refresh storm after throwing IsShown) & Astra R20 P3 Spec (single restricted GetLeft per event):
        -- One throwing IsShown followed by 20 events with restricted geometry must preserve valid pin (0 refreshes, 0 pins)
        -- AND 100 restricted events must read target GetLeft <= 100 times (not 200)!
        do
            local savedShownStorm = repBarEssential.IsShown
            local savedLeftStorm = repBarEssential.GetLeft
            local refStorm, pinStorm = barRefreshCalls, pinHelperCalls
            repBarEssential.IsShown = function() error("transient throwing IsShown") end
            firePlayerBarAura()
            assert(barRefreshCalls == refStorm and pinHelperCalls == pinStorm,
                ("Astra R20 P2 Spec: throwing IsShown with existing valid pin must preserve pin with 0 refreshes & 0 pins (ref=%d pin=%d)"):format(
                    barRefreshCalls - refStorm, pinHelperCalls - pinStorm))
            -- Direct LayoutBars while IsShown throws also preserves valid pin with 0 pins!
            ns.CDMBuffLayout.LayoutBars()
            assert(pinHelperCalls == pinStorm,
                "Astra R20 P2 Spec: direct LayoutBars during throwing IsShown must preserve valid pin with 0 pins")
            -- Opus R21 P3 #3/#4: secret IsShown() on already-pinned protected target also does 0 refreshes, 0 pins & 0 GetLeft reads!
            local secShowLeftReads = 0
            repBarEssential.GetLeft = function(self)
                secShowLeftReads = secShowLeftReads + 1
                return savedLeftStorm(self)
            end
            repBarEssential.IsShown = function() return makeSecret("pinnedSecShown") end
            local refSecShow, pinSecShow = barRefreshCalls, pinHelperCalls
            for _ = 1, 5 do firePlayerBarAura() end
            assert(barRefreshCalls == refSecShow and pinHelperCalls == pinSecShow and secShowLeftReads == 0,
                ("Opus R21 P3 #3/#4: secret IsShown on pinned target must do 0 refreshes, 0 pins, 0 GetLeft (got ref=%d pin=%d left=%d)"):format(
                    barRefreshCalls - refSecShow, pinHelperCalls - pinSecShow, secShowLeftReads))
            repBarEssential.IsShown = savedShownStorm
            local restrictedLeftReads = 0
            repBarEssential.GetLeft = function()
                restrictedLeftReads = restrictedLeftReads + 1
                return makeSecret("restrictedLeftStorm")
            end
            local refAfterStorm, pinAfterStorm = barRefreshCalls, pinHelperCalls
            for _ = 1, 100 do firePlayerBarAura() end
            repBarEssential.GetLeft = savedLeftStorm
            assert(barRefreshCalls == refAfterStorm and pinHelperCalls == pinAfterStorm,
                ("Astra R20 P2 Spec: 100 restricted-geometry events after throwing IsShown must do 0 refreshes & 0 failed pins (ref=%d pin=%d)"):format(
                    barRefreshCalls - refAfterStorm, pinHelperCalls - pinAfterStorm))
            assert(restrictedLeftReads <= 100,
                ("Astra R20 P3 Spec: 100 unchanged restricted-geometry events must read target GetLeft <= 100 times (got %d)"):format(
                    restrictedLeftReads))
        end
        -- R22 (Opus R21 P2 + Astra R21 #1): Relative (non-protected) tracked-bar offset change while anchor IsShown()
        -- returns secret OR throws preserves applied offset in snapshot, does 0 refreshes while unreadable, and recovers
        -- to the new offset on the first readable aura event!
        do
            local savedRelShown = repBarEssential.IsShown
            essentialProtected = false
            trackedBarSettings.anchorOffsetX = 10
            ns.CDMBuffLayout.LayoutBars()
            assert(barViewer.points[1] and barViewer.points[1][2] == repBarEssential and barViewer.points[1][4] == 10,
                "precondition R22 relative offset: anchored at x=10")
            for _, mode in ipairs({ "secret", "throw" }) do
                trackedBarSettings.anchorOffsetX = 10
                repBarEssential.IsShown = savedRelShown
                ns.CDMBuffLayout.LayoutBars()
                if mode == "secret" then
                    repBarEssential.IsShown = function() return makeSecret("relOffSecShown") end
                else
                    repBarEssential.IsShown = function() error("relOffThrowShown") end
                end
                trackedBarSettings.anchorOffsetX = 40
                ns.CDMBuffLayout.Refresh() -- commits snapshot while pin preserved at 10!
                local refUnr = barRefreshCalls
                for _ = 1, 5 do firePlayerBarAura() end
                assert(barRefreshCalls == refUnr and barViewer.points[1] and barViewer.points[1][4] == 10,
                    ("R22 (%s): relative offset change during unknown IsShown must keep x=10 with 0 refreshes (ref=%d x=%s)"):format(
                        mode, barRefreshCalls - refUnr, tostring(barViewer.points[1] and barViewer.points[1][4])))
                repBarEssential.IsShown = savedRelShown
                firePlayerBarAura()
                assert(barRefreshCalls == refUnr + 1 and barViewer.points[1] and barViewer.points[1][4] == 40,
                    ("Opus R21 P2 / Astra R21 #1 (%s): first readable aura event must recover relative tracked bar to x=40 (ref=%d x=%s)"):format(
                        mode, barRefreshCalls - refUnr, tostring(barViewer.points[1] and barViewer.points[1][4])))
                local refSettled = barRefreshCalls
                for _ = 1, 5 do firePlayerBarAura() end
                assert(barRefreshCalls == refSettled,
                    "R22 (" .. mode .. "): subsequent readable aura events must settle to 0 refreshes")
            end
            trackedBarSettings.anchorOffsetX = 0
            essentialProtected = true
            ns.CDMBuffLayout.LayoutBars()
        end
        -- R23 (Astra R22 P2 #2 + Opus R22 M1b):
        --   (a) One-shot IsShown() failure during ApplyTrackedBarAnchor followed by readable IsShown() during commit
        --       MUST still commit applied offsetX=10 (NOT unapplied 40), so next readable aura event recovers to 40!
        --   (b) Protected -> relative transition during unreadable IsShown() MUST preserve absolute pin with 0 churn
        --       while unreadable and commit isProtected=true, then switch to relative on first readable aura event!
        --   (c) Same recovery holds via SyncTrackedBarSnapshot(true) when source viewer is temporarily absent (Opus M1b)!
        do
            -- (a) One-shot IsShown() throw/secret during ApplyTrackedBarAnchor, then readable on commit:
            for _, osMode in ipairs({ "throw", "secret" }) do
                essentialProtected = false
                trackedBarSettings.anchorPlacement = "center"
                trackedBarSettings.anchorOffsetX = 10
                trackedBarSettings.anchorOffsetY = 0
                ns.CDMBuffLayout.LayoutBars()
                assert(barViewer.points[1] and barViewer.points[1][2] == repBarEssential
                    and barViewer.points[1][4] == 10, "precondition R23-2a (" .. osMode .. "): anchored at x=10")
                local savedOS = repBarEssential.IsShown
                local osCount = 0
                repBarEssential.IsShown = function(self)
                    osCount = osCount + 1
                    if osCount == 1 then
                        if osMode == "throw" then error("one-shot IsShown failure during ApplyTrackedBarAnchor") end
                        return makeSecret("oneShotIsShown")
                    end
                    return savedOS(self)
                end
                trackedBarSettings.anchorOffsetX = 40
                ns.CDMBuffLayout.LayoutBars() -- Call 1 (ApplyTrackedBarAnchor) fails; Call 2 (Commit) is readable!
                repBarEssential.IsShown = savedOS
                assert(osCount >= 2 and barViewer.points[1] and barViewer.points[1][4] == 10,
                    "precondition R23-2a (" .. osMode .. "): one-shot preserved x=10 and commit saw readable IsShown")
                local refBeforeOS = barRefreshCalls
                firePlayerBarAura()
                assert(barRefreshCalls == refBeforeOS + 1 and barViewer.points[1] and barViewer.points[1][4] == 40,
                    ("Astra R22 P2 #2a (%s): first readable aura event after one-shot IsShown failure must recover to x=40 (ref=%d x=%s)"):format(
                        osMode, barRefreshCalls - refBeforeOS, tostring(barViewer.points[1] and barViewer.points[1][4])))
            end
            -- (b) Protected -> relative transition during unreadable IsShown()!
            essentialProtected = true
            trackedBarSettings.anchorPlacement = "center"
            trackedBarSettings.anchorOffsetX = 10
            trackedBarSettings.anchorOffsetY = 0
            repBarEssential.left = 200; repTopY = 200; repBotY = 160
            ns.CDMBuffLayout.LayoutBars()
            assert(barViewer.points[1] and barViewer.points[1][2] == env.UIParent,
                "precondition R23-2b: pinned to UIParent while protected")
            local savedProtShown = repBarEssential.IsShown
            repBarEssential.IsShown = function() return makeSecret("protToRelUnreadable") end
            essentialProtected = false
            ns.CDMBuffLayout.LayoutBars() -- preserves absolute pin while unreadable -> commits anchorIsProtected=true!
            local refProtUnr = barRefreshCalls
            for _ = 1, 5 do firePlayerBarAura() end
            assert(barRefreshCalls == refProtUnr and barViewer.points[1] and barViewer.points[1][2] == env.UIParent,
                "Astra R22 P2 #2b: protected->relative during unreadable IsShown must preserve pin with 0 churn while unreadable")
            repBarEssential.IsShown = savedProtShown
            firePlayerBarAura()
            assert(barRefreshCalls == refProtUnr + 1 and barViewer.points[1] and barViewer.points[1][2] == repBarEssential,
                "Astra R22 P2 #2b: first readable aura event must switch from absolute UIParent pin to relative anchorFrame")
            -- (c) SyncTrackedBarSnapshot(true) path when ns.CDMBars is nil while source viewer stays present
            --     (Opus R23 P3-1 M13/M14/M14b/M15 + Astra R23 Standards P2): test BOTH one-shot offset AND
            --     protected->relative transition, PLUS cache-hit clearing anchorPreserved (Opus M18)!
            local savedCDMBars = ns.CDMBars
            essentialProtected = false
            trackedBarSettings.anchorPlacement = "center"
            trackedBarSettings.anchorOffsetX = 10
            ns.CDMBuffLayout.LayoutBars()
            local savedOS2 = repBarEssential.IsShown
            local os2Count = 0
            repBarEssential.IsShown = function(self)
                os2Count = os2Count + 1
                if os2Count == 1 then return makeSecret("syncCommitOneShot") end
                return savedOS2(self)
            end
            ns.CDMBars = nil
            trackedBarSettings.anchorOffsetX = 40
            ns.CDMBuffLayout.LayoutBars() -- commits via SyncTrackedBarSnapshot(true) (harv.valid == false)!
            ns.CDMBars = savedCDMBars
            repBarEssential.IsShown = savedOS2
            assert(os2Count >= 2 and barViewer.points[1] and barViewer.points[1][4] == 10,
                "precondition R24-Sync(true)-offset: preserved x=10 and SyncTrackedBarSnapshot(true) saw readable IsShown")
            local refSyncM1b = barRefreshCalls
            firePlayerBarAura()
            assert(barRefreshCalls == refSyncM1b + 1 and barViewer.points[1] and barViewer.points[1][4] == 40,
                "Opus R23 P3-1 / Astra R23 Standards P2: SyncTrackedBarSnapshot(true) must commit applied offsetX=10 so next aura recovers to 40")
            -- Protected -> relative transition on SyncTrackedBarSnapshot(true) (kills Opus M14/M14b):
            essentialProtected = true
            trackedBarSettings.anchorOffsetX = 10
            ns.CDMBuffLayout.LayoutBars()
            assert(barViewer.points[1] and barViewer.points[1][2] == env.UIParent,
                "precondition R24-Sync(true)-prot: pinned to UIParent")
            local savedProtSync = repBarEssential.IsShown
            repBarEssential.IsShown = function() return makeSecret("syncProtToRel") end
            essentialProtected = false
            ns.CDMBars = nil
            ns.CDMBuffLayout.LayoutBars() -- commits via SyncTrackedBarSnapshot(true) with anchorPreserved=true!
            ns.CDMBars = savedCDMBars
            local refSyncProt = barRefreshCalls
            for _ = 1, 3 do firePlayerBarAura() end
            assert(barRefreshCalls == refSyncProt and barViewer.points[1] and barViewer.points[1][2] == env.UIParent,
                "Opus M14/M14b: SyncTrackedBarSnapshot(true) protected->relative preserves UIParent pin while unreadable")
            repBarEssential.IsShown = savedProtSync
            firePlayerBarAura()
            assert(barRefreshCalls == refSyncProt + 1 and barViewer.points[1] and barViewer.points[1][2] == repBarEssential,
                "Opus M14/M14b: SyncTrackedBarSnapshot(true) protected->relative recovers to relative anchorFrame once readable")
            -- Opus M18: Relative cache-hit clears anchorPreserved so subsequent offset change does NOT stay preserved!
            essentialProtected = false
            trackedBarSettings.anchorOffsetX = 10
            ns.CDMBuffLayout.LayoutBars()
            local savedM18 = repBarEssential.IsShown
            repBarEssential.IsShown = function() return makeSecret("m18Preserve") end
            ns.CDMBuffLayout.LayoutBars() -- sets anchorPreserved = true (matching cache x=10)
            repBarEssential.IsShown = savedM18
            ns.CDMBuffLayout.LayoutBars() -- relative cache-hit MUST clear anchorPreserved = false!
            local refM18 = barRefreshCalls
            for _ = 1, 3 do firePlayerBarAura() end
            assert(barRefreshCalls == refM18,
                "Opus M18: relative cache-hit must clear anchorPreserved so steady aura ticks do 0 refreshes")
            -- (d) Astra R23 Spec P2 #1: Changed placement (center/10 -> right/40) during one-shot throwing,
            --     secret, OR transiently false IsShown() (or a one-shot unresolved target) MUST recover to right/40
            --     on next readable aura event, while permanently false/unreadable/missing stays at 0 churn! "+sync"
            --     commits through SyncTrackedBarSnapshot(true) instead of CommitHarvestedTrackedBarSnapshot.
            for _, failCase in ipairs({ "throw", "secret", "false", "missing", "throw+sync", "secret+sync", "false+sync" }) do
                local failMode, viaSync = failCase:match("^(%a+)(.*)$")
                viaSync = viaSync ~= ""
                essentialProtected = false
                trackedBarSettings.anchorPlacement = "center"
                trackedBarSettings.anchorOffsetX = 10
                ns.CDMBuffLayout.LayoutBars()
                assert(barViewer.points[1] and barViewer.points[1][3] == "CENTER" and barViewer.points[1][4] == 10,
                    "precondition R24-place (" .. failCase .. "): starts at CENTER/10")
                local savedPlShown = repBarEssential.IsShown
                local plCount = 0
                repBarEssential.IsShown = function(self)
                    plCount = plCount + 1
                    if plCount == 1 then
                        if failMode == "throw" then error("one-shot placement IsShown throw") end
                        if failMode == "secret" then return makeSecret("oneShotPlaceSec") end
                        return false
                    end
                    return savedPlShown(self)
                end
                trackedBarSettings.anchorPlacement = "right"
                trackedBarSettings.anchorOffsetX = 40
                local savedPlRefresh = savedCDMBars.Refresh
                if failMode == "missing" then
                    repBarEssential.IsShown = savedPlShown
                    currentEssentialViewer = nil
                    savedCDMBars.Refresh = function(...)
                        currentEssentialViewer = repBarEssential -- resolvable again between Apply and Commit
                        return savedPlRefresh(...)
                    end
                end
                if viaSync then ns.CDMBars = nil end
                ns.CDMBuffLayout.LayoutBars() -- Apply fails (cache cleared), Commit sees readable true!
                ns.CDMBars = savedCDMBars
                savedCDMBars.Refresh = savedPlRefresh
                repBarEssential.IsShown = savedPlShown
                assert(barViewer.points[1] and barViewer.points[1][3] == "CENTER" and barViewer.points[1][4] == 10,
                    "precondition R24-place (" .. failCase .. "): viewer remained at CENTER/10 during failed apply")
                local refPlBefore = barRefreshCalls
                firePlayerBarAura()
                assert(barRefreshCalls == refPlBefore + 1
                    and barViewer.points[1] and barViewer.points[1][3] == "RIGHT" and barViewer.points[1][4] == 40,
                    ("Astra R23 Spec P2 #1 (%s): changed placement center/10->right/40 must recover on first readable aura (ref=%d rel=%s x=%s)"):format(
                        failCase, barRefreshCalls - refPlBefore,
                        tostring(barViewer.points[1] and barViewer.points[1][3]),
                        tostring(barViewer.points[1] and barViewer.points[1][4])))
                -- Also verify permanently-false / permanently-secret stays at 0 churn:
                local savedPerm = repBarEssential.IsShown
                repBarEssential.IsShown = function()
                    if failMode == "false" then return false end
                    if failMode == "secret" then return makeSecret("permPlaceSec") end
                    error("permPlaceThrow")
                end
                if failMode == "missing" then currentEssentialViewer = nil end
                trackedBarSettings.anchorPlacement = "left"
                trackedBarSettings.anchorOffsetX = 25
                if viaSync then ns.CDMBars = nil end
                ns.CDMBuffLayout.LayoutBars()
                ns.CDMBars = savedCDMBars
                local refPerm = barRefreshCalls
                for _ = 1, 5 do firePlayerBarAura() end
                repBarEssential.IsShown = savedPerm
                currentEssentialViewer = repBarEssential
                assert(barRefreshCalls == refPerm,
                    "Astra R23 Spec P2 #1 (" .. failCase .. "): permanently hidden/unreadable target must do 0 aura churn")
            end
            -- (e) Tracked-bar counterpart of Astra R23 Spec P2 #2 (1080p, UIParent scale 0.65): viewer scale secret
            --     while Apply pins but readable again by Commit, so the snapshot already holds the exact offset and
            --     only anchorProvisional can trigger recovery 40.4786 -> 39.8222 (30 checks an error below the 0.5
            --     cache tolerance). An unreadable IsShown() meanwhile must not churn!
            --     "single" recovers from the write that sets anchorProvisional (Opus R24 P3 a), "repeated" from the
            --     cache hit that renews it, after checking that repeated LayoutBars() writes nothing.
            do
                local savedPRTb = ns.Addon.PixelRound
                local savedUIScTb = env.UIParent.GetEffectiveScale
                local savedBVScTb = barViewer.GetEffectiveScale
                local savedRefreshTb = ns.CDMBars.Refresh
                local savedShownTb = repBarEssential.IsShown
                local tbScale = 1.0
                env.UIParent.GetEffectiveScale = function() return 0.65 end
                barViewer.GetEffectiveScale = function() return tbScale end
                ns.Addon.PixelRound = function(_, val, frame)
                    local s = (frame and frame.GetEffectiveScale) and frame:GetEffectiveScale() or nil
                    if env.issecretvalue(s) or type(s) ~= "number" or s <= 0 then
                        s = env.UIParent:GetEffectiveScale()
                    end
                    local px = 768 / (1080 * s)
                    return math.floor(val / px + 0.5) * px
                end
                essentialProtected = false
                trackedBarSettings.anchorPlacement = "center"
                for _, tbCase in ipairs({ { 40, 40.4786, 39.8222 }, { 30, 29.5385, 29.8667 } }) do
                    local tbWantProv, tbWantExact = tbCase[2], tbCase[3]
                    for _, tbMode in ipairs({ "single", "repeated" }) do
                        trackedBarSettings.anchorOffsetX = 10
                        ns.CDMBuffLayout.LayoutBars()
                        trackedBarSettings.anchorOffsetX = tbCase[1]
                        tbScale = makeSecret("tbSecScale1080")
                        local spTbUnr
                        if tbMode == "repeated" then
                            ns.CDMBuffLayout.LayoutBars()
                            spTbUnr = barViewer.setPointCalls or 0
                            ns.CDMBuffLayout.LayoutBars()
                        end
                        ns.CDMBars.Refresh = function(...)
                            tbScale = 1.0 -- readable from here on, i.e. between Apply and Commit
                            return savedRefreshTb(...)
                        end
                        ns.CDMBuffLayout.LayoutBars()
                        ns.CDMBars.Refresh = savedRefreshTb
                        assert(spTbUnr == nil or (barViewer.setPointCalls or 0) == spTbUnr,
                            "Astra R23 Spec P2 #3 (tracked): repeated LayoutBars under secret scale must do 0 extra writes")
                        local tbProv = barViewer.points[1] and barViewer.points[1][4]
                        assert(tbProv and math.abs(tbProv - tbWantProv) < 0.05,
                            ("precondition R24-tracked-provisional (%s): expected ~%s got %s"):format(
                                tbMode, tbWantProv, tostring(tbProv)))
                        repBarEssential.IsShown = function() return makeSecret("tbProvShown") end
                        local refTbUnr = barRefreshCalls
                        for _ = 1, 5 do firePlayerBarAura() end
                        assert(barRefreshCalls == refTbUnr,
                            ("R24 tracked provisional: unreadable IsShown must not refresh on every aura (got %d of 5)"):format(
                                barRefreshCalls - refTbUnr))
                        repBarEssential.IsShown = savedShownTb
                        firePlayerBarAura()
                        local tbExact = barViewer.points[1] and barViewer.points[1][4]
                        assert(tbExact and math.abs(tbExact - tbWantExact) < 0.05,
                            ("R24 tracked provisional (%s): readable aura must recover exact %s (got %s)"):format(
                                tbMode, tbWantExact, tostring(tbExact)))
                        -- Opus R24 P3 c: a LayoutBars() that hits the exact cache must not mark it provisional again.
                        local spTbSteady = barViewer.setPointCalls or 0
                        ns.CDMBuffLayout.LayoutBars()
                        local refTbSteady = barRefreshCalls
                        for _ = 1, 5 do firePlayerBarAura() end
                        assert(barRefreshCalls == refTbSteady and (barViewer.setPointCalls or 0) == spTbSteady,
                            "R24 tracked provisional: 0 refreshes and 0 writes after exact recovery")
                    end
                end
                -- A viewer without GetEffectiveScale can never prove its rounding exact, so it must stay idle:
                barViewer.GetEffectiveScale = nil
                trackedBarSettings.anchorOffsetX = 20
                ns.CDMBuffLayout.LayoutBars()
                local refTbNoScale = barRefreshCalls
                for _ = 1, 5 do firePlayerBarAura() end
                assert(barRefreshCalls == refTbNoScale,
                    "R24 tracked provisional: viewer without GetEffectiveScale must do 0 aura churn")
                ns.Addon.PixelRound = savedPRTb
                env.UIParent.GetEffectiveScale = savedUIScTb
                barViewer.GetEffectiveScale = savedBVScTb
            end
            trackedBarSettings.anchorPlacement = "center"
            trackedBarSettings.anchorOffsetX = 0
            essentialProtected = true
            ns.CDMBuffLayout.LayoutBars()
        end
        -- R23 (Astra R22 P2 #1 + Opus R22 T9): Buff-icon offset change 10->40 while viewer scale is secret AND
        -- UIParent:GetEffectiveScale() throws MUST preserve a pending retry for BOTH protected and relative icons,
        -- recovering to 440 (protected) and 40 (relative) on readable fallback ticks, while unchanged offset stays idle!
        do
            local savedPRBi = ns.Addon.PixelRound
            local savedUIScBi = env.UIParent.GetEffectiveScale
            local savedIVBi = iconViewer
            local savedProtBi = essentialProtected
            local savedBuffTo = buffSettings.anchorTo
            local savedBuffPlace = buffSettings.anchorPlacement
            local savedBuffX = buffSettings.anchorOffsetX
            local savedBuffY = buffSettings.anchorOffsetY
            local throwUIBi = false
            local biScaleVal = 1.0
            env.UIParent.GetEffectiveScale = function()
                if throwUIBi then error("throwing UIParent GetEffectiveScale for buff icon") end
                return 1.0
            end
            ns.Addon.PixelRound = function(_, val, frame)
                local s = (frame and frame.GetEffectiveScale) and frame:GetEffectiveScale() or nil
                if env.issecretvalue(s) or type(s) ~= "number" or s <= 0 then
                    s = env.UIParent:GetEffectiveScale()
                end
                local px = 768 / (1440 * s)
                return math.floor(val / px + 0.5) * px
            end
            for _, protMode in ipairs({ true, false }) do
                essentialProtected = protMode
                local biV = makeWidget({ shown = true, width = 42, height = 42,
                    points = { { "CENTER", nil, "CENTER", 0, 0 } } })
                biV.GetEffectiveScale = function() return biScaleVal end
                iconViewer = biV
                repBarEssential.left = 300; repTopY = 200; repBotY = 160 -- center X = 400
                buffSettings.enabled = true
                buffSettings.anchorTo = "essential"
                buffSettings.anchorPlacement = "center"
                buffSettings.anchorOffsetX = 10
                buffSettings.anchorOffsetY = 0
                biScaleVal = 1.0; throwUIBi = false
                ns.CDMBuffLayout.Refresh()
                local want10 = protMode and 410 or 10
                local want40 = protMode and 440 or 40
                assert(biV.points[1] and math.abs(biV.points[1][4] - want10) <= 0.6,
                    ("precondition R23-1 (prot=%s): expected x=%d got %s"):format(
                        tostring(protMode), want10, tostring(biV.points[1] and biV.points[1][4])))
                -- First verify UNCHANGED offset with secret scale + throwing UIParent produces 0 writes (Opus T9):
                biScaleVal = makeSecret("biSecScale")
                throwUIBi = true
                local setPtBeforeIdle = biV.setPointCalls or 0
                local pinBeforeIdle = pinHelperCalls
                for _ = 1, 3 do
                    now = now + 2
                    iconOnUpdate(biV, 1.0)
                end
                assert((biV.setPointCalls or 0) == setPtBeforeIdle and pinHelperCalls == pinBeforeIdle,
                    "Opus R22 T9 (prot=" .. tostring(protMode) .. "): unchanged offset under unreadable scale must do 0 writes")
                -- Now change raw offset 10 -> 40 while viewer scale is secret & UIParent:GetEffectiveScale() throws!
                buffSettings.anchorOffsetX = 40
                ns.CDMBuffLayout.Refresh()
                -- Astra R23 Spec P2 #3a: While scale remains unreadable, 20 fallback ticks MUST do 0 extra SetPoint writes!
                local setPtDuringUnr = biV.setPointCalls or 0
                local pinDuringUnr = pinHelperCalls
                for _ = 1, 20 do
                    now = now + 2
                    iconOnUpdate(biV, 1.0)
                end
                assert((biV.setPointCalls or 0) == setPtDuringUnr and pinHelperCalls == pinDuringUnr,
                    ("Astra R23 Spec P2 #3a (prot=%s): 20 fallback ticks while scale stays unreadable must do 0 extra writes (sp=%d pin=%d)"):format(
                        tostring(protMode), (biV.setPointCalls or 0) - setPtDuringUnr, pinHelperCalls - pinDuringUnr))
                -- Restore readable scales and run fallback ticks (NO explicit Refresh!):
                biScaleVal = 1.0
                throwUIBi = false
                for _ = 1, 3 do
                    now = now + 2
                    iconOnUpdate(biV, 1.0)
                end
                assert(biV.points[1] and math.abs(biV.points[1][4] - want40) <= 0.6,
                    ("Astra R22 P2 #1 (prot=%s): changed offset 10->40 during unreadable scale must recover to %d on readable tick (got %s)"):format(
                        tostring(protMode), want40, tostring(biV.points[1] and biV.points[1][4])))
            end
            -- Astra R23 Spec P2 #2 (1080p viewer scale=1, UIParent scale=0.65: offset->40 during secret viewer scale
            -- commits provisional 40.4786; once readable, fallback tick MUST recover exact 39.8222 with 0 steady churn!)
            do
                essentialProtected = false
                local bi1080 = makeWidget({ shown = true, width = 42, height = 42,
                    points = { { "CENTER", nil, "CENTER", 0, 0 } } })
                local vScale1080 = 1.0
                local round1080Calls = 0
                bi1080.GetEffectiveScale = function() return vScale1080 end
                env.UIParent.GetEffectiveScale = function() return 0.65 end
                ns.Addon.PixelRound = function(_, val, frame)
                    round1080Calls = round1080Calls + 1
                    local s = (frame and frame.GetEffectiveScale) and frame:GetEffectiveScale() or nil
                    if env.issecretvalue(s) or type(s) ~= "number" or s <= 0 then
                        s = env.UIParent:GetEffectiveScale()
                    end
                    local px = 768 / (1080 * s)
                    return math.floor(val / px + 0.5) * px
                end
                iconViewer = bi1080
                buffSettings.enabled = true
                buffSettings.anchorTo = "essential"
                buffSettings.anchorPlacement = "center"
                buffSettings.anchorOffsetY = 0
                -- 40 is the reported case; 30 checks a provisional error below the 0.5 cache tolerance.
                for _, c1080 in ipairs({ { 30, 29.5385, 29.8667 }, { 40, 40.4786, 39.8222 } }) do
                    local wantProv, wantExact = c1080[2], c1080[3]
                    for _, biMode in ipairs({ "single", "repeated" }) do
                        buffSettings.anchorOffsetX = 10
                        ns.CDMBuffLayout.Refresh()
                        vScale1080 = makeSecret("secScale1080")
                        buffSettings.anchorOffsetX = c1080[1]
                        ns.CDMBuffLayout.Refresh()
                        local provX = bi1080.points[1] and bi1080.points[1][4]
                        assert(provX and math.abs(provX - wantProv) < 0.05,
                            ("precondition Astra R23 P2 #2: expected provisional ~%s got %s"):format(wantProv, tostring(provX)))
                        -- "repeated": while scale stays secret, neither 10 fallback ticks nor a repeated Refresh() may
                        -- write, and the ticks must not even recompute the rounding. "single" skips that, so only the
                        -- write above can have marked the anchor provisional (Opus R24 P3 b).
                        if biMode == "repeated" then
                            local sp1080Unr = bi1080.setPointCalls or 0
                            local round1080Unr = round1080Calls
                            for _ = 1, 10 do
                                now = now + 2
                                iconOnUpdate(bi1080, 1.0)
                            end
                            assert((bi1080.setPointCalls or 0) == sp1080Unr and round1080Calls == round1080Unr,
                                ("Astra R23 P2 #2/#3: 0 writes/rounding while 1080p viewer scale remains secret (sp=%d round=%d)"):format(
                                    (bi1080.setPointCalls or 0) - sp1080Unr, round1080Calls - round1080Unr))
                            ns.CDMBuffLayout.Refresh()
                            assert((bi1080.setPointCalls or 0) == sp1080Unr,
                                "Astra R23 P2 #3: repeated Refresh() under secret viewer scale must do 0 extra writes")
                        end
                        -- Restore readable viewer scale 1.0 -> recovers the exact offset!
                        vScale1080 = 1.0
                        now = now + 2
                        iconOnUpdate(bi1080, 1.0)
                        local exactX = bi1080.points[1] and bi1080.points[1][4]
                        assert(exactX and math.abs(exactX - wantExact) < 0.05,
                            ("Astra R23 P2 #2 (%s): relative buff icon must recover exact %s (got %s)"):format(
                                biMode, wantExact, tostring(exactX)))
                        -- Steady state after recovery, also once a Refresh() hit the exact cache: 10 ticks -> 0 writes!
                        local sp1080Post = bi1080.setPointCalls or 0
                        ns.CDMBuffLayout.Refresh()
                        for _ = 1, 10 do
                            now = now + 2
                            iconOnUpdate(bi1080, 1.0)
                    end
                    assert((bi1080.setPointCalls or 0) == sp1080Post,
                        "Astra R23 P2 #2: 0 writes after exact recovery")
                    end
                end
                -- Astra R23 Spec P2 #3b: Unchanged relative anchor with secret or throwing GetPoint -> 20 ticks = 0 writes!
                local savedGP1080 = bi1080.GetPoint
                for _, gpMode in ipairs({ "secret", "throw" }) do
                    bi1080.GetPoint = function()
                        if gpMode == "secret" then return makeSecret("relGetPointSec"), repBarEssential, "CENTER", 39.8222, 0 end
                        error("relGetPointThrow")
                    end
                    local spGP = bi1080.setPointCalls or 0
                    for _ = 1, 20 do
                        now = now + 2
                        iconOnUpdate(bi1080, 1.0)
                    end
                    ns.CDMBuffLayout.Refresh() -- explicit re-apply takes the same preserve path
                    assert((bi1080.setPointCalls or 0) == spGP,
                        "Astra R23 P2 #3b (" .. gpMode .. "): unchanged relative anchor with unreadable GetPoint must do 0 writes")
                end
                bi1080.GetPoint = savedGP1080
                -- Astra R23 Standards P3: nil initial GetNumPoints() MUST NOT permanently lose original TOPLEFT/117!
                local biNilOrig = makeWidget({ shown = true, width = 42, height = 42,
                    points = { { "TOPLEFT", env.UIParent, "TOPLEFT", 117, -12 } } })
                local savedOrigGN = biNilOrig.GetNumPoints
                local returnNilOrig = true
                biNilOrig.GetNumPoints = function(self)
                    if returnNilOrig then return nil end
                    return savedOrigGN(self)
                end
                iconViewer = biNilOrig
                buffSettings.anchorTo = "essential"
                buffSettings.anchorPlacement = "center"
                buffSettings.anchorOffsetX = 10
                ns.CDMBuffLayout.Refresh() -- nil GetNumPoints rejected -> anchorPending=true, originalPoints NOT captured empty!
                returnNilOrig = false
                now = now + 2
                iconOnUpdate(biNilOrig, 1.0) -- captures real TOPLEFT/117 and applies essential anchor!
                buffSettings.anchorTo = "disabled"
                ns.CDMBuffLayout.Refresh() -- restores TOPLEFT/117!
                assert(biNilOrig.points[1] and biNilOrig.points[1][1] == "TOPLEFT" and biNilOrig.points[1][4] == 117,
                    ("Astra R23 Standards P3: nil initial GetNumPoints must not lose original TOPLEFT/117 (got %s/%s)"):format(
                        tostring(biNilOrig.points[1] and biNilOrig.points[1][1]),
                        tostring(biNilOrig.points[1] and biNilOrig.points[1][4])))
            end
            ns.Addon.PixelRound = savedPRBi
            env.UIParent.GetEffectiveScale = savedUIScBi
            iconViewer = savedIVBi
            essentialProtected = savedProtBi
            buffSettings.anchorTo = savedBuffTo
            buffSettings.anchorPlacement = savedBuffPlace
            buffSettings.anchorOffsetX = savedBuffX
            buffSettings.anchorOffsetY = savedBuffY
        end
        -- R22 (Astra R21 #5): Combined secret viewer scale + throwing UIParent:GetEffectiveScale() + changed offset
        -- MUST NOT throw out of PixelRound / SyncTrackedBarSnapshot / aura callback, and recovers once readable!
        do
            local savedPR = ns.Addon.PixelRound
            local savedUISc = env.UIParent.GetEffectiveScale
            local throwUI = false
            env.UIParent.GetEffectiveScale = function()
                if throwUI then error("throwing UIParent GetEffectiveScale") end
                return uiScaleVal
            end
            ns.Addon.PixelRound = function(_, val, frame)
                local s = (frame and frame.GetEffectiveScale) and frame:GetEffectiveScale() or nil
                if env.issecretvalue(s) or type(s) ~= "number" or s <= 0 then
                    s = env.UIParent:GetEffectiveScale()
                end
                local px = 768 / (1440 * s)
                return math.floor(val / px + 0.5) * px
            end
            bvScaleVal, uiScaleVal = 1.0, 1.0
            trackedBarSettings.anchorOffsetX = 10
            ns.CDMBuffLayout.LayoutBars()
            bvScaleVal = makeSecret("combViewerScale")
            throwUI = true
            trackedBarSettings.anchorOffsetX = 40
            local refComb, pinComb = barRefreshCalls, pinHelperCalls
            for _ = 1, 5 do
                local okComb, errComb = pcall(firePlayerBarAura)
                assert(okComb, "Astra R21 #5: combined secret viewer scale + throwing UIParent scale must not escape: " .. tostring(errComb))
            end
            assert(barRefreshCalls == refComb and pinHelperCalls == pinComb,
                ("Astra R21 #5: combined unreadable scales with changed offset must preserve pin with 0 refreshes & 0 pins (ref=%d pin=%d)"):format(
                    barRefreshCalls - refComb, pinHelperCalls - pinComb))
            throwUI = false
            bvScaleVal = 1.0
            firePlayerBarAura()
            assert(barRefreshCalls == refComb + 1 and pinHelperCalls == pinComb + 1,
                "Astra R21 #5: once scales become readable, first aura event refreshes & pins once to new offset")
            ns.Addon.PixelRound = savedPR
            env.UIParent.GetEffectiveScale = savedUISc
            trackedBarSettings.anchorOffsetX = 0
            ns.CDMBuffLayout.LayoutBars()
        end
        -- R25 (Astra R24 Spec P2 #1): a protected target WITHOUT a matching cached pin (placement just changed) whose
        -- geometry, viewer scale or UIParent scale is secret or throws: 0 pin attempts and 0 refreshes across 20
        -- unrelated aura events / fallback ticks, child updates still reach the renderer, and the first readable
        -- event / tick pins. Same for buff icons.
        do
            local savedIV25, savedPin25 = iconViewer, ns.Helpers.PinFrameToTargetAbsolute
            local savedBuffTo25, savedBuffPlace25 = buffSettings.anchorTo, buffSettings.anchorPlacement
            local savedBuffX25, savedPowerBar25 = buffSettings.anchorOffsetX, ns.Addon.powerBar
            local geomIcon = makeWidget({ shown = true, width = 42, height = 42 })
            geomIcon.GetEffectiveScale = function() return 1.0 end
            local geomIconSizes = 0
            local origGeomSetSize = geomIcon.SetSize
            geomIcon.SetSize = function(...)
                geomIconSizes = geomIconSizes + 1
                return origGeomSetSize(...)
            end
            local geomChild = makeNativeBarChild(97000, 50, true, true, nil)
            nativeChildren[#nativeChildren + 1] = geomChild
            repBarEssential.left, repBarEssential.width = 100, 200
            repTopY, repBotY = 300, 200
            bvScaleVal, uiScaleVal = 1.0, 1.0
            buffSettings.anchorTo = "essential"
            local function barX() return barViewer.points[1] and barViewer.points[1][4] end
            local function iconX() return geomIcon.points[1] and geomIcon.points[1][4] end
            local function tickIcon(n)
                for _ = 1, n do
                    now = now + 2
                    iconOnUpdate(geomIcon, 1.0)
                end
            end
            local function resetTo(placement, offsetX)
                essentialProtected = true
                trackedBarSettings.anchorPlacement, trackedBarSettings.anchorOffsetX = placement, offsetX
                buffSettings.anchorPlacement, buffSettings.anchorOffsetX = placement, offsetX
                iconViewer = geomIcon
                ns.CDMBuffLayout.LayoutIcons()
                ns.CDMBuffLayout.LayoutBars()
            end
            local geomProbes = {
                { repBarEssential, "GetLeft" }, { repBarEssential, "GetRight" }, { repBarEssential, "GetTop" },
                { repBarEssential, "GetBottom" }, { repBarEssential, "GetEffectiveScale" },
                { barViewer, "GetEffectiveScale", geomIcon }, { env.UIParent, "GetEffectiveScale" },
            }
            for caseIdx, probe in ipairs(geomProbes) do
                for _, geomMode in ipairs({ "throw", "secret" }) do
                    local owner, method, iconOwner = probe[1], probe[2], probe[3]
                    local label = ("%s #%d %s"):format(geomMode, caseIdx, method)
                    resetTo("center", 10)
                    assert(barX() == 210 and iconX() == 210, "precondition R25 uncached (" .. label .. "): pinned at 210")
                    local savedMethod, savedIconMethod = owner[method], iconOwner and iconOwner[method]
                    local function unreadable()
                        if geomMode == "throw" then error("R25 throwing " .. method) end
                        return makeSecret("r25Geometry")
                    end
                    owner[method] = unreadable
                    if iconOwner then iconOwner[method] = unreadable end
                    trackedBarSettings.anchorPlacement, trackedBarSettings.anchorOffsetX = "right", 40
                    buffSettings.anchorPlacement, buffSettings.anchorOffsetX = "right", 40
                    -- Buff icons: the layout must finish, and only the pin has to wait.
                    local pinG, sizesG, spG = pinHelperCalls, geomIconSizes, geomIcon.setPointCalls
                    ns.CDMBuffLayout.LayoutIcons()
                    assert(geomIconSizes == sizesG + 1,
                        "R25 uncached icon (" .. label .. "): unreadable target must not abort LayoutIcons")
                    tickIcon(20)
                    assert(pinHelperCalls == pinG and geomIcon.setPointCalls == spG and geomIconSizes == sizesG + 1,
                        ("R25 uncached icon (%s): 20 ticks must do 0 pins/writes/layouts (pin=%d sp=%d size=%d)"):format(
                            label, pinHelperCalls - pinG, geomIcon.setPointCalls - spG, geomIconSizes - sizesG - 1))
                    -- Tracked bars: one refresh for the changed placement, then idle.
                    local refG = barRefreshCalls
                    firePlayerBarAura()
                    assert(barRefreshCalls == refG + 1 and pinHelperCalls == pinG,
                        "R25 uncached bar (" .. label .. "): changed placement must refresh once without a pin attempt")
                    for _ = 1, 20 do firePlayerBarAura() end
                    assert(barRefreshCalls == refG + 1 and pinHelperCalls == pinG and barX() == 210,
                        ("R25 uncached bar (%s): 20 unrelated auras must do 0 refreshes & 0 pins (ref=%d pin=%d)"):format(
                            label, barRefreshCalls - refG - 1, pinHelperCalls - pinG))
                    local freshID = 97000 + caseIdx * 2 + (geomMode == "throw" and 0 or 1)
                    geomChild.cooldownID, geomChild.cooldownInfo = freshID, { spellID = freshID }
                    firePlayerBarAura()
                    local sawFresh = false
                    for _, ent in ipairs(lastBarRefreshEntries) do
                        if ent.cooldownID == freshID then sawFresh = true end
                    end
                    assert(barRefreshCalls == refG + 2 and sawFresh and pinHelperCalls == pinG,
                        "R25 uncached bar (" .. label .. "): changed cooldownID must reach the renderer without a pin attempt")
                    -- A hidden target replaces the unreadable one and must settle too.
                    if geomMode == "secret" then
                        repBarEssential.shown = false
                        firePlayerBarAura()
                        local refHidden = barRefreshCalls
                        for _ = 1, 5 do firePlayerBarAura() end
                        assert(barRefreshCalls == refHidden,
                            "R25 uncached bar (" .. label .. "): target hidden meanwhile must do 0 aura churn")
                        repBarEssential.shown = true
                        firePlayerBarAura()
                    end
                    -- Readable again: the very first event / tick pins, then both stay idle.
                    owner[method] = savedMethod
                    if iconOwner then iconOwner[method] = savedIconMethod end
                    local refBack = barRefreshCalls
                    firePlayerBarAura()
                    assert(barRefreshCalls == refBack + 1 and pinHelperCalls == pinG + 1 and barX() == 340,
                        ("R25 uncached bar (%s): first readable aura must pin at 340 (x=%s pin=%d)"):format(
                            label, tostring(barX()), pinHelperCalls - pinG))
                    tickIcon(1)
                    assert(pinHelperCalls == pinG + 2 and iconX() == 340,
                        ("R25 uncached icon (%s): first readable tick must pin at 340 (x=%s)"):format(
                            label, tostring(iconX())))
                    for _ = 1, 5 do firePlayerBarAura() end
                    tickIcon(5)
                    assert(barRefreshCalls == refBack + 1 and pinHelperCalls == pinG + 2,
                        "R25 uncached (" .. label .. "): 0 churn once pinned")
                end
            end

            -- The pin helper reads the geometry once more; a throw there must not abort either layout.
            resetTo("center", 10)
            trackedBarSettings.anchorPlacement, buffSettings.anchorPlacement = "right", "right"
            local pinThrows = true
            ns.Helpers.PinFrameToTargetAbsolute = function(...)
                if pinThrows then error("pin helper throws after a readable preflight") end
                return savedPin25(...)
            end
            local refThrow, sizesThrow = barRefreshCalls, geomIconSizes
            ns.CDMBuffLayout.LayoutBars()
            ns.CDMBuffLayout.LayoutIcons()
            assert(barRefreshCalls == refThrow + 1 and geomIconSizes == sizesThrow + 1,
                "R25: throwing pin helper must not abort LayoutBars/LayoutIcons")
            pinThrows = false
            firePlayerBarAura()
            tickIcon(1)
            assert(barX() == 310 and iconX() == 310, "R25: both viewers must pin on the next event/tick after the throw")
            ns.Helpers.PinFrameToTargetAbsolute = savedPin25

            -- A provisional relative anchor whose target turns protected and unreadable must not keep refreshing.
            essentialProtected = false
            bvScaleVal = makeSecret("r25ProvThenProt")
            trackedBarSettings.anchorPlacement, trackedBarSettings.anchorOffsetX = "center", 33
            ns.CDMBuffLayout.LayoutBars()
            bvScaleVal = 1.0
            essentialProtected = true
            local savedLeftProv = repBarEssential.GetLeft
            repBarEssential.GetLeft = function() return makeSecret("r25ProvLeft") end
            firePlayerBarAura()
            local refProv = barRefreshCalls
            for _ = 1, 5 do firePlayerBarAura() end
            assert(barRefreshCalls == refProv, "R25: provisional anchor -> unreadable protected target must do 0 aura churn")

            -- Astra R24 Spec P2 #2, unreadable variant: Apply waits for Essential (protected, unreadable) while the
            -- resource bar turns visible before Commit. The next aura event must switch to the resource bar.
            local rbShows = 0
            local rb = makeWidget({ shown = true, width = 200, height = 20 })
            rb.IsShown = function()
                rbShows = rbShows + 1
                return rbShows > 1
            end
            ns.Addon.powerBar = rb
            trackedBarSettings.anchorPlacement, trackedBarSettings.anchorOffsetX = "onTopResourceBars", 0
            ns.CDMBuffLayout.LayoutBars()
            assert(rbShows >= 2 and barViewer.points[1][2] ~= rb, "precondition R25-2: commit saw the visible resource bar")
            local refRB = barRefreshCalls
            firePlayerBarAura()
            assert(barRefreshCalls == refRB + 1 and barViewer.points[1][2] == rb,
                "R25-2 (unreadable Essential): next aura event must attach to the resource bar")
            repBarEssential.GetLeft = savedLeftProv

            -- Astra R24 Spec P2 #2: Apply falls back to Essential, the resource bar is readable again by Commit. Both
            -- commit paths must record Essential, so the next aura event moves the viewer to the resource bar.
            for _, rbCase in ipairs({ "relative", "protected", "relative+sync", "protected+sync" }) do
                essentialProtected = rbCase:find("protected", 1, true) ~= nil
                trackedBarSettings.anchorPlacement = "center"
                ns.CDMBuffLayout.LayoutBars()
                trackedBarSettings.anchorPlacement = "onTopResourceBars"
                rbShows = 0
                local savedBars25 = ns.CDMBars
                if rbCase:find("+sync", 1, true) then ns.CDMBars = nil end
                ns.CDMBuffLayout.LayoutBars()
                ns.CDMBars = savedBars25
                local fallbackRel = essentialProtected and env.UIParent or repBarEssential
                assert(rbShows >= 2 and barViewer.points[1][2] == fallbackRel,
                    "precondition R25-2 (" .. rbCase .. "): attached to Essential, commit saw the resource bar")
                refRB = barRefreshCalls
                firePlayerBarAura()
                assert(barRefreshCalls == refRB + 1 and barViewer.points[1][2] == rb,
                    "Astra R24 Spec P2 #2 (" .. rbCase .. "): next aura event must attach to the readable resource bar")
                for _ = 1, 20 do firePlayerBarAura() end
                assert(barRefreshCalls == refRB + 1, "R25-2 (" .. rbCase .. "): 0 churn once attached")
            end

            -- Same rule when Apply stood down for an external anchor that is gone by Commit.
            essentialProtected = false
            trackedBarSettings.anchorPlacement = "center"
            buffBarExternallyAnchored = true
            barViewer:ClearAllPoints()
            barViewer:SetPoint("CENTER", env.UIParent, "CENTER", 77, 0)
            local savedRefresh25 = ns.CDMBars.Refresh
            ns.CDMBars.Refresh = function(...)
                buffBarExternallyAnchored = false
                return savedRefresh25(...)
            end
            ns.CDMBuffLayout.LayoutBars()
            ns.CDMBars.Refresh = savedRefresh25
            assert(barX() == 77, "precondition R25-2 (external): Apply left the external anchor alone")
            firePlayerBarAura()
            assert(barViewer.points[1][2] == repBarEssential,
                "R25-2 (external): next aura event must anchor once external ownership ended before Commit")

            ns.Addon.powerBar = savedPowerBar25
            nativeChildren[#nativeChildren] = nil
            iconViewer = savedIV25
            buffSettings.anchorTo, buffSettings.anchorPlacement = savedBuffTo25, savedBuffPlace25
            buffSettings.anchorOffsetX = savedBuffX25
            essentialProtected = true
            trackedBarSettings.anchorPlacement, trackedBarSettings.anchorOffsetX = "center", 0
            ns.CDMBuffLayout.LayoutBars()
        end
        -- R25 (Astra R24 Spec P2 #3): relative offsets are exact for one viewer scale. Checked at 1080p with UIParent
        -- scale 0.65 against the real core/scaling.lua and against a mock that reads the frame scale the same way.
        do
            local savedPR25, savedUISc25 = ns.Addon.PixelRound, env.UIParent.GetEffectiveScale
            local savedBVSc25, savedIV25 = barViewer.GetEffectiveScale, iconViewer
            local savedBuffTo25, savedBuffPlace25 = buffSettings.anchorTo, buffSettings.anchorPlacement
            local savedBuffX25, savedRefresh25 = buffSettings.anchorOffsetX, ns.CDMBars.Refresh
            local savedShown25 = repBarEssential.IsShown
            local uiScale25 = 0.65
            env.UIParent.GetEffectiveScale = function() return uiScale25 end
            local realCore = { RegisterEvent = noop }
            loadInEnv("core/scaling.lua", makeEnv({
                UIParent = env.UIParent,
                issecretvalue = isSecretSentinel,
                GetPhysicalScreenSize = function() return 1920, 1080 end,
                GetScreenWidth = function() return 1920 end,
                GetScreenHeight = function() return 1080 end,
                InCombatLockdown = function() return false end,
            }), "QUI", { Addon = realCore, Helpers = ns.Helpers })
            local rounders = {
                real = function(_, val, frame) return realCore:PixelRound(val, frame) end,
                mock = function(_, val, frame)
                    local s = frame:GetEffectiveScale()
                    if isSecretSentinel(s) then s = env.UIParent:GetEffectiveScale() end
                    local px = 768 / (1080 * s)
                    return math.floor(val / px + 0.5) * px
                end,
            }
            -- Viewer scale shared by both viewers. A non-nil readBudget makes every read after it secret.
            local viewerScale25, readBudget = 1.0, nil
            local function readScale25()
                if readBudget then
                    readBudget = readBudget - 1
                    if readBudget < 0 then return makeSecret("r25SecondScaleRead") end
                end
                return viewerScale25
            end
            local scaleIcon = makeWidget({ shown = true, width = 42, height = 42 })
            scaleIcon.GetEffectiveScale = readScale25
            barViewer.GetEffectiveScale = readScale25
            essentialProtected = false
            buffSettings.anchorTo = "essential"
            iconViewer = scaleIcon
            local function xOf(viewer) return viewer.points[1] and viewer.points[1][4] end
            local function near(actual, expected) return actual ~= nil and math.abs(actual - expected) < 1e-4 end
            local function tickIcon(n)
                for _ = 1, n do
                    now = now + 2
                    iconOnUpdate(scaleIcon, 1.0)
                end
            end
            local function setOffset(offsetX, placement)
                trackedBarSettings.anchorPlacement, trackedBarSettings.anchorOffsetX = placement or "center", offsetX
                buffSettings.anchorPlacement, buffSettings.anchorOffsetX = placement or "center", offsetX
            end
            local function layoutBoth()
                ns.CDMBuffLayout.LayoutIcons()
                ns.CDMBuffLayout.LayoutBars()
            end
            local function assertIdle(label)
                local refI, spB, spI = barRefreshCalls, barViewer.setPointCalls, scaleIcon.setPointCalls
                for _ = 1, 20 do firePlayerBarAura() end
                tickIcon(20)
                assert(barRefreshCalls == refI and barViewer.setPointCalls == spB and scaleIcon.setPointCalls == spI,
                    ("%s: must stay idle (ref=%d bar=%d icon=%d)"):format(label, barRefreshCalls - refI,
                        barViewer.setPointCalls - spB, scaleIcon.setPointCalls - spI))
            end
            for _, implName in ipairs({ "real", "mock" }) do
                local roundCalls = 0
                ns.Addon.PixelRound = function(...)
                    roundCalls = roundCalls + 1
                    return rounders[implName](...)
                end
                local tag = "R25-3 (" .. implName .. ") "

                -- Readable scale read followed by secret ones: exact 39.8222, never the 40.4786 fallback.
                viewerScale25, readBudget = 1.0, nil
                setOffset(10)
                layoutBoth()
                setOffset(40)
                readBudget = 1
                ns.CDMBuffLayout.LayoutIcons()
                readBudget = 1
                ns.CDMBuffLayout.LayoutBars()
                readBudget = nil
                assert(near(xOf(scaleIcon), 39.822222) and near(xOf(barViewer), 39.822222),
                    ("%ssecret second scale read must not replace the exact offset (icon=%s bar=%s)"):format(
                        tag, tostring(xOf(scaleIcon)), tostring(xOf(barViewer))))
                assertIdle(tag .. "after secret second scale read")
                assert(near(xOf(scaleIcon), 39.822222) and near(xOf(barViewer), 39.822222),
                    tag .. "20 readable updates must keep 39.8222")
                -- Same for the auto width: 200 is 199.8222 at scale 1 and 200.2051 through the fallback.
                local savedGW25 = repBarEssential.GetWidth
                trackedBarSettings.autoWidth = true
                repBarEssential.GetWidth = function()
                    readBudget = 1
                    return 200
                end
                ns.CDMBuffLayout.LayoutBars()
                readBudget = nil
                repBarEssential.GetWidth = savedGW25
                trackedBarSettings.autoWidth = false
                assert(near(lastBarRefreshWidth, 199.822222),
                    tag .. "secret second scale read must not replace the exact bar width, got " .. tostring(lastBarRefreshWidth))
                ns.CDMBuffLayout.LayoutBars()

                -- Readable scale change 1.0 -> 0.65: 40 moves by more than the 0.5 cache tolerance, 30 by less.
                for _, sc in ipairs({ { 40, 39.822222, 40.478632 }, { 30, 29.866667, 29.538462 } }) do
                    viewerScale25 = 1.0
                    setOffset(sc[1])
                    layoutBoth()
                    assert(near(xOf(scaleIcon), sc[2]) and near(xOf(barViewer), sc[2]), tag .. "precondition at scale 1")
                    viewerScale25 = 0.65
                    local refScale = barRefreshCalls
                    firePlayerBarAura()
                    tickIcon(1)
                    assert(barRefreshCalls == refScale + 1 and near(xOf(barViewer), sc[3]),
                        ("%s%d: scale change must re-round the tracked bar once (ref=%d x=%s)"):format(
                            tag, sc[1], barRefreshCalls - refScale, tostring(xOf(barViewer))))
                    assert(near(xOf(scaleIcon), sc[3]),
                        ("%s%d: scale change must re-round the buff icon (x=%s)"):format(tag, sc[1], tostring(xOf(scaleIcon))))
                    layoutBoth()
                    assertIdle(tag .. sc[1] .. " after scale change")
                    viewerScale25 = makeSecret("r25ScaleGone")
                    layoutBoth()
                    assertIdle(tag .. sc[1] .. " while scale is secret")
                    -- The scale changed while it was unreadable: the first readable update re-rounds.
                    viewerScale25 = 1.0
                    firePlayerBarAura()
                    tickIcon(1)
                    assert(near(xOf(barViewer), sc[2]) and near(xOf(scaleIcon), sc[2]),
                        tag .. sc[1] .. ": scale changed while secret must re-round once readable")
                    -- A scale change behind an unreadable IsShown() has to wait for it without refreshing.
                    layoutBoth()
                    repBarEssential.IsShown = function() return makeSecret("r25ScaleShown") end
                    viewerScale25 = 0.65
                    local refHiddenScale = barRefreshCalls
                    for _ = 1, 20 do firePlayerBarAura() end
                    repBarEssential.IsShown = savedShown25
                    assert(barRefreshCalls == refHiddenScale and near(xOf(barViewer), sc[2]),
                        ("%s%d: scale change behind secret IsShown must do 0 refreshes (ref=%d)"):format(
                            tag, sc[1], barRefreshCalls - refHiddenScale))
                    firePlayerBarAura()
                    assert(near(xOf(barViewer), sc[3]), tag .. sc[1] .. ": must re-round once IsShown reads again")
                    viewerScale25 = 1.0
                    layoutBoth()
                    -- Scale changes between Apply and Commit, so the snapshot already has the new offset.
                    viewerScale25 = 1.0
                    ns.CDMBars.Refresh = function(...)
                        viewerScale25 = 0.65
                        return savedRefresh25(...)
                    end
                    ns.CDMBuffLayout.LayoutBars()
                    ns.CDMBars.Refresh = savedRefresh25
                    assert(near(xOf(barViewer), sc[2]), tag .. "precondition: Apply still saw scale 1")
                    firePlayerBarAura()
                    assert(near(xOf(barViewer), sc[3]),
                        ("%s%d: scale change between Apply and Commit must recover (x=%s)"):format(
                            tag, sc[1], tostring(xOf(barViewer))))
                    -- Placement changes under a secret scale and reuses the offset rounded at 1.0; a different scale
                    -- afterwards must still be noticed.
                    viewerScale25 = 1.0
                    layoutBoth()
                    viewerScale25 = makeSecret("r25PlacementSecret")
                    setOffset(sc[1], "right")
                    layoutBoth()
                    assert(near(xOf(scaleIcon), sc[2]) and near(xOf(barViewer), sc[2]),
                        tag .. "precondition: placement change reuses the rounded offset")
                    viewerScale25 = 0.65
                    firePlayerBarAura()
                    tickIcon(1)
                    assert(near(xOf(scaleIcon), sc[3]) and near(xOf(barViewer), sc[3]),
                        ("%s%d: scale change after a secret-scale placement must re-round (icon=%s bar=%s)"):format(
                            tag, sc[1], tostring(xOf(scaleIcon)), tostring(xOf(barViewer))))
                end

                -- A zero offset rounds to zero at every scale: no write, no refresh, and the icon ticks settle.
                viewerScale25 = 1.0
                setOffset(0)
                layoutBoth()
                viewerScale25 = 0.65
                assertIdle(tag .. "zero offset after scale change")
                local roundsZero = roundCalls
                tickIcon(10)
                assert(roundCalls == roundsZero, tag .. "zero offset: ticks must settle after a scale change")

                -- Opus R24 nit: a provisional icon whose target IsShown() turns secret must not retry per tick
                -- while the scale stays secret, and still recovers once the scale and then IsShown() read again.
                for _, sc in ipairs({ { 40, 39.822222 }, { 30, 29.866667 } }) do
                    viewerScale25 = 1.0
                    setOffset(10)
                    ns.CDMBuffLayout.LayoutIcons()
                    viewerScale25 = makeSecret("r25NitScale")
                    setOffset(sc[1])
                    ns.CDMBuffLayout.LayoutIcons()
                    repBarEssential.IsShown = function() return makeSecret("r25NitShown") end
                    ns.CDMBuffLayout.LayoutIcons()
                    local roundsNit, spNit = roundCalls, scaleIcon.setPointCalls
                    tickIcon(10)
                    assert(roundCalls == roundsNit and scaleIcon.setPointCalls == spNit,
                        tag .. "secret IsShown + secret scale: 10 ticks must not re-run ApplyBuffIconAnchor")
                    viewerScale25 = 1.0
                    tickIcon(3)
                    assert(scaleIcon.setPointCalls == spNit, tag .. "secret IsShown must keep the last anchor")
                    repBarEssential.IsShown = savedShown25
                    tickIcon(1)
                    assert(near(xOf(scaleIcon), sc[2]),
                        ("%s%d: must recover once IsShown reads again (x=%s)"):format(tag, sc[1], tostring(xOf(scaleIcon))))
                end

                -- UIParent scale 0.5: 10 rounds to 9.9556 both provisionally and at scale 1. Seeing that under a
                -- secret IsShown() must not mark the anchor exact while its scale is unknown.
                uiScale25 = 0.5
                viewerScale25 = makeSecret("r25EqualScale")
                setOffset(20)
                ns.CDMBuffLayout.LayoutIcons()
                setOffset(10)
                ns.CDMBuffLayout.LayoutIcons()
                assert(near(xOf(scaleIcon), 9.955556), tag .. "precondition: provisional 9.9556")
                repBarEssential.IsShown = function() return makeSecret("r25EqualShown") end
                viewerScale25 = 1.0
                tickIcon(1)
                repBarEssential.IsShown = savedShown25
                viewerScale25 = 0.65
                tickIcon(1)
                assert(near(xOf(scaleIcon), 9.846154),
                    ("%sprovisional anchor equal to the exact one must still follow the scale (x=%s)"):format(
                        tag, tostring(xOf(scaleIcon))))
                -- R26: offset 6 is 5.6889 at scale 1, and 5 rounds to the same value through the UIParent fallback but
                -- to 4.9778 at scale 1. Nothing is applied while unreadable, yet the anchor must become provisional.
                for _, prot in ipairs({ false, true }) do
                    essentialProtected = prot
                    viewerScale25 = 1.0
                    setOffset(6)
                    ns.CDMBuffLayout.LayoutIcons()
                    -- A protected target is pinned at its center, 200 / 0.5 in UIParent units.
                    local base, unit = prot and 400 or 0, prot and uiScale25 or 1
                    assert(near(xOf(scaleIcon), (base + 5.688889) * unit), tag .. "precondition: exact 5.6889")
                    viewerScale25 = makeSecret("r26EqualScale", "number")
                    if not prot then repBarEssential.IsShown = function() return makeSecret("r26EqualShown") end end
                    setOffset(5)
                    ns.CDMBuffLayout.LayoutIcons()
                    viewerScale25 = 1.0
                    repBarEssential.IsShown = savedShown25
                    tickIcon(1)
                    assert(near(xOf(scaleIcon), (base + 4.977778) * unit),
                        ("%sprotected=%s: changed offset with an equal provisional value must recover (x=%s)"):format(
                            tag, tostring(prot), tostring(xOf(scaleIcon))))
                end
                essentialProtected = false
                uiScale25 = 0.65
            end
            ns.Addon.PixelRound = savedPR25
            env.UIParent.GetEffectiveScale = savedUISc25
            barViewer.GetEffectiveScale = savedBVSc25
            iconViewer = savedIV25
            buffSettings.anchorTo, buffSettings.anchorPlacement = savedBuffTo25, savedBuffPlace25
            buffSettings.anchorOffsetX = savedBuffX25
            essentialProtected = true
            trackedBarSettings.anchorPlacement, trackedBarSettings.anchorOffsetX = "center", 0
            ns.CDMBuffLayout.LayoutBars()
        end
        -- R26 (Astra R25): protected pins against the production PinFrameToTargetAbsolute and PixelRound, for the
        -- tracked bars and the buff icons. Part 1: unreadable viewer points must keep the pin without attempting
        -- another. Part 2: a pin whose offsets were rounded for another viewer scale must not count as exact.
        do
            local savedPin26, savedPR26, savedIV26 = ns.Helpers.PinFrameToTargetAbsolute, ns.Addon.PixelRound, iconViewer
            local savedUISc26, savedBVSc26 = env.UIParent.GetEffectiveScale, barViewer.GetEffectiveScale
            local savedTS26, savedShown26 = repBarEssential.GetEffectiveScale, repBarEssential.IsShown
            local savedBuffTo26, savedBuffPlace26 = buffSettings.anchorTo, buffSettings.anchorPlacement
            local savedBuffX26, savedBuffY26 = buffSettings.anchorOffsetX, buffSettings.anchorOffsetY
            local savedBarY26 = trackedBarSettings.anchorOffsetY

            -- Plain Lua cannot trap `secret == 1`, so the helper's comparisons of viewer points go through a function
            -- that raises on a secret, as the client does. Everything else is the shipped helper.
            local utilsFile = assert(io.open("core/utils.lua", "r"))
            local utilsSrc = utilsFile:read("*a")
            utilsFile:close()
            for _, sub in ipairs({
                { "numPts ~= 1 then", "not SecretEq(numPts, 1) then" },
                { "p ~= point or rel ~= UIParent or relP ~= \"BOTTOMLEFT\"",
                    "not SecretEq(p, point) or not SecretEq(rel, UIParent) or not SecretEq(relP, \"BOTTOMLEFT\")" },
            }) do
                local count
                utilsSrc, count = utilsSrc:gsub(sub[1], sub[2])
                assert(count == 1, "precondition R26: PinFrameToTargetAbsolute no longer contains " .. sub[1])
            end
            local prodNS = {}
            setfenv(assert(loadstring(utilsSrc, "@core/utils.lua")), makeEnv({
                UIParent = env.UIParent,
                issecretvalue = isSecretSentinel,
                LibStub = function() return nil end,
                SecretEq = function(a, b)
                    if isSecretSentinel(a) or isSecretSentinel(b) then error("attempt to compare a secret value", 2) end
                    return a == b
                end,
            }))("QUI", prodNS)
            local pins, failedPins, onPinned = 0, 0, nil
            ns.Helpers.PinFrameToTargetAbsolute = function(...)
                pins = pins + 1
                local okPin, placed, px, py = pcall(prodNS.Helpers.PinFrameToTargetAbsolute, ...)
                if not (okPin and placed) then failedPins = failedPins + 1 end
                if not okPin then error(placed, 0) end
                if onPinned then onPinned() end
                return placed, px, py
            end
            local realCore = { RegisterEvent = noop }
            loadInEnv("core/scaling.lua", makeEnv({
                UIParent = env.UIParent,
                issecretvalue = isSecretSentinel,
                GetPhysicalScreenSize = function() return 1920, 1080 end,
                GetScreenWidth = function() return 1920 end,
                GetScreenHeight = function() return 1080 end,
                InCombatLockdown = function() return false end,
            }), "QUI", { Addon = realCore, Helpers = ns.Helpers })

            -- firstScale is what only the next viewer scale read sees: a value or a function.
            local uiScale, viewerScale, targetScale, firstScale = 1.0, 1.0, 1.0, nil
            local function readViewerScale()
                local first = firstScale
                firstScale = nil
                if type(first) == "function" then return first() end
                return first or viewerScale
            end
            env.UIParent.GetEffectiveScale = function() return uiScale end
            repBarEssential.GetEffectiveScale = function() return targetScale end
            barViewer.GetEffectiveScale = readViewerScale
            local icon26 = makeWidget({ shown = true, width = 42, height = 42 })
            icon26.GetEffectiveScale = readViewerScale
            iconViewer = icon26
            essentialProtected = true
            buffSettings.anchorTo = "essential"
            repBarEssential.width = 200
            local child26 = makeNativeBarChild(98000, 60, true, true, nil)
            nativeChildren[#nativeChildren + 1] = child26

            local kinds = {
                { name = "bar", frame = barViewer, layout = ns.CDMBuffLayout.LayoutBars, update = firePlayerBarAura },
                { name = "icon", frame = icon26, layout = ns.CDMBuffLayout.LayoutIcons, update = function()
                    now = now + 2
                    iconOnUpdate(icon26, 1.0)
                end },
            }
            local function xOf(kind) return kind.frame.points[1] and kind.frame.points[1][4] end
            local function near(actual, expected) return actual ~= nil and math.abs(actual - expected) < 1e-3 end
            local function setAnchor(offsetX, placement)
                trackedBarSettings.anchorPlacement, trackedBarSettings.anchorOffsetX = placement or "center", offsetX
                buffSettings.anchorPlacement, buffSettings.anchorOffsetX = placement or "center", offsetX
            end
            local function provisional(kind)
                for _, states in ipairs(stateTables) do
                    if states[kind.frame] then return states[kind.frame].anchorProvisional end
                end
            end
            -- n updates that must neither refresh, pin nor write. "settled" also rules out re-running the anchor code:
            -- a tracked-bar event rounds its two offsets once for the comparison, an icon tick rounds nothing.
            local rounds = 0
            local function assertIdle(kind, n, label, settled)
                local ref, pin, sp, round = barRefreshCalls, pins, kind.frame.setPointCalls, rounds
                local clears = kind.frame.clearPointCalls
                for _ = 1, n do kind.update() end
                assert(barRefreshCalls == ref and pins == pin and kind.frame.setPointCalls == sp
                    and kind.frame.clearPointCalls == clears,
                    ("%s: %d updates must stay idle (refresh=%d pin=%d write=%d clear=%d)"):format(
                        label, n, barRefreshCalls - ref, pins - pin, kind.frame.setPointCalls - sp,
                        kind.frame.clearPointCalls - clears))
                assert(not settled or rounds - round == (kind.name == "bar" and 2 * n or 0),
                    ("%s: %d updates must not re-run the anchor code (rounds=%d)"):format(label, n, rounds - round))
            end

            -- Part 1. Every value the pin helper reads from the viewer, secret or throwing. Offsets stay whole here.
            ns.Addon.PixelRound = function(_, val)
                rounds = rounds + 1
                return val
            end
            local pointProbes = {
                { "throwing GetNumPoints", "GetNumPoints", function() error(1, 0) end },
                { "secret GetNumPoints", "GetNumPoints", function() return makeSecret("r26NumPoints", "number") end },
                { "throwing GetPoint", "GetPoint", function() error("r26 GetPoint") end },
            }
            for i, field in ipairs({ "point", "relativeTo", "relativePoint", "x", "y" }) do
                local fieldType = ({ "string", "table", "string", "number", "number" })[i]
                pointProbes[#pointProbes + 1] = { "secret GetPoint " .. field, "GetPoint", function(self)
                    local p = self.points[1]
                    local values = { p[1], p[2], p[3], p[4], p[5] }
                    values[i] = makeSecret("r26" .. field, fieldType)
                    return values[1], values[2], values[3], values[4], values[5]
                end }
            end
            -- Partial results (Astra R26): a missing name, and offsets that are missing or not a number.
            for _, partial in ipairs({
                { "missing GetPoint point", 1 }, { "missing GetPoint x", 4 }, { "missing GetPoint y", 5 },
                { "non-numeric GetPoint x", 4, "0" }, { "non-numeric GetPoint y", 5, "0" },
            }) do
                pointProbes[#pointProbes + 1] = { partial[1], "GetPoint", function(self)
                    local p = self.points[1]
                    local values = { p[1], p[2], p[3], p[4], p[5] }
                    values[partial[2]] = partial[3]
                    return values[1], values[2], values[3], values[4], values[5]
                end }
            end
            for _, kind in ipairs(kinds) do
                for probeIdx, probe in ipairs(pointProbes) do
                    local label = "R26-1 " .. kind.name .. " (" .. probe[1] .. ")"
                    local method, readable = probe[2], kind.frame[probe[2]]
                    failedPins = 0
                    repBarEssential.left = 100
                    setAnchor(10)
                    kind.layout()
                    assert(near(xOf(kind), 210), label .. ": precondition, pinned at 210")
                    assertIdle(kind, 5, label .. " precondition", true)

                    -- Unchanged pin. A changed cooldown ID still reaches the renderer, once.
                    kind.frame[method] = probe[3]
                    assertIdle(kind, 20, label .. " unchanged pin", true)
                    local pinsBefore = pins
                    if kind.name == "bar" then
                        local freshID, sawFresh = 98000 + probeIdx, false
                        child26.cooldownID, child26.cooldownInfo = freshID, { spellID = freshID }
                        local refBefore = barRefreshCalls
                        kind.update()
                        for _, ent in ipairs(lastBarRefreshEntries) do
                            if ent.cooldownID == freshID then sawFresh = true end
                        end
                        assert(barRefreshCalls == refBefore + 1 and sawFresh and pins == pinsBefore,
                            label .. ": changed cooldown ID must reach the renderer without a pin attempt")
                    else
                        kind.layout()
                        assert(pins == pinsBefore, label .. ": LayoutIcons must not attempt a pin")
                    end
                    assertIdle(kind, 20, label .. " after the change", true)

                    -- Cached drift: target moved, then a new offset on top.
                    repBarEssential.left = 150
                    assertIdle(kind, 20, label .. " moved target")
                    kind.frame[method] = readable
                    kind.update()
                    assert(near(xOf(kind), 260) and pins == pinsBefore + 1,
                        ("%s: first readable update must pin at 260 (x=%s)"):format(label, tostring(xOf(kind))))
                    kind.frame[method] = probe[3]
                    setAnchor(40)
                    assertIdle(kind, 20, label .. " changed offset")
                    kind.frame[method] = readable
                    kind.update()
                    assert(near(xOf(kind), 290) and pins == pinsBefore + 2,
                        ("%s: first readable update must pin at 290 (x=%s)"):format(label, tostring(xOf(kind))))

                    -- No cached pin for the new placement.
                    kind.frame[method] = probe[3]
                    setAnchor(40, "right")
                    kind.layout()
                    assertIdle(kind, 20, label .. " changed placement", true)
                    assert(near(xOf(kind), 290), label .. ": changed placement must leave the pin in place")
                    kind.frame[method] = readable
                    kind.update()
                    assert(near(xOf(kind), 390) and pins == pinsBefore + 3 and failedPins == 0,
                        ("%s: first readable update must pin at 390 (x=%s failed=%d)"):format(
                            label, tostring(xOf(kind)), failedPins))
                    assertIdle(kind, 20, label .. " pinned", true)
                end

                -- An exact pin behind an unreadable IsShown() stays exact, so nothing is retried.
                repBarEssential.IsShown = function() return makeSecret("r26Shown", "boolean") end
                kind.layout()
                assertIdle(kind, 20, "R26-1 " .. kind.name .. " (secret IsShown)", true)
                repBarEssential.IsShown = savedShown26
                assertIdle(kind, 20, "R26-1 " .. kind.name .. " (IsShown readable again)", true)
            end

            -- Part 2. 1080p, UIParent scale 0.65, target center at 461.5385 / 384.6154. Offset 40 rounds to 39.8222 at
            -- viewer scale 1 and to 40.4786 at 0.65; 30 rounds to 29.8667 and 29.5385, which is closer than the 0.5
            -- the pin helper tolerates.
            ns.Addon.PixelRound = function(_, val, frame)
                rounds = rounds + 1
                return realCore:PixelRound(val, frame)
            end
            repBarEssential.left, repTopY, repBotY = 200, 300, 200
            uiScale = 0.65
            local secretScale = function() return makeSecret("r26Scale") end
            local throwScale = function() error("r26 scale") end
            local function runStaleScale(kind, axis, offset, staleOffset, exactOffset)
                local targetCenter = axis == "X" and 300 or 250 -- in target units
                local stale, exact = targetCenter / 0.65 + staleOffset, targetCenter / 0.65 + exactOffset
                local tag = ("R26-2 %s offset%s %d"):format(kind.name, axis, offset)
                local function posOf()
                    return kind.frame.points[1] and kind.frame.points[1][axis == "X" and 4 or 5]
                end
                local function setAxis(value)
                    setAnchor(axis == "X" and value or 0)
                    trackedBarSettings.anchorOffsetY = axis == "Y" and value or 0
                    buffSettings.anchorOffsetY = trackedBarSettings.anchorOffsetY
                end
                -- Pins with offsets rounded for scale 1 while the viewer sits at 0.65. The rounding scale is the
                -- first read; when that one is unreadable the offsets rounded at 1 are reused.
                local function pinStale(mode)
                    local label = tag .. " (" .. mode .. ")"
                    viewerScale = 1.0
                    setAxis(mode == "changed" and 10 or offset)
                    kind.layout()
                    kind.update()
                    assert(provisional(kind) == false, label .. ": precondition, exact at scale 1")
                    setAxis(offset)
                    viewerScale = 0.65
                    firstScale = (mode == "changed" and 1.0) or (mode == "secret" and secretScale) or throwScale
                    kind.layout()
                    assert(near(posOf(), stale) and provisional(kind) == true,
                        ("%s: offsets rounded for another scale must leave the pin provisional (pos=%s prov=%s)"):format(
                            label, tostring(posOf()), tostring(provisional(kind))))
                    return label
                end
                local function assertRecovers(label)
                    local pinsBefore, writesBefore = pins, kind.frame.setPointCalls
                    kind.update()
                    assert(near(posOf(), exact) and provisional(kind) == false and pins == pinsBefore + 1
                        and kind.frame.setPointCalls == writesBefore + 1,
                        ("%s: next readable update must re-round to %s once (pos=%s prov=%s pins=%d writes=%d)"):format(
                            label, exact, tostring(posOf()), tostring(provisional(kind)), pins - pinsBefore,
                            kind.frame.setPointCalls - writesBefore))
                    assertIdle(kind, 20, label .. " recovered", true)
                    assert(near(posOf(), exact), label .. ": must stay exact")
                end

                failedPins = 0
                for _, mode in ipairs({ "changed", "secret", "throw" }) do
                    assertRecovers(pinStale(mode))
                    -- The 0.5 tolerance counts from the corrected position: 0.3 away from it is still ignored, for the
                    -- target as well as for the viewer. The old position would be more than 0.5 away.
                    if offset == 30 then
                        local savedLeft, savedTopY, savedBotY = repBarEssential.left, repTopY, repBotY
                        local nudge = 0.3 * 0.65
                        repBarEssential.left, repTopY, repBotY = savedLeft - nudge, savedTopY - nudge, savedBotY - nudge
                        assertIdle(kind, 5, tag .. " target 0.3 away", true)
                        repBarEssential.left, repTopY, repBotY = savedLeft, savedTopY, savedBotY
                        local point, slot = kind.frame.points[1], axis == "X" and 4 or 5
                        local pinned = point[slot]
                        point[slot] = pinned - 0.3
                        assertIdle(kind, 5, tag .. " viewer 0.3 away", true)
                        point[slot] = pinned
                    end

                    -- Scale unreadable again: the same stale offsets are reused and must not become exact,
                    -- neither through the unreadable geometry nor through an unreadable target visibility.
                    for _, hidden in ipairs({ false, true }) do
                        local label = pinStale(mode) .. (hidden and " + secret scale and IsShown" or " + secret scale")
                        viewerScale = makeSecret("r26ScaleGone")
                        if hidden then repBarEssential.IsShown = secretScale end
                        kind.layout()
                        assertIdle(kind, 20, label)
                        viewerScale = 0.65
                        repBarEssential.IsShown = savedShown26
                        assertRecovers(label)
                    end

                    -- Provisional, scales readable, but the pin itself cannot be redone yet. Waiting for that must not
                    -- re-run the anchor code (Opus R26), neither at once nor after a layout noticed the new offsets.
                    for _, blocked in ipairs({
                        { kind.frame, "GetPoint" }, { kind.frame, "GetNumPoints" },
                        { repBarEssential, "GetLeft" }, { repBarEssential, "GetBottom" },
                    }) do
                        for i, unreadable in ipairs({ secretScale, throwScale }) do
                            local unreadName = i == 1 and "secret" or "throwing"
                            local owner, method = blocked[1], blocked[2]
                            local readable = owner[method]
                            local label = ("%s + %s %s"):format(pinStale(mode), unreadName, method)
                            owner[method] = unreadable
                            assertIdle(kind, 20, label, true)
                            owner[method] = readable
                            assertRecovers(label)

                            label = ("%s + %s %s after a layout"):format(pinStale(mode), unreadName, method)
                            owner[method] = unreadable
                            kind.layout()
                            assertIdle(kind, 20, label, true)
                            owner[method] = readable
                            assertRecovers(label)
                        end
                    end
                end

                -- The scale cannot be read back after pinning, so the pin cannot be confirmed.
                local label = tag .. " (secret scale after pinning)"
                viewerScale = 1.0
                setAxis(offset)
                kind.layout()
                onPinned = function() viewerScale = makeSecret("r26PostPin") end
                kind.layout()
                onPinned = nil
                assert(provisional(kind) == true, label .. ": must be provisional")
                assertIdle(kind, 20, label)
                viewerScale = 0.65
                assertRecovers(label)

                -- Points cannot be read back after the re-round: the next readable update finishes it.
                label = pinStale("changed") .. " + secret points after pinning"
                local readableGP = kind.frame.GetPoint
                onPinned = function() kind.frame.GetPoint = secretScale end
                kind.update()
                onPinned = nil
                kind.frame.GetPoint = readableGP
                kind.update()
                assert(near(posOf(), exact), ("%s: must end exact (pos=%s)"):format(label, tostring(posOf())))
                assertIdle(kind, 20, label)
                assert(failedPins == 0, tag .. ": no pin attempt may fail")

                -- A write that throws leaves the anchor to be retried, never exact.
                label = pinStale("changed") .. " + throwing SetPoint"
                local readableSP = kind.frame.SetPoint
                kind.frame.SetPoint = function() error("r26 SetPoint") end
                kind.update()
                kind.frame.SetPoint = readableSP
                kind.update()
                assert(near(posOf(), exact) and provisional(kind) == false,
                    ("%s: must recover (pos=%s)"):format(label, tostring(posOf())))
                assertIdle(kind, 20, label)

                -- UI scale changes 1 -> 0.65 for everything: the target keeps its place in UIParent units and only
                -- the rounding differs.
                uiScale, viewerScale, targetScale = 1.0, 1.0, 1.0
                setAxis(offset)
                kind.layout()
                assert(near(posOf(), targetCenter + staleOffset), tag .. ": precondition, UI scale 1")
                uiScale, viewerScale, targetScale = 0.65, 0.65, 0.65
                kind.update()
                assert(near(posOf(), targetCenter + exactOffset),
                    ("%s: UI scale change must re-round (pos=%s)"):format(tag, tostring(posOf())))
                assertIdle(kind, 20, tag .. " after the UI scale change")

                -- Astra R26: exact at UI scale 0.65, then the target moves while the UI scale is 1 and that pin cannot
                -- be read back. Back at 0.65 the viewer must not pass for exact because of the offsets confirmed there
                -- before: 29.8667 is within the 0.5 the pin helper tolerates of 29.5385.
                local function setUIScale(value)
                    uiScale, viewerScale, targetScale = value, value, value
                end
                local function moveTarget(delta)
                    repBarEssential.left = repBarEssential.left + delta
                    repTopY, repBotY = repTopY + delta, repBotY + delta
                end
                local function assertNoWrites(what)
                    local writesBefore = kind.frame.setPointCalls
                    assertIdle(kind, 5, what, true)
                    kind.layout()
                    assertIdle(kind, 5, what .. " after a layout", true)
                    assert(kind.frame.setPointCalls == writesBefore, what .. ": a layout must not write the point")
                end
                for _, lost in ipairs({
                    { kind.frame, "GetPoint" }, { kind.frame, "GetEffectiveScale" },
                    { env.UIParent, "GetEffectiveScale", "UIParent " },
                }) do
                    for i, unreadable in ipairs({ secretScale, throwScale }) do
                        local unreadName = i == 1 and "secret" or "throwing"
                        local owner, method = lost[1], lost[2]
                        local readable = owner[method]
                        local function loseAfterPin() owner[method] = unreadable end
                        label = ("R26-3 %s offset%s %d (%s %s%s after pinning)"):format(
                            kind.name, axis, offset, unreadName, lost[3] or "", method)
                        setUIScale(0.65)
                        moveTarget(-50)
                        kind.layout()
                        assert(near(posOf(), targetCenter - 50 + exactOffset) and provisional(kind) == false,
                            label .. ": precondition, exact at 0.65")
                        assertIdle(kind, 5, label .. " precondition", true)

                        moveTarget(50)
                        setUIScale(1.0)
                        onPinned = loseAfterPin
                        kind.update()
                        onPinned = nil
                        assert(near(posOf(), targetCenter + staleOffset) and owner[method] == unreadable,
                            ("%s: precondition, pinned for scale 1 (pos=%s)"):format(label, tostring(posOf())))
                        assertIdle(kind, 20, label .. " unreadable")

                        owner[method] = readable
                        setUIScale(0.65)
                        local pinsBefore, writesBefore = pins, kind.frame.setPointCalls
                        kind.update()
                        assert(near(posOf(), targetCenter + exactOffset) and provisional(kind) == false
                            and pins == pinsBefore + 1 and kind.frame.setPointCalls == writesBefore + 1,
                            ("%s: must correct the offset once (pos=%s pins=%d writes=%d)"):format(label,
                                tostring(posOf()), pins - pinsBefore, kind.frame.setPointCalls - writesBefore))
                        assertIdle(kind, 100, label .. " corrected", true)

                        -- 0.3 away is jitter: neither an update nor a layout writes, not even when the pin cannot be
                        -- read back in between, as its offsets are the confirmed ones.
                        moveTarget(0.3)
                        assertNoWrites(label .. " target 0.3 away")
                        onPinned = loseAfterPin
                        kind.layout()
                        onPinned = nil
                        owner[method] = readable
                        writesBefore = kind.frame.setPointCalls
                        for _ = 1, 5 do kind.update() end
                        assert(kind.frame.setPointCalls == writesBefore,
                            label .. ": unchanged offsets must keep the 0.5 tolerance")
                        assertNoWrites(label .. " target 0.3 away, read back")
                        moveTarget(-0.3)
                        local point, slot = kind.frame.points[1], axis == "X" and 4 or 5
                        local pinned = point[slot]
                        point[slot] = pinned + 0.3
                        assertNoWrites(label .. " viewer 0.3 away")
                        point[slot] = pinned
                        assertNoWrites(label .. " settled")
                    end
                end
                uiScale, viewerScale, targetScale = 0.65, 0.65, 1.0
            end
            for _, kind in ipairs(kinds) do
                for _, axis in ipairs({ "X", "Y" }) do
                    runStaleScale(kind, axis, 40, 39.822222, 40.478632)
                    runStaleScale(kind, axis, 30, 29.866667, 29.538462)
                end
            end

            -- A relative anchor needs no viewer point or target rect, so unreadable ones must not hold back the retry
            -- of its provisional offsets. The fallback rounds 30 at the UI scale 0.65 while the viewer sits at 1.
            essentialProtected = false
            trackedBarSettings.anchorOffsetY, buffSettings.anchorOffsetY = 0, 0
            for _, kind in ipairs(kinds) do
                for _, blocked in ipairs({ { kind.frame, "GetPoint" }, { repBarEssential, "GetLeft" } }) do
                    local owner, method = blocked[1], blocked[2]
                    local label = "R26-4 relative " .. kind.name .. " (throwing " .. method .. ")"
                    viewerScale = 0.65
                    setAnchor(10)
                    kind.layout()
                    kind.update()
                    viewerScale = makeSecret("r26Relative")
                    setAnchor(30)
                    kind.layout()
                    assert(near(xOf(kind), 29.538462) and provisional(kind) == true, label .. ": precondition, provisional")
                    local readable = owner[method]
                    owner[method] = throwScale
                    viewerScale = 1.0
                    local writesBefore = kind.frame.setPointCalls
                    kind.update()
                    assert(near(xOf(kind), 29.866667) and kind.frame.setPointCalls == writesBefore + 1,
                        ("%s: must re-round once (x=%s writes=%d)"):format(
                            label, tostring(xOf(kind)), kind.frame.setPointCalls - writesBefore))
                    assertIdle(kind, 20, label, true)
                    owner[method] = readable
                    assertIdle(kind, 5, label .. " readable again", true)
                end
            end

            -- R28 (Astra R27, Opus R27 M10): the buff icon's own retry gate, with the target center at 200 and every
            -- offset whole. An absolute pin is wanted for a protected and for an anchoring-restricted target.
            do
                local icon, frame = kinds[2], icon26
                uiScale, viewerScale, targetScale = 1.0, 1.0, 1.0
                repBarEssential.left, repTopY, repBotY = 100, 300, 200
                ns.Addon.PixelRound = function(_, val)
                    rounds = rounds + 1
                    return val
                end
                local function setAbsolute(mode, on)
                    essentialProtected = on and mode == "protected"
                    repBarEssential.IsAnchoringRestricted = function() return on and mode == "restricted" end
                end
                local function assertAt(label, relativeTo, x, writes)
                    local p = frame.points[1]
                    assert(p and p[2] == relativeTo and near(p[4], x) and frame.setPointCalls == writes
                        and #frame.points == 1,
                        ("%s: expected x=%s relative to the %s after %d writes (x=%s relative=%s writes=%d points=%d)")
                            :format(label, x, relativeTo == repBarEssential and "target" or "UIParent", writes,
                                tostring(p and p[4]), tostring(p and p[2] == repBarEssential), frame.setPointCalls,
                                #frame.points))
                end
                local function pinAt210(mode, label)
                    setAbsolute(mode, true)
                    setAnchor(10)
                    icon.layout()
                    assertAt(label .. " precondition", env.UIParent, 210, frame.setPointCalls)
                    assertIdle(icon, 5, label .. " precondition", true)
                    return frame.setPointCalls
                end

                -- Part 1. Once the anchor is relative, a partial point is unknown, not drifted. No points at all is a
                -- lost anchor.
                for _, partial in ipairs({
                    { "missing point", 1 }, { "missing x", 4 }, { "missing y", 5 },
                    { "missing relativeTo", 2 }, { "missing relativePoint", 3 }, -- R29 (Astra R28 P2)
                    { "non-numeric x", 4, "n/a" }, { "non-numeric y", 5, "n/a" }, { "table x", 4, {} },
                }) do
                    local label = "R28-1 icon (" .. partial[1] .. ")"
                    local writes = pinAt210("protected", label)
                    local readable = frame.GetPoint
                    frame.GetPoint = function(self)
                        local p = self.points[1]
                        if not p then return nil end
                        local values = { p[1], p[2], p[3], p[4], p[5] }
                        values[partial[2]] = partial[3]
                        return values[1], values[2], values[3], values[4], values[5]
                    end
                    setAbsolute("protected", false)
                    icon.update()
                    assertAt(label .. " target no longer protected", repBarEssential, 10, writes + 1)
                    assertIdle(icon, 100, label, true)
                    icon.layout()
                    assertAt(label .. " after a layout", repBarEssential, 10, writes + 1)

                    frame.points = {}
                    icon.update()
                    assertAt(label .. " no points", repBarEssential, 10, writes + 2)
                    frame.points = {}
                    icon.layout()
                    assertAt(label .. " no points at a layout", repBarEssential, 10, writes + 3)
                    assertIdle(icon, 100, label .. " anchored again", true)

                    frame.GetPoint = readable
                    assertIdle(icon, 5, label .. " readable again", true)
                    frame.points[1][4] = 99
                    icon.update()
                    assertAt(label .. " readable drift", repBarEssential, 10, writes + 4)
                    assertIdle(icon, 5, label .. " repaired", true)
                end

                -- R29 (Astra R28 P3): the anchor is one point. A second one is drift even while point 1 still matches,
                -- or is missing its relative frame or relative point. Noticed by a tick and by a layout.
                for _, missing in ipairs({ { "matching point 1" }, { "missing relativeTo", 2 },
                    { "missing relativePoint", 3 } }) do
                    local label = "R29-1 icon second anchor (" .. missing[1] .. ")"
                    setAbsolute("protected", false)
                    setAnchor(10)
                    icon.layout()
                    assertIdle(icon, 5, label .. " precondition", true)
                    local writes, clears, readable = frame.setPointCalls, frame.clearPointCalls, frame.GetPoint
                    assertAt(label .. " precondition", repBarEssential, 10, writes)
                    frame.GetPoint = function(self, idx)
                        local p = self.points[idx or 1]
                        if not p then return nil end
                        return p[1], missing[2] ~= 2 and p[2] or nil, missing[2] ~= 3 and p[3] or nil, p[4], p[5]
                    end
                    for i, notice in ipairs({ "update", "layout" }) do
                        frame.points[2] = { "TOPLEFT", env.UIParent, "TOPLEFT", 5, -5 }
                        assert(frame:GetNumPoints() == 2, label .. ": precondition, two points")
                        icon[notice]()
                        assertAt(label .. " after one " .. notice, repBarEssential, 10, writes + i)
                        assert(frame.clearPointCalls == clears + i, label .. ": one repair must clear once")
                        assertIdle(icon, 100, label .. " repaired by one " .. notice, true)
                    end
                    frame.GetPoint = readable
                    assertIdle(icon, 5, label .. " readable again", true)
                end

                -- An absolute pin differs: a viewer anchored to the screen has no relative frame and still has to be
                -- pinned. So a pin missing one of the two is written once more and keeps following its target.
                for _, kind in ipairs(kinds) do
                    for _, missing in ipairs({ { "relativeTo", 2 }, { "relativePoint", 3 } }) do
                        local label = "R29-2 " .. kind.name .. " (missing " .. missing[1] .. ")"
                        setAbsolute("protected", true)
                        setAnchor(10)
                        kind.layout()
                        assertIdle(kind, 5, label .. " precondition", true)
                        local viewer = kind.frame
                        local writes, readable = viewer.setPointCalls, viewer.GetPoint
                        viewer.GetPoint = function(self)
                            local p = self.points[1]
                            return p[1], missing[2] ~= 2 and p[2] or nil, missing[2] ~= 3 and p[3] or nil, p[4], p[5]
                        end
                        kind.update()
                        assertIdle(kind, 100, label, true)
                        assert(near(xOf(kind), 210) and viewer.setPointCalls <= writes + 1,
                            ("%s: at most one more write (x=%s writes=%d)"):format(
                                label, tostring(xOf(kind)), viewer.setPointCalls - writes))
                        writes, repBarEssential.left = viewer.setPointCalls, 150
                        kind.update()
                        assert(near(xOf(kind), 260) and viewer.setPointCalls == writes + 1,
                            ("%s: must follow the moved target (x=%s writes=%d)"):format(
                                label, tostring(xOf(kind)), viewer.setPointCalls - writes))
                        assertIdle(kind, 100, label .. " moved target", true)

                        viewer.points[2] = { "TOPLEFT", env.UIParent, "TOPLEFT", 5, -5 }
                        kind.update()
                        assert(#viewer.points == 1 and viewer.setPointCalls == writes + 2,
                            ("%s: a second anchor must go with one write (points=%d writes=%d)"):format(
                                label, #viewer.points, viewer.setPointCalls - writes))
                        assertIdle(kind, 100, label .. " second anchor removed", true)
                        viewer.GetPoint = readable
                        repBarEssential.left = 100
                        kind.update()
                        kind.update()
                        assertIdle(kind, 5, label .. " readable again", true)
                    end
                end

                local blockers = {
                    { frame, "GetPoint", "viewer " }, { frame, "GetNumPoints", "viewer " },
                    { repBarEssential, "GetLeft", "target " }, { repBarEssential, "GetEffectiveScale", "target " },
                    { env.UIParent, "GetEffectiveScale", "UIParent " },
                    -- Last: without a viewer scale a relative anchor cannot be exact, so part 3 leaves it out.
                    { frame, "GetEffectiveScale", "viewer " },
                }
                local function eachBlocked(count, run)
                    for _, mode in ipairs({ "protected", "restricted" }) do
                        for b = 1, count do
                            for i, unreadable in ipairs({ secretScale, throwScale }) do
                                local owner, method = blockers[b][1], blockers[b][2]
                                local readable = owner[method]
                                run(mode, ("%s target, %s %s%s"):format(
                                    mode, i == 1 and "secret" or "throwing", blockers[b][3], method),
                                    function() owner[method] = unreadable end,
                                    function() owner[method] = readable end)
                            end
                        end
                    end
                end

                -- Part 2. A pin that was deferred with nothing cached: after a placement change, and after the target
                -- became protected. Waiting must not re-run the anchor code; the first readable tick pins once.
                eachBlocked(#blockers, function(mode, case, block, unblock)
                    for _, start in ipairs({ "changed placement", "relative before" }) do
                        local label = ("R28-2 icon %s (%s)"):format(start, case)
                        local writes, held, heldX, wantX = pinAt210(mode, label), env.UIParent, 210, 340
                        if start == "changed placement" then
                            block()
                            setAnchor(40, "right")
                            icon.layout()
                        else
                            setAbsolute(mode, false)
                            icon.update()
                            held, heldX, wantX, writes = repBarEssential, 10, 210, writes + 1
                            assertAt(label .. " precondition, relative", held, heldX, writes)
                            block()
                            setAbsolute(mode, true)
                            icon.update()
                        end
                        assertIdle(icon, 25, label, true)
                        assertAt(label, held, heldX, writes)
                        unblock()
                        local pinsBefore, roundsBefore = pins, rounds
                        icon.update()
                        assertAt(label .. " first readable tick", env.UIParent, wantX, writes + 1)
                        assert(pins == pinsBefore + 1 and rounds == roundsBefore + 2,
                            ("%s: first readable tick must pin once (pins=%d rounds=%d)"):format(
                                label, pins - pinsBefore, rounds - roundsBefore))
                        assertIdle(icon, 25, label .. " pinned", true)
                    end
                end)

                -- The gate asks the live target: gone means nothing to wait for, a readable replacement gets the pin.
                do
                    local label = "R28-2 icon replaced target"
                    local writes = pinAt210("protected", label)
                    local readable = repBarEssential.GetLeft
                    repBarEssential.GetLeft = secretScale
                    setAnchor(40, "right")
                    icon.layout()
                    assertIdle(icon, 5, label, true)
                    currentEssentialViewer = nil
                    icon.update()
                    assertAt(label .. " missing target", env.UIParent, 210, writes)
                    currentEssentialViewer = makeWidget({ shown = true, width = 200, height = 100 })
                    currentEssentialViewer.left = 500
                    icon.update()
                    assertAt(label .. " replacement", env.UIParent, 740, writes + 1)
                    currentEssentialViewer = repBarEssential
                    repBarEssential.GetLeft = readable
                    icon.update()
                    assertAt(label .. " original target", env.UIParent, 340, writes + 2)
                    assertIdle(icon, 5, label .. " settled", true)
                end

                -- Nothing is deferred while another module owns the anchor, so no tick may probe the target.
                do
                    local label = "R28-2 icon anchored elsewhere"
                    local writes, reads, readable = pinAt210("protected", label), 0, repBarEssential.GetLeft
                    repBarEssential.GetLeft = function(self)
                        reads = reads + 1
                        return readable(self)
                    end
                    buffIconExternallyAnchored = true
                    icon.layout()
                    assertIdle(icon, 20, label, true)
                    assert(reads == 0, ("%s: target geometry was read %d times"):format(label, reads))
                    buffIconExternallyAnchored = false
                    repBarEssential.GetLeft = readable
                    icon.update()
                    assertAt(label .. " released", env.UIParent, 210, writes)
                    assertIdle(icon, 5, label .. " released", true)
                end

                -- Part 3 (Opus R27 M10). While a pin is held back, the target losing its protection must be noticed at
                -- once: a relative anchor needs none of the unreadable geometry.
                eachBlocked(#blockers - 1, function(mode, case, block, unblock)
                    for _, state in ipairs({ "cached pending", "cached provisional", "uncached pending" }) do
                        local label = ("R28-3 icon %s (%s)"):format(state, case)
                        local wantX = 40
                        pinAt210(mode, label)
                        if state == "cached provisional" then
                            -- The offsets are rounded at scale 1 and pinned at 0.65.
                            wantX, viewerScale, firstScale = 12, 0.65, 1.0
                            setAnchor(wantX)
                            icon.layout()
                            assert(provisional(icon) == true, label .. ": precondition, provisional")
                            block()
                        else
                            block()
                            setAnchor(wantX, state == "uncached pending" and "right" or "center")
                            icon.layout()
                        end
                        assertIdle(icon, 25, label, true)
                        local writes, pinsBefore = frame.setPointCalls, pins
                        setAbsolute(mode, false)
                        icon.update()
                        assertAt(label .. " target no longer " .. mode, repBarEssential, wantX, writes + 1)
                        assert(pins == pinsBefore, label .. ": a relative anchor must not pin")
                        assertIdle(icon, 25, label .. " relative", true)
                        unblock()
                        assertIdle(icon, 5, label .. " readable again", true)
                        viewerScale = 1.0
                    end
                end)

                repBarEssential.IsAnchoringRestricted = nil
            end
            essentialProtected = true

            nativeChildren[#nativeChildren] = nil
            ns.Helpers.PinFrameToTargetAbsolute, ns.Addon.PixelRound, iconViewer = savedPin26, savedPR26, savedIV26
            env.UIParent.GetEffectiveScale, barViewer.GetEffectiveScale = savedUISc26, savedBVSc26
            repBarEssential.GetEffectiveScale = savedTS26
            repBarEssential.left = 100
            buffSettings.anchorTo, buffSettings.anchorPlacement = savedBuffTo26, savedBuffPlace26
            buffSettings.anchorOffsetX, buffSettings.anchorOffsetY = savedBuffX26, savedBuffY26
            trackedBarSettings.anchorOffsetY = savedBarY26
            trackedBarSettings.anchorPlacement, trackedBarSettings.anchorOffsetX = "center", 0
            ns.CDMBuffLayout.LayoutBars()
        end
        -- Astra R20/R21 Standards + Opus R21 P3 #1 (GetFrameTopEdge actually exercised: GetTop, GetCenter, AND GetHeight
        -- after IsFrameVisiblyShown passes! Plus throwing BuffBarCooldownViewer:IsShown):
        do
            local savedPlacementTop = trackedBarSettings.anchorPlacement
            local savedPowerBar = ns.Addon.powerBar
            local topCalls, centerCalls, edgeHeightCalls = 0, 0, 0
            local throwingBar = makeWidget({ shown = true, width = 200, height = 20 })
            ns.Addon.powerBar = throwingBar
            trackedBarSettings.anchorPlacement = "onTopResourceBars"
            -- Pass 1: GetTop throws, GetCenter & GetHeight succeed -> verifies GetTop is actually reached & guarded!
            throwingBar.GetTop = function() topCalls = topCalls + 1; error("throwing GetTop") end
            throwingBar.GetCenter = function() centerCalls = centerCalls + 1; return 100, 150 end
            throwingBar.GetHeight = function() return 20 end
            local okTop1, errTop1 = pcall(firePlayerBarAura)
            assert(okTop1 and topCalls > 0 and centerCalls > 0,
                "Opus R21 P3 #1 / Astra R21 #6: GetFrameTopEdge GetTop throw must be reached & guarded: " .. tostring(errTop1))
            -- Pass 2: GetTop returns nil, GetCenter throws -> verifies GetCenter guard!
            local prevCenter = centerCalls
            throwingBar.GetTop = function() return nil end
            throwingBar.GetCenter = function() centerCalls = centerCalls + 1; error("throwing GetCenter") end
            local okTop2, errTop2 = pcall(firePlayerBarAura)
            assert(okTop2 and centerCalls > prevCenter,
                "Opus R21 P3 #1 / Astra R21 #6: GetFrameTopEdge GetCenter throw must be reached & guarded: " .. tostring(errTop2))
            -- Pass 3: GetHeight succeeds on IsFrameVisiblyShown call (1st), throws on GetFrameTopEdge call (2nd)!
            local hToggle = 0
            throwingBar.GetCenter = function() return 100, 150 end
            throwingBar.GetHeight = function()
                hToggle = hToggle + 1
                if hToggle % 2 == 0 then
                    edgeHeightCalls = edgeHeightCalls + 1
                    error("throwing GetHeight inside GetFrameTopEdge")
                end
                return 20
            end
            local okTop3, errTop3 = pcall(firePlayerBarAura)
            assert(okTop3 and edgeHeightCalls > 0,
                "Opus R21 P3 #1 / Astra R21 #6: GetFrameTopEdge GetHeight throw must be reached & guarded: " .. tostring(errTop3))
            ns.Addon.powerBar = savedPowerBar
            trackedBarSettings.anchorPlacement = savedPlacementTop
            ns.CDMBuffLayout.LayoutBars()
            local savedBVShow = env.BuffBarCooldownViewer.IsShown
            env.BuffBarCooldownViewer.IsShown = function() error("throwing BuffBarCooldownViewer IsShown") end
            local okBVShow, errBVShow = pcall(firePlayerBarAura)
            env.BuffBarCooldownViewer.IsShown = savedBVShow
            assert(okBVShow, "Astra R20 P2 Standards: throwing BuffBarCooldownViewer:IsShown must not escape: " .. tostring(errBVShow))
        end
        -- Astra R19/R20/R21 Standards + Opus R20 #2 + Opus R21 P3 #2 + Astra R20/R21 Spec (stale catalog cache incl. nested!):
        -- Note: Lua 5.1/LuaJIT ignores __len metamethod on tables, so restrictedList #len cannot trap directly offline.
        do
            local savedCanAccess = env.canaccesstable
            local blockedTbls = {}
            local canAccessHits = {}
            local restrictedInfo = setmetatable({}, {
                __index = function() error("forbidden table read") end,
                __len = function() error("forbidden table len") end,
            })
            local restrictedList = setmetatable({}, {
                __index = function() error("forbidden list read") end,
                __len = function() error("forbidden list len") end,
            })
            local restrictedSpellInfo = setmetatable({}, {
                __index = function() error("forbidden QuerySpellInfo read") end,
            })
            blockedTbls[restrictedInfo] = true
            blockedTbls[restrictedList] = true
            blockedTbls[restrictedSpellInfo] = true
            env.canaccesstable = function(t)
                if blockedTbls[t] then
                    canAccessHits[t] = (canAccessHits[t] or 0) + 1
                    return false
                end
                return true
            end
            local resChild = makeNativeBarChild(99123, 77, true, true, nil)
            resChild.cooldownInfo = restrictedInfo
            local savedCountNC = #nativeChildren
            nativeChildren[savedCountNC + 1] = resChild
            local okResInfo, errResInfo = pcall(firePlayerBarAura)
            assert(okResInfo and (canAccessHits[restrictedInfo] or 0) > 0,
                "Opus R20 #2 / Astra R20 P3: inaccessible cooldownInfo must be exercised and not throw: " .. tostring(errResInfo))
            resChild.cooldownInfo = { spellID = 99123, linkedSpellIDs = restrictedList }
            local okResList, errResList = pcall(firePlayerBarAura)
            assert(okResList and (canAccessHits[restrictedList] or 0) > 0,
                "Astra R19 Standards #2: inaccessible linkedSpellIDs must be exercised and not throw: " .. tostring(errResList))
            local savedCatGet = ns.CDMCatalog and ns.CDMCatalog.GetCooldownInfo
            if ns.CDMCatalog then
                canAccessHits[restrictedInfo] = 0
                ns.CDMCatalog.GetCooldownInfo = function(cid)
                    if cid == 99123 then return restrictedInfo end
                    return savedCatGet and savedCatGet(cid) or nil
                end
            end
            resChild.cooldownInfo = nil
            local okResApi, errResApi = pcall(firePlayerBarAura)
            assert(okResApi and (not ns.CDMCatalog or (canAccessHits[restrictedInfo] or 0) > 0),
                "Astra R19 Standards #2: inaccessible catalog apiInfo must be exercised and not throw: " .. tostring(errResApi))
            -- Astra R20 P1 + Opus R21 P3 #2 + Astra R21 #6: Independently verify BOTH name site AND iconID site
            -- (with outcome assertions on barRefreshCalls & lastBarRefreshEntries, plus secret iconID guard!)
            local savedQuerySpell = ns.CDMSources and ns.CDMSources.QuerySpellInfo
            if ns.CDMSources then
                local qSpellMode = "restricted"
                ns.CDMSources.QuerySpellInfo = function(q)
                    if q == 99124 or q == 99127 then
                        if qSpellMode == "restricted" then return restrictedSpellInfo end
                        return { iconID = makeSecret("secIconQ") }
                    end
                    return savedQuerySpell and savedQuerySpell(q) or nil
                end
                -- (a) Name + iconID site (no name on child)
                resChild.cooldownID = 99124
                resChild.cooldownInfo = { spellID = 99124 }
                canAccessHits[restrictedSpellInfo] = 0
                local refBeforeQName = barRefreshCalls
                local okResQ, errResQ = pcall(firePlayerBarAura)
                assert(okResQ and (canAccessHits[restrictedSpellInfo] or 0) >= 1 and barRefreshCalls == refBeforeQName + 1,
                    ("Astra R20 P1 Standards (name site): inaccessible QuerySpellInfo must be guarded & refresh cleanly (ok=%s hits=%d ref=%d err=%s)"):format(
                        tostring(okResQ), canAccessHits[restrictedSpellInfo] or 0, barRefreshCalls - refBeforeQName, tostring(errResQ)))
                -- (b) IconID site ALONE (plain name already provided -> skips name site completely, ONLY iconID site runs!)
                resChild.cooldownID = 99127
                resChild.cooldownInfo = { spellID = 99127, name = "HasPlainName" }
                canAccessHits[restrictedSpellInfo] = 0
                local refBeforeQIcon = barRefreshCalls
                local okResIcon, errResIcon = pcall(firePlayerBarAura)
                local found99127 = nil
                for _, entry in ipairs(lastBarRefreshEntries or {}) do
                    if entry.spellID == 99127 then found99127 = entry; break end
                end
                assert(okResIcon and (canAccessHits[restrictedSpellInfo] or 0) >= 1
                    and barRefreshCalls == refBeforeQIcon + 1 and found99127 and found99127.iconTexture == nil,
                    ("Opus R21 P3 #2 / Astra R21 #6 (iconID site): inaccessible QuerySpellInfo must be guarded & emit entry with nil iconTexture (ok=%s hits=%d ref=%d err=%s)"):format(
                        tostring(okResIcon), canAccessHits[restrictedSpellInfo] or 0, barRefreshCalls - refBeforeQIcon, tostring(errResIcon)))
                -- (c) Secret info.iconID must NOT leak into entry.iconTexture!
                qSpellMode = "secretIcon"
                resChild.cooldownInfo = { spellID = 99127, name = "HasPlainName2" }
                local refBeforeSecIcon = barRefreshCalls
                local okSecIcon2, errSecIcon2 = pcall(firePlayerBarAura)
                local found99127b = nil
                for _, entry in ipairs(lastBarRefreshEntries or {}) do
                    if entry.spellID == 99127 then found99127b = entry; break end
                end
                assert(okSecIcon2 and barRefreshCalls == refBeforeSecIcon + 1
                    and found99127b and found99127b.iconTexture == nil,
                    "Astra R21 #6 (iconID secret guard): secret info.iconID must be rejected to nil: " .. tostring(errSecIcon2))
                ns.CDMSources.QuerySpellInfo = savedQuerySpell
            end
            -- Astra R20 P2 Spec & Astra R21 #2: Stale catalog cache eviction when cached apiInfo OR its nested
            -- linkedSpellIDs becomes inaccessible!
            if ns.CDMCatalog then
                local staleCatEntry = { spellID = 99125, overrideSpellID = 55001, name = "OldOv" }
                local freshCatEntry = { spellID = 99125, overrideSpellID = 55002, name = "NewOv" }
                local useFreshCat = false
                local nestedList = { 55001 }
                local staleNestedEntry = { spellID = 99126, overrideSpellID = 55001, linkedSpellIDs = nestedList, name = "OldNested" }
                local freshNestedEntry = { spellID = 99126, overrideSpellID = 55002, linkedSpellIDs = { 55002 }, name = "NewNested" }
                local useFreshNested = false
                ns.CDMCatalog.GetCooldownInfo = function(cid)
                    if cid == 99125 then return useFreshCat and freshCatEntry or staleCatEntry end
                    if cid == 99126 then return useFreshNested and freshNestedEntry or staleNestedEntry end
                    return savedCatGet and savedCatGet(cid) or nil
                end
                resChild.cooldownID = 99125
                resChild.cooldownInfo = nil
                firePlayerBarAura() -- warms trackedBarCatalogState.cache[99125] with staleCatEntry (overrideSpellID=55001)
                blockedTbls[staleCatEntry] = true
                useFreshCat = true
                firePlayerBarAura() -- must evict inaccessible staleCatEntry and pick up freshCatEntry (overrideSpellID=55002)!
                local foundNewOv = false
                for _, entry in ipairs(lastBarRefreshEntries or {}) do
                    if entry.overrideSpellID == 55002 then
                        foundNewOv = true
                        break
                    end
                end
                assert(foundNewOv,
                    "Astra R20 P2 Spec: inaccessible cached catalog apiInfo must be evicted and replaced with overrideSpellID=55002")
                -- Astra R21 #2: outer cached table stays accessible, nested linkedSpellIDs becomes inaccessible -> evict & refresh!
                resChild.cooldownID = 99126
                resChild.cooldownInfo = nil
                firePlayerBarAura() -- warms cache with staleNestedEntry (55001)
                blockedTbls[nestedList] = true
                useFreshNested = true
                firePlayerBarAura() -- must evict staleNestedEntry and pick up freshNestedEntry (55002)!
                local foundNewNestedOv = false
                for _, entry in ipairs(lastBarRefreshEntries or {}) do
                    if entry.cooldownID == 99126 and entry.overrideSpellID == 55002 then
                        foundNewNestedOv = true
                        break
                    end
                end
                assert(foundNewNestedOv,
                    "Astra R21 #2: cached catalog entry with newly inaccessible nested linkedSpellIDs must be evicted and pick up 55002")
                ns.CDMCatalog.GetCooldownInfo = savedCatGet
            end
            nativeChildren[savedCountNC + 1] = nil
            env.canaccesstable = savedCanAccess
        end
        -- Astra R19 Spec #3: Protected -> non-protected transition when target point is at (0, 0)
        -- MUST NOT falsely match protected pin cache (must switch back from UIParent to repBarEssential)!
        trackedBarSettings.anchorPlacement = "center"
        trackedBarSettings.anchorOffsetX = 0
        trackedBarSettings.anchorOffsetY = 0
        repBarEssential.left = -100 -- width 200 -> center X = 0
        repTopY = 50; repBotY = -50 -- center Y = 0 -> target point is at (0, 0)!
        essentialProtected = true
        ns.CDMBuffLayout.LayoutBars()
        assert(barViewer.points[1] and barViewer.points[1][2] == env.UIParent
            and math.abs(barViewer.points[1][4]) <= 0.05 and math.abs(barViewer.points[1][5]) <= 0.05,
            "precondition Astra R19 Spec #3: protected bar pinned at (0, 0) on UIParent")
        essentialProtected = false
        firePlayerBarAura()
        assert(barViewer.points[1] and barViewer.points[1][2] == repBarEssential,
            "Astra R19 Spec #3: protected->relative transition at target (0,0) must switch from UIParent back to anchorFrame")
        essentialProtected = true
        repBarEssential.left = 100
        repTopY, repBotY = 300, 200
        trackedBarSettings.anchorPlacement = savedBarPlacement
        repBarEssential.GetTop, repBarEssential.GetBottom = origRepTop, origRepBot
        -- 5h) Opus R18 P3 (kills X & Z): Protected -> non-protected transition on SAME target switches back to relative
        --     immediately, and 10 steady non-protected aura events do 0 refreshes!
        bvScaleVal, uiScaleVal = 1.0, 1.0
        ns.CDMBuffLayout.LayoutBars()
        assert(barViewer.points[1] and barViewer.points[1][2] == env.UIParent, "precondition 5h: pinned to UIParent")
        essentialProtected = false
        local refTrans = barRefreshCalls
        firePlayerBarAura()
        assert(barRefreshCalls == refTrans + 1 and barViewer.points[1] and barViewer.points[1][2] == repBarEssential,
            "Opus R18 (Z): protected->non-protected transition on same target must refresh and switch back to relative anchor")
        local refNonProtSteady = barRefreshCalls
        for _ = 1, 10 do firePlayerBarAura() end
        assert(barRefreshCalls == refNonProtSteady,
            "Opus R18 (X): 10 steady non-protected aura events must do 0 refreshes")
        repBarEssential.left = 100
        repBarEssential.width = 200
        trackedBarSettings.anchorOffsetX = 0
        ns.Helpers.PinFrameToTargetAbsolute = savedPinHelper
        env.UIParent.GetEffectiveScale = savedUIScale
        barViewer.GetEffectiveScale = savedBVScale
        barViewer.GetNumPoints = savedBVNumPts
    end
    essentialProtected = false
    currentEssentialViewer = essentialViewer
    trackedBarSettings.anchorTo = "disabled"

    -- Swapping QUI viewer frame identity must trigger LayoutBuffBars!
    local altBarViewer = makeWidget({ shown = true })
    local beforeSwapViewer = barRefreshCalls
    currentBarViewer = altBarViewer
    firePlayerBarAura()
    assert(barRefreshCalls == beforeSwapViewer + 1,
        "swapping QUI buffBar viewer identity must invalidate snapshot and refresh")
    currentBarViewer = barViewer
    firePlayerBarAura()

    -- Removing last bar (shorter list with identical prefix) must trigger LayoutBuffBars
    local child2 = makeNativeBarChild(8002, 5, true, true, nil)
    nativeChildren[2] = child2
    firePlayerBarAura()
    local beforeRemove = barRefreshCalls
    nativeChildren[2] = nil
    firePlayerBarAura()
    assert(barRefreshCalls == beforeRemove + 1,
        "removing trailing bar must trigger LayoutBuffBars")

    -- Unavailable QUI viewer must NOT commit snapshot; restoring viewer refreshes on next aura
    currentBarViewer = nil
    nativeChildren[2] = child2
    local beforeUnavail = barRefreshCalls
    firePlayerBarAura()
    assert(barRefreshCalls == beforeUnavail, "nil QUI viewer skips refresh")
    currentBarViewer = barViewer
    firePlayerBarAura()
    assert(barRefreshCalls == beforeUnavail + 1,
        "restoring QUI viewer after skipped update must refresh on next aura event")
    pass("3.5 barAuraCoalesce skips unchanged player UNIT_AURA and fires on every tracked-bar change")

    -- 3.7 Secret-sentinel torture test in barAuraCoalesce snapshot (with 2 children -> real table.sort!)
    local sCid = makeSecret("barCid")
    local sLidx = makeSecret("barLidx")
    local sActive = makeSecret("barActive")
    local sShown = makeSecret("barShown")
    local sLinked = makeSecret("barLinked")
    -- First test false -> secret shown transition (must NOT collapse to false == false!)
    child1.shown = false
    firePlayerBarAura()
    local beforeFalseToSecret = barRefreshCalls
    child1.shown = sShown
    firePlayerBarAura()
    assert(barRefreshCalls == beforeFalseToSecret + 1,
        "shown transition false -> secret must trigger LayoutBuffBars (never collapse to false)")

    child1.cooldownID = sCid
    child1.layoutIndex = sLidx
    child1.isActive = sActive
    child1.cooldownInfo.linkedSpellID = sLinked

    local beforeSecret = barRefreshCalls
    firePlayerBarAura() -- 2 children with secret layoutIndex must sort safely without throwing!
    assert(barRefreshCalls == beforeSecret + 1 and type(lastBarRefreshEntries) == "table",
        "two-child secret layoutIndex must sort safely without throwing or jamming layout guard")
    for _ = 1, 20 do firePlayerBarAura() end
    assert(barRefreshCalls == beforeSecret + 1,
        "20 unchanged secret combat aura events must not re-run full LayoutBuffBars")

    -- Simulated downstream error must release isBarLayoutRunning and keep snapshot invalid
    barRefreshShouldThrow = true
    child2.layoutIndex = 9
    firePlayerBarAura()
    barRefreshShouldThrow = false
    local beforeRecover = barRefreshCalls
    firePlayerBarAura()
    assert(barRefreshCalls == beforeRecover + 1,
        "error during LayoutBuffBars must release isBarLayoutRunning and allow next refresh")

    -- Secret cooldownInfo table AND secret elements inside linkedSpellIDs must be sanitized cleanly!
    local savedCdInfo1 = child1.cooldownInfo
    local savedCdInfo2 = child2.cooldownInfo
    child1.cooldownInfo = makeSecret("cdInfoTable")
    child2.cooldownInfo = { spellID = 8002, linkedSpellIDs = { makeSecret("secLinkedElem"), 4444 } }
    local beforeSecCdInfo = barRefreshCalls
    local okSecCdInfo, errSecCdInfo = pcall(firePlayerBarAura)
    assert(okSecCdInfo, "secret cooldownInfo and secret linkedSpellIDs elements must not throw: " .. tostring(errSecCdInfo))
    assert(barRefreshCalls == beforeSecCdInfo + 1 and type(lastBarRefreshEntries) == "table",
        "secret cooldownInfo must still allow LayoutBuffBars to finish cleanly")
    for _, ent in ipairs(lastBarRefreshEntries) do
        if ent.cooldownID == 8002 then
            assert(type(ent.linkedSpellIDs) == "table" and #ent.linkedSpellIDs == 1 and ent.linkedSpellIDs[1] == 4444,
                "linkedSpellIDs must drop secret elements and preserve plain numeric IDs")
        end
    end
    child1.cooldownInfo = savedCdInfo1
    child2.cooldownInfo = savedCdInfo2
    firePlayerBarAura()

    -- Readiness & disabled gating: when viewer is unready OR tracked bars disabled, barAuraCoalesce MUST do 0 native scans
    -- and unready viewer MUST queue COOLDOWN_VIEWER_DATA_LOADED retry!
    cooldownViewerReady = false
    local enumBeforeUnready = nativeBarEnumCount
    firePlayerBarAura()
    assert(nativeBarEnumCount == enumBeforeUnready,
        "unready viewer during barAuraCoalesce must do 0 native pool scans (got "
            .. (nativeBarEnumCount - enumBeforeUnready) .. ")")
    local readyEventQueued = false
    for _, f in ipairs(createdFrames) do
        if f.events and f.events.COOLDOWN_VIEWER_DATA_LOADED then
            readyEventQueued = true
            break
        end
    end
    assert(readyEventQueued, "unready viewer during barAuraCoalesce must queue COOLDOWN_VIEWER_DATA_LOADED retry")
    cooldownViewerReady = true
    local beforeReady = barRefreshCalls
    firePlayerBarAura()
    assert(barRefreshCalls == beforeReady + 1,
        "unready bailout must keep snapshot invalid so next ready tick runs LayoutBuffBars")

    trackedBarSettings.enabled = false
    local enumBeforeDisabled = nativeBarEnumCount
    firePlayerBarAura()
    assert(nativeBarEnumCount == enumBeforeDisabled,
        "disabled trackedBarSettings during barAuraCoalesce must do 0 native pool scans")
    trackedBarSettings.enabled = true
    firePlayerBarAura()
    pass("3.6 barAuraCoalesce secret-sentinel sort, sanitization, readiness & disabled gating verified")

    -- 3.7 Transient SetPoint failure retries on next aura, offset-only changes re-anchor,
    --     and late CDMCatalog spellID/name resolution invalidates tracked-bar snapshot!
    do
        -- (a) Transient SetPoint failure MUST NOT commit valid snapshot -> retries cleanly on event 2!
        trackedBarSettings.anchorTo = "essential"
        trackedBarSettings.anchorPlacement = "onTop"
        trackedBarSettings.anchorOffsetX = 0
        trackedBarSettings.anchorOffsetY = 0
        essentialProtected = false
        currentEssentialViewer.shown = true
        local origSetPoint = barViewer.SetPoint
        barViewer.SetPoint = function(self, ...)
            if barSetPointShouldThrow then
                error("transient SetPoint failure")
            end
            return origSetPoint(self, ...)
        end
        barViewer.points = {}
        barSetPointShouldThrow = true
        local beforeFailRefresh = barRefreshCalls
        firePlayerBarAura()
        assert(#barViewer.points == 0 and barRefreshCalls == beforeFailRefresh + 1,
            "transient SetPoint failure leaves barViewer unanchored")
        barSetPointShouldThrow = false
        firePlayerBarAura()
        assert(#barViewer.points == 1 and barRefreshCalls == beforeFailRefresh + 2,
            "next unchanged aura event after transient SetPoint failure must retry and anchor cleanly")
        barViewer.SetPoint = origSetPoint

        -- (b) Anchor-offset-only change (BOTH X and Y!) MUST invalidate snapshot and re-anchor!
        local spBeforeOffset = barViewer.setPointCalls
        local refBeforeOffset = barRefreshCalls
        trackedBarSettings.anchorOffsetX = 25
        firePlayerBarAura()
        assert(barViewer.setPointCalls == spBeforeOffset + 1 and barRefreshCalls == refBeforeOffset + 1,
            "anchorOffsetX-only change must invalidate snapshot and re-anchor (sp="
                .. (barViewer.setPointCalls - spBeforeOffset) .. ")")
        trackedBarSettings.anchorOffsetY = -18
        firePlayerBarAura()
        assert(barViewer.setPointCalls == spBeforeOffset + 2 and barRefreshCalls == refBeforeOffset + 2,
            "anchorOffsetY-only change must invalidate snapshot and re-anchor")
        trackedBarSettings.anchorOffsetX = 0
        trackedBarSettings.anchorOffsetY = 0
        firePlayerBarAura()

        -- (b2) R5 (Astra R4 P2 #4 + Opus R4 #1): Hidden anchor MUST NOT set anchorPending or defeat layout gating!
        --      100 unchanged auras while anchor is hidden -> 0 refreshes; showing anchor -> 1 immediate refresh!
        nativeChildren = {}
        currentEssentialViewer.shown = false
        firePlayerBarAura()
        local refWhileHidden = barRefreshCalls
        local enumWhileHidden = nativeBarEnumCount
        for _ = 1, 100 do
            firePlayerBarAura()
        end
        assert(barRefreshCalls == refWhileHidden,
            "100 unchanged auras while tracked-bar anchor is hidden must do 0 refreshes (got "
                .. (barRefreshCalls - refWhileHidden) .. ")")
        assert((nativeBarEnumCount - enumWhileHidden) == 100,
            "100 unchanged auras while anchor hidden must do 1 snapshot scan each, not double scans")
        -- Now show the anchor -> MUST trigger 1 refresh and re-anchor immediately!
        barViewer.points = {}
        currentEssentialViewer.shown = true
        firePlayerBarAura()
        assert(barRefreshCalls == refWhileHidden + 1 and #barViewer.points == 1,
            "showing previously hidden anchor must trigger 1 refresh and re-anchor")
        trackedBarSettings.anchorTo = "disabled"
        firePlayerBarAura()

        -- (c) Late CDMCatalog resolution invalidates tracked-bar snapshot EVEN when base spellID & native name exist
        --     OR when child holds secret spellID placeholders (Astra R4 P1 #3)!
        local lateChild = makeNativeBarChild(9100, 10, true, true, nil)
        lateChild.cooldownInfo = { spellID = 555000 }
        lateChild.Bar.Name = { GetText = function() return "ExistingNativeName" end }
        nativeChildren = { lateChild }
        catalogCooldownInfo[9100] = nil
        firePlayerBarAura()
        local beforeLateCatalog = barRefreshCalls
        firePlayerBarAura()
        assert(barRefreshCalls == beforeLateCatalog, "unchanged unresolved catalog child skips refresh")
        catalogCooldownInfo[9100] = { spellID = 555000, overrideSpellID = 555999, name = "LateOverrideBuff" }
        firePlayerBarAura()
        assert(barRefreshCalls == beforeLateCatalog + 1
            and lastBarRefreshEntries and lastBarRefreshEntries[1]
            and lastBarRefreshEntries[1].overrideSpellID == 555999,
            "late CDMCatalog overrideSpellID must invalidate snapshot even when base spellID & native name existed")
        -- Secret spellID placeholder on child must also pick up plain catalog spellID when available!
        lateChild.cooldownInfo = { spellID = makeSecret("secBaseSpell") }
        catalogCooldownInfo[9100] = nil
        firePlayerBarAura()
        local beforeSecCatalog = barRefreshCalls
        catalogCooldownInfo[9100] = { spellID = 555777, name = "PlainCatalogAfterSecret" }
        firePlayerBarAura()
        assert(barRefreshCalls == beforeSecCatalog + 1
            and lastBarRefreshEntries and lastBarRefreshEntries[1]
            and lastBarRefreshEntries[1].spellID == 555777,
            "late plain CDMCatalog spellID must override secret placeholder and invalidate snapshot")
        -- Also pin secret overrideSpellID & secret name replaced by late plain catalog values!
        lateChild.cooldownInfo = { spellID = 555000, overrideSpellID = makeSecret("secOv"), name = makeSecret("secNm") }
        catalogCooldownInfo[9100] = nil
        firePlayerBarAura()
        local beforeSecOv = barRefreshCalls
        catalogCooldownInfo[9100] = { overrideSpellID = 555888, name = "PlainAfterSecretName" }
        firePlayerBarAura()
        assert(barRefreshCalls == beforeSecOv + 1
            and lastBarRefreshEntries[1].overrideSpellID == 555888
            and lastBarRefreshEntries[1].name == "PlainAfterSecretName",
            "late plain catalog overrideSpellID & name must replace secret placeholders and invalidate snapshot")
        catalogCooldownInfo[9100] = nil

        -- (d) R6 (Astra R5 P1 #1): Late Sources.QuerySpellInfo(name) AND empty child linkedSpellIDs={} -> late catalog list!
        local lateNameChild = makeNativeBarChild(9200, 11, true, true, nil)
        lateNameChild.cooldownInfo = {}
        lateNameChild.Bar.Name = { GetText = function() return "LateQuerySpell" end }
        nativeChildren = { lateNameChild }
        querySpellInfoMap["LateQuerySpell"] = nil
        firePlayerBarAura()
        local beforeLateQuery = barRefreshCalls
        for _ = 1, 20 do firePlayerBarAura() end
        assert(barRefreshCalls == beforeLateQuery, "20 unchanged unresolved name auras do 0 refreshes")
        querySpellInfoMap["LateQuerySpell"] = { spellID = 666111, name = "LateQuerySpell" }
        firePlayerBarAura()
        assert(barRefreshCalls == beforeLateQuery + 1
            and lastBarRefreshEntries and lastBarRefreshEntries[1]
            and lastBarRefreshEntries[1].spellID == 666111,
            "late Sources.QuerySpellInfo(name) resolution must immediately invalidate snapshot and pair spell 666111")
        querySpellInfoMap["LateQuerySpell"] = nil

        -- Empty child linkedSpellIDs={} must NOT block late catalog linkedSpellIDs detection!
        local emptyListChild = makeNativeBarChild(9201, 12, true, true, nil)
        emptyListChild.cooldownInfo = { spellID = 555000, linkedSpellIDs = {} }
        nativeChildren = { emptyListChild }
        catalogCooldownInfo[9201] = nil
        firePlayerBarAura()
        local beforeLateList = barRefreshCalls
        catalogCooldownInfo[9201] = { linkedSpellIDs = { 777222 } }
        firePlayerBarAura()
        assert(barRefreshCalls == beforeLateList + 1
            and lastBarRefreshEntries and lastBarRefreshEntries[1]
            and type(lastBarRefreshEntries[1].linkedSpellIDs) == "table"
            and lastBarRefreshEntries[1].linkedSpellIDs[1] == 777222,
            "empty child linkedSpellIDs={} must fall through to late catalog linkedSpellIDs")
        catalogCooldownInfo[9201] = nil

        -- (e) R6 (Astra R5 P2 #3 + Opus R5 #4): Failed SetPoint -> hide target clears stale anchorPending (0 refreshes across 100 auras),
        --     AND missing-anchor target (nil) also does 0 refreshes across 100 auras then re-pins when restored!
        trackedBarSettings.anchorTo = "essential"
        trackedBarSettings.anchorPlacement = "onTop"
        essentialProtected = false
        currentEssentialViewer.shown = true
        local origSetPointE = barViewer.SetPoint
        barViewer.SetPoint = function() error("one-shot anchor write fail") end
        barViewer.points = {}
        firePlayerBarAura() -- sets anchorPending=true and clears anchorCache=nil
        barViewer.SetPoint = origSetPointE
        -- Hide target while anchorPending was true -> must clear stale anchorPending!
        currentEssentialViewer.shown = false
        firePlayerBarAura()
        local refAfterFailHide = barRefreshCalls
        for _ = 1, 100 do firePlayerBarAura() end
        assert(barRefreshCalls == refAfterFailHide,
            "hiding anchor after failed SetPoint must clear stale anchorPending (0 refreshes across 100 auras, got "
                .. (barRefreshCalls - refAfterFailHide) .. ")")
        currentEssentialViewer.shown = true
        firePlayerBarAura()
        assert(barRefreshCalls == refAfterFailHide + 1 and #barViewer.points == 1,
            "re-showing anchor after failed SetPoint + hide must re-pin cleanly")
        -- Missing-anchor branch (currentEssentialViewer == nil) AFTER a failed SetPoint (anchorPending=true, M5):
        -- must clear stale anchorPending so 100 unchanged auras do 0 refreshes, then re-pin on restore!
        barViewer.SetPoint = function() error("one-shot anchor write fail before missing") end
        trackedBarSettings.anchorOffsetX = 7
        firePlayerBarAura() -- sets anchorPending=true
        barViewer.SetPoint = origSetPointE
        local savedEssViewer = currentEssentialViewer
        currentEssentialViewer = nil
        firePlayerBarAura()
        local refWhileMissing = barRefreshCalls
        for _ = 1, 100 do firePlayerBarAura() end
        assert(barRefreshCalls == refWhileMissing,
            "100 unchanged auras while anchor target is missing (nil) after failed write must do 0 refreshes (M5, got "
                .. (barRefreshCalls - refWhileMissing) .. ")")
        barViewer.points = {}
        currentEssentialViewer = savedEssViewer
        firePlayerBarAura()
        assert(barRefreshCalls == refWhileMissing + 1 and #barViewer.points == 1,
            "restoring missing anchor target must trigger 1 refresh and re-pin")

        -- (f) R7 (Opus R6 M6): Failed SetPoint at new offset clears anchorCache so reverting back to prior cached offset re-pins!
        trackedBarSettings.anchorOffsetX = 0
        firePlayerBarAura()
        local spBeforeM6 = barViewer.setPointCalls
        barViewer.SetPoint = function() error("failed move at offset 25") end
        trackedBarSettings.anchorOffsetX = 25
        firePlayerBarAura() -- fails write -> clears anchorCache
        barViewer.SetPoint = origSetPointE
        trackedBarSettings.anchorOffsetX = 0 -- revert back to previously cached offset!
        firePlayerBarAura()
        assert(barViewer.setPointCalls == spBeforeM6 + 1,
            "reverting to prior offset after failed SetPoint must re-pin (anchorCache cleared on failure, M6)")

        -- (g) R7 (Astra R6 P2 #5): Anchor ownership changes (QUI_HasFrameAnchor("buffBar") toggling true/false)
        --     must clear anchorPending & anchorCache so external ownership doesn't spin AND releasing ownership re-pins!
        barViewer.SetPoint = function() error("fail before external ownership") end
        trackedBarSettings.anchorOffsetX = 11
        firePlayerBarAura() -- anchorPending = true
        barViewer.SetPoint = origSetPointE
        buffBarExternallyAnchored = true
        firePlayerBarAura() -- external ownership takes over -> clears anchorPending & anchorCache
        local refUnderExternal = barRefreshCalls
        for _ = 1, 100 do firePlayerBarAura() end
        assert(barRefreshCalls == refUnderExternal,
            "external anchor ownership after failed write must clear anchorPending (0 refreshes across 100 auras, got "
                .. (barRefreshCalls - refUnderExternal) .. ")")
        -- Now release external ownership -> MUST re-pin even though settings match pre-external anchorCache!
        local spBeforeRelease = barViewer.setPointCalls
        buffBarExternallyAnchored = false
        firePlayerBarAura()
        assert(barViewer.setPointCalls == spBeforeRelease + 1,
            "releasing external anchor ownership must invalidate stale anchorCache and re-pin immediately")
        -- Astra R7 Standards P2: Also test external ownership starting from a SUCCESSFUL cached anchor!
        local spBeforeSuccExt = barViewer.setPointCalls
        buffBarExternallyAnchored = true
        firePlayerBarAura() -- clears populated anchorCache without any prior SetPoint failure!
        buffBarExternallyAnchored = false
        firePlayerBarAura() -- MUST re-pin because external ownership invalidated anchorCache!
        assert(barViewer.setPointCalls == spBeforeSuccExt + 1,
            "releasing external ownership after a previously SUCCESSFUL anchor must re-pin (got delta="
                .. (barViewer.setPointCalls - spBeforeSuccExt) .. ")")
        trackedBarSettings.anchorOffsetX = 0
        trackedBarSettings.anchorTo = "disabled"
        firePlayerBarAura()

        -- (h) R7 (Astra R6 P1 #1): Secret frame.Name must fall through to plain frame.Bar.Name (pairing 4242),
        --     AND catalog apiInfo.name must take precedence over native frame.Bar.Name (base precedence)!
        local secDirectChild = makeNativeBarChild(9301, 13, true, true, nil)
        secDirectChild.cooldownInfo = {}
        secDirectChild.Name = { GetText = function() return makeSecret("secDirectName") end }
        secDirectChild.Bar.Name = { GetText = function() return "BarFallbackSpell" end }
        nativeChildren = { secDirectChild }
        catalogCooldownInfo[9301] = nil
        querySpellInfoMap["BarFallbackSpell"] = { spellID = 4242, name = "BarFallbackSpell" }
        firePlayerBarAura()
        assert(lastBarRefreshEntries and lastBarRefreshEntries[1]
            and lastBarRefreshEntries[1].spellID == 4242 and lastBarRefreshEntries[1].name == "BarFallbackSpell",
            "secret child.Name must fall through to plain child.Bar.Name and bind spell 4242")
        -- Catalog name precedence over native Bar.Name:
        catalogCooldownInfo[9301] = { spellID = 4242, name = "CatalogWinsName" }
        firePlayerBarAura()
        assert(lastBarRefreshEntries and lastBarRefreshEntries[1]
            and lastBarRefreshEntries[1].name == "CatalogWinsName",
            "catalog apiInfo.name must take precedence over native child.Bar.Name (got "
                .. tostring(lastBarRefreshEntries and lastBarRefreshEntries[1] and lastBarRefreshEntries[1].name) .. ")")
        catalogCooldownInfo[9301] = nil
        querySpellInfoMap["BarFallbackSpell"] = nil

        -- (h2) R8 (Astra R7 P1 #1, P2 #4, P2 #5):
        --   (1) Failed snapshot probe (QuerySpellInfo throws) MUST NOT leak probeTrackedBarSnapshotOnly=true!
        --   (2) Harvest MUST read child:IsShown() ONCE per child (no double read desync)!
        --   (3) 40 fully populated children across 100 unchanged auras make 0 CDMCatalog.GetCooldownInfo calls!
        do
            -- (1) Throwing QuerySpellInfo during snapshot probe
            local probeThrowChild = makeNativeBarChild(nil, 15, true, true, nil)
            probeThrowChild.cooldownInfo = {}
            probeThrowChild.Bar.Name = { GetText = function() return "ThrowProbeSpell" end }
            nativeChildren = { probeThrowChild }
            querySpellInfoMap["ThrowProbeSpell"] = { spellID = 4444, name = "ThrowProbeSpell" }
            firePlayerBarAura()
            assert(lastBarRefreshEntries and #lastBarRefreshEntries == 1 and lastBarRefreshEntries[1].spellID == 4444,
                "precondition: probeThrowChild harvested spell 4444")
            local origSourcesQuery = ns.CDMSources.QuerySpellInfo
            local throwOnce = true
            ns.CDMSources.QuerySpellInfo = function(q)
                if throwOnce and q == "ThrowProbeSpell" then
                    throwOnce = false
                    error("transient QuerySpellInfo error during snapshot probe")
                end
                return origSourcesQuery(q)
            end
            pcall(firePlayerBarAura) -- snapshot probe throws inside QuerySpellInfo!
            ns.CDMSources.QuerySpellInfo = origSourcesQuery
            -- Astra R8 Standards P2: Call LayoutBars() IMMEDIATELY (no intermediate probe!) so a leaked
            -- probeTrackedBarSnapshotOnly=true is caught directly on the harvest!
            lastBarRefreshEntries = nil
            ns.CDMBuffLayout.LayoutBars()
            assert(lastBarRefreshEntries and #lastBarRefreshEntries == 1 and lastBarRefreshEntries[1].spellID == 4444,
                "failed snapshot probe must consume probeTrackedBarSnapshotOnly before throwing reads on immediate harvest (entries="
                    .. tostring(lastBarRefreshEntries and #lastBarRefreshEntries) .. ")")

            -- (2) Single IsShown read per child during harvest (Astra R7 P2 #4)
            local singleShownCalls = 0
            local singleShownChild = makeNativeBarChild(9401, 17, true, true, nil)
            singleShownChild.cooldownInfo = { spellID = 4545, overrideSpellID = 4545, linkedSpellIDs = { 4545 }, name = "SingleShown" }
            local origSingleIsShown = singleShownChild.IsShown
            singleShownChild.IsShown = function(self)
                singleShownCalls = singleShownCalls + 1
                return origSingleIsShown(self)
            end
            nativeChildren = { singleShownChild }
            -- Trigger a clean rebuild harvest (count changes 1->1 with different frame!)
            singleShownCalls = 0
            firePlayerBarAura()
            -- Expect 1 read in SyncTrackedBarSnapshot(false) + 1 read in GetTrackedBarRuntimeEntries() = 2 total (NOT 3!)
            assert(singleShownCalls == 2 and lastBarRefreshEntries and lastBarRefreshEntries[1].isActive == true,
                "harvest must read child:IsShown() ONCE (1 probe + 1 harvest = 2 total, got " .. singleShownCalls .. ")")

            -- (3) R9 (Astra R8 P2 #2): 40 realistic Blizzard CooldownViewerCooldown children (NO .name, NO .overrideSpellID,
            --     empty linkedSpellIDs={}) across 100 unchanged auras make 0 steady-state catalog queries,
            --     AND SPELLS_CHANGED invalidates cache so a catalog update is picked up immediately!
            local realistic40 = {}
            for idx = 1, 40 do
                local cid = 9600 + idx
                local ch = makeNativeBarChild(cid, idx, true, true, nil)
                ch.cooldownInfo = {
                    cooldownID = cid,
                    spellID = 6000 + idx,
                    linkedSpellIDs = {},
                }
                ch.Bar.Name = { GetText = function() return "BlzRealSpell" .. idx end }
                catalogCooldownInfo[cid] = {
                    cooldownID = cid,
                    spellID = 6000 + idx,
                    linkedSpellIDs = {},
                }
                realistic40[idx] = ch
            end
            nativeChildren = realistic40
            firePlayerBarAura() -- initial harvest + warm catalog cache
            local catCalls = 0
            local origGetCdInfo = ns.CDMCatalog.GetCooldownInfo
            ns.CDMCatalog.GetCooldownInfo = function(cid)
                catCalls = catCalls + 1
                return origGetCdInfo(cid)
            end
            for _ = 1, 100 do firePlayerBarAura() end
            assert(catCalls == 0,
                "Astra R8 P2 #2: 40 realistic Blizzard children (no .name/.overrideSpellID) across 100 unchanged auras must make 0 catalog queries (got "
                    .. catCalls .. ")")
            -- Fire SPELLS_CHANGED and update catalogCooldownInfo[9601] -> must invalidate cache & pick up overrideSpellID!
            catalogCooldownInfo[9601] = { cooldownID = 9601, spellID = 6001, overrideSpellID = 6999, linkedSpellIDs = {} }
            local buffEventFrame
            for _, cf in ipairs(createdFrames) do
                if cf.events and cf.events.SPELLS_CHANGED then
                    buffEventFrame = cf
                    break
                end
            end
            assert(buffEventFrame, "cdm_buff_layout eventFrame must register SPELLS_CHANGED for catalog cache invalidation")
            buffEventFrame.scripts.OnEvent(buffEventFrame, "SPELLS_CHANGED")
            local refBeforeCatUpdate = barRefreshCalls
            firePlayerBarAura()
            ns.CDMCatalog.GetCooldownInfo = origGetCdInfo
            assert(barRefreshCalls == refBeforeCatUpdate + 1 and lastBarRefreshEntries
                and lastBarRefreshEntries[1] and lastBarRefreshEntries[1].overrideSpellID == 6999,
                "Astra R8 P2 #2: SPELLS_CHANGED must invalidate tracked-bar catalog cache and pick up override 6999")
            assert(buffEventFrame.events.PLAYER_SPECIALIZATION_CHANGED == "player",
                "Opus R9 Nit: PLAYER_SPECIALIZATION_CHANGED must use RegisterUnitEvent('player')")

            -- (3b) R10 (Astra R9 P1 #1, Opus R9 P2-1, M13, M19, M20):
            --      In-place overrideSpellID removal (NO event!), COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED,
            --      COOLDOWN_VIEWER_TABLE_HOTFIXED, PLAYER_ENTERING_WORLD, COOLDOWN_VIEWER_DATA_LOADED,
            --      and non-caching secret apiInfo!
            local ovChild = makeNativeBarChild(9901, 1, true, true, nil)
            ovChild.cooldownInfo = { cooldownID = 9901, spellID = 8001, overrideSpellID = 8999, linkedSpellIDs = {} }
            ovChild.Bar.Name = { GetText = function() return "OverrideSpell" end }
            catalogCooldownInfo[9901] = { cooldownID = 9901, spellID = 8001, overrideSpellID = 8999, linkedSpellIDs = {} }
            nativeChildren = { ovChild }
            firePlayerBarAura()
            assert(lastBarRefreshEntries and lastBarRefreshEntries[1]
                and lastBarRefreshEntries[1].overrideSpellID == 8999 and lastBarRefreshEntries[1].spellID == 8999,
                "precondition: active override 8999 cached")
            -- Remove override IN PLACE on frame + catalog WITHOUT firing any event (Opus P2-1)!
            ovChild.cooldownInfo.overrideSpellID = nil
            catalogCooldownInfo[9901] = { cooldownID = 9901, spellID = 8001, linkedSpellIDs = {} }
            local refBeforeOvClear = barRefreshCalls
            firePlayerBarAura()
            assert(barRefreshCalls == refBeforeOvClear + 1 and lastBarRefreshEntries and lastBarRefreshEntries[1]
                and lastBarRefreshEntries[1].overrideSpellID == nil and lastBarRefreshEntries[1].spellID == 8001,
                "Opus R9 P2-1: in-place overrideSpellID removal must invalidate catalog cache immediately without event")

            -- Catalog-only override removal via COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED (Astra R9 P1 #1)
            local catOvChild = makeNativeBarChild(9902, 2, true, true, nil)
            catOvChild.cooldownInfo = { cooldownID = 9902, spellID = 5001, linkedSpellIDs = {} }
            catOvChild.Bar.Name = { GetText = function() return "CatOnlyOv" end }
            catalogCooldownInfo[9902] = { cooldownID = 9902, spellID = 5001, overrideSpellID = 5002, linkedSpellIDs = {} }
            nativeChildren = { catOvChild }
            firePlayerBarAura()
            assert(lastBarRefreshEntries[1].overrideSpellID == 5002, "precondition: catalog override 5002")
            catalogCooldownInfo[9902] = { cooldownID = 9902, spellID = 5001, linkedSpellIDs = {} }
            assert(buffEventFrame.events.COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED == true,
                "eventFrame must register COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED")
            buffEventFrame.scripts.OnEvent(buffEventFrame, "COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED")
            local refBeforeOvEv = barRefreshCalls
            firePlayerBarAura()
            assert(barRefreshCalls == refBeforeOvEv + 1 and lastBarRefreshEntries[1].overrideSpellID == nil
                and lastBarRefreshEntries[1].spellID == 5001,
                "Astra R9 P1 #1: COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED must clear stale cached override 5002")

            -- COOLDOWN_VIEWER_TABLE_HOTFIXED invalidation (Astra R9 P1 #1)
            catalogCooldownInfo[9902] = { cooldownID = 9902, spellID = 5001, overrideSpellID = 5003, linkedSpellIDs = {} }
            assert(buffEventFrame.events.COOLDOWN_VIEWER_TABLE_HOTFIXED == true,
                "eventFrame must register COOLDOWN_VIEWER_TABLE_HOTFIXED")
            buffEventFrame.scripts.OnEvent(buffEventFrame, "COOLDOWN_VIEWER_TABLE_HOTFIXED")
            firePlayerBarAura()
            assert(lastBarRefreshEntries[1].overrideSpellID == 5003,
                "Astra R9 P1 #1: COOLDOWN_VIEWER_TABLE_HOTFIXED must invalidate catalog cache")

            -- PLAYER_ENTERING_WORLD invalidation (Opus R9 M19)
            catalogCooldownInfo[9902] = { cooldownID = 9902, spellID = 5001, overrideSpellID = 5004, linkedSpellIDs = {} }
            buffEventFrame.scripts.OnEvent(buffEventFrame, "PLAYER_ENTERING_WORLD", false, false)
            firePlayerBarAura()
            assert(lastBarRefreshEntries[1].overrideSpellID == 5004,
                "Opus R9 M19: PLAYER_ENTERING_WORLD must invalidate catalog cache")

            -- COOLDOWN_VIEWER_DATA_LOADED invalidation (Opus R9 M20) & TRAIT_CONFIG_UPDATED registration
            assert(buffEventFrame.events.COOLDOWN_VIEWER_DATA_LOADED == true
                and buffEventFrame.events.TRAIT_CONFIG_UPDATED == true,
                "Opus R10: eventFrame must register COOLDOWN_VIEWER_DATA_LOADED and TRAIT_CONFIG_UPDATED")
            catalogCooldownInfo[9902] = { cooldownID = 9902, spellID = 5001, overrideSpellID = 5005, linkedSpellIDs = {} }
            buffEventFrame.scripts.OnEvent(buffEventFrame, "COOLDOWN_VIEWER_DATA_LOADED")
            firePlayerBarAura()
            assert(lastBarRefreshEntries[1].overrideSpellID == 5005,
                "Opus R9 M20: COOLDOWN_VIEWER_DATA_LOADED must invalidate catalog cache")

            -- Secret apiInfo must NOT be cached (Opus R9 M13): subsequent plain catalog update is picked up without event!
            local secApiChild = makeNativeBarChild(9903, 3, true, true, nil)
            secApiChild.cooldownInfo = { cooldownID = 9903, spellID = 5010, linkedSpellIDs = {} }
            secApiChild.Bar.Name = { GetText = function() return "SecApiSpell" end }
            catalogCooldownInfo[9903] = { cooldownID = 9903, spellID = 5010, overrideSpellID = makeSecret("secCatOv"), linkedSpellIDs = {} }
            nativeChildren = { secApiChild }
            firePlayerBarAura()
            assert(lastBarRefreshEntries[1].overrideSpellID == nil, "secret catalog override rejected")
            catalogCooldownInfo[9903] = { cooldownID = 9903, spellID = 5010, overrideSpellID = 5099, linkedSpellIDs = {} }
            firePlayerBarAura()
            assert(lastBarRefreshEntries[1].overrideSpellID == 5099,
                "Opus R9 M13: secret catalog apiInfo must not be cached; plain update must apply without event")

            -- (3c) R11 (Astra R10 P1 #1 + baseSnap & nil-table cache-clear survivors):
            --      (a) Intermediate secret catalog lookup MUST evict prior cached override 8999 so returning
            --          to the original frame key does NOT resurrect 8999!
            local resChild1 = makeNativeBarChild(9910, 4, true, true, nil)
            resChild1.cooldownInfo = { cooldownID = 9910, spellID = 8001, linkedSpellIDs = {} }
            resChild1.Bar.Name = { GetText = function() return "ResSpell1" end }
            catalogCooldownInfo[9910] = { cooldownID = 9910, spellID = 8001, overrideSpellID = 8999, linkedSpellIDs = {} }
            nativeChildren = { resChild1 }
            firePlayerBarAura()
            assert(lastBarRefreshEntries[1].overrideSpellID == 8999, "precondition: 9910 cached 8999")
            -- Change frame key + return secret catalog entry -> must evict old cached 8999!
            resChild1.cooldownInfo.overrideSpellID = 8888
            catalogCooldownInfo[9910] = { cooldownID = 9910, spellID = 8001, overrideSpellID = makeSecret("interSec"), linkedSpellIDs = {} }
            firePlayerBarAura()
            -- Return frame key back to overrideSpellID=nil with updated plain catalog (no override!) -> must resolve 8001, NOT 8999!
            resChild1.cooldownInfo.overrideSpellID = nil
            catalogCooldownInfo[9910] = { cooldownID = 9910, spellID = 8001, linkedSpellIDs = {} }
            firePlayerBarAura()
            assert(lastBarRefreshEntries[1].overrideSpellID == nil and lastBarRefreshEntries[1].spellID == 8001,
                ("Astra R10 P1 #1a: intermediate secret catalog lookup must evict prior cached 8999 (got ov=%s sid=%s)"):format(
                    tostring(lastBarRefreshEntries[1].overrideSpellID), tostring(lastBarRefreshEntries[1].spellID)))

            --      (b) Intermediate COMPLETE frame data bypassing catalog lookup MUST evict prior cached 8200!
            local resChild2 = makeNativeBarChild(9911, 5, true, true, nil)
            resChild2.cooldownInfo = { cooldownID = 9911, spellID = 8100, linkedSpellIDs = {} }
            resChild2.Bar.Name = { GetText = function() return "ResSpell2" end }
            catalogCooldownInfo[9911] = { cooldownID = 9911, spellID = 8100, overrideSpellID = 8200, linkedSpellIDs = {} }
            nativeChildren = { resChild2 }
            firePlayerBarAura()
            assert(lastBarRefreshEntries[1].overrideSpellID == 8200, "precondition: 9911 cached 8200")
            -- Complete frame data (has linkedList, overrideSpellID, baseSpellID, name) bypasses catalog lookup!
            resChild2.cooldownInfo.linkedSpellIDs = { 8100 }
            resChild2.cooldownInfo.overrideSpellID = 8300
            resChild2.cooldownInfo.name = "CompleteBypass"
            catalogCooldownInfo[9911] = { cooldownID = 9911, spellID = 8100, linkedSpellIDs = {} }
            firePlayerBarAura()
            -- Return to original incomplete frame key -> must re-query catalog and resolve 8100, NOT resurrected 8200!
            resChild2.cooldownInfo.linkedSpellIDs = {}
            resChild2.cooldownInfo.overrideSpellID = nil
            resChild2.cooldownInfo.name = nil
            firePlayerBarAura()
            assert(lastBarRefreshEntries[1].overrideSpellID == nil and lastBarRefreshEntries[1].spellID == 8100,
                ("Astra R10 P1 #1b: complete frame data bypassing catalog must evict prior cached 8200 (got ov=%s sid=%s)"):format(
                    tostring(lastBarRefreshEntries[1].overrideSpellID), tostring(lastBarRefreshEntries[1].spellID)))

            --      (c) baseSnap cache key mutation + non-table catalog clear (Astra R10 coverage gaps):
            local resChild3 = makeNativeBarChild(9912, 6, true, true, nil)
            resChild3.cooldownInfo = { cooldownID = 9912, spellID = 8400, linkedSpellIDs = {} }
            catalogCooldownInfo[9912] = { cooldownID = 9912, spellID = 8400, name = "BaseOld" }
            nativeChildren = { resChild3 }
            firePlayerBarAura()
            assert(lastBarRefreshEntries[1].name == "BaseOld")
            -- Mutate spellID in-place (8400 -> 8401) + update catalog name -> baseSnap key mismatch must re-query!
            resChild3.cooldownInfo.spellID = 8401
            catalogCooldownInfo[9912] = { cooldownID = 9912, spellID = 8401, name = "BaseNew" }
            firePlayerBarAura()
            assert(lastBarRefreshEntries[1].name == "BaseNew",
                "Astra R10 coverage: baseSnap change must invalidate catalog cache and pick up BaseNew")
            -- Non-table catalog return (nil) followed by return to prior key must NOT resurrect BaseNew!
            resChild3.cooldownInfo.spellID = 8402
            catalogCooldownInfo[9912] = nil
            firePlayerBarAura()
            resChild3.cooldownInfo.spellID = 8401
            firePlayerBarAura()
            assert(lastBarRefreshEntries[1].name ~= "BaseNew",
                "Astra R10 coverage: nil catalog return must clear cache and never resurrect BaseNew")
            --      (d) R12 (Astra R11 P2 #2): Removing frame-provided name or linkedSpellIDs in place MUST
            --          invalidate the catalog cache (fieldMask mismatch) so stale/secret masked API fields are never resurrected!
            local maskChild = makeNativeBarChild(9913, 7, true, true, nil)
            maskChild.cooldownInfo = { cooldownID = 9913, spellID = 8500, name = "FrameName", linkedSpellIDs = { 8501 } }
            catalogCooldownInfo[9913] = {
                cooldownID = 9913, spellID = 8500, name = "StaleApiName",
                linkedSpellIDs = { makeSecret("maskedSecLink") },
            }
            nativeChildren = { maskChild }
            firePlayerBarAura()
            assert(lastBarRefreshEntries[1].name == "FrameName" and lastBarRefreshEntries[1].linkedSpellIDs[1] == 8501,
                "precondition: frame-provided name & linkedSpellIDs mask catalog fields during initial lookup")
            -- Now remove frame name in place & update catalog to fresh plain name -> fieldMask must miss cache & fetch FreshApiName!
            maskChild.cooldownInfo.name = nil
            catalogCooldownInfo[9913] = {
                cooldownID = 9913, spellID = 8500, name = "FreshApiName",
                linkedSpellIDs = { 8555 },
            }
            firePlayerBarAura()
            assert(lastBarRefreshEntries[1].name == "FreshApiName",
                "Astra R11 P2 #2: removing frame name in place must invalidate catalog cache and fetch FreshApiName (got "
                    .. tostring(lastBarRefreshEntries[1].name) .. ")")
            -- Now remove frame linkedSpellIDs in place -> fieldMask must miss cache & fetch fresh plain {8555}!
            maskChild.cooldownInfo.linkedSpellIDs = nil
            catalogCooldownInfo[9913] = {
                cooldownID = 9913, spellID = 8500, name = "FreshApiName",
                linkedSpellIDs = { 8577 },
            }
            firePlayerBarAura()
            assert(lastBarRefreshEntries[1].linkedSpellIDs and lastBarRefreshEntries[1].linkedSpellIDs[1] == 8577,
                "Astra R11 P2 #2: removing frame linkedSpellIDs in place must invalidate catalog cache and fetch {8577}")
            catalogCooldownInfo[9901], catalogCooldownInfo[9902], catalogCooldownInfo[9903] = nil, nil, nil
            catalogCooldownInfo[9910], catalogCooldownInfo[9911], catalogCooldownInfo[9912], catalogCooldownInfo[9913] = nil, nil, nil, nil
            for idx = 1, 40 do catalogCooldownInfo[9600 + idx] = nil end

            -- (4) R9 (Opus R8 #3): SyncTrackedBarSnapshot(false) early exits!
            --     (a) Header change (anchorOffsetX) returns before scanning ANY child (1 pool enum total = harvest only)!
            --     (b) Child 1 change breaks out before reading child 5 during snapshot probe!
            local tenKids = {}
            local kid5ShownReads = 0
            for idx = 1, 10 do
                local ch = makeNativeBarChild(9700 + idx, idx, true, true, nil)
                ch.cooldownInfo = { spellID = 7000 + idx, overrideSpellID = 7000 + idx, linkedSpellIDs = { 7000 + idx }, name = "Early" .. idx }
                if idx == 5 then
                    local orig5 = ch.IsShown
                    ch.IsShown = function(self) kid5ShownReads = kid5ShownReads + 1; return orig5(self) end
                end
                tenKids[idx] = ch
            end
            nativeChildren = tenKids
            trackedBarSettings.anchorTo = "essential"
            trackedBarSettings.anchorOffsetX = 0
            firePlayerBarAura() -- commit valid snapshot
            local enumBeforeHdr = nativeBarEnumCount
            trackedBarSettings.anchorOffsetX = 7
            firePlayerBarAura() -- header changed -> probe returns BEFORE EnumerateActive; only harvest scans (delta == 1)!
            assert((nativeBarEnumCount - enumBeforeHdr) == 1,
                "Opus R8 #3: header-only change in SyncTrackedBarSnapshot(false) must skip probe pool scan (enums="
                    .. (nativeBarEnumCount - enumBeforeHdr) .. ")")
            trackedBarSettings.anchorOffsetX = 0
            trackedBarSettings.anchorTo = "disabled"
            firePlayerBarAura()
            kid5ShownReads = 0
            tenKids[1].layoutIndex = 99 -- child 1 changes -> probe must break at child 1 (0 reads on child 5 in probe; 1 in harvest = 1 total!)
            firePlayerBarAura()
            assert(kid5ShownReads == 1,
                "Opus R8 #3: child 1 change in SyncTrackedBarSnapshot(false) must early-break before reading child 5 (reads="
                    .. kid5ShownReads .. ")")
            nativeChildren = { secDirectChild }
            querySpellInfoMap["ThrowProbeSpell"] = nil
        end

        -- (i) R7 (Astra R6 P1 #2): One-shot GetText failure during harvest MUST commit the unresolved harvested
        --     identity (NOT re-read resolved identity into snapshot!), so the next aura recovers and pairs 4343!
        local transientGetTextCalls = 0
        local transientChild = makeNativeBarChild(nil, 14, true, true, nil)
        transientChild.cooldownInfo = {}
        transientChild.Bar.Name = {
            GetText = function()
                transientGetTextCalls = transientGetTextCalls + 1
                if transientGetTextCalls == 1 then
                    error("one-shot GetText failure during harvest")
                end
                return "RecoveredTransientSpell"
            end,
        }
        nativeChildren = { transientChild }
        querySpellInfoMap["RecoveredTransientSpell"] = { spellID = 4343, name = "RecoveredTransientSpell" }
        -- Call LayoutBars directly so call #1 to GetText is the harvest inside LayoutBuffBars!
        ns.CDMBuffLayout.LayoutBars()
        assert(transientGetTextCalls == 1 and (#(lastBarRefreshEntries or {}) == 0),
            "one-shot GetText error during harvest produces unresolved render and commits without re-reading")
        local beforeTransientRecover = barRefreshCalls
        firePlayerBarAura()
        assert(barRefreshCalls == beforeTransientRecover + 1
            and lastBarRefreshEntries and lastBarRefreshEntries[1]
            and lastBarRefreshEntries[1].spellID == 4343,
            "next aura after one-shot harvest GetText failure must detect recovery and bind 4343")
        querySpellInfoMap["RecoveredTransientSpell"] = nil

        -- (j) R7 (Opus R6 M17 + spell-name cache): Late Sources.QuerySpellInfo(resolvedSpellID) invalidates
        --     snapshot and caches plain name so subsequent auras make 0 extra QuerySpellInfo(id) calls!
        local lateByIDChild = makeNativeBarChild(9305, 15, true, true, nil)
        lateByIDChild.cooldownInfo = { spellID = 666222 }
        nativeChildren = { lateByIDChild }
        querySpellInfoMap[666222] = nil
        firePlayerBarAura()
        local beforeLateByID = barRefreshCalls
        for _ = 1, 10 do firePlayerBarAura() end
        assert(barRefreshCalls == beforeLateByID, "unchanged nameless spellID skips refreshes")
        querySpellInfoMap[666222] = { name = "LateResolvedByID" }
        firePlayerBarAura()
        assert(barRefreshCalls == beforeLateByID + 1
            and lastBarRefreshEntries and lastBarRefreshEntries[1]
            and lastBarRefreshEntries[1].name == "LateResolvedByID",
            "late QuerySpellInfo(resolvedSpellID) must invalidate snapshot and populate name (M17)")
        local qCallsAfterResolve = querySpellInfoCalls[666222] or 0
        for _ = 1, 20 do firePlayerBarAura() end
        assert((querySpellInfoCalls[666222] or 0) == qCallsAfterResolve,
            "cached spellID->name must make 0 extra QuerySpellInfo(666222) calls across 20 unchanged auras")
        querySpellInfoMap[666222] = nil
    end
    pass("3.7 transient SetPoint retry, offset-only re-anchor, ownership changes, and unified harvest snapshot verified")
end

---------------------------------------------------------------------------
-- 4. hud_visibility.lua: park 10 Hz AuraDisplays & ActionBars detectors
---------------------------------------------------------------------------
print("=== 4. hud_visibility: park 10 Hz mouseover detectors when visible ===")
do
    local now = 0
    local inCombat = false
    local mounted = false
    local targetExists = false
    local editMode = false
    local layoutMode = false
    local auraAlpha = 0
    local auraFramesActive = true
    local activeTimers = {}
    local createdFrames = {}

    local function makeFrame()
        local f = {
            shown = true,
            alpha = 1,
            mouseOver = false,
            scripts = {},
            hooks = {},
        }
        function f:EnableMouse() end
        function f:Show() self.shown = true end
        function f:Hide() self.shown = false end
        function f:IsShown() return self.shown end
        function f:GetAlpha() return self.alpha end
        function f:SetAlpha(a) self.alpha = a end
        function f:IsMouseOver() return self.mouseOver end
        function f:RegisterEvent() end
        function f:RegisterUnitEvent() end
        function f:UnregisterEvent() end
        function f:SetScript(name, fn) self.scripts[name] = fn end
        function f:GetScript(name) return self.scripts[name] end
        function f:HookScript(name, fn)
            self.hooks[name] = self.hooks[name] or {}
            self.hooks[name][#self.hooks[name] + 1] = fn
        end
        createdFrames[#createdFrames + 1] = f
        return f
    end

    local auraHost = makeFrame()
    auraHost.alpha = 0
    local bar1 = makeFrame()
    bar1.alpha = 0

    local profile = {
        auraDisplays = {
            hudVisibility = {
                showAlways = false,
                showInCombat = true,
                showWhenTargetExists = false,
                showOnMouseover = true,
                hideWhenMounted = false,
                fadeDuration = 0.1,
                fadeOutAlpha = 0,
            },
        },
        actionBarsVisibility = {
            showAlways = false,
            showInCombat = true,
            showWhenTargetExists = false,
            showOnMouseover = true,
            hideWhenMounted = false,
            fadeDuration = 0.1,
            fadeOutAlpha = 0,
        },
        actionBars = {
            fade = { enabled = false },
            bars = {},
        },
    }

    local env = makeEnv({
        UIParent = makeFrame(),
        CreateFrame = function() return makeFrame() end,
        C_Timer = {
            After = noop,
            NewTimer = function(_, cb)
                local t = { cb = cb, cancelled = false }
                function t:Cancel() self.cancelled = true end
                activeTimers[#activeTimers + 1] = t
                return t
            end,
        },
        GetInstanceInfo = function() return nil, "none" end,
        GetTime = function() return now end,
        InCombatLockdown = function() return inCombat end,
        IsInGroup = function() return false end,
        IsInRaid = function() return false end,
        NUM_CHAT_WINDOWS = 0,
        UnitAffectingCombat = function() return inCombat end,
        UnitExists = function() return targetExists end,
        issecretvalue = isSecretSentinel,
        wipe = function(t) for k in pairs(t) do t[k] = nil end end,
    })

    local ns = makeSafeCallNS({
        Addon = { db = { profile = profile } },
        Helpers = {
            CreateStateTable = function() return {} end,
            GetCore = function() return nil end,
            IsEditModeActive = function() return editMode end,
            IsLayoutModeActive = function() return layoutMode end,
            IsPlayerFlying = function() return false end,
            IsPlayerInDungeonOrRaid = function() return false end,
            IsPlayerInVehicle = function() return false end,
            IsPlayerMounted = function() return mounted end,
            IsPlayerSkyriding = function() return false end,
        },
        QUI_AuraDisplays = {
            GetVisibilityAlpha = function() return auraAlpha end,
            GetVisibilityFrames = function() return auraFramesActive and { auraHost } or {} end,
            IsVisibilityFrameMouseOver = function() return auraHost.mouseOver end,
            SetVisibilityAlpha = function(a)
                auraAlpha = a
                auraHost:SetAlpha(a)
            end,
        },
        ActionBarsOwned = {
            containers = { bar1 = bar1 },
            SetBarAlpha = function(_, a) bar1:SetAlpha(a) end,
        },
    })

    loadInEnv("QUI_CDM/cdm/hud_visibility.lua", env, "QUI_CDM", ns)

    -- Install both detectors and drive initial visibility (hidden out of combat)
    local countBeforeAura = #createdFrames
    ns.RefreshAuraDisplaysVisibility()
    ns.RefreshAuraDisplaysMouseover()
    local auraDetector = assert(createdFrames[countBeforeAura + 1], "AuraDisplays detector created")
    assert(type(auraDetector.scripts.OnUpdate) == "function")
    assert(auraDetector.shown == true,
        "AuraDisplays detector must be active (shown) while hidden out of combat")

    local countBeforeAB = #createdFrames
    env.QUI_RefreshActionBarsVisibility()
    env.QUI_RefreshActionBarsMouseover()
    local abDetector = assert(createdFrames[countBeforeAB + 1], "ActionBars detector created")
    assert(type(abDetector.scripts.OnUpdate) == "function")
    assert(abDetector.shown == true,
        "ActionBars detector must be active (shown) while hidden out of combat")
    pass("4.1 both mouseover detectors are shown while elements are hidden out of combat")

    -- Helper to finish any active fadeFrame OnUpdate
    local function finishFades()
        now = now + 0.5
        for _, f in ipairs(createdFrames) do
            if f ~= auraDetector and f ~= abDetector and f.scripts.OnUpdate and f.shown then
                f.scripts.OnUpdate(f, 0.5)
            end
        end
    end

    -- 4.2 Entering combat with showInCombat=true MUST park BOTH 10 Hz detectors immediately!
    inCombat = true
    ns.RefreshAuraDisplaysVisibility()
    env.QUI_RefreshActionBarsVisibility()
    finishFades()
    assert(auraAlpha == 1 and bar1.alpha == 1, "combat must reveal AuraDisplays and ActionBars")
    assert(auraDetector.shown == false,
        "AuraDisplays 10 Hz detector MUST park (Hide) while forced visible in combat")
    assert(abDetector.shown == false,
        "ActionBars 10 Hz detector MUST park (Hide) while forced visible in combat")
    pass("4.2 entering combat immediately parks both 10 Hz mouseover detectors")

    -- 4.3 Leaving combat MUST immediately wake BOTH detectors on hide/fade-out!
    inCombat = false
    ns.RefreshAuraDisplaysVisibility()
    env.QUI_RefreshActionBarsVisibility()
    assert(auraDetector.shown == true,
        "AuraDisplays detector must wake immediately as fade-out begins after combat")
    assert(abDetector.shown == true,
        "ActionBars detector must wake immediately as fade-out begins after combat")
    finishFades()
    assert(auraAlpha == 0 and bar1.alpha == 0)
    assert(auraDetector.shown == true and abDetector.shown == true,
        "both detectors must stay shown once hidden")
    pass("4.3 leaving combat immediately wakes both mouseover detectors")

    -- 4.4 AuraDisplays hover out of combat keeps detector running until mouse leaves,
    --     AND entering combat while hovering STILL parks detector!
    auraHost.mouseOver = true
    auraDetector.scripts.OnUpdate(auraDetector, 0.1)
    finishFades()
    assert(auraAlpha == 1, "hovering AuraDisplays must reveal it")
    assert(auraDetector.shown == true,
        "AuraDisplays detector must stay shown while visible solely due to mouseOver")

    -- Entering combat while hovered parks the detector and clears mouseOver
    inCombat = true
    ns.RefreshAuraDisplaysVisibility()
    assert(auraDetector.shown == false,
        "entering combat while hovering AuraDisplays must park detector")
    inCombat = false
    auraHost.mouseOver = false
    ns.RefreshAuraDisplaysVisibility()
    finishFades()
    assert(auraAlpha == 0 and auraDetector.shown == true,
        "leaving combat after hover-in-combat must autohide and wake detector")

    -- Hover -> leave mouseover cycle out of combat
    auraHost.mouseOver = true
    auraDetector.scripts.OnUpdate(auraDetector, 0.1)
    finishFades()
    assert(auraAlpha == 1 and auraDetector.shown == true)
    auraHost.mouseOver = false
    auraDetector.scripts.OnUpdate(auraDetector, 0.1)
    finishFades()
    assert(auraAlpha == 0 and auraDetector.shown == true,
        "leaving AuraDisplays mouseover must autohide cleanly")

    -- Hover -> combat -> leave combat with cursor STILL over AuraDisplays -> stays alpha 1 (ZERO alpha dip! M25)
    auraHost.mouseOver = true
    auraDetector.scripts.OnUpdate(auraDetector, 0.1)
    finishFades()
    inCombat = true
    ns.RefreshAuraDisplaysVisibility()
    assert(auraDetector.shown == false)
    inCombat = false
    -- Spy on SetVisibilityAlpha while leaving combat with cursor still over auraHost!
    local minAlphaOnCombatExit = auraAlpha
    local origSetVisAlpha = ns.QUI_AuraDisplays.SetVisibilityAlpha
    ns.QUI_AuraDisplays.SetVisibilityAlpha = function(a)
        if a < minAlphaOnCombatExit then minAlphaOnCombatExit = a end
        return origSetVisAlpha(a)
    end
    ns.RefreshAuraDisplaysVisibility()
    finishFades()
    ns.QUI_AuraDisplays.SetVisibilityAlpha = origSetVisAlpha
    assert(auraAlpha == 1 and minAlphaOnCombatExit == 1 and auraDetector.shown == true,
        "leaving combat with cursor still over AuraDisplays must resample hover with zero alpha dip (M25, min="
            .. tostring(minAlphaOnCombatExit) .. ")")

    -- Hover -> mount (hideWhenMounted) -> move away -> dismount -> stays at alpha 0!
    profile.auraDisplays.hudVisibility.hideWhenMounted = true
    mounted = true
    ns.RefreshAuraDisplaysVisibility()
    finishFades()
    assert(auraAlpha == 0 and auraDetector.shown == false)
    auraHost.mouseOver = false
    mounted = false
    ns.RefreshAuraDisplaysVisibility()
    finishFades()
    assert(auraAlpha == 0 and auraDetector.shown == true,
        "dismounting after leaving hover while mounted must stay at alpha 0")
    profile.auraDisplays.hudVisibility.hideWhenMounted = false

    -- Hover -> empty frames -> move away -> restore frames -> stays hidden!
    auraHost.mouseOver = true
    auraDetector.scripts.OnUpdate(auraDetector, 0.1)
    finishFades()
    assert(auraAlpha == 1)
    auraFramesActive = false
    ns.RefreshAuraDisplaysVisibility()
    assert(auraDetector.shown == false)
    auraHost.mouseOver = false
    auraFramesActive = true
    ns.RefreshAuraDisplaysVisibility()
    finishFades()
    assert(auraAlpha == 0 and auraDetector.shown == true,
        "restoring AuraDisplay frames after moving away while empty must stay hidden")
    pass("4.4 AuraDisplays hover/leave, combat-end cursor keep, mount & empty-frames stale-hover fixes verified")

    -- 4.5 ActionBars hover parks 10 Hz detector (OnLeave handles leave), leaveTimer wakes it!
    bar1.mouseOver = true
    abDetector.scripts.OnUpdate(abDetector, 0.1)
    finishFades()
    assert(bar1.alpha == 1, "hovering ActionBar must reveal it")
    assert(abDetector.shown == false,
        "ActionBars 10 Hz detector must park while hovered (OnLeave hook owns leave)")

    -- Simulate OnLeave on bar1 + leaveTimer expiry -> hides bar1 & wakes detector!
    bar1.mouseOver = false
    for _, fn in ipairs(bar1.hooks.OnLeave or {}) do fn(bar1) end
    local leaveTimer = activeTimers[#activeTimers]
    assert(leaveTimer and not leaveTimer.cancelled, "OnLeave must schedule leaveTimer")
    leaveTimer.cb()
    assert(abDetector.shown == true,
        "ActionBars detector must wake immediately when leaveTimer begins hiding bars")
    finishFades()
    assert(bar1.alpha == 0 and abDetector.shown == true)
    pass("4.5 ActionBars detector parks while hovered and wakes immediately on leaveTimer hide")

    -- 4.6 ActionBars with per-bar mouseover fade enabled still parks detector when forced visible
    profile.actionBars.fade.enabled = true
    inCombat = true
    env.QUI_RefreshActionBarsVisibility()
    assert(abDetector.shown == false,
        "ActionBars detector must park when shown via IsActionBarMouseoverFadeEnabled branch")
    inCombat = false
    env.QUI_RefreshActionBarsVisibility()
    finishFades()
    assert(abDetector.shown == true,
        "ActionBars detector must wake when hidden after mouseover-fade combat exit")
    profile.actionBars.fade.enabled = false
    pass("4.6 ActionBars IsActionBarMouseoverFadeEnabled branch parks/wakes detector cleanly")

    -- 4.7 EditMode, LayoutMode, showAlways, hideWhenMounted, and empty auraFrames all park detectors
    editMode = true
    ns.RefreshAuraDisplaysVisibility()
    env.QUI_RefreshActionBarsVisibility()
    assert(auraDetector.shown == false and abDetector.shown == false,
        "EditMode must park both detectors")
    editMode = false
    ns.RefreshAuraDisplaysVisibility()
    env.QUI_RefreshActionBarsVisibility()
    finishFades()
    assert(auraDetector.shown == true and abDetector.shown == true,
        "exiting EditMode must wake both detectors")

    layoutMode = true
    ns.RefreshAuraDisplaysVisibility()
    env.QUI_RefreshActionBarsVisibility()
    assert(auraDetector.shown == false and abDetector.shown == false,
        "LayoutMode must park both detectors")
    layoutMode = false
    ns.RefreshAuraDisplaysVisibility()
    env.QUI_RefreshActionBarsVisibility()
    finishFades()
    assert(auraDetector.shown == true and abDetector.shown == true)

    profile.auraDisplays.hudVisibility.hideWhenMounted = true
    profile.actionBarsVisibility.hideWhenMounted = true
    mounted = true
    ns.RefreshAuraDisplaysVisibility()
    env.QUI_RefreshActionBarsVisibility()
    assert(auraDetector.shown == false and abDetector.shown == false,
        "location hide rules (where mouseover cannot override) must park both detectors")
    mounted = false
    ns.RefreshAuraDisplaysVisibility()
    env.QUI_RefreshActionBarsVisibility()
    assert(auraDetector.shown == true and abDetector.shown == true,
        "clearing location hide rule must wake both detectors")

    profile.auraDisplays.hudVisibility.showAlways = true
    profile.actionBarsVisibility.showAlways = true
    ns.RefreshAuraDisplaysVisibility()
    env.QUI_RefreshActionBarsVisibility()
    assert(auraDetector.shown == false and abDetector.shown == false,
        "showAlways=true must park both detectors")
    profile.auraDisplays.hudVisibility.showAlways = false
    profile.actionBarsVisibility.showAlways = false
    ns.RefreshAuraDisplaysVisibility()
    env.QUI_RefreshActionBarsVisibility()
    finishFades()
    assert(auraDetector.shown == true and abDetector.shown == true)

    -- Empty AuraDisplays frames parks AuraDisplays detector
    auraFramesActive = false
    ns.RefreshAuraDisplaysVisibility()
    assert(auraDetector.shown == false,
        "zero active AuraDisplay frames must park AuraDisplays detector")
    auraFramesActive = true
    ns.RefreshAuraDisplaysVisibility()
    assert(auraDetector.shown == true,
        "restoring AuraDisplay frames while hidden must wake AuraDisplays detector")
    pass("4.7 EditMode, LayoutMode, showAlways, location-hide, and empty-frames parking verified")

    -- 4.8 Combat idle simulation: 0 OnUpdate callbacks fired over 60 seconds of combat
    inCombat = true
    ns.RefreshAuraDisplaysVisibility()
    env.QUI_RefreshActionBarsVisibility()
    local firedInCombat = 0
    for _ = 1, 600 do -- 600 * 0.1s = 60s
        if auraDetector.shown then
            firedInCombat = firedInCombat + 1
            auraDetector.scripts.OnUpdate(auraDetector, 0.1)
        end
        if abDetector.shown then
            firedInCombat = firedInCombat + 1
            abDetector.scripts.OnUpdate(abDetector, 0.1)
        end
    end
    assert(firedInCombat == 0,
        "both 10 Hz detectors must fire 0 times during 60s combat (was 1200/min)")
    pass("4.8 60s combat simulation executes 0/1200 detector OnUpdate calls")

    -- 4.9 Live showAlways true -> false re-ensures detector scripts & Registry registers actionBarsVisibility
    do
        local liveProfile = {
            auraDisplays = {
                hudVisibility = { showAlways = true, showOnMouseover = true, fadeDuration = 0.1, fadeOutAlpha = 0 },
            },
            actionBarsVisibility = {
                showAlways = true, showOnMouseover = true, fadeDuration = 0.1, fadeOutAlpha = 0 },
            actionBars = { fade = { enabled = false }, bars = {} },
        }
        local liveFrames = {}
        local liveAuraHost = makeFrame()
        liveAuraHost.alpha = 1
        local liveBar = makeFrame()
        liveBar.alpha = 1
        local liveAuraAlpha = 1
        local regEntries = {}
        local liveEnv = makeEnv({
            UIParent = makeFrame(),
            CreateFrame = function()
                local f = makeFrame()
                liveFrames[#liveFrames + 1] = f
                return f
            end,
            C_Timer = { After = noop, NewTimer = function() return { Cancel = noop } end },
            GetInstanceInfo = function() return nil, "none" end,
            GetTime = function() return now end,
            InCombatLockdown = function() return false end,
            IsInGroup = function() return false end,
            IsInRaid = function() return false end,
            NUM_CHAT_WINDOWS = 0,
            UnitAffectingCombat = function() return false end,
            UnitExists = function() return false end,
            issecretvalue = isSecretSentinel,
            wipe = function(t) for k in pairs(t) do t[k] = nil end end,
        })
        local liveNS = makeSafeCallNS({
            Addon = { db = { profile = liveProfile } },
            Registry = {
                Register = function(_, name, def) regEntries[name] = def end,
            },
            Helpers = {
                CreateStateTable = function() return {} end,
                GetCore = function() return nil end,
                IsEditModeActive = function() return false end,
                IsLayoutModeActive = function() return false end,
                IsPlayerFlying = function() return false end,
                IsPlayerInDungeonOrRaid = function() return false end,
                IsPlayerInVehicle = function() return false end,
                IsPlayerMounted = function() return false end,
                IsPlayerSkyriding = function() return false end,
            },
            QUI_AuraDisplays = {
                GetVisibilityAlpha = function() return liveAuraAlpha end,
                GetVisibilityFrames = function() return { liveAuraHost } end,
                IsVisibilityFrameMouseOver = function() return liveAuraHost.mouseOver end,
                SetVisibilityAlpha = function(a) liveAuraAlpha = a; liveAuraHost:SetAlpha(a) end,
            },
            ActionBarsOwned = {
                containers = { bar1 = liveBar },
                SetBarAlpha = function(_, a) liveBar:SetAlpha(a) end,
            },
        })
        loadInEnv("QUI_CDM/cdm/hud_visibility.lua", liveEnv, "QUI_CDM", liveNS)
        assert(regEntries.actionBarsVisibility ~= nil,
            "actionBarsVisibility must be registered in ns.Registry for profile refresh")
        -- Initialize with showAlways=true (initial Setup skips creating detector OnUpdate!)
        liveNS.RefreshAuraDisplaysMouseover()
        liveEnv.QUI_RefreshActionBarsMouseover()
        local beforeUncheck = #liveFrames
        -- Uncheck showAlways live and call normal visibility refresh callbacks; finish fades so fadeFrames drop OnUpdate
        liveProfile.auraDisplays.hudVisibility.showAlways = false
        liveProfile.actionBarsVisibility.showAlways = false
        liveNS.RefreshAuraDisplaysVisibility()
        liveEnv.QUI_RefreshActionBarsVisibility()
        now = now + 0.5
        for i = beforeUncheck + 1, #liveFrames do
            local f = liveFrames[i]
            if type(f.scripts.OnUpdate) == "function" then
                f.scripts.OnUpdate(f, 0.5)
            end
        end
        -- Only mouseover detectors keep OnUpdate after fade completes; drive mouseover to verify BOTH are real detectors!
        local liveDetectors = {}
        for i = beforeUncheck + 1, #liveFrames do
            local f = liveFrames[i]
            if type(f.scripts.OnUpdate) == "function" and f.shown then
                liveDetectors[#liveDetectors + 1] = f
            end
        end
        assert(#liveDetectors == 2,
            "unchecking showAlways live must re-ensure exactly 2 mouseover detectors (excluding fade frames; got "
                .. #liveDetectors .. ")")
        liveAuraHost.mouseOver = true
        liveBar.mouseOver = true
        for _, det in ipairs(liveDetectors) do det.scripts.OnUpdate(det, 0.1) end
        now = now + 0.5
        for i = beforeUncheck + 1, #liveFrames do
            local f = liveFrames[i]
            if type(f.scripts.OnUpdate) == "function" then f.scripts.OnUpdate(f, 0.5) end
        end
        assert(liveAuraAlpha == 1 and liveBar.alpha == 1,
            "both live re-ensured detectors must actively reveal AuraDisplays and ActionBars on mouseover")
    end
    pass("4.9 live showAlways uncheck re-ensures mouseover detector scripts & Registry coverage")
end

print(("PASS: perf_15_cdm_runtime_test (%d checks passed)"):format(passed))
