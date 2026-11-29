-- Scenario (MOCK profile only: synthetic account and books, no personal data): the README
-- screenshots, saved at half size into the repo's screenshots/ folder as app-*.png.
-- Run with the mock server reset first: curl -X POST <mock>/__eink -d '{"reset":true}'.
local dev = ...
local Device = require("device")
local Event = require("ui/event")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
assert(dev.plugin().settings.mock_endpoint, "readme-screenshots must run in the mock profile")

-- The plugin folder is a link to the repository (run-emu.sh -p), so this is its screenshots/.
local OUT = dev.plugin().path .. "/screenshots/"
local Screen = Device.screen

-- Half-size PNG of the current screen.
local function capture(name)
    local RenderImage = require("ui/renderimage")
    local bb = Screen.bb
    local w, h = Screen:getWidth(), Screen:getHeight()
    local scaled = RenderImage:scaleBlitBuffer(bb:copy(), math.floor(w / 2), math.floor(h / 2), true)
    scaled:writePNG(OUT .. name .. ".png")
    scaled:free()
    dev.log("README saved", name)
end

local function gesture(kind, x, y)
    UIManager:sendEvent(Event:new("Gesture", {
        ges = kind, pos = Geom:new{ x = x, y = y, w = 0, h = 0 }, time = require("ui/time").now(),
    }))
end

local function top()
    local stack = UIManager._window_stack
    return stack[#stack] and stack[#stack].widget
end

local function reader_plugin()
    local ReaderUI = require("apps/reader/readerui")
    return ReaderUI.instance and ReaderUI.instance.airead
end

local sw, sh = Screen:getWidth(), Screen:getHeight()
local app
dev.run{
    {0.2, function()
        local ReaderUI = require("apps/reader/readerui")
        if ReaderUI.instance then ReaderUI.instance:onHome() end
    end},
    {2.5, function()
        app = dev.plugin()
        app:einkClient():forget()
        app:openWeReaderApp("store")
    end},
    {5, function() capture("app-store") app.app_shell:switchTab("shelf") end},
    {4, function() capture("app-shelf") app.app_shell:switchTab("me") end},
    {5, function() capture("app-profile") app:showAppAccount() end},
    {4, function()
        capture("app-account")
        app:showAppWeeklyReading() -- asks for the e-ink authorization first
    end},
    {1.5, function()
        local dialog = top()
        if dialog and dialog.ok_callback then
            UIManager:close(dialog)
            dialog.ok_callback()
        end
    end},
    {9, function()
        capture("app-rewards")
        app:einkClient():forget()
        app.app_shell:close()
        app:appStartReading(app:getAppShelfSnapshot().books[1])
    end},
    {7, function() gesture("tap", math.floor(sw / 2), math.floor(sh / 2)) end},
    {2, function()
        capture("app-reader-toolbar")
        reader_plugin()._chrome_toolbar:close()
    end},
    {1.5, function()
        local x, y = math.floor(sw * 0.2), math.floor(sh * 0.3)
        gesture("hold", x, y)
        UIManager:scheduleIn(0.3, function() gesture("hold_pan", x + math.floor(sw * 0.4), y) end)
        UIManager:scheduleIn(0.6, function() gesture("hold_release", x + math.floor(sw * 0.4), y) end)
    end},
    {2, function()
        capture("app-select")
        gesture("tap", math.floor(sw / 2), sh - 40)
    end},
    {1.5, function()
        reader_plugin():chromeShowDiscover()
    end},
    {3, function()
        capture("app-community")
        local hub = top()
        if hub and hub.close then hub:close() end
        dev.done()
    end},
}
