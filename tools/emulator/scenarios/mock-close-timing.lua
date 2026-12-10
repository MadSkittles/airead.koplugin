-- Scenario (MOCK profile): the way back from a book to the App when the book's progress is
-- uploaded at close. Slow the mock's report request down first, e.g.
--   curl -s -X POST localhost:8765/__control -d '{"delay":3,"match":"/web/book/read"}'
-- and compare `app_open close_ms` in airead-mock/diagnostics.log: the App must not wait for
-- the upload. Reset the control afterwards ('{"delay":0,"match":""}').
local dev = ...
local Event = require("ui/event")
assert(dev.plugin().settings.mock_endpoint, "mock-close-timing must run in the mock profile")

local function reader_plugin()
    local ReaderUI = require("apps/reader/readerui")
    return ReaderUI.instance and ReaderUI.instance.airead
end

dev.run{
    {0.2, function()
        local ReaderUI = require("apps/reader/readerui")
        if ReaderUI.instance then ReaderUI.instance:onHome() end
    end},
    {2.5, function()
        local app = dev.plugin()
        app:openAiReadApp("shelf")
        app:appStartReading(app:getAppShelfSnapshot().books[1])
    end},
    {8, function()
        local p = reader_plugin()
        -- Any dialog about the cloud position is left alone: this device's page is kept.
        p.ui:handleEvent(Event:new("GotoViewRel", 2))
    end},
    {2, function()
        local p = reader_plugin()
        local sync = p.progress_sync
        dev.log("CLOSE before: book=" .. tostring(sync.current_book_id), "verified=" .. tostring(sync.verified),
            "dirty=" .. tostring(sync.dirty))
        p:chromeExit()
    end},
    {10, function()
        local app = dev.plugin()
        dev.log("CLOSE after: app=" .. tostring(app.app_shell ~= nil and not app.app_shell.closed))
        if app.app_shell then app:closeAiReadApp() end
        dev.done()
    end},
}
