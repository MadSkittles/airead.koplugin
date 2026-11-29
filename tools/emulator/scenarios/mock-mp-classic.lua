-- Scenario (MOCK profile): the original menu's 公众号 article list (工具 → 微信读书) with the
-- 墨水屏客户端授权: the list comes from e-ink /mp/chapters (the newest 60, here all 25) instead of
-- the web list that needs an anti-abuse ticket.
local dev = ...
local UIManager = require("ui/uimanager")
assert(dev.plugin().settings.mock_endpoint, "mock-mp-classic must run in the mock profile")

local function top()
    local stack = UIManager._window_stack
    return stack[#stack] and stack[#stack].widget
end

dev.run{
    {0.5, function()
        local app = dev.plugin()
        dev.log("MPCLASSIC authorized:", tostring(app:einkClient():authorized()))
        app:fetchMPArticles({ bookId = "MP_WXS_3900", title = "山谷周刊" })
    end},
    {4, function()
        local menu = top()
        local items = menu and menu.item_table or {}
        dev.log("MPCLASSIC list:", tostring(menu and menu.title), "items=" .. #items,
            "first=" .. tostring(items[1] and items[1].text))
        dev.shot("mpclassic-list")
        if menu and menu.onClose then menu:onClose() elseif menu then UIManager:close(menu) end
        dev.done()
    end},
}
