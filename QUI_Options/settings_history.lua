-- Session history for database-backed controls in the main settings window.
-- Keep data, never setter closures. A page may be rebuilt between edit and undo.
local _, ns = ...
local GUI, Helpers = QUI.GUI, ns.Helpers
local History = {}
GUI.SettingsHistory = History

local LIMIT = 50
local undo, redo = {}, {}
local generation, replaying = 0, false
local owner = setmetatable({}, { __mode = "v" })
local gesture
local Edit = {}
Edit.__index = Edit

local function Changed(message)
    local frame = GUI.MainFrame
    if frame and frame._updateSettingsHistory then frame._updateSettingsHistory(message) end
end

function History.Reset()
    generation = generation + 1
    undo, redo, gesture = {}, {}, nil
    Changed()
end

local function Readable(value)
    return not Helpers.IsSecretValue(value) and type(value) == "table" and Helpers.CanAccessTable(value)
end

local function CurrentDB()
    local db = QUI.db
    if not db or not db.GetCurrentProfile or not Readable(db.profile) then return end
    local name = db:GetCurrentProfile()
    if Helpers.IsSecretValue(name) or type(name) ~= "string" then return end
    if owner.db ~= db and db.RegisterCallback then
        db.RegisterCallback(History, "OnProfileChanged", History.Reset)
        db.RegisterCallback(History, "OnProfileCopied", History.Reset)
        db.RegisterCallback(History, "OnProfileReset", History.Reset)
    end
    if owner.db ~= db or owner.profile ~= db.profile or owner.name ~= name then
        owner.db, owner.profile, owner.name = db, db.profile, name
        History.Reset()
    end
    return db
end

local function ValidKey(key)
    return not Helpers.IsSecretValue(key) and (type(key) == "string" or type(key) == "number")
end

-- Preserve absence (including inherited values), false and the exact RGB/RGBA
-- shape. Never capture an arbitrary table, client object or unreadable value.
local INVALID = {}
local function Copy(value)
    if Helpers.IsSecretValue(value) then return INVALID end
    if value == nil or type(value) == "boolean" or type(value) == "string" or type(value) == "number" then
        return value
    end
    if not Readable(value) then return INVALID end
    local color = {}
    for k, v in pairs(value) do
        if not ValidKey(k) or type(k) ~= "number" or k < 1 or k > 4 or k % 1 ~= 0
            or Helpers.IsSecretValue(v) or type(v) ~= "number" then return INVALID end
        color[k] = v
    end
    if color[1] and color[2] and color[3] then return color end
    return INVALID
end

local function Same(a, b)
    if a == INVALID or b == INVALID then return false end
    if type(a) ~= "table" or type(b) ~= "table" then return a == b end
    return a[1] == b[1] and a[2] == b[2] and a[3] == b[3] and a[4] == b[4]
end

local function Resolve(db, path)
    local node = db
    for _, key in ipairs(path) do
        node = rawget(node, key)
        if not Readable(node) then return end
    end
    return node
end

