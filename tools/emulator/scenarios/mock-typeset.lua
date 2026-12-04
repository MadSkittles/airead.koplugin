-- Scenario (MOCK profile): the typesetting panel with 首行缩进 / 段间距 / fonts / 阅读状态栏
-- (real taps on the panel widgets), the fonts page and the status bar page. Restores the
-- settings at the end.
local dev = ...
local Event = require("ui/event")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
assert(dev.plugin().settings.mock_endpoint, "mock-typeset must run in the mock profile")

local function reader_plugin()
    local ReaderUI = require("apps/reader/readerui")
    return ReaderUI.instance and ReaderUI.instance.airead
end

local function gesture(kind, x, y)
    UIManager:sendEvent(Event:new("Gesture", {
        ges = kind, pos = Geom:new{ x = x, y = y, w = 0, h = 0 }, time = require("ui/time").now(),
    }))
end

-- Widgets taking a tap (a row's long-press wrapper has no tap callback and is left out).
local function tappables(widget, out)
    out = out or {}
    if type(widget) ~= "table" then return out end
    if widget.onTapApp and widget.dimen and widget.callback then out[#out + 1] = widget end
    for index = 1, #widget do tappables(widget[index], out) end
    return out
end

local function tap(widget)
    local d = widget.dimen
    gesture("tap", d.x + math.floor(d.w / 2), d.y + math.floor(d.h / 2))
end

local plugin, shell

local function toolbar_tap(index)
    tap(tappables(plugin._chrome_toolbar)[index])
end

dev.run{
    {0.2, function()
        if reader_plugin() then return end
        local app = dev.plugin()
        app:appStartReading(app:getAppShelfSnapshot().books[1])
    end},
    {6, function()
        plugin = reader_plugin()
        plugin.ui:handleEvent(Event:new("GotoPage", 1))
        plugin:showWeReadReaderToolbar("typeset")
    end},
    {1.5, function()
        dev.log("TYPESET tappables=" .. #tappables(plugin._chrome_toolbar), "indent="
            .. tostring(plugin:chromeIndentOn()), "font=" .. plugin:chromeFontName())
        dev.shot("typeset-panel")
        toolbar_tap(1) -- 首行缩进 switch
    end},
    {3, function()
        dev.log("TYPESET indent now " .. tostring(plugin:chromeIndentOn()))
        dev.shot("typeset-indent-off")
        toolbar_tap(9) -- 段间距 + (rows: 字号 字重 行距 段间距 → minus 8, plus 9)
    end},
    {3, function() toolbar_tap(9) end},
    {3, function()
        dev.log("TYPESET spacing " .. tostring(plugin:chromeTypesetValues().paragraph_spacing))
        dev.shot("typeset-spacing")
        local original = plugin.chromeShowPage
        plugin.chromeShowPage = function(self, view)
            shell = original(self, view)
            return shell
        end
        local list = tappables(plugin._chrome_toolbar)
        tap(list[#list - 7]) -- font pill (before the status pill and the six toolbar cells)
    end},
    {2, function()
        dev.log("TYPESET fonts page rows=" .. tostring(shell and #shell:currentView().rows))
        dev.shot("typeset-fonts")
        shell:close()
        local list = tappables(plugin._chrome_toolbar)
        tap(list[#list - 6]) -- 阅读状态栏 pill
    end},
    {2, function()
        dev.shot("typeset-status")
        tap(tappables(shell)[2]) -- 时间
    end},
    {1.5, function()
        dev.log("TYPESET time shown=" .. tostring(plugin:chromeStatus().time))
        dev.shot("typeset-status-time-off")
        plugin:chromeSetStatus("time", true)
        shell:close()
        plugin.chromeShowPage = nil
        plugin:chromeSetTypesetValue("indent", true)
    end},
    {3, function()
        plugin:chromeSetTypesetValue("paragraph_spacing", 0.25)
        if plugin._chrome_toolbar then plugin._chrome_toolbar:close() end
    end},
    {3, function() dev.done() end},
}
