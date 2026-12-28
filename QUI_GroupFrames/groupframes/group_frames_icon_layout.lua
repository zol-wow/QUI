local ADDON_NAME, ns = ...

local IconLayout = ns.QUI_GroupFrameIconLayout or {}
ns.QUI_GroupFrameIconLayout = IconLayout

local AuraGlue = ns.AuraGlue or (_G.QUI and _G.QUI.AuraGlue)
IconLayout.DISPEL_DEFAULT_COLORS = AuraGlue and AuraGlue.DISPEL_DEFAULT_COLORS

function IconLayout.SeedDispelColors(tbl)
    if type(tbl) ~= "table" then return tbl end
    for k, v in pairs(IconLayout.DISPEL_DEFAULT_COLORS) do
        if type(tbl[k]) ~= "table" then
            tbl[k] = { v[1], v[2], v[3], v[4] or 1 }
        end
    end
    return tbl
end

local function SingleRowOffset(index, iconSize, spacing, direction, totalCount)
    local step = ((index or 1) - 1) * ((iconSize or 0) + (spacing or 0))
    if direction == "LEFT" then
        return -step, 0
    elseif direction == "UP" then
        return 0, step
    elseif direction == "DOWN" then
        return 0, -step
    elseif direction == "CENTER" then
        local count = totalCount or 1
        local totalSpan = count * (iconSize or 0) + math.max(count - 1, 0) * (spacing or 0)
        return step - (totalSpan / 2), 0
    end
    return step, 0
end

function IconLayout.CalculateSlotOffset(index, iconSize, spacing, direction, totalCount, perRow, rowDir, rowSpacing)
    perRow = perRow or 0
    if perRow <= 0 then
        return SingleRowOffset(index, iconSize, spacing, direction, totalCount)
    end

    local zeroBased = (index or 1) - 1
    local major = zeroBased % perRow
    local line = math.floor(zeroBased / perRow)
    local stepUnit = (iconSize or 0) + ((rowSpacing and rowSpacing > 0) and rowSpacing or spacing or 0)
    local wrap = line * stepUnit

    local lineCount = perRow
    if totalCount and totalCount > 0 then
        local remaining = totalCount - line * perRow
        if remaining < perRow then lineCount = remaining end
    end

    local x, y = SingleRowOffset(major + 1, iconSize, spacing, direction, lineCount)

    if direction == "UP" or direction == "DOWN" then
        if rowDir == "LEFT" then x = x - wrap else x = x + wrap end
    else
        if rowDir == "UP" then y = y + wrap else y = y - wrap end
    end
    return x, y
end

-- CustomAuraContainer pins the finished block to the host. A centered
-- block still flows from the left corner, even on a short final line.
function IconLayout.StripSlot(profile, index, count)
    local grow, size, gap = profile.grow, profile.iconSize, profile.spacing
    local column = grow == "UP" or grow == "DOWN"
    local left = grow == "LEFT"
    local up = grow == "UP" or (not column and profile.wrap == "UP")
    local perRow = profile.maxPerRow > 0 and profile.maxPerRow or math.max(count, index)
    local slot, line = (index - 1) % perRow, math.floor((index - 1) / perRow)
    local step = size + gap
    local cross = size + (profile.rowSpacing > 0 and profile.rowSpacing or gap)
    local x = (column and line * cross or slot * step) * (left and -1 or 1)
    local y = (column and slot * step or line * cross) * (up and 1 or -1)
    if grow == "CENTER" then
        local width = size + (math.min(perRow, count) - 1) * step
        local height = size + math.floor((count - 1) / perRow) * cross
        x, y = x - width / 2, y + (up and -height or height) / 2
    end
    local corner = (up and "BOTTOM" or "TOP") .. (left and "RIGHT" or "LEFT")
    return corner, profile.offsetX + x, profile.offsetY + y
end

local function ComposeAnchor(horizontal, vertical)
    if vertical == "TOP" then
        if horizontal == "LEFT" then return "TOPLEFT" end
        if horizontal == "RIGHT" then return "TOPRIGHT" end
        return "TOP"
    elseif vertical == "BOTTOM" then
        if horizontal == "LEFT" then return "BOTTOMLEFT" end
        if horizontal == "RIGHT" then return "BOTTOMRIGHT" end
        return "BOTTOM"
    end

    if horizontal == "LEFT" then return "LEFT" end
    if horizontal == "RIGHT" then return "RIGHT" end
    return "CENTER"
end

function IconLayout.GetIconAnchorForGrow(frameAnchor, direction)
    local anchor = frameAnchor or "CENTER"
    local horizontal = anchor:find("LEFT") and "LEFT"
        or anchor:find("RIGHT") and "RIGHT"
        or "CENTER"
    local vertical = anchor:find("TOP") and "TOP"
        or anchor:find("BOTTOM") and "BOTTOM"
        or "CENTER"

    if direction == "LEFT" then
        horizontal = "RIGHT"
    elseif direction == "RIGHT" or direction == "CENTER" then
        horizontal = "LEFT"
    elseif direction == "UP" then
        vertical = "BOTTOM"
    elseif direction == "DOWN" then
        vertical = "TOP"
    end

    return ComposeAnchor(horizontal, vertical)
end
