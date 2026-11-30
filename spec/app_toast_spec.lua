-- App toasts are KOReader toasts: they never take input, so a tap while one shows still turns
-- the page (or hits the page below). Without `toast = true` the box sat on top of the window
-- stack and swallowed every tap for its 1.6 s.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

-- Generic widget stand-ins: new{} keeps its fields and reports a size.
local function widget_class()
    local class = {}
    class.__index = class
    function class:new(o)
        o = setmetatable(o or {}, self)
        return o
    end
    function class:extend(o) return self:new(o) end
    function class:getSize() return { w = 200, h = 60 } end
    return class
end
for _i, name in ipairs({ "ui/widget/container/centercontainer", "ui/widget/container/framecontainer",
    "ui/widget/horizontalgroup", "ui/widget/horizontalspan", "ui/widget/iconwidget",
    "ui/widget/container/inputcontainer", "ui/widget/container/leftcontainer", "ui/widget/linewidget",
    "ui/widget/overlapgroup", "ui/widget/container/rightcontainer", "ui/widget/textwidget",
    "ui/widget/verticalgroup", "ui/widget/verticalspan", "ui/widget/widget" }) do
    package.preload[name] = widget_class
end
package.preload["ui/geometry"] = function() return { new = function(_self, o) return o end } end
package.preload["ui/gesturerange"] = function() return { new = function(_self, o) return o end } end
package.preload["device"] = function()
    return { screen = { getWidth = function() return 600 end, getHeight = function() return 800 end } }
end
local shown, scheduled = {}, {}
package.preload["ui/uimanager"] = function()
    return {
        show = function(_self, widget) shown[#shown + 1] = widget end,
        close = function() end,
        scheduleIn = function(_self, delay, callback) scheduled[#scheduled + 1] = { delay, callback } end,
    }
end
package.preload["airead.ui.app.theme"] = function()
    return setmetatable({
        px = function(value) return value end, ref = function(value) return value end,
        face = function() return {} end, white = 1, black = 0,
    }, { __index = function() return 1 end })
end

local W = require("airead.ui.app.widgets")
W.toast("已保存")
local box = shown[#shown]
expect(box and box.toast == true, "a KOReader toast: input goes through to the page")
expect(#scheduled == 1 and scheduled[1][1] == 1.6, "it closes by itself")
print(("app_toast_spec: %d checks"):format(checks))
