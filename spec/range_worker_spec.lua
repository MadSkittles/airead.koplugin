-- airead.lib.range_worker: the child-process half of a 章节版 download. It fetches what the
-- plan needs at WeRead's pace into the range workspace, retries a chapter, and packs each file
-- next to its place; a chapter it cannot fetch leaves out the files that need it, except that a
-- file growing at its end is cut before it. When WeRead asks to slow down it stops fetching.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local RATE = "WeRead asked to slow down (rate limited)"
local rendered, attempts, packed, failing, events, cover_calls = {}, {}, {}, {}, {}, 0
package.preload["airead.lib.content"] = function()
    return {
        open_range_workspace = function() return { path = "/ws" } end,
        load_range_css = function() return nil end,
        save_range_css = function() end,
        full_download_workspace_used_asset_names = function() return {} end,
        ensure_reader_state = function() events[#events + 1] = "reader" end,
        fetch_single_chapter_source = function(_client, _settings, _book, chapter, state)
            local uid = chapter.chapterUid
            attempts[uid] = (attempts[uid] or 0) + 1
            events[#events + 1] = "fetch " .. uid
            local failure = failing[uid]
            if failure == "rate" then error(RATE) end
            if type(failure) == "number" and attempts[uid] <= failure then error("timeout") end
            state.css = state.css or "body{}"
            return "<p>" .. uid .. "</p>"
        end,
        finalize_single_chapter_content = function(_client, _settings, _book, _chapter, xhtml) return xhtml end,
        save_range_chapter = function(_ws, chapter, index) rendered[index] = chapter.chapterUid end,
        range_chapter_exists = function(_ws, chapter, index) return rendered[index] == chapter.chapterUid end,
        range_epub_path = function(_settings, _book, name) return "/books/q/庆余年 - " .. name .. ".epub" end,
        save_range_epub = function(_settings, _book, list, _ws, path, name)
            packed[#packed + 1] = { path = path, name = name, first = list[1].index, last = list[#list].index }
        end,
        ensure_book_cover = function() cover_calls = cover_calls + 1 end,
    }
end
package.preload["airead.lib.footnotes"] = function()
    return {
        scan_chapter = function() return {} end,
        build_book_index = function() return {} end,
        transform_chapter = function(html) return html, {} end,
        validate = function() return true end,
        has_converted = function() return false end,
        FOOTNOTES_CSS = ".fn{}",
    }
end
package.preload["airead.lib.worker_settings"] = function()
    return { capture = function() return function() return nil end end }
end

local RangePlan = require("airead.lib.range_plan")
local Worker = require("airead.lib.range_worker")

local chapters = {}
for index = 1, 60 do chapters[index] = { chapterUid = 1000 + index, title = "第" .. index .. "章", wordCount = 1000 } end
local function exists() return true end
local function reset()
    attempts, packed, failing, events = {}, {}, {}, {}
end
local sleeps = {}
local clock_now = 0
local cancelled = false
local context = {
    emit = function() end,
    checkCancelled = function() if cancelled then error("__weread_worker_cancelled__", 0) end end,
    sleep = function(seconds) sleeps[#sleeps + 1] = seconds; clock_now = clock_now + seconds end,
}
local options = { interval = function() return 2 end, clock = function() return clock_now end }
local function rendered_by(_chapter, index) return rendered[index] ~= nil end

-- A first range: three chapters fetched two seconds apart, packed as "range" next to its place.
local book = { book_id = "q" }
local plan = RangePlan.plan(book, chapters, 1, 3, { exists = exists, rendered = rendered_by })
local result = Worker.run({}, {}, book, plan, context, options)
expect(events[1] == "reader" and events[2] == "fetch 1001" and events[4] == "fetch 1003", "the reader session, then in order")
expect(#sleeps == 2 and sleeps[1] == 2 and sleeps[2] == 2, "paced: " .. table.concat(sleeps, ","))
expect(#packed == 1 and packed[1].path == "/books/q/庆余年 - range.epub.new" and packed[1].last == 3, "packed next to its place")
expect(result.files[1].path == "/books/q/庆余年 - range.epub" and result.files[1].pending == packed[1].path
    and result.files[1].index == 1 and result.fetched == 3 and cover_calls == 1, "the files for the parent")
RangePlan.apply(book, plan.files[1], result.files[1].path)

-- A chapter that fails twice is fetched on the third try; one that keeps failing cuts the
-- growing file before it (the chapters before it are read on).
reset(); sleeps = {}
failing[1004] = 2
failing[1006] = 9
plan = RangePlan.plan(book, chapters, 4, 8, { exists = exists, rendered = rendered_by })
result = Worker.run({}, {}, book, plan, context, options)
expect(attempts[1004] == 3 and attempts[1006] == 3, "three tries each")
expect(sleeps[1] == 0.8 and sleeps[2] == 1.6 and sleeps[3] == 0, "a short wait between tries (it counts as the pace)")
expect(rendered[7] == 1007 and rendered[8] == 1008, "the chapters after it are kept for next time")
expect(#packed == 1 and packed[1].path == "/books/q/庆余年 - range.epub.new" and packed[1].first == 1 and packed[1].last == 5,
    "its own file, cut before the missing chapter")
expect(result.files[1].last == 5 and result.failed == 1, "the parent learns where it ends")

-- A file that cannot do without the missing chapter is left as it was.
reset()
local prepend_book = { cached_ranges = { { path = "/books/q/庆余年 - range.epub", uids = {} } } }
for index = 20, 30 do
    prepend_book.cached_ranges[1].uids[#prepend_book.cached_ranges[1].uids + 1] = tostring(1000 + index)
    rendered[index] = 1000 + index
end
failing[1018] = 9
plan = RangePlan.plan(prepend_book, chapters, 17, 19, { exists = exists, rendered = rendered_by })
result = Worker.run({}, {}, prepend_book, plan, context, options)
expect(#plan.files == 1 and plan.files[1].first == 17 and #result.files == 0 and #packed == 0,
    "chapters before a range: without one of them, no file")

-- WeRead asks to slow down: nothing more is asked of it.
reset()
failing[1041] = "rate"
plan = RangePlan.plan({}, chapters, 40, 45, { exists = exists, rendered = rendered_by })
result = Worker.run({}, {}, {}, plan, context, options)
expect(attempts[1041] == 1 and attempts[1042] == nil, "stopped at once")
expect(result.rate_limited and #result.files == 1 and packed[1].last == 40, "what came before it is packed")

-- Cancelled: the error goes up to the worker (no result file of its own).
reset()
cancelled = true
local ok, err = pcall(Worker.run, {}, {}, {}, RangePlan.plan({}, chapters, 50, 52, { exists = exists, rendered = rendered_by }),
    context, options)
expect(not ok and tostring(err):find("__weread_worker_cancelled__", 1, true), "cancelled")
cancelled = false

-- Packing only (chapters already in the workspace): no reader session, no request.
reset()
plan = RangePlan.plan({}, chapters, 20, 25, { exists = exists, rendered = rendered_by })
result = Worker.run({}, {}, {}, plan, context, options)
expect(result.fetched == 0 and #result.files == 1, "one file, nothing fetched")
expect(#events == 0 and #packed == 1, "nothing fetched, the file packed")

print(("range_worker_spec: %d checks"):format(checks))
