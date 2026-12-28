-- tools/perf_tests/perf_10_pollers_test.lua
-- Behavioral regression tests for Perf Optimization #10:
--   Park Always-On OnUpdate / NewTicker Pollers & Gate Unfiltered UNIT_* Events
--
-- Run: luajit tools/perf_tests/perf_10_pollers_test.lua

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

local function loadInEnv(path, env, addonName, ns)
    if not ns.CombatQueue then
        ns.testCombatQueue = dofile("tools/_combat_queue.lua")(ns, { env = env, createFrame = false })
    end
    local chunk = assert(loadfile(path))
    setfenv(chunk, env)
    return chunk(addonName, ns)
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
        L = setmetatable({}, { __index = function(_, k) return k end }),
    }
    if extra then
        for k, v in pairs(extra) do ns[k] = v end
    end
    if ns.Helpers then
        ns.Helpers.CanAccessFrame = function(frame) return frame ~= nil end
    end
    return ns
end

local function noop() end

local function makeBaseFrame(name, parent, opts)
    local f = {
        name = name,
        parent = parent,
        shown = not (opts and opts.hidden),
        alpha = 1,
        scripts = {},
        hooks = {},
        events = {},
        unitEvents = {},
        children = {},
        points = {},
    }
    function f:GetName() return self.name end
    function f:GetParent() return self.parent end
    function f:SetParent(p) self.parent = p end
    function f:IsForbidden() return false end
    function f:IsProtected() return self.protected or false end
    function f:IsShown() return self.shown end
    function f:IsVisible() return self.shown end
    local function notifyShownChildren(frame, scriptName)
        for _, child in ipairs(frame.children) do
            if child.shown then
                if child.scripts[scriptName] then
                    child.scripts[scriptName](child)
                end
                notifyShownChildren(child, scriptName)
            end
        end
    end
    function f:Show()
        local was = self.shown
        self.shown = true
        if not was then
            if self.scripts.OnShow then self.scripts.OnShow(self) end
            if self.hooks.OnShow then self.hooks.OnShow(self) end
            notifyShownChildren(self, "OnShow")
        end
    end
    function f:Hide()
        local was = self.shown
        self.shown = false
        if was then
            if self.scripts.OnHide then self.scripts.OnHide(self) end
            if self.hooks.OnHide then self.hooks.OnHide(self) end
            notifyShownChildren(self, "OnHide")
        end
    end
    function f:SetShown(v)
        if v then self:Show() else self:Hide() end
    end
    function f:SetScript(ev, fn) self.scripts[ev] = fn end
    function f:GetScript(ev) return self.scripts[ev] end
    function f:HookScript(ev, fn)
        local prev = self.hooks[ev]
        self.hooks[ev] = function(...)
            if prev then prev(...) end
            fn(...)
        end
    end
    function f:RegisterEvent(ev) self.events[ev] = true end
    function f:UnregisterEvent(ev)
        self.events[ev] = nil
        self.unitEvents[ev] = nil
    end
    function f:RegisterUnitEvent(ev, u1, u2)
        self.unitEvents[ev] = { u1, u2 }
    end
    function f:UnregisterAllEvents()
        self.events = {}
        self.unitEvents = {}
    end
    function f:SetAlpha(a) self.alpha = a end
    function f:GetAlpha() return self.alpha end
    function f:SetSize(w, h) self.width, self.height = w, h end
    function f:SetWidth(w) self.width = w end
    function f:SetHeight(h) self.height = h end
    function f:GetWidth() return self.width or 200 end
    function f:GetHeight() return self.height or 100 end
    function f:GetSize() return self:GetWidth(), self:GetHeight() end
    function f:GetScale() return self.scale or 1 end
    function f:SetScale(s) self.scale = s end
    function f:GetEffectiveScale() return 1 end
    function f:GetFrameStrata() return self.strata or "MEDIUM" end
    function f:SetFrameStrata(s) self.strata = s end
    function f:GetFrameLevel() return self.level or 1 end
    function f:SetFrameLevel(l) self.level = l end
    function f:SetFixedFrameStrata() end
    function f:SetFixedFrameLevel() end
    function f:SetAllPoints() end
    function f:ClearAllPoints() self.points = {} end
    function f:SetPoint(...) self.points[#self.points + 1] = { ... } end
    function f:GetPoint(i)
        local p = self.points[i or 1]
        if not p then return nil end
        return p[1], p[2], p[3], p[4], p[5]
    end
    function f:GetNumPoints() return #self.points end
    function f:EnableMouse() end
    function f:EnableMouseWheel() end
    function f:RegisterForClicks() end
    function f:RegisterForDrag() end
    function f:SetClampedToScreen() end
    function f:SetMovable() end
    function f:SetPropagateMouseMotion() end
    function f:SetPropagateMouseClicks() end
    function f:IsMouseOver() return false end
    function f:IsMovable() return false end
    function f:IsClampedToScreen() return false end
    function f:IsMouseEnabled() return false end
    function f:IsMouseWheelEnabled() return false end
    function f:IsUserPlaced() return false end
    function f:GetNumChildren() return #self.children end
    function f:GetChildren() return unpack(self.children) end
    function f:Raise() end
    function f:CreateMaskTexture()
        local m = setmetatable({}, { __index = function() return noop end })
        return m
    end
    function f:CreateTexture()
        local t = setmetatable({ color = nil }, { __index = function() return noop end })
        function t:SetAllPoints() end
        function t:SetPoint() end
        function t:SetSize() end
        function t:SetColorTexture(r, g, b, a) self.color = { r, g, b, a } end
        return t
    end
    function f:CreateFontString()
        local fs = setmetatable({ text = nil, formatCalls = 0, setTextCalls = 0, font = "Fonts\\FRIZQT__.TTF" }, {
            __index = function() return noop end,
        })
        function fs:SetAllPoints() end
        function fs:SetPoint() end
        function fs:SetJustifyH() end
        function fs:SetTextColor() end
        function fs:SetFont(p) self.font = p end
        function fs:GetFont() return self.font, 12, "" end
        function fs:GetUnboundedStringWidth() return 40 end
        function fs:SetText(s)
            self.setTextCalls = self.setTextCalls + 1
            self.text = s
        end
        function fs:SetFormattedText(fmt, ...)
            self.formatCalls = self.formatCalls + 1
            self.text = string.format(fmt, ...)
        end
        return fs
    end
    function f:SetMinMaxValues(lo, hi) self.minVal, self.maxVal = lo, hi end
    function f:SetValue(v) self.val = v; self.setValueCalls = (self.setValueCalls or 0) + 1 end
    function f:SetStatusBarColor() end
    setmetatable(f, { __index = function(_, k)
        if type(k) == "string" and k:match("^[A-Z]") then return noop end
        return nil
    end })
    if parent and parent.children then
        parent.children[#parent.children + 1] = f
    end
    return f
end

local function makeTimerTracker()
    local handles = {}
    local afterQueue = {}
    local api = {
        NewTicker = function(interval, cb)
            local h = { kind = "ticker", interval = interval, cb = cb, canceled = false }
            function h:Cancel() self.canceled = true end
            handles[#handles + 1] = h
            return h
        end,
        NewTimer = function(interval, cb)
            local h = { kind = "timer", interval = interval, cb = cb, canceled = false }
            function h:Cancel() self.canceled = true end
            handles[#handles + 1] = h
            return h
        end,
        After = function(delay, cb)
            afterQueue[#afterQueue + 1] = { delay = delay, cb = cb }
        end,
    }
    local function liveTickers()
        local out = {}
        for _, h in ipairs(handles) do
            if h.kind == "ticker" and not h.canceled then out[#out + 1] = h end
        end
        return out
    end
    local function liveTimers()
        local out = {}
        for _, h in ipairs(handles) do
            if h.kind == "timer" and not h.canceled then out[#out + 1] = h end
        end
        return out
    end
    local function flushTimers()
        local list = liveTimers()
        for _, h in ipairs(list) do
            h.canceled = true
            h.cb()
        end
    end
    local function flushAfter()
        local q = afterQueue
        afterQueue = {}
        for _, item in ipairs(q) do item.cb() end
    end
    return api, handles, liveTickers, afterQueue, flushAfter, liveTimers, flushTimers
end

--------------------------------------------------------------------------------
-- 1. tooltip.lua: gtSpellIDWatcher parks when GameTooltip is hidden or disabled
--------------------------------------------------------------------------------
do
    local created = {}
    local uiParent = makeBaseFrame("UIParent")
    local worldFrame = makeBaseFrame("WorldFrame")
    local gameTooltip = makeBaseFrame("GameTooltip", uiParent, { hidden = true })
    gameTooltip.owner = uiParent
    function gameTooltip:GetOwner() return self.owner end
    function gameTooltip:SetOwner(o) self.owner = o end
    function gameTooltip:GetUnit() return nil, self.unit end

    local settings = { enabled = true, hideDelay = 0.2, visibility = {} }
    local env = makeEnv({
        UIParent = uiParent,
        WorldFrame = worldFrame,
        GameTooltip = gameTooltip,
        CreateFrame = function(_, name, parent)
            local f = makeBaseFrame(name, parent)
            created[#created + 1] = f
            return f
        end,
        GetTime = function() return 0 end,
        GetMouseFoci = function() return { worldFrame } end,
        GetCursorPosition = function() return 0, 0 end,
        InCombatLockdown = function() return false end,
        IsShiftKeyDown = function() return false end,
        IsControlKeyDown = function() return false end,
        IsAltKeyDown = function() return false end,
        UnitExists = function() return false end,
        UnitGUID = function() return nil end,
        UnitIsPlayer = function() return false end,
        UnitClass = function() return "Warrior", "WARRIOR" end,
        RAID_CLASS_COLORS = { WARRIOR = { r = 1, g = 1, b = 1 } },
        GetActionInfo = function() return nil end,
        SetCVar = function() end,
        hooksecurefunc = function() end,
        wipe = function(t) for k in pairs(t) do t[k] = nil end end,
        issecretvalue = function() return false end,
        TooltipDataProcessor = { AddTooltipPostCall = function() end },
        Enum = { TooltipDataType = { Unit = 1, Spell = 2, Item = 3, UnitAura = 4, Aura = 4 } },
    })

    local ns = makeSafeCallNS({
        Helpers = {
            CreateStateTable = function() return setmetatable({}, { __mode = "k" }) end,
            GetCore = function() return { uiscale = 1 } end,
            GetModuleDB = function() return settings end,
            IsSecretValue = function() return false end,
            HasTaintedWidgetContainer = function() return false end,
            SafeToNumber = function(v, fb) return tonumber(v) or fb end,
            SafeCompare = function(a, b) return a == b end,
        },
    })

    loadInEnv("modules/qol/tooltip_provider.lua", env, "QUI", ns)
    loadInEnv("modules/qol/tooltip.lua", env, "QUI", ns)
    ns.TooltipProvider:InitializeEngine()

    local watcher
    for _, f in ipairs(created) do
        if f.scripts.OnUpdate then watcher = f end
    end
    assert(watcher, "tooltip watcher frame should exist")
    assert(not gameTooltip.hooks.OnShow and not gameTooltip.hooks.OnHide and not gameTooltip.hooks.OnUpdate,
        "tooltip watcher must NOT HookScript GameTooltip (taint safety)")
    assert(not watcher:IsShown(), "gtSpellIDWatcher must start hidden when GameTooltip is hidden")

    gameTooltip:Show()
    assert(watcher:IsShown(), "gtSpellIDWatcher must wake when GameTooltip shows")

    gameTooltip:Hide()
    assert(not watcher:IsShown(), "gtSpellIDWatcher must park when GameTooltip hides")

    settings.enabled = false
    gameTooltip:Show()
    assert(not watcher:IsShown(), "gtSpellIDWatcher must stay parked while tooltip module is disabled")

    settings.enabled = true
    ns.QUI_RefreshTooltips()
    assert(watcher:IsShown(), "gtSpellIDWatcher must wake on Refresh when enabled while GameTooltip is shown")

    settings.enabled = false
    ns.QUI_RefreshTooltips()
    assert(not watcher:IsShown(), "gtSpellIDWatcher must park on Refresh when disabled")
    pass("tooltip.lua: gtSpellIDWatcher parks/wakes taint-free without GameTooltip:HookScript")
end

--------------------------------------------------------------------------------
-- 2. blizzard_mover.lua: secureFrame watchers park when disabled, closed, or settled
--------------------------------------------------------------------------------
do
    local created = {}
    local uiParent = makeBaseFrame("UIParent")
    local mailFrame = makeBaseFrame("MailFrame", uiParent, { hidden = true })
    mailFrame.protected = true
    local mapFrame = makeBaseFrame("WorldMapFrame", uiParent, { hidden = true })
    mapFrame.protected = true

    local profile = {
        blizzardMover = {
            enabled = true,
            requireModifier = true,
            modifier = "SHIFT",
            scaleEnabled = false,
            positionPersistence = "reset",
            frames = {
                MailFrame = { enabled = true, point = "LEFT", x = 100, y = 50 },
                WorldMapFrame = { enabled = true, point = "CENTER", x = 20, y = 10 },
            },
        },
    }

    local deferredNext = {}
    local function flushNextFrame()
        local list = deferredNext
        deferredNext = {}
        for _, fn in ipairs(list) do fn() end
    end
    local mailShownProbes = 0
    local origMailIsShown = mailFrame.IsShown
    local mailIsShownUnreadable = false
    function mailFrame:IsShown()
        mailShownProbes = mailShownProbes + 1
        if mailIsShownUnreadable then error("unreadable IsShown") end
        return origMailIsShown(self)
    end
    local mapSetPointCalls = 0
    local origMapSetPoint = mapFrame.SetPoint
    function mapFrame:SetPoint(...)
        mapSetPointCalls = mapSetPointCalls + 1
        return origMapSetPoint(self, ...)
    end

    local env = makeEnv({
        UIParent = uiParent,
        MailFrame = mailFrame,
        WorldMapFrame = mapFrame,
        CreateFrame = function(_, name, parent)
            local f = makeBaseFrame(name, parent)
            function f:Execute() end
            function f:SetFrameRef() end
            function f:SetAttribute() end
            created[#created + 1] = f
            return f
        end,
        hooksecurefunc = function() end,
        RunNextFrame = function(fn) deferredNext[#deferredNext + 1] = fn end,
        GetMouseFoci = function() return {} end,
        InCombatLockdown = function() return false end,
        IsShiftKeyDown = function() return false end,
        IsControlKeyDown = function() return false end,
        IsAltKeyDown = function() return false end,
        C_AddOns = { IsAddOnLoaded = function() return true end },
        issecretvalue = function() return false end,
    })

    local ns = makeSafeCallNS({
        Helpers = {
            GetProfile = function() return profile end,
            FrameMutationRestricted = function() return false end,
        },
    })

    loadInEnv("modules/qol/blizzard_mover.lua", env, "QUI", ns)
    local mover = ns.QUI_BlizzardMover
    mover.functions.InitDB()
    mover.functions.RegisterFrame({
        id = "MailFrame", label = "Mail", group = "vendors", names = { "MailFrame" },
        defaultEnabled = true, secureFrame = true, reassertOnDrift = true,
    })
    mover.functions.RegisterFrame({
        id = "WorldMapFrame", label = "World Map", group = "world", names = { "WorldMapFrame" },
        defaultEnabled = true, secureFrame = true,
    })

    local function findCoordinators()
        local list = {}
        for _, f in ipairs(created) do
            if f.scripts.OnUpdate then list[#list + 1] = f end
        end
        return list
    end

    assert(#findCoordinators() == 0, "no secure coordinator OnUpdate should exist while all panels are closed")
    assert(not mailFrame.hooks.OnShow and not mapFrame.hooks.OnShow,
        "secure roots must not be HookScript'd")

    -- WorldMapFrame (non-drift): Show() does NOT mutate layout synchronously; wakes 1 shared coordinator,
    -- burns 5 ticks, then parks even while open.
    mapSetPointCalls = 0
    mapFrame:Show()
    assert(mapSetPointCalls == 0, "sentinel OnShow must NOT mutate layout synchronously inside ShowUIPanel")
    local coords = findCoordinators()
    assert(#coords == 1, "expected 1 shared secure coordinator, got " .. #coords)
    local coord = coords[1]
    assert(coord:IsShown(), "shared coordinator wakes during post-show burst")
    for _ = 1, 5 do coord.scripts.OnUpdate(coord, 0.016) end
    assert(mapSetPointCalls > 0, "async coordinator ticks must apply/reassert WorldMapFrame layout")
    assert(not coord:IsShown(), "non-drift secure panel must park coordinator once reassert burst ends")
    mapFrame:Hide()
    flushNextFrame()

    -- MailFrame (reassertOnDrift): shares the SAME single coordinator, throttles IsShown probes to <=20Hz!
    mailFrame:Show()
    assert(#findCoordinators() == 1, "MailFrame must reuse the single shared coordinator")
    assert(coord:IsShown(), "shared coordinator stays active while MailFrame is open")
    for _ = 1, 5 do coord.scripts.OnUpdate(coord, 0.016) end
    assert(coord:IsShown(), "coordinator stays active for MailFrame drift monitoring")

    -- 120 frames at 120 FPS (1.0s): steady-state throttling must probe IsShown <= 21 times (not 120!).
    mailShownProbes = 0
    for _ = 1, 120 do coord.scripts.OnUpdate(coord, 1 / 120) end
    assert(mailShownProbes <= 21 and mailShownProbes >= 15,
        "open MailFrame at 120 FPS must throttle IsShown probes to <=20/s, got " .. mailShownProbes)

    -- Alt+Z ancestor hide drops coordinator to low-rate (<=4Hz) probe; Alt+Z restore resumes drift monitoring!
    uiParent:Hide()
    mailShownProbes = 0
    for _ = 1, 120 do coord.scripts.OnUpdate(coord, 1 / 120) end
    assert(mailShownProbes <= 5,
        "Alt+Z ancestor hide must throttle IsShown probes to <=4Hz, got " .. mailShownProbes)
    uiParent:Show()
    assert(coord:IsShown(), "Alt+Z ancestor show must wake secure coordinator")
    for _ = 1, 5 do coord.scripts.OnUpdate(coord, 0.016) end
    assert(coord:IsShown(), "Alt+Z restore must resume MailFrame drift monitoring")

    -- Unreadable IsShown during show retries cleanly on next tick.
    mailFrame:Hide()
    flushNextFrame()
    assert(not coord:IsShown(), "coordinator parks when MailFrame closes")
    mailIsShownUnreadable = true
    mailFrame:Show()
    coord.scripts.OnUpdate(coord, 0.016)
    assert(coord:IsShown(), "unreadable IsShown must keep coordinator retrying")
    mailIsShownUnreadable = false
    for _ = 1, 5 do coord.scripts.OnUpdate(coord, 0.016) end
    assert(coord:IsShown(), "readable IsShown recovery completes show and resumes drift monitoring")

    -- Disabling mover parks coordinator immediately.
    profile.blizzardMover.enabled = false
    mover.functions.ApplyAll()
    assert(not coord:IsShown(), "shared coordinator must park when mover is disabled")
    pass("blizzard_mover.lua: single shared coordinator, <=20Hz drift probe, async show/hide, Alt+Z safe")
end

--------------------------------------------------------------------------------
-- 3. unitframe_blizzard.lua: castbarHideWatcher parks cleanly (OOC, combat, late)
--------------------------------------------------------------------------------
do
    local timers, _, _, _, flushAfter = makeTimerTracker()
    local inCombat = false
    local created = {}
    local uiParent = makeBaseFrame("UIParent")
    local castbar = makeBaseFrame("PlayerCastingBarFrame", uiParent)
    castbar.Icon = makeBaseFrame("Icon", castbar)
    function castbar:SetUnit(u) self.unit = u end

    local env = makeEnv({
        UIParent = uiParent,
        PlayerCastingBarFrame = castbar,
        CreateFrame = function(_, name, parent)
            local f = makeBaseFrame(name, parent)
            created[#created + 1] = f
            return f
        end,
        InCombatLockdown = function() return inCombat end,
        C_Timer = timers,
        hooksecurefunc = function() end,
        issecretvalue = function() return false end,
    })

    local db = { player = { enabled = true, castbar = { enabled = true } } }
    local ns = makeSafeCallNS({
        QUI_UnitFrames = {},
        Helpers = {
            CreateDBGetter = function() return function() return db end end,
            CreateStateTable = function() return {} end,
            DeferredHideOnShow = function() end,
            IsEditModeActive = function() return false end,
        },
    })

    loadInEnv("QUI_UnitFrames/unitframes/unitframe_blizzard.lua", env, "QUI", ns)
    ns.QUI_UnitFrames:HideBlizzardCastbars()
    assert(#created == 1, "expected 1 castbar watcher frame")
    local watcher = created[1]
    assert(not castbar:IsShown(), "castbar should be suppressed immediately")
    assert(not watcher:IsShown(), "castbarHideWatcher must park immediately after hooked suppression")

    -- Re-show in combat: watcher stays parked (0 OnUpdate in combat), suppresses on PLAYER_REGEN_ENABLED.
    inCombat = true
    castbar:Show()
    flushAfter()
    assert(not watcher:IsShown(), "castbarHideWatcher must not spin OnUpdate during combat")
    assert(castbar:IsShown(), "castbar cannot be hidden during combat")
    inCombat = false
    ns.testCombatQueue.CombatEnd()
    assert(not ns.testCombatQueue.Ticking(), "PLAYER_REGEN_ENABLED itself must requeue the suppression")
    flushAfter()
    assert(not castbar:IsShown(), "deferred combat suppression must hide castbar after PLAYER_REGEN_ENABLED")
    assert(not watcher:IsShown(), "castbarHideWatcher stays parked after post-combat suppression")

    -- Late-created PlayerCastingBarFrame: parks once it appears and hooks.
    local createdLate = {}
    local envLate = makeEnv({
        UIParent = uiParent,
        PlayerCastingBarFrame = nil,
        CreateFrame = function(_, name, parent)
            local f = makeBaseFrame(name, parent)
            createdLate[#createdLate + 1] = f
            return f
        end,
        InCombatLockdown = function() return false end,
        C_Timer = timers,
        hooksecurefunc = function() end,
        issecretvalue = function() return false end,
    })
    local nsLate = makeSafeCallNS({
        QUI_UnitFrames = {},
        Helpers = {
            CreateDBGetter = function() return function() return db end end,
            CreateStateTable = function() return {} end,
            DeferredHideOnShow = function() end,
            IsEditModeActive = function() return false end,
        },
    })
    loadInEnv("QUI_UnitFrames/unitframes/unitframe_blizzard.lua", envLate, "QUI", nsLate)
    nsLate.QUI_UnitFrames:HideBlizzardCastbars()
    local lateWatcher = createdLate[1]
    assert(lateWatcher:IsShown(), "watcher waits until PlayerCastingBarFrame appears")
    local lateBar = makeBaseFrame("PlayerCastingBarFrame", uiParent)
    lateBar.Icon = makeBaseFrame("Icon", lateBar)
    function lateBar:SetUnit(u) self.unit = u end
    envLate.PlayerCastingBarFrame = lateBar
    lateWatcher.scripts.OnUpdate(lateWatcher, 0.1)
    flushAfter()
    assert(not lateBar:IsShown(), "late-appearing castbar should be suppressed")
    assert(not lateWatcher:IsShown(), "castbarHideWatcher must park once late castbar is hooked and hidden")
    pass("unitframe_blizzard.lua: castbarHideWatcher parks after hook, in combat, and on late creation")
end

--------------------------------------------------------------------------------
-- 4. death_alert.lua: UNIT_HEALTH/UNIT_FLAGS gated on enabled + grouped
--------------------------------------------------------------------------------
do
    local created = {}
    local inGroup, inRaid = false, false
    local existing = {}
    local settings = { deathAlert = { enabled = false, instanceOnly = false } }

    local env = makeEnv({
        UIParent = makeBaseFrame("UIParent"),
        CreateFrame = function(_, name, parent)
            local f = makeBaseFrame(name, parent)
            created[#created + 1] = f
            return f
        end,
        IsInGroup = function() return inGroup end,
        IsInRaid = function() return inRaid end,
        GetNumGroupMembers = function() return 4 end,
        UnitExists = function(u) return existing[u] == true end,
        UnitIsDeadOrGhost = function() return false end,
        UnitIsFeignDeath = function() return false end,
        wipe = function(t) for k in pairs(t) do t[k] = nil end end,
        GetTime = function() return 0 end,
    })
    local ns = makeSafeCallNS({
        Helpers = {
            CreateDBGetter = function() return function() return settings end end,
            IsSecretValue = function() return false end,
            SafeValue = function(v) return v end,
        },
        Utils = { IsInInstancedContent = function() return false end },
    })

    loadInEnv("modules/qol/death_alert.lua", env, "QUI", ns)
    local mainFrame = created[1]

    local function countUnitEvents()
        local globalCount, unitTokens = 0, {}
        for _, f in ipairs(created) do
            if f.events.UNIT_HEALTH or f.events.UNIT_FLAGS then globalCount = globalCount + 1 end
            for ev, units in pairs(f.unitEvents) do
                if ev == "UNIT_HEALTH" or ev == "UNIT_FLAGS" then
                    assert(units[1] ~= nil, "unit event must carry at least 1 unit")
                    for i = 1, 2 do
                        if units[i] then unitTokens[units[i]] = true end
                    end
                end
            end
        end
        local n = 0
        for _ in pairs(unitTokens) do n = n + 1 end
        return globalCount, n, unitTokens
    end

    local g0, u0 = countUnitEvents()
    assert(g0 == 0 and u0 == 0, "death_alert must not register UNIT_HEALTH/UNIT_FLAGS at file load")

    -- Disabled even in group -> 0 registrations.
    inGroup = true
    existing = { party1 = true, party2 = true, party3 = true, party4 = true }
    mainFrame.scripts.OnEvent(mainFrame, "GROUP_ROSTER_UPDATE")
    local g1, u1 = countUnitEvents()
    assert(g1 == 0 and u1 == 0, "disabled death_alert must have 0 UNIT_* registrations")

    -- Enabled while solo -> 0 registrations.
    settings.deathAlert.enabled = true
    inGroup = false
    ns.RefreshDeathAlert()
    local g2, u2 = countUnitEvents()
    assert(g2 == 0 and u2 == 0, "solo death_alert must have 0 UNIT_* registrations")

    -- Enabled in party -> unit-scoped only on party1..party4, 0 global registrations.
    inGroup = true
    mainFrame.scripts.OnEvent(mainFrame, "GROUP_ROSTER_UPDATE")
    local g3, u3, tokens = countUnitEvents()
    assert(g3 == 0 and u3 == 4 and tokens.party1 and tokens.party4,
        "grouped death_alert must register unit-scoped events for party1..party4 only")

    -- Disband -> 0 registrations.
    inGroup = false
    mainFrame.scripts.OnEvent(mainFrame, "GROUP_ROSTER_UPDATE")
    local g4, u4 = countUnitEvents()
    assert(g4 == 0 and u4 == 0, "leaving group must unregister all death_alert UNIT_* events")
    pass("death_alert.lua: UNIT_HEALTH/UNIT_FLAGS strictly gated on enabled + grouped (unit-scoped)")
end

--------------------------------------------------------------------------------
-- 5. healer_mana.lua: unit-scoped RegisterUnitEvent for tracked healers only (<=2/frame)
--------------------------------------------------------------------------------
do
    local created = {}
    local inGroup, inRaid, inInstance, inCombat = false, false, true, false
    local roles = {}
    local settings = { healerMana = { enabled = false, instanceOnly = true } }
    local powerReads = 0

    local env = makeEnv({
        UIParent = makeBaseFrame("UIParent"),
        CreateFrame = function(_, name, parent)
            local f = makeBaseFrame(name, parent)
            created[#created + 1] = f
            return f
        end,
        IsInGroup = function() return inGroup end,
        IsInRaid = function() return inRaid end,
        IsInInstance = function() return inInstance end,
        InCombatLockdown = function() return inCombat end,
        GetNumGroupMembers = function() return 20 end,
        UnitExists = function(u) return roles[u] ~= nil end,
        UnitGroupRolesAssigned = function(u) return roles[u] or "NONE" end,
        UnitName = function(u) return u end,
        UnitClass = function() return "Priest", "PRIEST" end,
        UnitPower = function() powerReads = powerReads + 1; return 80 end,
        UnitPowerMax = function() return 100 end,
        RAID_CLASS_COLORS = { PRIEST = { r = 1, g = 1, b = 1 } },
        wipe = function(t) for k in pairs(t) do t[k] = nil end end,
    })
    local ns = makeSafeCallNS({
        Helpers = {
            CreateDBGetter = function() return function() return settings end end,
            IsSecretValue = function() return false end,
            ApplyBarStyle = function() end,
        },
    })

    loadInEnv("modules/qol/healer_mana.lua", env, "QUI", ns)
    local mainFrame = created[1]

    local function inspectPowerRegistrations()
        local globalCount, frameCount, unitSet = 0, 0, {}
        for _, f in ipairs(created) do
            if f.events.UNIT_POWER_UPDATE or f.events.UNIT_MAXPOWER then
                globalCount = globalCount + 1
            end
            if f.unitEvents.UNIT_POWER_UPDATE then
                frameCount = frameCount + 1
                local u = f.unitEvents.UNIT_POWER_UPDATE
                assert(u[1] ~= nil, "unit event frame must have a unit")
                if u[1] then unitSet[u[1]] = true end
                if u[2] then unitSet[u[2]] = true end
            end
        end
        local n = 0
        for _ in pairs(unitSet) do n = n + 1 end
        return globalCount, frameCount, n, unitSet
    end

    local g0, fc0, u0 = inspectPowerRegistrations()
    assert(g0 == 0 and fc0 == 0 and u0 == 0, "healer_mana must register 0 UNIT_POWER_* at load")

    -- Enabled in 20-man raid with 5 healers: only those 5 units across 3 frames (max 2/frame).
    settings.healerMana.enabled = true
    inGroup, inRaid = true, true
    for i = 1, 20 do roles["raid" .. i] = "DAMAGER" end
    for _, idx in ipairs({ 2, 5, 9, 14, 19 }) do roles["raid" .. idx] = "HEALER" end
    ns.RefreshHealerMana()

    local g1, fc1, u1, unitSet = inspectPowerRegistrations()
    assert(g1 == 0, "healer_mana must never register global unfiltered UNIT_POWER_*")
    assert(fc1 == 3, "5 healers should use exactly 3 frames (max 2 units/frame), got " .. fc1)
    assert(u1 == 5 and unitSet.raid2 and unitSet.raid5 and unitSet.raid9 and unitSet.raid14 and unitSet.raid19,
        "healer_mana must register ONLY the 5 healer units")
    assert(not unitSet.raid1 and not unitSet.raid3, "non-healers must not be registered")

    -- Non-MANA powerType skips redundant UnitPower reads; MANA updates bar.
    local healerFrame
    for _, f in ipairs(created) do
        if f.unitEvents.UNIT_POWER_UPDATE and f.unitEvents.UNIT_POWER_UPDATE[1] == "raid2" then
            healerFrame = f
        end
    end
    assert(healerFrame, "healer event frame should exist")
    local beforeReads = powerReads
    healerFrame.scripts.OnEvent(healerFrame, "UNIT_POWER_UPDATE", "raid2", "HOLY_POWER")
    assert(powerReads == beforeReads, "non-MANA power update should skip UnitPower read")
    healerFrame.scripts.OnEvent(healerFrame, "UNIT_POWER_UPDATE", "raid2", "MANA")
    assert(powerReads == beforeReads + 1, "MANA power update should update bar")

    -- Disable -> 0 registrations.
    settings.healerMana.enabled = false
    ns.RefreshHealerMana()
    local g2, fc2, u2 = inspectPowerRegistrations()
    assert(g2 == 0 and fc2 == 0 and u2 == 0, "disabling healer_mana must unregister all power events")
    assert(not mainFrame.events.UNIT_POWER_UPDATE and not mainFrame.events.UNIT_MAXPOWER)
    pass("healer_mana.lua: unit-scoped RegisterUnitEvent for tracked healers only (<=2 units/frame)")
end

--------------------------------------------------------------------------------
-- 6. aura_spell_catalog.lua: unregisters UNIT_AURA in combat & defers post-combat sweep
--------------------------------------------------------------------------------
do
    local timers, _, _, afterQueue, flushAfter, liveTimers, flushTimers = makeTimerTracker()
    local inCombat = false
    local aurasSecret = false
    local scanCalls = 0
    local now = 100
    local created = {}

    local env = makeEnv({
        CreateFrame = function(_, name, parent)
            local f = makeBaseFrame(name, parent)
            created[#created + 1] = f
            return f
        end,
        InCombatLockdown = function() return inCombat end,
        GetTime = function() return now end,
        time = function() return now end,
        UnitExists = function(u) return u == "player" end,
        C_UnitAuras = {
            GetAuraDataByIndex = function(unit, idx, filter)
                if idx == 1 and filter == "HELPFUL" then
                    scanCalls = scanCalls + 1
                    return { spellId = 774, name = "Rejuvenation", icon = 1 }
                end
                return nil
            end,
        },
        C_Timer = timers,
        QUI = { db = { global = {} } },
        issecretvalue = function() return false end,
    })

    -- Case A: Without ns.AuraEvents (direct UNIT_AURA registration path).
    local ns = makeSafeCallNS({
        AuraGlue = { AurasAreSecret = function() return aurasSecret end },
    })
    loadInEnv("modules/trackers/aura_spell_catalog.lua", env, "QUI", ns)
    ns.QUI_AuraSpellCatalog.Init()
    local ef = created[1]
    assert(ef.events.UNIT_AURA == true, "fallback path registers UNIT_AURA out of combat")

    inCombat = true
    ef.scripts.OnEvent(ef, "PLAYER_REGEN_DISABLED")
    assert(not ef.events.UNIT_AURA, "UNIT_AURA must be unregistered on PLAYER_REGEN_DISABLED")
    assert(not ef.events.PLAYER_TARGET_CHANGED, "PLAYER_TARGET_CHANGED must be unregistered in combat")

    inCombat = false
    local scansBefore = scanCalls
    ef.scripts.OnEvent(ef, "PLAYER_REGEN_ENABLED")
    assert(ef.events.UNIT_AURA == true, "UNIT_AURA re-registers on PLAYER_REGEN_ENABLED")
    assert(scanCalls == scansBefore, "RecordAllUnits must be deferred off combat-end spike frame")
    assert((#afterQueue + #liveTimers()) == 1, "post-combat full sweep must be scheduled via C_Timer")

    flushAfter()
    flushTimers()
    assert(scanCalls > scansBefore, "deferred post-combat sweep runs when timer fires OOC")

    -- Cooldown rescheduling: a second fight ending 2s later schedules remaining cooldown instead of discarding!
    now = now + 2
    inCombat = true
    ef.scripts.OnEvent(ef, "PLAYER_REGEN_DISABLED")
    inCombat = false
    ef.scripts.OnEvent(ef, "PLAYER_REGEN_ENABLED")
    local pendingAfterShortFight = liveTimers()
    assert(#pendingAfterShortFight == 1 and pendingAfterShortFight[1].interval >= 2.9,
        "combat ending during 5s cooldown must schedule remaining cooldown timer")
    -- Re-entering combat cancels the pending sweep timer.
    inCombat = true
    ef.scripts.OnEvent(ef, "PLAYER_REGEN_DISABLED")
    assert(#liveTimers() == 0, "entering combat must cancel pending full sweep timer")
    inCombat = false

    -- Case B: With ns.AuraEvents (subscribes/unsubscribes cleanly + scoped focus UNIT_AURA, 0 raw UNIT_AURA).
    local subCount = 0
    local createdB = {}
    local envB = makeEnv({
        CreateFrame = function(_, name, parent)
            local f = makeBaseFrame(name, parent)
            createdB[#createdB + 1] = f
            return f
        end,
        InCombatLockdown = function() return inCombat end,
        GetTime = function() return now + 20 end,
        time = function() return now + 20 end,
        UnitExists = function() return false end,
        C_Timer = timers,
        QUI = { db = { global = {} } },
        issecretvalue = function() return false end,
    })
    local nsB = makeSafeCallNS({
        AuraGlue = { AurasAreSecret = function() return false end },
        AuraEvents = {
            Subscribe = function() subCount = subCount + 1 end,
            Unsubscribe = function() subCount = subCount - 1 end,
        },
    })
    loadInEnv("modules/trackers/aura_spell_catalog.lua", envB, "QUI", nsB)
    nsB.QUI_AuraSpellCatalog.Init()
    local efB = createdB[1]
    assert(not efB.events.UNIT_AURA, "AuraEvents mode must not register raw UNIT_AURA")
    assert(subCount == 1, "AuraEvents mode subscribes out of combat")
    local focusFrameB
    for _, f in ipairs(createdB) do
        if f.unitEvents.UNIT_AURA and f.unitEvents.UNIT_AURA[1] == "focus" then
            focusFrameB = f
        end
    end
    assert(focusFrameB, "AuraEvents mode must register unit-scoped focus UNIT_AURA while OOC")
    efB.scripts.OnEvent(efB, "PLAYER_REGEN_DISABLED")
    assert(subCount == 0, "AuraEvents mode unsubscribes on PLAYER_REGEN_DISABLED")
    assert(not focusFrameB.unitEvents.UNIT_AURA, "focus UNIT_AURA must unregister on PLAYER_REGEN_DISABLED")
    efB.scripts.OnEvent(efB, "PLAYER_REGEN_ENABLED")
    assert(subCount == 1, "AuraEvents mode re-subscribes on PLAYER_REGEN_ENABLED")
    assert(focusFrameB.unitEvents.UNIT_AURA and focusFrameB.unitEvents.UNIT_AURA[1] == "focus",
        "focus UNIT_AURA must re-register on PLAYER_REGEN_ENABLED")
    pass("aura_spell_catalog.lua: unregisters/unsubscribes UNIT_AURA in combat, covers focus, reschedules sweep")
end

--------------------------------------------------------------------------------
-- 7. loadout_switching.lua: gates dynamic events when unconfigured
--------------------------------------------------------------------------------
do
    local timers = makeTimerTracker()
    local created = {}
    local cfg = { autoGear = false, autoTalents = false, rules = {}, preferredGroups = {} }
    local env = makeEnv({
        LibStub = function() end,
        GetInstanceInfo = function() return "Zone", "none", 0 end,
        GetNumSpecializations = function() return 2 end,
        InCombatLockdown = function() return false end,
        UnitCastingInfo = function() return nil end,
        UnitChannelInfo = function() return nil end,
        C_ChallengeMode = { IsChallengeModeActive = function() return false end },
        C_SpecializationInfo = {
            GetSpecialization = function() return 1 end,
            GetSpecializationInfo = function(i) return i + 100, "Spec " .. i end,
        },
        C_EquipmentSet = {
            GetEquipmentSetIDs = function() return { 0 } end,
            CanUseEquipmentSets = function() return true end,
            GetEquipmentSetInfo = function(id) return "Set", nil, id, false, 1, 0, 1, 0 end,
            EquipmentSetContainsLockedItems = function() return false end,
            UseEquipmentSet = function() return true end,
        },
        C_ClassTalents = {},
        C_Traits = {},
        C_Timer = timers,
        CreateFrame = function(_, name, parent)
            local f = makeBaseFrame(name, parent)
            created[#created + 1] = f
            return f
        end,
    })
    local ns = makeSafeCallNS({
        Client = { isForever = false },
        Addon = { db = { char = { loadouts = cfg }, profile = {} }, Print = function() end },
    })
    loadInEnv("core/utils.lua", env, "QUI", ns)
    loadInEnv("modules/qol/loadouts.lua", env, "QUI", ns)
    loadInEnv("modules/qol/loadout_switching.lua", env, "QUI", ns)

    local ef = created[1]
    local function eventCount()
        local n = 0
        for _ in pairs(ef.events) do n = n + 1 end
        return n
    end

    assert(eventCount() == 2, "unconfigured loadouts must register only 2 bootstrap events, got " .. eventCount())
    assert(ef.events.PLAYER_ENTERING_WORLD and ef.events.ACTIVE_PLAYER_SPECIALIZATION_CHANGED)
    assert(not ef.events.ZONE_CHANGED_NEW_AREA and not ef.events.TRAIT_CONFIG_UPDATED and not ef.events.PLAYER_REGEN_ENABLED)

    -- Enabling autoGear with zero assignments must STAY at 2 bootstrap events!
    cfg.autoGear = true
    ns.Loadouts.Edited()
    assert(eventCount() == 2,
        "autoGear with zero assignments must stay at 2 bootstrap events, got " .. eventCount())

    -- Adding an actual gear assignment subscribes dynamic events.
    cfg.rules.raid = { gear = "RaidSet" }
    ns.Loadouts.Edited()
    assert(ef.events.ZONE_CHANGED_NEW_AREA and ef.events.TRAIT_CONFIG_UPDATED,
        "enabling autoGear with a configured assignment must subscribe dynamic loadout events")
    assert(not ef.events.PLAYER_REGEN_ENABLED, "waiting for combat end is ns.CombatQueue's job")

    cfg.autoGear = false
    ns.Loadouts.Edited()
    assert(eventCount() == 2, "disabling autoGear must unsubscribe dynamic events back to 2, got " .. eventCount())
    pass("loadout_switching.lua: dynamic events gated off when unconfigured/disabled")
end

--------------------------------------------------------------------------------
-- 8. crosshair.lua: rangeCheckTicker parks when OOC (combat-only) or no target
--------------------------------------------------------------------------------
do
    local timers, _, liveTickers = makeTimerTracker()
    local inCombat = false
    local hasTarget = false
    local created = {}
    local settings = {
        enabled = true,
        onlyInCombat = false,
        changeColorOnRange = true,
        rangeColorInCombatOnly = true,
        enableMeleeRangeCheck = true,
        enableMidRangeCheck = false,
        hideUntilOutOfRange = false,
    }

    local env = makeEnv({
        UIParent = makeBaseFrame("UIParent"),
        CreateFrame = function(_, name, parent)
            local f = makeBaseFrame(name, parent)
            created[#created + 1] = f
            return f
        end,
        InCombatLockdown = function() return inCombat end,
        UnitExists = function(u) return u == "target" and hasTarget end,
        C_Timer = timers,
    })
    local ns = makeSafeCallNS({
        Helpers = {
            CreateDBGetter = function() return function() return settings end end,
            GetSkinBorderColor = function() return 0, 0, 0, 1 end,
            IsSecretValue = function() return false end,
        },
        RangeUtils = {
            IsOutOfMeleeRange = function() return hasTarget end,
            IsOutOfMidRange = function() return false end,
        },
    })

    loadInEnv("modules/qol/crosshair.lua", env, "QUI", ns)
    local eventFrame = created[1]

    -- OOC + target + combat-only -> parked.
    hasTarget = true
    ns.QUI.Crosshair.Update()
    assert(#liveTickers() == 0, "combat-only crosshair must not tick out of combat")

    -- Enter combat with target -> active.
    inCombat = true
    eventFrame.scripts.OnEvent(eventFrame, "PLAYER_REGEN_DISABLED")
    assert(#liveTickers() == 1, "crosshair range ticker starts in combat with target")

    -- Clear target in combat -> parked.
    hasTarget = false
    eventFrame.scripts.OnEvent(eventFrame, "PLAYER_TARGET_CHANGED")
    assert(#liveTickers() == 0, "crosshair range ticker stops when target clears")

    -- Re-target in combat -> active.
    hasTarget = true
    eventFrame.scripts.OnEvent(eventFrame, "PLAYER_TARGET_CHANGED")
    assert(#liveTickers() == 1, "crosshair range ticker resumes when target acquired")

    -- Exit combat -> parked.
    inCombat = false
    eventFrame.scripts.OnEvent(eventFrame, "PLAYER_REGEN_ENABLED")
    assert(#liveTickers() == 0, "crosshair range ticker stops on PLAYER_REGEN_ENABLED")

    -- Non-combat-only without target -> parked; with target -> active.
    settings.rangeColorInCombatOnly = false
    hasTarget = false
    ns.QUI.Crosshair.Update()
    assert(#liveTickers() == 0, "non-combat-only crosshair must not tick without target")
    hasTarget = true
    eventFrame.scripts.OnEvent(eventFrame, "PLAYER_TARGET_CHANGED")
    assert(#liveTickers() == 1, "non-combat-only crosshair ticks with target")
    pass("crosshair.lua: rangeCheckTicker parks when combat-only OOC or without target")
end

--------------------------------------------------------------------------------
-- 9a. datatexts.lua (coords): uses shared ticker, parks in instance, skips unchanged writes
--------------------------------------------------------------------------------
do
    local timers, _, liveTickers = makeTimerTracker()
    local inInstance = false
    local posX, posY = 0.423, 0.617
    local env = makeEnv({
        UIParent = makeBaseFrame("UIParent"),
        GameTooltip = makeBaseFrame("GameTooltip"),
        CreateFrame = function(_, name, parent) return makeBaseFrame(name, parent) end,
        C_Timer = timers,
        IsInInstance = function() return inInstance end,
        UnitClass = function() return "Mage", "MAGE" end,
        RAID_CLASS_COLORS = { MAGE = { r = 0.25, g = 0.78, b = 0.92 } },
        C_Map = {
            GetBestMapForUnit = function() return 2248 end,
            GetPlayerMapPosition = function()
                if inInstance then return nil end
                return { GetXY = function() return posX, posY end }
            end,
        },
        GetZoneText = function() return "Dornogal" end,
        GetSubZoneText = function() return "" end,
        ToggleWorldMap = function() end,
        hooksecurefunc = function() end,
        issecretvalue = function() return false end,
    })
    local ns = makeSafeCallNS({
        Addon = { db = { profile = { datatext = { useClassColor = false, valueColor = { 1, 1, 1, 1 } } } } },
        Helpers = {},
        LSM = { Fetch = function() return nil end },
    })

    loadInEnv("modules/datatexts/datatexts.lua", env, "QUI", ns)
    local Datatexts = ns.Addon.Datatexts
    local slotFrame = makeBaseFrame("Slot")
    local attached = Datatexts:AttachToSlot(slotFrame, "coords", {})
    assert(attached == true, "coords datatext should attach")
    local coordsFrame = assert(slotFrame.datatextInstance and slotFrame.datatextInstance.frame)
    assert(coordsFrame.ticker == nil, "coords datatext must use shared ticker, not dedicated frame.ticker")
    assert(#liveTickers() == 1, "coords datatext outside instance registers 1 shared ticker")

    local fs = slotFrame.text
    assert(fs.formatCalls == 1, "initial coords write should happen once, got " .. fs.formatCalls)
    local sharedTicker = liveTickers()[1]
    for _ = 1, 5 do sharedTicker.cb() end
    assert(fs.formatCalls == 1, "stationary coords must skip SetFormattedText (got " .. fs.formatCalls .. ")")

    posX, posY = 0.551, 0.722
    sharedTicker.cb()
    assert(fs.formatCalls == 2, "moving coords must update SetFormattedText once")

    -- Enter instance -> single probe writes '--' once; bounded 3-tick retry parks shared ticker.
    local posProbes = 0
    local origGetPos = env.C_Map.GetPlayerMapPosition
    env.C_Map.GetPlayerMapPosition = function(...)
        posProbes = posProbes + 1
        return origGetPos(...)
    end
    inInstance = true
    coordsFrame.scripts.OnEvent(coordsFrame, "ZONE_CHANGED_NEW_AREA")
    assert(posProbes == 1, "zone event must perform exactly 1 authoritative coords probe, got " .. posProbes)
    assert(fs.formatCalls == 3, "entering instance should write '--' once")
    for _ = 1, 3 do sharedTicker.cb() end
    assert(#liveTickers() == 0, "coords datatext must park shared ticker after bounded retries in instance")
    coordsFrame.scripts.OnEvent(coordsFrame, "PLAYER_ENTERING_WORLD")
    assert(fs.formatCalls == 3, "repeat instance event must skip redundant '--' write")
    local retryTicker = liveTickers()[1]
    for _ = 1, 3 do retryTicker.cb() end
    assert(#liveTickers() == 0, "repeat instance event must re-park after bounded retries")

    -- Transient nil on zone entry -> coords become readable on retry tick -> stays ticking!
    local transientNil = true
    env.C_Map.GetPlayerMapPosition = function()
        if transientNil then return nil end
        return { GetXY = function() return 0.61, 0.72 end }
    end
    coordsFrame.scripts.OnEvent(coordsFrame, "ZONE_CHANGED_NEW_AREA")
    assert(#liveTickers() == 1, "instance transition arms bounded retry ticker")
    transientNil = false
    liveTickers()[1].cb()
    assert(#liveTickers() == 1, "recovering coords during transition keeps ticker active")

    -- Reverse transition (valid -> nil inside instance) parks after bounded retries instead of leaking.
    transientNil = true
    for _ = 1, 3 do liveTickers()[1].cb() end
    assert(#liveTickers() == 0, "valid-to-nil transition inside instance must park ticker")

    -- Restore normal position provider and leave instance -> resumes shared ticker.
    env.C_Map.GetPlayerMapPosition = origGetPos
    inInstance = false
    coordsFrame.scripts.OnEvent(coordsFrame, "ZONE_CHANGED_NEW_AREA")
    assert(#liveTickers() == 1, "leaving instance must resume coords shared ticker")
    pass("datatexts.lua: coords uses shared ticker, parks in instance, skips unchanged writes")
end

--------------------------------------------------------------------------------
-- 9b. minimap.lua: coordsTicker parks in instance, skips unchanged writes, reuses hidden parent
--------------------------------------------------------------------------------
do
    local timers, _, liveTickers = makeTimerTracker()
    local inInstance = false
    local posX, posY = 0.312, 0.448
    local uiParent = makeBaseFrame("UIParent")
    local minimap = makeBaseFrame("Minimap", uiParent)
    minimap.ZoomIn = makeBaseFrame("ZoomIn", minimap)
    minimap.ZoomOut = makeBaseFrame("ZoomOut", minimap)
    local northTag = makeBaseFrame("MinimapNorthTag", minimap)
    local border = makeBaseFrame("MinimapBorder", minimap)
    local borderTop = makeBaseFrame("MinimapBorderTop", minimap)
    local created = {}

    local minimapSettings = {
        enabled = true,
        shape = "SQUARE",
        size = 180,
        borderSize = 2,
        scale = 1,
        lock = true,
        showClock = false,
        showCoords = true,
        coordPrecision = "%.1f, %.1f",
        coordUpdateInterval = 1,
        coordsConfig = {
            font = "Friz Quadrata TT",
            fontSize = 12,
            outline = "OUTLINE",
            monochrome = false,
            align = "RIGHT",
            offsetX = 0,
            offsetY = 0,
            color = { 1, 1, 1, 1 },
            useClassColor = false,
        },
        clockConfig = {
            font = "Friz Quadrata TT",
            fontSize = 12,
            outline = "OUTLINE",
            monochrome = false,
            align = "LEFT",
            offsetX = 0,
            offsetY = 0,
            color = { 1, 1, 1, 1 },
            useClassColor = false,
            timeFormat = "local",
        },
        zoneTextConfig = {
            font = "Friz Quadrata TT",
            fontSize = 12,
            outline = "OUTLINE",
            monochrome = false,
            align = "CENTER",
            offsetX = 0,
            offsetY = 0,
            color = { 1, 1, 1, 1 },
            useClassColor = false,
        },
        showZoneText = false,
        datatextPanel = { enabled = false },
        buttonDrawer = { enabled = false },
        dungeonEye = { enabled = false },
    }

    local env = makeEnv({
        UIParent = uiParent,
        Minimap = minimap,
        MinimapCluster = makeBaseFrame("MinimapCluster", uiParent),
        MinimapBackdrop = makeBaseFrame("MinimapBackdrop", minimap),
        MinimapNorthTag = northTag,
        MinimapBorder = border,
        MinimapBorderTop = borderTop,
        MicroMenuPositionEnum = { BottomLeft = 1, BottomRight = 2, TopLeft = 3, TopRight = 4 },
        MicroMenuContainer = makeBaseFrame("MicroMenuContainer", uiParent),
        MicroMenu = makeBaseFrame("MicroMenu", uiParent),
        QueueStatusButton = makeBaseFrame("QueueStatusButton", uiParent),
        CreateFrame = function(_, name, parent)
            local f = makeBaseFrame(name, parent or uiParent)
            created[#created + 1] = f
            return f
        end,
        InCombatLockdown = function() return false end,
        IsInInstance = function() return inInstance end,
        issecurevariable = function() return false end,
        hooksecurefunc = function() end,
        LibStub = function() return nil end,
        C_Timer = timers,
        C_Map = {
            GetBestMapForUnit = function() return 2248 end,
            GetPlayerMapPosition = function()
                if inInstance then return nil end
                return { x = posX, y = posY }
            end,
        },
        GetMinimapShape = nil,
        date = function() return "00" end,
        GetTime = function() return 10 end,
    })

    local ns = makeSafeCallNS({
        Addon = {
            db = { profile = { minimapButton = { hide = false }, general = {} } },
            SafeSetFont = function(_, fs, path) if fs and fs.SetFont then fs:SetFont(path) end end,
        },
        Helpers = {
            GetModuleDB = function() return minimapSettings end,
            CreateDBGetter = function() return function() return {} end end,
            SafeToNumber = function(v, fb) return tonumber(v) or fb end,
            GetSkinBgColor = function() return 0, 0, 0, 1 end,
            GetSkinBorderColor = function() return 0, 0, 0, 1 end,
            GetWindowColors = function() return 0, 0, 0, 1 end,
        },
        LSM = { Fetch = function() return "Fonts\\FRIZQT__.TTF" end },
    })

    loadInEnv("modules/minimap/minimap.lua", env, "QUI", ns)
    local M = ns.Addon.Minimap

    -- Find UpdateCoordsPosition / CreateCoords / coordsTicker helpers via upvalues
    local function findUpvalue(func, wanted, seen)
        seen = seen or {}
        if seen[func] then return nil end
        seen[func] = true
        local i = 1
        while true do
            local name, value = debug.getupvalue(func, i)
            if not name then return nil end
            if name == wanted then return value end
            if type(value) == "function" then
                local found = findUpvalue(value, wanted, seen)
                if found then return found end
            end
            i = i + 1
        end
    end

    local CreateCoords = assert(findUpvalue(M.Initialize, "CreateCoords"))
    local UpdateCoordsPosition = assert(findUpvalue(M.Initialize, "UpdateCoordsPosition"))
    local StartUpdateTickers = assert(findUpvalue(M.Refresh, "StartUpdateTickers"))

    CreateCoords()
    local coordsText = assert(findUpvalue(UpdateCoordsPosition, "coordsText"))
    StartUpdateTickers()
    assert(#liveTickers() == 1, "minimap coordsTicker runs outside instance")

    local coordsTicker = liveTickers()[1]
    coordsTicker.cb()
    assert(coordsText.formatCalls == 1, "first coords tick writes text once")
    for _ = 1, 5 do coordsTicker.cb() end
    assert(coordsText.formatCalls == 1, "stationary minimap coords must skip SetFormattedText")

    posX, posY = 0.501, 0.602
    coordsTicker.cb()
    assert(coordsText.formatCalls == 2, "moving minimap coords updates SetFormattedText")

    -- Entering instance performs 1 authoritative probe, writes "0,0" once, and parks after 3 nil ticks.
    local mmProbes = 0
    local origMmGetPos = env.C_Map.GetPlayerMapPosition
    env.C_Map.GetPlayerMapPosition = function(...)
        mmProbes = mmProbes + 1
        return origMmGetPos(...)
    end
    inInstance = true
    M._SyncCoordsTicker()
    assert(mmProbes == 1, "minimap _SyncCoordsTicker must perform 1 authoritative probe, got " .. mmProbes)
    assert(coordsText.setTextCalls == 1 and coordsText.text == "0,0", "instance writes '0,0' once")
    local mmInstTicker = liveTickers()[1]
    assert(mmInstTicker, "minimap arms bounded transition retry ticker inside instance")
    for _ = 1, 3 do mmInstTicker.cb() end
    assert(#liveTickers() == 0, "minimap coordsTicker must park after bounded retries inside instance")
    UpdateCoordsPosition()
    assert(coordsText.setTextCalls == 1, "repeat instance update must skip SetText('0,0')")

    -- Transient nil -> valid coords recovers and keeps ticker active; valid -> nil parks after 3 ticks.
    local mmTransientNil = true
    env.C_Map.GetPlayerMapPosition = function()
        if mmTransientNil then return nil end
        return { x = 0.65, y = 0.42 }
    end
    M._SyncCoordsTicker()
    assert(#liveTickers() == 1)
    mmTransientNil = false
    liveTickers()[1].cb()
    assert(#liveTickers() == 1, "minimap recovers coords during transition and stays ticking")
    mmTransientNil = true
    for _ = 1, 3 do liveTickers()[1].cb() end
    assert(#liveTickers() == 0, "minimap valid-to-nil transition in instance must park ticker")

    -- Restore position provider and leave instance -> restarts coordsTicker.
    env.C_Map.GetPlayerMapPosition = origMmGetPos
    inInstance = false
    M._SyncCoordsTicker()
    assert(#liveTickers() == 1, "leaving instance resumes minimap coordsTicker")

    -- Verify single shared hidden parent reuse in minimap.lua:3537-3545 (source + runtime check).
    local minimapSrc = assert(io.open("modules/minimap/minimap.lua", "rb")):read("*a")
    assert(not minimapSrc:find('MinimapNorthTag:SetParent(CreateFrame("Frame"))', 1, true),
        "MinimapNorthTag must not allocate its own anonymous frame")
    assert(not minimapSrc:find('MinimapBorder:SetParent(CreateFrame("Frame"))', 1, true),
        "MinimapBorder must not allocate its own anonymous frame")
    assert(not minimapSrc:find('MinimapBorderTop:SetParent(CreateFrame("Frame"))', 1, true),
        "MinimapBorderTop must not allocate its own anonymous frame")
    assert(minimapSrc:find("Minimap_Module._hiddenBlizzParent", 1, true),
        "minimap must reuse a single hidden parent frame")
    pass("minimap.lua: coordsTicker parks in instance, skips unchanged writes, reuses single hidden parent")
end

--------------------------------------------------------------------------------
-- 10. raidbuffs.lua: weaponEnchantTicker stops when disabled or in combat
--------------------------------------------------------------------------------
do
    local timers, _, liveTickers = makeTimerTracker()
    local inCombat = false
    local created = {}
    local settings = { enabled = true, hideInCombat = true }

    local env = makeEnv({
        UIParent = makeBaseFrame("UIParent"),
        SlashCmdList = {},
        CreateFrame = function(_, name, parent)
            local f = makeBaseFrame(name, parent)
            created[#created + 1] = f
            return f
        end,
        wipe = function(t) for k in pairs(t) do t[k] = nil end return t end,
        UnitExists = function() return true end,
        UnitIsDeadOrGhost = function() return false end,
        UnitIsConnected = function() return true end,
        UnitIsPlayer = function() return true end,
        UnitCanAssist = function() return true end,
        UnitInRange = function() return true, true end,
        UnitClass = function() return "Shaman", "SHAMAN" end,
        UnitIsUnit = function(a, b) return a == b end,
        IsInRaid = function() return false end,
        IsInGroup = function() return false end,
        GetNumGroupMembers = function() return 0 end,
        InCombatLockdown = function() return inCombat end,
        GetTime = function() return 10 end,
        GetWeaponEnchantInfo = function() return false, nil, nil, nil, false, nil, nil, nil end,
        C_Item = { GetItemInfoInstant = function() return nil end },
        C_Timer = timers,
        C_UnitAuras = {
            GetPlayerAuraBySpellID = function() return nil end,
            GetUnitAuraBySpellID = function() return nil end,
            GetAuraDataByIndex = function() return nil end,
        },
        C_Spell = { GetSpellTexture = function() return 1 end, GetSpellInfo = function() return nil end },
        C_Secrets = { ShouldAurasBeSecret = function() return false end },
        AuraUtil = { FindAuraByName = function() return nil end },
        issecretvalue = function() return false end,
        LibStub = nil,
    })

    local ns = makeSafeCallNS({
        Helpers = {
            IsSecretValue = function() return false end,
            GetModuleSettings = function() return settings end,
            GetSkinBgColor = function() return 0, 0, 0 end,
            GetGeneralFont = function() return "Fonts\\FRIZQT__.TTF" end,
            GetGeneralFontOutline = function() return "OUTLINE" end,
            ApplyFontWithFallback = function() end,
        },
        Addon = setmetatable({}, { __index = function() return function() return 0 end end }),
        SkinBase = { ApplyPixelBackdrop = function() end },
        Utils = { IsInInstancedContent = function() return false end },
    })

    loadInEnv("QUI_GroupFrames/groupframes/groupframes_missing_raid_buffs.lua", env, "QUI_GroupFrames", ns)
    loadInEnv("QUI_GroupFrames/groupframes/raidbuffs.lua", env, "QUI_GroupFrames", ns)

    local rbEventFrame
    for _, f in ipairs(created) do
        if f.events.PLAYER_REGEN_DISABLED then rbEventFrame = f end
    end
    assert(rbEventFrame, "raidbuffs event frame should exist")

    rbEventFrame.scripts.OnEvent(rbEventFrame, "ADDON_LOADED", "QUI_GroupFrames")
    local live = liveTickers()
    assert(#live == 1, "enabled SHAMAN out of combat should start 1 weaponEnchantTicker, got " .. #live)
    assert(live[1].interval >= 2.0, "weaponEnchantTicker fallback cadence should be >= 2.0s, got " .. live[1].interval)

    -- Combat pauses weaponEnchantTicker.
    inCombat = true
    rbEventFrame.scripts.OnEvent(rbEventFrame, "PLAYER_REGEN_DISABLED")
    assert(#liveTickers() == 0, "weaponEnchantTicker must stop on PLAYER_REGEN_DISABLED")

    -- Combat end restarts it while enabled.
    inCombat = false
    rbEventFrame.scripts.OnEvent(rbEventFrame, "PLAYER_REGEN_ENABLED")
    assert(#liveTickers() == 1, "weaponEnchantTicker must resume on PLAYER_REGEN_ENABLED when enabled")

    -- Disabling cancels weaponEnchantTicker.
    settings.enabled = false
    ns.RaidBuffs:Refresh()
    assert(#liveTickers() == 0, "weaponEnchantTicker must stop when raidbuffs is disabled")

    -- Re-enabling during combat must stay parked until combat ends.
    inCombat = true
    settings.enabled = true
    ns.RaidBuffs:Refresh()
    assert(#liveTickers() == 0, "weaponEnchantTicker must stay stopped if enabled during combat")
    inCombat = false
    rbEventFrame.scripts.OnEvent(rbEventFrame, "PLAYER_REGEN_ENABLED")
    assert(#liveTickers() == 1, "weaponEnchantTicker starts once combat ends")
    pass("raidbuffs.lua: weaponEnchantTicker stops on disable and combat, uses 2s fallback + UNIT_INVENTORY_CHANGED")
end

--------------------------------------------------------------------------------
-- 11. R1 Review Edge Cases across tooltip, unitframe_blizzard, death_alert,
--     healer_mana, crosshair, datatexts, minimap, and raidbuffs
--------------------------------------------------------------------------------
do
    -- 11a. tooltip.lua: unreadable & secret GameTooltip:IsShown() during refresh/fade reset
    local uiParent = makeBaseFrame("UIParent")
    local gameTooltip = makeBaseFrame("GameTooltip", uiParent, { hidden = false })
    gameTooltip.owner = uiParent
    function gameTooltip:GetOwner() return self.owner end
    function gameTooltip:GetUnit() return nil, nil end
    local secretBool = {}
    local isShownMode = "secret"
    function gameTooltip:IsShown()
        if isShownMode == "throw" then error("forbidden") end
        if isShownMode == "secret" then return secretBool end
        return self.shown
    end
    local settings = { enabled = true, hideDelay = 0.2, visibility = {} }
    local envT = makeEnv({
        UIParent = uiParent, WorldFrame = makeBaseFrame("WorldFrame"),
        GameTooltip = gameTooltip,
        CreateFrame = function(_, name, parent) return makeBaseFrame(name, parent) end,
        GetTime = function() return 0 end,
        GetMouseFoci = function() return { makeBaseFrame("WF") } end,
        GetCursorPosition = function() return 0, 0 end,
        InCombatLockdown = function() return false end,
        IsShiftKeyDown = function() return false end,
        IsControlKeyDown = function() return false end,
        IsAltKeyDown = function() return false end,
        UnitExists = function() return false end,
        UnitGUID = function() return nil end,
        UnitIsPlayer = function() return false end,
        UnitClass = function() return "Warrior", "WARRIOR" end,
        RAID_CLASS_COLORS = { WARRIOR = { r = 1, g = 1, b = 1 } },
        GetActionInfo = function() return nil end,
        SetCVar = function() end,
        hooksecurefunc = function() end,
        wipe = function(t) for k in pairs(t) do t[k] = nil end end,
        C_Timer = makeTimerTracker(),
        issecretvalue = function(v) return v == secretBool end,
        canaccesstable = function() return true end,
        TooltipDataProcessor = { AddTooltipPostCall = function() end },
        Enum = { TooltipDataType = { Unit = 1, Spell = 2, Item = 3, UnitAura = 4, Aura = 4 } },
    })
    local nsT = makeSafeCallNS({
        Helpers = {
            CreateStateTable = function() return setmetatable({}, { __mode = "k" }) end,
            GetCore = function() return { uiscale = 1 } end,
            GetModuleDB = function() return settings end,
            IsSecretValue = function(v) return v == secretBool end,
            HasTaintedWidgetContainer = function() return false end,
            SafeToNumber = function(v, fb) return tonumber(v) or fb end,
            SafeCompare = function(a, b) return a == b end,
            SafeValue = function(v, fb) if v == secretBool then return fb end return v end,
        },
        Registry = { Register = function() end },
    })
    loadInEnv("modules/qol/tooltip_provider.lua", envT, "QUI", nsT)
    loadInEnv("modules/qol/tooltip.lua", envT, "QUI", nsT)
    nsT.TooltipProvider:InitializeEngine()
    nsT.QUI_RefreshTooltips()
    isShownMode = "throw"
    nsT.QUI_RefreshTooltips()
    isShownMode = "normal"

    -- 11b. unitframe_blizzard.lua: HookScript returning false keeps fallback polling active
    local createdU = {}
    local castbar = makeBaseFrame("PlayerCastingBarFrame", uiParent)
    castbar.Icon = makeBaseFrame("Icon", castbar)
    function castbar:SetUnit() end
    function castbar:HookScript() return false end
    local envU = makeEnv({
        UIParent = uiParent, PlayerCastingBarFrame = castbar,
        CreateFrame = function(_, name, parent)
            local f = makeBaseFrame(name, parent)
            createdU[#createdU + 1] = f
            return f
        end,
        InCombatLockdown = function() return false end,
        C_Timer = makeTimerTracker(),
        hooksecurefunc = function() end,
        issecretvalue = function() return false end,
    })
    local nsU = makeSafeCallNS({
        QUI_UnitFrames = {},
        Helpers = {
            CreateDBGetter = function() return function() return { player = { enabled = true, castbar = { enabled = true } } } end end,
            CreateStateTable = function() return {} end,
            DeferredHideOnShow = function() end,
            IsEditModeActive = function() return false end,
        },
    })
    loadInEnv("QUI_UnitFrames/unitframes/unitframe_blizzard.lua", envU, "QUI", nsU)
    nsU.QUI_UnitFrames:HideBlizzardCastbars()
    assert(createdU[1]:IsShown(), "HookScript returning false must keep fallback watcher active")

    -- 11c. death_alert & healer_mana: Registry registration + healer_mana combat pruning & secret role retention
    local regSeen = {}
    local createdH = {}
    local inCombatH, inGroupH = false, true
    local party1Role = "HEALER"
    local hSettings = { healerMana = { enabled = true, instanceOnly = false, showInParty = true, showInRaid = true, showSelf = false } }
    local envH = makeEnv({
        UIParent = uiParent,
        CreateFrame = function(_, name, parent)
            local f = makeBaseFrame(name, parent)
            createdH[#createdH + 1] = f
            return f
        end,
        InCombatLockdown = function() return inCombatH end,
        IsInInstance = function() return false end,
        IsInGroup = function() return inGroupH end,
        IsInRaid = function() return false end,
        GetNumGroupMembers = function() return 2 end,
        UnitExists = function(u) return inGroupH and u == "party1" end,
        UnitGroupRolesAssigned = function(u) return u == "party1" and party1Role or "NONE" end,
        UnitClass = function() return "Priest", "PRIEST" end,
        UnitName = function() return "Healer" end,
        UnitIsConnected = function() return true end,
        UnitIsDeadOrGhost = function() return false end,
        UnitPower = function() return 100 end,
        UnitPowerMax = function() return 100 end,
        UnitPowerType = function() return 0 end,
        UnitIsUnit = function() return false end,
        Enum = { PowerType = { Mana = 0 } },
        RAID_CLASS_COLORS = { PRIEST = { r = 1, g = 1, b = 1 } },
        wipe = function(t) for k in pairs(t) do t[k] = nil end end,
        issecretvalue = function(v) return v == secretBool end,
    })
    local nsH = makeSafeCallNS({
        Helpers = {
            CreateDBGetter = function() return function() return hSettings end end,
            IsSecretValue = function(v) return v == secretBool end,
            SafeValue = function(v) return v end,
            GetGeneralFont = function() return "Fonts\\FRIZQT__.TTF" end,
            GetGeneralFontOutline = function() return "OUTLINE" end,
            GetSkinBgColor = function() return 0, 0, 0, 1 end,
            GetSkinBorderColor = function() return 0, 0, 0, 1 end,
            GetWindowColors = function() return 0, 0, 0, 1 end,
            ApplyBarStyle = function() end,
            ApplyFontWithFallback = function() end,
            CreateStateTable = function() return {} end,
        },
        Registry = { Register = function(_, name) regSeen[name] = true end },
        LSM = { Fetch = function() return "Interface\\Buttons\\WHITE8x8" end },
    })
    loadInEnv("modules/qol/healer_mana.lua", envH, "QUI", nsH)
    nsH.RefreshHealerMana()
    assert(regSeen.healerMana == true, "healer_mana must register with ns.Registry")
    local function countHealerPowerFrames()
        local n = 0
        for _, f in ipairs(createdH) do
            if f.unitEvents.UNIT_POWER_UPDATE then n = n + 1 end
        end
        return n
    end
    assert(countHealerPowerFrames() == 1, "healer_mana must track party1 healer before combat")

    -- In combat with a secret role: must NOT throw and must KEEP existing healer tracked!
    inCombatH = true
    party1Role = secretBool
    createdH[1].scripts.OnEvent(createdH[1], "GROUP_ROSTER_UPDATE")
    assert(countHealerPowerFrames() == 1, "secret combat role must keep existing healer tracked until post-combat rebuild")

    -- Leaving group during combat (UnitExists == false): must prune stale unit events immediately!
    inGroupH = false
    createdH[1].scripts.OnEvent(createdH[1], "GROUP_ROSTER_UPDATE")
    assert(countHealerPowerFrames() == 0, "healer_mana must prune stale unit events immediately even during combat")

    local nsD = makeSafeCallNS({
        Helpers = {
            CreateDBGetter = function() return function() return { deathAlert = { enabled = false } } end end,
            IsSecretValue = function(v) return v == secretBool end,
            SafeValue = function(v) return v end,
        },
        Utils = { IsInInstancedContent = function() return false end },
        Registry = { Register = function(_, name) regSeen[name] = true end },
    })
    loadInEnv("modules/qol/death_alert.lua", envH, "QUI", nsD)
    assert(regSeen.deathAlert == true, "death_alert must register with ns.Registry")

    -- 11d. crosshair.lua: onlyInCombat + hideUntilOutOfRange + changeColorOnRange=false still shows on combat entry
    local createdC = {}
    local inCombatC = false
    local cSettings = {
        enabled = true, onlyInCombat = true,
        changeColorOnRange = false, hideUntilOutOfRange = true,
        enableMeleeRangeCheck = true, enableMidRangeCheck = false,
    }
    local envC = makeEnv({
        UIParent = uiParent,
        CreateFrame = function(_, name, parent)
            local f = makeBaseFrame(name, parent)
            createdC[#createdC + 1] = f
            return f
        end,
        InCombatLockdown = function() return inCombatC end,
        UnitExists = function() return false end,
        C_Timer = makeTimerTracker(),
    })
    local nsC = makeSafeCallNS({
        Helpers = {
            CreateDBGetter = function() return function() return cSettings end end,
            GetSkinBorderColor = function() return 0, 0, 0, 1 end,
            IsSecretValue = function() return false end,
        },
        RangeUtils = { IsOutOfMeleeRange = function() return false end, IsOutOfMidRange = function() return false end },
    })
    loadInEnv("modules/qol/crosshair.lua", envC, "QUI", nsC)
    nsC.QUI.Crosshair.Update()
    inCombatC = true
    createdC[1].scripts.OnEvent(createdC[1], "PLAYER_REGEN_DISABLED")
    assert(createdC[2]:IsShown(), "crosshair with changeColorOnRange=false must show on combat entry even if hideUntilOutOfRange=true")

    -- 11e. datatexts.lua & minimap.lua: instance with readable coords keeps ticking; %d,%d integer cache matches floor
    local timersDT, _, liveDT = makeTimerTracker()
    local envDT = makeEnv({
        UIParent = uiParent, GameTooltip = makeBaseFrame("GameTooltip"),
        CreateFrame = function(_, name, parent) return makeBaseFrame(name, parent) end,
        C_Timer = timersDT,
        IsInInstance = function() return true end,
        UnitClass = function() return "Mage", "MAGE" end,
        RAID_CLASS_COLORS = { MAGE = { r = 1, g = 1, b = 1 } },
        C_Map = {
            GetBestMapForUnit = function() return 2248 end,
            GetPlayerMapPosition = function() return { GetXY = function() return 0.42, 0.61 end } end,
        },
        GetZoneText = function() return "Delve" end,
        GetSubZoneText = function() return "" end,
        ToggleWorldMap = function() end,
        hooksecurefunc = function() end,
        issecretvalue = function() return false end,
    })
    local nsDT = makeSafeCallNS({
        Addon = { db = { profile = { datatext = { useClassColor = false, valueColor = { 1, 1, 1, 1 } } } } },
        Helpers = {}, LSM = { Fetch = function() return nil end },
    })
    loadInEnv("modules/datatexts/datatexts.lua", envDT, "QUI", nsDT)
    local slotDT = makeBaseFrame("SlotDT")
    nsDT.Addon.Datatexts:AttachToSlot(slotDT, "coords", {})
    assert(#liveDT() == 1, "datatexts coords must keep ticking in instances that provide map positions")

    -- Minimap %d,%d floor cache + instance readable coords + enabled=false guard
    local timersM, _, liveM = makeTimerTracker()
    local mPosX, mPosY = 0.41999, 0.501
    local mSettings = {
        enabled = true, shape = "SQUARE", size = 180, scale = 1, lock = true,
        showClock = false, showCoords = true, coordPrecision = "%d,%d", coordUpdateInterval = 1,
        coordsConfig = { font = "F", fontSize = 12, outline = "OUTLINE", align = "RIGHT", offsetX = 0, offsetY = 0, color = { 1, 1, 1, 1 } },
        clockConfig = { font = "F", fontSize = 12, outline = "OUTLINE", align = "LEFT", offsetX = 0, offsetY = 0, color = { 1, 1, 1, 1 } },
        zoneTextConfig = { font = "F", fontSize = 12, outline = "OUTLINE", align = "CENTER", offsetX = 0, offsetY = 0, color = { 1, 1, 1, 1 } },
        showZoneText = false, datatextPanel = { enabled = false }, buttonDrawer = { enabled = false }, dungeonEye = { enabled = false },
    }
    local mm = makeBaseFrame("Minimap", uiParent)
    mm.ZoomIn, mm.ZoomOut = makeBaseFrame("ZI", mm), makeBaseFrame("ZO", mm)
    local envM = makeEnv({
        UIParent = uiParent, Minimap = mm, MinimapCluster = makeBaseFrame("MC", uiParent),
        MinimapBackdrop = makeBaseFrame("MB", mm), MinimapNorthTag = makeBaseFrame("MNT", mm),
        MinimapBorder = makeBaseFrame("MBr", mm), MinimapBorderTop = makeBaseFrame("MBt", mm),
        MicroMenuPositionEnum = { BottomLeft = 1 }, MicroMenuContainer = makeBaseFrame("MMC", uiParent),
        MicroMenu = makeBaseFrame("MM", uiParent), QueueStatusButton = makeBaseFrame("QSB", uiParent),
        CreateFrame = function(_, name, parent) return makeBaseFrame(name, parent or uiParent) end,
        InCombatLockdown = function() return false end,
        IsInInstance = function() return true end,
        issecurevariable = function() return false end,
        hooksecurefunc = function() end, LibStub = function() return nil end,
        C_Timer = timersM,
        C_Map = {
            GetBestMapForUnit = function() return 2248 end,
            GetPlayerMapPosition = function() return { x = mPosX, y = mPosY } end,
        },
        date = function() return "00" end, GetTime = function() return 10 end,
    })
    local nsM = makeSafeCallNS({
        Addon = { db = { profile = { minimapButton = { hide = false }, general = {} } }, SafeSetFont = function() end },
        Helpers = {
            GetModuleDB = function() return mSettings end,
            CreateDBGetter = function() return function() return {} end end,
            SafeToNumber = function(v, fb) return tonumber(v) or fb end,
            GetSkinBgColor = function() return 0, 0, 0, 1 end,
            GetSkinBorderColor = function() return 0, 0, 0, 1 end,
            GetWindowColors = function() return 0, 0, 0, 1 end,
        },
        LSM = { Fetch = function() return "Fonts\\FRIZQT__.TTF" end },
    })
    loadInEnv("modules/minimap/minimap.lua", envM, "QUI", nsM)
    local function findUp(fn, wanted, seen)
        seen = seen or {}
        if seen[fn] then return nil end
        seen[fn] = true
        local i = 1
        while true do
            local name, val = debug.getupvalue(fn, i)
            if not name then return nil end
            if name == wanted then return val end
            if type(val) == "function" then
                local r = findUp(val, wanted, seen)
                if r then return r end
            end
            i = i + 1
        end
    end
    local CreateCoordsM = assert(findUp(nsM.Addon.Minimap.Initialize, "CreateCoords"))
    local UpdateCoordsM = assert(findUp(nsM.Addon.Minimap.Initialize, "UpdateCoordsPosition"))
    CreateCoordsM()
    local cTextM = assert(findUp(UpdateCoordsM, "coordsText"))
    nsM.Addon.Minimap._SyncCoordsTicker()
    assert(#liveM() == 1, "minimap coords must keep ticking in instances that provide map positions")
    local tickM = liveM()[1]
    tickM.cb()
    assert(cTextM.text == "41,50" and cTextM.formatCalls == 1, "initial %d,%d should format 41,50")
    mPosX = 0.415
    tickM.cb()
    assert(cTextM.formatCalls == 1, "movement within integer 41 must skip redundant write")
    mPosX = 0.42001
    tickM.cb()
    assert(cTextM.text == "42,50" and cTextM.formatCalls == 2, "41.999 -> 42.001 must update %d,%d display")
    mSettings.enabled = false
    nsM.Addon.Minimap._SyncCoordsTicker()
    assert(#liveM() == 0, "disabled minimap must park coords ticker")

    -- 11f. raidbuffs.lua: showSelfBuffs=false stops ticker & throttled enchant change is not swallowed
    local timersRB, _, liveRB = makeTimerTracker()
    local rbTime = 10
    local mhEnchant, mhId = true, 5400
    local createdRB = {}
    local rbSettings = { enabled = true, hideInCombat = true, showSelfBuffs = true }
    local envRB = makeEnv({
        UIParent = uiParent, SlashCmdList = {},
        CreateFrame = function(_, name, parent)
            local f = makeBaseFrame(name, parent)
            createdRB[#createdRB + 1] = f
            return f
        end,
        wipe = function(t) for k in pairs(t) do t[k] = nil end return t end,
        UnitExists = function() return true end,
        UnitIsDeadOrGhost = function() return false end,
        UnitIsConnected = function() return true end,
        UnitIsPlayer = function() return true end,
        UnitCanAssist = function() return true end,
        UnitInRange = function() return true, true end,
        UnitClass = function() return "Shaman", "SHAMAN" end,
        UnitIsUnit = function(a, b) return a == b end,
        IsInRaid = function() return false end,
        IsInGroup = function() return false end,
        GetNumGroupMembers = function() return 0 end,
        InCombatLockdown = function() return false end,
        GetTime = function() return rbTime end,
        GetWeaponEnchantInfo = function() return mhEnchant, 1000, 1, mhId, false, nil, nil, nil end,
        C_Item = { GetItemInfoInstant = function() return nil end },
        C_Timer = timersRB,
        C_UnitAuras = {
            GetPlayerAuraBySpellID = function() return nil end,
            GetUnitAuraBySpellID = function() return nil end,
            GetAuraDataByIndex = function() return nil end,
        },
        C_Spell = { GetSpellTexture = function() return 1 end, GetSpellInfo = function() return nil end },
        C_Secrets = { ShouldAurasBeSecret = function() return false end },
        AuraUtil = { FindAuraByName = function() return nil end },
        issecretvalue = function() return false end,
        LibStub = nil,
    })
    local nsRB = makeSafeCallNS({
        Helpers = {
            IsSecretValue = function() return false end,
            GetModuleSettings = function() return rbSettings end,
            GetSkinBgColor = function() return 0, 0, 0 end,
            GetGeneralFont = function() return "Fonts\\FRIZQT__.TTF" end,
            GetGeneralFontOutline = function() return "OUTLINE" end,
            ApplyFontWithFallback = function() end,
        },
        Addon = setmetatable({}, { __index = function() return function() return 0 end end }),
        SkinBase = { ApplyPixelBackdrop = function() end },
        Utils = { IsInInstancedContent = function() return false end },
    })
    loadInEnv("QUI_GroupFrames/groupframes/groupframes_missing_raid_buffs.lua", envRB, "QUI_GroupFrames", nsRB)
    loadInEnv("QUI_GroupFrames/groupframes/raidbuffs.lua", envRB, "QUI_GroupFrames", nsRB)
    local rbEf
    for _, f in ipairs(createdRB) do if f.events.PLAYER_REGEN_DISABLED then rbEf = f end end
    rbEf.scripts.OnEvent(rbEf, "ADDON_LOADED", "QUI_GroupFrames")
    assert(#liveRB() == 1, "weaponEnchantTicker active when showSelfBuffs=true")
    local enchantTick = liveRB()[1]
    -- Seed initial enchant ID, trigger a throttle window, then expire enchant within throttle window
    enchantTick.cb()
    rbTime = 11
    rbEf.scripts.OnEvent(rbEf, "GROUP_ROSTER_UPDATE")
    mhEnchant, mhId = false, nil
    rbTime = 11.1 -- inside throttle window!
    enchantTick.cb() -- ThrottledUpdate returns false -> must NOT commit mhId=nil!
    rbTime = 13.5 -- past throttle window!
    local updateCountBefore = 0
    local origUnitClass = envRB.UnitClass
    envRB.UnitClass = function(...) updateCountBefore = updateCountBefore + 1; return origUnitClass(...) end
    enchantTick.cb() -- must detect mhId change now and update!
    assert(updateCountBefore > 0, "throttled weapon-enchant expiration must NOT be swallowed on next tick")
    rbSettings.showSelfBuffs = false
    nsRB.RaidBuffs:Refresh()
    assert(#liveRB() == 0, "showSelfBuffs=false must stop weaponEnchantTicker")

    pass("R1 edge cases: tooltip secret IsShown, castbar HookScript false, healer/death Registry & combat prune, crosshair range flag, readable instance coords, %d floor cache, raidbuffs throttle & showSelfBuffs")
end

---------------------------------------------------------------------------------
-- 13. R2 edge cases: Alt+Z close-persistence, rapid hide+reopen, retryShown throttle,
--     tooltip unreadable mid-fade, castbar failed SetAlpha retry, crosshair hideUntilOutOfRange OOC
---------------------------------------------------------------------------------
do
    local uiParent = makeBaseFrame("UIParent")
    local secretVal = {}

    -- 13a. blizzard_mover: Alt+Z preserves temporary close-persistence position,
    --      rapid hide+reopen restores layout, and persistent unreadable IsShown throttles retries.
    local createdM = {}
    local deferredM = {}
    local mailFrame = makeBaseFrame("MailFrame", uiParent)
    mailFrame.shown = true
    local mapFrame = makeBaseFrame("WorldMapFrame", uiParent)
    mapFrame.shown = true
    local probeCount = 0
    local probeUnreadable = false
    local origMailIsShown = mailFrame.IsShown
    mailFrame.IsShown = function(self)
        probeCount = probeCount + 1
        if probeUnreadable then return secretVal end
        return origMailIsShown(self)
    end
    local profileM = {
        blizzardMover = {
            enabled = true,
            positionPersistence = "close",
            frames = {
                MailFrame = { enabled = true },
                WorldMapFrame = { enabled = true, point = "CENTER", x = 88, y = -44 },
            },
        },
    }
    local envM = makeEnv({
        UIParent = uiParent,
        MailFrame = mailFrame,
        WorldMapFrame = mapFrame,
        CreateFrame = function(_, name, parent)
            local f = makeBaseFrame(name, parent)
            createdM[#createdM + 1] = f
            return f
        end,
        InCombatLockdown = function() return false end,
        IsShiftKeyDown = function() return false end,
        IsControlKeyDown = function() return false end,
        IsAltKeyDown = function() return false end,
        C_AddOns = { IsAddOnLoaded = function() return true end },
        RunNextFrame = function(fn) deferredM[#deferredM + 1] = fn end,
        C_Timer = { After = function(_, fn) deferredM[#deferredM + 1] = fn end },
        hooksecurefunc = function() end,
        wipe = function(t) for k in pairs(t) do t[k] = nil end end,
        issecretvalue = function(v) return v == secretVal end,
    })
    local nsM = makeSafeCallNS({
        Helpers = { GetProfile = function() return profileM end },
    })
    loadInEnv("modules/qol/blizzard_mover.lua", envM, "QUI", nsM)
    local mover = nsM.QUI_BlizzardMover
    mover.functions.InitDB()
    mover.functions.RegisterFrame({
        id = "MailFrame", names = { "MailFrame" }, secureFrame = true, reassertOnDrift = true, useRootHandle = true,
    })
    mover.functions.RegisterFrame({
        id = "WorldMapFrame", names = { "WorldMapFrame" }, secureFrame = true, useRootHandle = true,
    })
    local mailSentinel, mapSentinel, coordFrame
    for _, f in ipairs(createdM) do
        if f.parent == mailFrame and f.scripts.OnShow then mailSentinel = f end
        if f.parent == mapFrame and f.scripts.OnShow then mapSentinel = f end
        if f.scripts.OnUpdate then coordFrame = f end
    end
    assert(mailSentinel and mapSentinel and coordFrame, "mover sentinels and shared coordinator must exist")

    -- Alt+Z (UIParent hides while MailFrame:IsShown() stays true) must keep openPositions.MailFrame!
    mover.variables.openPositions.MailFrame = { point = "CENTER", x = 212, y = -60 }
    mailSentinel.scripts.OnHide(mailSentinel)
    mailSentinel.scripts.OnShow(mailSentinel)
    coordFrame.scripts.OnUpdate(coordFrame, 0.016)
    assert(mover.variables.openPositions.MailFrame and mover.variables.openPositions.MailFrame.x == 212,
        "Alt+Z must NOT discard temporary positionPersistence=close open position")

    -- Rapid hide + synchronous reopen before deferred flushHide runs must restore WorldMapFrame layout!
    profileM.blizzardMover.positionPersistence = "reset"
    mapFrame:ClearAllPoints()
    mapFrame:SetPoint("TOPLEFT", uiParent, "TOPLEFT", 0, 0)
    mapFrame.shown = false
    mapSentinel.scripts.OnHide(mapSentinel)
    mapFrame.shown = true
    mapSentinel.scripts.OnShow(mapSentinel)
    coordFrame.scripts.OnUpdate(coordFrame, 0.016)
    local pt, _, _, mx, my = mapFrame:GetPoint(1)
    assert(pt == "CENTER" and mx == 88 and my == -44,
        "rapid hide+reopen before flushHide must still restore saved layout")

    -- Alt+Z on WorldMapFrame (reassertOnDrift == nil) must NOT clobber Blizzard's maximized anchor!
    mapFrame:ClearAllPoints()
    mapFrame:SetPoint("TOPLEFT", uiParent, "TOPLEFT", 16, -116)
    mapSentinel.scripts.OnHide(mapSentinel)
    mapSentinel.scripts.OnShow(mapSentinel)
    coordFrame.scripts.OnUpdate(coordFrame, 0.016)
    local wpt, _, _, wx, wy = mapFrame:GetPoint(1)
    assert(wpt == "TOPLEFT" and wx == 16 and wy == -116,
        "Alt+Z on panel without reassertOnDrift must NOT reposition WorldMapFrame")

    -- Closing MailFrame while UIParent is hidden (Alt+Z walk away) must run hide cleanup & park!
    profileM.blizzardMover.positionPersistence = "close"
    mover.variables.openPositions.MailFrame = { point = "CENTER", x = 333, y = -44 }
    mailSentinel.scripts.OnHide(mailSentinel) -- ancestor hid while MailFrame.shown == true
    mailFrame.shown = false -- closes while UIParent is hidden (no child OnHide fires in WoW!)
    coordFrame.scripts.OnUpdate(coordFrame, 0.30)
    assert(mover.variables.openPositions.MailFrame == nil,
        "closing secure panel while UIParent is hidden must still run hide cleanup")
    assert(not coordFrame:IsShown(), "coordinator must park once hidden panel closes")

    -- Rapid close-mode transitions (sync hide->show and hide->show->hide) must restore Blizzard anchor & clear openPositions!
    mailFrame.shown = true
    mailFrame:ClearAllPoints()
    mailFrame:SetPoint("TOPLEFT", uiParent, "TOPLEFT", 16, -116)
    mailSentinel.scripts.OnShow(mailSentinel)
    coordFrame.scripts.OnUpdate(coordFrame, 0.016)
    -- Simulate user dragging MailFrame to custom anchor in close mode
    mover.variables.openPositions.MailFrame = { point = "CENTER", x = 250, y = -90 }
    mailFrame:ClearAllPoints()
    mailFrame:SetPoint("CENTER", uiParent, "CENTER", 250, -90)
    -- Hide -> Show -> Hide before deferred flushHide runs
    mailFrame.shown = false
    mailSentinel.scripts.OnHide(mailSentinel)
    mailFrame.shown = true
    mailSentinel.scripts.OnShow(mailSentinel)
    mailFrame.shown = false
    mailSentinel.scripts.OnHide(mailSentinel)
    for i = 1, #deferredM do deferredM[i]() end
    deferredM = {}
    local rpt, _, _, rx, ry = mailFrame:GetPoint(1)
    assert(mover.variables.openPositions.MailFrame == nil and rpt == "TOPLEFT" and rx == 16 and ry == -116,
        "rapid close-mode hide->show->hide must restore Blizzard anchor and clear openPositions")

    -- Reopen MailFrame for unreadable retryShown throttle check below
    mailFrame.shown = true
    mailSentinel.scripts.OnShow(mailSentinel)
    coordFrame.scripts.OnUpdate(coordFrame, 0.016)

    -- Persistent unreadable IsShown must throttle retryShown to ~20Hz instead of 120Hz.
    probeUnreadable = true
    probeCount = 0
    for _ = 1, 120 do
        coordFrame.scripts.OnUpdate(coordFrame, 1 / 120)
    end
    assert(probeCount <= 25,
        "persistent unreadable mover IsShown must throttle retries (expected <=25, got " .. probeCount .. ")")
    probeUnreadable = false

    -- 13b. tooltip.lua: unreadable IsShown mid-fade keeps watcher & fade state alive and finishes once readable.
    local gt = makeBaseFrame("GameTooltip", uiParent)
    gt.shown = true
    gt.alpha = 1
    gt.SetAlpha = function(self, a) self.alpha = a end
    gt.GetAlpha = function(self) return self.alpha end
    gt.GetOwner = function() return nil end
    gt.GetUnit = function() return nil, nil end
    local gtUnreadable = false
    local origGtIsShown = gt.IsShown
    gt.IsShown = function(self)
        if gtUnreadable then return secretVal end
        return origGtIsShown(self)
    end
    local createdT = {}
    local tSettings = { enabled = true, hideDelay = 0.4, fadeInCombat = false, visibility = {} }
    local envT = makeEnv({
        UIParent = uiParent,
        GameTooltip = gt,
        CreateFrame = function(_, name, parent)
            local f = makeBaseFrame(name, parent)
            createdT[#createdT + 1] = f
            return f
        end,
        TooltipDataProcessor = { AddTooltipPostCall = function() end },
        Enum = { TooltipDataType = { Spell = 1, Item = 2, Unit = 3, Macro = 4, Mount = 5, UnitAura = 6, Aura = 6 } },
        InCombatLockdown = function() return false end,
        IsShiftKeyDown = function() return false end,
        IsControlKeyDown = function() return false end,
        IsAltKeyDown = function() return false end,
        GetMouseFoci = function() return {} end,
        GetCursorPosition = function() return 0, 0 end,
        UnitExists = function() return false end,
        UnitGUID = function() return nil end,
        UnitIsPlayer = function() return false end,
        UnitClass = function() return "Warrior", "WARRIOR" end,
        RAID_CLASS_COLORS = { WARRIOR = { r = 1, g = 1, b = 1 } },
        GetActionInfo = function() return nil end,
        SetCVar = function() end,
        hooksecurefunc = function() end,
        wipe = function(t) for k in pairs(t) do t[k] = nil end end,
        issecretvalue = function(v) return v == secretVal end,
        GetTime = function() return 10 end,
        C_Timer = { After = function() end },
        WorldFrame = makeBaseFrame("WorldFrame"),
    })
    local nsT = makeSafeCallNS({
        Helpers = {
            CreateDBGetter = function() return function() return tSettings end end,
            GetModuleDB = function() return tSettings end,
            IsSecretValue = function(v) return v == secretVal end,
            HasTaintedWidgetContainer = function() return false end,
            SafeValue = function(v) return v end,
            SafeToNumber = function(v, fb) return tonumber(v) or fb end,
            SafeCompare = function(a, b) return a == b end,
            CreateStateTable = function() return setmetatable({}, { __mode = "k" }) end,
            GetCore = function() return { uiscale = 1 } end,
        },
        Registry = { Register = function() end },
    })
    loadInEnv("modules/qol/tooltip_provider.lua", envT, "QUI", nsT)
    loadInEnv("modules/qol/tooltip.lua", envT, "QUI", nsT)
    nsT.TooltipProvider:InitializeEngine()
    local gtBridge, gtWatcher
    for _, f in ipairs(createdT) do
        if f.parent == gt and f.scripts.OnShow then gtBridge = f end
        if f.scripts.OnUpdate then gtWatcher = f end
    end
    assert(gtBridge and gtWatcher, "tooltip bridge and watcher must exist")
    gtBridge.scripts.OnShow(gtBridge)
    assert(gtWatcher:IsShown(), "watcher activates on GameTooltip show")
    gtWatcher.scripts.OnUpdate(gtWatcher, 0.06) -- starts 0.4s fade
    gtWatcher.scripts.OnUpdate(gtWatcher, 0.10) -- advances fade to 0.75 alpha
    assert(gt.alpha < 1 and gt:IsShown(), "fade should reduce GameTooltip alpha")
    gtUnreadable = true
    gtWatcher.scripts.OnUpdate(gtWatcher, 0.06) -- unreadable probe mid-fade
    assert(gtWatcher:IsShown(), "unreadable visibility probe mid-fade must NOT park watcher")
    gtUnreadable = false
    gtWatcher.scripts.OnUpdate(gtWatcher, 0.35) -- becomes readable and completes fade
    assert(not gt:IsShown(), "tooltip fade must complete and hide once visibility becomes readable again")

    -- Unreadable initial GameTooltip:IsShown() at init/refresh must keep watcher alive until readable
    gt.shown = true
    gt.alpha = 1
    gtUnreadable = true
    nsT.QUI_RefreshTooltips()
    assert(gtWatcher:IsShown(), "unreadable IsShown during Refresh must keep tooltip watcher active")
    gtUnreadable = false
    gtWatcher.scripts.OnUpdate(gtWatcher, 0.06) -- starts 0.4s fade
    gtWatcher.scripts.OnUpdate(gtWatcher, 0.45) -- finishes fade and hides tooltip
    assert(not gt:IsShown(), "tooltip must fade and hide once initial unreadable visibility clears")

    -- 13c. unitframe_blizzard.lua: failed SetAlpha keeps fallback watcher active until retry succeeds.
    local cbTimers = {}
    local createdCB = {}
    local failAlpha = true
    local blizzCB = makeBaseFrame("PlayerCastingBarFrame", uiParent)
    blizzCB.Icon = makeBaseFrame("PlayerCastingBarFrameIcon", blizzCB)
    blizzCB.shown = true
    blizzCB.alpha = 1
    blizzCB.SetUnit = function() end
    blizzCB.SetAlpha = function(self, a)
        if failAlpha then error("transient SetAlpha failure") end
        self.alpha = a
    end
    local envCB = makeEnv({
        UIParent = uiParent,
        PlayerCastingBarFrame = blizzCB,
        CreateFrame = function(_, name, parent)
            local f = makeBaseFrame(name, parent)
            createdCB[#createdCB + 1] = f
            return f
        end,
        InCombatLockdown = function() return false end,
        C_Timer = { After = function(_, fn) cbTimers[#cbTimers + 1] = fn end },
        issecretvalue = function() return false end,
    })
    local nsCB = makeSafeCallNS({
        QUI_UnitFrames = {},
        Helpers = {
            CreateDBGetter = function() return function() return { player = { enabled = true, castbar = { enabled = true } } } end end,
            CreateStateTable = function() return {} end,
            DeferredHideOnShow = function() end,
            IsEditModeActive = function() return false end,
        },
    })
    loadInEnv("QUI_UnitFrames/unitframes/unitframe_blizzard.lua", envCB, "QUI", nsCB)
    nsCB.QUI_UnitFrames:HideBlizzardCastbars()
    local cbWatcher = createdCB[1]
    assert(cbWatcher:IsShown(), "failed SetAlpha suppression must keep fallback castbar watcher active")
    assert(blizzCB.alpha == 1 and blizzCB:IsShown(), "castbar remained visible on transient failure")
    failAlpha = false
    cbWatcher.scripts.OnUpdate(cbWatcher, 0.15)
    for i = 1, #cbTimers do cbTimers[i]() end
    assert(blizzCB.alpha == 0 and not blizzCB:IsShown(), "retry must suppress castbar once transient error clears")
    assert(not cbWatcher:IsShown(), "watcher must park once suppression succeeds")

    -- 13d. crosshair.lua: hideUntilOutOfRange parks range ticker out of combat.
    local timersXH, _, liveXH = makeTimerTracker()
    local xhSettings = {
        enabled = true, onlyInCombat = false, changeColorOnRange = true,
        rangeColorInCombatOnly = false, hideUntilOutOfRange = true,
        enableMeleeRangeCheck = true, enableMidRangeCheck = false,
        size = 12, thickness = 2, borderSize = 1, offsetX = 0, offsetY = 0,
        strata = "HIGH", lineColor = { 1, 1, 1, 1 }, borderColor = { 0, 0, 0, 1 },
        outOfRangeColor = { 1, 0, 0, 1 }, midRangeColor = { 1, 1, 0, 1 },
    }
    local envXH = makeEnv({
        UIParent = uiParent,
        CreateFrame = function(_, name, parent) return makeBaseFrame(name, parent) end,
        InCombatLockdown = function() return false end,
        UnitExists = function() return true end,
        UnitCanAttack = function() return true end,
        UnitIsDeadOrGhost = function() return false end,
        C_Item = { IsItemInRange = function() return true end },
        C_Timer = timersXH,
        issecretvalue = function() return false end,
    })
    local nsXH = makeSafeCallNS({
        Helpers = {
            CreateDBGetter = function() return function() return xhSettings end end,
            GetModuleSettings = function() return xhSettings end,
            GetSkinBorderColor = function() return 0, 0, 0, 1 end,
            GetSkinBgColor = function() return 0, 0, 0, 1 end,
            GetCore = function() return { Pixels = function(_, v) return v end, GetPixelSize = function() return 1 end } end,
            IsSecretValue = function() return false end,
        },
        Addon = { Pixels = function(_, v) return v end, GetPixelSize = function() return 1 end },
        Registry = { Register = function() end },
    })
    loadInEnv("modules/qol/crosshair.lua", envXH, "QUI", nsXH)
    nsXH.QUI.Crosshair.Update()
    assert(#liveXH() == 0, "hideUntilOutOfRange must park range ticker out of combat even with target")

    pass("R2 edge cases: Alt+Z close-persistence, rapid reopen, throttled retryShown, tooltip unreadable fade, castbar failed suppression retry, crosshair hideUntilOutOfRange OOC")
end

--------------------------------------------------------------------------------
-- 14. R4 Review Edge Cases: minimap init/disabled coords & upvalue, mover
--     unreadable ancestor-hide retry, tooltip disable during unreadable fade
--------------------------------------------------------------------------------
do
    -- 14a. minimap.lua: Initialize probes coords once; Refresh keeps UpdateCoordsPosition
    --      upvalue and replaces "100.8, 100.8" even when settings.enabled == false.
    local timersM, _, liveTickersM = makeTimerTracker()
    local posProbesM = 0
    local uiParentM = makeBaseFrame("UIParent")
    local minimapM = makeBaseFrame("Minimap", uiParentM)
    minimapM.ZoomIn = makeBaseFrame("ZoomIn", minimapM)
    minimapM.ZoomOut = makeBaseFrame("ZoomOut", minimapM)
    for _, k in ipairs({
        "LeftEdge", "RightEdge", "TopEdge", "BottomEdge",
        "TopLeftCorner", "TopRightCorner", "BottomLeftCorner", "BottomRightCorner",
        "Center", "backdropInfo", "BorderTop", "Background",
    }) do
        minimapM[k] = false
    end
    local mmSettings = {
        enabled = true,
        shape = "SQUARE",
        size = 180,
        borderSize = 2,
        scale = 1,
        lock = true,
        showClock = false,
        showCoords = true,
        coordPrecision = "%.1f, %.1f",
        coordUpdateInterval = 1,
        coordsConfig = {
            font = "Friz Quadrata TT", fontSize = 12, outline = "OUTLINE",
            monochrome = false, align = "RIGHT", offsetX = 0, offsetY = 0,
            color = { 1, 1, 1, 1 }, useClassColor = false,
        },
        clockConfig = {
            font = "Friz Quadrata TT", fontSize = 12, outline = "OUTLINE",
            monochrome = false, align = "LEFT", offsetX = 0, offsetY = 0,
            color = { 1, 1, 1, 1 }, useClassColor = false, timeFormat = "local",
        },
        zoneTextConfig = {
            font = "Friz Quadrata TT", fontSize = 12, outline = "OUTLINE",
            monochrome = false, align = "CENTER", offsetX = 0, offsetY = 0,
            color = { 1, 1, 1, 1 }, useClassColor = false,
        },
        showZoneText = false,
        datatextPanel = { enabled = false },
        buttonDrawer = { enabled = false },
        dungeonEye = { enabled = false },
    }
    local minimapClusterM = makeBaseFrame("MinimapCluster", uiParentM)
    minimapClusterM.ZoneTextButton = makeBaseFrame("ZoneTextButton", minimapClusterM)
    minimapClusterM.ZoneTextButton.Text = minimapClusterM.ZoneTextButton:CreateFontString()
    minimapClusterM.BorderTop = makeBaseFrame("BorderTop", minimapClusterM)
    minimapClusterM.Tracking = makeBaseFrame("Tracking", minimapClusterM)
    minimapClusterM.MailFrame = makeBaseFrame("MailFrame", minimapClusterM)
    minimapClusterM.IndicatorFrame = makeBaseFrame("IndicatorFrame", minimapClusterM)
    minimapClusterM.IndicatorFrame.MailFrame = makeBaseFrame("MailFrame", minimapClusterM.IndicatorFrame)
    minimapClusterM.IndicatorFrame.CraftingOrderFrame = makeBaseFrame("CraftingOrderFrame", minimapClusterM.IndicatorFrame)
    minimapClusterM.InstanceDifficulty = makeBaseFrame("InstanceDifficulty", minimapClusterM)
    minimapClusterM.MinimapContainer = makeBaseFrame("MinimapContainer", minimapClusterM)
    minimapClusterM.ExternalEventURLButton = makeBaseFrame("ExternalEventURLButton", minimapClusterM)
    minimapClusterM.GetExternalEventURLButton = function() return minimapClusterM.ExternalEventURLButton end
    local minimapBackdropM = makeBaseFrame("MinimapBackdrop", minimapM)
    minimapBackdropM.ExternalEventURLButton = false
    local envM = makeEnv({
        UIParent = uiParentM,
        Minimap = minimapM,
        MinimapCluster = minimapClusterM,
        MinimapBackdrop = minimapBackdropM,
        MicroMenuPositionEnum = { BottomLeft = 1, BottomRight = 2, TopLeft = 3, TopRight = 4 },
        MicroMenuContainer = makeBaseFrame("MicroMenuContainer", uiParentM),
        MicroMenu = makeBaseFrame("MicroMenu", uiParentM),
        QueueStatusButton = makeBaseFrame("QueueStatusButton", uiParentM),
        CreateFrame = function(_, name, parent) return makeBaseFrame(name, parent or uiParentM) end,
        InCombatLockdown = function() return false end,
        IsInInstance = function() return false end,
        issecurevariable = function() return false end,
        hooksecurefunc = function() end,
        LibStub = function() return nil end,
        C_Timer = timersM,
        C_Map = {
            GetBestMapForUnit = function() return 2248 end,
            GetPlayerMapPosition = function()
                posProbesM = posProbesM + 1
                return { x = 0.42, y = 0.63 }
            end,
        },
        date = function() return "00" end,
        GetTime = function() return 10 end,
    })
    local nsM = makeSafeCallNS({
        Addon = {
            db = { profile = { minimapButton = { hide = false }, general = {} } },
            SafeSetFont = function(_, fs, path) if fs and fs.SetFont then fs:SetFont(path) end end,
        },
        Helpers = {
            GetModuleDB = function() return mmSettings end,
            CreateDBGetter = function() return function() return {} end end,
            SafeToNumber = function(v, fb) return tonumber(v) or fb end,
            GetSkinBgColor = function() return 0, 0, 0, 1 end,
            GetSkinBorderColor = function() return 0, 0, 0, 1 end,
            GetWindowColors = function() return 0, 0, 0, 1 end,
        },
        LSM = { Fetch = function() return "Fonts\\FRIZQT__.TTF" end },
    })
    loadInEnv("modules/minimap/minimap.lua", envM, "QUI", nsM)
    local MM = nsM.Addon.Minimap
    -- Direct upvalue check matching minimap_cluster_relayout_test contract:
    local hasDirectUpdateCoordsPos = false
    local idx = 1
    while true do
        local name = debug.getupvalue(MM.Refresh, idx)
        if not name then break end
        if name == "UpdateCoordsPosition" then
            hasDirectUpdateCoordsPos = true
            break
        end
        idx = idx + 1
    end
    assert(hasDirectUpdateCoordsPos, "Minimap_Module:Refresh must retain UpdateCoordsPosition upvalue")

    MM:Initialize()
    assert(posProbesM == 1, "Minimap_Module:Initialize must probe coords exactly once, got " .. posProbesM)
    assert(#liveTickersM() >= 1, "coords ticker active after Initialize")

    -- Disabled minimap Refresh with showCoords=true must NOT leave "100.8, 100.8" measurement text!
    local coordsTextM
    local function findUp(fn, wanted, seen)
        seen = seen or {}
        if seen[fn] then return nil end
        seen[fn] = true
        local i = 1
        while true do
            local n, v = debug.getupvalue(fn, i)
            if not n then return nil end
            if n == wanted then return v end
            if type(v) == "function" then
                local f = findUp(v, wanted, seen)
                if f then return f end
            end
            i = i + 1
        end
    end
    coordsTextM = assert(findUp(MM.Refresh, "coordsText"))
    mmSettings.enabled = false
    posProbesM = 0
    MM:Refresh()
    assert(posProbesM == 1, "disabled minimap Refresh still replaces probe text with 1 coords read")
    assert(coordsTextM.text == "42.0, 63.0",
        "disabled minimap Refresh must replace 100.8 measurement text, got: " .. tostring(coordsTextM.text))

    -- 14b. blizzard_mover.lua: unreadable IsShown during ancestor-hide keeps parentHidden until sentinel:OnShow.
    local uiParentBM = makeBaseFrame("UIParent")
    local mapFrame = makeBaseFrame("WorldMapFrame", uiParentBM, { hidden = true })
    mapFrame.IsProtected = function() return false end
    local mapPoint = { "TOPLEFT", uiParentBM, "TOPLEFT", 16, -116 }
    mapFrame.GetNumPoints = function() return 1 end
    mapFrame.GetPoint = function() return mapPoint[1], mapPoint[2], mapPoint[3], mapPoint[4], mapPoint[5] end
    mapFrame.ClearAllPoints = function() mapPoint = nil end
    mapFrame.SetPoint = function(_, a, b, c, d, e) mapPoint = { a, b, c, d, e } end
    local mapUnreadable = false
    local mapShown = false
    local origMapIsShown = mapFrame.IsShown
    mapFrame.IsShown = function(self)
        if mapUnreadable then error("secret IsShown") end
        return mapShown
    end
    local mailFrameBM = makeBaseFrame("MailFrame", uiParentBM, { hidden = true })
    mailFrameBM.IsProtected = function() return false end
    local mailPt = { "TOPLEFT", uiParentBM, "TOPLEFT", 10, -10 }
    mailFrameBM.GetNumPoints = function() return 1 end
    mailFrameBM.GetPoint = function() return mailPt[1], mailPt[2], mailPt[3], mailPt[4], mailPt[5] end
    mailFrameBM.ClearAllPoints = function() mailPt = nil end
    mailFrameBM.SetPoint = function(_, a, b, c, d, e) mailPt = { a, b, c, d, e } end
    local mailUnreadable = false
    local mailShown = false
    local mailShownReads = 0
    mailFrameBM.IsShown = function()
        mailShownReads = mailShownReads + 1
        if mailUnreadable then error("secret IsShown") end
        return mailShown
    end
    local createdBM = {}
    local deferredBM = {}
    local moverDB = {
        enabled = true, scaleEnabled = true, positionPersistence = "close",
        moveModifier = "NONE", scaleModifier = "CTRL",
        frames = {},
    }
    local envBM = makeEnv({
        UIParent = uiParentBM,
        WorldMapFrame = mapFrame,
        MailFrame = mailFrameBM,
        CreateFrame = function(_, name, parent)
            local f = makeBaseFrame(name, parent)
            createdBM[#createdBM + 1] = f
            return f
        end,
        InCombatLockdown = function() return false end,
        RunNextFrame = function(fn) deferredBM[#deferredBM + 1] = fn end,
        C_Timer = makeTimerTracker(),
        hooksecurefunc = function() end,
        issecretvalue = function() return false end,
        canaccesstable = function() return true end,
        TooltipDataProcessor = { AddTooltipPostCall = function() end },
        Enum = { TooltipDataType = { Unit = 1, Spell = 2, Item = 3, UnitAura = 4, Aura = 4 } },
        GetTime = function() return 10 end,
    })
    local moverProfileBM = { blizzardMover = moverDB }
    local nsBM = makeSafeCallNS({
        Client = { isForever = false },
        Helpers = {
            GetModuleDB = function() return moverDB end,
            GetProfile = function() return moverProfileBM end,
            FrameMutationRestricted = function() return false end,
            CreateStateTable = function() return setmetatable({}, { __mode = "k" }) end,
            IsSecretValue = function() return false end,
        },
        Registry = { Register = function() end },
    })
    loadInEnv("modules/qol/blizzard_mover.lua", envBM, "QUI", nsBM)
    local MBM = nsBM.QUI_BlizzardMover
    MBM.functions.InitDB()
    MBM.functions.RegisterFrame({
        id = "WorldMapFrame", label = "World Map", group = "world", names = { "WorldMapFrame" },
        defaultEnabled = true, secureFrame = true, reassertOnDrift = false,
    })
    MBM.functions.RegisterFrame({
        id = "MailFrame", label = "Mail", group = "vendors", names = { "MailFrame" },
        defaultEnabled = true, secureFrame = true, reassertOnDrift = true,
    })
    MBM.functions.ApplyAll()
    local mapSentinel, mailSentinel
    for _, f in ipairs(createdBM) do
        if f.parent == mapFrame and f.scripts.OnShow then mapSentinel = f end
        if f.parent == mailFrameBM and f.scripts.OnShow then mailSentinel = f end
    end
    assert(mapSentinel and mailSentinel, "mover sentinels must exist")

    -- Open WorldMapFrame, store close-mode temporary position, then Alt+Z with unreadable IsShown!
    mapShown = true
    mapSentinel.scripts.OnShow(mapSentinel)
    local coordBM
    for _, f in ipairs(createdBM) do
        if f.scripts.OnUpdate then coordBM = f end
    end
    assert(coordBM, "mover coordinator must activate on panel show")
    for _ = 1, 6 do coordBM.scripts.OnUpdate(coordBM, 0.016) end
    mapPoint = { "CENTER", uiParentBM, "CENTER", 212, -60 }
    MBM.variables.openPositions.WorldMapFrame = { point = "CENTER", x = 212, y = -60 }
    mapUnreadable = true
    mapSentinel.scripts.OnHide(mapSentinel) -- UIParent hidden while IsShown unreadable
    mapUnreadable = false
    -- Retry resolves IsShown() == true WITHOUT sentinel:OnShow -> MUST remain in parentHidden!
    coordBM.scripts.OnUpdate(coordBM, 0.06)
    assert(coordBM:IsShown(), "coordinator must stay active in parentHidden after unreadable retry resolves true")
    -- Now user closes WorldMapFrame while UIParent is still hidden -> next 0.25s check cleans up!
    mapShown = false
    coordBM.scripts.OnUpdate(coordBM, 0.26)
    assert(MBM.variables.openPositions.WorldMapFrame == nil,
        "closing map while still ancestor-hidden after unreadable retry must clear temporary openPositions")
    assert(mapPoint and mapPoint[1] == "TOPLEFT" and mapPoint[4] == 16 and mapPoint[5] == -116,
        "closing map after unreadable ancestor-hide must restore Blizzard anchor")

    -- MailFrame: unreadable ancestor-hide retry must stay at 4 Hz (not resume 20 Hz drift polling!)
    mailShown = true
    mailSentinel.scripts.OnShow(mailSentinel)
    for _ = 1, 6 do coordBM.scripts.OnUpdate(coordBM, 0.016) end
    mailUnreadable = true
    mailSentinel.scripts.OnHide(mailSentinel)
    mailUnreadable = false
    coordBM.scripts.OnUpdate(coordBM, 0.06) -- resolves retry -> enters 4 Hz parentHidden
    mailShownReads = 0
    for _ = 1, 60 do coordBM.scripts.OnUpdate(coordBM, 1 / 60) end -- 1 full second
    assert(mailShownReads <= 5,
        "MailFrame behind ancestor after unreadable retry must stay at <=4 Hz, got " .. mailShownReads)
    mailShown = false
    coordBM.scripts.OnUpdate(coordBM, 0.26)
    assert(not coordBM:IsShown(), "coordinator parks once MailFrame closes")
    assert(origMapIsShown ~= nil)

    -- 14c. tooltip.lua: disabling tooltips during unreadable mid-fade restores GameTooltip alpha to 1.0!
    local uiParentT2 = makeBaseFrame("UIParent")
    local gt2 = makeBaseFrame("GameTooltip", uiParentT2, { hidden = false })
    gt2.owner = uiParentT2
    gt2.GetOwner = function(self) return self.owner end
    gt2.GetUnit = function() return nil, nil end
    local gt2Unreadable = false
    local gt2OrigIsShown = gt2.IsShown
    gt2.IsShown = function(self)
        if gt2Unreadable then error("secret IsShown") end
        return gt2OrigIsShown(self)
    end
    local t2Settings = { enabled = true, hideDelay = 0.5, visibility = {} }
    local createdT2 = {}
    local envT2 = makeEnv({
        UIParent = uiParentT2,
        WorldFrame = makeBaseFrame("WorldFrame"),
        GameTooltip = gt2,
        CreateFrame = function(_, name, parent)
            local f = makeBaseFrame(name, parent)
            createdT2[#createdT2 + 1] = f
            return f
        end,
        InCombatLockdown = function() return false end,
        IsShiftKeyDown = function() return false end,
        IsControlKeyDown = function() return false end,
        IsAltKeyDown = function() return false end,
        GetMouseFoci = function() return {} end,
        GetCursorPosition = function() return 0, 0 end,
        UnitExists = function() return false end,
        UnitGUID = function() return nil end,
        UnitIsPlayer = function() return false end,
        UnitClass = function() return "Warrior", "WARRIOR" end,
        RAID_CLASS_COLORS = { WARRIOR = { r = 1, g = 1, b = 1 } },
        GetActionInfo = function() return nil end,
        SetCVar = function() end,
        hooksecurefunc = function() end,
        wipe = function(t) for k in pairs(t) do t[k] = nil end end,
        issecretvalue = function() return false end,
        canaccesstable = function() return true end,
        TooltipDataProcessor = { AddTooltipPostCall = function() end },
        Enum = { TooltipDataType = { Unit = 1, Spell = 2, Item = 3, UnitAura = 4, Aura = 4 } },
        GetTime = function() return 10 end,
        C_Timer = { After = function() end },
    })
    local nsT2 = makeSafeCallNS({
        Helpers = {
            CreateDBGetter = function() return function() return t2Settings end end,
            GetModuleDB = function() return t2Settings end,
            IsSecretValue = function() return false end,
            HasTaintedWidgetContainer = function() return false end,
            SafeValue = function(v) return v end,
            SafeToNumber = function(v, fb) return tonumber(v) or fb end,
            SafeCompare = function(a, b) return a == b end,
            CreateStateTable = function() return setmetatable({}, { __mode = "k" }) end,
            GetCore = function() return { uiscale = 1 } end,
        },
        Registry = { Register = function() end },
    })
    loadInEnv("modules/qol/tooltip_provider.lua", envT2, "QUI", nsT2)
    loadInEnv("modules/qol/tooltip.lua", envT2, "QUI", nsT2)
    nsT2.TooltipProvider:InitializeEngine()
    local gt2Bridge, gt2Watcher
    for _, f in ipairs(createdT2) do
        if f.parent == gt2 and f.scripts.OnShow then gt2Bridge = f end
        if f.scripts.OnUpdate then gt2Watcher = f end
    end
    -- Path 1: disable via QUI_RefreshTooltips (SyncSpellIDWatcherState) while unreadable at 0.6 alpha
    gt2Bridge.scripts.OnShow(gt2Bridge)
    gt2Watcher.scripts.OnUpdate(gt2Watcher, 0.06) -- starts 0.5s fade
    gt2Watcher.scripts.OnUpdate(gt2Watcher, 0.20) -- 0.6 alpha
    assert(gt2.alpha < 0.9, "tooltip should be faded below 0.9 alpha, got " .. tostring(gt2.alpha))
    gt2Unreadable = true
    t2Settings.enabled = false
    nsT2.QUI_RefreshTooltips()
    assert(not gt2Watcher:IsShown(), "watcher parks on disable during unreadable fade")
    assert(gt2.alpha == 1, "SyncSpellIDWatcherState must restore alpha=1 when disabled during unreadable fade, got " .. tostring(gt2.alpha))

    -- Path 2: disable discovered during OnUpdate while unreadable at 0.6 alpha
    gt2Unreadable = false
    t2Settings.enabled = true
    nsT2.QUI_RefreshTooltips()
    gt2Bridge.scripts.OnShow(gt2Bridge)
    gt2Watcher.scripts.OnUpdate(gt2Watcher, 0.06) -- starts fade
    gt2Watcher.scripts.OnUpdate(gt2Watcher, 0.20) -- 0.6 alpha
    assert(gt2.alpha < 0.9, "tooltip should be faded again")
    gt2Unreadable = true
    t2Settings.enabled = false
    gt2Watcher.scripts.OnUpdate(gt2Watcher, 0.06)
    assert(not gt2Watcher:IsShown(), "watcher parks in OnUpdate on disable during unreadable fade")
    assert(gt2.alpha == 1, "OnUpdate must restore alpha=1 when disabled during unreadable fade, got " .. tostring(gt2.alpha))

    pass("R4 edge cases: minimap init/disabled coords & upvalue, mover unreadable ancestor-hide, tooltip unreadable disable alpha restore")
end

--------------------------------------------------------------------------------
-- 15. R5 Review Edge Cases: mover close while disabled, mover hide->show->hide
--     with unreadable IsShown, tooltip fade->hide->unreadable reshow alpha,
--     minimap IEEE-754 decimal rounding boundary (0.3125 -> 0.3126)
--------------------------------------------------------------------------------
do
    -- 15a. blizzard_mover: closing while individually disabled clears temporary openPositions;
    --      hide -> unreadable show -> hide clears stale pendingShow so parentHidden stays active.
    local uiParent15 = makeBaseFrame("UIParent")
    local map15 = makeBaseFrame("WorldMapFrame", uiParent15, { hidden = true })
    map15.IsProtected = function() return false end
    local mapPt15 = { "TOPLEFT", uiParent15, "TOPLEFT", 16, -116 }
    map15.GetNumPoints = function() return 1 end
    map15.GetPoint = function() return mapPt15[1], mapPt15[2], mapPt15[3], mapPt15[4], mapPt15[5] end
    map15.ClearAllPoints = function() mapPt15 = nil end
    map15.SetPoint = function(_, a, b, c, d, e) mapPt15 = { a, b, c, d, e } end
    local mapShown15, mapUnreadable15 = false, false
    map15.IsShown = function()
        if mapUnreadable15 then error("secret IsShown") end
        return mapShown15
    end
    local mail15 = makeBaseFrame("MailFrame", uiParent15, { hidden = true })
    mail15.IsProtected = function() return false end
    local mailPt15 = { "TOPLEFT", uiParent15, "TOPLEFT", 10, -10 }
    mail15.GetNumPoints = function() return 1 end
    mail15.GetPoint = function() return mailPt15[1], mailPt15[2], mailPt15[3], mailPt15[4], mailPt15[5] end
    mail15.ClearAllPoints = function() mailPt15 = nil end
    mail15.SetPoint = function(_, a, b, c, d, e) mailPt15 = { a, b, c, d, e } end
    local mailShown15, mailUnreadable15, mailReads15 = false, false, 0
    mail15.IsShown = function()
        mailReads15 = mailReads15 + 1
        if mailUnreadable15 then error("secret IsShown") end
        return mailShown15
    end
    local created15 = {}
    local moverDB15 = {
        enabled = true, scaleEnabled = true, positionPersistence = "close",
        moveModifier = "NONE", scaleModifier = "CTRL",
        frames = { WorldMapFrame = { enabled = true }, MailFrame = { enabled = true } },
    }
    local boot15
    local env15 = makeEnv({
        UIParent = uiParent15, WorldMapFrame = map15, MailFrame = mail15,
        CreateFrame = function(_, name, parent)
            local f = makeBaseFrame(name, parent)
            created15[#created15 + 1] = f
            return f
        end,
        C_AddOns = { IsAddOnLoaded = function() return false end },
        InCombatLockdown = function() return false end,
        RunNextFrame = function(fn) fn() end,
        C_Timer = makeTimerTracker(),
        hooksecurefunc = function() end,
        issecretvalue = function() return false end,
        GetTime = function() return 10 end,
    })
    local ns15 = makeSafeCallNS({
        Addon = { RegisterPostInitialize = function(_, fn) boot15 = fn end },
        Client = { isForever = false },
        Helpers = {
            GetModuleDB = function() return moverDB15 end,
            GetProfile = function() return { blizzardMover = moverDB15 } end,
            FrameMutationRestricted = function() return false end,
            CreateStateTable = function() return setmetatable({}, { __mode = "k" }) end,
            IsSecretValue = function() return false end,
        },
        Registry = { Register = function() end },
    })
    loadInEnv("modules/qol/blizzard_mover.lua", env15, "QUI", ns15)
    local M15 = ns15.QUI_BlizzardMover
    M15.functions.InitDB()
    M15.functions.RegisterFrame({
        id = "WorldMapFrame", label = "World Map", group = "world", names = { "WorldMapFrame" },
        defaultEnabled = true, secureFrame = true, reassertOnDrift = false,
    })
    M15.functions.RegisterFrame({
        id = "MailFrame", label = "Mail", group = "vendors", names = { "MailFrame" },
        defaultEnabled = true, secureFrame = true, reassertOnDrift = true,
    })
    M15.functions.ApplyAll()
    assert(type(boot15) == "function", "blizzard_mover must register post-initialize boot")
    boot15({})
    local mapSent15, mailSent15
    for _, f in ipairs(created15) do
        if f.parent == map15 and f.scripts.OnShow then mapSent15 = f end
        if f.parent == mail15 and f.scripts.OnShow then mailSent15 = f end
    end
    -- Open WorldMap, record close-mode temporary position, disable individual setting, close map -> MUST clear openPositions!
    mapShown15 = true
    mapSent15.scripts.OnShow(mapSent15)
    local coord15
    for _, f in ipairs(created15) do if f.scripts.OnUpdate then coord15 = f end end
    for _ = 1, 6 do coord15.scripts.OnUpdate(coord15, 0.016) end
    M15.variables.openPositions.WorldMapFrame = { point = "CENTER", x = 212, y = -60 }
    moverDB15.frames.WorldMapFrame.enabled = false
    M15.functions.ApplyAll()
    assert(mapSent15:IsShown(), "sentinel must stay shown while disabled to observe panel close")
    mapShown15 = false
    mapSent15.scripts.OnHide(mapSent15)
    assert(M15.variables.openPositions.WorldMapFrame == nil,
        "closing a panel while individually disabled must clear temporary close-mode openPositions")
    moverDB15.frames.WorldMapFrame.enabled = true
    M15.functions.ApplyAll()

    -- Unreadable ancestor hide -> show -> hide must clear stale pendingShow and keep 4 Hz monitoring!
    mapShown15 = true
    mapSent15.scripts.OnShow(mapSent15)
    for _ = 1, 6 do coord15.scripts.OnUpdate(coord15, 0.016) end
    M15.variables.openPositions.WorldMapFrame = { point = "CENTER", x = 212, y = -60 }
    mapUnreadable15 = true
    mapSent15.scripts.OnHide(mapSent15)
    mapSent15.scripts.OnShow(mapSent15) -- sets pendingShow = true while still unreadable
    mapSent15.scripts.OnHide(mapSent15) -- newer hide MUST clear pendingShow!
    mapUnreadable15 = false
    coord15.scripts.OnUpdate(coord15, 0.06)
    assert(coord15:IsShown(), "hide->show->hide while unreadable must stay in parentHidden monitoring")
    mapShown15 = false
    coord15.scripts.OnUpdate(coord15, 0.26)
    assert(M15.variables.openPositions.WorldMapFrame == nil,
        "closing map after unreadable hide->show->hide must clear temporary openPositions")

    mailShown15 = true
    mailSent15.scripts.OnShow(mailSent15)
    for _ = 1, 6 do coord15.scripts.OnUpdate(coord15, 0.016) end
    mailUnreadable15 = true
    mailSent15.scripts.OnHide(mailSent15)
    mailSent15.scripts.OnShow(mailSent15)
    mailSent15.scripts.OnHide(mailSent15)
    mailUnreadable15 = false
    coord15.scripts.OnUpdate(coord15, 0.06)
    mailReads15 = 0
    for _ = 1, 60 do coord15.scripts.OnUpdate(coord15, 1 / 60) end
    assert(mailReads15 <= 5,
        "MailFrame after unreadable hide->show->hide must stay at <=4 Hz, got " .. mailReads15)
    mailShown15 = false
    coord15.scripts.OnUpdate(coord15, 0.26)

    -- 15d. Disabled Alt+Z cycle (ancestor hide -> ancestor show while disabled -> re-enable while open)
    --      must NOT leave stale parentHidden/retryShown flags (WorldMap stays 0 Hz, Mail drift reasserts)!
    mapShown15 = true
    mapSent15.scripts.OnShow(mapSent15)
    for _ = 1, 6 do coord15.scripts.OnUpdate(coord15, 0.016) end
    moverDB15.frames.WorldMapFrame.enabled = false
    M15.functions.UpdateHandleState("WorldMapFrame")
    mapSent15.scripts.OnHide(mapSent15) -- ancestor hid while root stayed shown (sets parentHidden=true)
    mapSent15.scripts.OnShow(mapSent15) -- ancestor returned while disabled (MUST clear parentHidden!)
    moverDB15.frames.WorldMapFrame.enabled = true
    M15.functions.UpdateHandleState("WorldMapFrame")
    assert(not coord15:IsShown(), "WorldMapFrame after disabled Alt+Z cycle must stay parked (0 Hz)")
    mapShown15 = false
    mapSent15.scripts.OnHide(mapSent15)

    -- 15e. Disabled close-persistence panel closed while unreadable, then re-enabled via TryHookEntry
    --      while closed -> must reconcile closed root and NOT reapply expired openPositions!
    mapShown15 = true
    mapSent15.scripts.OnShow(mapSent15)
    for _ = 1, 6 do coord15.scripts.OnUpdate(coord15, 0.016) end
    M15.variables.openPositions.WorldMapFrame = { point = "CENTER", x = 212, y = -60 }
    moverDB15.frames.WorldMapFrame.enabled = false
    M15.functions.UpdateHandleState("WorldMapFrame")
    mapUnreadable15 = true
    mapSent15.scripts.OnHide(mapSent15) -- closed while unreadable -> openPositions still present
    mapShown15 = false
    mapUnreadable15 = false
    local mapApplied15 = false
    local origMapSP15 = map15.SetPoint
    map15.SetPoint = function(self, ...)
        mapApplied15 = true
        return origMapSP15(self, ...)
    end
    moverDB15.frames.WorldMapFrame.enabled = true
    M15.functions.TryHookEntry("WorldMapFrame")
    map15.SetPoint = origMapSP15
    assert(M15.variables.openPositions.WorldMapFrame == nil and not mapApplied15,
        "re-enabling a confirmed closed panel via TryHookEntry must clear expired openPositions before applyFrameSettings")

    -- 15e2. Re-enabling a disabled close-persistence panel while IsShown() remains unreadable
    --       must neither apply expired openPositions nor overwrite Blizzard's anchor once closed!
    for _, resolvePath in ipairs({ "refresh", "tick" }) do
        local deferredE2 = {}
        local origRunNextE2 = env15.RunNextFrame
        env15.RunNextFrame = function(fn) deferredE2[#deferredE2 + 1] = fn end
        mapShown15 = true
        mapSent15.scripts.OnShow(mapSent15)
        for _ = 1, 6 do coord15.scripts.OnUpdate(coord15, 0.016) end
        M15.variables.openPositions.WorldMapFrame = { point = "CENTER", x = 212, y = -60 }
        moverDB15.frames.WorldMapFrame.enabled = false
        M15.functions.UpdateHandleState("WorldMapFrame")
        mapUnreadable15 = true
        mapSent15.scripts.OnHide(mapSent15) -- closed while disabled & unreadable
        mapShown15 = false
        -- Blizzard places WorldMapFrame at a fresh anchor while disabled
        map15:ClearAllPoints()
        map15:SetPoint("TOPLEFT", uiParent15, "TOPLEFT", 44, -88)
        local mapSetCallsE2 = 0
        local origMapSPE2 = map15.SetPoint
        map15.SetPoint = function(self, ...)
            mapSetCallsE2 = mapSetCallsE2 + 1
            return origMapSPE2(self, ...)
        end
        moverDB15.frames.WorldMapFrame.enabled = true
        M15.functions.RefreshEntry("WorldMapFrame") -- IsShown() STILL unreadable!
        mapUnreadable15 = false
        if resolvePath == "refresh" then
            M15.functions.RefreshEntry("WorldMapFrame")
        else
            coord15.scripts.OnUpdate(coord15, 0.06)
        end
        for i = 1, #deferredE2 do deferredE2[i]() end
        map15.SetPoint = origMapSPE2
        env15.RunNextFrame = origRunNextE2
        local ptE2, _, _, xE2, yE2 = map15:GetPoint()
        assert(mapSetCallsE2 == 0 and M15.variables.openPositions.WorldMapFrame == nil
            and ptE2 == "TOPLEFT" and xE2 == 44 and yE2 == -88,
            "re-enabling while unreadable then confirming close (" .. resolvePath
                .. ") must not write expired or stale Blizzard anchor, got calls=" .. mapSetCallsE2
                .. " pt=" .. tostring(ptE2) .. " " .. tostring(xE2) .. "," .. tostring(yE2))

        -- 15e2-regen: combat-deferred pendingApply queued before disable must NOT drain
        -- expired openPositions on PLAYER_REGEN_ENABLED while deferApplyUntilVisibility is set!
        local deferredRegen = {}
        env15.RunNextFrame = function(fn) deferredRegen[#deferredRegen + 1] = fn end
        mapShown15 = true
        mapSent15.scripts.OnShow(mapSent15)
        for _ = 1, 6 do coord15.scripts.OnUpdate(coord15, 0.016) end
        M15.variables.openPositions.WorldMapFrame = { point = "CENTER", x = 212, y = -60 }
        M15.functions.deferApply(map15, M15.functions.GetEntryForFrameName("WorldMapFrame"))
        moverDB15.frames.WorldMapFrame.enabled = false
        M15.functions.UpdateHandleState("WorldMapFrame")
        mapUnreadable15 = true
        mapSent15.scripts.OnHide(mapSent15)
        mapShown15 = false
        map15:ClearAllPoints()
        map15:SetPoint("TOPLEFT", uiParent15, "TOPLEFT", 55, -77)
        local regenCalls = 0
        map15.SetPoint = function(self, ...)
            regenCalls = regenCalls + 1
            return origMapSPE2(self, ...)
        end
        moverDB15.frames.WorldMapFrame.enabled = true
        M15.functions.RefreshEntry("WorldMapFrame") -- sets deferApplyUntilVisibility=true
        -- Simulate PLAYER_REGEN_ENABLED draining pendingApply while IsShown() is still unreadable
        assert(ns15.CombatQueue.IsPending("BlizzardMover"), "deferApply must queue for combat end")
        ns15.testCombatQueue.CombatEnd()
        assert(M15.variables.pendingApply[map15] ~= nil, "panel upkeep stays out of the frame combat ends on")
        ns15.testCombatQueue.FlushDeferred()
        assert(M15.variables.pendingApply[map15] == nil,
            "the frames after PLAYER_REGEN_ENABLED must drain pendingApply")
        mapUnreadable15 = false
        if resolvePath == "refresh" then
            M15.functions.RefreshEntry("WorldMapFrame")
        else
            coord15.scripts.OnUpdate(coord15, 0.06)
        end
        for i = 1, #deferredRegen do deferredRegen[i]() end
        map15.SetPoint = origMapSPE2
        env15.RunNextFrame = origRunNextE2
        local ptR, _, _, xR, yR = map15:GetPoint()
        assert(regenCalls == 0 and M15.variables.openPositions.WorldMapFrame == nil
            and ptR == "TOPLEFT" and xR == 55 and yR == -77,
            "PLAYER_REGEN_ENABLED pendingApply drain (" .. resolvePath
                .. ") must honor deferApplyUntilVisibility, got calls=" .. regenCalls
                .. " pt=" .. tostring(ptR) .. " " .. tostring(xR) .. "," .. tostring(yR))
    end

    -- 15g. Calling RefreshEntry while a close-persistence panel has pending deferred hide cleanup
    --      must preserve needsHideCleanup so flushHide still restores original Blizzard anchor (TOPLEFT 10,-10)!
    local deferred15g = {}
    local origRunNext15 = env15.RunNextFrame
    env15.RunNextFrame = function(fn) deferred15g[#deferred15g + 1] = fn end
    mailShown15 = true
    mailSent15.scripts.OnShow(mailSent15)
    for _ = 1, 6 do coord15.scripts.OnUpdate(coord15, 0.016) end
    M15.variables.openPositions.MailFrame = { point = "CENTER", x = 250, y = -90 }
    mail15:ClearAllPoints()
    mail15:SetPoint("CENTER", uiParent15, "CENTER", 250, -90)
    mailShown15 = false
    mailSent15.scripts.OnHide(mailSent15) -- queues deferred hide cleanup (needsHideCleanup=true)
    M15.functions.RefreshEntry("MailFrame") -- same-frame refresh MUST NOT cancel needsHideCleanup!
    for i = 1, #deferred15g do deferred15g[i]() end
    deferred15g = {}
    local pt15g, _, _, x15g, y15g = mail15:GetPoint()
    assert(pt15g == "TOPLEFT" and x15g == 10 and y15g == -10,
        "same-frame RefreshEntry must not cancel deferred hide anchor restore, got " .. tostring(pt15g))

    -- 15h. Active MailFrame closed during unreadable OnHide OR behind hidden ancestor, then RefreshEntry runs:
    --      deferred hide cleanup MUST still restore original Blizzard anchor (TOPLEFT 10,-10)!
    for _, mode in ipairs({ "unreadable", "ancestorHidden" }) do
        mailShown15 = true
        mailSent15.scripts.OnShow(mailSent15)
        for _ = 1, 6 do coord15.scripts.OnUpdate(coord15, 0.016) end
        M15.variables.openPositions.MailFrame = { point = "CENTER", x = 250, y = -90 }
        mail15:ClearAllPoints()
        mail15:SetPoint("CENTER", uiParent15, "CENTER", 250, -90)
        if mode == "unreadable" then
            mailUnreadable15 = true
            mailSent15.scripts.OnHide(mailSent15) -- sets retryShown=true while active & wasShown=true
            mailShown15 = false
            mailUnreadable15 = false
        else
            mailSent15.scripts.OnHide(mailSent15) -- sets parentHidden=true while active & wasShown=true
            mailShown15 = false -- closes behind hidden ancestor
        end
        M15.functions.RefreshEntry("MailFrame")
        for i = 1, #deferred15g do deferred15g[i]() end
        deferred15g = {}
        local ptH, _, _, xH, yH = mail15:GetPoint()
        assert(ptH == "TOPLEFT" and xH == 10 and yH == -10,
            "RefreshEntry after " .. mode .. " close must restore TOPLEFT 10,-10, got " .. tostring(ptH))
    end

    -- 15h2. RefreshEntry while an active panel is open behind a hidden ancestor (Alt+Z)
    --       must preserve activeHidePending so a subsequent close + RefreshEntry before the
    --       4 Hz poll still restores Blizzard's anchor (TOPLEFT 10,-10)!
    mailShown15 = true
    mailSent15.scripts.OnShow(mailSent15)
    for _ = 1, 6 do coord15.scripts.OnUpdate(coord15, 0.016) end
    M15.variables.openPositions.MailFrame = { point = "CENTER", x = 250, y = -90 }
    mail15:ClearAllPoints()
    mail15:SetPoint("CENTER", uiParent15, "CENTER", 250, -90)
    mailSent15.scripts.OnHide(mailSent15) -- Alt+Z ancestor hide while open (parentHidden=true, activeHidePending=true)
    M15.functions.RefreshEntry("MailFrame") -- mid-Alt+Z refresh reads IsShown()==true; MUST keep activeHidePending!
    mailShown15 = false -- MailFrame closes behind hidden UIParent
    M15.functions.RefreshEntry("MailFrame") -- second refresh before 4 Hz tick
    for i = 1, #deferred15g do deferred15g[i]() end
    deferred15g = {}
    local pt15h2, _, _, x15h2, y15h2 = mail15:GetPoint()
    assert(pt15h2 == "TOPLEFT" and x15h2 == 10 and y15h2 == -10,
        "mid-Alt+Z RefreshEntry must preserve activeHidePending across subsequent close, got " .. tostring(pt15h2))

    -- 15h3. Retry recovery under parentHidden (disable Mail -> unreadable ancestor hide -> re-enable
    --       -> coordinator resolves shown -> subsequent close + RefreshEntry before 4 Hz tick)
    --       must arm activeHidePending and restore Blizzard's anchor (TOPLEFT 10,-10)!
    mailShown15 = true
    mailSent15.scripts.OnShow(mailSent15)
    for _ = 1, 6 do coord15.scripts.OnUpdate(coord15, 0.016) end
    M15.variables.openPositions.MailFrame = { point = "CENTER", x = 250, y = -90 }
    mail15:ClearAllPoints()
    mail15:SetPoint("CENTER", uiParent15, "CENTER", 250, -90)
    moverDB15.frames.MailFrame.enabled = false
    M15.functions.UpdateHandleState("MailFrame")
    mailUnreadable15 = true
    mailSent15.scripts.OnHide(mailSent15) -- unreadable ancestor hide while disabled
    moverDB15.frames.MailFrame.enabled = true
    M15.functions.RefreshEntry("MailFrame")
    mailUnreadable15 = false
    coord15.scripts.OnUpdate(coord15, 0.06) -- retry confirms root is still shown behind hidden ancestor
    mailShown15 = false -- Mail closes behind hidden ancestor
    M15.functions.RefreshEntry("MailFrame") -- refresh before 4 Hz tick
    for i = 1, #deferred15g do deferred15g[i]() end
    deferred15g = {}
    local pt15h3, _, _, x15h3, y15h3 = mail15:GetPoint()
    assert(pt15h3 == "TOPLEFT" and x15h3 == 10 and y15h3 == -10,
        "retry recovery confirming shown under parentHidden must arm activeHidePending, got " .. tostring(pt15h3))

    -- 15h4. Disabling and re-enabling a panel while its ancestor stays hidden (Alt+Z) must
    --       stay parked while disabled (0 Hz) yet preserve parentHidden on re-enable so closing
    --       behind the hidden ancestor still clears expired openPositions!
    mapShown15 = true
    mapSent15.scripts.OnShow(mapSent15)
    for _ = 1, 6 do coord15.scripts.OnUpdate(coord15, 0.016) end
    M15.variables.openPositions.WorldMapFrame = { point = "CENTER", x = 212, y = -60 }
    mapSent15.scripts.OnHide(mapSent15) -- Alt+Z hides ancestor while WorldMap stays open
    moverDB15.frames.WorldMapFrame.enabled = false
    M15.functions.UpdateHandleState("WorldMapFrame")
    assert(not coord15:IsShown(), "disabled panel behind hidden ancestor must stay parked (0 Hz)")
    moverDB15.frames.WorldMapFrame.enabled = true
    M15.functions.RefreshEntry("WorldMapFrame") -- ancestor STILL hidden
    assert(coord15:IsShown(), "re-enabled panel behind hidden ancestor must resume 4 Hz parentHidden monitoring")
    mapShown15 = false -- closes behind hidden ancestor
    coord15.scripts.OnUpdate(coord15, 0.26)
    for i = 1, #deferred15g do deferred15g[i]() end
    deferred15g = {}
    assert(M15.variables.openPositions.WorldMapFrame == nil,
        "closing re-enabled panel behind hidden ancestor must clear expired openPositions")

    -- 15i. RefreshEntry during opening (pendingShow=true) must preserve wasShown=false so first
    --      coordinator tick still detects becameShown and reasserts saved position after Blizzard reset!
    moverDB15.positionPersistence = "reset"
    moverDB15.frames.WorldMapFrame.point = "CENTER"
    moverDB15.frames.WorldMapFrame.x = 180
    moverDB15.frames.WorldMapFrame.y = -45
    mapShown15 = true
    mapSent15.scripts.OnShow(mapSent15) -- pendingShow=true, wasShown still false
    M15.functions.RefreshEntry("WorldMapFrame") -- MUST NOT set wasShown=true while pendingShow!
    map15:ClearAllPoints()
    map15:SetPoint("TOPLEFT", uiParent15, "TOPLEFT", 16, -116) -- Blizzard resets anchor before tick 1
    coord15.scripts.OnUpdate(coord15, 0.016)
    local pt15i, _, _, x15i, y15i = map15:GetPoint()
    assert(pt15i == "CENTER" and x15i == 180 and y15i == -45,
        "RefreshEntry during pendingShow must keep becameShown reassert active, got " .. tostring(pt15i))
    moverDB15.positionPersistence = "close"
    moverDB15.frames.WorldMapFrame.point = nil
    moverDB15.frames.WorldMapFrame.x = nil
    moverDB15.frames.WorldMapFrame.y = nil
    mapShown15 = false
    mapSent15.scripts.OnHide(mapSent15)
    for i = 1, #deferred15g do deferred15g[i]() end
    env15.RunNextFrame = origRunNext15

    -- 15b. tooltip.lua: fade -> hide -> unreadable re-show -> readable restores alpha 1.0!
    local gt15 = makeBaseFrame("GameTooltip", uiParent15, { hidden = false })
    gt15.owner = uiParent15
    gt15.GetOwner = function(self) return self.owner end
    gt15.GetUnit = function() return nil, nil end
    local gt15Unreadable = false
    local gt15OrigShown = gt15.IsShown
    gt15.IsShown = function(self)
        if gt15Unreadable then error("secret IsShown") end
        return gt15OrigShown(self)
    end
    local t15Settings = { enabled = true, hideDelay = 0.5, visibility = {} }
    local createdT15 = {}
    local envT15 = makeEnv({
        UIParent = uiParent15, WorldFrame = makeBaseFrame("WorldFrame"), GameTooltip = gt15,
        CreateFrame = function(_, name, parent)
            local f = makeBaseFrame(name, parent)
            createdT15[#createdT15 + 1] = f
            return f
        end,
        InCombatLockdown = function() return false end,
        IsShiftKeyDown = function() return false end,
        IsControlKeyDown = function() return false end,
        IsAltKeyDown = function() return false end,
        GetMouseFoci = function() return { gt15 } end,
        GetCursorPosition = function() return 0, 0 end,
        UnitExists = function() return false end,
        UnitGUID = function() return nil end,
        UnitIsPlayer = function() return false end,
        UnitClass = function() return "Warrior", "WARRIOR" end,
        RAID_CLASS_COLORS = { WARRIOR = { r = 1, g = 1, b = 1 } },
        GetActionInfo = function() return nil end,
        SetCVar = function() end,
        hooksecurefunc = function() end,
        wipe = function(t) for k in pairs(t) do t[k] = nil end end,
        issecretvalue = function() return false end,
        canaccesstable = function() return true end,
        TooltipDataProcessor = { AddTooltipPostCall = function() end },
        Enum = { TooltipDataType = { Unit = 1, Spell = 2, Item = 3, UnitAura = 4, Aura = 4 } },
        GetTime = function() return 10 end,
        C_Timer = { After = function() end },
    })
    local nsT15 = makeSafeCallNS({
        Helpers = {
            CreateDBGetter = function() return function() return t15Settings end end,
            GetModuleDB = function() return t15Settings end,
            IsSecretValue = function() return false end,
            HasTaintedWidgetContainer = function() return false end,
            SafeValue = function(v) return v end,
            SafeToNumber = function(v, fb) return tonumber(v) or fb end,
            SafeCompare = function(a, b) return a == b end,
            CreateStateTable = function() return setmetatable({}, { __mode = "k" }) end,
            GetCore = function() return { uiscale = 1 } end,
        },
        Registry = { Register = function() end },
    })
    loadInEnv("modules/qol/tooltip_provider.lua", envT15, "QUI", nsT15)
    loadInEnv("modules/qol/tooltip.lua", envT15, "QUI", nsT15)
    nsT15.TooltipProvider:InitializeEngine()
    local gt15Bridge, gt15Watcher
    for _, f in ipairs(createdT15) do
        if f.parent == gt15 and f.scripts.OnShow then gt15Bridge = f end
        if f.scripts.OnUpdate then gt15Watcher = f end
    end
    -- Start fade (set MouseFoci away from tooltip), hide mid-fade at ~0.48 alpha, then re-show while unreadable!
    envT15.GetMouseFoci = function() return {} end
    gt15Bridge.scripts.OnShow(gt15Bridge)
    gt15Watcher.scripts.OnUpdate(gt15Watcher, 0.06) -- starts 0.5s fade
    gt15Watcher.scripts.OnUpdate(gt15Watcher, 0.26) -- ~0.48 alpha
    assert(gt15.alpha < 0.6, "tooltip should be faded below 0.6")
    -- Hide mid-fade -> alpha restored immediately
    gt15.shown = false
    gt15Bridge.scripts.OnHide(gt15Bridge)
    assert(gt15.alpha == 1, "hiding a fading tooltip must restore alpha=1, got " .. tostring(gt15.alpha))
    -- Even if alpha were externally left at 0.48 and re-shown while IsShown() is unreadable,
    -- becoming readable while hovering restores alpha=1!
    gt15.alpha = 0.48
    gt15.shown = true
    gt15Unreadable = true
    envT15.UnitExists = function(u) return u == "mouseover" end
    gt15Bridge.scripts.OnShow(gt15Bridge)
    gt15Unreadable = false
    gt15Watcher.scripts.OnUpdate(gt15Watcher, 0.06)
    assert(gt15.alpha == 1, "tooltip must restore alpha=1 once readable after unreadable re-show, got " .. tostring(gt15.alpha))

    -- 15f. Fade completion when IsShown() turns unreadable between probes must still restore alpha=1!
    envT15.UnitExists = function() return false end
    gt15Bridge.scripts.OnShow(gt15Bridge)
    gt15Watcher.scripts.OnUpdate(gt15Watcher, 0.06) -- starts 0.5s fade (elapsed=0.06, alpha=0.88)
    gt15Watcher.scripts.OnUpdate(gt15Watcher, 0.40) -- elapsed=0.46, alpha=0.08, resets visibility timer
    assert(gt15.alpha < 0.1, "tooltip should be near-transparent right before fade completion, got " .. tostring(gt15.alpha))
    gt15Unreadable = true -- IsShown() becomes unreadable right on completion tick (dt < 0.05)
    gt15Watcher.scripts.OnUpdate(gt15Watcher, 0.045)
    assert(gt15.alpha == 1, "fade completion while IsShown() is unreadable must still restore alpha=1, got " .. tostring(gt15.alpha))
    gt15Unreadable = false

    -- 15c. minimap.lua: IEEE-754 half-to-even boundary (0.3125 -> 0.3126 with "%.1f, %.1f") updates display!
    local timersM15, _, liveM15 = makeTimerTracker()
    local x15, y15 = 0.3125, 0.50
    local mm15 = makeBaseFrame("Minimap", uiParent15)
    mm15.ZoomIn, mm15.ZoomOut = makeBaseFrame("ZI15", mm15), makeBaseFrame("ZO15", mm15)
    local mm15Settings = {
        enabled = true, shape = "SQUARE", size = 180, borderSize = 2, scale = 1, lock = true,
        showClock = false, showCoords = true, coordPrecision = "%.1f, %.1f", coordUpdateInterval = 1,
        coordsConfig = { font = "F", fontSize = 12, outline = "OUTLINE", align = "RIGHT", offsetX = 0, offsetY = 0, color = { 1, 1, 1, 1 } },
        clockConfig = { font = "F", fontSize = 12, outline = "OUTLINE", align = "LEFT", offsetX = 0, offsetY = 0, color = { 1, 1, 1, 1 } },
        zoneTextConfig = { font = "F", fontSize = 12, outline = "OUTLINE", align = "CENTER", offsetX = 0, offsetY = 0, color = { 1, 1, 1, 1 } },
        showZoneText = false, datatextPanel = { enabled = false }, buttonDrawer = { enabled = false }, dungeonEye = { enabled = false },
    }
    local envM15 = makeEnv({
        UIParent = uiParent15, Minimap = mm15, MinimapCluster = makeBaseFrame("MC15", uiParent15),
        MinimapBackdrop = makeBaseFrame("MB15", mm15),
        MicroMenuPositionEnum = { BottomLeft = 1 }, MicroMenuContainer = makeBaseFrame("MMC15", uiParent15),
        MicroMenu = makeBaseFrame("MM15", uiParent15), QueueStatusButton = makeBaseFrame("QSB15", uiParent15),
        CreateFrame = function(_, name, parent) return makeBaseFrame(name, parent or uiParent15) end,
        InCombatLockdown = function() return false end,
        IsInInstance = function() return false end,
        issecurevariable = function() return false end,
        hooksecurefunc = function() end, LibStub = function() return nil end,
        C_Timer = timersM15,
        C_Map = {
            GetBestMapForUnit = function() return 2248 end,
            GetPlayerMapPosition = function() return { x = x15, y = y15 } end,
        },
        date = function() return "00" end, GetTime = function() return 10 end,
    })
    local nsM15 = makeSafeCallNS({
        Addon = { db = { profile = { minimapButton = { hide = false }, general = {} } }, SafeSetFont = function() end },
        Helpers = {
            GetModuleDB = function() return mm15Settings end,
            CreateDBGetter = function() return function() return {} end end,
            SafeToNumber = function(v, fb) return tonumber(v) or fb end,
            GetSkinBgColor = function() return 0, 0, 0, 1 end,
            GetSkinBorderColor = function() return 0, 0, 0, 1 end,
            GetWindowColors = function() return 0, 0, 0, 1 end,
        },
        LSM = { Fetch = function() return "Fonts\\FRIZQT__.TTF" end },
    })
    loadInEnv("modules/minimap/minimap.lua", envM15, "QUI", nsM15)
    local function findUp15(fn, wanted, seen)
        seen = seen or {}
        if seen[fn] then return nil end
        seen[fn] = true
        for i = 1, 200 do
            local n, v = debug.getupvalue(fn, i)
            if not n then return nil end
            if n == wanted then return v end
            if type(v) == "function" then
                local r = findUp15(v, wanted, seen)
                if r then return r end
            end
        end
    end
    local createC15 = assert(findUp15(nsM15.Addon.Minimap.Initialize, "CreateCoords"))
    local updateC15 = assert(findUp15(nsM15.Addon.Minimap.Initialize, "UpdateCoordsPosition"))
    createC15()
    local cText15 = assert(findUp15(updateC15, "coordsText"))
    nsM15.Addon.Minimap._SyncCoordsTicker()
    assert(cText15.text == "31.2, 50.0", "0.3125 should display 31.2, 50.0, got " .. tostring(cText15.text))
    x15 = 0.3126
    liveM15()[1].cb()
    assert(cText15.text == "31.3, 50.0", "0.3125 -> 0.3126 must update display to 31.3, 50.0, got " .. tostring(cText15.text))

    pass("R5/R6 edge cases: mover close-while-disabled, disabled Alt+Z, expired TryHookEntry, tooltip unreadable reshow & fade-end alpha, minimap decimal tie rounding")
end

print(string.format("OK: perf_10_pollers_test (%d/15 suites passed)", passed))
