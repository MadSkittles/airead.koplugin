-- Scenario (MOCK profile): rotate a WeRead book to landscape (two columns) and back to
-- portrait (one column); log the visible page count and screenshots.
local dev = ...
local Event = require("ui/event")
assert(dev.plugin().settings.mock_endpoint, "mock-columns must run in the mock profile")

local function reader_plugin()
    local ReaderUI = require("apps/reader/readerui")
    return ReaderUI.instance and ReaderUI.instance.airead
end

local function state(label)
    local plugin = reader_plugin()
    local screen = require("device").screen
    dev.log("COLUMNS " .. label .. ": screen=" .. screen:getWidth() .. "x" .. screen:getHeight(), "visible="
        .. tostring(plugin and plugin.ui.document:getVisiblePageCount()), "instance=" .. tostring(plugin))
end

dev.run{
    {0.2, function()
        if reader_plugin() then return end
        local app = dev.plugin()
        app:appStartReading(app:getAppShelfSnapshot().books[1])
    end},
    {6, function()
        state("portrait")
        reader_plugin().ui:handleEvent(Event:new("SetRotationMode", 1))
    end},
    {4, function()
        state("landscape")
        dev.shot("columns-landscape")
    end},
    {3, function()
        state("landscape later")
        reader_plugin().ui:handleEvent(Event:new("SetRotationMode", 0))
    end},
    {4, function()
        state("portrait again")
        dev.shot("columns-portrait")
        dev.done()
    end},
}
