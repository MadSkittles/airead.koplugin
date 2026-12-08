--[[--
Background cover thumbnails for App views.

request(books, on_update) fetches the covers of `books` that are not cached yet,
BATCH at a time in one BackgroundWorker subprocess (download + thumbnail), and calls
on_update() after each batch that stored a cover. Each subprocess forks the whole
KOReader process after a full GC on the UI thread, so a first shelf of 70 books no
longer starts 70 of them. A newer request() supersedes the previous one; a batch
already running is allowed to finish (it still fills the cache).
]]

local BackgroundWorker = require("airead.lib.background_worker")
local CoverCache = require("airead.lib.cover_cache")
local Diagnostics = require("airead.lib.diagnostics")
local ErrorText = require("airead.lib.error_text")
local logger = require("airead.lib.logger")

-- Covers per subprocess; the view repaints after each batch.
local BATCH = 6
-- Seconds one cover may take (the download allows 8 + 12).
local COVER_SECONDS = 15
-- A cover that failed (gone, broken) waits this long before it is fetched again.
local RETRY_AFTER_SECONDS = 30 * 60

local CoverLoader = {}
CoverLoader.__index = CoverLoader

-- opts: { settings, client, temp_dir, is_online = function() -> bool }
function CoverLoader:new(opts)
    return setmetatable({
        cache = opts.cache or CoverCache:new(opts.settings),
        client = opts.client,
        worker = opts.worker or BackgroundWorker:new{ temp_dir = opts.temp_dir },
        is_online = opts.is_online or function() return false end,
        now = opts.now or os.time,
        failed_until = {},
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
    local now = self.now()
    local missing = {}
    for _i, book in ipairs(books or {}) do
        local url = CoverLoader.coverUrl(book)
        if url and not self.cache:pathFor(book) and (self.failed_until[url] or 0) <= now
            and (online or self.cache:sourcePathFor(book)) then
            missing[#missing + 1] = book
        end
    end
    if #missing == 0 then return 0 end
    self.generation = self.generation + 1
    local generation = self.generation
    local index = 0

    -- One cover in the child: the cached source made into a thumbnail, else downloaded.
    local function fetch(book)
        local ok, path = pcall(self.cache.thumbnailFromCached, self.cache, book)
        if not (ok and path) and online then
            local data = self.client:get_binary(CoverLoader.coverUrl(book), {
                skip_cookie = true, persist_response_cookies = false, timeout = { 8, 12 },
            })
            path = self.cache:store(book, data)
        end
        return path ~= nil
    end

    local next_batch
    next_batch = function()
        if generation ~= self.generation then return end
        local batch = {}
        while #batch < BATCH and index < #missing do
            index = index + 1
            batch[#batch + 1] = missing[index]
        end
        if #batch == 0 then return end
        local started = self.worker:start{
            kind = "app_cover",
            queue = true,
            timeout = COVER_SECONDS * #batch,
            task = function()
                local stored, failures = 0, {}
                for _i, book in ipairs(batch) do
                    local ok, got = pcall(fetch, book)
                    if ok and got then
                        stored = stored + 1
                    elseif not ok then
                        failures[#failures + 1] = { url = CoverLoader.coverUrl(book), error = tostring(got) }
                    end
                end
                return { stored = stored, failures = failures }
            end,
            on_done = function(result)
                local value = type(result) == "table" and result.ok and type(result.value) == "table"
                    and result.value or nil
                if value then
                    local failed, first_error = 0, nil
                    for _i, failure in ipairs(type(value.failures) == "table" and value.failures or {}) do
                        if type(failure) == "table" and failure.url then
                            self.failed_until[failure.url] = self.now() + RETRY_AFTER_SECONDS
                            logger.warn("app cover fetch failed:", tostring(failure.error))
                            failed, first_error = failed + 1, first_error or failure.error
                        end
                    end
                    -- The diagnostics log: how many of the batch failed, and the first one's kind.
                    if failed > 0 then
                        Diagnostics.record("covers", { count = #batch, failed = failed,
                            kind = ErrorText.kind(first_error) or "error" })
                    end
                elseif type(result) == "table" and not result.cancelled then
                    logger.warn("app cover fetch failed:", tostring(result.error))
                end
                if value and (tonumber(value.stored) or 0) > 0 and on_update and generation == self.generation then
                    on_update()
                end
                next_batch()
            end,
        }
        if not started then logger.warn("app cover worker unavailable") end
    end
    next_batch()
    return #missing
end

--- Stop delivering updates for the current batch (e.g. the view closed).
function CoverLoader:cancel()
    self.generation = self.generation + 1
end

return CoverLoader
