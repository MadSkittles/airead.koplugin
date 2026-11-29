-- Paging of the public-account article list (GET /web/mp/articles).
-- Run from the repo root with:
--   luajit spec/mp_articles_pages_spec.lua
package.path = "./?.lua;" .. package.path
local Content = require("airead.lib.content")

local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local function group(id)
    return { createTime = id, subReviews = { { reviewId = "MP_" .. id, review = { reviewId = "MP_" .. id,
        mpInfo = { title = "文章 " .. id } } } } }
end
local function pages(...)
    local list = { ... }
    local asked = {}
    return function(offset)
        asked[#asked + 1] = offset
        local page = list[#asked]
        if page == "error" then return nil, -2041 end
        local reviews = {}
        for _i, id in ipairs(page or {}) do reviews[#reviews + 1] = group(id) end
        return { reviews = reviews, synckey = 1 }
    end, asked
end

-- offset is the number of article groups already loaded (as the Web reader sends it).
local fetch, asked = pages({ 1, 2, 3 }, { 4, 5 }, {})
local merged = assert(Content.collect_mp_article_pages(fetch, 10))
expect(#merged.reviews == 5, "all groups merged")
expect(table.concat(asked, ",") == "0,3,5", "offsets: groups loaded so far")
expect(#Content.parse_mp_articles(merged) == 5, "parsed articles")

-- A server that ignores offset returns page one again: stop instead of duplicating it.
fetch, asked = pages({ 1, 2 }, { 1, 2 }, { 1, 2 })
merged = assert(Content.collect_mp_article_pages(fetch, 10))
expect(#merged.reviews == 2 and #asked == 2, "repeated page ends paging")

-- Bounded, and a failure after the first page keeps what was loaded.
fetch, asked = pages({ 1 }, { 2 }, { 3 }, { 4 })
merged = assert(Content.collect_mp_article_pages(fetch, 3))
expect(#merged.reviews == 3 and #asked == 3, "page limit")
fetch = pages({ 1, 2 }, "error")
merged = assert(Content.collect_mp_article_pages(fetch, 10))
expect(#merged.reviews == 2, "later failure keeps loaded pages")
local none, code = Content.collect_mp_article_pages(pages("error"), 10)
expect(none == nil and code == -2041, "first page failure passes the error code on")

-- The request carries offset (not maxIdx/count).
package.preload["ltn12"] = function() return { source = { string = function() end } } end
package.preload["socketutil"] = function()
    return { set_timeout = function() end, reset_timeout = function() end, table_sink = function() end }
end
package.preload["socket.http"] = function() return { request = function() error("no network in specs") end } end
package.preload["logger"] = function()
    local quiet = function() end
    return { dbg = quiet, info = quiet, warn = quiet, err = quiet }
end
local Client = require("airead.lib.client")
local client = Client:new({ get = function(_self, _key, default) return default end, mock_endpoint = nil })
local requested
client.request = function(_self, opts)
    requested = opts.url
    return '{"reviews":[]}', 200, {}
end
client.decode_http_json = function() return { reviews = {} } end
client:get_mp_articles("MP_WXS_1", 7)
expect(requested == "https://weread.qq.com/web/mp/articles?bookId=MP_WXS_1&offset=7", "offset query: " .. tostring(requested))
print(("mp_articles_pages_spec: %d checks"):format(checks))
