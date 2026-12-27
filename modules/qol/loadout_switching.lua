local _, ns = ...
local M, H = ns.Loadouts, ns.Helpers
local TIMEOUT = 12
local observed, pending, status, cancelledGroup
local enteredWorld, reloading, login
-- The native commit can outlive the request that was allowed to equip gear.
local committing
local changed = ns.L["Loadout cancelled because the activity, specialization or assignment changed."]
local gearFailed = ns.L["Equipment swap failed. Check Equipment Manager."]
local unconfirmed = ns.L["Switch unconfirmed. Check Talents and Equipment Manager before trying again."]
local unavailable = ns.L["Current activity or specialization unavailable."]

local SyncDynamicEvents

local function Notify(message, chat)
    status = message
    if chat then ns.Addon:Print(message) end
    if M.Refresh then M.Refresh() end
end

function M.Status()
    if SyncDynamicEvents then SyncDynamicEvents() end
    return status, pending ~= nil
end

local function Finish(message, chat)
    local task = pending
    pending = nil
    if task then
        if task == committing then
            -- Listen briefly for a late result without granting permission to
            -- equip anything. A result already received in combat waits for regen.
            task.expired = nil
            C_Timer.After(TIMEOUT, function()
                if committing ~= task then return end
                task.expired = true
                if not task.updated and not task.failure then
                    committing = nil
                    if SyncDynamicEvents then SyncDynamicEvents() end
                end
            end)
        elseif M.forever and task.stage == "talents" and task.groupSent then
            local ignore = { spec = task.spec }
            cancelledGroup = ignore
            C_Timer.After(TIMEOUT, function() if cancelledGroup == ignore then cancelledGroup = nil end end)
        end
        if task.switched then message = ns.L["Talents switched."] .. " " .. message end
        message = task.label .. " — " .. message
    end
    if SyncDynamicEvents then SyncDynamicEvents() end
    Notify(message, chat)
end

function M.Cancel()
    if pending then
        Finish(ns.L["Stopped further loadout changes. Actions already sent to the game may finish."], true)
    end
end

-- Editing a rule or enabling automation never applies it by itself. Record
-- the current context so delayed zone events cannot undo a manual choice.
function M.Edited()
    observed = M.Context()
    reloading, login = not observed, nil
    if SyncDynamicEvents then SyncDynamicEvents() end
    if pending then M.Cancel() else Notify(nil) end
end

local function Same(a, b)
    return a and b and a.activity == b.activity and a.spec == b.spec
end

local Evaluate
local function WaitFor(task, stage)
    task.stage, task.expired = stage, nil
    C_Timer.After(TIMEOUT, function()
        if pending ~= task or task.stage ~= stage then return end
        -- Recheck the actual result even if the last event was missed. Combat
        -- defers the readback until regen without renewing the deadline.
        task.expired = true
        Evaluate()
    end)
end

local function SettleCommit()
    local task = committing
    if not task or task.starting or not (task.failure or task.updated)
        or H.SafeValue(InCombatLockdown()) ~= false then return end
    if task.failure then
        committing = nil
        if SyncDynamicEvents then SyncDynamicEvents() end
        local reverted = M.RollbackTalents(task)
        if pending == task then return Finish(reverted and task.failure or unconfirmed, true) end
        if not reverted then Notify(unconfirmed, true) end
        return
    end
    local verified = M.VerifyTalents(task)
    task.updated = nil
    if verified == false then
        if task.expired and pending ~= task then
            committing = nil
            if SyncDynamicEvents then SyncDynamicEvents() end
        end
        return
    end
    committing = nil
    if SyncDynamicEvents then SyncDynamicEvents() end
    if verified then
        task.switched, task.stage = true, nil
    elseif pending == task then
        Finish(unconfirmed, true)
    end
end

local function Valid(task, context)
    local settings = M.Settings()
    if settings ~= task.settings or M.Rule(task.spec, task.activity) ~= task.rule then return false end
    if task.auto and (settings.autoGear ~= task.autoGear or settings.autoTalents ~= task.autoTalents
        or settings.preferredGroups[task.activity] ~= task.preferred) then return false end
    return Same(context, task.origin) or (M.forever and task.stage == "talents"
        and context and context.activity == task.origin.activity and context.spec == task.spec)
end

