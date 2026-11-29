-- Scenario (MOCK profile): open the synthetic book, tap the middle of the page (real
-- gesture through the touch zones), then screenshot the toolbar and each panel.
local dev = ...
local Device = require("device")
local Event = require("ui/event")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
assert(dev.plugin().settings.mock_endpoint, "mock-chrome must run in the mock profile")

local function reader_plugin()
    local ReaderUI = require("apps/reader/readerui")
    return ReaderUI.instance and ReaderUI.instance.airead
end

local function tap(x, y)
    UIManager:sendEvent(Event:new("Gesture", {
        ges = "tap", pos = Geom:new{ x = x, y = y, w = 0, h = 0 }, time = require("ui/time").now(),
    }))
end

dev.run{
    {0.2, function()
        if reader_plugin() then return end
        local plugin = dev.plugin()
        local shelf_books = plugin:getAppShelfSnapshot().books
        plugin:appStartReading(shelf_books[1])
    end},
    {6, function()
        local sw, sh = Device.screen:getWidth(), Device.screen:getHeight()
        tap(math.floor(sw / 2), math.floor(sh / 2))
    end},
    {1.5, function()
        dev.log("CHROME toolbar open:", tostring(reader_plugin()._chrome_toolbar ~= nil))
        dev.shot("chrome-toolbar")
        reader_plugin()._chrome_toolbar:cellAction("progress")
    end},
    {1.5, function()
        dev.shot("chrome-progress")
        reader_plugin()._chrome_toolbar:cellAction("typeset")
    end},
    {1.5, function()
        dev.shot("chrome-typeset")
        reader_plugin():chromeAdjustTypeset("font_size", 1)
        reader_plugin()._chrome_toolbar:refresh()
    end},
    {2.5, function()
        dev.shot("chrome-typeset-after")
        reader_plugin():chromeAdjustTypeset("font_size", -1)
        reader_plugin()._chrome_toolbar:cellAction("device")
    end},
    {1.5, function()
        dev.shot("chrome-device")
        reader_plugin()._chrome_toolbar:close()
        dev.done()
    end},
}
