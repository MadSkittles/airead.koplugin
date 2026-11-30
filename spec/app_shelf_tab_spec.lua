-- 书架 tab: the cover grid follows the shelf snapshot. A refreshed snapshot (e.g. after
-- 加入书架 on a store book page) rebuilds the tiles without tapping 刷新.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end
for _i, name in ipairs({ "ui/widget/container/centercontainer", "ui/widget/container/leftcontainer",
    "ui/widget/container/rightcontainer", "ui/widget/overlapgroup", "ui/geometry",
    "ui/widget/horizontalgroup", "ui/widget/horizontalspan", "ui/widget/verticalgroup", "ui/widget/verticalspan",
    "airead.ui.app.widgets", "airead.ui.app.book_widgets" }) do
    package.preload[name] = function() return {} end
end
package.preload["airead.lib.i18n"] = function() return { tr = function(text) return text end } end
package.preload["airead.ui.app.theme"] = function() return { px = function(value) return value end } end
package.preload["ffi/util"] = function() return { template = function(text) return text end } end

local ShelfTab = require("airead.ui.app.shelf_tab")
local snapshot = { books = { { bookId = "1", title = "A" } }, archives = {} }
local tab = ShelfTab:new({ getAppShelfSnapshot = function() return snapshot end })
expect(#tab:data().tiles == 1, "initial tiles")
expect(tab:data() == tab:data(), "model kept while the snapshot is unchanged")
snapshot = { books = { { bookId = "1", title = "A" }, { bookId = "2", title = "B" } }, archives = {} }
expect(#tab:data().tiles == 2, "a refreshed snapshot rebuilds the tiles")

-- A tap on a book opens it for reading (closed-source App); a long press shows its details.
require("airead.ui.app.book_widgets").coverTile = function(opts) return opts end
local calls = {}
local reading = ShelfTab:new({
    getAppShelfSnapshot = function() return snapshot end,
    appCoverPath = function() return nil end,
    appReadBook = function(_self, book) calls[#calls + 1] = "read " .. book.bookId end,
    appOpenBook = function(_self, book) calls[#calls + 1] = "details " .. book.bookId end,
})
local tile = reading:data().tiles[1]
local widget = reading:buildTile(tile, { tile_w = 100, cover_h = 144, title_w = 85 })
widget.callback()
widget.hold_callback()
expect(table.concat(calls, ",") == "read " .. tile.book.bookId .. ",details " .. tile.book.bookId,
    table.concat(calls, ","))
-- Downloaded books show where they were left (not when finished, not while selecting).
local function tile_for(book)
    snapshot = { books = { book }, archives = {} }
    local shelf = ShelfTab:new({ getAppShelfSnapshot = function() return snapshot end,
        appCoverPath = function() return nil end })
    return shelf:buildTile(shelf:data().tiles[1], { tile_w = 100, cover_h = 144, title_w = 85 })
end
expect(tile_for({ bookId = "7", title = "G", localPercent = 37 }).progress == 37, "progress on the cover")
expect(tile_for({ bookId = "7", title = "G", localPercent = 37, finishReading = 1 }).progress == nil,
    "finished books show their mark instead")
expect(tile_for({ bookId = "7", title = "G" }).progress == nil, "not downloaded: nothing")

print(("app_shelf_tab_spec: %d checks"):format(checks))
