-- airead.lib.own_notes: your notes made in the WeRead app (/book/bookmarklist,
-- /review/list/mine), kept small, then per chapter the rows the matcher takes (one per range:
-- a thought wins over a plain underline there), without the ones this file's own KOReader
-- highlights were uploaded as; a revision that changes with them; and the matched records
-- drawn in the "own" style.
package.path = "./?.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local OwnNotes = require("airead.lib.own_notes")

-- What is kept of the two answers.
local marks = OwnNotes.slim_marks({
    updated = {
        { chapterUid = 2, chapterIdx = 2, markText = "山谷里的风", range = "100-105", bookmarkId = "b1", type = 1, colorStyle = 2 },
        { chapterUid = 2, chapterIdx = 2, markText = "远处的回声", range = "200-205", bookmarkId = "b2" },
        { chapterUid = 3, chapterIdx = 3, markText = "海边", range = "10-12", bookmarkId = "b3" },
        { chapterUid = 2, chapterIdx = 2, range = "300-305", bookmarkId = "b4" }, -- a page bookmark: no text
    },
    chapters = { { chapterUid = 2, chapterIdx = 2, title = "第二章", wordCount = 9 } },
})
expect(#marks.updated == 4 and marks.updated[1].type == nil and marks.chapters[1].wordCount == nil,
    "marks kept small")
local reviews = OwnNotes.slim_reviews({
    reviews = {
        { review = { reviewId = "r1", content = "写得真好", abstract = "远处的回声", chapterUid = 2,
            range = "200-205", isPrivate = 1, chapterName = "第二章", createTime = 1 } },
        { review = { reviewId = "r2", content = "整本书的书评" } }, -- the whole book: no passage
        { reviewId = "r3", content = "另一个想法", abstract = "海边", chapterUid = 3, range = "10-12" },
    },
})
expect(#reviews.reviews == 2 and reviews.reviews[1].review.createTime == nil, "reviews of passages only")
local kept = { marks = marks, reviews = reviews }

-- Chapter 2: two passages (a thought on the second), the bookmark without text left out.
local rows = OwnNotes.rows_for_chapter(kept, "2")
expect(#rows == 2, "two passages in chapter 2, got " .. #rows)
expect(rows[1].range == "100-105" and rows[1].markText == "山谷里的风" and rows[1].own.kind == "mark",
    "a plain underline")
expect(rows[2].range == "200-205" and rows[2].own.kind == "review" and rows[2].own.reviews[1].content == "写得真好",
    "the thought wins at its range")
expect(#OwnNotes.rows_for_chapter(kept, "3") == 1 and #OwnNotes.rows_for_chapter(kept, "9") == 0, "per chapter")

-- Uploaded from this file's KOReader highlights: not drawn again (they are drawn by KOReader).
local skipped = OwnNotes.rows_for_chapter(kept, "2", { b1 = true, r1 = true })
expect(#skipped == 1 and skipped[1].range == "200-205" and skipped[1].own.kind == "mark",
    "the uploaded underline goes; the passage stays a plain underline without the uploaded thought")
expect(#OwnNotes.rows_for_chapter(kept, "2", { b1 = true, b2 = true, r1 = true }) == 0, "all uploaded: nothing")

-- The revision follows what is drawn.
local revision = OwnNotes.revision(rows)
expect(revision == OwnNotes.revision(OwnNotes.rows_for_chapter(kept, "2")), "the same rows, the same revision")
expect(revision ~= OwnNotes.revision(skipped), "other rows, another revision")
local edited = OwnNotes.slim_reviews({ reviews = { { review = { reviewId = "r1", content = "改过了", abstract = "远处的回声",
    chapterUid = 2, range = "200-205" } } } })
expect(OwnNotes.revision(OwnNotes.rows_for_chapter({ marks = marks, reviews = edited }, "2")) ~= revision,
    "an edited thought changes the revision")

-- Matched records (by range) become the "own" style, the thoughts with them.
local located = {
    { id = "x:2:200-205", pos0 = "p2", pos1 = "q2", range = "200-205", text = "远处的回声", chapter_uid = "2" },
    { id = "x:2:100-105", pos0 = "p1", pos1 = "q1", range = "100-105", text = "山谷里的风", chapter_uid = "2" },
}
local records = OwnNotes.records(rows, located)
expect(#records == 2, "both located")
expect(records[1].style == "own_review" and records[1].own.reviews[1].content == "写得真好", "the thought's record")
expect(records[2].style == "own_mark" and records[2].id == "own:2:100-105", "the underline's record, its own id")
expect(#OwnNotes.records(rows, { located[1], { range = "999-1" } }) == 1, "an unknown range is left out")

print(("own_notes_spec: %d checks"):format(checks))
