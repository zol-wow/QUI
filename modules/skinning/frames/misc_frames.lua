local addonName, ns = ...

if ns.IsSkinningEnabled and not ns.IsSkinningEnabled() then return end
local SkinBase = ns.SkinBase
local GetCore = ns.Helpers.GetCore

local function IsSettingEnabled(key)
    local core = GetCore()
    local settings = core and core.db and core.db.profile and core.db.profile.general
    return settings and settings[key]
end

local function StyleDressUpGlyph(button, glyph)
    if not button then return end
    SkinBase.SkinButton(button, { strip = true, font = false })
    local text = SkinBase.GetFrameData(button, "qDressUpGlyph")
    if not text then
        text = button:CreateFontString(nil, "OVERLAY")
        text:SetPoint("CENTER", button, "CENTER", 0, 0)
        SkinBase.SetFrameData(button, "qDressUpGlyph", text)
    end
    SkinBase.SkinFontString(text, { size = 16, color = { 1, 1, 1, 1 } })
    text:SetText(glyph)
end

local function StyleForeverDressUpBackground(frame)
    if not (ns.Client and ns.Client.isForever) or not IsSettingEnabled("skinDressUp") then return end
    local scene = frame and frame.ModelScene
    if not scene or not scene.BGTopLeft or not scene.BGTopRight
        or not scene.BGBottomLeft or not scene.BGBottomRight then return end
    -- Forever uses four race-art tiles with fixed native dimensions. Fit the
    -- artwork to the preview when it resizes; leave the model and its anchors native.
    local height, width = scene:GetHeight(), scene:GetWidth()
    if height <= 0 or width <= 0 then return end
    local topHeight, rightWidth = height * 348 / 523, width * 85 / 434
    scene.BGTopLeft:SetHeight(topHeight)
    scene.BGTopRight:SetHeight(topHeight)
    scene.BGTopRight:SetWidth(rightWidth)
    scene.BGBottomLeft:SetHeight(height - topHeight)
    scene.BGBottomRight:SetHeight(height - topHeight)
    scene.BGBottomRight:SetWidth(rightWidth)
    -- The native top-left tile reserves a fixed 85 units for the right tile.
    scene.BGTopLeft:ClearAllPoints()
    scene.BGTopLeft:SetPoint("TOPLEFT", scene, "TOPLEFT", 0, 0)
    scene.BGTopLeft:SetPoint("TOPRIGHT", scene, "TOPRIGHT", -rightWidth, 0)
    if not SkinBase.GetFrameData(scene, "qForeverDressUpBackgroundHooked") then
        scene:HookScript("OnSizeChanged", function() StyleForeverDressUpBackground(frame) end)
        SkinBase.SetFrameData(scene, "qForeverDressUpBackgroundHooked", true)
    end
end

local function StyleDressUpHeader(frame)
    StyleForeverDressUpBackground(frame)
    local title = frame.GetTitleText and frame:GetTitleText() or frame.TitleText or _G.DressUpFrameTitleText
    if title then SkinBase.SkinFontString(title, { color = { 1, 1, 1, 1 } }) end
    local maxMin = frame.MaximizeMinimizeFrame
    if maxMin then
        StyleDressUpGlyph(maxMin.MaximizeButton, "+")
        StyleDressUpGlyph(maxMin.MinimizeButton, "-")
    end
    StyleDressUpGlyph(frame.ToggleCustomSetDetailsButton, "=")
end

local function StyleTabardFrame(frame)
    if not IsSettingEnabled("skinTabard") or not frame then return end
    local preserved = {}
    for _, suffix in ipairs({ "TopRight", "TopLeft", "BottomRight", "BottomLeft" }) do
        local emblem = _G["TabardFrameEmblem" .. suffix]
        if emblem then preserved[emblem] = true end
    end
    local portrait = _G.TabardFramePortrait
    if portrait then preserved[portrait] = true end
    for _, region in ipairs({ frame:GetRegions() }) do
        if region:GetObjectType() == "Texture" and not preserved[region] then region:SetAlpha(0) end
    end
    if portrait then SkinBase.RoundIconTexture(frame, portrait) end
    local sr, sg, sb, sa, r, g, b, a = SkinBase.GetWindowColors()
    SkinBase.SkinFrameText(frame, { chrome = true, color = { 0.953, 0.957, 0.965, 1 } })
    local customization = _G.TabardFrameCustomizationFrame
    if customization then SkinBase.StripTextures(customization) end
    for index = 1, 5 do
        local prefix = "TabardFrameCustomization" .. index
        local row = _G[prefix]
        if row then
            SkinBase.StripTextures(row)
            SkinBase.CreateBackdrop(row, sr, sg, sb, sa, r, g, b, a, 4)
            SkinBase.GetBackdrop(row):SetFrameLevel(math.max(0, row:GetFrameLevel() - 1))
            local label = _G[prefix .. "Text"]
            if label then
                SkinBase.InsetLabel(label, row, 24, 24, "CENTER")
                SkinBase.SkinFontString(label, { color = { 0.953, 0.957, 0.965, 1 } })
            end
            for _, side in ipairs({ "Left", "Right" }) do
                local button = _G[prefix .. side .. "Button"]
                if button then
                    StyleDressUpGlyph(button, side == "Left" and "<" or ">")
                    button:SetSize(20, 20)
                    button:ClearAllPoints()
                    local point = side == "Left" and "LEFT" or "RIGHT"
                    button:SetPoint(point, row, point, 0, 0)
                    SkinBase.RefreshWidget(button)
                end
            end
        end
    end
    local left, right = _G.TabardCharacterModelRotateLeftButton, _G.TabardCharacterModelRotateRightButton
    if left then
        StyleDressUpGlyph(left, "<")
        left:SetSize(24, 24)
        SkinBase.RefreshWidget(left)
    end
    if right then
        StyleDressUpGlyph(right, ">")
        right:SetSize(24, 24)
        if left then
            right:ClearAllPoints()
            right:SetPoint("LEFT", left, "RIGHT", 4, 0)
        end
        SkinBase.RefreshWidget(right)
    end
    for _, name in ipairs({ "TabardFrameCostFrame", "TabardFrameMoneyBg" }) do
        local panel = _G[name]
        if panel then
            if name == "TabardFrameCostFrame" and panel.SetBackdrop then panel:SetBackdrop(nil) end
            SkinBase.StripTextures(panel)
            SkinBase.KillNineSlice(panel.NineSlice, true)
            SkinBase.CreateBackdrop(panel, sr, sg, sb, sa, r, g, b, a, 4)
        end
    end
    local moneyInset = _G.TabardFrameMoneyInset
    if moneyInset then
        SkinBase.StripTextures(moneyInset)
        SkinBase.KillNineSlice(moneyInset.NineSlice, true)
    end
    for _, name in ipairs({ "TabardFrameCostMoneyFrame", "TabardFrameMoneyFrame" }) do
        if _G[name] then SkinBase.SkinFrameText(_G[name], { recurse = true }) end
    end
    SkinBase.RefreshWidget(_G.TabardFrameAcceptButton)
    SkinBase.RefreshWidget(_G.TabardFrameCancelButton)
end

local function StyleRegistrarFrame(frame)
    if not IsSettingEnabled("skinGuildRegistrar") or not frame then return end
    local color = { 0.953, 0.957, 0.965, 1 }
    SkinBase.SkinFrameText(frame, { chrome = true, color = color })
    if frame.ScrollBar then SkinBase.SkinTrimScrollBar(frame.ScrollBar) end
    local petition = frame == _G.PetitionFrame
    if not petition then
        if frame.Bg then frame.Bg:Hide() end
        if _G.GuildRegistrarFrameBg then _G.GuildRegistrarFrameBg:Hide() end
    end
    if petition then
        for _, name in ipairs({
            "PetitionFrameCancelButton", "PetitionFrameSignButton", "PetitionFrameRequestButton", "PetitionFrameRenameButton",
        }) do
            local button = _G[name]
            if button then
                SkinBase.SkinButton(button, { strip = true, font = true })
                SkinBase.RefreshWidget(button)
            end
        end
    else
        for _, name in ipairs({ "GuildRegistrarGreetingFrame", "GuildRegistrarPurchaseFrame" }) do
            local page = _G[name]
            if page then SkinBase.SkinFrameText(page, { chrome = true, color = color }) end
        end
        for index = 1, 3 do
            local button = _G["GuildRegistrarButton" .. index]
            if button then
                SkinBase.SkinButton(button, { strip = false, font = true, radius = 4 })
                SkinBase.RefreshWidget(button)
            end
        end
        if _G.GuildRegistrarMoneyFrame then
            SkinBase.SkinFrameText(_G.GuildRegistrarMoneyFrame, { recurse = true })
        end
    end
    local npcName = _G[petition and "PetitionFrameNpcNameText" or "GuildRegistrarFrameNpcNameText"]
    if npcName then SkinBase.SkinFontString(npcName, { color = color }) end
    local portrait = _G[petition and "PetitionFramePortrait" or "GuildRegistrarFramePortrait"]
    if portrait then SkinBase.RoundIconTexture(frame, portrait) end
end

local function StyleTradeItem(side, index)
    if not IsSettingEnabled("skinTrade") then return end
    local sr, sg, sb, sa, r, g, b, a = SkinBase.GetWindowColors()
    local prefix = "Trade" .. side .. "Item" .. index
    local row, button, label = _G[prefix], _G[prefix .. "ItemButton"], _G[prefix .. "Name"]
    local name, _, _, quality, usable
    if side == "Recipient" and type(_G.GetTradeTargetItemInfo) == "function" then
        name, _, _, quality, usable = GetTradeTargetItemInfo(index)
    elseif side == "Player" and type(_G.GetTradePlayerItemInfo) == "function" then
        name, _, _, quality = GetTradePlayerItemInfo(index)
    end
    local rr, rg, rb = sr, sg, sb
    if side == "Recipient" and name and not usable then rr, rg, rb = 0.9, 0, 0 end
    if row then
        -- Native rows use unequal column offsets; the player row even extends
        -- beyond its inset. Anchor both edges to the owning panel instead.
        local inset = _G["Trade" .. side .. (index == 7 and "EnchantInset" or "ItemsInset")]
        if inset then
            local top = index == 7 and 20 or 6 + (index - 1) * 44
            row:ClearAllPoints()
            row:SetPoint("TOPLEFT", inset, "TOPLEFT", 6, -top)
            row:SetPoint("TOPRIGHT", inset, "TOPRIGHT", -6, -top)
        end
        if label and button then
            label:ClearAllPoints()
            label:SetPoint("LEFT", button, "RIGHT", 6, 0)
            label:SetPoint("RIGHT", row, "RIGHT", -6, 0)
            SkinBase.LayoutSingleLine(label, "LEFT")
        end
        for _, region in ipairs({ row:GetRegions() }) do
            if region == row.SlotTexture or region == _G[prefix .. "NameFrame"] then region:SetAlpha(0) end
        end
        SkinBase.CreateBackdrop(row, rr, rg, rb, sa, r, g, b, a, 4)
        SkinBase.GetBackdrop(row):SetFrameLevel(math.max(0, row:GetFrameLevel() - 1))
    end
    if button then
        local qr, qg, qb = sr, sg, sb
        if quality and quality > 1 and C_Item and C_Item.GetItemQualityColor then
            qr, qg, qb = C_Item.GetItemQualityColor(quality)
            qr, qg, qb = qr or sr, qg or sg, qb or sb
        end
        SkinBase.CreateBackdrop(button, qr, qg, qb, sa, r, g, b, a, 4)
        SkinBase.GetBackdrop(button):SetFrameLevel(math.max(0, button:GetFrameLevel() - 1))
        if button.IconBorder then button.IconBorder:SetAlpha(0) end
        local normal = button.GetNormalTexture and button:GetNormalTexture()
        if normal then normal:SetAlpha(0) end
        SkinBase.RoundIconTexture(button, button.icon or button.Icon)
    end
    SkinBase.SkinFontString(label, { fontOnly = true })
