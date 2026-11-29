-- Scenario (MOCK profile): a book opened from 本机书籍 reads with the App interface (top bar,
-- toolbar without 书友互动, progress panel, selection popup, 写想法 with 取消 / 保存), 读完 is
-- KOReader's own status, and the same file opened from KOReader's file browser keeps
-- KOReader's interface. Uses the sample folder made by tools/emulator/make_local_books.py;
-- restores the setting, the book status and the notes at the end.
local dev = ...
local Device = require("device")
local Event = require("ui/event")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
assert(dev.plugin().settings.mock_endpoint, "mock-local-chrome must run in the mock profile")
for name in pairs(package.loaded) do
    if name:find("^airead%.ui%.app%.") or name:find("^airead%.lib%.app%.") then package.loaded[name] = nil end
end

local ROOT = os.getenv("HOME") .. "/koreader-dev/books/本机测试"
local BOOK = ROOT .. "/山谷样章.epub"
local sw, sh = Device.screen:getWidth(), Device.screen:getHeight()

local function reader_plugin()
    local ReaderUI = require("apps/reader/readerui")
    return ReaderUI.instance and ReaderUI.instance.airead
end

local function gesture(kind, x, y)
    UIManager:sendEvent(Event:new("Gesture", {
        ges = kind, pos = Geom:new{ x = x, y = y, w = 0, h = 0 }, time = require("ui/time").now(),
    }))
end

local function find_dialog()
    for index = #UIManager._window_stack, 1, -1 do
        local widget = UIManager._window_stack[index].widget
        if widget.getInputText then return widget end
    end
end

local SelectionPopup = require("airead.ui.app.selection_popup")
local px = require("airead.ui.app.theme").px
local popup, plugin, dialog, saved_root, saved_summary, notes_before
local orig_show = SelectionPopup.show
SelectionPopup.show = function(p) popup = p return orig_show(p) end

local function describe(label)
    local p = reader_plugin()
    dev.log("LOCALCHROME " .. label .. ":", "file=" .. tostring(p and p.ui.document and p.ui.document.file),
        "local=" .. tostring(p and p._chrome_local), "book_id=" .. tostring(p and p._chrome_book_id),
        "topbar=" .. tostring(p and p._weread_topbar ~= nil))
end

