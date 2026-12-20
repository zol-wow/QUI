local _, ns = ...
local M, H = ns.Loadouts, ns.Helpers
local observed, pending, status, cancelledGroup
local changed = ns.L["Loadout cancelled because the activity, specialization or assignment changed."]
local gearFailed = ns.L["Equipment swap failed. Check Equipment Manager."]
local unconfirmed = ns.L["Switch unconfirmed. Check Talents and Equipment Manager before trying again."]
local unavailable = ns.L["Current activity or specialization unavailable."]

local function Notify(message, chat)
    status = message
    if chat then ns.Addon:Print(message) end
    if M.Refresh then M.Refresh() end
end

function M.Status()
    return status, pending ~= nil
end

local function Finish(message, chat)
    local task = pending
    pending = nil
    if task then
        if task.switched then message = ns.L["Talents switched."] .. " " .. message end
        message = task.label .. " — " .. message
    end
    Notify(message, chat)
end

function M.Cancel()
    if pending then
        -- A group cast already sent to the client can complete after Cancel.
        -- Its spec event must not start a fresh automatic equipment swap.
        if M.forever and pending.stage == "talents" then
            local ignore = { spec = pending.spec, activity = pending.origin.activity }
            cancelledGroup = ignore
            C_Timer.After(12, function() if cancelledGroup == ignore then cancelledGroup = nil end end)
        end
        Finish(ns.L["Stopped further loadout changes. Actions already sent to the game may finish."], true)
    end
end

-- Editing a rule or enabling automation never applies it by itself. Record
-- the current context so delayed zone events cannot undo a manual choice.
function M.Edited()
    observed = M.Context()
    if pending then M.Cancel() else Notify(nil) end
end

local function Same(a, b)
    return a and b and a.activity == b.activity and a.spec == b.spec
end

local function WaitFor(task, stage)
    task.stage = stage
    C_Timer.After(12, function()
        if pending == task and task.stage == stage and not task.confirmed then
            Finish(unconfirmed, true)
        end
    end)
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
    if H.SafeValue(InCombatLockdown()) ~= false then
        if not task.queued then
            task.queued = true
            Notify(task.label .. " — " .. ns.L["Queued until combat ends. Use /qui loadout cancel to stop."], true)
        end
        return
    end
    task.queued = nil

    if task.stage == "talents" then
        if M.forever then
            if context.spec ~= task.spec then return end
            observed, task.origin = context, context
        else
            if not task.confirmed then return end
            local ok, reason = M.VerifyTalents(task)
            if not ok then return Finish(reason, true) end
        end
        task.switched, task.confirmed, task.stage = true, nil, nil
    end

    -- Check both halves before changing either. Check equipment again after
    -- an asynchronous talent commit, since the items may have moved.
    local equipped = true
    if task.gear then
        local reason
        equipped, reason = M.CheckGear(task.gear)
        if equipped == nil then return Finish(reason, true) end
        if task.stage == "gear" then
            if equipped then return Finish(ns.L["Equipment set applied."], true) end
            if task.confirmed then return Finish(gearFailed, true) end
            return
        end
    end
    local active = true
    if task.talents and not task.switched then
        local reason
        active, reason = M.CheckTalents(task, context.spec)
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
        local result, failure = M.StartTalents(task)
        if pending ~= task then return end
        if not result then return Finish(failure, true) end
        if result == "check" then
            task.confirmed = true
            return Advance(task, M.Context())
        end
        Notify(task.label .. " — " .. ns.L["Waiting for talent switch."])
        return
    end

    WaitFor(task, "gear")
    local accepted = M.Equip(task.gear.id)
    if pending ~= task then return end
    if not accepted then return Finish(gearFailed, true) end
    if M.CheckGear(task.gear) then return Finish(ns.L["Equipment set applied."], true) end
    Notify(task.label .. " — " .. ns.L["Waiting for equipment swap."])
end

