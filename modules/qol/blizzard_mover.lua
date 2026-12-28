local ADDON_NAME, ns = ...
local Helpers = ns.Helpers

local M = {
    functions = {},
    variables = {},
}
ns.QUI_BlizzardMover = M

local db

local function syncDbFromProfile()
	local profile = Helpers.GetProfile()
	if not profile or not profile.blizzardMover then return end
	db = profile.blizzardMover
	local function default(key, value)
		if db[key] == nil then db[key] = value end
	end
	default("enabled", false)
	default("requireModifier", true)
	default("modifier", "SHIFT")
	default("scaleEnabled", false)
	default("scaleModifier", "CTRL")
	default("positionPersistence", "reset")
	if type(db.frames) ~= "table" then db.frames = {} end
end

function M.functions.InitDB()
	syncDbFromProfile()
end

local function objectFromDottedPath(path)
	if type(path) ~= "string" or path == "" then return nil end
	local head, tail = path:match("^([^.]+)%.?(.*)$")
	local obj = head and _G[head] or nil
	if not obj then return nil end
	for segment in string.gmatch(tail, "([^.]+)") do
		obj = obj[segment]
		if obj == nil then return nil end
	end
	return obj
end

local R = {
	groups = {},
	groupIds = {},
	panels = {},
	panelList = {},
	pathToPanelId = {},
	addonToPanels = {},
}

M.variables.registry = R

local secureCoord = {
	frame = nil,
	active = {},
	snapshot = {},
	count = 0,
}

local function runSecureCoordinatorTick(_, elapsed)
	local active = secureCoord.active
	local snap = secureCoord.snapshot
	local n = 0
	for entry in pairs(active) do
		n = n + 1
		snap[n] = entry
	end
	for i = 1, n do
		local entry = snap[i]
		snap[i] = nil
		if active[entry] then
			local keep = entry.tick(elapsed)
			if not keep and active[entry] then
				active[entry] = nil
				secureCoord.count = secureCoord.count - 1
			end
		end
	end
	if secureCoord.count < 0 then secureCoord.count = 0 end
	if secureCoord.count == 0 and secureCoord.frame then
		secureCoord.frame:Hide()
	end
end

local function activateSecureEntry(entry)
	if not secureCoord.frame then
		local f = CreateFrame("Frame")
		f:Hide()
		f:SetScript("OnUpdate", runSecureCoordinatorTick)
		secureCoord.frame = f
	end
	if not secureCoord.active[entry] then
		secureCoord.active[entry] = true
		secureCoord.count = secureCoord.count + 1
	end
	if not secureCoord.frame:IsShown() then
		secureCoord.frame:Show()
	end
end

local function deactivateSecureEntry(entry)
	if secureCoord.active[entry] then
		secureCoord.active[entry] = nil
		secureCoord.count = secureCoord.count - 1
		if secureCoord.count < 0 then secureCoord.count = 0 end
	end
	if secureCoord.count == 0 and secureCoord.frame and secureCoord.frame:IsShown() then
		secureCoord.frame:Hide()
	end
end

local function isAddonLoaded(name)
	local fn = (C_AddOns and C_AddOns.IsAddOnLoaded) or IsAddOnLoaded
	return fn and fn(name)
end

