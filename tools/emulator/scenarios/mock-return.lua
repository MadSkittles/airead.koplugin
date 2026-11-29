-- Scenario (MOCK profile): seek with the progress slider (records the origin), check the
-- 「‹ 返回原进度」 pill in the footer, tap it (real gesture) and land back on the origin page.
local dev = ...
local Device = require("device")
local Event = require("ui/event")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
assert(dev.plugin().settings.mock_endpoint, "mock-return must run in the mock profile")

local function reader_plugin()
    local ReaderUI = require("apps/reader/readerui")
    return ReaderUI.instance and ReaderUI.instance.airead
end

local function gesture(kind, x, y)
    UIManager:sendEvent(Event:new("Gesture", {
        ges = kind, pos = Geom:new{ x = x, y = y, w = 0, h = 0 }, time = require("ui/time").now(),
    }))
end

local sw, sh = Device.screen:getWidth(), Device.screen:getHeight()
local plugin

dev.run{
    {0.2, function()
        if reader_plugin() then return end
        local app = dev.plugin()
        app:appStartReading(app:getAppShelfSnapshot().books[1])
    end},
    {6, function()
        plugin = reader_plugin()
        plugin.ui:handleEvent(Event:new("GotoPage", 1))
        plugin.ui.link.location_stack = {}
    end},
    {1, function()
        plugin:showWeReadReaderToolbar("progress")
        plugin:chromeSeek(0.9)
        if plugin._chrome_toolbar then plugin._chrome_toolbar:close() end
    end},
    {1.5, function()
        dev.log("RETURN after seek: page=" .. tostring(plugin.ui:getCurrentPage()), "pill="
            .. tostring(plugin:chromeReturnState() ~= nil), "history=" .. #plugin.ui.link.location_stack)
        dev.shot("return-pill")
        local footer_h = plugin.view.footer:getHeight()
        gesture("tap", math.floor(sw / 2), sh - math.floor(footer_h / 2))
    end},
    {1.5, function()
        dev.log("RETURN after tap: page=" .. tostring(plugin.ui:getCurrentPage()), "pill="
            .. tostring(plugin:chromeReturnState() ~= nil))
        dev.shot("return-back")
        dev.done()
    end},
}
