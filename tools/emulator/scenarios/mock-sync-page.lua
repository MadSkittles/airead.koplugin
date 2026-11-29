-- Scenario (MOCK profile): a 划线 queued while the mock answers -2041, then 我的 → 同步阅读数据
-- shows it waiting; after the captcha clears, 立即同步 (real tap) sends it.
local dev = ...
local Device = require("device")
local Event = require("ui/event")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
assert(dev.plugin().settings.mock_endpoint, "mock-sync-page must run in the mock profile")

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
local function mock_control(body)
    local http, ltn12 = require("socket.http"), require("ltn12")
    local json = require("json").encode(body)
    http.request{ url = "http://127.0.0.1:8765/__control", method = "POST", source = ltn12.source.string(json),
        headers = { ["Content-Type"] = "application/json", ["Content-Length"] = tostring(#json) } }
end
local function close_info()
    for index = #UIManager._window_stack, 1, -1 do
        local widget = UIManager._window_stack[index].widget
        if widget.modal and widget.text then UIManager:close(widget) end
    end
end

local sw, sh = Device.screen:getWidth(), Device.screen:getHeight()
local SelectionPopup = require("airead.ui.app.selection_popup")
local px = require("airead.ui.app.theme").px
local popup
local orig_show = SelectionPopup.show
SelectionPopup.show = function(p) popup = p return orig_show(p) end
local app

dev.run{
    {0.2, function()
        mock_control({ captcha = true })
        if reader_plugin() then return end
        local plugin = dev.plugin()
        plugin:appStartReading(plugin:getAppShelfSnapshot().books[1])
    end},
    {6, function()
        local x, y = math.floor(sw * 0.2), math.floor(sh * 0.62)
        gesture("hold", x, y)
        UIManager:scheduleIn(0.3, function() gesture("hold_pan", x + math.floor(sw * 0.4), y) end)
        UIManager:scheduleIn(0.6, function() gesture("hold_release", x + math.floor(sw * 0.4), y) end)
    end},
    {2, function()
        local box = popup.box_rect
        gesture("tap", box.x + px(6) + math.floor(px(64) / 2), box.y + math.floor(box.h / 2)) -- 划线
    end},
    {3, function()
        close_info()
        SelectionPopup.show = orig_show
        reader_plugin():chromeExit()
    end},
    {3, function()
        app = dev.plugin()
        app:openWeReaderApp("me")
    end},
    {3, function()
        dev.log("SYNCPAGE subtitle: " .. app:appSyncSubtitle())
        dev.shot("syncpage-me")
        app:showAppReadingSync()
    end},
    {2, function()
        dev.shot("syncpage-pending")
        mock_control({ captcha = false })
        local list = tappables(app.app_shell)
        tap = list[1] -- 立即同步 is the first tappable of the page
        local d = tap.dimen
        gesture("tap", d.x + math.floor(d.w / 2), d.y + math.floor(d.h / 2))
    end},
    {3, function()
        dev.log("SYNCPAGE after sync: " .. app:appSyncSubtitle())
        dev.shot("syncpage-done")
        app.app_shell:close()
        dev.done()
    end},
}
