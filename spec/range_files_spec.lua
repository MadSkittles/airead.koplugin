-- airead.lib.range_files: a downloaded 章节版 file replaces the old one and the book record
-- learns its chapters; the file open in the reader waits until KOReader lets go of it, and a
-- file that grew at its start moves the reader's saved positions by as many chapters. Files no
-- longer needed are deleted with their KOReader settings (the open one once it is closed).
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

package.preload["airead.lib.logger"] = function()
    return { info = function() end, warn = function() end, err = function() end, dbg = function() end }
end
-- KOReader's book settings, by book file.
local sidecars, purged = {}, {}
local FakeDocSettings = {}
function FakeDocSettings:hasSidecarFile(path) return sidecars[path] ~= nil end
function FakeDocSettings:open(path)
    sidecars[path] = sidecars[path] or {}
    return { data = sidecars[path], flush = function() end, purge = function() purged[path] = true end }
end
package.loaded["docsettings"] = FakeDocSettings
package.loaded["readhistory"] = { fileDeleted = function() end }

local RangePlan = require("airead.lib.range_plan")
local RangeFiles = require("airead.lib.range_files")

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

local chapters = {}
for index = 1, 40 do chapters[index] = { chapterUid = 1000 + index, title = "第" .. index .. "章", wordCount = 1000 } end
local function exists(path) return read(path) ~= nil end
local range_path = dir .. "/q - range.epub"

-- Not open: in place at once, the record updated, the chapter file it covers deleted.
local book = { cached_chapters = { ["1011"] = dir .. "/q - 第11章.epub" } }
write(dir .. "/q - 第11章.epub", "old chapter")
sidecars[dir .. "/q - 第11章.epub"] = {}
local plan = RangePlan.plan(book, chapters, 10, 14, { exists = exists })
write(range_path .. ".new", "v1")
local state = RangeFiles.install(book, "q", plan.files[1], { path = range_path, pending = range_path .. ".new" },
    { is_open = function() return false end })
expect(state == "installed" and read(range_path) == "v1" and read(range_path .. ".new") == nil, "in place")
expect(book.cached_chapters["1012"] == range_path and book.cached_ranges[1].path == range_path, "the record knows it")
expect(read(dir .. "/q - 第11章.epub") == nil and purged[dir .. "/q - 第11章.epub"], "the chapter file deleted with its settings")

-- A replaced file with the reader's highlights stays on disk (only the record forgets it).
local noted = dir .. "/q - 第15章.epub"
write(noted, "highlighted chapter")
sidecars[noted] = { annotations = { { pos0 = "/body/DocFragment/body/p[2]/text().0", text = "划线" } } }
local noted_book = { cached_chapters = { ["1015"] = noted } }
write(range_path .. ".new", "v0")
RangeFiles.install(noted_book, "q", RangePlan.plan(noted_book, chapters, 15, 16, { exists = exists }).files[1],
    { path = range_path, pending = range_path .. ".new" }, { is_open = function() return false end })
expect(read(noted) == "highlighted chapter" and not purged[noted] and noted_book.cached_chapters["1015"] == range_path,
    "kept with its highlights; the chapter opens in the range")
write(range_path, "v1")

-- Open in the reader: the new file waits; nothing changes until KOReader lets go of it.
sidecars[range_path] = { last_xpointer = "/body/DocFragment[3]/body/p[2]/text().0",
    annotations = { { pos0 = "/body/DocFragment[2]/body/p[1]/text().4", pos1 = "/body/DocFragment[2]/body/p[1]/text().9",
        page = "/body/DocFragment[2]/body/p[1]/text().4" } } }
plan = RangePlan.plan(book, chapters, 7, 20, { exists = exists })
expect(plan.files[1].prepended == 3, "three chapters before it")
write(range_path .. ".new", "v2")
state = RangeFiles.install(book, "q", plan.files[1], { path = range_path, pending = range_path .. ".new" },
    { is_open = function(path) return path == range_path end })
