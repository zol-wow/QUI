-- tools/perf_tests/perf_13_groupframes_debuff_missing_test.lua
-- Run: /Users/zol/.local/bin/luajit tools/perf_tests/perf_13_groupframes_debuff_missing_test.lua
--
-- Comprehensive regression, Midnight 12.x secret-sentinel, and performance
-- verification suite for Performance Optimization #13:
--   1. QUI_GroupFrames/groupframes/groupframes_debuff_priority.lua
--   2. QUI_GroupFrames/groupframes/groupframes_missing_auras.lua
--
-- Loads both modules through tests/helpers/secret_sentinel.lua's AST-instrumented
-- loader (LoadInstrumented) so truthiness, ==/~=, and # on secret sentinels throw
-- identically to WoW Midnight 12.1.

local SecretSentinel = dofile("tests/helpers/secret_sentinel.lua")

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

local function readFile(path)
    local fh = assert(io.open(path, "rb"))
    local src = fh:read("*a")
    fh:close()
    return src
end

-- =============================================================================
-- Suite 1: Static Source Invariants (Zero bare pcall, inline Readable, no wipe)
-- =============================================================================
print("[1] Static Source Invariants")
do
    local dpSrc = readFile("QUI_GroupFrames/groupframes/groupframes_debuff_priority.lua")
    local maSrc = readFile("QUI_GroupFrames/groupframes/groupframes_missing_auras.lua")

    local dpPcalls = 0
    for _ in dpSrc:gmatch("%f[%w_]pcall%s*%(") do dpPcalls = dpPcalls + 1 end
    local maPcalls = 0
    for _ in maSrc:gmatch("%f[%w_]pcall%s*%(") do maPcalls = maPcalls + 1 end

    check("debuff_priority has 0 bare pcall sites", dpPcalls == 0, "got " .. dpPcalls)
    check("missing_auras has 0 bare pcall sites", maPcalls == 0, "got " .. maPcalls)
    check("debuff_priority uses native hasanysecretvalues + inline fallback (no H.HasSecretValue select loop)",
        not dpSrc:find("HasSecretValue(", 1, true) and dpSrc:find("hasanysecretvalues", 1, true) ~= nil)
    check("debuff_priority removed per-Assign wipe(plan.identity)",
        not dpSrc:find("wipe(plan.identity)", 1, true))
    check("debuff_priority caches static spell probes & memoizes filters per pass",
        dpSrc:find("spellSecrecyCache", 1, true) ~= nil
        and dpSrc:find("spellImportantCache", 1, true) ~= nil
        and dpSrc:find("spellPriorityCache", 1, true) ~= nil
        and dpSrc:find("filterCache", 1, true) ~= nil)
    check("missing_auras has diff-gate and compiled element/role caches",
        maSrc:find("compiledElementsLive", 1, true) ~= nil
        and maSrc:find("rolePlanLive", 1, true) ~= nil
        and maSrc:find("spellGen", 1, true) ~= nil)
end

-- =============================================================================
-- Install Secret Sentinel stub BEFORE loading instrumented modules
-- =============================================================================
local restoreSecretStub = SecretSentinel.InstallSecretStub()
local MakeSecret = SecretSentinel.MakeSecretSentinel

local inaccessibleTables = setmetatable({}, { __mode = "k" })

local function wipeTable(t)
    for k in pairs(t) do t[k] = nil end
    return t
end

-- =============================================================================
-- Build Instrumented Environment for Debuff Priority (Suites 2-5 & Bench 1)
-- =============================================================================
local dpEvents = {} -- [event] = { frame, ... }
local dpCounts = {
    secrecy = 0,
    important = 0,
    priority = 0,
    filterOut = 0,
    canAssist = 0,
    unitIsUnit = 0,
    dispatch = 0,
    release = 0,
    addPrivate = 0,
    removePrivate = 0,
}
local function resetDpCounts()
    for k in pairs(dpCounts) do dpCounts[k] = 0 end
end

local dpState = {
    aurasSecret = false,
    connected = true,
    assist = true,
    secrecyBySpell = {},
    defaultSecrecy = 0,
    importantBySpell = {},
    defaultImportant = false,
    priorityBySpell = {},
    defaultPriority = false,
    filterError = false,
    filterSecret = false,
    unitIsUnitSecret = false,
    unitIsUnitError = false,
    secrecyError = false,
    importantError = false,
    priorityError = false,
    privateAnchorSecret = false,
    anchors = {},
    nextAnchorID = 0,
    dispatchedByElem = {},
}

