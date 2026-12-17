-- Opening a downloaded book again (App shelf, book details) goes where this device left it: the
-- chapter of the book's last local position (written when a book closes, offline too) picks
-- the file. WeRead's reading context (chapter_uid, chapter_idx, progress) moves only online
-- (reading reports, uploads, the cloud's progress) and is the fallback. A 章节版 file opens at
-- KOReader's saved page when that page is in the chapter left, else at the chapter's start.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local files = {}
-- The page KOReader saved for each file (its sidecar's last_xpointer).
local saved = {}
local function empty_module() return {} end
package.preload["airead.lib.book_reviews"] = function() return { format_date = function() return "" end } end
package.preload["airead.ui.book_reviews_view"] = empty_module
package.preload["ui/widget/buttondialog"] = empty_module
package.preload["ui/widget/confirmbox"] = function() return { new = function(_self, o) return o end } end
package.preload["ui/widget/infomessage"] = empty_module
package.preload["ui/widget/inputdialog"] = empty_module
package.preload["ui/widget/progressbardialog"] = empty_module
package.preload["ui/widget/textviewer"] = empty_module
package.preload["ui/event"] = function()
    return { new = function(_self, name, ...) return { name = name, args = { ... } } end }
end
package.preload["ui/uimanager"] = function()
    return { scheduleIn = function(_self, _delay, fn) fn() end, show = function() end, close = function() end }
end
package.preload["device"] = function() return { screen_saver_mode = false } end
package.preload["airead.lib.logger"] = function()
    return { info = function() end, warn = function() end, err = function() end, dbg = function() end }
end
package.preload["airead.lib.protocol"] = function() return { is_mp_book = function() return false end } end
package.preload["airead.lib.plugin_util"] = function()
    return { tr = function(text) return text end, T = function(text) return text end,
        log_error = tostring, display_error = tostring,
        file_exists = function(path) return files[path] == true end }
end
package.preload["airead.lib.content"] = function()
    return { load_catalog_cache = function() return nil end,
        range_workspace = function() return {} end, range_chapter_exists = function() return true end }
end
package.preload["airead.lib.diagnostics"] = function() return { mark = function() end, record = function() end } end
package.preload["airead.lib.downloader"] = function() return { rangeJob = function() return nil end } end
package.preload["airead.lib.range_files"] = function()
    return { waiting = function() return nil end, with_waiting = function(book) return book end }
end
package.preload["docsettings"] = function()
    return {
        hasSidecarFile = function(_self, path) return saved[path] ~= nil end,
        open = function(_self, path) return { data = { last_xpointer = saved[path] } } end,
    }
end

local RangePlan = require("airead.lib.range_plan")
local Library = require("airead.ui.library")
local RangeReader = require("airead.ui.range_reader")

local chapters = {}
for index = 1, 6 do
    chapters[index] = { chapterUid = 1000 + index, chapterIdx = index, title = "第" .. index .. "章", wordCount = 4000 }
end
local FIRST, SECOND = "/q/长篇【章节版】.epub", "/q/长篇【章节版】(2).epub"
-- Two 章节版 files side by side: chapters 1-3 and 4-6 (the next file starts where one is full).
local function book_with_two_files()
    local book = { book_id = "q", title = "长篇", chapters = chapters }
    for _i, span in ipairs({ { 1, 3, FIRST }, { 4, 6, SECOND } }) do
        local plan = RangePlan.plan(book, chapters, span[1], span[2], { separate = true })
        RangePlan.apply(book, plan.files[1], span[3])
        files[span[3]] = true
    end
    return book
end

local book = book_with_two_files()
local opened, events = {}, {}
local host = setmetatable({
    settings = {
        books_generation = 1,
        get = function(_self, _key, default) return default end,
        get_book = function() return book end,
    },
    ui = { handleEvent = function(_self, event) events[#events + 1] = event end },
    detectWeReadBook = function() return "q" end,
    getFullBookCachePath = function() return nil end,
    openFile = function(_self, path) opened[#opened + 1] = path end,
    showInfo = function() end,
}, { __index = function(_t, key) return RangeReader[key] or Library[key] end })

-- Read offline from the end of the first file into the second, to chapter 5, and left there:
-- WeRead's context still names chapter 3 (nothing went up), the local position chapter 5.
book.chapter_uid, book.chapter_idx, book.progress = 1003, 3, 40
book.last_local_position = { chapter_uid = "1005", percent = 75 }
saved[SECOND] = "/body/DocFragment[2]/body/p[7]/text().3" -- chapter 5 (4 + 2 - 1)
saved[FIRST] = "/body/DocFragment[3]/body/p[90]/text().0" -- the end of chapter 3
host:openBookForReading(book)
expect(opened[#opened] == SECOND, "opened again: the second file, where the book was left (got "
    .. tostring(opened[#opened]) .. ")")
expect(RangeReader._pendingOpen() == nil, "at the page KOReader saved in it: no chapter to go to")
-- The reader that opens goes on where this device left the book: progress sync goes back there
-- if KOReader's saved page in the file is elsewhere (a file that changed under it).
local ReopenNote = require("airead.lib.reopen_note")
local note = ReopenNote.take()
expect(note and note.book_id == "q" and note.position.chapter_uid == "1005",
    "the open is noted with the place this device left the book")

-- No local position (a record from before, or never read here): WeRead's context, as before.
book.last_local_position = nil
host:openBookForReading(book)
expect(opened[#opened] == FIRST, "without a local position: the file of WeRead's chapter")
expect(ReopenNote.take() == nil, "nothing to go back to")

-- The page KOReader saved in that file is in another chapter (files joined since): the
-- chapter left opens at its start.
book.last_local_position = { chapter_uid = "1005", percent = 75 }
saved[SECOND] = "/body/DocFragment[1]/body/p[2]/text().0" -- chapter 4
host:openBookForReading(book)
local pending = RangeReader._pendingOpen()
expect(opened[#opened] == SECOND and pending and pending.uid == "1005", "the file, for chapter 5")
host.ui.document = { file = SECOND }
expect(host:onRangeReaderReady() and events[#events].name == "GotoXPointer"
    and events[#events].args[1] == "/body/DocFragment[2]", "then chapter 5's start: its second chapter")
host.ui.document = nil

-- A file never opened (no saved page) holding the chapter left further in: the chapter's start.
saved[SECOND] = nil
host:openBookForReading(book)
pending = RangeReader._pendingOpen()
expect(opened[#opened] == SECOND and pending and pending.uid == "1005", "never opened: for chapter 5")
host.ui.document = { file = SECOND }
host:onRangeReaderReady()
host.ui.document = nil

-- Asked while that file is open (书籍详情 → 阅读 from the reader): the reader is where it is,
-- the file opens as before (no jump to the chapter's start).
saved[SECOND] = "/body/DocFragment[1]/body/p[2]/text().0" -- chapter 4
host.ui.document = { file = SECOND }
local events_before = #events
host:openBookForReading(book)
expect(opened[#opened] == SECOND and RangeReader._pendingOpen() == nil and #events == events_before,
    "the open file: opened as before, no jump")
host.ui.document = nil

-- The file of the chapter left is gone (cache cleared): the nearest file, as before.
files[SECOND] = nil
book.last_local_position = { chapter_uid = "1006" }
host:openBookForReading(book)
expect(opened[#opened] == FIRST and RangeReader._pendingOpen() == nil, "the nearest file left")
files[SECOND] = true

-- One chapter per file (downloads of older versions): the chapter left.
local single = {
    book_id = "s", title = "单章", chapters = chapters, chapter_uid = 1001,
    cached_chapters = { ["1001"] = "/s/1.epub", ["1002"] = "/s/2.epub" },
    last_local_position = { chapter_uid = "1002" },
}
files["/s/1.epub"], files["/s/2.epub"] = true, true
host:openBookForReading(single)
expect(opened[#opened] == "/s/2.epub" and RangeReader._pendingOpen() == nil, "the chapter file left")

print(("range_reopen_spec: %d checks"):format(checks))
