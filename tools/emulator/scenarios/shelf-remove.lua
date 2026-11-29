-- Scenario (MOCK profile): 移出书架 for one book through the shelf's multi-select:
-- select the target (entering its group folder when it is in one), a real tap on the
-- 移出书架 cell, OK in the confirmation, then the shelf read back. Target: the mock book 900004.
local dev = ...
local Event = require("ui/event")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
for name in pairs(package.loaded) do
    if name:find("^airead%.ui%.app%.") or name:find("^airead%.lib%.app%.") then package.loaded[name] = nil end
end

assert(dev.plugin().settings.mock_endpoint, "shelf-remove runs on the MOCK profile only")
local TARGET = "900004"

local function find_icon_tappable(widget, name)
    if type(widget) ~= "table" then return nil end
    for index = 1, #widget do
        local hit = find_icon_tappable(widget[index], name)
        if hit then return hit end
    end
    if widget.onTapApp and widget.dimen then
        local function has_icon(w)
            if type(w) ~= "table" then return false end
            if type(w.file) == "string" and w.file:find(name, 1, true) then return true end
            for index = 1, #w do if has_icon(w[index]) then return true end end
            return false
        end
        if has_icon(widget) then return widget end
    end
end

local function tap(widget, label)
    if not widget or not widget.dimen then
        dev.log("REMOVE no tappable for", tostring(label))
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

local function on_shelf(app)
    for _i, book in ipairs(app:getAppShelfSnapshot().books or {}) do
        if tostring(book.bookId) == TARGET then return true end
    end
    return false
end

local app, shelf
local confirmed = false
dev.run{
    {0.2, function()
        local ReaderUI = require("apps/reader/readerui")
        if ReaderUI.instance then ReaderUI.instance:onHome() end
    end},
    {2.5, function()
        app = dev.plugin()
        app:openWeReaderApp("shelf")
        -- The cached shelf may predate the target.
        app:refreshAppShelf(function(ok) dev.log("REMOVE shelf refreshed:", tostring(ok)) end)
    end},
    {5, function()
        shelf = app.app_shell:tabView("shelf")
        dev.log("REMOVE before: on shelf=" .. tostring(on_shelf(app)), "authorized=" .. tostring(app:einkClient():authorized()))
        -- The book's tile at the root, or inside its group folder.
        local function find_tile(tiles)
            for _i, tile in ipairs(tiles) do
                if tile.kind == "book" and tostring(tile.book.bookId) == TARGET then return tile end
            end
        end
        local tile = find_tile(shelf:data().tiles)
        if not tile then
            for _i, folder in ipairs(shelf:data().tiles) do
                for _j, book in ipairs(folder.books or {}) do
                    if folder.kind == "folder" and tostring(book.bookId) == TARGET then
                        shelf:enterFolder(folder)
                        tile = find_tile(shelf:items())
                    end
                end
            end
        end
        dev.log("REMOVE tile found:", tostring(tile ~= nil), tostring(tile and tile.book.title))
        shelf:startSelecting()
        if tile then shelf:toggleTile(tile) end
        app.app_shell:refresh()
    end},
    {1.5, function()
        dev.log("REMOVE selected:", #shelf:selectedBooks())
        dev.shot("remove-selected")
        tap(find_icon_tappable(app.app_shell, "shelf-remove"), "移出书架")
    end},
    {1.5, function()
        -- Without the 墨水屏客户端授权 the authorization prompt comes first (the mock confirms
        -- the QR by itself); the removal confirmation follows.
        local dialog = top()
        if dialog and dialog.ok_text == "扫码授权" then
            dev.log("REMOVE authorization first")
            UIManager:close(dialog)
            dialog.ok_callback()
            return
        end
        dev.log("REMOVE confirm:", tostring(dialog and dialog.text))
        dev.shot("remove-confirm")
        confirmed = true
        if dialog and dialog.ok_callback then
            UIManager:close(dialog)
            dialog.ok_callback()
        end
    end},
    {9, function()
        if confirmed then return end
        local dialog = top()
        dev.log("REMOVE confirm:", tostring(dialog and dialog.text))
        dev.shot("remove-confirm")
        if dialog and dialog.ok_callback then
            UIManager:close(dialog)
            dialog.ok_callback()
        end
    end},
    {8, function()
        dev.log("REMOVE after: on shelf=" .. tostring(on_shelf(app)), "selecting=" .. tostring(shelf.selecting))
        dev.shot("remove-after")
        app.app_shell:close()
        dev.done()
    end},
}
