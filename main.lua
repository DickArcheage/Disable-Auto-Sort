local api = require("api")

local disable_auto_sort_addon = {
	name = "Disable Auto-Sort",
	author = "Dick",
	version = "1.2",
	desc = "Disables Auto-Sort Button"
}

-- Words that identify the sort control (matched against widget keys and button text, case-insensitive)
local KEYWORDS = { "sort", "arrange" }
-- How often (msec) to re-apply the disabled state in case the game resets it (e.g. when the bag opens)
local ENFORCE_INTERVAL = 400
-- How often (msec) to look for the button again while none has been found yet
local SCAN_INTERVAL = 5000

local found = {}
local foundSet = {}
local enforceTimer = 0
local scanTimer = 0
local reportedNone = false
local isLoaded = false
local settings = nil
local featureEnabled = true
local settingsWindow = nil
local settingsCheckbox = nil

local SETTINGS_FILE = "Disable_Auto_Sort_settings.lua"

local function saveFeatureSetting()
	pcall(function()
		api.File:Write(SETTINGS_FILE, { enabled = featureEnabled == true })
	end)
end

local function loadFeatureSetting()
	local ok, saved = pcall(function() return api.File:Read(SETTINGS_FILE) end)
	if ok and type(saved) == "table" and type(saved.enabled) == "boolean" then
		featureEnabled = saved.enabled
	elseif settings ~= nil and type(settings.enabled) == "boolean" then
		-- Migrate the previous version's checkbox value into the private save.
		featureEnabled = settings.enabled
	else
		featureEnabled = true
	end
	saveFeatureSetting()
end

local function isEnabled()
	return featureEnabled
end

local function noop() end

local function matchesKeyword(str)
	if type(str) ~= "string" then return false end
	str = string.lower(str)
	for _, word in ipairs(KEYWORDS) do
		if string.find(str, word, 1, true) then return true end
	end
	return false
end

local function isWidget(v)
	local t = type(v)
	if t ~= "table" and t ~= "userdata" then return false end
	local ok, result = pcall(function()
		return type(v.Show) == "function" and type(v.SetHandler) == "function"
	end)
	return ok and result == true
end

local function getText(w)
	local ok, text = pcall(function()
		if type(w.GetText) == "function" then return w:GetText() end
		return nil
	end)
	if ok then return text end
	return nil
end

local function getOriginalOnClick(widget)
	local ok, handler = pcall(function()
		if type(widget.GetHandler) == "function" then
			return widget:GetHandler("OnClick")
		end
		return nil
	end)
	if ok and type(handler) == "function" then
		return handler
	end
	local okField, fieldHandler = pcall(function() return widget.OnClick end)
	if okField and type(fieldHandler) == "function" then
		return fieldHandler
	end
	return nil
end

-- Note: the button is deliberately NOT hidden. Hiding it makes the game re-flow the
-- other bag icons. It is disabled (matching the native disabled button style) and its
-- click is swallowed (when the original handler can be restored), while keeping it
-- clickable/hoverable so the tooltip still shows.
local function disable(entry)
	local w = entry.widget
	pcall(function() if w.Enable then w:Enable(false) end end)
	pcall(function() if w.Clickable then w:Clickable(true) end end)
	if entry.origOnClick then
		pcall(function() w:SetHandler("OnClick", noop) end)
	end
end

local function restore(entry)
	local w = entry.widget
	if entry.origOnClick then
		pcall(function() w:SetHandler("OnClick", entry.origOnClick) end)
	end
	pcall(function() if w.SetAlpha then w:SetAlpha(1) end end)
	pcall(function() if w.Clickable then w:Clickable(true) end end)
	pcall(function() if w.Enable then w:Enable(true) end end)
end

local function register(widget, name)
	if foundSet[widget] then return end
	foundSet[widget] = true
	local entry = { widget = widget, name = name, origOnClick = getOriginalOnClick(widget) }
	table.insert(found, entry)
	if isEnabled() then disable(entry) end
end

local function scanBag()
	local bagFrame = ADDON:GetContent(UIC.BAG)
	if bagFrame == nil then return end

	local seen = {}
	local function visit(tbl, path, depth)
		if type(tbl) ~= "table" or seen[tbl] then return end
		seen[tbl] = true
		for key, value in pairs(tbl) do
			local keyName = tostring(key)
			if isWidget(value) then
				if matchesKeyword(keyName) or matchesKeyword(getText(value)) then
					register(value, path .. keyName)
				end
			end
			-- Look one level into sub-tables, but never into the item slots (huge)
			if type(value) == "table" and depth < 2 and keyName ~= "slots" and keyName ~= "__index" then
				visit(value, path .. keyName .. ".", depth + 1)
			end
		end
	end
	visit(bagFrame, "", 0)
end

-- Prints the names of the bag window's members so the sort button can be identified
local function reportNothingFound()
	local bagFrame = ADDON:GetContent(UIC.BAG)
	local names = {}
	if type(bagFrame) == "table" then
		for key, value in pairs(bagFrame) do
			local t = type(value)
			if t == "table" or t == "userdata" then
				table.insert(names, tostring(key))
			end
		end
	end
	table.sort(names)
	api.Log:Err("[Disable Auto-Sort] Could not find the sort button on the bag window.")
	api.Log:Info("[Disable Auto-Sort] Bag window members: " .. table.concat(names, ", "))
