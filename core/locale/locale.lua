local _, ns = ...

local rawset = rawset
local type = type

local data = ns.LocaleData or {}
ns.LocaleData = data

local function IdentityIndex(_, key)
    return key
end

local L = setmetatable({}, {
    _quiIdentityLocale = true,
    _quiIdentityIndex = IdentityIndex,
    __index = IdentityIndex,
})
ns.L = L

local function ApplyOverlay(keysArray, valuesArray)
    if type(keysArray) ~= "table" or type(valuesArray) ~= "table" then
        return 0
    end
    local applied = 0
    for index = 1, #keysArray do
        local key = keysArray[index]
        local value = valuesArray[index]
        if key ~= nil and value ~= nil then
            rawset(L, key, value)
            applied = applied + 1
        end
    end
    return applied
end

data.ApplyOverlay = ApplyOverlay

if data.keys and data.active then
    ApplyOverlay(data.keys, data.active)
end
data.keys = nil
data.active = nil
