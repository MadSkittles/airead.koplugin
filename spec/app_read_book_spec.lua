-- Books you are reading (书架, 书城「最近阅读」) open for reading at once, as in the closed-source
-- App; 公众号 open their article list. The details page stays for books found in the store.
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
    return { tr = function(text) return text end, T = function(text) return text end }
end
package.preload["airead.lib.content"] = function() return {} end
package.preload["airead.ui.app.book_page"] = function()
    return { new = function(_self, _host, book) return { book = book } end }
end
package.preload["airead.lib.logger"] = function()
    return { info = function() end, warn = function() end, err = function() end, dbg = function() end }
end

local App = require("airead.ui.app_controller")
local calls = {}
local host = setmetatable({
    appStartReading = function(_self, book) calls[#calls + 1] = "read " .. book.bookId end,
    showAppMpAccount = function(_self, book) calls[#calls + 1] = "account " .. book.bookId end,
    app_shell = { push = function() calls[#calls + 1] = "details page" end },
}, { __index = App })

host:appReadBook({ bookId = "900001" })
expect(calls[1] == "read 900001" and #calls == 1, "a WeRead book starts reading without its details page")
host:appReadBook({ bookId = "MP_WXS_123" })
expect(calls[2] == "account MP_WXS_123", "a 公众号 opens its article list")
host:appReadBook({})
host:appReadBook(nil)
expect(#calls == 2, "nothing happens without a book id")

-- The details page is still one call away (long press, store lists).
host:appOpenBook({ bookId = "900002" })
expect(calls[3] == "details page", "appOpenBook keeps showing the details page")
print(("app_read_book_spec: %d checks"):format(checks))
