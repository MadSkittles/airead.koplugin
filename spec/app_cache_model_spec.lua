-- 清理缓存 page: sizes per category (图片 / 公众号 / 30天未读书籍 / 全部书籍) and what each
-- 清理 removes. Books with notes not synced yet are never offered for clearing.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end
local Cache = require("airead.lib.app.cache_model")

local DAY = 86400
local now = 100 * DAY
local entries = {
    { book_id = "1", size = 1000, last_read = now - 40 * DAY },          -- stale
    { book_id = "2", size = 2000, last_read = now - 2 * DAY },           -- recent
    { book_id = "3", size = 4000 },                                      -- read time unknown
    { book_id = "MP_WXS_1", size = 500, is_mp = true, last_read = now - 90 * DAY },
    { book_id = "4", size = 8000, last_read = now - 60 * DAY },          -- stale, unsynced notes
}
local categories = Cache.categories(entries, 300, now, { ["4"] = true })
local keys, by_key = {}, {}
for index, category in ipairs(categories) do
    keys[index] = category.key
    by_key[category.key] = category
end
expect(table.concat(keys, ",") == "images,mp,stale,books", "category order")
expect(by_key.images.size == 300, "cover images")
expect(by_key.mp.size == 500 and table.concat(by_key.mp.ids, ",") == "MP_WXS_1", "public accounts")
expect(by_key.stale.size == 1000 and table.concat(by_key.stale.ids, ",") == "1",
    "unread for 30 days (unknown read time and unsynced notes excluded)")
table.sort(by_key.books.ids)
expect(by_key.books.size == 7000 and table.concat(by_key.books.ids, ",") == "1,2,3", "all books except unsynced")
expect(by_key.books.skipped == 1 and by_key.stale.skipped == 1, "skipped books counted")

-- 选择书籍: each downloaded book (public accounts have their row), the largest first; a book
-- with something unsynced is listed but cannot be chosen.
local rows = Cache.book_rows(entries, { ["1"] = "雪国", ["2"] = "边城" }, { ["4"] = true })
local order = {}
for index, row in ipairs(rows) do order[index] = row.book_id end
expect(table.concat(order, ",") == "4,3,2,1", "largest first, no public account: " .. table.concat(order, ","))
expect(rows[4].title == "雪国" and rows[3].title == "边城" and rows[2].title == "3", "titles (the id without one)")
expect(rows[1].protected and not rows[2].protected, "unsynced: listed, protected")
expect(rows[4].last_read == now - 40 * DAY and rows[2].last_read == nil, "last read kept")
local total = Cache.selection(rows, { ["1"] = true, ["3"] = true, ["4"] = true, ["gone"] = true })
expect(total.count == 2 and total.size == 5000 and #total.ids == 2, "the chosen books that can be cleared")
expect(Cache.selection(rows, {}).count == 0, "none chosen")

-- Sizes as the reference page shows them.
expect(Cache.size_text(0) == "0.00M" and Cache.size_text(nil) == "0.00M", "empty")
expect(Cache.size_text(279971) == "273.41K", "kilobytes")
expect(Cache.size_text(1090519) == "1.04M", "megabytes")
print(("app_cache_model_spec: %d checks"):format(checks))
