-- tools/perf_tests/perf_04_skinning_test.lua
-- Run: luajit tools/perf_tests/perf_04_skinning_test.lua
--
-- Regression & performance verification for Optimization #04:
-- Skinning Lazy Loading & ADDON_LOADED Hook Consolidation.

local unpack = unpack or table.unpack

local function noop() end

local function CreateHarness(opts)
    opts = opts or {}

    local createdFrames = {}
    local addonLoadedFrames = {}
    local hookCalls = {}
    local loadAddOnCalls = {}
    local tickers = {}
    local pendingTimers = {}
    local loadedAddons = {}
    for k, v in pairs(opts.loadedAddons or {}) do
        loadedAddons[k] = v
    end

    local inCombat = opts.inCombat == true

    local widgetMeta = {}
    widgetMeta.__index = function(self, key)
        if key == "RegisterEvent" then
            return function(f, ev)
                f._events[ev] = true
                if ev == "ADDON_LOADED" then
                    addonLoadedFrames[f] = true
                end
            end
        elseif key == "UnregisterEvent" then
            return function(f, ev)
                f._events[ev] = nil
            end
        elseif key == "UnregisterAllEvents" then
            return function(f)
                for k in pairs(f._events) do f._events[k] = nil end
            end
        elseif key == "RegisterUnitEvent" then
            return function(f, ev)
                f._events[ev] = true
            end
        elseif key == "SetScript" then
            return function(f, name, fn) f._scripts[name] = fn end
        elseif key == "GetScript" then
            return function(f, name) return f._scripts[name] end
        elseif key == "HookScript" then
            return function(f, name, fn)
                f._hooks[name] = f._hooks[name] or {}
                f._hooks[name][#f._hooks[name] + 1] = fn
            end
        elseif key == "CreateTexture" then
            return function(f)
                local t = setmetatable({ _isTexture = true, _alpha = 1, _shown = true, _events = {}, _scripts = {}, _hooks = {} }, widgetMeta)
                f._regions[#f._regions + 1] = t
                return t
            end
        elseif key == "CreateFontString" then
            return function(f)
                local fs = setmetatable({ _isFS = true, _alpha = 1, _shown = true, _events = {}, _scripts = {}, _hooks = {} }, widgetMeta)
                f._regions[#f._regions + 1] = fs
                return fs
            end
        elseif key == "GetRegions" then
            return function(f) return unpack(f._regions) end
        elseif key == "GetChildren" then
            return function(f) return unpack(f._children) end
        elseif key == "GetName" then
            return function(f) return f._name end
        elseif key == "GetParent" then
            return function(f) return f._parent end
        elseif key == "IsObjectType" then
            return function(f, kind)
                if kind == "Texture" then return f._isTexture == true end
                if kind == "FontString" then return f._isFS == true end
                return f._kind == kind
            end
        elseif key == "GetObjectType" then
            return function(f) return f._kind or "Frame" end
        elseif key == "GetFrameLevel" then
            return function(f) return f._level or 1 end
        elseif key == "SetFrameLevel" then
            return function(f, lvl) f._level = lvl end
        elseif key == "SetFrameStrata" then
            return function(f, s) f._strata = s end
        elseif key == "GetFrameStrata" then
            return function(f) return f._strata or "MEDIUM" end
        elseif key == "Show" then
            return function(f)
                local wasShown = f._shown == true
                f._shown = true
                if not wasShown then
                    if f._scripts.OnShow then f._scripts.OnShow(f) end
                    if f._hooks.OnShow then
                        for _, fn in ipairs(f._hooks.OnShow) do fn(f) end
                    end
                end
            end
        elseif key == "Hide" then
            return function(f)
                local wasShown = f._shown == true
                f._shown = false
                if wasShown then
                    if f._scripts.OnHide then f._scripts.OnHide(f) end
                    if f._hooks.OnHide then
                        for _, fn in ipairs(f._hooks.OnHide) do fn(f) end
                    end
                end
            end
        elseif key == "SetShown" then
            return function(f, v)
                if v then f:Show() else f:Hide() end
            end
        elseif key == "IsShown" then
            return function(f) return f._shown == true end
        elseif key == "SetAlpha" then
            return function(f, a) f._alpha = a end
        elseif key == "GetAlpha" then
            return function(f) return f._alpha or 1 end
        elseif key == "IsForbidden" then
            return function() return false end
        elseif key == "GetFont" then
            return function() return "Fonts\\FRIZQT__.TTF", 12, "" end
        elseif key == "GetText" then
            return function(f) return f._text end
        elseif key == "SetText" then
            return function(f, text) f._text = text end
        elseif key == "GetWidth" then
            return function(f) return f._w or 100 end
        elseif key == "GetHeight" then
            return function(f) return f._h or 30 end
        elseif key == "GetEffectiveScale" then
            return function() return 1 end
        elseif key == "SetSize" then
            return function(f, w, h) f._w, f._h = w, h end
        elseif key == "SetWidth" then
            return function(f, w) f._w = w end
        elseif key == "SetHeight" then
            return function(f, h) f._h = h end
        elseif key == "ClearAllPoints" or key == "SetPoint" or key == "SetAllPoints"
            or key == "SetBackdrop" or key == "SetBackdropColor" or key == "SetBackdropBorderColor"
            or key == "SetTexture" or key == "SetColorTexture" or key == "SetVertexColor"
            or key == "SetTexCoord" or key == "SetBlendMode" or key == "SetSnapToPixelGrid"
            or key == "SetTexelSnappingBias" or key == "SetDrawLayer" or key == "SetFont"
            or key == "SetFontObject" or key == "SetTextColor" or key == "SetShadowOffset"
            or key == "SetShadowColor" or key == "SetJustifyH" or key == "SetJustifyV"
            or key == "SetWordWrap" or key == "SetNormalFontObject" or key == "SetHighlightFontObject"
            or key == "SetDisabledFontObject" or key == "EnableMouse" or key == "SetMovable"
            or key == "SetClampedToScreen" or key == "RegisterForDrag" or key == "StartMoving"
            or key == "StopMovingOrSizing" or key == "SetClipsChildren" or key == "SetIgnoreParentAlpha"
            or key == "SetIgnoreParentScale" or key == "SetAtlas" or key == "SetScale"
            or key == "SetDesaturated" or key == "SetStatusBarTexture" or key == "SetStatusBarColor"
            or key == "SetSubSystemAnchorPriority" or key == "AddMaskTexture" or key == "RemoveMaskTexture"
            or key == "SetMask" or key == "SetEnabled" or key == "SetFormattedText"
            or key == "SetPushedTextOffset" or key == "SetTextInsets" or key == "SetAutoFocus" then
            return noop
        end
        return nil
    end

    local function NewFrame(kind, name, parent)
        local f = setmetatable({
            _kind = kind or "Frame",
            _name = name,
            _parent = parent,
            _events = {},
            _scripts = {},
            _hooks = {},
            _regions = {},
            _children = {},
            _shown = true,
            _level = 5,
        }, widgetMeta)
        createdFrames[#createdFrames + 1] = f
        if parent and parent._children then
            parent._children[#parent._children + 1] = f
        end
        if name then _G[name] = f end
        return f
    end

    _G.CreateFrame = NewFrame
    _G.UIParent = NewFrame("Frame", "UIParent")
    _G.STANDARD_TEXT_FONT = "Fonts\\FRIZQT__.TTF"
    _G.InCombatLockdown = function() return inCombat end
    _G.hooksecurefunc = function(a, b, c)
        hookCalls[#hookCalls + 1] = { a = a, b = b, c = c }
        if type(a) == "table" and type(b) == "string" and type(c) == "function" then
            local orig = a[b]
            a[b] = function(...)
                if type(orig) == "function" then orig(...) end
                return c(...)
            end
        end
    end
    _G.ScrollUtil = { AddAcquiredFrameCallback = noop }
    _G.CreateFont = function()
        return { SetFont = noop, SetFontObject = noop, SetTextColor = noop }
    end
    _G.C_Timer = {
        After = function(_, cb)
            if opts.deferTimers then
                pendingTimers[#pendingTimers + 1] = cb
            else
                cb()
            end
        end,
        NewTicker = function(interval, cb)
            local t = { interval = interval, cb = cb, cancelled = false }
            function t:Cancel() self.cancelled = true end
            tickers[#tickers + 1] = t
            return t
        end,
    }
    _G.C_AddOns = {
        IsAddOnLoaded = function(name)
            local state = loadedAddons[name]
            if state == "loading" then return true, false end
            if state == true then return true, true end
            return false, false
        end,
        LoadAddOn = function(name)
            loadAddOnCalls[#loadAddOnCalls + 1] = name
            loadedAddons[name] = true
            return true
        end,
    }
    _G.LibStub = function() return nil end

    local profile = {
        skinning = { enabled = opts.skinningEnabled ~= false },
        general = opts.general or {},
        character = opts.character or { enabled = false, inspectEnabled = false },
        alerts = {},
    }
    local profileCallbacks = {}
    local core = {
        db = {
            profile = profile,
            RegisterCallback = function(_, target, event, method)
                if type(target) == "string" and event ~= nil then
                    -- Handle dot-call RegisterCallback(self, event, fn)
                    method = event
                    event = target
                    target = nil
                end
                if event == "OnProfileChanged" or event == "OnProfileCopied" or event == "OnProfileReset" then
                    profileCallbacks[#profileCallbacks + 1] = function()
                        if type(method) == "function" then
                            method(target)
                        elseif target and type(method) == "string" and type(target[method]) == "function" then
                            target[method](target)
                        end
                    end
                end
            end,
        },
        GetPixelSize = function() return 1 end,
        Pixels = function(_, v) return v end,
        _postInitializeCallbacks = {},
        _didInitialize = false,
    }
    _G.QUI = opts.deferDB and { GUI = {} } or { db = core.db, GUI = {} }

    local ns = {
        Addon = core,
        L = setmetatable({}, { __index = function(_, k) return k end }),
        Client = { isForever = false },
        SafeCall = function(_, fn, ...)
            if type(fn) == "function" then return pcall(fn, ...) end
            return false
        end,
        SafeCallMethod = function(_, obj, method, ...)
            if obj and type(obj[method]) == "function" then return pcall(obj[method], obj, ...) end
            return false
        end,
        SafeCallMethodIfPresent = function(_, obj, method, ...)
            if obj and type(obj[method]) == "function" then return pcall(obj[method], obj, ...) end
            return true
        end,
        RunAfterFirstFrame = function(cb) cb() end,
        WhenLoggedIn = function(cb)
            if core._didInitialize then
                cb()
                return
            end
            core._loginCallbacks = core._loginCallbacks or {}
            core._loginCallbacks[#core._loginCallbacks + 1] = cb
        end,
        Helpers = {
            AssetPath = "Interface\\AddOns\\QUI\\assets\\",
            CHROME = {
                BORDER_PX = 1,
                BG_FALLBACK = { 0.05, 0.05, 0.05, 0.95 },
                BORDER_FALLBACK = { 0.2, 0.2, 0.2, 1 },
                BUTTON_BOOST = 0.07,
                SCROLLROW_BOOST = 0.03,
                DEPTH = {
                    PANEL = { boost = 0, alpha = 0.95 },
                    SUBPANEL = { boost = 0.04, alpha = 0.85 },
                    ROW = { boost = 0.07, alpha = 0.75 },
                },
            },
            CreateStateTable = function()
                local tbl = setmetatable({}, { __mode = "k" })
                return tbl, function(k)
                    local s = tbl[k]
                    if not s then s = {}; tbl[k] = s end
                    return s
                end
            end,
            GetCore = function()
                if _G.QUI and _G.QUI.db then return core end
                return nil
            end,
            GetProfile = function()
                return _G.QUI and _G.QUI.db and _G.QUI.db.profile
            end,
            GetModuleDB = function(key)
                local p = _G.QUI and _G.QUI.db and _G.QUI.db.profile
                return p and p[key]
            end,
            SafeToNumber = function(v, d) return tonumber(v) or d end,
            GetSkinBorderColor = function() return 0.6, 0.7, 0.8, 1 end,
            GetSkinBgColorWithOverride = function() return 0.1, 0.2, 0.3, 0.9 end,
            GetSkinBarColor = function() return 0.2, 0.6, 1.0, 1 end,
            GetGeneralFont = function() return "Fonts\\FRIZQT__.TTF" end,
            GetGeneralFontOutline = function() return "" end,
            SetFrameBackdropColor = noop,
            SetFrameBackdropBorderColor = noop,
            ApplyBarStyle = noop,
            ApplyIconStyle = noop,
            IsSecretValue = function() return false end,
        },
    }

    local combatQueue = dofile("tools/_combat_queue.lua")(ns)
    assert(loadfile("core/registry.lua"))("QUI", ns)
    assert(loadfile("core/modules.lua"))("QUI", ns)
    assert(loadfile("core/uikit.lua"))("QUI", ns)
    assert(loadfile("modules/skinning/base.lua"))("QUI", ns)
    assert(loadfile("modules/skinning/dispatcher.lua"))("QUI", ns)

    local env = {
        ns = ns,
        core = core,
        profile = profile,
        createdFrames = createdFrames,
        addonLoadedFrames = addonLoadedFrames,
        hookCalls = hookCalls,
        loadAddOnCalls = loadAddOnCalls,
        tickers = tickers,
        NewFrame = NewFrame,
        SetCombat = function(v) inCombat = v end,
        SetAddonLoaded = function(name, v) loadedAddons[name] = v end,
        SetSkinningEnabled = function(v)
            profile.skinning.enabled = v
            ns.SkinDispatcher:SyncState()
        end,
        FireProfileChanged = function()
            if #profileCallbacks > 0 then
                for i = 1, #profileCallbacks do
                    profileCallbacks[i]()
                end
            else
                ns.SkinDispatcher:SyncState()
            end
        end,
        -- The frames after the one PLAYER_REGEN_ENABLED fires on.
        LaterFrames = combatQueue.FlushDeferred,
        FireEvent = function(event, ...)
            for i = 1, #createdFrames do
                local f = createdFrames[i]
                if f._events[event] and f._scripts.OnEvent then
                    f._scripts.OnEvent(f, event, ...)
                end
            end
        end,
        FireAddonLoaded = function(addonName)
            loadedAddons[addonName] = true
            for i = 1, #createdFrames do
                local f = createdFrames[i]
                if f._events.ADDON_LOADED and f._scripts.OnEvent then
                    f._scripts.OnEvent(f, "ADDON_LOADED", addonName)
                end
            end
        end,
        FinishInit = function()
            _G.QUI.db = core.db
            core._didInitialize = true
            for _, cb in ipairs(core._postInitializeCallbacks) do cb(core) end
            for _, cb in ipairs(core._loginCallbacks or {}) do cb() end
        end,
        CountActiveAddonLoadedFrames = function()
            local n = 0
            for i = 1, #createdFrames do
                if createdFrames[i]._events.ADDON_LOADED then
                    n = n + 1
                end
            end
            return n
        end,
        CountEverAddonLoadedFrames = function()
            local n = 0
            for _ in pairs(addonLoadedFrames) do n = n + 1 end
            return n
        end,
        FlushTimers = function()
            local batch = pendingTimers
            pendingTimers = {}
            for i = 1, #batch do batch[i]() end
        end,
    }
    return env
end

local PANEL_FILES = {
    "modules/skinning/frames/auctionhouse.lua",
    "modules/skinning/frames/craftingorders.lua",
    "modules/skinning/frames/professions.lua",
    "modules/skinning/frames/achievement.lua",
    "modules/skinning/frames/weeklyrewards.lua",
    "modules/skinning/frames/delves.lua",
    "modules/skinning/frames/pvpmatch.lua",
    "modules/skinning/frames/mail.lua",
    "modules/skinning/frames/worldmap.lua",
    "modules/skinning/frames/journals.lua",
    "modules/skinning/frames/social.lua",
    "modules/skinning/frames/interaction.lua",
    "modules/skinning/frames/misc_frames.lua",
    "modules/skinning/frames/instanceframes.lua",
    "modules/skinning/frames/inspect.lua",
    "modules/skinning/frames/character.lua",
    "modules/skinning/gameplay/keystone.lua",
}

local function ResetBlizzGlobals()
    for _, name in ipairs({
        "AuctionHouseFrame", "ProfessionsFrame", "ProfessionsCustomerOrdersFrame",
        "AchievementFrame", "WeeklyRewardsFrame", "MailFrame", "OpenMailFrame",
        "WorldMapFrame", "FlightMapFrame", "TaxiFrame", "PlayerSpellsFrame",
        "EncounterJournal", "CollectionsJournal", "FriendsFrame", "SocialUIFrame",
        "CommunitiesFrame", "PVEFrame", "InspectFrame", "CharacterFrame",
        "ChallengesKeystoneFrame", "EventToastManagerFrame", "BNToastFrame",
        "AlertFrame", "GameMenuFrame", "OverrideActionBar",
    }) do
        _G[name] = nil
    end
end

-- =========================================================================
-- Test 1: skinning.enabled == false (including realistic nil-DB TOC load!)
-- =========================================================================
do
    ResetBlizzGlobals()
    local env = CreateHarness({
        deferDB = true,
        skinningEnabled = false,
        general = {
            skinAuctionHouse = true,
            skinProfessions = true,
            skinAchievement = true,
            skinWeeklyRewards = true,
            skinWorldMap = true,
        },
        loadedAddons = { Blizzard_WorldMap = true },
    })

    _G.AuctionHouseFrame = env.NewFrame("Frame", "AuctionHouseFrame")
    _G.WorldMapFrame = env.NewFrame("Frame", "WorldMapFrame")
    _G.WorldMapFrame.BorderFrame = env.NewFrame("Frame", nil, _G.WorldMapFrame)
    _G.WeeklyRewardsFrame = env.NewFrame("Frame", "WeeklyRewardsFrame")

    -- Load ALL 17 panel skinners while QUI.db is still nil (exact WoW TOC-load phase)
    for _, path in ipairs(PANEL_FILES) do
        assert(loadfile(path))("QUI", env.ns)
    end

    assert(env.CountActiveAddonLoadedFrames() == 0,
        "TOC load before QUICore init must register 0 ADDON_LOADED frames")

    -- Now QUICore initializes with skinning.enabled = false
    env.FinishInit()

    assert(env.CountActiveAddonLoadedFrames() == 0,
        "with skinning.enabled == false, 0 ADDON_LOADED listeners may be active")
    assert(not env.ns.SkinDispatcher:GetStats().listeningAddonLoaded,
        "dispatcher must report listeningAddonLoaded == false when disabled")
    assert(env.ns.SkinDispatcher:GetStats().loadedAddonsCount == 0,
        "0 panel skinners may load when skinning.enabled == false")
    assert(#env.hookCalls == 0,
        "0 Blizzard hooks may be installed when skinning.enabled == false, got " .. #env.hookCalls)

    -- Even if Blizzard addons load afterwards, nothing skins!
    env.FireAddonLoaded("Blizzard_AuctionHouseUI")
    env.FireAddonLoaded("Blizzard_WeeklyRewards")
    assert(not env.ns.SkinBase.IsSkinned(_G.AuctionHouseFrame),
        "AuctionHouseFrame must not skin when skinning.enabled == false")
    assert(not env.ns.SkinBase.IsSkinned(_G.WorldMapFrame),
        "WorldMapFrame must not skin when skinning.enabled == false")
    assert(not env.ns.SkinBase.IsSkinned(_G.WeeklyRewardsFrame),
        "WeeklyRewardsFrame must not skin when skinning.enabled == false")

    -- Theme refresh must also remain a no-op
    assert(env.ns.SkinDispatcher:RefreshLoadedSkinners() == 0,
        "RefreshLoadedSkinners must refresh 0 panels when skinning is disabled")
    print("  ok  1) skinning.enabled == false: 0 ADDON_LOADED listeners, 0 hooks, 0 panels loaded")
end

-- =========================================================================
-- Test 2: Single ADDON_LOADED frame consolidation across all 17+ panel files
-- =========================================================================
do
    ResetBlizzGlobals()
    local env = CreateHarness({
        deferDB = true,
        skinningEnabled = true,
        general = {
            skinAuctionHouse = true,
            skinProfessions = true,
            skinAchievement = false,
            skinWeeklyRewards = true,
        },
    })

    for _, path in ipairs(PANEL_FILES) do
        assert(loadfile(path))("QUI", env.ns)
    end
    env.FinishInit()

    assert(env.CountEverAddonLoadedFrames() == 1,
        "all 17 panel skinners must consolidate onto EXACTLY 1 ADDON_LOADED frame, got "
            .. env.CountEverAddonLoadedFrames())
    assert(env.CountActiveAddonLoadedFrames() == 1,
        "exactly 1 active ADDON_LOADED frame expected while waiting for LoD panels")
    print("  ok  2) all 17 panel skinners share 1 centralized ADDON_LOADED frame")
end

-- =========================================================================
-- Test 3: Selective loading — ADDON_LOADED for Blizzard_AuctionHouseUI loads
--         ONLY AuctionHouse; disabled toggles never run!
-- =========================================================================
do
    ResetBlizzGlobals()
    local env = CreateHarness({
        deferDB = true,
        skinningEnabled = true,
        general = {
            skinAuctionHouse = true,
            skinProfessions = true,
            skinAchievement = false,
            skinWeeklyRewards = true,
        },
    })

    _G.AuctionHouseFrame = env.NewFrame("Frame", "AuctionHouseFrame")
    _G.ProfessionsFrame = env.NewFrame("Frame", "ProfessionsFrame")
    _G.AchievementFrame = env.NewFrame("Frame", "AchievementFrame")
    _G.WeeklyRewardsFrame = env.NewFrame("Frame", "WeeklyRewardsFrame")

    for _, path in ipairs({
        "modules/skinning/frames/auctionhouse.lua",
        "modules/skinning/frames/professions.lua",
        "modules/skinning/frames/achievement.lua",
        "modules/skinning/frames/weeklyrewards.lua",
    }) do
        assert(loadfile(path))("QUI", env.ns)
    end
    env.FinishInit()

    assert(env.ns.SkinDispatcher:GetStats().loadedAddonsCount == 0,
        "unloaded Blizzard panels must not dispatch on login")

    -- Open Auction House only
    env.FireAddonLoaded("Blizzard_AuctionHouseUI")

    assert(env.ns.SkinDispatcher:IsAddonDispatched("Blizzard_AuctionHouseUI"),
        "Blizzard_AuctionHouseUI must be marked dispatched")
    assert(env.ns.SkinBase.IsSkinned(_G.AuctionHouseFrame),
        "AuctionHouseFrame must be skinned when Blizzard_AuctionHouseUI loads")
    assert(not env.ns.SkinDispatcher:IsAddonDispatched("Blizzard_Professions"),
        "Blizzard_Professions must NOT load when only AuctionHouse opened")
    assert(not env.ns.SkinBase.IsSkinned(_G.ProfessionsFrame),
        "ProfessionsFrame must stay unskinned")
    assert(not env.ns.SkinBase.IsSkinned(_G.WeeklyRewardsFrame),
        "WeeklyRewardsFrame must stay unskinned")

    -- Disabled toggle: Achievement loads, but skinAchievement == false -> skip!
    env.FireAddonLoaded("Blizzard_AchievementUI")
    assert(not env.ns.SkinDispatcher:IsAddonDispatched("Blizzard_AchievementUI"),
        "disabled panel toggle must skip skinner dispatch")
    assert(not env.ns.SkinBase.IsSkinned(_G.AchievementFrame),
        "AchievementFrame must remain unskinned when skinAchievement == false")

    print("  ok  3) selective ADDON_LOADED runs ONLY AuctionHouse and skips disabled Achievement")
end

-- =========================================================================
-- Test 4: Theme/accent refresh only refreshes ALREADY-LOADED skinners
-- =========================================================================
do
    ResetBlizzGlobals()
    local env = CreateHarness({
        skinningEnabled = true,
        general = { skinAuctionHouse = true, skinProfessions = true, skinWeeklyRewards = true },
    })
    env.FinishInit()

    local initCounts = { ah = 0, prof = 0, vault = 0 }
    local refreshCounts = { ah = 0, prof = 0, vault = 0 }

    env.ns.SkinBase.RegisterAddonSkinner("testAH", {
        addons = "Blizzard_AuctionHouseUI",
        settingKey = "skinAuctionHouse",
        init = function() initCounts.ah = initCounts.ah + 1 end,
        refresh = function() refreshCounts.ah = refreshCounts.ah + 1 end,
    })
    env.ns.SkinBase.RegisterAddonSkinner("testProf", {
        addons = "Blizzard_Professions",
        settingKey = "skinProfessions",
        init = function() initCounts.prof = initCounts.prof + 1 end,
        refresh = function() refreshCounts.prof = refreshCounts.prof + 1 end,
    })
    env.ns.SkinBase.RegisterAddonSkinner("testVault", {
        addons = "Blizzard_WeeklyRewards",
        settingKey = "skinWeeklyRewards",
        init = function() initCounts.vault = initCounts.vault + 1 end,
        refresh = function() refreshCounts.vault = refreshCounts.vault + 1 end,
    })

    -- Trigger accent color change before any panel opens
    env.ns.Registry:RefreshAll("skinning")
    assert(refreshCounts.ah == 0 and refreshCounts.prof == 0 and refreshCounts.vault == 0,
        "accent refresh must invoke 0 unloaded panel refresh callbacks")
    assert(initCounts.ah == 0 and initCounts.prof == 0 and initCounts.vault == 0,
        "accent refresh must never initialize unopened panels")

    -- Open AuctionHouse, then trigger accent color change
    env.FireAddonLoaded("Blizzard_AuctionHouseUI")
    assert(initCounts.ah == 1, "AuctionHouse must init on ADDON_LOADED")

    env.ns.Registry:RefreshAll("skinning")
    assert(refreshCounts.ah == 1, "loaded AuctionHouse skinner must refresh on accent change")
    assert(refreshCounts.prof == 0 and refreshCounts.vault == 0,
        "unopened Professions and Vault skinners must NOT refresh on accent change")
    assert(initCounts.prof == 0 and initCounts.vault == 0,
        "unopened panels must remain uninitialized after accent change")

    print("  ok  4) accent/theme refresh updates ONLY loaded skinners without loading unopened ones")
end

-- =========================================================================
-- Test 5: /reload catch-up for already-loaded Blizzard panels + live re-enable
-- =========================================================================
do
    ResetBlizzGlobals()
    local env = CreateHarness({
        deferDB = true,
        skinningEnabled = false,
        general = { skinWeeklyRewards = true, skinAchievement = false },
        loadedAddons = {
            Blizzard_WeeklyRewards = true,
            Blizzard_AchievementUI = true,
        },
    })

    _G.WeeklyRewardsFrame = env.NewFrame("Frame", "WeeklyRewardsFrame")
    _G.AchievementFrame = env.NewFrame("Frame", "AchievementFrame")

    assert(loadfile("modules/skinning/frames/weeklyrewards.lua"))("QUI", env.ns)
    assert(loadfile("modules/skinning/frames/achievement.lua"))("QUI", env.ns)

    -- Init with skinning OFF: nothing runs even though both addons are loaded
    env.FinishInit()
    assert(not env.ns.SkinBase.IsSkinned(_G.WeeklyRewardsFrame),
        "already-loaded panel must stay unskinned while skinning.enabled == false")

    -- Now user enables skinning live via QUI_Modules!
    env.profile.skinning.enabled = true
    env.ns.QUI_Modules:NotifyChanged("moduleFlag_skinning")

    assert(env.ns.SkinBase.IsSkinned(_G.WeeklyRewardsFrame),
        "enabling skinning must immediately catch up already-loaded enabled panels (/reload parity)")
    assert(not env.ns.SkinBase.IsSkinned(_G.AchievementFrame),
        "enabling skinning must still respect disabled per-panel toggle")

    -- Since both registered addons are already seen loaded, ADDON_LOADED auto-unregisters!
    assert(env.CountActiveAddonLoadedFrames() == 0,
        "dispatcher must unregister ADDON_LOADED once all registered addons have been seen")

    print("  ok  5) /reload already-loaded catch-up and live enable/disable toggle verified")
end

-- =========================================================================
-- Test 6: Combat-lockdown safety (SafeLoadAddOn & deferInCombat skinners)
-- =========================================================================
do
    ResetBlizzGlobals()
    local env = CreateHarness({
        skinningEnabled = true,
        inCombat = true,
        general = { skinAuctionHouse = true },
        loadedAddons = { QUI_SkinningPanels = true },
    })
    env.FinishInit()

    local ranInCombat = 0
    env.ns.SkinBase.RegisterAddonSkinner("protectedPanel", {
        addons = "Blizzard_AuctionHouseUI",
        settingKey = "skinAuctionHouse",
        deferInCombat = true,
        init = function() ranInCombat = ranInCombat + 1 end,
    })

    -- LoadAddOn request during combat must NOT call C_AddOns.LoadAddOn
    local loadCallbackRan = false
    env.ns.SkinDispatcher:SafeLoadAddOn("Blizzard_TestProtected", function(ok)
        loadCallbackRan = ok
    end)
    assert(#env.loadAddOnCalls == 0, "SafeLoadAddOn must never call C_AddOns.LoadAddOn during combat")
    assert(not loadCallbackRan, "SafeLoadAddOn callback must wait for combat end")

    -- Protected skinner loading during combat must defer
    env.FireAddonLoaded("Blizzard_AuctionHouseUI")
    assert(ranInCombat == 0, "deferInCombat skinner must not run during InCombatLockdown()")
    assert(env.ns.SkinDispatcher:GetStats().pendingCombatCount == 2,
        "both combat-deferred operations must be queued")

    -- Leave combat -> PLAYER_REGEN_ENABLED flushes both!
    env.SetCombat(false)
    env.FireEvent("PLAYER_REGEN_ENABLED")
    assert(#env.loadAddOnCalls == 0 and ranInCombat == 0,
        "addon loads and skinners stay out of the frame combat ends on")
    env.LaterFrames()

    assert(#env.loadAddOnCalls == 1 and env.loadAddOnCalls[1] == "Blizzard_TestProtected",
        "SafeLoadAddOn must run C_AddOns.LoadAddOn on PLAYER_REGEN_ENABLED")
    assert(loadCallbackRan == true, "SafeLoadAddOn callback must run after combat")
    assert(ranInCombat == 1, "deferInCombat skinner must run on PLAYER_REGEN_ENABLED")
    assert(env.ns.SkinDispatcher:GetStats().pendingCombatCount == 0,
        "combat queue must drain to 0 after PLAYER_REGEN_ENABLED")

    print("  ok  6) combat lockdown defers LoadAddOn & protected skinners to PLAYER_REGEN_ENABLED")
end

-- =========================================================================
-- Test 7: Consolidated alert toast retry ticker (1 shared ticker, not 2!)
-- =========================================================================
do
    ResetBlizzGlobals()
    local env = CreateHarness({
        skinningEnabled = true,
        general = { skinAlerts = true, controlAlertAnchors = true },
    })
    _G.AlertFrame = env.NewFrame("Frame", "AlertFrame")
    _G.AlertFrame.alertFrameSubSystems = {}
    env.FinishInit()

    assert(loadfile("modules/skinning/notifications/alerts.lua"))("QUI", env.ns)
    assert(env.core.Alerts and type(env.core.Alerts.Initialize) == "function",
        "alerts.lua must expose QUICore.Alerts.Initialize")

    -- Both toast frames absent at init -> should spawn AT MOST 1 shared ticker (not 2!)
    env.core.Alerts:Initialize()
    assert(#env.tickers == 1,
        "CreateEventToastMover + CreateBNetToastMover must share 1 retry ticker, got " .. #env.tickers)
    assert(not env.tickers[1].cancelled, "shared ticker should stay active while frames are missing")

    -- EventToast appears first; BNToast still missing -> ticker stays active
    _G.EventToastManagerFrame = env.NewFrame("Frame", "EventToastManagerFrame")
    env.tickers[1].cb()
    assert(not env.tickers[1].cancelled, "shared ticker must remain active while BNToastFrame is pending")

    -- Blizzard_BNet loads and creates BNToastFrame -> immediate event-driven hook + ticker cancel!
    _G.BNToastFrame = env.NewFrame("Frame", "BNToastFrame")
    env.FireAddonLoaded("Blizzard_BNet")
    assert(env.tickers[1].cancelled == true,
        "shared retry ticker must cancel immediately once both toast frames are hooked")

    -- Second test: when both frames ALREADY exist -> 0 tickers created!
    ResetBlizzGlobals()
    local env2 = CreateHarness({
        skinningEnabled = true,
        general = { skinAlerts = true, controlAlertAnchors = true },
    })
    _G.AlertFrame = env2.NewFrame("Frame", "AlertFrame")
    _G.AlertFrame.alertFrameSubSystems = {}
    _G.EventToastManagerFrame = env2.NewFrame("Frame", "EventToastManagerFrame")
    _G.BNToastFrame = env2.NewFrame("Frame", "BNToastFrame")
    env2.FinishInit()

    assert(loadfile("modules/skinning/notifications/alerts.lua"))("QUI", env2.ns)
    env2.core.Alerts:Initialize()
    assert(#env2.tickers == 0,
        "when both toast frames already exist, 0 retry tickers should be created, got " .. #env2.tickers)

    print("  ok  7) alerts.lua consolidates duplicate 0.5s toast retry tickers into 1 event-gated ticker")
end

-- =========================================================================
-- Test 8: TOC split invariants (QUI.toc eager HUD only; QUI_SkinningPanels
--         LoadOnDemand carries all 20 panel skinners in load-bearing order)
-- =========================================================================
do
    local function readAll(p)
        local fh = assert(io.open(p, "rb"), "missing " .. p)
        local body = fh:read("*a")
        fh:close()
        return body
    end

    local mainToc = readAll("QUI.toc")
    local panelToc = readAll("QUI_SkinningPanels/QUI_SkinningPanels.toc")
    local panelBoot = readAll("QUI_SkinningPanels/bootstrap.lua")
    local templateBoot = readAll("core/templates/subaddon_bootstrap.lua")

    local basePos = assert(mainToc:find("modules\\skinning\\base.lua", 1, true), "base.lua missing from QUI.toc")
    local dispPos = assert(mainToc:find("modules\\skinning\\dispatcher.lua", 1, true), "dispatcher.lua missing from QUI.toc")
    assert(basePos < dispPos, "base.lua must precede dispatcher.lua in QUI.toc")

    assert(panelToc:find("## LoadOnDemand: 1", 1, true), "QUI_SkinningPanels.toc must be LoadOnDemand: 1")
    assert(panelToc:find("## Group: QUI", 1, true), "QUI_SkinningPanels.toc must declare Group: QUI")
    assert(panelToc:find("## RequiredDeps: QUI", 1, true), "QUI_SkinningPanels.toc must require QUI")
    assert(panelBoot == templateBoot, "QUI_SkinningPanels/bootstrap.lua must match template verbatim")

    local deferredFiles = {
        "modules\\skinning\\frames\\character_chrome.lua",
        "modules\\skinning\\character_pane\\character.lua",
        "modules\\skinning\\character_pane\\inspect.lua",
        "modules\\skinning\\gameplay\\keystone.lua",
        "modules\\skinning\\frames\\character.lua",
        "modules\\skinning\\frames\\inspect.lua",
        "modules\\skinning\\frames\\instanceframes.lua",
        "modules\\skinning\\frames\\delves.lua",
        "modules\\skinning\\frames\\pvpmatch.lua",
        "modules\\skinning\\frames\\auctionhouse.lua",
        "modules\\skinning\\frames\\craftingorders.lua",
        "modules\\skinning\\frames\\professions.lua",
        "modules\\skinning\\frames\\interaction.lua",
        "modules\\skinning\\frames\\misc_frames.lua",
        "modules\\skinning\\frames\\mail.lua",
        "modules\\skinning\\frames\\social.lua",
        "modules\\skinning\\frames\\journals.lua",
        "modules\\skinning\\frames\\achievement.lua",
        "modules\\skinning\\frames\\worldmap.lua",
        "modules\\skinning\\frames\\weeklyrewards.lua",
    }
    for _, rel in ipairs(deferredFiles) do
        assert(not mainToc:find(rel, 1, true), rel .. " must be removed from eager QUI.toc")
        assert(panelToc:find("..\\QUI\\" .. rel, 1, true), rel .. " must be listed in QUI_SkinningPanels.toc")
    end

    local chromePos = assert(panelToc:find("..\\QUI\\modules\\skinning\\frames\\character_chrome.lua", 1, true))
    local charPanePos = assert(panelToc:find("..\\QUI\\modules\\skinning\\character_pane\\character.lua", 1, true))
    local charSkinPos = assert(panelToc:find("..\\QUI\\modules\\skinning\\frames\\character.lua", 1, true))
    local interPos = assert(panelToc:find("..\\QUI\\modules\\skinning\\frames\\interaction.lua", 1, true))
    local mailPos = assert(panelToc:find("..\\QUI\\modules\\skinning\\frames\\mail.lua", 1, true))
    assert(chromePos < charPanePos and chromePos < charSkinPos,
        "character_chrome.lua must precede both character modules in QUI_SkinningPanels.toc")
    assert(interPos < mailPos, "interaction.lua must precede mail.lua in QUI_SkinningPanels.toc")

    print("  ok  8) QUI.toc defers all 20 panel skinners (~900 KB) to LoadOnDemand QUI_SkinningPanels")
end

-- =========================================================================
-- Test 9: On-demand QUI_SkinningPanels trigger (0 loads when disabled or
--         hidden at login; loads on first enabled LoD panel or OnShow)
-- =========================================================================
do
    ResetBlizzGlobals()
    local env = CreateHarness({
        deferDB = true,
        skinningEnabled = false,
        general = { skinCharacterFrame = true, skinAuctionHouse = true },
    })
    _G.CharacterFrame = env.NewFrame("Frame", "CharacterFrame")
    _G.CharacterFrame:Hide()
    env.FinishInit()
    assert(#env.loadAddOnCalls == 0, "disabled skinning must NOT load QUI_SkinningPanels")
    _G.CharacterFrame:Show()
    assert(#env.loadAddOnCalls == 0, "showing CharacterFrame while disabled must NOT load QUI_SkinningPanels")

    -- Enabled login with hidden CharacterFrame: still 0 LoadAddOn calls at login!
    ResetBlizzGlobals()
    local env2 = CreateHarness({
        deferDB = true,
        skinningEnabled = true,
        general = { skinCharacterFrame = true, skinAuctionHouse = true },
    })
    _G.CharacterFrame = env2.NewFrame("Frame", "CharacterFrame")
    _G.CharacterFrame:Hide()
    env2.FinishInit()
    assert(#env2.loadAddOnCalls == 0, "hidden preloaded panels must NOT trigger QUI_SkinningPanels at login")

    -- Opening CharacterFrame triggers LoadAddOn("QUI_SkinningPanels") ONCE!
    _G.CharacterFrame:Show()
    assert(#env2.loadAddOnCalls == 1 and env2.loadAddOnCalls[1] == "QUI_SkinningPanels",
        "first enabled CharacterFrame OnShow must load QUI_SkinningPanels")

    -- Combat trigger defers LoadAddOn("QUI_SkinningPanels") until PLAYER_REGEN_ENABLED!
    ResetBlizzGlobals()
    local env3 = CreateHarness({
        deferDB = true,
        skinningEnabled = true,
        general = { skinAuctionHouse = true },
    })
    env3.FinishInit()
    env3.SetCombat(true)
    env3.FireAddonLoaded("Blizzard_AuctionHouseUI")
    assert(#env3.loadAddOnCalls == 0, "combat LoD panel trigger must defer LoadAddOn(QUI_SkinningPanels)")
    env3.SetCombat(false)
    env3.FireEvent("PLAYER_REGEN_ENABLED")
    env3.LaterFrames()
    assert(#env3.loadAddOnCalls == 1 and env3.loadAddOnCalls[1] == "QUI_SkinningPanels",
        "leaving combat must load deferred QUI_SkinningPanels")

    print("  ok  9) QUI_SkinningPanels loads lazily on first enabled panel/show and defers during combat")
end

-- =========================================================================
-- Test 10: Underlight Angler (gateSkinning = false) & GameMenu custom buttons
--          continue working when master skinning is disabled
-- =========================================================================
do
    ResetBlizzGlobals()
    local env = CreateHarness({
        deferDB = true,
        skinningEnabled = false,
        general = { skinGameMenu = true, addQUIButton = true, addEditModeButton = true },
    })
    local anglerRan = false
    env.ns.SkinBase.OnAddOnLoaded("Blizzard_ArtifactUI", function()
        anglerRan = true
    end, 0, { gateSkinning = false, deferInCombat = false })
    env.FinishInit()
    assert(env.CountActiveAddonLoadedFrames() == 1,
        "ungated non-skinning callback must keep ADDON_LOADED active even with skinning off")
    env.FireAddonLoaded("Blizzard_ArtifactUI")
    assert(anglerRan, "Underlight Angler ungated callback must fire when skinning is disabled")

    -- GameMenu: hook installs for custom buttons even when master skinning is off
    _G.GameMenuFrame = env.NewFrame("Frame", "GameMenuFrame")
    _G.GameMenuFrame.InitButtons = function() end
    local beforeHooks = #env.hookCalls
    assert(loadfile("modules/skinning/system/gamemenu.lua"))("QUI", env.ns)
    env.FireAddonLoaded("Blizzard_GameMenu")
    assert(#env.hookCalls > beforeHooks,
        "gamemenu must still hook InitButtons for QUI/EditMode buttons when master skinning is off")

    print("  ok 10) ungated Underlight Angler & GameMenu custom buttons work when master skinning is off")
end

-- =========================================================================
-- Test 11: Combat deferral by default for Blizzard panels + combat re-entry
--          re-check + combat-safe Spellbook contract (deferInCombat = false)
-- =========================================================================
do
    ResetBlizzGlobals()
    local env = CreateHarness({
        skinningEnabled = true,
        general = { skinInspectFrame = true, skinSpellBook = true },
    })
    local deferredRun = nil
    env.ns.RunAfterFirstFrame = function(fn) deferredRun = fn end
    env.FinishInit()

    local inspectRan, spellBookRan = 0, 0
    env.ns.SkinBase.OnAddOnLoaded("Blizzard_InspectUI", function() inspectRan = inspectRan + 1 end, 0)
    env.ns.SkinBase.OnAddOnLoaded("Blizzard_PlayerSpells", function() spellBookRan = spellBookRan + 1 end, 0, {
        settingKey = "skinSpellBook",
        deferInCombat = false,
    })

    env.SetCombat(true)
    env.FireAddonLoaded("Blizzard_InspectUI")
    assert(inspectRan == 0 and deferredRun == nil,
        "production Blizzard panel (Blizzard_InspectUI) must defer in combat by default")

    env.FireAddonLoaded("Blizzard_PlayerSpells")
    assert(deferredRun ~= nil, "combat-safe Spellbook (deferInCombat=false) schedules during combat")
    deferredRun()
    deferredRun = nil
    assert(spellBookRan == 1, "combat-safe Spellbook callback runs during combat")

    -- Leave combat -> schedules inspect -> combat resumes BEFORE deferred tick runs -> MUST re-defer!
    env.SetCombat(false)
    env.FireEvent("PLAYER_REGEN_ENABLED")
    env.LaterFrames()
    assert(deferredRun ~= nil, "PLAYER_REGEN_ENABLED queues deferred inspect callback")
    env.SetCombat(true)
    deferredRun()
    deferredRun = nil
    assert(inspectRan == 0, "re-entering combat before deferred run must NOT execute protected skinner")

    env.SetCombat(false)
    env.FireEvent("PLAYER_REGEN_ENABLED")
    env.LaterFrames()
    assert(deferredRun ~= nil)
    deferredRun()
    assert(inspectRan == 1, "inspect skinner runs once combat truly ends")

    print("  ok 11) production panels defer in combat, re-check lockdown on run, and preserve Spellbook contract")
end

-- =========================================================================
-- Test 12: Live disable retains DeferUntilShown, per-panel UIPanels_Game
--          profile switching, HUD live-enable, authoritative Mail refresh,
--          SafeLoadAddOn multi-caller dedup, alerts 20-retry recovery, and
--          standalone settingKey evaluation
-- =========================================================================
do
    -- 12a. Live disable keeps DeferUntilShown pending without skinning, then runs on re-enable
    ResetBlizzGlobals()
    local env = CreateHarness({
        skinningEnabled = true,
        general = { skinMail = true },
    })
    _G.MailFrame = env.NewFrame("Frame", "MailFrame")
    _G.MailFrame:Hide()
    env.FinishInit()
    assert(loadfile("modules/skinning/frames/mail.lua"))("QUI", env.ns)
    env.FireAddonLoaded("Blizzard_MailFrame")
    assert(not env.ns.SkinBase.IsSkinned(_G.MailFrame), "hidden MailFrame must wait for OnShow")

    -- Authoritative refresh predicate: hidden unskinned MailFrame gets 0 refreshes!
    local mailRefreshed = env.ns.SkinDispatcher:RefreshLoadedSkinners()
    assert(mailRefreshed == 0, "hidden unskinned MailFrame must NOT be refreshed before actual skinning")

    -- Live disable -> opening MailFrame must NOT skin it!
    env.SetSkinningEnabled(false)
    _G.MailFrame:Show()
    assert(not env.ns.SkinBase.IsSkinned(_G.MailFrame),
        "opening MailFrame after live disable must NOT skin or hook MailFrame")
    _G.MailFrame:Hide()

    -- Live re-enable -> opening MailFrame now skins it!
    env.SetSkinningEnabled(true)
    _G.MailFrame:Show()
    assert(env.ns.SkinBase.IsSkinned(_G.MailFrame),
        "opening MailFrame after live re-enable must skin it via retained DeferUntilShown")
    assert(env.ns.SkinDispatcher:RefreshLoadedSkinners() == 1,
        "skinned MailFrame must be refreshed once actually skinned")

    -- 12b. SafeLoadAddOn combat dedup invokes ALL callers once out of combat
    ResetBlizzGlobals()
    local envL = CreateHarness({ skinningEnabled = true, general = {} })
    envL.FinishInit()
    envL.SetCombat(true)
    local cbA, cbB = nil, nil
    envL.ns.SkinDispatcher:SafeLoadAddOn("QUI_SkinningPanels", function(ok) cbA = ok end)
    envL.ns.SkinDispatcher:SafeLoadAddOn("QUI_SkinningPanels", function(ok) cbB = ok end)
    envL.SetCombat(false)
    envL.FireEvent("PLAYER_REGEN_ENABLED")
    envL.LaterFrames()
    assert(#envL.loadAddOnCalls == 1, "SafeLoadAddOn must deduplicate LoadAddOn calls")
    assert(cbA == true and cbB == true, "SafeLoadAddOn must invoke EVERY caller's completion callback")

    -- 12b-2. Between combat end and the deferred tick a second request answers everyone, the
    -- queued one included. That one must not load the addon again without their validators.
    local calls = #envL.loadAddOnCalls
    local wanted, answers = true, {}
    local function StillWanted() return wanted end
    envL.SetCombat(true)
    envL.ns.SkinDispatcher:SafeLoadAddOn("Blizzard_TestProtected", function(ok) answers[#answers + 1] = ok end, StillWanted)
    envL.SetCombat(false)
    envL.FireEvent("PLAYER_REGEN_ENABLED")
    assert(#envL.loadAddOnCalls == calls, "a deferred addon load stays out of the frame combat ends on")
    wanted = false
    envL.ns.SkinDispatcher:SafeLoadAddOn("Blizzard_TestProtected", function(ok) answers[#answers + 1] = ok end, StillWanted)
    assert(#answers == 2 and answers[1] == false and answers[2] == false, "the later request answers both callers")
    envL.LaterFrames()
    assert(#envL.loadAddOnCalls == calls, "the queued request must not load an addon nobody wants any more")
    assert(envL.ns.SkinDispatcher:GetStats().pendingCombatCount == 0, "the later request settles the queued one")
    wanted = true
    envL.SetCombat(true)
    envL.ns.SkinDispatcher:SafeLoadAddOn("Blizzard_TestProtected", nil, StillWanted)
    envL.SetCombat(false)
    envL.FireEvent("PLAYER_REGEN_ENABLED")
    envL.LaterFrames()
    assert(#envL.loadAddOnCalls == calls + 1, "a request after that queues and loads as usual")

    -- 12b-3. DeferOutOfCombat: a call after combat replaces the queued one with the same key.
    local ran = {}
    envL.SetCombat(true)
    envL.ns.SkinBase.DeferOutOfCombat("test:key", function() ran[#ran + 1] = "stale" end)
    envL.SetCombat(false)
    envL.FireEvent("PLAYER_REGEN_ENABLED")
    envL.ns.SkinBase.DeferOutOfCombat("test:key", function() ran[#ran + 1] = "newer" end)
    assert(#ran == 1 and ran[1] == "newer", "DeferOutOfCombat runs at once out of combat")
    envL.LaterFrames()
    assert(#ran == 1, "the tick must not run the replaced callback")

    -- 12c. Per-panel UIPanels_Game profile switching (Character on / Bank off -> switch -> Bank initializes!)
    ResetBlizzGlobals()
    local envP = CreateHarness({
        skinningEnabled = true,
        general = { skinCharacterFrame = true, skinBank = false },
        loadedAddons = { Blizzard_UIPanels_Game = true },
    })
    local charCount, bankCount = 0, 0
    envP.ns.SkinBase.OnAddOnLoaded("Blizzard_UIPanels_Game", function() charCount = charCount + 1 end, 0, {
        settingKey = "skinCharacterFrame",
    })
    envP.ns.SkinBase.OnAddOnLoaded("Blizzard_UIPanels_Game", function() bankCount = bankCount + 1 end, 0, {
        settingKey = "skinBank",
    })
    envP.FinishInit()
    assert(charCount == 1 and bankCount == 0, "only enabled panel on shared UIPanels_Game should run initially")
    envP.profile.general.skinBank = true
    envP.FireProfileChanged()
    assert(charCount == 1 and bankCount == 1,
        "enabling Bank on profile switch must initialize Bank without re-running Character")

    -- 12d. HUD live enable restores StatusTracking / OverrideActionBar / Popups / Tooltips
    ResetBlizzGlobals()
    local envH = CreateHarness({
        skinningEnabled = false,
        general = { skinStatusTrackingBars = true, skinOverrideActionBar = true, skinStaticPopups = true },
        loadedAddons = { Blizzard_ActionBar = true },
    })
    local hudActivations = 0
    envH.ns.SkinDispatcher:RegisterHudActivator("testHud", function(on)
        if on then hudActivations = hudActivations + 1 end
    end)
    envH.FinishInit()
    assert(hudActivations == 0, "HUD activator must not enable while skinning is disabled")
    envH.SetSkinningEnabled(true)
    assert(hudActivations == 1, "live enabling skinning must invoke registered HUD activators")

    -- 12e. alerts.lua: exceeding 20 retries stops ticker but keeps Blizzard_BNet event recovery alive
    ResetBlizzGlobals()
    local envA = CreateHarness({
        skinningEnabled = true,
        general = { skinAlerts = true, controlAlertAnchors = true },
    })
    _G.AlertFrame = envA.NewFrame("Frame", "AlertFrame")
    _G.AlertFrame.alertFrameSubSystems = {}
    envA.FinishInit()
    assert(loadfile("modules/skinning/notifications/alerts.lua"))("QUI", envA.ns)
    envA.core.Alerts:Initialize()
    assert(#envA.tickers == 1)
    for _ = 1, 20 do envA.tickers[1].cb() end
    assert(envA.tickers[1].cancelled == true, "ticker stops after 20 retries")
    local hooksBeforeBNet = #envA.hookCalls
    _G.BNToastFrame = envA.NewFrame("Frame", "BNToastFrame")
    envA.FireAddonLoaded("Blizzard_BNet")
    -- Verify BNToastFrame actually received an OnShow/SetPoint hook via Blizzard_BNet recovery
    assert(#envA.hookCalls > hooksBeforeBNet or _G.BNToastFrame._scripts.OnShow ~= nil or (_G.BNToastFrame._hooks.OnShow and #_G.BNToastFrame._hooks.OnShow > 0),
        "late Blizzard_BNet after 20 retries must still hook BNToastFrame")

    -- 12f. Standalone fallback in core/uikit.lua evaluates settingKey when dispatcher is absent
    ResetBlizzGlobals()
    local envS = CreateHarness({
        skinningEnabled = true,
        general = { skinAuctionHouse = false },
        loadedAddons = { Blizzard_AuctionHouseUI = true },
    })
    envS.ns.SkinDispatcher = nil
    local standaloneRan = false
    envS.ns.SkinBase.OnAddOnLoaded("Blizzard_AuctionHouseUI", function() standaloneRan = true end, 0, {
        settingKey = "skinAuctionHouse",
    })
    assert(not standaloneRan, "standalone SkinBase.OnAddOnLoaded must honor settingKey == false")

    print("  ok 12) live disable/enable, shared UIPanels_Game profile switch, SafeLoadAddOn dedup, alerts recovery, standalone gate")
end

-- =========================================================================
-- Test 13: Realistic login with all 14 startup-loaded Blizzard addons
--          (0 QUI_SkinningPanels loads!), combat deferral & cancellation,
--          Mail/Keystone/Inspect/PVEFrame live toggles, Forever LFG refresh
-- =========================================================================
do
    -- 13a. Realistic default-profile login with all 14 eager Blizzard addons loaded -> 0 companion loads!
    ResetBlizzGlobals()
    local eagerBlizzAddons = {
        Blizzard_TokenUI = true,
        Blizzard_Statistics = true,
        Blizzard_MirrorTimer = true,
        Blizzard_SocialUI = true,
        Blizzard_QuickJoin = true,
        Blizzard_RaidFrame = true,
        Blizzard_RecentAllies = true,
        Blizzard_RecruitAFriend = true,
        Blizzard_AddFriend = true,
        Blizzard_GroupFinder = true,
        Blizzard_Communities = true,
        Blizzard_PVPMatch = true,
        Blizzard_DelvesCompanionConfiguration = true,
        Blizzard_StableUI = true,
        Blizzard_UIPanels_Game = true,
        Blizzard_WorldMap = true,
        Blizzard_MailFrame = true,
    }
    local env = CreateHarness({
        skinningEnabled = true,
        general = {
            skinCharacterFrame = true,
            skinMirrorTimers = true,
            skinFriends = true,
            skinInstanceFrames = true,
            skinCommunities = true,
            skinPVPMatch = true,
            skinDelves = true,
            skinStable = true,
            skinMail = true,
            skinWorldMap = true,
        },
        loadedAddons = eagerBlizzAddons,
    })
    _G.CharacterFrame = env.NewFrame("Frame", "CharacterFrame"); _G.CharacterFrame:Hide()
    _G.MailFrame = env.NewFrame("Frame", "MailFrame"); _G.MailFrame:Hide()
    _G.WorldMapFrame = env.NewFrame("Frame", "WorldMapFrame"); _G.WorldMapFrame:Hide()
    _G.PVEFrame = env.NewFrame("Frame", "PVEFrame"); _G.PVEFrame:Hide()
    _G.FriendsFrame = env.NewFrame("Frame", "FriendsFrame"); _G.FriendsFrame:Hide()
    _G.CommunitiesFrame = env.NewFrame("Frame", "CommunitiesFrame"); _G.CommunitiesFrame:Hide()
    env.FinishInit()
    assert(#env.loadAddOnCalls == 0,
        "realistic login with all 14 startup-loaded Blizzard addons must NOT load QUI_SkinningPanels while panels are hidden, got " .. #env.loadAddOnCalls)

    -- Opening CommunitiesFrame triggers lazy load on first show!
    _G.CommunitiesFrame:Show()
    assert(#env.loadAddOnCalls == 1 and env.loadAddOnCalls[1] == "QUI_SkinningPanels",
        "showing startup-loaded panel (CommunitiesFrame) must lazily load QUI_SkinningPanels")

    -- 13b. Disabling AuctionHouse during combat cancels queued QUI_SkinningPanels load!
    ResetBlizzGlobals()
    local envC = CreateHarness({
        skinningEnabled = true,
        general = { skinAuctionHouse = true },
    })
    envC.FinishInit()
    envC.SetCombat(true)
    envC.FireAddonLoaded("Blizzard_AuctionHouseUI")
    assert(#envC.loadAddOnCalls == 0, "combat must defer QUI_SkinningPanels load")
    envC.profile.general.skinAuctionHouse = false
    envC.SetCombat(false)
    envC.FireEvent("PLAYER_REGEN_ENABLED")
    envC.LaterFrames()
    assert(#envC.loadAddOnCalls == 0,
        "disabling triggering panel (AuctionHouse) before combat ends must cancel queued QUI_SkinningPanels load")

    -- 13c. DeferUntilShown combat deferral (WorldMap opened in combat) + Mail disable -> open/close -> re-enable
    ResetBlizzGlobals()
    local envD = CreateHarness({
        skinningEnabled = true,
        general = { skinWorldMap = true, skinMail = true },
    })
    _G.WorldMapFrame = envD.NewFrame("Frame", "WorldMapFrame"); _G.WorldMapFrame:Hide()
    _G.MailFrame = envD.NewFrame("Frame", "MailFrame"); _G.MailFrame:Hide()
    envD.FinishInit()
    assert(loadfile("modules/skinning/frames/worldmap.lua"))("QUI", envD.ns)
    assert(loadfile("modules/skinning/frames/mail.lua"))("QUI", envD.ns)
    envD.FireAddonLoaded("Blizzard_WorldMap")
    envD.FireAddonLoaded("Blizzard_MailFrame")

    -- WorldMap opens during combat -> skins immediately (combat-safe chrome per PR #265)!
    envD.SetCombat(true)
    _G.WorldMapFrame:Show()
    assert(envD.ns.SkinBase.IsSkinned(_G.WorldMapFrame),
        "opening WorldMapFrame during combat must skin immediately without protected mutations")
    envD.SetCombat(false)

    -- Mail disabled before first show -> open & close -> re-enabled -> open MUST skin Mail!
    envD.profile.general.skinMail = false
    _G.MailFrame:Show()
    assert(not envD.ns.SkinBase.IsSkinned(_G.MailFrame), "disabled MailFrame must not skin on show")
    _G.MailFrame:Hide()
    envD.profile.general.skinMail = true
    _G.MailFrame:Show()
    assert(envD.ns.SkinBase.IsSkinned(_G.MailFrame),
        "re-enabling Mail after opening/closing while disabled must still skin MailFrame")

    -- 13d. Keystone after InstanceFrames dispatched Blizzard_ChallengesUI + Inspect skinning after enhancement
    ResetBlizzGlobals()
    local envK = CreateHarness({
        skinningEnabled = true,
        general = { skinInstanceFrames = true, skinKeystoneFrame = false, skinInspectFrame = false },
        character = { enabled = true, inspectEnabled = false },
    })
    _G.PVEFrame = envK.NewFrame("Frame", "PVEFrame"); _G.PVEFrame:Hide()
    _G.LFGParentFrame = envK.NewFrame("Frame", "LFGParentFrame")
    _G.ChallengesKeystoneFrame = envK.NewFrame("Frame", "ChallengesKeystoneFrame")
    _G.InspectFrame = envK.NewFrame("Frame", "InspectFrame")
    envK.FinishInit()
    assert(loadfile("modules/skinning/frames/instanceframes.lua"))("QUI", envK.ns)
    assert(loadfile("modules/skinning/gameplay/keystone.lua"))("QUI", envK.ns)
    assert(loadfile("modules/skinning/frames/inspect.lua"))("QUI", envK.ns)
    envK.FireAddonLoaded("Blizzard_ChallengesUI")
    assert(not envK.ns.SkinBase.IsSkinned(_G.ChallengesKeystoneFrame), "disabled keystone must not skin initially")
    -- Forever LFGParentFrame alone triggers theme refresh!
    envK.ns.SkinBase.MarkSkinned(_G.LFGParentFrame)
    assert(envK.ns.SkinDispatcher:RefreshLoadedSkinners() >= 1,
        "Forever LFGParentFrame alone must satisfy skinInstanceFrames isLoaded predicate")
    -- Now enable keystone on profile switch -> must skin ChallengesKeystoneFrame!
    envK.profile.general.skinKeystoneFrame = true
    envK.FireProfileChanged()
    assert(envK.ns.SkinBase.IsSkinned(_G.ChallengesKeystoneFrame),
        "enabling skinKeystoneFrame after Blizzard_ChallengesUI already dispatched must skin Keystone")
    -- Disable master skinning before hidden PVEFrame opens -> must NOT skin PVEFrame!
    envK.SetSkinningEnabled(false)
    _G.PVEFrame:Show()
    assert(not envK.ns.SkinBase.IsSkinned(_G.PVEFrame),
        "opening hidden PVEFrame after disabling master skinning must NOT skin PVEFrame")

    -- Re-enable master skinning, fire Blizzard_InspectUI with skinInspectFrame=false -> then enable skinInspectFrame!
    envK.SetSkinningEnabled(true)
    local inspectHooksBefore = #(_G.InspectFrame._hooks.OnShow or {})
    envK.FireAddonLoaded("Blizzard_InspectUI")
    assert(#(_G.InspectFrame._hooks.OnShow or {}) == inspectHooksBefore,
        "disabled skinInspectFrame must not hook InspectFrame")
    envK.profile.general.skinInspectFrame = true
    envK.FireProfileChanged()
    assert(#(_G.InspectFrame._hooks.OnShow or {}) > inspectHooksBefore,
        "enabling skinInspectFrame after Blizzard_InspectUI loaded must install InspectFrame hooks")

    print("  ok 13) realistic 14-addon login (0 loads), combat cancel, Mail/Keystone/Inspect/PVE toggles, Forever LFG")
end

---------------------------------------------------------------------------
-- 14. R3 Review Edge Cases: tooltip secret safety, SocialUIFrame trigger,
--     hidden panel isolation on AuctionHouse load, multi-gate combat cancel,
--     DeferUntilShown retention & live FlushDeferredShown, eager InspectGuild
--     nil guard, and combat hook deferral
---------------------------------------------------------------------------
do
    -- 14a. tooltip_inspect.lua secret-value safety & missing GetInventoryItemLink
    local slotGlobals = {
        INVSLOT_HEAD = 1, INVSLOT_NECK = 2, INVSLOT_SHOULDER = 3, INVSLOT_BACK = 15,
        INVSLOT_CHEST = 5, INVSLOT_WAIST = 6, INVSLOT_LEGS = 7, INVSLOT_FEET = 8,
        INVSLOT_WRIST = 9, INVSLOT_HAND = 10, INVSLOT_FINGER1 = 11, INVSLOT_FINGER2 = 12,
        INVSLOT_TRINKET1 = 13, INVSLOT_TRINKET2 = 14, INVSLOT_MAINHAND = 16, INVSLOT_OFFHAND = 17,
    }
    local savedSlots = {}
    for k, v in pairs(slotGlobals) do
        savedSlots[k] = _G[k]
        _G[k] = v
    end
    local useSentinel = type(_G.setfenv) == "function"
    local Secrets, restoreSecret
    if useSentinel then
        Secrets = dofile("tests/helpers/secret_sentinel.lua")
        restoreSecret = Secrets.InstallSecretStub()
    end
    local savedGetInvLink = _G.GetInventoryItemLink
    local savedCItem = _G.C_Item
    local savedTooltipProc = _G.TooltipDataProcessor
    local savedUnitGUID = _G.UnitGUID
    local savedGetTime = _G.GetTime
    local savedUnitExists = _G.UnitExists
    local savedUnitIsPlayer = _G.UnitIsPlayer
    local savedUnitIsUnit = _G.UnitIsUnit
    local savedCanInspect = _G.CanInspect
    local savedInCombat = _G.InCombatLockdown
    _G.GetInventoryItemLink = nil
    _G.C_Item = { GetItemInfo = function() return nil end, GetDetailedItemLevelInfo = function() return nil end }
    _G.TooltipDataProcessor = nil
    _G.UnitGUID = function() return "Player-1-0001" end
    _G.GetTime = function() return 100 end
    _G.UnitExists = function() return true end
    _G.UnitIsPlayer = function() return true end
    _G.UnitIsUnit = function() return false end
    _G.CanInspect = function() return true end
    _G.InCombatLockdown = function() return false end
    local tiEnv = CreateHarness({ skinningEnabled = false })
    tiEnv.ns.Helpers.IsSecretValue = _G.issecretvalue or function() return false end
    tiEnv.ns.QUI = {}
    local tiLoader = useSentinel and assert(Secrets.LoadInstrumented("modules/qol/tooltip_inspect.lua"))
        or assert(loadfile("modules/qol/tooltip_inspect.lua"))
    tiLoader("QUI", tiEnv.ns)
    local function findUp(fn, wanted, seen)
        if type(fn) ~= "function" then return nil end
        seen = seen or {}
        if seen[fn] then return nil end
        seen[fn] = true
        for i = 1, 200 do
            local n, v = debug.getupvalue(fn, i)
            if not n then return nil end
            if n == wanted then return v end
            if type(v) == "function" then
                local r = findUp(v, wanted, seen)
                if r then return r end
            end
        end
    end
    local calcFn = assert(findUp(tiEnv.ns.TooltipInspect.GetUnitInspectInfo or tiEnv.ns.TooltipInspect.Invalidate,
        "CalculateFallbackItemLevel") or findUp(tiEnv.createdFrames[#tiEnv.createdFrames]._scripts.OnEvent,
        "CalculateFallbackItemLevel"))
    -- Missing GetInventoryItemLink must return nil without error
    assert(calcFn("target") == nil, "missing GetInventoryItemLink must not crash CalculateFallbackItemLevel")
    -- Secret itemLink, secret equipSlot, secret actual/sparse ilvl must not throw
    if useSentinel then
        local secLink = Secrets.MakeSecretSentinel()
        local secEquip = Secrets.MakeSecretSentinel()
        local secIlvl = Secrets.MakeSecretSentinel()
        _G.GetInventoryItemLink = function() return secLink end
        assert(calcFn("target") == nil, "secret itemLink must be rejected safely")
        _G.GetInventoryItemLink = function() return "item:12345" end
        _G.C_Item.GetItemInfo = function() return nil, nil, nil, nil, nil, nil, nil, nil, secEquip end
        _G.C_Item.GetDetailedItemLevelInfo = function() return secIlvl, nil, secIlvl end
        assert(calcFn("target") == nil, "secret equipSlot and secret ilvls must be rejected safely")
        Secrets.RestoreSecretStub(restoreSecret)
    end
    _G.GetInventoryItemLink = savedGetInvLink
    _G.C_Item = savedCItem
    _G.TooltipDataProcessor = savedTooltipProc
    _G.UnitGUID = savedUnitGUID
    _G.GetTime = savedGetTime
    _G.UnitExists = savedUnitExists
    _G.UnitIsPlayer = savedUnitIsPlayer
    _G.UnitIsUnit = savedUnitIsUnit
    _G.CanInspect = savedCanInspect
    _G.InCombatLockdown = savedInCombat

    -- 14b. SocialUIFrame first-open triggers QUI_SkinningPanels when skinFriends = true
    ResetBlizzGlobals()
    local envSoc = CreateHarness({
        skinningEnabled = true,
        general = { skinFriends = true },
    })
    _G.SocialUIFrame = envSoc.NewFrame("Frame", "SocialUIFrame"); _G.SocialUIFrame:Hide()
    envSoc.FinishInit()
    assert(#envSoc.loadAddOnCalls == 0, "hidden SocialUIFrame must not load QUI_SkinningPanels at login")
    _G.SocialUIFrame:Show()
    assert(#envSoc.loadAddOnCalls == 1 and envSoc.loadAddOnCalls[1] == "QUI_SkinningPanels",
        "opening SocialUIFrame first must lazily load QUI_SkinningPanels")

    -- 14c. Combat hook deferral + multi-gate combat cancellation
    ResetBlizzGlobals()
    local envMC = CreateHarness({
        skinningEnabled = true,
        general = { skinAuctionHouse = true, skinProfessions = true, skinWorldMap = true, skinInstanceFrames = true },
    })
    _G.WorldMapFrame = envMC.NewFrame("Frame", "WorldMapFrame"); _G.WorldMapFrame:Hide()
    _G.PVEFrame = envMC.NewFrame("Frame", "PVEFrame"); _G.PVEFrame:Hide()
    envMC.SetCombat(true)
    envMC.SetAddonLoaded("Blizzard_AuctionHouseUI", true)
    envMC.SetAddonLoaded("Blizzard_Professions", true)
    envMC.FinishInit()
    assert(#(_G.WorldMapFrame._hooks.OnShow or {}) == 0 and #(_G.PVEFrame._hooks.OnShow or {}) == 0,
        "activating in combat must defer HookScript on WorldMapFrame and PVEFrame")
    assert(#envMC.loadAddOnCalls == 0, "combat must defer QUI_SkinningPanels load")
    -- Disable AuctionHouse (first gate) during combat while Professions (second gate) stays enabled!
    envMC.profile.general.skinAuctionHouse = false
    envMC.SetCombat(false)
    envMC.FireEvent("PLAYER_REGEN_ENABLED")
    envMC.LaterFrames()
    assert(#envMC.loadAddOnCalls == 1 and envMC.loadAddOnCalls[1] == "QUI_SkinningPanels",
        "disabling one pending panel during combat must not cancel load for another enabled panel")

    -- 14d. Bank/Merchant/Gossip/Quest disable -> open/close -> re-enable -> reopen + already-visible Mail/WorldMap master re-enable
    ResetBlizzGlobals()
    local envInt = CreateHarness({
        skinningEnabled = true,
        general = { skinBank = true, skinMerchant = true, skinGossip = true, skinQuest = true, skinMail = true, skinWorldMap = true },
    })
    _G.BankFrame = envInt.NewFrame("Frame", "BankFrame"); _G.BankFrame:Hide()
    _G.MerchantFrame = envInt.NewFrame("Frame", "MerchantFrame"); _G.MerchantFrame:Hide()
    _G.GossipFrame = envInt.NewFrame("Frame", "GossipFrame"); _G.GossipFrame:Hide()
    _G.QuestFrame = envInt.NewFrame("Frame", "QuestFrame"); _G.QuestFrame:Hide()
    _G.MailFrame = envInt.NewFrame("Frame", "MailFrame"); _G.MailFrame:Hide()
    _G.WorldMapFrame = envInt.NewFrame("Frame", "WorldMapFrame"); _G.WorldMapFrame:Hide()
    envInt.FinishInit()
    assert(loadfile("modules/skinning/frames/interaction.lua"))("QUI", envInt.ns)
    assert(loadfile("modules/skinning/frames/mail.lua"))("QUI", envInt.ns)
    assert(loadfile("modules/skinning/frames/worldmap.lua"))("QUI", envInt.ns)
    envInt.FireAddonLoaded("Blizzard_UIPanels_Game")
    envInt.FireAddonLoaded("Blizzard_MailFrame")
    envInt.FireAddonLoaded("Blizzard_WorldMap")
    -- Disable Bank/Merchant/Gossip/Quest -> open & close -> re-enable -> reopen MUST skin all 4!
    envInt.profile.general.skinBank = false
    envInt.profile.general.skinMerchant = false
    envInt.profile.general.skinGossip = false
    envInt.profile.general.skinQuest = false
    for _, f in ipairs({ _G.BankFrame, _G.MerchantFrame, _G.GossipFrame, _G.QuestFrame }) do
        f:Show()
        assert(not envInt.ns.SkinBase.IsSkinned(f), f._name .. " must not skin while disabled")
        f:Hide()
    end
    envInt.profile.general.skinBank = true
    envInt.profile.general.skinMerchant = true
    envInt.profile.general.skinGossip = true
    envInt.profile.general.skinQuest = true
    for _, f in ipairs({ _G.BankFrame, _G.MerchantFrame, _G.GossipFrame, _G.QuestFrame }) do
        f:Show()
        assert(envInt.ns.SkinBase.IsSkinned(f), f._name .. " must skin after disable -> open/close -> re-enable -> reopen")
    end
    -- Already-visible Mail & WorldMap: master skinning OFF -> open -> master skinning ON -> MUST skin immediately!
    envInt.SetSkinningEnabled(false)
    _G.MailFrame:Show()
    _G.WorldMapFrame:Show()
    assert(not envInt.ns.SkinBase.IsSkinned(_G.MailFrame) and not envInt.ns.SkinBase.IsSkinned(_G.WorldMapFrame),
        "Mail/WorldMap opened while master skinning off must stay unskinned")
    envInt.SetSkinningEnabled(true)
    assert(envInt.ns.SkinBase.IsSkinned(_G.MailFrame) and envInt.ns.SkinBase.IsSkinned(_G.WorldMapFrame),
        "re-enabling master skinning must immediately skin already-visible Mail and WorldMap via FlushDeferredShown")

    -- 14e. Eager InspectGuildFrame secret-nil guard works with skinning OFF & character.enabled == false (0 panel loads!)
    ResetBlizzGlobals()
    local envIG = CreateHarness({
        skinningEnabled = false,
        character = { enabled = false },
    })
    local secGuild = {}
    envIG.ns.Helpers.IsSecretValue = function(v) return v == secGuild end
    local origGuildShowRan = 0
    _G.InspectFrame = envIG.NewFrame("Frame", "InspectFrame")
    _G.InspectFrame.unit = "target"
    _G.InspectGuildFrame = envIG.NewFrame("Frame", "InspectGuildFrame")
    _G.InspectGuildFrame.guildName = { SetText = function(self, t) self.text = t end }
    _G.InspectGuildFrame:SetScript("OnShow", function() origGuildShowRan = origGuildShowRan + 1 end)
    local savedPDI = _G.C_PaperDollInfo
    local savedInspectLoadUI = _G.InspectFrame_LoadUI
    _G.C_PaperDollInfo = { GetInspectGuildInfo = function() return 0, 0, secGuild end }
    _G.InspectFrame_LoadUI = function() end
    envIG.FinishInit()
    assert(loadfile("modules/qol/tooltip_inspect.lua"))("QUI", envIG.ns)
    envIG.FireAddonLoaded("Blizzard_InspectUI")
    assert(#envIG.loadAddOnCalls == 0, "InspectGuild guard must NOT load QUI_SkinningPanels when skinning is off")
    assert(not envIG.ns.SkinDispatcher:GetStats().listeningAddonLoaded,
        "SkinDispatcher must keep ADDON_LOADED disabled when skinning is off")
    assert(envIG.CountActiveAddonLoadedFrames() == 0,
        "tooltip_inspect must unregister ADDON_LOADED once Blizzard_InspectUI has loaded")
    _G.InspectGuildFrame._scripts.OnShow(_G.InspectGuildFrame)
    assert(origGuildShowRan == 0 and _G.InspectGuildFrame.guildName.text == "",
        "eager InspectGuild nil guard must skip secret guild update even when skinning & character are disabled")
    _G.C_PaperDollInfo = savedPDI
    _G.InspectFrame_LoadUI = savedInspectLoadUI

    -- 14f. Hidden Delves/Communities/PVPMatch stay unskinned & unrefreshed when QUI_SkinningPanels loads for AuctionHouse
    ResetBlizzGlobals()
    local envIso = CreateHarness({
        skinningEnabled = true,
        general = { skinAuctionHouse = true, skinDelves = true, skinCommunities = true, skinPVPMatch = true },
    })
    _G.DelvesCompanionConfigurationFrame = envIso.NewFrame("Frame", "DelvesCompanionConfigurationFrame"); _G.DelvesCompanionConfigurationFrame:Hide()
    _G.CommunitiesFrame = envIso.NewFrame("Frame", "CommunitiesFrame"); _G.CommunitiesFrame:Hide()
    _G.PVPMatchScoreboard = envIso.NewFrame("Frame", "PVPMatchScoreboard"); _G.PVPMatchScoreboard:Hide()
    envIso.SetAddonLoaded("Blizzard_DelvesCompanionConfiguration", true)
    envIso.SetAddonLoaded("Blizzard_Communities", true)
    envIso.SetAddonLoaded("Blizzard_PVPMatch", true)
    envIso.FinishInit()
    assert(loadfile("modules/skinning/frames/delves.lua"))("QUI", envIso.ns)
    assert(loadfile("modules/skinning/frames/social.lua"))("QUI", envIso.ns)
    assert(loadfile("modules/skinning/frames/pvpmatch.lua"))("QUI", envIso.ns)
    envIso.ns.SkinDispatcher:SyncState()
    assert(not envIso.ns.SkinBase.IsSkinned(_G.DelvesCompanionConfigurationFrame),
        "loading QUI_SkinningPanels must NOT skin hidden DelvesCompanionConfigurationFrame")
    assert(not envIso.ns.SkinBase.IsSkinned(_G.CommunitiesFrame),
        "loading QUI_SkinningPanels must NOT skin hidden CommunitiesFrame")
    assert(not envIso.ns.SkinBase.IsSkinned(_G.PVPMatchScoreboard),
        "loading QUI_SkinningPanels must NOT skin hidden PVPMatchScoreboard")
    assert(envIso.ns.SkinDispatcher:RefreshLoadedSkinners() == 0,
        "RefreshLoadedSkinners must skip unopened Delves, Communities, and PVPMatch panels")

    for k in pairs(slotGlobals) do
        _G[k] = savedSlots[k]
    end

    print("  ok 14) R3 fixes: tooltip secret safety, SocialUIFrame, combat hook/cancel, Bank/Merchant/Gossip/Quest/Mail/Map retention, eager InspectGuild guard, hidden panel isolation")
end

-- =========================================================================
-- Test 15: R4 fixes — mail.lua OnAddOnLoaded exact call, eager INSPECT_READY
--          GUID replay, character live-enable subscription, hidden Taxi/RaF/
--          AddFriend/PetStable isolation, authoritative theme-refresh gating,
--          and full GetItemInfo/C_TooltipInfo fallback in tooltip_inspect
-- =========================================================================
do
    -- 15a. mail.lua preserves exact 3-arg SkinBase.OnAddOnLoaded("Blizzard_MailFrame", SkinMail, 0)
    local mailFh = assert(io.open("modules/skinning/frames/mail.lua", "rb"))
    local mailSrc = mailFh:read("*a")
    mailFh:close()
    assert(mailSrc:find('SkinBase.OnAddOnLoaded("Blizzard_MailFrame", SkinMail, 0)', 1, true),
        "mail.lua must preserve exact 3-arg OnAddOnLoaded signature for mail_frame_skinning_consistency_test")

    -- 15b. Character live-enable via QUI_Modules("character") installs CharacterFrame trigger
    ResetBlizzGlobals()
    local envChar = CreateHarness({
        skinningEnabled = true,
        general = { skinCharacterFrame = false },
        character = { enabled = false },
    })
    local subscribers = {}
    envChar.ns.QUI_Modules = {
        Subscribe = function(_, id, fn)
            subscribers[id] = subscribers[id] or {}
            subscribers[id][#subscribers[id] + 1] = fn
        end,
        NotifyChanged = function(_, id)
            for _, fn in ipairs(subscribers[id] or {}) do fn() end
        end,
    }
    -- Reload dispatcher with QUI_Modules present so it subscribes cleanly
    envChar.ns.SkinDispatcher = nil
    assert(loadfile("modules/skinning/dispatcher.lua"))("QUI", envChar.ns)
    _G.CharacterFrame = envChar.NewFrame("Frame", "CharacterFrame"); _G.CharacterFrame:Hide()
    envChar.FinishInit()
    _G.CharacterFrame:Show()
    assert(#envChar.loadAddOnCalls == 0,
        "CharacterFrame with both character.enabled=false and skinCharacterFrame=false must not load companion")
    _G.CharacterFrame:Hide()
    envChar.profile.character.enabled = true
    envChar.ns.QUI_Modules:NotifyChanged("character")
    _G.CharacterFrame:Show()
    assert(#envChar.loadAddOnCalls == 1 and envChar.loadAddOnCalls[1] == "QUI_SkinningPanels",
        "enabling character live via QUI_Modules must install CharacterFrame trigger and load companion")

    -- 15c. Hidden TaxiFrame, RecruitAFriend dialogs, Forever AddFriendFrame, Forever PetStableFrame
    --      stay unskinned when QUI_SkinningPanels loads on AuctionHouse; unopened Professions /
    --      EncounterJournal / disabled Keystone receive 0 theme refreshes!
    ResetBlizzGlobals()
    local envHid = CreateHarness({
        skinningEnabled = true,
        general = {
            skinAuctionHouse = true, skinFlightMap = true, skinFriends = true, skinStable = true,
            skinProfessions = true, skinEncounterJournal = true, skinKeystoneFrame = false,
        },
    })
    envHid.ns.Client = { isForever = true, isRetail = false }
    _G.TaxiFrame = envHid.NewFrame("Frame", "TaxiFrame"); _G.TaxiFrame:Hide()
    _G.RecruitAFriendRewardsFrame = envHid.NewFrame("Frame", "RecruitAFriendRewardsFrame"); _G.RecruitAFriendRewardsFrame:Hide()
    _G.RecruitAFriendRecruitmentFrame = envHid.NewFrame("Frame", "RecruitAFriendRecruitmentFrame"); _G.RecruitAFriendRecruitmentFrame:Hide()
    _G.AddFriendFrame = envHid.NewFrame("Frame", "AddFriendFrame"); _G.AddFriendFrame:Hide()
    _G.PetStableFrame = envHid.NewFrame("Frame", "PetStableFrame"); _G.PetStableFrame:Hide()
    _G.ProfessionsFrame = envHid.NewFrame("Frame", "ProfessionsFrame"); _G.ProfessionsFrame:Hide()
    _G.EncounterJournal = envHid.NewFrame("Frame", "EncounterJournal"); _G.EncounterJournal:Hide()
    _G.ChallengesKeystoneFrame = envHid.NewFrame("Frame", "ChallengesKeystoneFrame"); _G.ChallengesKeystoneFrame:Hide()
    envHid.SetAddonLoaded("Blizzard_UIPanels_Game", true)
    envHid.SetAddonLoaded("Blizzard_FriendsFrame", true)
    envHid.SetAddonLoaded("Blizzard_AddFriend", true)
    envHid.SetAddonLoaded("Blizzard_StableUI", true)
    envHid.SetAddonLoaded("Blizzard_Professions", true)
    envHid.SetAddonLoaded("Blizzard_EncounterJournal", true)
    envHid.SetAddonLoaded("Blizzard_ChallengesUI", true)
    envHid.FinishInit()
    assert(loadfile("modules/skinning/frames/worldmap.lua"))("QUI", envHid.ns)
    assert(loadfile("modules/skinning/frames/social.lua"))("QUI", envHid.ns)
    assert(loadfile("modules/skinning/frames/misc_frames.lua"))("QUI", envHid.ns)
    assert(loadfile("modules/skinning/frames/professions.lua"))("QUI", envHid.ns)
    assert(loadfile("modules/skinning/frames/journals.lua"))("QUI", envHid.ns)
    assert(loadfile("modules/skinning/gameplay/keystone.lua"))("QUI", envHid.ns)
    envHid.ns.SkinDispatcher:SyncState()
    assert(not envHid.ns.SkinBase.IsSkinned(_G.TaxiFrame), "hidden TaxiFrame must stay unskinned on companion load")
    assert(not envHid.ns.SkinBase.GetFrameData(_G.RecruitAFriendRewardsFrame, "qRecruitDialogHooked"),
        "hidden RecruitAFriendRewardsFrame must stay unskinned on companion load")
    assert(not envHid.ns.SkinBase.GetFrameData(_G.RecruitAFriendRecruitmentFrame, "qRecruitDialogHooked"),
        "hidden RecruitAFriendRecruitmentFrame must stay unskinned on companion load")
    assert(not envHid.ns.SkinBase.GetBackdrop(_G.AddFriendFrame),
        "hidden Forever AddFriendFrame must stay unskinned on companion load")
    assert(not envHid.ns.SkinBase.IsSkinned(_G.PetStableFrame),
        "hidden Forever PetStableFrame must stay unskinned on companion load")
    assert(envHid.ns.SkinDispatcher:RefreshLoadedSkinners() == 0,
        "RefreshLoadedSkinners must skip unopened Professions, EncounterJournal, and disabled Keystone")

    -- 15d. Tooltip item-level fallback preserves GetItemInfo (636) and C_TooltipInfo before companion loads,
    --      AND eager INSPECT_READY preserves readable GUID across combat deferral!
    ResetBlizzGlobals()
    local envTI = CreateHarness({
        skinningEnabled = true,
        character = { enabled = true },
    })
    local slotGlobals15 = {
        INVSLOT_HEAD = 1, INVSLOT_NECK = 2, INVSLOT_SHOULDER = 3, INVSLOT_CHEST = 5,
        INVSLOT_WAIST = 6, INVSLOT_LEGS = 7, INVSLOT_FEET = 8, INVSLOT_WRIST = 9,
        INVSLOT_HAND = 10, INVSLOT_FINGER1 = 11, INVSLOT_FINGER2 = 12,
        INVSLOT_TRINKET1 = 13, INVSLOT_TRINKET2 = 14, INVSLOT_BACK = 15,
        INVSLOT_MAINHAND = 16, INVSLOT_OFFHAND = 17,
    }
    local savedSlots15 = {}
    for k, v in pairs(slotGlobals15) do savedSlots15[k] = _G[k]; _G[k] = v end
    local savedSlotLink = _G.GetInventoryItemLink
    local savedCItem = _G.C_Item
    local savedCTip = _G.C_TooltipInfo
    local savedUnitGUID = _G.UnitGUID
    local savedItemLevelFmt = _G.ITEM_LEVEL
    _G.GetInventoryItemLink = function(_, slot) return "|Hitem:19019::::::::80:::::|h[Thunderfury]|h" end
    _G.C_Item = {
        GetDetailedItemLevelInfo = function() return nil end,
        GetItemInfo = function() return "Thunderfury", nil, 5, 636, 0, nil, nil, nil, "INVTYPE_WEAPON" end,
    }
    _G.C_TooltipInfo = {
        GetInventoryItem = function()
            return {
                lines = {
                    { type = 42, leftText = "Item Level 500" },
                    { type = 31, leftText = "Item Level 645" },
                },
            }
        end,
    }
    _G.ITEM_LEVEL = "Item Level %d"
    _G.UnitGUID = function(u) return u == "target" and "Player-1234-ABCDEF01" or nil end
    envTI.ns.Helpers.SafeValue = function(v) return v end
    envTI.FinishInit()
    assert(loadfile("modules/qol/tooltip_inspect.lua"))("QUI", envTI.ns)
    assert(envTI.ns.TooltipInspect.GetSlotItemLevel("target", 1) == 636,
        "eager GetSlotItemLevel must fall back to C_Item.GetItemInfo (636) before companion loads")
    _G.C_Item.GetItemInfo = function() return "Thunderfury", nil, 5, nil, 0, nil, nil, nil, "INVTYPE_WEAPON" end
    assert(envTI.ns.TooltipInspect.GetSlotItemLevel("target", 1) == 645,
        "eager GetSlotItemLevel must fall back to C_TooltipInfo.GetInventoryItem (645) before companion loads")
    -- Fire INSPECT_READY during combat -> ns._lastInspectReadyGUID must still be preserved!
    envTI.SetCombat(true)
    envTI.FireEvent("INSPECT_READY", "Player-1234-ABCDEF01")
    assert(envTI.ns._lastInspectReadyGUID == "Player-1234-ABCDEF01",
        "eager INSPECT_READY handler must record readable GUID even during combat deferral")
    _G.GetInventoryItemLink = savedSlotLink
    _G.C_Item = savedCItem
    _G.C_TooltipInfo = savedCTip
    _G.UnitGUID = savedUnitGUID
    _G.ITEM_LEVEL = savedItemLevelFmt
    for k in pairs(slotGlobals15) do _G[k] = savedSlots15[k] end

    -- 15e. CharacterChrome OnAccentChanged & QUI_RefreshCharacterPane do not style hidden uninitialized CharacterFrame
    ResetBlizzGlobals()
    local envCh = CreateHarness({
        skinningEnabled = true,
        general = { skinCharacterFrame = true },
        character = { enabled = true },
    })
    local accentCbs = {}
    _G.QUI = _G.QUI or {}
    _G.QUI.GUI = {
        OnAccentChanged = function(_, fn) accentCbs[#accentCbs + 1] = fn end,
    }
    _G.CharacterFrame = envCh.NewFrame("Frame", "CharacterFrame"); _G.CharacterFrame:Hide()
    _G.CharacterFrame.CloseButton = envCh.NewFrame("Button", "CharacterFrameCloseButton", _G.CharacterFrame)
    envCh.FinishInit()
    assert(loadfile("modules/skinning/frames/character_chrome.lua"))("QUI", envCh.ns)
    assert(not envCh.ns.CharacterChrome.IsInitialized(), "hidden CharacterFrame must defer CharacterChrome initialization")
    for _, fn in ipairs(accentCbs) do fn() end
    assert(not envCh.ns.SkinBase.GetBackdrop(_G.CharacterFrame.CloseButton),
        "OnAccentChanged must NOT style hidden CharacterFrame.CloseButton before CharacterChrome initializes")

    -- 15f. Disabled Inspect (skinInspectFrame=false, inspectEnabled=false, Lite off) loads 0 companions
    ResetBlizzGlobals()
    local envDisIns = CreateHarness({
        skinningEnabled = true,
        general = { skinInspectFrame = false },
        character = { enabled = true, inspectEnabled = false, inspectLiteShowPerSlot = false, inspectLiteShowOverall = false },
    })
    envDisIns.FinishInit()
    envDisIns.FireAddonLoaded("Blizzard_InspectUI")
    assert(#envDisIns.loadAddOnCalls == 0,
        "opening Inspect with all Inspect features disabled must NOT load QUI_SkinningPanels")

    -- 15g. Retail & Classic mirror timers (separated so Retail keeps 0-refresh check!):
    --      Retail: hidden timers stay unstyled & get 0 theme refreshes; Edit Mode Show() styles;
    --      disabling master skips newly shown timer; live re-enable immediately catches it up!
    ResetBlizzGlobals()
    local envMTR = CreateHarness({
        skinningEnabled = true,
        general = { skinMirrorTimers = true },
    })
    local function makeMirrorFrame(harness, name, shown)
        local mf = harness.NewFrame("Frame", name)
        if shown then mf:Show() else mf:Hide() end
        mf.StatusBar = harness.NewFrame("StatusBar", name .. "StatusBar", mf)
        local tex = harness.NewFrame("Texture", nil, mf.StatusBar)
        tex.AddMaskTexture = function() end
        mf.StatusBar.GetStatusBarTexture = function() return tex end
        mf.StatusBar.CreateMaskTexture = function() return harness.NewFrame("MaskTexture", nil, mf.StatusBar) end
        mf.Setup = function() end
        return mf
    end
    local mt1 = makeMirrorFrame(envMTR, "MirrorTimerBar1", false)
    local mt2 = makeMirrorFrame(envMTR, "MirrorTimerBar2", false)
    _G.MirrorTimerContainer = { mirrorTimers = { mt1, mt2 } }
    envMTR.SetAddonLoaded("Blizzard_MirrorTimer", true)
    envMTR.FinishInit()
    assert(loadfile("modules/skinning/frames/misc_frames.lua"))("QUI", envMTR.ns)
    envMTR.ns.SkinDispatcher:SyncState()
    assert(not envMTR.ns.SkinBase.GetFrameData(mt1, "backdrop"),
        "hidden Retail mirror timer must NOT be styled on companion load")
    assert(envMTR.ns.SkinDispatcher:RefreshLoadedSkinners() == 0,
        "hidden unstyled Retail mirror timers must get 0 theme refreshes")
    mt1:Show() -- Edit Mode shows timer directly without calling Setup
    assert(envMTR.ns.SkinBase.GetFrameData(mt1, "backdrop") ~= nil,
        "Retail mirror timer shown via Edit Mode (OnShow without Setup) must be styled")
    assert(envMTR.ns.SkinDispatcher:RefreshLoadedSkinners() == 1,
        "styled Retail mirror timer must receive theme refresh")
    -- Disable master skinning -> newly shown mt2 stays unstyled -> live re-enable catches it up!
    envMTR.SetSkinningEnabled(false)
    mt2:Show()
    assert(not envMTR.ns.SkinBase.GetFrameData(mt2, "backdrop"),
        "showing a hidden Retail mirror timer after master skinning is disabled must NOT style it")
    envMTR.SetSkinningEnabled(true)
    assert(envMTR.ns.SkinBase.GetFrameData(mt2, "backdrop") ~= nil,
        "live re-enabling master skinning must immediately catch up visible Retail mirror timer")
    _G.MirrorTimerContainer = nil

    -- 15g-classic. Already-visible legacy MirrorTimer1 is caught up on init; disabled master skips
    --              newly shown MirrorTimer2, and live re-enable immediately catches it up!
    ResetBlizzGlobals()
    local envMTC = CreateHarness({
        skinningEnabled = true,
        general = { skinMirrorTimers = true },
    })
    local legacyMT1 = makeMirrorFrame(envMTC, "MirrorTimer1", true)
    local legacyMT2 = makeMirrorFrame(envMTC, "MirrorTimer2", false)
    _G.MIRRORTIMER_NUMTIMERS = 3
    _G.MirrorTimer_Show = function() end
    envMTC.SetAddonLoaded("Blizzard_MirrorTimer", true)
    envMTC.FinishInit()
    assert(loadfile("modules/skinning/frames/misc_frames.lua"))("QUI", envMTC.ns)
    envMTC.ns.SkinDispatcher:SyncState()
    assert(envMTC.ns.SkinBase.GetFrameData(legacyMT1, "backdrop") ~= nil,
        "already-visible legacy MirrorTimer1 must be styled on first-show catch-up")
    assert(not envMTC.ns.SkinBase.GetFrameData(legacyMT2, "backdrop"),
        "hidden legacy MirrorTimer2 must NOT be styled on init")
    envMTC.SetSkinningEnabled(false)
    legacyMT2:Show()
    _G.MirrorTimer_Show()
    assert(not envMTC.ns.SkinBase.GetFrameData(legacyMT2, "backdrop"),
        "showing legacy MirrorTimer2 while master skinning is disabled must NOT style it")
    envMTC.SetSkinningEnabled(true)
    assert(envMTC.ns.SkinBase.GetFrameData(legacyMT2, "backdrop") ~= nil,
        "live re-enabling master skinning must immediately catch up visible legacy MirrorTimer2")
    _G.MirrorTimer_Show = nil
    _G.MirrorTimer1 = nil
    _G.MirrorTimer1StatusBar = nil
    _G.MirrorTimer2 = nil
    _G.MirrorTimer2StatusBar = nil
    _G.MIRRORTIMER_NUMTIMERS = nil

    -- 15h. Live setting gate skips disabled AuctionHouse on theme refresh; CraftingOrders does not
    --      mark Professions loaded; dispatched-but-unskinned WeeklyRewards / Inspect get 0 refreshes
    ResetBlizzGlobals()
    local envRef = CreateHarness({
        skinningEnabled = true,
        general = {
            skinAuctionHouse = true, skinProfessions = true, skinCraftingOrders = true,
            skinWeeklyRewards = true, skinInspectFrame = true,
        },
    })
    _G.AuctionHouseFrame = envRef.NewFrame("Frame", "AuctionHouseFrame"); _G.AuctionHouseFrame:Show()
    _G.ProfessionsFrame = envRef.NewFrame("Frame", "ProfessionsFrame"); _G.ProfessionsFrame:Hide()
    _G.ProfessionsCustomerOrdersFrame = envRef.NewFrame("Frame", "ProfessionsCustomerOrdersFrame"); _G.ProfessionsCustomerOrdersFrame:Hide()
    -- Dispatch Blizzard_WeeklyRewards and Blizzard_InspectUI while their frames do not yet exist
    -- so IsAddonDispatched() is genuinely true while their frames remain unskinned!
    envRef.SetAddonLoaded("Blizzard_WeeklyRewards", true)
    envRef.SetAddonLoaded("Blizzard_InspectUI", true)
    envRef.FinishInit()
    assert(loadfile("modules/skinning/frames/auctionhouse.lua"))("QUI", envRef.ns)
    assert(loadfile("modules/skinning/frames/professions.lua"))("QUI", envRef.ns)
    assert(loadfile("modules/skinning/frames/craftingorders.lua"))("QUI", envRef.ns)
    assert(loadfile("modules/skinning/frames/weeklyrewards.lua"))("QUI", envRef.ns)
    assert(loadfile("modules/skinning/frames/inspect.lua"))("QUI", envRef.ns)
    assert(envRef.ns.SkinDispatcher:IsAddonDispatched("Blizzard_WeeklyRewards")
        and envRef.ns.SkinDispatcher:IsAddonDispatched("Blizzard_InspectUI"),
        "precondition: both WeeklyRewards and InspectUI must be genuinely dispatched")
    _G.WeeklyRewardsFrame = envRef.NewFrame("Frame", "WeeklyRewardsFrame"); _G.WeeklyRewardsFrame:Hide()
    _G.InspectFrame = envRef.NewFrame("Frame", "InspectFrame"); _G.InspectFrame:Hide()
    envRef.ns.SkinBase.MarkSkinned(_G.AuctionHouseFrame)
    envRef.ns.SkinBase.MarkSkinned(_G.ProfessionsCustomerOrdersFrame)
    envRef.profile.general.skinAuctionHouse = false
    assert(envRef.ns.SkinDispatcher:RefreshLoadedSkinners() == 1,
        "RefreshLoadedSkinners must skip disabled AH & unopened Professions/WeeklyRewards/Inspect, refreshing only CraftingOrders")
    -- Absent default-off settings, skinPetition (gated by skinGuildRegistrar), and RegisterAddonSkinner settingKey:
    local customRefreshed = 0
    envRef.ns.SkinDispatcher:RegisterAddonSkinner("testCustomSkinner", {
        addons = "Blizzard_InspectUI",
        settingKey = "skinCustomTest",
        init = function() end,
        refresh = function() customRefreshed = customRefreshed + 1 end,
        isLoaded = function() return true end,
    })
    _G.PetitionFrame = envRef.NewFrame("Frame", "PetitionFrame"); _G.PetitionFrame:Show()
    local petRefreshed = 0
    envRef.ns.SkinBase.RegisterSkinRefresh("skinPetition", {
        refresh = function() petRefreshed = petRefreshed + 1 end,
    }, { isLoaded = function() return true end })
    envRef.profile.general.skinCraftingOrders = nil -- absent default-off key must NOT refresh!
    envRef.profile.general.skinGuildRegistrar = false
    envRef.profile.general.skinCustomTest = false
    assert(envRef.ns.SkinDispatcher:RefreshLoadedSkinners() == 0 and petRefreshed == 0 and customRefreshed == 0,
        "absent default-off setting, disabled skinPetition, and RegisterAddonSkinner settingKey must all skip refresh")
    envRef.profile.general.skinGuildRegistrar = true
    envRef.profile.general.skinCustomTest = true
    assert(envRef.ns.SkinDispatcher:RefreshLoadedSkinners() == 2 and petRefreshed == 1 and customRefreshed == 1,
        "re-enabling skinGuildRegistrar and RegisterAddonSkinner settingKey must restore refreshes")

    -- 15i. Independently opened RecruitAFriendRewardsFrame & Forever AddFriendFrame get theme refreshes
    ResetBlizzGlobals()
    local envSoc = CreateHarness({
        skinningEnabled = true,
        general = { skinFriends = true },
    })
    envSoc.ns.Client = { isForever = true, isRetail = false }
    _G.RecruitAFriendRewardsFrame = envSoc.NewFrame("Frame", "RecruitAFriendRewardsFrame"); _G.RecruitAFriendRewardsFrame:Hide()
    _G.AddFriendFrame = envSoc.NewFrame("Frame", "AddFriendFrame"); _G.AddFriendFrame:Hide()
    envSoc.SetAddonLoaded("Blizzard_FriendsFrame", true)
    envSoc.FinishInit()
    assert(loadfile("modules/skinning/frames/social.lua"))("QUI", envSoc.ns)
    envSoc.ns.SkinDispatcher:SyncState()
    assert(envSoc.ns.SkinDispatcher:RefreshLoadedSkinners() == 0,
        "hidden RaF & AddFriend dialogs must get 0 refreshes before opening")
    _G.RecruitAFriendRewardsFrame:Show()
    assert(envSoc.ns.SkinBase.IsSkinned(_G.RecruitAFriendRewardsFrame),
        "opening RecruitAFriendRewardsFrame must skin it")
    assert(envSoc.ns.SkinDispatcher:RefreshLoadedSkinners() == 1,
        "independently opened RecruitAFriendRewardsFrame must receive theme refresh")

    -- 15j. Disabled Character installs 0 OnShow hooks when character_chrome loads (WhenLoggedIn runs
    --      immediately post-FinishInit), and both NotifyChanged("character") and profile switch
    --      to enhancement-only activate CharacterChrome!
    ResetBlizzGlobals()
    local envDisCh = CreateHarness({
        skinningEnabled = true,
        general = { skinCharacterFrame = false },
        character = { enabled = false },
    })
    _G.CharacterFrame = envDisCh.NewFrame("Frame", "CharacterFrame"); _G.CharacterFrame:Hide()
    local charHookCount = 0
    local origCharHook = _G.CharacterFrame.HookScript
    _G.CharacterFrame.HookScript = function(self, ev, fn)
        if ev == "OnShow" then charHookCount = charHookCount + 1 end
        return origCharHook(self, ev, fn)
    end
    envDisCh.SetAddonLoaded("QUI_SkinningPanels", true)
    envDisCh.FinishInit()
    assert(loadfile("modules/skinning/frames/character_chrome.lua"))("QUI", envDisCh.ns)
    assert(charHookCount == 0 and not envDisCh.ns.CharacterChrome.IsInitialized(),
        "character_chrome must NOT hook CharacterFrame OnShow when both Character settings are off, got " .. charHookCount)
    -- Profile switch to enhancement-only activates CharacterChrome via SkinDispatcher HUD activator:
    envDisCh.profile.character.enabled = true
    envDisCh.FireProfileChanged()
    assert(charHookCount == 1,
        "profile switch to character.enabled=true must activate CharacterChrome deferred init, got " .. charHookCount)
    _G.CharacterFrame:Show()
    assert(envDisCh.ns.CharacterChrome.IsInitialized(),
        "opening CharacterFrame after profile switch to enhancement-only must initialize CharacterChrome")

    -- Also verify QUI_Modules:NotifyChanged("character") activates CharacterChrome live:
    ResetBlizzGlobals()
    local envLiveCh = CreateHarness({
        skinningEnabled = true,
        general = { skinCharacterFrame = false },
        character = { enabled = false },
    })
    _G.CharacterFrame = envLiveCh.NewFrame("Frame", "CharacterFrame"); _G.CharacterFrame:Hide()
    local liveChHooks = 0
    local origLiveChHook = _G.CharacterFrame.HookScript
    _G.CharacterFrame.HookScript = function(self, ev, fn)
        if ev == "OnShow" then liveChHooks = liveChHooks + 1 end
        return origLiveChHook(self, ev, fn)
    end
    envLiveCh.SetAddonLoaded("QUI_SkinningPanels", true)
    envLiveCh.FinishInit()
    assert(loadfile("modules/skinning/frames/character_chrome.lua"))("QUI", envLiveCh.ns)
    assert(liveChHooks == 0, "disabled Character starts with 0 OnShow hooks")
    envLiveCh.profile.character.enabled = true
    envLiveCh.ns.QUI_Modules:NotifyChanged("character")
    assert(liveChHooks == 1,
        "NotifyChanged('character') must activate CharacterChrome deferred init, got " .. liveChHooks)
    _G.CharacterFrame:Show()
    assert(envLiveCh.ns.CharacterChrome.IsInitialized(),
        "opening CharacterFrame after NotifyChanged('character') must initialize CharacterChrome")

    -- 15k. Enabling Inspect Lite live (with real CharacterShared.GetSettings) after Blizzard_InspectUI
    --      already loaded registers INSPECT_READY via RefreshInspectLiteToggle -> SyncState(), AND
    --      subsequent UpdateInspectFrame calls trigger 0 global SkinDispatcher:SyncState() runs!
    ResetBlizzGlobals()
    for k, v in pairs(slotGlobals15) do _G[k] = v end
    local envLite = CreateHarness({
        skinningEnabled = true,
        general = { skinInspectFrame = true },
        character = { enabled = true, inspectEnabled = false, inspectLiteShowOverall = false, inspectLiteShowPerSlot = false },
    })
    _G.InspectFrame = envLite.NewFrame("Frame", "InspectFrame"); _G.InspectFrame:Show()
    _G.InspectFrame.unit = "target"
    _G.UnitGUID = function() return "Player-9999-LIVE" end
    _G.UnitExists = function() return true end
    _G.GetInspectSpecialization = function() return 0 end
    _G.GetInventoryItemLink = function() return nil end
    _G.C_PaperDollInfo = { GetInspectItemLevel = function() return 630 end }
    local liteUpdates = 0
    _G.QUI.CharacterShared = {
        GetSettings = function() return envLite.profile.character end,
        ScheduleUpdate = function() liteUpdates = liteUpdates + 1 end,
    }
    envLite.ns.QUI = _G.QUI
    envLite.ns.Helpers.GetFont = function() return "Fonts\\FRIZQT__.TTF" end
    envLite.ns.Helpers.CreateDBGetter = function(key)
        return function() return envLite.profile[key] end
    end
    envLite.SetAddonLoaded("Blizzard_InspectUI", true)
    envLite.FinishInit()
    local hudRuns = 0
    envLite.ns.SkinDispatcher:RegisterHudActivator("probeUnrelatedHud", function()
        hudRuns = hudRuns + 1
    end)
    assert(loadfile("modules/skinning/character_pane/inspect.lua"))("QUI", envLite.ns)
    local inspectEventFrame = nil
    for _, f in ipairs(envLite.createdFrames) do
        if f._scripts and f._scripts.OnEvent and not f._name then
            inspectEventFrame = f
        end
    end
    assert(inspectEventFrame and not inspectEventFrame._events.INSPECT_READY,
        "INSPECT_READY must stay unregistered while all Inspect overlay/Lite flags are off")
    -- Load real character_pane_content.lua and capture ACTUAL checkbox & slider callbacks!
    local widgetCallbacks = {}
    _G.QUI.GUI = {
        CreateFormCheckbox = function(_, _, _, key, _, cb)
            widgetCallbacks[key] = cb
            return envLite.NewFrame("CheckButton")
        end,
        CreateFormSlider = function(_, _, _, _, _, _, key, _, cb)
            widgetCallbacks[key] = cb
            return envLite.NewFrame("Slider")
        end,
        CreateFormDropdown = function(_, _, _, _, key, _, cb)
            widgetCallbacks[key] = cb
            return envLite.NewFrame("Frame")
        end,
        CreateButton = function() return envLite.NewFrame("Button") end,
    }
    envLite.ns.QUI_Options = {
        GetDB = function() return envLite.profile end,
        BuildSettingRow = function(_, _, w) return w end,
        GetFontList = function() return {} end,
    }
    envLite.ns.QUI_SettingsLayoutShared = {
        MakeLayout = function()
            return {
                headerAt = function() end,
                sectionAt = function()
                    return { frame = envLite.NewFrame("Frame"), AddRow = function() end }
                end,
                closeSection = function() end,
                placeCustom = function() end,
                finish = function() end,
            }
        end,
    }
    assert(loadfile("modules/skinning/character_pane/settings/character_pane_content.lua"))("QUI", envLite.ns)
    envLite.ns.QUI_CharacterOptions.BuildCharacterPaneTab(envLite.NewFrame("Frame"))
    assert(type(widgetCallbacks.inspectLiteShowOverall) == "function"
        and type(widgetCallbacks.inspectLiteShowPerSlot) == "function"
        and type(widgetCallbacks.inspectLiteOverallFontSize) == "function",
        "BuildCharacterPaneTab must wire Inspect Lite checkbox and slider callbacks")
    -- Slider callback must NOT invoke SyncState / HUD activators:
    local hudRunsBeforeSlider = hudRuns
    widgetCallbacks.inspectLiteOverallFontSize()
    assert(hudRuns == hudRunsBeforeSlider,
        "Inspect Lite slider callback must NOT call SkinDispatcher:SyncState()")
    -- Real inspectLiteShowOverall checkbox callback MUST call SyncState() and register INSPECT_READY:
    envLite.profile.character.inspectLiteShowOverall = true
    widgetCallbacks.inspectLiteShowOverall()
    assert(inspectEventFrame._events.INSPECT_READY == true,
        "enabling inspectLiteShowOverall via real checkbox callback must register INSPECT_READY")
    local updatesBefore = liteUpdates
    inspectEventFrame._scripts.OnEvent(inspectEventFrame, "INSPECT_READY", "Player-9999-LIVE")
    assert(liteUpdates == updatesBefore + 1,
        "INSPECT_READY after live-enabling Inspect Lite must increment CharacterShared.ScheduleUpdate")
    -- Real inspectLiteShowPerSlot checkbox callback MUST also invoke SyncState():
    local hudRunsBeforePerSlot = hudRuns
    widgetCallbacks.inspectLiteShowPerSlot()
    assert(hudRuns == hudRunsBeforePerSlot + 1,
        "inspectLiteShowPerSlot checkbox callback must call SkinDispatcher:SyncState()")
    -- Repeated post-init UpdateInspectFrame calls must trigger ZERO global SyncState / HUD runs:
    local hudRunsBefore = hudRuns
    for _ = 1, 10 do
        envLite.ns.InspectPane.UpdateInspectFrame()
    end
    assert(hudRuns == hudRunsBefore,
        "repeated UpdateInspectFrame calls must NOT invoke SkinDispatcher:SyncState() (hudRuns delta="
            .. (hudRuns - hudRunsBefore) .. ")")

    print("  ok 15) R4-R7 fixes: mail 3-arg, character live-enable & profile switch, Inspect Lite live-enable, disabled Inspect/Character, hidden Taxi/RaF/AddFriend/Stable/MirrorTimers + Edit Mode, live refresh gates, eager ilvl (type 31) & INSPECT_READY replay")
end

print("PASS: perf_04_skinning_test (all 15 test suites passed)")
