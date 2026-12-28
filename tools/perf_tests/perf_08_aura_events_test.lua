-- tools/perf_tests/perf_08_aura_events_test.lua
-- Run: lua tools/perf_tests/perf_08_aura_events_test.lua
--
-- Comprehensive regression & performance verification suite for Optimization #08:
-- Deduplicate core/aura_events.lua Dispatcher & Secret-Payload Fast-Path.
--
-- Loads core/aura_events.lua through tests/helpers/secret_sentinel.lua's
-- AST-instrumented loader (LoadInstrumented) so truthiness, ==/~=, and # on
-- secret sentinels throw exactly like WoW Midnight 12.1.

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

-- Install secret sentinel stub BEFORE loading core/aura_events.lua so the
-- file-local `local issecretvalue = issecretvalue` captures our spy wrapper.
local restoreSecretStub = SecretSentinel.InstallSecretStub()

local probedValues = setmetatable({}, { __mode = "k" })
do
    local realProbe = _G.issecretvalue
    _G.issecretvalue = function(v)
        if v ~= nil then probedValues[v] = true end
        return realProbe(v)
    end
end

local inaccessibleTables = setmetatable({}, { __mode = "k" })
_G.canaccesstable = function(tbl)
    return not inaccessibleTables[tbl]
end

-- Controllable WoW environment ------------------------------------------------
local env = {
    inCombat = false,
    inGroup = false,
    inRaid = false,
    numGroupMembers = 0,
    tooltipShown = false,
    tooltipForbidden = false,
    tooltipUnit = nil,
    secretAuras = false,
    visiblePlates = {},
}

_G.C_Secrets = {
    ShouldAurasBeSecret = function() return env.secretAuras end,
}

_G.C_NamePlate = {
    GetNamePlates = function() return env.visiblePlates end,
}

_G.InCombatLockdown = function() return env.inCombat end
_G.IsInGroup = function() return env.inGroup or env.inRaid end
_G.IsInRaid = function() return env.inRaid end
_G.GetNumGroupMembers = function() return env.numGroupMembers end

_G.wipe = function(tbl)
    for k in pairs(tbl) do tbl[k] = nil end
    return tbl
end

_G.Enum = {
    TooltipDataType = {
        Unit = 3,
    },
}

