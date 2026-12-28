local ADDON_NAME, ns = ...
local QUI = QUI
local GUI = QUI.GUI
local Settings = ns.Settings
local FullSurface = Settings and Settings.FullSurface
local ClearFrame = FullSurface and FullSurface.ClearFrame

local function ResolveModel(feature)
    local model = feature and feature.model or nil
    if type(model) == "function" then
        model = model()
    end
    if type(model) == "table" then
        return model
    end
    return ns.QUI_GroupFramesSettingsModel
end

local function NormalizeContextMode(contextMode)
    local model = ResolveModel()
    local normalize = model and model.NormalizeContextMode
    if type(normalize) == "function" then
        return normalize(contextMode)
    end
    return contextMode
end
local State = {
    contextMode = "party",
    activeTab   = "general",
    dropdown    = nil,
    previewHost = nil,
    activeBody  = nil,
    repaintTabs = nil,
    previewFilter = {
        threat = true, dispel = true, auras = true, indicators = true,
        targetedSpells = true, targetHighlight = true, pets = true, range = true,
    },
}

local TabModel
local EnsureTabModel

local function CurrentOptionsWindow()
    return (GUI and GUI.MainFrame) or _G.QUI_Options
end

local CurrentPreviewVDB

local function PreviewLabel(party, raid)
    local title = State.contextMode == "raid" and raid or party
    local vdb, db = CurrentPreviewVDB()
    if db and (not db.enabled or (vdb and vdb.enabled == false)) then
        return title .. " (" .. ns.L["Disabled"] .. ")"
    end
    return title
end

local function UpdatePreviewTitle()
    local p = State.previewPanel
    if p then p.SetTitle(PreviewLabel(ns.L["Preview — Party"], ns.L["Preview — Raid"])) end
end

local previewObserverInstalled = false
local function InstallPreviewObserver()
    if previewObserverInstalled or not _G.QUI_SetGroupFramePreviewObserver then
        return
    end
    previewObserverInstalled = true
    _G.QUI_SetGroupFramePreviewObserver(function(_, wrapper)
        if State.inlineActive and State.inlinePreview then
            State.inlinePreview.Layout()
            return
        end
        local p = State.previewPanel
        if not p then return end
        UpdatePreviewTitle()
        if p.RefreshControlStrip and CurrentPreviewVDB then
            p.RefreshControlStrip(CurrentPreviewVDB())
        end
        State.previewGen = (State.previewGen or 0) + 1
        local gen = State.previewGen
        local cell = wrapper and wrapper.previewCell
        local w, h = FullSurface.MeasureRenderedExtent(cell)
        if w <= 0 or h <= 0 then
            C_Timer.After(0, function()
                if State.previewGen ~= gen or not State.previewPanel then return end
                local w2, h2 = FullSurface.MeasureRenderedExtent(cell)
                if w2 > 0 and h2 > 0 then
                    State.previewPanel.Resize(w2, h2)
                end
            end)
            return
        end
        p.Resize(w, h)
    end)
end

local FILTER_DEFS = {
    { key = "threat",     label = ns.L["Threat"] },
    { key = "dispel",     label = ns.L["Dispel"] },
    { key = "auras",      label = ns.L["Auras"] },
    { key = "indicators", label = ns.L["Indicators"] },
    { key = "targetedSpells", label = ns.L["Targeted Spells"] },
    { key = "targetHighlight", label = ns.L["Target Highlight"] },
    { key = "pets",       label = ns.L["Pet Frames"] },
    { key = "range",      label = ns.L["Range Fade"] },
}

local STRIP_CARD_ROW_H = 32
local STRIP_HEIGHT = (4 * STRIP_CARD_ROW_H) + 8 + 28 + 6

function CurrentPreviewVDB()
    local Driver = ns.QUI_GroupFramesPreview
    if not Driver or not Driver._GetGFDB or not Driver._GetContextDB then return nil end
    local gfdb = Driver._GetGFDB()
    return Driver._GetContextDB(gfdb, State.contextMode), gfdb
end

local function ApplyFilterToDriver()
    if _G.QUI_SetGroupFramePreviewFilter then
        _G.QUI_SetGroupFramePreviewFilter(State.previewFilter)
    end
end

