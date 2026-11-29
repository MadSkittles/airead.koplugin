-- Scenario (MOCK profile): precise progress in a TXT-format book (self-made in the mock:
-- WeRead serves imported TXT books as plain text, t_0 + t_1). Offsets count UTF-16 units of
-- that text; line 3 of every chapter holds an emoji, so offsets after it differ from
-- character counts, and lines start with full-width indents.
--   A. capture: the chapter start and later pages are uploaded; the mock checks each summary
--      against its own text.
--   B. restore in the open chapter, C. into the next chapter (downloaded on confirmation, its
--      text only known once downloaded).
-- Sync settings are restored at the end.
local dev = ...
local Event = require("ui/event")
local UIManager = require("ui/uimanager")
assert(dev.plugin().settings.mock_endpoint, "mock-progress-txt must run in the mock profile")
local BOOK = "900301"

local function http_json(method, path, body)
    local http, ltn12, json = require("socket.http"), require("ltn12"), require("json")
    local chunks, payload = {}, body and json.encode(body) or nil
    http.request{
        url = "http://127.0.0.1:8765" .. path, method = method,
        source = payload and ltn12.source.string(payload) or nil,
        sink = ltn12.sink.table(chunks),
        headers = payload and { ["Content-Type"] = "application/json", ["Content-Length"] = tostring(#payload) } or nil,
    }
    local ok, value = pcall(json.decode, table.concat(chunks))
    return ok and value or nil
end

local function reader_plugin()
    local ReaderUI = require("apps/reader/readerui")
    return ReaderUI.instance and ReaderUI.instance.airead
end

local results = {}
local function verdict(label, ok, detail)
    results[#results + 1] = (ok and "PASS " or "FAIL ") .. label
    dev.log("TXT " .. (ok and "PASS " or "FAIL ") .. label, detail or "")
end

local function capture(label)
    local position, reason = reader_plugin().progress_sync:capture_local()
    if not position then dev.log("TXT " .. label .. ": capture failed", tostring(reason)) return nil end
    dev.log(("TXT %s: chapter=%s co=%s pr=%s precise=%s sm=%s"):format(label, tostring(position.chapter_uid),
        tostring(position.chapter_offset), tostring(position.percent), tostring(position.precise),
        tostring(position.summary)))
    return position
end

local uploaded
local function upload(label)
    uploaded = capture(label)
    if uploaded then reader_plugin().progress_sync:_upload_snapshot(uploaded, "scenario", false) end
end

local function check_upload(label)
    local checks = (http_json("GET", "/__state") or {}).position_checks or {}
    local last = checks[#checks]
    verdict("upload " .. label, last and uploaded and last.bookId == BOOK
        and tonumber(last.chapterOffset) == tonumber(uploaded.chapter_offset) and last.ok == true,
        last and ("co=" .. tostring(last.chapterOffset) .. " text_at_co=" .. tostring(last.text_at_offset)) or "none")
end

local seeded
local function seed(chapter, line, skip)
    local result = http_json("POST", "/__progress", { bookId = BOOK, chapterUid = chapter, paragraph = line, skip = skip })
    seeded = result and result.progress
    dev.log("TXT seeded:", seeded and ("chapter=" .. seeded.chapterUid .. " co=" .. seeded.chapterOffset
        .. " sm=" .. seeded.summary) or "failed")
end

local here
local function check_restored_start(label)
    here = capture(label .. " page")
    if not (here and seeded and here.precise and tostring(here.chapter_uid) == tostring(seeded.chapterUid)
        and here.chapter_offset <= seeded.chapterOffset) then
        return verdict(label, false, "page top " .. tostring(here and here.chapter_offset))
    end
    reader_plugin().ui:handleEvent(Event:new("GotoViewRel", 1))
end
local function check_restored_end(label)
    local next_top = capture(label .. " next page")
    if here and here.precise and seeded and here.chapter_offset <= seeded.chapterOffset then
        verdict(label, next_top and next_top.precise
            and (tostring(next_top.chapter_uid) ~= tostring(seeded.chapterUid)
                or next_top.chapter_offset > seeded.chapterOffset),
            ("page %s..%s seeded %s"):format(here.chapter_offset, tostring(next_top and next_top.chapter_offset),
                seeded.chapterOffset))
        reader_plugin().ui:handleEvent(Event:new("GotoViewRel", -1))
    end
end

local function confirm_download()
    local stack = UIManager._window_stack
    for index = #stack, 1, -1 do
        local widget = stack[index].widget
        if widget and type(widget.ok_callback) == "function" then
            dev.log("TXT confirming:", tostring(widget.ok_text))
            widget.ok_callback()
            return
        end
    end
    dev.log("TXT no confirmation shown")
end

local saved_sync
dev.run{
    {0.2, function()
        local app = dev.plugin()
        saved_sync = app.settings:get("sync")
        app.settings:set("sync", { pull_on_open = false, upload_on_close = false, ask_on_conflict = false,
            upload_interval_minutes = 0 })
        -- Chapter 2 not downloaded: its file and its cached text removed (mock profile).
        local record = app.settings:get("books", {})[BOOK]
        local cached = record and record.cached_chapters or {}
        if cached["2"] then os.remove(cached["2"]) end
        app:weReadAnnotationStore():write(BOOK, { { kind = "original", key = "2" } })
        local current = reader_plugin()
        if current then current.ui:onHome() end
    end},
    {2.5, function()
        local app = dev.plugin()
        local record = app:prepareBookRecord({ bookId = BOOK, title = "夜航随笔 · TXT 测试", author = "测试作者" })
        app:loadChapters(record, function(chapters)
            dev.log("TXT chapters:", tostring(chapters and #chapters))
            app:appOpenChapterNow(record, chapters[1])
        end)
    end},
    -- A. capture and upload
    {8, function()
        local plugin = reader_plugin()
        dev.log("TXT file:", tostring(plugin and plugin.ui.document.file), "pages=" .. tostring(plugin.ui.document:getPageCount()))
        dev.shot("txt-page1")
        upload("chapter 1 start")
    end},
    {3, function() check_upload("chapter 1 start"); reader_plugin().ui:handleEvent(Event:new("GotoPage", 2)) end},
    {1.5, function() dev.shot("txt-page2"); upload("chapter 1 page 2 (after the emoji)") end},
    {3, function() check_upload("chapter 1 page 2"); reader_plugin().ui:handleEvent(Event:new("GotoPage", 1)) end},
    -- B. restore in the open chapter
    {1, function() seed(1, 18, 6); reader_plugin().progress_sync:sync_now() end},
    {4, function() dev.shot("txt-restored"); check_restored_start("restore in chapter 1") end},
    {1.5, function() check_restored_end("restore in chapter 1") end},
    -- C. restore into chapter 2 (not downloaded yet)
    {1, function() seed(2, 12, 4); reader_plugin().progress_sync:sync_now() end},
    {3, function() confirm_download() end},
    {9, function() dev.shot("txt-restored-chapter2"); check_restored_start("restore into chapter 2") end},
    {1.5, function() check_restored_end("restore into chapter 2") end},
    {1, function()
        dev.plugin().settings:set("sync", saved_sync)
        dev.log("TXT summary: " .. table.concat(results, " | "))
        dev.done()
    end},
}
