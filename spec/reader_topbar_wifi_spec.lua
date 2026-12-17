-- The top bar's Wi-Fi icon shows the Wi-Fi as soon as it changes (设备控制's switch, KOReader's
-- menu or a gesture, the network coming or going), not at the next page turn: the bar is part of
-- the page and only repainted with it, so after a switch it still showed the Wi-Fi as it was.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local dirty = {}
package.preload["ui/event"] = function()
    return { new = function(_self, name, arg) return { name = name, arg = arg } end }
end
package.preload["ui/uimanager"] = function()
    return { scheduleIn = function() end, show = function() end, close = function() end,
        setDirty = function(_self, widget, mode, region) dirty[#dirty + 1] = { widget = widget, mode = mode, region = region } end }
end
package.preload["ui/geometry"] = function() return { new = function(_self, o) return o end } end
package.preload["device"] = function()
    return { screen = { getWidth = function() return 1072 end, getHeight = function() return 1448 end } }
end
package.preload["airead.lib.plugin_util"] = function()
    return { tr = function(text) return text end, T = function(text) return text end }
end
package.preload["airead.ui.app.theme"] = function()
    return { px = function(units) return math.ceil(units * 1.8) end }
end

local Chrome = require("airead.ui.reader_chrome")
local status = nil
local dialog = {}
local host = setmetatable({
    settings = { get = function(_self, key) if key == "reader_chrome" then return { status = status } end end },
    ui = { dialog = dialog },
}, { __index = Chrome })

host:chromeWifiChanged()
expect(#dirty == 0, "no top bar: nothing to repaint")

-- The bar is shown and was painted (its place is known): its strip repaints, not the page.
host._weread_topbar, host._weread_topbar_area = true, { y = 0, h = 75 }
host:chromeWifiChanged()
expect(#dirty == 1 and dirty[1].widget == dialog and dirty[1].mode == "ui", "the reader repaints")
local region = dirty[1].region
expect(region and region.x == 0 and region.y == 0 and region.w == 1072 and region.h == 75, "only the bar's strip")

-- 阅读状态栏 without the Wi-Fi item: the bar shows no Wi-Fi.
status = { wifi = false }
host:chromeWifiChanged()
expect(#dirty == 1, "no Wi-Fi icon to update")

print(("reader_topbar_wifi_spec: %d checks"):format(checks))
