-- 书架 tab: the cover grid follows the shelf snapshot. A refreshed snapshot (e.g. after
-- 加入书架 on a store book page) rebuilds the tiles without tapping 刷新.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end
for _i, name in ipairs({ "ui/widget/container/centercontainer", "ui/widget/container/leftcontainer",
    "ui/widget/container/rightcontainer", "ui/widget/overlapgroup", "ui/geometry",
    "ui/widget/horizontalgroup", "ui/widget/horizontalspan", "ui/widget/verticalgroup", "ui/widget/verticalspan",
    "airead.ui.app.widgets", "airead.ui.app.book_widgets" }) do
    package.preload[name] = function() return {} end
end
package.preload["airead.lib.i18n"] = function() return { tr = function(text) return text end } end
package.preload["airead.ui.app.theme"] = function() return { px = function(value) return value end } end
package.preload["ffi/util"] = function() return { template = function(text) return text end } end

local ShelfTab = require("airead.ui.app.shelf_tab")
local snapshot = { books = { { bookId = "1", title = "A" } }, archives = {} }
local tab = ShelfTab:new({ getAppShelfSnapshot = function() return snapshot end })
expect(#tab:data().tiles == 1, "initial tiles")
expect(tab:data() == tab:data(), "model kept while the snapshot is unchanged")
snapshot = { books = { { bookId = "1", title = "A" }, { bookId = "2", title = "B" } }, archives = {} }
expect(#tab:data().tiles == 2, "a refreshed snapshot rebuilds the tiles")
print(("app_shelf_tab_spec: %d checks"):format(checks))
