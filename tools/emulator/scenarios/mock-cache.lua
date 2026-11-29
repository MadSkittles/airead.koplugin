-- Scenario (MOCK profile): 我 → 设置 → 清理缓存 with real taps: four categories with sizes;
-- 清理 on 图片 asks first, then the size drops to 0.00M and its button turns gray.
local dev = ...
local Event = require("ui/event")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
assert(dev.plugin().settings.mock_endpoint, "mock-cache must run in the mock profile")

local function gesture(kind, x, y)
    UIManager:sendEvent(Event:new("Gesture", {
        ges = kind, pos = Geom:new{ x = x, y = y, w = 0, h = 0 }, time = require("ui/time").now(),
    }))
end
local function find(widget, match, out)
    out = out or {}
    if type(widget) ~= "table" then return out end
    if match(widget) then out[#out + 1] = widget end
    for index = 1, #widget do find(widget[index], match, out) end
    return out
end
local function has_text(widget, text)
    return #find(widget, function(w) return w.text == text end) > 0
end
local function tap(widget)
    local d = widget.dimen
    gesture("tap", d.x + math.floor(d.w / 2), d.y + math.floor(d.h / 2))
end
local function tappable_with(root, text)
    return find(root, function(w) return (w.onTapApp or w.callback) and w.dimen and (w.text == text or has_text(w, text)) end)
end
local function sizes(view)
    local list = {}
    for _i, category in ipairs(view.categories or {}) do
        list[#list + 1] = category.key .. "=" .. require("airead.lib.app.cache_model").size_text(category.size)
    end
    return table.concat(list, " ")
end

local app, view
dev.run{
    {0.2, function()
        local ReaderUI = require("apps/reader/readerui")
        if ReaderUI.instance then ReaderUI.instance:onHome() end
    end},
    {2.5, function()
        app = dev.plugin()
        app:openWeReaderApp("me")
        app:showAppSettings()
    end},
    {1.5, function() tap(tappable_with(app.app_shell, "清理缓存")[1]) end},
    {2, function()
        view = app.app_shell:currentView()
        dev.log("CACHE page: " .. sizes(view))
        dev.shot("cache-page")
        -- Only the 图片 row is cleared: a gray (empty) pill is not tappable, so with 图片
        -- empty the first tappable 清理 would belong to another row.
        local images = view.categories and view.categories[1]
        if images and images.key == "images" and (images.size or 0) > 0 then
            tap(tappable_with(app.app_shell, "清理")[1])
        else
            dev.log("CACHE images empty: nothing cleared")
        end
    end},
    {1.5, function()
        local confirm = UIManager._window_stack[#UIManager._window_stack].widget
        if not confirm.ok_callback then return end
        dev.log("CACHE confirm shown=true")
        dev.shot("cache-confirm")
        tap(find(confirm, function(w) return w.text == "清理" and w.callback and w.dimen end)[1])
    end},
    {2, function()
        dev.log("CACHE after: " .. sizes(view))
        dev.shot("cache-after")
        app.app_shell:close()
        dev.done()
    end},
}
