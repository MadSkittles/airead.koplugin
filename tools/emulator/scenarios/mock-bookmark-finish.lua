-- Scenario (MOCK profile): a corner-hold page bookmark is sent to the mock (which checks the
-- start offset) and removed again; in the last chapter the progress panel offers 标记读完,
-- which the shelf then shows. Real gestures for the corner hold and the panel button.
local dev = ...
local Device = require("device")
local Event = require("ui/event")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
assert(dev.plugin().settings.mock_endpoint, "mock-bookmark-finish must run in the mock profile")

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

local sw, sh = Device.screen:getWidth(), Device.screen:getHeight()
local plugin, book
local function remote_count()
    local count = 0
    for _key in pairs(plugin:weReadAnnotationStore():list(book, "remote_bookmark")) do count = count + 1 end
    return count
end

dev.run{
    {0.2, function()
        if reader_plugin() then return end
        local app = dev.plugin()
        app:appStartReading(app:getAppShelfSnapshot().books[1])
    end},
    {6, function()
        plugin = reader_plugin()
        book = tostring(plugin._chrome_book_id)
        plugin.ui:handleEvent(Event:new("GotoPage", 2))
        dev.log("BMSYNC start: remote=" .. remote_count(), "page text="
            .. tostring((plugin:chromePageText() or ""):sub(1, 30)))
        gesture("hold", sw - 15, sh - 15)
    end},
    {0.5, function() gesture("hold_release", sw - 15, sh - 15) end},
    {2.5, function()
        dev.log("BMSYNC after add: remote=" .. remote_count(), "pending=" .. #plugin:weReadWriteQueue():pending(book))
        gesture("hold", sw - 15, sh - 15)
    end},
    {0.5, function() gesture("hold_release", sw - 15, sh - 15) end},
    {2.5, function()
        dev.log("BMSYNC after remove: remote=" .. remote_count(), "pending=" .. #plugin:weReadWriteQueue():pending(book))
        local record = plugin:chromeBook()
        local chapters = plugin:ensureChaptersLoaded(record)
        plugin:appOpenChapterNow(record, chapters[#chapters])
    end},
    {8, function()
        plugin = reader_plugin()
        dev.log("BMSYNC last chapter: " .. tostring(plugin:chromeChapterUid()), "offer="
            .. tostring(plugin:chromeState().last_chapter))
        plugin:showWeReadReaderToolbar("progress")
    end},
    {1.5, function()
        dev.shot("finish-panel")
        local list = tappables(plugin._chrome_toolbar)
        -- 标记读完 is the last pill of the progress panel, before the six toolbar cells.
        local pill = list[#list - 6]
        local d = pill.dimen
        gesture("tap", d.x + math.floor(d.w / 2), d.y + math.floor(d.h / 2))
    end},
    {2.5, function()
        local ok, shelf = pcall(plugin.client.gateway, plugin.client, "/shelf/sync", {})
        local finished
        for _i, b in ipairs(ok and shelf.books or {}) do
            if tostring(b.bookId) == book then finished = b.finishReading end
        end
        dev.log("BMSYNC shelf finishReading=" .. tostring(finished), "local=" .. tostring(plugin:chromeBook().finish_reading))
        plugin:showWeReadReaderToolbar("progress")
    end},
    {1.5, function()
        dev.shot("finish-panel-done")
        -- Undo so the mock profile stays as it was.
        plugin:chromeToggleFinished()
        if plugin._chrome_toolbar then plugin._chrome_toolbar:close() end
    end},
    {2, function() dev.done() end},
}
