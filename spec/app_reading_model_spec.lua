package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end
local Reading = require("airead.lib.app.reading_model")

-- Book-level progress: a full-book EPUB uses its pages; a single chapter file maps its
-- pages into the chapter's share of the book.
expect(Reading.book_percent({ page = 50, page_count = 200, full_book = true }) == 25, "full book percent")
expect(Reading.book_percent({ page = 1, page_count = 10, chapter_index = 3, chapter_count = 4 }) == 50,
    "chapter 3 of 4, first page = 50%")
expect(Reading.book_percent({ page = 10, page_count = 10, chapter_index = 4, chapter_count = 4 }) == 100,
    "last page of last chapter = 100%")
expect(Reading.book_percent({ page = 5, page_count = 10 }) == 50, "no chapter info falls back to pages")
-- A 章节版 file with chapters 51..60 of 100: its pages spread over those ten chapters.
expect(Reading.book_percent({ page = 1, page_count = 101, chapter_count = 100, range_first = 51, range_count = 10 }) == 50,
    "range start")
expect(math.abs(Reading.book_percent({ page = 51, page_count = 101, chapter_count = 100, range_first = 51, range_count = 10 }) - 55) < 1e-9,
    "range middle")
expect(Reading.book_percent({ page = 101, page_count = 101, chapter_count = 100, range_first = 51, range_count = 10 }) == 60,
    "range end")
expect(Reading.book_percent({}) == 0, "empty context")

expect(Reading.percent_text(71.9) == "71%" and Reading.percent_text(nil) == "0%", "percent text floors")

-- Remaining time estimate: pages left × seconds per page, in whole minutes (at least 1).
expect(Reading.eta_minutes(46, 30) == 23, "46 pages × 30 s = 23 min")
expect(Reading.eta_minutes(1, 10) == 1, "under a minute rounds up to 1")
expect(Reading.eta_minutes(10, nil) == nil and Reading.eta_minutes(0, 30) == nil, "unknown speed or nothing left")
-- A book with no reading time yet (KOReader's average of 0/0) or pages it cannot count: unknown,
-- not "约 nan 分钟后读完".
local nan = 0 / 0
expect(Reading.eta_minutes(46, nan) == nil and Reading.eta_minutes(nan, 30) == nil, "NaN: unknown")
expect(Reading.eta_minutes(math.huge, 30) == nil and Reading.eta_minutes(46, math.huge) == nil, "infinite: unknown")

-- Auto page turn interval steps by 5 s within 5..300.
expect(Reading.next_interval(30, 1) == 35 and Reading.next_interval(30, -1) == 25, "interval steps")
expect(Reading.next_interval(5, -1) == 5 and Reading.next_interval(300, 1) == 300, "interval bounds")
expect(Reading.next_interval(nil, 1) == 35, "default interval is 30 s")

-- Generic stepper with bounds.
expect(Reading.step(22, 1, 12, 40) == 23 and Reading.step(40, 1, 12, 40) == 40 and Reading.step(12, -1, 12, 40) == 12,
    "bounded step")
print(("app_reading_model_spec: %d checks"):format(checks))
