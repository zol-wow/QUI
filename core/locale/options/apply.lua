local _, ns = ...

local data = ns.LocaleData
if not data then return end

if data.ApplyOverlay and data.optionsKeys and data.optionsActive then
    data.ApplyOverlay(data.optionsKeys, data.optionsActive)
end
data.optionsKeys = nil
data.optionsActive = nil
