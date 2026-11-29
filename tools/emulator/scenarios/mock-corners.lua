-- Scenario (MOCK profile): 四角长按 with real taps and gestures.
--   设置 → 阅读设置 → 四角长按: set 左上角 to 添加／取消书签 through the chooser;
--   in the reader: a 1-second hold in the top-left corner toggles the bookmark, an early
--   release or a drag to another corner does nothing. The choice is reset at the end.
local dev = ...
local Device = require("device")
local Event = require("ui/event")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
assert(dev.plugin().settings.mock_endpoint, "mock-corners must run in the mock profile")
local BOOK = "900001"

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
local function tap_widget(widget)
    local d = widget.dimen
    gesture("tap", d.x + math.floor(d.w / 2), d.y + math.floor(d.h / 2))
end
local function tap_label(root, text)
    local widget = find(root, function(w) return (w.onTapApp or w.callback) and w.dimen and (w.text == text or has_text(w, text)) end)[1]
    assert(widget, "no tappable labelled " .. text)
    tap_widget(widget)
end
local function top_widget() return UIManager._window_stack[#UIManager._window_stack].widget end
local function reader_plugin()
    local ReaderUI = require("apps/reader/readerui")
    return ReaderUI.instance and ReaderUI.instance.airead
end

local app, plugin
local sw, sh = Device.screen:getWidth(), Device.screen:getHeight()
local function bookmarked()
    return plugin.ui.bookmark:isPageBookmarked(plugin.ui.document:getXPointer())
end

dev.run{
    {0.2, function()
        local current = reader_plugin()
        if current then current.ui:onHome() end
    end},
    {2.5, function()
        app = dev.plugin()
        app:openWeReaderApp("me")
        app:showAppSettings()
    end},
    {1.5, function() tap_label(app.app_shell, "阅读设置") end},
    {1.5, function() tap_label(app.app_shell, "四角长按") end},
    {1.5, function()
        dev.log("CORNERS page: " .. tostring(has_text(app.app_shell, "左上角")), "tl=" .. app:chromeCornerActions().top_left)
        dev.shot("corners-page")
        tap_label(app.app_shell, "左上角")
    end},
    {1.5, function()
        dev.shot("corners-chooser")
        tap_label(top_widget(), "添加／取消书签")
    end},
    {1.5, function()
        dev.log("CORNERS chosen tl=" .. app:chromeCornerActions().top_left,
            "row shows=" .. tostring(has_text(app.app_shell, "添加／取消书签")))
        dev.shot("corners-chosen")
        app.app_shell:close()
        for _i, book in ipairs(app:getAppShelfSnapshot().books) do
            if tostring(book.bookId) == BOOK then app:appStartReading(book) end
        end
    end},
    {6, function()
        plugin = reader_plugin()
        plugin.ui:handleEvent(Event:new("GotoPage", 2))
        if bookmarked() then plugin:chromeToggleBookmark() end
        dev.log("CORNERS start bookmarked=" .. tostring(bookmarked()))
        gesture("hold", 12, 12)
    end},
    {0.6, function() gesture("hold_release", 12, 12) end},
    {1, function()
        dev.log("CORNERS 1s hold bookmarked=" .. tostring(bookmarked()))
        gesture("hold", 12, 12)
    end},
    {0.1, function() gesture("hold_release", 12, 12) end},
    {1, function()
        dev.log("CORNERS early release bookmarked=" .. tostring(bookmarked()))
        gesture("hold", 12, 12)
    end},
    {0.7, function() gesture("hold_release", sw - 12, sh - 12) end},
    {1, function()
        dev.log("CORNERS drag to another corner bookmarked=" .. tostring(bookmarked()))
        dev.shot("corners-reader")
        plugin:chromeToggleBookmark() -- clean up
        plugin:chromeSetCornerAction("top_left", "none")
        dev.log("CORNERS reset tl=" .. plugin:chromeCornerActions().top_left)
        dev.done()
    end},
}
