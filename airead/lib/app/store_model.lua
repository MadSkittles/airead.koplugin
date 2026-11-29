--[[--
Pure bookstore-home model for the App-style UI (no KOReader dependencies):
recently read books, normalized recommendations and the "换一批" offset.
]]

local StoreModel = {}

local function book_id(book)
    local id = type(book) == "table" and (book.bookId or book.book_id) or nil
    return id ~= nil and tostring(id) or nil
end

local function is_mp(book)
    local id = book_id(book)
    return id ~= nil and id:sub(1, 7) == "MP_WXS_"
end

--- Most recently read regular books (public accounts excluded), newest first.
function StoreModel.recent(books, limit)
    local list = {}
    for index, book in ipairs(type(books) == "table" and books or {}) do
        if book_id(book) and not is_mp(book) then
            list[#list + 1] = { book = book, time = tonumber(book.readUpdateTime) or 0, index = index }
        end
    end
    table.sort(list, function(a, b)
        if a.time ~= b.time then return a.time > b.time end
        return a.index < b.index
    end)
    local result = {}
    for i = 1, math.min(#list, math.max(0, math.floor(tonumber(limit) or 0))) do
        result[i] = list[i].book
    end
    return result
end

--- Offset for the next "换一批" request: advance by `count`, or wrap to 0 when the
-- last batch came back short (recommendations exhausted).
function StoreModel.next_offset(offset, count, received)
    offset = math.max(0, math.floor(tonumber(offset) or 0))
    count = math.max(1, math.floor(tonumber(count) or 1))
    if (tonumber(received) or 0) < count then return 0 end
    return offset + count
end

--- Normalize /book/recommend books to { bookId, title, author, cover, intro, reason }.
function StoreModel.recommendations(result)
    local list = {}
    local books = type(result) == "table" and type(result.books) == "table" and result.books or {}
    for _i, book in ipairs(books) do
        local info = type(book) == "table" and type(book.bookInfo) == "table" and book.bookInfo or book
        local id = book_id(info)
        if id then
            list[#list + 1] = {
                bookId = id,
                title = info.title or "",
                author = info.author or "",
                cover = info.cover,
                intro = info.intro,
                reason = book.reason or info.reason,
            }
        end
    end
    return list
end

local function category_entry(raw)
    if type(raw) ~= "table" or raw.CategoryId == nil then return nil end
    local entry = {
        id = tostring(raw.CategoryId),
        title = type(raw.title) == "string" and raw.title or "",
        total = tonumber(raw.totalCount),
    }
    if type(raw.sublist) == "table" then
        entry.sub = {}
        for _i, child in ipairs(raw.sublist) do
            local sub = category_entry(child)
            if sub then entry.sub[#entry.sub + 1] = sub end
        end
    end
    return entry
end

--- Split /web/categories into { rankings = {...}, categories = {...} }.
-- Ranking groups have type 28; novel groups (男生/女生小说) are categories with `sub`.
function StoreModel.parse_categories(result)
    local tree = { rankings = {}, categories = {} }
    local groups = type(result) == "table" and type(result.data) == "table" and result.data or {}
    for _i, group in ipairs(groups) do
        if type(group) == "table" then
            if tonumber(group.type) == 28 then
                for _j, raw in ipairs(type(group.categories) == "table" and group.categories or {}) do
                    local entry = category_entry(raw)
                    if entry then tree.rankings[#tree.rankings + 1] = entry end
                end
            elseif group.CategoryId ~= nil then
                local entry = category_entry(group)
                if entry then tree.categories[#tree.categories + 1] = entry end
            else
                for _j, raw in ipairs(type(group.categories) == "table" and group.categories or {}) do
                    local entry = category_entry(raw)
                    if entry then tree.categories[#tree.categories + 1] = entry end
                end
            end
        end
    end
    return tree
end

-- Web-novel groups (男生小说 / 女生小说): their books are in the web-novel search scope.
local WEB_NOVEL_GROUPS = { [1900000] = true, [2000000] = true }
local SCOPE_EBOOKS, SCOPE_WEB_NOVELS = 10, 16

--- 分类内搜索: the gateway /store/search fields that keep the results inside the category
-- ({ categoryId, scope }; the undocumented categoryId field filters, verified on the real
-- service), or nil for lists without a search box (rankings, 讲书 and 有声).
function StoreModel.category_search(category_id)
    local id = category_id ~= nil and tostring(category_id) or ""
    local number = id:match("^%d+$") and tonumber(id)
    if not number or number < 100000 then return nil end
    local group = math.floor(number / 100000) * 100000
    return { categoryId = id, scope = WEB_NOVEL_GROUPS[group] and SCOPE_WEB_NOVELS or SCOPE_EBOOKS }
end

--- "推荐值" text from WeRead's per-mille newRating (861 -> "86.1%"); nil when unrated.
function StoreModel.rating_text(new_rating)
    local value = tonumber(new_rating)
    if not value or value <= 0 then return nil end
    local text = string.format("%.1f", value / 10):gsub("%.0$", "")
    return text .. "%"
end

--- Normalize /web/bookListInCategory: { items = {...}, has_more, last_index }.
function StoreModel.category_books(result)
    local raw = type(result) == "table" and type(result.books) == "table" and result.books or {}
    local sorted = {}
    for _i, entry in ipairs(raw) do
        if type(entry) == "table" then sorted[#sorted + 1] = entry end
    end
    table.sort(sorted, function(a, b) return (tonumber(a.searchIdx) or 0) < (tonumber(b.searchIdx) or 0) end)
    local page = { items = {}, has_more = type(result) == "table" and (result.hasMore == 1 or result.hasMore == true),
        last_index = 0 }
    for _i, entry in ipairs(sorted) do
        local info = type(entry.bookInfo) == "table" and entry.bookInfo or {}
        page.last_index = math.max(page.last_index, tonumber(entry.searchIdx) or 0)
        local id = book_id(info)
        if id then
            page.items[#page.items + 1] = {
                bookId = id,
                title = info.title or "",
                author = info.author or "",
                cover = info.cover,
                intro = info.intro,
                rating = StoreModel.rating_text(info.newRating),
                reading_count = tonumber(entry.readingCount),
            }
        end
    end
    return page
end

--- Normalize gateway /store/search (e-book scope) to the same page shape:
-- { items = {...}, has_more, last_index } (last_index = maxIdx for the next page).
-- maxIdx is the number of results to skip: every book of a page carries the same searchIdx
-- (maxIdx + 1, verified on the real service), so the next page starts after all loaded ones.
function StoreModel.search_books(result, max_index)
    result = type(result) == "table" and result or {}
    local page = { items = {}, has_more = result.hasMore == 1 or result.hasMore == true, last_index = 0 }
    local position = 0
    for _i, group in ipairs(type(result.results) == "table" and result.results or {}) do
        for _j, entry in ipairs(type(group) == "table" and type(group.books) == "table" and group.books or {}) do
            position = position + 1
            local info = type(entry.bookInfo) == "table" and entry.bookInfo or entry
            page.last_index = (tonumber(max_index) or 0) + position
            local id = book_id(info)
            if id then
                page.items[#page.items + 1] = {
                    bookId = id,
                    title = info.title or "",
                    author = info.author or "",
                    cover = info.cover,
                    intro = info.intro,
                    rating = StoreModel.rating_text(entry.newRating or info.newRating),
                    reading_count = tonumber(entry.readingCount),
                }
            end
        end
    end
    return page
end

return StoreModel
