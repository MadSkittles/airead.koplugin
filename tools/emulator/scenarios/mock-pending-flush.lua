-- Scenario (MOCK profile), after mock-close-timing ran with the report refused
--   curl -s -X POST localhost:8765/__control -d '{"status":503,"times":-1,"match":"/web/book/read"}'
-- so that the first shelf book's position waits to be uploaded. Then slow the mock down
--   curl -s -X POST localhost:8765/__control -d '{"delay":3,"times":0,"match":"/web/book/"}'
-- and run this: the App opens, its pending flush (1.5 s later) checks the cloud and sends from a
-- child process. A ticker measures how long KOReader went without running a task meanwhile.
local dev = ...
local UIManager = require("ui/uimanager")
local time = require("ui/time")
assert(dev.plugin().settings.mock_endpoint, "mock-pending-flush must run in the mock profile")

local book_id
local longest, last, ticking = 0, nil, true
local function tick()
    local now = time.to_ms(time.now())
    if last then longest = math.max(longest, now - last) end
    last = now
    if ticking then UIManager:scheduleIn(0.25, tick) end
end

local function waiting()
    local book = dev.plugin().settings:get_book(book_id)
    return book and book.pending_upload_position and book.pending_upload_position.percent
end

dev.run{
    {0.2, function()
        local app = dev.plugin()
        if app.app_shell then app:closeAiReadApp() end
        book_id = tostring(app:getAppShelfSnapshot().books[1].bookId)
        dev.log("FLUSH before: book=" .. book_id, "waiting=" .. tostring(waiting()),
            "count=" .. tostring(app.progress_sync:pending_count()))
        app:openAiReadApp("shelf")
        tick()
    end},
    {14, function()
        ticking = false
        dev.log("FLUSH after: waiting=" .. tostring(waiting()), "longest_stall_ms=" .. longest)
        local app = dev.plugin()
        if app.app_shell then app:closeAiReadApp() end
        dev.done()
    end},
}
