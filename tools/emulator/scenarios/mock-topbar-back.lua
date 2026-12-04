-- Scenario (MOCK profile; run the emulator at 1072x1448 @ 300 like a Kindle PW3): real taps on
-- "(<)" in the top bar. Each tap inside KOReader's top-left corner (1/8 of the screen down)
-- leaves the book, including the icon's lower edge and the bar under it, which used to fall to
-- KOReader's corner gesture and do nothing. A tap below the corner stays in the book, and so
-- does a tap on the corner with the top bar switched off.
-- Expect every "BACK ..." line to end with "ok".
local dev = ...
local ffi = require("ffi")
local Screen = require("device").screen
local Theme = require("airead.ui.app.theme")
assert(dev.plugin().settings.mock_endpoint, "mock-topbar-back must run in the mock profile")

local SDL = require("ffi/util").loadSDL3()
local S = require("ffi/SDL3")
pcall(ffi.cdef, "bool SDL_PushEvent(SDL_Event *event);")
local function push_tap(x, y)
    local wx, wy = x * S.win_w / S.w, y * S.win_h / S.h
    for _i, down in ipairs({ true, false }) do
        local event = ffi.new("SDL_Event")
        event.button.type = down and SDL.SDL_EVENT_MOUSE_BUTTON_DOWN or SDL.SDL_EVENT_MOUSE_BUTTON_UP
        event.button.which = 1
        event.button.button = SDL.SDL_BUTTON_LEFT
        event.button.down = down
        event.button.clicks = 1
        event.button.x, event.button.y = wx, wy
        assert(SDL.SDL_PushEvent(event), "SDL_PushEvent failed")
    end
end

local function reader()
    local ReaderUI = require("apps/reader/readerui")
    return ReaderUI.instance and ReaderUI.instance.document and ReaderUI.instance or nil
end

local function open_book()
    local app = dev.plugin()
    if not app.app_shell then app:openAiReadApp("shelf") end
    app:appStartReading(app:getAppShelfSnapshot().books[1])
end

-- Where to tap: x on the icon; y on its lower edge, low in the corner, below the corner.
local points = {}
local function measure()
    local ui = reader().ui or reader()
    local height = ui.document:getHeaderHeight()
    local icon = math.floor(height * 0.68)
    local icon_y = math.floor((height - icon) / 2)
    points.x = Theme.px(Theme.margin) + math.floor(icon / 2)
    points.icon_edge = icon_y + icon - 1
    points.bar_bottom = height - 1
    points.corner_low = math.floor(Screen:getHeight() / 8) - 10
    points.below_corner = math.floor(Screen:getHeight() / 8) + 40
    dev.log(("BACK geometry screen=%dx%d bar=%d icon=%d..%d corner=%d"):format(Screen:getWidth(),
        Screen:getHeight(), height, icon_y, icon_y + icon, math.floor(Screen:getHeight() / 8)))
end

local function expect_closed(label)
    dev.log(("BACK %s: %s"):format(label, reader() == nil and "ok" or "FAILED (still reading)"))
end
local function expect_open(label)
    dev.log(("BACK %s: %s"):format(label, reader() ~= nil and "ok" or "FAILED (left the book)"))
end

dev.run{
    {0.2, function()
        local ReaderUI = require("apps/reader/readerui")
        if ReaderUI.instance then ReaderUI.instance:onHome() end
    end},
    {2.5, open_book},
    {8, function()
        measure()
        push_tap(points.x, points.icon_edge)
    end},
    {2.5, function()
        expect_closed("icon's lower edge (y=" .. points.icon_edge .. ") leaves")
        open_book()
    end},
    {8, function() push_tap(points.x, points.bar_bottom) end},
    {2.5, function()
        expect_closed("bar's bottom (y=" .. points.bar_bottom .. ") leaves")
        open_book()
    end},
    {8, function() push_tap(points.x, points.corner_low) end},
    {2.5, function()
        expect_closed("low in the corner (y=" .. points.corner_low .. ") leaves")
        open_book()
    end},
    {8, function() push_tap(points.x, points.below_corner) end},
    {2.5, function()
        expect_open("below the corner (y=" .. points.below_corner .. ") stays")
        reader().airead:chromeSetStatus("top_bar", false)
    end},
    {2, function() push_tap(points.x, points.icon_edge) end},
    {2.5, function()
        expect_open("top bar off: the corner is KOReader's")
        reader().airead:chromeSetStatus("top_bar", true)
        reader():onHome()
    end},
    {3, function()
        local app = dev.plugin()
        if app.app_shell then app:closeAiReadApp() end
        dev.done()
    end},
}
