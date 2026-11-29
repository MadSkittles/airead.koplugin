-- Scenario (MOCK profile): open the rich mock book (900002), tap the page centre and the
-- toolbar compass (real gestures) -> 书友互动 hub -> 本章书友想法 (two pages) -> passage
-- thoughts -> thought detail -> 热门划线 -> 隐藏书友想法 (then shown again). Screenshots.
local dev = ...
local Device = require("device")
local Event = require("ui/event")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
assert(dev.plugin().settings.mock_endpoint, "mock-thoughts must run in the mock profile")
local Theme = require("airead.ui.app.theme")
local px = Theme.px
local RICH_BOOK = "900002"

local function reader_plugin()
    local ReaderUI = require("apps/reader/readerui")
    return ReaderUI.instance and ReaderUI.instance.airead
end

local function gesture(kind, x, y, direction)
    UIManager:sendEvent(Event:new("Gesture", {
        ges = kind, direction = direction, pos = Geom:new{ x = x, y = y, w = 0, h = 0 },
        time = require("ui/time").now(),
    }))
end

local function tappables(widget, out)
    out = out or {}
    if type(widget) ~= "table" then return out end
    if widget.onTapApp and widget.dimen then out[#out + 1] = widget end
    for index = 1, #widget do tappables(widget[index], out) end
    return out
end

local function tap_widget(widget)
    local d = widget.dimen
    gesture("tap", d.x + math.floor(d.w / 2), d.y + math.floor(d.h / 2))
end

local sw, sh = Device.screen:getWidth(), Device.screen:getHeight()
local shell

local function view_state(label)
    local view = shell and shell:currentView() or {}
    dev.log("THOUGHTS " .. label .. ":", "page=" .. tostring(view.page) .. "/" .. tostring(view.page_count),
        "cards=" .. tostring(view.cards and #view.cards), "items=" .. tostring(view.card and #view.card.items),
        "detail=" .. tostring(view.detail and #view.detail.comments),
        "hot=" .. tostring(view.hot and #view.hot.items), "error=" .. tostring(view.error))
end

dev.run{
    {0.2, function()
        local current = reader_plugin()
        if current and current._chrome_book_id == RICH_BOOK then return end
        if current then current.ui:onHome() end
    end},
    {2, function()
        if reader_plugin() then return end
        local plugin = dev.plugin()
        for _i, book in ipairs(plugin:getAppShelfSnapshot().books) do
            if tostring(book.bookId) == RICH_BOOK then plugin:appStartReading(book) end
        end
    end},
    {8, function()
        local plugin = reader_plugin()
        dev.log("THOUGHTS book:", tostring(plugin and plugin._chrome_book_id), "chapter:",
            tostring(plugin and plugin:chromeChapterUid()))
        -- A run that stopped after 隐藏书友想法 leaves them hidden.
        if not plugin:friendThoughtsShown() then plugin:toggleFriendThoughts(nil) end
    end},
    {2, function()
        local plugin = reader_plugin()
        local original = plugin.chromeShowDiscover
        plugin.chromeShowDiscover = function(self)
            shell = original(self)
            plugin.chromeShowDiscover = nil -- back to the class method
            return shell
        end
        gesture("tap", math.floor(sw / 2), math.floor(sh / 2)) -- page centre: toolbar
    end},
    {1.5, function()
        -- Third of six toolbar cells along the bottom edge: the compass.
        gesture("tap", math.floor(sw * 2.5 / 6), sh - math.floor(px(Theme.nav_h) / 2))
    end},
    {1.5, function()
        dev.log("THOUGHTS hub shown:", tostring(shell ~= nil))
        dev.shot("thoughts-hub")
        tap_widget(tappables(shell)[2]) -- 本章书友想法 (after 本书笔记)
    end},
    {2.5, function()
        view_state("chapter")
        dev.shot("thoughts-chapter")
        shell:nextPage()
    end},
    {1.0, function()
        view_state("chapter p2")
        dev.shot("thoughts-chapter-p2")
        shell:prevPage()
    end},
    {1.0, function() tap_widget(tappables(shell)[4]) end}, -- first card (after 3 header actions)
    {1.5, function()
        view_state("range")
        dev.shot("thoughts-range")
        tap_widget(tappables(shell)[2]) -- first thought (after 划线)
    end},
    {2.5, function()
        view_state("detail")
        dev.shot("thoughts-detail")
        shell:pop()
        shell:pop()
    end},
    {1.0, function() tap_widget(tappables(shell)[3]) end}, -- 热门划线
    {2.5, function()
        view_state("hot")
        dev.shot("thoughts-hot")
        shell:pop()
    end},
    {1.0, function() tap_widget(tappables(shell)[2]) end}, -- 隐藏书友想法
    {1.0, function()
        dev.log("THOUGHTS hidden: shell closed=" .. tostring(shell.closed), "shown="
            .. tostring(reader_plugin():friendThoughtsShown()))
        dev.shot("thoughts-hidden")
    end},
    {2.0, function()
        reader_plugin():toggleFriendThoughts(nil)
        dev.log("THOUGHTS restored: shown=" .. tostring(reader_plugin():friendThoughtsShown()))
        dev.done()
    end},
}