local function makeMockFrame(parent)
    local f = {
        parent = parent,
        shown = true,
        _scripts = {},
    }
    function f:RegisterEvent(ev)
        dpEvents[ev] = dpEvents[ev] or {}
        dpEvents[ev][#dpEvents[ev] + 1] = self
    end
    function f:SetScript(name, fn) self._scripts[name] = fn end
    function f:Hide() self.shown = false end
    function f:Show() self.shown = true end
    function f:IsShown() return self.shown end
    function f:ClearAllPoints() end
    function f:SetSize() end
    function f:SetPoint() end
    function f:SetFrameStrata() end
    return f
end

local function fireDpEvent(ev, ...)
    local list = dpEvents[ev]
    if not list then return end
    for i = 1, #list do
        local fn = list[i]._scripts.OnEvent
        if fn then fn(list[i], ev, ...) end
    end
end

local dpAuraLookup = {}

local function setDpAuras(list)
    wipeTable(dpAuraLookup)
    for i = 1, #list do
        local a = list[i]
        if type(a) == "table" and not _G.issecretvalue(a) then
            local ok, id = pcall(function() return a.auraInstanceID end)
            if ok and not _G.issecretvalue(id) and type(id) == "number" then
                dpAuraLookup[id] = a
            end
        end
    end
end

local dpEnv = setmetatable({
    wipe = wipeTable,
    CreateFrame = function(_, _, parent) return makeMockFrame(parent) end,
    issecretvalue = _G.issecretvalue,
    __QUI_SECRET_TT = _G.__QUI_SECRET_TT,
    __QUI_SECRET_EQ = _G.__QUI_SECRET_EQ,
    __QUI_SECRET_NEQ = _G.__QUI_SECRET_NEQ,
    __QUI_SECRET_LEN = _G.__QUI_SECRET_LEN,
    Enum = { SecrecyLevel = { NeverSecret = 0 } },
    UnitIsConnected = function() return dpState.connected end,
    UnitCanAssist = function()
        dpCounts.canAssist = dpCounts.canAssist + 1
        return dpState.assist
    end,
    UnitIsUnit = function(a, b)
        dpCounts.unitIsUnit = dpCounts.unitIsUnit + 1
        if dpState.unitIsUnitError then error("UnitIsUnit error") end
        if dpState.unitIsUnitSecret then return MakeSecret() end
        return a == b
    end,
    C_Secrets = {
        GetSpellAuraSecrecy = function(sid)
            dpCounts.secrecy = dpCounts.secrecy + 1
            if dpState.secrecyError then error("secrecy probe error") end
            local v = dpState.secrecyBySpell[sid]
            if v ~= nil then return v end
            return dpState.defaultSecrecy
        end,
    },
    C_Spell = {
        IsSpellImportant = function(sid)
            dpCounts.important = dpCounts.important + 1
            if dpState.importantError then error("important probe error") end
            local v = dpState.importantBySpell[sid]
            if v ~= nil then return v end
            return dpState.defaultImportant
        end,
        GetSpellTexture = function(sid) return 100000 + sid end,
        GetSpellName = function(sid) return "Spell" .. sid end,
    },
    AuraUtil = {
        IsPriorityDebuff = function(sid)
            dpCounts.priority = dpCounts.priority + 1
            if dpState.priorityError then error("priority probe error") end
            local v = dpState.priorityBySpell[sid]
            if v ~= nil then return v end
            return dpState.defaultPriority
        end,
        DefaultAuraCompare = function(a, b) return a.auraInstanceID < b.auraInstanceID end,
        ImportantOnlyAuraCompare = function(a, b)
            local ai = dpState.importantBySpell[a.spellId] == true
            local bi = dpState.importantBySpell[b.spellId] == true
            if ai ~= bi then return ai end
            return a.auraInstanceID < b.auraInstanceID
        end,
        ExpirationOnlyAuraCompare = function(a, b) return a.expirationTime < b.expirationTime end,
    },
    C_UnitAuras = {
        IsAuraFilteredOutByInstanceID = function(_, id, filter)
            dpCounts.filterOut = dpCounts.filterOut + 1
            if dpState.filterError then error("filter probe error") end
            if dpState.filterSecret then return MakeSecret() end
            local data = dpAuraLookup[id]
            if not data then return true end
            for token in filter:gmatch("[^|]+") do
                if token ~= "HARMFUL" and token ~= "INCLUDE_NAME_PLATE_ONLY" then
                    if data[token] ~= true then return true end
                end
            end
            return false
        end,
        GetUnitAuras = function() return {} end,
        AddPrivateAuraAnchor = function()
            dpCounts.addPrivate = dpCounts.addPrivate + 1
            if dpState.privateAnchorSecret then return MakeSecret() end
            dpState.nextAnchorID = dpState.nextAnchorID + 1
            dpState.anchors[dpState.nextAnchorID] = true
            return dpState.nextAnchorID
        end,
        RemovePrivateAuraAnchor = function(id)
            dpCounts.removePrivate = dpCounts.removePrivate + 1
            dpState.anchors[id] = nil
        end,
    },
}, { __index = _G })
dpEnv._G = dpEnv

local dpNs = {
    Helpers = {
        IsSecretValue = _G.issecretvalue,
        CanAccessTable = function(t) return not inaccessibleTables[t] end,
        SafeValue = function(v, fb)
            if _G.issecretvalue(v) then return fb end
            return v
        end,
    },
    SafeCall = function(_, fn, ...)
        return pcall(fn, ...)
    end,
    AuraGlue = {
        AurasAreSecret = function() return dpState.aurasSecret end,
        FilterStringUsable = function() return true end,
        ElementProfile = function() return { iconSize = 16, anchor = "BOTTOMRIGHT" } end,
        QueueRegenWork = function() end,
        DISPEL_TYPES = { "Magic", "Curse", "Disease", "Poison" },
    },
    QUI_GroupFrameIconLayout = {
        StripSlot = function() return "BOTTOMRIGHT", 0, 0 end,
    },
    QUI_GroupFrameAuras = {
        _configGeneration = 1,
    },
    QUI_GroupFrameAuraRender = {
        Dispatch = function(_, _, element, matches)
            dpCounts.dispatch = dpCounts.dispatch + 1
            local snap = {}
            for i = 1, #matches do snap[i] = matches[i] end
            dpState.dispatchedByElem[element.id] = snap
        end,
        Release = function(_, _, elemID)
            dpCounts.release = dpCounts.release + 1
            dpState.dispatchedByElem[elemID] = nil
        end,
    },
}

-- Load core/aura_elements.lua cleanly into dpEnv, then load instrumented debuff_priority.lua
setfenv(assert(loadfile("core/aura_elements.lua")), dpEnv)("QUI", dpNs)
local dpChunk = assert(SecretSentinel.LoadInstrumented(
    "QUI_GroupFrames/groupframes/groupframes_debuff_priority.lua"))
setfenv(dpChunk, dpEnv)("QUI_GroupFrames", dpNs)

local Priority = dpNs.QUI_GFDebuffPriority
local E = dpNs.AuraElements

local function makeDebuff(id, spellId, opts)
    opts = opts or {}
    return {
        auraInstanceID = id,
        spellId = spellId,
        dispelName = opts.dispelName,
        isBossAura = opts.isBossAura == true,
        isFromPlayerOrPlayerPet = opts.isFromPlayerOrPlayerPet == true,
        isTankRoleAura = opts.isTankRoleAura == true,
        isHealerRoleAura = opts.isHealerRoleAura == true,
        isDPSRoleAura = opts.isDPSRoleAura == true,
        isStealable = opts.isStealable == true,
        duration = opts.duration or 12,
        expirationTime = opts.expirationTime or (100 + id),
        timeMod = opts.timeMod or 1,
        icon = opts.icon ~= nil and opts.icon or (200000 + id),
        applications = opts.applications,
        name = opts.name or ("Debuff " .. id),
        sourceUnit = opts.sourceUnit,
        canApplyAura = opts.canApplyAura == true,
        isPriorityAura = opts.isPriorityAura == true,
        debuffType = opts.debuffType,
        isHelpful = false,
        isHarmful = true,
        RAID = opts.RAID == true,
        CROWD_CONTROL = opts.CROWD_CONTROL == true,
    }
end

local function makeStrip(id, rank, cap)
    local s = E.NewFilterStripElement("HARMFUL")
    s.id = id
    s.debuffPriority = rank
    s.maxIcons = cap
    return s
end

-- =============================================================================
-- Suite 2: Debuff Priority — Static Spell Caches & Reaction Volatility
-- =============================================================================
print("[2] Debuff Priority: Static Spell Caches, Event Invalidation & Reaction Volatility")
do
    Priority.ClearSpellCaches()
    dpState.defaultSecrecy = 0
    dpState.secrecyBySpell = { [101] = 0, [102] = 0, [103] = 1, [104] = 0 }
    dpState.importantBySpell = { [101] = true, [102] = false, [103] = true, [104] = false }
    dpState.priorityBySpell = { [101] = true, [102] = false, [103] = false, [104] = true }
    dpState.assist = true

    local s1 = makeStrip("wl", 1, 2)
    s1.filterMode = "whitelist"
    s1.whitelist = { [101] = true, [103] = true }
    s1.sortRule = "IMPORTANT_ONLY"

    local s2 = makeStrip("prio", 2, 2)
    s2.gatePriorityAura = true

    local s3 = makeStrip("rest", 3, 4)

    local plan = Priority.Compile({ s1, s2, s3 }, "party1")
    check("Priority.Compile produced 3-strip plan", plan ~= nil and #plan == 3)

    local debuffs = {
        makeDebuff(1, 101, { RAID = true, isBossAura = true }),
        makeDebuff(2, 102, { RAID = true }),
        makeDebuff(3, 103, { RAID = true }),
        makeDebuff(4, 104, { RAID = true }),
    }
    setDpAuras(debuffs)

    resetDpCounts()
    for _ = 1, 10 do
        local ok = Priority.Assign(plan, debuffs, "party1")
        assert(ok)
    end
    check("GetSpellAuraSecrecy called once per distinct spell across 10 passes",
        dpCounts.secrecy == 4, "got " .. dpCounts.secrecy)
    check("IsSpellImportant called once per distinct spell across 10 passes",
        dpCounts.important == 4, "got " .. dpCounts.important)
    check("IsPriorityDebuff called once per distinct spell across 10 passes",
        dpCounts.priority == 4, "got " .. dpCounts.priority)
    check("UnitCanAssist called once per pass (not cached across passes)",
        dpCounts.canAssist == 10, "got " .. dpCounts.canAssist)
    check("friendly target excludes non-NeverSecret spell 103 from whitelist",
        #plan[1].matches == 1 and plan[1].matches[1].spellId == 101)
    check("priority strip matched spell 104",
        #plan[2].matches == 2 and plan[2].matches[1].spellId == 104 or #plan[2].matches == 1 and plan[2].matches[1].spellId == 104)

    -- Reaction change (mind control / duel) takes effect immediately without SPELLS_CHANGED
    dpState.assist = false
    resetDpCounts()
    local okHostile = Priority.Assign(plan, debuffs, "party1")
    check("hostile reaction change works immediately with cached secrecy",
        okHostile and #plan[1].matches == 2 and dpCounts.secrecy == 0 and dpCounts.canAssist == 1,
        ("matches=%d secrecy=%d assist=%d"):format(#plan[1].matches, dpCounts.secrecy, dpCounts.canAssist))

    -- Never-secret-only spells never probe UnitCanAssist or set plan.needsReaction
    dpState.assist = true
    local nsDebuffs = { makeDebuff(10, 101), makeDebuff(11, 102) }
    setDpAuras(nsDebuffs)
    resetDpCounts()
    local okNS = Priority.Assign(plan, nsDebuffs, "party1")
    check("never-secret spells skip UnitCanAssist and leave needsReaction nil",
        okNS and dpCounts.canAssist == 0 and plan.needsReaction == nil)

    -- SPELLS_CHANGED invalidates all 3 static spell caches
    setDpAuras(debuffs)
    fireDpEvent("SPELLS_CHANGED")
    resetDpCounts()
    assert(Priority.Assign(plan, debuffs, "party1"))
    check("SPELLS_CHANGED invalidates secrecy/important/priority caches",
        dpCounts.secrecy == 4 and dpCounts.important == 4 and dpCounts.priority == 4,
        ("sec=%d imp=%d prio=%d"):format(dpCounts.secrecy, dpCounts.important, dpCounts.priority))

    -- PLAYER_ENTERING_WORLD invalidates all 3 static spell caches
    fireDpEvent("PLAYER_ENTERING_WORLD")
    resetDpCounts()
    assert(Priority.Assign(plan, debuffs, "party1"))
    check("PLAYER_ENTERING_WORLD invalidates secrecy/important/priority caches",
        dpCounts.secrecy == 4 and dpCounts.important == 4 and dpCounts.priority == 4)
end

-- =============================================================================
-- Suite 3: Debuff Priority — Per-Pass Filter & sourceUnit Memoization
-- =============================================================================
print("[3] Debuff Priority: Per-Pass Filter & sourceUnit Memoization")
do
    Priority.ClearSpellCaches()
    dpState.secrecyBySpell = {}
    dpState.defaultSecrecy = 0

    -- Strip 1: HARMFUL (boss), Strip 2: HARMFUL|RAID, Strip 3: HARMFUL (rest), Strip 4: HARMFUL|RAID (fallback)
    local s1 = makeStrip("f1", 1, 2); E.ApplyWhatToShow(s1, "boss"); s1.sortRule = "DEFAULT"
    local s2 = makeStrip("f2", 2, 2); E.ApplyWhatToShow(s2, "dispellable")
    local s3 = makeStrip("f3", 3, 4) -- filter "HARMFUL" (shared with s1)
    local s4 = makeStrip("f4", 4, 4); E.ApplyWhatToShow(s4, "dispellable") -- filter "HARMFUL|RAID" (shared with s2)

    local plan = Priority.Compile({ s1, s2, s3, s4 }, "party1")
    local debuffs = {}
    for i = 1, 10 do
        debuffs[i] = makeDebuff(i, 200 + i, {
            isBossAura = (i <= 2),
            RAID = (i % 2 == 0),
            sourceUnit = (i <= 5) and "boss1" or "boss2",
        })
    end
    setDpAuras(debuffs)

    resetDpCounts()
    assert(Priority.Assign(plan, debuffs, "party1"))
    -- 2 unique filters ("HARMFUL", "HARMFUL|RAID") x 10 debuffs = 20 filter probes (instead of 4 strips x 10 = 40!)
    check("per-pass filter memoization: 4 strips sharing 2 filters x 10 debuffs == 20 probes",
        dpCounts.filterOut == 20, "got " .. dpCounts.filterOut)
    -- 2 unique sourceUnits ("boss1", "boss2") across 10 debuffs = 2 UnitIsUnit probes (instead of 10!)
    check("per-pass sourceUnit memoization: 10 debuffs with 2 sources == 2 UnitIsUnit probes",
        dpCounts.unitIsUnit == 2, "got " .. dpCounts.unitIsUnit)

    -- Next pass sees filter state change (not stale across passes)
    debuffs[1].RAID = true
    resetDpCounts()
    assert(Priority.Assign(plan, debuffs, "party1"))
    check("subsequent pass re-probes fresh filters (exact 20 probes)",
        dpCounts.filterOut == 20, "got " .. dpCounts.filterOut)

    -- Verify filterCache bucket stays bounded (old auraInstanceIDs wiped on next pass)
    local newDebuffs = { makeDebuff(999, 201, { isBossAura = true, RAID = true }) }
    setDpAuras(newDebuffs)
    assert(Priority.Assign(plan, newDebuffs, "party1"))
    local bucketCount = 0
    for k in pairs(plan.filterCache["HARMFUL"]) do
        if k ~= "_pass" then bucketCount = bucketCount + 1 end
    end
    check("filterCache bucket wipes stale auraInstanceIDs (no unbounded growth)",
        bucketCount == 1, "got " .. bucketCount)
end

-- =============================================================================
-- Suite 4: Debuff Priority — Strict Secret-Sentinel Safety (LoadInstrumented)
-- =============================================================================
print("[4] Debuff Priority: Secret-Sentinel Safety (LoadInstrumented)")
do
    Priority.ClearSpellCaches()
    dpState.secrecyBySpell = {}
    dpState.importantBySpell = {}
    dpState.priorityBySpell = {}
    dpState.defaultSecrecy = 0
    dpState.defaultImportant = false
    dpState.defaultPriority = false
    dpState.assist = true

    local s1 = makeStrip("sec1", 1, 2)
    s1.filterMode = "whitelist"
    s1.whitelist = { [301] = true, [302] = true }
    s1.sortRule = "IMPORTANT_ONLY"

    local s2 = makeStrip("sec2", 2, 2)
    s2.gatePriorityAura = true

    local s3 = makeStrip("sec3", 3, 4)
    s3.sortRule = "DEFAULT"

    local plan = Priority.Compile({ s1, s2, s3 }, "party1")

    -- Test ALL 22 fields of Readable(data) individually poisoned with secret sentinels
    local all22Fields = {
        "isPrivate", "auraInstanceID", "icon", "spellId", "dispelName",
        "isBossAura", "isFromPlayerOrPlayerPet", "isTankRoleAura",
        "isHealerRoleAura", "isDPSRoleAura", "isStealable", "duration",
        "expirationTime", "timeMod", "applications", "name", "sourceUnit",
        "canApplyAura", "isPriorityAura", "debuffType", "isHelpful", "isHarmful",
    }
    local all22Passed = true
    local failedField
    for _, field in ipairs(all22Fields) do
        local d = makeDebuff(50, 301, { sourceUnit = "boss1", dispelName = "Magic" })
        d[field] = MakeSecret()
        setDpAuras({ d })
        local okCall, assigned = pcall(Priority.Assign, plan, { d }, "party1")
        if not okCall or assigned ~= false then
            all22Passed = false
            failedField = field .. " (ok=" .. tostring(okCall) .. ", assigned=" .. tostring(assigned) .. ")"
            break
        end
    end
    check("all 22 Readable(data) fields reject secret sentinels without throwing",
        all22Passed, failedField)

    -- Secret data entry itself & inaccessible table
    local okSelf, resSelf = pcall(Priority.Assign, plan, { MakeSecret() }, "party1")
    check("secret AuraData entry fails closed without throwing", okSelf and resSelf == false)

    local denied = makeDebuff(51, 301)
    inaccessibleTables[denied] = true
    local okDenied, resDenied = pcall(Priority.Assign, plan, { denied }, "party1")
    check("inaccessible AuraData table fails closed", okDenied and resDenied == false)

    local privTrue = makeDebuff(52, 301); privTrue.isPrivate = true
    check("isPrivate == true fails closed", Priority.Assign(plan, { privTrue }, "party1") == false)

    local nilIcon = makeDebuff(53, 301); nilIcon.icon = nil
    check("nil icon fails closed", Priority.Assign(plan, { nilIcon }, "party1") == false)

    -- Secret GetSpellAuraSecrecy NEVER cached
    Priority.ClearSpellCaches()
    local dClean = makeDebuff(60, 301, { sourceUnit = "boss1", RAID = true })
    setDpAuras({ dClean })
    dpState.secrecyBySpell[301] = MakeSecret()
    local okSec1, resSec1 = pcall(Priority.Assign, plan, { dClean }, "party1")
    check("secret GetSpellAuraSecrecy fails closed without throwing", okSec1 and resSec1 == false)
    dpState.secrecyBySpell[301] = 0
    resetDpCounts()
    local okSec2, resSec2 = pcall(Priority.Assign, plan, { dClean }, "party1")
    check("secret GetSpellAuraSecrecy was NOT cached (re-probes and succeeds)",
        okSec2 and resSec2 == true and dpCounts.secrecy == 1, "secrecy=" .. dpCounts.secrecy)

    -- Secret IsSpellImportant NEVER cached
    Priority.ClearSpellCaches()
    dpState.importantBySpell[301] = MakeSecret()
    local okImp1, resImp1 = pcall(Priority.Assign, plan, { dClean }, "party1")
    check("secret IsSpellImportant fails closed without throwing", okImp1 and resImp1 == false)
    dpState.importantBySpell[301] = true
    resetDpCounts()
    local okImp2, resImp2 = pcall(Priority.Assign, plan, { dClean }, "party1")
    check("secret IsSpellImportant was NOT cached (re-probes and succeeds)",
        okImp2 and resImp2 == true and dpCounts.important == 1, "important=" .. dpCounts.important)

    -- Secret IsPriorityDebuff NEVER cached
    Priority.ClearSpellCaches()
    dpState.priorityBySpell[301] = MakeSecret()
    local okPri1, resPri1 = pcall(Priority.Assign, plan, { dClean }, "party1")
    check("secret IsPriorityDebuff fails closed without throwing", okPri1 and resPri1 == false)
    dpState.priorityBySpell[301] = true
    resetDpCounts()
    local okPri2, resPri2 = pcall(Priority.Assign, plan, { dClean }, "party1")
    check("secret IsPriorityDebuff was NOT cached (re-probes and succeeds)",
        okPri2 and resPri2 == true and dpCounts.priority == 1, "priority=" .. dpCounts.priority)

    -- Secret IsAuraFilteredOutByInstanceID NEVER cached
    dpState.filterSecret = true
    local okF1, resF1 = pcall(Priority.Assign, plan, { dClean }, "party1")
    check("secret IsAuraFilteredOutByInstanceID fails closed without throwing", okF1 and resF1 == false)
    dpState.filterSecret = false
    local okF2, resF2 = pcall(Priority.Assign, plan, { dClean }, "party1")
    check("secret IsAuraFilteredOutByInstanceID was NOT cached (next pass succeeds)", okF2 and resF2 == true)

    -- Secret UnitIsUnit NEVER cached
    dpState.unitIsUnitSecret = true
    local okU1, resU1 = pcall(Priority.Assign, plan, { dClean }, "party1")
    check("secret UnitIsUnit fails closed without throwing", okU1 and resU1 == false)
    dpState.unitIsUnitSecret = false
    local okU2, resU2 = pcall(Priority.Assign, plan, { dClean }, "party1")
    check("secret UnitIsUnit was NOT cached (next pass succeeds)", okU2 and resU2 == true)

    -- Secret UnitCanAssist NEVER cached
    Priority.ClearSpellCaches()
    dpState.secrecyBySpell[301] = 1
    dpState.assist = MakeSecret()
    local okA1, resA1 = pcall(Priority.Assign, plan, { dClean }, "party1")
    check("secret UnitCanAssist fails closed without throwing", okA1 and resA1 == false)
    check("needsReaction remains true after secret UnitCanAssist", plan.needsReaction == true)
    dpState.assist = true
    local okA2, resA2 = pcall(Priority.Assign, plan, { dClean }, "party1")
    check("secret UnitCanAssist was NOT cached (next pass succeeds)", okA2 and resA2 == true)
    dpState.secrecyBySpell[301] = 0

    -- Error-throwing probes fail closed and are NEVER cached
    Priority.ClearSpellCaches()
    dpState.secrecyError = true
    check("throwing GetSpellAuraSecrecy fails closed", Priority.Assign(plan, { dClean }, "party1") == false)
    dpState.secrecyError = false
    check("throwing GetSpellAuraSecrecy was NOT cached", Priority.Assign(plan, { dClean }, "party1") == true)

    Priority.ClearSpellCaches()
    dpState.importantError = true
    check("throwing IsSpellImportant fails closed", Priority.Assign(plan, { dClean }, "party1") == false)
    dpState.importantError = false
    check("throwing IsSpellImportant was NOT cached", Priority.Assign(plan, { dClean }, "party1") == true)

    Priority.ClearSpellCaches()
    dpState.priorityError = true
    check("throwing IsPriorityDebuff fails closed", Priority.Assign(plan, { dClean }, "party1") == false)
    dpState.priorityError = false
    check("throwing IsPriorityDebuff was NOT cached", Priority.Assign(plan, { dClean }, "party1") == true)

    dpState.filterError = true
    check("throwing IsAuraFilteredOutByInstanceID fails closed", Priority.Assign(plan, { dClean }, "party1") == false)
    dpState.filterError = false
    check("throwing IsAuraFilteredOutByInstanceID was NOT cached", Priority.Assign(plan, { dClean }, "party1") == true)

    dpState.unitIsUnitError = true
    check("throwing UnitIsUnit fails closed", Priority.Assign(plan, { dClean }, "party1") == false)
    dpState.unitIsUnitError = false
    check("throwing UnitIsUnit was NOT cached", Priority.Assign(plan, { dClean }, "party1") == true)

    -- Secret unit / connected / AddPrivateAuraAnchor in Priority.Update trigger Priority.Restore cleanly
    local frame = makeMockFrame()
    plan.unit = "party1"
    for s = 1, #plan do plan[s].container = makeMockFrame(frame) end
    frame._quiDebuffPriority = plan
    local cache = { hasFullScan = true, debuffs = { dClean } }
    local okUpdSecretUnit = pcall(Priority.Update, frame, MakeSecret(), cache)
    check("secret unit in Priority.Update restores without throwing", okUpdSecretUnit)
    dpState.connected = MakeSecret()
    local okUpdSecretConn = pcall(Priority.Update, frame, "party1", cache)
    check("secret UnitIsConnected in Priority.Update restores without throwing", okUpdSecretConn)
    dpState.connected = true
    dpState.privateAnchorSecret = true
    local dClean2 = makeDebuff(61, 302, { sourceUnit = "boss1", RAID = true })
    setDpAuras({ dClean, dClean2 })
    cache.debuffs = { dClean, dClean2 }
    local okUpdSecretPriv = pcall(Priority.Update, frame, "party1", cache)
    check("secret AddPrivateAuraAnchor return ID restores native containers cleanly",
        okUpdSecretPriv and plan[1].container.shown and plan[2].container.shown and plan[3].container.shown)
    dpState.privateAnchorSecret = false
    -- reactionOnly fast-skip when assist is unchanged, re-assign when assist changes
    Priority.ClearSpellCaches()
    dpState.secrecyBySpell[301] = 1
    dpState.secrecyBySpell[302] = 1
    dpState.assist = true
    Priority.Update(frame, "party1", cache)
    resetDpCounts()
    Priority.Update(frame, "party1", cache, true)
    check("reactionOnly skips re-filter when assist reaction is unchanged",
        dpCounts.canAssist == 1 and dpCounts.filterOut == 0,
        ("assist=%d filter=%d"):format(dpCounts.canAssist, dpCounts.filterOut))
    dpState.assist = false
    resetDpCounts()
    Priority.Update(frame, "party1", cache, true)
    check("reactionOnly re-assigns when assist reaction flips",
        dpCounts.canAssist >= 1 and dpCounts.filterOut > 0 and #plan[1].matches == 2,
        ("assist=%d filter=%d matches=%d"):format(dpCounts.canAssist, dpCounts.filterOut, #plan[1].matches))
    dpState.secrecyBySpell[301] = 0
    dpState.secrecyBySpell[302] = 0
    dpState.assist = true
end

-- =============================================================================
-- Suite 5: Debuff Priority — Priority.Update Render Dispatch Snapshot Diff-Gate
-- =============================================================================
print("[5] Debuff Priority: Priority.Update Snapshot Diff-Gate")
do
    Priority.ClearSpellCaches()
    dpState.secrecyBySpell = {}
    dpState.defaultSecrecy = 0
    dpState.defaultImportant = false
    dpState.defaultPriority = false
    dpState.assist = true

    local s1 = makeStrip("u1", 1, 1); E.ApplyWhatToShow(s1, "boss")
    local s2 = makeStrip("u2", 2, 2); E.ApplyWhatToShow(s2, "dispellable")
    local s3 = makeStrip("u3", 3, 4)

    local plan = Priority.Compile({ s1, s2, s3 }, "party1")
    local frame = makeMockFrame()
    plan.unit = "party1"
    for s = 1, #plan do plan[s].container = makeMockFrame(frame) end
    frame._quiDebuffPriority = plan

    local d1 = makeDebuff(1, 401, { isBossAura = true, RAID = true, applications = 1 })
    local d2 = makeDebuff(2, 402, { isBossAura = true, RAID = true, applications = 1 })
    local d3 = makeDebuff(3, 403, { RAID = true, applications = 2 })
    local d4 = makeDebuff(4, 404, { applications = 1 })
    local debuffs = { d1, d2, d3, d4 }
    setDpAuras(debuffs)
    local cache = { hasFullScan = true, debuffs = debuffs }

    resetDpCounts()
    Priority.Update(frame, "party1", cache)
    -- s1 takes d1 (native OK), s2 had d1 claimed so s2 is custom (d2, d3), s3 had d1,d2,d3 claimed so s3 is custom (d4)
    check("initial Priority.Update dispatches custom strips (2)", dpCounts.dispatch == 2, "got " .. dpCounts.dispatch)
    check("custom strips hide native containers", not plan[2].container.shown and not plan[3].container.shown and plan[1].container.shown)

    -- Unchanged Priority.Update skips render:Dispatch completely!
    resetDpCounts()
    Priority.Update(frame, "party1", cache)
    check("unchanged Priority.Update skips all render:Dispatch calls (0)",
        dpCounts.dispatch == 0, "got " .. dpCounts.dispatch)

    -- Adding a debuff that only affects Strip 3 ONLY dispatches Strip 3 (not Strip 2!)
    local d5 = makeDebuff(5, 405, { applications = 1 })
    debuffs[5] = d5
    setDpAuras(debuffs)
    resetDpCounts()
    Priority.Update(frame, "party1", cache)
    check("adding Strip-3-only debuff dispatches ONLY Strip 3 (1 dispatch)",
        dpCounts.dispatch == 1 and #dpState.dispatchedByElem["u3"] == 2, "got " .. dpCounts.dispatch)

    -- Changing stack count on Strip 2's debuff (same auraInstanceID!) DOES dispatch Strip 2
    d2.applications = 5
    resetDpCounts()
    Priority.Update(frame, "party1", cache)
    check("stack count change on same auraInstanceID dispatches Strip 2 (1 dispatch)",
        dpCounts.dispatch == 1, "got " .. dpCounts.dispatch)

    -- Changing expirationTime on Strip 2's debuff DOES dispatch Strip 2
    d2.expirationTime = d2.expirationTime + 10
    resetDpCounts()
    Priority.Update(frame, "party1", cache)
    check("expirationTime refresh on same auraInstanceID dispatches Strip 2 (1 dispatch)",
        dpCounts.dispatch == 1, "got " .. dpCounts.dispatch)

    -- Bumping _configGeneration DOES dispatch both custom strips
    dpNs.QUI_GroupFrameAuras._configGeneration = dpNs.QUI_GroupFrameAuras._configGeneration + 1
    resetDpCounts()
    Priority.Update(frame, "party1", cache)
    check("configGeneration bump re-dispatches both custom strips (2)",
        dpCounts.dispatch == 2, "got " .. dpCounts.dispatch)

    -- Priority.Restore clears snapshots AND releases active custom strips & private anchors
    Priority.Restore(frame)
    check("Priority.Restore shows all native containers",
        plan[1].container.shown and plan[2].container.shown and plan[3].container.shown)
    resetDpCounts()
    Priority.Update(frame, "party1", cache)
    check("Priority.Update after Restore re-dispatches custom strips (2)",
        dpCounts.dispatch == 2, "got " .. dpCounts.dispatch)

    -- Field-by-field StripMatchesUnchanged mutation coverage: every single stored field must trigger 1 dispatch!
    local fieldMutations = {
        { "icon", function() d2.icon = d2.icon + 1 end },
        { "duration", function() d2.duration = d2.duration + 1 end },
        { "timeMod", function() d2.timeMod = 2 end },
        { "sourceUnit", function() d2.sourceUnit = "boss2" end },
        { "dispelName", function() d2.dispelName = "Curse" end },
        { "debuffType", function() d2.debuffType = "Curse" end },
        { "spellId", function() d2.spellId = 499 end },
        { "auraInstanceID (different ID, identical other fields)", function()
            d2.auraInstanceID = 999
            setDpAuras(debuffs)
        end },
    }
    for _, mut in ipairs(fieldMutations) do
        mut[2]()
        resetDpCounts()
        Priority.Update(frame, "party1", cache)
        check("StripMatchesUnchanged detects '" .. mut[1] .. "' change (1 dispatch)",
            dpCounts.dispatch == 1, "got " .. dpCounts.dispatch)
        resetDpCounts()
        Priority.Update(frame, "party1", cache)
        check("StripMatchesUnchanged suppresses repeat after '" .. mut[1] .. "' (0 dispatches)",
            dpCounts.dispatch == 0, "got " .. dpCounts.dispatch)
    end

    -- Caster-name strips: late-resolving GetUnitName / UnitClassBase and secret caster identity must redraw!
    local casterNameVal = nil
    local casterClassVal = nil
    dpEnv.GetUnitName = function(u) return u == "party2" and casterNameVal or nil end
    dpEnv.UnitClassBase = function(u) return u == "party2" and casterClassVal or nil end
    s2.casterName = { showRealmName = false, useClassColors = true }
    d2.sourceUnit = "party2"
    dpNs.QUI_GroupFrameAuras._configGeneration = dpNs.QUI_GroupFrameAuras._configGeneration + 1
    resetDpCounts()
    Priority.Update(frame, "party1", cache)
    check("caster-name strip initial dispatch with unavailable GetUnitName", dpCounts.dispatch == 2)
    resetDpCounts()
    Priority.Update(frame, "party1", cache)
    check("caster-name strip skips dispatch while name & class unchanged", dpCounts.dispatch == 0)
    casterNameVal = "NewName"
    resetDpCounts()
    Priority.Update(frame, "party1", cache)
    check("caster-name strip dispatches when GetUnitName transitions nil -> 'NewName'",
        dpCounts.dispatch == 1, "got " .. dpCounts.dispatch)
    casterClassVal = "SHAMAN"
    resetDpCounts()
    Priority.Update(frame, "party1", cache)
    check("caster-name strip dispatches when UnitClassBase transitions nil -> 'SHAMAN'",
        dpCounts.dispatch == 1, "got " .. dpCounts.dispatch)
    casterNameVal = MakeSecret()
    resetDpCounts()
    Priority.Update(frame, "party1", cache)
    check("caster-name strip bypasses suppression on secret GetUnitName", dpCounts.dispatch == 1)
    s2.casterName = nil
    dpEnv.GetUnitName = nil
    dpEnv.UnitClassBase = nil

    -- spellPriorityCache clears on PLAYER_REGEN_ENABLED / PLAYER_REGEN_DISABLED (Blizzard AuraUtil lifetime)
    Priority.ClearSpellCaches()
    local pStrip = makeStrip("pr1", 1, 2); pStrip.gatePriorityAura = true
    local pPlan = Priority.Compile({ pStrip, makeStrip("pr2", 2, 4) }, "party1")
    local pd = makeDebuff(81, 601, { sourceUnit = "boss1" })
    setDpAuras({ pd })
    resetDpCounts()
    assert(Priority.Assign(pPlan, { pd }, "party1") == true)
    assert(dpCounts.priority == 1)
    assert(Priority.Assign(pPlan, { pd }, "party1") == true)
    check("spellPriorityCache hits between combat transitions", dpCounts.priority == 1)
    for _, ev in ipairs({ "PLAYER_REGEN_DISABLED", "PLAYER_REGEN_ENABLED" }) do
        local list = dpEvents[ev]
        check(ev .. " listener registered for spellPriorityCache", list ~= nil and #list > 0)
        for i = 1, #(list or {}) do
            if list[i]._scripts and list[i]._scripts.OnEvent then
                list[i]._scripts.OnEvent(list[i], ev)
            end
        end
        resetDpCounts()
        assert(Priority.Assign(pPlan, { pd }, "party1") == true)
        check(ev .. " clears spellPriorityCache (re-probes IsPriorityDebuff)", dpCounts.priority == 1)
    end

    -- Nested same-plan Priority.Assign re-entrancy aborts outer pass safely (returns false)
    local reEntered = false
    local innerRes = nil
    local outerRes = Priority.Assign(pPlan, { pd }, "party1", function(u)
        if not reEntered then
            reEntered = true
            innerRes = Priority.Assign(pPlan, { pd }, u, function() return true end)
        end
        return true
    end)
    check("nested same-plan Priority.Assign re-entrancy is rejected at entry without aborting outer pass",
        innerRes == false and outerRes == true)

    -- Native hasanysecretvalues fast path rejects secrets across all 19 bulk fields
    do
        local nativeCalls = 0
        local nativeEnv = setmetatable({
            hasanysecretvalues = function(...)
                nativeCalls = nativeCalls + 1
                local nArgs = select("#", ...)
                for i = 1, nArgs do
                    if _G.issecretvalue(select(i, ...)) then return true end
                end
                return false
            end,
        }, { __index = dpEnv })
        nativeEnv._G = nativeEnv
        local nativeNs = {
            AuraElements = dpNs.AuraElements,
            AuraGlue = dpNs.AuraGlue,
            Helpers = dpNs.Helpers,
            SafeCall = dpNs.SafeCall,
        }
        local nativeChunk = assert(SecretSentinel.LoadInstrumented(
            "QUI_GroupFrames/groupframes/groupframes_debuff_priority.lua"))
        setfenv(nativeChunk, nativeEnv)("QUI_GroupFrames", nativeNs)
        local nPlan = nativeNs.QUI_GFDebuffPriority.Compile({ makeStrip("n1", 1, 2), makeStrip("n2", 2, 4) }, "party1")
        local okClean = nativeNs.QUI_GFDebuffPriority.Assign(nPlan, { pd }, "party1", function() return true end)
        local badRec = makeDebuff(82, 602, { sourceUnit = MakeSecret() })
        local okSec = nativeNs.QUI_GFDebuffPriority.Assign(nPlan, { badRec }, "party1", function() return true end)
        check("native hasanysecretvalues fast path runs and rejects secret fields",
            okClean == true and okSec == false and nativeCalls == 2,
            ("clean=%s sec=%s calls=%d"):format(tostring(okClean), tostring(okSec), nativeCalls))
    end
end

-- =============================================================================
-- Build Instrumented Environment for Missing Auras (Suites 6-7 & Bench 2)
-- =============================================================================
local maEvents = {} -- [event] = { frame, ... }
local maCounts = {
    doesSpellExist = 0,
    isSpellKnown = 0,
    getSpellTexture = 0,
    trackedCandidates = 0,
    setEnabled = 0,
    setEnabledFalse = 0,
    setUnit = 0,
    setFilterString = 0,
    setCandidateFilters = 0,
    addAuraGroup = 0,
    setPoint = 0,
    clearAllPoints = 0,
    setSize = 0,
    setAlphaZero = 0,
    setAlphaFromBool = 0,
    setTexture = 0,
    containersCreated = 0,
}
local function resetMaCounts()
    for k in pairs(maCounts) do maCounts[k] = 0 end
end

local maUnitState = {
    exists = true,
    connected = true,
    dead = false,
    visible = true,
    assist = true,
    phase = nil,
}
local maSpellState = {
    existsBySpell = {},
    defaultExists = true,
    knownBySpell = {},
    defaultKnown = true,
    cdmKnownBySpell = {},
    textureBySpell = {},
}

local function makeMaRegion()
    local r = { shown = false, alpha = 1 }
    function r:ClearAllPoints() maCounts.clearAllPoints = maCounts.clearAllPoints + 1 end
    function r:SetPoint(pt, anchor, rel, x, y)
        maCounts.setPoint = maCounts.setPoint + 1
        self._pt = { pt, anchor, rel, x, y }
    end
    function r:SetAllPoints(t) self._allPoints = t end
    function r:SetColorTexture(...) self._color = { ... } end
    function r:SetTexture(tex)
        maCounts.setTexture = maCounts.setTexture + 1
        self._tex = tex
    end
    function r:SetTexCoord() end
    function r:SetDesaturated(v) self._desat = v end
    function r:SetSize(w, h)
        maCounts.setSize = maCounts.setSize + 1
        self._w, self._h = w, h
    end
    function r:SetShown(v) self.shown = v end
    function r:SetAlpha(v)
        if v == 0 then maCounts.setAlphaZero = maCounts.setAlphaZero + 1 end
        self.alpha = v
    end
    function r:EnableMouse() end
    return r
end

local function makeMaFrame(kind, _, parent)
    local f = makeMaRegion()
    f.parent = parent
    f._scripts = {}
    function f:CreateTexture() return makeMaRegion() end
    function f:GetFrameLevel() return self._level or 5 end
    function f:SetFrameLevel(l) self._level = l end
    function f:Hide() self.shown = false end
    function f:Show() self.shown = true end
    function f:SetClipsChildren(v) self._clips = v end
    function f:SetAlphaFromBoolean(v, a, b)
        maCounts.setAlphaFromBool = maCounts.setAlphaFromBool + 1
        self._range = v
        if not _G.issecretvalue(v) then self.alpha = v and a or b end
    end
    function f:RegisterEvent(ev)
        maEvents[ev] = maEvents[ev] or {}
        maEvents[ev][#maEvents[ev] + 1] = self
    end
    f._unitEvents = {}
    function f:RegisterUnitEvent(ev, u1)
        f._unitEvents[ev] = u1
        maEvents[ev] = maEvents[ev] or {}
        maEvents[ev][#maEvents[ev] + 1] = self
    end
    function f:SetScript(name, fn) self._scripts[name] = fn end
    if kind == "AuraContainer" then
        maCounts.containersCreated = maCounts.containersCreated + 1
        f.groups = {}
        function f:SetEditModePreviewEnabled() end
        function f:SetUnit(u)
            if maUnitState.setUnitThrowOnCall and maCounts.setUnit + 1 == maUnitState.setUnitThrowOnCall then
                maUnitState.setUnitThrowOnCall = nil
                error("combat SetUnit error")
            end
            maCounts.setUnit = maCounts.setUnit + 1
            self.unit = u
        end
        function f:SetEnabled(v)
            if maUnitState.setEnabledThrowOnCall and maCounts.setEnabled + 1 == maUnitState.setEnabledThrowOnCall then
                maUnitState.setEnabledThrowOnCall = nil
                error("combat SetEnabled error")
            end
            maCounts.setEnabled = maCounts.setEnabled + 1
            if not v then maCounts.setEnabledFalse = maCounts.setEnabledFalse + 1 end
            self.enabled = v
        end
        function f:AddAuraGroup(key, filter, opts)
            maCounts.addAuraGroup = maCounts.addAuraGroup + 1
            local btn = makeMaRegion()
            if opts.initializeFrame then opts.initializeFrame(btn) end
            self.groups[key] = { filter = filter, filters = opts.candidateFilters, enabled = true }
        end
        function f:SetAuraGroupFilterString(key, filter)
            maCounts.setFilterString = maCounts.setFilterString + 1
            self.groups[key].filter = filter
        end
        function f:SetAuraGroupCandidateFilters(key, filters)
            maCounts.setCandidateFilters = maCounts.setCandidateFilters + 1
            self.groups[key].filters = filters
        end
        function f:SetAuraGroupEnabled(key, v)
            self.groups[key].enabled = v
        end
    end
    return f
end

local function fireMaEvent(ev, ...)
    local list = maEvents[ev]
    if not list then return end
    for i = 1, #list do
        local fn = list[i]._scripts.OnEvent
        if fn then fn(list[i], ev, ...) end
    end
end

local maEnv = setmetatable({
    wipe = wipeTable,
    CreateFrame = makeMaFrame,
    issecretvalue = _G.issecretvalue,
    __QUI_SECRET_TT = _G.__QUI_SECRET_TT,
    __QUI_SECRET_EQ = _G.__QUI_SECRET_EQ,
    __QUI_SECRET_NEQ = _G.__QUI_SECRET_NEQ,
    __QUI_SECRET_LEN = _G.__QUI_SECRET_LEN,
    UnitExists = function() return maUnitState.exists end,
    UnitIsConnected = function() return maUnitState.connected end,
    UnitIsDeadOrGhost = function() return maUnitState.dead end,
    UnitIsVisible = function() return maUnitState.visible end,
    UnitCanAssist = function() return maUnitState.assist end,
    UnitPhaseReason = function() return maUnitState.phase end,
    UnitGUID = function(u)
        if maUnitState.guidOverride and maUnitState.guidOverride[u] ~= nil then
            return maUnitState.guidOverride[u]
        end
        if maUnitState.guidNilFor == u then return nil end
        return "Player-0000-" .. tostring(u)
    end,
    C_Spell = {
        DoesSpellExist = function(id)
            maCounts.doesSpellExist = maCounts.doesSpellExist + 1
            local v = maSpellState.existsBySpell[id]
            if v ~= nil then return v end
            return maSpellState.defaultExists
        end,
        GetSpellTexture = function(id)
            maCounts.getSpellTexture = maCounts.getSpellTexture + 1
            if maSpellState.textureNilBySpell and maSpellState.textureNilBySpell[id] then
                return nil
            end
            local v = maSpellState.textureBySpell[id]
            if v ~= nil then return v end
            return 500000 + id
        end,
    },
    C_SpellBook = {
        IsSpellKnown = function(id)
            maCounts.isSpellKnown = maCounts.isSpellKnown + 1
            local v = maSpellState.knownBySpell[id]
            if v ~= nil then return v end
            return maSpellState.defaultKnown
        end,
    },
}, { __index = _G })
maEnv._G = maEnv

local maNs
maNs = {
    Helpers = {
        IsSecretValue = _G.issecretvalue,
        SafeValue = function(v, fb)
            if _G.issecretvalue(v) then return fb end
            return v
        end,
    },
    SafeCall = function(_, fn, ...) return pcall(fn, ...) end,
    QUI_GroupFrameChrome = { LEVELS = { AURA_HOST = 12 } },
    QUI_GroupFrameAuras = { _configGeneration = 1 },
    QUI_GroupFrameAuraRender = {
        StyleBorderSlot = function() end,
    },
    CDMIndex = {
        _ver = 1,
        Version = function() return maNs.CDMIndex._ver end,
        Get = function(id)
            if maSpellState.cdmKnownBySpell[id] ~= nil or (maSpellState.cdmEntryNilInfo and maSpellState.cdmEntryNilInfo[id]) then
                return { cooldownID = id }
            end
            return nil
        end,
    },
    CDMCatalog = {
        GetCooldownInfo = function(cid)
            if maSpellState.cdmEntryNilInfo and maSpellState.cdmEntryNilInfo[cid] then
                return nil
            end
            if maSpellState.cdmKnownBySpell[cid] ~= nil then
                return { isKnown = maSpellState.cdmKnownBySpell[cid] }
            end
            return nil
        end,
    },
    CDMSpellData = { mapGen = 1 },
}

setfenv(assert(loadfile("core/aura_elements.lua")), maEnv)("QUI", maNs)
setfenv(assert(loadfile("core/aura_glue.lua")), maEnv)("QUI", maNs)
setfenv(assert(loadfile("QUI_GroupFrames/groupframes/group_frames_icon_layout.lua")), maEnv)("QUI_GroupFrames", maNs)

-- Wrap TrackedSpellCandidates to count calls
local origTracked = maNs.AuraElements.TrackedSpellCandidates
maNs.AuraElements.TrackedSpellCandidates = function(id)
    maCounts.trackedCandidates = maCounts.trackedCandidates + 1
    return origTracked(id)
end

maEnv.InCombatLockdown = function() return false end
local maChunk = assert(SecretSentinel.LoadInstrumented(
    "QUI_GroupFrames/groupframes/groupframes_missing_auras.lua"))
setfenv(maChunk, maEnv)("QUI_GroupFrames", maNs)

local Missing = maNs.QUI_GFMissingAuras
local ME = maNs.AuraElements

local function makeHostFrame()
    local f = makeMaFrame("Frame")
    f.healthBar = makeMaFrame("Frame", nil, f)
    f.healthBar.GetStatusBarTexture = function() return "fill" end
    return f
end

-- =============================================================================
-- Suite 6: Missing Auras — Diff-Gated Sync, Shared Specs & Invalidation
-- =============================================================================
print("[6] Missing Auras: Diff-Gated Sync, Shared Compiled Specs & Invalidation")
do
    local elemIcon = ME.NewTrackedElement({ 10, 20 }, "icon")
    elemIcon.showWhenMissing = true
    elemIcon.onlyMine = true
    elemIcon.onlyMineSpells[20] = false

    local elemBorder = ME.NewTrackedElement({ 30, 40 }, "border")
    elemBorder.showWhenMissing = true
    elemBorder.onlyMine = true
    elemBorder.onlyMineSpells[40] = false
    elemBorder.applyToRoles = "healer"

    local raidElems = { elemIcon, elemBorder }

    -- Create 20 raid frames: 2 TANK, 4 HEALER, 14 DAMAGER (raid1 isSelf=true)
    local raidFrames = {}
    local raidRoles = {}
    for i = 1, 20 do
        raidFrames[i] = makeHostFrame()
        if i <= 2 then raidRoles[i] = "TANK"
        elseif i <= 6 then raidRoles[i] = "HEALER"
        else raidRoles[i] = "DAMAGER" end
    end

    resetMaCounts()
    for i = 1, 20 do
        Missing.Sync(raidFrames[i], "raid" .. i, raidElems, raidRoles[i], i == 1)
    end
    -- elemIcon has 2 spells (10: mine, 20: any), elemBorder has 2 spells (30: mine, 40: any)
    -- Compiled ONCE per element across all 20 frames!
    check("20 raid frames compile DoesSpellExist ONCE per spell (4 total, not 80)",
        maCounts.doesSpellExist == 4, "got " .. maCounts.doesSpellExist)
    check("20 raid frames compile IsSpellKnown ONCE per onlyMine spell (2 total, not 40)",
        maCounts.isSpellKnown == 2, "got " .. maCounts.isSpellKnown)
    check("20 raid frames compile TrackedSpellCandidates ONCE per spell (4 total, not 80)",
        maCounts.trackedCandidates == 4, "got " .. maCounts.trackedCandidates)
    check("20 raid frames compile GetSpellTexture ONCE per icon spell (2 total, not 40)",
        maCounts.getSpellTexture == 2, "got " .. maCounts.getSpellTexture)

    -- Verify shared candidateFilters table identity across frames
    local f7Filters = raidFrames[7]._quiMissingAuras[1].container.groups["buff1"].filters
    local f20Filters = raidFrames[20]._quiMissingAuras[1].container.groups["buff1"].filters
    check("raid frames share identical compiled candidateFilters table reference",
        f7Filters == f20Filters)
    local h3Any = raidFrames[3]._quiMissingAuras[3].container.groups["buff1"].filters
    local h6Any = raidFrames[6]._quiMissingAuras[3].container.groups["buff1"].filters
    check("healer border cells share identical compiled any/mine filter tables",
        h3Any == h6Any and raidFrames[3]._quiMissingAuras.count == 3 and raidFrames[7]._quiMissingAuras.count == 2)

    -- Party vs Raid coexistence at identical (configGen, spellGen, role, isSelf)
    local partySquare = ME.NewTrackedElement({ 50 }, "square")
    partySquare.showWhenMissing = true
    local partyFrame = makeHostFrame()
    Missing.Sync(partyFrame, "party1", { partySquare }, "DAMAGER", false)
    check("party frame with different elements does NOT collide with raid DAMAGER cache",
        partyFrame._quiMissingAuras.count == 1
        and partyFrame._quiMissingAuras[1].container.groups["buff1"].filters.includeSpellIDs[50] == true)

    -- Apply range alpha = 1 across all 20 raid frames, then repeat unchanged Missing.Sync!
    for i = 1, 20 do Missing.ApplyRange(raidFrames[i], true) end
    check("range gate sets cell alpha to 1", raidFrames[1]._quiMissingAuras[1].root.alpha == 1)

    resetMaCounts()
    for i = 1, 20 do
        Missing.Sync(raidFrames[i], "raid" .. i, raidElems, raidRoles[i], i == 1)
    end
    check("unchanged 20-frame Missing.Sync performs 0 SetEnabled calls",
        maCounts.setEnabled == 0, "got " .. maCounts.setEnabled)
    check("unchanged 20-frame Missing.Sync performs 0 SetPoint/SetSize/SetTexture calls",
        maCounts.setPoint == 0 and maCounts.setSize == 0 and maCounts.setTexture == 0,
        ("pt=%d sz=%d tex=%d"):format(maCounts.setPoint, maCounts.setSize, maCounts.setTexture))
    check("unchanged 20-frame Missing.Sync performs 0 filter/unit rebinds",
        maCounts.setUnit == 0 and maCounts.setCandidateFilters == 0 and maCounts.setFilterString == 0)
    check("unchanged 20-frame Missing.Sync performs 0 SetAlpha(0) calls (no alpha flicker)",
        maCounts.setAlphaZero == 0 and raidFrames[1]._quiMissingAuras[1].root.alpha == 1,
        "alphaZero=" .. maCounts.setAlphaZero)
    check("unchanged 20-frame Missing.Sync performs 0 spell API calls",
        maCounts.doesSpellExist == 0 and maCounts.isSpellKnown == 0 and maCounts.getSpellTexture == 0)

    -- Unit change rebinds AND resets alpha to 0 waiting for range sink
    resetMaCounts()
    Missing.Sync(raidFrames[7], "raid21", raidElems, "DAMAGER", false)
    check("unit change rebinds container to raid21 and resets root alpha to 0",
        raidFrames[7]._quiMissingAuras[1].container.unit == "raid21"
        and maCounts.setAlphaZero == 2 and raidFrames[7]._quiMissingAuras[1].root.alpha == 0
        and maCounts.doesSpellExist == 0,
        ("alphaZero=%d doesExist=%d"):format(maCounts.setAlphaZero, maCounts.doesSpellExist))

    -- Role change updates cleanly (HEALER -> TANK drops border cell)
    Missing.Sync(raidFrames[3], "raid3", raidElems, "TANK", false)
    check("role change HEALER->TANK drops role-gated border cell (count 3->2)",
        raidFrames[3]._quiMissingAuras.count == 2 and not raidFrames[3]._quiMissingAuras[3].root.shown)

    -- isSelf change for applyToRoles == "me"
    local selfOnly = ME.NewTrackedElement({ 60 }, "square")
    selfOnly.showWhenMissing = true
    selfOnly.applyToRoles = "me"
    local selfFrame = makeHostFrame()
    Missing.Sync(selfFrame, "player", { selfOnly }, "TANK", false)
    check("isSelf=false excludes applyToRoles='me' (count=0)", selfFrame._quiMissingAuras.count == 0)
    Missing.Sync(selfFrame, "player", { selfOnly }, "TANK", true)
    check("isSelf=true activates applyToRoles='me' (count=1)", selfFrame._quiMissingAuras.count == 1)

    -- Eligibility transition: dead=true hides & disables, keeps unit+eligible=false; repeated ineligible is no-op
    maUnitState.dead = true
    resetMaCounts()
    Missing.Sync(raidFrames[1], "raid1", raidElems, "TANK", true)
    check("ineligible hides cells, disables containers, keeps unit & eligible=false",
        raidFrames[1]._quiMissingAuras.count == 0
        and raidFrames[1]._quiMissingAuras.unit == "raid1"
        and raidFrames[1]._quiMissingAuras.eligible == false
        and maCounts.setEnabledFalse == 2)
    resetMaCounts()
    Missing.Sync(raidFrames[1], "raid1", raidElems, "TANK", true)
    check("repeated ineligible sync does 0 extra Clear/SetEnabled calls",
        maCounts.setEnabled == 0 and maCounts.setEnabledFalse == 0)
    maUnitState.dead = false
    resetMaCounts()
    Missing.Sync(raidFrames[1], "raid1", raidElems, "TANK", true)
    check("returning to eligible re-activates cells using cached compiled specs (0 spell probes)",
        raidFrames[1]._quiMissingAuras.count == 2 and maCounts.doesSpellExist == 0)

    -- Spell invalidation events bump spellGen and re-probe IsSpellKnown
    local spellEvents = {
        "SPELLS_CHANGED", "COOLDOWN_VIEWER_DATA_LOADED",
        "COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED", "COOLDOWN_VIEWER_TABLE_HOTFIXED",
        "PLAYER_SPECIALIZATION_CHANGED",
        "PLAYER_TALENT_UPDATE", "PLAYER_ENTERING_WORLD",
    }
    check("PLAYER_SPECIALIZATION_CHANGED uses RegisterUnitEvent(..., 'player')",
        maEvents.PLAYER_SPECIALIZATION_CHANGED
        and maEvents.PLAYER_SPECIALIZATION_CHANGED[1]._unitEvents.PLAYER_SPECIALIZATION_CHANGED == "player")
    for _, ev in ipairs(spellEvents) do
        maSpellState.knownBySpell[10] = false
        fireMaEvent(ev)
        resetMaCounts()
        Missing.Sync(raidFrames[1], "raid1", raidElems, "TANK", true)
        check(ev .. " invalidates compiled cache and reflects unknown spell (count=1)",
            raidFrames[1]._quiMissingAuras.count == 1 and maCounts.isSpellKnown == 1,
            ("count=%d knownCalls=%d"):format(raidFrames[1]._quiMissingAuras.count, maCounts.isSpellKnown))
        maSpellState.knownBySpell[10] = true
        fireMaEvent(ev)
        Missing.Sync(raidFrames[1], "raid1", raidElems, "TANK", true)
        assert(raidFrames[1]._quiMissingAuras.count == 2)
    end

    -- CDMIndex.Version() and CDMSpellData.mapGen bumps invalidate compiled cache without explicit event
    maNs.CDMIndex._ver = maNs.CDMIndex._ver + 1
    resetMaCounts()
    Missing.Sync(raidFrames[1], "raid1", raidElems, "TANK", true)
    check("CDMIndex.Version() bump invalidates compiled cache", maCounts.doesSpellExist == 2)
    maNs.CDMSpellData.mapGen = maNs.CDMSpellData.mapGen + 1
    resetMaCounts()
    Missing.Sync(raidFrames[1], "raid1", raidElems, "TANK", true)
    check("CDMSpellData.mapGen bump invalidates compiled cache", maCounts.doesSpellExist == 2)

    -- Roster reshuffle: same token ('raid1'), same role, DIFFERENT UnitGUID -> MUST rebind!
    maUnitState.guidOverride = { raid1 = "Player-9999-NEW" }
    resetMaCounts()
    Missing.Sync(raidFrames[1], "raid1", raidElems, "TANK", true)
    check("same-token roster reshuffle (new UnitGUID) bypasses diff-gate and rebinds",
        maCounts.setEnabledFalse == 2 and maCounts.setUnit == 2,
        ("off=%d setUnit=%d"):format(maCounts.setEnabledFalse, maCounts.setUnit))
    -- Secret or nil UnitGUID skips diff-gate safely
    maUnitState.guidOverride = { raid1 = MakeSecret() }
    resetMaCounts()
    Missing.Sync(raidFrames[1], "raid1", raidElems, "TANK", true)
    check("secret UnitGUID skips diff-gate cleanly without throwing", maCounts.setUnit == 2)
    maUnitState.guidOverride = nil
    maUnitState.guidNilFor = "raid1"
    resetMaCounts()
    Missing.Sync(raidFrames[1], "raid1", raidElems, "TANK", true)
    check("nil UnitGUID skips diff-gate cleanly", maCounts.setUnit == 2)
    maUnitState.guidNilFor = nil
    Missing.Sync(raidFrames[1], "raid1", raidElems, "TANK", true)

    -- Interrupted SetUnit throw leaves frame incomplete; recovery Sync binds BOTH cells
    local fRec = makeHostFrame()
    Missing.Sync(fRec, "party1", raidElems, "DAMAGER", false)
    assert(fRec._quiMissingAuras.count == 2)
    resetMaCounts()
    maUnitState.setUnitThrowOnCall = 2 -- throw on second cell's SetUnit
    local okThrow = pcall(Missing.Sync, fRec, "party2", raidElems, "DAMAGER", false)
    check("interrupted SetUnit throws and leaves state incomplete",
        not okThrow and fRec._quiMissingAuras.complete == false)
    Missing.Sync(fRec, "party2", raidElems, "DAMAGER", false)
    check("recovery Sync after SetUnit throw activates BOTH cells on party2",
        fRec._quiMissingAuras.count == 2
        and fRec._quiMissingAuras[1].container.unit == "party2"
        and fRec._quiMissingAuras[2].container.unit == "party2"
        and fRec._quiMissingAuras.complete == true)

    -- Failed StyleCell (healthTint with unavailable healthBar fill) stays incomplete and retries
    local tintElem = ME.NewTrackedElement({ 55 }, "healthTint")
    tintElem.showWhenMissing = true
    local fTint = makeHostFrame()
    fTint.healthBar.GetStatusBarTexture = function() return nil end
    Missing.Sync(fTint, "party3", { tintElem }, "DAMAGER", false)
    check("failed StyleCell (nil health fill) leaves count=0 and state incomplete",
        fTint._quiMissingAuras.count == 0 and fTint._quiMissingAuras.complete == false)
    fTint.healthBar.GetStatusBarTexture = function() return "fill" end
    Missing.Sync(fTint, "party3", { tintElem }, "DAMAGER", false)
    check("restoring health fill recovers on next Sync without any event",
        fTint._quiMissingAuras.count == 1 and fTint._quiMissingAuras.complete == true)

    -- Transient nil GetSpellTexture and transient nil CDMCatalog.GetCooldownInfo NEVER cached
    local nilTexElem = ME.NewTrackedElement({ 91 }, "icon")
    nilTexElem.showWhenMissing = true
    local fNilTex = makeHostFrame()
    maSpellState.textureNilBySpell = { [91] = true }
    Missing.Sync(fNilTex, "party4", { nilTexElem }, "DAMAGER", false)
    check("transient nil GetSpellTexture displays 0 cells and stays retryable",
        fNilTex._quiMissingAuras.count == 0 and fNilTex._quiMissingAuras.complete == false)
    maSpellState.textureNilBySpell = nil
    Missing.Sync(fNilTex, "party4", { nilTexElem }, "DAMAGER", false)
    check("when GetSpellTexture becomes available, next Sync activates without any event",
        fNilTex._quiMissingAuras.count == 1 and fNilTex._quiMissingAuras.complete == true)

    local nilCatElem = ME.NewTrackedElement({ 92 }, "icon")
    nilCatElem.showWhenMissing = true
    nilCatElem.onlyMine = true
    local fNilCat = makeHostFrame()
    maSpellState.knownBySpell[92] = false
    maSpellState.cdmEntryNilInfo = { [92] = true }
    Missing.Sync(fNilCat, "party4", { nilCatElem }, "DAMAGER", false)
    check("transient nil CDMCatalog info displays 0 cells and stays retryable",
        fNilCat._quiMissingAuras.count == 0 and fNilCat._quiMissingAuras.complete == false)
    maSpellState.cdmEntryNilInfo = nil
    maSpellState.cdmKnownBySpell[92] = true
    Missing.Sync(fNilCat, "party4", { nilCatElem }, "DAMAGER", false)
    check("when CDMCatalog info becomes available, next Sync activates without any event",
        fNilCat._quiMissingAuras.count == 1 and fNilCat._quiMissingAuras.complete == true)
    maSpellState.knownBySpell[92] = nil
    maSpellState.cdmKnownBySpell[92] = nil

    -- In-place NormalizeElement spell remap AND direct in-place displayType/spells edits invalidate cleanly
    local mutElem = ME.NewTrackedElement({ 11 }, "icon")
    mutElem.showWhenMissing = true
    local fMut = makeHostFrame()
    Missing.Sync(fMut, "party1", { mutElem }, "DAMAGER", false)
    assert(fMut._quiMissingAuras[1].active.texture._tex == 500011)
    local origResolve = ME.ResolveTrackedSpellID
    ME.ResolveTrackedSpellID = function(sid) return sid == 11 and 44 or sid end
    local revBefore = ME.ElementRevision(mutElem)
    ME.NormalizeElement(mutElem)
    ME.ResolveTrackedSpellID = origResolve
    check("NormalizeElement in-place spell remap bumps ElementRevision",
        ME.ElementRevision(mutElem) > revBefore and mutElem.spells[1] == 44)
    Missing.Sync(fMut, "party1", { mutElem }, "DAMAGER", false)
    check("in-place NormalizeElement remap updates displayed icon to 500044 without configGen bump",
        fMut._quiMissingAuras[1].active.texture._tex == 500044)
    mutElem.displayType = "border"
    Missing.Sync(fMut, "party1", { mutElem }, "DAMAGER", false)
    check("direct in-place displayType='border' edit updates cell without configGen bump",
        fMut._quiMissingAuras[1].active == fMut._quiMissingAuras[1].art.border)

    -- Elements list change at unchanged configGen triggers rebind
    local altElem = ME.NewTrackedElement({ 51 }, "square")
    altElem.showWhenMissing = true
    resetMaCounts()
    Missing.Sync(fMut, "party1", { altElem }, "DAMAGER", false)
    check("elements-list change at unchanged configGen rebinds cleanly",
        maCounts.setUnit == 1 and fMut._quiMissingAuras[1].container.groups["buff1"].filters.includeSpellIDs[51] == true)

    -- Config generation bump invalidates compiled cache and re-styles
    maNs.QUI_GroupFrameAuras._configGeneration = maNs.QUI_GroupFrameAuras._configGeneration + 1
    resetMaCounts()
    Missing.Sync(raidFrames[1], "raid1", raidElems, "TANK", true)
    check("configGeneration bump recompiles and rebinds",
        maCounts.doesSpellExist == 2 and maCounts.setUnit == 2,
        ("exist=%d setUnit=%d"):format(maCounts.doesSpellExist, maCounts.setUnit))

    -- Empty elements list clears once, then O(1) no-op
    resetMaCounts()
    Missing.Sync(raidFrames[1], "raid1", {}, "TANK", true)
    check("empty elements clears active cells once",
        raidFrames[1]._quiMissingAuras.count == 0 and maCounts.setEnabledFalse == 2)
    resetMaCounts()
    Missing.Sync(raidFrames[1], "raid1", {}, "TANK", true)
    check("repeated empty elements sync is O(1) no-op", maCounts.setEnabled == 0)

    -- Missing.Clear followed by Missing.Sync rebinds cleanly
    Missing.Sync(raidFrames[1], "raid1", raidElems, "TANK", true)
    Missing.Clear(raidFrames[1])
    resetMaCounts()
    Missing.Sync(raidFrames[1], "raid1", raidElems, "TANK", true)
    check("Missing.Sync after Missing.Clear rebinds cleanly",
        raidFrames[1]._quiMissingAuras.count == 2 and maCounts.setUnit == 2)

    -- Missing.Preview is uncached/ungated so in-place edits and bottomPad changes always redraw fresh
    local prevFrame = makeHostFrame()
    local prevElem = ME.NewTrackedElement({ 10, 20 }, "icon")
    prevElem.showWhenMissing = true
    resetMaCounts()
    Missing.Preview(prevFrame, { prevElem }, "HEALER", false, 0)
    check("Missing.Preview activates 2 preview cells without AuraContainers",
        prevFrame._quiMissingAuras.count == 2 and maCounts.containersCreated == 0)
    prevElem.displayType = "border"
    resetMaCounts()
    Missing.Preview(prevFrame, { prevElem }, "HEALER", false, 0)
    check("in-place preview icon->border change redraws immediately without configGen bump",
        prevFrame._quiMissingAuras.count == 1
        and prevFrame._quiMissingAuras[1].active == prevFrame._quiMissingAuras[1].art.border)
    prevElem.displayType = "icon"
    resetMaCounts()
    Missing.Preview(prevFrame, { prevElem }, "HEALER", false, 8)
    check("bottomPad change in Missing.Preview triggers restyle", maCounts.setPoint > 0)
end

-- =============================================================================
-- Suite 7: Missing Auras — Strict Secret-Sentinel Safety (LoadInstrumented)
-- =============================================================================
print("[7] Missing Auras: Secret-Sentinel Safety (LoadInstrumented)")
do
    local secElem = ME.NewTrackedElement({ 70 }, "icon")
    secElem.showWhenMissing = true
    secElem.onlyMine = true
    local f = makeHostFrame()

    -- 1. Secret DoesSpellExist: NEVER cached, recovers on next sync without any event
    maSpellState.existsBySpell[70] = MakeSecret()
    local ok1 = pcall(Missing.Sync, f, "party1", { secElem }, "HEALER", false)
    check("secret DoesSpellExist fails closed without throwing (count=0)",
        ok1 and f._quiMissingAuras.count == 0)
    maSpellState.existsBySpell[70] = true
    resetMaCounts()
    local ok2 = pcall(Missing.Sync, f, "party1", { secElem }, "HEALER", false)
    check("secret DoesSpellExist was NOT cached (next sync re-probes & activates)",
        ok2 and f._quiMissingAuras.count == 1 and maCounts.doesSpellExist == 1,
        ("count=%d exist=%d"):format(f._quiMissingAuras.count, maCounts.doesSpellExist))

    -- 2. Secret IsSpellKnown: NEVER cached, recovers on next sync without any event
    maNs.QUI_GroupFrameAuras._configGeneration = maNs.QUI_GroupFrameAuras._configGeneration + 1
    maSpellState.knownBySpell[70] = MakeSecret()
    local ok3 = pcall(Missing.Sync, f, "party1", { secElem }, "HEALER", false)
    check("secret IsSpellKnown fails closed without throwing (count=0)",
        ok3 and f._quiMissingAuras.count == 0)
    maSpellState.knownBySpell[70] = true
    resetMaCounts()
    local ok4 = pcall(Missing.Sync, f, "party1", { secElem }, "HEALER", false)
    check("secret IsSpellKnown was NOT cached (next sync re-probes & activates)",
        ok4 and f._quiMissingAuras.count == 1 and maCounts.isSpellKnown == 1)

    -- 3. Secret CDM info.isKnown: NEVER cached
    maNs.QUI_GroupFrameAuras._configGeneration = maNs.QUI_GroupFrameAuras._configGeneration + 1
    maSpellState.knownBySpell[70] = false
    maSpellState.cdmKnownBySpell[70] = MakeSecret()
    local ok3b = pcall(Missing.Sync, f, "party1", { secElem }, "HEALER", false)
    check("secret CDM info.isKnown fails closed without throwing (count=0)",
        ok3b and f._quiMissingAuras.count == 0)
    maSpellState.cdmKnownBySpell[70] = true
    local ok4b = pcall(Missing.Sync, f, "party1", { secElem }, "HEALER", false)
    check("secret CDM info.isKnown was NOT cached (next sync recovers)",
        ok4b and f._quiMissingAuras.count == 1)
    maSpellState.knownBySpell[70] = true
    maSpellState.cdmKnownBySpell[70] = nil

    -- 4. Secret GetSpellTexture: NEVER cached, recovers on next sync without any event
    maNs.QUI_GroupFrameAuras._configGeneration = maNs.QUI_GroupFrameAuras._configGeneration + 1
    maSpellState.textureBySpell[70] = MakeSecret()
    local ok5 = pcall(Missing.Sync, f, "party1", { secElem }, "HEALER", false)
    check("secret GetSpellTexture fails closed without throwing (count=0)",
        ok5 and f._quiMissingAuras.count == 0)
    maSpellState.textureBySpell[70] = 500070
    resetMaCounts()
    local ok6 = pcall(Missing.Sync, f, "party1", { secElem }, "HEALER", false)
    check("secret GetSpellTexture was NOT cached (next sync re-probes & activates)",
        ok6 and f._quiMissingAuras.count == 1 and maCounts.getSpellTexture == 1)

    -- 5. Secret unit / role / isSelf / unit-state predicates / ApplyRange
    local okSecretUnit = pcall(Missing.Sync, f, MakeSecret(), { secElem }, "HEALER", false)
    check("secret unit in Missing.Sync does not throw and never stores secret in state.unit",
        okSecretUnit and f._quiMissingAuras.count == 0 and f._quiMissingAuras.unit == nil)

    local okSecretRole = pcall(Missing.Sync, f, "party1", { secElem }, MakeSecret(), MakeSecret())
    check("secret role/isSelf in Missing.Sync fall back safely without throwing",
        okSecretRole and f._quiMissingAuras.count == 1)

    for _, field in ipairs({ "exists", "connected", "dead", "visible", "assist", "phase" }) do
        local old = maUnitState[field]
        maUnitState[field] = MakeSecret()
        local okElig, resElig = pcall(Missing.Eligible, "party1")
        maUnitState[field] = old
        check("secret Unit predicate '" .. field .. "' in Eligible returns false without throwing",
            okElig and resElig == false)
    end

    local sRange = MakeSecret()
    resetMaCounts()
    local okRange = pcall(Missing.ApplyRange, f, sRange)
    check("secret inRange forwarded to SetAlphaFromBoolean without throwing",
        okRange and maCounts.setAlphaFromBool == 1 and f._quiMissingAuras[1].root._range == sRange)
end

-- =============================================================================
-- Suite 8: Performance Benchmarks (Priority.Assign & Missing.Sync)
-- =============================================================================
print("[8] Performance Benchmarks")
do
    -- Benchmark 1: Priority.Assign (10 debuffs x 3 strips sharing filters, 1,000 iterations)
    Priority.ClearSpellCaches()
    dpState.secrecyBySpell = {}
    dpState.importantBySpell = {}
    dpState.priorityBySpell = {}
    dpState.defaultSecrecy = 0
    dpState.defaultImportant = false
    dpState.defaultPriority = false
    dpState.assist = true

    local b1 = makeStrip("b1", 1, 2); b1.filterMode = "whitelist"; b1.whitelist = { [801] = true, [802] = true }; b1.sortRule = "IMPORTANT_ONLY"
    local b2 = makeStrip("b2", 2, 3); E.ApplyWhatToShow(b2, "dispellable"); b2.gatePriorityAura = true
    local b3 = makeStrip("b3", 3, 5) -- shares "HARMFUL" with b1
    local bPlan = Priority.Compile({ b1, b2, b3 }, "raid1")

    local bDebuffs = {}
    for i = 1, 10 do
        bDebuffs[i] = makeDebuff(i, 800 + i, {
            RAID = (i % 2 == 0),
            isBossAura = (i <= 2),
            sourceUnit = "boss1",
            dispelName = (i % 2 == 0) and "Magic" or nil,
        })
    end
    setDpAuras(bDebuffs)

    resetDpCounts()
    local t0 = os.clock()
    for _ = 1, 1000 do
        assert(Priority.Assign(bPlan, bDebuffs, "raid1"))
    end
    local assignMs = (os.clock() - t0) * 1000
    check(("Priority.Assign 10 debuffs x 3 strips x 1,000 iters (%.2f ms)"):format(assignMs),
        dpCounts.secrecy == 10 and dpCounts.important == 10 and dpCounts.priority == 5
        and dpCounts.filterOut == 20000,
        ("sec=%d imp=%d prio=%d filterOut=%d"):format(
            dpCounts.secrecy, dpCounts.important, dpCounts.priority, dpCounts.filterOut))

    -- Benchmark 2: Missing.Sync (20 raid frames x 1,000 unchanged roster refreshes)
    local mElem = ME.NewTrackedElement({ 10, 20 }, "icon")
    mElem.showWhenMissing = true
    mElem.onlyMine = true
    local mElems = { mElem }
    local mFrames = {}
    for i = 1, 20 do
        mFrames[i] = makeHostFrame()
        Missing.Sync(mFrames[i], "raid" .. i, mElems, "DAMAGER", i == 1)
    end
    resetMaCounts()
    local t1 = os.clock()
    for _ = 1, 1000 do
        for i = 1, 20 do
            Missing.Sync(mFrames[i], "raid" .. i, mElems, "DAMAGER", i == 1)
        end
    end
    local syncMs = (os.clock() - t1) * 1000
    check(("Missing.Sync 20 raid frames x 1,000 unchanged refreshes (%.2f ms)"):format(syncMs),
        maCounts.setEnabled == 0 and maCounts.doesSpellExist == 0 and maCounts.setPoint == 0,
        ("setEnabled=%d exist=%d pt=%d"):format(maCounts.setEnabled, maCounts.doesSpellExist, maCounts.setPoint))
end

-- =============================================================================
-- Suite 9: Round 3 Regressions (Normalization, Bounded Plans, Interrupted Clear,
--          Real CDMSpellData.mapGen, Malformed onlyMineSpells, Bulkhead Caster
--          Identity, Cache-Aware Comparators, Re-entrant Priority.Assign)
-- =============================================================================
print("[9] Round 3 Regressions: Normalization, Real CDM mapGen, Comparators & Safety")
do
    -- 9a. E.NormalizeElement between every Missing.Sync (the real ResolveContainerElements path!)
    --     MUST NOT defeat the diff-gate and MUST keep plan reuse + bounded cache!
    local nIcon = ME.NewTrackedElement({ 10, 20 }, "icon")
    nIcon.showWhenMissing = true
    nIcon.onlyMine = true
    nIcon.onlyMineSpells[20] = false
    local nElems = { nIcon }
    local nFrames = {}
    for i = 1, 20 do
        nFrames[i] = makeHostFrame()
        ME.NormalizeElement(nIcon)
        Missing.Sync(nFrames[i], "raid" .. i, nElems, "DAMAGER", i == 1)
    end
    local initialPlan = nFrames[2]._quiMissingAuras.plan
    resetMaCounts()
    for _ = 1, 5 do
        ME.NormalizeElement(nIcon) -- replaces nIcon.onlyMineSpells with a fresh table every call!
        for i = 1, 20 do
            Missing.Sync(nFrames[i], "raid" .. i, nElems, "DAMAGER", i == 1)
        end
    end
    check("NormalizeElement between 5x20 Missing.Sync passes preserves 0 rebinds / 0 textures / 0 alpha resets",
        maCounts.setEnabled == 0 and maCounts.getSpellTexture == 0 and maCounts.setAlphaZero == 0
        and nFrames[2]._quiMissingAuras.plan == initialPlan,
        ("setEnabled=%d tex=%d alpha0=%d"):format(maCounts.setEnabled, maCounts.getSpellTexture, maCounts.setAlphaZero))
    -- Mutating onlyMineSpells[20] + InvalidateLayout (configGen bump) invalidates and replaces the plan cleanly
    nIcon.onlyMineSpells[20] = true
    maNs.QUI_GroupFrameAuras._configGeneration = maNs.QUI_GroupFrameAuras._configGeneration + 1
    resetMaCounts()
    Missing.Sync(nFrames[2], "raid2", nElems, "DAMAGER", false)
    check("onlyMineSpells[20] policy change + configGen bump invalidates and replaces plan cleanly",
        maCounts.setUnit == 2 and nFrames[2]._quiMissingAuras.plan ~= initialPlan,
        "setUnit=" .. maCounts.setUnit)

    -- 9b. Malformed onlyMineSpells = true (non-table) skips safely without throwing
    local badMine = ME.NewTrackedElement({ 10 }, "icon")
    badMine.showWhenMissing = true
    badMine.onlyMineSpells = true
    local badFrame = makeHostFrame()
    local okBadMine = pcall(Missing.Sync, badFrame, "party1", { badMine }, "HEALER", false)
    check("malformed onlyMineSpells=true skips safely without crashing",
        okBadMine and badFrame._quiMissingAuras.count == 0)

    -- 9c. Interrupted Missing.Clear (error on 2nd cell SetEnabled(false)) marks complete=false
    --     so subsequent Sync recovers and rebinds!
    local icElem = ME.NewTrackedElement({ 10, 20 }, "icon")
    icElem.showWhenMissing = true
    local icFrame = makeHostFrame()
    Missing.Sync(icFrame, "party1", { icElem }, "HEALER", false)
    check("interrupted Clear setup: 2 cells active and complete",
        icFrame._quiMissingAuras.count == 2 and icFrame._quiMissingAuras.complete == true)
    resetMaCounts()
    maUnitState.setEnabledThrowOnCall = 2
    local okClear = pcall(Missing.Clear, icFrame)
    check("interrupted Missing.Clear threw on 2nd cell and already invalidated state.complete",
        not okClear and icFrame._quiMissingAuras.complete == false)
    resetMaCounts()
    Missing.Sync(icFrame, "party1", { icElem }, "HEALER", false)
    check("recovery Sync after interrupted Clear rebinds both cells",
        maCounts.setUnit == 2 and icFrame._quiMissingAuras.complete == true,
        "setUnit=" .. maCounts.setUnit)

    -- 9d. Real QUI_CDM/cdm/cdm_spelldata.lua RebuildSpellMaps bumps CDMSpellData.mapGen
    --     and invalidates Missing's cached candidate filter when an alias disappears!
    do
        local savedSD = maNs.CDMSpellData
        local savedCat = maNs.CDMCatalog
        local savedShared = maNs.CDMShared
        local savedSources = maNs.CDMSources
        local savedOrigTracked = maNs.AuraElements.TrackedSpellCandidates
        local aliasOn = true
        maNs.CDMShared = { IsRuntimeEnabled = function() return true end }
        maNs.CDMSources = {}
        maNs.CDMCatalog = {
            GetCooldownInfo = savedCat.GetCooldownInfo,
            RebuildBlizzardCatalogMaps = function(spellToCD, _, _, abilityToAura, auraIDsForSpell)
                spellToCD[300] = 9001
                if aliasOn then
                    abilityToAura[300] = 344
                    auraIDsForSpell[300] = { 344 }
                else
                    abilityToAura[300] = 300
                    auraIDsForSpell[300] = { 300 }
                end
            end,
        }
        maNs.CDMSpellData = nil
        setfenv(assert(loadfile("QUI_CDM/cdm/cdm_spelldata.lua")), maEnv)("QUI_CDM", maNs)
        maNs.AuraElements.TrackedSpellCandidates = origTracked
        -- Trigger initial map build via GetAuraIDsForSpell
        maNs.CDMSpellData:GetAuraIDsForSpell(300)
        local genBefore = maNs.CDMSpellData.mapGen
        local cdmElem = ME.NewTrackedElement({ 300 }, "icon")
        cdmElem.spells = { 300 }
        cdmElem.showWhenMissing = true
        local cdmFrame = makeHostFrame()
        Missing.Sync(cdmFrame, "party1", { cdmElem }, "HEALER", false)
        local filtersBefore = cdmFrame._quiMissingAuras[1].container.groups["buff1"].filters
        check("real CDMSpellData mapGen populated and alias 344 included in Missing filter",
            genBefore >= 1 and filtersBefore.includeSpellIDs[344] == true)
        -- Remove alias and trigger real CDMSpellData:ReconcileAllContainers()
        aliasOn = false
        maNs.CDMSpellData:ReconcileAllContainers()
        check("real CDMSpellData:ReconcileAllContainers bumps mapGen",
            maNs.CDMSpellData.mapGen > genBefore)
        Missing.Sync(cdmFrame, "party1", { cdmElem }, "HEALER", false)
        local filtersAfter = cdmFrame._quiMissingAuras[1].container.groups["buff1"].filters
        check("real CDMSpellData mapGen bump invalidates Missing cache and drops removed alias 344",
            filtersAfter.includeSpellIDs[344] == nil and filtersAfter.includeSpellIDs[300] == true)
        maNs.CDMSpellData = savedSD
        maNs.CDMCatalog = savedCat
        maNs.CDMShared = savedShared
        maNs.CDMSources = savedSources
        maNs.AuraElements.TrackedSpellCandidates = savedOrigTracked
    end

    -- 9e. Throwing GetUnitName / UnitClassBase inside ResolveStripCasterIdentity never escapes bulkhead
    do
        local savedGetName = dpEnv.GetUnitName
        local savedGetClass = dpEnv.UnitClassBase
        local s1 = makeStrip("c1", 1, 1)
        local s2 = makeStrip("c2", 2, 2)
        s2.casterName = { showRealmName = false, useClassColors = true }
        local frame = makeMockFrame()
        local c1, c2 = makeMockFrame(frame), makeMockFrame(frame)
        c1.shown, c2.shown = true, true
        local plan = Priority.Compile({ s1, s2 }, "raid1")
        plan.unit = "raid1"
        plan[1].container, plan[2].container = c1, c2
        frame._quiDebuffPriority = plan
        local debuffs = {
            makeDebuff(1, 901, { sourceUnit = "boss1" }),
            makeDebuff(2, 902, { sourceUnit = "boss1" }),
        }
        setDpAuras(debuffs)
        local cache = { hasFullScan = true, debuffs = debuffs }
        dpEnv.GetUnitName = function() return "Boss" end
        dpEnv.UnitClassBase = function() return "WARRIOR" end
        Priority.Update(frame, "raid1", cache)
        check("casterName setup: custom strip drawn and native container hidden",
            plan[2].drawn == true and c2.shown == false)
        -- Now make GetUnitName throw (simulating Blizzard NameUtil truth-testing secret surname)
        dpEnv.GetUnitName = function() error("attempt to compare a secret value") end
        local okUpdate = pcall(Priority.Update, frame, "raid1", cache)
        check("throwing GetUnitName in ResolveStripCasterIdentity stays inside bulkhead (no escape)",
            okUpdate == true and plan[2]._lastCount == nil)
        dpEnv.GetUnitName = function() return "Boss" end
        dpEnv.UnitClassBase = function() error("attempt to compare a secret value") end
        local okUpdate2 = pcall(Priority.Update, frame, "raid1", cache)
        check("throwing UnitClassBase in ResolveStripCasterIdentity stays inside bulkhead",
            okUpdate2 == true and plan[2]._lastCount == nil)
        dpEnv.GetUnitName = savedGetName
        dpEnv.UnitClassBase = savedGetClass
    end

    -- 9f. Cache-aware comparators match real Blizzard AuraUtil ordering across ALL 8 sort rules
    --     AND perform ZERO Blizzard API calls during table.sort!
    do
        local blzSrc = assert(io.open("tests/framexml/Interface/AddOns/Blizzard_FrameXMLUtil/AuraUtil.lua")):read("*a")
        local pStart = assert(blzSrc:find("local function IsAuraFromPlayer", 1, true))
        local pEnd = assert(blzSrc:find("AuraUtil.AuraFilters =", pStart, true))
        local realAuraUtil = { IsPriorityDebuff = dpEnv.AuraUtil.IsPriorityDebuff }
        local blzEnv = setmetatable({
            AuraUtil = realAuraUtil,
            UnitIsUnit = dpEnv.UnitIsUnit,
            C_Spell = dpEnv.C_Spell,
        }, { __index = _G })
        assert(setfenv(assert(loadstring(blzSrc:sub(pStart, pEnd - 1))), blzEnv))()

        local savedAuraUtil = dpEnv.AuraUtil
        dpEnv.AuraUtil = realAuraUtil

        local sampleDebuffs = {
            makeDebuff(1, 911, { sourceUnit = "boss1", isPriorityAura = false, canApplyAura = false, expirationTime = 30, name = "Zebra", debuffType = 2 }),
            makeDebuff(2, 912, { sourceUnit = "player", isPriorityAura = false, canApplyAura = true, expirationTime = 15, name = "Alpha", debuffType = 1 }),
            makeDebuff(3, 913, { sourceUnit = "boss1", isPriorityAura = true, canApplyAura = false, expirationTime = 0, name = "Middle", debuffType = 2 }),
            makeDebuff(4, 914, { sourceUnit = "player", isPriorityAura = true, canApplyAura = false, expirationTime = 25, name = "Beta", debuffType = 1 }),
            makeDebuff(5, 915, { sourceUnit = "boss2", isPriorityAura = false, canApplyAura = true, expirationTime = 10, name = "Gamma", debuffType = 3 }),
            makeDebuff(6, 916, { sourceUnit = nil, isPriorityAura = false, canApplyAura = false, expirationTime = 0, name = "Delta", debuffType = 2 }),
        }
        Priority.ClearSpellCaches()
        dpState.importantBySpell = { [911] = false, [912] = true, [913] = true, [914] = false, [915] = true, [916] = false }
        setDpAuras(sampleDebuffs)

        local ruleToBlz = {
            DEFAULT = "DefaultAuraCompare",
            EXPIRY = "ExpirationAuraCompare",
            EXPIRY_ONLY = "ExpirationOnlyAuraCompare",
            NAME = "NameAuraCompare",
            NAME_ONLY = "NameOnlyAuraCompare",
            IMPORTANT_ONLY = "ImportantOnlyAuraCompare",
            BIG_DEFENSIVE = "BigDefensiveAuraCompare",
            UF_DEBUFF = "UnitFrameDebuffComparator",
        }
        local allMatch = true
        for ruleName, blzMethod in pairs(ruleToBlz) do
            for _, rev in ipairs({ false, true }) do
                local st1 = makeStrip("ord1", 1, 6); st1.sortRule = ruleName; st1.sortReverse = rev
                local st2 = makeStrip("ord2", 2, 6)
                local p = Priority.Compile({ st1, st2 }, "raid1")
                assert(Priority.Assign(p, sampleDebuffs, "raid1"))
                local expected = { unpack(sampleDebuffs) }
                local blzCmp = realAuraUtil[blzMethod]
                table.sort(expected, rev and function(a, b) return blzCmp(b, a) end or blzCmp)
                for i = 1, #expected do
                    if p[1].matches[i].auraInstanceID ~= expected[i].auraInstanceID then
                        allMatch = false
                        break
                    end
                end
            end
        end
        check("cache-aware comparators match real Blizzard AuraUtil across all 8 sort rules (normal & reverse)",
            allMatch)

        -- Verify IMPORTANT_ONLY over 10 debuffs x 200 passes makes ONLY 10 IsSpellImportant calls (NOT 2,010!)
        Priority.ClearSpellCaches()
        local impDebuffs = {}
        for i = 1, 10 do
            dpState.importantBySpell[950 + i] = (i % 2 == 0)
            impDebuffs[i] = makeDebuff(i, 950 + i, { sourceUnit = "boss1" })
        end
        setDpAuras(impDebuffs)
        local imp1 = makeStrip("imp1", 1, 10); imp1.sortRule = "IMPORTANT_ONLY"
        local imp2 = makeStrip("imp2", 2, 10)
        local impPlan = Priority.Compile({ imp1, imp2 }, "raid1")
        resetDpCounts()
        for _ = 1, 200 do
            assert(Priority.Assign(impPlan, impDebuffs, "raid1"))
        end
        check("IMPORTANT_ONLY comparator uses spellImportantCache (10 IsSpellImportant calls across 200 sorts, not 2010)",
            dpCounts.important == 10, "got " .. dpCounts.important)

        -- Verify DEFAULT comparator uses sourceCache (2 unique sources = 2 UnitIsUnit calls per pass, 0 in sort)
        local def1 = makeStrip("def1", 1, 6); def1.sortRule = "DEFAULT"
        local def2 = makeStrip("def2", 2, 6)
        local defPlan = Priority.Compile({ def1, def2 }, "raid1")
        setDpAuras(sampleDebuffs)
        resetDpCounts()
        assert(Priority.Assign(defPlan, sampleDebuffs, "raid1"))
        -- sampleDebuffs has 3 distinct non-nil sourceUnits: boss1, player, boss2
        check("DEFAULT comparator memoizes UnitIsUnit per unique source (3 calls for 6 auras, 0 in sort)",
            dpCounts.unitIsUnit == 3, "got " .. dpCounts.unitIsUnit)

        dpEnv.AuraUtil = savedAuraUtil
    end

    -- 9g. Re-entrant Priority.Assign on the same plan is rejected BEFORE modifying shared scratch
    do
        local r1 = makeStrip("re1", 1, 3)
        local r2 = makeStrip("re2", 2, 3)
        local rPlan = Priority.Compile({ r1, r2 }, "raid1")
        local rDebuffs = {
            makeDebuff(1, 971, { sourceUnit = "boss1" }),
            makeDebuff(2, 972, { sourceUnit = "player" }),
            makeDebuff(3, 973, { sourceUnit = "boss1" }),
        }
        local nestedResult = nil
        local calls = 0
        local okOuter, resOuter = pcall(Priority.Assign, rPlan, rDebuffs, "raid1", function()
            calls = calls + 1
            if calls == 2 then
                nestedResult = Priority.Assign(rPlan, { rDebuffs[1] }, "raid1", function() return true end)
            end
            return true
        end)
        check("re-entrant Priority.Assign returns false without corrupting outer queue/matches",
            okOuter and resOuter == true and nestedResult == false and #rPlan[1].matches == 3,
            ("ok=%s res=%s nested=%s count=%d"):format(
                tostring(okOuter), tostring(resOuter), tostring(nestedResult), #rPlan[1].matches))
    end
end

-- =============================================================================
-- Suite 10: Round 4 Regressions (Incomplete Render Snapshot Suppression,
--           Empty CDM Catalog mapGen Stability, Nested Priority.Update Guard,
--           Failed Alias Lookup Retryability, Weak-Keyed compiledElementsLive GC)
-- =============================================================================
print("[10] Round 4 Regressions: Render Completeness, Empty CDM, Nested Update, Alias Recovery & GC")
do
    -- 10a. Incomplete render (failed duration lookup / secret dispel color) suppresses strip snapshot
    do
        Priority.ClearSpellCaches()
        dpState.secrecyBySpell = {}
        dpState.defaultSecrecy = 0
        dpState.assist = true
        local s1 = makeStrip("inc1", 1, 1); E.ApplyWhatToShow(s1, "boss")
        local s2 = makeStrip("inc2", 2, 3)
        local fInc = makeMockFrame()
        local pInc = Priority.Compile({ s1, s2 }, "raid1")
        pInc.unit = "raid1"
        pInc[1].container = makeMockFrame(fInc)
        pInc[2].container = makeMockFrame(fInc)
        fInc._quiDebuffPriority = pInc

        local incDebuffs = {
            makeDebuff(1, 101, { isBossAura = true, sourceUnit = "boss1", dispelName = "Magic" }),
            makeDebuff(2, 102, { sourceUnit = "boss1", dispelName = "Magic" }),
        }
        setDpAuras(incDebuffs)
        local cacheInc = { hasFullScan = true, incompleteDebuffs = false, debuffs = incDebuffs }

        local savedDisp = dpNs.QUI_GroupFrameAuraRender.Dispatch
        local savedRel = dpNs.QUI_GroupFrameAuraRender.Release
        local dispCalls = 0
        local returnComplete = false
        dpNs.QUI_GroupFrameAuraRender.Dispatch = function()
            dispCalls = dispCalls + 1
            return returnComplete
        end
        dpNs.QUI_GroupFrameAuraRender.Release = function() end

        Priority.Update(fInc, "raid1", cacheInc, false)
        check("incomplete render still draws strip once but suppresses snapshot (_lastCount == nil)",
            dispCalls == 1 and pInc[2].drawn == true and pInc[2]._lastCount == nil,
            ("calls=%d drawn=%s lastCount=%s"):format(dispCalls, tostring(pInc[2].drawn), tostring(pInc[2]._lastCount)))

        -- Second identical update MUST redraw because previous render was incomplete; now returns complete=true
        returnComplete = true
        Priority.Update(fInc, "raid1", cacheInc, false)
        check("recovery update after incomplete render redraws and records snapshot",
            dispCalls == 2 and pInc[2]._lastCount == 1,
            ("calls=%d lastCount=%s"):format(dispCalls, tostring(pInc[2]._lastCount)))

        -- Third identical update IS suppressed by snapshot
        Priority.Update(fInc, "raid1", cacheInc, false)
        check("third identical update after complete render hits snapshot (0 extra Dispatch)",
            dispCalls == 2, "calls=" .. dispCalls)

        dpNs.QUI_GroupFrameAuraRender.Dispatch = savedDisp
        dpNs.QUI_GroupFrameAuraRender.Release = savedRel

        -- Also verify REAL groupframes_aura_render.lua RenderIcon returns false on failed duration & secret dispel color!
        local rEnv = setmetatable({}, { __index = _G })
        rEnv._G = rEnv
        rEnv.issecretvalue = _G.issecretvalue
        rEnv.GetTime = function() return 100 end
        rEnv.InCombatLockdown = function() return false end
        rEnv.UnitExists = function() return true end
        rEnv.GetUnitName = function() return "Caster" end
        rEnv.UnitClassBase = function() return "MAGE" end
        local throwDur = false
        local secretDispel = false
        local durObjMock = { _mock = true }
        rEnv.C_UnitAuras = {
            GetAuraDuration = function()
                if throwDur then error("transient GetAuraDuration fail") end
                return durObjMock
            end,
            GetAuraDispelTypeColor = function()
                if secretDispel then return SecretSentinel.MakeSecretSentinel() end
                return { GetRGBA = function() return 0.2, 0.6, 1, 1 end }
            end,
        }
        local function makeRenderFrame()
            local noopFn = function() end
            local methodFallback = {
                __index = function(_, k)
                    if type(k) == "string" and k:match("^[A-Z]") then
                        return noopFn
                    end
                    return nil
                end,
            }
            local rf = setmetatable({ _shown = false, _level = 1 }, methodFallback)
            function rf:Show() self._shown = true end
            function rf:Hide() self._shown = false end
            function rf:IsShown() return self._shown end
            function rf:SetShown(v) self._shown = v == true end
            function rf:GetWidth() return 18 end
            function rf:GetHeight() return 18 end
            function rf:SetFrameLevel(l) self._level = l end
            function rf:GetFrameLevel() return self._level end
            function rf:GetRegions() return nil end
            function rf:CreateTexture()
                local t = setmetatable({ _shown = false }, methodFallback)
                function t:Show() self._shown = true end
                function t:Hide() self._shown = false end
                function t:IsShown() return self._shown end
                return t
            end
            function rf:CreateFontString()
                local fs = setmetatable({ _shown = false }, methodFallback)
                function fs:Show() self._shown = true end
                function fs:Hide() self._shown = false end
                return fs
            end
            return rf
        end
        rEnv.CreateFrame = function() return makeRenderFrame() end
        local rNs = {
            Helpers = {
                IsSecretValue = function(v) return _G.issecretvalue(v) end,
                SafeValue = function(v, fb) if _G.issecretvalue(v) or v == nil then return fb end return v end,
                SafeToNumber = function(v, fb) return type(v) == "number" and v or fb end,
                GetSkinBorderColor = function() return 0, 0, 0, 1 end,
                ApplyCooldownSwipeStyle = function() end,
                ApplyCooldownFromAura = function() return true end,
            },
            SafeCall = function(_, fn, ...) return pcall(fn, ...) end,
            SafeCallMethodIfPresent = function(_, obj, m, ...) if obj and obj[m] then return pcall(obj[m], obj, ...) end end,
            QUI_GroupFrameAuras = { _configGeneration = 1 },
            QUI_GroupFrameAuraBorderCurve = function() return { _curve = true } end,
            QUI_GroupFrameIconLayout = {
                StripSlot = function() return "TOPLEFT", 0, 0 end,
                CalculateSlotOffset = function() return 0, 0 end,
            },
            QUI_GroupFrames = {
                GetFrameUnit = function(f) return f.unit end,
                CHROME_LEVELS = { AURA_HOST = 10 },
            },
            SkinBase = { ApplyPixelBackdrop = function() end },
            AuraSkin = {},
            AuraGlue = { ElementProfile = function(el) return el end },
        }
        local realRender = setfenv(assert(loadfile("QUI_GroupFrames/groupframes/groupframes_aura_render.lua")), rEnv)("QUI_GroupFrames", rNs)
        local rHost = makeRenderFrame()
        rHost.unit = "raid1"
        rHost._isRaid = true
        rHost._quiDebuffPriority = pInc
        local rStrip = makeStrip("rReal1", 1, 3)
        rStrip.swipeStyle = "horizontal"
        local rAuras = { makeDebuff(1, 101, { sourceUnit = "boss1", dispelName = "Magic", duration = 12, expirationTime = 112 }) }

        throwDur = true
        secretDispel = false
        local okDur = realRender:RenderIcon(rHost, rStrip, rAuras)
        check("real RenderIcon returns false (incomplete) when GetAuraDuration throws for linear swipe",
            okDur == false, "got " .. tostring(okDur))

        throwDur = false
        secretDispel = true
        local okBorder = realRender:RenderIcon(rHost, rStrip, rAuras)
        check("real RenderIcon returns false (incomplete) when GetAuraDispelTypeColor returns secret",
            okBorder == false, "got " .. tostring(okBorder))

        throwDur = false
        secretDispel = false
        local okClean = realRender:RenderIcon(rHost, rStrip, rAuras)
        check("real RenderIcon returns true (complete) once duration and dispel color recover",
            okClean == true, "got " .. tostring(okClean))
    end

    -- 10b. Empty CDM catalog does NOT bump mapGen across 20 unchanged Missing.Sync frames
    do
        local savedSD = maNs.CDMSpellData
        local savedCat = maNs.CDMCatalog
        local savedShared = maNs.CDMShared
        local savedSources = maNs.CDMSources
        local savedTracked = maNs.AuraElements.TrackedSpellCandidates
        local catPopulated = false
        maNs.CDMShared = { IsRuntimeEnabled = function() return true end }
        maNs.CDMSources = {}
        maNs.CDMCatalog = {
            GetCooldownInfo = savedCat.GetCooldownInfo,
            RebuildBlizzardCatalogMaps = function(spellToCD, _, _, abilityToAura, auraIDsForSpell)
                if not catPopulated then return end
                spellToCD[300] = 9001
                abilityToAura[300] = 344
                auraIDsForSpell[300] = { 344 }
            end,
        }
        maNs.CDMSpellData = nil
        setfenv(assert(loadfile("QUI_CDM/cdm/cdm_spelldata.lua")), maEnv)("QUI_CDM", maNs)
        maNs.AuraElements.TrackedSpellCandidates = origTracked

        local eEmpty = ME.NewTrackedElement({ 300 }, "icon")
        eEmpty.showWhenMissing = true
        local emptyFrames = {}
        for i = 1, 20 do
            emptyFrames[i] = makeHostFrame()
            Missing.Sync(emptyFrames[i], "raid" .. i, { eEmpty }, "DAMAGER", i == 1)
        end
        local genAfterInit = maNs.CDMSpellData.mapGen or 0
        resetMaCounts()
        for i = 1, 20 do
            -- Also call GetAuraIDsForSpell directly like NormalizeElement does on empty catalog
            maNs.CDMSpellData:GetAuraIDsForSpell(300)
            Missing.Sync(emptyFrames[i], "raid" .. i, { eEmpty }, "DAMAGER", i == 1)
        end
        check("empty CDM catalog keeps mapGen stable (0 bumps, 0 rebinds, 0 alpha resets across 20 frames)",
            (maNs.CDMSpellData.mapGen or 0) == genAfterInit
            and maCounts.setUnit == 0 and maCounts.setAlphaZero == 0 and maCounts.setEnabled == 0,
            ("gen=%d->%d setUnit=%d alpha0=%d setEnabled=%d"):format(
                genAfterInit, maNs.CDMSpellData.mapGen or 0,
                maCounts.setUnit, maCounts.setAlphaZero, maCounts.setEnabled))

        -- When catalog data later arrives, lazy GetAuraIDsForSpell rebuild DOES bump mapGen and Missing picks up alias 344!
        catPopulated = true
        maNs.CDMSpellData:GetAuraIDsForSpell(300)
        resetMaCounts()
        Missing.Sync(emptyFrames[1], "raid1", { eEmpty }, "DAMAGER", true)
        local cf = emptyFrames[1]._quiMissingAuras[1].container.groups["buff1"].filters.includeSpellIDs
        check("populated CDM catalog bumps mapGen and Missing picks up alias 344",
            (maNs.CDMSpellData.mapGen or 0) == genAfterInit + 1 and cf[344] == true,
            ("gen=%d has344=%s"):format(maNs.CDMSpellData.mapGen or 0, tostring(cf[344])))

        maNs.CDMSpellData = savedSD
        maNs.CDMCatalog = savedCat
        maNs.CDMShared = savedShared
        maNs.CDMSources = savedSources
        maNs.AuraElements.TrackedSpellCandidates = savedTracked
        Missing.InvalidateSpells()
    end

    -- 10c. Nested Priority.Update while plan._assigning is true does NOT call Restore or wipe outer scratch
    do
        Priority.ClearSpellCaches()
        dpState.secrecyBySpell = {}
        dpState.defaultSecrecy = 0
        dpState.assist = true
        local ns1 = makeStrip("nu1", 1, 1); E.ApplyWhatToShow(ns1, "boss")
        local ns2 = makeStrip("nu2", 2, 3)
        local fNU = makeMockFrame()
        local pNU = Priority.Compile({ ns1, ns2 }, "raid1")
        pNU.unit = "raid1"
        local restoredCount = 0
        pNU[1].container = makeMockFrame(fNU)
        pNU[2].container = makeMockFrame(fNU)
        local origShow2 = pNU[2].container.Show
        pNU[2].container.Show = function(self)
            restoredCount = restoredCount + 1
            return origShow2(self)
        end
        fNU._quiDebuffPriority = pNU
        local nuDebuffs = {
            makeDebuff(1, 101, { isBossAura = true, sourceUnit = "boss1" }),
            makeDebuff(2, 102, { sourceUnit = "player" }),
            makeDebuff(3, 104, { sourceUnit = "boss1" }),
        }
        setDpAuras(nuDebuffs)
        local cacheNU = { hasFullScan = true, incompleteDebuffs = false, debuffs = nuDebuffs }
        -- First pass sets strip 2 drawn = true and hides container 2
        Priority.Update(fNU, "raid1", cacheNU, false)
        restoredCount = 0
        -- Trigger nested Priority.Update mid-Assign via filter hook
        local origFilterOut = dpEnv.C_UnitAuras.IsAuraFilteredOutByInstanceID
        local nestedFired = false
        dpEnv.C_UnitAuras.IsAuraFilteredOutByInstanceID = function(...)
            if not nestedFired then
                nestedFired = true
                Priority.Update(fNU, "raid1", cacheNU, false)
            end
            return origFilterOut(...)
        end
        -- Force re-run with updated aura
        nuDebuffs[2].expirationTime = 999
        Priority.Update(fNU, "raid1", cacheNU, false)
        dpEnv.C_UnitAuras.IsAuraFilteredOutByInstanceID = origFilterOut
        check("nested Priority.Update during active Assign skips Restore and preserves outer matches",
            nestedFired and restoredCount == 0 and #pNU[1].matches == 1 and #pNU[2].matches == 2,
            ("nested=%s restored=%d m1=%d m2=%d"):format(
                tostring(nestedFired), restoredCount, #pNU[1].matches, #pNU[2].matches))
    end

    -- 10d. Failed CDM alias lookup marks element retryable (state.complete == false) and recovers alias 12
    do
        local savedSD = maNs.CDMSpellData
        local savedTracked = maNs.AuraElements.TrackedSpellCandidates
        local failLookup = true
        maNs.CDMSpellData = {
            mapGen = 1,
            GetAuraIDsForSpell = function(_, sid)
                if failLookup then error("transient CDM lookup error") end
                if sid == 10 then return { 12 } end
                return nil
            end,
        }
        maNs.AuraElements.TrackedSpellCandidates = origTracked
        Missing.InvalidateSpells()
        local fAlias = makeHostFrame()
        local eAlias = ME.NewTrackedElement({ 10 }, "icon")
        eAlias.showWhenMissing = true
        Missing.Sync(fAlias, "party1", { eAlias }, "HEALER", false)
        check("failed CDM lookup leaves state.complete == false so compiled cache is NOT poisoned",
            fAlias._quiMissingAuras.complete == false,
            "complete=" .. tostring(fAlias._quiMissingAuras.complete))
        failLookup = false
        Missing.Sync(fAlias, "party1", { eAlias }, "HEALER", false)
        local inc = fAlias._quiMissingAuras[1].container.groups["buff1"].filters.includeSpellIDs
        check("recovery Sync after transient CDM failure resolves alias 12 and marks complete == true",
            fAlias._quiMissingAuras.complete == true and inc[12] == true,
            ("complete=%s has12=%s"):format(tostring(fAlias._quiMissingAuras.complete), tostring(inc[12])))
        maNs.CDMSpellData = savedSD
        maNs.AuraElements.TrackedSpellCandidates = savedTracked
        Missing.InvalidateSpells()
    end

    -- 10e. Weak-keyed compiledElementsLive GCs 1,000 discarded distinct source elements without invalidation
    do
        local weakSrc = setmetatable({}, { __mode = "v" })
        local fGC = makeHostFrame()
        for i = 1, 1000 do
            local el = ME.NewTrackedElement({ 10 }, "icon")
            el.showWhenMissing = true
            weakSrc[i] = el
            Missing.Sync(fGC, "party1", { el }, "HEALER", false)
        end
        Missing.Clear(fGC)
        collectgarbage("collect")
        collectgarbage("collect")
        local alive = 0
        for i = 1, 1000 do
            if weakSrc[i] ~= nil then alive = alive + 1 end
        end
        -- At most the 8 bounded plans in rolePlanLive may still hold recent elements;
        -- compiledElementsLive MUST NOT retain all 1,000!
        check("weak-keyed compiledElementsLive releases discarded source elements on GC (alive <= 8)",
            alive <= 8, "alive=" .. alive .. "/1000")
    end
end

-- =============================================================================
-- Suite 11: Round 5 Regressions (Cooldown Failure/Restrict/Permanent/Fallback,
--           Caster Secret Race, Scoped Element Revision, O(1) Missing Gate,
--           Populated->Empty CDM mapGen, Resolver-Only Failure & Linear Nil Dur)
-- =============================================================================
print("[11] Round 5 Regressions: Cooldown/Caster Completeness, Scoped ElemRev & O(1) Gate")
do
    -- 11a + 11c + Opus mutants (1) & (2): real groupframes_aura_render.lua completeness checks
    do
        local canMutate = true
        local applyCooldownReturn = true
        local clearCooldownReturn = true
        local getDurMode = "ok" -- "ok" | "nil" | "throw"
        local dispelColorMode = "ok" -- "ok" | "throw"
        local casterNameCall = 0
        local casterNameSecretFirst = false
        local casterClassCall = 0
        local casterClassSecretFirst = false
        local function makeR11Frame()
            local noopFn = function() end
            local methodFallback = {
                __index = function(_, k)
                    if type(k) == "string" and k:match("^[A-Z]") then return noopFn end
                    return nil
                end,
            }
            local rf = setmetatable({ _shown = false, _level = 1 }, methodFallback)
            function rf:Show() self._shown = true end
            function rf:Hide() self._shown = false end
            function rf:IsShown() return self._shown end
            function rf:SetShown(v) self._shown = v == true end
            function rf:GetWidth() return 18 end
            function rf:GetHeight() return 18 end
            function rf:SetFrameLevel(l) self._level = l end
            function rf:GetFrameLevel() return self._level end
            function rf:GetRegions() return nil end
            function rf:CreateTexture()
                local t = setmetatable({ _shown = false }, methodFallback)
                function t:Show() self._shown = true end
                function t:Hide() self._shown = false end
                function t:IsShown() return self._shown end
                return t
            end
            function rf:CreateFontString()
                local fs = setmetatable({ _shown = false }, methodFallback)
                function fs:Show() self._shown = true end
                function fs:Hide() self._shown = false end
                return fs
            end
            return rf
        end
        local rEnv
        rEnv = setmetatable({
            CreateFrame = function()
                local f = makeR11Frame()
                f.SetCooldownFromDurationObject = function() return true end
                f.SetCooldown = function() end
                f.Clear = function() end
                return f
            end,
            GetTime = function() return 100 end,
            InCombatLockdown = function() return false end,
            issecretvalue = _G.issecretvalue,
            canaccesstable = function() return true end,
            GetUnitName = function(u)
                casterNameCall = casterNameCall + 1
                if casterNameSecretFirst and casterNameCall == 1 then
                    return SecretSentinel.MakeSecretSentinel("casterName")
                end
                return u == "boss1" and "BossOne" or "PlayerOne"
            end,
            UnitClassBase = function()
                casterClassCall = casterClassCall + 1
                if casterClassSecretFirst and casterClassCall == 1 then
                    return SecretSentinel.MakeSecretSentinel("casterClass")
                end
                return "PRIEST"
            end,
            RAID_CLASS_COLORS = { PRIEST = { r = 1, g = 1, b = 1 } },
            C_UnitAuras = {
                GetAuraDuration = function()
                    if getDurMode == "throw" then error("duration boom") end
                    if getDurMode == "nil" then return nil end
                    return { GetRemainingDuration = function() return 5 end }
                end,
                GetAuraDispelTypeColor = function()
                    if dispelColorMode == "throw" then error("dispel boom") end
                    return { r = 0.2, g = 0.6, b = 1.0, a = 1, GetRGBA = function() return 0.2, 0.6, 1.0, 1 end }
                end,
            },
            Enum = { StatusBarTimerDirection = { RemainingTime = 1 }, StatusBarInterpolation = { Immediate = 0 } },
        }, { __index = _G })
        rEnv._G = rEnv

        local rNs = {
            Helpers = {
                IsSecretValue = _G.issecretvalue,
                SafeValue = function(v, fb) if _G.issecretvalue(v) then return fb end return v end,
                SafeToNumber = function(v, fb) return type(v) == "number" and v or fb end,
                GetSkinBorderColor = function() return 0, 0, 0, 1 end,
                ApplyFontWithFallback = function() end,
                ApplyCooldownSwipeStyle = function() end,
                CanMutateCooldown = function() return canMutate end,
                ApplyCooldownFromAura = function() return applyCooldownReturn end,
                ClearCooldown = function() return clearCooldownReturn end,
                GetProfile = function() return {} end,
            },
            SkinBase = { ApplyPixelBackdrop = function() end },
            LSM = { Fetch = function() return nil end },
            SafeCall = function(_, fn, ...) return pcall(fn, ...) end,
            SafeCallMethod = function(_, obj, m, ...) return pcall(obj[m], obj, ...) end,
            SafeCallMethodIfPresent = function(_, obj, m, ...) if obj and obj[m] then return pcall(obj[m], obj, ...) end end,
            QUI_GroupFrames = { GetFrameUnit = function(f) return f.unit end, CHROME_LEVELS = { AURA_HOST = 10 } },
            QUI_GroupFrameAuras = { _configGeneration = 1 },
            QUI_GroupFrameAuraBorderCurve = function() return { _curve = true } end,
            QUI_GroupFrameIconLayout = {
                StripSlot = function() return "TOPLEFT", 0, 0 end,
                CalculateSlotOffset = function() return 0, 0 end,
            },
            AuraGlue = { AurasAreSecret = function() return false end, ElementProfile = function(el) return el end },
            AuraSkin = {},
            AuraElements = ME,
        }
        local chunk = assert(loadfile("QUI_GroupFrames/groupframes/groupframes_aura_render.lua"))
        setfenv(chunk, rEnv)
        chunk("QUI_GroupFrames", rNs)
        local R = rNs.QUI_GroupFrameAuraRender
        local fR = makeR11Frame()
        fR.unit = "raid1"
        fR._isRaid = true
        local stripEl = makeStrip("r5_strip", 1, 3)
        stripEl.swipeStyle = "horizontal"
        stripEl.hideSwipe = false
        stripEl.dispelBorderMode = "all"
        stripEl.casterName = { show = true, useClassColors = true, color = { 1, 1, 1 } }
        stripEl._priorityStrip = true
        -- Build real priority strip icons
        local timedAura = {
            auraInstanceID = 701, icon = 123, duration = 10, expirationTime = 110,
            applications = 1, sourceUnit = "boss1", dispelName = "Magic", spellId = 5001,
        }
        local permAura = {
            auraInstanceID = 702, icon = 123, duration = 0, expirationTime = 0,
            applications = 1, sourceUnit = "boss1", dispelName = "Magic", spellId = 5002,
        }
        local nilDurAura = {
            auraInstanceID = 703, icon = 123, duration = nil, expirationTime = nil,
            applications = 1, sourceUnit = "boss1", dispelName = "Magic", spellId = 5003,
        }

        -- Baseline complete timed render
        check("baseline complete timed render returns true", R:RenderIcon(fR, stripEl, { timedAura }) == true)
        -- Permanent aura (dur=0, exp=0): ApplyCooldownFromAura returns false, ClearCooldown returns true -> COMPLETE!
        applyCooldownReturn = false
        clearCooldownReturn = true
        check("permanent aura (dur=0, exp=0) with successful ClearCooldown returns complete=true",
            R:RenderIcon(fR, stripEl, { permAura }) == true)
        -- Permanent aura with failed ClearCooldown -> complete=false!
        clearCooldownReturn = false
        check("permanent aura with failed ClearCooldown returns complete=false",
            R:RenderIcon(fR, stripEl, { permAura }) == false)
        clearCooldownReturn = true
        -- Failed radial write on timed aura -> complete=false!
        applyCooldownReturn = false
        check("failed ApplyCooldownFromAura on timed aura returns complete=false",
            R:RenderIcon(fR, stripEl, { timedAura }) == false)
        -- Successful numeric fallback (ApplyCooldownFromAura returns true) -> complete=true!
        applyCooldownReturn = true
        check("successful numeric fallback (ApplyCooldownFromAura=true) returns complete=true",
            R:RenderIcon(fR, stripEl, { timedAura }) == true)
        -- Combat-restricted CanMutateCooldown=false on timed AND nil-dur aura -> complete=false!
        canMutate = false
        check("restricted CanMutateCooldown=false on timed aura returns complete=false",
            R:RenderIcon(fR, stripEl, { timedAura }) == false)
        check("restricted CanMutateCooldown=false on nil-dur aura returns complete=false",
            R:RenderIcon(fR, stripEl, { nilDurAura }) == false)
        canMutate = true
        -- Failed ClearCooldown on nil-dur aura -> complete=false!
        clearCooldownReturn = false
        check("failed ClearCooldown on nil-dur aura returns complete=false",
            R:RenderIcon(fR, stripEl, { nilDurAura }) == false)
        clearCooldownReturn = true
        -- Opus mutant (1): ApplyDebuffTypeBorder pcall throw -> complete=false!
        dispelColorMode = "throw"
        check("ApplyDebuffTypeBorder throw returns complete=false",
            R:RenderIcon(fR, stripEl, { timedAura }) == false)
        dispelColorMode = "ok"
        -- Opus mutant (2): ApplyLinearSwipe ok=true, durObj=nil on nonzero duration -> complete=false!
        getDurMode = "nil"
        check("ApplyLinearSwipe ok=true with nil durObj on nonzero duration returns complete=false",
            R:RenderIcon(fR, stripEl, { timedAura }) == false)
        getDurMode = "ok"
        -- 11c: Secret GetUnitName or UnitClassBase on first render marks complete=false (even if 2nd lookup succeeds)!
        local savedStripElem = fR._quiAuraRender["r5_strip"]
        if savedStripElem and savedStripElem.icons and savedStripElem.icons[1] then
            savedStripElem.icons[1]._priorityStrip = true
            savedStripElem.icons[1]._stripStack = makeR11Frame()
            savedStripElem.icons[1]._stripCaster = makeR11Frame()
            savedStripElem.icons[1]._swipeBar = makeR11Frame()
            savedStripElem.icons[1]._swipeBar.SetTimerDuration = function() end
            savedStripElem.icons[1]._quiTypeBorder = {
                top = makeR11Frame(), bottom = makeR11Frame(), left = makeR11Frame(), right = makeR11Frame(),
            }
        end
        casterNameCall = 0
        casterNameSecretFirst = true
        check("secret first GetUnitName in SetStripCaster marks RenderIcon complete=false",
            R:RenderIcon(fR, stripEl, { timedAura }) == false)
        casterNameSecretFirst = false
        casterClassCall = 0
        casterClassSecretFirst = true
        check("secret first UnitClassBase in SetStripCaster marks RenderIcon complete=false",
            R:RenderIcon(fR, stripEl, { timedAura }) == false)
        casterClassSecretFirst = false
    end

    -- 11b: Alternating Scourge Strike/Festering Wound (55090 <-> 194310) in inactive spec MUST NOT invalidate 20 live frames!
    do
        local savedSD = maNs.CDMSpellData
        local savedTracked = maNs.AuraElements.TrackedSpellCandidates
        maNs.CDMSpellData = {
            mapGen = 7,
            GetAuraIDsForSpell = function(_, sid)
                if sid == 55090 or sid == 194310 then return { 194310, 55090 } end
                return nil
            end,
        }
        maNs.AuraElements.TrackedSpellCandidates = origTracked
        Missing.InvalidateSpells()

        local liveEl = ME.NewTrackedElement({ 10, 20 }, "icon")
        liveEl.showWhenMissing = true
        local inactiveEl = ME.NewTrackedElement({ 55090 }, "icon")
        inactiveEl.enabled = false
        inactiveEl.showWhenMissing = true
        local aurasStore = {
            elementsSeeded = true,
            elements = {
                ["*"] = { liveEl },
                [252] = { inactiveEl },
            },
        }
        local frames20 = {}
        for i = 1, 20 do
            frames20[i] = makeHostFrame()
            ME.EnsureSeeded(aurasStore)
            Missing.Sync(frames20[i], "raid" .. i, { liveEl }, "DAMAGER", i == 1)
        end
        resetMaCounts()
        for _ = 1, 3 do
            ME.EnsureSeeded(aurasStore) -- flips inactiveEl 55090 <-> 194310 every call!
            for i = 1, 20 do
                Missing.Sync(frames20[i], "raid" .. i, { liveEl }, "DAMAGER", i == 1)
            end
        end
        check("alternating 55090<->194310 in inactive spec causes 0 rebinds / 0 SetEnabled / 0 alpha resets on 20 live frames",
            maCounts.setEnabled == 0 and maCounts.setUnit == 0 and maCounts.setAlphaZero == 0,
            ("setEnabled=%d setUnit=%d alpha0=%d"):format(
                maCounts.setEnabled, maCounts.setUnit, maCounts.setAlphaZero))
        maNs.CDMSpellData = savedSD
        maNs.AuraElements.TrackedSpellCandidates = savedTracked
        Missing.InvalidateSpells()
    end

    -- 11d: O(1) unchanged Missing.Sync path: 100-spell element across 1,000 unchanged syncs makes 0 EffectiveOnlyMine calls!
    do
        local spells100 = {}
        for i = 1, 100 do spells100[i] = 10000 + i end
        local bigEl = ME.NewTrackedElement(spells100, "square")
        bigEl.showWhenMissing = true
        local fBig = makeHostFrame()
        Missing.Sync(fBig, "party1", { bigEl }, "HEALER", false)
        local onlyMineCalls = 0
        local origEffOnlyMine = ME.EffectiveOnlyMine
        ME.EffectiveOnlyMine = function(...)
            onlyMineCalls = onlyMineCalls + 1
            return origEffOnlyMine(...)
        end
        resetMaCounts()
        for _ = 1, 1000 do
            Missing.Sync(fBig, "party1", { bigEl }, "HEALER", false)
        end
        ME.EffectiveOnlyMine = origEffOnlyMine
        check("100-spell element across 1,000 unchanged Missing.Sync calls makes 0 EffectiveOnlyMine calls (O(1) gate)",
            onlyMineCalls == 0 and maCounts.setEnabled == 0,
            ("onlyMineCalls=%d setEnabled=%d"):format(onlyMineCalls, maCounts.setEnabled))
    end

    -- 11e: Opus mutants (3) populated->empty CDM rebuild bumps mapGen, & (4) CDMAuraRuntime.ResolveAbilityAuraSpellID throw marks failed!
    do
        local populated = true
        local cdmEnv = setmetatable({
            CreateFrame = function()
                return {
                    RegisterEvent = function() end,
                    RegisterUnitEvent = function() end,
                    UnregisterEvent = function() end,
                    SetScript = function() end,
                }
            end,
            InCombatLockdown = function() return false end,
            C_Timer = { After = function(_, fn) fn() end },
            wipe = function(t) for k in pairs(t) do t[k] = nil end end,
        }, { __index = _G })
        cdmEnv._G = cdmEnv
        local cdmNs = {
            CDMShared = { IsRuntimeEnabled = function() return true end },
            CDMSources = {},
            CDMCatalog = {
                RebuildBlizzardCatalogMaps = function(spellToCD, _, _, abilityToAura, auraIDsForSpell)
                    if not populated then return end
                    spellToCD[300] = 9001
                    abilityToAura[300] = 301
                    auraIDsForSpell[300] = { 301 }
                end,
            },
        }
        local cdmChunk = assert(loadfile("QUI_CDM/cdm/cdm_spelldata.lua"))
        setfenv(cdmChunk, cdmEnv)
        cdmChunk("QUI_CDM", cdmNs)
        cdmNs.CDMSpellData:Initialize()
        cdmNs._cdmColdLoadActive = false
        cdmNs.CDMSpellData:GetAuraIDsForSpell(300)
        local genPop = cdmNs.CDMSpellData.mapGen
        populated = false
        cdmNs.CDMSpellData:ReconcileAllContainers()
        check("populated -> empty CDM rebuild DOES bump mapGen (Opus mutant 3)",
            cdmNs.CDMSpellData.mapGen == genPop + 1,
            ("before=%d after=%d"):format(genPop, cdmNs.CDMSpellData.mapGen))

        local savedRT = maNs.CDMAuraRuntime
        maNs.CDMAuraRuntime = {
            ResolveAbilityAuraSpellID = function() error("runtime resolver boom") end,
        }
        local _, rtFailed = ME.ResolveTrackedSpellID(10)
        maNs.CDMAuraRuntime = savedRT
        check("CDMAuraRuntime.ResolveAbilityAuraSpellID throw propagates failed=true (Opus mutant 4)",
            rtFailed == true, "failed=" .. tostring(rtFailed))
    end

    -- 11f: Role-excluded element remapping (tank-only 55090<->194310) MUST NOT invalidate 20 DPS frames,
    --      while changing its applyToRoles gate from 'tank' -> 'all' MUST invalidate immediately!
    do
        local savedSD = maNs.CDMSpellData
        local savedTracked = maNs.AuraElements.TrackedSpellCandidates
        maNs.CDMSpellData = {
            mapGen = 9,
            GetAuraIDsForSpell = function(_, sid)
                if sid == 55090 or sid == 194310 then return { 194310, 55090 } end
                return nil
            end,
        }
        maNs.AuraElements.TrackedSpellCandidates = origTracked
        Missing.InvalidateSpells()

        local dpsLiveEl = ME.NewTrackedElement({ 10, 20 }, "icon")
        dpsLiveEl.showWhenMissing = true
        dpsLiveEl.applyToRoles = "all"
        local tankOnlyEl = ME.NewTrackedElement({ 55090 }, "icon")
        tankOnlyEl.showWhenMissing = true
        tankOnlyEl.applyToRoles = "tank"
        local elems = { dpsLiveEl, tankOnlyEl }
        local dpsFrames = {}
        for i = 1, 20 do
            dpsFrames[i] = makeHostFrame()
            Missing.Sync(dpsFrames[i], "raid" .. i, elems, "DAMAGER", false)
        end
        resetMaCounts()
        for _ = 1, 5 do
            ME.NormalizeElement(tankOnlyEl) -- alternates 55090 <-> 194310 and bumps ElementRevision(tankOnlyEl)!
            for i = 1, 20 do
                Missing.Sync(dpsFrames[i], "raid" .. i, elems, "DAMAGER", false)
            end
        end
        check("role-excluded tank-only element remapping causes 0 rebinds / 0 SetEnabled / 0 alpha resets on 20 DPS frames",
            maCounts.setUnit == 0 and maCounts.setEnabled == 0 and maCounts.setAlphaZero == 0,
            ("setUnit=%d setEnabled=%d alpha0=%d"):format(maCounts.setUnit, maCounts.setEnabled, maCounts.setAlphaZero))

        -- Flipping applyToRoles from 'tank' -> 'all' MUST immediately invalidate and activate the 3rd cell!
        tankOnlyEl.applyToRoles = "all"
        Missing.Sync(dpsFrames[1], "raid1", elems, "DAMAGER", false)
        check("changing excluded element's applyToRoles from 'tank' to 'all' immediately invalidates and activates it",
            dpsFrames[1]._quiMissingAuras.count == 3,
            "count=" .. tostring(dpsFrames[1]._quiMissingAuras.count))

        maNs.CDMSpellData = savedSD
        maNs.AuraElements.TrackedSpellCandidates = savedTracked
        Missing.InvalidateSpells()
    end

    -- 11g: Rendered caster identity normalized ("" / false) through REAL groupframes_aura_render.lua!
    --      Verifies: (1) transient nil GetUnitName recovers on update 2 and suppresses dispatches on updates 3..6;
    --      (2) useClassColors=true known caster, useClassColors=false, and missing sourceUnit all suppress steady-state dispatches (1/6)!
    do
        local savedGetUnitName = dpEnv.GetUnitName
        local savedUnitClassBase = dpEnv.UnitClassBase
        local savedRender = dpNs.QUI_GroupFrameAuraRender

        -- Load REAL groupframes_aura_render.lua wired to the same GetUnitName/UnitClassBase hooks
        local getUnitNameImpl
        local unitClassBaseImpl
        local function makeCasterFrame()
            local f = setmetatable({}, {
                __index = function(_, k)
                    if type(k) == "string" and k:sub(1, 1) == "_" then return nil end
                    return function() end
                end,
            })
            f.CreateTexture = function() return makeCasterFrame() end
            f.CreateFontString = function()
                local fs = makeCasterFrame()
                function fs:SetText(t) self._text = t end
                function fs:GetText() return self._text end
                return fs
            end
            function f:GetWidth() return 80 end
            function f:GetHeight() return 40 end
            function f:GetFrameLevel() return 10 end
            function f:GetFrameStrata() return "MEDIUM" end
            function f:IsShown() return true end
            function f:GetAlpha() return 1 end
            return f
        end
        local realRenderEnv = setmetatable({
            CreateFrame = function() return makeCasterFrame() end,
            GetTime = function() return 100 end,
            GetUnitName = function(u, showServer) return getUnitNameImpl(u, showServer) end,
            UnitClassBase = function(u) return unitClassBaseImpl(u) end,
            RAID_CLASS_COLORS = { MAGE = { r = 0.25, g = 0.78, b = 0.92 } },
            C_UnitAuras = {
                GetAuraDuration = function() return { _durObj = true } end,
                GetAuraDispelTypeColor = function() return { GetRGBA = function() return 0, 0.5, 1, 1 end } end,
            },
            C_CurveUtil = { EvaluateColorValueFromBoolean = function() return 1 end },
            issecretvalue = _G.issecretvalue,
            wipe = function(t) for k in pairs(t) do t[k] = nil end end,
            UIParent = makeCasterFrame(),
        }, { __index = _G })
        realRenderEnv._G = realRenderEnv
        local realRenderNs = {
            Helpers = {
                IsSecretValue = _G.issecretvalue,
                SafeValue = function(v, fb) if _G.issecretvalue(v) then return fb end return v end,
                SafeToNumber = function(v, fb) return type(v) == "number" and v or fb end,
                GetSkinBorderColor = function() return 0, 0, 0, 1 end,
                ApplyFontWithFallback = function() end,
                ApplyCooldownSwipeStyle = function() end,
                CanMutateCooldown = function() return true end,
                ApplyCooldownFromAura = function() return true end,
                ClearCooldown = function() return true end,
                GetProfile = function() return {} end,
            },
            SkinBase = { ApplyPixelBackdrop = function() end },
            LSM = { Fetch = function() return nil end },
            SafeCall = function(_, fn, ...) return pcall(fn, ...) end,
            SafeCallMethod = function(_, obj, m, ...) return pcall(obj[m], obj, ...) end,
            SafeCallMethodIfPresent = function(_, obj, m, ...) if obj and obj[m] then return pcall(obj[m], obj, ...) end end,
            QUI_GroupFrames = { GetFrameUnit = function(f) return f.unit end, CHROME_LEVELS = { AURA_HOST = 10 } },
            QUI_GroupFrameAuras = { _configGeneration = 1 },
            QUI_GroupFrameAuraBorderCurve = function() return { _curve = true } end,
            QUI_GroupFrameIconLayout = {
                StripSlot = function() return "TOPLEFT", 0, 0 end,
                CalculateSlotOffset = function() return 0, 0 end,
            },
            AuraGlue = { AurasAreSecret = function() return false end, ElementProfile = function(el) return el end },
            AuraSkin = {},
            AuraElements = E,
        }
        local realChunk = assert(loadfile("QUI_GroupFrames/groupframes/groupframes_aura_render.lua"))
        setfenv(realChunk, realRenderEnv)
        realChunk("QUI_GroupFrames", realRenderNs)
        local RealRender = realRenderNs.QUI_GroupFrameAuraRender

        local function runCasterScenario(useClassColors, sourceUnit, nameFn, classFn)
            getUnitNameImpl = nameFn
            unitClassBaseImpl = classFn
            dpEnv.GetUnitName = nameFn
            dpEnv.UnitClassBase = classFn
            local dispatchCalls = 0
            dpNs.QUI_GroupFrameAuraRender = {
                Dispatch = function(_, frame, element, matches)
                    dispatchCalls = dispatchCalls + 1
                    element._priorityStrip = true
                    local ok = RealRender:RenderIcon(frame, element, matches)
                    local st = frame._quiAuraRender and frame._quiAuraRender[element.id]
                    if st and st.icons and st.icons[1] then
                        st.icons[1]._priorityStrip = true
                        -- Ensure second call also runs real SetStripCaster on priority strip icon
                        if not st.icons[1]._stripCaster then
                            st.icons[1]._stripCaster = makeMockFrame()
                            st.icons[1]._stripCaster.SetText = function(s, t) s._text = t end
                            st.icons[1]._stripCaster.GetText = function(s) return s._text end
                        end
                    end
                    return ok
                end,
                Release = function() end,
            }
            local s1 = makeStrip("rc_1_" .. tostring(useClassColors), 1, 1); E.ApplyWhatToShow(s1, "boss")
            local s2 = makeStrip("rc_2_" .. tostring(useClassColors), 2, 3)
            s2.casterName = { show = true, useClassColors = useClassColors, color = { 1, 1, 1 } }
            s2._priorityStrip = true
            local f = makeCasterFrame()
            f.unit = "raid1"
            f._isRaid = true
            local plan = Priority.Compile({ s1, s2 }, "raid1")
            plan.unit = "raid1"
            plan[1].container = makeCasterFrame()
            plan[2].container = makeCasterFrame()
            f._quiDebuffPriority = plan
            local d = {
                makeDebuff(901, 101, { isBossAura = true, sourceUnit = sourceUnit, dispelName = "Magic", duration = 10, expirationTime = 110 }),
                makeDebuff(902, 102, { sourceUnit = sourceUnit, dispelName = "Magic", duration = 10, expirationTime = 110 }),
            }
            setDpAuras(d)
            local cache = { hasFullScan = true, incompleteDebuffs = false, debuffs = d }
            -- Pre-seed priority icon slot so first RenderIcon executes real SetStripCaster immediately
            RealRender:RenderIcon(f, s2, { d[2] })
            local st0 = f._quiAuraRender and f._quiAuraRender[s2.id]
            if st0 and st0.icons and st0.icons[1] then
                st0.icons[1]._priorityStrip = true
                st0.icons[1]._stripCaster = makeCasterFrame()
                st0.icons[1]._stripCaster.SetText = function(s, t) s._text = t end
                st0.icons[1]._stripCaster.GetText = function(s) return s._text end
                st0.icons[1]._stripStack = makeCasterFrame()
                st0.icons[1]._swipeBar = makeCasterFrame()
                st0.icons[1]._quiTypeBorder = {
                    top = makeCasterFrame(), bottom = makeCasterFrame(),
                    left = makeCasterFrame(), right = makeCasterFrame(),
                }
            end
            dispatchCalls = 0
            local after1Snap, after2Text
            for step = 1, 6 do
                Priority.Update(f, "raid1", cache, false)
                if step == 1 then
                    after1Snap = plan[2]._lastCasterName and plan[2]._lastCasterName[1]
                elseif step == 2 then
                    after2Text = st0 and st0.icons[1]._stripCaster._text
                end
            end
            return dispatchCalls, after1Snap, after2Text, plan[2]
        end

        local d1 = runCasterScenario(true, "boss1", function() return "BossOne" end, function() return "MAGE" end)
        check("real renderer: classColors=true known caster suppresses unchanged dispatches (1/6)",
            d1 == 1, "dispatches=" .. d1)

        local d2 = runCasterScenario(false, "boss1", function() return "BossOne" end, function() return "MAGE" end)
        check("real renderer: classColors=false known caster suppresses unchanged dispatches (1/6)",
            d2 == 1, "dispatches=" .. d2)

        local d3 = runCasterScenario(true, nil, function() return nil end, function() return nil end)
        check("real renderer: missing sourceUnit suppresses unchanged dispatches (1/6)",
            d3 == 1, "dispatches=" .. d3)

        local transientCalls = 0
        local d4, snap1, text2, strip4 = runCasterScenario(false, "boss1", function()
            transientCalls = transientCalls + 1
            -- Pre-seed runs 1 call; real Update #1 render runs call 2 (returns nil); subsequent calls return 'BossOne'
            if transientCalls == 2 then return nil end
            return "BossOne"
        end, function() return "MAGE" end)
        check("real renderer: transient nil GetUnitName snapshots '', recovers on update 2, and suppresses updates 3..6 (2/6)",
            d4 == 2 and snap1 == "" and text2 == "BossOne"
                and strip4._lastCasterName[1] == "BossOne"
                and strip4._lastCasterClass[1] == false,
            ("dispatches=%d snap1=%q text2=%q finalName=%q finalClass=%s"):format(
                d4, tostring(snap1), tostring(text2),
                tostring(strip4._lastCasterName and strip4._lastCasterName[1]),
                tostring(strip4._lastCasterClass and strip4._lastCasterClass[1])))

        dpEnv.GetUnitName = savedGetUnitName
        dpEnv.UnitClassBase = savedUnitClassBase
        dpNs.QUI_GroupFrameAuraRender = savedRender
    end
end

SecretSentinel.RestoreSecretStub(restoreSecretStub)

if fails > 0 then
    error(fails .. " failure(s) in perf_13_groupframes_debuff_missing_test (" .. checks .. " checks)")
end
print(("OK: perf_13_groupframes_debuff_missing_test (%d/%d checks passed)"):format(checks, checks))
