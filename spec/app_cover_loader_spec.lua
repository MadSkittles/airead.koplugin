-- Missing App covers are fetched a few per subprocess, not one subprocess per cover: each start
-- forks the whole KOReader process after a full GC on the UI thread, and a first shelf of 70
-- books started 70 of them. The shelf still repaints after each batch.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

package.preload["airead.lib.background_worker"] = function() return { new = function() return {} end } end
package.preload["airead.lib.cover_cache"] = function() return { new = function() return {} end } end
package.preload["airead.lib.logger"] = function() return { warn = function() end } end

local CoverLoader = require("airead.ui.app.cover_loader")

local jobs, fetched, stored = {}, {}, {}
local worker = {
    start = function(_self, options)
        jobs[#jobs + 1] = options
        return true
    end,
}
local cache = {
    pathFor = function(_self, book) return stored[book.bookId] end,
    sourcePathFor = function() return nil end,
    thumbnailFromCached = function() return nil end,
    store = function(_self, book, data)
        stored[book.bookId] = "/covers/" .. book.bookId .. ".png"
        return data and stored[book.bookId] or nil
    end,
}
local client = {
    get_binary = function(_self, url)
        fetched[#fetched + 1] = url
        if url:find("broken", 1, true) then error("HTTP 404") end
        return "png"
    end,
}
local loader = CoverLoader:new{ cache = cache, worker = worker, client = client, is_online = function() return true end }

local books = {}
for n = 1, 13 do books[n] = { bookId = tostring(n), cover = "https://cover/" .. n .. ".jpg" } end
books[2].cover = "https://cover/broken.jpg"
local updates = 0
expect(loader:request(books, function() updates = updates + 1 end) == 13, "13 covers missing")
expect(#jobs == 1, "one subprocess at a time")

-- The first job fetches six covers in one child (a broken one does not stop the rest).
local first = jobs[1]
local value = first.task()
expect(#fetched == 6 and value.stored == 5, "six fetched in one child, five stored: " .. tostring(value.stored))
expect(first.timeout >= 6 * 12, "a timeout for all six")
first.on_done({ ok = true, value = value })
expect(updates == 1, "the shelf repaints after the batch")
expect(#jobs == 2, "the next batch starts")

jobs[2].on_done({ ok = true, value = jobs[2].task() })
expect(#jobs == 3, "then the last one")
local last = jobs[3].task()
expect(#fetched == 13 and last.stored == 1, "the 13th cover alone")
jobs[3].on_done({ ok = true, value = last })
expect(updates == 3 and #jobs == 3, "repainted after each batch, nothing more to start")

-- A cover that failed is not asked for again for a while (it would be fetched at every render).
jobs = {}
expect(loader:request(books, function() end) == 0 and #jobs == 0, "the broken cover waits")
loader.now = function() return os.time() + 31 * 60 end
expect(loader:request(books, function() end) == 1, "and is tried again later")
loader.now = os.time

-- A newer request supersedes the batch: its results come back without repainting.
fetched, jobs, stored, updates = {}, {}, {}, 0
loader:request(books, function() updates = updates + 1 end)
loader:cancel()
jobs[1].on_done({ ok = true, value = jobs[1].task() })
expect(updates == 0 and #jobs == 1, "a cancelled batch stops")
print(("app_cover_loader_spec: %d checks"):format(checks))
