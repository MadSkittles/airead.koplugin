-- 设备控制's Wi-Fi switch follows the device's Wi-Fi. A switch tap only starts the change: a Kindle
-- loads or unloads its Wi-Fi module first (KOReader says NetworkConnected / NetworkDisconnected
-- once done) and Android only opens its Wi-Fi settings (KOReader says Resume when it is back).
-- Read once at the tap, the switch kept the old state; the next tap repainted it with the first
-- change, while the second one had started (a user's Kindle, 2026-12-15).
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

-- Minimal KOReader widget stand-ins.
local Widget = {}
function Widget:extend(sub)
    sub = sub or {}
    setmetatable(sub, self)
    self.__index = self
    return sub
end
function Widget:new(o)
    o = self:extend(o or {})
    if o.init then o:init() end
    return o
end
function Widget:getSize() return { w = 600, h = 40 } end

local scheduled, dirty = {}, 0
package.preload["ui/uimanager"] = function()
    return {
        scheduleIn = function(_self, seconds, callback) scheduled[#scheduled + 1] = { seconds, callback } end,
        unschedule = function(_self, callback)
            for index = #scheduled, 1, -1 do
                if scheduled[index][2] == callback then table.remove(scheduled, index) end
            end
        end,
        setDirty = function() dirty = dirty + 1 end,
        nextTick = function() end,
        close = function() end,
    }
end
package.preload["device"] = function()
    return { screen = { getWidth = function() return 600 end, getHeight = function() return 800 end },
        hasKeys = function() return false end }
end
package.preload["ui/geometry"] = function() return { new = function(_self, o) return o end } end
package.preload["ui/gesturerange"] = function() return { new = function(_self, o) return o end } end
for _i, name in ipairs({ "ui/widget/container/inputcontainer", "ui/widget/widget", "ui/widget/container/centercontainer",
    "ui/widget/container/leftcontainer", "ui/widget/container/framecontainer", "ui/widget/horizontalgroup",
    "ui/widget/iconwidget", "ui/widget/linewidget", "ui/widget/overlapgroup", "ui/widget/container/rightcontainer",
    "ui/widget/verticalgroup" }) do
    package.preload[name] = function() return Widget:extend{} end
end
package.preload["ffi/util"] = function() return { template = function(text) return text end } end
package.preload["airead.lib.i18n"] = function() return { tr = function(text) return text end } end
package.preload["airead.lib.app.toolbar_model"] = function() return {} end
package.preload["airead.ui.app.theme"] = function()
    return { px = function(value) return value end, ref = function(value) return value end,
        light = 1, white = 0, black = 2, font_page_title = 20, font_row_title = 16 }
end
-- The rows the device panel builds: the switches as shown, with their tap callbacks.
local rows
package.preload["airead.ui.app.widgets"] = function()
    local function box() return Widget:new{} end
    return {
        toggleRow = function(_width, title, _subtitle, on, callback)
            rows[title] = { on = on, tap = callback }
            return box()
        end,
        hline = box, text = box, vspace = box, hspace = box,
    }
end

local ReaderToolbar = require("airead.ui.app.reader_toolbar")

-- The device: its Wi-Fi state changes some time after a toggle, as on a Kindle.
local wifi_on, toggles, topbar = false, 0, 0
local host = {
    chromeWifiChanged = function() topbar = topbar + 1 end,
    chromeDeviceRows = function() return {} end,
    chromeDeviceSwitches = function()
        return { { key = "wifi", title = "Wi-Fi", on = wifi_on }, { key = "night", title = "Night mode", on = false } }
    end,
    chromeToggleDeviceSwitch = function(_self, key) if key == "wifi" then toggles = toggles + 1 end end,
}

local function open(panel)
    scheduled, dirty = {}, 0
    local bar = setmetatable({ host = host, panel = panel or "device" }, { __index = ReaderToolbar })
    -- What the panel paints: the device panel's rows (the real build draws the whole toolbar).
    bar.build = function(self)
        rows = {}
        if self.panel == "device" then self:devicePanel(560) end
        self.panel_rect = { x = 0, y = 600, w = 600, h = 200 }
    end
    bar:build()
    return bar
end
-- Run what is scheduled now (the looks it schedules in turn wait for the next call).
local function tick()
    local due = scheduled
    scheduled = {}
    for _i, entry in ipairs(due) do entry[2]() end
end

-- Turning Wi-Fi on: the tap shows the state of that moment (still off), then the switch turns on
-- once the device's Wi-Fi is on, without another tap.
local bar = open()
expect(rows["Wi-Fi"].on == false, "off at first")
rows["Wi-Fi"].tap()
expect(toggles == 1 and rows["Wi-Fi"].on == false, "the tap starts the change; the Wi-Fi is not on yet")
expect(#scheduled > 0, "the switch looks again a moment later")
local painted = dirty
tick()
expect(rows["Wi-Fi"].on == false and dirty == painted, "nothing changed yet: nothing repainted")
wifi_on = true
tick()
expect(rows["Wi-Fi"].on == true and dirty > painted, "on once the Wi-Fi is on")
expect(topbar == 1, "the top bar's Wi-Fi icon is told too")
painted = dirty
tick()
expect(dirty == painted and topbar == 1, "no repaint while the state stays")

-- Turning it off: KOReader says NetworkDisconnected once the Wi-Fi is down.
rows["Wi-Fi"].tap()
expect(toggles == 2 and rows["Wi-Fi"].on == true, "still on at the tap")
wifi_on = false
bar:onNetworkDisconnected()
expect(rows["Wi-Fi"].on == false, "off when KOReader says the network is down")

-- A change from elsewhere (KOReader's menu, a gesture) while the panel is open.
wifi_on = true
bar:onNetworkConnected()
expect(rows["Wi-Fi"].on == true, "on when KOReader says the network is up")

-- Android only opens its Wi-Fi settings: the looks run out while the reader is away; KOReader
-- comes back (Resume) with the Wi-Fi changed, or changing a moment later.
for _i = 1, 100 do tick() end
expect(#scheduled == 0, "the looks stop after a while")
rows["Wi-Fi"].tap()
for _i = 1, 100 do tick() end
wifi_on = false
bar:onResume()
expect(rows["Wi-Fi"].on == false, "back in KOReader: the switch shows the new state")
expect(#scheduled > 0, "and keeps looking while the connection settles")
wifi_on = true
tick()
expect(rows["Wi-Fi"].on == true, "connected a moment after coming back")

-- Closed, or another panel open: nothing is rebuilt and nothing keeps looking.
rows["Wi-Fi"].tap()
bar.closed = true
painted = dirty
wifi_on = false
tick()
bar:onNetworkDisconnected()
expect(dirty == painted and #scheduled == 0, "a closed toolbar is left alone")
bar = open("progress")
bar:onNetworkConnected()
bar:onResume()
expect(dirty == 0 and #scheduled == 0, "the progress panel has no Wi-Fi switch to follow")

print(("reader_toolbar_wifi_spec: %d checks"):format(checks))
