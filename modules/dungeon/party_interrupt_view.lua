local _, ns = ...
local tracker = ns.PartyInterrupts
local Helpers, Read, Plain = ns.Helpers, tracker.Read, tracker.Plain
local View = {}
tracker.View = View

local host, db, ticker, sample, example
local bars, plates, pool = {}, {}, {}
local ready = ns.L["Ready"]
local question = 134400
local white = "Interface\\Buttons\\WHITE8X8"

local function Text(parent, size)
    local text = parent:CreateFontString(nil, "OVERLAY")
    Helpers.ApplyFontWithFallback(text, ns.UIKit.ResolveFontPath(), size, "OUTLINE")
    text:SetWordWrap(false)
    return text
end

local function Icon(parent)
    local texture = parent:CreateTexture(nil, "ARTWORK")
    texture:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    return texture
end

local function NewBar()
    local bar = CreateFrame("StatusBar", nil, host)
    bar.bg = bar:CreateTexture(nil, "BACKGROUND")
    bar.bg:SetAllPoints()
    bar.icon = Icon(bar)
    bar.icon:SetPoint("RIGHT", bar, "LEFT", -2, 0)
    bar.label = Text(bar, db.fontSize)
    bar.label:SetJustifyH("LEFT")
    bar.label:SetPoint("LEFT", bar, "LEFT", 5, 0)
    bar.time = Text(bar, db.fontSize)
    bar.time:SetJustifyH("RIGHT")
    bar.time:SetPoint("RIGHT", bar, "RIGHT", -5, 0)
    bar.label:SetPoint("RIGHT", bar.time, "LEFT", -4, 0)
    return bar
end

local function StyleBar(bar, index)
    Helpers.ApplyBarStyle(bar, white)
    local height = db.barHeight
    local offset = (index - 1) * (height + db.spacing)
    local edge = db.growUp and "BOTTOM" or "TOP"
    local y = db.growUp and offset or -offset
    bar:ClearAllPoints()
    bar:SetPoint(edge .. "LEFT", host, edge .. "LEFT", db.showIcons and height + 2 or 0, y)
    bar:SetPoint(edge .. "RIGHT", host, edge .. "RIGHT", 0, y)
    bar:SetHeight(height)
    bar.bg:SetColorTexture(unpack(db.backgroundColor))
    bar.icon:SetSize(height, height)
    bar.icon:SetShown(db.showIcons)
    local font = ns.UIKit.ResolveFontPath()
    local size = math.min(height - 2, db.fontSize)
    Helpers.ApplyFontWithFallback(bar.label, font, size, "OUTLINE")
    Helpers.ApplyFontWithFallback(bar.time, font, size, "OUTLINE")
end

function View.Configure(config)
    db = config
    if not db then return end
    if not host then
        host = CreateFrame("Frame", "QUI_PartyInterrupts", UIParent)
        host:SetClampedToScreen(true)
        host:SetPoint("CENTER", UIParent, "CENTER", 360, -140)
        host:Hide()
    end
    -- Stable five-player bounds keep the first row fixed as timers expire.
    host:SetSize(db.width, db.barHeight * 5 + db.spacing * 4)
    for i, bar in ipairs(bars) do StyleBar(bar, i) end
end

local function Visible(row, status)
    if status == "unknown" then return db.showUnknown and not row.excluded end
    return db.showReady or (status ~= "ready" and status ~= "likely")
end

local function SetCountdown(widget, remaining)
    if widget.label then widget:SetValue(remaining) end
    local seconds = math.max(1, math.ceil(remaining - 0.000001))
    if seconds ~= widget.seconds then
        widget.seconds = seconds
        widget.time:SetText((widget.status == "estimate" and "~" or "") .. seconds)
    end
end

