-- airead.ui.range_reader: a chapter opens in the 章节版 file holding it (going there in the open
-- one), in the open file's new version (reloading it), by waiting for the download fetching it,
-- or downloaded into a file; at the end of a file reading goes on in the next chapter, and the
-- chapters after the one being read are downloaded in the background near a file's end.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local scheduled, events, shown = {}, {}, {}
-- The Kindle's lock screen (Device.screen_saver_mode): nothing may appear over it.
local device = { screen_saver_mode = false }
package.preload["device"] = function() return device end
package.preload["ui/event"] = function()
    return { new = function(_self, name, ...) return { name = name, args = { ... } } end }
end
package.preload["ui/uimanager"] = function()
    return { scheduleIn = function(_self, _delay, fn) scheduled[#scheduled + 1] = fn end,
        show = function(_self, widget) shown[#shown + 1] = widget end, close = function() end }
end
package.preload["ui/widget/confirmbox"] = function() return { new = function(_self, o) return o end } end
local rendered = {}
package.preload["airead.lib.content"] = function()
    return {
        range_workspace = function() return { text_dir = "/ws" } end,
        range_chapter_exists = function(_ws, _chapter, index) return rendered[index] == true end,
    }
end
package.preload["airead.lib.diagnostics"] = function() return { mark = function() end, record = function() end } end
local jobs = {}
package.preload["airead.lib.downloader"] = function()
    return { rangeJob = function(book_id) return jobs[tostring(book_id)] end }
end
local files = {}
package.preload["airead.lib.plugin_util"] = function()
    return { tr = function(text) return text end,
        T = function(text, ...)
            local values = { ... }
            return (text:gsub("%%(%d+)", function(index) return tostring(values[tonumber(index)] or "") end))
        end,
        file_exists = function(path) return files[path] == true end }
end
local waiting = {}
package.preload["airead.lib.range_files"] = function()
    return { waiting = function(path) return waiting[path] end, release = function() return false end,
        with_waiting = function(book) return book end }
end
package.preload["airead.lib.protocol"] = function() return { is_mp_book = function() return false end } end
package.preload["airead.lib.logger"] = function()
    return { info = function() end, warn = function() end, err = function() end, dbg = function() end }
end

local RangePlan = require("airead.lib.range_plan")
local RangeReader = require("airead.ui.range_reader")

local chapters = {}
for index = 1, 60 do chapters[index] = { chapterUid = 1000 + index, title = "第" .. index .. "章", wordCount = 1000 } end
local book = { book_id = "q", title = "庆余年", chapters = chapters }
-- Chapters 11..20 in one file.
local range_path = "/q/庆余年 - range.epub"
local file = RangePlan.plan(book, chapters, 11, 20, {}).files[1]
RangePlan.apply(book, file, range_path)
files[range_path] = true
for index = 11, 20 do rendered[index] = true end

local opened, reloads, infos = {}, 0, {}
local starts, promotions = {}, {}
local xpointer = "/body/DocFragment[1]/body/p[1]"
local host = setmetatable({
    settings = {
        books_generation = 1,
        get_book = function() return book end,
        get = function(_self, key, default)
            if key == "cache" then return { auto_prefetch_next_chapter = true, prefetch_chapter_count = 10 } end
            if key == "books" then return { q = book } end
            return default
        end,
    },
    ui = {
        document = { file = "/q/other.epub", getXPointer = function() return xpointer end },
        handleEvent = function(_self, event) events[#events + 1] = event end,
        reloadDocument = function() reloads = reloads + 1 end,
    },
    downloader = {
        startRange = function(_self, target, list, plan, options)
            starts[#starts + 1] = { book = target, chapters = list, plan = plan, options = options }
            return true
        end,
        promoteRange = function(_self, book_id, waiter)
            promotions[#promotions + 1] = { book_id = book_id, waiter = waiter }
            return true
        end,
        promotePrefetch = function() return false end,
    },
    ensureChaptersLoaded = function() return chapters end,
    detectWeReadBook = function() return "q" end,
    openFile = function(_self, path) opened[#opened + 1] = path end,
    showInfo = function(_self, text) infos[#infos + 1] = text end,
    showTransientInfo = function() end,
    isNetworkConnected = function() return true end,
}, { __index = RangeReader })

-- In a file: opened at that chapter.
host:openWeReadChapter(book, chapters[13])
expect(opened[1] == range_path and RangeReader._pendingOpen().uid == "1013", "the file opens for chapter 13")
host.ui.document.file = range_path
expect(host:onRangeReaderReady() and events[1].name == "GotoXPointer" and events[1].args[1] == "/body/DocFragment[3]",
    "then goes there: its third chapter")
expect(RangeReader._pendingOpen() == nil, "once")

-- The open file: go there in place (a jump the reader may come back from).
local stacked = 0
host.ui.link = { addCurrentLocationToStack = function() stacked = stacked + 1 end }
host:openWeReadChapter(book, chapters[18], { remember = true })
expect(#opened == 1 and events[2].args[1] == "/body/DocFragment[8]" and stacked == 1, "in place, remembered")

-- The chapter being read, and what is around it.
xpointer = "/body/DocFragment[9]/body/p[4]/text().2"
expect(host:rangeCurrentIndex() == 19, "chapter 19 at the top of the page")
local next_chapter = host:rangeAdjacentChapter(1)
expect(next_chapter == chapters[20], "the next one")

-- Not downloaded: downloaded with the chapters between it and the file (a few chapters away).
host:openWeReadChapter(book, chapters[24])
local start = starts[1]
expect(start and start.plan.files[1].first == 11 and start.plan.files[1].last == 24 and #start.plan.fetch == 4,
    "joined to the file: 21..24 fetched")
start.options.on_complete(true, { files = {} })
table.remove(scheduled, 1)()
expect(#starts == 1 and infos[1] == "This chapter could not be downloaded.", "not in a file after the download: told, not again")
-- Far from every file: a file of its own.
starts = {}
host:openWeReadChapter(book, chapters[50])
expect(starts[1].plan.files[1].first == 50 and starts[1].plan.files[1].name == "range-2", "its own file")

-- The open file's new version holds it: the file is reopened, at that chapter.
waiting[range_path] = { file = RangePlan.plan(book, chapters, 11, 30, {}).files[1] }
host:openWeReadChapter(book, chapters[25])
expect(reloads == 1 and RangeReader._pendingOpen().uid == "1025" and RangeReader._pendingOpen().path == range_path,
    "reloaded")
waiting[range_path] = nil

-- Being downloaded: wait for that download.
starts = {}
jobs.q = { range = RangePlan.plan(book, chapters, 21, 30, {}) }
host:openWeReadChapter(book, chapters[22])
expect(#promotions == 1 and #starts == 0, "waits for it")
jobs.q = nil

-- At the end of the file: the next chapter.
starts = {}
expect(host:rangeContinue() and starts[1] and starts[1].plan.files[1].last == 21, "reads on: chapter 21")

-- Near the end of the file, the next chapters come in the background.
starts = {}
xpointer = "/body/DocFragment[8]/body/p[1]"
host._range_document = nil
expect(not host:maybeReadAhead() and #starts == 0, "not in the first seconds after the file opened")
host._range_opened.at = os.time() - 5
xpointer = "/body/DocFragment[5]/body/p[1]"
expect(not host:maybeReadAhead() and #starts == 0, "chapter 15: not yet")
xpointer = "/body/DocFragment[8]/body/p[1]"
host:maybeReadAhead()
expect(#starts == 1 and starts[1].options.silent and starts[1].plan.files[1].last == 30, "chapter 18: the next ten")
expect(not host:maybeReadAhead() and #starts == 1, "the same chapter again: nothing more")
waiting[range_path] = { file = {} }
xpointer = "/body/DocFragment[9]/body/p[1]"
host:maybeReadAhead()
expect(#starts == 1, "already downloaded, waiting for the reader")
waiting[range_path] = nil

-- A book read one chapter per file (older downloads): the chapters after it into a file.
local legacy = { book_id = "q", chapters = chapters, cached_chapters = { ["1003"] = "/q/c3.epub", ["1004"] = "/q/c4.epub" } }
files["/q/c4.epub"] = true
starts = {}
expect(host:readAheadAfter(legacy, chapters, 3) and starts[1].plan.files[1].first == 5
    and starts[1].plan.files[1].last == 13, "after the chapter files there: 5..13")

-- A download that ends while the Kindle shows its lock screen opens nothing over it (as the
-- downloader's own messages, airead.lib.standby_guard): the chapter opens once it is awake.
opened, starts, scheduled = {}, {}, {}
host.ui.document.file = "/q/other.epub"
host:openWeReadChapter(book, chapters[55])
device.screen_saver_mode = true
starts[1].options.on_complete(true, { files = {} })
table.remove(scheduled, 1)()
expect(#opened == 0 and #scheduled == 1, "locked: it waits")
device.screen_saver_mode = false
book.cached_ranges[#book.cached_ranges + 1] = { path = "/q/庆余年 - range-3.epub", name = "range-3", uids = { "1055" } }
files["/q/庆余年 - range-3.epub"] = true
table.remove(scheduled, 1)()
table.remove(scheduled, 1)()
expect(opened[#opened] == "/q/庆余年 - range-3.epub", "awake: the chapter opens")
-- The reader was closed while the chapter downloaded (back to the App): nothing opens through it,
-- nothing is said. A closed reader keeps no document and has no openFile: KOReader exited.
opened, starts, scheduled = {}, {}, {}
local said = #infos
host:openWeReadChapter(book, chapters[57])
local open_document = host.ui.document
host.ui.document = nil
starts[1].options.on_complete(true, { files = {} })
while #scheduled > 0 do table.remove(scheduled, 1)() end
expect(#opened == 0 and #starts == 1 and #infos == said, "the closed reader opens nothing")
host.ui.document = open_document
-- The read-ahead's message waits too.
local notices = {}
host.showPrefetchNotice = function(_self, text) notices[#notices + 1] = text end
starts, scheduled = {}, {}
host.ui.document.file = range_path
host._range_document, host._read_ahead_fragment, host._read_ahead_failed_at = nil, nil, nil
host._range_opened = { path = range_path, at = os.time() - 5 }
xpointer = "/body/DocFragment[9]/body/p[1]"
host:maybeReadAhead()
device.screen_saver_mode = true
starts[1].options.on_complete(true, { fetched = 10, files = {} })
expect(#notices == 0, "locked: no message")
device.screen_saver_mode = false
table.remove(scheduled, 1)()
expect(#notices == 1, "awake: the message")
-- 下载章节范围: the question "read now?" waits as well.
starts, scheduled, shown = {}, {}, {}
host:downloadChapterRange(book, chapters, 21, 23)
device.screen_saver_mode = true
starts[1].options.on_complete(true, { fetched = 3 })
expect(#shown == 0, "locked: no question")
device.screen_saver_mode = false
table.remove(scheduled, 1)()
expect(#shown == 1 and shown[1].ok_callback, "awake: read now?")

print(("range_reader_spec: %d checks"):format(checks))
