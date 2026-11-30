--[[--
Pure bookshelf model for the App-style shelf (no KOReader dependencies).

build(snapshot, opts) turns a /shelf/sync snapshot into ordered tiles:
  { kind = "book",   key, book,         time, top, order }
  { kind = "folder", key, label, books, time, top, order }  -- user shelf group (archive)
  { kind = "mp",     key, label, books, time, top, order }  -- public-account books (MP_WXS_*)
  { kind = "local",  key, label, books, time, top, order }  -- 本机书籍 (opts.local_books)
Order: pinned (isTop) first, then the books read on this device (localReadTime, from KOReader's
history), the most recent first, then the others by the cloud's last reading (readUpdateTime);
ties keep server order.
Counts follow the official skill rule (weread-skills shelf.md):
  private = books/albums with secret == 1, plus 1 when the mp article-collection entry exists
  public  = the remaining books/albums
]]

local ShelfModel = {}

local function book_id(book)
    local id = type(book) == "table" and (book.bookId or book.book_id) or nil
    return id ~= nil and tostring(id) or nil
end

local function truthy(value)
    return value == true or value == 1 or value == "1"
end

local function is_mp(book)
    local id = book_id(book)
    return id ~= nil and id:sub(1, 7) == "MP_WXS_"
end

local function read_time(book)
    return tonumber(book.readUpdateTime or book.read_update_time or book.updateTime) or 0
end

-- When the book was last read on this device (0: never).
local function local_time(book)
    return tonumber(book.localReadTime) or 0
end

local function sort_recent(list, position)
    table.sort(list, function(a, b)
        local la, lb = local_time(a), local_time(b)
        if la ~= lb then return la > lb end
        local ta, tb = read_time(a), read_time(b)
        if ta ~= tb then return ta > tb end
        return (position[a] or 0) < (position[b] or 0)
    end)
end