end

local function StyleTradeWarning()
    if not IsSettingEnabled("skinTrade") then return end
    local action = _G.TradeFrameTradeButton
    if action and action.WarningIcon then action.WarningIcon:SetAlpha(1) end
    SkinBase.RefreshWidget(action)
end

local function StyleTradeFrame(frame)
    if not IsSettingEnabled("skinTrade") or not frame then return end
    SkinBase.StripTextures(frame)
    local sr, sg, sb, sa, r, g, b, a = SkinBase.GetWindowColors()
    for _, name in ipairs({
        "TradePlayerItemsInset", "TradeRecipientItemsInset", "TradePlayerEnchantInset",
        "TradeRecipientEnchantInset", "TradePlayerInputMoneyInset", "TradeRecipientMoneyInset",
    }) do
        local panel = _G[name]
        if panel then
            SkinBase.StripTextures(panel)
            SkinBase.KillNineSlice(panel.NineSlice, true)
            SkinBase.CreateBackdrop(panel, sr, sg, sb, sa, r, g, b, a, 4)
        end
    end
    -- The recipient money frame already has an inset. Its native gold-edge
    -- sibling otherwise creates a second, slightly offset border inside it.
    SkinBase.ClampTextureHidden(_G.TradeRecipientMoneyBg, true)
    -- TradePlayerInputMoneyFrame is explicitly forbidden by Blizzard. Leave
    -- that entry and its children untouched so native money input stays safe.
    for _, name in ipairs({
        "TradeHighlightPlayer", "TradeHighlightRecipient", "TradeHighlightPlayerEnchant", "TradeHighlightRecipientEnchant",
    }) do
        local highlight = _G[name]
        if highlight then
            local side = name:find("Recipient", 1, true) and "Recipient" or "Player"
            local inset = _G["Trade" .. side .. (name:find("Enchant", 1, true) and "EnchantInset" or "ItemsInset")]
            if inset then
                highlight:ClearAllPoints()
                local px = SkinBase.GetPixelSize(highlight, 1)
                highlight:SetPoint("TOPLEFT", inset, "TOPLEFT", px, -px)
                highlight:SetPoint("BOTTOMRIGHT", inset, "BOTTOMRIGHT", -px, px)
            end
            SkinBase.StripTextures(highlight)
            SkinBase.CreateBackdrop(highlight, 0.2, 0.8, 0.3, 1, 0.2, 0.8, 0.3, 0.12, 4)
        end
    end
    for _, side in ipairs({ "Player", "Recipient" }) do
        for index = 1, _G.MAX_TRADE_ITEMS or 7 do StyleTradeItem(side, index) end
    end
    for _, name in ipairs({ "TradeFramePlayerNameText", "TradeFrameRecipientNameText" }) do
        SkinBase.SkinFontString(_G[name], { color = { 0.953, 0.957, 0.965, 1 } })
    end
    local overlay = frame.RecipientOverlay
    if overlay then
        SkinBase.ClampTextureHidden(overlay.portraitFrame, true)
        SkinBase.ClampTextureHidden(overlay.portrait, true)
    end
    SkinBase.SkinFrameText(_G.TradeRecipientMoneyFrame, { recurse = true })
    StyleTradeWarning()
    SkinBase.RefreshWidget(_G.TradeFrameCancelButton)
end

local function StyleItemUpgradeFrame(frame)
    if not IsSettingEnabled("skinItemUpgrade") or not frame then return end
    local title = frame.TitleText or (frame.TitleContainer and frame.TitleContainer.TitleText)
    SkinBase.SkinFontString(title, { color = { 1, 1, 1, 1 } })
    SkinBase.LockFontObject(title, { color = { 1, 1, 1, 1 } })
    for _, key in ipairs({ "TopBG", "BottomBG", "BottomBGShadow", "IdleGlow", "MicaFleckSheen" }) do
        SkinBase.SuppressArtwork(frame[key])
    end
    SkinBase.SuppressArtwork(frame.UpgradeButton and frame.UpgradeButton.Glow)
    local sr, sg, sb, sa, r, g, b, a = SkinBase.GetWindowColors()
    local slot = frame.UpgradeItemButton
    if slot then
        SkinBase.SuppressArtwork(slot.ButtonFrame)
        SkinBase.SuppressArtwork(slot.EmptySlotGlow)
        if slot.IconBorder then slot.IconBorder:SetAlpha(0) end
        local qr, qg, qb = sr, sg, sb
        local quality = frame.upgradeInfo and frame.upgradeInfo.displayQuality
        if frame.upgradeAnimationsInProgress and frame.targetUpgradeLevelInfo then
            quality = frame.targetUpgradeLevelInfo.displayQuality
        end
        if quality and quality > 1 and C_Item and C_Item.GetItemQualityColor then
            qr, qg, qb = C_Item.GetItemQualityColor(quality)
            qr, qg, qb = qr or sr, qg or sg, qb or sb
        end
        SkinBase.CreateBackdrop(slot, qr, qg, qb, sa, r, g, b, a, 4)
        SkinBase.GetBackdrop(slot):SetFrameLevel(math.max(0, slot:GetFrameLevel() - 1))
        SkinBase.RoundIconTexture(slot, slot.icon or slot.Icon)
    end
    local cost = frame.UpgradeCostFrame
    if cost then
        if cost.BGTex then cost.BGTex:SetAlpha(0) end
        SkinBase.CreateBackdrop(cost, sr, sg, sb, sa, r, g, b, a, 4)
        SkinBase.SkinFrameText(cost, { recurse = true })
    end
    local currencies = frame.PlayerCurrenciesBorder
    if currencies then
        SkinBase.StripTextures(currencies)
        SkinBase.KillNineSlice(currencies.NineSlice, true)
        SkinBase.CreateBackdrop(currencies, sr, sg, sb, sa, r, g, b, a, 4)
        local display = frame.PlayerCurrencies
        SkinBase.GetBackdrop(currencies):SetShown(display and display:IsShown())
        if display and not SkinBase.GetFrameData(display, "qUpgradeCurrencyVisibilityHooked") then
            display:HookScript("OnShow", function() StyleItemUpgradeFrame(frame) end)
            display:HookScript("OnHide", function() StyleItemUpgradeFrame(frame) end)
            SkinBase.SetFrameData(display, "qUpgradeCurrencyVisibilityHooked", true)
        end
    end
    SkinBase.SkinFrameText(frame.PlayerCurrencies, { recurse = true })
    SkinBase.SkinFrameText(frame.ItemInfo)
    SkinBase.SkinFontString(frame.MissingDescription, { color = { 0.953, 0.957, 0.965, 1 } })
    SkinBase.SkinFontString(frame.FrameErrorText, { fontOnly = true })
    for _, key in ipairs({ "LeftItemPreviewFrame", "RightItemPreviewFrame", "ItemHoverPreviewFrame" }) do
        local preview = frame[key]
        if preview then
            SkinBase.SkinWindow(preview, { noClose = true, noButtonFonts = true, radius = 4 })
            SkinBase.SkinFrameText(preview)
            if type(preview.GeneratePreviewTooltip) == "function"
                and not SkinBase.GetFrameData(preview, "qUpgradePreviewHooked") then
                hooksecurefunc(preview, "GeneratePreviewTooltip", function()
                    StyleItemUpgradeFrame(frame)
                end)
                SkinBase.SetFrameData(preview, "qUpgradePreviewHooked", true)
            end
        end
    end
    SkinBase.RefreshWidget(frame.UpgradeButton)
end

local function StyleSocketingFrame(frame)
    if not IsSettingEnabled("skinSocket") or not frame then return end
    SkinBase.StripTextures(frame)
    SkinBase.SkinFrameText(frame, { chrome = true, color = { 0.953, 0.957, 0.965, 1 } })
    local scroll = frame.ScrollFrame
    SkinBase.SkinTrimScrollBar(scroll and scroll.ScrollBar)
    local container = frame.SocketingContainer or frame
    local action = container.ApplySocketsButton or frame.ApplySocketsButton
    SkinBase.SkinButton(action, { strip = true, font = true })
    SkinBase.RefreshWidget(action)
    local sr, sg, sb, sa, r, g, b, a = SkinBase.GetWindowColors()
    for _, socket in ipairs(container.SocketFrames or {}) do
        local highlight = socket.GetHighlightTexture and socket:GetHighlightTexture()
        local pushed = socket.GetPushedTexture and socket:GetPushedTexture()
        for _, region in ipairs({ socket:GetRegions() }) do
            if region:GetObjectType() == "Texture" and region ~= socket.Icon and region ~= socket.Background
                and region ~= highlight and region ~= pushed then
                region:SetAlpha(0)
            end
        end
        SkinBase.CreateBackdrop(socket, sr, sg, sb, sa, r, g, b, a, 4)
        SkinBase.GetBackdrop(socket):SetFrameLevel(math.max(0, socket:GetFrameLevel() - 1))
        SkinBase.RoundIconTexture(socket, socket.Icon)
        local bracket = socket.BracketFrame
        SkinBase.SkinFontString(bracket and bracket.ColorText, { fontOnly = true })
    end
end

