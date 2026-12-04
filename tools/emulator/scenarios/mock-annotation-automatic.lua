-- Scenario (MOCK profile): 划线想法与笔记, automatic. A 完整版 book opened with both switches on
-- and no annotation data yet: without any action its current chapter's underlines are
-- downloaded (background process) and matched (in the reader) within seconds and drawn; in the
-- next chapter, that one too. With the master switch off, opening the book sends no underline
-- request. The switch is restored.
-- Expect every "AUTO ..." verdict line to end with "ok".
local dev = ...
local UIManager = require("ui/uimanager")
local http = require("socket.http")
local ltn12 = require("ltn12")
local json = require("json")
assert(dev.plugin().settings.mock_endpoint, "mock-annotation-automatic must run in the mock profile")
local BOOK = "900011"

local function reader()
    local ReaderUI = require("apps/reader/readerui")
    return ReaderUI.instance and ReaderUI.instance.document and ReaderUI.instance or nil
end
local function reader_plugin() return reader() and reader().airead end
local function verdict(label, ok, detail)
    dev.log(("AUTO %s: %s %s"):format(label, tostring(detail), ok and "ok" or "FAILED"))
end
local function shelf_book(id)
    for _i, book in ipairs(dev.plugin():getAppShelfSnapshot().books) do
        if tostring(book.bookId) == id then return book end
    end
    error("not on the mock shelf: " .. id)
end
-- /book/underlines requests the mock has answered so far.
local function underline_requests()
    local chunks = {}
    http.request{ url = dev.plugin().settings.mock_endpoint .. "/__state", sink = ltn12.sink.table(chunks) }
    local count = 0
    for _i, row in ipairs(json.decode(table.concat(chunks)).requests or {}) do
        if row.api == "/book/underlines" then count = count + 1 end
    end
    return count
end
-- Poll `ready` every half second, at most `seconds`, then go on with done(ok).
local function wait_for(ready, seconds, done)
    local started = os.time()
    local function poll()
        local ok, value = pcall(ready)
        if ok and value then return done(true) end
        if os.time() - started > seconds then return done(false) end
        UIManager:scheduleIn(0.5, poll)
    end
    poll()
end
local function records()
    local p = reader_plugin()
    local overlay = p and p._xpointer_overlay
    return overlay and #(overlay.records or {}) or 0, overlay
end
local function close_reader(done)
    if reader() then reader():onHome() end
    UIManager:scheduleIn(3, done)
end

local steps = {}
local function next_step()
    local step = table.remove(steps, 1)
    if step then UIManager:scheduleIn(0.5, step) else dev.done() end
end

local requests_before
steps[#steps + 1] = function()
    close_reader(function()
        local app = dev.plugin()
        app:setAnnotationsMasterOn(true)
        -- No annotation data yet: the book's annotation database goes.
        local db = app:_annotationStore().legacy:databasePath("weread-book-" .. BOOK)
        for _i, suffix in ipairs({ "", "-wal", "-shm" }) do os.remove(db .. suffix) end
        requests_before = underline_requests()
        app:appStartReading(shelf_book(BOOK))
        wait_for(function() return reader_plugin() ~= nil end, 30, function() next_step() end)
    end)
end
steps[#steps + 1] = function()
    local started = os.time()
    wait_for(function() return records() > 0 end, 40, function(ok)
        local count = records()
        local sent = underline_requests() - requests_before
        verdict("underlines appear without any action", ok and count > 0,
            ("records=%d after %ds, underline requests=%d"):format(count, os.time() - started, sent))
        verdict("the current chapter and the next were downloaded", sent == 2, "requests=" .. sent)
        verdict("no dialog asked", #UIManager._window_stack <= 2, "windows=" .. #UIManager._window_stack)
        dev.shot("auto-lines")
        next_step()
    end)
end
steps[#steps + 1] = function()
    local p = reader_plugin()
    local before = underline_requests()
    p:chromeNextChapter()
    wait_for(function() return underline_requests() > before and not p._external_annotation_sync end, 40, function(ok)
        UIManager:scheduleIn(1.5, function()
            local count = records()
            verdict("the next chapter's next is downloaded in turn", ok, "requests=" .. (underline_requests() - before))
            verdict("lines in the new chapter", count > 0, "records=" .. count)
            dev.shot("auto-next-chapter")
            next_step()
        end)
    end)
end
steps[#steps + 1] = function()
    close_reader(function()
        local app = dev.plugin()
        app:setAnnotationsMasterOn(false)
        local db = app:_annotationStore().legacy:databasePath("weread-book-" .. BOOK)
        for _i, suffix in ipairs({ "", "-wal", "-shm" }) do os.remove(db .. suffix) end
        requests_before = underline_requests()
        app:appStartReading(shelf_book(BOOK))
        wait_for(function() return reader_plugin() ~= nil end, 30, function()
            UIManager:scheduleIn(8, function()
                local sent = underline_requests() - requests_before
                local _count, overlay = records()
                verdict("master off: no underline request", sent == 0, "requests=" .. sent)
                verdict("master off: nothing drawn", overlay and overlay.enabled == false, "enabled=" .. tostring(overlay and overlay.enabled))
                next_step()
            end)
        end)
    end)
end
steps[#steps + 1] = function()
    close_reader(function()
        dev.plugin():setAnnotationsMasterOn(true)
        local app = dev.plugin()
        if app.app_shell then app:closeAiReadApp() end
        next_step()
    end)
end

dev.run{ { 0.2, next_step } }
