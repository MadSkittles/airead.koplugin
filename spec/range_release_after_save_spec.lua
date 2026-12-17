-- A new version of the 章节版 file open in the reader goes in place once KOReader has saved the
-- file's settings. KOReader closes a reader in this order: CloseDocument, the document closed,
-- then (closing the widget) FlushSettings writes its settings — the page left, notes — and
-- CloseWidget. A file that grew at its start moves those saved positions by as many chapters:
-- moved at CloseDocument, KOReader's own write put the old ones back, and the book opened again
-- at the merged file's first chapter (a user's 355 instead of 499, 2026-12-10).
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local ticks = {}
package.preload["ui/uimanager"] = function()
    return {
        scheduleIn = function() end, tickAfterNext = function() end,
        nextTick = function(_self, fn) ticks[#ticks + 1] = fn end,
    }
end
package.preload["airead.lib.content"] = function() return {} end
package.preload["airead.lib.protocol"] = function() return { is_mp_book = function() return false end } end
package.preload["airead.lib.diagnostics"] = function()
    return { mark = function() return 0 end, record = function() end, watch = function() end,
        now_ms = function() return 0 end, since = function() end }
end
package.preload["airead.lib.logger"] = function()
    local quiet = { info = function() end, warn = function() end, err = function() end, dbg = function() end }
    quiet.scoped = function() return quiet end
    return quiet
end
package.preload["airead.lib.plugin_util"] = function()
    return { tr = function(text) return text end, T = function(text) return text end, display_error = tostring,
        file_exists = function() return true end, log_error = tostring }
end
-- KOReader's book settings on disk (the sidecar of each file).
local sidecars = {}
package.loaded["docsettings"] = {
    hasSidecarFile = function(_self, path) return sidecars[path] ~= nil end,
    open = function(_self, path)
        sidecars[path] = sidecars[path] or {}
        return { data = sidecars[path], flush = function() end, purge = function() sidecars[path] = nil end }
    end,
}
package.loaded["readhistory"] = { fileDeleted = function() end }

local RangeFiles = require("airead.lib.range_files")
local Lifecycle = require("airead.lib.reader_lifecycle")

local dir = os.tmpname()
os.remove(dir)
assert(os.execute("mkdir -p '" .. dir .. "'"))
local function write(path, text)
    local file = assert(io.open(path, "wb"))
    file:write(text)
    file:close()
end
local function read(path)
    local file = io.open(path, "rb")
    if not file then return nil end
    local text = file:read("*a")
    file:close()
    return text
end

local path = dir .. "/书【章节版】(2).epub"
local chapters = {}
for index = 1, 30 do chapters[index] = { chapterUid = 1000 + index, title = "第" .. index .. "章" } end
local function uids(first, last)
    local list = {}
    for index = first, last do list[#list + 1] = tostring(1000 + index) end
    return list
end
local books
-- The reader reads chapter 16 (its file's first, so the page is in DocFragment[1]) of a file of
-- 16–20; a download joined 1–15 before it: the new version (1–20) waits for the reader.
local function setup()
    ticks = {}
    RangeFiles._reset()
    write(path, "16-20")
    write(path .. ".new", "1-20")
    books = { ["9"] = { book_id = "9", cached_ranges = { { path = path, name = "range-2", uids = uids(16, 20) } },
        cached_chapters = {} } }
    for _i, uid in ipairs(uids(16, 20)) do books["9"].cached_chapters[uid] = path end
    local file = { first = 1, last = 20, name = "range-2", prepended = 15, absorbs = {}, chapters = {} }
    for index = 1, 20 do file.chapters[index] = { chapter = chapters[index], index = index } end
    RangeFiles.install(books["9"], "9", file, { path = path, pending = path .. ".new" },
        { is_open = function(candidate) return candidate == path end })
    -- What KOReader keeps in memory for the open file, written to the sidecar when it saves.
    local saved = { last_xpointer = "/body/DocFragment[1]/body/p[14]/text().22",
        annotations = { { pos0 = "/body/DocFragment[1]/body/p[3]/text().0", pos1 = "/body/DocFragment[1]/body/p[3]/text().8",
            page = "/body/DocFragment[1]/body/p[3]/text().0" } } }
    sidecars[path] = { last_xpointer = saved.last_xpointer }
    return saved
end
local function copy(value)
    if type(value) ~= "table" then return value end
    local out = {}
    for key, item in pairs(value) do out[key] = copy(item) end
    return out
end

local function host_for(ui)
    return setmetatable({
        ui = ui,
        progress_sync = { on_close_document = function() end },
        downloader = { cancelPrefetch = function() end },
        read_report = { on_close_document = function() end },
        _teardownThoughtInterception = function() end,
        _teardownXPointerOverlayPrototype = function() end,
        _removeReaderHighlightTapGuard = function() end,
        onRangeCloseDocument = function(_self, closed)
            return RangeFiles.release(closed, function() return books end, function(saved) books = saved end)
        end,
    }, { __index = Lifecycle })
end
-- KOReader's ReaderUI:onClose for a reader that is its own dialog: CloseDocument, then the
-- widget closed (FlushSettings writes the settings it keeps, then CloseWidget).
local function koreader_close(host, saved)
    host:onCloseDocument()
    host.ui.document = nil
    sidecars[path] = copy(saved)
    if host.onCloseWidget then host:onCloseWidget() end
end

local saved = setup()
local ui = { document = { file = path } }
ui.dialog = ui
local host = host_for(ui)
koreader_close(host, saved)
expect(read(path) == "1-20", "the new version is in place")
expect(sidecars[path].last_xpointer == "/body/DocFragment[16]/body/p[14]/text().22",
    "the page left moves with the chapters put before it: " .. tostring(sidecars[path].last_xpointer))
expect(sidecars[path].annotations[1].pos0 == "/body/DocFragment[16]/body/p[3]/text().0"
    and sidecars[path].annotations[1].page == "/body/DocFragment[16]/body/p[3]/text().0", "and the notes")
expect(#books["9"].cached_ranges == 1 and #books["9"].cached_ranges[1].uids == 20, "the record knows the new file")
for _i, fn in ipairs(ticks) do fn() end
expect(sidecars[path].last_xpointer == "/body/DocFragment[16]/body/p[14]/text().22", "moved once")

-- The widget's close never told (another plugin kept the event): the next tick, after
-- KOReader's close is over.
saved = setup()
ui = { document = { file = path } }
ui.dialog = ui
host = host_for(ui)
host:onCloseDocument()
ui.document = nil
sidecars[path] = copy(saved)
expect(read(path) == "16-20", "nothing in place while KOReader closes")
for _i, fn in ipairs(ticks) do fn() end
expect(read(path) == "1-20" and sidecars[path].last_xpointer == "/body/DocFragment[16]/body/p[14]/text().22",
    "in place on the next tick")

-- A reader inside another dialog saves its settings before CloseDocument: in place at once.
saved = setup()
ui = { document = { file = path }, dialog = {} }
host = host_for(ui)
sidecars[path] = copy(saved)
host:onCloseDocument()
expect(read(path) == "1-20" and sidecars[path].last_xpointer == "/body/DocFragment[16]/body/p[14]/text().22",
    "settings saved first: in place at CloseDocument")

-- Nothing waiting: a close changes nothing.
RangeFiles._reset()
ticks = {}
ui = { document = { file = path } }
ui.dialog = ui
host = host_for(ui)
koreader_close(host, { last_xpointer = "/body/DocFragment[2]/body/p[1]/text().0" })
for _i, fn in ipairs(ticks) do fn() end
expect(sidecars[path].last_xpointer == "/body/DocFragment[2]/body/p[1]/text().0", "nothing moved")

os.execute("rm -rf '" .. dir .. "'")
print(("range_release_after_save_spec: %d checks"):format(checks))
