-- luacheck: globals LibStub CreateFrame CreateFontFamily UIParent InCombatLockdown C_Timer GetTime UnitCanAttack UnitExists UnitClass UnitPower UnitPowerMax UnitPowerType UnitGUID UnitName UnitIsPlayer UnitStagger UnitHealthMax GetRuneCooldown GetUnitChargedPowerPoints GetPowerBarColor GetPowerRegenForPowerType GetShapeshiftFormID C_SpecializationInfo C_Item C_Container C_ClassColor C_ChatInfo C_Spell C_SpellBook C_UnitAuras Enum RAID_CLASS_COLORS QUI QUIPowerBar QUISecondaryPowerBar QUI_BagWindow Ambiguate GetPlayerInfoByGUID UnitClassFromGUID ChatFrameUtil CHAT_INVERTED_CATEGORY_LIST CHAT_GUILD_GET CHAT_WHISPER_GET CHAT_SAY_GET CHAT_CHANNEL_GET GetMoney GetInventoryItemTexture IsInRaid IsInGroup issecretvalue GetLocale C_Bank StaticPopup_Hide GetNumGuildBankTabs GetGuildBankTabInfo GetGuildBankTabCost QueryGuildBankTab SetCurrentGuildBankTab QueryGuildBankLog GetGuildBankMoney GetGuildBankWithdrawMoney CanWithdrawGuildBankMoney GetNumGuildBankTransactions C_UIFileAsset bit securecallfunction geterrorhandler wipe strmatch
--
-- tools/perf_tests/perf_20_chat_bags_media_test.lua
-- Performance and behavior test for Optimization #20:
--   1. core/utils.lua: ns.MediaCache / ns.Helpers.FetchMedia on the real LibSharedMedia-3.0
--   2. QUI_ResourceBars: a refresh that changes nothing touches no style and allocates nothing,
--      and every setting that does change shows on the next one
--   3. QUI_Chat/chat/message_format.lua: the same lines as before, with known senders answered from
--      the caches, and secret payloads never compared, indexed or tested
--   4. QUI_Bags: pooled slot cells and memoized item details that are never stale
--
-- Run:
--   luajit tools/perf_tests/perf_20_chat_bags_media_test.lua
--   luajit -joff tools/perf_tests/perf_20_chat_bags_media_test.lua
--   lua5.1 tools/perf_tests/perf_20_chat_bags_media_test.lua

local SecretSentinel = dofile("tests/helpers/secret_sentinel.lua")
SecretSentinel.InstallSecretStub() -- first: the modules keep their own reference to issecretvalue

local function noop() end

local function eq(actual, expected, msg)
    if actual ~= expected then
        error(("%s (expected %s, got %s)"):format(msg, tostring(expected), tostring(actual)), 2)
    end
end

local function near(actual, expected, msg)
    if type(actual) ~= "number" or math.abs(actual - expected) > 1e-9 then
        error(("%s (expected %s, got %s)"):format(msg, tostring(expected), tostring(actual)), 2)
    end
end

-- Garbage made by `times` calls, in bytes. Measured without the JIT compiler: its traces are garbage of their own, and compiled
-- code can leave out an allocation that is there. The least of a few runs, for what the interpreter itself does once in a while.
local jit = rawget(_G, "jit")
local jitOn = jit and jit.status()
-- The collector shortens the call stack, which grows back once when calls go deep: with `deep` that is over before it counts.
local function BytesOf(times, fn, deep)
    if jitOn then
        jit.off()
        jit.flush()
    end
    for _ = 1, 200 do fn() end
    local least = math.huge
    for _ = 1, 5 do
        collectgarbage("collect")
        collectgarbage("stop")
        if deep then fn() end
        local before = collectgarbage("count")
        for _ = 1, times do fn() end
        local used = collectgarbage("count") - before
        collectgarbage("restart")
        least = math.min(least, used)
    end
    if jitOn then jit.on() end
    return least * 1024
end

local function Load(path, ns)
    return assert(loadfile(path))("QUI", ns)
end

wipe = function(t) for k in pairs(t) do t[k] = nil end return t end
strmatch = string.match
securecallfunction = function(fn, ...) return fn(...) end
geterrorhandler = function() return function(err) error(err, 0) end end
GetLocale = function() return "enUS" end
C_UIFileAsset = { IsKnownFile = function() return true end }
bit = bit or { band = noop } -- the library only takes a reference: no media here comes with a language mask

---------------------------------------------------------------------------
-- Widgets: count every call, remember what was last set, and answer nothing they were not told
---------------------------------------------------------------------------
local calls = {}
local function ResetCalls() for k in pairs(calls) do calls[k] = 0 end end
local function Calls(name) return calls[name] or 0 end

local NewFontString -- a test can dress a font string before its owner sees it
local failSetFont = 0 -- how many of the next SetFont calls do nothing and say so
local textureTook -- what SetStatusBarTexture says about a texture that took: the client says true, a simpler stand-in nothing

local Methods = {}
local function Method(name, fn)
    Methods[name] = function(self, ...)
        calls[name] = (calls[name] or 0) + 1
        return fn(self, ...)
    end
end

local widgetMeta = {}
local function Widget(name)
    local w = setmetatable({ _shown = true, _w = 200, _h = 12, _level = 1 }, widgetMeta)
    if name then _G[name] = w end
    return w
end

local VERBS = { "^Set", "^Get", "^Clear", "^Enable", "^Register", "^Unregister", "^Apply", "^Stop", "^Start", "^Update", "^Hook", "^Scroll" }
widgetMeta.__index = function(_, key)
    local method = Methods[key]
    if method then return method end
    if type(key) ~= "string" then return nil end
    for i = 1, #VERBS do
        if key:find(VERBS[i]) then return noop end
    end
    return nil
end

function Methods.CreateTexture() return Widget() end
function Methods.CreateFontString()
    local text = Widget()
    text._shadowX, text._shadowY = 1, -1 -- what a template brings along
    if NewFontString then NewFontString(text) end
    return text
end
function Methods:Show() self._shown = true end
function Methods:Hide() self._shown = false end
function Methods:SetShown(shown) self._shown = shown and true or false end
function Methods:IsShown() return self._shown end
Methods.IsVisible = Methods.IsShown
function Methods:SetSize(w, h) self._w, self._h = w, h end
function Methods:SetWidth(w) self._w = w end
function Methods:SetHeight(h) self._h = h end
function Methods:GetWidth() return self._w end
function Methods:GetHeight() return self._h end
function Methods.GetCenter() return 500, 500 end
function Methods.GetStringWidth() return 40 end
function Methods:SetFrameLevel(level) self._level = level end
function Methods:GetFrameLevel() return self._level end
function Methods.GetStatusBarTexture(self) self._fill = self._fill or Widget() return self._fill end
function Methods:SetScript(script, fn) self["_on" .. script] = fn end
function Methods:SetText(text) self._text = text end
function Methods:GetFont() return self._font, self._fontSize, self._fontFlags end
function Methods:SetPoint(point, relative, relativePoint, x, y)
    self._point, self._relative, self._relativePoint, self._x, self._y = point, relative, relativePoint, x, y
