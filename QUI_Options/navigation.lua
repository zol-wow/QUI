local _, ns = ...
local GUI = QUI.GUI
local UIKit = ns.UIKit

local groups = {
    { ns.L["Setup"], { "welcome", "global", "help" } },
    { ns.L["Frames & Bars"], { "unit_frames", "group_frames", "nameplates", "action_bars" } },
    { ns.L["Abilities & Auras"], { "cooldown_manager", "resource_bars", "auras" } },
    { ns.L["Interface"], { "appearance", "minimap", "infobar", "chat_tooltips", "bags", "alts" } },
    { ns.L["Gameplay & Utilities"], { "gameplay", "reminders", "qol" } },
}

local function Owner(body)
    local pageIndex
    while body do
        pageIndex = pageIndex or body._quiOptionsSubPageIndex
        if body._quiOptionsTile then return body._quiOptionsTile, pageIndex or 1 end
        body = body.GetParent and body:GetParent()
    end
end

local function Font(label, size)
    local path = GUI:GetFontPath()
    ns.Helpers.ApplyFontWithFallback(label, path, size, "")
    label:SetTextColor(unpack(GUI.Colors.text))
end

function GUI:IsOptionsMotionEnabled()
    local profile = QUI.QUICore and QUI.QUICore.db and QUI.QUICore.db.profile
        or QUI.db and QUI.db.profile
    return not (profile and profile.general and profile.general.optionsMotion == false)
end

function GUI:StopOptionsPageAnimation(page)
    if not page then return end
    if UIKit.CancelValueAnimation then UIKit.CancelValueAnimation(page, "options-page") end
    page:SetAlpha(1)
    local anchor = page._optionsEntranceAnchor
    if anchor then
        page:SetPoint("TOPLEFT", anchor.relativeTo, "TOPRIGHT", anchor.x, anchor.y)
        if UIKit.RefreshRoundedSurfaces then UIKit.RefreshRoundedSurfaces(page) end
    end
end

function GUI:AnimateOptionsPage(page)
    if not page then return end
    self:StopOptionsPageAnimation(page)
    local anchor = page._optionsEntranceAnchor
    if not anchor or not self:IsOptionsMotionEnabled() or not UIKit.AnimateValue then return end
    UIKit.AnimateValue(page, "options-page", {
        fromValue = 0, toValue = 1, duration = 0.13,
        onUpdate = function(owner, _, progress)
            local eased = 1 - (1 - progress) ^ 3
            owner:SetAlpha(0.25 + 0.75 * eased)
            owner:SetPoint("TOPLEFT", anchor.relativeTo, "TOPRIGHT", anchor.x, anchor.y - 3 * (1 - eased))
        end,
        onFinish = function(owner)
            if UIKit.RefreshRoundedSurfaces then UIKit.RefreshRoundedSurfaces(owner) end
        end,
    })
end

function GUI:RefreshOptionsMotion()
    local frame = self.MainFrame
    if not frame or self:IsOptionsMotionEnabled() then return end
    for _, tile in ipairs(frame._tiles or {}) do
        if tile._pageFrame then
            self:StopOptionsPageAnimation(tile._pageFrame)
        end
    end
    if frame._pageFlyout then
        self:StopOptionsPageAnimation(frame._pageFlyout)
    end
    local function RefreshToggles(parent)
        if parent.GetToggleProgress and parent.Refresh then parent.Refresh() end
        for _, child in ipairs({ parent:GetChildren() }) do RefreshToggles(child) end
    end
    RefreshToggles(frame)
end

