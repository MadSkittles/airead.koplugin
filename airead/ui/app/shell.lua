--[[--
AppShell: full-screen container of the App-style UI.

Layout = status bar (main tabs only) + content of the active view + bottom bar. Main tabs show the
tab navigation (书城 / 书架 / 我的); views pushed on top (secondary pages) show a
back arrow instead. Paging is done with the page pill, horizontal swipes and the
device page-turn keys; every list is paged, nothing scrolls (e-ink friendly).

View interface (plain Lua objects):
  view:render(width, height) -> widget      -- content area, at most `height` tall
  view.page, view:pageCount(), view:setPage(n)  -- optional paging
  view:onShow(shell)                         -- optional, when the view becomes visible
  view.show_pager = false                    -- optional, hide the page pill
  view:bottomExtra(shell) -> widget|nil      -- optional icons left of the pill (secondary pages)
  view:bottomLeft(shell) -> widget|nil       -- optional icons right after "←" (secondary pages)
  view:bottomOverride(width) -> widget|nil   -- optional replacement for the whole bottom bar
]]

local Device = require("device")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
local TopContainer = require("ui/widget/container/topcontainer")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local CenterContainer = require("ui/widget/container/centercontainer")
local Theme = require("airead.ui.app.theme")
local W = require("airead.ui.app.widgets")

local Screen = Device.screen
local px = Theme.px

local AppShell = InputContainer:extend{
    tabs = nil,      -- { { name = "store", icon = "compass", view = <view> }, ... }
    active = nil,    -- name of the active tab
    on_close = nil,
    on_exit = nil,   -- optional function(): Back on the root page (the App leaves to KOReader); nil: close
    secondary_root = false, -- the root view is a secondary page too ("←" closes the shell)
    hide_status = false,    -- no status bar (reader-side pages, like the reference ones)
    minute_refresh = nil,   -- optional function() -> bool: 每分钟自动刷新 (repaint the status bar)
}

function AppShell:init()
    self.covers_fullscreen = true
    self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
    self.stack = {}
    self.ges_events = {
        SwipeAppShell = { GestureRange:new{ ges = "swipe", range = self.dimen } },
    }
    if Device:hasKeys() then
        self.key_events = {
            CloseAppShell = { { Device.input.group.Back } },
            NextPageAppShell = { { Device.input.group.PgFwd } },
            PrevPageAppShell = { { Device.input.group.PgBack } },
        }
    end
    self.active = self.active or (self.tabs[1] and self.tabs[1].name)
    self:rebuild()
    self:scheduleMinuteTick()
    -- Load data once the shell is on screen (onShow may refresh it).
    UIManager:nextTick(function()
        local view = self:currentView()
        if not self.closed and view and view.onShow then view:onShow(self) end
    end)
end

function AppShell:tabView(name)
    for _i, tab in ipairs(self.tabs) do
        if tab.name == name then return tab.view end
    end
end