local tooltipPostCalls = {}
_G.TooltipDataProcessor = {
    AddTooltipPostCall = function(dataType, cb)
        tooltipPostCalls[dataType] = tooltipPostCalls[dataType] or {}
        tooltipPostCalls[dataType][#tooltipPostCalls[dataType] + 1] = cb
    end,
}

local tooltipScripts = { OnShow = {}, OnHide = {}, OnTooltipCleared = {} }
_G.GameTooltip = {
    IsShown = function() return env.tooltipShown end,
    IsForbidden = function() return env.tooltipForbidden end,
    GetUnit = function()
        if env.tooltipForbidden then
            error("forbidden GameTooltip:GetUnit called")
        end
        return env.tooltipUnit ~= nil and "UnitName" or nil, env.tooltipUnit
    end,
    HasScript = function(_, scriptName)
        return tooltipScripts[scriptName] ~= nil
    end,
    HookScript = function(_, scriptName, fn)
        tooltipScripts[scriptName] = tooltipScripts[scriptName] or {}
        tooltipScripts[scriptName][#tooltipScripts[scriptName] + 1] = fn
    end,
}

local function triggerTooltipPostUnit(tt)
    local list = tooltipPostCalls[_G.Enum.TooltipDataType.Unit] or {}
    for i = 1, #list do list[i](tt or _G.GameTooltip) end
end

local function triggerTooltipScript(scriptName)
    local list = tooltipScripts[scriptName] or {}
    for i = 1, #list do list[i](_G.GameTooltip) end
end

local createdFrames = {}
local globalUnitAuraRegCount = 0

_G.CreateFrame = function()
    local f = {
        _onEvent = nil,
        _onUpdate = nil,
        _shown = false,
        _showCount = 0,
        _registeredEvents = {},
        _registeredUnitEvents = {}, -- [event] = unit
    }
    function f:RegisterEvent(event)
        if event == "UNIT_AURA" then
            globalUnitAuraRegCount = globalUnitAuraRegCount + 1
        end
        self._registeredEvents[event] = true
    end
    function f:RegisterUnitEvent(event, unit)
        self._registeredUnitEvents[event] = unit
    end
    function f:UnregisterEvent(event)
        self._registeredEvents[event] = nil
        self._registeredUnitEvents[event] = nil
    end
    function f:Show()
        self._shown = true
        self._showCount = self._showCount + 1
    end
    function f:Hide()
        self._shown = false
    end
    function f:IsShown()
        return self._shown
    end
    function f:SetScript(script, handler)
        if script == "OnEvent" then
            self._onEvent = handler
        elseif script == "OnUpdate" then
            self._onUpdate = handler
        end
    end
    function f:GetScript(script)
        if script == "OnEvent" then return self._onEvent
        elseif script == "OnUpdate" then return self._onUpdate end
    end
    createdFrames[#createdFrames + 1] = f
    return f
end

-- Helpers to query active registrations across all frames ---------------------
local function getActiveUnitAuraFrames(unit)
    local list = {}
    for _, f in ipairs(createdFrames) do
        if f._registeredEvents["UNIT_AURA"] or f._registeredUnitEvents["UNIT_AURA"] == unit then
            list[#list + 1] = f
        end
    end
    return list
end

local function countAllActiveUnitAuraFrames()
    local n = 0
    for _, f in ipairs(createdFrames) do
        if f._registeredEvents["UNIT_AURA"] or f._registeredUnitEvents["UNIT_AURA"] ~= nil then
            n = n + 1
        end
    end
    return n
end

local function fireGlobalEvent(event, ...)
    local delivered = 0
    for _, f in ipairs(createdFrames) do
        if f._registeredEvents[event] and f._onEvent then
            f._onEvent(f, event, ...)
            delivered = delivered + 1
        end
    end
    return delivered
end

local function fireUnitAura(unit, updateInfo, payloadUnitOverride)
    local frames = getActiveUnitAuraFrames(unit)
    local payloadUnit = payloadUnitOverride ~= nil and payloadUnitOverride or unit
    for i = 1, #frames do
        local f = frames[i]
        if f._onEvent then
            f._onEvent(f, "UNIT_AURA", payloadUnit, updateInfo)
        end
    end
    return #frames
end

-- Load instrumented core/aura_events.lua --------------------------------------
local ns = {}
assert(SecretSentinel.LoadInstrumented("core/aura_events.lua"))("QUI", ns)
local AuraEvents = ns.AuraEvents
check("module publishes ns.AuraEvents", AuraEvents ~= nil)

local coalesceFrame
for _, f in ipairs(createdFrames) do
    if f._onUpdate then coalesceFrame = f end
end
check("coalesceFrame exists with OnUpdate", coalesceFrame ~= nil)

local function drain()
    if coalesceFrame._shown then
        coalesceFrame._onUpdate(coalesceFrame)
    end
end

-- 1. Static & load-time invariants --------------------------------------------
print("[1] Static & Load-Time Invariants")
do
    local fh = assert(io.open("core/aura_events.lua", "rb"))
    local src = fh:read("*a")
    fh:close()
    check("no unfiltered RegisterEvent('UNIT_AURA') in source",
        not src:find('RegisterEvent("UNIT_AURA")', 1, true)
            and not src:find("RegisterEvent('UNIT_AURA')", 1, true))
    check("no redundant outer pcall(DispatchUnit in source",
        not src:find("pcall(DispatchUnit", 1, true))
    check("ProtectedFanout retains per-subscriber pcall + error reporting",
        src:find("local ok, err = pcall(", 1, true) ~= nil
            and src:find("ReportSubscriberError(err)", 1, true) ~= nil
            and src:find("_G.geterrorhandler", 1, true) ~= nil)
end

check("zero global RegisterEvent('UNIT_AURA') calls at load", globalUnitAuraRegCount == 0)
check("zero UNIT_AURA frames registered when 0 subscribers", countAllActiveUnitAuraFrames() == 0)
check("minimal frames created at load (coalesce + lifecycle = 2)", #createdFrames == 2,
    "got " .. #createdFrames)

-- 2. Dynamic Roster Scoping & Subscriber-Count Scoping ------------------------
print("[2] Dynamic Roster & Subscriber Scoping")
local recorded = {}
local function resetRecorded() recorded = {} end
local function makeRecorder(tier)
    return function(unit, info)
        local snap = nil
        if type(info) == "table" then
            snap = {
                added = {},
                updated = {},
                removed = {},
            }
            for i, v in ipairs(info.addedAuras or {}) do snap.added[i] = v end
            for i, v in ipairs(info.updatedAuraInstanceIDs or {}) do snap.updated[i] = v end
            for i, v in ipairs(info.removedAuraInstanceIDs or {}) do snap.removed[i] = v end
        end
        recorded[#recorded + 1] = { tier = tier, unit = unit, info = info, snap = snap }
    end
end

local recPlayer = makeRecorder("player")
local recGroup = makeRecorder("group")
local recRoster = makeRecorder("roster")
local recAll = makeRecorder("all")
local recNameplate = makeRecorder("nameplate")

-- Solo: player-only subscription
env.inGroup, env.inRaid, env.numGroupMembers = false, false, 0
AuraEvents:Subscribe("player", recPlayer)
check("solo + player sub: exactly 1 UNIT_AURA frame (player)",
    countAllActiveUnitAuraFrames() == 1 and #getActiveUnitAuraFrames("player") == 1)
check("solo + player sub: target NOT registered", #getActiveUnitAuraFrames("target") == 0)
check("solo + player sub: party1 NOT registered", #getActiveUnitAuraFrames("party1") == 0)
check("solo + player sub: raid1 NOT registered", #getActiveUnitAuraFrames("raid1") == 0)

-- Solo: add "all" subscription
AuraEvents:Subscribe("all", recAll)
check("solo + player + all: exactly 2 UNIT_AURA frames (player + target)",
    countAllActiveUnitAuraFrames() == 2
        and #getActiveUnitAuraFrames("player") == 1
        and #getActiveUnitAuraFrames("target") == 1)

-- Unsubscribe all & player -> 0 UNIT_AURA frames
AuraEvents:Unsubscribe("player", recPlayer)
AuraEvents:Unsubscribe("all", recAll)
check("0 subscribers -> 0 UNIT_AURA frames registered", countAllActiveUnitAuraFrames() == 0)

-- Party (5-man)
env.inGroup, env.inRaid, env.numGroupMembers = true, false, 5
AuraEvents:Subscribe("roster", recRoster)
AuraEvents:Subscribe("group", recGroup)
AuraEvents:Subscribe("player", recPlayer)
AuraEvents:Subscribe("all", recAll)
check("party: player + party1..4 + target = 6 UNIT_AURA frames",
    countAllActiveUnitAuraFrames() == 6
        and #getActiveUnitAuraFrames("player") == 1
        and #getActiveUnitAuraFrames("party1") == 1
        and #getActiveUnitAuraFrames("party4") == 1
        and #getActiveUnitAuraFrames("target") == 1
        and #getActiveUnitAuraFrames("raid1") == 0)

-- Transition Party -> 20-man Raid
env.inGroup, env.inRaid, env.numGroupMembers = true, true, 20
fireGlobalEvent("GROUP_ROSTER_UPDATE")
check("20-man raid: player + raid1..20 + target = 22 UNIT_AURA frames",
    countAllActiveUnitAuraFrames() == 22
        and #getActiveUnitAuraFrames("player") == 1
        and #getActiveUnitAuraFrames("raid1") == 1
        and #getActiveUnitAuraFrames("raid20") == 1
        and #getActiveUnitAuraFrames("raid21") == 0
        and #getActiveUnitAuraFrames("party1") == 0
        and #getActiveUnitAuraFrames("target") == 1)

-- Raid grows 20 -> 25
env.numGroupMembers = 25
fireGlobalEvent("GROUP_ROSTER_UPDATE")
check("25-man raid: raid21..25 activated, total = 27",
    countAllActiveUnitAuraFrames() == 27
        and #getActiveUnitAuraFrames("raid25") == 1
        and #getActiveUnitAuraFrames("raid26") == 0)

-- Raid shrinks 25 -> 15
env.numGroupMembers = 15
fireGlobalEvent("GROUP_ROSTER_UPDATE")
check("15-man raid: raid16..25 unregistered, total = 17",
    countAllActiveUnitAuraFrames() == 17
        and #getActiveUnitAuraFrames("raid15") == 1
        and #getActiveUnitAuraFrames("raid16") == 0
        and #getActiveUnitAuraFrames("raid25") == 0)

-- Shared handler check (1 function across player, raid1..15, target)
do
    local pf = getActiveUnitAuraFrames("player")[1]
    local r1 = getActiveUnitAuraFrames("raid1")[1]
    local r15 = getActiveUnitAuraFrames("raid15")[1]
    local tf = getActiveUnitAuraFrames("target")[1]
    check("shared OnBoundAuraEvent handler reused across player/raid/target",
        pf._onEvent == r1._onEvent and r1._onEvent == r15._onEvent and r15._onEvent == tf._onEvent)
end

-- Single-wakeup check for raid1
resetRecorded()
local wakeupsRaid1 = fireUnitAura("raid1", { isFullUpdate = false, addedAuras = { { auraInstanceID = 10, spellId = 774 } } })
check("raid1 UNIT_AURA triggers exactly 1 Lua OnEvent wakeup", wakeupsRaid1 == 1)
drain()
check("raid1 reaches all, roster, and group (not player)",
    #recorded == 3)

-- Transition 15-man Raid -> Solo
env.inGroup, env.inRaid, env.numGroupMembers = false, false, 0
fireGlobalEvent("GROUP_ROSTER_UPDATE")
check("back to solo: only player + target registered (2 frames)",
    countAllActiveUnitAuraFrames() == 2
        and #getActiveUnitAuraFrames("raid1") == 0
        and #getActiveUnitAuraFrames("party1") == 0)

-- 3. OOC Scoped Tooltip Listener ----------------------------------------------
print("[3] OOC Scoped Tooltip Listener")
env.inCombat, env.tooltipShown, env.tooltipUnit = false, true, "nameplate7"
triggerTooltipPostUnit(_G.GameTooltip)
check("OOC tooltip on nameplate7 registers tooltipAuraFrame for nameplate7 ONLY",
    #getActiveUnitAuraFrames("nameplate7") == 1
        and #getActiveUnitAuraFrames("nameplate3") == 0
        and #getActiveUnitAuraFrames("mouseover") == 0)

resetRecorded()
local wakeupsNP7 = fireUnitAura("nameplate7", nil)
drain()
check("tooltip's nameplate7 fires once and reaches 'all'",
    wakeupsNP7 == 1 and #recorded == 1 and recorded[1].tier == "all" and recorded[1].unit == "nameplate7")

-- Tooltip switches directly to mouseover
env.tooltipUnit = "mouseover"
triggerTooltipPostUnit(_G.GameTooltip)
check("tooltip switch nameplate7 -> mouseover swaps registration cleanly",
    #getActiveUnitAuraFrames("nameplate7") == 0
        and #getActiveUnitAuraFrames("mouseover") == 1)

resetRecorded()
fireUnitAura("mouseover", nil)
drain()
check("mouseover tooltip unit dispatches to 'all'",
    #recorded == 1 and recorded[1].tier == "all" and recorded[1].unit == "mouseover")

-- Tooltip switches to target (already covered by targetFrame) -> no duplicate!
env.tooltipUnit = "target"
triggerTooltipPostUnit(_G.GameTooltip)
check("tooltip on target does NOT double-register target",
    #getActiveUnitAuraFrames("target") == 1 and #getActiveUnitAuraFrames("mouseover") == 0)

-- Tooltip switches back to focus, then enters combat -> immediately unregistered!
env.tooltipUnit = "focus"
triggerTooltipPostUnit(_G.GameTooltip)
check("OOC tooltip on focus registers focus", #getActiveUnitAuraFrames("focus") == 1)

env.inCombat = true
fireGlobalEvent("PLAYER_REGEN_DISABLED")
check("entering combat immediately unregisters tooltipAuraFrame",
    #getActiveUnitAuraFrames("focus") == 0)

-- Combat ends while tooltip still shown -> re-registers focus
env.inCombat = false
fireGlobalEvent("PLAYER_REGEN_ENABLED")
check("leaving combat re-syncs still-shown tooltip unit",
    #getActiveUnitAuraFrames("focus") == 1)

-- Tooltip hide unregisters immediately
env.tooltipShown, env.tooltipUnit = false, nil
triggerTooltipScript("OnHide")
check("GameTooltip OnHide immediately unregisters tooltipAuraFrame",
    #getActiveUnitAuraFrames("focus") == 0)

-- Tooltip OnTooltipCleared unregisters immediately
env.tooltipShown, env.tooltipUnit = true, "pet"
triggerTooltipScript("OnShow")
check("GameTooltip OnShow registers pet", #getActiveUnitAuraFrames("pet") == 1)
env.tooltipUnit = nil
triggerTooltipScript("OnTooltipCleared")
check("GameTooltip OnTooltipCleared unregisters pet", #getActiveUnitAuraFrames("pet") == 0)

-- Forbidden tooltip safely skipped
env.tooltipShown, env.tooltipForbidden, env.tooltipUnit = true, true, "pet"
local okForb = pcall(triggerTooltipPostUnit, _G.GameTooltip)
check("forbidden GameTooltip does not call GetUnit or throw",
    okForb and #getActiveUnitAuraFrames("pet") == 0)
env.tooltipForbidden = false

-- Secret tooltip unit safely rejected
env.tooltipShown, env.tooltipUnit = true, SecretSentinel.MakeSecretSentinel()
local okSecTT, errSecTT = pcall(triggerTooltipPostUnit, _G.GameTooltip)
check("secret GameTooltip:GetUnit() rejected safely without throw",
    okSecTT and countAllActiveUnitAuraFrames() == 2, errSecTT)
env.tooltipShown, env.tooltipUnit = false, nil

-- 4. Dynamic Nameplate Tier & Deduplication -----------------------------------
print("[4] Dynamic Nameplate Tier & Deduplication")
env.visiblePlates = {
    { unitToken = "nameplate2" },
    { unitToken = "nameplate5" },
}
local framesBeforeNP = #createdFrames
AuraEvents:Subscribe("nameplate", recNameplate)
check("Subscribe('nameplate') seeds only visible plates (2, not 40)",
    #createdFrames == framesBeforeNP + 2
        and #getActiveUnitAuraFrames("nameplate2") == 1
        and #getActiveUnitAuraFrames("nameplate5") == 1
        and #getActiveUnitAuraFrames("nameplate1") == 0)

-- Shared handler check with nameplate frame too
check("nameplate frame shares same OnBoundAuraEvent handler",
    getActiveUnitAuraFrames("nameplate5")[1]._onEvent == getActiveUnitAuraFrames("player")[1]._onEvent)

-- NAME_PLATE_UNIT_ADDED / REMOVED
fireGlobalEvent("NAME_PLATE_UNIT_ADDED", "nameplate9")
check("NAME_PLATE_UNIT_ADDED activates nameplate9", #getActiveUnitAuraFrames("nameplate9") == 1)

fireGlobalEvent("NAME_PLATE_UNIT_REMOVED", "nameplate2")
check("NAME_PLATE_UNIT_REMOVED unregisters nameplate2", #getActiveUnitAuraFrames("nameplate2") == 0)

-- Secret token in NAME_PLATE_UNIT_ADDED does not throw
local okSecNP, errSecNP = pcall(fireGlobalEvent, "NAME_PLATE_UNIT_ADDED", SecretSentinel.MakeSecretSentinel())
check("secret NAME_PLATE_UNIT_ADDED token ignored without throw", okSecNP, errSecNP)

-- Combat nameplate dispatch reaches 'nameplate' only, not 'all'
env.inCombat = true
resetRecorded()
local npDelta = { addedAuras = { { auraInstanceID = 21, spellId = 589 } }, removedAuraInstanceIDs = {}, updatedAuraInstanceIDs = {} }
local wakeupsNP5Combat = fireUnitAura("nameplate5", npDelta)
drain()
check("combat nameplate5 fires once, reaches 'nameplate' only with un-merged delta",
    wakeupsNP5Combat == 1
        and #recorded == 1
        and recorded[1].tier == "nameplate"
        and recorded[1].unit == "nameplate5"
        and recorded[1].info == npDelta)
env.inCombat = false

-- OOC tooltip hovering active nameplate5 -> STILL fires ONCE, reaches BOTH nameplate & all, NO double-merge!
env.tooltipShown, env.tooltipUnit = true, "nameplate5"
triggerTooltipPostUnit(_G.GameTooltip)
check("OOC tooltip on active nameplate5 does NOT create duplicate registration",
    #getActiveUnitAuraFrames("nameplate5") == 1)
resetRecorded()
local npHoverDelta = { addedAuras = { { auraInstanceID = 22, spellId = 172 } }, removedAuraInstanceIDs = {}, updatedAuraInstanceIDs = {} }
local wakeupsNP5Hover = fireUnitAura("nameplate5", npHoverDelta)
drain()
local sawAllNP5, sawNP5 = 0, 0
for _, r in ipairs(recorded) do
    if r.unit == "nameplate5" and r.tier == "all" then sawAllNP5 = sawAllNP5 + 1 end
    if r.unit == "nameplate5" and r.tier == "nameplate" then
        sawNP5 = sawNP5 + 1
        check("hovered nameplate single delta stays un-merged", r.info == npHoverDelta)
    end
end
check("OOC hovered active nameplate5 fires once and reaches both 'nameplate' and 'all'",
    wakeupsNP5Hover == 1 and sawNP5 == 1 and sawAllNP5 == 1)

-- Two distinct deltas in same frame merge cleanly and wipe accumulator after dispatch
resetRecorded()
local d1 = { addedAuras = { { auraInstanceID = 31, spellId = 100 } }, removedAuraInstanceIDs = {}, updatedAuraInstanceIDs = {} }
local d2 = { addedAuras = { { auraInstanceID = 32, spellId = 200 } }, removedAuraInstanceIDs = { 42 }, updatedAuraInstanceIDs = {} }
fireUnitAura("nameplate5", d1)
fireUnitAura("nameplate5", d2)
drain()
local npMergedRec
for _, r in ipairs(recorded) do
    if r.tier == "nameplate" then npMergedRec = r end
end
check("two nameplate deltas coalesce into 1 merged dispatch",
    npMergedRec ~= nil
        and #npMergedRec.snap.added == 2
        and npMergedRec.snap.added[1].spellId == 100
        and npMergedRec.snap.added[2].spellId == 200
        and #npMergedRec.snap.removed == 1
        and npMergedRec.snap.removed[1] == 42)
check("pooled merged accumulator wiped after dispatch",
    #npMergedRec.info.addedAuras == 0 and #npMergedRec.info.removedAuraInstanceIDs == 0)

-- PLAYER_ENTERING_WORLD refreshes visible plates and drops stale nameplate9
env.visiblePlates = { { namePlateUnitToken = "nameplate5" } }
fireGlobalEvent("PLAYER_ENTERING_WORLD")
check("PLAYER_ENTERING_WORLD drops stale nameplate9 and keeps nameplate5",
    #getActiveUnitAuraFrames("nameplate9") == 0 and #getActiveUnitAuraFrames("nameplate5") == 1)

-- Unsubscribe nameplate while OOC tooltip is still on nameplate5 -> tooltipAuraFrame takes over!
AuraEvents:Unsubscribe("nameplate", recNameplate)
check("Unsubscribe('nameplate') hands OOC tooltip nameplate5 over to tooltipAuraFrame",
    #getActiveUnitAuraFrames("nameplate5") == 1)
resetRecorded()
fireUnitAura("nameplate5", nil)
drain()
check("after Unsubscribe('nameplate'), tooltip nameplate5 reaches 'all' only",
    #recorded == 1 and recorded[1].tier == "all" and recorded[1].unit == "nameplate5")

env.tooltipShown, env.tooltipUnit = false, nil
triggerTooltipScript("OnHide")
check("hiding tooltip leaves 0 nameplate5 frames", #getActiveUnitAuraFrames("nameplate5") == 0)

-- Invalid filter error
do
    local okBad, errBad = pcall(function() AuraEvents:Subscribe("bogus", function() end) end)
    check("invalid filter error lists nameplate", not okBad and tostring(errBad):find("nameplate", 1, true) ~= nil)
end

-- 5. Strict Midnight 12.x Secret Boundary -------------------------------------
print("[5] Midnight 12.x Secret Boundary (Instrumented)")
env.inGroup, env.inRaid, env.numGroupMembers = true, false, 5
fireGlobalEvent("GROUP_ROSTER_UPDATE")

-- (a) Secret arg1 + secret updateInfo on player
resetRecorded()
local okA, errA = pcall(fireUnitAura, "player", SecretSentinel.MakeSecretSentinel(), SecretSentinel.MakeSecretSentinel())
drain()
local foundPlayerA
for _, r in ipairs(recorded) do if r.tier == "player" and r.unit == "player" then foundPlayerA = r end end
check("secret arg1 + secret updateInfo on player promotes to ('player', nil) without throw",
    okA and foundPlayerA ~= nil and foundPlayerA.info == nil, errA)

-- (b) Secret arg1 on party1 dispatches plain 'party1', never secret token
resetRecorded()
local secretUnitB = SecretSentinel.MakeSecretSentinel()
local okB, errB = pcall(fireUnitAura, "party1", nil, secretUnitB)
drain()
local foundGroupB, leakedSecretB = nil, false
for _, r in ipairs(recorded) do
    if r.tier == "group" and r.unit == "party1" then foundGroupB = r end
    if rawequal(r.unit, secretUnitB) then leakedSecretB = true end
end
check("secret arg1 on party1 dispatches plain ('party1', nil) and never leaks secret token",
    okB and foundGroupB ~= nil and foundGroupB.info == nil and not leakedSecretB, errB)

-- (c) Secret arg1 on target dispatches plain 'target'
resetRecorded()
local okT, errT = pcall(fireUnitAura, "target", SecretSentinel.MakeSecretSentinel(), SecretSentinel.MakeSecretSentinel())
drain()
check("secret arg1 + secret updateInfo on target promotes to ('target', nil)",
    okT and #recorded == 1 and recorded[1].tier == "all" and recorded[1].unit == "target" and recorded[1].info == nil, errT)

-- (d) Secret arg1 on tooltipAuraFrame dispatches plain tooltip unit
env.tooltipShown, env.tooltipUnit = true, "mouseover"
triggerTooltipPostUnit(_G.GameTooltip)
resetRecorded()
local okTT, errTT = pcall(fireUnitAura, "mouseover", SecretSentinel.MakeSecretSentinel(), SecretSentinel.MakeSecretSentinel())
drain()
check("secret arg1 + secret updateInfo on tooltipAuraFrame promotes to ('mouseover', nil)",
    okTT and #recorded == 1 and recorded[1].unit == "mouseover" and recorded[1].info == nil, errTT)
env.tooltipShown, env.tooltipUnit = false, nil
triggerTooltipScript("OnHide")

-- (e) Per-field secret isFullUpdate probed BEFORE truth test
resetRecorded()
local secretFull = SecretSentinel.MakeSecretSentinel()
local okFull, errFull = pcall(fireUnitAura, "player", {
    isFullUpdate = secretFull,
    removedAuraInstanceIDs = SecretSentinel.MakeSecretSentinel(),
})
drain()
local foundFull
for _, r in ipairs(recorded) do if r.tier == "player" then foundFull = r end end
check("per-field secret isFullUpdate probed & promoted to ('player', nil)",
    okFull and foundFull ~= nil and foundFull.info == nil and probedValues[secretFull] == true, errFull)

-- (f) Secret array element in removedAuraInstanceIDs & updatedAuraInstanceIDs
resetRecorded()
local secretElem = SecretSentinel.MakeSecretSentinel()
local okElem, errElem = pcall(fireUnitAura, "player", {
    isFullUpdate = false,
    removedAuraInstanceIDs = { 101, secretElem, 103 },
})
drain()
local foundElem
for _, r in ipairs(recorded) do if r.tier == "player" then foundElem = r end end
check("secret removedAuraInstanceIDs element probed & promoted to nil",
    okElem and foundElem ~= nil and foundElem.info == nil and probedValues[secretElem] == true, errElem)

resetRecorded()
local secretUpdElem = SecretSentinel.MakeSecretSentinel()
local okUpdElem, errUpdElem = pcall(fireUnitAura, "player", {
    isFullUpdate = false,
    updatedAuraInstanceIDs = { secretUpdElem },
})
drain()
local foundUpdElem
for _, r in ipairs(recorded) do if r.tier == "player" then foundUpdElem = r end end
check("secret updatedAuraInstanceIDs element probed & promoted to nil",
    okUpdElem and foundUpdElem ~= nil and foundUpdElem.info == nil and probedValues[secretUpdElem] == true, errUpdElem)

-- (g) Secret field inside addedAuras entry
resetRecorded()
local secretSpell = SecretSentinel.MakeSecretSentinel()
local okAdded, errAdded = pcall(fireUnitAura, "player", {
    isFullUpdate = false,
    addedAuras = { { auraInstanceID = 7, spellId = secretSpell } },
})
drain()
local foundAdded
for _, r in ipairs(recorded) do if r.tier == "player" then foundAdded = r end end
check("secret addedAuras spellId promoted to nil",
    okAdded and foundAdded ~= nil and foundAdded.info == nil, errAdded)

-- (h) Inaccessible table via canaccesstable == false
resetRecorded()
local deniedTbl = { isFullUpdate = false, addedAuras = { { auraInstanceID = 9, spellId = 500 } } }
inaccessibleTables[deniedTbl] = true
local okDenied, errDenied = pcall(fireUnitAura, "player", deniedTbl)
drain()
local foundDenied
for _, r in ipairs(recorded) do if r.tier == "player" then foundDenied = r end end
check("inaccessible updateInfo table (canaccesstable=false) promotes to nil",
    okDenied and foundDenied ~= nil and foundDenied.info == nil, errDenied)

-- (h2) Control: readable delta passes through intact as a table
resetRecorded()
local okCtl, errCtl = pcall(fireUnitAura, "player", {
    isFullUpdate = false,
    addedAuras = { { auraInstanceID = 8, spellId = 2825 } },
})
drain()
local foundCtl
for _, r in ipairs(recorded) do if r.tier == "player" then foundCtl = r end end
check("control: readable delta passes through intact as a table",
    okCtl and foundCtl ~= nil and type(foundCtl.info) == "table"
        and foundCtl.info.addedAuras[1].spellId == 2825, errCtl)

-- (i) Restriction lift (ADDON_RESTRICTION_STATE_CHANGED)
resetRecorded()
env.secretAuras = true
fireGlobalEvent("ADDON_RESTRICTION_STATE_CHANGED")
drain()
check("ADDON_RESTRICTION_STATE_CHANGED while still restricted queues nothing", #recorded == 0)

resetRecorded()
env.secretAuras = false
fireGlobalEvent("ADDON_RESTRICTION_STATE_CHANGED")
drain()
local rosterLiftCount, sawTargetLift = 0, false
for _, r in ipairs(recorded) do
    if r.tier == "roster" and r.info == nil then rosterLiftCount = rosterLiftCount + 1 end
    if r.tier == "all" and r.unit == "target" and r.info == nil then sawTargetLift = true end
end
check("restriction lift in 5-man party queues active roster (5) + target (not 45)",
    rosterLiftCount == 5 and sawTargetLift)

-- 6. Secret-Payload & Full-Update Fast-Path -----------------------------------
print("[6] Secret-Payload & Full-Update Fast-Path")
do
    -- Non-secret isFullUpdate = true must short-circuit BEFORE PayloadIsSecret!
    local sentinelArr = { { auraInstanceID = 99, spellId = 1234 } }
    local fullDelta = { isFullUpdate = true, addedAuras = sentinelArr }
    probedValues[sentinelArr] = nil
    resetRecorded()
    fireUnitAura("player", fullDelta)
    check("non-secret isFullUpdate=true short-circuits before PayloadIsSecret (addedAuras not probed)",
        probedValues[sentinelArr] == nil)

    -- Subsequent delta on same unit while pendingUnits[unit] == true must skip probing updateInfo & arrays!
    local secondArr = { { auraInstanceID = 100, spellId = 5678 } }
    local secondDelta = { isFullUpdate = false, addedAuras = secondArr }
    probedValues[secondDelta] = nil
    probedValues[secondArr] = nil
    fireUnitAura("player", secondDelta)
    check("already-full pending unit short-circuits subsequent event without probing payload",
        probedValues[secondDelta] == nil and probedValues[secondArr] == nil)
    drain()
    local foundFast
    for _, r in ipairs(recorded) do if r.tier == "player" then foundFast = r end end
    check("short-circuited unit still dispatches ('player', nil)",
        foundFast ~= nil and foundFast.info == nil)
end

-- 7. Per-Subscriber Error Isolation & Unconditional Cleanup -------------------
print("[7] Per-Subscriber Error Isolation & Unconditional Cleanup")
do
    local handledErrors = 0
    _G.geterrorhandler = function()
        return function() handledErrors = handledErrors + 1 end
    end
    local laterPlayerRan = false
    local throwingSub = function() error("boom: throwing player subscriber") end
    local laterSub = function() laterPlayerRan = true end
    AuraEvents:Subscribe("player", throwingSub)
    AuraEvents:Subscribe("player", laterSub)

    -- Queue merged delta on party1 AND event on player in the same frame
    resetRecorded()
    local m1 = { addedAuras = { { auraInstanceID = 1, spellId = 11 } }, removedAuraInstanceIDs = {}, updatedAuraInstanceIDs = {} }
    local m2 = { addedAuras = { { auraInstanceID = 2, spellId = 22 } }, removedAuraInstanceIDs = {}, updatedAuraInstanceIDs = {} }
    fireUnitAura("party1", m1)
    fireUnitAura("party1", m2)
    fireUnitAura("player", nil)

    local okDrain, errDrain = pcall(drain)
    check("coalesce drain does not throw when a subscriber errors", okDrain, errDrain)
    check("error forwarded to geterrorhandler exactly once", handledErrors == 1)
    check("later sibling subscriber on same unit still ran", laterPlayerRan == true)

    local sawParty1 = false
    for _, r in ipairs(recorded) do
        if r.tier == "group" and r.unit == "party1" then
            sawParty1 = true
            check("merged accumulator on sibling unit wiped after drain",
                #r.info.addedAuras == 0)
        end
    end
    check("sibling unit party1 still dispatched despite throw on player", sawParty1)

    -- Drain again: pendingUnits must have been wiped unconditionally
    resetRecorded()
    coalesceFrame._onUpdate(coalesceFrame)
    check("pendingUnits wiped unconditionally (no stale re-dispatch)", #recorded == 0)

    AuraEvents:Unsubscribe("player", throwingSub)
    AuraEvents:Unsubscribe("player", laterSub)
end

-- 8. Review-Driven Edge Cases (Tooltip Throws, Reentrancy, Deactivation, UnitExists)
print("[8] Review-Driven Edge Cases")
do
    -- 8a. Throwing GameTooltip:GetUnit() (simulating secret UnitTokenFromGUID inside TooltipUtil)
    env.tooltipShown, env.tooltipUnit = true, "pet"
    triggerTooltipPostUnit(_G.GameTooltip)
    check("pet tooltip registered before GetUnit throw", #getActiveUnitAuraFrames("pet") == 1)

    local origGetUnit = _G.GameTooltip.GetUnit
    _G.GameTooltip.GetUnit = function()
        error("attempt to perform boolean test on a secret value (UnitTokenFromGUID)")
    end
    local okThrowTT, errThrowTT = pcall(triggerTooltipPostUnit, _G.GameTooltip)
    check("throwing GameTooltip:GetUnit() caught cleanly without propagating", okThrowTT, errThrowTT)
    check("previous tooltip registration cleared after GetUnit throw", #getActiveUnitAuraFrames("pet") == 0)
    _G.GameTooltip.GetUnit = origGetUnit

    -- 8b. Secret GameTooltip:IsShown() and IsForbidden() fail closed
    local origIsShown = _G.GameTooltip.IsShown
    local origIsForbidden = _G.GameTooltip.IsForbidden
    _G.GameTooltip.IsShown = function() return SecretSentinel.MakeSecretSentinel() end
    local okSecShown = pcall(triggerTooltipPostUnit, _G.GameTooltip)
    check("secret GameTooltip:IsShown() rejected without throw", okSecShown)
    _G.GameTooltip.IsShown = origIsShown

    _G.GameTooltip.IsForbidden = function() return SecretSentinel.MakeSecretSentinel() end
    local okSecForb = pcall(triggerTooltipPostUnit, _G.GameTooltip)
    check("secret GameTooltip:IsForbidden() rejected without throw", okSecForb)
    _G.GameTooltip.IsForbidden = origIsForbidden
    env.tooltipShown, env.tooltipUnit = false, nil

    -- 8c. Reentrant QueueAuraEvent during DispatchUnit does not mutate in-flight batch or get wiped
    local sawFirst, sawSecond = nil, nil
    local reentrantFired = false
    local sub1, sub2
    sub1 = function(unit, info)
        if unit == "player" and info and info.addedAuras then
            sawFirst = #info.addedAuras
            if not reentrantFired then
                reentrantFired = true
                fireUnitAura("player", {
                    addedAuras = { { auraInstanceID = 99, spellId = 999 } },
                    removedAuraInstanceIDs = {},
                    updatedAuraInstanceIDs = {},
                })
                fireUnitAura("player", {
                    addedAuras = { { auraInstanceID = 100, spellId = 1000 } },
                    removedAuraInstanceIDs = {},
                    updatedAuraInstanceIDs = {},
                })
            end
        end
    end
    sub2 = function(unit, info)
        if unit == "player" and info and info.addedAuras then
            sawSecond = #info.addedAuras
        end
    end
    AuraEvents:Subscribe("player", sub1)
    AuraEvents:Subscribe("player", sub2)
    fireUnitAura("player", {
        addedAuras = { { auraInstanceID = 91, spellId = 1 } },
        removedAuraInstanceIDs = {},
        updatedAuraInstanceIDs = {},
    })
    fireUnitAura("player", {
        addedAuras = { { auraInstanceID = 92, spellId = 2 } },
        removedAuraInstanceIDs = {},
        updatedAuraInstanceIDs = {},
    })
    drain()
    check("reentrant QueueAuraEvent during fanout does not mutate sibling's merged batch",
        sawFirst == 2 and sawSecond == 2,
        ("sawFirst=%s sawSecond=%s"):format(tostring(sawFirst), tostring(sawSecond)))
    check("reentrant QueueAuraEvent re-arms coalesceFrame for next frame", coalesceFrame._shown == true)
    sawFirst, sawSecond = nil, nil
    drain()
    check("reentrant events dispatch cleanly on subsequent drain without being wiped",
        sawFirst == 2 and sawSecond == 2,
        ("next sawFirst=%s sawSecond=%s"):format(tostring(sawFirst), tostring(sawSecond)))
    AuraEvents:Unsubscribe("player", sub1)
    AuraEvents:Unsubscribe("player", sub2)

    -- 8d. Self-unsubscription + new subscription during fanout does not skip sibling
    local visited = {}
    local sA, sB, sC
    sC = function(unit)
        if unit == "player" then visited[#visited + 1] = "C" end
    end
    sA = function(unit)
        if unit == "player" then
            visited[#visited + 1] = "A"
            AuraEvents:Unsubscribe("player", sA)
            AuraEvents:Subscribe("player", sC)
        end
    end
    sB = function(unit)
        if unit == "player" then visited[#visited + 1] = "B" end
    end
    AuraEvents:Subscribe("player", sA)
    AuraEvents:Subscribe("player", sB)
    fireUnitAura("player", nil)
    drain()
    local order = table.concat(visited, ",")
    check("self-unsubscribe + subscribe during fanout still delivers to sibling B",
        order == "A,B", order)
    AuraEvents:Unsubscribe("player", sB)
    AuraEvents:Unsubscribe("player", sC)

    -- 8e. Promoting an existing merged delta to full update releases accumulator cleanly
    local capturedMerged = nil
    local spyMerged = function(unit, info)
        if unit == "player" and info and info._isMerged then
            capturedMerged = info
        end
    end
    AuraEvents:Subscribe("player", spyMerged)
    -- First merge to inspect a pooled object, then promote a second merge to secret
    fireUnitAura("player", { addedAuras = { { auraInstanceID = 201, spellId = 1 } }, removedAuraInstanceIDs = {}, updatedAuraInstanceIDs = {} })
    fireUnitAura("player", { addedAuras = { { auraInstanceID = 202, spellId = 2 } }, removedAuraInstanceIDs = {}, updatedAuraInstanceIDs = {} })
    drain()
    check("pooled merged accumulator returned clean after drain",
        capturedMerged ~= nil and capturedMerged._isMerged == nil and #capturedMerged.addedAuras == 0)
    -- Re-acquire the exact same pooled accumulator, then promote it via secret delta
    fireUnitAura("player", { addedAuras = { { auraInstanceID = 203, spellId = 3 } }, removedAuraInstanceIDs = {}, updatedAuraInstanceIDs = {} })
    fireUnitAura("player", { addedAuras = { { auraInstanceID = 204, spellId = 4 } }, removedAuraInstanceIDs = {}, updatedAuraInstanceIDs = {} })
    fireUnitAura("player", SecretSentinel.MakeSecretSentinel())
    check("promoting merged delta to full update immediately wipes & releases accumulator",
        capturedMerged._isMerged == nil and #capturedMerged.addedAuras == 0)
    drain()
    AuraEvents:Unsubscribe("player", spyMerged)

    -- 8f. Throwing geterrorhandler cannot abort cleanup or sibling dispatch
    local origGEH = _G.geterrorhandler
    _G.geterrorhandler = function()
        return function() error("errorhandler exploded") end
    end
    local ranAfterBadHandler = false
    local errSub = function() error("sub fail") end
    local okSub = function() ranAfterBadHandler = true end
    AuraEvents:Subscribe("player", errSub)
    AuraEvents:Subscribe("player", okSub)
    fireUnitAura("player", nil)
    local okBadEH, errBadEH = pcall(drain)
    check("throwing geterrorhandler does not abort drain or skip siblings",
        okBadEH and ranAfterBadHandler, errBadEH)
    _G.geterrorhandler = origGEH
    AuraEvents:Unsubscribe("player", errSub)
    AuraEvents:Unsubscribe("player", okSub)

    -- 8g. Deactivation clears pending deltas & tooltip eligibility (nameplate token reuse + raid shrink)
    AuraEvents:Subscribe("nameplate", recNameplate)
    env.visiblePlates = { { unitToken = "nameplate6" } }
    fireGlobalEvent("PLAYER_ENTERING_WORLD")
    env.tooltipShown, env.tooltipUnit = true, "nameplate6"
    triggerTooltipPostUnit(_G.GameTooltip)
    resetRecorded()
    fireUnitAura("nameplate6", { addedAuras = { { auraInstanceID = 301, spellId = 10 } }, removedAuraInstanceIDs = {}, updatedAuraInstanceIDs = {} })
    -- Mob dies and another mob reuses nameplate6 in the SAME frame while tooltip is gone
    env.tooltipShown, env.tooltipUnit = false, nil
    triggerTooltipScript("OnHide")
    fireGlobalEvent("NAME_PLATE_UNIT_REMOVED", "nameplate6")
    fireGlobalEvent("NAME_PLATE_UNIT_ADDED", "nameplate6")
    local freshMobDelta = { addedAuras = { { auraInstanceID = 302, spellId = 20 } }, removedAuraInstanceIDs = {}, updatedAuraInstanceIDs = {} }
    fireUnitAura("nameplate6", freshMobDelta)
    drain()
    local np6AllCount, np6Rec = 0, nil
    for _, r in ipairs(recorded) do
        if r.unit == "nameplate6" and r.tier == "all" then np6AllCount = np6AllCount + 1 end
        if r.unit == "nameplate6" and r.tier == "nameplate" then np6Rec = r end
    end
    check("nameplate deactivation clears stale pending delta & all-eligibility before reuse",
        np6AllCount == 0 and np6Rec ~= nil and np6Rec.info == freshMobDelta)

    -- Raid shrink 20 -> 19 clears pending raid20 event
    env.inRaid, env.numGroupMembers = true, 20
    fireGlobalEvent("GROUP_ROSTER_UPDATE")
    resetRecorded()
    fireUnitAura("raid20", nil)
    env.numGroupMembers = 19
    fireGlobalEvent("GROUP_ROSTER_UPDATE")
    drain()
    local sawRaid20 = false
    for _, r in ipairs(recorded) do
        if r.unit == "raid20" then sawRaid20 = true end
    end
    check("deactivating raid20 clears pending event so removed unit does not dispatch", not sawRaid20)

    -- 8h. UnitExists seeds and preserves forbidden friendly plates omitted from C_NamePlate.GetNamePlates
    env.visiblePlates = { { unitToken = "nameplate6" } }
    _G.UnitExists = function(u)
        return u == "nameplate6" or u == "nameplate11"
    end
    fireGlobalEvent("PLAYER_ENTERING_WORLD")
    check("UnitExists seeds forbidden friendly nameplate11 omitted by GetNamePlates",
        #getActiveUnitAuraFrames("nameplate6") == 1 and #getActiveUnitAuraFrames("nameplate11") == 1)
    _G.UnitExists = nil

    -- 8i. Secret plates list and secret plate entry in GetNamePlates must NOT truth-test before issecretvalue
    local origGetPlates = _G.C_NamePlate.GetNamePlates
    _G.C_NamePlate.GetNamePlates = function() return SecretSentinel.MakeSecretSentinel() end
    local okSecPlates, errSecPlates = pcall(fireGlobalEvent, "PLAYER_ENTERING_WORLD")
    check("secret GetNamePlates() return rejected without truth-test throw", okSecPlates, errSecPlates)
    _G.C_NamePlate.GetNamePlates = function() return { SecretSentinel.MakeSecretSentinel() } end
    local okSecPlateEntry, errSecPlateEntry = pcall(fireGlobalEvent, "PLAYER_ENTERING_WORLD")
    check("secret plate element in GetNamePlates() rejected without truth-test throw", okSecPlateEntry, errSecPlateEntry)
    _G.C_NamePlate.GetNamePlates = origGetPlates

    -- 8j. FORBIDDEN_NAME_PLATE_UNIT_ADDED / REMOVED lifecycle & token-reuse cleanup
    env.visiblePlates = {}
    fireGlobalEvent("PLAYER_ENTERING_WORLD")
    fireGlobalEvent("FORBIDDEN_NAME_PLATE_UNIT_ADDED", "nameplate14")
    check("FORBIDDEN_NAME_PLATE_UNIT_ADDED activates nameplate14",
        #getActiveUnitAuraFrames("nameplate14") == 1)
    resetRecorded()
    fireUnitAura("nameplate14", { addedAuras = { { auraInstanceID = 401, spellId = 1 } }, removedAuraInstanceIDs = {}, updatedAuraInstanceIDs = {} })
    fireGlobalEvent("FORBIDDEN_NAME_PLATE_UNIT_REMOVED", "nameplate14")
    check("FORBIDDEN_NAME_PLATE_UNIT_REMOVED deactivates nameplate14",
        #getActiveUnitAuraFrames("nameplate14") == 0)
    fireGlobalEvent("FORBIDDEN_NAME_PLATE_UNIT_ADDED", "nameplate14")
    local freshForbiddenDelta = { addedAuras = { { auraInstanceID = 402, spellId = 2 } }, removedAuraInstanceIDs = {}, updatedAuraInstanceIDs = {} }
    fireUnitAura("nameplate14", freshForbiddenDelta)
    drain()
    local np14Rec
    for _, r in ipairs(recorded) do if r.tier == "nameplate" and r.unit == "nameplate14" then np14Rec = r end end
    check("forbidden nameplate token reuse does not merge old and new mob deltas",
        np14Rec ~= nil and np14Rec.info == freshForbiddenDelta)
    fireGlobalEvent("FORBIDDEN_NAME_PLATE_UNIT_REMOVED", "nameplate14")

    -- 8k. Direct tooltip switch (nameplate7 -> nameplate8 -> hide) clears nameplate7 eligibility
    AuraEvents:Unsubscribe("nameplate", recNameplate)
    env.tooltipShown, env.tooltipUnit = true, "nameplate7"
    triggerTooltipPostUnit(_G.GameTooltip)
    resetRecorded()
    fireUnitAura("nameplate7", { addedAuras = { { auraInstanceID = 501, spellId = 1 } }, removedAuraInstanceIDs = {}, updatedAuraInstanceIDs = {} })
    env.tooltipUnit = "nameplate8"
    triggerTooltipPostUnit(_G.GameTooltip)
    env.tooltipShown, env.tooltipUnit = false, nil
    triggerTooltipScript("OnHide")
    drain()
    local sawStaleNP7 = false
    for _, r in ipairs(recorded) do if r.unit == "nameplate7" and r.tier == "all" then sawStaleNP7 = true end end
    check("direct tooltip switch nameplate7->nameplate8->hide clears stale nameplate7 all-dispatch",
        not sawStaleNP7)

    -- 8l. Handoff between tooltipAuraFrame and nameplate frame preserves pending delta & all-eligibility
    env.visiblePlates = { { unitToken = "nameplate5" } }
    env.tooltipShown, env.tooltipUnit = true, "nameplate5"
    triggerTooltipPostUnit(_G.GameTooltip)
    resetRecorded()
    local handoffDelta1 = { addedAuras = { { auraInstanceID = 601, spellId = 1 } }, removedAuraInstanceIDs = {}, updatedAuraInstanceIDs = {} }
    fireUnitAura("nameplate5", handoffDelta1)
    AuraEvents:Subscribe("nameplate", recNameplate) -- tooltipAuraFrame -> nameplate frame handoff
    drain()
    local sawHandoffAll1 = false
    for _, r in ipairs(recorded) do if r.unit == "nameplate5" and r.tier == "all" then sawHandoffAll1 = true end end
    check("subscribe('nameplate') handoff preserves hovered tooltip pending 'all' dispatch", sawHandoffAll1)

    resetRecorded()
    local handoffDelta2 = { addedAuras = { { auraInstanceID = 602, spellId = 2 } }, removedAuraInstanceIDs = {}, updatedAuraInstanceIDs = {} }
    fireUnitAura("nameplate5", handoffDelta2)
    AuraEvents:Unsubscribe("nameplate", recNameplate) -- nameplate frame -> tooltipAuraFrame handoff
    drain()
    local sawHandoffAll2 = false
    for _, r in ipairs(recorded) do if r.unit == "nameplate5" and r.tier == "all" then sawHandoffAll2 = true end end
    check("unsubscribe('nameplate') handoff preserves hovered tooltip pending 'all' dispatch", sawHandoffAll2)
    env.tooltipShown, env.tooltipUnit = false, nil
    triggerTooltipScript("OnHide")

    -- 8m. Deactivation during an in-flight drain invalidates undispatched draining entries (order-independent)
    env.visiblePlates = { { unitToken = "nameplate3" }, { unitToken = "nameplate4" } }
    AuraEvents:Subscribe("nameplate", recNameplate)
    local replacementSawStale = false
    local killedVictims = {}
    local replacementSub = function(unit)
        if killedVictims[unit] then replacementSawStale = true end
    end
    local killerTriggered = false
    local killerSub = function(unit)
        if not killerTriggered then
            killerTriggered = true
            env.visiblePlates = {}
            for _, cand in ipairs({ "nameplate3", "nameplate4" }) do
                if cand ~= unit then
                    killedVictims[cand] = true
                    fireGlobalEvent("NAME_PLATE_UNIT_REMOVED", cand)
                end
            end
            AuraEvents:Subscribe("nameplate", replacementSub)
        end
    end
    AuraEvents:Subscribe("all", killerSub)
    AuraEvents:Subscribe("nameplate", killerSub)
    fireUnitAura("player", nil)
    fireUnitAura("nameplate3", nil)
    fireUnitAura("nameplate4", nil)
    drain()
    check("deactivating nameplate during in-flight drain prevents stale dispatch to replacement sub",
        killerTriggered and not replacementSawStale)
    AuraEvents:Unsubscribe("all", killerSub)
    AuraEvents:Unsubscribe("nameplate", killerSub)
    AuraEvents:Unsubscribe("nameplate", replacementSub)
    AuraEvents:Unsubscribe("nameplate", recNameplate)

    -- 8n. Reentrant pool-reuse + deactivating an already-dispatched merged unit must not wipe pending delta
    env.visiblePlates = { { unitToken = "nameplate9" }, { unitToken = "nameplate10" } }
    AuraEvents:Subscribe("nameplate", recNameplate)
    local firstMergedUnit = nil
    local queuedPlayerFromReentrant = false
    local poolSpySub = function(unit, info)
        if not firstMergedUnit and (unit == "nameplate9" or unit == "nameplate10") and info and info._isMerged then
            firstMergedUnit = unit
        elseif firstMergedUnit and not queuedPlayerFromReentrant and unit ~= firstMergedUnit then
            queuedPlayerFromReentrant = true
            -- Reacquire the just-released pooled merged accumulator for 'player'
            fireUnitAura("player", { addedAuras = { { auraInstanceID = 701, spellId = 101 } }, removedAuraInstanceIDs = {}, updatedAuraInstanceIDs = {} })
            fireUnitAura("player", { addedAuras = { { auraInstanceID = 702, spellId = 102 } }, removedAuraInstanceIDs = {}, updatedAuraInstanceIDs = {} })
            -- Now deactivate the already-dispatched unit -> ClearPendingUnit must NOT double-release 'player's accumulator!
            fireGlobalEvent("NAME_PLATE_UNIT_REMOVED", firstMergedUnit)
        end
    end
    local reentrantPlayerIDs = {}
    local playerCaptureSub = function(unit, info)
        if unit == "player" and info and info.addedAuras then
            for _, a in ipairs(info.addedAuras) do
                reentrantPlayerIDs[#reentrantPlayerIDs + 1] = a.auraInstanceID
            end
        end
    end
    AuraEvents:Subscribe("all", poolSpySub)
    AuraEvents:Subscribe("nameplate", poolSpySub)
    AuraEvents:Subscribe("player", playerCaptureSub)
    -- Queue merged deltas on both nameplate9 & nameplate10 plus a third unit (party1) so regardless of pairs() order,
    -- one merged nameplate finishes before a later unit triggers the reentrant reuse + deactivation.
    fireUnitAura("nameplate9", { addedAuras = { { auraInstanceID = 711, spellId = 1 } }, removedAuraInstanceIDs = {}, updatedAuraInstanceIDs = {} })
    fireUnitAura("nameplate9", { addedAuras = { { auraInstanceID = 712, spellId = 2 } }, removedAuraInstanceIDs = {}, updatedAuraInstanceIDs = {} })
    fireUnitAura("nameplate10", { addedAuras = { { auraInstanceID = 713, spellId = 3 } }, removedAuraInstanceIDs = {}, updatedAuraInstanceIDs = {} })
    fireUnitAura("nameplate10", { addedAuras = { { auraInstanceID = 714, spellId = 4 } }, removedAuraInstanceIDs = {}, updatedAuraInstanceIDs = {} })
    fireUnitAura("party1", nil)
    drain()
    drain() -- drain the reentrantly queued player batch
    check("deactivating already-dispatched merged unit does not double-release reused pooled accumulator",
        queuedPlayerFromReentrant and #reentrantPlayerIDs == 2
            and reentrantPlayerIDs[1] == 701 and reentrantPlayerIDs[2] == 702,
        ("triggered=%s count=%d"):format(tostring(queuedPlayerFromReentrant), #reentrantPlayerIDs))
    AuraEvents:Unsubscribe("all", poolSpySub)
    AuraEvents:Unsubscribe("nameplate", poolSpySub)
    AuraEvents:Unsubscribe("player", playerCaptureSub)
    AuraEvents:Unsubscribe("nameplate", recNameplate)

    -- 8o. Direct tooltip switch between two active dedicated nameplate frames clears previous unit's all-eligibility
    env.visiblePlates = { { unitToken = "nameplate7" }, { unitToken = "nameplate8" } }
    AuraEvents:Subscribe("nameplate", recNameplate)
    env.tooltipShown, env.tooltipUnit = true, "nameplate7"
    triggerTooltipPostUnit(_G.GameTooltip)
    resetRecorded()
    fireUnitAura("nameplate7", { addedAuras = { { auraInstanceID = 801, spellId = 1 } }, removedAuraInstanceIDs = {}, updatedAuraInstanceIDs = {} })
    env.tooltipUnit = "nameplate8"
    triggerTooltipPostUnit(_G.GameTooltip)
    env.tooltipShown, env.tooltipUnit = false, nil
    triggerTooltipScript("OnHide")
    drain()
    local sawCoveredNP7All, sawCoveredNP7Plate = false, false
    for _, r in ipairs(recorded) do
        if r.unit == "nameplate7" and r.tier == "all" then sawCoveredNP7All = true end
        if r.unit == "nameplate7" and r.tier == "nameplate" then sawCoveredNP7Plate = true end
    end
    check("direct tooltip switch across covered nameplates clears stale 'all' eligibility while keeping nameplate dispatch",
        not sawCoveredNP7All and sawCoveredNP7Plate)

    -- 8p. Hiding tooltip mid-drain clears drainingAllEligible for covered nameplate still queued in the batch.
    -- Because pendingUnits and drainingUnits double-buffer across two separate tables (A and B) that can
    -- have distinct hash layouts, run each candidate across both buffer parities (A, B, A, B). On each
    -- table, inserting the same 3 keys into the wiped table produces identical slot ordering, so by the
    -- pigeonhole principle at least one of (nameplate7, nameplate8) visits a peer first on BOTH A and B
    -- under every possible hash seed (mathematically 0% flake probability).
    env.inRaid, env.inGroup, env.numGroupMembers = false, true, 5
    fireGlobalEvent("GROUP_ROSTER_UPDATE")
    local candidatePasses = { "nameplate7", "nameplate7", "nameplate8", "nameplate8" }
    env.visiblePlates = { { unitToken = "nameplate7" }, { unitToken = "nameplate8" } }
    fireGlobalEvent("PLAYER_ENTERING_WORLD")

    local activeCandidate = nil
    local hidTooltipMidDrain = false
    local sawCandidateAllAfterHide = false
    local sawCandidatePlateAfterHide = false
    local function hideOnFirstPeer(unit)
        if unit ~= activeCandidate and not hidTooltipMidDrain then
            hidTooltipMidDrain = true
            env.tooltipShown, env.tooltipUnit = false, nil
            triggerTooltipScript("OnHide")
        end
    end
    local midDrainHideAllSub = function(unit)
        if unit == activeCandidate then
            if hidTooltipMidDrain then
                sawCandidateAllAfterHide = true
            end
        else
            hideOnFirstPeer(unit)
        end
    end
    local midDrainHidePlateSub = function(unit)
        if unit == activeCandidate then
            if hidTooltipMidDrain then
                sawCandidatePlateAfterHide = true
            end
        else
            hideOnFirstPeer(unit)
        end
    end
    AuraEvents:Subscribe("all", midDrainHideAllSub)
    AuraEvents:Subscribe("nameplate", midDrainHidePlateSub)
    local exercisedMidDrainHide = false
    for _, cand in ipairs(candidatePasses) do
        activeCandidate = cand
        hidTooltipMidDrain = false
        sawCandidateAllAfterHide = false
        sawCandidatePlateAfterHide = false
        env.tooltipShown, env.tooltipUnit = true, cand
        triggerTooltipPostUnit(_G.GameTooltip)
        fireUnitAura("player", nil)
        fireUnitAura("nameplate7", nil)
        fireUnitAura("nameplate8", nil)
        drain()
        if sawCandidatePlateAfterHide then
            exercisedMidDrainHide = true
        end
        if sawCandidateAllAfterHide then
            break
        end
    end
    check("hiding tooltip mid-drain invalidates drainingAllEligible for queued covered nameplate",
        exercisedMidDrainHide and not sawCandidateAllAfterHide,
        ("exercised=%s leakedAll=%s"):format(tostring(exercisedMidDrainHide), tostring(sawCandidateAllAfterHide)))
    AuraEvents:Unsubscribe("all", midDrainHideAllSub)
    AuraEvents:Unsubscribe("nameplate", midDrainHidePlateSub)
    AuraEvents:Unsubscribe("nameplate", recNameplate)

    -- 8q. PLAYER_ENTERING_WORLD recovers initially-forbidden tooltip AND immediately syncs visible unit
    do
        -- Spin up a fresh isolated instance where GameTooltip starts forbidden at Subscribe("all")
        local freshTTForbidden = true
        local freshTTShown, freshTTUnit = true, "focus"
        local freshHooks = {}
        local freshFrames = {}
        local freshLifecycle = nil
        local origCreate = _G.CreateFrame
        local origGT = _G.GameTooltip
        local origTDP = _G.TooltipDataProcessor
        local origEnum = _G.Enum
        local origHook = _G.hooksecurefunc
        _G.TooltipDataProcessor = nil
        _G.Enum = nil
        _G.hooksecurefunc = function(_, name, fn) freshHooks[name] = fn end
        _G.GameTooltip = {
            IsForbidden = function() return freshTTForbidden end,
            IsShown = function() return freshTTShown end,
            GetUnit = function() return "FocusTarget", freshTTUnit end,
            SetUnit = function() end,
            HasScript = function(_, s) return s == "OnTooltipCleared" end,
            HookScript = function(_, s, fn) freshHooks[s] = fn end,
        }
        _G.CreateFrame = function()
            local f = {
                _unitEvents = {},
                RegisterEvent = function(self, ev)
                    if ev == "PLAYER_ENTERING_WORLD" then freshLifecycle = self end
                end,
                UnregisterEvent = function(self, ev) self._unitEvents[ev] = nil end,
                RegisterUnitEvent = function(self, ev, u) self._unitEvents[ev] = u end,
                SetScript = function(self, s, fn) self["_s_" .. s] = fn end,
                Show = function(self) self._shown = true end,
                Hide = function(self) self._shown = false end,
            }
            freshFrames[#freshFrames + 1] = f
            return f
        end
        local freshNS = {}
        assert(loadfile("core/aura_events.lua"))("QUI", freshNS)
        local freshAE = freshNS.AuraEvents
        local sawFocusRecovery = false
        freshAE:Subscribe("all", function(u)
            if u == "focus" then sawFocusRecovery = true end
        end)
        check("initially forbidden GameTooltip skips hooks and focus registration at subscribe",
            freshHooks.OnShow == nil and freshHooks.SetUnit == nil)
        -- Now tooltip becomes allowed and is already visible showing 'focus' when PLAYER_ENTERING_WORLD fires
        freshTTForbidden = false
        freshLifecycle._s_OnEvent(freshLifecycle, "PLAYER_ENTERING_WORLD")
        local focusFrame = nil
        for _, f in ipairs(freshFrames) do
            if f._unitEvents.UNIT_AURA == "focus" then focusFrame = f end
        end
        if focusFrame and focusFrame._s_OnEvent then
            focusFrame._s_OnEvent(focusFrame, "UNIT_AURA", "focus", nil)
        end
        for _, f in ipairs(freshFrames) do
            if f._shown and f._s_OnUpdate then f._s_OnUpdate(f) end
        end
        check("PLAYER_ENTERING_WORLD installs deferred tooltip hooks AND syncs already-visible focus unit",
            freshHooks.OnShow ~= nil and freshHooks.SetUnit ~= nil and focusFrame ~= nil and sawFocusRecovery)
        _G.CreateFrame = origCreate
        _G.GameTooltip = origGT
        _G.TooltipDataProcessor = origTDP
        _G.Enum = origEnum
        _G.hooksecurefunc = origHook
    end

    -- Restore party state for final assertions below
    env.inRaid, env.inGroup, env.numGroupMembers = false, true, 5
    fireGlobalEvent("GROUP_ROSTER_UPDATE")
end

-- Final zero global UNIT_AURA assertion across the ENTIRE test run!
-- Also verify subscriber-count teardown in a party: dropping roster/group/all
-- while keeping player unregisters party1..4 and target, leaving only player.
AuraEvents:Unsubscribe("roster", recRoster)
AuraEvents:Unsubscribe("group", recGroup)
AuraEvents:Unsubscribe("all", recAll)
check("party with player-only sub unregisters party1..4 & target, keeping only player",
    countAllActiveUnitAuraFrames() == 1
        and #getActiveUnitAuraFrames("player") == 1
        and #getActiveUnitAuraFrames("party1") == 0
        and #getActiveUnitAuraFrames("target") == 0)
AuraEvents:Unsubscribe("player", recPlayer)
check("unsubscribing last player sub leaves 0 active UNIT_AURA frames",
    countAllActiveUnitAuraFrames() == 0)

check("ZERO global RegisterEvent('UNIT_AURA') calls across entire lifecycle",
    globalUnitAuraRegCount == 0)

SecretSentinel.RestoreSecretStub(restoreSecretStub)

if fails > 0 then
    error(fails .. " failure(s) in perf_08_aura_events_test (" .. checks .. " checks)")
end
print(("OK: perf_08_aura_events_test (%d/%d checks passed)"):format(checks, checks))
