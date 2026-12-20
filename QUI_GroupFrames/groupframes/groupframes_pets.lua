local _, ns = ...

local Chrome = ns.QUI_GroupFrameChrome
local Pets = { headers = {} }
ns.QUI_GroupFramePets = Pets

local pools = {}
local capacity = { party = 5, raid = 40 }
local white = "Interface\\Buttons\\WHITE8X8"

-- The secure header owns the unit attribute. Only the unprotected status bar
-- listens for health changes, and only while its button is visible.
local function Paint(bar, event)
    local unit = bar.petToken
    if not unit or not UnitExists(unit) then
        bar:SetValue(0)
        bar.nameText:SetText("")
        return
    end

    if event ~= "UNIT_HEALTH" and event ~= "UNIT_MAXHEALTH" then
        bar.nameText:SetText((UnitName(unit)))
    end
    if ns.Helpers.SafeValue(UnitIsDeadOrGhost(unit), false) then
        bar:SetValue(0)
    else
        bar:SetValue(UnitHealthPercent(unit, true, CurveConstants.ScaleTo100))
    end
end

local function BindButton(button)
    local bar = button.healthBar
    local unit = button:IsVisible() and button:GetAttribute("unit") or nil
    if bar.petToken == unit then return end
    bar:UnregisterAllEvents()
    bar.petToken = unit
    if unit then
        bar:RegisterUnitEvent("UNIT_HEALTH", unit)
        bar:RegisterUnitEvent("UNIT_MAXHEALTH", unit)
        bar:RegisterUnitEvent("UNIT_FLAGS", unit)
        bar:RegisterUnitEvent("UNIT_NAME_UPDATE", unit)
        bar:RegisterUnitEvent("UNIT_CONNECTION", unit)
    end
    Paint(bar)
end

local function Decorate(button)
    Chrome.EnsureBackdrop(button, Chrome.GetCachedBackdrop(white, white, 1))
    button:SetBackdropBorderColor(0, 0, 0, 1)
    button:SetBackdropColor(0.15, 0.3, 0.15, 0.9)

    local bar = CreateFrame("StatusBar", nil, button)
    button.healthBar = bar
    bar:EnableMouse(false)
    bar:SetPoint("TOPLEFT", 1, -1)
    bar:SetPoint("BOTTOMRIGHT", -1, 1)
    bar:SetMinMaxValues(0, 100)
    bar:SetValue(0)
    bar:SetScript("OnEvent", Paint)

    local name = bar:CreateFontString(nil, "OVERLAY")
    bar.nameText = name
    name:SetPoint("LEFT", 3, 0)
    name:SetPoint("RIGHT", -3, 0)
    name:SetWordWrap(false)
    name:SetJustifyH("CENTER")
    name:SetTextColor(1, 1, 1, 1)

    button:HookScript("OnShow", BindButton)
    button:HookScript("OnHide", BindButton)
    button:HookScript("OnAttributeChanged", function(self, key)
        if key == "unit" then BindButton(self) end
    end)
end

local function CreateHeader(scope, root)
    local count = capacity[scope]
    local name = scope == "raid" and "QUI_RaidPetHeader" or "QUI_PartyPetHeader"
    local header = CreateFrame("Frame", name, nil, "SecureGroupPetHeaderTemplate")
    header:SetAttribute("template", "SecureUnitButtonTemplate,BackdropTemplate,PingableUnitFrameTemplate")
    header:SetAttribute("_initialAttributeNames", "*type1,*type2")
    header:SetAttribute("_initialAttribute-*type1", "target")
    header:SetAttribute("_initialAttribute-*type2", "togglemenu")

    -- With no show flags the native roster is empty. Force exactly count
    -- children before parenting to a potentially hidden root. This also works
    -- on Forever, where restricted initialConfigFunction snippets cannot run.
    header:SetAttribute("startingIndex", 1 - count)
    header:Show()
    header:SetAttribute("startingIndex", 1)
    header:Hide()
    header:SetParent(root)
    for i = 1, count do
        Decorate(header:GetAttribute("child" .. i))
    end

    -- A replacement pet or a new owner can reuse the same token without
    -- changing the unit attribute. Repaint after FrameXML has compacted it.
    header:HookScript("OnEvent", function(self, event)
        if not self:IsVisible() or event == "UNIT_NAME_UPDATE" then return end
        for i = 1, count do
            local bar = self:GetAttribute("child" .. i).healthBar
            if bar.petToken then Paint(bar) end
        end
    end)
    return header
end