local function SkinStandardFrame(frame, settingKey)
    if not IsSettingEnabled(settingKey) then return end
    if not frame or SkinBase.IsSkinned(frame) then return end
    SkinBase.SkinWindow(frame)
    local controls = {
        skinDressUp = { "DressUpFrameCancelButton", "DressUpFrameResetButton" },
        skinTrade = { "TradeFrameTradeButton", "TradeFrameCancelButton" },
        skinTabard = { "TabardFrameAcceptButton", "TabardFrameCancelButton" },
        skinGuildRegistrar = { "GuildRegistrarFrameGoodbyeButton", "GuildRegistrarFrameCancelButton", "GuildRegistrarFramePurchaseButton" },
    }
    for _, name in ipairs(controls[settingKey] or {}) do
        if _G[name] then SkinBase.SkinButton(_G[name], { strip = true, font = true }) end
    end
    if settingKey == "skinDressUp" then
        StyleDressUpHeader(frame)
        if frame.HookScript then frame:HookScript("OnShow", function() StyleDressUpHeader(frame) end) end
        if type(frame.SetTitle) == "function" then
            hooksecurefunc(frame, "SetTitle", function() StyleDressUpHeader(frame) end)
        end
        SkinBase.SkinButton(frame.ResetButton, { strip = true, font = true })
        SkinBase.SkinButton(frame.LinkButton, { strip = true, font = true })
        SkinBase.SkinDropdown(frame.CustomSetDropdown, { skinArrow = true })
        local sets = frame.CustomSetDropdown
        SkinBase.SkinButton(sets and sets.SaveButton, { strip = true, font = true })
        for _, panel in pairs({ frame.CustomSetDetailsPanel, frame.SetSelectionPanel }) do
            SkinBase.StripTextures(panel)
            SkinBase.KillNineSlice(panel.NineSlice, true)
            local sr, sg, sb, sa, r, g, b, alpha = SkinBase.GetWindowColors()
            SkinBase.CreateBackdrop(panel, sr, sg, sb, sa, r, g, b, alpha, 8)
            SkinBase.SkinFrameText(panel, { recurse = true })
            if type(panel.Refresh) == "function" then
                hooksecurefunc(panel, "Refresh", function(self) SkinBase.SkinFrameText(self, { recurse = true }) end)
            end
        end
    elseif settingKey == "skinTabard" then
        StyleTabardFrame(frame)
        if frame.HookScript then frame:HookScript("OnShow", function() StyleTabardFrame(frame) end) end
        if type(_G.TabardFrame_UpdateButtons) == "function" then
            hooksecurefunc("TabardFrame_UpdateButtons", function() StyleTabardFrame(frame) end)
        end
    elseif settingKey == "skinTrade" then
        StyleTradeFrame(frame)
        if type(_G.TradeFrame_UpdatePlayerItem) == "function" then
            hooksecurefunc("TradeFrame_UpdatePlayerItem", function(index) StyleTradeItem("Player", index) end)
        end
        if type(_G.TradeFrame_UpdateTargetItem) == "function" then
            hooksecurefunc("TradeFrame_UpdateTargetItem", function(index) StyleTradeItem("Recipient", index) end)
        end
        if type(_G.TradeFrame_UpdateWarnings) == "function" then
            hooksecurefunc("TradeFrame_UpdateWarnings", StyleTradeWarning)
        end
    elseif settingKey == "skinItemUpgrade" then
        SkinBase.SkinButton(frame.UpgradeButton, { strip = true, font = true })
        local upgrade = frame.ItemInfo
        SkinBase.SkinDropdown(upgrade and upgrade.Dropdown, { skinArrow = true })
        StyleItemUpgradeFrame(frame)
        for _, method in ipairs({ "UpdateUpgradeItemInfo", "ApplyTargetUpgradeLevel", "PopulatePreviewFrames", "PlayUpgradedCelebration" }) do
            if type(frame[method]) == "function" then
                hooksecurefunc(frame, method, function() StyleItemUpgradeFrame(frame) end)
            end
        end
    elseif settingKey == "skinSocket" then
        StyleSocketingFrame(frame)
        local container = frame.SocketingContainer
        if container and type(container.Update) == "function" then
            hooksecurefunc(container, "Update", function() StyleSocketingFrame(frame) end)
        end
    elseif settingKey == "skinGuildRegistrar" then
        if frame ~= _G.PetitionFrame and _G.GuildRegistrarFrameEditBox then
            SkinBase.SkinEditBox(_G.GuildRegistrarFrameEditBox)
        end
        StyleRegistrarFrame(frame)
        if frame == _G.PetitionFrame then
            if type(_G.PetitionFrame_Update) == "function" then
                hooksecurefunc("PetitionFrame_Update", function() StyleRegistrarFrame(frame) end)
            end
        else
            for _, method in ipairs({ "GuildRegistrar_OnShow", "GuildRegistrar_ShowPurchaseFrame" }) do
                if type(_G[method]) == "function" then
                    hooksecurefunc(method, function() StyleRegistrarFrame(frame) end)
                end
            end
        end
    end
    SkinBase.MarkSkinned(frame)
end

local function SkinStandardFrameWhenShown(frame, settingKey)
    if not frame or not IsSettingEnabled(settingKey) or SkinBase.IsSkinned(frame) then return false end
    local callback = SkinBase.GetFrameData(frame, "qDeferredStandardSkin")
    if not callback then
        callback = function()
            if not IsSettingEnabled(settingKey) then return false end
            SkinStandardFrame(frame, settingKey)
        end
        SkinBase.SetFrameData(frame, "qDeferredStandardSkin", callback)
    end
    if not SkinBase.DeferUntilShown(frame, callback) then callback() end
end

local function register(key, getFrame, addons)
    local def = {
        refresh = function()
            local frame = getFrame()
            if not SkinBase.IsSkinned(frame) and key ~= "skinSocket" and key ~= "skinItemUpgrade" then
                SkinStandardFrameWhenShown(frame, key == "skinPetition" and "skinGuildRegistrar" or key)
                return
            end
            SkinBase.RefreshFrameBackdropColors(frame)
            if SkinBase.IsSkinned(frame) then
                if key == "skinSocket" then StyleSocketingFrame(frame)
                elseif key == "skinItemUpgrade" then StyleItemUpgradeFrame(frame)
                elseif key == "skinTrade" then StyleTradeFrame(frame)
                elseif key == "skinGuildRegistrar" or key == "skinPetition" then StyleRegistrarFrame(frame)
                elseif key == "skinTabard" then StyleTabardFrame(frame)
                elseif key == "skinDressUp" then StyleForeverDressUpBackground(frame) end
            end
        end,
        priority = 80,
        group = "skinning",
        importCategories = { "skinning", "theme" },
    }
    if SkinBase.RegisterSkinRefresh then
        SkinBase.RegisterSkinRefresh(key, def, {
            addons = addons,
            isLoaded = function()
                local frame = getFrame()
                return frame ~= nil and SkinBase.IsSkinned(frame)
            end,
        })
    elseif ns.Registry then
        ns.Registry:Register(key, def)
    end
end

register("skinDressUp", function() return _G.DressUpFrame end)
register("skinTrade", function() return _G.TradeFrame end)
register("skinItemUpgrade", function() return _G.ItemUpgradeFrame end, "Blizzard_ItemUpgradeUI")
register("skinSocket", function() return _G.ItemSocketingFrame end, "Blizzard_ItemSocketingUI")
register("skinTabard", function() return _G.TabardFrame end)
register("skinGuildRegistrar", function() return _G.GuildRegistrarFrame end)
register("skinPetition", function() return _G.PetitionFrame end)

local function CanStyleLegacyText(object)
    local root = _G.LegacySystemFrame
    if not IsSettingEnabled("skinLegacySystem") or not root or not object then return false end
    local owner = object
    while owner do
        if owner.IsForbidden and owner:IsForbidden() then return false end
        if owner == root then return true end
        owner = owner.GetParent and owner:GetParent()
    end
    return false
end

local function SkinLegacyText(frame)
    if not CanStyleLegacyText(frame) then return end
    SkinBase.SkinFrameText(frame, { recurse = true })
    SkinBase.LockFrameTextObjects(frame, 6, { fontOnly = true, guard = CanStyleLegacyText })
end

local function SkinLegacySideTabs()
    local frame = _G.LegacySystemFrame
    if not IsSettingEnabled("skinLegacySystem") or not frame
        or (frame.IsForbidden and frame:IsForbidden()) then return end
    for _, tab in ipairs(frame.Tabs or {}) do
        if tab.Icon and tab.SelectedTexture and tab:GetParent() == frame
            and not (tab.IsForbidden and tab:IsForbidden()) then
            SkinBase.ClampTextureHidden(tab.Background, true)
            SkinBase.ClampTextureHidden(tab.SelectedTexture, true)
            local r, g, b, a, br, bg, bb, ba = SkinBase.GetWindowColors()
            SkinBase.CreateBackdrop(tab, r, g, b, a, br, bg, bb, ba, 5)
            local chrome = SkinBase.GetBackdrop(tab)
            if chrome then chrome:SetFrameLevel(math.max(0, tab:GetFrameLevel() - 1)) end
            local ar, ag, ab = SkinBase.GetSkinColors()
            for _, key in ipairs({ "HighlightTexture", "TabGlow" }) do
                local texture = tab[key]
                if texture then
                    texture:SetColorTexture(ar, ag, ab, 0.08)
                    texture:ClearAllPoints()
                    texture:SetAllPoints(tab)
                    SkinBase.RoundIconTexture(tab, texture)
                end
            end
            local px = SkinBase.GetPixelSize(tab, 1)
            SkinBase.RefreshSideTabSelected(tab, tab.SelectedTexture:IsShown(), "LEFT", px, px)
            if not SkinBase.GetFrameData(tab, "qLegacySideTabHooked") then
                SkinBase.RegisterScaleRefresh(tab, "legacySideTab", SkinLegacySideTabs)
                hooksecurefunc(tab, "SetChecked", SkinLegacySideTabs)
                SkinBase.SetFrameData(tab, "qLegacySideTabHooked", true)
            end
        end
    end
end

local function SkinLegacyPageChrome()
    local frame = _G.LegacySystemFrame
    if not IsSettingEnabled("skinLegacySystem") or not frame
        or (frame.IsForbidden and frame:IsForbidden()) then return end
    for _, key in ipairs({ "RewardTrackPage", "ChallengesPage", "TreePage" }) do
        local page = frame[key]
        if page and not (page.IsForbidden and page:IsForbidden()) then
            SkinBase.ClampTextureHidden(page.Background, true)
            SkinBase.SkinDividerFrame(page.VerticalDivider, true, { refresh = SkinLegacyPageChrome })
        end
    end
end

local function SkinLegacyChallengePoints()
    local frame = _G.LegacySystemFrame
    local page = frame and frame.ChallengesPage
    local summary = page and page.LegacyChallengePointSummary
    local bar = summary and summary.PointsBar
    if not IsSettingEnabled("skinLegacySystem") or not frame or not page or not summary or not bar
        or (frame.IsForbidden and frame:IsForbidden())
        or (page.IsForbidden and page:IsForbidden())
        or (summary.IsForbidden and summary:IsForbidden())
        or (bar.IsForbidden and bar:IsForbidden()) then return end
    SkinBase.ClampTextureHidden(summary.ProgressBarBackground, true)
    SkinBase.ClampTextureHidden(bar.ProgressBarFrame, true)
    SkinBase.SkinStatusBar(bar, { backdrop = false })
    SkinBase.ApplyChromeBackdrop(bar, { radius = 6, withBackground = true })
    SkinBase.SkinFontString(bar.Text, { fontOnly = true })
    local shield = summary.Shield
    if shield and not (shield.IsForbidden and shield:IsForbidden()) then
        SkinBase.SkinFontString(shield.Points, { fontOnly = true })
    end
    if not SkinBase.GetFrameData(bar, "qLegacyChallengePointsHooked") and type(bar.Update) == "function" then
        hooksecurefunc(bar, "Update", SkinLegacyChallengePoints)
        SkinBase.SetFrameData(bar, "qLegacyChallengePointsHooked", true)
    end
end

