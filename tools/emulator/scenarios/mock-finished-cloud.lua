-- Scenario (MOCK profile): 读完 follows the WeRead app. The "phone" marks the mock book
-- finished; after a shelf refresh the App shelf shows it, and in the book's last chapter the
-- reader's 读完 state is finished. One tap takes it back (it used to send 读完 again and seem
-- to do nothing); once the write is sent, the cached shelf shows it too.
local dev = ...
local ReaderUI = require("apps/reader/readerui")
local Content = require("airead.lib.content")
assert(dev.plugin().settings.mock_endpoint, "mock-finished-cloud must run in the mock profile")

local function mock(path, body)
    local http, ltn12 = require("socket.http"), require("ltn12")
    local out = {}
    http.request{ url = dev.plugin().settings.mock_endpoint .. path, method = body and "POST" or "GET",
        sink = ltn12.sink.table(out), source = body and ltn12.source.string(body) or nil,
        headers = body and { ["Content-Type"] = "application/json", ["Content-Length"] = tostring(#body) } or nil }
    return table.concat(out)
end
local function shelf_finished(app)
    for _i, book in ipairs(app:getAppShelfSnapshot().books or {}) do
        if tostring(book.bookId) == "900001" then return book.finishReading end
    end
end

local book = { book_id = "900001", bookId = "900001", title = "山谷来信 · 离线测试" }
dev.run{
    {0.5, function()
        if ReaderUI.instance then ReaderUI.instance:onHome() end
        local UIManager = require("ui/uimanager")
        for index = #UIManager._window_stack, 1, -1 do
            local widget = UIManager._window_stack[index].widget
            if widget and widget.ok_callback then UIManager:close(widget) end
        end
        -- The phone marks the book finished.
        mock("/__proxy?url=" .. require("airead.lib.protocol").urlencode("https://weread.qq.com/web/book/markStatus"),
            '{"bookId":"900001","status":2}')
    end},
    {2, function()
        local app = dev.plugin()
        app.app_shelf_snapshot = nil
        local ok = pcall(app.fetchAndCacheShelf, app)
        app.app_shelf_snapshot = nil
        dev.log("FINISHED shelf refreshed:", tostring(ok), "shelf finishReading:", tostring(shelf_finished(app)))
        local chapters = Content.fetch_catalog(app.client, book)
        app:appOpenChapterNow(book, chapters[#chapters])
    end},
    {12, function()
        local app = dev.plugin()
        local ok_state, data = pcall(app.chromeState, app)
        data = ok_state and data or {}
        dev.log("FINISHED in the last chapter: shown finished =", tostring(app:chromeWeReadFinished()),
            "panel:", tostring(data.finished), "last chapter:", tostring(data.last_chapter))
        app:chromeToggleFinished()
        dev.log("FINISHED after one tap:", tostring(app:chromeWeReadFinished()))
    end},
    {4, function()
        local app = dev.plugin()
        local record = app.settings:get("books", {})["900001"] or {}
        dev.log("FINISHED after sending: confirmed =", tostring(record.finish_changed_at == nil),
            "cached shelf:", tostring(shelf_finished(app)))
        local live = app:fetchAndCacheShelf()
        for _i, item in ipairs(live.books or {}) do
            if tostring(item.bookId) == "900001" then dev.log("FINISHED WeRead now:", tostring(item.finishReading)) end
        end
        ReaderUI.instance:onHome()
        dev.done()
    end},
}
