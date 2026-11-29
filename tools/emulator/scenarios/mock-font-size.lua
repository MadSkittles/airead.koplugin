-- Scenario (MOCK profile): 设置 → 字体大小 with real taps: choose 特大, the settings page and
-- the 书架 tab render with larger interface text; back to 标准 at the end.
local dev = ...
local Event = require("ui/event")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
assert(dev.plugin().settings.mock_endpoint, "mock-font-size must run in the mock profile")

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
local function has_text(widget, text)
    return #find(widget, function(w) return w.text == text end) > 0
end
local function tap_label(root, text)
    local widget = find(root, function(w) return (w.onTapApp or w.callback) and w.dimen and (w.text == text or has_text(w, text)) end)[1]
    assert(widget, "no tappable labelled " .. text)
    local d = widget.dimen
    gesture("tap", d.x + math.floor(d.w / 2), d.y + math.floor(d.h / 2))
end

local app
dev.run{
    {0.2, function()
        local ReaderUI = require("apps/reader/readerui")
        if ReaderUI.instance then ReaderUI.instance:onHome() end
    end},
    {2.5, function()
        app = dev.plugin()
        app:setAppFontScale(1) -- start from 标准 (an interrupted run may have left another size)
        app:openWeReaderApp("me")
        app:showAppSettings()
    end},
    {1.5, function() tap_label(app.app_shell, "字体大小") end},
    {1.5, function()
        -- The chooser may sit under a late message from the 我 tab (the mock has no /user route).
        for index = #UIManager._window_stack, 1, -1 do
            local widget = UIManager._window_stack[index].widget
            if has_text(widget, "特大") then return tap_label(widget, "特大") end
        end
        error("chooser not shown")
    end},
    {1.5, function()
        dev.log("FONT scale=" .. require("airead.ui.app.theme").fontScale(), "saved=" .. tostring(app:appFontScale()))
        dev.shot("font-settings")
        app.app_shell:pop()
        app.app_shell:switchTab("shelf")
    end},
    {2, function()
        dev.shot("font-shelf")
        app:setAppFontScale(1)
        dev.log("FONT reset scale=" .. require("airead.ui.app.theme").fontScale())
        app.app_shell:close()
        dev.done()
    end},
}
