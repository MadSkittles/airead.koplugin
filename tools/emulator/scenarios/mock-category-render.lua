-- Scenario (MOCK profile): a ranking list (category page) still renders numbered rows after
-- the search page started sharing it. Items are preset (the mock has no category routes).
local dev = ...
assert(dev.plugin().settings.mock_endpoint, "mock-category-render must run in the mock profile")

local app, page
dev.run{
    {0.2, function()
        local ReaderUI = require("apps/reader/readerui")
        if ReaderUI.instance then ReaderUI.instance:onHome() end
    end},
    {2.5, function()
        app = dev.plugin()
        app:openWeReaderApp("store")
        page = require("airead.ui.app.category_page"):new(app, { id = "x", title = "飙升榜", total = 3 }, true)
        page.has_more = false
        page.loadMore = function() end
        for index = 1, 3 do
            page.items[index] = { bookId = tostring(900001 + index), title = "合成读物 0" .. index, author = "测试作者",
                rating = (90 - index) .. ".5%" }
        end
        app.app_shell:push(page)
    end},
    {2, function()
        local numbers = 0
        local function walk(widget)
            if type(widget) ~= "table" then return end
            if widget.text == "1" or widget.text == "2" or widget.text == "3" then numbers = numbers + 1 end
            for index = 1, #widget do walk(widget[index]) end
        end
        walk(app.app_shell)
        dev.log("CATEGORY numbered rows=" .. numbers)
        dev.shot("category-render")
        app.app_shell:close()
        dev.done()
    end},
}
