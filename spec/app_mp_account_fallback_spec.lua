-- A 公众号's article page when the e-ink list (/mp/chapters) asks for verification (-2041): the rows
-- loaded earlier plus the account's recent articles from the followed feed, with a short note; no
-- error code is shown, and the list is not asked again for a while.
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
package.preload["airead.lib.eink_client"] = function()
    return { is_verify_error = function(err) return tostring(err):find("verification", 1, true) ~= nil end }
end

local App = require("airead.ui.app_controller")

local requests, extras = {}, {}
local chapters_reply = { data = { { reviewId = "MP_WXS_1_a", createTime = 300, mpInfo = { title = "第一篇" } } } }
local verify = false
local feed = {
    { lists = { { bookId = "MP_WXS_1", reviewId = "MP_WXS_1_b", title = "动态里的", updateTime = 400,
        url = "https://mp.weixin.qq.com/s/b", idx = 1 } }, hasMore = 0 },
}
local eink = {
    request = function(_self, _method, path, query)
        requests[#requests + 1] = path
        if path == "/mp/chapters" then
            if verify then error("verification needed: HTTP 499 (-2041)", 0) end
            return chapters_reply
        end
        if path == "/mp/list" then return feed[query.maxIdx and 2 or 1] or { lists = {} } end
        error("unexpected " .. path)
    end,
}
local host = setmetatable({
    runOnlineTask = function(_self, _label, task) task() return true end,
    einkClient = function() return eink end,
    library_db = {
        cacheShelfExtra = function(_self, name, value) extras[name] = value return true end,
        getShelfExtra = function(_self, name) return extras[name] end,
    },
}, { __index = App })
local book = { bookId = "MP_WXS_1", title = "某公众号" }

local function load(state)
    local result, message
    host:loadAppAccountArticles(book, state, function(value, err) result, message = value, err end)
    return result, message
end
local function count(path)
    local n = 0
    for _i, value in ipairs(requests) do if value == path then n = n + 1 end end
    return n
end

-- Normal: the list comes from /mp/chapters and is kept for later.
local list = load(nil)
expect(list and #list.rows == 1 and list.rows[1].review_id == "MP_WXS_1_a" and not list.note, "the account's list")
expect(extras["mp_articles:MP_WXS_1"] and #extras["mp_articles:MP_WXS_1"].rows == 1, "kept for later")

-- Verification asked: the kept rows and the feed's rows, newest first, with a note.
verify = true
local fallback, message = load(nil)
expect(fallback and message == nil, "no error")
expect(#fallback.rows == 2 and fallback.rows[1].review_id == "MP_WXS_1_b" and fallback.rows[2].review_id == "MP_WXS_1_a",
    "feed and kept rows together")
expect(fallback.more == false and fallback.note == "Only recent articles can be shown for now", "a short note")

-- For a while the list is not asked again (asking only prolongs the check).
local chapters_before = count("/mp/chapters")
fallback = load(nil)
expect(count("/mp/chapters") == chapters_before and fallback and #fallback.rows == 2, "the feed stands in")

-- Turning to a next page meanwhile: the shown list stays, without more pages.
local shown = { rows = list.rows, offset = 1, more = true }
local next_part = load(shown)
expect(next_part and #next_part.rows == 1 and next_part.more == false, "no further pages for now")

-- Nothing kept and nothing in the feed: a plain message, no error code.
extras = {}
feed = { { lists = {}, hasMore = 0 } }
local nothing
nothing, message = load(nil)
expect(nothing == nil and message == "WeRead is limiting public-account article lists for now. Please try again later.",
    tostring(message))
expect(not tostring(message):find("2041", 1, true), "no error code for the reader")
print(("app_mp_account_fallback_spec: %d checks"):format(checks))