local function BuildControlStrip(panel)
    local strip = panel.controlStrip
    if not strip or strip._quiBuilt then return end
    strip._quiBuilt = true
    local Driver = ns.QUI_GroupFramesPreview
    local optionsAPI = ns.QUI_Options
    if not optionsAPI or not optionsAPI.CreateSettingsCardGroup or not optionsAPI.BuildSettingRow then
        return
    end
    local cells = {}

    local card = optionsAPI.CreateSettingsCardGroup(strip, 0)
    for _, def in ipairs(FILTER_DEFS) do
        local toggle = GUI:CreateFormToggle(card.frame, nil, def.key, State.previewFilter, function()
            ApplyFilterToDriver()
        end, { searchable = false })
        cells[def.key] = optionsAPI.BuildSettingRow(card.frame, def.label, toggle)
    end
    card.AddRow(cells.threat, cells.dispel)
    card.AddRow(cells.auras, cells.indicators)
    card.AddRow(cells.targetedSpells, cells.targetHighlight)
    card.AddRow(cells.pets, cells.range)
    card.Finalize()

    local _, gfdb = CurrentPreviewVDB()
    local raidSlider = GUI:CreateFormSlider(strip, nil, 5, 40, 5, "raidCount",
        (gfdb and gfdb.testMode) or {}, function(value)
            local Drv = ns.QUI_GroupFramesPreview
            local snapped = (Drv and Drv._SnapRaidCount(value)) or value
            if gfdb and gfdb.testMode then gfdb.testMode.raidCount = snapped end
            if _G.QUI_RefreshGroupFramePreview then
                _G.QUI_RefreshGroupFramePreview("raid")
            end
        end, nil, { searchable = false })
    local raidRow = optionsAPI.BuildSettingRow(strip, ns.L["Raid Size"], raidSlider)
    raidRow:ClearAllPoints()
    raidRow:SetPoint("TOPLEFT", card.frame, "BOTTOMLEFT", 12, -8)
    raidRow:SetPoint("TOPRIGHT", card.frame, "BOTTOMRIGHT", -12, -8)

    panel.RefreshControlStrip = function(vdb)
        for _, def in ipairs(FILTER_DEFS) do
            local c = cells[def.key]
            local enabled = (Driver and Driver._ChipEnabledInConfig(vdb, def.key)) and true or false
            if c and c.SetEnabled then c:SetEnabled(enabled) end
        end
        if State.contextMode == "raid" then raidRow:Show() else raidRow:Hide() end
    end
end

local function EnsurePreviewPanel()
    local win = CurrentOptionsWindow()
    if not win then return nil end

    local cached = State.previewPanel
    if cached and cached.frame and cached.frame:GetParent() == win then
        return cached
    end

    if cached then
        State.previewPanel = nil
        if cached.frame then
            cached.frame:Hide()
            cached.frame:ClearAllPoints()
        end
    end

    if not FullSurface or type(FullSurface.CreateDockedPreviewPanel) ~= "function" then
        return nil
    end

    State.previewSession = State.previewSession or {}
    local panel = FullSurface.CreateDockedPreviewPanel({
        gui = GUI,
        title = ns.L["Preview"],
        idSuffix = "GroupFrames",
        window = win,
        controlStripHeight = STRIP_HEIGHT,
        minWidth = 240,
        sessionState = State.previewSession,
    })
    if not panel then return nil end

    State.previewPanel = panel
    InstallPreviewObserver()
    BuildControlStrip(panel)
    return panel
end

local function RefreshPreviewPanel()
    if State.inlineActive and State.inlinePreview then
        local p = State.inlinePreview
        if State.previewPanel then State.previewPanel.Hide() end
        p.Refresh()
        return
    end
    local panel = EnsurePreviewPanel()
    if not panel then return end
    UpdatePreviewTitle()
    if panel.RefreshControlStrip then
        local vdb = CurrentPreviewVDB()
        panel.RefreshControlStrip(vdb)
    end
    if _G.QUI_BuildGroupFramePreview then
        _G.QUI_BuildGroupFramePreview(panel.contentHost, State.contextMode)
    end
end

local ContextSelection = FullSurface and FullSurface.CreateSelectionController
    and FullSurface.CreateSelectionController(State, {
        stateKey = "contextMode",
        normalize = NormalizeContextMode,
        afterSet = function(key)
            EnsureTabModel():ApplyNormalized()

            if State.inlineActive and State.inlinePreview then
                State.inlinePreview.Refresh()
            elseif _G.QUI_RefreshGroupFramePreview then
                _G.QUI_RefreshGroupFramePreview(key)
            end
            if State.previewPanel and State.previewPanel.RefreshControlStrip then
                local vdb = CurrentPreviewVDB()
                State.previewPanel.RefreshControlStrip(vdb)
            end
            UpdatePreviewTitle()

            if State.repaintTabs then
                State.repaintTabs(false)
            end
        end,
    })

