local _, ns = ...
local GUI, UIKit = QUI.GUI, ns.UIKit
local Picker = { sources = {} }
GUI.ElementPicker = Picker

local secret = issecretvalue or function() return false end
local strata = { BACKGROUND = 1, LOW = 2, MEDIUM = 3, HIGH = 4, DIALOG = 5, FULLSCREEN = 6,
    FULLSCREEN_DIALOG = 7, TOOLTIP = 8 }

local function Number(value)
    return not secret(value) and type(value) == "number" and value > -math.huge and value < math.huge
end

function Picker.IsForbidden(region)
    if not region.IsForbidden then return false end
    local denied = region:IsForbidden()
    return secret(denied) or denied
end

local function Contains(x, y, left, bottom, width, height)
    return x >= left and x <= left + width and y >= bottom and y <= bottom + height
end

-- Compare in physical pixels. An opaque rectangle is distinct from a miss:
-- only explicitly supported layouts can offer a configured preview for it.
local function Measure(region, x, y, aura)
    if Picker.IsForbidden(region) then return end
    local visible = region:IsVisible()
    local preview = secret(visible)
    if preview then
        if not aura then return end
    elseif not visible then return end

    local frame = region.GetFrameLevel and region or (region.GetParent and region:GetParent())
    if secret(frame) or not frame or (frame ~= region and Picker.IsForbidden(frame)) then return end
    local alpha = frame:GetEffectiveAlpha()
    if not Number(alpha) or alpha <= 0 then return end
    if frame ~= region then
        local opacity = region:GetAlpha()
        if aura and secret(opacity) then
            preview = true
        elseif not Number(opacity) or opacity <= 0 then return end
    end

    local left, bottom, width, height = region:GetRect()
    if secret(left) or secret(bottom) or secret(width) or secret(height) then
        return nil, true -- @secret-policy: report-secret-detected (no live bounds)
    end
    local scale = region:GetEffectiveScale()
    if not Number(left) or not Number(bottom) or not Number(width) or not Number(height)
        or not Number(scale) or scale <= 0 or width <= 0 or height <= 0 then return end
    if x and not Contains(x / scale, y / scale, left, bottom, width, height) then return end

    -- A left-aligned spell name can reserve almost the entire cast bar.
    -- Ignore unused space and empty strings without reading any text.
    if region.GetStringWidth then
        local ink = region:GetStringWidth()
        if secret(ink) then return nil, true end -- @secret-policy: report-secret-detected (no live ink bounds)
        if not Number(ink) or ink <= 0 then return end
        if ink < width then
            local align = region:GetJustifyH()
            if secret(align) then return end
            if align == "RIGHT" then left = left + width - ink
            elseif align == "CENTER" then left = left + (width - ink) / 2 end
            width = ink
            if x and (x < left * scale or x > (left + width) * scale) then return end
        end
        if region.GetStringHeight then
            local line = region:GetStringHeight()
            if secret(line) then return nil, true end -- @secret-policy: report-secret-detected (no live ink bounds)
            if not Number(line) or line <= 0 then return end
            if line < height then
                local align = region:GetJustifyV()
                if secret(align) then return end
                if align == "TOP" then bottom = bottom + height - line
                elseif align == "MIDDLE" then bottom = bottom + (height - line) / 2 end
                height = line
                if y and (y < bottom * scale or y > (bottom + height) * scale) then return end
            end
        end
    end
    local level, layer = frame:GetFrameLevel(), frame:GetFrameStrata()
    if not Number(level) or secret(layer) then return end
    return {
        region = region, level = level, layer = strata[layer] or 0, scale = scale, preview = preview,
        left = left * scale, bottom = bottom * scale, width = width * scale, height = height * scale,
    }
end

function Picker:Bounds(region, aura)
    if secret(region) or not region then return end
    local ok, box, opaque = ns.SafeCall("secret-probe", Measure, region, nil, nil, aura)
    if ok then return box, opaque end
end

local function Above(a, b)
    if a.priority ~= b.priority then return a.priority > b.priority end
    if a.preview ~= b.preview then return not a.preview end
    if a.layer ~= b.layer then return a.layer > b.layer end
    if a.level ~= b.level then return a.level > b.level end
    local areaA, areaB = a.width * a.height, b.width * b.height
    if areaA ~= areaB then return areaA < areaB end
    return a.order < b.order
end

