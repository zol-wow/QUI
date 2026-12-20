local _, ns = ...
local Finder, UI, Helpers = ns.GroupFinder, ns.UIKit, ns.Helpers
local GetGeneral = Helpers.CreateDBGetter("general")
local forever = ns.Client.isForever
local WIDTH, PAGE_SIZE = 332, 7
local views, notes = {}, nil
local watcher = CreateFrame("Frame")
local RefreshView

local function Settings()
    local general = GetGeneral()
    local cfg = general and general.groupFinder
    if type(cfg) == "table" and cfg.enabled == true then return cfg end
end

local function Chrome(frame)
    local r, g, b, a, br, bg, bb = UI.GetWindowColors()
    if not frame.fill then frame.fill = UI.CreateBackground(frame) end
    frame.fill:SetVertexColor(br, bg, bb, 1)
    UI.UpdateBorderLines(frame, 1, r, g, b, a)
end

local function Label(parent, x, y, width, size)
    local label = UI.CreateText(parent, size or 11, nil, "")
    label:SetPoint("TOPLEFT", parent, "TOPLEFT", x, -y)
    label:SetWidth(width)
    label:SetJustifyH("LEFT")
    return label
end

local function Button(parent, x, y, width, text, click, help)
    local button = UI.CreateButton(parent, {
        width = width, height = 22, text = text, onClick = click, tooltip = help,
    })
    button:SetPoint("TOPLEFT", parent, "TOPLEFT", x, -y)
    return button
end

local function Field(parent, x, y, width, limit)
    local box = CreateFrame("EditBox", nil, parent)
    box:SetPoint("TOPLEFT", parent, "TOPLEFT", x, -y)
    box:SetSize(width, 22)
    box:SetAutoFocus(false)
    box:SetTextInsets(6, 6, 0, 0)
    box:SetMaxLetters(limit)
    Helpers.ApplyFontWithFallback(box, UI.ResolveFontPath(), 11, "")
    UI.CreateBackground(box, 1, 1, 1, 0.06)
    UI.UpdateBorderLines(box, 1, 1, 1, 1, 0.25)
    box:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    return box
end

local function Display(value)
    return value and math.floor(value) or "?"
end

local function Duration(value)
    if not value then return "?" end
    return ("%d:%02d"):format(math.floor(value / 60), value % 60)
end

local function ResultText(row)
    local activity = Finder.Activity(row)
    local title = row.title or activity or ns.L["Group"]
    local tag = activity
    if row.invited then tag = ns.L["Invited"]
    elseif row.mismatch then tag = ns.L["Filter mismatch"]
    elseif row.stale then tag = ns.L["Expiring soon"]
    elseif row.applied then tag = ns.L["Applied"]
    elseif row.own then tag = ns.L["Your group"]
    elseif row.censored then tag = ns.L["Hidden listing"]
    elseif not row.title then tag = nil end
    local stats = ns.L["T %s   H %s   D %s    Rating %s    iLvl %s    Age %s"]:format(
        Display(row.tank), Display(row.healer), Display(row.dps),
        Display(row.rating), Display(row.ilvl), Duration(row.age))
    return title, tag, stats
end

local roleNames = { TANK = _G.TANK, HEALER = _G.HEALER, DAMAGER = _G.DAMAGER }
local function ApplicantText(row)
    local title = ("#%d.%d  %s"):format(row.group, row.index, row.name or row.class or ns.L["Applicant"])
    local spec = row.spec or "?"
    if row.name and row.class then spec = spec .. " " .. row.class end
    local stats = ns.L["%s    Rating %s    iLvl %s"]:format(spec, Display(row.rating), Display(row.ilvl))
    return title, roleNames[row.role] or row.role, stats
end

