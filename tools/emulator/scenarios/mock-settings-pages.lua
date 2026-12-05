-- Scenario (MOCK profile): the pages of 我的 → 设置, reached by real taps, one screenshot each
-- (two for a page that has a second): 设置, 阅读设置 (with 阅读状态栏 and 四角长按), 系统设置,
-- 版本更新 and its 更新通道 chooser, 清理缓存. Nothing is changed: no switch is turned, the
-- chooser is closed without choosing.
local dev = ...
local Event = require("ui/event")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
assert(dev.plugin().settings.mock_endpoint, "mock-settings-pages must run in the mock profile")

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
local app
-- Tap the row showing `text` on the current page.
local function tap_row(text)
    for _i, widget in ipairs(tappables(app.app_shell)) do
        if has_text(widget, text) then
            local d = widget.dimen
            gesture("tap", d.x + math.floor(d.w / 2), d.y + math.floor(d.h / 2))
            return
        end
    end
    error("no row " .. text)
end
local function close_top()
    local top = UIManager._window_stack[#UIManager._window_stack]
    if top then UIManager:close(top.widget) end
end

dev.run{
    {0.2, function()
        local reader = reader_plugin()
        if reader then reader.ui:onHome() end
    end},
    {2.5, function()
        app = dev.plugin()
        app:openAiReadApp("me")
    end},
    {2.5, function() app:showAppSettings() end},
    {1.5, function() dev.shot("settings-1-root") tap_row("阅读设置") end},
    {1.5, function() dev.shot("settings-2-reading") app.app_shell:nextPage() end},
    {1.5, function() dev.shot("settings-2-reading-page2") app.app_shell:prevPage() end},
    {1.0, function() tap_row("阅读状态栏") end},
    {1.5, function() dev.shot("settings-2a-status-bar") app.app_shell:pop() end},
    {1.0, function() tap_row("四角长按") end},
    {1.5, function() dev.shot("settings-2b-corners") app.app_shell:pop() end},
    {1.0, function() app.app_shell:pop() end},
    {1.0, function() tap_row("系统设置") end},
    {1.5, function() dev.shot("settings-3-system") app.app_shell:pop() end},
    {1.0, function() tap_row("版本更新") end},
    {1.5, function() dev.shot("settings-4-version") tap_row("更新通道") end},
    {1.5, function() dev.shot("settings-4a-channel") close_top() end},
    {1.0, function() app.app_shell:pop() end},
    {1.0, function() tap_row("清理缓存") end},
    {1.5, function() dev.shot("settings-5-cache") app.app_shell:pop() end},
    {1.0, function()
        app:closeAiReadApp()
        dev.done()
    end},
}
