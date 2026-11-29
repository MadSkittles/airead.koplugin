-- Scenario (MOCK profile): 微信文章 over the e-ink protocol. 我的 → 微信文章 asks for the
-- 墨水屏客户端授权 (the mock confirms the QR by itself) → 文章收藏 (60 articles, loaded in two parts
-- of 50) → the next part loads on the extra page → 微信浮窗文章 tab → a paid article is refused →
-- an article opens in the reader and the App comes back when it is closed.
local dev = ...
local Event = require("ui/event")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
assert(dev.plugin().settings.mock_endpoint, "mock-wechat-articles must run in the mock profile")
for name in pairs(package.loaded) do
    if name:find("^airead%.ui%.app%.") or name:find("^airead%.lib%.app%.") then package.loaded[name] = nil end
end

local function texts(widget, out)
    out = out or {}
    if type(widget) ~= "table" then return out end
    if type(widget.text) == "string" then out[#out + 1] = widget.text end
    for index = 1, #widget do texts(widget[index], out) end
    return out
end

local function has_text(widget, text)
    for _i, value in ipairs(texts(widget)) do
        if value == text or value:find(text, 1, true) then return true end
    end
    return false
end

-- The innermost tappable holding the text.
local function find_tappable(widget, text)
    if type(widget) ~= "table" then return nil end
    for index = 1, #widget do
        local found = find_tappable(widget[index], text)
        if found then return found end
    end
    if widget.onTapApp and widget.dimen and has_text(widget, text) then return widget end
end

local function tap(widget, label)
    if not widget or not widget.dimen then
        dev.log("ARTICLES no tappable for", tostring(label))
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

local function mock_post(path, body)
    local http, ltn12 = require("socket.http"), require("ltn12")
    local endpoint = dev.plugin().settings.mock_endpoint
    http.request{ url = endpoint .. path, method = "POST", source = ltn12.source.string(body),
        headers = { ["Content-Type"] = "application/json", ["Content-Length"] = tostring(#body) } }
end

local app, page
local function describe(label)
    page = app.app_shell and app.app_shell:currentView()
    local list = page and page.lists and page.lists[page.kind]
    dev.log("ARTICLES " .. label .. ":", "kind=" .. tostring(page and page.kind),
        "rows=" .. tostring(list and #list.rows), "more=" .. tostring(list and list.more),
        "page=" .. tostring(page and page.page) .. "/" .. tostring(page and page.page_count),
        "per_page=" .. tostring(page and page.per_page))
end

dev.run{
    {0.2, function()
        local ReaderUI = require("apps/reader/readerui")
        if ReaderUI.instance then ReaderUI.instance:onHome() end
    end},
    {2.5, function()
        app = dev.plugin()
        app:einkClient():forget()
        mock_post("/__eink", '{"reset":true}')
        app:openWeReaderApp("me")
    end},
    {3, function()
        dev.shot("articles-profile")
        tap(find_tappable(app.app_shell, "微信文章"), "微信文章")
    end},
    {1.5, function()
        local dialog = top()
        dev.log("ARTICLES prompt:", tostring(dialog and dialog.ok_text), tostring(dialog and dialog.text))
        dev.shot("articles-prompt")
        if dialog and dialog.ok_callback then
            UIManager:close(dialog)
            dialog.ok_callback()
        end
    end},
    {9, function()
        describe("favorites")
        dev.shot("articles-favorites")
        -- To the extra page: the next part (10 more) loads.
        page:setPage(page.page_count)
        app.app_shell:refresh()
    end},
    {3, function()
        describe("after loading more")
        dev.shot("articles-more")
        tap(find_tappable(app.app_shell, "微信浮窗文章"), "微信浮窗文章")
    end},
    {3, function()
        describe("floating")
        dev.shot("articles-floating")
        tap(find_tappable(app.app_shell, "文章收藏"), "文章收藏")
    end},
    {2, function()
        page:setPage(1)
        app.app_shell:refresh()
    end},
    {1.5, function()
        tap(find_tappable(app.app_shell, "付费 · 合成文章 03"), "付费文章")
    end},
    {3, function()
        local dialog = top()
        dev.log("ARTICLES paid:", tostring(dialog and dialog.text))
        dev.shot("articles-paid")
        if dialog and dialog.text then UIManager:close(dialog) end
    end},
    {1, function()
        tap(find_tappable(app.app_shell, "合成文章 01"), "合成文章 01")
    end},
    {8, function()
        local ReaderUI = require("apps/reader/readerui")
        local doc = ReaderUI.instance and ReaderUI.instance.document
        dev.log("ARTICLES opened:", tostring(doc and doc.file), "app open=" .. tostring(app.app_shell ~= nil))
        dev.shot("articles-reader")
        if ReaderUI.instance then ReaderUI.instance:onHome() end
    end},
    {5, function()
        -- A new plugin instance runs the file manager now.
        app = dev.plugin()
        local view = app.app_shell and app.app_shell:currentView()
        dev.log("ARTICLES back in app:", tostring(app.app_shell ~= nil), "articles page=" .. tostring(view and view.lists ~= nil),
            "host rebound=" .. tostring(view and view.host == app), "rows=" .. tostring(view and view.lists
                and view.lists[view.kind] and #view.lists[view.kind].rows))
        dev.shot("articles-back")
        if app.app_shell then app.app_shell:close() end
        dev.done()
    end},
}
