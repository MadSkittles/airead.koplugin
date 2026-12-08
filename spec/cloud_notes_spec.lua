-- The reader's 笔记 page also lists the notes made in the WeRead app (read-only, official
-- gateway): fetched in the background when the page opens (at most once a minute per book),
-- kept in the account's database for offline use, and a tap goes to the passage, opening its
-- chapter first when the book is read one chapter file at a time.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local scheduled = {}
package.preload["ui/uimanager"] = function()
    return { scheduleIn = function(_self, _delay, fn) scheduled[#scheduled + 1] = fn end, nextTick = function() end }
end
package.preload["ui/event"] = function()
    return { new = function(_self, name, ...) return { name = name, args = { ... } } end }
end
package.preload["airead.lib.plugin_util"] = function()
    return { tr = function(text) return text end, T = function(text) return text end,
        log_error = tostring, display_error = tostring }
end
package.preload["airead.lib.logger"] = function()
    return { info = function() end, warn = function() end, err = function() end, dbg = function() end }
end
local found_for, found = {}, nil
package.preload["airead.lib.reader_anchor"] = function()
    return { find = function(_document, target)
        found_for[#found_for + 1] = target
        return found, found and nil or "chapter_not_in_document"
    end }
end

local NoteSync = require("airead.ui.note_sync")

local calls, extras, events, opened = {}, {}, {}, {}
local now = 1000
local chapters = { { chapterUid = 4, chapterIdx = 4, title = "第四章" }, { chapterUid = 5, chapterIdx = 5, title = "第五章" } }
local host = setmetatable({
    _chrome_book_id = "900001",
    settings = { is_api_configured = function() return true end },
    client = {
        gateway = function(_self, api, params)
            calls[#calls + 1] = api .. " " .. tostring(params.bookId or params.bookid)
            if api == "/book/bookmarklist" then
                return { updated = { { chapterUid = 5, chapterIdx = 5, markText = "手机上划的线", range = "30-36",
                    bookmarkId = "b1", createTime = 1, colorStyle = 1, type = 1 } },
                    chapters = { { chapterUid = 5, chapterIdx = 5, title = "第五章" } }, book = { title = "x" } }
            end
            return { reviews = { { review = { reviewId = "r1", content = "手机上的想法", abstract = "第四章的原文",
                chapterUid = 4, range = "5-11", createTime = 2, star = 0 } } } }
        end,
    },
    library_db = {
        cacheShelfExtra = function(_self, name, value) extras[name] = value return true end,
        getShelfExtra = function(_self, name) return extras[name] end,
    },
    runOnlineTask = function(_self, _label, task) task() return true end,
    isNetworkConnected = function() return true end,
    now = function() return now end,
    ui = {
        annotation = { annotations = {} },
        document = { file = "/cache/900001/第四章.epub" },
        link = { addCurrentLocationToStack = function() events[#events + 1] = "stack" end },
        rolling = true,
        handleEvent = function(_self, event) events[#events + 1] = event.name end,
    },
    chromeBook = function() return { book_id = "900001", title = "书" } end,
    ensureChaptersLoaded = function() return chapters end,
    weReadAnnotationStore = function() return { list = function() return {} end } end,
    progress_sync = { capture_local = function() return {}, nil, { document_chapters = { 4 } } end,
        reader_moved = function(sync) sync.moves = (sync.moves or 0) + 1 end },
    openChapter = function(_self, _book, chapter) opened[#opened + 1] = chapter.chapterUid end,
}, { __index = NoteSync })

-- Nothing fetched yet: only this device's notes (none here).
expect(#host:weReadNoteRows(false) == 0, "no notes yet")

-- The page opens: the notes are fetched once and kept.
local refreshed = 0
host:weReadNotesRefresh(function() refreshed = refreshed + 1 end)
expect(table.concat(calls, ",") == "/book/bookmarklist 900001,/review/list/mine 900001", table.concat(calls, ","))
expect(refreshed == 1 and extras["my_notes:900001"], "kept in the account's database")
local rows = host:weReadNoteRows(false)
expect(#rows == 2 and rows[1].text == "手机上的想法" and rows[1].chapter == "第四章"
    and rows[2].text == "手机上划的线", "listed in book order")
expect(#host:weReadNoteRows(true) == 0, "not bookmarks")

-- Opening the page again within a minute does not ask again.
host:weReadNotesRefresh(function() refreshed = refreshed + 1 end)
expect(#calls == 2 and refreshed == 1, "at most once a minute")
now = now + 61
host:weReadNotesRefresh(function() refreshed = refreshed + 1 end)
expect(#calls == 4, "asked again after a minute")

-- A tap on a note in this chapter file: found by its passage, with the way back kept.
found = { xpointer = "/body/DocFragment[1]/p[3]/text().5", how = "text" }
local closed = false
host:jumpToWeReadNote({ close = function() closed = true end }, rows[1])
expect(closed and found_for[1].chapter_uid == "4" and found_for[1].text == "第四章的原文", "searched in its chapter")
expect(events[#events - 1] == "stack" and events[#events] == "GotoXPointer", "jumped, way back kept")
expect(host.progress_sync.moves == 1, "the reader moved there on purpose: the progress sync keeps it there")

-- A note in another chapter file: that chapter opens first, then the passage is found there.
found = nil
host:jumpToWeReadNote(nil, rows[2])
expect(opened[1] == 5, "its chapter opens")
local before = #events
found = { xpointer = "/body/DocFragment[1]/p[9]/text().0", how = "text" }
host.ui.document = { file = "/cache/900001/第五章.epub" }
host.progress_sync.capture_local = function() return {}, nil, { document_chapters = { 5 } } end
host:onCloudNoteReaderReady()
for _i, fn in ipairs(scheduled) do fn() end
expect(events[#events] == "GotoXPointer" and #events > before and found_for[#found_for].text == "手机上划的线",
    "then the passage in it")
-- A queued write whose answer was lost: is it on WeRead already? (airead.lib.write_queue asks.)
local copy = host:weReadCloudCopy("900001", { type = "add_bookmark",
    payload = { bookId = "900001", chapterUid = 5, range = "30-36" } })
expect(copy and copy.bookmarkId == "b1", "the underline is there")
expect(host:weReadCloudCopy("900001", { type = "add_bookmark",
    payload = { bookId = "900001", chapterUid = 5, range = "40-46" } }) == nil, "another range is not")
copy = host:weReadCloudCopy("900001", { type = "add_review",
    payload = { bookId = "900001", chapterUid = 4, range = "5-11", content = "手机上的想法" } })
expect(copy and copy.reviewId == "r1", "the thought is there")
expect(host:weReadCloudCopy("900001", { type = "like_review", payload = {} }) == nil, "other writes cannot be told")
print(("cloud_notes_spec: %d checks"):format(checks))
