-- Scenario (MOCK profile): 公众号 on the bookshelf. With the e-ink authorization the shelf refresh
-- also reads the accounts followed in WeChat (订阅的公众号, e-ink /mp/list listType 2) → the 公众号
-- folder shows them → tap 晨读周刊 → its articles over e-ink /mp/chapters (25: 20, then 5 more on
-- the extra page) → the newest article (no link in its row: /review/single first) opens in the
-- reader and closing it comes back to the list → a -2041 refusal (mock mp_verify): the rows kept
-- from the first load and the account's items in the followed feed, with a short note.
local dev = ...
local Event = require("ui/event")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
assert(dev.plugin().settings.mock_endpoint, "mock-mp-account must run in the mock profile")
for name in pairs(package.loaded) do
    if name:find("^airead%.ui%.app%.") or name:find("^airead%.lib%.app%.") then package.loaded[name] = nil end
end

local function mock_control(body)
    local http, ltn12 = require("socket.http"), require("ltn12")
    local json = require("json").encode(body)
    http.request{ url = dev.plugin().settings.mock_endpoint .. "/__control", method = "POST",
        source = ltn12.source.string(json),
        headers = { ["Content-Type"] = "application/json", ["Content-Length"] = tostring(#json) } }
end

local function texts(widget, out)
    out = out or {}
    if type(widget) ~= "table" then return out end
    if type(widget.text) == "string" then out[#out + 1] = widget.text end
    for index = 1, #widget do texts(widget[index], out) end
    return out
end

local function find_tappable(widget, text)
    if type(widget) ~= "table" then return nil end
    for index = 1, #widget do
        local found = find_tappable(widget[index], text)
        if found then return found end
    end
    if widget.onTapApp and widget.dimen then
        for _i, value in ipairs(texts(widget)) do
            if value:find(text, 1, true) then return widget end
        end
    end
end

local function tap(widget, label)
    if not widget or not widget.dimen then
        dev.log("MPACC no tappable for", tostring(label))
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

local app, shelf, page
local function describe(label)
    page = app.app_shell and app.app_shell:currentView()
    local list = page and page.lists and page.lists[page.kind]
    dev.log("MPACC " .. label .. ":", "title=" .. tostring(page and page.book and page.book.title),
        "rows=" .. tostring(list and #list.rows), "more=" .. tostring(list and list.more),
        "page=" .. tostring(page and page.page) .. "/" .. tostring(page and page.page_count),
        "error=" .. tostring(page and page.errors and page.errors[page.kind]))
end

dev.run{
    {0.2, function()
        local ReaderUI = require("apps/reader/readerui")
        if ReaderUI.instance then ReaderUI.instance:onHome() end
    end},
    {2.5, function()
        mock_control({ mp_shelf = false })
        app = dev.plugin()
        app:openWeReaderApp("shelf")
    end},
    {2, function() app.app_shell:tabView("shelf"):refreshFromCloud(true) end},
    {6, function()
        shelf = app.app_shell:tabView("shelf")
        local names = {}
        for _i, tile in ipairs(shelf:data().tiles) do
            if tile.kind == "mp" then
                for _j, book in ipairs(tile.books) do names[#names + 1] = book.title end
                shelf:enterFolder(tile)
            end
        end
        dev.log("MPACC folder accounts:", #names, table.concat(names, "、"))
    end},
    {2.5, function()
        dev.shot("mpacc-folder")
        tap(find_tappable(app.app_shell, "晨读周刊"), "晨读周刊")
    end},
    {2, function()
        local dialog = top()
        if dialog and dialog.ok_text == "扫码授权" then
            dev.log("MPACC prompt:", tostring(dialog.text))
            UIManager:close(dialog)
            dialog.ok_callback()
        end
    end},
    {9, function()
        describe("first part")
        dev.shot("mpacc-list")
        page:setPage(page.page_count)
        app.app_shell:refresh()
    end},
    {3, function()
        describe("after loading more")
        dev.shot("mpacc-more")
        page:setPage(1)
        app.app_shell:refresh()
    end},
    {1.5, function()
        tap(find_tappable(app.app_shell, "第 25 期"), "newest article")
    end},
    {8, function()
        local ReaderUI = require("apps/reader/readerui")
        local doc = ReaderUI.instance and ReaderUI.instance.document
        dev.log("MPACC opened:", tostring(doc and doc.file and doc.file:match("[^/]+/[^/]+$")))
        dev.shot("mpacc-reader")
        if ReaderUI.instance then ReaderUI.instance:onHome() end
    end},
    {5, function()
        app = dev.plugin()
        describe("back")
        mock_control({ mp_verify = true })
        page:load(false)
    end},
    {1.2, function()
        describe("refused")
        dev.shot("mpacc-refused") -- kept + feed rows with the note, no error
        mock_control({ mp_verify = false })
        app.mp_chapters_blocked_until = nil -- the next run asks the list again
        app:closeWeReaderApp()
    end},
    {1, function()
        dev.done()
    end},
}
