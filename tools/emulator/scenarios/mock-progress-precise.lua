-- Scenario (MOCK profile): precise reading progress. Writes go to the mock server only.
--   A. capture: pages of chapter 1 are uploaded; the mock checks each summary against the text
--      at its chapterOffset in its own chapter source (independent of the plugin's code).
--   B. restore in the open chapter: a cloud position seeded mid-paragraph (inside text that
--      repeats in every paragraph) must end up on the page shown.
--   C. restore into another chapter (downloaded on confirmation), D. a chapter start (co = 0),
--   E. the same in the full-book file (cover page first).
-- Sync settings are restored at the end.
local dev = ...
local Event = require("ui/event")
local UIManager = require("ui/uimanager")
local ENDPOINT = assert(dev.plugin().settings.mock_endpoint, "mock-progress-precise must run in the mock profile")
local BOOK = "900001"

local function http_json(method, path, body)
    local http, ltn12, json = require("socket.http"), require("ltn12"), require("json")
    local chunks, payload = {}, body and json.encode(body) or nil
    http.request{
        url = ENDPOINT .. path, method = method,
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
    dev.log("PROGRESS " .. (ok and "PASS " or "FAIL ") .. label, detail or "")
end

local function describe(label, position)
    if not position then
        dev.log("PROGRESS " .. label .. ": no position")
        return
    end
    dev.log(("PROGRESS %s: chapter=%s co=%s pr=%s precise=%s echo=%s sm=%s"):format(label,
        tostring(position.chapter_uid), tostring(position.chapter_offset), tostring(position.percent),
        tostring(position.precise), tostring(position.echo), tostring(position.summary)))
end

local plugin, sync, saved_sync
local function capture(label)
    plugin = reader_plugin()
    sync = plugin.progress_sync
    local position, reason = sync:capture_local()
    if not position then dev.log("PROGRESS " .. label .. ": capture failed", tostring(reason)) end
    describe(label, position)
    return position
end

local function upload(label)
    local position = capture(label)
    if position then sync:_upload_snapshot(position, "scenario", false) end
    return position
end

local function check_upload(label, position)
    local state = http_json("GET", "/__state") or {}
    local checks = state.position_checks or {}
    local last = checks[#checks]
    local same = last and position and tonumber(last.chapterOffset) == tonumber(position.chapter_offset)
    verdict("upload " .. label, same and last.ok == true,
        last and ("co=" .. tostring(last.chapterOffset) .. " sm=" .. tostring(last.summary)
            .. " text_at_co=" .. tostring(last.text_at_offset)) or "no check recorded")
end

local function goto_page(page)
    plugin = reader_plugin()
    plugin.ui:handleEvent(Event:new("GotoPage", page))
end

local seeded
local function seed(chapter, paragraph, skip)
    local result = http_json("POST", "/__progress", { bookId = BOOK, chapterUid = chapter, paragraph = paragraph, skip = skip })
    seeded = result and result.progress
    dev.log("PROGRESS seeded:", seeded and ("chapter=" .. seeded.chapterUid .. " co=" .. seeded.chapterOffset
        .. " pr=" .. seeded.progress .. " sm=" .. seeded.summary) or "failed")
end

-- The seeded position must be on the page: its offset at or after the page top and before the
-- next page's top (both captured in the chapter source).
local here
local function check_restored_start(label)
    here = capture(label .. " page")
    if not here or not seeded then return verdict(label, false, "no position") end
    if tostring(here.chapter_uid) ~= tostring(seeded.chapterUid) then
        return verdict(label, false, "chapter " .. tostring(here.chapter_uid))
    end
    if seeded.chapterOffset == 0 then
        return verdict(label, here.chapter_offset == 0 and here.precise == true, "chapter start")
    end
    if not (here.precise and here.chapter_offset <= seeded.chapterOffset) then
        return verdict(label, false, "page top after the position: " .. tostring(here.chapter_offset))
    end
    plugin.ui:handleEvent(Event:new("GotoViewRel", 1))
end
local function check_restored_end(label)
    local next_top = capture(label .. " next page")
    local ok = here and next_top and seeded and here.precise and next_top.precise
        and (tostring(next_top.chapter_uid) ~= tostring(seeded.chapterUid)
            or next_top.chapter_offset > seeded.chapterOffset)
    verdict(label, ok == true, ("page %s..%s seeded %s"):format(tostring(here and here.chapter_offset),
        tostring(next_top and next_top.chapter_offset), tostring(seeded and seeded.chapterOffset)))
    plugin.ui:handleEvent(Event:new("GotoViewRel", -1))
end

-- 「下载目标章节」 on the confirmation for a chapter that is not downloaded yet.
local function confirm_download()
    local stack = UIManager._window_stack
    for index = #stack, 1, -1 do
        local widget = stack[index].widget
        if widget and type(widget.ok_callback) == "function" then
            dev.log("PROGRESS confirming:", tostring(widget.ok_text))
            widget.ok_callback()
            return true
        end
    end
    dev.log("PROGRESS no download confirmation shown")
    return false
end

local full_path
dev.run{
    {0.2, function()
        local app = dev.plugin()
        saved_sync = app.settings:get("sync")
        app.settings:set("sync", { pull_on_open = false, upload_on_close = false, ask_on_conflict = false,
            upload_interval_minutes = 0 })
        local current = reader_plugin()
        if current then current.ui:onHome() end
    end},
    {2.5, function()
        local app = dev.plugin()
        -- Chapters 2 and 3 not downloaded (mock profile files and their cached sources): cloud
        -- positions there ask first, and their text is only known once downloaded.
        local record = app.settings:get("books", {})[BOOK]
        local cached = record and record.cached_chapters or {}
        for _i, uid in ipairs({ "2", "3" }) do
            if cached[uid] then os.remove(cached[uid]) end
        end
        app:weReadAnnotationStore():write(BOOK, {
            { kind = "original", key = "2" }, { kind = "original", key = "3" },
        })
        -- Chapter 1's own file (the App reads chapter by chapter).
        if cached["1"] and require("libs/libkoreader-lfs").attributes(cached["1"], "mode") == "file" then
            return app:openFile(cached["1"])
        end
        for _i, book in ipairs(app:getAppShelfSnapshot().books) do
            if tostring(book.bookId) == BOOK then return app:appStartReading(book) end
        end
        dev.log("PROGRESS book not on the shelf")
    end},
    -- A. capture and upload
    {7, function()
        plugin = reader_plugin()
        local doc = plugin.ui.document
        dev.log("PROGRESS file:", tostring(doc.file), "pages=" .. tostring(doc:getPageCount()))
        goto_page(2)
    end},
    {1.5, function() dev.shot("progress-page2"); upload("chapter 1 page 2") end},
    {3, function() check_upload("chapter 1 page 2", sync.last_uploaded_position); goto_page(4) end},
    {1.5, function() upload("chapter 1 page 4") end},
    {3, function() check_upload("chapter 1 page 4", sync.last_uploaded_position); goto_page(1) end},
    {1.5, function() upload("chapter 1 page 1") end},
    {3, function() check_upload("chapter 1 page 1", sync.last_uploaded_position) end},
    -- B. restore in the open chapter (mid-paragraph, repeated text)
    {0.5, function()
        seed(1, 15, 40)
        sync:sync_now()
    end},
    {4, function()
        dev.shot("progress-restored-same")
        -- Before any page turn: reading time goes out with the cloud position.
        local position = sync:position_for_report(BOOK)
        verdict("report repeats the cloud position", position and position.echo == true
            and tonumber(position.chapter_offset) == tonumber(seeded.chapterOffset))
        check_restored_start("restore in chapter 1")
    end},
    {1.5, function() check_restored_end("restore in chapter 1") end},
    {1.5, function()
        -- The page turns above count as reading: reports carry this page's own position.
        local position = sync:position_for_report(BOOK)
        describe("report after page turns", position)
        verdict("report follows the reader after a page turn", position and position.echo ~= true
            and position.precise == true and tonumber(position.chapter_offset) == tonumber(here.chapter_offset))
    end},
    -- C. restore into another chapter (not downloaded yet: confirmation), well past its first page
    {0.5, function()
        seed(2, 12, 20)
        sync:sync_now()
    end},
    {3, function() dev.shot("progress-confirm"); confirm_download() end},
    {9, function() dev.shot("progress-restored-chapter2"); check_restored_start("restore into chapter 2") end},
    {1.5, function() check_restored_end("restore into chapter 2") end},
    -- D. a chapter start in the cloud (co = 0), in another chapter
    {0.5, function()
        seed(3, 0, 0)
        sync:sync_now()
    end},
    {3, function() confirm_download() end},
    {9, function()
        dev.shot("progress-restored-chapter3-start")
        check_restored_start("restore to the start of chapter 3")
        upload("chapter 3 start")
    end},
    {3, function() check_upload("chapter 3 start", sync.last_uploaded_position) end},
    -- E. the full-book file
    {0.5, function()
        plugin = reader_plugin()
        local record = plugin.settings:get("books", {})[BOOK]
        plugin:loadChapters(record, function(chapters)
            plugin.downloader:start(record, chapters or {}, "full", {
                offer_read = false, silent_completion = true,
                on_complete = function(ok)
                    full_path = ok and plugin:getFullBookCachePath(plugin.settings:get("books", {})[BOOK])
                    dev.log("PROGRESS full book download:", tostring(ok), tostring(full_path))
                end,
            })
        end)
    end},
    {25, function()
        if full_path then reader_plugin():openFile(full_path) else dev.log("PROGRESS full book missing") end
    end},
    {7, function()
        plugin = reader_plugin()
        local ReaderAnchor = require("airead.lib.reader_anchor")
        dev.log("PROGRESS full book:", tostring(plugin.ui.document.file),
            "fragments=" .. tostring(ReaderAnchor.fragment_count(plugin.ui.document)))
        goto_page(12)
    end},
    {1.5, function() dev.shot("progress-full-page"); upload("full book page 12") end},
    {3, function() check_upload("full book page 12", sync.last_uploaded_position) end},
    {0.5, function()
        seed(4, 10, 20)
        sync:sync_now()
    end},
    {4, function() dev.shot("progress-full-restored"); check_restored_start("restore in the full book") end},
    {1.5, function() check_restored_end("restore in the full book") end},
    {1, function()
        -- Flushed: a restart before the next flush left progress sync off in the mock profile.
        dev.plugin().settings:set("sync", saved_sync)
        dev.plugin().settings:flush()
        dev.log("PROGRESS summary: " .. table.concat(results, " | "))
        dev.done()
    end},
}
