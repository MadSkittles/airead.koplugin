-- 撤回 toast (已同步到：第三章 · 点此撤回): a tap on it undoes; anything else is reading on, so
-- the toast goes and the input reaches the page as if it were not there. It closes by itself.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local function rect(o)
    o = o or {}
    function o.intersectWith(self, other)
        return self.x < other.x + other.w and other.x < self.x + (self.w or 0) + 1
            and self.y < other.y + other.h and other.y < self.y + (self.h or 0) + 1
    end
    return o
end
package.preload["ui/geometry"] = function() return { new = function(_self, o) return rect(o) end } end
local function widget_class()
    local class = {}
    class.__index = class
    function class:extend(o)
        o = o or {}
        o.__index = o
        return setmetatable(o, self)
    end
    function class:new(o)
        o = setmetatable(o or {}, self)
        if o.init then o:init() end
        return o
    end
    function class:getSize() return { w = 300, h = 60 } end
    return class
end
for _i, name in ipairs({ "ui/widget/container/centercontainer", "ui/widget/container/framecontainer",
    "ui/widget/container/inputcontainer", "ui/widget/textwidget" }) do
    package.preload[name] = widget_class
end
package.preload["device"] = function()
    return { screen = { getWidth = function() return 600 end, getHeight = function() return 800 end } }
end
local shown, closed, scheduled, ticks, sent = {}, {}, {}, {}, {}
package.preload["ui/uimanager"] = function()
    return {
        show = function(_self, widget) shown[#shown + 1] = widget end,
        close = function(_self, widget) closed[#closed + 1] = widget end,
        scheduleIn = function(_self, delay, fn) scheduled[#scheduled + 1] = { delay = delay, fn = fn } end,
        nextTick = function(_self, fn) ticks[#ticks + 1] = fn end,
        sendEvent = function(_self, event) sent[#sent + 1] = event end,
    }
end
package.preload["airead.ui.app.theme"] = function()
    return setmetatable({ px = function(value) return value end, ref = function(value) return value end,
        face = function() return {} end }, { __index = function() return 1 end })
end

local UndoToast = require("airead.ui.undo_toast")
local function gesture(kind, x, y)
    return { handler = "onGesture", args = { { ges = kind, pos = rect{ x = x, y = y, w = 0, h = 0 } } } }
end

-- Shown near the bottom, closing after 8 s.
local undone = 0
local toast = UndoToast:new{ text = "已同步到：第三章 · 点此撤回", on_undo = function() undone = undone + 1 end }
toast:show()
expect(shown[1] == toast and scheduled[1].delay == 8, "shown for 8 s")
local inside_x, inside_y = toast.dimen.x + 5, toast.dimen.y + 5

-- A finger down on it is the toast's (nothing else happens); the tap undoes.
expect(toast:handleEvent(gesture("touch", inside_x, inside_y)) == true and #closed == 0 and undone == 0,
    "touch on the toast")
expect(toast:handleEvent(gesture("tap", inside_x, inside_y)) == true and undone == 1 and closed[1] == toast,
    "tapped: undone and gone")
expect(#sent == 0, "the tap does not reach the page")

-- Elsewhere: reading on. The toast goes and the same input reaches the page.
closed, ticks, sent = {}, {}, {}
local other = UndoToast:new{ text = "x", on_undo = function() undone = undone + 1 end }
other:show()
local swipe = gesture("swipe", 10, 10)
expect(other:handleEvent(swipe) == true and closed[1] == other and undone == 1, "swiped elsewhere: gone, not undone")
ticks[1]()
expect(sent[1] == swipe, "the swipe reaches the page")
local key = { handler = "onKeyPress", args = {} }
local third = UndoToast:new{ text = "x" }
third:show()
ticks = {}
expect(third:handleEvent(key) == true, "a page key")
ticks[1]()
expect(sent[#sent] == key, "the key reaches the page")

-- Other events are not input: they leave it alone.
local fourth = UndoToast:new{ text = "x" }
fourth:show()
closed = {}
expect(fourth:handleEvent({ handler = "onFlushSettings", args = {} }) == false and #closed == 0, "not input")
scheduled[#scheduled].fn()
expect(closed[1] == fourth, "closed after its time")
print(("undo_toast_spec: %d checks"):format(checks))
