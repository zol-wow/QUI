local _, ns = ...
local Helpers = ns.Helpers
local forever = ns.Client and ns.Client.isForever
local spells = {}
local byClass = {}
local tracker = { spells = spells }
ns.PartyInterrupts = tracker

-- A spellbook rank or Command Demon cast and its pet cast share a timer.
local function Add(class, seconds, id, ...)
    local spell = { class = class, seconds = seconds, id = id, ids = { id, ... } }
    for _, alias in ipairs(spell.ids) do spells[alias] = spell end
    local list = byClass[class] or {}
    list[#list + 1] = spell
    byClass[class] = list
    return spell
end

if forever then
    Add("ROGUE", 10, 1766, 1767, 1768, 1769)
    Add("WARRIOR", 10, 6552, 6554)
    Add("WARRIOR", 12, 72, 1671, 1672)
    Add("MAGE", 30, 2139)
    Add("PRIEST", 45, 15487)
    Add("SHAMAN", 6, 8042, 8044, 8045, 8046, 10412, 10413, 10414)
    Add("WARLOCK", 30, 19647, 19244).pet = true
else
    Add("ROGUE", 15, 1766)
    Add("WARRIOR", 15, 6552)
    Add("WARRIOR", 90, 386071).extra = true
    Add("MAGE", 25, 2139)
    Add("SHAMAN", 12, 57994)
    Add("DRUID", 15, 106839)
    Add("DRUID", 60, 78675)
    Add("DEATHKNIGHT", 15, 47528)
    Add("PALADIN", 15, 96231)
    Add("DEMONHUNTER", 15, 183752)
    Add("MONK", 15, 116705)
    Add("PRIEST", 30, 15487)
    Add("HUNTER", 24, 147362)
    Add("HUNTER", 15, 187707)
    Add("WARLOCK", 24, 19647, 119910).pet = true
    Add("WARLOCK", 30, 89766, 119914).pet = true
    Add("WARLOCK", 24, 132409)
    Add("EVOKER", 20, 351338)
end

local function Plain(value)
    value = Helpers.SafeValue(value)
    if type(value) == "table" and not Helpers.CanAccessTable(value) then return nil end
    return value
end
tracker.Plain = Plain

local function Read(fn, ...)
    if not fn then return nil end
    local ok, value = ns.SafeCall("secret-probe", fn, ...)
    if ok then return Plain(value) end
end
tracker.Read = Read

local function Known(id, pet)
    -- Command Demon and Sacrifice can be present as player spellbook
    -- overrides without being learned spells. Keep pet and talent checks exact.
    if not pet and spells[id] and spells[id].class == "WARLOCK"
        and C_SpellBook and C_SpellBook.IsSpellKnownOrInSpellBook then
        return Read(C_SpellBook.IsSpellKnownOrInSpellBook, id)
    end
    if C_SpellBook and C_SpellBook.IsSpellKnown then
        local banks = Enum and Enum.SpellBookSpellBank
        if not pet then return Read(C_SpellBook.IsSpellKnown, id) end
        if banks then return Read(C_SpellBook.IsSpellKnown, id, banks.Pet) end
    end
    return Read(IsSpellKnown, id, pet == true)
end
tracker.Known = Known

-- Spell Lock and Axe Toss are in the pet bank. A general spell query can
-- resolve to a different action when the active pet or its rank changes.
function tracker.PetSlot(id)
    local book = C_SpellBook
    local bank = Enum and Enum.SpellBookSpellBank and Enum.SpellBookSpellBank.Pet
    if not bank or not book or not book.FindSpellBookSlotForSpell then return end
    local ok, index, found = ns.SafeCall("secret-probe", book.FindSpellBookSlotForSpell, id)
    if ok and Plain(found) == bank then return Plain(index), bank end
end

local modifiers = { MAGE = 382297, DEATHKNIGHT = 378848, EVOKER = 412713 }
local excluded = { [65] = true, [105] = true, [256] = true, [257] = true, [270] = true, [1468] = true }

-- Read the existing inspect result only during the matching INSPECT_READY.
-- Never start an inspect, clear someone else's result, or poll talent trees.
local function InspectedTalent(id)
    local traits = C_Traits
    local config = Constants and Constants.TraitConsts and Constants.TraitConsts.INSPECT_TRAIT_CONFIG_ID
    if not config or not traits or Read(traits.HasValidInspectData) ~= true then return end
    local info = Read(traits.GetConfigInfo, config)
    local trees = info and Plain(info.treeIDs)
    if not trees then return end
    for _, tree in ipairs(trees) do
        local nodes = Plain(tree) and Read(traits.GetTreeNodes, tree)
        if nodes then
            for _, nodeID in ipairs(nodes) do
                local node = Plain(nodeID) and Read(traits.GetNodeInfo, config, nodeID)
                local active = node and Plain(node.activeEntry)
                if active and (Plain(node.activeRank) or 0) > 0 and Plain(active.entryID) then
                    local entry = Read(traits.GetEntryInfo, config, active.entryID)
                    local def = entry and Plain(entry.definitionID) and Read(traits.GetDefinitionInfo, entry.definitionID)
                    if def and Plain(def.spellID) == id then return true end
                end
            end
        end
    end
end

function tracker.UpdateBuild(member, inspected)
    if forever then return end
    local spec = C_SpecializationInfo
    local talent = modifiers[member.class]
    if member.unit == "player" then
        local index = Read(spec and spec.GetSpecialization or GetSpecialization)
        member.spec = index and Read(spec and spec.GetSpecializationInfo or GetSpecializationInfo, index)
        member.modifier = talent and Known(talent)
    elseif inspected or not member.spec then
        local id = Read(spec and spec.GetInspectSpecialization or GetInspectSpecialization, member.unit)
        -- A specialization change can arrive before the inspect cache
        -- catches up. Accept a different ID or a fresh matching inspect.
        if id and id > 0 and (inspected or id ~= member.staleSpec) then
            if member.spec and member.spec ~= id then member.modifier = nil end
            member.spec, member.staleSpec = id, nil
        end
        if inspected and talent then member.modifier = InspectedTalent(talent) end
    end
end

-- A class/spec hint can choose the icon for an unknown row. It cannot
-- establish that the member actually learned or can use that spell.
function tracker.Suggest(member)
    local list = byClass[member.class]
    if not list then return nil, nil, true end
    if member.unit == "player" then
        -- Both warrior interrupts can be learned together on Forever.
        -- Keep the observed spell and rank while it remains in the book.
        local row = member.primary
        if forever and row and row.knownID and not row.spell.pet and Known(row.knownID) == true then
            return row.spell, row.knownID, false
        end
        local unknown = false
        for _, spell in ipairs(list) do
            if not spell.extra and (not spell.pet or member.petGUID) then
                for _, id in ipairs(spell.ids) do
                    local pet = spell.pet and (id == 19647 or id == 19244 or id == 89766)
                    local known = Known(id, pet)
                    if known == true then return spell, id, false, pet end
                    if known == nil then unknown = true end
                end
            end
        end
        return nil, nil, not unknown
    end
    if excluded[member.spec] then return nil, nil, true end
    if #list == 1 or list[2].extra then return list[1] end
    if member.class == "HUNTER" then
        if member.spec == 255 then return spells[187707] end
        if member.spec == 253 or member.spec == 254 then return spells[147362] end
    elseif member.class == "DRUID" then
        if member.spec == 102 then return spells[78675] end
        if member.spec == 103 or member.spec == 104 then return spells[106839] end
    end
end

function tracker.Duration(member, spell, interrupted)
    if spell.id == 57994 and member.spec ~= 262 and member.spec ~= 263 then
        -- Use the longer estimate until the specialization is known.
        return 30
    end
    if member.modifier then
        if spell.id == 2139 then return 20 end -- Quick Witted
        if spell.id == 351338 then return 18 end -- Interwoven Threads
        if spell.id == 47528 and interrupted then return 12 end -- Coldthirst
    end
    return spell.seconds
end
