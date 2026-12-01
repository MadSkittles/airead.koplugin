-- Scenario (MOCK profile): a long press on the 排版 rows makes their values the default for new
-- books, with a message: 段间距 and 首行缩进 in aiRead's settings, 字号 in KOReader's own
-- defaults (copt_font_size, as a long press in its bottom menu). The −/+ cells keep their taps.
-- Restores every default it changed at the end.
local dev = ...
local Event = require("ui/event")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
assert(dev.plugin().settings.mock_endpoint, "mock-typeset-defaults must run in the mock profile")

local COPT = { "copt_font_size", "copt_font_base_weight", "copt_line_spacing", "copt_h_page_margins",
    "copt_t_page_margin", "copt_b_page_margin" }

local function reader_plugin()
    local ReaderUI = require("apps/reader/readerui")
    return ReaderUI.instance and ReaderUI.instance.airead
end

local function gesture(kind, x, y)
    UIManager:sendEvent(Event:new("Gesture", {
        ges = kind, pos = Geom:new{ x = x, y = y, w = 0, h = 0 }, time = require("ui/time").now(),
    }))
end

-- Widgets taking a long press, in screen order: the 首行缩进 switch, then the six rows.
local function holdables(widget, out)
    out = out or {}
    if type(widget) ~= "table" then return out end
    if widget.hold_callback and widget.dimen then out[#out + 1] = widget end
    for index = 1, #widget do holdables(widget[index], out) end
    return out
end

-- The tap cells inside a widget (a row's − and +).
local function taps_in(widget, out)
    out = out or {}
    if type(widget) ~= "table" then return out end
    if widget.onTapApp and widget.dimen and widget.callback then out[#out + 1] = widget end
    for index = 1, #widget do taps_in(widget[index], out) end
    return out
end

-- Near the left end of a widget: a row's label, away from its − and + cells.
local function hold_left(widget)
    local d = widget.dimen
    gesture("hold", d.x + 20, d.y + math.floor(d.h / 2))
end

local function tap_center(widget)
    local d = widget.dimen
    gesture("tap", d.x + math.floor(d.w / 2), d.y + math.floor(d.h / 2))
end

local plugin, saved = nil, { copt = {} }

local function defaults()
    local chrome = plugin.settings:get("reader_chrome", {})
    return type(chrome.typeset_defaults) == "table" and chrome.typeset_defaults or {}
end

dev.run{
    {0.2, function()
        for _i, key in ipairs(COPT) do saved.copt[key] = G_reader_settings:readSetting(key) end
        local chrome = dev.plugin().settings:get("reader_chrome", {})
        saved.typeset_defaults = chrome.typeset_defaults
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
        local list = holdables(plugin._chrome_toolbar)
        dev.log("DEFAULTS holdables=" .. #list, "spacing default before=" .. tostring(defaults().paragraph_spacing))
        hold_left(list[5]) -- 段间距 (after 首行缩进, 字号, 字重, 行距)
    end},
    {0.8, function()
        dev.shot("typeset-default-toast")
        dev.log("DEFAULTS spacing default=" .. tostring(defaults().paragraph_spacing),
            "book spacing=" .. tostring(plugin:chromeTypesetValues().paragraph_spacing))
        hold_left(holdables(plugin._chrome_toolbar)[1]) -- 首行缩进
    end},
    {0.8, function()
        dev.log("DEFAULTS indent default=" .. tostring(defaults().indent), "book indent=" .. tostring(plugin:chromeIndentOn()))
        hold_left(holdables(plugin._chrome_toolbar)[2]) -- 字号
    end},
    {0.8, function()
        dev.log("DEFAULTS copt_font_size=" .. tostring(G_reader_settings:readSetting("copt_font_size")),
            "book font_size=" .. tostring(plugin.ui.document.configurable.font_size))
        -- The 段间距 + cell still adjusts this book (the row's long-press wrapper leaves it its tap).
        local cells = taps_in(holdables(plugin._chrome_toolbar)[5])
        dev.log("DEFAULTS spacing row cells=" .. #cells)
        tap_center(cells[2])
    end},
    {2, function()
        dev.log("DEFAULTS after + book spacing=" .. tostring(plugin:chromeTypesetValues().paragraph_spacing),
            "default still=" .. tostring(defaults().paragraph_spacing))
        dev.shot("typeset-after-plus")
        -- Restore: this book's spacing, and every default changed above.
        plugin:chromeSetTypesetValue("paragraph_spacing", 0.25)
        for _i, key in ipairs(COPT) do
            if saved.copt[key] == nil then G_reader_settings:delSetting(key)
            else G_reader_settings:saveSetting(key, saved.copt[key]) end
        end
        local chrome = plugin.settings:get("reader_chrome", {})
        chrome.typeset_defaults = saved.typeset_defaults
        plugin.settings:set("reader_chrome", chrome)
        plugin.settings:flush()
        if plugin._chrome_toolbar then plugin._chrome_toolbar:close() end
    end},
    {2, function()
        dev.log("DEFAULTS restored copt_font_size=" .. tostring(G_reader_settings:readSetting("copt_font_size")),
            "spacing default=" .. tostring(defaults().paragraph_spacing))
        dev.done()
    end},
}
