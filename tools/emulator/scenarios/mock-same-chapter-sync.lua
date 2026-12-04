-- Scenario (MOCK profile, the mock's long_book control on): a cloud position elsewhere in the
-- chapter being read is followed, as 觅阅 does. A chapter of the long serial is under one percent
-- of the book: compared by percent, the two were "the same" and the reader stayed where it was.
--   1. Nothing agreed yet, the cloud at paragraph 4 of chapter 60. The reader opens chapter 60
--      (downloaded, at its start): the cloud's place in it is followed.
--   2. Closed there; the phone reads on to paragraph 10 (the same percent). Reopened: followed.
--   3. Reopened without reading anywhere: no jump, and the cloud keeps the phone's exact place.
local dev = ...
local UIManager = require("ui/uimanager")
local ReaderUI = require("apps/reader/readerui")
assert(dev.plugin().settings.mock_endpoint, "mock-same-chapter-sync must run in the mock profile")

local BOOK, UID = "900201", 1060

local function mock(path, body)
    local http, ltn12 = require("socket.http"), require("ltn12")
    local out = {}
    http.request{ url = dev.plugin().settings.mock_endpoint .. path, method = body and "POST" or "GET",
        sink = ltn12.sink.table(out), source = body and ltn12.source.string(body) or nil,
        headers = body and { ["Content-Type"] = "application/json", ["Content-Length"] = tostring(#body) } or nil }
    return table.concat(out)
end

local function seed(paragraph)
    mock("/__progress", ('{"bookId":"%s","chapterUid":%d,"paragraph":%d}'):format(BOOK, UID, paragraph))
end

-- The cloud's chapterOffset for the book (the mock's state).
local function cloud_offset()
    return mock("/__state"):match('"' .. BOOK .. '":%s*{[^}]-"chapterOffset":%s*(%d+)')
end

local function reader_plugin()
    return ReaderUI.instance and ReaderUI.instance.airead
end

local function here()
    local p = reader_plugin()
    local position = p and p.progress_sync:capture_local()
    if not position then return "none" end
    return ("chapter=%s co=%s pr=%s sm=%s"):format(tostring(position.chapter_uid),
        tostring(position.chapter_offset), tostring(position.percent), tostring(position.summary))
end

local function top_text()
    local stack = UIManager._window_stack
    local widget = stack[#stack] and stack[#stack].widget
    return widget and widget.text
end

local function open_book()
    dev.plugin():appStartReading({ bookId = BOOK, title = "长篇连载 · 章节版测试" })
end

local function close_app()
    local app = dev.plugin()
    if app.app_shell and not app.app_shell.closed then app.app_shell:close() end
end

dev.run{
    {0.5, function() if ReaderUI.instance then ReaderUI.instance:onHome() end end},
    {2, function()
        close_app()
        dev.plugin().settings:patch_book(BOOK, { agreed_position = false, last_uploaded_position = false,
            last_local_position = false, local_changed_at = false, pending_upload_position = false,
            pending_upload_reason = false })
        seed(4)
        open_book()
    end},
    -- Chapter 60 from the reader (as from its table of contents): downloaded, opened at its start.
    {8, function()
        local p = assert(reader_plugin(), "the book did not open")
        local record = p.settings:get_book(BOOK)
        for _i, chapter in ipairs(p:ensureChaptersLoaded(record) or {}) do
            if tostring(chapter.chapterUid) == tostring(UID) then p:openWeReadChapter(record, chapter) end
        end
    end},
    {16, function()
        dev.log("SAME 1 at:", here(), "shown:", tostring(top_text()))
        dev.shot("same-chapter-1")
        ReaderUI.instance:onHome()
    end},
    {5, function()
        close_app()
        seed(10)
        open_book()
    end},
    {10, function()
        dev.log("SAME 2 at:", here(), "shown:", tostring(top_text()), "cloud co=" .. tostring(cloud_offset()))
        dev.shot("same-chapter-2")
        ReaderUI.instance:onHome()
    end},
    -- 3. Reopened without reading anywhere: nothing moves, and the cloud keeps the phone's place
    -- (not the top of the page shown here).
    {5, function()
        close_app()
        open_book()
    end},
    {10, function()
        dev.log("SAME 3 at:", here(), "cloud co=" .. tostring(cloud_offset()))
        ReaderUI.instance:onHome()
    end},
    {4, function()
        dev.log("SAME 3 after closing: cloud co=" .. tostring(cloud_offset()))
        close_app()
        dev.done()
    end},
}
