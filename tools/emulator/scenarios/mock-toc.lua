-- Scenario (MOCK profile): the reader's 目录 page with real taps.
--   chapter files (book 900012, chapters 4-5 nested under 3): ● on the open chapter, ∨
--   collapses chapter 3, 搜索目录 filters, the current entry goes back to the chapter start
--   (return pill), another entry opens that chapter;
--   full-book file (900025, downloaded by mock-shelf-select): KOReader's TOC, jump + pill.
local dev = ...
local Event = require("ui/event")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
assert(dev.plugin().settings.mock_endpoint, "mock-toc must run in the mock profile")
local CHAPTER_BOOK, FULL_BOOK = "900012", "900025"

local function reader_plugin()
    local ReaderUI = require("apps/reader/readerui")
    return ReaderUI.instance and ReaderUI.instance.airead
end
local function gesture(kind, x, y)
    UIManager:sendEvent(Event:new("Gesture", {
        ges = kind, pos = Geom:new{ x = x, y = y, w = 0, h = 0 }, time = require("ui/time").now(),
    }))
end
local function tap(widget)
    local d = widget.dimen
    gesture("tap", d.x + math.floor(d.w / 2), d.y + math.floor(d.h / 2))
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
local function tappable_with(shell, text)
    return find(shell, function(w) return w.onTapApp and w.dimen and has_text(w, text) end)[1]
end
local function open_book(id)
    local app = dev.plugin()
    for _i, book in ipairs(app:getAppShelfSnapshot().books) do
        if tostring(book.bookId) == id then app:appStartReading(book) end
    end
end
local function rows_text(view)
    local list = {}
    for _i, row in ipairs(require("airead.lib.app.toc_model").rows(view.entries,
        { collapsed = view.collapsed, keyword = view.keyword })) do
        list[#list + 1] = row.index .. (row.has_children and (row.expanded and "v" or ">") or "")
            .. (row.entry.current and "*" or "")
    end
    return table.concat(list, ",")
end

local shell, view
local function open_toc()
    shell = reader_plugin():chromeShowToc()
    view = shell:currentView()
end

dev.run{
    {0.2, function()
        local current = reader_plugin()
        if current then current.ui:onHome() end
    end},
    {2, function() open_book(CHAPTER_BOOK) end},
    {8, function()
        local plugin = reader_plugin()
        plugin:appOpenChapterNow(plugin:chromeBook(), plugin:ensureChaptersLoaded(plugin:chromeBook())[4])
    end},
    {6, function()
        local plugin = reader_plugin()
        plugin.ui:handleEvent(Event:new("GotoPage", 3))
        plugin.ui.link.location_stack = {}
        open_toc()
    end},
    {1.5, function()
        dev.log("TOC chapters rows=" .. rows_text(view), "title=" .. reader_plugin():weReadTocTitle())
        dev.shot("toc-chapters")
        -- The ∨ gutter of the expanded chapter (a tappable holding the chevron-down icon).
        local chevron = find(shell, function(w)
            return w.onTapApp and w.dimen and #find(w, function(icon)
                return type(icon.file) == "string" and icon.file:match("chevron%-down%.svg$") ~= nil
            end) > 0
        end)[1]
        tap(chevron)
    end},
    {1.5, function()
        dev.log("TOC collapsed rows=" .. rows_text(view))
        dev.shot("toc-collapsed")
        tap(tappable_with(shell, "搜索目录"))
    end},
    {1.5, function()
        local dialog
        for _i, window in ipairs(UIManager._window_stack) do
            if window.widget.getInputText then dialog = window.widget end
        end
        dialog:setInputText("海边")
        local button = find(dialog, function(w) return w.text == "搜索" and w.callback and w.dimen end)[1]
        tap(button)
    end},
    {1.5, function()
        dev.log("TOC search rows=" .. rows_text(view), "keyword=" .. tostring(view.keyword))
        dev.shot("toc-search")
        -- The open chapter: back to its start, with the return pill.
        tap(find(shell, function(w) return w.onTapApp and w.dimen and has_text(w, "● 第4章 海边的夜晚") end)[1])
    end},
    {2, function()
        local plugin = reader_plugin()
        dev.log("TOC current entry: page=" .. plugin.ui:getCurrentPage(),
            "pill=" .. tostring(plugin:chromeReturnState() ~= nil))
        open_toc()
    end},
    {1.5, function() tap(tappable_with(shell, "第6章 归途")) end},
    {8, function()
        dev.log("TOC other entry: chapter=" .. tostring(reader_plugin():chromeChapterUid()))
        reader_plugin().ui:onHome()
    end},
    {2, function() open_book(FULL_BOOK) end},
    {8, function()
        local plugin = reader_plugin()
        local context = plugin:chromeChapterContext()
        dev.log("TOC full book=" .. tostring(context and context.full_book))
        plugin.ui:handleEvent(Event:new("GotoPage", 1))
        plugin.ui.link.location_stack = {}
        open_toc()
    end},
    {1.5, function()
        dev.log("TOC full rows=" .. rows_text(view))
        dev.shot("toc-fullbook")
        tap(tappable_with(shell, "第5章 重逢"))
    end},
    {2, function()
        local plugin = reader_plugin()
        local toc = plugin.ui.toc
        local index = toc:getTocIndexByPage(plugin.ui:getCurrentPage())
        dev.log("TOC full jump: page=" .. plugin.ui:getCurrentPage(), "entry=" .. tostring(index and toc.toc[index].title),
            "pill=" .. tostring(plugin:chromeReturnState() ~= nil))
        dev.shot("toc-fullbook-jump")
        plugin.ui:onHome()
        dev.done()
    end},
}
