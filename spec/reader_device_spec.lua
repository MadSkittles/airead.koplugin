-- 设备控制 panel (host side): 亮度 / 色温 rows when the device has them, ±10% steps in the
-- device's own range, and the Wi-Fi / 夜间模式 switches.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

package.preload["ui/event"] = function()
    return { new = function(_self, name, arg) return { name = name, arg = arg } end }
end
local broadcast = {}
package.preload["ui/uimanager"] = function()
    return { scheduleIn = function() end, show = function() end, close = function() end, setDirty = function() end,
        broadcastEvent = function(_self, event) broadcast[#broadcast + 1] = event.name end }
end
package.preload["airead.lib.plugin_util"] = function()
    return { tr = function(text) return text end, T = function(text) return text end }
end
local powerd = {
    fl_min = 0, fl_max = 24, intensity = 12, warmth = 30,
    frontlightIntensity = function(self) return self.intensity end,
    setIntensity = function(self, value) self.intensity = value end,
    frontlightWarmth = function(self) return self.warmth end,
    setWarmth = function(self, value) self.warmth = value end,
}
local device = {
    frontlight = true, natural = true, wifi = true,
    hasFrontlight = function(self) return self.frontlight end,
    hasNaturalLight = function(self) return self.natural end,
    hasWifiToggle = function(self) return self.wifi end,
    getPowerDevice = function() return powerd end,
    screen = { getWidth = function() return 600 end, getHeight = function() return 800 end },
}
package.preload["device"] = function() return device end
local wifi_on = true
package.preload["ui/network/manager"] = function() return { isWifiOn = function() return wifi_on end } end
local night = false
G_reader_settings = { isTrue = function(_self, key) return key == "night_mode" and night end }

local Chrome = require("airead.ui.reader_chrome")
local events = {}
local host = setmetatable({
    ui = { handleEvent = function(_self, event) events[#events + 1] = event.name end },
}, { __index = Chrome })

local rows = host:chromeDeviceRows()
expect(#rows == 2 and rows[1].key == "brightness" and rows[1].value_text == "50%" and rows[1].fraction == 0.5,
    "brightness as a percent of 0-24")
expect(rows[2].key == "warmth" and rows[2].value_text == "30%", "warmth (KOReader's 0-100 scale)")
host:chromeAdjustDevice("brightness", 1)
host:chromeAdjustDevice("warmth", -1)
expect(powerd.intensity == 14 and powerd.warmth == 20, "10% steps in each range")

local switches = host:chromeDeviceSwitches()
expect(#switches == 2 and switches[1].key == "wifi" and switches[1].on == true and switches[2].key == "night"
    and switches[2].on == false, "Wi-Fi and night mode switches with their state")
host:chromeToggleDeviceSwitch("wifi")
host:chromeToggleDeviceSwitch("night")
expect(events[#events] == "ToggleWifi" and broadcast[#broadcast] == "ToggleNightMode", "switches toggle")

-- A device without a frontlight, natural light or Wi-Fi toggle shows only 夜间模式.
device.frontlight, device.natural, device.wifi = false, false, false
expect(#host:chromeDeviceRows() == 0 and #host:chromeDeviceSwitches() == 1, "only what the device has")
print(("reader_device_spec: %d checks"):format(checks))
