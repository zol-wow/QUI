-- luacheck: globals UIParent SlashCmdList BINDING_HEADER_QUI_ACTIONBARS WOW_PROJECT_MAINLINE WOW_PROJECT_ID RANGE_INDICATOR GetBuildInfo CreateFrame InCombatLockdown GetTime HasAction hooksecurefunc RegisterStateDriver UnregisterStateDriver LibStub GetCVar SetActionUIButton GetActionTexture GetActionText GetActionCount IsEquippedAction IsAttackAction IsCurrentAction IsAutoRepeatAction GetActionInfo IsUsableAction IsActionInRange C_Timer C_LossOfControl C_ActionBar C_SpellActivationOverlay wipe
--
-- tools/perf_tests/perf_16_actionbars_test.lua
-- Regression + performance test for optimization #16:
--   - ActionBarsEnv __index bottleneck elimination & __declared isolation
--   - Dense active-button iteration & sync with direct table mutations / GC
--   - Cached ActionBarsOwned._visibleInLayout updated by LayoutNativeButtons
--   - Optimistic batch SafeCall error isolation in UpdateAllCooldowns
--   - Dynamic _G mock swap compatibility & single-slot ACTIONBAR_SLOT_CHANGED
--
-- Run: /Users/zol/.local/bin/luajit tools/perf_tests/perf_16_actionbars_test.lua

local function noop() end

function wipe(tbl)
    for k in pairs(tbl) do
        tbl[k] = nil
    end
    return tbl
end

---------------------------------------------------------------------------
-- 1. ActionBarsEnv isolation, __declared semantics, and builtin pre-seeding
---------------------------------------------------------------------------
do
    local envNs = {}
    assert(loadfile("QUI_ActionBars/actionbars/actionbars_env.lua"))("QUI", envNs)
    local env = assert(envNs.ActionBarsEnv, "ActionBarsEnv should be created")

    -- Standard Lua builtins must resolve directly via rawget(env, k) (no __index).
    for _, name in ipairs({
        "_G", "pairs", "ipairs", "next", "type", "tonumber", "tostring",
        "pcall", "rawget", "rawset", "select", "setmetatable", "getmetatable",
        "math", "string", "table", "wipe",
    }) do
        assert(rawget(env, name) ~= nil, "builtin '" .. name .. "' should be pre-seeded directly on env")
    end

    -- __declared keys must stay nil even when _G defines the same name.
    env.__declared.QUI_Perf16DeclaredTest = true
    _G.QUI_Perf16DeclaredTest = "from_G"
    assert(env.QUI_Perf16DeclaredTest == nil,
        "declared-but-unassigned key must return nil instead of falling through to _G")
    env.QUI_Perf16DeclaredTest = "from_env"
    assert(env.QUI_Perf16DeclaredTest == "from_env",
        "assigned declared key must read back from env")
    env.QUI_Perf16DeclaredTest = nil
    assert(env.QUI_Perf16DeclaredTest == nil,
        "cleared declared key must stay isolated from _G")
    _G.QUI_Perf16DeclaredTest = nil

    -- SetChunkEnv must redirect writes to env, never leaking into _G.
    local loadChunk = loadstring or load
    local chunk = assert(loadChunk([[
        local ADDON_NAME, ns = ...
        local env = ns.ActionBarsEnv
        env.SetChunkEnv(1, env)
        QUI_Perf16LeakCheck = 42
        return rawget(_G, "QUI_Perf16LeakCheck"), QUI_Perf16LeakCheck
    ]], "perf16-env-check"))
    local gVal, eVal = chunk("QUI", envNs)
    assert(gVal == nil and eVal == 42 and env.QUI_Perf16LeakCheck == 42,
        "SetChunkEnv must isolate writes in ActionBarsEnv")
end

