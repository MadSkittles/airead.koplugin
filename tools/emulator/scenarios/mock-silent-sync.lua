-- Scenario (MOCK profile): silent progress sync with 撤回. The book is read here and closed
-- (the position goes up), then the "phone" reads on (the mock's cloud position moves to chapter
-- 5). Opening the book again follows the cloud without asking and shows 已同步到：… · 点此撤回;
-- tapping it goes back to the page left, which goes up again.
local dev = ...
local Event = require("ui/event")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
local ReaderUI = require("apps/reader/readerui")
assert(dev.plugin().settings.mock_endpoint, "mock-silent-sync must run in the mock profile")

local function mock(path, body)
    local http, ltn12 = require("socket.http"), require("ltn12")
    local url = dev.plugin().settings.mock_endpoint .. path
    local out = {}
    http.request{ url = url, method = body and "POST" or "GET", sink = ltn12.sink.table(out),
        source = body and ltn12.source.string(body) or nil,
        headers = body and { ["Content-Type"] = "application/json", ["Content-Length"] = tostring(#body) } or nil }
    return table.concat(out)
end

local function cloud_chapter()
    local state = mock("/__state")
    return state:match('"900001":%s*{"book":%s*{[^}]-"chapterUid":%s*(%d+)')
        or state:match('"900001":%s*{[^}]-"chapterUid":%s*(%d+)')
end

local function chapter_here()
    local ui = ReaderUI.instance
    local toc = ui and ui.toc
    return toc and ui.document and toc:getTocTitleByPage(ui.document:getCurrentPage()) or "?"
end

local function top()
    local stack = UIManager._window_stack
    return stack[#stack] and stack[#stack].widget
end

local function open_book()
    local app = dev.plugin()
    app:appReadBook({ bookId = "900001", title = "山谷来信 · 离线测试" })
end

dev.run{
    {0.5, function() if ReaderUI.instance then ReaderUI.instance:onHome() end end},
    {2, open_book},
    -- Read here: a few pages on, then close (the position goes up).
    {8, function()
        for _i = 1, 3 do UIManager:sendEvent(Event:new("GotoViewRel", 1)) end
    end},
    {2, function()
        dev.log("SILENT read here at:", chapter_here())
        ReaderUI.instance:onHome()
    end},
    {4, function()
        local app = dev.plugin()
        if app.app_shell and not app.app_shell.closed then app.app_shell:close() end
        dev.log("SILENT cloud after closing: chapter", tostring(cloud_chapter()))
        -- The phone reads on to chapter 5.
        mock("/__progress", '{"bookId":"900001","chapterUid":5,"paragraph":10}')
        dev.log("SILENT phone moved the cloud to chapter", tostring(cloud_chapter()))
        open_book()
    end},
    {9, function()
        local toast = top()
        dev.log("SILENT reopened at:", chapter_here(), "toast:", tostring(toast and toast.text))
        dev.shot("silent-sync-toast")
        if toast and toast.on_undo and toast.dimen then
            local d = toast.dimen
            UIManager:sendEvent(Event:new("Gesture", { ges = "tap", time = require("ui/time").now(),
                pos = Geom:new{ x = d.x + math.floor(d.w / 2), y = d.y + math.floor(d.h / 2), w = 0, h = 0 } }))
        end
    end},
    {4, function()
        dev.log("SILENT after 撤回 at:", chapter_here(), "cloud chapter", tostring(cloud_chapter()))
        dev.shot("silent-sync-undone")
        ReaderUI.instance:onHome()
    end},
    {3, function()
        local app = dev.plugin()
        if app.app_shell and not app.app_shell.closed then app.app_shell:close() end
        dev.done()
    end},
}