dev.run{
    {0.2, function()
        local ReaderUI = require("apps/reader/readerui")
        if ReaderUI.instance then ReaderUI.instance:onHome() end
    end},
    {2.5, function()
        local app = dev.plugin()
        saved_root = app.settings:get("local_books")
        app.settings:set("local_books", { root = ROOT })
        app._local_index, app._local_books, app._local_tried = nil, nil, nil
        app:openWeReaderApp("shelf")
    end},
    {2, function()
        local app = dev.plugin()
        local target
        for _i, book in ipairs(app:getAppLocalBooks()) do
            if book.local_path == BOOK then target = book end
        end
        dev.log("LOCALCHROME found:", tostring(target ~= nil))
        app:appOpenLocalBook(target)
    end},
    {5, function()
        plugin = reader_plugin()
        describe("opened from 本机书籍")
        saved_summary = plugin.ui.doc_settings:readSetting("summary")
        saved_summary = saved_summary and { status = saved_summary.status, modified = saved_summary.modified }
        notes_before = #plugin.ui.annotation.annotations
        dev.shot("local-chrome-page")
        gesture("tap", math.floor(sw / 2), math.floor(sh / 2))
    end},
    {1.5, function()
        dev.log("LOCALCHROME toolbar:", tostring(plugin._chrome_toolbar ~= nil))
        dev.shot("local-chrome-toolbar")
        plugin._chrome_toolbar:cellAction("progress")
    end},
    {1.5, function()
        local state = plugin:chromeState()
        dev.log("LOCALCHROME progress:", state.percent_text, "last=" .. tostring(state.last_chapter),
            "finished=" .. tostring(state.finished))
        dev.shot("local-chrome-progress")
        plugin:chromeToggleFinished()
        dev.log("LOCALCHROME after 读完:", tostring(plugin:chromeLocalFinished()),
            "status=" .. tostring((plugin.ui.doc_settings:readSetting("summary") or {}).status),
            "chrome finished=" .. tostring(plugin:chromeState().finished))
        plugin._chrome_toolbar:refresh()
    end},
    {1.5, function()
        dev.shot("local-chrome-finished")
        plugin:chromeToggleFinished()
        dev.log("LOCALCHROME after 取消读完:", tostring(plugin:chromeLocalFinished()))
        plugin._chrome_toolbar:close()
    end},
    {3, function() -- after the toast is gone
        local stack = UIManager._window_stack
        local top = stack[#stack] and stack[#stack].widget
        dev.log("LOCALCHROME top before hold:", tostring(top and (top.name or top.id)), "windows=" .. #stack)
        local x, y = math.floor(sw * 0.2), math.floor(sh * 0.3)
        gesture("hold", x, y)
        UIManager:scheduleIn(0.3, function() gesture("hold_pan", x + math.floor(sw * 0.4), y) end)
        UIManager:scheduleIn(0.6, function() gesture("hold_release", x + math.floor(sw * 0.4), y) end)
    end},
    {2, function()
        dev.log("LOCALCHROME popup shown:", tostring(popup ~= nil))
        dev.shot("local-chrome-select")
        local box = popup and popup.box_rect
        if not box then return end
        local index = 3 -- 写想法
        gesture("tap", box.x + math.max(1, px(1)) + px(6) + (index - 1) * px(64) + math.floor(px(64) / 2),
            box.y + math.floor(box.h / 2))
    end},
    {1.5, function()
        dialog = find_dialog()
        local bt = dialog and dialog.button_table
        dev.log("LOCALCHROME thought dialog:", tostring(dialog ~= nil), "title=" .. tostring(dialog and dialog.title),
            "save=" .. tostring(bt and bt:getButtonById("save") ~= nil),
            "publish=" .. tostring(bt and bt:getButtonById("publish") ~= nil))
        if dialog then dialog:setInputText("山谷里的这段描写很安静，适合慢慢读。") end
    end},
    {1, function()
        dev.shot("local-chrome-thought")
        if dialog then dialog.button_table:getButtonById("save").callback() end
    end},
    {1.5, function()
        local annotations = plugin.ui.annotation.annotations
        local last = annotations[#annotations]
        dev.log("LOCALCHROME notes:", notes_before, "->", #annotations, "note=" .. tostring(last and last.note),
            "queued books=" .. tostring(next(plugin.settings:get("pending_write_books", {})) ~= nil))
        dev.shot("local-chrome-saved")
        -- Clean up: the note, and the book status as it was.
        if #annotations > notes_before then plugin.ui.highlight:deleteHighlight(#annotations) end
        plugin.ui.doc_settings:saveSetting("summary", saved_summary)
        dev.log("LOCALCHROME restored:", #plugin.ui.annotation.annotations,
            tostring((plugin.ui.doc_settings:readSetting("summary") or {}).status))
        plugin:chromeExit()
    end},
    {3, function()
        -- The same file opened from KOReader's file browser keeps KOReader's interface.
        SelectionPopup.show = orig_show
        local txt = ROOT .. "/随手记.txt"
        require("apps/reader/readerui"):showReader(txt)
    end},
    {5, function()
        describe("opened from KOReader")
        dev.shot("local-chrome-koreader")
        local ReaderUI = require("apps/reader/readerui")
        if ReaderUI.instance then ReaderUI.instance:onHome() end
    end},
    {3, function()
        local app = dev.plugin()
        app.settings:set("local_books", saved_root)
        app._local_index, app._local_books, app._local_tried = nil, nil, nil
        if app.app_shell then app:closeWeReaderApp() end
        dev.done()
    end},
}
