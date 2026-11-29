-- Scenario (MOCK profile): 分类内搜索. A 文学 category page (preset books: the mock has no
-- category routes) shows 「搜索 文学 的书籍」; a real tap opens the input, the keyword searches
-- inside the category (the mock keeps 文学 books for categoryId 300000), paging past the first
-- 20 results loads the rest without repeats; the same keyword in 计算机 finds nothing.
local dev = ...
local Event = require("ui/event")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
assert(dev.plugin().settings.mock_endpoint, "mock-category-search must run in the mock profile")
for name in pairs(package.loaded) do
    if name:find("^airead%.ui%.app%.") or name:find("^airead%.lib%.app%.") then package.loaded[name] = nil end
end

local function has_text(widget, text)
    if type(widget) ~= "table" then return false end
    if widget.text == text then return true end
    for index = 1, #widget do
        if has_text(widget[index], text) then return true end
    end
    return false
end

local function find_tappable(widget, text)
    if type(widget) ~= "table" then return nil end
    if widget.onTapApp and widget.dimen and has_text(widget, text) then return widget end
    for index = 1, #widget do
        local found = find_tappable(widget[index], text)
        if found then return found end
    end
end

local function tap(widget, label)
    if not widget or not widget.dimen then
        dev.log("CATSEARCH no tappable for", tostring(label))
        return
    end
    local d = widget.dimen
    UIManager:sendEvent(Event:new("Gesture", {
        ges = "tap", pos = Geom:new{ x = d.x + math.floor(d.w / 2), y = d.y + math.floor(d.h / 2), w = 0, h = 0 },
        time = require("ui/time").now(),
    }))
end

local function find_dialog()
    for index = #UIManager._window_stack, 1, -1 do
        local widget = UIManager._window_stack[index].widget
        if widget.getInputText then return widget end
    end
end

local app
local function push_category(entry)
    local page = require("airead.ui.app.category_page"):new(app, entry, false)
    page.has_more = false
    page.loadMore = function() end
    for index = 1, 6 do
        page.items[index] = { bookId = tostring(900001 + index), title = "合成读物 0" .. index, author = "测试作者",
            rating = (90 - index) .. ".5%" }
    end
    app.app_shell:push(page)
end

local function search(keyword)
    local dialog = find_dialog()
    dev.log("CATSEARCH input:", tostring(dialog ~= nil), "title=" .. tostring(dialog and dialog.title))
    if not dialog then return end
    dialog:setInputText(keyword)
    dialog.enter_callback()
end

local function results(label)
    local page = app.app_shell:currentView()
    local ids, seen, repeats = {}, {}, 0
    for _i, item in ipairs(page.items or {}) do
        if seen[item.bookId] then repeats = repeats + 1 end
        seen[item.bookId] = true
        ids[#ids + 1] = item.bookId
    end
    dev.log("CATSEARCH " .. label .. ":", "keyword=" .. tostring(page.keyword),
        "category=" .. tostring(page.category and page.category.id), "items=" .. #ids, "repeats=" .. repeats,
        "has_more=" .. tostring(page.has_more), "last_index=" .. tostring(page.last_index))
    return page
end

dev.run{
    {0.2, function()
        local ReaderUI = require("apps/reader/readerui")
        if ReaderUI.instance then ReaderUI.instance:onHome() end
    end},
    {2.5, function()
        app = dev.plugin()
        app:openWeReaderApp("store")
        push_category({ id = "300000", title = "文学" })
    end},
    {2, function()
        dev.shot("category-search-box")
        tap(find_tappable(app.app_shell, "搜索 文学 的书籍"), "搜索 文学 的书籍")
    end},
    {1.5, function() search("合成读物") end},
    {3, function()
        results("文学 page 1")
        dev.shot("category-search-results")
        local page = app.app_shell:currentView()
        page:setPage(4) -- rows 19-24: past the first 20 results
    end},
    {3, function()
        local page = results("文学 after paging")
        app.app_shell:refresh("ui")
        dev.shot("category-search-page4")
        page:setPage(5)
        app.app_shell:refresh("ui")
    end},
    {2, function()
        results("文学 last page")
        dev.shot("category-search-page5")
        app.app_shell:pop()
        app.app_shell:pop()
        push_category({ id = "700000", title = "计算机" })
    end},
    {2, function() tap(find_tappable(app.app_shell, "搜索 计算机 的书籍"), "搜索 计算机 的书籍") end},
    {1.5, function() search("合成读物") end},
    {3, function()
        results("计算机")
        dev.shot("category-search-empty")
        -- Rankings keep their own header (no search box).
        app.app_shell:pop()
        app.app_shell:pop()
        local ranking = require("airead.ui.app.category_page"):new(app, { id = "rising", title = "飙升榜", total = 50 }, true)
        ranking.has_more, ranking.loadMore = false, function() end
        app.app_shell:push(ranking)
    end},
    {2, function()
        dev.log("CATSEARCH ranking has search box:", tostring(find_tappable(app.app_shell, "搜索 飙升榜 的书籍") ~= nil))
        app.app_shell:close()
        dev.done()
    end},
}
