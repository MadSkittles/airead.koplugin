-- Scenario (MOCK profile): 我的 → 设置 → 阅读设置 (real taps), switch on 左侧点击下一页, then in
-- a book a tap on the left side turns forward; the setting is switched off again at the end.
local dev = ...
local Device = require("device")
local Event = require("ui/event")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
assert(dev.plugin().settings.mock_endpoint, "mock-settings must run in the mock profile")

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
local function has_text(widget, text)
    if type(widget) ~= "table" then return false end
    if widget.text == text then return true end
    for index = 1, #widget do
        if has_text(widget[index], text) then return true end
    end
    return false
end
local function row_with(shell, text)
    for _i, widget in ipairs(tappables(shell)) do
        if has_text(widget, text) then return widget end
    end
end
local function tap(widget)
    local d = widget.dimen
    gesture("tap", d.x + math.floor(d.w / 2), d.y + math.floor(d.h / 2))
end

local sw, sh = Device.screen:getWidth(), Device.screen:getHeight()
local app

dev.run{
    {0.2, function()
        local reader = reader_plugin()
        if reader then reader.ui:onHome() end
    end},
    {2.5, function()
        app = dev.plugin()
        app:openWeReaderApp("me")
    end},
    {2.5, function() app:showAppSettings() end},
    {1.5, function()
        dev.shot("settings-page")
        tap(row_with(app.app_shell, "阅读设置"))
    end},
    {1.5, function()
        dev.shot("settings-reading")
        tap(row_with(app.app_shell, "左侧点击下一页"))
    end},
    {1.5, function()
        dev.log("SETTINGS left tap next=" .. tostring(app:leftTapNextOn()))
        dev.shot("settings-reading-on")
        app.app_shell:close()
        app:appStartReading(app:getAppShelfSnapshot().books[1])
    end},
    {7, function()
        local plugin = reader_plugin()
        plugin.ui:handleEvent(Event:new("GotoPage", 1))
    end},
    {1, function()
        gesture("tap", math.floor(sw * 0.1), math.floor(sh * 0.5)) -- left side
    end},
    {1.5, function()
        local plugin = reader_plugin()
        dev.log("SETTINGS page after left tap=" .. tostring(plugin.ui:getCurrentPage()))
        plugin:setLeftTapNext(false)
        dev.done()
    end},
}
