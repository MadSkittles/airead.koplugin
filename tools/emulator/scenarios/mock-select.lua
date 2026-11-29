-- Scenario (MOCK profile): hold on a word in the page body and release (real gestures) to
-- open the App-style selection popup; screenshot; dismiss without saving anything.
local dev = ...
local Device = require("device")
local Event = require("ui/event")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
assert(dev.plugin().settings.mock_endpoint, "mock-select must run in the mock profile")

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
local x, y = math.floor(sw * 0.45), math.floor(sh * 0.36)

dev.run{
    {0.2, function()
        if reader_plugin() then return end
        local plugin = dev.plugin()
        plugin:appStartReading(plugin:getAppShelfSnapshot().books[1])
    end},
    {6, function() gesture("hold", x, y) end},
    {0.3, function() gesture("hold_pan", x + math.floor(sw * 0.3), y) end},
    {0.3, function() gesture("hold_release", x + math.floor(sw * 0.3), y) end},
    {1.5, function() dev.shot("select-popup") end},
    {0.2, function() gesture("tap", math.floor(sw / 2), sh - 40) end},
    -- Single word: KOReader would look it up directly; the App shows the popup instead.
    {1, function() gesture("hold", x, y + 120) end},
    {0.3, function() gesture("hold_release", x, y + 120) end},
    {1.5, function() dev.shot("select-popup-word") end},
    {0.2, function()
        gesture("tap", math.floor(sw / 2), sh - 40) -- dismiss (outside the popup)
    end},
    {1, function() dev.done() end},
}
