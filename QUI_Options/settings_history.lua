-- Session history for database-backed controls in the main settings window.
-- A page may be rebuilt between edit and undo. Never retain widget setters.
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

-- Some controls own a fixed set of fields. Use a page-independent refresh
-- so replay and picker cancellation work even after the panel is rebuilt.
local compounds = {}
function History.RegisterCompound(path, fields, refresh, apply)
    compounds[path] = { fields = fields, refresh = refresh, apply = apply }
end

function History.ApplySearch(descriptor)
    local path = descriptor.dbPath and descriptor.dbPath:match("^profile%.(.+)$")
    local compound = path and type(descriptor.dbKey) == "string" and compounds[path .. "." .. descriptor.dbKey]
    if compound and compound.apply then
        return ns.SafeCall("bulkhead", compound.apply, GUI:ResolveSearchDBTable(descriptor.dbPath))
    end
end

-- Resolve storage on every edit since scope switches can redirect writes.
-- The binding is shared across page builds and must not capture its owner.
local proxies = setmetatable({}, { __mode = "k" })
function History.RegisterProxy(proxy, ownerTable, binding, child, anchor)
    proxies[proxy] = { owner = ownerTable, binding = binding, child = child, anchor = anchor }
end

local function Changed(message)
    local frame = GUI.MainFrame
    if frame and frame._updateSettingsHistory then frame._updateSettingsHistory(message) end
end

-- A visible editor with its own stack owns both shortcuts, even at the
-- end of that stack. Cached, hidden editors must release them.
local activeEditor, externalEditor
local function CurrentEditor()
    if activeEditor and activeEditor.pins then return end
    return activeEditor or externalEditor
end

function History.BindEditor(host, replay, footerHistory)
    local editor = { replay = replay, footer = footerHistory }
    local function Activate()
        if not GUI.Tooltip:IsPanelAnchor(host) then return end
        externalEditor, activeEditor, editor.pins = nil, editor, false
        if footerHistory then footerHistory.onChanged = Changed end
        Changed()
    end
    host:HookScript("OnShow", Activate)
    host:HookScript("OnHide", function()
        if activeEditor ~= editor then return end
        activeEditor = nil
        if footerHistory and footerHistory.onChanged == Changed then footerHistory.onChanged = nil end
        Changed()
    end)
    if host:IsVisible() then Activate() end
end

function History.Reset()
    generation = generation + 1
    undo, redo, gesture, externalEditor = {}, {}, nil, nil
    if activeEditor then activeEditor.pins = false end
    if GUI.InvalidateSearchDBPathCache then
        GUI:InvalidateSearchDBPathCache()
    end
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
-- shape. Only the breakpoint binding accepts shorter numeric lists.
local INVALID = {}
local function Copy(value, vector)
    if Helpers.IsSecretValue(value) then return INVALID end
    if value == nil or type(value) == "boolean" or type(value) == "string" or type(value) == "number" then
        return value
    end
    if not Readable(value) then return INVALID end
    local copy = {}
    for k, v in pairs(value) do
        if not ValidKey(k) or type(k) ~= "number" or k < 1 or k > (vector and 3 or 4) or k % 1 ~= 0
            or Helpers.IsSecretValue(v) or type(v) ~= "number" then return INVALID end
        copy[k] = v
    end
    if vector or (copy[1] and copy[2] and copy[3]) then return copy end
    return INVALID
end

local function Same(a, b)
    if a == INVALID or b == INVALID then return false end
    if type(a) ~= "table" or type(b) ~= "table" then return a == b end
    return a[1] == b[1] and a[2] == b[2] and a[3] == b[3] and a[4] == b[4]
end

