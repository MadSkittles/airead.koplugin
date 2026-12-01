-- The App shelf learns when each book was last read on this device (KOReader's history: files in
-- the book's download folder) and the progress of downloaded books (where they were left).
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

package.preload["ui/uimanager"] = function()
    return { show = function() end, close = function() end, scheduleIn = function() end, nextTick = function() end }
end
package.preload["airead.lib.plugin_util"] = function()
    return { tr = function(text) return text end, T = function(text) return text end,
        log_error = tostring, display_error = tostring }
end
package.preload["airead.lib.content"] = function() return {} end
package.preload["airead.lib.logger"] = function()
    return { info = function() end, warn = function() end, err = function() end, dbg = function() end }
end
local history = { hist = {
    { file = "/cache/900001/第一章.epub", time = 500 },
    { file = "/books/自选/二/全书.epub", time = 700 },
    { file = "/cache/900001/第二章.epub", time = 600 },
    { file = "/cache/9000011/别的.epub", time = 900 },
    { file = "/other/x.epub", time = 999 },
} }
package.preload["readhistory"] = function() return history end

local App = require("airead.ui.app_controller")
local records = {
    ["900001"] = { book_id = "900001", last_local_position = { percent = 37.6 } },
    ["900002"] = { book_id = "900002", cache_dir = "/books/自选/二", last_local_position = { percent = 80 },
        -- 读完 chosen here, not on WeRead yet: the shelf shows it.
        finish_reading = true, finish_changed_at = 5 },
    ["900003"] = { book_id = "900003", last_local_position = { percent = 12 } }, -- files deleted
    ["MP_WXS_7"] = { book_id = "MP_WXS_7", updated_at = 650 },
}
local host = setmetatable({
    settings = {
        cache_dir = "/cache",
        get = function(_self, key, default)
            if key == "books" then error("the folders come from the index, not the records") end
            return default
        end,
        book_dirs = function()
            return { ["900001"] = "/cache/900001", ["900002"] = "/books/自选/二", ["900003"] = "/cache/900003",
                ["MP_WXS_7"] = "/cache/MP_WXS_7" }
        end,
    },
    library_db = {
        getShelf = function()
            return { { bookId = "900001", readUpdateTime = 1 }, { bookId = "900002" }, { bookId = "900003" },
                { bookId = "900004" } }
        end,
        getShelfArchives = function() return {} end,
        getShelfExtra = function(_self, name)
            if name == "mp_subscribed" then return { fetched_at = 10, accounts = { { bookId = "MP_WXS_7" } } } end
        end,
    },
    hasCachedBookFiles = function(_self, record) return record.book_id ~= "900003" end,
}, { __index = App })

local times = host:appLocalReadTimes()
expect(times["900001"] == 600, "the latest of the book's files: " .. tostring(times["900001"]))
expect(times["900002"] == 700, "a book kept in its own folder")
expect(times["900003"] == nil and times["9000011"] == nil, "no history, and no prefix mix-up")

host.settings.get = function(_self, key, default) if key == "books" then return records end return default end
local snapshot = host:getAppShelfSnapshot()
local by_id = {}
for _i, book in ipairs(snapshot.books) do by_id[book.bookId] = book end
expect(by_id["900001"].localReadTime == 600 and by_id["900001"].localPercent == 37, "read here, 37%")
expect(by_id["900002"].localReadTime == 700 and by_id["900002"].localPercent == 80, "own folder, 80%")
expect(by_id["900003"].localPercent == nil, "files gone: no progress shown")
expect(by_id["900004"].localReadTime == nil and by_id["900004"].localPercent == nil, "never here")
expect(by_id["900002"].finishReading == 1 and by_id["900001"].finishReading == nil, "读完 chosen here shows on the shelf")
expect(snapshot.mp_subscribed[1].localReadTime == 650, "a followed account opened here counts as read here")

-- Without KOReader's history nothing breaks.
history.hist = nil
expect(next(host:appLocalReadTimes()) == nil, "no history")
print(("app_shelf_local_spec: %d checks"):format(checks))
