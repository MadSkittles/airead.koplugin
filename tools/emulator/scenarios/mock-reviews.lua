-- Scenario (MOCK profile): the App 书评 page: 全部 (first page and the next), then 一般, with
-- real taps on the filters; screenshots for comparing against the closed-source frame.
local dev = ...
local Event = require("ui/event")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
assert(dev.plugin().settings.mock_endpoint, "mock-reviews must run in the mock profile")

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
    return nil
end

local function tap(widget)
    local d = widget.dimen
    gesture("tap", d.x + math.floor(d.w / 2), d.y + math.floor(d.h / 2))
end

local app, page
local function state(label)
    local result = page.results[page.filter]
    dev.log("REVIEWS " .. label .. ": filter=" .. page.filter, "items=" .. tostring(result and #result.items),
        "page=" .. page.page .. "/" .. page.page_count, "error=" .. tostring(page.error))
end

dev.run{
    {0.2, function()
        local ReaderUI = require("apps/reader/readerui")
        if ReaderUI.instance then ReaderUI.instance:onHome() end
    end},
    {2.5, function()
        app = dev.plugin()
        app:openWeReaderApp("store")
        page = require("airead.ui.app.reviews_page"):new(app, { bookId = "900001", title = "山谷来信" }, "all")
        app.app_shell:push(page)
    end},
    {3, function()
        state("all")
        dev.shot("reviews-all")
        app.app_shell:nextPage()
    end},
    {1.5, function()
        state("all p2")
        dev.shot("reviews-all-p2")
        tap(find_tappable(app.app_shell, "一般"))
    end},
    {3, function()
        state("fair")
        dev.shot("reviews-fair")
        app.app_shell:close()
        dev.done()
    end},
}