local function Advance(task, context)
    if pending ~= task then return end
    if not Valid(task, context) then return Finish(changed, true) end
    if M.forever and task.stage == "talents" and context.spec == task.spec then
        -- Record a completed group cast even if the equipment must wait.
        observed, task.origin = context, context
        task.switched, task.stage = true, nil
    end
    if H.SafeValue(InCombatLockdown()) ~= false then
        if not task.queued then
            task.queued = true
            Notify(task.label .. " — " .. ns.L["Queued until combat ends. Use /qui loadout cancel to stop."], true)
        end
        return
    end
    task.queued = nil

    if task.stage == "talents" then
        if task.expired then return Finish(unconfirmed, true) end
        return
    elseif task.stage == "gear" then
        if M.GearEquipped(task.gear) then return Finish(ns.L["Equipment set applied."], true) end
        if task.confirmed then return Finish(gearFailed, true) end
        if task.expired then return Finish(unconfirmed, true) end
        return
    end

    -- Check both halves before changing either. Check equipment again after
    -- an asynchronous talent commit, since the items may have moved.
    local equipped = true
    if task.gear then
        local reason
        equipped, reason = M.CheckGear(task.gear)
        if equipped == nil then return Finish(reason, true) end
    end
    local active = true
    if task.talents and not task.switched then
        local reason, loading
        active, reason, loading = M.CheckTalents(task, context.spec)
        if task.login and loading then
            if task.expired then return Finish(reason, true) end
            if task.stage ~= "data" then
                WaitFor(task, "data")
                C_Timer.After(1, function()
                    if pending == task and task.stage == "data" then Advance(task, M.Context()) end
                end)
                Notify(task.label .. " — " .. ns.L["Waiting for talent switch."])
            end
            return
        end
        task.stage = nil
        if active == nil then return Finish(reason, true) end
    end
    if equipped and active then
        if task.switched then return Finish(ns.L["Loadout applied."], true) end
        return Finish(ns.L["Loadout already active."], not task.auto)
    end
    if context.activity == "keystone" and (not C_ChallengeMode or not C_ChallengeMode.IsChallengeModeActive
        or H.SafeValue(C_ChallengeMode.IsChallengeModeActive()) ~= false) then
        return Finish(ns.L["Keystone in progress. Apply the loadout before starting the key."], true)
    end
    local casting, channeling = UnitCastingInfo("player"), UnitChannelInfo("player")
    if H.HasSecretValue(casting, channeling) or casting or channeling then
        return Finish(_G.SPELL_FAILED_SPELL_IN_PROGRESS or unconfirmed, true)
    end
    if not active then
        WaitFor(task, "talents")
        -- Native events may fire synchronously inside either call.
        if M.forever then
            task.groupSent = true
        else
            committing, task.starting = task, true
        end
        local result, failure = M.StartTalents(task)
        if M.forever then
            if pending ~= task then return end
            if not result then
                task.groupSent = nil
                return Finish(failure, true)
            end
        else
            task.starting = nil
            task.failure = task.failure or failure
            if result == "check" then task.updated = true end
            SettleCommit()
            if pending ~= task then return end
            if task.switched then return Advance(task, M.Context()) end
        end
        Notify(task.label .. " — " .. ns.L["Waiting for talent switch."])
        return
    end

    WaitFor(task, "gear")
    local accepted = M.Equip(task.gear.id)
    if pending ~= task then return end
    if not accepted then return Finish(gearFailed, true) end
    if M.GearEquipped(task.gear) then return Finish(ns.L["Equipment set applied."], true) end
    Notify(task.label .. " — " .. ns.L["Waiting for equipment swap."])
end

local function Request(context, spec, activity, auto, atLogin)
    local settings = M.Settings()
    if not settings or not context then return Notify(unavailable, true) end
    if pending then return Notify(ns.L["A loadout is pending. Cancel it before applying another."], true) end
    if not M.forever and spec ~= context.spec then
        return Notify(ns.L["Activate this specialization first."], true)
    end
    local entry = M.Find(M.activities, activity)
    local specialization = M.Find(M.Specializations(), spec)
    if not entry or not specialization then return Notify(unavailable, true) end

    observed, login, reloading = context, nil, nil
    if not auto then cancelledGroup = nil end
    local rule = M.Rule(spec, activity)
    local gear = rule and rule.gear
    local build = not M.forever and rule and rule.build or nil
    if auto and settings.autoGear ~= true then gear = nil end
    if auto and settings.autoTalents ~= true then build = nil end
    local talents = M.forever and spec ~= context.spec or build ~= nil
    if talents and committing then return Notify(unconfirmed, true) end
    if not gear and not talents then
        return Notify(auto and ns.L["No automatic changes for this activity."] or ns.L["Choose equipment or talents first."], not auto)
    end
    pending = {
        origin = context, spec = spec, activity = activity, label = specialization.text .. " / " .. entry.text,
        settings = settings, rule = rule, auto = auto, autoGear = settings.autoGear,
        autoTalents = settings.autoTalents, preferred = settings.preferredGroups[activity],
        gear = gear, build = build, talents = talents, login = atLogin,
    }
    if SyncDynamicEvents then SyncDynamicEvents() end
    Advance(pending, context)
