-- App shell: every re-render replaces the whole widget tree, and closing removes it. The trees
-- left behind hold the decoded cover bitmaps, native memory that LuaJIT's GC does not pace
-- itself by (40 shelf re-renders kept 12 MB more on a 1072x1448 screen). They are freed at once.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

-- Minimal KOReader widget stand-ins; free() is recursive, as WidgetContainer:free is.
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
function Widget:free()
    self.freed = (self.freed or 0) + 1
    for _i, child in ipairs(self) do
        if child.free then child:free() end
    end
end
local function sized(w, h)
    return Widget:new{ getSize = function() return { w = w, h = h } end }
end
local Group = Widget:extend{}
function Group:getSize()
    local h = 0
    for _i, child in ipairs(self) do h = h + child:getSize().h end
    return { w = 600, h = h }
end
function Group:resetLayout() end
local Box = Widget:extend{}
function Box:getSize() return { w = self.dimen and self.dimen.w or 600, h = self.dimen and self.dimen.h or 0 } end

package.preload["ui/uimanager"] = function()
    return { scheduleIn = function() end, unschedule = function() end, setDirty = function() end,
        nextTick = function() end, close = function() end }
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
package.preload["airead.ui.app.widgets"] = function()
    return {
        statusBar = function() return sized(600, 28) end,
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

-- Each render of the view returns a fresh "page of covers".
local pages = {}
local view = {
    page = 1,
    pageCount = function() return 2 end,
    setPage = function(self, page) self.page = page end,
    render = function()
        local page = sized(600, 100)
        pages[#pages + 1] = page
        return page
    end,
}
local shell = AppShell:new{ tabs = { { name = "shelf", view = view } } }
expect(#pages == 1 and not pages[1].freed, "the first page is shown")

-- A page turn renders anew: the page it replaced is freed, the new one is not.
shell:nextPage()
expect(#pages == 2, "rendered again")
expect(pages[1].freed == 1, "the replaced page's widgets are freed")
expect(not pages[2].freed, "the shown page stays")

-- A refresh (covers arrived, a page popped) does the same.
shell:refresh("ui")
expect(pages[2].freed == 1 and not pages[3].freed, "a refresh frees what it replaces")

-- Closing frees what was shown, once.
shell:close()
expect(pages[3].freed == 1, "closing frees the shown page")
shell:close()
expect(pages[3].freed == 1, "a second close frees nothing more")
print(("app_shell_free_spec: %d checks"):format(checks))
