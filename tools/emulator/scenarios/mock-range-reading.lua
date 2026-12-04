-- Scenario (MOCK profile): 章节版 reading of the mock long serial (900201, 120 chapters; the mock
-- long_book control puts it on the shelf). Chapter 1 opens in a file of its own, the next
-- chapters come in the background, the reader reads on at the file's end (the file reopens with
-- them), moves inside the file, jumps far (a file of its own), goes back across that file's
-- start (the chapter is put before it) and downloads a chapter range that joins the first file.
local dev = ...
local UIManager = require("ui/uimanager")
assert(dev.plugin().settings.mock_endpoint, "mock-range-reading must run in the mock profile")
local http = require("socket.http")
local ltn12 = require("ltn12")
local BOOK = "900201"

local function control(json)
    http.request{ url = dev.plugin().settings.mock_endpoint .. "/__control", method = "POST",
        source = ltn12.source.string(json),
        headers = { ["Content-Type"] = "application/json", ["Content-Length"] = tostring(#json) } }
end

local function reader_plugin()
    local ReaderUI = require("apps/reader/readerui")
    return ReaderUI.instance and ReaderUI.instance.airead
end

local function state(label)
    local p = reader_plugin()
    local doc = p and p.ui.document
    local context = p and p:rangeDocument()
    local index = context and p:rangeCurrentIndex(context)
    local fragments = doc and require("airead.lib.reader_anchor").fragment_count(doc)
    local job = require("airead.lib.downloader").rangeJob(BOOK)
    dev.log("RANGE", label, "file=", doc and doc.file:match("[^/]+$") or "-",
        "range=", context and (context.range.first .. "-" .. context.range.last) or "-",
        "chapter=", tostring(index), "fragments=", tostring(fragments),
        "waiting=", tostring(doc and require("airead.lib.range_files").waiting(doc.file) ~= nil),
        "job=", job and (job.silent and "silent" or "shown") or "none")
end

local function chapters()
    local p = reader_plugin()
    return p:ensureChaptersLoaded(p.settings:get_book(BOOK))
end

local function close_dialogs()
    -- The completion question ("Read now?") and messages: answered "Close".
    for _i = #UIManager._window_stack, 1, -1 do
        local widget = UIManager._window_stack[_i].widget
        if widget and (widget.ok_text or widget.text) and widget ~= (require("apps/reader/readerui").instance) then
            UIManager:close(widget)
        end
    end
end

dev.run{
    {0.3, function()
        -- A book left open by an earlier run is closed first.
        local open = reader_plugin()
        if open then open.ui:onHome() end
    end},
    {3, function()
        control('{"long_book":true}')
        local p = dev.plugin()
        local books = p.settings:get("books", {})
        if books[BOOK] then
            dev.log("RANGE reset: cleared=", tostring(p:clearBookCache(BOOK)))
        end
        p:appStartReading({ bookId = BOOK, title = "长篇连载 · 章节版测试" })
    end},
    {10, function()
        state("opened")
        dev.shot("range-opened")
    end},
    -- The next ten chapters in the background (about 15 s at WeRead's pace).
    {22, function() state("read ahead") end},
    {0.5, function() reader_plugin():rangeContinue() end},
    {6, function()
        state("read on")
        dev.shot("range-read-on")
        reader_plugin():chromeNextChapter()
    end},
    {2, function()
        state("next in file")
        reader_plugin():chromePrevChapter()
    end},
    {2, function()
        state("previous in file")
        local p = reader_plugin()
        p:appOpenChapterNow(p:chromeBook(), chapters()[40], { remember = true })
    end},
    {12, function()
        state("far jump")
        dev.shot("range-far")
        reader_plugin():chromePrevChapter()
    end},
    {14, function()
        state("back across the file start")
        dev.shot("range-prepended")
        local p = reader_plugin()
        p:downloadChapterRange(p:chromeBook(), chapters(), 12, 20)
    end},
    {70, function()
        close_dialogs()
        state("range downloaded")
        -- The open file's new version holds chapters 1..50: chapter 12 reopens it.
        local p = reader_plugin()
        p:appOpenChapterNow(p:chromeBook(), chapters()[12], { remember = true })
    end},
    {6, function()
        state("taken up")
        dev.shot("range-taken-up")
        local book = reader_plugin().settings:get_book(BOOK)
        for _i, range in ipairs(book.cached_ranges or {}) do
            local exists = io.open(range.path, "rb")
            if exists then exists:close() end
            dev.log("RANGE file", range.name, range.path:match("[^/]+$"), "chapters=", #range.uids,
                "first=", range.uids[1], "last=", range.uids[#range.uids], "on disk=", tostring(exists ~= nil))
        end
        local first = io.open(book.cache_dir .. "/长篇连载 · 章节版测试 - range.epub", "rb")
        if first then first:close() end
        dev.log("RANGE the joined first file is gone:", tostring(first == nil))
        dev.done()
    end},
}
