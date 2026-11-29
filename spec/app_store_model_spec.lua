package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end
local Store = require("airead.lib.app.store_model")

local recent = Store.recent({
    { bookId = "1", readUpdateTime = 10 }, { bookId = "MP_WXS_1", readUpdateTime = 99 },
    { bookId = "2", readUpdateTime = 30 }, { bookId = "3", readUpdateTime = 20 }, { title = "no id" },
}, 2)
expect(#recent == 2 and recent[1].bookId == "2" and recent[2].bookId == "3", "recent order/limit")
expect(#Store.recent(nil, 5) == 0, "recent(nil)")

expect(Store.next_offset(0, 6, 6) == 6, "advance by count")
expect(Store.next_offset(12, 6, 3) == 0, "short batch wraps to 0")
expect(Store.next_offset(nil, 6, 6) == 6, "nil offset is 0")

local list = Store.recommendations({ books = {
    { bookId = "a", title = "T", author = "W", cover = "c", intro = "i", reason = "r" },
    { bookInfo = { bookId = "b", title = "U" } },
    { title = "missing id" },
} })
expect(#list == 2 and list[1].bookId == "a" and list[1].reason == "r", "flat recommendation")
expect(list[2].bookId == "b" and list[2].title == "U" and list[2].author == "", "nested bookInfo")
expect(#Store.recommendations(nil) == 0, "recommendations(nil)")

-- /web/categories: rankings (type 28), plain categories, and novel groups with sublists.
local tree = Store.parse_categories({ data = {
    { type = 28, categories = {
        { CategoryId = "rising", title = "飙升·出版", totalCount = 50 },
        { CategoryId = "hot_search", title = "热搜榜" },
    } },
    { categories = { { CategoryId = "100000", title = "精品小说", totalCount = 1200 }, { title = "no id" } } },
    { type = 0, CategoryId = "1900000", title = "男生小说", sublist = {
        { CategoryId = "1900001", title = "东方玄幻", totalCount = 30 },
    } },
} })
expect(#tree.rankings == 2 and tree.rankings[1].id == "rising" and tree.rankings[1].title == "飙升·出版"
    and tree.rankings[1].total == 50, "rankings parsed")
expect(#tree.categories == 2 and tree.categories[1].id == "100000" and tree.categories[1].total == 1200,
    "plain categories parsed (entries without id skipped)")
local novels = tree.categories[2]
expect(novels.id == "1900000" and novels.title == "男生小说" and #novels.sub == 1
    and novels.sub[1].id == "1900001", "novel group keeps its sublist")
expect(#Store.parse_categories(nil).rankings == 0, "parse_categories(nil)")

-- /web/bookListInCategory: normalized items, rating text and paging cursor.
local page = Store.category_books({ hasMore = 1, books = {
    { searchIdx = 2, readingCount = 10, bookInfo = { bookId = "b", title = "B", author = "Y", newRating = 932 } },
    { searchIdx = 1, bookInfo = { bookId = "a", title = "A", author = "X", newRating = 861, cover = "c" } },
    { searchIdx = 3, bookInfo = { title = "no id" } },
} })
expect(#page.items == 2 and page.items[1].bookId == "a" and page.items[2].bookId == "b", "sorted by searchIdx")
expect(page.items[1].rating == "86.1%" and page.items[2].rating == "93.2%" and page.items[1].cover == "c",
    "rating text from per-mille newRating")
expect(page.has_more == true and page.last_index == 3, "paging cursor is the last searchIdx")
expect(Store.rating_text(nil) == nil and Store.rating_text(0) == nil and Store.rating_text(1000) == "100%",
    "rating text edge cases")

-- 书城搜索 (/store/search): books of every result group, the rating on the entry, the
-- searchIdx cursor and hasMore for the next page.
local found = Store.search_books({ hasMore = 1, results = {
    { title = "电子书", books = {
        { searchIdx = 1, newRating = 934, readingCount = 7, bookInfo = { bookId = "lx", title = "鲁迅全集", author = "鲁迅" } },
        { searchIdx = 2, bookInfo = { bookId = "nh", title = "呐喊", author = "鲁迅", newRating = 901 } },
    } },
    { title = "更多", books = { { searchIdx = 3, bookInfo = { title = "no id" } } } },
} })
expect(#found.items == 2 and found.items[1].bookId == "lx" and found.items[2].bookId == "nh", "search results")
expect(found.items[1].rating == "93.4%" and found.items[2].rating == "90.1%", "rating on the entry or the book")
expect(found.has_more and found.last_index == 3, "search paging cursor")
local plain = Store.search_books({ results = { { books = { { bookInfo = { bookId = "x", title = "X" } } } } } })
expect(#plain.items == 1 and plain.has_more == false and plain.last_index == 1, "no searchIdx: position counts")
expect(#Store.search_books(nil).items == 0, "no result")

-- Real shape (verified 2026-11-28): every book of a page has the same searchIdx (maxIdx + 1)
-- and maxIdx is the number of results to skip, so the next page starts after all loaded ones.
local function real_page(first_id, count, search_idx)
    local books = {}
    for index = 1, count do
        books[index] = { searchIdx = search_idx, bookInfo = { bookId = tostring(first_id + index), title = "T" } }
    end
    return { hasMore = 1, results = { { scope = 10, books = books } } }
end
local page1 = Store.search_books(real_page(100, 20, 1), 0)
expect(#page1.items == 20 and page1.last_index == 20, "page 1: next maxIdx is 20, got " .. page1.last_index)
local page2 = Store.search_books(real_page(200, 20, 21), 20)
expect(page2.last_index == 40, "page 2: next maxIdx is 40, got " .. page2.last_index)

-- 分类内搜索: the gateway search takes the category id (verified: 鲁迅 in 计算机 finds nothing,
-- 算法 in 计算机 only 计算机 books, sub-categories work too). Web novels (男生/女生小说) are in
-- the web-novel scope; rankings, 讲书 and 有声 have no search box.
local literature = Store.category_search("300000")
expect(literature and literature.categoryId == "300000" and literature.scope == 10, "e-book category")
expect(Store.category_search("300001").scope == 10, "sub-category")
expect(Store.category_search("1900001").scope == 16 and Store.category_search("2000000").scope == 16,
    "web-novel categories")
expect(Store.category_search("rising") == nil and Store.category_search("6100") == nil
    and Store.category_search(nil) == nil, "no search in rankings, 讲书 / 有声")
print(("app_store_model_spec: %d checks"):format(checks))
