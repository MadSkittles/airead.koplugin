-- A Tappable inside another (the 排版 rows: a long-press row holding its − and + cells). Each
-- Tappable's own tap and hold events stay with it: KOReader sends an event to the children
-- first, so the row's hold used to reach the − cell, which swallowed it, and a row with a tap
-- would have pressed − for a tap on its label.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local unpack = unpack or table.unpack
local Event = {}
function Event:new(name, ...)
    return { name = name, handler = "on" .. name, args = { ... } }
end
package.preload["ui/event"] = function() return Event end

-- KOReader's dispatch (frontend/ui/widget/container/widgetcontainer.lua and inputcontainer.lua):
-- an event goes to the children first, then to the widget's own handler; a gesture matching
-- one of the widget's ges_events becomes that event, sent through handleEvent again.
local Container = {}
function Container:extend(o)
    o = o or {}
    setmetatable(o, self)
    self.__index = self
    return o
end
function Container:new(o)
    o = self:extend(o)
    if o.init then o:init() end
    return o
end
function Container:handleEvent(event)
    for _i, child in ipairs(self) do
        if type(child) == "table" and child.handleEvent and child:handleEvent(event) then return true end
    end
    local handler = self[event.handler]
    if handler then return handler(self, unpack(event.args)) end
    return false
end
function Container:onGesture(ev)
    for name, ranges in pairs(self.ges_events or {}) do
        for _i, range in ipairs(ranges) do
            if range:match(ev) and self:handleEvent(Event:new(name, nil, ev)) then return true end
        end
    end
end
function Container:getSize() return { w = 300, h = 40 } end

local function widget_class()
    local class = {}
    class.__index = class
    function class:new(o) return setmetatable(o or {}, self) end
    function class:extend(o) return self:new(o) end
    function class:getSize() return { w = 200, h = 60 } end
    return class
end
for _i, name in ipairs({ "ui/widget/container/centercontainer", "ui/widget/container/framecontainer",
    "ui/widget/horizontalgroup", "ui/widget/horizontalspan", "ui/widget/iconwidget",
    "ui/widget/container/leftcontainer", "ui/widget/linewidget",
    "ui/widget/overlapgroup", "ui/widget/container/rightcontainer", "ui/widget/textwidget",
    "ui/widget/verticalgroup", "ui/widget/verticalspan", "ui/widget/widget" }) do
    package.preload[name] = widget_class
end
package.preload["ui/widget/container/inputcontainer"] = function() return Container end
package.preload["ui/geometry"] = function() return { new = function(_self, o) return o end } end
package.preload["ui/gesturerange"] = function()
    return { new = function(_self, o)
        function o:match(ev)
            local d = type(self.range) == "function" and self.range() or self.range
            return ev.ges == self.ges and ev.pos.x >= d.x and ev.pos.x < d.x + d.w
                and ev.pos.y >= d.y and ev.pos.y < d.y + d.h
        end
        return o
    end }
end
package.preload["device"] = function()
    return { screen = { getWidth = function() return 600 end, getHeight = function() return 800 end } }
end
package.preload["ui/uimanager"] = function()
    return { nextTick = function(_self, fn) fn() end, show = function() end, close = function() end,
        scheduleIn = function() end }
end
package.preload["airead.ui.app.theme"] = function()
    return setmetatable({ px = function(value) return value end, ref = function(value) return value end,
        face = function() return {} end, white = 1, black = 0 }, { __index = function() return 1 end })
end

local W = require("airead.ui.app.widgets")

local function leaf(w, h)
    return { getSize = function() return { w = w, h = h } end, handleEvent = function() return false end }
end
local minus_taps, held = 0, 0
local minus = W.tappable(leaf(40, 40), function() minus_taps = minus_taps + 1 end)
minus.dimen = { x = 100, y = 0, w = 40, h = 40 }
local group = Container:new{ leaf(80, 40), minus }
local row = W.tappable(group, nil, function() held = held + 1 end)
row.dimen = { x = 0, y = 0, w = 300, h = 40 }
local function gesture(kind, x, y)
    return row:handleEvent(Event:new("Gesture", { ges = kind, pos = { x = x, y = y } }))
end

gesture("hold", 10, 20)
expect(held == 1, "a long press on the label is the row's: " .. held)
gesture("tap", 10, 20)
expect(minus_taps == 0, "a tap on the label does not press −")
gesture("tap", 110, 20)
expect(minus_taps == 1 and held == 1, "a tap on − presses −")
gesture("hold", 110, 20)
expect(held == 2 and minus_taps == 1, "a long press on − (which has none) is the row's")

print(("app_tappable_spec: %d checks"):format(checks))