expect(state == "waiting" and read(range_path) == "v1" and RangeFiles.waiting(range_path), "waiting for the reader")
expect(#book.cached_ranges[1].uids == 5, "the record still describes the open file")

-- KOReader saved its settings and closes the file: in place, the positions moved by three.
-- The exact place progress sync keeps for a page of this file (a jump to the cloud's place)
-- moves too: its page is three chapters on; another file's stays.
book.exact_page = { book_id = "q", path = range_path, xpointer = "/body/DocFragment[3]/body/p[2]/text().0",
    position = { chapter_uid = 1012, chapter_offset = 40 } }
local saved
local store = { q = book }
expect(RangeFiles.release(range_path, function() return store end, function(books) saved = books end), "put in place")
expect(read(range_path) == "v2" and not RangeFiles.waiting(range_path), "the new file")
expect(saved and #saved.q.cached_ranges[1].uids == 14 and saved.q.cached_chapters["1007"] == range_path, "the record saved")
expect(sidecars[range_path].last_xpointer == "/body/DocFragment[6]/body/p[2]/text().0", "the page left")
expect(sidecars[range_path].annotations[1].pos0 == "/body/DocFragment[5]/body/p[1]/text().4"
    and sidecars[range_path].annotations[1].page == "/body/DocFragment[5]/body/p[1]/text().4", "a highlight")
expect(saved.q.exact_page.xpointer == "/body/DocFragment[6]/body/p[2]/text().0"
    and saved.q.exact_page.position.chapter_offset == 40, "the exact place kept for the page: " .. tostring(saved.q.exact_page.xpointer))
local elsewhere = { path = dir .. "/q - range-9.epub", xpointer = "/body/DocFragment[2]/body/p[1]/text().0" }
local other_book = { exact_page = elsewhere, cached_chapters = {} }
local eighth = dir .. "/q - range-8.epub"
write(eighth .. ".new", "r8")
RangeFiles.install(other_book, "q", plan.files[1], { path = eighth, pending = eighth .. ".new" }, {})
expect(other_book.exact_page.xpointer == "/body/DocFragment[2]/body/p[1]/text().0", "another file's page stays")
expect(not RangeFiles.release(range_path, function() return store end, function() end), "nothing more to do")

-- crengine's lone DocFragment (a one-chapter file) gets its number.
expect(RangeFiles.shift_pointer("/body/DocFragment/body/p[3]/text().2", 2) == "/body/DocFragment[3]/body/p[3]/text().2",
    "lone fragment")
expect(RangeFiles.shift_pointer("/body/DocFragment[12].0", 1) == "/body/DocFragment[13].0", "numbered fragment")

-- A file it replaces that the reader has open is deleted once it is closed.
local other = dir .. "/q - range-2.epub"
write(other, "r2")
local both = { cached_ranges = { { path = range_path, name = "range", uids = {} }, { path = other, name = "range-2", uids = {} } },
    cached_chapters = {} }
for index = 1, 5 do both.cached_ranges[1].uids[index] = tostring(1000 + index) end
for index = 8, 9 do both.cached_ranges[2].uids[#both.cached_ranges[2].uids + 1] = tostring(1000 + index) end
plan = RangePlan.plan(both, chapters, 6, 7, { exists = exists })
expect(#plan.files == 1 and #plan.files[1].absorbs == 2, "the two ranges join")
write(range_path .. ".new", "v3")
RangeFiles.install(both, "q", plan.files[1], { path = range_path, pending = range_path .. ".new" },
    { is_open = function(path) return path == other end })
expect(read(range_path) == "v3" and read(other) == "r2", "the open one is kept for now")
RangeFiles.release(other, function() return {} end, function() end)
expect(read(other) == nil, "deleted when the reader lets go of it")

-- Plans build on a waiting version: the record as it will be, in a copy.
RangeFiles._reset()
local reading = { book_id = "q", cached_chapters = {} }
RangePlan.apply(reading, RangePlan.plan(reading, chapters, 1, 3, { exists = exists }).files[1], range_path)
write(range_path .. ".new", "longer")
local longer = RangePlan.plan(reading, chapters, 1, 8, { exists = exists }).files[1]
RangeFiles.install(reading, "q", longer, { path = range_path, pending = range_path .. ".new" },
    { is_open = function() return true end })
local planned = RangeFiles.with_waiting(reading, "q")
expect(planned ~= reading and #planned.cached_ranges[1].uids == 8 and planned.cached_chapters["1008"] == range_path,
    "the waiting version counts for plans")
expect(#reading.cached_ranges[1].uids == 3 and reading.cached_chapters["1008"] == nil, "the record itself is unchanged")
expect(RangeFiles.with_waiting({ book_id = "other" }, "other").book_id == "other", "another book: as it is")

-- A waiting version of a file that another file replaces is dropped with it.
local second = dir .. "/q - range-2.epub"
write(second, "r2")
write(second .. ".new", "r2 longer")
RangeFiles.install(reading, "q", RangePlan.plan(reading, chapters, 20, 21, { exists = exists, separate = true }).files[1],
    { path = second, pending = second .. ".new" }, { is_open = function() return false end })
write(second .. ".new", "r2 longer")
RangeFiles.install(reading, "q", RangePlan.plan(reading, chapters, 20, 24, { exists = exists }).files[1],
    { path = second, pending = second .. ".new" }, { is_open = function(path) return path == second end })
expect(RangeFiles.waiting(second), "range-2 waits for the reader")
write(range_path .. ".new", "all")
local joined = RangePlan.plan(reading, chapters, 4, 19, { exists = exists, max_words = false }).files[1]
RangeFiles.install(reading, "q", joined, { path = range_path, pending = range_path .. ".new" },
    { is_open = function(path) return path == second end })
expect(not RangeFiles.waiting(second) and read(second .. ".new") == nil, "its waiting version is gone too")

os.execute("rm -rf '" .. dir .. "'")
print(("range_files_spec: %d checks"):format(checks))
