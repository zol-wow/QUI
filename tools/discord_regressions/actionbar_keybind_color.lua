-- Run from the addon root with Lua. OnEnter forces UpdateAction(true),
-- registering the hovered button for slot range updates even after OnLeave.
local function noop() end
local native = setmetatable({
    ActionBarActionButtonMixin = {}, ActionBarButtonRangeCheckBaseMixin = {},
    RANGE_INDICATOR = "*",
    ACTIONBAR_HOTKEY_FONT_COLOR = { GetRGB = function() return 0.6, 0.6, 0.6 end },
    RED_FONT_COLOR = { GetRGB = function() return 1, 0, 0 end },
}, { __index = _G })
local file = assert(io.open("tests/framexml/Interface/AddOns/Blizzard_ActionBar/Shared/ActionButton.lua"))
local source = file:read("*a")
file:close()
for _, name in ipairs({
    "ActionBarButtonRangeCheckBaseMixin:OnEvent",
    "ActionBarActionButtonMixin:OnEvent",
    "ActionButton_UpdateRangeIndicator",
}) do
    local first = assert(source:find("function " .. name .. "(", 1, true))
    local last = assert(source:find("\nend", first, true))
    local code = source:sub(first, last + 3)
    if setfenv then
        setfenv(assert(loadstring(code)), native)()
    else
        assert(load(code, name, "t", native))()
    end
end

local key = {
    SetText = function(self, text) self.text = text end,
    GetText = function(self) return self.text end,
    SetTextColor = function(self, ...) self.color = table.concat({...}, ",") end,
    SetAlpha = noop, Show = noop, SetFont = noop, ClearAllPoints = noop,
    SetJustifyH = noop, SetWidth = noop, SetPoint = noop,
}
key.SetVertexColor = key.SetTextColor
local function createButton()
    return {
        HotKey = key, OnEvent = native.ActionBarActionButtonMixin.OnEvent,
        SetScript = noop, SetAttribute = noop, RegisterForDrag = noop, RegisterForClicks = noop,
        UpdateState = function(self) self.updated = true end,
    }
end
local settings = { showKeybinds = true, keybindColor = {0, 0.8, 0.7, 0.9}, rangeIndicator = true }
local state = { bindingCommand = "ACTIONBUTTON1" }
local env = setmetatable({
    __declared = {}, SetChunkEnv = noop,
    ActionBarsOwned = { fadeState = {} }, CreateFrame = createButton, GetDB = noop,
    InstallSecureActionFlagRefresh = noop, GetFontSettings = noop, frameState = {},
    GetBindingKey = function() return "Q" end, GetGlobalSettings = function() return settings end,
    GetSafeActionSlot = function() return 1 end, SafeHasAction = function() return true end,
    GetFrameState = function() return state end, GetBarKeyFromButton = function() return "bar1" end,
}, { __index = _G })
local ns = {
    ActionBarsEnv = env, FormatKeybind = function(k) return k end,
    SafeCall = function(_, fn, ...) return pcall(fn, ...) end,
}
for _, part in ipairs({"builder", "skinning", "usability"}) do
    local chunk = assert(loadfile("QUI_ActionBars/actionbars/actionbars_" .. part .. ".lua", "t", env))
    if setfenv then setfenv(chunk, env) end
    chunk("QUI", ns)
end

local button = env.EnsureOwnedActionButton({}, "bar1", "QUI_Bar1Button1", 1)
env.frameState[button] = state
env.UpdateKeybindText(button, settings)
local expected = table.concat(settings.keybindColor, ",")
assert(key.text == "Q" and key.color == expected)

-- Both Blizzard's range dispatcher and QUI's icon tint listener receive the event.
local dispatcher = native.ActionBarButtonRangeCheckBaseMixin
dispatcher.actions = { [1] = { [button] = button } }
env.usabilityState.buttonsBySlot[1] = { [button] = true }
state.tintOverlay = { SetColorTexture = noop, Show = noop, Hide = noop }
local function rangeUpdate(inRange, checksRange, expectedTint)
    dispatcher:OnEvent("ACTION_RANGE_CHECK_UPDATE", 1, inRange, checksRange)
    env.UsabilityCheckFrameOnEvent(nil, "ACTION_RANGE_CHECK_UPDATE", 1, inRange, checksRange)
    assert(key.color == expected, "hover changed keybind from " .. expected .. " to " .. key.color)
    assert(state.tinted == expectedTint, "range tint must still follow the target")
end
rangeUpdate(false, false, nil)
rangeUpdate(false, true, "range")
rangeUpdate(true, true, nil)
button:OnEvent("ACTIONBAR_UPDATE_STATE")
assert(button.updated, "unrelated template events must still run")
print("OK: action bar keybind color survives hover and range changes")