local function SkinLegacyChallengeMeasurement()
    local frame = _G.LegacySystemFrame
    local page = frame and frame.ChallengesPage
    local list = page and page.DetailPane
    local box = list and list.ScrollBox
    local placeholder = _G.AchievementFrame and _G.AchievementFrame.PlaceholderHiddenDescription
    if not IsSettingEnabled("skinLegacySystem") or not frame or not page or not list or not box or not placeholder
        or list.buttonMixin ~= _G.LegacyChallengeTemplateMixin
        or (frame.IsForbidden and frame:IsForbidden())
        or (page.IsForbidden and page:IsForbidden())
        or (list.IsForbidden and list:IsForbidden())
        or (box.IsForbidden and box:IsForbidden())
        or (placeholder.IsForbidden and placeholder:IsForbidden()) then return end
    local view = box.GetView and box:GetView()
    if not view or type(view.GetElementExtentCalculator) ~= "function"
        or type(view.SetElementExtentCalculator) ~= "function" then return end
    local calculator = view:GetElementExtentCalculator()
    if type(calculator) ~= "function" then return end
    if not SkinBase.GetFrameData(placeholder, "qLegacyMeasurementHooked") then
        hooksecurefunc(placeholder, "SetFontObject", function(self, fontObject)
            local context = SkinBase.GetFrameData(self, "qLegacyMeasurementContext")
            if context and not context.applied and fontObject == "SystemFont_Shadow_Med1" then
                context.applied = true
                self:SetWidth(400)
                SkinBase.SkinFontString(self, { fontOnly = true })
            end
        end)
        SkinBase.SetFrameData(placeholder, "qLegacyMeasurementHooked", true)
    end
    local wrapper = SkinBase.GetFrameData(view, "qLegacyMeasurementCalculator")
    if calculator ~= wrapper then
        wrapper = function(dataIndex, elementData)
            if not IsSettingEnabled("skinLegacySystem") or _G.LegacySystemFrame ~= frame
                or frame.ChallengesPage ~= page or page.DetailPane ~= list
                or (frame.IsForbidden and frame:IsForbidden())
                or (page.IsForbidden and page:IsForbidden())
                or (list.IsForbidden and list:IsForbidden())
                or (box.IsForbidden and box:IsForbidden())
                or (placeholder.IsForbidden and placeholder:IsForbidden()) then
                return calculator(dataIndex, elementData)
            end
            local previous = SkinBase.GetFrameData(placeholder, "qLegacyMeasurementContext")
            local fontObject = placeholder:GetFontObject()
            local width = placeholder:GetWidth()
            SkinBase.SetFrameData(placeholder, "qLegacyMeasurementContext", {})
            local ok, extent = pcall(calculator, dataIndex, elementData)
            SkinBase.SetFrameData(placeholder, "qLegacyMeasurementContext", previous)
            placeholder:SetWidth(width)
            if not ok then
                if fontObject then placeholder:SetFontObject(fontObject) end
                error(extent, 0)
            end
            return extent
        end
        SkinBase.SetFrameData(view, "qLegacyMeasurementCalculator", wrapper)
    end
    view:SetElementExtentCalculator(wrapper)
    if type(view.GetDataProvider) == "function" and view:GetDataProvider() and type(box.Rebuild) == "function" then
        box:Rebuild(true)
    end
end

local function StyleLegacyCategoryRow(button)
    local frame = _G.LegacySystemFrame
    if not IsSettingEnabled("skinLegacySystem") or not frame or not button
        or (frame.IsForbidden and frame:IsForbidden())
        or (button.IsForbidden and button:IsForbidden()) then return end
    local notification = button.NotificationIcon
    local alpha = notification and notification:GetAlpha()
    SkinBase.SkinCategoryButton(button, {
        isSelected = function(row) return row.selected == true end,
        selectedTextColor = { 1, 1, 1, 1 },
        textColor = { 0.92, 0.92, 0.92, 1 },
    })
    if notification then notification:SetAlpha(alpha) end
    SkinBase.SkinHeaderToggle(button)
    SkinBase.ClampTextureHidden(button:GetNormalTexture(), true)
    SkinBase.ClampTextureHidden(button:GetHighlightTexture(), true)
    local backdrop = SkinBase.GetBackdrop(button)
    if backdrop then backdrop:SetFrameLevel(math.max(0, button:GetFrameLevel() - 1)) end
    SkinBase.RefreshWidget(button)
    SkinBase.RefreshCategorySelected(button)
    if not SkinBase.GetFrameData(button, "qLegacyCategoryHooked") then
        for _, method in ipairs({ "Init", "SetSelected" }) do
            if type(button[method]) == "function" then
                hooksecurefunc(button, method, StyleLegacyCategoryRow)
            end
        end
        if type(button.CheckHighlightTitle) == "function" then
            hooksecurefunc(button, "CheckHighlightTitle", function(row)
                if IsSettingEnabled("skinLegacySystem")
                    and not (frame.IsForbidden and frame:IsForbidden())
                    and not (row.IsForbidden and row:IsForbidden()) then
                    SkinBase.RefreshCategorySelected(row)
                end
            end)
        end
        SkinBase.SetFrameData(button, "qLegacyCategoryHooked", true)
    end
end

local function StyleLegacyChallengeCard(button)
    local frame = _G.LegacySystemFrame
    if not IsSettingEnabled("skinLegacySystem") or not frame or not button
        or (frame.IsForbidden and frame:IsForbidden())
        or (button.IsForbidden and button:IsForbidden()) then return end
    local list = frame.ChallengesPage and frame.ChallengesPage.DetailPane
    local owner = button:GetParent()
    local owned = false
    while owner do
        if owner == list then owned = true; break end
        owner = owner.GetParent and owner:GetParent()
    end
    if not owned then return end
    for _, key in ipairs({ "Background", "BackgroundTop", "BackgroundMiddle", "BackgroundBottom" }) do
        SkinBase.ClampTextureHidden(button[key], true)
    end
    local r, g, b, a = SkinBase.GetWindowColors()
    if button.IsSelected and button:IsSelected() then r, g, b, a = SkinBase.GetSkinColors() end
    local br, bg, bb, ba = SkinBase.GetDepthColor("SUBPANEL")
    SkinBase.CreateBackdrop(button, r, g, b, a, br, bg, bb, ba, 5)
    SkinBase.GetBackdrop(button):SetFrameLevel(math.max(0, button:GetFrameLevel() - 1))
    SkinBase.SkinFrameText(button, { recurse = true })
    local tracked = button.Tracked
    if tracked and not (tracked.IsForbidden and tracked:IsForbidden()) then
        SkinBase.SkinCheckBox(tracked, { belowChildren = true, useSkinColor = true })
    end
    local icon = button.Icon
    if icon and not (icon.IsForbidden and icon:IsForbidden()) and icon.texture then
        SkinBase.ClampTextureHidden(icon.frame, true)
        SkinBase.SkinIcon(icon.texture, { parent = icon, crop = false, radius = 4, border = { r, g, b, a } })
    end
    local shield = button.Shield
    if shield and not (shield.IsForbidden and shield:IsForbidden()) and shield.CheckBackground then
        shield.CheckBackground:SetColorTexture(br, bg, bb, ba)
        SkinBase.RoundIconTexture(shield, shield.CheckBackground)
    end
    SkinBase.RoundIconTexture(button, button.TitleBar)
    local selected = button.SelectedOverlay
    if selected then
        local ar, ag, ab = SkinBase.GetSkinColors()
        selected:SetColorTexture(ar, ag, ab, 0.08)
        SkinBase.RoundIconTexture(button, selected)
    end
    if not SkinBase.GetFrameData(button, "qLegacyCardHooked") then
        for _, method in ipairs({ "Init", "RefreshStateArt", "UpdateBackgroundForHeight", "Saturate", "Desaturate" }) do
            if type(button[method]) == "function" then hooksecurefunc(button, method, StyleLegacyChallengeCard) end
        end
        SkinBase.SetFrameData(button, "qLegacyCardHooked", true)
    end
end

local function StyleLegacyCriteria(criteria)
    local frame, objectives = _G.LegacySystemFrame, _G.LegacyChallengeObjectives
    if not IsSettingEnabled("skinLegacySystem") or not frame or not objectives or not criteria
        or criteria:GetParent() ~= objectives
        or (objectives.IsForbidden and objectives:IsForbidden())
        or (frame.IsForbidden and frame:IsForbidden())
        or (criteria.IsForbidden and criteria:IsForbidden()) then return end
    SkinBase.SkinFrameText(criteria, { recurse = true })
    local background = criteria.Background
    if background then
        local r, g, b, a = SkinBase.GetDepthColor("SUBPANEL")
        background:SetColorTexture(r, g, b, a)
        SkinBase.RoundIconTexture(criteria, background)
    end
    local bar = criteria.ProgressBar
    if bar and not (bar.IsForbidden and bar:IsForbidden()) then
        SkinBase.ClampTextureHidden(criteria.ProgressBarBackground, true)
        SkinBase.ClampTextureHidden(bar.ProgressBarFrame, true)
        SkinBase.SkinStatusBar(bar, { backdrop = false })
        SkinBase.ApplyChromeBackdrop(bar, { radius = 6, withBackground = true })
    end
    if not SkinBase.GetFrameData(criteria, "qLegacyCriteriaHooked") and type(criteria.Init) == "function" then
        hooksecurefunc(criteria, "Init", StyleLegacyCriteria)
        SkinBase.SetFrameData(criteria, "qLegacyCriteriaHooked", true)
    end
end

local function SkinLegacyObjectives()
    local frame, objectives = _G.LegacySystemFrame, _G.LegacyChallengeObjectives
    if not IsSettingEnabled("skinLegacySystem") or not frame or not objectives
        or (frame.IsForbidden and frame:IsForbidden())
        or (objectives.IsForbidden and objectives:IsForbidden()) then return end
    local pool = objectives.criteriaPool
    if pool and type(pool.EnumerateActive) == "function" then
        for criteria in pool:EnumerateActive() do StyleLegacyCriteria(criteria) end
    end
end

local function SkinLegacyTrackNavigation(page)
    local frame = _G.LegacySystemFrame
    if not IsSettingEnabled("skinLegacySystem") or not frame or not page or page ~= frame.RewardTrackPage
        or (frame.IsForbidden and frame:IsForbidden())
        or (page.IsForbidden and page:IsForbidden()) then return end
    local track = page.LegacyRewardProgressFrame
    if not track or (track.IsForbidden and track:IsForbidden()) then return end
    for _, key in ipairs({ "LeftButton", "RightButton", "JumpLeftButton", "JumpRightButton" }) do
        local button = track[key]
        if button and not (button.IsForbidden and button:IsForbidden()) then
            local right = key == "RightButton" or key == "JumpRightButton"
            local jump = key == "JumpLeftButton" and "«" or key == "JumpRightButton" and "»" or nil
            SkinBase.SkinNextPrevButton(button, right and "right" or "left", { inset = 2, size = 12, jump = jump })
            local glyph = SkinBase.GetFrameData(button, "nextPrevGlyph")
            if glyph then
                glyph:SetAlpha(button:IsEnabled() and 1 or 0.35)
            end
            SkinBase.RefreshWidget(button)
            if not SkinBase.GetFrameData(button, "qLegacyNavigationHooked") then
                for _, script in ipairs({ "OnEnable", "OnDisable" }) do
                    button:HookScript(script, function() SkinLegacyTrackNavigation(page) end)
                end
                SkinBase.SetFrameData(button, "qLegacyNavigationHooked", true)
            end
        end
    end
end