local function Paint(widget, row, status, remaining, total, now)
    local bar = widget.label ~= nil
    local spell = row.spell
    local texture = spell and Read(C_Spell and C_Spell.GetSpellTexture, spell.id)
    widget.icon:SetTexture(texture or question)
    widget.icon:SetDesaturated(status == "unknown")
    widget.status, widget.seconds, widget.ends = status, nil, nil
    local available = status == "ready" or status == "likely"
    if bar then
        local name = row.member.name
        local spellName = db.showSpell and spell and Read(C_Spell and C_Spell.GetSpellName, spell.id)
        widget.label:SetText(spellName and name .. "  " .. spellName or name)
        if available then
            widget:SetStatusBarColor(unpack(db.readyColor))
        elseif db.classColors then
            local r, g, b = Helpers.GetClassColor(row.member.class)
            widget:SetStatusBarColor(r, g, b, 0.78)
        else
            widget:SetStatusBarColor(unpack(db.cooldownColor))
        end
        widget:SetMinMaxValues(0, total or 1)
        if not remaining then
            widget:SetValue(available and 1 or 0)
            if status == "active" and row.native then ns.CastEngine.ApplyTimerDriven(widget, row.native, 1) end
        end
    end
    if remaining then
        if not row.sample then widget.ends = now + remaining end
        SetCountdown(widget, remaining)
    elseif available then
        local text = bar and ready or "+"
        widget.time:SetText(status == "likely" and "~" .. text or text)
    else
        widget.time:SetText(status == "active" and ns.L["CD"] or "?")
    end
    widget:Show()
    return widget.ends ~= nil
end

local function NewIndicator(parent)
    local badge = CreateFrame("Frame", nil, parent)
    badge.icon = Icon(badge)
    badge.icon:SetAllPoints()
    badge.time = Text(badge, 12)
    badge.time:SetPoint("CENTER")
    badge.credit = Text(badge, 12)
    badge.credit:SetPoint("CENTER")
    return badge
end

local function Position(badge, anchor)
    badge:ClearAllPoints()
    badge:SetPoint("BOTTOM", anchor, "TOP", db.plateX, db.plateY)
    badge:SetSize(db.plateSize, db.plateSize)
    local font = ns.UIKit.ResolveFontPath()
    Helpers.ApplyFontWithFallback(badge.time, font, math.max(9, math.floor(db.plateSize * 0.55)), "OUTLINE")
    Helpers.ApplyFontWithFallback(badge.credit, font, db.fontSize, "OUTLINE")
end

