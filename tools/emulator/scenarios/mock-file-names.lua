-- Scenario (MOCK profile): names of the downloaded EPUB files. A new 完整版 is "<书名>【完整版】",
-- a new 章节版 "<书名>【章节版】", the book's next ones "<书名>【章节版】(2)", "(3)"... A book
-- downloaded before keeps its file names ("<书名> - full.epub", "<书名> - range.epub").
-- Expect every "NAMES ..." line to end with "ok". Leaves the new files in the mock profile (a
-- rerun finds them and checks the same).
local dev = ...
local UIManager = require("ui/uimanager")
local RangePlan = require("airead.lib.range_plan")
assert(dev.plugin().settings.mock_endpoint, "mock-file-names must run in the mock profile")

local function basename(path) return tostring(path):match("([^/]+)$") end
local function exists(path)
    local file = type(path) == "string" and io.open(path, "rb")
    if file then file:close() end
    return file and true or false
end
local function reader()
    local ReaderUI = require("apps/reader/readerui")
    return ReaderUI.instance and ReaderUI.instance.document and ReaderUI.instance or nil
end
local function record_of(id)
    local books = dev.plugin().settings:get("books", {})
    return books[tostring(id)] or books[tonumber(id)]
end
local function shelf_book(id)
    for _i, book in ipairs(dev.plugin():getAppShelfSnapshot().books) do
        if tostring(book.bookId) == tostring(id) then return book end
    end
    error("not on the mock shelf: " .. tostring(id))
end
local function verdict(label, ok, detail)
    dev.log(("NAMES %s: %s %s"):format(label, tostring(detail), ok and "ok" or "FAILED"))
end

local steps = {}
local function next_step()
    local step = table.remove(steps, 1)
    if step then UIManager:scheduleIn(0.5, step) else dev.done() end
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
local function download_full(id, done)
    local plugin = dev.plugin()
    local book = shelf_book(id)
    local record = plugin:prepareBookRecord(book) or book
    plugin:loadChapters(record, function(chapters)
        local finished
        local started = plugin.downloader:start(record, chapters or {}, "full", {
            offer_read = false,
            silent_completion = true,
            on_complete = function(ok) finished = ok == true end,
        })
        if not started then return done(false) end
        wait_for(function() return finished ~= nil end, 90, function() done(finished == true) end)
    end)
end
local function close_reader(done)
    if reader() then reader():onHome() end
    UIManager:scheduleIn(2.5, done)
end

-- A new 完整版.
steps[#steps + 1] = function()
    close_reader(function()
        download_full("900011", function(ok)
            local book = shelf_book("900011")
            local path = (record_of("900011") or {}).cached_full_book
            verdict("new 完整版", ok and basename(path) == book.title .. "【完整版】.epub" and exists(path),
                basename(path))
            next_step()
        end)
    end)
end
-- A 完整版 downloaded before: downloaded again into its file, name and all.
steps[#steps + 1] = function()
    local before = (record_of("900005") or {}).cached_full_book
    download_full("900005", function(ok)
        local path = (record_of("900005") or {}).cached_full_book
        local book = shelf_book("900005")
        local dir = tostring(path):match("^(.*)/")
        verdict("old 完整版 keeps its file", ok and path == before and basename(path):find(" - full.epub", 1, true)
            and not exists(dir .. "/" .. book.title .. "【完整版】.epub"), basename(path))
        next_step()
    end)
end
-- A new 章节版: reading a book never downloaded.
steps[#steps + 1] = function()
    local book = shelf_book("900010")
    dev.plugin():appStartReading(book)
    wait_for(function() return reader() ~= nil end, 60, function(ok)
        local file = ok and reader().document.file
        verdict("new 章节版", ok and basename(file) == book.title .. "【章节版】.epub", basename(file))
        close_reader(next_step)
    end)
end
-- The next 章节版 file of a book whose files have the old names: "(n)", the old ones kept.
steps[#steps + 1] = function()
    local plugin = dev.plugin()
    local record = record_of("900201")
    assert(record, "the long mock book has no record: run mock-range-reading first")
    local old = {}
    for _i, range in ipairs(record.cached_ranges or {}) do old[#old + 1] = range.path end
    plugin:loadChapters(record, function(chapters)
        local ranges = RangePlan.ranges(record, chapters, exists)
        local far
        for index = #chapters, 1, -1 do
            local clear = true
            for _i, range in ipairs(ranges) do
                if index >= range.first - 12 and index <= range.last + 12 then clear = false end
            end
            if clear then far = chapters[index] break end
        end
        assert(far, "no chapter far from the book's files")
        plugin:openWeReadChapter(record, far)
        wait_for(function() return reader() ~= nil end, 60, function(ok)
            local file = ok and reader().document.file
            local kept = true
            for _i, path in ipairs(old) do kept = kept and exists(path) end
            verdict("next 章节版", ok and basename(file):match("^长篇连载 · 章节版测试【章节版】%(%d+%)%.epub$") ~= nil
                and kept, basename(file) .. " (old files kept: " .. tostring(kept) .. ")")
            close_reader(next_step)
        end)
    end)
end
steps[#steps + 1] = function()
    local app = dev.plugin()
    if app.app_shell then app:closeAiReadApp() end
    next_step()
end

dev.run{ { 0.2, next_step } }