local function StyleLegacyRewardCard(button, actualLevel, displayLevel, selected)
    local frame = _G.LegacySystemFrame
    local page = frame and frame.RewardTrackPage
    local track = page and page.LegacyRewardProgressFrame
    local clip = track and track.ClipFrame
    if not IsSettingEnabled("skinLegacySystem") or not frame or not page or not track or not clip
        or not button or not button.GetParent or button:GetParent() ~= clip or not button.RewardCardBG
        or (frame.IsForbidden and frame:IsForbidden())
        or (page.IsForbidden and page:IsForbidden())
        or (track.IsForbidden and track:IsForbidden())
        or (clip.IsForbidden and clip:IsForbidden())
        or (button.IsForbidden and button:IsForbidden()) then return end
    if actualLevel ~= nil and displayLevel ~= nil then
        SkinBase.SetFrameData(button, "qLegacyRewardSelected", selected == true)
    end
    local isSelected = SkinBase.GetFrameData(button, "qLegacyRewardSelected")
    if isSelected == nil and track.GetCenterIndex and page.IsScrollingTrack then
        isSelected = page:IsScrollingTrack() and not track.moving and track:GetCenterIndex() == button.index
    end
    local r, g, b, a = SkinBase.GetWindowColors()
    local atlas = button.RewardCardBG:GetAtlas()
    if isSelected then
        r, g, b, a = SkinBase.GetSkinColors()
    elseif atlas and atlas == button.lastEarnedBackgroundFrameAtlas then
        r, g, b, a = 0.2, 0.7, 0.35, 1
    end
    SkinBase.ClampTextureHidden(button.RewardCardBG, true)
    local br, bg, bb, ba = SkinBase.GetDepthColor("SUBPANEL")
    SkinBase.CreateBackdrop(button, r, g, b, a, br, bg, bb, ba, 5)
    SkinBase.GetBackdrop(button):SetFrameLevel(math.max(0, button:GetFrameLevel() - 1))
    SkinBase.SkinFrameText(button, { recurse = true })
    SkinBase.ClampTextureHidden(button.IconBorder, true)
    for _, key in ipairs({ "Icon", "LevelSquare" }) do
        local texture = button[key]
        if texture then
            if key == "LevelSquare" then texture:SetColorTexture(br, bg, bb, ba) end
            SkinBase.SkinIcon(texture, { parent = button, crop = false, radius = 4, border = { r, g, b, a } })
        end
    end
    if not SkinBase.GetFrameData(button, "qLegacyRewardCardHooked") and type(button.Refresh) == "function" then
        hooksecurefunc(button, "Refresh", StyleLegacyRewardCard)
        if type(button.SetInfo) == "function" then
            hooksecurefunc(button, "SetInfo", function(self)
                SkinBase.SetFrameData(self, "qLegacyRewardSelected", nil)
            end)
        end
        SkinBase.SetFrameData(button, "qLegacyRewardCardHooked", true)
    end
end

local function SkinLegacyRewardCards(page)
    local track = page and page.LegacyRewardProgressFrame
    if track and type(track.GetElements) == "function" then
        for _, button in ipairs(track:GetElements() or {}) do StyleLegacyRewardCard(button) end
    end
end

local function SkinLegacyParagon(page)
    local frame = _G.LegacySystemFrame
    local track = page and page.LegacyRewardProgressFrame
    local clip = track and track.ClipFrame
    local paragon = clip and clip.ParagonLevelFrame
    if not IsSettingEnabled("skinLegacySystem") or not frame or page ~= frame.RewardTrackPage
        or not track or not clip or not paragon
        or (frame.IsForbidden and frame:IsForbidden())
        or (page.IsForbidden and page:IsForbidden())
        or (track.IsForbidden and track:IsForbidden())
        or (clip.IsForbidden and clip:IsForbidden())
        or (paragon.IsForbidden and paragon:IsForbidden()) then return end
    SkinBase.ClampTextureHidden(paragon.Divider, true)
    SkinBase.ClampTextureHidden(paragon.IconBorder, true)
    local r, g, b, a = SkinBase.GetWindowColors()
    local br, bg, bb, ba = SkinBase.GetDepthColor("SUBPANEL")
    local background = paragon.LabelBackground
    if background then
        SkinBase.ClampTextureHidden(background, true)
        SkinBase.CreateBackdrop(paragon, r, g, b, a, br, bg, bb, ba, 4)
        local chrome = SkinBase.GetBackdrop(paragon)
        chrome:ClearAllPoints()
        chrome:SetPoint("TOPLEFT", background, "TOPLEFT", 0, 0)
        chrome:SetPoint("BOTTOMRIGHT", background, "BOTTOMRIGHT", 0, 0)
        chrome:SetFrameLevel(math.max(0, paragon:GetFrameLevel() - 1))
    end
    SkinBase.SkinFrameText(paragon, { recurse = true })
    for _, key in ipairs({ "Icon", "LevelFrame" }) do
        local texture = paragon[key]
        if texture then
            if key == "LevelFrame" then texture:SetColorTexture(br, bg, bb, ba) end
            SkinBase.SkinIcon(texture, { parent = paragon, crop = false, radius = 4, border = { r, g, b, a } })
        end
    end
    local highlight = paragon.HighlightTexture
    if highlight then
        local ar, ag, ab = SkinBase.GetSkinColors()
        highlight:SetColorTexture(ar, ag, ab, 0.08)
        SkinBase.RoundIconTexture(paragon, highlight)
    end
    if not SkinBase.GetFrameData(track, "qLegacyParagonHooked") and type(track.Init) == "function" then
        hooksecurefunc(track, "Init", function() SkinLegacyParagon(page) end)
        SkinBase.SetFrameData(track, "qLegacyParagonHooked", true)
    end
end

