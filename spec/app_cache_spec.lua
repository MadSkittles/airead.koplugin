-- 清理缓存 (plugin side): sizes of the downloaded books' folders, the last read time from the
-- shelf and KOReader's history, unsynced books protected, and 清理 per category.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

-- Fake folders: /books/<id>/ with files of the given sizes.
local tree = {
    ["/books/1"] = { ["book.epub"] = 1000, sub = { ["img.png"] = 24 } },
    ["/books/2"] = { ["book.epub"] = 2000 },
    ["/books/3"] = { ["book.epub"] = 700 },
    ["/books/MP_WXS_1"] = { ["a.html"] = 500 },
    ["/books/empty"] = {},
}
local function node(path)
    for root, content in pairs(tree) do
        if path == root then return content end
        if path:sub(1, #root + 1) == root .. "/" then
            local current = content
            for part in path:sub(#root + 2):gmatch("[^/]+") do
                if type(current) ~= "table" then return nil end
                current = current[part]
            end
            return current
        end
    end
end
package.preload["libs/libkoreader-lfs"] = function()
    return {
        attributes = function(path)
            local value = node(path)
            if type(value) == "table" then return { mode = "directory" } end
            if type(value) == "number" then return { mode = "file", size = value } end
        end,
        dir = function(path)
            local names = { ".", ".." }
            for name in pairs(node(path) or {}) do names[#names + 1] = name end
            local index = 0
            return function() index = index + 1; return names[index] end, nil
        end,
    }
end
package.preload["airead.lib.content"] = function()
    return { book_resolved_dir = function(_settings, book_id) return "/books/" .. book_id end }
end
package.preload["airead.lib.protocol"] = function()
    return { is_mp_book = function(id) return tostring(id):sub(1, 7) == "MP_WXS_" end }
end
package.preload["readhistory"] = function()
    return { hist = { { file = "/books/2/book.epub", time = 5000 } } }
end
package.preload["airead.lib.plugin_util"] = function()
    return { tr = function(text) return text end, T = function(text, ...)
        local args = { ... }
        return (text:gsub("%%(%d)", function(index) return tostring(args[tonumber(index)]) end)) end }
end
local toasts = {}
package.preload["airead.ui.app.widgets"] = function()
    return { toast = function(text) toasts[#toasts + 1] = text end }
end

local AppCache = require("airead.ui.app_cache")
local stored = {
    books = {
        ["1"] = { title = "一" },
        ["2"] = { title = "二", cached_full_book = "/books/2/book.epub" },
        -- Only a reading position waits to be sent: protected as well.
        ["3"] = { title = "三", pending_upload_position = { percent = 40 } },
        ["MP_WXS_1"] = { title = "号" },
        ["empty"] = { title = "空" },
    },
    pending_write_books = { ["2"] = true },
}
local pruned, cleared, mp_cleared, local_cleared = nil, {}, 0, 0
local host = setmetatable({
    settings = { get = function(_self, key, default) if stored[key] ~= nil then return stored[key] end return default end },
    getAppShelfSnapshot = function() return { books = { { bookId = "1", readUpdateTime = 100 }, { bookId = 2, readUpdateTime = 4000 } } } end,
    getShelfCoverCache = function()
        return { size = function() return 300 end, prune = function(_self, max) pruned = max end }
    end,
    clearBookCache = function(_self, book_id) cleared[#cleared + 1] = book_id end,
    clearAllMPCache = function() mp_cleared = mp_cleared + 1 end,
    appLocalCoversSize = function() return 25 end,
    clearAppLocalCovers = function() local_cleared = local_cleared + 1 end,
}, { __index = AppCache })

local entries = host:appCacheEntries()
local by_id = {}
for _i, entry in ipairs(entries) do by_id[entry.book_id] = entry end
expect(#entries == 4 and by_id["1"].size == 1024 and by_id["2"].size == 2000 and by_id["MP_WXS_1"].size == 500
    and by_id["3"].size == 700, "folder sizes (empty folders left out)")
expect(by_id["MP_WXS_1"].is_mp and not by_id["1"].is_mp, "public accounts marked")
expect(by_id["1"].last_read == 100 and by_id["2"].last_read == 5000, "last read: shelf time or KOReader history")

local categories = host:appCacheCategories(40 * 86400)
local stale, books, images, mp
for _i, category in ipairs(categories) do
    if category.key == "stale" then stale = category end
    if category.key == "books" then books = category end
    if category.key == "images" then images = category end
    if category.key == "mp" then mp = category end
end
expect(images.size == 325 and mp.size == 500, "cover (shelf + 本机书籍 thumbnails) and public-account sizes")
expect(table.concat(stale.ids, ",") == "1" and books.skipped == 2,
    "book 2 (unsynced notes) and book 3 (unsent reading position) are protected")

host:clearAppCacheCategory(images)
expect(pruned == 0 and local_cleared == 1, "images: every cover removed, local thumbnails too")
host:clearAppCacheCategory(mp)
expect(mp_cleared == 1, "public accounts cleared")
host:clearAppCacheCategory(books)
expect(table.concat(cleared, ",") == "1"
    and toasts[#toasts] == "2 books with unsynced notes or reading progress were kept",
    "books cleared one by one, protected ones reported: " .. tostring(toasts[#toasts]))
-- 选择书籍: the downloaded books with their titles, the largest first; the chosen ones cleared.
cleared, toasts = {}, {}
local rows = host:appCacheBooks()
local listed = {}
for index, row in ipairs(rows) do listed[index] = row.book_id .. ":" .. row.title end
expect(table.concat(listed, ",") == "2:二,1:一,3:三", "books only, largest first: " .. table.concat(listed, ","))
expect(rows[1].protected and rows[3].protected and not rows[2].protected, "unsynced books protected")
local done = host:clearAppCacheBooks({ "1", "2" })
expect(table.concat(cleared, ",") == "1" and done.cleared == 1 and done.kept == 1,
    "a protected book is never cleared, even if asked")
expect(toasts[#toasts] == "Cleared 1 books; 1 with unsynced notes or reading progress were kept", tostring(toasts[#toasts]))
print(("app_cache_spec: %d checks"):format(checks))
