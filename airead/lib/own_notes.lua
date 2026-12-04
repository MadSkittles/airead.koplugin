--[[--
Your notes made in the WeRead app, for the text (pure). The two gateway answers
(/book/bookmarklist: your underlines; /review/list/mine: your thoughts) are kept small (the
笔记 page and the reader share the copy, "my_notes:<book id>" in the account's database).
For a chapter they become the rows airead.lib.external_annotations locates, one per passage
(range, UTF-16 offsets into the chapter source, like other readers' underlines; a thought wins
over a plain underline on the same passage), leaving out the ones this file's own KOReader
highlights were uploaded as (KOReader draws those). The located records carry the "own" style.
]]

local Crypto = require("airead.lib.crypto")

local OwnNotes = {}

--- What is kept of /book/bookmarklist.
function OwnNotes.slim_marks(response)
    local out = { updated = {}, chapters = {} }
    for _i, mark in ipairs(type(response) == "table" and type(response.updated) == "table" and response.updated or {}) do
        out.updated[#out.updated + 1] = { chapterUid = mark.chapterUid, chapterIdx = mark.chapterIdx,
            markText = mark.markText, range = mark.range, bookmarkId = mark.bookmarkId }
    end
    for _i, chapter in ipairs(type(response) == "table" and type(response.chapters) == "table" and response.chapters or {}) do
        out.chapters[#out.chapters + 1] = { chapterUid = chapter.chapterUid, chapterIdx = chapter.chapterIdx,
            title = chapter.title }
    end
    return out
end

--- What is kept of /review/list/mine: thoughts on a passage (a whole-book review has none).
function OwnNotes.slim_reviews(response)
    local out = { reviews = {} }
    for _i, entry in ipairs(type(response) == "table" and type(response.reviews) == "table" and response.reviews or {}) do
        local review = type(entry) == "table" and (entry.review or entry) or {}
        if review.abstract and review.chapterUid then
            out.reviews[#out.reviews + 1] = { review = { reviewId = review.reviewId, content = review.content,
                abstract = review.abstract, chapterUid = review.chapterUid, range = review.range,
                isPrivate = review.isPrivate, chapterName = review.chapterName } }
        end
    end
    return out
end

local function range_start(range)
    return tonumber(tostring(range or ""):match("^(%d+)")) or 0
end

--- The rows of chapter `uid` for the matcher: { range, markText, own = { kind = "mark" |
--- "review", reviews = { { id, content, abstract } } } }, in passage order. skip: ids
--- (bookmarkId / reviewId) of the notes uploaded from this file's KOReader highlights.
function OwnNotes.rows_for_chapter(kept, uid, skip)
    skip = skip or {}
    uid = tostring(uid)
    local by_range, order = {}, {}
    local function row_at(range, text)
        local row = by_range[range]
        if not row then
            row = { range = range, markText = text, own = { kind = "mark", reviews = {} } }
            by_range[range] = row
            order[#order + 1] = row
        elseif (row.markText or "") == "" then
            row.markText = text
        end
        return row
    end
    local marks = type(kept) == "table" and type(kept.marks) == "table" and kept.marks.updated or {}
    for _i, mark in ipairs(type(marks) == "table" and marks or {}) do
        if tostring(mark.chapterUid) == uid and mark.range and (mark.markText or "") ~= ""
            and not skip[tostring(mark.bookmarkId)] then
            row_at(tostring(mark.range), mark.markText)
        end
    end
    local reviews = type(kept) == "table" and type(kept.reviews) == "table" and kept.reviews.reviews or {}
    for _i, entry in ipairs(type(reviews) == "table" and reviews or {}) do
        local review = type(entry) == "table" and (entry.review or entry) or {}
        if tostring(review.chapterUid) == uid and review.range and (review.abstract or "") ~= ""
            and not skip[tostring(review.reviewId)] then
            local row = row_at(tostring(review.range), review.abstract)
            row.own.kind = "review"
            row.own.reviews[#row.own.reviews + 1] = { id = review.reviewId, content = review.content,
                abstract = review.abstract }
        end
    end
    table.sort(order, function(a, b)
        local left, right = range_start(a.range), range_start(b.range)
        if left ~= right then return left < right end
        return a.range < b.range
    end)
    return order
end

--- Changes whenever what would be drawn changes (passages, kinds, thoughts).
function OwnNotes.revision(rows)
    local parts = {}
    for _i, row in ipairs(rows or {}) do
        parts[#parts + 1] = row.range .. "|" .. row.own.kind
        for _j, review in ipairs(row.own.reviews) do
            parts[#parts + 1] = tostring(review.id) .. ":" .. tostring(review.content or "")
        end
    end
    return tostring(#parts) .. "-" .. tostring(Crypto.fnv1a32(table.concat(parts, "\n")))
end

--- Stable key of a local KOReader highlight or page bookmark (KOReader keeps datetime and the
--- position for its lifetime): the key its upload is kept under (remote_bookmark / remote_review).
function OwnNotes.local_id(item)
    return tostring(item and item.datetime or "") .. "|" .. tostring(item and (item.pos0 or item.page) or "")
end

--- A chapter's records of the other readers and yours together, in passage order (the overlay
--- keeps them in document order).
function OwnNotes.merge_by_range(others, own)
    local all = {}
    for _i, record in ipairs(others or {}) do all[#all + 1] = { record = record, at = #all } end
    for _i, record in ipairs(own or {}) do all[#all + 1] = { record = record, at = #all } end
    table.sort(all, function(a, b)
        local left, right = range_start(a.record.range), range_start(b.record.range)
        if left ~= right then return left < right end
        return a.at < b.at
    end)
    local out = {}
    for index, entry in ipairs(all) do out[index] = entry.record end
    return out
end

--- The located records (airead.lib.external_annotations, by range) in the "own" style:
--- own_review with its thoughts, else own_mark.
function OwnNotes.records(rows, located)
    local by_range = {}
    for _i, row in ipairs(rows or {}) do by_range[row.range] = row end
    local out = {}
    for _i, record in ipairs(located or {}) do
        local row = by_range[tostring(record.range)]
        if row then
            out[#out + 1] = { id = "own:" .. tostring(record.chapter_uid) .. ":" .. tostring(record.range),
                pos0 = record.pos0, pos1 = record.pos1, text = record.text, range = record.range,
                book_id = record.book_id, chapter_uid = record.chapter_uid, partial = record.partial,
                style = row.own.kind == "review" and "own_review" or "own_mark",
                own = { reviews = row.own.reviews } }
        end
    end
    return out
end

return OwnNotes
