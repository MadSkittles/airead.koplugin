-- Scenario (MOCK profile): select a passage (real gestures), screenshot the selection popup,
-- tap 写想法, type a thought and screenshot the dialog with the keyboard, then 取消 (nothing
-- is saved). For comparing against the 1.0.0 frame z05.
local dev = ...
local Event = require("ui/event")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
assert(dev.plugin().settings.mock_endpoint, "mock-write-thought must run in the mock profile")

local function reader_plugin()
    local ReaderUI = require("apps/reader/readerui")
    return ReaderUI.instance and ReaderUI.instance.airead
end

local function gesture(kind, x, y)
    UIManager:sendEvent(Event:new("Gesture", {
        ges = kind, pos = Geom:new{ x = x, y = y, w = 0, h = 0 }, time = require("ui/time").now(),
    }))
end

local Device = require("device")
local sw, sh = Device.screen:getWidth(), Device.screen:getHeight()
local SelectionPopup = require("airead.ui.app.selection_popup")
local px = require("airead.ui.app.theme").px
local popup, plugin, dialog
local orig_show = SelectionPopup.show
SelectionPopup.show = function(p) popup = p return orig_show(p) end

local function find_dialog()
    for index = #UIManager._window_stack, 1, -1 do
        local widget = UIManager._window_stack[index].widget
        if widget.getInputText then return widget end
    end
end

dev.run{
    {0.2, function()
        if reader_plugin() then return end
        local app = dev.plugin()
        app:appStartReading(app:getAppShelfSnapshot().books[1])
    end},
    {6, function()
        plugin = reader_plugin()
        local annotations = plugin.ui.annotation.annotations
        for index = #annotations, 1, -1 do table.remove(annotations, index) end
        plugin.ui:handleEvent(Event:new("GotoPage", 1))
    end},
    {1, function()
        local x, y = math.floor(sw * 0.2), math.floor(sh * 0.3)
        gesture("hold", x, y)
        UIManager:scheduleIn(0.3, function() gesture("hold_pan", x + math.floor(sw * 0.4), y) end)
        UIManager:scheduleIn(0.6, function() gesture("hold_release", x + math.floor(sw * 0.4), y) end)
    end},
    {2, function()
        dev.log("WRITE popup shown:", tostring(popup ~= nil))
        dev.shot("write-thought-popup")
        local box = popup.box_rect
        local index = 3 -- 写想法
        gesture("tap", box.x + math.max(1, px(1)) + px(6) + (index - 1) * px(64) + math.floor(px(64) / 2),
            box.y + math.floor(box.h / 2))
    end},
    {1.5, function()
        dialog = find_dialog()
        dev.log("WRITE dialog shown:", tostring(dialog ~= nil))
        if dialog then dialog:setInputText("读到这里，更能理解早期经历对成长的影响。") end
    end},
    {1, function()
        dev.shot("write-thought-dialog")
        if dialog then dialog.button_table:getButtonById("close").callback() end
        SelectionPopup.show = orig_show
    end},
    {1, function()
        dev.log("WRITE notes after cancel:", #plugin.ui.annotation.annotations)
        dev.done()
    end},
}
