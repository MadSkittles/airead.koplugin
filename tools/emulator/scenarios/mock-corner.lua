-- Scenario (MOCK profile): hold the top-right corner (bookmark toggle + toast) and check the
-- App-style footer (time left, page numbers right). Removes the bookmark again at the end.
local dev = ...
local Device = require("device")
local Event = require("ui/event")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
assert(dev.plugin().settings.mock_endpoint, "mock-corner must run in the mock profile")

local function reader_plugin()
    local ReaderUI = require("apps/reader/readerui")
    return ReaderUI.instance and ReaderUI.instance.airead
end

local function gesture(kind, x, y)
    UIManager:sendEvent(Event:new("Gesture", {
        ges = kind, pos = Geom:new{ x = x, y = y, w = 0, h = 0 }, time = require("ui/time").now(),
    }))
end

dev.run{
    {0.2, function()
        if reader_plugin() then return end
        local plugin = dev.plugin()
        plugin:appStartReading(plugin:getAppShelfSnapshot().books[1])
    end},
    {6, function()
        local sw = Device.screen:getWidth()
        gesture("hold", sw - 20, 20)
    end},
    {0.6, function() dev.shot("corner-bookmark") end},
    {2.5, function()
        local p = reader_plugin()
        local page = p.ui:getCurrentPage()
        dev.log("CORNER bookmarked:", tostring(p.ui.bookmark:isPageBookmarked(p.ui.document:getXPointer())), "page", page)
        local sw = Device.screen:getWidth()
        gesture("hold", sw - 20, 20) -- remove it again
    end},
    {2, function() dev.done() end},
}
