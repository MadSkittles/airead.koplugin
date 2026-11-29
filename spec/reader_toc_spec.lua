-- Reader 目录 (☰): entries from the WeRead chapter list when the book is read one chapter
-- file at a time, from KOReader's TOC for full-book files; tapping an entry opens that
-- chapter or jumps inside the document (recording the origin for 「‹ 返回原进度」).
package.path = "./?.lua;./?/init.lua;" .. package.path

local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

package.preload["ui/event"] = function()
    return { new = function(_self, name, arg) return { name = name, arg = arg } end }
end
package.preload["airead.lib.plugin_util"] = function()
    return { tr = function(text) return text end, T = function(text) return text end }
end
package.preload["airead.ui.app.toc_page"] = function()
    return { new = function(_self, host) return { kind = "toc", host = host } end }
end
package.preload["airead.ui.app.notes_page"] = function()
    return { new = function(_self, host) return { kind = "notes", host = host, only_bookmarks = false } end }
end

local Toc = require("airead.ui.reader_toc")

local events, stacked, shown, opened = {}, 0, {}, {}
local context
local chapters = { { chapterUid = 11, title = "一", level = 1 }, { chapterUid = 12, title = "二", level = 2 } }
local book = { book_id = "900001", title = "山谷来信" }
local host = setmetatable({
    ui = {
        rolling = true,
        link = { addCurrentLocationToStack = function() stacked = stacked + 1 end },
        toc = {
            filled = false,
            toc = { { title = "A", depth = 1, page = 1, xpointer = "x1" }, { title = "B", depth = 1, page = 8, xpointer = "x2" } },
            fillToc = function(self) self.filled = true end,
        },
        doc_props = { display_title = "Document title" },
        getCurrentPage = function() return 9 end,
        handleEvent = function(_self, event) events[#events + 1] = event end,
    },
    chromeChapterContext = function() return context end,
    chromeBook = function() return book end,
    chromeShowPage = function(_self, view) shown[#shown + 1] = view; return { view = view } end,
    appOpenChapterNow = function(_self, target_book, chapter) opened[#opened + 1] = { book = target_book, chapter = chapter } end,
}, { __index = Toc })

-- One chapter file at a time: the WeRead chapter list, the open chapter is current.
context = { index = 2, count = 2, full_book = false, chapters = chapters, book = book }
local entries = host:weReadTocEntries()
expect(#entries == 2 and entries[2].current and entries[2].chapter == chapters[2], "chapter list entries")
expect(host:weReadTocTitle() == "山谷来信", "book title")

-- Another chapter opens it; the open chapter goes back to its start (origin recorded).
local closed = 0
local shell = { close = function() closed = closed + 1 end }
host:jumpToWeReadTocEntry(shell, entries[1])
expect(closed == 1 and opened[1] and opened[1].chapter == chapters[1] and opened[1].book == book, "opens chapter")
host:jumpToWeReadTocEntry(shell, entries[2])
expect(#opened == 1 and stacked == 1 and events[#events].name == "GotoPage" and events[#events].arg == 1,
    "current chapter: back to its start")

-- Full-book file: KOReader's TOC, current entry by page; a jump records the origin.
context = { index = 1, count = 2, full_book = true, chapters = chapters, book = book }
entries = host:weReadTocEntries()
expect(host.ui.toc.filled and #entries == 2 and entries[2].current and entries[2].xpointer == "x2", "TOC entries")
host:jumpToWeReadTocEntry(shell, entries[1])
expect(stacked == 2 and events[#events].name == "GotoXPointer" and events[#events].arg == "x1", "xpointer jump")
host.ui.rolling = nil
host:jumpToWeReadTocEntry(shell, entries[2])
expect(events[#events].name == "GotoPage" and events[#events].arg == 8, "page jump (paged documents)")

-- Not a mapped WeRead book: KOReader's TOC and the document title.
context, book = nil, nil
expect(#host:weReadTocEntries() == 2 and host:weReadTocTitle() == "Document title", "fallbacks")

-- ☰ opens the 目录 page; its bookmark icon opens the notes page in bookmarks-only mode.
host:chromeShowToc()
expect(shown[#shown].kind == "toc" and shown[#shown].host == host, "TOC page")
host:showWeReadBookmarks()
expect(shown[#shown].kind == "notes" and shown[#shown].only_bookmarks == true, "bookmarks list")
print(("reader_toc_spec: %d checks"):format(checks))
