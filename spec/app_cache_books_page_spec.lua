-- 清理缓存 → 选择书籍: tap books to choose them (not one with something unsynced), 全选 chooses
-- every book that can be cleared, 清理 asks and then clears exactly the chosen books.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local shown, toasts, pills = {}, {}, {}
package.preload["ui/uimanager"] = function() return { show = function(_self, widget) shown[#shown + 1] = widget end } end
package.preload["ui/widget/confirmbox"] = function() return { new = function(_self, o) return o end } end
for _i, name in ipairs({ "ui/geometry", "ui/widget/horizontalgroup", "ui/widget/container/leftcontainer",
    "ui/widget/verticalgroup", "airead.ui.app.theme" }) do
    package.preload[name] = function() return { ref = function(value) return value end, px = function(value) return value end } end
end
package.preload["airead.lib.plugin_util"] = function()
    return { tr = function(text) return text end, T = function(text, ...)
        local args = { ... }
        return (text:gsub("%%(%d)", function(index) return tostring(args[tonumber(index)]) end)) end }
end
package.preload["airead.ui.app.widgets"] = function()
    return {
        toast = function(text) toasts[#toasts + 1] = text end,
        pillButton = function(label, callback, opts) pills[#pills + 1] = { label = label, callback = callback, opts = opts } return {} end,
        text = function() return {} end, tappable = function(widget) return widget end, hspace = function() return {} end,
    }
end

local Page = require("airead.ui.app.cache_books_page")
local rows = {
    { book_id = "a", title = "雪国", size = 3000 },
    { book_id = "b", title = "边城", size = 2000, protected = true },
    { book_id = "c", title = "围城", size = 1000 },
}
local cleared
local host = {
    appCacheBooks = function() return rows end,
    clearAppCacheBooks = function(_self, ids) cleared = ids end,
}
local page = Page:new(host)
page:onShow(nil)

page:toggle(rows[2])
expect(page:chosen().count == 0 and toasts[1] == "This book has notes or reading progress not synced yet",
    "a book with something unsynced cannot be chosen")
page:toggle(rows[3])
expect(page:chosen().count == 1 and page:chosen().size == 1000, "one book chosen")
page:bottomExtra()
expect(pills[#pills].label == "Clean up (1)" and not pills[#pills].opts.disabled, "清理 shows how many")
page:toggle(rows[3])
page:bottomExtra()
expect(page:chosen().count == 0 and pills[#pills].opts.disabled, "chosen again: not any more; 清理 gray")

page:toggleAll()
expect(page:chosen().count == 2 and page:allChosen(), "全选: every book that can be cleared")
page:clear()
local confirm = shown[#shown]
expect(confirm and confirm.text == "Clear the 2 chosen books (3.91K)? Their downloads and cached notes data will be deleted.",
    tostring(confirm and confirm.text))
expect(cleared == nil, "nothing cleared before the answer")
rows = { rows[2] }
confirm.ok_callback()
expect(cleared and table.concat(cleared, ",") == "a,c", "the chosen books cleared")
expect(page:chosen().count == 0 and #page.rows == 1, "the list read again, nothing chosen")
page:toggleAll()
expect(page:chosen().count == 0 and not page:allChosen(), "全选 with nothing that can be cleared")

print(("app_cache_books_page_spec: %d checks"):format(checks))