local function ShowDetails(button)
    local data, cfg = button.data, Settings()
    if not data or not cfg or not Finder.Available() then return end
    local lines = {}
    if data.applicant then
        lines[1] = ns.L["Member %d of %d. Click to locate this party in the applicant list."]:format(data.index, data.size)
    else
        lines[1] = Finder.Activity(data)
        lines[#lines + 1] = ns.L["Open slots    Tank %s    Healer %s    DPS %s"]:format(
            Display(data.opentank), Display(data.openhealer), Display(data.opendps))
        local classes = {}
        for _, token in ipairs(Finder.classes) do
            local count = data[token:lower()]
            if count and count > 0 then
                local label = _G.LOCALIZED_CLASS_NAMES_MALE and _G.LOCALIZED_CLASS_NAMES_MALE[token]
                classes[#classes + 1] = (label or token) .. " " .. count
            end
        end
        if #classes > 0 then lines[#lines + 1] = table.concat(classes, ", ") end
        lines[#lines + 1] = ns.L["Bloodlust %s    Battle resurrection %s"]:format(Display(data.hasbl), Display(data.hasbr))
        if data.remaining then
            lines[#lines + 1] = ns.L["Application expires in %s. Click to locate the native cancel button."]:format(Duration(data.remaining))
        elseif not data.applied and not data.own then
            lines[#lines + 1] = not forever and cfg.quickSignup == true
                and ns.L["Click to open sign-up if eligible. Confirm in Blizzard's dialog."]
                or ns.L["Click to select in the native list."]
        end
    end
    UI.ShowTooltipOption(button, { title = button.title:GetText(), text = table.concat(lines, "\n") })
end

local function ShowPage(view, page)
    local rows = view.rows
    local pages = math.max(1, math.ceil(#rows / PAGE_SIZE))
    page = math.max(1, math.min(page, pages))
    view.page = page
    view.previous:SetEnabled(page > 1)
    view.next:SetEnabled(page < pages)
    view.position:SetText(("%d / %d"):format(page, pages))
    for i, button in ipairs(view.buttons) do
        local data = rows[(page - 1) * PAGE_SIZE + i]
        local hovered = data and button:IsMouseMotionFocus()
        if button.data and not hovered then UI.HideTooltipOption(button) end
        button.data = data
        if data then
            local build = data.applicant and ApplicantText or ResultText
            local title, tag, stats = build(data)
            button.title:SetWidth(tag and 180 or WIDTH - 34)
            button.title:SetText(title)
            button.tag:SetText(tag or "")
            button.stats:SetText(stats)
            if data.stale or data.mismatch then button.tag:SetTextColor(1, 0.65, 0.25)
            elseif data.applied then button.tag:SetTextColor(0.35, 1, 0.65)
            else button.tag:SetTextColor(UI.GetSkinTextAccent()) end
            button:Show()
            if hovered then ShowDetails(button) end
        else
            button:Hide()
        end
    end
end

local function FrameLevel(frame)
    local level = frame and frame:GetFrameLevel()
    if not Helpers.IsSecretValue(level) then return level end
end

local function CoverLevel(panel)
    -- Retail suggestions overlap the list. The deepest row icons sit four
    -- levels above the ScrollBox. Prefer privacy if there isn't room for both.
    local listLevel, suggestions = FrameLevel(panel.ScrollBox), FrameLevel(panel.AutoCompleteFrame)
    if listLevel and suggestions and suggestions > listLevel + 5 then
        return suggestions - 1
    end
    return (listLevel or FrameLevel(panel) or 0) + 30
end

local function UpdateCover(view, cfg)
    local privacy = cfg and cfg.privacy == true
    local covered = privacy and not view.revealed or false
    if covered then
        local level = CoverLevel(view.panel)
        if FrameLevel(view.cover) ~= level then view.cover:SetFrameLevel(level) end
    end
    view.cover:SetShown(covered)
    if not view.toggle then return end
    view.toggle:SetShown(privacy or false)
    view.toggle:SetText(view.revealed and ns.L["Cover List"] or ns.L["Reveal List"])
end

local function MakeRow(view, index)
    local frame = view.frame
    local button = CreateFrame("Button", nil, frame)
    button:SetSize(WIDTH - 20, 40)
    button:SetPoint("TOPLEFT", frame, "TOPLEFT", 10, -82 - (index - 1) * 42)
    UI.CreateBackground(button, 1, 1, 1, index % 2 == 1 and 0.06 or 0.025)
    local highlight = button:CreateTexture(nil, "HIGHLIGHT")
    highlight:SetAllPoints()
    highlight:SetColorTexture(1, 1, 1, 0.1)
    button.title = Label(button, 6, 5, 180, 12)
    button.tag = Label(button, 190, 6, 116, 10)
    button.tag:SetJustifyH("RIGHT")
    button.stats = Label(button, 6, 23, WIDTH - 32, 10)
    button.stats:SetTextColor(0.78, 0.82, 0.88)
    button:SetScript("OnEnter", ShowDetails)
    button:SetScript("OnLeave", UI.HideTooltipOption)
    button:SetScript("OnMouseDown", function(self) self.pressed = self.data end)
    button:SetScript("OnClick", function(self)
        local cfg = Settings()
        local data, pressed = self.data, self.pressed
        self.pressed = nil
        -- A result update can reorder this page while the button is down.
        if pressed and data and (pressed.id ~= data.id or pressed.guid ~= data.guid
            or pressed.index ~= data.index or pressed.applied ~= data.applied) then return end
        if data and cfg then
            Finder.Activate(view.panel, cfg, data)
            if view.cover:IsShown() and (data.applied or data.applicant or forever) then
                view.status:SetText(ns.L["Reveal the list to use native controls."])
            end
        end
    end)
    return button
end

local function BuildFilter(view)
    local frame = view.frame
    local box = Field(frame, 10, 34, WIDTH - 105, 256)
    view.box = box
    local function Save(cfg, value)
        if cfg.expression ~= value then view.page, view.revealed = 1, false end
        cfg.expression = value
        local gui = _G.QUI and _G.QUI.GUI
        if gui and gui.RefreshWidgetInstances then gui:RefreshWidgetInstances() end
        if box:HasFocus() then box:ClearFocus() else RefreshView(view) end
    end
    view.review = Button(frame, WIDTH - 106, 58, 96, "", function()
        view.reviewOnly = not view.reviewOnly
        view.page = 1
        RefreshView(view)
    end, ns.L["Show only applications marked for review. Click one to locate its native cancel button."])
    UI.AttachTooltipOption(box, { tooltip = ns.L["Press Enter to filter. Try hasBL and hasBR and healer > 0. Use AND, OR, NOT and parentheses. See Group Finder in Quality of Life for all fields."] })
    box:SetScript("OnEnterPressed", function(self)
        local cfg = Settings()
        if not cfg or not Finder.Available() then return end
        local value = self:GetText()
        if Helpers.IsSecretValue(value) or not Finder.Parse(value) then
            view.status:SetText(ns.L["Invalid filter. Edit it or press Escape."])
            return
        end
        Save(cfg, value)
    end)
    box:SetScript("OnEditFocusLost", function()
        if frame:IsVisible() then RefreshView(view) end
    end)
    Button(frame, WIDTH - 88, 34, 78, ns.L["Clear"], function()
        local cfg = Settings()
        if not cfg then return end
        Save(cfg, "")
    end, ns.L["Clear the expression. Limits set in Quality of Life still apply."])
end

local function BuildCover(view)
    local panel = view.panel
    local cover = CreateFrame("Frame", nil, panel)
    view.cover = cover
    cover:SetAllPoints(panel.ScrollBox)
    cover:EnableMouse(true)
    UI.CreateBackground(cover, 0.05, 0.06, 0.08, 1)
    local message = UI.CreateText(cover, 12, nil, "")
    message:SetPoint("CENTER")
    message:SetText(ns.L["Streamer Privacy"])
end

local function BuildView(view)
    local panel = view.panel
    local frame = CreateFrame("Frame", nil, panel)
    frame:Hide()
    frame:SetSize(WIDTH, 414)
    frame:SetClampedToScreen(true)
    frame:EnableMouse(true)
    frame:EnableMouseWheel(true)
    view.frame = frame
    view.title = Label(frame, 10, 12, 208, 13)
    view.title:SetText(view.applicants and ns.L["Applicants"] or ns.L["Group Finder"])
    view.status = Label(frame, 10, 63, WIDTH - 20, 11)
    view.toggle = Button(frame, WIDTH - 110, 6, 100, "", function()
        local cfg = Settings()
        if cfg and cfg.privacy == true and not Finder.InCombat() then
            view.revealed = not view.revealed
            UpdateCover(view, cfg)
        end
    end, ns.L["Temporarily show or cover the original list. Closing the window restores privacy."])
    if not view.cover then BuildCover(view) end
    if view.applicants then
        view.region = Label(frame, 10, 40, WIDTH - 20)
    else
        BuildFilter(view)
    end
    view.buttons = {}
    for i = 1, PAGE_SIZE do view.buttons[i] = MakeRow(view, i) end
    view.previous = Button(frame, 10, 382, 86, ns.L["Previous"], function() ShowPage(view, view.page - 1) end)
    view.next = Button(frame, WIDTH - 96, 382, 86, ns.L["Next"], function() ShowPage(view, view.page + 1) end)
    view.position = Label(frame, 100, 387, WIDTH - 200)
    view.position:SetJustifyH("CENTER")
    frame:SetScript("OnMouseWheel", function(_, delta)
        ShowPage(view, view.page + (delta > 0 and -1 or 1))
    end)
end

local function Place(view)
    local anchor = (forever and _G.LFGParentFrame or _G.PVEFrame) or view.panel
    local left, right = anchor:GetLeft(), anchor:GetRight()
    local gap = forever and 42 or 8
    view.frame:ClearAllPoints()
    if not Helpers.HasSecretValue(left, right) and left and right
        and right + gap + WIDTH > UIParent:GetWidth() and left > WIDTH + gap then
        view.frame:SetPoint("TOPRIGHT", anchor, "TOPLEFT", -gap, -12)
    else
        view.frame:SetPoint("TOPLEFT", anchor, "TOPRIGHT", gap, -12)
    end
end

local function Stop(view)
    if view.ticker then view.ticker:Cancel(); view.ticker = nil end
    view.revealed = false
    view.reviewOnly = false
    view.rows = {}
    if view.frame then
        view.frame:Hide()
        if view.box then view.box:ClearFocus() end
        for _, button in ipairs(view.buttons) do
            UI.HideTooltipOption(button)
            button.data, button.pressed = nil, nil
            button.title:SetText("")
            button.tag:SetText("")
            button.stats:SetText("")
        end
    end
end

RefreshView = function(view, reset)
    local cfg, panel = Settings(), view.panel
    if not cfg or (view.applicants and cfg.applicants ~= true and cfg.privacy ~= true) then
        Stop(view)
        if view.cover then view.cover:Hide() end
        return
    end
    -- The unprotected list needs its cover even on a reload during combat.
    if cfg.privacy == true and not view.cover then BuildCover(view) end
    if not panel:IsVisible() or not Finder.Available() then
        if view.frame and view.frame:IsShown() then Stop(view) end
        if view.cover then UpdateCover(view, cfg) end
        return
    end
    if not view.frame then BuildView(view) end
    if reset then view.revealed = false end
    UpdateCover(view, cfg)
    if reset or not view.frame:IsShown() then
        Place(view)
        Chrome(view.frame)
        view.title:SetTextColor(UI.GetSkinTextAccent())
    end
    view.frame:Show()
    local status
    if view.applicants then
        view.region:SetText(ns.L["Game region   %s"]:format(cfg.privacy ~= true and Finder.Region() or "—"))
        view.rows = cfg.applicants == true and Finder.Applicants(panel, cfg) or {}
        status = cfg.applicants == true and ns.L["%d applicants"]:format(#view.rows) or ns.L["Streamer Privacy"]
    else
        local filter = Finder.Filter(cfg)
        local searching = Helpers.IsSecretValue(panel.searching) or panel.searching
        local review = cfg.review == true and not forever and filter ~= nil and not searching
        if not review then view.reviewOnly = false end
        view.review:SetShown(review)
        view.status:SetWidth(review and WIDTH - 120 or WIDTH - 20)
        if not view.box:HasFocus() then
            local value = type(cfg.expression) == "string" and cfg.expression or ""
            view.box:SetText(value:sub(1, 256))
            view.box:SetCursorPosition(0)
        end
        if not filter then
            status = ns.L["Invalid filter. Edit it or clear it."]
            view.rows = {}
        elseif searching then
            status = ns.L["Searching…"]
            view.rows = {}
        else
            view.rows = Finder.Results(panel, cfg, filter)
            if review then
                local flagged = {}
                for _, data in ipairs(view.rows) do
                    if data.mismatch or data.stale then flagged[#flagged + 1] = data end
                end
                view.review:SetText(view.reviewOnly and ns.L["Show All"] or ns.L["Review (%d)"]:format(#flagged))
                if view.reviewOnly then view.rows = flagged end
            end
            status = ns.L["%d groups shown"]:format(#view.rows)
        end
        if not view.ticker then
            view.ticker = C_Timer.NewTicker(10, function() RefreshView(view) end)
        end
    end
    view.status:SetText(status)
    ShowPage(view, reset and 1 or view.page)
end

local function Attach(panel, applicants)
    if not panel or not panel.ScrollBox or views[panel] then return end
    local view = { panel = panel, applicants = applicants, page = 1 }
    views[panel] = view
    panel:HookScript("OnShow", function() RefreshView(view, true) end)
    panel:HookScript("OnHide", function()
        Stop(view)
        if view.cover then UpdateCover(view, Settings()) end
    end)
end

-- The native application EditBox disables SetText. Offer a separate,
-- selectable copy source, never write into or read the protected field.
local function Note(index)
    local cfg = Settings()
    local text = cfg and cfg["note" .. index]
    if type(text) == "string" and text ~= "" and #text <= 252 then return text end
end

local function RefreshNotes()
    if not notes then return end
    notes:Hide()
    notes.box:ClearFocus()
    notes.box:SetText("")
    if not notes:GetParent():IsVisible() or not Finder.Available() then return end
    local any = false
    for i, button in ipairs(notes.buttons) do
        button:SetEnabled(Note(i) ~= nil)
        if Note(i) then any = true end
    end
    if any then Chrome(notes); notes:Show() end
end

local function AttachNotes(dialog)
    if not dialog or notes then return end
    notes = CreateFrame("Frame", nil, dialog)
    notes:SetPoint("TOP", dialog, "BOTTOM", 0, -6)
    notes:SetSize(306, 74)
    notes:SetClampedToScreen(true)
    notes:EnableMouse(true)
    notes:Hide()
    Label(notes, 10, 12, 286, 10):SetText(ns.L["Choose a note, then copy and paste it above."])
    notes.box = Field(notes, 10, 36, 184, 63)
    notes.buttons = {}
    for i = 1, 3 do
        notes.buttons[i] = Button(notes, 199 + (i - 1) * 34, 36, 30, tostring(i), function()
            local value = Note(i)
            if value and Finder.Available() then
                notes.box:SetText(value)
                notes.box:SetFocus()
                notes.box:HighlightText()
            end
        end)
    end
    dialog:HookScript("OnShow", RefreshNotes)
    dialog:HookScript("OnHide", RefreshNotes)
end

local events = {
    "LFG_LIST_SEARCH_RESULTS_RECEIVED", "LFG_LIST_SEARCH_RESULT_UPDATED",
    "LFG_LIST_SEARCH_FAILED", "LFG_LIST_UPDATE_SEARCH_RESULTS",
    "LFG_LIST_APPLICATION_STATUS_UPDATED", "LFG_LIST_APPLICANT_LIST_UPDATED",
    "LFG_LIST_APPLICANT_UPDATED", "LFG_LIST_ACTIVE_ENTRY_UPDATE",
    "GROUP_ROSTER_UPDATE", "ADDON_RESTRICTION_STATE_CHANGED", "PLAYER_REGEN_DISABLED",
}

function Finder.Refresh()
    watcher:UnregisterAllEvents()
    if Settings() then
        watcher:RegisterEvent("PLAYER_REGEN_ENABLED")
        local list = _G.LFGListFrame
        if forever then
            Attach(_G.LFGBrowseFrame)
        elseif list then
            watcher:RegisterEvent("PARTY_LEADER_CHANGED")
            Attach(list.SearchPanel)
            Attach(list.ApplicationViewer, true)
            if not Finder.InCombat() then AttachNotes(_G.LFGListApplicationDialog) end
        end
        if not next(views) then watcher:RegisterEvent("ADDON_LOADED") end
        for _, event in ipairs(events) do watcher:RegisterEvent(event) end
    else
        Finder.combatStarted = nil
    end
    for _, view in pairs(views) do RefreshView(view, true) end
    RefreshNotes()
end

local queued
local function RefreshLists()
    queued = nil
    for panel, view in pairs(views) do
        if panel:IsVisible() then RefreshView(view) end
    end
    if notes and notes:IsShown() and not Finder.Available() then RefreshNotes() end
end

local function SyncAvailability()
    local available = Finder.Available()
    for panel, view in pairs(views) do
        if panel:IsVisible() and (not view.frame or view.frame:IsShown() ~= available) then
            RefreshView(view)
        end
    end
    -- Quick Join can open the dialog independently of either list.
    if notes and notes:GetParent():IsVisible() and notes:IsShown() ~= available then RefreshNotes() end
end

local function CheckRestrictions()
    Finder.chatPending = nil
    SyncAvailability()
end

watcher:SetScript("OnEvent", function(_, event, arg1, state)
    if event == "ADDON_LOADED" then
        if arg1 == "Blizzard_GroupFinder" or arg1 == "Blizzard_GroupFinder_VanillaStyle" then Finder.Refresh() end
    elseif event == "PLAYER_REGEN_ENABLED" or event == "PLAYER_REGEN_DISABLED" then
        -- Suspend on the event itself, even before lockdown is observable.
        Finder.combatStarted = event == "PLAYER_REGEN_DISABLED"
        Finder.Refresh()
    elseif event == "ADDON_RESTRICTION_STATE_CHANGED" then
        -- Activation is announced before the lockdown API reflects it.
        if Helpers.HasSecretValue(arg1, state) or not arg1
            or (arg1 == Enum.AddOnRestrictionType.Chat and state ~= Enum.AddOnRestrictionState.Inactive) then
            Finder.chatPending = true
            SyncAvailability()
        end
        C_Timer.After(0, CheckRestrictions)
    else
        local completed = event == "LFG_LIST_SEARCH_RESULTS_RECEIVED"
        local permissions = event == "PARTY_LEADER_CHANGED" or event == "GROUP_ROSTER_UPDATE"
        if queued and not completed and not permissions then return end
        for panel, view in pairs(views) do
            if panel:IsVisible() then
                -- Apply the reset to this search now. The timer may outlive the window.
                if completed and not view.applicants then
                    view.page, view.revealed = 1, false
                    if view.cover then UpdateCover(view, Settings()) end
                elseif permissions and view.applicants and (view.revealed or (view.rows and #view.rows > 0))
                    and not Finder.Empowered() then
                    -- Revoke access immediately even when a refresh is already pending.
                    Stop(view)
                    if view.cover then UpdateCover(view, Settings()) end
                end
                -- Let native lists settle and combine bursts of per-result updates.
                if not queued then
                    queued = true
                    C_Timer.After(0.1, RefreshLists)
                end
            end
        end
    end
end)

ns.Registry:Register("groupFinder", {
    refresh = Finder.Refresh, group = "qol", importCategories = { "qol", "skinning" },
})
ns.WhenLoggedIn(Finder.Refresh)
