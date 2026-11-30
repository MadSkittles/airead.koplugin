-- A book download keeps a steady pace and reuses what it can:
--  * the Web Reader session (psvts) and the time it was opened come back from each chapter's
--    worker (a forked process), so the next chapter can use it again (Content reuses it while
--    it is recent);
--  * each chapter's requests run over one shared connection (Client:with_keepalive);
--  * the next chapter starts no sooner than Downloader.chapter_interval after the previous one
--    started: quick for the first chapters, slower deep into a long book, so a long download
--    stays near the rate of a 777-chapter download WeRead accepted (3.45 s a chapter);
--  * cancelling during that wait stops at once.
package.path = "./?.lua;./?/init.lua;" .. package.path

local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local clock = 0 -- seconds
local queue = {}
local notices = {}
local dialog
package.preload["ui/widget/confirmbox"] = function()
    return { new = function(_self, options) return options end }
end
package.preload["device"] = function()
    return { isKindle = function() return false end, isCervantes = function() return false end,
        isKobo = function() return false end }
end
package.preload["pluginshare"] = function() return {} end
package.preload["ui/uimanager"] = function()
    return {
        scheduleIn = function(_self, delay, callback) queue[#queue + 1] = { delay = delay, run = callback } end,
        unschedule = function(_self, callback)
            for index = #queue, 1, -1 do
                if queue[index].run == callback then table.remove(queue, index) end
            end
        end,
        show = function() end, preventStandby = function() end, allowStandby = function() end,
    }
end
package.preload["logger"] = function()
    return { info = function() end, warn = function() end, err = function() end, dbg = function() end }
end
package.preload["ui/time"] = function()
    return { now = function() return math.floor(clock * 1e6) end, to_s = function(fts) return fts / 1e6 end }
end
package.preload["ffi/util"] = function()
    return {
        runInSubProcess = function() end,
        template = function(text, ...)
            local values = { ... }
            return (text:gsub("%%(%d+)", function(index) return tostring(values[tonumber(index)] or "") end))
        end,
    }
end

-- Workers run in forked processes: what a worker changes on the book stays in the worker, and
-- only what it returns reaches the parent.
local the_book
package.preload["ui/trapper"] = function()
    return {
        wrap = function(_self, fn) fn() end,
        dismissableRunInSubprocess = function(_self, task)
            local parent = {}
            for key, value in pairs(the_book) do parent[key] = value end
            local result = task()
            for key in pairs(the_book) do the_book[key] = nil end
            for key, value in pairs(parent) do the_book[key] = value end
            return true, result
        end,
    }
end
package.preload["airead.lib.protocol"] = function()
    return { normalize_cover_url = function(value) return value end,
        reader_url = function(book_id) return "https://reader/" .. tostring(book_id) end }
end
package.preload["airead.lib.i18n"] = function() return { tr = function(text) return text end } end
package.preload["airead.ui.download_dialog"] = function()
    return { new = function(_self, options)
        dialog = { options = options, show = function() end, close = function() end,
            setTitle = function() end, reportProgress = function() end }
        return dialog
    end }
end
package.preload["airead.lib.thoughts"] = function() return { is_download_enabled = function() return false end } end
package.preload["airead.lib.footnotes"] = function()
    return { scan_chapter = function() return {} end, transform_chapter = function(body) return body, {} end,
        validate = function() return true end, has_converted = function() return false end,
        build_book_index = function() return {} end, FOOTNOTES_CSS = "" }
end

local in_shared_connection = false
local seen = {}
package.preload["airead.lib.content"] = function()
    return {
        ensure_reader_state = function(_client, book) book.psvts, book.psvts_at = "S1", 500 end,
        fetch_single_chapter_source = function(_client, _settings, book, chapter)
            seen[#seen + 1] = { uid = chapter.chapterUid, psvts_at = book.psvts_at, shared = in_shared_connection }
            if chapter.chapterUid == 2 then book.psvts, book.psvts_at = "S2", 700 end -- renewed
            clock = clock + 0.5 -- the requests take half a second
            return "<p>" .. chapter.chapterUid .. "</p>"
        end,
        chapter_needs_image_fetch = function() return false end,
        finalize_single_chapter_content = function(_client, _settings, _book, _chapter, xhtml) return xhtml, {} end,
        save_book_epub = function() return "/cache/book.epub" end,
        cleanup_download_workspace = function() end,
    }
end

local Downloader = require("airead.lib.downloader")

-- The pace: quick for the first chapters, slower further into a long book.
expect(Downloader.chapter_interval(1) == 1.35 and Downloader.chapter_interval(8) == 1.35, "first chapters")
expect(Downloader.chapter_interval(9) == 1.8 and Downloader.chapter_interval(40) == 1.8, "up to 40")
expect(Downloader.chapter_interval(41) == 2.4 and Downloader.chapter_interval(120) == 2.4, "up to 120")
expect(Downloader.chapter_interval(121) == 3.0 and Downloader.chapter_interval(777) == 3.0, "long books")

local opened = 0
local client = {
    with_keepalive = function(_self, fn)
        opened = opened + 1
        in_shared_connection = true
        local ok, value = pcall(fn, { stats = { opened = 1, reused = 2 } })
        in_shared_connection = false
        if not ok then error(value, 0) end
        return value
    end,
}
local settings = {
    get = function(_self, key, default)
        if key == "cache" then return { download_book_images = false } end
        return default
    end,
    set = function() end, flush = function() end,
}
local downloader = Downloader:new {
    settings = settings, client = client,
    require_login = function() return true end,
    run_online_task = function(_label, callback) callback(); return true end,
    refresh_ui = function() end, refresh_shelf = function() end,
    show_info = function() end,
    show_transient = function(text) notices[#notices + 1] = text end,
    safe_callback = function(_label, callback) return callback end,
    open_file = function() end,
}

local function run_queue(stop)
    while #queue > 0 do
        local entry = table.remove(queue, 1)
        if stop and stop(entry) then table.insert(queue, 1, entry); return entry end
        clock = clock + entry.delay
        entry.run()
    end
end

the_book = { book_id = "B", title = "Book" }
local chapters = { { chapterUid = 1, title = "One" }, { chapterUid = 2, title = "Two" }, { chapterUid = 3, title = "Three" } }
local delays = {}
expect(downloader:start(the_book, chapters, "book", { silent_completion = true }), "started")
run_queue(function(entry)
    delays[#delays + 1] = entry.delay
    return false
end)

expect(#seen == 3, "three chapters fetched")
expect(seen[1].psvts_at == 500, "the first chapter uses the session opened when the download started")
expect(seen[2].psvts_at == 500, "the next chapter uses it again")
expect(seen[3].psvts_at == 700, "a session renewed in a worker comes back for the next chapter")
expect(the_book.psvts == "S2" and the_book.psvts_at == 700, "kept on the book")
expect(seen[1].shared and seen[2].shared and seen[3].shared and opened == 3, "each chapter over one connection")

-- Between chapters: the rest of the interval after the chapter's own half second.
local paced = 0
for _i, delay in ipairs(delays) do
    if math.abs(delay - (1.35 - 0.5)) < 1e-6 then paced = paced + 1 end
end
expect(paced == 2, "waited before chapters 2 and 3 only, got " .. table.concat(delays, ","))

-- Cancelling while waiting for the next chapter stops at once.
queue, seen, notices = {}, {}, {}
the_book = { book_id = "C", title = "Other" }
expect(downloader:start(the_book, chapters, "book", { silent_completion = true }), "started again")
local waiting = run_queue(function(entry) return #seen == 1 and entry.delay > 0.5 end)
expect(waiting and #seen == 1, "waiting before the second chapter")
dialog.options.buttons[1][1].callback()
expect(#notices == 1 and notices[1] == "Download cancelled", tostring(notices[1]))
for _i, entry in ipairs(queue) do
    expect(entry ~= waiting, "the wait was dropped")
end
run_queue()
expect(#seen == 1 and #notices == 1, "nothing more was fetched or announced")

print(("downloader_pacing_spec: %d checks"):format(checks))