end

function M.Apply(spec, activity)
    Request(M.Context(), spec, activity, false)
end

function M.Command(input)
    if input == "cancel" then
        if pending then M.Cancel() else ns.Addon:Print(ns.L["No pending loadout."]) end
        return
    end
    local context = M.Context()
    if not context then return ns.Addon:Print(unavailable) end
    if input == "apply" then return M.Apply(context.spec, context.activity) end
    ns.Addon:Print(context.label .. " — " .. (status or ns.L["No recent changes."]))
    ns.Addon:Print(ns.L["Use /qui loadout apply or /qui loadout cancel. Configure Loadouts in Quality of Life."])
end

-- Only a transition may start automatic work. Inventory/talent updates
-- complete an existing request or refresh the display, never retry a failure.
Evaluate = function()
    SettleCommit()
    local context = M.Context()
    if committing and context and context.spec ~= committing.spec then
        committing = nil
        if SyncDynamicEvents then SyncDynamicEvents() end
    end
    if pending and Valid(pending, context) then
        Advance(pending, context)
        return
    end
    if pending then Finish(changed, true) end
    if SyncDynamicEvents then SyncDynamicEvents() end
    if not context or not enteredWorld then
        if M.Refresh then M.Refresh() end
        return
    end
    local cancelled = cancelledGroup and context.spec == cancelledGroup.spec
    if reloading or Same(context, observed) or cancelled then
        if cancelled then cancelledGroup = nil end
        observed, reloading, login = context, nil, nil
        if M.Refresh then M.Refresh() end
        return
    end
    local entering = not observed or observed.activity ~= context.activity
    local atLogin = login
    observed, login = context, nil
    local settings = M.Settings()
    if not settings or (settings.autoGear ~= true and settings.autoTalents ~= true) then
        return Notify(nil)
    end
    -- Forever talent groups double as specializations. Only change groups on
    -- activity entry so a player can still switch manually within an instance.
    local spec = context.spec
    if M.forever and entering and settings.autoTalents == true then
        spec = settings.preferredGroups[context.activity] or spec
    end
    Request(context, spec, context.activity, true, atLogin)
end

local scheduled
local function Schedule()
    if scheduled then return end
    scheduled = true
    C_Timer.After(0.35, function()
        scheduled = nil
        Evaluate()
    end)
end

-- Combat can start and end anywhere between a request and its last event, so
-- outstanding work asks for the next combat end up front.
local ResumeAfterCombat
local function SyncCombatRetry()
    if not pending and not committing then
        ns.CombatQueue.Cancel("Loadouts")
    elseif not ns.CombatQueue.IsPending("Loadouts") then
        ns.CombatQueue.Enqueue("Loadouts", ResumeAfterCombat, "deferred", true)
    end
end

ResumeAfterCombat = function()
    if not pending and not committing then return end
    SyncCombatRetry()
    Schedule()
end

