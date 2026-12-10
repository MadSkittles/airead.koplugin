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
local shown, scheduled, closed = {}, {}, {}
package.preload["ui/uimanager"] = function()
    return {
        show = function(_self, widget) shown[#shown + 1] = widget end,
        close = function(_self, widget) closed[#closed + 1] = widget end,
        scheduleIn = function(_self, delay, callback) scheduled[#scheduled + 1] = { delay, callback } end,
        unschedule = function(_self, callback)
            for index = #scheduled, 1, -1 do
                if scheduled[index][2] == callback then table.remove(scheduled, index) end
            end
        end,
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
table.remove(scheduled, 1)[2]()
expect(closed[#closed] == box, "closed")

-- One toast at a time: a new one replaces one still showing (two in a row were drawn over
-- each other, both unreadable: 已添加书签 over 书签已保存在本机…).
closed = {}
local first = W.toast("已添加书签")
local second = W.toast("书签已保存在本机，暂时无法同步到微信读书")
expect(#closed == 1 and closed[1] == first and shown[#shown] == second, "the second replaces the first")
expect(#scheduled == 1 and scheduled[1][1] == 1.6, "only the second's close is due")
table.remove(scheduled, 1)[2]()
expect(#closed == 2 and closed[2] == second, "the second closes by itself")
-- Nothing showing: nothing to replace.
local third = W.toast("已取消书签")
expect(#closed == 2 and shown[#shown] == third, "shown, nothing closed")
print(("app_toast_spec: %d checks"):format(checks))
