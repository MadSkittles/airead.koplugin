-- Scenario (MOCK profile): the 设备控制 panel with real taps: 亮度 + raises the frontlight by
-- 10% of its range, the 夜间模式 switch toggles night mode (toggled back at the end).
local dev = ...
local Event = require("ui/event")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
assert(dev.plugin().settings.mock_endpoint, "mock-device must run in the mock profile")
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
local function tap(widget)
    local d = widget.dimen
    gesture("tap", d.x + math.floor(d.w / 2), d.y + math.floor(d.h / 2))
end
local function has_text(widget, text)
    return #find(widget, function(w) return w.text == text end) > 0
end

local plugin, powerd
local function state(label)
    dev.log("DEVICE " .. label .. ": intensity=" .. tostring(powerd:frontlightIntensity()), "warmth="
        .. tostring(powerd:frontlightWarmth()), "night=" .. tostring(G_reader_settings:isTrue("night_mode")))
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
        powerd = require("device"):getPowerDevice()
        powerd:setIntensity(50)
        powerd:setWarmth(50)
        plugin:showWeReadReaderToolbar("device")
    end},
    {1.5, function()
        state("panel")
        dev.shot("device-panel")
        -- The 亮度 row's "+" is the second tappable of the first slider row.
        local plus = find(plugin._chrome_toolbar, function(w)
            return w.onTapApp and w.dimen and #find(w, function(c) return c.file and c.file:match("plus%.svg$") end) > 0
        end)[1]
        tap(plus)
    end},
    {1.5, function()
        state("after brightness +")
        local switch = find(plugin._chrome_toolbar, function(w) return w.onTapApp and w.dimen and has_text(w, "夜间模式") end)[1]
        tap(switch)
    end},
    {2, function()
        state("after night switch")
        dev.shot("device-night")
        UIManager:broadcastEvent(Event:new("ToggleNightMode")) -- restore
        if plugin._chrome_toolbar then plugin._chrome_toolbar:close() end
    end},
    {1.5, function()
        state("restored")
        dev.done()
    end},
}