end

local function needsDisable(entry)
	local w = entry.widget
	if type(w.IsEnabled) ~= "function" then return false end
	local ok, enabled = pcall(w.IsEnabled, w)
	return ok and enabled
end

local function OnUpdate(dt)
	if not isLoaded or not isEnabled() then return end

	if #found == 0 then
		scanTimer = scanTimer + dt
		if scanTimer >= SCAN_INTERVAL then
			scanTimer = 0
			scanBag()
			if #found == 0 and not reportedNone then
				reportedNone = true
				reportNothingFound()
			end
		end
		return
	end

	enforceTimer = enforceTimer + dt
	if enforceTimer >= ENFORCE_INTERVAL then
		enforceTimer = 0
		for _, entry in ipairs(found) do disable(entry) end
		return
	end

	for _, entry in ipairs(found) do
		if needsDisable(entry) then
			disable(entry)
		end
	end
end

-- Turns the feature on or off and remembers the choice
local function applyEnabled(value)
	featureEnabled = value and true or false
	saveFeatureSetting()
	if value then
		if #found == 0 then
			scanBag()
		else
			for _, entry in ipairs(found) do disable(entry) end
		end
		enforceTimer = 0
		api.Log:Info("Bag Auto-Sort: Disabled")
	else
		for _, entry in ipairs(found) do restore(entry) end
		api.Log:Info("Bag Auto-Sort: Enabled")
	end
end

local function createCheckbox(parent, id, text, x, y)
	local checkbox = api.Interface:CreateWidget("checkbutton", id, parent)
	checkbox:SetExtent(18, 17)
	checkbox:AddAnchor("TOPLEFT", parent, x, y)

	local function bg(coordX, coordY)
		local d = checkbox:CreateImageDrawable("ui/button/check_button.dds", "background")
		d:SetExtent(18, 17)
		d:AddAnchor("CENTER", checkbox, 0, 0)
		d:SetCoords(coordX, coordY, 18, 17)
		return d
	end
	checkbox:SetNormalBackground(bg(0, 0))
	checkbox:SetHighlightBackground(bg(0, 0))
	checkbox:SetPushedBackground(bg(0, 0))
	checkbox:SetDisabledBackground(bg(0, 17))
	checkbox:SetCheckedBackground(bg(18, 0))
	checkbox:SetDisabledCheckedBackground(bg(18, 17))

	local label = parent:CreateChildWidget("label", id .. "Label", 0, true)
	label:SetText(text)
	label:AddAnchor("LEFT", checkbox, "RIGHT", 8, 0)
	label.style:SetFontSize(13)
	label.style:SetColor(0, 0, 0, 1)
	label.style:SetAlign(ALIGN.LEFT)

	return checkbox, label
end

local function createSettingsWindow()
	settingsWindow = api.Interface:CreateWindow("disableAutoSortSettings", "Disable Auto-Sort Settings")
	settingsWindow:SetExtent(300, 115)
	settingsWindow:AddAnchor("CENTER", "UIParent", 0, 0)
	settingsWindow:Show(false)

	settingsCheckbox = createCheckbox(settingsWindow, "disableAutoSortEnabledCheckbox",
		"Disable Bag Auto-Sort Button", 38, 70)
	settingsCheckbox:SetChecked(isEnabled())

	function settingsCheckbox:OnCheckChanged()
		applyEnabled(self:GetChecked() and true or false)
	end
	settingsCheckbox:SetHandler("OnCheckChanged", settingsCheckbox.OnCheckChanged)
end

local function OnSettingToggle()
	if settingsWindow ~= nil then
		settingsCheckbox:SetChecked(isEnabled())
		settingsWindow:Show(not settingsWindow:IsVisible())
	end
end

local function OnLoad()
	settings = api.GetSettings("disable_auto_sort")
	loadFeatureSetting()
	-- Keep the addon itself enabled; the Auto-Sort checkbox is saved separately.
	if settings.enabled ~= true then
		settings.enabled = true
		api.SaveSettings()
	end

	isLoaded = true
	createSettingsWindow()

	if isEnabled() then
		scanBag()
		if #found == 0 then
			-- Not found yet (the bag may not be built); keep retrying from OnUpdate
			scanTimer = SCAN_INTERVAL - 1000
		end
	end

	api.On("UPDATE", OnUpdate)
	api.On("UI_RELOADED", function()
		for _, entry in ipairs(found) do restore(entry) end
		found = {}
		foundSet = {}
		reportedNone = false
		if isEnabled() then scanBag() end
	end)
end

local function OnUnload()
	isLoaded = false
	api.On("UPDATE", function() return end)
	saveFeatureSetting()
	for _, entry in ipairs(found) do restore(entry) end
	found = {}
	foundSet = {}
	if settingsWindow ~= nil then
		settingsWindow:Show(false)
		api.Interface:Free(settingsWindow)
		settingsWindow = nil
		settingsCheckbox = nil
	end
end

disable_auto_sort_addon.OnLoad = OnLoad
disable_auto_sort_addon.OnUnload = OnUnload
disable_auto_sort_addon.OnSettingToggle = OnSettingToggle

return disable_auto_sort_addon
