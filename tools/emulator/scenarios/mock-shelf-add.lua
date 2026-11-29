-- Scenario (MOCK profile): 加入书架 on the book detail page of a store-only book (900101,
-- not on the mock shelf until added) with a real tap; the button turns into 已在书架 and
-- the book shows on the 书架 tab.
local dev = ...
local Event = require("ui/event")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
assert(dev.plugin().settings.mock_endpoint, "mock-shelf-add must run in the mock profile")
local STORE_BOOK = { bookId = "900101", title = "书城新书 · 加入书架测试", author = "测试作者" }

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
local function tap_label(shell, text)
    local widget = find(shell, function(w) return w.onTapApp and w.dimen and has_text(w, text) end)[1]
    assert(widget, "no tappable labelled " .. text)
    local d = widget.dimen
    gesture("tap", d.x + math.floor(d.w / 2), d.y + math.floor(d.h / 2))
end

local app
dev.run{
    {0.2, function()
        local ReaderUI = require("apps/reader/readerui")
        if ReaderUI.instance then ReaderUI.instance:onHome() end
    end},
    {2.5, function()
        app = dev.plugin()
        app:openWeReaderApp("store")
        app.app_shell:push(require("airead.ui.app.book_page"):new(app, STORE_BOOK))
    end},
    {3, function()
        dev.log("SHELFADD before on_shelf=" .. tostring(app:appBookOnShelf(STORE_BOOK.bookId)),
            "button=" .. tostring(has_text(app.app_shell, "加入书架")))
        dev.shot("shelf-add-before")
        tap_label(app.app_shell, "加入书架")
    end},
    {1, function() dev.shot("shelf-add-toast") end},
    {3, function()
        dev.log("SHELFADD after on_shelf=" .. tostring(app:appBookOnShelf(STORE_BOOK.bookId)),
            "button=" .. tostring(has_text(app.app_shell, "已在书架")))
        dev.shot("shelf-add-after")
        app.app_shell:pop()
        app.app_shell:switchTab("shelf")
    end},
    {2, function()
        local view = app.app_shell:currentView()
        local found = false
        for _i, tile in ipairs(view:data().tiles) do
            if tile.book and tostring(tile.book.bookId) == STORE_BOOK.bookId then found = true end
        end
        dev.log("SHELFADD shelf tab has book=" .. tostring(found))
        dev.shot("shelf-add-shelf")
        app.app_shell:close()
        dev.done()
    end},
}
