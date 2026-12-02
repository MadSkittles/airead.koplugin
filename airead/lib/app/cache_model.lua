--[[--
清理缓存 page model (pure): what each category holds and removes.
  images  cover images of the App shelf and store (including 本机书籍 thumbnails)
  mp      public-account articles
  stale   books not read for 30 days (books with an unknown read time are kept)
  books   every downloaded book (public accounts have their own row)
Books with something not on WeRead yet (queued notes, or a reading position waiting to be sent)
are left out of stale / books (clearing a book drops those); `skipped` counts them.
]]

local CacheModel = {}

CacheModel.STALE_DAYS = 30

--- Book ids with something not on WeRead yet: queued writes (pending_write_books) or a
--- reading position waiting to be sent. Clearing such a book would lose it.
function CacheModel.unsynced(books, pending_write_books)
    local ids = {}
    for book_id in pairs(type(pending_write_books) == "table" and pending_write_books or {}) do
        ids[tostring(book_id)] = true
    end
    for book_id, book in pairs(type(books) == "table" and books or {}) do
        if type(book) == "table" and type(book.pending_upload_position) == "table" then
            ids[tostring(book_id)] = true
        end
    end
    return ids
end

--- entries: { book_id, size, is_mp, last_read (epoch seconds or nil) }; protected: set of
-- book ids with something unsynced (CacheModel.unsynced). Returns { { key, size, ids, skipped } }
-- in page order.
function CacheModel.categories(entries, cover_bytes, now, protected)
    protected = protected or {}
    local images = { key = "images", size = tonumber(cover_bytes) or 0, ids = {}, skipped = 0 }
    local mp = { key = "mp", size = 0, ids = {}, skipped = 0 }
    local stale = { key = "stale", size = 0, ids = {}, skipped = 0 }
    local books = { key = "books", size = 0, ids = {}, skipped = 0 }
    local limit = now - CacheModel.STALE_DAYS * 86400
    for _i, entry in ipairs(entries or {}) do
        local size = tonumber(entry.size) or 0
        local is_stale = entry.last_read ~= nil and entry.last_read <= limit
        if entry.is_mp then
            mp.size = mp.size + size
            mp.ids[#mp.ids + 1] = entry.book_id
        elseif protected[entry.book_id] then
            books.skipped = books.skipped + 1
            if is_stale then stale.skipped = stale.skipped + 1 end
        else
            books.size = books.size + size
            books.ids[#books.ids + 1] = entry.book_id
            if is_stale then
                stale.size = stale.size + size
                stale.ids[#stale.ids + 1] = entry.book_id
            end
        end
    end
    return { images, mp, stale, books }
end

--- 选择书籍: one row per downloaded book (public accounts have their own row), the largest
-- first: { book_id, title (the id without one), size, last_read, protected (something unsynced:
-- listed, not offered) }. titles: { [book_id] = title }.
function CacheModel.book_rows(entries, titles, protected)
    titles, protected = titles or {}, protected or {}
    local rows = {}
    for _i, entry in ipairs(entries or {}) do
        if not entry.is_mp then
            local id = tostring(entry.book_id)
            local title = titles[id]
            rows[#rows + 1] = { book_id = id, title = (type(title) == "string" and title ~= "") and title or id,
                size = tonumber(entry.size) or 0, last_read = entry.last_read, protected = protected[id] == true }
        end
    end
    table.sort(rows, function(a, b)
        if a.size ~= b.size then return a.size > b.size end
        return a.book_id < b.book_id
    end)
    return rows
end

--- The chosen rows that can be cleared (`selected`: { [book_id] = true }): { ids, count, size }.
function CacheModel.selection(rows, selected)
    local result = { ids = {}, count = 0, size = 0 }
    for _i, row in ipairs(rows or {}) do
        if selected[row.book_id] and not row.protected then
            result.ids[#result.ids + 1] = row.book_id
            result.count = result.count + 1
            result.size = result.size + row.size
        end
    end
    return result
end

--- "1.04M", "273.41K", "0.00M" (as the reference page shows sizes).
function CacheModel.size_text(bytes)
    bytes = tonumber(bytes) or 0
    if bytes <= 0 then return "0.00M" end
    if bytes < 1024 * 1024 then return string.format("%.2fK", bytes / 1024) end
    return string.format("%.2fM", bytes / 1024 / 1024)
end

return CacheModel
