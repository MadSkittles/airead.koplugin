-- Scenario: render a gallery of the App widgets full-screen, screenshot it, close it.
-- Reloads the App UI modules first so edits show up without restarting KOReader.
local dev = ...
for _i, name in ipairs({ "airead.ui.app.theme", "airead.ui.app.widgets", "airead.ui.app.book_widgets" }) do
    package.loaded[name] = nil
end
local Device = require("device")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local InputContainer = require("ui/widget/container/inputcontainer")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local Theme = require("airead.ui.app.theme")
local W = require("airead.ui.app.widgets")
local B = require("airead.ui.app.book_widgets")

local sw, sh = Device.screen:getWidth(), Device.screen:getHeight()
local m = Theme.px(Theme.margin)
local inner = sw - 2 * m
local cw = math.floor((inner - 3 * Theme.px(14)) / 4)
local ch = math.floor(cw * 1.42)

local body = VerticalGroup:new{
    align = "left",
    W.searchBar(inner, nil, nil, { placeholder = "搜索" }),
    W.vspace(8),
    W.titleRow(inner, "书架", {
        W.iconText("plus-circle", "导入"), W.iconText("check-circle", "选择"), W.iconText("refresh", "刷新"),
    }),
    HorizontalGroup:new{
        align = "top",
        B.coverTile{ title = "人性的弱点（全新译本）", width = cw, cover_height = ch, private = true },
        W.hspace(14),
        B.coverTile{ title = "古文观止", width = cw, cover_height = ch, finished = true },
        W.hspace(14),
        B.folderTile{ title = "已读完", width = cw, cover_height = ch, label = "更新",
            books = { { title = "未来简史" }, { title = "财富捷径" }, { title = "事实" } } },
        W.hspace(14),
        B.coverTile{ title = "选择中", width = cw, cover_height = ch, selected = true },
    },
    W.vspace(10),
    W.sectionTitle(inner, "猜你喜欢", W.pillButton("换一批", nil, { icon = "refresh" })),
    HorizontalGroup:new{
        align = "top",
        B.bookRow{ title = "我的梦想（轻经典）", author = "史铁生", width = math.floor(inner / 2),
            cover_width = Theme.px(62), cover_height = Theme.px(86) },
        B.bookRow{ title = "小王子（名家名人译）超长书名测试", author = "[法]安东尼·德·圣埃克苏佩里",
            width = math.floor(inner / 2), cover_width = Theme.px(62), cover_height = Theme.px(86) },
    },
    W.vspace(6),
    W.entryRow(inner, "account", "账户", "书币 5.48 | 体验卡 · 还剩 10 天"),
}
local status = W.statusBar(sw)
local nav = W.navBar(sw, {
    { name = "store", icon = "compass" }, { name = "shelf", icon = "books" }, { name = "me", icon = "person" },
}, "shelf", nil, { page = 1, count = 3 })
local used = status:getSize().h + body:getSize().h + nav:getSize().h
local root = FrameContainer:new{
    background = Theme.white, bordersize = 0, padding = 0, margin = 0, width = sw, height = sh,
    VerticalGroup:new{
        align = "left",
        status,
        HorizontalGroup:new{ W.hspace(Theme.margin), body },
        VerticalSpan:new{ width = math.max(0, sh - used) },
        nav,
    },
}
local view = InputContainer:new{ dimen = Geom:new{ x = 0, y = 0, w = sw, h = sh }, root }
view.covers_fullscreen = true

dev.run{
    {0.1, function() UIManager:show(view, "full") end},
    {1.5, function() dev.shot("app-widgets") end},
    {0.2, function()
        UIManager:close(view, "full")
        dev.done()
    end},
}
