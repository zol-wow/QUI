-- luacheck: globals CreateFrame UIParent GetTime GetTimePreciseSec InCombatLockdown UnitAffectingCombat UnitGUID UnitClass UnitName UnitExists UnitIsUnit UnitCanAssist UnitIsPlayer UnitCanAttack UnitIsDeadOrGhost UnitIsConnected UnitGroupRolesAssigned GetNormalizedRealmName GetNumSubgroupMembers GetNumGroupMembers IsInGroup IsInRaid IsInInstance C_DamageMeter C_DeathRecap C_Spell C_SpellBook C_Timer C_Secrets C_RestrictedActions C_UnitAuras C_AddOns C_CurveUtil C_VoiceChat C_NamePlate C_Traits C_SpecializationInfo C_StringUtil Enum Constants PlaySoundFile LibStub AbbreviateNumbers BreakUpLargeNumbers CreateAbbreviateConfig Ambiguate SetCVar GameTooltip MenuUtil OpenDeathRecapUI SlashCmdList RAID_CLASS_COLORS CLASS_ICON_TCOORDS QUI issecretvalue wipe QUI_RegisterFrameResolver QUI_UnregisterFrameResolver QUI_HasFrameAnchor QUI_ApplyFrameAnchor QUI_IsFrameHiddenByAnchor QUI_PartyInterrupts
--
-- tools/perf_tests/perf_18_combat_trackers_test.lua
-- Regression, secret-safety, and performance test for Optimization #18:
--   1. QUI_DamageMeter: view + source-row pooling, wipe(self._dirty),
--      structured selector keys (no regex parsing), secret-safe UI row diff-gating,
--      and hover breakdown source snapshot isolation.
--   2. QUI_Reminders/spell_reminders: event-driven active-only deadline scheduling
--      (0 Hz idle out of combat, exact deadlines for cast suppression / early alert /
--      TTS countdown / readyDuration / PI grace, bounded active polling only for
--      secret-duration combat cooldowns, restriction-lift recovery without 1 Hz
--      maintenance ticker).
--   3. modules/dungeon/party_interrupts*: <=2-unit RegisterUnitEvent frame pool
--      covering all 5 players + 5 pets, scoped interrupt/channel events + O(1)
--      fast-path, static spell texture/name caching (never caching secrets), and
--      diff-gated Paint() avoiding redundant widget writes.
--
-- Run: /Users/zol/.local/bin/luajit tools/perf_tests/perf_18_combat_trackers_test.lua

local SecretSentinel = dofile("tests/helpers/secret_sentinel.lua")
local SecretInstrument = dofile("tests/helpers/secret_instrument.lua")

local function noop() end

local function readAll(path)
    local fh = assert(io.open(path, "rb"))
    local data = fh:read("*a")
    fh:close()
    return (data:gsub("\r\n", "\n"))
end

function wipe(tbl)
    for k in pairs(tbl) do
        tbl[k] = nil
    end
    return tbl
end

