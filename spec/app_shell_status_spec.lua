-- App shell status bar: only the main tabs show it (closed-source secondary pages start with
-- their title at the top), and 每分钟自动刷新 repaints it at each minute boundary.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

-- Minimal KOReader widget stand-ins.
local function sized(w, h)
    return { getSize = function() return { w = w, h = h } end }
end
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
local Group = Widget:extend{}
function Group:getSize()
    local h = 0
    for _i, child in ipairs(self) do h = h + child:getSize().h end
    return { w = 600, h = h }
end
function Group:resetLayout() self.reset = (self.reset or 0) + 1 end
local Box = Widget:extend{}
function Box:getSize() return { w = self.dimen and self.dimen.w or 600, h = self.dimen and self.dimen.h or 0 } end

local scheduled, dirty = {}, {}
package.preload["ui/uimanager"] = function()
    return {
        scheduleIn = function(_self, seconds, callback) scheduled[#scheduled + 1] = { seconds, callback } end,
        unschedule = function(_self, callback)
            for index = #scheduled, 1, -1 do
                if scheduled[index][2] == callback then table.remove(scheduled, index) end
            end
        end,
        setDirty = function(_self, widget, mode, region) dirty[#dirty + 1] = { widget, mode, region } end,
        nextTick = function() end,
        close = function() end,
    }
end
package.preload["device"] = function()
    return {
        screen = { getWidth = function() return 600 end, getHeight = function() return 800 end },
        hasKeys = function() return false end,
    }
end
package.preload["ui/geometry"] = function() return { new = function(_self, o) return o end } end
package.preload["ui/gesturerange"] = function() return { new = function(_self, o) return o end } end
package.preload["ui/widget/container/inputcontainer"] = function() return Widget:extend{} end
for _i, name in ipairs({ "ui/widget/container/framecontainer", "ui/widget/verticalgroup",
    "ui/widget/horizontalgroup" }) do
    package.preload[name] = function() return Group:extend{} end
end
for _i, name in ipairs({ "ui/widget/container/topcontainer", "ui/widget/container/centercontainer" }) do
    package.preload[name] = function() return Box:extend{} end
end
package.preload["airead.ui.app.theme"] = function()
    return {
        px = function(value) return value end, ref = function(value) return value end,
        hairline = function() return 1 end,
        nav_h = 62, nav_cell = 52, nav_icon = 34, nav_left = 22, nav_right = 14, light = 1, white = 0,
    }
end
local status_bars = 0
package.preload["airead.ui.app.widgets"] = function()
    return {
        statusBar = function()
            status_bars = status_bars + 1
            return sized(600, 28)
        end,
        vspace = function() return sized(0, 0) end,
        hspace = function() return sized(0, 0) end,
        hline = function() return sized(600, 1) end,
        navBar = function() return sized(600, 62) end,
        icon = function() return sized(34, 34) end,
        tappable = function(widget) return widget end,
        spread = function() return sized(600, 62) end,
        pagePill = function() return sized(120, 40) end,
    }
end

local AppShell = require("airead.ui.app.shell")
local function view() return { render = function() return sized(600, 100) end } end

-- Main tab: status bar; a pushed (secondary) page: none.
local refresh_on = false
local shell = AppShell:new{
    tabs = { { name = "shelf", view = view() } },
    minute_refresh = function() return refresh_on end,
}
expect(shell.status_shown == true, "the main tab shows the status bar")
shell:push(view())
expect(shell.status_shown == false, "a secondary page has no status bar")
shell:pop()
expect(shell.status_shown == true, "back on the tab the status bar returns")
local root = AppShell:new{ tabs = { { name = "notes", view = view() } }, secondary_root = true }
expect(root.status_shown == false, "a secondary-root shell has no status bar")

-- 每分钟自动刷新 off: nothing scheduled.
expect(#scheduled == 0, "no minute tick while the setting is off")

-- On: a tick at the next minute boundary repaints only the status bar, then re-arms.
refresh_on = true
shell:scheduleMinuteTick()
expect(#scheduled == 1 and scheduled[1][1] >= 1 and scheduled[1][1] <= 60, "tick at the next minute boundary")
local before, tick = status_bars, scheduled[1][2]
table.remove(scheduled, 1)
dirty = {}
tick()
expect(status_bars == before + 1, "the tick rebuilds the status bar")
expect(#dirty == 1 and dirty[1][3] and dirty[1][3].y == 0 and dirty[1][3].h == 28, "only the status bar region repaints")
expect(#scheduled == 1, "the tick re-arms itself")

-- On a secondary page the tick keeps running but paints nothing.
shell:push(view())
dirty = {}
local again = scheduled[1][2]
table.remove(scheduled, 1)
again()
expect(#dirty == 0, "no status bar to repaint on a secondary page")

-- Switched off: the next scheduling clears the tick; closing clears it too.
refresh_on = false
shell:scheduleMinuteTick()
expect(#scheduled == 0, "switching the setting off stops the tick")
refresh_on = true
shell:scheduleMinuteTick()
shell:close()
expect(#scheduled == 0, "closing the shell stops the tick")
print(("app_shell_status_spec: %d checks"):format(checks))
