--[[--
Background cover thumbnails for App views.

request(books, on_update) fetches the covers of `books` that are not cached yet,
one at a time in a BackgroundWorker subprocess (download + thumbnail), and calls
on_update() every few finished covers and at the end of the batch. A newer
request() supersedes the previous batch; a job already running is allowed to
finish (it still fills the cache).
]]

local BackgroundWorker = require("airead.lib.background_worker")
local CoverCache = require("airead.lib.cover_cache")
local logger = require("airead.lib.logger")

local UPDATE_EVERY = 6

local CoverLoader = {}
CoverLoader.__index = CoverLoader

-- opts: { settings, client, temp_dir, is_online = function() -> bool }
function CoverLoader:new(opts)
    return setmetatable({
        cache = opts.cache or CoverCache:new(opts.settings),
        client = opts.client,
        worker = opts.worker or BackgroundWorker:new{ temp_dir = opts.temp_dir },
        is_online = opts.is_online or function() return false end,
        generation = 0,
    }, self)
end

--- HTTPS cover URL of a book (public-account avatars come as http://wx.qlogo.cn).
function CoverLoader.coverUrl(book)
    local cover = type(book) == "table" and book.cover or nil
    if type(cover) ~= "string" then return nil end
    if cover:match("^https://") then return cover end
    if cover:match("^http://wx%.qlogo%.cn/") then return "https://" .. cover:sub(#"http://" + 1) end
    return nil
end

function CoverLoader:pathFor(book)
    if not CoverLoader.coverUrl(book) then return nil end
    return self.cache:pathFor(book)
end

function CoverLoader:request(books, on_update)
    local online = self.is_online()
    local missing = {}
    for _i, book in ipairs(books or {}) do
        if CoverLoader.coverUrl(book) and not self.cache:pathFor(book)
            and (online or self.cache:sourcePathFor(book)) then
            missing[#missing + 1] = book
        end
    end
    if #missing == 0 then return 0 end
    self.generation = self.generation + 1
    local generation = self.generation
    local index, finished_since_update, changed = 0, 0, false

    local function notify()
        if changed and on_update and generation == self.generation then
            changed = false
            finished_since_update = 0
            on_update()
        end
    end

    local next_one
    next_one = function()
        if generation ~= self.generation then return end
        index = index + 1
        local book = missing[index]
        if not book then
            notify()
            return
        end
        local url = CoverLoader.coverUrl(book)
        local started = self.worker:start{
            kind = "app_cover",
            queue = true,
            timeout = 30,
            task = function()
                local ok, path = pcall(self.cache.thumbnailFromCached, self.cache, book)
                if not (ok and path) and online then
                    local data = self.client:get_binary(url, {
                        skip_cookie = true, persist_response_cookies = false, timeout = { 8, 12 },
                    })
                    path = self.cache:store(book, data)
                end
                return { stored = path ~= nil }
            end,
            on_done = function(result)
                if type(result) == "table" and result.ok and type(result.value) == "table"
                    and result.value.stored then
                    changed = true
                    finished_since_update = finished_since_update + 1
                elseif type(result) == "table" and not result.cancelled then
                    logger.warn("app cover fetch failed:", tostring(result.error))
                end
                if finished_since_update >= UPDATE_EVERY then notify() end
                next_one()
            end,
        }
        if not started then
            logger.warn("app cover worker unavailable")
            notify()
        end
    end
    next_one()
    return #missing
end

--- Stop delivering updates for the current batch (e.g. the view closed).
function CoverLoader:cancel()
    self.generation = self.generation + 1
end

return CoverLoader
