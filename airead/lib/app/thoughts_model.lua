--[[--
Pure helpers for the friend-thought pages (本章书友想法, 书友想法 list, 想法详情, 热门划线):
normalize /book/underlines + /book/readreviews, /book/bestbookmarks and /web/review/single
responses (shapes verified on real data 2026-11-27) into display records.
]]

local ThoughtsModel = {}

local function author_name(author)
    if type(author) ~= "table" then return type(author) == "string" and author or "" end
    local name = author.name or author.nick or author.userName
    return type(name) == "string" and name or ""
end

--- First character of a name for the square avatar ("TOM WOO" -> "T", "防草" -> "防").
function ThoughtsModel.initial(name)
    if type(name) ~= "string" or name == "" then return "?" end
    local first = name:match("^[%z\1-\127\194-\244][\128-\191]*")
    return first and first:upper() or "?"
end

function ThoughtsModel.date(timestamp)
    timestamp = tonumber(timestamp)
    if not timestamp or timestamp <= 0 then return "" end
    if timestamp > 100000000000 then timestamp = math.floor(timestamp / 1000) end
    return os.date("%Y/%m/%d", timestamp)
end

local function one_line(text)
    return (tostring(text or ""):gsub("%s*\n%s*", " "):gsub("^%s+", ""):gsub("%s+$", ""))
end

--- One thought from a /book/readreviews pageReview (counts live on the pageReview).
function ThoughtsModel.item(page_review)
    page_review = type(page_review) == "table" and page_review or {}
    local review = type(page_review.review) == "table" and page_review.review or {}
    local author = author_name(review.author)
    local content = type(review.content) == "string" and review.content or ""
    return {
        review_id = review.reviewId or page_review.reviewId,
        author = author,
        initial = ThoughtsModel.initial(author),
        content = content,
        preview = one_line(content),
        date = ThoughtsModel.date(review.createTime),
        likes = tonumber(page_review.likesCount or review.likesCount) or 0,
        comments = tonumber(page_review.commentsCount or review.commentsCount) or 0,
        passage = review.abstract or review.contextAbstract,
        chapter_uid = tonumber(review.chapterUid),
        range = review.range,
    }
end

local function range_start(range)
    return tonumber(tostring(range or ""):match("^(%d+)")) or math.huge
end

--- Ranges of a chapter's underline heat map (to query /book/readreviews).
function ThoughtsModel.ranges(underlines_data)
    local ranges = {}
    for _i, mark in ipairs(type(underlines_data) == "table" and underlines_data.underlines or {}) do
        if type(mark) == "table" and type(mark.range) == "string" and mark.range ~= "" then
            ranges[#ranges + 1] = mark.range
        end
    end
    return ranges
end

--- Cards of 本章书友想法: ranges with at least one thought, in reading order.
-- { range, count, has_more, max_idx, passage, items = { item, ... } }
function ThoughtsModel.chapter_cards(underlines_data, reviews_data)
    local by_range = {}
    for _i, entry in ipairs(type(reviews_data) == "table" and reviews_data.reviews or {}) do
        if type(entry) == "table" and entry.range then by_range[entry.range] = entry end
    end
    local cards = {}
    for _i, range in ipairs(ThoughtsModel.ranges(underlines_data)) do
        local entry = by_range[range]
        local page_reviews = entry and type(entry.pageReviews) == "table" and entry.pageReviews or {}
        local count = entry and tonumber(entry.totalCount) or #page_reviews
        if count > 0 and #page_reviews > 0 then
            local items = {}
            for _j, page_review in ipairs(page_reviews) do items[#items + 1] = ThoughtsModel.item(page_review) end
            cards[#cards + 1] = {
                range = range,
                count = count,
                has_more = entry.hasMore == true or tonumber(entry.hasMore) == 1,
                max_idx = tonumber(entry.maxIdx) or 0,
                passage = items[1].passage or "",
                items = items,
            }
        end
    end
    table.sort(cards, function(a, b) return range_start(a.range) < range_start(b.range) end)
    return cards
end

--- 热门划线: { total, items = { { chapter_uid, chapter_title, range, text, people } } }, most people first.
function ThoughtsModel.hot(best_data)
    best_data = type(best_data) == "table" and best_data or {}
    local titles = {}
    for _i, chapter in ipairs(type(best_data.chapters) == "table" and best_data.chapters or {}) do
        if type(chapter) == "table" and chapter.chapterUid then titles[chapter.chapterUid] = chapter.title end
    end
    local items = {}
    for _i, mark in ipairs(type(best_data.items) == "table" and best_data.items or {}) do
        if type(mark) == "table" and type(mark.markText) == "string" then
            items[#items + 1] = {
                chapter_uid = mark.chapterUid,
                chapter_title = titles[mark.chapterUid] or "",
                range = mark.range,
                text = one_line(mark.markText),
                people = tonumber(mark.totalCount) or 0,
            }
        end
    end
    table.sort(items, function(a, b) return a.people > b.people end)
    return { total = tonumber(best_data.totalCount) or #items, items = items }
end

--- 想法详情 from /web/review/single: the thought, its counts and the first comments.
function ThoughtsModel.detail(single)
    single = type(single) == "table" and single or {}
    local review = type(single.review) == "table" and single.review or {}
    local author = author_name(review.author)
    local comments = {}
    for _i, comment in ipairs(type(single.comments) == "table" and single.comments or {}) do
        if type(comment) == "table" then
            local name = author_name(comment.author)
            comments[#comments + 1] = {
                author = name,
                initial = ThoughtsModel.initial(name),
                content = type(comment.content) == "string" and comment.content or "",
                date = ThoughtsModel.date(comment.createTime),
                likes = tonumber(comment.likesCount),
            }
        end
    end
    return {
        review_id = review.reviewId,
        author = author,
        initial = ThoughtsModel.initial(author),
        content = type(review.content) == "string" and review.content or "",
        passage = review.abstract or review.contextAbstract or "",
        chapter_uid = tonumber(review.chapterUid),
        range = review.range,
        book_title = type(review.book) == "table" and review.book.title or "",
        book_id = type(review.book) == "table" and review.book.bookId or nil,
        book_cover = type(review.book) == "table" and review.book.cover or nil,
        book_author = type(review.book) == "table" and review.book.author or nil,
        date = ThoughtsModel.date(review.createTime),
        likes = tonumber(single.likesCount) or 0,
        liked = tonumber(review.isLike) == 1 or review.isLike == true,
        comments_count = tonumber(single.commentsCount) or #comments,
        comments = comments,
    }
end

return ThoughtsModel