local function Place(header, root, cfg)
    local gap = tonumber(cfg.anchorGap) or 2
    local side = cfg.anchorTo
    local below = side ~= "RIGHT" and side ~= "LEFT"
    header:ClearAllPoints()
    if below then
        header:SetPoint("TOP", root, "BOTTOM", 0, -gap)
    elseif side == "RIGHT" then
        header:SetPoint("TOPLEFT", root, "TOPRIGHT", gap, 0)
    else
        header:SetPoint("TOPRIGHT", root, "TOPLEFT", -gap, 0)
    end
    header:SetAttribute("point", below and "LEFT" or "TOP")
    header:SetAttribute("xOffset", below and 2 or 0)
    header:SetAttribute("yOffset", below and 0 or -2)
    header:SetAttribute("unitsPerColumn", below and 5 or 10)
    header:SetAttribute("maxColumns", below and 8 or 4)
    header:SetAttribute("columnAnchorPoint", below and "TOP" or (side == "RIGHT" and "LEFT" or "RIGHT"))
    header:SetAttribute("columnSpacing", 2)
end

local function Deactivate(scope)
    local header = Pets.headers[scope]
    if not header then return end
    Pets.headers[scope] = nil
    UnregisterStateDriver(header, "visibility")
    header:Hide()
    header:UnregisterAllEvents()
    local cc = ns.QUI_GroupFrameClickCast
    for i = 1, capacity[scope] do
        local button = header:GetAttribute("child" .. i)
        UnregisterUnitWatch(button)
        if ClickCastFrames then ClickCastFrames[button] = nil end
        if cc then cc:UnregisterFrame(button) end
    end
end

local function ConfigureScope(gf, scope, selfFirst, raidFilter)
    local raid = scope == "raid"
    local vdb = gf.GetVisualDB(raid)
    local cfg = vdb and vdb.pets
    local root = gf.anchorFrames[scope]
    if not root or not cfg or not cfg.enabled or vdb.enabled == false
        or (gf.IsScopeEnabled and not gf:IsScopeEnabled(scope)) then
        Deactivate(scope)
        return
    end

    local header = pools[scope] or CreateHeader(scope, root)
    pools[scope] = header
    local activating = not Pets.headers[scope]
    Pets.headers[scope] = header
    header:Hide()
    if activating then
        header:RegisterEvent("GROUP_ROSTER_UPDATE")
        header:RegisterEvent("UNIT_NAME_UPDATE")
        header:RegisterEvent("UNIT_PET")
    end

    local layout = vdb.layout
    local solo = not raid and (selfFirst or (layout and layout.showSolo))
    header:SetAttribute("showRaid", raid)
    header:SetAttribute("showParty", not raid)
    header:SetAttribute("showPlayer", not raid)
    header:SetAttribute("showSolo", solo)
    header:SetAttribute("groupFilter", raid and raidFilter or nil)
    Place(header, root, cfg)

    local general = vdb.general
    local width = math.max(40, math.min(200, tonumber(cfg.width) or 100))
    local height = math.max(10, math.min(40, tonumber(cfg.height) or 20))
    local fontSize = math.min(height - 2, tonumber(general and general.fontSize) or 12)
    local cc = ns.QUI_GroupFrameClickCast
    for i = 1, capacity[scope] do
        local button = header:GetAttribute("child" .. i)
        button:ClearAllPoints()
        button:SetSize(width, height)
        local bar = button.healthBar
        Chrome.ApplyStatusBarTexture(bar, nil, general)
        bar:SetStatusBarColor(0.2, 0.7, 0.2, 1)
        ns.Helpers.ApplyFontWithFallback(bar.nameText, Chrome.FontPath(general), fontSize, Chrome.FontOutline(general))
        if activating then
            button:RegisterForClicks("AnyUp")
            RegisterUnitWatch(button)
            if ClickCastFrames then ClickCastFrames[button] = true end
            if cc then cc:RegisterFrame(button) end
        end
    end

    -- A raid is also a group. Explicitly suppress the party header there
    -- so the player's pet never appears twice during an in-combat conversion.
    local visibility = raid and "[group:raid] show; hide" or "[group:raid] hide; show"
    RegisterStateDriver(header, "visibility", visibility)
end

-- Disable unregisters the main event frame, so keep our own one-shot
-- listener for a pending setup or teardown. The latest request wins.
local deferred = CreateFrame("Frame")
function Pets:Configure(gf, selfFirst, raidFilter)
    if InCombatLockdown() then
        deferred:SetScript("OnEvent", function() self:Configure(gf, selfFirst, raidFilter) end)
        deferred:RegisterEvent("PLAYER_REGEN_ENABLED")
        return
    end
    deferred:UnregisterEvent("PLAYER_REGEN_ENABLED")
    deferred:SetScript("OnEvent", nil)
    if gf then
        ConfigureScope(gf, "party", selfFirst)
        ConfigureScope(gf, "raid", false, raidFilter)
    else
        Deactivate("party")
        Deactivate("raid")
    end
end

function Pets:Teardown()
    self:Configure(nil)
end
