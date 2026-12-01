-- Scenario (MOCK profile): 我 → 问题反馈 (real taps) shows where to report and 导出诊断信息;
-- the export saves the diagnostics log, with the versions and the device, in the download
-- folder and shows the path. The exported file is logged (codes only) and removed again.
local dev = ...
local Event = require("ui/event")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
assert(dev.plugin().settings.mock_endpoint, "mock-feedback-export must run in the mock profile")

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
        dev.log("FEEDBACK no tappable for", tostring(label))
        return
    end
    local d = widget.dimen
    UIManager:sendEvent(Event:new("Gesture", {
        ges = "tap", pos = Geom:new{ x = d.x + math.floor(d.w / 2), y = d.y + math.floor(d.h / 2), w = 0, h = 0 },
        time = require("ui/time").now(),
    }))
end

local function top()
    local stack = UIManager._window_stack
    return stack[#stack] and stack[#stack].widget
end

local app
dev.run{
    {0.2, function()
        local ReaderUI = require("apps/reader/readerui")
        if ReaderUI.instance then ReaderUI.instance:onHome() end
    end},
    {2.5, function()
        app = dev.plugin()
        app:openWeReaderApp("me")
    end},
    {4, function() tap(find_tappable(app.app_shell, "问题反馈"), "问题反馈") end},
    {1.5, function()
        local box = top()
        dev.log("FEEDBACK dialog:", tostring(box and box.text), "|", tostring(box and box.ok_text),
            "/", tostring(box and box.cancel_text))
        dev.shot("feedback-dialog")
        if box and box.ok_callback then
            UIManager:close(box)
            box.ok_callback()
        end
    end},
    {1.5, function()
        local info = top()
        local text = tostring(info and info.text)
        dev.log("FEEDBACK result:", text)
        dev.shot("feedback-exported")
        local path = text:match("\n(.+)$")
        local file = path and io.open(path, "rb")
        if file then
            local content = file:read("*a")
            file:close()
            local lines = {}
            for line in content:gmatch("[^\n]+") do lines[#lines + 1] = line end
            dev.log("FEEDBACK exported lines:", #lines)
            for index = 1, math.min(#lines, 8) do dev.log("FEEDBACK |", lines[index]) end
            os.remove(path)
        else
            dev.log("FEEDBACK no exported file at", tostring(path))
        end
        if info then UIManager:close(info) end
    end},
    {1, function()
        app.app_shell:close()
        dev.done()
    end},
}
