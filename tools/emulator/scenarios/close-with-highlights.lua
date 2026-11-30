-- Scenario (MOCK profile): closing a WeRead book that has highlights must not crash KOReader.
-- Regression: restoring the crengine header during CloseDocument re-laid the book out, which
-- made ReaderAnnotation update page numbers on the already closed document (FlushSettings).
local dev = ...
local Event = require("ui/event")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
assert(dev.plugin().settings.mock_endpoint, "close-with-highlights must run in the mock profile")

local function reader()
    return require("apps/reader/readerui").instance
end
local function gesture(kind, x, y)
    UIManager:sendEvent(Event:new("Gesture", {
        ges = kind, pos = Geom:new{ x = x, y = y, w = 0, h = 0 }, time = require("ui/time").now(),
    }))
end
local screen = require("device").screen
local sw, sh = screen:getWidth(), screen:getHeight()

dev.run{
    {0.2, function()
        if reader() then return end
        local app = dev.plugin()
        app:appStartReading(app:getAppShelfSnapshot().books[1])
    end},
    {6, function()
        local x, y = math.floor(sw * 0.2), math.floor(sh * 0.4)
        gesture("hold", x, y)
        UIManager:scheduleIn(0.3, function() gesture("hold_pan", x + math.floor(sw * 0.4), y) end)
        UIManager:scheduleIn(0.6, function() gesture("hold_release", x + math.floor(sw * 0.4), y) end)
    end},
    {1.5, function()
        local ui = reader()
        local index = ui.highlight:saveHighlight(true)
        ui.highlight:clear()
        for i = #UIManager._window_stack, 1, -1 do
            local widget = UIManager._window_stack[i].widget
            if widget ~= ui then UIManager:close(widget) else break end
        end
        dev.log("CLOSE highlights=" .. tostring(#ui.annotation.annotations), "saved=" .. tostring(index))
    end},
    {1, function()
        -- The top bar's "(<)": back to the App / file browser.
        reader().airead:onAiReadTopBarBack()
    end},
    {4, function()
        dev.log("CLOSE reader gone=" .. tostring(reader() == nil))
        dev.done()
    end},
}
