-- airead.lib.range_plan: a book's 章节版 files, each a run of consecutive chapters of its
-- catalogue. A new run joins the runs it overlaps, touches or nearly touches (one file for
-- them all); one far from every run is left for the caller to ask about. A file holds at most
-- max_words: a run that does not fit goes on in the next file, and an existing file is never
-- split.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local RangePlan = require("airead.lib.range_plan")

-- 200 chapters of 1000 words.
local chapters = {}
for index = 1, 200 do chapters[index] = { chapterUid = 1000 + index, title = "第" .. index .. "章", wordCount = 1000 } end
local function exists() return true end
local function file_of(plan, k) return plan.files[k or 1] end

-- No range yet: the run asked for, in a new file named "range".
local book = {}
local plan = RangePlan.plan(book, chapters, 10, 14, { exists = exists })
local file = file_of(plan)
expect(#plan.files == 1 and file.first == 10 and file.last == 14 and file.name == "range" and #file.absorbs == 0,
    "a first range")
expect(#file.chapters == 5 and file.chapters[1].index == 10 and file.chapters[1].chapter.chapterUid == 1010,
    "its chapters with their catalogue index")
expect(#plan.fetch == 5, "all fetched")
expect(RangePlan.plan(book, {}, 1, 3) == nil, "no catalogue, no plan")

-- Kept in the book record: every chapter points at the file, which knows its chapters.
expect(#RangePlan.apply(book, file, "/books/q/range.epub") == 0, "nothing replaced")
expect(book.cached_ranges[1].path == "/books/q/range.epub" and #book.cached_ranges[1].uids == 5, "the range kept")
expect(book.cached_chapters["1012"] == "/books/q/range.epub", "its chapters open the file")
expect(book.annotation_documents["/books/q/range.epub"].chapters[1].chapterUid == 1010, "the file's chapters, in order")
expect(RangePlan.find(book, chapters, "1013", exists).first == 10, "found by chapter")
expect(RangePlan.find(book, chapters, "1020", exists) == nil, "a chapter outside it")
expect(RangePlan.for_path(book, chapters, "/books/q/range.epub", exists).last == 14, "found by file")

-- The next run (touching, overlapping or a few chapters away): one file for both.
plan = RangePlan.plan(book, chapters, 15, 24, { exists = exists })
file = file_of(plan)
expect(file.first == 10 and file.last == 24 and file.name == "range" and #file.absorbs == 1, "appended to it")
expect(#plan.fetch == 10 and plan.fetch[1].index == 15, "only the new chapters fetched")
plan = RangePlan.plan(book, chapters, 30, 34, { exists = exists, gap_limit = 50 })
expect(file_of(plan).first == 10 and file_of(plan).last == 34 and plan.gap == 15, "the gap filled (15 chapters)")
plan = RangePlan.plan(book, chapters, 5, 12, { exists = exists })
expect(file_of(plan).first == 5 and file_of(plan).last == 14 and file_of(plan).prepended == 5,
    "before it: five chapters come first")
plan = RangePlan.plan(book, chapters, 11, 13, { exists = exists })
expect(#plan.files == 0 and #plan.fetch == 0, "inside it: nothing to do")

-- Far from it: the caller asks (merge, or a separate file).
plan = RangePlan.plan(book, chapters, 100, 104, { exists = exists, gap_limit = 50 })
expect(plan.far and plan.far.gap == 85 and plan.far.range.first == 10, "too far: asked about")
plan = RangePlan.plan(book, chapters, 100, 104, { exists = exists, gap_limit = 50, merge_far = true, max_words = false })
expect(not plan.far and file_of(plan).first == 10 and file_of(plan).last == 104 and #file_of(plan).absorbs == 1
    and file_of(plan).name == "range" and plan.gap == 85, "merged, the gap filled")
plan = RangePlan.plan(book, chapters, 100, 104, { exists = exists, gap_limit = 50, separate = true })
file = file_of(plan)
expect(not plan.far and file.first == 100 and file.last == 104 and file.name == "range-2" and #file.absorbs == 0,
    "or a separate file")
expect(#RangePlan.apply(book, file, "/books/q/range-2.epub") == 0, "nothing replaced")
expect(#book.cached_ranges == 2 and book.cached_chapters["1101"] == "/books/q/range-2.epub", "two ranges")

-- Merging two files into one: the other file is no longer needed.
plan = RangePlan.plan(book, chapters, 15, 99, { exists = exists, gap_limit = 100, max_words = false })
file = file_of(plan)
expect(#file.absorbs == 2 and file.first == 10 and file.last == 104, "the run joins both")
local paths = RangePlan.apply(book, file, "/books/q/range.epub")
expect(#paths == 1 and paths[1] == "/books/q/range-2.epub", "the second file is obsolete")
expect(#book.cached_ranges == 1 and book.cached_chapters["1101"] == "/books/q/range.epub", "one range again")
expect(book.annotation_documents["/books/q/range-2.epub"] == nil, "the old file forgotten")

-- A chapter file the range now covers is replaced too (not when it is the range's own file).
book.cached_chapters["1150"] = "/books/q/chapter-1150.epub"
plan = RangePlan.plan(book, chapters, 105, 150, { exists = exists, gap_limit = 50, max_words = false })
paths = RangePlan.apply(book, file_of(plan), "/books/q/range.epub")
expect(#paths == 1 and paths[1] == "/books/q/chapter-1150.epub", "a covered chapter file is obsolete")

-- A file holds at most max_words: the rest of a run starts the next file; an existing file is
-- never split, and the words of the chapters decide (a missing count is 4000 words).
book = {}
plan = RangePlan.plan(book, chapters, 1, 70, { exists = exists, max_words = 30000 })
expect(#plan.files == 3 and file_of(plan, 1).last == 30 and file_of(plan, 2).first == 31 and file_of(plan, 3).last == 70,
    "70 chapters: three files of up to 30")
expect(file_of(plan, 1).name == "range" and file_of(plan, 2).name == "range-2" and file_of(plan, 3).name == "range-3",
    "each its own name")
RangePlan.apply(book, file_of(plan, 1), "/q/range.epub")
RangePlan.apply(book, file_of(plan, 2), "/q/range-2.epub")
RangePlan.apply(book, file_of(plan, 3), "/q/range-3.epub")
plan = RangePlan.plan(book, chapters, 71, 75, { exists = exists, max_words = 30000 })
expect(#plan.files == 1 and file_of(plan).first == 61 and file_of(plan).last == 75 and file_of(plan).name == "range-3",
    "the last file grows while it fits")
plan = RangePlan.plan(book, chapters, 71, 95, { exists = exists, max_words = 30000 })
expect(#plan.files == 2 and file_of(plan, 1).last == 90 and file_of(plan, 2).first == 91 and file_of(plan, 2).name == "range-4",
    "then the next file")
local full = { cached_ranges = { { path = "/q/a.epub", uids = {} } } }
for index = 1, 30 do full.cached_ranges[1].uids[index] = tostring(1000 + index) end
plan = RangePlan.plan(full, chapters, 31, 31, { exists = exists, max_words = 30000 })
expect(#plan.files == 1 and file_of(plan).first == 31 and #file_of(plan).absorbs == 0 and file_of(plan).name == "range-2",
    "a full file stays as it is; the next chapter starts a new one")
local sized = {}
for index = 1, 10 do sized[index] = { chapterUid = index, wordCount = index == 2 and 9000 or nil } end
plan = RangePlan.plan({}, sized, 1, 4, { max_words = 12000 })
expect(file_of(plan, 1).last == 1 and file_of(plan, 2).first == 2 and file_of(plan, 2).last == 2
    and file_of(plan, 3).first == 3, "word counts decide, 4000 without one")

-- The next chapters after a range (the batch read ahead), none past the end of the book.
book = {}
RangePlan.apply(book, file_of(RangePlan.plan(book, chapters, 141, 150, { exists = exists })), "/q/range.epub")
local range = RangePlan.find(book, chapters, "1150", exists)
local ext = RangePlan.extension(book, chapters, range, 10, { exists = exists })
expect(file_of(ext).first == 141 and file_of(ext).last == 160 and #file_of(ext).chapters == 20,
    "the next ten, joined to the range")
expect(#ext.fetch == 10 and ext.fetch[1].index == 151, "only the new ones are fetched")
RangePlan.apply(book, file_of(RangePlan.plan(book, chapters, 155, 170, { exists = exists, separate = true })),
    "/q/range-2.epub")
ext = RangePlan.extension(book, chapters, range, 10, { exists = exists })
expect(#ext.files == 1 and file_of(ext).first == 141 and file_of(ext).last == 170 and #file_of(ext).absorbs == 2
    and #ext.fetch == 4, "the four chapters between, and the next range joined while it fits")
RangePlan.apply(book, file_of(RangePlan.plan(book, chapters, 151, 160, { exists = exists, separate = true })),
    "/q/range-3.epub")
expect(RangePlan.extension(book, chapters, RangePlan.find(book, chapters, "1150", exists), 10, { exists = exists }) == nil,
    "the next chapter is in another range: nothing to fetch (the reader opens it)")
book = {}
RangePlan.apply(book, file_of(RangePlan.plan(book, chapters, 195, 200, { exists = exists })), "/q/range.epub")
expect(RangePlan.extension(book, chapters, RangePlan.find(book, chapters, "1200", exists), 10, { exists = exists }) == nil,
    "nothing after the last chapter")

-- Joining the file open in the reader: the new file takes its place (the reader takes it up).
book = {}
RangePlan.apply(book, file_of(RangePlan.plan(book, chapters, 1, 10, { exists = exists })), "/q/range.epub")
RangePlan.apply(book, file_of(RangePlan.plan(book, chapters, 20, 25, { exists = exists, separate = true })), "/q/range-2.epub")
plan = RangePlan.plan(book, chapters, 11, 19, { exists = exists, prefer_path = "/q/range-2.epub" })
expect(file_of(plan).own.path == "/q/range-2.epub" and file_of(plan).name == "range-2"
    and file_of(plan).prepended == 19, "the open file's place, chapters 1..19 before it")
plan = RangePlan.plan(book, chapters, 11, 19, { exists = exists })
expect(file_of(plan).own.path == "/q/range.epub" and file_of(plan).prepended == 0, "else the first file's")

-- Files that are gone do not count.
local gone = { cached_ranges = { { path = "/gone.epub", uids = { "1001", "1002", "1003" } } }, cached_chapters = {} }
expect(RangePlan.find(gone, chapters, "1002", function() return false end) == nil, "a missing file is no range")

-- Chapters that are already rendered in the workspace are not fetched again.
book = {}
plan = RangePlan.plan(book, chapters, 1, 5, { exists = exists, rendered = function(_chapter, index) return index <= 3 end })
expect(#plan.fetch == 2 and plan.fetch[1].index == 4, "fetch only what is missing")

-- A record without its name gets it from the file name, the old ("<书名> - range-2.epub") and the
-- new ("<书名>【章节版】(2).epub") alike: a new file takes a name no file has.
local unnamed = { cached_ranges = {
    { path = "/b/庆余年 - range.epub", uids = { "1001" } },
    { path = "/b/庆余年【章节版】(2).epub", uids = { "1030" } },
    { path = "/b/庆余年【章节版】(3).epub", uids = { "1060" } },
}, cached_chapters = {} }
local named = {}
for _i, entry in ipairs(RangePlan.ranges(unnamed, chapters, exists)) do named[#named + 1] = entry.name end
expect(table.concat(named, ",") == "range,range-2,range-3", table.concat(named, ","))
plan = RangePlan.plan(unnamed, chapters, 150, 150, { exists = exists, separate = true })
expect(file_of(plan).name == "range-4", "the next name: " .. tostring(file_of(plan).name))

-- Without max_words, the default: 200 chapters of a web novel (5,000 字 each, 1,000,000 字,
-- about 2 MB of EPUB) chosen in 下载章节范围 make one file; twice that is more than one.
local novel = {}
for index = 1, 400 do novel[index] = { chapterUid = 5000 + index, wordCount = 5000 } end
plan = RangePlan.plan({}, novel, 1, 200, { exists = exists, gap_limit = RangePlan.MANUAL_GAP_LIMIT })
expect(#plan.files == 1 and file_of(plan).first == 1 and file_of(plan).last == 200,
    "200 chapters, one file (got " .. #plan.files .. ")")
plan = RangePlan.plan({}, novel, 1, 400, { exists = exists, gap_limit = RangePlan.MANUAL_GAP_LIMIT })
expect(#plan.files == 2, "400 chapters, two files (got " .. #plan.files .. ")")

print(("range_plan_spec: %d checks"):format(checks))
