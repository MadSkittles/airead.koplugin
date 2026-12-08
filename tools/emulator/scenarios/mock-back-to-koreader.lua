-- Scenario (MOCK profile): leaving the App after reading lands in KOReader's start folder. A book
-- read from the App (closed with the reading toolbar's ←) leaves KOReader's file browser in the
-- book's download folder, under the App that comes back. Then 返回 KOReader (tapped on 我的), and
-- in a second round Back on the App's root page. Expect "BACKKO ... home=true" after each, and
-- the screenshot back-to-koreader.png showing the file browser in the start folder.
local dev = ...
assert(dev.plugin().settings.mock_endpoint, "mock-back-to-koreader must run in the mock profile")
local UIManager = require("ui/uimanager")
local Event = require("ui/event")
local Geom = require("ui/geometry")
local Device = require("device")
local ffiUtil = require("ffi/util")
local lfs = require("libs/libkoreader-lfs")

local BOOK = { bookId = "900001", title = "山谷来信" }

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
local function tap(widget)
    local d = widget.dimen
    UIManager:sendEvent(Event:new("Gesture", {
        ges = "tap", pos = Geom:new{ x = d.x + math.floor(d.w / 2), y = d.y + math.floor(d.h / 2), w = 0, h = 0 },
        time = require("ui/time").now(),
    }))
end

local function reader()
    local ReaderUI = require("apps/reader/readerui")
    return ReaderUI.instance and ReaderUI.instance.document and ReaderUI.instance or nil
end
local function browser_path()
    local FileManager = require("apps/filemanager/filemanager")
    local fm = FileManager.instance
    return fm and fm.file_chooser and fm.file_chooser.path or "?"
end
-- Where the file browser's home is (FileChooser:goHome): the home folder, else the device's.
local function home()
    local dir = G_reader_settings:readSetting("home_dir")
    if not dir or lfs.attributes(dir, "mode") ~= "directory" then dir = Device.home_dir end
    return dir and ffiUtil.realpath(dir) or "?"
end

local function read_and_close(tab)
    return {
        {2, function()
            local app = dev.plugin()
            app:openAiReadApp(tab)
            app:appStartReading(BOOK)
        end},
        {10, function()
            local ui = reader()
            dev.log("BACKKO book open:", tostring(ui ~= nil), ui and ui.document.file or "")
            ui.airead:chromeExit()
        end},
        {3, function()
            local app = dev.plugin()
            dev.log(("BACKKO after the book: app=%s tab=%s browser=%s"):format(
                tostring(app.app_shell ~= nil), tostring(app.app_shell and app.app_shell.active), browser_path()))
        end},
    }
end

local steps = {
    {0.2, function()
        if reader() then reader():onHome() end
        dev.log("BACKKO home folder:", home(), "browser before:", browser_path())
    end},
}
local function add(list)
    for _i, step in ipairs(list) do steps[#steps + 1] = step end
end

-- Round 1: 返回 KOReader on 我的.
add(read_and_close("me"))
add{
    {0.5, function()
        local app = dev.plugin()
        local entry = app.app_shell and find_tappable(app.app_shell, "返回 KOReader")
        dev.log("BACKKO tapping 返回 KOReader:", tostring(entry ~= nil))
        if entry then tap(entry) end
    end},
    {2, function()
        local app = dev.plugin()
        dev.log(("BACKKO after 返回 KOReader: app=%s browser=%s home=%s"):format(
            tostring(app.app_shell ~= nil), browser_path(), tostring(browser_path() == home())))
        dev.shot("back-to-koreader")
    end},
}
-- Round 2: Back on the App's root page (书架).
add(read_and_close("shelf"))
add{
    {0.5, function()
        UIManager:sendEvent(Event:new("CloseAppShell"))
    end},
    {2, function()
        local app = dev.plugin()
        dev.log(("BACKKO after Back: app=%s browser=%s home=%s"):format(
            tostring(app.app_shell ~= nil), browser_path(), tostring(browser_path() == home())))
        dev.done()
    end},
}
dev.run(steps)
