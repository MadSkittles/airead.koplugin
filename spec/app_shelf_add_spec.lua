-- 加入书架 from the book detail page: one immediate write, a toast, then the shelf snapshot
-- is refreshed so the page shows 已在书架.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end
package.preload["airead.lib.plugin_util"] = function()
    return { tr = function(text) return text end, log_error = function(err) return tostring(err) end }
end
package.preload["airead.lib.logger"] = function()
    return { warn = function() end, info = function() end }
end
local toasts = {}
package.preload["airead.ui.app.widgets"] = function()
    return { toast = function(text) toasts[#toasts + 1] = text end }
end

local ShelfAdd = require("airead.ui.app_shelf_add")
local writes, refreshed = {}, 0
local response = { succ = 1 }
local snapshot = { books = { { bookId = "1" } } }
local host = setmetatable({
    client = {
        web_write = function(_self, path, body)
            writes[#writes + 1] = { path = path, body = body }
            return response
        end,
    },
    runOnlineTask = function(_self, _label, fn) fn(); return true end,
    getAppShelfSnapshot = function() return snapshot end,
    refreshAppShelf = function(_self, callback)
        refreshed = refreshed + 1
        snapshot.books[#snapshot.books + 1] = { bookId = "2" }
        if callback then callback(true) end -- optional, like the real refreshAppShelf
    end,
}, { __index = ShelfAdd })

expect(host:appBookOnShelf("1") and host:appBookOnShelf(1) and not host:appBookOnShelf("2"), "on shelf by id")

local result
local function remember(ok, why) result = { ok = ok, why = why } end
host:appAddToShelf({ bookId = "2" }, remember)
expect(writes[1].path == "/mp/shelf/addToShelf" and writes[1].body.bookIds[1] == "2", "write sent")
expect(result.ok and refreshed == 1 and host:appBookOnShelf("2"), "shelf refreshed after adding")
expect(toasts[#toasts] == "Added to bookshelf", "added toast")

response = { errCode = -2001 }
host:appAddToShelf({ bookId = "3" }, remember)
expect(not result.ok and result.why == "shelf_full" and toasts[#toasts] == "Your bookshelf is full", "full shelf")
expect(refreshed == 1, "no refresh after a failure")

response = { errCode = -2041 }
host:appAddToShelf({ bookId = "3" }, remember)
expect(result.why == "captcha" and toasts[#toasts] == "WeRead asks for a verification. Please try again later.",
    "captcha")

host.client.web_write = function() error("timeout") end
host:appAddToShelf({ bookId = "3" }, remember)
expect(not result.ok and result.why == "network" and toasts[#toasts] == "Could not add to bookshelf", "network error")

host.runOnlineTask = function() return false end
host:appAddToShelf({ bookId = "3" }, remember)
expect(not result.ok and result.why == "offline", "offline: nothing sent")
print(("app_shelf_add_spec: %d checks"):format(checks))