---------------------------------------------------------------------------
-- 1. QUI_DamageMeter: pooling, structured dirty keys, diff-gating, secrets
---------------------------------------------------------------------------
do
    local prevSecret = SecretSentinel.InstallSecretStub()
    local isSecret = _G.issecretvalue

    local dmSource = readAll("QUI_DamageMeter/damage_meter/damage_meter.lua")
    assert(not dmSource:find('selectorKey:match("%^id:', 1, false),
        "Data:Refresh must not parse string selector keys via regex")
    assert(dmSource:find("wipe(self._dirty)", 1, true),
        "Data:Refresh must wipe(self._dirty) in-place")

    local now = 100
    local inCombat = true
    local counts = {
        applyBarStyle = 0,
        setTexture = 0,
        setTexCoord = 0,
        nameSetText = 0,
        nameSetFormattedText = 0,
        nameSetTextColor = 0,
        valueSetText = 0,
        setMinMax = 0,
        setValue = 0,
        setBarColor = 0,
        barBgSetShown = 0,
        rowSetShown = 0,
        timerSetText = 0,
    }
    local function resetCounts()
        for k in pairs(counts) do counts[k] = 0 end
    end

    local function MakeMockWidget(kind, name, parent)
        local w = {
            kind = kind,
            name = name,
            parent = parent,
            shown = true,
            width = 240,
            height = 200,
            scrollY = 0,
            scripts = {},
            events = {},
            fontOutline = "OUTLINE",
            textR = 1, textG = 1, textB = 1, textA = 1,
        }
        function w:SetSize(wd, ht) self.width, self.height = wd, ht end
        function w:SetWidth(wd) self.width = wd end
        function w:SetHeight(ht) self.height = ht end
        function w:GetWidth() return self.width end
        function w:GetHeight() return self.height end
        function w:SetPoint() end
        function w:SetAllPoints() end
        function w:ClearAllPoints() end
        function w:SetFrameStrata() end
        function w:SetFrameLevel() end
        function w:GetFrameLevel() return 1 end
        function w:SetMovable() end
        function w:SetResizable() end
        function w:SetResizeBounds() end
        function w:SetClampedToScreen() end
        function w:EnableMouse() end
        function w:EnableMouseWheel() end
        function w:RegisterForClicks() end
        function w:SetAttribute() end
        function w:SetScrollChild() end
        function w:SetVerticalScroll(v) self.scrollY = v end
        function w:GetVerticalScroll() return self.scrollY end
        function w:SetScale() end
        function w:SetParent(p) self.parent = p end
        function w:SetColorTexture() end
        function w:SetStatusBarTexture() end
        function w:SetJustifyH() end
        function w:SetWordWrap() end
        function w:SetShadowColor() end
        function w:SetShadowOffset() end
        function w:SetFont(_, _, outline) self.fontOutline = outline or "" end
        function w:GetFont() return "Fonts\\FRIZQT__.TTF", 11, self.fontOutline end
        function w:GetTextColor() return self.textR, self.textG, self.textB, self.textA end
        function w:IsForbidden() return false end
        function w:Show() self.shown = true end
        function w:Hide() self.shown = false end
        function w:IsShown() return self.shown end
        function w:SetShown(v)
            if self._role == "barBg" then counts.barBgSetShown = counts.barBgSetShown + 1 end
            if self._role == "row" then counts.rowSetShown = counts.rowSetShown + 1 end
            self.shown = v and true or false
        end
        function w:SetTexture(tex)
            if self._role == "icon" then counts.setTexture = counts.setTexture + 1 end
            self.texture = tex
        end
        function w:SetTexCoord(a, b, c, d)
            if self._role == "icon" then counts.setTexCoord = counts.setTexCoord + 1 end
            self.texCoord = { a, b, c, d }
        end
        function w:SetText(txt)
            if self._role == "name" then counts.nameSetText = counts.nameSetText + 1
            elseif self._role == "value" then counts.valueSetText = counts.valueSetText + 1
            elseif self._role == "timer" then counts.timerSetText = counts.timerSetText + 1
            end
            if self.kind == "FontString" then
                self.text = txt
            elseif self.text and self.text.SetText then
                self.text:SetText(txt)
            end
        end
        function w:SetFormattedText(fmt, ...)
            if self._role == "name" then counts.nameSetFormattedText = counts.nameSetFormattedText + 1 end
            self.formattedFmt = fmt
            self.formattedArgs = { ... }
        end
        function w:SetTextColor(r, g, b, a)
            if self._role == "name" then counts.nameSetTextColor = counts.nameSetTextColor + 1 end
            self.textR, self.textG, self.textB, self.textA = r, g, b, a or 1
        end
        function w:SetMinMaxValues(mn, mx)
            if self._role == "bar" then counts.setMinMax = counts.setMinMax + 1 end
            self.minVal, self.maxVal = mn, mx
        end
        function w:SetValue(v)
            if self._role == "bar" then counts.setValue = counts.setValue + 1 end
            self.barVal = v
        end
        function w:SetStatusBarColor(r, g, b, a)
            if self._role == "bar" then counts.setBarColor = counts.setBarColor + 1 end
            self.barColor = { r, g, b, a }
        end
        function w:RegisterEvent(ev) self.events[ev] = true end
        function w:SetScript(k, fn) self.scripts[k] = fn end
        function w:CreateTexture() return MakeMockWidget("Texture", nil, self) end
        function w:CreateFontString() return MakeMockWidget("FontString", nil, self) end
        if name then _G[name] = w end
        return w
    end

    _G.UIParent = MakeMockWidget("Frame", "UIParent")
    _G.CreateFrame = MakeMockWidget
    _G.GetTime = function() return now end
    _G.GetTimePreciseSec = function() return now end
    _G.InCombatLockdown = function() return inCombat end
    _G.UnitAffectingCombat = function() return inCombat end
    _G.IsInGroup = function() return true end
    _G.IsInRaid = function() return true end
    _G.GetNumGroupMembers = function() return 25 end
    _G.UnitGUID = function() return "Player-1-0001" end
    _G.SetCVar = noop
    _G.CreateAbbreviateConfig = function(cfg) return cfg end
    _G.AbbreviateNumbers = function(v)
        if isSecret(v) then return v end
        return tostring(v)
    end
    _G.BreakUpLargeNumbers = function(v)
        if isSecret(v) then return v end
        return tostring(v)
    end
    _G.Ambiguate = function(name) return name end
    _G.C_StringUtil = {
        TruncateWhenZero = function(v) return v end,
        WrapString = function(val, prefix, suffix)
            if isSecret(val) or isSecret(prefix) or isSecret(suffix) then
                return SecretSentinel.MakeSecretSentinel()
            end
            return (prefix or "") .. tostring(val) .. (suffix or "")
        end,
    }
    _G.C_Timer = { After = function(_, fn) fn() end }
    _G.C_Spell = {
        GetSpellInfo = function(id) return { name = "Spell " .. tostring(id), iconID = id } end,
        GetSpellName = function(id) return isSecret(id) and SecretSentinel.MakeSecretSentinel() or ("Spell " .. tostring(id)) end,
        GetSpellTexture = function(id) return isSecret(id) and SecretSentinel.MakeSecretSentinel() or id end,
    }
    _G.GameTooltip = { IsForbidden = function() return false end, Hide = noop, IsShown = function() return false end }
    _G.SlashCmdList = {}
    _G.Enum = {
        DamageMeterType = {
            DamageDone = 0, Dps = 1, HealingDone = 2, Hps = 3,
            DamageTaken = 4, AvoidableDamageTaken = 5, EnemyDamageTaken = 6,
            Absorbs = 7, Interrupts = 8, Dispels = 9, Deaths = 10,
        },
        DamageMeterSessionType = { Overall = 0, Current = 1, Expired = 2 },
    }
    _G.RAID_CLASS_COLORS = {
        MAGE = { r = 0.25, g = 0.78, b = 0.92 },
        WARRIOR = { r = 0.78, g = 0.61, b = 0.43 },
        ROGUE = { r = 1.00, g = 0.96, b = 0.41 },
        PRIEST = { r = 1.00, g = 1.00, b = 1.00 },
    }
    _G.CLASS_ICON_TCOORDS = {
        MAGE = { 0.25, 0.50, 0.00, 0.25 },
        WARRIOR = { 0.00, 0.25, 0.00, 0.25 },
        ROGUE = { 0.50, 0.75, 0.00, 0.25 },
        PRIEST = { 0.50, 0.75, 0.25, 0.50 },
    }

    local mockSources = {}
    local function buildRawSources(n, topAmount)
        local list = {}
        local classes = { "MAGE", "WARRIOR", "ROGUE", "PRIEST" }
        for i = 1, n do
            local amt = (i == 1 and topAmount) or (10000 - i * 100)
            list[i] = {
                name = "Player" .. i,
                classFilename = classes[((i - 1) % 4) + 1],
                specIconID = 1000 + i,
                totalAmount = amt,
                amountPerSecond = math.floor(amt / 10),
                isLocalPlayer = (i == 1),
                sourceGUID = "Player-1-00" .. i,
            }
        end
        return list
    end
    mockSources = buildRawSources(25, 10000)

    local sessionDuration = 12.2
    local fetchedByID = {}
    _G.C_DamageMeter = {
        GetCombatSessionFromType = function()
            return {
                combatSources = mockSources,
                durationSeconds = sessionDuration,
                maxAmount = mockSources[1] and mockSources[1].totalAmount or 0,
                totalAmount = 150000,
            }
        end,
        GetCombatSessionFromID = function(sessionID)
            fetchedByID[sessionID] = (fetchedByID[sessionID] or 0) + 1
            return {
                combatSources = mockSources,
                durationSeconds = 90,
                maxAmount = 10000,
                totalAmount = 150000,
            }
        end,
        GetSessionDurationSeconds = function() return sessionDuration end,
        GetCombatSessionSourceFromType = function(_, _, guid)
            return {
                combatSpells = { { spellID = 116, totalAmount = 5000, creatureName = nil } },
                maxAmount = 5000,
                totalAmount = 5000,
                sourceGUID = guid,
            }
        end,
        GetCombatSessionSourceFromID = function(_, _, guid)
            return {
                combatSpells = { { spellID = 116, totalAmount = 5000, creatureName = nil } },
                maxAmount = 5000,
                totalAmount = 5000,
                sourceGUID = guid,
            }
        end,
    }

    local dmProfile = {
        damageMeter = {
            native = {
                enabled = true,
                visibility = "always",
                refreshRateCombat = 0.5,
                refreshRateIdle = 2.0,
                showHoverTooltip = true,
                windows = {
                    [1] = {
                        damageMeterType = 0,
                        sessionType = 1,
                        size = { w = 240, h = 220 },
                        hidden = false,
                    },
                },
                appearance = {
                    global = {
                        barHeight = 18,
                        barSpacing = 2,
                        headerHeight = 22,
                        iconStyle = "spec",
                        numberFormat = "compact",
                        showRowBackground = true,
                        showSecondaryValue = true,
                        useClassColor = true,
                        useClassColorNames = false,
                        barFillAlpha = 1,
                        textures = { bar = "Solid" },
                        colors = { rowName = { 1, 1, 1, 1 }, rowValue = { 1, 1, 1, 1 }, bg = { 0, 0, 0, 0.85 } },
                        fonts = {},
                    },
                    perWindow = {},
                },
            },
        },
    }
    _G.QUI = {
        db = { profile = dmProfile },
        GUI = {
            GetRelativeLuminance = function(_, r, g, b)
                return 0.2126 * r + 0.7152 * g + 0.0722 * b
            end,
        },
        GetAddonAccentColor = function() return 0.376, 0.647, 0.980, 1 end,
    }

    local ns = {
        L = setmetatable({}, { __index = function(_, k) return k end }),
        Helpers = {
            IsSecretValue = isSecret,
            TrySetScalar = function(widget, setter, ...)
                setter(widget, ...)
                return true
            end,
            SafeValue = function(v, fb) if isSecret(v) then return fb end return v end,
            ApplyBarStyle = function(bar, tex)
                counts.applyBarStyle = counts.applyBarStyle + 1
                bar._tex = tex
            end,
            GetClassColorTable = function(cls) return _G.RAID_CLASS_COLORS[cls] end,
            FormatMMSS = function(seconds)
                if isSecret(seconds) then return seconds end
                local total = math.floor(tonumber(seconds) or 0)
                return string.format("%d:%02d", math.floor(total / 60), total % 60)
            end,
            GetCore = function() return _G.QUI end,
        },
        SkinBase = {
            CreateButton = function(parent) return MakeMockWidget("Button", nil, parent) end,
            GetDepthColor = function() return 0.05, 0.05, 0.05 end,
        },
        SafeCall = function(_, fn, ...) return pcall(fn, ...) end,
        SafeCallMethodIfPresent = function(_, obj, m, ...)
            if obj and obj[m] then return pcall(obj[m], obj, ...) end
        end,
    }

    -- Load damage_meter.lua with secret instrumentation so ANY illegal secret op throws!
    local dmChunk = assert(SecretInstrument.loadString(dmSource, "QUI_DamageMeter/damage_meter/damage_meter.lua"))
    dmChunk("QUI", ns)

    local DM = assert(ns.QUI_DamageMeter)
    local Data = DM.Data
    Data._inCombat = true

    -- 1a. Verify view & source-row pooling across 50 refreshes + shrink/grow recycling
    local initialDirtyRef = Data._dirty
    local view1 = Data:GetView(1, 0, nil)
    assert(#view1.sources == 25, "expected 25 initial sources")
    local origSourcesRef = view1.sources
    local origRowRefs = {}
    for i = 1, 25 do origRowRefs[i] = view1.sources[i] end

    local prevGen = view1.generation
    for tick = 1, 50 do
        Data._eventFrame.scripts.OnEvent(Data._eventFrame, "DAMAGE_METER_COMBAT_SESSION_UPDATED", 0, nil)
        -- Structured selector keys must be tables, never string keys
        for k in pairs(Data._dirty) do
            assert(type(k) == "table", "Data._dirty key must be structured selector table, got " .. type(k))
        end
        Data:Refresh()
        assert(rawequal(Data._dirty, initialDirtyRef), "Data:Refresh must wipe(self._dirty) in place")
        assert(next(Data._dirty) == nil, "Data._dirty must be empty after Refresh")
        local viewN = Data:GetView(1, 0, nil)
        assert(rawequal(viewN, view1), "view table must be reused in-place on tick " .. tick)
        assert(rawequal(viewN.sources, origSourcesRef), "view.sources table must be reused in-place")
        assert(viewN.generation > prevGen, "generation must increment on refresh")
        prevGen = viewN.generation
        for i = 1, 25 do
            assert(rawequal(viewN.sources[i], origRowRefs[i]),
                "source row " .. i .. " must be reused without reallocation on tick " .. tick)
        end
    end

    -- Shrink 25 -> 10 -> regrow to 25: tail rows must recycle through _rowPool
    -- AND optional fields (sourceCreatureID / deathRecapID) must clear when absent on reused row!
    mockSources[1].sourceCreatureID = 9991
    mockSources[1].deathRecapID = 77
    Data._eventFrame.scripts.OnEvent(Data._eventFrame, "DAMAGE_METER_COMBAT_SESSION_UPDATED", 0, nil)
    Data:Refresh()
    assert(view1.sources[1].sourceCreatureID == 9991 and view1.sources[1].deathRecapID == 77)
    mockSources = buildRawSources(10, 10000)
    Data._eventFrame.scripts.OnEvent(Data._eventFrame, "DAMAGE_METER_COMBAT_SESSION_UPDATED", 0, nil)
    Data:Refresh()
    assert(view1.sources[1].sourceCreatureID == nil and view1.sources[1].deathRecapID == nil,
        "reused pooled row must overwrite absent sourceCreatureID and deathRecapID to nil")
    assert(#view1.sources == 10, "shrunk view must truncate tail")
    assert(#view1._rowPool == 15, "15 shrunk rows must move into _rowPool")
    mockSources = buildRawSources(25, 10000)
    Data._eventFrame.scripts.OnEvent(Data._eventFrame, "DAMAGE_METER_COMBAT_SESSION_UPDATED", 0, nil)
    Data:Refresh()
    assert(#view1.sources == 25 and #view1._rowPool == 0, "regrown rows must drain from _rowPool")
    local origSet = {}
    for i = 1, 25 do origSet[origRowRefs[i]] = true end
    for i = 1, 25 do
        assert(origSet[view1.sources[i]], "regrown row " .. i .. " must come from original pool")
    end

    -- 1b. Historical sessionID dirtying: cached ID refreshes, uncached ID does not allocate
    local histView = Data:GetView(nil, 0, 42)
    assert(fetchedByID[42] == 1 and Data._idSelectors[42] ~= nil)
    Data._eventFrame.scripts.OnEvent(Data._eventFrame, "DAMAGE_METER_COMBAT_SESSION_UPDATED", 0, 999)
    assert(Data._idSelectors[999] == nil, "uncached sessionID must not allocate a selector")
    Data._eventFrame.scripts.OnEvent(Data._eventFrame, "DAMAGE_METER_COMBAT_SESSION_UPDATED", 0, 42)
    Data:Refresh()
    assert(fetchedByID[42] == 2, "cached historical sessionID must refresh cleanly without regex")
    assert(rawequal(Data:GetView(nil, 0, 42), histView), "historical view must also be pooled")

    -- 1c. UI row diff-gating & chrome caching
    local win = DM.WindowManager:Spawn(1)
    win.scrollFrame:SetHeight(200) -- 10 visible rows (pitch = 20)
    win.SessionTimer._role = "timer"
    for _, row in ipairs(win.rows) do
        row._role = "row"
        row.Icon._role = "icon"
        row.Name._role = "name"
        row.Value._role = "value"
        row.Bar._role = "bar"
        row.BarBg._role = "barBg"
    end
    resetCounts()
    win:Refresh()
    assert(counts.applyBarStyle == 10 and counts.setTexture == 10 and counts.nameSetText == 10
        and counts.setBarColor == 10 and counts.valueSetText == 10,
        "initial render must paint all 10 visible rows")

    -- Second tick with unchanged row data & same integer second duration:
    -- ZERO redundant chrome/text/color/value/bar/timer writes!
    resetCounts()
    sessionDuration = 12.7 -- same whole second (12)
    Data._eventFrame.scripts.OnEvent(Data._eventFrame, "DAMAGE_METER_COMBAT_SESSION_UPDATED", 0, nil)
    Data:Refresh()
    assert(counts.applyBarStyle == 0, "unchanged rows must not reapply bar style")
    assert(counts.setTexture == 0 and counts.setTexCoord == 0, "unchanged rows must not rewrite icon")
    assert(counts.nameSetText == 0 and counts.nameSetTextColor == 0, "unchanged rows must not rewrite name")
    assert(counts.setBarColor == 0, "unchanged rows must not recompute/rewrite bar color")
    assert(counts.valueSetText == 0, "unchanged values must not reformat/rewrite value text")
    assert(counts.setMinMax == 0 and counts.setValue == 0, "unchanged bars must not rewrite min/max/value")
    assert(counts.barBgSetShown == 0 and counts.rowSetShown == 0, "unchanged visibility must not call SetShown")
    assert(counts.timerSetText == 0, "same integer second must not rewrite SessionTimer")

    -- Update only row 10's amount (keeping fillMax constant): only row 10 updates value & bar fill!
    resetCounts()
    mockSources[10].totalAmount = mockSources[10].totalAmount + 50
    sessionDuration = 13.1
    Data._eventFrame.scripts.OnEvent(Data._eventFrame, "DAMAGE_METER_COMBAT_SESSION_UPDATED", 0, nil)
    Data:Refresh()
    assert(counts.applyBarStyle == 0 and counts.setTexture == 0 and counts.nameSetText == 0
        and counts.setBarColor == 0, "updating one player's damage must not repaint chrome or colors")
    assert(counts.valueSetText == 1 and counts.setValue == 1 and counts.setMinMax == 0,
        "only the 1 changed row must update value text and bar value")
    assert(counts.timerSetText == 1, "new integer second must update SessionTimer")

    -- Hover breakdown snapshot isolation across rank swap in pooled sources (Astra R9 P3 #2:
    -- supply 1 combat spell so Breakdown opens & stays shown, and verify win._breakdown.source stays Player1!)
    local hoveredBefore = win.rows[1]._source
    assert(hoveredBefore.name == "Player1")
    win:PreviewBreakdown(hoveredBefore, win.rows[1])
    local snap = win._previewSourceSnapshot
    assert(snap and snap.name == "Player1")
    local bd = win._breakdown
    assert(bd and bd.frame and bd.frame:IsShown() == true and bd.source and bd.source.name == "Player1",
        "Astra R9 P3 #2: hover breakdown must stay open and bind to Player1 snapshot")
    -- Swap rank 1 and rank 2 in raw data and refresh in-place
    mockSources[1], mockSources[2] = mockSources[2], mockSources[1]
    Data._eventFrame.scripts.OnEvent(Data._eventFrame, "DAMAGE_METER_COMBAT_SESSION_UPDATED", 0, nil)
    Data:Refresh()
    assert(view1.sources[1].name == "Player2", "pooled rank-1 row updated in place")
    assert(snap.name == "Player1" and bd.frame:IsShown() == true and bd.source and bd.source.name == "Player1",
        "Astra R9 P3 #2: open breakdown preview source must stay pinned to Player1 across rank swap")

    -- R2: Persistent Breakout selection must keep an independent snapshot across rank swaps & Deaths recaps!
    assert(loadfile("QUI_DamageMeter/damage_meter/breakout.lua"))("QUI_DamageMeter", ns)
    local Breakout = DM.Breakout
    local bo = setmetatable({
        damageMeterType = 0,
        sessionType = 1,
        sessionID = nil,
        ownerWindow = win,
        frame = { IsShown = function() return false end, Show = function() end, SetSize = function() end },
        _LayoutSections = function() end,
        Refresh = function() end,
    }, Breakout)
    -- Reset mockSources to ordered 1..25 so rank 2 is Player2
    mockSources = buildRawSources(25, 10000)
    Data._eventFrame.scripts.OnEvent(Data._eventFrame, "DAMAGE_METER_COMBAT_SESSION_UPDATED", 0, nil)
    Data:Refresh()
    assert(view1.sources[2].name == "Player2")
    local p2Guid = view1.sources[2].sourceGUID
    bo:Open(win, view1.sources[2], p2Guid, nil, false)
    assert(bo.source ~= view1.sources[2] and bo.source.name == "Player2",
        "Breakout:Open must copy source into independent snapshot")
    -- Swap rank 2 and rank 3, refresh view in place, then reconcile breakout selection
    mockSources[2], mockSources[3] = mockSources[3], mockSources[2]
    Data._eventFrame.scripts.OnEvent(Data._eventFrame, "DAMAGE_METER_COMBAT_SESSION_UPDATED", 0, nil)
    Data:Refresh()
    assert(view1.sources[2].name == "Player3" and view1.sources[3].name == "Player2")
    bo:_ResolveSelectedSource(view1)
    assert(bo.source and bo.source.name == "Player2" and bo.source.sourceGUID == p2Guid,
        "Breakout must stay pinned to Player2 after rank swap, got " .. tostring(bo.source and bo.source.name))
    -- R3 (Opus R2 M2): SECOND swap + Resolve pins snapshot preservation inside _ResolveSelectedSource!
    mockSources[3], mockSources[4] = mockSources[4], mockSources[3]
    Data._eventFrame.scripts.OnEvent(Data._eventFrame, "DAMAGE_METER_COMBAT_SESSION_UPDATED", 0, nil)
    Data:Refresh()
    assert(view1.sources[3].name == "Player4" and view1.sources[4].name == "Player2")
    bo:_ResolveSelectedSource(view1)
    assert(bo.source and bo.source.name == "Player2" and bo.source.sourceGUID == p2Guid,
        "Breakout must stay pinned to Player2 after second rank swap (M2), got " .. tostring(bo.source and bo.source.name))
    -- R3 (Opus R2 M3/M3b): _OnRowClick -> rank swap -> Resolve keeps clicked player AND highlights matched row!
    local clickedP5 = view1.sources[5]
    local p5Guid = clickedP5.sourceGUID
    bo:_OnRowClick({ key = "players" }, { _source = clickedP5 }, "LeftButton")
    assert(bo.source ~= clickedP5 and bo.source.name == "Player5" and bo._matchedSource == clickedP5,
        "_OnRowClick must snapshot pooled row and track _matchedSource (M3)")
    mockSources[5], mockSources[6] = mockSources[6], mockSources[5]
    Data._eventFrame.scripts.OnEvent(Data._eventFrame, "DAMAGE_METER_COMBAT_SESSION_UPDATED", 0, nil)
    Data:Refresh()
    bo:_ResolveSelectedSource(view1)
    assert(bo.source and bo.source.name == "Player5" and bo.source.sourceGUID == p5Guid
        and bo._matchedSource == view1.sources[6],
        "_OnRowClick selection must survive subsequent rank swap and update _matchedSource (M3/M3b)")
    -- R3/R4 (Astra R2 P1 #1, Astra R3 #1, Opus R3 P2):
    --   Opening row 2 with secret GUID & secret specIconID (or readable GUID + secret specIconID)
    --   MUST stay on row 2, highlight row 2, AND NEVER pass any secret value into rawequal!
    local secRow1 = { name = "SecRow1", sourceGUID = SecretSentinel.MakeSecretSentinel(),
        specIconID = SecretSentinel.MakeSecretSentinel(), totalAmount = 500, amountPerSecond = 50 }
    local secRow2 = { name = "SecRow2", sourceGUID = SecretSentinel.MakeSecretSentinel(),
        specIconID = SecretSentinel.MakeSecretSentinel(), totalAmount = 400, amountPerSecond = 40 }
    local secPool = {}
    local secViewSources = Data._NormalizeSources({ secRow1, secRow2 }, nil, secPool)
    local secView = { generation = 9001, maxAmount = 500, sources = secViewSources }
    local origRawequal = _G.rawequal
    local secretRawequalCalls = 0
    _G.rawequal = function(a, b)
        if (_G.issecretvalue and (_G.issecretvalue(a) or _G.issecretvalue(b))) then
            secretRawequalCalls = secretRawequalCalls + 1
            error("secret value passed to rawequal!")
        end
        return origRawequal(a, b)
    end
    bo.damageMeterType = 0
    bo:Open(win, secViewSources[2], nil, nil, true)
    local okSecRes, errSecRes = pcall(bo._ResolveSelectedSource, bo, secView)
    assert(okSecRes and secretRawequalCalls == 0,
        "Opening pooled row 2 with secrets must NOT pass secrets to rawequal: " .. tostring(errSecRes))
    assert(bo.source and bo.source.name == "SecRow2" and bo._matchedSource == secViewSources[2],
        "Opening pooled row 2 with secret GUID & secret specIconID must stay on row 2 on opening refresh, got "
            .. tostring(bo.source and bo.source.name))
    -- Same-generation refresh keeps row 2 selected & preserves selectedTarget, with 0 secret rawequal calls!
    bo.selectedTarget = { name = "Boss1", sourceGUID = "Creature-0-0-0-0-100-0" }
    local okSecSame = pcall(bo._ResolveSelectedSource, bo, secView)
    assert(okSecSame and secretRawequalCalls == 0 and bo.source and bo.source.name == "SecRow2"
        and bo.selectedTarget ~= nil,
        "Same-generation refresh with secret GUID & secret specIconID must keep row 2 & selectedTarget")
    -- Readable GUID + secret specIconID (non-pooled row too!) must also never pass secret to rawequal!
    local nonPooledSec = {
        { name = "PlainA", sourceGUID = "Player-1-0001", specIconID = SecretSentinel.MakeSecretSentinel(), totalAmount = 200 },
        { name = "PlainB", sourceGUID = "Player-1-0002", specIconID = SecretSentinel.MakeSecretSentinel(), totalAmount = 100 },
    }
    bo:Open(win, nonPooledSec[2], "Player-1-0002", nil, false)
    local okNonPool, errNonPool = pcall(bo._ResolveSelectedSource, bo, { generation = 9002, sources = nonPooledSec })
    _G.rawequal = origRawequal
    assert(okNonPool and secretRawequalCalls == 0 and bo.source and bo.source.name == "PlainB",
        "Non-pooled row with readable GUID & secret specIconID must never pass secrets to rawequal: " .. tostring(errNonPool))

    -- R4 (Astra R3 highlight rendering pin): _RefreshPlayers highlights selected row (alpha=1) & dims unselected (0.72)!
    local boRow1 = { Icon = { Show = noop }, Bar = { alpha = 0, SetAlpha = function(s, a) s.alpha = a end }, Show = noop, Hide = noop }
    local boRow2 = { Icon = { Show = noop }, Bar = { alpha = 0, SetAlpha = function(s, a) s.alpha = a end }, Show = noop, Hide = noop }
    bo.sections = {
        players = {
            rows = { boRow1, boRow2 },
            empty = { Hide = noop, Show = noop },
            content = { SetHeight = noop },
            child = { SetHeight = noop },
            scroll = { GetHeight = function() return 200 end, GetVerticalScroll = function() return 0 end, SetVerticalScroll = noop },
        },
    }
    bo.sourceRenderer = { _SetRowSource = noop }
    bo.layout = { rowHeight = 20, rowGap = 2 }
    bo._RowMetrics = function() return 20, 2 end
    bo:Open(win, secViewSources[2], nil, nil, true)
    bo:_ResolveSelectedSource(secView)
    bo:_RefreshPlayers(secView)
    assert(boRow1.Bar.alpha == 0.72 and boRow2.Bar.alpha == 1,
        "Breakout _RefreshPlayers must highlight selected secret row 2 (alpha=1) and dim row 1 (0.72)")

    -- R4 (Astra R3 P2 #2 + Opus M6): Replacing Player A with Player B in the SAME recycled pooled slot
    -- across generations MUST clear bo.selectedTarget (never inherit Player A's target filter)!
    local repPool = {}
    local repSources = Data._NormalizeSources({
        { name = "PlayerA", sourceGUID = "Player-1-AAAA", totalAmount = 500, amountPerSecond = 50 },
    }, nil, repPool)
    bo:Open(win, repSources[1], "Player-1-AAAA", nil, false)
    bo:_ResolveSelectedSource({ generation = 9005, sources = repSources })
    bo.selectedTarget = { name = "TargetOfA", sourceGUID = "Creature-0-0-0-0-555-0" }
    -- Generation 9006: Player A leaves, Player B takes recycled slot 1 (SAME table reference!)
    Data._NormalizeSources({
        { name = "PlayerB", sourceGUID = "Player-1-BBBB", totalAmount = 600, amountPerSecond = 60 },
    }, repSources, repPool)
    bo:_ResolveSelectedSource({ generation = 9006, sources = repSources })
    assert(bo.source and bo.source.name == "PlayerB" and bo.selectedTarget == nil,
        "Replacement player B occupying recycled pooled slot of player A must clear selectedTarget")

    -- R3/R4 (Astra R2 P1 #1 + Opus R3 M4): Enemy rows with distinct sourceCreatureID and nil GUID survive
    -- generation change while staying at NON-FIRST row (row 2 -> row 3) so fallback-to-first CANNOT mask M4!
    local enemyPool = {}
    local enemySources = Data._NormalizeSources({
        { name = "BossAddA", sourceCreatureID = 1001, totalAmount = 900, amountPerSecond = 90 },
        { name = "BossAddB", sourceCreatureID = 1002, totalAmount = 800, amountPerSecond = 80 },
        { name = "BossAddC", sourceCreatureID = 1003, totalAmount = 700, amountPerSecond = 70 },
    }, nil, enemyPool)
    bo:Open(win, enemySources[2], nil, 1002, false)
    bo:_ResolveSelectedSource({ generation = 9010, sources = enemySources })
    assert(bo.source and bo.source.sourceCreatureID == 1002, "Opening enemy row 2 must keep creature 1002")
    -- Next generation: BossAddB shifts to row 3 (NOT row 1!) so fallback-to-first would pick BossAddA (1001)!
    Data._NormalizeSources({
        { name = "BossAddA", sourceCreatureID = 1001, totalAmount = 1200, amountPerSecond = 120 },
        { name = "BossAddC", sourceCreatureID = 1003, totalAmount = 1000, amountPerSecond = 100 },
        { name = "BossAddB", sourceCreatureID = 1002, totalAmount = 900, amountPerSecond = 90 },
    }, enemySources, enemyPool)
    bo:_ResolveSelectedSource({ generation = 9011, sources = enemySources })
    assert(bo.source and bo.source.sourceCreatureID == 1002 and bo.source.name == "BossAddB"
        and bo._matchedSource == enemySources[3],
        "Enemy row selection must follow sourceCreatureID=1002 to row 3 (never fall back to row 1)")
    -- Also test Deaths mode (deathRecapID matching) via real pooled NormalizeSources when a newer death inserts at rank 1
    local deathsType = Enum.DamageMeterType.Deaths or 7
    Enum.DamageMeterType.Deaths = deathsType
    bo.damageMeterType = deathsType
    local deathPool = {}
    local deathSources = Data._NormalizeSources({
        { name = "Player2", deathRecapID = 10, sourceGUID = "Player-1-0002", totalAmount = 1, amountPerSecond = 0 },
    }, nil, deathPool)
    bo:Open(win, deathSources[1], nil, nil, false)
    bo.damageMeterType = deathsType
    -- Re-normalize into the same pooled list: rank 1 becomes newer deathRecapID=20 while recap 10 shifts to rank 2
    Data._NormalizeSources({
        { name = "Player3", deathRecapID = 20, sourceGUID = "Player-1-0003", totalAmount = 1, amountPerSecond = 0 },
        { name = "Player2", deathRecapID = 10, sourceGUID = "Player-1-0002", totalAmount = 1, amountPerSecond = 0 },
    }, deathSources, deathPool)
    bo:_ResolveSelectedSource({ sources = deathSources })
    assert(bo.source and bo.source.deathRecapID == 10 and bo.source.name == "Player2",
        "Breakout Deaths mode must retain deathRecapID=10 across newer death insertion")

    -- R2: Visual style / RefreshAll must invalidate row bar texture cache (Opus R1 #3)
    local styledFlag = false
    local origGetStyled = ns.Helpers.GetStyledBarTexture
    local origApplyStyle = ns.Helpers.ApplyBarStyle
    local lastAppliedTex
    ns.Helpers.GetStyledBarTexture = function(p) return styledFlag and (p .. "|Satin") or p end
    ns.Helpers.ApplyBarStyle = function(bar, tex)
        counts.applyBarStyle = counts.applyBarStyle + 1
        lastAppliedTex = styledFlag and (tex .. "|Satin") or tex
        if origApplyStyle then origApplyStyle(bar, tex) end
    end
    win:Refresh()
    resetCounts()
    styledFlag = true
    DM.WindowManager:RefreshAll()
    assert(counts.applyBarStyle >= 10 and lastAppliedTex and lastAppliedTex:find("|Satin", 1, true),
        "flipping visualStyle + RefreshAll must re-apply styled bar texture to rows")
    ns.Helpers.GetStyledBarTexture = origGetStyled
    ns.Helpers.ApplyBarStyle = origApplyStyle

    -- R2: SessionTimer empty sentinel (-1) distinguishes 0.4s -> 0s -> 0.3s cleanly
    win.sessionType = 2
    sessionDuration = 0.4
    Data._eventFrame.scripts.OnEvent(Data._eventFrame, "DAMAGE_METER_COMBAT_SESSION_UPDATED", 0, nil)
    Data:Refresh()
    assert(win.SessionTimer.text == "[0:00]", "0.4s duration must show [0:00], got " .. tostring(win.SessionTimer.text))
    sessionDuration = 0
    Data._eventFrame.scripts.OnEvent(Data._eventFrame, "DAMAGE_METER_COMBAT_SESSION_UPDATED", 0, nil)
    Data:Refresh()
    assert(win.SessionTimer.text == "", "0.4s -> 0s must clear SessionTimer to empty, got " .. tostring(win.SessionTimer.text))
    sessionDuration = 0.3
    Data._eventFrame.scripts.OnEvent(Data._eventFrame, "DAMAGE_METER_COMBAT_SESSION_UPDATED", 0, nil)
    Data:Refresh()
    assert(win.SessionTimer.text == "[0:00]", "0s -> 0.3s must display [0:00], got " .. tostring(win.SessionTimer.text))
    win.sessionType = 1

    -- R2: Combined healing view double-buffers pooled rows (bounded 2-slot ring, 0 allocs/tick after warm-up)
    Enum.DamageMeterType.HealingDone = 2
    Enum.DamageMeterType.Absorbs = 3
    local combFirst = Data:GetCombinedHealingView(1, nil)
    assert(combFirst and combFirst.sources and #combFirst.sources == 25)
    Data._eventFrame.scripts.OnEvent(Data._eventFrame, "DAMAGE_METER_COMBAT_SESSION_UPDATED", 2, nil)
    Data._eventFrame.scripts.OnEvent(Data._eventFrame, "DAMAGE_METER_COMBAT_SESSION_UPDATED", 3, nil)
    Data:Refresh()
    local combSecond = Data:GetCombinedHealingView(1, nil)
    assert(combSecond ~= combFirst and combSecond.sources ~= combFirst.sources,
        "consecutive generation changes must alternate ping-pong slots to keep prior view immutable")
    local combRowSet = {}
    for i = 1, 25 do
        combRowSet[combFirst.sources[i]] = true
        combRowSet[combSecond.sources[i]] = true
    end
    for tick = 1, 10 do
        Data._eventFrame.scripts.OnEvent(Data._eventFrame, "DAMAGE_METER_COMBAT_SESSION_UPDATED", 2, nil)
        Data._eventFrame.scripts.OnEvent(Data._eventFrame, "DAMAGE_METER_COMBAT_SESSION_UPDATED", 3, nil)
        Data:Refresh()
        local combN = Data:GetCombinedHealingView(1, nil)
        assert(rawequal(combN, combFirst) or rawequal(combN, combSecond),
            "combined healing view must alternate strictly between the 2 pooled slots on tick " .. tick)
        for i = 1, 25 do
            assert(combRowSet[combN.sources[i]],
                "combined healing row " .. i .. " must come from bounded 2-slot row pool without reallocation")
        end
    end
    -- R3 (Astra R2 P3 #6): Warm GetCombinedHealingView merges must allocate 0 closures (< 1 KB across 100 merges)!
    local hCachedView = Data:GetView(1, 2, nil)
    local aCachedView = Data:GetView(1, 3, nil)
    for _ = 1, 100 do
        hCachedView.generation = hCachedView.generation + 1
        aCachedView.generation = aCachedView.generation + 1
        Data:GetCombinedHealingView(1, nil)
    end
    local jitMod = _G.jit
    local jitWasOn = jitMod and jitMod.status and jitMod.status()
    if jitMod and jitMod.off then
        jitMod.off()
        if jitMod.flush then jitMod.flush() end
    end
    collectgarbage("collect")
    collectgarbage("collect")
    collectgarbage("stop")
    local chMem0 = collectgarbage("count")
    for _ = 1, 100 do
        hCachedView.generation = hCachedView.generation + 1
        aCachedView.generation = aCachedView.generation + 1
        Data:GetCombinedHealingView(1, nil)
    end
    local chMem1 = collectgarbage("count")
    collectgarbage("restart")
    if jitWasOn and jitMod and jitMod.on then
        jitMod.on()
    end
    -- Restore Data._generation past the synthetic generation bumps from the merge microbench above
    if hCachedView.generation > Data._generation then
        Data._generation = hCachedView.generation
    end
    assert((chMem1 - chMem0) < 1,
        ("100 warm GetCombinedHealingView merges must allocate < 1 KB (0 per-merge closures, got %.3f KB)"):format(chMem1 - chMem0))

    -- R2: GetSelector(nil, nil) must not throw "table index is nil"
    local okNilSel = pcall(Data.GetView, Data, nil, 0, nil)
    assert(okNilSel, "Data:GetView(nil, 0, nil) must not throw on nil sessionType/sessionID")

    -- 1d. 12.x secret-sentinel combat values + transition back to IDENTICAL pre-secret plain values!
    -- Prime row 1 with exact plain values BEFORE switching to secrets so every cache invalidation is tested!
    mockSources = buildRawSources(1, 5000)
    win.sessionType = 2
    sessionDuration = 20.0
    Data._eventFrame.scripts.OnEvent(Data._eventFrame, "DAMAGE_METER_COMBAT_SESSION_UPDATED", 0, nil)
    Data:Refresh()
    assert(win.rows[1].Icon.texture == 1001 and win.rows[1].Name.text == "1. Player1"
        and win.rows[1].Bar.maxVal == 5000 and win.SessionTimer.text == "[0:20]")

    local secName = SecretSentinel.MakeSecretSentinel()
    local secIcon = SecretSentinel.MakeSecretSentinel()
    local secClass = SecretSentinel.MakeSecretSentinel()
    local secAmt = SecretSentinel.MakeSecretSentinel()
    local secDps = SecretSentinel.MakeSecretSentinel()
    local secDur = SecretSentinel.MakeSecretSentinel()
    local secRank = SecretSentinel.MakeSecretSentinel()
    mockSources = {
        {
            name = secName,
            classFilename = secClass,
            specIconID = secIcon,
            totalAmount = secAmt,
            amountPerSecond = secDps,
            isLocalPlayer = true,
            sourceGUID = SecretSentinel.MakeSecretSentinel(),
        },
    }
    sessionDuration = secDur
    resetCounts()
    Data._eventFrame.scripts.OnEvent(Data._eventFrame, "DAMAGE_METER_COMBAT_SESSION_UPDATED", 0, nil)
    Data:Refresh()
    assert(rawequal(win.rows[1].Icon.texture, secIcon), "secret specIconID must pass directly to SetTexture")
    assert(counts.nameSetFormattedText == 1 and rawequal(win.rows[1].Name.formattedArgs[2], secName),
        "secret name must pass directly to SetFormattedText")
    assert(rawequal(win.rows[1].Bar.maxVal, secAmt) and rawequal(win.rows[1].Bar.barVal, secAmt),
        "secret amounts must pass directly to StatusBar sinks")
    assert(counts.timerSetText == 1 and rawequal(win.SessionTimer.text, secDur),
        "secret duration must pass through to SessionTimer")
    -- Also verify secret rank directly does NOT boolean-test secret (Astra R1 Standards)
    local okSecRank = pcall(win._SetRowSource, win, win.rows[1], {
        rank = secRank, name = "Player1", classFilename = "WARRIOR", specIconID = 1001,
        totalAmount = 5000, amountPerSecond = 500, isLocalPlayer = true,
    }, 5000)
    assert(okSecRank, "_SetRowSource with secret rank must not throw boolean-test error")

    -- Re-apply secret row so all 6 diff caches are in post-secret state, then restore IDENTICAL pre-secret plain data!
    Data._eventFrame.scripts.OnEvent(Data._eventFrame, "DAMAGE_METER_COMBAT_SESSION_UPDATED", 0, nil)
    Data:Refresh()
    mockSources = buildRawSources(1, 5000)
    sessionDuration = 20.0
    resetCounts()
    Data._eventFrame.scripts.OnEvent(Data._eventFrame, "DAMAGE_METER_COMBAT_SESSION_UPDATED", 0, nil)
    Data:Refresh()
    assert(counts.setTexture >= 1 and win.rows[1].Icon.texture == 1001,
        "plain icon must actually call SetTexture when restoring identical pre-secret icon")
    assert(counts.nameSetText >= 1 and win.rows[1].Name.text == "1. Player1",
        "plain name must actually call SetText when restoring identical pre-secret name")
    assert(counts.setBarColor >= 1,
        "plain bar color must actually call SetStatusBarColor when restoring identical pre-secret class")
    assert(counts.valueSetText >= 1,
        "plain value text must actually call SetText when restoring identical pre-secret amounts")
    assert(counts.setMinMax >= 1 and counts.setValue >= 1
        and win.rows[1].Bar.maxVal == 5000 and win.rows[1].Bar.barVal == 5000,
        "plain bar min/max and value must actually repaint when restoring identical pre-secret amounts")
    assert(counts.timerSetText >= 1 and win.SessionTimer.text == "[0:20]",
        "plain duration must actually call SetText when restoring identical pre-secret duration")

    -- R6 (Astra R5 mutation gap): Data:Refresh() MUST wipe dirty subtables inside _dirtyPool
    -- so a later single-type dirty on the same selector does NOT re-fetch previously dirtied types!
    local viewDmgType0 = Data:GetView(1, 0, nil)
    local viewHealType2 = Data:GetView(1, 2, nil)
    local gen0Before, gen2Before = viewDmgType0.generation, viewHealType2.generation
    Data._eventFrame.scripts.OnEvent(Data._eventFrame, "DAMAGE_METER_COMBAT_SESSION_UPDATED", 0, nil)
    Data:Refresh()
    assert(viewDmgType0.generation > gen0Before and viewHealType2.generation == gen2Before)
    local gen0AfterFirst = viewDmgType0.generation
    Data._eventFrame.scripts.OnEvent(Data._eventFrame, "DAMAGE_METER_COMBAT_SESSION_UPDATED", 2, nil)
    Data:Refresh()
    assert(viewHealType2.generation > gen2Before and viewDmgType0.generation == gen0AfterFirst,
        "Data:Refresh must wipe pooled dirty subtables so type 0 is not re-fetched when only type 2 is dirtied")

    -- ClearCachedViews keeps Data._dirty reference intact
    Data:ClearCachedViews()
    assert(rawequal(Data._dirty, initialDirtyRef) and next(Data._dirty) == nil,
        "ClearCachedViews must wipe(self._dirty) in place")

    SecretSentinel.RestoreSecretStub(prevSecret)
    print("OK [1/3]: QUI_DamageMeter pooling, structured keys, diff-gating, and secret safety")
end

---------------------------------------------------------------------------
-- 2. QUI_Reminders/spell_reminders: 0 Hz idle & exact-deadline scheduling
---------------------------------------------------------------------------
do
    local prevSecret = SecretSentinel.InstallSecretStub()
    local H = (dofile("tests/helpers/spell_reminders.lua"))({ deferRuntime = true })

    local tickerCalls = 0
    local activeTimers = {}
    local allTimers = {}
    _G.C_Timer = {
        NewTicker = function(_, fn)
            tickerCalls = tickerCalls + 1
            local t = { kind = "ticker", callback = fn, cancelled = false }
            function t:Cancel() self.cancelled = true; activeTimers[self] = nil end
            activeTimers[t] = true
            allTimers[#allTimers + 1] = t
            return t
        end,
        NewTimer = function(delay, fn)
            local t = { kind = "timer", delay = delay, fireAt = H.now + delay, callback = fn, cancelled = false }
            function t:Cancel() self.cancelled = true; activeTimers[self] = nil end
            activeTimers[t] = true
            allTimers[#allTimers + 1] = t
            return t
        end,
    }

    local function activeTimerList()
        local out = {}
        for t in pairs(activeTimers) do
            if not t.cancelled then out[#out + 1] = t end
        end
        table.sort(out, function(a, b) return (a.fireAt or 0) < (b.fireAt or 0) end)
        return out
    end

    local function fireNextTimer()
        local list = activeTimerList()
        assert(#list > 0, "expected an active timer to fire")
        local t = list[1]
        if t.fireAt and t.fireAt > H.now then H.now = t.fireAt end
        activeTimers[t] = nil
        t.callback()
        return t
    end

    -- Expose remaining duration object controlled by test
    local durationRemaining = {}
    local evalCalls = 0
    _G.C_Spell.GetSpellCooldownDuration = function(id)
        return {
            GetRemainingDuration = function() return durationRemaining[id] end,
            EvaluateRemainingDuration = function()
                evalCalls = evalCalls + 1
                return 1
            end,
        }
    end

    H.LoadRuntime()
    local R = H.R

    -- 2a. Idle out-of-combat cost: 0 Hz when solo or non-PI (0 NewTicker, 0 active NewTimer)
    H.grouped = false
    local piCfg = R.Add(10060)
    assert(tickerCalls == 0, "spell_reminders must NEVER start a permanent NewTicker")
    assert(#activeTimerList() == 0, "solo ready PI with showWhenReady=false must schedule 0 timers when idle")

    local innervate = R.Add(29166)
    innervate.classID = 0 -- allow for test Priest class
    innervate.showWhenReady = true
    innervate.readyDuration = 5
    innervate.showBeforeReady = true
    innervate.beforeReadyTime = 3
    innervate.ttsCountdown = true
    innervate.countdownStart = 5
    innervate.earlySound = true
    innervate.readySound = true
    innervate.sound = "QUI Reminder Bell"
    R.Refresh()

    -- Ready with readyDuration = 5: schedules ONE exact timer for ~5s, then parks at 0 Hz!
    local timers = activeTimerList()
    assert(#timers == 1 and timers[1].delay >= 5 and timers[1].delay <= 5.05,
        "readyDuration=5 must schedule one exact ~5s hide timer, got " .. tostring(timers[1] and timers[1].delay))
    assert(R.hosts[29166].icon.shown, "ready reminder icon should be shown before readyDuration expires")
    fireNextTimer()
    assert(not R.hosts[29166].icon.shown, "ready reminder icon must hide at readyDuration deadline")
    assert(#activeTimerList() == 0 and tickerCalls == 0,
        "after readyDuration expires, runtime must park at 0 Hz with 0 active timers")

    -- 2b. Exact deadlines across 60s cooldown -> countdown 5..1 -> early alert -> ready -> hide -> 0 Hz
    H.emit("UNIT_SPELLCAST_SUCCEEDED", "player", "cast1", 29166)
    timers = activeTimerList()
    assert(#timers == 1 and timers[1].delay >= 0.25 and timers[1].delay <= 0.3,
        "cast suppression must schedule ~0.25s wake timer")

    local cdStart = H.now
    H.cooldowns[29166] = { isActive = true, isEnabled = true, startTime = cdStart, duration = 60, modRate = 1 }
    H.emit("SPELL_UPDATE_COOLDOWN")
    -- Advance past 0.25s cast suppression
    fireNextTimer()
    timers = activeTimerList()
    assert(#timers == 1, "60s cooldown must schedule exactly one deadline timer")
    assert(timers[1].delay >= 54.5 and timers[1].delay <= 55.0,
        "must jump directly to countdownStart=5 threshold (~54.75s), not poll at 0.1s; got " .. tostring(timers[1].delay))

    -- Fire at remaining = 5s -> speaks "5", schedules ~1s to 4s
    H.speech = {}
    H.sounds = {}
    fireNextTimer()
    assert(H.speech[#H.speech] == "5", "must speak 5 at countdownStart boundary")
    timers = activeTimerList()
    assert(#timers == 1 and timers[1].delay >= 0.95 and timers[1].delay <= 1.05,
        "countdown must step 1s at a time")

    -- Fire 4, 3 (enters early alert!), 2, 1, 0 (becomes ready!)
    fireNextTimer()
    assert(H.speech[#H.speech] == "4")
    fireNextTimer()
    assert(H.speech[#H.speech] == "3")
    assert(R.hosts[29166].icon.shown and #H.sounds == 1,
        "early alert must show and play sound right at beforeReadyTime=3")
    fireNextTimer()
    assert(H.speech[#H.speech] == "2")
    fireNextTimer()
    assert(H.speech[#H.speech] == "1")
    -- Cooldown expires at cdStart + 60
    H.cooldowns[29166] = { isActive = false, isEnabled = true, startTime = 0, duration = 0 }
    fireNextTimer()
    assert(#H.sounds == 2 and R.hosts[29166].icon.shown,
        "ready transition must show icon and play ready sound on time")
    -- Hide after readyDuration = 5 -> back to 0 Hz!
    fireNextTimer()
    assert(not R.hosts[29166].icon.shown and #activeTimerList() == 0,
        "must return to 0 Hz idle after readyDuration finishes")

    -- 2b-extra (Astra R1 mutant): early-alert deadline wakes even with TTS countdown disabled!
    innervate.ttsCountdown = false
    H.cooldowns[29166] = { isActive = true, isEnabled = true, startTime = H.now, duration = 60, modRate = 1 }
    H.emit("SPELL_UPDATE_COOLDOWN")
    timers = activeTimerList()
    assert(#timers == 1 and timers[1].delay >= 56.9 and timers[1].delay <= 57.1,
        "with ttsCountdown=false, 60s CD with beforeReadyTime=3 must wake at ~57s, got " .. tostring(timers[1] and timers[1].delay))
    H.cooldowns[29166] = { isActive = false, isEnabled = true, startTime = 0, duration = 0 }
    H.emit("SPELL_UPDATE_COOLDOWN")
    fireNextTimer() -- readyDuration hide
    assert(#activeTimerList() == 0)
    innervate.ttsCountdown = true

    -- PI grace window exact wake (tested in-group; disable cell-frame features so only deadline wake timer is active)
    H.grouped = true
    local prevPartyGlow, prevRaidGlow = piCfg.pi.party.glow, piCfg.pi.raid.glow
    local prevPartyDur, prevRaidDur = piCfg.pi.party.duration, piCfg.pi.raid.duration
    local prevWhisperGlow = piCfg.pi.whisper.glow
    local prevFocusEnabled = piCfg.pi.focus.enabled
    piCfg.pi.party.glow = false
    piCfg.pi.raid.glow = false
    piCfg.pi.party.duration = false
    piCfg.pi.raid.duration = false
    piCfg.pi.whisper.glow = false
    piCfg.pi.focus.enabled = false
    piCfg.pi.party.alert = true
    piCfg.pi.grace = 10
    piCfg.pi.onlyWhenReady = true
    R.Refresh()
    local piStart = H.now
    H.cooldowns[10060] = { isActive = true, isEnabled = true, startTime = piStart, duration = 120, modRate = 1 }
    H.emit("SPELL_UPDATE_COOLDOWN")
    timers = activeTimerList()
    assert(#timers == 1 and timers[1].delay >= 109.9 and timers[1].delay <= 110.1,
        "PI grace=10 on 120s CD must wake at ~110s, got " .. tostring(timers[1] and timers[1].delay))
    fireNextTimer()
    assert(H.T.alerts[1] and H.T.alerts[1].container.enabled, "PI tracking must activate right when grace window begins")
    -- Finish PI cooldown -> parks at 0 Hz!
    H.cooldowns[10060] = { isActive = false, isEnabled = true, startTime = 0, duration = 0 }
    fireNextTimer()
    assert(#activeTimerList() == 0, "PI ready without cell glow must park at 0 Hz")
    piCfg.pi.party.glow, piCfg.pi.raid.glow = prevPartyGlow, prevRaidGlow
    piCfg.pi.party.duration, piCfg.pi.raid.duration = prevPartyDur, prevRaidDur
    piCfg.pi.whisper.glow = prevWhisperGlow
    piCfg.pi.focus.enabled = prevFocusEnabled
    H.grouped = false
    R.Refresh()

    -- 2c. Secret-duration combat cooldown keeps bounded active poll until ready, then parks
    --     R8 (Opus R7 F1): A newly needed 0.2s poll MUST preempt a pending later readable deadline (~29s)!
    local secretNum = SecretSentinel.MakeSecretSentinel()
    H.combat = true
    H.cooldowns[29166] = { isActive = true, isEnabled = true, startTime = H.now, duration = 30, modRate = 1 }
    H.emit("SPELL_UPDATE_COOLDOWN")
    timers = activeTimerList()
    assert(#timers == 1 and timers[1].delay >= 24.9 and timers[1].delay <= 25.1,
        "precondition: readable 30s cooldown schedules ~25s deadline before countdownStart=5, got " .. tostring(timers[1] and timers[1].delay))
    H.now = H.now + 1
    H.cooldowns[29166] = { isActive = true, isEnabled = true, startTime = secretNum, duration = secretNum, modRate = secretNum }
    durationRemaining[29166] = secretNum
    evalCalls = 0
    H.emit("SPELL_UPDATE_COOLDOWN")
    assert(evalCalls >= 1, "nativeEarly curve evaluation must run on secret combat cooldown")
    timers = activeTimerList()
    assert(#timers == 1 and timers[1].delay == 0.2,
        "secret combat cooldown must preempt pending later deadline with bounded 0.2s active poll, got " .. tostring(timers[1] and timers[1].delay))
    -- Astra R11 Standards: exercise >10 consecutive polls (12) so secret cooldown cannot degrade into bounded expired-lag path!
    for poll = 1, 12 do
        fireNextTimer()
        assert(evalCalls >= 1 + poll and #activeTimerList() == 1 and activeTimerList()[1].delay == 0.2,
            "Astra R11 Standards: secret cooldown must keep 0.2s polling past 10 ticks (poll=" .. poll
                .. ", timers=" .. #activeTimerList() .. ")")
    end
    -- Cooldown finishes -> poll stops!
    H.cooldowns[29166] = { isActive = false, isEnabled = true, startTime = 0, duration = 0 }
    durationRemaining[29166] = nil
    H.emit("SPELL_UPDATE_COOLDOWN")
    fireNextTimer() -- readyDuration=5 hide
    assert(#activeTimerList() == 0, "after secret cooldown ends and hides, active poll must stop (0 Hz)")
    H.combat = false

    -- 2d. Restriction-lift recovery without permanent 1 Hz maintenance ticker
    local discoverCalls = 0
    local origDiscover = H.T.Discover
    H.T.Discover = function(...)
        discoverCalls = discoverCalls + 1
        return origDiscover(...)
    end
    H.secretAuras = true
    R.Refresh()
    assert(R.pending == true, "restricted refresh must defer initialization")
    H.secretAuras = false
    H.emit("ADDON_RESTRICTION_STATE_CHANGED")
    assert(not R.pending and discoverCalls >= 1, "restriction lift must drain pending refresh and discover frames")
    assert(#activeTimerList() == 0 and tickerCalls == 0,
        "restriction lift when idle must leave 0 active timers and 0 permanent tickers")

    -- 2e. Previews show with 0 timers and clear on PLAYER_REGEN_DISABLED
    R.Preview(10060, true)
    assert(R.hosts[10060].icon.shown and #activeTimerList() == 0,
        "static preview must show icon with 0 polling timers")
    H.combat = true
    H.emit("PLAYER_REGEN_DISABLED")
    assert(not R.previews[10060] and not R.hosts[10060].icon.shown,
        "combat start must clear previews")
    H.combat = false
    H.emit("PLAYER_REGEN_ENABLED")

    -- 2f. R2 (Astra R1 P1 #2): Held / inactive spell (isEnabled=false, isActive=false, duration=0)
    --     MUST NOT poll while idle, disabled reminder cast must NOT schedule 255ms wake, and lag polls are bounded!
    H.cooldowns[29166] = { isActive = false, isEnabled = false, startTime = 0, duration = 0 }
    H.emit("SPELL_UPDATE_COOLDOWN")
    assert(#activeTimerList() == 0, "held spell (isEnabled=false) must schedule 0 wake timers")
    innervate.enabled = false
    H.cooldowns[29166] = { isActive = false, isEnabled = true, startTime = 0, duration = 0 }
    R.Refresh()
    H.emit("UNIT_SPELLCAST_SUCCEEDED", "player", "cast_disabled", 29166)
    assert(#activeTimerList() == 0, "disabled reminder cast must NOT schedule 255ms cast-gap timer")
    innervate.enabled = true
    H.now = H.now + 1 -- clear cast gap from disabled cast above
    R.Refresh()
    -- Non-secret expired lag (isActive=true, rem=0):
    -- R3 (Astra R2 P2 #4): 10 unrelated SPELL_UPDATE_CHARGES at same timestamp MUST NOT exhaust retry window!
    H.cooldowns[29166] = { isActive = true, isEnabled = true, startTime = H.now - 10, duration = 5, modRate = 1 }
    H.emit("SPELL_UPDATE_COOLDOWN")
    for _ = 1, 12 do
        H.emit("SPELL_UPDATE_CHARGES")
    end
    assert(#activeTimerList() == 1,
        "12 unrelated same-timestamp events at expired cooldown must NOT exhaust lag polling window")
    -- API becomes ready 250ms later -> wake timer still fires and detects ready!
    H.now = H.now + 0.25
    H.cooldowns[29166] = { isActive = false, isEnabled = true, startTime = 0, duration = 0 }
    fireNextTimer()
    assert(R.states[29166].cooldown and R.states[29166].cooldown.ready == true,
        "lag wake timer after unrelated event burst must still detect ready 250ms later")
    if #activeTimerList() > 0 then fireNextTimer() end
    -- Sustained expired API lag MUST still stop after bounded 10-interval window (~2.0s)!
    H.cooldowns[29166] = { isActive = true, isEnabled = true, startTime = H.now - 10, duration = 5, modRate = 1 }
    H.emit("SPELL_UPDATE_COOLDOWN")
    local lagTicks = 0
    while #activeTimerList() > 0 and lagTicks < 25 do
        lagTicks = lagTicks + 1
        fireNextTimer()
    end
    assert(lagTicks >= 8 and lagTicks <= 11 and #activeTimerList() == 0,
        "sustained transient API lag must stop after bounded ~2s window, ran " .. lagTicks)
    H.cooldowns[29166] = { isActive = false, isEnabled = true, startTime = 0, duration = 0 }
    H.emit("SPELL_UPDATE_COOLDOWN")
    if #activeTimerList() > 0 then fireNextTimer() end

    -- 2g. R2 (Astra R1 P1 #3 + Opus R1 #6): Estimate enabled + secret duration MUST keep 0.2s active poll
    --     AND ADDON_RESTRICTION_STATE_CHANGED with R.pending==nil MUST re-evaluate & replace stale timer!
    innervate.useEstimate = true
    innervate.estimatedCooldown = 120
    innervate.beforeReadyTime = 3
    H.combat = true
    H.emit("UNIT_SPELLCAST_SUCCEEDED", "player", "cast_est", 29166)
    H.cooldowns[29166] = { isActive = true, isEnabled = true, startTime = secretNum, duration = secretNum, modRate = secretNum }
    durationRemaining[29166] = secretNum
    fireNextTimer() -- clear 0.25s cast gap
    evalCalls = 0
    timers = activeTimerList()
    assert(#timers == 1 and timers[1].delay == 0.2,
        "estimated secret cooldown with duration object must keep 0.2s poll (not sleep 117s), got " .. tostring(timers[1] and timers[1].delay))
    fireNextTimer()
    assert(evalCalls >= 1, "active poll alongside estimate must keep evaluating nativeEarly curve")
    -- Now lift restrictions with R.pending == nil and expose exact plain 20s remaining -> timer must switch to exact deadline!
    R.pending = nil
    H.combat = false
    H.cooldowns[29166] = { isActive = true, isEnabled = true, startTime = H.now, duration = 20, modRate = 1 }
    durationRemaining[29166] = 20
    H.emit("ADDON_RESTRICTION_STATE_CHANGED")
    timers = activeTimerList()
    assert(#timers == 1 and timers[1].delay >= 14.9 and timers[1].delay <= 15.1,
        "ADDON_RESTRICTION_STATE_CHANGED (R.pending=nil) must re-evaluate cooldown & replace stale poll, got " .. tostring(timers[1] and timers[1].delay))
    innervate.useEstimate = false
    H.cooldowns[29166] = { isActive = false, isEnabled = true, startTime = 0, duration = 0 }
    durationRemaining[29166] = nil
    H.emit("SPELL_UPDATE_COOLDOWN")
    if #activeTimerList() > 0 then fireNextTimer() end

    -- 2h. R2/R3 (Astra R1 P2 #4 + R2 mutant): PI whisper-only grace window schedules exact 110s deadline
    --     AND accepts whisper even with onlyWhenReady=false and no intervening cooldown events!
    H.grouped = true
    piCfg.pi.onlyWhenReady = false
    piCfg.pi.grace = 10
    piCfg.pi.whisper.enabled = true
    piCfg.pi.whisper.glow = false
    piCfg.pi.whisper.mode = "priority"
    piCfg.pi.whisper.names = { "Mage" }
    piCfg.pi.party.enabled = false
    piCfg.pi.raid.enabled = false
    piCfg.pi.focus.enabled = false
    R.Refresh()
    H.combat = true
    local wStart = H.now
    H.cooldowns[10060] = { isActive = true, isEnabled = true, startTime = wStart, duration = 120, modRate = 1 }
    H.emit("SPELL_UPDATE_COOLDOWN")
    timers = activeTimerList()
    assert(#timers == 1 and timers[1].delay >= 109.9 and timers[1].delay <= 110.2,
        "whisper-only grace=10 with onlyWhenReady=false must schedule ~110s deadline, got "
            .. tostring(timers[1] and timers[1].delay))
    H.now = wStart + 115 -- 5s remaining <= 10s grace, NO intervening cooldown events!
    H.emit("CHAT_MSG_WHISPER", "pi please", "Mage-Realm")
    assert(H.T.request ~= nil and H.T.request.name == "Mage",
        "PI whisper at 115s of 120s CD (grace=10, onlyWhenReady=false) must be accepted")
    H.T.ClearRequest()
    H.combat = false
    H.cooldowns[10060] = { isActive = false, isEnabled = true, startTime = 0, duration = 0 }
    H.emit("SPELL_UPDATE_COOLDOWN")

    -- 2i. R2/R3/R4 (Astra R2/R3 + Opus R3):
    --     (1) All PI scopes disabled (even with 0 frames!) -> 0 PI cell timers & 0 discovery retries!
    --     (2) Raid-only glow while in party & alert-only duration -> 0 PI cell timers!
    --     (3) Focus-only glow enabled -> recycled cell rebinds cleanly with 0 recurring Discover() calls!
    --     (4) Bounded discovery retry caps at 8, AND partial frame publication (party1 present, party2 late) recovers!
    --     (5) Estimated secret cooldown with durObj == nil still polls at ACTIVE_POLL_DELAY (0.2s), never sleeps ~116s!
    H.units.party2.role = "DAMAGER"
    piCfg.pi.party.enabled = false
    piCfg.pi.party.glow = true -- enabled=false must suppress cell timer even when glow=true!
    piCfg.pi.raid.enabled = false
    piCfg.pi.raid.glow = true
    piCfg.pi.focus.enabled = false
    piCfg.pi.focus.glow = true
    piCfg.pi.whisper.enabled = false
    piCfg.pi.whisper.glow = true
    H.ns.QUI_GroupFrames.unitFrameMap = {}
    H.T.cells = {}
    H.emit("GROUP_ROSTER_UPDATE")
    assert(#activeTimerList() == 0 and H.T.needsDiscoveryRetry == false,
        "when all PI scopes are disabled with 0 frames, must schedule 0 timers & 0 discovery retries (Astra R3 #5)")
    -- Raid-only glow while in a party -> 0 Hz cell sync and 0 discovery retries!
    piCfg.pi.raid.enabled = true
    piCfg.pi.raid.glow = true
    H.ns.QUI_GroupFrames.unitFrameMap = { party1 = { H.cell } }
    H.emit("GROUP_ROSTER_UPDATE")
    assert(#activeTimerList() == 0 and H.T.needsDiscoveryRetry == false,
        "raid-only glow while in a party must schedule 0 Hz PI cell timer (Astra R3 #5)")
    piCfg.pi.raid.enabled = false
    -- Alert-only duration (party glow=false, duration=true, durationHost="alert") -> 0 Hz cell sync!
    piCfg.pi.party.enabled = true
    piCfg.pi.party.glow = false
    piCfg.pi.party.duration = true
    piCfg.pi.durationHost = "alert"
    H.emit("GROUP_ROSTER_UPDATE")
    assert(#activeTimerList() == 0 and H.T.needsDiscoveryRetry == false,
        "alert-only PI duration (glow=false, durationHost='alert') must schedule 0 Hz PI cell timer (Astra R3 #5)")
    piCfg.pi.party.enabled = false
    piCfg.pi.durationHost = "both"
    -- Now enable ONLY focus scope (focus-only glow!) and verify recycled cell updates with ZERO Discover() calls!
    piCfg.pi.focus.enabled = true
    piCfg.pi.focus.glow = true
    H.cell.unit = "party1"
    H.focus = "party1"
    R.Refresh()
    local discoverSpyCalls = 0
    local origDiscover = H.T.Discover
    H.T.Discover = function(...)
        discoverSpyCalls = discoverSpyCalls + 1
        return origDiscover(...)
    end
    H.cell.unit = "party2"
    H.focus = "party2"
    H.cell:SetSize(200, 90)
    assert(#activeTimerList() == 1, "focus-only glow enabled must arm PI cell sync timer (got " .. #activeTimerList() .. ")")
    fireNextTimer()
    H.T.Discover = origDiscover
    assert(discoverSpyCalls == 0,
        "PI cell sync must use lightweight Update(), NEVER recurring full Discover() (calls=" .. discoverSpyCalls .. ")")
    assert(H.T.cells[H.cell].container.boundUnit == "party2",
        "focus-only PI cell sync must rebind recycled cell to party2, got " .. tostring(H.T.cells[H.cell].container.boundUnit))
    local glowPt = H.T.cells[H.cell].art.proc.points[1]
    assert(glowPt and glowPt[4] == -40,
        "PI cell sync must resize glow x-offset from -9.6 to -40 on resized cell, got " .. tostring(glowPt and glowPt[4]))
    H.focus = nil
    piCfg.pi.focus.enabled = false
    -- Bounded discovery retry: when frames stay missing, retries stop cleanly at 8 (never infinite!)
    piCfg.pi.party.enabled = true
    piCfg.pi.party.glow = true
    piCfg.pi.party.duration = true
    piCfg.pi.party.alert = true
    H.ns.QUI_GroupFrames.unitFrameMap = {}
    H.T.cells = {}
    H.emit("GROUP_ROSTER_UPDATE")
    assert(H.T.needsDiscoveryRetry == true, "missing group frames in group must arm bounded discovery retry")
    local discRetryCount = 0
    while #activeTimerList() > 0 and discRetryCount < 20 do
        discRetryCount = discRetryCount + 1
        fireNextTimer()
    end
    assert(discRetryCount == 8 and #activeTimerList() == 0,
        "discovery retry must stop strictly at MAX_DISCOVERY_RETRIES=8, ran " .. discRetryCount)
    -- Partial PI frame publication (Astra R3 #3 & Opus R3 P3): party1 present, party2 late ->
    -- MUST keep needsDiscoveryRetry=true until party2 publishes, then discover party2 & clear retry flag!
    local cell2 = _G.CreateFrame("Button")
    cell2.unit = "party2"
    cell2:SetSize(120, 40)
    H.cell.unit = "party1"
    H.ns.QUI_GroupFrames.unitFrameMap = { party1 = { H.cell } }
    H.emit("GROUP_ROSTER_UPDATE")
    assert(H.T.cells[H.cell] and H.T.cells[H.cell].available == true and H.T.needsDiscoveryRetry == true,
        "partial frame publication (party1 present, party2 missing) must keep needsDiscoveryRetry=true")
    H.ns.QUI_GroupFrames.unitFrameMap = { party1 = { H.cell }, party2 = { cell2 } }
    fireNextTimer()
    assert(H.T.cells[cell2] and H.T.cells[cell2].available == true and H.T.needsDiscoveryRetry == false,
        "bounded discovery retry must discover late party2 frame and clear needsDiscoveryRetry")

    -- R5 (Astra R4 P1): previously valid cell frame becoming forbidden MUST NOT call GetWidth() / throw in T.Update()!
    local forbidGetWidthCalls = 0
    local origCell2GetWidth = cell2.GetWidth
    local origCell2IsForbidden = cell2.IsForbidden
    cell2.IsForbidden = function() return true end
    cell2.GetWidth = function(...)
        forbidGetWidthCalls = forbidGetWidthCalls + 1
        error("forbidden frame GetWidth must not be called")
    end
    local okForbid, errForbid = pcall(H.T.Update)
    cell2.IsForbidden = origCell2IsForbidden
    cell2.GetWidth = origCell2GetWidth
    assert(okForbid and forbidGetWidthCalls == 0,
        "forbidden cell frame must skip ConfigureRecord/GetWidth without throwing: " .. tostring(errForbid))

    -- R5 (Astra R4 P2 #2): Replacing party1's published frame in unitFrameMap after discovery is detected
    -- on the next 1s PI cell sync tick (HasUnseenPublishedFrame -> Discover) and binds the replacement frame!
    local cell1Replacement = _G.CreateFrame("Button")
    cell1Replacement.unit = "party1"
    cell1Replacement:SetSize(140, 44)
    H.ns.QUI_GroupFrames.unitFrameMap = { party1 = { cell1Replacement }, party2 = { cell2 } }
    assert(#activeTimerList() == 1, "active PI cell tracking must have 1s sync timer armed before replacement")
    fireNextTimer()
    assert(H.T.cells[cell1Replacement] and H.T.cells[cell1Replacement].available == true
        and H.T.cells[H.cell] and H.T.cells[H.cell].available == false,
        "replacement party1 frame must be discovered and bound on the next 1s PI sync tick")
    -- Restore original H.cell mapping while keeping total published count == expectedAvailable (2):
    -- { cell1Replacement (avail=true), H.cell (avail=false) } with cell2 omitted -> pins rec.available guard (M5)!
    H.ns.QUI_GroupFrames.unitFrameMap = { party1 = { cell1Replacement, H.cell } }
    fireNextTimer()
    assert(H.T.cells[H.cell] and H.T.cells[H.cell].available == true
        and H.T.cells[cell1Replacement] and H.T.cells[cell1Replacement].available == true,
        "Opus R5 #2 / Astra R6: re-publishing previously unavailable known frame at constant count must restore available=true")
    H.ns.QUI_GroupFrames.unitFrameMap = { party1 = { H.cell }, party2 = { cell2 } }
    fireNextTimer()

    -- R6 (Astra R5 P2 #1): Removing party1 from unitFrameMap WITHOUT replacement must retire its record & glow!
    assert(H.T.cells[H.cell].available == true and H.T.cells[H.cell].live == true)
    H.ns.QUI_GroupFrames.unitFrameMap = { party2 = { cell2 } }
    fireNextTimer()
    assert(H.T.cells[H.cell].available == false and H.T.cells[H.cell].live == false,
        "Astra R5 P2 #1: removing party1 from unitFrameMap without replacement must retire its record & disable glow")
    -- Restore party1 cell cleanly
    H.ns.QUI_GroupFrames.unitFrameMap = { party1 = { H.cell }, party2 = { cell2 } }
    fireNextTimer()
    assert(H.T.cells[H.cell].available == true)

    -- R6 (Opus R5 gap #3 + Astra R5 P3 #1):
    --   (a) Unitless published header (_G.CompactRaidFrameContainer) must NOT trigger Discover()!
    --   (b) HasUnseenFrame with populated headers allocates 0 bytes across 1,000 warmed calls!
    do
        local unitlessRoot = CreateFrame("Frame")
        local hdr1 = CreateFrame("Frame")
        local hdrChild1 = CreateFrame("Frame", nil, hdr1)
        hdrChild1.unit = nil
        local hdr2 = CreateFrame("Frame")
        local hdrChild2 = CreateFrame("Frame", nil, hdr2)
        hdrChild2.unit = nil
        local prevCRF = _G.CompactRaidFrameContainer
        local prevCRF1 = _G.CompactRaidFrame1
        local prevElv1, prevElv2 = _G.ElvUF_Party, _G.ElvUF_Raid1
        _G.CompactRaidFrameContainer = unitlessRoot
        _G.CompactRaidFrame1 = H.cell -- Opus R6 P3 #1 + Astra R6: same frame published via BOTH unitFrameMap and global!
        _G.ElvUF_Party = hdr1
        _G.ElvUF_Raid1 = hdr2
        local discoverOnUnitless = 0
        local origDiscU = H.T.Discover
        H.T.Discover = function(...)
            discoverOnUnitless = discoverOnUnitless + 1
            return origDiscU(...)
        end
        fireNextTimer()
        fireNextTimer()
        H.T.Discover = origDiscU
        assert(discoverOnUnitless == 0,
            "Opus R5 #3 / Opus R6 #1: unitless headers and duplicate-provider frames must trigger 0 Discover() calls (got "
                .. discoverOnUnitless .. ")")
        -- Zero-allocation check across 1,000 warmed HasUnseenFrame calls with headers!
        local hasUnseenFn = H.ns.SpellReminderFrames.HasUnseenFrame
        for _ = 1, 20 do hasUnseenFn(H.T.cells) end
        local jitMod2 = _G.jit
        local jitWasOn2 = jitMod2 and jitMod2.status and jitMod2.status()
        if jitMod2 and jitMod2.off then
            jitMod2.off()
            if jitMod2.flush then jitMod2.flush() end
        end
        collectgarbage("collect")
        collectgarbage("collect")
        collectgarbage("stop")
        local memBefore = collectgarbage("count")
        for _ = 1, 1000 do
            assert(hasUnseenFn(H.T.cells) == false)
        end
        local memDeltaKB = collectgarbage("count") - memBefore
        collectgarbage("restart")
        if jitWasOn2 and jitMod2 and jitMod2.on then
            jitMod2.on()
        end
        _G.CompactRaidFrameContainer = prevCRF
        _G.CompactRaidFrame1 = prevCRF1
        _G.ElvUF_Party, _G.ElvUF_Raid1 = prevElv1, prevElv2
        assert(memDeltaKB < 1.0,
            ("Astra R5 P3 #1: 1,000 warmed HasUnseenFrame calls with headers must allocate ~0 KB (got %.2f KB)"):format(memDeltaKB))
    end

    -- R5 (Astra R4 P2 #3 & Opus R4 test gaps):
    -- (a) Empty listed-only party -> 0 Hz PI cell sync!
    piCfg.pi.party.mode = "listed"
    piCfg.pi.names = {}
    H.emit("GROUP_ROSTER_UPDATE")
    assert(#activeTimerList() == 0, "empty listed-only party with 0 matching recipients must run at 0 Hz (Astra R4 P2 #3)")
    piCfg.pi.party.mode = "all"
    -- (b) Alert-only in-group focus suppressing party glows (exclusive focus priority in M.WatchScope!) -> 0 Hz!
    piCfg.pi.party.enabled = true
    piCfg.pi.party.glow = true
    piCfg.pi.focus.enabled = true
    piCfg.pi.focus.glow = false
    piCfg.pi.focus.duration = false
    piCfg.pi.focus.alert = true
    H.focus = "party1"
    R.Refresh()
    assert(#activeTimerList() == 0, "alert-only in-group focus suppressing party glows must run at 0 Hz (Astra R4 P2 #3)")
    -- (c) Opus R4 gap: focus-only glow with no focus (or out-of-group focus) -> 0 Hz!
    piCfg.pi.party.enabled = false
    piCfg.pi.focus.glow = true
    H.focus = nil
    R.Refresh()
    assert(#activeTimerList() == 0, "focus-only glow with no focus must run at 0 Hz")
    piCfg.pi.focus.enabled = false
    -- (d) Opus R5 gap #1 + Astra R5 mutation: party-only glow in a POPULATED raid -> 0 Hz; raid glow -> 1 Hz!
    H.units.raid1 = H.units.player
    H.units.raid2 = H.units.party1
    H.units.raid3 = H.units.party2
    local raidCell2 = CreateFrame("Frame")
    raidCell2.unit = "raid2"
    local raidCell3 = CreateFrame("Frame")
    raidCell3.unit = "raid3"
    local savedMapRaid = H.ns.QUI_GroupFrames.unitFrameMap
    H.ns.QUI_GroupFrames.unitFrameMap = { raid2 = { raidCell2 }, raid3 = { raidCell3 } }
    piCfg.pi.party.enabled = true
    piCfg.pi.party.glow = true
    piCfg.pi.raid.enabled = false
    piCfg.pi.raid.glow = true
    local savedInRaid = _G.IsInRaid
    _G.IsInRaid = function() return true end
    H.emit("GROUP_ROSTER_UPDATE")
    assert(#R.roster == 3 and #activeTimerList() == 0,
        "Opus R5 #1: party-only glow in a populated 3-member raid must run at 0 Hz")
    piCfg.pi.raid.enabled = true
    H.emit("GROUP_ROSTER_UPDATE")
    local raidSyncTimers = activeTimerList()
    assert(#raidSyncTimers == 1 and raidSyncTimers[1].delay >= 0.99 and raidSyncTimers[1].delay <= 1.01,
        "Opus R5 #1 / Astra R6: enabling raid glow in populated raid must arm 1.0s (1 Hz) sync")
    piCfg.pi.raid.enabled = false
    _G.IsInRaid = savedInRaid
    H.units.raid1, H.units.raid2, H.units.raid3 = nil, nil, nil
    H.ns.QUI_GroupFrames.unitFrameMap = savedMapRaid
    -- (e) Astra R5 P2 #3 + Opus R4 gap: whisper-only glow checks configured priority/rotation recipients!
    piCfg.pi.party.enabled = false
    piCfg.pi.whisper.enabled = true
    piCfg.pi.whisper.glow = true
    piCfg.pi.whisper.mode = "priority"
    piCfg.pi.whisper.names = {}
    piCfg.pi.whisper.rotation = {}
    H.ns.QUI_GroupFrames.unitFrameMap = { party1 = { H.cell } }
    H.emit("GROUP_ROSTER_UPDATE")
    assert(#activeTimerList() == 0 and H.T.needsDiscoveryRetry == false,
        "Astra R5 P2 #3: whisper-only glow with empty priority list must run at 0 Hz with 0 discovery retries")
    piCfg.pi.whisper.names = { "Mage" } -- matches covered party1 ("Mage"), NOT uncovered party2 ("Healer")
    H.emit("GROUP_ROSTER_UPDATE")
    assert(H.T.needsDiscoveryRetry == false and #activeTimerList() == 1,
        "Astra R5 P2 #3: covered listed whisper recipient with uncovered unlisted party2 must NOT arm discovery retry")
    piCfg.pi.whisper.names = { "Healer" } -- matches party2 ("Healer") which lacks a cell!
    H.emit("GROUP_ROSTER_UPDATE")
    assert(H.T.needsDiscoveryRetry == true and #activeTimerList() >= 1,
        "Astra R5 P2 #3: whisper-only glow with matching priority recipient must arm sync & discovery retry")
    piCfg.pi.whisper.mode = "rotation"
    piCfg.pi.whisper.names = {}
    piCfg.pi.whisper.rotation = {}
    H.emit("GROUP_ROSTER_UPDATE")
    assert(#activeTimerList() == 0 and H.T.needsDiscoveryRetry == false,
        "Astra R5 P2 #3: whisper-only rotation mode with empty rotation list must run at 0 Hz")
    piCfg.pi.whisper.rotation = { "Healer" }
    piCfg.pi.whisper.cycle = false
    H.T.Reset()
    H.emit("GROUP_ROSTER_UPDATE")
    assert(H.T.needsDiscoveryRetry == true and #activeTimerList() >= 1,
        "Astra R5 P2 #3: whisper-only rotation mode with matching recipient must arm sync & discovery retry")

    -- (e2) R7 (Astra R6 P2 #1): Exhausted non-repeating whisper rotation MUST park at 0 Hz (no 1 Hz sync,
    --      no discovery retry) AND T.Reset() MUST rearm tracking immediately!
    piCfg.pi.whisper.rotation = { "Mage" }
    piCfg.pi.whisper.cycle = false
    H.T.Reset()
    H.ns.QUI_GroupFrames.unitFrameMap = { party1 = { H.cell } }
    H.emit("GROUP_ROSTER_UPDATE")
    assert(#activeTimerList() == 1, "precondition: non-repeating rotation with cursor=1 arms 1 Hz sync")
    H.emit("UNIT_SPELLCAST_SUCCEEDED", "player", "castRot", 10060)
    H.now = H.now + 5 -- past cast-lag window; cooldown is ready
    H.emit("SPELL_UPDATE_COOLDOWN")
    assert(H.T.cursor == 2 and #activeTimerList() == 0,
        "Astra R6 P2 #1: exhausted non-repeating rotation must drop to 0 Hz (timers=" .. #activeTimerList() .. ")")
    H.ns.QUI_GroupFrames.unitFrameMap = {}
    H.T.Discover()
    assert(H.T.needsDiscoveryRetry == false and #activeTimerList() == 0,
        "Astra R6 P2 #1: exhausted non-repeating rotation must NOT arm discovery retry")
    H.T.Reset() -- simulates clicking "Reset Rotation" button!
    assert(H.T.cursor == 1 and H.T.needsDiscoveryRetry == true and #activeTimerList() >= 1,
        "Astra R6 P2 #1: T.Reset() must rearm discovery/sync when rotation resets")
    H.ns.QUI_GroupFrames.unitFrameMap = { party1 = { H.cell } }
    H.T.Reset()
    assert(#activeTimerList() == 1,
        "Astra R6 P2 #1: T.Reset() with covered cell must rearm 1 Hz sync immediately")

    -- (e2b) R8 (Opus R7 F2 + Astra R7 P2 #1, P2 #2, P3 #3, Standards):
    --   (1) Two-entry rotation with cursor=2: non-cycle ignores consumed prefix "Mage" and tracks suffix "Warlock";
    --       cycle wraps around and tracks "Mage"!
    piCfg.pi.whisper.rotation = { "Mage", "Warlock" }
    piCfg.pi.whisper.cycle = false
    H.T.cursor = 2
    H.ns.QUI_GroupFrames.unitFrameMap = { party1 = { H.cell } }
    H.emit("GROUP_ROSTER_UPDATE")
    assert(#activeTimerList() == 0,
        "Opus R7 F2: non-cycle rotation at cursor=2 must ignore consumed prefix 'Mage' (0 timers)")
    piCfg.pi.whisper.cycle = true
    H.emit("GROUP_ROSTER_UPDATE")
    assert(#activeTimerList() == 1,
        "Opus R7 F2: cycling rotation at cursor=2 must wrap around and track 'Mage' (1 Hz sync)")
    piCfg.pi.whisper.cycle = false
    local prevP2Name = H.units.party2.name
    H.units.party2.name = "Warlock"
    H.ns.QUI_GroupFrames.unitFrameMap = { party1 = { H.cell }, party2 = { cell2 } }
    H.emit("GROUP_ROSTER_UPDATE")
    assert(#activeTimerList() == 1,
        "Opus R7 F2: non-cycle rotation at cursor=2 must still track remaining suffix 'Warlock'")
    H.units.party2.name = prevP2Name
    --   (2) Direct T.Cast() (without R.Update) immediately parks 1 Hz sync on exhaustion!
    piCfg.pi.whisper.rotation = { "Mage" }
    piCfg.pi.whisper.cycle = false
    H.ns.QUI_GroupFrames.unitFrameMap = { party1 = { H.cell } }
    H.T.Reset()
    assert(#activeTimerList() == 1, "precondition: direct T.Cast test starts with 1 Hz sync")
    H.T.Cast()
    assert(H.T.cursor == 2 and #activeTimerList() == 0,
        "Astra R7 Standards: direct T.Cast() exhausting non-repeating rotation must park 1 Hz sync immediately")
    --   (3) Exhausted non-repeating rotation with missing frame cancels pending discovery retry immediately!
    H.ns.QUI_GroupFrames.unitFrameMap = {}
    H.T.Reset()
    assert(H.T.needsDiscoveryRetry == true and #activeTimerList() == 1 and activeTimerList()[1].delay == 0.25,
        "precondition: missing frame arms 0.25s discovery retry")
    H.T.Cast()
    assert(#activeTimerList() == 0,
        "Astra R7 P3 #3: direct T.Cast() exhausting rotation must cancel pending 0.25s discovery retry immediately")
    H.T.Reset()
    assert(#activeTimerList() == 1 and activeTimerList()[1].delay == 0.25,
        "precondition: missing frame rearmed before out-of-combat PI cast")
    H.emit("UNIT_SPELLCAST_SUCCEEDED", "player", "castExhDisc", 10060)
    local postCastTimers = activeTimerList()
    assert(#postCastTimers == 1 and postCastTimers[1].delay > 0.25,
        ("Astra R7 P3 #3: OOC PI cast exhausting rotation must cancel 0.25s discovery retry (left %d timers, first=%.3f)"):format(
            #postCastTimers, postCastTimers[1] and postCastTimers[1].delay or -1))
    H.now = H.now + 1
    H.emit("SPELL_UPDATE_COOLDOWN")
    assert(#activeTimerList() == 0, "after cast-gap clears, exhausted rotation with missing frame stays at 0 Hz")
    --   (4) Reset after exhausting all 8 discovery retries rearms discovery retry!
    H.T.Reset()
    local exhRetries = 0
    while #activeTimerList() > 0 and exhRetries < 20 do
        exhRetries = exhRetries + 1
        fireNextTimer()
    end
    assert(exhRetries == 8 and #activeTimerList() == 0 and H.T.needsDiscoveryRetry == true,
        "precondition: exhausted all 8 discovery retries while wantPI=true")
    H.T.Reset()
    assert(#activeTimerList() == 1 and activeTimerList()[1].delay == 0.25,
        "Astra R7 Standards: T.Reset() after exhausting 8 discovery retries must reset counter and rearm retry")
    --   (5) Standalone T.Reset() with showWhenReady=true, readyDuration=0 and live combat whisper restores ready icon!
    H.ns.QUI_GroupFrames.unitFrameMap = { party1 = { H.cell } }
    local prevShowReady, prevReadyDur = piCfg.showWhenReady, piCfg.readyDuration
    piCfg.showWhenReady = true
    piCfg.readyDuration = 0
    H.combat = true
    R.Refresh()
    H.emit("CHAT_MSG_WHISPER")
    assert(H.T.request ~= nil and R.hosts[10060].request.shown == true and R.hosts[10060].icon.shown == false,
        "precondition: live combat whisper shows request icon and hides normal ready icon")
    H.T.Reset()
    assert(H.T.request == nil and R.hosts[10060].request.shown == false and R.hosts[10060].icon.shown == true,
        "Astra R7 P2 #2: standalone T.Reset() must immediately restore normal ready icon")
    H.combat = false
    piCfg.showWhenReady, piCfg.readyDuration = prevShowReady, prevReadyDur
    R.Refresh()
    --   (6) Profile refresh callback (init.lua) with specs=nil succeeds cleanly and discovers ONCE (no double Discover)!
    piCfg.specs = nil
    local profDiscoverCalls = 0
    local origDiscProf = H.T.Discover
    H.T.Discover = function(...)
        profDiscoverCalls = profDiscoverCalls + 1
        return origDiscProf(...)
    end
    local okProfRef, errProfRef = pcall(H.profileRefresh)
    H.T.Discover = origDiscProf
    assert(okProfRef, "Astra R7 P2 #1: profileRefresh with specs=nil must not throw: " .. tostring(errProfRef))
    assert(type(piCfg.specs) == "table" and R.hosts[10060] ~= nil and profDiscoverCalls == 1,
        ("Astra R7 P2 #1 / Opus Nit #3: profileRefresh must normalize specs and call Discover once (got %d)"):format(profDiscoverCalls))
    -- Let innervate's freshly re-armed readyDuration=5 hide timer expire before (e3) checks exact timer count
    H.now = H.now + 6
    H.emit("SPELL_UPDATE_COOLDOWN")

    -- (e3) R7 (Astra R6 P2 #2): Self-only whisper list MUST keep 1 Hz sync armed, arm discovery retry when player cell missing,
    --      and track replacement player frames!
    piCfg.pi.whisper.mode = "priority"
    piCfg.pi.whisper.names = { "Priest-Realm" }
    piCfg.pi.whisper.rotation = {}
    H.ns.QUI_GroupFrames.unitFrameMap = {}
    H.emit("GROUP_ROSTER_UPDATE")
    assert(H.T.needsDiscoveryRetry == true,
        "Astra R6 P2 #2: self-only whisper list with missing player frame must arm discovery retry")
    local playerCell1 = _G.CreateFrame("Button")
    playerCell1.unit = "player"
    local playerCell2 = _G.CreateFrame("Button")
    playerCell2.unit = "player"
    H.ns.QUI_GroupFrames.unitFrameMap = { player = { playerCell1 } }
    H.emit("GROUP_ROSTER_UPDATE")
    assert(#activeTimerList() == 1 and H.T.cells[playerCell1] and H.T.cells[playerCell1].available == true,
        "Astra R6 P2 #2: self-only whisper list must arm 1 Hz sync")
    -- Replace player frame without a roster event
    H.ns.QUI_GroupFrames.unitFrameMap = { player = { playerCell2 } }
    fireNextTimer()
    assert(H.T.cells[playerCell2] and H.T.cells[playerCell2].available == true
        and H.T.cells[playerCell1].available == false,
        "Astra R6 P2 #2: self-only whisper list must discover replacement player frame on 1 Hz tick")
    H.combat = true
    H.emit("CHAT_MSG_WHISPER")
    assert(H.T.cells[playerCell2].request and H.T.cells[playerCell2].request.shown == true
        and H.T.cells[playerCell1].request.shown == false,
        "Astra R6 P2 #2: combat whisper to self must glow on replacement player frame, not retired old frame")
    H.combat = false
    H.T.ClearRequest()
    piCfg.pi.whisper.enabled = false
    piCfg.pi.whisper.glow = false
    piCfg.pi.whisper.names = {}
    piCfg.pi.whisper.rotation = {}
    H.ns.QUI_GroupFrames.unitFrameMap = { party1 = { H.cell }, party2 = { cell2 } }

    -- (f) Astra R5 P2 #2: UNIT_FACTION when friendly focus becomes hostile during combat MUST clear all focus sounds & tracking!
    local function activeAuraSoundCount()
        local n = 0
        for _ in pairs(H.ns.SpellReminderSounds.registrations) do n = n + 1 end
        return n
    end
    piCfg.pi.focus.enabled = true
    piCfg.pi.focus.glow = true
    piCfg.pi.focusSound = true
    piCfg.pi.sound = "QUI Reminder Bell"
    H.focus = "party1"
    H.units.party1.friendly = true
    H.ns.QUI_GroupFrames.unitFrameMap = { party1 = { H.cell }, party2 = { cell2 } }
    R.Refresh()
    assert(activeAuraSoundCount() > 0 and H.T.cells[H.cell].live == true,
        "precondition: friendly focus has active focus aura sounds & glow before combat")
    local revBeforeFaction = R.revision
    H.combat = true
    H.units.party1.friendly = false -- focus turns hostile mid-combat!
    H.emit("UNIT_FACTION", "focus")
    local unremovedSounds = 0
    for i = 1, #H.auraSounds do
        if not H.auraSounds[i].removed then unremovedSounds = unremovedSounds + 1 end
    end
    assert(activeAuraSoundCount() == 0 and unremovedSounds == 0 and H.T.cells[H.cell].live == false
        and R.pending == nil and R.revision == revBeforeFaction,
        ("Astra R5 P2 #2 / Astra R6: UNIT_FACTION on hostile focus during combat must clear sounds & glow without R.pending or revision bump (active=%d unremoved=%d live=%s pending=%s rev=%d/%d)"):format(
            activeAuraSoundCount(), unremovedSounds, tostring(H.T.cells[H.cell].live),
            tostring(R.pending), R.revision, revBeforeFaction))
    -- Secret unit arg on UNIT_FACTION must not throw (pins M.Plain(unit) under REAL SecretInstrument)!
    -- Snapshot and restore ALL _G keys so zero outer fixture globals leak or point to HSec (Astra R8 / Opus R8 Nit #2).
    do
        local savedGlobals = {}
        local savedQUI_NS = _G.QUI and _G.QUI._ns
        for k, v in pairs(_G) do
            savedGlobals[k] = v
        end
        local HSec = (dofile("tests/helpers/spell_reminders.lua"))({ deferRuntime = true })
        _G.C_Timer = savedGlobals.C_Timer
        _G.QUI = _G.QUI or {}
        _G.QUI._ns = HSec.ns
        local addonNS = {}
        assert(loadfile("QUI_Reminders/bootstrap.lua"))("QUI_Reminders", addonNS)
        for line in io.lines("QUI_Reminders/QUI_Reminders.toc") do
            local file = line:match("^(spell_reminders\\[%w_]+%.lua)$")
            if file then
                local path = "QUI_Reminders/" .. file:gsub("\\", "/")
                if file == "spell_reminders\\runtime.lua" then
                    assert(SecretInstrument.loadString(readAll(path), path))("QUI_Reminders", addonNS)
                else
                    assert(loadfile(path))("QUI_Reminders", addonNS)
                end
            end
        end
        local okSecFac, errSecFac = pcall(HSec.emit, "UNIT_FACTION", SecretSentinel.MakeSecretSentinel("facUnit"))
        for k in pairs(_G) do
            if savedGlobals[k] == nil then
                _G[k] = nil
            end
        end
        for k, v in pairs(savedGlobals) do
            _G[k] = v
        end
        if _G.QUI then
            _G.QUI._ns = savedQUI_NS
        end
        assert(okSecFac, "Opus R7 F3 / Astra R7: instrumented runtime UNIT_FACTION must guard secret unit via M.Plain: " .. tostring(errSecFac))
    end
    -- Opus R6 P3 #2: Out-of-combat UNIT_FACTION (focus turns friendly + new focus cell published) MUST call Discover()!
    H.combat = false
    H.units.party1.friendly = true
    local oocFocusCell = _G.CreateFrame("Button")
    oocFocusCell.unit = "party1"
    H.ns.QUI_GroupFrames.unitFrameMap = { party1 = { oocFocusCell }, party2 = { cell2 } }
    H.emit("UNIT_FACTION", "focus")
    assert(H.T.cells[oocFocusCell] and H.T.cells[oocFocusCell].available == true
        and H.T.cells[oocFocusCell].live == true and activeAuraSoundCount() > 0,
        "Opus R6 #2: out-of-combat UNIT_FACTION must invoke Discover() to bind newly eligible focus frame")
    H.ns.QUI_GroupFrames.unitFrameMap = { party1 = { H.cell }, party2 = { cell2 } }
    H.focus = nil
    piCfg.pi.focus.enabled = false
    piCfg.pi.focusSound = false
    R.Refresh()

    -- R5 (Astra R4 P2 #1): Charge-based spell with currentCharges==0, ordinary cooldown remaining==0,
    -- and secret charge recharge timing MUST clear inherited 0 so secretTiming==true and active polling continues!
    H.grouped = false
    H.emit("GROUP_ROSTER_UPDATE")
    H.now = H.now + 10
    H.combat = true
    H.cooldowns[10060] = { isActive = false, isEnabled = true, startTime = 0, duration = 0, modRate = 1 }
    local savedGetCharges = _G.C_Spell.GetSpellCharges
    _G.C_Spell.GetSpellCharges = function(id)
        if id == 10060 then
            return {
                currentCharges = 0,
                maxCharges = 2,
                cooldownStartTime = SecretSentinel.MakeSecretSentinel(),
                cooldownDuration = SecretSentinel.MakeSecretSentinel(),
                chargeModRate = 1,
            }
        end
        return nil
    end
    H.emit("SPELL_UPDATE_COOLDOWN")
    local chState = R.states[10060]
    local chTimers = activeTimerList()
    assert(chState and chState.cooldown and chState.cooldown.ready == false
        and chState.cooldown.secretTiming == true and #chTimers == 1 and chTimers[1].delay <= 0.25,
        "zero-charge secret recharge cooldown must clear ordinary 0 remaining so secretTiming=true and 0.2s poll runs (Astra R4 P2 #1)")
    -- R7 (Astra R6 P3 #3): 9 rapid SPELL_UPDATE_CHARGES spaced 20ms apart during pending 0.2s poll MUST preserve
    -- the existing earlier poll timer (0 extra timers created, 0 cancellations)!
    local timersBeforeBurst = #allTimers
    for _ = 1, 9 do
        H.now = H.now + 0.02
        H.emit("SPELL_UPDATE_CHARGES")
    end
    _G.C_Spell.GetSpellCharges = savedGetCharges
    assert(#allTimers == timersBeforeBurst and #activeTimerList() == 1,
        ("Astra R6 P3 #3: rapid secret charge events during active 0.2s poll must NOT cancel/recreate pending poll (delta=%d)"):format(
            #allTimers - timersBeforeBurst))
    H.combat = false
    H.cooldowns[10060] = { isActive = false, isEnabled = true, startTime = 0, duration = 0 }
    H.emit("SPELL_UPDATE_COOLDOWN")

    -- R7 (Astra R6 mutation #5): Simultaneous reminders MUST pick the EARLIEST deadline (12.005s, not 30.005s)!
    do
        H.db.reminders[20001] = {
            enabled = true, spellID = 20001, classID = 0, specs = {}, instances = {},
            showWhenReady = true, showBeforeReady = false, combatOnly = false, onlyKnown = false,
            readyDuration = 0, size = 48,
        }
        H.cooldowns[10060] = { isActive = true, isEnabled = true, startTime = H.now, duration = 30, modRate = 1 }
        H.cooldowns[20001] = { isActive = true, isEnabled = true, startTime = H.now, duration = 12, modRate = 1 }
        R.Refresh()
        local simTimers = activeTimerList()
        assert(#simTimers == 1 and simTimers[1].delay >= 11.9 and simTimers[1].delay <= 12.1,
            ("Astra R6 mutation #5: simultaneous 30s & 12s reminders must wake at earliest deadline ~12.005s (got %s)"):format(
                tostring(simTimers[1] and simTimers[1].delay)))
        H.db.reminders[20001] = nil
        H.cooldowns[10060] = { isActive = false, isEnabled = true, startTime = 0, duration = 0 }
        H.cooldowns[20001] = nil
        R.Refresh()
    end
    H.grouped = true
    H.emit("GROUP_ROSTER_UPDATE")

    -- Estimated secret cooldown with nil duration object (Astra R3 #4): MUST poll at ACTIVE_POLL_DELAY (0.2s),
    -- NEVER sleep 116+ seconds!
    piCfg.pi.party.enabled = false
    H.grouped = false
    H.emit("GROUP_ROSTER_UPDATE")
    H.now = H.now + 10
    local estCastAt = H.now
    H.combat = true
    H.cooldowns[10060] = { isActive = true, isEnabled = true,
        startTime = SecretSentinel.MakeSecretSentinel(), duration = SecretSentinel.MakeSecretSentinel() }
    local savedGetDurEst = _G.C_Spell.GetSpellCooldownDuration
    _G.C_Spell.GetSpellCooldownDuration = function() return nil end
    H.emit("UNIT_SPELLCAST_SUCCEEDED", "player", nil, 10060)
    H.now = estCastAt + 3.3 -- past 0.25s cast gap, estimate ~116.7s remaining, durObj == nil!
    H.emit("SPELL_UPDATE_COOLDOWN")
    _G.C_Spell.GetSpellCooldownDuration = savedGetDurEst
    local estTimers = activeTimerList()
    assert(#estTimers == 1 and estTimers[1].delay <= 0.25,
        "estimated secret cooldown with nil duration object must poll at <=0.25s (not sleep ~116s), got "
            .. tostring(estTimers[1] and estTimers[1].delay))
    H.combat = false
    H.cooldowns[10060] = { isActive = false, isEnabled = true, startTime = 0, duration = 0 }
    H.emit("SPELL_UPDATE_COOLDOWN")
    H.grouped = true
    H.emit("GROUP_ROSTER_UPDATE")
    -- Transient AddAuraSound failure: bounded at MAX_AUDIO_RETRIES=8 when permanently blocked, recovers when unblocked!
    -- Disable cell glow/duration so ONLY the audioRetryTimer is active while testing MAX_AUDIO_RETRIES!
    piCfg.pi.party.enabled = true
    piCfg.pi.party.glow = false
    piCfg.pi.party.duration = false
    H.auraSounds = {}
    H.ns.SpellReminderSounds.Clear()
    piCfg.pi.partySound = true
    piCfg.pi.sound = "QUI Reminder Bell"
    H.blockSound = true
    H.ns.SpellReminderSounds.Refresh()
    R.Update()
    assert(H.ns.SpellReminderSounds.needsRetry == true, "transient AddAuraSound nil must arm bounded audio retry")
    local audioRetryCount = 0
    while #activeTimerList() > 0 and audioRetryCount < 20 do
        audioRetryCount = audioRetryCount + 1
        fireNextTimer()
    end
    assert(audioRetryCount == 8 and #activeTimerList() == 0,
        "audio retry must stop strictly at MAX_AUDIO_RETRIES=8, ran " .. audioRetryCount)
    -- Now unblock and re-trigger via Refresh -> recovers cleanly
    H.blockSound = false
    H.ns.SpellReminderSounds.Refresh()
    assert(H.ns.SpellReminderSounds.needsRetry == false and #H.auraSounds > 0,
        "unblocked AddAuraSound must install aura sounds and clear needsRetry")
    piCfg.pi.partySound = false
    H.ns.SpellReminderSounds.Clear()
    -- R9 (Astra R8 Spec P2 #2 & P3 #3):
    --   (a) Transient Blizzard_AuraContainer load failure MUST arm bounded retry EVEN for alert-only PI config,
    --       recover alerts/frames once load succeeds, and stop cleanly at MAX_DISCOVERY_RETRIES=8 if permanently failed!
    do
        local savedCAddOns = _G.C_AddOns
        local containerLoaded = false
        local allowContainerLoad = false
        _G.C_AddOns = {
            IsAddOnLoaded = function(name)
                if name == "Blizzard_AuraContainer" then return containerLoaded end
                return true
            end,
            LoadAddOn = function(name)
                if name == "Blizzard_AuraContainer" and allowContainerLoad then
                    containerLoaded = true
                end
            end,
        }
        piCfg.pi.party.enabled = true
        piCfg.pi.party.alert = true
        piCfg.pi.party.glow = false
        piCfg.pi.party.duration = false
        piCfg.pi.raid.enabled = false
        piCfg.pi.focus.enabled = false
        piCfg.pi.whisper.enabled = false
        H.T.alerts = {}
        H.grouped = true
        R.Refresh()
        assert(H.T.needsContainerRetry == true and #activeTimerList() == 1 and activeTimerList()[1].delay == 0.25,
            "Astra R8 P2 #2: transient Blizzard_AuraContainer failure in alert-only PI config must arm 0.25s retry")
        -- Recover on retry -> loads Blizzard_AuraContainer, builds alerts, clears flag, parks at 0 Hz!
        allowContainerLoad = true
        fireNextTimer()
        assert(H.T.needsContainerRetry == false and H.T.alerts[1] ~= nil and #activeTimerList() == 0,
            "Astra R8 P2 #2: alert-only PI must recover alerts when Blizzard_AuraContainer loads on retry and park at 0 Hz")
        -- Permanent Blizzard_AuraContainer failure is strictly bounded at MAX_DISCOVERY_RETRIES=8!
        containerLoaded = false
        allowContainerLoad = false
        H.T.alerts = {}
        R.Refresh()
        local contRetries = 0
        while #activeTimerList() > 0 and contRetries < 20 do
            contRetries = contRetries + 1
            fireNextTimer()
        end
        assert(contRetries == 8 and #activeTimerList() == 0,
            "Astra R8 P2 #2: permanent Blizzard_AuraContainer failure must stop strictly at 8 retries (got " .. contRetries .. ")")

        -- R10/R11 (Astra R9 P2 & R10 P3 #1/#2, Opus R10 Nit #1):
        --   Solo player with friendly outside-group focus (IsInGroup() == false, PIAllowed(true) == true)
        --   using real H.units.outside & H.focus = "outside" MUST recover focusAlert (container enabled & bound to "focus")
        --   via bounded 0.25s container retry after transient Blizzard_AuraContainer failure!
        containerLoaded = false
        allowContainerLoad = false
        H.grouped = false
        piCfg.pi.party.enabled = false
        piCfg.pi.focus.enabled = true
        piCfg.pi.focus.alert = true
        H.units.outside = { name = "OutsideMage", guid = "Player-9-9999", role = "DAMAGER" }
        H.focus = "outside"
        H.T.focusAlert = nil
        R.Refresh()
        assert(H.T.needsContainerRetry == true and #activeTimerList() == 1 and activeTimerList()[1].delay == 0.25,
            "Astra R9 P2: solo friendly outside-group focus must arm 0.25s container retry on transient load failure")
        -- Opus R9 Nit #1: while restricted (in combat), container retry MUST NOT arm until unlocked!
        H.combat = true
        R.Refresh()
        assert(#activeTimerList() == 0,
            "Opus R9 Nit #1: container retry must not arm while combat-restricted")
        H.combat = false
        R.Refresh()
        assert(#activeTimerList() == 1 and activeTimerList()[1].delay == 0.25,
            "Opus R9 Nit #1: container retry re-arms once unrestricted")
        -- Recover solo focus alert on retry, verify container is enabled & bound to "focus", and park at 0 Hz!
        allowContainerLoad = true
        fireNextTimer()
        assert(H.T.needsContainerRetry == false and H.T.focusAlert ~= nil
            and H.T.focusAlert.container and H.T.focusAlert.container.enabled == true
            and H.T.focusAlert.container.boundUnit == "focus" and #activeTimerList() == 0,
            "Astra R10 P3 #1: solo outside-group focus must recover enabled focusAlert bound to 'focus' and park at 0 Hz")
        -- Astra R10 P3 #2 + Opus R10 Nit #1: directly call R.SyncAuxTimers() with needsContainerRetry=true while
        -- PIAllowed(true)==false so the `and piAllowed` guard in runtime.lua is exercised directly (kills M2)!
        piCfg.pi.enabled = false
        R.Refresh()
        H.T.needsContainerRetry = true
        R.SyncAuxTimers()
        assert(#activeTimerList() == 0,
            "Astra R10 P3 #2 / Opus R10 Nit #1: SyncAuxTimers must not arm container retry when PIAllowed(true) is false")
        piCfg.pi.enabled = true
        H.units.outside = nil
        H.focus = nil
        H.T.needsContainerRetry = false
        H.grouped = true
        piCfg.pi.party.enabled = true
        _G.C_AddOns = savedCAddOns
        R.Refresh()

        -- R11 (Astra R10 P2): Late-loaded LibSharedMedia-3.0 sounds & SetGlobal override reconcile PI aura sounds
        -- immediately via LSM callbacks with zero idle timers!
        do
            local savedLSM = H.ns.LSM
            local savedLS = _G.LibStub
            local savedStrmatch = _G.strmatch
            local savedGetLocale = _G.GetLocale
            local savedBit = _G.bit
            local savedUIFileAsset = _G.C_UIFileAsset
            local savedSecureCallFn = _G.securecallfunction
            local savedGetErrorHandler = _G.geterrorhandler
            _G.strmatch = _G.strmatch or string.match
            _G.GetLocale = _G.GetLocale or function() return "enUS" end
            _G.C_UIFileAsset = _G.C_UIFileAsset or { IsKnownFile = function() return true end }
            _G.securecallfunction = _G.securecallfunction or function(fn, ...) return fn(...) end
            _G.geterrorhandler = _G.geterrorhandler or function() return error end
            if not _G.bit then
                _G.bit = {
                    band = function(a, b)
                        local res, p = 0, 1
                        while a > 0 and b > 0 do
                            local ra, rb = a % 2, b % 2
                            if ra == 1 and rb == 1 then res = res + p end
                            a = (a - ra) / 2
                            b = (b - rb) / 2
                            p = p * 2
                        end
                        return res
                    end,
                }
            end
            _G.LibStub = nil
            assert(loadfile("libs/LibStub/LibStub.lua"))()
            assert(loadfile("libs/CallbackHandler-1.0/CallbackHandler-1.0.lua"))()
            assert(loadfile("libs/LibSharedMedia-3.0/LibSharedMedia-3.0.lua"))()
            local lsm = _G.LibStub("LibSharedMedia-3.0")
            H.ns.LSM = lsm
            local S = H.ns.SpellReminderSounds
            local savedSoundName = piCfg.pi.sound
            local savedPartySound = piCfg.pi.partySound
            piCfg.pi.party.enabled = true
            piCfg.pi.party.glow = false
            piCfg.pi.party.duration = false
            piCfg.pi.partySound = true
            piCfg.pi.sound = "LateRegisteredPISound"
            H.cooldowns[10060] = { isActive = false, isEnabled = true, startTime = 0, duration = 0 }
            H.auraSounds = {}
            S.Clear()
            R.Refresh()
            assert(next(S.registrations) == nil and #activeTimerList() == 0,
                "precondition: unregistered LSM sound installs 0 aura sounds and arms 0 idle timers")
            -- 0. Non-sound media registration does nothing (spy S.Refresh & R.SyncAuxTimers to kill S1!)
            local mediaRefreshCalls, mediaSyncCalls = 0, 0
            local origSRef = S.Refresh
            local origRSync = R.SyncAuxTimers
            S.Refresh = function(...) mediaRefreshCalls = mediaRefreshCalls + 1; return origSRef(...) end
            R.SyncAuxTimers = function(...) mediaSyncCalls = mediaSyncCalls + 1; return origRSync(...) end
            lsm:Register("font", "LateRegisteredPISound", "Interface\\AddOns\\Test\\font.ttf")
            lsm:SetGlobal("font", "LateRegisteredPISound")
            lsm:SetGlobal("font", nil)
            assert(mediaRefreshCalls == 0 and mediaSyncCalls == 0 and next(S.registrations) == nil and #activeTimerList() == 0,
                "Astra R11 Standards / Opus Nit #1: non-sound LSM registration must NOT invoke S.Refresh or R.SyncAuxTimers (got "
                    .. mediaRefreshCalls .. "/" .. mediaSyncCalls .. ")")
            S.Refresh = origSRef
            R.SyncAuxTimers = origRSync
            -- 1. Late registration of selected sound installs aura sounds immediately!
            lsm:Register("sound", "LateRegisteredPISound", "Interface\\AddOns\\Test\\late_pi.ogg")
            local lateCount = 0
            for _ in pairs(S.registrations) do lateCount = lateCount + 1 end
            local firstFile = H.auraSounds[#H.auraSounds] and H.auraSounds[#H.auraSounds].soundFileName
            assert(lateCount > 0 and firstFile == "Interface\\AddOns\\Test\\late_pi.ogg" and #activeTimerList() == 0,
                "Astra R10 P2: late LSM sound registration must install PI aura sounds with 0 idle timers (count="
                    .. lateCount .. ", file=" .. tostring(firstFile) .. ")")
            -- 2. Changing global sound override updates registered aura sounds immediately!
            lsm:Register("sound", "GlobalOverridePISound", "Interface\\AddOns\\Test\\global_pi.ogg")
            lsm:SetGlobal("sound", "GlobalOverridePISound")
            local overrideFile = H.auraSounds[#H.auraSounds] and H.auraSounds[#H.auraSounds].soundFileName
            assert(overrideFile == "Interface\\AddOns\\Test\\global_pi.ogg"
                and overrideFile ~= firstFile and #activeTimerList() == 0,
                "Astra R10 P2: LSM SetGlobal('sound') must replace PI aura sounds with override path (got "
                    .. tostring(overrideFile) .. ")")
            -- 3. Clearing global sound override restores the configured sound!
            lsm:SetGlobal("sound", nil)
            local restoredFile = H.auraSounds[#H.auraSounds] and H.auraSounds[#H.auraSounds].soundFileName
            assert(restoredFile == "Interface\\AddOns\\Test\\late_pi.ogg" and #activeTimerList() == 0,
                "Astra R10 P2: clearing LSM SetGlobal('sound', nil) must restore configured PI sound (got "
                    .. tostring(restoredFile) .. ")")
            -- 4. Late registration during transient AddAuraSound failure must synchronize retry timer via SyncAuxTimers!
            piCfg.pi.sound = "RetryLatePISound"
            S.Clear()
            R.Refresh()
            H.blockSound = true
            lsm:Register("sound", "RetryLatePISound", "Interface\\AddOns\\Test\\retry_pi.ogg")
            assert(S.needsRetry == true and #activeTimerList() == 1,
                "Astra R10 P2: LSM callback must call R.SyncAuxTimers() to arm audio retry on transient failure (timers="
                    .. #activeTimerList() .. ")")
            H.blockSound = false
            fireNextTimer()
            assert(S.needsRetry == false and next(S.registrations) ~= nil and #activeTimerList() == 0,
                "Astra R10 P2: armed retry after LSM callback must install aura sound and return to 0 Hz")
            -- 5. Astra R11 P2: Changed PI sound must reset exhausted retry budget (while same sound stays bounded at 8)!
            piCfg.pi.sound = "LateRegisteredPISound"
            S.Clear()
            R.Refresh()
            H.blockSound = true
            lsm:SetGlobal("sound", "GlobalOverridePISound")
            local exhaustedOverride = 0
            while #activeTimerList() > 0 and exhaustedOverride < 20 do
                exhaustedOverride = exhaustedOverride + 1
                fireNextTimer()
            end
            assert(exhaustedOverride == 8 and #activeTimerList() == 0 and S.needsRetry == true,
                "precondition: global override exhausted all 8 retries (got " .. exhaustedOverride .. ")")
            -- 5b. Astra R11 P3 + R12 Standards #1: Registering 100 unrelated sounds AND registering the configured
            --     pi.sound key while a DIFFERENT global override is active must perform 0 AddAuraSound/Sync calls!
            local unrRefCalls, unrSyncCalls, unrAddCalls = 0, 0, 0
            local origAddSnd = _G.C_UnitAuras.AddAuraSound
            S.Refresh = function(...) unrRefCalls = unrRefCalls + 1; return origSRef(...) end
            R.SyncAuxTimers = function(...) unrSyncCalls = unrSyncCalls + 1; return origRSync(...) end
            _G.C_UnitAuras.AddAuraSound = function(...) unrAddCalls = unrAddCalls + 1; return origAddSnd(...) end
            for i = 1, 100 do
                lsm:Register("sound", "UnrelatedSound_" .. i, "Interface\\AddOns\\Test\\unr_" .. i .. ".ogg")
            end
            -- Astra R12 Standards #1: pi.sound differs from active globalOverride; registering pi.sound must be ignored!
            piCfg.pi.sound = "MaskedByGlobalOverrideKey"
            lsm:Register("sound", "MaskedByGlobalOverrideKey", "Interface\\AddOns\\Test\\masked_pi.ogg")
            piCfg.pi.sound = "LateRegisteredPISound"
            S.Refresh = origSRef
            R.SyncAuxTimers = origRSync
            _G.C_UnitAuras.AddAuraSound = origAddSnd
            assert(unrRefCalls == 0 and unrSyncCalls == 0 and unrAddCalls == 0 and #activeTimerList() == 0,
                ("Astra R11 P3 / R12 Std #1: unrelated + override-masked registrations must do 0 refresh/sync/AddAuraSound calls (got %d/%d/%d)"):format(
                    unrRefCalls, unrSyncCalls, unrAddCalls))
            -- 5c. Astra R12 P2: Unchanged events after budget exhaustion must NOT replenish timed retries!
            local genBeforeUnch = S.soundGen
            for _ = 1, 3 do H.emit("GROUP_ROSTER_UPDATE") end
            H.emit("SPELLS_CHANGED")
            H.emit("PLAYER_FOCUS_CHANGED")
            H.emit("ADDON_RESTRICTION_STATE_CHANGED")
            assert(S.soundGen == genBeforeUnch and #activeTimerList() == 0 and S.needsRetry == true,
                ("Astra R12 P2: unchanged events after budget exhaustion must keep soundGen unchanged and arm 0 timers (gen=%s/%s, timers=%d)"):format(
                    tostring(genBeforeUnch), tostring(S.soundGen), #activeTimerList()))
            -- 5d. Meaningful registration change (channel/target change) after budget exhaustion DOES reset budget!
            local savedChannel = piCfg.pi.soundChannel
            piCfg.pi.soundChannel = (savedChannel == "SFX") and "Master" or "SFX"
            R.Refresh()
            assert(S.soundGen > genBeforeUnch and S.needsRetry == true and #activeTimerList() == 1,
                "Astra R12 P2: meaningful registration change after exhaustion must advance soundGen and arm retry")
            -- 5e. Astra R12 P3 / R13 P3: Switching sounds 490ms into a pending 500ms retry must cancel the stale timer
            --     (replacing deadline t0+0.50 with H.now+0.50) so the restored sound gets EXACTLY 8 retries, never 9!
            local staleDue = activeTimerList()[1] and activeTimerList()[1].fireAt
            H.now = H.now + 0.49
            lsm:SetGlobal("sound", nil)
            local freshTimers = activeTimerList()
            assert(S.needsRetry == true and #freshTimers == 1,
                "Astra R12 P3: clearing override mid-retry must replace stale timer with exactly 1 pending timer (got "
                    .. #freshTimers .. ")")
            assert(freshTimers[1].fireAt and math.abs(freshTimers[1].fireAt - (H.now + 0.50)) < 1e-6
                and staleDue and freshTimers[1].fireAt > staleDue + 0.40,
                ("Astra R13 P3: sound switch mid-retry must cancel stale deadline (%s) and arm fresh deadline H.now+0.50=%s (got %s)"):format(
                    tostring(staleDue), tostring(H.now + 0.50), tostring(freshTimers[1].fireAt)))
            local restoredRetries = 0
            while #activeTimerList() > 0 and restoredRetries < 20 do
                restoredRetries = restoredRetries + 1
                fireNextTimer()
            end
            assert(restoredRetries == 8 and #activeTimerList() == 0 and S.needsRetry == true,
                "Astra R12 P3: switching sounds mid-pending-retry must permit EXACTLY 8 retries, never 9 (got "
                    .. restoredRetries .. ")")
            -- 5e2. Astra R13 P2: Encounter restriction transitions under real WoW ADDON_RESTRICTION_STATE_CHANGED
            --      dispatch semantics (where IsAddOnRestrictionActive ALWAYS returns false during dispatch, and
            --      GetAddOnRestrictionState reports Activating=1 / Active=2 / Inactive=0)!
            do
                local savedRestr = _G.C_RestrictedActions
                local savedStateEnum = _G.Enum.AddOnRestrictionState
                local savedTypeEnum = _G.Enum.AddOnRestrictionType
                _G.Enum.AddOnRestrictionState = { Inactive = 0, Activating = 1, Active = 2 }
                local encounterState = 0
                local combatState = 0
                local inRestrictionDispatch = false
                _G.C_RestrictedActions = {
                    GetAddOnRestrictionState = function(kind)
                        if kind == savedTypeEnum.Encounter then return encounterState end
                        if kind == savedTypeEnum.Combat then return combatState end
                        return 0
                    end,
                    IsAddOnRestrictionActive = function(kind)
                        -- Retail/Forever API contract: always returns false during ADDON_RESTRICTION_STATE_CHANGED dispatch!
                        if inRestrictionDispatch then return false end
                        if kind == savedTypeEnum.Encounter then return encounterState == 2 end
                        if kind == savedTypeEnum.Combat then return combatState == 2 end
                        return false
                    end,
                }
                local function emitRestriction(kind, state)
                    inRestrictionDispatch = true
                    H.emit("ADDON_RESTRICTION_STATE_CHANGED", kind, state)
                    inRestrictionDispatch = false
                end
                -- Budget is already exhausted above (0 timers, needsRetry=true).
                -- Step 1: Encounter Activating -> Locked() must be true during dispatch, 0 timers armed!
                encounterState = 1
                emitRestriction(savedTypeEnum.Encounter, 1)
                assert(S.Locked() == true and #activeTimerList() == 0 and S.needsRetry == false,
                    "Astra R13 P2: Encounter Activating during dispatch must lock sounds and arm 0 timers")
                -- Step 2: Encounter becomes Active; an unrelated restriction event fires during dispatch -> still locked, 0 timers!
                encounterState = 2
                emitRestriction(99, 1)
                assert(S.Locked() == true and #activeTimerList() == 0 and S.needsRetry == false,
                    "Astra R13 P2: unrelated restriction event while Encounter Active must NOT arm a retry")
                -- Step 3: Encounter -> Inactive without any intervening update while AddAuraSound still fails ->
                --         soundGen MUST advance and yield a full 8 timed retries!
                local genBeforeUnlock = S.soundGen
                encounterState = 0
                emitRestriction(savedTypeEnum.Encounter, 0)
                assert(S.Locked() == false and S.soundGen > genBeforeUnlock
                    and S.needsRetry == true and #activeTimerList() == 1,
                    ("Astra R13 P2: Encounter Activating->Inactive unlock must bump soundGen (%d->%d) and arm retry (timers=%d)"):format(
                        genBeforeUnlock, S.soundGen, #activeTimerList()))
                local unlockRetries = 0
                while #activeTimerList() > 0 and unlockRetries < 20 do
                    unlockRetries = unlockRetries + 1
                    fireNextTimer()
                end
                assert(unlockRetries == 8 and #activeTimerList() == 0 and S.needsRetry == true,
                    "Astra R13 P2: Encounter unlock must yield full 8 timed retries (got " .. unlockRetries .. ")")
                _G.C_RestrictedActions = savedRestr
                _G.Enum.AddOnRestrictionState = savedStateEnum
            end
            -- 5e3. Astra R13 P3 / Opus Nit #1 & #2: Recipient removal (shrinking set), equal-size recipient swap,
            --      and S.Clear() signature reset must each advance soundGen and replenish the 8-retry budget!
            do
                local savedPartyMode = piCfg.pi.party.mode
                local savedNames = piCfg.pi.names
                -- (i) Start with 2 listed recipients (party1 + party2) and exhaust budget
                piCfg.pi.party.mode = "listed"
                piCfg.pi.names = { "Mage-Realm", "Healer-Realm" }
                R.Refresh()
                while #activeTimerList() > 0 do fireNextTimer() end
                assert(#activeTimerList() == 0 and S.needsRetry == true, "precondition 2-recipient exhaustion")
                -- Remove one recipient (2 -> 1, strict subset -> kills removing desiredCount ~= lastDesiredCount!)
                local genBeforeRemove = S.soundGen
                piCfg.pi.names = { "Mage-Realm" }
                R.Refresh()
                assert(S.soundGen > genBeforeRemove and #activeTimerList() == 1,
                    "Astra R13 P3 / Opus Nit #1: removing a recipient must advance soundGen and arm retry")
                while #activeTimerList() > 0 do fireNextTimer() end
                -- (ii) Equal-size recipient swap (party1 -> party2, count stays 1 -> kills removing key diff!)
                local genBeforeSwap = S.soundGen
                piCfg.pi.names = { "Healer-Realm" }
                R.Refresh()
                assert(S.soundGen > genBeforeSwap and #activeTimerList() == 1,
                    "Astra R13 P3: equal-size recipient swap must advance soundGen and arm retry")
                while #activeTimerList() > 0 do fireNextTimer() end
                assert(#activeTimerList() == 0 and S.needsRetry == true, "precondition post-swap exhaustion")
                -- (iii) S.Clear() must clear signature tracking so re-entering with IDENTICAL sound & target gets 8 retries!
                local genBeforeClear = S.soundGen
                S.Clear()
                R.Refresh()
                assert(S.soundGen > genBeforeClear and #activeTimerList() == 1,
                    "Astra R13 P3 / Opus Nit #2: S.Clear() must reset desired tracking so identical config gets fresh budget")
                local postClearRetries = 0
                while #activeTimerList() > 0 and postClearRetries < 20 do
                    postClearRetries = postClearRetries + 1
                    fireNextTimer()
                end
                assert(postClearRetries == 8 and #activeTimerList() == 0,
                    "Astra R13 P3 / Opus Nit #2: post-Clear identical config must get exactly 8 retries (got " .. postClearRetries .. ")")
                piCfg.pi.party.mode = savedPartyMode
                piCfg.pi.names = savedNames
                R.Refresh()
                while #activeTimerList() > 0 do fireNextTimer() end
            end
            -- 5f. Combat lock -> unlock transition after exhaustion resets retry budget (even while still blocked) and recovers!
            H.combat = true
            H.emit("PLAYER_REGEN_DISABLED")
            H.combat = false
            H.emit("PLAYER_REGEN_ENABLED")
            assert(S.needsRetry == true and #activeTimerList() == 1,
                "Astra R12 P2: lock->unlock after exhaustion must reset retry budget and arm timer")
            H.blockSound = false
            fireNextTimer()
            piCfg.pi.soundChannel = savedChannel
            R.Refresh()
            local recoveredAfterBudgetReset = H.auraSounds[#H.auraSounds] and H.auraSounds[#H.auraSounds].soundFileName
            assert(S.needsRetry == false and next(S.registrations) ~= nil and #activeTimerList() == 0
                and recoveredAfterBudgetReset == "Interface\\AddOns\\Test\\late_pi.ogg",
                "Astra R11 P2 / R12 P2: lock->unlock recovery after exhaustion must install sound and park at 0 Hz (file="
                    .. tostring(recoveredAfterBudgetReset) .. ")")
            -- 6. Astra R11 Standards / Opus Nit #1 / Astra R12 Std #2:
            --    Rebinding ns.LSM must unregister BOTH SetGlobal AND Registered callbacks from the previous instance!
            _G.LibStub = nil
            assert(loadfile("libs/LibStub/LibStub.lua"))()
            assert(loadfile("libs/CallbackHandler-1.0/CallbackHandler-1.0.lua"))()
            assert(loadfile("libs/LibSharedMedia-3.0/LibSharedMedia-3.0.lua"))()
            local lsm2 = _G.LibStub("LibSharedMedia-3.0")
            H.ns.LSM = lsm2
            S.Refresh() -- triggers EnsureMediaCallbacks -> unregisters from old lsm, registers on lsm2!
            local oldRefCalls, oldSyncCalls = 0, 0
            S.Refresh = function(...) oldRefCalls = oldRefCalls + 1; return origSRef(...) end
            R.SyncAuxTimers = function(...) oldSyncCalls = oldSyncCalls + 1; return origRSync(...) end
            piCfg.pi.sound = "DetachedOldInstanceSound"
            lsm:Register("sound", "DetachedOldInstanceSound", "Interface\\AddOns\\Test\\detached_pi.ogg")
            lsm:SetGlobal("sound", "GlobalOverridePISound")
            lsm:SetGlobal("sound", nil)
            piCfg.pi.sound = "LateRegisteredPISound"
            S.Refresh = origSRef
            R.SyncAuxTimers = origRSync
            assert(oldRefCalls == 0 and oldSyncCalls == 0,
                "Astra R12 Std #2 / Opus M11: detached previous LSM instance must NOT fire Registered or SetGlobal callbacks (got "
                    .. oldRefCalls .. "/" .. oldSyncCalls .. ")")
            piCfg.pi.sound = savedSoundName
            piCfg.pi.partySound = savedPartySound
            H.ns.LSM = savedLSM
            _G.LibStub = savedLS
            _G.strmatch = savedStrmatch
            _G.GetLocale = savedGetLocale
            _G.bit = savedBit
            _G.C_UIFileAsset = savedUIFileAsset
            _G.securecallfunction = savedSecureCallFn
            _G.geterrorhandler = savedGetErrorHandler
            S.Clear()
            R.Refresh()
        end
    end

    --   (b) Astra R8 P3 #3: spell_reminder_tracking.lua recipient-mode change calls Reset(true) -> 1 Discover(), not 2!
    do
        local capturedSelectCb
        local origOpt = H.ns.SpellReminderOptions
        local stubOpt = {
            builders = {},
            Layout = function() return { intro = noop, finish = function() return {} end } end,
            Card = function()
                return {
                    Check = noop,
                    Text = noop,
                    Finish = noop,
                    Select = function(label, _, _, _, _, onChange)
                        if label == "Recipient Selection" then capturedSelectCb = onChange end
                    end,
                }
            end,
            Choices = function(v) return v end,
            Buttons = noop,
            Refresh = function() R.Refresh() end,
        }
        H.ns.SpellReminderOptions = stubOpt
        assert(loadfile("QUI_Reminders/spell_reminders/settings/spell_reminder_tracking.lua"))("QUI_Reminders", H.ns)
        stubOpt.builders.requests({}, piCfg, noop)
        assert(type(capturedSelectCb) == "function", "recipient selection callback captured from spell_reminder_tracking.lua")
        local modeDiscovers = 0
        local origDiscMode = H.T.Discover
        H.T.Discover = function(...)
            modeDiscovers = modeDiscovers + 1
            return origDiscMode(...)
        end
        capturedSelectCb()
        H.T.Discover = origDiscMode
        H.ns.SpellReminderOptions = origOpt
        assert(modeDiscovers == 1,
            "Astra R8 P3 #3: recipient-mode change must defer reset sync and discover ONCE (got " .. modeDiscovers .. ")")
    end

    -- Leaving group immediately cancels scoped PI cell timer back to 0 Hz!
    piCfg.pi.party.enabled = true
    R.Refresh()
    H.grouped = false
    H.emit("GROUP_ROSTER_UPDATE")
    assert(#activeTimerList() == 0 and tickerCalls == 0,
        "leaving group must cancel scoped PI cell timer back to 0 Hz")

    SecretSentinel.RestoreSecretStub(prevSecret)
    _G.LibStub = nil
    print("OK [2/3]: QUI_Reminders/spell_reminders 0 Hz idle, exact deadlines, secret poll, and restriction lift")
end

---------------------------------------------------------------------------
-- 3. PartyInterrupts: 2-unit RegisterUnitEvent frames, caching, diff-gating
---------------------------------------------------------------------------
do
    local env = dofile("tools/_addon_env.lua")
    local h = env.BuildHarness({ noSeed = true })
    local prevSecret = SecretSentinel.InstallSecretStub()
    local ns = h.ns
    ns.Helpers.IsSecretValue = _G.issecretvalue
    ns.Helpers.SafeValue = function(v, fb)
        if _G.issecretvalue(v) then return fb end
        return v
    end
    local db = h.db.profile.partyInterrupts
    local secret = SecretSentinel.MakeSecretSentinel()

    local frames, bars, plates = {}, {}, {}
    local now, group, raid, combat, instance = 100, true, false, false, false
    local ticker, login
    local viewCounts = {
        getTexture = 0,
        getName = 0,
        unitCanAttack = 0,
    }
    local function newWidgetCounters()
        return {
            setTexture = 0, setDesat = 0, setLabel = 0, setTime = 0,
            setColor = 0, setMinMax = 0, setValue = 0, show = 0, hide = 0,
        }
    end
    local function resetAllBarCounters()
        for _, b in ipairs(bars) do b.c = newWidgetCounters() end
    end

    local function Widget(kind, name, parent)
        local f = {
            kind = kind, parent = parent, shown = true,
            events = {}, c = newWidgetCounters(),
        }
        f.SetClampedToScreen, f.SetWordWrap, f.SetJustifyH = noop, noop, noop
        f.SetAllPoints, f.SetColorTexture, f.SetTexCoord = noop, noop, noop
        f.SetTextColor = noop
        function f:SetParent(p) self.parent = p end
        function f:SetText(s)
            assert(not (issecretvalue and issecretvalue(s)), "secret must not reach SetText")
            if self._role == "label" then self.parent.c.setLabel = self.parent.c.setLabel + 1
            elseif self._role == "time" then self.parent.c.setTime = self.parent.c.setTime + 1 end
            self.text = s
        end
        function f:SetTexture(t)
            assert(not (issecretvalue and issecretvalue(t)), "secret must not reach SetTexture")
            if self._role == "icon" then self.parent.c.setTexture = self.parent.c.setTexture + 1 end
            self.texture = t
        end
        function f:SetDesaturated(d)
            if self._role == "icon" then self.parent.c.setDesat = self.parent.c.setDesat + 1 end
            self.desat = d
        end
        function f:SetStatusBarColor(r, g, b, a)
            self.c.setColor = self.c.setColor + 1
            self.color = { r, g, b, a }
        end
        function f:SetMinMaxValues(_, mx)
            self.c.setMinMax = self.c.setMinMax + 1
            self.max = mx
        end
        function f:SetValue(v)
            self.c.setValue = self.c.setValue + 1
            self.value, self.native = v, nil
        end
        function f:SetHeight(v) self.height = v end
        function f:SetSize(w, ht) self.width, self.height = w, ht end
        function f:ClearAllPoints() self.point = nil end
        function f:SetPoint(...) self.point = { ... } end
        function f:SetShown(v) self.shown = v and true or false end
        function f:Show()
            self.c.show = self.c.show + 1
            self.shown = true
        end
        function f:Hide()
            self.c.hide = self.c.hide + 1
            self.shown = false
        end
        function f:CreateTexture()
            local tex = Widget("Texture", nil, self)
            if self.kind == "StatusBar" and self.bg then tex._role = "icon" end
            return tex
        end
        function f:CreateFontString()
            local fs = Widget("FontString", nil, self)
            if self.kind == "StatusBar" then
                fs._role = self.label and "time" or "label"
            end
            return fs
        end
        function f:RegisterEvent(event) self.events[event] = true end
        function f:RegisterUnitEvent(event, ...)
            local n = select("#", ...)
            -- Enforce the real WoW C-client 2-unit-per-frame limit!
            assert(n >= 1 and n <= 2,
                "RegisterUnitEvent(" .. tostring(event) .. ") passed " .. tostring(n)
                .. " units (WoW client limit is 2 per frame!)")
            self.events[event] = { ... }
        end
        function f:UnregisterAllEvents() self.events = {} end
        function f:SetScript(key, fn) self[key] = fn end
        if name then _G[name] = f end
        if kind == "StatusBar" then bars[#bars + 1] = f end
        if kind == "Frame" then frames[#frames + 1] = f end
        return f
    end

    _G.UIParent = Widget("Root")
    _G.CreateFrame = Widget
    _G.GetTime = function() return now end
    _G.IsInGroup = function() return group end
    _G.IsInRaid = function() return raid end
    _G.IsInInstance = function() return instance, instance and "party" or "none" end
    _G.InCombatLockdown = function() return combat end
    _G.C_Timer = {
        After = function(delay, cb) if delay == 0 then cb() end end,
        NewTicker = function(_, cb)
            ticker = cb
            return { Cancel = function() ticker = nil end }
        end,
    }
    local people = {
        player    = { "Self", "ROGUE", 260 },
        party1    = { "Frost", "MAGE", 64 },
        party2    = { "Winds", "SHAMAN", 262 },
        party3    = { "PetOwner", "WARLOCK", 266 },
        party4    = { "Ice", "DEATHKNIGHT", 250 },
        pet       = { "SelfPet" },
        partypet3 = { "Demon" },
        nameplate2 = { "Enemy" },
    }
    _G.UnitGUID = function(u) return people[u] and people[u][1] end
    _G.UnitIsDeadOrGhost = function(u) return people[u] and people[u].dead or false end
    _G.UnitIsConnected = function(u) return people[u] and not people[u].offline end
    _G.UnitClass = function(u) return nil, people[u] and people[u][2] end
    _G.UnitName = function(u) return people[u] and (people[u].name or people[u][1]) end
    _G.UnitCanAttack = function(_, u)
        viewCounts.unitCanAttack = viewCounts.unitCanAttack + 1
        return u == "nameplate2"
    end
    _G.C_SpecializationInfo = {
        GetInspectSpecialization = function(u) return people[u] and people[u][3] or 0 end,
    }
    local known = { [1766] = true }
    local unknownKnown = {}
    local cooldown = { isEnabled = true, isActive = false }
    local secretSpellIDs = {}
    _G.C_SpellBook = {
        IsSpellKnown = function(id)
            if unknownKnown[id] then return nil end
            return known[id] or false
        end,
    }
    _G.C_Spell = {
        GetSpellTexture = function(id)
            viewCounts.getTexture = viewCounts.getTexture + 1
            if secretSpellIDs[id] then return secret end
            return 50000 + id
        end,
        GetSpellName = function(id)
            viewCounts.getName = viewCounts.getName + 1
            if secretSpellIDs[id] then return secret end
            return "SpellName" .. id
        end,
        GetSpellCooldown = function() return cooldown end,
        GetSpellCooldownDuration = function() return "nativeDur" end,
    }
    _G.C_Secrets = { ShouldUnitSpellCastBeSecret = function() return false end }
    _G.C_NamePlate = {
        GetNamePlateForUnit = function(u) return plates[u] end,
        GetNamePlates = function() return {} end,
    }
    _G.Constants = { TraitConsts = { INSPECT_TRAIT_CONFIG_ID = -1 } }
    local talent = 378848
    _G.C_Traits = {
        HasValidInspectData = function() return true end,
        GetConfigInfo = function() return { treeIDs = { 7 } } end,
        GetTreeNodes = function() return { 8 } end,
        GetNodeInfo = function() return { activeEntry = { entryID = 9 }, activeRank = 1 } end,
        GetEntryInfo = function() return { definitionID = 11 } end,
        GetDefinitionInfo = function() return { spellID = talent } end,
    }
    ns.Helpers.ApplyFontWithFallback, ns.Helpers.ApplyBarStyle = noop, noop
    ns.Helpers.GetClassColor = function(cls)
        if cls == "MAGE" then return 0.25, 0.78, 0.92 end
        if cls == "DEATHKNIGHT" then return 0.77, 0.12, 0.23 end
        return 1, 1, 1
    end
    ns.UIKit = { ResolveFontPath = function() return "font" end }
    ns.CastEngine = { ApplyTimerDriven = function(w, val) w.native = val; return true end }
    ns.WhenLoggedIn = function(cb) login = cb end
    ns.Client = { isForever = false }

    -- Load under secret instrumentation to catch any illegal secret operation!
    for _, file in ipairs({
        "core/registry.lua",
        "modules/dungeon/party_interrupt_spells.lua",
        "modules/dungeon/party_interrupt_view.lua",
        "modules/dungeon/party_interrupts.lua",
    }) do
        local chunk = assert(SecretInstrument.loadString(readAll(file), file))
        chunk("QUI", ns)
    end
    login()
    local tracker = ns.PartyInterrupts

    local function Dispatch(event, ...)
        local unit = select(1, ...)
        local hits = 0
        for _, fr in ipairs(frames) do
            local reg = fr.events[event]
            if reg == true then
                fr:OnEvent(event, ...)
                hits = hits + 1
            elseif type(reg) == "table" then
                assert(#reg <= 2, "frame exceeded 2 units on " .. event)
                local match = false
                for _, u in ipairs(reg) do
                    if u == unit or (issecretvalue and issecretvalue(unit)) then
                        match = true
                        break
                    end
                end
                if match then
                    fr:OnEvent(event, ...)
                    hits = hits + 1
                    if issecretvalue and issecretvalue(unit) then break end
                end
            end
        end
        return hits
    end

    -- 3a. Verify 5 dedicated 2-unit frames cover all 10 unit tokens
    db.enabled = true
    db.showPlayer = true
    db.showSpell = true
    db.showReady = true
    db.showUnknown = true
    tracker.Refresh()

    local coveredCastUnits = {}
    local unitFrameCount = 0
    for _, fr in ipairs(frames) do
        local reg = fr.events.UNIT_SPELLCAST_SUCCEEDED
        if type(reg) == "table" then
            unitFrameCount = unitFrameCount + 1
            assert(#reg == 2, "each unit frame must register exactly 2 tokens (owner + pet)")
            coveredCastUnits[reg[1]] = true
            coveredCastUnits[reg[2]] = true
            for _, ev in ipairs({ "UNIT_PET", "UNIT_CONNECTION", "UNIT_NAME_UPDATE", "UNIT_FLAGS", "PLAYER_SPECIALIZATION_CHANGED" }) do
                local ownerReg = fr.events[ev]
                assert(type(ownerReg) == "table" and #ownerReg == 1 and ownerReg[1] == reg[1],
                    ev .. " must be unit-scoped to single owner " .. reg[1])
            end
        end
    end
    assert(unitFrameCount == 5, "expected 5 dedicated 2-unit frames, got " .. unitFrameCount)
    for _, tok in ipairs({ "player", "pet", "party1", "partypet1", "party2", "partypet2", "party3", "partypet3", "party4", "partypet4" }) do
        assert(coveredCastUnits[tok], "missing UNIT_SPELLCAST_SUCCEEDED coverage for " .. tok)
    end
    assert(frames[1].events.PLAYER_SPECIALIZATION_CHANGED == nil,
        "PLAYER_SPECIALIZATION_CHANGED must not be registered globally on events frame")

    -- Verify party4 & partypet3 receive casts across the dedicated 2-token unit frames
    assert(Dispatch("UNIT_SPELLCAST_SUCCEEDED", "party4", "c1", 47528) == 1)
    assert(bars[5].time.text == "~15", "party4 cast must start Mind Freeze countdown")
    assert(Dispatch("UNIT_SPELLCAST_SUCCEEDED", "partypet3", "c2", 89766) == 1)
    assert(bars[4].time.text == "~30", "partypet3 cast must start Axe Toss countdown")

    -- 3b. O(1) fast-path on UNIT_SPELLCAST_CHANNEL_STOP / UNIT_SPELLCAST_INTERRUPTED
    viewCounts.unitCanAttack = 0
    Dispatch("UNIT_SPELLCAST_CHANNEL_STOP", "nameplate2", "mob1", 999, nil)
    Dispatch("UNIT_SPELLCAST_CHANNEL_STOP", "nameplate2", "mob2", 999, "Creature-Other")
    Dispatch("UNIT_SPELLCAST_INTERRUPTED", "nameplate2", secret, secret, secret)
    assert(viewCounts.unitCanAttack == 0,
        "non-party / nil / secret interrupt sources must exit in O(1) before UnitCanAttack")
    -- Real party member interrupt still works (Coldthirst DK reduction)
    Dispatch("INSPECT_READY", "Ice")
    Dispatch("UNIT_SPELLCAST_INTERRUPTED", "nameplate2", "mob3", 999, "Ice")
    assert(viewCounts.unitCanAttack == 1 and bars[5].time.text == "~12",
        "party member interrupt must still credit Coldthirst reduction")

    -- 3c. Static spell texture & name caching + never caching secret responses
    local texBefore, nameBefore = viewCounts.getTexture, viewCounts.getName
    assert(texBefore <= 5 and nameBefore <= 5, "initial spell lookups should be at most 1 per active spell")
    for _ = 1, 10 do
        people.party2.dead = not people.party2.dead
        Dispatch("UNIT_FLAGS", "party2")
    end
    assert(viewCounts.getTexture == texBefore and viewCounts.getName == nameBefore,
        "repeated redraws must reuse cached spell texture/name with 0 C_Spell calls")

    -- Secret spell texture/name must NOT be cached
    secretSpellIDs[15487] = true
    people.party2 = { "Shadow", "PRIEST", 258 }
    Dispatch("GROUP_ROSTER_UPDATE")
    assert(bars[3].icon.texture == 134400, "secret spell texture must degrade to question mark")
    local secTexCalls, secNameCalls = viewCounts.getTexture, viewCounts.getName
    Dispatch("UNIT_FLAGS", "party2")
    people.party2.dead = true
    Dispatch("UNIT_FLAGS", "party2")
    assert(viewCounts.getTexture > secTexCalls and viewCounts.getName > secNameCalls,
        "secret C_Spell responses must NEVER be cached (subsequent redraw must re-query)")
    people.party2.dead = false
    secretSpellIDs[15487] = nil
    Dispatch("UNIT_SPELLCAST_SUCCEEDED", "party2", "c3", 15487)
    assert(bars[3].icon.texture == 50000 + 15487, "once non-secret, spell icon must resolve and display")
    assert(bars[3].label.text == "Shadow  SpellName15487", "once non-secret, spell name must resolve")
    local cachedTexCalls, cachedNameCalls = viewCounts.getTexture, viewCounts.getName
    people.party2.dead = true
    Dispatch("UNIT_FLAGS", "party2")
    people.party2.dead = false
    Dispatch("UNIT_FLAGS", "party2")
    assert(viewCounts.getTexture == cachedTexCalls and viewCounts.getName == cachedNameCalls,
        "plain C_Spell responses must cache once")

    -- R2 (Astra R1 P2 #6) & R5 (Astra R4 P3): SPELLS_CHANGED invalidates cached spell metadata and draws ONCE (not twice)!
    local origGetTex, origGetName = _G.C_Spell.GetSpellTexture, _G.C_Spell.GetSpellName
    _G.C_Spell.GetSpellTexture = function(id)
        if id == 15487 then viewCounts.getTexture = viewCounts.getTexture + 1; return 999888 end
        return origGetTex(id)
    end
    _G.C_Spell.GetSpellName = function(id)
        if id == 15487 then viewCounts.getName = viewCounts.getName + 1; return "UpdatedSilence" end
        return origGetName(id)
    end
    local spellsChangedDraws = 0
    local origDrawForSpells = tracker.View.Draw
    tracker.View.Draw = function(...)
        spellsChangedDraws = spellsChangedDraws + 1
        return origDrawForSpells(...)
    end
    Dispatch("SPELLS_CHANGED")
    tracker.View.Draw = origDrawForSpells
    assert(spellsChangedDraws == 1 and bars[3].icon.texture == 999888 and bars[3].label.text == "Shadow  UpdatedSilence",
        "SPELLS_CHANGED must invalidate spell metadata cache and draw ONCE (got draws=" .. spellsChangedDraws .. ")")
    _G.C_Spell.GetSpellTexture, _G.C_Spell.GetSpellName = origGetTex, origGetName
    Dispatch("SPELLS_CHANGED")

    -- R3 (Astra R2 P3 #5): Leaving group (inactive, SPELLS_CHANGED unsubscribed), changing spell metadata,
    --     then rejoining MUST invalidate cached spell icon/name on reactivation!
    group = false
    Dispatch("GROUP_ROSTER_UPDATE")
    _G.C_Spell.GetSpellTexture = function(id)
        if id == 15487 then viewCounts.getTexture = viewCounts.getTexture + 1; return 888777 end
        return origGetTex(id)
    end
    _G.C_Spell.GetSpellName = function(id)
        if id == 15487 then viewCounts.getName = viewCounts.getName + 1; return "RejoinedSilence" end
        return origGetName(id)
    end
    group = true
    Dispatch("GROUP_ROSTER_UPDATE")
    assert(bars[3].icon.texture == 888777 and bars[3].label.text == "Shadow  RejoinedSilence",
        "reactivating tracker after inactive period must invalidate spell metadata cache")
    _G.C_Spell.GetSpellTexture, _G.C_Spell.GetSpellName = origGetTex, origGetName
    Dispatch("SPELLS_CHANGED")

    -- 3d. Diff-gated Paint(): casting on party1 must NOT rewrite unchanged bars 1, 3, 4, 5
    resetAllBarCounters()
    Dispatch("UNIT_SPELLCAST_SUCCEEDED", "party1", "c4", 2139)
    assert(bars[2].c.setDesat == 1 and bars[2].c.setMinMax == 1 and bars[2].c.setValue == 1
        and bars[2].c.setTime == 1 and bars[2].c.setColor == 0,
        "changed bar (party1) must update desat/max/value/time while keeping unchanged class color")
    for _, idx in ipairs({ 1, 3, 4, 5 }) do
        local c = bars[idx].c
        assert(c.setTexture == 0 and c.setDesat == 0 and c.setLabel == 0 and c.setColor == 0
            and c.setMinMax == 0 and c.show == 0,
            "unchanged bar " .. idx .. " must skip redundant widget writes on single-member cast")
    end

    -- R3 (Opus R2 #3 + Astra R2 mutant): real full View.Draw() repaint (via party4 UNIT_FLAGS dead flip)
    --     at identical remaining time MUST execute Paint on bar 2 AND skip SetValue!
    local drawSpyCalls = 0
    local origViewDraw = tracker.View.Draw
    tracker.View.Draw = function(...)
        drawSpyCalls = drawSpyCalls + 1
        return origViewDraw(...)
    end
    resetAllBarCounters()
    people.party4.dead = true
    Dispatch("UNIT_FLAGS", "party4")
    tracker.View.Draw = origViewDraw
    assert(drawSpyCalls == 1, "precondition: party4 UNIT_FLAGS triggered a real View.Draw() repaint")
    assert(bars[2].c.setValue == 0,
        "real View.Draw() repaint with identical remaining countdown on bar 2 must skip SetValue")
    people.party4.dead = false
    Dispatch("UNIT_FLAGS", "party4")

    -- R2/R3 (Opus R1 #4 + Opus R2 #1 + Astra R2 P2 #2):
    --     (a) Active timer-driven bar MUST NOT receive SetMinMaxValues on unrelated redraws!
    --     (b) Transitioning from timer-driven active bar to ready MUST call SetMinMaxValues(0, 1) and SetValue(1)!
    local timerDrivenCalls = 0
    local origApplyTimer = ns.CastEngine and ns.CastEngine.ApplyTimerDriven
    ns.CastEngine = ns.CastEngine or {}
    ns.CastEngine.ApplyTimerDriven = function(bar, nativeObj, dir)
        timerDrivenCalls = timerDrivenCalls + 1
        if origApplyTimer then return origApplyTimer(bar, nativeObj, dir) end
        return true
    end
    local nativeDurationObj = { tag = "nativeDur" }
    local origGetDur = _G.C_Spell.GetSpellCooldownDuration
    local origGetCd = _G.C_Spell.GetSpellCooldown
    _G.C_Spell.GetSpellCooldown = function() return { isActive = true, isEnabled = true, startTime = secret, duration = secret } end
    _G.C_Spell.GetSpellCooldownDuration = function() return nativeDurationObj end
    Dispatch("SPELL_UPDATE_COOLDOWN", 1766, 1766)
    assert(timerDrivenCalls >= 1, "active secret player kick must apply timer-driven bar")
    -- Unrelated party2 UNIT_FLAGS redraw while same nativeDurationObj stays active -> MUST NOT call SetMinMaxValues!
    resetAllBarCounters()
    local timerBeforeUnrelated = timerDrivenCalls
    people.party2.dead = true
    Dispatch("UNIT_FLAGS", "party2")
    assert(bars[1].c.setMinMax == 0 and bars[1].c.setValue == 0 and timerDrivenCalls == timerBeforeUnrelated,
        "unrelated redraw while same native timer is active must NOT call SetMinMaxValues/SetValue and freeze timer (mm="
            .. bars[1].c.setMinMax .. " v=" .. bars[1].c.setValue .. ")")
    people.party2.dead = false
    Dispatch("UNIT_FLAGS", "party2")
    resetAllBarCounters()
    _G.C_Spell.GetSpellCooldown = function() return { isActive = false, isEnabled = true, startTime = 0, duration = 0 } end
    _G.C_Spell.GetSpellCooldownDuration = origGetDur
    Dispatch("SPELL_UPDATE_COOLDOWN", 1766, 1766)
    assert(bars[1].c.setMinMax >= 1 and bars[1].c.setValue >= 1,
        "transitioning from timer-driven active bar to ready MUST call SetMinMaxValues and SetValue to release timer")
    -- R4 (Opus M16 / Astra native-timer exit cleanup): subsequent identical ready redraw MUST NOT repeat SetMinMaxValues/SetValue!
    resetAllBarCounters()
    people.party2.dead = true
    Dispatch("UNIT_FLAGS", "party2")
    assert(bars[1].c.setMinMax == 0 and bars[1].c.setValue == 0,
        "ready bar after exiting native timer must clear _lastNative so unchanged redraw does 0 SetMinMax/SetValue (M16)")
    people.party2.dead = false
    Dispatch("UNIT_FLAGS", "party2")
    -- R5 (Opus R4 gap): native -> numeric countdown -> same nativeDurationObj re-applies native timer cleanly!
    -- R6 (Astra R5 P3 #2): failed first ApplyTimerDriven MUST NOT cache _lastNative so next redraw recovers!
    _G.C_Spell.GetSpellCooldown = function() return { isActive = true, isEnabled = true, startTime = secret, duration = secret } end
    _G.C_Spell.GetSpellCooldownDuration = function() return nativeDurationObj end
    local origApplyTD = ns.CastEngine.ApplyTimerDriven
    local failTDOnce = true
    ns.CastEngine.ApplyTimerDriven = function(w, dur, dir)
        if failTDOnce then
            failTDOnce = false
            return false
        end
        return origApplyTD(w, dur, dir)
    end
    Dispatch("SPELL_UPDATE_COOLDOWN", 1766, 1766)
    assert(bars[1]._lastNative == nil,
        "Astra R5 P3 #2: failed ApplyTimerDriven must NOT cache _lastNative")
    local tdBeforeRetry = timerDrivenCalls
    Dispatch("SPELL_UPDATE_COOLDOWN", 1766, 1766)
    ns.CastEngine.ApplyTimerDriven = origApplyTD
    assert(timerDrivenCalls == tdBeforeRetry + 1 and rawequal(bars[1]._lastNative, nativeDurationObj),
        "Astra R5 P3 #2: next redraw after failed ApplyTimerDriven must retry and cache _lastNative on success")
    local timerBeforeCountdown = timerDrivenCalls
    _G.C_Spell.GetSpellCooldown = function() return { isActive = true, isEnabled = true, startTime = now, duration = 15, modRate = 1 } end
    Dispatch("SPELL_UPDATE_COOLDOWN", 1766, 1766)
    assert(bars[1]._lastNative == nil, "leaving native timer for numeric countdown must clear _lastNative")
    _G.C_Spell.GetSpellCooldown = function() return { isActive = true, isEnabled = true, startTime = secret, duration = secret } end
    Dispatch("SPELL_UPDATE_COOLDOWN", 1766, 1766)
    assert(timerDrivenCalls == timerBeforeCountdown + 1,
        "returning to same nativeDurationObj after countdown must re-apply native timer")
    -- R8 (Astra R7 Standards): native -> unknown (player death) where _lastValue is ALREADY 0 and _lastTotal is ALREADY 1
    -- MUST still call SetMinMaxValues and SetValue to release the native timer (pins leavingNative guard)!
    resetAllBarCounters()
    people.player.dead = true
    Dispatch("UNIT_FLAGS", "player")
    assert(bars[1].c.setMinMax >= 1 and bars[1].c.setValue >= 1 and bars[1].native == nil and bars[1]._lastNative == nil,
        ("Astra R7 Standards: native->unknown (player death with cached val=0) must call SetMinMax/SetValue to release native timer (mm=%d v=%d)"):format(
            bars[1].c.setMinMax, bars[1].c.setValue))
    people.player.dead = false
    Dispatch("UNIT_FLAGS", "player")
    _G.C_Spell.GetSpellCooldown = origGetCd
    _G.C_Spell.GetSpellCooldownDuration = origGetDur
    Dispatch("SPELL_UPDATE_COOLDOWN", 1766, 1766)

    -- R2 (Astra R1 mutant): recycled plate badge clears _last* caches and repaints cleanly on reattach!
    db.friendlyPlates = true
    tracker.Refresh()
    local plate1 = { SetPoint = function() end, GetObjectType = function() return "Frame" end }
    local origGetPlate = _G.C_NamePlate and _G.C_NamePlate.GetNamePlateForUnit
    _G.C_NamePlate = _G.C_NamePlate or {}
    _G.C_NamePlate.GetNamePlateForUnit = function(u) return (u == "nameplate1" or u == "nameplate2") and plate1 or nil end
    local origUnitGUID = _G.UnitGUID
    _G.UnitGUID = function(u)
        if u == "nameplate1" or u == "nameplate2" then return "Frost" end
        return origUnitGUID(u)
    end
    local framesBeforePlate = #frames
    Dispatch("NAME_PLATE_UNIT_ADDED", "nameplate1")
    local plateBadge = frames[#frames]
    assert(#frames == framesBeforePlate + 1 and plateBadge and plateBadge.icon and plateBadge.icon.texture == 50000 + 2139,
        "initial friendly plate attach must create badge with party1 Counterspell texture")
    Dispatch("NAME_PLATE_UNIT_REMOVED", "nameplate1")
    assert(plateBadge._lastTexture == nil and plateBadge._lastTimeText == nil,
        "RemovePlate must reset widget diff caches before pooling badge")
    plateBadge.icon.texture = nil -- prove Paint actually re-invokes SetTexture on recycled badge
    Dispatch("NAME_PLATE_UNIT_ADDED", "nameplate2")
    assert(#frames == framesBeforePlate + 1 and plateBadge.shown == true and plateBadge.icon.texture == 50000 + 2139,
        "recycled plate badge must be reused from pool and repaint texture cleanly")
    Dispatch("NAME_PLATE_UNIT_REMOVED", "nameplate2")
    _G.UnitGUID = origUnitGUID
    if origGetPlate then _G.C_NamePlate.GetNamePlateForUnit = origGetPlate end
    db.friendlyPlates = false
    tracker.Refresh()

    -- When party1's timer expires into "likely", its color transitions to readyColor (setColor == 1)
    resetAllBarCounters()
    now = now + 26
    if ticker then ticker() end
    assert(bars[2].c.setColor == 1 and bars[2].time.text == "~Ready",
        "party1 transitioning to likely must update status bar color to readyColor")

    -- Unchanged INSPECT_READY must not trigger redundant redraws
    resetAllBarCounters()
    Dispatch("INSPECT_READY", "Ice")
    for idx = 1, 5 do
        assert(bars[idx].c.setValue == 0 and bars[idx].c.setTime == 0,
            "unchanged INSPECT_READY must skip redraw")
    end

    -- showPlayer = false unregisters player/pet frame; disabling unregisters all frames
    db.showPlayer = false
    tracker.Refresh()
    local activeUnitFrames = 0
    for _, fr in ipairs(frames) do
        local reg = fr.events.UNIT_SPELLCAST_SUCCEEDED
        if type(reg) == "table" then
            activeUnitFrames = activeUnitFrames + 1
            assert(reg[1] ~= "player" and reg[2] ~= "pet", "showPlayer=false must not watch player/pet")
        end
    end
    assert(activeUnitFrames == 4, "showPlayer=false must use only 4 party unit frames")

    -- Empty tracked roster (showPlayer=false, all party offline, enemyPlates=false) unregisters global interrupt events,
    -- AND bringing party1 back online via GROUP_ROSTER_UPDATE (non-forced Rebuild!) re-subscribes them!
    db.showPlayer = false
    db.enemyPlates = false
    for i = 1, 4 do people["party" .. i].offline = true end
    Dispatch("GROUP_ROSTER_UPDATE")
    assert(frames[1].events.UNIT_SPELLCAST_INTERRUPTED == nil
        and frames[1].events.UNIT_SPELLCAST_CHANNEL_STOP == nil,
        "interrupt/channel events must stay unregistered when enemyPlates=false and #roster==0")
    people.party1.offline = false
    Dispatch("GROUP_ROSTER_UPDATE")
    assert(bars[1].shown == true,
        "Opus R10 Nit #2: solo Coldthirst DK with genuinely unknown primary spell (nil) must remain included/visible before cast")
    assert(frames[1].events.UNIT_SPELLCAST_INTERRUPTED == true
        and frames[1].events.UNIT_SPELLCAST_CHANNEL_STOP == true,
        "Astra R8 Standards: non-forced GROUP_ROSTER_UPDATE bringing party1 online must re-subscribe interrupt events")
    people.party1.offline = true
    Dispatch("GROUP_ROSTER_UPDATE")
    assert(frames[1].events.UNIT_SPELLCAST_INTERRUPTED == nil,
        "precondition: interrupt events dropped again when #roster returns to 0")

    -- R9 (Astra R8 Spec P2 #1): Solo-connected Rogue (showPlayer=true, all party offline, enemyPlates=false)
    -- with unavailable cooldown query MUST keep interrupt subscriptions so an unmatched interrupt retires
    -- an expired Kick estimate from ~Ready to '?'!
    local savedPlayer = people.player
    local savedGetCdSolo = _G.C_Spell.GetSpellCooldown
    _G.C_Spell.GetSpellCooldown = function() return nil end
    db.showPlayer = true
    tracker.Refresh()
    assert(frames[1].events.UNIT_SPELLCAST_INTERRUPTED == true
        and frames[1].events.UNIT_SPELLCAST_CHANNEL_STOP == true,
        "Astra R8 P2 #1: solo-connected tracked player must keep interrupt subscriptions for estimate invalidation")
    Dispatch("UNIT_SPELLCAST_SUCCEEDED", "player", "rogueKick1", 1766)
    now = now + 15.5
    if ticker then ticker() end
    assert(bars[1].time.text == "~Ready", "precondition: expired Rogue Kick estimate shows ~Ready")
    Dispatch("UNIT_SPELLCAST_INTERRUPTED", "nameplate2", "mobRogue", 999, "Self")
    assert(bars[1].time.text == "?",
        "Astra R8 P2 #1: unmatched interrupt must retire solo-connected Rogue's stale ~Ready estimate to '?', got "
            .. tostring(bars[1].time.text))

    -- R8/R9 (Astra R7 P3 #4 & Astra R8 Standards & Opus R8 Nit #1): Solo-connected Death Knight WITH Coldthirst (378848)
    -- via non-forced GROUP_ROSTER_UPDATE (even when Known(47528) is transiently unavailable!) credits ~12s -> ~Ready at 12.1s!
    people.player = { "SelfDK", "DEATHKNIGHT", 250 }
    known[1766] = false
    known[47528] = nil
    unknownKnown[47528] = true -- genuinely returns nil (Astra R9 P3 #1 & Opus R8 Nit #1)
    known[378848] = true -- Coldthirst
    Dispatch("GROUP_ROSTER_UPDATE")
    assert(bars[1].shown == true,
        "Opus R10 Nit #2: solo Coldthirst DK with genuinely unknown primary spell (nil) must remain included/visible before cast")
    assert(frames[1].events.UNIT_SPELLCAST_INTERRUPTED == true
        and frames[1].events.UNIT_SPELLCAST_CHANNEL_STOP == true,
        "Astra R7/R8: solo-connected Coldthirst DK (even with unknown primary spell) must keep interrupt subscriptions")
    Dispatch("UNIT_SPELLCAST_SUCCEEDED", "player", "dkCast1", 47528)
    Dispatch("UNIT_SPELLCAST_INTERRUPTED", "nameplate2", "mobDK", 999, "SelfDK")
    assert(bars[1].time.text == "~12",
        "Astra R7/R8: solo-connected Coldthirst DK Mind Freeze interrupt must show ~12, got " .. tostring(bars[1].time.text))
    now = now + 12.1
    if ticker then ticker() end
    assert(bars[1].time.text == "~Ready",
        "Astra R7/R8: Coldthirst DK Mind Freeze must be ~Ready after 12.1s, got " .. tostring(bars[1].time.text))
    unknownKnown[47528] = nil
    known[47528] = false
    known[378848] = false
    known[1766] = true
    people.player = savedPlayer
    _G.C_Spell.GetSpellCooldown = savedGetCdSolo

    -- Disabling module unregisters EVERY frame (main + all 5 unit frames)
    db.enabled = false
    tracker.Refresh()
    for i, fr in ipairs(frames) do
        assert(next(fr.events) == nil, "frame " .. i .. " must have 0 events when module disabled")
    end
    assert(not ticker, "ticker must be stopped when disabled")

    SecretSentinel.RestoreSecretStub(prevSecret)
    print("OK [3/3]: PartyInterrupts 2-unit frames, scoped events, spell cache, diff-gating, and secrets")
end

print("ALL OK: perf_18_combat_trackers_test")
