--[[--
Settings page (closed-source style, e.g. 设置 / 阅读状态栏): centred bold title and rows,
paged. Switch rows: { title, subtitle, get() -> bool, set(bool) }; link rows (chevron):
{ title, subtitle | subtitle_func(), link() }. opts.description: gray text under the title
(e.g. how 四角长按 works).
]]

local HorizontalGroup = require("ui/widget/horizontalgroup")
local TextBoxWidget = require("ui/widget/textboxwidget")
local VerticalGroup = require("ui/widget/verticalgroup")
local ShelfModel = require("airead.lib.app.shelf_model")
local Theme = require("airead.ui.app.theme")
local W = require("airead.ui.app.widgets")

local px = Theme.px

local TogglePage = {}
TogglePage.__index = TogglePage

-- opts: { description, header_h (title band, design units), row = { height, text_top } }
function TogglePage:new(title, rows, opts)
    opts = opts or {}
    return setmetatable({ title = title, rows = rows or {}, page = 1, page_count = 1,
        description = opts.description, header_h = opts.header_h, row_opts = opts.row }, self)
end

function TogglePage:pageCount() return self.page_count end
function TogglePage:setPage(page) self.page = page end
function TogglePage:onShow(shell) self.shell = shell end

function TogglePage:render(width, height)
    local inner = width - 2 * px(Theme.margin)
    local header = VerticalGroup:new{ align = "left", W.pageTitle(inner, self.title, self.header_h) }
    if self.description then
        -- Closed-source 四角长按: black 29 px text, lines 40 px apart.
        header[#header + 1] = TextBoxWidget:new{
            text = self.description, face = Theme.face(Theme.ref(29)), width = inner, line_height = 0.38,
        }
        header[#header + 1] = W.vspace(Theme.ref(27))
    end
    local body = VerticalGroup:new{ align = "left", header }
    local row_opts = self.row_opts
    if #self.rows > 0 then
        local sample = W.toggleRow(inner, self.rows[1].title, self.rows[1].subtitle, true, nil, row_opts)
        local per_page = math.max(1, math.floor((height - header:getSize().h) / sample:getSize().h))
        local slice, page, count = ShelfModel.page(self.rows, self.page, per_page)
        self.page, self.page_count = page, count
        for _i, row in ipairs(slice) do
            if row.link then
                local subtitle = row.subtitle_func and row.subtitle_func() or row.subtitle
                body[#body + 1] = W.linkRow(inner, row.title, subtitle, function()
                    row.link()
                    if self.shell then self.shell:refresh() end
                end, row_opts)
            else
                body[#body + 1] = W.toggleRow(inner, row.title, row.subtitle, row.get(), function()
                    row.set(not row.get())
                    if self.shell then self.shell:refresh() end
                end, row_opts)
            end
        end
    end
    return HorizontalGroup:new{ W.hspace(Theme.margin), body }
end

return TogglePage
