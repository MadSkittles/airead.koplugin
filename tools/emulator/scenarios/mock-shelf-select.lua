-- Scenario (MOCK profile): App 书架 multi-select with real taps.
--   root: 选择 → tap a group (selects its books) → 全选 → 取消全选 → 取消
--   folder: open the group → 选择 → tick two books → 下载 (one after another, report toast)
local dev = ...
local Event = require("ui/event")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
assert(dev.plugin().settings.mock_endpoint, "mock-shelf-select must run in the mock profile")

local function gesture(kind, x, y)
    UIManager:sendEvent(Event:new("Gesture", {
        ges = kind, pos = Geom:new{ x = x, y = y, w = 0, h = 0 }, time = require("ui/time").now(),
    }))
end
local function tappables(widget, out)
    out = out or {}
    if type(widget) ~= "table" then return out end
    if widget.onTapApp and widget.dimen then out[#out + 1] = widget end
    for index = 1, #widget do tappables(widget[index], out) end
    return out
end
local function has_text(widget, text)
    if type(widget) ~= "table" then return false end
    if widget.text == text then return true end
    for index = 1, #widget do
        if has_text(widget[index], text) then return true end
    end
    return false
end
local function tap(widget)
    local d = widget.dimen
    gesture("tap", d.x + math.floor(d.w / 2), d.y + math.floor(d.h / 2))
end
local app, view, tile_min_h
local function tap_label(text)
    for _i, widget in ipairs(tappables(app.app_shell)) do
        if has_text(widget, text) then return tap(widget) end
    end
    error("no tappable labelled " .. text)
end
--- Cover / group tiles: the tall tappables.
local function tiles()
    local list = {}
    for _i, widget in ipairs(tappables(app.app_shell)) do
        if widget.dimen.h > tile_min_h then list[#list + 1] = widget end
    end
    return list
end

local downloads, report = {}, nil
dev.run{
    {0.2, function()
        local ReaderUI = require("apps/reader/readerui")
        if ReaderUI.instance then ReaderUI.instance:onHome() end
    end},
    {2.5, function()
        tile_min_h = math.floor(require("device").screen:getHeight() / 10)
        app = dev.plugin()
        app:openWeReaderApp("shelf")
        local original_start = app.downloader.start
        app.downloader.start = function(d, record, ...)
            downloads[#downloads + 1] = tostring(record.book_id or record.bookId)
            return original_start(d, record, ...)
        end
        local original_batch = app.appDownloadBooks
        app.appDownloadBooks = function(self, books, on_done)
            return original_batch(self, books, function(result)
                report = result
                if on_done then on_done(result) end
                UIManager:scheduleIn(0.5, function() dev.shot("shelf-download-done") end)
            end)
        end
    end},
    {3, function()
        view = app.app_shell:currentView()
        tap_label("选择")
    end},
    {1.5, function()
        dev.log("SELECT root selecting=" .. tostring(view.selecting) .. " tiles=" .. #tiles())
        tap(tiles()[1]) -- a group: selects all of its books
    end},
    {1.5, function()
        dev.log("SELECT group selected=" .. #view:selectedBooks())
        dev.shot("shelf-select-group")
        tap_label("全选")
    end},
    {1.5, function()
        dev.log("SELECT all selected=" .. #view:selectedBooks())
        dev.shot("shelf-select-all")
        tap_label("取消全选")
    end},
    {1.5, function()
        dev.log("SELECT deselect-all selected=" .. #view:selectedBooks())
        tap_label("取消")
    end},
    {1.5, function()
        dev.log("SELECT cancelled selecting=" .. tostring(view.selecting))
        tap(tiles()[1]) -- normal mode: opens the group
    end},
    {1.5, function()
        dev.log("SELECT folder=" .. tostring(view.folder_key))
        tap_label("选择")
    end},
    {1.5, function()
        local list = tiles()
        tap(list[1])
        tap(list[2])
    end},
    {1.5, function()
        local picked = {}
        for _i, book in ipairs(view:selectedBooks()) do picked[#picked + 1] = book.bookId end
        dev.log("SELECT folder selected=" .. #picked, table.concat(picked, ","))
        dev.shot("shelf-select-books")
        tap_label("下载")
    end},
    {30, function()
        dev.log("SELECT downloads started=" .. #downloads, table.concat(downloads, ","),
            "selecting=" .. tostring(view.selecting),
            "report=" .. (report and (report.done .. "/" .. report.failed) or "pending"))
        view:leaveFolder()
    end},
    -- A group with more books than one page: selecting keeps the page pill, page 2 is selectable.
    {1.5, function()
        tap(tiles()[2])
    end},
    {1.5, function()
        dev.log("SELECT folder=" .. tostring(view.folder_key) .. " pages=" .. view:pageCount())
        tap_label("选择")
    end},
    {1.5, function()
        dev.shot("shelf-select-pages")
        app.app_shell:nextPage()
    end},
    {1.5, function()
        tap(tiles()[1])
    end},
    {1.5, function()
        dev.log("SELECT page=" .. tostring(view.page) .. " selected=" .. #view:selectedBooks())
        dev.shot("shelf-select-page2")
        tap_label("取消")
    end},
    {1.5, function()
        app.app_shell:close()
        dev.done()
    end},
}
