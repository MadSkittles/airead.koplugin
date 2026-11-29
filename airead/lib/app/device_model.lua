--[[--
设备控制 panel (pure): 亮度 and 色温 are shown as percentages of the device's own range
(Kindle frontlights may run 0-24, others 0-100) and change in steps of 10% of it.
]]

local DeviceModel = {}

--- Integer percent of `value` within min..max, or nil when the range is unusable.
function DeviceModel.percent(value, min, max)
    value, min, max = tonumber(value), tonumber(min), tonumber(max)
    if not (value and min and max) or max <= min then return nil end
    return math.floor((value - min) / (max - min) * 100 + 0.5)
end

--- `value` moved by `delta` steps of 10% of the range (at least 1), clamped to it.
function DeviceModel.step(value, min, max, delta)
    local size = math.max(1, math.floor((max - min) * 0.1 + 0.5))
    return math.max(min, math.min(max, value + delta * size))
end

return DeviceModel
