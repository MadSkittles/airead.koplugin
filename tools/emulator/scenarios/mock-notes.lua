-- Scenario (MOCK profile): 笔记 page from the progress panel's "N 条笔记" (real taps):
-- highlights / thoughts / a bookmark, 仅显示书签, and jumping to a note on another page
-- (the 「‹ 返回原进度」 pill appears).
local dev = ...
local Event = require("ui/event")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
assert(dev.plugin().settings.mock_endpoint, "mock-notes must run in the mock profile")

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

local function tap(widget)
    local d = widget.dimen
    gesture("tap", d.x + math.floor(d.w / 2), d.y + math.floor(d.h / 2))
end

local plugin, shell
local Device = require("device")
local sw, sh = Device.screen:getWidth(), Device.screen:getHeight()
local SelectionPopup = require("airead.ui.app.selection_popup")
local px = require("airead.ui.app.theme").px
local popup
local orig_show = SelectionPopup.show
SelectionPopup.show = function(p) popup = p return orig_show(p) end
local function select_passage(y_ratio)
    local x, y = math.floor(sw * 0.2), math.floor(sh * y_ratio)
    gesture("hold", x, y)
    UIManager:scheduleIn(0.3, function() gesture("hold_pan", x + math.floor(sw * 0.4), y) end)
    UIManager:scheduleIn(0.6, function() gesture("hold_release", x + math.floor(sw * 0.4), y) end)
end
local function tap_action(index)
    local box = popup.box_rect
    gesture("tap", box.x + math.max(1, px(1)) + px(6) + (index - 1) * px(64) + math.floor(px(64) / 2),
        box.y + math.floor(box.h / 2))
end

dev.run{
    {0.2, function()
        if reader_plugin() then return end
        local app = dev.plugin()
        app:appStartReading(app:getAppShelfSnapshot().books[1])
    end},
    {6, function()
        plugin = reader_plugin()
        -- Start from a book without notes: selecting over an earlier highlight would open
        -- that highlight instead of the selection popup.
        local annotations = plugin.ui.annotation.annotations
        for index = #annotations, 1, -1 do table.remove(annotations, index) end
        plugin.ui:handleEvent(Event:new("GotoPage", 3))
    end},
    {1, function()
        -- A page bookmark on page 3, then back to page 1.
        if not plugin.ui.bookmark:isPageBookmarked(plugin.ui.document:getXPointer()) then
            plugin.ui.bookmark:onToggleBookmark()
        end
        plugin.ui:handleEvent(Event:new("GotoPage", 1))
        plugin.ui.link.location_stack = {}
    end},
    {1, function() select_passage(0.3) end},
    {2, function() tap_action(1) end}, -- 划线
    {2, function() select_passage(0.5) end},
    {2, function() tap_action(3) end}, -- 写想法
    {1.5, function()
        for index = #UIManager._window_stack, 1, -1 do
            local widget = UIManager._window_stack[index].widget
            if widget.getInputText then
                widget:setInputText("读到这里很有感触")
                widget.button_table:getButtonById("save_private").callback()
                break
            end
        end
    end},
    {2, function()
        SelectionPopup.show = orig_show
        local original = plugin.chromeShowPage
        plugin.chromeShowPage = function(self, view)
            shell = original(self, view)
            plugin.chromeShowPage = nil
            return shell
        end
        plugin:showWeReadReaderToolbar("progress")
    end},
    {1.5, function()
        -- Notes stat: the third stat cell, the first tappable of the progress panel.
        tap(tappables(plugin._chrome_toolbar)[1])
    end},
    {1.5, function()
        local rows = plugin:weReadNoteRows(false)
        local kinds = {}
        for _i, row in ipairs(rows) do kinds[#kinds + 1] = row.kind end
        dev.log("NOTES rows=" .. #rows, table.concat(kinds, ","), "header=" .. plugin:weReadNotesHeader().stats)
        dev.shot("notes-page")
        tap(tappables(shell)[1]) -- 仅显示书签
    end},
    {1.5, function()
        dev.shot("notes-bookmarks-only")
        tap(tappables(shell)[1]) -- 显示全部
    end},
    {1.5, function()
        local list = tappables(shell)
        tap(list[#list - 1 > 1 and #list - 1 or 2]) -- a row near the end (the bookmark on page 3)
    end},
    {2, function()
        dev.log("NOTES jumped to page " .. tostring(plugin.ui:getCurrentPage()), "pill="
            .. tostring(plugin:chromeReturnState() ~= nil))
        dev.shot("notes-jumped")
        dev.done()
    end},
}
