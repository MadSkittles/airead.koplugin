--[[--
Generic paged list page of the App-style UI (secondary page): bold title and rows
{ title, subtitle, callback }. Used for sub-category selection.
]]

local HorizontalGroup = require("ui/widget/horizontalgroup")
local VerticalGroup = require("ui/widget/verticalgroup")
local ShelfModel = require("airead.lib.app.shelf_model")
local Theme = require("airead.ui.app.theme")
local W = require("airead.ui.app.widgets")

local px = Theme.px
local ROW_H = 64

local ListPage = {}
ListPage.__index = ListPage

function ListPage:new(title, rows)
    return setmetatable({ title = title, rows = rows or {}, page = 1, page_count = 1 }, self)
end

function ListPage:pageCount() return self.page_count end
function ListPage:setPage(page) self.page = page end

function ListPage:render(width, height)
    local inner = width - 2 * px(Theme.margin)
    local header = VerticalGroup:new{
        align = "left",
        W.vspace(16),
        W.text(self.title, Theme.font_title, { bold = true, max_width = inner }),
        W.vspace(10),
        W.hline(inner, Theme.light),
    }
    local per_page = math.max(1, math.floor((height - header:getSize().h) / (px(ROW_H) + math.max(1, px(1)))))
    local slice, page, count = ShelfModel.page(self.rows, self.page, per_page)
    self.page, self.page_count = page, count
    local body = VerticalGroup:new{ align = "left", header }
    for _i, row in ipairs(slice) do
        body[#body + 1] = W.listRow(inner, row.title, row.subtitle, row.callback, { height = ROW_H })
    end
    return HorizontalGroup:new{ W.hspace(Theme.margin), body }
end

return ListPage
