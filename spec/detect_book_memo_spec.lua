-- detectWeReadBook (the open file's WeRead book) is asked by 13 callers, at every book open,
-- report tick and top-bar repaint; each answer read and decoded every book record from disk.
-- It is now worked out once per file until the book records change.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

package.preload["airead.lib.content"] = function()
    return { book_resolved_dir = function(_settings, _id, book) return book.cache_dir end }
end
package.preload["airead.lib.logger"] = function()
    return { scoped = function() return { warn = function() end, info = function() end } end }
end
package.preload["airead.lib.protocol"] = function() return { is_mp_book = function() return false end } end
package.preload["ui/uimanager"] = function() return {} end
package.preload["airead.lib.plugin_util"] = function()
    return { tr = function(text) return text end, T = function(text) return text end,
        display_error = tostring, file_exists = function() return false end, log_error = tostring }
end

local Lifecycle = require("airead.lib.reader_lifecycle")
local loads = 0
local settings = {
    cache_dir = "/cache",
    get = function(_self, key)
        if key == "books" then
            loads = loads + 1
            return { ["900001"] = { cache_dir = "/cache/900001" } }
        end
    end,
}
local host = { settings = settings, ui = { document = { file = "/cache/900001/c1.epub" } } }
for key, value in pairs(Lifecycle) do host[key] = value end

expect(host:detectWeReadBook() == "900001" and loads == 1, "found")
expect(host:detectWeReadBook() == "900001" and loads == 1, "asked again: no record read")

-- The records changed (a save): worked out again.
settings.books_generation = (settings.books_generation or 0) + 1
expect(host:detectWeReadBook() == "900001" and loads == 2, "after a save")

-- Another file: worked out for it.
host.ui.document.file = "/books/local.epub"
expect(host:detectWeReadBook() == nil and loads == 3, "a local book is not WeRead")
expect(host:detectWeReadBook() == nil and loads == 3, "that answer is kept too")
host.ui.document = nil
expect(host:detectWeReadBook() == nil, "no document")
print(("detect_book_memo_spec: %d checks"):format(checks))
