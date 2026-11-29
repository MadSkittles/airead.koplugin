-- 设备控制 panel: 亮度 / 色温 as percentages of the device's own range, changed in 10% steps.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end
local Device = require("airead.lib.app.device_model")

expect(Device.percent(12, 0, 24) == 50 and Device.percent(50, 0, 100) == 50, "percent of the range")
expect(Device.percent(0, 0, 24) == 0 and Device.percent(24, 0, 24) == 100, "ends")
expect(Device.percent(5, 3, 3) == nil and Device.percent(nil, 0, 10) == nil, "unusable range")
expect(Device.step(12, 0, 24, 1) == 14 and Device.step(50, 0, 100, 1) == 60, "10% up (rounded, at least 1)")
expect(Device.step(23, 0, 24, 1) == 24 and Device.step(1, 0, 24, -1) == 0, "clamped to the range")
expect(Device.step(2, 0, 5, 1) == 3, "small ranges move by 1")
print(("app_device_model_spec: %d checks"):format(checks))
