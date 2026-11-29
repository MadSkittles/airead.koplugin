-- Scenario (MOCK profile): a private 写想法 (real gestures) is synced; editing its note in
-- KOReader's own note editor (real tap on 保存) edits it on WeRead; deleting the highlight
-- deletes the thought there too. Check the mock log for /web/review/edit and /delete.
local dev = ...
local Device = require("device")
local Event = require("ui/event")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
assert(dev.plugin().settings.mock_endpoint, "mock-thought-edit must run in the mock profile")
local BOOK = "900001"

local function reader_plugin()
    local ReaderUI = require("apps/reader/readerui")
    return ReaderUI.instance and ReaderUI.instance.airead
end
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
local function top_dialog()
    for index = #UIManager._window_stack, 1, -1 do
        local widget = UIManager._window_stack[index].widget
        if widget.getInputText then return widget end
    end
end

local SelectionPopup = require("airead.ui.app.selection_popup")
local px = require("airead.ui.app.theme").px
local popup
local orig_show = SelectionPopup.show
SelectionPopup.show = function(p) popup = p return orig_show(p) end
local function tap_action(index)
    local box = popup.box_rect
    gesture("tap", box.x + math.max(1, px(1)) + px(6) + (index - 1) * px(64) + math.floor(px(64) / 2),
        box.y + math.floor(box.h / 2))
end
local sw, sh = Device.screen:getWidth(), Device.screen:getHeight()
local function select_passage(y_ratio)
    local x, y = math.floor(sw * 0.2), math.floor(sh * y_ratio)
    gesture("hold", x, y)
    UIManager:scheduleIn(0.3, function() gesture("hold_pan", x + math.floor(sw * 0.4), y) end)
    UIManager:scheduleIn(0.6, function() gesture("hold_release", x + math.floor(sw * 0.4), y) end)
end

local plugin, index
local function state(label)
    local store = plugin:weReadAnnotationStore()
    local item = index and plugin.ui.annotation.annotations[index]
    local id = item and require("airead.ui.note_sync").localId(item)
    dev.log("THOUGHT " .. label .. ": note=" .. tostring(item and item.note),
        "remote_review=" .. tostring(id and store:get(BOOK, "remote_review", id)),
        "pending=" .. #plugin:weReadWriteQueue():pending(BOOK))
end

dev.run{
    {0.2, function()
        local current = reader_plugin()
        if current and tostring(current._chrome_book_id) == BOOK then return end
        if current then current.ui:onHome() end
    end},
    {2, function()
        if reader_plugin() then return end
        local app = dev.plugin()
        for _i, book in ipairs(app:getAppShelfSnapshot().books) do
            if tostring(book.bookId) == BOOK then app:appStartReading(book) end
        end
    end},
    {6, function()
        plugin = reader_plugin()
        plugin.ui:handleEvent(Event:new("GotoPage", 1))
        select_passage(0.4)
    end},
    {2, function() tap_action(3) end}, -- 写想法
    {1.5, function()
        local dialog = top_dialog()
        dialog:setInputText("合成的私密想法")
        dialog.button_table:getButtonById("save_private").callback()
    end},
    {2.5, function()
        local annotations = plugin.ui.annotation.annotations
        for i, item in ipairs(annotations) do
            if item.note == "合成的私密想法" then index = i end
        end
        state("created")
        -- KOReader's own note editor (highlight dialog → 编辑笔记).
        plugin.ui.bookmark:setBookmarkNote(index, false, nil, function() end)
    end},
    {1.5, function()
        local dialog = top_dialog()
        dialog:setInputText("改过的私密想法")
        local save = find(dialog, function(w) return w.text == "保存" and w.callback and w.dimen end)[1]
        gesture("tap", save.dimen.x + math.floor(save.dimen.w / 2), save.dimen.y + math.floor(save.dimen.h / 2))
    end},
    {2.5, function()
        state("edited")
        dev.shot("thought-edited")
        plugin.ui.highlight:deleteHighlight(index)
        index = nil
    end},
    {2.5, function()
        state("deleted")
        dev.done()
    end},
}