end
function Methods:ClearAllPoints() self._point, self._relative, self._relativePoint, self._x, self._y = nil, nil, nil, nil, nil end
function Methods:SetMinMaxValues(min, max) self._min, self._max = min, max end
function Methods:SetValue(value) self._value = value end
function Methods:SetFormattedText(_, first, second) self._first, self._second = first, second end
Method("SetColorTexture", function(self, r, g, b, a) self._r, self._g, self._b, self._a = r, g, b, a end)
Method("SetStatusBarTexture", function(self, path)
    if self._refusals and self._refusals > 0 then -- how many of its next textures the widget does not take
        self._refusals = self._refusals - 1
        return false
    end
    self._texture = path
    return textureTook
end)
Method("SetTextColor", function(self, r, g, b, a) self._r, self._g, self._b, self._a = r, g, b, a end)
Method("SetStatusBarColor", function(self, r, g, b, a)
    self._r, self._g, self._b, self._a = r, g, b, a
    if self._colors then self._colors[#self._colors + 1] = table.concat({ r, g, b, a }, " ") end
end)
Method("SetFont", function(self, path, size, flags)
    if failSetFont > 0 then
        failSetFont = failSetFont - 1
        return false
    end
    self._font, self._fontSize, self._fontFlags = path, size, flags
    return true
end)
Method("SetShadowOffset", function(self, x, y) self._shadowX, self._shadowY = x, y end)
Method("SetJustifyH", function(self, align) self._align = align end)

CreateFrame = function(_, name) return Widget(name) end
UIParent = Widget()
C_Timer = { After = noop, NewTimer = function() return { Cancel = noop } end, NewTicker = function() return { Cancel = noop } end }
local clock = 100
GetTime = function() return clock end

---------------------------------------------------------------------------
-- 1. MediaCache on the real library
---------------------------------------------------------------------------
dofile("libs/LibStub/LibStub.lua")
dofile("libs/CallbackHandler-1.0/CallbackHandler-1.0.lua")
dofile("libs/LibSharedMedia-3.0/LibSharedMedia-3.0.lua")

local LSM = LibStub("LibSharedMedia-3.0")
local fetches = 0
do
    local fetch = LSM.Fetch
    LSM.Fetch = function(self, mediaType, name, ...)
        fetches = fetches + 1
        assert(not issecretvalue(name), "a secret name must never reach the library")
        return fetch(self, mediaType, name, ...)
    end
end

local profile = { general = { font = "Quazii", fontOutline = "OUTLINE" } }
local core = { db = { profile = profile } }
QUI = { QUICore = core }

local specID = 260
C_SpecializationInfo = { GetSpecialization = function() return 1 end, GetSpecializationInfo = function() return specID end }

local ns = { Addon = core, L = setmetatable({}, { __index = function(_, key) return key end }) }
Load("core/safecall.lua", ns)
Load("core/utils.lua", ns)
Load("core/appearance.lua", ns)

local Helpers = ns.Helpers
local Fetch = Helpers.FetchMedia

do
    assert(ns.LSM == LSM and type(Fetch) == "function" and type(ns.MediaCache) == "table", "the cache must sit on ns")

    LSM:Register("font", "Quazii", "Fonts\\Quazii.ttf")
    LSM:Register("statusbar", "Bar", "Interface\\Textures\\Bar.tga")
    LSM:Register("border", "Edge", "Interface\\Textures\\Edge.tga")
    LSM:Register("background", "Paper", "Interface\\Textures\\Paper.tga")
    LSM:Register("sound", "Ding", "Interface\\Sounds\\Ding.ogg")
    LSM:Register("widgetskin", "Odd", "Interface\\Textures\\Odd.tga")

    for mediaType, media in pairs({
        font = { "Quazii", "Fonts\\Quazii.ttf" }, statusbar = { "Bar", "Interface\\Textures\\Bar.tga" },
        border = { "Edge", "Interface\\Textures\\Edge.tga" }, background = { "Paper", "Interface\\Textures\\Paper.tga" },
        sound = { "Ding", "Interface\\Sounds\\Ding.ogg" }, widgetskin = { "Odd", "Interface\\Textures\\Odd.tga" },
    }) do
        fetches = 0
        for _ = 1, 100 do eq(Fetch(mediaType, media[1]), media[2], mediaType .. " must resolve") end
        eq(fetches, 1, mediaType .. ": a hundred lookups ask the library once")
        eq(ns.MediaCache:Fetch(mediaType, media[1]), media[2], mediaType .. ": the library-shaped call must answer the same")
        eq(fetches, 1, mediaType .. ": both calls share one cache")
    end

    fetches = 0
    for _ = 1, 100 do
        eq(Fetch("font", "Interface\\AddOns\\X\\a.ttf"), "Interface\\AddOns\\X\\a.ttf", "a backslash path is its own answer")
        eq(Fetch("statusbar", "Interface/AddOns/X/a", true), "Interface/AddOns/X/a", "a slash path is its own answer")
    end
    eq(fetches, 0, "a direct path must never reach LSM:Fetch")
    LSM:Register("statusbar", "Half/Half", "Interface\\Textures\\Half.tga")
    eq(Fetch("statusbar", "Half/Half"), "Interface\\Textures\\Half.tga", "a registered name that has a slash in it is still a name")

    -- noDefault and default answers must not leak into each other, whichever is asked first.
    local default = LSM:Fetch("font", "Nobody")
    assert(default, "LSM has a default font")
    eq(Fetch("font", "Missing A", true), nil, "no default when none is wanted")
    eq(Fetch("font", "Missing A"), default, "a remembered miss must not hide the default")
    eq(Fetch("font", "Missing B"), default, "the default stands in")
    eq(Fetch("font", "Missing B", true), nil, "a remembered default must not turn up as a match")
    fetches = 0
    for _ = 1, 100 do Fetch("font", "Missing A", true) Fetch("font", "Missing B") end
    eq(fetches, 0, "misses are remembered too")

    -- A pack that registers late.
    Fetch("statusbar", "Bar")
    LSM:Register("font", "Missing A", "Fonts\\Late.ttf")
    eq(Fetch("font", "Missing A", true), "Fonts\\Late.ttf", "a late pack must be seen, without a default")
    eq(Fetch("font", "Missing A"), "Fonts\\Late.ttf", "a late pack must be seen, with a default")
    fetches = 0
    Fetch("statusbar", "Bar")
    eq(fetches, 0, "a new font leaves the textures alone")

    -- A global override replaces every name of its type, and goes away again.
    LSM:SetGlobal("font", "Missing A")
    eq(Fetch("font", "Quazii"), "Fonts\\Late.ttf", "SetGlobal must reach a cached name")
    eq(Fetch("statusbar", "Bar"), "Interface\\Textures\\Bar.tga", "SetGlobal for fonts is only for fonts")
    LSM:SetGlobal("font", nil)
    eq(Fetch("font", "Quazii"), "Fonts\\Quazii.ttf", "lifting the override must be seen as well")

    -- A type nobody knows yet: no default to stand in, and none is remembered as "nothing".
    eq(Fetch("notatype", "Thing"), nil, "an unknown type has no answer")
    LSM:Register("notatype", "Thing", "Interface\\Textures\\Thing.tga")
    eq(Fetch("notatype", "Thing"), "Interface\\Textures\\Thing.tga", "until something registers it")
    eq(Fetch(nil, "Bar"), nil, "no type, no answer")
    eq(Fetch(5, "Bar"), nil, "a type is a string")

    -- Names that are not names behave as they do in the library.
    eq(Fetch("font", nil), LSM:Fetch("font", nil), "nil name")
    eq(Fetch("font", nil, true), LSM:Fetch("font", nil, true), "nil name without a default")
    eq(Fetch("font", ""), LSM:Fetch("font", ""), "empty name")
    eq(Fetch("font", "", true), nil, "empty name without a default")
    local secret = SecretSentinel.MakeSecretSentinel()
    eq(Fetch("font", secret), default, "a secret name gets the default")
    eq(Fetch("font", secret, true), nil, "a secret name matches nothing")
    eq(ns.MediaCache:Fetch("font", secret), default, "nor does it by the library-shaped call")

    -- A type that has media but no default. It can still get one, and the library tells nobody.
    LSM:Register("lamp", "Lit", "Interface\\Textures\\Lit.tga")
    for _ = 1, 2 do eq(Fetch("lamp", "Nobody"), nil, "no default to stand in yet") end
    assert(LSM:SetDefault("lamp", "Lit"), "the default must take")
    eq(Fetch("lamp", "Nobody"), "Interface\\Textures\\Lit.tga", "a default set after a miss stands in from then on")
    eq(Fetch("lamp", "Nobody", true), nil, "but only for those who want one")
    fetches = 0
    for _ = 1, 100 do Fetch("lamp", "Nobody") end
    eq(fetches, 0, "and it is remembered")

    eq(BytesOf(1000, function()
        Fetch("font", "Quazii")
        Fetch("statusbar", "Bar", true)
        Fetch("font", "Missing B")
        Fetch("font", "Missing B", true)
        Fetch("font", "Interface\\AddOns\\X\\a.ttf")
        Helpers.GetGeneralFont()
    end), 0, "a warm lookup must not allocate")

    -- A newer copy of the library takes over in place: other functions in the same table, and media nobody announced.
    eq(Fetch("statusbar", "Upgrade", true), nil, "not there before the upgrade")
    local oldFetch = LSM.Fetch
    LSM.MediaTable.statusbar.Upgrade = "Interface\\Textures\\Upgrade.tga"
    LSM.MediaTable.statusbar.Bar = "Interface\\Textures\\NewBar.tga"
    LSM.Fetch = function(...) return oldFetch(...) end
    eq(Fetch("statusbar", "Upgrade", true), "Interface\\Textures\\Upgrade.tga", "an upgraded library must be asked again")
    eq(Fetch("statusbar", "Bar"), "Interface\\Textures\\NewBar.tga", "about the names it knew before as well")
    fetches = 0
    for _ = 1, 100 do Fetch("statusbar", "Upgrade", true) Fetch("statusbar", "Bar") end
    eq(fetches, 0, "and its answers are kept like those of the old one")
    LSM:Register("statusbar", "After the upgrade", "Interface\\Textures\\After.tga")
    eq(Fetch("statusbar", "After the upgrade", true), "Interface\\Textures\\After.tga", "it still says what changed")
    LSM.MediaTable.statusbar.Bar = "Interface\\Textures\\Bar.tga"
    ns.MediaCache.Invalidate("statusbar")

    -- The library can be missing, or be another one than before.
    ns.LSM = nil
    eq(Fetch("font", "Quazii"), nil, "no library, no name lookups")
    eq(Fetch("font", "Fonts\\X.ttf"), "Fonts\\X.ttf", "no library, a path still works")
    eq(Fetch("font", nil), nil, "no library, no name")
    local stubFetches = 0
    ns.LSM = { Fetch = function(_, _, name) stubFetches = stubFetches + 1 return "stub:" .. name end }
    eq(Fetch("font", "Quazii"), "stub:Quazii", "a replaced library must be asked")
    Fetch("font", "Quazii")
    eq(stubFetches, 2, "a library that cannot say what changed is asked every time")
    ns.LSM = LSM
    eq(Fetch("font", "Quazii"), "Fonts\\Quazii.ttf", "the real library is back")
    LSM:Register("font", "Even later", "Fonts\\Later.ttf")
    eq(Fetch("font", "Even later", true), "Fonts\\Later.ttf", "and still says what changed")
    print("ok 1: media cache")
end

---------------------------------------------------------------------------
-- 2. Resource bars
---------------------------------------------------------------------------
Enum = { PowerType = {
    Mana = 0, Rage = 1, Focus = 2, Energy = 3, ComboPoints = 4, Runes = 5, RunicPower = 6, SoulShards = 7, LunarPower = 8,
    HolyPower = 9, Maelstrom = 11, Chi = 12, Insanity = 13, ArcaneCharges = 16, Fury = 17, Essence = 19,
} }

local playerClass, inCombat = "ROGUE", true
local pixel = 1
UnitClass = function() return playerClass, playerClass end
UnitExists = function() return true end
UnitCanAttack = function() return true end
UnitPowerType = function() return 3 end
UnitPower = function(_, resource) return resource == 4 and 3 or 60 end
UnitPowerMax = function(_, resource) return resource == 4 and 5 or 100 end
GetRuneCooldown = function(i) return 95, 10, i <= 4 end
GetPowerBarColor = function() return { r = 1, g = 1, b = 1 } end
InCombatLockdown = function() return inCombat end
RAID_CLASS_COLORS = { ROGUE = { r = 1, g = 0.96, b = 0.41 }, DEATHKNIGHT = { r = 0.77, g = 0.12, b = 0.23 } }

local fontCalls = 0
do
    local applyFont = Helpers.ApplyFontWithFallback
    Helpers.ApplyFontWithFallback = function(...)
        fontCalls = fontCalls + 1
        return applyFont(...)
    end
end

function core:GetHUDFrameLevel() return 100 end
function core:GetPixelSize() return pixel end
function core:PixelRound(value) return math.floor(value / pixel + 0.5) * pixel end
function core:Pixels(count) return count * pixel end
function core:SetSnappedPoint() end
function core:ApplyPixelSnapping() end
function core:RegisterPostEnable() end

local function LoadResourceBars(class, spec)
    playerClass, specID = class, spec
    core.powerBar, core.secondaryPowerBar = nil, nil
    core.RefreshAll = nil
    QUIPowerBar, QUISecondaryPowerBar = nil, nil
    ns.UIKit = {
        CreateBackground = function(bar) return bar:CreateTexture() end,
        CreateBackdropBorder = function() return Widget() end,
    }
    ns.SkinBase = { ApplyPixelBackdrop = noop }
    profile.powerBar = {
        enabled = true, visibility = "always", width = 200, height = 8, texture = "Bar", textSize = 12, showText = true,
        colorMode = "power", showTicks = true, standaloneMode = true, orientation = "HORIZONTAL",
    }
    profile.secondaryPowerBar = {
        enabled = true, visibility = "always", width = 200, height = 8, texture = "Bar", textSize = 12, showText = true,
        colorMode = "class", showTicks = true, standaloneMode = true, orientation = "HORIZONTAL",
        indicators = { enabled = false },
    }
    profile.powerColors = {
        energy = { 1, 1, 0, 1 }, comboPoints = { 1, 0, 0, 1 }, runicPower = { 0, 0.8, 1, 1 }, runes = { 0.5, 0.5, 0.5, 1 },
        bloodRunes = { 1, 0, 0, 1 },
    }
    Load("QUI_ResourceBars/resourcebars/resourcebars.lua", ns)
    assert(core.UpdatePowerBar and core.UpdateSecondaryPowerBar, "resource bars must load")
end

local function UpdateBoth()
    core:UpdatePowerBar()
    core:UpdateSecondaryPowerBar()
end

local function CountUpdate()
    ResetCalls()
    fontCalls, fetches = 0, 0
    UpdateBoth()
end

local STYLE_CALLS = { "SetColorTexture", "SetStatusBarTexture", "SetTextColor", "SetFont", "SetShadowOffset", "SetJustifyH" }
local function AssertQuiet(what)
    CountUpdate()
    for _, name in ipairs(STYLE_CALLS) do eq(Calls(name), 0, what .. ": " .. name) end
    eq(fontCalls, 0, what .. ": font passes")
    eq(fetches, 0, what .. ": LSM:Fetch")
end

do
    LoadResourceBars("ROGUE", 260)
    local pCfg, sCfg = profile.powerBar, profile.secondaryPowerBar
    CountUpdate()
    local primary, secondary = core.powerBar, core.secondaryPowerBar
    assert(primary:IsShown() and secondary:IsShown(), "both bars must show")
    for _, bar in ipairs({ primary, secondary }) do
        eq(bar.Background._r, 0.15, "the default background must be painted on the first refresh")
        eq(bar.Background._a, 1, "the default background is opaque")
        eq(bar.StatusBar._texture, "Interface\\Textures\\Bar.tga", "texture")
        eq(bar.TextValue._font, "Fonts\\Quazii.ttf", "font")
        eq(bar.TextValue._fontSize, 12, "font size")
        eq(bar.TextValue._r, 1, "text color")
        eq(bar.TextValue._align, "CENTER", "text placement")
        eq(bar.TextValue._shadowX, 0, "no shadow to the side")
        eq(bar.TextValue._shadowY, 0, "no shadow below")
    end
    -- Five combo points, four dividers, each at its share of the bar less half its own width.
    eq(#secondary.ticks, 4, "combo point dividers")
    for i, tick in ipairs(secondary.ticks) do
        near(tick._x, math.floor((i / 5) * 200 - 0.5 + 0.5), "divider " .. i)
        eq(tick._a, 1, "divider " .. i .. " is black")
    end

    AssertQuiet("nothing changed")
    eq(BytesOf(200, UpdateBoth), 0, "a refresh that changes nothing must not allocate, closures included")
    eq(BytesOf(1000, function()
        core:UpdatePowerBarValue()
        core:UpdateSecondaryPowerBarValue()
    end), 0, "a power event must not allocate")

    -- Everything that can change must show on the next refresh, and only once.
    local function Changes(what, apply, look, expected)
        apply()
        CountUpdate()
        eq(look(), expected, what)
        AssertQuiet("after " .. what)
    end
    Changes("background table replaced", function() pCfg.bgColor = { 0.4, 0, 0, 1 } end,
        function() return primary.Background._r end, 0.4)
    Changes("background edited in place", function() pCfg.bgColor[1] = 0.6 end,
        function() return primary.Background._r end, 0.6)
    Changes("background alpha", function() sCfg.bgColor = { 0.15, 0.15, 0.15, 0.5 } end,
        function() return secondary.Background._a end, 0.5)
    Changes("background back to the default", function() pCfg.bgColor = nil end,
        function() return primary.Background._r end, 0.15)
    Changes("text size", function() pCfg.textSize = 18 end, function() return primary.TextValue._fontSize end, 18)
    Changes("text size, secondary", function() sCfg.textSize = 9 end, function() return secondary.TextValue._fontSize end, 9)
    Changes("text color", function() pCfg.textCustomColor = { 0.1, 0.2, 0.3, 0.4 } end,
        function() return primary.TextValue._a end, 0.4)
    Changes("text color edited in place", function() pCfg.textCustomColor[3] = 0.9 end,
        function() return primary.TextValue._b end, 0.9)
    Changes("text color, green alone", function() pCfg.textCustomColor[2] = 0.8 end,
        function() return primary.TextValue._g end, 0.8)
    Changes("text color, red alone", function() pCfg.textCustomColor[1] = 0.7 end,
        function() return primary.TextValue._r end, 0.7)
    Changes("text alpha alone", function() pCfg.textCustomColor[4] = 0.35 end,
        function() return primary.TextValue._a end, 0.35)
    Changes("text alpha alone, secondary", function()
        sCfg.textCustomColor = { 1, 1, 1, 1 }
        UpdateBoth()
        sCfg.textCustomColor[4] = 0.25
    end, function() return secondary.TextValue._a end, 0.25)
    Changes("class text color", function() pCfg.textUseClassColor, sCfg.textUseClassColor = true, true end,
        function() return secondary.TextValue._g end, 0.96)
    Changes("a class color another addon changes", function() RAID_CLASS_COLORS.ROGUE.g = 0.5 end,
        function() return primary.TextValue._g end, 0.5)
    Changes("text color per spec", function()
        sCfg.textPerSpec, sCfg.textUseClassColor = true, false
        sCfg.textSpecOverrides = { [260] = { textSize = 9, textCustomColor = { 0, 1, 0, 1 }, showText = true } }
    end, function() return secondary.TextValue._r end, 0)
    Changes("text alignment", function() pCfg.textAlign = "LEFT" end, function() return primary.TextValue._align end, "LEFT")
    Changes("general font", function() profile.general.font = "Even later" end,
        function() return secondary.TextValue._font end, "Fonts\\Later.ttf")
    Changes("font outline", function() profile.general.fontOutline = "THICKOUTLINE" end,
        function() return primary.TextValue._fontFlags end, "THICKOUTLINE")
    Changes("bar texture", function() sCfg.texture = "Half/Half" end,
        function() return secondary.StatusBar._texture end, "Interface\\Textures\\Half.tga")
    Changes("texture that registers late", function()
        sCfg.texture = "From a pack"
        UpdateBoth()
        LSM:Register("statusbar", "From a pack", "Interface\\Textures\\Pack.tga")
    end, function() return secondary.StatusBar._texture end, "Interface\\Textures\\Pack.tga")
    Changes("global media override", function() LSM:SetGlobal("statusbar", "Bar") end,
        function() return secondary.StatusBar._texture end, "Interface\\Textures\\Bar.tga")
    LSM:SetGlobal("statusbar", nil)
    Changes("divider color", function() sCfg.tickColor = { 1, 0, 1, 1 } end, function() return secondary.ticks[4]._b end, 1)
    Changes("divider alpha alone", function() sCfg.tickColor[4] = 0.5 end, function() return secondary.ticks[4]._a end, 0.5)
    Changes("ui scale", function() pixel = 0.8 end, function() return primary.TextValue._fontSize end, 23 * 0.8)
    pixel = 1
    LSM:Register("statusbar", "Plain", "Interface\\Buttons\\WHITE8X8")
    Changes("satin style over a plain texture", function() pCfg.texture = "Plain" end,
        function() return primary.StatusBar._texture end, Helpers.AssetPath .. "appearance\\Satin.tga")
    Changes("satin style off", function() profile.general.visualStyle = "Classic" end,
        function() return primary.StatusBar._texture end, "Interface\\Buttons\\WHITE8X8")
    profile.general.visualStyle = nil

    -- A rebuilt bar: the global frame stays, its children are new and have to be dressed from nothing.
    LoadResourceBars("ROGUE", 260)
    profile.powerBar.textUseClassColor = true
    profile.powerBar.textAlign = "RIGHT"
    UpdateBoth()
    local frame = core.powerBar
    core.powerBar = nil
    CountUpdate()
    eq(core.powerBar, frame, "the global frame is reused")
    eq(frame.TextValue._align, "RIGHT", "a rebuilt bar places its text")
    eq(frame.TextValue._g, 0.5, "a rebuilt bar colors its text")
    eq(frame.TextValue._font, "Fonts\\Later.ttf", "a rebuilt bar sets its font")
    eq(frame.StatusBar._texture, "Interface\\Textures\\Bar.tga", "a rebuilt bar sets its texture")
    eq(frame.Background._r, 0.15, "a rebuilt bar paints its background")
    AssertQuiet("after a rebuild")

    -- The bar trusts what the font helper knows about the font string, not what it asked for the last time.
    LoadResourceBars("ROGUE", 260)
    profile.general.font, profile.general.fontOutline = "Quazii", "OUTLINE"
    UpdateBoth()
    pCfg = profile.powerBar
    local fontString = core.powerBar.TextValue
    local function Refreshed(what, path, size, setFontCalls)
        CountUpdate()
        eq(fontString._font, path, what .. ": font")
        eq(fontString._fontSize, size, what .. ": font size")
        eq(Calls("SetFont"), setFontCalls, what .. ": SetFont calls")
        eq(fontString._shadowX, 0, what .. ": shadow")
    end
    Refreshed("warm", "Fonts\\Quazii.ttf", 12, 0)

    pCfg.textSize, failSetFont = 17, 1
    Refreshed("a SetFont that fails", "Fonts\\Quazii.ttf", 12, 1)
    eq(failSetFont, 0, "the failure must have been used up")
    Refreshed("the next refresh tries again", "Fonts\\Quazii.ttf", 17, 1)
    AssertQuiet("once the font took")

    fontString._font, fontString._fontSize = "Fonts\\Other.ttf", 30
    Helpers.InvalidateFontCache(fontString)
    Refreshed("a font string another caller changed and invalidated", "Fonts\\Quazii.ttf", 17, 1)
    AssertQuiet("after an invalidated font string")
    fontString._font, fontString._r = "Fonts\\Other.ttf", 0.1 -- a font object brings its own color
    Refreshed("a font changed behind everybody's back", "Fonts\\Quazii.ttf", 17, 1)
    eq(fontString._r, 1, "a font changed behind everybody's back: text color")
    AssertQuiet("after a font changed behind everybody's back")
    Helpers.InvalidateFontCache()
    CountUpdate()
    eq(Calls("SetFont"), 3, "an emptied font cache sets all fonts again: both values and the soul shard decimal")
    AssertQuiet("after an emptied font cache")

    -- Another caller gives the string a font of its own and the same one back: the style on top has to come back too.
    Helpers.ApplyFontWithFallback(fontString, "Quazii", 30, "")
    Helpers.ApplyFontWithFallback(fontString, "Fonts\\Quazii.ttf", 17, "OUTLINE")
    fontString:SetShadowOffset(2, -2)
    CountUpdate()
    eq(fontString._shadowX, 0, "a font set by another caller loses its shadow")
    AssertQuiet("after another caller's font")

    LSM:Register("font", "Global", "Fonts\\Global.ttf")
    profile.general.font = "Fonts\\Direct.ttf"
    Refreshed("a direct font path", "Fonts\\Direct.ttf", 17, 3)
    LSM:SetGlobal("font", "Global")
    pCfg.textSize = 19
    Refreshed("a global override and a new size", "Fonts\\Global.ttf", 19, 3)
    LSM:SetGlobal("font", nil)
    Refreshed("the override lifted", "Fonts\\Direct.ttf", 19, 3)
    AssertQuiet("after an override came and went")
    eq(BytesOf(200, UpdateBoth), 0, "checking the font must not allocate")
    profile.general.font, profile.general.fontOutline = "Even later", "THICKOUTLINE"

    -- A font string that already wears the right font still has its template shadow.
    NewFontString = function(text) Helpers.ApplyFontWithFallback(text, "Fonts\\Later.ttf", 12, "THICKOUTLINE") end
    LoadResourceBars("ROGUE", 260)
    UpdateBoth()
    NewFontString = nil
    eq(core.powerBar.TextValue._font, "Fonts\\Later.ttf", "the font it came with is the right one")
    eq(core.powerBar.TextValue._shadowX, 0, "a font string that came with the font loses its shadow, primary")
    eq(core.secondaryPowerBar.TextValue._shadowY, 0, "a font string that came with the font loses its shadow, secondary")
    AssertQuiet("after a font string that came with the font")

    -- A widget call can set off another refresh before it returns. Neither may paint with the other's color.
    LoadResourceBars("ROGUE", 260)
    profile.powerColors.energy, profile.powerColors.comboPoints = { 1, 0, 0, 1 }, { 0, 1, 0, 0.5 }
    profile.secondaryPowerBar.colorMode = "power"
    UpdateBoth()
    local red, green = core.powerBar.StatusBar, core.secondaryPowerBar.StatusBar
    local nested = 0
    green.SetValue = function()
        nested = nested + 1
        core:UpdatePowerBarValue(true)
    end
    red._colors, green._colors = {}, {}
    core:UpdateSecondaryPowerBarValue(true)
    core:UpdateSecondaryPowerBar()
    assert(nested >= 2, "the secondary bar must have set off the primary one")
    assert(#green._colors >= 3, "the secondary bar paints before and after its value")
    for i, color in ipairs(green._colors) do eq(color, "0 1 0 0.5", "secondary color " .. i) end
    for i, color in ipairs(red._colors) do eq(color, "1 0 0 1", "primary color " .. i) end
    red._colors, green._colors = nil, nil
    eq(BytesOf(200, function() core:UpdateSecondaryPowerBarValue() end), 0, "a refresh inside a refresh must not allocate")
    green.SetValue = noop

    -- A class that turns secret between the resource and the text: the text keeps the color it has.
    LoadResourceBars("ROGUE", 260)
    profile.powerBar.textUseClassColor = true
    local readableClass, secretClass, secretNow = UnitClass, SecretSentinel.MakeSecretSentinel(), false
    UnitClass = function()
        if secretNow then return secretClass, secretClass end
        return readableClass()
    end
    core:GetPowerBar().StatusBar.SetValue = function() secretNow = true end
    ResetCalls()
    core:UpdatePowerBar()
    eq(Calls("SetTextColor"), 0, "a secret class must leave the text color alone")
    core.powerBar.StatusBar.SetValue, secretNow = noop, false
    core:UpdatePowerBar()
    eq(core.powerBar.TextValue._g, 0.5, "and is asked for again, not remembered")
    UnitClass = readableClass

    -- Vertical bars and runes, whose dividers sit at whole fragments.
    LoadResourceBars("DEATHKNIGHT", 250)
    UpdateBoth()
    secondary = core.secondaryPowerBar
    eq(#secondary.FragmentedPowerBars, 6, "six runes")
    for i = 1, 5 do near(secondary.ticks[i]._x, math.floor(i * (200 / 6)), "rune divider " .. i) end
    for i = 1, 6 do eq(secondary.FragmentedPowerBars[i]._texture, "Interface\\Textures\\Bar.tga", "rune texture " .. i) end
    AssertQuiet("runes")
    eq(BytesOf(200, function() core:UpdateSecondaryPowerBarValue() end), 0, "a rune event must not allocate")

    -- The ready runes come first, also when drawing one of them sets off another refresh.
    local runeCooldown = GetRuneCooldown
    GetRuneCooldown = function(i) return 95 + i, 10, i > 2 end
    local function AssertRunes(what)
        for pos, rune in ipairs({ 3, 4, 5, 6, 1, 2 }) do
            local frame = secondary.FragmentedPowerBars[rune]
            near(frame._x, (pos - 1) * (200 / 6), what .. ": place of rune " .. rune)
            eq(frame._r, rune > 2 and 1 or 0.5, what .. ": color of rune " .. rune)
        end
    end
    profile.secondaryPowerBar.colorMode, profile.secondaryPowerBar.customColor = "custom", { 1, 1, 1, 1 }
    core:UpdateSecondaryPowerBarValue()
    AssertRunes("two runes on cooldown")
    for rune = 1, 6 do
        local frame, depth = secondary.FragmentedPowerBars[rune], 0
        frame.SetValue = function()
            depth = depth + 1
            if depth == 1 then core:UpdateSecondaryPowerBarValue() end
        end
        core:UpdateSecondaryPowerBarValue()
        eq(depth, 2, "rune " .. rune .. " must have been drawn inside its own refresh")
        AssertRunes("a refresh from rune " .. rune)
        frame.SetValue = noop
    end
    -- However many refreshes are inside each other, each gives back what it sorted with.
    local third, depth = secondary.FragmentedPowerBars[3], 0
    local function Refresh() core:UpdateSecondaryPowerBarValue() end
    for deepest = 2, 4 do
        local reached = 0
        third.SetValue = function()
            depth = depth + 1
            reached = math.max(reached, depth)
            if depth < deepest then core:UpdateSecondaryPowerBarValue() end
            depth = depth - 1
        end
        local bytes = BytesOf(200, Refresh)
        -- The collector of Lua 5.1 shortens the call stack, which grows back once when calls go this deep, however many there are.
        if deepest > 2 then bytes = BytesOf(400, Refresh) - bytes end
        eq(bytes, 0, deepest .. " rune refreshes inside each other must not allocate")
        eq(reached, deepest, "rune refreshes inside each other")
        AssertRunes(deepest .. " refreshes inside each other")
    end
    -- One that fails halfway takes nothing from the next.
    third.SetValue = function() error("drawing failed") end
    assert(not pcall(core.UpdateSecondaryPowerBarValue, core), "the refresh must fail here")
    third.SetValue = noop
    core:UpdateSecondaryPowerBarValue()
    AssertRunes("after a refresh that failed")

    -- One that another overtakes stops: the newer one knew newer cooldowns, and everything stays the way it drew it.
    do
        local cfg, runes, width, started = profile.secondaryPowerBar, secondary.FragmentedPowerBars, secondary._w, {}
        for i = 1, 6 do runes[i].SetValue = nil end
        GetRuneCooldown = function(i) return started[i] or 0, 10, not started[i] end
        local function Cool(a, b, c, d, e, f)
            started[1], started[2], started[3], started[4], started[5], started[6] = a, b, c, d, e, f
        end
        local function AssertDrawn(what, ready, order)
            for pos, rune in ipairs(order) do
                local frame, piece = runes[rune], secondary._w / 6
                near(frame._x, (pos - 1) * piece, what .. ": place of rune " .. rune)
                near(frame._w, piece, what .. ": width of rune " .. rune)
                near(frame._value, pos <= ready and 1 or (100 - started[rune]) / 10, what .. ": filling of rune " .. rune)
                eq(frame._r, pos <= ready and 1 or 0.5, what .. ": color of rune " .. rune)
                eq(frame._min, 0, what .. ": empty rune " .. rune)
                eq(frame._max, 1, what .. ": full rune " .. rune)
                assert(frame:IsShown(), what .. ": rune " .. rune .. " must show")
                if pos < 6 then near(secondary.ticks[pos]._x, math.floor(pos * piece), what .. ": divider " .. pos) end
            end
            eq(secondary.StatusBar._value, ready, what .. ": ready runes on the bar")
            eq(secondary.TextValue._first, ready, what .. ": ready runes in the text")
            eq(secondary.TextValue._second, 6, what .. ": all runes in the text")
        end

        -- Rune 3 is being filled when rune 1 comes back.
        Cool(96, 97)
        core:UpdateSecondaryPowerBarValue()
        AssertDrawn("before rune 1 is back", 4, { 3, 4, 5, 6, 1, 2 })
        runes[3].SetValue = function(self, value)
            self._value = value
            if started[1] then
                Cool(nil, 97)
                core:UpdateSecondaryPowerBarValue()
            end
        end
        core:UpdateSecondaryPowerBarValue()
        runes[3].SetValue = nil
        AssertDrawn("rune 1 comes back while rune 3 is filled", 5, { 1, 3, 4, 5, 6, 2 })

        -- The same from every widget call of a refresh, for a rune that comes back and for one that is spent.
        local function Overtake(what, widget, method, newWidth)
            local call = Methods[method] or noop
            for change = 1, 2 do
                local left = 1
                secondary._w = width
                Cool(96, 97)
                core:UpdateSecondaryPowerBarValue()
                cfg.texture = cfg.texture == "Bar" and "Half/Half" or "Bar"
                widget[method] = function(...)
                    call(...)
                    if left == 0 then return end
                    left = 0
                    secondary._w = newWidth
                    if change == 1 then Cool(nil, 97) else Cool(96, 97, 98) end
                    core:UpdateSecondaryPowerBarValue()
                end
                core:UpdateSecondaryPowerBarValue()
                widget[method] = nil
                eq(left, 0, what .. "." .. method .. " must have been called")
                if change == 1 then
                    AssertDrawn(what .. "." .. method .. ", a rune is back", 5, { 1, 3, 4, 5, 6, 2 })
                else
                    AssertDrawn(what .. "." .. method .. ", a rune is spent", 3, { 4, 5, 6, 1, 2, 3 })
                end
            end
        end
        for _, newWidth in ipairs({ width, 300 }) do
            for _, method in ipairs({ "SetStatusBarTexture", "ClearAllPoints", "SetSize", "SetPoint", "SetMinMaxValues", "SetValue",
                "SetStatusBarColor", "Show" }) do
                for i = 1, 6 do Overtake("rune " .. i, runes[i], method, newWidth) end
            end
            for _, method in ipairs({ "SetAlpha", "SetMinMaxValues", "SetValue", "SetStatusBarColor" }) do
                Overtake("the bar", secondary.StatusBar, method, newWidth)
            end
            for _, method in ipairs({ "ClearAllPoints", "SetPoint", "SetSize", "Show" }) do
                for i = 1, 5 do Overtake("divider " .. i, secondary.ticks[i], method, newWidth) end
            end
            runes[7], runes[8] = Widget(), Widget() -- more than there are runes: both get hidden
            for i = 7, 8 do Overtake("fragment " .. i, runes[i], "Hide", newWidth) end
            runes[7], runes[8] = nil, nil
        end

        -- Whatever the dividers go by can be different in the newer refresh, and stays the way that one drew it.
        local black, pink, teal = { 0, 0, 0, 1 }, { 1, 0, 1, 0.5 }, { 0, 0.5, 0.75, 0.25 }
        local extra = secondary:CreateTexture() -- one more than runes have
        secondary.ticks[6] = extra
        for _, orientation in ipairs({ "HORIZONTAL", "VERTICAL" }) do
            cfg.orientation, inCombat = orientation, false
            UpdateBoth()
            inCombat = true
            local vertical = orientation == "VERTICAL"
            local along, across = vertical and "_h" or "_w", vertical and "_w" or "_h"
            local function AssertDividers(what)
                what = orientation .. ", " .. what
                eq(extra:IsShown(), false, what .. ": divider 6 shows")
                for i = 1, 5 do
                    local tick, name = secondary.ticks[i], what .. ": divider " .. i
                    eq(tick:IsShown(), cfg.showTicks, name .. " shows")
                    if cfg.showTicks then
                        eq(tick._point, vertical and "BOTTOM" or "LEFT", name .. ", edge")
                        near(vertical and tick._y or tick._x, math.floor(i * secondary[along] / 6 - cfg.tickThickness / 2 + 0.5), name)
                        near(vertical and tick._x or tick._y, 0, name .. ", to the side")
                        near(tick[along], cfg.tickThickness, name .. ", thickness")
                        near(tick[across], secondary[across], name .. ", length")
                        for c, key in ipairs({ "_r", "_g", "_b", "_a" }) do eq(tick[key], cfg.tickColor[c], name .. ", color " .. c) end
                    end
                end
            end
            local function OvertakeDivider(i, method, what, older, newer)
                local tick, call, overtaken = secondary.ticks[i], Methods[method], false
                secondary[along], secondary[across] = 200, 8
                cfg.showTicks, cfg.tickThickness, cfg.tickColor = true, 1, pink
                core:UpdateSecondaryPowerBarValue()
                cfg.tickColor = black -- so that the older one paints them all
                older()
                tick[method] = function(...)
                    call(...)
                    if overtaken then return end
                    overtaken = true
                    newer()
                    core:UpdateSecondaryPowerBarValue()
                end
                core:UpdateSecondaryPowerBarValue()
                tick[method] = nil
                what = what .. " from divider " .. i .. "." .. method
                assert(overtaken, what .. " must have been called")
                AssertDividers(what)
            end
            local function Longer() secondary[along] = 300 end
            for what, newer in pairs({
                ["the same bar"] = noop,
                ["a longer bar"] = Longer,
                ["a thicker bar"] = function() secondary[across] = 20 end,
                ["thicker dividers"] = function() cfg.tickThickness = 3 end,
                ["another color"] = function() cfg.tickColor = teal end,
                ["no dividers"] = function() cfg.showTicks = false end,
            }) do
                for _, method in ipairs({ "SetColorTexture", "ClearAllPoints", "SetPoint", "SetSize", "Show" }) do
                    for i = 1, 5 do OvertakeDivider(i, method, what, noop, newer) end
                end
                OvertakeDivider(6, "Hide", what, noop, newer)
            end
            for i = 1, 6 do
                OvertakeDivider(i, "Hide", "dividers again", function() cfg.showTicks = false end, function() cfg.showTicks = true end)
            end

            OvertakeDivider(1, "ClearAllPoints", "a longer bar", noop, Longer)
            eq(vertical and secondary.ticks[1]._y or secondary.ticks[1]._x, 50, "the first divider of a bar that is 300 long")

            for _, method in ipairs({ "SetColorTexture", "ClearAllPoints", "SetPoint", "SetSize", "Show", "Hide" }) do
                local tick, call, overtaken = secondary.ticks[method == "Hide" and 6 or 3], Methods[method], false
                tick[method] = function(...)
                    call(...)
                    if overtaken then return end
                    overtaken = true
                    secondary[along] = 300
                    core:UpdateSecondaryPowerBarValue()
                end
                local what = "a longer bar every time from " .. method
                eq(BytesOf(200, function()
                    overtaken, secondary[along] = false, 200
                    cfg.tickColor = cfg.tickColor == black and pink or black
                    core:UpdateSecondaryPowerBarValue()
                end, true), 0, what .. " must not allocate")
                tick[method] = nil
                assert(overtaken, what .. " must have been called")
                AssertDividers(what)
            end
        end
        secondary.ticks[6] = nil
        cfg.orientation, cfg.tickThickness, cfg.tickColor, inCombat = "HORIZONTAL", nil, nil, false
        UpdateBoth()
        inCombat = true

        -- Up to six inside each other, each after one more rune is back. Wherever they stop, they give back what they sorted with.
        secondary._w, cfg.texture = width, "Bar"
        local function Refreshes(level)
            for i = 1, 6 do started[i] = i <= 7 - level and 91 + i or nil end
            core:UpdateSecondaryPowerBarValue()
        end
        for _, method in ipairs({ "ClearAllPoints", "SetSize", "SetPoint", "SetMinMaxValues", "SetValue", "SetStatusBarColor", "Show" }) do
            local call = Methods[method]
            for deepest = 1, 6 do
                local what, level, order = deepest .. " refreshes that overtake each other in " .. method, 1, {}
                runes[3][method] = function(...)
                    call(...)
                    if level == deepest then return end
                    level = level + 1
                    Refreshes(level)
                end
                local function Refresh()
                    level = 1
                    Refreshes(1)
                end
                eq(BytesOf(200, Refresh, true), 0, what .. " must not allocate")
                eq(level, deepest, what)
                for rune = 8 - deepest, 6 do order[#order + 1] = rune end
                for rune = 1, 7 - deepest do order[#order + 1] = rune end
                AssertDrawn(what, deepest - 1, order)
            end
            runes[3][method] = nil
        end

        -- A bar that has drawn runes writes the count of whatever comes after them.
        local power, powerMax = UnitPower, UnitPowerMax
        UnitPower, UnitPowerMax = function() return 3 end, function() return 5 end
        playerClass = "EVOKER"
        UpdateBoth()
        eq(secondary.TextValue._first, 3, "essence in the text of a bar that had runes")
        eq(secondary.TextValue._second, 5, "all essence in the text of a bar that had runes")
        eq(secondary.StatusBar._value, 3, "essence on a bar that had runes")
        playerClass, UnitPower, UnitPowerMax = "DEATHKNIGHT", power, powerMax
    end
    GetRuneCooldown = runeCooldown
    profile.secondaryPowerBar.texture = "Half/Half"
    UpdateBoth()
    for i = 1, 6 do eq(secondary.FragmentedPowerBars[i]._texture, "Interface\\Textures\\Half.tga", "rune texture change " .. i) end
    profile.secondaryPowerBar.orientation = "VERTICAL"
    inCombat = false
    UpdateBoth()
    inCombat = true
    eq(secondary:GetHeight(), 200, "a vertical bar stands")
    UpdateBoth()
    for i = 1, 5 do
        eq(secondary.ticks[i]._point, "BOTTOM", "a vertical divider hangs from the bottom")
        near(secondary.ticks[i]._y, math.floor(i * (200 / 6)), "vertical rune divider " .. i)
    end

    -- What a widget wears is only remembered once it really wears it. A widget call that sets off another refresh, or fails, must
    -- not leave behind a memory of something else: the style asked for next would then never come.
    LoadResourceBars("DEATHKNIGHT", 250)
    do
        local pCfg, sCfg = profile.powerBar, profile.secondaryPowerBar
        UpdateBoth()
        local primary, secondary = core.powerBar, core.secondaryPowerBar
        local runes = secondary.FragmentedPowerBars

        -- The next call of the method does its work and then what it is given, once.
        local function During(widget, method, doThis)
            local call, done = Methods[method] or noop, false
            widget[method] = function(...)
                local result = call(...)
                if not done then
                    done = true
                    doThis()
                end
                return result
            end
            return function(what)
                widget[method] = nil
                assert(done, what .. " must have been called")
            end
        end

        -- Three styles: the one it has, the one a refresh is about to give it, and the one the refresh in between gives it.
        -- With `settles` the refresh after that may still do something: the font helper has to set its font once more.
        local function AssertStyle(what, widget, methods, set, look, before, older, newer, settles)
            for _, method in ipairs(methods) do
                local function Overtake(between)
                    set(before)
                    UpdateBoth()
                    eq(look(), before, what .. " to begin with")
                    set(older)
                    local finish = During(widget, method, function()
                        set(between)
                        UpdateBoth()
                    end)
                    UpdateBoth()
                    finish(what .. " " .. method)
                    eq(look(), between, what .. ", overtaken in " .. method)
                end
                -- The one in between can also want what was there before, or the same as the older one.
                for _, between in ipairs({ newer, before, older }) do
                    if not settles then
                        Overtake(between)
                        AssertQuiet(what .. ", overtaken in " .. method)
                    end
                    for _, wanted in ipairs({ older, between, before }) do
                        Overtake(between)
                        set(wanted)
                        for refresh = 1, 25 do
                            UpdateBoth()
                            eq(look(), wanted, what .. ", overtaken in " .. method .. ", refresh " .. refresh .. " after that")
                        end
                        AssertQuiet(what .. ", overtaken in " .. method .. ", 25 refreshes later")
                    end
                end
                set(before)
                UpdateBoth()
                set(older)
                local finish = During(widget, method, function() error("the widget call failed", 0) end)
                pcall(UpdateBoth)
                finish(what .. " " .. method)
                set(before)
                UpdateBoth()
                eq(look(), before, what .. ", after " .. method .. " failed")
            end
            set(before)
            UpdateBoth()
        end

        local function ColorOf(widget) return function() return table.concat({ widget._r, widget._g, widget._b, widget._a }, " ") end end
        local colors = { ["1 0 1 0.5"] = { 1, 0, 1, 0.5 }, ["0 0 0 1"] = { 0, 0, 0, 1 }, ["0 0.5 0.75 0.25"] = { 0, 0.5, 0.75, 0.25 } }
        local pink, black, teal = "1 0 1 0.5", "0 0 0 1", "0 0.5 0.75 0.25"

        for i = 1, 5 do
            AssertStyle("the color of divider " .. i, secondary.ticks[i], { "SetColorTexture" },
                function(color) sCfg.tickColor = colors[color] end, ColorOf(secondary.ticks[i]), pink, black, teal)
        end
        for bar, cfg in pairs({ [primary] = pCfg, [secondary] = sCfg }) do
            AssertStyle("the background", bar.Background, { "SetColorTexture" },
                function(color) cfg.bgColor = colors[color] end, ColorOf(bar.Background), pink, black, teal)
            cfg.bgColor = nil
        end
        sCfg.tickColor = nil

        -- All runes wear the texture of the newest refresh, whichever rune it came from.
        local paths = { Bar = "Interface\\Textures\\Bar.tga", ["Half/Half"] = "Interface\\Textures\\Half.tga",
            ["From a pack"] = "Interface\\Textures\\Pack.tga" }
        local textureNames = {}
        for name, path in pairs(paths) do textureNames[path] = name end
        local function TextureOfAll()
            local first = textureNames[runes[1]._texture]
            for i = 1, 6 do
                local path = runes[i]._texture
                local name = textureNames[path]
                assert(name, "rune " .. i .. " wears none of the textures it can have been given: " .. tostring(path))
                eq(name, first, "rune " .. i .. " must wear the same texture as rune 1")
            end
            return first
        end
        local function SetTexture(name) sCfg.texture = name end
        for i = 1, 6 do
            AssertStyle("the texture of rune " .. i, runes[i], { "SetStatusBarTexture" }, SetTexture, TextureOfAll,
                "Bar", "Half/Half", "From a pack")
        end
        AssertStyle("the texture of the primary bar", primary.StatusBar, { "SetStatusBarTexture" },
            function(name) pCfg.texture = name end, function()
                for name, path in pairs(paths) do if primary.StatusBar._texture == path then return name end end
            end, "Bar", "Half/Half", "From a pack")

        for what, text in pairs({ primary = primary.TextValue, secondary = secondary.TextValue, decimal = secondary.SoulShardDecimal }) do
            local cfg = text == primary.TextValue and pCfg or sCfg
            AssertStyle("the text color, " .. what, text, { "SetTextColor" },
                function(color) cfg.textCustomColor = colors[color] end, ColorOf(text), pink, black, teal)
            cfg.textCustomColor = nil
            local function SetTextSize(size) cfg.textSize = size end
            local function FontSize() return text._fontSize end
            AssertStyle("the font, " .. what, text, { "SetFont" }, SetTextSize, FontSize, 12, 18, 24, true)
            AssertStyle("the font, " .. what, text, { "SetShadowOffset" }, SetTextSize, FontSize, 12, 18, 24)
            if text ~= secondary.SoulShardDecimal then
                local places = { ["LEFT 3 LEFT"] = { "LEFT", 3 }, ["RIGHT -4 RIGHT"] = { "RIGHT", -4 }, ["CENTER 5 CENTER"] = { "CENTER", 5 } }
                AssertStyle("the place of the text, " .. what, text, { "ClearAllPoints", "SetPoint", "SetJustifyH" },
                    function(place) cfg.textAlign, cfg.textX = places[place][1], places[place][2] end,
                    function() return table.concat({ text._point or "nowhere", text._x or "", text._align }, " ") end,
                    "LEFT 3 LEFT", "RIGHT -4 RIGHT", "CENTER 5 CENTER")
                cfg.textAlign, cfg.textX = nil, nil
            end
        end

        -- The newer font has its shadow taken off already.
        pCfg.textSize = 18
        ResetCalls()
        local finishFont = During(primary.TextValue, "SetFont", function()
            pCfg.textSize = 24
            UpdateBoth()
        end)
        UpdateBoth()
        finishFont("the primary text SetFont")
        eq(Calls("SetShadowOffset"), 1, "an overtaken refresh must not go on to the shadow")
        pCfg.textSize = 12

        -- A SetFont that fails halfway can leave the old font behind without what was on top of it.
        for what, text in pairs({ primary = primary.TextValue, secondary = secondary.TextValue, decimal = secondary.SoulShardDecimal }) do
            pCfg.textSize, sCfg.textSize = 12, 12
            UpdateBoth()
            pCfg.textSize, sCfg.textSize = 18, 18
            local finishHalfway = During(text, "SetFont", function()
                text._fontSize, text._shadowX, text._shadowY = 12, 1, -1
                error("the widget call failed", 0)
            end)
            pcall(UpdateBoth)
            finishHalfway(what .. " SetFont")
            pCfg.textSize, sCfg.textSize = 12, 12
            UpdateBoth()
            eq(text._fontSize, 12, what .. ": the old font is wanted again")
            eq(text._shadowX, 0, what .. ": a SetFont that failed halfway, shadow to the side")
            eq(text._shadowY, 0, what .. ": a SetFont that failed halfway, shadow below")
        end

        -- Where the client has font families, the font helper puts back the color and alignment the text had before the font. By then
        -- those can be the ones before a refresh in between.
        do
            local setFontObject, getFontObject = rawget(Methods, "SetFontObject"), rawget(Methods, "GetFontObject")
            CreateFontFamily = function(_, members) return { file = members[1].file, height = members[1].height, flags = members[1].flags } end
            function Methods:SetFontObject(family)
                self._family, self._font, self._fontSize, self._fontFlags = family, family.file, family.height, family.flags
                self._r, self._g, self._b, self._a, self._align = 1, 1, 1, 1, "CENTER"
            end
            function Methods:GetFontObject() return self._family end
            function Methods:GetTextColor() return self._r, self._g, self._b, self._a end
            function Methods:GetJustifyH() return self._align end
            UpdateBoth()
            for text, cfg in pairs({ [primary.TextValue] = pCfg, [secondary.TextValue] = sCfg }) do
                local what = cfg == pCfg and "the primary text" or "the secondary text"
                local styles = {
                    ["12 1 0 1 0.5 LEFT"] = { 12, pink, "LEFT" }, ["18 0 0 0 1 RIGHT"] = { 18, black, "RIGHT" },
                    ["24 0 0.5 0.75 0.25 CENTER"] = { 24, teal, "CENTER" },
                }
                local function SetStyle(style)
                    cfg.textSize, cfg.textCustomColor, cfg.textAlign = styles[style][1], colors[styles[style][2]], styles[style][3]
                end
                local color = ColorOf(text)
                local function Look() return text._fontSize .. " " .. color() .. " " .. text._align end
                AssertStyle(what .. " in a font family", text, { "SetFontObject", "SetJustifyH", "SetTextColor", "SetShadowOffset" },
                    SetStyle, Look, "12 1 0 1 0.5 LEFT", "18 0 0 0 1 RIGHT", "24 0 0.5 0.75 0.25 CENTER", true)
                cfg.textSize, cfg.textCustomColor, cfg.textAlign = 12, nil, nil
            end
            CreateFontFamily = nil
            Methods.SetFontObject, Methods.GetFontObject, Methods.GetTextColor, Methods.GetJustifyH = setFontObject, getFontObject, nil, nil
            UpdateBoth()
        end

        -- A refresh that is overtaken every time makes no garbage.
        local function AssertNoGarbage(what, widget, method, set, older, newer)
            local call, overtaken = Methods[method], false
            set(newer)
            core:UpdateSecondaryPowerBar()
            widget[method] = function(...)
                call(...)
                if overtaken then return end
                overtaken = true
                set(newer)
                core:UpdateSecondaryPowerBar()
            end
            eq(BytesOf(200, function()
                overtaken = false
                set(older)
                core:UpdateSecondaryPowerBar()
            end, true), 0, what .. " overtaken every time must not allocate")
            widget[method] = nil
            assert(overtaken, what .. " must have been overtaken")
        end
        AssertNoGarbage("a divider color", secondary.ticks[1], "SetColorTexture",
            function(color) sCfg.tickColor = colors[color] end, black, teal)
        AssertNoGarbage("a rune texture", runes[1], "SetStatusBarTexture", SetTexture, "Half/Half", "From a pack")
        AssertNoGarbage("a text color", secondary.TextValue, "SetTextColor",
            function(color) sCfg.textCustomColor = colors[color] end, black, teal)
        AssertNoGarbage("a text alignment", secondary.TextValue, "SetJustifyH", function(align) sCfg.textAlign = align end, "LEFT", "RIGHT")
        sCfg.tickColor, sCfg.texture, sCfg.textCustomColor, sCfg.textAlign = nil, "Bar", nil, nil
        UpdateBoth()

        -- An overtaken refresh asks for no more cooldowns, and leaves the widgets it has not come to alone.
        local getRuneCooldown, asked = GetRuneCooldown, 0
        GetRuneCooldown = function(...)
            asked = asked + 1
            return getRuneCooldown(...)
        end
        local function Refresh() core:UpdateSecondaryPowerBarValue() end
        Refresh()
        local once = asked
        sCfg.texture, asked = "Half/Half", 0
        local finish = During(runes[6], "SetStatusBarTexture", Refresh)
        Refresh()
        finish("rune 6 SetStatusBarTexture")
        eq(asked, once + once - 6, "an overtaken refresh must not go on to the cooldowns")
        GetRuneCooldown = getRuneCooldown

        local function AssertHiddenOnce(what, pool, first)
            local last, hides = Widget(), 0
            pool[first], pool[first + 1] = Widget(), last
            last.Hide = function(self)
                hides = hides + 1
                self._shown = false
            end
            local finishHide = During(pool[first], "Hide", Refresh)
            Refresh()
            finishHide(what .. " Hide")
            eq(hides, 1, "an overtaken refresh must not go on to hide " .. what)
            eq(last:IsShown(), false, what .. " must be hidden all the same")
            pool[first], pool[first + 1] = nil, nil
        end
        AssertHiddenOnce("dividers there are too many of", secondary.ticks, 6)
        AssertHiddenOnce("fragments there are too many of", runes, 7)
        local spare, spareHides = Widget(), 0
        spare.Hide = function() spareHides = spareHides + 1 end
        runes[7] = spare
        local finishShow = During(runes[6], "Show", Refresh)
        Refresh()
        finishShow("rune 6 Show")
        eq(spareHides, 1, "a refresh overtaken by the last rune must not go on to the fragments there are too many of")
        runes[7] = nil
        sCfg.texture = "Bar"

        -- A divider made for a refresh that is overtaken while it is made: the bar does not know it, so it may not show.
        local function AssertNewDividers(what, count, set, made, between, x)
            LoadResourceBars(playerClass, specID)
            local cfg = profile.secondaryPowerBar
            cfg.showTicks = false
            UpdateBoth()
            local bar = core.secondaryPowerBar
            eq(#bar.ticks, 0, what .. ": no dividers to begin with")
            local textures, overtaken = {}, false
            bar.CreateTexture = function(self, ...)
                local texture = Methods.CreateTexture(self, ...)
                textures[#textures + 1] = texture
                if #textures == made then
                    overtaken = true
                    between(bar, cfg)
                    set()
                end
                return texture
            end
            cfg.showTicks = true
            set()
            assert(overtaken, what .. " must have been made")
            local function AssertShown(when, shown)
                local known, showing = {}, 0
                for _, tick in ipairs(bar.ticks) do known[tick] = true end
                for i, texture in ipairs(textures) do
                    if texture:IsShown() then
                        showing = showing + 1
                        assert(known[texture], what .. when .. ": texture " .. i .. " shows, and the bar does not know it")
                    end
                end
                eq(showing, shown, what .. when .. ": dividers that show")
                for i = 1, shown do near(bar.ticks[i]._x, x(i), what .. when .. ": divider " .. i) end
            end
            AssertShown("", cfg.showTicks and count or 0)
            cfg.showTicks = true
            set()
            AssertShown(", refreshed", count)
            eq(#bar.ticks, count, what .. ": all dividers known")
            cfg.showTicks = false
            set()
            AssertShown(", dividers off", 0)
            bar.CreateTexture = nil
        end
        local function Longer(bar) bar._w = 300 end
        local function NoDividers(_, cfg) cfg.showTicks = false end
        for made = 1, 5 do
            AssertNewDividers("rune divider " .. made .. " on a bar that gets longer", 5, Refresh, made, Longer, function(i) return i * 50 end)
            AssertNewDividers("rune divider " .. made .. " that is not wanted anymore", 5, Refresh, made, NoDividers,
                function(i) return math.floor(i * (200 / 6)) end)
        end
        -- Other bars do not number their refreshes. There the older one goes on with the divider of the newer one.
        playerClass, specID = "ROGUE", 260
        for made = 1, 4 do
            AssertNewDividers("combo point divider " .. made, 4, UpdateBoth, made, noop, function(i) return i * 40 end)
        end

        -- Rune fragments, indicators, their rulers and charged combo points are made the first time as well. Another refresh can come
        -- at any step of that and make its own: the bar keeps one of each, and the other may not show.
        local createFrame, createTexture, snap, getCharged = CreateFrame, Methods.CreateTexture, core.ApplyPixelSnapping, GetUnitChargedPowerPoints
        local onNew
        CreateFrame = function(kind, ...)
            local frame = createFrame(kind, ...)
            if onNew then onNew(frame, kind) end
            return frame
        end
        Methods.CreateTexture = function(parent)
            local texture = createTexture(parent)
            if onNew and parent == core.secondaryPowerBar.StatusBar then onNew(texture, "Texture") end
            return texture
        end
        core.ApplyPixelSnapping = function(_, texture) texture:ApplyPixelSnapping() end
        GetUnitChargedPowerPoints = function() return { 2, 4, 5 } end

        local function AssertMadeOnce(what, kind, step, made, count, poolName, look)
            what = what .. " " .. made .. ", overtaken in " .. step
            LoadResourceBars(playerClass, specID)
            local bar = core:GetSecondaryPowerBar()
            profile.secondaryPowerBar.indicators = { enabled = true, thickness = 2, perSpec = { [260] = { 1, 2, 4 } } }
            local widgets, finish = {}, nil
            onNew = function(widget, newKind)
                if newKind ~= kind then return end
                widgets[#widgets + 1] = widget
                if #widgets ~= made then return end
                if step == "Create" then
                    core:UpdateSecondaryPowerBar()
                else
                    finish = During(widget, step, function() core:UpdateSecondaryPowerBar() end)
                end
            end
            core:UpdateSecondaryPowerBar()
            if finish then finish(what) end
            for _, when in ipairs({ "", ", refreshed" }) do
                local pool, known = bar[poolName], {}
                eq(#widgets, count + 1, what .. when .. ": one is made twice, once")
                eq(#pool, count, what .. when .. ": known to the bar")
                for i, widget in ipairs(pool) do
                    known[widget] = true
                    assert(widget:IsShown(), what .. when .. ": number " .. i .. " must show")
                    look(bar, widget, i, what .. when .. ": number " .. i)
                end
                for i, widget in ipairs(widgets) do
                    assert(known[widget] or not widget:IsShown(), what .. when .. ": widget " .. i .. " shows, and the bar does not know it")
                end
                core:UpdateSecondaryPowerBar()
            end
            onNew = nil
        end

        playerClass, specID = "DEATHKNIGHT", 250
        for made = 1, 6 do
            for _, step in ipairs({ "Create", "SetStatusBarTexture", "SetOrientation", "SetFrameLevel" }) do
                AssertMadeOnce("rune fragment", "StatusBar", step, made, 6, "FragmentedPowerBars", function(_, fragment, i, what)
                    near(fragment._x, (i - 1) * (200 / 6), what .. ", place")
                    eq(fragment._texture, paths.Bar, what .. ", texture")
                end)
            end
        end
        playerClass, specID = "ROGUE", 260
        for made = 1, 3 do
            for _, step in ipairs({ "Create", "SetStatusBarTexture", "SetStatusBarColor", "EnableMouse" }) do
                AssertMadeOnce("indicator ruler", "StatusBar", step, made, 3, "indicatorRulers", function(_, ruler, i, what)
                    eq(ruler._value, ({ 1, 2, 4 })[i], what .. ", value")
                end)
            end
            for _, step in ipairs({ "Create", "ApplyPixelSnapping" }) do
                AssertMadeOnce("indicator", "Texture", step, made, 3, "indicatorLines", function(bar, indicator, i, what)
                    eq(indicator._relative, bar.indicatorRulers[i]:GetStatusBarTexture(), what .. ", on its ruler")
                    eq(indicator._w, 2, what .. ", thickness")
                end)
            end
            for _, step in ipairs({ "Create", "CreateTexture" }) do
                AssertMadeOnce("charged combo point", "Frame", step, made, 3, "chargedOverlays", function(_, overlay, i, what)
                    eq(overlay._x, (({ 2, 4, 5 })[i] - 1) * 40, what .. ", place")
                end)
            end
        end
        CreateFrame, Methods.CreateTexture = createFrame, createTexture
        core.ApplyPixelSnapping, GetUnitChargedPowerPoints = snap, getCharged
    end

    -- The client can refuse a texture, and says so with false. The widget does not wear it then, and every refresh has to ask again
    -- until it does. A widget that took its texture is left alone.
    do
        local createFrame, refusals = CreateFrame, 0
        CreateFrame = function(kind, ...)
            local frame = createFrame(kind, ...)
            if kind == "StatusBar" then frame._refusals = refusals end
            return frame
        end
        local bar, half = "Interface\\Textures\\Bar.tga", "Interface\\Textures\\Half.tga"
        local names, widgets = { "the primary bar", "the secondary bar" }, nil
        for i = 1, 6 do names[2 + i] = "rune " .. i end
        local function AssertTextures(what, expected)
            local wrong = {}
            for i, name in ipairs(names) do
                if widgets[i]._texture ~= expected then wrong[#wrong + 1] = name .. " in " .. tostring(widgets[i]._texture) end
            end
            eq(table.concat(wrong, ", "), "", what .. ": must wear " .. tostring(expected))
        end
        local function AssertAsked(what, times)
            CountUpdate()
            eq(Calls("SetStatusBarTexture"), times, what .. ": widgets that are asked")
        end
        local function SetTextures(name) profile.powerBar.texture, profile.secondaryPowerBar.texture = name, name end

        for _, says in ipairs({ true, "nothing" }) do
            textureTook = says == true or nil
            local client = "a client that says " .. tostring(says) .. " about a texture that took"

            -- New widgets. The refresh that makes them asks twice: when it makes them, and with all the others.
            for refused = 0, 4 do
                local what = client .. ", first " .. refused .. " textures refused"
                refusals = refused
                LoadResourceBars("DEATHKNIGHT", 250)
                UpdateBoth()
                widgets = { core.powerBar.StatusBar, core.secondaryPowerBar.StatusBar }
                for i = 1, 6 do widgets[2 + i] = core.secondaryPowerBar.FragmentedPowerBars[i] end
                eq(#widgets, 8, what .. ": two bars and six runes")
                AssertTextures(what, refused < 2 and bar or nil)
                for again = 2, refused do
                    AssertAsked(what .. ", refresh " .. again, 8)
                    AssertTextures(what .. ", refresh " .. again, again == refused and bar or nil)
                end
                for _ = 1, 25 do AssertQuiet(what .. ", all taken") end
                AssertTextures(what .. ", 25 refreshes later", bar)
                eq(BytesOf(200, UpdateBoth), 0, what .. ", all taken: must not allocate")
            end

            -- One widget refuses a change. It alone is asked again, for the new texture and for the one from before.
            for i, name in ipairs(names) do
                local what = client .. ", " .. name .. " refuses"
                for _, wanted in ipairs({ "Half/Half", "Bar" }) do
                    SetTextures("Half/Half")
                    widgets[i]._refusals = 1
                    AssertAsked(what, 8)
                    eq(widgets[i]._texture, bar, what .. ": it cannot wear the new texture yet")
                    SetTextures(wanted)
                    AssertAsked(what .. ", then " .. wanted, wanted == "Bar" and 8 or 1)
                    AssertTextures(what .. ", then " .. wanted, wanted == "Bar" and bar or half)
                    AssertQuiet(what .. ", then " .. wanted)
                    SetTextures("Bar")
                    UpdateBoth()
                end
            end

            -- A file that is not there never takes: one try for each widget and refresh, as before there was anything to remember.
            for _, widget in ipairs(widgets) do widget._refusals = math.huge end
            SetTextures("Half/Half")
            for refresh = 1, 3 do AssertAsked(client .. ", nothing takes, refresh " .. refresh, 8) end
            eq(BytesOf(200, UpdateBoth, true), 0, client .. ", nothing takes: must not allocate")
            for _, widget in ipairs(widgets) do widget._refusals = 0 end
            UpdateBoth()
            AssertTextures(client .. ", everything takes again", half)
            AssertQuiet(client .. ", everything takes again")
        end
        CreateFrame, textureTook = createFrame, nil
    end

    -- A resource without a color in the profile has the client's: by name, else by number, else the one of mana.
    local getPowerBarColor, clientColors = GetPowerBarColor, {}
    GetPowerBarColor = function(key) return clientColors[key] end
    LoadResourceBars("ROGUE", 260)
    profile.powerColors, profile.secondaryPowerBar.colorMode = {}, "power"
    local Internal = ns.QUI_ResourceBars_Internal
    local function ColorOf(resource) return table.concat({ Internal.GetResourceColor(resource) }, " ") end
    local function BarColor(bar) return table.concat({ bar._r, bar._g, bar._b, bar._a }, " ") end
    eq(ColorOf(Enum.PowerType.Energy), "", "no color anywhere")
    clientColors.MANA = { r = 0.01, g = 0.02, b = 0.03, a = 0.04 }
    eq(ColorOf(Enum.PowerType.Energy), "0.01 0.02 0.03 0.04", "the color of mana")
    clientColors[Enum.PowerType.Energy] = { r = 0.11, g = 0.12, b = 0.13, a = 0.14 }
    eq(ColorOf(Enum.PowerType.Energy), "0.11 0.12 0.13 0.14", "a client color by number")
    clientColors.ENERGY = { r = 0.21, g = 0.22, b = 0.23, a = 0.24 }
    clientColors.COMBO_POINTS = { r = 0.31, g = 0.32, b = 0.33 }
    eq(ColorOf(Enum.PowerType.Energy), "0.21 0.22 0.23 0.24", "a client color by name")
    eq(ColorOf(Enum.PowerType.ComboPoints), "0.31 0.32 0.33", "a client color by a name of two words, without an alpha")
    UpdateBoth()
    eq(BarColor(core.powerBar.StatusBar), "0.21 0.22 0.23 0.24", "the primary bar in the client's color")
    eq(BarColor(core.secondaryPowerBar.StatusBar), "0.31 0.32 0.33 1", "the secondary bar in the client's color")

    -- The preview in the settings wears the colors of the bars it stands for.
    do
        local createFrame, previews = CreateFrame, {}
        CreateFrame = function(kind, ...)
            local frame = createFrame(kind, ...)
            if kind == "StatusBar" then previews[#previews + 1] = frame end
            return frame
        end
        Load("QUI_ResourceBars/resourcebars/settings/resource_bars_preview_driver.lua", ns)
        local Preview = ns.QUI_ResourceBarsPreview
        Preview.Build(Widget())
        CreateFrame = createFrame
        eq(#previews, 2, "a preview of both bars")
        local function AssertPreview(what, primaryColor, secondaryColor)
            Preview.Refresh()
            eq(BarColor(previews[1]), primaryColor, what .. ": primary preview")
            eq(BarColor(previews[2]), secondaryColor, what .. ": secondary preview")
        end
        AssertPreview("client colors", "0.21 0.22 0.23", "0.31 0.32 0.33")
        profile.powerColors.energy, profile.powerColors.comboPoints = { 0.41, 0.42, 0.43, 1 }, { 0.51, 0.52, 0.53, 1 }
        AssertPreview("profile colors", "0.41 0.42 0.43", "0.51 0.52 0.53")
        profile.powerBar.colorMode, profile.powerBar.customColor = "custom", { 0.61, 0.62, 0.63, 1 }
        profile.secondaryPowerBar.colorMode = "class"
        AssertPreview("a custom color and a class color", "0.61 0.62 0.63", "1 0.5 0.41")
        profile.powerBar.colorMode, profile.secondaryPowerBar.colorMode = "power", "power"
        profile.powerColors, clientColors = {}, {}
        AssertPreview("no color anywhere", "0.2 0.5 1", "0.2 0.5 1")
        Preview.Teardown()
    end
    GetPowerBarColor = getPowerBarColor

    local source = assert(io.open("QUI_ResourceBars/resourcebars/resourcebars.lua", "rb")):read("*a")
    assert(not source:find('SafeCall("best-effort-style", function', 1, true), "no closure per text style pass")
    print("ok 2: resource bars")
end

---------------------------------------------------------------------------
-- 3. Chat formatting
---------------------------------------------------------------------------
do
    local apiCalls, realmNames, classColorsOn = {}, false, true
    local function Counted(name, fn)
        return function(...)
            apiCalls[name] = (apiCalls[name] or 0) + 1
            return fn(...)
        end
    end
    local function ApiCalls()
        local total = 0
        for _, count in pairs(apiCalls) do total = total + count end
        return total
    end

    local classByGUID = { ["Player-1-A"] = "MAGE", ["Player-1-B"] = "ROGUE" }
    local classOfSecretGUID -- what the client says about a GUID it keeps secret
    GetPlayerInfoByGUID = Counted("GetPlayerInfoByGUID", function(guid)
        if issecretvalue(guid) then return classOfSecretGUID and "Class", classOfSecretGUID end
        return classByGUID[guid] and "Class", classByGUID[guid]
    end)
    UnitClassFromGUID = Counted("UnitClassFromGUID", function() return nil end)
    Ambiguate = Counted("Ambiguate", function(name, mode)
        if mode == "short" then return (name:gsub("%-.*$", "")) end
        return name
    end)
    -- As in the client: a color has its parts next to the method, and only string.format touches the text.
    local function Color(hex)
        local function Part(from) return tonumber(hex:sub(from, from + 1), 16) / 255 end
        return { r = Part(1), g = Part(3), b = Part(5),
            WrapTextInColorCode = function(_, text) return string.format("|cff%s%s|r", hex, text) end }
    end
    -- Not a lookup of who somebody is: the color is read for every line, because it can change behind the same function.
    local colorReads = 0
    C_ClassColor = { GetClassColor = function(class)
        colorReads = colorReads + 1
        if class == "MAGE" then return Color("3fc7eb") end
        if class == "ROGUE" then return Color("fff468") end
    end }
    CHAT_INVERTED_CATEGORY_LIST = { PARTY_LEADER = "PARTY", WHISPER_INFORM = "WHISPER" }
    CHAT_GUILD_GET = "|Hchannel:Guild|h[Guild]|h %s: "
    CHAT_WHISPER_GET = "%s whispers: "
    CHAT_SAY_GET = "%s says: "
    CHAT_CHANNEL_GET = "%s: "
    ChatFrameUtil = nil

    local settings = { modifiers = { channelShorten = { enabled = false }, classColors = { enabled = true } } }
    local chatNS = {
        Helpers = { IsSecretValue = issecretvalue },
        SafeCall = ns.SafeCall, SafeCallMethod = ns.SafeCallMethod,
        QUI = { Chat = { _internals = { GetSettings = function()
            settings.modifiers.showRealmNames = realmNames
            settings.modifiers.classColors.enabled = classColorsOn
            return settings
        end } } },
    }
    -- Instrumented: comparing, testing or measuring a secret throws here as it does in the client.
    assert(SecretSentinel.LoadInstrumented("QUI_Chat/chat/message_format.lua"))("QUI", chatNS)
    local Format = chatNS.QUI.Chat.MessageFormat

    local function Line(event, text, sender, guid, channel)
        local line, _, secret = Format.BuildEventLineFromArgs(event, text, sender, "", channel or "", "", "", 0,
            channel and 2 or 0, channel and "Trade - City" or "", 0, 11, guid)
        return line, secret
    end

    local mage = "|Hplayer:Ann-Some Realm:11:GUILD:|h[|cff3fc7ebAnn|r]|h"
    eq(Line("CHAT_MSG_GUILD", "hello 100%", "Ann-Some Realm", "Player-1-A"),
        "|Hchannel:Guild|h[Guild]|h " .. mage .. ": hello 100%", "a class colored line")
    eq(Line("CHAT_MSG_SAY", "hi", "Stranger-Realm", "Player-1-?"),
        "|Hplayer:Stranger-Realm:11:SAY:|h[Stranger]|h says: hi", "a sender nobody knows stays plain")

    -- Known sender: straight from the caches.
    apiCalls, colorReads = {}, 0
    for _ = 1, 50 do
        eq(Line("CHAT_MSG_GUILD", "hello 100%", "Ann-Some Realm", "Player-1-A"),
            "|Hchannel:Guild|h[Guild]|h " .. mage .. ": hello 100%", "the cached line is the same line")
    end
    eq(ApiCalls(), 0, "a known sender must be answered before any client lookup")
    eq(colorReads, 50, "only the color of the class is read for each line")

    -- Every other name the sender goes by finds the class when the GUID does not.
    eq(Line("CHAT_MSG_SAY", "x", "Ann-SomeRealm", "Player-1-?"),
        "|Hplayer:Ann-SomeRealm:11:SAY:|h[|cff3fc7ebAnn|r]|h says: x", "by the name without the realm's space")
    eq(Line("CHAT_MSG_SAY", "x", "Ann-Elsewhere", "Player-1-?"),
        "|Hplayer:Ann-Elsewhere:11:SAY:|h[|cff3fc7ebAnn|r]|h says: x", "by the short name")
    -- The last class heard for a short name wins, cached or not.
    Line("CHAT_MSG_SAY", "x", "Ann-Other", "Player-1-B")
    eq(Line("CHAT_MSG_SAY", "x", "Ann-Elsewhere", "Player-1-?"),
        "|Hplayer:Ann-Elsewhere:11:SAY:|h[|cfffff468Ann|r]|h says: x", "the newest owner of a short name")
    Line("CHAT_MSG_SAY", "x", "Ann-Some Realm", "Player-1-A")
    eq(Line("CHAT_MSG_SAY", "x", "Ann-Elsewhere", "Player-1-?"),
        "|Hplayer:Ann-Elsewhere:11:SAY:|h[|cff3fc7ebAnn|r]|h says: x", "a cached GUID takes the name back")

    -- A known name whose GUID the client cannot answer for, or keeps secret: asked once in a while, not with every message.
    local unknowable = SecretSentinel.MakeSecretSentinel()
    local function AssertAsked(what, times, sender, guid, class)
        apiCalls = {}
        for _ = 1, 50 do
            eq(Line("CHAT_MSG_SAY", "x", sender, guid),
                "|Hplayer:" .. sender .. ":11:SAY:|h[|cff" .. class .. sender:match("^[^-]+") .. "|r]|h says: x", what)
        end
        eq(apiCalls.GetPlayerInfoByGUID or 0, times, what .. ": GetPlayerInfoByGUID calls")
        eq(apiCalls.UnitClassFromGUID or 0, times, what .. ": UnitClassFromGUID calls")
    end
    for what, guid in pairs({ ["an unresolved GUID"] = "Player-1-??", ["a secret GUID"] = unknowable }) do
        clock = clock + 60
        AssertAsked(what, 1, "Ann-Some Realm", guid, "3fc7eb")
        AssertAsked(what .. " again", 0, "Ann-Some Realm", guid, "3fc7eb")
        clock = clock + 9
        AssertAsked(what .. ", nine seconds on", 0, "Ann-Some Realm", guid, "3fc7eb")
        clock = clock + 1
        AssertAsked(what .. ", ten seconds on", 1, "Ann-Some Realm", guid, "3fc7eb")
    end
    -- The compact name of a realm is the same person.
    clock = clock + 60
    AssertAsked("the compact realm name", 1, "Ann-SomeRealm", "Player-1-??", "3fc7eb")

    -- Somebody of the player's own realm: the roster knows them without it, and chat writes it out.
    local function SeedPlayer(format, name, class)
        local unitClass = UnitClass
        UnitName, UnitClass = function() return name end, function() return class, class end
        format.SeedKnownClasses(false)
        UnitName, UnitClass = nil, unitClass
    end
    SeedPlayer(Format, "Alice", "MAGE")
    for what, guid in pairs({ ["an unresolved GUID"] = "Player-1-Alice?", ["a secret GUID"] = unknowable }) do
        what = "a short name and " .. what
        clock = clock + 60
        AssertAsked(what, 1, "Alice-Realm", guid, "3fc7eb")
        AssertAsked(what .. " again", 0, "Alice-Realm", guid, "3fc7eb")
        clock = clock + 9
        AssertAsked(what .. ", nine seconds on", 0, "Alice-Realm", guid, "3fc7eb")
        clock = clock + 1
        AssertAsked(what .. ", ten seconds on", 1, "Alice-Realm", guid, "3fc7eb")
    end
    -- The short name may be somebody else's, so nothing of it was saved: not for the full name, and not for the GUID.
    clock = clock + 60
    AssertAsked("the short name, an unresolved GUID", 1, "Alice-Realm", "Player-1-Alice?", "3fc7eb")
    AssertAsked("the short name, a secret GUID", 1, "Alice-Realm", unknowable, "3fc7eb")
    Line("CHAT_MSG_SAY", "x", "Alice-Other", "Player-1-B")
    AssertAsked("the newest owner of the short name, an unresolved GUID", 0, "Alice-Realm", "Player-1-Alice?", "fff468")
    AssertAsked("the newest owner of the short name, a secret GUID", 0, "Alice-Realm", unknowable, "fff468")
    eq(Line("CHAT_MSG_SAY", "x", "Zed-Realm", "Player-1-Alice?"),
        "|Hplayer:Zed-Realm:11:SAY:|h[Zed]|h says: x", "a GUID gets no class from a short name")
    -- A GUID that resolves decides, also right after another one was asked about, and that is saved.
    SeedPlayer(Format, "Alice", "MAGE")
    AssertAsked("the short name on its own", 0, "Alice-Realm", unknowable, "3fc7eb")
    classByGUID["Player-1-Alice"] = "ROGUE"
    eq(Line("CHAT_MSG_SAY", "x", "Alice-Realm", "Player-1-Alice"),
        "|Hplayer:Alice-Realm:11:SAY:|h[|cfffff468Alice|r]|h says: x", "a new GUID that resolves beats the short name")
    SeedPlayer(Format, "Alice", "MAGE")
    AssertAsked("what a GUID said about the full name beats the short name", 0, "Alice-Realm", unknowable, "fff468")
    -- One that resolves later is asked about until then.
    SeedPlayer(Format, "Cleo", "MAGE")
    AssertAsked("a short name and a GUID that is late", 1, "Cleo-Realm", "Player-1-Cleo", "3fc7eb")
    classByGUID["Player-1-Cleo"] = "ROGUE"
    clock = clock + 10
    apiCalls = {}
    for _ = 1, 50 do
        eq(Line("CHAT_MSG_SAY", "x", "Cleo-Realm", "Player-1-Cleo"),
            "|Hplayer:Cleo-Realm:11:SAY:|h[|cfffff468Cleo|r]|h says: x", "a late GUID beats the short name")
    end
    eq(apiCalls.GetPlayerInfoByGUID, 1, "a late GUID is asked about until it resolves, whatever the short name says")
    -- The client may say readable things about a GUID it keeps secret. They cannot be saved for it, but for the name.
    classOfSecretGUID = "ROGUE"
    for _, sender in ipairs({ "Dora-Realm", "Fay-Realm" }) do -- one with a short name that is known, one without
        SeedPlayer(Format, "Dora", "MAGE")
        apiCalls = {}
        for _ = 1, 50 do
            eq(Line("CHAT_MSG_SAY", "x", sender, unknowable),
                "|Hplayer:" .. sender .. ":11:SAY:|h[|cfffff468" .. sender:match("^[^-]+") .. "|r]|h says: x", "a readable class for a secret GUID")
        end
        eq(apiCalls.GetPlayerInfoByGUID, 1, "a readable class for a secret GUID is asked for once")
    end
    classOfSecretGUID = nil

    classByGUID["Player-1-Eve"], classByGUID["Player-1-Eve2"] = "MAGE", "ROGUE"
    Line("CHAT_MSG_SAY", "x", "Eve-SomeRealm", "Player-1-Eve")
    Line("CHAT_MSG_SAY", "x", "Eve-Elsewhere", "Player-1-Eve2")
    eq(Line("CHAT_MSG_SAY", "x", "Eve-Some Realm", "Player-1-??"),
        "|Hplayer:Eve-Some Realm:11:SAY:|h[|cff3fc7ebEve|r]|h says: x", "the compact name beats somebody else's short one")

    -- A GUID the client can answer for decides, no matter what the name says or how recently it was asked about.
    classByGUID["Player-1-New"] = "ROGUE"
    AssertAsked("the name on its own", 1, "Ann-Some Realm", "Player-1-???", "3fc7eb")
    eq(Line("CHAT_MSG_SAY", "x", "Ann-Some Realm", "Player-1-New"),
        "|Hplayer:Ann-Some Realm:11:SAY:|h[|cfffff468Ann|r]|h says: x", "a GUID that resolves beats the known name")
    eq(Line("CHAT_MSG_SAY", "x", "Ann-Some Realm", "Player-1-???"),
        "|Hplayer:Ann-Some Realm:11:SAY:|h[|cfffff468Ann|r]|h says: x", "and the name follows it")
    eq(Line("CHAT_MSG_SAY", "x", "Ann-Some Realm", "Player-1-A"),
        "|Hplayer:Ann-Some Realm:11:SAY:|h[|cff3fc7ebAnn|r]|h says: x", "a GUID known from before beats it just the same")
    -- One that resolves only later is asked about again, and then for good.
    clock = clock + 60
    AssertAsked("a GUID that is late", 1, "Ann-Some Realm", "Player-1-Late", "3fc7eb")
    classByGUID["Player-1-Late"] = "ROGUE"
    clock = clock + 10
    apiCalls = {}
    for _ = 1, 50 do
        eq(Line("CHAT_MSG_SAY", "x", "Ann-Some Realm", "Player-1-Late"),
            "|Hplayer:Ann-Some Realm:11:SAY:|h[|cfffff468Ann|r]|h says: x", "a late GUID decides once it resolves")
    end
    eq(apiCalls.GetPlayerInfoByGUID, 1, "a late GUID is asked about until it resolves")
    eq(apiCalls.UnitClassFromGUID, nil, "a late GUID that resolves needs no second opinion")
    Line("CHAT_MSG_SAY", "x", "Ann-Some Realm", "Player-1-A")

    -- The other way to ask. It has the last word when the first one knows nothing.
    local unitClassFromGUID = UnitClassFromGUID
    UnitClassFromGUID = function(guid) if guid == "Player-1-Unit" then return "Rogue", "ROGUE" end end
    eq(Line("CHAT_MSG_SAY", "x", "Ann-Some Realm", "Player-1-Unit"),
        "|Hplayer:Ann-Some Realm:11:SAY:|h[|cfffff468Ann|r]|h says: x", "a GUID only UnitClassFromGUID resolves")
    UnitClassFromGUID = unitClassFromGUID
    Line("CHAT_MSG_SAY", "x", "Ann-Some Realm", "Player-1-A")

    -- A color another addon edits behind the same function and in the same table.
    local getClassColor, written = C_ClassColor.GetClassColor, 0
    local live = { r = 0.2, g = 0.4, b = 0.6 }
    function live:WrapTextInColorCode(text)
        written = written + 1
        return ("|cff%02x%02x%02x%s|r"):format(self.r * 255, self.g * 255, self.b * 255, text)
    end
    local otherReads = 0
    local otherColor = { r = 1, g = 1, b = 1, WrapTextInColorCode = function(_, text) return "|cffffffff" .. text .. "|r" end }
    C_ClassColor.GetClassColor = function(class)
        if class == "MAGE" then return live end
        otherReads = otherReads + 1
        return otherColor
    end
    local function AssertColor(hex, what)
        written = 0
        for _ = 1, 50 do
            eq(Line("CHAT_MSG_SAY", "x", "Ann-Some Realm", "Player-1-A"),
                "|Hplayer:Ann-Some Realm:11:SAY:|h[|cff" .. hex .. "Ann|r]|h says: x", what)
            eq(Line("CHAT_MSG_SAY", "x", "Bob-Realm", "Player-1-B"),
                "|Hplayer:Bob-Realm:11:SAY:|h[|cffffffffBob|r]|h says: x", what .. ", another class in between")
        end
        eq(written, 1, what .. ": written out once")
    end
    AssertColor("336699", "a class color")
    live.r = 1
    AssertColor("ff6699", "a class color with another red")
    live.g = 0
    AssertColor("ff0099", "a class color with another green")
    live.b = 1
    AssertColor("ff00ff", "a class color with another blue")
    assert(otherReads > 0, "both classes must have been asked for")
    -- The module once more, without the instruments, to weigh what a known sender costs.
    do
        local plainNS = { Helpers = chatNS.Helpers, SafeCall = ns.SafeCall, SafeCallMethod = ns.SafeCallMethod,
            QUI = { Chat = { _internals = chatNS.QUI.Chat._internals } } }
        Load("QUI_Chat/chat/message_format.lua", plainNS)
        local Decorate = plainNS.QUI.Chat.MessageFormat.DecorateSender
        local names = {}
        local function Decorated(sender, guid)
            return Decorate("CHAT_MSG_SAY", "x", sender, "", "", "", "", 0, 0, "", 0, 11, guid, 0)
        end
        SeedPlayer(plainNS.QUI.Chat.MessageFormat, "Alice", "MAGE")
        for _, known in ipairs({
            { "Ann", "Player-1-A" }, { "Ann", "Player-1-??" }, { "Ann", unknowable }, { "Alice", "Player-1-??" }, { "Alice", unknowable },
        }) do
            local sender, guid = known[1] .. "-Realm", known[2]
            names[#names + 1] = Decorated(sender, guid) -- held on to, so that the result itself is not counted
            eq(names[#names], "|cffff00ff" .. known[1] .. "|r", "the plain module colors the name as well")
            eq(BytesOf(1000, function() Decorated(sender, guid) end), 0, "a known sender in a known color must not allocate, sender " .. #names)
        end
    end
    C_ClassColor.GetClassColor = getClassColor

    -- Settings and replaced client functions apply to people already cached.
    realmNames = true
    eq(Line("CHAT_MSG_SAY", "x", "Ann-Other", "Player-1-B"),
        "|Hplayer:Ann-Other:11:SAY:|h[|cfffff468Ann-Other|r]|h says: x", "realm names on")
    realmNames, classColorsOn = false, false
    eq(Line("CHAT_MSG_SAY", "x", "Ann-Other", "Player-1-B"),
        "|Hplayer:Ann-Other:11:SAY:|h[Ann]|h says: x", "class colors off")
    classColorsOn = true
    C_ClassColor = { GetClassColor = function() return Color("123456") end }
    eq(Line("CHAT_MSG_SAY", "x", "Ann-Other", "Player-1-B"),
        "|Hplayer:Ann-Other:11:SAY:|h[|cff123456Ann|r]|h says: x", "a replaced class color lookup")
    -- A color that does not tell all of its parts cannot be recognized, so it is written out for every line.
    do
        local replaced = C_ClassColor
        for _, part in ipairs({ "r", "g", "b" }) do
            for _, hex in ipairs({ "111111", "222222" }) do
                C_ClassColor = { GetClassColor = function()
                    local color = Color(hex)
                    color.r, color.g, color.b = 0.5, 0.5, 0.5
                    color[part] = nil
                    return color
                end }
                eq(Line("CHAT_MSG_SAY", "x", "Ann-Other", "Player-1-B"),
                    "|Hplayer:Ann-Other:11:SAY:|h[|cff" .. hex .. "Ann|r]|h says: x", "a class color without " .. part)
            end
        end
        C_ClassColor = replaced
    end
    Ambiguate = function(name) return "~" .. name end
    eq(Line("CHAT_MSG_SAY", "x", "Ann-Other", "Player-1-B"),
        "|Hplayer:Ann-Other:11:SAY:|h[|cff123456~Ann-Other|r]|h says: x", "a replaced Ambiguate")
    Ambiguate = function(name) return (name:gsub("%-.*$", "")) end

    settings.modifiers.channelShorten.enabled = true
    for _ = 1, 2 do
        eq(Line("CHAT_MSG_CHANNEL", "wts", "Bo-Realm", "Player-1-B", "2. Trade - City"),
            "|Hchannel:channel:2|h[T]|h |Hplayer:Bo-Realm:11:CHANNEL:2|h[|cff123456Bo|r]|h: wts", "a short channel label")
    end
    -- Every channel keeps its own label, whichever was seen before it.
    local byte, cuts = string.byte, 0
    string.byte = function(...)
        cuts = cuts + 1
        return byte(...)
    end
    for _ = 1, 2 do
        cuts = 0
        for number, channel in ipairs({
            { "General - City", "Gen" }, { "Trade - City", "T" }, { "Trade (Services) - City", "S" }, { "LocalDefense - City", "LD" },
            { "LookingForGroup", "LFG" }, { "WorldDefense", "WD" }, { "guildies", "gui" }, { "\195\164\195\182\195\188x", "\195\164\195\182\195\188" },
        }) do
            local line = Format.BuildEventLineFromArgs("CHAT_MSG_CHANNEL", "wts", "Bo-Realm", "", number .. ". " .. channel[1], "", "", 0,
                number, channel[1], 0, 11, "Player-1-B")
            eq(line:match("|h%[(.-)%]|h"), channel[2], "the label of " .. channel[1])
        end
    end
    string.byte = byte
    eq(cuts, 0, "a label is cut to length once")
    eq(Line("CHAT_MSG_GUILD", "x", "Bo-Realm", "Player-1-B"),
        "[G] |Hplayer:Bo-Realm:11:GUILD:|h[|cff123456Bo|r]|h: x", "a short guild prefix")
    settings.modifiers.channelShorten.enabled = false

    for _ = 1, 2 do
        eq(Format.EventToTypeKey("CHAT_MSG_GUILD"), "GUILD", "chat event")
        eq(Format.EventToTypeKey("RAID_BOSS_EMOTE"), "RAID_BOSS_EMOTE", "boss event")
        eq(Format.EventToTypeKey("PLAYER_LOGIN"), nil, "an event that is not chat")
        eq(Format.EventToTypeKey(nil), nil, "no event")
    end

    -- However many channels, events and people come along, no cache grows without end.
    local function LargestTable()
        local seen, largest = { [_G] = true, [chatNS] = true, [apiCalls] = true, [issecretvalue] = true }, 0
        local function Walk(value)
            if issecretvalue(value) or seen[value] then return end
            if type(value) == "function" then
                seen[value] = true
                for i = 1, math.huge do
                    local name, upvalue = debug.getupvalue(value, i)
                    if not name then break end
                    Walk(upvalue)
                end
            elseif type(value) == "table" then
                seen[value] = true
                local size = 0
                for key, item in pairs(value) do
                    size = size + 1
                    assert(not issecretvalue(key), "nothing secret may become a key")
                    Walk(item)
                end
                largest = math.max(largest, size)
            end
        end
        for _, fn in pairs(Format) do Walk(fn) end
        return largest
    end
    assert(LargestTable() < 100, "nothing large to begin with")
    local function Flood(what, atLeast, atMost, step)
        local largest = 0
        for i = 1, 6000 do
            step(i)
            if i % 250 == 0 then largest = math.max(largest, LargestTable()) end
        end
        assert(largest >= atLeast, what .. " must be cached, the largest table had " .. largest)
        assert(largest <= atMost, what .. " must not be cached without end, the largest table had " .. largest)
    end
    Flood("events", 100, 512, function(i)
        eq(Format.EventToTypeKey("CHAT_MSG_MADE_UP" .. i), "MADE_UP" .. i, "a made up event")
        eq(Format.EventToTypeKey("MADE_UP" .. i), nil, "a made up event that is not chat")
    end)
    eq(Format.EventToTypeKey("CHAT_MSG_GUILD"), "GUILD", "chat event after the flood")
    settings.modifiers.channelShorten.enabled = true
    Flood("channel labels", 100, 512, function(i)
        local line = Format.BuildEventLineFromArgs("CHAT_MSG_CHANNEL", "wts", "Bo-Realm", "", "3. c" .. i, "", "", 0, 3, "c" .. i, 0, 11, "Player-1-B")
        eq(line:match("|h%[(.-)%]|h"), ("c" .. i):sub(1, 3), "a made up channel")
    end)
    settings.modifiers.channelShorten.enabled = false
    classByGUID["Player-1-Bo"] = "ROGUE"
    local plainAmbiguate, shortened = Ambiguate, 0
    Ambiguate = function(name)
        shortened = shortened + 1
        return plainAmbiguate(name)
    end
    Flood("people", 1000, 2000, function(i)
        Line("CHAT_MSG_SAY", "x", "Bo" .. i .. "-Realm", "Player-2-" .. i)
        classByGUID["Player-3-" .. i] = "ROGUE"
        Line("CHAT_MSG_SAY", "x", "Bo" .. i .. "-Realm", "Player-3-" .. i)
        classByGUID["Player-3-" .. i] = nil
    end)
    eq(Line("CHAT_MSG_SAY", "x", "Bo-Realm", "Player-1-Bo"),
        "|Hplayer:Bo-Realm:11:SAY:|h[|cff123456Bo|r]|h says: x", "a known sender after the flood")
    shortened = 0
    for _ = 1, 50 do Line("CHAT_MSG_SAY", "x", "Bo-Realm", "Player-1-Bo") end
    assert(shortened <= 1, "a cache that was full goes on caching")
    Ambiguate = plainAmbiguate
    Line("CHAT_MSG_SAY", "x", "Ann-Some Realm", "Player-1-A")

    -- A local function of the module, found by way of the functions that use it.
    local function Upvalue(fn, wanted, seen)
        seen = seen or {}
        if seen[fn] then return nil end
        seen[fn] = true
        for i = 1, math.huge do
            local name, value = debug.getupvalue(fn, i)
            if not name then return nil end
            if name == wanted then return value end
            local found = type(value) == "function" and Upvalue(value, wanted, seen)
            if found then return found end
        end
    end

    -- Secret payloads. Only string.format may touch them, and what it makes is secret too.
    local format = string.format
    local secretText, secretName, secretGUID =
        SecretSentinel.MakeSecretSentinel(), SecretSentinel.MakeSecretSentinel(), SecretSentinel.MakeSecretSentinel()
    local parts = {}
    parts[secretText], parts[secretName], parts[secretGUID] = "<text>", "<name>", "<guid>"
    string.format = function(fmt, ...)
        local args, tainted = { ... }, false
        for i = 1, select("#", ...) do
            if parts[args[i]] then args[i], tainted = parts[args[i]], true end
        end
        local out = format(fmt, unpack(args, 1, select("#", ...)))
        if not tainted then return out end
        local sentinel = SecretSentinel.MakeSecretSentinel()
        parts[sentinel] = out
        return sentinel
    end
    Ambiguate = function(name, mode)
        if issecretvalue(name) then return name end
        return plainAmbiguate(name, mode)
    end

    local ok, err = pcall(function()
        local line, secret = Line("CHAT_MSG_GUILD", secretText, secretName, secretGUID)
        assert(secret and issecretvalue(line), "a secret message stays secret")
        eq(parts[line], "|Hchannel:Guild|h[Guild]|h |Hplayer:<name>|h[<name>]|h: <text>", "secret text, name and GUID")

        line = Line("CHAT_MSG_GUILD", secretText, "Ann-Some Realm", "Player-1-A")
        eq(parts[line], "|Hchannel:Guild|h[Guild]|h |Hplayer:Ann-Some Realm:11:GUILD:|h[|cff123456Ann|r]|h: <text>",
            "secret text from a cached sender")

        line, secret = Line("CHAT_MSG_SAY", "plain", secretName, secretGUID)
        assert(secret, "a line with a secret sender is secret")
        eq(parts[line], "|Hplayer:<name>|h[<name>]|h says: plain", "plain text, secret sender")

        line, secret = Line("CHAT_MSG_SAY", "plain", "Ann-Some Realm", secretGUID)
        assert(not secret, "a secret GUID alone leaves the line readable")
        eq(line, "|Hplayer:Ann-Some Realm:11:SAY:|h[|cff123456Ann|r]|h says: plain", "a secret GUID falls back to the name")

        -- A secret name that the client shortened goes into the color of a readable class as it is.
        line, secret = Line("CHAT_MSG_GUILD", secretText, secretName, "Player-1-A")
        assert(secret and issecretvalue(line), "a secret name stays secret in a color")
        eq(parts[line], "|Hchannel:Guild|h[Guild]|h |Hplayer:<name>|h|cff123456[<name>]|r|h: <text>", "a secret name, a known GUID")

        -- A color with a part that is secret can color a name, but not be compared.
        local plainColor = C_ClassColor.GetClassColor
        for _, part in ipairs({ "r", "g", "b" }) do
            C_ClassColor.GetClassColor = function()
                local color = Color("abcdef")
                color[part] = SecretSentinel.MakeSecretSentinel()
                return color
            end
            for _ = 1, 2 do
                line, secret = Line("CHAT_MSG_SAY", "plain", "Ann-Some Realm", "Player-1-A")
                assert(not secret, "a color with a secret " .. part .. " must not turn the line secret")
                eq(line, "|Hplayer:Ann-Some Realm:11:SAY:|h[|cffabcdefAnn|r]|h says: plain", "a color with a secret " .. part)
            end
        end

        -- A client that answers in secret, for a secret GUID or a readable one. The class known for the name is the readable
        -- one. One that is known only for the short name may be somebody else's, and gives way.
        local plainInfo, secretClass, asks = GetPlayerInfoByGUID, SecretSentinel.MakeSecretSentinel(), 0
        GetPlayerInfoByGUID = function(guid)
            if not issecretvalue(guid) and not guid:find("^Hidden") then return plainInfo(guid) end
            asks = asks + 1
            return secretClass, secretClass
        end
        C_ClassColor.GetClassColor = function(class)
            if not issecretvalue(class) then return plainColor(class) end
            return Color("654321")
        end
        SeedPlayer(Format, "Gil", "MAGE")
        for _, what in ipairs({ "secret GUID", "readable GUID" }) do
            local function GUID(name) return what == "secret GUID" and secretGUID or "Hidden-" .. name end
            clock, asks = clock + 60, 0
            for _ = 1, 50 do
                line, secret = Line("CHAT_MSG_SAY", "plain", "Ann-Some Realm", GUID("Ann"))
                assert(not secret, "a secret class must not turn a known name secret, " .. what)
                eq(line, "|Hplayer:Ann-Some Realm:11:SAY:|h[|cff123456Ann|r]|h says: plain", "a secret class gives way to the known one, " .. what)
            end
            eq(asks, 1, "a secret class is not asked for with every message of a known name, " .. what)
            for _ = 1, 2 do
                for _, name in ipairs({ "Nobody", "Gil" }) do
                    line, secret = Line("CHAT_MSG_SAY", "plain", name .. "-Realm", GUID(name))
                    assert(not secret, "a secret class must not turn an unknown name secret, " .. what)
                    eq(line, "|Hplayer:" .. name .. "-Realm:11:SAY:|h[|cff654321" .. name .. "|r]|h says: plain",
                        "a name that is not known in full takes the color of a secret class, " .. what)
                end
            end
        end
        GetPlayerInfoByGUID, C_ClassColor.GetClassColor = plainInfo, plainColor

        -- Glued together with .. only while all of it is readable.
        local Prefixed
        for _, fn in pairs(Format) do Prefixed = Prefixed or Upvalue(fn, "FormatPrefixedMessage") end
        eq(Prefixed("%s: ", "text", "Ann"), "Ann: text", "a readable prefix and message")
        eq(parts[Prefixed("%s: ", secretText, "Ann")], "Ann: <text>", "a secret message")
        eq(parts[Prefixed("%s: ", "text", secretName)], "<name>: text", "a secret prefix")
    end)
    string.format = format
    assert(ok, err)
    LargestTable() -- looks at every key on its way

    -- Nothing secret may have ended up as something the caches are keyed by.
    eq(Line("CHAT_MSG_SAY", "x", "Ann-Some Realm", "Player-1-A"),
        "|Hplayer:Ann-Some Realm:11:SAY:|h[|cff123456Ann|r]|h says: x", "readable lines after secret ones")

    -- Group members whose class is known are not asked for it again.
    apiCalls = {}
    UnitGUID = function() return "Player-1-A" end
    UnitName = function() return "Ann", "Some Realm" end
    UnitIsPlayer = Counted("UnitIsPlayer", function() return true end)
    UnitClass = Counted("UnitClass", function() return "Mage", "MAGE" end)
    IsInRaid, IsInGroup = function() return true end, function() return true end
    Format.SeedKnownClasses(false)
    eq(ApiCalls(), 0, "a roster of known members needs no class lookups")
    UnitGUID = function() return "Player-1-C" end
    Format.SeedKnownClasses(false)
    eq(apiCalls.UnitClass, 1, "a new member is asked for once")
    UnitGUID = function() return secretGUID end
    apiCalls = {}
    Format.SeedKnownClasses(false)
    eq(apiCalls.UnitClass, 41, "a secret GUID identifies nobody, so every unit is asked")
    UnitClass = function() return playerClass, playerClass end
    print("ok 3: chat formatting")
end

---------------------------------------------------------------------------
-- 4. Bags
---------------------------------------------------------------------------
do
    local Storage, instantCalls, infoCalls, loaded = {}, 0, 0, {}
    local levels = {} -- [link] = the level of that copy, or false while the client does not know it
    local bagNS = { Helpers = Helpers, L = ns.L, Storage = Storage, UIKit = setmetatable({}, { __index = function() return noop end }) }
    bagNS.SafeCallMethod = ns.SafeCallMethod
    for i = 1, 60 do loaded[i] = "Item " .. i end
    C_Item = {
        GetItemInfoInstant = function(itemID)
            instantCalls = instantCalls + 1
            return itemID, nil, nil, "", 1, itemID % 2 == 0 and 4 or 0, 1
        end,
        IsEquippableItem = function(itemID) return itemID % 2 == 0 end,
        GetItemInfo = function(itemID)
            infoCalls = infoCalls + 1
            if not loaded[itemID] then return nil end
            return loaded[itemID], "link:" .. itemID, 2, 100, 0, nil, nil, 20, nil, nil, nil, nil, nil, 1, 10, nil, itemID == 20
        end,
        GetDetailedItemLevelInfo = function(link)
            if levels[link] ~= nil then return levels[link] or nil end
            return tonumber(link:match("ilvl(%d+)")) or 100
        end,
        RequestLoadItemDataByID = noop,
    }
    Load("core/storage/bus.lua", bagNS)
    Load("core/storage/item_info.lua", bagNS)
    local Bags = {}
    bagNS.Bags = Bags
    Load("QUI_Bags/bags/search/compiler.lua", bagNS)
    Load("QUI_Bags/bags/ops/sort_planner.lua", bagNS)
    Load("QUI_Bags/bags/views/details.lua", bagNS)
    Load("QUI_Bags/bags/views/grid_layout.lua", bagNS)
    Load("QUI_Bags/bags/views/category_layout.lua", bagNS)
    Load("QUI_Bags/bags/views/refresh_scope.lua", bagNS)

    -- Details
    local Details = Bags.Details
    local built, builds = nil, 0
    do
        local getDerived = Storage.ItemInfo.GetDerived
        Storage.ItemInfo.GetDerived = function(...) builds = builds + 1 return getDerived(...) end
    end
    local function Entry(itemID, count, link)
        return { itemID = itemID, count = count or 1, quality = 2, isBound = false, link = link or ("link:" .. itemID) }
    end
    local entry = Entry(2)
    built = Details.Build(entry)
    eq(built.name, "Item 2", "details")
    eq(built.classID, 4, "details class")
    for _ = 1, 100 do eq(Details.Build(entry), built, "the same details for the same entry") end
    eq(builds, 1, "a hundred keystrokes build once")
    eq(BytesOf(1000, function() Details.Build(entry) end), 0, "warm details must not allocate")
    eq(Details.Build(nil), nil, "an empty slot has no details")

    for _, change in ipairs({
        { "count", 7, "count" }, { "quality", 4, "quality" }, { "isBound", true, "isBound" }, { "link", "link:2:ilvl250", "ilvl", 250 },
        { "itemID", 5, "classID", 0 },
    }) do
        entry[change[1]] = change[2]
        eq(Details.Build(entry)[change[3]], change[4] or change[2], "an entry edited in place: " .. change[1])
    end
    eq(Details.Build(Entry(2, 1, "link:2:ilvl300")).ilvl, 300, "a rescanned slot is a new entry")

    for _, event in ipairs({ "BagsChanged", "BankChanged", "WarbandChanged", "GuildChanged" }) do
        local before = Details.Build(entry)
        Storage.Bus.Publish(event, "me", {})
        assert(Details.Build(entry) ~= before, event .. " must drop the built details")
    end

    -- An item the client has not loaded: asked again every time, right as soon as it is there.
    loaded[59] = nil
    local pending = Entry(59)
    eq(Details.Build(pending).name, nil, "not loaded yet")
    loaded[59] = "Item 59"
    eq(Details.Build(pending).name, "Item 59", "loaded now, without any event")
    eq(Details.Build(pending), Details.Build(pending), "and remembered from here on")

    -- The same when it is the class that is missing.
    local instant = C_Item.GetItemInfoInstant
    C_Item.GetItemInfoInstant = noop
    pending = Entry(58)
    eq(Details.Build(pending).name, "Item 58", "the name is there before the class")
    eq(Details.Build(pending).classID, nil, "the class is not")
    C_Item.GetItemInfoInstant = instant
    eq(Details.Build(pending).classID, 4, "the class counts as soon as it is there")

    -- An item the client knows by name before it knows the level of this copy. The level counts as soon as it is there.
    local over150 = Bags.Search.Compile(">150")
    local ItemInfo = Storage.ItemInfo
    local function Pending(itemID, link)
        levels[link or "link:" .. itemID] = false
        ItemInfo.Invalidate(itemID)
        local item = Entry(itemID, 1, link)
        if not link then item.link = nil end
        for _ = 1, 2 do
            eq(Details.Build(item).name, "Item " .. itemID, "the name is there")
            eq(Details.Build(item).ilvl, 100, "the base level stands in")
            eq(over150(Details.Build(item)), false, "and is what a search goes by")
        end
        return item
    end
    local function AssertLevel(item, level, what)
        eq(Details.Build(item).ilvl, level, what)
        eq(over150(Details.Build(item)), level > 150, what .. ": search")
    end
    for _, link in ipairs({ "link:20:copy", false }) do
        local kind = link and " with a link" or " without a link"
        local item = Pending(20, link or nil)
        levels[link or "link:20"] = 250
        AssertLevel(item, 250, "a level that turns up without an event," .. kind)

        for event, load in pairs({
            OnItemDataLoadResult = function() ItemInfo.OnItemDataLoadResult(20, true) end,
            TakePending = function() ItemInfo.TakePending(20) end,
            Invalidate = function() ItemInfo.Invalidate(20) end,
            ["Invalidate everything"] = function() ItemInfo.Invalidate() end,
        }) do
            item = Pending(20, link or nil)
            levels[link or "link:20"] = 250
            load()
            AssertLevel(item, 250, "a level that turns up with " .. event .. "," .. kind)
            levels[link or "link:20"] = 90
            AssertLevel(item, 250, "a level that is known is not asked for again," .. kind)
            load()
            AssertLevel(item, 90, "a level that has changed by the next " .. event .. "," .. kind)
        end
    end
    -- A level the client tells once, or while it has forgotten the rest: the search has it from then on, and the rest stays.
    do
        local getItemInfo, getLevel = C_Item.GetItemInfo, C_Item.GetDetailedItemLevelInfo
        for _, link in ipairs({ "link:20:copy", false }) do
            for _, forgotten in ipairs({ true, false }) do
                for _, times in ipairs({ 1, 2, math.huge }) do
                    local kind = (link and "a link" or "no link") .. (forgotten and ", a forgotten item" or "") .. ", told " .. times .. " times"
                    local item, asked = Pending(20, link or nil), 0
                    if forgotten then C_Item.GetItemInfo = noop end
                    AssertLevel(item, 100, "still waiting, " .. kind)
                    eq(Details.Build(item).name, "Item 20", "what is known of a pending item stays, " .. kind)
                    C_Item.GetDetailedItemLevelInfo = function(of)
                        eq(of, link or "link:20", "the copy whose level is asked for, " .. kind)
                        asked = asked + 1
                        if asked <= times then return 250 end
                    end
                    for keystroke = 1, 50 do
                        eq(over150(Details.Build(item)), true, "search " .. keystroke .. ", " .. kind)
                    end
                    eq(asked, 1, "a level that was told is not asked for again, " .. kind)
                    local info = ItemInfo.GetExtended(20, link or nil)
                    for field, value in pairs({ name = "Item 20", ilvl = 250, expacID = 10, maxStack = 20, bindType = 1, isReagent = true }) do
                        eq(info[field], value, field .. ", " .. kind)
                        if field ~= "maxStack" then eq(Details.Build(item)[field], value, field .. " in the details, " .. kind) end
                    end
                    C_Item.GetItemInfo, C_Item.GetDetailedItemLevelInfo = getItemInfo, getLevel
                    levels[link or "link:20"] = 90
                    ItemInfo.Invalidate(20)
                    AssertLevel(item, 90, "until the client says otherwise, " .. kind)
                end
            end
        end
    end
    do -- Whoever waited for the item already finds the new level, and other items keep what they have.
        local item, other, seen = Pending(20, "link:20:copy"), Entry(22), nil
        local otherDetails = Details.Build(other)
        local otherRecord = ItemInfo.GetExtended(22, other.link)
        ItemInfo.RequestLoad(20, function() seen = Details.Build(item).ilvl end)
        levels["link:20:copy"] = 250
        ItemInfo.OnItemDataLoadResult(20, true)
        eq(seen, 250, "the callback of a finished load sees the level")
        AssertLevel(item, 250, "the level after the load")
        ItemInfo.RequestLoad(20, function() seen = Details.Build(item).ilvl end)
        levels["link:20:copy"] = 90
        ItemInfo.OnItemDataLoadResult(20, true)
        eq(seen, 90, "the callback of a finished load sees a level that has changed")
        eq(ItemInfo.GetExtended(22, other.link), otherRecord, "another item keeps its record")
        eq(Details.Build(other).ilvl, otherDetails.ilvl, "another item keeps its level")
        -- Two copies of one item have a level each.
        levels["link:20:one"], levels["link:20:two"] = false, 180
        local one, two = Entry(20, 1, "link:20:one"), Entry(20, 1, "link:20:two")
        AssertLevel(one, 100, "the first copy is not known yet")
        AssertLevel(two, 180, "the second copy is")
        levels["link:20:one"] = 250
        AssertLevel(one, 250, "the first copy is known now")
        AssertLevel(two, 180, "the second copy stays what it was")

        -- While the level is missing, or turns out to be the base level, nothing is built over and over.
        item = Pending(20, "link:20:copy")
        local before = Details.Build(item)
        builds, infoCalls = 0, 0
        for _ = 1, 100 do eq(Details.Build(item), before, "the same details while nothing is new") end
        levels["link:20:copy"] = 100
        for _ = 1, 100 do eq(Details.Build(item), before, "the same details for the same level") end
        eq(builds, 0, "waiting for a level builds nothing")
        eq(infoCalls, 0, "waiting for a level asks for nothing else")
        levels["link:20:copy"] = 250
        eq(Details.Build(item), before, "the base level was the answer, and it is kept")
        ItemInfo.Invalidate(20)
        AssertLevel(item, 250, "until the client says otherwise")

        -- Somebody else may tell what is new about an item.
        local told = {}
        Storage.Bus.Subscribe("ItemInfoUpdated", function(_, itemID) told[#told + 1] = tostring(itemID) end)
        ItemInfo.OnItemDataLoadResult(20, true)
        ItemInfo.OnItemDataLoadResult(20, true)
        Details.Build(item)
        ItemInfo.Invalidate()
        eq(table.concat(told, " "), "20 nil", "listeners hear about items somebody has asked about, once")
        before = Details.Build(item)
        Storage.Bus.Publish("ItemInfoUpdated", 20)
        assert(Details.Build(item) ~= before, "ItemInfoUpdated must drop the built details")
        levels = {}
        ItemInfo.Invalidate()
    end

    -- Built details go away with their entry.
    local weak = setmetatable({ Details.Build(Entry(6)) }, { __mode = "v" })
    collectgarbage("collect")
    collectgarbage("collect")
    eq(weak[1], nil, "details must not outlive the entry")
    -- From the start, not only in the cache that an event leaves behind. And no sooner than that.
    do
        local freshNS = { Storage = { ItemInfo = Storage.ItemInfo } }
        Load("QUI_Bags/bags/views/details.lua", freshNS)
        local Fresh, kept = freshNS.Bags.Details, Entry(8)
        weak = setmetatable({ Fresh.Build(Entry(6)), Entry(4) }, { __mode = "v" })
        Fresh.Build(weak[2])
        Fresh.Build(kept)
        collectgarbage("collect")
        collectgarbage("collect")
        eq(weak[1], nil, "details must not outlive the entry in a new cache")
        eq(weak[2], nil, "a new cache must not keep an entry alive")
        builds = 0
        Fresh.Build(kept)
        eq(builds, 0, "details must last as long as their entry")
        for _, cache in ipairs({ Fresh, Details }) do
            cache.Build(kept)
            weak = setmetatable({ cache.Build(kept), Entry(4) }, { __mode = "v" })
            cache.Invalidate()
            cache.Build(weak[2])
            collectgarbage("collect")
            collectgarbage("collect")
            eq(weak[1], nil, "dropped details must be let go while the entry lives")
            eq(weak[2], nil, "the cache that takes over must not keep an entry alive")
        end
    end

    -- Cells
    local cells = {}
    local Claim, Trim = Bags.GridLayout.ClaimCell, Bags.GridLayout.TrimCells
    for i = 1, 5 do Claim(cells, i).entry = i end
    local third = cells[3]
    third._freeCount, third._newGuid, third.recent = 9, "x", true
    for i = 1, 3 do eq(next(Claim(cells, i)), nil, "a claimed cell comes back empty") end
    eq(cells[3], third, "and is the same cell")
    Trim(cells, 3)
    eq(#cells, 3, "leftovers are trimmed")
    eq(cells[4], nil, "leftovers are gone")
    Trim(cells, 0)
    eq(next(cells), nil, "a view can shrink to nothing")

    -- The bag window: collect, lay out, dress. The cells it shows are captured on their way to the buttons.
    local dressed, dimmed, lastSlots, layoutLists = {}, {}, nil, {}
    local bagProfile = { appearance = { columns = 10, iconSize = 30, spacing = 4, layoutMode = "grid", reagentDisplay = "separate" }, behavior = {} }
    profile.bags = bagProfile
    local record = { bags = { [0] = { size = 4, slots = {} }, [1] = { size = 3, slots = {} } } }
    for i = 1, 4 do record.bags[0].slots[i] = Entry(i * 2) end
    Storage.Store = {
        GetCurrentCharacter = function() return record end,
        GetCurrentCharacterKey = function() return "me" end,
        GetCharacter = function() return nil end,
    }
    local window, windowOpts, runRepaint, onSearch
    local scheduled = 0
    Bags.Chassis = {
        ClampAppearance = function(appearance) return appearance end,
        MakeScheduleRefresh = function(_, run) runRepaint = run return function() scheduled = scheduled + 1 end end,
        MeasureHeaderWidth = function() return 100 end,
        CreateWindow = function(opts)
            window, windowOpts = Widget(), opts
            window._shown = false
            onSearch = opts.onSearchChanged
            for _, part in ipairs({ "_header", "_body", "_footer", "_title", "_searchBox", "_close" }) do window[part] = Widget() end
            return window
        end,
    }
    local function Button()
        local button = Widget()
        button._label = Widget()
        return button
    end
    Bags.Chassis.CreateTextButton, Bags.Chassis.CreateButton = Button, Button
    setmetatable(Bags.Chassis, { __index = function() return Button end })
    Bags.OwnerSelect = setmetatable({}, { __index = function() return Button end })
    Bags.CurrencyBar = setmetatable({}, { __index = function() return Button end })
    Bags.Transfers = { ResolveItemRightClickRoute = noop }
    Bags.Junk = { IsMerchantOpen = noop }
    Bags.BankWindow = nil
    Bags.ItemButtons = setmetatable({
        CreateLive = function() return Widget() end,
        CreateCached = function() return Widget() end,
        Dress = function(btn, item, result, newGuid)
            dressed[#dressed + 1] = { btn = btn, item = item, result = result, newGuid = newGuid }
        end,
        SetSearchDim = function(_, result) dimmed[#dimmed + 1] = tostring(result) end,
        SetFreeCount = function(_, count) dressed[#dressed].free = count end,
        GetQualityColor = function() return 1, 1, 1 end,
    }, { __index = function() return noop end })
    local newItem
    Bags.NewItems = { CheckSlot = function(_, _, item) return item == newItem and "guid" or nil end }
    local signature = Bags.RefreshScope.LayoutSignature
    Bags.RefreshScope.LayoutSignature = function(slots, ...)
        lastSlots = slots
        layoutLists[slots] = true
        return signature(slots, ...)
    end
    Enum.BankType = { Character = 0, Account = 2 }
    Enum.BagSlotFlags = {}
    C_Container = { GetContainerNumSlots = function(bagID) return record.bags[bagID] and record.bags[bagID].size or 0 end }
    GetMoney = function() return 0 end
    GetInventoryItemTexture = noop
    inCombat = false

    Load("QUI_Bags/bags/views/bag_window.lua", bagNS)
    local BagWindow = Bags.BagWindow

    local function Shown()
        local out = {}
        for _, d in ipairs(dressed) do
            out[#out + 1] = (d.item and d.item.itemID or "-") .. (d.newGuid and "*" or "") .. (d.free and ("x" .. d.free) or "")
        end
        dressed = {}
        return table.concat(out, " ")
    end

    BagWindow.Show()
    eq(Shown(), "2 4 6 8 - - -", "four items and three free slots")
    local shownList = lastSlots
    local first = shownList[1]
    BagWindow.Refresh()
    eq(Shown(), "2 4 6 8 - - -", "the same again")
    assert(lastSlots == shownList and lastSlots[1] == first, "a repaint must reuse the cells of the last one")

    -- What a repaint left on a cell must not turn up on the next item in it.
    newItem = record.bags[0].slots[2]
    bagProfile.appearance.groupEmptySlots = true
    BagWindow.Refresh()
    eq(Shown(), "2 4* 6 8 -x3", "a new item, and the free slots as one")
    bagProfile.appearance.groupEmptySlots = false
    newItem = nil
    record.bags[0].slots[2] = nil
    BagWindow.Refresh()
    eq(Shown(), "2 - 6 8 - - -", "neither the glow nor the count stays behind")

    -- A bag change that leaves the layout alone looks at the slots in other cells than those on screen.
    BagWindow.Refresh()
    Shown()
    newItem = Entry(10)
    record.bags[0].slots[2] = newItem
    Storage.Bus.Publish("BagsChanged", "me", { 0 })
    runRepaint()
    assert(lastSlots ~= shownList, "the cells on screen are not the ones to try a layout with")
    eq(Shown(), "2 10* 6 8", "only the bag that changed is dressed again, with what is in it now")
    local lists = 0
    for _ = 1, 3 do
        Storage.Bus.Publish("BagsChanged", "me", { 0 })
        runRepaint()
    end
    for _ in pairs(layoutLists) do lists = lists + 1 end
    eq(lists, 2, "two lists of cells for the life of the window")
    newItem = nil
    dressed = {}

    -- Live search: each keystroke goes over the cells on screen, with details that are already built.
    onSearch("item 1")
    local searchTimer
    C_Timer.NewTimer = function(_, fn) searchTimer = fn return { Cancel = noop } end
    local function Type(text)
        dimmed = {}
        onSearch(text)
        searchTimer()
        runRepaint()
        return table.concat(dimmed, " ")
    end
    eq(Type("item 1"), "false true false false false false false", "a search dims what does not match")
    builds = 0
    for _, text in ipairs({ "item", "item 6", "item 8", "item 1" }) do Type(text) end
    eq(builds, 0, "more keystrokes build no more details")
    record.bags[0].slots[1] = Entry(12)
    Storage.Bus.Publish("BagsChanged", "me", { 0 })
    runRepaint()
    eq(Type("item 1"), "true true false false false false false", "a search after a bag change sees the new item")
    -- A level that arrives while the search is typed.
    levels["link:12"] = false
    ItemInfo.Invalidate(12)
    eq(Type(">150"), "false false false false false false false", "no item of that level yet")
    levels["link:12"] = 250
    ItemInfo.OnItemDataLoadResult(12, true)
    eq(Type(">150"), "true false false false false false false", "the next keystroke finds the item whose level has arrived")
    levels["link:12"] = nil
    ItemInfo.Invalidate(12)
    onSearch("")
    searchTimer()
    runRepaint()
    dressed = {}

    -- Fewer slots, more slots, categories, and a refresh that breaks halfway.
    record.bags[1] = nil
    BagWindow.Refresh()
    eq(Shown(), "12 10 6 8", "a bag taken out takes its cells along")
    eq(#shownList, 4, "no cell is left over")
    record.bags[1] = { size = 1, slots = {} }
    BagWindow.Refresh()
    eq(Shown(), "12 10 6 8 -", "a smaller bag put in")

    record.bags[0].slots[3].itemID = 7
    record.bags[0].slots[3].link = nil
    bagProfile.appearance.layoutMode = "categories"
    newItem = record.bags[0].slots[4]
    BagWindow.Refresh()
    eq(Shown(), "8* 10 12 7", "recent, equipment, consumables")
    newItem = nil
    BagWindow.Refresh()
    eq(Shown(), "10 12 8 7", "an item that is no longer recent goes back to its category")
    for _, cell in ipairs(shownList) do eq(cell._sortDetails, nil, "sorting leaves nothing on a cell") end

    bagProfile.appearance.layoutMode = "grid"
    local dress = Bags.ItemButtons.Dress
    Bags.ItemButtons.Dress = function() error("dressing failed") end
    assert(not pcall(BagWindow.Refresh), "the refresh must fail here")
    Bags.ItemButtons.Dress = dress
    dressed = {}
    Storage.Bus.Publish("BagsChanged", "me", { 0 })
    runRepaint()
    eq(Shown(), "12 10 7 8 -", "after a refresh that broke, the next change draws everything")
    -- Also when nothing but the refresh itself went wrong, so that the layout is the one of the refresh before it.
    Bags.ItemButtons.Dress = function() error("dressing failed") end
    assert(not pcall(BagWindow.Refresh), "the refresh must fail here")
    Bags.ItemButtons.Dress = dress
    dressed = {}
    Storage.Bus.Publish("BagsChanged", "me", { 0 })
    runRepaint()
    eq(Shown(), "12 10 7 8 -", "after a refresh that broke in the same layout, the next change draws everything")

    ---------------------------------------------------------------------------
    -- The other windows. They keep their cells as well, and show them on buttons that belong to one slot each.
    ---------------------------------------------------------------------------
    local panelButtons, placed, places, cellLists = {}, {}, {}, {}
    Bags.Chassis.CreatePanelButton = function()
        local button = Button()
        panelButtons[#panelButtons + 1] = button
        return button
    end
    local function Place(btn, item, result, slot)
        placed[#placed + 1] = { btn = btn, item = item, result = result, slot = slot }
    end
    Bags.ItemButtons.DressCached = Place
    Bags.ItemButtons.DressGuildLive = function(btn, tab, slot, item, result) Place(btn, item, result, tab .. ":" .. slot) end
    Bags.ItemButtons.CreateGuildLive = function() return Widget() end
    local claim = Bags.GridLayout.ClaimCell
    local shownCells
    Bags.GridLayout.ClaimCell = function(list, index)
        shownCells = list
        cellLists[list] = true
        return claim(list, index)
    end
    local function Click(label, mouseButton)
        for _, button in ipairs(panelButtons) do
            if button._shown and button._label._text == label then return button._onOnClick(button, mouseButton or "LeftButton") end
        end
        error("no button " .. label, 2)
    end
    -- What the last repaint has put where: "item" for each button in order, after checking the grid they stand in.
    local function Placed(columns)
        local out, taken = {}, {}
        local left = placed[1] and placed[1].btn._x or 0
        local top = placed[1] and placed[1].btn._y or 0
        for i, p in ipairs(placed) do
            assert(not taken[p.btn], "every slot has a button of its own")
            taken[p.btn] = true
            assert(p.btn:IsShown(), "a button that was dressed must show")
            eq(p.btn._x - left, ((i - 1) % columns) * 34, "column of cell " .. i)
            eq(top - p.btn._y, math.floor((i - 1) / columns) * 34, "row of cell " .. i)
            out[i] = (p.slot and p.slot .. "=" or "") .. (p.item and p.item.itemID or "-") .. (p.result ~= nil and tostring(p.result):sub(1, 1) or "")
        end
        places, placed = placed, {}
        return table.concat(out, " ")
    end
    local function Tab(name, size, items)
        local tab = { name = name, size = size, slots = {} }
        for slot, itemID in pairs(items) do tab.slots[slot] = Entry(itemID) end
        return tab
    end
    local function Range(from, to)
        local out = {}
        for i = from, to do out[#out + 1] = i end
        return out
    end
    local function Search(text)
        onSearch(text)
        searchTimer()
        runRepaint()
    end
    local function AssertReused(what, repaint, columns)
        local list, cells, buttons = shownCells, {}, {}
        for i, cell in ipairs(list) do cells[i] = cell end
        for i, p in ipairs(places) do buttons[i] = p.btn end
        local before = #cells
        repaint()
        local text = Placed(columns)
        eq(shownCells, list, what .. ": the same list of cells")
        eq(#list, before, what .. ": as many cells")
        for i, cell in ipairs(list) do eq(cell, cells[i], what .. ": the same cell " .. i) end
        for i, p in ipairs(places) do eq(p.btn, buttons[i], what .. ": the same button " .. i) end
        return text
    end
    bagProfile.appearance.columns = 5 -- all tabs in one grid are twice as wide
    dressed = {}

    -- Bank
    Enum.BagIndex = { CharacterBankTab_1 = 6, CharacterBankTab_2 = 7, AccountBankTab_1 = 12, AccountBankTab_2 = 13 }
    Storage.ScanBank = {
        GetBagRange = function(bankType) if bankType == Enum.BankType.Account then return 12, 13 end return 6, 7 end,
        IsCharTab = function(bagID) return bagID == 6 or bagID == 7 end,
    }
    C_Bank = { ShouldUsePlayerBagsInBank = function() return true end }
    Storage.ScanBank.UsesPlayerBags = C_Bank.ShouldUsePlayerBagsInBank
    StaticPopup_Hide = noop
    record.bankTabs = { [6] = Tab("One", 4, { 2, 11, [4] = 12 }), [7] = Tab("Two", 3, { 14, [3] = 16 }) }
    local warband = { tabs = { [12] = Tab("War", 2, { 21, 22 }) } }
    Storage.Store.GetWarband = function() return warband end
    Load("QUI_Bags/bags/views/bank_window.lua", bagNS)
    local BankWindow = Bags.BankWindow
    BankWindow.ShowCached()
    eq(Placed(5), "2 11 - 12", "the first bank tab")
    eq(AssertReused("a bank repaint", BankWindow.Refresh, 5), "2 11 - 12", "the first bank tab again")
    Click("All")
    eq(Placed(10), "2 11 - 12 14 - 16", "all bank tabs")
    eq(#shownCells, 7, "a cell for every slot of all bank tabs")
    record.bankTabs[6].slots[2] = nil
    eq(AssertReused("a bank repaint after a change", runRepaint, 10), "2 - - 12 14 - 16", "an item that left the bank is gone")
    record.bankTabs[6].slots[2] = Entry(11)
    scheduled = 0
    Search("item 1")
    assert(scheduled > 0, "a bank search must ask for a repaint")
    eq(Placed(10), "2f 11t -f 12t 14t -f 16t", "a bank search dims what does not match")
    builds = 0
    Search("item 11")
    Search("item 1")
    placed = {}
    eq(builds, 0, "more keystrokes in the bank build no more details")
    record.bankTabs[7].slots[1] = Entry(24)
    Storage.Bus.Publish("BankChanged", "me", {})
    runRepaint()
    eq(Placed(10), "2f 11t -f 12t 24f -f 16t", "a bank search after a change sees the new item")
    levels["link:24"] = false
    ItemInfo.Invalidate(24)
    Search(">150")
    eq(Placed(10), "2f 11f -f 12f 24f -f 16f", "a bank search by level, with one level missing")
    levels["link:24"] = 200
    ItemInfo.OnItemDataLoadResult(24, true)
    runRepaint()
    eq(Placed(10), "2f 11f -f 12f 24t -f 16f", "a bank search by level once it has arrived")
    Search("")
    eq(Placed(10), "2 11 - 12 24 - 16", "no search, nothing dimmed")
    Click("Two")
    eq(Placed(5), "24 - 16", "the second bank tab")
    eq(#shownCells, 3, "a smaller tab leaves no cells behind")
    Click(BankWindow.BankTypeLabel(Enum.BankType.Account))
    eq(Placed(5), "21 22", "the warband bank")
    eq(#shownCells, 2, "the warband bank leaves no cells behind")
    Storage.Bus.Publish("WarbandChanged")
    warband.tabs[12] = Tab("War", 3, { 23, 22, 21 })
    runRepaint()
    eq(Placed(5), "23 22 21", "a warband tab that has grown")
    Click(BankWindow.BankTypeLabel(Enum.BankType.Character))
    placed = {}
    -- Pages of 88 cells
    record.bankTabs = { [6] = Tab("One", 98, Range(101, 198)), [7] = Tab("Two", 98, Range(201, 298)) }
    Click("All")
    local pageOne = table.concat(Range(101, 188), " ")
    eq(Placed(10), pageOne, "the first page")
    eq(#shownCells, 196, "cells for all pages")
    Click(">")
    eq(Placed(10), table.concat(Range(189, 198), " ") .. " " .. table.concat(Range(201, 278), " "), "the second page, across both tabs")
    Click(">")
    eq(Placed(10), table.concat(Range(279, 298), " "), "the third page")
    eq(AssertReused("a repaint of the third page", BankWindow.Refresh, 10), table.concat(Range(279, 298), " "), "the third page again")
    eq(#places, 20, "only what is left over")
    record.bankTabs[7] = Tab("Two", 2, { 201, 202 })
    runRepaint()
    eq(Placed(10), table.concat(Range(189, 198), " ") .. " 201 202", "a bank that has shrunk shows its last page")
    eq(#shownCells, 100, "and keeps no cells of the page that is gone")
    record.bankTabs[7] = Tab("Two", 98, Range(301, 398))
    runRepaint()
    eq(Placed(10), table.concat(Range(189, 198), " ") .. " " .. table.concat(Range(301, 378), " "), "a bank that has grown again")
    Click("<")
    eq(Placed(10), pageOne, "back to the first page")
    BankWindow.FocusItem(398)
    placed = {}
    BankWindow.Refresh()
    eq(Placed(10), table.concat(Range(379, 398), " "), "the page of the item in focus")
    BankWindow.Hide()

    -- Guild bank, live: a button is told which tab and slot it stands for.
    panelButtons = {}
    local guild = { tabs = { Tab("One", 4, { 2, 11, [4] = 12 }), Tab("Two", 3, { 14, [3] = 16 }) } }
    Storage.Store.GetCurrentGuildKey = function() return "guild" end
    Storage.Store.GetGuild = function() return guild end
    GetNumGuildBankTabs = function() return 2 end
    GetGuildBankTabInfo = function() return "Tab", 1, true end
    GetGuildBankTabCost, QueryGuildBankTab, SetCurrentGuildBankTab, QueryGuildBankLog = noop, noop, noop, noop
    GetGuildBankMoney, GetGuildBankWithdrawMoney = function() return 0 end, function() return 0 end
    CanWithdrawGuildBankMoney, GetNumGuildBankTransactions = noop, function() return 0 end
    Load("QUI_Bags/bags/views/guild_window.lua", bagNS)
    local GuildWindow = Bags.GuildWindow
    GuildWindow.ShowLive()
    eq(Placed(5), "1:1=2 1:2=11 1:3=- 1:4=12", "the first guild tab")
    Click("All")
    eq(Placed(10), "1:1=2 1:2=11 1:3=- 1:4=12 2:1=14 2:2=- 2:3=16", "all guild tabs")
    eq(AssertReused("a guild bank repaint", GuildWindow.Refresh, 10), "1:1=2 1:2=11 1:3=- 1:4=12 2:1=14 2:2=- 2:3=16", "all guild tabs again")
    Search("item 1")
    eq(Placed(10), "1:1=2f 1:2=11t 1:3=-f 1:4=12t 2:1=14t 2:2=-f 2:3=16t", "a guild search dims what does not match")
    builds = 0
    Search("item 11")
    Search("item 1")
    placed = {}
    eq(builds, 0, "more keystrokes in the guild bank build no more details")
    guild.tabs[1].slots[1] = Entry(13)
    Storage.Bus.Publish("GuildChanged", "guild")
    runRepaint()
    eq(Placed(10), "1:1=13t 1:2=11t 1:3=-f 1:4=12t 2:1=14t 2:2=-f 2:3=16t", "a guild search after a change sees the new item")
    Search("")
    placed = {}
    Click("Two")
    eq(Placed(5), "2:1=14 2:2=- 2:3=16", "the second guild tab")
    eq(#shownCells, 3, "a smaller guild tab leaves no cells behind")
    guild.tabs[2] = nil
    runRepaint()
    eq(Placed(5), "1:1=13 1:2=11 1:3=- 1:4=12", "a guild tab that is gone")
    guild.tabs[1] = Tab("One", 6, { [6] = 15 })
    runRepaint()
    eq(Placed(5), "1:1=- 1:2=- 1:3=- 1:4=- 1:5=- 1:6=15", "a guild tab that has grown shows nothing of what was there")
    Click("Logs")
    placed = {}
    Click("Items")
    eq(Placed(5), "1:1=- 1:2=- 1:3=- 1:4=- 1:5=- 1:6=15", "back from the logs")
    guild.tabs[1].size = 0
    runRepaint()
    eq(Placed(5), "", "an empty guild tab")
    eq(#shownCells, 0, "an empty guild tab has no cells")
    lists = 0
    for _ in pairs(cellLists) do lists = lists + 1 end
    eq(lists, 2, "one list of cells for each of the two windows")
    GuildWindow.Hide()
    Bags.GridLayout.ClaimCell = claim

    -- Search everywhere: rows on the screen are used again, and closing it lets the details go.
    record = { bags = { [0] = Tab("Bag", 6, { 1, 10, 11, 12, 20, 33 }) } }
    Storage.Summaries = { WARBAND_OWNER = "warband", GUILD_PREFIX = "guild:" }
    warband, guild = { tabs = { [12] = Tab("War", 2, { 11, 10 }) } }, { tabs = {} }
    Storage.Store.ListCharacters, Storage.Store.ListGuilds = function() return { "me" } end, function() return { "guild" } end
    Storage.Store.GetCharacter = function() return record end
    Load("QUI_Bags/bags/search/everywhere.lua", bagNS)
    Load("QUI_Bags/bags/views/search_window.lua", bagNS)
    local rows, createFrame = {}, CreateFrame
    CreateFrame = function(kind, ...)
        local frame = createFrame(kind, ...)
        if kind == "Button" then rows[#rows + 1] = frame end
        return frame
    end
    local function Rows(text)
        if text then
            onSearch(text)
            searchTimer()
        end
        local out = {}
        for i, row in ipairs(rows) do
            if row:IsShown() then
                eq(row._y, -(i - 1) * 24, "place of row " .. i)
                out[#out + 1] = row._name._text .. " " .. row._total._text:match("%d+$")
            end
        end
        return table.concat(out, ", ")
    end
    Bags.SearchWindow.Show()
    eq(Rows(), "", "nothing to search for")
    Storage.Bus.Publish("BagsChanged", "me", {})
    builds = 0
    eq(Rows("item 1"), "Item 10 2, Item 11 2, Item 1 1, Item 12 1", "what the account has")
    eq(builds, 8, "a first search builds the details of every item")
    local fourRows = { unpack(rows) }
    eq(#fourRows, 4, "a row for each result")
    eq(Rows("item 33"), "Item 33 1", "fewer results")
    eq(Rows("item 1"), "Item 10 2, Item 11 2, Item 1 1, Item 12 1", "more results again")
    eq(#rows, 4, "rows are used again")
    eq(builds, 8, "typing on builds nothing")
    -- A level that arrives, once more.
    levels["link:33"] = false
    ItemInfo.Invalidate(33)
    eq(Rows(">210"), "", "no item of that level")
    levels["link:33"] = 220
    eq(Rows(">210"), "Item 33 1", "an item whose level has arrived without an event")
    ItemInfo.Invalidate(33)
    levels["link:33"] = false
    eq(Rows(">210"), "", "and gone again")
    levels["link:33"] = 220
    ItemInfo.OnItemDataLoadResult(33, true)
    eq(Rows(">210"), "Item 33 1", "an item whose level has arrived with an event")
    -- Closing
    Rows("item 1")
    builds = 0
    Rows("item 1")
    eq(builds, 0, "nothing to build while the window is open")
    weak = setmetatable({ Details.Build(record.bags[0].slots[1]) }, { __mode = "v" })
    windowOpts.onClose(window)
    collectgarbage("collect")
    collectgarbage("collect")
    eq(weak[1], nil, "closing the search must let go of the details it built")
    eq(Rows("item 1"), "Item 10 2, Item 11 2, Item 1 1, Item 12 1", "the same results after it was closed")
    eq(builds, 8, "built anew")
    CreateFrame = createFrame
    print("ok 4: bags")
end

print("PASS perf_20_chat_bags_media_test")
