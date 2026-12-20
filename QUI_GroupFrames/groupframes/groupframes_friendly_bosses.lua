local _, ns = ...

local GetDB = ns.Helpers.CreateDBGetter("quiGroupFrames")
local Chrome = ns.QUI_GroupFrameChrome
local Bosses = {}
ns.QUI_GroupFrameFriendlyBosses = Bosses

local container
local buttons = {}

-- A new encounter can reuse a visible token without a visibility change.
-- Forward both secret values directly to display widgets.
local function Paint(bar, event)
    local unit = bar.bossToken
    if event ~= "UNIT_HEALTH" and event ~= "UNIT_MAXHEALTH" then
        bar.nameText:SetText((UnitName(unit)))
    end
    local percent = UnitHealthPercent(unit, true, CurveConstants.ScaleTo100)
    bar:SetValue(percent)
    if not ns.SafeCallMethod("sink-forward", bar.healthText, "SetFormattedText", "%.0f%%", percent) then
        bar.healthText:SetText("")
    end
end

local function Watch(bar)
    bar:RegisterUnitEvent("UNIT_HEALTH", bar.bossToken)
    bar:RegisterUnitEvent("UNIT_MAXHEALTH", bar.bossToken)
    bar:RegisterUnitEvent("UNIT_NAME_UPDATE", bar.bossToken)
    bar:RegisterEvent("INSTANCE_ENCOUNTER_ENGAGE_UNIT")
    bar:RegisterEvent("PLAYER_ENTERING_WORLD")
    Paint(bar)
end

local function CreateButton(index)
    local unit = "boss" .. index
    local button = CreateFrame("Button", nil, container,
        "SecureUnitButtonTemplate,BackdropTemplate,PingableUnitFrameTemplate")
    button:Hide()
    button:SetAttribute("unit", unit)
    button:SetAttribute("*type1", "target")
    button:SetAttribute("*type2", "togglemenu")
    button:HookScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetUnit(unit)
    end)
    button:HookScript("OnLeave", GameTooltip_Hide)

    local bar = Chrome.CreateFriendlyBossBar(button)
    bar.bossToken = unit
    bar:SetScript("OnShow", Watch)
    bar:SetScript("OnHide", function(self) self:UnregisterAllEvents() end)
    bar:SetScript("OnEvent", Paint)
    return button
end

local function Deactivate()
    if not Bosses.buttons then return end
    Bosses.buttons = nil
    local cc = ns.QUI_GroupFrameClickCast
    for _, button in ipairs(buttons) do
        UnregisterStateDriver(button, "visibility")
        button:Hide()
        if ClickCastFrames then ClickCastFrames[button] = nil end
        if cc then cc:UnregisterFrame(button) end
    end
    container:Hide()
end

local function Activate(cfg)
    if not container then
        container = CreateFrame("Frame", nil, UIParent)
        container:SetClampedToScreen(true)
        for i = 1, Chrome.FRIENDLY_BOSS_COUNT do
            buttons[i] = CreateButton(i)
        end
    end
    Chrome.LayoutFriendlyBosses(container, buttons, cfg)
    container:Show()
    if Bosses.buttons then return end

    Bosses.buttons = buttons
    local cc = ns.QUI_GroupFrameClickCast
    for i, button in ipairs(buttons) do
        button:RegisterForClicks("AnyUp")
        if ClickCastFrames then ClickCastFrames[button] = true end
        if cc then cc:RegisterFrame(button) end
        -- Only this driver owns visibility. A unit watch would also show enemies.
        RegisterStateDriver(button, "visibility", "[@boss" .. i .. ",exists,help,nodead] show; hide")
    end
end

-- The main event frame stops listening on disable. Replay the latest request
-- independently after combat, using the current profile.
local deferred = CreateFrame("Frame")
local function Apply(enabled)
    if InCombatLockdown() then
        deferred:SetScript("OnEvent", function() Apply(enabled) end)
        deferred:RegisterEvent("PLAYER_REGEN_ENABLED")
        return
    end
    deferred:UnregisterEvent("PLAYER_REGEN_ENABLED")
    deferred:SetScript("OnEvent", nil)
    local db = GetDB()
    local cfg = db and db.enabled and db.friendlyBosses
    if enabled and cfg and cfg.enabled then
        Activate(cfg)
    else
        Deactivate()
    end
end

function Bosses:Configure()
    Apply(true)
end

function Bosses:Teardown()
    Apply(false)
end
