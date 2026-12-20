local _, ns = ...
local Names = {}
ns.QUI_GroupFrameNicknames = Names

local IsSecretValue = ns.Helpers.IsSecretValue
local Fold = ns.Helpers.FoldUTF8

function Names.Settings()
    local char = QUI and QUI.db and QUI.db.char
    local settings = char and char.groupFrameNicknames
    if type(settings) == "table" then return settings end
end

-- Lua 5.1 has no UTF-8 decoder. Reject malformed, overlong and non-scalar
-- sequences before counting characters or handing text to a font string.
local function ReadCharacter(text, index)
    local lead = text:byte(index)
    if lead < 0x80 then return lead, index + 1 end
    if lead < 0xC2 or lead > 0xF4 then return end
    local size = lead < 0xE0 and 2 or lead < 0xF0 and 3 or 4
    local code = lead % (2 ^ (7 - size))
    for i = index + 1, index + size - 1 do
        local byte = text:byte(i)
        if not byte or byte < 0x80 or byte > 0xBF then return end
        code = code * 64 + byte - 0x80
    end
    if (size == 3 and code < 0x800) or (size == 4 and code < 0x10000)
        or (code >= 0xD800 and code <= 0xDFFF) or code > 0x10FFFF then return end
    return code, index + size
end

-- Keep the wire format plain. In particular there are no markup escapes,
-- invisible direction changes, control codes or list delimiters.
local function IsNameCharacter(code)
    return (code >= 48 and code <= 57) or (code >= 65 and code <= 90) or (code >= 97 and code <= 122)
        or (code >= 0xC0 and code <= 0x2AF)
        or (code >= 0x370 and code <= 0x52F)
        or (code >= 0x590 and code <= 0x5FF)
        or (code >= 0x620 and code <= 0x6D3)
        or (code >= 0x900 and code <= 0x97F)
        or (code >= 0xE01 and code <= 0xE5B)
        or (code >= 0x1E00 and code <= 0x1FFF)
        or (code >= 0x3041 and code <= 0x30FF)
        or (code >= 0x3400 and code <= 0x9FFF)
        or (code >= 0xAC00 and code <= 0xD7A3)
        or (code >= 0x20000 and code <= 0x323AF)
end

function Names.Validate(text)
    if IsSecretValue(text) then return nil end -- @secret-policy: reject-secret-value
    if type(text) ~= "string" or #text == 0 or #text > 64 then return nil end
    local index, count, hasName = 1, 0, false
    while index <= #text do
        local code, nextIndex = ReadCharacter(text, index)
        if not code or count == 16 then return nil end
        if IsNameCharacter(code) then
            hasName = true
        elseif code == 32 then
            if index == 1 or index == #text or text:byte(index - 1) == 32 then return nil end
        elseif code ~= 39 and code ~= 45 and code ~= 95 then
            return nil
        end
        count, index = count + 1, nextIndex
    end
    if hasName then return text end
end

function Names.OverrideKey(name, realm)
    if not realm then return Fold(name) end
    return Fold(name .. "-" .. realm:gsub("[%s%-']", ""))
end

function Names.ParseOverrides(text)
    if IsSecretValue(text) then return nil end -- @secret-policy: reject-secret-value
    if type(text) ~= "string" or #text > 4096 or text:find("[%c|]") then return nil end
    local result = {}
    if text == "" then return result end
    for entry in (text .. ","):gmatch("([^,]*),") do
        local owner, label = entry:match("^([^=]+)=([^=]+)$")
        if not owner then return nil end
        owner, label = strtrim(owner), strtrim(label)
        if owner == "" or #owner > 128 or not Names.Validate(label) then return nil end
        local name, realm = owner:match("^([^-]+)%-(.+)$")
        result[Names.OverrideKey(name or owner, realm)] = label
    end
    return result
end

function Names.Preview(label, isSelf, maxLength)
    local settings = isSelf and Names.Settings()
    local personal = settings and Names.Validate(settings.personal)
    return ns.Helpers.TruncateUTF8(personal or label, maxLength)
end

-- Search reconstructs form fields from serialized options, so its validator
-- must be available even when the group frames module has not loaded.
ns.FormEditValidators = ns.FormEditValidators or {}
function ns.FormEditValidators.groupFrameNickname(key, value)
    if value == "" then return true end
    if key == "personal" then
        if Names.Validate(value) then return true end
        return false, ns.L["Invalid nickname. Use 1 to 16 characters without markup or leading, trailing or repeated spaces."]
    end
    if Names.ParseOverrides(value) then return true end
    return false, ns.L["Invalid local nicknames. Enter comma-separated Name-Realm=Nickname pairs with up to 16 characters per nickname."]
end
