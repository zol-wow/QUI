-- tools/perf_tests/perf_03_lod_layoutmode_alts_test.lua
-- Regression & performance verification suite for Performance Optimization #03:
--   1. Fix LoadEnabledLODModules() loadPolicy bug + profile/context gating for
--      QUI_Bags, QUI_DamageMeter, QUI_Reminders, and QUI_UnderlightAnglerHelper.
--   2. Gate ApplyAnchoringCatchUp() on actual new anchor target registrations.
--   3. Defer LayoutMode (~318 KB) behind modules/layout/layoutmode_stub.lua
--      and hydrate ns.QUI_LayoutMode in-place when QUI_Options loads.
--   4. Defer Alts roster data + views (~123 KB) to QUI_Options while keeping
--      alts.lua, alts_trigger.lua, and datatexts/alts_data.lua eager.
--
-- Run: luajit tools/perf_tests/perf_03_lod_layoutmode_alts_test.lua
--   or lua5.1 tools/perf_tests/perf_03_lod_layoutmode_alts_test.lua

local failures = 0
local passed = 0

local function check(name, cond, detail)
    if cond then
        passed = passed + 1
    else
        failures = failures + 1
        io.stderr:write(("FAIL: %s%s\n"):format(name, detail and (" (" .. tostring(detail) .. ")") or ""))
    end
end

-- core/utils.lua gives every addon file ns.CombatQueue. The stub namespaces below
-- get the same queue when they load their first file. Dispatching
-- PLAYER_REGEN_ENABLED runs its immediate tier; laterFrames() runs the rest.
local installCombatQueue = dofile("tools/_combat_queue.lua")
local combatQueues = {}
local function laterFrames()
    for i = 1, #combatQueues do combatQueues[i].FlushDeferred() end
end
local function loadfile(path)
    local chunk, err = _G.loadfile(path)
    if not chunk then return nil, err end
    return function(addonName, ns, ...)
        if type(ns) == "table" and not ns.CombatQueue then
            combatQueues[#combatQueues + 1] = installCombatQueue(ns)
        end
        return chunk(addonName, ns, ...)
    end
end

local function readAll(path)
    local fh = assert(io.open(path, "rb"), "missing file: " .. path)
    local data = fh:read("*a")
    fh:close()
    return (data:gsub("\r\n", "\n"))
end

local function fileSize(path)
    local fh = io.open(path, "rb")
    if not fh then return nil end
    local sz = fh:seek("end")
    fh:close()
    return sz
end

local function parseTocLua(tocPath)
    local body = readAll(tocPath)
    local list, set, pos = {}, {}, {}
    local idx = 0
    for line in (body .. "\n"):gmatch("(.-)\r?\n") do
        if not line:match("^%s*#") then
            local p = line:match("^%s*(%S+%.lua)%s*%[%w+%]%s*$")
                or line:match("^%s*(%S+%.lua)%s*$")
            if p then
                local norm = p:gsub("\\", "/")
                idx = idx + 1
                list[idx] = norm
                set[norm] = true
                pos[norm] = idx
            end
        end
    end
    return list, set, pos
end

-- =========================================================================
-- Suite 1: TOC layout, payload savings, and alts_data independence
-- =========================================================================
do
    local quiList, quiSet = parseTocLua("QUI.toc")
    local optList, optSet, optPos = parseTocLua("QUI_Options/QUI_Options.toc")

    local deferredLayout = {
        "modules/layout/layoutmode.lua",
        "modules/layout/layoutmode_ui.lua",
        "modules/layout/layoutmode_settings.lua",
        "modules/layout/layoutmode_utils.lua",
    }
    local deferredAlts = {
        "modules/alts/roster_data.lua",
        "modules/alts/views/shared.lua",
        "modules/alts/views/window.lua",
        "modules/alts/views/filter_popup.lua",
        "modules/alts/views/roster.lua",
        "modules/alts/views/professions.lua",
        "modules/alts/views/reputations.lua",
        "modules/alts/views/weeklies.lua",
        "modules/alts/views/currencies.lua",
        "modules/alts/views/equipment.lua",
        "modules/alts/views/search.lua",
    }

    check("S1: QUI.toc loads layoutmode_stub.lua", quiSet["modules/layout/layoutmode_stub.lua"] == true)
    check("S1: QUI.toc keeps anchoring.lua eager", quiSet["modules/layout/anchoring.lua"] == true)
    check("S1: QUI.toc keeps alts.lua eager", quiSet["modules/alts/alts.lua"] == true)
    check("S1: QUI.toc keeps alts_trigger.lua eager", quiSet["modules/alts/alts_trigger.lua"] == true)
    check("S1: QUI.toc keeps datatexts/alts_data.lua eager", quiSet["modules/datatexts/alts_data.lua"] == true)

    local deferredBytes = 0
    for _, rel in ipairs(deferredLayout) do
        local optEntry = "../QUI/" .. rel
        check("S1: " .. rel .. " removed from QUI.toc", not quiSet[rel])
        check("S1: " .. rel .. " moved to QUI_Options.toc", optSet[optEntry] == true)
        local sz = fileSize(rel) or 0
        check("S1: " .. rel .. " exists on disk", sz > 0, sz)
        deferredBytes = deferredBytes + sz
    end
    for _, rel in ipairs(deferredAlts) do
        local optEntry = "../QUI/" .. rel
        check("S1: " .. rel .. " removed from QUI.toc", not quiSet[rel])
        check("S1: " .. rel .. " moved to QUI_Options.toc", optSet[optEntry] == true)
        local sz = fileSize(rel) or 0
        check("S1: " .. rel .. " exists on disk", sz > 0, sz)
        deferredBytes = deferredBytes + sz
    end

    -- Ordering invariants in QUI_Options.toc
    check("S1: options locale apply precedes layoutmode.lua",
        (optPos["../QUI/core/locale/options/apply.lua"] or 9999) < (optPos["../QUI/modules/layout/layoutmode.lua"] or 0))
    check("S1: layoutmode_utils.lua precedes framework.lua",
        (optPos["../QUI/modules/layout/layoutmode_utils.lua"] or 9999) < (optPos["framework.lua"] or 0))
    check("S1: layoutmode_settings.lua precedes provider_panels.lua",
        (optPos["../QUI/modules/layout/layoutmode_settings.lua"] or 9999) < (optPos["../QUI/core/settings/provider_panels.lua"] or 0))
    check("S1: alts views/search.lua precedes alts_providers.lua",
        (optPos["../QUI/modules/alts/views/search.lua"] or 9999) < (optPos["../QUI/modules/alts/settings/alts_providers.lua"] or 0))
    check("S1: alts roster_data.lua precedes views/roster.lua",
        (optPos["../QUI/modules/alts/roster_data.lua"] or 9999) < (optPos["../QUI/modules/alts/views/roster.lua"] or 0))

    -- No file appears in both QUI.toc and QUI_Options.toc
    local overlap = 0
    for _, entry in ipairs(optList) do
        local stripped = entry:match("^%.%./QUI/(.+)$")
        if stripped and quiSet[stripped] then
            overlap = overlap + 1
        end
    end
    check("S1: zero files double-loaded across QUI.toc and QUI_Options.toc", overlap == 0, overlap)
    check("S1: QUI.toc file list non-empty", #quiList > 200, #quiList)

    local stubBytes = fileSize("modules/layout/layoutmode_stub.lua") or 0
    check("S1: layoutmode_stub.lua stays lightweight (< 24 KB)", stubBytes > 0 and stubBytes < 24576, stubBytes)

    -- Measure what #03 changed in the manifest itself: base sizes of the files that
    -- left QUI.toc, minus current sizes of the files that joined it. Files that stayed
    -- may grow with unrelated work, so for those only the complete payload is bounded.
    local currentEagerBytes = 0
    for _, rel in ipairs(quiList) do
        currentEagerBytes = currentEagerBytes + (fileSize(rel) or 0)
    end

    -- Pinned from 21c6fdad5 for checkouts without that commit (shallow clones).
    local baseEagerBytes = 5467093
    local baseSizes = {
        ["modules/layout/layoutmode.lua"] = 165795,
        ["modules/layout/layoutmode_ui.lua"] = 88583,
        ["modules/layout/layoutmode_settings.lua"] = 34837,
        ["modules/layout/layoutmode_utils.lua"] = 22271,
        ["modules/alts/roster_data.lua"] = 2672,
        ["modules/alts/views/shared.lua"] = 5548,
        ["modules/alts/views/window.lua"] = 13330,
        ["modules/alts/views/filter_popup.lua"] = 8593,
        ["modules/alts/views/roster.lua"] = 11205,
        ["modules/alts/views/professions.lua"] = 6073,
        ["modules/alts/views/reputations.lua"] = 15503,
        ["modules/alts/views/weeklies.lua"] = 16734,
        ["modules/alts/views/currencies.lua"] = 15037,
        ["modules/alts/views/equipment.lua"] = 16346,
        ["modules/alts/views/search.lua"] = 12060,
    }
    local function joinedToc(rel) return rel == "modules/layout/layoutmode_stub.lua" end

    -- With the commit at hand, read every base entry and its size instead.
    local function readBaseManifest()
        local pGit = io.popen and io.popen("git show 21c6fdad5:QUI.toc 2>/dev/null")
        if not pGit then return nil end
        local baseToc = pGit:read("*a")
        pGit:close()
        local paths, quoted = {}, {}
        for line in ((baseToc or "") .. "\n"):gmatch("(.-)\r?\n") do
            if not line:match("^%s*#") then
                local p = line:match("^%s*(%S+%.lua)%s*%[%w+%]%s*$")
                    or line:match("^%s*(%S+%.lua)%s*$")
                if p then
                    p = p:gsub("\\", "/")
                    paths[#paths + 1] = p
                    quoted[#quoted + 1] = "'21c6fdad5:" .. p:gsub("'", "'\\''") .. "'"
                end
            end
        end
        if #paths <= 200 then return nil end
        local pSz = io.popen("printf '%s\\n' " .. table.concat(quoted, " ")
            .. " | git cat-file --batch-check='%(objectsize)' 2>/dev/null")
        if not pSz then return nil end
        local out = pSz:read("*a")
        pSz:close()
        -- One line per path, in input order. Anything but a size voids the reading.
        local sizes, sum, idx = {}, 0, 0
        for line in (out or ""):gmatch("[^\n]+") do
            idx = idx + 1
            local size = tonumber(line)
            if not size or not paths[idx] then return nil end
            sizes[paths[idx]] = size
            sum = sum + size
        end
        if idx ~= #paths then return nil end
        return sizes, sum
    end
    local gitSizes, gitBytes = readBaseManifest()
    if gitSizes then
        baseSizes, baseEagerBytes = gitSizes, gitBytes
        joinedToc = function(rel) return gitSizes[rel] == nil end
    end

    local removedBytes, addedBytes = 0, 0
    for rel, size in pairs(baseSizes) do
        if not quiSet[rel] then removedBytes = removedBytes + size end
    end
    for _, rel in ipairs(quiList) do
        if joinedToc(rel) then addedBytes = addedBytes + (fileSize(rel) or 0) end
    end
    local structuralSavedBytes = removedBytes - addedBytes
    local deferredNetSavedBytes = deferredBytes - stubBytes
    local actualNetSavedBytes = baseEagerBytes - currentEagerBytes
    check("S1: QUI.toc manifest change saves >= 400 KB (files removed minus files added vs 21c6fdad5)",
        structuralSavedBytes >= 400 * 1024,
        ("removed=%.1f KB added=%.1f KB"):format(removedBytes / 1024, addedBytes / 1024))
    check("S1: deferred files minus stub >= 400 KB on disk",
        deferredNetSavedBytes >= 400 * 1024,
        ("deferred=%.1f KB"):format(deferredNetSavedBytes / 1024))
    check("S1: complete eager QUI.toc payload stays below base 21c6fdad5",
        actualNetSavedBytes > 0,
        ("actual=%.1f KB"):format(actualNetSavedBytes / 1024))

    -- modules/datatexts/alts_data.lua has zero dependency on ns.Alts or views/*
    local bareNS = {}
    assert(loadfile("modules/datatexts/alts_data.lua"))("QUI", bareNS)
    check("S1: datatexts/alts_data.lua loads standalone without ns.Alts",
        type(bareNS.DatatextAltsData) == "table" and bareNS.Alts == nil)
    local rows = bareNS.DatatextAltsData.BuildRows({
        ["Alpha-Realm"] = { details = { money = 50000, level = 80, class = "MAGE" } },
        ["Beta-Realm"]  = { details = { money = 120000, level = 80, class = "PRIEST" } },
    })
    check("S1: datatexts/alts_data.lua builds sorted rows standalone",
        #rows == 2 and rows[1].name == "Beta" and bareNS.DatatextAltsData.Total(rows) == 170000)
end

-- =========================================================================
-- Helper: build an isolated AddonLoader test environment
-- =========================================================================
local function makeLoaderEnv(opts)
    opts = opts or {}
    local calls = {}
    local state = {
        loaded = {},
        enabled = {},
        exists = opts.exists or { UnderlightAnglerUI = false },
        loadFails = {},
        deps = {},
        onLoad = {},
    }
    local frames = {}
    local skinCallbacks = {}
    local prints = {}

    local saved = {
        CreateFrame = _G.CreateFrame,
        C_AddOns = _G.C_AddOns,
        C_Timer = _G.C_Timer,
        InCombatLockdown = _G.InCombatLockdown,
        UnitGUID = _G.UnitGUID,
        Enum = _G.Enum,
        SlashCmdList = _G.SlashCmdList,
        SLASH_QUIANGLER1 = _G.SLASH_QUIANGLER1,
        SLASH_QUIANGLER2 = _G.SLASH_QUIANGLER2,
        print = _G.print,
    }

    _G.print = function(...)
        local t = {}
        for i = 1, select("#", ...) do t[i] = tostring(select(i, ...)) end
        prints[#prints + 1] = table.concat(t, " ")
    end
    _G.CreateFrame = function()
        local f = { _events = {}, _scripts = {} }
        function f:RegisterEvent(ev) self._events[ev] = true end
        function f:UnregisterEvent(ev) self._events[ev] = nil end
        function f:SetScript(k, fn) self._scripts[k] = fn end
        function f:FireEvent(ev, ...)
            if self._scripts.OnEvent then self._scripts.OnEvent(self, ev, ...) end
        end
        frames[#frames + 1] = f
        return f
    end
    _G.C_AddOns = {
        DoesAddOnExist = function(n) return state.exists[n] ~= false end,
        IsAddOnLoaded = function(n) return state.loaded[n] == true end,
        GetAddOnEnableState = function(n) return state.enabled[n] == false and 0 or 2 end,
        EnableAddOn = function(n) calls[#calls + 1] = "enable:" .. n; state.enabled[n] = true end,
        DisableAddOn = function(n) calls[#calls + 1] = "disable:" .. n; state.enabled[n] = false end,
        SaveAddOns = function() calls[#calls + 1] = "save" end,
        LoadAddOn = function(n)
            calls[#calls + 1] = "load:" .. n
            if state.loadFails[n] then return nil, "DEP_MISSING" end
            if state.enabled[n] == false then return nil, "DISABLED" end
            state.loaded[n] = true
            if state.onLoad[n] then state.onLoad[n]() end
            return true
        end,
        GetAddOnDependencies = function(n)
            local d = state.deps[n]
            if d then return unpack(d) end
        end,
    }
    _G.C_Timer = { After = function(_, fn) fn() end }
    _G.InCombatLockdown = function() return state.inCombat == true end
    _G.UnitGUID = function() return "Player-1-00000001" end
    _G.Enum = { AddOnEnableState = { None = 0, Some = 1, All = 2 } }
    _G.SlashCmdList = {}
    _G.SLASH_QUIANGLER1 = nil
    _G.SLASH_QUIANGLER2 = nil

    local ns = {
        L = setmetatable({}, { __index = function(_, k) return k end }),
        QUI_Modules = {
            notified = {},
            NotifyChanged = function(self, id) self.notified[#self.notified + 1] = id end,
        },
        SkinBase = {
            OnAddOnLoaded = function(addonName, cb)
                skinCallbacks[addonName] = skinCallbacks[addonName] or {}
                skinCallbacks[addonName][#skinCallbacks[addonName] + 1] = cb
            end,
        },
        RunAfterFirstFrame = function(fn)
            if not opts.deferFirstFrame then fn() end
        end,
        WhenLoggedIn = function(fn)
            if not opts.deferLogin then fn() end
        end,
    }

    assert(loadfile("core/addon_manifest.lua"))("QUI", ns)
    assert(loadfile("core/addon_loader.lua"))("QUI", ns)

    local function cleanup()
        for k, v in pairs(saved) do _G[k] = v end
    end

    return {
        ns = ns,
        loader = ns.AddonLoader,
        calls = calls,
        state = state,
        frames = frames,
        skinCallbacks = skinCallbacks,
        prints = prints,
        cleanup = cleanup,
    }
end

local function loadCallsOf(calls)
    local out = {}
    for _, c in ipairs(calls) do
        local folder = c:match("^load:(.+)$")
        if folder then out[#out + 1] = folder end
    end
    return out
end

-- =========================================================================
-- Suite 2: LoD Load Policy Fix (QUI_Bags, QUI_DamageMeter, QUI_Reminders,
--          QUI_UnderlightAnglerHelper)
-- =========================================================================
do
    -- 2a) Default profile: bags=false, reminders=false, spellReminders=false,
    --     damageMeter.native.enabled=true, Blizzard_ArtifactUI not loaded.
    --     ONLY QUI_DamageMeter loads in BOTH eager and staggered (+1.2s) passes!
    local env = makeLoaderEnv({ deferFirstFrame = true })
    env.loader.GetProfile = function()
        return {
            bags = { enabled = false },
            reminders = { enabled = false },
            spellReminders = { enabled = false },
            damageMeter = { native = { enabled = true } },
        }
    end
    env.loader:LoadEnabledLODModulesEager()
    local eagerLoads = loadCallsOf(env.calls)
    check("S2a: default profile eager pass loads ONLY QUI_DamageMeter",
        #eagerLoads == 1 and eagerLoads[1] == "QUI_DamageMeter",
        table.concat(eagerLoads, ","))

    -- Staggered (+1.2s) pass MUST ALSO respect loadPolicy (the bug fix!)
    env.loader:LoadEnabledLODModules()
    local afterStagger = loadCallsOf(env.calls)
    check("S2a: staggered +1.2s pass skips disabled Bags/Reminders/Angler (bug fix)",
        #afterStagger == 1 and afterStagger[1] == "QUI_DamageMeter",
        table.concat(afterStagger, ","))
    env.cleanup()
end

do
    -- 2b) All profile-gated modules disabled (including damageMeter.native.enabled=false):
    --     ZERO LoD addons load at login!
    local env = makeLoaderEnv({ deferFirstFrame = true })
    env.loader.GetProfile = function()
        return {
            bags = { enabled = false },
            reminders = { enabled = false },
            spellReminders = { enabled = false },
            damageMeter = { native = { enabled = false } },
        }
    end
    env.loader:LoadEnabledLODModulesEager()
    env.loader:LoadEnabledLODModules()
    local loads = loadCallsOf(env.calls)
    check("S2b: all profile flags false -> 0 LoD addons loaded", #loads == 0, table.concat(loads, ","))

    -- Profile switch enables Bags and SpellReminders only (defensive reminders still off):
    -- LoadEnabledLODModules() loads QUI_Bags and QUI_Reminders (NOT DamageMeter or Angler)!
    env.loader.GetProfile = function()
        return {
            bags = { enabled = true },
            reminders = { enabled = false },
            spellReminders = { enabled = true },
            damageMeter = { native = { enabled = false } },
        }
    end
    env.loader:LoadEnabledLODModules()
    loads = loadCallsOf(env.calls)
    check("S2b: profile switch loads QUI_Bags + QUI_Reminders when spellReminders=true",
        #loads == 2 and loads[1] == "QUI_Bags" and loads[2] == "QUI_Reminders",
        table.concat(loads, ","))
    env.cleanup()
end

do
    -- 2c) QUI_Reminders loads if EITHER defensive reminders OR spellReminders is enabled.
    local env = makeLoaderEnv({ deferFirstFrame = true })
    env.loader.GetProfile = function()
        return {
            bags = { enabled = false },
            reminders = { enabled = true },
            spellReminders = { enabled = false },
            damageMeter = { native = { enabled = false } },
        }
    end
    env.loader:LoadEnabledLODModules()
    local loads = loadCallsOf(env.calls)
    check("S2c: reminders.enabled=true alone loads QUI_Reminders",
        #loads == 1 and loads[1] == "QUI_Reminders", table.concat(loads, ","))
    env.cleanup()
end

do
    -- 2d) QUI_UnderlightAnglerHelper context policy: skipped unless Blizzard_ArtifactUI is loaded.
    local env = makeLoaderEnv({ deferFirstFrame = true })
    env.state.loaded["Blizzard_ArtifactUI"] = true
    env.loader.GetProfile = function()
        return {
            bags = { enabled = false },
            reminders = { enabled = false },
            spellReminders = { enabled = false },
            damageMeter = { native = { enabled = false } },
        }
    end
    env.loader:LoadEnabledLODModules()
    local loads = loadCallsOf(env.calls)
    check("S2d: Blizzard_ArtifactUI already loaded allows QUI_UnderlightAnglerHelper",
        #loads == 1 and loads[1] == "QUI_UnderlightAnglerHelper", table.concat(loads, ","))
    env.cleanup()
end

-- =========================================================================
-- Suite 3: EnsureLoaded + Underlight Angler Demand Triggers
-- =========================================================================
do
    local env = makeLoaderEnv({ deferFirstFrame = true })
    env.state.exists["QUI_Missing"] = false
    env.state.enabled["QUI_Bags"] = false

    -- Error paths
    local ok1, r1 = env.loader:EnsureLoaded("")
    check("S3: EnsureLoaded rejects empty string", ok1 == false and r1 == "invalid")
    local ok2, r2 = env.loader:EnsureLoaded("QUI_Missing")
    check("S3: EnsureLoaded rejects missing addon", ok2 == false and r2 == "missing")
    local ok3, r3 = env.loader:EnsureLoaded("QUI_Bags")
    check("S3: EnsureLoaded rejects disabled addon", ok3 == false and r3 == "disabled")

    -- Combat lockdown guard
    env.state.inCombat = true
    local ok4, r4 = env.loader:EnsureLoaded("QUI_Reminders")
    check("S3: EnsureLoaded blocks LoadAddOn in combat", ok4 == false and r4 == "combat")
    check("S3: no LoadAddOn called during combat", #loadCallsOf(env.calls) == 0)

    -- Out of combat (colon + dot call forms)
    env.state.inCombat = false
    local ok5 = env.loader:EnsureLoaded("QUI_Reminders")
    check("S3: EnsureLoaded colon call loads QUI_Reminders OOC", ok5 == true and env.state.loaded["QUI_Reminders"] == true)
    local loadsBefore = #loadCallsOf(env.calls)
    local ok6 = env.loader.EnsureLoaded("QUI_Reminders")
    check("S3: EnsureLoaded dot call is idempotent when already loaded",
        ok6 == true and #loadCallsOf(env.calls) == loadsBefore)

    -- /quiangler demand trigger
    check("S3: /quiangler slash trigger installed at login",
        _G.SLASH_QUIANGLER1 == "/quiangler" and _G.SLASH_QUIANGLER2 == "/angler"
        and type(_G.SlashCmdList["QUIANGLER"]) == "function")
    local realSlashCalls = 0
    env.state.onLoad["QUI_UnderlightAnglerHelper"] = function()
        _G.SlashCmdList["QUIANGLER"] = function() realSlashCalls = realSlashCalls + 1 end
    end
    -- Combat blocks /quiangler load
    env.state.inCombat = true
    _G.SlashCmdList["QUIANGLER"]("")
    check("S3: /quiangler in combat does not LoadAddOn", not env.state.loaded["QUI_UnderlightAnglerHelper"])
    -- Out of combat loads and delegates to real handler immediately
    env.state.inCombat = false
    _G.SlashCmdList["QUIANGLER"]("")
    check("S3: /quiangler OOC loads QUI_UnderlightAnglerHelper and runs real handler",
        env.state.loaded["QUI_UnderlightAnglerHelper"] == true and realSlashCalls == 1)
    env.cleanup()
end

do
    -- Blizzard_ArtifactUI demand trigger (in-combat deferral + OOC load)
    local env = makeLoaderEnv({ deferFirstFrame = true })
    local cbs = env.skinCallbacks["Blizzard_ArtifactUI"]
    check("S3: Blizzard_ArtifactUI SkinBase listener installed", type(cbs) == "table" and #cbs == 1)
    env.state.inCombat = true
    cbs[1]()
    check("S3: Blizzard_ArtifactUI in combat defers QUI_UnderlightAnglerHelper load",
        not env.state.loaded["QUI_UnderlightAnglerHelper"])
    env.state.inCombat = false
    local regenFrame = env.frames[#env.frames]
    regenFrame:FireEvent("PLAYER_REGEN_ENABLED")
    check("S3: the addon load stays out of the frame combat ends on",
        not env.state.loaded["QUI_UnderlightAnglerHelper"])
    laterFrames()
    check("S3: PLAYER_REGEN_ENABLED loads deferred QUI_UnderlightAnglerHelper",
        env.state.loaded["QUI_UnderlightAnglerHelper"] == true)
    env.cleanup()
end

do
    -- Standalone UnderlightAnglerUI enabled -> trigger registers /quiangler only, leaving /angler to standalone
    local env = makeLoaderEnv({ deferFirstFrame = true, exists = { UnderlightAnglerUI = true } })
    check("S3: standalone UnderlightAnglerUI enabled -> /quiangler registered, /angler left untouched",
        _G.SLASH_QUIANGLER1 == "/quiangler" and _G.SLASH_QUIANGLER2 == nil)
    env.cleanup()
end

-- =========================================================================
-- Suite 4: ApplyAnchoringCatchUp() Revision Gate
-- =========================================================================
do
    local env = makeLoaderEnv({ deferFirstFrame = true })
    local anchorCalls = {}
    local rev = 10
    env.ns.QUI_Anchoring = {
        _anchorRegistrationRev = rev,
        GetAnchorRegistrationRevision = function(self) return self._anchorRegistrationRev end,
        RegisterAllFrameTargets = function() anchorCalls[#anchorCalls + 1] = "register" end,
        ApplyAllFrameAnchors = function() anchorCalls[#anchorCalls + 1] = "apply" end,
    }
    -- Only QUI_Bags enabled in profile; QUI_Bags registers ZERO anchor targets.
    env.loader.GetProfile = function()
        return {
            bags = { enabled = true },
            reminders = { enabled = false },
            spellReminders = { enabled = false },
            damageMeter = { native = { enabled = false } },
        }
    end
    env.loader:LoadEnabledLODModulesEager()
    check("S4: QUI_Bags loaded without new anchor targets skips ApplyAnchoringCatchUp",
        env.state.loaded["QUI_Bags"] == true and #anchorCalls == 0, #anchorCalls)

    -- Now enable QUI_DamageMeter and simulate it registering a new anchor target on load.
    env.state.onLoad["QUI_DamageMeter"] = function()
        env.ns.QUI_Anchoring._anchorRegistrationRev = env.ns.QUI_Anchoring._anchorRegistrationRev + 1
    end
    env.loader.GetProfile = function()
        return {
            bags = { enabled = true },
            reminders = { enabled = false },
            spellReminders = { enabled = false },
            damageMeter = { native = { enabled = true } },
        }
    end
    env.loader:LoadEnabledLODModules()
    check("S4: QUI_DamageMeter registering anchor target triggers ApplyAnchoringCatchUp once",
        #anchorCalls == 2 and anchorCalls[1] == "register" and anchorCalls[2] == "apply",
        table.concat(anchorCalls, ","))

    -- EnsureLoaded with no new anchor target skips catch-up; with new target runs catch-up.
    anchorCalls = {}
    env.loader:EnsureLoaded("QUI_UnderlightAnglerHelper")
    check("S4: EnsureLoaded(QUI_UnderlightAnglerHelper) skips catch-up when rev unchanged",
        #anchorCalls == 0, #anchorCalls)

    env.state.onLoad["QUI_Reminders"] = function()
        env.ns.QUI_Anchoring._anchorRegistrationRev = env.ns.QUI_Anchoring._anchorRegistrationRev + 1
    end
    env.loader:EnsureLoaded("QUI_Reminders")
    check("S4: EnsureLoaded(QUI_Reminders) runs catch-up when rev increments",
        #anchorCalls == 2 and anchorCalls[1] == "register" and anchorCalls[2] == "apply",
        table.concat(anchorCalls, ","))
    env.cleanup()
end

-- Verify real anchoring.lua revision counter behavior
do
    local saved = {
        CreateFrame = _G.CreateFrame,
        UIParent = _G.UIParent,
        C_Timer = _G.C_Timer,
        InCombatLockdown = _G.InCombatLockdown,
        hooksecurefunc = _G.hooksecurefunc,
        QUI_RegisterFrameResolver = _G.QUI_RegisterFrameResolver,
        QUI_UnregisterFrameResolver = _G.QUI_UnregisterFrameResolver,
    }
    local function noopObj()
        return setmetatable({}, { __index = function() return function() end end })
    end
    _G.CreateFrame = function() return noopObj() end
    _G.UIParent = noopObj()
    _G.C_Timer = { After = function() end }
    _G.InCombatLockdown = function() return false end
    _G.hooksecurefunc = function() end

    local aNS = {
        L = setmetatable({}, { __index = function(_, k) return k end }),
        Helpers = {
            GetCore = function() return nil end,
            IsSecretValue = function() return false end,
            CreateDBGetter = function() return function() return nil end end,
        },
        SafeCall = function(_, fn, ...) return true, fn(...) end,
        SafeCallMethod = function() return true end,
    }
    assert(loadfile("modules/layout/anchoring.lua"))("QUI", aNS)
    local A = aNS.QUI_Anchoring
    local r0 = A:GetAnchorRegistrationRevision()
    local f1, f2 = {}, {}
    A:RegisterAnchorTarget("perf03_test", f1, { displayName = "Test" })
    local r1 = A:GetAnchorRegistrationRevision()
    check("S4: real RegisterAnchorTarget bumps revision on new key", r1 == r0 + 1, r1 - r0)
    A:RegisterAnchorTarget("perf03_test", f1, { displayName = "Test" })
    local r2 = A:GetAnchorRegistrationRevision()
    check("S4: re-registering identical (key, frame) does not spuriously bump revision", r2 == r1, r2 - r1)
    A:RegisterAnchorTarget("perf03_test", f2, { displayName = "Test" })
    local r3 = A:GetAnchorRegistrationRevision()
    check("S4: changing frame for existing key bumps revision", r3 == r2 + 1, r3 - r2)
    _G.QUI_RegisterFrameResolver("perf03_resolver", { resolver = function() return f1 end, displayName = "R" })
    local r4 = A:GetAnchorRegistrationRevision()
    check("S4: QUI_RegisterFrameResolver bumps revision", r4 > r3, r4 - r3)
    -- Resolver returning nil skips RegisterAnchorTarget; revision MUST still bump!
    _G.QUI_RegisterFrameResolver("perf03_nil_resolver", { resolver = function() return nil end, displayName = "NilR" })
    local r5 = A:GetAnchorRegistrationRevision()
    check("S4: QUI_RegisterFrameResolver with nil-returning resolver still bumps revision", r5 == r4 + 1, r5 - r4)

    for k, v in pairs(saved) do _G[k] = v end
end

-- =========================================================================
-- Suite 4b: Unified Queue Revalidation, Sticky AnchorsDirty, Eager Combat
--           Deferral, and Eager Demand Slash Handlers (Bags + Damage Meter)
-- =========================================================================
do
    local saved = {
        C_AddOns = _G.C_AddOns,
        C_Timer = _G.C_Timer,
        InCombatLockdown = _G.InCombatLockdown,
        CreateFrame = _G.CreateFrame,
        QUI = _G.QUI,
        SlashCmdList = _G.SlashCmdList,
        SLASH_QUIANGLER1 = _G.SLASH_QUIANGLER1,
        SLASH_QUIANGLER2 = _G.SLASH_QUIANGLER2,
        SLASH_QUIBAGS1 = _G.SLASH_QUIBAGS1,
        SLASH_QUI_DM_RESET1 = _G.SLASH_QUI_DM_RESET1,
        SLASH_QUI_DM_PERF1 = _G.SLASH_QUI_DM_PERF1,
        UnitGUID = _G.UnitGUID,
        print = _G.print,
    }

    local function newLoaderEnv(profile)
        local loaded = {}
        local enabled = {
            QUI_DamageMeter = true, QUI_Bags = true,
            QUI_Reminders = true, QUI_UnderlightAnglerHelper = true,
            Blizzard_ArtifactUI = true,
        }
        local inCombat = false
        local anchorRev = 0
        local catchUpCount = 0
        local loadOrder = {}
        local timers = {}
        local regenFrames = {}
        local prints = {}

        _G.print = function(...) prints[#prints + 1] = table.concat({ ... }, " ") end
        _G.UnitGUID = function() return nil end
        _G.InCombatLockdown = function() return inCombat end
        _G.SlashCmdList = {}
        _G.SLASH_QUIANGLER1, _G.SLASH_QUIANGLER2 = nil, nil
        _G.SLASH_QUIBAGS1, _G.SLASH_QUI_DM_RESET1, _G.SLASH_QUI_DM_PERF1 = nil, nil, nil
        _G.CreateFrame = function()
            local f = { _events = {}, _scripts = {} }
            function f:RegisterEvent(ev) self._events[ev] = true end
            function f:UnregisterEvent(ev) self._events[ev] = nil end
            function f:SetScript(k, fn) self._scripts[k] = fn end
            regenFrames[#regenFrames + 1] = f
            return f
        end
        _G.C_Timer = { After = function(_, fn) timers[#timers + 1] = fn end }
        _G.C_AddOns = {
            DoesAddOnExist = function(name) return enabled[name] ~= nil end,
            GetAddOnEnableState = function(name) return enabled[name] and 2 or 0 end,
            IsAddOnLoaded = function(name) return loaded[name] == true end,
            LoadAddOn = function(name)
                loadOrder[#loadOrder + 1] = name
                loaded[name] = true
                if name == "QUI_DamageMeter" then
                    anchorRev = anchorRev + 1
                    _G.SlashCmdList["QUI_DM_RESET"] = function() prints[#prints + 1] = "DM_RESET_REAL" end
                    _G.SlashCmdList["QUI_DM_PERF"] = function(m) prints[#prints + 1] = "DM_PERF_REAL:" .. tostring(m) end
                elseif name == "QUI_Bags" then
                    _G.SlashCmdList["QUIBAGS"] = function(m) prints[#prints + 1] = "BAGS_REAL:" .. tostring(m) end
                end
                return true
            end,
        }
        _G.QUI = { db = { profile = profile } }
        local lNS = {
            L = setmetatable({}, { __index = function(_, k) return k end }),
            QUI_Anchoring = {
                GetAnchorRegistrationRevision = function() return anchorRev end,
                RegisterAllFrameTargets = function() catchUpCount = catchUpCount + 1 end,
                ApplyAllFrameAnchors = function() end,
            },
            WhenLoggedIn = function(fn) fn() end,
            RunAfterFirstFrame = function() end,
        }
        assert(loadfile("core/addon_manifest.lua"))("QUI", lNS)
        assert(loadfile("core/addon_loader.lua"))("QUI", lNS)

        local function drainTimers()
            local guard = 0
            while #timers > 0 and guard < 30 do
                guard = guard + 1
                local batch = timers
                timers = {}
                for i = 1, #batch do batch[i]() end
            end
        end
        local function fireRegen()
            for i = 1, #regenFrames do
                local f = regenFrames[i]
                if f._events["PLAYER_REGEN_ENABLED"] and f._scripts["OnEvent"] then
                    f._scripts["OnEvent"](f, "PLAYER_REGEN_ENABLED")
                end
            end
            laterFrames()
            drainTimers()
        end
        return {
            loader = lNS.AddonLoader,
            loaded = loaded,
            enabled = enabled,
            loadOrder = loadOrder,
            prints = prints,
            setCombat = function(v) inCombat = v end,
            drainTimers = drainTimers,
            fireRegen = fireRegen,
            getCatchUp = function() return catchUpCount end,
        }
    end

    -- 4b-1: Eager pass defers during combat (never calls LoadAddOn in combat even with ArtifactUI loaded)
    do
        local prof = { bags = { enabled = true }, damageMeter = { native = { enabled = false } },
            reminders = { enabled = false }, spellReminders = { enabled = false } }
        local e = newLoaderEnv(prof)
        e.loaded["Blizzard_ArtifactUI"] = true
        e.setCombat(true)
        e.loader:LoadEnabledLODModulesEager()
        check("S4b: LoadEnabledLODModulesEager defers during combat (0 combat loads incl. Angler)",
            #e.loadOrder == 0)
        -- Switch profile to disable Bags BEFORE leaving combat -> revalidation skips Bags!
        prof.bags.enabled = false
        e.setCombat(false)
        e.fireRegen()
        check("S4b: deferred queue revalidates eligibility on regen (disabled Bags skipped, Angler loads)",
            e.loaded["QUI_Bags"] ~= true and e.loaded["QUI_UnderlightAnglerHelper"] == true)
    end

    -- 4b-2: Overlapping LoadEnabledLODModules preserves pendingAnchorsDirty across combat interruption
    do
        local prof = { bags = { enabled = true }, damageMeter = { native = { enabled = true } },
            reminders = { enabled = false }, spellReminders = { enabled = false } }
        local e = newLoaderEnv(prof)
        -- Step 1: LoadEnabledLODModules loads DamageMeter (bumps anchorRev), then schedules timer for Bags
        e.loader:LoadEnabledLODModules()
        check("S4b: first step loaded DamageMeter and queued Bags",
            e.loaded["QUI_DamageMeter"] == true and e.loaded["QUI_Bags"] ~= true and e.getCatchUp() == 0)
        -- Enter combat before Bags step runs AND start a second LoadEnabledLODModules pass!
        e.setCombat(true)
        e.drainTimers()
        e.loader:LoadEnabledLODModules()
        check("S4b: combat suspends Bags load without dropping queue",
            e.loaded["QUI_Bags"] ~= true and e.getCatchUp() == 0)
        -- Leave combat: Bags loads AND preserved pendingAnchorsDirty triggers ApplyAnchoringCatchUp!
        e.setCombat(false)
        e.fireRegen()
        check("S4b: post-combat drain loads Bags AND runs preserved anchoring catch-up",
            e.loaded["QUI_Bags"] == true and e.getCatchUp() == 1, e.getCatchUp())
    end

    -- 4b-3: Eager demand slash handlers for /quibags, /quidmreset, /quidmperf
    do
        local prof = { bags = { enabled = false }, damageMeter = { native = { enabled = false } },
            reminders = { enabled = false }, spellReminders = { enabled = false } }
        local e = newLoaderEnv(prof)
        check("S4b: /quibags, /quidmreset, /quidmperf registered eagerly even when disabled in profile",
            _G.SLASH_QUIBAGS1 == "/quibags" and type(_G.SlashCmdList["QUIBAGS"]) == "function"
            and _G.SLASH_QUI_DM_RESET1 == "/quidmreset" and type(_G.SlashCmdList["QUI_DM_RESET"]) == "function"
            and _G.SLASH_QUI_DM_PERF1 == "/quidmperf" and type(_G.SlashCmdList["QUI_DM_PERF"]) == "function")
        -- Disabled Bags: prints disabled message without loading QUI_Bags (explicit false, empty {}, and nil bags table)
        _G.SlashCmdList["QUIBAGS"]("bank")
        check("S4b: disabled /quibags prints disabled notice without loading QUI_Bags",
            e.loaded["QUI_Bags"] ~= true and #e.prints >= 1
                and e.prints[#e.prints]:find("the Bags module is disabled", 1, true) ~= nil)
        prof.bags = {}
        _G.SlashCmdList["QUIBAGS"]("bank")
        check("S4b: /quibags with sparse bags={} (defaultEnabled=false) prints disabled without loading QUI_Bags (Astra R16 P2 #3)",
            e.loaded["QUI_Bags"] ~= true and e.prints[#e.prints]:find("disabled", 1, true) ~= nil)
        prof.bags = nil
        _G.SlashCmdList["QUIBAGS"]("bank")
        check("S4b: /quibags with omitted profile.bags prints disabled without loading QUI_Bags (Astra R16 P2 #3)",
            e.loaded["QUI_Bags"] ~= true and e.prints[#e.prints]:find("disabled", 1, true) ~= nil)
        prof.bags = { enabled = true }
        -- Enabled Bags in combat: blocks load
        e.setCombat(true)
        _G.SlashCmdList["QUIBAGS"]("search")
        check("S4b: /quibags during combat does not load QUI_Bags and says why", e.loaded["QUI_Bags"] ~= true
            and e.prints[#e.prints]:find("Unavailable during combat.", 1, true) ~= nil)
        -- Enabled in the profile but turned off in the AddOns list: disabled notice, no load.
        e.setCombat(false)
        e.enabled["QUI_Bags"] = false
        _G.SlashCmdList["QUIBAGS"]("search")
        check("S4b: /quibags with QUI_Bags off in the AddOns list prints disabled",
            e.loaded["QUI_Bags"] ~= true and e.prints[#e.prints]:find("disabled", 1, true) ~= nil)
        e.enabled["QUI_Bags"] = true
        -- Enabled Bags OOC: loads QUI_Bags and forwards original argument!
        local bagsStub = _G.SlashCmdList["QUIBAGS"]
        _G.SlashCmdList["QUIBAGS"]("search")
        check("S4b: /quibags OOC loads QUI_Bags and forwards 'search' argument",
            e.loaded["QUI_Bags"] == true and e.prints[#e.prints] == "BAGS_REAL:search")
        -- An addon that loads without installing its own handler must not make the stand-in call itself.
        _G.SlashCmdList["QUIBAGS"] = bagsStub
        check("S4b: /quibags stand-in never forwards to itself", (pcall(bagsStub, "search")))
        -- Disabled DamageMeter: /quidmperf and /quidmreset must NOT load QUI_DamageMeter
        _G.SlashCmdList["QUI_DM_PERF"]("on")
        _G.SlashCmdList["QUI_DM_RESET"]()
        check("S4b: profile-disabled /quidmperf and /quidmreset do NOT load QUI_DamageMeter",
            e.loaded["QUI_DamageMeter"] ~= true)
        -- Enabled DamageMeter: /quidmperf in combat blocks load; OOC loads QUI_DamageMeter and forwards 'on'
        prof.damageMeter.native.enabled = true
        e.setCombat(true)
        _G.SlashCmdList["QUI_DM_PERF"]("on")
        check("S4b: /quidmperf during combat does not load QUI_DamageMeter", e.loaded["QUI_DamageMeter"] ~= true)
        e.setCombat(false)
        _G.SlashCmdList["QUI_DM_PERF"]("on")
        check("S4b: /quidmperf OOC loads QUI_DamageMeter and forwards 'on'",
            e.loaded["QUI_DamageMeter"] == true and e.prints[#e.prints] == "DM_PERF_REAL:on")
        -- /quidmreset forwards to real handler
        _G.SlashCmdList["QUI_DM_RESET"]()
        check("S4b: /quidmreset forwards to real handler", e.prints[#e.prints] == "DM_RESET_REAL")
    end

    for k, v in pairs(saved) do _G[k] = v end
end

-- =========================================================================
-- Suite 5: Executable Live Settings Callbacks & Combat-Deferred Enable
-- =========================================================================
do
    local saved = {
        QUI = _G.QUI,
        CreateFrame = _G.CreateFrame,
        InCombatLockdown = _G.InCombatLockdown,
        C_Timer = _G.C_Timer,
        C_AddOns = _G.C_AddOns,
        UnitGUID = _G.UnitGUID,
        SlashCmdList = _G.SlashCmdList,
    }

    local function makeWidgetFrame()
        local f = { _scripts = {}, _events = {} }
        return setmetatable(f, {
            __index = function(_, k)
                if k == "CreateFontString" or k == "CreateTexture" then
                    return function() return makeWidgetFrame() end
                elseif k == "GetHeight" then return function() return 40 end
                elseif k == "GetWidth" then return function() return 300 end
                elseif k == "GetFont" then return function() return "font", 12, "" end
                elseif k == "RegisterEvent" then return function(self, ev) self._events[ev] = true end
                elseif k == "UnregisterEvent" then return function(self, ev) self._events[ev] = nil end
                elseif k == "SetScript" then return function(self, s, fn) self._scripts[s] = fn end
                end
                return function() end
            end,
        })
    end

    local inCombat = false
    local loaded = {}
    local loadCalls = {}
    local timers = {}
    local regenFrames = {}
    local introTexts = {}
    local checkboxes = {}
    local buttons = {}
    local registeredFeatures = {}
    local remRefreshes, srRefreshes, dmRefreshes, dmSpawns, dmDeletes = 0, 0, 0, 0, 0
    local dmDeletedIDs = {}
    local dmLoadShouldFail = false
    local dmRebuildCount = 0
    local dbCallbacks = {}

    local profile = {
        reminders = { enabled = false, callout = {}, priority = {}, bosses = {} },
        spellReminders = { enabled = false, reminders = {} },
        damageMeter = { native = { enabled = false, windows = {}, appearance = { global = {} } } },
    }

    local testNS
    _G.InCombatLockdown = function() return inCombat end
    _G.UnitGUID = function() return nil end
    _G.SlashCmdList = {}
    _G.CreateFrame = function()
        local f = makeWidgetFrame()
        regenFrames[#regenFrames + 1] = f
        return f
    end
    _G.C_Timer = { After = function(_, fn) timers[#timers + 1] = fn end }
    _G.C_AddOns = {
        DoesAddOnExist = function() return true end,
        GetAddOnEnableState = function() return 2 end,
        IsAddOnLoaded = function(name) return loaded[name] == true end,
        LoadAddOn = function(name)
            loadCalls[#loadCalls + 1] = name
            loaded[name] = true
            if name == "QUI_Reminders" then
                testNS.Reminders = {
                    Refresh = function() remRefreshes = remRefreshes + 1 end,
                    MarkAbilitiesDirty = function() end,
                    Test = function() return { label = "Wall" } end,
                }
                testNS.SpellReminders = {
                    Refresh = function() srRefreshes = srRefreshes + 1 end,
                    Store = function() return profile.spellReminders end,
                    Get = function() return nil end,
                    SyncLayoutSettings = function() end,
                }
            elseif name == "QUI_DamageMeter" then
                if dmLoadShouldFail then
                    loaded[name] = false
                    return false, "FAILED"
                end
                testNS.QUI_DamageMeter = {
                    WindowManager = {
                        RefreshAll = function() dmRefreshes = dmRefreshes + 1 end,
                        SpawnNew = function()
                            local wins = _G.QUI.db.profile.damageMeter.native.windows
                            local n = 0
                            for _ in pairs(wins) do n = n + 1 end
                            if n >= 5 then return nil end
                            local nextId = 1
                            while wins[nextId] ~= nil do nextId = nextId + 1 end
                            dmSpawns = dmSpawns + 1
                            wins[nextId] = { name = "Win " .. nextId }
                            return nextId
                        end,
                        DeleteWindow = function(_, id)
                            dmDeletes = dmDeletes + 1
                            dmDeletedIDs[#dmDeletedIDs + 1] = id
                            local wins = _G.QUI.db.profile.damageMeter.native.windows
                            if wins then wins[id] = nil end
                        end,
                        GetOrderedIDs = function() return {} end,
                    },
                }
            end
            return true
        end,
    }

    local mockGUI = setmetatable({
        Colors = { text = { 1, 1, 1 }, textMuted = { 0.6, 0.6, 0.6 }, accent = { 0.3, 0.6, 1 }, bg = { 0, 0, 0 } },
        _searchContext = {},
        SetSearchSection = function() end,
        SetSearchContext = function() end,
        CreateFormCheckbox = function(_, _, _, key, tbl, onChange)
            if key ~= nil then
                checkboxes[key] = { tbl = tbl, onChange = onChange }
                if type(tbl) == "table" then
                    checkboxes[tbl] = checkboxes[tbl] or {}
                    checkboxes[tbl][key] = onChange
                end
            end
            return makeWidgetFrame()
        end,
        CreateFormSlider = function() return makeWidgetFrame() end,
        CreateFormDropdown = function() return makeWidgetFrame() end,
        CreateFormEditBox = function() return makeWidgetFrame() end,
        CreateFormColorPicker = function() return makeWidgetFrame() end,
        CreateButton = function(_, _, label, _, _, onClick)
            if type(label) == "string" then
                buttons[label] = onClick
            end
            return makeWidgetFrame()
        end,
        RegisterTileSurfacePages = function() return {} end,
    }, {
        __index = function()
            return function() return makeWidgetFrame() end
        end,
    })
    _G.QUI = {
        GUI = mockGUI,
        db = {
            profile = profile,
            RegisterCallback = function(_, eventName, fn)
                dbCallbacks[eventName] = dbCallbacks[eventName] or {}
                dbCallbacks[eventName][#dbCallbacks[eventName] + 1] = fn
            end,
        },
    }
    local function fireDBCallback(eventName)
        for _, fn in ipairs(dbCallbacks[eventName] or {}) do fn() end
    end

    local function makeFakeLayout()
        local y = 0
        local L = { content = makeWidgetFrame() }
        L.intro = function(text) introTexts[#introTexts + 1] = text end
        L.headerAt = function() end
        L.sectionAt = function()
            return { frame = makeWidgetFrame(), AddRow = function() end }
        end
        L.closeSection = function() end
        L.placeCustom = function() end
        L.getY = function() return y end
        L.finish = function() return 100 end
        return L
    end

    testNS = {
        L = setmetatable({
            ["Window %1$d — %2$s / %3$s"] = "Window %d — %s / %s",
        }, { __index = function(_, k) return k end }),
        Helpers = {
            GetModuleDB = function(k) return profile[k] end,
            ApplyFontWithFallback = function() end,
        },
        QUI_Options = setmetatable({
            PADDING = 15,
            GetDB = function() return _G.QUI.db.profile end,
            BuildSettingRow = function() return makeWidgetFrame() end,
            GetSoundList = function() return {} end,
            GetFontList = function() return {} end,
            GetTextureList = function() return {} end,
        }, {
            __index = function()
                return function() return makeWidgetFrame() end
            end,
        }),
        QUI_SettingsLayoutShared = { MakeLayout = makeFakeLayout },
        Settings = {
            Registry = {
                RegisterFeature = function(_, feat) registeredFeatures[feat.id] = feat end,
                GetFeature = function(_, id) return registeredFeatures[id] end,
            },
            Schema = {
                Feature = function(t) return t end,
                Section = function(t) return t end,
            },
            RenderAdapters = {
                RenderLayoutRoute = function() return 80 end,
                RenderWithTileChrome = function(fn)
                    dmRebuildCount = dmRebuildCount + 1
                    if fn then fn() end
                end,
            },
            Util = { ShallowCopy = function(t) return t end },
        },
        WhenLoggedIn = function() end,
        RunAfterFirstFrame = function() end,
    }

    assert(loadfile("core/addon_manifest.lua"))("QUI", testNS)
    assert(loadfile("core/addon_loader.lua"))("QUI", testNS)
    assert(loadfile("QUI_Reminders/reminders/settings/reminders_content.lua"))("QUI_Options", testNS)
    assert(loadfile("QUI_Reminders/spell_reminders/settings/spell_reminders.lua"))("QUI_Options", testNS)
    assert(loadfile("QUI_DamageMeter/damage_meter/settings/damage_meter_content.lua"))("QUI_Options", testNS)

    local function fireRegen()
        for i = 1, #regenFrames do
            local f = regenFrames[i]
            if f._events["PLAYER_REGEN_ENABLED"] and f._scripts["OnEvent"] then
                f._scripts["OnEvent"](f, "PLAYER_REGEN_ENABLED")
            end
        end
        laterFrames()
        local guard = 0
        while #timers > 0 and guard < 20 do
            guard = guard + 1
            local batch = timers
            timers = {}
            for i = 1, #batch do batch[i]() end
        end
    end

    -- 5a: Spell Reminders enabled during combat queues deferred load + shows combat notice (not Module Addons)
    inCombat = true
    introTexts = {}
    testNS.SpellReminderOptions.Build(makeWidgetFrame())
    check("S5: SpellReminders Build during combat shows combat message (not misleading Module Addons text)",
        #introTexts >= 1 and introTexts[1] == "Unavailable during combat.", introTexts[1])
    local srFeat = registeredFeatures["spellRemindersPage"]
    check("S5: spellReminders feature registered with moduleEntry.setEnabled",
        srFeat ~= nil and srFeat.moduleEntry ~= nil and type(srFeat.moduleEntry.setEnabled) == "function")
    srFeat.moduleEntry.setEnabled(true)
    check("S5: enabling SpellReminders during combat defers load (0 combat loads)",
        loaded["QUI_Reminders"] ~= true and profile.spellReminders.enabled == true)
    inCombat = false
    fireRegen()
    check("S5: leaving combat automatically loads QUI_Reminders and refreshes SpellReminders",
        loaded["QUI_Reminders"] == true and srRefreshes >= 1, srRefreshes)

    -- R8 (Opus R7 M6 / M6b): moduleEntry.setEnabled is profile-gated AND deduplicates repeated combat edits!
    loaded["QUI_Reminders"] = false
    testNS.SpellReminders = nil
    srRefreshes = 0
    profile.reminders.enabled = false
    profile.spellReminders.enabled = false
    inCombat = true
    srFeat.moduleEntry.setEnabled(true)
    srFeat.moduleEntry.setEnabled(false)
    inCombat = false
    fireRegen()
    check("S5: cancelled combat moduleEntry.setEnabled does NOT load QUI_Reminders at regen (M6)",
        loaded["QUI_Reminders"] ~= true and srRefreshes == 0)

    loaded["QUI_Reminders"] = false
    testNS.SpellReminders = nil
    srRefreshes = 0
    inCombat = true
    for _ = 1, 21 do
        srFeat.moduleEntry.setEnabled(true)
    end
    inCombat = false
    fireRegen()
    check("S5: 21 repeated combat moduleEntry.setEnabled calls run only 1 deferred refresh at regen (M6b)",
        loaded["QUI_Reminders"] == true and srRefreshes == 1, srRefreshes)

    -- 5b: Defensive Reminders Build & Refresh load QUI_Reminders (both OOC and combat-deferred)
    loaded["QUI_Reminders"] = false
    testNS.Reminders = nil
    remRefreshes = 0
    inCombat = true
    introTexts = {}
    testNS.QUI_RemindersOptions.BuildRemindersContent(makeWidgetFrame())
    check("S5: Defensive Reminders Build during combat shows combat notice",
        #introTexts >= 1 and introTexts[1] == "Unavailable during combat.", introTexts[1])
    profile.reminders.enabled = true
    if checkboxes["enabled"] and checkboxes["enabled"].onChange then
        checkboxes["enabled"].onChange()
    end
    check("S5: Defensive Reminders combat enable defers load", loaded["QUI_Reminders"] ~= true)
    inCombat = false
    fireRegen()
    check("S5: leaving combat loads QUI_Reminders and calls Reminders.Refresh()",
        loaded["QUI_Reminders"] == true and remRefreshes >= 1, remRefreshes)

    -- 5c: DamageMeter native settings callback & Add Window button load QUI_DamageMeter
    local dmTab = testNS.QUI_NativeDamageMeterOptions and testNS.QUI_NativeDamageMeterOptions.BuildNativeDamageMeterTab
    check("S5: DamageMeter native settings tab builder is executable", type(dmTab) == "function")
    if type(dmTab) == "function" then
        for k in pairs(buttons) do buttons[k] = nil end
        for k in pairs(checkboxes) do checkboxes[k] = nil end
        dmTab(makeWidgetFrame())
        profile.damageMeter.native.enabled = true
        inCombat = false
        local nativeCheck = checkboxes[profile.damageMeter.native] and checkboxes[profile.damageMeter.native]["showHoverTooltip"]
        check("S5: DamageMeter native ApplyNative checkbox callback captured", type(nativeCheck) == "function")
        if nativeCheck then nativeCheck() end
        check("S5: DamageMeter native ApplyNative callback loads QUI_DamageMeter and refreshes",
            loaded["QUI_DamageMeter"] == true and dmRefreshes >= 1, dmRefreshes)
        loaded["QUI_DamageMeter"] = false
        testNS.QUI_DamageMeter = nil
        local addFn
        for lbl, fn in pairs(buttons) do
            if lbl:find("Add Window", 1, true) then addFn = fn end
        end
        check("S5: DamageMeter + Add Window button callback captured", type(addFn) == "function")
        if addFn then
            addFn()
            check("S5: + Add Window executes EnsureLoaded('QUI_DamageMeter') and spawns window",
                loaded["QUI_DamageMeter"] == true and dmSpawns >= 1, dmSpawns)
        end

        -- R8 (Opus R7 P3 + Astra R7 P3 #2): 21 combat ApplyNative edits deduplicate to 1 RefreshAll at regen!
        loaded["QUI_DamageMeter"] = false
        testNS.QUI_DamageMeter = nil
        dmRefreshes = 0
        profile.damageMeter.native.enabled = true
        inCombat = true
        for _ = 1, 21 do
            if nativeCheck then nativeCheck() end
        end
        check("S5: combat ApplyNative edits defer load without loading in combat",
            loaded["QUI_DamageMeter"] ~= true and dmRefreshes == 0)
        inCombat = false
        fireRegen()
        check("S5: 21 combat ApplyNative edits deduplicate to 1 RefreshAll after regen",
            loaded["QUI_DamageMeter"] == true and dmRefreshes == 1, dmRefreshes)

        -- R8/R9: + Add Window clicked TWICE in combat spawns TWO windows at regen (preserving individual clicks up to cap)!
        loaded["QUI_DamageMeter"] = false
        testNS.QUI_DamageMeter = nil
        profile.damageMeter.native.windows = {}
        for k in pairs(buttons) do buttons[k] = nil end
        dmTab(makeWidgetFrame())
        addFn = nil
        for lbl, fn in pairs(buttons) do
            if lbl:find("Add Window", 1, true) then addFn = fn end
        end
        dmSpawns = 0
        inCombat = true
        if addFn then
            addFn()
            addFn()
        end
        check("S5: combat + Add Window clicks defer load without spawning in combat",
            loaded["QUI_DamageMeter"] ~= true and dmSpawns == 0)
        inCombat = false
        fireRegen()
        check("S5: 2 combat + Add Window clicks load QUI_DamageMeter and spawn 2 windows after regen",
            loaded["QUI_DamageMeter"] == true and dmSpawns == 2, dmSpawns)

        -- R9 (Astra R8 P2): Switching from enabled Profile A to enabled Profile B before regen CANCELS deferred Add Window!
        local profileB = {
            reminders = { enabled = false, callout = {}, priority = {}, bosses = {} },
            spellReminders = { enabled = false, reminders = {} },
            damageMeter = { native = { enabled = true, windows = {}, appearance = { global = {} } } },
        }
        loaded["QUI_DamageMeter"] = false
        testNS.QUI_DamageMeter = nil
        dmSpawns = 0
        inCombat = true
        if addFn then addFn() end
        -- Switch active profile to enabled Profile B before combat ends
        _G.QUI.db.profile = profileB
        inCombat = false
        fireRegen()
        check("S5: switching from Profile A to enabled Profile B before regen cancels deferred Add Window (0 windows in B)",
            loaded["QUI_DamageMeter"] == true and dmSpawns == 0 and next(profileB.damageMeter.native.windows) == nil,
            dmSpawns)
        _G.QUI.db.profile = profile

        -- R9 (Astra R8 P3 #2): Delete clicked in combat while DM unloaded defers DeleteWindow with profile & ID checks!
        loaded["QUI_DamageMeter"] = false
        testNS.QUI_DamageMeter = nil
        profile.damageMeter.native.windows = { [1] = { name = "Win1", damageMeterType = 0, sessionType = 1 } }
        for k in pairs(buttons) do buttons[k] = nil end
        dmTab(makeWidgetFrame())
        local delFn = buttons["Delete"]
        check("S5: DamageMeter Delete button callback captured", type(delFn) == "function")
        dmDeletes = 0
        dmDeletedIDs = {}
        inCombat = true
        if delFn then delFn() end
        check("S5: combat Delete defers load without deleting immediately",
            loaded["QUI_DamageMeter"] ~= true and dmDeletes == 0 and profile.damageMeter.native.windows[1] ~= nil)
        inCombat = false
        fireRegen()
        check("S5: leaving combat loads QUI_DamageMeter and executes deferred DeleteWindow(1) on same profile",
            loaded["QUI_DamageMeter"] == true and dmDeletes == 1 and dmDeletedIDs[1] == 1
            and profile.damageMeter.native.windows[1] == nil, dmDeletes)
        -- Switching profile before regen cancels deferred DeleteWindow (Profile B window 1 untouched!)
        profile.damageMeter.native.windows = { [1] = { name = "WinA1", damageMeterType = 0, sessionType = 1 } }
        profileB.damageMeter.native.windows = { [1] = { name = "WinB1", damageMeterType = 0, sessionType = 1 } }
        for k in pairs(buttons) do buttons[k] = nil end
        dmTab(makeWidgetFrame())
        delFn = buttons["Delete"]
        loaded["QUI_DamageMeter"] = false
        testNS.QUI_DamageMeter = nil
        dmDeletes = 0
        inCombat = true
        if delFn then delFn() end
        _G.QUI.db.profile = profileB
        inCombat = false
        fireRegen()
        check("S5: switching to Profile B before regen cancels deferred DeleteWindow (Profile B window 1 preserved)",
            dmDeletes == 0 and profileB.damageMeter.native.windows[1] ~= nil, dmDeletes)
        _G.QUI.db.profile = profile

        -- R9 (Opus R8 surviving mutant #1): combat ApplyNative followed by native.enabled=false before regen skips load!
        loaded["QUI_DamageMeter"] = false
        testNS.QUI_DamageMeter = nil
        dmRefreshes = 0
        profile.damageMeter.native.enabled = true
        inCombat = true
        if nativeCheck then nativeCheck() end
        profile.damageMeter.native.enabled = false
        inCombat = false
        fireRegen()
        check("S5: combat ApplyNative cancelled by native.enabled=false before regen does NOT load QUI_DamageMeter",
            loaded["QUI_DamageMeter"] ~= true and dmRefreshes == 0)
        profile.damageMeter.native.enabled = true

        -- R10 (Astra R9 P2 #1 & Opus R9 #2): Cancelled combat Delete(1) or Add MUST clear pendingWindowOps on drop,
        -- so re-enabling and queueing Add in a LATER combat does NOT execute stale Delete(1) or stale Add!
        profile.damageMeter.native.windows = { [1] = { name = "OrigWin1", damageMeterType = 0, sessionType = 1 } }
        for k in pairs(buttons) do buttons[k] = nil end
        dmTab(makeWidgetFrame())
        delFn = buttons["Delete"]
        addFn = nil
        for lbl, fn in pairs(buttons) do
            if lbl:find("Add Window", 1, true) then addFn = fn end
        end
        loaded["QUI_DamageMeter"] = false
        testNS.QUI_DamageMeter = nil
        dmDeletes, dmSpawns = 0, 0
        inCombat = true
        delFn() -- queue Delete(1)
        profile.damageMeter.native.enabled = false -- disable before regen -> loader drops deferred load!
        inCombat = false
        fireRegen()
        check("S5: cancelled combat Delete(1) skips load at regen", loaded["QUI_DamageMeter"] ~= true and dmDeletes == 0)
        -- Later combat: re-enable and click Add once -> ONLY Add runs, OrigWin1 survives!
        profile.damageMeter.native.enabled = true
        inCombat = true
        addFn()
        inCombat = false
        fireRegen()
        check("S5: later combat Add after cancelled Delete(1) spawns 1 window and preserves original window 1",
            loaded["QUI_DamageMeter"] == true and dmSpawns == 1 and dmDeletes == 0
            and profile.damageMeter.native.windows[1] ~= nil
            and profile.damageMeter.native.windows[1].name == "OrigWin1",
            ("spawns=%d deletes=%d"):format(dmSpawns, dmDeletes))

        -- Opus R9 #2: Cancelled Add -> later combat single Add spawns 1 (NOT 2!)
        profile.damageMeter.native.windows = {}
        for k in pairs(buttons) do buttons[k] = nil end
        dmTab(makeWidgetFrame())
        addFn = nil
        for lbl, fn in pairs(buttons) do
            if lbl:find("Add Window", 1, true) then addFn = fn end
        end
        loaded["QUI_DamageMeter"] = false
        testNS.QUI_DamageMeter = nil
        dmSpawns = 0
        inCombat = true
        addFn()
        profile.damageMeter.native.enabled = false
        inCombat = false
        fireRegen()
        profile.damageMeter.native.enabled = true
        inCombat = true
        addFn()
        inCombat = false
        fireRegen()
        check("S5: cancelled combat Add cleared at regen so later combat single Add spawns 1 (not 2)",
            dmSpawns == 1, dmSpawns)

        -- LoadAddOn failure also clears pendingWindowOps via onDropped!
        profile.damageMeter.native.windows = { [1] = { name = "FailWin1", damageMeterType = 0, sessionType = 1 } }
        for k in pairs(buttons) do buttons[k] = nil end
        dmTab(makeWidgetFrame())
        delFn = buttons["Delete"]
        addFn = nil
        for lbl, fn in pairs(buttons) do
            if lbl:find("Add Window", 1, true) then addFn = fn end
        end
        loaded["QUI_DamageMeter"] = false
        testNS.QUI_DamageMeter = nil
        dmDeletes, dmSpawns = 0, 0
        dmLoadShouldFail = true
        inCombat = true
        delFn()
        inCombat = false
        fireRegen()
        dmLoadShouldFail = false
        inCombat = true
        addFn()
        inCombat = false
        fireRegen()
        check("S5: failed LoadAddOn drops stale Delete(1) so subsequent Add preserves FailWin1",
            dmSpawns == 1 and dmDeletes == 0 and profile.damageMeter.native.windows[1] ~= nil,
            ("spawns=%d deletes=%d"):format(dmSpawns, dmDeletes))

        -- R11 (Astra R10 P3): Isolated AceDB profile callbacks with UNCHANGED table references MUST clear pending ops!
        for _, evName in ipairs({ "OnProfileChanged", "OnProfileCopied", "OnProfileReset" }) do
            local sameWin = { name = "SameRefWin", damageMeterType = 0, sessionType = 1 }
            profile.damageMeter = { native = { enabled = true, windows = { [1] = sameWin }, appearance = { global = {} } } }
            for k in pairs(buttons) do buttons[k] = nil end
            dmTab(makeWidgetFrame())
            delFn = buttons["Delete"]
            loaded["QUI_DamageMeter"] = false
            testNS.QUI_DamageMeter = nil
            dmDeletes = 0
            inCombat = true
            delFn()
            -- Fire callback WITHOUT replacing profile / native / windows / window references!
            fireDBCallback(evName)
            inCombat = false
            fireRegen()
            check("S5 (" .. evName .. " unchanged refs): callback alone cancels deferred Delete(1)",
                dmDeletes == 0 and profile.damageMeter.native.windows[1] == sameWin,
                ("ev=%s deletes=%d"):format(evName, dmDeletes))
        end

        -- R11 (Astra R10 P3): Independent single-layer table replacements (NO callback) each cancel deferred Delete(1)!
        for _, layer in ipairs({ "native_only", "windows_only", "winref_only" }) do
            local origWin = { name = "LayerWin", damageMeterType = 0, sessionType = 1 }
            local origWinTbl = { [1] = origWin }
            local origNative = { enabled = true, windows = origWinTbl, appearance = { global = {} } }
            profile.damageMeter = { native = origNative }
            for k in pairs(buttons) do buttons[k] = nil end
            dmTab(makeWidgetFrame())
            delFn = buttons["Delete"]
            loaded["QUI_DamageMeter"] = false
            testNS.QUI_DamageMeter = nil
            dmDeletes = 0
            inCombat = true
            delFn()
            if layer == "native_only" then
                -- Keep SAME profile & SAME windows table ref inside a NEW native table!
                profile.damageMeter.native = { enabled = true, windows = origWinTbl, appearance = { global = {} } }
            elseif layer == "windows_only" then
                -- Keep SAME profile & SAME native table, NEW windows table containing SAME origWin!
                origNative.windows = { [1] = origWin }
            else
                -- Keep SAME profile, SAME native, SAME windows table; replace ONLY windows[1]!
                origWinTbl[1] = { name = "ReplacedWin1", damageMeterType = 0, sessionType = 1 }
            end
            inCombat = false
            fireRegen()
            check("S5 (" .. layer .. " no callback): single-layer replacement cancels deferred Delete(1)",
                dmDeletes == 0 and profile.damageMeter.native.windows[1] ~= nil,
                ("layer=%s deletes=%d"):format(layer, dmDeletes))
        end

        -- R11 (Astra R10 P2 #1) + R12 (Astra R11 Standards P3 / Opus R11 P3):
        -- Cached Delete & Add buttons validate EACH of the 4 identity layers independently
        -- (profile_only, native_only, windows_only, winref_only), both OOC & in combat!
        for _, layer in ipairs({ "profile_only", "native_only", "windows_only", "winref_only" }) do
            for _, isCombatClick in ipairs({ false, true }) do
                local winA = { name = "WinA", damageMeterType = 0, sessionType = 1 }
                local winB = { name = "WinB", damageMeterType = 0, sessionType = 1 }
                local winTblA = { [1] = winA }
                local natA = { enabled = true, windows = winTblA, appearance = { global = {} } }
                local dmA = { native = natA }
                local savedProfileRef = profile
                profile.damageMeter = dmA
                _G.QUI.db.profile = profile
                for k in pairs(buttons) do buttons[k] = nil end
                dmTab(makeWidgetFrame())
                local staleDel = buttons["Delete"]
                local staleAdd
                for lbl, fn in pairs(buttons) do
                    if lbl:find("Add Window", 1, true) then staleAdd = fn end
                end
                local expectedWin1 = winA
                if layer == "profile_only" then
                    -- New profile table sharing exact same dmA/natA/winTblA/winA references!
                    _G.QUI.db.profile = { damageMeter = dmA }
                elseif layer == "native_only" then
                    -- Same profile, same winTblA, same winA; ONLY native table replaced!
                    profile.damageMeter.native = { enabled = true, windows = winTblA, appearance = { global = {} } }
                elseif layer == "windows_only" then
                    -- Same profile, same natA, same winA; ONLY windows table replaced!
                    natA.windows = { [1] = winA }
                else
                    -- Same profile, same natA, same winTblA; ONLY windows[1] replaced!
                    winTblA[1] = winB
                    expectedWin1 = winB
                end
                loaded["QUI_DamageMeter"] = false
                testNS.QUI_DamageMeter = nil
                dmDeletes, dmSpawns = 0, 0
                local rebBefore = dmRebuildCount
                inCombat = isCombatClick
                staleDel()
                if layer ~= "winref_only" then
                    staleAdd()
                end
                if isCombatClick then
                    inCombat = false
                    fireRegen()
                end
                local expectedRebuilds = (layer == "winref_only") and 1 or 2
                local curProfile = _G.QUI.db.profile
                check(("S5 (cached stale %s combat=%s): rebuilds without loading or mutating window"):format(
                    layer, tostring(isCombatClick)),
                    loaded["QUI_DamageMeter"] == false and dmDeletes == 0 and dmSpawns == 0
                    and curProfile.damageMeter.native.windows[1] == expectedWin1
                    and dmRebuildCount >= rebBefore + expectedRebuilds,
                    ("loaded=%s del=%d sp=%d reb=%d"):format(
                        tostring(loaded["QUI_DamageMeter"]), dmDeletes, dmSpawns, dmRebuildCount - rebBefore))
                _G.QUI.db.profile = savedProfileRef
                profile = savedProfileRef
            end
        end

        -- R11 (Astra R10 P3 & Opus R10 Nit #1): 4 windows + combat Add, Add, Add, Delete(4), Add
        -- pins cap-message suppression (prints ONCE across 2 capped adds) AND capHit reset after Delete (5th op spawns)!
        local origCapW4 = { name = "W4", damageMeterType = 0, sessionType = 1 }
        profile.damageMeter = {
            native = {
                enabled = true,
                windows = {
                    [1] = { name = "W1", damageMeterType = 0, sessionType = 1 },
                    [2] = { name = "W2", damageMeterType = 0, sessionType = 1 },
                    [3] = { name = "W3", damageMeterType = 0, sessionType = 1 },
                    [4] = origCapW4,
                },
                appearance = { global = {} },
            },
        }
        local winDelFns = {}
        local origCreateBtn = mockGUI.CreateButton
        local curDelIdx = 0
        mockGUI.CreateButton = function(self, parent, label, w, h, onClick, style)
            if label == "Delete" then
                curDelIdx = curDelIdx + 1
                winDelFns[curDelIdx] = onClick
            end
            return origCreateBtn(self, parent, label, w, h, onClick, style)
        end
        for k in pairs(buttons) do buttons[k] = nil end
        dmTab(makeWidgetFrame())
        mockGUI.CreateButton = origCreateBtn
        addFn = nil
        for lbl, fn in pairs(buttons) do
            if lbl:find("Add Window", 1, true) then addFn = fn end
        end
        loaded["QUI_DamageMeter"] = false
        testNS.QUI_DamageMeter = nil
        dmSpawns, dmDeletes = 0, 0
        dmDeletedIDs = {}
        local capPrints = 0
        local origPrint5 = _G.print
        _G.print = function(msg)
            if type(msg) == "string" and msg:find("5-window cap", 1, true) then
                capPrints = capPrints + 1
            end
        end
        local rebuildsBeforeCap = dmRebuildCount
        inCombat = true
        addFn() -- 4 -> 5
        addFn() -- capped (#1 print, sets capHit)
        addFn() -- capped (suppressed: still 1 print!)
        winDelFns[4]() -- 5 -> 4 (resets capHit!)
        addFn() -- 4 -> 5 (proves capHit reset!)
        inCombat = false
        fireRegen()
        _G.print = origPrint5
        local finalCount4 = 0
        for _ in pairs(profile.damageMeter.native.windows) do finalCount4 = finalCount4 + 1 end
        check("S5: 4 windows + combat Add,Add,Add,Delete(4),Add spawns 2, prints cap ONCE, deletes 4, leaves 5, rebuilds page",
            dmSpawns == 2 and capPrints == 1 and dmDeletes == 1 and dmDeletedIDs[1] == 4
            and profile.damageMeter.native.windows[4] ~= origCapW4 and finalCount4 == 5
            and dmRebuildCount > rebuildsBeforeCap,
            ("spawns=%d capPrints=%d deletes=%d delID=%s count=%d rebuilds=%d"):format(
                dmSpawns, capPrints, dmDeletes, tostring(dmDeletedIDs[1]), finalCount4, dmRebuildCount - rebuildsBeforeCap))

        -- R10 mutation pins: Delete dedup, missing-ID guard, Profile A->B queue reset, OOC Delete RebuildPage!
        profile.damageMeter.native.windows = {
            [1] = { name = "Dedup1", damageMeterType = 0, sessionType = 1 },
            [2] = { name = "Missing2", damageMeterType = 0, sessionType = 1 },
        }
        curDelIdx = 0
        winDelFns = {}
        mockGUI.CreateButton = function(self, parent, label, w, h, onClick, style)
            if label == "Delete" then
                curDelIdx = curDelIdx + 1
                winDelFns[curDelIdx] = onClick
            end
            return origCreateBtn(self, parent, label, w, h, onClick, style)
        end
        dmTab(makeWidgetFrame())
        mockGUI.CreateButton = origCreateBtn
        loaded["QUI_DamageMeter"] = false
        testNS.QUI_DamageMeter = nil
        dmDeletes = 0
        dmDeletedIDs = {}
        inCombat = true
        winDelFns[1]() -- duplicate delete(1)
        winDelFns[1]()
        winDelFns[2]() -- window 2 removed before regen
        profile.damageMeter.native.windows[2] = nil
        inCombat = false
        fireRegen()
        check("S5: duplicate combat Delete(1) deduplicates and pre-deleted window 2 is skipped",
            dmDeletes == 1 and dmDeletedIDs[1] == 1, ("deletes=%d"):format(dmDeletes))

        -- Profile A combat click -> switch to Profile B -> Profile B combat click -> runs ONLY B's click!
        profile.damageMeter.native.windows = {}
        profileB.damageMeter.native.windows = {}
        for k in pairs(buttons) do buttons[k] = nil end
        dmTab(makeWidgetFrame())
        local addFnA
        for lbl, fn in pairs(buttons) do
            if lbl:find("Add Window", 1, true) then addFnA = fn end
        end
        loaded["QUI_DamageMeter"] = false
        testNS.QUI_DamageMeter = nil
        dmSpawns = 0
        inCombat = true
        addFnA() -- in Profile A
        _G.QUI.db.profile = profileB
        for k in pairs(buttons) do buttons[k] = nil end
        dmTab(makeWidgetFrame())
        local addFnB
        for lbl, fn in pairs(buttons) do
            if lbl:find("Add Window", 1, true) then addFnB = fn end
        end
        addFnB() -- in Profile B (resets queue to Profile B!)
        inCombat = false
        fireRegen()
        local countB = 0
        for _ in pairs(profileB.damageMeter.native.windows) do countB = countB + 1 end
        check("S5: combat Add in Profile A then switch to Profile B + Add runs ONLY Profile B's 1 Add",
            dmSpawns == 1 and countB == 1 and next(profile.damageMeter.native.windows) == nil,
            ("spawns=%d countB=%d"):format(dmSpawns, countB))
        _G.QUI.db.profile = profile

        -- OOC Delete calls DeleteWindow and RebuildPage!
        profile.damageMeter.native.windows = { [1] = { name = "OOCDel", damageMeterType = 0, sessionType = 1 } }
        for k in pairs(buttons) do buttons[k] = nil end
        dmTab(makeWidgetFrame())
        delFn = buttons["Delete"]
        dmDeletes = 0
        local rebuildsBeforeOOCDel = dmRebuildCount
        inCombat = false
        delFn()
        check("S5: OOC Delete calls DeleteWindow(1) and RebuildPage",
            dmDeletes == 1 and profile.damageMeter.native.windows[1] == nil and dmRebuildCount > rebuildsBeforeOOCDel,
            ("deletes=%d rebuilds=%d"):format(dmDeletes, dmRebuildCount - rebuildsBeforeOOCDel))
    end

    for k, v in pairs(saved) do _G[k] = v end
end

-- =========================================================================
-- Suite 6: layoutmode_stub.lua -> layoutmode.lua Hydration & Full Lifecycle
-- =========================================================================
do
    local saved = {
        CreateFrame = _G.CreateFrame,
        UIParent = _G.UIParent,
        C_Timer = _G.C_Timer,
        InCombatLockdown = _G.InCombatLockdown,
        hooksecurefunc = _G.hooksecurefunc,
        QUI = _G.QUI,
        BonusRollFrame = _G.BonusRollFrame,
        LibStub = _G.LibStub,
        RunNextFrame = _G.RunNextFrame,
        print = _G.print,
        QUI_RegisterFrameResolver = _G.QUI_RegisterFrameResolver,
        QUI_ApplyFrameAnchor = _G.QUI_ApplyFrameAnchor,
        QUI_ToggleLayoutMode = _G.QUI_ToggleLayoutMode,
        QUI_OpenLayoutMode = _G.QUI_OpenLayoutMode,
        QUI_IsLayoutModeActive = _G.QUI_IsLayoutModeActive,
    }

    local function makeFakeFrame()
        local f = {
            _shown = false, _alpha = 1, _mouse = true, _scripts = {}, _events = {},
            _w = 120, _h = 40, _points = {},
        }
        function f:Show() self._shown = true end
        function f:Hide() self._shown = false end
        function f:IsShown() return self._shown end
        function f:SetAlpha(a) self._alpha = a end
        function f:GetAlpha() return self._alpha end
        function f:EnableMouse(on) self._mouse = on end
        function f:SetScript(k, fn) self._scripts[k] = fn end
        function f:HookScript(k, fn)
            local prev = self._scripts[k]
            self._scripts[k] = function(...)
                if prev then prev(...) end
                fn(...)
            end
        end
        function f:RegisterEvent(ev) self._events[ev] = true end
        function f:UnregisterEvent(ev) self._events[ev] = nil end
        function f:UnregisterAllEvents() self._events = {} end
        function f:SetSize(w, h) self._w, self._h = w, h end
        function f:SetWidth(w) self._w = w end
        function f:SetHeight(h) self._h = h end
        function f:SetShown(v) self._shown = v and true or false end
        function f:IsVisible() return self._shown end
        function f:SetScale(s) self._scale = s end
        function f:GetScale() return self._scale or 1 end
        function f:GetWidth() return self._w end
        function f:GetHeight() return self._h end
        function f:GetSize() return self._w, self._h end
        function f:GetCenter() return 500, 400 end
        function f:GetLeft() return 440 end
        function f:GetRight() return 560 end
        function f:GetTop() return 420 end
        function f:GetBottom() return 380 end
        function f:GetEffectiveScale() return 1 end
        function f:SetFrameStrata() end
        function f:GetFrameStrata() return "MEDIUM" end
        function f:SetFrameLevel() end
        function f:GetFrameLevel() return 10 end
        function f:SetParent(p) self._parent = p end
        function f:GetParent() return self._parent end
        function f:ClearAllPoints() self._points = {} end
        function f:SetPoint(...) self._points[#self._points + 1] = { ... } end
        function f:SetAllPoints() end
        function f:GetNumPoints() return #self._points end
        function f:GetPoint(i) local p = self._points[i or 1]; if p then return unpack(p) end end
        function f:SetMovable(m) self._movable = m end
        function f:IsMovable() return self._movable == true end
        function f:SetClampedToScreen() end
        function f:RegisterForDrag() end
        function f:RegisterForClicks() end
        function f:SetBackdrop() end
        function f:SetBackdropColor() end
        function f:SetBackdropBorderColor() end
        function f:CreateTexture() return makeFakeFrame() end
        function f:CreateFontString()
            local fs = makeFakeFrame()
            function fs:SetFont() end
            function fs:GetFont() return "Fonts\\FRIZQT__.TTF", 12, "" end
            function fs:SetText(t) self._text = t end
            function fs:SetTextColor() end
            function fs:SetJustifyH() end
            function fs:SetWordWrap() end
            function fs:SetShadowOffset() end
            return fs
        end
        function f:SetColorTexture() end
        function f:SetTexture() end
        function f:SetBlendMode() end
        return setmetatable(f, {
            __index = function(_, key)
                if type(key) == "string" and key:sub(1, 1) == "_" then
                    return nil
                end
                return function() end
            end,
        })
    end

    local createdFrames = 0
    local inCombat = false
    local pendingTimers = {}
    local hookCalls = {}
    local registeredResolvers = {}
    local appliedAnchors = {}
    local prints = {}

    _G.print = function(...) prints[#prints + 1] = table.concat({ ... }, " ") end
    _G.CreateFrame = function()
        createdFrames = createdFrames + 1
        return makeFakeFrame()
    end
    _G.UIParent = makeFakeFrame()
    _G.UIParent:SetSize(1920, 1080)
    _G.C_Timer = {
        After = function(delay, fn)
            pendingTimers[#pendingTimers + 1] = { delay = delay, fn = fn }
        end,
    }
    _G.RunNextFrame = function(fn) fn() end
    _G.InCombatLockdown = function() return inCombat end
    _G.hooksecurefunc = function(tbl, method, fn)
        hookCalls[#hookCalls + 1] = { tbl = tbl, method = method, fn = fn }
    end
    _G.LibStub = function() return nil end
    _G.BonusRollFrame = makeFakeFrame()
    _G.QUI_RegisterFrameResolver = function(key, info) registeredResolvers[key] = info end
    _G.QUI_ApplyFrameAnchor = function(key) appliedAnchors[#appliedAnchors + 1] = key end
    _G.QUI_ToggleLayoutMode = nil
    _G.QUI_OpenLayoutMode = nil
    _G.QUI_IsLayoutModeActive = nil

    local profile = {
        layoutMode = { hiddenHandles = {} },
        frameAnchoring = {},
    }
    local profileCallbacks = {}
    local core = {
        db = {
            profile = profile,
            RegisterCallback = function(target, ev, fn)
                profileCallbacks[#profileCallbacks + 1] = { target = target, ev = ev, fn = fn }
            end,
        },
        _editModeEnterCallbacks = {},
        _editModeExitCallbacks = {},
    }

    local mainNS = {
        L = setmetatable({}, { __index = function(_, k) return k end }),
        Helpers = {
            GetCore = function() return core end,
            SafeToNumber = function(v, d) return tonumber(v) or d end,
        },
        UIKit = {
            GetPixelSize = function() return 1 end,
            CreateBorderLines = function() end,
            UpdateBorderLines = function() end,
            DisablePixelSnap = function() end,
            CreateIconButton = function() return makeFakeFrame() end,
            CreateBackground = function() return makeFakeFrame() end,
        },
        SafeCall = function(_, fn, ...) return true, fn(...) end,
        SafeCallMethod = function(_, obj, method, ...)
            if obj and type(obj[method]) == "function" then
                return true, obj[method](obj, ...)
            end
            return false
        end,
        RunAfterFirstFrame = function(fn) fn() end,
        QUI = {
            Chat = {
                DisplayLayer = {
                    GetWindowCount = function() return 3 end,
                    GetContainer = function(id) return makeFakeFrame() end,
                },
            },
        },
    }

    assert(loadfile("core/ns_export_guard.lua"))("QUI", mainNS)
    assert(loadfile("modules/layout/layoutmode_stub.lua"))("QUI", mainNS)

    local stubRef = mainNS.QUI_LayoutMode
    check("S6: stub installed on ns.QUI_LayoutMode with _isStub=true",
        type(stubRef) == "table" and stubRef._isStub == true and stubRef.isActive == false)
    check("S6: eager public Layout Mode globals and IsActive exist before Options loads",
        type(_G.QUI_ToggleLayoutMode) == "function"
        and type(_G.QUI_OpenLayoutMode) == "function"
        and type(_G.QUI_IsLayoutModeActive) == "function"
        and _G.QUI_IsLayoutModeActive() == false
        and stubRef:IsActive() == false)
    profile.frameAnchoring["testAlpha"] = { parent = "playerFrame" }
    profile.layoutMode.hiddenHandles["testAlpha"] = true
    check("S6: stub IsHandleShown and IsElementAnchored reflect saved profile state",
        stubRef:IsHandleShown("testAlpha") == false
        and stubRef:IsHandleShown("visibleElem") == true
        and stubRef:IsElementAnchored("testAlpha") == true
        and stubRef:IsElementAnchored("unanchored") == false)
    profile.frameAnchoring["testAlpha"] = nil
    profile.layoutMode.hiddenHandles["testAlpha"] = nil
    check("S6: stub wrote zero custom fields on Blizzard BonusRollFrame",
        _G.BonusRollFrame._QUI_AnchorHooked == nil)
    check("S6: stub installed BonusRollFrame anchor hook cleanly via ns._bonusRollAnchorHooked",
        mainNS._bonusRollAnchorHooked == true and #hookCalls == 2)

    -- Queue elements, rename, unregister, callbacks, and _gameplayHidden
    local alphaFrame = makeFakeFrame()
    local betaFrame = makeFakeFrame()
    local alphaEnabled = true
    stubRef:RegisterElement({
        key = "testAlpha",
        label = "Alpha Old",
        group = "Unit Frames",
        order = 1,
        getFrame = function() return alphaFrame end,
        isEnabled = function() return alphaEnabled end,
        setEnabled = function(v) alphaEnabled = v end,
    })
    stubRef:RegisterElement({
        key = "testBeta",
        label = "Beta",
        group = "Unit Frames",
        order = 2,
        getFrame = function() return betaFrame end,
    })
    check("S6: stub UpdateElementLabel updates buffered element",
        stubRef:UpdateElementLabel("testAlpha", "Alpha Renamed") == true
        and stubRef._elements["testAlpha"].label == "Alpha Renamed")
    check("S6: stub UpdateElementLabel rejects invalid/missing inputs",
        stubRef:UpdateElementLabel("missing", "X") == false
        and stubRef:UpdateElementLabel("testAlpha", "") == false)
    stubRef:UnregisterElement("testBeta")
    check("S6: stub UnregisterElement removes element",
        stubRef._elements["testBeta"] == nil and #stubRef._elementOrder == 1)
    check("S6: stub IsElementEnabled delegates to def.isEnabled",
        stubRef:IsElementEnabled("testAlpha") == true)

    local enterLog, exitLog = {}, {}
    stubRef:RegisterEnterCallback(function() enterLog[#enterLog + 1] = "stubEnter" end)
    stubRef:RegisterExitCallback(function() exitLog[#exitLog + 1] = "stubExit" end)
    core._editModeEnterCallbacks[1] = function() enterLog[#enterLog + 1] = "coreEnter" end
    stubRef._gameplayHidden["partyFrames"] = true

    -- Stub SyncChatWindowElements registers resolvers & applies anchors for windows 2..3
    stubRef:SyncChatWindowElements()
    check("S6: stub SyncChatWindowElements registers chatWindow2 & chatWindow3 resolvers",
        registeredResolvers["chatWindow2"] ~= nil and registeredResolvers["chatWindow3"] ~= nil)

    -- EnforceGameplayVisibility fast path (empty hiddenHandles -> zero EnsureOptionsLoaded)
    local ensureCalls = 0
    local optionsLoads = 0
    _G.QUI = {
        _ns = mainNS,
        EnsureOptionsLoaded = function()
            ensureCalls = ensureCalls + 1
            if optionsLoads > 0 then return true end
            optionsLoads = optionsLoads + 1
            local optNS = {}
            assert(loadfile("QUI_Options/bootstrap.lua"))("QUI_Options", optNS)
            assert(loadfile("modules/layout/layoutmode.lua"))("QUI_Options", optNS)
            return true
        end,
    }
    stubRef:EnforceGameplayVisibility()
    check("S6: EnforceGameplayVisibility fast-paths empty hiddenHandles without loading Options",
        ensureCalls == 0 and alphaFrame:GetAlpha() == 1)

    -- Hidden registered element enforces without loading QUI_Options, AND restores when cleared!
    profile.layoutMode.hiddenHandles["testAlpha"] = true
    stubRef:EnforceGameplayVisibility()
    check("S6: EnforceGameplayVisibility hides registered element without loading Options",
        ensureCalls == 0 and alphaFrame:GetAlpha() == 0 and stubRef._gameplayHidden["testAlpha"] == true)
    -- Profile switch to empty hiddenHandles restores previously hidden element!
    profile.layoutMode.hiddenHandles = {}
    stubRef:EnforceGameplayVisibility()
    check("S6: EnforceGameplayVisibility restores previously hidden element when hiddenHandles empties",
        ensureCalls == 0 and alphaFrame:GetAlpha() == 1 and stubRef._gameplayHidden["testAlpha"] == nil)

    -- Combat protection for setGameplayHidden callbacks (never runs in combat, retries after combat)
    local cbCalls = {}
    stubRef:RegisterElement({
        key = "combatCbElem",
        label = "Combat CB",
        group = "Unit Frames",
        order = 3,
        setGameplayHidden = function(hide)
            cbCalls[#cbCalls + 1] = hide
        end,
    })
    profile.layoutMode.hiddenHandles["combatCbElem"] = true
    inCombat = true
    stubRef:EnforceGameplayVisibility()
    check("S6: setGameplayHidden callback is deferred during combat (never runs or records _gameplayHidden)",
        #cbCalls == 0 and stubRef._gameplayHidden["combatCbElem"] == nil
        and stubRef._deferredGameplayHides ~= nil and stubRef._deferredGameplayHides["combatCbElem"] == true)
    inCombat = false
    stubRef._deferredGameplayHides = nil
    stubRef:EnforceGameplayVisibility()
    check("S6: deferred setGameplayHidden runs and records _gameplayHidden after combat",
        #cbCalls == 1 and cbCalls[1] == true and stubRef._gameplayHidden["combatCbElem"] == true)
    profile.layoutMode.hiddenHandles["combatCbElem"] = nil
    stubRef:EnforceGameplayVisibility()
    check("S6: clearing hiddenHandles restores setGameplayHidden(false)",
        #cbCalls == 2 and cbCalls[2] == false and stubRef._gameplayHidden["combatCbElem"] == nil)
    stubRef:UnregisterElement("combatCbElem")

    -- Re-set _gameplayHidden entry to confirm it is preserved across hydration
    stubRef._gameplayHidden["partyFrames"] = true

    -- Combat lockdown blocks Toggle() without calling EnsureOptionsLoaded
    inCombat = true
    local toggleInCombat = stubRef:Toggle()
    check("S6: stub Toggle() blocked during combat lockdown without loading Options",
        toggleInCombat == false and ensureCalls == 0 and stubRef._isStub == true)

    -- Out of combat: Toggle() loads QUI_Options, hydrates IN-PLACE, and opens Layout Mode immediately!
    inCombat = false
    local framesBeforeHydrate = createdFrames
    local hookCountBeforeHydrate = #hookCalls
    local toggleOk = stubRef:Toggle()

    check("S6: Toggle() OOC loads QUI_Options once and succeeds",
        toggleOk == true and optionsLoads == 1 and ensureCalls >= 1)
    check("S6: ns.QUI_LayoutMode preserves exact table identity across hydration",
        mainNS.QUI_LayoutMode == stubRef)
    check("S6: ZERO ns_export_guard collisions when loading layoutmode.lua via QUI_Options proxy",
        #mainNS._NsExportCollisionLog == 0,
        #mainNS._NsExportCollisionLog > 0 and mainNS._NsExportCollisionLog[1].key or "0")
    check("S6: _isStub cleared after hydration", stubRef._isStub == nil)
    check("S6: buffered element preserved with renamed label (unregistered omitted)",
        stubRef._elements["testAlpha"] ~= nil
        and stubRef._elements["testAlpha"].label == "Alpha Renamed"
        and stubRef._elements["testBeta"] == nil)
    check("S6: _gameplayHidden preserved across hydration",
        stubRef._gameplayHidden["partyFrames"] == true)
    check("S6: built-in Display & QoL elements hydrated synchronously (no 2s delay)",
        stubRef._elements["objectiveTracker"] ~= nil
        and stubRef._elements["chatFrame1"] ~= nil
        and stubRef._elements["buffFrame"] ~= nil
        and stubRef._elements["crosshair"] ~= nil)
    check("S6: Layout Mode is ACTIVE immediately after first Toggle()",
        stubRef.isActive == true
        and _G.QUI_IsLayoutModeActive ~= nil and _G.QUI_IsLayoutModeActive() == true)
    check("S6: both stub and core enter callbacks fired on first Open()",
        #enterLog == 2 and enterLog[1] == "stubEnter" and enterLog[2] == "coreEnter",
        table.concat(enterLog, ","))
    check("S6: profile callbacks registered synchronously on hydration",
        #profileCallbacks == 3, #profileCallbacks)
    check("S6: BonusRollFrame NOT double-hooked on hydration",
        #hookCalls == hookCountBeforeHydrate, #hookCalls - hookCountBeforeHydrate)

    -- Close Layout Mode and confirm exit callback fires
    stubRef:Close(true)
    check("S6: exit callback fires on Close()",
        stubRef.isActive == false and #exitLog == 1 and exitLog[1] == "stubExit")
    check("S6: frame creation happened during hydration/open", createdFrames > framesBeforeHydrate)

    -- Verify built-in hidden elements AND unknown/stale keys NEVER load QUI_Options at login!
    -- Also test early hydration BEFORE stub's 2s BonusRoll timer fires (zero BonusRollFrame._ writes,
    -- single hook install) and partial-hydration failure (no stack overflow)!
    do
        local crosshairFrame = makeFakeFrame()
        crosshairFrame:Show()
        local objFrame = makeFakeFrame()
        objFrame:SetAlpha(1)
        local savedCrosshair = _G.QUI_Crosshair
        local savedObj = _G.ObjectiveTrackerFrame
        _G.QUI_Crosshair = crosshairFrame
        _G.ObjectiveTrackerFrame = objFrame

        local hProfile = {
            layoutMode = { hiddenHandles = { crosshair = true, objectiveTracker = true, orphanedDeletedKey = true } },
            crosshair = { enabled = true },
            frameAnchoring = {},
        }
        local hCore = { db = { profile = hProfile }, _editModeEnterCallbacks = {}, _editModeExitCallbacks = {} }
        local deferredHookFn = nil
        local hNS = {
            L = setmetatable({}, { __index = function(_, k) return k end }),
            Helpers = { GetCore = function() return hCore end, SafeToNumber = function(v, d) return tonumber(v) or d end },
            UIKit = mainNS.UIKit,
            SafeCall = mainNS.SafeCall,
            SafeCallMethod = mainNS.SafeCallMethod,
            RunAfterFirstFrame = function(fn) deferredHookFn = fn end,
        }
        assert(loadfile("core/ns_export_guard.lua"))("QUI", hNS)
        assert(loadfile("modules/layout/layoutmode_stub.lua"))("QUI", hNS)
        local hLoads = 0
        _G.QUI = {
            _ns = hNS,
            EnsureOptionsLoaded = function()
                hLoads = hLoads + 1
                return true
            end,
        }
        inCombat = true
        hNS.QUI_LayoutMode:EnforceGameplayVisibility()
        check("S6: hidden built-in elements in combat defer without loading QUI_Options",
            hLoads == 0 and hNS.QUI_LayoutMode._deferredGameplayHides ~= nil and crosshairFrame:IsShown() == true)
        inCombat = false
        hNS.QUI_LayoutMode._deferredGameplayHides = nil
        hNS.QUI_LayoutMode:EnforceGameplayVisibility()
        check("S6: hidden built-ins + orphaned key enforce directly with ZERO QUI_Options load",
            hLoads == 0 and hNS.QUI_LayoutMode._isStub == true
            and crosshairFrame:IsShown() == false and objFrame:GetAlpha() == 0)
        -- Restore built-in element when hiddenHandles cleared!
        hProfile.layoutMode.hiddenHandles = {}
        hNS.QUI_LayoutMode:EnforceGameplayVisibility()
        check("S6: clearing built-in hiddenHandles restores QUI_Crosshair and ObjectiveTrackerFrame without Options",
            hLoads == 0 and crosshairFrame:IsShown() == true and objFrame:GetAlpha() == 1)

        -- R11 (Astra R10 P2 #2): Switching from enabled hidden crosshair (Profile A) to disabled crosshair
        -- with empty hiddenHandles (Profile B) MUST NOT call Show() on the disabled crosshair!
        -- Same for a registered element whose isEnabled() becomes false before restore!
        hProfile.crosshair.enabled = true
        hProfile.layoutMode.hiddenHandles = { crosshair = true }
        local regEnabled = true
        local regRestored = 0
        local regHidden = 0
        hNS.QUI_LayoutMode:RegisterElement({
            key = "r11DisabledElem",
            label = "R11 Elem",
            group = "QoL",
            order = 50,
            isEnabled = function() return regEnabled end,
            setGameplayHidden = function(hidden)
                if hidden then regHidden = regHidden + 1 else regRestored = regRestored + 1 end
            end,
        })
        hProfile.layoutMode.hiddenHandles.r11DisabledElem = true
        hNS.QUI_LayoutMode:EnforceGameplayVisibility()
        assert(crosshairFrame:IsShown() == false and regHidden == 1)
        -- Switch to Profile B where crosshair & registered element are disabled and hiddenHandles is empty:
        hProfile.crosshair.enabled = false
        regEnabled = false
        hProfile.layoutMode.hiddenHandles = {}
        hNS.QUI_LayoutMode:EnforceGameplayVisibility()
        check("S6 (R11): stub does NOT restore disabled crosshair or disabled registered element",
            crosshairFrame:IsShown() == false and regRestored == 0,
            ("crosshairShown=%s regRestored=%d"):format(tostring(crosshairFrame:IsShown()), regRestored))
        -- Re-enabling both restores them cleanly on next enforcement!
        hProfile.crosshair.enabled = true
        regEnabled = true
        hNS.QUI_LayoutMode:EnforceGameplayVisibility()
        check("S6 (R11): re-enabling crosshair and registered element restores them cleanly",
            crosshairFrame:IsShown() == true and regRestored == 1,
            ("crosshairShown=%s regRestored=%d"):format(tostring(crosshairFrame:IsShown()), regRestored))
        hNS.QUI_LayoutMode:UnregisterElement("r11DisabledElem")

        -- Partial hydration failure (EnsureOptionsLoaded returns true without replacing Toggle) -> no recursion!
        local partialRes = hNS.QUI_LayoutMode:Toggle()
        check("S6: partial hydration failure returns false cleanly (no stack overflow)",
            partialRes == false and hLoads == 1)

        -- R12 (Astra R11 Spec #1): Saved Damage Meter hide survives 2s idle refresh & 3s startup enforcement!
        do
            local dmFrame = makeFakeFrame()
            dmFrame:Show()
            local dmHiddenCount = 0
            hProfile.layoutMode.hiddenHandles.damageMeter1 = true
            hNS.QUI_LayoutMode:RegisterElement({
                key = "damageMeter1",
                label = "Damage Meter 1",
                group = "Display",
                order = 60,
                isEnabled = function() return true end,
                setGameplayHidden = function(hide)
                    if hide then
                        dmHiddenCount = dmHiddenCount + 1
                        dmFrame:Hide()
                    else
                        dmFrame:Show()
                    end
                end,
            })
            -- Immediate enforcement at load time sets _gameplayHidden["damageMeter1"] = true
            hNS.QUI_LayoutMode:EnforceGameplayVisibility()
            check("S6 (R12): initial load hides damageMeter1",
                dmFrame:IsShown() == false and hNS.QUI_LayoutMode._gameplayHidden.damageMeter1 == true)
            -- Simulate a 2s refresh re-showing the frame while _gameplayHidden is already set:
            dmFrame:Show()
            -- Startup 3s forced reconciliation MUST re-apply hide even though _gameplayHidden is already true!
            hNS.QUI_LayoutMode:EnforceGameplayVisibility(true)
            check("S6 (R12): forced startup EnforceGameplayVisibility(true) re-hides re-shown damageMeter1",
                dmFrame:IsShown() == false and dmHiddenCount == 2,
                ("shown=%s count=%d"):format(tostring(dmFrame:IsShown()), dmHiddenCount))
            hNS.QUI_LayoutMode:UnregisterElement("damageMeter1")
            hProfile.layoutMode.hiddenHandles.damageMeter1 = nil
            hNS.QUI_LayoutMode._gameplayHidden.damageMeter1 = nil
        end

        -- R12 (Astra R11 Spec #3): First-open Layout Mode with QUI_Reminders unloaded exposes remindersCallout OFF toggle,
        -- and enabling it loads QUI_Reminders + hydrates real callout registration + runs real onOpen!
        local r12RemLoadCalls = 0
        local r12RealOnOpenCalls = 0
        local r12RemLoaded = false
        hProfile.reminders = { enabled = false }
        hProfile.spellReminders = { enabled = false }
        hNS.AddonLoader = {
            IsModuleLoaded = function(folder) return folder == "QUI_Reminders" and r12RemLoaded end,
            EnsureLoaded = function(_, folder)
                if folder == "QUI_Reminders" then
                    r12RemLoadCalls = r12RemLoadCalls + 1
                    r12RemLoaded = true
                    -- Simulate QUI_Reminders/reminders/callout.lua Register() replacing element
                    hNS.QUI_LayoutMode:RegisterElement({
                        key = "remindersCallout",
                        label = "Reminder Callout",
                        group = "QoL",
                        order = 9.5,
                        isOwned = true,
                        _isRealCallout = true,
                        isEnabled = function() return hProfile.reminders and hProfile.reminders.enabled == true end,
                        setEnabled = function(v) hProfile.reminders.enabled = v and true or false end,
                        getFrame = function() return _G.QUI_RemindersCallout end,
                        onOpen = function() r12RealOnOpenCalls = r12RealOnOpenCalls + 1 end,
                    })
                    return true
                end
                return false
            end,
        }
        _G.QUI_RemindersCallout = makeFakeFrame()

        -- Early hydration BEFORE stub's 2s BonusRoll timer fires: zero BonusRollFrame._QUI_AnchorHooked!
        -- Also verify pre-hydration registered element GC's cleanly after hydration + UnregisterElement!
        local gcWeak = setmetatable({}, { __mode = "v" })
        do
            local gcDef = {
                key = "preHydrateGC",
                label = "GC Test",
                group = "Unit Frames",
                order = 99,
                getFrame = function() return makeFakeFrame() end,
            }
            gcWeak.def = gcDef
            hNS.QUI_LayoutMode:RegisterElement(gcDef)
        end
        local hooksBeforeEarly = #hookCalls
        local optNS = {}
        assert(loadfile("QUI_Options/bootstrap.lua"))("QUI_Options", optNS)
        assert(loadfile("modules/layout/layoutmode.lua"))("QUI_Options", optNS)
        local hooksAfterEarly = #hookCalls
        if deferredHookFn then deferredHookFn() end
        check("S6: early hydration before 2s timer hooks BonusRoll once with zero custom frame fields",
            _G.BonusRollFrame._QUI_AnchorHooked == nil
            and hNS._bonusRollAnchorHooked == true
            and hooksAfterEarly == hooksBeforeEarly + 2
            and #hookCalls == hooksAfterEarly)
        hNS.QUI_LayoutMode:UnregisterElement("preHydrateGC")
        collectgarbage("collect")
        collectgarbage("collect")
        check("S6: pre-hydration element definition is GC-collected after hydration + UnregisterElement",
            gcWeak.def == nil)

        -- Verify remindersCallout OFF toggle exists immediately on hydrated first-open Layout Mode!
        local rcDef = hNS.QUI_LayoutMode._elements["remindersCallout"]
        check("S6 (R12): first-open Layout Mode registers remindersCallout OFF toggle when QUI_Reminders unloaded",
            rcDef ~= nil and rcDef.group == "QoL" and rcDef.order == 9.5
            and hNS.QUI_LayoutMode:IsElementEnabled("remindersCallout") == false,
            ("def=%s enabled=%s"):format(tostring(rcDef ~= nil),
                tostring(hNS.QUI_LayoutMode:IsElementEnabled("remindersCallout"))))
        -- Enabling remindersCallout while Layout Mode is active loads QUI_Reminders, replaces def & calls real onOpen!
        hNS.QUI_LayoutMode.isActive = true
        hNS.QUI_LayoutMode:SetElementEnabled("remindersCallout", true)
        hNS.QUI_LayoutMode.isActive = false
        check("S6 (R12): toggling remindersCallout ON loads QUI_Reminders, hydrates real def & runs real onOpen",
            r12RemLoadCalls == 1 and hProfile.reminders.enabled == true
            and hNS.QUI_LayoutMode._elements["remindersCallout"]._isRealCallout == true
            and r12RealOnOpenCalls == 1,
            ("loads=%d real=%s onOpen=%d"):format(r12RemLoadCalls,
                tostring(hNS.QUI_LayoutMode._elements["remindersCallout"] and hNS.QUI_LayoutMode._elements["remindersCallout"]._isRealCallout),
                r12RealOnOpenCalls))
        -- Also verify hydrated Layout Mode EnforceGameplayVisibility(true) re-applies hide on a re-shown frame!
        local hDmFrame = makeFakeFrame()
        hDmFrame:Show()
        local hDmHideCount = 0
        hProfile.layoutMode.hiddenHandles.r12HydDm = true
        hNS.QUI_LayoutMode:RegisterElement({
            key = "r12HydDm",
            label = "Hyd DM",
            group = "Display",
            order = 60,
            isEnabled = function() return true end,
            setGameplayHidden = function(hide)
                if hide then hDmHideCount = hDmHideCount + 1; hDmFrame:Hide() else hDmFrame:Show() end
            end,
        })
        hNS.QUI_LayoutMode:EnforceGameplayVisibility()
        hDmFrame:Show()
        hNS.QUI_LayoutMode:EnforceGameplayVisibility(true)
        check("S6 (R12): hydrated EnforceGameplayVisibility(true) re-hides re-shown element",
            hDmFrame:IsShown() == false and hDmHideCount == 2,
            ("shown=%s count=%d"):format(tostring(hDmFrame:IsShown()), hDmHideCount))
        hNS.QUI_LayoutMode:UnregisterElement("r12HydDm")
        hProfile.layoutMode.hiddenHandles.r12HydDm = nil
        _G.QUI_RemindersCallout = nil

        _G.QUI_Crosshair = savedCrosshair
        _G.ObjectiveTrackerFrame = savedObj
    end

    for k, v in pairs(saved) do _G[k] = v end
end

-- =========================================================================
-- Suite 7: Alts Lazy Loading (alts.lua + alts_trigger.lua -> QUI_Options)
-- =========================================================================
do
    local saved = {
        QUI = _G.QUI,
        InCombatLockdown = _G.InCombatLockdown,
        SlashCmdList = _G.SlashCmdList,
        SLASH_QUIALTS1 = _G.SLASH_QUIALTS1,
        SLASH_QUIALTS2 = _G.SLASH_QUIALTS2,
        QUI_OpenAltsRoster = _G.QUI_OpenAltsRoster,
        QUI_RefreshAlts = _G.QUI_RefreshAlts,
        print = _G.print,
    }

    local inCombat = false
    local ensureCalls = 0
    local toggleCalls = 0
    local prints = {}

    _G.print = function(...) prints[#prints + 1] = table.concat({ ... }, " ") end
    _G.InCombatLockdown = function() return inCombat end
    _G.SlashCmdList = {}

    local profile = { alts = { enabled = true } }
    local mainNS = {
        L = setmetatable({}, { __index = function(_, k) return k end }),
        Helpers = {
            CreateDBGetter = function(key)
                return function() return profile[key] end
            end,
        },
        Registry = { Register = function() end },
        WhenLoggedIn = function(fn) fn() end,
    }

    _G.QUI = {
        _ns = mainNS,
        db = { profile = profile },
        EnsureOptionsLoaded = function()
            ensureCalls = ensureCalls + 1
            local optNS = {}
            assert(loadfile("QUI_Options/bootstrap.lua"))("QUI_Options", optNS)
            assert(loadfile("modules/alts/roster_data.lua"))("QUI_Options", optNS)
            assert(loadfile("modules/alts/views/shared.lua"))("QUI_Options", optNS)
            optNS.Alts.Window = {
                Toggle = function() toggleCalls = toggleCalls + 1 end,
                IsShown = function() return false end,
                Hide = function() end,
            }
            return true
        end,
    }

    assert(loadfile("core/ns_export_guard.lua"))("QUI", mainNS)
    assert(loadfile("modules/alts/alts.lua"))("QUI", mainNS)
    assert(loadfile("modules/alts/alts_trigger.lua"))("QUI", mainNS)

    check("S7: alts.lua + alts_trigger.lua load without views (Window == nil)",
        mainNS.Alts ~= nil and mainNS.Alts.IsEnabled() == true and mainNS.Alts.Window == nil)
    check("S7: /quialts and /alts slash commands registered eagerly",
        _G.SLASH_QUIALTS1 == "/quialts" and _G.SLASH_QUIALTS2 == "/alts"
        and type(_G.SlashCmdList["QUIALTS"]) == "function")

    -- Disabled in profile -> does not load QUI_Options
    profile.alts.enabled = false
    _G.QUI_OpenAltsRoster()
    check("S7: disabled alts skips EnsureOptionsLoaded", ensureCalls == 0 and toggleCalls == 0)

    -- Enabled, but in combat while unloaded -> blocks EnsureOptionsLoaded
    profile.alts.enabled = true
    inCombat = true
    _G.QUI_OpenAltsRoster()
    check("S7: combat blocks EnsureOptionsLoaded when Alts views unloaded",
        ensureCalls == 0 and toggleCalls == 0)

    -- Enabled + OOC -> loads QUI_Options, loads roster_data + views with 0 collisions, toggles window!
    inCombat = false
    _G.SlashCmdList["QUIALTS"]()
    check("S7: /quialts OOC calls EnsureOptionsLoaded once and opens window",
        ensureCalls == 1 and toggleCalls == 1 and mainNS.Alts.RosterData ~= nil)
    check("S7: ZERO ns_export_guard collisions when loading Alts views via QUI_Options proxy",
        #mainNS._NsExportCollisionLog == 0,
        #mainNS._NsExportCollisionLog > 0 and mainNS._NsExportCollisionLog[1].key or "0")

    -- Second open skips EnsureOptionsLoaded (Window already loaded)
    _G.QUI_OpenAltsRoster()
    check("S7: second open toggles directly without re-calling EnsureOptionsLoaded",
        ensureCalls == 1 and toggleCalls == 2)

    -- Combat MUST still block opening Alts roster even AFTER hydration!
    inCombat = true
    _G.QUI_OpenAltsRoster()
    check("S7: combat blocks QUI_OpenAltsRoster even after Alts views are hydrated",
        toggleCalls == 2)

    for k, v in pairs(saved) do _G[k] = v end
end

-- =========================================================================
-- Suite 8: Hygiene, Ratchet Invariants & Sell-Junk Fallback Parity
-- =========================================================================
do
    local stubSrc = readAll("modules/layout/layoutmode_stub.lua")
    local lmSrc = readAll("modules/layout/layoutmode.lua")
    local barePcalls = 0
    for _ in stubSrc:gmatch("%f[%w_]pcall%s*%(") do barePcalls = barePcalls + 1 end
    check("S8: layoutmode_stub.lua has 0 bare pcall( sites", barePcalls == 0, barePcalls)

    local loaderSrc = readAll("core/addon_loader.lua")
    local loaderPcalls = 0
    for _ in loaderSrc:gmatch("%f[%w_]pcall%s*%(") do loaderPcalls = loaderPcalls + 1 end
    check("S8: core/addon_loader.lua has 0 bare pcall( sites", loaderPcalls == 0, loaderPcalls)

    local globalNames = {}
    for line in stubSrc:gmatch("[^\n]+") do
        local name = line:match("_G%.(QUI_[%w_]+)%s*=[^=]")
        if name then globalNames[name] = true end
    end
    local globalCount = 0
    for _ in pairs(globalNames) do globalCount = globalCount + 1 end
    check("S8: layoutmode_stub.lua assigns ONLY the 3 required public LayoutMode entry globals",
        globalCount == 3
        and globalNames["QUI_ToggleLayoutMode"] == true
        and globalNames["QUI_OpenLayoutMode"] == true
        and globalNames["QUI_IsLayoutModeActive"] == true,
        globalCount)
    check("S8: neither stub nor layoutmode.lua writes custom fields onto BonusRollFrame",
        not stubSrc:find("bonusRollFrame%._", 1, false)
        and not stubSrc:find("BonusRollFrame%._", 1, false)
        and not lmSrc:find("_QUI_AnchorHooked", 1, true))

    local qolSrc = readAll("modules/qol/qol.lua")
    check("S8: qol.lua sell-junk fallback uses shared Helpers.IsJunkItem predicate when QUI_Bags is deferred",
        qolSrc:find("Helpers.IsJunkItem(info, bag, exclusions)", 1, true) ~= nil)
end

-- =========================================================================
-- Helpers: real core/utils.lua, and Blizzard's real SecureStateDriverManager
-- =========================================================================
local function loadRealHelpers()
    local savedLibStub = _G.LibStub
    _G.LibStub = function() return nil end
    local utilsNS = { L = setmetatable({}, { __index = function(_, k) return k end }) }
    assert(loadfile("core/utils.lua"))("QUI", utilsNS)
    _G.LibStub = savedLibStub
    return utilsNS.Helpers
end

local function loadRealStateDriverManager()
    local api = setmetatable({
        strmatch = string.match,
        table = { wipe = function(t) for k in pairs(t) do t[k] = nil end return t end },
        UnitExists = function() return false end,
        UnitIsVisible = function() return false end,
        SecureCmdOptionParse = function(cond)
            assert(cond == "[combat] hide; ignore", "unexpected visibility driver: " .. tostring(cond))
            return _G.InCombatLockdown() and "hide" or "ignore"
        end,
        CreateFrame = function()
            local mgr = { attrs = {}, scripts = {} }
            function mgr:SetScript(name, fn) self.scripts[name] = fn end
            function mgr:GetAttribute(name) return self.attrs[name] end
            -- SecureFrameTemplate: insecure code cannot touch its attributes during lockdown.
            function mgr:SetAttribute(name, value)
                assert(not _G.InCombatLockdown(), "blocked combat SecureStateDriverManager:SetAttribute()")
                self.attrs[name] = value
                self.scripts.OnAttributeChanged(self, name, value)
            end
            function mgr.RegisterEvent() end
            function mgr.Show() end
            function mgr.Hide() end
            return mgr
        end,
    }, { __index = _G })
    local chunk = assert(_G.loadfile(
        "tests/framexml/Interface/AddOns/Blizzard_RestrictedAddOnEnvironment/SecureStateDriver.lua"))
    setfenv(chunk, api)()
    local mgr = api.SecureStateDriverManager
    local traversal
    for i = 1, 20 do
        local name, value = debug.getupvalue(mgr.scripts.OnUpdate, i)
        if name == "secureAttributeDrivers" then traversal = value end
    end
    local running = false
    return {
        api = api,
        traversal = assert(traversal, "real driver manager traversal table"),
        running = function() return running end,
        tick = function()
            running = true
            mgr.scripts.OnUpdate(mgr, 1)
            running = false
        end,
        count = function()
            local n = 0
            for _ in pairs(traversal) do n = n + 1 end
            return n
        end,
    }
end

-- =========================================================================
-- Suite 9: Round 3 Regressions (3+ Queue Drain, Junk Exclusions Parity,
--          ObjectiveTracker Hydration, DM Slash Profile Gate, Combat Master
--          Switch, Spell Reminders Combat Placeholder Recovery)
-- =========================================================================
do
    -- 9a. Deferred queue with 3+ addons (DM, Bags, Reminders) drains ALL 3 without nil-hole truncation
    do
        local saved = {
            C_AddOns = _G.C_AddOns,
            C_Timer = _G.C_Timer,
            CreateFrame = _G.CreateFrame,
            InCombatLockdown = _G.InCombatLockdown,
            QUI = _G.QUI,
            SlashCmdList = _G.SlashCmdList,
            SLASH_QUIBAGS1 = _G.SLASH_QUIBAGS1,
            SLASH_QUI_DM_RESET1 = _G.SLASH_QUI_DM_RESET1,
            SLASH_QUI_DM_PERF1 = _G.SLASH_QUI_DM_PERF1,
        }
        local loaded = {}
        local enabled = {
            QUI_DamageMeter = true,
            QUI_Bags = true,
            QUI_Reminders = true,
            QUI_UnderlightAnglerHelper = true,
        }
        local loadOrder = {}
        local timers = {}
        local regenFrames = {}
        local inCombat = true

        _G.InCombatLockdown = function() return inCombat end
        _G.SlashCmdList = {}
        _G.C_Timer = {
            After = function(_, fn) timers[#timers + 1] = fn end,
        }
        _G.CreateFrame = function()
            local f = { events = {}, scripts = {} }
            function f:RegisterEvent(ev) self.events[ev] = true end
            function f:UnregisterEvent(ev) self.events[ev] = nil end
            function f:SetScript(name, fn) self.scripts[name] = fn end
            regenFrames[#regenFrames + 1] = f
            return f
        end
        _G.C_AddOns = {
            DoesAddOnExist = function(folder) return enabled[folder] ~= nil end,
            IsAddOnLoaded = function(folder) return loaded[folder] == true end,
            GetAddOnEnableState = function(folder) return enabled[folder] and 2 or 0 end,
            EnableAddOn = function(folder) enabled[folder] = true end,
            DisableAddOn = function(folder) enabled[folder] = false end,
            SaveAddOns = function() end,
            LoadAddOn = function(folder)
                loaded[folder] = true
                loadOrder[#loadOrder + 1] = folder
                return true
            end,
        }

        local profile = {
            damageMeter = { native = { enabled = true } },
            bags = { enabled = true },
            reminders = { enabled = true },
            spellReminders = { enabled = true },
        }
        _G.QUI = { db = { profile = profile } }
        local loginCbs = {}
        local ns3 = {
            L = setmetatable({}, { __index = function(_, k) return k end }),
            Addon = { db = { profile = profile } },
            WhenLoggedIn = function(fn) loginCbs[#loginCbs + 1] = fn end,
            RunAfterFirstFrame = function(fn) fn() end,
        }
        assert(loadfile("core/addon_manifest.lua"))("QUI", ns3)
        assert(loadfile("core/addon_loader.lua"))("QUI", ns3)
        for _, fn in ipairs(loginCbs) do fn() end

        -- Queue all 3 profile-enabled LoD addons during combat
        ns3.AddonLoader:LoadEnabledLODModulesEager()
        check("S9a: combat eager load defers all 3 addons without loading in combat",
            #loadOrder == 0)

        -- Exit combat and fire PLAYER_REGEN_ENABLED + drain timers
        inCombat = false
        for _, rf in ipairs(regenFrames) do
            if rf.events.PLAYER_REGEN_ENABLED and rf.scripts.OnEvent then
                rf.scripts.OnEvent(rf, "PLAYER_REGEN_ENABLED")
            end
        end
        laterFrames()
        local guard = 0
        while #timers > 0 and guard < 20 do
            guard = guard + 1
            local batch = timers
            timers = {}
            for i = 1, #batch do batch[i]() end
        end
        check("S9a: draining 3 queued LoD addons loads ALL 3 (including 3rd QUI_Reminders)",
            loaded.QUI_DamageMeter == true and loaded.QUI_Bags == true and loaded.QUI_Reminders == true,
            table.concat(loadOrder, ","))

        -- 9d. /quidmreset and /quidmperf must NOT load QUI_DamageMeter when native.enabled == false!
        loaded.QUI_DamageMeter = false
        profile.damageMeter.native.enabled = false
        _G.SlashCmdList["QUI_DM_RESET"]("")
        _G.SlashCmdList["QUI_DM_PERF"]("on")
        check("S9d: /quidmreset and /quidmperf do NOT load profile-disabled QUI_DamageMeter",
            loaded.QUI_DamageMeter == false)

        -- 9e. Real module_addons_content.lua master switch for QUI_DamageMeter during combat loads after regen!
        local registeredMods = {}
        ns3.Settings = {
            Registry = {
                RegisterFeature = function(_, feat) registeredMods[feat.id] = feat end,
            },
            Schema = {
                Feature = function(t) return t end,
            },
        }
        assert(loadfile("core/settings/content/module_addons_content.lua"))("QUI", ns3)
        local dmModFeat = registeredMods["moduleAddon_QUI_DamageMeter"]
        check("S9e: real module_addons_content registered moduleAddon_QUI_DamageMeter",
            dmModFeat ~= nil and dmModFeat.moduleEntry ~= nil and type(dmModFeat.moduleEntry.setEnabled) == "function")
        enabled.QUI_DamageMeter = false
        loaded.QUI_DamageMeter = false
        profile.damageMeter.native.enabled = false
        inCombat = true
        dmModFeat.moduleEntry.setEnabled(true, { suppressReloadPrompt = true })
        check("S9e: Modules switch in combat enables addon + profile flag without loading immediately",
            enabled.QUI_DamageMeter == true and profile.damageMeter.native.enabled == true and loaded.QUI_DamageMeter == false)
        inCombat = false
        for _, rf in ipairs(regenFrames) do
            if rf.events.PLAYER_REGEN_ENABLED and rf.scripts.OnEvent then
                rf.scripts.OnEvent(rf, "PLAYER_REGEN_ENABLED")
            end
        end
        laterFrames()
        guard = 0
        while #timers > 0 and guard < 20 do
            guard = guard + 1
            local batch = timers
            timers = {}
            for i = 1, #batch do batch[i]() end
        end
        check("S9e: combat-enabled QUI_DamageMeter via Modules switch loads automatically after regen",
            loaded.QUI_DamageMeter == true)

        for k, v in pairs(saved) do _G[k] = v end
    end

    -- 9b. Vendor auto-sell honors item exclusions and Blizzard bag exclusion flags when QUI_Bags is unloaded
    do
        local saved = {
            C_Container = _G.C_Container,
            Enum = _G.Enum,
        }
        local backpackExcluded = true
        local excludedBag2 = true
        _G.Enum = {
            ItemQuality = { Poor = 0, Common = 1 },
            BagSlotFlags = { ExcludeJunkSell = 16 },
        }
        _G.C_Container = {
            GetBackpackSellJunkDisabled = function() return backpackExcluded end,
            GetBagSlotFlag = function(bag, flag)
                return bag == 2 and flag == 16 and excludedBag2
            end,
        }
        local uNS = { Helpers = {}, Addon = {} }
        -- Load shared predicate directly from core/utils.lua
        local utilsSrc = readAll("core/utils.lua")
        local startPos = assert(utilsSrc:find("function Helpers.IsBagExcludedFromJunkSell", 1, true))
        local chunk = assert(loadstring("local Helpers = ...\n" .. utilsSrc:sub(startPos), "@utils_junk"))
        chunk(uNS.Helpers)

        local exclusions = { [1002] = true }
        local items = {
            { bag = 0, info = { itemID = 1001, quality = 0, hasNoValue = false } }, -- excluded backpack
            { bag = 1, info = { itemID = 1002, quality = 0, hasNoValue = false } }, -- excluded itemID
            { bag = 2, info = { itemID = 1003, quality = 0, hasNoValue = false } }, -- excluded bag flag
            { bag = 1, info = { itemID = 1004, quality = 0, hasNoValue = true } },  -- hasNoValue
            { bag = 1, info = { itemID = 1005, quality = 0, hasNoValue = false } }, -- ONLY sellable junk!
        }
        local soldIDs = {}
        for _, it in ipairs(items) do
            if uNS.Helpers.IsJunkItem(it.info, it.bag, exclusions) then
                soldIDs[#soldIDs + 1] = it.info.itemID
            end
        end
        check("S9b: shared Helpers.IsJunkItem honors backpack/bag flags, exclusions, and hasNoValue (sells 1 of 5)",
            #soldIDs == 1 and soldIDs[1] == 1005, table.concat(soldIDs, ","))
        for k, v in pairs(saved) do _G[k] = v end
    end

    -- 9c. ObjectiveTracker hide via layoutmode_stub targets ObjectiveTrackerFrame (never leaves holder at alpha 0)
    do
        local saved = {
            CreateFrame = _G.CreateFrame,
            InCombatLockdown = _G.InCombatLockdown,
            hooksecurefunc = _G.hooksecurefunc,
            BonusRollFrame = _G.BonusRollFrame,
            ObjectiveTrackerFrame = _G.ObjectiveTrackerFrame,
            QUI_ObjectiveTrackerHolder = _G.QUI_ObjectiveTrackerHolder,
            QUI_ToggleLayoutMode = _G.QUI_ToggleLayoutMode,
            QUI_OpenLayoutMode = _G.QUI_OpenLayoutMode,
            QUI_IsLayoutModeActive = _G.QUI_IsLayoutModeActive,
        }
        local function makeF()
            local f = { alpha = 1, mouse = true, shown = true }
            function f:GetAlpha() return self.alpha end
            function f:SetAlpha(a) self.alpha = a end
            function f:IsMouseEnabled() return self.mouse end
            function f:EnableMouse(v) self.mouse = v == true end
            function f:Show() self.shown = true end
            function f:Hide() self.shown = false end
            function f:IsShown() return self.shown end
            function f:RegisterEvent() end
            function f:UnregisterEvent() end
            function f:SetScript() end
            function f:HookScript() end
            return f
        end
        _G.CreateFrame = makeF
        _G.InCombatLockdown = function() return false end
        _G.hooksecurefunc = function() end
        _G.BonusRollFrame = makeF()
        local otFrame = makeF()
        local otHolder = makeF()
        _G.ObjectiveTrackerFrame = otFrame
        _G.QUI_ObjectiveTrackerHolder = otHolder

        local profile = { layoutMode = { hiddenHandles = { objectiveTracker = true } }, frameAnchoring = {} }
        local nsOT = {
            L = setmetatable({}, { __index = function(_, k) return k end }),
            Helpers = { GetCore = function() return { db = { profile = profile } } end },
            RunAfterFirstFrame = function(fn) fn() end,
        }
        assert(loadfile("modules/layout/layoutmode_stub.lua"))("QUI", nsOT)
        nsOT.QUI_LayoutMode:EnforceGameplayVisibility()
        check("S9c: stub hides ObjectiveTrackerFrame (alpha=0, mouse=false) and leaves QUI_ObjectiveTrackerHolder at alpha=1",
            otFrame.alpha == 0 and otFrame.mouse == false and otHolder.alpha == 1 and otHolder.mouse == true)
        profile.layoutMode.hiddenHandles.objectiveTracker = nil
        nsOT.QUI_LayoutMode:EnforceGameplayVisibility()
        check("S9c: unhiding restores ObjectiveTrackerFrame alpha=1 and mouse=true",
            otFrame.alpha == 1 and otFrame.mouse == true and otHolder.alpha == 1)

        for k, v in pairs(saved) do _G[k] = v end
    end

    -- 9f. Spell Reminders AND Defensive Reminders combat placeholders walk nested hosts
    --     (sectionHost -> host -> contentBody), mark _quiDoNotCache=true, queue unconditional
    --     load even with default flags off, and respect wasVisible + tile revisit!
    do
        local saved = {
            QUI = _G.QUI,
            CreateFrame = _G.CreateFrame,
            InCombatLockdown = _G.InCombatLockdown,
            C_Timer = _G.C_Timer,
            C_AddOns = _G.C_AddOns,
            UnitGUID = _G.UnitGUID,
            SlashCmdList = _G.SlashCmdList,
            UnitClass = _G.UnitClass,
            GetSpecialization = _G.GetSpecialization,
            GetSpecializationInfo = _G.GetSpecializationInfo,
            C_Spell = _G.C_Spell,
        }
        local inCombat = true
        local loaded = {}
        local timers = {}
        local regenFrames = {}
        local intros = {}
        local customPlacements = 0
        -- Default profile flags OFF (matches fresh install!)
        local profile = { reminders = { enabled = false }, spellReminders = { enabled = false, reminders = {} } }
        local function mkFrame(parent)
            local f = { _events = {}, _scripts = {}, _shown = true, _parent = parent }
            return setmetatable(f, {
                __index = function(_, k)
                    if k == "CreateFontString" or k == "CreateTexture" then return function() return mkFrame(f) end
                    elseif k == "GetParent" then return function(self) return rawget(self, "_parent") end
                    elseif k == "RegisterEvent" then return function(self, ev) self._events[ev] = true end
                    elseif k == "UnregisterEvent" then return function(self, ev) self._events[ev] = nil end
                    elseif k == "SetScript" then return function(self, s, fn) self._scripts[s] = fn end
                    elseif k == "Show" then return function(self) self._shown = true end
                    elseif k == "Hide" then return function(self) self._shown = false end
                    elseif k == "IsVisible" or k == "IsShown" then return function(self) return self._shown end
                    elseif k == "GetHeight" then return function() return 40 end
                    elseif k == "GetWidth" then return function() return 300 end
                    end
                    return function() end
                end,
            })
        end
        local nsF
        _G.InCombatLockdown = function() return inCombat end
        _G.UnitGUID = function() return nil end
        _G.UnitClass = function() return "Warrior", "WARRIOR", 1 end
        _G.GetSpecialization = function() return 1 end
        _G.GetSpecializationInfo = function() return 71, "Arms" end
        _G.C_Spell = { GetSpellInfo = function() return nil end }
        _G.SlashCmdList = {}
        _G.CreateFrame = function(_, _, parent)
            local f = mkFrame(parent)
            regenFrames[#regenFrames + 1] = f
            return f
        end
        _G.C_Timer = { After = function(_, fn) timers[#timers + 1] = fn end }
        local defRefreshCount, spellRefreshCount = 0, 0
        _G.C_AddOns = {
            DoesAddOnExist = function() return true end,
            GetAddOnEnableState = function() return 2 end,
            IsAddOnLoaded = function(n) return loaded[n] == true end,
            LoadAddOn = function(n)
                loaded[n] = true
                if n == "QUI_Reminders" then
                    nsF.SpellReminders = {
                        Refresh = function() spellRefreshCount = spellRefreshCount + 1 end,
                        Store = function() return profile.spellReminders end,
                        Get = function() return nil end,
                        SyncLayoutSettings = function() end,
                        List = function() return {} end,
                        Enabled = function() return true end,
                    }
                    nsF.Reminders = {
                        Refresh = function() defRefreshCount = defRefreshCount + 1 end,
                        MarkAbilitiesDirty = function() end,
                    }
                end
                return true
            end,
        }
        _G.QUI = {
            GUI = setmetatable({ Colors = { text = { 1, 1, 1 }, textMuted = { 0.6, 0.6, 0.6 }, accent = { 0.3, 0.6, 1 } },
                _searchContext = {}, SetSearchContext = function() end, SetSearchSection = function() end },
                { __index = function() return function() return mkFrame() end end }),
            db = { profile = profile },
        }
        local reg9f = {}
        nsF = {
            L = setmetatable({}, { __index = function(_, k) return k end }),
            Helpers = { GetModuleDB = function(k) return profile[k] end, ApplyFontWithFallback = function() end },
            QUI_Options = setmetatable({ PADDING = 15, GetDB = function() return profile end },
                { __index = function() return function() return mkFrame() end end }),
            QUI_SettingsLayoutShared = {
                MakeLayout = function(content)
                    return {
                        content = content,
                        intro = function(t) intros[#intros + 1] = t end,
                        placeCustom = function() customPlacements = customPlacements + 1 end,
                        headerAt = function() end,
                        sectionAt = function() return { frame = mkFrame(content), AddRow = function() end } end,
                        closeSection = function() end,
                        getY = function() return 0 end,
                        finish = function() return 100 end,
                    }
                end,
            },
            Settings = {
                Registry = {
                    RegisterFeature = function(_, feat) reg9f[feat.id] = feat end,
                    GetFeature = function(_, id) return reg9f[id] end,
                },
                Schema = { Feature = function(t) return t end, Section = function(t) return t end },
                RenderAdapters = { RenderLayoutRoute = function() return 80 end },
                Util = { ShallowCopy = function(t) return t or {} end },
            },
            WhenLoggedIn = function() end,
            RunAfterFirstFrame = function() end,
        }
        assert(loadfile("core/addon_manifest.lua"))("QUI", nsF)
        assert(loadfile("core/addon_loader.lua"))("QUI", nsF)
        assert(loadfile("QUI_Reminders/spell_reminders/settings/spell_reminders.lua"))("QUI_Options", nsF)
        assert(loadfile("QUI_Reminders/reminders/settings/reminders_content.lua"))("QUI_Options", nsF)

        -- Mirror the REAL 2-level Options frame hierarchy: contentBody -> host (shared.lua:1402) -> sectionHost (schema.lua:339)
        local spellInvCalls, defInvCalls = 0, 0
        local spellContentBody = mkFrame(nil)
        local spellHost = mkFrame(spellContentBody)
        local spellSectionHost = mkFrame(spellHost)
        spellContentBody._quiInvalidateSubPage = function(rebuildIfActive)
            if rebuildIfActive then
                spellInvCalls = spellInvCalls + 1
                local freshBody = mkFrame(nil)
                nsF.SpellReminderOptions.Build(mkFrame(mkFrame(freshBody)))
            end
        end

        local defContentBody = mkFrame(nil)
        local defHost = mkFrame(defContentBody)
        local defSectionHost = mkFrame(defHost)
        defContentBody._quiInvalidateSubPage = function(rebuildIfActive)
            if rebuildIfActive then
                defInvCalls = defInvCalls + 1
            end
        end

        nsF.SpellReminderOptions.Build(spellSectionHost)
        check("S9f: Spell Reminders walks nested sectionHost->host->contentBody and marks _quiDoNotCache & _quiCombatPendingSubPage on contentBody",
            rawget(spellContentBody, "_quiDoNotCache") == true
            and rawget(spellContentBody, "_quiCombatPendingSubPage") == true
            and rawget(spellSectionHost, "_quiDoNotCache") == nil
            and intros[1] == "Unavailable during combat." and customPlacements == 0)
        local customBeforeDef = customPlacements
        nsF.QUI_RemindersOptions.BuildRemindersContent(defSectionHost)
        check("S9f: Defensive Reminders walks nested sectionHost->host->contentBody and marks _quiDoNotCache & _quiCombatPendingSubPage on contentBody",
            rawget(defContentBody, "_quiDoNotCache") == true
            and rawget(defContentBody, "_quiCombatPendingSubPage") == true
            and rawget(defSectionHost, "_quiDoNotCache") == nil)
        customPlacements = customBeforeDef

        -- Exit combat WITH default profile flags still OFF -> unconditional demand load MUST still load & rebuild!
        inCombat = false
        for _, rf in ipairs(regenFrames) do
            if rf._events.PLAYER_REGEN_ENABLED and rf._scripts.OnEvent then
                rf._scripts.OnEvent(rf, "PLAYER_REGEN_ENABLED")
            end
        end
        laterFrames()
        local guard = 0
        while #timers > 0 and guard < 20 do
            guard = guard + 1
            local batch = timers
            timers = {}
            for i = 1, #batch do batch[i]() end
        end
        check("S9f: deferred QUI_Reminders load (with default flags off) invalidates BOTH nested hosts and builds live editor",
            loaded.QUI_Reminders == true and spellInvCalls == 1 and defInvCalls == 1 and customPlacements >= 1,
            ("loaded=%s spellInv=%d defInv=%d custom=%d"):format(
                tostring(loaded.QUI_Reminders), spellInvCalls, defInvCalls, customPlacements))

        local fwSrc = readAll("QUI_Options/framework.lua")
        check("S9f: framework.lua uses explicit == true checks on _quiDoNotCache and _quiUncachedSubPage",
            fwSrc:find("contentBody._quiDoNotCache == true", 1, true) ~= nil
            and fwSrc:find("activeSub._quiUncachedSubPage == true", 1, true) ~= nil
            and fwSrc:find("sub._quiUncachedSubPage == true", 1, true) ~= nil)

        -- R6: Real feature apply() handlers load QUI_Reminders when toggled via Settings search (OOC & combat)
        local defFeat = reg9f["remindersPage"]
        local spellFeat = reg9f["spellRemindersPage"]
        check("S9f: remindersPage and spellRemindersPage both register feature apply() handlers",
            defFeat and type(defFeat.apply) == "function" and spellFeat and type(spellFeat.apply) == "function")
        local function resetRemindersModule()
            loaded.QUI_Reminders = false
            nsF.Reminders = nil
            nsF.SpellReminders = nil
            profile.reminders.enabled = false
            profile.spellReminders.enabled = false
            defRefreshCount, spellRefreshCount = 0, 0
            timers = {}
        end
        local function drainRegen9f()
            inCombat = false
            for _, rf in ipairs(regenFrames) do
                if rf._events.PLAYER_REGEN_ENABLED and rf._scripts.OnEvent then
                    rf._scripts.OnEvent(rf, "PLAYER_REGEN_ENABLED")
                end
            end
            laterFrames()
            local g = 0
            while #timers > 0 and g < 20 do
                g = g + 1
                local batch = timers
                timers = {}
                for i = 1, #batch do batch[i]() end
            end
        end
        -- Disabled flags do NOT load QUI_Reminders
        resetRemindersModule()
        inCombat = false
        defFeat.apply()
        spellFeat.apply()
        check("S9f: feature apply() with both flags false does not load QUI_Reminders",
            loaded.QUI_Reminders == false)
        -- Defensive Reminders enabled via search OOC -> loads & refreshes immediately
        profile.reminders.enabled = true
        defFeat.apply()
        check("S9f: remindersPage apply() OOC loads QUI_Reminders and refreshes immediately",
            loaded.QUI_Reminders == true and defRefreshCount >= 1)
        -- Spell Reminders enabled via search OOC -> loads & refreshes immediately
        resetRemindersModule()
        inCombat = false
        profile.spellReminders.enabled = true
        spellFeat.apply()
        check("S9f: spellRemindersPage apply() OOC loads QUI_Reminders and refreshes immediately",
            loaded.QUI_Reminders == true and spellRefreshCount >= 1)
        -- Defensive Reminders enabled via search in combat -> defers & loads/refreshes after regen
        resetRemindersModule()
        inCombat = true
        profile.reminders.enabled = true
        defFeat.apply()
        local defNotLoadedInCombat = loaded.QUI_Reminders == false
        drainRegen9f()
        check("S9f: remindersPage apply() in combat defers then loads and refreshes after regen",
            defNotLoadedInCombat and loaded.QUI_Reminders == true and defRefreshCount >= 1)
        -- Spell Reminders enabled via search in combat -> defers & loads/refreshes after regen
        resetRemindersModule()
        inCombat = true
        profile.spellReminders.enabled = true
        spellFeat.apply()
        local spellNotLoadedInCombat = loaded.QUI_Reminders == false
        drainRegen9f()
        check("S9f: spellRemindersPage apply() in combat defers then loads and refreshes after regen",
            spellNotLoadedInCombat and loaded.QUI_Reminders == true and spellRefreshCount >= 1)

        -- R7 (Astra R6 P2): Enabling via search in combat, then disabling before combat ends
        -- MUST NOT load QUI_Reminders at regen (profile-gated activation, not unconditional!)
        resetRemindersModule()
        inCombat = true
        profile.reminders.enabled = true
        defFeat.apply()
        profile.reminders.enabled = false
        defFeat.apply()
        drainRegen9f()
        check("S9f: cancelled combat enable of Defensive Reminders does NOT load QUI_Reminders at regen",
            loaded.QUI_Reminders == false and defRefreshCount == 0)

        resetRemindersModule()
        inCombat = true
        profile.spellReminders.enabled = true
        spellFeat.apply()
        profile.spellReminders.enabled = false
        spellFeat.apply()
        drainRegen9f()
        check("S9f: cancelled combat enable of Spell Reminders does NOT load QUI_Reminders at regen",
            loaded.QUI_Reminders == false and spellRefreshCount == 0)

        -- R7 (Astra R6 P3): Repeated combat edits (21 apply calls) deduplicate to 1 deferred refresh!
        resetRemindersModule()
        inCombat = true
        profile.reminders.enabled = true
        for _ = 1, 21 do
            defFeat.apply()
        end
        drainRegen9f()
        check("S9f: 21 repeated combat edits of Defensive Reminders run only 1 deferred refresh at regen",
            loaded.QUI_Reminders == true and defRefreshCount == 1,
            ("loaded=%s refreshes=%d"):format(tostring(loaded.QUI_Reminders), defRefreshCount))

        resetRemindersModule()
        inCombat = true
        profile.spellReminders.enabled = true
        for _ = 1, 21 do
            spellFeat.apply()
        end
        drainRegen9f()
        check("S9f: 21 repeated combat edits of Spell Reminders run only 1 deferred refresh at regen",
            loaded.QUI_Reminders == true and spellRefreshCount == 1,
            ("loaded=%s refreshes=%d"):format(tostring(loaded.QUI_Reminders), spellRefreshCount))

        -- R8 (Opus R7 M9 / M10 / M16): gated apply -> flag off -> individual editor Build upgrades to unconditional!
        resetRemindersModule()
        inCombat = true
        profile.reminders.enabled = true
        defFeat.apply()
        profile.reminders.enabled = false
        defFeat.apply()
        local defUpInv = 0
        local defUpBody = mkFrame(nil)
        defUpBody._quiInvalidateSubPage = function(r) if r then defUpInv = defUpInv + 1 end end
        nsF.QUI_RemindersOptions.BuildRemindersContent(mkFrame(mkFrame(defUpBody)))
        drainRegen9f()
        check("S9f: gated apply -> flag off -> Defensive Reminders Build upgrades load and invalidates at regen (M9/M16)",
            loaded.QUI_Reminders == true and defUpInv == 1,
            ("loaded=%s inv=%d"):format(tostring(loaded.QUI_Reminders), defUpInv))

        resetRemindersModule()
        inCombat = true
        profile.spellReminders.enabled = true
        spellFeat.apply()
        profile.spellReminders.enabled = false
        spellFeat.apply()
        local spellUpInv = 0
        local spellUpBody = mkFrame(nil)
        spellUpBody._quiInvalidateSubPage = function(r) if r then spellUpInv = spellUpInv + 1 end end
        nsF.SpellReminderOptions.Build(mkFrame(mkFrame(spellUpBody)))
        drainRegen9f()
        check("S9f: gated apply -> flag off -> Spell Reminders Build upgrades load and invalidates at regen (M10/M16)",
            loaded.QUI_Reminders == true and spellUpInv == 1,
            ("loaded=%s inv=%d"):format(tostring(loaded.QUI_Reminders), spellUpInv))

        for k, v in pairs(saved) do _G[k] = v end
    end

    -- 9g. Real modules/qol/qol.lua OnMerchantShow behavioral test with ns.Bags == nil
    do
        local soldSlots = {}
        local qolFrames = {}
        local qolProfile = {
            general = { sellJunk = true, autoRepair = "off" },
            bags = { behavior = { junk = { exclusions = { [2002] = true } } } },
        }
        local bagItems = {
            [0] = { { itemID = 2001, quality = 0, hasNoValue = false } }, -- backpack excluded via Blizzard flag
            [1] = {
                { itemID = 2002, quality = 0, hasNoValue = false },       -- excluded by itemID
                { itemID = 2004, quality = 0, hasNoValue = true },        -- hasNoValue
                { itemID = 2005, quality = 0, hasNoValue = false },       -- ONLY sellable item!
                { itemID = 2006, quality = 1, hasNoValue = false },       -- common quality
            },
            [2] = { { itemID = 2003, quality = 0, hasNoValue = false } }, -- bag 2 excluded via BagSlotFlags
        }
        local qolEnv = setmetatable({
            CreateFrame = function()
                local f = { _events = {}, _scripts = {} }
                function f:RegisterEvent(ev) self._events[ev] = true end
                function f:RegisterUnitEvent(ev) self._events[ev] = true end
                function f:UnregisterEvent(ev) self._events[ev] = nil end
                function f:UnregisterAllEvents() self._events = {} end
                function f:SetScript(s, fn) self._scripts[s] = fn end
                qolFrames[#qolFrames + 1] = f
                return f
            end,
            C_AddOns = { IsAddOnLoaded = function() return false end },
            C_Timer = { After = function() end },
            Enum = {
                ItemQuality = { Poor = 0, Common = 1 },
                BagSlotFlags = { ExcludeJunkSell = 16 },
            },
            C_Container = {
                GetContainerNumSlots = function(b) return bagItems[b] and #bagItems[b] or 0 end,
                GetContainerItemInfo = function(b, s) return bagItems[b] and bagItems[b][s] or nil end,
                GetBackpackSellJunkDisabled = function() return true end,
                GetBagSlotFlag = function(b, flag) return b == 2 and flag == 16 end,
                UseContainerItem = function(b, s)
                    local it = bagItems[b] and bagItems[b][s]
                    soldSlots[#soldSlots + 1] = it and it.itemID or -1
                end,
            },
            CanMerchantRepair = function() return false end,
            InCombatLockdown = function() return false end,
            UnitAffectingCombat = function() return false end,
            C_Secrets = { ShouldAurasBeSecret = function() return false end },
            issecretvalue = function() return false end,
            wipe = function(t) for k in pairs(t) do t[k] = nil end end,
            _G = nil,
        }, { __index = _G })
        qolEnv._G = qolEnv
        local qolNS = {
            Helpers = {
                CreateDBGetter = function(key)
                    return function() return qolProfile[key] end
                end,
            },
            Bags = nil, -- QUI_Bags explicitly unloaded!
            Registry = { Register = function() end },
            WhenLoggedIn = function() end,
        }
        -- Load real Helpers.IsJunkItem from core/utils.lua into qolEnv
        local utilsSrc = readAll("core/utils.lua")
        local startPos = assert(utilsSrc:find("function Helpers.IsBagExcludedFromJunkSell", 1, true))
        local helperChunk = assert(loadstring("local Helpers = ...\n" .. utilsSrc:sub(startPos), "@utils_qol"))
        setfenv(helperChunk, qolEnv)
        helperChunk(qolNS.Helpers)

        local qolChunk = assert(_G.loadfile("modules/qol/qol.lua"))
        setfenv(qolChunk, qolEnv)
        qolChunk("QUI", qolNS)

        local merchantFrame
        for _, f in ipairs(qolFrames) do
            if f._events.MERCHANT_SHOW then merchantFrame = f; break end
        end
        assert(merchantFrame and merchantFrame._scripts.OnEvent, "qol.lua must register MERCHANT_SHOW")
        merchantFrame._scripts.OnEvent(merchantFrame, "MERCHANT_SHOW")
        check("S9g: real qol.lua OnMerchantShow with ns.Bags==nil sells ONLY eligible poor item (honors exclusions & bag flags)",
            #soldSlots == 1 and soldSlots[1] == 2005, table.concat(soldSlots, ","))
    end

    -- 9h + 9i + 9j: Mid-drain 4th enqueue, regen double-drain guard, combat-deferred
    --               hiddenHandles.remindersCallout enforcement, and SetModuleAddonEnabled
    --               in combat for QUI_Reminders (default flags off) & QUI_UnderlightAnglerHelper!
    do
        local saved = {
            C_AddOns = _G.C_AddOns,
            C_Timer = _G.C_Timer,
            CreateFrame = _G.CreateFrame,
            InCombatLockdown = _G.InCombatLockdown,
            QUI = _G.QUI,
            SlashCmdList = _G.SlashCmdList,
            SLASH_QUIANGLER1 = _G.SLASH_QUIANGLER1,
            SLASH_QUIANGLER2 = _G.SLASH_QUIANGLER2,
            SLASH_QUIBAGS1 = _G.SLASH_QUIBAGS1,
            SLASH_QUI_DM_RESET1 = _G.SLASH_QUI_DM_RESET1,
            SLASH_QUI_DM_PERF1 = _G.SLASH_QUI_DM_PERF1,
            hooksecurefunc = _G.hooksecurefunc,
            BonusRollFrame = _G.BonusRollFrame,
            print = _G.print,
        }
        local loaded = {}
        local enabled = {
            QUI_DamageMeter = true,
            QUI_Bags = true,
            QUI_Reminders = true,
            QUI_UnderlightAnglerHelper = false, -- disabled at login!
        }
        local loadOrder = {}
        local timers = {}
        local regenFrames = {}
        local artifactCallbacks = {}
        local prints = {}
        local inCombat = true
        local enqueue4thOnDM = true
        local calloutHiddenApplied = false

        _G.print = function(...) prints[#prints + 1] = table.concat({ ... }, " ") end
        _G.InCombatLockdown = function() return inCombat end
        _G.SlashCmdList = {}
        _G.SLASH_QUIANGLER1 = nil
        _G.SLASH_QUIANGLER2 = nil
        _G.hooksecurefunc = function() end
        _G.BonusRollFrame = { RegisterEvent = function() end, SetScript = function() end }
        _G.C_Timer = {
            After = function(_, fn) timers[#timers + 1] = fn end,
        }
        _G.CreateFrame = function()
            local f = { events = {}, scripts = {} }
            function f:RegisterEvent(ev) self.events[ev] = true end
            function f:UnregisterEvent(ev) self.events[ev] = nil end
            function f:SetScript(name, fn) self.scripts[name] = fn end
            function f:HookScript() end
            function f:Show() end
            function f:Hide() end
            function f:IsShown() return true end
            function f:GetAlpha() return 1 end
            function f:SetAlpha() end
            function f:EnableMouse() end
            regenFrames[#regenFrames + 1] = f
            return f
        end

        local profile = {
            damageMeter = { native = { enabled = true } },
            bags = { enabled = true },
            reminders = { enabled = true },
            spellReminders = { enabled = false },
            layoutMode = { hiddenHandles = { remindersCallout = true } },
            frameAnchoring = {},
        }
        local ns4
        _G.C_AddOns = {
            DoesAddOnExist = function(folder) return enabled[folder] ~= nil end,
            IsAddOnLoaded = function(folder) return loaded[folder] == true end,
            GetAddOnEnableState = function(folder) return enabled[folder] and 2 or 0 end,
            EnableAddOn = function(folder) enabled[folder] = true end,
            DisableAddOn = function(folder) enabled[folder] = false end,
            SaveAddOns = function() end,
            LoadAddOn = function(folder)
                loaded[folder] = true
                loadOrder[#loadOrder + 1] = folder
                if folder == "QUI_DamageMeter" and enqueue4thOnDM then
                    enqueue4thOnDM = false
                    enabled.QUI_UnderlightAnglerHelper = true
                    ns4.AddonLoader:QueueDeferredLoad("QUI_UnderlightAnglerHelper", nil, false)
                elseif folder == "QUI_Reminders" then
                    ns4.QUI_LayoutMode:RegisterElement({
                        key = "remindersCallout",
                        label = "Reminder Callout",
                        isEnabled = function() return true end,
                        setGameplayHidden = function(hide)
                            if hide then calloutHiddenApplied = true end
                        end,
                    })
                end
                return true
            end,
        }
        _G.QUI = { db = { profile = profile } }
        local loginCbs = {}
        ns4 = {
            L = setmetatable({}, { __index = function(_, k) return k end }),
            SafeCall = function(_, fn, ...) return pcall(fn, ...) end,
            Helpers = { GetCore = function() return { db = { profile = profile } } end },
            SkinBase = {
                OnAddOnLoaded = function(addon, fn)
                    artifactCallbacks[addon] = (artifactCallbacks[addon] or 0) + 1
                    return fn
                end,
            },
            WhenLoggedIn = function(fn) loginCbs[#loginCbs + 1] = fn end,
            RunAfterFirstFrame = function(fn) fn() end,
        }
        assert(loadfile("core/addon_manifest.lua"))("QUI", ns4)
        assert(loadfile("modules/layout/layoutmode_stub.lua"))("QUI", ns4)
        assert(loadfile("core/addon_loader.lua"))("QUI", ns4)
        for _, fn in ipairs(loginCbs) do fn() end

        check("S9j: Angler disabled at login does not install /quiangler trigger initially",
            _G.SlashCmdList["QUIANGLER"] == nil and (artifactCallbacks["Blizzard_ArtifactUI"] or 0) == 0)

        -- Queue 3 addons in combat, fire PLAYER_REGEN_ENABLED, then immediately enqueue again on same frame
        ns4.AddonLoader:LoadEnabledLODModulesEager()
        inCombat = false
        for _, rf in ipairs(regenFrames) do
            if rf.events.PLAYER_REGEN_ENABLED and rf.scripts.OnEvent then
                rf.scripts.OnEvent(rf, "PLAYER_REGEN_ENABLED")
            end
        end
        laterFrames()
        local timersAfterRegen = #timers
        ns4.AddonLoader:QueueDeferredLoad("QUI_Bags", nil, false)
        check("S9h: same-frame QueueDeferredLoad after PLAYER_REGEN_ENABLED does NOT double-schedule drain",
            #timers == timersAfterRegen)

        local guard = 0
        while #timers > 0 and guard < 30 do
            guard = guard + 1
            local batch = timers
            timers = {}
            for i = 1, #batch do batch[i]() end
        end
        check("S9h: mid-drain enqueue of 4th LoD addon loads all 4 cleanly",
            loaded.QUI_DamageMeter == true and loaded.QUI_Bags == true
            and loaded.QUI_Reminders == true and loaded.QUI_UnderlightAnglerHelper == true,
            table.concat(loadOrder, ","))
        check("S9i: combat-deferred QUI_Reminders immediately enforces saved hiddenHandles.remindersCallout after regen",
            calloutHiddenApplied == true and ns4.QUI_LayoutMode._gameplayHidden["remindersCallout"] == true)

        -- 9j: Enable QUI_Reminders (with default flags BOTH false!) & QUI_UnderlightAnglerHelper during combat
        loaded.QUI_Reminders = false
        loaded.QUI_UnderlightAnglerHelper = false
        enabled.QUI_Reminders = false
        enabled.QUI_UnderlightAnglerHelper = false
        profile.reminders.enabled = false
        profile.spellReminders.enabled = false
        inCombat = true
        ns4.AddonLoader.SetModuleAddonEnabled("QUI_Reminders", true)
        ns4.AddonLoader.SetModuleAddonEnabled("QUI_UnderlightAnglerHelper", true)
        check("S9j: enabling QUI_UnderlightAnglerHelper installs /quiangler and Blizzard_ArtifactUI triggers",
            type(_G.SlashCmdList["QUIANGLER"]) == "function"
            and (artifactCallbacks["Blizzard_ArtifactUI"] or 0) >= 1)
        inCombat = false
        for _, rf in ipairs(regenFrames) do
            if rf.events.PLAYER_REGEN_ENABLED and rf.scripts.OnEvent then
                rf.scripts.OnEvent(rf, "PLAYER_REGEN_ENABLED")
            end
        end
        laterFrames()
        guard = 0
        while #timers > 0 and guard < 30 do
            guard = guard + 1
            local batch = timers
            timers = {}
            for i = 1, #batch do batch[i]() end
        end
        check("S9j: SetModuleAddonEnabled during combat loads QUI_Reminders (default flags off) and Angler after regen",
            loaded.QUI_Reminders == true and loaded.QUI_UnderlightAnglerHelper == true)

        -- R8 (Astra R7 P2): SetModuleAddonEnabled during combat for legacyFlag profile-gated modules (Bags & DM)
        -- MUST revalidate profile flags at regen if the user switches to a profile where both are disabled!
        loaded.QUI_Bags = false
        loaded.QUI_DamageMeter = false
        enabled.QUI_Bags = false
        enabled.QUI_DamageMeter = false
        profile.bags.enabled = true
        profile.damageMeter.native.enabled = true
        inCombat = true
        ns4.AddonLoader.SetModuleAddonEnabled("QUI_Bags", true)
        ns4.AddonLoader.SetModuleAddonEnabled("QUI_DamageMeter", true)
        -- Switch profile before combat ends so both are disabled
        profile.bags.enabled = false
        profile.damageMeter.native.enabled = false
        inCombat = false
        for _, rf in ipairs(regenFrames) do
            if rf.events.PLAYER_REGEN_ENABLED and rf.scripts.OnEvent then
                rf.scripts.OnEvent(rf, "PLAYER_REGEN_ENABLED")
            end
        end
        laterFrames()
        guard = 0
        while #timers > 0 and guard < 30 do
            guard = guard + 1
            local batch = timers
            timers = {}
            for i = 1, #batch do batch[i]() end
        end
        check("S9j: combat SetModuleAddonEnabled for Bags/DM skips load at regen if profile disabled them",
            loaded.QUI_Bags == false and loaded.QUI_DamageMeter == false)
        -- When profile keeps them enabled, combat SetModuleAddonEnabled loads both at regen
        profile.bags.enabled = true
        profile.damageMeter.native.enabled = true
        inCombat = true
        ns4.AddonLoader.SetModuleAddonEnabled("QUI_Bags", true)
        ns4.AddonLoader.SetModuleAddonEnabled("QUI_DamageMeter", true)
        inCombat = false
        for _, rf in ipairs(regenFrames) do
            if rf.events.PLAYER_REGEN_ENABLED and rf.scripts.OnEvent then
                rf.scripts.OnEvent(rf, "PLAYER_REGEN_ENABLED")
            end
        end
        laterFrames()
        guard = 0
        while #timers > 0 and guard < 30 do
            guard = guard + 1
            local batch = timers
            timers = {}
            for i = 1, #batch do batch[i]() end
        end
        check("S9j: combat SetModuleAddonEnabled for Bags/DM loads both at regen when profile keeps them enabled",
            loaded.QUI_Bags == true and loaded.QUI_DamageMeter == true)

        -- Disabled /quidmreset and /quidmperf print clear notice
        loaded.QUI_DamageMeter = false
        profile.damageMeter.native.enabled = false
        prints = {}
        _G.SlashCmdList["QUI_DM_RESET"]("")
        _G.SlashCmdList["QUI_DM_PERF"]("")
        check("S9j: /quidmreset and /quidmperf print disabled notice and do not load when native disabled",
            loaded.QUI_DamageMeter == false and #prints == 2
                and prints[1]:find("the Damage Meter module is disabled", 1, true) ~= nil and prints[2] == prints[1])

        -- Opus R4 P3: throwing def.isEnabled during stub RegisterElement must NOT escape
        profile.layoutMode.hiddenHandles.throwingElem = true
        local okReg = pcall(function()
            ns4.QUI_LayoutMode:RegisterElement({
                key = "throwingElem",
                label = "Throwing",
                isEnabled = function() error("boom isEnabled") end,
                setGameplayHidden = function() end,
            })
        end)
        check("S9j: throwing def.isEnabled in stub RegisterElement is contained via SafeCall", okReg == true)

        -- R6 (Astra R5 P3): throwing def.getFrame during stub RegisterElement must NOT escape
        profile.layoutMode.hiddenHandles.throwingGetFrame = true
        local okGetFrame = pcall(function()
            ns4.QUI_LayoutMode:RegisterElement({
                key = "throwingGetFrame",
                label = "ThrowingGetFrame",
                getFrame = function() error("boom getFrame") end,
            })
        end)
        check("S9j: throwing def.getFrame in stub RegisterElement is contained via SafeCall",
            okGetFrame == true and ns4.QUI_LayoutMode._gameplayHidden["throwingGetFrame"] == nil)

        -- R7 (Astra R6 Standards + Opus R6 Note #1): failed getFrame during RESTORE preserves _gameplayHidden
        -- until resolver recovers, then restores alpha=1 and clears _gameplayHidden!
        local restoreFail = false
        local restoreTarget = { alpha = 1, mouse = true, GetAlpha = function(s) return s.alpha end,
            SetAlpha = function(s, a) s.alpha = a end, IsMouseEnabled = function(s) return s.mouse end,
            EnableMouse = function(s, v) s.mouse = v == true end }
        profile.layoutMode.hiddenHandles.restoreThrowElem = true
        ns4.QUI_LayoutMode:RegisterElement({
            key = "restoreThrowElem",
            label = "RestoreThrow",
            getFrame = function()
                if restoreFail then error("boom restore getFrame") end
                return restoreTarget
            end,
        })
        assert(ns4.QUI_LayoutMode._gameplayHidden["restoreThrowElem"] == true and restoreTarget.alpha == 0)
        restoreFail = true
        profile.layoutMode.hiddenHandles.restoreThrowElem = nil
        local okRestoreErr = pcall(function() ns4.QUI_LayoutMode:EnforceGameplayVisibility() end)
        local keptHiddenAfterErr = (ns4.QUI_LayoutMode._gameplayHidden["restoreThrowElem"] == true)
            and (restoreTarget.alpha == 0)
        restoreFail = false
        ns4.QUI_LayoutMode:EnforceGameplayVisibility()
        check("S9j: failed getFrame on restore preserves _gameplayHidden until recovery, then restores frame",
            okRestoreErr == true and keptHiddenAfterErr == true
            and ns4.QUI_LayoutMode._gameplayHidden["restoreThrowElem"] == nil
            and restoreTarget.alpha == 1)

        for k, v in pairs(saved) do _G[k] = v end
    end

    -- 9k. Real framework.lua GUI:Show + SelectFeatureTile + RenderSubPageTabs + TeardownSubPageBody
    --     Covers: (a) 1st combat selection builds ONCE (not twice); (b) repeated combat clicks reuse
    --     pending body with zero widget/event accumulation; (c) hide in combat -> regen invalidation
    --     -> GUI:Show() rebuilds non-blank live page; (d) OOC uncached rebuild tears down old widgets/events.
    do
        local fwSrc = readAll("QUI_Options/framework.lua")
        local function extractBlock(startMarker, endMarker)
            local s = assert(fwSrc:find(startMarker, 1, true), "missing " .. startMarker)
            local e = assert(fwSrc:find(endMarker, s, true), "missing " .. endMarker)
            return fwSrc:sub(s, e - 1)
        end

        local inCombat = true
        local allFrames = {}
        local registeredWidgets = {}
        local registeredWidgetCount = 0

        local function mkRealFrame(parent)
            local f = {
                _parent = parent,
                _children = {},
                _regions = {},
                _shown = true,
                _events = {},
                _scripts = {},
            }
            if parent and parent._children then
                parent._children[#parent._children + 1] = f
            end
            allFrames[#allFrames + 1] = f
            function f:GetParent() return rawget(self, "_parent") end
            function f:SetParent(p)
                local old = rawget(self, "_parent")
                if old and old._children then
                    for idx = #old._children, 1, -1 do
                        if old._children[idx] == self then table.remove(old._children, idx) end
                    end
                end
                self._parent = p
                if p and p._children then p._children[#p._children + 1] = self end
            end
            function f:GetChildren() return unpack(self._children) end
            function f:GetRegions() return unpack(self._regions) end
            function f:Show() self._shown = true end
            function f:Hide() self._shown = false end
            function f:SetShown(v) self._shown = v and true or false end
            function f:IsShown() return self._shown == true end
            function f:IsVisible()
                local cur = self
                while cur do
                    if cur._shown ~= true then return false end
                    cur = rawget(cur, "_parent")
                end
                return true
            end
            function f:Raise() end
            function f:SetAllPoints() end
            function f:SetPoint() end
            function f:ClearAllPoints() end
            function f:SetSize() end
            function f:SetWidth() end
            function f:SetHeight() end
            function f:GetHeight() return 400 end
            function f:GetWidth() return 600 end
            function f:RegisterEvent(ev) self._events[ev] = true end
            function f:UnregisterEvent(ev) self._events[ev] = nil end
            function f:UnregisterAllEvents() self._events = {} end
            function f:SetScript(name, fn) self._scripts[name] = fn end
            function f:HookScript() end
            function f:SetText() end
            function f:GetText() return "" end
            function f:SetTextColor() end
            function f:SetColorTexture() end
            function f:SetVertexColor() end
            function f:SetJustifyH() end
            function f:SetWordWrap() end
            function f:GetFont() return "Fonts\\FRIZQT__.TTF", 12, "" end
            function f:GetStringWidth() return 60 end
            function f:CreateFontString()
                local fs = mkRealFrame(self)
                self._regions[#self._regions + 1] = fs
                return fs
            end
            function f:CreateTexture()
                local tex = mkRealFrame(self)
                self._regions[#self._regions + 1] = tex
                return tex
            end
            return f
        end

        local function countSpecListeners()
            local n = 0
            for _, f in ipairs(allFrames) do
                if f._events and f._events.PLAYER_SPECIALIZATION_CHANGED then n = n + 1 end
            end
            return n
        end

        local gui = {
            Tooltip = { Hide = function() end },
            RecordSettingsPerformance = function() end,
            GetFontPath = function() return "Fonts\\FRIZQT__.TTF" end,
            CreateSearchBox = function(_, parent)
                local b = mkRealFrame(parent)
                b.editBox = mkRealFrame(b)
                return b
            end,
        }
        local C_stub = {
            text = { 1, 1, 1, 1 },
            textDim = { 0.6, 0.6, 0.6, 1 },
            textMuted = { 0.5, 0.5, 0.5, 1 },
            accent = { 0.3, 0.6, 1, 1 },
            accentFaint = { 0.3, 0.6, 1, 0.2 },
            border = { 0.2, 0.2, 0.2, 1 },
        }
        local fwEnv = setmetatable({
            GUI = gui,
            C = C_stub,
            CreateFrame = function(_, _, parent) return mkRealFrame(parent) end,
            InCombatLockdown = function() return inCombat end,
            C_Timer = { After = function() end },
            EnsureSidebarTileVisible = function() end,
            StartSettingsPerformance = function() return 0 end,
            installRegisterSection = function(body) body._sections = {} end,
            UnregisterWidgetInstance = function(w)
                if registeredWidgets[w] then
                    registeredWidgets[w] = nil
                    registeredWidgetCount = registeredWidgetCount - 1
                end
            end,
            ns = {
                L = setmetatable({}, { __index = function(_, k) return k end }),
                Helpers = { ApplyFontWithFallback = function() end },
                QUI_Options = {
                    CreateScrollableContent = function(parent)
                        local sf = mkRealFrame(parent)
                        local cb = mkRealFrame(sf)
                        return sf, cb
                    end,
                },
            },
        }, { __index = _G })
        local function loadMethod(startM, endM)
            local ch = assert(loadstring(extractBlock(startM, endM), "@" .. startM))
            setfenv(ch, fwEnv)
            ch()
        end
        loadMethod("function GUI:CleanupWidgetTree(", "function GUI:SetSearchContext(")
        loadMethod("function GUI:Show()", "function GUI:RefreshAccentColor(")
        loadMethod("function GUI:BuildTilePage(", "function GUI:SelectFeatureTile(")
        loadMethod("function GUI:SelectFeatureTile(", "local SelectFeatureTileWithContent")
        loadMethod("function GUI:AddSidebarSearchBar(", "function GUI:_CreateV2SearchResultsArea(")
        loadMethod("function GUI:RenderSubPageTabs(", "function GUI:RenderSectionNav(")

        local mainFrame = mkRealFrame(nil)
        mainFrame.sidebar = mkRealFrame(mainFrame)
        mainFrame.contentArea = mkRealFrame(mainFrame)
        mainFrame._searchResultsArea = mkRealFrame(mainFrame.contentArea)
        mainFrame._searchResultsArea:Hide()
        gui.MainFrame = mainFrame
        local searchBox = gui:AddSidebarSearchBar(mainFrame)

        local defBuilds, spellBuilds = 0, 0
        local liveLoaded = false
        local deferredInvalidate = {}

        local function simulateRemindersBuild(contentBody, which)
            if which == "def" then defBuilds = defBuilds + 1 else spellBuilds = spellBuilds + 1 end
            local host = mkRealFrame(contentBody)
            local sectionHost = mkRealFrame(host)
            -- Register 3 mock bound widgets + 1 PLAYER_SPECIALIZATION_CHANGED listener under sectionHost
            for _ = 1, 3 do
                local cb = mkRealFrame(sectionHost)
                registeredWidgets[cb] = true
                registeredWidgetCount = registeredWidgetCount + 1
            end
            local listener = mkRealFrame(sectionHost)
            listener:RegisterEvent("PLAYER_SPECIALIZATION_CHANGED")
            listener:SetScript("OnEvent", function() end)
            if not liveLoaded then
                contentBody._quiDoNotCache = true
                if inCombat then
                    contentBody._quiCombatPendingSubPage = true
                    local inv = contentBody._quiInvalidateSubPage
                    deferredInvalidate[#deferredInvalidate + 1] = function()
                        inv(true)
                    end
                end
                contentBody._builtKind = "placeholder"
            else
                contentBody._builtKind = "live"
            end
        end

        local tile = {
            id = "reminders",
            indicator = mkRealFrame(mainFrame),
            hoverBg = mkRealFrame(mainFrame),
            text = mkRealFrame(mainFrame),
            config = {
                name = "Reminders",
                subPages = {
                    { id = "def", name = "Defensive", buildFunc = function(b) simulateRemindersBuild(b, "def") end },
                    { id = "spell", name = "Spell", buildFunc = function(b) simulateRemindersBuild(b, "spell") end },
                },
            },
        }
        mainFrame._tiles = { tile }

        -- (a) First combat selection MUST build Defensive Reminders ONCE (not twice!)
        gui:SelectFeatureTile(mainFrame, 1)
        check("S9k: first combat selection builds Defensive Reminders once (1 listener, 3 widgets)",
            defBuilds == 1 and countSpecListeners() == 1 and registeredWidgetCount == 3,
            ("builds=%d listeners=%d widgets=%d"):format(defBuilds, countSpecListeners(), registeredWidgetCount))

        -- (b) 5 repeated combat tile/tab selections reuse pending body (0 accumulation!)
        for _ = 1, 5 do
            gui:SelectFeatureTile(mainFrame, 1)
            tile._subPageSelect(1)
        end
        check("S9k: 5 repeated combat selections reuse pending body without accumulating listeners or widgets",
            defBuilds == 1 and countSpecListeners() == 1 and registeredWidgetCount == 3,
            ("builds=%d listeners=%d widgets=%d"):format(defBuilds, countSpecListeners(), registeredWidgetCount))

        -- (c) Hide Settings in combat -> leave combat -> deferred load invalidates hidden page
        --     -> GUI:Show() MUST rebuild live non-blank page with zero leaked listeners/widgets!
        gui:Hide()
        inCombat = false
        liveLoaded = true
        for _, fn in ipairs(deferredInvalidate) do fn() end
        deferredInvalidate = {}
        check("S9k: hidden combat-end invalidation tears down placeholder (0 listeners, 0 widgets, nil body)",
            tile._subPageBodies[1] == nil and countSpecListeners() == 0 and registeredWidgetCount == 0,
            ("body=%s listeners=%d widgets=%d"):format(
                tostring(tile._subPageBodies[1]), countSpecListeners(), registeredWidgetCount))

        gui:Show()
        local rebuiltSub = tile._subPageBodies[1]
        check("S9k: GUI:Show() rebuilds invalidated active Reminders page (non-blank, live, 1 listener, 3 widgets)",
            rebuiltSub ~= nil and rebuiltSub:IsShown() == true
            and rebuiltSub._contentBody._builtKind == "live"
            and defBuilds == 2 and countSpecListeners() == 1 and registeredWidgetCount == 3,
            ("sub=%s kind=%s builds=%d listeners=%d widgets=%d"):format(
                tostring(rebuiltSub ~= nil),
                rebuiltSub and tostring(rebuiltSub._contentBody._builtKind) or "nil",
                defBuilds, countSpecListeners(), registeredWidgetCount))

        -- Also verify Spell Reminders (subpage 2) reopen path after combat hide->invalidate->Show!
        inCombat = true
        liveLoaded = false
        tile._subPageSelect(2)
        check("S9k: selecting Spell Reminders in combat builds once (2 total listeners, 6 widgets across both pages)",
            spellBuilds == 1 and countSpecListeners() == 2 and registeredWidgetCount == 6)
        gui:Hide()
        inCombat = false
        liveLoaded = true
        for _, fn in ipairs(deferredInvalidate) do fn() end
        deferredInvalidate = {}
        check("S9k: hidden Spell Reminders invalidation tears down only subpage 2 (1 listener, 3 widgets remain)",
            tile._subPageBodies[2] == nil and countSpecListeners() == 1 and registeredWidgetCount == 3)
        gui:Show()
        local rebuiltSpell = tile._subPageBodies[2]
        check("S9k: GUI:Show() rebuilds invalidated active Spell Reminders subpage (live, non-blank)",
            rebuiltSpell ~= nil and rebuiltSpell:IsShown() == true
            and rebuiltSpell._contentBody._builtKind == "live" and spellBuilds == 2)

        -- (d) Out-of-combat module-disabled (uncached, not combat-pending): repeated visits tear down old widgets/listeners
        liveLoaded = false
        tile._subPageBodies[2] = nil
        -- Reset counts by clearing subpage 1 too
        if tile._subPageBodies[1] and tile._subPageBodies[1]._quiTeardownSubPage then
            tile._subPageBodies[1]._quiTeardownSubPage(tile._subPageBodies[1])
            tile._subPageBodies[1] = nil
        end
        if rebuiltSpell and rebuiltSpell._quiTeardownSubPage then
            rebuiltSpell._quiTeardownSubPage(rebuiltSpell)
        end
        tile._subPageSelect(2)
        for _ = 1, 4 do
            tile._subPageSelect(2)
        end
        check("S9k: OOC uncached rebuilds cleanly tear down previous body (still 1 listener, 3 widgets after 5 builds)",
            countSpecListeners() == 1 and registeredWidgetCount == 3,
            ("listeners=%d widgets=%d"):format(countSpecListeners(), registeredWidgetCount))

        -- (e) R6: Search active -> combat-end invalidation -> searchBox.onClear() rebuilds live Reminders page
        --     (both while Settings stays open AND after Hide -> Show -> onClear!)
        if tile._subPageBodies[2] and tile._subPageBodies[2]._quiTeardownSubPage then
            tile._subPageBodies[2]._quiTeardownSubPage(tile._subPageBodies[2])
            tile._subPageBodies[2] = nil
        end
        inCombat = true
        liveLoaded = false
        deferredInvalidate = {}
        tile._subPageSelect(1)
        local buildsBeforeSearchClear = defBuilds
        -- User enters search while Reminders subpage 1 is active
        mainFrame._searchResultsArea:Show()
        if mainFrame._tileContent then mainFrame._tileContent:Hide() end
        -- Combat ends while search results cover the page -> deferred invalidation tears down placeholder
        inCombat = false
        liveLoaded = true
        for _, fn in ipairs(deferredInvalidate) do fn() end
        deferredInvalidate = {}
        check("S9k: combat-end invalidation while search is active tears down hidden Reminders placeholder",
            tile._subPageBodies[1] == nil and countSpecListeners() == 0 and registeredWidgetCount == 0)
        -- User clears search -> onClear() MUST rebuild live Reminders page (not blank!)
        searchBox.onClear()
        local clearedSub = tile._subPageBodies[1]
        check("S9k: searchBox.onClear() after combat-end invalidation rebuilds live Reminders page",
            clearedSub ~= nil and clearedSub:IsShown() == true
            and clearedSub._contentBody._builtKind == "live"
            and defBuilds == buildsBeforeSearchClear + 1
            and countSpecListeners() == 1 and registeredWidgetCount == 3,
            ("sub=%s builds=%d listeners=%d widgets=%d"):format(
                tostring(clearedSub ~= nil), defBuilds, countSpecListeners(), registeredWidgetCount))

        -- Same path with Hide -> Show while search results remain visible -> then onClear()
        inCombat = true
        liveLoaded = false
        deferredInvalidate = {}
        tile._subPageSelect(2)
        local spellBeforeHideSearch = spellBuilds
        mainFrame._searchResultsArea:Show()
        if mainFrame._tileContent then mainFrame._tileContent:Hide() end
        gui:Hide()
        inCombat = false
        liveLoaded = true
        for _, fn in ipairs(deferredInvalidate) do fn() end
        deferredInvalidate = {}
        gui:Show()
        check("S9k: GUI:Show() while search results remain shown does not prematurely rebuild hidden subpage",
            tile._subPageBodies[2] == nil)
        searchBox.onClear()
        local clearedSpell = tile._subPageBodies[2]
        check("S9k: searchBox.onClear() after Hide->Show with search rebuilds live Spell Reminders page",
            clearedSpell ~= nil and clearedSpell:IsShown() == true
            and clearedSpell._contentBody._builtKind == "live"
            and spellBuilds == spellBeforeHideSearch + 1)

        -- (f) R6 (Opus R5 P3): GUI:Hide() -> GUI:Show() while STILL in combat keeps pending body without rebuilding
        inCombat = true
        liveLoaded = false
        deferredInvalidate = {}
        if tile._subPageBodies[1] and tile._subPageBodies[1]._quiTeardownSubPage then
            tile._subPageBodies[1]._quiTeardownSubPage(tile._subPageBodies[1])
            tile._subPageBodies[1] = nil
        end
        tile._subPageSelect(1)
        local pendingBuilds = defBuilds
        local origSelect1 = tile._subPageSelect
        local selectCallsInCombatShow = 0
        tile._subPageSelect = function(idx)
            selectCallsInCombatShow = selectCallsInCombatShow + 1
            return origSelect1(idx)
        end
        gui:Hide()
        gui:Show()
        tile._subPageSelect = origSelect1
        check("S9k: GUI:Hide()->GUI:Show() while still in combat reuses pending body without calling _subPageSelect",
            defBuilds == pendingBuilds and selectCallsInCombatShow == 0
            and tile._subPageBodies[1] ~= nil
            and tile._subPageBodies[1]._quiCombatPendingSubPage == true)

        -- (g) R6 (Opus R5 P3): First OOC selection of disabled-module page via fresh SelectFeatureTile builds ONCE,
        --     and switching away from that uncached subpage tears down its non-active widgets & listeners!
        if tile._subPageBodies[1] and tile._subPageBodies[1]._quiTeardownSubPage then
            tile._subPageBodies[1]._quiTeardownSubPage(tile._subPageBodies[1])
            tile._subPageBodies[1] = nil
        end
        if tile._subPageBodies[2] and tile._subPageBodies[2]._quiTeardownSubPage then
            tile._subPageBodies[2]._quiTeardownSubPage(tile._subPageBodies[2])
            tile._subPageBodies[2] = nil
        end
        inCombat = false
        liveLoaded = false
        local freshDisabledBuilds, freshNormalBuilds = 0, 0
        local tile2 = {
            id = "remindersDisabledOOC",
            indicator = mkRealFrame(mainFrame),
            hoverBg = mkRealFrame(mainFrame),
            text = mkRealFrame(mainFrame),
            config = {
                name = "Reminders OOC Disabled",
                subPages = {
                    {
                        id = "disabledSub",
                        name = "Disabled",
                        buildFunc = function(b)
                            freshDisabledBuilds = freshDisabledBuilds + 1
                            simulateRemindersBuild(b, "def")
                        end,
                    },
                    {
                        id = "normalSub",
                        name = "Normal",
                        buildFunc = function(b)
                            freshNormalBuilds = freshNormalBuilds + 1
                            b._builtKind = "normal"
                        end,
                    },
                },
            },
        }
        mainFrame._tiles[2] = tile2
        gui:SelectFeatureTile(mainFrame, 2)
        check("S9k: first OOC selection of disabled-module page via SelectFeatureTile builds ONCE (wasBuilt pin)",
            freshDisabledBuilds == 1 and countSpecListeners() == 1 and registeredWidgetCount == 3,
            ("builds=%d listeners=%d widgets=%d"):format(freshDisabledBuilds, countSpecListeners(), registeredWidgetCount))

        -- R8 (Opus R7 M11): searchBox.onClear() while search is ALREADY hidden MUST NOT tear down/rebuild active uncached page!
        mainFrame._searchResultsArea:Hide()
        local origSelectTile2 = tile2._subPageSelect
        local selectCallsOnHiddenClear = 0
        tile2._subPageSelect = function(idx)
            selectCallsOnHiddenClear = selectCallsOnHiddenClear + 1
            return origSelectTile2(idx)
        end
        searchBox.onClear()
        tile2._subPageSelect = origSelectTile2
        check("S9k: searchBox.onClear() with search already hidden does NOT call _subPageSelect on uncached page (M11)",
            selectCallsOnHiddenClear == 0 and freshDisabledBuilds == 1)

        tile2._subPageSelect(2)
        check("S9k: switching away from OOC disabled-module subpage tears down non-active body (0 listeners, 0 widgets)",
            freshNormalBuilds == 1 and tile2._subPageBodies[1] == nil
            and countSpecListeners() == 0 and registeredWidgetCount == 0,
            ("sub1=%s listeners=%d widgets=%d"):format(
                tostring(tile2._subPageBodies[1]), countSpecListeners(), registeredWidgetCount))
    end

    -- Suite 9l (R12/R13 — Astra R11/R12 & Opus R12):
    --   (1) Real QUI_DamageMeter Window:Refresh() + setGameplayHidden behavior (not just source grep!)
    --   (2) Real core/profile_io.lua CopyProfileSelection & ImportProfileFromValidatedPayload ->
    --       AddonLoader:EnsureEligibleLODLoaded() policy gate, sparse imports, combat cancellation,
    --       anchoring catch-up, LoadNow enforcement, stub PEW/regen forced enforcement, AND
    --       profile visibility reconciliation in BOTH directions before AND after Layout Mode hydration!
    do
        -- (1) Extract & execute real QUI_DamageMeter Window:Refresh + setGameplayHidden
        local dmSrc = readAll("QUI_DamageMeter/damage_meter/damage_meter.lua")
        local refreshStart = assert(dmSrc:find("function Window:Refresh()", 1, true), "missing Window:Refresh")
        local refreshEnd = assert(dmSrc:find("\nlocal function ", refreshStart + 1, true)
            or dmSrc:find("\nfunction Window:", refreshStart + 25, true), "missing end of Window:Refresh")
        local refreshChunkSrc = dmSrc:sub(refreshStart, refreshEnd - 1)
        local setGHStart = assert(dmSrc:find("setGameplayHidden = function(hide)", 1, true), "missing DM setGameplayHidden")
        local setGHEnd = assert(dmSrc:find("setupOverlay = function", setGHStart, true), "missing end of DM setGameplayHidden")
        local setGHBody = dmSrc:sub(setGHStart, setGHEnd - 1):gsub(",%s*$", "")

        local savedG = {
            C_AddOns = _G.C_AddOns,
            InCombatLockdown = _G.InCombatLockdown,
            CreateFrame = _G.CreateFrame,
            C_Timer = _G.C_Timer,
            QUI = _G.QUI,
            LibStub = _G.LibStub,
            UIParent = _G.UIParent,
            hooksecurefunc = _G.hooksecurefunc,
            BonusRollFrame = _G.BonusRollFrame,
            QUI_RemindersCallout = _G.QUI_RemindersCallout,
            print = _G.print,
        }
        local inCombatIO = false
        local loadedIO = {}
        local loadCountIO = {}
        local addonEnabledIO = {
            QUI_Reminders = true,
            QUI_Bags = true,
            QUI_DamageMeter = true,
            QUI_UnderlightAnglerHelper = true,
        }
        local addonExistsIO = {
            QUI_Reminders = true,
            QUI_Bags = true,
            QUI_DamageMeter = true,
            QUI_UnderlightAnglerHelper = true,
        }
        local remSubscribed = false
        local framesIO = {}
        local timersIO = {}
        local immediateTimersIO = true
        local regCallbacksIO = {}
        local anchorCatchUpCalls = 0
        local anchorRevIO = 0

        _G.print = function() end
        _G.hooksecurefunc = function() end
        _G.BonusRollFrame = { RegisterEvent = function() end, SetScript = function() end }
        _G.InCombatLockdown = function() return inCombatIO end
        _G.C_Timer = {
            After = function(delay, fn)
                if immediateTimersIO and delay ~= 3 then
                    fn()
                else
                    timersIO[#timersIO + 1] = { delay = delay, fn = fn }
                end
            end,
        }
        local function mkFrameIO()
            local f = { _scripts = {}, _events = {}, _shown = true, _alpha = 1, _mouse = true, _children = {} }
            function f:SetScript(k, fn) self._scripts[k] = fn end
            function f:HookScript() end
            function f:RegisterEvent(ev) self._events[ev] = true end
            function f:UnregisterEvent(ev) self._events[ev] = nil end
            function f:UnregisterAllEvents() self._events = {} end
            function f:Show() self._shown = true end
            function f:Hide() self._shown = false end
            function f:SetShown(v) self._shown = v and true or false end
            function f:IsShown() return self._shown == true end
            function f:IsVisible() return self._shown == true end
            function f:GetAlpha() return self._alpha end
            function f:SetAlpha(a) self._alpha = a end
            function f:IsMouseEnabled() return self._mouse end
            function f:EnableMouse(v) self._mouse = v == true end
            function f:SetParent() end
            function f:GetParent() return _G.UIParent end
            function f:SetFrameStrata() end
            function f:GetFrameStrata() return "MEDIUM" end
            function f:SetFrameLevel() end
            function f:GetFrameLevel() return 1 end
            function f:SetPoint() end
            function f:ClearAllPoints() end
            function f:SetAllPoints() end
            function f:SetSize() end
            function f:GetSize() return 200, 120 end
            function f:GetWidth() return 200 end
            function f:GetHeight() return 120 end
            function f:SetMovable() end
            function f:IsMovable() return false end
            function f:SetClampedToScreen() end
            function f:EnableKeyboard() end
            function f:SetPropagateKeyboardInput() end
            function f:SetBackdrop() end
            function f:SetBackdropColor() end
            function f:SetBackdropBorderColor() end
            function f:CreateTexture() return mkFrameIO() end
            function f:CreateFontString()
                local fs = mkFrameIO()
                function fs:SetText() end
                function fs:GetText() return "" end
                function fs:SetFont() end
                function fs:SetTextColor() end
                function fs:SetJustifyH() end
                return fs
            end
            framesIO[#framesIO + 1] = f
            return f
        end
        _G.CreateFrame = function() return mkFrameIO() end
        _G.UIParent = mkFrameIO()
        _G.LibStub = function() return nil end

        local activeProfileIO = {
            reminders = { enabled = false },
            spellReminders = { enabled = false },
            damageMeter = { native = { enabled = false, visibility = "always", windows = { [1] = { hidden = false } } } },
            bags = { enabled = false },
            layoutMode = { hiddenHandles = {} },
            frameAnchoring = {},
        }
        local sourceProfileIO = {
            reminders = { enabled = true, abilities = { [1] = { [100] = true } } },
            spellReminders = { enabled = false },
            damageMeter = { native = { enabled = false } },
            bags = { enabled = false },
        }
        local layoutHiddenProfileIO = {
            layoutMode = { hiddenHandles = { damageMeter_window_1 = true } },
            frameAnchoring = {},
        }
        local layoutUnhiddenProfileIO = {
            layoutMode = { hiddenHandles = {} },
            frameAnchoring = {},
        }
        local dbIO = {
            profile = activeProfileIO,
            profiles = {
                Default = activeProfileIO,
                WithReminders = sourceProfileIO,
                LayoutHidden = layoutHiddenProfileIO,
                LayoutUnhidden = layoutUnhiddenProfileIO,
            },
            GetCurrentProfile = function() return "Default" end,
        }
        local function deepCopyIO(v)
            if type(v) ~= "table" then return v end
            local out = {}
            for k, val in pairs(v) do out[k] = deepCopyIO(val) end
            return out
        end
        local coreIO = { db = dbIO }
        local ioNS = {
            L = setmetatable({}, { __index = function(_, k) return k end }),
            SafeCall = function(_, fn, ...) return pcall(fn, ...) end,
            SafeCallMethod = function(_, obj, method, ...)
                if obj and type(obj[method]) == "function" then
                    return pcall(obj[method], obj, ...)
                end
                return false
            end,
            WhenLoggedIn = function(fn) fn() end,
            RunAfterFirstFrame = function(fn) fn() end,
            Addon = coreIO,
            Helpers = { GetCore = function() return coreIO end, DeepCopy = deepCopyIO },
            UIKit = { GetPixelSize = function() return 1 end },
            QUI_Anchoring = {
                GetAnchorRegistrationRevision = function() return anchorRevIO end,
                ApplyAllFrameAnchors = function() anchorCatchUpCalls = anchorCatchUpCalls + 1 end,
            },
            Registry = {
                _modules = regCallbacksIO,
                Register = function(_, id, def) regCallbacksIO[id] = def end,
                RefreshByCategories = function(_, cats)
                    if regCallbacksIO.reminders and regCallbacksIO.reminders.refresh then
                        regCallbacksIO.reminders.refresh()
                    end
                    if regCallbacksIO.crosshair and regCallbacksIO.crosshair.refresh then
                        regCallbacksIO.crosshair.refresh()
                    end
                    local _ = cats
                end,
                RefreshAll = function(_, groupFilter)
                    for _, def in pairs(regCallbacksIO) do
                        if def.refresh and (not groupFilter or def.group == groupFilter) then
                            def.refresh()
                        end
                    end
                end,
            },
            Settings = {
                Pins = {
                    ProfileFeatureCategories = {
                        groupFrames = { topLevelKeys = {}, frameAnchorKeys = {} },
                        auraDisplays = { topLevelKeys = {}, frameAnchorKeys = {} },
                    },
                    SyncProfileFeatureSources = function() end,
                    CopyProfileFeatureAnchors = function() end,
                    HandleSelectiveImport = function() end,
                    HandleFullImportSnapshot = function() end,
                    BuildInactiveProfileSnapshot = function(_, db, name)
                        return deepCopyIO(db and db.profiles and db.profiles[name])
                    end,
                },
            },
        }
        coreIO._ns = ioNS
        _G.QUI = coreIO

        -- Build a real Damage Meter Window backed by extracted Window:Refresh + setGameplayHidden!
        local dmWindowRegistered = false
        local dmSpawned = false
        local dmView = { generation = 1, duration = 0 }
        local dmWindow = {
            windowID = 1,
            frame = mkFrameIO(),
            SessionTimer = mkFrameIO(),
            _lastView = dmView,
            _lastGeneration = 1,
            _appliedAppearanceRev = 1,
            _BindVisibleRows = function() end,
            Hide = function(self) if self.frame then self.frame:Hide() end end,
            Show = function(self) if self.frame then self.frame:Show() end end,
        }
        local dmEnv = setmetatable({
            Window = dmWindow,
            GetSettings = function() return activeProfileIO.damageMeter and activeProfileIO.damageMeter.native end,
            Data = {
                _inCombat = false,
                GetView = function() return dmView end,
                GetCombinedHealingView = function() return dmView end,
            },
            QUI_DamageMeter = { _appearanceRev = 1 },
            ShouldReapplyAppearance = function() return false end,
            IsHealingType = function() return false end,
            Perf = { enabled = false },
            PerfNow = function() return 0 end,
            Helpers = { IsSecretValue = function() return false end },
            FormatDuration = function() return "" end,
            window = dmWindow,
        }, { __index = _G })
        local dmRefreshFn = assert(loadstring(refreshChunkSrc, "@dm_window_refresh"))
        setfenv(dmRefreshFn, dmEnv)
        dmRefreshFn()
        local dmSetGHWrapper = assert(loadstring("return { " .. setGHBody .. " }", "@dm_set_gh"))
        setfenv(dmSetGHWrapper, dmEnv)
        local dmSetGameplayHidden = dmSetGHWrapper().setGameplayHidden

        _G.C_AddOns = {
            IsAddOnLoaded = function(f) return loadedIO[f] == true end,
            DoesAddOnExist = function(f) return addonExistsIO[f] == true end,
            GetAddOnEnableState = function(f) return addonEnabledIO[f] and 2 or 0 end,
            LoadAddOn = function(f)
                loadedIO[f] = true
                loadCountIO[f] = (loadCountIO[f] or 0) + 1
                if f == "QUI_Reminders" then
                    anchorRevIO = anchorRevIO + 1
                    ioNS.Registry:Register("reminders", {
                        refresh = function()
                            remSubscribed = activeProfileIO.reminders and activeProfileIO.reminders.enabled == true
                        end,
                    })
                    remSubscribed = activeProfileIO.reminders and activeProfileIO.reminders.enabled == true
                elseif f == "QUI_DamageMeter" then
                    -- Mirror real Window.New -> RegisterWithLayoutMode BEFORE WindowManager:Spawn stores window!
                    dmSpawned = false
                    if not dmWindowRegistered then
                        dmWindowRegistered = true
                        ioNS.QUI_LayoutMode:RegisterElement({
                            key = "damageMeter_window_1",
                            label = "Damage Meter 1",
                            group = "Display",
                            order = 60,
                            isOwned = true,
                            getFrame = function() return dmWindow.frame end,
                            isEnabled = function() return dmSpawned end,
                            setGameplayHidden = dmSetGameplayHidden,
                        })
                    end
                    dmSpawned = true
                end
                return true
            end,
        }

        assert(loadfile("core/addon_manifest.lua"))("QUI", ioNS)
        assert(loadfile("modules/layout/layoutmode_stub.lua"))("QUI", ioNS)
        assert(loadfile("core/addon_loader.lua"))("QUI", ioNS)
        assert(loadfile("core/profile_io.lua"))("QUI", ioNS)

        local function fireEventIO(ev)
            for i = 1, #framesIO do
                local h = framesIO[i]
                if h._events[ev] and h._scripts["OnEvent"] then
                    h._scripts["OnEvent"](h, ev)
                end
            end
            if ev == "PLAYER_REGEN_ENABLED" then laterFrames() end
        end

        -- Precondition: disabled reminders stay unloaded at eager login
        ioNS.AddonLoader:LoadEnabledLODModulesEager()
        check("S9l: QUI_Reminders starts unloaded when both flags disabled",
            loadedIO["QUI_Reminders"] ~= true and remSubscribed == false)

        -- OOC CopyProfileSelection("WithReminders", { "reminders" }) loads ONLY QUI_Reminders (policy gate pin: Opus R12 #1 + anchor catch-up)!
        local anchorsBeforeCopy = anchorCatchUpCalls
        local copyOk, copyMsg = coreIO:CopyProfileSelection("WithReminders", { "reminders" })
        check("S9l: OOC CopyProfileSelection enabling Reminders loads ONLY QUI_Reminders & runs anchor catch-up",
            copyOk == true and loadedIO["QUI_Reminders"] == true and remSubscribed == true
            and activeProfileIO.reminders.enabled == true
            and loadedIO["QUI_Bags"] ~= true and loadedIO["QUI_DamageMeter"] ~= true
            and loadedIO["QUI_UnderlightAnglerHelper"] ~= true
            and anchorCatchUpCalls == anchorsBeforeCopy + 1,
            ("ok=%s msg=%s rem=%s bags=%s dm=%s angler=%s anchors=%d"):format(
                tostring(copyOk), tostring(copyMsg), tostring(loadedIO["QUI_Reminders"]),
                tostring(loadedIO["QUI_Bags"]), tostring(loadedIO["QUI_DamageMeter"]),
                tostring(loadedIO["QUI_UnderlightAnglerHelper"]), anchorCatchUpCalls - anchorsBeforeCopy))

        -- In-combat CopyProfileSelection MUST NOT call LoadAddOn in combat, MUST keep Bags/DM/Angler unloaded, and MUST activate on regen!
        loadedIO["QUI_Reminders"] = false
        loadCountIO["QUI_Reminders"] = 0
        remSubscribed = false
        regCallbacksIO.reminders = nil
        activeProfileIO.reminders = { enabled = false }
        inCombatIO = true
        local combatCopyOk = coreIO:CopyProfileSelection("WithReminders", { "reminders" })
        check("S9l: combat CopyProfileSelection defers QUI_Reminders load (0 combat LoadAddOn calls)",
            combatCopyOk == true and loadedIO["QUI_Reminders"] == false
            and (loadCountIO["QUI_Reminders"] or 0) == 0 and activeProfileIO.reminders.enabled == true)
        inCombatIO = false
        fireEventIO("PLAYER_REGEN_ENABLED")
        check("S9l: combat-deferred CopyProfileSelection loads ONLY QUI_Reminders on regen (policy gate pin)",
            loadedIO["QUI_Reminders"] == true and remSubscribed == true
            and loadedIO["QUI_Bags"] ~= true and loadedIO["QUI_DamageMeter"] ~= true
            and loadedIO["QUI_UnderlightAnglerHelper"] ~= true)

        -- Combat-deferred CopyProfileSelection cancelled before regen (profile disables Reminders) MUST NOT load QUI_Reminders!
        loadedIO["QUI_Reminders"] = false
        loadCountIO["QUI_Reminders"] = 0
        remSubscribed = false
        activeProfileIO.reminders = { enabled = false }
        inCombatIO = true
        coreIO:CopyProfileSelection("WithReminders", { "reminders" })
        activeProfileIO.reminders.enabled = false
        inCombatIO = false
        fireEventIO("PLAYER_REGEN_ENABLED")
        check("S9l: combat-deferred CopyProfileSelection skips QUI_Reminders at regen when flag disabled before regen",
            loadedIO["QUI_Reminders"] == false and (loadCountIO["QUI_Reminders"] or 0) == 0)

        -- Sparse import (Astra R12 Spec P3 #4 & Opus R13 M14):
        -- reminders.enabled=false with omitted spellReminders OR empty spellReminders={} must NOT load QUI_Reminders!
        loadedIO["QUI_Reminders"] = false
        loadCountIO["QUI_Reminders"] = 0
        activeProfileIO.spellReminders = nil
        local sparseOk = coreIO:ImportProfileFromValidatedPayload({
            reminders = { enabled = false },
            bags = { enabled = false },
            damageMeter = { native = { enabled = false } },
        })
        check("S9l: sparse import with reminders.enabled=false and omitted spellReminders keeps QUI_Reminders unloaded",
            sparseOk == true and loadedIO["QUI_Reminders"] ~= true and (loadCountIO["QUI_Reminders"] or 0) == 0)
        local emptyTableOk = coreIO:ImportProfileFromValidatedPayload({
            reminders = { enabled = false },
            spellReminders = {},
            bags = { enabled = false },
            damageMeter = { native = { enabled = false } },
        })
        check("S9l: sparse import with spellReminders={} (nil enabled) keeps QUI_Reminders unloaded (Opus M14)",
            emptyTableOk == true and loadedIO["QUI_Reminders"] ~= true and (loadCountIO["QUI_Reminders"] or 0) == 0)

        -- Astra R16 P2 #3: Sparse full import omitting bags AND selective bags import with appearance-only
        -- settings (omitting bags.enabled) MUST keep QUI_Bags unloaded (QUI_Bags defaults to disabled)!
        loadedIO["QUI_Bags"] = false
        loadCountIO["QUI_Bags"] = 0
        activeProfileIO.bags = nil
        local sparseFullBagsOk = coreIO:ImportProfileFromValidatedPayload({
            reminders = { enabled = false },
            damageMeter = { native = { enabled = false } },
        })
        check("S9l: sparse full import omitting bags keeps QUI_Bags unloaded (Astra R16 P2 #3)",
            sparseFullBagsOk == true and loadedIO["QUI_Bags"] ~= true and (loadCountIO["QUI_Bags"] or 0) == 0)
        local sparseSelBagsOk = coreIO:ImportProfileSelectionFromValidatedPayload({
            bags = { scale = 1.15, showBagBar = true },
        }, { "bags" })
        check("S9l: selective bags import with appearance-only settings (nil enabled) keeps QUI_Bags unloaded (Astra R16 P2 #3)",
            sparseSelBagsOk == true and loadedIO["QUI_Bags"] ~= true and (loadCountIO["QUI_Bags"] or 0) == 0)

        -- OOC full profile import in-place loads ONLY QUI_Reminders (policy gate pin)!
        loadedIO["QUI_Reminders"] = false
        loadCountIO["QUI_Reminders"] = 0
        remSubscribed = false
        regCallbacksIO.reminders = nil
        activeProfileIO.reminders = { enabled = false }
        local fullOk = coreIO:ImportProfileFromValidatedPayload({
            reminders = { enabled = true },
            spellReminders = { enabled = false },
            bags = { enabled = false },
            damageMeter = { native = { enabled = false } },
        })
        check("S9l: OOC in-place ImportProfileFromValidatedPayload loads ONLY QUI_Reminders",
            fullOk == true and loadedIO["QUI_Reminders"] == true and remSubscribed == true
            and loadedIO["QUI_Bags"] ~= true and loadedIO["QUI_DamageMeter"] ~= true
            and loadedIO["QUI_UnderlightAnglerHelper"] ~= true)

        -- Real QUI_DamageMeter + LoadNow enforcement + stub PEW 3s timer + stub regen flush +
        -- profile visibility reconciliation (full import & layout-only copy, BOTH directions, pre & post hydration)!
        activeProfileIO.damageMeter = { native = { enabled = true, visibility = "always", windows = { [1] = { hidden = false } } } }
        activeProfileIO.layoutMode = { hiddenHandles = { damageMeter_window_1 = true } }
        dmWindow.frame:Show()
        ioNS.AddonLoader:EnsureEligibleLODLoaded() -- LoadNow("QUI_DamageMeter") enforces hide AFTER Spawn!
        check("S9l: LoadNow post-load enforcement hides Damage Meter window when RegisterElement preceded Spawn",
            loadedIO["QUI_DamageMeter"] == true and dmWindow._gameplayHidden == true
            and dmWindow.frame:IsShown() == false and ioNS.QUI_LayoutMode._gameplayHidden.damageMeter_window_1 == true)

        -- Real Window:Refresh() keeps _gameplayHidden window hidden (kills `self._gameplayHidden and false`!)
        dmWindow.frame:Show()
        dmWindow:Refresh()
        check("S9l: real Window:Refresh() keeps _gameplayHidden Damage Meter window hidden",
            dmWindow.frame:IsShown() == false)

        -- Opus R12 #2: Real stub PLAYER_ENTERING_WORLD 3s timer & PLAYER_REGEN_ENABLED flush with force=true!
        timersIO = {}
        dmWindow.frame:Show()
        fireEventIO("PLAYER_ENTERING_WORLD")
        local ran3s = 0
        for i = 1, #timersIO do
            if timersIO[i].delay == 3 then
                ran3s = ran3s + 1
                timersIO[i].fn()
            end
        end
        check("S9l: real stub PLAYER_ENTERING_WORLD 3s timer forces re-hide of re-shown Damage Meter",
            ran3s >= 1 and dmWindow.frame:IsShown() == false)
        dmWindow.frame:Show()
        ioNS.QUI_LayoutMode._deferredGameplayHides = { damageMeter_window_1 = true }
        fireEventIO("PLAYER_REGEN_ENABLED")
        check("S9l: real stub PLAYER_REGEN_ENABLED forces re-hide and clears _deferredGameplayHides",
            dmWindow.frame:IsShown() == false and ioNS.QUI_LayoutMode._deferredGameplayHides == nil)

        -- Opus R13 #1 (M21): Import reconcile MUST pass force=true so a re-shown frame whose _gameplayHidden is
        -- already true is re-hidden by ImportProfileFromValidatedPayload!
        dmWindow.frame:Show()
        coreIO:ImportProfileFromValidatedPayload({
            reminders = { enabled = true },
            spellReminders = { enabled = false },
            bags = { enabled = false },
            damageMeter = { native = { enabled = true, visibility = "always", windows = { [1] = { hidden = false } } } },
            layoutMode = { hiddenHandles = { damageMeter_window_1 = true } },
        })
        check("S9l: full import passes force=true to re-hide re-shown Damage Meter when _gameplayHidden already true (Opus M21)",
            dmWindow._gameplayHidden == true and dmWindow.frame:IsShown() == false)

        -- Opus R13 #1 (M4) + Astra R13 Standards: Unhiding a Damage Meter window with visibility="inCombat" out of combat
        -- MUST call Window:Refresh() (keeping frame hidden) rather than unconditional frame:Show()!
        coreIO:ImportProfileFromValidatedPayload({
            reminders = { enabled = true },
            spellReminders = { enabled = false },
            bags = { enabled = false },
            damageMeter = { native = { enabled = true, visibility = "inCombat", windows = { [1] = { hidden = false } } } },
            layoutMode = { hiddenHandles = {} },
        })
        check("S9l: unhiding Damage Meter with visibility='inCombat' out of combat keeps frame hidden via Refresh (Opus M4)",
            dmWindow._gameplayHidden == nil and dmWindow.frame:IsShown() == false)

        -- Astra R16 P2 #4: Importing a profile that disables an already-loaded Damage Meter AND clears its
        -- saved Layout Mode hide MUST keep the window hidden, and subsequent re-enablement MUST show it again!
        coreIO:ImportProfileFromValidatedPayload({
            reminders = { enabled = true },
            spellReminders = { enabled = false },
            bags = { enabled = false },
            damageMeter = { native = { enabled = true, visibility = "always", windows = { [1] = { hidden = false } } } },
            layoutMode = { hiddenHandles = { damageMeter_window_1 = true } },
        })
        assert(dmWindow._gameplayHidden == true and dmWindow.frame:IsShown() == false,
            "precondition Astra R16 P2 #4: DM hidden by LM")
        coreIO:ImportProfileFromValidatedPayload({
            reminders = { enabled = true },
            spellReminders = { enabled = false },
            bags = { enabled = false },
            damageMeter = { native = { enabled = false, visibility = "always", windows = { [1] = { hidden = false } } } },
            layoutMode = { hiddenHandles = {} },
        })
        check("S9l: importing disabled Damage Meter clearing saved hide keeps window hidden (Astra R16 P2 #4)",
            dmWindow._gameplayHidden == nil and dmWindow.frame:IsShown() == false)
        activeProfileIO.damageMeter.native.enabled = true
        dmWindow:Refresh()
        check("S9l: re-enabling Damage Meter after disabled-import unhide shows window again (Astra R16 P2 #4)",
            dmWindow.frame:IsShown() == true)

        -- Re-hide so we verify normal always-visible unhide & layout-only copy in both directions (pre-hydration)
        coreIO:ImportProfileFromValidatedPayload({
            reminders = { enabled = true },
            spellReminders = { enabled = false },
            bags = { enabled = false },
            damageMeter = { native = { enabled = true, visibility = "always", windows = { [1] = { hidden = false } } } },
            layoutMode = { hiddenHandles = { damageMeter_window_1 = true } },
        })
        -- Astra R12 Spec P2 #1 (pre-hydration stub): full import & layout-only copy reconcile BOTH directions with 0 addon loads!
        local loadsBeforeReconcile = loadCountIO["QUI_DamageMeter"] or 0
        coreIO:ImportProfileFromValidatedPayload({
            reminders = { enabled = true },
            spellReminders = { enabled = false },
            bags = { enabled = false },
            damageMeter = { native = { enabled = true, visibility = "always", windows = { [1] = { hidden = false } } } },
            layoutMode = { hiddenHandles = {} },
        })
        check("S9l: pre-hydration full import clearing hide clears _gameplayHidden and shows Damage Meter (0 loads)",
            dmWindow._gameplayHidden == nil and dmWindow.frame:IsShown() == true
            and (loadCountIO["QUI_DamageMeter"] or 0) == loadsBeforeReconcile)
        coreIO:ImportProfileFromValidatedPayload({
            reminders = { enabled = true },
            spellReminders = { enabled = false },
            bags = { enabled = false },
            damageMeter = { native = { enabled = true, visibility = "always", windows = { [1] = { hidden = false } } } },
            layoutMode = { hiddenHandles = { damageMeter_window_1 = true } },
        })
        dmWindow:Refresh()
        check("S9l: pre-hydration full import setting hide sets _gameplayHidden and hides Damage Meter",
            dmWindow._gameplayHidden == true and dmWindow.frame:IsShown() == false)
        coreIO:CopyProfileSelection("LayoutUnhidden", { "layout" })
        check("S9l: pre-hydration layout-only copy clearing hide clears _gameplayHidden and shows Damage Meter",
            dmWindow._gameplayHidden == nil and dmWindow.frame:IsShown() == true)
        coreIO:CopyProfileSelection("LayoutHidden", { "layout" })
        dmWindow:Refresh()
        check("S9l: pre-hydration layout-only copy setting hide sets _gameplayHidden and hides Damage Meter",
            dmWindow._gameplayHidden == true and dmWindow.frame:IsShown() == false)

        -- Astra R15 P2 #2: Selective import generation scoping in core/profile_io.lua:
        -- Bags-only selective copy MUST NOT bump _quiProfileImportGen; reminders/layout/full import MUST bump it!
        do
            local genBeforeBags = (ioNS._quiProfileImportGen and ioNS._quiProfileImportGen[coreIO.db.profile]) or 0
            coreIO:ImportProfileSelectionFromValidatedPayload({
                bags = { enabled = false },
            }, { "bags" })
            local genAfterBags = (ioNS._quiProfileImportGen and ioNS._quiProfileImportGen[coreIO.db.profile]) or 0
            check("S9l: Bags-only selective import does NOT bump _quiProfileImportGen (Astra R15 P2 #2)",
                genAfterBags == genBeforeBags,
                ("before=%d after=%d"):format(genBeforeBags, genAfterBags))
            coreIO:ImportProfileSelectionFromValidatedPayload({
                reminders = { enabled = true },
            }, { "reminders" })
            local genAfterRem = (ioNS._quiProfileImportGen and ioNS._quiProfileImportGen[coreIO.db.profile]) or 0
            check("S9l: reminders selective import bumps _quiProfileImportGen (Astra R15 P2 #2)",
                genAfterRem == genBeforeBags + 1,
                ("before=%d after=%d"):format(genBeforeBags, genAfterRem))
            coreIO:ImportProfileSelectionFromValidatedPayload({
                layoutMode = { hiddenHandles = { damageMeter_window_1 = true } },
            }, { "layout" })
            local genAfterLay = (ioNS._quiProfileImportGen and ioNS._quiProfileImportGen[coreIO.db.profile]) or 0
            check("S9l: layout selective import bumps _quiProfileImportGen (Astra R15 P2 #2)",
                genAfterLay == genAfterRem + 1,
                ("before=%d after=%d"):format(genAfterRem, genAfterLay))
            -- Opus R16 P3 / Astra R16 Standards: Full profile import MUST bump _quiProfileImportGen!
            coreIO:ImportProfileFromValidatedPayload({
                reminders = { enabled = true },
                spellReminders = { enabled = false },
                bags = { enabled = false },
                damageMeter = { native = { enabled = true, visibility = "always", windows = { [1] = { hidden = false } } } },
                layoutMode = { hiddenHandles = { damageMeter_window_1 = true } },
            })
            local genAfterFull = (ioNS._quiProfileImportGen and ioNS._quiProfileImportGen[coreIO.db.profile]) or 0
            check("S9l: full profile import bumps _quiProfileImportGen (Opus/Astra R16)",
                genAfterFull == genAfterLay + 1,
                ("before=%d after=%d"):format(genAfterLay, genAfterFull))
        end

        -- Astra R13 P2 #1 (pre-hydration stub): Crosshair with onlyInCombat=true MUST NOT be unconditionally Shown on import unhide!
        local crosshairFrame = mkFrameIO()
        _G.QUI_Crosshair = crosshairFrame
        _G.QUI_RefreshCrosshair = function()
            local ch = activeProfileIO.crosshair
            if not ch or not ch.enabled then
                crosshairFrame:Hide()
                return
            end
            if ch.onlyInCombat and not inCombatIO then
                crosshairFrame:Hide()
            else
                crosshairFrame:Show()
            end
        end
        ioNS.Registry:Register("crosshair", { refresh = _G.QUI_RefreshCrosshair, group = "qol" })
        coreIO:ImportProfileFromValidatedPayload({
            reminders = { enabled = true },
            spellReminders = { enabled = false },
            bags = { enabled = false },
            crosshair = { enabled = true, onlyInCombat = false },
            damageMeter = { native = { enabled = true, visibility = "always", windows = { [1] = { hidden = false } } } },
            layoutMode = { hiddenHandles = { crosshair = true } },
        })
        check("S9l: pre-hydration crosshair starts hidden when saved hidden",
            crosshairFrame:IsShown() == false and ioNS.QUI_LayoutMode._gameplayHidden.crosshair == true)
        coreIO:ImportProfileFromValidatedPayload({
            reminders = { enabled = true },
            spellReminders = { enabled = false },
            bags = { enabled = false },
            crosshair = { enabled = true, onlyInCombat = true },
            damageMeter = { native = { enabled = true, visibility = "always", windows = { [1] = { hidden = false } } } },
            layoutMode = { hiddenHandles = {} },
        })
        check("S9l: pre-hydration import clearing crosshair hide with onlyInCombat=true keeps crosshair hidden OOC (Astra R13 P2 #1)",
            crosshairFrame:IsShown() == false and ioNS.QUI_LayoutMode._gameplayHidden.crosshair == nil)
        -- Hide again, then import clearing hide with onlyInCombat=false -> crosshair shows!
        coreIO:ImportProfileFromValidatedPayload({
            reminders = { enabled = true },
            spellReminders = { enabled = false },
            bags = { enabled = false },
            crosshair = { enabled = true, onlyInCombat = false },
            damageMeter = { native = { enabled = true, visibility = "always", windows = { [1] = { hidden = false } } } },
            layoutMode = { hiddenHandles = { crosshair = true } },
        })
        coreIO:ImportProfileFromValidatedPayload({
            reminders = { enabled = true },
            spellReminders = { enabled = false },
            bags = { enabled = false },
            crosshair = { enabled = true, onlyInCombat = false },
            damageMeter = { native = { enabled = true, visibility = "always", windows = { [1] = { hidden = false } } } },
            layoutMode = { hiddenHandles = {} },
        })
        check("S9l: pre-hydration import clearing crosshair hide with onlyInCombat=false shows crosshair",
            crosshairFrame:IsShown() == true and ioNS.QUI_LayoutMode._gameplayHidden.crosshair == nil)

        -- Astra R13 P2 #2 + Opus R13 #1 (M3, M3b): Real QUICore:OnProfileChanged from core/main.lua!
        -- Verify immediate reconcile (force=true) AND 0.2s delayed Registry refresh keep saved hides hidden (pre & post hydration)!
        local mainSrc = readAll("core/main.lua")
        local onProfStart = assert(mainSrc:find("function QUICore:OnProfileChanged(", 1, true), "OnProfileChanged not found")
        local onProfEnd = assert(mainSrc:find("\nfunction QUICore:ShowProfileChangeNotification", onProfStart, true), "OnProfileChanged end not found")
        local onProfSrc = mainSrc:sub(onProfStart, onProfEnd - 1)
        local onProfEnv = setmetatable({
            QUICore = coreIO,
            ns = ioNS,
            IsInChallengeModeContext = function() return false end,
            RepositionFramesAfterScale = function() end,
        }, { __index = _G })
        coreIO.ApplyUIScale = function() return false end
        coreIO.ShowProfileChangeNotification = function() end
        local onProfChunk = assert(loadstring(onProfSrc, "@core_main_on_profile_changed"))
        setfenv(onProfChunk, onProfEnv)
        onProfChunk()

        -- Pre-hydration OnProfileChanged: set immediateTimersIO=false so 0.2s delayed timer queues cleanly!
        immediateTimersIO = false
        coreIO.db.profile.crosshair = { enabled = true, onlyInCombat = false }
        coreIO.db.profile.layoutMode = { hiddenHandles = { crosshair = true, damageMeter_window_1 = true } }
        ioNS.QUI_LayoutMode:EnforceGameplayVisibility(true)
        -- Re-show both frames while _gameplayHidden is ALREADY true -> tests force=true on immediate reconcile (Opus M3/M3b)!
        crosshairFrame:Show()
        dmWindow.frame:Show()
        timersIO = {}
        coreIO._lastKnownProfile = nil
        coreIO:OnProfileChanged("OnProfileChanged")
        check("S9l: pre-hydration OnProfileChanged immediately enforces hide with force=true (Opus M3/M3b)",
            crosshairFrame:IsShown() == false and dmWindow.frame:IsShown() == false)
        -- Now run 0.2s delayed timer: Registry:RefreshAll("qol") re-shows QUI_Crosshair, then delayed reconcile re-hides it!
        local ran02Pre = 0
        for i = 1, #timersIO do
            if timersIO[i].delay == 0.2 then
                ran02Pre = ran02Pre + 1
                timersIO[i].fn()
            end
        end
        check("S9l: pre-hydration OnProfileChanged 0.2s delayed refresh preserves saved crosshair hide (Astra R13 P2 #2)",
            ran02Pre == 1 and crosshairFrame:IsShown() == false and ioNS.QUI_LayoutMode._gameplayHidden.crosshair == true)
        immediateTimersIO = true

        -- Hydrate full modules/layout/layoutmode.lua over stub and verify ALL directions post-hydration too!
        local optNS = {}
        assert(loadfile("QUI_Options/bootstrap.lua"))("QUI_Options", optNS)
        assert(loadfile("modules/layout/layoutmode.lua"))("QUI_Options", optNS)
        ioNS.QUI_LayoutMode:_EnsureBuiltInsRegistered()
        coreIO:ImportProfileFromValidatedPayload({
            reminders = { enabled = true },
            spellReminders = { enabled = false },
            bags = { enabled = false },
            crosshair = { enabled = true, onlyInCombat = true },
            damageMeter = { native = { enabled = true, visibility = "always", windows = { [1] = { hidden = false } } } },
            layoutMode = { hiddenHandles = {} },
        })
        check("S9l: post-hydration import clearing crosshair hide with onlyInCombat=true keeps crosshair hidden OOC (Astra R13 P2 #1)",
            crosshairFrame:IsShown() == false and ioNS.QUI_LayoutMode._gameplayHidden.crosshair == nil)
        check("S9l: post-hydration full import clearing hide clears _gameplayHidden and shows Damage Meter",
            dmWindow._gameplayHidden == nil and dmWindow.frame:IsShown() == true)
        coreIO:CopyProfileSelection("LayoutHidden", { "layout" })
        dmWindow:Refresh()
        check("S9l: post-hydration layout-only copy setting hide sets _gameplayHidden and hides Damage Meter",
            dmWindow._gameplayHidden == true and dmWindow.frame:IsShown() == false)
        coreIO:CopyProfileSelection("LayoutUnhidden", { "layout" })
        check("S9l: post-hydration layout-only copy clearing hide clears _gameplayHidden and shows Damage Meter",
            dmWindow._gameplayHidden == nil and dmWindow.frame:IsShown() == true)
        -- Post-hydration OnProfileChanged 0.2s delayed refresh preserves saved crosshair hide!
        immediateTimersIO = false
        coreIO.db.profile.crosshair = { enabled = true, onlyInCombat = false }
        coreIO.db.profile.layoutMode = { hiddenHandles = { crosshair = true } }
        crosshairFrame:Show()
        timersIO = {}
        coreIO._lastKnownProfile = nil
        coreIO:OnProfileChanged("OnProfileChanged")
        check("S9l: post-hydration OnProfileChanged immediately hides saved-hidden crosshair",
            crosshairFrame:IsShown() == false)
        local ran02Post = 0
        for i = 1, #timersIO do
            if timersIO[i].delay == 0.2 then
                ran02Post = ran02Post + 1
                timersIO[i].fn()
            end
        end
        check("S9l: post-hydration OnProfileChanged 0.2s delayed refresh preserves saved crosshair hide (Astra R13 P2 #2)",
            ran02Post == 1 and crosshairFrame:IsShown() == false and ioNS.QUI_LayoutMode._gameplayHidden.crosshair == true)
        immediateTimersIO = true

        -- Astra R13 P2 #3: Already-loaded QUI_Reminders enabled through reminders_content.lua Settings Refresh()
        -- MUST reconcile callout gameplay visibility in BOTH directions (pre- and post-hydration)!
        do
            local remProfA = { reminders = { enabled = false, display = {} }, layoutMode = { hiddenHandles = { remindersCallout = true } } }
            local remProfB = { reminders = { enabled = false, display = {} }, layoutMode = { hiddenHandles = {} } }
            local curRemProf = remProfA
            local remCore = { db = { profile = curRemProf } }
            local remFrames = {}
            local remNow = 100
            local function mkRemFrame(ftype, name)
                local f = mkFrameIO()
                f._alpha = 1
                f._scripts = {}
                f.SetAlpha = function(self, a) self._alpha = a end
                f.GetAlpha = function(self) return self._alpha end
                f.SetFrameStrata = function() end
                f.SetSize = function() end
                f.SetWidth = function() end
                f.SetPoint = function() end
                f.ClearAllPoints = function() end
                f.CreateTexture = function()
                    return { SetPoint = function() end, SetTexCoord = function() end, SetTexture = function() end }
                end
                f.CreateFontString = function()
                    return { SetPoint = function() end, ClearAllPoints = function() end, SetJustifyH = function() end,
                        SetWordWrap = function() end, SetWidth = function() end, SetTextColor = function() end,
                        SetShown = function() end, SetText = function() end }
                end
                f.SetScript = function(self, k, fn) self._scripts[k] = fn end
                if name then _G[name] = f end
                remFrames[#remFrames + 1] = f
                return f
            end
            _G.CreateFrame = mkRemFrame
            _G.GetTime = function() return remNow end
            _G.QUI_RemindersCallout = nil
            local remNS = {
                L = setmetatable({}, { __index = function(_, k) return k end }),
                SafeCall = function(_, fn, ...) return pcall(fn, ...) end,
                SafeCallMethod = function(_, obj, m, ...)
                    if obj and type(obj[m]) == "function" then return pcall(obj[m], obj, ...) end
                    return false
                end,
                WhenLoggedIn = function(fn) fn() end,
                RunAfterFirstFrame = function(fn) fn() end,
                Addon = remCore,
                UIKit = { GetPixelSize = function() return 1 end },
                Helpers = {
                    GetCore = function() return remCore end,
                    CreateDBGetter = function(key) return function() return curRemProf[key] end end,
                    ApplyIconStyle = function() end,
                    ApplyFontWithFallback = function() end,
                    GetGeneralFont = function() return "font" end,
                    GetGeneralFontOutline = function() return "" end,
                },
                Settings = {
                    Shared = { GetDB = function() return curRemProf end },
                    Schema = {
                        Feature = function(def) return def end,
                        Section = function(def) return def end,
                    },
                    Registry = {
                        _features = {},
                        RegisterFeature = function(self, def) self._features[def.id] = def end,
                    },
                    RenderAdapters = { RenderLayoutRoute = function() end },
                },
            }
            remCore._ns = remNS
            _G.QUI = remCore
            assert(loadfile("modules/layout/layoutmode_stub.lua"))("QUI", remNS)
            local rAddNS = {}
            assert(loadfile("QUI_Reminders/bootstrap.lua"))("QUI_Reminders", rAddNS)
            assert(loadfile("QUI_Reminders/reminders/callout.lua"))("QUI_Reminders", rAddNS)
            local engineRefreshes = 0
            remNS.Reminders = {
                Refresh = function()
                    engineRefreshes = engineRefreshes + 1
                    if curRemProf.reminders and curRemProf.reminders.enabled then
                        remNS.RemindersCallout.Show({ name = "Barkskin", icon = 132282 }, { duration = 4 })
                    else
                        remNS.RemindersCallout.Hide()
                    end
                end,
            }
            assert(loadfile("QUI_Reminders/reminders/settings/reminders_content.lua"))("QUI_Reminders", rAddNS)
            local remFeature = remNS.Settings.Registry._features["remindersPage"]
            check("S9l: remindersPage feature registered with apply callback", remFeature ~= nil and type(remFeature.apply) == "function")
            -- Direction 1: Loaded while disabled, then enabled via Settings while hiddenHandles.remindersCallout=true -> MUST stay hidden!
            curRemProf.reminders.enabled = true
            remFeature.apply()
            check("S9l: Astra R13 P2 #3 Dir 1 (stub): enabling already-loaded Reminders with saved hide keeps callout hidden",
                remNS.RemindersCallout.IsShown() == false and remNS.QUI_LayoutMode._gameplayHidden.remindersCallout == true)
            -- Direction 2: Switch to Profile B (disabled, unhidden), then enable via Settings -> MUST un-suppress and show callout!
            curRemProf = remProfB
            remCore.db.profile = remProfB
            remNS.QUI_LayoutMode:EnforceGameplayVisibility(true)
            curRemProf.reminders.enabled = true
            remFeature.apply()
            check("S9l: Astra R13 P2 #3 Dir 2 (stub): enabling already-loaded Reminders on unhidden profile shows callout",
                remNS.RemindersCallout.IsShown() == true and remNS.QUI_LayoutMode._gameplayHidden.remindersCallout == nil)
            -- Repeat BOTH directions post-hydration (full layoutmode.lua)!
            local roNS = {}
            assert(loadfile("QUI_Options/bootstrap.lua"))("QUI_Options", roNS)
            assert(loadfile("modules/layout/layoutmode.lua"))("QUI_Options", roNS)
            remNS.QUI_LayoutMode:_EnsureBuiltInsRegistered()
            curRemProf = remProfA
            remCore.db.profile = remProfA
            curRemProf.reminders.enabled = false
            remNS.RemindersCallout.Hide()
            remNS.QUI_LayoutMode:EnforceGameplayVisibility(true)
            curRemProf.reminders.enabled = true
            remFeature.apply()
            check("S9l: Astra R13 P2 #3 Dir 1 (hydrated): enabling Reminders with saved hide keeps callout hidden",
                remNS.RemindersCallout.IsShown() == false and remNS.QUI_LayoutMode._gameplayHidden.remindersCallout == true)
            curRemProf = remProfB
            remCore.db.profile = remProfB
            curRemProf.reminders.enabled = false
            remNS.RemindersCallout.Hide()
            remNS.QUI_LayoutMode:EnforceGameplayVisibility(true)
            curRemProf.reminders.enabled = true
            remFeature.apply()
            check("S9l: Astra R13 P2 #3 Dir 2 (hydrated): enabling Reminders on unhidden profile shows callout",
                remNS.RemindersCallout.IsShown() == true and remNS.QUI_LayoutMode._gameplayHidden.remindersCallout == nil)
            _G.CreateFrame = function() return mkFrameIO() end
        end

        -- Suite 9m (R13 — Astra R12 Spec P2 #2, #3 & Opus R12 #3, #4):
        --   Real layoutmode.lua remindersCallout fallback behavior:
        --   (a) Does NOT consume saved hide before real callout.lua loads (even if DamageMeter loads first!)
        --   (b) Preserves pre-registered real remindersCallout def when hydrating
        --   (c) Omits fallback when QUI_Reminders is disabled or missing; refuses commit/mover if load fails
        --   (d) In-combat fallback setEnabled queues policy-gated deferred load without calling EnsureLoaded!
        local function makeLayoutModeHarness(opts)
            local p = opts.profile or { reminders = { enabled = false }, layoutMode = { hiddenHandles = {} } }
            local lmLoaded = opts.loaded or {}
            local lmEnabled = opts.enabled or { QUI_Reminders = true, QUI_DamageMeter = true }
            local lmExists = opts.exists or { QUI_Reminders = true, QUI_DamageMeter = true }
            local lmFailLoad = opts.failLoad or {}
            local lmInCombat = opts.inCombat == true
            local queuedDeferred = {}
            local ensureCalls = 0
            local realHiddenApplied = 0
            local realUnhiddenApplied = 0
            local lmFrames = {}
            local lmTimers = {}
            local cCore = { db = { profile = p } }
            local lNS = {
                L = setmetatable({}, { __index = function(_, k) return k end }),
                SafeCall = function(_, fn, ...) return pcall(fn, ...) end,
                SafeCallMethod = function(_, obj, m, ...)
                    if obj and type(obj[m]) == "function" then return pcall(obj[m], obj, ...) end
                    return false
                end,
                WhenLoggedIn = function(fn) fn() end,
                RunAfterFirstFrame = function(fn) fn() end,
                Addon = cCore,
                Helpers = { GetCore = function() return cCore end },
                UIKit = { GetPixelSize = function() return 1 end },
            }
            cCore._ns = lNS
            _G.QUI = cCore
            _G.InCombatLockdown = function() return lmInCombat end
            _G.CreateFrame = function()
                local f = mkFrameIO()
                lmFrames[#lmFrames + 1] = f
                return f
            end
            _G.C_Timer = {
                After = function(delay, fn)
                    if delay == 0 then
                        fn()
                    else
                        lmTimers[#lmTimers + 1] = { delay = delay, fn = fn }
                    end
                end,
            }
            _G.C_AddOns = {
                IsAddOnLoaded = function(f) return lmLoaded[f] == true end,
                DoesAddOnExist = function(f) return lmExists[f] == true end,
                GetAddOnEnableState = function(f) return lmEnabled[f] and 2 or 0 end,
                LoadAddOn = function(f)
                    if not lmExists[f] then return false, "MISSING" end
                    if not lmEnabled[f] then return false, "DISABLED" end
                    if lmFailLoad[f] then return false, "DEP_MISSING" end
                    lmLoaded[f] = true
                    if f == "QUI_Reminders" then
                        lNS.QUI_LayoutMode:RegisterElement({
                            key = "remindersCallout",
                            label = "Reminder Callout",
                            group = "QoL",
                            order = 9.5,
                            isOwned = true,
                            _isRealCallout = true,
                            isEnabled = function()
                                local cur = cCore.db.profile
                                return cur.reminders and cur.reminders.enabled == true
                            end,
                            setEnabled = function(v)
                                local cur = cCore.db.profile
                                cur.reminders.enabled = v and true or false
                            end,
                            setGameplayHidden = function(hide)
                                if hide then
                                    realHiddenApplied = realHiddenApplied + 1
                                else
                                    realUnhiddenApplied = realUnhiddenApplied + 1
                                end
                            end,
                            getFrame = function() return _G.QUI_RemindersCallout end,
                        })
                    end
                    return true
                end,
            }
            assert(loadfile("core/addon_manifest.lua"))("QUI", lNS)
            assert(loadfile("modules/layout/layoutmode_stub.lua"))("QUI", lNS)
            assert(loadfile("core/addon_loader.lua"))("QUI", lNS)
            if opts.wrapLoader then
                local origEnsure = lNS.AddonLoader.EnsureLoaded
                lNS.AddonLoader.EnsureLoaded = function(self, f)
                    ensureCalls = ensureCalls + 1
                    return origEnsure(self, f)
                end
                local origQueue = lNS.AddonLoader.QueueDeferredLoad
                lNS.AddonLoader.QueueDeferredLoad = function(self, f, cb, gated, dropCb)
                    queuedDeferred[#queuedDeferred + 1] = { folder = f, gated = gated, hasDrop = type(dropCb) == "function" }
                    return origQueue(self, f, cb, gated, dropCb)
                end
            end
            if opts.preRegisterReal then
                lNS.QUI_LayoutMode:RegisterElement({
                    key = "remindersCallout",
                    label = "Reminder Callout",
                    group = "QoL",
                    order = 9.5,
                    isOwned = true,
                    _realTag = "callout",
                    setGameplayHidden = function() end,
                })
            end
            local bNS = {}
            assert(loadfile("QUI_Options/bootstrap.lua"))("QUI_Options", bNS)
            assert(loadfile("modules/layout/layoutmode.lua"))("QUI_Options", bNS)
            lNS.QUI_LayoutMode:_EnsureBuiltInsRegistered()
            return {
                ns = lNS,
                core = cCore,
                profile = p,
                loaded = lmLoaded,
                enabled = lmEnabled,
                exists = lmExists,
                failLoad = lmFailLoad,
                setCombat = function(v) lmInCombat = v; _G.InCombatLockdown = function() return lmInCombat end end,
                fireEvent = function(ev)
                    for i = 1, #lmFrames do
                        local h = lmFrames[i]
                        if h._events[ev] and h._scripts["OnEvent"] then
                            h._scripts["OnEvent"](h, ev)
                        end
                    end
                    if ev == "PLAYER_REGEN_ENABLED" then laterFrames() end
                end,
                getRealHidden = function() return realHiddenApplied end,
                getRealUnhidden = function() return realUnhiddenApplied end,
                getEnsureCalls = function() return ensureCalls end,
                queued = queuedDeferred,
            }
        end

        -- (a) Astra R12 Spec P2 #2: Fallback callout does NOT consume saved hide when DamageMeter loads first!
        _G.QUI_RemindersCallout = nil
        local hmA = makeLayoutModeHarness({
            profile = {
                damageMeter = { native = { enabled = false } },
                reminders = { enabled = false },
                spellReminders = { enabled = false },
                bags = { enabled = false },
                layoutMode = { hiddenHandles = {} },
            },
        })
        check("S9m: fallback remindersCallout omits setGameplayHidden so unloaded hide is not consumed",
            hmA.ns.QUI_LayoutMode._elements["remindersCallout"] ~= nil
            and hmA.ns.QUI_LayoutMode._elements["remindersCallout"].setGameplayHidden == nil)
        -- Now simulate post-startup profile import enabling both DamageMeter & Reminders with remindersCallout hidden:
        hmA.profile.damageMeter.native.enabled = true
        hmA.profile.reminders.enabled = true
        hmA.profile.layoutMode.hiddenHandles.remindersCallout = true
        -- Load DamageMeter FIRST -> runs LoadNow -> EnforceGameplayVisibility() while QUI_Reminders still unloaded!
        hmA.ns.AddonLoader:EnsureLoaded("QUI_DamageMeter")
        check("S9m: loading DamageMeter first does NOT mark unloaded remindersCallout as _gameplayHidden",
            hmA.ns.QUI_LayoutMode._gameplayHidden["remindersCallout"] == nil and hmA.getRealHidden() == 0)
        -- Now load QUI_Reminders -> registers real callout & LoadNow enforces saved hide on REAL setGameplayHidden!
        hmA.ns.AddonLoader:EnsureLoaded("QUI_Reminders")
        check("S9m: loading QUI_Reminders after DamageMeter applies saved hide to real callout setGameplayHidden",
            hmA.getRealHidden() == 1 and hmA.ns.QUI_LayoutMode._gameplayHidden["remindersCallout"] == true)

        -- (b) Opus R12 #3: Pre-registered real remindersCallout is preserved across layoutmode.lua hydration!
        local hmB = makeLayoutModeHarness({ preRegisterReal = true })
        check("S9m: hydrating layoutmode.lua preserves pre-registered real remindersCallout def",
            hmB.ns.QUI_LayoutMode._elements["remindersCallout"] ~= nil
            and hmB.ns.QUI_LayoutMode._elements["remindersCallout"]._realTag == "callout")

        -- (c) Astra R12 Spec P2 #3 & Opus R12 #4: Disabled or missing QUI_Reminders omits fallback,
        --     AND toggling ON after QUI_Reminders becomes disabled does NOT write enabled=true or create a mover!
        local hmDisabled = makeLayoutModeHarness({ enabled = { QUI_Reminders = false } })
        check("S9m: disabled QUI_Reminders does not register fallback remindersCallout",
            hmDisabled.ns.QUI_LayoutMode._elements["remindersCallout"] == nil)
        local hmMissing = makeLayoutModeHarness({ exists = { QUI_Reminders = false }, enabled = { QUI_Reminders = true } })
        check("S9m: missing QUI_Reminders does not register fallback remindersCallout",
            hmMissing.ns.QUI_LayoutMode._elements["remindersCallout"] == nil)
        local hmFailToggle = makeLayoutModeHarness({
            profile = { reminders = { enabled = false }, layoutMode = { hiddenHandles = { remindersCallout = true } } },
            enabled = { QUI_Reminders = true },
        })
        hmFailToggle.enabled.QUI_Reminders = false -- disabled in AddOns list before user clicks ON!
        hmFailToggle.ns.QUI_LayoutMode.isActive = true
        hmFailToggle.ns.QUI_LayoutMode:SetElementEnabled("remindersCallout", true)
        hmFailToggle.ns.QUI_LayoutMode.isActive = false
        check("S9m: clicking ON when QUI_Reminders becomes disabled leaves enabled=false, no mover, and preserves saved hide",
            hmFailToggle.profile.reminders.enabled == false
            and hmFailToggle.ns.QUI_LayoutMode._handles["remindersCallout"] == nil
            and hmFailToggle.profile.layoutMode.hiddenHandles.remindersCallout == true)

        -- Opus R13 #2 (M9/M10) + Astra R13 P2 #4: ACTUAL LoadAddOn returning false,"DEP_MISSING" (passes pre-checks!)
        local hmLoadFail = makeLayoutModeHarness({
            profile = { reminders = { enabled = false }, layoutMode = { hiddenHandles = { remindersCallout = true } } },
            enabled = { QUI_Reminders = true },
            failLoad = { QUI_Reminders = true },
        })
        hmLoadFail.ns.QUI_LayoutMode.isActive = true
        hmLoadFail.ns.QUI_LayoutMode:SetElementEnabled("remindersCallout", true)
        hmLoadFail.ns.QUI_LayoutMode.isActive = false
        check("S9m: actual LoadAddOn DEP_MISSING failure rolls back enabled=false, skips mover, and keeps saved hide (Opus M9/M10)",
            hmLoadFail.profile.reminders.enabled == false
            and hmLoadFail.ns.QUI_LayoutMode._handles["remindersCallout"] == nil
            and hmLoadFail.profile.layoutMode.hiddenHandles.remindersCallout == true
            and hmLoadFail.loaded["QUI_Reminders"] ~= true)

        -- Astra R13 P2 #4: layoutmode_ui.lua drawer OnClick MUST NOT call ClearHiddenState before SetElementEnabled!
        local uiSrc = readAll("modules/layout/layoutmode_ui.lua")
        local clickIdx = assert(uiSrc:find('toggleBtn:SetScript("OnClick"', 1, true), "drawer toggle OnClick not found")
        local clickEnd = assert(uiSrc:find("UpdateToggleVisual()", clickIdx, true), "UpdateToggleVisual not found")
        local clickSlice = uiSrc:sub(clickIdx, clickEnd)
        check("S9m: layoutmode_ui.lua drawer OnClick delegates hidden-state clearing to SetElementEnabled (Astra R13 P2 #4)",
            clickSlice:find("ClearHiddenState", 1, true) == nil
            and clickSlice:find("um:SetElementEnabled(key, newState)", 1, true) ~= nil)

        -- Successful OOC toggle ON clears hiddenHandles AND clears _gameplayHidden applied during LoadNow!
        local hmSuccessToggle = makeLayoutModeHarness({
            profile = { reminders = { enabled = false }, layoutMode = { hiddenHandles = { remindersCallout = true } } },
            enabled = { QUI_Reminders = true },
        })
        hmSuccessToggle.ns.QUI_LayoutMode:SetElementEnabled("remindersCallout", true)
        check("S9m: successful OOC fallback enable clears saved hide and un-hides callout",
            hmSuccessToggle.profile.reminders.enabled == true
            and hmSuccessToggle.loaded["QUI_Reminders"] == true
            and hmSuccessToggle.profile.layoutMode.hiddenHandles.remindersCallout == nil
            and hmSuccessToggle.ns.QUI_LayoutMode._gameplayHidden.remindersCallout == nil
            and hmSuccessToggle.getRealUnhidden() >= 1)

        -- (d) Opus R12 minor + Astra R13 P2 #4: in-combat fallback setEnabled(true) queues policy-gated load with
        --     failure/drop rollback against the originating profile!
        local hmCombat = makeLayoutModeHarness({
            profile = { reminders = { enabled = false }, layoutMode = { hiddenHandles = { remindersCallout = true } } },
            inCombat = true,
            failLoad = { QUI_Reminders = true },
            wrapLoader = true,
        })
        hmCombat.ns.QUI_LayoutMode:SetElementEnabled("remindersCallout", true)
        check("S9m: in-combat fallback remindersCallout enable queues policy-gated deferred load with rollback (0 EnsureLoaded)",
            hmCombat.profile.reminders.enabled == true and hmCombat.getEnsureCalls() == 0
            and #hmCombat.queued == 1 and hmCombat.queued[1].folder == "QUI_Reminders"
            and hmCombat.queued[1].gated == true and hmCombat.queued[1].hasDrop == true)
        hmCombat.setCombat(false)
        hmCombat.fireEvent("PLAYER_REGEN_ENABLED")
        check("S9m: combat-deferred fallback load failure at regen rolls back enabled=false and restores saved hide (Astra R13 P2 #4)",
            hmCombat.profile.reminders.enabled == false
            and hmCombat.profile.layoutMode.hiddenHandles.remindersCallout == true
            and hmCombat.loaded["QUI_Reminders"] ~= true)

        -- Combat-deferred profile switch before regen rolls back ONLY the originating profile!
        local hmCombatSwitch = makeLayoutModeHarness({
            profile = { reminders = { enabled = false }, layoutMode = { hiddenHandles = { remindersCallout = true } } },
            inCombat = true,
        })
        local origCombatProf = hmCombatSwitch.profile
        local otherCombatProf = { reminders = { enabled = false }, layoutMode = { hiddenHandles = {} } }
        hmCombatSwitch.ns.QUI_LayoutMode:SetElementEnabled("remindersCallout", true)
        hmCombatSwitch.core.db.profile = otherCombatProf
        hmCombatSwitch.setCombat(false)
        hmCombatSwitch.fireEvent("PLAYER_REGEN_ENABLED")
        check("S9m: combat-deferred fallback cancelled by profile switch rolls back originating profile only",
            origCombatProf.reminders.enabled == false
            and origCombatProf.layoutMode.hiddenHandles.remindersCallout == true
            and otherCombatProf.reminders.enabled == false
            and otherCombatProf.layoutMode.hiddenHandles.remindersCallout == nil
            and hmCombatSwitch.loaded["QUI_Reminders"] ~= true)

        -- R15 (Astra R14 P2 #2): All 3 deferred remindersCallout snapshot/rollback scenarios + successful deferred regen!
        -- (i) Double click in combat before load failure preserves original prevEnabled=false & prevHidden=true!
        local hmDbl = makeLayoutModeHarness({
            profile = { reminders = { enabled = false }, layoutMode = { hiddenHandles = { remindersCallout = true } } },
            inCombat = true,
            failLoad = { QUI_Reminders = true },
        })
        hmDbl.ns.QUI_LayoutMode:SetElementEnabled("remindersCallout", true)
        hmDbl.ns.QUI_LayoutMode:SetElementEnabled("remindersCallout", true)
        hmDbl.setCombat(false)
        hmDbl.fireEvent("PLAYER_REGEN_ENABLED")
        check("S9n: double combat enable click followed by load failure still rolls back enabled=false and saved hide",
            hmDbl.profile.reminders.enabled == false
            and hmDbl.profile.layoutMode.hiddenHandles.remindersCallout == true)

        -- (ii) Enable on Profile A in combat, switch to Profile B where spellReminders.enabled=true ->
        --      QUI_Reminders LOADS at regen -> Profile A is rolled back (enabled=false, saved hide restored), B untouched!
        local hmSpellB = makeLayoutModeHarness({
            profile = {
                reminders = { enabled = false },
                spellReminders = { enabled = false },
                layoutMode = { hiddenHandles = { remindersCallout = true } },
            },
            inCombat = true,
        })
        local profA = hmSpellB.profile
        local profB = {
            reminders = { enabled = false },
            spellReminders = { enabled = true },
            layoutMode = { hiddenHandles = {} },
        }
        hmSpellB.ns.QUI_LayoutMode:SetElementEnabled("remindersCallout", true)
        hmSpellB.core.db.profile = profB
        hmSpellB.setCombat(false)
        hmSpellB.fireEvent("PLAYER_REGEN_ENABLED")
        check("S9n: switch to Profile B with Spell Reminders enabled rolls back Profile A on shared addon load",
            hmSpellB.loaded["QUI_Reminders"] == true
            and profA.reminders.enabled == false
            and profA.layoutMode.hiddenHandles.remindersCallout == true
            and profB.reminders.enabled == false
            and profB.layoutMode.hiddenHandles.remindersCallout == nil)

        -- (iii) Enable on Profile A in combat, then full/selective profile import or direct mutation supersedes
        --       before regen -> independently test EVERY supersession guard (Opus R15 Survivor #4 + Astra R15 P2 #2)!
        do
            -- (iii-a) Full profile import replacing tables
            local hmImport = makeLayoutModeHarness({
                profile = { reminders = { enabled = false }, layoutMode = { hiddenHandles = { remindersCallout = true } } },
                inCombat = true,
                failLoad = { QUI_Reminders = true },
            })
            hmImport.ns.QUI_LayoutMode:SetElementEnabled("remindersCallout", true)
            hmImport.profile.reminders = { enabled = false }
            hmImport.profile.layoutMode = { hiddenHandles = {} }
            hmImport.setCombat(false)
            hmImport.fireEvent("PLAYER_REGEN_ENABLED")
            check("S9n: full profile import superseding pending combat enable prevents obsolete rollback overwrite",
                hmImport.profile.reminders.enabled == false
                and hmImport.profile.layoutMode.hiddenHandles.remindersCallout == nil)

            -- (iii-b) Unrelated selective import (no importGen bump, same tables) MUST NOT supersede rollback!
            local hmBags = makeLayoutModeHarness({
                profile = { reminders = { enabled = false }, bags = { enabled = false }, layoutMode = { hiddenHandles = { remindersCallout = true } } },
                inCombat = true,
                failLoad = { QUI_Reminders = true },
            })
            hmBags.ns.QUI_LayoutMode:SetElementEnabled("remindersCallout", true)
            hmBags.profile.bags.enabled = true -- Bags-only selective copy keeps all 3 tracked tables & importGen unchanged
            hmBags.setCombat(false)
            hmBags.fireEvent("PLAYER_REGEN_ENABLED")
            check("S9n: unrelated selective copy (unchanged importGen & tables) still rolls back failed Reminders enable (Astra R15 P2 #2)",
                hmBags.profile.reminders.enabled == false
                and hmBags.profile.layoutMode.hiddenHandles.remindersCallout == true)

            -- (iii-c) importGen-only bump (same 3 table identities, enabled still true!) MUST supersede rollback!
            local hmGen = makeLayoutModeHarness({
                profile = { reminders = { enabled = false }, layoutMode = { hiddenHandles = { remindersCallout = true } } },
                inCombat = true,
                failLoad = { QUI_Reminders = true },
            })
            hmGen.ns.QUI_LayoutMode:SetElementEnabled("remindersCallout", true)
            hmGen.ns._quiProfileImportGen = { [hmGen.profile] = 1 }
            hmGen.setCombat(false)
            hmGen.fireEvent("PLAYER_REGEN_ENABLED")
            check("S9n: scoped _quiProfileImportGen bump with unchanged table identities supersedes rollback (Opus R15 #4)",
                hmGen.profile.reminders.enabled == true
                and hmGen.profile.layoutMode.hiddenHandles.remindersCallout == nil)

            -- (iii-d) remindersTbl identity change ONLY (same layoutTbl, hiddenTbl, importGen) supersedes rollback!
            local hmRemId = makeLayoutModeHarness({
                profile = { reminders = { enabled = false }, layoutMode = { hiddenHandles = { remindersCallout = true } } },
                inCombat = true,
                failLoad = { QUI_Reminders = true },
            })
            hmRemId.ns.QUI_LayoutMode:SetElementEnabled("remindersCallout", true)
            hmRemId.profile.reminders = { enabled = true }
            hmRemId.setCombat(false)
            hmRemId.fireEvent("PLAYER_REGEN_ENABLED")
            check("S9n: reminders table replacement alone supersedes rollback (Opus R15 #4)",
                hmRemId.profile.reminders.enabled == true
                and hmRemId.profile.layoutMode.hiddenHandles.remindersCallout == nil)

            -- (iii-e) layoutTbl identity change ONLY (same remindersTbl, same hiddenTbl ref, same importGen) supersedes rollback!
            local hmLayId = makeLayoutModeHarness({
                profile = { reminders = { enabled = false }, layoutMode = { hiddenHandles = { remindersCallout = true } } },
                inCombat = true,
                failLoad = { QUI_Reminders = true },
            })
            hmLayId.ns.QUI_LayoutMode:SetElementEnabled("remindersCallout", true)
            local sameHiddenRef = hmLayId.profile.layoutMode.hiddenHandles
            hmLayId.profile.layoutMode = { hiddenHandles = sameHiddenRef }
            hmLayId.setCombat(false)
            hmLayId.fireEvent("PLAYER_REGEN_ENABLED")
            check("S9n: layoutMode table replacement alone supersedes rollback (Opus R15 #4)",
                hmLayId.profile.reminders.enabled == true
                and hmLayId.profile.layoutMode.hiddenHandles.remindersCallout == nil)

            -- (iii-f) hiddenTbl identity change ONLY supersedes rollback!
            local hmHidId = makeLayoutModeHarness({
                profile = { reminders = { enabled = false }, layoutMode = { hiddenHandles = { remindersCallout = true } } },
                inCombat = true,
                failLoad = { QUI_Reminders = true },
            })
            hmHidId.ns.QUI_LayoutMode:SetElementEnabled("remindersCallout", true)
            hmHidId.profile.layoutMode.hiddenHandles = {}
            hmHidId.setCombat(false)
            hmHidId.fireEvent("PLAYER_REGEN_ENABLED")
            check("S9n: hiddenHandles table replacement alone supersedes rollback (Opus R15 #4)",
                hmHidId.profile.reminders.enabled == true
                and hmHidId.profile.layoutMode.hiddenHandles.remindersCallout == nil)

            -- (iii-g) reminders.enabled externally cleared to false (same tables, same importGen) supersedes rollback!
            local hmDis = makeLayoutModeHarness({
                profile = { reminders = { enabled = false }, layoutMode = { hiddenHandles = { remindersCallout = true } } },
                inCombat = true,
                failLoad = { QUI_Reminders = true },
            })
            hmDis.ns.QUI_LayoutMode:SetElementEnabled("remindersCallout", true)
            hmDis.profile.reminders.enabled = false
            hmDis.setCombat(false)
            hmDis.fireEvent("PLAYER_REGEN_ENABLED")
            check("S9n: clearing reminders.enabled before regen supersedes rollback without re-hiding (Opus R15 #4)",
                hmDis.profile.reminders.enabled == false
                and hmDis.profile.layoutMode.hiddenHandles.remindersCallout == nil)
        end

        -- (iv) Successful combat-deferred load on SAME profile enforces visibility & refreshes Reminders!
        local hmSuccDef = makeLayoutModeHarness({
            profile = { reminders = { enabled = false }, layoutMode = { hiddenHandles = { remindersCallout = true } } },
            inCombat = true,
        })
        local remRefreshCalls = 0
        hmSuccDef.ns.Reminders = { Refresh = function() remRefreshCalls = remRefreshCalls + 1 end }
        hmSuccDef.ns.QUI_LayoutMode:SetElementEnabled("remindersCallout", true)
        hmSuccDef.setCombat(false)
        hmSuccDef.fireEvent("PLAYER_REGEN_ENABLED")
        check("S9n: successful combat-deferred enable on same profile enforces visibility and refreshes Reminders",
            hmSuccDef.loaded["QUI_Reminders"] == true
            and hmSuccDef.profile.reminders.enabled == true
            and hmSuccDef.profile.layoutMode.hiddenHandles.remindersCallout == nil
            and remRefreshCalls >= 1)

        -- R15 (Opus R14 Blocking + Astra R14 P2 #1, P2 #3, P3 #4):
        --   (1) Clearing saved hides restores Show() on buffFrame, debuffFrame, incomingCasts, totemBar,
        --       raidMarkersBar, rangeCheck, consumables, rotationAssistIcon, partyKeystones whose refreshes
        --       do NOT call frame:Show(), while keeping refresh-only conditional hiding for crosshair & combatTimer!
        --   (2) Failed refresh on refresh-only crosshair MUST NOT fall through to Show() and MUST retain _gameplayHidden!
        --   (3) Combat SetElementEnabled in BOTH stub and hydrated LayoutMode defers visibility restore without
        --       running setGameplayHidden in combat, retains _gameplayHidden until regen, and restores on regen!
        do
            local alwaysShowKeys = {
                { key = "buffFrame",      frame = "QUI_BuffIconContainer",   refresh = "QUI_RefreshBuffBorders",    dbKey = "buffBorders", enabledField = "enableBuffs" },
                { key = "debuffFrame",    frame = "QUI_DebuffIconContainer", refresh = "QUI_RefreshBuffBorders",    dbKey = "buffBorders", enabledField = "enableDebuffs" },
                { key = "totemBar",       frame = "QUI_TotemBar",            refresh = "QUI_RefreshTotemBar",       dbKey = "totemBar", enabledField = "enabled" },
                { key = "raidMarkersBar", frame = "QUI_RaidMarkersBar",      refresh = "QUI_RefreshRaidMarkersBar", dbKey = "raidMarkersBar", enabledField = "enabled" },
            }
            local conditionalKeys = {
                { key = "incomingCasts",  frame = "QUI_IncomingCasts",    nsRefresh = "QUI_IncomingCasts",    dbKey = "incomingCasts", enabledField = "enabled" },
                { key = "consumables",    frame = "QUI_ConsumablesFrame", regRefresh = true,                  generalField = "consumableCheckEnabled", ownerDriven = true },
                { key = "partyKeystones", frame = "QUIKeyTrackerFrame",   refresh = "QUI_RefreshKeyTracker",  generalField = "keyTrackerEnabled",      ownerDriven = true },
                { key = "mplusTimer",     frame = "QUI_MPlusTimerFrame",  mplusReconcile = true,              dbKey = "mplusTimer", enabledField = "enabled", ownerDriven = true },
                { key = "lootFrame",      frame = "QUI_LootFrame",        lootReconcile = true,               dbKey = "loot",       enabledField = "enabled", ownerDriven = true },
            }
            local savedFrames = {}
            local function makeAuditFrame()
                local f = { _shown = true, _alpha = 1, _mouse = true, _showCalls = 0 }
                function f:Show() self._shown = true; self._showCalls = self._showCalls + 1 end
                function f:Hide() self._shown = false end
                function f:IsShown() return self._shown end
                function f:SetAlpha(a) self._alpha = a end
                function f:GetAlpha() return self._alpha end
                function f:EnableMouse(m) self._mouse = m and true or false end
                return f
            end
            local function runRestoreAudit(hydrated)
                local prof = {
                    buffBorders = { enableBuffs = true, enableDebuffs = true },
                    incomingCasts = { enabled = true },
                    mplusTimer = { enabled = true },
                    loot = { enabled = true },
                    totemBar = { enabled = true },
                    raidMarkersBar = { enabled = true },
                    rangeCheck = { enabled = true },
                    rotationAssistIcon = { enabled = true },
                    crosshair = { enabled = true, onlyInCombat = true },
                    combatTimer = { enabled = true },
                    general = { consumableCheckEnabled = true, keyTrackerEnabled = true },
                    layoutMode = { hiddenHandles = {} },
                }
                local framesByKey = {}
                local refreshCounts = {}
                local regMods = {}
                local condSessionActive = {
                    consumables = true,
                    partyKeystones = true,
                    mplusTimer = true,
                    lootFrame = true,
                }
                local failTotemRefresh = false
                local returnFalseTotemRefresh = false
                local failConsumablesRefresh = false
                local returnFalseConsumablesRefresh = false
                local failICRefresh = false
                local returnFalseICRefresh = false
                local icObj = { Refresh = function()
                    if failICRefresh then error("incomingCasts refresh boom") end
                    refreshCounts.incomingCasts = (refreshCounts.incomingCasts or 0) + 1
                    if returnFalseICRefresh then return false end
                end }
                local mplusObj = {
                    ReconcileGameplayVisibility = function()
                        refreshCounts.mplusTimer = (refreshCounts.mplusTimer or 0) + 1
                        if condSessionActive.mplusTimer then
                            framesByKey.mplusTimer:Show()
                        else
                            framesByKey.mplusTimer:Hide()
                        end
                    end,
                }
                local lootObj = {
                    ReconcileGameplayVisibility = function()
                        refreshCounts.lootFrame = (refreshCounts.lootFrame or 0) + 1
                        if condSessionActive.lootFrame then
                            framesByKey.lootFrame:Show()
                        else
                            framesByKey.lootFrame:Hide()
                        end
                    end,
                }
                savedFrames.QUI_MPlusTimer = _G.QUI_MPlusTimer
                _G.QUI_MPlusTimer = mplusObj
                local function bindKey(item, startShown)
                    local f = makeAuditFrame()
                    f._shown = startShown
                    f._showCalls = 0
                    savedFrames[item.frame] = _G[item.frame]
                    _G[item.frame] = f
                    framesByKey[item.key] = f
                    prof.layoutMode.hiddenHandles[item.key] = true
                    if item.refresh then
                        if savedFrames[item.refresh] == nil then
                            savedFrames[item.refresh] = _G[item.refresh]
                        end
                        local refName = item.refresh
                        local itemKey = item.key
                        local isOwner = item.ownerDriven == true
                        _G[refName] = function()
                            if refName == "QUI_RefreshTotemBar" then
                                if failTotemRefresh then error("totemBar refresh boom") end
                                refreshCounts[refName] = (refreshCounts[refName] or 0) + 1
                                if returnFalseTotemRefresh then return false end
                                return
                            end
                            refreshCounts[refName] = (refreshCounts[refName] or 0) + 1
                            if isOwner then
                                if condSessionActive[itemKey] then f:Show() else f:Hide() end
                            end
                        end
                    elseif item.regRefresh then
                        local itemKey = item.key
                        regMods[itemKey] = {
                            refresh = function()
                                if itemKey == "consumables" and failConsumablesRefresh then
                                    error("consumables refresh boom")
                                end
                                refreshCounts[itemKey] = (refreshCounts[itemKey] or 0) + 1
                                if itemKey == "consumables" and returnFalseConsumablesRefresh then
                                    return false
                                end
                                if condSessionActive[itemKey] then f:Show() else f:Hide() end
                            end,
                        }
                    end
                end
                for _, item in ipairs(alwaysShowKeys) do bindKey(item, true) end
                for _, item in ipairs(conditionalKeys) do bindKey(item, true) end
                local chF = makeAuditFrame(); chF:Show()
                local ctF = makeAuditFrame(); ctF:Show()
                savedFrames.QUI_Crosshair = _G.QUI_Crosshair; _G.QUI_Crosshair = chF
                savedFrames.QUI_CombatTimer = _G.QUI_CombatTimer; _G.QUI_CombatTimer = ctF
                savedFrames.QUI_RefreshCrosshair = _G.QUI_RefreshCrosshair
                savedFrames.QUI_RefreshCombatTimer = _G.QUI_RefreshCombatTimer
                local failCrosshairRefresh = false
                _G.QUI_RefreshCrosshair = function()
                    if failCrosshairRefresh then error("crosshair refresh boom") end
                    if prof.crosshair.onlyInCombat and not _G.InCombatLockdown() then
                        chF:Hide()
                    else
                        chF:Show()
                    end
                end
                -- Opus R15 Survivor #1: Realistic combatTimer refresh does NOT call Hide() OOC
                -- (matching real modules/qol/combattimer.lua), so ctF stays hidden ONLY if combatTimer
                -- is in REFRESH_ONLY_UNHIDE_KEYS!
                local ctRefreshCalls = 0
                _G.QUI_RefreshCombatTimer = function()
                    ctRefreshCalls = ctRefreshCalls + 1
                end
                prof.layoutMode.hiddenHandles.crosshair = true
                prof.layoutMode.hiddenHandles.combatTimer = true

                local hm = makeLayoutModeHarness({ profile = prof, inCombat = false })
                hm.ns.QUI_IncomingCasts = icObj
                hm.ns.MPlusTimer = mplusObj
                hm.ns.Addon = hm.ns.Addon or {}
                hm.ns.Addon.Loot = lootObj
                hm.ns.Registry = { _modules = regMods }
                local lm = hm.ns.QUI_LayoutMode
                if not hydrated then
                    -- Reset frames to visible because makeLayoutModeHarness's hydrated init ran above
                    for _, item in ipairs(alwaysShowKeys) do framesByKey[item.key]:Show() end
                    for _, item in ipairs(conditionalKeys) do framesByKey[item.key]:Show() end
                    chF:Show()
                    ctF:Show()
                    local stNS = {
                        L = hm.ns.L,
                        Helpers = hm.ns.Helpers,
                        SafeCall = hm.ns.SafeCall,
                        SafeCallMethod = hm.ns.SafeCallMethod,
                        QUI_IncomingCasts = icObj,
                        MPlusTimer = mplusObj,
                        Addon = { Loot = lootObj },
                        Registry = { _modules = regMods },
                    }
                    assert(loadfile("modules/layout/layoutmode_stub.lua"))("QUI", stNS)
                    lm = stNS.QUI_LayoutMode
                end
                lm:EnforceGameplayVisibility(true)
                for _, item in ipairs(alwaysShowKeys) do
                    assert(framesByKey[item.key]:IsShown() == false, "precondition hide failed: " .. item.key)
                end
                for _, item in ipairs(conditionalKeys) do
                    assert(framesByKey[item.key]:IsShown() == false, "precondition hide failed: " .. item.key)
                end
                assert(chF:IsShown() == false and ctF:IsShown() == false, "precondition hide crosshair/combatTimer")
                -- Clear saved hides while crosshair AND totemBar refreshes THROW!
                failCrosshairRefresh = true
                failTotemRefresh = true
                prof.layoutMode.hiddenHandles = {}
                lm:EnforceGameplayVisibility(true)
                -- Astra R15 P3 #3: throwing post-Show refresh on totemBar MUST re-hide & keep _gameplayHidden!
                local totemFailedCleanly = (framesByKey.totemBar:IsShown() == false
                    and lm._gameplayHidden.totemBar == true)
                -- Astra R16 P3 #5: explicit `false` refresh return on Show-first totemBar MUST ALSO re-hide & keep _gameplayHidden!
                failTotemRefresh = false
                returnFalseTotemRefresh = true
                lm:EnforceGameplayVisibility(true)
                local totemFalseFailedCleanly = (framesByKey.totemBar:IsShown() == false
                    and lm._gameplayHidden.totemBar == true)
                -- Recover totemBar refresh (returns nil) -> next forced pass restores totemBar & clears tracking!
                returnFalseTotemRefresh = false
                lm:EnforceGameplayVisibility(true)
                local totemRecovered = (framesByKey.totemBar:IsShown() == true
                    and lm._gameplayHidden.totemBar == nil and (refreshCounts.QUI_RefreshTotemBar or 0) >= 1)
                local allAlwaysShownAndRefreshed = true
                for _, item in ipairs(alwaysShowKeys) do
                    local refKey = item.refresh or item.key
                    local need = (refKey == "QUI_RefreshBuffBorders") and 2 or 1
                    if not framesByKey[item.key]:IsShown() or (refreshCounts[refKey] or 0) < need then
                        allAlwaysShownAndRefreshed = false
                    end
                end
                local allVisibleCondRestored = true
                for _, item in ipairs(conditionalKeys) do
                    local refKey = item.refresh or item.key
                    if not framesByKey[item.key]:IsShown() or (refreshCounts[refKey] or 0) < 1 then
                        allVisibleCondRestored = false
                    end
                end
                local crosshairSafeOnError = (chF:IsShown() == false and lm._gameplayHidden.crosshair == true)
                local combatTimerStayedHiddenOOC = (ctF:IsShown() == false and ctRefreshCalls >= 1
                    and lm._gameplayHidden.combatTimer == nil)
                failCrosshairRefresh = false
                lm:EnforceGameplayVisibility(true)
                local crosshairRecovered = (chF:IsShown() == false and lm._gameplayHidden.crosshair == nil)

                -- Astra R16 Standards (visibility-history cleanup):
                -- After unhide above, _gameplayHiddenWasShown MUST be cleared! So when incomingCasts (and all
                -- conditional frames) are now hidden and hidden->unhidden again, 0 Show() calls may occur!
                local wasShownClearedAfterUnhide = (lm._gameplayHiddenWasShown.incomingCasts == nil
                    and lm._gameplayHiddenWasShown.consumables == nil
                    and lm._gameplayHiddenWasShown.mplusTimer == nil
                    and lm._gameplayHiddenWasShown.lootFrame == nil)

                -- Astra R15 P2 #1 + R16: Initially-HIDDEN conditional frames (including mplusTimer & lootFrame)
                -- MUST NOT be forced visible on hide -> unhide!
                for k in pairs(condSessionActive) do condSessionActive[k] = false end
                for _, item in ipairs(conditionalKeys) do
                    framesByKey[item.key]:Hide()
                    framesByKey[item.key]._showCalls = 0
                    prof.layoutMode.hiddenHandles[item.key] = true
                end
                lm:EnforceGameplayVisibility(true)
                -- Opus R16 P3 + Astra R16 P3 #5: throwing OR returning false on conditional unhide path
                -- (both REFRESH_ONLY consumables and CONDITIONAL_SHOW incomingCasts) MUST retain _gameplayHidden!
                failConsumablesRefresh = true
                failICRefresh = true
                prof.layoutMode.hiddenHandles = {}
                lm:EnforceGameplayVisibility(true)
                local condThrowKept = (lm._gameplayHidden.consumables == true and lm._gameplayHidden.incomingCasts == true)
                failConsumablesRefresh = false
                failICRefresh = false
                returnFalseConsumablesRefresh = true
                returnFalseICRefresh = true
                lm:EnforceGameplayVisibility(true)
                local condFalseKept = (lm._gameplayHidden.consumables == true and lm._gameplayHidden.incomingCasts == true)
                returnFalseConsumablesRefresh = false
                returnFalseICRefresh = false
                lm:EnforceGameplayVisibility(true)
                local condRecoveredClean = (lm._gameplayHidden.consumables == nil and lm._gameplayHidden.incomingCasts == nil)
                local hiddenCondStayedHidden = true
                for _, item in ipairs(conditionalKeys) do
                    if framesByKey[item.key]:IsShown() ~= false or framesByKey[item.key]._showCalls ~= 0 then
                        hiddenCondStayedHidden = false
                    end
                end

                -- Astra R16 P2 #2 (audit level): Active -> hide -> condition expires while hidden -> unhide
                -- MUST keep all 4 owner-driven conditional frames (consumables, partyKeystones, mplusTimer, lootFrame) hidden!
                for k in pairs(condSessionActive) do condSessionActive[k] = true end
                for _, item in ipairs(conditionalKeys) do
                    if item.ownerDriven then
                        framesByKey[item.key]:Show()
                        prof.layoutMode.hiddenHandles[item.key] = true
                    end
                end
                lm:EnforceGameplayVisibility(true)
                for k in pairs(condSessionActive) do condSessionActive[k] = false end
                for _, item in ipairs(conditionalKeys) do
                    if item.ownerDriven then framesByKey[item.key]._showCalls = 0 end
                end
                prof.layoutMode.hiddenHandles = {}
                lm:EnforceGameplayVisibility(true)
                local expiredOwnerCondStayedHidden = true
                for _, item in ipairs(conditionalKeys) do
                    if item.ownerDriven and (framesByKey[item.key]:IsShown() ~= false or framesByKey[item.key]._showCalls ~= 0) then
                        expiredOwnerCondStayedHidden = false
                    end
                end
                -- ClearHiddenState also clears _gameplayHiddenWasShown!
                framesByKey.incomingCasts:Show()
                prof.layoutMode.hiddenHandles.incomingCasts = true
                lm:EnforceGameplayVisibility(true)
                assert(lm._gameplayHiddenWasShown.incomingCasts == true, "precondition: wasShown recorded")
                lm:ClearHiddenState("incomingCasts")
                local clearHiddenCleanedHistory = (lm._gameplayHidden.incomingCasts == nil
                    and lm._gameplayHiddenWasShown.incomingCasts == nil)

                -- Combat SetElementEnabled + OOC direct failed SetElementEnabled restore (Opus R15 Survivor #2)!
                local hostHidden = true
                local hostCbCalls = 0
                local hostEnabled = false
                local hostFailUnhide = false
                lm:RegisterElement({
                    key = "spellReminderHost",
                    label = "Spell Reminder Host",
                    group = "QoL",
                    order = 99,
                    isEnabled = function() return hostEnabled end,
                    setEnabled = function(v) hostEnabled = v end,
                    setGameplayHidden = function(hide)
                        hostCbCalls = hostCbCalls + 1
                        if not hide and hostFailUnhide then return false end
                        hostHidden = hide
                        return true
                    end,
                })
                lm._gameplayHidden["spellReminderHost"] = true
                prof.layoutMode.hiddenHandles["spellReminderHost"] = true
                hm.setCombat(true)
                lm:SetElementEnabled("spellReminderHost", true)
                local deferredInCombat = (hostCbCalls == 0 and hostHidden == true
                    and lm._gameplayHidden["spellReminderHost"] == true
                    and lm._deferredGameplayHides ~= nil and lm._deferredGameplayHides["spellReminderHost"] == true
                    and prof.layoutMode.hiddenHandles["spellReminderHost"] == nil)
                hm.setCombat(false)
                hostFailUnhide = true
                lm:EnforceGameplayVisibility(true)
                local failedKeptTracking = (hostHidden == true and lm._gameplayHidden["spellReminderHost"] == true)
                hostFailUnhide = false
                lm:EnforceGameplayVisibility(true)
                local restoredAfterRegen = (hostHidden == false and lm._gameplayHidden["spellReminderHost"] == nil)
                -- Opus R15 Survivor #2: direct OOC SetElementEnabled when restore fails MUST retain _gameplayHidden!
                lm._gameplayHidden["spellReminderHost"] = true
                prof.layoutMode.hiddenHandles["spellReminderHost"] = true
                hostHidden = true
                hostFailUnhide = true
                lm:SetElementEnabled("spellReminderHost", true)
                local directFailKeptTracking = (hostHidden == true and lm._gameplayHidden["spellReminderHost"] == true)
                hostFailUnhide = false
                lm:EnforceGameplayVisibility(true)
                local directFailRecovered = (hostHidden == false and lm._gameplayHidden["spellReminderHost"] == nil)

                for k, v in pairs(savedFrames) do _G[k] = v end
                return allAlwaysShownAndRefreshed, allVisibleCondRestored, hiddenCondStayedHidden,
                    totemFailedCleanly and totemFalseFailedCleanly and totemRecovered,
                    crosshairSafeOnError, combatTimerStayedHiddenOOC,
                    crosshairRecovered, deferredInCombat, failedKeptTracking, restoredAfterRegen,
                    directFailKeptTracking and directFailRecovered,
                    expiredOwnerCondStayedHidden,
                    condThrowKept and condFalseKept and condRecoveredClean,
                    wasShownClearedAfterUnhide and clearHiddenCleanedHistory
            end

            for _, isHydrated in ipairs({ false, true }) do
                local tag = isHydrated and "hydrated" or "stub"
                local allShown, visCond, hidCond, totFailRec, chErr, ctOOC, chRec, cbtDef, failKeep, regenRest, dirFail,
                    expOwnerHid, condFailKeep, histClean = runRestoreAudit(isHydrated)
                check("S9n (" .. tag .. "): clearing saved hides restores Show() and runs refresh on always-shown & initially-visible conditional frames (Opus/Astra R14/R15)",
                    allShown == true and visCond == true)
                check("S9n (" .. tag .. "): initially-hidden conditional frames (incl. mplusTimer & lootFrame) stay hidden with 0 Show() calls on unhide (Astra R15/R16)",
                    hidCond == true)
                check("S9n (" .. tag .. "): throwing or explicit-false Show-first post-refresh re-hides frame, retains _gameplayHidden, and retries cleanly (Astra R15/R16)",
                    totFailRec == true)
                check("S9n (" .. tag .. "): throwing or explicit-false conditional unhide refresh retains _gameplayHidden and recovers cleanly (Opus/Astra R16)",
                    condFailKeep == true)
                check("S9n (" .. tag .. "): owner-driven expired conditional frames (consumables, partyKeystones, mplusTimer, lootFrame) stay hidden on unhide (Astra R16 P2 #2)",
                    expOwnerHid == true)
                check("S9n (" .. tag .. "): _gameplayHiddenWasShown history clears cleanly on unhide and ClearHiddenState (Astra R16 Standards)",
                    histClean == true)
                check("S9n (" .. tag .. "): refresh-only combatTimer stays hidden OOC (realistic non-hiding mock); throwing crosshair refresh stays hidden & retries (Opus R15 #1)",
                    ctOOC == true and chErr == true and chRec == true)
                check("S9n (" .. tag .. "): SetElementEnabled defers in combat, retains _gameplayHidden on both regen & direct OOC restore failures, and recovers (Opus R15 #2)",
                    cbtDef == true and failKeep == true and regenRest == true and dirFail == true)
            end

            -- Astra R15 P2 #1 REAL MODULE PROBES (both stub & hydrated):
            -- Load REAL modules/qol/rangecheck.lua, modules/qol/consumablecheck.lua, and modules/combat/rotationassist.lua!
            local function runRealConditionalModuleProbes(hydrated)
                local consumablesTag = "S9n (" .. (hydrated and "hydrated" or "stub") .. ") Consumables"
                local savedGReal = {}
                local function setG(k, v)
                    if savedGReal[k] == nil then savedGReal[k] = _G[k] == nil and "__NIL__" or _G[k] end
                    _G[k] = v
                end
                local realFrames = {}
                local function mkRealWidget(name)
                    local w = {
                        _name = name, _shown = true, _alpha = 1, _events = {}, _unitEvents = {},
                        _scripts = {}, _text = "", _points = {}, _scale = 1, _w = 48, _h = 48, _showCalls = 0,
                    }
                    function w:Show()
                        self._showCalls = self._showCalls + 1
                        local was = self._shown
                        self._shown = true
                        if not was and self._scripts.OnShow then self._scripts.OnShow(self) end
                    end
                    function w:Hide()
                        local was = self._shown
                        self._shown = false
                        if was and self._scripts.OnHide then self._scripts.OnHide(self) end
                    end
                    function w:IsShown() return self._shown end
                    function w:SetShown(v) if v then self:Show() else self:Hide() end end
                    function w:SetAlpha(a) self._alpha = a end
                    function w:GetAlpha() return self._alpha end
                    function w:SetSize(ww, hh) self._w, self._h = ww, hh end
                    function w:GetSize() return self._w, self._h end
                    function w:GetWidth() return self._w end
                    function w:GetHeight() return self._h end
                    function w:SetScale(s) self._scale = s end
                    function w:GetScale() return self._scale end
                    function w:GetEffectiveScale() return self._scale end
                    function w:SetPoint(...) self._points = { { ... } } end
                    function w:GetPoint()
                        local p = self._points[1]
                        if p then return p[1], p[2], p[3], p[4], p[5] end
                        return "CENTER", _G.UIParent, "CENTER", 0, 0
                    end
                    function w:ClearAllPoints() self._points = {} end
                    function w:SetFrameStrata() end
                    function w:SetFrameLevel() end
                    function w:SetClampedToScreen() end
                    function w:EnableMouse() end
                    function w:SetMovable() end
                    function w:RegisterForDrag() end
                    function w:SetBackdrop() end
                    function w:SetBackdropColor() end
                    function w:SetBackdropBorderColor() end
                    function w:SetText(t) self._text = t end
                    function w:GetText() return self._text end
                    function w:SetTextColor() end
                    function w:SetFont() end
                    function w:SetShadowOffset() end
                    function w:SetShadowColor() end
                    function w:SetJustifyH() end
                    function w:SetWordWrap() end
                    function w:SetTexture() end
                    function w:SetTexCoord() end
                    function w:SetVertexColor() end
                    function w:SetDrawSwipe() end
                    function w:SetDrawEdge() end
                    function w:SetSwipeColor() end
                    function w:SetHideCountdownNumbers() end
                    function w:Clear() end
                    function w:SetScript(ev, fn) self._scripts[ev] = fn end
                    function w:GetScript(ev) return self._scripts[ev] end
                    function w:RegisterEvent(ev) self._events[ev] = true end
                    function w:UnregisterEvent(ev) self._events[ev] = nil; self._unitEvents[ev] = nil end
                    function w:RegisterUnitEvent(ev, u) self._unitEvents[ev] = u or true end
                    function w:UnregisterAllEvents() self._events = {}; self._unitEvents = {} end
                    function w:CreateFontString() return mkRealWidget(nil) end
                    function w:CreateTexture() return mkRealWidget(nil) end
                    function w:GetStringWidth() return 40 end
                    setmetatable(w, { __index = function(_, k)
                        if type(k) == "string" and k:match("^[A-Z]") then return function() end end
                        return nil
                    end })
                    if name then setG(name, w) end
                    realFrames[#realFrames + 1] = w
                    return w
                end

                local hasTarget = false
                local inCombatReal = false
                local prof = {
                    rangeCheck = { enabled = true, showOnlyWithTarget = true, combatOnly = false, fontSize = 20 },
                    rotationAssistIcon = { enabled = true, visibility = "combat", iconSize = 56, showKeybind = false },
                    general = {
                        consumableCheckEnabled = true,
                        consumablePersistent = false,
                        consumableOnReadyCheck = true,
                        font = "Quazii",
                        fontOutline = "OUTLINE",
                    },
                    layoutMode = { hiddenHandles = {} },
                }
                local hm = makeLayoutModeHarness({ profile = prof, inCombat = false })
                local realNS = hm.ns
                realNS.Utils = realNS.Utils or {}
                realNS.Utils.IsInInstancedContent = function() return false end
                realNS.RangeUtils = {
                    HasAttackableTarget = function() return hasTarget end,
                    IsOutOfMeleeRange = function() return false end,
                    IsOutOfMidRange = function() return false end,
                }
                realNS.Helpers.GetGeneralFont = function() return "Fonts\\FRIZQT__.TTF" end
                realNS.Helpers.GetGeneralFontOutline = function() return "OUTLINE" end
                realNS.Helpers.GetSkinBorderColor = function() return 1, 1, 1, 1 end
                realNS.Helpers.GetSkinBgColor = function() return 0, 0, 0, 1 end
                realNS.Helpers.IsSecretValue = function() return false end
                realNS.Helpers.SafeValue = function(v, fb) if v == nil then return fb end return v end
                realNS.Helpers.SafeToNumber = function(v, fb) return tonumber(v) or fb end
                realNS.Helpers.ApplyCJKFont = function() end
                realNS.Helpers.ApplyFontWithFallback = function() end
                realNS.Helpers.ApplyIconStyle = function() end
                realNS.Helpers.CreateDBGetter = function(key)
                    return function() return key and prof[key] or prof end
                end
                realNS.Helpers.GetModuleSettings = function(key, defaults)
                    local t = prof[key] or {}
                    if type(defaults) == "table" then
                        for dk, dv in pairs(defaults) do
                            if t[dk] == nil then t[dk] = dv end
                        end
                    end
                    return t
                end
                realNS.Helpers.GetPlayerClassColor = function() return 1, 1, 1 end
                realNS.Helpers.ApplyCooldownFromSpell = function() return false end
                realNS.Helpers.ClearCooldown = function() end
                realNS.UIKit = {
                    ResolveFontPath = function() return "Fonts\\FRIZQT__.TTF" end,
                    CreateObjectPool = function(factory, resetter)
                        local free = {}
                        return {
                            Acquire = function()
                                local obj = table.remove(free)
                                if not obj then obj = factory() end
                                if obj and obj.Show then obj:Show() end
                                return obj
                            end,
                            Release = function(_, obj)
                                if not obj then return end
                                if resetter then resetter(obj) end
                                if obj.Hide then obj:Hide() end
                                free[#free + 1] = obj
                            end,
                            Available = function() return #free end,
                        }
                    end,
                }
                realNS.LSM = { Fetch = function() return "Fonts\\FRIZQT__.TTF" end }
                local regModulesReal = {}
                realNS.Registry = {
                    _modules = regModulesReal,
                    Register = function(_, k, def) regModulesReal[k] = def end,
                }
                realNS.WhenLoggedIn = function() end
                realNS.QUI = realNS.QUI or {}
                setG("QUI", realNS)
                setG("STANDARD_TEXT_FONT", "Fonts\\FRIZQT__.TTF")
                setG("UnitClass", function() return "Warrior", "WARRIOR", 1 end)
                setG("GetNumGroupMembers", function() return 0 end)
                setG("IsInRaid", function() return false end)
                local ownedFlaskCount = 0
                setG("C_Container", {
                    GetContainerNumSlots = function(bag) return (bag == 0 and ownedFlaskCount > 0) and 1 or 0 end,
                    GetContainerItemID = function(bag, slot)
                        return (bag == 0 and slot == 1 and ownedFlaskCount > 0) and 245926 or nil
                    end,
                    GetContainerItemInfo = function(bag, slot)
                        if bag == 0 and slot == 1 and ownedFlaskCount > 0 then
                            return { itemID = 245926, stackCount = ownedFlaskCount }
                        end
                        return nil
                    end,
                })
                setG("CreateFrame", function(ftype, name, parent)
                    local w = mkRealWidget(name)
                    w._ftype, w._parent = ftype, parent
                    return w
                end)
                setG("UIParent", mkRealWidget("UIParent"))
                setG("InCombatLockdown", function() return inCombatReal end)
                -- Blizzard's real SecureStateDriverManager. `traversal` is the table its OnUpdate walks.
                local driverManager = loadRealStateDriverManager()
                for _, fnName in ipairs({ "RegisterStateDriver", "UnregisterStateDriver", "UnregisterAttributeDriver" }) do
                    setG(fnName, driverManager.api[fnName])
                end
                local visibilityDrivers = driverManager.traversal
                local runVisibilityDrivers = driverManager.tick
                setG("UnitExists", function(u) return u == "target" and hasTarget end)
                setG("UnitCanAttack", function(_, u) return u == "target" and hasTarget end)
                setG("UnitIsDeadOrGhost", function() return false end)
                setG("IsInInstance", function() return false, "none" end)
                setG("GetWeaponEnchantInfo", function() return false end)
                setG("GetTime", function() return 100 end)
                setG("GetInventoryItemID", function() return nil end)
                local activeTickers = {}
                setG("C_Timer", {
                    After = function() end,
                    NewTicker = function(_, fn)
                        local t = { fn = fn, cancelled = false }
                        function t:Cancel() self.cancelled = true end
                        activeTickers[#activeTickers + 1] = t
                        return t
                    end,
                })
                setG("C_AssistedCombat", {
                    IsAvailable = function() return true end,
                    GetNextCastSpell = function() return nil end,
                    GetActionSpell = function() return nil end,
                })
                setG("C_Spell", {
                    GetSpellTexture = function() return 134400 end,
                    IsSpellUsable = function() return true, false end,
                    SpellHasRange = function() return false end,
                })
                setG("C_Item", {
                    GetItemCount = function(itemID) return (itemID == 245926) and ownedFlaskCount or 0 end,
                    GetItemIconByID = function() return 134400 end,
                    GetItemInfo = function(itemID)
                        if itemID == 245926 then
                            return "Flask of Tempered Chaos", nil, 3, nil, nil, nil, nil, nil, nil, 3566840
                        end
                        return nil
                    end,
                    GetItemInfoInstant = function(itemID)
                        if itemID == 245926 then
                            return 245926, "Consumable", "Flask", nil, 3566840, 0, 3
                        end
                        return nil
                    end,
                    GetItemSpell = function() return nil end,
                })
                setG("GetItemInfo", function(itemID)
                    if itemID == 245926 then
                        return "Flask of Tempered Chaos", nil, 3, nil, nil, nil, nil, nil, nil, 3566840
                    end
                    return nil
                end)
                setG("C_UnitAuras", { GetPlayerAuraBySpellID = function() return nil end, GetAuraDataByIndex = function() return nil end })
                setG("LibStub", function(libName)
                    if libName == "LibRangeCheck-3.0" then
                        return { GetRange = function() return 10, 25 end }
                    end
                    return {
                        Fetch = function() return "Fonts\\FRIZQT__.TTF" end,
                        PixelGlow_Start = function() end,
                        PixelGlow_Stop = function() end,
                    }
                end)
                setG("QUI_HasFrameAnchor", function() return false end)
                setG("QUI_RefreshRangeCheck", nil)
                setG("QUI_RefreshConsumables", nil)
                setG("QUI_RefreshRotationAssistIcon", nil)
                setG("QUI_ShowConsumables", nil)

                -- Load REAL rangecheck.lua, consumablecheck.lua, rotationassist.lua!
                assert(loadfile("modules/qol/rangecheck.lua"))("QUI", realNS)
                assert(loadfile("modules/qol/consumablecheck.lua"))("QUI", realNS)
                assert(loadfile("modules/combat/rotationassist.lua"))("QUI", realNS)

                -- Initialize their frames cleanly out of combat with no target
                _G.QUI_RefreshRangeCheck()
                _G.QUI_RefreshRotationAssistIcon()
                local rcF = assert(_G.QUI_RangeCheckFrame, "real QUI_RangeCheckFrame created")
                local conF = assert(_G.QUI_ConsumablesFrame, "real QUI_ConsumablesFrame created")
                local raF = assert(_G.QUI_RotationAssistIcon, "real QUI_RotationAssistIcon created")
                assert(rcF:IsShown() == false and conF:IsShown() == false and raF:IsShown() == false,
                    "precondition: all 3 real conditional modules start hidden")

                local lm = hm.ns.QUI_LayoutMode
                if not hydrated then
                    local stNS = {
                        L = realNS.L,
                        Helpers = realNS.Helpers,
                        SafeCall = realNS.SafeCall,
                        SafeCallMethod = realNS.SafeCallMethod,
                        Registry = realNS.Registry,
                    }
                    assert(loadfile("modules/layout/layoutmode_stub.lua"))("QUI", stNS)
                    lm = stNS.QUI_LayoutMode
                    realNS.QUI_LayoutMode = lm
                end

                local function fireEventReal(ev, ...)
                    for i = 1, #realFrames do
                        local rf = realFrames[i]
                        if rf._events and rf._events[ev] and rf._scripts and rf._scripts.OnEvent then
                            rf._scripts.OnEvent(rf, ev, ...)
                        end
                    end
                end
                local function fireActiveTickers()
                    local snap = {}
                    for i = 1, #activeTickers do snap[i] = activeTickers[i] end
                    for i = 1, #snap do
                        if not snap[i].cancelled then snap[i].fn() end
                    end
                end

                -- 1) Initially-HIDDEN probes: hide -> unhide MUST keep all 3 hidden with 0 Show() calls & no UNIT_AURA!
                rcF._showCalls, conF._showCalls, raF._showCalls = 0, 0, 0
                prof.layoutMode.hiddenHandles = { rangeCheck = true, consumables = true, rotationAssistIcon = true }
                lm:EnforceGameplayVisibility(true)
                prof.layoutMode.hiddenHandles = {}
                lm:EnforceGameplayVisibility(true)
                _G.QUI_RefreshRangeCheck()
                local rcHidOK = (rcF:IsShown() == false and rcF._showCalls == 0)
                local conHidOK = (conF:IsShown() == false and conF._showCalls == 0 and conF._unitEvents.UNIT_AURA == nil)
                local raHidOK = (raF:IsShown() == false and raF._showCalls == 0)

                -- 2) Initially-VISIBLE probes + Opus/Astra R16 P2 ordinary-update guards!
                --    - Range Check with attackable target -> hide -> ticker fires -> stays hidden!
                --      Also test showOnlyWithTarget=false -> hide -> ticker fires -> stays hidden!
                hasTarget = true
                _G.QUI_RefreshRangeCheck()
                assert(rcF:IsShown() == true, "precondition: real rangeCheck shown with attackable target")
                --    - Consumables shown via ready-check -> hide -> unhide while active -> restores visible!
                fireEventReal("READY_CHECK")
                assert(conF:IsShown() == true, "precondition: real consumables shown via READY_CHECK")
                --    - Rotation Assist with visibility='always' & no suggestion -> hide -> ordinary refresh stays hidden!
                prof.rotationAssistIcon.visibility = "always"
                _G.QUI_RefreshRotationAssistIcon()
                assert(raF:IsShown() == true, "precondition: real rotationAssistIcon shown under visibility='always'")

                prof.layoutMode.hiddenHandles = { rangeCheck = true, consumables = true, rotationAssistIcon = true }
                lm:EnforceGameplayVisibility(true)
                assert(rcF:IsShown() == false and conF:IsShown() == false and raF:IsShown() == false,
                    "precondition: LM hid all 3 visible real frames")
                -- Fire captured Range Check NewTicker (Opus R16 P2 + Astra R16 P2 #1)!
                fireActiveTickers()
                local rcTickWithTargetStayedHidden = (rcF:IsShown() == false)
                -- Ordinary Rotation Assist refresh while saved hide active MUST keep it hidden (Astra R16 P2 #1)!
                _G.QUI_RefreshRotationAssistIcon()
                local raRefreshStayedHidden = (raF:IsShown() == false)
                -- Unhide restores all 3 (since target still exists, ready check still active, RA visibility='always')!
                prof.layoutMode.hiddenHandles = {}
                lm:EnforceGameplayVisibility(true)
                local rcVisOK = (rcF:IsShown() == true)
                local conVisOK = (conF:IsShown() == true)
                local raVisOK = (raF:IsShown() == true)

                -- Range Check with showOnlyWithTarget=false -> hide -> NewTicker fires -> MUST stay hidden!
                prof.rangeCheck.showOnlyWithTarget = false
                hasTarget = false
                _G.QUI_RefreshRangeCheck()
                assert(rcF:IsShown() == true, "precondition: rangeCheck shown with showOnlyWithTarget=false")
                prof.layoutMode.hiddenHandles = { rangeCheck = true }
                lm:EnforceGameplayVisibility(true)
                fireActiveTickers()
                local rcTickAlwaysStayedHidden = (rcF:IsShown() == false)
                prof.layoutMode.hiddenHandles = {}
                lm:EnforceGameplayVisibility(true)
                local rcAlwaysUnhideOK = (rcF:IsShown() == true)
                prof.rangeCheck.showOnlyWithTarget = true

                -- 3) Astra R16 P2 #2: Real READY_CHECK -> hide -> READY_CHECK_FINISHED -> unhide
                --    MUST keep nonpersistent Consumables hidden with 0 Show() calls and NO UNIT_AURA!
                fireEventReal("READY_CHECK_FINISHED")
                assert(conF:IsShown() == false, "precondition: consumables hidden after ready check finished")
                fireEventReal("READY_CHECK")
                assert(conF:IsShown() == true, "precondition: consumables shown on READY_CHECK")
                prof.layoutMode.hiddenHandles = { consumables = true }
                lm:EnforceGameplayVisibility(true)
                assert(conF:IsShown() == false, "precondition: LM hid consumables during ready check")
                fireEventReal("READY_CHECK_FINISHED")
                conF._showCalls = 0
                prof.layoutMode.hiddenHandles = {}
                lm:EnforceGameplayVisibility(true)
                local conExpiredStayedHidden = (conF:IsShown() == false and conF._showCalls == 0
                    and conF._unitEvents.UNIT_AURA == nil)

                -- 4) Persistent Consumables: ordinary QUI_RefreshConsumables while saved hide active MUST keep it
                --    hidden (0 UNIT_AURA) AND re-skin pickerFrame (Opus R16 P3 + Nit), then unhide shows it!
                --    Also: Always Show (_G.QUI_ShowConsumables) MUST NOT set displaySessionActive=true (Astra R17 P2),
                --    and combat-locked QUI_RefreshConsumables MUST defer Hide() until regen (Astra R17 P1)!
                conF:Hide()
                prof.general.consumablePersistent = true
                prof.layoutMode.hiddenHandles = { consumables = true }
                lm:EnforceGameplayVisibility(true)
                conF._showCalls = 0
                _G.QUI_RefreshConsumables()
                local conPersistHiddenGuardOK = (conF:IsShown() == false and conF._showCalls == 0
                    and conF._unitEvents.UNIT_AURA == nil)
                prof.layoutMode.hiddenHandles = {}
                lm:EnforceGameplayVisibility(true)
                local conPersistOK = (conF:IsShown() == true)
                -- Astra R17 P2: Always Show checkbox calls _G.QUI_ShowConsumables() while persistent+hidden ->
                -- switching to nonpersistent+unhidden MUST stay hidden with 0 UNIT_AURA!
                prof.layoutMode.hiddenHandles = { consumables = true }
                lm:EnforceGameplayVisibility(true)
                _G.QUI_ShowConsumables()
                prof.general.consumablePersistent = false
                conF._showCalls = 0
                prof.layoutMode.hiddenHandles = {}
                lm:EnforceGameplayVisibility(true)
                local conPersistToNonPersistOK = (conF:IsShown() == false and conF._showCalls == 0
                    and conF._unitEvents.UNIT_AURA == nil)

                -- Opus R17 P2 #1 & #2 (RangeCheck):
                --   #1: hide -> target lost -> target reacquired (two PLAYER_TARGET_CHANGED) -> stays hidden!
                --   #2: shown -> hide -> unhide with NO ticker in between -> immediately shown!
                hasTarget = true
                prof.rangeCheck.showOnlyWithTarget = true
                prof.layoutMode.hiddenHandles = {}
                _G.QUI_RefreshRangeCheck()
                assert(rcF:IsShown() == true, "precondition Opus #1/#2: rangeCheck shown with target")
                prof.layoutMode.hiddenHandles = { rangeCheck = true }
                lm:EnforceGameplayVisibility(true)
                hasTarget = false
                fireEventReal("PLAYER_TARGET_CHANGED")
                hasTarget = true
                fireEventReal("PLAYER_TARGET_CHANGED")
                local rcTargetToggleStayedHidden = (rcF:IsShown() == false)
                -- Now unhide with NO ticker firing in between -> MUST immediately restore shown (Opus #2)!
                prof.layoutMode.hiddenHandles = {}
                lm:EnforceGameplayVisibility(true)
                local rcUnhideNoTickOK = (rcF:IsShown() == true)

                -- Opus R17 P2 #3 (Consumables): hide BEFORE READY_CHECK -> READY_CHECK -> stays hidden; unhide -> shown!
                prof.general.consumablePersistent = false
                fireEventReal("READY_CHECK_FINISHED")
                assert(conF:IsShown() == false, "precondition Opus #3: consumables hidden before ready check")
                prof.layoutMode.hiddenHandles = { consumables = true }
                lm:EnforceGameplayVisibility(true)
                conF._showCalls = 0
                fireEventReal("READY_CHECK")
                local conHideBeforeRCStayedHidden = (conF:IsShown() == false and conF._showCalls == 0)
                prof.layoutMode.hiddenHandles = {}
                lm:EnforceGameplayVisibility(true)
                local conHideBeforeRCUnhideOK = (conF:IsShown() == true)
                fireEventReal("READY_CHECK_FINISHED")

                -- Astra R17 P1 + Astra R18 P1/P2 + Opus R18 M3:
                --   1) Refresh during combat lockdown MUST NOT call Hide(), recreate SecureActionButtonTemplate,
                --      or mutate ConsumablesFrame scale/points in combat (even after clearing saved hide + refreshing!).
                --   2) Combat-end handler restores both persistent AND ready-check transient sessions (Opus M3),
                --      and runs deferred button rebuild OOC when refreshed while shown in combat.
                --   3) Queued persistent show in combat is cancelled/revalidated if persistence is disabled
                --      before combat ends (Astra R18 P2 #3).
                prof.general.consumablePersistent = true
                prof.layoutMode.hiddenHandles = {}
                _G.QUI_RefreshConsumables()
                assert(conF:IsShown() == true, "precondition Astra P1: persistent consumables shown before combat")
                local savedInCombatFn = _G.InCombatLockdown
                local savedCreateFrameFn = _G.CreateFrame
                local simCombat = true
                _G.InCombatLockdown = function() return simCombat end
                local combatHideCalls = 0
                local combatSecureCreateCalls = 0
                local combatGeomCalls = 0
                local oocSecureCreateCalls = 0
                local origConHide = conF.Hide
                local origConClearPoints = conF.ClearAllPoints
                local origConSetPoint = conF.SetPoint
                local origConSetScale = conF.SetScale
                conF.Hide = function(self)
                    if simCombat then
                        combatHideCalls = combatHideCalls + 1
                        error("blocked combat Hide() on ConsumablesFrame")
                    end
                    return origConHide(self)
                end
                conF.ClearAllPoints = function(self)
                    if simCombat then
                        combatGeomCalls = combatGeomCalls + 1
                        error("blocked combat ClearAllPoints() on ConsumablesFrame")
                    end
                    return origConClearPoints(self)
                end
                conF.SetPoint = function(self, ...)
                    if simCombat then
                        combatGeomCalls = combatGeomCalls + 1
                        error("blocked combat SetPoint() on ConsumablesFrame")
                    end
                    return origConSetPoint(self, ...)
                end
                conF.SetScale = function(self, s)
                    if simCombat then
                        combatGeomCalls = combatGeomCalls + 1
                        error("blocked combat SetScale() on ConsumablesFrame")
                    end
                    return origConSetScale(self, s)
                end
                _G.CreateFrame = function(ftype, name, parent, template)
                    if template and tostring(template):find("SecureActionButtonTemplate", 1, true) then
                        if simCombat then
                            combatSecureCreateCalls = combatSecureCreateCalls + 1
                            error("blocked combat SecureActionButtonTemplate creation")
                        else
                            oocSecureCreateCalls = oocSecureCreateCalls + 1
                        end
                    end
                    return savedCreateFrameFn(ftype, name, parent, template)
                end
                -- Case A: hidden in combat, still hidden when combat ends -> hides cleanly OOC!
                prof.layoutMode.hiddenHandles = { consumables = true }
                local okCombRef, errCombRef = pcall(_G.QUI_RefreshConsumables)
                local combAlphaZero = (conF:GetAlpha() == 0)
                simCombat = false
                fireEventReal("PLAYER_REGEN_ENABLED")
                local combEndHidden = (conF:IsShown() == false)
                -- Case B: hidden in combat, unhidden before combat ends (NO second refresh) -> restores alpha=1!
                prof.layoutMode.hiddenHandles = {}
                _G.QUI_RefreshConsumables()
                assert(conF:IsShown() == true, "precondition Astra P1 Case B: consumables shown")
                simCombat = true
                prof.layoutMode.hiddenHandles = { consumables = true }
                local okCombRef2 = pcall(_G.QUI_RefreshConsumables)
                prof.layoutMode.hiddenHandles = {}
                simCombat = false
                fireEventReal("PLAYER_REGEN_ENABLED")
                local combEndUnhid = (conF:IsShown() == true and conF:GetAlpha() == 1)
                -- Case C (Astra R18 P1): hidden in combat -> clear saved hide -> REFRESH AGAIN IN COMBAT ->
                -- MUST NOT call InitializeButtons/SecureActionButtonTemplate or ClearAllPoints/SetPoint/SetScale in combat,
                -- AND MUST rebuild buttons OOC at PLAYER_REGEN_ENABLED!
                simCombat = true
                prof.layoutMode.hiddenHandles = { consumables = true }
                local okCombRef3a, errCombRef3a = pcall(_G.QUI_RefreshConsumables)
                prof.layoutMode.hiddenHandles = {}
                oocSecureCreateCalls = 0
                local okCombRef3b, errCombRef3b = pcall(_G.QUI_RefreshConsumables)
                local combRef3AlphaRestored = (conF:IsShown() == true and conF:GetAlpha() == 1)
                simCombat = false
                fireEventReal("PLAYER_REGEN_ENABLED")
                local combRef3RebuiltOOC = (conF:IsShown() == true and conF:GetAlpha() == 1 and oocSecureCreateCalls > 0)
                -- Case C2 (Opus R19 N1): plain shown combat refresh (NO prior pendingHide) -> 0 combat creates/geom,
                -- AND MUST rebuild OOC on PLAYER_REGEN_ENABLED!
                simCombat = true
                oocSecureCreateCalls = 0
                local okCombPlain, errCombPlain = pcall(_G.QUI_RefreshConsumables)
                simCombat = false
                fireEventReal("PLAYER_REGEN_ENABLED")
                local combPlainRebuiltOOC = (okCombPlain and conF:IsShown() == true and oocSecureCreateCalls > 0)
                -- Case C3 (Opus R19 N2): refresh in combat (pendingRefresh=true) -> hide in combat (pendingHide=true) ->
                -- clear hide WITHOUT 3rd refresh -> PLAYER_REGEN_ENABLED with BOTH pendingHide & pendingRefresh ->
                -- MUST call RebuildShownConsumablesFrame() (oocSecureCreateCalls > 0)!
                simCombat = true
                local okCombBoth1 = pcall(_G.QUI_RefreshConsumables)
                prof.layoutMode.hiddenHandles = { consumables = true }
                local okCombBoth2 = pcall(_G.QUI_RefreshConsumables)
                prof.layoutMode.hiddenHandles = {}
                oocSecureCreateCalls = 0
                simCombat = false
                fireEventReal("PLAYER_REGEN_ENABLED")
                local combBothRebuiltOOC = (okCombBoth1 and okCombBoth2 and conF:IsShown() == true
                    and conF:GetAlpha() == 1 and oocSecureCreateCalls > 0)
                -- Case C4 (Astra R19 P2 #3): shown persistent consumables -> refresh in combat -> disable persistence
                -- OR consumableCheckEnabled BEFORE regen -> MUST hide, drop UNIT_AURA, and allocate 0 secure buttons
                -- (while still preserving an explicit Layout Mode preview)!
                local function testDisabledBeforeRegen(disableFn)
                    prof.general.consumableCheckEnabled = true
                    prof.general.consumablePersistent = true
                    prof.layoutMode.hiddenHandles = {}
                    _G.QUI_RefreshConsumables()
                    assert(conF:IsShown() == true, "precondition Astra R19 P2 #3: persistent shown")
                    simCombat = true
                    local okR = pcall(_G.QUI_RefreshConsumables)
                    disableFn()
                    oocSecureCreateCalls = 0
                    simCombat = false
                    fireEventReal("PLAYER_REGEN_ENABLED")
                    local okDis = (okR and conF:IsShown() == false and conF._unitEvents.UNIT_AURA == nil
                        and oocSecureCreateCalls == 0)
                    prof.general.consumableCheckEnabled = true
                    prof.general.consumablePersistent = true
                    return okDis
                end
                local combDisPersistOK = testDisabledBeforeRegen(function() prof.general.consumablePersistent = false end)
                local combDisFeatureOK = testDisabledBeforeRegen(function() prof.general.consumableCheckEnabled = false end)
                -- Preserve explicit Layout Mode preview when disabled during combat refresh:
                prof.general.consumableCheckEnabled = true
                prof.general.consumablePersistent = true
                _G.QUI_RefreshConsumables()
                simCombat = true
                local okLmPrev = pcall(_G.QUI_RefreshConsumables)
                prof.general.consumablePersistent = false
                lm.isActive = true
                oocSecureCreateCalls = 0
                simCombat = false
                fireEventReal("PLAYER_REGEN_ENABLED")
                local combLmPreviewPreservedOK = (okLmPrev and conF:IsShown() == true and oocSecureCreateCalls > 0)
                lm.isActive = false
                prof.general.consumablePersistent = true
                -- Case C5 (Astra R19 P1): REAL open picker with UIKit.CreateObjectPool + owned flask ->
                -- ordinary combat refresh, saved-hide combat refresh, AND PLAYER_REGEN_DISABLED MUST NOT call
                -- Hide/ClearAllPoints/SetAttribute on SecureActionButtonTemplate picker rows or pickerFrame in combat,
                -- AND MUST release rows + hide picker cleanly at PLAYER_REGEN_ENABLED!
                ownedFlaskCount = 2
                prof.general.consumablePersistent = true
                prof.layoutMode.hiddenHandles = {}
                _G.QUI_RefreshConsumables()
                local pickerCombatViolations = 0
                local function wrapProtectedWidget(w, label)
                    if not w or w._quiProtWrapped then return end
                    w._quiProtWrapped = true
                    for _, mname in ipairs({ "Hide", "ClearAllPoints", "SetAttribute" }) do
                        local origM = w[mname]
                        w[mname] = function(self, ...)
                            if simCombat and not driverManager.running() then
                                pickerCombatViolations = pickerCombatViolations + 1
                                error("blocked combat " .. label .. ":" .. mname .. "()")
                            end
                            if origM then return origM(self, ...) end
                        end
                    end
                end
                local function openRealFlaskPicker()
                    local flaskBtn = assert(conF.buttons and conF.buttons.flask and conF.buttons.flask.click,
                        "precondition Astra R19 P1: flask secure click button exists")
                    flaskBtn._scripts.OnMouseUp(flaskBtn, "RightButton")
                    local pf = assert(_G.QUI_ConsumablesPickerFrame, "precondition Astra R19 P1: real picker created")
                    assert(pf:IsShown() == true and pf.activeRows and #pf.activeRows > 0,
                        "precondition Astra R19 P1: picker opened with pooled secure row(s)")
                    wrapProtectedWidget(pf, "pickerFrame")
                    for ri = 1, #pf.activeRows do
                        wrapProtectedWidget(pf.activeRows[ri], "pickerRow")
                    end
                    return pf
                end
                -- (i) Ordinary combat refresh with picker open:
                local pf1 = openRealFlaskPicker()
                simCombat = true
                local okPickOrd, errPickOrd = pcall(_G.QUI_RefreshConsumables)
                local pickOrdAlphaZero = (pf1:GetAlpha() == 0)
                simCombat = false
                fireEventReal("PLAYER_REGEN_ENABLED")
                local pickOrdRegenClean = (okPickOrd and pickOrdAlphaZero and pf1:IsShown() == false
                    and pf1:GetAlpha() == 1 and #pf1.activeRows == 0)
                -- (ii) Saved-hide combat refresh with picker open:
                local pf2 = openRealFlaskPicker()
                simCombat = true
                prof.layoutMode.hiddenHandles = { consumables = true }
                local okPickHid, errPickHid = pcall(_G.QUI_RefreshConsumables)
                local pickHidAlphaZero = (pf2:GetAlpha() == 0)
                simCombat = false
                fireEventReal("PLAYER_REGEN_ENABLED")
                local pickHidRegenClean = (okPickHid and pickHidAlphaZero and pf2:IsShown() == false
                    and pf2:GetAlpha() == 1 and #pf2.activeRows == 0)
                prof.layoutMode.hiddenHandles = {}
                _G.QUI_RefreshConsumables()
                -- (iii) Combat entry (PLAYER_REGEN_DISABLED) with picker open and lockdown active:
                local pf3 = openRealFlaskPicker()
                wrapProtectedWidget(conF.buttons.flask.click, "flaskClick")
                simCombat = true
                local okPickDis, errPickDis = pcall(fireEventReal, "PLAYER_REGEN_DISABLED")
                simCombat = false
                fireEventReal("PLAYER_REGEN_ENABLED")
                local pickDisRegenClean = (okPickDis and pf3:IsShown() == false and pf3:GetAlpha() == 1
                    and #pf3.activeRows == 0)
                -- (iv) Re-opening picker OOC restores alpha=1 and rows cleanly:
                local pf4 = openRealFlaskPicker()
                local pickReopenOK = (pf4:IsShown() == true and pf4:GetAlpha() == 1 and #pf4.activeRows > 0)
                fireEventReal("PLAYER_REGEN_DISABLED") -- OOC close
                local combPickerOK = (pickerCombatViolations == 0 and pickOrdRegenClean
                    and pickHidRegenClean and pickDisRegenClean and pickReopenOK)
                -- Case C6 (Astra R20 P1): alpha=0 does NOT stop a secure button taking clicks. Combat drivers MUST
                -- hide the picker and every main click target, so an invisible click can neither /use nor persist
                -- a preference -- with zero protected calls from addon code (+ Opus R20 nits 1 & 4).
                local prefKey = "consumablePreferredFlask"
                local function effectivelyClickable(w)
                    while w do
                        if not w._shown then return false end
                        w = w._parent
                    end
                    return true
                end
                local function tryLeftClick(w)
                    if not effectivelyClickable(w) then return false end
                    w._scripts.PostClick(w, "LeftButton", false)
                    return true
                end
                local overlay
                for i = 1, #realFrames do
                    local rf = realFrames[i]
                    if rf._ftype == "Button" and rf._parent == _G.UIParent and rf._scripts.OnClick then
                        assert(overlay == nil, "precondition Astra R20 P1: single picker overlay")
                        overlay = rf
                    end
                end
                assert(overlay, "precondition Astra R20 P1: picker overlay found")
                prof.layoutMode.hiddenHandles = {}
                _G.QUI_RefreshConsumables()
                -- (i) Saved hide in combat with the picker open: frame + picker go alpha=0, drivers disarm both.
                local pf5 = openRealFlaskPicker()
                local row5, click5 = pf5.activeRows[1], conF.buttons.flask.click
                wrapProtectedWidget(click5, "flaskClick")
                assert(effectivelyClickable(row5) and effectivelyClickable(click5) and overlay:IsShown(),
                    "precondition Astra R20 P1: row, main click target and overlay live before combat")
                prof.general[prefKey] = nil
                simCombat = true
                prof.layoutMode.hiddenHandles = { consumables = true }
                local okDrvRef, errDrvRef = pcall(_G.QUI_RefreshConsumables)
                local overlayHidByAddon = (overlay:IsShown() == false) -- before any driver ran (Opus nit 1)
                runVisibilityDrivers()
                local rowClicked, mainClicked = tryLeftClick(row5), tryLeftClick(click5)
                local invisibleClicksDeadOK = (conF:GetAlpha() == 0 and pf5:GetAlpha() == 0
                    and not rowClicked and not mainClicked and prof.general[prefKey] == nil)
                prof.layoutMode.hiddenHandles = {}
                simCombat = false
                fireEventReal("PLAYER_REGEN_ENABLED")
                local drvRegenClean = (pf5:IsShown() == false and pf5:GetAlpha() == 1 and #pf5.activeRows == 0
                    and row5._shown == false)
                -- (ii) Driver wins the race: it hides the picker BEFORE any addon handler runs in lockdown. Rows are
                -- still armed, so the hidden-picker early return MUST NOT skip the deferred pool release.
                _G.QUI_RefreshConsumables()
                local pf6 = openRealFlaskPicker()
                local click6 = conF.buttons.flask.click
                wrapProtectedWidget(click6, "flaskClick")
                simCombat = true
                runVisibilityDrivers()
                local driverHidOverlay = (pf6:IsShown() == false and overlay:IsShown() == false)
                local okDrvDis, errDrvDis = pcall(fireEventReal, "PLAYER_REGEN_DISABLED")
                local mainHiddenInCombat = not effectivelyClickable(click6)
                simCombat = false
                fireEventReal("PLAYER_REGEN_ENABLED")
                local drvFirstRegenClean = (#pf6.activeRows == 0 and pf6:GetAlpha() == 1)
                -- Without a rebuild the same main button comes back live after combat and still persists on use.
                local mainRestoredOK = (conF.buttons.flask.click == click6 and tryLeftClick(click6)
                    and prof.general[prefKey] == 245926)
                prof.general[prefKey] = nil
                -- (iii) Hidden + released picker: combat refreshes do no picker work at all (Opus nit 4).
                local idleAlphaCalls = 0
                local origPfAlpha = pf6.SetAlpha
                pf6.SetAlpha = function(self, a) idleAlphaCalls = idleAlphaCalls + 1; return origPfAlpha(self, a) end
                simCombat = true
                local okIdle = pcall(_G.QUI_RefreshConsumables)
                simCombat = false
                fireEventReal("PLAYER_REGEN_ENABLED")
                pf6.SetAlpha = origPfAlpha
                local idlePickerOK = (okIdle and idleAlphaCalls == 0)
                -- (iv) Rebuilds drop the drivers of discarded buttons (the manager polls every registered frame).
                _G.QUI_RefreshConsumables()
                local driverCount, staleDrivers = 0, 0
                for f in pairs(visibilityDrivers) do
                    driverCount = driverCount + 1
                    local live = (f == pf6)
                    for _, b in pairs(conF.buttons) do live = live or b.click == f end
                    if not live then staleDrivers = staleDrivers + 1 end
                end
                local driversTrackLiveOK = (driverCount == 2 and staleDrivers == 0)
                local combDriverOK = (okDrvRef and overlayHidByAddon and invisibleClicksDeadOK and drvRegenClean
                    and driverHidOverlay and okDrvDis and mainHiddenInCombat and drvFirstRegenClean
                    and mainRestoredOK and idlePickerOK and driversTrackLiveOK and pickerCombatViolations == 0)
                assert(combDriverOK, ("Astra R20 P1 combat visibility drivers failed: ref=%s dis=%s overlay=%s dead=%s(row=%s main=%s) regen=%s drvOverlay=%s mainHid=%s regen2=%s mainBack=%s idle=%s(%d) drivers=%d/%d viol=%d"):format(
                    tostring(errDrvRef), tostring(errDrvDis), tostring(overlayHidByAddon),
                    tostring(invisibleClicksDeadOK), tostring(rowClicked), tostring(mainClicked),
                    tostring(drvRegenClean), tostring(driverHidOverlay), tostring(mainHiddenInCombat),
                    tostring(drvFirstRegenClean), tostring(mainRestoredOK), tostring(idlePickerOK), idleAlphaCalls,
                    driverCount, staleDrivers, pickerCombatViolations))
                -- Case C7 (Astra R20 P2): an out-of-combat refresh after persistence or the whole feature is turned
                -- off MUST hide, drop UNIT_AURA and allocate 0 secure buttons, not rebuild the shown frame.
                local function testDisabledRefreshOOC(disableFn)
                    prof.general.consumableCheckEnabled = true
                    prof.general.consumablePersistent = true
                    _G.QUI_RefreshConsumables()
                    assert(conF:IsShown() == true and conF._unitEvents.UNIT_AURA ~= nil,
                        "precondition Astra R20 P2: persistent shown with UNIT_AURA")
                    disableFn()
                    oocSecureCreateCalls = 0
                    _G.QUI_RefreshConsumables()
                    local ok = (conF:IsShown() == false and conF._unitEvents.UNIT_AURA == nil
                        and oocSecureCreateCalls == 0)
                    prof.general.consumableCheckEnabled = true
                    prof.general.consumablePersistent = true
                    return ok
                end
                local oocDisPersistOK = testDisabledRefreshOOC(function() prof.general.consumablePersistent = false end)
                local oocDisFeatureOK = testDisabledRefreshOOC(function() prof.general.consumableCheckEnabled = false end)
                -- Refresh lands after lockdown ends but BEFORE the deferred hide runs: still hides, stays hidden.
                _G.QUI_RefreshConsumables()
                simCombat = true
                prof.layoutMode.hiddenHandles = { consumables = true }
                local okPreCleanup = pcall(_G.QUI_RefreshConsumables)
                assert(conF:GetAlpha() == 0, "precondition Astra R20 P2: deferred hide pending at alpha=0")
                prof.layoutMode.hiddenHandles = {}
                prof.general.consumablePersistent = false
                oocSecureCreateCalls = 0
                simCombat = false
                _G.QUI_RefreshConsumables()
                local preCleanupHid = (conF:IsShown() == false)
                fireEventReal("PLAYER_REGEN_ENABLED")
                local oocPreCleanupOK = (okPreCleanup and preCleanupHid and conF:IsShown() == false
                    and conF:GetAlpha() == 1 and conF._unitEvents.UNIT_AURA == nil and oocSecureCreateCalls == 0)
                -- An explicit Layout Mode preview of a disabled feature still survives, and rebuilds on, a refresh.
                lm.isActive = true
                _G.QUI_ShowConsumables()
                oocSecureCreateCalls = 0
                _G.QUI_RefreshConsumables()
                local oocLmPreviewOK = (conF:IsShown() == true and oocSecureCreateCalls > 0)
                lm.isActive = false
                _G.QUI_RefreshConsumables()
                oocLmPreviewOK = oocLmPreviewOK and conF:IsShown() == false
                local oocDisabledRefreshOK = (oocDisPersistOK and oocDisFeatureOK and oocPreCleanupOK and oocLmPreviewOK)
                assert(oocDisabledRefreshOK, ("Astra R20 P2 out-of-combat disabled refresh failed: persist=%s feature=%s preCleanup=%s lmPreview=%s"):format(
                    tostring(oocDisPersistOK), tostring(oocDisFeatureOK),
                    tostring(oocPreCleanupOK), tostring(oocLmPreviewOK)))
                -- Case C8 (Astra/Opus R21): the driver manager must not keep retired buttons, the insecure Close
                -- button must be dead while the frame is masked, and stale picker rows must always be released.
                do
                    local function resetShown()
                        prof.general.consumableCheckEnabled = true
                        prof.general.consumablePersistent = true
                        prof.layoutMode.hiddenHandles = {}
                        _G.QUI_RefreshConsumables()
                        assert(conF:IsShown() == true, "precondition R21: persistent consumables shown")
                    end
                    -- (i) 80 refreshes against Blizzard's real manager: picker + the one live flask button, not 87.
                    resetShown()
                    local countBefore = driverManager.count()
                    for _ = 1, 80 do _G.QUI_RefreshConsumables() end
                    local countAfter = driverManager.count()
                    local click80 = conF.buttons.flask.click
                    local live80 = effectivelyClickable(click80)
                    simCombat = true
                    runVisibilityDrivers()
                    local bounded80 = (countBefore == 2 and countAfter == 2 and live80 and not effectivelyClickable(click80)
                        and visibilityDrivers[click80] ~= nil and visibilityDrivers[pf6] ~= nil)
                    simCombat = false
                    fireEventReal("PLAYER_REGEN_ENABLED")
                    -- Without UnregisterAttributeDriver the condition is still cleared, so retired buttons go inert.
                    local retired = conF.buttons.flask.click
                    setG("UnregisterAttributeDriver", nil)
                    local okFallback = pcall(_G.QUI_RefreshConsumables)
                    setG("UnregisterAttributeDriver", driverManager.api.UnregisterAttributeDriver)
                    okFallback = okFallback and conF.buttons.flask.click ~= retired
                        and visibilityDrivers[retired] ~= nil and next(visibilityDrivers[retired]) == nil
                    driverManager.api.UnregisterAttributeDriver(retired)
                    check(consumablesTag .. ": 80 refreshes keep Blizzard's real driver manager at 2 entries (Astra R21 P2 #2)",
                        bounded80 and okFallback,
                        ("before=%d after=%d live=%s fallback=%s"):format(countBefore, countAfter,
                            tostring(live80), tostring(okFallback)))

                    -- (ii) Masked in combat: nothing insecure under the frame takes a click, the session survives.
                    local closeBtn = conF.closeButton
                    local function clickClose()
                        if not effectivelyClickable(closeBtn) then return false end
                        closeBtn._scripts.OnClick(closeBtn)
                        return true
                    end
                    local function anyButtonClickable()
                        for i = 1, #realFrames do
                            local rf = realFrames[i]
                            if rf._ftype == "Button" and effectivelyClickable(rf) then
                                local p = rf._parent
                                while p and p ~= conF do p = p._parent end
                                if p == conF then return true end
                            end
                        end
                        return false
                    end
                    local function maskedAndDead()
                        if conF:GetAlpha() ~= 0 or clickClose() then return false end
                        runVisibilityDrivers()
                        return not clickClose() and not anyButtonClickable()
                    end
                    local function readyCheckThenCombat()
                        prof.general.consumablePersistent = false
                        prof.layoutMode.hiddenHandles = {}
                        simCombat = false
                        fireEventReal("READY_CHECK_FINISHED")
                        fireEventReal("READY_CHECK")
                        assert(conF:IsShown() == true and effectivelyClickable(closeBtn),
                            "precondition R21: ready check shows a live Close button")
                        simCombat = true
                    end
                    -- Saved hide masks it; unhiding during the same combat brings Close back with the frame.
                    readyCheckThenCombat()
                    prof.layoutMode.hiddenHandles = { consumables = true }
                    _G.QUI_RefreshConsumables()
                    local hideDead = maskedAndDead()
                    prof.layoutMode.hiddenHandles = {}
                    _G.QUI_RefreshConsumables()
                    local combatRestored = (conF:GetAlpha() == 1 and effectivelyClickable(closeBtn))
                    -- Masked again, and unhidden only when combat ends: the session must still be there.
                    prof.layoutMode.hiddenHandles = { consumables = true }
                    _G.QUI_RefreshConsumables()
                    local hideDeadAgain = maskedAndDead()
                    prof.layoutMode.hiddenHandles = {}
                    simCombat = false
                    fireEventReal("PLAYER_REGEN_ENABLED")
                    local regenRestored = (conF:IsShown() == true and conF:GetAlpha() == 1
                        and effectivelyClickable(closeBtn))
                    -- An expiring ready check masks it too; a second one during the same combat must not be cancelled.
                    readyCheckThenCombat()
                    fireEventReal("READY_CHECK_FINISHED")
                    fireEventReal("READY_CHECK")
                    local finishedDead = maskedAndDead()
                    simCombat = false
                    fireEventReal("PLAYER_REGEN_ENABLED")
                    local secondSurvived = (conF:IsShown() == true and conF:GetAlpha() == 1)
                    -- Close still works once visible, and a frame hidden at regen comes back with a live Close button.
                    local closeWorks = clickClose() and conF:IsShown() == false
                    readyCheckThenCombat()
                    fireEventReal("READY_CHECK_FINISHED")
                    simCombat = false
                    fireEventReal("PLAYER_REGEN_ENABLED")
                    local hidAtRegen = (conF:IsShown() == false and closeBtn:IsShown() == true)
                    fireEventReal("READY_CHECK")
                    local nextShowLive = (conF:IsShown() == true and effectivelyClickable(closeBtn))
                    fireEventReal("READY_CHECK_FINISHED")
                    check(consumablesTag .. ": Close button is dead while masked in combat, session survives, restored on unhide (Astra R21 P2 #3)",
                        hideDead and combatRestored and hideDeadAgain and regenRestored and finishedDead
                            and secondSurvived and closeWorks and hidAtRegen and nextShowLive,
                        ("hide=%s combatBack=%s again=%s regenBack=%s finished=%s second=%s close=%s hid=%s next=%s"):format(
                            tostring(hideDead), tostring(combatRestored), tostring(hideDeadAgain),
                            tostring(regenRestored), tostring(finishedDead), tostring(secondSurvived),
                            tostring(closeWorks), tostring(hidAtRegen), tostring(nextShowLive)))

                    -- (iii) M17: the driver already hid the picker, but its rows are still armed.
                    local function driverHiddenPicker()
                        resetShown()
                        local pf = openRealFlaskPicker()
                        local row = pf.activeRows[1]
                        simCombat = true
                        runVisibilityDrivers()
                        assert(pf:IsShown() == false and #pf.activeRows > 0 and row._shown == true,
                            "precondition Opus R21 M17: hidden picker with an armed row")
                        return pf, row
                    end
                    local pfO, rowO = driverHiddenPicker()
                    simCombat = false
                    _G.QUI_HideConsumables()
                    local m17Ooc = (#pfO.activeRows == 0 and rowO._shown == false and pfO.ownerButton == nil)
                    fireEventReal("PLAYER_REGEN_ENABLED")
                    local pfC, rowC = driverHiddenPicker()
                    _G.QUI_HideConsumables()
                    local m17Kept = (#pfC.activeRows > 0)
                    simCombat = false
                    fireEventReal("PLAYER_REGEN_ENABLED")
                    local m17Combat = (m17Kept and #pfC.activeRows == 0 and rowC._shown == false)
                    check(consumablesTag .. ": HideConsumablePicker releases armed rows of a picker the driver already hid (Opus R21 M17)",
                        m17Ooc and m17Combat and pickerCombatViolations == 0,
                        ("ooc=%s combat=%s viol=%d"):format(tostring(m17Ooc), tostring(m17Combat), pickerCombatViolations))

                    -- (iv) Turning the category off rebuilds the buttons; its open picker must not outlive them.
                    resetShown()
                    local pfD = openRealFlaskPicker()
                    local rowD = pfD.activeRows[1]
                    prof.general.consumableFlask = false
                    _G.QUI_RefreshConsumables()
                    local closedOnDisable = (pfD:IsShown() == false and #pfD.activeRows == 0
                        and not effectivelyClickable(rowD) and overlay:IsShown() == false)
                    prof.general.consumableFlask = nil
                    _G.QUI_RefreshConsumables()
                    local reopens = openRealFlaskPicker():IsShown()
                    _G.QUI_HideConsumables()
                    check(consumablesTag .. ": disabling the category closes its open picker (Astra R21 Spec P3)",
                        closedOnDisable and reopens == true,
                        ("closed=%s reopens=%s"):format(tostring(closedOnDisable), tostring(reopens)))
                end
                ownedFlaskCount = 0
                -- Case D (Opus R18 Nit M3): nonpersistent READY_CHECK session hidden -> unhidden during combat ->
                -- combat-end handler MUST restore alpha=1 and keep shown via displaySessionActive!
                prof.general.consumablePersistent = false
                conF:Hide()
                fireEventReal("READY_CHECK")
                assert(conF:IsShown() == true, "precondition Opus M3: ready check shown before combat")
                simCombat = true
                prof.layoutMode.hiddenHandles = { consumables = true }
                local okCombRC = pcall(_G.QUI_RefreshConsumables)
                assert(conF:GetAlpha() == 0, "precondition Opus M3: deferred hide set alpha=0")
                prof.layoutMode.hiddenHandles = {}
                simCombat = false
                fireEventReal("PLAYER_REGEN_ENABLED")
                local combRCRestored = (okCombRC and conF:IsShown() == true and conF:GetAlpha() == 1)
                fireEventReal("READY_CHECK_FINISHED")
                assert(conF:IsShown() == false, "precondition: ready check finished hides frame")
                -- Case E (Astra R18 P2 #3): queued persistent show in combat MUST NOT fire at regen after
                -- profile changes to consumablePersistent = false (both with and without second refresh)!
                prof.layoutMode.hiddenHandles = {}
                prof.general.consumablePersistent = true
                simCombat = true
                local okQueue1 = pcall(_G.QUI_RefreshConsumables) -- queues showConsumablesAfterCombat = true
                prof.general.consumablePersistent = false
                local okQueue2 = pcall(_G.QUI_RefreshConsumables) -- profile refresh with persistent=false
                conF._showCalls = 0
                simCombat = false
                fireEventReal("PLAYER_REGEN_ENABLED")
                local combQueueCancelledOnRefresh = (okQueue1 and okQueue2 and conF:IsShown() == false
                    and conF._showCalls == 0 and conF._unitEvents.UNIT_AURA == nil)
                -- Also verify combat-end revalidation when persistent flips to false without a second refresh:
                prof.general.consumablePersistent = true
                simCombat = true
                local okQueue3 = pcall(_G.QUI_RefreshConsumables)
                prof.general.consumablePersistent = false
                conF._showCalls = 0
                simCombat = false
                fireEventReal("PLAYER_REGEN_ENABLED")
                local combQueueRevalidatedAtRegen = (okQueue3 and conF:IsShown() == false
                    and conF._showCalls == 0 and conF._unitEvents.UNIT_AURA == nil)
                conF.Hide = origConHide
                conF.ClearAllPoints = origConClearPoints
                conF.SetPoint = origConSetPoint
                conF.SetScale = origConSetScale
                _G.CreateFrame = savedCreateFrameFn
                _G.InCombatLockdown = savedInCombatFn
                local conCombatDeferOK = (okCombRef and okCombRef2 and okCombRef3a and okCombRef3b
                    and combatHideCalls == 0 and combatSecureCreateCalls == 0 and combatGeomCalls == 0
                    and combAlphaZero and combEndHidden and combEndUnhid
                    and combRef3AlphaRestored and combRef3RebuiltOOC
                    and combPlainRebuiltOOC and combBothRebuiltOOC
                    and combDisPersistOK and combDisFeatureOK and combLmPreviewPreservedOK and combPickerOK
                    and combRCRestored and combQueueCancelledOnRefresh and combQueueRevalidatedAtRegen)
                assert(conCombatDeferOK, ("Astra R17-R19 / Opus R19 combat consumables failed: err1=%s err3a=%s err3b=%s errPlain=%s errPO=%s errPH=%s errPD=%s sec=%d geom=%d pViol=%d plain=%s both=%s disP=%s disF=%s lmPrev=%s pick=%s"):format(
                    tostring(errCombRef), tostring(errCombRef3a), tostring(errCombRef3b), tostring(errCombPlain),
                    tostring(errPickOrd), tostring(errPickHid), tostring(errPickDis),
                    combatSecureCreateCalls, combatGeomCalls, pickerCombatViolations,
                    tostring(combPlainRebuiltOOC), tostring(combBothRebuiltOOC),
                    tostring(combDisPersistOK), tostring(combDisFeatureOK),
                    tostring(combLmPreviewPreservedOK), tostring(combPickerOK)))

                -- Astra R17 P2 (Spec #1) + Astra R18 P2 #4 (Layout Mode preview teardown preserves active ready check):
                local lmCloseRehideOK = true
                local lmCloseReadyCheckOK = true
                if hydrated then
                    prof.general.consumablePersistent = true
                    prof.rotationAssistIcon.visibility = "always"
                    prof.layoutMode.hiddenHandles = { consumables = true, rotationAssistIcon = true }
                    lm:EnforceGameplayVisibility(true)
                    assert(conF:IsShown() == false and raF:IsShown() == false,
                        "precondition Astra P2 LM close: both tracked & hidden before LM open")
                    lm.isActive = true
                    _G.QUI_RefreshConsumables()
                    _G.QUI_RefreshRotationAssistIcon()
                    assert(conF:IsShown() == true and raF:IsShown() == true,
                        "precondition Astra P2 LM close: both visible while LM open")
                    lm:Close(true)
                    lmCloseRehideOK = (conF:IsShown() == false and raF:IsShown() == false)

                    -- Astra R18 P2 #4: Start READY_CHECK with consumables hidden -> open Layout Mode (previewOn) ->
                    -- unhide consumables handle -> Close(true) BEFORE READY_CHECK_FINISHED -> frame MUST stay shown!
                    prof.general.consumablePersistent = false
                    prof.layoutMode.hiddenHandles = { consumables = true }
                    lm:EnforceGameplayVisibility(true)
                    assert(conF:IsShown() == false, "precondition Astra R18 #4: hidden before ready check")
                    fireEventReal("READY_CHECK")
                    assert(conF:IsShown() == false, "precondition Astra R18 #4: stayed hidden during ready check")
                    local conDef = assert(lm._elements and lm._elements.consumables, "consumables registered in hydrated LM")
                    lm.isActive = true
                    conDef.onOpen()
                    assert(conF:IsShown() == true, "precondition Astra R18 #4: previewOn showed consumables in LM")
                    -- Unhide handle while Layout Mode is open, then close Layout Mode before READY_CHECK_FINISHED:
                    prof.layoutMode.hiddenHandles = {}
                    lm:Close(true)
                    local stayedShownForActiveRC = (conF:IsShown() == true)
                    -- Finishing the ready check afterwards hides it cleanly:
                    fireEventReal("READY_CHECK_FINISHED")
                    local hidAfterRCFinished = (conF:IsShown() == false)
                    -- Also verify ordinary preview (no ready check, nonpersistent) STILL hides on Close(true)!
                    lm.isActive = true
                    conDef.onOpen()
                    assert(conF:IsShown() == true, "precondition: previewOn showed ordinary preview")
                    lm:Close(true)
                    local ordinaryPreviewClosed = (conF:IsShown() == false)
                    -- And closing Layout Mode while consumables is STILL hidden hides the frame but preserves
                    -- active ready check so a later unhide restores it:
                    prof.layoutMode.hiddenHandles = { consumables = true }
                    lm:EnforceGameplayVisibility(true)
                    fireEventReal("READY_CHECK")
                    lm.isActive = true
                    conDef.onOpen()
                    lm:Close(true)
                    local stillHiddenWhileMasked = (conF:IsShown() == false)
                    prof.layoutMode.hiddenHandles = {}
                    lm:EnforceGameplayVisibility(true)
                    local laterUnhideRestoredRC = (conF:IsShown() == true)
                    fireEventReal("READY_CHECK_FINISHED")
                    -- Opus R19 N3: READY_CHECK fired WHILE Layout Mode is open MUST mark displaySessionActive
                    -- so Close(true) keeps consumables shown until READY_CHECK_FINISHED!
                    prof.general.consumablePersistent = false
                    prof.layoutMode.hiddenHandles = {}
                    lm:EnforceGameplayVisibility(true)
                    assert(conF:IsShown() == false, "precondition Opus N3: hidden before LM open")
                    lm.isActive = true
                    conDef.onOpen()
                    fireEventReal("READY_CHECK")
                    lm:Close(true)
                    local rcDuringLMStayedShown = (conF:IsShown() == true)
                    fireEventReal("READY_CHECK_FINISHED")
                    local rcDuringLMHidAfter = (conF:IsShown() == false)
                    lmCloseReadyCheckOK = stayedShownForActiveRC and hidAfterRCFinished
                        and ordinaryPreviewClosed and stillHiddenWhileMasked and laterUnhideRestoredRC
                        and rcDuringLMStayedShown and rcDuringLMHidAfter
                end
                prof.general.consumablePersistent = false
                prof.layoutMode.hiddenHandles = {}
                lm:EnforceGameplayVisibility(true)

                -- 5) Stub-to-hydrated transition during READY_CHECK -> hide -> READY_CHECK_FINISHED -> unhide!
                local stubToHydExpiredOK = true
                if not hydrated then
                    fireEventReal("READY_CHECK")
                    assert(conF:IsShown() == true, "precondition: ready check active before stub hide")
                    prof.layoutMode.hiddenHandles = { consumables = true }
                    lm:EnforceGameplayVisibility(true)
                    fireEventReal("READY_CHECK_FINISHED")
                    -- Hydrate layoutmode.lua onto the same stub table before unhiding!
                    local optNS = {}
                    local prevQUI = _G.QUI
                    _G.QUI = { _ns = realNS }
                    realNS.UIKit.GetPixelSize = function() return 1 end
                    realNS.UIKit.CreateBorderLines = function() end
                    realNS.UIKit.UpdateBorderLines = function() end
                    realNS.UIKit.DisablePixelSnap = function() end
                    realNS.UIKit.CreateIconButton = function() return mkRealWidget(nil) end
                    realNS.UIKit.CreateBackground = function() return mkRealWidget(nil) end
                    assert(loadfile("QUI_Options/bootstrap.lua"))("QUI_Options", optNS)
                    assert(loadfile("modules/layout/layoutmode.lua"))("QUI_Options", optNS)
                    _G.QUI = prevQUI
                    conF._showCalls = 0
                    prof.layoutMode.hiddenHandles = {}
                    lm:EnforceGameplayVisibility(true)
                    stubToHydExpiredOK = (conF:IsShown() == false and conF._showCalls == 0
                        and conF._unitEvents.UNIT_AURA == nil)
                end

                for k, v in pairs(savedGReal) do
                    if v == "__NIL__" then _G[k] = nil else _G[k] = v end
                end
                return rcHidOK, conHidOK, raHidOK, rcVisOK, conVisOK, raVisOK,
                    conPersistOK and conPersistHiddenGuardOK and conPersistToNonPersistOK and conCombatDeferOK
                        and lmCloseRehideOK and lmCloseReadyCheckOK,
                    rcTickWithTargetStayedHidden and rcTickAlwaysStayedHidden and rcAlwaysUnhideOK and raRefreshStayedHidden
                        and rcTargetToggleStayedHidden and rcUnhideNoTickOK,
                    conExpiredStayedHidden and stubToHydExpiredOK and conHideBeforeRCStayedHidden and conHideBeforeRCUnhideOK
            end

            for _, isHydrated in ipairs({ false, true }) do
                local tag = isHydrated and "hydrated" or "stub"
                local rcH, conH, raH, rcV, conV, raV, conP, ordGuard, expGuard = runRealConditionalModuleProbes(isHydrated)
                check("S9n (" .. tag .. "): real RangeCheck, nonpersistent Consumables (no UNIT_AURA), and combat-only RotationAssist stay hidden when initially hidden (Astra R15 P2 #1)",
                    rcH and conH and raH,
                    ("rc=%s con=%s ra=%s"):format(tostring(rcH), tostring(conH), tostring(raH)))
                check("S9n (" .. tag .. "): real RangeCheck, Consumables, RotationAssist restore visibility when initially shown, and persistent Consumables respects hidden guard & unhide (Opus/Astra R16)",
                    rcV and conV and raV and conP,
                    ("rc=%s con=%s ra=%s persist=%s"):format(tostring(rcV), tostring(conV), tostring(raV), tostring(conP)))
                check("S9n (" .. tag .. "): real RangeCheck NewTicker ticks (both configs) and ordinary RotationAssist refresh respect saved hides (Opus/Astra R16 P2 #1)",
                    ordGuard == true)
                check("S9n (" .. tag .. "): real Consumables READY_CHECK -> hide -> READY_CHECK_FINISHED -> unhide stays hidden incl. stub->hydrated transition (Astra R16 P2 #2)",
                    expGuard == true)
            end

            -- Astra R16 P2 #2 REAL MODULE PROBES for M+ Timer, Loot, and Party Keystones (both stub & hydrated):
            local function runRealExpiredSessionProbes(hydrated)
                local savedG2 = {}
                local function setG2(k, v)
                    if savedG2[k] == nil then savedG2[k] = _G[k] == nil and "__NIL__" or _G[k] end
                    _G[k] = v
                end
                local created2 = {}
                local function mkW2(name)
                    local w = {
                        _name = name, _shown = true, _alpha = 1, _events = {}, _scripts = {},
                        _hooks = {}, _points = {}, _scale = 1, _w = 180, _h = 100, _showCalls = 0,
                    }
                    function w:Show()
                        self._showCalls = self._showCalls + 1
                        local was = self._shown; self._shown = true
                        if not was then
                            if self._scripts.OnShow then self._scripts.OnShow(self) end
                            if self._hooks.OnShow then
                                for i = 1, #self._hooks.OnShow do self._hooks.OnShow[i](self) end
                            end
                        end
                    end
                    function w:Hide()
                        local was = self._shown; self._shown = false
                        if was then
                            if self._scripts.OnHide then self._scripts.OnHide(self) end
                            if self._hooks.OnHide then
                                for i = 1, #self._hooks.OnHide do self._hooks.OnHide[i](self) end
                            end
                        end
                    end
                    function w:IsShown() return self._shown end
                    function w:SetShown(v) if v then self:Show() else self:Hide() end end
                    function w:SetAlpha(a) self._alpha = a end
                    function w:GetAlpha() return self._alpha end
                    function w:SetSize(ww, hh) self._w, self._h = ww, hh end
                    function w:SetWidth(ww) self._w = ww end
                    function w:SetHeight(hh) self._h = hh end
                    function w:GetWidth() return self._w end
                    function w:GetHeight() return self._h end
                    function w:GetSize() return self._w, self._h end
                    function w:SetScale(s) self._scale = s end
                    function w:GetEffectiveScale() return self._scale end
                    function w:SetPoint(...) self._points = { { ... } } end
                    function w:GetPoint()
                        local p = self._points[1]
                        if p then return p[1], p[2], p[3], p[4], p[5] end
                        return "CENTER", _G.UIParent, "CENTER", 0, 0
                    end
                    function w:ClearAllPoints() self._points = {} end
                    function w:SetScript(ev, fn) self._scripts[ev] = fn end
                    function w:HookScript(ev, fn)
                        self._hooks[ev] = self._hooks[ev] or {}
                        self._hooks[ev][#self._hooks[ev] + 1] = fn
                    end
                    function w:RegisterEvent(ev) self._events[ev] = true end
                    function w:UnregisterEvent(ev) self._events[ev] = nil; self._unitEvents[ev] = nil end
                    function w:UnregisterAllEvents() self._events = {} end
                    function w:CreateFontString() return mkW2(nil) end
                    function w:CreateTexture() return mkW2(nil) end
                    function w:SetHighlightTexture() self._hl = self._hl or mkW2(nil) end
                    function w:GetHighlightTexture() self._hl = self._hl or mkW2(nil); return self._hl end
                    function w:GetStringWidth() return 40 end
                    setmetatable(w, { __index = function(_, k)
                        if type(k) == "string" and k:match("^[A-Z]") then return function() end end
                        return nil
                    end })
                    if name then setG2(name, w) end
                    created2[#created2 + 1] = w
                    return w
                end

                local prof2 = {
                    mplusTimer = { enabled = true, layoutMode = "full", scale = 1 },
                    loot = { enabled = true, lootUnderMouse = false },
                    lootRoll = { enabled = false },
                    general = { keyTrackerEnabled = true, fastAutoLoot = false, font = "Quazii", fontOutline = "OUTLINE" },
                    layoutMode = { hiddenHandles = {} },
                }
                local hm2 = makeLayoutModeHarness({ profile = prof2, inCombat = false })
                local rNS = hm2.ns
                rNS.Addon = hm2.core
                rNS.Helpers.DeepCopy = function(v)
                    if type(v) ~= "table" then return v end
                    local out = {}
                    for k, val in pairs(v) do out[k] = rNS.Helpers.DeepCopy(val) end
                    return out
                end
                rNS.Helpers.CreateStateTable = function() return setmetatable({}, { __mode = "k" }) end
                rNS.Helpers.DeferredHideOnShow = function() end
                rNS.Helpers.ApplyBarStyle = function() end
                rNS.Helpers.ApplyIconStyle = function() end
                rNS.Helpers.ApplyTextureStyle = function() end
                rNS.Helpers.Clamp = function(v, lo, hi)
                    if v < lo then return lo end
                    if v > hi then return hi end
                    return v
                end
                rNS.Helpers.FormatMMSS = function(sec)
                    sec = math.floor(tonumber(sec) or 0)
                    return ("%02d:%02d"):format(math.floor(sec / 60), sec % 60)
                end
                rNS.Helpers.TruncateUTF8 = function(s) return tostring(s or "") end
                rNS.Helpers.IsSecretValue = function() return false end
                rNS.Helpers.GetWindowColors = function() return 1, 1, 1, 1, 0, 0, 0, 1 end
                rNS.Helpers.GetModuleSettings = function(key, defaults)
                    local t = prof2[key] or {}
                    if type(defaults) == "table" then
                        for dk, dv in pairs(defaults) do
                            if t[dk] == nil then t[dk] = dv end
                        end
                    end
                    return t
                end
                rNS.Helpers.GetGeneralFont = function() return "Fonts\\FRIZQT__.TTF" end
                rNS.Helpers.GetGeneralFontOutline = function() return "OUTLINE" end
                rNS.Helpers.GetSkinBorderColor = function() return 1, 1, 1, 1 end
                rNS.Helpers.GetSkinBgColor = function() return 0, 0, 0, 1 end
                rNS.Helpers.CreateSkinColorGetter = function()
                    return function() return 1, 1, 1, 1, 0, 0, 0, 1 end
                end
                rNS.Helpers.ApplyFontWithFallback = function() end
                rNS.Helpers.SetFrameBackdropColor = function() end
                rNS.Helpers.SetFrameBackdropBorderColor = function() end
                rNS.SkinBase = setmetatable({
                    GetWindowColors = function() return 1, 1, 1, 1, 0, 0, 0, 1 end,
                    GetSkinColors = function() return 1, 1, 1, 1 end,
                    ApplyChromeBackdrop = function() end,
                    CreateCloseButton = function() return mkW2(nil) end,
                }, { __index = function() return function() end end })
                rNS.LSM = { Fetch = function() return "Fonts\\FRIZQT__.TTF" end }
                rNS.UIKit = {
                    ResolveFontPath = function() return "Fonts\\FRIZQT__.TTF" end,
                    GetPixelSize = function() return 1 end,
                    CreateBorderLines = function() end,
                    UpdateBorderLines = function() end,
                    DisablePixelSnap = function() end,
                }
                rNS.Registry = { _modules = {}, Register = function(_, k, d) rNS.Registry._modules[k] = d end }
                rNS.WhenLoggedIn = function() end

                local hasKey = true
                local pveFrame = mkW2("PVEFrame")
                pveFrame:Show()
                local blizzLoot = mkW2("LootFrame")
                setG2("UIParent", mkW2("UIParent"))
                setG2("CreateFrame", function(_, name) return mkW2(name) end)
                setG2("InCombatLockdown", function() return false end)
                setG2("C_Timer", {
                    After = function(_, fn) fn() end,
                    NewTimer = function() return { Cancel = function() end } end,
                    NewTicker = function() return { Cancel = function() end } end,
                })
                setG2("GetTime", function() return 100 end)
                setG2("GetNumLootItems", function() return 1 end)
                setG2("LootSlotHasItem", function() return true end)
                setG2("GetLootSlotInfo", function() return 134400, "Test Sword", 1, 0, 3, false, false, false, false end)
                setG2("GetLootSlotLink", function() return "|Hitem:12345|h[Test Sword]|h" end)
                setG2("GetLootSlotType", function() return 1 end)
                setG2("C_Item", { GetItemQualityColor = function() return 0, 0.44, 0.87 end })
                setG2("GetCursorPosition", function() return 500, 500 end)
                setG2("Enum", { LootSlotType = { Item = 1, Money = 2, Currency = 3 } })
                setG2("ITEM_QUALITY_COLORS", { [3] = { r = 0, g = 0.44, b = 0.87 } })
                setG2("C_ChallengeMode", {
                    GetActiveChallengeMapID = function() return 500 end,
                    GetMapUIInfo = function() return "Test Dungeon", 500, 1800, 134400 end,
                    GetActiveKeystoneInfo = function() return 10, {} end,
                    GetAffixInfo = function() return "Tyrannical" end,
                    GetDeathCount = function() return 0, 0 end,
                    IsChallengeModeActive = function() return true end,
                    GetChallengeCompletionInfo = function() return nil end,
                })
                setG2("C_Scenario", setmetatable({ GetInfo = function() return "Test", 1, 1 end, GetStepInfo = function() return "Step", "", 0 end }, { __index = function() return function() end end }))
                setG2("C_ScenarioInfo", setmetatable({
                    GetScenarioStepInfo = function() return { numCriteria = 0 } end,
                    GetCriteriaInfo = function() return nil end,
                }, { __index = function() return function() end end }))
                setG2("GetWorldElapsedTime", function() return 1, 10, 1 end)
                setG2("UnitName", function() return "Player", "Realm" end)
                setG2("UnitClass", function() return "Warrior", "WARRIOR", 1 end)
                setG2("RAID_CLASS_COLORS", { WARRIOR = { r = 0.78, g = 0.61, b = 0.43, colorStr = "FFC79C6E" } })
                setG2("C_PlayerInfo", { GetPlayerMythicPlusRatingSummary = function() return nil end })
                setG2("IsSpellKnown", function() return false end)
                setG2("UnitIsGroupLeader", function() return true end)
                setG2("GetNumGroupMembers", function() return 1 end)
                setG2("IsInGroup", function() return false end)
                setG2("IsInRaid", function() return false end)
                setG2("QUI_HasFrameAnchor", function() return false end)
                setG2("QUI_MPlusTimer", nil)
                setG2("QUI_RefreshKeyTracker", nil)
                setG2("QUI_IsLayoutModeActive", function() return rNS.QUI_LayoutMode and rNS.QUI_LayoutMode.isActive == true end)
                local openRaidMock = {
                    GetKeystoneInfo = function() return hasKey and { level = 12, challengeMapID = 500 } or nil end,
                    GetAllKeystonesInfo = function() return {} end,
                    RequestKeystoneDataFromParty = function() end,
                    RegisterCallback = function() end,
                }
                local libStubObj = setmetatable({
                    GetLibrary = function(_, lib)
                        if lib == "LibOpenRaid-1.0" then return openRaidMock end
                        return { Fetch = function() return "Fonts\\FRIZQT__.TTF" end }
                    end,
                }, {
                    __call = function(self, lib) return self:GetLibrary(lib) end,
                })
                setG2("LibStub", libStubObj)

                local lm2 = hm2.ns.QUI_LayoutMode
                if not hydrated then
                    local stNS2 = {
                        L = rNS.L, Helpers = rNS.Helpers, SafeCall = rNS.SafeCall,
                        SafeCallMethod = rNS.SafeCallMethod, Registry = rNS.Registry, Addon = rNS.Addon,
                    }
                    assert(loadfile("modules/layout/layoutmode_stub.lua"))("QUI", stNS2)
                    lm2 = stNS2.QUI_LayoutMode
                    rNS.QUI_LayoutMode = lm2
                end

                assert(loadfile("modules/dungeon/mplus_timer.lua"))("QUI", rNS)
                assert(loadfile("modules/skinning/notifications/loot.lua"))("QUI", rNS)
                assert(loadfile("modules/dungeon/party_keystones.lua"))("QUI", rNS)
                rNS.Addon.Loot:Initialize()

                local function fire2(ev, ...)
                    for i = 1, #created2 do
                        local f = created2[i]
                        if f._events and f._events[ev] and f._scripts and f._scripts.OnEvent then
                            f._scripts.OnEvent(f, ev, ...)
                        end
                    end
                end

                -- (a) Real M+ Timer: EnableChallengeMode -> hide -> unhide restores;
                --     EnableChallengeMode -> hide -> DisableChallengeMode -> unhide stays hidden!
                local mp = assert(_G.QUI_MPlusTimer)
                mp:EnableChallengeMode()
                local mpF = assert(_G.QUI_MPlusTimerFrame)
                assert(mpF:IsShown() == true, "precondition: real MPlusTimer shown in challenge")
                prof2.layoutMode.hiddenHandles = { mplusTimer = true }
                lm2:EnforceGameplayVisibility(true)
                assert(mpF:IsShown() == false)
                prof2.layoutMode.hiddenHandles = {}
                lm2:EnforceGameplayVisibility(true)
                local mpActiveRestored = (mpF:IsShown() == true)
                prof2.layoutMode.hiddenHandles = { mplusTimer = true }
                lm2:EnforceGameplayVisibility(true)
                mp:DisableChallengeMode()
                mpF._showCalls = 0
                prof2.layoutMode.hiddenHandles = {}
                lm2:EnforceGameplayVisibility(true)
                local mpExpiredStayedHidden = (mpF:IsShown() == false and mpF._showCalls == 0)
                -- Opus R17 P2 #4: hide BEFORE EnableChallengeMode() -> stays hidden; unhide -> shown!
                prof2.layoutMode.hiddenHandles = { mplusTimer = true }
                lm2:EnforceGameplayVisibility(true)
                mpF._showCalls = 0
                mp:EnableChallengeMode()
                local mpHideBeforeTriggerOK = (mpF:IsShown() == false and mpF._showCalls == 0)
                prof2.layoutMode.hiddenHandles = {}
                lm2:EnforceGameplayVisibility(true)
                local mpHideBeforeUnhideOK = (mpF:IsShown() == true)
                mp:DisableChallengeMode()

                -- (b) Real Loot Frame: LOOT_OPENED -> hide -> unhide restores;
                --     LOOT_OPENED -> hide -> LOOT_CLOSED -> unhide stays hidden;
                --     Opus R17 P2 #5: hide BEFORE LOOT_OPENED -> stays hidden, unhide -> shown;
                --     Astra R17 P2: LOOT_CLOSED while disabled expires session so re-enable+unhide stays hidden!
                fire2("LOOT_OPENED", false, false)
                local lf = assert(_G.QUI_LootFrame)
                assert(lf:IsShown() == true, "precondition: real QUI_LootFrame shown on LOOT_OPENED")
                prof2.layoutMode.hiddenHandles = { lootFrame = true }
                lm2:EnforceGameplayVisibility(true)
                assert(lf:IsShown() == false)
                prof2.layoutMode.hiddenHandles = {}
                lm2:EnforceGameplayVisibility(true)
                local lootActiveRestored = (lf:IsShown() == true)
                prof2.layoutMode.hiddenHandles = { lootFrame = true }
                lm2:EnforceGameplayVisibility(true)
                fire2("LOOT_CLOSED")
                lf._showCalls = 0
                prof2.layoutMode.hiddenHandles = {}
                lm2:EnforceGameplayVisibility(true)
                local lootExpiredStayedHidden = (lf:IsShown() == false and lf._showCalls == 0)
                -- Opus R17 P2 #5: hide BEFORE LOOT_OPENED -> LOOT_OPENED -> stays hidden; unhide -> shown!
                prof2.layoutMode.hiddenHandles = { lootFrame = true }
                lm2:EnforceGameplayVisibility(true)
                lf._showCalls = 0
                fire2("LOOT_OPENED", false, false)
                local lootHideBeforeTriggerOK = (lf:IsShown() == false and lf._showCalls == 0)
                prof2.layoutMode.hiddenHandles = {}
                lm2:EnforceGameplayVisibility(true)
                local lootHideBeforeUnhideOK = (lf:IsShown() == true)
                -- Astra R17 P2: LOOT_CLOSED while loot disabled MUST expire lootSessionOpen!
                prof2.layoutMode.hiddenHandles = { lootFrame = true }
                lm2:EnforceGameplayVisibility(true)
                prof2.loot.enabled = false
                fire2("LOOT_CLOSED")
                prof2.loot.enabled = true
                lf._showCalls = 0
                prof2.layoutMode.hiddenHandles = {}
                lm2:EnforceGameplayVisibility(true)
                local lootDisabledCloseOK = (lf:IsShown() == false and lf._showCalls == 0)
                local _ = blizzLoot

                -- (c) Real Party Keystones: PVEFrame shown -> hide -> PVEFrame closes -> unhide stays hidden;
                --     PVEFrame opens while hidden -> stays hidden; PVEFrame open -> unhide restores;
                --     Astra R17 P3 + Opus Nit: 1 rebuild per ordinary refresh & 1 rebuild on PLAYER_REGEN_ENABLED!
                local kf = assert(_G.QUIKeyTrackerFrame)
                _G.QUI_RefreshKeyTracker()
                assert(kf:IsShown() == true, "precondition: real QUIKeyTrackerFrame shown while PVEFrame open")
                prof2.layoutMode.hiddenHandles = { partyKeystones = true }
                lm2:EnforceGameplayVisibility(true)
                assert(kf:IsShown() == false)
                pveFrame:Hide()
                kf._showCalls = 0
                prof2.layoutMode.hiddenHandles = {}
                lm2:EnforceGameplayVisibility(true)
                local ksExpiredStayedHidden = (kf:IsShown() == false and kf._showCalls == 0)
                prof2.layoutMode.hiddenHandles = { partyKeystones = true }
                lm2:EnforceGameplayVisibility(true)
                pveFrame:Show()
                local ksHiddenOnPVEOpen = (kf:IsShown() == false)
                prof2.layoutMode.hiddenHandles = {}
                lm2:EnforceGameplayVisibility(true)
                local ksActiveRestored = (kf:IsShown() == true)
                -- Count rebuilds on ordinary refresh & PLAYER_REGEN_ENABLED (Astra R17 P3 + Opus Nit):
                local origGetKS = openRaidMock.GetKeystoneInfo
                local ksQueryCalls = 0
                openRaidMock.GetKeystoneInfo = function(u)
                    ksQueryCalls = ksQueryCalls + 1
                    return origGetKS(u)
                end
                ksQueryCalls = 0
                _G.QUI_RefreshKeyTracker()
                -- UpdateVisibility calls GetKeystoneInfo once to check anyoneHasKey + UpdateAll/UpdateAllKeystones calls it once for player = 2 total (NOT 3 from double rebuild!)
                local ksRefreshQueries = ksQueryCalls
                ksQueryCalls = 0
                fire2("PLAYER_REGEN_ENABLED")
                local ksRegenQueries = ksQueryCalls
                openRaidMock.GetKeystoneInfo = origGetKS
                local ksNoDupRebuildsOK = (ksRefreshQueries <= 2 and ksRegenQueries <= 2)

                for k, v in pairs(savedG2) do
                    if v == "__NIL__" then _G[k] = nil else _G[k] = v end
                end
                return mpActiveRestored and mpExpiredStayedHidden and mpHideBeforeTriggerOK and mpHideBeforeUnhideOK,
                    lootActiveRestored and lootExpiredStayedHidden and lootHideBeforeTriggerOK and lootHideBeforeUnhideOK and lootDisabledCloseOK,
                    ksExpiredStayedHidden and ksHiddenOnPVEOpen and ksActiveRestored and ksNoDupRebuildsOK
            end

            for _, isHydrated in ipairs({ false, true }) do
                local tag = isHydrated and "hydrated" or "stub"
                local mpOK, lootOK, ksOK = runRealExpiredSessionProbes(isHydrated)
                check("S9n (" .. tag .. "): real M+ Timer, Loot, and Party Keystones respect live session expiry, hide-before-trigger, disabled close & single rebuild (Opus/Astra R17)",
                    mpOK and lootOK and ksOK,
                    ("mplus=%s loot=%s keystones=%s"):format(tostring(mpOK), tostring(lootOK), tostring(ksOK)))
            end

            -- Astra R17 P2 + Opus R17 P3 + Opus R18 M7 + Astra R18 P2 #2:
            --   1) module_addons_content.lua sparse Bags import (nil AND `{}` missing leaf flag) reads OFF.
            --   2) setEnabled(true) seeds missing profile.bags defaults when defaults exist, merges missing
            --      subtables without clobbering existing fields, and leaves defaults untouched.
            --   3) Real QUI_Bags/bags/views/item_buttons.lua ItemButtons.Dress on an occupied slot succeeds
            --      before reload both with seeded defaults AND even if defaults are absent (bare `{ enabled = true }`)!
            do
                local savedG3 = {}
                local function setG3(k, v)
                    if savedG3[k] == nil then savedG3[k] = _G[k] == nil and "__NIL__" or _G[k] end
                    _G[k] = v
                end
                local defaultBags = {
                    enabled = false,
                    appearance = { iconSize = 36, greyJunk = true, corners = {} },
                    behavior = { junk = { exclusions = {} } },
                }
                local defaultDM = {
                    native = {
                        enabled = true,
                        windows = {
                            [1] = { damageMeterType = 0, name = "Default Window 1" },
                        },
                    },
                }
                local sparseProf = {}
                setG3("QUI", { db = { profile = sparseProf, defaults = { profile = { bags = defaultBags, damageMeter = defaultDM } } }, SafeReload = function() end })
                setG3("C_AddOns", { DoesAddOnExist = function() return true end })
                local registeredFeats = {}
                local maNS = {
                    L = setmetatable({}, { __index = function(_, k) return k end }),
                    Helpers = loadRealHelpers(),
                    Settings = {
                        Schema = { Feature = function(def) return def end },
                        Registry = {
                            RegisterFeature = function(_, def) registeredFeats[def.id] = def end,
                        },
                    },
                    AddonLoader = {
                        IsModuleAddonEnabled = function() return true end,
                        SetModuleAddonEnabled = function() return "reload" end,
                    },
                    QUI_Modules = { NotifyChanged = function() end },
                }
                assert(loadfile("core/addon_manifest.lua"))("QUI", maNS)
                assert(loadfile("core/settings/content/module_addons_content.lua"))("QUI", maNS)
                local bagsFeat = registeredFeats["moduleAddon_QUI_Bags"]
                local sparseBagsReadOff = (bagsFeat ~= nil and bagsFeat.moduleEntry.isEnabled() == false)
                -- Opus R18 M7: empty table `{}` (missing leaf `enabled`) MUST also read OFF!
                sparseProf.bags = {}
                local emptyTableReadOff = (bagsFeat.moduleEntry.isEnabled() == false)
                sparseProf.bags = nil
                bagsFeat.moduleEntry.setEnabled(true, { suppressReloadPrompt = true })
                local sparseBagsWriteOn = (type(sparseProf.bags) == "table" and sparseProf.bags.enabled == true
                    and bagsFeat.moduleEntry.isEnabled() == true)
                local seededDefaultsOK = (type(sparseProf.bags.behavior) == "table"
                    and type(sparseProf.bags.behavior.junk) == "table"
                    and type(sparseProf.bags.appearance) == "table"
                    and sparseProf.bags.appearance.iconSize == 36
                    and sparseProf.bags.behavior ~= defaultBags.behavior
                    and defaultBags.enabled == false)
                -- Empty `{}` table seeds full defaults cleanly too, in place (modules may already hold the table):
                local emptyBags = {}
                sparseProf.bags = emptyBags
                bagsFeat.moduleEntry.setEnabled(true, { suppressReloadPrompt = true })
                local emptySeededOK = (sparseProf.bags == emptyBags and sparseProf.bags.enabled == true
                    and type(sparseProf.bags.behavior) == "table"
                    and type(sparseProf.bags.behavior.junk) == "table")
                -- Existing non-empty partial table preserves user fields without mutating or resurrecting subtables:
                sparseProf.bags = { appearance = { iconSize = 44 } }
                bagsFeat.moduleEntry.setEnabled(true, { suppressReloadPrompt = true })
                local partialPreserveOK = (sparseProf.bags.enabled == true
                    and sparseProf.bags.appearance.iconSize == 44)
                -- Astra R19 P2 #2: Toggling Damage Meter OFF and ON with 5->4 windows (`defaultWindowDeleted=true`,
                -- windows[1] deleted) MUST NOT resurrect `native.windows[1]`!
                local dmFeat = assert(registeredFeats["moduleAddon_QUI_DamageMeter"], "Damage Meter feature registered")
                sparseProf.damageMeter = {
                    native = {
                        enabled = true,
                        defaultWindowDeleted = true,
                        windows = {
                            [2] = { damageMeterType = 1, name = "W2" },
                            [3] = { damageMeterType = 2, name = "W3" },
                            [4] = { damageMeterType = 3, name = "W4" },
                            [5] = { damageMeterType = 4, name = "W5" },
                        },
                    },
                }
                dmFeat.moduleEntry.setEnabled(false, { suppressReloadPrompt = true })
                dmFeat.moduleEntry.setEnabled(true, { suppressReloadPrompt = true })
                local dmWinCount = 0
                for _ in pairs(sparseProf.damageMeter.native.windows) do dmWinCount = dmWinCount + 1 end
                local dmNoResurrectOK = (sparseProf.damageMeter.native.enabled == true
                    and sparseProf.damageMeter.native.defaultWindowDeleted == true
                    and sparseProf.damageMeter.native.windows[1] == nil
                    and dmWinCount == 4)
                local partialMergeOK = emptySeededOK and partialPreserveOK and dmNoResurrectOK

                -- Astra R20 P2: with the SHIPPED defaults, a partial Bags import enabled through Module Addons must
                -- get its missing `behavior` so the real chassis.lua Sort menu can switch from Quality to Name.
                local shippedNS = { L = maNS.L }
                assert(loadfile("core/defaults.lua"))("QUI", shippedNS)
                local shipped = assert(shippedNS.defaults and shippedNS.defaults.profile, "shipped profile defaults")
                _G.QUI.db.defaults.profile = shipped
                local sortRadios, bagRefreshes = {}, 0
                setG3("MenuUtil", { CreateContextMenu = function(_, build)
                    build(nil, {
                        CreateTitle = function() end,
                        CreateCheckbox = function() end,
                        CreateRadio = function(_, label, isSelected, select)
                            sortRadios[label] = { isSelected = isSelected, select = select }
                        end,
                    })
                end })
                local chassisNS = {
                    L = maNS.L,
                    UIKit = {},
                    Helpers = { CreateDBGetter = function(key) return function() return sparseProf[key] end end },
                    Bags = { BagWindow = { Refresh = function() bagRefreshes = bagRefreshes + 1 end } },
                }
                assert(loadfile("QUI_Bags/bags/views/chassis.lua"))("QUI_Bags", chassisNS)
                local partialBags = { appearance = { iconSize = 44 } }
                sparseProf.bags = partialBags
                bagsFeat.moduleEntry.setEnabled(true, { suppressReloadPrompt = true })
                chassisNS.Bags.Chassis.ShowSortMenu({})
                local sortStartsQuality = sortRadios.Quality.isSelected() and not sortRadios.Name.isSelected()
                sortRadios.Name.select()
                local sortNameOK = (sortStartsQuality and sortRadios.Name.isSelected()
                    and not sortRadios.Quality.isSelected() and bagRefreshes == 1
                    and chassisNS.Bags.Chassis.SortModeText() == "Name")
                local partialSeedOK = (sparseProf.bags == partialBags and partialBags.enabled == true
                    and partialBags.appearance.iconSize == 44
                    and partialBags.appearance.columns == shipped.bags.appearance.columns
                    and partialBags.behavior.sortKey == "name"
                    and shipped.bags.behavior.sortKey == "quality" and shipped.bags.enabled == false)
                check("S9o: partial Bags import enabled via Module Addons seeds behavior, real chassis.lua Sort menu switches Quality -> Name (Astra R20)",
                    sortNameOK and partialSeedOK,
                    ("sort=%s seed=%s"):format(tostring(sortNameOK), tostring(partialSeedOK)))

                -- Same seeding against the shipped Damage Meter defaults: missing scalars arrive, but a deleted
                -- default window stays deleted however the import spells it (5->4 list, emptied list, no list).
                local function dmToggleKeepsDeletedWindow(windows, expectedCount)
                    sparseProf.damageMeter = {
                        native = { enabled = true, defaultWindowDeleted = true, windows = windows },
                    }
                    dmFeat.moduleEntry.setEnabled(false, { suppressReloadPrompt = true })
                    dmFeat.moduleEntry.setEnabled(true, { suppressReloadPrompt = true })
                    local native = sparseProf.damageMeter.native
                    local n = 0
                    for _ in pairs(native.windows or {}) do n = n + 1 end
                    return native.windows == windows and n == expectedCount
                        and native.defaultWindowDeleted == true and native.enabled == true
                        and native.refreshRateIdle == shipped.damageMeter.native.refreshRateIdle
                end
                local dmFourOK = dmToggleKeepsDeletedWindow({
                    [2] = { name = "W2" }, [3] = { name = "W3" }, [4] = { name = "W4" }, [5] = { name = "W5" },
                }, 4)
                local dmEmptiedOK = dmToggleKeepsDeletedWindow({}, 0)
                local dmAbsentOK = dmToggleKeepsDeletedWindow(nil, 0)
                -- Arrays are atomic: an existing colour is never padded, a missing one arrives whole and unshared.
                local ufFeat = assert(registeredFeats["moduleAddon_QUI_UnitFrames"], "Unit Frames feature registered")
                sparseProf.quiUnitFrames = { general = { darkModeHealthColor = { 1, 0, 0 } } }
                ufFeat.moduleEntry.setEnabled(true, { suppressReloadPrompt = true })
                local ufGeneral, shippedGeneral = sparseProf.quiUnitFrames.general, shipped.quiUnitFrames.general
                local arraysAtomicOK = (#ufGeneral.darkModeHealthColor == 3
                    and #ufGeneral.darkModeBgColor == #shippedGeneral.darkModeBgColor
                    and ufGeneral.darkModeBgColor ~= shippedGeneral.darkModeBgColor)
                check("S9o: seeding shipped Damage Meter defaults never resurrects the deleted default window, arrays stay atomic (Astra R19/R20)",
                    dmFourOK and dmEmptiedOK and dmAbsentOK and arraysAtomicOK,
                    ("four=%s emptied=%s absent=%s arrays=%s"):format(tostring(dmFourOK), tostring(dmEmptiedOK),
                        tostring(dmAbsentOK), tostring(arraysAtomicOK)))

                -- Now test real QUI_Bags/bags/views/item_buttons.lua ItemButtons.Dress on an occupied slot
                -- with BOTH seeded profile AND bare `{ enabled = true }` (no defaults available)!
                local activeBagsSettings = sparseProf.bags
                local bagsNS = {
                    Helpers = {
                        CreateDBGetter = function() return function() return activeBagsSettings end end,
                        ApplyIconStyle = function() end,
                        GetWindowColors = function() return 1, 1, 1, 1 end,
                        GetGeneralFont = function() return "Fonts\\FRIZQT__.TTF" end,
                    },
                    UIKit = { UpdateBorderLines = function() end, CreateBorderLines = function() end },
                    SafeCall = function(_, fn, ...) return pcall(fn, ...) end,
                    Bags = {
                        Junk = { IsJunk = function(live) return live and live.quality == 0 end },
                        CornerWidgets = { Apply = function() end },
                    },
                }
                setG3("SetItemButtonTexture", function() end)
                setG3("SetItemButtonCount", function() end)
                setG3("SetItemButtonOverlay", function() end)
                setG3("ClearItemButtonOverlay", function() end)
                setG3("SetItemButtonDesaturated", function() end)
                setG3("CooldownFrame_Set", function() end)
                setG3("C_Container", {
                    GetContainerItemCooldown = function() return 0, 0, 1 end,
                    GetContainerItemInfo = function() return { itemID = 1234, quality = 0, isLocked = false } end,
                    GetContainerItemEquipmentSetInfo = function() return false end,
                })
                setG3("ITEM_QUALITY_COLORS", { [0] = { r = 0.6, g = 0.6, b = 0.6 }, [1] = { r = 1, g = 1, b = 1 } })
                assert(loadfile("QUI_Bags/bags/views/item_buttons.lua"))("QUI_Bags", bagsNS)
                local fakeBtn = {
                    Cooldown = { Hide = function() end },
                    _icon = { SetTexture = function() end, Show = function() end, Hide = function() end, SetDesaturated = function() end, SetVertexColor = function() end },
                    _count = { SetText = function() end },
                    GetBagID = function() return 0 end,
                    GetID = function() return 1 end,
                    SetAlpha = function() end,
                }
                local occEntry = { icon = 134400, quality = 0, link = "|Hitem:1234|h[Gray Rock]|h" }
                local okDressSeeded, errDressSeeded = pcall(bagsNS.Bags.ItemButtons.Dress, fakeBtn, occEntry, nil, nil)
                -- Now bare `{ enabled = true }` (no behavior/appearance subtables at all!):
                activeBagsSettings = { enabled = true }
                local okDressBare, errDressBare = pcall(bagsNS.Bags.ItemButtons.Dress, fakeBtn, occEntry, nil, nil)
                local okDressCached, errDressCached = pcall(bagsNS.Bags.ItemButtons.DressCached, fakeBtn, occEntry, nil)
                setG3("GetGuildBankItemInfo", function() return 134400, 1, false end)
                local okDressGuild, errDressGuild = pcall(bagsNS.Bags.ItemButtons.DressGuildLive, fakeBtn, 1, 1, occEntry, nil)

                for k, v in pairs(savedG3) do
                    if v == "__NIL__" then _G[k] = nil else _G[k] = v end
                end
                check("S9o: module_addons_content sparse Bags import (nil & {}) reads OFF, seeds defaults, and real ItemButtons.Dress handles occupied slots without crash (Astra/Opus R17-R18)",
                    sparseBagsReadOff and emptyTableReadOff and sparseBagsWriteOn and seededDefaultsOK
                        and partialMergeOK and okDressSeeded and okDressBare and okDressCached and okDressGuild,
                    ("readOff=%s emptyOff=%s writeOn=%s seeded=%s merge=%s dressS=%s(%s) dressB=%s(%s) cached=%s(%s) guild=%s(%s)"):format(
                        tostring(sparseBagsReadOff), tostring(emptyTableReadOff), tostring(sparseBagsWriteOn),
                        tostring(seededDefaultsOK), tostring(partialMergeOK),
                        tostring(okDressSeeded), tostring(errDressSeeded),
                        tostring(okDressBare), tostring(errDressBare),
                        tostring(okDressCached), tostring(errDressCached),
                        tostring(okDressGuild), tostring(errDressGuild)))
            end
        end

        for k, v in pairs(savedG) do _G[k] = v end
    end
end

-- =========================================================================
-- Suite 10: Astra R21 regressions on real modules
-- =========================================================================

-- Runs fn and puts _G back exactly as it was, even if fn throws.
local function withGlobals(fn)
    local saved = {}
    for k, v in pairs(_G) do saved[k] = v end
    local ok, err = xpcall(fn, debug.traceback)
    for k in pairs(_G) do
        if saved[k] == nil then _G[k] = nil end
    end
    for k, v in pairs(saved) do _G[k] = v end
    assert(ok, err)
end

-- P2 #1: a partial import that enables a module arrives without the settings that module indexes unguarded.
-- Real profile_io, loader, manifest, shipped defaults and Bags sort menu.
withGlobals(function()
    local L = setmetatable({}, { __index = function(_, k) return k end })
    local shippedNS = { L = L }
    assert(loadfile("core/defaults.lua"))("QUI", shippedNS)
    local shipped = shippedNS.defaults.profile
    local deepCopy = loadRealHelpers().DeepCopy

    local function runImport(startProfile, import)
        local env = { loaded = {}, behaviorAtLoad = nil, behaviorAtRefresh = nil, bagRefreshes = 0, radios = {} }
        local profile = startProfile
        local core = { db = {
            profile = profile, profiles = { Default = profile }, defaults = { profile = shipped },
            GetCurrentProfile = function() return "Default" end,
        } }
        local function noteRefresh() env.behaviorAtRefresh = profile.bags and profile.bags.behavior end
        local helpers = loadRealHelpers()
        helpers.GetCore = function() return core end
        local ns = {
            L = L, Addon = core, Helpers = helpers,
            SafeCall = function(_, fn, ...) return pcall(fn, ...) end,
            SafeCallMethod = function(_, obj, method, ...) return pcall(obj[method], obj, ...) end,
            WhenLoggedIn = function(fn) fn() end,
            RunAfterFirstFrame = function(fn) fn() end,
            Registry = { Register = function() end, RefreshAll = noteRefresh, RefreshByCategories = noteRefresh },
            Settings = { Pins = {
                ProfileFeatureCategories = {
                    groupFrames = { topLevelKeys = {}, frameAnchorKeys = {} },
                    auraDisplays = { topLevelKeys = {}, frameAnchorKeys = {} },
                },
                SyncProfileFeatureSources = function() end,
                CopyProfileFeatureAnchors = function() end,
                HandleSelectiveImport = function() end,
                HandleFullImportSnapshot = function() end,
            } },
        }
        core._ns = ns
        _G.QUI = core
        _G.InCombatLockdown = function() return false end
        _G.CreateFrame = function()
            return setmetatable({}, { __index = function() return function() end end })
        end
        _G.C_Timer = { After = function() end }
        _G.C_AddOns = {
            IsAddOnLoaded = function(f) return env.loaded[f] == true end,
            DoesAddOnExist = function() return true end,
            GetAddOnEnableState = function() return 2 end,
            LoadAddOn = function(f)
                env.loaded[f] = true
                if f == "QUI_Bags" then env.behaviorAtLoad = profile.bags.behavior end
                return true
            end,
        }
        assert(loadfile("core/addon_manifest.lua"))("QUI", ns)
        assert(loadfile("core/addon_loader.lua"))("QUI", ns)
        assert(loadfile("core/profile_io.lua"))("QUI", ns)
        env.ok, env.err = import(core)
        env.profile = profile

        _G.MenuUtil = { CreateContextMenu = function(_, build)
            build(nil, {
                CreateTitle = function() end,
                CreateCheckbox = function() end,
                CreateRadio = function(_, label, isSelected, select)
                    env.radios[label] = { isSelected = isSelected, select = select }
                end,
            })
        end }
        local bagsNS = {
            L = L, UIKit = {},
            Helpers = { CreateDBGetter = function(key) return function() return profile[key] end end },
            Bags = { BagWindow = { Refresh = function() env.bagRefreshes = env.bagRefreshes + 1 end } },
        }
        assert(loadfile("QUI_Bags/bags/views/chassis.lua"))("QUI_Bags", bagsNS)
        env.chassis = bagsNS.Bags.Chassis
        return env
    end

    local function sortSwitchesToName(env)
        env.chassis.ShowSortMenu({})
        local r = env.radios
        if not r.Quality.isSelected() or r.Name.isSelected() then return false end
        r.Name.select()
        return r.Name.isSelected() and not r.Quality.isSelected() and env.bagRefreshes == 1
            and env.chassis.SortModeText() == "Name" and env.profile.bags.behavior.sortKey == "name"
    end
    local function bagsSeeded(env)
        local bags = env.profile.bags
        return env.ok == true and env.loaded.QUI_Bags == true
            and env.behaviorAtLoad ~= nil and env.behaviorAtRefresh ~= nil
            and bags.enabled == true and bags.appearance.iconSize == 44
            and bags.appearance.columns == shipped.bags.appearance.columns
            and bags.behavior ~= shipped.bags.behavior
    end
    local function partialBags() return { enabled = true, appearance = { iconSize = 44 } } end

    local payload = {
        bags = partialBags(),
        reminders = { enabled = true, leadTime = 9 },
        spellReminders = { enabled = false },
        damageMeter = { native = {
            defaultWindowDeleted = true,
            windows = { [2] = { name = "W2" }, [3] = { name = "W3" } },
            appearance = { global = { barColor = { 1, 0, 0 } } },
        } },
    }
    local full = runImport({}, function(core) return core:ImportProfileFromValidatedPayload(payload) end)
    local fullSeeded, fullSorts = bagsSeeded(full), sortSwitchesToName(full)
    check("S10: full import of partial enabled Bags seeds behavior before load, real Sort menu switches Quality -> Name (Astra R21 P2 #1)",
        fullSeeded and fullSorts,
        ("ok=%s(%s) seeded=%s sort=%s"):format(tostring(full.ok), tostring(full.err), tostring(fullSeeded), tostring(fullSorts)))

    -- Every section of a loading LoD addon is filled; nothing the user set, deleted or left disabled is touched.
    local fp = full.profile
    local native = fp.damageMeter.native
    local windows = 0
    for _ in pairs(native.windows) do windows = windows + 1 end
    local userDataKept = (fp.reminders.leadTime == 9 and fp.reminders.linger == shipped.reminders.linger
        and native.refreshRateIdle == shipped.damageMeter.native.refreshRateIdle
        and windows == 2 and native.windows[1] == nil and native.windows[2].size == nil
        and native.defaultWindowDeleted == true and #native.appearance.global.barColor == 3
        and native.appearance.global.barColor[1] == 1)
    local disabledKept = (fp.spellReminders.enabled == false and type(fp.spellReminders.reminders) == "table"
        and next(fp.spellReminders.reminders) == nil)
    local shippedIntact = (shipped.bags.enabled == false and shipped.bags.behavior.sortKey == "quality"
        and shipped.bags.appearance.iconSize == 36 and payload.bags.behavior == nil)
    check("S10: import seeding keeps user values, deleted windows, colour arrays and the off switch of disabled sections",
        userDataKept and disabledKept and shippedIntact,
        ("user=%s windows=%d disabled=%s shipped=%s"):format(tostring(userDataKept), windows,
            tostring(disabledKept), tostring(shippedIntact)))

    local selective = runImport({ bags = deepCopy(shipped.bags) }, function(core)
        return core:ImportProfileSelectionFromValidatedPayload({ bags = partialBags() }, { "bags" })
    end)
    local selSeeded, selSorts = bagsSeeded(selective), sortSwitchesToName(selective)
    check("S10: selective import of partial enabled Bags seeds behavior before load, real Sort menu switches Quality -> Name (Astra R21 P2 #1)",
        selSeeded and selSorts,
        ("ok=%s(%s) seeded=%s sort=%s"):format(tostring(selective.ok), tostring(selective.err),
            tostring(selSeeded), tostring(selSorts)))

    -- Sections the import leaves out: a default-on module gets its settings, a default-off one stays off.
    local sparse = runImport({}, function(core)
        return core:ImportProfileFromValidatedPayload({ bags = { appearance = { iconSize = 44 } } })
    end)
    local sp = sparse.profile
    check("S10: import seeding does not enable or fill default-off modules, and fills an omitted default-on one",
        sparse.ok == true and sparse.loaded.QUI_Bags == nil and sp.bags.enabled == nil and sp.bags.behavior == nil
            and sp.reminders == nil and sp.spellReminders == nil and sp.chat == nil
            and sp.damageMeter.native.enabled == true and #sp.damageMeter.native.windows == 1,
        ("ok=%s(%s) bagsLoaded=%s"):format(tostring(sparse.ok), tostring(sparse.err), tostring(sparse.loaded.QUI_Bags)))
    local emptied = runImport({}, function(core)
        return core:ImportProfileFromValidatedPayload({ damageMeter = { native = {} } })
    end)
    local emptiedWindows = emptied.profile.damageMeter.native.windows
    check("S10: an empty imported section is filled whole, default window included",
        emptied.ok == true and type(emptiedWindows) == "table" and #emptiedWindows == 1
            and emptiedWindows ~= shipped.damageMeter.native.windows)
end)

-- P2 #4: Layout Mode skips disabled reminders, so enabling them on an already loaded runtime has to reconcile
-- the saved visibility afterwards. Real runtime, real settings feature, real Layout Mode (stub and hydrated).
for _, hydrated in ipairs({ false, true }) do
    withGlobals(function()
        local tag = hydrated and "hydrated" or "stub"
        local H = (dofile("tests/helpers/spell_reminders.lua"))({ deferRuntime = true })
        local ns, spellID = H.ns, 10060
        local key = "spellReminder:" .. spellID
        H.db.reminders[spellID] = { spellID = spellID, enabled = true }
        H.profile.layoutMode = { hiddenHandles = {} }
        local hidden = H.profile.layoutMode.hiddenHandles
        _G.hooksecurefunc = function() end
        _G.BonusRollFrame = nil
        _G.C_Timer.After = function() end
        _G.wipe = function(t) for k in pairs(t) do t[k] = nil end return t end
        ns.SafeCall = function(_, fn, ...) assert(type(fn) == "function"); return true, fn(...) end
        ns.SafeCallMethod = function(_, obj, method, ...) return true, obj[method](obj, ...) end
        ns.RunAfterFirstFrame = function() end
        ns.UIKit = { GetPixelSize = function() return 1 end }
        ns.QUI_LayoutMode = nil
        assert(loadfile("core/addon_manifest.lua"))("QUI", ns)
        assert(loadfile("modules/layout/layoutmode_stub.lua"))("QUI", ns)
        if hydrated then assert(loadfile("modules/layout/layoutmode.lua"))("QUI", ns) end
        local lm = ns.QUI_LayoutMode
        H.loggedIn = true
        H.LoadRuntime()

        local feature
        ns.Settings = {
            Registry = { RegisterFeature = function(_, def) feature = def end, GetFeature = function() end },
            Schema = { Feature = function(def) return def end, Section = function(def) return def end },
        }
        ns.QUI_Options = {}
        _G.QUI.GUI = {}
        local loads = 0
        ns.AddonLoader = {
            IsModuleAddonEnabled = function() return true end,
            EnsureLoaded = function() loads = loads + 1; return true end,
        }
        assert(loadfile("QUI_Reminders/spell_reminders/settings/spell_reminders.lua"))("QUI_Options", ns)

        local host = assert(H.R.hosts[spellID], "precondition R21: real reminder host")
        local config = H.R.Get(spellID)
        local function start(wasHidden)
            H.db.enabled, config.enabled = true, true
            hidden[key] = wasHidden or nil
            H.R.Refresh()
            lm:EnforceGameplayVisibility(true)
            assert(host:IsShown() == not wasHidden and (lm._gameplayHidden[key] == true) == wasHidden,
                "precondition R21: reminder visibility matches the saved state")
        end
        -- Each way to turn it off and on again; the saved visibility flips while it is off.
        local module = feature.moduleEntry
        local toggles = {
            setEnabled = { off = function() module.setEnabled(false) end, on = function() module.setEnabled(true) end },
            apply = {
                off = function() H.db.enabled = false; feature.apply() end,
                on = function() H.db.enabled = true; feature.apply() end,
            },
            reminderCheckbox = {
                off = function() config.enabled = false; ns.SpellReminderOptions.Refresh() end,
                on = function() config.enabled = true; ns.SpellReminderOptions.Refresh() end,
            },
        }
        local failed = {}
        for name, toggle in pairs(toggles) do
            for _, wasHidden in ipairs({ false, true }) do
                start(wasHidden)
                toggle.off()
                hidden[key] = (not wasHidden) or nil
                lm:EnforceGameplayVisibility(true) -- what a profile import or Layout Mode does meanwhile
                toggle.on()
                if host:IsShown() ~= wasHidden or (lm._gameplayHidden[key] == true) == wasHidden then
                    failed[#failed + 1] = name .. (wasHidden and ":unhide" or ":hide")
                end
                -- And with the saved state unchanged, a toggle must not reveal or hide anything.
                start(wasHidden)
                toggle.off()
                toggle.on()
                if host:IsShown() == wasHidden then
                    failed[#failed + 1] = name .. (wasHidden and ":staysHidden" or ":staysShown")
                end
            end
        end
        -- A reminder that arrives while the module is off gets its frame from the refresh itself.
        start(false)
        module.setEnabled(false)
        H.db.reminders[29166] = { spellID = 29166, enabled = true }
        hidden["spellReminder:29166"] = true
        module.setEnabled(true)
        if H.R.hosts[29166]:IsShown() or not host:IsShown() then failed[#failed + 1] = "newReminder" end
        check("S10 (" .. tag .. "): enabling Spell Reminders on a loaded runtime applies saved visibility both ways (Astra R21 P2 #4)",
            #failed == 0 and loads == 0, table.concat(failed, " ") .. " loads=" .. loads)
    end)
end

-- =========================================================================
-- Suite 11: Astra R22 regressions on real modules
-- =========================================================================

-- Fixture: real profile_io, loader, manifest, registry, shipped defaults and every file in the QUI_Reminders TOC.
local shippedNS = { L = setmetatable({}, { __index = function(_, k) return k end }) }
assert(loadfile("core/defaults.lua"))("QUI", shippedNS)
local shipped = shippedNS.defaults.profile

local function withRemindersAddon(startProfile, body)
    local SPELL = 10060
    withGlobals(function()
        local H = (dofile("tests/helpers/spell_reminders.lua"))({ deferRuntime = true })
        local ns, profile = H.ns, startProfile
        local methods = getmetatable(UIParent).__index
        for _, method in ipairs({ "SetWordWrap", "SetJustifyV", "SetBackdrop" }) do methods[method] = function() end end
        function methods:GetAlpha() return self.alpha or 1 end
        local createFrame = _G.CreateFrame
        _G.CreateFrame = function(kind, name, parent)
            local frame = createFrame(kind, name, parent)
            if name then _G[name] = frame end
            return frame
        end
        _G.QUI_ApplyFrameAnchor = function() end
        H.loggedIn = true
        local core = { _ns = ns, db = {
            profile = profile, profiles = { Default = profile }, defaults = { profile = shipped },
            GetCurrentProfile = function() return "Default" end,
        } }
        local env = { H = H, ns = ns, core = core, profile = profile, loaded = {}, errors = {}, loads = 0, timers = {} }
        local helpers = loadRealHelpers()
        for k, v in pairs(helpers) do
            if ns.Helpers[k] == nil then ns.Helpers[k] = v end
        end
        ns.Helpers.GetCore = function() return core end
        ns.Helpers.GetModuleDB = function(key) return profile[key] end
        ns.Helpers.CreateDBGetter = function(key) return function() return profile[key] end end
        ns.Addon = core
        ns.SafeCall = function(_, fn, ...) return pcall(fn, ...) end
        ns.SafeCallMethod = function(_, obj, method, ...) return pcall(obj[method], obj, ...) end
        ns.RunAfterFirstFrame = function() end
        ns.Settings = { Pins = {
            ProfileFeatureCategories = {
                groupFrames = { topLevelKeys = {}, frameAnchorKeys = {} },
                auraDisplays = { topLevelKeys = {}, frameAnchorKeys = {} },
            },
            SyncProfileFeatureSources = function() end,
            CopyProfileFeatureAnchors = function() end,
            HandleSelectiveImport = function() end,
            HandleFullImportSnapshot = function() end,
        } }
        _G.QUI = core
        _G.C_Timer.After = function(_, fn) env.timers[#env.timers + 1] = fn end
        _G.SlashCmdList = {}
        _G.print = function(line)
            line = tostring(line)
            if line:find("refresh error", 1, true) then env.errors[#env.errors + 1] = line end
        end
        assert(loadfile("core/registry.lua"))("QUI", ns)
        assert(loadfile("core/addon_manifest.lua"))("QUI", ns)
        _G.C_AddOns = {
            IsAddOnLoaded = function(f) return env.loaded[f] == true end,
            DoesAddOnExist = function() return true end,
            GetAddOnEnableState = function() return 2 end,
            LoadAddOn = function(folder)
                env.loaded[folder] = true
                if folder ~= "QUI_Reminders" then return true end
                env.loads = env.loads + 1
                local addonNS = {}
                for _, file in ipairs((parseTocLua("QUI_Reminders/QUI_Reminders.toc"))) do
                    -- Like the client: an error ends that file, and the next one still runs.
                    local ok, err = pcall(assert(loadfile("QUI_Reminders/" .. file)), folder, addonNS)
                    if not ok then env.errors[#env.errors + 1] = file .. ": " .. tostring(err) end
                end
                return true
            end,
        }
        assert(loadfile("core/addon_loader.lua"))("QUI", ns)
        assert(loadfile("core/profile_io.lua"))("QUI", ns)
        function env.import(payload)
            local ok, err = core:ImportProfileFromValidatedPayload(payload)
            assert(ok, err)
        end
        function env.select(payload, categories)
            local ok, err = core:ImportProfileSelectionFromValidatedPayload(payload, categories)
            assert(ok, err)
        end
        -- The runtime is up, and a later import that carries a reminder really creates it.
        function env.creates()
            local registered = ns.Registry._modules.spellReminders ~= nil and ns.Registry._modules.reminders ~= nil
            env.import({
                reminders = { enabled = true },
                spellReminders = { enabled = true, reminders = { [SPELL] = { spellID = SPELL, enabled = true } } },
            })
            local host = ns.SpellReminders and ns.SpellReminders.hosts[SPELL]
            return registered and host ~= nil and host:IsShown() == true
                and ns.QUI_LayoutMode.elements["spellReminder:" .. SPELL] ~= nil
        end
        function env.report() return ("loads=%d %s"):format(env.loads, table.concat(env.errors, " | ")) end
        body(env, profile)
    end)
end
local function sectionComplete(section, key)
    if type(section) ~= "table" then return false end
    for k in pairs(shipped[key]) do
        if section[k] == nil then return false end
    end
    return section ~= shipped[key]
end

-- P2 #1: one enabled section loads a shared addon, so the sections of its disabled siblings are indexed too.
do
    local SPELL = 10060
    local start, complete = withRemindersAddon, sectionComplete

    start({}, function(env, profile)
        env.import({ reminders = { enabled = true }, spellReminders = { enabled = false } })
        local spell = profile.spellReminders
        local seeded = spell.enabled == false and type(spell.reminders) == "table" and next(spell.reminders) == nil
            and spell.reminders ~= shipped.spellReminders.reminders and profile.reminders.enabled == true
        check("S11: importing Reminders beside a disabled partial Spell Reminders loads both runtimes without errors (Astra R22 P2 #1)",
            seeded and env.loads == 1 and #env.errors == 0, "seeded=" .. tostring(seeded) .. " " .. env.report())
        local created = env.creates()
        check("S11: a later valid import creates the spell reminder through the registry (Astra R22 P2 #1)",
            created and env.loads == 1 and #env.errors == 0, env.report())
        -- A reminder that goes and comes back reuses its frame, with or without Layout Mode there to track it.
        local spells, R = profile.spellReminders.reminders, env.ns.SpellReminders
        local config, host = spells[SPELL], R.hosts[SPELL]
        local errs = {}
        for _, layout in ipairs({ env.ns.QUI_LayoutMode, false }) do
            env.ns.QUI_LayoutMode = layout or nil
            for _, value in ipairs({ false, config }) do
                spells[SPELL] = value or nil
                local ok, err = pcall(R.Refresh)
                if not ok then errs[#errs + 1] = tostring(err) end
            end
            if R.hosts[SPELL] ~= host or not host:IsShown() then errs[#errs + 1] = "frame not reused" end
        end
        check("S11: a removed spell reminder comes back on its old frame without Layout Mode tracking", #errs == 0,
            table.concat(errs, " | "))
    end)

    start({}, function(env, profile)
        env.import({ reminders = { enabled = false, leadTime = 9 },
            spellReminders = { enabled = true, reminders = { [SPELL] = { spellID = SPELL, enabled = true } } } })
        check("S11: a disabled partial Reminders section is filled when Spell Reminders loads the addon, and stays disabled",
            profile.reminders.enabled == false and profile.reminders.leadTime == 9 and complete(profile.reminders, "reminders")
                and env.ns.SpellReminders.hosts[SPELL] ~= nil and env.loads == 1 and #env.errors == 0, env.report())
    end)

    start({}, function(env, profile)
        env.import({ reminders = { enabled = true } })
        check("S11: a sibling section the import leaves out is created from the shipped defaults, still disabled",
            complete(profile.spellReminders, "spellReminders") and profile.spellReminders.enabled == false
                and env.creates() and #env.errors == 0, env.report())
    end)

    start({}, function(env, profile)
        env.select({ reminders = { enabled = true }, spellReminders = { enabled = false } }, { "reminders", "trackersTimers" })
        check("S11: a selective import fills the disabled sibling section before the addon loads",
            profile.spellReminders.enabled == false and env.creates() and env.loads == 1 and #env.errors == 0, env.report())
    end)

    -- The addon stays loaded for the session, so its refresh also runs on imports that disable both sections.
    start({}, function(env, profile)
        env.import({ reminders = { enabled = true }, spellReminders = { enabled = true, reminders = {} } })
        env.import({ reminders = { enabled = false }, spellReminders = { enabled = false } })
        local off = profile.reminders.enabled == false and profile.spellReminders.enabled == false
            and complete(profile.reminders, "reminders") and complete(profile.spellReminders, "spellReminders")
        check("S11: a partial import that disables both sections refreshes the loaded addon without errors",
            off and #env.errors == 0 and env.creates() and env.loads == 1 and #env.errors == 0, env.report())
    end)

    -- Nothing loads the addon at import time, but turning one section on later does.
    start({}, function(env, profile)
        env.import({ reminders = { enabled = false }, spellReminders = { enabled = false } })
        local untouched = env.loads == 0 and profile.reminders.leadTime == nil and profile.spellReminders.reminders == nil
        profile.reminders.enabled = true
        local ok = env.ns.AddonLoader:EnsureLoaded("QUI_Reminders")
        check("S11: sections imported disabled are left alone until one is turned on, then filled before the addon loads",
            untouched and ok == true and profile.spellReminders.enabled == false and env.creates() and #env.errors == 0,
            "untouched=" .. tostring(untouched) .. " " .. env.report())
    end)

    -- In combat the load waits, while the settings pages can already show the imported sections.
    start({}, function(env, profile)
        env.H.combat = true
        env.import({ reminders = { enabled = true }, spellReminders = { enabled = false } })
        local waiting = env.loads == 0 and complete(profile.reminders, "reminders")
            and complete(profile.spellReminders, "spellReminders") and profile.spellReminders.enabled == false
        env.H.combat = false
        env.H.emit("PLAYER_REGEN_ENABLED")
        laterFrames()
        while #env.timers > 0 do table.remove(env.timers, 1)() end
        check("S11: a combat import fills both sections at once and loads the addon cleanly after combat",
            waiting and env.loads == 1 and env.creates() and #env.errors == 0,
            "waiting=" .. tostring(waiting) .. " " .. env.report())
    end)

    -- Whichever section loads a deferred addon, every section it owns is complete by then and keeps its own switch.
    start({}, function(env, profile)
        local bad, cases = {}, 0
        for _, entry in ipairs(env.ns.AddonManifest) do
            local flags = entry.class == "lod" and (entry.profileFlags or { entry.legacyFlag }) or {}
            for on = 1, #flags do
                local payload = {}
                for i, flag in ipairs(flags) do
                    local node = payload
                    for depth = 1, #flag - 1 do
                        node[flag[depth]] = node[flag[depth]] or {}
                        node = node[flag[depth]]
                    end
                    node[flag[#flag]] = i == on
                end
                local atLoad
                env.loaded = {}
                _G.C_AddOns.LoadAddOn = function(folder)
                    env.loaded[folder] = true
                    if folder == entry.folder then
                        atLoad = true
                        for i, flag in ipairs(flags) do
                            local node = profile
                            for depth = 1, #flag do node = node and node[flag[depth]] end
                            if node ~= (i == on) or not complete(profile[flag[1]], flag[1]) then atLoad = false end
                        end
                    end
                    return true
                end
                env.import(payload)
                cases = cases + 1
                if atLoad ~= true then bad[#bad + 1] = entry.folder .. ":" .. flags[on][1] .. "=" .. tostring(atLoad) end
            end
        end
        check("S11: every section of every profile-gated LoD addon is complete before that addon loads",
            #bad == 0 and cases == 4, cases .. " cases " .. table.concat(bad, " "))
    end)
end

-- Fixture: real Spell Reminders runtime and settings feature, loader and Layout Mode, with one reminder's saved hide.
-- Call it inside withGlobals.
local function reminderSession(mode, hide)
    local SPELL, OTHER = 10060, 29166
    local KEY = "spellReminder:" .. SPELL
    local H = (dofile("tests/helpers/spell_reminders.lua"))({ deferRuntime = true })
    local ns = H.ns
    local methods = getmetatable(UIParent).__index
    local createFontString = methods.CreateFontString
    function methods:CreateFontString(_, _, template)
        local text = createFontString(self)
        if template then text:SetFont("font", 12, "") end
        return text
    end
    function methods:GetFont() return self.font, self.fontSize, self.fontFlags end
    function methods:GetParent() return self.parent end
    function methods:SetParent(parent) self.parent = parent end
    function methods:GetFrameStrata() return "MEDIUM" end
    function methods:SetFrameLevel(level) self.level = level end
    function methods:SetMovable(value) self.movable = value end
    function methods:IsMovable() return self.movable == true end
    function methods:IsMouseOver() return false end
    function methods:EnableMouse(value) self.mouse = value end
    function methods:EnableKeyboard() end
    function methods:SetPropagateKeyboardInput() end
    function methods:UnregisterAllEvents() self.events = {} end
    function methods:IsVisible() return self.shown end
    function methods:GetSize() return self.width, self.height end
    function methods:GetLeft() return 0 end
    methods.GetBottom = methods.GetLeft
    function methods:GetRight() return self.width end
    function methods:GetTop() return self.height end
    function methods:GetAlpha() return self.alpha or 1 end
    function methods:GetScale() return 1 end

    H.db.enabled = false
    H.db.reminders[SPELL] = { spellID = SPELL, enabled = true }
    H.db.reminders[OTHER] = { spellID = OTHER, enabled = true }
    H.profile.reminders = { enabled = false }
    H.profile.layoutMode = { hiddenHandles = { [KEY] = hide or nil } }
    local s = { H = H, ns = ns, hidden = H.profile.layoutMode.hiddenHandles }
    local timers = {}
    _G.C_Timer.After = function(_, fn) timers[#timers + 1] = fn end
    function s.flush() while #timers > 0 do table.remove(timers, 1)() end end
    _G.hooksecurefunc = function() end
    _G.SlashCmdList = {}
    -- Only the reminders have frames here; earlier suites leave stand-ins for Blizzard's.
    for _, name in ipairs({ "BonusRollFrame", "ObjectiveTrackerFrame", "QUI_ObjectiveTrackerHolder",
        "UIWidgetTopCenterContainerFrame", "UIWidgetBelowMinimapContainerFrame", "ExtraActionBarFrame",
        "ZoneAbilityFrame", "DurabilityFrame" }) do _G[name] = nil end
    _G.GameTooltip = setmetatable({}, { __index = function() return function() end end })
    _G.LibStub = function() return nil end
    _G.wipe = function(t) for k in pairs(t) do t[k] = nil end return t end
    ns.SafeCall = function(_, fn, ...) return pcall(fn, ...) end
    ns.SafeCallMethod = function(_, obj, method, ...) return pcall(obj[method], obj, ...) end
    ns.RunAfterFirstFrame = function() end
    ns.UIKit = { GetPixelSize = function() return 1 end, CreateIconButton = function() return UIParent end }
    ns.Helpers.SafeToNumber = function(value, fallback) return type(value) == "number" and value or fallback end
    ns.Settings = {
        Registry = { RegisterFeature = function(_, def) s.feature = def end, GetFeature = function() end,
            UnregisterLookupKey = function() end },
        Schema = { Feature = function(def) return def end, Section = function(def) return def end },
    }
    ns.QUI_Options = {}
    ns.QUI_LayoutMode = nil
    _G.QUI = { GUI = {}, _ns = ns, db = { profile = H.profile } }
    _G.C_AddOns = {
        IsAddOnLoaded = function(f) return f == "QUI_Reminders" and H.R ~= nil end,
        DoesAddOnExist = function() return true end,
        GetAddOnEnableState = function() return 2 end,
        LoadAddOn = function(f) if f == "QUI_Reminders" then H.LoadRuntime() end return true end,
    }
    assert(loadfile("core/addon_manifest.lua"))("QUI", ns)
    assert(loadfile("core/addon_loader.lua"))("QUI", ns)
    assert(loadfile("modules/layout/layoutmode_stub.lua"))("QUI", ns)
    H.loggedIn = true
    function s.hydrate()
        assert(loadfile("modules/layout/layoutmode.lua"))("QUI", ns)
        assert(ns.QUI_LayoutMode == s.lm and not s.lm._isStub, "precondition R22: Layout Mode hydrated in place")
        ns.QUI_LayoutMode._firstOpenDone = true
    end
    s.lm = ns.QUI_LayoutMode
    if mode == "hydrated" then s.hydrate() end
    assert(loadfile("QUI_Reminders/spell_reminders/settings/spell_reminders.lua"))("QUI_Options", ns)
    return s
end

-- P2 #2: under aura restrictions a Spell Reminder gets its frame, and registers it, only after the visibility
-- passes have run. Registration itself has to apply the saved hide. Real runtime, settings feature, loader-driven
-- load, world-entry pass and Layout Mode: stub, hydrated before the load, and hydrated while registration waits.
for _, mode in ipairs({ "stub", "hydrated", "hydrated late" }) do
    withGlobals(function()
        local SPELL, OTHER = 10060, 29166
        local KEY, OTHER_KEY = "spellReminder:" .. SPELL, "spellReminder:" .. OTHER

        local function session(hide) return reminderSession(mode, hide) end

        local failed = {}
        local function expect(s, step, hiddenNow)
            local host, other = s.H.R.hosts[SPELL], s.H.R.hosts[OTHER]
            if not host or not other or host:IsShown() == hiddenNow or not other:IsShown()
                or (s.lm._gameplayHidden[KEY] == true) ~= hiddenNow or s.lm._gameplayHidden[OTHER_KEY] then
                failed[#failed + 1] = step .. (hiddenNow and ":hidden" or ":shown")
            end
        end

        for _, hide in ipairs({ true, false }) do
            for _, lift in ipairs({ "ADDON_RESTRICTION_STATE_CHANGED", "SPELLS_CHANGED", "PLAYER_REGEN_ENABLED" }) do
                local s = session(hide)
                local H = s.H
                H.secretAuras = true
                s.feature.moduleEntry.setEnabled(true)
                assert(H.R and H.R.pending and next(H.R.hosts) == nil, "precondition R22: loaded, no frame while restricted")
                H.emit("PLAYER_ENTERING_WORLD")
                s.flush() -- the three-second world-entry visibility pass
                assert(H.R.pending and next(H.R.hosts) == nil and next(s.lm._gameplayHidden) == nil,
                    "precondition R22: the world-entry pass finds nothing to hide")
                if mode == "hydrated late" then s.hydrate() end
                H.combat = lift == "PLAYER_REGEN_ENABLED"
                H.secretAuras = H.combat
                if H.combat then
                    H.emit("PLAYER_REGEN_DISABLED")
                    H.emit("ADDON_RESTRICTION_STATE_CHANGED")
                    assert(next(H.R.hosts) == nil, "precondition R22: still restricted in combat")
                    H.combat, H.secretAuras = false, false
                end
                H.emit(lift)
                expect(s, lift, hide)
                H.R.Update()
                H.R.Refresh()
                expect(s, "refresh", hide)
                -- A refresh leaves the current hide alone, also one Layout Mode has not recorded yet.
                if not hide then
                    local mover, host = s.lm._elements[KEY], H.R.hosts[SPELL]
                    mover.setGameplayHidden(true)
                    H.R.Refresh()
                    if host:IsShown() then failed[#failed + 1] = "refreshRevealed" end
                    mover.setGameplayHidden(false)
                end
                H.emit("PLAYER_ENTERING_WORLD")
                s.flush()
                expect(s, "nextWorldEntry", hide)

                -- Both directions still follow the saved state afterwards.
                s.hidden[KEY] = (not hide) or nil
                s.lm:EnforceGameplayVisibility(true)
                expect(s, "flip", not hide)
                s.hidden[KEY] = hide or nil
                s.lm:EnforceGameplayVisibility()
                expect(s, "flipBack", hide)
                s.feature.moduleEntry.setEnabled(false)
                s.feature.moduleEntry.setEnabled(true)
                expect(s, "toggle", hide)

                -- Its frame is reused when a later profile has the reminder again, and follows that profile.
                local config = H.db.reminders[SPELL]
                for _, saved in ipairs({ true, false }) do
                    s.hidden[KEY] = true
                    s.lm:EnforceGameplayVisibility(true)
                    H.db.reminders[SPELL], s.hidden[KEY] = nil, nil
                    H.R.Refresh()
                    s.lm:EnforceGameplayVisibility(true)
                    H.db.reminders[SPELL], s.hidden[KEY] = config, saved or nil
                    H.R.Refresh()
                    s.lm:EnforceGameplayVisibility(true)
                    expect(s, "otherProfile", saved)
                end
                s.hidden[KEY] = true
                s.lm:EnforceGameplayVisibility(true)
                H.db.reminders[SPELL] = nil
                H.R.Refresh()
                H.db.reminders[SPELL] = config
                H.R.Refresh()
                expect(s, "addedBack", true)
                s.hidden[KEY] = hide or nil
                s.lm:EnforceGameplayVisibility(true)
                expect(s, "restored", hide)

                if mode ~= "stub" then
                    s.lm:Open()
                    s.flush()
                    assert(s.lm.isActive and s.lm._handles[KEY], "precondition R22: Layout Mode opened with a handle")
                    -- A mover registered while Layout Mode is open is an editing handle, not gameplay.
                    if H.R.hosts[SPELL]:IsShown() == hide or s.lm._handles[KEY]:IsShown() == hide then
                        failed[#failed + 1] = "open"
                    end
                    s.lm:Close(true)
                    s.flush()
                    expect(s, "close", hide)
                end
            end
        end
        check("S11 (" .. mode .. "): a Spell Reminder registered after restrictions lift keeps its saved visibility (Astra R22 P2 #2)",
            #failed == 0, table.concat(failed, " "))

        -- The registration contract itself: the same answer from the stub and from the full module.
        local s = session(false)
        if mode == "hydrated late" then s.hydrate() end
        local lm, H = s.lm, s.H
        local function register(key, fields, hide)
            s.hidden[key] = hide
            local def = { key = key, label = key, order = 1, calls = {} }
            for k, v in pairs(fields) do def[k] = v end
            local result = fields.setGameplayHidden
            if result ~= nil then
                def.setGameplayHidden = function(value) def.calls[#def.calls + 1] = value; return result end
            end
            local ok = pcall(lm.RegisterElement, lm, def)
            assert(ok and lm._elements[key] == def, "registration must succeed: " .. key)
            return def
        end
        local function outcome(def) return #def.calls .. ":" .. tostring(def.calls[1]) .. ":" .. tostring(lm._gameplayHidden[def.key]) end
        local got = {
            hidden = outcome(register("hidden", { setGameplayHidden = true }, true)),
            shown = outcome(register("shown", { setGameplayHidden = true }, nil)),
            explicitShown = outcome(register("explicitShown", { setGameplayHidden = true }, false)),
            again = outcome(register("hidden", { setGameplayHidden = true }, true)),
            refused = outcome(register("refused", { setGameplayHidden = false }, true)),
            noHandle = outcome(register("noHandle", { setGameplayHidden = true, noHandle = true }, true)),
            disabled = outcome(register("disabled", { setGameplayHidden = true, isEnabled = function() return false end }, true)),
            throwing = outcome(register("throwing", { setGameplayHidden = true, isEnabled = function() error("early") end }, true)),
        }
        lm:UnregisterElement("throwing")
        -- Without a saved hide, registering must not ask a module that may still be starting up.
        local asked = 0
        local function ask() asked = asked + 1; return true end
        register("unasked", { setGameplayHidden = true, isEnabled = ask }, nil)
        register("unaskedShown", { setGameplayHidden = true, isEnabled = ask }, false)
        got.asked = tostring(asked)
        local getCore = s.ns.Helpers.GetCore
        s.ns.Helpers.GetCore = function() return nil end -- no profile yet
        got.noProfile = outcome(register("noProfile", { setGameplayHidden = true }, true))
        s.ns.Helpers.GetCore = getCore
        local want = { hidden = "1:true:true", shown = "0:nil:nil", explicitShown = "0:nil:nil", again = "0:nil:true",
            refused = "1:true:nil", noHandle = "0:nil:nil", disabled = "0:nil:nil", throwing = "0:nil:nil",
            asked = "0", noProfile = "0:nil:nil" }
        local wrong = {}
        for name, value in pairs(want) do
            if got[name] ~= value then wrong[#wrong + 1] = name .. "=" .. got[name] end
        end
        local plain = CreateFrame("Frame", nil, UIParent)
        plain:SetAlpha(1)
        plain:EnableMouse(true)
        register("plain", { getFrame = function() return plain end }, true)
        if plain.alpha ~= 0 or plain.mouse ~= false or not lm._gameplayHidden.plain then wrong[#wrong + 1] = "plain" end
        register("unbuilt", { getFrame = function() end }, true)
        if lm._gameplayHidden.unbuilt then wrong[#wrong + 1] = "unbuilt" end

        -- Combat: nothing is touched until it ends.
        H.combat = true
        local fighting = register("fighting", { setGameplayHidden = true }, true)
        if outcome(fighting) ~= "0:nil:nil" then wrong[#wrong + 1] = "combat" end
        H.combat = false
        H.emit("PLAYER_REGEN_ENABLED")
        if outcome(fighting) ~= "1:true:true" then wrong[#wrong + 1] = "afterCombat=" .. outcome(fighting) end

        -- While Layout Mode is open the element is being edited; closing applies the hide.
        if mode ~= "stub" then
            lm:Open()
            s.flush()
            assert(lm.isActive, "precondition R22: Layout Mode opened")
            local editing = register("editing", { setGameplayHidden = true, getFrame = function() return plain end }, true)
            if outcome(editing) ~= "0:nil:nil" then wrong[#wrong + 1] = "editing=" .. outcome(editing) end
            lm:Close(true)
            s.flush()
            if outcome(editing) ~= "1:true:true" then wrong[#wrong + 1] = "afterClose=" .. outcome(editing) end
        end
        check("S11 (" .. mode .. "): registering an element applies its saved hide once, out of combat, when it is enabled (Astra R22 P2 #2)",
            #wrong == 0, table.concat(wrong, " "))

        -- Loaded without the stub, the full module leaves the hide to its next pass, as it always has.
        if mode == "hydrated" then
            s.ns.QUI_LayoutMode = nil
            assert(loadfile("modules/layout/layoutmode.lua"))("QUI", s.ns)
            lm = s.ns.QUI_LayoutMode
            local preloaded = register("preloaded", { setGameplayHidden = true }, true)
            local atOnce = outcome(preloaded)
            lm:EnforceGameplayVisibility()
            check("S11: Layout Mode loaded without the stub applies saved hides in its visibility pass",
                atOnce == "0:nil:nil" and outcome(preloaded) == "1:true:true", atOnce .. " " .. outcome(preloaded))
        end
    end)
end

-- =========================================================================
-- Suite 12: Astra R23 / Opus R23 regressions on real modules
-- =========================================================================

-- P2 #1: profile A hides a reminder, B does not have it, C has it again and shows it. When C's reminder registers
-- after the visibility passes, registration itself has to lift the hide A left on the reused frame.
-- Real AceDB switches, QUICore:OnProfileChanged, registry, loader, runtime and Layout Mode.
for _, mode in ipairs({ "stub", "hydrated", "hydrated late" }) do
    withGlobals(function()
        local SPELL = 10060
        local KEY = "spellReminder:" .. SPELL

        local function profileSession()
            local s = reminderSession(mode, false)
            local H, ns = s.H, s.ns
            local function reminders(hidden)
                return {
                    spellReminders = { enabled = true, reminders = { [SPELL] = { spellID = SPELL, enabled = true } } },
                    layoutMode = hidden and { hiddenHandles = { [KEY] = true } } or nil,
                }
            end

            _G.LibStub = nil
            _G.securecallfunction = function(fn, ...) return fn(...) end
            _G.UnitFactionGroup = function() return "Alliance" end
            _G.UnitRace = function() return "Human", "Human" end
            _G.UnitNameUnmodified = function() return "Priest" end
            _G.GetRealmName = function() return "Realm" end
            _G.GetLocale = function() return "enUS" end
            _G.GetCurrentRegion = function() return 1 end
            _G.GetCurrentRegionName = function() return "US" end
            _G.RegionalUniqueNamesEnabled = nil
            _G.strlenutf8, _G.strmatch = string.len, string.match
            dofile("libs/LibStub/LibStub.lua")
            dofile("libs/CallbackHandler-1.0/CallbackHandler-1.0.lua")
            dofile("libs/AceDB-3.0/AceDB-3.0.lua")
            local db = LibStub("AceDB-3.0"):New({ profiles = {
                Start = {},
                A = reminders(true),
                B = { spellReminders = { enabled = true } },
                C = reminders(false),
            } }, { profile = shipped }, "Start")
            _G.LibStub = function() return nil end

            local core = { _ns = ns, db = db, ShowProfileChangeNotification = function() end }
            for k, v in pairs(loadRealHelpers()) do
                if ns.Helpers[k] == nil then ns.Helpers[k] = v end
            end
            ns.Helpers.GetCore = function() return core end
            ns.Helpers.GetModuleDB = function(key) return db.profile[key] end
            ns.Addon = core
            _G.QUI.db = db
            _G.print = function() end
            _G.GetScreenWidth, _G.GetScreenHeight = function() return 1920 end, function() return 1080 end
            _G.C_ChallengeMode = { IsChallengeModeActive = function() return s.keystone == true end }
            assert(loadfile("core/registry.lua"))("QUI", ns)

            local src = readAll("core/main.lua")
            local from = assert(src:find("local function IsInChallengeModeContext()", 1, true))
            local to = assert(src:find("\nfunction QUICore:ShowProfileChangeNotification", from, true))
            local chunk = assert(loadstring(src:sub(from, to - 1), "@core/main.lua"))
            setfenv(chunk, setmetatable({ QUICore = core, ns = ns, RepositionFramesAfterScale = function() end },
                { __index = _G }))()
            db.RegisterCallback(core, "OnProfileChanged", "OnProfileChanged")

            -- Restrictions as the client reports them: combat, or aura secrecy alone.
            function s.restrict(kind)
                H.combat, H.secretAuras = kind == "combat", true
                if H.combat then H.emit("PLAYER_REGEN_DISABLED") end
                H.emit("ADDON_RESTRICTION_STATE_CHANGED")
            end
            function s.lift()
                local wasCombat = H.combat
                H.combat, H.secretAuras = false, false
                H.emit(wasCombat and "PLAYER_REGEN_ENABLED" or "ADDON_RESTRICTION_STATE_CHANGED")
            end
            function s.switch(name)
                db:SetProfile(name)
                assert(db:GetCurrentProfile() == name, "precondition R23: AceDB switched")
                s.flush()
            end
            -- Visible means the ready icon can be seen: frame and icon shown, and nothing tracks a hide.
            function s.visible()
                local host = H.R.hosts[SPELL]
                return host ~= nil and host:IsShown() and host.icon:IsShown() and not host.gameplayHidden
                    and s.lm._gameplayHidden[KEY] == nil
            end
            function s.hiddenNow()
                local host = H.R.hosts[SPELL]
                return host ~= nil and not host:IsShown() and s.lm._gameplayHidden[KEY] == true
            end
            return s
        end

        local failed, cases = {}, 0
        local function expect(cond, step)
            if not cond then failed[#failed + 1] = step end
        end
        for _, liftA in ipairs({ "auras", "combat" }) do
            for _, inB in ipairs({ "free", "auras", "combat" }) do
                for _, liftC in ipairs({ "auras", "combat" }) do
                    cases = cases + 1
                    local name = liftA .. ">" .. inB .. ">" .. liftC
                    local s = profileSession()
                    local H = s.H
                    s.restrict("auras") -- the module loads out of combat, with auras already secret
                    s.switch("A")
                    assert(H.R and H.R.pending and not H.R.hosts[SPELL], "precondition R23: A registers later")
                    if liftA == "combat" then s.restrict("combat") end
                    s.lift()
                    expect(s.hiddenNow(), name .. ":A")
                    local frame = H.R.hosts[SPELL]

                    if inB ~= "free" then s.restrict(inB) end
                    s.switch("B")
                    if inB ~= "free" then s.lift() end
                    assert(H.R.parked[SPELL] == frame and not H.R.hosts[SPELL] and not s.lm._elements[KEY],
                        "precondition R23: B parked the frame")
                    if mode == "hydrated late" and not s.hydrated then s.hydrated = true; s.hydrate() end

                    s.restrict(liftC)
                    s.switch("C")
                    assert(H.R.pending and not H.R.hosts[SPELL], "precondition R23: C registers after every pass")
                    s.lift()
                    expect(H.R.hosts[SPELL] == frame and s.visible(), name .. ":C")

                    -- And back: the same frame follows each profile it returns to.
                    s.switch("A")
                    expect(s.hiddenNow(), name .. ":A2")
                    s.switch("C")
                    expect(s.visible(), name .. ":C2")
                end
            end
        end
        check("S12 (" .. mode .. "): a reminder hidden in profile A and missing in B is visible again in C when it registers late (Astra R23 P2 #1)",
            cases == 12 and #failed == 0, cases .. " cases " .. table.concat(failed, " "))

        -- A keystone parks QUICore's profile change and with it every visibility pass, while AceDB has switched.
        local s = profileSession()
        s.switch("A")
        local wasHidden = s.hiddenNow()
        if mode == "hydrated late" then s.hydrate() end
        s.keystone = true
        s.switch("B")
        s.H.emit("SPELLS_CHANGED")
        local parked = s.H.R.parked[SPELL] ~= nil
        s.switch("C")
        s.H.emit("SPELLS_CHANGED")
        local inKey = s.visible()
        s.keystone = false
        s.H.emit("PLAYER_ENTERING_WORLD")
        s.flush()
        check("S12 (" .. mode .. "): the same reminder is visible at once when a keystone holds back the visibility passes",
            wasHidden and parked and inKey and s.visible(),
            ("hidden=%s parked=%s inKey=%s after=%s"):format(tostring(wasHidden), tostring(parked), tostring(inKey), tostring(s.visible())))

        -- The registration contract for a hide that is tracked but no longer saved.
        s = reminderSession(mode, false)
        if mode == "hydrated late" then s.hydrate() end
        local lm, H, wrong = s.lm, s.H, {}
        local function register(key, fields, hide)
            s.hidden[key] = hide
            local def = { key = key, label = key, order = 1, calls = {} }
            function def.setGameplayHidden(value) def.calls[#def.calls + 1] = value; return fields.result ~= false end
            def.isEnabled, def.noHandle, def.getFrame = fields.isEnabled, fields.noHandle, fields.getFrame
            if fields.getFrame then def.setGameplayHidden = nil end
            lm:RegisterElement(def)
            return def
        end
        local function again(key, fields)
            register(key, {}, true)
            assert(lm._gameplayHidden[key] == true, "precondition R23: hide tracked for " .. key)
            lm:UnregisterElement(key)
            return register(key, fields, nil)
        end
        local function outcome(def) return #def.calls .. ":" .. tostring(def.calls[1]) .. ":" .. tostring(lm._gameplayHidden[def.key]) end
        local function want(name, got, wanted)
            if got ~= wanted then wrong[#wrong + 1] = name .. "=" .. tostring(got) end
        end
        want("lifted", outcome(again("lifted", {})), "1:false:nil")
        want("refused", outcome(again("refused", { result = false })), "1:false:true")
        want("disabled", outcome(again("disabled", { isEnabled = function() return false end })), "0:nil:true")
        want("noHandle", outcome(again("noHandle", { noHandle = true })), "0:nil:true")
        want("throwing", outcome(again("throwing", { isEnabled = function() error("early") end })), "0:nil:true")
        lm:UnregisterElement("throwing")
        local plain = CreateFrame("Frame", nil, UIParent)
        plain:SetAlpha(0)
        plain:EnableMouse(false)
        again("plain", { getFrame = function() return plain end })
        want("plain", ("%s:%s:%s"):format(tostring(plain.alpha), tostring(plain.mouse), tostring(lm._gameplayHidden.plain)), "1:true:nil")

        -- In combat the frame is left alone until it ends.
        register("fighting", {}, true)
        lm:UnregisterElement("fighting")
        H.combat = true
        local fighting = register("fighting", {}, nil)
        want("combat", outcome(fighting), "0:nil:true")
        H.combat = false
        H.emit("PLAYER_REGEN_ENABLED")
        want("afterCombat", outcome(fighting), "1:false:nil")

        -- While Layout Mode is open it is an editing handle; closing lifts the hide.
        if mode ~= "stub" then
            register("editing", {}, true)
            lm:UnregisterElement("editing")
            lm:Open()
            s.flush()
            assert(lm.isActive, "precondition R23: Layout Mode opened")
            local editing = register("editing", {}, nil)
            want("editing", outcome(editing), "0:nil:true")
            lm:Close(true)
            s.flush()
            want("afterClose", outcome(editing), "1:false:nil")
        end
        check("S12 (" .. mode .. "): registering an element lifts a tracked hide that is no longer saved, once, out of combat (Astra R23 P2 #1)",
            #wrong == 0, table.concat(wrong, " "))
    end)
end

-- P2 #2: an import that carries only a disabled Reminders section leaves the other section out, and nothing loads the
-- addon to fill it. The first click on Enable has to stick anyway.
do
    local SPELL = 17 -- no preset: those start with the ready icon off
    -- Adds the real settings files; form widgets only record what they are bound to.
    local function withSettings(env)
        local ns = env.ns
        local features = {}
        env.labels, env.boxes = {}, {}
        ns.Settings.Registry = {
            RegisterFeature = function(_, def) features[def.id] = def end,
            GetFeature = function(_, id) return features[id] end,
            RegisterLookupKey = function() end, UnregisterLookupKey = function() end,
        }
        ns.Settings.Schema = { Feature = function(def) return def end, Section = function(def) return def end }
        ns.Settings.RenderAdapters = {}
        -- Any other frame method the pages call does nothing.
        setmetatable(getmetatable(UIParent).__index, { __index = function(_, key)
            return type(key) == "string" and key:find("^%u") and function() end or nil
        end })
        _G.LibStub = function() return nil end
        local function widget() return CreateFrame("Frame", nil, UIParent) end
        env.widget = widget
        local function layout()
            return { intro = function(text) env.labels[#env.labels + 1] = text end, headerAt = function() end,
                sectionAt = function() return { frame = widget(), AddRow = function() end } end,
                closeSection = function() end, placeCustom = function() end,
                getY = function() return -100 end, finish = function() return 100 end }
        end
        ns.QUI_SettingsLayoutShared = { MakeLayout = layout }
        ns.QUI_Options = {
            PADDING = 15,
            GetDB = function() return env.core.db.profile end,
            BuildSettingRow = widget, CreateAccentDotLabel = widget,
            GetSoundList = function() return {} end,
        }
        env.core.GUI = setmetatable({
            Colors = {}, TeardownFrameTree = function() end,
            CreateLabel = function(_, _, text) env.labels[#env.labels + 1] = text; return widget() end,
            CreateFormCheckbox = function(_, _, _, key, db, onChange)
                env.boxes[key] = env.boxes[key] or { db = db, onChange = onChange }
                return widget()
            end,
        }, { __index = function(_, key) return key:find("^Create") and widget or nil end })
        assert(loadfile("QUI_Reminders/spell_reminders/settings/spell_reminders.lua"))("QUI_Options", ns)
        assert(loadfile("QUI_Reminders/reminders/settings/reminders_content.lua"))("QUI_Options", ns)
        env.features = features
        -- Combat ends: the loader's queue and everything it scheduled run.
        function env.endCombat()
            env.H.combat = false
            env.H.emit("PLAYER_REGEN_ENABLED")
            laterFrames()
            while #env.timers > 0 do table.remove(env.timers, 1)() end
        end
        -- What the Add Spell button does; only a running, enabled module shows it.
        function env.runs()
            local R = env.ns.SpellReminders
            if not R or not R.Add(SPELL) then return false end
            return R.Allowed(R.Get(SPELL)) == true and R.hosts[SPELL]:IsShown() == true and R.hosts[SPELL].icon:IsShown() == true
        end
        return features.spellRemindersPage.moduleEntry
    end
    local onlyReminders = { reminders = { enabled = false } }

    withRemindersAddon({}, function(env, profile)
        local module = withSettings(env)
        env.import(onlyReminders)
        assert(profile.spellReminders == nil and env.loads == 0 and module.isEnabled() == false, "precondition R23: section absent")
        local load, onAtLoad = _G.C_AddOns.LoadAddOn, nil
        _G.C_AddOns.LoadAddOn = function(folder) onAtLoad = module.isEnabled(); return load(folder) end
        module.setEnabled(true)
        local first = onAtLoad == true and env.loads == 1 and module.isEnabled() == true and profile.spellReminders.enabled == true
        check("S12: the first Enable click after an import without spellReminders loads and enables Spell Reminders (Astra R23 P2 #2)",
            first and env.runs() and profile.reminders.enabled == false and sectionComplete(profile.reminders, "reminders")
                and sectionComplete(profile.spellReminders, "spellReminders") and #env.errors == 0,
            "first=" .. tostring(first) .. " " .. env.report())
        module.setEnabled(false)
        check("S12: and the next click turns it off again", module.isEnabled() == false
            and env.ns.SpellReminders.hosts[SPELL].icon:IsShown() == false and #env.errors == 0, env.report())

        -- The runtime indexes the section as soon as it exists, so a new one is usable without a load to fill it.
        profile.spellReminders = nil
        local ok, err = pcall(module.setEnabled, true)
        check("S12: enabling with the runtime already loaded creates a usable section",
            ok and module.isEnabled() == true and env.runs() and env.loads == 1 and #env.errors == 0,
            tostring(err) .. " " .. env.report())
    end)

    withRemindersAddon({}, function(env, profile)
        local module = withSettings(env)
        env.import(onlyReminders)
        env.H.combat = true
        module.setEnabled(true)
        local waiting = env.loads == 0 and env.ns.SpellReminders == nil and module.isEnabled() == true
        env.endCombat()
        check("S12: the first Enable click in combat is kept and activates Spell Reminders when combat ends (Astra R23 P2 #2)",
            waiting and env.loads == 1 and profile.spellReminders.enabled == true and env.runs()
                and profile.reminders.enabled == false and #env.errors == 0,
            "waiting=" .. tostring(waiting) .. " " .. env.report())
    end)

    withRemindersAddon({}, function(env, profile)
        local module = withSettings(env)
        env.import(onlyReminders)
        module.setEnabled(false)
        local untouched = profile.spellReminders == nil and env.loads == 0
        env.H.combat = true
        module.setEnabled(true)
        module.setEnabled(false)
        env.endCombat()
        check("S12: turning it off writes no missing section, and a cancelled combat click loads nothing",
            untouched and env.loads == 0 and module.isEnabled() == false and #env.errors == 0,
            "untouched=" .. tostring(untouched) .. " " .. env.report())
    end)

    -- The same gap the other way round: the Defensive Reminders page used to stop at "not available".
    local onlySpells = { spellReminders = { enabled = false } }
    local function clickEnable(env)
        local box = env.boxes.enabled
        if not box or box.db ~= env.profile.reminders then return false end
        box.db.enabled = true
        box.onChange()
        return env.profile.reminders.enabled == true and env.ns.Reminders ~= nil
    end
    withRemindersAddon({}, function(env, profile)
        withSettings(env)
        env.import(onlySpells)
        assert(profile.reminders == nil and env.loads == 0, "precondition R23: section absent")
        env.ns.QUI_RemindersOptions.BuildRemindersContent(env.widget())
        check("S12: the Defensive Reminders page fills a section the import left out, so its first Enable click works",
            clickEnable(env) and env.loads == 1 and sectionComplete(profile.reminders, "reminders")
                and profile.spellReminders.enabled == false and #env.errors == 0, env.report())
    end)

    withRemindersAddon({}, function(env, profile)
        withSettings(env)
        env.import(onlySpells)
        local rebuilds = 0
        local function build()
            local page = env.widget()
            env.labels, env.boxes = {}, {}
            rawset(page, "_quiInvalidateSubPage", function(rebuild) rebuilds = rebuilds + 1; if rebuild then build() end end)
            env.ns.QUI_RemindersOptions.BuildRemindersContent(page)
            return page
        end
        env.H.combat = true
        local page = build()
        local notice = env.labels[1] == "Unavailable during combat." and #env.labels == 1
            and page._quiDoNotCache == true and page._quiCombatPendingSubPage == true
            and profile.reminders == nil and env.loads == 0
        env.endCombat()
        check("S12: opened in combat, that page says so and rebuilds with a working Enable switch when combat ends",
            notice and rebuilds == 1 and env.loads == 1 and clickEnable(env) and #env.errors == 0,
            ("notice=%s(%s) rebuilds=%d %s"):format(tostring(notice), tostring(env.labels[1]), rebuilds, env.report()))
    end)

    withRemindersAddon({}, function(env, profile)
        withSettings(env)
        env.import(onlySpells)
        _G.C_AddOns.GetAddOnEnableState = function() return 0 end
        env.ns.QUI_RemindersOptions.BuildRemindersContent(env.widget())
        check("S12: without the module addon, that page still reports the missing settings",
            env.labels[1] == "Reminders settings are not available. Please reload the UI." and env.loads == 0
                and profile.reminders == nil and #env.errors == 0, tostring(env.labels[1]) .. " " .. env.report())
    end)

    -- Opus R23: a manifest section without shipped defaults has nothing to seed, and must not stop the load.
    for _, case in ipairs({ { "reminders", "spellReminders" }, { "spellReminders", "reminders" } }) do
        local bare, filled = case[1], case[2]
        withRemindersAddon({ [filled] = { enabled = true } }, function(env, profile)
            local partial = {}
            for key, value in pairs(shipped) do partial[key] = value end
            partial[bare] = nil
            env.core.db.defaults.profile = partial
            -- Seeding is what is under test; the modules never run without their own defaults.
            _G.C_AddOns.LoadAddOn = function(folder) env.loaded[folder] = true; env.loads = env.loads + 1; return true end
            local loader, wrong = env.ns.AddonLoader, {}
            for _, how in ipairs({ "EnsureLoaded", "EnsureEligibleLODLoaded" }) do
                env.loaded, env.loads, profile[filled] = {}, 0, { enabled = true }
                local ok, err = pcall(loader[how], loader, "QUI_Reminders")
                if not ok or env.loaded.QUI_Reminders ~= true or profile[bare] ~= nil or not sectionComplete(profile[filled], filled) then
                    wrong[#wrong + 1] = how .. "=" .. tostring(err)
                end
            end
            check("S12: a load skips " .. bare .. " when it has no shipped defaults, and still fills " .. filled .. " (Opus R23)",
                #wrong == 0, table.concat(wrong, " "))
        end)
    end
end

if failures > 0 then
    io.stderr:write(("\nperf_03_lod_layoutmode_alts_test: %d FAILED (%d passed)\n"):format(failures, passed))
    os.exit(1)
end

print(("OK: perf_03_lod_layoutmode_alts_test (%d checks passed)"):format(passed))