-- Sources enumerate owned regions only while picking. They supply a destination
-- for a hit, so hovering does not instantiate any settings pages or search data.
function Picker:RegisterSource(source)
    self.sources[#self.sources + 1] = source
end

function Picker:Collect(x, y)
    local hits = {}
    if not Number(x) or not Number(y) then return hits end
    local function Hit(region, priority, box)
        if secret(region) or not region then return end
        local hit
        if box then
            if not Contains(x, y, box.left, box.bottom, box.width, box.height) then return end
            hit = box
            hit.region = region
        else
            local ok, measured, opaque = ns.SafeCall("secret-probe", Measure, region, x, y)
            if not ok then return end
            if not measured then return nil, opaque end
            hit = measured
        end
        hit.priority, hit.order = priority, #hits + 1
        hits[hit.order] = hit
        return hit
    end
    for _, source in ipairs(self.sources) do ns.SafeCall("bulkhead", source, Hit) end
    for i = #hits, 1, -1 do
        local hit = hits[i]
        if not hit.feature then
            table.remove(hits, i)
        elseif hit.preview then
            hit.label = hit.label .. " (" .. ns.L["Preview"] .. ")"
        end
    end
    table.sort(hits, Above)
    return hits
end

local function FindVisible(root, match)
    if not root then return end
    local section = root._logicalSection
    local collapsed = section and section._expanded == false and section.SetExpanded
    if not collapsed and not root:IsShown() then return end
    local found = match(root)
    if not found then
        for _, child in ipairs({ root:GetChildren() }) do
            found = FindVisible(child, match)
            if found then break end
        end
    end
    if found and collapsed then section:SetExpanded(true) end
    return found
end

local function ResolveWidget(root, hit)
    if hit.element then
        -- A group frame can be using a different spec bucket than the editor.
        FindVisible(root, function(node)
            if node._quiSelectAuraBucket then return node._quiSelectAuraBucket(hit.element) end
        end)
        root = FindVisible(root, function(node)
            if node._quiRevealAura then return node._quiRevealAura(hit.element, hit.part) end
        end)
        if not root then return end
    end
    return FindVisible(root, function(node)
        local binding = node._quiPinBinding
        if not binding then return end
        if hit.path then
            if binding.path ~= hit.path then return end
        elseif binding.dbKey ~= hit.key or (hit.db and binding.dbTable ~= hit.db) then
            return
        end
        local parent = node:GetParent()
        return parent and parent._widget == node and parent or node
    end)
end

function Picker:Navigate(hit)
    if InCombatLockdown() then return end
    GUI:Show()
    for dest in ns.Settings.Registry:IterateDestinations() do
        if dest.featureId == hit.feature then
            local entry = {}
            for key, value in pairs(dest.searchContext) do entry[key] = value end
            entry.surfaceTabKey, entry.surfaceUnitKey, entry.providerKey = hit.tab, hit.unit, hit.provider
            GUI:NavigateSearchResult(entry, {
                pulse = true,
                resolveWidget = function(root) return ResolveWidget(root, hit) end,
            })
            return
        end
    end
    print("|cff60A5FAQUI:|r " .. ns.L["This setting is no longer available."])
end

local overlay, previousFrame, previousFocus, current, cycled
local function Focus()
    if GetCurrentKeyBoardFocus then return GetCurrentKeyBoardFocus() end
end

local function Blocked()
    return InCombatLockdown() or (ns.QUI_LayoutMode and ns.QUI_LayoutMode.isActive)
        or (EditModeManagerFrame and EditModeManagerFrame:IsShown())
end

local function Cancel()
    local frame, focus = previousFrame, previousFocus
    overlay:Hide()
    if frame and GUI.MainFrame == frame and not Blocked() then
        GUI:Show()
        if focus and focus:IsVisible() and not Focus() then focus:SetFocus() end
    end
end

local function Same(a, b)
    return a and b and a.region == b.region and a.slot == b.slot and a.preview == b.preview
        and a.path == b.path and a.element == b.element and a.part == b.part
        and a.feature == b.feature and a.unit == b.unit and a.provider == b.provider and a.key == b.key
end

local function Refresh(cycle)
    if Blocked() or (GUI.MainFrame and GUI.MainFrame:IsShown()) then overlay:Hide(); return end
    local x, y = GetCursorPosition()
    local hits = Picker:Collect(x, y)
    local index = 1
    if cycled or cycle then
        for i, hit in ipairs(hits) do
            if Same(hit, current) then index = i; break end
        end
    end
    if cycle and #hits > 1 then index = index % #hits + 1 end
    cycled = index > 1
    current = hits[index]
    local outline, hint = overlay.outline, overlay.hint
    outline:SetShown(current ~= nil)
    if current then
        local scale = overlay:GetEffectiveScale()
        outline:ClearAllPoints()
        outline:SetPoint("BOTTOMLEFT", overlay, "BOTTOMLEFT", current.left / scale - 2, current.bottom / scale - 2)
        outline:SetSize(current.width / scale + 4, current.height / scale + 4)
        local counter = #hits > 1 and ("  (%d/%d)"):format(index, #hits) or ""
        hint.title:SetText(current.label .. counter)
    else
        hint.title:SetText(ns.L["Hover a visible QUI element"])
    end
    local atBottom = Number(y) and y > overlay:GetHeight() * overlay:GetEffectiveScale() * 0.65
    if hint.atBottom ~= atBottom then
        hint.atBottom = atBottom
        hint:ClearAllPoints()
        hint:SetPoint(atBottom and "BOTTOM" or "TOP", 0, atBottom and 32 or -32)
    end
end

local function Update(self, elapsed)
    self.elapsed = self.elapsed + elapsed
    if self.elapsed >= 1 / 20 then
        self.elapsed = 0
        Refresh(false)
    end
end

local function CreateOverlay()
    local frame = CreateFrame("Button", nil, UIParent)
    frame:Hide()
    frame:SetAllPoints(UIParent)
    frame:SetFrameStrata("TOOLTIP")
    frame:SetFrameLevel(1000)
    frame:EnableMouse(true)
    frame:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    frame:EnableKeyboard(true)
    frame:SetScript("OnHide", function(self)
        self:UnregisterAllEvents()
        self:SetScript("OnUpdate", nil)
        previousFrame, previousFocus, current, cycled = nil, nil, nil, nil
        -- OnHide also runs when UIParent is hidden.
        if self:IsShown() then self:Hide() end
    end)
    frame:SetScript("OnEvent", function(self) self:Hide() end)
    frame:SetScript("OnKeyDown", function(self, key)
        if InCombatLockdown() then self:Hide(); return end
        local escape = key == "ESCAPE" and not Focus()
        self:SetPropagateKeyboardInput(not escape)
        if escape then Cancel() end
    end)
    frame:SetScript("OnClick", function(self, button)
        if Blocked() then self:Hide(); return end
        if button == "RightButton" then Cancel(); return end
        local shown, cycle = current, IsAltKeyDown()
        Refresh(cycle)
        -- A pooled region can move or be repurposed between draw and release.
        if cycle or not Same(shown, current) then return end
        self:Hide()
        Picker:Navigate(shown)
    end)

    local outline = CreateFrame("Frame", nil, frame)
    frame.outline = outline
    UIKit.CreateBackground(outline, 1, 1, 1, 0.12)
    local hint = CreateFrame("Frame", nil, frame)
    frame.hint = hint
    UIKit.CreateBackground(hint, 0.035, 0.045, 0.065, 0.97)
    local title = hint:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    hint.title = title
    title:SetPoint("TOP", 0, -10)
    local help = hint:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    ns.Helpers.ApplyFontWithFallback(title, GUI:GetFontPath(), 14, "")
    ns.Helpers.ApplyFontWithFallback(help, GUI:GetFontPath(), 12, "")
    help:SetText(ns.L["Click to edit  •  Alt-click to cycle  •  Right-click or Esc to cancel"])
    help:SetPoint("BOTTOM", 0, 10)
    hint:SetSize(math.max(420, help:GetStringWidth() + 32), 56)
    return frame
end

function GUI:ToggleElementPicker()
    if overlay and overlay:IsShown() then Cancel(); return end
    if Blocked() then
        print("|cff60A5FAQUI:|r " .. ns.L["Leave combat or layout mode to use Click to Edit."])
        return
    end
    overlay = overlay or CreateOverlay()
    if self.MainFrame and self.MainFrame:IsShown() then
        previousFrame = self.MainFrame
        local box = previousFrame._searchBox and previousFrame._searchBox.editBox
        if box and Focus() == box then
            previousFocus = box
            box:ClearFocus()
        end
        if self._searchTimer then self._searchTimer:Cancel(); self._searchTimer = nil end
        self:Hide()
    end
    local r, g, b = UIKit.GetAccentColor()
    UIKit.UpdateBorderLines(overlay.outline, 2, r, g, b, 1)
    UIKit.UpdateBorderLines(overlay.hint, 1, r, g, b, 1)
    overlay.hint.title:SetTextColor(r, g, b)
    overlay:SetPropagateKeyboardInput(true)
    overlay.elapsed = 0
    overlay:RegisterEvent("PLAYER_REGEN_DISABLED")
    overlay:RegisterEvent("PLAYER_LEAVING_WORLD")
    overlay:SetScript("OnUpdate", Update)
    overlay:Show()
    Refresh(false)
end

function GUI:CreateElementPickerButton(frame, container)
    local button = self:CreateButton(frame, ns.L["Click to Edit"], 116, 28, function()
        GUI:ToggleElementPicker()
    end, "ghost", ns.L["Click to Edit opens the setting for a visible element. Alt-click cycles overlaps. Right-click or Esc cancels."])
    button:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -18, -42)
    container:SetPoint("TOPRIGHT", button, "TOPLEFT", -8, 0)
end