local function requiredAddonsForPanel(panel)
	local out, seen = {}, {}
	local function add(n)
		if type(n) == "string" and not seen[n] then
			seen[n] = true
			out[#out + 1] = n
		end
	end
	if type(panel.addon) == "string" then
		add(panel.addon)
	elseif type(panel.addon) == "table" then
		for _, n in ipairs(panel.addon) do add(n) end
	end
	if type(panel.addons) == "table" then
		for _, n in ipairs(panel.addons) do add(n) end
	end
	return out
end

local function indexPanelByAddon(panel)
	local need = requiredAddonsForPanel(panel)
	if #need == 0 then
		R.waitingOnPanel = R.waitingOnPanel or {}
		table.insert(R.waitingOnPanel, panel)
		return
	end
	for _, name in ipairs(need) do
		R.addonToPanels[name] = R.addonToPanels[name] or {}
		table.insert(R.addonToPanels[name], panel)
	end
end

local function resolvePanel(x)
	if type(x) == "table" then return x end
	if type(x) == "string" then return R.panels[x] end
	return nil
end

local function storageRowForPanel(panel)
	panel = resolvePanel(panel)
	if not panel or not db then return nil end
	db.frames[panel.id] = db.frames[panel.id] or {}
	local row = db.frames[panel.id]
	if row.enabled == nil then
		row.enabled = panel.defaultEnabled ~= false
	end
	return row
end

local function moveModifierHeld()
	if not db or not db.requireModifier then return true end
	local which = db.modifier or "SHIFT"
	if which == "SHIFT" then return IsShiftKeyDown() end
	if which == "CTRL" then return IsControlKeyDown() end
	if which == "ALT" then return IsAltKeyDown() end
	return false
end

local SCALE_LO, SCALE_HI, SCALE_STEP = 0.5, 2.0, 0.05

local function clampScale(x)
	if type(x) ~= "number" then return 1 end
	if x < SCALE_LO then return SCALE_LO end
	if x > SCALE_HI then return SCALE_HI end
	return x
end

local function scaleModifierHeld()
	if not db then return false end
	local which = db.scaleModifier or "CTRL"
	if which == "SHIFT" then return IsShiftKeyDown() end
	if which == "CTRL" then return IsControlKeyDown() end
	if which == "ALT" then return IsAltKeyDown() end
	return false
end

local function storedScaleValue(panelRow)
	if not db or not db.scaleEnabled then return nil end
	if panelRow and type(panelRow.scale) == "number" then return clampScale(panelRow.scale) end
	return nil
end

local function panelIsSuppressed(panel)
	panel = resolvePanel(panel)
	if not panel then return false end
	if panel.id ~= "QueueStatusButton" then return false end

	local profile = Helpers and Helpers.GetProfile and Helpers.GetProfile()
	local minimap = profile and profile.minimap
	return minimap
		and minimap.enabled
		and minimap.dungeonEye
		and minimap.dungeonEye.enabled
end

local function panelIsActive(panel)
	if not db or not db.enabled then return false end
	if panelIsSuppressed(panel) then return false end
	local row = storageRowForPanel(panel)
	return row and row.enabled ~= false
end

local function combatMutationRestricted(frame, panel)
	return InCombatLockdown()
		and ((panel and (panel.proxyParent or (ns.Client and ns.Client.restrictedExecutionUnavailable and panel.secureFrame)))
			or Helpers.FrameMutationRestricted(frame))
end

function M.functions.RegisterGroup(id, label, opts)
	if not id or id == "" then return nil end
	local g = R.groups[id]
	if not g then
		g = {
			id = id,
			label = label or id,
			order = opts and opts.order,
			expanded = opts and opts.expanded,
		}
		R.groups[id] = g
		R.groupIds[#R.groupIds + 1] = id
	else
		if label then g.label = label end
		if opts then
			if opts.order ~= nil then g.order = opts.order end
			if opts.expanded ~= nil then g.expanded = opts.expanded end
		end
	end
	return g
end

local function optionKeyForId(id)
	return "moverFrame_" .. tostring(id):gsub("[^%w]", "_")
end

local function collectNameList(def)
	if type(def.names) == "table" then return def.names end
	if type(def.names) == "string" then return { def.names } end
	if type(def.name) == "string" then return { def.name } end
	if type(def.frame) == "string" then return { def.frame } end
	return { def.id }
end

local function buildHandlePaths(def, baseNames)
	local paths, seen = {}, {}
	local function add(p)
		if type(p) == "string" and p ~= "" and not seen[p] then
			seen[p] = true
			paths[#paths + 1] = p
		end
	end
	if type(def.handles) == "string" then
		add(def.handles)
	elseif type(def.handles) == "table" then
		for _, p in ipairs(def.handles) do add(p) end
	end
	local rel = def.handlesRelative or def.dragbars or def.subframes
	if type(rel) == "string" then rel = { rel } end
	if type(rel) == "table" then
		for _, piece in ipairs(rel) do
			if type(piece) == "string" then
				for _, base in ipairs(baseNames) do
					add(base .. "." .. piece)
				end
			end
		end
	end
	return #paths > 0 and paths or nil
end

local function buildScalePaths(def)
	local paths, seen = {}, {}
	local function add(p)
		if type(p) == "string" and p ~= "" and not seen[p] then
			seen[p] = true
			paths[#paths + 1] = p
		end
	end
	if type(def.scaleTargets) == "string" then
		add(def.scaleTargets)
	elseif type(def.scaleTargets) == "table" then
		for _, p in ipairs(def.scaleTargets) do add(p) end
	end
	if type(def.scaleTarget) == "string" then add(def.scaleTarget) end
	return #paths > 0 and paths or nil
end

function M.functions.RegisterFrame(def)
	if not def or not def.id or R.panels[def.id] then
		return def and R.panels[def.id]
	end

	local names = collectNameList(def)
	local panel = {
		id = def.id,
		label = def.label or def.id,
		group = def.group or "default",
		groupLabel = def.groupLabel,
		groupOrder = def.groupOrder,
		defaultEnabled = def.defaultEnabled,
		names = names,
		handles = buildHandlePaths(def, names),
		scalePaths = buildScalePaths(def),
		addon = def.addon,
		useRootHandle = def.useRootHandle,
		keepTwoPointSize = def.keepTwoPointSize,
		disableMove = def.disableMove or def.scaleOnly,
		deferReassert = def.deferReassert,
		proxyParent = def.proxyParent,
		defaultPoint = def.defaultPoint,
		ignoreFramePositionManager = def.ignoreFramePositionManager,
		userPlaced = def.userPlaced,
		skipOnHide = def.skipOnHide,
		secureFrame = def.secureFrame,
		reassertOnDrift = def.reassertOnDrift,
		settingKey = def.settingKey or optionKeyForId(def.id),
	}

	R.panels[panel.id] = panel
	R.panelList[#R.panelList + 1] = panel

	M.functions.RegisterGroup(panel.group, panel.groupLabel, { order = panel.groupOrder })

	for _, pathKey in ipairs(names) do
		R.pathToPanelId[pathKey] = panel.id
	end

	storageRowForPanel(panel)
	indexPanelByAddon(panel)
	M.functions.TryHookEntry(panel)

	return panel
end

function M.functions.GetGroups()
	local out = {}
	for _, id in ipairs(R.groupIds) do
		local g = R.groups[id]
		if g then out[#out + 1] = g end
	end
	table.sort(out, function(a, b)
		local oa, ob = a.order or 1000, b.order or 1000
		if oa ~= ob then return oa < ob end
		return (a.label or a.id) < (b.label or b.id)
	end)
	return out
end

function M.functions.GetEntriesForGroup(groupId)
	local list = {}
	for _, panel in ipairs(R.panelList) do
		if panel.group == groupId then list[#list + 1] = panel end
	end
	table.sort(list, function(a, b) return (a.label or a.id) < (b.label or b.id) end)
	return list
end

function M.functions.GetEntryForFrameName(name)
	local id = name and R.pathToPanelId[name]
	return id and R.panels[id] or nil
end

M.variables.pendingApply = M.variables.pendingApply or {}
M.variables.combatQueue = M.variables.combatQueue or {}
M.variables.sessionPositions = M.variables.sessionPositions or {}
M.variables.openPositions = M.variables.openPositions or {}
M.variables.openPanelShown = M.variables.openPanelShown or {}
M.variables.scalePin = M.variables.scalePin or {}
M.variables.scaleUnderMouse = M.variables.scaleUnderMouse or {}
M.variables.moveHandleSet = M.variables.moveHandleSet or {}
M.variables.wheelProxy = M.variables.wheelProxy or nil

local leafScriptState = setmetatable({}, { __mode = "k" })

local function leafMark(target, key)
	if not target then return end
	local t = leafScriptState[target]
	if not t then
		t = {}
		leafScriptState[target] = t
	end
	t[key] = true
end

local function leafHas(target, key)
	local t = leafScriptState[target]
	return t and t[key]
end

local rootContext = setmetatable({}, { __mode = "k" })
local playerChoiceGuarded = setmetatable({}, { __mode = "k" })
local playerChoiceReapply = setmetatable({}, { __mode = "k" })

local function ctx(root)
	local t = rootContext[root]
	if not t then
		t = {}
		rootContext[root] = t
	end
	return t
end

local foregroundFrame
local foregroundRaiseQueued = false
local foregroundWatcher

local function raiseForeground()
	local frame = foregroundFrame
	local c = frame and rootContext[frame]
	if not c or not panelIsActive(c.panel) or InCombatLockdown() then return end
	local ok, shown = ns.SafeCallMethod("secret-probe", frame, "IsShown")
	if not ok or (issecretvalue and issecretvalue(shown)) or not shown then return end
	frame:Raise()
end

local function queueForegroundRaise()
	if foregroundRaiseQueued or not foregroundFrame then return end
	foregroundRaiseQueued = true
	local function runRaise()
		foregroundRaiseQueued = false
		raiseForeground()
	end
	if RunNextFrame then
		RunNextFrame(runRaise)
	elseif C_Timer and C_Timer.After then
		C_Timer.After(0, runRaise)
	else
		runRaise()
	end
end

local function selectForegroundFrame(frame)
	local c = frame and rootContext[frame]
	foregroundFrame = c and panelIsActive(c.panel) and frame or nil
	queueForegroundRaise()
end

local function installForegroundTracking()
	if foregroundWatcher then return end
	foregroundWatcher = CreateFrame("Frame")
	foregroundWatcher:RegisterEvent("GLOBAL_MOUSE_DOWN")
	foregroundWatcher:SetScript("OnEvent", function()
		foregroundFrame = nil
		if not db or not db.enabled or InCombatLockdown() or not GetMouseFoci then return end
		local frame = GetMouseFoci()[1]
		while frame do
			if issecretvalue and issecretvalue(frame) then return end
			if IsFrameHandle and IsFrameHandle(frame) then return end
			local forbidden = frame.IsForbidden and frame:IsForbidden()
			if (issecretvalue and issecretvalue(forbidden)) or forbidden then return end
			if rootContext[frame] then
				selectForegroundFrame(frame)
				return
			end
			frame = frame.GetParent and frame:GetParent()
		end
	end)
	if type(_G.UpdateUIPanelPositions) == "function" then
		hooksecurefunc("UpdateUIPanelPositions", raiseForeground)
	end
	if type(_G.UpdateScaleForFitForOpenPanels) == "function" then
		hooksecurefunc("UpdateScaleForFitForOpenPanels", raiseForeground)
	end
	if type(_G.ContainerFrameItemButton_OnClick) == "function" then
		hooksecurefunc("ContainerFrameItemButton_OnClick", function(_, button)
			if button ~= "RightButton" or InCombatLockdown() then return end
			local frame = _G.MerchantFrame
			local c = frame and rootContext[frame]
			if not c or not panelIsActive(c.panel) then return end
			local ok, shown = ns.SafeCallMethod("secret-probe", frame, "IsShown")
			if not ok or (issecretvalue and issecretvalue(shown)) or not shown then return end
			selectForegroundFrame(frame)
			raiseForeground()
		end)
	end
	if type(ShowUIPanel) == "function" then
		hooksecurefunc("ShowUIPanel", function(frame)
			if not frame then return end
			local ok, shown = ns.SafeCallMethod("secret-probe", frame, "IsShown")
			if ok and not (issecretvalue and issecretvalue(shown)) and shown then
				local c = rootContext[frame]
				if c and c.panel and c.panel.secureFrame then c.foregroundShowHandled = true end
				selectForegroundFrame(frame)
			end
		end)
	end
end

-- One flush covers every waiting panel, so later additions must not hold it back.
function M.functions.queueCombatWork()
	if ns.CombatQueue.IsPending("BlizzardMover") then return end
	ns.CombatQueue.Enqueue("BlizzardMover", M.functions.flushCombatWork, "deferred", true)
end

-- A position that still waits must land before the drag, not in the middle of it.
-- Native placement lays out every open panel, so there no other panel may wait either.
function M.functions.landBeforeDrag(root, panel)
	if not ns.CombatQueue.IsPending("BlizzardMover") then return end
	if ns.Client and ns.Client.restrictedExecutionUnavailable and not InCombatLockdown() then
		M.functions.flushCombatWork()
	elseif M.variables.pendingApply[root] then
		M.variables.pendingApply[root] = nil
		M.functions.applyFrameSettings(root, panel)
	end
	if next(M.variables.pendingApply) or next(M.variables.combatQueue) then return end
	for _, c in pairs(rootContext) do
		if c.pendingNativeRestore then return end
	end
	ns.CombatQueue.Cancel("BlizzardMover")
end

function M.functions.deferApply(frame, entry)
	if not frame then return end
	M.variables.pendingApply[frame] = entry or true
	M.functions.queueCombatWork()
end

local function readSavedOffset(panel, row)
	local mode = db.positionPersistence or "reset"
	if mode == "lockout" then
		local sp = M.variables.sessionPositions
		return sp and sp[panel.id] or nil
	end
	if mode == "close" then
		local op = M.variables.openPositions
		return op and op[panel.id] or nil
	end
	if mode == "reset" then return row end
	return nil
end

local function writeSavedOffset(panel, row, point, x, y)
	local mode = db.positionPersistence or "reset"
	if mode == "close" then
		local op = M.variables.openPositions
		op[panel.id] = op[panel.id] or {}
		local slot = op[panel.id]
		slot.point, slot.x, slot.y = point, x, y
		return
	end
	if mode == "lockout" then
		local sp = M.variables.sessionPositions
		sp[panel.id] = sp[panel.id] or {}
		local slot = sp[panel.id]
		slot.point, slot.x, slot.y = point, x, y
		return
	end
	if row then
		row.point, row.x, row.y = point, x, y
	end
end

local function clearSavedOffset(panel, row)
	local mode = db.positionPersistence or "reset"
	if mode == "close" then
		local op = M.variables.openPositions
		if op then op[panel.id] = nil end
	elseif mode == "lockout" then
		local sp = M.variables.sessionPositions
		if sp then sp[panel.id] = nil end
	elseif mode == "reset" and row then
		row.point, row.x, row.y = nil, nil, nil
	end
end

local function panelShownSet(panel)
	local all = M.variables.openPanelShown
	local set = all[panel.id]
	if not set then
		set = {}
		all[panel.id] = set
	end
	return set
end

local function sweepPanelShownLog(set, skipFrame)
	for f in pairs(set) do
		if f ~= skipFrame and f.IsShown then
			local ok, shown = pcall(f.IsShown, f)
			if ok and not (issecretvalue and issecretvalue(shown)) and not shown then
				set[f] = nil
			end
		end
	end
end

local function clearOpenPosition(panel, hiddenRoot)
	if panel.skipOnHide then return end
	local set = panelShownSet(panel)
	set[hiddenRoot] = nil
	sweepPanelShownLog(set, nil)
	if next(set) then return end
	local op = M.variables.openPositions
	if op then op[panel.id] = nil end
end

local function reconcileOpenPositionOnShow(panel, shownRoot)
	local set = panelShownSet(panel)
	set[shownRoot] = true
	if panel.skipOnHide then return end
	sweepPanelShownLog(set, shownRoot)
	local siblingOpen = false
	for f in pairs(set) do
		if f ~= shownRoot then
			siblingOpen = true
			break
		end
	end
	if siblingOpen then return end
	local op = M.variables.openPositions
	if op then op[panel.id] = nil end
end

local function rememberAnchors(f)
	local c = ctx(f)
	if c.blizzardAnchors then return end
	local n = f.GetNumPoints and f:GetNumPoints() or 0
	if n < 1 then return end
	local copy = {}
	for i = 1, n do
		local pt, rel, relPt, ox, oy = f:GetPoint(i)
		if pt then
			copy[#copy + 1] = {
				point = pt,
				relative = rel,
				relativeName = rel and rel.GetName and rel:GetName() or nil,
				relativePoint = relPt,
				x = ox,
				y = oy,
			}
		end
	end
	if #copy > 0 then c.blizzardAnchors = copy end
end

local function usesNativePlacement(frame, panel)
	return ns.Client and ns.Client.restrictedExecutionUnavailable
		and ((frame.IsProtected and frame:IsProtected()) or (panel and (panel.secureFrame or panel.proxyParent)))
end

local GetUIPanel = _G.GetUIPanel
local SetUIPanelAttribute = _G.SetUIPanelAttribute
local UpdateUIPanelPositions = _G.UpdateUIPanelPositions
local GetUIPanelLayoutAttribute = _G.GetUIPanelLayoutAttribute
local nativePanelOffsets = { "xoffset", "yoffset", "centerXOffset" }
local nativeAnchorFactors = {
	TOPLEFT = { 0, 1 }, TOP = { 0.5, 1 }, TOPRIGHT = { 1, 1 },
	LEFT = { 0, 0.5 }, CENTER = { 0.5, 0.5 }, RIGHT = { 1, 0.5 },
	BOTTOMLEFT = { 0, 0 }, BOTTOM = { 0.5, 0 }, BOTTOMRIGHT = { 1, 0 },
}

local function restoreNativePanelLayout(frame)
	local c = ctx(frame)
	if not c.nativePanelLayout then return false end
	if InCombatLockdown() then
		c.pendingNativeRestore = true
		M.functions.queueCombatWork()
		return false
	end
	for _, name in ipairs(nativePanelOffsets) do
		SetUIPanelAttribute(frame, name, c.nativePanelLayout[name])
	end
	c.nativePanelLayout, c.nativePlacedAnchor, c.pendingNativeRestore = nil, nil, nil
	local applying = c.applyingLayout
	c.applyingLayout = true
	UpdateUIPanelPositions()
	c.applyingLayout = applying
	return true
end

local function nativePlace(frame, point, x, y)
	if not point or InCombatLockdown() or not GetUIPanel or not SetUIPanelAttribute
		or not UpdateUIPanelPositions or not GetUIPanelLayoutAttribute then return false end
	local defaults = _G.UIPanelWindows and _G.UIPanelWindows[frame:GetName()]
	local factors = nativeAnchorFactors[point]
	if not defaults or not factors then return false end
	local slot
	for _, name in ipairs({ "left", "doublewide", "center", "right" }) do
		if GetUIPanel(name) == frame then slot = name; break end
	end
	if not slot then return false end
	local function attribute(name)
		if frame:GetAttribute("UIPanelLayout-defined") then return frame:GetAttribute("UIPanelLayout-" .. name) end
		return defaults[name]
	end
	local area = attribute("area")
	if area == "centerOrLeft" then
		area = "center"
		for _, name in ipairs({ "left", "doublewide", "center", "right" }) do
			local other = GetUIPanel(name)
			if other and other ~= frame then area = "left"; break end
		end
	end
	local centered = slot == "center" and area == "center"
	if centered and attribute("centerFrameSkipAnchoring") then return false end
	local values = { x, y, frame:GetScale(), frame:GetEffectiveScale(), UIParent:GetEffectiveScale(),
		frame:GetWidth(), frame:GetHeight(), UIParent:GetWidth(), UIParent:GetHeight() }
	for i = 1, 9 do
		if (issecretvalue and issecretvalue(values[i])) or type(values[i]) ~= "number" then return false end
	end
	if values[3] <= 0 or values[4] <= 0 or values[5] <= 0 then return false end
	local scale, ratio = values[3], values[5] / values[4]
	local fx, fy = factors[1], factors[2]
	local left = values[8] * fx * ratio + x - values[6] * fx
	local top = values[9] * (fy - 1) * ratio + y + values[7] * (1 - fy)
	local xName, xOffset = "xoffset", left * scale
	if centered then
		xName = "centerXOffset"
		xOffset = left + values[6] / 2 - values[8] * ratio / 2
	else
		local baseName = slot == "center" and "CENTER_OFFSET" or slot == "right" and "RIGHT_OFFSET" or "LEFT_OFFSET"
		xOffset = xOffset - GetUIPanelLayoutAttribute(baseName)
		if slot == "center" or slot == "right" then
			xOffset = xOffset - GetUIPanelLayoutAttribute("PANEl_SPACING_X")
		end
	end
	local c = ctx(frame)
	if not c.nativePanelLayout then
		c.nativePanelLayout = {}
		for _, name in ipairs(nativePanelOffsets) do c.nativePanelLayout[name] = attribute(name) end
	end
	c.pendingNativeRestore = nil
	SetUIPanelAttribute(frame, xName, xOffset)
	SetUIPanelAttribute(frame, "yoffset", top * scale - GetUIPanelLayoutAttribute("TOP_OFFSET"))
	UpdateUIPanelPositions()
	local anchor = { frame:GetPoint(1) }
	for i = 1, 5 do
		if issecretvalue and issecretvalue(anchor[i]) then return end
	end
	c.nativePlacedAnchor = anchor
	return true
end

local function restoreAnchors(f)
	local c = ctx(f)
	if usesNativePlacement(f, c.panel) then return restoreNativePanelLayout(f) end
	local copy = c.blizzardAnchors
	if not copy or #copy == 0 then return false end
	f:ClearAllPoints()
	for _, a in ipairs(copy) do
		local rel = a.relative
		if type(rel) == "string" then rel = _G[rel] end
		if not rel and a.relativeName then rel = _G[a.relativeName] end
		rel = rel or UIParent
		f:SetPoint(a.point, rel, a.relativePoint or a.point, a.x or 0, a.y or 0)
	end
	return true
end

local function rememberInteraction(f)
	local c = ctx(f)
	if c.wasInteractive then return end
	c.wasInteractive = {
		movable = f.IsMovable and f:IsMovable(),
		clamped = f.IsClampedToScreen and f:IsClampedToScreen(),
		mouse = f.IsMouseEnabled and f:IsMouseEnabled(),
		wheel = f.IsMouseWheelEnabled and f:IsMouseWheelEnabled(),
		userPlaced = f.IsUserPlaced and f:IsUserPlaced(),
		fpm = f.ignoreFramePositionManager,
	}
end

local function applyInteractionBaseline(f, panel, active, usedOverlay)
	local c = ctx(f)
	local base = c.wasInteractive
	if not base then return end
	if combatMutationRestricted(f, panel) then return end
	if active then
		if f.SetMovable then f:SetMovable(true) end
		if f.SetClampedToScreen and not panel.proxyParent then f:SetClampedToScreen(true) end
		if panel.userPlaced ~= nil and f.SetUserPlaced then f:SetUserPlaced(panel.userPlaced) end
		if panel.ignoreFramePositionManager ~= nil then f.ignoreFramePositionManager = panel.ignoreFramePositionManager end
		if not usedOverlay and f.EnableMouse then f:EnableMouse(true) end
		return
	end
	if base.movable ~= nil and f.SetMovable then f:SetMovable(base.movable) end
	if base.clamped ~= nil and f.SetClampedToScreen then f:SetClampedToScreen(base.clamped) end
	if not usedOverlay and base.mouse ~= nil and f.EnableMouse then f:EnableMouse(base.mouse) end
	if base.wheel ~= nil and f.EnableMouseWheel then f:EnableMouseWheel(base.wheel) end
	if panel.userPlaced ~= nil and base.userPlaced ~= nil and f.SetUserPlaced then f:SetUserPlaced(base.userPlaced) end
	if panel.ignoreFramePositionManager ~= nil then f.ignoreFramePositionManager = base.fpm end
end

local function applyLeafInteraction(f, active)
	local c = ctx(f)
	local base = c.wasInteractive
	if not base then return end
	if combatMutationRestricted(f) then return end
	if active then
		if f.EnableMouse then f:EnableMouse(true) end
		return
	end
	if base.mouse ~= nil and f.EnableMouse then f:EnableMouse(base.mouse) end
	if base.wheel ~= nil and f.EnableMouseWheel then f:EnableMouseWheel(base.wheel) end
end

local function applyDualCornerSize(f, x, y, pt, relPt)
	pt, relPt = pt or "TOPLEFT", relPt or pt
	local w, h = f:GetSize()
	if not w or not h or w <= 0 or h <= 0 then
		w = f:GetWidth() or 700
		h = f:GetHeight() or 700
	end
	f:ClearAllPoints()
	f:SetPoint(pt, UIParent, relPt, x or 0, y or 0)
	f:SetPoint("BOTTOMRIGHT", UIParent, relPt, (x or 0) + w, (y or 0) - h)
end

local securePositioner
local secureAnchor

local function ensureSecurePositioner()
	if ns.Client and ns.Client.restrictedExecutionUnavailable then return nil end
	if securePositioner then return securePositioner end
	if type(CreateFrame) ~= "function" then return nil end
	secureAnchor = CreateFrame("Frame", "QUI_MoverSecureAnchor", UIParent, "SecureFrameTemplate")
	if secureAnchor.SetAllPoints then secureAnchor:SetAllPoints(UIParent) end
	securePositioner = CreateFrame("Frame", "QUI_MoverSecurePositioner", UIParent, "SecureHandlerBaseTemplate")
	securePositioner:SetFrameRef("anchor", secureAnchor)
	return securePositioner
end

local function securePlace(frame, point, x, y, scale)
	if ns.Client and ns.Client.restrictedExecutionUnavailable then return nativePlace(frame, point, x, y) end
	local poser = ensureSecurePositioner()
	if not poser then return false end
	poser:SetFrameRef("frame", frame)
	poser:SetAttribute("point", point or false)
	poser:SetAttribute("offX", x or 0)
	poser:SetAttribute("offY", y or 0)
	poser:SetAttribute("scale", scale or false)
	poser:Execute([[
		local f = self:GetFrameRef("frame")
		if not f then return end
		local point = self:GetAttribute("point")
		if point then
			f:ClearAllPoints()
			f:SetPoint(point, self:GetFrameRef("anchor"), point,
				self:GetAttribute("offX"), self:GetAttribute("offY"))
		end
		local s = self:GetAttribute("scale")
		if s then f:SetScale(s) end
	]])
	return true
end

function M.functions.applyFrameSettings(f, entry)
	local panel = resolvePanel(entry) or M.functions.GetEntryForFrameName(f:GetName() or "")
	if not panel or not panelIsActive(panel) then return end
	local existingCtx = rootContext[f]
	if existingCtx and existingCtx.deferApplyUntilVisibility then return end
	local row = storageRowForPanel(panel)
	local saved = readSavedOffset(panel, row)
	local hasPos = saved and saved.point and saved.x ~= nil and saved.y ~= nil
	local sc = storedScaleValue(row)
	if not hasPos and usesNativePlacement(f, panel) then
		restoreNativePanelLayout(f)
		return
	end
	if not hasPos and not sc then return end
	if combatMutationRestricted(f, panel) then
		M.functions.deferApply(f, panel)
		return
	end
	local c = ctx(f)
	c.panel = panel
	c.applyingLayout = true
	if usesNativePlacement(f, panel) or ((f.IsProtected and f:IsProtected()) or panel.proxyParent) and not panel.keepTwoPointSize then
		if hasPos then
			securePlace(f, saved.point, saved.x, saved.y, sc)
		elseif sc then
			securePlace(f, nil, nil, nil, sc)
		end
	else
		if hasPos then
			if panel.keepTwoPointSize then
				applyDualCornerSize(f, saved.x, saved.y, saved.point, saved.point)
			else
				f:ClearAllPoints()
				f:SetPoint(saved.point, UIParent, saved.point, saved.x, saved.y)
			end
		end
		if sc and f.SetScale then f:SetScale(sc) end
	end
	c.applyingLayout = false
	if ns.UIKit and ns.UIKit.ScheduleRefreshRoundedSurfaces then
		ns.UIKit.ScheduleRefreshRoundedSurfaces(f)
	end
end

function M.functions.StoreFramePosition(f, entry)
	local panel = resolvePanel(entry) or M.functions.GetEntryForFrameName(f:GetName() or "")
	if not panel then return end
	local row = storageRowForPanel(panel)
	if not row then return end
	local pt, _, _, ox, oy = f:GetPoint()
	if not pt then return end
	writeSavedOffset(panel, row, pt, ox, oy)
end

local function wheelConsumeTarget()
	if not GetMouseFoci then return nil end
	local under = M.variables.scaleUnderMouse
	if not under or not next(under) then return nil end
	local pins = M.variables.scalePin
	local handles = M.variables.moveHandleSet
	for _, focus in ipairs(GetMouseFoci()) do
		local root = pins and pins[focus]
		local rc = root and rootContext[root]
		local entryOnRoot = rc and rc.panel
		if entryOnRoot and panelIsActive(entryOnRoot) then return root end
		if handles and handles[focus] then return handles[focus] end
		if not root and not (handles and handles[focus]) then
			if focus.IsForbidden and focus:IsForbidden() then return nil end
			if IsFrameHandle and IsFrameHandle(focus) then return nil end
			local w = focus.IsMouseWheelEnabled and focus:IsMouseWheelEnabled()
			local c = focus.IsMouseClickEnabled and focus:IsMouseClickEnabled()
			if issecretvalue and (issecretvalue(w) or issecretvalue(c)) then return nil end
			if w or c then return nil end
		end
	end
	return nil
end

function M.functions.CheckScaleWheelCapture()
	local proxy = M.variables.wheelProxy
	if not proxy then return end
	proxy:EnableMouseWheel(false)
	if not db or not db.enabled or not db.scaleEnabled then return end
	if not scaleModifierHeld() then return end
	if wheelConsumeTarget() then proxy:EnableMouseWheel(true) end
end

function M.functions.UpdateScaleWheelCaptureState()
	local proxy = M.variables.wheelProxy
	if not proxy then return end
	if db and db.enabled and db.scaleEnabled and scaleModifierHeld() then
		if proxy:GetScript("OnUpdate") == nil then
			proxy:SetScript("OnUpdate", M.functions.CheckScaleWheelCapture)
		end
		M.functions.CheckScaleWheelCapture()
	else
		proxy:EnableMouseWheel(false)
		if proxy:GetScript("OnUpdate") ~= nil then proxy:SetScript("OnUpdate", nil) end
	end
end

function M.functions.HandleScaleWheel(delta)
	if not db or not db.enabled or not db.scaleEnabled then return end
	if not scaleModifierHeld() then return end
	local target = wheelConsumeTarget()
	local c = target and ctx(target)
	if not c or not c.onWheelScale then return end
	c.onWheelScale(delta)
end

function M.functions.EnsureScaleCaptureFrame()
	if M.variables.wheelProxy then return end
	local proxy = CreateFrame("Frame")
	proxy:SetAllPoints(UIParent)
	proxy:SetFrameStrata("TOOLTIP")
	proxy:SetFrameLevel(9999)
	proxy:EnableMouseWheel(false)
	proxy:RegisterEvent("MODIFIER_STATE_CHANGED")
	proxy:SetScript("OnEvent", function() M.functions.UpdateScaleWheelCaptureState() end)
	proxy:SetScript("OnMouseWheel", function(_, d) M.functions.HandleScaleWheel(d) end)
	M.variables.wheelProxy = proxy
	M.functions.UpdateScaleWheelCaptureState()
end

local function collectionsPanelEnabled()
	if not db or not db.enabled then return false end
	local p = R.panels.CollectionsJournal
	return p and panelIsActive(p)
end

local function tweakWardrobeSecondaryLabel()
	if not collectionsPanelEnabled() then return false end
	local wardrobe = WardrobeFrame
	local xmog = wardrobe and wardrobe.WardrobeTransmogFrame or WardrobeTransmogFrame
	local box = xmog and xmog.ToggleSecondaryAppearanceCheckbox
	local lbl = box and box.Label
	if not (box and lbl and lbl.ClearAllPoints) then return false end
	lbl:ClearAllPoints()
	lbl:SetPoint("LEFT", box, "RIGHT", 2, 1)
	lbl:SetPoint("RIGHT", box, "RIGHT", 160, 1)
	return true
end

local function playerChoiceMoverOn()
	if not db or not db.enabled then return false end
	local p = R.panels.PlayerChoiceFrame
	return p and panelIsActive(p)
end

local function installPlayerChoiceLayoutGuard(f)
	if not f or playerChoiceGuarded[f] then return true end
	if usesNativePlacement(f, R.panels.PlayerChoiceFrame) then return true end
	if not playerChoiceMoverOn() then return false end
	playerChoiceGuarded[f] = true

	f:HookScript("OnHide", function(self)
		if not playerChoiceMoverOn() then return end
		if combatMutationRestricted(self) then return end
		local cx = ctx(self)
		cx.applyingLayout = true
		self:ClearAllPoints()
		self:SetPoint("CENTER", UIParent, "CENTER", 0, 0)
		cx.applyingLayout = nil
		playerChoiceReapply[self] = true
	end)

	f:HookScript("OnShow", function(self)
		if not playerChoiceMoverOn() then return end
		if not playerChoiceReapply[self] then return end
		playerChoiceReapply[self] = nil
		C_Timer.After(0, function()
			if self:IsShown() then
				local p = R.panels.PlayerChoiceFrame
				if p then M.functions.applyFrameSettings(self, p) end
			end
		end)
	end)
	return true
end

function M.functions.createHooks(root, entry)
	local panel = resolvePanel(entry) or M.functions.GetEntryForFrameName(root:GetName() or "")
	if not root or (root.IsForbidden and root:IsForbidden()) then return end
	if not panel then return end

	local c = ctx(root)
	if c.hooksInstalled then
		if c.refreshDynamicSurfaces then c.refreshDynamicSurfaces() end
		return
	end
	if (InCombatLockdown() and panel.secureFrame) or combatMutationRestricted(root, panel) then
		M.variables.combatQueue[root] = panel
		M.functions.queueCombatWork()
		return
	end

	local dp = panel.defaultPoint
	if dp and dp.point and not usesNativePlacement(root, panel) then
		root:ClearAllPoints()
		root:SetPoint(dp.point, UIParent, dp.point, dp.x or 0, dp.y or 0)
	end

	rememberAnchors(root)
	rememberInteraction(root)

	c.panel = panel
	c.hooksInstalled = true
	M.variables.combatQueue[root] = nil
	installForegroundTracking()

	local partners = {}
	local stripAnchors = {}
	local function restrictedSurface(surface)
		if not combatMutationRestricted(surface) then return false end
		M.variables.combatQueue[root] = panel
		M.functions.queueCombatWork()
		return true
	end

	local function readMouseHandlerState(widget, method)
		if not (widget and widget[method]) then return false end
		local ok, enabled = pcall(widget[method], widget)
		if not ok then return true end
		return enabled and true or false
	end

	local function isMoverFocus(widget, trigger)
		if not widget then return false end
		if widget == trigger or widget == root then return true end
		if partners[widget] or stripAnchors[widget] then return true end
		return M.variables.moveHandleSet and M.variables.moveHandleSet[widget] == root
	end

	local function hasInteractiveFocusInFront(trigger)
		if not GetMouseFoci then return false end
		for _, focus in ipairs(GetMouseFoci()) do
			if not isMoverFocus(focus, trigger)
				and (readMouseHandlerState(focus, "IsMouseClickEnabled")
					or readMouseHandlerState(focus, "IsMouseWheelEnabled")) then
				return true
			end
		end
		return false
	end

	local function beginDrag(trigger, btn)
		if btn and btn ~= "LeftButton" then return end
		if not panelIsActive(panel) then return end
		if not moveModifierHeld() then return end
		if combatMutationRestricted(root, panel) then return end
		if hasInteractiveFocusInFront(trigger) then return end
		M.functions.landBeforeDrag(root, panel)
		c.dragging = true
		root:StartMoving()
	end

	local function endDrag(_, btn)
		if btn and btn ~= "LeftButton" then return end
		if not panelIsActive(panel) then return end
		if combatMutationRestricted(root, panel) then return end
		if not c.dragging then return end
		root:StopMovingOrSizing()
		c.dragging = false
		M.functions.StoreFramePosition(root, panel)
		if panel.keepTwoPointSize or usesNativePlacement(root, panel) then M.functions.applyFrameSettings(root, panel) end
		if ns.UIKit and ns.UIKit.ScheduleRefreshRoundedSurfaces then
			ns.UIKit.ScheduleRefreshRoundedSurfaces(root)
		end
	end

	local function pushScale(next)
		local row = storageRowForPanel(panel)
		if row then row.scale = next end
		if combatMutationRestricted(root, panel) then
			M.functions.deferApply(root, panel)
			return
		end
		if usesNativePlacement(root, panel) or (root.IsProtected and root:IsProtected()) then
			securePlace(root, nil, nil, nil, next)
		elseif root.SetScale then
			root:SetScale(next)
		end
		if ns.UIKit and ns.UIKit.ScheduleRefreshRoundedSurfaces then
			ns.UIKit.ScheduleRefreshRoundedSurfaces(root)
		end
	end

	local function nudgeScale(delta)
		if usesNativePlacement(root, panel) then return end
		if not panelIsActive(panel) then return end
		if not db.scaleEnabled then return end
		if not scaleModifierHeld() then return end
		local row = storageRowForPanel(panel)
		local cur = row and row.scale
		if type(cur) ~= "number" and root.GetScale then cur = root:GetScale() end
		cur = clampScale(cur or 1)
		pushScale(clampScale(cur + delta * SCALE_STEP))
	end

	local function resetScaleAndLayout(_, btn)
		if btn ~= "RightButton" then return end
		if not panelIsActive(panel) then return end
		if not scaleModifierHeld() then return end
		pushScale(1)
		local row = storageRowForPanel(panel)
		clearSavedOffset(panel, row)
		if c.blizzardAnchors then
			c.applyingLayout = true
			restoreAnchors(root)
			c.applyingLayout = false
		end
	end

	c.onWheelScale = function(d) nudgeScale(d) end
	local avoidRootHooks = panel.secureFrame

	local function trackScaleHover(widget)
		if not widget or leafHas(widget, "hover") then return end
		leafMark(widget, "hover")
		widget:HookScript("OnEnter", function()
			if not panelIsActive(panel) then return end
			M.variables.scaleUnderMouse[widget] = true
			M.functions.CheckScaleWheelCapture()
		end)
		widget:HookScript("OnLeave", function()
			M.variables.scaleUnderMouse[widget] = nil
			M.functions.CheckScaleWheelCapture()
		end)
		if widget:IsMouseOver() then
			local function bump()
				if panelIsActive(panel) and widget:IsMouseOver() then
					M.variables.scaleUnderMouse[widget] = true
					M.functions.CheckScaleWheelCapture()
				end
			end
			if RunNextFrame then RunNextFrame(bump)
			elseif C_Timer and C_Timer.After then C_Timer.After(0, bump)
			else bump() end
		end
	end

	local function pinScaleTree(widget)
		if not widget or leafHas(widget, "pin") then return end
		if widget.IsForbidden and widget:IsForbidden() then return end
		leafMark(widget, "pin")
		M.variables.scalePin[widget] = root
		trackScaleHover(widget)
	end

	local function hookResetClick(widget)
		if not widget or leafHas(widget, "resetClick") then return end
		leafMark(widget, "resetClick")
		widget:HookScript("OnMouseUp", resetScaleAndLayout)
	end

	local function registerDragHandle(h)
		if not h then return end
		M.variables.moveHandleSet[h] = root
		trackScaleHover(h)
		hookResetClick(h)
	end

	if not avoidRootHooks then
		pinScaleTree(root)
		hookResetClick(root)
	end

	local refreshScalePaths
	if panel.scalePaths and not avoidRootHooks then
		local function wireScalePath(p)
			local w = objectFromDottedPath(p)
			if w and not restrictedSurface(w) then
				pinScaleTree(w)
				hookResetClick(w)
			end
		end
		refreshScalePaths = function()
			for _, p in ipairs(panel.scalePaths) do wireScalePath(p) end
		end
		refreshScalePaths()
		root:HookScript("OnShow", refreshScalePaths)
	end

	local function makeDragStrip(anchor)
		if not anchor or restrictedSurface(anchor) then return nil end
		stripAnchors[anchor] = true
		local strip
		local ok = ns.SafeCall("chain-next", function()
			strip = CreateFrame("Frame", nil, anchor, "PanelDragBarTemplate")
		end)
		if not ok or not strip then strip = CreateFrame("Frame", nil, anchor) end
		strip.onDragStartCallback = function() return false end
		strip.onDragStopCallback = function() return false end
		local function layoutStrip()
			strip:SetAllPoints(anchor)
			if strip.SetFrameStrata and anchor.GetFrameStrata then
				strip:SetFrameStrata(anchor:GetFrameStrata())
			end
			local anchorLevel = anchor.GetFrameLevel and anchor:GetFrameLevel() or 0
			strip:SetFrameLevel(math.max(anchorLevel + 60, 60))
		end
		strip.target = root
		strip._QUI_layout = layoutStrip
		layoutStrip()
		if not InCombatLockdown() then
			if strip.SetPropagateMouseMotion then strip:SetPropagateMouseMotion(true) end
			if strip.SetPropagateMouseClicks then strip:SetPropagateMouseClicks(true) end
		end
		if strip.EnableMouse then strip:EnableMouse(true) end
		if strip.RegisterForDrag then strip:RegisterForDrag("LeftButton") end
		strip:HookScript("OnDragStart", beginDrag)
		strip:HookScript("OnDragStop", endDrag)
		registerDragHandle(strip)
		return strip
	end

	c.dragPartners = partners

	local function wireDirectDrag(surface)
		if not surface or leafHas(surface, "directDrag") then return end
		if surface.IsForbidden and surface:IsForbidden() then return end
		if restrictedSurface(surface) then return end
		leafMark(surface, "directDrag")
		rememberInteraction(surface)
		if surface ~= root then partners[surface] = true end
		if surface.EnableMouse then surface:EnableMouse(true) end
		surface:HookScript("OnMouseDown", beginDrag)
		surface:HookScript("OnMouseUp", endDrag)
		pinScaleTree(surface)
		hookResetClick(surface)
	end

	local useStripOverlay = false
	if not panel.disableMove then
		if avoidRootHooks then
			useStripOverlay = true
		else
			useStripOverlay = panel.useRootHandle
			if useStripOverlay == nil then useStripOverlay = root:IsProtected() end
		end
	end

	local refreshDynamicHandles
	if not panel.disableMove then
		if useStripOverlay then
			if panel.useRootHandle ~= false then c.stripOnRoot = makeDragStrip(root) end
			c.stripChildren = c.stripChildren or {}
			if panel.handles then
				local function stripForPath(p)
					local a = objectFromDottedPath(p)
					if not a or c.stripChildren[a] then return end
					if a.IsForbidden and a:IsForbidden() then return end
					c.stripChildren[a] = makeDragStrip(a)
				end
				for _, p in ipairs(panel.handles) do stripForPath(p) end
				refreshDynamicHandles = function()
					for _, p in ipairs(panel.handles) do stripForPath(p) end
				end
				if not avoidRootHooks then
					root:HookScript("OnShow", refreshDynamicHandles)
				end
			end
		else
			wireDirectDrag(root)
			if panel.handles then
				local function wireHandlePath(p)
					local a = objectFromDottedPath(p)
					if a then wireDirectDrag(a) end
				end
				refreshDynamicHandles = function()
					for _, p in ipairs(panel.handles) do wireHandlePath(p) end
				end
				refreshDynamicHandles()
				if not avoidRootHooks then
					root:HookScript("OnShow", refreshDynamicHandles)
				end
			end
		end
	end

	if refreshScalePaths or refreshDynamicHandles then
		c.refreshDynamicSurfaces = function()
			if refreshScalePaths then refreshScalePaths() end
			if refreshDynamicHandles then refreshDynamicHandles() end
		end
	end

	if not panel.disableMove and panel.id == "CharacterFrame" then
		local topHost = root._QUI_BlizzardMoverCharTopDrag
		if not topHost then
			topHost = CreateFrame("Frame", nil, root)
			root._QUI_BlizzardMoverCharTopDrag = topHost
		end
		local topH = 36
		local rightInset = 140
		local function layoutCharTopDragHost(self)
			local h = self._QUI_BlizzardMoverCharTopDrag
			if not h then return end
			h:ClearAllPoints()
			h:SetPoint("TOPLEFT", self, "TOPLEFT", 0, 0)
			h:SetPoint("TOPRIGHT", self, "TOPRIGHT", -rightInset, 0)
			h:SetHeight(topH)
			local rll = self:GetFrameLevel() or 0
			h:SetFrameLevel(math.max(rll + 55, 25))
		end
		layoutCharTopDragHost(root)
		topHost:EnableMouse(true)
		topHost:Show()
		if useStripOverlay then
			if not c.stripCharacterTop then
				c.stripCharacterTop = makeDragStrip(topHost)
			end
		else
			wireDirectDrag(topHost)
		end
		if not leafHas(root, "charTopDragOnShow") then
			leafMark(root, "charTopDragOnShow")
			root:HookScript("OnShow", function(self)
				layoutCharTopDragHost(self)
			end)
		end
	end

	local function reassertLayout(self)
		if usesNativePlacement(self, panel) then
			if not c.dragging and not c.applyingLayout then M.functions.applyFrameSettings(self, panel) end
			return
		end
		if not panelIsActive(panel) then return end
		if c.dragging or c.applyingLayout then return end
		local row = storageRowForPanel(panel)
		local saved = readSavedOffset(panel, row)
		local hasPos = saved and saved.point and saved.x ~= nil and saved.y ~= nil
		local sc = storedScaleValue(row)
		if not hasPos and not sc then return end
		if combatMutationRestricted(self, panel) then
			M.functions.deferApply(self, panel)
			return
		end
		c.applyingLayout = true
		if panel.proxyParent and not panel.keepTwoPointSize then
			if hasPos then
				securePlace(self, saved.point, saved.x, saved.y, sc)
			elseif sc then
				securePlace(self, nil, nil, nil, sc)
			end
		else
			if hasPos then
				if panel.keepTwoPointSize then
					applyDualCornerSize(self, saved.x, saved.y, saved.point, saved.point)
				else
					self:ClearAllPoints()
					self:SetPoint(saved.point, UIParent, saved.point, saved.x, saved.y)
				end
			end
			if sc and self.SetScale then self:SetScale(sc) end
		end
		c.applyingLayout = false
		if ns.UIKit and ns.UIKit.ScheduleRefreshRoundedSurfaces then
			ns.UIKit.ScheduleRefreshRoundedSurfaces(self)
		end
	end

	local reassertQueued = false
	local function reassertLayoutSoon()
		if reassertQueued then return end
		if c.dragging or c.applyingLayout then return end
		if not panelIsActive(panel) then return end
		reassertQueued = true
		local function runReassert()
			reassertQueued = false
			reassertLayout(root)
		end
		if RunNextFrame then
			RunNextFrame(runReassert)
		elseif C_Timer and C_Timer.After then
			C_Timer.After(0, runReassert)
		else
			runReassert()
		end
	end

	local function raiseShownFrame(frame)
		if not panelIsActive(panel) then return end
		if not InCombatLockdown() and frame.Raise then frame:Raise() end
		selectForegroundFrame(frame)
	end

	if panel.secureFrame then
		local function savedPositionDrifted(f)
			if c.dragging or c.applyingLayout then return false end
			if InCombatLockdown() then return false end
			if panel.proxyParent then return false end
			if not panelIsActive(panel) then return false end
			local row = storageRowForPanel(panel)
			local saved = readSavedOffset(panel, row)
			if not (saved and saved.point and saved.x ~= nil and saved.y ~= nil) then return false end
			local ok, pt, rel, relPt, x, y = pcall(f.GetPoint, f, 1)
			if not ok then return false end
			if issecretvalue and (issecretvalue(pt) or issecretvalue(rel)
				or issecretvalue(relPt) or issecretvalue(x) or issecretvalue(y)) then
				return false
			end
			if usesNativePlacement(f, panel) then
				local anchor = c.nativePlacedAnchor
				if not anchor then return false end
				return pt ~= anchor[1] or rel ~= anchor[2] or relPt ~= anchor[3]
					or type(x) ~= "number" or type(y) ~= "number"
					or math.abs(x - anchor[4]) > 0.5 or math.abs(y - anchor[5]) > 0.5
			end
			if not pt then return true end
			if pt ~= saved.point or rel ~= UIParent or relPt ~= saved.point then return true end
			if type(x) ~= "number" or type(y) ~= "number" then return true end
			return math.abs(x - saved.x) > 0.5 or math.abs(y - saved.y) > 0.5
		end

		local function readRootShown()
			local okShown, rawShown
			if ns.SafeCallMethod then
				okShown, rawShown = ns.SafeCallMethod("secret-probe", root, "IsShown")
			elseif ns.SafeCall and root and type(root.IsShown) == "function" then
				okShown, rawShown = ns.SafeCall("secret-probe", root.IsShown, root)
			else
				return nil
			end
			if not okShown or (issecretvalue and issecretvalue(rawShown)) then
				return nil
			end
			return rawShown and true or false
		end

		local wasShown = readRootShown() == true
		if wasShown then panelShownSet(panel)[root] = true end
		local reassertTicks = 0
		local driftElapsed = 0
		local retryElapsed = 0
		local parentHiddenElapsed = 0
		local pendingShow = false
		local retryShown = false
		local parentHidden = false
		local activeHidePending = false
		local disabledHidePending = false
		local needsHideCleanup = false
		local hideQueued = false
		local DRIFT_CHECK_INTERVAL = 0.05
		local PARENT_HIDDEN_CHECK_INTERVAL = 0.25

		-- TAINT SAFETY: Child sentinel observes show/hide without calling
		-- HookScript/hooksecurefunc on `root`, and never mutates layout
		-- synchronously inside ShowUIPanel/HideUIPanel. All active secure
		-- panels share one module-level `secureCoord.frame` that stays hidden
		-- (0 OnUpdate cost) when idle and throttles steady-state drift before
		-- probing root:IsShown().
		local sentinel = CreateFrame("Frame", nil, root)
		c.secureSentinel = sentinel

		local function runHideCleanup()
			clearOpenPosition(panel, root)
			if not panel.skipOnHide and db and db.positionPersistence == "close" and usesNativePlacement(root, panel) then
				restoreNativePanelLayout(root)
			end
			if not panel.skipOnHide
				and db and (db.positionPersistence or "reset") == "close"
				and panelIsActive(panel)
				and not c.dragging and not c.applyingLayout
				and not combatMutationRestricted(root, panel)
				and c.blizzardAnchors then
				c.applyingLayout = true
				restoreAnchors(root)
				c.applyingLayout = false
			end
		end

		local coordEntry = {}

		local function scheduleDeferredHide()
			if hideQueued then return end
			hideQueued = true
			local function flushHide()
				hideQueued = false
				if not needsHideCleanup then return end
				local curShown = readRootShown()
				if curShown == nil then
					retryShown = true
					retryElapsed = 0
					if panelIsActive(panel) then
						activateSecureEntry(coordEntry)
					end
					return
				end
				needsHideCleanup = false
				if db and db.enabled then
					runHideCleanup()
				end
				if curShown == true then
					pendingShow = true
					if panelIsActive(panel) then
						activateSecureEntry(coordEntry)
					end
					return
				end
				wasShown = false
				reassertTicks = 0
				driftElapsed = 0
				retryElapsed = 0
				parentHiddenElapsed = 0
				c.foregroundShowHandled = nil
			end
			if RunNextFrame then
				RunNextFrame(flushHide)
			elseif C_Timer and C_Timer.After then
				C_Timer.After(0, flushHide)
			else
				flushHide()
			end
		end

		coordEntry.tick = function(elapsed)
			if not panelIsActive(panel) then
				pendingShow = false
				retryShown = false
				reassertTicks = 0
				driftElapsed = 0
				retryElapsed = 0
				parentHiddenElapsed = 0
				return false
			end

			-- While hidden behind an ancestor (e.g. UIParent / Alt+Z), poll root:IsShown()
			-- at low frequency (4 Hz) so closing the panel while the UI is hidden still
			-- runs hide cleanup and resets wasShown before the next open.
			if parentHidden and not pendingShow and not retryShown and not needsHideCleanup then
				if type(elapsed) == "number" then
					parentHiddenElapsed = parentHiddenElapsed + elapsed
					if parentHiddenElapsed < PARENT_HIDDEN_CHECK_INTERVAL then
						return true
					end
					parentHiddenElapsed = 0
				end
				local isShown = readRootShown()
				if isShown == nil then
					return true
				end
				if not isShown then
					wasShown = false
					parentHidden = false
					local shouldCleanup = not disabledHidePending
					activeHidePending = false
					disabledHidePending = false
					c.deferApplyUntilVisibility = nil
					reassertTicks = 0
					driftElapsed = 0
					c.foregroundShowHandled = nil
					if shouldCleanup then
						runHideCleanup()
					else
						clearOpenPosition(panel, root)
					end
					return false
				end
				return true
			end

			-- Steady-state drift monitoring: throttle BEFORE probing root:IsShown().
			if not pendingShow and not retryShown and not needsHideCleanup and reassertTicks == 0 then
				if not (wasShown and panel.reassertOnDrift) then
					return false
				end
				if type(elapsed) == "number" then
					driftElapsed = driftElapsed + elapsed
					if driftElapsed < DRIFT_CHECK_INTERVAL then
						return true
					end
					driftElapsed = 0
				end
				local isShown = readRootShown()
				if isShown == nil then
					retryShown = true
					retryElapsed = 0
					return true
				end
				if not isShown then
					wasShown = false
					c.foregroundShowHandled = nil
					runHideCleanup()
					return false
				end
				if savedPositionDrifted(root) then
					reassertLayout(root)
				end
				return true
			end

			if retryShown and type(elapsed) == "number" then
				retryElapsed = retryElapsed + elapsed
				if retryElapsed < DRIFT_CHECK_INTERVAL then
					return true
				end
				retryElapsed = 0
			end

			local isShown = readRootShown()
			if isShown == nil then
				retryShown = true
				retryElapsed = 0
				return true
			end
			retryShown = false
			retryElapsed = 0

			-- If we retried after an unreadable IsShown during ancestor-hide (e.g. Alt+Z)
			-- and sentinel:OnShow has NOT fired, the ancestor is still hidden: stay in
			-- low-frequency parentHidden monitoring instead of resuming active/drift state.
			if parentHidden and not pendingShow and not needsHideCleanup then
				if isShown then
					wasShown = true
					activeHidePending = true
					parentHiddenElapsed = 0
					disabledHidePending = false
					if c.deferApplyUntilVisibility then
						c.deferApplyUntilVisibility = nil
						M.functions.applyFrameSettings(root, panel)
					end
					return true
				end
				parentHidden = false
				parentHiddenElapsed = 0
				local shouldCleanup = wasShown and not disabledHidePending
				activeHidePending = false
				disabledHidePending = false
				c.deferApplyUntilVisibility = nil
				if shouldCleanup then
					wasShown = false
					reassertTicks = 0
					driftElapsed = 0
					c.foregroundShowHandled = nil
					runHideCleanup()
				else
					wasShown = false
					reassertTicks = 0
					driftElapsed = 0
					c.foregroundShowHandled = nil
					clearOpenPosition(panel, root)
				end
				return false
			end

			if needsHideCleanup then
				needsHideCleanup = false
				if db and db.enabled then
					runHideCleanup()
				end
				if not isShown then
					wasShown = false
					pendingShow = false
					parentHidden = false
					parentHiddenElapsed = 0
					reassertTicks = 0
					driftElapsed = 0
					c.foregroundShowHandled = nil
					return false
				end
			end

			local becameShown = isShown and not wasShown
			local resumedFromParentHide = isShown and wasShown and parentHidden
			local becameHidden = (not isShown) and wasShown
			local skipDisabledHideCleanup = disabledHidePending
			local deferredApply = c.deferApplyUntilVisibility
			wasShown = isShown
			pendingShow = false
			parentHidden = false
			parentHiddenElapsed = 0
			activeHidePending = false
			disabledHidePending = false
			c.deferApplyUntilVisibility = nil

			if becameShown then
				if refreshDynamicHandles then refreshDynamicHandles() end
				reconcileOpenPositionOnShow(panel, root)
				if not c.blizzardAnchors then rememberAnchors(root) end
				M.functions.applyFrameSettings(root, panel)
				if not c.foregroundShowHandled then raiseShownFrame(root) end
				reassertTicks = 5
				driftElapsed = 0
			elseif resumedFromParentHide then
				-- Root itself never hid (e.g., UIParent / Alt+Z toggle): resume monitoring
				-- without clearing temporary close-persistence positions or forcing layout
				-- onto panels without reassertOnDrift.
				if refreshDynamicHandles then refreshDynamicHandles() end
				if deferredApply then M.functions.applyFrameSettings(root, panel) end
				driftElapsed = 0
			elseif becameHidden then
				reassertTicks = 0
				driftElapsed = 0
				c.foregroundShowHandled = nil
				if skipDisabledHideCleanup then
					clearOpenPosition(panel, root)
				else
					runHideCleanup()
				end
				return false
			elseif isShown and deferredApply then
				M.functions.applyFrameSettings(root, panel)
			end
			c.foregroundShowHandled = nil

			if reassertTicks > 0 then
				reassertTicks = reassertTicks - 1
				if refreshDynamicHandles then refreshDynamicHandles() end
				reassertLayout(root)
				if reassertTicks > 0 then
					return true
				end
				return isShown and panel.reassertOnDrift and true or false
			end

			if isShown and panel.reassertOnDrift then
				if savedPositionDrifted(root) then
					reassertLayout(root)
				end
				return true
			end
			return false
		end

		sentinel:SetScript("OnShow", function()
			activeHidePending = false
			if not panelIsActive(panel) then
				parentHidden = false
				retryShown = false
				disabledHidePending = false
				c.deferApplyUntilVisibility = nil
				return
			end
			retryShown = false
			retryElapsed = 0
			parentHiddenElapsed = 0
			disabledHidePending = false
			pendingShow = true
			activateSecureEntry(coordEntry)
		end)
		sentinel:SetScript("OnHide", function()
			local isShown = readRootShown()
			if isShown == false then
				pendingShow = false
				retryShown = false
				retryElapsed = 0
				parentHidden = false
				parentHiddenElapsed = 0
				activeHidePending = false
				disabledHidePending = false
				c.deferApplyUntilVisibility = nil
				reassertTicks = 0
				driftElapsed = 0
				deactivateSecureEntry(coordEntry)
				if not panelIsActive(panel) then
					wasShown = false
					needsHideCleanup = false
					c.foregroundShowHandled = nil
					clearOpenPosition(panel, root)
					return
				end
				if wasShown then
					wasShown = false
					c.foregroundShowHandled = nil
					needsHideCleanup = true
					scheduleDeferredHide()
				elseif needsHideCleanup then
					scheduleDeferredHide()
				end
			elseif isShown == true then
				-- Ancestor (e.g., UIParent / Alt+Z) hid while root stays shown.
				parentHidden = true
				parentHiddenElapsed = 0
				pendingShow = false
				retryShown = false
				retryElapsed = 0
				reassertTicks = 0
				driftElapsed = 0
				if panelIsActive(panel) then
					activeHidePending = wasShown
					disabledHidePending = false
					activateSecureEntry(coordEntry)
				else
					activeHidePending = false
					disabledHidePending = wasShown
					deactivateSecureEntry(coordEntry)
				end
			else
				-- Unreadable IsShown during hide; retry on coordinator until readable.
				parentHidden = true
				parentHiddenElapsed = 0
				pendingShow = false
				retryShown = true
				retryElapsed = 0
				reassertTicks = 0
				driftElapsed = 0
				if panelIsActive(panel) then
					activeHidePending = wasShown
					disabledHidePending = false
					activateSecureEntry(coordEntry)
				else
					activeHidePending = false
					disabledHidePending = wasShown
					deactivateSecureEntry(coordEntry)
				end
			end
		end)

		c.refreshSecureWatcher = function(on)
			-- Keep sentinel shown even while disabled (0 OnUpdate cost) so closing
			-- a panel while disabled still clears temporary close-persistence positions.
			sentinel:Show()
			if not on then
				pendingShow = false
				retryShown = false
				retryElapsed = 0
				activeHidePending = false
				needsHideCleanup = false
				parentHiddenElapsed = 0
				c.deferApplyUntilVisibility = nil
				reassertTicks = 0
				driftElapsed = 0
				deactivateSecureEntry(coordEntry)
				local curShown = readRootShown()
				if curShown == false then
					wasShown = false
					parentHidden = false
					disabledHidePending = false
					clearOpenPosition(panel, root)
				elseif wasShown then
					disabledHidePending = true
				end
				return
			end
			local curShown = readRootShown()
			if curShown == nil then
				retryShown = true
				retryElapsed = 0
				if disabledHidePending then
					c.deferApplyUntilVisibility = true
				end
				activateSecureEntry(coordEntry)
				return
			end
			if curShown == false then
				local awaitingHideConfirm = activeHidePending and wasShown
				wasShown = false
				pendingShow = false
				retryShown = false
				retryElapsed = 0
				parentHidden = false
				parentHiddenElapsed = 0
				activeHidePending = false
				disabledHidePending = false
				c.deferApplyUntilVisibility = nil
				reassertTicks = 0
				driftElapsed = 0
				c.foregroundShowHandled = nil
				clearOpenPosition(panel, root)
				if awaitingHideConfirm then
					needsHideCleanup = true
				end
				if needsHideCleanup then
					scheduleDeferredHide()
				end
				deactivateSecureEntry(coordEntry)
				return
			end
			disabledHidePending = false
			c.deferApplyUntilVisibility = nil
			if not pendingShow then
				wasShown = true
			end
			activeHidePending = parentHidden and wasShown
			if pendingShow or parentHidden or reassertTicks > 0 or panel.reassertOnDrift then
				activateSecureEntry(coordEntry)
			else
				deactivateSecureEntry(coordEntry)
			end
		end
	else
		local reassertHook = panel.deferReassert and reassertLayoutSoon or reassertLayout
		hooksecurefunc(root, "SetPoint", reassertHook)

		local okSeed, seedShown = pcall(root.IsShown, root)
		if okSeed and not (issecretvalue and issecretvalue(seedShown)) and seedShown then
			panelShownSet(panel)[root] = true
		end

		root:HookScript("OnShow", function(self)
			reconcileOpenPositionOnShow(panel, self)
			if not ctx(self).blizzardAnchors then rememberAnchors(self) end
			if panel.proxyParent then
				reassertLayoutSoon()
			else
				M.functions.applyFrameSettings(self, panel)
			end
			raiseShownFrame(self)
		end)

		if not panel.skipOnHide then
			root:HookScript("OnHide", function(self)
				clearOpenPosition(panel, self)
				if db.positionPersistence == "close" and usesNativePlacement(self, panel) then restoreNativePanelLayout(self) end
				if (db.positionPersistence or "reset") ~= "close" then return end
				if not panelIsActive(panel) then return end
				if c.dragging or c.applyingLayout then return end
				if combatMutationRestricted(self, panel) then return end
				if not c.blizzardAnchors then return end
				c.applyingLayout = true
				restoreAnchors(self)
				c.applyingLayout = false
			end)
		end
	end

	local function setStripVisible(strip, on)
		if not strip then return end
		if on and strip._QUI_layout then strip._QUI_layout() end
		if strip.EnableMouse then strip:EnableMouse(on) end
		if strip.SetShown then strip:SetShown(on) end
	end

	function c.refresh()
		local on = panelIsActive(panel)
		if c.refreshSecureWatcher then c.refreshSecureWatcher(on) end
		if on and c.refreshDynamicSurfaces then c.refreshDynamicSurfaces() end
		if not panel.disableMove then
			applyInteractionBaseline(root, panel, on, useStripOverlay)
			for surf in pairs(partners) do
				applyLeafInteraction(surf, on)
			end
			setStripVisible(c.stripOnRoot, on)
			setStripVisible(c.stripCharacterTop, on)
			if c.stripChildren then
				for _, strip in pairs(c.stripChildren) do setStripVisible(strip, on) end
			end
		end
		if not on then
			if usesNativePlacement(root, panel) then restoreNativePanelLayout(root) end
			M.variables.scaleUnderMouse[root] = nil
			for surf in pairs(partners) do M.variables.scaleUnderMouse[surf] = nil end
			if c.stripOnRoot then M.variables.scaleUnderMouse[c.stripOnRoot] = nil end
			if c.stripCharacterTop then M.variables.scaleUnderMouse[c.stripCharacterTop] = nil end
			if c.stripChildren then
				for _, strip in pairs(c.stripChildren) do M.variables.scaleUnderMouse[strip] = nil end
			end
		else
			local function hover(w)
				if w and w:IsMouseOver() then M.variables.scaleUnderMouse[w] = true end
			end
			if not avoidRootHooks then
				hover(root)
				for surf in pairs(partners) do hover(surf) end
			end
			hover(c.stripOnRoot)
			hover(c.stripCharacterTop)
			if c.stripChildren then
				for _, strip in pairs(c.stripChildren) do hover(strip) end
			end
		end
		M.functions.CheckScaleWheelCapture()
	end

	c.refresh()
end

local function addonsSatisfied(panel)
	local need = requiredAddonsForPanel(panel)
	if #need == 0 then return true end
	for _, n in ipairs(need) do
		if isAddonLoaded(n) then return true end
	end
	return false
end

function M.functions.TryHookEntry(entry)
	local panel = resolvePanel(entry)
	if not panel or not addonsSatisfied(panel) or not panelIsActive(panel) then return end
	for _, path in ipairs(panel.names or {}) do
		local f = objectFromDottedPath(path)
		if f then
			local alreadyHooked = rootContext[f] ~= nil
			M.functions.createHooks(f, panel)
			local deferApply = false
			if alreadyHooked then
				local c = rootContext[f]
				if c and c.refreshSecureWatcher then
					c.refreshSecureWatcher(true)
					deferApply = c.deferApplyUntilVisibility == true
				end
			end
			if not deferApply then
				M.functions.applyFrameSettings(f, panel)
			end
		end
	end
end

function M.functions.TryHookAll()
	for _, panel in ipairs(R.panelList) do
		M.functions.TryHookEntry(panel)
	end
end

function M.functions.UpdateHandleState(entry)
	local panel = resolvePanel(entry)
	if not panel then return end
	for _, path in ipairs(panel.names or {}) do
		local f = objectFromDottedPath(path)
		local c = f and ctx(f)
		if c and c.refresh then c.refresh() end
	end
end

function M.functions.RefreshEntry(entry)
	M.functions.TryHookEntry(entry)
	M.functions.UpdateHandleState(entry)
	local panel = resolvePanel(entry)
	if not panel then return end
	if panel.id == "CollectionsJournal" then tweakWardrobeSecondaryLabel() end
	if panel.id == "PlayerChoiceFrame" and PlayerChoiceFrame then installPlayerChoiceLayoutGuard(PlayerChoiceFrame) end
end

function M.functions.ApplyAll()
	for _, panel in ipairs(R.panelList) do
		M.functions.RefreshEntry(panel)
	end
end

function M.functions.ClearSessionPositions()
	local sp = M.variables.sessionPositions
	if sp then wipe(sp) end
	local op = M.variables.openPositions
	if op then wipe(op) end
	if db and db.positionPersistence ~= "reset" then
		for frame, c in pairs(rootContext) do
			if c.nativePanelLayout then restoreNativePanelLayout(frame) end
		end
	end
end

function M.functions.InitRegistry()
	if M.variables.registryInitialized then return end
	syncDbFromProfile()
	if not db then return end
	local pack = M._FrameRegistryData
	if not pack then return end
	M.functions.EnsureScaleCaptureFrame()
	for gid, meta in pairs(pack.groups or {}) do
		local ord = pack.groupOrder and pack.groupOrder[gid] or meta.order
		M.functions.RegisterGroup(gid, meta.label, { order = ord, expanded = meta.expanded })
	end
	for _, def in ipairs(pack.frames or {}) do
		if pack.groupOrder and def.group and def.groupOrder == nil then
			def.groupOrder = pack.groupOrder[def.group]
		end
		M.functions.RegisterFrame(def)
	end
	M.variables.registryInitialized = true
end

local function onAddonLoaded(name)
	if name == ADDON_NAME then
		for _, panel in ipairs(R.waitingOnPanel or {}) do
			M.functions.TryHookEntry(panel)
		end
	end
	if name == "Blizzard_Collections" then tweakWardrobeSecondaryLabel() end
	if name == "Blizzard_PlayerChoice" and PlayerChoiceFrame then installPlayerChoiceLayoutGuard(PlayerChoiceFrame) end
	local list = R.addonToPanels and R.addonToPanels[name]
	if list then
		for _, panel in ipairs(list) do M.functions.TryHookEntry(panel) end
	end
end

function M.functions.flushCombatWork()
	syncDbFromProfile()
	for frame, c in pairs(rootContext) do
		if c.pendingNativeRestore then restoreNativePanelLayout(frame) end
	end
	for f, panel in pairs(M.variables.combatQueue) do
		M.variables.combatQueue[f] = nil
		if f then M.functions.createHooks(f, panel) end
	end
	for f, panel in pairs(M.variables.pendingApply) do
		M.variables.pendingApply[f] = nil
		if f then M.functions.applyFrameSettings(f, panel) end
	end
end

local eventFrame

local function attachEventFrame()
	if eventFrame then return end
	eventFrame = CreateFrame("Frame")
	eventFrame:RegisterEvent("ADDON_LOADED")
	eventFrame:SetScript("OnEvent", function(_, _, a1)
		syncDbFromProfile()
		onAddonLoaded(a1)
	end)
	if C_AddOns.IsAddOnLoaded("Blizzard_Collections") then tweakWardrobeSecondaryLabel() end
	if C_AddOns.IsAddOnLoaded("Blizzard_PlayerChoice") and PlayerChoiceFrame then installPlayerChoiceLayoutGuard(PlayerChoiceFrame) end
end

local function initRegistryAndHooks()
	M.functions.InitRegistry()
	M.functions.TryHookAll()
end

local function boot(core)
	syncDbFromProfile()
	if M._FrameRegistryData then
		initRegistryAndHooks()
	else
		C_Timer.After(0, initRegistryAndHooks)
	end
	attachEventFrame()
	if core and core.db and core.db.RegisterCallback then
		local sink = {}
		function sink:OnProfileChanged()
			syncDbFromProfile()
			M.functions.ApplyAll()
		end
		core.db.RegisterCallback(sink, "OnProfileChanged", "OnProfileChanged")
		core.db.RegisterCallback(sink, "OnProfileCopied", "OnProfileChanged")
		core.db.RegisterCallback(sink, "OnProfileReset", "OnProfileChanged")
	end
end

if ns.Addon and ns.Addon.RegisterPostInitialize then
	ns.Addon:RegisterPostInitialize(function(core)
		boot(core)
	end)
end