local function SkinLegacyRewardTrack(page)
    local frame = _G.LegacySystemFrame
    if not IsSettingEnabled("skinLegacySystem") or not frame or not page or page ~= frame.RewardTrackPage
        or (frame.IsForbidden and frame:IsForbidden())
        or (page.IsForbidden and page:IsForbidden()) then return end
    SkinLegacyTrackNavigation(page)
    SkinLegacyRewardCards(page)
    SkinLegacyParagon(page)
    local bar = page.LegacyRewardProgressBar
    if not bar or (bar.IsForbidden and bar:IsForbidden()) then return end
    -- Preserve the object registered with the native scroll fade masks.
    SkinBase.SkinStatusBar(bar, { backdrop = false, fill = bar:GetStatusBarTexture() })
    SkinBase.ClampTextureHidden(page.ProgressBarBackground, true)
    SkinBase.ClampTextureHidden(bar.ProgressBarFrame, true)
    local sr, sg, sb, sa, br, bg, bb, ba = SkinBase.GetWindowColors()
    SkinBase.CreateBackdrop(bar, sr, sg, sb, sa, br, bg, bb, ba, 6)
    local chrome = SkinBase.GetBackdrop(bar)
    chrome:SetFrameLevel(math.max(0, bar:GetFrameLevel() - 1))
    local textures = page.progressBarMaskTextures
    if type(textures) == "table" then
        local registered = {}
        for _, texture in ipairs(textures) do registered[texture] = true end
        local track = page.LegacyRewardProgressFrame
        local mask = track and track.ClipFrame and track.ClipFrame.Mask
        for _, texture in ipairs({ chrome:GetRegions() }) do
            if texture:IsObjectType("Texture") and not registered[texture] then
                textures[#textures + 1] = texture
                if mask and page.progressBarMasked then texture:AddMaskTexture(mask) end
            end
        end
    end
end

local function StyleLegacyTreeSelector(button)
    local frame = _G.LegacySystemFrame
    local page = frame and frame.TreePage
    local panel = page and page.LegacyTreeSelectionPanel
    if not IsSettingEnabled("skinLegacySystem") or not frame or not page or not panel or not button
        or not panel.TreeSelections or button:GetParent() ~= panel.TreeSelections
        or (panel.TreeSelections.IsForbidden and panel.TreeSelections:IsForbidden())
        or (frame.IsForbidden and frame:IsForbidden())
        or (page.IsForbidden and page:IsForbidden())
        or (panel.IsForbidden and panel:IsForbidden())
        or (button.IsForbidden and button:IsForbidden()) then return end
    SkinBase.ClampTextureHidden(button.Background, true)
    SkinBase.ClampTextureHidden(button.Ring, true)
    SkinBase.ClampTextureHidden(button.SelectedGlow, true)
    local r, g, b, a = SkinBase.GetWindowColors()
    if button:GetChecked() then r, g, b, a = SkinBase.GetSkinColors() end
    local br, bg, bb, ba = SkinBase.GetDepthColor("SUBPANEL")
    SkinBase.CreateBackdrop(button, r, g, b, a, br, bg, bb, ba, 5)
    SkinBase.GetBackdrop(button):SetFrameLevel(math.max(0, button:GetFrameLevel() - 1))
    SkinBase.SkinFrameText(button, { recurse = true })
    local highlight = button.HighlightTexture
    if highlight then
        local ar, ag, ab = SkinBase.GetSkinColors()
        highlight:SetColorTexture(ar, ag, ab, 0.08)
        highlight:ClearAllPoints()
        highlight:SetAllPoints(button)
        SkinBase.RoundIconTexture(button, highlight)
    end
    if not SkinBase.GetFrameData(button, "qLegacyTreeSelectorHooked") then
        for _, method in ipairs({ "SetupLegacyTreeButton", "RefreshSelectionVisuals", "SetEnabledState" }) do
            if type(button[method]) == "function" then hooksecurefunc(button, method, StyleLegacyTreeSelector) end
        end
        SkinBase.SetFrameData(button, "qLegacyTreeSelectorHooked", true)
    end
end

local function SkinLegacyTreeSelectors()
    local frame = _G.LegacySystemFrame
    local page = frame and frame.TreePage
    local panel = page and page.LegacyTreeSelectionPanel
    if not IsSettingEnabled("skinLegacySystem") or not frame or not page or not panel
        or (frame.IsForbidden and frame:IsForbidden())
        or (page.IsForbidden and page:IsForbidden())
        or (panel.IsForbidden and panel:IsForbidden()) then return end
    for _, button in ipairs(panel.treeButtons or {}) do StyleLegacyTreeSelector(button) end
    if not SkinBase.GetFrameData(panel, "qLegacyTreeSelectionHooked") then
        for _, method in ipairs({ "RefreshTreeButtons", "UpdateSelection" }) do
            if type(panel[method]) == "function" then hooksecurefunc(panel, method, SkinLegacyTreeSelectors) end
        end
        SkinBase.SetFrameData(panel, "qLegacyTreeSelectionHooked", true)
    end
end

local function SkinLegacyPointSummary()
    local frame = _G.LegacySystemFrame
    local page = frame and frame.TreePage
    local summary = page and page.LegacyTreePointSummary
    if not IsSettingEnabled("skinLegacySystem") or not frame or not page or not summary
        or (frame.IsForbidden and frame:IsForbidden())
        or (page.IsForbidden and page:IsForbidden())
        or (summary.IsForbidden and summary:IsForbidden()) then return end
    local border = summary.Border
    if border then
        SkinBase.ClampTextureHidden(border, true)
        local sr, sg, sb, sa, br, bg, bb, ba = SkinBase.GetWindowColors()
        SkinBase.CreateBackdrop(summary, sr, sg, sb, sa, br, bg, bb, ba, 4)
        local chrome = SkinBase.GetBackdrop(summary)
        chrome:ClearAllPoints()
        chrome:SetPoint("TOPLEFT", border, "TOPLEFT", 0, 0)
        chrome:SetPoint("BOTTOMRIGHT", border, "BOTTOMRIGHT", 0, 0)
        chrome:SetFrameLevel(math.max(0, summary:GetFrameLevel() - 1))
    end
    SkinBase.SkinFontString(summary.AvailablePointsLabel, { fontOnly = true })
    local shield = summary.Shield
    if shield and not (shield.IsForbidden and shield:IsForbidden()) then
        SkinBase.SkinFontString(shield.Points, { fontOnly = true })
    end
    if not SkinBase.GetFrameData(summary, "qLegacyPointSummaryHooked") and type(summary.RefreshText) == "function" then
        hooksecurefunc(summary, "RefreshText", SkinLegacyPointSummary)
        SkinBase.SetFrameData(summary, "qLegacyPointSummaryHooked", true)
    end
end

local function SkinLegacySpentPoints(tree)
    local frame = _G.LegacySystemFrame
    if not IsSettingEnabled("skinLegacySystem") or not frame or not tree
        or not frame.TreePage or tree ~= frame.TreePage.LegacyTreeTraitPanel
        or (frame.IsForbidden and frame:IsForbidden())
        or (tree.IsForbidden and tree:IsForbidden()) then return end
    local points = tree.SpentPointsFrame
    if not points or (points.IsForbidden and points:IsForbidden()) then return end
    SkinBase.ClampTextureHidden(points.Background, true)
    local sr, sg, sb, sa, br, bg, bb, ba = SkinBase.GetWindowColors()
    SkinBase.CreateBackdrop(points, sr, sg, sb, sa, br, bg, bb, ba, 4)
    SkinBase.GetBackdrop(points):SetFrameLevel(math.max(0, points:GetFrameLevel() - 1))
    SkinBase.SkinFontString(points.Text, { fontOnly = true })
end

local function SkinLegacySelectedTreeIcon(tree)
    local frame = _G.LegacySystemFrame
    local page = frame and frame.TreePage
    local icon = tree and tree.SelectedTreeIcon
    if not IsSettingEnabled("skinLegacySystem") or not frame or not page or not tree
        or tree ~= page.LegacyTreeTraitPanel or not icon
        or (frame.IsForbidden and frame:IsForbidden())
        or (page.IsForbidden and page:IsForbidden())
        or (tree.IsForbidden and tree:IsForbidden())
        or (icon.IsForbidden and icon:IsForbidden()) then return end
    SkinBase.ClampTextureHidden(icon.Ring, true)
    local sr, sg, sb, sa, br, bg, bb, ba = SkinBase.GetWindowColors()
    SkinBase.CreateBackdrop(icon, sr, sg, sb, sa, br, bg, bb, ba, 5)
    SkinBase.GetBackdrop(icon):SetFrameLevel(math.max(0, icon:GetFrameLevel() - 1))
    SkinBase.SkinFontString(icon.SelectedTreeLabel, { fontOnly = true })
    for _, key in ipairs({ "HighlightTexture", "CheckedTexture" }) do
        local texture = icon[key]
        if texture then
            local r, g, b = SkinBase.GetSkinColors()
            texture:SetColorTexture(r, g, b, key == "HighlightTexture" and 0.08 or 0.12)
            texture:ClearAllPoints()
            texture:SetAllPoints(icon)
            SkinBase.RoundIconTexture(icon, texture)
        end
    end
    if not SkinBase.GetFrameData(icon, "qLegacySelectedTreeIconHooked") then
        for _, method in ipairs({ "SetIconAtlas", "SetEnabledState", "UpdateHighlightTexture", "OnMouseDown", "OnMouseUp" }) do
            if type(icon[method]) == "function" then
                hooksecurefunc(icon, method, function() SkinLegacySelectedTreeIcon(tree) end)
            end
        end
        SkinBase.SetFrameData(icon, "qLegacySelectedTreeIconHooked", true)
    end
end

local function SkinLegacyTreeControls(tree)
    local frame = _G.LegacySystemFrame
    if not IsSettingEnabled("skinLegacySystem") or not frame or not tree
        or not frame.TreePage or tree ~= frame.TreePage.LegacyTreeTraitPanel
        or (frame.IsForbidden and frame:IsForbidden())
        or (tree.IsForbidden and tree:IsForbidden()) then return end
    for _, key in ipairs({ "ApplyButton", "UndoButton", "ResetButton" }) do
        local button = tree[key]
        if button and not (button.IsForbidden and button:IsForbidden()) then
            local icon = button.Icon
            local alpha = icon and icon:GetAlpha()
            SkinBase.SkinButton(button, { strip = true, font = key == "ApplyButton", belowChildren = true })
            if icon then icon:SetAlpha(alpha) end
            SkinBase.RefreshWidget(button)
        end
    end
    SkinLegacySelectedTreeIcon(tree)
    SkinLegacySpentPoints(tree)
    if not SkinBase.GetFrameData(tree, "qLegacySpentPointsHooked") and type(tree.UpdateTreeCurrencyInfo) == "function" then
        hooksecurefunc(tree, "UpdateTreeCurrencyInfo", SkinLegacySpentPoints)
        SkinBase.SetFrameData(tree, "qLegacySpentPointsHooked", true)
    end
    if not SkinBase.GetFrameData(tree, "qLegacyTreeControlsHooked") and type(tree.UpdateConfigButtonsState) == "function" then
        hooksecurefunc(tree, "UpdateConfigButtonsState", SkinLegacyTreeControls)
        SkinBase.SetFrameData(tree, "qLegacyTreeControlsHooked", true)
    end
end

local function SkinLegacySystem()
    local frame = _G.LegacySystemFrame
    if not IsSettingEnabled("skinLegacySystem") or not frame or SkinBase.IsSkinned(frame)
        or (frame.IsForbidden and frame:IsForbidden()) then return end
    SkinBase.SkinWindow(frame, { depth = 6 })
    SkinLegacySideTabs()
    for _, page in ipairs(frame.Pages or {}) do SkinLegacyText(page) end
    SkinLegacyPageChrome()
    SkinLegacyChallengePoints()
    SkinLegacyObjectives()
    local objectives = _G.LegacyChallengeObjectives
    if objectives and type(objectives.Display) == "function" then
        hooksecurefunc(objectives, "Display", SkinLegacyObjectives)
    end
    local rewards = frame.RewardTrackPage
    SkinLegacyRewardTrack(rewards)
    if rewards then
        for _, method in ipairs({ "SetupRewardTrack", "SetupProgressDetails" }) do
            if type(rewards[method]) == "function" then
                hooksecurefunc(rewards, method, function(page)
                    if method == "SetupRewardTrack" then SkinLegacyText(page) end
                    SkinLegacyRewardTrack(page)
                end)
            end
        end
    end
    local challenges = frame.ChallengesPage
    if challenges then
        for _, key in ipairs({ "CategoryList", "DetailPane" }) do
            local list = challenges[key]
            if list then
                SkinBase.HookScrollBoxRowFonts(list.ScrollBox, 5)
                SkinBase.SkinTrimScrollBar(list.ScrollBar)
            end
        end
        if challenges.DetailPane then
            SkinLegacyChallengeMeasurement()
            SkinBase.HookScrollBoxAcquired(challenges.DetailPane.ScrollBox, StyleLegacyChallengeCard)
        end
        if challenges.CategoryList then
            SkinBase.HookScrollBoxAcquired(challenges.CategoryList.ScrollBox, StyleLegacyCategoryRow)
            SkinBase.SkinEditBox(challenges.CategoryList.SearchBox)
            SkinBase.SkinDropdown(challenges.CategoryList.FilterDropdown)
        end
    end
    SkinLegacyTreeSelectors()
    SkinLegacyPointSummary()
    local tree = frame.TreePage and frame.TreePage.LegacyTreeTraitPanel
    if tree then
        SkinLegacyTreeControls(tree)
        SkinBase.SkinEditBox(tree.SearchBox)
        local event = TalentFrameBaseMixin and TalentFrameBaseMixin.Event
            and TalentFrameBaseMixin.Event.TalentButtonAcquired
        if tree.RegisterCallback and event then
            tree:RegisterCallback(event, function(_, button)
                local page = frame.TreePage
                if not IsSettingEnabled("skinLegacySystem") or _G.LegacySystemFrame ~= frame
                    or not page or page.LegacyTreeTraitPanel ~= tree or not button
                    or (frame.IsForbidden and frame:IsForbidden())
                    or (page.IsForbidden and page:IsForbidden())
                    or (tree.IsForbidden and tree:IsForbidden())
                    or (button.IsForbidden and button:IsForbidden()) then return end
                local owner = button:GetParent()
                while owner do
                    if owner == tree then SkinLegacyText(button); return end
                    owner = owner.GetParent and owner:GetParent()
                end
            end, frame)
        end
    end
    SkinBase.MarkSkinned(frame)
end

local legacySystemRefreshDef = {
    refresh = function()
        local frame = _G.LegacySystemFrame
        if not IsSettingEnabled("skinLegacySystem") or not frame or not SkinBase.IsSkinned(frame)
            or (frame.IsForbidden and frame:IsForbidden()) then return end
        SkinBase.RefreshFrameBackdropColors(frame)
        SkinLegacySideTabs()
        for _, page in ipairs(frame.Pages or {}) do SkinLegacyText(page) end
        SkinLegacyPageChrome()
        SkinLegacyChallengePoints()
        SkinLegacyObjectives()
        SkinLegacyRewardTrack(frame.RewardTrackPage)
        local category = frame.ChallengesPage and frame.ChallengesPage.CategoryList
        if category then
            SkinBase.ForEachScrollBoxFrame(category.ScrollBox, StyleLegacyCategoryRow)
            SkinBase.RefreshWidget(category.SearchBox)
            SkinBase.RefreshWidget(category.FilterDropdown)
        end
        local detail = frame.ChallengesPage and frame.ChallengesPage.DetailPane
        if detail then
            SkinLegacyChallengeMeasurement()
            SkinBase.ForEachScrollBoxFrame(detail.ScrollBox, StyleLegacyChallengeCard)
        end
        SkinLegacyTreeSelectors()
        SkinLegacyPointSummary()
        local tree = frame.TreePage and frame.TreePage.LegacyTreeTraitPanel
        if tree then
            SkinLegacyTreeControls(tree)
            SkinBase.RefreshWidget(tree.SearchBox)
        end
    end,
    priority = 80,
    group = "skinning",
    importCategories = { "skinning", "theme" },
}
if SkinBase.RegisterSkinRefresh then
    SkinBase.RegisterSkinRefresh("skinLegacySystem", legacySystemRefreshDef, {
        addons = "Blizzard_LegacySystem",
        isLoaded = function()
            return _G.LegacySystemFrame ~= nil and SkinBase.IsSkinned(_G.LegacySystemFrame)
        end,
    })
elseif ns.Registry then
    ns.Registry:Register("skinLegacySystem", legacySystemRefreshDef)
end

SkinBase.OnAddOnLoaded("Blizzard_LegacySystem", SkinLegacySystem, 0)

local function StyleStableSlot(slot)
    local frame = _G.PetStableFrame
    if not IsSettingEnabled("skinStable") or not frame or not slot
        or (frame.IsForbidden and frame:IsForbidden())
        or (slot.IsForbidden and slot:IsForbidden()) then return end
    local name = slot:GetName()
    local icon = name and _G[name .. "IconTexture"]
    if not icon then return end
    local r, g, b, a = SkinBase.GetWindowColors()
    local background = slot.background
    if background and background.GetVertexColor then
        local nr, ng, nb = background:GetVertexColor()
        if nr == 1 and ng == 0.1 and nb == 0.1 then r, g, b, a = nr, ng, nb, 1 end
    end
    SkinBase.SkinIcon(icon, { parent = slot, crop = false, radius = 4, border = { r, g, b, a } })
    SkinBase.ClampTextureHidden(background, true)
    SkinBase.ClampTextureHidden(slot:GetNormalTexture(), true)
    for _, method in ipairs({ "GetHighlightTexture", "GetCheckedTexture", "GetPushedTexture" }) do
        local texture = slot[method] and slot[method](slot)
        if texture then
            texture:SetColorTexture(1, 1, 1, method == "GetHighlightTexture" and 0.12 or 0.2)
            texture:ClearAllPoints()
            texture:SetAllPoints(icon)
            SkinBase.RoundIconTexture(slot, texture)
        end
    end
    if not SkinBase.GetFrameData(slot, "qStableSlotHooked") and type(slot.Update) == "function" then
        hooksecurefunc(slot, "Update", StyleStableSlot)
        SkinBase.SetFrameData(slot, "qStableSlotHooked", true)
    end
end

local function StyleStableSlots()
    for _, name in ipairs({ "PetStableCurrentPet", "PetStableStabledPet1", "PetStableStabledPet2" }) do
        StyleStableSlot(_G[name])
    end
end

local function StyleStableModelControls()
    local frame = _G.PetStableFrame
    if not IsSettingEnabled("skinStable") or not frame
        or (frame.IsForbidden and frame:IsForbidden()) then return end
    local scene = frame.modelScene
    local controls = scene and scene.ControlFrame
    if not controls or (scene.IsForbidden and scene:IsForbidden())
        or (controls.IsForbidden and controls:IsForbidden()) then return end
    for _, key in ipairs({ "zoomInButton", "zoomOutButton", "rotateLeftButton", "rotateRightButton", "resetButton" }) do
        local button = controls[key]
        if button and not (button.IsForbidden and button:IsForbidden()) then
            local icon = button.Icon
            local alpha = icon and icon:GetAlpha()
            SkinBase.SkinButton(button, { strip = true, font = false, belowChildren = true })
            if icon then icon:SetAlpha(alpha) end
            SkinBase.RefreshWidget(button)
        end
    end
end

local function StyleStableFooter()
    local frame = _G.PetStableFrame
    if not IsSettingEnabled("skinStable") or not frame
        or (frame.IsForbidden and frame:IsForbidden()) then return end
    for _, name in ipairs({ "PetStableMoneyFrame", "PetStableCostMoneyFrame" }) do
        local money = _G[name]
        if money and not (money.IsForbidden and money:IsForbidden()) then
            SkinBase.SkinFrameText(money, { recurse = true })
            SkinBase.LockFrameTextObjects(money, 2)
            local border = money.Border
            if border and not (border.IsForbidden and border:IsForbidden()) then
                for _, key in ipairs({ "Left", "Right", "Middle" }) do
                    SkinBase.ClampTextureHidden(border[key], true)
                end
                SkinBase.ApplyChromeBackdrop(border, { radius = 4, withBackground = true })
                border:SetFrameLevel(money:GetFrameLevel())
            end
        end
    end
end

local function StyleStableArtwork()
    local frame = _G.PetStableFrame
    if not IsSettingEnabled("skinStable") or not frame
        or (frame.IsForbidden and frame:IsForbidden()) then return end
    if frame.GetRegions then
        for _, region in ipairs({ frame:GetRegions() }) do
            local atlas = region.GetAtlas and region:GetAtlas()
            if atlas == "ui-stables-footer-bg" or atlas == "ui-stables-subheader-bg" then
                SkinBase.ClampTextureHidden(region, true)
            end
        end
    end
    if frame.insideFrameBottom then SkinBase.ClampTextureHidden(frame.insideFrameBottom, true) end
    for _, key in ipairs({ "TopDividerFrame", "BottomDividerFrame" }) do
        local divider = frame[key]
        if divider then SkinBase.ClampTextureHidden(divider.horzDivider, true) end
    end
end

local function SkinStable()
    if not (ns.Client and ns.Client.isForever) then return end
    if not IsSettingEnabled("skinStable") then return false end
    local frame = _G.PetStableFrame
    if not frame or SkinBase.IsSkinned(frame)
        or (frame.IsForbidden and frame:IsForbidden()) then return end
    if SkinBase.DeferUntilShown and SkinBase.DeferUntilShown(frame, SkinStable) then
        return
    end
    SkinBase.SkinWindow(frame, { noButtonFonts = true })
    SkinBase.SkinFrameText(frame, { recurse = true })
    SkinBase.LockFrameTextObjects(frame, 4)
    SkinBase.SkinButton(frame.purchaseButton, { font = true })
    StyleStableSlots()
    StyleStableModelControls()
    StyleStableFooter()
    StyleStableArtwork()
    if frame.modelScene and frame.modelScene.Inset then
        SkinBase.KillNineSlice(frame.modelScene.Inset.NineSlice, true)
    end
    SkinBase.MarkSkinned(frame)
end

local stableRefreshDef = {
    refresh = function()
        local frame = _G.PetStableFrame
        if not IsSettingEnabled("skinStable") or not frame or not SkinBase.IsSkinned(frame)
            or (frame.IsForbidden and frame:IsForbidden()) then return end
        SkinBase.RefreshFrameBackdropColors(frame)
        SkinBase.RefreshWidget(frame.purchaseButton)
        StyleStableSlots()
        StyleStableModelControls()
        StyleStableFooter()
        StyleStableArtwork()
    end,
    priority = 80,
    group = "skinning",
    importCategories = { "skinning", "theme" },
}
if SkinBase.RegisterSkinRefresh then
    SkinBase.RegisterSkinRefresh("skinStable", stableRefreshDef, {
        addons = "Blizzard_StableUI",
        isLoaded = function()
            return _G.PetStableFrame ~= nil and SkinBase.IsSkinned(_G.PetStableFrame)
        end,
    })
elseif ns.Registry then
    ns.Registry:Register("skinStable", stableRefreshDef)
end

SkinBase.OnAddOnLoaded("Blizzard_StableUI", SkinStable, 0)

if ns.SkinDispatcher then
    SkinBase.OnAddOnLoaded("Blizzard_UIPanels_Game", function()
        SkinStandardFrameWhenShown(_G.DressUpFrame, "skinDressUp")
    end, 0, { settingKey = "skinDressUp" })
    SkinBase.OnAddOnLoaded("Blizzard_UIPanels_Game", function()
        SkinStandardFrameWhenShown(_G.TradeFrame, "skinTrade")
    end, 0, { settingKey = "skinTrade" })
    SkinBase.OnAddOnLoaded("Blizzard_UIPanels_Game", function()
        SkinStandardFrameWhenShown(_G.TabardFrame, "skinTabard")
    end, 0, { settingKey = "skinTabard" })
    SkinBase.OnAddOnLoaded("Blizzard_UIPanels_Game", function()
        SkinStandardFrameWhenShown(_G.GuildRegistrarFrame, "skinGuildRegistrar")
        SkinStandardFrameWhenShown(_G.PetitionFrame, "skinGuildRegistrar")
    end, 0, { settingKey = "skinGuildRegistrar" })
else
    SkinBase.OnAddOnLoaded("Blizzard_UIPanels_Game", function()
        SkinStandardFrameWhenShown(_G.DressUpFrame, "skinDressUp")
        SkinStandardFrameWhenShown(_G.TradeFrame, "skinTrade")
        SkinStandardFrameWhenShown(_G.TabardFrame, "skinTabard")
        SkinStandardFrameWhenShown(_G.GuildRegistrarFrame, "skinGuildRegistrar")
        SkinStandardFrameWhenShown(_G.PetitionFrame, "skinGuildRegistrar")
    end, 0)
end

SkinBase.OnAddOnLoaded("Blizzard_ItemUpgradeUI", function()
    SkinStandardFrame(_G.ItemUpgradeFrame, "skinItemUpgrade")
end, 0)

SkinBase.OnAddOnLoaded("Blizzard_ItemSocketingUI", function()
    SkinStandardFrame(_G.ItemSocketingFrame, "skinSocket")
end, 0)

local mirrorTimers = ns.Helpers.CreateStateTable()

local function StyleMirrorTimer(frame, legacy)
    if ns.IsSkinningEnabled and not ns.IsSkinningEnabled() then return end
    if not IsSettingEnabled("skinMirrorTimers") or not frame then return end
    local name = legacy and frame:GetName()
    local bar = frame.StatusBar or (name and _G[name .. "StatusBar"])
    local text = frame.Text or (name and _G[name .. "Text"])
    if not bar then return end
    mirrorTimers[frame] = legacy or false
    SkinBase.SkinStatusBar(bar, { backdrop = false, preserveColor = legacy })
    SkinBase.SkinFontString(text, { color = { 0.953, 0.957, 0.965, 1 } })
    for _, region in ipairs({ frame:GetRegions() }) do
        if region:IsObjectType("Texture") then
            local atlas = region.GetAtlas and region:GetAtlas()
            if legacy or region == frame.Border or region == frame.TextBorder
                or (atlas and atlas:lower() == "ui-castingbar-background") then
                region:SetAlpha(0)
            end
        end
    end
    local backdrop = SkinBase.GetFrameData(frame, "backdrop")
    if not backdrop then
        backdrop = CreateFrame("Frame", nil, frame, "BackdropTemplate")
        backdrop:SetAllPoints(frame)
        backdrop:SetFrameLevel(math.max(0, bar:GetFrameLevel() - 1))
        backdrop:EnableMouse(false)
        SkinBase.SetFrameData(frame, "backdrop", backdrop)
    end
    local sr, sg, sb, sa, r, g, b, a = SkinBase.GetWindowColors()
    SkinBase.ApplyChromeBackdrop(backdrop, { radius = 6, borderPixels = 1, withBackground = true })
    ns.Helpers.SetFrameBackdropColor(backdrop, r, g, b, a)
    ns.Helpers.SetFrameBackdropBorderColor(backdrop, sr, sg, sb, sa)
end

local function RefreshMirrorTimers()
    for frame, legacy in pairs(mirrorTimers) do StyleMirrorTimer(frame, legacy) end
end

local function StyleVisibleLegacyMirrorTimers()
    if type(_G.MirrorTimer_Show) ~= "function" then return end
    for index = 1, _G.MIRRORTIMER_NUMTIMERS or 3 do
        local frame = _G["MirrorTimer" .. index]
        if frame and frame.IsShown and frame:IsShown() then
            StyleMirrorTimer(frame, true)
        end
    end
end

local function StyleVisibleMirrorTimers()
    if ns.IsSkinningEnabled and not ns.IsSkinningEnabled() then return end
    if not IsSettingEnabled("skinMirrorTimers") then return end
    local container = _G.MirrorTimerContainer
    for _, frame in ipairs(container and container.mirrorTimers or {}) do
        if frame.IsShown and frame:IsShown() then
            StyleMirrorTimer(frame, false)
        end
    end
    StyleVisibleLegacyMirrorTimers()
end

SkinBase.OnAddOnLoaded("Blizzard_MirrorTimer", function()
    if not IsSettingEnabled("skinMirrorTimers") then return false end
    local container = _G.MirrorTimerContainer
    for _, frame in ipairs(container and container.mirrorTimers or {}) do
        if not SkinBase.GetFrameData(frame, "qMirrorHooked") then
            if frame.Setup then
                hooksecurefunc(frame, "Setup", function(self)
                    StyleMirrorTimer(self, false)
                end)
            end
            if frame.HookScript then
                frame:HookScript("OnShow", function(self)
                    StyleMirrorTimer(self, false)
                end)
            end
            SkinBase.SetFrameData(frame, "qMirrorHooked", true)
        end
    end
    if type(_G.MirrorTimer_Show) == "function" and not SkinBase.GetFrameData(SkinBase, "qClassicMirrorHooked") then
        hooksecurefunc("MirrorTimer_Show", StyleVisibleLegacyMirrorTimers)
        SkinBase.SetFrameData(SkinBase, "qClassicMirrorHooked", true)
    end
    StyleVisibleMirrorTimers()
end, 0)
if ns.SkinDispatcher and type(ns.SkinDispatcher.RegisterHudActivator) == "function" then
    ns.SkinDispatcher:RegisterHudActivator("mirrorTimers", function(masterOn)
        if masterOn then
            StyleVisibleMirrorTimers()
        end
    end)
end
local mirrorTimersRefreshDef = {
    refresh = RefreshMirrorTimers,
    priority = 80,
    group = "skinning",
    importCategories = { "skinning", "theme" },
}
if SkinBase.RegisterSkinRefresh then
    SkinBase.RegisterSkinRefresh("skinMirrorTimers", mirrorTimersRefreshDef, {
        addons = "Blizzard_MirrorTimer",
        isLoaded = function() return next(mirrorTimers) ~= nil end,
    })
elseif ns.Registry then
    ns.Registry:Register("skinMirrorTimers", mirrorTimersRefreshDef)
end

-- Calendar owns the date grid, selection locks and event banners. Keep the
-- native textures addressable when Blizzard rebuilds the month.
-- Keep the native HIGHLIGHT layer and alpha for hover and LockHighlight.
local function SkinCalendarHighlight(button, r, g, b, inset, blend)
    local highlight = button and button:GetHighlightTexture()
    if not highlight then return end
    highlight:SetColorTexture(r, g, b, 0.36)
    highlight:SetBlendMode(blend or "BLEND")
    if inset then
        SkinBase.SetInsetPixelPoints(highlight, button, inset)
    else
        highlight:ClearAllPoints()
        highlight:SetAllPoints(button)
    end
end

local inviteColumns = { "Name", "Class", "Status" }
local function SkinCalendarInviteRow(row)
    -- The native locked highlight draws over the class and status text.
    local r, g, b = SkinBase.GetAccentColor()
    SkinCalendarHighlight(row, r, g, b, nil, "ADD")
    SkinBase.LockPooledRowText(row, 1)
    -- Blizzard moves the left anchor for moderators. Bound the other end
    -- to the class column so the name also adapts when the scrollbar appears.
    if row.Name and row.Class then
        row.Name:SetWidth(0)
        row.Name:SetPoint("RIGHT", row.Class, "LEFT", -6, 0)
    end
    for _, column in ipairs(inviteColumns) do
        local label = row[column]
        if label then
            SkinBase.LayoutSingleLine(label)
            label:SetTextColor(SkinBase.ReadableTextRGB(label:GetTextColor()))
        end
    end
end

local function SkinCalendarInvites(prefix, list)
    if list.SetBackdrop then list:SetBackdrop(nil) end
    SkinBase.SkinListContainer(list, SkinCalendarInviteRow)
    SkinBase.ApplyChromeBackdrop(list, { radius = 4, withBackground = true })
    for _, column in ipairs(inviteColumns) do
        SkinBase.SkinColumnHeader(_G[prefix.."InviteList"..column.."SortButton"])
    end
    -- The view dialog moves this texture when the RSVP controls change.
    local divider = _G[prefix.."Divider"]
    if divider then
        SkinBase.ClampTextureHidden(divider, true)
        local line = SkinBase.GetFrameData(list, "inviteDivider")
        if not line then
            line = divider:GetParent():CreateTexture(nil, "ARTWORK")
            line:SetPoint("LEFT", divider, "LEFT")
            line:SetPoint("RIGHT", divider, "RIGHT")
            SkinBase.SetFrameData(list, "inviteDivider", line)
        end
        SkinBase.StyleDivider(line, false, SkinBase.GetAccentColor())
    end
end

local function SkinCalendarClasses()
    local container = _G.CalendarClassButtonContainer
    if not container then return end
    for i = 1, #(_G.CLASS_SORT_ORDER or {}) do
        local button = _G["CalendarClassButton"..i]
        local icon = button and button:GetNormalTexture()
        if icon then
            -- Blizzard owns the class atlas coordinates and disabled coloring.
            SkinBase.StripTexturesExcept(button, { [icon] = true })
            SkinBase.SkinIcon(icon, { crop = false, radius = 3 })
            if i == 1 then
                button:ClearAllPoints()
                button:SetPoint("TOPLEFT", container, "TOPLEFT", 8, 0)
            end
        end
    end
    local total = _G.CalendarClassTotalsButton
    if total then
        SkinBase.StripTextures(total)
        SkinBase.ApplyChromeBackdrop(total, { radius = 3, withBackground = true })
    end
end

local function SkinCalendarDialog(prefix, actions)
    local frame = _G[prefix.."Frame"]
    if not frame then return end
    SkinBase.SkinDialog(frame, { belowChildren = true, actions = actions, actionOwner = _G })
    SkinBase.ClampTextureHidden(_G[prefix.."FrameButtonBackground"], true)
    for _, name in ipairs(actions or {}) do
        SkinBase.ClampTextureHidden(_G[name.."Border"], true)
    end
    if frame.Header then SkinBase.StripTextures(frame.Header) end
    if prefix == "CalendarViewHoliday" then SkinBase.ClampTextureHidden(frame.Texture, true) end
    if prefix ~= "CalendarEventPicker" then SkinBase.SkinCloseButton(_G[prefix.."CloseButton"]) end
    for _, key in ipairs({ "EventTypeDropdown", "HourDropdown", "MinuteDropdown", "AMPMDropdown",
        "DifficultyOptionDropdown", "CommunityDropdown", "RankDropdown" }) do
        if frame[key] then SkinBase.SkinDropdown(frame[key]) end
    end
    local description = _G[prefix.."DescriptionContainer"]
    local invites = _G[prefix.."InviteList"]
    if description then
        SkinBase.KillNineSlice(description.NineSlice)
        if description.SetBackdrop then description:SetBackdrop(nil) end
        local scroll = description.ScrollingEditBox
        if scroll then
            SkinBase.SkinEditBox(description, { input = scroll:GetEditBox(), font = false })
        else
            SkinBase.ApplyChromeBackdrop(description, { radius = 4, withBackground = true })
        end
        SkinBase.SkinTrimScrollBar(description.ScrollBar)
    end
    if invites then SkinCalendarInvites(prefix, invites) end
    if frame.ScrollBar then SkinBase.SkinTrimScrollBar(frame.ScrollBar) end
    SkinBase.SkinFrameText(frame, { recurse = true })
end

local function SkinCalendar()
    local frame = _G.CalendarFrame
    if not frame then return false end
    local enabled = IsSettingEnabled("skinCalendar")
    if enabled == nil then enabled = IsSettingEnabled("skinFriends") end
    if not enabled then return false end

    local r, g, b = SkinBase.GetAccentColor()
    local bgR, bgG, bgB = SkinBase.GetDepthColor("PANEL")
    SkinBase.StripTextures(frame)
    SkinBase.SkinWindow(frame, { noButtonFonts = true })
    SkinBase.SkinCloseButton(_G.CalendarCloseButton)
    SkinBase.SkinDropdown(frame.FilterButton)
    SkinBase.SkinNextPrevButton(_G.CalendarPrevMonthButton, "prev")
    SkinBase.SkinNextPrevButton(_G.CalendarNextMonthButton, "next")
    SkinBase.SkinSectionHeader(_G.CalendarMonthName, { size = 15 })
    SkinBase.SkinSectionHeader(_G.CalendarYearName, { size = 11, color = { SkinBase.GetSkinTextAccent() } })
    for i = 1, 7 do
        SkinBase.SkinSectionHeader(_G["CalendarWeekday"..i.."Name"], { size = 12 })
    end
    local weekday = _G.CalendarWeekdaySelectedTexture
    if weekday then
        weekday:SetColorTexture(r, g, b, 0.35)
        weekday:SetAlpha(1)
    end

    for i = 1, 42 do
        local name = "CalendarDayButton"..i
        local day = _G[name]
        if day then
            local normal = day:GetNormalTexture()
            if normal then
                normal:SetColorTexture(bgR + 0.06, bgG + 0.06, bgB + 0.06, 1)
                SkinBase.SetInsetPixelPoints(normal, day, 1)
            end
            SkinCalendarHighlight(day, r, g, b, 1)
            local shade = _G[name.."DarkFrame"]
            if shade then shade:SetAlpha(0.55) end
            SkinBase.SkinFontString(_G[name.."DateFrameDate"], { size = 12, outline = "OUTLINE" })
            for j = 1, 4 do
                local event = name.."EventButton"..j
                SkinCalendarHighlight(_G[event], r, g, b)
                SkinBase.SkinFontString(_G[event.."Text1"], { fontOnly = true })
                SkinBase.SkinFontString(_G[event.."Text2"], { fontOnly = true })
            end
        end
    end
    local today, day = _G.CalendarTodayFrame, _G.CalendarDayButton1
    if today and day then
        SkinBase.SuppressArtwork(_G.CalendarTodayTextureGlow)
        SkinBase.SuppressArtwork(_G.CalendarTodayTexture)
        today:SetSize(day:GetWidth(), day:GetHeight())
        SkinBase.ApplyPixelBackdrop(today, 2, false, false, { r, g, b, 1 })
    end
    SkinCalendarDialog("CalendarViewHoliday")
    SkinCalendarDialog("CalendarViewRaid")
    SkinCalendarDialog("CalendarViewEvent", { "CalendarViewEventAcceptButton", "CalendarViewEventTentativeButton",
        "CalendarViewEventDeclineButton", "CalendarViewEventRemoveButton" })
    SkinCalendarDialog("CalendarCreateEvent", { "CalendarCreateEventInviteButton", "CalendarCreateEventMassInviteButton",
        "CalendarCreateEventRaidInviteButton", "CalendarCreateEventCreateButton" })
    SkinCalendarDialog("CalendarEventPicker", { "CalendarEventPickerCloseButton" })
    SkinCalendarDialog("CalendarMassInvite", { "CalendarMassInviteAcceptButton" })
    SkinCalendarDialog("CalendarTexturePicker", { "CalendarTexturePickerCancelButton", "CalendarTexturePickerAcceptButton" })
    SkinCalendarClasses()
    local mass = _G.CalendarMassInviteFrame
    if mass and not SkinBase.GetFrameData(mass, "calendarTooltipHook") then
        mass:HookScript("OnShow", function()
            local tip = _G.GameTooltip
            if tip and tip:IsOwned(_G.CalendarCreateEventMassInviteButton) then tip:Hide() end
        end)
        SkinBase.SetFrameData(mass, "calendarTooltipHook", true)
    end
    SkinBase.SkinEditBox(_G.CalendarCreateEventTitleEdit)
    SkinBase.SkinEditBox(_G.CalendarCreateEventInviteEdit)
    SkinBase.SkinEditBox(_G.CalendarMassInviteMinLevelEdit)
    SkinBase.SkinEditBox(_G.CalendarMassInviteMaxLevelEdit)
    SkinBase.SkinCheckBox(_G.CalendarCreateEventAutoApproveCheck, { inset = 4 })
    SkinBase.SkinCheckBox(_G.CalendarCreateEventLockEventCheck, { inset = 4 })
end

SkinBase.OnAddOnLoaded("Blizzard_Calendar", SkinCalendar, 0)
if SkinBase.RegisterSkinRefresh then
    SkinBase.RegisterSkinRefresh("skinCalendar", {
        refresh = SkinCalendar, priority = 80, group = "skinning", importCategories = { "skinning", "theme" },
    }, { addons = "Blizzard_Calendar" })
end
