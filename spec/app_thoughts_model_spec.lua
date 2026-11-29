package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end
local Thoughts = require("airead.lib.app.thoughts_model")

-- Avatar initials and dates as shown in the closed-source lists.
expect(Thoughts.initial("TOM WOO") == "T" and Thoughts.initial("tom") == "T", "latin initial is upper case")
expect(Thoughts.initial("防草Artemis") == "防" and Thoughts.initial("") == "?" and Thoughts.initial(nil) == "?",
    "CJK / empty initial")
expect(Thoughts.date(1623110400) == os.date("%Y/%m/%d", 1623110400) and Thoughts.date(nil) == "", "date format")

-- One thought (real /book/readreviews pageReview shape: counts on the outer object).
local function page_review(id, name, content, created, likes, comments)
    return { reviewId = id, likesCount = likes, commentsCount = comments,
        review = { reviewId = id, author = { name = name }, content = content, createTime = created,
            abstract = "原文片段", range = "10-20" } }
end
local item = Thoughts.item(page_review("r1", "TOM WOO", "第一行\n第二行", 1623110400, 31, 4))
expect(item.review_id == "r1" and item.author == "TOM WOO" and item.initial == "T", "author fields")
expect(item.preview == "第一行 第二行" and item.content == "第一行\n第二行", "content preview is one line")
expect(item.likes == 31 and item.comments == 4 and item.date == Thoughts.date(1623110400), "counts and date")
local with_chapter = Thoughts.item({ review = { chapterUid = 7, author = { name = "a" }, content = "c" } })
expect(with_chapter.chapter_uid == 7, "chapter uid for 定位原文")
expect(Thoughts.detail({ review = { chapterUid = 9 } }).chapter_uid == 9, "detail chapter uid")
local legacy = Thoughts.item({ review = { author = { nick = "旧" }, content = "x", likesCount = 2, commentsCount = 1 } })
expect(legacy.author == "旧" and legacy.likes == 2 and legacy.comments == 1, "counts inside review (mock shape)")

-- Chapter cards: ranges with thoughts, in reading order, with their counts and passage.
local underlines = { underlines = {
    { range = "584-652", count = 0, type = 0 },
    { range = "90-120", count = 3, type = 0 },
    { range = "700-720", count = 1, type = 0 },
} }
local reviews = { reviews = {
    { range = "584-652", totalCount = 24, hasMore = 1, maxIdx = 20,
        pageReviews = { page_review("a", "甲", "想法 A", 1, 1, 0), page_review("b", "乙", "想法 B", 2, 0, 0) } },
    { range = "90-120", totalCount = 2, hasMore = 0, pageReviews = { page_review("c", "丙", "想法 C", 3, 0, 0) } },
    { range = "700-720", totalCount = 0, pageReviews = {} },
} }
local cards = Thoughts.chapter_cards(underlines, reviews)
expect(#cards == 2, "ranges without thoughts are skipped, got " .. #cards)
expect(cards[1].range == "90-120" and cards[2].range == "584-652", "cards in reading order")
expect(cards[2].count == 24 and cards[2].has_more and #cards[2].items == 2 and cards[2].passage == "原文片段",
    "card counts, items and passage")
expect(Thoughts.ranges(underlines)[1] == "584-652" and #Thoughts.ranges(underlines) == 3, "ranges to query")
expect(#Thoughts.chapter_cards(nil, nil) == 0, "no data")

-- Popular highlights (/book/bestbookmarks): most people first, chapter titles resolved.
local hot = Thoughts.hot({ totalCount = 140, chapters = { { chapterUid = 4, title = "第一篇 自卑与超越" } },
    items = {
        { chapterUid = 9, range = "1-2", markText = "少", totalCount = 5 },
        { chapterUid = 4, range = "992-1020", markText = "多", totalCount = 408 },
    } })
expect(hot.total == 140 and #hot.items == 2 and hot.items[1].text == "多" and hot.items[1].people == 408,
    "hot highlights sorted by people")
expect(hot.items[1].chapter_title == "第一篇 自卑与超越" and hot.items[2].chapter_title == "", "chapter titles")
expect(Thoughts.hot(nil).total == 0, "no hot data")

-- Thought detail with comments (/web/review/single).
local detail = Thoughts.detail({ commentsCount = 2, likesCount = 22,
    review = { reviewId = "r9", author = { name = "作者" }, content = "全文", abstract = "原文", createTime = 1623110400,
        book = { title = "书名", bookId = "b9", cover = "https://example.invalid/c.jpg", author = "某人" } },
    comments = { { commentId = "c1", author = { name = "徐" }, content = "评论一", createTime = 1623110400 },
        { commentId = "c2", author = { nick = "乔治" }, content = "评论二", createTime = 1623110400 } } })
expect(detail.author == "作者" and detail.content == "全文" and detail.passage == "原文" and detail.book_title == "书名",
    "detail fields")
expect(detail.likes == 22 and detail.comments_count == 2 and #detail.comments == 2, "detail counts")
expect(detail.book_id == "b9" and detail.book_cover == "https://example.invalid/c.jpg" and detail.book_author == "某人",
    "detail book cover and author")
expect(detail.comments[2].author == "乔治" and detail.comments[2].initial == "乔", "comment authors")
expect(Thoughts.detail(nil).content == "" and #Thoughts.detail(nil).comments == 0, "empty detail")
print(("app_thoughts_model_spec: %d checks"):format(checks))
