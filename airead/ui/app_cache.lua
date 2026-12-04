--[[--
清理缓存 page (plugin mixin), reference style: sizes of 图片 / 公众号 / 30天未读书籍 /
全部书籍 and 清理 for each (airead.lib.app.cache_model). Only plugin-owned folders listed
in the books table are measured or removed; books with notes not synced yet are kept.
]]

local CacheModel = require("airead.lib.app.cache_model")
local Content = require("airead.lib.content")
local WeRead = require("airead.lib.protocol")
local PluginUtil = require("airead.lib.plugin_util")

local _ = PluginUtil.tr
local T = PluginUtil.T

local M = {}

local function dir_stats(lfs, path)
    local size, count = 0, 0
    local ok, iter, dir_obj = pcall(lfs.dir, path)
    if not ok or not iter then return size, count end
    for name in iter, dir_obj do
        if name ~= "." and name ~= ".." then
            local child = path .. "/" .. name
            local attributes = lfs.attributes(child)
            if attributes and attributes.mode == "file" then
                size = size + (attributes.size or 0)
                count = count + 1
            elseif attributes and attributes.mode == "directory" then
                local child_size, child_count = dir_stats(lfs, child)
                size, count = size + child_size, count + child_count
            end
        end
    end
    return size, count
end

-- Files of a book record that KOReader may have opened.
local function book_files(book)
    local files = { book.cached_full_book, book.cached_file }
    for _key, path in pairs(type(book.cached_chapters) == "table" and book.cached_chapters or {}) do
        files[#files + 1] = path
    end
    return files
end

--- { book_id, size, is_mp, last_read } for every downloaded book or public account. The
-- last read time is the later of the shelf's readUpdateTime and KOReader's history.
function M:appCacheEntries()
    local lfs = require("libs/libkoreader-lfs")
    local shelf_times = {}
    for _i, book in ipairs((self:getAppShelfSnapshot() or {}).books or {}) do
        shelf_times[tostring(book.bookId or book.book_id)] = tonumber(book.readUpdateTime)
    end
    local opened = {}
    pcall(function()
        for _i, item in ipairs(require("readhistory").hist or {}) do
            if item.file then opened[item.file] = tonumber(item.time) end
        end
    end)
    local entries, seen = {}, {}
    for book_id, book in pairs(self.settings:get("books", {})) do
        local dir = Content.book_resolved_dir(self.settings, book_id, book)
        if dir and not seen[dir] then
            seen[dir] = true
            local size, count = dir_stats(lfs, dir)
            if count > 0 then
                local last = shelf_times[tostring(book_id)]
                for _i, path in ipairs(book_files(type(book) == "table" and book or {})) do
                    if opened[path] and opened[path] > (last or 0) then last = opened[path] end
                end
                entries[#entries + 1] = { book_id = tostring(book_id), size = size,
                    is_mp = WeRead.is_mp_book(book_id), last_read = last }
            end
        end
    end
    return entries
end

--- Categories for the page; `now` (epoch seconds) defaults to the current time.
function M:appCacheCategories(now)
    local protected = CacheModel.unsynced(self.settings:get("books", {}), self.settings:get("pending_write_books", {}))
    local cover_bytes = 0
    pcall(function() cover_bytes = self:getShelfCoverCache():size() end)
    pcall(function() cover_bytes = cover_bytes + self:appLocalCoversSize() end)
    return CacheModel.categories(self:appCacheEntries(), cover_bytes, now or os.time(), protected)
end

--- 选择书籍: the downloaded books, the largest first (airead.lib.app.cache_model.book_rows).
function M:appCacheBooks()
    local books = self.settings:get("books", {})
    local titles = {}
    for book_id, book in pairs(books) do
        if type(book) == "table" then titles[tostring(book_id)] = book.title end
    end
    local protected = CacheModel.unsynced(books, self.settings:get("pending_write_books", {}))
    return CacheModel.book_rows(self:appCacheEntries(), titles, protected)
end

--- Clear the chosen books (`ids`); one with something unsynced is kept. Returns { cleared, kept }.
function M:clearAppCacheBooks(ids)
    local protected = CacheModel.unsynced(self.settings:get("books", {}), self.settings:get("pending_write_books", {}))
    local result = { cleared = 0, kept = 0 }
    for _i, book_id in ipairs(ids or {}) do
        if protected[tostring(book_id)] or self:clearBookCache(book_id) == false then
            result.kept = result.kept + 1
        else
            result.cleared = result.cleared + 1
        end
    end
    require("airead.ui.app.widgets").toast(result.kept > 0
        and T(_("Cleared %1 books; %2 with unsynced notes or reading progress were kept"), result.cleared, result.kept)
        or T(_("Cleared %1 books"), result.cleared))
    return result
end

--- 清理 one category (the page confirms first).
function M:clearAppCacheCategory(category)
    if category.key == "images" then
        self:getShelfCoverCache():prune(0)
        self:clearAppLocalCovers()
    elseif category.key == "mp" then
        self:clearAllMPCache()
    else
        for _i, book_id in ipairs(category.ids) do self:clearBookCache(book_id) end
    end
    if (category.skipped or 0) > 0 then
        require("airead.ui.app.widgets").toast(T(_("%1 books with unsynced notes or reading progress were kept"),
            category.skipped))
    end
end

return M