-- Most bindings already have a pin path. Numeric indices, literal dots and
-- non-pinnable controls need an exact path with the original key types.
local function Find(node, target, path, seen)
    if not Readable(node) or seen[node] or #path > 16 then return end
    if node == target then return path end
    seen[node] = true
    for key, child in pairs(node) do
        if ValidKey(key) and key ~= "_migrationBackup" and type(child) == "table" then
            path[#path + 1] = key
            if Find(child, target, path, seen) then return path end
            path[#path] = nil
        end
    end
end

local function BindingPath(db, target, binding)
    if binding and type(binding.path) == "string" then
        local path = { "profile" }
        for part in binding.path:gmatch("([^.]+)%.") do path[#path + 1] = part end
        if Resolve(db, path) == target then return path end
    end
    for _, root in ipairs({ "profile", "char", "global" }) do
        local path = Find(rawget(db, root), target, { root }, {})
        if path then return path end
    end
end

local function Pin(path)
    local pins = ns.Settings.Pins
    if path and pins and pins.GetEntry then return pins:GetEntry(path, QUI.db) end
end

function Edit:Target()
    local db = CurrentDB()
    if not db or self.generation ~= generation then return end
    local target = Resolve(db, self.path)
    if not target or target ~= self.refs.target then return end
    local pin = Pin(self.pinPath)
    if pin ~= self.refs.pin or (self.pinned and not pin) or (pin and pin.disabled) then return end
    return target, pin
end

-- A toggle or dropdown callback can synchronously adjust neighboring fields,
-- e.g. switching an anchor also clears both offsets. Only keep changed leaves.
local function Scalars(target)
    local values = {}
    for key, value in pairs(target) do
        if ValidKey(key) then
            if Helpers.IsSecretValue(value) or type(value) == "table" then
                values[key] = INVALID
            else
                values[key] = Copy(value)
            end
        end
    end
    return values
end

function History.Begin(widget, linked)
    if replaying or gesture or InCombatLockdown() or widget._quiModuleFeatureId
        or widget._quiBeginFormEdit then return end
    local target, key = widget._syncDBTable, widget._syncDBKey
    if not ValidKey(key) or not Readable(target) or not GUI.MainFrame or not GUI.MainFrame:IsShown()
        or not GUI.Tooltip:IsPanelAnchor(widget) then return end
    local db = CurrentDB()
    if not db then return end
    local binding = widget._quiPinBinding
    -- Cache the lookup even for local preview and filter controls. In particular,
    -- a live text field must not walk the database on every keystroke.
    local path = widget._historyPath
    if path == nil then
        path = BindingPath(db, target, binding)
        widget._historyPath = path or false
    end
    if not path or Resolve(db, path) ~= target then return end
    local before = Copy(rawget(target, key))
    if before == INVALID then return end
    local prefix = path[1] == "profile" and (#path > 1 and table.concat(path, ".", 2) .. "." or "") or nil
    local pinPath = binding and binding.path or prefix and prefix .. key
    local pin = Pin(pinPath)
    if pin and (pin.disabled or not binding or not Same(Copy(pin.value), before)) then return end
    local parent = widget:GetParent()
    local label = widget._widgetLabel
    if not Helpers.IsSecretValue(label) and label == nil and parent then label = parent._widgetLabel end
    if not Helpers.IsSecretValue(label) and label == nil and binding then label = binding.label end
    if Helpers.IsSecretValue(label) or type(label) ~= "string" or label == "" then label = tostring(key) end
    return setmetatable({
        generation = generation, path = path, key = key, label = label,
        refs = setmetatable({ target = target, pin = pin, widget = widget }, { __mode = "v" }),
        prefix = prefix, pinPath = pinPath, pinned = pin ~= nil,
        before = before, neighbors = linked and Scalars(target) or nil,
        provider = widget._providerSyncContext and widget._providerSyncContext.providerKey,
    }, Edit)
end

function Edit:Matches(expected)
    local target, pin = self:Target()
    if not target or not Same(Copy(rawget(target, self.key)), expected)
        or (pin and not Same(Copy(pin.value), expected)) then return end
    return target, pin
end

local function RefreshRuntime(edit, target)
    local source = GUI:RefreshFormBinding(target, edit.key, edit.refs.widget)
    for key in pairs(edit.linked or {}) do GUI:RefreshFormBinding(target, key) end
    local applied
    if source then
        if source.swatch then
            applied = ns.SafeCall("bulkhead", source._historyOnChange, source.GetColor())
        else
            local value = GUI:GetFormValue(target, edit.key)
            if value == nil and source.editBox then value = source.GetValue() end
            applied = ns.SafeCall("bulkhead", source._historyOnChange, value)
        end
    end
    -- A provider may have torn the original editor down. Never invoke a
    -- detached handler. Refresh registered runtime consumers and the provider.
    if (not applied or source._historySearch) and ns.Registry then ns.Registry:RefreshAll() end
    if edit.provider then
        ns.Settings.RenderAdapters.NotifyProviderChanged(edit.provider, { structural = true })
    end
end

-- Drag previews and cancelling a picker can outlive the options window
-- when combat starts. Only refresh if the same edit is still in effect.
function Edit:RefreshAfterCombat(expected)
    _G.EventUtil.RegisterOnceFrameEventAndCallback("PLAYER_REGEN_ENABLED", function()
        local target = self:Matches(expected)
        if target and not InCombatLockdown() then
            ns.SafeCall("bulkhead", RefreshRuntime, self, target)
        end
    end)
end

function Edit:Finish(group)
    if gesture == self then gesture = nil end
    local target, pin = self:Target()
    self.after = target and Copy(rawget(target, self.key))
    if not target or self.after == INVALID or Same(self.before, self.after)
        or (self.picker and not Same(self.expected, self.after))
        or (pin and not Same(Copy(pin.value), self.after)) then
        Changed()
        return
    end
    if self.neighbors then
        local old, new = self.neighbors, Scalars(target)
        self.neighbors = nil
        self.linked = {}
        for key, value in pairs(old) do
            if key ~= self.key and value ~= INVALID and new[key] ~= INVALID and value ~= new[key] then
                self.linked[key] = { before = value, after = new[key] }
            end
        end
        for key, value in pairs(new) do
            if key ~= self.key and old[key] == nil and value ~= INVALID then
                self.linked[key] = { after = value }
            end
        end
    end
    local last = undo[#undo]
    if group and last and last.group == group and #redo == 0 and Same(last.after, self.before) then
        last.after = self.after
        if Same(last.before, last.after) then table.remove(undo) end
    else
        self.group = group
        undo[#undo + 1] = self
        if #undo > LIMIT then table.remove(undo, 1) end
    end
    redo = {}
    if InCombatLockdown() then self:RefreshAfterCombat(self.after) end
    Changed()
end

local pickerHooked
function History.BeginGesture(widget, picker)
    local edit = History.Begin(widget)
    if not edit then return end
    gesture = edit
    Changed()
    if picker then
        edit.picker = true
        edit.expected = edit.before
        if not pickerHooked then
            pickerHooked = true
            picker:HookScript("OnHide", function()
                local current = gesture
                -- Forever hides before calling the final swatch or cancel handler.
                if current and current.picker then
                    C_Timer.After(0, function()
                        if gesture == current then current:Finish() end
                    end)
                end
            end)
        end
    end
    return edit
end

function Edit:PreviewColor(r, g, b, a)
    if gesture ~= self or not self:Matches(self.expected) then return false end
    self.expected = { r, g, b, a }
    return true
end

function Edit:RestoreColor(cancel)
    if gesture ~= self then return end
    local target, pin = self:Matches(self.expected)
    if target and not Same(self.expected, self.before) then
        self.expected = self.before
        rawset(target, self.key, Copy(self.before))
        if pin then ns.Settings.Pins:UpdatePinnedValue(self.pinPath, Copy(self.before)) end
        if InCombatLockdown() then
            self:RefreshAfterCombat(self.before)
        else
            RefreshRuntime(self, target)
        end
    end
    if cancel then
        gesture = nil
        Changed()
    end
end

local function Apply(edit, from, to)
    local target, pin = edit:Matches(edit[from])
    if not target then return false end
    for key, delta in pairs(edit.linked or {}) do
        if not Same(Copy(rawget(target, key)), delta[from]) or (edit.prefix and Pin(edit.prefix .. key)) then
            return false
        end
    end
    rawset(target, edit.key, Copy(edit[to]))
    for key, delta in pairs(edit.linked or {}) do rawset(target, key, delta[to]) end
    if pin and not ns.Settings.Pins:UpdatePinnedValue(edit.pinPath, Copy(edit[to])) then
        rawset(target, edit.key, Copy(edit[from]))
        for key, delta in pairs(edit.linked or {}) do rawset(target, key, delta[from]) end
        return false
    end
    RefreshRuntime(edit, target)
    return true
end

function History.Replay(forward)
    if replaying or gesture or InCombatLockdown() or not CurrentDB() then return false end
    local source, destination = undo, redo
    local from, to = "after", "before"
    if forward then source, destination, from, to = redo, undo, "before", "after" end
    local edit = source[#source]
    if not edit then
        Changed(forward and ns.L["Nothing to redo"] or ns.L["Nothing to undo"])
        return false
    end
    replaying = true
    local ok, applied = ns.SafeCall("bulkhead", Apply, edit, from, to)
    replaying = false
    if generation ~= edit.generation then return false end
    table.remove(source)
    if not ok or not applied then
        Changed(ns.L["Skipped a changed or unavailable setting."])
        return false
    end
    destination[#destination + 1] = edit
    Changed((forward and ns.L["Redid %s"] or ns.L["Undid %s"]):format(edit.label))
    return true
end

function History.Attach(frame)
    if frame._updateSettingsHistory then return end
    CurrentDB()
    local footer = frame.footerBar
    local function Tooltip(forward)
        return function(tip)
            local stack = forward and redo or undo
            local edit = stack[#stack]
            tip:AddTitle(forward and ns.L["Redo (Ctrl+Shift+Z or Ctrl+Y)"] or ns.L["Undo (Ctrl+Z)"])
            if edit then
                tip:AddLine(edit.label)
            else
                tip:AddLine(forward and ns.L["Nothing to redo"] or ns.L["Nothing to undo"])
            end
            tip:AddLine(ns.L["Keeps the last 50 settings edits across pages until you reload, switch, copy, reset or import a profile."])
            tip:AddLine(ns.L["Applies to saved form values. Module switches, previews and custom actions are excluded."])
        end
    end
    local function Run(forward)
        if InCombatLockdown() then return end
        local focus = GetCurrentKeyBoardFocus and GetCurrentKeyBoardFocus()
        if not Helpers.IsSecretValue(focus) and focus and GUI.Tooltip:IsPanelAnchor(focus) then focus:ClearFocus() end
        History.Replay(forward)
    end
    local back = GUI:CreateButton(footer, ns.L["Undo"], 0, 22, function() Run(false) end, "ghost", Tooltip(false))
    local nextEdit = GUI:CreateButton(footer, ns.L["Redo"], 0, 22, function() Run(true) end, "ghost", Tooltip(true))
    back:SetPoint("LEFT", frame._footerReloadBtn, "RIGHT", 12, 0)
    nextEdit:SetPoint("LEFT", back, "RIGHT", 6, 0)
    local status = GUI:CreateLabel(footer, "", 11, GUI.Colors.textMuted)
    status:SetPoint("LEFT", nextEdit, "RIGHT", 10, 0)
    status:SetJustifyH("LEFT")
    status:SetWordWrap(false)
    local function Resize()
        -- Leave the right-hand layout action its own space on narrow panels.
        local width = footer:GetWidth() - frame._footerReloadBtn:GetWidth() - back:GetWidth() - nextEdit:GetWidth() - 230
        status:SetWidth(math.max(1, width))
        status:SetShown(width > 60)
    end
    footer:HookScript("OnSizeChanged", Resize)
    Resize()
    frame._updateSettingsHistory = function(message)
        back:SetEnabled(not gesture and #undo > 0)
        nextEdit:SetEnabled(not gesture and #redo > 0)
        status:SetText(message or "")
    end
    frame._updateSettingsHistory()
end