local function Request(context, spec, activity, auto)
    local settings = M.Settings()
    if not settings or not context then return Notify(unavailable, true) end
    if pending then return Notify(ns.L["A loadout is pending. Cancel it before applying another."], true) end
    if not M.forever and spec ~= context.spec then
        return Notify(ns.L["Activate this specialization first."], true)
    end
    local entry = M.Find(M.activities, activity)
    local specialization = M.Find(M.Specializations(), spec)
    if not entry or not specialization then return Notify(unavailable, true) end

    observed, cancelledGroup = context, nil
    local rule = M.Rule(spec, activity)
    local gear = rule and rule.gear
    local build = not M.forever and rule and rule.build or nil
    if auto and settings.autoGear ~= true then gear = nil end
    if auto and settings.autoTalents ~= true then build = nil end
    local talents = M.forever and spec ~= context.spec or build ~= nil
    if not gear and not talents then
        return Notify(auto and ns.L["No automatic changes for this activity."] or ns.L["Choose equipment or talents first."], not auto)
    end
    pending = {
        origin = context, spec = spec, activity = activity, label = specialization.text .. " / " .. entry.text,
        settings = settings, rule = rule, auto = auto, autoGear = settings.autoGear,
        autoTalents = settings.autoTalents, preferred = settings.preferredGroups[activity],
        gear = gear, build = build, talents = talents,
    }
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
local function Evaluate()
    local context = M.Context()
    if pending and Valid(pending, context) then
        Advance(pending, context)
        return
    end
    if pending then Finish(changed, true) end
    if not context or Same(context, observed) then
        if M.Refresh then M.Refresh() end
        return
    end
    if Same(context, cancelledGroup) then
        observed, cancelledGroup = context, nil
        if M.Refresh then M.Refresh() end
        return
    end
    local entering = not observed or observed.activity ~= context.activity
    observed = context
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
    Request(context, spec, context.activity, true)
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

local frame = CreateFrame("Frame")
frame:RegisterEvent("PLAYER_ENTERING_WORLD")
frame:RegisterEvent("ZONE_CHANGED_NEW_AREA")
frame:RegisterEvent("PLAYER_DIFFICULTY_CHANGED")
frame:RegisterEvent("CHALLENGE_MODE_START")
frame:RegisterEvent("CHALLENGE_MODE_RESET")
frame:RegisterEvent("PLAYER_SPECIALIZATION_CHANGED")
frame:RegisterEvent("ACTIVE_PLAYER_SPECIALIZATION_CHANGED")
frame:RegisterEvent("PLAYER_REGEN_ENABLED")
frame:RegisterEvent("EQUIPMENT_SWAP_FINISHED")
frame:RegisterEvent("EQUIPMENT_SETS_CHANGED")
if M.forever then
    frame:RegisterEvent("ACTIVE_TALENT_GROUP_CHANGED")
    frame:RegisterEvent("PLAYER_TALENT_UPDATE")
else
    frame:RegisterEvent("TRAIT_CONFIG_UPDATED")
    frame:RegisterEvent("TRAIT_CONFIG_LIST_UPDATED")
    frame:RegisterEvent("CONFIG_COMMIT_FAILED")
end
frame:SetScript("OnEvent", function(_, event, first, second)
    local task = pending
    if event == "EQUIPMENT_SWAP_FINISHED" then
        if task and task.stage == "gear" then
            -- A nil set ID can only prompt a readback, never prove success.
            local id = H.SafeValue(second)
            if id ~= nil and id ~= task.gear.id then return end
            if id then
                if H.SafeValue(first) ~= true then return Finish(gearFailed, true) end
                task.confirmed = true
            end
        elseif not M.Refresh then return end
    elseif event == "CONFIG_COMMIT_FAILED" or event == "TRAIT_CONFIG_UPDATED" then
        local id = H.SafeValue(first)
        if task and task.stage == "talents" and id and (id == task.active or id == task.build.id) then
            if event == "CONFIG_COMMIT_FAILED" then return Finish(ns.L["Talent switch failed."], true) end
            if id == task.active then task.confirmed = true end
        elseif not M.Refresh then return end
    elseif event == "EQUIPMENT_SETS_CHANGED" or event == "TRAIT_CONFIG_LIST_UPDATED" then
        if not M.Refresh then return end
    elseif event == "PLAYER_REGEN_ENABLED" then
        if not task then return end
    elseif event == "PLAYER_SPECIALIZATION_CHANGED" and H.SafeValue(first) ~= "player" then
        return
    end
    Schedule()
end)