function GUI:PushNavigationHistory(frame)
    local tile = frame._tiles and frame._tiles[frame._lastTileIndex or 0]
    if not tile then return end
    local pageIndex = tile._activeSubPageIndex or 1
    local descriptor = tile._surfacePagesByPage and tile._surfacePagesByPage[pageIndex]
    local box = frame._searchBox and frame._searchBox.editBox
    local entry = {
        tileIndex = tile.index, pageIndex = pageIndex,
        key = descriptor and descriptor.getActiveTab and descriptor.getActiveTab(),
        contextId = descriptor and descriptor.getActiveContext and descriptor.getActiveContext(),
        query = box and box:GetText() or "",
    }
    frame._navigationHistory = frame._navigationHistory or {}
    local history = frame._navigationHistory
    local previous = history[#history]
    if not previous or previous.tileIndex ~= entry.tileIndex or previous.pageIndex ~= entry.pageIndex
        or previous.key ~= entry.key or previous.contextId ~= entry.contextId or previous.query ~= entry.query then
        history[#history + 1] = entry
        if #history > 40 then table.remove(history, 1) end
    end
    if frame._navigationBack then frame._navigationBack:Enable() end
end

function GUI:NavigateOptionsBack(frame)
    local history = frame._navigationHistory or {}
    local entry = table.remove(history)
    if not entry then return end
    self:SelectFeatureTile(frame, entry.tileIndex, { subPageIndex = entry.pageIndex, noHistory = true })
    local tile = frame._tiles[entry.tileIndex]
    local descriptor = tile._surfacePagesByPage and tile._surfacePagesByPage[entry.pageIndex]
    if entry.key and descriptor and descriptor.selectTab then descriptor.selectTab(entry.key, entry.contextId) end
    if entry.query ~= "" and frame._searchBox and frame._searchBox.editBox then
        frame._searchBox.editBox:SetText(entry.query)
        frame._searchBox.onSearch(entry.query)
    end
    if frame._navigationBack then frame._navigationBack:SetEnabled(#history > 0) end
end

function GUI:CreateNavigationBackButton(frame, searchContainer)
    local button = self:CreateButton(frame, "<", 28, 28, function() GUI:NavigateOptionsBack(frame) end, "ghost", ns.L["Back"])
    button:SetPoint("RIGHT", searchContainer, "LEFT", -8, 0)
    button:Disable()
    frame._navigationBack = button
end

function GUI:RegisterTileSurfacePages(body, descriptor)
    local tile, pageIndex = Owner(body)
    if not tile then return false end
    tile._surfacePagesByPage = tile._surfacePagesByPage or {}
    tile._surfacePagesByPage[pageIndex] = descriptor
    descriptor.owner = body
    self:RefreshTileSurfacePages(body)
    return true
end

-- This catalog is generated offline alongside search data. Reading menu labels
-- must never instantiate an unselected settings page.
local function PageCatalog(tile, index)
    local config = tile.config.subPages and tile.config.subPages[index] or tile.config
    local registry = ns.Settings and ns.Settings.Registry
    local feature = not config.featureIds and registry and registry:GetFeature(config.featureId)
    local dynamicSections = feature and feature.getNavigationSections and feature.getNavigationSections()
    tile._navigationCatalog = tile._navigationCatalog or {}
    local cached = tile._navigationCatalog[index]
    if cached and not dynamicSections then return cached.sections, cached.tabs end
    local catalog = (ns.GetOptionsNavigationCatalog and ns.GetOptionsNavigationCatalog())
        or ns.QUI_OptionsNavigationCatalog or {}
    local sections, tabs, seen = dynamicSections or {}, {}, {}
    if config.featureIds then
        for _, item in ipairs(config.featureIds) do
            local id = type(item) == "table" and item.key or item
            if ns.Settings.Registry:GetFeature(id) then
                local explicitLabel = type(item) == "table" and item.label or nil
                sections[#sections + 1] = { id = id, label = ns.QUI_Options.ResolveFeatureStackLabel(id, explicitLabel) }
            end
        end
        tile._navigationCatalog[index] = { sections = sections, tabs = tabs }
        return sections, tabs
    end
    local ids = not dynamicSections and { config.featureId } or {}
    for _, id in ipairs(ids) do
        local entry = catalog[id]
        if entry then
            for _, section in ipairs(entry.sections or {}) do
                local label = ns.L[section.label] or section.label
                if not seen[label] then
                    seen[label] = true
                    sections[#sections + 1] = { id = ns.L[section.id] or section.id, label = label }
                end
            end
            if #tabs == 0 then tabs = entry.tabs or {} end
        end
    end
    if config.searchSections then
        local allowed, filtered = {}, {}
        for _, label in ipairs(config.searchSections) do allowed[label] = true end
        for _, section in ipairs(sections) do
            if allowed[section.label] then filtered[#filtered + 1] = section end
        end
        sections = filtered
    end
    if not dynamicSections then tile._navigationCatalog[index] = { sections = sections, tabs = tabs } end
    return sections, tabs
end

-- Wait for real, stable bounds after a page is shown. The driver exists only
-- during a pending jump and stops on completion, cancellation, or timeout.
function GUI:RunWhenSettingsLayoutReady(owner, target, callback, isCurrent, onFinished, resolveTarget)
    if not owner or not target then
        if onFinished then onFinished() end
        return
    end
    local driver = owner._quiLayoutReadyDriver
    if not driver then
        driver = CreateFrame("Frame", nil, owner)
        owner._quiLayoutReadyDriver = driver
        driver:SetScript("OnHide", function(self)
            self:SetScript("OnUpdate", nil)
            local cleanup = self._quiLayoutReadyCleanup
            self._quiLayoutReadyCleanup = nil
            if cleanup then cleanup() end
        end)
    end
    local previousCleanup = driver._quiLayoutReadyCleanup
    driver._quiLayoutReadyCleanup = onFinished
    if previousCleanup then previousCleanup() end
    local function Finish(complete)
        local cleanup = driver._quiLayoutReadyCleanup
        driver._quiLayoutReadyCleanup = nil
        driver:SetScript("OnUpdate", nil)
        driver:Hide()
        if complete then callback() end
        if cleanup then cleanup() end
    end
    local previous, stable, elapsed = nil, 0, 0
    driver:SetScript("OnUpdate", function(self, delta)
        elapsed = elapsed + delta
        if elapsed > 2 or (isCurrent and not isCurrent()) then
            Finish(false); return
        end
        local currentTarget = target
        if resolveTarget then currentTarget = resolveTarget() end
        if currentTarget and not currentTarget:IsShown() then Finish(false); return end
        if not currentTarget then
            if not resolveTarget then Finish(false) end
            previous, stable = nil, 0
            return
        end
        local scroll = owner._scrollFrame
        local body = owner._contentBody
        local top, targetTop = body and body:GetTop(), currentTarget:GetTop()
        local width, height = owner:GetWidth(), owner:GetHeight()
        local range = scroll and scroll:GetVerticalScrollRange()
        local bounds = top and targetTop and width > 0 and height > 0
            and table.concat({ top, targetTop, width, height, body:GetHeight(), range or 0 }, ":")
        if bounds and bounds == previous then stable = stable + 1 else stable = 0 end
        previous = bounds
        if stable >= 2 then
            Finish(true)
        end
    end)
    driver:Show()
end

local function NavigationPage(tile, index, key, contextId)
    if key then
        local descriptor = tile._surfacePagesByPage and tile._surfacePagesByPage[index]
        return descriptor and descriptor.getPage and descriptor.getPage(key, contextId)
    end
    return tile._subPageBodies and tile._subPageBodies[index]
end

function GUI:InitializeNavigationSections(body)
    body._sections = {}
    function body:RegisterSection(id, label, frame)
        if type(id) ~= "string" or id == "" or not frame then return end
        local entry = { id = id, label = label or id, frame = frame }
        local replace
        for index, section in ipairs(self._sections) do
            if section.id == id then replace = index; break end
        end
        self._sections[replace or #self._sections + 1] = entry
        if not self._navigationRefreshPending then
            self._navigationRefreshPending = true
            C_Timer.After(0, function()
                self._navigationRefreshPending = nil
                GUI:RefreshTileSurfacePages(self)
            end)
        end
    end
end

local function VisibleNavigationSections(body)
    local visible, order, tops = {}, {}, {}
    local positioned = true
    for index, section in ipairs(body and body._sections or {}) do
        if section.frame and section.frame:IsShown() then
            visible[#visible + 1] = section
            order[section] = index
            tops[section] = section.frame:GetTop()
            if not tops[section] then positioned = false end
        end
    end
    if positioned then
        table.sort(visible, function(a, b)
            if tops[a] ~= tops[b] then return tops[a] > tops[b] end
            return order[a] < order[b]
        end)
    end
    return visible
end

-- Providers can identify the entity whose controls are currently mounted.
-- This is presentation context; routes continue using stable page/tab keys.
local function NavigationContextLabel(tile, pageIndex)
    local descriptor = tile._surfacePagesByPage and tile._surfacePagesByPage[pageIndex]
    local config = tile.config.subPages and tile.config.subPages[pageIndex] or tile.config
    local registry = ns.Settings and ns.Settings.Registry
    local feature = config and registry and registry:GetFeature(config.featureId)
    local getter = descriptor and descriptor.getContextLabel or feature and feature.getNavigationContextLabel
    local label = getter and getter()
    return type(label) == "string" and label ~= "" and label or nil
end

function GUI:GetTileNavigationPages(tile)
    local result = {}
    local activePage = tile._activeSubPageIndex or 1
    local function Finish()
        local pending = tile._pendingNavigationSection
        if pending and (not pending.isCurrent or pending.isCurrent()) then
            local target = pending.page
            for _, page in ipairs(result) do
                page.active = page.pageIndex == target.pageIndex and page.key == target.key and page.contextId == target.contextId
                    and ((target.sectionId and page.sectionId == target.sectionId)
                        or (not target.sectionId and page.section == target.section))
            end
        end
        return result
    end
    local function Sections(index, group, key, catalogSections, disabled, parentGroup, contextId)
        local first = #result
        local page = NavigationPage(tile, index, key, contextId)
        local body = page and page._contentBody
        local selected
        local scroll = page and page._scrollFrame
        local viewportTop = scroll and scroll:GetTop()
        local scrollRange = scroll and scroll:GetVerticalScrollRange() or 0
        local progress = scrollRange > 0 and math.min(1, math.max(0, scroll:GetVerticalScroll() / scrollRange)) or 0
        local position = viewportTop and viewportTop - (scroll and scroll:GetHeight() or 0) * progress
        if scroll and not scroll._quiNavigationSectionHook then
            scroll._quiNavigationSectionHook = true
            scroll:HookScript("OnVerticalScroll", function() GUI:RefreshNavigationSectionHighlight(tile) end)
        end
        for _, section in ipairs(VisibleNavigationSections(body)) do
            result[#result + 1] = {
                label = section.label or section.id, group = group, parentGroup = parentGroup, pageIndex = index, key = key, contextId = contextId,
                section = section.frame, sectionId = section.id, disabled = disabled,
            }
            local top = section.frame:GetTop()
            if not selected or (position and top and top >= position - 8) then selected = #result end
        end
        if not body then
            catalogSections = catalogSections or PageCatalog(tile, index)
            for _, section in ipairs(catalogSections) do
                result[#result + 1] = {
                    label = ns.L[section.label] or section.label, group = group, parentGroup = parentGroup, pageIndex = index, key = key, contextId = contextId,
                    sectionId = ns.L[section.id] or section.id, disabled = disabled,
                }
            end
        end
        local config = tile.config.subPages and tile.config.subPages[index] or tile.config
        local minimum = config.sectionNav == true and 2 or 3
        if #result - first < minimum then
            for row = #result, first + 1, -1 do result[row] = nil end
            return false
        end
        local descriptor = tile._surfacePagesByPage and tile._surfacePagesByPage[index]
        if selected then
            result[selected].active = tile._isActive and index == activePage
                and (not key or (descriptor and descriptor.getActiveTab() == key))
                and (not contextId or (descriptor and descriptor.getActiveContext and descriptor.getActiveContext() == contextId))
        end
        return #result > first
    end
    local function SurfacePages(index, prefix)
        local descriptor = tile._surfacePagesByPage and tile._surfacePagesByPage[index]
        local _, catalogTabs = PageCatalog(tile, index)
        local config = tile.config.subPages and tile.config.subPages[index] or tile.config
        local registry = ns.Settings and ns.Settings.Registry
        local feature = registry and registry:GetFeature(config.featureId)
        local context = feature and feature.getNavigationContext and feature.getNavigationContext() or {}
        local activeKey = descriptor and descriptor.getActiveTab and descriptor.getActiveTab()
        local tabs = descriptor and descriptor.getTabs and descriptor.getTabs()
            or (feature and feature.getNavigationTabs and feature.getNavigationTabs()) or catalogTabs
        local contextsGetter = descriptor and descriptor.getNavigationContexts or feature and feature.getNavigationContexts
        local rootGetter = descriptor and descriptor.getNavigationRoot or feature and feature.getNavigationRoot
        local labelGetter = descriptor and descriptor.getNavigationLabel or feature and feature.getNavigationLabel
        local contexts = contextsGetter and contextsGetter()
        if contexts then prefix = labelGetter and labelGetter() or prefix end
        local function EmitTabs(contextInfo)
            local contextId = contextInfo and contextInfo.id
            local currentContext = not contextInfo or (descriptor and descriptor.getActiveContext and descriptor.getActiveContext() == contextId)
            for _, tab in ipairs(contextInfo and contextInfo.tabs or tabs) do
                local first = #result
                local label = ns.L[tab.label or tab.key] or tab.label or tab.key
                local sections = tab.sections or {}
                for _, catalogTab in ipairs(catalogTabs) do
                    if catalogTab.key == tab.key then sections = catalogTab.sections or sections; break end
                end
                local available, sectionOrder, sourceOrder = {}, {}, {}
                for sectionIndex, section in ipairs(sections) do
                    local matches = not section.contexts
                    local order = sectionIndex
                    for _, variant in ipairs(section.contexts or {}) do
                        local same = true
                        for key, value in pairs(variant) do
                            if key ~= "order" and context[key] ~= value then same = false; break end
                        end
                        if same then matches = true; order = variant.order or order; break end
                    end
                    if matches and (not tab.isSectionAvailable or tab.isSectionAvailable(ns.L[section.id] or section.id)) then
                        available[#available + 1] = section
                        sectionOrder[section], sourceOrder[section] = order, sectionIndex
                    end
                end
                table.sort(available, function(a, b)
                    if sectionOrder[a] == sectionOrder[b] then return sourceOrder[a] < sourceOrder[b] end
                    return sectionOrder[a] < sectionOrder[b]
                end)
                local disabled = tab.disabled == true or tab.enabled == false
                if not Sections(index, label, tab.key, available, disabled, prefix or nil, contextId) then
                    result[#result + 1] = {
                        label = label, group = prefix or nil, key = tab.key, pageIndex = index, contextId = contextId,
                        descriptor = descriptor,
                        active = tile._isActive and index == activePage and tab.key == activeKey and currentContext,
                        disabled = disabled,
                    }
                end
                if contextInfo then
                    for row = first + 1, #result do
                        local item = result[row]
                        item.navigationGroups = {
                            { id = "", label = prefix },
                            { id = "context:" .. tostring(contextId), label = contextInfo.label,
                                key = contextInfo.defaultTab or contextInfo.tabs[1].key, contextId = contextId },
                        }
                        if item.sectionId then
                            item.navigationGroups[3] = { id = "context:" .. tostring(contextId) .. ":" .. tab.key,
                                label = label, key = tab.key, contextId = contextId }
                        end
                    end
                end
            end
        end
        if contexts then
            local root = rootGetter and rootGetter()
            if root then
                result[#result + 1] = { label = root.label, key = root.key, pageIndex = index,
                    navigationGroups = { { id = "", label = prefix } },
                    active = tile._isActive and index == activePage and activeKey == root.key }
            end
            for _, contextInfo in ipairs(contexts) do EmitTabs(contextInfo) end
            return root ~= nil or #contexts > 0
        end
        EmitTabs()
        return #tabs > 0
    end
    local subPages = tile.config.subPages
    if subPages and #subPages > 0 then
        if #subPages == 1 then
            if not SurfacePages(1, false) and subPages[1].sectionNav ~= false then Sections(1) end
            if #result > 0 then return Finish() end
        end
        for index, subPage in ipairs(subPages) do
            if not SurfacePages(index, subPage.name)
                and not (subPage.sectionNav ~= false and Sections(index, subPage.name)) then
                result[#result + 1] = {
                    label = subPage.name, pageIndex = index,
                    active = tile._isActive and index == activePage,
                }
            end
        end
    else
        if not SurfacePages(1, false) and tile.config.sectionNav ~= false then Sections(1) end
    end
    return Finish()
end

function GUI:RefreshTileSurfacePages(body)
    local tile = Owner(body)
    if tile then self:UpdateTileNavigationTitle(tile) end
end

function GUI:UpdateTileNavigationTitle(tile)
    if not tile or not tile._title then return end
    local pageIndex = tile._activeSubPageIndex or 1
    local page = tile.config.subPages and tile.config.subPages[pageIndex]
    local title = page and page.name or tile.config.name
    local descriptor = tile._surfacePagesByPage and tile._surfacePagesByPage[pageIndex]
    if descriptor and descriptor.getTabs then
        local active = descriptor.getActiveTab and descriptor.getActiveTab()
        if active == descriptor.rootKey and descriptor.rootLabel then title = descriptor.rootLabel end
        for _, tab in ipairs(descriptor.getTabs() or {}) do
            if tab.key == active then
                title = tab.label or tab.key
                break
            end
        end
    end
    local contextLabel = NavigationContextLabel(tile, pageIndex)
    if contextLabel then title = contextLabel .. " > " .. title end
    tile._title:SetText(title)
    if tile._navArrow then tile._navArrow:SetShown(#self:GetTileNavigationPages(tile) > 1) end
    if tile._isActive then
        self:RefreshNavigationDock(self.MainFrame)
        self:RememberNavigationDestination(self.MainFrame, tile, descriptor)
    end
end

local function SaveNavigationScroll(panel)
    if not panel or not panel._tile then return end
    local tile = panel._tile
    tile._navigationScroll = tile._navigationScroll or {}
    tile._navigationScroll[panel._docked and "dock" or "flyout"] = panel._scroll:GetVerticalScroll()
end

local function SetNavigationScroll(panel, offset)
    local scroll = panel._scroll
    offset = math.max(0, math.min(offset, panel._inner:GetHeight() - scroll:GetHeight()))
    local controller = UIKit.GetSmoothScroll and UIKit.GetSmoothScroll(scroll)
    if controller then controller:ScrollTo(offset, true) else scroll:SetVerticalScroll(offset) end
end

local function NavigationRows(tile, pages, revealActive)
    local pageIndex = tile._activeSubPageIndex or 1
    local descriptor = tile._surfacePagesByPage and tile._surfacePagesByPage[pageIndex]
    local key = descriptor and descriptor.getActiveTab and descriptor.getActiveTab()
    local contextId = descriptor and descriptor.getActiveContext and descriptor.getActiveContext()
    local destination = pageIndex .. ":" .. (key or "") .. (contextId and ":context:" .. tostring(contextId) or "")
    local selected
    for _, page in ipairs(pages) do
        if page.pageIndex == pageIndex and (not key or page.key == key) and page.contextId == contextId then
            selected = selected or page
            if page.active then selected = page; break end
        end
    end
    local roots, groups = {}, {}
    local function Group(page, label, surfaceKey, parent, explicitId, groupContext)
        local id = page.pageIndex .. ":" .. (explicitId or surfaceKey or "")
        local header = groups[id]
        if not header then
            header = {
                _group = true, _groupId = id, label = label,
                pageIndex = page.pageIndex, key = surfaceKey, contextId = groupContext,
                _parentGroupId = parent and parent._groupId,
                _children = {}, active = false, disabled = true,
            }
            groups[id] = header
            local children = parent and parent._children or roots
            children[#children + 1] = header
        end
        header.active = header.active or page.active
        header.disabled = header.disabled and page.disabled == true
        return header
    end
    for _, page in ipairs(pages) do
        local parent
        if page.navigationGroups then
            for _, group in ipairs(page.navigationGroups) do
                parent = Group(page, group.label, group.key, parent, group.id, group.contextId)
            end
        else
            if page.parentGroup then parent = Group(page, page.parentGroup) end
            if page.group then parent = Group(page, page.group, page.sectionId and page.key or nil, parent) end
        end
        page._parentGroupId = parent and parent._groupId
        local children = parent and parent._children or roots
        children[#children + 1] = page
    end
    if descriptor and descriptor.rootKey and descriptor.rootKey == key then
        selected = groups[pageIndex .. ":"] or selected
        if selected then selected.active = tile._isActive end
    end
    local destinationChanged = tile._navigationDestination ~= destination
    if not tile._navigationExpanded or destinationChanged or revealActive then
        tile._navigationExpanded = {}
        local group = selected and (selected._groupId or selected._parentGroupId)
        while group do
            tile._navigationExpanded[group] = true
            group = groups[group]._parentGroupId
        end
    end
    tile._navigationDestination = destination
    local rows = {}
    local function Append(children, depth)
        for _, row in ipairs(children) do
            row._depth = depth
            rows[#rows + 1] = row
            if row._group and tile._navigationExpanded[row._groupId] then Append(row._children, depth + 1) end
        end
    end
    Append(roots, 0)
    return rows, destinationChanged
end

function GUI:CloseNavigationFlyout(frame)
    frame._navHoverToken = (frame._navHoverToken or 0) + 1
    frame._navHoverTile = nil
    local flyout = frame._pageFlyout
    if not flyout then return end
    SaveNavigationScroll(flyout)
    flyout:Hide()
    flyout._tile = nil
    flyout._pinned = false
    flyout._keyboard = false
end

local function RevealNavigationRow(panel, index)
    local button = panel._buttons[index]
    if not button or not button:IsShown() then return end
    local top = button._navTop or (index - 1) * 26
    local scroll = panel._scroll
    local offset = scroll:GetVerticalScroll()
    local view = scroll:GetHeight()
    if view <= 0 then return end
    local target
    if top < offset then target = top
    elseif top + button:GetHeight() > offset + view then target = top + button:GetHeight() - view end
    if target then
        local controller = UIKit.GetSmoothScroll and UIKit.GetSmoothScroll(scroll)
        if controller then controller:ScrollTo(target, true) else scroll:SetVerticalScroll(target) end
    end
end

local function Highlight(flyout, index)
    flyout._keyboardIndex = index
    for i, button in ipairs(flyout._buttons) do
        if button:IsShown() then
            button._wash:SetShown((flyout._keyboard and i == index) or button._hovered or button._page.active)
            button._label:SetTextColor(unpack(button._page._group and button._page.active and GUI.Colors.accent or GUI.Colors.text))
        end
    end
    if flyout._keyboard then RevealNavigationRow(flyout, index) end
end

function GUI:RefreshNavigationSectionHighlight(tile, revealActive)
    local frame = self.MainFrame
    if not frame then return end
    if revealActive and frame._pageDock and frame._pageDock._tile == tile then
        self:RefreshNavigationDock(frame, true)
    end
    local current = self:GetTileNavigationPages(tile)
    local pageIndex = tile._activeSubPageIndex or 1
    local descriptor = tile._surfacePagesByPage and tile._surfacePagesByPage[pageIndex]
    local rootActive = tile._isActive and descriptor and descriptor.rootKey
        and descriptor.getActiveTab and descriptor.getActiveTab() == descriptor.rootKey
    for _, panel in pairs({ frame._pageDock, frame._pageFlyout }) do
        if panel._tile == tile and panel:IsShown() then
            local activeIndex
            for i, button in ipairs(panel._buttons) do
                if button:IsShown() then
                    local row = button._page
                    row.active = rootActive and row._group and not row.key and row.pageIndex == pageIndex or false
                    for _, page in ipairs(current) do
                        local matches
                        if row._group and page.navigationGroups then
                            for _, group in ipairs(page.navigationGroups) do
                                if row._groupId == page.pageIndex .. ":" .. group.id then matches = true; break end
                            end
                        else
                            matches = row._group and row.pageIndex == page.pageIndex and (not row.key or row.key == page.key)
                                or (not row._group and row.pageIndex == page.pageIndex and row.key == page.key
                                    and row.contextId == page.contextId and row.sectionId == page.sectionId and row.section == page.section)
                        end
                        if matches and page.active then row.active = true; break end
                    end
                    if row.active then activeIndex = i end
                end
            end
            Highlight(panel, panel._keyboardIndex or 1)
            if revealActive and activeIndex then RevealNavigationRow(panel, activeIndex) end
        end
    end
end

-- Sidebar and search share the mounted section owner, readiness, and jump.
function GUI:ScrollToTileNavigationSection(tile, page)
    local descriptor = tile._surfacePagesByPage and tile._surfacePagesByPage[page.pageIndex]
    local owner = NavigationPage(tile, page.pageIndex, page.key, page.contextId)
    local body = owner and owner._contentBody
    local function ResolveTarget()
        if not page.sectionId then return page.section end
        for _, section in ipairs(body and body._sections or {}) do
            if section.id == page.sectionId then return section.frame end
        end
    end
    local function RevealTarget()
        local target = ResolveTarget()
        -- Providers can replace their headings during initial width recovery.
        -- Resolve and reveal the current heading while the destination settles.
        local ancestor = target
        while ancestor and ancestor ~= owner do
            if ancestor.SetExpanded and ancestor._expanded == false then ancestor:SetExpanded(true) end
            ancestor = ancestor.GetParent and ancestor:GetParent()
        end
        return target
    end
    local target = RevealTarget()
    if not owner or not target then return false end
    tile._sectionNavigationToken = (tile._sectionNavigationToken or 0) + 1
    local requestToken = tile._sectionNavigationToken
    local pending = { page = page }
    tile._pendingNavigationSection = pending
    local function IsCurrent()
        return tile._sectionNavigationToken == requestToken and tile._isActive
            and (tile._activeSubPageIndex or 1) == page.pageIndex
            and (not page.key or (descriptor and descriptor.getActiveTab() == page.key))
            and NavigationPage(tile, page.pageIndex, page.key, page.contextId) == owner
            and owner._contentBody == body
    end
    pending.isCurrent = IsCurrent
    local function ClearPending()
        if tile._pendingNavigationSection == pending then
            tile._pendingNavigationSection = nil
            GUI:RefreshNavigationSectionHighlight(tile)
        end
    end
    local function Jump()
        if not IsCurrent() then ClearPending(); return end
        local owner = NavigationPage(tile, page.pageIndex, page.key, page.contextId)
        local scroll = owner and owner._scrollFrame
        local sections = VisibleNavigationSections(owner and owner._contentBody)
        local visible = {}
        local selected
        for _, section in ipairs(sections) do
            visible[#visible + 1] = section.frame
            if section.frame == page.section or (page.sectionId and section.id == page.sectionId) then selected = #visible end
        end
        local body = scroll and scroll:GetScrollChild()
        local top = body and body:GetTop()
        local sectionTop = selected and visible[selected]:GetTop()
        if top and sectionTop then
            local range = scroll:GetVerticalScrollRange()
            local extent = range + scroll:GetHeight()
            local nextTop = visible[selected + 1] and visible[selected + 1]:GetTop()
            local position = math.max(0, top - sectionTop)
            local offset = math.min(range, position)
            if nextTop and extent > 0 then
                -- Stay inside this section, beyond the highlight's 8px
                -- tolerance even when native fractional bounds settle later.
                local endOffset = math.max(0, top - nextTop - 16) * range / extent
                offset = math.min(offset, endOffset)
            end
            if selected == 1 and (not page.key or owner._contentBody == body) then offset = 0 end
            offset = math.min(range, math.max(0, offset))
            local controller = UIKit.GetSmoothScroll and UIKit.GetSmoothScroll(scroll)
            if controller then controller:ScrollTo(offset, true) else scroll:SetVerticalScroll(offset) end
        end
        ClearPending()
    end
    GUI:RunWhenSettingsLayoutReady(owner, target, Jump, IsCurrent, ClearPending, RevealTarget)
    return true
end

local function SelectPage(frame, tile, page)
    if page.disabled then return end
    tile._navigationDestination = nil
    tile._sectionNavigationToken = (tile._sectionNavigationToken or 0) + 1
    -- Keep the clicked section highlighted while its destination page mounts.
    local pending = (page.section or page.sectionId) and { page = page } or nil
    tile._pendingNavigationSection = pending
    GUI:CloseNavigationFlyout(frame)
    GUI:SelectFeatureTile(frame, tile.index, { subPageIndex = page.pageIndex })
    local descriptor = tile._surfacePagesByPage and tile._surfacePagesByPage[page.pageIndex]
    if page.key and descriptor and descriptor.selectTab then
        descriptor.selectTab(page.key, page.contextId)
    elseif not page.key and descriptor and descriptor.selectRoot then
        descriptor.selectRoot()
    end
    if pending and not GUI:ScrollToTileNavigationSection(tile, page)
        and tile._pendingNavigationSection == pending then
        tile._pendingNavigationSection = nil
        GUI:RefreshNavigationSectionHighlight(tile)
    end
    GUI:UpdateTileNavigationTitle(tile)
    GUI:AnimateOptionsPage(tile._pageFrame)
end

local function CreateFlyout(frame, docked)
    local C = GUI.Colors
    local flyout = CreateFrame("Frame", nil, frame, "BackdropTemplate")
    flyout._docked = docked
    flyout:SetFrameLevel(frame:GetFrameLevel() + 70)
    flyout:SetWidth(270)
    flyout:EnableMouse(true)
    if UIKit.CreateRoundedSurface then
        UIKit.CreateRoundedSurface(flyout, {
            radius = 8, bgColor = C.bgElevated or C.bgLight,
            borderColor = { 0.40, 0.52, 0.50, 0.45 },
        })
    else
        UIKit.CreateBackground(flyout, C.bgLight[1], C.bgLight[2], C.bgLight[3], 1)
        UIKit.CreateBorderLines(flyout)
        UIKit.UpdateBorderLines(flyout, 1, C.borderStrong[1], C.borderStrong[2], C.borderStrong[3], 1)
    end
    flyout._title = flyout:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    Font(flyout._title, 15)
    flyout._title:SetPoint("TOPLEFT", 13, -12)
    flyout._title:SetPoint("RIGHT", -30, 0)
    flyout._title:SetJustifyH("LEFT")
    flyout._hint = flyout:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    Font(flyout._hint, 10)
    flyout._hint:SetTextColor(unpack(C.textDim))
    flyout._hint:SetPoint("TOPLEFT", 13, -33)
    flyout._hint:SetPoint("RIGHT", -10, 0)
    flyout._hint:SetJustifyH("LEFT")
    UIKit.CreateCloseButton(flyout, {
        size = 18, point = "TOPRIGHT", relativeTo = flyout, x = -6, y = -6,
        onClick = function()
            if docked then GUI:SetNavigationDocked(frame, false) else GUI:CloseNavigationFlyout(frame) end
        end,
    })
    local scroll = CreateFrame("ScrollFrame", nil, flyout)
    -- Follow the resolved panel bounds. Sampling contentArea height while
    -- resize callbacks rebuild its anchors can freeze this viewport at 1.
    scroll:SetPoint("TOPLEFT", 6, -56)
    scroll:SetPoint("BOTTOMRIGHT", -12, 7)
    local inner = CreateFrame("Frame", nil, scroll)
    inner:SetWidth(250)
    inner:SetHeight(1)
    scroll:SetScrollChild(inner)
    flyout._scroll, flyout._inner = scroll, inner
    flyout._buttons = {}
    local function Range()
        local overflow = inner:GetHeight() - scroll:GetHeight()
        return overflow > 0.5 and overflow or 0
    end
    scroll:SetScript("OnSizeChanged", function(_, width) inner:SetWidth(math.max(1, width)) end)
    flyout._scrollbar = UIKit.CreateScrollBar(scroll, { parent = flyout, anchor = scroll, offsetX = -1, width = 4, getRange = Range })
    UIKit.AttachSmoothScroll(scroll, { step = 60, getRange = Range })
    if not docked then
    flyout:SetScript("OnUpdate", function(self, elapsed)
        local over = self:IsMouseOver() or (self._tile and self._tile:IsMouseOver())
            or (frame._navHoverTile and frame._navHoverTile:IsMouseOver())
        local dragging = self._scrollbar and self._scrollbar:IsDragging()
        if self._pinned or self._keyboard or over or dragging then self._away = 0; return end
        self._away = (self._away or 0) + elapsed
        if self._away >= 0.3 then GUI:CloseNavigationFlyout(frame) end
    end)
    flyout:RegisterEvent("GLOBAL_MOUSE_DOWN")
    flyout:SetScript("OnHide", function(self) GUI:StopOptionsPageAnimation(self) end)
    flyout:SetScript("OnEvent", function(self)
        if self:IsShown() and not self:IsMouseOver() and not (self._tile and self._tile:IsMouseOver()) then
            GUI:CloseNavigationFlyout(frame)
        end
    end)
    end
    flyout:Hide()
    if docked then frame._pageDock = flyout else frame._pageFlyout = flyout end
    return flyout
end

local function LayoutFlyout(frame, flyout, tile)
    local width = math.min(280, math.max(180, frame:GetWidth() - frame.sidebar:GetWidth() - 40))
    flyout:SetWidth(width)
    flyout._inner:SetWidth(width - 18)
    flyout._inner:SetHeight(math.max(1, flyout._contentHeight))
    local height = math.min(63 + flyout._contentHeight, math.max(100, frame:GetHeight() - 65))
    flyout:SetHeight(height)
    local top = math.max(42, math.min((frame:GetTop() or 0) - (tile:GetTop() or 0), frame:GetHeight() - height - 10))
    flyout:ClearAllPoints()
    local y = (frame:GetTop() or 0) - (frame.sidebar:GetTop() or 0) - top
    flyout._optionsEntranceAnchor = { relativeTo = frame.sidebar, x = 0, y = y }
    flyout:SetPoint("TOPLEFT", frame.sidebar, "TOPRIGHT", 0, y)
    if UIKit and UIKit.ScheduleRefreshRoundedSurfaces then
        UIKit.ScheduleRefreshRoundedSurfaces(flyout)
    end
end

local function SameNavigationRow(a, b)
    return a and a.pageIndex == b.pageIndex and a.key == b.key and a.contextId == b.contextId
        and a.sectionId == b.sectionId and a.section == b.section
        and a._groupId == b._groupId
end

local function RenderPages(frame, flyout, tile, pages, revealActive, restoreModuleScroll)
    local changed = flyout._tile ~= tile
    if changed then SaveNavigationScroll(flyout) end
    local saved = tile._navigationScroll and tile._navigationScroll[flyout._docked and "dock" or "flyout"]
    local scrollOffset = changed and (saved or 0) or flyout._scroll:GetVerticalScroll()
    flyout._tile, flyout._pages = tile, pages
    local rows, destinationChanged = NavigationRows(tile, pages, revealActive and not (changed and restoreModuleScroll))
    flyout._rows = rows
    local activeIndex, offset, previous = 1, 0, nil
    for index, page in ipairs(rows) do
        if previous and previous._parentGroupId and not previous._group and previous._parentGroupId ~= page._parentGroupId
            and previous._parentGroupId ~= page._groupId then offset = offset + 6 end
        local button = flyout._buttons[index]
        -- Hiding a pressed native button cancels its pending click. Keep the
        -- same destination mounted across layout/section refreshes, but cancel
        -- input when a pooled button is assigned a different destination.
        if button and (changed or not SameNavigationRow(button._page, page)) then button:Hide() end
        if not button then
            button = CreateFrame("Button", nil, flyout._inner)
            button:SetHeight(26)
            button._wash = button:CreateTexture(nil, "BACKGROUND")
            button._wash:SetAllPoints()
            button._wash:SetColorTexture(GUI.Colors.accent[1], GUI.Colors.accent[2], GUI.Colors.accent[3], 0.13)
            button._label = button:CreateFontString(nil, "OVERLAY", "GameFontNormal")
            Font(button._label, 12)
            button._label:SetJustifyH("LEFT")
            button._label:SetWordWrap(false)
            button:SetScript("OnEnter", function(self) self._hovered = true; Highlight(flyout, self._index) end)
            button:SetScript("OnLeave", function(self) self._hovered = nil; Highlight(flyout, flyout._keyboardIndex or 1) end)
            button:SetScript("OnClick", function(self) SelectPage(frame, flyout._tile, self._page) end)
            local chevron = CreateFrame("Button", nil, button)
            chevron:SetWidth(24)
            chevron:SetPoint("TOPRIGHT")
            chevron:SetPoint("BOTTOMRIGHT")
            chevron._label = chevron:CreateFontString(nil, "OVERLAY", "GameFontNormal")
            Font(chevron._label, 12)
            chevron._label:SetPoint("CENTER")
            chevron:SetScript("OnEnter", function() button._hovered = true; Highlight(flyout, button._index) end)
            chevron:SetScript("OnLeave", function() button._hovered = nil; Highlight(flyout, flyout._keyboardIndex or 1) end)
            chevron:SetScript("OnClick", function()
                if button._page.disabled then return end
                local group = button._page._groupId
                local expanded = flyout._tile._navigationExpanded
                expanded[group] = not expanded[group]
                local keyboard = flyout._keyboard
                flyout._keyboard = false
                RenderPages(frame, flyout, flyout._tile, GUI:GetTileNavigationPages(flyout._tile))
                SetNavigationScroll(flyout, flyout._scroll:GetVerticalScroll())
                flyout._keyboard = keyboard
                for i, row in ipairs(flyout._rows) do
                    if row._groupId == group then Highlight(flyout, i); break end
                end
                if flyout._scrollbar and flyout._scrollbar.Update then flyout._scrollbar:Update() end
            end)
            button._chevron = chevron
            flyout._buttons[index] = button
        end
        button:ClearAllPoints()
        button:SetPoint("TOPLEFT", 0, -offset)
        button:SetPoint("RIGHT", 0, 0)
        button._navTop = offset
        offset = offset + 26
        button._index, button._page, button._hovered = index, page, nil
        button._label:ClearAllPoints()
        button._label:SetPoint("LEFT", 10 + page._depth * 12, 0)
        button._label:SetPoint("RIGHT", page._group and -26 or -8, 0)
        button._label:SetText(page.label)
        button:SetEnabled(not page.disabled)
        button._chevron:SetShown(page._group == true)
        button._chevron:SetEnabled(not page.disabled)
        button._chevron._label:SetText(page._group and tile._navigationExpanded[page._groupId] and "v" or ">")
        button:Show()
        if page.active then activeIndex = index end
        previous = page
    end
    for index = #rows + 1, #flyout._buttons do flyout._buttons[index]:Hide() end
    flyout._contentHeight = offset
    flyout._inner:SetHeight(math.max(1, offset))
    if not flyout._docked then LayoutFlyout(frame, flyout, tile) end
    if changed or destinationChanged or revealActive or scrollOffset > math.max(0, offset - flyout._scroll:GetHeight()) then
        SetNavigationScroll(flyout, scrollOffset)
    end
    Highlight(flyout, activeIndex)
    return activeIndex, changed and saved ~= nil and not destinationChanged and restoreModuleScroll, destinationChanged
end

function GUI:OpenNavigationFlyout(frame, tile, pinned, keyboard)
    if not frame:IsShown() then return false end
    local existing = frame._pageFlyout
    local keepOpen = pinned == true or (existing and existing:IsShown() and existing._pinned) or false
    if existing and existing:IsShown() and existing._tile == tile and not pinned then return true end
    if pinned or keyboard then
        local focused = GetCurrentKeyBoardFocus and GetCurrentKeyBoardFocus()
        if focused and focused.ClearFocus then focused:ClearFocus() end
    end
    local pages = self:GetTileNavigationPages(tile)
    if #pages <= 1 then self:CloseNavigationFlyout(frame); return false end
    frame._navHoverToken = (frame._navHoverToken or 0) + 1
    frame._navHoverTile = nil
    local flyout = existing or CreateFlyout(frame)
    flyout._pinned, flyout._keyboard = keepOpen, keyboard == true
    flyout._away = 0
    flyout._pages = pages
    flyout._title:SetText(tile.config.name)
    flyout._hint:SetText(ns.L["Choose a page · Click module to close"])
    local activeIndex = RenderPages(frame, flyout, tile, pages)
    flyout:Show()
    if flyout._scrollbar and flyout._scrollbar.Update then flyout._scrollbar:Update() end
    Highlight(flyout, activeIndex)
    self:AnimateOptionsPage(flyout)
    return true
end

local function NavigationProfile()
    local profile = QUI.QUICore and QUI.QUICore.db and QUI.QUICore.db.profile or QUI.db and QUI.db.profile
    return profile and profile.general
end

function GUI:SetNavigationDocked(frame, enabled)
    local general = NavigationProfile()
    if general then general.optionsNavigationDocked = enabled end
    self:CloseNavigationFlyout(frame)
    self:RefreshNavigationDock(frame)
end

function GUI:RefreshNavigationDock(frame, revealActive, restoreModuleScroll)
    if frame and frame._selectingFeatureTile then return end
    if not frame or not frame.contentArea or not frame.sidebar or frame._refreshingNavigationDock then return end
    frame._refreshingNavigationDock = true
    local general = NavigationProfile()
    local available = frame:GetWidth() - frame.sidebar:GetWidth() - 25
    local scale = frame.GetScale and frame:GetScale() or 1
    local fits = available >= 840 and (available - 196) * scale >= 720
    local enabled = fits and not (general and general.optionsNavigationDocked == false)
    local tile = frame._tiles and frame._tiles[frame._lastTileIndex or 0]
    local pages = tile and self:GetTileNavigationPages(tile) or {}
    local docked = enabled and #pages > 1
    if tile and not docked and revealActive and not restoreModuleScroll then tile._navigationDestination = nil end
    frame._navigationDocked = enabled
    if not frame._navigationModeButton and frame._searchBox then
        frame._navigationModeButton = self:CreateButton(frame, ns.L["Dock pages"], 132, 28, function()
            GUI:SetNavigationDocked(frame, not frame._navigationDocked)
        end, "ghost")
        local searchContainer = frame._searchBox:GetParent()
        searchContainer:SetPoint("TOPLEFT", frame.sidebar, "TOPRIGHT", 188, -7)
        frame._navigationModeButton:SetPoint("RIGHT", searchContainer, "LEFT", -8, 0)
        if frame._navigationBack then
            frame._navigationBack:ClearAllPoints()
            frame._navigationBack:SetPoint("RIGHT", frame._navigationModeButton, "LEFT", -8, 0)
        end
    end
    local button = frame._navigationModeButton
    if button then
        button:SetText(enabled and ns.L["Compact navigation"] or ns.L["Dock pages"])
        button:SetEnabled(fits)
    end
    if docked then
        local dock = frame._pageDock or CreateFlyout(frame, true)
        dock._pinned = true
        dock._title:SetText(tile.config.name)
        dock._hint:SetText(ns.L["Pages"])
        dock:ClearAllPoints()
        dock:SetPoint("TOPLEFT", frame.sidebar, "TOPRIGHT", 5, -44)
        dock:SetPoint("BOTTOMLEFT", frame.contentArea, "BOTTOMLEFT", -196, 0)
        dock:SetWidth(184)
        local activeIndex, restored, destinationChanged = RenderPages(frame, dock, tile, pages, revealActive, restoreModuleScroll)
        dock:Show()
        if (revealActive or destinationChanged) and not restored then RevealNavigationRow(dock, activeIndex) end
        if dock._scrollbar and dock._scrollbar.Update then dock._scrollbar:Update() end
    elseif frame._pageDock then
        SaveNavigationScroll(frame._pageDock)
        frame._pageDock:Hide()
        frame._pageDock._tile = nil
    end
    frame.contentArea:SetPoint("TOPLEFT", frame.sidebar, "TOPRIGHT", docked and 201 or 5, -44)
    frame._refreshingNavigationDock = nil
end

function GUI:AttachTileNavigation(frame, tile)
    local arrow = tile:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    Font(arrow, 14)
    arrow:SetText(">")
    arrow:SetPoint("RIGHT", tile, "RIGHT", -9, 0)
    arrow:SetTextColor(unpack(self.Colors.textDim))
    tile._navArrow = arrow
    if tile.moduleToggle then
        tile.moduleToggle:ClearAllPoints()
        tile.moduleToggle:SetPoint("RIGHT", arrow, "LEFT", -8, 1)
    end
    if tile.id == "welcome" then arrow:Hide() end
    tile.text:SetPoint("RIGHT", tile, "RIGHT", tile.moduleToggle and -55 or -23, 0)
    tile:HookScript("OnEnter", function()
        if frame._navigationDocked then return end
        frame._navHoverToken = (frame._navHoverToken or 0) + 1
        frame._navHoverTile = tile
        local token = frame._navHoverToken
        C_Timer.After(0.25, function()
            if token == frame._navHoverToken and frame._navHoverTile == tile then
                frame._navHoverTile = nil
                if tile:IsMouseOver() and frame:IsShown() then GUI:OpenNavigationFlyout(frame, tile) end
            end
        end)
    end)
    tile:HookScript("OnLeave", function()
        if frame._navHoverTile == tile then
            frame._navHoverToken = (frame._navHoverToken or 0) + 1
            frame._navHoverTile = nil
        end
    end)
    tile:SetScript("OnClick", function()
        if frame._navigationDocked then GUI:SelectFeatureTile(frame, tile.index); return end
        local flyout = frame._pageFlyout
        if flyout and flyout:IsShown() and flyout._tile == tile then
            GUI:CloseNavigationFlyout(frame)
        elseif not GUI:OpenNavigationFlyout(frame, tile, true) then
            GUI:SelectFeatureTile(frame, tile.index)
        end
    end)
end

function GUI:LayoutSidebarGroups(frame)
    local parent = frame._sidebarScrollChild
    if not parent then return end
    frame._sidebarGroups = frame._sidebarGroups or {}
    local byId = {}
    for _, tile in ipairs(frame._tiles) do byId[tile.id] = tile end
    local y = 5
    local assigned = {}
    for index, definition in ipairs(groups) do
        local label = frame._sidebarGroups[index]
        if not label then
            label = parent:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
            Font(label, 9)
            label:SetTextColor(unpack(self.Colors.sectionLabel))
            label:SetJustifyH("LEFT")
            frame._sidebarGroups[index] = label
        end
        label:SetText(definition[1])
        label:ClearAllPoints()
        label:SetPoint("TOPLEFT", parent, "TOPLEFT", 14, -y)
        label:SetPoint("RIGHT", parent, "RIGHT", -10, 0)
        y = y + 24
        for _, id in ipairs(definition[2]) do
            local tile = byId[id]
            if tile then
                tile:SetParent(parent)
                tile._sidebarBucket = "top"
                tile._sidebarTop = y
                tile:ClearAllPoints()
                tile:SetPoint("TOPLEFT", parent, "TOPLEFT", 6, -y)
                tile:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -6, -y)
                y = y + tile:GetHeight() + 2
                assigned[tile] = true
            end
        end
        y = y + 5
    end
    for _, tile in ipairs(frame._tiles) do
        if not assigned[tile] then
            tile:SetParent(parent)
            tile._sidebarBucket, tile._sidebarTop = "top", y
            tile:ClearAllPoints()
            tile:SetPoint("TOPLEFT", parent, "TOPLEFT", 6, -y)
            tile:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -6, -y)
            y = y + tile:GetHeight() + 2
        end
    end
    parent:SetHeight(y)
    frame._bottomTiles = {}
    frame._sidebarScroll:SetPoint("TOPLEFT", frame.sidebar, "TOPLEFT", 0, -4)
    self:UpdateSidebarScrollBounds(frame)
    if UIKit.RegisterScaleRefresh then
        UIKit.RegisterScaleRefresh(frame, "optionsNavigationDock", function() GUI:RefreshNavigationDock(frame) end)
    end
    frame:HookScript("OnHide", function() GUI:CloseNavigationFlyout(frame) end)
    frame:HookScript("OnSizeChanged", function() GUI:CloseNavigationFlyout(frame); GUI:RefreshNavigationDock(frame) end)
    frame._sidebarScroll:HookScript("OnVerticalScroll", function() GUI:CloseNavigationFlyout(frame) end)
end

function GUI:HandleNavigationKey(frame, key)
    local dock = frame._pageDock
    if dock and dock:IsShown() and key == "RIGHT" and not dock._keyboard then
        dock._keyboard = true
        Highlight(dock, dock._keyboardIndex or 1)
        return true
    end
    local flyout = dock and dock:IsShown() and dock._keyboard and dock or frame._pageFlyout
    if not flyout or not flyout:IsShown() then
        if key == "RIGHT" then
            local tile = frame._tiles and frame._tiles[frame._lastTileIndex or 1]
            return tile and self:OpenNavigationFlyout(frame, tile, true, true) or false
        end
        return false
    end
    local index = flyout._keyboardIndex or 1
    local row = flyout._rows[index]
    if row and (key == "RIGHT" or key == "LEFT") then
        local expanded = row._group and flyout._tile._navigationExpanded[row._groupId]
        if row._group and ((key == "RIGHT" and not expanded) or (key == "LEFT" and expanded)) then
            flyout._buttons[index]._chevron:Click()
            return true
        elseif key == "LEFT" and row._parentGroupId then
            for i = index - 1, 1, -1 do
                if flyout._rows[i]._groupId == row._parentGroupId then Highlight(flyout, i); return true end
            end
        end
    end
    if key == "RIGHT" then return true end
    if key == "ESCAPE" or key == "LEFT" then
        if flyout == dock then dock._keyboard = false else self:CloseNavigationFlyout(frame) end
        return true
    end
    if key == "UP" or key == "DOWN" or key == "TAB" or key == "HOME" or key == "END" then
        flyout._keyboard = true
        if key == "HOME" then index = 1
        elseif key == "END" then index = #flyout._rows
        else index = (index - 1 + (key == "UP" and -1 or 1)) % #flyout._rows + 1 end
        Highlight(flyout, index)
        return true
    end
    if key == "ENTER" or key == "SPACE" then
        flyout._keyboard = false
        if row then SelectPage(frame, flyout._tile, row) end
        return true
    end
    self:CloseNavigationFlyout(frame)
    return false
end

function GUI:RememberNavigationDestination(frame, tile, descriptor)
    if not frame or not tile then return end
    local entry = {
        tileIndex = tile.index, pageIndex = tile._activeSubPageIndex or 1,
        key = descriptor and descriptor.getActiveTab and descriptor.getActiveTab(),
        contextId = descriptor and descriptor.getActiveContext and descriptor.getActiveContext(),
        label = tile.config.name .. " / " .. tile._title:GetText(),
    }
    local recent = frame._recentDestinations or {}
    frame._recentDestinations = recent
    for index = #recent, 1, -1 do
        local previous = recent[index]
        if previous.tileIndex == entry.tileIndex and previous.pageIndex == entry.pageIndex and previous.key == entry.key and previous.contextId == entry.contextId then
            table.remove(recent, index)
        end
    end
    table.insert(recent, 1, entry)
    if #recent > 6 then table.remove(recent) end
end

function GUI:ShowNavigationSuggestions(frame)
    local wrapper = frame._navigationSuggestions or self:_CreateV2SearchResultsArea(frame)
    frame._navigationSuggestions = wrapper
    wrapper._rows = wrapper._rows or {}
    for _, row in ipairs(wrapper._rows) do row:Hide() end
    local y, index = 18, 0
    local function Row(label, callback)
        index = index + 1
        local row = wrapper._rows[index]
        if not row then
            row = GUI:CreateButton(wrapper.inner, "", 1, 30, function(self)
                if self._navigate then self._navigate() end
            end, "ghost")
            wrapper._rows[index] = row
        end
        row:ClearAllPoints()
        row:SetPoint("TOPLEFT", wrapper.inner, "TOPLEFT", 18, -y)
        row:SetPoint("TOPRIGHT", wrapper.inner, "TOPRIGHT", -18, -y)
        row:SetText(label)
        if row.text then row.text:SetJustifyH("LEFT"); row.text:ClearAllPoints(); row.text:SetPoint("LEFT", 10, 0); row.text:SetPoint("RIGHT", -10, 0) end
        row._navigate = callback
        row:SetEnabled(callback ~= nil)
        row:Show()
        y = y + 34
    end
    local pins = ns.Settings and ns.Settings.Pins
    Row(ns.L["Favorites"])
    local favorites = pins and pins.List and pins:List() or {}
    for i = 1, math.min(6, #favorites) do
        local favorite = favorites[i]
        Row(favorite.label, function() wrapper:Hide(); pins:NavigateToPinned(favorite.path) end)
    end
    if #favorites == 0 then Row(ns.L["Pin settings to keep them here."]) end
    y = y + 12
    Row(ns.L["Recent pages"])
    for _, destination in ipairs(frame._recentDestinations or {}) do
        local entry = destination
        Row(entry.label, function()
            wrapper:Hide()
            GUI:SelectFeatureTile(frame, entry.tileIndex, { subPageIndex = entry.pageIndex })
            local tile = frame._tiles[entry.tileIndex]
            local descriptor = tile._surfacePagesByPage and tile._surfacePagesByPage[entry.pageIndex]
            if entry.key and descriptor and descriptor.selectTab then descriptor.selectTab(entry.key, entry.contextId) end
        end)
    end
    wrapper.inner:SetHeight(y + 18)
    if frame._tileContent then frame._tileContent:Hide() end
    if frame._searchResultsArea then frame._searchResultsArea:Hide() end
    wrapper:Show()
end
