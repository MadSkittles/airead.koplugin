-- Scenario (MOCK profile): the App-style top bar ("(<) chapter … bookmark Wi-Fi battery"),
-- a corner-hold bookmark showing the ribbon, status items switched off and on again, and
-- "(<)" closing the book (real tap). Screenshots of the top and bottom strips.
local dev = ...
local Device = require("device")
local Event = require("ui/event")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
assert(dev.plugin().settings.mock_endpoint, "mock-topbar must run in the mock profile")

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
    end},
    {1.5, function()
        dev.log("TOPBAR header_h=" .. tostring(plugin.ui.document:getHeaderHeight()), "title="
            .. plugin:chromeChapterTitle(), "module=" .. tostring(plugin.view.view_modules.weread_topbar ~= nil))
        dev.shot("topbar-plain")
        gesture("hold", sw - 20, sh - 20) -- corner hold: bookmark this page
    end},
    {0.5, function() gesture("hold_release", sw - 20, sh - 20) end},
    {2.0, function()
        dev.shot("topbar-bookmarked")
        gesture("hold", sw - 20, sh - 20) -- remove it again
    end},
    {0.5, function() gesture("hold_release", sw - 20, sh - 20) end},
    {1.5, function()
        plugin:chromeSetStatus("time", false)
        plugin:chromeSetStatus("page", false)
        plugin:chromeSetStatus("top_bar", false)
    end},
    {1.5, function()
        dev.log("TOPBAR off: header_h=" .. tostring(plugin.ui.document:getHeaderHeight()))
        dev.shot("topbar-off")
        for _i, key in ipairs({ "time", "page", "top_bar" }) do plugin:chromeSetStatus(key, true) end
    end},
    {1.5, function()
        dev.log("TOPBAR on again: header_h=" .. tostring(plugin.ui.document:getHeaderHeight()))
        gesture("tap", 30, 15) -- "(<)": close the book
    end},
    {3, function()
        dev.log("TOPBAR after back: reader open=" .. tostring(reader_plugin() ~= nil), "file manager="
            .. tostring(require("apps/filemanager/filemanager").instance ~= nil))
        dev.shot("topbar-after-back")
        dev.done()
    end},
}
