package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end
local Model = require("airead.lib.app.shelf_model")

local books = {
    { bookId = "1", title = "A", readUpdateTime = 100, secret = 0 },
    { bookId = "2", title = "B", readUpdateTime = 300, secret = 1 },
    { bookId = "3", title = "C", readUpdateTime = 200, secret = 0, isTop = 1 },
    { bookId = "MP_WXS_9", title = "Account", readUpdateTime = 250, secret = 0 },
    { bookId = "4", title = "D", readUpdateTime = 50, secret = 0 },
    { bookId = "5", title = "E", readUpdateTime = 400, secret = 0 },
}
local result = Model.build({
    books = books,
    archives = { { archiveId = 7, name = "已读完", bookIds = { "4", "5", "999" } } },
    mp = { book = { bookId = "mp" } },
    albums = { { albumInfoExtra = { secret = 1 } }, { albumInfoExtra = { secret = 0 } } },
}, { mp_label = "微信公众号" })
local keys = {}
for i, tile in ipairs(result.tiles) do keys[i] = tile.key end
expect(table.concat(keys, ",") == "book:3,archive:7,book:2,mp,book:1",
    "tile order: " .. table.concat(keys, ","))
local folder = result.tiles[2]
expect(folder.kind == "folder" and folder.label == "已读完" and #folder.books == 2, "folder members")
expect(folder.books[1].bookId == "5" and folder.books[2].bookId == "4", "folder not sorted by recent")
local mp = result.tiles[4]
expect(mp.kind == "mp" and mp.label == "微信公众号" and #mp.books == 1, "mp folder")
expect(result.public == 6 and result.private == 3 and result.total == 9,
    ("counts %d/%d"):format(result.public, result.private))

local dup = Model.build({ books = books, archives = {
    { name = "X", bookIds = { "1" } }, { name = "Y", bookIds = { "1", "2" } }, { name = "Empty", bookIds = {} } } })
local labels = {}
for _i, tile in ipairs(dup.tiles) do
    if tile.kind == "folder" then labels[#labels + 1] = tile.label .. #tile.books end
end
expect(table.concat(labels, ",") == "Y1,X1", "folders: " .. table.concat(labels, ","))

local no_mp = Model.build({ books = { { bookId = "1", secret = 1 } }, mp = {} })
expect(no_mp.private == 1 and no_mp.public == 0, "empty mp table must not count")

-- 订阅的公众号 (accounts followed in WeChat, from the e-ink feed) join the 公众号 folder after the
-- shelf's own public accounts, without duplicates; they are not counted as books.
local subscribed = Model.build({
    books = books,
    mp_subscribed = { { bookId = "MP_WXS_9", title = "Account" }, { bookId = "MP_WXS_7", title = "Followed" },
        { bookId = "not-an-account", title = "x" } },
}, { mp_label = "微信公众号" })
local folder_mp
for _i, tile in ipairs(subscribed.tiles) do
    if tile.kind == "mp" then folder_mp = tile end
end
expect(folder_mp and #folder_mp.books == 2 and folder_mp.books[1].bookId == "MP_WXS_9"
    and folder_mp.books[2].bookId == "MP_WXS_7", "subscribed accounts in the folder")
expect(subscribed.public == 5 and subscribed.private == 1, "followed accounts are not counted")
local only_followed = Model.build({ books = { { bookId = "1" } }, mp_subscribed = { { bookId = "MP_WXS_7", title = "F" } } })
local found_mp = false
for _i, tile in ipairs(only_followed.tiles) do found_mp = found_mp or tile.kind == "mp" end
expect(found_mp and only_followed.tiles[#only_followed.tiles].kind == "mp", "followed accounts alone make the folder (last)")
-- Where the folder goes: by the latest account opened here (like a book's last reading); never
-- opened, by when the followed accounts were last fetched, so the folder is easy to find.
local shelf_books = { { bookId = "1", readUpdateTime = 500 }, { bookId = "2", readUpdateTime = 300 } }
local function mp_position(snapshot)
    for index, tile in ipairs(Model.build(snapshot).tiles) do
        if tile.kind == "mp" then return index end
    end
end
expect(mp_position({ books = shelf_books, mp_subscribed = { { bookId = "MP_WXS_7" } }, mp_subscribed_at = 900 }) == 1,
    "never opened: placed by the fetch time")
expect(mp_position({ books = shelf_books, mp_subscribed_at = 900,
    mp_subscribed = { { bookId = "MP_WXS_7" }, { bookId = "MP_WXS_8", readUpdateTime = 400 } } }) == 2,
    "opened: placed by the latest opening")

local items = {}
for i = 1, 25 do items[i] = i end
local slice, page, count = Model.page(items, 3, 12)
expect(#slice == 1 and slice[1] == 25 and page == 3 and count == 3, "last page")
slice, page = Model.page(items, 9, 12)
expect(page == 3 and #slice == 1, "page not clamped")
slice, page, count = Model.page({}, 1, 12)
expect(#slice == 0 and page == 1 and count == 1, "empty pagination")

-- Multi-select (书架多选 → 下载): a selection is a set of book ids; a group tile stands for its
-- books; public-account books are never selectable.
local function ids(list)
    local out = {}
    for i, book in ipairs(list) do out[i] = book.bookId end
    return table.concat(out, ",")
end
local tiles = result.tiles -- book:3, archive:7 (5, 4), book:2, mp, book:1
expect(ids(Model.tile_books(tiles[2])) == "5,4", "group tile stands for its books")
expect(ids(Model.tile_books(tiles[4])) == "", "public-account folder is not downloadable")
expect(ids(Model.tile_books({ kind = "book", book = { bookId = "MP_WXS_9" } })) == "",
    "public-account book (search result) is not downloadable")

local selected = {}
expect(not Model.all_selected(selected, { tiles[2] }), "nothing selected yet")
Model.toggle_tiles(selected, { tiles[2] })
expect(selected["5"] and selected["4"] and Model.all_selected(selected, { tiles[2] }), "group selected")
Model.toggle_tiles(selected, { tiles[5] })
expect(ids(Model.selected_books(selected, tiles)) == "5,4,1", "selected books keep shelf order")
Model.toggle_tiles(selected, { tiles[2] })
expect(not selected["5"] and not selected["4"] and selected["1"], "second tap clears the group")

-- 全选 selects every downloadable book of the level, a second 全选 clears them all.
Model.toggle_tiles(selected, tiles)
expect(ids(Model.selected_books(selected, tiles)) == "3,5,4,2,1" and Model.all_selected(selected, tiles),
    "select all: " .. ids(Model.selected_books(selected, tiles)))
Model.toggle_tiles(selected, tiles)
expect(next(selected) == nil, "deselect all")
expect(not Model.all_selected(selected, { tiles[4] }), "nothing to select is never 'all selected'")

-- 更新 on the public-account folder: an account published after it was last read.
expect(Model.mp_has_updates({ { bookId = "MP_WXS_1", updateTime = 200, readUpdateTime = 100 } }),
    "newer articles than the last read")
expect(not Model.mp_has_updates({ { bookId = "MP_WXS_1", updateTime = 100, readUpdateTime = 100 },
    { bookId = "MP_WXS_2", updateTime = 90, readUpdateTime = 120 } }), "everything read")
expect(not Model.mp_has_updates({ { bookId = "MP_WXS_1", updateTime = 200 } }), "never read: no time to compare")
expect(not Model.mp_has_updates(nil) and not Model.mp_has_updates({}), "no accounts")
-- 本机书籍: the local books form one folder tile, placed by its most recently read book; it
-- does not change the public / private counts and cannot be batch downloaded.
local with_local = Model.build({ books = books, archives = {} }, {
    local_label = "本机书籍",
    local_books = {
        { local_path = "/d/x.epub", title = "X", readUpdateTime = 0 },
        { local_path = "/d/y.epub", title = "Y", readUpdateTime = 350 },
    },
})
local local_tile, local_index
for index, tile in ipairs(with_local.tiles) do
    if tile.kind == "local" then local_tile, local_index = tile, index end
end
expect(local_tile and local_tile.key == "local" and local_tile.label == "本机书籍" and #local_tile.books == 2,
    "local folder tile")
expect(local_tile.books[1].title == "Y", "local books, most recently read first")
-- Read on this device: before the books read elsewhere, after the pinned one.
expect(local_tile.time == 350 and with_local.tiles[local_index - 1].key == "book:3"
    and with_local.tiles[local_index + 1].key == "book:5", "placed among the books read here")
local without_local = Model.build({ books = books, archives = {} })
expect(with_local.public == without_local.public and with_local.private == without_local.private
    and with_local.total == without_local.total, "counts ignore local books")
expect(#Model.tile_books(local_tile) == 0, "local books are not batch downloaded")
local unread_local = Model.build({ books = books }, { local_books = { { local_path = "/d/z.pdf", title = "Z" } } })
expect(unread_local.tiles[#unread_local.tiles].kind == "local", "never-read local books come last")
expect(#Model.build({ books = books }, { local_books = {} }).tiles == #Model.build({ books = books }).tiles,
    "no folder without local books")
-- 本机最近阅读: books read on this device come first, the most recent first; the others keep the
-- cloud's order after them. Pinned books stay first.
local function order_of(model)
    local out = {}
    for _i, tile in ipairs(model.tiles) do out[#out + 1] = tile.key end
    return table.concat(out, ",")
end
local local_first = Model.build({ books = {
    { bookId = "1", readUpdateTime = 900 },
    { bookId = "2", readUpdateTime = 100, localReadTime = 500 },
    { bookId = "3", readUpdateTime = 50, localReadTime = 800 },
    { bookId = "4", readUpdateTime = 300 },
    { bookId = "5", readUpdateTime = 10, isTop = 1 },
} })
expect(order_of(local_first) == "book:5,book:3,book:2,book:1,book:4", order_of(local_first))
-- A group goes by its most recent local reading; inside it the same order.
local grouped = Model.build({ books = {
    { bookId = "1", readUpdateTime = 900 },
    { bookId = "2", readUpdateTime = 100, localReadTime = 500 },
    { bookId = "3", readUpdateTime = 800 },
}, archives = { { archiveId = 1, name = "G", bookIds = { "2", "3" } } } })
expect(order_of(grouped) == "archive:1,book:1", order_of(grouped))
expect(grouped.tiles[1].books[1].bookId == "2", "inside the group: read here first")
-- 本机书籍 count as read here.
local local_folder = Model.build({ books = { { bookId = "1", readUpdateTime = 900 } } },
    { local_books = { { local_path = "/a.epub", title = "A", readUpdateTime = 300 } }, local_label = "本机书籍" })
expect(order_of(local_folder) == "local,book:1", order_of(local_folder))

print(("app_shelf_model_spec: %d checks"):format(checks))