local DYNAMIC_EVENTS = {
    "ZONE_CHANGED_NEW_AREA",
    "PLAYER_DIFFICULTY_CHANGED",
    "CHALLENGE_MODE_START",
    "CHALLENGE_MODE_RESET",
    "PLAYER_SPECIALIZATION_CHANGED",
    "EQUIPMENT_SWAP_PENDING",
    "EQUIPMENT_SWAP_FINISHED",
    "EQUIPMENT_SETS_CHANGED",
    "PLAYER_TALENT_UPDATE",
}
if M.forever then
    DYNAMIC_EVENTS[#DYNAMIC_EVENTS + 1] = "ACTIVE_TALENT_GROUP_CHANGED"
else
    DYNAMIC_EVENTS[#DYNAMIC_EVENTS + 1] = "TRAIT_CONFIG_UPDATED"
    DYNAMIC_EVENTS[#DYNAMIC_EVENTS + 1] = "TRAIT_CONFIG_LIST_UPDATED"
    DYNAMIC_EVENTS[#DYNAMIC_EVENTS + 1] = "ACTIVE_COMBAT_CONFIG_CHANGED"
    DYNAMIC_EVENTS[#DYNAMIC_EVENTS + 1] = "CONFIG_COMMIT_FAILED"
end

local frame = CreateFrame("Frame")
local dynamicEventsRegistered = false

local function HasConfiguredAssignments(settings)
    if not settings then return false end
    local wantGear = settings.autoGear == true
    local wantTalents = settings.autoTalents == true
    if not wantGear and not wantTalents then return false end

    if wantTalents and M.forever and type(settings.preferredGroups) == "table" then
        for _, grp in pairs(settings.preferredGroups) do
            if grp ~= nil and grp ~= false and grp ~= "" then
                return true
            end
        end
    end
    if type(settings.rules) == "table" then
        for _, rule in pairs(settings.rules) do
            if type(rule) == "table" then
                if wantGear and rule.gear ~= nil and rule.gear ~= "" then
                    return true
                end
                if wantTalents and rule.build ~= nil and rule.build ~= "" then
                    return true
                end
            end
        end
    end
    return false
end

local function ShouldWatchDynamicEvents()
    if pending or committing or M.Refresh then return true end
    return HasConfiguredAssignments(M.Settings())
end

SyncDynamicEvents = function()
    SyncCombatRetry()
    local want = ShouldWatchDynamicEvents()
    if want == dynamicEventsRegistered then return end
    dynamicEventsRegistered = want
    if want then
        for i = 1, #DYNAMIC_EVENTS do
            frame:RegisterEvent(DYNAMIC_EVENTS[i])
        end
    elseif frame.UnregisterEvent then
        for i = 1, #DYNAMIC_EVENTS do
            frame:UnregisterEvent(DYNAMIC_EVENTS[i])
        end
    end
end
M.SyncDynamicEvents = SyncDynamicEvents

-- Keep only minimal bootstrap hooks active when no auto-switch or pending
-- loadout work exists; dynamic events subscribe on demand.
frame:RegisterEvent("PLAYER_ENTERING_WORLD")
frame:RegisterEvent("ACTIVE_PLAYER_SPECIALIZATION_CHANGED")
SyncDynamicEvents()

frame:SetScript("OnEvent", function(_, event, first, second)
    SyncDynamicEvents()
    local task = pending
    local waitingForData = login or reloading or (task and task.stage == "data")
    if event == "PLAYER_ENTERING_WORLD" then
        enteredWorld = true
        if H.SafeValue(second, true) then
            reloading, login = true, nil
        elseif H.SafeValue(first) == true then
            login = true
        end
    elseif event == "EQUIPMENT_SWAP_PENDING" then
        -- A swap we haven't sent takes precedence over our queued equipment.
        if task and task.gear and task.stage ~= "gear" then M.Cancel() end
        return
    elseif event == "EQUIPMENT_SWAP_FINISHED" then
        if task and task.stage == "gear" then
            -- A nil set ID can only prompt a readback, never prove success.
            local id = H.SafeValue(second)
            if id ~= nil and id ~= task.gear.id then return end
            if id then
                if H.SafeValue(first) ~= true then return Finish(gearFailed, true) end
                task.confirmed = true
            end
        elseif task and task.gear and H.SafeValue(first) == true then
            return M.Cancel()
        elseif not M.Refresh then return end
    elseif event == "CONFIG_COMMIT_FAILED" or event == "TRAIT_CONFIG_UPDATED" then
        local id = H.SafeValue(first)
        if committing and id and (id == committing.active or id == committing.build.id) then
            if event == "CONFIG_COMMIT_FAILED" then
                committing.failure = ns.L["Talent switch failed."]
                SettleCommit()
            elseif id == committing.active then
                committing.updated = true
            end
        elseif not M.Refresh and not waitingForData then return end
    elseif event == "TRAIT_CONFIG_LIST_UPDATED" or event == "ACTIVE_COMBAT_CONFIG_CHANGED"
        or (event == "PLAYER_TALENT_UPDATE" and not M.forever) then
        if not M.Refresh and not waitingForData then return end
    elseif event == "EQUIPMENT_SETS_CHANGED" then
        if not M.Refresh then return end
    elseif event == "PLAYER_SPECIALIZATION_CHANGED" and H.SafeValue(first) ~= "player" then
        return
    end
    Schedule()
end)
