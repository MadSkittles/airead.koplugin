-- Scenario (MOCK profile): 我的 → 设置 → 系统设置 → 启动时打开 aiRead (real taps). The switch is
-- off by default; a tap turns it on and saves it. Then: `ko-run.sh restart` and
-- mock-open-on-start-check, which reports what KOReader showed at start and turns it off again.
local dev = ...
local Event = require("ui/event")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
assert(dev.plugin().settings.mock_endpoint, "mock-open-on-start must run in the mock profile")

local function texts(widget, out)
    out = out or {}
    if type(widget) ~= "table" then return out end
    if type(widget.text) == "string" then out[#out + 1] = widget.text end
    for index = 1, #widget do texts(widget[index], out) end
    return out
end

local function has_text(widget, text)
    for _i, value in ipairs(texts(widget)) do
        if value == text then return true end
    end
    return false
end

local function find_tappable(widget, text)
    if type(widget) ~= "table" then return nil end
    if widget.onTapApp and widget.dimen and has_text(widget, text) then
        for index = 1, #widget do
            local inner = find_tappable(widget[index], text)
            if inner then return inner end
        end
        return widget
    end
    for index = 1, #widget do
        local found = find_tappable(widget[index], text)
        if found then return found end
    end
end

local function tap(widget, label)
    if not widget or not widget.dimen then
        dev.log("OPENSTART no tappable for", tostring(label))
        return
    end
    local d = widget.dimen
    UIManager:sendEvent(Event:new("Gesture", {
        ges = "tap", pos = Geom:new{ x = d.x + math.floor(d.w / 2), y = d.y + math.floor(d.h / 2), w = 0, h = 0 },
        time = require("ui/time").now(),
    }))
end

local app
dev.run{
    {0.2, function()
        local ReaderUI = require("apps/reader/readerui")
        if ReaderUI.instance then ReaderUI.instance:onHome() end
    end},
    {2.5, function()
        app = dev.plugin()
        app:openAiReadApp("me")
    end},
    {4, function() tap(find_tappable(app.app_shell, "设置"), "设置") end},
    {2, function() tap(find_tappable(app.app_shell, "系统设置"), "系统设置") end},
    {2, function()
        dev.log("OPENSTART before:", tostring(app:openOnStartOn()))
        dev.shot("open-on-start-off")
        tap(find_tappable(app.app_shell, "启动时打开 aiRead"), "启动时打开 aiRead")
    end},
    {1.5, function()
        dev.log("OPENSTART after the tap:", tostring(app:openOnStartOn()),
            "saved=" .. tostring(app.settings:get("open_app_on_start")))
        dev.shot("open-on-start-on")
        app.app_shell:close()
        dev.done()
    end},
}