---------------------------------------------------------------------------
-- 2. Full ActionBars runtime harness
---------------------------------------------------------------------------
local methods
methods = {
    GetAttribute = function(self, name) return self.attributes[name] end,
    SetAttribute = function(self, name, value) self.attributes[name] = value end,
    SetScript = function(self, script, handler) self.scripts[script] = handler end,
    GetScript = function(self, script) return self.scripts[script] end,
    HookScript = function(self, script, handler)
        local prev = self.scripts[script]
        if prev then
            self.scripts[script] = function(...) prev(...); handler(...) end
        else
            self.scripts[script] = handler
        end
    end,
    SetFrameRef = function(self, name, ref) self.frameRefs[name] = ref end,
    GetFrameRef = function(self, name) return self.frameRefs[name] end,
    Show = function(self) self.shown = true end,
    Hide = function(self) self.shown = false end,
    IsShown = function(self) return self.shown end,
    IsVisible = function(self) return self.shown end,
    GetFrameLevel = function(self) return self.frameLevel end,
    SetFrameLevel = function(self, level) self.frameLevel = level end,
    GetWidth = function(self) return self.width or 45 end,
    GetHeight = function(self) return self.height or 45 end,
    SetSize = function(self, w, h) self.width = w; self.height = h end,
    SetScale = noop,
    SetAlpha = function(self, a) self.alpha = a end,
    GetAlpha = function(self) return self.alpha or 1 end,
    ClearAllPoints = noop,
    SetPoint = noop,
    SetAllPoints = noop,
    SetClampedToScreen = noop,
    SetHideCountdownNumbers = noop,
    SetDrawSwipe = noop,
    SetSwipeColor = noop,
    SetChecked = function(self, checked) self.checked = checked end,
    UpdateCount = function(self) self.countUpdates = (self.countUpdates or 0) + 1 end,
    SetCooldownFromDurationObject = function(self, dur)
        if self.throwOnSet then error("sink throw") end
        self.lastDurationObject = dur
    end,
    Clear = function(self)
        self.cleared = (self.cleared or 0) + 1
        self.lastDurationObject = nil
    end,
    CanChangeProtectedState = function() return true end,
    SetColorTexture = noop,
    SetBlendMode = noop,
    SetTexture = noop,
    SetVertexColor = noop,
    SetText = noop,
    SetDesaturated = noop,
    SetShown = function(self, shown) self.shown = shown and true or false end,
    CreateTexture = function() return setmetatable({ shown = false, attributes = {}, scripts = {}, frameRefs = {}, frameLevel = 1 }, { __index = methods }) end,
    GetParent = function(self) return self.parent end,
    SetParent = function(self, p) self.parent = p end,
    RegisterEvent = noop,
    RegisterUnitEvent = noop,
    UnregisterEvent = noop,
    UnregisterAllEvents = noop,
}
local frameMT = { __index = methods }
local function NewFrame(parent)
    return setmetatable({
        parent = parent,
        shown = true,
        attributes = {},
        scripts = {},
        frameRefs = {},
        frameLevel = 1,
    }, frameMT)
end

UIParent = NewFrame()
SlashCmdList = {}
BINDING_HEADER_QUI_ACTIONBARS = ""
WOW_PROJECT_MAINLINE = 1
WOW_PROJECT_ID = WOW_PROJECT_MAINLINE
RANGE_INDICATOR = ""

function GetBuildInfo() return "12.1.0", "69299", "Aug 1 2026", 120100 end
function CreateFrame(_, _, parent) return NewFrame(parent) end

local inCombat = true
function InCombatLockdown() return inCombat end
local now = 1
function GetTime() return now end
function HasAction(action) return action and action > 0 end
function hooksecurefunc() end
function RegisterStateDriver() end
function UnregisterStateDriver() end
function LibStub() return nil end
function GetCVar() return "0" end
function SetActionUIButton() end
function GetActionTexture() return 134400 end
function GetActionText() return "" end
function GetActionCount() return 0 end
function IsEquippedAction() return false end
function IsAttackAction() return false end
function IsCurrentAction(action) return action == 1 end
function IsAutoRepeatAction() return false end
function GetActionInfo() return nil end
function IsUsableAction() return true, false end
function IsActionInRange() return true end
C_Timer = { After = function(_, cb) if cb then cb() end end }

local activeCd = { isActive = true }
local idleCd = { isActive = false }
local noCharge = { currentCharges = 0, maxCharges = 0, isActive = false }
local hasCharge = { currentCharges = 1, maxCharges = 2, isActive = true }
local noLoc = { isActive = false, shouldReplaceNormalCooldown = false }
local activeLoc = { isActive = true, shouldReplaceNormalCooldown = false }
local cdDurObj = { token = "cd-dur" }
local chargeDurObj = { token = "charge-dur" }
local locDurObj = { token = "loc-dur" }

local locCount = 0
local locQueries = 0
C_LossOfControl = {
    GetActiveLossOfControlDataCount = function()
        locQueries = locQueries + 1
        return locCount
    end,
}

C_ActionBar = {
    GetActionCooldown = function(action)
        return (action % 3 == 0) and activeCd or idleCd
    end,
    GetActionCooldownDuration = function() return cdDurObj end,
    GetActionCharges = function(action)
        return (action % 12 == 0) and hasCharge or noCharge
    end,
    GetActionChargeDuration = function() return chargeDurObj end,
    GetActionLossOfControlCooldownInfo = function()
        return locCount > 0 and activeLoc or noLoc
    end,
    GetActionLossOfControlCooldownDuration = function() return locDurObj end,
    EnableActionRangeCheck = noop,
}
C_SpellActivationOverlay = { IsSpellOverlayed = function() return false end }

local db = {
    enabled = true,
    global = { rangeIndicator = true, usabilityIndicator = true, iconSize = 36, buttonSpacing = 2 },
    bars = {},
}
for b = 1, 6 do
    db.bars["bar" .. b] = { ownedLayout = { orientation = "horizontal", columns = 12, iconCount = 12 } }
end