function ShelfModel.build(snapshot, opts)
    snapshot = type(snapshot) == "table" and snapshot or {}
    opts = opts or {}
    local books = type(snapshot.books) == "table" and snapshot.books or {}
    local position, by_id, grouped = {}, {}, {}
    for index, book in ipairs(books) do
        position[book] = index
        local id = book_id(book)
        if id and not by_id[id] then by_id[id] = book end
    end

    local tiles = {}
    for index, archive in ipairs(type(snapshot.archives) == "table" and snapshot.archives or {}) do
        local members = {}
        for _i, raw_id in ipairs(type(archive.bookIds) == "table" and archive.bookIds or {}) do
            local id = tostring(raw_id)
            local book = by_id[id]
            if book and not grouped[id] and not is_mp(book) then
                members[#members + 1] = book
                grouped[id] = true
            end
        end
        if #members > 0 then
            sort_recent(members, position)
            local top = false
            for _i, book in ipairs(members) do top = top or truthy(book.isTop) end
            tiles[#tiles + 1] = {
                kind = "folder",
                key = "archive:" .. tostring(archive.archiveId or archive.name or index),
                label = type(archive.name) == "string" and archive.name or "",
                books = members,
                local_time = local_time(members[1]),
                time = read_time(members[1]),
                top = top,
                order = position[members[1]] or 0,
            }
        end
    end

    local mp_books, mp_seen = {}, {}
    for _i, book in ipairs(books) do
        if is_mp(book) then
            mp_books[#mp_books + 1] = book
            mp_seen[book_id(book)] = true
        end
    end
    sort_recent(mp_books, position)
    -- 订阅的公众号 (followed in WeChat, from the e-ink feed): after the shelf's own accounts, in
    -- the feed's order; not counted as books.
    local followed = 0
    for _i, account in ipairs(type(snapshot.mp_subscribed) == "table" and snapshot.mp_subscribed or {}) do
        local id = book_id(account)
        if id and is_mp(account) and not mp_seen[id] then
            mp_seen[id] = true
            mp_books[#mp_books + 1] = account
            followed = followed + 1
        end
    end
    if #mp_books > 0 then
        -- Placed by its latest reading (followed accounts: when last opened here); a folder of
        -- followed accounts never opened goes by when they were fetched, so it is easy to find.
        local time, here = 0, 0
        for _i, book in ipairs(mp_books) do
            time = math.max(time, read_time(book))
            here = math.max(here, local_time(book))
        end
        if time == 0 and followed > 0 then time = tonumber(snapshot.mp_subscribed_at) or 0 end
        tiles[#tiles + 1] = {
            kind = "mp", key = "mp", label = opts.mp_label or "",
            books = mp_books, local_time = here, time = time, top = false,
            order = position[mp_books[1]] or (#books + 1),
        }
    end

    for _i, book in ipairs(books) do
        local id = book_id(book)
        if id and not is_mp(book) and not grouped[id] then
            tiles[#tiles + 1] = {
                kind = "book", key = "book:" .. id, book = book, local_time = local_time(book),
                time = read_time(book), top = truthy(book.isTop), order = position[book] or 0,
            }
        end
    end

    -- 本机书籍: books found on the device ({ local_path, title, author, readUpdateTime }), one
    -- folder placed by its most recently read book (never-read ones come last).
    local local_books = type(opts.local_books) == "table" and opts.local_books or {}
    if #local_books > 0 then
        local members, latest = {}, 0
        for index, book in ipairs(local_books) do
            members[index] = book
            position[book] = index
            latest = math.max(latest, read_time(book))
        end
        sort_recent(members, position)
        tiles[#tiles + 1] = {
            kind = "local", key = "local", label = opts.local_label or "", books = members,
            local_time = latest, time = latest, top = false, order = #books + 1,
        }
    end

    table.sort(tiles, function(a, b)
        if a.top ~= b.top then return a.top end
        if a.local_time ~= b.local_time then return a.local_time > b.local_time end
        if a.time ~= b.time then return a.time > b.time end
        return a.order < b.order
    end)

    local public, private = 0, 0
    for _i, book in ipairs(books) do
        if truthy(book.secret) then private = private + 1 else public = public + 1 end
    end
    for _i, album in ipairs(type(snapshot.albums) == "table" and snapshot.albums or {}) do
        local extra = type(album) == "table" and album.albumInfoExtra or nil
        if type(extra) == "table" and truthy(extra.secret) then
            private = private + 1
        else
            public = public + 1
        end
    end
    if type(snapshot.mp) == "table" and next(snapshot.mp) ~= nil then private = private + 1 end

    return { tiles = tiles, public = public, private = private, total = public + private }
end

--- 更新 on the public-account folder: some account published (updateTime) after it was
-- last read (readUpdateTime). Accounts never read have nothing to compare with.
function ShelfModel.mp_has_updates(books)
    for _i, book in ipairs(type(books) == "table" and books or {}) do
        local published = tonumber(type(book) == "table" and book.updateTime or nil)
        local read = tonumber(type(book) == "table" and book.readUpdateTime or nil)
        if published and read and published > read then return true end
    end
    return false
end

--- Slice `items` for 1-based `page` of `per_page` items; the page is clamped.
-- Returns slice, page, page_count.
function ShelfModel.page(items, page, per_page)
    items = type(items) == "table" and items or {}
    per_page = math.max(1, math.floor(tonumber(per_page) or 1))
    local page_count = math.max(1, math.ceil(#items / per_page))
    page = math.max(1, math.min(math.floor(tonumber(page) or 1), page_count))
    local slice = {}
    for index = (page - 1) * per_page + 1, math.min(#items, page * per_page) do
        slice[#slice + 1] = items[index]
    end
    return slice, page, page_count
end

------------------------------------------------------------------------------
-- Multi-select (书架多选 → 下载). A selection is a set { [book id] = true }; a group
-- tile stands for its books. Public-account books open as article lists, not
-- downloadable books, so they are never selectable.

--- Downloadable books `tile` stands for (itself, or a user group's members).
function ShelfModel.tile_books(tile)
    if type(tile) ~= "table" or tile.kind == "mp" or tile.kind == "local" then return {} end
    local result = {}
    for _i, book in ipairs(tile.book and { tile.book } or tile.books or {}) do
        if book_id(book) and not is_mp(book) then result[#result + 1] = book end
    end
    return result
end

--- true when `tiles` stand for at least one book and all of them are selected.
function ShelfModel.all_selected(selected, tiles)
    local any = false
    for _i, tile in ipairs(tiles) do
        for _j, book in ipairs(ShelfModel.tile_books(tile)) do
            if not selected[book_id(book)] then return false end
            any = true
        end
    end
    return any
end

--- Select the books of `tiles`, or clear them when they are all selected already.
function ShelfModel.toggle_tiles(selected, tiles)
    local value = not ShelfModel.all_selected(selected, tiles) or nil
    for _i, tile in ipairs(tiles) do
        for _j, book in ipairs(ShelfModel.tile_books(tile)) do selected[book_id(book)] = value end
    end
end

--- Selected books in shelf order (`tiles`: the whole shelf).
function ShelfModel.selected_books(selected, tiles)
    local result, seen = {}, {}
    for _i, tile in ipairs(tiles) do
        for _j, book in ipairs(ShelfModel.tile_books(tile)) do
            local id = book_id(book)
            if selected[id] and not seen[id] then
                seen[id] = true
                result[#result + 1] = book
            end
        end
    end
    return result
end

return ShelfModel
