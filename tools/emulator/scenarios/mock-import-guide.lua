-- Scenario (any profile): bookshelf → 导入 → 查看方法 (real taps) opens the import guide;
-- screenshot, then a real tap on × closes it.
local dev = ...
local Event = require("ui/event")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
for name in pairs(package.loaded) do
    if name:find("^airead%.ui%.app%.") or name:find("^airead%.lib%.app%.") then package.loaded[name] = nil end
end

local function gesture(kind, x, y)
    UIManager:sendEvent(Event:new("Gesture", {
        ges = kind, pos = Geom:new{ x = x, y = y, w = 0, h = 0 }, time = require("ui/time").now(),
    }))
end

local function has_text(widget, text)
    if type(widget) ~= "table" then return false end
    if widget.text == text then return true end
    for index = 1, #widget do
        if has_text(widget[index], text) then return true end
    end
    return false
end

local function find_tappable(widget, text)
    if type(widget) ~= "table" then return nil end
    if widget.onTapApp and widget.dimen and has_text(widget, text) then return widget end
    for index = 1, #widget do
        local found = find_tappable(widget[index], text)
        if found then return found end
    end
end

local function tap(widget)
    local d = widget.dimen
    gesture("tap", d.x + math.floor(d.w / 2), d.y + math.floor(d.h / 2))
end

local function top_guide()
    local stack = UIManager._window_stack
    local widget = stack[#stack] and stack[#stack].widget
    return widget and widget.onCloseGuide and widget or nil
end

local app
dev.run{
    {0.2, function()
        local ReaderUI = require("apps/reader/readerui")
        if ReaderUI.instance then ReaderUI.instance:onHome() end
    end},
    {2.5, function()
        app = dev.plugin()
        app:openWeReaderApp("shelf")
    end},
    {2, function() tap(find_tappable(app.app_shell, "导入")) end},
    {1.5, function()
        local stack = UIManager._window_stack
        tap(find_tappable(stack[#stack].widget, "查看方法"))
    end},
    {1.5, function()
        dev.log("GUIDE shown:", tostring(top_guide() ~= nil))
        dev.shot("import-guide")
        local Screen = require("device").screen
        local guide = top_guide()
        local close = guide and guide[1][1][2]
        if close and close.dimen then tap(close) end
    end},
    {1, function()
        dev.log("GUIDE closed:", tostring(top_guide() == nil))
        app:closeWeReaderApp()
        dev.done()
    end},
}