local ns = {
    Helpers = {
        GetCore = function() return {} end,
        CreateDBGetter = function() return function() return db end end,
        CreateStateTable = function()
            local state = setmetatable({}, { __mode = "k" })
            local function get(frame)
                local entry = state[frame]
                if not entry then entry = {}; state[frame] = entry end
                return entry
            end
            return state, get
        end,
        SafeToNumber = function(v, fb) return type(v) == "number" and v or fb end,
        SafeValue = function(v, fb) return v == nil and fb or v end,
        IsSecretValue = function() return false end,
        CanMutateCooldown = function() return true end,
        ClearCooldown = function(f) f:Clear() end,
        IsEditModeShown = function() return false end,
    },
    LSM = { Fetch = function() return nil end },
    DebugRegister = function() end,
}

assert(loadfile("core/safecall.lua"))("QUI", ns)
local realSafeCall = ns.SafeCall
local safeCallCount = 0
ns.SafeCall = function(policy, fn, ...)
    safeCallCount = safeCallCount + 1
    return realSafeCall(policy, fn, ...)
end

assert(loadfile("QUI_ActionBars/actionbars/actionbars_env.lua"))("QUI", ns)
assert(loadfile("QUI_ActionBars/actionbars/actionbars.lua"))("QUI", ns)
assert(loadfile("QUI_ActionBars/actionbars/actionbars_helpers.lua"))("QUI", ns)
assert(loadfile("QUI_ActionBars/actionbars/actionbars_layout.lua"))("QUI", ns)
assert(loadfile("QUI_ActionBars/actionbars/actionbars_builder.lua"))("QUI", ns)
assert(loadfile("QUI_ActionBars/actionbars/actionbars_petstance.lua"))("QUI", ns)
assert(loadfile("QUI_ActionBars/actionbars/actionbars_cooldowns.lua"))("QUI", ns)
assert(loadfile("QUI_ActionBars/actionbars/actionbars_glow.lua"))("QUI", ns)
assert(loadfile("QUI_ActionBars/actionbars/actionbars_events.lua"))("QUI", ns)
assert(loadfile("QUI_ActionBars/actionbars/actionbars_skinning.lua"))("QUI", ns)
assert(loadfile("QUI_ActionBars/actionbars/actionbars_usability.lua"))("QUI", ns)

local env = ns.ActionBarsEnv
local ab = ns.ActionBarsOwned
ab.initialized = true

-- Build 6 bars x 12 buttons = 72 active buttons.
local allButtons = {}
local function makeActionButton(barKey, idx, slot)
    local btn = NewFrame()
    btn.attributes.action = slot
    btn._quiBarKey = barKey
    btn._quiButtonIndex = idx
    btn.icon = NewFrame(btn)
    btn.Border = NewFrame(btn)
    btn.Name = NewFrame(btn)
    btn.Count = NewFrame(btn)
    btn.cooldown = NewFrame(btn)
    return btn
end