local function ReadField(target, key, proxy)
    if proxy and proxy.read then return Copy(proxy.read(key)) end
    return Copy(rawget(target, key), proxy and proxy.vector)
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
    if self.child then
        if not target or target ~= self.refs.owner then return end
        target = rawget(target, self.child)
        if self.detached then
            if Helpers.IsSecretValue(target) or target ~= nil then return end
            target = self.detached
        elseif self.created and not self.captured and Readable(target) then
            self.refs.target = target
            self.captured = true
        end
    elseif self.proxy then
        if not Readable(self.refs.owner) then return end
        -- A floating editor may have been rebound while its picker was open.
        if gesture == self and self.proxy.write then
            local widget = self.refs.widget
            local current = widget and proxies[widget._syncDBTable]
            if not current or current.binding ~= self.proxy then return end
        end
        local live, key = self.proxy.resolve(self.refs.owner, self.proxyKey)
        if not Readable(live) or not ValidKey(key) or live ~= target or key ~= self.key then return end
    end
    if not Readable(target) or target ~= self.refs.target then return end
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
    if replaying or gesture or InCombatLockdown() or widget._quiModuleFeatureId then return end
    local target, key = widget._syncDBTable, widget._syncDBKey
    if not ValidKey(key) or not Readable(target) or not GUI.MainFrame or not GUI.MainFrame:IsShown() then return end
    local registered = proxies[target]
    if not GUI.Tooltip:IsPanelAnchor(registered and registered.anchor or widget) then return end
    local db = CurrentDB()
    if not db then return end
    local binding = widget._quiPinBinding
    -- The group editor deliberately declines account pins. Only the main
    -- stack can validate and update both the profile and pin atomically.
    if activeEditor or widget._quiBeginFormEdit then
        if not (binding and binding.path and binding.path:match("^quiGroupFrames%.") and Pin(binding.path)) then
            if activeEditor and activeEditor.pins then
                activeEditor.pins = false
                Changed()
            end
            return
        end
    end
    local proxy = registered and registered.binding
    local proxyKey, ownerTable, child, created
    if proxy then
        proxyKey, ownerTable, binding = key, registered.owner, nil
        if not Readable(ownerTable) then return end
        child = registered.child
        if child then
            target = ownerTable
        else
            target, key = proxy.resolve(ownerTable, key, true)
        end
        if not ValidKey(key) or not Readable(target) then return end
    end
    -- Cache the lookup even for local preview and filter controls. In particular,
    -- a live text field must not walk the database on every keystroke.
    local path = widget._historyPath
    -- Removing an earlier array element shifts a cached editor's path.
    if path == nil or (path and Resolve(db, path) ~= target) or (proxy and not path) then
        local previouslyBound = path
        path = BindingPath(db, target, binding)
        widget._historyPath = path or previouslyBound or false
    end
    if not path or Resolve(db, path) ~= target then return end
    local prefix = path[1] == "profile" and (#path > 1 and table.concat(path, ".", 2) .. "." or "") or nil
    if child then
        target = rawget(ownerTable, child)
        if Helpers.IsSecretValue(target) then return end
        created = target == nil
        if created then target = proxy.defaults end
        if not Readable(target) then return end
        if prefix then prefix = prefix .. child .. "." end
    end
    if proxy and proxy.read then prefix, linked = nil, false end
    local before = ReadField(target, key, proxy)
    if before == INVALID then return end
    local pinPath = binding and binding.path or prefix and prefix .. key
    local pin = Pin(pinPath)
    if pin and (pin.disabled or not binding or not Same(Copy(pin.value), before)) then return end
    local parent = widget:GetParent()
    local label = widget._widgetLabel
    if not Helpers.IsSecretValue(label) and label == nil and parent then label = parent._widgetLabel end
    if not Helpers.IsSecretValue(label) and label == nil and binding then label = binding.label end
    if Helpers.IsSecretValue(label) or type(label) ~= "string" or label == "" then label = tostring(proxyKey or key) end
    local compound = compounds[pinPath]
    local related
    if compound then
        related = {}
        for _, field in ipairs(compound.fields) do
            local value = Copy(rawget(target, field))
            if value == INVALID then return end
            related[field] = { before = value, after = value }
        end
    end
    local finishLocal
    if not pin and path[1] == "profile" and path[2] == "quiGroupFrames" then
        local surface = ns.QUI_GroupFramesSettingsSurface
        if surface and surface.BeginExternalEdit then
            finishLocal = surface.BeginExternalEdit(widget, path)
        end
    end
    return setmetatable({
        generation = generation, path = path, key = key, label = label,
        refs = setmetatable({ target = target, pin = pin, widget = widget, owner = ownerTable }, { __mode = "v" }),
        proxy = proxy, proxyKey = proxyKey, vector = proxy and proxy.vector,
        child = child, created = created,
        finishLocal = finishLocal, localPin = activeEditor ~= nil,
        prefix = prefix, pinPath = pinPath, pinned = pin ~= nil,
        before = before, linked = related, neighbors = linked and not compound and Scalars(target) or nil,
        provider = widget._providerSyncContext and widget._providerSyncContext.providerKey,
    }, Edit)
end

local function LinkedMatch(edit, target, side, checkPins)
    for key, delta in pairs(edit.linked or {}) do
        if not Same(Copy(rawget(target, key)), delta[side]) then return false end
        if checkPins and not Same(delta.before, delta.after) and edit.prefix and Pin(edit.prefix .. key) then return false end
    end
    return true
end

local function WriteLinked(edit, target, side)
    for key, delta in pairs(edit.linked or {}) do
        if not Same(delta.before, delta.after) then rawset(target, key, Copy(delta[side])) end
    end
end

local function CaptureRelated(edit, target)
    for key, delta in pairs(edit.linked) do
        delta.after = Copy(rawget(target, key))
        if delta.after == INVALID then return false end
    end
    return true
end

function Edit:Matches(expected)
    local target, pin = self:Target()
    if not target or not Same(ReadField(target, self.key, self.proxy), expected)
        or (pin and not Same(Copy(pin.value), expected)) then return end
    return target, pin
end

local function RefreshRuntime(edit, target)
    local source = GUI:RefreshFormBinding(target, edit.key, edit.refs.widget)
    for key in pairs(edit.linked or {}) do GUI:RefreshFormBinding(target, key) end
    if edit.proxy then
        for proxy, registered in pairs(proxies) do
            if registered.owner == edit.refs.owner and registered.binding == edit.proxy and registered.child == edit.child then
                local widget = GUI:RefreshFormBinding(proxy, edit.proxyKey, edit.refs.widget)
                if widget and (not source or widget == edit.refs.widget) then source = widget end
                for other in pairs(edit.linked or {}) do GUI:RefreshFormBinding(proxy, other) end
                if edit.proxy.vector or edit.proxy.scopeKey == edit.proxyKey then
                    for _, other in ipairs(edit.proxy.fields) do
                        if other ~= edit.proxyKey then GUI:RefreshFormBinding(proxy, other) end
                    end
                end
            end
        end
    end
    local applied
    local compound = compounds[edit.pinPath]
    if compound then
        applied = ns.SafeCall("bulkhead", compound.refresh, target)
    elseif source then
        if source.swatch then
            applied = ns.SafeCall("bulkhead", source._historyOnChange, source.GetColor())
        else
            local value = GUI:GetFormValue(source._syncDBTable, source._syncDBKey)
            if value == nil and source.editBox then value = source.GetValue() end
            applied = ns.SafeCall("bulkhead", source._historyOnChange, value)
        end
    end
    -- A provider may have torn the original editor down. Never invoke a
    -- detached handler. Refresh registered runtime consumers and the provider.
    if (not applied or (source and source._historySearch)) and ns.Registry then ns.Registry:RefreshAll() end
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
    self.after = target and ReadField(target, self.key, self.proxy)
    if not target or self.after == INVALID
        or (self.picker and (not Same(self.expected, self.after) or not LinkedMatch(self, target, "after")))
        or (self.linked and not CaptureRelated(self, target))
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
    if Same(self.before, self.after) then
        local changed = false
        for _, delta in pairs(self.linked or {}) do
            if not Same(delta.before, delta.after) then changed = true end
        end
        if not changed then
            Changed()
            return
        end
    end
    if self.finishLocal then
        externalEditor = self.finishLocal()
        self.finishLocal = nil
        local widget = self.refs.widget
        if widget and not widget._historyReleaseHook then
            widget._historyReleaseHook = true
            widget:HookScript("OnHide", function(self)
                if externalEditor and externalEditor.widget == self then
                    externalEditor = nil
                    Changed()
                end
            end)
        end
        Changed()
        return
    end
    externalEditor = nil
    if self.localPin and activeEditor then activeEditor.pins = true end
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
    -- Opening a new picker can replace the callbacks without hiding the old one.
    if picker and gesture and gesture.picker then gesture:Finish() end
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

function Edit:PreviewColor(setColor, r, g, b, a)
    if gesture ~= self then return end
    local target = self:Matches(self.expected)
    if not target or not LinkedMatch(self, target, "after") then return end
    self.expected = { r, g, b, a }
    setColor(r, g, b, a)
    if self.linked then CaptureRelated(self, target) end
end

function Edit:RestoreColor(cancel)
    if gesture ~= self then return end
    local target, pin = self:Matches(self.expected)
    if target and not Same(self.expected, self.before) and LinkedMatch(self, target, "after") then
        if self.proxy and self.proxy.write then
            local expected = self.expected
            local function Restore()
                if self:Matches(expected) and not InCombatLockdown() then
                    self.proxy.write(self.key, Copy(self.before))
                end
            end
            if InCombatLockdown() then
                _G.EventUtil.RegisterOnceFrameEventAndCallback("PLAYER_REGEN_ENABLED", Restore)
            else
                Restore()
            end
            self.expected = self.before
            if cancel then
                gesture = nil
                Changed()
            end
            return
        end
        self.expected = self.before
        rawset(target, self.key, Copy(self.before))
        WriteLinked(self, target, "before")
        if self.linked then CaptureRelated(self, target) end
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

-- The first non-default anchor edit creates the whole settings record.
-- Detach it only if no additional settings would disappear. Retain the
-- plain default record on redo so later steps still see the same identity.
local function AtDefaults(target, defaults)
    for key, value in pairs(target) do
        if not ValidKey(key) or not Same(Copy(value), defaults[key]) then return false end
    end
    for key in pairs(defaults) do
        if rawget(target, key) == nil then return false end
    end
    return true
end

local function Apply(edit, from, to)
    local target, pin = edit:Matches(edit[from])
    if not target or not LinkedMatch(edit, target, from, true) then return false end
    if edit.proxy and edit.proxy.write then return edit.proxy.write(edit.key, Copy(edit[to])) end
    rawset(target, edit.key, Copy(edit[to], edit.vector))
    WriteLinked(edit, target, to)
    if pin and not ns.Settings.Pins:UpdatePinnedValue(edit.pinPath, Copy(edit[to])) then
        rawset(target, edit.key, Copy(edit[from]))
        WriteLinked(edit, target, from)
        return false
    end
    if edit.created then
        if to == "before" and AtDefaults(target, edit.proxy.defaults) then
            edit.detached = target
            rawset(edit.refs.owner, edit.child, nil)
        elseif edit.detached then
            rawset(edit.refs.owner, edit.child, target)
            edit.detached = nil
        end
    end
    RefreshRuntime(edit, target)
    return true
end

function History.Replay(forward)
    if replaying or gesture or InCombatLockdown() or GUI:IsConfirmationShown() or not CurrentDB() then return false end
    local editor = CurrentEditor()
    if editor then
        replaying = true
        local ok, applied = ns.SafeCall("bulkhead", editor.replay, forward)
        replaying = false
        Changed()
        return ok and applied
    end
    local source, destination = undo, redo
    local from, to = "after", "before"
    if forward then source, destination, from, to = redo, undo, "before", "after" end
    local edit = source[#source]
    if not edit or (activeEditor and not edit.localPin) then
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
            if CurrentEditor() then return end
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
        local editor = CurrentEditor()
        local visible = not editor or editor.footer ~= nil
        back:SetShown(visible)
        nextEdit:SetShown(visible)
        local canUndo, canRedo = #undo > 0, #redo > 0
        if editor and editor.footer then
            canUndo, canRedo = editor.footer.Available()
        elseif activeEditor and activeEditor.pins then
            canUndo = canUndo and undo[#undo].localPin
            canRedo = canRedo and redo[#redo].localPin
        end
        back:SetEnabled(not gesture and canUndo)
        nextEdit:SetEnabled(not gesture and canRedo)
        status:SetText(message or "")
    end
    frame._updateSettingsHistory()
end