function View.RemovePlate(unit)
    local badge = plates[unit]
    if not badge then return end
    plates[unit] = nil
    badge:Hide()
    badge:ClearAllPoints()
    badge:SetParent(UIParent)
    badge.member, badge.ends, badge.token = nil, nil, nil
    pool[#pool + 1] = badge
end

function View.ClearPlates(keepCreditsFor)
    for unit, badge in pairs(plates) do
        if not (badge.token and keepCreditsFor and keepCreditsFor[badge.member.guid] == badge.member) then
            View.RemovePlate(unit)
        end
    end
end

local function Acquire(unit, member, credit)
    local base = Read(C_NamePlate and C_NamePlate.GetNamePlateForUnit, unit)
    if not base or (base.IsForbidden and Read(base.IsForbidden, base) ~= false) then return end
    local np = ns.QUI_Nameplates
    local anchor = np and np.GetPlateAnchor and np:GetPlateAnchor(unit) or base
    View.RemovePlate(unit)
    local badge = table.remove(pool) or NewIndicator(base)
    badge:SetParent(base)
    Position(badge, anchor)
    badge.member = member
    badge.icon:SetShown(not credit)
    badge.time:SetShown(not credit)
    badge.credit:SetShown(credit)
    plates[unit] = badge
    return badge
end

function View.Credit(unit, member)
    local badge = Acquire(unit, member, true)
    if not badge then return end
    badge.credit:SetTextColor(Helpers.GetClassColor(member.class))
    badge.credit:SetText(member.name)
    badge:Show()
    local token = {}
    badge.token = token
    C_Timer.After(1.6, function()
        if plates[unit] == badge and badge.token == token then View.RemovePlate(unit) end
    end)
end

local function PaintPlate(badge, now)
    local row = badge.member.primary
    local status, left, total = tracker.Status(row, now)
    if Visible(row, status) then return Paint(badge, row, status, left, total, now) end
    badge:Hide()
    badge.ends = nil
end

local current
local rechecks, nextCheck = {}, 0
local function Advance(widget, now)
    if not widget.ends then return end
    if widget.ends <= now then return true end
    SetCountdown(widget, widget.ends - now)
end

local function Tick()
    local now, running = GetTime(), #rechecks > 0
    if running and now >= nextCheck then
        nextCheck = now + 0.2
        local changed = false
        for _, row in ipairs(rechecks) do
            if tracker.Recheck(row) then changed = true end
        end
        if changed then return View.Draw(db, current) end
    end
    for _, bar in ipairs(bars) do
        if bar.ends then running = true end
        if Advance(bar, now) then return View.Draw(db, current) end
    end
    for _, badge in pairs(plates) do
        if badge.ends then running = true end
        if Advance(badge, now) then return View.Draw(db, current) end
    end
    if not running and ticker then
        ticker:Cancel()
        ticker = nil
    end
end

local function Start()
    if not ticker then ticker = C_Timer.NewTicker(0.1, Tick) end
end

function View.Attach(unit, member)
    if not member or member.unit == "player" or Plain(UnitGUID(unit)) ~= member.guid then return end
    local badge = Acquire(unit, member, false)
    if badge and PaintPlate(badge, GetTime()) then Start() end
end

function View.ScanPlates(byGUID)
    local visible = Read(C_NamePlate and C_NamePlate.GetNamePlates)
    if not visible then return end
    for _, base in ipairs(visible) do
        if Plain(base) and (not base.IsForbidden or Read(base.IsForbidden, base) == false) then
            local unit = Plain(base.unitToken) or Plain(base.namePlateUnitToken)
            if not unit and Plain(base.UnitFrame) then unit = Plain(base.UnitFrame.unit) end
            if type(unit) == "string" then View.Attach(unit, byGUID[Plain(UnitGUID(unit))]) end
        end
    end
end

local function Example()
    if example then return example end
    example = {}
    for i, id in ipairs({ 1766, 2139, 6552, 19647, 15487 }) do
        local spell = tracker.spells[id]
        local member = { name = ns.L["Preview"] .. " " .. i, class = spell.class }
        local status = ({ "timed", "likely", "timed", "unknown", "ready" })[i]
        member.primary = { sample = true, member = member, spell = spell, status = status, duration = spell.seconds }
        example[i] = member
    end
    return example
end

function View.Draw(config, members, preview)
    current = members
    wipe(rechecks)
    local running, count = false, 0
    local now = GetTime()
    if sample then sample:Hide() end
    if config and (preview or (config.enabled and config.showBars)) then
        for _, member in ipairs(preview and Example() or members) do
            for i = 1, member.extra and 2 or 1 do
                local row = i == 1 and member.primary or member.extra
                if row.sample then row.start = now - row.duration * 0.45 end
                local status, left, total, recheck = tracker.Status(row, now)
                if recheck then rechecks[#rechecks + 1] = row end
                if row.sample and status == "timed" then status = "estimate" end
                if Visible(row, status) then
                    count = count + 1
                    local bar = bars[count]
                    if not bar then
                        bar = NewBar()
                        StyleBar(bar, count)
                        bars[count] = bar
                    end
                    if Paint(bar, row, status, left, total, now) then running = true end
                end
            end
        end
        if preview and (config.friendlyPlates or config.enemyPlates) then
            sample = sample or NewIndicator(host)
            Position(sample, host)
            sample.icon:SetShown(config.friendlyPlates)
            sample.time:SetShown(config.friendlyPlates)
            sample.credit:SetShown(not config.friendlyPlates)
            sample.credit:SetText(ns.L["Preview"])
            Paint(sample, example[1].primary, "estimate", 6, 10, now)
        end
    end
    for i = count + 1, #bars do
        bars[i].ends = nil
        bars[i]:Hide()
    end
    if host then
        local hidden = _G.QUI_IsFrameHiddenByAnchor and _G.QUI_IsFrameHiddenByAnchor("partyInterrupts")
        host:SetShown(count > 0 and not hidden)
    end
    for _, badge in pairs(plates) do
        if not badge.token and PaintPlate(badge, now) then running = true end
    end
    if running or #rechecks > 0 then
        Start()
    elseif ticker then
        ticker:Cancel()
        ticker = nil
    end
end