inCombat = false
for b = 1, 6 do
    local bk = "bar" .. b
    ab.containers[bk] = NewFrame()
    ab.nativeButtons[bk] = {}
    for i = 1, 12 do
        local slot = (b - 1) * 12 + i
        local btn = makeActionButton(bk, i, slot)
        ab.nativeButtons[bk][i] = btn
        allButtons[#allButtons + 1] = btn
        ab._SetActiveButton(btn, true, true)
    end
    env.LayoutNativeButtons(bk)
end

---------------------------------------------------------------------------
-- 3. Verify LayoutNativeButtons caches _visibleInLayout (weak table, no
--    custom field on Blizzard frames), prunes hidden, and restores on expand
---------------------------------------------------------------------------
for i = 1, 12 do
    local btn = ab.nativeButtons.bar1[i]
    assert(ab._visibleInLayout[btn] == true,
        "laid-out visible buttons must cache _visibleInLayout = true")
    assert(rawget(btn, "_quiVisibleInLayout") == nil,
        "must not stamp _quiVisibleInLayout directly onto button frames")
end
db.bars.bar1.ownedLayout.iconCount = 6
env.LayoutNativeButtons("bar1")
for i = 1, 6 do
    assert(ab._visibleInLayout[ab.nativeButtons.bar1[i]] == true, "slots 1..6 must remain visible")
    assert(ab._activeButtons[ab.nativeButtons.bar1[i]] == true, "slots 1..6 must remain active")
end
for i = 7, 12 do
    assert(ab._visibleInLayout[ab.nativeButtons.bar1[i]] == false, "slots 7..12 must cache _visibleInLayout = false")
    assert(ab._activeButtons[ab.nativeButtons.bar1[i]] == nil, "slots 7..12 must be pruned from _activeButtons")
    assert(ab._activeStandardButtons[ab.nativeButtons.bar1[i]] == nil, "slots 7..12 must be pruned from _activeStandardButtons")
end
-- Restore bar1 to 12 buttons: LayoutNativeButtons MUST automatically restore active membership!
db.bars.bar1.ownedLayout.iconCount = 12
env.LayoutNativeButtons("bar1")
for i = 7, 12 do
    local btn = ab.nativeButtons.bar1[i]
    assert(ab._visibleInLayout[btn] == true, "restored slots 7..12 must flip _visibleInLayout back to true")
    assert(ab._activeButtons[btn] == true, "expanding layout must restore slot " .. i .. " to _activeButtons automatically")
    assert(ab._activeStandardButtons[btn] == true, "expanding layout must restore slot " .. i .. " to _activeStandardButtons automatically")
end
-- Verify restored slot 9 actually receives cooldown updates
allButtons[9].cooldown.lastDurationObject = nil
now = now + 1
ab.UpdateAllCooldowns()
assert(allButtons[9].cooldown.lastDurationObject == cdDurObj,
    "restored slot 9 after layout 12->6->12 must receive cooldown updates")

---------------------------------------------------------------------------
-- 4. Verify optimistic batch SafeCall error isolation + LoC batch gating
---------------------------------------------------------------------------
inCombat = true
-- Throw on first, middle, and last buttons; remaining 69 must still update.
allButtons[3].cooldown.throwOnSet = true
allButtons[36].cooldown.throwOnSet = true
allButtons[72].cooldown.throwOnSet = true
for i = 1, #allButtons do
    allButtons[i].cooldown.lastDurationObject = nil
end

-- Silence expected error reports during the throw test
local prevGetErrHandler = _G.geterrorhandler
_G.geterrorhandler = function() return noop end

now = now + 1
safeCallCount = 0
locQueries = 0
local ok, err = pcall(ab.UpdateAllCooldowns)
assert(ok, "UpdateAllCooldowns must survive multiple throwing buttons: " .. tostring(err))
assert(safeCallCount <= 4,
    "batch runner should only resume on actual throws (got " .. safeCallCount .. " SafeCall calls)")
assert(locQueries == 1,
    "LoC gate should query GetActiveLossOfControlDataCount at most once per batch (got " .. locQueries .. ")")

for i = 1, #allButtons do
    if i % 3 == 0 and i ~= 3 and i ~= 36 and i ~= 72 then
        assert(allButtons[i].cooldown.lastDurationObject == cdDurObj,
            "healthy button #" .. i .. " must still receive its DurationObject when siblings throw")
    end
end

allButtons[3].cooldown.throwOnSet = nil
allButtons[36].cooldown.throwOnSet = nil
allButtons[72].cooldown.throwOnSet = nil
_G.geterrorhandler = prevGetErrHandler

-- Verify LoC toggling on -> off across consecutive batches
locCount = 1
now = now + 1
ab.UpdateAllCooldowns()
assert(allButtons[1]._quiLoCCooldown and allButtons[1]._quiLoCCooldown.lastDurationObject == locDurObj,
    "LoC swipe must paint when LoC becomes active")
locCount = 0
now = now + 1
ab.UpdateAllCooldowns()
assert(allButtons[1]._quiLoCCooldown.cleared and allButtons[1]._quiLoCCooldown.cleared >= 1,
    "LoC swipe must clear when LoC ends")

---------------------------------------------------------------------------
-- 5. Verify direct table mutation, replacement, and weak-ref GC safety
---------------------------------------------------------------------------
do
    local extraBtn = makeActionButton("bar1", 1, 3)
    ab._visibleInLayout[extraBtn] = true
    ab._activeButtons[extraBtn] = true -- direct write bypassing _SetActiveButton
    now = now + 1
    ab.UpdateAllCooldowns()
    assert(extraBtn.cooldown.lastDurationObject == cdDurObj,
        "direct _activeButtons[btn] = true must be observed by dense list")

    -- Direct deletion bypassing _RemoveActiveButton
    ab._activeButtons[extraBtn] = nil
    extraBtn.cooldown.lastDurationObject = nil
    now = now + 1
    ab.UpdateAllCooldowns()
    assert(extraBtn.cooldown.lastDurationObject == nil,
        "direct _activeButtons[btn] = nil must stop updating and compact dense list")

    -- Weak-reference GC safety: unreferenced button in _activeButtons must collect
    local weakCheck = setmetatable({}, { __mode = "v" })
    do
        local ephemeral = makeActionButton("bar1", 1, 3)
        ab._visibleInLayout[ephemeral] = true
        weakCheck[1] = ephemeral
        ab._SetActiveButton(ephemeral, true, true)
    end
    collectgarbage("collect")
    collectgarbage("collect")
    assert(weakCheck[1] == nil,
        "dense active button list must use weak values so unreferenced buttons can be GC'd")
    now = now + 1
    ab.UpdateAllCooldowns() -- must compact GC'd hole without error

    -- External table replacement + subsequent direct mutation
    local savedActive = ab._activeButtons
    local repA = makeActionButton("bar1", 1, 3)
    local repB = makeActionButton("bar1", 2, 6)
    ab._activeButtons = { [repA] = true }
    now = now + 1
    ab.UpdateAllCooldowns()
    assert(repA.cooldown.lastDurationObject == cdDurObj, "replaced _activeButtons table must work")
    ab._activeButtons[repB] = true
    now = now + 1
    ab.UpdateAllCooldowns()
    assert(repB.cooldown.lastDurationObject == cdDurObj,
        "subsequent writes to an externally replaced _activeButtons table must remain visible")
    ab._activeButtons = savedActive
end

---------------------------------------------------------------------------
-- 6. Verify dynamic _G swap compatibility, usability/glow/slot hot paths
---------------------------------------------------------------------------
do
    local customUsableCalls = 0
    IsUsableAction = function()
        customUsableCalls = customUsableCalls + 1
        return false, false
    end
    ab.UpdateUsabilityPolling()
    assert(customUsableCalls > 0, "swapped _G.IsUsableAction must remain visible after file load")

    local rangeEvent = env.usabilityState.checkFrame:GetScript("OnEvent")
    rangeEvent(env.usabilityState.checkFrame, "ACTION_RANGE_CHECK_UPDATE", 1, false, true)
    rangeEvent(env.usabilityState.checkFrame, "ACTION_USABLE_CHANGED", { { slot = 1 } })

    -- States, counts, visuals, and proc glow show/hide
    now = now + 1
    ab.UpdateAllButtonStates()
    assert(allButtons[1].checked == true and allButtons[2].checked == false,
        "UpdateAllButtonStates must update checked state via dense list")
    now = now + 1
    ab.UpdateAllButtonCounts()
    assert(allButtons[1].countUpdates and allButtons[1].countUpdates >= 1,
        "UpdateAllButtonCounts must update counts via dense list")

    local glowStarts = 0
    ns.IconGlow = {
        Start = function() glowStarts = glowStarts + 1 end,
        Stop = noop,
    }
    GetActionInfo = function(slot)
        if slot == 5 then return "spell", 5555 end
        return nil
    end
    ab.OnSpellActivationGlowShow(5555)
    assert(glowStarts == 1, "OnSpellActivationGlowShow must activate only the matching button")
    ab.OnSpellActivationGlowHide(5555)

    -- Single-slot ACTIONBAR_SLOT_CHANGED must only touch buttons mapped to that slot
    -- (1 visual, 1 cooldown, 1 glow, AND targeted usability — not all 72 buttons!)
    do
        local realSafeUpdate = ab.SafeUpdate
        local realUpdateCd = ab.UpdateCooldown
        local realUpdateGlow = ab.UpdateOverlayGlow
        local realUpdateUsability = env.UpdateButtonUsability
        local touchedVisual, touchedCd, touchedGlow, touchedUsability = {}, {}, {}, {}
        local totalUsabilityCalls = 0
        ab.SafeUpdate = function(b, skip)
            touchedVisual[b] = (touchedVisual[b] or 0) + 1
            return realSafeUpdate(b, skip)
        end
        ab.UpdateCooldown = function(b)
            touchedCd[b] = (touchedCd[b] or 0) + 1
            return realUpdateCd(b)
        end
        ab.UpdateOverlayGlow = function(b)
            touchedGlow[b] = (touchedGlow[b] or 0) + 1
            return realUpdateGlow(b)
        end
        env.UpdateButtonUsability = function(b, s)
            totalUsabilityCalls = totalUsabilityCalls + 1
            touchedUsability[b] = (touchedUsability[b] or 0) + 1
            return realUpdateUsability(b, s)
        end

        ab.RefreshUsabilityButtons()
        totalUsabilityCalls = 0
        touchedUsability = {}

        env.OnOwnedEvent(nil, "ACTIONBAR_SLOT_CHANGED", 15)
        env.abSlotFrame:GetScript("OnUpdate")(env.abSlotFrame)
        assert(touchedVisual[allButtons[15]] == 1, "targeted slot 15 must get 1 SafeUpdate")
        assert(touchedCd[allButtons[15]] == 1,
            "targeted slot 15 must get 1 UpdateCooldown (got " .. tostring(touchedCd[allButtons[15]]) .. ")")
        assert(touchedGlow[allButtons[15]] == 1,
            "targeted slot 15 must get 1 UpdateOverlayGlow (got " .. tostring(touchedGlow[allButtons[15]]) .. ")")
        assert(totalUsabilityCalls == 1 and touchedUsability[allButtons[15]] == 1,
            "single-slot change must run targeted usability (1 button, got " .. totalUsabilityCalls .. ")")
        assert(touchedVisual[allButtons[1]] == nil and touchedVisual[allButtons[72]] == nil,
            "unrelated slots must not be refreshed on single-slot ACTIONBAR_SLOT_CHANGED")

        ab.SafeUpdate = realSafeUpdate
        ab.UpdateCooldown = realUpdateCd
        ab.UpdateOverlayGlow = realUpdateGlow
        env.UpdateButtonUsability = realUpdateUsability
    end

    -- 6b. Swap-remove during UpdateAllButtonVisuals must NOT skip tail buttons!
    do
        local realSafeUpdate = ab.SafeUpdate
        local visited = {}
        local visitCount = 0
        -- Prime first run so we exercise the dense-list UpdateAllButtonVisuals path
        now = now + 1
        ab.UpdateAllButtonVisuals()
        ab.SafeUpdate = function(b)
            visited[b] = (visited[b] or 0) + 1
            visitCount = visitCount + 1
            if b == allButtons[1] or b == allButtons[2] then
                ab._RemoveActiveButton(b)
            end
        end
        now = now + 1
        ab.UpdateAllButtonVisuals()
        ab.SafeUpdate = realSafeUpdate
        assert(visitCount == 72,
            "UpdateAllButtonVisuals must visit all 72 buttons even when slots 1 & 2 remove themselves mid-pass (got " .. visitCount .. ")")
        assert(visited[allButtons[71]] == 1 and visited[allButtons[72]] == 1,
            "tail buttons 71 & 72 swapped into indices 1 & 2 must not be skipped")
        ab._SetActiveButton(allButtons[1], true, true)
        ab._SetActiveButton(allButtons[2], true, true)
    end

    -- 6c. Fallback cooldown collection (empty active sets) must isolate GetAttribute errors & end batch cleanly
    do
        local savedGetErr = _G.geterrorhandler
        _G.geterrorhandler = function() return noop end
        for i = 1, #allButtons do ab._RemoveActiveButton(allButtons[i]) end
        local origGetAttr4 = allButtons[4].GetAttribute
        allButtons[4].GetAttribute = function() error("injected GetAttribute failure") end
        allButtons[3].cooldown.lastDurationObject = nil
        allButtons[6].cooldown.lastDurationObject = nil
        now = now + 1
        local okFb, errFb = pcall(ab.UpdateAllCooldowns)
        allButtons[4].GetAttribute = origGetAttr4
        _G.geterrorhandler = savedGetErr
        assert(okFb, "fallback UpdateAllCooldowns must catch GetAttribute error: " .. tostring(errFb))
        assert(allButtons[3].cooldown.lastDurationObject == cdDurObj
            and allButtons[6].cooldown.lastDurationObject == cdDurObj,
            "healthy buttons 3 and 6 must still update when button 4 throws in fallback path")
        for i = 1, #allButtons do ab._SetActiveButton(allButtons[i], true, true) end
    end

    -- 6d. Standard-list compaction must NOT remove a button from general _activeButtons
    do
        local targetBtn = allButtons[10]
        rawset(ab._activeStandardButtons, targetBtn, nil)
        ab.UpdateAllButtonUsability()
        assert(ab._activeButtons[targetBtn] == true,
            "compacting stale _activeStandardButtons must preserve general _activeButtons membership")
        ab._SetActiveButton(targetBtn, true, true)
    end

    -- 6e. Whole-table _G.C_ActionBar & _G.C_LossOfControl replacement is observed immediately
    do
        local origAB = _G.C_ActionBar
        local origLoC = _G.C_LossOfControl
        local newABCalled, newLoCCalled = 0, 0
        _G.C_ActionBar = setmetatable({
            GetActionCooldown = function(slot)
                newABCalled = newABCalled + 1
                return origAB.GetActionCooldown(slot)
            end,
        }, { __index = origAB })
        _G.C_LossOfControl = {
            GetActiveLossOfControlDataCount = function()
                newLoCCalled = newLoCCalled + 1
                return 0
            end,
        }
        now = now + 1
        ab.UpdateAllCooldowns()
        _G.C_ActionBar = origAB
        _G.C_LossOfControl = origLoC
        assert(newABCalled > 0 and newLoCCalled > 0,
            "replacing _G.C_ActionBar and _G.C_LossOfControl tables must be observed immediately")
    end

    -- 6f. Transient LoC query failure must NOT poison remaining idle buttons in same batch
    do
        local savedGetErr = _G.geterrorhandler
        _G.geterrorhandler = function() return noop end
        local origLoCFn = _G.C_LossOfControl.GetActiveLossOfControlDataCount
        local calls = 0
        _G.C_LossOfControl.GetActiveLossOfControlDataCount = function()
            calls = calls + 1
            if calls == 1 then error("transient LoC API failure") end
            return 1
        end
        now = now + 1
        local okLoc = pcall(ab.UpdateAllCooldowns)
        _G.C_LossOfControl.GetActiveLossOfControlDataCount = origLoCFn
        _G.geterrorhandler = savedGetErr
        assert(okLoc and calls == 2,
            "transient LoC query failure must not publish stale _locGateAt before succeeding (calls=" .. calls .. ")")
    end

    -- 6g. Layout shrink (12 -> 6 -> 0) and expansion (0 -> 12) must reconcile buttonsBySlot / rangeSlots automatically
    do
        local rangeEnabled = {}
        local origEnableRC = _G.C_ActionBar.EnableActionRangeCheck
        _G.C_ActionBar.EnableActionRangeCheck = function(slot, enabled)
            rangeEnabled[slot] = enabled
        end
        ab.RefreshUsabilityButtons()
        local bar1Btns = ab.nativeButtons.bar1
        assert(env.usabilityState.buttonsBySlot[9] and env.usabilityState.buttonsBySlot[9][bar1Btns[9]],
            "precondition: slot 9 tracked while bar1 has 12 buttons")
        -- Shrink bar1 12 -> 6 WITHOUT manual RefreshUsabilityButtons()
        db.bars.bar1.ownedLayout.iconCount = 6
        env.LayoutNativeButtons("bar1")
        assert(env.usabilityState.buttonsBySlot[9] == nil and rangeEnabled[9] == false,
            "shrinking bar1 12->6 must automatically remove slot 9 from buttonsBySlot & disable range check")
        -- Shrink bar1 6 -> 0 WITHOUT manual RefreshUsabilityButtons()
        db.bars.bar1.ownedLayout.iconCount = 0
        env.LayoutNativeButtons("bar1")
        assert(env.usabilityState.buttonsBySlot[3] == nil and rangeEnabled[3] == false,
            "shrinking bar1 6->0 must automatically remove slot 3 from buttonsBySlot & disable range check")
        -- Expand bar1 0 -> 12 -> slots 3 & 9 must immediately re-enter buttonsBySlot & rangeSlots
        db.bars.bar1.ownedLayout.iconCount = 12
        env.LayoutNativeButtons("bar1")
        assert(env.usabilityState.buttonsBySlot[3] and env.usabilityState.buttonsBySlot[3][bar1Btns[3]]
            and env.usabilityState.buttonsBySlot[9] and env.usabilityState.buttonsBySlot[9][bar1Btns[9]],
            "expanding bar1 0->12 must restore slots 3 & 9 in buttonsBySlot")
        assert(env.usabilityState.rangeSlots[9] == true and rangeEnabled[9] == true,
            "expanding bar1 0->12 must re-enable range subscription for slot 9")
        _G.C_ActionBar.EnableActionRangeCheck = origEnableRC
    end

    -- 6h. Transient UpdateCooldown error inside abSlotFrame must NOT abort later dirty slots
    do
        local savedGetErr = _G.geterrorhandler
        _G.geterrorhandler = function() return noop end
        local origCd = ab.UpdateCooldown
        local seenSlots = {}
        ab.UpdateCooldown = function(btn)
            local s = btn:GetAttribute("action")
            seenSlots[s] = (seenSlots[s] or 0) + 1
            if s == 3 then error("transient slot 3 cooldown failure") end
            return origCd(btn)
        end
        env.OnOwnedEvent(nil, "ACTIONBAR_SLOT_CHANGED", 3)
        env.OnOwnedEvent(nil, "ACTIONBAR_SLOT_CHANGED", 6)
        local okSlot, errSlot = pcall(env.abSlotFrame:GetScript("OnUpdate"), env.abSlotFrame)
        ab.UpdateCooldown = origCd
        _G.geterrorhandler = savedGetErr
        assert(okSlot, "abSlotFrame must catch transient UpdateCooldown error: " .. tostring(errSlot))
        assert(seenSlots[3] == 1 and seenSlots[6] == 1,
            "slot 6 must still update when slot 3 throws inside abSlotFrame")
        assert(next(env.abDirtySlots) == nil,
            "abDirtySlots must be wiped cleanly after a per-slot failure")
    end

    -- 6i. Remapping a button from slot 9 to slot 21 + ACTIONBAR_SLOT_CHANGED(9) must clear old slot 9 mapping
    do
        ab.RefreshUsabilityButtons()
        local btn9 = ab.nativeButtons.bar1[9]
        assert(env.usabilityState.buttonsBySlot[9] and env.usabilityState.buttonsBySlot[9][btn9],
            "precondition: btn9 tracked under slot 9")
        btn9:SetAttribute("action", 21)
        env.OnOwnedEvent(nil, "ACTIONBAR_SLOT_CHANGED", 9)
        env.abSlotFrame:GetScript("OnUpdate")(env.abSlotFrame)
        assert(env.usabilityState.buttonsBySlot[9] == nil,
            "remapped btn9 must be removed from old slot 9 buttonsBySlot")
        assert(env.usabilityState.buttonsBySlot[21] and env.usabilityState.buttonsBySlot[21][btn9],
            "remapped btn9 must be registered under new slot 21 buttonsBySlot")
        -- Restore btn9 to slot 9
        btn9:SetAttribute("action", 9)
        env.OnOwnedEvent(nil, "ACTIONBAR_SLOT_CHANGED", 21)
        env.OnOwnedEvent(nil, "ACTIONBAR_SLOT_CHANGED", 9)
        env.abSlotFrame:GetScript("OnUpdate")(env.abSlotFrame)
    end

    -- 6j. Replacing _G.C_SpellActivationOverlay and _G.C_Timer after load must be observed immediately
    do
        local origSAO = _G.C_SpellActivationOverlay
        local origGetActionInfo = _G.GetActionInfo
        local saoChecks = 0
        _G.GetActionInfo = function(slot)
            if slot == 5 then return "spell", 5555 end
            return nil
        end
        _G.C_SpellActivationOverlay = {
            IsSpellOverlayed = function(spellID)
                saoChecks = saoChecks + 1
                return spellID == 5555
            end,
        }
        ab.UpdateOverlayGlow(allButtons[5])
        _G.C_SpellActivationOverlay = origSAO
        _G.GetActionInfo = origGetActionInfo
        assert(saoChecks >= 1,
            "replacing _G.C_SpellActivationOverlay after module load must be observed immediately")

        local origTimer = _G.C_Timer
        local newTimerCalls = 0
        _G.C_Timer = {
            After = function() newTimerCalls = newTimerCalls + 1 end,
            NewTimer = function() newTimerCalls = newTimerCalls + 1; return { Cancel = noop } end,
        }
        env.OnOwnedEvent(nil, "UPDATE_BINDINGS")
        _G.C_Timer = origTimer
        assert(newTimerCalls >= 1,
            "replacing _G.C_Timer after module load must be observed immediately")
    end

    -- 6k. Transient throw inside RefreshUsabilityForButtons must NOT poison dirtySlotButtonsSeen for later passes
    do
        ab.RefreshUsabilityButtons()
        local btn9 = ab.nativeButtons.bar1[9]
        local realRefreshFor = ab.RefreshUsabilityForButtons
        local threwOnce = false
        ab.RefreshUsabilityForButtons = function(list, count)
            if not threwOnce then
                threwOnce = true
                error("transient RefreshUsabilityForButtons failure")
            end
            return realRefreshFor(list, count)
        end
        env.OnOwnedEvent(nil, "ACTIONBAR_SLOT_CHANGED", 9)
        local okFirst = pcall(env.abSlotFrame:GetScript("OnUpdate"), env.abSlotFrame)
        ab.RefreshUsabilityForButtons = realRefreshFor
        assert(not okFirst and threwOnce, "precondition: simulated throw happened inside RefreshUsabilityForButtons")
        -- Subsequent remap of btn9 MUST still be reconciled cleanly!
        btn9:SetAttribute("action", 21)
        env.OnOwnedEvent(nil, "ACTIONBAR_SLOT_CHANGED", 9)
        env.abSlotFrame:GetScript("OnUpdate")(env.abSlotFrame)
        assert(env.usabilityState.buttonsBySlot[9] == nil
            and env.usabilityState.buttonsBySlot[21] and env.usabilityState.buttonsBySlot[21][btn9],
            "dirtySlotButtonsSeen must clear at pass start so recovery reconciles btn9 -> slot 21")
        -- Restore btn9 to slot 9
        btn9:SetAttribute("action", 9)
        env.OnOwnedEvent(nil, "ACTIONBAR_SLOT_CHANGED", 21)
        env.OnOwnedEvent(nil, "ACTIONBAR_SLOT_CHANGED", 9)
        env.abSlotFrame:GetScript("OnUpdate")(env.abSlotFrame)
    end
end

---------------------------------------------------------------------------
-- 7. Hot-path overhead assertions & 72 buttons x 1,000 GCDs benchmark
---------------------------------------------------------------------------
local origIsVisible = env.IsButtonInsideVisibleLayout
local isVisibleCalls = 0
env.IsButtonInsideVisibleLayout = function(btn, barKey)
    isVisibleCalls = isVisibleCalls + 1
    return origIsVisible(btn, barKey)
end

local envMT = getmetatable(env)
local origEnvIndex = envMT.__index
local envIndexCalls = 0
envMT.__index = function(tbl, key)
    envIndexCalls = envIndexCalls + 1
    return origEnvIndex(tbl, key)
end

-- Warm up
for _ = 1, 20 do
    now = now + 1
    ab.UpdateAllCooldowns()
end

isVisibleCalls = 0
envIndexCalls = 0
safeCallCount = 0
locQueries = 0

local GCDS = 1000
local t0 = os.clock()
for _ = 1, GCDS do
    now = now + 1
    ab.UpdateAllCooldowns()
end
local elapsedMs = (os.clock() - t0) * 1000

assert(isVisibleCalls == 0,
    "cached _visibleInLayout must eliminate IsButtonInsideVisibleLayout calls during GCDs (got " .. isVisibleCalls .. ")")
assert(safeCallCount == GCDS,
    "optimistic cooldown batch must invoke ns.SafeCall once per GCD, not once per button (got " .. safeCallCount .. ")")
assert(envIndexCalls <= GCDS,
    "ActionBarsEnv __index must fire at most once per GCD across 72 buttons (got " .. envIndexCalls .. ")")
assert(locQueries == GCDS,
    "LoC gate must query at most once per GCD across 72 buttons (got " .. locQueries .. ")")

print(string.format(
    "OK: perf_16_actionbars_test (72 buttons x %d GCDs: %.2f ms, %.4f ms/GCD, SafeCalls=%d, env.__index=%d, IsVisible=%d)",
    GCDS, elapsedMs, elapsedMs / GCDS, safeCallCount, envIndexCalls, isVisibleCalls
))
