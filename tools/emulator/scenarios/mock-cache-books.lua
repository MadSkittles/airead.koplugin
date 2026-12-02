-- Scenario (MOCK profile): 我 → 设置 → 清理缓存 → 选择书籍 with real taps: the downloaded books,
-- the largest first; tapping one chooses it, 清理 asks, and only that book is cleared. A book is
-- downloaded first (the mock long serial's first chapter) so there are at least two.
local dev = ...
local Event = require("ui/event")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
assert(dev.plugin().settings.mock_endpoint, "mock-cache-books must run in the mock profile")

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
    return find(root, function(w) return (w.onTapApp or w.callback) and w.dimen and (w.text == text or has_text(w, text)) end)
end
local function control(json)
    local http, ltn12 = require("socket.http"), require("ltn12")
    http.request{ url = dev.plugin().settings.mock_endpoint .. "/__control", method = "POST",
        source = ltn12.source.string(json),
        headers = { ["Content-Type"] = "application/json", ["Content-Length"] = tostring(#json) } }
end

local app, view, before
dev.run{
    {0.2, function()
        local ReaderUI = require("apps/reader/readerui")
        if ReaderUI.instance then ReaderUI.instance:onHome() end
    end},
    {2.5, function()
        control('{"long_book":true}')
        dev.plugin():appStartReading({ bookId = "900201", title = "长篇连载 · 章节版测试" })
    end},
    {8, function()
        local ReaderUI = require("apps/reader/readerui")
        if ReaderUI.instance then ReaderUI.instance:onHome() end
    end},
    {3, function()
        app = dev.plugin()
        before = app:appCacheBooks()
        for _i, row in ipairs(before) do
            dev.log("BOOKS row", row.book_id, row.title, row.size, tostring(row.protected))
        end
        app:openAiReadApp("me")
        app:showAppSettings()
    end},
    {1.5, function() tap(tappable_with(app.app_shell, "清理缓存")[1]) end},
    {2, function()
        dev.shot("cache-books-entry")
        tap(tappable_with(app.app_shell, "选择书籍")[1])
    end},
    {2, function()
        view = app.app_shell:currentView()
        dev.log("BOOKS page rows=", #(view.rows or {}), "pages=", view.page_count)
        dev.shot("cache-books-list")
        -- Choose the first book that can be cleared.
        for _i, row in ipairs(view.rows or {}) do
            if not row.protected then
                tap(tappable_with(app.app_shell, row.title)[1])
                break
            end
        end
    end},
    {1.5, function()
        dev.log("BOOKS chosen=", view:chosen().count, "size=", view:chosen().size)
        dev.shot("cache-books-chosen")
        tap(tappable_with(app.app_shell, "清理（1）")[1])
    end},
    {1.5, function()
        dev.shot("cache-books-confirm")
        -- The question's 清理.
        local stack = UIManager._window_stack
        local box = stack[#stack] and stack[#stack].widget
        if box and box.ok_callback then
            box.ok_callback()
            UIManager:close(box)
        end
    end},
    {2, function()
        local after = app:appCacheBooks()
        dev.log("BOOKS after: rows=", #after, "before=", #before)
        dev.shot("cache-books-after")
        app.app_shell:pop()
    end},
    {1.5, function()
        dev.shot("cache-books-back")
        dev.done()
    end},
}