function AppShell:currentView()
    return self.stack[#self.stack] or self:tabView(self.active)
end

local function pager_for(shell, view)
    if not view or view.show_pager == false or not view.pageCount then return nil end
    return {
        page = view.page or 1,
        count = view:pageCount(),
        on_prev = function() shell:prevPage() end,
        on_next = function() shell:nextPage() end,
    }
end

function AppShell:bottomBar(width, view)
    local pager = pager_for(self, view)
    -- A view may replace the bar (e.g. the shelf's multi-select actions); the page
    -- pill stays on the right.
    local custom = view and view.bottomOverride and view:bottomOverride(width)
    if custom then
        local h = px(Theme.nav_h)
        if pager then
            custom = W.spread(width - px(Theme.nav_left) - px(Theme.nav_right), custom,
                W.pagePill(pager.page, pager.count, pager.on_prev, pager.on_next), h)
            return VerticalGroup:new{
                align = "left",
                W.hline(width, Theme.light, Theme.hairline()),
                HorizontalGroup:new{ align = "center", W.hspace(Theme.nav_left), custom },
            }
        end
        return VerticalGroup:new{
            align = "left",
            W.hline(width, Theme.light, Theme.hairline()),
            CenterContainer:new{ dimen = Geom:new{ w = width, h = h }, custom },
        }
    end
    if #self.stack == 0 and not self.secondary_root then
        return W.navBar(width, self.tabs, self.active, function(name) self:switchTab(name) end, pager)
    end
    -- Secondary page template: "←" on the left, optional icons, page pill on the right
    -- (shown on every paged view, both arrows gray on a single page).
    local h = px(Theme.nav_h)
    local back = W.tappable(CenterContainer:new{
        dimen = Geom:new{ w = px(Theme.nav_cell), h = h }, W.icon("arrow-left", Theme.nav_icon),
    }, function() self:pop() end)
    local left_extra = view.bottomLeft and view:bottomLeft(self) or nil
    if left_extra then back = HorizontalGroup:new{ align = "center", back, left_extra } end
    local right = HorizontalGroup:new{ align = "center" }
    local extra = view.bottomExtra and view:bottomExtra(self) or nil
    if extra then
        right[#right + 1] = extra
        right[#right + 1] = W.hspace(Theme.ref(39))
    end
    if pager then
        right[#right + 1] = W.pagePill(pager.page, pager.count, pager.on_prev, pager.on_next)
    end
    return VerticalGroup:new{
        align = "left",
        W.hline(width, Theme.light, Theme.hairline()),
        HorizontalGroup:new{
            align = "center",
            W.hspace(Theme.ref(30)),
            W.spread(width - px(Theme.ref(30)) - px(Theme.nav_right), back, right, h),
        },
    }
end

function AppShell:rebuild()
    local width, height = self.dimen.w, self.dimen.h
    local view = self:currentView()
    -- Only the main tabs show the status bar: the reference secondary pages (设置,
    -- 账户, 分类, 搜索, ...) start with their title at the top of the screen.
    local secondary = #self.stack > 0 or self.secondary_root
    local show_status = not (self.hide_status or secondary)
    local status = show_status and W.statusBar(width) or W.vspace(0)
    self.status_shown = show_status
    -- The bottom bar has a fixed height; render the content first so views can
    -- compute their page count before the page pill is built.
    local hide_bottom = view and view.hide_bottom
    local bottom_h = hide_bottom and 0 or (px(Theme.nav_h) + Theme.hairline())
    local content_h = height - status:getSize().h - bottom_h
    local content = view and view:render(width, content_h) or W.vspace(0)
    local bottom = hide_bottom and W.vspace(0) or self:bottomBar(width, view)
    local previous = self[1]
    self[1] = FrameContainer:new{
        background = Theme.white,
        bordersize = 0,
        padding = 0,
        margin = 0,
        width = width,
        height = height,
        VerticalGroup:new{
            align = "left",
            status,
            TopContainer:new{ dimen = Geom:new{ w = width, h = content_h }, content },
            bottom,
        },
    }
    -- The replaced page goes at once: its cover bitmaps are native memory, which LuaJIT's GC
    -- does not count when it decides to run (re-renders piled up 12 MB on a 1072x1448 screen).
    if previous and previous.free then previous:free() end
end

--- Re-render after data or state changes. `mode` is a UIManager refresh type.
function AppShell:refresh(mode)
    if self.closed then return end
    self:rebuild()
    UIManager:setDirty(self, mode or "ui")
end

function AppShell:switchTab(name)
    if not self:tabView(name) then return end
    self.stack = {}
    local changed = name ~= self.active
    self.active = name
    local view = self:currentView()
    if view.onShow then view:onShow(self) end
    self:refresh(changed and "flashui" or "ui")
end

--- Show a secondary page on top of the current tab.
function AppShell:push(view)
    self.stack[#self.stack + 1] = view
    if view.onShow then view:onShow(self) end
    self:refresh("flashui")
end

function AppShell:pop()
    if #self.stack == 0 then return self:onCloseAppShell() end
    table.remove(self.stack)
    local view = self:currentView()
    if view.onShow then view:onShow(self) end
    self:refresh("flashui")
end

function AppShell:turnPage(delta)
    local view = self:currentView()
    if not view or not view.pageCount then return false end
    local target = (view.page or 1) + delta
    if target < 1 or target > view:pageCount() then return false end
    view:setPage(target)
    self:refresh("ui")
    return true
end

function AppShell:nextPage() return self:turnPage(1) end
function AppShell:prevPage() return self:turnPage(-1) end

function AppShell:onSwipeAppShell(_arg, ges)
    local direction = ges and ges.direction
    local view = self:currentView()
    -- A view may claim swipes (e.g. the book page: swipe left to start reading).
    if view and view.onSwipe and view:onSwipe(direction) then return true end
    if direction == "west" or direction == "north" then
        self:nextPage()
    elseif direction == "east" or direction == "south" then
        self:prevPage()
    end
    return true
end

function AppShell:onNextPageAppShell() self:nextPage() return true end
function AppShell:onPrevPageAppShell() self:prevPage() return true end

function AppShell:onCloseAppShell()
    if #self.stack > 0 then
        self:pop()
        return true
    end
    if self.on_exit then
        self.on_exit()
    else
        self:close()
    end
    return true
end

--- 每分钟自动刷新 ("applies to the home page and reading"): while the setting is on, repaint
-- the status bar at each minute boundary so the clock and battery stay current.
function AppShell:scheduleMinuteTick()
    if self.minute_tick then UIManager:unschedule(self.minute_tick) end
    self.minute_tick = nil
    if self.closed or not (self.minute_refresh and self.minute_refresh()) then return end
    local tick
    tick = function()
        if self.closed or self.minute_tick ~= tick then return end
        self:repaintStatusBar()
        UIManager:scheduleIn(60 - tonumber(os.date("%S")), tick)
    end
    self.minute_tick = tick
    UIManager:scheduleIn(60 - tonumber(os.date("%S")), tick)
end

function AppShell:repaintStatusBar()
    local group = self[1] and self[1][1]
    if not (self.status_shown and group) then return end
    group[1] = W.statusBar(self.dimen.w)
    group:resetLayout()
    UIManager:setDirty(self, "ui", Geom:new{ x = 0, y = 0, w = self.dimen.w, h = group[1]:getSize().h })
end

function AppShell:close()
    if self.closed then return end
    self.closed = true
    if self.minute_tick then UIManager:unschedule(self.minute_tick) end
    self.minute_tick = nil
    UIManager:close(self, "flashui")
    -- KOReader's close does not free widgets; the shown page's covers go now too.
    if self[1] and self[1].free then self[1]:free() end
    if self.on_close then self.on_close() end
end

function AppShell:onShow()
    UIManager:setDirty(self, function() return "flashui", self.dimen end)
    return true
end

return AppShell
