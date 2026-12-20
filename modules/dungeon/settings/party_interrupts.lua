local _, ns = ...
local Settings = ns.Settings

local function Refresh()
    if _G.QUI_RefreshPartyInterrupts then _G.QUI_RefreshPartyInterrupts() end
end

Settings.ProviderFeatures:Register({
    id = "partyInterrupts",
    category = "dungeon",
    nav = { tileId = "gameplay", subPageIndex = 6 },
    getDB = function(profile) return profile and profile.partyInterrupts end,
    apply = Refresh,
    providerKey = "partyInterrupts",
})

Settings.ProviderPanels:RegisterAfterLoad(function(ctx)
    local GUI, U = ctx.GUI, ctx.U
    ctx.RegisterShared("partyInterrupts", { build = function(content, key)
        local profile = U.GetProfileDB()
        local db = profile and profile.partyInterrupts
        if not db then return 80 end
        local layout = ns.QUI_SettingsLayoutShared.MakeLayout(content, U)
        local section
        local function Start(title)
            if section then layout.closeSection(section) end
            layout.headerAt(title)
            section = layout.sectionAt()
        end
        local function Row(label, widget)
            return ns.QUI_Options.BuildSettingRow(section.frame, label, widget)
        end
        local function Check(field, label, description)
            return Row(label, GUI:CreateFormCheckbox(section.frame, nil, field, db, Refresh,
                { description = description }))
        end
        local function Slider(field, label, low, high)
            return Row(label, GUI:CreateFormSlider(section.frame, nil, low, high, 1, field, db, Refresh))
        end
        local function Color(field, label)
            return Row(label, GUI:CreateFormColorPicker(section.frame, nil, field, db, Refresh))
        end

        Start(ns.L["Tracking"])
        section.AddRow(
            Check("enabled", ns.L["Enable Party Interrupts"], ns.L["Track your party of up to five players. Raids and solo play are excluded."]),
            Check("dungeonsOnly", ns.L["Dungeons Only"]))
        section.AddRow(Check("showPlayer", ns.L["Include Yourself"]), Check("showBars", ns.L["Show Cooldown Bars"]))
        section.AddRow(Check("showReady", ns.L["Show When Ready"]), Check("showUnknown", ns.L["Show Unknown Cooldowns"]))
        layout.closeSection(section)
        section = nil

        local actions = CreateFrame("Frame", nil, content)
        local hint = GUI:CreateLabel(actions, ns.L["~ marks estimates. ? means unknown. Missed casts, hidden talents and client restrictions can leave timers incomplete."], 11, GUI.Colors.textMuted)
        hint:SetPoint("TOPLEFT", 0, 0)
        hint:SetPoint("RIGHT", actions, "RIGHT", 0, 0)
        hint:SetJustifyH("LEFT")
        hint:SetWordWrap(true)
        local preview = GUI:CreateButton(actions, ns.L["Toggle Preview"], 132, 24, function()
            ns.PartyInterrupts.Preview(not ns.PartyInterrupts.IsPreview("settings"), "settings")
        end)
        preview:SetPoint("BOTTOMLEFT")
        actions:SetScript("OnHide", function()
            if ns.PartyInterrupts and ns.PartyInterrupts.IsPreview("settings") then
                ns.PartyInterrupts.Preview(false, "settings")
            end
        end)
        local clear = GUI:CreateButton(actions, ns.L["Clear Timers"], 120, 24, function()
            ns.PartyInterrupts.Reset()
        end)
        clear:SetPoint("LEFT", preview, "RIGHT", 8, 0)
        layout.placeCustom(actions, 70)

        Start(ns.L["Cooldown Bars"])
        section.AddRow(Slider("width", ns.L["Bar Width"], 140, 400), Slider("barHeight", ns.L["Bar Height"], 14, 40))
        section.AddRow(Slider("spacing", ns.L["Bar Spacing"], 0, 12), Slider("fontSize", ns.L["Font Size"], 8, 20))
        section.AddRow(Check("showIcons", ns.L["Show Spell Icons"]), Check("showSpell", ns.L["Show Spell Name"]))
        section.AddRow(Check("growUp", ns.L["Grow Up"]), Check("classColors", ns.L["Use Class Colors"],
            ns.L["Use class colors for cooldown bars instead of the selected cooldown color."]))
        section.AddRow(Color("cooldownColor", ns.L["Cooldown Color"]), Color("readyColor", ns.L["Ready Color"]))
        section.AddRow(Color("backgroundColor", ns.L["Background Color"]))

        Start(ns.L["Nameplates"])
        section.AddRow(
            Check("friendlyPlates", ns.L["Party Cooldowns"], ns.L["Show interrupt icons above visible party nameplates outside instances. Restricted plates are skipped."]),
            Check("enemyPlates", ns.L["Show Interrupter"], ns.L["Briefly show who interrupted an enemy above its nameplate when the client identifies a party member or pet."]))
        section.AddRow(Slider("plateSize", ns.L["Icon Size"], 14, 42))
        section.AddRow(Slider("plateX", ns.L["X Offset"], -150, 150), Slider("plateY", ns.L["Y Offset"], -80, 80))
        layout.closeSection(section)

        U.BuildPositionCollapsible(content, key, nil, layout.sections, layout.relayoutSections)
        U.BuildOpenFullSettingsLink(content, key, layout.sections, layout.relayoutSections)
        layout.relayoutSections()
        return content:GetHeight()
    end })
end)
