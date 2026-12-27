local _, ns = ...
local GUI, Shared = QUI.GUI, ns.QUI_Options
local Settings = ns.Settings
local Overrides = Settings.Overrides
local Copy = ns.Helpers.DeepCopy

local function Option(value, text)
    return { value = value, text = text }
end

local function ShowValue(value)
    if value == nil then return ns.L["Unavailable"] end
    if value == true then return ns.L["On"] end
    if value == false then return ns.L["Off"] end
    return tostring(value)
end

local function BuildOverrides(content)
    local profile, original, store
    local form = { _quiTransientOptionsProxy = true, rule = 0, group = 0 }
    local fields = Overrides:GetFields()
    local y, card = -10
    local function Section(label)
        Shared.CreateAccentDotLabel(content, label, y)
        y = y - 22
        card = Shared.CreateSettingsCardGroup(content, y, { maxColumns = 2 })
    end
    local function Finish()
        card.Finalize()
        y = y - card.frame:GetHeight() - 14
    end
    local function Row(label, widget, description)
        return Shared.BuildSettingRow(card.frame, label, widget, description)
    end
    local function Full(label, widget, description)
        local cell = Row(label, widget, description)
        cell._quiFullWidth = true
        card.AddRow(cell)
        return cell
    end
    local function Dropdown(key, onChange)
        local widget = GUI:CreateFormDropdown(card.frame, nil, {}, key, form, onChange, nil, { searchable = true })
        widget._quiPreferredControlWidth, widget._quiMinimumControlWidth = 340, 140
        return widget
    end
    local function Edit()
        return GUI:CreateFormEditBox(card.frame, nil, nil, nil, nil, {
            commitOnEnter = false, commitOnFocusLost = false, maxLetters = 60,
        })
    end
    local function Button(label, action)
        return GUI:CreateButton(card.frame, label, 124, 22, action)
    end
    local function Actions(...)
        local buttons = { ... }
        local bar = CreateFrame("Frame", nil, card.frame)
        bar:SetSize(#buttons * 130 - 6, 24)
        for i, button in ipairs(buttons) do
            button:SetParent(bar)
            button:SetPoint("LEFT", bar, "LEFT", (i - 1) * 130, 0)
        end
        return bar
    end
    local function Checkboxes(options, info)
        local toggles, left = {}
        for _, item in ipairs(options) do
            local toggle = GUI:CreateFormCheckbox(card.frame, nil, item.value, form, nil, info)
            toggles[item.value] = toggle
            local cell = Row(item.text, toggle)
            if left then card.AddRow(left, cell); left = nil else left = cell end
        end
        if left then card.AddRow(left) end
        return toggles
    end
    local function SetChecked(toggles, selected)
        for key, toggle in pairs(toggles) do toggle:SetValue(selected and selected[key] or false, true) end
    end
    local function Checked(toggles, previous)
        local selected = Copy(previous or {})
        -- Keep specializations belonging to other characters on a shared profile.
        for key in pairs(toggles) do selected[key] = form[key] or nil end
        return selected
    end

    local Load, LoadGroup, LoadRule, LoadValue, LoadAssignments, UpdateStatus
    local saving, rules
    local function Warn(message)
        print("|cffff7777QUI:|r " .. message)
    end
    local function Save(candidate, groupIndex, ruleIndex)
        local valid, reason = Overrides:Validate(original)
        if not valid then Warn(reason); return end
        saving = true
        local ok, message = Overrides:Commit(profile, original, candidate)
        saving = false
        if not ok then Warn(message); return end
        if groupIndex then
            -- Follow a renamed group without losing an unfinished rule.
            local old = store.groups[form.group]
            if old and old.name == form.filter then
                local updated = candidate.groups[groupIndex]
                form.filter = updated and updated.name or ""
            end
        end
        original, store = candidate, candidate
        if groupIndex then
            Load(groupIndex, form.rule, true)
        else
            UpdateStatus()
            if ruleIndex then
                rules:SetValue(ruleIndex, true)
                LoadRule()
            else
                LoadAssignments()
            end
        end
    end
    local function Confirm(title, message, action)
        local expected, owner = original, profile
        GUI:ShowConfirmation({
            title = title, message = message, warningText = ns.L["This cannot be undone."],
            acceptText = ns.L["Delete"], cancelText = ns.L["Cancel"], isDestructive = true,
            onAccept = function()
                if original == expected and profile == owner then action() end
            end,
        })
    end

    Section(ns.L["Conditional Overrides"])
    local statusCard = card.frame
    local status = Full(ns.L["Active Overrides"], nil,
        ns.L["Rules follow the current profile. Later matches win per setting. Pins take priority. Changes wait for combat to end."])
    Full(ns.L["Base settings"], nil,
        ns.L["Other pages edit the base profile. Layout Mode pauses overrides. Positions use existing anchors, including their parent and sizing rules."])
    Full(ns.L["Reset Overrides"], Button(ns.L["Reset"], function()
        Confirm(ns.L["Reset Overrides?"], ns.L["Delete every override and specialization group in this profile?"], function()
            local ok, reason = Overrides:Commit(profile, original, {})
            if ok then Load() else Warn(reason) end
        end)
    end))
    Finish()

    Section(ns.L["Specialization Groups"])
    local groups = Dropdown("group", function() LoadGroup() end)
    Full(ns.L["Edit Group"], groups, ns.L["Optional. Group specializations that share settings. A group can be used by several rules."])
    local groupName = Edit()
    Full(ns.L["Group Name"], groupName)
    local specs = {}
    local numSpecs = ns.Client and ns.Client.isForever and 2 or (GetNumSpecializations and GetNumSpecializations() or 0)
    for i = 1, numSpecs do
        local key, label = Overrides:Spec(i)
        if key and label then specs[#specs + 1] = Option(key, label) end
    end
    local specChecks = Checkboxes(specs, { searchable = false })
    local function SaveGroup()
        local candidate = Copy(store)
        local group = candidate.groups[form.group]
        local name = groupName.editBox:GetText():match("^%s*(.-)%s*$")
        if group then
            for _, rule in ipairs(candidate.rules) do
                if rule.group == group.name then rule.group = name end
            end
        end
        local index = group and form.group or #candidate.groups + 1
        candidate.groups[index] = { name = name, specs = Checked(specChecks, group and group.specs) }
        Save(candidate, index)
    end
    local function DeleteGroup()
        local index = form.group
        local group = store.groups[index]
        if not group then return end
        for _, rule in ipairs(store.rules) do
            if rule.group == group.name then
                Warn(ns.L["This group is used by %s. Change that override first."]:format(rule.name))
                return
            end
        end
        Confirm(ns.L["Delete Group?"], group.name, function()
            local candidate = Copy(store)
            table.remove(candidate.groups, index)
            Save(candidate, 0)
        end)
    end
    Full(ns.L["Group Actions"], Actions(Button(ns.L["Save Group"], SaveGroup), Button(ns.L["Delete Group"], DeleteGroup)))
    Finish()

    Section(ns.L["Activity Overrides"])
    rules = Dropdown("rule", function() LoadRule(true) end)
    Full(ns.L["Edit Override"], rules, ns.L["Choose New Override to add a rule. Move it down to give it higher priority."])
    local name = Edit()
    local enabled = GUI:CreateFormCheckbox(card.frame, nil, "enabled", form)
    card.AddRow(Row(ns.L["Override Name"], name), Row(ns.L["Enabled"], enabled))
    local filter = Dropdown("filter")
    Full(ns.L["Specialization Group"], filter,
        ns.L["Match the group and any checked activity. Leave all activities unchecked for a group that applies everywhere."])
    local activities = {}
    for _, key in ipairs({ "solo", "party", "dungeon", "mythic", "raid", "arena", "battleground" }) do
        if key ~= "mythic" or not (ns.Client and ns.Client.isForever) then
            activities[#activities + 1] = Option(key, Overrides.activities[key])
        end
    end
    local activityChecks = Checkboxes(activities)
    local function SaveRule()
        local candidate = Copy(store)
        local rule = candidate.rules[form.rule]
        local index = rule and form.rule or #candidate.rules + 1
        candidate.rules[index] = {
            name = name.editBox:GetText():match("^%s*(.-)%s*$"), enabled = form.enabled,
            group = form.filter ~= "" and form.filter or nil,
            activities = Checked(activityChecks, rule and rule.activities),
            values = rule and rule.values or {},
        }
        Save(candidate, nil, index)
    end
    local function Move(delta)
        local candidate = Copy(store)
        local index, target = form.rule, form.rule + delta
        if not candidate.rules[index] or not candidate.rules[target] then return end
        candidate.rules[index], candidate.rules[target] = candidate.rules[target], candidate.rules[index]
        Save(candidate, nil, target)
    end
    local function DeleteRule()
        local index = form.rule
        local rule = store.rules[index]
        if not rule then return end
        Confirm(ns.L["Delete Override?"], rule.name, function()
            local candidate = Copy(store)
            table.remove(candidate.rules, index)
            Save(candidate, nil, 0)
        end)
    end
    Full(ns.L["Conditions"], Actions(Button(ns.L["Save Override"], SaveRule), Button(ns.L["Delete Override"], DeleteRule)),
        ns.L["Solo and Party apply outside instances. Raid includes outdoor raid groups. Mythic+ starts when a key is active."])
    Full(ns.L["Priority"], Actions(Button(ns.L["Move Up"], function() Move(-1) end), Button(ns.L["Move Down"], function() Move(1) end)))
    Finish()

    Section(ns.L["Settings and Positions"])
    local assigned = Dropdown("assigned", function(path) LoadValue(path) end)
    Full(ns.L["Saved Changes"], assigned, ns.L["Save the override above first. Select a saved change to edit or remove it."])
    local picker = Dropdown("path", function(path) LoadValue(path) end)
    Full(ns.L["Setting or Position"], picker, ns.L["Search for a frame, setting or offset. Only live settings with a base value are shown."])
    local holder = CreateFrame("Frame", nil, card.frame)
    holder:SetSize(180, 26)
    local number = Edit()
    local switch = GUI:CreateFormCheckbox(holder, nil, "switch", form)
    number:SetParent(holder)
    number:SetPoint("RIGHT")
    switch:SetPoint("RIGHT")
    local valueRow = Full(ns.L["Override Value"], holder)
    local function ChangeValue(remove)
        local candidate = Copy(store)
        local rule = candidate.rules[form.rule]
        if not rule then Warn(ns.L["Save an override first."]); return end
        local path = form.path
        local field = fields[path]
        if not field then return end
        local value
        if not remove then
            if Overrides:BaseValue(profile, path) == nil then Warn(ns.L["Unavailable"]); return end
            if field.min then
                value = tonumber(number.editBox:GetText())
                if not value or value < field.min or value > field.max then
                    Warn(ns.L["Enter a number from %d to %d."]:format(field.min, field.max))
                    return
                end
            else
                value = form.switch
            end
        end
        rule.values[path] = value
        Save(candidate)
    end
    Full(ns.L["Selected Setting"], Actions(
        Button(ns.L["Set Value"], function() ChangeValue(false) end),
        Button(ns.L["Remove Value"], function() ChangeValue(true) end)))
    Finish()
    content:SetHeight(-y + 20)

    local function Describe(path)
        local field = fields[path]
        return field.title .. " / " .. field.label
    end
    local function Options(values)
        local options = {}
        for path, value in pairs(values or fields) do
            if values or Overrides:BaseValue(profile, path) ~= nil then
                local text = Describe(path)
                if values then text = text .. " = " .. ShowValue(value) end
                options[#options + 1] = Option(path, text)
            end
        end
        table.sort(options, function(a, b) return a.text < b.text end)
        return options
    end
    -- A parked profile copy can replace the rules in the same profile.
    -- Rule indices are meaningful only for the store that was evaluated.
    local function HasResults()
        return Overrides.profile == profile and Overrides.store == original
    end
    local function UpdateValueLabel()
        local field = fields[form.path]
        if not field then return end
        local sourceIndex = HasResults() and Overrides.winners and Overrides.winners[form.path]
        local winner = sourceIndex and store.rules[sourceIndex]
        local source = winner and winner.name or ns.L["Base"]
        if Overrides:IsPinned(form.path) then source = ns.L["Pinned"] end
        local base = Overrides:BaseValue(profile, form.path)
        local range = field.min and ("  (%d – %d)"):format(field.min, field.max) or ""
        valueRow._label:SetText(ns.L["Base %s  ·  In use %s"]:format(ShowValue(base), source) .. range)
    end
    LoadValue = function(path)
        local field = fields[path]
        if not field then return end
        picker:SetValue(path, true)
        local rule = store.rules[form.rule]
        local value = rule and rule.values[path]
        if value == nil then value = Overrides:BaseValue(profile, path) end
        assigned:SetValue(rule and rule.values[path] ~= nil and path or "", true)
        number:SetShown(field.min ~= nil)
        switch:SetShown(field.min == nil)
        number.editBox:SetText(field.min and tostring(value or "") or "")
        switch:SetValue(value == true, true)
        UpdateValueLabel()
    end
    LoadGroup = function()
        local group = store.groups[form.group]
        groupName.editBox:SetText(group and group.name or "")
        SetChecked(specChecks, group and group.specs)
    end
    LoadAssignments = function(selectFirst)
        local rule = store.rules[form.rule]
        local options = rule and Options(rule.values) or {}
        assigned:SetOptions(options)
        LoadValue(selectFirst and options[1] and options[1].value or form.path)
    end
    LoadRule = function(selectFirst)
        local rule = store.rules[form.rule]
        name.editBox:SetText(rule and rule.name or "")
        enabled:SetValue(not rule or rule.enabled, true)
        filter:SetValue(rule and rule.group or "", true)
        SetChecked(activityChecks, rule and rule.activities)
        LoadAssignments(selectFirst)
    end
    UpdateStatus = function()
        local choices = { Option(0, ns.L["New Override"]) }
        local active, winning = {}, {}
        local current = HasResults()
        for _, i in pairs(current and Overrides.winners or {}) do winning[i] = true end
        for i, rule in ipairs(store.rules) do
            local matched = current and Overrides.matches and Overrides.matches[i]
            local suffix = not rule.enabled and ns.L["Disabled"] or winning[i] and ns.L["Active"]
                or matched and ns.L["Matched, no changes"] or ns.L["Inactive"]
            choices[#choices + 1] = Option(i, ("%d. %s  ·  %s"):format(i, rule.name, suffix))
            if winning[i] then active[#active + 1] = rule.name end
        end
        rules:SetOptions(choices)
        local context = Overrides.activities[Overrides.activity] or ns.L["Unknown"]
        if Overrides.specName then context = Overrides.specName .. " / " .. context end
        if current then
            status._label:SetText(Overrides.error or ns.L["%s  ·  Active overrides: %s"]:format(context,
                #active > 0 and table.concat(active, ", ") or ns.L["None"]))
        else
            status._label:SetText(ns.L["Finish combat, Layout Mode or the pending profile change before editing overrides."])
        end
        if statusCard._quiRefreshSettingsRows then statusCard._quiRefreshSettingsRows() end
        UpdateValueLabel()
    end
    Load = function(groupIndex, ruleIndex, keepRule)
        profile = ns.Helpers.GetProfile()
        original = rawget(profile, "conditionalOverrides")
        store = Overrides:Validate(original) and original or nil
        if not store or not next(store) then store = { rules = {}, groups = {} } end
        local list = { Option(0, ns.L["New Group"]) }
        local filters = { Option("", ns.L["All Specializations"]) }
        for i, group in ipairs(store.groups) do
            list[#list + 1] = Option(i, group.name)
            filters[#filters + 1] = Option(group.name, group.name)
        end
        groups:SetOptions(list)
        groups:SetValue(groupIndex or 0, true)
        filter:SetOptions(filters)
        local options = Options()
        picker:SetOptions(options)
        if not form.path and options[1] then form.path = options[1].value end
        UpdateStatus()
        rules:SetValue(ruleIndex or (store.rules[1] and 1 or 0), true)
        LoadGroup()
        if not keepRule then LoadRule(ruleIndex == nil) end
    end
    local function OnChanged()
        if saving then return end
        if profile ~= ns.Helpers.GetProfile() or original ~= rawget(profile, "conditionalOverrides") then
            Load()
        else
            UpdateStatus()
        end
    end
    local function Show()
        Overrides:Refresh(true)
        Load()
        Overrides.onChanged = OnChanged
    end
    content:HookScript("OnShow", Show)
    content:HookScript("OnHide", function()
        if Overrides.onChanged == OnChanged then Overrides.onChanged = nil end
    end)
    Show()
end

Settings.Registry:RegisterFeature(Settings.Schema.Feature({
    id = "overridesPage",
    moverKey = "overrides",
    category = "global",
    nav = { tileId = "global", subPageIndex = 8 },
    sections = {
        Settings.Schema.Section({ id = "settings", kind = "page", minHeight = 80, build = BuildOverrides }),
    },
}))
