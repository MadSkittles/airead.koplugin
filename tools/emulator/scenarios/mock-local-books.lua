-- Scenario (MOCK profile): 本机书籍. Bookshelf → 导入 (real tap) → the import sheet →
-- 选择文件夹 (real tap) → KOReader's folder picker, confirmed on the sample folder made by
-- tools/emulator/make_local_books.py → the 本机书籍 folder tile → inside it (covers and titles
-- from KOReader's cover cache) → open a book → back in the App. Restores the setting at the end.
local dev = ...
local Event = require("ui/event")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
assert(dev.plugin().settings.mock_endpoint, "mock-local-books must run in the mock profile")
for name in pairs(package.loaded) do
    if name:find("^airead%.ui%.app%.") or name:find("^airead%.lib%.app%.") then package.loaded[name] = nil end
end

local ROOT = os.getenv("HOME") .. "/koreader-dev/books/本机测试"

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

local function tap(widget, label)
    if not widget or not widget.dimen then
        dev.log("LOCAL no tappable for", tostring(label))
        return
    end
    local d = widget.dimen
    gesture("tap", d.x + math.floor(d.w / 2), d.y + math.floor(d.h / 2))
end

local function top_widget()
    local stack = UIManager._window_stack
    return stack[#stack] and stack[#stack].widget
end

local app, shelf, saved
local function state(label)
    local books = app:getAppLocalBooks()
    local titles = {}
    for index = 1, math.min(5, #books) do titles[#titles + 1] = books[index].title end
    dev.log("LOCAL " .. label .. ": root=" .. tostring(app:appLocalRoot()), "books=" .. #books,
        "titles=" .. table.concat(titles, "|"))
end

dev.run{
    {0.2, function()
        local ReaderUI = require("apps/reader/readerui")
        if ReaderUI.instance then ReaderUI.instance:onHome() end
    end},
    {2.5, function()
        app = dev.plugin()
        saved = app.settings:get("local_books")
        app.settings:set("local_books", nil)
        app._local_index, app._local_books, app._local_tried = nil, nil, nil
        app:openWeReaderApp("shelf")
    end},
    {2, function()
        shelf = app.app_shell:tabView("shelf")
        tap(find_tappable(app.app_shell, "导入"), "导入")
    end},
    {1.5, function()
        dev.shot("local-import-sheet")
        tap(find_tappable(top_widget(), "选择文件夹"), "选择文件夹")
    end},
    {2, function()
        local chooser = top_widget()
        dev.log("LOCAL picker:", tostring(chooser and chooser.select_directory), tostring(chooser and chooser.path))
        dev.shot("local-folder-picker")
        if chooser and chooser.onConfirm then
            UIManager:close(chooser)
            chooser.onConfirm(ROOT)
        end
    end},
    {2, function()
        state("imported")
        dev.shot("local-shelf-root")
        local tile = find_tappable(app.app_shell, "本机书籍")
        tap(tile, "本机书籍 tile")
    end},
    {1.5, function() dev.shot("local-folder") end},
    {5, function()
        state("after covers")
        dev.shot("local-folder-covers")
        tap(find_tappable(app.app_shell, "山谷样章"), "山谷样章")
    end},
    {4, function()
        local ReaderUI = require("apps/reader/readerui")
        dev.log("LOCAL reader open:", tostring(ReaderUI.instance ~= nil),
            tostring(ReaderUI.instance and ReaderUI.instance.document and ReaderUI.instance.document.file))
        dev.shot("local-reader")
        if ReaderUI.instance then ReaderUI.instance:onHome() end
    end},
    {3, function()
        app = dev.plugin()
        dev.log("LOCAL back in app:", tostring(app.app_shell ~= nil and not app.app_shell.closed),
            "tab=" .. tostring(app.app_shell and app.app_shell.active))
        dev.shot("local-after-close")
        app.settings:set("local_books", saved)
        app._local_index, app._local_books, app._local_tried = nil, nil, nil
        if app.app_shell then app:closeWeReaderApp() end
        dev.done()
    end},
}