local function SetContextMode(key)
    ContextSelection:Set(key)
end

local function GetContextMode()
    return State.contextMode
end

local function SetActiveTab(tabKey)
    return FullSurface.SelectTab(State, EnsureTabModel(), tabKey)
end

local function NavigateSearchEntry(entry)
    if type(entry) ~= "table" then
        return false
    end

    local handled = false
    if entry.providerKey == "raidFrames" or entry.providerKey == "spotlightFrames" then
        SetContextMode("raid")
        handled = true
    elseif entry.providerKey == "partyFrames" then
        SetContextMode("party")
        handled = true
    end

    if SetActiveTab(entry.surfaceTabKey) then
        handled = true
    end

    return handled
end

local function GetSearchRoot()
    return State.activeBody
end

EnsureTabModel = function(feature)
    if TabModel then
        return TabModel
    end

    local model = ResolveModel(feature)
    local getTabDefinitions = model and model.GetTabDefinitions
    local tabDefinitions = type(getTabDefinitions) == "function" and getTabDefinitions() or {}

    TabModel = FullSurface and FullSurface.CreateTabModel
        and FullSurface.CreateTabModel(State, {
            stateKey = "activeTab",
            defaultKey = "general",
            tabs = tabDefinitions,
        })

    return TabModel
end

local function BuildTabStrip(parent)
    return FullSurface.CreateTabStrip(parent, {
        wrapRows = true,
        rowSpacing = 2,
        fallbackWidth = 780,
    })
end

local function InlinePanelFor(body)
    local owner = body
    while owner do
        local preview = rawget(owner, "_preview")
        local tile = rawget(owner, "_quiOptionsTile")
        preview = preview or (tile and tile._preview)
        if preview and preview._gfInlinePreviewPanel then return preview._gfInlinePreviewPanel end
        owner = owner:GetParent()
    end
end

local function ActivatePreviewBody(body)
    if not body then return end

    local inline = InlinePanelFor(body)
    if inline then State.inlinePreview = inline end
    State.inlineActive = inline ~= nil
    local getContextMode = body._gfPreviewContextGetter
    if type(getContextMode) == "function" then
        local contextMode = NormalizeContextMode(getContextMode())
        if contextMode and contextMode ~= State.contextMode then
            SetContextMode(contextMode)
        end
    end

    State.inlineActive = inline ~= nil
    if _G.QUI_SetGroupFramePreviewFilter then
        _G.QUI_SetGroupFramePreviewFilter(State.inlineActive and {} or State.previewFilter)
    end
    if State.previewPanel and not State.inlineActive then State.previewPanel.Show() end
    RefreshPreviewPanel()
end

-- When the group editor supplies its own history, shortcuts must restore
-- its context and refresh the same surfaces as the editor's buttons.
local function BindHistory(context, repaint)
    local history = ns.QUI_GroupFramesHistory
    if not history or not GUI.SettingsHistory or not context then return end
    GUI.SettingsHistory.BindEditor(context.row, function(forward)
        local mode, sections = history.Replay(forward)
        if not mode then return false end
        if State.invalidateTabBodies then State.invalidateTabBodies() end
        context.dropdown:SetValue(mode, true)
        if mode ~= State.contextMode then
            SetContextMode(mode)
        elseif State.repaintTabs then
            State.repaintTabs(false)
        end
        if repaint then repaint() end
        ns.QUI_GroupFramesSettingsSchema.RefreshHistory(mode, sections)
        return true
    end, repaint and history)
end

-- Search and other pages can expose the same saved controls without
-- inheriting the group tab's form hook. Give the edit to one owner.
local function BeginExternalEdit(widget, path)
    local history = ns.QUI_GroupFramesHistory
    if not history or not history.Bind then return end
    local key = path[3] or widget._syncDBKey
    local mode = type(key) == "string" and key:match("^raid") and "raid" or "party"
    local host = {}
    history.Bind(host, mode)
    local finish = host._quiBeginFormEdit(widget)
    if not finish then return end
    return function()
        finish()
        return {
            widget = widget,
            footer = history,
            replay = function(forward)
                local group, sections = history.Replay(forward)
                if not group then return false end
                if State.invalidateTabBodies then State.invalidateTabBodies() end
                GUI:RefreshWidgetInstances()
                ns.QUI_GroupFramesSettingsSchema.RefreshHistory(group, sections)
                return true
            end,
        }
    end
