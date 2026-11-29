-- Scenario (MOCK profile, rich book 900002): 热门划线 card taps (real gestures) jump to the
-- passage in this chapter (return pill shows), and to a passage in another chapter (the
-- chapter opens first, then the jump happens).
local dev = ...
local Event = require("ui/event")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
assert(dev.plugin().settings.mock_endpoint, "mock-jump must run in the mock profile")
local RICH_BOOK = "900002"

local function reader_plugin()
    local ReaderUI = require("apps/reader/readerui")
    return ReaderUI.instance and ReaderUI.instance.airead
end
local function gesture(kind, x, y)
    UIManager:sendEvent(Event:new("Gesture", {
        ges = kind, pos = Geom:new{ x = x, y = y, w = 0, h = 0 }, time = require("ui/time").now(),
    }))
end
local function tappables(widget, out)
    out = out or {}
    if type(widget) ~= "table" then return out end
    if widget.onTapApp and widget.dimen then out[#out + 1] = widget end
    for index = 1, #widget do tappables(widget[index], out) end
    return out
end

local shell
local function open_hot()
    local plugin = reader_plugin()
    shell = plugin:chromeShowDiscover()
    plugin:showHotHighlights(shell)
end
-- Tap the card of the first hot highlight in `uid` (paging the list when needed).
local function tap_card(uid)
    local view = shell:currentView()
    for index, item in ipairs(view.hot.items) do
        if tonumber(item.chapter_uid) == uid then
            view:setPage(math.floor((index - 1) / 4) + 1)
            shell:refresh()
            UIManager:scheduleIn(0.5, function()
                local cards = tappables(shell)
                local d = cards[(index - 1) % 4 + 1].dimen
                gesture("tap", d.x + math.floor(d.w / 2), d.y + math.floor(d.h / 2))
            end)
            return item.text
        end
    end
end

local wanted
dev.run{
    {0.2, function()
        local current = reader_plugin()
        if current and current._chrome_book_id == RICH_BOOK then return end
        if current then current.ui:onHome() end
    end},
    {2, function()
        if reader_plugin() then return end
        local app = dev.plugin()
        for _i, book in ipairs(app:getAppShelfSnapshot().books) do
            if tostring(book.bookId) == RICH_BOOK then app:appStartReading(book) end
        end
    end},
    {8, function()
        local plugin = reader_plugin()
        plugin:appOpenChapterNow(plugin:chromeBook(), plugin:ensureChaptersLoaded(plugin:chromeBook())[1])
    end},
    {6, function()
        reader_plugin().ui:handleEvent(Event:new("GotoPage", 1))
        reader_plugin().ui.link.location_stack = {}
        open_hot()
    end},
    {2.5, function() wanted = tap_card(1) end},
    {2.5, function()
        local plugin = reader_plugin()
        local marker = wanted:match("(这是第%d+章的第%d+段)")
        dev.log("JUMP same chapter: page=" .. tostring(plugin.ui:getCurrentPage()), "pill="
            .. tostring(plugin:chromeReturnState() ~= nil), "marker=" .. tostring(marker), "on page="
            .. tostring((plugin:chromePageText() or ""):find(marker, 1, true) ~= nil))
        dev.shot("jump-same-chapter")
        open_hot()
    end},
    {2.5, function() wanted = tap_card(5) end},
    {9, function()
        local plugin = reader_plugin()
        local page_text = plugin:chromePageText() or ""
        dev.log("JUMP other chapter: chapter=" .. tostring(plugin:chromeChapterUid()), "page="
            .. tostring(plugin.ui:getCurrentPage()), "marker on page="
            .. tostring(page_text:find(wanted:match("(这是第%d+章的第%d+段)"), 1, true) ~= nil))
        dev.shot("jump-other-chapter")
        dev.done()
    end},
}
