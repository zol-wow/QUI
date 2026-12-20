local _, ns = ...

local Finder = {}
ns.GroupFinder = Finder

-- Only these symbols can be read. All numbers count present players unless
-- the field describes an opening, the leader or the listing itself.
local allClasses = {
    "DEATHKNIGHT", "DEMONHUNTER", "DRUID", "EVOKER", "HUNTER", "MAGE",
    "MONK", "PALADIN", "PRIEST", "ROGUE", "SHAMAN", "WARLOCK", "WARRIOR",
}
-- Keep imported expressions valid across clients, but only query the active roster.
Finder.classes = ns.Client and ns.Client.isForever and {
    "DRUID", "HUNTER", "MAGE", "PALADIN", "PRIEST", "ROGUE", "SHAMAN", "WARLOCK", "WARRIOR",
} or allClasses
local fields = {
    tank = true, healer = true, dps = true, members = true,
    opentank = true, openhealer = true, opendps = true,
    rating = true, required = true, pvp = true, ilvl = true, age = true,
    hasbl = true, hasbr = true,
}
for _, class in ipairs(allClasses) do fields[class:lower()] = true end

local compare = {
    ["="]  = function(a, b) return a == b end,
    ["=="] = function(a, b) return a == b end,
    ["!="] = function(a, b) return a ~= b end,
    ["~="] = function(a, b) return a ~= b end,
    ["<"]  = function(a, b) return a < b end,
    ["<="] = function(a, b) return a <= b end,
    [">"]  = function(a, b) return a > b end,
    [">="] = function(a, b) return a >= b end,
}

local function Tokenize(source)
    if type(source) ~= "string" or #source > 256 then return end
    source = source:lower()
    local tokens, pos = {}, 1
    while pos <= #source do
        local word = source:match("^%s+", pos) or source:match("^[a-z]+", pos)
            or source:match("^%d+", pos) or source:match("^[<>=!~]=?", pos)
            or source:match("^[()]", pos)
        if not word then return end
        if not word:match("^%s") then
            if #tokens >= 80 then return end
            tokens[#tokens + 1] = word
        end
        pos = pos + #word
    end
    return tokens
end

-- Unknown (nil) stays unknown under NOT. A missing score or a hidden class
-- must never turn into evidence that a group lacks something.
local function Both(left, right)
    if left == false or right == false then return false end
    if left and right then return true end
    return nil
end

local function Either(left, right)
    if left or right then return true end
    if left == false and right == false then return false end
    return nil
end

local function Join(test, left, right)
    return function(data) return test(left(data), right(data)) end
end

local function MatchAll() return true end

-- Grammar, lowest precedence first: OR, AND, NOT, parenthesized
-- expressions and field [comparison unsigned-integer]. No Lua evaluation.
function Finder.Parse(source)
    local tokens = Tokenize(source)
    if not tokens then return end
    if #tokens == 0 then return MatchAll end
    local pos = 1
    local function Take(word)
        if tokens[pos] == word then
            pos = pos + 1
            return true
        end
    end

    local ParseOr
    local function ParseTerm(depth)
        if depth > 12 then return end
        if Take("not") then
            local inner = ParseTerm(depth + 1)
            if not inner then return end
            return function(data)
                local value = inner(data)
                if value ~= nil then return not value end
                return nil
            end
        elseif Take("(") then
            local inner = ParseOr(depth + 1)
            if Take(")") then return inner end
            return
        end
        local field = tokens[pos]
        if not fields[field] then return end
        pos = pos + 1
        local op, value = compare[tokens[pos]], 0
        if op then
            local number = tokens[pos + 1]
            if not number or #number > 6 or not number:match("^%d+$") then return end
            value = tonumber(number)
            pos = pos + 2
        else
            op = compare[">"]
        end
        return function(data)
            local actual = data[field]
            if actual ~= nil then return op(actual, value) end
            return nil
        end
    end

    local function ParseAnd(depth)
        local left = ParseTerm(depth)
        while left and Take("and") do
            local right = ParseTerm(depth)
            if not right then return end
            left = Join(Both, left, right)
        end
        return left
    end

    ParseOr = function(depth)
        local left = ParseAnd(depth)
        while left and Take("or") do
            local right = ParseAnd(depth)
            if not right then return end
            left = Join(Either, left, right)
        end
        return left
    end

    local result = ParseOr(0)
    if pos > #tokens then return result end
end

function Finder.Limit(value, maximum)
    if type(value) == "number" and value >= 0 and value <= maximum then return value end
    return 0
end

function Finder.Filter(cfg)
    local expression = Finder.Parse(cfg.expression or "")
    if not expression then return end
    local rating = Finder.Limit(cfg.minRating, 5000)
    local ilvl = Finder.Limit(cfg.maxItemLevel, 1000)
    local age = Finder.Limit(cfg.maxAge, 120) * 60
    return function(data)
        local match = expression(data)
        if rating > 0 then match = Both(match, data.rating and data.rating >= rating) end
        if ilvl > 0 then match = Both(match, data.ilvl and data.ilvl <= ilvl) end
        if age > 0 then match = Both(match, data.age and data.age <= age) end
        if cfg.requireBL == true then match = Both(match, data.hasbl and data.hasbl > 0) end
        if cfg.requireBR == true then match = Both(match, data.hasbr and data.hasbr > 0) end
        return match
    end
end