end

local function BindPreviewBody(body, getContextMode)
    if not body then return end
    body._gfPreviewContextGetter = getContextMode
    EnsurePreviewPanel()
    if not body._gfPreviewHooked then
        body._gfPreviewHooked = true
        body:HookScript("OnShow", function()
            ActivatePreviewBody(body)
        end)
        body:HookScript("OnHide", function()
            if State.previewPanel then State.previewPanel.Hide() end
        end)
    end
    if State.previewPanel and body:IsVisible() then
        ActivatePreviewBody(body)
    end
end

local function BuildHistoryControls(contextDropdown)
    local history = ns.QUI_GroupFramesHistory
    if not history or not contextDropdown then return end
    local row = contextDropdown.row
    local function Replay(forward)
        -- Commit a focused form before replay can hide it and trigger a late edit.
        local focus = GetCurrentKeyBoardFocus and GetCurrentKeyBoardFocus()
        local parent = focus and focus.GetParent and focus:GetParent()
        if parent and not parent._quiBeginFormEdit and parent.GetParent then parent = parent:GetParent() end
        if parent and parent._quiBeginFormEdit and focus.ClearFocus then focus:ClearFocus() end
        local mode, sections = history.Replay(forward)
        if not mode then return end
        State.invalidateTabBodies()
        contextDropdown.dropdown:SetValue(mode, true)
        if mode ~= State.contextMode then
            SetContextMode(mode)
        else
            State.repaintTabs(false)
        end
        ns.QUI_GroupFramesSettingsSchema.RefreshHistory(mode, sections)
    end
    local undo = GUI:CreateButton(row, ns.L["Undo"], 72, 24, function() Replay(false) end,
        "ghost", ns.L["Undo the last Party or Raid settings change in this profile."])
    local redo = GUI:CreateButton(row, ns.L["Redo"], 72, 24, function() Replay(true) end,
        "ghost", ns.L["Reapply the last Group Frames change you undid."])
    redo:SetPoint("RIGHT", row, "RIGHT", 0, 0)
    undo:SetPoint("RIGHT", redo, "LEFT", -6, 0)

    local function Update()
        local canUndo, canRedo = history.Available()
        undo:SetEnabled(canUndo)
        redo:SetEnabled(canRedo)
    end
    local function Activate()
        history.onChanged = Update
        row:RegisterEvent("PLAYER_REGEN_DISABLED")
        row:RegisterEvent("PLAYER_REGEN_ENABLED")
        Update()
    end
    row:SetScript("OnEvent", Update)
    row:HookScript("OnShow", Activate)
    row:HookScript("OnHide", function()
        if history.onChanged == Update then history.onChanged = nil end
        row:UnregisterAllEvents()
    end)
    if row:IsVisible() then Activate() end
end

local function BuildTileBody(body, _, _, feature)
    local tabModel = EnsureTabModel(feature)
    local DROPDOWN_ROW_H = 30
    local contextDropdown

    local result = FullSurface.BuildScrollTabBody(body, {
        cacheTabBodies = true,
        state = State,
        clearFrame = ClearFrame,
        createTabStrip = BuildTabStrip,
        resolveVariantKey = function() return State.contextMode end,
        tabTopOffset = -(DROPDOWN_ROW_H + 8),
        initialize = function()
            State.activeTab = State.activeTab or "general"
            local model = ResolveModel(feature)
            local getContextOptions = model and model.GetContextOptions
            State.contextMode = NormalizeContextMode(State.contextMode)
            contextDropdown = FullSurface.BuildContextDropdownRow(body, {
                gui = GUI,
                label = ns.L["Unit Group"],
                stateKey = "_contextMode",
                selectedValue = State.contextMode,
                options = type(getContextOptions) == "function" and getContextOptions() or {},
                meta = {
                    description = ns.L["Switch between Party and Raid frame settings. Spotlight is only available for Raid frames."],
                },
                height = DROPDOWN_ROW_H,
                width = 300,
                config = { labelWidth = 120 },
                onChanged = function(value)
                    SetContextMode(value)
                end,
            })
            BuildHistoryControls(contextDropdown)
        end,
        getTabs = function()
            return tabModel:GetTabs()
        end,
        getActiveTab = function()
            return tabModel:GetActiveKey()
        end,
        setActiveTab = function(tabKey)
            tabModel:SetActiveKey(tabKey)
        end,
        render = function(host, activeTab)
            return tabModel:RenderKey(host, activeTab)
        end,
        repaintOnSizeChanged = true,
        deferResizeRepaint = true,
        preventReentry = true,
    })

    body._gfInlinePreview = true
    BindHistory(contextDropdown)
    BindPreviewBody(body, function()
        local db = contextDropdown and contextDropdown.dropdownDB
        return (db and db._contextMode) or State.contextMode
    end)

    return result
