-- Scenario (MOCK profile): 书城 search with real taps: the search bar asks for a keyword,
-- results show without numbers (cover, title, author), a result opens the book page, and
-- the results page's own search box searches again.
local dev = ...
local Event = require("ui/event")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
assert(dev.plugin().settings.mock_endpoint, "mock-search must run in the mock profile")

local function gesture(kind, x, y)
    UIManager:sendEvent(Event:new("Gesture", {
        ges = kind, pos = Geom:new{ x = x, y = y, w = 0, h = 0 }, time = require("ui/time").now(),
    }))
end
local function find(widget, match, out)
    out = out or {}
    if type(widget) ~= "table" then return out end
    if match(widget) then out[#out + 1] = widget end
    for index = 1, #widget do find(widget[index], match, out) end
    return out
end
local function has_text(widget, text)
    return #find(widget, function(w) return w.text == text end) > 0
end
local function tap(widget)
    local d = widget.dimen
    gesture("tap", d.x + math.floor(d.w / 2), d.y + math.floor(d.h / 2))
end
local function tappable_with(root, text)
    return find(root, function(w) return (w.onTapApp or w.callback) and w.dimen and (w.text == text or has_text(w, text)) end)[1]
end
local function search_for(keyword)
    local dialog
    for index = #UIManager._window_stack, 1, -1 do
        local widget = UIManager._window_stack[index].widget
        if widget.getInputText then dialog = widget break end
    end
    dialog:setInputText(keyword)
    tap(find(dialog, function(w) return w.text == "搜索" and w.callback and w.dimen end)[1])
end

local app, view
dev.run{
    {0.2, function()
        local ReaderUI = require("apps/reader/readerui")
        if ReaderUI.instance then ReaderUI.instance:onHome() end
    end},
    {2.5, function()
        app = dev.plugin()
        app:openWeReaderApp("store")
    end},
    {2, function() tap(tappable_with(app.app_shell, "搜索")) end},
    {1.5, function() search_for("合成读物") end},
    {3, function()
        view = app.app_shell:currentView()
        dev.log("SEARCH keyword=" .. tostring(view.keyword), "items=" .. #view.items, "pages=" .. view:pageCount(),
            "numbered=" .. tostring(view.numbered))
        dev.shot("search-results")
        tap(tappable_with(app.app_shell, "合成读物 02：用于长标题与分页验证"))
    end},
    {2.5, function()
        local current = app.app_shell:currentView()
        dev.log("SEARCH opened book=" .. tostring(current.book and current.book.bookId))
        dev.shot("search-book")
        app.app_shell:pop()
    end},
    {1.5, function() tap(tappable_with(app.app_shell, "合成读物")) end},
    {1.5, function() search_for("加入书架测试") end},
    {3, function()
        dev.log("SEARCH again keyword=" .. tostring(view.keyword), "items=" .. #view.items,
            "first=" .. tostring(view.items[1] and view.items[1].title))
        dev.shot("search-again")
        app.app_shell:close()
        dev.done()
    end},
}
