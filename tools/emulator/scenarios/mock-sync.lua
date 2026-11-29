-- Scenario (MOCK profile): 划线 from the selection popup (real gestures) is sent to the mock,
-- which only accepts it when the WeRead range covers the text; deleting it sends the
-- removal; 写想法 「保存私密」 sends a private thought; the captcha switch pauses syncing.
local dev = ...
local Device = require("device")
local Event = require("ui/event")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
assert(dev.plugin().settings.mock_endpoint, "mock-sync must run in the mock profile")

local function reader_plugin()
    local ReaderUI = require("apps/reader/readerui")
    return ReaderUI.instance and ReaderUI.instance.airead
end

local function gesture(kind, x, y)
    UIManager:sendEvent(Event:new("Gesture", {
        ges = kind, pos = Geom:new{ x = x, y = y, w = 0, h = 0 }, time = require("ui/time").now(),
    }))
end

local function mock_control(body)
    local http, ltn12 = require("socket.http"), require("ltn12")
    local json = require("json").encode(body)
    http.request{ url = "http://127.0.0.1:8765/__control", method = "POST", source = ltn12.source.string(json),
        headers = { ["Content-Type"] = "application/json", ["Content-Length"] = tostring(#json) } }
end

local SelectionPopup = require("airead.ui.app.selection_popup")
local Theme = require("airead.ui.app.theme")
local px = Theme.px
local popup
local orig_show = SelectionPopup.show
SelectionPopup.show = function(p) popup = p return orig_show(p) end

local function tap_action(index)
    local box = popup.box_rect
    gesture("tap", box.x + math.max(1, px(1)) + px(6) + (index - 1) * px(64) + math.floor(px(64) / 2),
        box.y + math.floor(box.h / 2))
end

local sw, sh = Device.screen:getWidth(), Device.screen:getHeight()
local plugin, store, book
local function select_passage(y_ratio)
    local x, y = math.floor(sw * 0.2), math.floor(sh * y_ratio)
    gesture("hold", x, y)
    UIManager:scheduleIn(0.3, function() gesture("hold_pan", x + math.floor(sw * 0.4), y) end)
    UIManager:scheduleIn(0.6, function() gesture("hold_release", x + math.floor(sw * 0.4), y) end)
end

local function state(label)
    local pending = plugin:weReadWriteQueue():pending(book)
    local remote = store:list(book, "remote_bookmark")
    local count = 0
    for _key in pairs(remote) do count = count + 1 end
    local review = store:list(book, "remote_review")
    local reviews = 0
    for _key in pairs(review) do reviews = reviews + 1 end
    dev.log("SYNC " .. label .. ": pending=" .. #pending, "remote_bookmarks=" .. count, "remote_reviews=" .. reviews,
        "paused=" .. tostring(plugin._weread_writes_paused))
end

dev.run{
    {0.2, function()
        mock_control({ captcha = false })
        if reader_plugin() then return end
        local app = dev.plugin()
        app:appStartReading(app:getAppShelfSnapshot().books[1])
    end},
    {6, function()
        plugin = reader_plugin()
        book = tostring(plugin._chrome_book_id)
        store = plugin:weReadAnnotationStore()
        plugin.ui:handleEvent(Event:new("GotoPage", 1))
        local spans = store:get(book, "original", tostring(plugin:chromeChapterUid()))
        dev.log("SYNC book=" .. book, "chapter=" .. tostring(plugin:chromeChapterUid()), "source spans="
            .. tostring(spans and #spans))
        state("start")
    end},
    {1, function() select_passage(0.3) end},
    {2, function()
        dev.log("SYNC selected: " .. tostring(plugin.ui.highlight.selected_text and plugin.ui.highlight.selected_text.text))
        tap_action(1) -- 划线
    end},
    {2.5, function()
        state("after highlight")
        dev.shot("sync-highlight")
        local annotations = plugin.ui.annotation.annotations
        plugin.ui.highlight:deleteHighlight(#annotations)
    end},
    {2.5, function()
        state("after delete")
        select_passage(0.5)
    end},
    {2, function() tap_action(3) end}, -- 写想法
    {1.5, function()
        dev.shot("sync-thought-dialog")
        local dialog
        for index = #UIManager._window_stack, 1, -1 do
            local widget = UIManager._window_stack[index].widget
            if widget.getInputText then dialog = widget break end
        end
        dialog:setInputText("合成的私密想法")
        dialog.button_table:getButtonById("save_private").callback()
    end},
    {2.5, function()
        state("after thought")
        dev.shot("sync-thought-saved")
        mock_control({ captcha = true })
        select_passage(0.7)
    end},
    {2, function() tap_action(1) end},
    {2.5, function()
        state("captcha")
        dev.shot("sync-captcha")
        mock_control({ captcha = false })
        SelectionPopup.show = orig_show
        dev.done()
    end},
}