end

local function BuildInlinePreview(parent)
    local options = { single = true, tier = "small", raidCount = 20, zoom = 2, scenario = 1 }
    local host = CreateFrame("Frame", nil, parent)
    host:SetPoint("TOPLEFT", parent, "TOPLEFT", 14, -42)
    host:SetPoint("BOTTOMRIGHT", parent, "BOTTOMRIGHT", -14, 12)
    host._quiGroupPreviewOptions = options
    parent._quiPreviewHost = host
    parent._quiPreviewChromeHeight = 54
    parent:SetHeight(190)
    parent._quiPreviewCollapsedHeight = 38
    local header = CreateFrame("Frame", nil, parent)
    header:SetPoint("TOPLEFT", 10, -6)
    header:SetPoint("TOPRIGHT", -120, -6)
    header:SetHeight(28)
    header._quiPreviewActionHeight = 26
    parent._quiPreviewHeader = header
    local label = GUI:CreateLabel(header, ns.L["Party"], 12)
    label:ClearAllPoints()
    label:SetPoint("LEFT", 0, 0)
    local panel = { host = host }
    State.inlinePreview = panel
    parent._gfInlinePreviewPanel = panel
    local sizeButton, groupButton, zoomButton, countButton, scenarioButton
    local function Bounds(root)
        local left, right, top, bottom
        local function Visit(region)
            if not region:IsShown() then return end
            local l, r, t, b = region:GetLeft(), region:GetRight(), region:GetTop(), region:GetBottom()
            if l and r and t and b then
                local scale = region:GetEffectiveScale() / root:GetEffectiveScale()
                l, r, t, b = l * scale, r * scale, t * scale, b * scale
                left = left and math.min(left, l) or l
                right = right and math.max(right, r) or r
                top = top and math.max(top, t) or t
                bottom = bottom and math.min(bottom, b) or b
            end
            if region.GetChildren then for _, child in ipairs({region:GetChildren()}) do Visit(child) end end
            if region.GetRegions then for _, child in ipairs({region:GetRegions()}) do Visit(child) end end
        end
        Visit(root)
        return left, right, top, bottom
    end
    panel.Layout = function()
        local Driver = ns.QUI_GroupFramesPreview
        local root = Driver and Driver._state.root
        if not root or root:GetParent() ~= host or not host:IsVisible() or panel.layingOut then return end
        panel.layingOut = true
        label:SetText(PreviewLabel(ns.L["Party"], ns.L["Raid"]))
        root:SetScale(1)
        root:ClearAllPoints()
        root:SetPoint("TOPLEFT", host, "TOPLEFT", 0, 0)
        local l, r, t, b = Bounds(root)
        if not l then panel.layingOut = nil; return end
        local w, h = math.max(1, r - l), math.max(1, t - b)
        if not options.single and not parent._quiPreviewCollapsed then
            local fit = math.min(1, math.max(0.1, (host:GetWidth() - 12) / w))
            local height = math.min(285, math.max(120, 66 + h * fit))
            if math.abs((parent._quiPreviewNaturalHeight or parent:GetHeight()) - height) > 0.5 then parent:SetHeight(height) end
        end
        local scale = math.min(options.single and options.zoom or 1, math.max(0.1, (host:GetWidth() - 12) / w), math.max(0.1, ((parent._quiPreviewViewport or host):GetHeight() - 12) / h))
        local dx, dy = l - root:GetLeft(), root:GetTop() - t
        root:SetScale(scale)
        root:ClearAllPoints()
        root:SetPoint("TOPLEFT", host, "TOPLEFT", (host:GetWidth() / scale - w) / 2 - dx, -(host:GetHeight() / scale - h) / 2 + dy)
        panel.layingOut = nil
    end
    panel.Refresh = function()
        label:SetText(PreviewLabel(ns.L["Party"], ns.L["Raid"]))
        sizeButton:SetShown(State.contextMode == "raid")
        sizeButton.text:SetText(ns.L[options.tier == "small" and "Small" or options.tier == "medium" and "Medium" or "Large"])
        groupButton.text:SetText(options.single and ns.L["Full group"] or ns.L["Single frame"])
        zoomButton:SetShown(options.single)
        countButton:SetShown(not options.single and State.contextMode == "raid")
        scenarioButton:SetShown(options.single)
        scenarioButton:ClearAllPoints()
        scenarioButton:SetPoint("LEFT", State.contextMode == "raid" and sizeButton or label, "RIGHT", 10, 0)
        if ns.UIKit and ns.UIKit.ScheduleRefreshRoundedSurfaces then
            ns.UIKit.ScheduleRefreshRoundedSurfaces(header)
        end
        parent:SetHeight(options.single and 190 or 285)
        if _G.QUI_BuildGroupFramePreview then _G.QUI_BuildGroupFramePreview(host, State.contextMode) end
        panel.Layout()
    end
    sizeButton = GUI:CreateButton(header, ns.L["Small"], 78, 26, function()
        options.tier = options.tier == "small" and "medium" or options.tier == "medium" and "large" or "small"
        panel.Refresh()
    end, "ghost", ns.L["Click to cycle Small, Medium, and Large raid frame sizes."])
    sizeButton:SetPoint("LEFT", label, "RIGHT", 10, 0)
    local scenarios = { ns.L["Normal"], ns.L["Threat"], ns.L["Dispel"], ns.L["Range Fade"], ns.L["Targeted Spells"] }
    scenarioButton = GUI:CreateButton(header, scenarios[1], 116, 26, function()
        options.scenario = options.scenario % #scenarios + 1
        scenarioButton.text:SetText(scenarios[options.scenario])
        panel.Refresh()
    end, "ghost", ns.L["Click to cycle preview scenarios without changing your settings."])
    groupButton = GUI:CreateButton(header, ns.L["Full group"], 100, 26, function()
        options.single = not options.single
        panel.Refresh()
    end, "ghost")
    groupButton:SetPoint("RIGHT", header, "RIGHT", 0, 0)
    zoomButton = GUI:CreateButton(header, "2×", 46, 26, function()
        options.zoom = options.zoom == 2 and 3 or options.zoom == 3 and 1 or 2
        zoomButton.text:SetText(options.zoom .. "×")
        panel.Layout()
    end, "ghost", ns.L["Click to cycle preview zoom. The specimen stays fitted inside the card."])
    zoomButton:SetPoint("RIGHT", groupButton, "LEFT", -6, 0)
    countButton = GUI:CreateButton(header, "20 " .. ns.L["Players"], 88, 26, function()
        options.raidCount = options.raidCount >= 40 and 5 or options.raidCount + 5
        countButton.text:SetText(options.raidCount .. " " .. ns.L["Players"])
        panel.Refresh()
    end, "ghost", ns.L["Click to cycle the preview group size from 5 to 40 players."])
    countButton:SetPoint("RIGHT", groupButton, "LEFT", -6, 0)
    host:HookScript("OnSizeChanged", panel.Layout)
    parent:HookScript("OnShow", function()
        State.inlinePreview = panel
        State.inlineActive = true
        if State.previewPanel then State.previewPanel.Hide() end
        panel.Refresh()
    end)
    parent:HookScript("OnHide", function() State.inlineActive = false end)
    InstallPreviewObserver()
end

local function ShowPreviewOn(body, getContextMode)
    BindPreviewBody(body, getContextMode)
end

local function HidePreview()
    if State.previewPanel then State.previewPanel.Hide() end
end

local function InvalidateTabBodies(rebind)
    if State.invalidateTabBodies then
        State.invalidateTabBodies()
    end
    if rebind and State.repaintTabs then State.repaintTabs(false) end
end

ns.QUI_GroupFramesSettingsSurface = {
    BindHistory = BindHistory,
    BeginExternalEdit = BeginExternalEdit,
    GetNavigationContext = function()
        return { providerKey = NormalizeContextMode(State.contextMode) == "raid" and "raidFrames" or "partyFrames" }
    end,
    BuildInlinePreview = BuildInlinePreview,
    InvalidateTabBodies = InvalidateTabBodies,
    SetContextMode = SetContextMode,
    GetContextMode = GetContextMode,
    SetActiveTab = SetActiveTab,
    NavigateSearchEntry = NavigateSearchEntry,
    GetSearchRoot = GetSearchRoot,
    RenderPage = BuildTileBody,
    ShowPreviewOn = ShowPreviewOn,
    HidePreview = HidePreview,
}
