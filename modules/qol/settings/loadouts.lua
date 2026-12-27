local _, ns = ...
local M, GUI = ns.Loadouts, QUI.GUI
local Schema = ns.Settings.Schema
local function Row(parent, label, widget)
    return ns.QUI_Options.BuildSettingRow(parent, label, widget)
end

local function Choices(options, saved, selected)
    local choices = { { value = "none", text = ns.L["Leave unchanged"] } }
    local counts = {}
    for _, option in ipairs(options) do counts[option.text] = (counts[option.text] or 0) + 1 end
    for _, option in ipairs(options) do
        local text = option.text
        if counts[text] > 1 then text = text .. " (#" .. option.value .. ")" end
        if option.equipped or selected == option.value then text = text .. ns.L[" (Active)"] end
        choices[#choices + 1] = { value = option.value, text = text }
    end
    if not saved then return choices, "none" end
    if M.Match(options, saved) then return choices, saved.id end
    local name = type(saved) == "table" and type(saved.name) == "string" and saved.name or ns.L["Unknown"]
    choices[#choices + 1] = { value = "missing", text = ns.L["Missing: %s"]:format(name) }
    return choices, "missing"
end

local function BuildPage(content)
    local layout = ns.QUI_SettingsLayoutShared.MakeLayout(content)
    local state, gearList, buildList = {}, {}, {}
    local Refresh
    local function SelectCurrent()
        local context = M.Context()
        state.spec = context and context.spec
        state.activity = context and context.activity
        if Refresh then Refresh() end
    end
    SelectCurrent()

    layout.headerAt(ns.L["Loadout Manager"])
    layout.intro(ns.L["Save sets in Equipment Manager and builds in Talents. Assignments save immediately on this character across all profiles and stay out of profile exports."])
    local card = layout.sectionAt()
    local function Dropdown(key, description)
        return GUI:CreateFormDropdown(card.frame, nil, {}, key, state, function() Refresh() end,
            { description = description }, { placeholder = ns.L["Unavailable"] })
    end
    local spec = Dropdown("spec", ns.L["Choose the specialization to configure."])
    local activity = Dropdown("activity", ns.L["Pick where this loadout applies. You can apply it before entering the activity."])
    card.AddRow(Row(card.frame, M.forever and ns.L["Talent Group"] or ns.L["Specialization"], spec),
        Row(card.frame, ns.L["Activity"], activity))

    local function SaveChoice(key, options, value)
        local entry = M.Find(options, value)
        if not entry and value ~= "none" then return Refresh() end
        local rule = M.Rule(state.spec, state.activity) or {}
        local updated = { gear = rule.gear, build = rule.build }
        updated[key] = entry and { id = entry.value, name = entry.text } or nil
        M.Save(state.spec, state.activity, (updated.gear or updated.build) and updated or nil)
    end
    local gear = GUI:CreateFormDropdown(card.frame, nil, {}, "gear", state,
        function(value) SaveChoice("gear", gearList, value) end,
        { description = ns.L["Equip this saved set. Reselect missing or renamed sets."], keywords = { "gear", "equipment", "loadout" } })
    local build
    if M.forever then
        build = GUI:CreateFormCheckbox(card.frame, nil, "preferred", state, function(value)
            local settings = M.Settings()
            if settings and state.activity then
                settings.preferredGroups[state.activity] = value and state.spec or nil
                M.Edited()
            end
        end, { description = ns.L["Make this the one preferred talent group for the activity. Requires automatic talent switching."] })
    else
        build = GUI:CreateFormDropdown(card.frame, nil, {}, "build", state,
            function(value) SaveChoice("build", buildList, value) end,
            { description = ns.L["Choose a saved build for this specialization. Reselect missing or renamed builds."],
                keywords = { "talents", "build", "loadout" } })
    end
    card.AddRow(Row(card.frame, ns.L["Equipment Set"], gear),
        Row(card.frame, M.forever and ns.L["Prefer This Group"] or ns.L["Talent Build"], build))
    layout.closeSection(card)

    local function Button(parent, label, action)
        return GUI:CreateButton(parent, label, 124, 24, action)
    end
    local actions = layout.sectionAt()
    local apply = Button(actions.frame, ns.L["Apply Loadout"], function()
        local target, where = state.spec, state.activity
        local context = M.Context()
        local rule = M.Rule(target, where)
        if M.forever and context and context.spec ~= target then
            local group = M.Find(M.Specializations(), target)
            if not group then return Refresh() end
            GUI:ShowConfirmation({
                title = ns.L["Switch Talent Group"],
                message = ns.L["Activate %s and apply its assigned equipment?"]:format(group.text),
                onAccept = function()
                    local now = M.Context()
                    if now and now.spec == context.spec and now.activity == context.activity
                        and state.spec == target and state.activity == where and M.Rule(target, where) == rule then
                        M.Apply(target, where)
                    end
                end,
            })
        else
            M.Apply(target, where)
        end
    end)
    local current = Button(actions.frame, ns.L["Show Current"], SelectCurrent)
    actions.AddRow(Row(actions.frame, ns.L["Selected loadout"], apply), Row(actions.frame, ns.L["Current activity"], current))
    local clear = Button(actions.frame, ns.L["Clear Assignment"], function()
        local target, where = state.spec, state.activity
        GUI:ShowConfirmation({
            title = ns.L["Clear Assignment"],
            message = ns.L["Clear this assignment? Your saved sets and builds will be kept."],
            isDestructive = true,
            onAccept = function()
                local settings = M.Settings()
                if not settings or target ~= state.spec or where ~= state.activity then return end
                if settings.preferredGroups[where] == target then settings.preferredGroups[where] = nil end
                M.Save(target, where, nil)
            end,
        })
    end)
    local cancel = Button(actions.frame, ns.L["Cancel Pending"], function() M.Cancel() end)
    actions.AddRow(Row(actions.frame, ns.L["Reset selection"], clear), Row(actions.frame, ns.L["Queued changes"], cancel))
    layout.closeSection(actions)

    layout.headerAt(ns.L["Automatic Switching"])
    layout.intro(M.forever
        and ns.L["Apply Loadout activates the selected group. Auto Talents uses the preferred group when you enter an activity. Auto Gear follows your active group."]
        or ns.L["Automatic changes run once at login and when your activity or specialization changes. Apply Loadout also works for other activities within your current specialization."])
    local automatic = layout.sectionAt()
    local function Auto(key, description)
        return GUI:CreateFormCheckbox(automatic.frame, nil, key, state, function(value)
            local settings = M.Settings()
            if settings then
                settings[key] = value == true
                M.Edited()
            end
        end, { description = description })
    end
    local autoGear = Auto("autoGear", ns.L["Automatically equip assigned sets on this character."])
    local autoTalents = Auto("autoTalents", ns.L["Automatically switch assigned talents when the game permits it."])
    automatic.AddRow(Row(automatic.frame, ns.L["Auto Gear"], autoGear), Row(automatic.frame, ns.L["Auto Talents"], autoTalents))
    layout.closeSection(automatic)

    layout.headerAt(ns.L["Loadout Status"])
    local panel = CreateFrame("Frame", nil, content)
    layout.placeCustom(panel, 68)
    local summary = GUI:CreateLabel(panel, "", 12, GUI.Colors.text)
    summary:SetPoint("TOPLEFT")
    summary:SetPoint("TOPRIGHT")
    summary:SetJustifyH("LEFT")
    summary:SetWordWrap(true)
    layout.intro(ns.L["Combat delays changes. Use /qui loadout cancel to stop pending work. If the game asks for confirmation, finish in Talents or Equipment Manager. Apply Mythic+ loadouts before starting a key."])

    Refresh = function()
        local settings = M.Settings()
        local context = M.Context()
        local specs = M.Specializations()
        local selected = M.Find(specs, state.spec)
        local rule = M.Rule(state.spec, state.activity) or {}
        local ready = settings and selected and state.activity
        gearList, buildList = M.Equipment(), M.Builds(state.spec)
        local function Update(control, choices, value)
            control:SetOptions(choices)
            control:SetValue(value, true)
        end
        Update(spec, specs, state.spec)
        Update(activity, M.activities, state.activity)
        Update(gear, Choices(gearList, rule.gear))
        gear:SetEnabled(ready and (#gearList > 0 or rule.gear ~= nil))
        local preferred = ready and settings.preferredGroups[state.activity] == state.spec
        if M.forever then
            build:SetValue(preferred == true, true)
            build:SetEnabled(ready and #specs > 1)
        else
            local active = context and state.spec == context.spec and M.SelectedBuild(state.spec)
            Update(build, Choices(buildList, rule.build, active))
            build:SetEnabled(ready and (#buildList > 0 or rule.build ~= nil))
        end
        autoGear:SetValue(settings and settings.autoGear == true, true)
        autoTalents:SetValue(settings and settings.autoTalents == true, true)
        autoGear:SetEnabled(settings ~= nil)
        autoTalents:SetEnabled(settings ~= nil)
        local message, pending
        if M.Status then message, pending = M.Status() end
        local different = context and context.spec ~= state.spec
        local missing = (state.gear == "missing" or state.build == "missing")
        local hasRule = rule.gear or rule.build
        clear:SetEnabled((hasRule or preferred) and true or false)
        current:SetEnabled(context ~= nil)
        apply:SetEnabled(ready and context and not missing and not pending and
            ((M.forever and different) or (not different and hasRule)) and true or false)
        cancel:SetEnabled(pending == true)
        local hint = context and ns.L["Current: %s"]:format(context.label) or ns.L["Current activity or specialization unavailable."]
        if different and not M.forever then hint = hint .. "  " .. ns.L["Activate this specialization first."] end
        if missing then hint = hint .. "  " .. ns.L["Reselect missing or renamed assignments."] end
        if #gearList == 0 then hint = hint .. "  " .. ns.L["No equipment sets available."] end
        if not M.forever and #buildList == 0 then hint = hint .. "  " .. ns.L["No saved builds available."] end
        summary:SetText(hint .. "\n" .. (message or ns.L["No recent changes."]))
    end
    panel:HookScript("OnShow", function()
        M.Refresh = Refresh
        if M.SyncDynamicEvents then M.SyncDynamicEvents() end
        Refresh()
    end)
    panel:HookScript("OnHide", function()
        if M.Refresh == Refresh then
            M.Refresh = nil
            if M.SyncDynamicEvents then M.SyncDynamicEvents() end
        end
    end)
    if panel:IsVisible() then M.Refresh = Refresh end
    Refresh()
    return layout.finish()
end

ns.Settings.Registry:RegisterFeature(Schema.Feature({
    id = "loadouts",
    category = "qol",
    nav = { tileId = "qol", subPageIndex = 15 },
    getDB = M.Settings,
    searchContext = { tabIndex = 17, tabName = "Quality of Life", subTabIndex = 17, subTabName = "Loadouts" },
    sectionTitle = "Loadout Manager",
    keywords = { "loadout manager", "gear set", "talent group", "dual spec" },
    sections = {
        Schema.Section({ id = "settings", kind = "page", minHeight = 80, build = BuildPage }),
    },
}))
